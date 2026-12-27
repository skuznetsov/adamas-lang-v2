require "./project_scalar_lowering"
require "./scalar_emission_plan"
require "./project_nominal_static_method_emission_validator"

module AdamasV2
  # Backend-only dense transport for the sparse, project-owned FunctionRefs.
  # Source names and unit paths never become backend authority.
  class ProjectScalarEmissionPlan
    getter program : ProjectScalarProgram
    getter pending : ScalarPendingPlan?

    @program : ProjectScalarProgram
    @entries : Array(ScalarEmissionEntry)
    @entries_by_reference : Hash(FunctionRef, ScalarEmissionEntry)
    @entries_by_nominal_reference : Hash(NominalStaticMethodRef, ScalarEmissionEntry)
    @nominal_methods : ProjectNominalStaticMethodInventory?
    @function_count : Int32

    private def initialize(
      @program : ProjectScalarProgram,
      @pending : ScalarPendingPlan?,
      entries : Array(ScalarEmissionEntry),
      budget : ScalarCompileBudget,
    )
      @entries = entries.dup
      @entries_by_reference = {} of FunctionRef => ScalarEmissionEntry
      @entries_by_nominal_reference = {} of NominalStaticMethodRef => ScalarEmissionEntry
      @nominal_methods = @program.nominal_method_inventory?
      @function_count = 0
      nominal_lane_started = false
      @entries.each do |entry|
        unless entry.class == ScalarEmissionEntry
          raise ArgumentError.new("project emission entries require exact immutable callables")
        end
        expected_slot = @entries_by_reference.size + @entries_by_nominal_reference.size
        unless entry.transport_slot == expected_slot
          raise ArgumentError.new("project callable transport slots must be dense and ordered")
        end

        case reference = entry.reference
        when FunctionRef
          unless !nominal_lane_started && reference.class == FunctionRef && reference.owner.class == FunctionProgramOwner
            raise ArgumentError.new("project function entries require exact function references before method entries")
          end
          raise ArgumentError.new("duplicate project emission reference") if @entries_by_reference.has_key?(reference)
          @entries_by_reference[reference] = entry
          @function_count += 1
        when NominalStaticMethodRef
          nominal_lane_started = true
          unless reference.class == NominalStaticMethodRef
            raise ArgumentError.new("project method entries require exact nominal method references")
          end
          methods = @nominal_methods || raise ArgumentError.new("project method entry has no bound nominal inventory")
          canonical = methods.resolve_method!(reference, budget)
          record = canonical.method_record
          unless entry.parameter_count == record.parameter_count
            raise ArgumentError.new("project method emission parameter count differs from its source-authenticated record")
          end
          if record.parameter_count > 0
            budget.consume!(record.definition_span, record.parameter_count * 2)
          end
          entry_parameter_types = entry.parameter_types
          canonical_parameter_types = record.parameter_types
          unless entry.body.same?(canonical.method_record.body) &&
                 entry.result_type == record.result_type && entry_parameter_types == canonical_parameter_types
            raise ArgumentError.new("project method emission entry differs from its source-authenticated record")
          end
          raise ArgumentError.new("duplicate project nominal emission reference") if @entries_by_nominal_reference.has_key?(reference)
          @entries_by_nominal_reference[reference] = entry
        else
          raise ArgumentError.new("project emission entries contain an unsupported reference lane")
        end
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
      if program.nominal_method_inventory?
        # Authenticate nested main-tree refs before the generic validator
        # walks the IR. The direct nominal validator repeats this pass; both
        # charges intentionally use the same aggregate budget.
        ProjectNominalStaticMethodProgramValidator.preflight_main_references!(root, program.main, budget)
      end
      pending = ProjectScalarProgramValidator.validate!(
        origins,
        inventory,
        root,
        program.main,
        root_refs,
        bodies,
        budget,
        program.nominal_method_inventory?,
        program.export,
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
        result_matches = body.tree.result_type == result_type || body.tree.terminates?(body.tree.root)
        unless resolved_candidate.supported? && resolved_candidate.signature_fact.try(&.supported_shape) == true &&
               parameter_types.size == resolved_candidate.parameter_count && !result_type.no_value? &&
               body.candidate.same?(resolved_candidate) && body.origin.same?(resolved_candidate.origin) &&
               origins.owns?(body.origin) && body.tree.failure_type == resolved_candidate.failure_type && result_matches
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

      if methods = program.nominal_method_inventory?
        nominal_entries = ProjectNominalStaticMethodEmissionValidator.build_entries(
          program,
          methods,
          entries.size.to_i32,
          budget,
        )
        ordered_nominal_entries = [] of ScalarEmissionEntry
        nominal_entries.each do |reference, entry|
          unless reference.class == NominalStaticMethodRef && entry.class == ScalarEmissionEntry
            raise ArgumentError.new("project nominal emission builder returned an inexact entry")
          end
          # Authenticate before the reference enters any plan-owned Hash.
          methods.resolve_method!(reference, budget)
          ordered_nominal_entries << entry
        end
        ordered_nominal_entries.sort_by!(&.transport_slot)
        nominal_transport_base = entries.size
        ordered_nominal_entries.each_with_index do |entry, index|
          expected_slot = nominal_transport_base + index
          unless entry.transport_slot == expected_slot
            raise ArgumentError.new("project nominal method entries do not follow the emitted function lane densely")
          end
          entries << entry
        end
      end
      new(program, pending, entries, budget)
    end

    def bound_to?(program : ProjectScalarProgram) : Bool
      program.class == ProjectScalarProgram && @program.same?(program)
    end

    def uses_local_union? : Bool
      @entries.any?(&.body.uses_local_union?)
    end

    def callable_entries : Array(ScalarEmissionEntry)
      @entries.dup
    end

    def export_entry : ScalarEmissionEntry?
      if export = @program.export
        entry = resolve(ScalarCallTarget.new(export.reference))
        unless export.abi.matches?(entry.parameter_types, entry.result_type)
          raise ArgumentError.new("project scalar export differs from its validated C export callable entry")
        end
        entry
      end
    end

    def resolve(target : ScalarCallTarget) : ScalarEmissionEntry
      unless target.class == ScalarCallTarget
        raise ArgumentError.new("project emission target must be an exact immutable call target")
      end

      reference = target.reference
      case reference
      when FunctionRef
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
      when NominalStaticMethodRef
        unless reference.class == NominalStaticMethodRef
          raise ArgumentError.new("project emission target must use an exact nominal method reference")
        end
        methods = @nominal_methods || raise ArgumentError.new("project emission plan has no nominal method inventory")
        # resolve_method! authenticates owner and slot before the emission map
        # is consulted. The validator then rechecks the current source binding.
        methods.resolve_method!(reference, ScalarCompileBudget.new)
        ProjectNominalStaticMethodEmissionValidator.resolve(
          @program,
          methods,
          @entries_by_nominal_reference,
          @function_count,
          target,
        )
      else
        raise ArgumentError.new("project emission target has an unsupported reference lane")
      end
    end

    private def self.charge_count!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64) : Nil
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
      budget.consume!(span, count.to_i32)
    end
  end
end
