require "spec"
require "../../src/adamas_v2"

private def scalar_emission_plan_program(source : String, label : String) : AdamasV2::ScalarProgram
  unit = AdamasV2::SourceUnitKey.new("scalar-emission-plan-spec", "mem://scalar-emission-plan/#{label}", "root")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.complete?.should be_true
  parsed.issue.should be_nil

  lowering = AdamasV2::ScalarProgramLowerer.new(
    revision,
    parsed.tree.not_nil!,
    parse_result: parsed,
  ).lower
  lowering.success?.should be_true
  lowering.program.not_nil!
end

module AdamasV2
  # The plan must reject subclasses before invoking an overridable target getter.
  private class StatefulEmissionTarget < ScalarCallTarget
    @first : FunctionRef | NominalStaticMethodRef
    @second : FunctionRef | NominalStaticMethodRef
    @reads : Int32

    def initialize(first : FunctionRef | NominalStaticMethodRef, second : FunctionRef | NominalStaticMethodRef)
      super(first)
      @first = first
      @second = second
      @reads = 0
    end

    def reads : Int32
      @reads
    end

    def reference : FunctionRef | NominalStaticMethodRef
      @reads += 1
      @reads == 1 ? @first : @second
    end
  end

  def self.stateful_emission_target(first : FunctionRef | NominalStaticMethodRef, second : FunctionRef | NominalStaticMethodRef) : ScalarCallTarget
    StatefulEmissionTarget.new(first, second)
  end

  def self.stateful_emission_target_reads(target : ScalarCallTarget) : Int32
    target.as(StatefulEmissionTarget).reads
  end

  private class DispatchingEmissionMethodRef < NominalStaticMethodRef
    getter validation_calls : Int32
    getter slot_reads : Int32

    def initialize(owner : NominalStaticMethodTableOwner, slot : Int64)
      super(owner, slot)
      @validation_calls = 0
      @slot_reads = 0
    end

    def validate_for!(expected_owner : NominalStaticMethodTableOwner, record_count : Int64) : Nil
      @validation_calls += 1
    end

    def slot : Int64
      @slot_reads += 1
      0_i64
    end
  end

  def self.dispatching_emission_method_ref(owner : NominalStaticMethodTableOwner, slot : Int64) : NominalStaticMethodRef
    DispatchingEmissionMethodRef.new(owner, slot)
  end

  def self.dispatching_emission_method_ref_calls(reference : NominalStaticMethodRef) : Tuple(Int32, Int32)
    forged = reference.as(DispatchingEmissionMethodRef)
    {forged.validation_calls, forged.slot_reads}
  end
end

