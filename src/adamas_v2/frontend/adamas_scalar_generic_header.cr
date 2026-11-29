module AdamasV2
  # The signature's input list is a lexical scope for explicit scalar formals.
  # Parsing reports an authored diagnostic and tree validation checks the same
  # binding rules again before publishing source authority.
  private module AdamasScalarGenericHeader
    alias Restriction = Tuple(SyntaxNode, Bool)

    def self.binding_error(restrictions : Array(Restriction), result : SyntaxNode) : Tuple(SourceSpan, String)?
      reserved = Set(String).new
      restrictions.each { |segment, binder| reserved << segment.name.not_nil! if binder }
      bound = Set(String).new
      restrictions.each do |segment, binder|
        name = segment.name.not_nil!
        if binder
          return {segment.span, "duplicate type binder #{name}"} unless bound.add?(name)
        elsif !bound.includes?(name)
          message = reserved.includes?(name) ? "type variable #{name} is used before its binder" : "unknown type binder #{name}"
          return {segment.span, message}
        end
      end

      name = result.name.not_nil!
      {result.span, "unknown type binder #{name}"} unless bound.includes?(name)
    end

    def self.binder_marker_start(layout : SyntaxSourceLayout, name_end : Int64, type_start : Int64) : Int64?
      colon = layout.skip_horizontal_only(name_end, type_start)
      return nil unless colon && colon < type_start && layout.span_matches_at?(colon, ":")
      marker = layout.skip_horizontal_only(colon + 1, type_start)
      if marker && marker + "type".bytesize < type_start && layout.span_matches_at?(marker, "type") &&
         layout.skip_horizontal_only(marker + "type".bytesize, type_start) == type_start
        marker
      end
    end

    def self.binder_marker_starts(layout : SyntaxSourceLayout, nodes : Array(SyntaxNode)) : Set(Int64)
      starts = Set(Int64).new
      nodes.each do |node|
        next unless CallableTypeFormals.inline_binder?(node) && (name = node.name_span) && (restriction = node.children.first?)
        type = nodes[restriction.index.to_i32]
        if marker = binder_marker_start(layout, name.end_byte, type.span.start_byte)
          starts << marker
        end
      end
      starts
    end

    def self.result_gap?(layout : SyntaxSourceLayout, list_end : Int64, type_start : Int64) : Bool
      arrow = layout.skip_horizontal_only(list_end, type_start)
      return false unless arrow && arrow + 2 <= type_start && layout.span_matches_at?(arrow, "->")
      layout.skip_horizontal_only(arrow + 2, type_start) == type_start
    end
  end
end
