require "../spec_helper"
require "json"

private def owner_context_parse(source : String, uri : String = "mem://owner-context-spec") : AdamasV2::ParseResult
  unit = AdamasV2::SourceUnitKey.new("owner-context-spec", uri, "native-default-profile")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision).parse
end

private def owner_context_snapshot(result : AdamasV2::ParseResult) : AdamasV2::NominalIndexSnapshot
  built = AdamasV2::NominalIndexBuilder.build(result)
  built.should be_a(AdamasV2::NominalIndexIndexed)
  built.as(AdamasV2::NominalIndexIndexed).index
end

private def owner_context_issued(
  result : AdamasV2::ParseResult,
  snapshot : AdamasV2::NominalIndexSnapshot,
  profile : AdamasV2::NativeSemanticProfile? = AdamasV2::NativeSemanticProfile::NativeDefaultProfileV1,
) : AdamasV2::OwnerContextCertificate
  issued = AdamasV2::OwnerContextIssuer.issue(result, snapshot, profile)
  issued.should be_a(AdamasV2::OwnerContextIssued)
  issued.as(AdamasV2::OwnerContextIssued).certificate
end

private def owner_context_class_ref(tree : AdamasV2::SyntaxTree, name : String) : AdamasV2::NodeRef
  declaration = tree.nodes.find do |node|
    next false unless node.kind.class_def?
    path = tree.resolve(node.children.first)
    !path.path_is_absolute && path.children.size == 1 && tree.resolve(path.children.first).name == name
  end
  declaration.not_nil!.ref
end

module AdamasV2
  private class ForgedOwnerContextCertificate < OwnerContextCertificate
    def initialize(unit : OwnerContextValidatedUnit)
      super(unit, NativeSemanticProfile::NativeDefaultProfileV1)
    end

    def bound_to?(revision : SourceRevision, tree : SyntaxTree, snapshot : NominalIndexSnapshot) : Bool
      true
    end

    def certify_fresh_root_class(tree : SyntaxTree, declaration_ref : NodeRef) : FreshRootClassOwner | OwnerContextUnavailable
      owner = tree.resolve(declaration_ref)
      path = tree.resolve(owner.children.first)
      name_ref = path.children.first
      name = tree.resolve(name_ref).name.not_nil!
      FreshRootClassOwner.new(self, declaration_ref, path.ref, name_ref, name)
    end

    def authenticates_owner_proof?(proof : FreshRootClassOwner) : Bool
      true
    end
  end

  def self.forged_owner_context_certificate(parse_result : ParseResult, snapshot : NominalIndexSnapshot) : OwnerContextCertificate
    validated = OwnerContextUnitValidator.validate(parse_result, snapshot)
    ForgedOwnerContextCertificate.new(validated.as(OwnerContextValidatedUnit))
  end
end

