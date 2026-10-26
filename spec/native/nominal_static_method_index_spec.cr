require "../spec_helper"
require "../../src/adamas_v2"

private def nominal_method_index_parse(source : String, label : String) : AdamasV2::ParseResult
  unit = AdamasV2::SourceUnitKey.new("nominal-method-index-spec", "mem://nominal-method-index/#{label}", "native-default-profile")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision).parse
end

private def nominal_method_index_context(
  parsed : AdamasV2::ParseResult,
) : Tuple(AdamasV2::NominalIndexSnapshot, AdamasV2::OwnerContextCertificate)
  snapshot_result = AdamasV2::NominalIndexBuilder.build(parsed)
  snapshot_result.should be_a(AdamasV2::NominalIndexIndexed)
  snapshot = snapshot_result.as(AdamasV2::NominalIndexIndexed).index
  issue = AdamasV2::OwnerContextIssuer.issue(parsed, snapshot)
  issue.should be_a(AdamasV2::OwnerContextIssued)
  {snapshot, issue.as(AdamasV2::OwnerContextIssued).certificate}
end

private def nominal_method_index_build(
  parsed : AdamasV2::ParseResult,
  allow_helper_body_calls : Bool = false,
) : AdamasV2::NominalStaticMethodIndex
  snapshot, certificate = nominal_method_index_context(parsed)
  result = AdamasV2::NominalStaticMethodIndex.build(
    parsed,
    snapshot,
    certificate,
    allow_helper_body_calls: allow_helper_body_calls,
  )
  result.should be_a(AdamasV2::NominalStaticMethodIndexBuilt)
  result.as(AdamasV2::NominalStaticMethodIndexBuilt).index
end

private def nominal_method_index_call(tree : AdamasV2::SyntaxTree, name : String) : AdamasV2::SyntaxNode
  node = tree.nodes.find do |candidate|
    candidate.kind.call? && candidate.name == name && candidate.call_form.try(&.receiver_parenthesized?) == true
  end
  node.not_nil!
end

private def nominal_method_index_resolution(
  index : AdamasV2::NominalStaticMethodIndex,
  parsed : AdamasV2::ParseResult,
  call : AdamasV2::SyntaxNode,
  owner_ref : AdamasV2::NodeRef? = nil,
  argument_count : Int32 = 0,
) : AdamasV2::NominalStaticMethodResolution
  index.resolve_source_call(
    parsed,
    owner_ref || call.children.first,
    call.ref,
    call.name.not_nil!,
    argument_count,
    call.span,
    call.name_span.not_nil!,
  )
end

module AdamasV2
  struct NominalStaticMethodIndex
    # Test-only white-box replacement keeps the original issuer, source tree,
    # snapshot, certificate, owner, slot, body, and every record field intact.
    # It lets publication exercise source-parameter provenance itself rather
    # than failing first on a foreign index or copied issuer.
    def project_replace_records_for_test!(records : Array(NominalStaticMethodRecord)) : Nil
      @records = records.dup
    end
  end

  class ScalarNode
    def project_index_replace_call_target_for_test!(target : ScalarCallTarget) : Nil
      @call_target = target
    end
  end

  private class ForgedIndexOwnerContextCertificate < OwnerContextCertificate
    getter dispatched : Bool

    def initialize(unit : OwnerContextValidatedUnit)
      super(unit, NativeSemanticProfile::NativeDefaultProfileV1)
      @dispatched = false
    end

    def bound_to?(revision : SourceRevision, tree : SyntaxTree, snapshot : NominalIndexSnapshot) : Bool
      @dispatched = true
      true
    end
  end

  def self.forged_index_owner_context_certificate(
    parsed : ParseResult,
    snapshot : NominalIndexSnapshot,
  ) : OwnerContextCertificate
    validated = OwnerContextUnitValidator.validate(parsed, snapshot)
    raise "test fixture failed owner-context validation" unless validated.is_a?(OwnerContextValidatedUnit)
    ForgedIndexOwnerContextCertificate.new(validated.as(OwnerContextValidatedUnit))
  end

  def self.forged_index_owner_context_certificate_dispatched?(certificate : OwnerContextCertificate) : Bool
    certificate.as(ForgedIndexOwnerContextCertificate).dispatched
  end

  private class EqualityForgingNominalMethodOwner < NominalStaticMethodTableOwner
    getter equality_calls : Int32

    def initialize(nonce : UInt64)
      super(nonce)
      @equality_calls = 0
    end

    def ==(other : NominalStaticMethodTableOwner) : Bool
      @equality_calls += 1
      true
    end
  end

  private class DispatchingNominalMethodRef < NominalStaticMethodRef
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

  def self.forged_method_owner(nonce : UInt64) : NominalStaticMethodTableOwner
    EqualityForgingNominalMethodOwner.new(nonce)
  end

  def self.forged_method_owner_equality_calls(owner : NominalStaticMethodTableOwner) : Int32
    owner.as(EqualityForgingNominalMethodOwner).equality_calls
  end

  def self.dispatching_method_ref(owner : NominalStaticMethodTableOwner, slot : Int64) : NominalStaticMethodRef
    DispatchingNominalMethodRef.new(owner, slot)
  end

  def self.dispatching_method_ref_calls(reference : NominalStaticMethodRef) : Tuple(Int32, Int32)
    forged = reference.as(DispatchingNominalMethodRef)
    {forged.validation_calls, forged.slot_reads}
  end
