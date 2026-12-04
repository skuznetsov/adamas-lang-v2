require "set"

module AdamasV2
  # Shared recursive shape check for the IsAPredicate type slot. The parser,
  # per-node shape pass, and whole-tree ownership pass use the same closed
  # syntax profile so no one admits a shallow or foreign nested child.
  # NamedTypeArgument is admitted only as a direct GenericType argument and
  # keeps its existing source/shape validator. Generic delimiters and
  # argument order use the shared declaration validator.
  private class IsAPredicateTypeTreeValidator
    @generic_type_validator : SyntaxNodeDeclarationValidator
    @named_type_argument_validator : NamedTypeArgumentShapeValidator
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode))
      @layout = SyntaxSourceLayout.new(@revision)
      @generic_type_validator = SyntaxNodeDeclarationValidator.new(@revision, @layout, @nodes)
      @named_type_argument_validator = NamedTypeArgumentShapeValidator.new(@revision)
    end

    def valid?(root : NodeRef) : Bool
      valid?(root) { |ref| resolve_from_nodes(ref) }
    end

    # ParseSession uses this overload to authenticate the just-built subtree
    # without taking an O(total-arena-size) snapshot for each predicate.
    def valid?(root : NodeRef, &resolver : NodeRef -> SyntaxNode?) : Bool
      return false unless @revision.valid_utf8?

      root_node = yield root
      return false unless root_node && root_node.ref == root && root_type_kind?(root_node)

      pending = [] of Tuple(NodeRef, Bool, Bool)
      pending << {root, false, false}
      visited = Set(Int32).new
      until pending.empty?
        ref, allow_question_suffix, allow_typeof = pending.pop
        node = yield ref
        return false unless node && node.ref == ref
        index = ref.index.to_i32
        return false if visited.includes?(index)
        visited << index
        node.span.validate_for!(@revision)

        children = node.children
        case node.kind
        when .type_of?
          return false unless allow_typeof
          # TypeOf's expression source/shape is validated by its dedicated
          # whole-tree source validator; within StaticArray it is one opaque
          # type argument and its expression is not traversed as type syntax.
        when .path?
          return false if children.empty?
          path_children = [] of SyntaxNode
          children.each do |child_ref|
            child = yield child_ref
            return false unless child && child.ref == child_ref && child.kind.path_segment? &&
                                child.children.empty? && contained?(node, child)
            path_children << child
          end
          return false unless valid_type_node_shape?(node, path_children) &&
                              complete_path_token_end?(node.span.end_byte, allow_question_suffix)
        when .generic_type?
          return false if children.size < 2
          type_children = [] of SyntaxNode
          children.each do |child_ref|
            child = yield child_ref
            return false unless child && child.ref == child_ref && contained?(node, child)
            type_children << child
          end
          return false unless type_children.first.kind.path? && valid_type_node_shape?(node, type_children)
          children.each { |child_ref| pending << {child_ref, false, allow_typeof} }
        when .named_type_argument?
          return false unless children.size == 1
          child_ref = children.first
          child = yield child_ref
          return false unless child && child.ref == child_ref && contained?(node, child) &&
                              valid_named_type_argument_shape?(node, child)
          pending << {child_ref, false, allow_typeof}
        when .union_type?
          return false if children.size < 2
          type_children = [] of SyntaxNode
          children.each do |child_ref|
            child = yield child_ref
            return false unless child && child.ref == child_ref && contained?(node, child)
            type_children << child
          end
          return false unless valid_type_node_shape?(node, type_children)
          children.each { |child_ref| pending << {child_ref, false, allow_typeof} }
        when .static_array_type?
          return false unless children.size == 2
          element = yield children[0]
          size = yield children[1]
          return false unless element && size && element.ref == children[0] && size.ref == children[1] &&
                              contained?(node, element) && contained?(node, size) &&
                              element.kind.common_type_root? &&
                              (size.kind.number_literal? ? size.children.empty? : size.kind.common_type_root?) &&
                              valid_type_node_shape?(node, [element, size])
          pending << {element.ref, false, allow_typeof}
          pending << {size.ref, false, true} unless size.kind.number_literal?
        when .grouped_type?, .nilable_type?, .pointer_type?
          return false unless children.size == 1
          child_ref = children.first
          child = yield child_ref
          return false unless child && child.ref == child_ref && contained?(node, child) &&
                              valid_type_node_shape?(node, [child])
          pending << {child_ref, node.kind.nilable_type?, allow_typeof}
        else
          return false
        end
      end

      true
    rescue ArgumentError
      false
    end

    private def resolve_from_nodes(ref : NodeRef) : SyntaxNode?
      return nil if ref.index < 0 || ref.index >= @nodes.size
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end

    private def root_type_kind?(node : SyntaxNode) : Bool
      node.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType,
        SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType,
        SyntaxNodeKind::NilableType, SyntaxNodeKind::PointerType,
        SyntaxNodeKind::StaticArrayType)
    end

    private def valid_type_node_shape?(node : SyntaxNode, children : Array(SyntaxNode)) : Bool
      input = SyntaxNodeShapeInput.new(@revision, node, children, [] of SyntaxNode)
      @generic_type_validator.validate!(input, SyntaxNodeShapeFacts.new(node))
      true
    rescue ArgumentError
      false
    end

    private def valid_named_type_argument_shape?(node : SyntaxNode, child : SyntaxNode) : Bool
      input = SyntaxNodeShapeInput.new(@revision, node, [child], [] of SyntaxNode)
      @named_type_argument_validator.validate!(input)
      true
    rescue ArgumentError
      false
    end

    private def contained?(parent : SyntaxNode, child : SyntaxNode) : Bool
      child.span.start_byte >= parent.span.start_byte && child.span.end_byte <= parent.span.end_byte
    end

    # A Path span may otherwise borrow the prefix of a longer identifier.
    private def complete_path_token_end?(offset : Int64, allow_question_suffix : Bool) : Bool
      return true if offset >= @revision.byte_size

      byte = @revision.byte_at(offset)
      return true if allow_question_suffix && byte == 0x3f_u8

      !(identifier_part?(byte) || byte.in?(0x3f_u8, 0x21_u8))
    end

    private def identifier_part?(byte : UInt8) : Bool
      byte >= 0x80_u8 || byte == 0x5f_u8 ||
        (byte >= 0x41_u8 && byte <= 0x5a_u8) ||
        (byte >= 0x61_u8 && byte <= 0x7a_u8) ||
        (byte >= 0x30_u8 && byte <= 0x39_u8)
    end
  end

  # Authenticates the source corridor and payload-free receiver/type shape for
  # the measured `receiver.is_a?(Type)` syntax. Shared expression and type
  # validators decide which parent slots may contain the predicate.
  private class IsAPredicateShapeValidator
    @type_tree_validator : IsAPredicateTypeTreeValidator?
    @nodes : Array(SyntaxNode)?

    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      nodes : Array(SyntaxNode)? = nil,
    )
      @source_index = IsAPredicateSourceIndex.new(@revision, @layout.experimental_adamas?)
      @nodes = nodes
      @type_tree_validator = nodes.try { |tree_nodes| IsAPredicateTypeTreeValidator.new(@revision, tree_nodes) }
    end

    # ParseSession runs this before arena publication to preserve the existing
    # tree-free refusal for malformed receiver/type shapes. Parent expression
    # ownership is deliberately left to the ordinary expression validators.
    def first_unshaped(nodes : Array(SyntaxNode)) : SyntaxNode?
      return nil unless nodes.any?(&.kind.is_a_predicate?)
      return nodes.find(&.kind.is_a_predicate?) unless @revision.valid_utf8?

      type_tree_validator = IsAPredicateTypeTreeValidator.new(@revision, nodes)
      nodes.each do |node|
        next unless node.kind.is_a_predicate?
        return node unless node.children.size == 2

        receiver = resolve(nodes, node.children[0])
        type = resolve(nodes, node.children[1])
        return node unless receiver && type && valid_receiver_shape?(receiver, nodes) &&
                           type_tree_validator.valid?(type.ref) &&
                           valid_source_layout?(receiver.span, type.span, node.span)
      end
      nil
    end

    def valid_source_layout?(receiver_span : SourceSpan, type_span : SourceSpan, predicate_span : SourceSpan) : Bool
      receiver_span.validate_for!(@revision)
      type_span.validate_for!(@revision)
      predicate_span.validate_for!(@revision)
      receiver_origin = if receiver_span.start_byte == receiver_span.end_byte
                          @source_index.authored_shorthand_receiver_start?(receiver_span.start_byte)
                        else
                          @source_index.authored_receiver_start?(receiver_span.start_byte) ||
                            @source_index.authored_shorthand_receiver_start?(receiver_span.start_byte)
                        end
      return false unless predicate_span.start_byte == receiver_span.start_byte &&
                          receiver_span.end_byte < type_span.start_byte &&
                          type_span.end_byte <= predicate_span.end_byte &&
                          receiver_origin

      dot = @layout.skip_complete_syntax_trivia(receiver_span.end_byte, predicate_span.end_byte)
      return false unless dot && dot < type_span.start_byte && @revision.byte_at(dot) == '.'.ord.to_u8

      keyword = @layout.skip_complete_syntax_trivia(dot + 1, type_span.start_byte)
      return false unless keyword && @source_index.authored_is_a_token?(keyword)

      keyword_end = keyword + "is_a?".bytesize.to_i64
      return false unless keyword_end <= type_span.start_byte && @layout.keyword_matches_at?(keyword, "is_a?")

      opener = @layout.skip_complete_syntax_trivia(keyword_end, predicate_span.end_byte)
      return false unless opener

      if opener < predicate_span.end_byte && @revision.byte_at(opener) == '('.ord.to_u8
        closing = predicate_span.end_byte - 1
        return false unless closing > opener && @revision.byte_at(closing) == ')'.ord.to_u8 &&
                            @layout.skip_complete_syntax_trivia(opener + 1, type_span.start_byte) == type_span.start_byte &&
                            @layout.skip_complete_syntax_trivia(type_span.end_byte, closing) == closing

        true
      else
        # Keep the outer bare-predicate corridor on one line; recursive type
        # validation owns trivia inside generic and grouped delimiters.
        opener == type_span.start_byte && keyword_end < type_span.start_byte &&
          @layout.skip_horizontal_only(keyword_end, type_span.start_byte) == type_span.start_byte &&
          type_span.end_byte == predicate_span.end_byte
      end
    rescue ArgumentError
      false
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      refs = node.children
      node.span.validate_for!(@revision)

      unless input.revision.id == @revision.id && node.kind.is_a_predicate? &&
             valid_metadata_absence?(node) && children.size == 2 && refs.size == 2 &&
             children.each_with_index.all? { |child, index| child.ref == refs[index] }
        raise ArgumentError.new("IsAPredicate requires an ordered receiver and type with no payload or metadata")
      end

      receiver = children[0]
      type = children[1]
      valid_receiver_span = receiver.span.start_byte < receiver.span.end_byte ||
                            (receiver.kind.implicit_block_receiver? && receiver.span.start_byte == receiver.span.end_byte)
      unless valid_receiver_shape?(receiver, @nodes) && valid_type_shape?(type) &&
             valid_receiver_span &&
             type.span.start_byte < type.span.end_byte &&
             valid_source_layout?(receiver.span, type.span, node.span)
        raise ArgumentError.new("IsAPredicate source layout must authenticate its receiver, type, and authored is_a? token")
      end
    end

    private def valid_metadata_absence?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty?
    end

    private def valid_receiver_shape?(node : SyntaxNode, nodes : Array(SyntaxNode)?) : Bool
      case node.kind
      when .implicit_block_receiver?
        node.children.empty? && node.span.start_byte == node.span.end_byte
      when .var?, .instance_variable?
        node.children.empty?
      when .cast?
        return false unless @layout.experimental_adamas? && node.child_count == 2
        target = nodes.try { |tree_nodes| resolve(tree_nodes, node.children.last) }
        target.try(&.kind.union_type?) == true
      when .expressions_paren?
        return false unless node.children.size == 1
        child = nodes.try { |tree_nodes| resolve(tree_nodes, node.children.first) }
        child.try { |value| value.kind.var? && value.children.empty? } == true
      when .call?
        case node.call_form
        when CallForm::Implicit
          node.children.empty?
        when CallForm::Receiver
          return false unless node.children.size == 1
          child = nodes.try { |tree_nodes| resolve(tree_nodes, node.children.first) }
          child.try do |value|
            (value.kind.var? && value.children.empty?) ||
              (value.kind.call? && value.call_form == CallForm::Implicit && value.children.empty?) ||
              valid_shorthand_receiver_spine?(node, nodes)
          end == true
        else
          false
        end
      else
        false
      end
    end

    private def valid_shorthand_receiver_spine?(node : SyntaxNode, nodes : Array(SyntaxNode)?) : Bool
      return false unless node.kind.call? && node.call_form == CallForm::Receiver && node.children.size == 1
      start = node.span.start_byte
      return false unless @source_index.authored_shorthand_receiver_start?(start)

      child = nodes.try { |tree_nodes| resolve(tree_nodes, node.children.first) }
      return false unless child && child.span.start_byte == start
      if child.kind.implicit_block_receiver?
        child.children.empty? && child.span.start_byte == child.span.end_byte && child.span.start_byte == start
      else
        child.kind.call? && child.call_form == CallForm::Receiver && valid_shorthand_receiver_spine?(child, nodes)
      end
    end

    private def resolve(nodes : Array(SyntaxNode), ref : NodeRef) : SyntaxNode?
      return nil if ref.index < 0 || ref.index >= nodes.size
      node = nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end

    private def valid_type_shape?(node : SyntaxNode) : Bool
      @type_tree_validator.try(&.valid?(node.ref)) == true
    end
  end

  # Demand-driven source-origin index backed by the shared parser-demand
  # scanner. It records only authored tokens in root or interpolation code;
  # opaque scanner results stop later lookups from borrowing source bytes.
  private class IsAPredicateSourceIndex
    @tokens : Set(Int64)
    @receiver_starts : Set(Int64)
    @shorthand_receiver_starts : Set(Int64)
    @scan : LexScanCursor?
    @scanner_context : LexScanContext
    @last_candidate : LexScanCandidate?
    @stopped : Bool

    def initialize(@revision : SourceRevision, @experimental_adamas : Bool = false)
      @tokens = Set(Int64).new
      @receiver_starts = Set(Int64).new
      @shorthand_receiver_starts = Set(Int64).new
      @scan = @revision.valid_utf8? ? LexScanCursor.new(@revision, LexScanUse::ParserDemand) : nil
      @scanner_context = scanner_context
      @last_candidate = nil
      @stopped = !@revision.valid_utf8?
    end

    def authored_is_a_token?(offset : Int64) : Bool
      return false if offset < 0 || offset >= @revision.byte_size
      index_through(offset) unless @stopped
      @tokens.includes?(offset)
    end

    def authored_receiver_start?(offset : Int64) : Bool
      return false if offset < 0 || offset >= @revision.byte_size
      index_through(offset) unless @stopped
      @receiver_starts.includes?(offset)
    end

    def authored_shorthand_receiver_start?(offset : Int64) : Bool
      return false if offset < 0 || offset >= @revision.byte_size
      index_through(offset) unless @stopped
      @shorthand_receiver_starts.includes?(offset)
    end

    private def index_through(offset : Int64) : Nil
      while !@stopped
        cursor = @scan
        break unless cursor

        before = cursor.checkpoint
        if before.position.to_i64 >= @revision.byte_size
          @stopped = true
          break
        end
        if before.position.to_i64 > offset
          break
        end
        unless before.status == LexStatus::Complete
          @stopped = true
          break
        end

        candidate = cursor.consume(@scanner_context)
        unless candidate
          @stopped = true
          break
        end

        after = cursor.checkpoint
        if candidate.event_kind.unsupported? || candidate.event_kind.error? ||
           after.status != LexStatus::Complete || after.position <= before.position ||
           (candidate.event_kind.token? && authored_code_scope?(before) && no_space_shift_left?(candidate))
          @last_candidate = candidate
          @stopped = true
          break
        end

        index_token(candidate) if candidate.event_kind.token? && authored_code_scope?(before)
        @last_candidate = candidate
      end
    end

    private def index_token(candidate : LexScanCandidate) : Nil
      token_kind = candidate.token_kind
      return unless token_kind

      start = candidate.start_byte.to_i64
      case token_kind
      when .identifier?, .instance_variable?, .left_paren?
        @receiver_starts << start
      when .integer_literal?
        @receiver_starts << start if @experimental_adamas
      when .keyword?
        @tokens << start if candidate.token_value == "is_a?"
        @receiver_starts << start if @experimental_adamas && candidate.token_value.in?("true", "false")
      when .dot?
        previous = @last_candidate
        if previous && previous.event_kind.token? &&
           previous.token_kind.try(&.bitwise_and?) == true &&
           previous.finish_byte == candidate.start_byte
          @shorthand_receiver_starts << start
        end
      end
    end

    # Keep the existing heredoc/shift-left ambiguity boundary: this bounded
    # index cannot decide whether an adjacent name after `<<` is an operand or
    # a heredoc introducer, so it must not authenticate later source bytes.
    private def no_space_shift_left?(candidate : LexScanCandidate) : Bool
      return false unless candidate.token_kind.try(&.shift_left?) == true
      following = candidate.finish_byte.to_i64
      following >= @revision.byte_size || !@revision.byte_at(following).in?(0x20_u8, 0x09_u8)
    end

    private def authored_code_scope?(checkpoint : LexScanCheckpoint) : Bool
      return false unless checkpoint.macro_frames.empty?
      frames = checkpoint.string_frames
      return true if frames.empty?
      frames.top?.try(&.mode.interpolation_code?) == true
    end

    private def scanner_context : LexScanContext
      LexScanContext.new(
        LexScanDecision::DelimitedListIndex,
        ternary_delimiters_enabled: true,
        brace_call_block_tokens_enabled: true,
        floor_division_tokens_enabled: true,
        symbol_literals_enabled: true,
        common_brace_fat_arrow_tokens_enabled: true,
      )
    end
  end
end
