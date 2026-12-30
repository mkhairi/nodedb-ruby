require "timeout"

RSpec.describe NodeDB::Native::Connection, :integration do
  def self.open_conn
    NodeDB::Native::Connection.connect(
      host: NODEDB_NATIVE_HOST, port: NODEDB_NATIVE_PORT,
      database: NODEDB_DATABASE, username: NODEDB_USER, password: NODEDB_PASSWORD
    )
  end

  # One login for the whole group: NodeDB throttles repeated auth attempts,
  # so opening a fresh connection per example trips the lockout.
  before(:context) { @conn = self.class.open_conn }
  after(:context) { @conn&.close }

  let(:conn) { @conn }

  it "completes the handshake and reports the server version" do
    expect(conn.server_version).to match(/NodeDB/i)
  end

  it "exposes the connect parameters for reconnection" do
    expect(conn.connection_parameters).to include(database: NODEDB_DATABASE, username: NODEDB_USER)
  end

  it "runs a scalar SELECT and returns a PG-shaped Result" do
    result = conn.run("SELECT 1 AS one")
    expect(result).to be_a(NodeDB::Native::Result)
    expect(result.fields).to include("one")
    expect(result.first["one"].to_s).to eq("1")
  end

  it "raises NodeDB::QueryError with the SQLSTATE-ish code on a bad query" do
    expect { conn.run("SELECT * FROM definitely_missing_collection_xyz") }
      .to raise_error(NodeDB::QueryError)
  end

  it "stays usable after a query error" do
    expect(conn.run("SELECT 2 AS two").first["two"].to_s).to eq("2")
  end

  it "round-trips builder-generated DDL + insert + select on a disposable collection" do
    coll = "nv_conn_spec_#{Process.pid}_#{rand(10_000)}"
    conn.run(NodeDB::SQL::Collection.create(coll, columns: ["id TEXT PRIMARY KEY", "name TEXT"]))
    expect(conn.run("INSERT INTO #{coll} (id, name) VALUES ('1', 'ada')").cmd_tuples).to eq(1)
    result = conn.run("SELECT * FROM #{coll}")
    # Native projects the declared columns, same as pgwire.
    expect(result.first["name"]).to eq("ada")
  ensure
    begin
      conn.run(NodeDB::SQL::Collection.drop_if_exists(coll))
    rescue
      nil
    end
  end

  it "supports begin / commit / rollback" do
    expect(conn.begin).to be(true)
    expect(conn.commit).to be(true)
    expect(conn.begin).to be(true)
    expect(conn.rollback).to be(true)
  end

  it "answers ping" do
    expect(conn.ping).to be(true)
  end

  it "feeds NodeDB::SQL builder output over the native transport" do
    expect(conn.run(NodeDB::SQL::Collection.show)).to be_a(NodeDB::Native::Result)
  end

  # A login for this group only: an error here can close the connection.
  describe "requests that fail before they run" do
    before(:context) { @own = self.class.open_conn }
    after(:context) { @own&.close }

    let(:own) { @own.closed? ? (@own = self.class.open_conn) : @own }

    def scalar(conn, sql) = Timeout.timeout(5) { conn.run(sql).first.values.first }

    it "raises the server error for a request it cannot decode, inside a transaction" do
      own.begin

      expect { Timeout.timeout(5) { own.run_params("SELECT $1 AS a", [{1 => "a"}]) } }
        .to raise_error(NodeDB::QueryError, /\A42601: bad request: invalid MessagePack request/)
      expect(own.closed?).to be(false)
      expect(scalar(own, "SELECT 1 AS a")).to eq(1)
      expect(own.commit).to be(true)
    end

    it "goes on with its transaction after a parameter it cannot encode" do
      coll = "nv_encode_spec_#{Process.pid}_#{rand(10_000)}"
      own.run(NodeDB::SQL::Collection.create(coll, columns: ["id TEXT PRIMARY KEY", "name TEXT"]))
      own.begin
      own.run("INSERT INTO #{coll} (id, name) VALUES ('1', 'ada')")

      expect { own.run_params("SELECT $1 AS a", [2**64]) }.to raise_error(RangeError)
      own.run("INSERT INTO #{coll} (id, name) VALUES ('2', 'bob')")
      own.commit

      expect(own.run("SELECT id FROM #{coll}").map { |row| row["id"] }).to contain_exactly("1", "2")
    ensure
      begin
        own.run(NodeDB::SQL::Collection.drop_if_exists(coll))
      rescue
        nil
      end
    end

    it "gives two threads their own results" do
      threads = Array.new(2) { |i| Thread.new { Array.new(50) { scalar(own, "SELECT #{i} AS a") }.uniq } }
      threads.each { |t| t.report_on_exception = false }

      expect(Timeout.timeout(20) { threads.map(&:value) }).to eq([[0], [1]])
    ensure
      threads&.each do |t|
        t.kill.join
      rescue
        nil
      end
    end
  end

  it "logs in without a database name" do
    c = NodeDB::Native::Connection.connect(
      host: NODEDB_NATIVE_HOST, port: NODEDB_NATIVE_PORT,
      database: nil, username: NODEDB_USER, password: NODEDB_PASSWORD
    )
    expect(c.run("SELECT 1 AS one").first["one"].to_s).to eq("1")
  ensure
    c&.close
  end

  it "closes cleanly and reports closed?" do
    c = self.class.open_conn
    c.close
    expect(c.closed?).to be(true)
  end

  it "supports a read_timeout without breaking normal queries" do
    c = NodeDB::Native::Connection.connect(
      host: NODEDB_NATIVE_HOST, port: NODEDB_NATIVE_PORT,
      database: NODEDB_DATABASE, username: NODEDB_USER, password: NODEDB_PASSWORD,
      read_timeout: 5
    )
    expect(c.run("SELECT 1 AS one").first["one"].to_s).to eq("1")
  ensure
    c&.close
  end
end
