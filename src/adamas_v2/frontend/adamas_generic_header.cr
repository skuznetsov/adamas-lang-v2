module AdamasV2
  # The input types form one lexical scope. Parsing and tree validation use
  # the same source order and admit only the shapes qualified for this scope.
  private module AdamasGenericHeader
    alias Use = Tuple(SyntaxNode, Bool)

    def self.type_binder?(node : SyntaxNode) : Bool
      node.kind.path? && node.value == "type"
    end

    def self.of_application?(node : SyntaxNode) : Bool
      node.kind.generic_type? && node.value == "of"
    end

    def self.input_extension?(node : SyntaxNode) : Bool
      type_binder?(node) || of_application?(node) || node.kind.proc_type?
    end

    def self.input_nodes(root : SyntaxNode, &resolve : NodeRef -> SyntaxNode) : Array(SyntaxNode)
      nodes = [] of SyntaxNode
      pending = [root]
      while node = pending.pop?
        nodes << node
        if node.kind.in?(SyntaxNodeKind::GenericType, SyntaxNodeKind::ProcType, SyntaxNodeKind::ProcTypeInputs,
             SyntaxNodeKind::UnionType, SyntaxNodeKind::NilableType, SyntaxNodeKind::StaticArrayType, SyntaxNodeKind::PointerType)
          node.children.reverse_each { |ref| pending << yield(ref) }
        end
      end
      nodes
    end

    def self.input_uses(type : SyntaxNode, direct_binder : Bool, &resolve : NodeRef -> SyntaxNode) : Array(Use)?
      uses = [] of Use
      pending = [{type, direct_binder}]
      while entry = pending.pop?
        node, binder = entry
        case node.kind
        when .path?
          explicit = type_binder?(node)
          return nil if binder && explicit
          segment = CallableTypeFormals.bare_segment(node, &resolve)
          return nil unless segment
          uses << {segment, binder || explicit}
        when .generic_type?
          return nil if binder || node.children.size != 2
          base = yield(node.children.first)
          name = CallableTypeFormals.bare_segment(base, &resolve).try(&.name)
          return nil unless name == "Array" && base.value.nil?
          pending << {yield(node.children.last), false}
        when .proc_type?
          return nil unless node.ref == type.ref && node.children.size == 2
          inputs = yield(node.children.first)
          output = yield(node.children.last)
          return nil unless inputs.kind.proc_type_inputs? && inputs.children.size == 1 && output.kind.path?
          input = yield(inputs.children.first)
          return nil unless input.kind.path?
          pending << {output, false}
          pending << {input, binder}
        else
          return nil
        end
      end
      uses
    end

    # Results may project an input formal under invariant unary Arrays.
    # The shared rule also guards externally reconstructed syntax trees.
    def self.result_segment(type : SyntaxNode, &resolve : NodeRef -> SyntaxNode) : SyntaxNode?
      while type.kind.generic_type?
        return nil unless type.value.nil? && type.children.size == 2
        base = yield(type.children.first)
        return nil unless base.value.nil? && CallableTypeFormals.bare_segment(base, &resolve).try(&.name) == "Array"
        type = yield(type.children.last)
      end
      CallableTypeFormals.bare_segment(type, &resolve) if type.value.nil?
    end

    def self.binding_error(
      uses : Array(Use), result : SyntaxNode, constraint : SyntaxNode?,
      &resolve : NodeRef -> SyntaxNode
    ) : Tuple(SourceSpan, String)?
      reserved = Set(String).new
      uses.each { |segment, binder| reserved << segment.name.not_nil! if binder }
      return {result.span, "an explicit generic signature requires an input type binder"} if reserved.empty?
      bound = Set(String).new
      type_reference_requirement = "must name a type variable bound earlier with 'type X'"
      uses.each do |segment, binder|
        name = segment.name.not_nil!
        if binder
          return {segment.span, "duplicate type binder #{name}"} unless bound.add?(name)
        elsif !bound.includes?(name)
          message = if reserved.includes?(name)
                      "type variable #{name} is used before its binder"
                    else
                      "type position #{name} #{type_reference_requirement}"
                    end
          return {segment.span, message}
        end
      end

      name = result.name.not_nil!
      return {result.span, "result type #{name} #{type_reference_requirement}"} unless bound.includes?(name)
      return nil unless constraint
      invalid = {constraint.span, "expected two bare type names in a named constraint"}
      return invalid unless constraint.kind.named_constraint? && constraint.children.size == 2
      formal, contract = constraint.children.map { |ref| CallableTypeFormals.bare_segment(yield(ref), &resolve) }
      return invalid unless formal && contract
      unless bound.includes?(formal.name)
        return {formal.span, "named constraint formal #{formal.name} must name an existing type binder"}
      end
      if bound.includes?(contract.name)
        return {contract.span, "named constraint upper type must be distinct from generic formals"}
      end
      nil
    end

    # Require horizontal separation or exactly one physical line break.
    def self.constraint_gap?(layout : SyntaxSourceLayout, from : Int64, to : Int64) : Bool
      return false unless from < to && (cursor = layout.skip_horizontal_only(from, to))
      return true if cursor == to
      if cursor + 2 <= to && layout.span_matches_at?(cursor, "\r\n")
        cursor += 2
      elsif layout.span_matches_at?(cursor, "\n")
        cursor += 1
      else
        return false
      end
      layout.skip_horizontal_only(cursor, to) == to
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

    def self.type_syntax_marker_starts(layout : SyntaxSourceLayout, nodes : Array(SyntaxNode)) : Set(Int64)
      starts = Set(Int64).new
      nodes.each do |node|
        if type_binder?(node)
          starts << node.span.start_byte
          next
        end
        if of_application?(node) && node.children.size == 2
          base = nodes[node.children.first.index.to_i32]
          argument = nodes[node.children.last.index.to_i32]
          if marker = array_application_marker_start(layout, base.span.end_byte, argument.span.start_byte)
            starts << marker
          end
          next
        end
        next unless CallableTypeFormals.inline_binder?(node) && (name = node.name_span) && (restriction = node.children.first?)
        type = nodes[restriction.index.to_i32]
        if marker = binder_marker_start(layout, name.end_byte, type.span.start_byte)
          starts << marker
        end
      end
      starts
    end

    def self.type_binder_gap?(layout : SyntaxSourceLayout, marker : Int64, name_start : Int64) : Bool
      type_end = marker + "type".bytesize
      type_end < name_start && layout.span_matches_at?(marker, "type") &&
        layout.skip_horizontal_only(type_end, name_start) == name_start
    end

    def self.array_application_gap?(layout : SyntaxSourceLayout, base_end : Int64, argument_start : Int64) : Bool
      !array_application_marker_start(layout, base_end, argument_start).nil?
    end

    private def self.array_application_marker_start(layout : SyntaxSourceLayout, base_end : Int64, argument_start : Int64) : Int64?
      marker = layout.skip_horizontal_only(base_end, argument_start)
      if marker && marker > base_end && marker + 2 < argument_start && layout.span_matches_at?(marker, "of") &&
         layout.skip_horizontal_only(marker + 2, argument_start) == argument_start
        marker
      end
    end

    def self.result_gap?(layout : SyntaxSourceLayout, list_end : Int64, type_start : Int64) : Bool
      arrow = layout.skip_horizontal_only(list_end, type_start)
      return false unless arrow && arrow + 2 <= type_start && layout.span_matches_at?(arrow, "->")
      layout.skip_horizontal_only(arrow + 2, type_start) == type_start
    end
  end
end
