require "socket"

module NodeDB
  module Native
    # A single connection to NodeDB over the native binary protocol
    # (TCP, MessagePack-framed, default port 6433). No pg / libpq.
    #
    #   conn = NodeDB::Native::Connection.connect(
    #     database: "default", username: "nodedb", password: "secret")
    #   conn.run("SELECT 1").to_a
    class Connection
      DEFAULT_PORT = 6433
      SSL_DEMANDING_MODES = %w[require verify-ca verify-full].freeze
      SSL_FILE_OPTIONS = %i[sslcert sslkey sslrootcert].freeze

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
        @socket =
          if connect_timeout
            Socket.tcp(host, port, connect_timeout: connect_timeout)
          else
            TCPSocket.new(host, port)
          end
        @socket.sync = true if @socket.respond_to?(:sync=)
        @socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
        @quick_ack = Socket.const_defined?(:TCP_QUICKACK) # Linux only

        @socket.write(Frame.hello_payload)
        handshake_deadline = connect_timeout && Process.clock_gettime(Process::CLOCK_MONOTONIC) + connect_timeout
        ack = Frame.read_handshake_ack(@socket, deadline: handshake_deadline)
        @server_version = ack.server_version
        @capabilities = ack.capabilities
        @limits = ack.limits

        authenticate(username, password, database)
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

      def authenticate(username, password, database)
        fields = {
          Protocol::FID_AUTH => Protocol.encode_auth(username: username, password: password),
          Protocol::FID_DATABASE => database
        }
        resp = send_op(Protocol::OP_AUTH, fields)
        return if resp.ok?

        raise NodeDB::ConnectionError, "native auth failed: #{resp.error_message}"
      end

      def next_seq
        @seq += 1
      end

      def send_op(op, fields)
        seq = next_seq
        clean = false
        Frame.write_frame(@socket, Protocol.encode_request(op: op, seq: seq, fields: fields))
        deadline = @read_timeout && Process.clock_gettime(Process::CLOCK_MONOTONIC) + @read_timeout
        resp = read_response(seq, deadline)
        clean = true
        resp
      rescue SystemCallError, IOError => e
        raise NodeDB::ConnectionError, "native connection lost: #{e.message}"
      ensure
        # Any exit that did not read a full response leaves unread bytes on
        # the socket. Close it so no later request reads them.
        discard_socket unless clean
      end

      def discard_socket
        @socket.close if @socket && !@socket.closed?
      rescue IOError
        nil
      end

      # NodeDB sends the length and the payload of a reply as two segments,
      # without TCP_NODELAY. The payload waits for the ACK of the length, and
      # Linux delays that ACK by about 40 ms. The kernel clears this option
      # on its own, so each read sets it again.
      def quick_ack
        @socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_QUICKACK, 1) if @quick_ack
      end

      # Collapse a Partial (streamed) response into one Response. Frames for
      # another seq are stale leftovers of an earlier request: skip them, as
      # the reference client does. An error terminal frame wins over any
      # partial rows already received.
      def read_response(seq, deadline = nil)
        acc = nil
        loop do
          quick_ack
          resp = Protocol.decode_response(Frame.read_frame(@socket, deadline: deadline))
          next unless resp.seq == seq
          return resp if resp.error?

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

        raise NodeDB::QueryError,
          [resp.error_code, resp.error_message].compact.join(": ")
      end
    end
  end
end
