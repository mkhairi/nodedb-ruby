require "socket"
require "msgpack"
require "timeout"

RSpec.describe NodeDB::Native::Connection, "request cycle (no daemon)" do
  def open_pair(read_timeout: nil)
    client, server = UNIXSocket.pair
    conn = described_class.allocate
    conn.instance_variable_set(:@socket, client)
    conn.instance_variable_set(:@seq, 0)
    conn.instance_variable_set(:@mutex, Mutex.new)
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

  def error_frame(seq, code: "XX000", message: "boom")
    {"seq" => seq, "status" => 2, "error" => {"code" => code, "message" => message}}
  end

  # A hang fails the example instead of the suite.
  def within(seconds = 2, &block)
    Timeout.timeout(seconds, &block)
  end

  # `join` raises the error of a dead thread, which hides the expectation.
  def stop(threads)
    threads&.each do |t|
      t&.kill&.join
    rescue
      nil
    end
  end

  def read_request
    MessagePack.unpack(NodeDB::Native::Frame.read_frame(@server))
  end

  it "skips a stale frame from an earlier request" do
    conn = open_pair
    send_frame(ok_frame(7, 99))
    send_frame(error_frame(8))
    send_frame(ok_frame(1, 1))

    expect(conn.run("SELECT 1").first["v"]).to eq(1)
    expect(conn.closed?).to be(false)
  end

  it "skips a seq 0 frame that is not an error" do
    conn = open_pair
    send_frame(ok_frame(0, 99))
    send_frame(ok_frame(1, 1))

    expect(conn.run("SELECT 1").first["v"]).to eq(1)
    expect(conn.closed?).to be(false)
  end

  it "raises the seq 0 error for an undecodable request and stays usable" do
    conn = open_pair
    message = "bad request: invalid MessagePack request: Invalid marker: 1"
    send_frame(error_frame(0, code: "42601", message: message))

    expect { within { conn.run("x") } }.to raise_error(NodeDB::QueryError, "42601: #{message}")
    expect(conn.closed?).to be(false)

    send_frame(ok_frame(2, 7))
    expect(within { conn.run("y") }.first["v"]).to eq(7)
  end

  # The server closes the session after each of these. A kill has the same
  # SQLSTATE as an undecodable request.
  {
    "42601" => "session terminated by administrator",
    "57P01" => "session timeout: absolute lifetime exceeded",
    "54000" => "frame rejected: frame size 16777217 exceeds maximum 16777216"
  }.each do |code, message|
    it "raises a connection error for the seq 0 error #{code} that ends the session" do
      conn = open_pair
      send_frame(partial_frame(1, 1))
      send_frame(error_frame(0, code: code, message: message))

      expect { within { conn.run("x") } }
        .to raise_error(NodeDB::ConnectionError, "native session ended: #{code}: #{message}")
      expect(conn.closed?).to be(true)
    end
  end

  it "stays usable after a parameter it cannot encode, and sends nothing" do
    conn = open_pair

    expect { conn.run_params("SELECT $1", [2**64]) }.to raise_error(RangeError)
    expect(conn.closed?).to be(false)
    expect(@server.read_nonblock(1, exception: false)).to eq(:wait_readable)

    send_frame(ok_frame(2, 7))
    expect(within { conn.run("y") }.first["v"]).to eq(7)
  end

  it "refuses a request over the frame limit, and sends nothing" do
    conn = open_pair
    limit = NodeDB::Native::Frame::MAX_FRAME_SIZE

    expect { within { conn.run("x" * limit) } }
      .to raise_error(NodeDB::QueryError, /request too large: 167772\d\d bytes, the limit is #{limit} bytes/)
    expect(conn.closed?).to be(false)
    expect(@server.read_nonblock(1, exception: false)).to eq(:wait_readable)
  end

  it "sends the request of a second thread after the response to the first" do
    conn = open_pair
    threads = Array.new(2) { |i| Thread.new { conn.run(i.to_s).first["v"] } }

    within do
      2.times do
        _op, seq, (_disc, fields) = read_request
        # The other thread is blocked, so no second request arrives.
        expect(@server.wait_readable(0.2)).to be_nil
        send_frame(ok_frame(seq, Integer(fields[NodeDB::Native::Protocol::FID_SQL])))
      end
      expect(threads.map(&:value)).to eq([0, 1])
    end
  ensure
    stop(threads)
  end

  it "closes and frees the lock when Timeout interrupts a call" do
    conn = open_pair

    expect { within(0.2) { conn.run("x") } }.to raise_error(Timeout::Error)
    expect(conn.closed?).to be(true)
    # A held lock raises ThreadError or hangs here.
    expect { within { conn.run("y") } }.to raise_error(NodeDB::ConnectionError, /connection lost/)
  end

  it "keeps the connection of the thread at work when a waiting call times out" do
    conn = open_pair
    worker = Thread.new { conn.run("x").first["v"] }
    within { read_request }

    expect { within(0.2) { conn.run("y") } }.to raise_error(Timeout::Error)
    expect(conn.closed?).to be(false)

    send_frame(ok_frame(1, 7))
    expect(within { worker.value }).to eq(7)
  ensure
    stop([worker])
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

# The client sets TCP_NODELAY on both connect paths.
RSpec.describe NodeDB::Native::Connection, "socket options (no daemon)" do
  after do
    @thread&.kill&.join
    @listener&.close
  end

  def start_reply_server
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
        described_class.connect(host: "127.0.0.1", port: start_reply_server,
          database: "d", username: "u", password: "p", connect_timeout: connect_timeout)
      end

      after { conn.close }

      it "sets TCP_NODELAY" do
        socket = conn.instance_variable_get(:@socket)

        expect(socket.getsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY).bool).to be(true)
      end
    end
  end
