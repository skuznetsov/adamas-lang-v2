require "set"
require "../semantic/project_hir/project_hir_identity"
require "./project_source_origin"
require "../semantic/project_hir/project_hir_private_generic_signature"
require "../frontend/callable_type_formals"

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
    getter owner_path_names : Array(String)
    getter owner_definition_ref : NodeRef?
    getter owner_header_supported : Bool
    getter parameter_refs : Array(NodeRef)
    getter result_ref : NodeRef?
    getter root_method : Bool
    getter forall_ref : NodeRef?
    getter type_formal_refs : Array(NodeRef)
    getter type_formal_names : Array(String)

    def initialize(
      @origin : ProjectSourceOrigin,
      @definition_ref : NodeRef,
      @signature_ref : NodeRef,
      @body_ref : NodeRef,
      @kind : ProjectNativeCallGraphCallableKind,
      name : String,
      owner_path_names : Array(String),
      @owner_definition_ref : NodeRef?,
      parameter_refs : Array(NodeRef),
      @result_ref : NodeRef?,
      @owner_header_supported : Bool = true,
      @root_method : Bool = false,
      @forall_ref : NodeRef? = nil,
      type_formal_refs : Array(NodeRef) = [] of NodeRef,
      type_formal_names : Array(String) = [] of String,
    )
      @name = String.new(name.to_slice)
      @owner_path_names = owner_path_names.map { |value| String.new(value.to_slice) }
      @parameter_refs = parameter_refs.dup
      @type_formal_refs = type_formal_refs.dup
      @type_formal_names = type_formal_names.map { |value| String.new(value.to_slice) }
    end

    def key : Tuple(SourceUnitKey, NodeRef)
      {@origin.unit_key, @definition_ref}
    end
  end

  # A syntax-only profile witness. It selects graph mode from a reachable
  # callable with explicit ::Int32 formals and an optional supported result
  # annotation; actual results are established only by checked body lowering.
  class ProjectNativeCallGraphShapeProbe
    @shapes : Array(ProjectNativeCallGraphSourceShape)

    getter failure_count : Int32

    getter no_alloc_count : Int32
    getter no_raise_count : Int32

    private def initialize(@shapes : Array(ProjectNativeCallGraphSourceShape), @failure_count : Int32, @no_alloc_count : Int32, @no_raise_count : Int32)
    end

    def self.build(origins : ProjectSourceOrigins, budget : ScalarCompileBudget) : ProjectNativeCallGraphShapeProbe
      shapes = [] of ProjectNativeCallGraphSourceShape
      failure_count = 0
      no_alloc_count = 0
      no_raise_count = 0

      origins.origins.each do |origin|
        tree = origin.tree
        root_span = tree.resolve(tree.root).span
        budget.consume!(root_span, tree.node_count.to_i32) if tree.node_count > 0
        if tree.language_profile.experimental_adamas?
          tree.nodes.each do |node|
            no_alloc_count += 1 if node.kind.no_alloc_restriction?
            no_raise_count += 1 if node.kind.no_raise_restriction?
          end
        end
        declaration_refs(origin).each do |ref|
          node = tree.resolve(ref)
          case node.kind
          when .function_def?
            # Concrete contracts have a separate checked body closure.
            signature = tree.resolve(node.children.first)
            if last = signature.children.last?
              kind = tree.resolve(last).kind
              next if kind.no_alloc_restriction? || kind.no_raise_restriction?
            end
            if shape = function_shape(origin, node)
              shapes << shape
            end
          when .method_def?
            # Count syntax independently of scalar inventory admission. A
            # dropped candidate must not silently disable body checking.
            signature = tree.resolve(node.children.first)
            if signature.children.any? { |child| tree.resolve(child).kind.failure_restriction? }
              failure_count += 1
              next
            end
            if shape = root_method_shape(origin, node)
              shapes << shape
            end
          when .class_def?
            shape_methods(origin, node, [] of String, true, shapes)
          when .module_def?
            collect_module_children(origin, node, [] of String, true, shapes)
          end
        end
      end

      new(shapes, failure_count, no_alloc_count, no_raise_count)
    end

    def selected_for_root?(root : ProjectSourceOrigin) : Bool
      # A private declaration needs checking even if the last call was removed.
      return true unless ProjectHirPrivateGenericSignature.root_candidates(root.tree).empty?
      root_runtime_refs(root).any? do |ref|
        subtree_calls(root.tree, ref).any? do |call|
          next false unless direct_or_receiver_call?(call)
          next false unless name = call.name

          case call.call_form
          when CallForm::ParenthesizedDirect
            @shapes.any? do |shape|
              shape.kind.function? && shape.owner_path_names.empty? && shape.name == name && typed_graph_signature?(shape)
            end
          when CallForm::ReceiverParenthesized
            receiver = call.children.first?.try { |child| root.tree.resolve(child) }
            receiver_names = receiver.try { |node| path_names(root.tree, node) }
            next false unless receiver_names
            @shapes.any? do |shape|
              shape.kind.method? && shape.name == name && shape.owner_path_names == receiver_names && typed_graph_signature?(shape)
            end
          else
            false
          end
        end
      end
    end

    def first_implicit_root_call(root : ProjectSourceOrigin, &matches : SyntaxNode -> Bool) : SyntaxNode?
      has_qualified_function = @shapes.any? do |shape|
        shape.kind.function? && shape.parameter_refs.empty? && shape.result_ref && typed_graph_signature?(shape)
      end
      return nil unless has_qualified_function

      root_runtime_refs(root).each do |ref|
        calls = subtree_calls(root.tree, ref)
        calls.select! { |node| node.call_form.try(&.implicit?) }
        calls.sort_by!(&.span.start_byte)
        if call = calls.find(&matches)
          return call
        end
      end
      nil
    end

    def first_unsupported_declaration_body_span(origins : ProjectSourceOrigins) : SourceSpan?
      origins.origins.each do |origin|
        root_declarations(origin).each do |ref|
          if span = unsupported_declaration_body_span(origin, origin.tree.resolve(ref))
            return span
          end
        end
      end
      nil
    end

    def shape_for(origin : ProjectSourceOrigin, definition_ref : NodeRef) : ProjectNativeCallGraphSourceShape?
      @shapes.find { |shape| shape.origin.same?(origin) && shape.definition_ref == definition_ref }
    end

    def first_unsupported_owner_header : ProjectNativeCallGraphSourceShape?
      @shapes.find { |shape| !shape.owner_header_supported }
    end

    # Method-family identity is the exact canonical owner slot from the one
    # retained semantic snapshot, never its terminal class name or a transport
    # symbol. Source shape path names only identify candidates before capture.
    def family_count(shape : ProjectNativeCallGraphSourceShape, bridge : ProjectHirNativeSourceBridge) : Int32
      if shape.kind.function?
        return @shapes.count do |candidate|
          candidate.kind.function? && candidate.name == shape.name && candidate.owner_path_names.empty?
        end
      end

      owner_slot_id = canonical_owner_slot_id(shape, bridge)
      return 0 unless owner_slot_id
      @shapes.count do |candidate|
        next false unless candidate.kind.method? && candidate.name == shape.name
        canonical_owner_slot_id(candidate, bridge) == owner_slot_id
      end
    end

    def shapes : Array(ProjectNativeCallGraphSourceShape)
      @shapes.dup
    end

    private def canonical_owner_slot_id(
      shape : ProjectNativeCallGraphSourceShape,
      bridge : ProjectHirNativeSourceBridge,
    ) : Int64?
      owner_ref = shape.owner_definition_ref
      return nil unless owner_ref
      owner_handle = bridge.to_hir(shape.origin.ref(owner_ref.not_nil!))
      bridge.hir_snapshot.nominal_index.slot_for_declaration(owner_handle.source_ref).try(&.id)
    rescue ArgumentError | IndexError
      nil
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
      ProjectNativeCallGraphSourceShape.new(
        origin,
        definition.ref,
        signature.ref,
        body.ref,
        ProjectNativeCallGraphCallableKind::Function,
        definition.name.not_nil!,
        [] of String,
        nil,
        signature_children[0...-1],
        signature_children.last,
      )
    rescue ArgumentError | IndexError
      nil
    end

    private def self.root_method_shape(
      origin : ProjectSourceOrigin,
      definition : SyntaxNode,
    ) : ProjectNativeCallGraphSourceShape?
      return nil unless definition.name && definition.children.size == 2 && !definition.path_is_absolute &&
                        definition.visibility.nil? && !definition.is_abstract
      tree = origin.tree
      signature = tree.resolve(definition.children.first)
      body = tree.resolve(definition.children.last)
      return nil unless signature.kind.method_signature? && body.kind.method_body?
      signature_children = signature.children.dup
      forall_ref = if signature_children.last?.try { |ref| tree.resolve(ref).kind.forall_type_parameter_list? }
                     signature_children.pop
                   else
                     nil
                   end
      type_formal_refs = CallableTypeFormals.refs(tree, signature)
      type_formal_names = type_formal_names_for(tree, signature, forall_ref, type_formal_refs)
      return nil unless type_formal_names
      parameter_refs = [] of NodeRef
      signature_children.each do |ref|
        break unless tree.resolve(ref).kind.method_parameter?
        parameter_refs << ref
      end
      result_ref = if parameter_refs.size < signature_children.size
                     return nil unless parameter_refs.size + 1 == signature_children.size
                     signature_children.last
                   else
                     nil
                   end
      ProjectNativeCallGraphSourceShape.new(
        origin,
        definition.ref,
        signature.ref,
        body.ref,
        ProjectNativeCallGraphCallableKind::Function,
        definition.name.not_nil!,
        [] of String,
        nil,
        parameter_refs,
        result_ref,
        true,
        true,
        forall_ref,
        type_formal_refs,
        type_formal_names.not_nil!,
      )
    rescue ArgumentError | IndexError
      nil
    end

    private def self.collect_module_children(
      origin : ProjectSourceOrigin,
      module_node : SyntaxNode,
      parent_path : Array(String),
      parent_header_supported : Bool,
      shapes : Array(ProjectNativeCallGraphSourceShape),
    ) : Nil
      tree = origin.tree
      module_path = nested_nominal_path(tree, module_node, parent_path)
      return unless module_path
      header_supported = parent_header_supported && simple_relative_header?(tree, module_node) && !generic_nominal_header?(tree, module_node)
      body = module_node.children.last?.try { |ref| tree.resolve(ref) }
      return unless body && body.kind.nominal_body?
      body.not_nil!.children.each do |member_ref|
        member = tree.resolve(member_ref)
        case member.kind
        when .module_def?
          collect_module_children(origin, member, module_path.not_nil!, header_supported, shapes)
        when .class_def?
          shape_methods(origin, member, module_path.not_nil!, header_supported, shapes)
        end
      end
    rescue ArgumentError | IndexError
      nil
    end

    private def self.shape_methods(
      origin : ProjectSourceOrigin,
      class_node : SyntaxNode,
      namespace_path : Array(String),
      namespace_header_supported : Bool,
      shapes : Array(ProjectNativeCallGraphSourceShape),
    ) : Nil
      return if class_node.is_abstract || class_node.is_struct || class_node.children.any? do |child|
                  origin.tree.resolve(child).kind.type_parameter_list?
                end
      tree = origin.tree
      class_path = nested_nominal_path(tree, class_node, namespace_path)
      return unless class_path
      body_ref = class_node.children.find { |child| tree.resolve(child).kind.nominal_body? }
      return unless body_ref
      nominal_body = tree.resolve(body_ref.not_nil!)
      nominal_body.children.each do |method_ref|
        method = tree.resolve(method_ref)
        next unless method.kind.method_def? && method.visibility.nil? && !method.is_abstract && !method.path_is_absolute
        next unless method.children.first?.try { |ref| tree.resolve(ref).kind.method_self_receiver? } == true
        method_children = method.children
        next if method_children.size < 3
        signature = tree.resolve(method_children[-2])
        body = tree.resolve(method_children.last)
        next unless signature.kind.method_signature? && body.kind.method_body?
        signature_children = signature.children
        next if signature_children.any? { |ref| tree.resolve(ref).kind.type_parameter_list? }
        parameter_refs = [] of NodeRef
        signature_children.each do |ref|
          break unless tree.resolve(ref).kind.method_parameter?
          parameter_refs << ref
        end
        result_ref = if parameter_refs.size < signature_children.size
                       next unless parameter_refs.size + 1 == signature_children.size
                       signature_children.last
                     else
                       nil
                     end
        method_name = method.name
        next unless method_name
        shapes << ProjectNativeCallGraphSourceShape.new(
          origin,
          method.ref,
          signature.ref,
          body.ref,
          ProjectNativeCallGraphCallableKind::Method,
          method_name.not_nil!,
          class_path.not_nil!,
          class_node.ref,
          parameter_refs,
          result_ref,
          namespace_header_supported && simple_relative_header?(tree, class_node),
        )
      end
    rescue ArgumentError | IndexError
      nil
    end

    private def self.nested_nominal_path(tree : SyntaxTree, node : SyntaxNode, parent_path : Array(String)) : Array(String)?
      path_ref = node.children.first?
      return nil unless path_ref
      path = tree.resolve(path_ref.not_nil!)
      names = path_segments(tree, path)
      return nil unless names
      if path.path_is_absolute
        names
      else
        parent_path + names.not_nil!
      end
    rescue ArgumentError | IndexError
      nil
    end

    private def self.simple_relative_header?(tree : SyntaxTree, node : SyntaxNode) : Bool
      path_ref = node.children.first?
      return false unless path_ref
      path = tree.resolve(path_ref.not_nil!)
      path.kind.path? && !path.path_is_absolute && path.children.size == 1 &&
        tree.resolve(path.children.first).kind.path_segment?
    rescue ArgumentError | IndexError
      false
    end

    private def self.generic_nominal_header?(tree : SyntaxTree, node : SyntaxNode) : Bool
      node.children.any? { |child| tree.resolve(child).kind.type_parameter_list? }
    rescue ArgumentError | IndexError
      true
    end

    private def self.declaration_refs(origin : ProjectSourceOrigin) : Array(NodeRef)
      root = origin.tree.resolve(origin.tree.root)
      refs = if root.kind.nop?
               [] of NodeRef
             elsif root.kind.expressions?
               root.children
             else
               [root.ref]
             end
      refs.compact_map do |ref|
        node = origin.tree.resolve(ref)
        if node.kind.function_def? || node.kind.method_def? || node.kind.class_def? || node.kind.module_def?
          ref
        else
          ProjectHirPrivateGenericSignature.candidate_definition(origin.tree, node).try(&.ref)
        end
      end
    end

    private def self.path_segments(tree : SyntaxTree, node : SyntaxNode) : Array(String)?
      return nil unless node.kind.path? && !node.children.empty?
      names = node.children.map do |ref|
        segment = tree.resolve(ref)
        return nil unless segment.kind.path_segment? && segment.name && !segment.name.not_nil!.empty?
        String.new(segment.name.not_nil!.to_slice)
      end
      names
    rescue ArgumentError | IndexError
      nil
    end

    private def typed_graph_signature?(shape : ProjectNativeCallGraphSourceShape) : Bool
      tree = shape.origin.tree
      unless shape.type_formal_names.empty?
        return false unless shape.type_formal_refs.size == shape.type_formal_names.size &&
                            shape.type_formal_names.uniq.size == shape.type_formal_names.size
        return false unless shape.parameter_refs.all? do |ref|
                              parameter = tree.resolve(ref)
                              parameter.kind.method_parameter? && parameter.children.size == 1 &&
                              shape.type_formal_names.includes?(CallableTypeFormals.bare_name(tree, tree.resolve(parameter.children.first)) || "")
                            end
        if result_ref = shape.result_ref
          return shape.type_formal_names.includes?(CallableTypeFormals.bare_name(tree, tree.resolve(result_ref)) || "")
        end
        return true
      end
      return false if shape.forall_ref || !shape.type_formal_refs.empty?

      return false unless shape.parameter_refs.all? do |ref|
                            parameter = tree.resolve(ref)
                            parameter_type = parameter.children.first?.try { |type_ref| tree.resolve(type_ref) }
                            parameter_type && absolute_scalar_type?(tree, parameter_type.not_nil!, "Int32")
                          end
      return true unless result_ref = shape.result_ref
      result = tree.resolve(result_ref.not_nil!)
      absolute_scalar_type?(tree, result, "Int32") || absolute_scalar_type?(tree, result, "Bool")
    rescue ArgumentError | IndexError
      false
    end

    private def absolute_scalar_type?(tree : SyntaxTree, node : SyntaxNode, name : String) : Bool
      node.kind.path? && node.path_is_absolute && node.children.size == 1 &&
        tree.resolve(node.children.first).kind.path_segment? && tree.resolve(node.children.first).name == name
    rescue ArgumentError | IndexError
      false
    end

    private def self.forall_names_for(tree : SyntaxTree, forall_ref : NodeRef) : Array(String)?
      list = tree.resolve(forall_ref)
      return nil unless list.kind.forall_type_parameter_list? && !list.children.empty?
      names = list.children.map do |ref|
        parameter = tree.resolve(ref)
        return nil unless parameter.kind.type_parameter? && parameter.children.empty? && parameter.name
        String.new(parameter.name.not_nil!.to_slice)
      end
      names.uniq.size == names.size ? names : nil
    rescue ArgumentError | IndexError
      nil
    end

    private def self.type_formal_names_for(
      tree : SyntaxTree,
      signature : SyntaxNode,
      forall_ref : NodeRef?,
      formal_refs : Array(NodeRef),
    ) : Array(String)?
      if forall_ref
        return nil if signature.children.any? do |ref|
                        parameter = tree.resolve(ref)
                        CallableTypeFormals.inline_binder?(parameter)
                      end
        names = forall_names_for(tree, forall_ref.not_nil!)
        return nil unless names && tree.resolve(forall_ref.not_nil!).children == formal_refs
        return names
      end

      inline_refs = [] of NodeRef
      signature.children.each do |ref|
        parameter = tree.resolve(ref)
        next unless CallableTypeFormals.inline_binder?(parameter)
        return nil unless parameter.children.size == 1 && parameter.external_parameter_name.nil?
        type = tree.resolve(parameter.children.first)
        segment = CallableTypeFormals.bare_segment(type) { |type_ref| tree.resolve(type_ref) }
        return nil unless segment
        inline_refs << segment.not_nil!.ref
      end
      # Every native scalar binder must occupy a whole parameter restriction.
      return nil unless inline_refs == formal_refs

      names = formal_refs.map do |ref|
        formal = tree.resolve(ref)
        return nil unless formal.kind.path_segment? && formal.children.empty? && formal.name && !formal.name.not_nil!.empty?
        String.new(formal.name.not_nil!.to_slice)
      end
      names.uniq.size == names.size ? names : nil
    rescue ArgumentError | IndexError
      nil
    end

    private def root_declarations(origin : ProjectSourceOrigin) : Array(NodeRef)
      top_refs(origin).select do |ref|
        node = origin.tree.resolve(ref)
        node.kind.function_def? || node.kind.method_def? || node.kind.class_def? || node.kind.module_def?
      end
    end

    private def root_runtime_refs(origin : ProjectSourceOrigin) : Array(NodeRef)
      top_refs(origin).reject do |ref|
        node = origin.tree.resolve(ref)
        node.kind.function_def? || node.kind.method_def? || node.kind.class_def? || node.kind.module_def? || node.kind.require?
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

    private def subtree_calls(tree : SyntaxTree, ref : NodeRef) : Array(SyntaxNode)
      calls = [] of SyntaxNode
      pending = [ref]
      until pending.empty?
        node = tree.resolve(pending.pop)
        calls << node if node.kind.call?
        next if node.kind.function_def? || node.kind.class_def? || node.kind.module_def? || node.kind.method_def?
        pending.concat(node.children)
      end
      calls
    end

    private def direct_or_receiver_call?(node : SyntaxNode) : Bool
      return false unless node.kind.call? && node.name
      form = node.call_form
      form.try(&.parenthesized_direct?) == true || form.try(&.receiver_parenthesized?) == true
    end

    private def path_names(tree : SyntaxTree, node : SyntaxNode) : Array(String)?
      return nil unless node.kind.path? && !node.children.empty?
      names = node.children.map do |ref|
        segment = tree.resolve(ref)
        return nil unless segment.kind.path_segment? && segment.name && !segment.name.not_nil!.empty?
        String.new(segment.name.not_nil!.to_slice)
      end
      names
    rescue ArgumentError | IndexError
      nil
    end

    private def unsupported_declaration_body_span(
      origin : ProjectSourceOrigin,
      declaration : SyntaxNode,
    ) : SourceSpan?
      return nil unless declaration.kind.module_def? || declaration.kind.class_def?
      tree = origin.tree
      body_ref = declaration.children.last?
      return declaration.span unless body_ref
      body = tree.resolve(body_ref.not_nil!)
      return declaration.span unless body.kind.nominal_body?

      body.children.each do |member_ref|
        member = tree.resolve(member_ref)
        supported = if declaration.kind.module_def?
                      member.kind.module_def? || member.kind.class_def?
                    else
                      member.kind.method_def?
                    end
        return member.span unless supported
        if member.kind.module_def? || member.kind.class_def?
          if span = unsupported_declaration_body_span(origin, member)
            return span
          end
        end
      end
      nil
    rescue ArgumentError | IndexError
      declaration.span
    end
  end
end
