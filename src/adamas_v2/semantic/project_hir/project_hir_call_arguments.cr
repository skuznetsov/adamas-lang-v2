require "./project_hir_local_types"

module AdamasV2
  # The caller supplies the checked type of one source expression.
  struct ProjectHirArgumentTypeFact
    getter argument : ProjectHirNodeHandle
    getter type_key : ProjectHirTypeKey

    def initialize(@argument : ProjectHirNodeHandle, @type_key : ProjectHirTypeKey)
    end
  end

  class ProjectHirFormalPending < ProjectHirFormalApplicability
    getter call_site : ProjectDeclarationCallSite
    getter candidate_declaration_ref : ProjectNominalNodeRef
    @missing_arguments : Array(ProjectHirNodeHandle)

    def initialize(
      @call_site : ProjectDeclarationCallSite,
      @candidate_declaration_ref : ProjectNominalNodeRef,
      missing_arguments : Array(ProjectHirNodeHandle),
    )
      @missing_arguments = missing_arguments.dup
    end

    def missing_arguments : Array(ProjectHirNodeHandle)
      @missing_arguments.dup
    end
  end

  # Authenticate the positional slots of a checked call site. Type equality
  # and formal binding are handled by the unifier.
  module ProjectHirCallArguments
    def self.checked_positionals(
      site : ProjectDeclarationCallSite,
      sources : ProjectHirSourceSnapshot,
    ) : Array(ProjectHirNodeHandle)?
      call_ref = site.call.source_ref
      child_refs = sources.resolve(site.call).children
      arguments = site.call_children
      return nil unless child_refs.size == arguments.size

      child_refs.each_with_index do |child_ref, position|
        argument = arguments[position]
        expected_ref = ProjectNominalNodeRef.new(call_ref.unit_key, call_ref.source_revision, call_ref.arena_id, child_ref)
        return nil unless argument.source_ref == expected_ref
        kind = sources.resolve(argument).kind
        return nil if kind.named_argument? || kind.block_argument? || ExpressionGrammar.call_argument_wrapper_kind?(kind)
      end
      arguments
    end

    # Empty slots are pending. A nil result rejects the entire input.
    def self.ordered_types(
      arguments : Array(ProjectHirNodeHandle),
      facts : Array(ProjectHirArgumentTypeFact),
      sources : ProjectHirSourceSnapshot,
      local_types : ProjectHirLocalTypes?,
    ) : Array(ProjectHirTypeKey?)?
      return nil if facts.size > arguments.size

      positions = {} of ProjectNominalNodeRef => Int32
      arguments.each_with_index { |argument, position| positions[argument.source_ref] = position }
      keys = Array(ProjectHirTypeKey?).new(arguments.size, nil)
      facts.each do |fact|
        position = positions[fact.argument.source_ref]?
        return nil unless position && keys[position].nil?
        sources.resolve(fact.argument)

        return nil unless valid_type?(fact.type_key, local_types)
        keys[position] = fact.type_key
      end
      keys
    rescue ArgumentError | IndexError
      nil
    end

    private def self.valid_type?(key : ProjectHirTypeKey, local_types : ProjectHirLocalTypes?) : Bool
      return local_types.valid?(key) if local_types
      key.class == ProjectHirPrimitiveTypeKey &&
        key.as(ProjectHirPrimitiveTypeKey).kind.in?(ProjectHirPrimitiveType::Int32, ProjectHirPrimitiveType::Bool)
    end
  end
end
