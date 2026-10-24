require "set"
require "./project_native_call_graph_program"
require "./scalar_emission_plan"

module AdamasV2
  # Backend-only transport entries for one exact, source-authenticated graph.
  # Dense symbols are assigned from the validated closure order and never
  # participate in source selection or callable authority.
  class ProjectNativeCallGraphEmissionPlan
    getter program : ProjectNativeCallGraphProgram

    @entries : Array(ScalarEmissionEntry)
    @functions : Hash(FunctionRef, ScalarEmissionEntry)
    @methods : Hash(NominalStaticMethodRef, ScalarEmissionEntry)
    @function_callables : Hash(FunctionRef, ProjectNativeCallGraphCallable)
    @method_callables : Hash(NominalStaticMethodRef, ProjectNativeCallGraphCallable)
    @function_count : Int32
    @method_count : Int32

    private def initialize(
      @program : ProjectNativeCallGraphProgram,
      entries : Array(ScalarEmissionEntry),
      @functions : Hash(FunctionRef, ScalarEmissionEntry),
      @methods : Hash(NominalStaticMethodRef, ScalarEmissionEntry),
      @function_callables : Hash(FunctionRef, ProjectNativeCallGraphCallable),
      @method_callables : Hash(NominalStaticMethodRef, ProjectNativeCallGraphCallable),
      @function_count : Int32,
      @method_count : Int32,
    )
      @entries = entries.dup
    end

    def self.build(program : ProjectNativeCallGraphProgram) : ProjectNativeCallGraphEmissionPlan
      unless program.class == ProjectNativeCallGraphProgram
        raise ArgumentError.new("graph emission plan requires an exact validated program")
      end
      program.validate!

      callables = program.callables
      raise ArgumentError.new("graph callable count exceeds supported transport slots") if callables.size.to_i64 > Int32::MAX

      function_count = callables.count { |callable| callable.reference.is_a?(FunctionRef) }
      method_count = callables.size - function_count
      entries = [] of ScalarEmissionEntry
      symbols = Set(String).new
      functions = {} of FunctionRef => ScalarEmissionEntry
      methods = {} of NominalStaticMethodRef => ScalarEmissionEntry
      function_callables = {} of FunctionRef => ProjectNativeCallGraphCallable
      method_callables = {} of NominalStaticMethodRef => ProjectNativeCallGraphCallable

      callables.each_with_index do |callable, slot|
        reference = callable.reference
        case reference
        when FunctionRef
          reference.validate_for!(program.function_owner, function_count.to_i64)
          raise ArgumentError.new("graph emission has a duplicate function reference") if functions.has_key?(reference)
        when NominalStaticMethodRef
          reference.validate_for!(program.method_owner, method_count.to_i64)
          raise ArgumentError.new("graph emission has a duplicate method reference") if methods.has_key?(reference)
        else
          raise ArgumentError.new("graph emission has an unsupported reference lane")
        end

        raise ArgumentError.new("graph emission transport slots exceed supported indexing") if slot >= Int32::MAX
        symbol = "adamas_graph_callable#{slot}"
        raise ArgumentError.new("graph backend symbols must be globally unique") unless symbols.add?(symbol)
        entry = ScalarEmissionEntry.issue(
          reference,
          slot.to_i32,
          symbol,
          callable.body,
          callable.parameter_types,
          callable.result_type,
        )
        entries << entry
        case reference
        when FunctionRef
          functions[reference] = entry
          function_callables[reference] = callable
        when NominalStaticMethodRef
          methods[reference] = entry
          method_callables[reference] = callable
        end
      end

      validate_dense_slots!(functions.keys.map(&.slot), "FunctionRef")
      validate_dense_slots!(methods.keys.map(&.slot), "NominalStaticMethodRef")
      new(program, entries, functions, methods, function_callables, method_callables, function_count.to_i32, method_count.to_i32)
    end

    def bound_to?(program : ProjectNativeCallGraphProgram) : Bool
      program.class == ProjectNativeCallGraphProgram && @program.same?(program)
    end

    def validate! : Nil
      raise ArgumentError.new("graph emission plan lost its exact program binding") unless bound_to?(@program)
      @program.validate!
      raise ArgumentError.new("graph emission entry count differs from the exact closure") unless @entries.size == @program.callables.size
    end

    def entries : Array(ScalarEmissionEntry)
      @entries.dup
    end

    def callable_entries : Array(ScalarEmissionEntry)
      @entries.dup
    end

    def resolve(target : ScalarCallTarget) : ScalarEmissionEntry
      unless target.class == ScalarCallTarget
        raise ArgumentError.new("graph emission target must be an exact immutable call target")
      end
      reference = target.reference
      case reference
      when FunctionRef
        unless reference.class == FunctionRef && reference.owner.class == FunctionProgramOwner
          raise ArgumentError.new("graph target must use an exact function reference and owner")
        end
        reference.validate_for!(@program.function_owner, @function_count.to_i64)
        entry = @functions[reference]?
        callable = @function_callables[reference]?
        validate_binding!(entry, callable, reference)
      when NominalStaticMethodRef
        raise ArgumentError.new("graph target must use an exact nominal method reference") unless reference.class == NominalStaticMethodRef
        reference.validate_for!(@program.method_owner, @method_count.to_i64)
        entry = @methods[reference]?
        callable = @method_callables[reference]?
        validate_binding!(entry, callable, reference)
      else
        raise ArgumentError.new("graph target has an unsupported reference lane")
      end
    end

    private def validate_binding!(
      entry : ScalarEmissionEntry?,
      callable : ProjectNativeCallGraphCallable?,
      reference : FunctionRef | NominalStaticMethodRef,
    ) : ScalarEmissionEntry
      emitted = entry || raise ArgumentError.new("graph call target is outside the exact emitted closure")
      source = callable || raise ArgumentError.new("graph call target has no exact source callable")
      unless emitted.class == ScalarEmissionEntry && source.class == ProjectNativeCallGraphCallable &&
             emitted.reference == reference && source.reference == reference && emitted.body.same?(source.body) &&
             emitted.parameter_types == source.parameter_types && emitted.result_type == source.result_type &&
             @entries[emitted.transport_slot]? == emitted
        raise ArgumentError.new("graph call target differs from its exact emitted source entry")
      end
      emitted
    end

    private def self.validate_dense_slots!(slots : Array(Int64), lane : String) : Nil
      sorted = slots.sort
      sorted.each_with_index do |slot, index|
        raise ArgumentError.new("graph emission #{lane} slots must be dense and unique") unless slot == index.to_i64
      end
    end
  end
end
