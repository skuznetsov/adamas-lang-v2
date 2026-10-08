require "./project_scalar_lowering"
require "./scalar_emission_plan"

module AdamasV2
  # Backend-only dense transport for the sparse, project-owned FunctionRefs.
  # Source names and unit paths never become backend authority.
  class ProjectScalarEmissionPlan
    getter program : ProjectScalarProgram

    @program : ProjectScalarProgram
    @entries : Array(ScalarEmissionEntry)
    @entries_by_reference : Hash(FunctionRef, ScalarEmissionEntry)

    private def initialize(@program : ProjectScalarProgram, entries : Array(ScalarEmissionEntry))
      @entries = entries.dup
      @entries_by_reference = {} of FunctionRef => ScalarEmissionEntry
      @entries.each do |entry|
        reference = entry.reference.as?(FunctionRef) || raise ArgumentError.new("project emission entries require function references")
        raise ArgumentError.new("duplicate project emission reference") if @entries_by_reference.has_key?(reference)
        @entries_by_reference[reference] = entry
      end
    end

    def self.build(program : ProjectScalarProgram) : ProjectScalarEmissionPlan
      unless program.class == ProjectScalarProgram
        raise ArgumentError.new("project emission requires an exact validated project program")
      end

      origins = program.source_origins
      inventory = program.inventory
      root = program.root_origin
      unless origins.class == ProjectSourceOrigins && inventory.class == ProjectFunctionInventory &&
             root.class == ProjectSourceOrigin && inventory.source_origins.same?(origins) &&
             root.same?(origins.root_origin) && origins.owns?(root)
        raise ArgumentError.new("project emission inputs differ from their exact sealed owner")
      end

      root_span = root.tree.resolve(root.tree.root).span
      budget = ScalarCompileBudget.new
      # Charge the largest possible copies before asking immutable B2 records
      # for their defensive views. Reachable bodies are a subset of inventory.
      charge_count!(budget, root_span, root.tree.node_count.to_i64)
      charge_count!(budget, root_span, inventory.candidate_count.to_i64 * 2_i64)

      root_refs = program.root_statement_refs
      bodies = program.reachable_bodies
      ProjectScalarProgramValidator.validate!(
        origins,
        inventory,
        root,
        program.main,
        root_refs,
        bodies,
        budget
      )

      candidates = inventory.candidates
      entries = [] of ScalarEmissionEntry
      candidates.each do |candidate|
        candidate.definition_span.validate_for!(candidate.origin.revision)
        charge_count!(budget, candidate.definition_span, candidate.parameter_count.to_i64)

        reference = candidate.reference
        unless reference.class == FunctionRef && reference.owner.class == FunctionProgramOwner
          raise ArgumentError.new("project emission requires an exact function reference and owner")
        end
        resolved_candidate = inventory.resolve(reference)
        next unless bodies.has_key?(reference)
        body = program.resolve(reference)

        parameter_types = resolved_candidate.parameter_types
        result_type = resolved_candidate.result_type || raise ArgumentError.new("project emission candidate has no result type")
        unless resolved_candidate.supported? && resolved_candidate.signature_fact.try(&.supported_shape) == true &&
               parameter_types.size == resolved_candidate.parameter_count && !result_type.no_value? &&
               body.candidate.same?(resolved_candidate) && body.origin.same?(resolved_candidate.origin) &&
               origins.owns?(body.origin) && body.tree.result_type == result_type
          raise ArgumentError.new("project emission candidate, body, and signature differ")
        end

        transport_slot = entries.size
        if transport_slot >= Int32::MAX
          raise ArgumentError.new("project emission transport slots exceed supported indexing")
        end
        symbol = "adamas_project_fn#{transport_slot}"
        entries << ScalarEmissionEntry.issue(
          reference,
          transport_slot.to_i32,
          symbol,
          body.tree,
          parameter_types,
          result_type,
        )
      end

      unless entries.size == bodies.size
        raise ArgumentError.new("project emission entries differ from the reachable body closure")
      end
      new(program, entries)
    end

    def bound_to?(program : ProjectScalarProgram) : Bool
      program.class == ProjectScalarProgram && @program.same?(program)
    end

    def callable_entries : Array(ScalarEmissionEntry)
      @entries.dup
    end

    def resolve(target : ScalarCallTarget) : ScalarEmissionEntry
      unless target.class == ScalarCallTarget
        raise ArgumentError.new("project emission target must be an exact immutable call target")
      end

      reference = target.reference.as?(FunctionRef) || raise ArgumentError.new("project emission target must use a function reference")
      unless reference.class == FunctionRef && reference.owner.class == FunctionProgramOwner
        raise ArgumentError.new("project emission target must use an exact function reference and owner")
      end

      # This checks the sparse inventory slot and owner before consulting the
      # dense transport map. The FunctionRef slot is never used as an entry index.
      candidate = @program.inventory.resolve(reference)
      body = @program.resolve(reference)
      entry = @entries_by_reference[reference]?
      unless entry && entry.reference.as?(FunctionRef) == reference &&
             entry.body.same?(body.tree) && entry.result_type == candidate.result_type &&
             entry.parameter_types == candidate.parameter_types
        raise ArgumentError.new("project call target differs from its validated emission entry")
      end
      entry.not_nil!
    end

    private def self.charge_count!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64) : Nil
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
      budget.consume!(span, count.to_i32)
    end
  end
end
