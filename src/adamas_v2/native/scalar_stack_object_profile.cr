module AdamasV2
  # Closed, source-owned class shapes that can be replaced by Int32 slots.
  # Only direct construction and field access have a closed lowering here.
  # Inheritance, reopening and methods with effects invalidate the profile.
  class ScalarStackObjectProfile
    MAX_BYTES = 4096

    class Shape
      @fields : Array(String)
      @getters : Hash(String, Int32)

      def initialize(fields : Array(String), getters : Hash(String, Int32))
        @fields = fields.dup
        @getters = getters.dup
      end

      def fields : Array(String)
        @fields.dup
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

    private def initialize(@tree : SyntaxTree)
    end

    def self.build(origins : ProjectSourceOrigins) : ScalarStackObjectProfile?
      return nil unless origins.origin_count == 1
      tree = origins.root_origin.tree
      return nil unless tree.language_profile.experimental_adamas?
      profile = new(tree)
      profile.capture ? profile : nil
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
      return nil if receiver.path_is_absolute
      name = simple_path(receiver)
      name ? @classes[name]? : nil
    end

    def assignment_constructor(node : SyntaxNode) : Shape?
      return nil unless node.kind.assign? && node.children.size == 2
      constructor(@tree.resolve(node.children.last))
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

    private def int32?(node : SyntaxNode) : Bool
      simple_path(node) == "Int32"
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
          return false if name.in?("BorrowedBytes", "ByteCount", "ByteOffset", "ByteRemainder", "FrameStatus", "FrameOutput")
          shape = capture_shape(@tree.resolve(klass.children.last))
          return false unless shape
          @classes[name] = shape
          @declarations << ref
        elsif node.kind.function_def? || node.kind.method_def?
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
      refs.each do |ref|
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

    private def capture_shape(body : SyntaxNode) : Shape?
      return nil unless body.kind.nominal_body?
      fields = [] of String
      getters = {} of String => Int32
      methods = body.children.map { |ref| @tree.resolve(ref) }
      constructors = methods.select { |method| method.kind.method_def? && method.name == "initialize" }
      return nil unless constructors.size == 1
      init = constructors.first
      return nil unless init.children.size == 2
      signature, init_body = init.children.map { |ref| @tree.resolve(ref) }
      return nil unless signature.kind.method_signature? && init_body.kind.method_body? && init_body.children.empty?
      signature.children.each do |ref|
        param = @tree.resolve(ref)
        name = param.name
        return nil unless param.kind.instance_variable_parameter? && name && !fields.includes?(name) &&
                          param.children.size == 1 && int32?(@tree.resolve(param.children.first))
        fields << name
      end
      return nil if fields.empty?
      methods.each do |method|
        next if method.ref == init.ref
        name = method.name
        return nil unless method.kind.method_def? && name && !name.in?("new", "allocate", "finalize") && !getters.has_key?(name) && method.children.size == 2
        sig, method_body = method.children.map { |ref| @tree.resolve(ref) }
        return nil unless sig.kind.method_signature? && sig.children.size == 1 && int32?(@tree.resolve(sig.children.first)) &&
                          method_body.kind.method_body? && method_body.children.size == 1
        value = @tree.resolve(method_body.children.first)
        field = value.name.try(&.lchop("@"))
        index = field && fields.index(field)
        return nil unless value.kind.instance_variable? && index
        getters[name] = index
      end
      return nil if getters.empty?
      Shape.new(fields, getters)
    end
  end
end
