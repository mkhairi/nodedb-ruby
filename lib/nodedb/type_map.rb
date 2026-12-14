module NodeDB
  module TypeMap
    # Maps NodeDB column type names to [pg_type_string, pg_oid].
    # OIDs match the pg_type entries NodeDB exposes via pgwire.
    MAP = {
      "TEXT" => ["text", 25],
      "VARCHAR" => ["character varying", 1043],
      "FLOAT" => ["double precision", 701],
      "FLOAT4" => ["real", 700],
      "FLOAT8" => ["double precision", 701],
      "DOUBLE" => ["double precision", 701],
      "DOUBLE PRECISION" => ["double precision", 701],
      "INTEGER" => ["integer", 23],
      "INT" => ["integer", 23],
      "INT4" => ["integer", 23],
      "INT2" => ["smallint", 21],
      "SMALLINT" => ["smallint", 21],
      "INT8" => ["bigint", 20],
      "BIGINT" => ["bigint", 20],
      "BOOLEAN" => ["boolean", 16],
      "BOOL" => ["boolean", 16],
      "TIMESTAMP" => ["timestamp without time zone", 1114],
      "TIMESTAMP TIME_KEY" => ["timestamp without time zone", 1114],
      "BIGINT TIME_KEY" => ["bigint", 20],
      "TIMESTAMPTZ" => ["timestamp with time zone", 1184],
      "TIMESTAMP WITH TIME ZONE" => ["timestamp with time zone", 1184],
      "TIMESTAMP WITHOUT TIME ZONE" => ["timestamp without time zone", 1114],
      "DATE" => ["date", 1082],
      "UUID" => ["uuid", 2950],
      "JSON" => ["json", 114],
      "JSONB" => ["jsonb", 3802],
      "NUMERIC" => ["numeric", 1700],
      "DECIMAL" => ["numeric", 1700],
      "BYTEA" => ["bytea", 17]
    }.freeze

    # DESCRIBE echoes the declared constraints after the type, in any
    # order and case: "INT NOT NULL DEFAULT 0", "INT NULL",
    # "BIGINT DEFAULT nextval('t_id_seq') primary key",
    # "INT GENERATED ALWAYS AS (id + 1) STORED".
    CONSTRAINT_SUFFIX = /\s+(?:NOT\s+NULL|NULL|DEFAULT|PRIMARY\s+KEY|GENERATED)\b.*\z/im

    # Resolve a NodeDB type name to [pg_type_string, pg_oid].
    # Strips the constraint suffix, then precision/scale
    # (e.g. "VARCHAR(255)" → "VARCHAR"), before lookup.
    # Falls back to ["text", 25] for unknown types.
    def self.resolve(nodedb_type)
      base = nodedb_type.to_s.sub(CONSTRAINT_SUFFIX, "").upcase.split("(").first.to_s.strip
      MAP[base] || ["text", 25]
    end
  end
end
