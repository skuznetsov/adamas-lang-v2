module AdamasV2
  # Closed, source-owned class shapes that can be replaced by scalar slots.
  # Getter-only scalar lowering and the mixed call graph share construction
  # and field layout. Mixed method bodies are checked by MixedStackPlan.
  class ScalarStackObjectProfile
    MAX_BYTES = 4096

    class Shape
      getter owner : String
      getter initializer : NodeRef
      @fields : Array(String)
      @field_types : Array(ScalarValueType)
      @getters : Hash(String, Int32)

      @invariant_refs : Array(NodeRef)

      def initialize(@owner : String, @initializer : NodeRef, fields : Array(String), field_types : Array(ScalarValueType), getters : Hash(String, Int32), invariants : Array(NodeRef) = [] of NodeRef)
        @invariant_refs = invariants.dup
        @fields = fields.dup
        @field_types = field_types.dup
        @getters = getters.dup
      end

      def invariants? : Bool
        !@invariant_refs.empty?
      end

      def invariants(source : SyntaxTree, first : Int32, budget : ScalarCompileBudget?) : Array(ScalarContractExpression)
        bindings = {} of String => ScalarContractBinding
        @fields.each_with_index do |field, i|
          bindings["@#{field}"] = ScalarContractBinding.new(first + i, @field_types[i])
        end
        @invariant_refs.map do |ref|
          ScalarContractSyntax.predicate(source, source.resolve(ref), ScalarContractKind::Invariant, bindings, nil, budget)
        end
      end

      def fields : Array(String)
        @fields.dup
      end

      def field_types : Array(ScalarValueType)
        @field_types.dup
      end

      def field_type(index : Int32) : ScalarValueType
        @field_types[index]
      end

      # Each field is a separate, ABI-aligned LLVM scalar allocation.
      def storage_bytes : Int32
        @field_types.sum { |type| ScalarStackObjectProfile.storage_bytes(type) }
      end

      def getter_field(name : String) : Int32?
        @getters[name]?
      end
    end

    getter tree : SyntaxTree
    @classes = {} of String => Shape
    @declarations = Set(NodeRef).new
    @initializers = Set(NodeRef).new
    @source_nodes = {} of Tuple(SyntaxNodeKind, Int64, Int64) => SyntaxNode

    getter? mixed : Bool
    getter? invariants : Bool = false
    @methods = {} of NodeRef => Shape

    private def initialize(@tree : SyntaxTree, @mixed : Bool)
    end

    def methods : Hash(NodeRef, Shape)
      @methods.dup
    end

    def validate_invariants!(budget : ScalarCompileBudget) : Nil
      @classes.each_value { |shape| shape.invariants(@tree, 0, budget) if shape.invariants? }
    end

    def int32_fields_only? : Bool
      @classes.each_value.all? { |shape| shape.field_types.all?(&.int32?) }
    end

    # The scalar compiler assigns no field, so it refuses a program in which
    # main or a promise reaches an assignment. The instance compiler takes it
    # if each field is an Int32 or a Bool. A method that nothing reaches does
    # not count, because the scalar compiler skips its body.
    def reaches_field_assignment? : Bool
      return false unless @classes.each_value.all? { |shape| shape.field_types.all? { |type| type.int32? || type.bool? } }
      root = @tree.resolve(@tree.root)
      main = (root.kind.expressions? ? root.children : [root.ref]).reject { |ref| owns?(ref) }
      pending = [{main, nil.as(Shape?)}]
      @methods.each { |ref, owner| pending << {[ref], owner} if promises_no_alloc?(ref) }
      reached = Set(NodeRef).new
      while item = pending.pop?
        refs, receiver = item
        nodes = descendants(refs)
        locals = {} of String => Shape
        nodes.each do |node|
          next unless shape = assignment_constructor(node)
          local = @tree.resolve(node.children.first).name
          locals[local] = shape if local
        end
        nodes.each do |node|
          if node.kind.assign? || node.kind.op_assign?
            return true if @tree.resolve(node.children.first).kind.instance_variable?
          elsif node.kind.call?
            bare = node.call_form.in?(CallForm::Implicit, CallForm::ParenthesizedDirect, CallForm::ImplicitArguments)
            owner = bare ? receiver : node.children.first?.try { |ref| locals[@tree.resolve(ref).name]? }
            @methods.each do |ref, shape|
              next unless shape == owner && @tree.resolve(ref).name == node.name
              pending << {[ref], shape} if reached.add?(ref)
            end
          end
        end
      end
      false
    end

    private def promises_no_alloc?(method : NodeRef) : Bool
      signature = @tree.resolve(@tree.resolve(method).children.first)
      signature.children.any? { |ref| @tree.resolve(ref).kind.no_alloc_restriction? }
    end

    private def descendants(refs : Array(NodeRef)) : Array(SyntaxNode)
      nodes = refs.map { |ref| @tree.resolve(ref) }
      index = 0
      while node = nodes[index]?
        node.children.each { |ref| nodes << @tree.resolve(ref) }
        index += 1
      end
      nodes
    end

    def self.build(origins : ProjectSourceOrigins, *, mixed : Bool = false) : ScalarStackObjectProfile?
      return nil unless origins.origin_count == 1
      tree = origins.root_origin.tree
      return nil unless tree.language_profile.experimental_adamas?
      profile = new(tree, mixed)
      profile.capture ? profile : nil
    end

    def self.storage_bytes(type : ScalarValueType) : Int32
      case type
      when .bool?             then 1
      when .int32?, .u_int32? then 4
      when .u_int64?          then 8
      else
        raise ArgumentError.new("unsupported stack field type")
      end
    end

    def self.slot_name(local : String, field : String) : String
      "$stack:#{local}:#{field}"
    end

    def source_node(kind : SyntaxNodeKind, span : SourceSpan) : SyntaxNode
      @source_nodes[{kind, span.start_byte, span.end_byte}]? || raise ArgumentError.new("stack object has no exact source node")
    end

    def owns?(ref : NodeRef) : Bool
      @declarations.includes?(ref)
    end

    def initializer?(ref : NodeRef) : Bool
      @initializers.includes?(ref)
    end

    def constructor(node : SyntaxNode) : Shape?
      return nil unless node.kind.call? && node.name == "new" && node.call_form == CallForm::ReceiverParenthesized && !node.children.empty?
      receiver = @tree.resolve(node.children.first)
      # All captured classes are top-level, unique, and owned by this file.
      # A single-segment absolute path identifies the very same class.
      name = simple_path(receiver)
      name ? @classes[name]? : nil
    end

    def assignment_constructor(node : SyntaxNode) : Shape?
      return nil unless node.kind.assign? && node.children.size == 2
      constructor(@tree.resolve(node.children.last))
    end

    def method_receiver(node : SyntaxNode) : String?
      return nil unless @mixed && node.kind.call? && node.name && node.call_form == CallForm::ReceiverParenthesized && !node.children.empty?
      receiver = @tree.resolve(node.children.first)
      receiver.name if receiver.kind.var?
    end

    def getter_receiver(node : SyntaxNode) : String?
      return nil unless node.kind.call? && node.name && node.call_form == CallForm::ReceiverParenthesized && node.children.size == 1
      receiver = @tree.resolve(node.children.first)
      receiver.name if receiver.kind.var?
    end

    private def simple_path(node : SyntaxNode) : String?
      return nil unless node.kind.path? && node.children.size == 1
      child = @tree.resolve(node.children.first)
      child.kind.path_segment? ? child.name : nil
    end

    def field_type(node : SyntaxNode) : ScalarValueType?
      case node.kind.type_name? ? node.value : simple_path(node)
      when "Int32"  then ScalarValueType::Int32
      when "Bool"   then ScalarValueType::Bool
      when "UInt32" then ScalarValueType::UInt32
      when "UInt64" then ScalarValueType::UInt64
      end
    end

    protected def capture : Bool
      root = @tree.resolve(@tree.root)
      refs = root.kind.expressions? ? root.children : [root.ref]
      refs.each do |ref|
        node = @tree.resolve(ref)
        if node.kind.class_def? || (node.kind.visibility_modifier? && node.visibility == DeclarationVisibility::Private && node.children.size == 1)
          klass = node.kind.class_def? ? node : @tree.resolve(node.children.first)
          return false unless klass.kind.class_def? && !klass.is_struct && !klass.is_abstract && klass.children.size == 2
          name_path = @tree.resolve(klass.children.first)
          return false if name_path.path_is_absolute
          name = simple_path(name_path)
          return false unless name && !OwnerContextProfile.collides_with_root?(name) && !@classes.has_key?(name)
          # These source types belong to the hosted ABI, outside the Crystal catalog.
          return false if name.in?("BorrowedBytes", "BorrowedInt32", "ByteCount", "ByteOffset", "ByteRemainder", "FrameStatus", "FrameOutput")
          shape = capture_shape(name, @tree.resolve(klass.children.last))
          return false unless shape
          @classes[name] = shape
          @invariants ||= shape.invariants?
          @declarations << ref
        elsif node.kind.function_def? || node.kind.method_def?
          next
        elsif @mixed && (node.kind.call? || node.kind.assign?)
          @initializers << ref if node.kind.assign?
          next
        elsif node.kind.call? && node.call_form == CallForm::ParenthesizedDirect
          next
        else
          return false
        end
      end
      return false if @classes.empty?
      @tree.nodes.each do |node|
        if node.kind.assign? || node.kind.call?
          @source_nodes[{node.kind, node.span.start_byte, node.span.end_byte}] = node
        end
      end
      (refs + @methods.keys).each do |ref|
        node = @tree.resolve(ref)
        next unless (node.kind.function_def? || node.kind.method_def?) && node.children.size == 2
        body = @tree.resolve(node.children.last)
        body.children.each do |child_ref|
          child = @tree.resolve(child_ref)
          if child.kind.expressions?
            child.children.each { |r| @initializers << r }
          else
            @initializers << child_ref
          end
        end
      end
      # Closed declarations are inert. Only reachable construction sites
      # incur a storage obligation, including sites in unused promises.
      true
    end

    private def capture_shape(owner : String, body : SyntaxNode) : Shape?
      return nil unless body.kind.nominal_body?
      fields = [] of String
      field_types = [] of ScalarValueType
      getters = {} of String => Int32
      methods = body.children.map { |ref| @tree.resolve(ref) }
      constructors = methods.select { |method| method.kind.method_def? && method.name == "initialize" }
      return nil unless constructors.size == 1
      init = constructors.first
      return nil unless init.children.size == 2
      signature, init_body = init.children.map { |ref| @tree.resolve(ref) }
      return nil unless signature.kind.method_signature? && init_body.kind.method_body?
      invariants = ScalarContractSyntax.statements(@tree, init_body.children)
      unless invariants.empty?
        return nil unless @mixed && ScalarContractSyntax.prefix(@tree, invariants, invariant: true) == invariants.size
      end
      signature.children.each do |ref|
        param = @tree.resolve(ref)
        name = param.name
        return nil unless param.kind.instance_variable_parameter? && name && !fields.includes?(name) && param.children.size == 1
        type = field_type(@tree.resolve(param.children.first))
        return nil unless type
        fields << name
        field_types << type
      end
      return nil if fields.empty?
      if @mixed
        shape = Shape.new(owner, signature.ref, fields, field_types, getters, invariants)
        names = Set(String).new
        methods.each do |method|
          next if method.ref == init.ref
          name = method.name
          return nil unless method.kind.method_def? && name && !name.in?("new", "allocate", "finalize") &&
                            names.add?(name) && method.children.size == 2
          @methods[method.ref] = shape
        end
        return shape
      end
      methods.each do |method|
        next if method.ref == init.ref
        name = method.name
        return nil unless method.kind.method_def? && name && !name.in?("new", "allocate", "finalize") && !getters.has_key?(name) && method.children.size == 2
        sig, method_body = method.children.map { |ref| @tree.resolve(ref) }
        return nil unless sig.kind.method_signature? && sig.children.size == 1 &&
                          method_body.kind.method_body? && method_body.children.size == 1
        value = @tree.resolve(method_body.children.first)
        field = value.name.try(&.lchop("@"))
        index = field && fields.index(field)
        return nil unless value.kind.instance_variable? && index
        return nil unless field_type(@tree.resolve(sig.children.first)) == field_types[index]
        getters[name] = index
      end
      return nil if getters.empty?
      Shape.new(owner, signature.ref, fields, field_types, getters)
    end
  end
end
