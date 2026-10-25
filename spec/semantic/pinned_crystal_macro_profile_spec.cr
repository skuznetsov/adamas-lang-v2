require "spec"
require "../../src/adamas_v2"
require "../../src/adamas_v2/semantic/pinned_crystal_macro_profile"

describe AdamasV2::PinnedCrystalMacroProfile do
  it "supports only the locked source, binary, target, prelude, and flag identity" do
    profile = AdamasV2::PinnedCrystalMacroProfile.default_v1
    identity = profile.default_identity

    profile.supports?(identity).should be_true
    identity.prelude.should eq("prelude")
    identity.compiler_flags.should be_empty

    captured_lock = AdamasV2::PinnedCrystalMacroProfileIdentity.from_current_source_lock("prelude", [] of String)
    profile.supports?(captured_lock).should be_true

    mismatches = [
      AdamasV2::PinnedCrystalMacroProfileIdentity.new("1.21.2", identity.crystal_commit, identity.pin_binary_sha256, identity.target, identity.authority_sha256, identity.crystal_path_sha256, "prelude", [] of String),
      AdamasV2::PinnedCrystalMacroProfileIdentity.new(identity.crystal_version, "0" * 40, identity.pin_binary_sha256, identity.target, identity.authority_sha256, identity.crystal_path_sha256, "prelude", [] of String),
      AdamasV2::PinnedCrystalMacroProfileIdentity.new(identity.crystal_version, identity.crystal_commit, identity.pin_binary_sha256, identity.target, identity.authority_sha256, identity.crystal_path_sha256, "none", [] of String),
      AdamasV2::PinnedCrystalMacroProfileIdentity.new(identity.crystal_version, identity.crystal_commit, identity.pin_binary_sha256, identity.target, identity.authority_sha256, identity.crystal_path_sha256, "prelude", ["--no-codegen"]),
      AdamasV2::PinnedCrystalMacroProfileIdentity.new(identity.crystal_version, identity.crystal_commit, "0" * 64, identity.target, identity.authority_sha256, identity.crystal_path_sha256, "prelude", [] of String),
      AdamasV2::PinnedCrystalMacroProfileIdentity.new(identity.crystal_version, identity.crystal_commit, identity.pin_binary_sha256, "x86_64-unknown-linux-gnu", identity.authority_sha256, identity.crystal_path_sha256, "prelude", [] of String),
      AdamasV2::PinnedCrystalMacroProfileIdentity.new(identity.crystal_version, identity.crystal_commit, identity.pin_binary_sha256, identity.target, "0" * 64, identity.crystal_path_sha256, "prelude", [] of String),
      AdamasV2::PinnedCrystalMacroProfileIdentity.new(identity.crystal_version, identity.crystal_commit, identity.pin_binary_sha256, identity.target, identity.authority_sha256, "0" * 64, "prelude", [] of String),
    ]
    mismatches.each do |mismatch|
      profile.supports?(mismatch).should be_false
    end

    flags = ["--example"]
    copied = AdamasV2::PinnedCrystalMacroProfileIdentity.new(identity.crystal_version, identity.crystal_commit, identity.pin_binary_sha256, identity.target, identity.authority_sha256, identity.crystal_path_sha256, identity.prelude, flags)
    flags << "--mutated-after-copy"
    copied.compiler_flags.should eq(["--example"])
    exposed = identity.compiler_flags
    exposed << "--mutated-after-read"
    identity.compiler_flags.should be_empty
  end

  it "lets an applicable Program macro win before ordinary definition stops" do
    profile = AdamasV2::PinnedCrystalMacroProfile.default_v1

    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::Program, "record", 2, nil, true)
      .should eq(AdamasV2::PinnedCrystalMacroLookupKind::MacroSelected)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::Program, "record", 0, nil, true)
      .should eq(AdamasV2::PinnedCrystalMacroLookupKind::OrdinaryDefStop)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::Program, "record", 0, nil)
      .should eq(AdamasV2::PinnedCrystalMacroLookupKind::NotFound)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::Program, "puts", 0, nil)
      .should eq(AdamasV2::PinnedCrystalMacroLookupKind::OrdinaryDefStop)
  end

  it "matches Program macros by positional arity and exact external names" do
    profile = AdamasV2::PinnedCrystalMacroProfile.default_v1
    program = AdamasV2::PinnedCrystalMacroLookupReceiver::Program

    profile.lookup_local(program, "debugger", 0, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::MacroSelected)
    profile.lookup_local(program, "debugger", 1, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::NotFound)
    profile.lookup_local(program, "p!", 1, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::MacroSelected)
    profile.lookup_local(program, "p!", 0, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::MacroSelected)
    profile.lookup_local(program, "p!", 2, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::MacroSelected)
    profile.lookup_local(program, "p!", 1, ["unknown"]).should eq(AdamasV2::PinnedCrystalMacroLookupKind::NotFound)

    profile.lookup_local(program, "spawn", 1, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::MacroSelected)
    profile.lookup_local(program, "spawn", 2, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::OrdinaryDefStop)
    profile.lookup_local(program, "spawn", 1, ["name"]).should eq(AdamasV2::PinnedCrystalMacroLookupKind::MacroSelected)
    profile.lookup_local(program, "spawn", 1, ["call"]).should eq(AdamasV2::PinnedCrystalMacroLookupKind::OrdinaryDefStop)
  end

  it "honors splat, double-splat, duplicate, and splat-target matching" do
    profile = AdamasV2::PinnedCrystalMacroProfile.default_v1
    program = AdamasV2::PinnedCrystalMacroLookupReceiver::Program

    profile.lookup_local(program, "record", 0, ["__name", "future"], true).should eq(AdamasV2::PinnedCrystalMacroLookupKind::MacroSelected)
    profile.lookup_local(program, "record", 0, ["__name", "__name"]).should eq(AdamasV2::PinnedCrystalMacroLookupKind::NotFound)
    profile.lookup_local(program, "record", 1, ["__name"]).should eq(AdamasV2::PinnedCrystalMacroLookupKind::NotFound)
    profile.lookup_local(program, "record", 0, ["properties", "__name"]).should eq(AdamasV2::PinnedCrystalMacroLookupKind::NotFound)
  end

  it "uses distinct lookup receiver Def-stop sets while keeping macro precedence" do
    profile = AdamasV2::PinnedCrystalMacroProfile.default_v1
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::ObjectInstance, "getter", 1, nil, true).should eq(AdamasV2::PinnedCrystalMacroLookupKind::MacroSelected)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::ObjectInstance, "to_s", 0, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::OrdinaryDefStop)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::ObjectMetaclass, "allocate", 0, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::OrdinaryDefStop)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::ObjectInstance, "allocate", 0, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::NotFound)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::ObjectMetaclass, "to_s", 0, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::NotFound)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::ReferenceInstance, "hash", 0, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::OrdinaryDefStop)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::ReferenceMetaclass, "new", 0, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::OrdinaryDefStop)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::ReferenceInstance, "allocate", 0, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::NotFound)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::ReferenceMetaclass, "hash", 0, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::NotFound)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::ReferenceInstance, "getter", 1, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::NotFound)
    profile.lookup_local(AdamasV2::PinnedCrystalMacroLookupReceiver::ReferenceMetaclass, "getter", 1, nil).should eq(AdamasV2::PinnedCrystalMacroLookupKind::NotFound)
  end
end

describe AdamasV2::MacroArgumentApplicability do
  it "requires post-splat formals to be satisfied by named arguments" do
    signature = AdamasV2::MacroArgumentSignature.new(
      [
        AdamasV2::MacroArgumentParameter.new("head"),
        AdamasV2::MacroArgumentParameter.new("tail"),
      ],
      0,
      false
    )

    signature.matches?(0, nil).should be_false
    signature.matches?(0, [] of String).should be_false
    signature.matches?(0, ["tail"]).should be_true
    signature.matches?(1, ["head"]).should be_false
  end

  it "uses double-splat only for unknown external names" do
    signature = AdamasV2::MacroArgumentSignature.new(
      [AdamasV2::MacroArgumentParameter.new("name")],
      nil,
      true
    )
    no_double_splat = AdamasV2::MacroArgumentSignature.new(
      [AdamasV2::MacroArgumentParameter.new("name")],
      nil,
      false
    )

    signature.matches?(0, ["name", "future"]).should be_true
    signature.matches?(0, ["name", "name"]).should be_false
    no_double_splat.matches?(0, ["name", "future"]).should be_false
  end
end
