require "spec"
require "../../src/adamas_v2"

private ADAMAS_LOCAL_INFERENCE_SOURCE = <<-CRYSTAL
  def same(left : T, right : T) : T forall T
    left
  end

  def read_count() : Int32
    2_i32
  end

  def read_flag() : Bool
    true
  end

  same(1_i32, read_count())
  same(1_i32, read_flag())
  same(false, read_flag())
  same(1_i32)
  CRYSTAL

private class AdamasLocalInferenceFixture
  getter sources : AdamasV2::ProjectHirSourceSnapshot
  getter parsed : AdamasV2::ParsedSourceSnapshot
  getter index : AdamasV2::ProjectCallableIndex
  getter candidate : AdamasV2::ProjectCallableCandidateTemplate
  getter sites : Array(AdamasV2::ProjectDeclarationCallSite)

  def initialize(@parsed : AdamasV2::ParsedSourceSnapshot = self.class.parse(ADAMAS_LOCAL_INFERENCE_SOURCE))
    budget = AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 1,
      max_nodes: 1_024_i64,
      max_require_edges: 1_i64,
      max_events: 2_048_i64,
      max_unit_depth: 1,
      max_ast_depth: 64,
      max_total_source_bytes: 16_384_i64,
    )
    @sources = AdamasV2::ProjectHirSourceSnapshot.capture(@parsed, budget).as(AdamasV2::ProjectHirSourceSnapshot)
    @index = AdamasV2::ProjectCallableIndex.from_snapshot(@sources)
    @candidate = AdamasV2::ProjectCallableCandidateCatalog.from_index(@index).templates.find! { |template| template.event.name == "same" }
    @sites = @index.inventory.call_sites.select { |site| site.name == "same" }.sort_by(&.call_span.start_byte)
    @sites.size.should eq(4)
  end

  def self.parse(source : String) : AdamasV2::ParsedSourceSnapshot
    path = File.expand_path("adamas-local-generic-fixture.cr")
    key = AdamasV2::SourceUnitKey.new("adamas-local-generic-spec", path, "root")
    revision = AdamasV2::SourceRevision.capture(key, source.to_slice)
    unit = AdamasV2::CapturedUnit.new(path, revision, 0_u64)
    parse = AdamasV2::Parser.new(revision).parse
    parse.status.should eq(AdamasV2::ParseStatus::Complete)
    sources = AdamasV2::ProjectSourceSnapshot.new(
      key, {key => unit}, ([] of AdamasV2::LocalRequireEdge),
      AdamasV2::SourceClosureStatus::CapturedForLocalProfile, AdamasV2::SourceCaptureStatus::Stable,
    )
    AdamasV2::ParsedSourceSnapshot.new(
      sources, {key => parse}, ([] of AdamasV2::CompileDiagnostic), AdamasV2::CompileReadiness::ReadyForSemanticPhase,
    )
  end

  def match(site, facts)
    AdamasV2::ProjectHirTypeUnifier.match_local_formals(@index, site, @candidate, facts, @sources)
  end

  def fact(site, position, kind : AdamasV2::ProjectHirPrimitiveType)
    argument = @sources.handle(site.call_children[position].source_ref)
    AdamasV2::ProjectHirArgumentTypeFact.new(argument, AdamasV2::ProjectHirPrimitiveTypeKey.new(kind))
  end
end

