require "set"

module AdamasV2
  # Reconciles byte-only call facts with the immutable arena. NamedArgument
  # membership is granted only after both source-to-tree and tree-to-source
  # coverage, parent slots, ordering, and exact spans agree.
  private class NamedCallArgumentsOwnerValidator
    ERROR = "NamedArgument must match one source-authenticated method-call argument"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @source_index : NamedCallArgumentsSourceIndex
    @layout : SyntaxSourceLayout
    @exception_handler_owner : ExceptionHandlerOwnershipValidator?
    @calls_by_span : Hash(Tuple(Int64, Int64), Array(SyntaxNode))
    @arguments_by_key : Hash(Int64, Array(SyntaxNode))
    @type_arguments_by_key : Hash(Int64, Array(SyntaxNode))
    @annotations_by_span : Hash(Tuple(Int64, Int64), Array(SyntaxNode))
    @call_block_source_shape : CallBlockSourceShapeValidator

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @source_index : NamedCallArgumentsSourceIndex,
      exception_handler_owner : ExceptionHandlerOwnershipValidator? = nil,
    )
      @exception_handler_owner = exception_handler_owner
      @layout = SyntaxSourceLayout.new(@revision)
      @call_block_source_shape = CallBlockSourceShapeValidator.new(@revision, @layout, @nodes)
      @calls_by_span = Hash(Tuple(Int64, Int64), Array(SyntaxNode)).new do |nodes, span|
        nodes[span] = [] of SyntaxNode
      end
      @arguments_by_key = Hash(Int64, Array(SyntaxNode)).new do |nodes, start_byte|
        nodes[start_byte] = [] of SyntaxNode
      end
      @type_arguments_by_key = Hash(Int64, Array(SyntaxNode)).new do |nodes, start_byte|
        nodes[start_byte] = [] of SyntaxNode
      end
      @annotations_by_span = Hash(Tuple(Int64, Int64), Array(SyntaxNode)).new do |nodes, span|
        nodes[span] = [] of SyntaxNode
      end
      @nodes.each do |node|
        if node.kind.call?
          @calls_by_span[{node.span.start_byte, node.span.end_byte}] << node
        elsif node.kind.annotation?
          @annotations_by_span[{node.span.start_byte, node.span.end_byte}] << node
        elsif node.kind.named_argument?
          key = node.name_span || raise ArgumentError.new(ERROR)
          @arguments_by_key[key.start_byte] << node
        elsif node.kind.named_type_argument?
          key = node.name_span || raise ArgumentError.new(ERROR)
          @type_arguments_by_key[key.start_byte] << node
        end
      end
    end

    def validate_ownership!(parent_index : Array(Int32)) : Set(NodeRef)
      raise ArgumentError.new("NamedArgument parent map must match the syntax arena") unless parent_index.size == @nodes.size
      raise ArgumentError.new("named-call source index is incomplete") unless @source_index.complete?
      @root.validate_for!(@root.owner, @nodes.size.to_i64)
      parent_slot = build_parent_slots(parent_index)
      if exception_handler_owner = @exception_handler_owner
        raise ArgumentError.new(ERROR) unless exception_handler_owner.parent_routes_match?(parent_index, parent_slot)
      end

      source_occurrences = @source_index.occurrences
      unless source_occurrences.empty?
        root = resolve(@root)
        unless @source_index.covers_significant_source_extent?(root.span)
          raise ArgumentError.new(ERROR)
        end
      end

      occurrences_by_call = Hash(Tuple(Int64, Int64), Array(NamedCallArgumentsOccurrenceFact)).new do |facts, span|
        facts[span] = [] of NamedCallArgumentsOccurrenceFact
      end
      source_occurrences.each do |occurrence|
        key = {occurrence.call_span.start_byte, occurrence.call_span.end_byte}
        occurrences_by_call[key] << occurrence
      end

      @source_index.calls.each do |call_fact|
        validate_indexed_call_occurrences!(call_fact, occurrences_by_call, parent_index)
      end
      @source_index.command_calls.each do |call_fact|
        validate_indexed_call_occurrences!(call_fact, occurrences_by_call, parent_index)
      end

      sealed = Set(NodeRef).new
      covered_keys = Set(Int64).new
      covered_type_keys = Set(Int64).new
      validate_annotation_named_arguments!(parent_index, covered_keys, sealed)
      source_occurrences.each do |occurrence|
        key_start = occurrence.name_span.start_byte
        if type_argument_for_occurrence?(occurrence, parent_index)
          unless !covered_keys.includes?(key_start) && !covered_type_keys.includes?(key_start)
            raise ArgumentError.new(ERROR)
          end
          covered_type_keys << key_start
          next
        end

        candidates = @arguments_by_key[key_start]?
        unless candidates && candidates.size == 1 && !covered_keys.includes?(key_start)
          raise ArgumentError.new(ERROR)
        end
        argument = candidates.first
        validate_occurrence!(occurrence, argument, parent_index)
        covered_keys << key_start
        sealed << argument.ref
      end

      # Reverse coverage prevents a forged, moved, retagged, or nested-key
      # wrapper from acquiring membership merely because its local shape fits.
      annotation_key_starts = @source_index.annotation_named_arguments.map(&.name_span.start_byte).to_set
      @nodes.each do |node|
        next unless node.kind.named_argument?
        key = node.name_span || raise ArgumentError.new(ERROR)
        candidates = @source_index.occurrence_at(key.start_byte)
        source_owned = candidates || annotation_key_starts.includes?(key.start_byte)
        unless source_owned && covered_keys.includes?(key.start_byte) && sealed.includes?(node.ref)
          raise ArgumentError.new(ERROR)
        end
      end

      sealed
    end

    private def validate_annotation_named_arguments!(
      parent_index : Array(Int32),
      covered_keys : Set(Int64),
      sealed : Set(NodeRef),
    ) : Nil
      slots_by_annotation = Hash(Tuple(Int64, Int64), Array(Tuple(Int32, String))).new do |slots, span|
        slots[span] = [] of Tuple(Int32, String)
      end

      ordered_annotation_arguments = @source_index.annotation_named_arguments.sort_by(&.name_span.start_byte)
      ordered_annotation_arguments.each do |occurrence|
        annotation_span = occurrence.annotation_span
        key_span = occurrence.name_span
        colon_span = occurrence.colon_span
        annotation_span.validate_for!(@revision)
        key_span.validate_for!(@revision)
        colon_span.validate_for!(@revision)
        annotation_key = {annotation_span.start_byte, annotation_span.end_byte}
        annotations = @annotations_by_span[annotation_key]?
        arguments = @arguments_by_key[key_span.start_byte]?
        unless annotations && annotations.size == 1 && arguments && arguments.size == 1 &&
               !covered_keys.includes?(key_span.start_byte)
          raise ArgumentError.new(ERROR)
        end

        annotation_node = annotations.first
        argument = arguments.first
        argument_index = argument.ref.index.to_i32
        parent_index_value = parent_index[argument_index]?
        slot = annotation_node.children.index(argument.ref)
        value_ref = argument.children.first?
        value = value_ref.try { |ref| resolve(ref) }
        name_span = argument.name_span
        fact = @source_index.annotation_at(annotation_node.span.start_byte, annotation_node.span.end_byte)
        unless annotation_node.kind.annotation? &&
               fact && fact.path_span.start_byte < key_span.start_byte && key_span.end_byte < fact.closing_span.start_byte &&
               parent_index_value == annotation_node.ref.index.to_i32 && slot && slot > 0 &&
               annotation_node.children[slot] == argument.ref && name_span &&
               argument.name == occurrence.name && same_span?(name_span, key_span) &&
               argument.span.start_byte == key_span.start_byte && value && argument.children.size == 1 &&
               colon_span.start_byte == key_span.end_byte && colon_span.end_byte == colon_span.start_byte + 1 &&
               @revision.byte_at(colon_span.start_byte) == ':'.ord.to_u8 &&
               @layout.skip_complete_syntax_trivia(colon_span.end_byte, value.span.start_byte) == value.span.start_byte &&
               argument.span.end_byte == value.span.end_byte
          raise ArgumentError.new(ERROR)
        end

        validate_named_value_variables!(value.not_nil!)
        slots_by_annotation[annotation_key] << {slot.not_nil!, occurrence.name}
        covered_keys << key_span.start_byte
        sealed << argument.ref
      end

      slots_by_annotation.each do |span, slots|
        annotation_node = @annotations_by_span[span]?.try(&.first?) || raise ArgumentError.new(ERROR)
        ordered = slots.sort_by do |slot_and_name|
          slot_and_name[0]
        end
        names = ordered.map do |slot_and_name|
          slot_and_name[1]
        end
        raise ArgumentError.new(ERROR) unless names.uniq.size == names.size
        first_named_pair = ordered.first
        first_named_slot = first_named_pair[0]
        annotation_node.children.each_with_index do |ref, child_index|
          next if child_index < first_named_slot
          raise ArgumentError.new(ERROR) unless resolve(ref).kind.named_argument?
        end
      end
    end

    private def validate_indexed_call_occurrences!(
      call_fact : NamedCallArgumentsCallFact | CommandNamedCallFact,
      occurrences_by_call : Hash(Tuple(Int64, Int64), Array(NamedCallArgumentsOccurrenceFact)),
      parent_index : Array(Int32),
    ) : Nil
      occurrences = occurrences_by_call[{call_fact.call_span.start_byte, call_fact.call_span.end_byte}]?
      return unless occurrences && !occurrences.empty?

      type_owned = false
      expression_owned = false
      occurrences.each do |occurrence|
        if type_argument_for_occurrence?(occurrence, parent_index)
          type_owned = true
        else
          expression_owned = true
        end
      end

      # The source index intentionally recognizes identifier-shaped keys;
      # GenericType validation owns the complete type argument list, including
      # quoted keys that are not method-call occurrences. A single source call
      # envelope cannot mix type and expression NamedArgument ownership.
      raise ArgumentError.new(ERROR) if type_owned && expression_owned
      return if type_owned

      validate_source_argument_order!(call_fact, occurrences)
    end

    # The byte-only named-call index also sees the `(` in nested named
    # GenericType syntax such as NamedTuple(path: String?). Treat that source
    # occurrence as type syntax only when the complete type wrapper, direct
    # GenericType argument edge, generic base path, and call-like source
    # geometry agree. This leaves real expression NamedArgument coverage and
    # its ordering checks unchanged.
    private def type_argument_for_occurrence?(
      occurrence : NamedCallArgumentsOccurrenceFact,
      parent_index : Array(Int32),
    ) : SyntaxNode?
      candidates = @type_arguments_by_key[occurrence.name_span.start_byte]?
      return nil unless candidates && candidates.size == 1

      wrapper = candidates.first
      wrapper_name_span = wrapper.name_span
      return nil unless wrapper.kind.named_type_argument? && wrapper.name == occurrence.name &&
                        wrapper_name_span && same_span?(wrapper_name_span, occurrence.name_span) &&
                        same_span?(wrapper.span, occurrence.argument_span) && wrapper.children.size == 1

      value = resolve(wrapper.children.first)
      return nil unless same_span?(value.span, occurrence.value_span)

      wrapper_index = wrapper.ref.index.to_i32
      generic_index = parent_index[wrapper_index]?
      return nil unless generic_index && generic_index >= 0
      generic = @nodes[generic_index]?
      return nil unless generic && generic.kind.generic_type? && generic.children.size > 1 &&
                        generic.children.includes?(wrapper.ref)
      slot = generic.children.index(wrapper.ref)
      return nil unless slot && slot > 0

      call_fact = @source_index.call_at(occurrence.call_span.start_byte, occurrence.call_span.end_byte)
      return nil unless call_fact && call_fact.call_form == CallForm::ParenthesizedDirect &&
                        occurrence.call_form == call_fact.call_form && call_fact.receiver_span.nil? &&
                        same_span?(occurrence.call_span, call_fact.call_span) &&
                        call_fact.call_span.end_byte == generic.span.end_byte

      base_ref = generic.children.first?
      return nil unless base_ref
      base = resolve(base_ref)
      return nil unless base.kind.path? && !base.path_is_absolute &&
                        base.span.start_byte == generic.span.start_byte &&
                        base.span.end_byte == call_fact.name_span.end_byte

      final_segment_ref = base.children.last?
      return nil unless final_segment_ref
      final_segment = resolve(final_segment_ref)
      return nil unless final_segment.kind.path_segment? &&
                        same_span?(final_segment.span, call_fact.name_span) &&
                        source_text(final_segment.span) == source_text(call_fact.name_span)

      # Unqualified and relative-qualified bases are authenticated by the
      # enclosing validated Path. The call scanner starts at the final path
      # segment for qualified names, so its span may begin after the Path.
      return nil unless base.span.start_byte <= call_fact.call_span.start_byte &&
                        call_fact.name_span.end_byte == base.span.end_byte

      wrapper
    end

    private def validate_source_argument_order!(
      call_fact : NamedCallArgumentsCallFact | CommandNamedCallFact,
      occurrences : Array(NamedCallArgumentsOccurrenceFact),
    ) : Nil
      valid_call_form = if call_fact.is_a?(NamedCallArgumentsCallFact)
                          call_fact.call_form.in?(CallForm::ParenthesizedDirect, CallForm::ReceiverParenthesized)
                        else
                          call_fact.call_form.in?(CallForm::ImplicitArguments, CallForm::ReceiverCommandArguments)
                        end
      unless valid_call_form &&
             occurrences.size <= call_fact.argument_count && call_fact.argument_count > 0
        raise ArgumentError.new(ERROR)
      end

      names = Set(String).new
      order = occurrences.sort_by(&.argument_index)
      first_named = order.first? || raise ArgumentError.new(ERROR)
      order.each_with_index do |occurrence, index|
        if names.includes?(occurrence.name) || occurrence.order_index != index ||
           occurrence.argument_index != first_named.argument_index + index
          raise ArgumentError.new(ERROR)
        end
        names << occurrence.name
        unless occurrence.call_form == call_fact.call_form &&
               occurrence.argument_index >= 0 && occurrence.argument_index < call_fact.argument_count &&
               occurrence.call_child_index == occurrence.argument_index + (call_fact.receiver_span.nil? ? 0 : 1)
          raise ArgumentError.new(ERROR)
        end
      end

      # This parser slice admits only a contiguous named suffix. If source
      # resumes with a positional argument after a key, the tree must not be
      # able to manufacture ownership by omitting that unsupported source fact.
      # A source-authenticated final shorthand segment follows that suffix but
      # does not change the named occurrence indexes.
      last_named = order.last
      final_shorthand = call_fact.final_shorthand_marker_span
      final_block_argument = call_fact.final_block_argument_marker_span
      if final_shorthand && final_block_argument
        raise ArgumentError.new(ERROR)
      end
      expected_last_named_index = call_fact.argument_count - ((final_shorthand || final_block_argument) ? 2 : 1)
      unless last_named && expected_last_named_index >= 0 && last_named.argument_index == expected_last_named_index
        raise ArgumentError.new(ERROR)
      end
    end

    private def validate_occurrence!(
      occurrence : NamedCallArgumentsOccurrenceFact,
      argument : SyntaxNode,
      parent_index : Array(Int32),
    ) : Nil
      call_span = occurrence.call_span
      call_fact = if occurrence.call_form.in?(CallForm::ParenthesizedDirect, CallForm::ReceiverParenthesized)
                    @source_index.call_at(call_span.start_byte, call_span.end_byte)
                  elsif occurrence.call_form.in?(CallForm::ImplicitArguments, CallForm::ReceiverCommandArguments)
                    @source_index.command_call_at(call_span.start_byte, call_span.end_byte)
                  else
                    nil
                  end
      unless call_fact && call_fact.call_form == occurrence.call_form
        raise ArgumentError.new(ERROR)
      end

      key_span = occurrence.name_span
      colon_span = occurrence.colon_span
      value_span = occurrence.value_span
      argument_span = occurrence.argument_span
      key_span.validate_for!(@revision)
      colon_span.validate_for!(@revision)
      value_span.validate_for!(@revision)
      argument_span.validate_for!(@revision)
      call_span.validate_for!(@revision)
      unless key_span.start_byte == argument_span.start_byte &&
             key_span.end_byte <= colon_span.start_byte && colon_span.end_byte == colon_span.start_byte + 1 &&
             @revision.byte_at(colon_span.start_byte) == ':'.ord.to_u8 &&
             colon_span.end_byte <= value_span.start_byte &&
             argument_span.end_byte == value_span.end_byte &&
             argument.name == occurrence.name && argument.name_span.try(&.start_byte) == key_span.start_byte &&
             argument.name_span.try(&.end_byte) == key_span.end_byte &&
             same_span?(argument.span, argument_span) && argument.children.size == 1
        raise ArgumentError.new(ERROR)
      end

      value = resolve(argument.children.first)
      unless same_span?(value.span, value_span)
        raise ArgumentError.new(ERROR)
      end
      validate_named_value_variables!(value)

      argument_index = argument.ref.index.to_i32
      parent = parent_index[argument_index]?
      unless parent && parent >= 0
        raise ArgumentError.new(ERROR)
      end
      call = @nodes[parent]?
      call_candidates = @calls_by_span[{call_span.start_byte, call_span.end_byte}]?
      unless call && call.kind.call? && call.span.start_byte == call_span.start_byte &&
             call.span.end_byte == call_span.end_byte && call_form_matches_source?(call.call_form, call_fact) &&
             call.name_span && same_span?(call.name_span.not_nil!, call_fact.name_span) &&
             call.name == source_text(call_fact.name_span) && call_candidates &&
             call_candidates.size == 1 && call_candidates.first.ref == call.ref
        raise ArgumentError.new(ERROR)
      end

      receiver_offset = if call_fact.call_form.in?(CallForm::ReceiverParenthesized, CallForm::ReceiverCommandArguments)
                          receiver_span = call_fact.receiver_span || raise ArgumentError.new(ERROR)
                          receiver = call.children.first?.try { |ref| resolve(ref) }
                          unless receiver && same_span?(receiver.span, receiver_span)
                            raise ArgumentError.new(ERROR)
                          end
                          1
                        else
                          raise ArgumentError.new(ERROR) unless call_fact.receiver_span.nil?
                          0
                        end
      expected_children = call_fact.argument_count + receiver_offset
      unless call.children.size == expected_children &&
             occurrence.call_child_index == occurrence.argument_index + receiver_offset &&
             call.children[occurrence.call_child_index]? == argument.ref &&
             parent_index[argument_index] == call.ref.index.to_i32
        raise ArgumentError.new(ERROR)
      end

      if marker_span = call_fact.final_shorthand_marker_span
        final_ref = call.children.last?
        final_block = final_ref.try { |ref| resolve(ref) }
        unless final_block && final_block.kind.shorthand_block? &&
               final_block.span.start_byte == marker_span.start_byte &&
               final_block.span.end_byte >= marker_span.end_byte
          raise ArgumentError.new(ERROR)
        end
      end

      if marker_span = call_fact.final_block_argument_marker_span
        final_ref = call.children.last?
        final_argument = final_ref.try { |ref| resolve(ref) }
        unless final_argument && final_argument.kind.block_argument? &&
               final_argument.span.start_byte == marker_span.start_byte &&
               final_argument.span.end_byte > marker_span.end_byte
          raise ArgumentError.new(ERROR)
        end
      end

      validate_visibility_prefix_pruning!(call, parent_index)

      if call_fact.is_a?(NamedCallArgumentsCallFact)
        unless call_fact.opening_paren_span.start_byte < call_fact.closing_paren_span.start_byte &&
               @revision.byte_at(call_fact.opening_paren_span.start_byte) == '('.ord.to_u8 &&
               @revision.byte_at(call_fact.closing_paren_span.start_byte) == ')'.ord.to_u8 &&
               call_fact.parentheses_span.start_byte == call_fact.opening_paren_span.start_byte &&
               call_fact.parentheses_span.end_byte == call_fact.closing_paren_span.end_byte &&
               call_fact.call_span.end_byte == call_fact.closing_paren_span.end_byte
          raise ArgumentError.new(ERROR)
        end
        trailing_after = occurrence.argument_index == call_fact.argument_count - 1 && call_fact.trailing_comma
        raise ArgumentError.new(ERROR) unless occurrence.trailing_comma_after == trailing_after
      else
        validate_command_call_source_geometry!(call, call_fact, receiver_offset)
        raise ArgumentError.new(ERROR) unless !call_fact.trailing_comma && !occurrence.trailing_comma_after
      end
    end

    private def validate_command_call_source_geometry!(
      call : SyntaxNode,
      call_fact : CommandNamedCallFact,
      receiver_offset : Int32,
    ) : Nil
      arguments = call.children[receiver_offset..].map { |ref| resolve(ref) }
      raise ArgumentError.new(ERROR) if arguments.empty? || call_fact.trailing_comma

      valid_layout = if call_fact.call_form == CallForm::ImplicitArguments
                       @call_block_source_shape.valid_implicit_arguments_layout?(
                         call_fact.call_span,
                         call_fact.name_span,
                         arguments
                       )
                     elsif call_fact.call_form == CallForm::ReceiverCommandArguments
                       receiver = call.children.first?.try { |ref| resolve(ref) }
                       !!(receiver && @call_block_source_shape.valid_receiver_command_arguments_layout?(
                         call_fact.call_span,
                         receiver.span,
                         call_fact.name_span,
                         arguments
                       ))
                     else
                       false
                     end
      raise ArgumentError.new(ERROR) unless valid_layout &&
                                            call_fact.call_span.end_byte == arguments.last.span.end_byte
    end

    private def build_parent_slots(parent_index : Array(Int32)) : Array(Int32)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          unless child >= 0 && child < @nodes.size && parent_index[child]? == parent && slots[child] == -1
            raise ArgumentError.new("#{ERROR}: parent slots must match the syntax arena")
          end
          slots[child] = slot.to_i32
        end
      end
      slots
    end

    # This is a pruning check, not a grammar admission rule: a candidate tree
    # may not erase a visibility wrapper that remains in the source immediately
    # before a direct nominal method member.
    private def validate_visibility_prefix_pruning!(call : SyntaxNode, parent_index : Array(Int32)) : Nil
      current_index = call.ref.index.to_i32
      while parent_index_value = parent_index[current_index]?
        break if parent_index_value < 0

        parent = @nodes[parent_index_value]?
        break unless parent
        if parent.kind.method_body?
          method_index = parent_index[parent_index_value]?
          if method_index && method_index >= 0
            method = @nodes[method_index]?
            method_parent = parent_index[method_index]?
            if method && method.kind.method_def? && method_parent && method_parent >= 0 &&
               @nodes[method_parent].kind.nominal_body? &&
               authored_visibility_prefix_without_wrapper?(method, parent_index)
              raise ArgumentError.new(ERROR)
            end
          end
        end
        current_index = parent_index_value
      end
    end

    # A complete candidate may not gain direct-member ownership by dropping
    # a private/protected wrapper that is still authored in the source gap.
    private def authored_visibility_prefix_without_wrapper?(
      method : SyntaxNode,
      parent_index : Array(Int32),
    ) : Bool
      body_index = parent_index[method.ref.index.to_i32]?
      return false unless body_index && body_index >= 0
      body = @nodes[body_index]?
      return false unless body && body.kind.nominal_body?
      position = body.children.index(method.ref)
      return false unless position

      prefix_start = if position > 0
                       previous_ref = body.children[position - 1]
                       @nodes[previous_ref.index.to_i32].span.end_byte
                     else
                       owner_index = parent_index[body_index]?
                       return false unless owner_index && owner_index >= 0
                       owner = @nodes[owner_index]?
                       return false unless owner && owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
                                           owner.children.last? == body.ref
                       header_end = owner.children.size - 1
                       return false if header_end <= 0
                       header_children = owner.children[0...header_end]
                       header_ref = header_children.last?
                       return false unless header_ref
                       @nodes[header_ref.index.to_i32].span.end_byte
                     end

      candidate = @layout.skip_complete_control_separators(prefix_start, method.span.start_byte)
      return false unless candidate && candidate < method.span.start_byte

      {"private", "protected"}.any? do |keyword|
        @layout.keyword_matches_at?(candidate, keyword) &&
          @layout.skip_horizontal_only(candidate + keyword.bytesize, method.span.start_byte) == method.span.start_byte
      end
    end

    private def call_form_matches_source?(
      form : CallForm?,
      call_fact : NamedCallArgumentsCallFact | CommandNamedCallFact,
    ) : Bool
      return false unless form
      if call_fact.is_a?(CommandNamedCallFact)
        return form == call_fact.call_form &&
          form.in?(CallForm::ImplicitArguments, CallForm::ReceiverCommandArguments)
      end

      return false unless parenthesized_base_form(form) == call_fact.call_form

      shorthand_form = form.in?(CallForm::ParenthesizedDirectShorthand,
        CallForm::ReceiverParenthesizedShorthand,
        CallForm::ReceiverParenthesizedShorthandWithArguments)
      shorthand_form == !call_fact.final_shorthand_marker_span.nil?
    end

    private def parenthesized_base_form(form : CallForm) : CallForm?
      case form
      when CallForm::ParenthesizedDirect, CallForm::ParenthesizedDirectShorthand
        CallForm::ParenthesizedDirect
      when CallForm::ReceiverParenthesized, CallForm::ReceiverParenthesizedShorthand,
           CallForm::ReceiverParenthesizedShorthandWithArguments
        CallForm::ReceiverParenthesized
      else
        nil
      end
    end

    private def source_text(span : SourceSpan) : String
      String.new(@revision.bytes[span.start_byte.to_i32...span.end_byte.to_i32])
    end

    # A named value's tree may contain Vars below calls, operators, or other
    # expression wrappers. Authenticate each such spelling against its own
    # source span so a forged descendant cannot ride on the value root's span.
    private def validate_named_value_variables!(value : SyntaxNode) : Nil
      pending = [] of NodeRef
      pending << value.ref
      until pending.empty?
        node = resolve(pending.pop)
        if node.kind.var?
          name = node.name || raise ArgumentError.new(ERROR)
          unless @layout.valid_identifier_spelling?(name) && @layout.span_matches?(node.span, name)
            raise ArgumentError.new(ERROR)
          end
        end
        node.children.each { |child| pending << child }
      end
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end

    private def resolve(ref : NodeRef) : SyntaxNode
      ref.validate_for!(@root.owner, @nodes.size.to_i64)
      @nodes[ref.index.to_i32]
    end
  end
end
