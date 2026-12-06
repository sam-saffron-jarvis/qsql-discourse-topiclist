# frozen_string_literal: true

module QsqlTopicListVerify
  # Qsql's compiled calls own bind ordering/coercion, result arity, and generated
  # row building. Swap only the executor: Rails sends the exact compiled SQL,
  # using the connection leased by the request. No Qsql::DB executes this arm.
  class ArExecutor
    SCALAR = ActiveRecord::Type::Value.new.freeze
    ARRAY = ActiveRecord::ConnectionAdapters::PostgreSQL::OID::Array.new(SCALAR).freeze

    def initialize
      @bind_types = {}
      @result_types = {}
    end

    def exec(statement, values)
      types = @bind_types[statement.key] ||= statement.params.map do |param|
        param.type.end_with?("[]") ? ARRAY : SCALAR
      end
      binds = statement.params.each_with_index.map do |param, i|
        ActiveRecord::Relation::QueryAttribute.new(param.name, values[i], types[i])
      end
      result = ActiveRecord::Base.connection.exec_query(statement.sql, "Verify rewritten SQL", binds, prepare: false)
      decoders = @result_types[statement.key] ||= begin
        types = result.column_types
        result.columns.each_index.map { |i| types[i] || SCALAR }
      end
      Result.new(result, decoders)
    end

    # Keep the very same compiled Row.load/Row.load_one and Phase2.hydrate calls.
    # Rails already decodes some PG columns (e.g. int4); use its column types for
    # the remainder (e.g. arrays and json), not qsql's PG result/decoder path.
    class Result
      def initialize(result, types)
        @result = result
        @rows = result.rows
        @types = types
      end

      def ntuples = @rows.length
      def cmd_tuples = @result.affected_rows
      def getvalue(row, col) = @types[col].deserialize(@rows[row][col])
      def column_values(col) = @rows.map { |row| @types[col].deserialize(row[col]) }
      def values = @rows.map { |row| @types.each_index.map { |i| @types[i].deserialize(row[i]) } }
      def clear; end # ActiveRecord's cast_result already cleared PG::Result.
    end
  end
end
