module NodeDB
  # Typed schema introspection over NodeDB's DESCRIBE / SHOW COLLECTIONS.
  #
  #   NodeDB::Schema.columns(conn, "articles")
  #   # => [#<Column name="id" type="TEXT" pg_type="text" oid=25
  #   #             nullable=false primary_key=true>, ...]
  #   NodeDB::Schema.collections(conn)  # => ["articles", ...]
  #
  # Reads the primary key from the "PRIMARY KEY" in a DESCRIBE type. Hides
  # internal columns unless `internal: true`: `__`-prefixed rows and the
  # `document JSON` row a schemaless collection reports.
  #
  # Works on either transport — pass anything that responds to
  # exec(sql) (PG::Connection) or run(sql) (Native::Connection).
  module Schema
    Column = Data.define(:name, :type, :pg_type, :oid, :nullable, :primary_key)

    def self.columns(conn, collection, internal: false)
      normalize(query(conn, SQL::Collection.describe(collection.to_s)), internal: internal)
    end

    # Pure normalization of raw DESCRIBE rows
    # ({"field" =>, "type" =>, "nullable" =>} hashes) into Column
    # records — for adapters that fetch DESCRIBE through their own
    # connection machinery.
    def self.normalize(rows, internal: false)
      unless internal
        schemaless = rows.any? { |r| r["field"] == "__storage" && r["type"] == "document_schemaless" }
        rows = rows.reject do |r|
          r["field"].to_s.start_with?("__") || (schemaless && r["field"] == "document" && r["type"] == "JSON")
        end
      end

      rows.map do |r|
        primary = r["type"].to_s.upcase.include?("PRIMARY KEY")
        raw_type = r["type"].to_s.sub(/\s+PRIMARY KEY\z/i, "")
        pg_type, oid = TypeMap.resolve(raw_type)
        nullable = !primary && r["nullable"].to_s == "true"

        Column.new(name: r["field"].to_s, type: raw_type, pg_type: pg_type, oid: oid,
          nullable: nullable, primary_key: primary)
      end
    end

    def self.collections(conn)
      query(conn, SQL::Collection.show).map { |r| r["name"] }
    end

    def self.query(conn, sql)
      result = conn.respond_to?(:exec) ? conn.exec(sql) : conn.run(sql)
      result.to_a
    end
    private_class_method :query
  end
end
