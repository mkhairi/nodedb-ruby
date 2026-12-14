require "spec_helper"

RSpec.describe NodeDB::TypeMap do
  describe ".resolve" do
    NodeDB::TypeMap::MAP.each do |nodedb_type, expected|
      it "resolves #{nodedb_type.inspect} to #{expected.inspect}" do
        expect(described_class.resolve(nodedb_type)).to eq(expected)
      end
    end

    it "strips precision/scale before lookup" do
      expect(described_class.resolve("VARCHAR(255)")).to eq(["character varying", 1043])
    end

    it "is case-insensitive" do
      expect(described_class.resolve("integer")).to eq(["integer", 23])
    end

    it "resolves the multi-word TIMESTAMP TIME_KEY key" do
      expect(described_class.resolve("TIMESTAMP TIME_KEY"))
        .to eq(["timestamp without time zone", 1114])
    end

    # DESCRIBE echoes the declared constraints after the type, in any
    # order and case. These strings come from DESCRIBE on cab3268e4.
    {
      "timestamp NOT NULL" => ["timestamp without time zone", 1114],
      "INT NOT NULL DEFAULT 0" => ["integer", 23],
      "VARCHAR(20) DEFAULT 'x' NOT NULL" => ["character varying", 1043],
      "NUMERIC(10,2) NOT NULL" => ["numeric", 1700],
      "BOOLEAN DEFAULT true" => ["boolean", 16],
      "BIGINT DEFAULT nextval('t_id_seq') primary key" => ["bigint", 20],
      "TIMESTAMP TIME_KEY NOT NULL" => ["timestamp without time zone", 1114],
      "DOUBLE PRECISION NOT NULL" => ["double precision", 701]
    }.each do |described, expected|
      it "strips the constraint suffix from #{described.inspect}" do
        expect(described_class.resolve(described)).to eq(expected)
      end
    end

    it "falls back to text for an unknown type" do
      expect(described_class.resolve("WEIRD")).to eq(["text", 25])
    end

    it "falls back to text for nil input" do
      expect(described_class.resolve(nil)).to eq(["text", 25])
    end

    it "falls back to text for empty input" do
      expect(described_class.resolve("")).to eq(["text", 25])
    end
  end
end
