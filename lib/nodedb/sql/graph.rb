require "json"

module NodeDB
  module SQL
    # SQL builders for NodeDB graph operations.
    # All string args (from, to, type, props) must already be quoted by caller.
    # The exception is `algo`, which quotes its from, source and edge_label.
    module Graph
      # in_collection: quoted collection name. NodeDB requires the IN clause.
      def self.insert_edge(from:, to:, type:, properties_json:, in_collection:)
        "GRAPH INSERT EDGE IN #{in_collection} FROM #{from} TO #{to} TYPE #{type} PROPERTIES #{properties_json}"
      end

      # NodeDB accepts only in, out and both.
      DIRECTIONS = {both: "both", inbound: "in", in: "in", outbound: "out", out: "out"}.freeze

      # direction: :both | :inbound (:in) | :outbound (:out), any case
      #
      # The clause is always emitted, because NodeDB traverses `out` only
      # when DIRECTION is absent.
      #
      # in_collection: quoted collection name. NodeDB requires the IN clause.
      def self.traverse(from:, depth:, in_collection:, direction: :both)
        dir = DIRECTIONS.fetch(direction.to_s.downcase.to_sym) do
          raise ArgumentError, "direction must be one of #{DIRECTIONS.keys.join(", ")}, got #{direction.inspect}"
        end
        "GRAPH TRAVERSE IN #{in_collection} FROM #{from} DEPTH #{depth.to_i} DIRECTION #{dir}"
      end

      # algo: :pagerank | :wcc | :community (:label_propagation) | :lcc | :sssp |
      #       :betweenness | :closeness | :harmonic | :degree | :louvain |
      #       :triangles | :diameter | :kcore
      #
      # table: collection name, bare or quoted by the caller. It renders as it
      # is.
      #
      # from (alias source) and edge_label take the plain text. This method
      # quotes them, so the caller does not.
      #
      # Every other scalar option is a number or a bare word and renders as it
      # is. A value or a name with other characters raises ArgumentError.
      #
      # Hash- and Array-valued options are JSON-encoded so the rendered SQL
      # stays valid. Motivating example: personalized PageRank in NodeDB
      # takes `PERSONALIZATION { "alice": 1.0, "bob": 0.5 }`; without
      # explicit JSON encoding a Ruby Hash renders as `{"alice"=>1.0}` and
      # the parser rejects it.
      def self.algo(table:, algo:, **options)
        algo = algo.to_s
        options = options.map { |name, value| [name.to_s, value] }
        unless [algo, *options.map(&:first)].all? { |name| ALGO_NAME.match?(name) }
          raise ArgumentError, "algo and option names must be plain identifiers"
        end

        opts_clause = options.map { |k, v| "#{k.upcase} #{render_algo_value(k.upcase, v)}" }.join(" ")
        "GRAPH ALGO #{algo.upcase} ON #{table} #{opts_clause}".strip
      end

      # in_collection: quoted collection name. NodeDB requires the IN clause.
      def self.delete_edge(from:, to:, type:, in_collection:)
        "GRAPH DELETE EDGE IN #{in_collection} FROM #{from} TO #{to} TYPE #{type}"
      end

      # SHOW GRAPH STATS [<collection>] [VERBOSE] [AS OF SYSTEM TIME <ms>]
      #
      # NodeDB exposes persistent O(1) edge-store counters
      # (`edge_count`, `distinct_node_count`, `distinct_label_count`, per-label
      # counts) via a `SHOW` command. Omitting `collection` aggregates across
      # the tenant. `verbose: true` returns one row per (collection, label);
      # `verbose: false` (default) returns one row per collection with labels
      # collapsed into a JSON array. `as_of` is a millisecond timestamp.
      #
      # @param collection [String, nil] pre-quoted collection name literal
      # @param verbose    [Boolean]
      # @param as_of      [Integer, nil] millisecond timestamp
      def self.stats(collection: nil, verbose: false, as_of: nil)
        sql = +"SHOW GRAPH STATS"
        sql << " #{collection}" if collection
        sql << " VERBOSE" if verbose
        sql << " AS OF SYSTEM TIME #{as_of.to_i}" if as_of
        sql
      end

      ALGO_NAME = /\A[A-Za-z_]\w*\z/
      ALGO_TEXT_OPTIONS = %w[FROM SOURCE EDGE_LABEL].freeze
      # `--` starts a SQL comment.
      ALGO_SCALAR = /\A(?!.*--)[A-Za-z0-9_.+-]+\z/
      private_constant :ALGO_NAME, :ALGO_TEXT_OPTIONS, :ALGO_SCALAR

      # NodeDB finds the end of a JSON value with SQL quote rules. It does not
      # know `\"`, and it reads a quote, a brace, a bracket or an opening
      # parenthesis inside a string as syntax. The \u form is the same JSON
      # value without the character.
      JSON_STRING_ESCAPES = {
        '\"' => '\u0022', "'" => '\u0027', "(" => '\u0028',
        "{" => '\u007b', "}" => '\u007d', "[" => '\u005b', "]" => '\u005d'
      }.freeze
      private_constant :JSON_STRING_ESCAPES

      def self.render_algo_value(name, value)
        return quote_algo_text(name, value) if ALGO_TEXT_OPTIONS.include?(name)

        case value
        when Hash, Array
          JSON.generate(value).gsub(/"(?:[^"\\]|\\.)*"/) do |string|
            %("#{string[1..-2].gsub(/\\"|['({}\[\]]/, JSON_STRING_ESCAPES)}")
          end
        when Numeric, String, Symbol
          text = value.to_s
          raise ArgumentError, "#{name} must be a number or a bare word" unless ALGO_SCALAR.match?(text)
          text
        else raise ArgumentError, "#{name} must be a number or a bare word"
        end
      end
      private_class_method :render_algo_value

      def self.quote_algo_text(name, value)
        case value
        when nil, Hash, Array then raise ArgumentError, "#{name} must be plain text"
        else "'#{value.to_s.gsub("'", "''")}'"
        end
      end
      private_class_method :quote_algo_text
    end
  end
end
