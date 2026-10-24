require "set"
require "../semantic/project_hir/project_hir_identity"
require "./project_source_origin"

module AdamasV2
  enum ProjectNativeCallGraphCallableKind
    Function
    Method
  end

  # Exact source shape retained from one sealed project origin. The syntax
  # refs are resolved again through that origin when the body is lowered.
  class ProjectNativeCallGraphSourceShape
    getter origin : ProjectSourceOrigin
    getter definition_ref : NodeRef
    getter signature_ref : NodeRef
    getter body_ref : NodeRef
    getter kind : ProjectNativeCallGraphCallableKind
    getter name : String
    getter owner_name : String?
    getter parameter_refs : Array(NodeRef)
    getter result_ref : NodeRef

    def initialize(
      @origin : ProjectSourceOrigin,
      @definition_ref : NodeRef,
      @signature_ref : NodeRef,
      @body_ref : NodeRef,
      @kind : ProjectNativeCallGraphCallableKind,
      name : String,
      owner_name : String?,
      parameter_refs : Array(NodeRef),
      @result_ref : NodeRef,
    )
      @name = String.new(name.to_slice)
      @owner_name = owner_name.try { |value| String.new(value.to_slice) }
      @parameter_refs = parameter_refs.dup
    end

    def key : Tuple(SourceUnitKey, NodeRef)
      {@origin.unit_key, @definition_ref}
    end
  end

  # A syntax-only profile witness. It selects graph mode from an explicit
  # absolute ::Int32 result declaration reached syntactically from main; it
  # does not inspect or predict body validity.
  class ProjectNativeCallGraphShapeProbe
    @shapes : Array(ProjectNativeCallGraphSourceShape)

    private def initialize(@shapes : Array(ProjectNativeCallGraphSourceShape))
    end

    def self.build(origins : ProjectSourceOrigins, budget : ScalarCompileBudget) : ProjectNativeCallGraphShapeProbe
      shapes = [] of ProjectNativeCallGraphSourceShape
      parents_by_unit = {} of SourceUnitKey => Hash(NodeRef, NodeRef)

      origins.origins.each do |origin|
        tree = origin.tree
        parents = {} of NodeRef => NodeRef
        tree.nodes.each do |node|
          node.children.each { |child| parents[child] = node.ref }
        end
        root_span = tree.resolve(tree.root).span
        budget.consume!(root_span, tree.node_count.to_i32) if tree.node_count > 0
        parents_by_unit[origin.unit_key] = parents
        top_refs(origin).each do |ref|
          node = tree.resolve(ref)
          if node.kind.function_def?
            if shape = function_shape(origin, node)
              shapes << shape
            end
          elsif node.kind.class_def?
            shape_methods(origin, node, parents, shapes)
          end
        end
      end

      new(shapes)
    end

    def selected_for_root?(root : ProjectSourceOrigin) : Bool
      root_refs(root).any? do |ref|
        subtree_calls(root.tree, ref).any? do |call|
          next false unless direct_or_receiver_call?(call)
          next false unless name = call.name

          case call.call_form
          when CallForm::ParenthesizedDirect
            @shapes.any? do |shape|
              shape.kind.function? && shape.name == name && explicit_int32_result?(shape)
            end
          when CallForm::ReceiverParenthesized
            receiver = call.children.first?.try { |child| root.tree.resolve(child) }
            owner_name = receiver.try { |node| simple_path_name(root.tree, node) }
            next false unless owner_name
            @shapes.any? do |shape|
              shape.kind.method? && shape.name == name && shape.owner_name == owner_name && explicit_int32_result?(shape)
            end
          else
            false
          end
        end
      end
    end

    def shape_for(origin : ProjectSourceOrigin, definition_ref : NodeRef) : ProjectNativeCallGraphSourceShape?
      @shapes.find { |shape| shape.origin.same?(origin) && shape.definition_ref == definition_ref }
    end

    def family_count(shape : ProjectNativeCallGraphSourceShape) : Int32
      @shapes.count do |candidate|
        candidate.kind == shape.kind && candidate.name == shape.name && candidate.owner_name == shape.owner_name
      end
    end

    def shapes : Array(ProjectNativeCallGraphSourceShape)
      @shapes.dup
    end

    private def self.function_shape(
      origin : ProjectSourceOrigin,
      definition : SyntaxNode,
    ) : ProjectNativeCallGraphSourceShape?
      tree = origin.tree
      children = definition.children
      return nil unless definition.name && children.size == 2
      signature = tree.resolve(children.first)
      body = tree.resolve(children.last)
      return nil unless signature.kind.function_signature? && body.kind.function_body?
      signature_children = signature.children
      return nil if signature_children.empty?
      result_ref = signature_children.last
      ProjectNativeCallGraphSourceShape.new(
        origin,
        definition.ref,
        signature.ref,
        body.ref,
        ProjectNativeCallGraphCallableKind::Function,
        definition.name.not_nil!,
        nil,
        signature_children[0...-1],
        result_ref,
      )
    rescue ArgumentError | IndexError
      nil
    end

    private def self.shape_methods(
      origin : ProjectSourceOrigin,
      class_node : SyntaxNode,
      parents : Hash(NodeRef, NodeRef),
      shapes : Array(ProjectNativeCallGraphSourceShape),
    ) : Nil
      return if class_node.is_abstract || class_node.is_struct || class_node.children.any? do |child|
                  origin.tree.resolve(child).kind.type_parameter_list?
                end
      tree = origin.tree
      body_ref = class_node.children.find { |child| tree.resolve(child).kind.nominal_body? }
      return unless body_ref
      owner_name = class_name(tree, class_node)
      return unless owner_name
      nominal_body = tree.resolve(body_ref.not_nil!)
      nominal_body.children.each do |method_ref|
        method = tree.resolve(method_ref)
        next unless method.kind.method_def? && method.visibility.nil? && !method.is_abstract && !method.path_is_absolute
        next unless method.children.first?.try { |ref| tree.resolve(ref).kind.method_self_receiver? } == true
        next unless parents[method.ref]? == nominal_body.ref
        method_children = method.children
        next if method_children.size < 3
        signature = tree.resolve(method_children[-2])
        body = tree.resolve(method_children.last)
        next unless signature.kind.method_signature? && body.kind.method_body?
        signature_children = signature.children
        next if signature_children.empty? || signature_children.any? { |ref| tree.resolve(ref).kind.type_parameter_list? }
        method_name = method.name
        next unless method_name
        shapes << ProjectNativeCallGraphSourceShape.new(
          origin,
          method.ref,
          signature.ref,
          body.ref,
          ProjectNativeCallGraphCallableKind::Method,
          method_name.not_nil!,
          owner_name,
          signature_children[0...-1],
          signature_children.last,
        )
      end
    rescue ArgumentError | IndexError
      nil
    end

    private def explicit_int32_result?(shape : ProjectNativeCallGraphSourceShape) : Bool
      node = shape.origin.tree.resolve(shape.result_ref)
      node.kind.path? && node.path_is_absolute && node.children.size == 1 &&
        shape.origin.tree.resolve(node.children.first).kind.path_segment? &&
        shape.origin.tree.resolve(node.children.first).name == "Int32"
    rescue ArgumentError | IndexError
      false
    end

    private def root_refs(origin : ProjectSourceOrigin) : Array(NodeRef)
      top_refs(origin).reject do |ref|
        node = origin.tree.resolve(ref)
        node.kind.function_def? || node.kind.class_def? || node.kind.require?
      end
    end

    private def top_refs(origin : ProjectSourceOrigin) : Array(NodeRef)
      root = origin.tree.resolve(origin.tree.root)
      if root.kind.nop?
        [] of NodeRef
      elsif root.kind.expressions?
        root.children
      else
        [root.ref]
      end
    end

    private def self.top_refs(origin : ProjectSourceOrigin) : Array(NodeRef)
      root = origin.tree.resolve(origin.tree.root)
      if root.kind.nop?
        [] of NodeRef
      elsif root.kind.expressions?
        root.children
      else
        [root.ref]
      end
    end

    private def subtree_calls(tree : SyntaxTree, ref : NodeRef) : Array(SyntaxNode)
      calls = [] of SyntaxNode
      pending = [ref]
      until pending.empty?
        node = tree.resolve(pending.pop)
        calls << node if node.kind.call?
        next if node.kind.function_def? || node.kind.class_def? || node.kind.method_def?
        pending.concat(node.children)
      end
      calls
    end

    private def direct_or_receiver_call?(node : SyntaxNode) : Bool
      return false unless node.kind.call? && node.name
      form = node.call_form
      form.try(&.parenthesized_direct?) == true || form.try(&.receiver_parenthesized?) == true
    end

    private def simple_path_name(tree : SyntaxTree, node : SyntaxNode) : String?
      return nil unless node.kind.path? && !node.path_is_absolute && node.children.size == 1
      segment = tree.resolve(node.children.first)
      segment.name if segment.kind.path_segment?
    rescue ArgumentError | IndexError
      nil
    end

    private def self.class_name(tree : SyntaxTree, node : SyntaxNode) : String?
      path = node.children.first?.try { |ref| tree.resolve(ref) }
      return nil unless path && path.kind.path? && !path.path_is_absolute && path.children.size == 1
      segment = tree.resolve(path.children.first)
      segment.name if segment.kind.path_segment?
    rescue ArgumentError | IndexError
      nil
    end
  end
end
