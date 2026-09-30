module AdamasV2
  enum SyntaxNodeKind
    Nop
    Expressions
    ExpressionsParen
    NumberLiteral
    Var
    Call
    Assign
    BoolLiteral
    If
    While
  end

  # Immutable syntax payload. The tree validates the owner and all child slots
  # before exposing a node through resolve.
  class SyntaxNode
    getter ref : NodeRef
    getter kind : SyntaxNodeKind
    getter span : SourceSpan
    getter name : String?
    getter value : String?

    @children : Array(NodeRef)

    def initialize(@ref : NodeRef, @kind : SyntaxNodeKind, @span : SourceSpan, @name : String?, @value : String?, children : Array(NodeRef))
      @children = children.dup
    end

    def children : Array(NodeRef)
      @children.dup
    end
  end

  # A structurally valid, revision-owned arena. Nodes can only be retrieved
  # with a handle whose owner and index match this arena; Parser.parse owns
  # language admission for its returned trees.
  class SyntaxTree
    getter revision : SourceRevision
    getter arena_id : ArenaId
    getter root : NodeRef

    @nodes : Array(SyntaxNode)

    def initialize(@revision : SourceRevision, @arena_id : ArenaId, @root : NodeRef, nodes : Array(SyntaxNode))
      @nodes = nodes.dup
      validate!
    end

    def nodes : Array(SyntaxNode)
      @nodes.dup
    end

    def resolve(ref : NodeRef) : SyntaxNode
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32]
    end

    private def validate! : Nil
      raise ArgumentError.new("syntax tree arena belongs to another revision") unless @revision.valid_utf8?
      @arena_id.validate_for!(@revision)
      @root.validate_for!(@arena_id, @nodes.size.to_i64)
      raise ArgumentError.new("syntax tree root must be the final arena node") unless @root.index == @nodes.size.to_i64 - 1

      @nodes.each_with_index do |node, index|
        node.ref.validate_for!(@arena_id, @nodes.size.to_i64)
        node.span.validate_for!(@revision)
        raise ArgumentError.new("syntax node ref index must match its arena slot") unless node.ref.index == index.to_i64

        children = [] of SyntaxNode
        node.children.each do |child|
          child.validate_for!(@arena_id, index.to_i64)
          child_node = @nodes[child.index.to_i32]
          unless child_node.span.start_byte >= node.span.start_byte && child_node.span.end_byte <= node.span.end_byte
            raise ArgumentError.new("syntax child span must be contained in its parent")
          end
          if previous = children.last?
            if child_node.span.start_byte < previous.span.end_byte
              raise ArgumentError.new("syntax child spans must be ordered and non-overlapping")
            end
          end
          children << child_node
        end
        validate_shape!(node, children)
      end

      parent_count = Array(Int32).new(@nodes.size, 0)
      @nodes.each do |node|
        node.children.each do |child|
          child_index = child.index.to_i32
          parent_count[child_index] += 1
          raise ArgumentError.new("syntax nodes cannot have multiple parents") if parent_count[child_index] > 1
        end
      end
      raise ArgumentError.new("syntax tree root cannot have a parent") unless parent_count[@root.index.to_i32] == 0
      @nodes.each_with_index do |_, index|
        next if index == @root.index

        raise ArgumentError.new("every non-root syntax node must have one parent") unless parent_count[index] == 1
      end

      reachable = Array(Bool).new(@nodes.size, false)
      pending = [@root.index.to_i32]
      until pending.empty?
        index = pending.pop
        next if reachable[index]

        reachable[index] = true
        @nodes[index].children.each { |child| pending << child.index.to_i32 }
      end
      raise ArgumentError.new("syntax tree contains unreachable nodes") unless reachable.all?
    end

    private def validate_shape!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      no_payload = node.name.nil? && node.value.nil?
      case node.kind
      when .nop?
        unless children.empty? && no_payload && node.span.start_byte == 0 && node.span.end_byte == 0
          raise ArgumentError.new("Nop nodes must be payload-free and have a zero-width origin span")
        end
      when .expressions?
        unless children.size >= 2 && no_payload &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte
          raise ArgumentError.new("Expressions nodes require multiple children and no payload")
        end
      when .expressions_paren?
        unless children.size == 1 && no_payload &&
               node.span.start_byte < children.first.span.start_byte &&
               node.span.end_byte > children.first.span.end_byte &&
               @revision.byte_at(node.span.start_byte) == '('.ord.to_u8 &&
               @revision.byte_at(node.span.end_byte - 1) == ')'.ord.to_u8
          raise ArgumentError.new("parenthesized Expressions nodes require one child and no payload")
        end
      when .number_literal?
        unless children.empty? && node.name.nil? && valid_int64_literal?(node.value) && span_matches?(node.span, node.value.not_nil!)
          raise ArgumentError.new("NumberLiteral nodes require one source-matching signed decimal value and no children/name")
        end
      when .bool_literal?
        value = node.value
        unless children.empty? && node.name.nil? && value && value.in?("true", "false") && span_matches?(node.span, value)
          raise ArgumentError.new("BoolLiteral nodes require a source-matching true/false value and no children/name")
        end
      when .var?
        name = node.name
        unless children.empty? && node.value.nil? && name && !name.empty?
          raise ArgumentError.new("Var nodes require a nonempty name and no children/value")
        end
      when .call?
        name = node.name
        unless name && !name.empty? && node.value.nil?
          raise ArgumentError.new("Call nodes require a nonempty name and no value")
        end
        binary_operator = name.in?("+", "-", "*", "<", "<=", ">", ">=", "==", "!=")
        unary_operator = name.in?("+", "-") && children.size == 1
        valid_binary = binary_operator && children.size == 2 &&
                       node.span.start_byte == children.first.span.start_byte &&
                       node.span.end_byte == children.last.span.end_byte
        valid_unary = unary_operator &&
                      node.span.start_byte < children.first.span.start_byte &&
                      node.span.end_byte == children.first.span.end_byte &&
                      span_matches_at?(node.span.start_byte, name)
        valid_name_call = !binary_operator && children.empty?
        unless valid_binary || valid_unary || valid_name_call
          raise ArgumentError.new("Call node arity does not match the bounded grammar")
        end
      when .assign?
        unless children.size == 2 && no_payload && children.first.kind.var? &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte
          raise ArgumentError.new("Assign nodes require a Var target, value, and no payload")
        end
      when .if?
        unless children.size == 3 && no_payload && span_matches_at?(node.span.start_byte, "if") &&
               span_matches_at?(node.span.end_byte - 3, "end") &&
               children.first.span.start_byte >= node.span.start_byte + 2 &&
               children.last.span.end_byte <= node.span.end_byte - 3
          raise ArgumentError.new("If nodes require condition/then/else children and complete keyword span")
        end
      when .while?
        unless children.size == 2 && no_payload && span_matches_at?(node.span.start_byte, "while") &&
               span_matches_at?(node.span.end_byte - 3, "end") &&
               children.first.span.start_byte >= node.span.start_byte + 5 &&
               children.last.span.end_byte <= node.span.end_byte - 3
          raise ArgumentError.new("While nodes require condition/body children and complete keyword span")
        end
      end
    end

    private def span_matches?(span : SourceSpan, spelling : String) : Bool
      span.end_byte - span.start_byte == spelling.bytesize && span_matches_at?(span.start_byte, spelling)
    end

    private def span_matches_at?(offset : Int64, spelling : String) : Bool
      return false if offset < 0 || offset + spelling.bytesize.to_i64 > @revision.byte_size
      spelling.to_slice.each_with_index.all? do |byte, index|
        @revision.byte_at(offset + index.to_i64) == byte
      end
    end

    private def valid_int64_literal?(value : String?) : Bool
      return false unless value
      return false if value.empty?
      start = value.byte_at(0).in?(0x2b_u8, 0x2d_u8) ? 1 : 0
      return false if start == value.bytesize
      return false if value.byte_at(start) == 0x30_u8 && value.bytesize - start > 1
      return false unless value.byte_slice(start, value.bytesize - start).each_byte.all? { |byte| byte >= 0x30_u8 && byte <= 0x39_u8 }

      !value.to_i64?.nil?
    end
  end
end
