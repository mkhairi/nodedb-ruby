require "socket"

module NodeDB
  module Native
    # A single connection to NodeDB over the native binary protocol
    # (TCP, MessagePack-framed, default port 6433). No pg / libpq.
    #
    #   conn = NodeDB::Native::Connection.connect(
    #     database: "default", username: "nodedb", password: "secret")
    #   conn.run("SELECT 1").to_a
    #
    # Threads can share a connection. They take turns, one request at a time.
    # They also share its transaction and its session parameters.
    class Connection
      DEFAULT_PORT = 6433
      SSL_DEMANDING_MODES = %w[require verify-ca verify-full].freeze
      SSL_FILE_OPTIONS = %i[sslcert sslkey sslrootcert].freeze

      # How the server starts the error for a request it cannot decode. It is
      # the only seq 0 error after which the server keeps the session open. The
      # SQLSTATE cannot tell: a killed session has the same one, 42601.
      UNDECODABLE_REQUEST = "bad request: invalid MessagePack request"

      attr_reader :server_version, :capabilities, :limits, :connection_parameters

      def self.connect(database:, username:, host: "localhost", port: DEFAULT_PORT,
        password: nil, connect_timeout: nil, read_timeout: nil, **opts)
        refuse_tls!(opts)
        new(host: host, port: port, database: database, username: username,
          password: password, connect_timeout: connect_timeout, read_timeout: read_timeout)
      end

      # The native protocol has no TLS. Refuse options that demand it rather
      # than send the password in cleartext. Other unknown options stay ignored.
      def self.refuse_tls!(opts)
        mode = opts[:sslmode].to_s
        return unless SSL_DEMANDING_MODES.include?(mode) || SSL_FILE_OPTIONS.any? { |k| opts[k] }

        raise NodeDB::ConnectionError,
          "native transport does not support TLS: connection refused because " \
          "sslmode=#{mode.empty? ? "(unset)" : mode} or an ssl file option demands it. " \
          "Use protocol: :pg for TLS, or remove the ssl* options."
      end
      private_class_method :refuse_tls!

      def initialize(host:, port:, database:, username:, password:, connect_timeout: nil, read_timeout: nil)
        @connection_parameters = {
          host: host, port: port, database: database,
          username: username, password: password, connect_timeout: connect_timeout,
          read_timeout: read_timeout
        }
        @read_timeout = read_timeout
        @seq = 0
        @mutex = Mutex.new
        # One deadline for the TCP connect, the handshake and the login.
        deadline = deadline_in(connect_timeout)
        @socket =
          if connect_timeout
            Socket.tcp(host, port, open_timeout: connect_timeout)
          else
            TCPSocket.new(host, port)
          end
        @socket.sync = true if @socket.respond_to?(:sync=)
        @socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)

        @socket.write(Frame.hello_payload)
        ack = Frame.read_handshake_ack(@socket, deadline: deadline)
        @server_version = ack.server_version
        @capabilities = ack.capabilities
        @limits = ack.limits

        authenticate(username, password, database, deadline)
      rescue NodeDB::Error
        discard_socket
        raise
      rescue SystemCallError, IOError, SocketError => e
        discard_socket
        raise NodeDB::ConnectionError, "native connect failed: #{e.message}"
      end

      def run(sql)
        to_result(send_op(Protocol::OP_SQL, {Protocol::FID_SQL => sql}))
      end
      alias_method :exec, :run
      alias_method :query, :run
      alias_method :execute, :run

      def run_params(sql, params = [])
        fields = {Protocol::FID_SQL => sql}
        unless params.nil? || params.empty?
          fields[Protocol::FID_SQL_PARAMS] = params.map { |p| Protocol.encode_value(p) }
        end
        to_result(send_op(Protocol::OP_SQL, fields))
      end
      alias_method :exec_params, :run_params

      def begin
        check(send_op(Protocol::OP_BEGIN, {}))
      end

      def commit
        check(send_op(Protocol::OP_COMMIT, {}))
      end

      def rollback
        check(send_op(Protocol::OP_ROLLBACK, {}))
      end

      def set_param(key, value)
        check(send_op(Protocol::OP_SET,
          {Protocol::FID_KEY => key, Protocol::FID_VALUE => value}))
      end

      def show_param(key)
        resp = send_op(Protocol::OP_SHOW, {Protocol::FID_KEY => key})
        raise_if_error(resp)
        resp.rows.dig(0, 0)
      end

      def ping
        check(send_op(Protocol::OP_PING, {}))
      end

      def close
        @socket.close unless @socket.closed?
      rescue IOError
        nil
      end

      def closed?
        @socket.closed?
      end

      # Ruby's default #inspect prints every ivar, including the password.
      def inspect
        params = @connection_parameters || {}
        "#<#{self.class.name} host=#{params[:host]} port=#{params[:port]} " \
          "database=#{params[:database]} username=#{params[:username]}>"
      end

      private

      def authenticate(username, password, database, deadline)
        # Without the database field, NodeDB selects the default database of the login, or else "default".
        fields = {
          Protocol::FID_AUTH => Protocol.encode_auth(username: username, password: password),
          Protocol::FID_DATABASE => database
        }.compact
        resp = send_op(Protocol::OP_AUTH, fields, deadline)
        return if resp.ok?

        raise NodeDB::ConnectionError, "native auth failed: #{resp.error_message}"
      end

      def next_seq
        @seq += 1
      end

      def deadline_in(seconds)
        seconds && Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      end

      # The lock covers the request and its response, so threads that share the
      # connection take turns. The request is encoded and checked before the
      # first byte goes out: an error there leaves the connection as it was.
      def send_op(op, fields, deadline = nil)
        @mutex.synchronize do
          seq = next_seq
          request = Protocol.encode_request(op: op, seq: seq, fields: fields)
          if request.bytesize > Frame::MAX_FRAME_SIZE
            raise NodeDB::QueryError, "native request too large: #{request.bytesize} bytes, " \
              "the limit is #{Frame::MAX_FRAME_SIZE} bytes"
          end

          exchange(seq, request, deadline)
        end
      end

      def exchange(seq, request, deadline)
        clean = false
        Frame.write_frame(@socket, request)
        resp = read_response(seq, [deadline, deadline_in(@read_timeout)].compact.min)
        # A lost connection, not a failed query: the caller must reconnect.
        raise NodeDB::ConnectionError, "native session ended: #{error_text(resp)}" if session_ended?(resp)

        clean = true
        resp
      rescue SystemCallError, IOError => e
        raise NodeDB::ConnectionError, "native connection lost: #{e.message}"
      ensure
        # Any exit that did not read a full response leaves unread bytes on
        # the socket. Close it so no later request reads them.
        discard_socket unless clean
      end

      # A seq 0 error is about the session, not about one request. The server
      # closes the session after each of them but one.
      def session_ended?(resp)
        resp.error? && resp.seq == 0 && !resp.error_message.to_s.start_with?(UNDECODABLE_REQUEST)
      end

      def discard_socket
        @socket.close if @socket && !@socket.closed?
      rescue IOError
        nil
      end

      # Collapse a Partial (streamed) response into one Response. Frames for
      # another seq are stale leftovers of an earlier request: skip them, as
      # the reference client does. An error terminal frame wins over any
      # partial rows already received. So does a seq 0 error: the server sends
      # it when it cannot name the request, and no other answer follows.
      def read_response(seq, deadline = nil)
        acc = nil
        loop do
          resp = Protocol.decode_response(Frame.read_frame(@socket, deadline: deadline))
          return resp if resp.error? && [seq, 0].include?(resp.seq)
          next unless resp.seq == seq

          if resp.partial?
            acc ? acc.rows.concat(resp.rows) : (acc = resp)
            next
          end

          return resp unless acc

          acc.rows.concat(resp.rows)
          acc.status = Protocol::STATUS_OK
          acc.rows_affected = resp.rows_affected if resp.rows_affected
          return acc
        end
      end

      def to_result(resp)
        raise_if_error(resp)
        Result.new(
          columns: resp.columns || [],
          rows: resp.rows || [],
          rows_affected: resp.rows_affected || 0
        )
      end

      def check(resp)
        raise_if_error(resp)
        true
      end

      def raise_if_error(resp)
        return unless resp.error?

        raise NodeDB::QueryError, error_text(resp)
      end

      def error_text(resp)
        [resp.error_code, resp.error_message].compact.join(": ")
      end
    end
  end
end
