module AdamasV2
  enum ScalarValueType
    NoValue
    Int32
  end

  enum ScalarNodeKind
    Sequence
    Group
    Int32Literal
    LocalRead
    Assign
    AddChecked
    MultiplyChecked
  end

  enum NativeDiagnosticCode
    ParseFailure
    UnresolvedImplicitCall
    UnsupportedSyntax
    InvalidScalarTree
    ToolchainMismatch
    TargetMismatch
    OutputExists
    BackendFailure
  end

  class NativeDiagnostic
    getter code : NativeDiagnosticCode
    getter message : String
    getter range : SourceSpan | RawByteRange | Nil

    def initialize(@code : NativeDiagnosticCode, @message : String, @range : SourceSpan | RawByteRange | Nil = nil)
    end
  end

  # Immutable scalar IR payload. Children are copied on input and output.
  class ScalarNode
    getter ref : NodeRef
    getter kind : ScalarNodeKind
    getter span : SourceSpan
    getter value : Int32?
    getter local_slot : Int32?
    getter name : String?

    @children : Array(NodeRef)

    def initialize(
      @ref : NodeRef,
      @kind : ScalarNodeKind,
      @span : SourceSpan,
      @value : Int32?,
      @local_slot : Int32?,
      @name : String?,
      children : Array(NodeRef),
    )
      @children = children.dup
    end

    def children : Array(NodeRef)
      @children.dup
    end

    def value_type : ScalarValueType
      @kind.sequence? && @children.empty? ? ScalarValueType::NoValue : ScalarValueType::Int32
    end
  end

  # A validated scalar tree belongs to one source revision and one freshly
  # issued arena. The public constructor remains defensive for independent
  # tests and future IR producers; the compile API never accepts caller trees.
  class ScalarTree
    getter revision : SourceRevision
    getter arena_id : ArenaId
    getter root : NodeRef
    getter local_count : Int32

    @nodes : Array(ScalarNode)

    def initialize(
      @revision : SourceRevision,
      @arena_id : ArenaId,
      @root : NodeRef,
      @local_count : Int32,
      nodes : Array(ScalarNode),
    )
      @nodes = nodes.dup
      validate!
    end

    def nodes : Array(ScalarNode)
      @nodes.dup
    end

    def result_type : ScalarValueType
      resolve(@root).value_type
    end

    def resolve(ref : NodeRef) : ScalarNode
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32]
    end

    def validate! : Nil
      raise ArgumentError.new("scalar tree requires valid UTF-8 source") unless @revision.valid_utf8?
      raise ArgumentError.new("scalar local count cannot be negative") if @local_count < 0
      raise ArgumentError.new("scalar tree node count exceeds supported indexing") if @nodes.size > Int32::MAX
      @arena_id.validate_for!(@revision)
      @root.validate_for!(@arena_id, @nodes.size.to_i64)
      raise ArgumentError.new("scalar tree root must be its final arena node") unless @root.index == @nodes.size.to_i64 - 1

      source = @revision.bytes
      @nodes.each_with_index do |node, index|
        node.ref.validate_for!(@arena_id, @nodes.size.to_i64)
        node.span.validate_for!(@revision)
        raise ArgumentError.new("scalar node ref index must match its arena slot") unless node.ref.index == index.to_i64

        children = [] of ScalarNode
        node.children.each do |child|
          child.validate_for!(@arena_id, index.to_i64)
          child_node = @nodes[child.index.to_i32]
          unless child_node.span.start_byte >= node.span.start_byte && child_node.span.end_byte <= node.span.end_byte
            raise ArgumentError.new("scalar child span must be contained in its parent")
          end
          if previous = children.last?
            if child_node.span.start_byte < previous.span.end_byte
              raise ArgumentError.new("scalar child spans must be ordered and non-overlapping")
            end
          end
          children << child_node
        end
        validate_shape!(source, node, children)
      end

      parent_count = Array(Int32).new(@nodes.size, 0)
      @nodes.each do |node|
        node.children.each do |child|
          child_index = child.index.to_i32
          parent_count[child_index] += 1
          raise ArgumentError.new("scalar nodes cannot have multiple parents") if parent_count[child_index] > 1
        end
      end
      raise ArgumentError.new("scalar root cannot have a parent") unless parent_count[@root.index.to_i32] == 0
      @nodes.each_with_index do |_, index|
        next if index == @root.index

        raise ArgumentError.new("every non-root scalar node must have one parent") unless parent_count[index] == 1
      end

      reachable = Array(Bool).new(@nodes.size, false)
      pending = [@root.index.to_i32]
      until pending.empty?
        index = pending.pop
        next if reachable[index]

        reachable[index] = true
        @nodes[index].children.each { |child| pending << child.index.to_i32 }
      end
      raise ArgumentError.new("scalar tree contains unreachable nodes") unless reachable.all?
      raise ArgumentError.new("scalar tree root must be a Sequence") unless resolve(@root).kind.sequence?
    end

    private def validate_shape!(source : Bytes, node : ScalarNode, children : Array(ScalarNode)) : Nil
      case node.kind
      when .sequence?
        unless node.value.nil? && node.local_slot.nil? && node.name.nil? && children.all? { |child| child.value_type.int32? }
          raise ArgumentError.new("scalar Sequence nodes require only Int32 statements and no payload")
        end
        if children.empty?
          unless node.span.start_byte == 0 && node.span.end_byte == 0
            raise ArgumentError.new("empty scalar Sequence must use the zero-width origin span")
          end
        elsif node.span.start_byte != children.first.span.start_byte || node.span.end_byte != children.last.span.end_byte
          raise ArgumentError.new("scalar Sequence span must cover its first through last statement")
        end
      when .group?
        unless node.value.nil? && node.local_slot.nil? && node.name.nil? && children.size == 1 && children.first.value_type.int32?
          raise ArgumentError.new("scalar Group nodes require one Int32 child and no payload")
        end
        unless node.span.start_byte < children.first.span.start_byte && node.span.end_byte > children.first.span.end_byte &&
               source[node.span.start_byte.to_i32] == '('.ord.to_u8 && source[(node.span.end_byte - 1).to_i32] == ')'.ord.to_u8
          raise ArgumentError.new("scalar Group span must match parenthesis delimiters")
        end
      when .int32_literal?
        value = node.value
        unless value && node.local_slot.nil? && node.name.nil? && children.empty?
          raise ArgumentError.new("Int32 literal requires one value and no children or local payload")
        end
        unless bytes_equal?(source, node.span.start_byte, node.span.end_byte, value.to_s)
          raise ArgumentError.new("Int32 literal spelling does not match its source span")
        end
      when .local_read?
        slot = node.local_slot
        name = node.name
        unless node.value.nil? && slot && slot >= 0 && slot < @local_count && name && !name.empty? && children.empty?
          raise ArgumentError.new("LocalRead requires a valid slot and name, with no children/value")
        end
        unless bytes_equal?(source, node.span.start_byte, node.span.end_byte, name)
          raise ArgumentError.new("local name does not match its source span")
        end
      when .assign?
        slot = node.local_slot
        name = node.name
        unless node.value.nil? && slot && slot >= 0 && slot < @local_count && name && !name.empty? && children.size == 1 && children.first.value_type.int32?
          raise ArgumentError.new("Assign requires a valid slot/name and one Int32 value child")
        end
        unless node.span.start_byte + name.bytesize == children.first.span.start_byte ||
               node.span.start_byte + name.bytesize < children.first.span.start_byte
          raise ArgumentError.new("Assign target and value spans overlap")
        end
        unless bytes_equal?(source, node.span.start_byte, node.span.start_byte + name.bytesize, name) &&
               contains_byte?(source, node.span.start_byte + name.bytesize, children.first.span.start_byte, '='.ord.to_u8) &&
               node.span.end_byte == children.first.span.end_byte
          raise ArgumentError.new("Assign payload or source span does not match its target/value")
        end
      when .add_checked?, .multiply_checked?
        unless node.value.nil? && node.local_slot.nil? && node.name.nil? && children.size == 2 &&
               children.all? { |child| child.value_type.int32? } &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte
          raise ArgumentError.new("checked arithmetic node requires two ordered Int32 children and no payload")
        end
        operator = node.kind.add_checked? ? '+'.ord.to_u8 : '*'.ord.to_u8
        unless contains_byte?(source, children.first.span.end_byte, children.last.span.start_byte, operator)
          raise ArgumentError.new("checked arithmetic operator is absent from the operand source gap")
        end
      end
    end

    private def bytes_equal?(source : Bytes, start_byte : Int64, end_byte : Int64, expected : String) : Bool
      return false unless end_byte - start_byte == expected.bytesize

      expected.each_byte.with_index do |byte, index|
        return false unless source[(start_byte + index).to_i32] == byte
      end
      true
    end

    private def contains_byte?(source : Bytes, start_byte : Int64, end_byte : Int64, expected : UInt8) : Bool
      index = start_byte
      while index < end_byte
        return true if source[index.to_i32] == expected

        index += 1_i64
      end
      false
    end
  end
end
