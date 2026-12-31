require "../support/adamas_generic_inference"

private NAMED_CONTRACT_SOURCE = <<-ADAMAS
  abstract class Comparable
    abstract def pick(other : self) : self
    abstract def better(other : self) : Bool
  end

  class Meter < Comparable
    def pick(other : Meter) : Meter
      other
    end
    def better(other : Meter) : Bool
      true
    end
    def extra(other : Meter) : Meter
      other
    end
  end

  class Time < Comparable
    def pick(other : Time) : Time
      other
    end
    def better(other : Time) : Bool
      false
    end
  end

  class Fake
    def pick(other : Fake) : Fake
      other
    end
    def better(other : Fake) : Bool
      true
    end
  end

  def report(x : Comparable) : Bool
    true
  end

  def report(x : Meter) : Bool
    false
  end

  def choose(a : type T, b : T) -> T
    where T is Comparable
    if report(a)
      a.pick(b)
    else
      b
    end
  end

  def examine(m : Meter, t : Time, f : Fake)
    choose(m, m)
    choose(t, t)
    choose(f, f)
  end
  ADAMAS

private class NamedConstraintFixture < AdamasInvariantInferenceFixture
  def initialize(source)
    super("choose", AdamasInvariantInferenceFixture.parse_invariant(source))
    @types = AdamasV2::ProjectHirLocalTypes.for_contracts(sources)
  end

  def check
    AdamasV2::ProjectHirNamedConstraint.check(index, candidate.event)
  end

  def at(position)
    site = sites[position]
    match(site, facts(site))
  end

  def text(handle)
    span = sources.resolve(handle).span
    String.new(handle.source_ref.source_revision.bytes[span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32])
  end
end

private def named_fixture(source = NAMED_CONTRACT_SOURCE)
  NamedConstraintFixture.new(source)
end

private def named_body(expression)
  NAMED_CONTRACT_SOURCE.sub(/  if report\(a\)\n.*?  end/m, "  #{expression}")
end

