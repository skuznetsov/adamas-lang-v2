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

private ADAMAS_INVARIANT_INFERENCE_SOURCE = <<-ADAMAS
  abstract class Animal
  end

  class Dog < Animal
  end

  class Cat < Animal
  end

  struct Box(Item)
  end

  def append(items: Array of type T, item: T) -> T
    items.push(item)
    item
  end

  def nested(items: Array(Array(type T)), item: T) -> T
    item
  end

  def pair(left: Array(type T), right: Array(T), item: T) -> T
    item
  end

  def same(left: type T, right: T) -> T
    left
  end

  def put(item: type T, items: Array(T)) -> T
    item
  end

  def read_animals(animals : Array(Animal)) : Array(Animal)
    animals
  end

  def examine(animals : Array(Animal), dogs : Array(Dog), dog : Dog, cat : Cat, animal : Animal, teams : Array(Array(Animal)), boxes : Array(Box(Animal)))
    append(animals, dog)
    append(dogs, animal)
    append(read_animals(animals), dog)
    append(dogs, dog)
    append(dogs, cat)
    nested(teams, dog)
    nested(boxes, dog)
    pair(animals, dogs, dog)
    same(dog, cat)
    same(dog, dog)
    same(dogs, dogs)
    put(dog, animals)
    put(animal, dogs)
  end
  ADAMAS

private class AdamasLocalInferenceFixture
  getter sources : AdamasV2::ProjectHirSourceSnapshot
  getter parsed : AdamasV2::ParsedSourceSnapshot
  getter index : AdamasV2::ProjectCallableIndex
  getter candidate : AdamasV2::ProjectCallableCandidateTemplate
  getter sites : Array(AdamasV2::ProjectDeclarationCallSite)

  def initialize(
    @parsed : AdamasV2::ParsedSourceSnapshot = self.class.parse(ADAMAS_LOCAL_INFERENCE_SOURCE),
    name : String = "same",
  )
    budget = AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 1,
      max_nodes: 1_024_i64,
      max_require_edges: 1_i64,
      max_events: 2_048_i64,
      max_unit_depth: 1,
      max_ast_depth: 64,
      max_total_source_bytes: 16_384_i64,
    )
    capture = AdamasV2::ProjectHirSourceSnapshot.capture(@parsed, budget)
    capture.should be_a(AdamasV2::ProjectHirSourceSnapshot), capture.as?(AdamasV2::ProjectHirRejected).try(&.message)
    @sources = capture.as(AdamasV2::ProjectHirSourceSnapshot)
    @index = AdamasV2::ProjectCallableIndex.from_snapshot(@sources)
    @candidate = AdamasV2::ProjectCallableCandidateCatalog.from_index(@index).templates.find! { |template| template.event.name == name }
    @sites = @index.inventory.call_sites.select { |site| site.name == name }.sort_by(&.call_span.start_byte)
  end

  def self.parse(
    source : String,
    profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::Crystal,
  ) : AdamasV2::ParsedSourceSnapshot
    extension = profile.experimental_adamas? ? "adm" : "cr"
    path = File.expand_path("adamas-local-generic-fixture.#{extension}")
    key = AdamasV2::SourceUnitKey.new("adamas-local-generic-spec", path, "root")
    revision = AdamasV2::SourceRevision.capture(key, source.to_slice)
    unit = AdamasV2::CapturedUnit.new(path, revision, 0_u64, language_profile: profile)
    parse = AdamasV2::Parser.new(revision, language_profile: profile).parse
    parse.status.complete?.should be_true, parse.issue.try(&.message)
    sources = AdamasV2::ProjectSourceSnapshot.new(
      key, {key => unit}, ([] of AdamasV2::LocalRequireEdge),
      AdamasV2::SourceClosureStatus::CapturedForLocalProfile, AdamasV2::SourceCaptureStatus::Stable,
    )
    AdamasV2::ParsedSourceSnapshot.new(
      sources, {key => parse}, ([] of AdamasV2::CompileDiagnostic), AdamasV2::CompileReadiness::ReadyForSemanticPhase,
    )
  end

  def match(site, facts, expected : AdamasV2::ProjectHirTypeKey? = nil)
    AdamasV2::ProjectHirTypeUnifier.match_local_formals(@index, site, @candidate, facts, @sources, expected_result_type: expected)
  end

  def fact(site, position, kind : AdamasV2::ProjectHirPrimitiveType)
    argument = @sources.handle(site.call_children[position].source_ref)
    AdamasV2::ProjectHirArgumentTypeFact.new(argument, AdamasV2::ProjectHirPrimitiveTypeKey.new(kind))
  end
