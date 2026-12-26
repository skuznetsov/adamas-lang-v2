require "../spec_helper"

private def payload_plan_tree(source : String) : AdamasV2::SyntaxTree
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("payload-plan", "mem://payload-plan", "root"), source.to_slice,
  )
  parsed = AdamasV2::Parser.new(revision, language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas).parse
  parsed.status.complete?.should be_true, parsed.issue.try(&.message)
  parsed.tree.not_nil!
end

private PAYLOAD_PLAN_ENUMS = <<-ADM
  enum Inner
    Pair(number : Int32, ready : Bool)
    Idle
  end
  enum Packet
    Wrap(inner : Inner)
    Data(code : Int32, ready : Bool)
    Done
  end
  ADM

private def payload_plan_capture(source : String, *, fallible : Bool = false) : AdamasV2::ScalarMatchPlan
  tree = payload_plan_tree(PAYLOAD_PLAN_ENUMS + "\n" + source)
  domains = AdamasV2::DeclaredFailureDomains.new(tree)
  packet = tree.nodes.find! do |node|
    node.kind.enum_def? && tree.resolve(tree.resolve(node.children.first).children.first).name == "Packet"
  end
  domain = domains.resolve(packet.children.first).not_nil!
  match = tree.nodes.find! { |node| node.kind.case? && node.value == "match" }
  AdamasV2::ScalarMatchPlan.capture(tree, match, fallible ? AdamasV2::ScalarValueType::Int32 : AdamasV2::ScalarValueType::EnumValue,
    domain, fallible: fallible, binding_slot: 7)
end

