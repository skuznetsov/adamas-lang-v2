module AdamasV2
  private class AdamasTypeBinderNameError < ArgumentError
    getter span : SourceSpan

    def initialize(@span : SourceSpan, name : String)
      super("type binder #{name} shadows a concrete type in scope")
    end
  end

  # Authenticate the scalar binder's direct-root ownership and check concrete
  # names from the entire source unit, including declarations after the binder.
  private class AdamasTypeBinderOwnership
    def initialize(@root : NodeRef, @nodes : Array(SyntaxNode))
    end

    def validate!(parents : Array(Int32)) : Nil
      concrete_names = nil
      root_index = @root.index.to_i32
      @nodes.each_with_index do |parameter, index|
        next unless CallableTypeFormals.inline_binder?(parameter)
        signature_index = parents[index]
        method_index = signature_index >= 0 ? parents[signature_index] : -1
        rooted = method_index == root_index ||
                 method_index >= 0 && parents[method_index] == root_index && @nodes[root_index].kind.expressions?
        unless rooted && @nodes[signature_index].kind.method_signature? &&
               @nodes[method_index].kind.method_def? && @nodes[method_index].children.first.index == signature_index
          raise ArgumentError.new("explicit scalar binders require a direct public root method signature")
        end

        concrete_names ||= root_concrete_names
        type = resolve(parameter.children.first)
        segment = resolve(type.children.first)
        name = segment.name.not_nil!
        raise AdamasTypeBinderNameError.new(segment.span, name) if concrete_names.includes?(name)
      end
    end

    private def root_concrete_names : Set(String)
      names = Set{"Bool", "Int32"}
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