end

describe "Adamas local generic inference" do
  it "keeps bare scalar matching independent of G3 nominal authority" do
    source = <<-ADAMAS
      class Object
      end

      def same(left: type T, right: T) -> T
        left
      end

      same(1_i32, 2_i32)
      ADAMAS
    parsed = AdamasLocalInferenceFixture.parse(source, AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
    fixture = AdamasLocalInferenceFixture.new(parsed)
    site = fixture.sites.first
    int = AdamasV2::ProjectHirPrimitiveType::Int32
    facts = [fixture.fact(site, 0, int), fixture.fact(site, 1, int)]
    AdamasV2::ProjectHirLocalTypes.new(fixture.sources).valid?(facts.first.type_key).should be_false
    fixture.match(site, [facts.last]).as?(AdamasV2::ProjectHirFormalPending).not_nil!
    applicable = fixture.match(site, facts.reverse).as?(AdamasV2::ProjectHirFormalApplicable).not_nil!
    applicable.type_bindings.first.argument.should eq(facts.first.type_key)
  end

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

# The arguments of examine are pretyped in this fixture. The matcher gets
# their checked types through the same fact interface as the scalar matcher.
private class AdamasInvariantInferenceFixture < AdamasLocalInferenceFixture
  @types : AdamasV2::ProjectHirLocalTypes

  def initialize(name : String, parsed : AdamasV2::ParsedSourceSnapshot = self.class.parse_invariant)
    super(parsed, name)
    @types = AdamasV2::ProjectHirLocalTypes.new(sources)
  end

  def self.parse_invariant(source : String = ADAMAS_INVARIANT_INFERENCE_SOURCE)
    parse(source, AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  end

  def type_of(parameter : String) : AdamasV2::ProjectHirTypeKey?
    signature = signature_of("examine")
    tree = sources.tree_for(signature.source_ref.unit_key)
    parameter_ref = sources.resolve(signature).children.find! { |ref| tree.resolve(ref).name == parameter }
    type_ref = tree.resolve(parameter_ref).children.first
    @types.resolve_root_annotation(sources.handle(signature.source_ref.unit_key, tree, type_ref))
  end

  def facts(site) : Array(AdamasV2::ProjectHirArgumentTypeFact)
    site.call_children.map do |argument|
      expression = sources.resolve(argument)
      type = case
             when expression.kind.var?
               type_of(expression.name.not_nil!)
             when expression.kind.call? && expression.name == "read_animals"
               signature = signature_of("read_animals")
               tree = sources.tree_for(signature.source_ref.unit_key)
               type_ref = sources.resolve(signature).children.last
               @types.resolve_root_annotation(sources.handle(signature.source_ref.unit_key, tree, type_ref))
             end
      AdamasV2::ProjectHirArgumentTypeFact.new(argument, type.not_nil!)
    end
  end

  private def signature_of(name : String) : AdamasV2::ProjectHirNodeHandle
    index.inventory.events.find! { |event| event.name == name }.signature.not_nil!
  end
end

describe "Adamas invariant generic inference" do
  it "waits for a deferred array expression and fixes the formal in either evidence order" do
    fixture = AdamasInvariantInferenceFixture.new("append")
    [fixture.sites[0], fixture.sites[2]].each do |site|
      pending = fixture.match(site, [] of AdamasV2::ProjectHirArgumentTypeFact).as?(AdamasV2::ProjectHirFormalPending).not_nil!
      pending.missing_arguments.should eq(site.call_children)
      facts = fixture.facts(site)
      [facts, facts.reverse].each do |ordered|
        partial = fixture.match(site, [ordered.first]).as?(AdamasV2::ProjectHirFormalPending).not_nil!
        partial.missing_arguments.should eq([ordered.last.argument])
        resolved = fixture.match(site, ordered).as?(AdamasV2::ProjectHirFormalApplicable).not_nil!
        resolved.type_bindings.map(&.argument).should eq([fixture.type_of("animal")])
        resolved.formal_argument_mapping.map(&.actual_argument_index).should eq([0, 1])
      end
    end
  end

  it "explains the fixed formal and failed subtype at both authored argument spans" do
    fixture = AdamasInvariantInferenceFixture.new("append")
    site = fixture.sites[1]
    facts = fixture.facts(site)
    outcomes = [facts, facts.reverse].map do |ordered|
      fixture.match(site, [ordered.first]).as?(AdamasV2::ProjectHirFormalPending).not_nil!
      outcome = fixture.match(site, ordered).as?(AdamasV2::ProjectHirFormalNotApplicable).not_nil!
      outcome.reason.should eq(AdamasV2::ProjectHirFormalNotApplicableReason::SubtypeConstraintMismatch)
      outcome.conflicting_argument.should eq(site.call_children.last)
      outcome.explanation.not_nil!
    end
    outcomes.first.should eq(outcomes.last)

    explanation = outcomes.first
    explanation.formal.should eq(AdamasV2::ProjectHirForallTypeVariableKey.new(fixture.candidate.event.source_ref, 0))
    explanation.formal_name.should eq("T")
    explanation.reason.should eq(AdamasV2::ProjectHirFormalNotApplicableReason::SubtypeConstraintMismatch)
    explanation.bound_type.should eq(fixture.type_of("dog"))
    explanation.binding.type_key.should eq(fixture.type_of("dogs"))
    explanation.conflict.type_key.should eq(fixture.type_of("animal"))
    [explanation.binding, explanation.conflict].each_with_index do |evidence, position|
      evidence.argument.should eq(site.call_children[position])
      evidence.span.validate_for!(evidence.argument.source_ref.source_revision)
    end
    offset = ADAMAS_INVARIANT_INFERENCE_SOURCE.index("append(dogs, animal)").not_nil!.to_i64
    explanation.binding.span.start_byte.should eq(offset + 7)
    explanation.binding.span.end_byte.should eq(offset + 11)
    explanation.conflict.span.start_byte.should eq(offset + 13)
    explanation.conflict.span.end_byte.should eq(offset + 19)
    explanation.message.should eq("Array of Dog fixes T = Dog because Array is invariant. Animal must be a subtype of Dog.")
  end

  it "uses parentheses for Array applications nested in an explanation type" do
    source = ADAMAS_INVARIANT_INFERENCE_SOURCE.sub("same(dogs, dogs)", "same(teams, dogs)")
    fixture = AdamasInvariantInferenceFixture.new("same", AdamasInvariantInferenceFixture.parse_invariant(source))
    site = fixture.sites.last
    rejected = fixture.match(site, fixture.facts(site)).as?(AdamasV2::ProjectHirFormalNotApplicable).not_nil!
    rejected.reason.should eq(AdamasV2::ProjectHirFormalNotApplicableReason::RepeatedTypeVariableMismatch)
    rejected.explanation.not_nil!.message.should eq(
      "Array of Array(Animal) fixes T = Array of Array(Animal). Array of Dog must equal Array of Array(Animal)."
    )
  end

  it "checks explicit ancestry even when the invariant parameter follows the bare parameter" do
    transitive = <<-ADAMAS
      class Mammal < Animal
      end

      class Dog < Mammal
      ADAMAS
    source = ADAMAS_INVARIANT_INFERENCE_SOURCE.sub("class Dog < Animal", transitive)
    fixture = AdamasInvariantInferenceFixture.new("put", AdamasInvariantInferenceFixture.parse_invariant(source))
    valid, invalid = fixture.sites
    resolved = fixture.match(valid, fixture.facts(valid)).as?(AdamasV2::ProjectHirFormalApplicable).not_nil!
    resolved.type_bindings.first.argument.should eq(fixture.type_of("animal"))
    rejected = fixture.match(invalid, fixture.facts(invalid).reverse).as?(AdamasV2::ProjectHirFormalNotApplicable).not_nil!
    rejected.reason.should eq(AdamasV2::ProjectHirFormalNotApplicableReason::SubtypeConstraintMismatch)
    explanation = rejected.explanation.not_nil!
    explanation.binding.argument.should eq(invalid.call_children[1])
    explanation.conflict.argument.should eq(invalid.call_children[0])
  end

  it "matches the same nested Array identity and refuses a different inner constructor" do
    fixture = AdamasInvariantInferenceFixture.new("nested")
    teams, boxes = fixture.sites
    resolved = fixture.match(teams, fixture.facts(teams).reverse).as?(AdamasV2::ProjectHirFormalApplicable).not_nil!
    resolved.type_bindings.first.argument.should eq(fixture.type_of("animal"))
    rejected = fixture.match(boxes, fixture.facts(boxes)).as?(AdamasV2::ProjectHirFormalNotApplicable).not_nil!
    rejected.reason.should eq(AdamasV2::ProjectHirFormalNotApplicableReason::InvariantConstructorMismatch)
    rejected.conflicting_argument.should eq(boxes.call_children.first)
  end

  it "keeps the matched invariant declaration outside the scalar entry point" do
    fixture = AdamasInvariantInferenceFixture.new("append")
    site = fixture.sites.first
    facts = fixture.facts(site)
    fixture.match(site, facts).as?(AdamasV2::ProjectHirFormalApplicable).not_nil!
    scalar = AdamasV2::ProjectHirTypeUnifier.match_formals(
      fixture.index, site, fixture.candidate, facts.map(&.type_key), fixture.sources
    ).as?(AdamasV2::ProjectHirFormalApplicabilityUnknown).not_nil!
    scalar.reason.should eq(AdamasV2::ProjectHirFormalUnknownReason::UnsupportedFormalType)
  end

  it "rejects an unsafe mutable alias and a later write through the same append contract" do
    pair = AdamasInvariantInferenceFixture.new("pair")
    pair_site = pair.sites.first
    rejected = pair.match(pair_site, pair.facts(pair_site).reverse).as?(AdamasV2::ProjectHirFormalNotApplicable).not_nil!
    rejected.reason.should eq(AdamasV2::ProjectHirFormalNotApplicableReason::InvariantTypeArgumentMismatch)
    rejected.explanation.not_nil!.bound_type.should eq(pair.type_of("animal"))
    rejected.conflicting_argument.should eq(pair_site.call_children[1])

    append = AdamasInvariantInferenceFixture.new("append", pair.parsed)
    correct_write = append.sites[3]
    wrong_write = append.sites[4]
    facts = append.facts(correct_write)
    append.match(correct_write, facts).as?(AdamasV2::ProjectHirFormalApplicable).not_nil!
    wrong = append.match(wrong_write, append.facts(wrong_write)).as?(AdamasV2::ProjectHirFormalNotApplicable).not_nil!
    wrong.reason.should eq(AdamasV2::ProjectHirFormalNotApplicableReason::SubtypeConstraintMismatch)
    wrong.explanation.not_nil!.bound_type.should eq(append.type_of("dog"))
    resolved = append.match(correct_write, facts.reverse).as?(AdamasV2::ProjectHirFormalApplicable).not_nil!
    resolved.type_bindings.first.argument.should eq(append.type_of("dog"))
  end

  it "checks a bare result expectation after completing independent input bindings" do
    fixture = AdamasInvariantInferenceFixture.new("same")
    mixed, uniform, arrays = fixture.sites
    animal = fixture.type_of("animal").not_nil!
    facts = fixture.facts(mixed)
    [facts, facts.reverse].each do |ordered|
      fixture.match(mixed, [ordered.first], animal).as?(AdamasV2::ProjectHirFormalPending).not_nil!
      rejected = fixture.match(mixed, ordered, animal).as?(AdamasV2::ProjectHirFormalNotApplicable).not_nil!
      rejected.reason.should eq(AdamasV2::ProjectHirFormalNotApplicableReason::RepeatedTypeVariableMismatch)
    end

    resolved = fixture.match(uniform, fixture.facts(uniform), animal).as?(AdamasV2::ProjectHirFormalApplicable).not_nil!
    resolved.type_bindings.first.argument.should eq(fixture.type_of("dog"))
    rejected = fixture.match(arrays, fixture.facts(arrays), fixture.type_of("animals")).as?(AdamasV2::ProjectHirFormalNotApplicable).not_nil!
    rejected.reason.should eq(AdamasV2::ProjectHirFormalNotApplicableReason::ResultTypeMismatch)
  end

  it "refuses a foreign nominal key paired with an otherwise valid argument handle" do
    fixture = AdamasInvariantInferenceFixture.new("append")
    foreign = AdamasInvariantInferenceFixture.new("append", fixture.parsed)
    site = fixture.sites.first
    facts = fixture.facts(site)
    foreign_array = AdamasV2::ProjectHirArgumentTypeFact.new(facts.first.argument, foreign.type_of("animals").not_nil!)
    rejected = fixture.match(site, [foreign_array, facts.last]).as?(AdamasV2::ProjectHirFormalApplicabilityUnknown).not_nil!
    rejected.reason.should eq(AdamasV2::ProjectHirFormalUnknownReason::UnsupportedBindingForm)
    fixture.match(site, facts).as?(AdamasV2::ProjectHirFormalApplicable).not_nil!
  end

  it "refuses type terms beyond the bounded depth" do
    fixture = AdamasInvariantInferenceFixture.new("append")
    site = fixture.sites.first
    facts = fixture.facts(site)
    type = facts.first.type_key
    AdamasV2::ProjectHirLocalTypes::MAX_TYPE_DEPTH.times do
      type = AdamasV2::ProjectHirApplicationTypeKey.new(AdamasV2::ProjectHirBuiltinTypeConstructor::Array, type)
    end
    deep = AdamasV2::ProjectHirArgumentTypeFact.new(facts.first.argument, type)
    rejected = fixture.match(site, [deep, facts.last]).as?(AdamasV2::ProjectHirFormalApplicabilityUnknown).not_nil!
    rejected.reason.should eq(AdamasV2::ProjectHirFormalUnknownReason::UnsupportedBindingForm)
  end

  it "leaves incomplete or ambiguous class ancestry unresolved" do
    [
      ADAMAS_INVARIANT_INFERENCE_SOURCE.sub("class Dog < Animal", "class Dog < Missing"),
      ADAMAS_INVARIANT_INFERENCE_SOURCE.sub("class Dog < Animal", "class Dog < Kennel::Animal"),
      ADAMAS_INVARIANT_INFERENCE_SOURCE.sub("abstract class Animal", "abstract class Animal < Dog"),
      ADAMAS_INVARIANT_INFERENCE_SOURCE + "\nclass Dog\nend",
    ].each do |source|
      fixture = AdamasInvariantInferenceFixture.new("append", AdamasInvariantInferenceFixture.parse_invariant(source))
      fixture.type_of("dog").should be_nil
      fixture.type_of("dogs").should be_nil
    end
  end

  it "keeps namespaces and same-spelling classes out of the root ancestry proof" do
    source = <<-ADAMAS
      module Kennel
        class Dog
        end
      end

      #{ADAMAS_INVARIANT_INFERENCE_SOURCE.sub("dog : Dog", "dog : Kennel::Dog")}
      ADAMAS
    fixture = AdamasInvariantInferenceFixture.new("append", AdamasInvariantInferenceFixture.parse_invariant(source))
    fixture.type_of("dog").should be_nil
    fixture.type_of("dogs").should_not be_nil
  end

  it "refuses both a shadowed intrinsic and a declaration that could introduce it" do
    [
      "\nclass Array(Item)\nend",
      "\nalias Array = Box",
    ].each do |addition|
      parsed = AdamasInvariantInferenceFixture.parse_invariant(ADAMAS_INVARIANT_INFERENCE_SOURCE + addition)
      fixture = AdamasInvariantInferenceFixture.new("append", parsed)
      fixture.type_of("animals").should be_nil
      outcome = fixture.match(fixture.sites.first, [] of AdamasV2::ProjectHirArgumentTypeFact)
      rejected = outcome.as?(AdamasV2::ProjectHirFormalApplicabilityUnknown).not_nil!
      rejected.reason.should eq(AdamasV2::ProjectHirFormalUnknownReason::UnsupportedFormalType)
    end
  end
end
