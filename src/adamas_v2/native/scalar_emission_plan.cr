require "set"

module AdamasV2
  # One validated callable body and its backend-only transport symbol. Symbols
  # are deterministic and intentionally omit process-local owner identities.
  struct ScalarEmissionEntry
    getter reference : FunctionRef | NominalStaticMethodRef
    getter transport_slot : Int32
    getter body : ScalarTree
    getter result_type : ScalarValueType

    @symbol : String
    @parameter_types : Array(ScalarValueType)

    private def initialize(
      @reference : FunctionRef | NominalStaticMethodRef,
      @transport_slot : Int32,
      symbol : String,
      @body : ScalarTree,
      parameter_types : Array(ScalarValueType),
      @result_type : ScalarValueType,
    )
      @symbol = symbol.dup
      @parameter_types = parameter_types.dup
      raise ArgumentError.new("emission transport slot cannot be negative") if @transport_slot < 0
      raise ArgumentError.new("emission symbol cannot be empty") if @symbol.empty?
      raise ArgumentError.new("emission callable result must carry a value") if @result_type.no_value?
      raise ArgumentError.new("emission parameters must carry value types") if @parameter_types.any?(&.no_value?)
    end

    def symbol : String
      @symbol.dup
    end

    def parameter_types : Array(ScalarValueType)
      @parameter_types.dup
    end

    def parameter_count : Int32
      @parameter_types.size
    end

    def self.issue(
      reference : FunctionRef | NominalStaticMethodRef,
      transport_slot : Int32,
      symbol : String,
      body : ScalarTree,
      parameter_types : Array(ScalarValueType),
      result_type : ScalarValueType,
    ) : ScalarEmissionEntry
      new(reference, transport_slot, symbol, body, parameter_types, result_type)
    end
  end

  # The only bridge from validated call targets to LLVM callable names. It is
  # bound to one exact ScalarProgram and resolves each opaque ref through that
  # program's owner-checked function or nominal-method table before indexing.
  class ScalarEmissionPlan
    getter program : ScalarProgram

    @entries : Array(ScalarEmissionEntry)
    @function_count : Int32
    @nominal_method_index : NominalStaticMethodIndex?

    private def initialize(
      @program : ScalarProgram,
      entries : Array(ScalarEmissionEntry),
      @function_count : Int32,
      @nominal_method_index : NominalStaticMethodIndex?,
    )
      @entries = entries.dup
    end

    def self.build(program : ScalarProgram) : ScalarEmissionPlan
      unless program.class == ScalarProgram
        raise ArgumentError.new("emission plan requires an exact validated ScalarProgram")
      end

      validate_program_payloads!(program)
      program.validate!

      functions = program.functions
      method_index = program.nominal_method_index
      method_records = method_index.try(&.records) || [] of NominalStaticMethodRecord
      total_callable_count = functions.size.to_i64 + method_records.size.to_i64
      if total_callable_count > Int32::MAX
        raise ArgumentError.new("combined callable count exceeds supported transport slots")
      end

      entries = [] of ScalarEmissionEntry
      symbols = Set(String).new

      functions.each_with_index do |function, slot|
        reference = function.reference
        unless reference.class == FunctionRef && reference.owner.class == FunctionProgramOwner
          raise ArgumentError.new("function emission requires an exact function ref and owner")
        end
        reference.validate_for!(program.owner, functions.size.to_i64)
        unless reference.slot == slot.to_i64
          raise ArgumentError.new("function emission slots must be contiguous and ordered")
        end

        symbol = "adamas_fn#{slot}"
        reserve_symbol!(symbols, symbol)
        parameter_types = function.parameters.map(&.value_type)
        entries << ScalarEmissionEntry.issue(reference, slot.to_i32, symbol, function.body, parameter_types, function.result_type)
      end

      if index = method_index
        unless index.class == NominalStaticMethodIndex && index.table_owner.class == NominalStaticMethodTableOwner
          raise ArgumentError.new("method emission requires the exact validated nominal index")
        end

        records = method_records
        records.each_with_index do |record, slot|
          unless record.class == NominalStaticMethodRecord && record.reference.class == NominalStaticMethodRef
            raise ArgumentError.new("method emission requires exact immutable method records")
          end
          record.reference.validate_for!(index.table_owner, records.size.to_i64)
          unless record.reference.slot == slot.to_i64 && index.resolve(record.reference).body.same?(record.body)
            raise ArgumentError.new("method emission record differs from its validated index slot")
          end

          symbol = "adamas_method#{slot}"
          reserve_symbol!(symbols, symbol)
          entries << ScalarEmissionEntry.issue(
            record.reference,
            functions.size.to_i32 + slot.to_i32,
            symbol,
            record.body,
            [] of ScalarValueType,
            record.result_type,
          )
        end
      end

      new(program, entries, functions.size.to_i32, method_index)
    end

    def bound_to?(program : ScalarProgram) : Bool
      program.class == ScalarProgram && @program.same?(program)
    end

    def entries : Array(ScalarEmissionEntry)
      @entries.dup
    end

    def callable_entries : Array(ScalarEmissionEntry)
      @entries.dup
    end

    def resolve(target : ScalarCallTarget) : ScalarEmissionEntry
      unless target.class == ScalarCallTarget
        raise ArgumentError.new("emission target must be an exact immutable tagged call target")
      end

      # Read the tag once only after the exact-class check. Subclasses can
      # override the getter, so no virtual getter is trusted before this point.
      reference = target.reference
      case reference
      when FunctionRef
        unless reference.class == FunctionRef && reference.owner.class == FunctionProgramOwner
          raise ArgumentError.new("function emission target must use an exact function ref and owner")
        end
        function = @program.resolve(reference) # checks owner and bounds before table access
        slot = reference.slot.to_i32
        entry = @entries[slot]?
        unless entry && entry.reference.is_a?(FunctionRef) && entry.reference == reference &&
               entry.transport_slot == slot && entry.body.same?(function.body) && entry.result_type == function.result_type
          raise ArgumentError.new("function target does not match its emission-plan entry")
        end
        entry
      when NominalStaticMethodRef
        unless reference.class == NominalStaticMethodRef
          raise ArgumentError.new("method emission target must use an exact nominal method ref")
        end
        index = @nominal_method_index || raise ArgumentError.new("method target is absent from this program")
        record = index.resolve(reference) # validates table owner and bounds before table access
        slot = reference.slot.to_i32
        entry_index = @function_count + slot
        entry = @entries[entry_index]?
        unless entry && entry.reference.is_a?(NominalStaticMethodRef) && entry.reference == reference &&
               entry.transport_slot == entry_index && entry.body.same?(record.body) && entry.result_type == record.result_type
          raise ArgumentError.new("method target does not match its emission-plan entry")
        end
        entry
      else
        raise ArgumentError.new("emission target has an unsupported reference lane")
      end
    end

    private def self.reserve_symbol!(symbols : Set(String), symbol : String) : Nil
      raise ArgumentError.new("callable transport symbols must be globally unique") unless symbols.add?(symbol)
    end

    private def self.validate_program_payloads!(program : ScalarProgram) : Nil
      trees = [] of ScalarTree
      trees << program.main
      program.functions.each do |function|
        unless function.class == ScalarFunction
          raise ArgumentError.new("emission plan requires exact immutable function records")
        end
        trees << function.body
      end

      if index = program.nominal_method_index
        unless index.class == NominalStaticMethodIndex
          raise ArgumentError.new("emission plan requires an exact nominal method index")
        end
        index.records.each do |record|
          unless record.class == NominalStaticMethodRecord
            raise ArgumentError.new("emission plan requires exact immutable method records")
          end
          trees << record.body
        end
      end

      trees.each do |tree|
        unless tree.class == ScalarTree
          raise ArgumentError.new("emission plan requires exact immutable scalar trees")
        end
        nodes = tree.nodes
        unless nodes.all? { |node| node.class == ScalarNode }
          raise ArgumentError.new("emission plan requires exact immutable scalar nodes")
        end
        nodes.each do |node|
          next unless node.kind.function_call?

          target = node.call_target || raise ArgumentError.new("FunctionCall has no tagged target")
          unless target.class == ScalarCallTarget
            raise ArgumentError.new("FunctionCall target must be an exact immutable tagged value")
          end
          reference = target.reference
          unless reference.class == FunctionRef || reference.class == NominalStaticMethodRef
            raise ArgumentError.new("FunctionCall target has an unsupported ref class")
          end
          if reference.is_a?(FunctionRef) && reference.owner.class != FunctionProgramOwner
            raise ArgumentError.new("FunctionCall target has an inexact function owner")
          end
        end
      end
    end
  end
end
