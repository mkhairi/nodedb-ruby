require "spec_helper"
require "nodedb/sql/vector"
require "securerandom"

RSpec.describe NodeDB::SQL::Vector do
  describe ".search" do
    it "renders a basic vector SEARCH" do
      sql = described_class.search(table: "t", column: "c", embedding: [1, 2], limit: 5)

      expect(sql).to eq("SEARCH t USING VECTOR(c, ARRAY[1.0, 2.0], 5)")
    end

    it "accepts numeric strings" do
      sql = described_class.search(table: "t", column: "c", embedding: ["0.5", 1], limit: 5)

      expect(sql).to include("ARRAY[0.5, 1.0]")
    end

    it "rejects nil values" do
      expect {
        described_class.search(table: "t", column: "c", embedding: [0.1, nil], limit: 5)
      }.to raise_error(ArgumentError, /embedding/)
    end

    it "rejects non-numeric strings" do
      expect {
        described_class.search(table: "t", column: "c", embedding: ["abc"], limit: 5)
      }.to raise_error(ArgumentError, /embedding/)
    end

    it "rejects NaN and Infinity" do
      [Float::NAN, Float::INFINITY].each do |bad|
        expect {
          described_class.search(table: "t", column: "c", embedding: [bad], limit: 5)
        }.to raise_error(ArgumentError, /embedding/)
      end
    end

    it "rejects an empty embedding" do
      expect {
        described_class.search(table: "t", column: "c", embedding: [], limit: 5)
      }.to raise_error(ArgumentError, /embedding/)
    end

    it "coerces limit with #to_i" do
      sql = described_class.search(table: "t", column: "c", embedding: [1.0], limit: "5")

      expect(sql).to end_with("5)")
    end

    it "renders a filtered search as the SELECT that SEARCH rewrites into" do
      sql = described_class.search(table: "t", column: "c", embedding: [1.0, 2.0],
        limit: 5, filter: "active = true")

      expect(sql).to eq("SELECT * FROM t WHERE (active = true) " \
                        "ORDER BY vector_distance(c, ARRAY[1.0, 2.0]) LIMIT 5")
    end

    it "omits WHERE when filter is nil" do
      sql = described_class.search(table: "t", column: "c", embedding: [1.0], limit: 5)

      expect(sql).not_to include("WHERE")
    end
  end

  describe ".search with a filter against NodeDB" do
    def port_up?(port)
      require "socket"
      Socket.tcp(NODEDB_NATIVE_HOST, port, connect_timeout: 1) { true }
    rescue
      false
    end

    def rows(conn, sql)
      conn.respond_to?(:run) ? conn.run(sql).to_a : conn.exec(sql).to_a
    end

    collections = {
      "schemaless" => ["CREATE COLLECTION %<t>s",
        "CREATE VECTOR INDEX idx_%<t>s ON %<t>s METRIC l2 DIM 3"],
      "document_strict" => ["CREATE COLLECTION %<t>s (id TEXT PRIMARY KEY, topic TEXT, embedding VECTOR(3)) " \
                            "WITH (engine='document_strict')",
        "CREATE VECTOR INDEX idx_%<t>s ON %<t>s (embedding) METRIC l2 DIM 3"]
    }

    {pg: 6432, native: NODEDB_NATIVE_PORT}.each do |protocol, port|
      collections.each do |kind, ddl|
        it "returns the nearest matching rows on a #{kind} collection over #{protocol}" do
          skip "NodeDB port #{port} unreachable" unless port_up?(port)

          conn = NodeDB::Connection.connect(
            host: NODEDB_NATIVE_HOST, port: port,
            dbname: NODEDB_DATABASE, user: NODEDB_USER, password: NODEDB_PASSWORD,
            protocol: protocol
          )
          table = "vector_filter_#{SecureRandom.hex(4)}"
          ddl.each { |statement| rows(conn, format(statement, t: table)) }
          {"a_near" => "1.0", "b_near" => "1.1", "a_far" => "5.0"}.each do |id, x|
            rows(conn, "INSERT INTO #{table} (id, embedding, topic) " \
                       "VALUES ('#{id}', ARRAY[#{x}, 0.0, 0.0], '#{id[0]}')")
          end

          result = rows(conn, described_class.search(table: table, column: "embedding",
            embedding: [1.0, 0.0, 0.0], limit: 2, filter: "topic = 'a'"))

          expect(result.map { |r| r["id"] }).to eq(%w[a_near a_far])
          # vector_distance returns squared L2: (5.0 - 1.0)**2 = 16.
          expect(result.map { |r| Float(r["distance"]) }).to eq([0.0, 16.0])
          expect(result.map { |r| r["_surrogate"] }).to all(be_truthy)
        ensure
          # PURGE: a soft-dropped document_strict collection can stop the server from restarting.
          begin
            rows(conn, "DROP COLLECTION #{table} PURGE") if conn && table
          rescue
            nil
          end
          conn&.close
        end
      end
    end
  end
end
