require "socket"
require "msgpack"

RSpec.describe NodeDB::Native::Connection, "request cycle (no daemon)" do
  def open_pair(read_timeout: nil)
    client, server = UNIXSocket.pair
    conn = described_class.allocate
    conn.instance_variable_set(:@socket, client)
    conn.instance_variable_set(:@seq, 0)
    conn.instance_variable_set(:@read_timeout, read_timeout)
    @server = server
    conn
  end

  after { @server&.close unless @server&.closed? }

  def send_frame(hash)
    NodeDB::Native::Frame.write_frame(@server, MessagePack.pack(hash))
  end

  def ok_frame(seq, value)
    {"seq" => seq, "status" => 0, "columns" => ["v"], "rows" => [[[2, value]]]}
  end

  def partial_frame(seq, value)
    {"seq" => seq, "status" => 1, "columns" => ["v"], "rows" => [[[2, value]]]}
  end

  def error_frame(seq)
    {"seq" => seq, "status" => 2, "error" => {"code" => "XX000", "message" => "boom"}}
  end

  it "skips a stale frame from an earlier request" do
    conn = open_pair
    send_frame(ok_frame(0, 99))
    send_frame(ok_frame(1, 1))

    expect(conn.run("SELECT 1").first["v"]).to eq(1)
    expect(conn.closed?).to be(false)
  end

  it "raises the error that ends a partial stream" do
    conn = open_pair
    send_frame(partial_frame(1, 1))
    send_frame(error_frame(1))

    expect { conn.run("SELECT 1") }.to raise_error(NodeDB::QueryError, "XX000: boom")
    expect(conn.closed?).to be(false)
  end

  it "stays usable after a server error" do
    conn = open_pair
    send_frame(partial_frame(1, 1))
    send_frame(error_frame(1))
    expect { conn.run("x") }.to raise_error(NodeDB::QueryError)

    send_frame(ok_frame(2, 7))

    expect(conn.run("y").first["v"]).to eq(7)
  end

  it "closes when the peer drops" do
    conn = open_pair
    @server.close

    expect { conn.run("SELECT 1") }.to raise_error(NodeDB::ConnectionError)
    expect(conn.closed?).to be(true)
  end

  it "closes on an oversized frame" do
    conn = open_pair
    @server.write([20 * 1024 * 1024].pack("N"))

    expect { conn.run("SELECT 1") }.to raise_error(NodeDB::ConnectionError, /too large/)
    expect(conn.closed?).to be(true)
  end

  it "closes on read timeout" do
    conn = open_pair(read_timeout: 0.2)

    expect { conn.run("SELECT 1") }.to raise_error(NodeDB::TimeoutError)
    expect(conn.closed?).to be(true)
  end
end

# The server sends each reply as two segments, the length and then the payload,
# without TCP_NODELAY. The payload waits until the client ACKs the length, and
# a delayed ACK takes about 40 ms on Linux.
RSpec.describe NodeDB::Native::Connection, "round-trip latency (no daemon)" do
  after do
    @thread&.kill&.join
    @listener&.close
  end

  def start_split_reply_server
    @listener = TCPServer.new("127.0.0.1", 0)
    @thread = Thread.new do
      sock = @listener.accept
      sock.read(16)
      sock.write([NodeDB::Native::Frame::HELLO_ACK_MAGIC, 1, 0, 0, 0, 0].pack("NnNNCC"))
      seq = 0
      while (header = sock.read(4))
        sock.read(header.unpack1("N"))
        reply = MessagePack.pack({"seq" => seq += 1, "status" => 0, "columns" => ["v"], "rows" => [[[2, seq]]]})
        sock.write([reply.bytesize].pack("N"))
        sock.write(reply)
      end
    ensure
      sock&.close
    end
    @listener.addr[1]
  end

  [nil, 2].each do |connect_timeout|
    context "with connect_timeout: #{connect_timeout.inspect}" do
      let(:conn) do
        described_class.connect(host: "127.0.0.1", port: start_split_reply_server,
          database: "d", username: "u", password: "p", connect_timeout: connect_timeout)
      end

      after { conn.close }

      it "sets TCP_NODELAY" do
        socket = conn.instance_variable_get(:@socket)

        expect(socket.getsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY).bool).to be(true)
      end

      it "does not wait for a delayed ACK", if: Socket.const_defined?(:TCP_QUICKACK) do
        conn
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        10.times { conn.run("SELECT 1") }
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

        # 10 delayed ACKs take at least 0.4 s.
        expect(elapsed).to be < 0.2
      end
    end
  end
end

RSpec.describe NodeDB::Native::Connection, "options and inspect (no daemon)" do
  it "refuses an sslmode that demands TLS before opening a socket" do
    expect(described_class).not_to receive(:new)

    expect {
      described_class.connect(database: "d", username: "u", sslmode: "verify-full")
    }.to raise_error(NodeDB::ConnectionError, /does not support TLS.*sslmode=verify-full/)
  end

  it "refuses an ssl file option" do
    expect {
      described_class.connect(database: "d", username: "u", sslrootcert: "/etc/ca.pem")
    }.to raise_error(NodeDB::ConnectionError, /does not support TLS/)
  end

  it "allows sslmode=prefer" do
    allow(described_class).to receive(:new).and_return(:conn)

    expect(described_class.connect(database: "d", username: "u", sslmode: "prefer")).to eq(:conn)
  end

  it "keeps the password out of #inspect" do
    conn = described_class.allocate
    conn.instance_variable_set(:@connection_parameters,
      {host: "h", port: 6433, database: "d", username: "u", password: "pw-placeholder-123"})

    expect(conn.inspect).to include("host=h", "username=u")
    expect(conn.inspect).not_to include("pw-placeholder-123")
  end
end