end

# The usual kill: the server writes the reason and closes while the client is
# idle. The client finds both when it sends its next request. This needs TCP: a
# write to a closed UNIXSocket fails at once.
RSpec.describe NodeDB::Native::Connection, "killed while idle (no daemon)" do
  after do
    @thread&.kill&.join
    @listener&.close
  end

  # Answers the login, then ends the session when `kill` gets a value.
  def start_killing_server(kill)
    @listener = TCPServer.new("127.0.0.1", 0)
    @thread = Thread.new do
      sock = @listener.accept
      sock.read(16)
      sock.write([NodeDB::Native::Frame::HELLO_ACK_MAGIC, 1, 0, 0, 0, 0].pack("NnNNCC"))
      NodeDB::Native::Frame.read_frame(sock)
      NodeDB::Native::Frame.write_frame(sock, MessagePack.pack({"seq" => 1, "status" => 0}))
      kill.pop
      error = {"code" => "42601", "message" => "session terminated by administrator"}
      NodeDB::Native::Frame.write_frame(sock, MessagePack.pack({"seq" => 0, "status" => 2, "error" => error}))
    ensure
      sock&.close
    end
    @listener.addr[1]
  end

  it "raises a connection error with the reason on the next request" do
    kill = Queue.new
    conn = described_class.connect(host: "127.0.0.1", port: start_killing_server(kill),
      database: "d", username: "u", password: "p")
    kill << true
    @thread.join

    expect { Timeout.timeout(2) { conn.run("SELECT 1") } }.to raise_error(NodeDB::ConnectionError,
      "native session ended: 42601: session terminated by administrator")
    expect(conn.closed?).to be(true)
  ensure
    conn&.close
  end
end

RSpec.describe NodeDB::Native::Connection, "connect_timeout (no daemon)" do
  after do
    @thread&.kill&.join
    @listener&.close
  end

  # Accepts, waits, sends the handshake reply, then never answers the login.
  def start_stalled_server(handshake_delay: 0)
    @listener = TCPServer.new("127.0.0.1", 0)
    @thread = Thread.new do
      sock = @listener.accept
      sock.read(16)
      sleep handshake_delay
      sock.write([NodeDB::Native::Frame::HELLO_ACK_MAGIC, 1, 0, 0, 0, 0].pack("NnNNCC"))
      sleep
    ensure
      sock&.close
    end
    @listener.addr[1]
  end

  def connect(port, **opts)
    Timeout.timeout(3) do
      described_class.connect(host: "127.0.0.1", port: port, database: "d", username: "u", password: "p", **opts)
    end
  end

  def elapsed
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
  end

  it "covers the login" do
    port = start_stalled_server

    expect { connect(port, connect_timeout: 0.3) }.to raise_error(NodeDB::TimeoutError)
  end

  it "is one deadline, not one for each step" do
    port = start_stalled_server(handshake_delay: 0.6)

    seconds = elapsed do
      expect { connect(port, connect_timeout: 1) }.to raise_error(NodeDB::TimeoutError)
    end
    expect(seconds).to be_between(0.9, 1.4)
  end

  it "keeps a shorter read_timeout for the login" do
    port = start_stalled_server

    seconds = elapsed do
      expect { connect(port, connect_timeout: 2, read_timeout: 0.2) }.to raise_error(NodeDB::TimeoutError)
    end
    expect(seconds).to be < 1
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
