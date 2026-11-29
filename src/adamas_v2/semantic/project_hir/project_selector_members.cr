require "./project_selector_types"
require "./project_selector_prelude"
require "../owner_context_profile"

module AdamasV2
  # Resolves source-authored signatures against the same nominal snapshot
  # that owns the union. The selector sees instance names before visibility
  # and overload resolution, as in the shared Crystal predicate.
  private class ProjectSelectorMembers
    @declarations = {} of Tuple(Int64, String) => Array(ProjectDeclarationEvent)
    @structs = {} of Int64 => ProjectNominalSlotView

    def initialize(
      @sources : ProjectHirSourceSnapshot,
      @unit : SourceUnitKey,
      @tree : SyntaxTree,
      @primitives : ProjectHirPrimitiveAuthority,
      events : Array(ProjectDeclarationEvent),
    )
      nominal = @sources.nominal_index
      events.each do |event|
        next unless event.declaration_kind.struct?
        slot = nominal.slot_for_declaration(event.source_ref)
        next unless slot && slot.kind.struct? && !slot.is_abstract && slot.contribution_count == 1
        next unless slot.parent_slot_id == nominal.root_namespace_ref.id
        declaration = @sources.resolve(event.declaration)
        # An explicit superclass or a generic header adds a third child.
        next unless declaration.children.size == 2 && @tree.resolve(declaration.children.last).kind.nominal_body?
        @structs[slot.id] = slot
      end

      events.each do |event|
        next unless event.declaration_kind.method? && event.receiver_category.implicit_self?
        owner = event.lexical_owner_namespace.id
        next unless @structs.has_key?(owner)
        (@declarations[{owner, event.name}] ||= [] of ProjectDeclarationEvent) << event
      end
    end

    def self.affected_by_core_reopen?(sources : ProjectHirSourceSnapshot, events : Array(ProjectDeclarationEvent)) : Bool
      index = sources.nominal_index
      events.any? do |event|
        next false unless event.declaration_kind.in?(
                            ProjectDeclarationKind::Class,
                            ProjectDeclarationKind::Struct,
                            ProjectDeclarationKind::Module,
                            ProjectDeclarationKind::Enum,
                          )
        slot = index.slot_for_declaration(event.source_ref)
        !slot || (slot.parent_slot_id == index.root_namespace_ref.id && OwnerContextProfile.collides_with_root?(slot.name))
      end
    end

    def handle(node : SyntaxNode) : ProjectHirNodeHandle
      @sources.handle(@unit, @tree, node.ref)
    end

    def children(node : SyntaxNode) : Array(SyntaxNode)
      node.children.map { |ref| @tree.resolve(ref) }
    end

    def signature(node : SyntaxNode, parameter_kind : SyntaxNodeKind) : Tuple(Array(SyntaxNode), SyntaxNode)?
      parts = children(node)
      result = parts.pop?
      return unless result && (result.kind.path? || result.kind.union_type?)
      return unless parts.all? { |param| param.kind == parameter_kind && param.name && param.children.size == 1 && param.external_parameter_name.nil? }
      {parts, result}
    end

    def resolve_annotation(node : SyntaxNode, *, absolute : Bool = false) : ProjectSelectorValue?
      primitive = @primitives.resolve_type_annotation(handle(node))
      if primitive.is_a?(ProjectHirPrimitiveKnown)
        @primitives.assert_issued_current!(primitive.evidence)
        return primitive.evidence.primitive_type
      end

      arms = node.kind.union_type? ? children(node) : [node]
      slots = arms.compact_map do |arm|
        next unless arm.kind.path? && arm.children.size == 1
        next if absolute && !arm.path_is_absolute
        found = @sources.nominal_path(handle(arm).source_ref)
        next unless found.is_a?(ProjectHirNominalPathFound)
        @structs[found.source_result.slot.id]?
      end
      return if slots.empty? || slots.size != arms.size
      slots.uniq(&.id)
    end

    def literal(node : SyntaxNode) : ProjectHirPrimitiveEvidence?
      result = @primitives.resolve_literal(handle(node))
      return unless result.is_a?(ProjectHirPrimitiveKnown)
      @primitives.assert_issued_current!(result.evidence)
      result.evidence
    end

    def selector_present?(owner : ProjectNominalSlotView, name : String) : Bool
      @declarations.has_key?({owner.id, name})
    end

    def call_type(owner : ProjectNominalSlotView, name : String, actual : Array(ProjectHirPrimitiveType)) : ProjectSelectorValue?
      candidates = @declarations[{owner.id, name}]?
      return unless candidates

      matching = [] of Tuple(ProjectDeclarationEvent, SyntaxNode)
      candidates.each do |event|
        header = event.signature
        return unless header && event.callable_forall_list.nil?
        layout = signature(@sources.resolve(header), SyntaxNodeKind::MethodParameter)
        return unless layout
        parameters, result = layout
        formal = parameters.map do |parameter|
          resolve_annotation(children(parameter).first, absolute: true).as?(ProjectHirPrimitiveType)
        end
        # An unmodeled overload may compete with a supported one.
        return if formal.any?(&.nil?)
        matching << {event, result} if formal == actual
      end
      return unless matching.size == 1
      selected, result = matching.first
      return unless selected.visibility.public?
      resolve_annotation(result, absolute: true)
    end
  end
end