describe "Adamas local generic inference" do
  it "resumes either argument order and keeps interleaved calls independent" do
    fixture = AdamasLocalInferenceFixture.new
    int_site = fixture.sites[0]
    bool_site = fixture.sites[2]
    pending = fixture.match(int_site, [] of AdamasV2::ProjectHirArgumentTypeFact).as(AdamasV2::ProjectHirFormalPending)
    pending.missing_arguments.map(&.source_ref).should eq(int_site.call_children.map(&.source_ref))
    pending.missing_arguments.clear
    pending.missing_arguments.size.should eq(2)

    calls = { {int_site, AdamasV2::ProjectHirPrimitiveType::Int32}, {bool_site, AdamasV2::ProjectHirPrimitiveType::Bool} }
    { {0, 1}, {1, 0} }.each do |first, last|
      staged = calls.map do |site, kind|
        ordered = [fixture.fact(site, first, kind), fixture.fact(site, last, kind)]
        partial = fixture.match(site, [ordered.first]).as(AdamasV2::ProjectHirFormalPending)
        partial.call_site.same?(site).should be_true
        partial.candidate_declaration_ref.should eq(fixture.candidate.event.source_ref)
        partial.missing_arguments.map(&.source_ref).should eq([ordered.last.argument.source_ref])
        {site, kind, ordered}
      end

      staged.reverse_each do |site, kind, ordered|
        solved = fixture.match(site, ordered).as(AdamasV2::ProjectHirFormalApplicable)
        solved.call_site.same?(site).should be_true
        solved.type_bindings.map(&.argument).should eq([AdamasV2::ProjectHirPrimitiveTypeKey.new(kind)])
        solved.formal_argument_mapping.map(&.actual_argument_index).should eq([0, 1])
      end
    end
  end

  it "reports the authored conflicting argument in either completion order" do
    fixture = AdamasLocalInferenceFixture.new
    site = fixture.sites[1]
    facts = [
      fixture.fact(site, 0, AdamasV2::ProjectHirPrimitiveType::Int32),
      fixture.fact(site, 1, AdamasV2::ProjectHirPrimitiveType::Bool),
    ]
    [facts, facts.reverse].each do |ordered|
      fixture.match(site, [ordered.first]).should be_a(AdamasV2::ProjectHirFormalPending)
      rejected = fixture.match(site, ordered).as(AdamasV2::ProjectHirFormalNotApplicable)
      rejected.reason.should eq(AdamasV2::ProjectHirFormalNotApplicableReason::RepeatedTypeVariableMismatch)
      argument = rejected.conflicting_argument.not_nil!
      argument.source_ref.should eq(site.call_children[1].source_ref)
      span = fixture.sources.resolve(argument).span
      ADAMAS_LOCAL_INFERENCE_SOURCE.byte_slice(span.start_byte, span.end_byte - span.start_byte).should eq("read_flag()")
    end
  end

  it "rejects conflicting ownership, duplicate facts and unsupported keys before completion" do
    fixture = AdamasLocalInferenceFixture.new
    site = fixture.sites.first
    int32 = AdamasV2::ProjectHirPrimitiveType::Int32
    first = fixture.fact(site, 0, int32)
    second = fixture.fact(site, 1, int32)
    another_call = fixture.fact(fixture.sites[1], 1, int32)
    symbolic_key = AdamasV2::ProjectHirForallTypeVariableKey.new(fixture.candidate.event.source_ref, 0)
    unsupported = AdamasV2::ProjectHirArgumentTypeFact.new(second.argument, symbolic_key)
    unknown_primitive = AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType.new(99))
    unrecognized = AdamasV2::ProjectHirArgumentTypeFact.new(second.argument, unknown_primitive)

    recaptured = AdamasLocalInferenceFixture.new(fixture.parsed)
    outside_snapshot = recaptured.fact(recaptured.sites.first, 1, int32)
    outside_snapshot.argument.source_ref.should eq(second.argument.source_ref)
    stale = AdamasLocalInferenceFixture.new(AdamasLocalInferenceFixture.parse(ADAMAS_LOCAL_INFERENCE_SOURCE + "\n# edited"))
    stale_fact = stale.fact(stale.sites.first, 1, int32)
    stale_fact.argument.source_ref.source_revision.id.should_not eq(second.argument.source_ref.source_revision.id)

    [first, another_call, unsupported, unrecognized, outside_snapshot, stale_fact].each do |invalid|
      outcome = fixture.match(site, [first, invalid]).as(AdamasV2::ProjectHirFormalApplicabilityUnknown)
      outcome.reason.should eq(AdamasV2::ProjectHirFormalUnknownReason::UnsupportedBindingForm)
    end
    fixture.match(site, [first, second]).should be_a(AdamasV2::ProjectHirFormalApplicable)
  end

  it "reports a known arity mismatch with unresolved argument types" do
    fixture = AdamasLocalInferenceFixture.new
    site = fixture.sites.last
    rejected = fixture.match(site, [] of AdamasV2::ProjectHirArgumentTypeFact).as(AdamasV2::ProjectHirFormalNotApplicable)
    rejected.reason.should eq(AdamasV2::ProjectHirFormalNotApplicableReason::ArityMismatch)
    rejected.conflicting_argument.should be_nil
  end
end