end

private def nominal_method_index_source : String
  <<-CR
    class South
      def self.combine : Int32
        19
      end
    end

    class North
      def self.merge : Int32
        32
      end
    end

    North.merge() + South.combine()
    CR
end

describe AdamasV2::NominalStaticMethodIndex do
  it "binds renamed owner methods in declaration order and resolves distinct call-site Paths" do
    parsed = nominal_method_index_parse(nominal_method_index_source, "valid-renamed-owners")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    index = nominal_method_index_build(parsed)

    index.records.map(&.owner_name).should eq(["South", "North"])
    index.records.map(&.definition_name).should eq(["combine", "merge"])
    index.records.map(&.body.result_type).should eq([AdamasV2::ScalarValueType::Int32, AdamasV2::ScalarValueType::Int32])

    {"merge", "combine"}.each do |method_name|
      call = nominal_method_index_call(tree, method_name)
      declaration = index.records.find { |record| record.definition_name == method_name }.not_nil!
      call.children.first.should_not eq(declaration.owner_proof.name_path_ref)
      resolution = nominal_method_index_resolution(index, parsed, call)
      resolution.success?.should be_true
      resolution.reference.should eq(declaration.reference)
      resolution.result_type.should eq(AdamasV2::ScalarValueType::Int32)
    end

    index.validate_publication!(parsed, parsed.revision, tree, index.snapshot, index.certificate)
    index.certified_nominal_declaration_refs(parsed).should eq(index.records.map(&.owner_declaration_ref))
  end

  it "retains a direct self operator name as an exact typed source fact" do
    source = <<-CR
      class EqualityHost
        def self.===(value : Int32) : Int32
          value + 1
        end
      end
      CR
    parsed = nominal_method_index_parse(source, "direct-self-case-equality")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    definition = tree.nodes.find { |node| node.kind.method_def? && node.name == "===" }.not_nil!
    index = nominal_method_index_build(parsed)
    index.records.size.should eq(1)
    record = index.records.first

    record.owner_name.should eq("EqualityHost")
    record.definition_ref.should eq(definition.ref)
    record.definition_name.should eq("===")
    definition_name_span = record.definition_name_span
    definition_name_span.validate_for!(parsed.revision)
    definition_name_span.should eq(definition.name_span.not_nil!)
    String.new(parsed.revision.bytes[definition_name_span.start_byte.to_i...definition_name_span.end_byte.to_i]).should eq("===")

    signature = tree.resolve(record.signature_ref)
    signature.kind.method_signature?.should be_true
    signature.children.size.should eq(2)
    parameter_node = tree.resolve(signature.children.first)
    tree.resolve(signature.children.last).kind.path?.should be_true
    parameter = record.parameters.first
    record.parameters.size.should eq(1)
    record.parameter_types.should eq([AdamasV2::ScalarValueType::Int32])
    parameter.name.should eq("value")
    parameter.syntax_ref.should eq(parameter_node.ref)
    parameter.name_span.validate_for!(parsed.revision)
    parameter.name_span.should eq(parameter_node.name_span.not_nil!)
    String.new(parsed.revision.bytes[parameter.name_span.start_byte.to_i...parameter.name_span.end_byte.to_i]).should eq("value")

    record.body_source_ref.should eq(definition.children.last)
    record.body_source_span.validate_for!(parsed.revision)
    record.body_source_span.should eq(tree.resolve(record.body_source_ref).span)
    record.result_type.should eq(AdamasV2::ScalarValueType::Int32)
    record.body.result_type.should eq(AdamasV2::ScalarValueType::Int32)
    index.validate_publication!(parsed, parsed.revision, tree, index.snapshot, index.certificate)
  end

  it "rejects a same-index method record transplanted from another exact owner" do
    parsed = nominal_method_index_parse(<<-CR, "same-index-owner-definition-crosswire")
      class Counter
        def self.answer(value : Int32) : Int32
          value + 1
        end
      end
      class Offset
        def self.answer(value : Int32) : Int32
          value * 2 + 1
        end
      end
      Counter.answer(41) + Offset.answer(0)
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    index = nominal_method_index_build(parsed)
    tree = parsed.tree.not_nil!
    records = index.records
    records.size.should eq(2)
    counter = records[0]
    offset = records[1]
    counter.owner_name.should eq("Counter")
    offset.owner_name.should eq("Offset")
    counter.definition_name.should eq(offset.definition_name)
    counter.parameter_types.should eq(offset.parameter_types)
    counter.result_type.should eq(offset.result_type)
    counter.reference.slot.should eq(0_i64)
    offset.reference.slot.should eq(1_i64)

    forged_counter = AdamasV2::NominalStaticMethodRecord.new(
      counter.reference,
      counter.owner_proof,
      counter.owner_declaration_ref,
      counter.owner_name,
      counter.owner_span,
      offset.definition_ref,
      offset.definition_name,
      offset.definition_name_span,
      offset.definition_span,
      offset.receiver_ref,
      offset.signature_ref,
      offset.body_source_ref,
      offset.body_source_span,
      offset.parameters,
      offset.result_type,
      offset.body,
    )
    forged_counter.reference.should be(counter.reference)
    forged_counter.owner_proof.should be(counter.owner_proof)
    forged_counter.owner_declaration_ref.should eq(counter.owner_declaration_ref)
    forged_counter.owner_name.should eq("Counter")
    forged_counter.definition_ref.should eq(offset.definition_ref)
    forged_counter.body.should be(offset.body)

    index.project_replace_records_for_test!([forged_counter, offset])
    error = expect_raises(ArgumentError) do
      index.validate_publication!(parsed, parsed.revision, tree, index.snapshot, index.certificate)
    end
    error.message.not_nil!.should contain("owner")
    error.message.not_nil!.should contain("definition")
  end

  it "rejects a same-index helper-body target rebound to a same-signature sibling" do
    parsed = nominal_method_index_parse(<<-CR, "helper-body-sibling-target-rebind")
      class Caller
        def self.run(value : Int32) : Int32
          Callee.bump(value)
        end
      end
      class Callee
        def self.bump(value : Int32) : Int32
          value + 1
        end
      end
      class Other
        def self.bump(value : Int32) : Int32
          value * 2
        end
      end
      Caller.run(41)
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    index = nominal_method_index_build(parsed, allow_helper_body_calls: true)
    caller_record = index.records.find { |record| record.owner_name == "Caller" }.not_nil!
    callee_record = index.records.find { |record| record.owner_name == "Callee" }.not_nil!
    other_record = index.records.find { |record| record.owner_name == "Other" }.not_nil!
    callee_record.parameter_types.should eq(other_record.parameter_types)
    callee_record.result_type.should eq(other_record.result_type)

    call = caller_record.body.nodes.find do |node|
      node.kind.function_call? && node.call_target.try(&.nominal_static_method?) == true
    end.not_nil!
    source_ref = call.function_syntax_ref.not_nil!
    source_call = tree.resolve(source_ref)
    source_call.kind.call?.should be_true
    source_call.name.should eq("bump")
    source_owner = tree.resolve(source_call.children.first)
    tree.resolve(source_owner.children.first).name.should eq("Callee")
    source_text = String.new(parsed.revision.bytes[source_call.span.start_byte.to_i...source_call.span.end_byte.to_i])
    source_text.should eq("Callee.bump(value)")

    original_target = call.call_target.not_nil!
    original_children = call.children
    original_span = call.span
    original_name = call.name
    original_result_type = call.call_result_type
    original_name_span = call.function_name_span
    original_ref = call.ref
    call.project_index_replace_call_target_for_test!(AdamasV2::ScalarCallTarget.new(other_record.reference))
    call.ref.should be(original_ref)
    call.function_syntax_ref.should eq(source_ref)
    call.children.should eq(original_children)
    call.span.should eq(original_span)
    call.name.should eq(original_name)
    call.call_result_type.should eq(original_result_type)
    call.function_name_span.should eq(original_name_span)
    call.call_target.should_not be(original_target)
    call.call_target.not_nil!.nominal_static_method_ref.should be(other_record.reference)

    error = expect_raises(ArgumentError) do
      index.validate_publication!(parsed, parsed.revision, tree, index.snapshot, index.certificate)
    end
    error.message.not_nil!.should contain("source-resolved")
  end

  it "requires exact owner-record coverage for missing, duplicate, and extra rows" do
    parsed = nominal_method_index_parse(<<-CR, "exact-owner-record-coverage")
      class Counter
        def self.answer : Int32
          42
        end
      end
      class Offset
        def self.answer : Int32
          1
        end
      end
      Counter.answer() + Offset.answer()
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    index = nominal_method_index_build(parsed)
    tree = parsed.tree.not_nil!
    records = index.records
    records.size.should eq(2)
    counter = records[0]
    offset = records[1]

    duplicated_counter = AdamasV2::NominalStaticMethodRecord.new(
      offset.reference,
      counter.owner_proof,
      counter.owner_declaration_ref,
      counter.owner_name,
      counter.owner_span,
      counter.definition_ref,
      counter.definition_name,
      counter.definition_name_span,
      counter.definition_span,
      counter.receiver_ref,
      counter.signature_ref,
      counter.body_source_ref,
      counter.body_source_span,
      counter.parameters,
      counter.result_type,
      counter.body,
    )
    non_owner_ref = tree.nodes.find(&.kind.call?).not_nil!.ref
    extra_record = AdamasV2::NominalStaticMethodRecord.new(
      AdamasV2::NominalStaticMethodRef.issue(index.table_owner, 2_i64),
      counter.owner_proof,
      non_owner_ref,
      counter.owner_name,
      counter.owner_span,
      counter.definition_ref,
      counter.definition_name,
      counter.definition_name_span,
      counter.definition_span,
      counter.receiver_ref,
      counter.signature_ref,
      counter.body_source_ref,
      counter.body_source_span,
      counter.parameters,
      counter.result_type,
      counter.body,
    )

    {
      {"missing", [counter]},
      {"duplicate", [counter, duplicated_counter]},
      {"extra", [counter, offset, extra_record]},
    }.each do |(label, supplied)|
      index.project_replace_records_for_test!(supplied)
      error = expect_raises(ArgumentError) do
        index.validate_publication!(parsed, parsed.revision, tree, index.snapshot, index.certificate)
      end
      error.message.not_nil!.should contain("cover every direct ClassDef")
    end
  end

  it "precharges zero-argument multi-owner publication before validation work" do
    parsed = nominal_method_index_parse(<<-CR, "zero-argument-multi-owner-budget")
      class Counter
        def self.answer : Int32
          42
        end
      end
      class Offset
        def self.answer : Int32
          1
        end
      end
      Counter.answer() + Offset.answer()
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    index = nominal_method_index_build(parsed)
    tree = parsed.tree.not_nil!
    budget = AdamasV2::ScalarCompileBudget.new
    budget.consume!(index.records.first.owner_span, AdamasV2::ScalarCompileBudget::MAX_ITEMS - 1)
    used_before = budget.used

    error = expect_raises(AdamasV2::ScalarBudgetExceeded) do
      index.validate_publication!(parsed, parsed.revision, tree, index.snapshot, index.certificate, budget)
    end
    error.range.validate_for!(parsed.revision)
    error.range.end_byte.should be > error.range.start_byte
    budget.used.should eq(used_before)
  end

  it "keeps helper-body calls disabled by default for direct index builds" do
    parsed = nominal_method_index_parse(<<-CR, "zero-argument-helper-edge-default-disabled")
      class Caller
        def self.run : Int32
          0
          Callee.answer()
        end
      end
      class Callee
        def self.answer : Int32
          42
        end
      end
      Caller.run()
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    snapshot, certificate = nominal_method_index_context(parsed)

    result = AdamasV2::NominalStaticMethodIndex.build(parsed, snapshot, certificate)
    result.should be_a(AdamasV2::NominalStaticMethodIndexUnavailable)
    diagnostic = result.as(AdamasV2::NominalStaticMethodIndexUnavailable).diagnostic
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("explicit receiver calls are outside the scalar slice")
    call = nominal_method_index_call(tree, "answer")
    diagnostic.range.should eq(call.span)
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    range = diagnostic.range.as(AdamasV2::SourceSpan)
    range.validate_for!(parsed.revision)
  end

  it "charges a zero-argument helper edge after reservation at the isolated call span" do
    parsed = nominal_method_index_parse(<<-CR, "zero-argument-helper-edge-budget")
      class Caller
        def self.run : Int32
          0
          Callee.answer()
        end
      end
      class Callee
        def self.answer : Int32
          42
        end
      end
      Caller.run()
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    snapshot, certificate = nominal_method_index_context(parsed)

    full_budget = AdamasV2::ScalarCompileBudget.new
    full_result = AdamasV2::NominalStaticMethodIndex.build(
      parsed,
      snapshot,
      certificate,
      full_budget,
      allow_helper_body_calls: true,
    )
    full_result.should be_a(AdamasV2::NominalStaticMethodIndexBuilt)
    full_index = full_result.as(AdamasV2::NominalStaticMethodIndexBuilt).index
    full_index.records.map(&.owner_name).should eq(["Caller", "Callee"])
    has_helper_call = full_index.records.first.body.nodes.any? do |node|
      node.kind.function_call? && node.call_target.try(&.nominal_static_method?) == true
    end
    has_helper_call.should be_true

    helper_call = nominal_method_index_call(tree, "answer")
    caller_record = full_index.records.first
    helper_call.span.validate_for!(parsed.revision)
    {
      helper_call.span.start_byte,
      helper_call.span.end_byte,
    }.should_not eq({
      caller_record.body_source_span.start_byte,
      caller_record.body_source_span.end_byte,
    })
    helper_call.span.start_byte.should be > caller_record.definition_span.start_byte

    root_span = tree.resolve(tree.root).span
    remaining = full_budget.used - 1
    attempts = 0
    matched_edge_span = false
    while remaining > 0 && attempts < 4_096 && !matched_edge_span
      budget = AdamasV2::ScalarCompileBudget.new
      budget.consume!(root_span, AdamasV2::ScalarCompileBudget::MAX_ITEMS - remaining)
      result = AdamasV2::NominalStaticMethodIndex.build(
        parsed,
        snapshot,
        certificate,
        budget,
        allow_helper_body_calls: true,
      )
      result.should be_a(AdamasV2::NominalStaticMethodIndexUnavailable)
      diagnostic = result.as(AdamasV2::NominalStaticMethodIndexUnavailable).diagnostic
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::BudgetExceeded)
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      range = diagnostic.range.as(AdamasV2::SourceSpan)
      range.validate_for!(parsed.revision)
      matched_edge_span = range.start_byte == helper_call.span.start_byte &&
                          range.end_byte == helper_call.span.end_byte
      remaining -= 1
      attempts += 1
    end
    matched_edge_span.should be_true
  end

  it "retains one typed method parameter as an exact ordered source fact" do
    parsed = nominal_method_index_parse(<<-CR, "typed-method-parameter")
      class Counter
        def self.answer(value : Int32) : Int32
          value + 1
        end
      end
      Counter.answer(41)
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    index = nominal_method_index_build(parsed)
    record = index.records.first
    signature = tree.resolve(record.signature_ref)
    parameter_node = tree.resolve(signature.children.first)
    parameter = record.parameters.first

    record.parameters.size.should eq(1)
    record.parameter_types.should eq([AdamasV2::ScalarValueType::Int32])
    parameter.name.should eq("value")
    parameter.value_type.should eq(AdamasV2::ScalarValueType::Int32)
    parameter.syntax_ref.should eq(parameter_node.ref)
    parameter_node.kind.method_parameter?.should be_true
    parameter_node.name_span.should_not be_nil
    parameter.name_span.start_byte.should eq(parameter_node.name_span.not_nil!.start_byte)
    parameter.name_span.end_byte.should eq(parameter_node.name_span.not_nil!.end_byte)
    tree.resolve(parameter_node.children.first).kind.path?.should be_true

    call = nominal_method_index_call(tree, "answer")
    resolution = nominal_method_index_resolution(index, parsed, call, argument_count: 1)
    resolution.success?.should be_true
    resolution.reference.should eq(record.reference)
    resolution.result_type.should eq(AdamasV2::ScalarValueType::Int32)
    resolution.parameter_types.should eq([AdamasV2::ScalarValueType::Int32])

    nominal_method_index_resolution(index, parsed, call, argument_count: 0).success?.should be_false
    nominal_method_index_resolution(index, parsed, call, argument_count: 2).success?.should be_false
    index.validate_publication!(parsed, parsed.revision, tree, index.snapshot, index.certificate)

    # The record publishes an owned view, not its backing signature vector.
    detached = record.parameters
    detached.clear
    record.parameters.size.should eq(1)
  end

  it "refuses multiple parameters at nominal-index admission" do
    multiple = nominal_method_index_parse(<<-CR, "multiple-method-parameters")
      class Counter
        def self.answer(left : Int32, right : Int32) : Int32
          left + right
        end
      end
      Counter.answer(40, 2)
      CR
    multiple.status.should eq(AdamasV2::ParseStatus::Complete), multiple.issue.try(&.message)
    multiple_snapshot, multiple_certificate = nominal_method_index_context(multiple)
    multiple_result = AdamasV2::NominalStaticMethodIndex.build(multiple, multiple_snapshot, multiple_certificate)
    multiple_result.should be_a(AdamasV2::NominalStaticMethodIndexUnavailable)
    multiple_result.as(AdamasV2::NominalStaticMethodIndexUnavailable).diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "rejects a generic method parameter at nominal-index type admission" do
    generic = nominal_method_index_parse(<<-CR, "generic-method-parameter")
      class Counter
        def self.answer(value : Array(Int32)) : Int32
          42
        end
      end
      Counter.answer(41)
      CR
    generic.status.should eq(AdamasV2::ParseStatus::Complete), generic.issue.try(&.message)
    generic_snapshot = AdamasV2::NominalIndexBuilder.build(generic).as(AdamasV2::NominalIndexIndexed).index
    generic_context = AdamasV2::OwnerContextIssuer.issue(generic, generic_snapshot)
    generic_context.should be_a(AdamasV2::OwnerContextIssued)
    issued = generic_context.as?(AdamasV2::OwnerContextIssued).not_nil!
    generic_result = AdamasV2::NominalStaticMethodIndex.build(generic, generic_snapshot, issued.certificate)
    generic_result.should be_a(AdamasV2::NominalStaticMethodIndexUnavailable)
    diagnostic = generic_result.as(AdamasV2::NominalStaticMethodIndexUnavailable).diagnostic
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("nominal static method parameter restriction must be one Int32 path")
    generic_tree = generic.tree.not_nil!
    definition = generic_tree.nodes.find { |node| node.kind.method_def? && node.name == "answer" }.not_nil!
    diagnostic.range.should eq(definition.span)
    definition.span.validate_for!(generic.revision)

    parameter = generic_tree.nodes.find(&.kind.method_parameter?).not_nil!
    restriction = generic_tree.resolve(parameter.children.first)
    restriction.span.validate_for!(generic.revision)
    String.new(generic.revision.bytes[restriction.span.start_byte.to_i...restriction.span.end_byte.to_i]).should eq("Array(Int32)")
  end

  it "rejects a foreign MethodParameter ref while preserving the canonical index binding" do
    source = <<-CR
      class Counter
        def self.answer(value : Int32) : Int32
          value + 1
        end
      end
      Counter.answer(41)
      CR
    parsed = nominal_method_index_parse(source, "parameter-provenance-local")
    index = nominal_method_index_build(parsed)
    original = index.records.first
    local_tree = parsed.tree.not_nil!
    signature = local_tree.resolve(original.signature_ref)
    local_parameter = local_tree.resolve(signature.children.first)

    foreign = nominal_method_index_parse(source, "parameter-provenance-foreign")
    foreign_tree = foreign.tree.not_nil!
    foreign_method = foreign_tree.nodes.find { |node| node.kind.method_def? && node.name == "answer" }.not_nil!
    foreign_signature = foreign_tree.resolve(foreign_method.children[1])
    foreign_parameter = foreign_tree.resolve(foreign_signature.children.first)
    foreign_parameter.kind.method_parameter?.should be_true
    foreign_parameter.name.should eq(local_parameter.name)
    foreign_parameter.name_span.not_nil!.start_byte.should eq(local_parameter.name_span.not_nil!.start_byte)
    foreign_parameter.ref.owner.should_not eq(local_parameter.ref.owner)

    canonical_parameter = original.parameters.first
    forged_parameter = AdamasV2::ScalarParameter.new(
      canonical_parameter.name,
      canonical_parameter.value_type,
      canonical_parameter.name_span,
      foreign_parameter.ref,
    )
    forged_record = AdamasV2::NominalStaticMethodRecord.new(
      original.reference,
      original.owner_proof,
      original.owner_declaration_ref,
      original.owner_name,
      original.owner_span,
      original.definition_ref,
      original.definition_name,
      original.definition_name_span,
      original.definition_span,
      original.receiver_ref,
      original.signature_ref,
      original.body_source_ref,
      original.body_source_span,
      [forged_parameter],
      original.result_type,
      original.body,
    )
    forged_record.reference.should eq(original.reference)
    forged_record.owner_proof.should be(original.owner_proof)
    forged_record.body.should be(original.body)
    forged_record.parameters.first.name_span.should eq(canonical_parameter.name_span)
    forged_record.parameters.first.syntax_ref.should eq(foreign_parameter.ref)

    index.project_replace_records_for_test!([forged_record])
    error = expect_raises(ArgumentError) do
      index.validate_publication!(parsed, parsed.revision, local_tree, index.snapshot, index.certificate)
    end
    error.message.not_nil!.should contain("parameter")
    error.message.not_nil!.should contain("source")
  end

  it "fails closed for wrong owners, missing methods, arity, and a forged receiver ref" do
    wrong_owner = nominal_method_index_parse(<<-CR, "wrong-owner")
      class South
        def self.combine : Int32
          10
        end
      end
      class North
        def self.merge : Int32
          32
        end
      end
      South.merge()
      CR
    index = nominal_method_index_build(wrong_owner)
    wrong_owner_call = nominal_method_index_call(wrong_owner.tree.not_nil!, "merge")
    nominal_method_index_resolution(index, wrong_owner, wrong_owner_call).success?.should be_false

    missing = nominal_method_index_parse(<<-CR, "missing-method")
      class Cedar
        def self.total : Int32
          42
        end
      end
      Cedar.absent()
      CR
    missing_index = nominal_method_index_build(missing)
    missing_call = nominal_method_index_call(missing.tree.not_nil!, "absent")
    nominal_method_index_resolution(missing_index, missing, missing_call).success?.should be_false

    wrong_arity = nominal_method_index_parse(<<-CR, "wrong-arity")
      class Maple
        def self.finish : Int32
          42
        end
      end
      Maple.finish(1)
      CR
    arity_index = nominal_method_index_build(wrong_arity)
    arity_call = nominal_method_index_call(wrong_arity.tree.not_nil!, "finish")
    nominal_method_index_resolution(arity_index, wrong_arity, arity_call, argument_count: 1).success?.should be_false

    valid = nominal_method_index_parse(nominal_method_index_source, "forged-receiver")
    valid_tree = valid.tree.not_nil!
    valid_index = nominal_method_index_build(valid)
    north_call = nominal_method_index_call(valid_tree, "merge")
    south_call = nominal_method_index_call(valid_tree, "combine")
    forged = nominal_method_index_resolution(valid_index, valid, north_call, south_call.children.first)
    forged.success?.should be_false
    wrong_kind = nominal_method_index_resolution(valid_index, valid, north_call, north_call.ref)
    wrong_kind.success?.should be_false
  end

  it "rejects foreign parse/tree contexts and foreign or out-of-bounds method refs" do
    parsed = nominal_method_index_parse(nominal_method_index_source, "bound-context")
    tree = parsed.tree.not_nil!
    snapshot, certificate = nominal_method_index_context(parsed)
    built = AdamasV2::NominalStaticMethodIndex.build(parsed, snapshot, certificate)
      .as(AdamasV2::NominalStaticMethodIndexBuilt).index
    built.bound_to?(parsed.revision, tree, snapshot, certificate).should be_true

    copied_tree = AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    built.bound_to?(parsed.revision, copied_tree, snapshot, certificate).should be_false
    other_snapshot, other_certificate = nominal_method_index_context(parsed)
    built.bound_to?(parsed.revision, tree, other_snapshot, other_certificate).should be_false

    foreign = nominal_method_index_parse(nominal_method_index_source, "foreign-context")
    foreign_call = nominal_method_index_call(foreign.tree.not_nil!, "merge")
    nominal_method_index_resolution(built, foreign, foreign_call).success?.should be_false
    expect_raises(ArgumentError) do
      built.certified_nominal_declaration_refs(foreign)
    end

    owner_ref = built.owner
    foreign_ref = AdamasV2::NominalStaticMethodRef.issue(AdamasV2::NominalStaticMethodTableOwner.issue, 0_i64)
    expect_raises(AdamasV2::NominalStaticMethodRef::OwnerMismatchError) { built.resolve(foreign_ref) }
    expect_raises(AdamasV2::NominalStaticMethodRef::InvalidIndexError) do
      built.resolve(AdamasV2::NominalStaticMethodRef.issue(owner_ref, -1_i64))
    end
    expect_raises(AdamasV2::NominalStaticMethodRef::InvalidIndexError) do
      built.resolve(AdamasV2::NominalStaticMethodRef.issue(owner_ref, Int64::MAX))
    end
  end

  it "rejects forged owner and ref subclasses before equality, dispatch, or table access" do
    parsed = nominal_method_index_parse(nominal_method_index_source, "forged-table-identities")
    index = nominal_method_index_build(parsed)
    count = index.records.size.to_i64

    forged_owner = AdamasV2.forged_method_owner(0_u64)
    forged_owner_ref = AdamasV2::NominalStaticMethodRef.issue(forged_owner, 0_i64)
    expect_raises(AdamasV2::NominalStaticMethodRef::OwnerMismatchError) do
      forged_owner_ref.validate_for!(index.table_owner, count)
    end
    expect_raises(AdamasV2::NominalStaticMethodRef::OwnerMismatchError) do
      index.resolve(forged_owner_ref)
    end
    AdamasV2.forged_method_owner_equality_calls(forged_owner).should eq(0)

    forged_expected_owner = AdamasV2.forged_method_owner(0_u64)
    expect_raises(AdamasV2::NominalStaticMethodRef::OwnerMismatchError) do
      index.records.first.reference.validate_for!(forged_expected_owner, count)
    end
    AdamasV2.forged_method_owner_equality_calls(forged_expected_owner).should eq(0)

    dispatching_ref = AdamasV2.dispatching_method_ref(index.table_owner, 0_i64)
    expect_raises(ArgumentError) { index.resolve(dispatching_ref) }
    AdamasV2.dispatching_method_ref_calls(dispatching_ref).should eq({0, 0})
  end

  it "rejects unused, effectful, reopened, inherited, and multi-method owner units before publication" do
    empty = nominal_method_index_parse("class EmptyOwner\nend\n", "empty-class")
    empty_snapshot, empty_certificate = nominal_method_index_context(empty)
    empty_result = AdamasV2::NominalStaticMethodIndex.build(empty, empty_snapshot, empty_certificate)
    empty_result.should be_a(AdamasV2::NominalStaticMethodIndexUnavailable)

    effectful = nominal_method_index_parse(<<-CR, "class-effect")
      class EffectOwner
        @@seed = 19
        def self.answer : Int32
          42
        end
      end
      EffectOwner.answer()
      CR
    effect_snapshot = AdamasV2::NominalIndexBuilder.build(effectful).as(AdamasV2::NominalIndexIndexed).index
    effect_context = AdamasV2::OwnerContextIssuer.issue(effectful, effect_snapshot)
    effect_context.should be_a(AdamasV2::OwnerContextUnavailable)

    extra_method = nominal_method_index_parse(<<-CR, "extra-method")
      class ExtraOwner
        def self.answer : Int32
          42
        end
        def self.other : Int32
          1
        end
      end
      ExtraOwner.answer()
      CR
    extra_snapshot, extra_certificate = nominal_method_index_context(extra_method)
    extra_certificate.bound_to?(extra_method.revision, extra_method.tree.not_nil!, extra_snapshot).should be_true
    extra_index_result = AdamasV2::NominalStaticMethodIndex.build(extra_method, extra_snapshot, extra_certificate)
    extra_index_result.should be_a(AdamasV2::NominalStaticMethodIndexUnavailable)
    extra_index_result.as(AdamasV2::NominalStaticMethodIndexUnavailable).diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    constructor = nominal_method_index_parse(<<-CR, "constructor-guard")
      class ConstructorOwner
        def self.new : Int32
          1
        end
      end
      CR
    constructor.status.should eq(AdamasV2::ParseStatus::Complete)
    constructor_snapshot, constructor_certificate = nominal_method_index_context(constructor)
    constructor_result = AdamasV2::NominalStaticMethodIndex.build(constructor, constructor_snapshot, constructor_certificate)
    constructor_result.should be_a(AdamasV2::NominalStaticMethodIndexUnavailable)
    constructor_result.as(AdamasV2::NominalStaticMethodIndexUnavailable).diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)

    ineligible = nominal_method_index_parse("class ChildOwner < Object\nend\n", "explicit-parent")
    ineligible_snapshot = AdamasV2::NominalIndexBuilder.build(ineligible).as(AdamasV2::NominalIndexIndexed).index
    AdamasV2::OwnerContextIssuer.issue(ineligible, ineligible_snapshot).should be_a(AdamasV2::OwnerContextUnavailable)

    reopened = nominal_method_index_parse("class Reopened\nend\nclass Reopened\nend\n", "reopened")
    reopened_snapshot = AdamasV2::NominalIndexBuilder.build(reopened).as(AdamasV2::NominalIndexIndexed).index
    AdamasV2::OwnerContextIssuer.issue(reopened, reopened_snapshot).should be_a(AdamasV2::OwnerContextUnavailable)
  end

  it "rejects a certificate subtype before invoking its overridden authority methods" do
    parsed = nominal_method_index_parse(<<-CR, "forged-certificate")
      class ForgedOwner
        def self.answer : Int32
          42
        end
      end
      ForgedOwner.answer()
      CR
    snapshot = AdamasV2::NominalIndexBuilder.build(parsed).as(AdamasV2::NominalIndexIndexed).index
    forged = AdamasV2.forged_index_owner_context_certificate(parsed, snapshot)
    result = AdamasV2::NominalStaticMethodIndex.build(parsed, snapshot, forged)
    result.should be_a(AdamasV2::NominalStaticMethodIndexUnavailable)
    AdamasV2.forged_index_owner_context_certificate_dispatched?(forged).should be_false
  end

  it "keeps an explicit-result typed block formal outside nominal static method admission" do
    parsed = nominal_method_index_parse(<<-CR, "typed-block-formal-with-result")
      class TypedBlockNativeHost
        def parse(&callback : -> NodeRef) : Int32
          0
        end
      end
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    tree = parsed.tree.not_nil!
    definition = tree.nodes.find { |node| node.kind.method_def? && node.name == "parse" }.not_nil!
    definition.children.size.should eq(2)
    signature = tree.resolve(definition.children.first)
    signature.children.size.should eq(2)
    tree.resolve(signature.children.first).kind.method_block_parameter?.should be_true
    tree.resolve(signature.children.last).kind.path?.should be_true

    snapshot, certificate = nominal_method_index_context(parsed)
    certificate.bound_to?(parsed.revision, tree, snapshot).should be_true
    result = AdamasV2::NominalStaticMethodIndex.build(parsed, snapshot, certificate)
    result.should be_a(AdamasV2::NominalStaticMethodIndexUnavailable)
    diagnostic = result.as(AdamasV2::NominalStaticMethodIndexUnavailable).diagnostic
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("class body must contain one direct public def self method")
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    range = diagnostic.range.as(AdamasV2::SourceSpan)
    range.validate_for!(parsed.revision)
    range.start_byte.should eq(definition.span.start_byte)
    range.end_byte.should eq(definition.span.end_byte)
  end

  it "parses a direct-self wildcard callback and refuses it at native parameter shape" do
    parsed = nominal_method_index_parse(<<-CR, "self-wildcard-block-formal")
      class TypedBlockNativeHost
        def self.parse(&callback : String -> _) : Int32
          0
        end
      end
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    tree = parsed.tree.not_nil!
    definition = tree.nodes.find { |node| node.kind.method_def? && node.name == "parse" }.not_nil!
    receiver = tree.resolve(definition.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    signature = tree.resolve(definition.children[1])
    signature.children.size.should eq(2)
    formal = tree.resolve(signature.children.first)
    formal.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBlockParameter)
    proc_type = tree.resolve(formal.children.first)
    tree.resolve(proc_type.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::WildcardType)

    snapshot, certificate = nominal_method_index_context(parsed)
    certificate.bound_to?(parsed.revision, tree, snapshot).should be_true
    result = AdamasV2::NominalStaticMethodIndex.build(parsed, snapshot, certificate)
    result.should be_a(AdamasV2::NominalStaticMethodIndexUnavailable)
    diagnostic = result.as(AdamasV2::NominalStaticMethodIndexUnavailable).diagnostic
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("nominal static method parameter must be one explicitly typed positional MethodParameter")
    diagnostic.range.should eq(formal.span)
  end

  it "does not treat a no-result method's sole block formal as a native result type" do
    parsed = nominal_method_index_parse(<<-CR, "typed-block-formal-without-result")
      class TypedBlockNativeHost
        def parse(&callback : -> NodeRef)
          0
        end
      end
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    tree = parsed.tree.not_nil!
    definition = tree.nodes.find { |node| node.kind.method_def? && node.name == "parse" }.not_nil!
    definition.children.size.should eq(2)
    signature = tree.resolve(definition.children.first)
    signature.children.size.should eq(1)
    tree.resolve(signature.children.first).kind.method_block_parameter?.should be_true

    snapshot, certificate = nominal_method_index_context(parsed)
    certificate.bound_to?(parsed.revision, tree, snapshot).should be_true
    result = AdamasV2::NominalStaticMethodIndex.build(parsed, snapshot, certificate)
    result.should be_a(AdamasV2::NominalStaticMethodIndexUnavailable)
    diagnostic = result.as(AdamasV2::NominalStaticMethodIndexUnavailable).diagnostic
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("class body must contain one direct public def self method")
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    range = diagnostic.range.as(AdamasV2::SourceSpan)
    range.validate_for!(parsed.revision)
    range.start_byte.should eq(definition.span.start_byte)
    range.end_byte.should eq(definition.span.end_byte)
  end
end
