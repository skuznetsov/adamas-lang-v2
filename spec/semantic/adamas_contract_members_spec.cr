require "../support/adamas_generic_inference"

private ADAMAS_CONTRACT_MEMBERS_SOURCE = <<-ADAMAS
  abstract class Comparable
    abstract def pick(other : self) : self
    abstract def better(other : self) : Bool
    abstract def identity() : self
    abstract def count() : Int32
  end

  class Dog < Comparable
    def pick(other : Dog) : Dog
      other
    end

    def better(other : Dog) : Bool
      true
    end

    def identity() : Dog
      self
    end

    def count() : Int32
      7_i32
    end
  end

  def report(x : Comparable) : Bool
    true
  end

  def report_wrong_input(x : Dog) : Bool
    true
  end

  def report_wrong_body(x : Comparable) : Bool
    x
  end
  ADAMAS

private def contract_members_sources(source : String = ADAMAS_CONTRACT_MEMBERS_SOURCE) : AdamasV2::ProjectHirSourceSnapshot
  parsed = AdamasInvariantInferenceFixture.parse_invariant(source)
  budget = AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 1,
    max_nodes: 4_096_i64,
    max_require_edges: 1_i64,
    max_events: 4_096_i64,
    max_unit_depth: 1,
    max_ast_depth: 64,
    max_total_source_bytes: 32_768_i64,
  )
  capture = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, budget)
  capture.should be_a(AdamasV2::ProjectHirSourceSnapshot), capture.as?(AdamasV2::ProjectHirRejected).try(&.message)
  capture.as(AdamasV2::ProjectHirSourceSnapshot)
end

private def contract_members_local_types(sources : AdamasV2::ProjectHirSourceSnapshot) : AdamasV2::ProjectHirLocalTypes
  AdamasV2::ProjectHirLocalTypes.for_contracts(sources)
end

private def contract_members_handle(
  sources : AdamasV2::ProjectHirSourceSnapshot,
  kind : AdamasV2::SyntaxNodeKind,
  name : String,
) : AdamasV2::ProjectHirNodeHandle
  unit = sources.parse_keys.first
  tree = sources.tree_for(unit)
  declaration = tree.nodes.find! do |node|
    node.kind == kind && node.name == name
  end
  sources.handle(unit, tree, declaration.ref)
end

private def contract_members_owner(
  sources : AdamasV2::ProjectHirSourceSnapshot,
  name : String,
) : AdamasV2::ProjectHirSourceRootTypeKey
  slot = sources.nominal_index.root_slot_named(name).not_nil!
  AdamasV2::ProjectHirSourceRootTypeKey.new(sources.nominal_index, slot)
end

