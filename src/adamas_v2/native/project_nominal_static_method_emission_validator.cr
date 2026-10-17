require "./project_scalar_program"
require "./project_nominal_static_method_inventory"
require "./project_nominal_static_method_program_validator"
require "./scalar_emission_plan"

module AdamasV2
  # Validates the separate project nominal-method transport lane. FunctionRef
  # slots remain owned by ProjectFunctionInventory; method refs are never
  # converted into function refs or used as backend array indices.
  class ProjectNominalStaticMethodEmissionValidator
    def self.build_entries(
      program : ProjectScalarProgram,
      methods : ProjectNominalStaticMethodInventory,
      free_function_entry_count : Int32,
      budget : ScalarCompileBudget,
    ) : Hash(NominalStaticMethodRef, ScalarEmissionEntry)
      validate_inputs!(program, methods, free_function_entry_count, budget)
      reachable = validated_reachable_methods(program, methods, budget)

      # The project program validator confirms the complete source-call closure
      # and its issued method map before entries receive backend ordinals.
      ProjectNominalStaticMethodProgramValidator.validate!(
        program.source_origins,
        program.inventory,
        methods,
        program.root_origin,
        program.main,
        program.reachable_nominal_methods(budget),
        budget,
      )

      function_bodies = program.reachable_bodies
      unless free_function_entry_count == function_bodies.size
        raise ArgumentError.new("nominal method transport offset must equal the emitted free-function entry count")
      end

      root_span = program.root_origin.tree.resolve(program.root_origin.tree.root).span
      charge_count!(budget, root_span, methods.entry_count.to_i64)
      charge_count!(budget, root_span, reachable.size.to_i64)

      entries = {} of NominalStaticMethodRef => ScalarEmissionEntry
      emitted_ordinal = 0_i64
      methods.entries.each do |entry|
        unless entry.class == ProjectNominalStaticMethodEntry
          raise ArgumentError.new("project nominal method inventory contains an inexact entry")
        end
        methods.authenticate_entry!(entry, budget)
        reference = entry.method_record.reference
        unless reference.class == NominalStaticMethodRef
          raise ArgumentError.new("project nominal method record contains an inexact reference")
        end

        next unless reachable.has_key?(reference)

        canonical = methods.resolve_method!(reference, budget)
        unless canonical.same_binding?(entry, budget)
          raise ArgumentError.new("project nominal method entry differs from its canonical inventory binding")
        end
        record = canonical.method_record
        body = record.body
        unless body.class == ScalarTree && record.result_type == ScalarValueType::Int32 &&
               body.result_type == record.result_type
          raise ArgumentError.new("project nominal method body differs from its source-authenticated result type")
        end

        transport_slot = free_function_entry_count.to_i64 + emitted_ordinal
        if transport_slot < 0 || transport_slot >= Int32::MAX.to_i64
          raise ArgumentError.new("project nominal method transport slots exceed supported indexing")
        end
        symbol = "adamas_project_method#{emitted_ordinal}"
        charge_count!(budget, record.definition_span, record.parameter_count.to_i64 * 2_i64)
        parameter_types = record.parameter_types
        emission_entry = ScalarEmissionEntry.issue(
          reference,
          transport_slot.to_i32,
          symbol,
          body,
          parameter_types,
          record.result_type,
        )
        # The owner/source checks above precede this first method-ref Hash
        # operation. The map is private to this result and has an exact class.
        if entries.has_key?(reference)
          raise ArgumentError.new("duplicate project nominal method emission reference")
        end
        entries[reference] = emission_entry
        emitted_ordinal += 1_i64
      end

      unless emitted_ordinal == reachable.size.to_i64 && entries.size == reachable.size
        raise ArgumentError.new("project method emission entries differ from the source-reachable method closure")
      end
      entries
    end

    def self.resolve(
      program : ProjectScalarProgram,
      methods : ProjectNominalStaticMethodInventory,
      supplied : Hash(NominalStaticMethodRef, ScalarEmissionEntry),
      free_function_entry_count : Int32,
      target : ScalarCallTarget,
    ) : ScalarEmissionEntry
      budget = ScalarCompileBudget.new
      validate_inputs!(program, methods, free_function_entry_count, budget)

      # Check the concrete map type before invoking even read-only collection
      # methods. A Hash subclass may override each, size, or lookup.
      unless supplied.class == Hash(NominalStaticMethodRef, ScalarEmissionEntry)
        raise ArgumentError.new("project nominal emission map must be an exact Hash")
      end
      root_span = program.root_origin.tree.resolve(program.root_origin.tree.root).span
      charge_count!(budget, root_span, supplied.size.to_i64)
      checked_supplied = {} of NominalStaticMethodRef => ScalarEmissionEntry
      supplied.each do |reference, entry|
        unless reference.class == NominalStaticMethodRef
          raise ArgumentError.new("project nominal emission map contains an inexact reference")
        end
        # Resolve authenticates the table owner and slot before a map lookup or
        # any operation that hashes this reference.
        canonical = methods.resolve_method!(reference, budget)
        unless entry.class == ScalarEmissionEntry
          raise ArgumentError.new("project nominal emission map contains an inexact entry")
        end
        entry_reference = entry.reference
        unless entry_reference.class == NominalStaticMethodRef
          raise ArgumentError.new("project nominal emission entry has another reference lane or owner")
        end
        nominal_entry_reference = entry_reference.as(NominalStaticMethodRef)
        methods.resolve_method!(nominal_entry_reference, budget)
        unless nominal_entry_reference == reference
          raise ArgumentError.new("project nominal emission entry has another reference lane or owner")
        end
        methods.authenticate_entry!(canonical, budget)
        if checked_supplied.has_key?(reference)
          raise ArgumentError.new("project nominal emission map contains a duplicate method reference")
        end
        checked_supplied[reference] = entry
      end
      unless supplied.size == checked_supplied.size
        raise ArgumentError.new("project nominal emission map changed while being inspected")
      end

      if target.class != ScalarCallTarget
        raise ArgumentError.new("project nominal emission target must be an exact call target")
      end
      reference = target.reference
      unless reference.class == NominalStaticMethodRef
        raise ArgumentError.new("project nominal emission target must use an exact nominal method reference")
      end
      nominal_reference = reference.as(NominalStaticMethodRef)
      canonical_target = methods.resolve_method!(nominal_reference, budget)

      # Rebuild the expected source-bound map and compare by authenticated
      # refs. This avoids trusting a supplied symbol, body, ordinal, or entry.
      expected = build_entries(program, methods, free_function_entry_count, budget)
      expected.each do |expected_ref, expected_entry|
        unless expected_ref.class == NominalStaticMethodRef && expected_entry.class == ScalarEmissionEntry
          raise ArgumentError.new("rebuilt project nominal emission map is inexact")
        end
      end

      unless checked_supplied.size == expected.size
        raise ArgumentError.new("project nominal emission map differs from the reachable method closure")
      end
      checked_supplied.each do |reference, entry|
        canonical = methods.resolve_method!(reference, budget)
        expected_entry = expected[reference]?
        unless expected_entry
          raise ArgumentError.new("project nominal emission map contains an unreachable method")
        end
        unless same_emission_entry?(
                 entry,
                 expected_entry.not_nil!,
                 canonical.method_record.parameter_count,
                 budget,
                 canonical.method_record.definition_span,
               )
          raise ArgumentError.new("project nominal emission entry differs from its source-authenticated transport")
        end
      end

      unless checked_supplied.has_key?(nominal_reference) && canonical_target.method_record.reference == nominal_reference
        raise ArgumentError.new("project nominal emission target is not reachable from this program")
      end

      # The reference has been owner-authenticated above. Lookup in the exact
      # expected map is therefore safe and returns a rebuilt canonical entry.
      expected[nominal_reference]? || raise ArgumentError.new("project nominal emission target has no canonical transport entry")
    end

    private def self.validate_inputs!(
      program : ProjectScalarProgram,
      methods : ProjectNominalStaticMethodInventory,
      free_function_entry_count : Int32,
      budget : ScalarCompileBudget,
    ) : Nil
      unless program.class == ProjectScalarProgram && methods.class == ProjectNominalStaticMethodInventory &&
             budget.class == ScalarCompileBudget
        raise ArgumentError.new("project nominal emission requires exact program, inventory, and budget values")
      end
      if free_function_entry_count < 0
        raise ArgumentError.new("project nominal emission free-function offset cannot be negative")
      end
      unless program.source_origins.class == ProjectSourceOrigins &&
             methods.source_origins.same?(program.source_origins) &&
             program.nominal_method_inventory?.try(&.same?(methods)) == true
        raise ArgumentError.new("project nominal method inventory belongs to another program source seal")
      end
    end

    private def self.validated_reachable_methods(
      program : ProjectScalarProgram,
      methods : ProjectNominalStaticMethodInventory,
      budget : ScalarCompileBudget,
    ) : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
      supplied = program.reachable_nominal_methods(budget)
      unless supplied.class == Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
        raise ArgumentError.new("project nominal method closure must be an exact Hash")
      end

      root_span = program.root_origin.tree.resolve(program.root_origin.tree.root).span
      charge_count!(budget, root_span, supplied.size.to_i64)
      checked = {} of NominalStaticMethodRef => ProjectNominalStaticMethodEntry
      supplied.each do |reference, entry|
        unless reference.class == NominalStaticMethodRef
          raise ArgumentError.new("project nominal method closure contains an inexact reference")
        end
        canonical = methods.resolve_method!(reference, budget)
        unless entry.class == ProjectNominalStaticMethodEntry
          raise ArgumentError.new("project nominal method closure contains an inexact entry")
        end
        methods.authenticate_entry!(entry, budget)
        unless canonical.same_binding?(entry, budget) && entry.method_record.reference == reference
          raise ArgumentError.new("project nominal method closure differs from its canonical owner entry")
        end
        if checked.has_key?(reference)
          raise ArgumentError.new("project nominal method closure contains a duplicate reference")
        end
        checked[reference] = canonical
      end
      unless supplied.size == checked.size
        raise ArgumentError.new("project nominal method closure changed while being inspected")
      end
      checked
    end

    private def self.same_emission_entry?(
      left : ScalarEmissionEntry,
      right : ScalarEmissionEntry,
      parameter_count : Int32,
      budget : ScalarCompileBudget,
      span : SourceSpan,
    ) : Bool
      return false unless left.class == ScalarEmissionEntry && right.class == ScalarEmissionEntry

      left_ref = left.reference
      right_ref = right.reference
      return false unless left_ref.class == NominalStaticMethodRef && right_ref.class == NominalStaticMethodRef
      return false unless left.parameter_count == parameter_count && right.parameter_count == parameter_count

      charge_count!(budget, span, parameter_count.to_i64 * 2_i64)
      left_parameters = left.parameter_types
      right_parameters = right.parameter_types
      left_ref == right_ref && left.transport_slot == right.transport_slot &&
        left.symbol == right.symbol && left.body.same?(right.body) &&
        left.result_type == right.result_type && left_parameters == right_parameters
    end

    private def self.charge_count!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64) : Nil
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
      budget.consume!(span, count.to_i32)
    end
  end
end
