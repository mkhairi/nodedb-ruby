require "stringio"
require "socket"

RSpec.describe NodeDB::Native::Frame do
  describe ".hello_payload" do
    subject(:bytes) { described_class.hello_payload }

    it "is exactly 16 bytes" do
      expect(bytes.bytesize).to eq(16)
    end

    it "starts with the NDBH magic, big-endian" do
      magic = bytes[0, 4].unpack1("N")
      expect(magic).to eq(0x4E44_4248)
    end

    it "encodes proto_min=1, proto_max=1" do
      proto_min, proto_max = bytes[4, 4].unpack("nn")
      expect(proto_min).to eq(1)
      expect(proto_max).to eq(1)
    end

    it "advertises the streaming..columnar capability bits (0x7F)" do
      caps_hi, caps_lo = bytes[8, 8].unpack("NN")
      caps = (caps_hi << 32) | caps_lo
      expect(caps).to eq(0x7F)
    end
  end

  describe ".read_handshake_ack" do
    def ack_buffer(server_version:, proto_version: 1, capabilities: 0x80)
      sv = server_version.b
      buf = +""
      buf << [0x4E44_4241].pack("N")        # NDBA magic
      buf << [proto_version].pack("n")      # proto_version u16
      buf << [capabilities >> 32, capabilities & 0xFFFF_FFFF].pack("NN")
      buf << [sv.bytesize].pack("C")        # server_version_len u8
      buf << sv                             # server_version bytes
      buf << [1].pack("C")                  # limits-present flag
      7.times { buf << [0, 0].pack("CN") }  # 7 limit fields x 5 bytes
      buf
    end

    it "decodes proto_version, capabilities and server_version from an NDBA frame" do
      io = StringIO.new(ack_buffer(server_version: "NodeDB 0.2.1", capabilities: 0xFF))
      ack = described_class.read_handshake_ack(io)
      expect(ack.proto_version).to eq(1)
      expect(ack.capabilities).to eq(0xFF)
      expect(ack.server_version).to eq("NodeDB 0.2.1")
    end

    it "raises ConnectionError on an NDBE error frame" do
      err = +""
      err << "NDBE".b
      err << [1].pack("C")          # code = VersionMismatch
      msg = "version mismatch".b
      err << [msg.bytesize].pack("C")
      err << msg
      io = StringIO.new(err)
      expect { described_class.read_handshake_ack(io) }
        .to raise_error(NodeDB::ConnectionError, /version mismatch/)
    end

    it "raises ConnectionError on an unknown magic" do
      io = StringIO.new(["DEAD".unpack1("N")].pack("N") + ("\x00" * 12))
      expect { described_class.read_handshake_ack(io) }
        .to raise_error(NodeDB::ConnectionError, /handshake/i)
    end
  end

  describe ".write_frame / .read_frame" do
    it "round-trips a payload through a length-prefixed frame" do
      io = StringIO.new(+"".b)
      described_class.write_frame(io, "hello-payload".b)
      io.rewind
      expect(described_class.read_frame(io)).to eq("hello-payload".b)
    end

    it "prefixes the payload with its big-endian u32 length" do
      io = StringIO.new(+"".b)
      described_class.write_frame(io, "abc".b)
      expect(io.string[0, 4].unpack1("N")).to eq(3)
    end

    # With Nagle on, a length sent on its own delays the payload. The
    # payload waits about 40 ms for the server's ACK of the length.
    it "sends the length and the payload in one write" do
      io = StringIO.new(+"".b)
      expect(io).to receive(:write).once.and_call_original
      described_class.write_frame(io, "abc".b)
      expect(io.string).to eq("\x00\x00\x00\x03abc".b)
    end

    it "leaves the caller's payload unchanged" do
      payload = "abc".b.freeze
      expect { described_class.write_frame(StringIO.new(+"".b), payload) }.not_to raise_error
    end

    it "raises when the server announces an oversized frame" do
      io = StringIO.new([NodeDB::Native::Frame::MAX_FRAME_SIZE + 1].pack("N"))
      expect { described_class.read_frame(io) }
        .to raise_error(NodeDB::ConnectionError, /too large/)
    end
  end

  describe ".read_exactly with a deadline" do
    around do |example|
      reader, writer = UNIXSocket.pair
      @reader = reader
      @writer = writer
      example.run
    ensure
      reader.close unless reader.closed?
      writer.close unless writer.closed?
    end

    it "raises NodeDB::TimeoutError when the deadline is already in the past" do
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) - 1
      expect { described_class.read_exactly(@reader, 4, deadline: deadline) }
        .to raise_error(NodeDB::TimeoutError)
    end

    it "raises NodeDB::TimeoutError when nothing arrives before the deadline" do
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.2
      expect { described_class.read_exactly(@reader, 4, deadline: deadline) }
        .to raise_error(NodeDB::TimeoutError)
    end

    it "returns the bytes when data arrives before the deadline" do
      @writer.write("abcd".b)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
      expect(described_class.read_exactly(@reader, 4, deadline: deadline)).to eq("abcd".b)
    end

    it "behaves like the no-deadline path when deadline is nil" do
      @writer.write("abcd".b)
      expect(described_class.read_exactly(@reader, 4, deadline: nil)).to eq("abcd".b)
    end
  end
end