describe "G4d contract member leaves" do
  it "extracts only the small supported abstract instance signature language" do
    sources = contract_members_sources
    types = contract_members_local_types(sources)
    checker = AdamasV2::ProjectHirContractMembers.new(sources, types)

    pick = checker.requirement(contract_members_handle(sources, AdamasV2::SyntaxNodeKind::AbstractMethodDef, "pick"))
    pick.should_not be_nil
    pick = pick.not_nil!
    pick.input.should eq(AdamasV2::ProjectHirContractType::Receiver)
    pick.result.should eq(AdamasV2::ProjectHirContractType::Receiver)

    better = checker.requirement(contract_members_handle(sources, AdamasV2::SyntaxNodeKind::AbstractMethodDef, "better"))
    better.should_not be_nil
    better.not_nil!.input.should eq(AdamasV2::ProjectHirContractType::Receiver)
    better.not_nil!.result.should eq(AdamasV2::ProjectHirContractType::Bool)

    count = checker.requirement(contract_members_handle(sources, AdamasV2::SyntaxNodeKind::AbstractMethodDef, "count"))
    count.should_not be_nil
    count.not_nil!.input.should be_nil
    count.not_nil!.result.should eq(AdamasV2::ProjectHirContractType::Int32)
  end

  it "checks concrete exact signatures and one supported expression body" do
    sources = contract_members_sources
    types = contract_members_local_types(sources)
    checker = AdamasV2::ProjectHirContractMembers.new(sources, types)
    owner = contract_members_owner(sources, "Dog")

    pick = checker.requirement(contract_members_handle(sources, AdamasV2::SyntaxNodeKind::AbstractMethodDef, "pick")).not_nil!
    checker.implementation?(pick, contract_members_handle(sources, AdamasV2::SyntaxNodeKind::MethodDef, "pick"), owner).should be_true

    better = checker.requirement(contract_members_handle(sources, AdamasV2::SyntaxNodeKind::AbstractMethodDef, "better")).not_nil!
    checker.implementation?(better, contract_members_handle(sources, AdamasV2::SyntaxNodeKind::MethodDef, "better"), owner).should be_true

    identity = checker.requirement(contract_members_handle(sources, AdamasV2::SyntaxNodeKind::AbstractMethodDef, "identity")).not_nil!
    checker.implementation?(identity, contract_members_handle(sources, AdamasV2::SyntaxNodeKind::MethodDef, "identity"), owner).should be_true

    count = checker.requirement(contract_members_handle(sources, AdamasV2::SyntaxNodeKind::AbstractMethodDef, "count")).not_nil!
    checker.implementation?(count, contract_members_handle(sources, AdamasV2::SyntaxNodeKind::MethodDef, "count"), owner).should be_true
  end

  it "rejects wrong signatures and unchecked body expressions" do
    original = "def pick(other : Dog) : Dog\n    other"
    [
      "def pick(other : Dog, extra : Dog) : Dog\n    other",
      "def pick(other : Dog) : Bool\n    true",
      "def pick(other : Dog) : Dog\n    other.clone",
      "def pick(other : Dog) : Dog\n    false",
      "def pick(other : Comparable) : Dog\n    self",
      "def self.pick(other : Dog) : Dog\n    other",
    ].each do |replacement|
      source = ADAMAS_CONTRACT_MEMBERS_SOURCE.sub(original, replacement)
      source.should_not eq(ADAMAS_CONTRACT_MEMBERS_SOURCE)
      sources = contract_members_sources(source)
      checker = AdamasV2::ProjectHirContractMembers.new(sources, contract_members_local_types(sources))
      owner = contract_members_owner(sources, "Dog")
      pick = checker.requirement(contract_members_handle(sources, AdamasV2::SyntaxNodeKind::AbstractMethodDef, "pick")).not_nil!
      checker.implementation?(pick, contract_members_handle(sources, AdamasV2::SyntaxNodeKind::MethodDef, "pick"), owner).should be_false, replacement
    end
  end

  it "rejects an unrelated type view and a requirement borrowed from a second capture" do
    sources = contract_members_sources
    other = contract_members_sources
    expect_raises(ArgumentError, /same source snapshot/) do
      AdamasV2::ProjectHirContractMembers.new(sources, contract_members_local_types(other))
    end
    checker = AdamasV2::ProjectHirContractMembers.new(sources, contract_members_local_types(sources))
    checker.requirement(contract_members_handle(other, AdamasV2::SyntaxNodeKind::AbstractMethodDef, "pick")).should be_nil
  end

  it "accepts an exact root helper and refuses wrong inputs or bodies" do
    sources = contract_members_sources
    checker = AdamasV2::ProjectHirContractMembers.new(sources, contract_members_local_types(sources))
    contract = contract_members_owner(sources, "Comparable")

    checker.helper?(contract_members_handle(sources, AdamasV2::SyntaxNodeKind::FunctionDef, "report"), contract).should be_true
    checker.helper?(contract_members_handle(sources, AdamasV2::SyntaxNodeKind::FunctionDef, "report_wrong_input"), contract).should be_false
    checker.helper?(contract_members_handle(sources, AdamasV2::SyntaxNodeKind::FunctionDef, "report_wrong_body"), contract).should be_false
  end
end
