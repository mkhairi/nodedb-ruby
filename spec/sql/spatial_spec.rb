require "spec_helper"
require "securerandom"
require "nodedb/sql/spatial"

RSpec.describe NodeDB::SQL::Spatial do
  describe ".within_distance" do
    it "renders ST_DWithin with lon before lat inside ST_Point" do
      sql = described_class.within_distance(column: "geo", lat: 3.1, lon: 101.7, meters: 500)

      expect(sql).to eq("ST_DWithin(geo, ST_Point(101.7, 3.1), 500.0)")
    end
  end

  describe ".distance_expr" do
    it "renders ST_Distance with lon before lat, aliased :distance by default" do
      sql = described_class.distance_expr(column: "geo", lat: 3.1, lon: 101.7)

      expect(sql).to eq("ST_Distance(geo, ST_Point(101.7, 3.1)) AS distance")
    end

    it "uses a custom alias when as: is given" do
      sql = described_class.distance_expr(column: "geo", lat: 3.1, lon: 101.7, as: :dist)

      expect(sql).to eq("ST_Distance(geo, ST_Point(101.7, 3.1)) AS dist")
    end
  end

  describe ".bbox_filter" do
    it "renders ST_Intersects against a four-argument ST_MakeEnvelope" do
      sql = described_class.bbox_filter(column: "geo", min_lon: 100.0, min_lat: 1.0,
        max_lon: 102.0, max_lat: 4.0)

      expect(sql).to eq("ST_Intersects(geo, ST_MakeEnvelope(100.0, 1.0, 102.0, 4.0))")
    end
  end

  describe ".bbox_filter against NodeDB" do
    def port_up?(port)
      require "socket"
      Socket.tcp(NODEDB_NATIVE_HOST, port, connect_timeout: 1) { true }
    rescue
      false
    end

    def run(conn, sql)
      conn.respond_to?(:run) ? conn.run(sql) : conn.exec(sql)
    end

    def with_shapes(protocol, port, shapes)
      skip "NodeDB port #{port} unreachable" unless port_up?(port)

      conn = NodeDB::Connection.connect(
        host: NODEDB_NATIVE_HOST, port: port,
        dbname: NODEDB_DATABASE, user: NODEDB_USER, password: NODEDB_PASSWORD,
        protocol: protocol
      )
      table = "spatial_bbox_#{SecureRandom.hex(4)}"
      run(conn, "CREATE COLLECTION #{table} (id TEXT PRIMARY KEY, geom GEOMETRY) WITH (engine='spatial')")
      shapes.each do |id, wkt|
        run(conn, "INSERT INTO #{table} (id, geom) VALUES ('#{id}', ST_GeomFromText('#{wkt}'))")
      end
      yield conn, table
    ensure
      begin
        run(conn, "DROP COLLECTION #{table} PURGE") if conn && table
      rescue
        nil
      end
      conn&.close
    end

    {pg: NODEDB_PG_PORT, native: NODEDB_NATIVE_PORT}.each do |protocol, port|
      it "loads the shapes that touch the box over #{protocol}" do
        shapes = {
          "inside" => "POINT(101 3)",
          "edge" => "POINT(100 3)",
          "outside" => "POINT(110 3)",
          "line_across" => "LINESTRING(99 3, 101 3)",
          # Its bounding box overlaps the box. The line itself does not.
          "line_past_corner" => "LINESTRING(99 3, 101 5.5)"
        }
        with_shapes(protocol, port, shapes) do |conn, table|
          filter = described_class.bbox_filter(column: "geom", min_lon: 100, min_lat: 2, max_lon: 102, max_lat: 4)
          result = run(conn, "SELECT id FROM #{table} WHERE #{filter}")

          expect(result.map { |r| r["id"] }).to match_array(%w[inside edge line_across])
        end
      end

      it "loads a point in a box with negative coordinates over #{protocol}" do
        shapes = {"inside" => "POINT(-73.95 40.75)", "outside" => "POINT(-75 40.75)"}
        with_shapes(protocol, port, shapes) do |conn, table|
          filter = described_class.bbox_filter(column: "geom", min_lon: -74.0, min_lat: 40.7,
            max_lon: -73.9, max_lat: 40.8)
          result = run(conn, "SELECT id FROM #{table} WHERE #{filter}")

          expect(result.map { |r| r["id"] }).to eq(%w[inside])
        end
      end
    end
  end
end