describe AdamasV2::ScalarEmissionPlan do
  it "assigns globally unique deterministic transport slots across function and method lanes" do
    source = <<-CR
      def answer() : Int32
        19
      end

      class Left
        def self.answer : Int32
          23
        end
      end

      answer() + Left.answer()
      CR

    program = scalar_emission_plan_program(source, "mixed-first")
    plan = AdamasV2::ScalarEmissionPlan.build(program)
    entries = plan.callable_entries

    entries.size.should eq(2)
    entries.map(&.symbol).should eq(["adamas_fn0", "adamas_method0"])
    entries.map(&.transport_slot).should eq([0, 1])
    entries.map(&.transport_slot).uniq.size.should eq(entries.size)
    entries.map(&.symbol).uniq.size.should eq(entries.size)
    plan.bound_to?(program).should be_true

    calls = program.main.nodes.select(&.kind.function_call?)
    calls.size.should eq(2)
    function_call = calls.find { |node| node.call_target.not_nil!.reference.is_a?(AdamasV2::FunctionRef) }.not_nil!
    method_call = calls.find { |node| node.call_target.not_nil!.reference.is_a?(AdamasV2::NominalStaticMethodRef) }.not_nil!
    plan.resolve(function_call.call_target.not_nil!).symbol.should eq("adamas_fn0")
    plan.resolve(method_call.call_target.not_nil!).symbol.should eq("adamas_method0")

    # Independent owner issuance changes refs but not deterministic transport names.
    second = AdamasV2::ScalarEmissionPlan.build(scalar_emission_plan_program(source, "mixed-second"))
    second.callable_entries.map { |entry| {entry.symbol, entry.transport_slot} }
      .should eq(entries.map { |entry| {entry.symbol, entry.transport_slot} })

    # The public collection is a copy and cannot mutate the plan's table.
    entries.clear
    plan.callable_entries.size.should eq(2)
  end

  it "preserves the existing function-only symbol and slot mapping" do
    source = <<-CR
      def answer() : Int32
        19
      end
      answer()
      CR

    program = scalar_emission_plan_program(source, "function-only")
    plan = AdamasV2::ScalarEmissionPlan.build(program)

    plan.callable_entries.size.should eq(1)
    plan.callable_entries.first.symbol.should eq("adamas_fn0")
    plan.callable_entries.first.transport_slot.should eq(0)
    plan.callable_entries.first.reference.should be_a(AdamasV2::FunctionRef)
  end

  it "rejects foreign and out-of-bounds refs before emission-table access" do
    source = <<-CR
      def answer() : Int32
        19
      end

      class Left
        def self.answer : Int32
          23
        end
      end

      answer() + Left.answer()
      CR
    program = scalar_emission_plan_program(source, "ref-guards")
    plan = AdamasV2::ScalarEmissionPlan.build(program)

    expect_raises(AdamasV2::FunctionRef::OwnerMismatchError) do
      plan.resolve(AdamasV2::ScalarCallTarget.new(
        AdamasV2::FunctionRef.new(AdamasV2::FunctionProgramOwner.issue, 0_i64)
      ))
    end
    {-1_i64, Int64::MAX}.each do |slot|
      expect_raises(AdamasV2::FunctionRef::InvalidIndexError) do
        plan.resolve(AdamasV2::ScalarCallTarget.new(AdamasV2::FunctionRef.new(program.owner, slot)))
      end
    end

    method_index = program.nominal_method_index.not_nil!
    expect_raises(AdamasV2::NominalStaticMethodRef::OwnerMismatchError) do
      foreign_owner = AdamasV2::NominalStaticMethodTableOwner.issue
      plan.resolve(AdamasV2::ScalarCallTarget.new(AdamasV2::NominalStaticMethodRef.issue(foreign_owner, 0_i64)))
    end
    {-1_i64, Int64::MAX}.each do |slot|
      expect_raises(AdamasV2::NominalStaticMethodRef::InvalidIndexError) do
        reference = AdamasV2::NominalStaticMethodRef.issue(method_index.table_owner, slot)
        plan.resolve(AdamasV2::ScalarCallTarget.new(reference))
      end
    end
  end

  it "binds the plan to one exact ScalarProgram" do
    first = scalar_emission_plan_program("1", "bound-first")
    second = scalar_emission_plan_program("1", "bound-second")
    plan = AdamasV2::ScalarEmissionPlan.build(first)

    plan.bound_to?(first).should be_true
    plan.bound_to?(second).should be_false
  end

  it "rejects target subclasses without dispatching an overridden reference getter" do
    source = <<-CR
      def answer() : Int32
        19
      end

      class Left
        def self.answer : Int32
          23
        end
      end

      answer() + Left.answer()
      CR
    program = scalar_emission_plan_program(source, "target-subclass")
    plan = AdamasV2::ScalarEmissionPlan.build(program)
    function_ref = program.functions.first.reference
    method_ref = program.nominal_method_index.not_nil!.records.first.reference
    target = AdamasV2.stateful_emission_target(function_ref, method_ref)

    expect_raises(ArgumentError) { plan.resolve(target) }
    AdamasV2.stateful_emission_target_reads(target).should eq(0)
  end

  it "rejects method-ref subclasses before validator or slot dispatch" do
    source = <<-CR
      class Left
        def self.answer : Int32
          23
        end
      end
      Left.answer()
      CR
    program = scalar_emission_plan_program(source, "method-ref-subclass")
    plan = AdamasV2::ScalarEmissionPlan.build(program)
    index = program.nominal_method_index.not_nil!
    forged = AdamasV2.dispatching_emission_method_ref(index.table_owner, 0_i64)
    target = AdamasV2::ScalarCallTarget.new(forged)

    expect_raises(ArgumentError) { plan.resolve(target) }
    AdamasV2.dispatching_emission_method_ref_calls(forged).should eq({0, 0})
  end
end
