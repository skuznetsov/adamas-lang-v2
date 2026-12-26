module AdamasV2
  record ScalarMatchBinding, name : String, slot : Int32, type : ScalarValueType, offset : Int32, width : Int32, enum_name : String?
  record ScalarMatchTest, offset : Int32, type : ScalarValueType, key : String

  # A typed pattern used only while proving usefulness and coverage. A nil key
  # denotes a wildcard, including a named binding.
  record ScalarPattern, type : ScalarValueType, enum_names : Array(String), key : String?, children : Array(ScalarPattern)

  # The pattern matrix is specialized by constructor. Integer columns are
  # open, so only wildcard rows cover an arbitrary integer.
  class ScalarPatternCoverage
    MAX_STEPS = 100_000

    def initialize(@domain : DeclaredFailureDomain?)
      @steps = 0
    end

    def useful?(rows : Array(Array(ScalarPattern)), vector : Array(ScalarPattern), span : SourceSpan) : Bool
      # Charge each examined row as well as each recursive branch. This
      # bounds wide matrices as well as exponentially branching searches.
      @steps += 1 + rows.size
      if @steps > MAX_STEPS
        raise ScalarMatchError.new(span, "native match pattern coverage exceeds analysis budget")
      end
      return rows.empty? if vector.empty?
      return true if rows.empty?

      head = vector.first
      tail = vector[1..]
      if key = head.key
        return useful?(specialize(rows, head), head.children + tail, span)
      end

      # If every row ignores this column, no constructor expansion is needed.
      if rows.all? { |row| row.first.key.nil? }
        return useful?(rows.map { |row| row[1..] }, tail, span)
      end

      constructors = constructors_for(head)
      unless constructors
        defaults = rows.select { |row| row.first.key.nil? }.map { |row| row[1..] }
        return useful?(defaults, tail, span)
      end
      constructors.any? do |constructor|
        useful?(specialize(rows, constructor), constructor.children + tail, span)
      end
    end

    private def specialize(rows : Array(Array(ScalarPattern)), constructor : ScalarPattern) : Array(Array(ScalarPattern))
      rows.compact_map do |row|
        head = row.first
        if head.key.nil?
          constructor.children.map { |child| wildcard(child.type, child.enum_names) } + row[1..]
        elsif head.key == constructor.key
          head.children + row[1..]
        end
      end
    end

    private def constructors_for(pattern : ScalarPattern) : Array(ScalarPattern)?
      if pattern.type.bool?
        return ["0", "1"].map { |key| ScalarPattern.new(pattern.type, pattern.enum_names, key, [] of ScalarPattern) }
      end
      return nil unless pattern.type.enum_value?
      domain = @domain || return nil
      result = [] of ScalarPattern
      pattern.enum_names.each do |name|
        nested = domain.nested_domain(name) || return nil
        nested.variants.each do |path, tag|
          children = nested.fields_for(path).map do |field|
            wildcard(field.type, field.enum_name.try { |n| [n] } || [] of String)
          end
          result << ScalarPattern.new(pattern.type, pattern.enum_names, tag.to_s, children)
        end
      end
      result
    end

    private def wildcard(type : ScalarValueType, names : Array(String)) : ScalarPattern
      ScalarPattern.new(type, names, nil, [] of ScalarPattern)
    end
  end
end
