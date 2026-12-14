require "msgpack"

RSpec.describe NodeDB::Native::Protocol do
  describe "opcode + field-id constants" do
    it "matches the NodeDB native protocol numbers" do
      expect(described_class::OP_AUTH).to eq(0x01)
      expect(described_class::OP_SQL).to eq(0x20)
      expect(described_class::OP_BEGIN).to eq(0x40)
      expect(described_class::OP_COMMIT).to eq(0x41)
      expect(described_class::OP_ROLLBACK).to eq(0x42)
      expect(described_class::FID_SQL).to eq(2)
      expect(described_class::FID_AUTH).to eq(1)
      expect(described_class::FID_DATABASE).to eq(83)
      expect(described_class::FID_SQL_PARAMS).to eq(84)
    end
  end

  describe ".encode_request" do
    it "produces [op, seq, [0x01, fields_map]] as MessagePack" do
      bytes = described_class.encode_request(
        op: described_class::OP_SQL,
        seq: 7,
        fields: {described_class::FID_SQL => "SELECT 1"}
      )
      decoded = MessagePack.unpack(bytes)
      expect(decoded).to eq([0x20, 7, [0x01, {2 => "SELECT 1"}]])
    end

    it "emits an empty fields map when no fields are given" do
      bytes = described_class.encode_request(op: described_class::OP_PING, seq: 1, fields: {})
      expect(MessagePack.unpack(bytes)).to eq([0x02, 1, [0x01, {}]])
    end
  end

  describe ".decode_value" do
    it "decodes scalar Value tags" do
      expect(described_class.decode_value([0])).to be_nil
      expect(described_class.decode_value([1, true])).to be(true)
      expect(described_class.decode_value([2, 42])).to eq(42)
      expect(described_class.decode_value([3, 1.5])).to eq(1.5)
      expect(described_class.decode_value([4, "hi"])).to eq("hi")
      expect(described_class.decode_value([8, "550e8400-e29b-41d4-a716-446655440000"]))
        .to eq("550e8400-e29b-41d4-a716-446655440000")
    end

    it "recurses into Array and Object values" do
      arr = [6, [[2, 1], [4, "x"]]]
      expect(described_class.decode_value(arr)).to eq([1, "x"])
      obj = [7, {"k" => [2, 9]}]
      expect(described_class.decode_value(obj)).to eq({"k" => 9})
    end

    it "decodes a Vector tag into an array of f32 floats" do
      packed = [1.0, 2.5].pack("e2") # little-endian f32 x2
      result = described_class.decode_value([20, packed])
      expect(result.length).to eq(2)
      expect(result[0]).to be_within(1e-6).of(1.0)
      expect(result[1]).to be_within(1e-6).of(2.5)
    end

    it "decodes a Geometry tag into the GeoJSON text pgwire returns" do
      point = [13, 4326, ["Point", [[101.6869, 3.139]]], nil, nil]
      expect(described_class.decode_value(point))
        .to eq('{"coordinates":[101.6869,3.139],"type":"Point"}')

      polygon = [13, 4326, ["Polygon", [[[[0.0, 0.0], [1.0, 0.0], [1.0, 1.0], [0.0, 0.0]]]]], nil, nil]
      expect(described_class.decode_value(polygon))
        .to eq('{"coordinates":[[[0.0,0.0],[1.0,0.0],[1.0,1.0],[0.0,0.0]]],"type":"Polygon"}')

      collection = [13, 4326,
        ["GeometryCollection", [[["Point", [[1.0, 2.0]]], ["LineString", [[[1.0, 2.0], [3.0, 4.0]]]]]]],
        nil, nil]
      expect(described_class.decode_value(collection)).to eq(
        '{"geometries":[{"coordinates":[1.0,2.0],"type":"Point"},' \
        '{"coordinates":[[1.0,2.0],[3.0,4.0]],"type":"LineString"}],"type":"GeometryCollection"}'
      )
    end

    it "writes Z into each position, drops M, and names a non-4326 SRID" do
      line = [13, 3376, ["LineString", [[[1.0, 2.0], [3.0, 4.0]]]], [5.0, 6.0], [7.0, 8.0]]
      expect(described_class.decode_value(line)).to eq(
        '{"coordinates":[[1.0,2.0,5.0],[3.0,4.0,6.0]],' \
        '"crs":{"properties":{"name":"EPSG:3376"},"type":"name"},"type":"LineString"}'
      )
    end

    it "decodes an EMPTY point to empty coordinates" do
      empty = [13, 4326, ["Point", [[Float::NAN, Float::NAN]]], nil, nil]
      expect(described_class.decode_value(empty)).to eq('{"coordinates":[],"type":"Point"}')
    end

    # Payloads from a native read on cab3268e4. pgwire returned
    # "2026-12-14T11:57:54.035792Z" for both columns.
    it "decodes DateTime and NaiveDateTime tags into the ISO 8601 text pgwire returns" do
      expect(described_class.decode_value([10, [1797249474035792]])).to eq("2026-12-14T11:57:54.035792Z")
      expect(described_class.decode_value([19, [1797249474035792]])).to eq("2026-12-14T11:57:54.035792Z")
      expect(described_class.decode_value([19, [1797249474000000]])).to eq("2026-12-14T11:57:54.000000Z")
    end

    # pgwire renders this cell as "...20:17:41.500000Z", one second late.
    # The micros match the inserted '1969-07-20 20:17:40.5'.
    it "decodes a pre-epoch timestamp with a fraction to the instant it holds" do
      expect(described_class.decode_value([19, [-14182939500000]])).to eq("1969-07-20T20:17:40.500000Z")
    end

    it "pads the year and floors a negative fraction" do
      expect(described_class.decode_value([19, [0]])).to eq("1970-01-01T00:00:00.000000Z")
      expect(described_class.decode_value([19, [-1]])).to eq("1969-12-31T23:59:59.999999Z")
      expect(described_class.decode_value([19, [-14182940000000]])).to eq("1969-07-20T20:17:40.000000Z")
      expect(described_class.decode_value([19, [-30641760000000000]])).to eq("0999-01-01T00:00:00.000000Z")
    end

    it "passes duration and array-cell tags through raw" do
      expect(described_class.decode_value([11, [5]])).to eq([5])
      expect(described_class.decode_value([18, [1]])).to eq([1])
    end

    # Hex of each native Decimal payload on cab3268e4, mapped to the text
    # pgwire returned for the same cell.
    {
      "00000200d20400000000000000000000" => "12.34",
      "00000280320000000000000000000000" => "-0.50",
      "00000200102700000000000000000000" => "100.00",
      "00000000000000000000000000000000" => "0",
      "00000200000000000000000000000000" => "0.00",
      "00000280000000000000000000000000" => "-0.00",
      "00000000010000000000000000000000" => "1",
      "00000080010000000000000000000000" => "-1",
      "00000a00010000000000000000000000" => "0.0000000001",
      "00000000ffffffffffffffffffffffff" => "79228162514264337593543950335",
      "00000080ffffffffffffffffffffffff" => "-79228162514264337593543950335",
      "000009001581396eb1c9be46321be427" => "12345678901234567890.123456789",
      "00001c004ef338be917a796deb35fd03" => "0.1234567890123456789012345678",
      "00000000000000000100000000000000" => "4294967296",
      "00000000000000000000000001000000" => "18446744073709551616"
    }.each do |hex, text|
      it "decodes a Decimal tag into the text pgwire returns: #{text}" do
        expect(described_class.decode_value([12, [hex].pack("H*")])).to eq(text)
      end
    end

    # Built by hand, not captured: the expected text follows rust_decimal's
    # Display (sign from the flag, zero-padded to the scale).
    it "decodes negative zero, and the scale-28 limits, of a Decimal tag" do
      expect(described_class.decode_value([12, ["00000080" + "00" * 12].pack("H*")])).to eq("-0")
      expect(described_class.decode_value([12, ["00001c00" + "ff" * 12].pack("H*")])).to eq("7.9228162514264337593543950335")
      expect(described_class.decode_value([12, ["00001c00" + "00" * 12].pack("H*")])).to eq("0.0000000000000000000000000000")
    end

    it "returns UTF-8 Decimal text and decodes a Decimal nested in an array" do
      one = ["00000000010000000000000000000000"].pack("H*")
      expect(described_class.decode_value([12, one]).encoding).to eq(Encoding::UTF_8)
      expect(described_class.decode_value([6, [[12, one]]])).to eq(["1"])
    end
  end

  describe ".decode_response" do
    it "symbolizes a NativeResponse map and decodes rows of Values" do
      payload = MessagePack.pack(
        "seq" => 3,
        "status" => 0,
        "columns" => %w[id name],
        "rows" => [[[2, 1], [4, "ada"]], [[2, 2], [0]]],
        "rows_affected" => 0,
        "watermark_lsn" => 11
      )
      resp = described_class.decode_response(payload)
      expect(resp.status).to eq(0)
      expect(resp.columns).to eq(%w[id name])
      expect(resp.rows).to eq([[1, "ada"], [2, nil]])
      expect(resp.rows_affected).to eq(0)
    end

    it "exposes error code and message" do
      payload = MessagePack.pack(
        "seq" => 1,
        "status" => 2,
        "error" => {"code" => "42P01", "message" => "undefined table"}
      )
      resp = described_class.decode_response(payload)
      expect(resp.status).to eq(2)
      expect(resp.error_code).to eq("42P01")
      expect(resp.error_message).to eq("undefined table")
    end
  end

  describe ".encode_auth" do
    it "encodes Trust as [\"Trust\", [username]] when no password" do
      expect(described_class.encode_auth(username: "admin")).to eq(["Trust", ["admin"]])
    end

    it "encodes Password as [\"Password\", [username, password]]" do
      expect(described_class.encode_auth(username: "nodedb", password: "s3cret"))
        .to eq(["Password", ["nodedb", "s3cret"]])
    end
  end

  describe ".encode_value" do
    it "round-trips scalars through decode_value" do
      [nil, true, false, 42, -7, 3.14, "hello"].each do |v|
        encoded = described_class.encode_value(v)
        expect(described_class.decode_value(encoded)).to eq(v)
      end
    end
  end
end
