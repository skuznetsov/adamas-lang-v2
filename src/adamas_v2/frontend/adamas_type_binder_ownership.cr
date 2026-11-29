module AdamasV2
  private class AdamasTypeBinderNameError < ArgumentError
    getter span : SourceSpan

    def initialize(@span : SourceSpan, name : String)
      super("type binder #{name} shadows a concrete type in scope")
    end
  end

  # Only validated direct root input restrictions can own the extended type
  # forms. Check collisions against the entire source unit before publishing.
  private class AdamasTypeBinderOwnership
    def initialize(@root : NodeRef, @nodes : Array(SyntaxNode))
    end

    def validate!(parents : Array(Int32)) : Set(NodeRef)
      concrete_names = nil
      root_index = @root.index.to_i32
      owned_types = Set(NodeRef).new
      callbacks = Set(NodeRef).new
      @nodes.each_with_index do |parameter, index|
        next unless parameter.kind.method_parameter? && (restriction = parameter.children.first?)
        type = resolve(restriction)
        direct_binder = CallableTypeFormals.inline_binder?(parameter)
        types = AdamasGenericHeader.input_nodes(type) { |ref| resolve(ref) }
        extensions = types.select { |node| AdamasGenericHeader.input_extension?(node) }
        next unless direct_binder || !extensions.empty?
        signature_index = parents[index]
        method_index = signature_index >= 0 ? parents[signature_index] : -1
        rooted = method_index == root_index ||
                 method_index >= 0 && parents[method_index] == root_index && @nodes[root_index].kind.expressions?
        unless rooted && @nodes[signature_index].kind.method_signature? &&
               @nodes[method_index].kind.method_def? && @nodes[method_index].visibility.nil? &&
               !@nodes[method_index].is_abstract && @nodes[method_index].children.first.index == signature_index
          raise ArgumentError.new("explicit type binders require a direct public root method signature")
        end

        concrete_names ||= root_concrete_names
        uses = AdamasGenericHeader.input_uses(type, direct_binder) { |ref| resolve(ref) }
        raise ArgumentError.new("invalid explicit generic input restriction") unless uses
        uses.each do |segment, binder|
          next unless binder
          name = segment.name.not_nil!
          raise AdamasTypeBinderNameError.new(segment.span, name) if concrete_names.includes?(name)
        end
        extensions.each { |node| owned_types.add(node.ref) }
        callbacks.add(type.ref) if type.kind.proc_type?
      end
      @nodes.each do |node|
        if (AdamasGenericHeader.type_binder?(node) || AdamasGenericHeader.of_application?(node)) && !owned_types.includes?(node.ref)
          raise ArgumentError.new("Adamas type syntax must be owned by an input restriction")
        end
      end
      callbacks
    end

    private def root_concrete_names : Set(String)
      names = Set{"Array", "Bool", "Int32"}
      root = resolve(@root)
      refs = root.kind.expressions? ? root.children : [@root]
      refs.each do |ref|
        declaration = resolve(ref)
        declaration = resolve(declaration.children.first) if declaration.kind.visibility_modifier?
        next unless declaration.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef, SyntaxNodeKind::EnumDef,
                      SyntaxNodeKind::TypeAlias, SyntaxNodeKind::LibDef, SyntaxNodeKind::AnnotationDef)
        path = resolve(declaration.children.first)
        if path.kind.path? && (segment = path.children.first?) && (name = resolve(segment).name)
          names << name
        end
      end
      names
    end

    private def resolve(ref : NodeRef) : SyntaxNode
      @nodes[ref.index.to_i32]
    end
  end
end
