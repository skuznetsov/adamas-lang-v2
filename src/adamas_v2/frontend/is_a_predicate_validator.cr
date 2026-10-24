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

      pending = [] of Tuple(NodeRef, Bool)
      pending << {root, false}
      visited = Set(Int32).new
      until pending.empty?
        ref, allow_question_suffix = pending.pop
        node = yield ref
        return false unless node && node.ref == ref
        index = ref.index.to_i32
        return false if visited.includes?(index)
        visited << index
        node.span.validate_for!(@revision)

        children = node.children
        case node.kind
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
          children.each { |child_ref| pending << {child_ref, false} }
        when .named_type_argument?
          return false unless children.size == 1
          child_ref = children.first
          child = yield child_ref
          return false unless child && child.ref == child_ref && contained?(node, child) &&
                              valid_named_type_argument_shape?(node, child)
          pending << {child_ref, false}
        when .union_type?
          return false if children.size < 2
          type_children = [] of SyntaxNode
          children.each do |child_ref|
            child = yield child_ref
            return false unless child && child.ref == child_ref && contained?(node, child)
            type_children << child
          end
          return false unless valid_type_node_shape?(node, type_children)
          children.each { |child_ref| pending << {child_ref, false} }
        when .grouped_type?, .nilable_type?
          return false unless children.size == 1
          child_ref = children.first
          child = yield child_ref
          return false unless child && child.ref == child_ref && contained?(node, child) &&
                              valid_type_node_shape?(node, [child])
          pending << {child_ref, node.kind.nilable_type?}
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
        SyntaxNodeKind::NilableType)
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
      @source_index = IsAPredicateSourceIndex.new(@revision)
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
                          @source_index.authored_receiver_start?(receiver_span.start_byte)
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
              (value.kind.call? && value.call_form == CallForm::Implicit && value.children.empty?)
          end == true
        else
          false
        end
      else
        false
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

  # Demand-driven source-origin index. It records only authored `is_a?` token
  # starts outside comments and the scanner's plain one-line string form;
  # unsupported literal/macro regions stop later lookups from borrowing bytes.
  private class IsAPredicateSourceIndex
    @tokens : Set(Int64)
    @receiver_starts : Set(Int64)
    @shorthand_receiver_starts : Set(Int64)
    @cursor : Int64
    @stopped : Bool

    def initialize(@revision : SourceRevision)
      @tokens = Set(Int64).new
      @receiver_starts = Set(Int64).new
      @shorthand_receiver_starts = Set(Int64).new
      @cursor = 0_i64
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
      while !@stopped && @cursor <= offset && @cursor < @revision.byte_size
        byte = @revision.byte_at(@cursor)
        case byte
        when 0x28_u8
          @receiver_starts << @cursor
          @cursor += 1
        when 0x20_u8, 0x09_u8, 0x0a_u8, 0x3b_u8, 0x2e_u8, 0x29_u8,
             0x5b_u8, 0x5d_u8, 0x7d_u8, 0x2c_u8, 0x3a_u8, 0x3d_u8,
             0x7c_u8, 0x21_u8, 0x3f_u8, 0x2b_u8, 0x2d_u8, 0x2a_u8,
             0x3e_u8
          @cursor += 1
        when 0x26_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x2e_u8
            @shorthand_receiver_starts << (@cursor + 1)
            @cursor += 2
          else
            @cursor += 1
          end
        when 0x23_u8
          if location_directive_at?(@cursor)
            @stopped = true
          else
            skip_comment
          end
        when 0x22_u8
          skip_plain_string
        when 0x7b_u8
          if @cursor + 1 < @revision.byte_size &&
             @revision.byte_at(@cursor + 1).in?(0x7b_u8, 0x25_u8)
            @stopped = true
          else
            @cursor += 1
          end
        when 0x3c_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x3c_u8
            operator_end = @cursor + 2
            if operator_end < @revision.byte_size && @revision.byte_at(operator_end).in?(0x20_u8, 0x09_u8)
              @cursor = operator_end
            else
              @stopped = true
            end
          else
            @cursor += 1
          end
        when 0x25_u8, 0x2f_u8, 0x27_u8, 0x5c_u8, 0x60_u8
          @stopped = true
        when 0x24_u8
          # Global variables and other dollar-prefixed forms are outside the
          # measured receiver grammar. Do not resume inside their identifier.
          @stopped = true
        when 0x0d_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x0a_u8
            @cursor += 2
          else
            @stopped = true
          end
        when 0x00_u8
          @stopped = true
        else
          if identifier_start?(byte)
            scan_identifier
          elsif byte == '@'.ord.to_u8
            scan_instance_variable
          else
            @cursor += codepoint_width_at(@cursor)
          end
        end
      end
    end

    private def scan_identifier : Nil
      start = @cursor
      @receiver_starts << start if receiver_origin_start_allowed?(start)
      @cursor += codepoint_width_at(@cursor)
      while @cursor < @revision.byte_size && identifier_part?(@revision.byte_at(@cursor))
        @cursor += codepoint_width_at(@cursor)
      end
      if @cursor < @revision.byte_size && @revision.byte_at(@cursor).in?(0x3f_u8, 0x21_u8)
        @cursor += 1
      end
      finish = @cursor
      if receiver_origin_start_allowed?(start) && finish - start == "is_a?".bytesize && ascii_at?(start, "is_a?") &&
         (finish >= @revision.byte_size || !identifier_part_or_suffix?(@revision.byte_at(finish)))
        @tokens << start
      end
    end

    private def receiver_origin_start_allowed?(start : Int64) : Bool
      return true if start == 0

      previous = @revision.byte_at(start - 1)
      # An identifier adjoining a numeric token is rejected by the scanner's
      # numeric-extension path, and an identifier after ':' may be a symbol or
      # keyword label. Neither proves a receiver token starts at this byte.
      !digit?(previous) && previous != 0x3a_u8
    end

    private def digit?(byte : UInt8) : Bool
      byte >= 0x30_u8 && byte <= 0x39_u8
    end

    private def scan_instance_variable : Nil
      start = @cursor
      following = start + 1
      if following < @revision.byte_size && @revision.byte_at(following) == '@'.ord.to_u8
        # Consume class variables as a whole token, but never expose their
        # second sigil or name as an instance-variable receiver start.
        @cursor = following + 1
        skip_identifier_tail if @cursor < @revision.byte_size && identifier_start?(@revision.byte_at(@cursor))
      elsif following < @revision.byte_size && identifier_start?(@revision.byte_at(following))
        @receiver_starts << start
        @cursor = following
        skip_identifier_tail
      else
        @cursor = following
      end
    end

    private def skip_identifier_tail : Nil
      @cursor += codepoint_width_at(@cursor)
      while @cursor < @revision.byte_size && identifier_part?(@revision.byte_at(@cursor))
        @cursor += codepoint_width_at(@cursor)
      end
    end

    private def skip_comment : Nil
      while @cursor < @revision.byte_size
        byte = @revision.byte_at(@cursor)
        if byte == 0x0a_u8
          @cursor += 1
          return
        elsif byte == 0x0d_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x0a_u8
            @cursor += 2
            return
          end
          @stopped = true
          return
        elsif byte == 0x00_u8
          @stopped = true
          return
        else
          @cursor += codepoint_width_at(@cursor)
        end
      end
    end

    private def skip_plain_string : Nil
      cursor = @cursor + 1
      while cursor < @revision.byte_size
        byte = @revision.byte_at(cursor)
        if byte == 0x22_u8
          @cursor = cursor + 1
          return
        elsif byte.in?(0x00_u8, 0x0a_u8, 0x0d_u8, 0x5c_u8)
          @stopped = true
          return
        elsif byte == 0x23_u8 && cursor + 1 < @revision.byte_size &&
              @revision.byte_at(cursor + 1) == 0x7b_u8
          @stopped = true
          return
        else
          cursor += codepoint_width_at(cursor)
        end
      end
      @stopped = true
    end

    private def location_directive_at?(offset : Int64) : Bool
      ascii_at?(offset, "#<loc:")
    end

    private def ascii_at?(offset : Int64, spelling : String) : Bool
      return false if offset < 0 || offset + spelling.bytesize.to_i64 > @revision.byte_size
      spelling.to_slice.each_with_index.all? do |byte, index|
        @revision.byte_at(offset + index.to_i64) == byte
      end
    end

    private def codepoint_width_at(offset : Int64) : Int64
      first = @revision.byte_at(offset)
      if first < 0x80_u8
        1_i64
      elsif first < 0xe0_u8
        2_i64
      elsif first < 0xf0_u8
        3_i64
      else
        4_i64
      end
    end

    private def identifier_start?(byte : UInt8) : Bool
      byte >= 0x80_u8 || byte == 0x5f_u8 ||
        (byte >= 0x41_u8 && byte <= 0x5a_u8) || (byte >= 0x61_u8 && byte <= 0x7a_u8)
    end

    private def identifier_part?(byte : UInt8) : Bool
      identifier_start?(byte) || (byte >= 0x30_u8 && byte <= 0x39_u8)
    end

    private def identifier_part_or_suffix?(byte : UInt8) : Bool
      identifier_part?(byte) || byte.in?(0x3f_u8, 0x21_u8)
    end
  end
end
