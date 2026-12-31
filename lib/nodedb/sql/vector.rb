module NodeDB
  module SQL
    # SQL builders for NodeDB vector search.
    module Vector
      # Returns a nearest-neighbour search SQL string.
      #
      # Without a filter: `SEARCH ... USING VECTOR()`. NodeDB rewrites that
      # into `SELECT * ... ORDER BY vector_distance(...) LIMIT k`, but only
      # when nothing follows the closing parenthesis. So a filtered search
      # emits the rewritten form with the filter in a WHERE clause. It names
      # the distance in the select list, because `SELECT *` has no `distance`
      # column on a schemaless collection without a vector index. The
      # parentheses turn a filter that ends in a `--` comment into a parse
      # error, instead of a comment that drops ORDER BY and LIMIT.
      #
      # NodeDB `38d9d9f91` and newer return the rows without a vector last, with
      # a NULL distance. `38d9d9f91` can give NaN instead. With a filter by
      # primary key only, that build returns those rows even when the key does
      # not match. `7c735b314` fixes both. Skip the rows whose vector
      # is NULL or absent, or add `AND <column> IS NOT NULL` to the filter. Do
      # not add it for the vector engine: its rows always have a vector, but
      # NodeDB, `7c735b314` included, can find nothing with that condition.
      #
      # @param table     [String] pre-quoted table/collection name
      # @param column    [String] pre-quoted column name
      # @param embedding [Array<Float>] query vector
      # @param limit     [Integer] number of nearest neighbours
      # @param filter    [String, nil] optional SQL WHERE fragment
      def self.search(table:, column:, embedding:, limit:, filter: nil)
        vector_literal = "ARRAY[#{finite_floats(embedding).join(", ")}]"
        return "SEARCH #{table} USING VECTOR(#{column}, #{vector_literal}, #{limit.to_i})" unless filter

        distance = "vector_distance(#{column}, #{vector_literal})"
        "SELECT *, #{distance} AS distance FROM #{table} WHERE (#{filter}) " \
          "ORDER BY #{distance} LIMIT #{limit.to_i}"
      end

      # Without this check a nil or non-numeric value becomes 0.0 and the search
      # runs on a meaningless vector. Fail loudly instead.
      def self.finite_floats(embedding)
        values = Array(embedding).map do |v|
          Float(v)
        rescue TypeError, ArgumentError
          raise ArgumentError, "embedding value #{v.inspect} is not numeric"
        end
        raise ArgumentError, "embedding is empty" if values.empty?
        raise ArgumentError, "embedding contains NaN or Infinity" unless values.all?(&:finite?)

        values
      end
      private_class_method :finite_floats
    end
  end
end
