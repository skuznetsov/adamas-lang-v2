require "set"
require "./project_function_inventory"

module AdamasV2
  enum ProjectNativeMacroReceiverForm
    Free
    Path
    Unsupported
  end

  class ProjectNativeMacroEffectRefusal
    getter message : String
    getter span : SourceSpan?

    def initialize(message : String, @span : SourceSpan? = nil)
      @message = String.new(message.to_slice)
    end
  end

  abstract class ProjectNativeMacroLookupStep
  end

  class ProjectNativeMacroPinnedLookupStep < ProjectNativeMacroLookupStep
    getter receiver : PinnedCrystalMacroLookupReceiver
    getter source_def_stop : Bool

    def initialize(@receiver : PinnedCrystalMacroLookupReceiver, @source_def_stop : Bool = false)
    end
  end

  class ProjectNativeMacroSourceLookupStep < ProjectNativeMacroLookupStep
    @macro_names : Array(String)
    @def_names : Array(String)
    getter complete : Bool

    def initialize(macro_names : Array(String), def_names : Array(String), @complete : Bool = true)
      @macro_names = macro_names.map { |name| String.new(name.to_slice) }
      @def_names = def_names.map { |name| String.new(name.to_slice) }
    end

    def complete? : Bool
      @complete
    end

    def macro_names : Array(String)
      @macro_names.map { |name| String.new(name.to_slice) }
    end

    def def_names : Array(String)
      @def_names.map { |name| String.new(name.to_slice) }
    end
  end

  class ProjectNativeMacroUnresolvedParentLookupStep < ProjectNativeMacroLookupStep
    getter reason : String

    def initialize(@reason : String)
      @reason = String.new(@reason.to_slice)
    end
  end

  class ProjectNativeMacroNoMacroLookupStep < ProjectNativeMacroLookupStep
  end

  class ProjectNativeMacroCallContext
    getter site : ProjectDeclarationCallSite?
    getter call_handle : ProjectHirNodeHandle?
    getter tree : SyntaxTree
    getter call : SyntaxNode
    getter source_unit_key : SourceUnitKey
    getter name : String
    getter positional_count : Int32
    getter has_block : Bool
    getter receiver_form : ProjectNativeMacroReceiverForm
    getter receiver_owner : ProjectHirNodeHandle?
    @named_external_names : Array(String)?
    @lookup_steps : Array(ProjectNativeMacroLookupStep)

    def initialize(
      @site : ProjectDeclarationCallSite?,
      @call_handle : ProjectHirNodeHandle?,
      @tree : SyntaxTree,
      @call : SyntaxNode,
      @source_unit_key : SourceUnitKey,
      name : String,
      @positional_count : Int32,
      named_external_names : Array(String)?,
      @has_block : Bool,
      @receiver_form : ProjectNativeMacroReceiverForm,
      @receiver_owner : ProjectHirNodeHandle?,
      lookup_steps : Array(ProjectNativeMacroLookupStep),
    )
      @name = String.new(name.to_slice)
      @named_external_names = named_external_names.try { |names| names.map { |item| String.new(item.to_slice) } }
      @lookup_steps = lookup_steps.dup
    end

    def named_external_names : Array(String)?
      @named_external_names.try { |names| names.map { |item| String.new(item.to_slice) } }
    end

    def lookup_steps : Array(ProjectNativeMacroLookupStep)
      @lookup_steps.dup
    end
  end

  private class ProjectNativeMacroParsedCallShape
    getter name : String
    getter positional_count : Int32
    getter named_external_names : Array(String)?
    getter has_block : Bool
    getter receiver_form : ProjectNativeMacroReceiverForm
    getter receiver_ref : NodeRef?
    getter macro_eligible : Bool
    getter complete : Bool

    def initialize(
      @name : String,
      @positional_count : Int32,
      @named_external_names : Array(String)?,
      @has_block : Bool,
      @receiver_form : ProjectNativeMacroReceiverForm,
      @receiver_ref : NodeRef?,
      @macro_eligible : Bool,
      @complete : Bool,
    )
    end
  end

  # One bounded syntax-tree walk is shared by revision and project capture.
  # It supplies call shape and declaration-effect classification; project
  # bindings still come only from the HIR bridge and issued callable sites.
  private class ProjectNativeMacroSourceTreeWalker
    getter tree : SyntaxTree
    @parents : Hash(NodeRef, NodeRef)
    @root_def_names : Array(String)
    @nominal_keys : Hash(NodeRef, String)
    @nominal_refs_by_leaf : Hash(String, Array(NodeRef))
    @static_defs_by_nominal : Hash(NodeRef, Array(String))
    @instance_defs_by_nominal : Hash(NodeRef, Array(String))
    @source_core_def_names : Hash(PinnedCrystalMacroLookupReceiver, Array(String))

    def initialize(@tree : SyntaxTree, @declared_failure_enums : Set(NodeRef) = Set(NodeRef).new, @scheduled : SchedulerProgram? = nil)
      @parents = {} of NodeRef => NodeRef
      @root_def_names = [] of String
      @nominal_keys = {} of NodeRef => String
      @nominal_refs_by_leaf = {} of String => Array(NodeRef)
      @static_defs_by_nominal = {} of NodeRef => Array(String)
      @instance_defs_by_nominal = {} of NodeRef => Array(String)
      @source_core_def_names = {} of PinnedCrystalMacroLookupReceiver => Array(String)
      build_parent_index
      build_source_def_index
    end

    def parsed_call_shape(call : SyntaxNode, has_block : Bool) : ProjectNativeMacroParsedCallShape?
      return nil unless call.class == SyntaxNode && call.kind.call?
      name = call.name
      form = call.call_form
      return nil unless name && form
      command_shorthand = form.not_nil!.in?(CallForm::ImplicitArguments, CallForm::ReceiverCommandArguments) &&
                          call.children.last?.try { |ref| @tree.resolve(ref).kind.shorthand_block? } == true
      explicit_block_argument = call.children.last?.try { |ref| @tree.resolve(ref).kind.block_argument? } == true
      return nil if command_shorthand && explicit_block_argument
      effective_has_block = has_block || command_shorthand || explicit_block_argument

      if name.not_nil!.in?("super", "previous_def") || form.not_nil!.in?(CallForm::Operator,
           CallForm::IndexRead, CallForm::IndexReadSafe, CallForm::IndexWrite, CallForm::NominalProperty)
        return ProjectNativeMacroParsedCallShape.new(
          name.not_nil!, 0, [] of String, effective_has_block,
          ProjectNativeMacroReceiverForm::Unsupported, nil, false, true
        )
      end

      receiver_ref = nil.as(NodeRef?)
      receiver_form = ProjectNativeMacroReceiverForm::Free
      argument_refs = [] of NodeRef
      case form.not_nil!
      when .implicit?, .implicit_arguments?, .parenthesized_direct?, .parenthesized_direct_shorthand?
        excluded_tail = command_shorthand || explicit_block_argument
        argument_refs = excluded_tail ? call.children[0, call.children.size - 1] : call.children
      when .receiver?, .receiver_parenthesized?, .receiver_command_arguments?,
           .receiver_parenthesized_shorthand?, .receiver_parenthesized_shorthand_with_arguments?
        children = call.receiver_argument_children
        return nil unless children
        receiver_ref = children.not_nil![0]
        argument_refs = children.not_nil![1]
        if (command_shorthand || explicit_block_argument) && !argument_refs.empty?
          argument_refs.pop
        end
        receiver_node = receiver_ref.try { |ref| @tree.resolve(ref) }
        if receiver_node && receiver_node.not_nil!.kind.path?
          receiver_form = ProjectNativeMacroReceiverForm::Path
        else
          return ProjectNativeMacroParsedCallShape.new(
            name.not_nil!, 0, [] of String, effective_has_block,
            ProjectNativeMacroReceiverForm::Unsupported, receiver_ref, false, true
          )
        end
      else
        return nil
      end

      positional_count = 0
      named = [] of String
      argument_refs.each do |argument_ref|
        argument = @tree.resolve(argument_ref)
        if ExpressionGrammar.call_argument_wrapper_kind?(argument.kind)
          # Splatting changes macro arity in a way this profile does not model.
          return ProjectNativeMacroParsedCallShape.new(
            name.not_nil!, positional_count, nil, effective_has_block, receiver_form,
            receiver_ref, true, false
          )
        end
        if argument.kind.named_argument?
          external_name = argument.name
          return nil unless external_name && !external_name.not_nil!.empty? && argument.children.size == 1
          named << external_name.not_nil!
        else
          # Splatting changes macro arity in a way this profile does not model.
          if argument.kind.call? && argument.call_form.try(&.operator?) && argument.name.try(&.in?("*", "**"))
            return ProjectNativeMacroParsedCallShape.new(
              name.not_nil!, positional_count, nil, effective_has_block, receiver_form,
              receiver_ref, true, false
            )
          end
          positional_count += 1
        end
      end

      ProjectNativeMacroParsedCallShape.new(
        name.not_nil!, positional_count, named, effective_has_block,
        receiver_form, receiver_ref, true, true
      )
    rescue ArgumentError | IndexError | OverflowError
      nil
    end

    def unknown_call_shape(call : SyntaxNode, has_block : Bool) : ProjectNativeMacroParsedCallShape
      ProjectNativeMacroParsedCallShape.new(
        call.name || "__unmodeled_call__",
        0,
        nil,
        has_block,
        ProjectNativeMacroReceiverForm::Unsupported,
        nil,
        true,
        false,
      )
    end

    def add_block_applicability_barrier(steps : Array(ProjectNativeMacroLookupStep), shape : ProjectNativeMacroParsedCallShape) : Nil
      return unless shape.has_block && shape.macro_eligible && shape.complete
      barrier = ProjectNativeMacroUnresolvedParentLookupStep.new("block argument applicability is outside the pinned macro profile")
      pinned_index = steps.index { |step| step.is_a?(ProjectNativeMacroPinnedLookupStep) }
      if pinned_index
        steps.insert(pinned_index.not_nil! + 1, barrier)
      else
        steps << barrier
      end
    end

    def root_def_names : Array(String)
      @root_def_names.uniq
    end

    def nominal_owner_for_call(ref : NodeRef) : NodeRef?
      ancestor = parent_ref(ref)
      while ancestor
        node = @tree.resolve(ancestor.not_nil!)
        return node.ref if nominal_owner?(node)
        ancestor = parent_ref(ancestor.not_nil!)
      end
      nil
    rescue ArgumentError | IndexError
      nil
    end

    def callable_ancestor?(ref : NodeRef) : Bool
      ancestor = parent_ref(ref)
      while ancestor
        node = @tree.resolve(ancestor.not_nil!)
        return true if callable?(node)
        ancestor = parent_ref(ancestor.not_nil!)
      end
      false
    rescue ArgumentError | IndexError
      false
    end

    def class_defs_for_path(path_ref : NodeRef) : Array(NodeRef)?
      path = @tree.resolve(path_ref)
      return nil unless path.kind.path?
      segments = path.children.map do |segment_ref|
        segment = @tree.resolve(segment_ref)
        return nil unless segment.kind.path_segment? && segment.name
        segment.name.not_nil!
      end
      return nil if segments.empty?
      canonical_name = segments.join("::")
      matches = @nominal_keys.select { |_, name| name == canonical_name }.keys
      return nil unless matches.size == 1
      owner_ref = matches.first.not_nil!
      # Revision-only admission models only root nominal owners. Authored path
      # segments omit their lexical namespace, so a nested `Outer::Fresh` must
      # never authenticate as a root `Fresh` merely because the leaf matches.
      return nil if nested_nominal_owner?(owner_ref)
      matches
    rescue ArgumentError | IndexError
      nil
    end

    def nominal_def_names(owner_ref : NodeRef, metaclass : Bool) : Array(String)
      names = metaclass ? @static_defs_by_nominal[owner_ref]? : @instance_defs_by_nominal[owner_ref]?
      names.try(&.uniq) || [] of String
    end

    def source_core_def_names(receiver : PinnedCrystalMacroLookupReceiver) : Array(String)
      @source_core_def_names[receiver]?.try(&.uniq) || [] of String
    end

    def append_core_lookup(
      receiver : PinnedCrystalMacroLookupReceiver,
      steps : Array(ProjectNativeMacroLookupStep),
    ) : Nil
      steps << ProjectNativeMacroPinnedLookupStep.new(receiver)
      names = source_core_def_names(receiver)
      steps << ProjectNativeMacroSourceLookupStep.new([] of String, names, true) unless names.empty?
    end

    def append_default_class_parent_lookup(
      owner_ref : NodeRef,
      metaclass : Bool,
      steps : Array(ProjectNativeMacroLookupStep),
    ) : Bool
      return false unless class_owner?(owner_ref)
      if metaclass
        append_core_lookup(PinnedCrystalMacroLookupReceiver::ReferenceMetaclass, steps)
        append_core_lookup(PinnedCrystalMacroLookupReceiver::ObjectMetaclass, steps)
      else
        append_core_lookup(PinnedCrystalMacroLookupReceiver::ReferenceInstance, steps)
        append_core_lookup(PinnedCrystalMacroLookupReceiver::ObjectInstance, steps)
      end
      true
    end

    def class_owner?(owner_ref : NodeRef) : Bool
      @tree.resolve(owner_ref).kind.class_def?
    rescue ArgumentError | IndexError
      false
    end

    def pinned_core_metaclass_for(owner_ref : NodeRef) : PinnedCrystalMacroLookupReceiver?
      return nil if nested_nominal_owner?(owner_ref)
      case @nominal_keys[owner_ref]?
      when "Object"
        PinnedCrystalMacroLookupReceiver::ObjectMetaclass
      when "Reference"
        PinnedCrystalMacroLookupReceiver::ReferenceMetaclass
      else
        nil
      end
    end

    def pinned_core_receiver_for(owner_ref : NodeRef, metaclass : Bool) : PinnedCrystalMacroLookupReceiver?
      return nil if nested_nominal_owner?(owner_ref)
      case @nominal_keys[owner_ref]?
      when "Object"
        metaclass ? PinnedCrystalMacroLookupReceiver::ObjectMetaclass : PinnedCrystalMacroLookupReceiver::ObjectInstance
      when "Reference"
        metaclass ? PinnedCrystalMacroLookupReceiver::ReferenceMetaclass : PinnedCrystalMacroLookupReceiver::ReferenceInstance
      else
        nil
      end
    end

    def inside_callable?(ref : NodeRef) : Bool
      callable_ancestor?(ref)
    end

    def parent_ref(ref : NodeRef) : NodeRef?
      @parents[ref]?
    end

    def aggregate_revision_refusal : ProjectNativeMacroEffectRefusal?
      @tree.nodes.each do |node|
        if node.kind.type_of?
          return refusal("native macro admission cannot model compile-time TypeOf operands", node.span)
        end
        next if callable_ancestor?(node.ref)
        if node.kind.call? || node.kind.call_with_block?
          if nominal_owner_for_call(node.ref)
            return refusal("native macro admission cannot model declaration-time calls in nominal bodies", node.span)
          end
          next
        end

        case node.kind
        when .require?
          return refusal("native revision macro admission cannot close a required source unit", node.span)
        when .class_def?
          if explicit_superclass?(node)
            return refusal("native macro admission cannot model explicit superclass lookup effects", node.span)
          end
        when .include?, .extend?
          return refusal("native macro admission cannot model #{node.kind} declaration effects", node.span)
        when .annotation?, .annotation_def?
          return refusal("native macro admission cannot model unexpanded annotation effects", node.span)
        when .macro_def?, .macro_template_begin?, .macro_template_if?, .macro_template_unless?, .macro_expression?, .macro_output_expression?
          return refusal("native macro admission cannot model unexpanded macro effects", node.span)
        when .class_variable?, .type_alias?, .type_declaration?, .enum_member?, .abstract_method_def?
          return declaration_effect_refusal(node)
        when .if?, .unless?, .case?, .when_arm?, .begin_rescue?, .begin_ensure?, .exception_handler?, .while?, .until?
          if conditional_contains_declaration?(node)
            return refusal("native revision macro admission cannot establish conditional declaration effects", node.span)
          end
        else
          # Root assignments and ordinary executable expressions remain under
          # the scalar lowerer's demand-driven checks.
        end

        if nominal_owner_for_call(node.ref) && direct_nominal_body_member?(node.ref)
          unless node.kind.function_def? || node.kind.method_def? || node.kind.class_def? ||
                 node.kind.module_def? || node.kind.enum_def? || node.kind.visibility_modifier?
            return refusal("native macro admission cannot model nominal declaration-body effects", node.span)
          end
        end
      end
      nil
    rescue ArgumentError | IndexError | OverflowError
      ProjectNativeMacroEffectRefusal.new("native revision macro-effect traversal is incomplete")
    end

    private def explicit_superclass?(node : SyntaxNode) : Bool
      children = node.children
      return false if children.size < 3
      children[1...-1].any? { |ref| @tree.resolve(ref).kind.path? }
    rescue ArgumentError | IndexError
      true
    end

    # Project mode has an authenticated require closure, so unlike revision
    # mode this walk permits Require nodes while still closing declaration
    # effects that may not have emitted an inventory Unknown.
    def aggregate_project_tree_refusal : ProjectNativeMacroEffectRefusal?
      @tree.nodes.each do |node|
        if node.kind.type_of?
          return refusal("native macro admission cannot model compile-time TypeOf operands", node.span)
        end
        next if callable_ancestor?(node.ref)
        # The failure inventory checked every member and its initializer.
        # This exemption is confined to members of those exact root enums.
        next if declared_failure_enum_member?(node) || @scheduled.try(&.declaration?(@tree, node.ref))
        if node.kind.call? || node.kind.call_with_block?
          if nominal_owner_for_call(node.ref)
            return refusal("native macro admission cannot model declaration-time calls in nominal bodies", node.span)
          end
          next
        end

        case node.kind
        when .class_def?
          if explicit_superclass?(node)
            return refusal("native macro admission cannot model explicit superclass lookup effects", node.span)
          end
        when .include?, .extend?
          return refusal("native macro admission cannot model #{node.kind} declaration effects", node.span)
        when .annotation?, .annotation_def?
          return refusal("native macro admission cannot model unexpanded annotation effects", node.span)
        when .macro_def?, .macro_template_begin?, .macro_template_if?, .macro_template_unless?, .macro_expression?, .macro_output_expression?
          return refusal("native macro admission cannot model unexpanded macro effects", node.span)
        when .class_variable?, .type_alias?, .type_declaration?, .enum_member?, .abstract_method_def?
          return declaration_effect_refusal(node)
        when .if?, .unless?, .case?, .when_arm?, .begin_rescue?, .begin_ensure?, .exception_handler?, .while?, .until?
          if conditional_contains_declaration?(node)
            return refusal("native macro admission cannot establish conditional declaration effects", node.span)
          end
        else
        end

        if nominal_owner_for_call(node.ref) && direct_nominal_body_member?(node.ref)
          unless node.kind.function_def? || node.kind.method_def? || node.kind.class_def? ||
                 node.kind.module_def? || node.kind.enum_def? || node.kind.visibility_modifier?
            return refusal("native macro admission cannot model nominal declaration-body effects", node.span)
          end
        end
      end
      nil
    rescue ArgumentError | IndexError | OverflowError
      ProjectNativeMacroEffectRefusal.new("native project macro-effect traversal is incomplete")
    end

    def aggregate_project_refusal(unknowns : Array(ProjectDeclarationUnknown)) : ProjectNativeMacroEffectRefusal?
      unknowns.each do |unknown|
        source_ref = unknown.node.source_ref
        next unless source_ref.unit_key == @tree.revision.unit
        ref = source_ref.node_ref
        next if callable_ancestor?(ref)

        node = @tree.resolve(ref)
        next if declared_failure_enum_member?(node) || @scheduled.try(&.declaration?(@tree, node.ref))
        if node.kind.call? || node.kind.call_with_block?
          if unknown.lexical_owner
            return refusal("native macro admission cannot model declaration-time calls in nominal bodies", node.span)
          end
          next
        end

        case unknown.reason
        when .unexpanded_macro?
          return refusal("native macro admission cannot model unexpanded macro effects", node.span)
        when .conditional_declaration_scope?
          # A root-level conditional expression is executable code. Nested
          # declarations, mixins, and other barriers are separate Unknowns.
          if unknown.lexical_owner || conditional_contains_declaration?(node)
            return refusal("native macro admission cannot establish conditional declaration effects", node.span)
          end
        when .unexpanded_hook?
          return refusal("native macro admission cannot model this declaration hook", node.span)
        when .unsupported_declaration_syntax?, .unvisited_declaration_syntax?
          if unknown.lexical_owner || declaration_effect_node?(node)
            return declaration_effect_refusal(node)
          end
        end
      end
      nil
    rescue ArgumentError | IndexError | OverflowError
      ProjectNativeMacroEffectRefusal.new("native project macro-effect traversal is incomplete")
    end

    private def direct_nominal_body_member?(ref : NodeRef) : Bool
      parent = parent_ref(ref)
      parent.try { |parent_ref| @tree.resolve(parent_ref).kind.nominal_body? || @tree.resolve(parent_ref).kind.enum_body? } || false
    rescue ArgumentError | IndexError
      false
    end

    private def conditional_contains_declaration?(node : SyntaxNode) : Bool
      stack = node.children.dup
      until stack.empty?
        child = @tree.resolve(stack.pop)
        return true if declaration_effect_node?(child)
        stack.concat(child.children)
      end
      false
    rescue ArgumentError | IndexError
      true
    end

    private def declaration_effect_node?(node : SyntaxNode) : Bool
      node.kind.in?(SyntaxNodeKind::Include, SyntaxNodeKind::Extend, SyntaxNodeKind::MacroDef, SyntaxNodeKind::MacroTemplateBegin, SyntaxNodeKind::MacroTemplateIf, SyntaxNodeKind::MacroTemplateUnless, SyntaxNodeKind::MacroExpression,
        SyntaxNodeKind::MacroOutputExpression, SyntaxNodeKind::Annotation, SyntaxNodeKind::AnnotationDef,
        SyntaxNodeKind::TypeOf,
        SyntaxNodeKind::TypeAlias,
        SyntaxNodeKind::TypeDeclaration, SyntaxNodeKind::ModuleDef,
        SyntaxNodeKind::ClassDef, SyntaxNodeKind::EnumDef,
        SyntaxNodeKind::FunctionDef, SyntaxNodeKind::MethodDef,
        SyntaxNodeKind::AbstractMethodDef, SyntaxNodeKind::ClassVariable,
        SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::EnumMember)
    end

    private def build_parent_index : Nil
      @tree.nodes.each do |node|
        node.children.each do |child_ref|
          raise ArgumentError.new("syntax tree has multiply-owned source node") if @parents.has_key?(child_ref)
          @parents[child_ref] = node.ref
        end
      end
    end

    private def build_source_def_index : Nil
      nodes = @tree.nodes
      nodes.each do |node|
        if nominal_owner?(node)
          key = nominal_key_for(node)
          @nominal_keys[node.ref] = key
          leaf = key.split("::").last
          if owners = @nominal_refs_by_leaf[leaf]?
            owners << node.ref unless owners.includes?(node.ref)
          else
            @nominal_refs_by_leaf[leaf] = [node.ref]
          end
        end
      end

      nodes.each do |node|
        next unless node.kind.function_def? || node.kind.method_def?
        owner_ref = nominal_owner_for_call(node.ref)
        if owner_ref
          next unless node.kind.method_def?
          target = node.children.first?.try { |ref| @tree.resolve(ref) }
          metaclass = target.try(&.kind.method_self_receiver?) || false
          table = metaclass ? @static_defs_by_nominal : @instance_defs_by_nominal
          if name = node.name
            if names = table[owner_ref.not_nil!]?
              names << name unless names.includes?(name)
            else
              table[owner_ref.not_nil!] = [name]
            end
            if core_receiver = pinned_core_receiver_for(owner_ref.not_nil!, metaclass)
              add_source_core_def(core_receiver.not_nil!, name)
            end
          end
        elsif !callable_ancestor?(node.ref) && node.name
          @root_def_names << node.name.not_nil!
        end
      end
    end

    private def nominal_key_for(node : SyntaxNode) : String
      path_ref = node.children.first? || raise ArgumentError.new("nominal owner has no path")
      path = @tree.resolve(path_ref)
      raise ArgumentError.new("nominal owner path is not a Path") unless path.kind.path?
      segments = path.children.map do |segment_ref|
        segment = @tree.resolve(segment_ref)
        segment.name || raise ArgumentError.new("nominal path segment has no name")
      end
      segments.join("::")
    end

    private def add_source_core_def(receiver : PinnedCrystalMacroLookupReceiver, name : String) : Nil
      if names = @source_core_def_names[receiver]?
        names << name unless names.includes?(name)
      else
        @source_core_def_names[receiver] = [name]
      end
    end

    private def nested_nominal_owner?(owner_ref : NodeRef) : Bool
      ancestor = parent_ref(owner_ref)
      while ancestor
        return true if nominal_owner?(@tree.resolve(ancestor.not_nil!))
        ancestor = parent_ref(ancestor.not_nil!)
      end
      false
    rescue ArgumentError | IndexError
      true
    end

    private def nominal_owner?(node : SyntaxNode) : Bool
      node.kind.class_def? || node.kind.module_def? || node.kind.enum_def?
    end

    private def callable?(node : SyntaxNode) : Bool
      node.kind.function_def? || node.kind.method_def?
    end

    private def declaration_effect_refusal(node : SyntaxNode) : ProjectNativeMacroEffectRefusal
      case node.kind
      when .class_variable?
        return refusal("native macro admission cannot model class variable '#{node.name}' declaration effects", node.span)
      when .type_alias?
        declaration = node
        kind = "type alias"
      when .enum_member?
        declaration = enum_owner_for(node.ref)
        kind = "enum"
      end

      if declaration && (name = declaration_name_info(declaration))
        if declaration.kind.enum_def? && @tree.language_profile.experimental_adamas? &&
           @tree.resolve(declaration.children.last).children.any? { |ref| @tree.resolve(ref).value == "payload" }
          return refusal("native payload enum '#{name[:name]}' requires a referenced, acyclic scalar layout in a match root (at most #{DeclaredFailureDomains::MAX_LAYOUT_DEPTH} levels and #{DeclaredFailureDomains::MAX_PAYLOAD_WORDS} payload words)", name[:span])
        end
        return refusal("native macro admission cannot model #{kind} '#{name[:name]}' declaration effects", name[:span])
      end
      refusal("native macro admission cannot model this declaration effect", declaration.try(&.span) || node.span)
    end

    private def enum_owner_for(ref : NodeRef) : SyntaxNode?
      ancestor = parent_ref(ref)
      while ancestor
        node = @tree.resolve(ancestor.not_nil!)
        return node if node.kind.enum_def?
        ancestor = parent_ref(ancestor.not_nil!)
      end
      nil
    rescue ArgumentError | IndexError
      nil
    end

    private def declared_failure_enum_member?(node : SyntaxNode) : Bool
      return false unless node.kind.enum_member?
      owner = enum_owner_for(node.ref)
      owner.try { |declaration| @declared_failure_enums.includes?(declaration.ref) } || false
    end

    private def declaration_name_info(node : SyntaxNode) : NamedTuple(name: String, span: SourceSpan)?
      path_ref = node.children.first?
      return nil unless path_ref
      path = @tree.resolve(path_ref.not_nil!)
      return nil unless path.kind.path?
      segments = path.children.map { |ref| @tree.resolve(ref) }
      return nil if segments.empty? || segments.any? { |segment| !segment.kind.path_segment? || segment.name.nil? }
      {name: segments.map { |segment| segment.name.not_nil! }.join("::"), span: segments.last.span}
    rescue ArgumentError | IndexError
      nil
    end

    private def refusal(message : String, span : SourceSpan?) : ProjectNativeMacroEffectRefusal
      ProjectNativeMacroEffectRefusal.new(message, span)
    end
  end

  # Source-owned macro and ordinary-def lookup facts. Declaration effects are
  # closed across every sealed unit, while callable-body call sites stay lazy.
  class ProjectNativeMacroSourceEffects
    getter refusal : ProjectNativeMacroEffectRefusal?
    @origins : ProjectSourceOrigins
    @bridge : ProjectHirNativeSourceBridge
    @index : ProjectCallableIndex
    @contexts : Hash(ProjectDeclarationCallSite, ProjectNativeMacroCallContext)

    def initialize(
      @origins : ProjectSourceOrigins,
      @bridge : ProjectHirNativeSourceBridge,
      @index : ProjectCallableIndex,
      @refusal : ProjectNativeMacroEffectRefusal?,
      contexts : Hash(ProjectDeclarationCallSite, ProjectNativeMacroCallContext),
    )
      @contexts = contexts.dup
    end

    def refusal_reason : String?
      @refusal.try(&.message)
    end

    def self.capture(
      origins : ProjectSourceOrigins,
      bridge : ProjectHirNativeSourceBridge,
      index : ProjectCallableIndex,
      scheduled : SchedulerProgram? = nil,
    ) : ProjectNativeMacroSourceEffects
      unless origins.class == ProjectSourceOrigins && bridge.class == ProjectHirNativeSourceBridge &&
             index.class == ProjectCallableIndex && bridge.source_origins.same?(origins) &&
             index.sources.same?(bridge.hir_snapshot)
        return new(
          origins,
          bridge,
          index,
          ProjectNativeMacroEffectRefusal.new("macro effects are not bound to one sealed project source"),
          {} of ProjectDeclarationCallSite => ProjectNativeMacroCallContext,
        )
      end

      collector = ProjectNativeMacroProjectCollector.new(origins, bridge, index, scheduled)
      collector.capture
    rescue ArgumentError | IndexError | OverflowError
      new(
        origins,
        bridge,
        index,
        ProjectNativeMacroEffectRefusal.new("native project macro-effect capture is incomplete"),
        {} of ProjectDeclarationCallSite => ProjectNativeMacroCallContext,
      )
    end

    def self.capture_revision(
      revision : SourceRevision,
      syntax_tree : SyntaxTree,
    ) : ProjectNativeMacroRevisionEffects
      ProjectNativeMacroRevisionCollector.new(revision, syntax_tree).capture
    rescue ArgumentError | IndexError | OverflowError
      ProjectNativeMacroRevisionEffects.new(
        revision,
        syntax_tree,
        ProjectNativeMacroEffectRefusal.new("native revision macro-effect capture is incomplete"),
        {} of NodeRef => ProjectNativeMacroCallContext,
      )
    end

    def complete? : Bool
      @refusal.nil?
    end

    def context_for(site : ProjectDeclarationCallSite) : ProjectNativeMacroCallContext?
      return nil unless site.class == ProjectDeclarationCallSite && @index.owns_call_site?(site)
      @contexts[site]?
    rescue ArgumentError | IndexError
      nil
    end
  end

  class ProjectNativeMacroRevisionEffects
    getter refusal : ProjectNativeMacroEffectRefusal?
    @revision : SourceRevision
    @tree : SyntaxTree
    @contexts : Hash(NodeRef, ProjectNativeMacroCallContext)

    def initialize(
      @revision : SourceRevision,
      @tree : SyntaxTree,
      @refusal : ProjectNativeMacroEffectRefusal?,
      contexts : Hash(NodeRef, ProjectNativeMacroCallContext),
    )
      @contexts = contexts.dup
    end

    def refusal_reason : String?
      @refusal.try(&.message)
    end

    def complete? : Bool
      @refusal.nil?
    end

    def context_for(call : SyntaxNode) : ProjectNativeMacroCallContext?
      return nil unless @revision.class == SourceRevision && @tree.class == SyntaxTree &&
                        @tree.revision.same?(@revision) && call.class == SyntaxNode &&
                        call.kind.call? && @tree.resolve(call.ref).same?(call)
      context = @contexts[call.ref]?
      return nil unless context
      return nil unless context.not_nil!.call.same?(call) && context.not_nil!.tree.same?(@tree)
      context
    rescue ArgumentError | IndexError
      nil
    end
  end

  private class ProjectNativeMacroProjectCollector
    @origins : ProjectSourceOrigins
    @bridge : ProjectHirNativeSourceBridge
    @index : ProjectCallableIndex
    @source_def_names_by_owner : Hash(Tuple(Int64, Bool), Array(String))
    @source_core_def_names : Hash(PinnedCrystalMacroLookupReceiver, Array(String))
    @owner_handles_by_slot : Hash(Int64, ProjectHirNodeHandle)
    @root_file_def_names_by_unit : Hash(SourceUnitKey, Array(String))

    def initialize(@origins : ProjectSourceOrigins, @bridge : ProjectHirNativeSourceBridge, @index : ProjectCallableIndex, @scheduled : SchedulerProgram? = nil)
      @source_def_names_by_owner = {} of Tuple(Int64, Bool) => Array(String)
      @source_core_def_names = {} of PinnedCrystalMacroLookupReceiver => Array(String)
      @owner_handles_by_slot = {} of Int64 => ProjectHirNodeHandle
      @root_file_def_names_by_unit = {} of SourceUnitKey => Array(String)
    end

    def capture : ProjectNativeMacroSourceEffects
      refusal = validate_project_bindings
      build_source_def_index unless refusal
      contexts = {} of ProjectDeclarationCallSite => ProjectNativeMacroCallContext
      unless refusal
        failure_enum_refs = Set(NodeRef).new
        root = @origins.root_origin
        if ProjectFunctionInventory.typed_failure_project?(@origins) &&
           root.tree.nodes.any?(&.kind.enum_def?) && root.tree.nodes.any? { |node| node.kind.failure_restriction? || (node.kind.case? && node.value == "match") }
          inventory = ProjectFunctionInventory.build(@origins)
          root.tree.nodes.each do |node|
            failure_enum_refs << node.ref if node.kind.enum_def? && inventory.failure_declaration?(root, node)
          end
        end
        @origins.origins.each do |origin|
          tree = origin.tree
          walker = ProjectNativeMacroSourceTreeWalker.new(tree, origin.same?(root) ? failure_enum_refs : Set(NodeRef).new, @scheduled)
          tree_refusal = walker.aggregate_project_tree_refusal
          if tree_refusal
            refusal = tree_refusal
            break
          end
          unknown_refusal = walker.aggregate_project_refusal(@index.inventory.unknowns)
          if unknown_refusal
            refusal = unknown_refusal
            break
          end
          @index.inventory.call_sites.each do |site|
            next unless site.call.source_ref.unit_key == origin.unit_key
            context = build_context(site, origin, walker)
            unless context
              refusal = ProjectNativeMacroEffectRefusal.new("native macro call context is not source-authenticated")
              break
            end
            contexts[site] = context.not_nil!
            if site.lexical_owner && site.enclosing_callable.nil? && site.scope.declaration_scope? &&
               !@scheduled.try(&.declaration?(tree, site.call.source_ref.node_ref))
              refusal = ProjectNativeMacroEffectRefusal.new(
                "native macro admission cannot model declaration-time calls in nominal bodies",
                site.call_span,
              )
              break
            end
          end
          break if refusal
        end
      end
      ProjectNativeMacroSourceEffects.new(@origins, @bridge, @index, refusal, contexts)
    end

    private def validate_project_bindings : ProjectNativeMacroEffectRefusal?
      return ProjectNativeMacroEffectRefusal.new("macro source effects require one exact project bridge and callable index") unless @bridge.source_origins.same?(@origins) && @index.sources.same?(@bridge.hir_snapshot)
      return ProjectNativeMacroEffectRefusal.new("macro source effects require complete source declaration coverage") if @index.inventory.coverage_state.partial? && @index.inventory.unknowns.empty?

      origins = @origins.origins
      return ProjectNativeMacroEffectRefusal.new("macro source effects do not cover every HIR source unit") unless origins.size == @bridge.hir_snapshot.parse_keys.size
      origins.each do |origin|
        return ProjectNativeMacroEffectRefusal.new("macro source effects encountered a foreign source origin") unless @origins.owns?(origin)
        return ProjectNativeMacroEffectRefusal.new("macro source effects encountered a different HIR tree") unless @bridge.hir_snapshot.tree_for(origin.unit_key).same?(origin.tree)
      end
      nil
    rescue ArgumentError | IndexError
      ProjectNativeMacroEffectRefusal.new("macro source effects could not validate project ownership")
    end

    private def build_source_def_index : Nil
      events = @index.inventory.events
      nominal = @index.sources.nominal_index
      events.each do |event|
        next unless event.declaration_kind.method?
        if owner = event.lexical_owner
          slot = nominal.slot_for_namespace(event.lexical_owner_namespace)
          next unless slot
          metaclass = event.receiver_category.explicit_self?
          next unless metaclass || event.receiver_category.implicit_self?
          add_source_def(slot.not_nil!.id, metaclass, event.name)
          if core_receiver = pinned_core_receiver_for(slot.not_nil!, metaclass)
            add_source_core_def(core_receiver.not_nil!, event.name)
          end
          @owner_handles_by_slot[slot.not_nil!.id] ||= owner
        elsif event.receiver_category.explicit_self? && (receiver = event.receiver)
          receiver_node = @index.sources.resolve(receiver.not_nil!)
          next unless receiver_node.kind.path?
          case resolution = @index.sources.nominal_path(receiver.not_nil!.source_ref)
          when ProjectHirNominalPathFound
            slot = resolution.source_result.slot
            add_source_def(slot.id, true, event.name)
            if core_receiver = pinned_core_receiver_for(slot, true)
              add_source_core_def(core_receiver.not_nil!, event.name)
            end
            @owner_handles_by_slot[slot.id] ||= canonical_owner_handle(slot)
          else
            # Unresolved source-owned receiver methods are a lookup barrier,
            # not evidence that an unrelated scope has no ordinary Def.
          end
        elsif event.callable_owner_category.root? && event.receiver_category.none?
          unit_key = event.source_ref.unit_key
          if names = @root_file_def_names_by_unit[unit_key]?
            names << event.name unless names.includes?(event.name)
          else
            @root_file_def_names_by_unit[unit_key] = [event.name]
          end
        end
      end
    end

    private def add_source_def(slot_id : Int64, metaclass : Bool, name : String) : Nil
      key = {slot_id, metaclass}
      if names = @source_def_names_by_owner[key]?
        names << name unless names.includes?(name)
      else
        @source_def_names_by_owner[key] = [name]
      end
    end

    private def add_source_core_def(receiver : PinnedCrystalMacroLookupReceiver, name : String) : Nil
      if names = @source_core_def_names[receiver]?
        names << name unless names.includes?(name)
      else
        @source_core_def_names[receiver] = [name]
      end
    end

    private def append_core_lookup(
      receiver : PinnedCrystalMacroLookupReceiver,
      steps : Array(ProjectNativeMacroLookupStep),
    ) : Nil
      steps << ProjectNativeMacroPinnedLookupStep.new(receiver)
      names = @source_core_def_names[receiver]?.try(&.uniq) || [] of String
      steps << ProjectNativeMacroSourceLookupStep.new([] of String, names, true) unless names.empty?
    end

    private def append_default_class_parent_lookup(
      metaclass : Bool,
      steps : Array(ProjectNativeMacroLookupStep),
    ) : Nil
      if metaclass
        append_core_lookup(PinnedCrystalMacroLookupReceiver::ReferenceMetaclass, steps)
        append_core_lookup(PinnedCrystalMacroLookupReceiver::ObjectMetaclass, steps)
      else
        append_core_lookup(PinnedCrystalMacroLookupReceiver::ReferenceInstance, steps)
        append_core_lookup(PinnedCrystalMacroLookupReceiver::ObjectInstance, steps)
      end
    end

    private def build_context(
      site : ProjectDeclarationCallSite,
      origin : ProjectSourceOrigin,
      walker : ProjectNativeMacroSourceTreeWalker,
    ) : ProjectNativeMacroCallContext?
      return nil unless @index.owns_call_site?(site)
      call_handle = site.call
      source_ref = @bridge.to_native(call_handle)
      return nil unless source_ref.unit_key == origin.unit_key && source_ref.source_revision.same?(origin.revision)
      resolved = @origins.resolve(source_ref)
      return nil unless resolved.origin.same?(origin)
      call = resolved.node
      return nil unless call.kind.call? && origin.tree.resolve(source_ref.node_ref).same?(call)
      shape = walker.parsed_call_shape(call, site.invocation_kind.call_with_block?) ||
              walker.unknown_call_shape(call, site.invocation_kind.call_with_block?)

      steps = [] of ProjectNativeMacroLookupStep
      receiver_owner = nil.as(ProjectHirNodeHandle?)
      if !shape.not_nil!.macro_eligible
        steps << ProjectNativeMacroNoMacroLookupStep.new
      elsif !shape.not_nil!.complete
        steps << ProjectNativeMacroUnresolvedParentLookupStep.new("call arguments are outside the pinned macro applicability profile")
      elsif shape.not_nil!.receiver_form.path?
        owner = source_path_owner(origin, shape.not_nil!.receiver_ref, site.lexical_owner_namespace)
        case owner
        when ProjectNativeMacroResolvedSourceOwner
          receiver_owner = owner.handle
          if pinned_receiver = owner.pinned_receiver
            append_core_lookup(pinned_receiver, steps)
          end
          steps.concat(source_owner_steps(owner.slot, true))
          if owner.pinned_receiver.try(&.reference_metaclass?)
            append_core_lookup(PinnedCrystalMacroLookupReceiver::ObjectMetaclass, steps)
          elsif owner.pinned_receiver.nil? && owner.slot.kind.class?
            append_default_class_parent_lookup(true, steps)
          elsif owner.pinned_receiver.try(&.object_metaclass?)
            # Object is the root of this modeled class lookup chain.
          else
            steps << ProjectNativeMacroUnresolvedParentLookupStep.new("explicit nominal receiver parent lookup is not source-closed")
          end
        when ProjectNativeMacroResolvedPinnedOwner
          append_core_lookup(owner.receiver, steps)
          if owner.receiver.reference_metaclass?
            append_core_lookup(PinnedCrystalMacroLookupReceiver::ObjectMetaclass, steps)
          end
        when ProjectNativeMacroOwnerUnknown
          steps << ProjectNativeMacroUnresolvedParentLookupStep.new(owner.reason)
        else
          steps << ProjectNativeMacroUnresolvedParentLookupStep.new("explicit Path receiver owner is unknown")
        end
      else
        append_implicit_lookup_steps(site, origin.unit_key, steps)
      end

      walker.add_block_applicability_barrier(steps, shape.not_nil!)
      return nil if steps.empty?

      ProjectNativeMacroCallContext.new(
        site,
        call_handle,
        origin.tree,
        call,
        origin.unit_key,
        shape.not_nil!.name,
        shape.not_nil!.positional_count,
        shape.not_nil!.named_external_names,
        shape.not_nil!.has_block,
        shape.not_nil!.receiver_form,
        receiver_owner,
        steps,
      )
    rescue ArgumentError | IndexError | OverflowError
      nil
    end

    private def append_implicit_lookup_steps(
      site : ProjectDeclarationCallSite,
      source_unit_key : SourceUnitKey,
      steps : Array(ProjectNativeMacroLookupStep),
    ) : Nil
      if callable = site.enclosing_callable
        event = @index.inventory.events.find { |candidate| candidate.source_ref == callable.not_nil!.source_ref }
        return steps << ProjectNativeMacroUnresolvedParentLookupStep.new("enclosing callable scope is not inventoried") unless event
        if event.not_nil!.callable_owner_category.nominal?
          lexical_owner = event.not_nil!.lexical_owner
          return steps << ProjectNativeMacroUnresolvedParentLookupStep.new("nominal callable owner is unavailable") unless lexical_owner
          slot = @index.sources.nominal_index.slot_for_namespace(event.not_nil!.lexical_owner_namespace)
          return steps << ProjectNativeMacroUnresolvedParentLookupStep.new("nominal callable owner is unresolved") unless slot
          metaclass = event.not_nil!.receiver_category.explicit_self?
          core_receiver = pinned_core_receiver_for(slot.not_nil!, metaclass)
          if core_receiver
            append_core_lookup(core_receiver.not_nil!, steps)
          end
          steps.concat(source_owner_steps(slot.not_nil!, metaclass))
          if core_receiver.try(&.reference_metaclass?)
            append_core_lookup(PinnedCrystalMacroLookupReceiver::ObjectMetaclass, steps)
          elsif core_receiver.try(&.reference_instance?)
            append_core_lookup(PinnedCrystalMacroLookupReceiver::ObjectInstance, steps)
          elsif core_receiver.nil? && slot.not_nil!.kind.class?
            append_default_class_parent_lookup(metaclass, steps)
          elsif core_receiver.try(&.object_metaclass?) || core_receiver.try(&.object_instance?)
            # Object is the root of this modeled class lookup chain.
          elsif slot.not_nil!.kind.module?
            append_core_lookup(PinnedCrystalMacroLookupReceiver::ObjectInstance, steps)
          else
            steps << ProjectNativeMacroUnresolvedParentLookupStep.new("nominal callable parent lookup is not source-closed")
          end
          # Crystal's implicit/free macro lookup resumes at Program and then
          # the source file's FileModule after the current owner's own Def set.
          steps << ProjectNativeMacroPinnedLookupStep.new(PinnedCrystalMacroLookupReceiver::Program)
          steps << ProjectNativeMacroSourceLookupStep.new([] of String, root_file_def_names(source_unit_key), true)
        else
          steps << ProjectNativeMacroPinnedLookupStep.new(PinnedCrystalMacroLookupReceiver::Program)
          steps << ProjectNativeMacroSourceLookupStep.new([] of String, root_file_def_names(source_unit_key), true)
        end
      elsif site.lexical_owner
        # Calls directly in nominal bodies are rejected by aggregate capture;
        # retain a conservative context in case a caller reaches one anyway.
        slot = @index.sources.nominal_index.slot_for_namespace(site.lexical_owner_namespace)
        if slot
          steps.concat(source_owner_steps(slot.not_nil!, true))
          if slot.not_nil!.kind.class?
            append_default_class_parent_lookup(true, steps)
          else
            steps << ProjectNativeMacroUnresolvedParentLookupStep.new("nominal declaration scope parent is not source-closed")
          end
        else
          steps << ProjectNativeMacroUnresolvedParentLookupStep.new("nominal declaration scope owner is unresolved")
        end
      else
        # The compiler's Program macros are consulted before a top-level
        # FileModule Def can stop lookup, preserving record()/debugger() order.
        steps << ProjectNativeMacroPinnedLookupStep.new(PinnedCrystalMacroLookupReceiver::Program)
        steps << ProjectNativeMacroSourceLookupStep.new([] of String, root_file_def_names(source_unit_key), true)
      end
      nil
    end

    private def root_file_def_names(source_unit_key : SourceUnitKey) : Array(String)
      @root_file_def_names_by_unit[source_unit_key]?.try(&.dup) || [] of String
    end

    private def source_owner_steps(slot : ProjectNominalSlotView, metaclass : Bool) : Array(ProjectNativeMacroLookupStep)
      names = @source_def_names_by_owner[{slot.id, metaclass}]? || [] of String
      [ProjectNativeMacroSourceLookupStep.new([] of String, names, true)] of ProjectNativeMacroLookupStep
    end

    private def source_path_owner(
      origin : ProjectSourceOrigin,
      path_ref : NodeRef?,
      lexical_namespace : ProjectNominalNamespaceRef,
    ) : ProjectNativeMacroPathOwner
      return ProjectNativeMacroOwnerUnknown.new("Path receiver is absent") unless path_ref
      path_handle = @bridge.to_hir(origin.ref(path_ref.not_nil!))
      path_node = @bridge.hir_snapshot.resolve(path_handle)
      return ProjectNativeMacroOwnerUnknown.new("receiver is not a canonical Path") unless path_node.kind.path?
      root_namespace = @bridge.hir_snapshot.nominal_index.root_namespace_ref
      result = if lexical_namespace.id == root_namespace.id
                 @bridge.hir_snapshot.nominal_path(path_handle.source_ref)
               else
                 @bridge.hir_snapshot.nominal_index.query_lexical_nominal_path(
                   path_handle.source_ref,
                   lexical_namespace
                 )
               end
      case result
      when ProjectHirNominalPathFound
        slot = result.source_result.slot
        owner_handle = @owner_handles_by_slot[slot.id]? || canonical_owner_handle(slot)
        ProjectNativeMacroResolvedSourceOwner.new(slot, owner_handle, pinned_core_metaclass_for(slot))
      when ProjectHirNominalPathAbsent
        segments = path_node.children.map do |ref|
          segment = @bridge.hir_snapshot.resolve(@bridge.hir_snapshot.handle(origin.unit_key, origin.tree, ref))
          segment.name || ""
        end
        if segments.size == 1 && segments.first == "Object"
          ProjectNativeMacroResolvedPinnedOwner.new(PinnedCrystalMacroLookupReceiver::ObjectMetaclass)
        elsif segments.size == 1 && segments.first == "Reference"
          ProjectNativeMacroResolvedPinnedOwner.new(PinnedCrystalMacroLookupReceiver::ReferenceMetaclass)
        else
          ProjectNativeMacroOwnerUnknown.new("Path receiver is absent from the captured project").as(ProjectNativeMacroPathOwner)
        end
      when ProjectNominalPathFound
        slot = result.slot
        owner_handle = @owner_handles_by_slot[slot.id]? || canonical_owner_handle(slot)
        ProjectNativeMacroResolvedSourceOwner.new(slot, owner_handle, pinned_core_metaclass_for(slot))
      when ProjectNominalPathAbsentWithinCapturedProjectInventory
        segments = path_node.children.map do |ref|
          segment = @bridge.hir_snapshot.resolve(@bridge.hir_snapshot.handle(origin.unit_key, origin.tree, ref))
          segment.name || ""
        end
        if segments == ["Object"] && lexical_namespace.id == root_namespace.id
          ProjectNativeMacroResolvedPinnedOwner.new(PinnedCrystalMacroLookupReceiver::ObjectMetaclass)
        elsif segments == ["Reference"] && lexical_namespace.id == root_namespace.id
          ProjectNativeMacroResolvedPinnedOwner.new(PinnedCrystalMacroLookupReceiver::ReferenceMetaclass)
        else
          ProjectNativeMacroOwnerUnknown.new("Path receiver is absent from the captured project").as(ProjectNativeMacroPathOwner)
        end
      when ProjectNominalPathUnknown
        ProjectNativeMacroOwnerUnknown.new("Path receiver has unresolved nominal lookup").as(ProjectNativeMacroPathOwner)
      when ProjectNominalPathInvalidReference
        ProjectNativeMacroOwnerUnknown.new("Path receiver could not be authenticated").as(ProjectNativeMacroPathOwner)
      when ProjectHirNominalPathUnknown
        ProjectNativeMacroOwnerUnknown.new("Path receiver has unresolved nominal lookup").as(ProjectNativeMacroPathOwner)
      else
        ProjectNativeMacroOwnerUnknown.new("Path receiver could not be authenticated").as(ProjectNativeMacroPathOwner)
      end
    rescue ArgumentError | IndexError
      ProjectNativeMacroOwnerUnknown.new("Path receiver could not be authenticated")
    end

    private def pinned_core_metaclass_for(slot : ProjectNominalSlotView) : PinnedCrystalMacroLookupReceiver?
      root = @bridge.hir_snapshot.nominal_index.root_namespace_ref
      return nil unless slot.parent_slot_id == root.id
      case slot.name
      when "Object"
        PinnedCrystalMacroLookupReceiver::ObjectMetaclass
      when "Reference"
        PinnedCrystalMacroLookupReceiver::ReferenceMetaclass
      else
        nil
      end
    end

    private def pinned_core_receiver_for(slot : ProjectNominalSlotView, metaclass : Bool) : PinnedCrystalMacroLookupReceiver?
      root = @bridge.hir_snapshot.nominal_index.root_namespace_ref
      return nil unless slot.parent_slot_id == root.id
      case slot.name
      when "Object"
        metaclass ? PinnedCrystalMacroLookupReceiver::ObjectMetaclass : PinnedCrystalMacroLookupReceiver::ObjectInstance
      when "Reference"
        metaclass ? PinnedCrystalMacroLookupReceiver::ReferenceMetaclass : PinnedCrystalMacroLookupReceiver::ReferenceInstance
      else
        nil
      end
    end

    private def canonical_owner_handle(slot : ProjectNominalSlotView) : ProjectHirNodeHandle
      slot.contributions.each do |contribution|
        event = @index.inventory.events.find do |candidate|
          candidate.source_ref == contribution.declaration_ref &&
            (candidate.declaration_kind.class? || candidate.declaration_kind.module? || candidate.declaration_kind.enum?)
        end
        return event.not_nil!.declaration if event
      end
      contribution = slot.contributions.first? || raise ArgumentError.new("canonical nominal receiver has no source contribution")
      @index.sources.handle(contribution.declaration_ref)
    end
  end

  private abstract class ProjectNativeMacroPathOwner
  end

  private class ProjectNativeMacroResolvedSourceOwner < ProjectNativeMacroPathOwner
    getter slot : ProjectNominalSlotView
    getter handle : ProjectHirNodeHandle
    getter pinned_receiver : PinnedCrystalMacroLookupReceiver?

    def initialize(@slot : ProjectNominalSlotView, @handle : ProjectHirNodeHandle, @pinned_receiver : PinnedCrystalMacroLookupReceiver?)
    end
  end

  private class ProjectNativeMacroResolvedPinnedOwner < ProjectNativeMacroPathOwner
    getter receiver : PinnedCrystalMacroLookupReceiver

    def initialize(@receiver : PinnedCrystalMacroLookupReceiver)
    end
  end

  private class ProjectNativeMacroOwnerUnknown < ProjectNativeMacroPathOwner
    getter reason : String

    def initialize(@reason : String)
    end
  end

  private class ProjectNativeMacroRevisionCollector
    @revision : SourceRevision
    @tree : SyntaxTree

    def initialize(@revision : SourceRevision, @tree : SyntaxTree)
    end

    def capture : ProjectNativeMacroRevisionEffects
      return ProjectNativeMacroRevisionEffects.new(
        @revision,
        @tree,
        ProjectNativeMacroEffectRefusal.new("revision/tree identity is invalid"),
        {} of NodeRef => ProjectNativeMacroCallContext,
      ) unless @revision.class == SourceRevision && @tree.class == SyntaxTree && @tree.revision.same?(@revision)

      walker = ProjectNativeMacroSourceTreeWalker.new(@tree)
      refusal = walker.aggregate_revision_refusal
      contexts = {} of NodeRef => ProjectNativeMacroCallContext
      @tree.nodes.each do |call|
        next unless call.kind.call?
        has_block = false
        if parent = walker.parent_ref(call.ref)
          has_block = @tree.resolve(parent.not_nil!).kind.call_with_block?
        end
        shape = walker.parsed_call_shape(call, has_block) || walker.unknown_call_shape(call, has_block)
        steps = revision_lookup_steps(walker, call, shape.not_nil!)
        walker.add_block_applicability_barrier(steps, shape.not_nil!)
        contexts[call.ref] = ProjectNativeMacroCallContext.new(
          nil,
          nil,
          @tree,
          call,
          @revision.unit,
          shape.not_nil!.name,
          shape.not_nil!.positional_count,
          shape.not_nil!.named_external_names,
          shape.not_nil!.has_block,
          shape.not_nil!.receiver_form,
          nil,
          steps,
        )
      end
      ProjectNativeMacroRevisionEffects.new(@revision, @tree, refusal, contexts)
    rescue ArgumentError | IndexError | OverflowError
      ProjectNativeMacroRevisionEffects.new(
        @revision,
        @tree,
        ProjectNativeMacroEffectRefusal.new("native revision macro-effect traversal is incomplete"),
        {} of NodeRef => ProjectNativeMacroCallContext,
      )
    end

    private def revision_lookup_steps(
      walker : ProjectNativeMacroSourceTreeWalker,
      call : SyntaxNode,
      shape : ProjectNativeMacroParsedCallShape,
    ) : Array(ProjectNativeMacroLookupStep)
      steps = [] of ProjectNativeMacroLookupStep
      unless shape.macro_eligible
        steps << ProjectNativeMacroNoMacroLookupStep.new
        return steps
      end
      unless shape.complete
        steps << ProjectNativeMacroUnresolvedParentLookupStep.new("call arguments are outside the pinned macro applicability profile")
        return steps
      end

      if shape.receiver_form.path?
        owner_refs = shape.receiver_ref.try { |ref| walker.class_defs_for_path(ref) }
        if owner_refs
          owner_ref = owner_refs.not_nil!.first
          if pinned_receiver = walker.pinned_core_metaclass_for(owner_ref)
            walker.append_core_lookup(pinned_receiver, steps)
            if pinned_receiver.reference_metaclass?
              walker.append_core_lookup(PinnedCrystalMacroLookupReceiver::ObjectMetaclass, steps)
            end
          else
            steps << ProjectNativeMacroSourceLookupStep.new([] of String, walker.nominal_def_names(owner_ref, true), true)
            unless walker.append_default_class_parent_lookup(owner_ref, true, steps)
              steps << ProjectNativeMacroUnresolvedParentLookupStep.new("revision nominal receiver parent lookup is not source-closed")
            end
          end
        else
          segments = shape.receiver_ref.try { |ref| path_segment_names(ref) } || [] of String
          if segments == ["Object"]
            steps << ProjectNativeMacroPinnedLookupStep.new(PinnedCrystalMacroLookupReceiver::ObjectMetaclass)
          elsif segments == ["Reference"]
            steps << ProjectNativeMacroPinnedLookupStep.new(PinnedCrystalMacroLookupReceiver::ReferenceMetaclass)
            steps << ProjectNativeMacroPinnedLookupStep.new(PinnedCrystalMacroLookupReceiver::ObjectMetaclass)
          else
            steps << ProjectNativeMacroUnresolvedParentLookupStep.new("revision Path receiver has no canonical source owner")
          end
        end
        return steps
      end

      if walker.callable_ancestor?(call.ref)
        if owner_ref = walker.nominal_owner_for_call(call.ref)
          metaclass = enclosing_method_metaclass(walker, call.ref)
          core_receiver = walker.pinned_core_receiver_for(owner_ref.not_nil!, metaclass)
          if core_receiver
            walker.append_core_lookup(core_receiver.not_nil!, steps)
          end
          if core_receiver.nil?
            steps << ProjectNativeMacroSourceLookupStep.new([] of String, walker.nominal_def_names(owner_ref.not_nil!, metaclass), true)
          end
          if core_receiver.try(&.reference_metaclass?)
            walker.append_core_lookup(PinnedCrystalMacroLookupReceiver::ObjectMetaclass, steps)
          elsif core_receiver.try(&.reference_instance?)
            walker.append_core_lookup(PinnedCrystalMacroLookupReceiver::ObjectInstance, steps)
          elsif core_receiver.nil?
            unless walker.append_default_class_parent_lookup(owner_ref.not_nil!, metaclass, steps)
              steps << ProjectNativeMacroUnresolvedParentLookupStep.new("revision nominal callable parent lookup is not source-closed")
            end
          elsif core_receiver.try(&.object_metaclass?) || core_receiver.try(&.object_instance?)
            # Object is the root of this modeled class lookup chain.
          end
          steps << ProjectNativeMacroPinnedLookupStep.new(PinnedCrystalMacroLookupReceiver::Program)
          steps << ProjectNativeMacroSourceLookupStep.new([] of String, walker.root_def_names, true)
        else
          steps << ProjectNativeMacroPinnedLookupStep.new(PinnedCrystalMacroLookupReceiver::Program)
          steps << ProjectNativeMacroSourceLookupStep.new([] of String, walker.root_def_names, true)
        end
      else
        steps << ProjectNativeMacroPinnedLookupStep.new(PinnedCrystalMacroLookupReceiver::Program)
        steps << ProjectNativeMacroSourceLookupStep.new([] of String, walker.root_def_names, true)
      end
      steps
    end

    private def enclosing_method_metaclass(walker : ProjectNativeMacroSourceTreeWalker, ref : NodeRef) : Bool
      ancestor = walker.parent_ref(ref)
      while ancestor
        node = @tree.resolve(ancestor.not_nil!)
        if node.kind.method_def?
          return node.children.first?.try { |child_ref| @tree.resolve(child_ref).kind.method_self_receiver? } || false
        end
        return false if node.kind.function_def?
        ancestor = walker.parent_ref(ancestor.not_nil!)
      end
      false
    end

    private def path_segment_names(ref : NodeRef) : Array(String)
      node = @tree.resolve(ref)
      return [] of String unless node.kind.path?
      node.children.map { |child_ref| @tree.resolve(child_ref).name || "" }
    rescue ArgumentError | IndexError
      [] of String
    end
  end
end