describe "OwnerContextCertificate" do
  it "issues a tree-bound fixed-profile certificate and owner proof for fresh direct root classes" do
    parsed = owner_context_parse(<<-CR)
      class Left
        def self.answer : Int32
          20
        end
      end
      class Right
        def self.answer : Int32
          22
        end
      end
      Left.answer() + Right.answer()
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parsed.tree.not_nil!
    snapshot = owner_context_snapshot(parsed)
    certificate = owner_context_issued(parsed, snapshot)

    certificate.profile.should eq(AdamasV2::NativeSemanticProfile::NativeDefaultProfileV1)
    certificate.bound_to?(parsed.revision, tree, snapshot).should be_true

    left = certificate.certify_fresh_root_class(tree, owner_context_class_ref(tree, "Left"))
    right = certificate.certify_fresh_root_class(tree, owner_context_class_ref(tree, "Right"))
    left.should be_a(AdamasV2::FreshRootClassOwner)
    right.should be_a(AdamasV2::FreshRootClassOwner)
    left_proof = left.as(AdamasV2::FreshRootClassOwner)
    right_proof = right.as(AdamasV2::FreshRootClassOwner)
    left_proof.name.should eq("Left")
    right_proof.name.should eq("Right")
    left_proof.owned_by?(certificate).should be_true
    right_proof.owned_by?(certificate).should be_true
  end

  it "binds source-ordered owner refs and proofs across 64 direct root classes" do
    owner_count = 64
    source = String.build do |io|
      owner_count.times do |index|
        io << "class ScaleOwner#{index}\n"
        io << "  def self.answer : Int32\n"
        io << "    #{index}\n"
        io << "  end\n"
        io << "end\n"
      end
    end
    parsed = owner_context_parse(source, "mem://owner-context-64-ordered")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parsed.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.expressions?.should be_true
    owner_refs = root.children
    owner_refs.size.should eq(owner_count)

    snapshot = owner_context_snapshot(parsed)
    events = snapshot.events
    events.size.should eq(owner_count)
    certificate = owner_context_issued(parsed, snapshot)
    certificate.bound_to?(parsed.revision, tree, snapshot).should be_true

    proved_refs = [] of AdamasV2::NodeRef
    owner_refs.each_with_index do |owner_ref, index|
      owner = tree.resolve(owner_ref)
      owner.kind.class_def?.should be_true
      owner.children.size.should eq(2)
      path = tree.resolve(owner.children.first)
      path.kind.path?.should be_true
      path.children.size.should eq(1)
      name_ref = path.children.first
      tree.resolve(name_ref).name.should eq("ScaleOwner#{index}")

      event = events[index]
      event.source_node_ref.should eq(owner_ref)
      event.event_ordinal.should eq(index)

      issued_proof = certificate.certify_fresh_root_class(tree, owner_ref)
      issued_proof.should be_a(AdamasV2::FreshRootClassOwner)
      proof = issued_proof.as(AdamasV2::FreshRootClassOwner)
      proof.declaration_ref.should eq(owner_ref)
      proof.name_path_ref.should eq(path.ref)
      proof.name_ref.should eq(name_ref)
      proof.name.should eq("ScaleOwner#{index}")
      proof.owned_by?(certificate).should be_true
      proved_refs << proof.declaration_ref
    end

    proved_refs.should eq(owner_refs)
    events.map(&.source_node_ref).should eq(owner_refs)
  end

  it "rejects a same-arena copied tree, a reparsed revision, and another snapshot" do
    source = "class BoundOwner\nend\n"
    parsed = owner_context_parse(source, "mem://owner-context-bound")
    tree = parsed.tree.not_nil!
    snapshot = owner_context_snapshot(parsed)
    certificate = owner_context_issued(parsed, snapshot)

    certificate.bound_to?(parsed.revision, tree, snapshot).should be_true
    copied_tree = AdamasV2::SyntaxTree.new(tree.revision, tree.arena_id, tree.root, tree.nodes)
    copied_tree.should_not be(tree)
    copied_tree.arena_id.should eq(tree.arena_id)
    certificate.bound_to?(parsed.revision, copied_tree, snapshot).should be_false
    copied_owner = certificate.certify_fresh_root_class(copied_tree, owner_context_class_ref(copied_tree, "BoundOwner"))
    copied_owner.should be_a(AdamasV2::OwnerContextUnavailable)

    rebuilt_snapshot = owner_context_snapshot(parsed)
    rebuilt_snapshot.should_not be(snapshot)
    rebuilt_certificate = owner_context_issued(parsed, rebuilt_snapshot)
    rebuilt_certificate.bound_to?(parsed.revision, tree, rebuilt_snapshot).should be_true
    certificate.bound_to?(parsed.revision, tree, rebuilt_snapshot).should be_false

    reparsed = owner_context_parse(source, "mem://owner-context-bound")
    reparsed_snapshot = owner_context_snapshot(reparsed)
    reparsed_tree = reparsed.tree.not_nil!
    reparsed_certificate = owner_context_issued(reparsed, reparsed_snapshot)
    reparsed_certificate.bound_to?(reparsed.revision, reparsed_tree, reparsed_snapshot).should be_true
    certificate.bound_to?(reparsed.revision, reparsed.tree.not_nil!, reparsed_snapshot).should be_false
  end

  it "uses the complete captured root registry, including aliases, as a freshness collision set" do
    registrations = AdamasV2::OwnerContextProfile.root_registrations
    registrations.size.should eq(124)
    registrations.map(&.name).uniq.size.should eq(124)
    registrations.map(&.name).should eq(registrations.map(&.name).sort)
    registrations.find { |entry| entry.name == "Object" }.not_nil!.kind.should eq("Crystal::NonGenericClassType")
    registrations.find { |entry| entry.name == "Int32" }.not_nil!.kind.should eq("Crystal::IntegerType")
    registrations.find { |entry| entry.name == "Bytes" }.not_nil!.is_alias?.should be_true
    registrations.find { |entry| entry.name == "Mutex" }.not_nil!.is_alias?.should be_true

    source = "class Object\nend\n"
    parsed = owner_context_parse(source, "mem://owner-context-collision")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    result = AdamasV2::OwnerContextIssuer.issue(parsed, owner_context_snapshot(parsed))
    result.should be_a(AdamasV2::OwnerContextUnavailable)
    result.as(AdamasV2::OwnerContextUnavailable).reason.should eq(AdamasV2::OwnerContextUnavailableReason::ProfileRootCollision)

    ["String", "Int32", "Bytes", "Mutex"].each do |name|
      collision = owner_context_parse("class #{name}\nend\n", "mem://owner-context-collision/#{name}")
      collision.status.should eq(AdamasV2::ParseStatus::Complete)
      unavailable = AdamasV2::OwnerContextIssuer.issue(collision, owner_context_snapshot(collision))
      unavailable.should be_a(AdamasV2::OwnerContextUnavailable)
      unavailable.as(AdamasV2::OwnerContextUnavailable).reason.should eq(AdamasV2::OwnerContextUnavailableReason::ProfileRootCollision)
    end
  end

  it "matches the checked-in normalized profile data to the compiled-in authority" do
    profile_path = "#{__DIR__}/../../src/adamas_v2/semantic/profiles/owner_context_default_v1.json"
    document = JSON.parse(File.read(profile_path)).as_h
    document["profile"].as_s.should eq("NativeDefaultProfileV1")
    entries = document["root_registrations"].as_a
    entries.size.should eq(124)
    normalized = entries.map do |value|
      row = value.as_h
      {row["name"].as_s, row["kind"].as_s, row["alias"].as_bool}
    end
    compiled = AdamasV2::OwnerContextProfile.root_registrations.map do |entry|
      {entry.name, entry.kind, entry.is_alias?}
    end
    normalized.should eq(compiled)
  end

  it "refuses owner proofs borrowed across certificate instances" do
    first = owner_context_parse("class FirstOwner\nend\n", "mem://owner-context-first")
    second = owner_context_parse("class SecondOwner\nend\n", "mem://owner-context-second")
    first_tree = first.tree.not_nil!
    first_certificate = owner_context_issued(first, owner_context_snapshot(first))
    second_certificate = owner_context_issued(second, owner_context_snapshot(second))
    proof = first_certificate.certify_fresh_root_class(first_tree, owner_context_class_ref(first_tree, "FirstOwner"))
      .as(AdamasV2::FreshRootClassOwner)

    proof.owned_by?(first_certificate).should be_true
    proof.owned_by?(second_certificate).should be_false
  end

  it "refuses owners outside the direct root class corridor" do
    parsed = owner_context_parse("module Container\n  class Nested\n  end\nend\n", "mem://owner-context-nested")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    result = AdamasV2::OwnerContextIssuer.issue(parsed, owner_context_snapshot(parsed))
    result.should be_a(AdamasV2::OwnerContextUnavailable)
    result.as(AdamasV2::OwnerContextUnavailable).reason.should eq(AdamasV2::OwnerContextUnavailableReason::UnsupportedOwnerShape)
  end

  it "refuses class-body effects before a later owner or call can be partitioned" do
    parsed = owner_context_parse("class EffectOwner\n  @@seed = 19\nend\n", "mem://owner-context-effect")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    result = AdamasV2::OwnerContextIssuer.issue(parsed, owner_context_snapshot(parsed))
    result.should be_a(AdamasV2::OwnerContextUnavailable)
    result.as(AdamasV2::OwnerContextUnavailable).reason.should eq(AdamasV2::OwnerContextUnavailableReason::UnsupportedUnitEffects)
  end

  it "refuses explicit parents, reopenings, and required source units" do
    sources = {
      "class ParentOwner < BaseOwner\nend\n",
      "class ReopenedOwner\nend\nclass ReopenedOwner\nend\n",
      "require \"ambient\"\nclass RequiredOwner\nend\n",
    }
    sources.each_with_index do |source, index|
      parsed = owner_context_parse(source, "mem://owner-context-open/#{index}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete)
      result = AdamasV2::OwnerContextIssuer.issue(parsed, owner_context_snapshot(parsed))
      result.should be_a(AdamasV2::OwnerContextUnavailable)
    end
  end

  it "refuses an unavailable caller-selected semantic profile" do
    parsed = owner_context_parse("class ProfileOwner\nend\n", "mem://owner-context-profile")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    result = AdamasV2::OwnerContextIssuer.issue(parsed, owner_context_snapshot(parsed), nil)
    result.should be_a(AdamasV2::OwnerContextUnavailable)
    result.as(AdamasV2::OwnerContextUnavailable).reason.should eq(AdamasV2::OwnerContextUnavailableReason::UnsupportedSemanticProfile)
  end

  it "rejects a certificate subtype that overrides the owner authority methods" do
    parsed = owner_context_parse(<<-CR, "mem://owner-context-forged-certificate")
      class String
        def self.answer : Int32
          19
        end
      end
      String.answer()
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parsed.tree.not_nil!
    snapshot = owner_context_snapshot(parsed)
    seed = owner_context_parse("class CertificateSeed\nend\n", "mem://owner-context-forged-seed")
    seed.status.should eq(AdamasV2::ParseStatus::Complete)
    seed_snapshot = owner_context_snapshot(seed)
    owner_context_issued(seed, seed_snapshot).bound_to?(seed.revision, seed.tree.not_nil!, seed_snapshot).should be_true
    forged = AdamasV2.forged_owner_context_certificate(seed, seed_snapshot)

    forged.bound_to?(parsed.revision, tree, snapshot).should be_true
    forged_proof = forged.certify_fresh_root_class(tree, owner_context_class_ref(tree, "String"))
    forged_proof.should be_a(AdamasV2::FreshRootClassOwner)
    proof = forged_proof.as(AdamasV2::FreshRootClassOwner)
    forged.authenticates_owner_proof?(proof).should be_true
    proof.owned_by?(forged).should be_false

    result = AdamasV2::NominalStaticMethodIndex.build(parsed, snapshot, forged)
    result.should be_a(AdamasV2::NominalStaticMethodIndexUnavailable)
  end
end
