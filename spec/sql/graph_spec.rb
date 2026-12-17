require "spec_helper"
require "nodedb/sql/graph"
require "json"
require "securerandom"

RSpec.describe NodeDB::SQL::Graph do
  describe ".delete_edge" do
    it "renders the IN-clause form current upstream requires" do
      sql = described_class.delete_edge(
        from: "'alice'", to: "'bob'", type: "'knows'", in_collection: "social"
      )

      expect(sql).to eq("GRAPH DELETE EDGE IN social FROM 'alice' TO 'bob' TYPE 'knows'")
    end
  end

  describe ".traverse" do
    it "renders the IN-clause form with DIRECTION both by default" do
      sql = described_class.traverse(from: "'alice'", depth: 2, in_collection: "social")

      expect(sql).to eq("GRAPH TRAVERSE IN social FROM 'alice' DEPTH 2 DIRECTION both")
    end

    it "maps each direction to the word NodeDB accepts" do
      words = %i[both inbound in outbound out].to_h do |direction|
        sql = described_class.traverse(from: "'a'", depth: 1, direction: direction, in_collection: "g")
        [direction, sql[/DIRECTION (\w+)\z/, 1]]
      end

      expect(words).to eq(both: "both", inbound: "in", in: "in", outbound: "out", out: "out")
    end

    it "accepts a direction in any case, as a symbol or a string" do
      dirs = [:OUT, "BOTH", "Inbound"].map do |direction|
        described_class.traverse(from: "'a'", depth: 1, direction: direction, in_collection: "g")[/DIRECTION (\w+)\z/, 1]
      end

      expect(dirs).to eq(%w[out both in])
    end

    it "rejects an unknown direction" do
      expect {
        described_class.traverse(from: "'a'", depth: 1, direction: :sideways, in_collection: "g")
      }.to raise_error(ArgumentError, /direction must be one of/)
    end

    it "returns the neighbours each direction names", :integration do
      conn = NodeDB::Connection.connect(
        host: NODEDB_NATIVE_HOST, port: NODEDB_NATIVE_PORT,
        dbname: NODEDB_DATABASE, user: NODEDB_USER, password: NODEDB_PASSWORD,
        protocol: :native
      )
      coll = "graph_dir_#{SecureRandom.hex(4)}"
      conn.run("CREATE COLLECTION #{coll}")
      conn.run(described_class.insert_edge(from: "'u1'", to: "'u2'", type: "'k'", properties_json: "'{}'", in_collection: "'#{coll}'"))
      conn.run(described_class.insert_edge(from: "'u3'", to: "'u1'", type: "'k'", properties_json: "'{}'", in_collection: "'#{coll}'"))

      reached = %i[both inbound outbound].to_h do |direction|
        result = conn.run(described_class.traverse(from: "'u1'", depth: 1, direction: direction, in_collection: "'#{coll}'")).first["result"]
        result = JSON.parse(result) if result.is_a?(String)
        [direction, result["nodes"].map { |n| n["id"] }.sort - ["u1"]]
      end

      expect(reached).to eq(both: %w[u2 u3], inbound: %w[u3], outbound: %w[u2])
    ensure
      conn&.run(NodeDB::SQL::Collection.drop_if_exists(coll))
      conn&.close
    end
  end

  describe ".algo" do
    it "renders scalar options uppercased and stringified" do
      sql = described_class.algo(table: "users", algo: :pagerank, damping: 0.85, iterations: 20)

      expect(sql).to eq("GRAPH ALGO PAGERANK ON users DAMPING 0.85 ITERATIONS 20")
    end

    it "JSON-encodes Hash options so PERSONALIZATION matches NodeDB syntax" do
      sql = described_class.algo(
        table: "'users'",
        algo: :pagerank,
        damping: 0.85,
        personalization: {"alice" => 1.0, "bob" => 0.5}
      )

      expect(sql).to eq(
        %(GRAPH ALGO PAGERANK ON 'users' DAMPING 0.85 PERSONALIZATION {"alice":1.0,"bob":0.5})
      )
    end

    it "JSON-encodes Array options" do
      sql = described_class.algo(table: "g", algo: :pagerank, seeds: %w[a b])

      expect(sql).to eq(%(GRAPH ALGO PAGERANK ON g SEEDS ["a","b"]))
    end

    # Names with characters that NodeDB reads as syntax, and names that guard
    # the escape itself.
    {
      "o'neil" => '"o\u0027neil"',
      "a}b{c" => '"a\u007db\u007bc"',
      "a[1]" => '"a\u005b1\u005d"',
      "f(x)" => '"f\u0028x)"',
      'say "hi"' => '"say \u0022hi\u0022"',
      "end\\" => '"end\\\\"',
      'a\\"b' => '"a\\\\\u0022b"',
      'a\\u007db' => '"a\\\\u007db"'
    }.each do |name, json|
      it "escapes the node name #{name} and keeps the same JSON value" do
        hash = described_class.algo(table: "g", algo: :pagerank, personalization: {name => 1.0})
        list = described_class.algo(table: "g", algo: :pagerank, seeds: [name])

        expect(hash).to eq("GRAPH ALGO PAGERANK ON g PERSONALIZATION {#{json}:1.0}")
        expect(list).to eq("GRAPH ALGO PAGERANK ON g SEEDS [#{json}]")
        expect(JSON.parse("[#{json}]")).to eq([name])
      end
    end

    it "ranks a seed whose name has characters that NodeDB reads as syntax", :integration do
      conn = NodeDB::Connection.connect(
        host: NODEDB_NATIVE_HOST, port: NODEDB_NATIVE_PORT,
        dbname: NODEDB_DATABASE, user: NODEDB_USER, password: NODEDB_PASSWORD,
        protocol: :native
      )
      coll = "graph_algo_#{SecureRandom.hex(4)}"
      conn.run("CREATE COLLECTION #{coll}")
      names = ["o'neil", "a}b", "a{b", 'say "hi"', "end\\", "a[1]", "f(x)"]
      names.each do |name|
        conn.run(described_class.insert_edge(
          from: "'#{name.gsub("'", "''")}'", to: "'hub'", type: "'knows'", properties_json: "'{}'", in_collection: "'#{coll}'"
        ))
      end

      ranked = names.map do |name|
        sql = described_class.algo(table: coll, algo: :pagerank, personalization: {name => 1.0}, iterations: 5)
        conn.run(sql).reject { |row| row["node_id"] == "hub" }.max_by { |row| row["rank"].to_f }["node_id"]
      end

      expect(ranked).to eq(names)
    ensure
      conn&.run(NodeDB::SQL::Collection.drop_if_exists(coll))
      conn&.close
    end

    it "strips trailing whitespace when no options are passed" do
      sql = described_class.algo(table: "g", algo: :pagerank)

      expect(sql).to eq("GRAPH ALGO PAGERANK ON g")
    end
  end

  describe ".stats" do
    it "renders the tenant-wide compact form by default" do
      expect(described_class.stats).to eq("SHOW GRAPH STATS")
    end

    it "scopes to a single collection when collection is passed pre-quoted" do
      expect(described_class.stats(collection: "'social_nodes'"))
        .to eq("SHOW GRAPH STATS 'social_nodes'")
    end

    it "appends VERBOSE for the per-label-per-collection projection" do
      expect(described_class.stats(verbose: true))
        .to eq("SHOW GRAPH STATS VERBOSE")
    end

    it "appends AS OF SYSTEM TIME with the integer millisecond timestamp" do
      expect(described_class.stats(as_of: 1_700_000_000_000))
        .to eq("SHOW GRAPH STATS AS OF SYSTEM TIME 1700000000000")
    end

    it "combines collection + verbose + as_of in NodeDB-accepted ordering" do
      expect(described_class.stats(collection: "'g'", verbose: true, as_of: 100))
        .to eq("SHOW GRAPH STATS 'g' VERBOSE AS OF SYSTEM TIME 100")
    end
  end
end
