module AdamasV2
  # Parser publication translates only this ownership failure into Unsupported.
  # Direct SyntaxTree validation callers continue to observe an ArgumentError.
  private class ParenthesizedSuperOwnershipError < ArgumentError
    getter span : SourceSpan

    def initialize(@span : SourceSpan)
      super("super Call requires an exact source-owned singleton nominal method body")
    end
  end

  # Authenticates the selected direct `super(...)` syntax route against its
  # exact method, nominal owner, and source tokens. This does not assign
  # superclass lookup or execution semantics to the Call node.
  private class ParenthesizedSuperOwnerFact
    KEYWORDS = {"abstract", "class", "struct", "module", "def", "end"}

    @keyword_ranges : Hash(String, Set(Tuple(Int64, Int64)))
    @keyword_inventory_complete : Bool
    @nominal_corridor_cache : Hash(Int32, Bool)

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @source_index : NamedCallArgumentsSourceIndex,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @receiver_free_owner = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      @keyword_ranges = {} of String => Set(Tuple(Int64, Int64))
      @keyword_inventory_complete = @source_index.complete?
      @nominal_corridor_cache = {} of Int32 => Bool
      KEYWORDS.each do |keyword|
        ranges = Set(Tuple(Int64, Int64)).new
        if spans = @source_index.keyword_spans(keyword)
          spans.each { |span| ranges << {span.start_byte, span.end_byte} }
        else
          @keyword_inventory_complete = false
        end
        @keyword_ranges[keyword] = ranges
      end
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless selected_super_call?(node)
        unless valid_owner_fact?(index.to_i32, parent_index)
          raise ParenthesizedSuperOwnershipError.new(node.span)
        end
      end
    end

    private def selected_super_call?(node : SyntaxNode) : Bool
      return false unless node.kind.call? && node.name == "super"
      form = node.call_form
      return true unless form

      !(form.receiver? || form.receiver_parenthesized? || form.receiver_parenthesized_shorthand?)
    end

    private def valid_owner_fact?(call_index : Int32, parent_index : Array(Int32)) : Bool
      return false unless @keyword_inventory_complete
      call = @nodes[call_index]?
      return false unless call && call.kind.call? && call.name == "super" &&
                          call.call_form.try(&.parenthesized_direct?)
      return false unless source_call_matches?(call)

      body_index = parent_index[call_index]?
      return false unless body_index && body_index >= 0
      body = @nodes[body_index]
      return false unless body.kind.method_body? && body.children == [call.ref]

      method_index = parent_index[body_index]?
      return false unless method_index && method_index >= 0
      method = @nodes[method_index]
      return false unless method.kind.method_def? && method.children.size == 2 &&
                          method.children[0].index.to_i32 >= 0 &&
                          @nodes[method.children[0].index.to_i32].kind.method_signature? &&
                          method.children[1] == body.ref

      member_index = method_index
      method_parent_index = parent_index[method_index]?
      return false unless method_parent_index
      if method_parent_index >= 0 && @nodes[method_parent_index].kind.visibility_modifier?
        return false unless @nodes[method_parent_index].children == [method.ref]
        member_index = method_parent_index
      end

      nominal_body_index = parent_index[member_index]?
      return false unless nominal_body_index && nominal_body_index >= 0
      nominal_body = @nodes[nominal_body_index]
      member = @nodes[member_index]
      return false unless nominal_body.kind.nominal_body? && nominal_body.children.includes?(member.ref)

      owner_index = parent_index[nominal_body_index]?
      return false unless owner_index && owner_index >= 0
      owner = @nodes[owner_index]
      return false unless owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
                          owner.children.last? == nominal_body.ref
      return false unless @receiver_free_owner.valid?(method_index, parent_index, true)
      return false unless method_source_corridor?(method, call)

      nominal_corridor_valid?(owner_index)
    end

    private def source_call_matches?(call : SyntaxNode) : Bool
      return false unless call.call_form.try(&.parenthesized_direct?)
      call.children.each do |child_ref|
        child = node_at(child_ref)
        return false unless child && !child.kind.named_argument?
      end
      name = call.name
      name_span = call.name_span
      return false unless name == "super" && name_span && @layout.span_matches?(name_span, "super") &&
                          call.span.start_byte == name_span.start_byte

      fact = @source_index.call_at(call.span.start_byte, call.span.end_byte)
      return false unless fact && fact.call_form.parenthesized_direct? && fact.receiver_span.nil? &&
                          same_span?(fact.call_span, call.span) && same_span?(fact.name_span, name_span) &&
                          fact.argument_count == call.children.size
      opening = fact.opening_paren_span
      closing = fact.closing_paren_span
      return false unless opening.end_byte == opening.start_byte + 1 && closing.end_byte == closing.start_byte + 1 &&
                          @layout.span_matches?(opening, "(") && @layout.span_matches?(closing, ")") &&
                          same_span?(fact.parentheses_span, SourceSpan.new(@revision, opening.start_byte, closing.end_byte)) &&
                          call.span.end_byte == closing.end_byte &&
                          @layout.skip_horizontal_only(name_span.end_byte, opening.start_byte) == opening.start_byte

      fact.trailing_comma == source_trailing_comma?(call, closing.start_byte)
    end

    private def source_trailing_comma?(call : SyntaxNode, closing_start : Int64) : Bool
      last_ref = call.children.last?
      return false unless last_ref
      last = node_at(last_ref)
      return false unless last
      comma = @layout.skip_complete_syntax_trivia(last.span.end_byte, closing_start)
      return false unless comma

      comma < closing_start && @revision.byte_at(comma) == ','.ord.to_u8
    end

    private def method_source_corridor?(method : SyntaxNode, call : SyntaxNode) : Bool
      return false unless method.children.size == 2 && method.name && (name_span = method.name_span) &&
                          (end_span = method.end_span)
      signature = node_at(method.children.first)
      body = node_at(method.children.last)
      return false unless signature && signature.kind.method_signature? && body && body.kind.method_body? &&
                          body.children.size == 1 && body.children.first == call.ref &&
                          same_span?(body.span, call.span) && method.span.end_byte == end_span.end_byte &&
                          keyword_at?("def", method.span.start_byte, method.span.start_byte + 3) &&
                          keyword_at?("end", end_span.start_byte, end_span.end_byte) &&
                          @layout.span_matches?(name_span, method.name.not_nil!) &&
                          @layout.skip_horizontal_only(method.span.start_byte + 3, name_span.start_byte) == name_span.start_byte &&
                          @layout.skip_horizontal_only(name_span.end_byte, signature.span.start_byte) == signature.span.start_byte &&
                          @layout.skip_complete_control_separators(signature.span.end_byte, call.span.start_byte) == call.span.start_byte &&
                          @layout.skip_complete_control_separators(call.span.end_byte, end_span.start_byte) == end_span.start_byte
      true
    end

    private def nominal_corridor_valid?(owner_index : Int32) : Bool
      if @nominal_corridor_cache.has_key?(owner_index)
        return @nominal_corridor_cache[owner_index]
      end
      valid = nominal_source_corridor?(@nodes[owner_index])
      @nominal_corridor_cache[owner_index] = valid
      valid
    end

    private def nominal_source_corridor?(owner : SyntaxNode) : Bool
      return false unless owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
                          owner.end_span && owner.children.size >= 2 &&
                          owner.span.end_byte == owner.end_span.not_nil!.end_byte &&
                          keyword_at?("end", owner.end_span.not_nil!.start_byte, owner.end_span.not_nil!.end_byte)

      opener_start = owner.span.start_byte
      opener_end = if owner.is_abstract
                     return false unless owner.kind.class_def? && !owner.is_struct && keyword_at?("abstract", opener_start, opener_start + 8)
                     class_start = @layout.skip_complete_syntax_trivia(opener_start + 8, owner.span.end_byte)
                     return false unless class_start && keyword_at?("class", class_start, class_start + 5)
                     class_start + 5
                   elsif owner.kind.module_def?
                     return false if owner.is_struct
                     return false unless keyword_at?("module", opener_start, opener_start + 6)
                     opener_start + 6
                   elsif owner.is_struct
                     return false unless keyword_at?("struct", opener_start, opener_start + 6)
                     opener_start + 6
                   else
                     return false unless keyword_at?("class", opener_start, opener_start + 5)
                     opener_start + 5
                   end

      body = node_at(owner.children.last)
      header_refs = owner.children[0...-1]
      return false unless body && body.kind.nominal_body? && !header_refs.empty?
      name = node_at(header_refs.first)
      return false unless name && name.kind.path? && name.span.start_byte >= opener_end &&
                          @layout.skip_horizontal_only(opener_end, name.span.start_byte) == name.span.start_byte

      cursor = name.span.end_byte
      index = 1
      if index < header_refs.size
        child = node_at(header_refs[index])
        if child && child.kind.type_parameter_list?
          return false unless @layout.skip_horizontal_only(cursor, child.span.start_byte) == child.span.start_byte
          cursor = child.span.end_byte
          index += 1
        end
      end
      if index < header_refs.size
        superclass = node_at(header_refs[index])
        return false unless owner.kind.class_def? && superclass && superclass.kind.path? &&
                            @layout.valid_horizontal_operator_gap?(cursor, superclass.span.start_byte, '<')
        cursor = superclass.span.end_byte
        index += 1
      end
      return false unless index == header_refs.size

      previous_end = cursor
      body.children.each do |member_ref|
        member = node_at(member_ref)
        return false unless member && complete_control_gap?(previous_end, member.span.start_byte)
        previous_end = member.span.end_byte
      end
      complete_control_gap?(previous_end, owner.end_span.not_nil!.start_byte)
    end

    private def complete_control_gap?(start_byte : Int64, end_byte : Int64) : Bool
      @layout.skip_complete_control_separators(start_byte, end_byte) == end_byte
    end

    private def keyword_at?(spelling : String, start_byte : Int64, end_byte : Int64) : Bool
      ranges = @keyword_ranges[spelling]?
      ranges ? ranges.includes?({start_byte, end_byte}) && @layout.span_matches_at?(start_byte, spelling) : false
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end

    private def node_at(ref : NodeRef) : SyntaxNode?
      return nil if ref.index < 0 || ref.index >= @nodes.size.to_i64
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end
  end
end
