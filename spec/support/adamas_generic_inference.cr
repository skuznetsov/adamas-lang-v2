require "spec"
require "../../src/adamas_v2"

ADAMAS_LOCAL_INFERENCE_SOURCE = <<-CRYSTAL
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

ADAMAS_INVARIANT_INFERENCE_SOURCE = <<-ADAMAS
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

class AdamasLocalInferenceFixture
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

# The arguments of examine are pretyped in this fixture. The matcher gets
# their checked types through the same fact interface as the scalar matcher.
class AdamasInvariantInferenceFixture < AdamasLocalInferenceFixture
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