describe "G4d nominal generic constraints" do
  it "requires a nominal owner even for identical operations and records both sites" do
    fixture = named_fixture
    failure = fixture.at(2).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.missing_conformance?.should be_true
    fixture.text(failure.constraint_issue.not_nil!.clause).should eq("where T is Comparable")
    fixture.text(failure.conflicting_argument.not_nil!).should eq("f")
    failure.constraint_issue.not_nil!.message.should contain("Fake")
  end

  it "keeps the same ordinary target and specializes only the declared member" do
    richer = "def report(x : Meter) : Bool\n  false\nend\n"
    base = NAMED_CONTRACT_SOURCE.sub(richer, "")
    unrelated = richer.sub("Meter", "Int32") + richer.sub("Meter", "Fake")
    [NAMED_CONTRACT_SOURCE, richer + base, base + "\n" + richer, unrelated + base, base + "\n" + unrelated].each do |source|
      fixture = named_fixture(source)
      selections = [0, 1].map do |i|
        result = fixture.at(i).as(AdamasV2::ProjectHirFormalApplicable)
        type = i == 0 ? "Meter" : "Time"
        result.result_type.to_s.should eq(type)
        evidence = result.constraint_evidence.not_nil!
        evidence.position.should eq(0)
        fixture.text(evidence.owner).should start_with("class #{type} < Comparable")
        fixture.text(evidence.contract).should start_with("abstract class Comparable")
        ordinary, member = evidence.calls
        fixture.text(ordinary.source).should eq("report(a)")
        fixture.text(ordinary.selected).should start_with("def report(x : Comparable)")
        ordinary.implementation.should be_nil
        fixture.text(member.source).should eq("a.pick(b)")
        fixture.text(member.selected).should eq("abstract def pick(other : self) : self")
        fixture.text(member.implementation.not_nil!).should start_with("def pick(other : #{type}) : #{type}")
        evidence.calls.clear
        evidence.calls.size.should eq(2)
        {ordinary.selected.source_ref, member.selected.source_ref, member.implementation.not_nil!.source_ref}
      end
      selections[0][0..1].should eq(selections[1][0..1])
      selections[0][2].should_not eq(selections[1][2])
    end
  end

  it "checks a binary condition and both branches before binding the concrete type" do
    fixture = named_fixture(NAMED_CONTRACT_SOURCE.sub("report(a)", "a.better(b)"))
    [0, 1].each do |i|
      proof = fixture.at(i).as(AdamasV2::ProjectHirFormalApplicable).constraint_evidence.not_nil!
      proof.calls.map { |call| fixture.text(call.source) }.should eq(["a.better(b)", "a.pick(b)"])
      proof.calls.all?(&.implementation).should be_true
    end
  end

  it "keeps another nominal contract, an abstract argument and indirect descendants distinct" do
    twin = NAMED_CONTRACT_SOURCE.split("class Meter").first.sub("Comparable", "Scorable")
    [
      twin + NAMED_CONTRACT_SOURCE.sub("where T is Comparable", "where T is Scorable").sub("if report(a)", "if true"),
      NAMED_CONTRACT_SOURCE.sub("m : Meter", "m : Comparable"),
      "class Smaller < Meter\nend\n" + NAMED_CONTRACT_SOURCE.sub("m : Meter", "m : Smaller"),
    ].each do |src|
      refusal = named_fixture(src).at(0).as(AdamasV2::ProjectHirFormalNotApplicable)
      refusal.reason.missing_conformance?.should be_true
    end
  end

  it "withholds static selection only for owners with possible runtime subclasses" do
    child = "class Kilo < Meter\n  def pick(other : Meter) : Meter\n    self\n  end\nend\n"
    [child + NAMED_CONTRACT_SOURCE, NAMED_CONTRACT_SOURCE + "\n" + child].each do |src|
      fixture = named_fixture(src)
      refusal = fixture.at(0).as(AdamasV2::ProjectHirFormalApplicabilityUnknown)
      refusal.reason.unsupported_constraint?.should be_true
      blocker = fixture.sources.handle(refusal.barrier_refs.last)
      fixture.text(blocker).should start_with("class Kilo < Meter")
      fixture.at(1).should be_a(AdamasV2::ProjectHirFormalApplicable)
      checked = fixture.check.as(AdamasV2::ProjectHirNamedConstraint::Checked)
      checked.evidence_for(fixture.type_of("m").not_nil!).should be_nil
    end
  end

  it "never widens two conformers or guesses conformance while facts are missing" do
    fixture = named_fixture(NAMED_CONTRACT_SOURCE.sub("choose(m, m)", "choose(m, t)"))
    site = fixture.sites.first
    facts = fixture.facts(site)
    [facts, facts.reverse].each do |order|
      pending = fixture.match(site, order.first(1)).as(AdamasV2::ProjectHirFormalPending)
      pending.missing_arguments.map(&.source_ref).should eq([order.last.argument.source_ref])
      mismatch = fixture.match(site, order).as(AdamasV2::ProjectHirFormalNotApplicable)
      mismatch.reason.repeated_type_variable_mismatch?.should be_true
    end
  end

  it "rejects concrete-only operations and wrong results without any caller" do
    {
      "a.extra(b)"   => "UndeclaredOperation",
      "a.better(b)"  => "InvalidConstraintBody",
      "a.pick(true)" => "InvalidConstraintBody",
      "a.pick()"     => "InvalidConstraintBody",
    }.each do |expression, expected|
      fixture = named_fixture(named_body(expression).split("def examine").first)
      fixture.sites.should be_empty
      issue = fixture.check.as(AdamasV2::ProjectHirConstraintIssue)
      issue.reason.to_s.should eq(expected)
      fixture.text(issue.source).should eq(expression)
    end
    richer = named_fixture(named_body("a.extra(b)"))
    richer.at(0).as(AdamasV2::ProjectHirFormalNotApplicable).reason.undeclared_operation?.should be_true
    named_fixture(NAMED_CONTRACT_SOURCE.sub("a.pick(b)", "a.extra(b)").sub("if report(a)", "if false"))
      .check.as(AdamasV2::ProjectHirConstraintIssue).reason.undeclared_operation?.should be_true
  end

  it "requires an unambiguous helper under the bound at declaration time" do
    ordinary = "def report(x : Comparable) : Bool\n  true\nend"
    [NAMED_CONTRACT_SOURCE.sub(ordinary, ""), ordinary + "\n" + NAMED_CONTRACT_SOURCE,
     NAMED_CONTRACT_SOURCE.sub(ordinary, ordinary.sub("true", "1_i32"))].each do |src|
      fixture = named_fixture(src.split("def examine").first)
      issue = fixture.check.as(AdamasV2::ProjectHirConstraintIssue)
      fixture.text(issue.source).should eq("report(a)")
    end
  end

  it "checks complete implementations including unused requirements and unused owners" do
    [
      {"def pick(other : Meter) : Meter", "def pick(other : Comparable) : Meter"},
      {"def pick(other : Meter) : Meter", "def pick(other : Meter) : Comparable"},
      {"def pick(other : Meter) : Meter", "def self.pick(other : Meter) : Meter"},
      {"def pick(other : Meter) : Meter", "private def pick(other : Meter) : Meter"},
      {"def better(other : Meter) : Bool", "def renamed(other : Meter) : Bool"},
      {"def better(other : Meter) : Bool\n    true", "def better(other : Meter) : Bool\n    1_i32"},
      {"def extra(other : Meter) : Meter", "def pick(other : Int32) : Meter"},
      {"def pick(other : Time) : Time", "def pick(other : Time) : Bool"},
    ].each do |before, after|
      src = NAMED_CONTRACT_SOURCE.split("def examine").first.sub(before, after)
      issue = named_fixture(src).check.as(AdamasV2::ProjectHirConstraintIssue)
      issue.reason.invalid_implementation?.should be_true, after
      issue.unsupported.should be_false, after
    end
  end

  it "refuses missing, concrete, empty and duplicate contracts" do
    [
      NAMED_CONTRACT_SOURCE.sub("where T is Comparable", "where T is Missing"),
      NAMED_CONTRACT_SOURCE.sub("where T is Comparable", "where T is Fake"),
      NAMED_CONTRACT_SOURCE.sub(/abstract class Comparable.*?\nend/m, "abstract class Comparable\nend"),
      NAMED_CONTRACT_SOURCE.sub("abstract def better", "abstract def pick"),
    ].each do |source|
      named_fixture(source).check.as(AdamasV2::ProjectHirConstraintIssue).reason.invalid_contract?.should be_true
    end
  end

  it "rejects retroactive conformances, duplicate contributions and unrelated hooks" do
    [
      "class Meter\n  def pick(other : Meter) : Meter\n    other\n  end\nend",
      "class Meter < Comparable\nend",
      "class Comparable\nend",
      "class Other\n  include Foreign\nend",
      "hook()",
      "abstract class Other\n  abstract def bad(x : Missing) : Bool\nend",
      "abstract class Other\n  abstract def bad(x : self) : Bool\n  abstract def bad(x : self) : Bool\nend",
    ].each do |extra|
      fixture = named_fixture(NAMED_CONTRACT_SOURCE + "\n" + extra)
      fixture.check.should be_a(AdamasV2::ProjectHirConstraintIssue), extra
    end
  end

  it "checks exact Int32 member arguments including contextual literals" do
    source = <<-ADAMAS
      abstract class Indexed
        abstract def get(index : Int32) : self
      end
      class Index < Indexed
        def get(index : Int32) : Index
          self
        end
      end
      def choose(a : type T) -> T where T is Indexed
        a.get(12)
      end
      ADAMAS
    ["12", "12_i32", "2147483647"].each do |literal|
      named_fixture(source.sub("12", literal)).check.should be_a(AdamasV2::ProjectHirNamedConstraint::Checked), literal
    end
    ["12_i64", "2147483648", "true"].each do |literal|
      issue = named_fixture(source.sub("12", literal)).check.as(AdamasV2::ProjectHirConstraintIssue)
      issue.reason.invalid_constraint_body?.should be_true, literal
    end
  end

  it "bounds nested calls before accepting any concrete selection" do
    expression = "a" + ".pick(b)" * 31
    named_fixture(named_body(expression)).check.should be_a(AdamasV2::ProjectHirNamedConstraint::Checked)
    issue = named_fixture(named_body(expression + ".pick(b)")).check.as(AdamasV2::ProjectHirConstraintIssue)
    issue.unsupported.should be_true
    issue.message.should contain("depth")
  end

  it "checks the last allowed requirement and refuses an oversized contract" do
    [32, 33].each do |count|
      members = count.times.map { |i| "  abstract def flag#{i}() : Bool\n" }.join
      methods = count.times.map { |i| "  def flag#{i}() : Bool\n    true\n  end\n" }.join
      source = "abstract class Flags\n#{members}end\nclass Bits < Flags\n#{methods}end\n" +
               "def choose(a : type T) -> T where T is Flags\n  a\nend\n"
      check = named_fixture(source).check
      if count == 32
        check.should be_a(AdamasV2::ProjectHirNamedConstraint::Checked)
        bad = source.sub("flag31() : Bool\n    true", "flag31() : Bool\n    1_i32")
        named_fixture(bad).check.as(AdamasV2::ProjectHirConstraintIssue).reason.invalid_implementation?.should be_true
      else
        issue = check.as(AdamasV2::ProjectHirConstraintIssue)
        issue.reason.invalid_contract?.should be_true
        issue.unsupported.should be_true
        issue.message.should contain("too many")
      end
    end
  end

  it "refuses the first owner beyond the closed implementation budget" do
    owners = 65.times.map { |i| "class V#{i} < Flag\n  def flag() : Bool\n    true\n  end\nend\n" }.to_a
    header = "abstract class Flag\n  abstract def flag() : Bool\nend\n"
    generic = "def choose(a : type T) -> T where T is Flag\n  a\nend\n"
    named_fixture(header + owners.first(64).join + generic).check.should be_a(AdamasV2::ProjectHirNamedConstraint::Checked)
    issue = named_fixture(header + owners.join + generic).check.as(AdamasV2::ProjectHirConstraintIssue)
    issue.unsupported.should be_true
    issue.message.should contain("too many conformance")
  end

  it "retains the bound ordinal when the first formal is unrelated" do
    source = named_body("a.pick(b)").sub("a : type T", "other : type U, a : type T")
      .sub("choose(m, m)", "choose(f, m, m)")
    result = named_fixture(source).at(0).as(AdamasV2::ProjectHirFormalApplicable)
    result.type_bindings.map(&.argument.to_s).should eq(["Fake", "Meter"])
    result.constraint_evidence.not_nil!.position.should eq(1)
    bad = named_fixture(source.sub("a.pick(b)", "a.pick(other)"))
    bad.check.as(AdamasV2::ProjectHirConstraintIssue).reason.invalid_constraint_body?.should be_true
  end

  it "does not infer effects from implementations" do
    ["no alloc", "no raise"].each do |effect|
      source = NAMED_CONTRACT_SOURCE.sub("f : Fake)", "f : Fake) : Meter #{effect}")
      fixture = named_fixture(source)
      unknown = fixture.at(0).as(AdamasV2::ProjectHirFormalApplicabilityUnknown)
      unknown.reason.unsupported_constraint?.should be_true
      fixture.text(fixture.sources.handle(unknown.barrier_refs.last)).should eq(effect)
    end
  end

  it "does not admit a primitive through a constrained identity" do
    source = named_body("a").sub("choose(m, m)", "choose(1_i32, 1_i32)")
    fixture = named_fixture(source)
    result = fixture.match(fixture.sites.first, [] of AdamasV2::ProjectHirArgumentTypeFact)
    failure = result.as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.missing_conformance?.should be_true
    fixture.text(failure.conflicting_argument.not_nil!).should eq("1_i32")
  end

  it "keeps foreign evidence, raw inventory and the pretyped scalar route outside the proof" do
    fixture = named_fixture
    source = named_fixture
    site = fixture.sites.first
    raw = AdamasV2::ProjectHirLocalTypes.new(fixture.sources)
    raw.ready_source?.should be_false
    fixture.index.inventory.coverage_state.partial?.should be_true
    foreign = source.type_of("m").not_nil!
    fixture.match(site, site.call_children.map { |h| AdamasV2::ProjectHirArgumentTypeFact.new(h, foreign) })
      .should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
    proof = fixture.check.as(AdamasV2::ProjectHirNamedConstraint::Checked)
    proof.evidence_for(foreign).should be_nil
    AdamasV2::ProjectHirNamedConstraint.check(fixture.index, source.candidate.event).should be_nil
    AdamasV2::ProjectHirFormalShape.from_callable_type_formals(fixture.candidate.event, fixture.sources).should be_nil
    keys = Array(AdamasV2::ProjectHirTypeKey).new(2, AdamasV2::ProjectHirPrimitiveTypeKey.new(:int32))
    AdamasV2::ProjectHirTypeUnifier.match_formals(fixture.index, site, fixture.candidate, keys, fixture.sources)
      .should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
  end
end