describe "native payload pattern plans" do
  it "preserves bare ok and nested error patterns" do
    plan = payload_plan_capture(<<-ADM, fallible: true)
      match read()
      when ok then 0
      when Packet::Wrap(Inner::Pair(_, true)) then 1
      when Packet::Wrap(Inner::Pair(_, false)) then 2
      when Packet::Wrap(Inner::Idle) then 3
      when Packet::Data(_, _) then 4
      when Packet::Done then 5
      end
      ADM
    plan.success_indices.should eq([0])
    plan.bindings.first.should be_empty
    plan.tests[1].map(&.offset).should eq([1, 3])
  end

  it "computes nested layouts and ordered tests and bindings" do
    plan = payload_plan_capture(<<-ADM)
      match packet
      when Packet::Wrap(Inner::Pair(number, true)) if number > 1 then number
      when Packet::Wrap(Inner::Pair(_, false)) then 2
      when Packet::Wrap(Inner::Pair(_, true)) then 3
      when Packet::Wrap(Inner::Idle) then 4
      when Packet::Data(code, _) then code
      when Packet::Done then 0
      end
      ADM
    plan.domain.not_nil!.payload_words.should eq(3)
    plan.domain.not_nil!.fields_for("Packet::Wrap").map { |f| {f.name, f.offset, f.width, f.enum_name} }
      .should eq([{"inner", 1, 3, "Inner"}])
    plan.guard_count.should eq(1)
    plan.tail_count.should eq(7)
    plan.bindings[0].map { |b| {b.name, b.slot, b.offset, b.width, b.type} }
      .should eq([{"number", 7, 2, 1, AdamasV2::ScalarValueType::Int32}])
    plan.bindings[4].map { |b| {b.name, b.slot, b.offset} }.should eq([{"code", 8, 1}])
    plan.tests[0].map(&.offset).should eq([1, 3])
    plan.tests[0].last.key.should eq("1")
    plan.guards.map(&.nil?).should eq([false, true, true, true, true, true])
  end

  it "uses unguarded patterns to establish coverage" do
    expect_raises(AdamasV2::ScalarMatchError, /non-exhaustive native match, missing Packet::Data/) do
      payload_plan_capture(<<-ADM)
        match packet
        when Packet::Wrap(_) then 1
        when Packet::Data(_, true) then 2
        when Packet::Data(_, false) if true then 3
        when Packet::Done then 4
        end
        ADM
    end
    plan = payload_plan_capture(<<-ADM)
      match packet
      when Packet::Wrap(_) then 1
      when Packet::Data(_, true) then 2
      when Packet::Data(_, false) then 3
      when Packet::Done then 4
      end
      ADM
    plan.arm_count.should eq(4)
  end

  it "rejects covered arms, duplicate bindings, wrong field types and wrong arity" do
    [
      {"when Packet::Data(_, _) then 1\nwhen Packet::Data(_, true) then 2", /duplicate native match pattern/},
      {"when Packet::Data(x, x) then 1", /duplicate native match binding x/},
      {"when Packet::Data(true, _) then 1", /Int32 literal/},
      {"when Packet::Data(_) then 1", /requires 2 payload patterns/},
      {"when Packet::Wrap(Packet::Done) then 1", /variant of Inner/},
    ].each do |arms, message|
      expect_raises(AdamasV2::ScalarMatchError, message) do
        payload_plan_capture("match packet\n#{arms}\nelse 0\nend")
      end
    end
  end

  it "permits guarded success before an unguarded success" do
    plan = payload_plan_capture(<<-ADM, fallible: true)
      match read()
      when ok(value) if value > 0 then value
      when ok(other) then other
      when Packet::Wrap(_) then 1
      when Packet::Data(_, _) then 2
      when Packet::Done then 3
      end
      ADM
    plan.success_indices.should eq([0, 1])
    plan.bindings.first.first.slot.should eq(7)
    plan.bindings[1].first.slot.should eq(8)
    plan.guard_count.should eq(1)
  end
  it "checks enum success coverage across nested patterns and guards" do
    tree = payload_plan_tree(PAYLOAD_PLAN_ENUMS + <<-ADM)

      match read()
      when ok(Packet::Data(code, true)) if code > 0 then code
      when ok(Packet::Data(_, true)) then 1
      when ok(Packet::Data(_, false)) then 2
      when ok(Packet::Wrap(_)) then 3
      when ok(Packet::Done) then 4
      when Packet::Wrap(_) then 5
      when Packet::Data(_, _) then 6
      when Packet::Done then 7
      end
      ADM
    domains = AdamasV2::DeclaredFailureDomains.new(tree)
    packet = tree.nodes.find! do |node|
      node.kind.enum_def? && tree.resolve(tree.resolve(node.children.first).children.first).name == "Packet"
    end
    domain = domains.resolve(packet.children.first).not_nil!
    match = tree.nodes.find! { |node| node.kind.case? && node.value == "match" }
    plan = AdamasV2::ScalarMatchPlan.capture(tree, match, AdamasV2::ScalarValueType::EnumValue, domain,
      fallible: true, binding_slot: 4, success_domain: domain)
    plan.success_indices.should eq([0, 1, 2, 3, 4])
    plan.tests[0].map(&.offset).should eq([0, 2])
    plan.bindings[0].first.offset.should eq(1)
    plan.tests[4].map(&.offset).should eq([0])
  end

  it "rejects cycles and oversized layouts regardless of declaration order" do
    ["enum A\n Next(value : B)\nend\nenum B\n Next(value : A)\nend",
     "enum A\n Next(value : A)\nend"].each do |source|
      tree = payload_plan_tree(source)
      domains = AdamasV2::DeclaredFailureDomains.new(tree)
      domains.variants_for("A").should be_nil
      domains.variants_for("B").should be_nil
    end

    declarations = (0..32).map do |i|
      i == 0 ? "enum E0\n Done\nend" : "enum E#{i}\n Next(value : E#{i - 1})\nend"
    end
    [declarations, declarations.reverse].each do |ordered|
      domains = AdamasV2::DeclaredFailureDomains.new(payload_plan_tree(ordered.join("\n")))
      domains.variants_for("E31").should_not be_nil
      domains.variants_for("E32").should be_nil
    end

    fields = (0..64).map { |i| "field#{i} : Int32" }.join(", ")
    domains = AdamasV2::DeclaredFailureDomains.new(payload_plan_tree("enum Wide\n Data(#{fields})\nend"))
    domains.variants_for("Wide").should be_nil
  end
end

describe "native match coverage budget" do
  it "does not compare unrelated top-level integer keys pairwise" do
    arms = (1..600).map { |i| "when #{i} then #{i}" }.join("\n")
    tree = payload_plan_tree("match n\n#{arms}\nelse 0\nend")
    node = tree.nodes.find! { |item| item.kind.case? && item.value == "match" }
    plan = AdamasV2::ScalarMatchPlan.capture(tree, node, AdamasV2::ScalarValueType::Int32)
    plan.arms.size.should eq(601)
  end
end
