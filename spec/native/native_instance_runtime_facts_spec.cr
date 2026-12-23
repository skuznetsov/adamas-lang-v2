require "spec"
require "file_utils"
require "json"
require "random/secure"
require "../../src/adamas_v2/native/native_instance_runtime_facts"
require "../support/toolchain_manifest"

private SELECTIVE_INSTANCE_ROOT_POLICIES = {
  "registered-static-root-table-publish-once-v2",
  "registered-static-root-table-last-use-v3",
  "registered-static-root-table-reuse-v4",
  "registered-static-root-table-graph-v5",
  "registered-static-root-table-branch-v6",
  "registered-static-root-table-dynamic-reuse-v7",
  "registered-static-root-table-factory-reuse-v8",
  "registered-static-root-table-chain-reuse-v9",
  "registered-static-root-table-prefix-reuse-v10",
  "registered-static-root-table-component-reuse-v11",
  "registered-static-root-table-proved-reuse-v12",
  "registered-static-root-table-budget-reuse-v13",
  "registered-static-root-table-deadline-reuse-v14",
  "registered-static-root-table-fragment-reuse-v15",
  "registered-static-root-table-offset-reuse-v16",
}

private def native_instance_runtime_manifest_path : String
  AdamasV2::SpecSupport.toolchain_manifest_path
end

private def with_native_instance_runtime_manifest_copy(label : String, &block : String ->) : Nil
  root = File.join(
    Dir.tempdir,
    "adamas-native-instance-runtime-#{Process.pid}-#{Random::Secure.rand(UInt64).to_s(16)}"
  )
  Dir.mkdir(root, 0o700)
  path = File.join(root, "#{label}.json")
  File.write(path, File.read(native_instance_runtime_manifest_path))
  begin
    yield path
  ensure
    FileUtils.rm_rf(root)
  end
end

private def rewrite_native_instance_runtime_manifest(path : String, &block : JSON::Any ->) : Nil
  document = JSON.parse(File.read(path))
  yield document
  File.write(path, document.to_json)
end

private def native_instance_runtime_extension(document : JSON::Any) : JSON::Any
  document["native_instance_runtime"]
end

describe AdamasV2::NativeInstanceRuntimeFacts do
  it "issues an immutable profile bound to the current native target and validates repeated freshness" do
    target = AdamasV2::NativeTargetFacts.load(native_instance_runtime_manifest_path)
    facts = AdamasV2::NativeInstanceRuntimeFacts.load(native_instance_runtime_manifest_path)

    facts.class.should eq(AdamasV2::NativeInstanceRuntimeFacts)
    AdamasV2::NativeInstanceRuntimeFacts.assert_issued_current!(facts)
    facts.target_key_sha256.should eq(target.target_key_sha256)
    facts.manifest_sha256.should eq(target.manifest_sha256)
    facts.profile_id.should eq("bdwgc-8.2.12-scanned-instance-v1")
    facts.collector_name.should eq("bdw-gc")
    facts.collector_version.should eq("8.2.12")
    facts.library_sha256.should eq("5f74d1a03ba7a27860463522d16a9b4cbc6a648e93a5bb915c79652584443073")
    facts.library_install_name.should eq("/opt/homebrew/opt/bdw-gc/lib/libgc.1.dylib")
    facts.architecture.should eq("arm64")
    facts.minimum_macos_version.should eq("26.0")
    facts.sdk_version.should eq("26.2")
    facts.dependency_install_names.should eq(["/usr/lib/libSystem.B.dylib"])
    facts.initialize_symbol.should eq("GC_init")
    facts.initialize_signature.should eq("void(void)")
    facts.scanned_allocation_symbol.should eq("GC_malloc")
    facts.scanned_allocation_signature.should eq("void*(size_t)")
    facts.root_registration_symbol.should eq("GC_add_roots")
    facts.root_registration_signature.should eq("void(void*,void*)")
    facts.target_facts.class.should eq(AdamasV2::NativeTargetFacts)
    facts.target_facts.target_key_sha256.should eq(facts.target_key_sha256)
    facts.root_policy_id.should eq("registered-static-root-table-publish-once-v2")
    facts.publishes_roots_once?.should be_true
    facts.root_table_storage.should eq("module-static-pointer-table")
    facts.root_table_lifetime.should eq("process")
    facts.store_before_may_collect?.should be_true
    facts.reload_after_may_collect?.should be_true
    facts.register_before_first_allocation?.should be_true
    facts.unregister_before_exit?.should be_false
    facts.allocation_effects.should eq(AdamasV2::NativeInstanceAllocationEffect.flags(ProcessRootLifetime, NullTrapBeforeInitialization, MayCollect))
    facts.bundle_relative_library_path.should eq("lib/libgc.1.dylib")
    facts.bundle_install_name.should eq("@rpath/libgc.1.dylib")
    facts.executable_rpath.should eq("@executable_path/../lib")

    dependencies = facts.dependency_install_names
    dependencies.clear
    facts.dependency_install_names.should eq(["/usr/lib/libSystem.B.dylib"])

    8.times do
      facts.assert_current!
      repeated = AdamasV2::NativeInstanceRuntimeFacts.load(native_instance_runtime_manifest_path)
      repeated.target_key_sha256.should eq(facts.target_key_sha256)
      repeated.assert_current!
    end
  end

  it "binds local ownership to its exact profile and keeps every GC fallback effect" do
    strict = AdamasV2::NativeInstanceRuntimeFacts.load(native_instance_runtime_manifest_path)
    strict.permits_local_arc?.should be_false
    strict.permits_main_stack?.should be_false
    with_native_instance_runtime_manifest_copy("local-arc") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document).as_h["profile_id"] = JSON::Any.new("bdwgc-8.2.12-hybrid-arc-v1")
      end
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      facts.permits_local_arc?.should be_true
      facts.permits_main_stack?.should be_false
      facts.permits_virtual_scalar_locals?.should be_false
      facts.allocation_effects.should eq(strict.allocation_effects)
      facts.root_policy_id.should eq(strict.root_policy_id)
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document).as_h["profile_id"] = JSON::Any.new("bdwgc-8.2.12-hybrid-stack-v1")
      end
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) do
        facts.assert_current!
      end
      stack = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      stack.permits_main_stack?.should be_true
      stack.permits_local_arc?.should be_true
      stack.permits_virtual_scalar_locals?.should be_false
      stack.allocation_effects.should eq(strict.allocation_effects)
      stack.root_policy_id.should eq(strict.root_policy_id)
      File.write(path, File.read(native_instance_runtime_manifest_path))
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) do
        stack.assert_current!
      end
    end
  end

  it "binds virtual scalar placement permission to the manifest without weakening heap effects" do
    strict = AdamasV2::NativeInstanceRuntimeFacts.load(native_instance_runtime_manifest_path)
    strict.permits_virtual_scalar_locals?.should be_false
    with_native_instance_runtime_manifest_copy("virtual-locals") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document).as_h["profile_id"] = JSON::Any.new("bdwgc-8.2.12-virtual-scalar-locals-v1")
      end
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      facts.permits_virtual_scalar_locals?.should be_true
      facts.allocation_effects.should eq(strict.allocation_effects)
      facts.root_policy_id.should eq(strict.root_policy_id)
      File.write(path, File.read(native_instance_runtime_manifest_path))
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) do
        facts.assert_current!
      end
    end
  end

  it "requires a distinct manifest grant for virtual graph locals" do
    with_native_instance_runtime_manifest_copy("virtual-graph") do |path|
      strict = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      strict.permits_virtual_graph_locals?.should be_false
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document).as_h["profile_id"] = JSON::Any.new("bdwgc-8.2.12-virtual-graph-locals-v1")
      end
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      facts.permits_virtual_scalar_locals?.should be_true
      facts.permits_virtual_graph_locals?.should be_true
      facts.allocation_effects.should eq(strict.allocation_effects)
      facts.root_policy_id.should eq(strict.root_policy_id)
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document).as_h["profile_id"] = JSON::Any.new("bdwgc-8.2.12-virtual-scalar-locals-v1")
      end
      AdamasV2::NativeInstanceRuntimeFacts.load(path).permits_virtual_graph_locals?.should be_false
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) do
        facts.assert_current!
      end
    end
  end

  it "binds partial graph placement separately from closed graph permission" do
    strict = AdamasV2::NativeInstanceRuntimeFacts.load(native_instance_runtime_manifest_path)
    strict.permits_partial_graph_locals?.should be_false
    with_native_instance_runtime_manifest_copy("partial-graph-locals") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document).as_h["profile_id"] = JSON::Any.new("bdwgc-8.2.12-partial-graph-locals-v1")
      end
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      facts.permits_partial_graph_locals?.should be_true
      facts.permits_virtual_graph_locals?.should be_true
      facts.permits_virtual_scalar_locals?.should be_true
      facts.allocation_effects.should eq(strict.allocation_effects)
      facts.root_policy_id.should eq(strict.root_policy_id)
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document).as_h["profile_id"] = JSON::Any.new("bdwgc-8.2.12-virtual-graph-locals-v1")
      end
      AdamasV2::NativeInstanceRuntimeFacts.load(path).permits_partial_graph_locals?.should be_false
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) do
        facts.assert_current!
      end
    end
  end

  it "rejects an unsupported runtime extension schema" do
    with_native_instance_runtime_manifest_copy("schema-mismatch") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document).as_h["schema"] = JSON::Any.new(2_i64)
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("unsupported native instance runtime schema")
    end
  end

  it "rejects a missing runtime extension and a non-file collector path" do
    with_native_instance_runtime_manifest_copy("missing-extension") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        document.as_h.delete("native_instance_runtime")
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("has no native_instance_runtime extension")
    end

    with_native_instance_runtime_manifest_copy("missing-collector") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["collector"].as_h["library_path"] = JSON::Any.new("/opt/mldata_ssd/no-such-libgc.dylib")
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("collector library path must be an absolute regular non-symlink file")
    end
  end

  it "rejects unknown runtime profile and extension keys" do
    with_native_instance_runtime_manifest_copy("profile-mismatch") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document).as_h["profile_id"] = JSON::Any.new("unknown")
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("unsupported native instance runtime profile")
    end

    with_native_instance_runtime_manifest_copy("unknown-key") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document).as_h["unexpected"] = JSON::Any.new(true)
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("unexpected shape")
    end
  end

  it "rejects a changed collector digest before inspecting runtime metadata" do
    with_native_instance_runtime_manifest_copy("collector-hash-mismatch") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        collector = native_instance_runtime_extension(document)["collector"].as_h
        collector["library_sha256"] = JSON::Any.new("0" * 64)
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("collector library hash differs")
    end
  end

  it "rejects architecture and minimum OS mismatches with the pinned native target" do
    with_native_instance_runtime_manifest_copy("architecture-mismatch") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["collector"].as_h["architecture"] = JSON::Any.new("x86_64")
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("collector architecture differs from target")
    end

    with_native_instance_runtime_manifest_copy("minimum-mismatch") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["collector"].as_h["minimum_macos_version"] = JSON::Any.new("26.1")
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("collector minimum OS differs from target")
    end
  end

  it "rejects an SDK version that disagrees with the pinned collector build" do
    {"26.5", "26", "2"}.each do |sdk|
      with_native_instance_runtime_manifest_copy("sdk-mismatch-#{sdk.gsub('.', '-')}") do |path|
        rewrite_native_instance_runtime_manifest(path) do |document|
          native_instance_runtime_extension(document)["collector"].as_h["sdk_version"] = JSON::Any.new(sdk)
        end

        error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
          AdamasV2::NativeInstanceRuntimeFacts.load(path)
        end
        error.message.not_nil!.should contain("collector SDK differs from the pinned dylib build metadata")
      end
    end
  end

  it "requires singleton unambiguous platform, minimum OS, and SDK fields in vtool output" do
    parser = AdamasV2::NativeInstanceRuntimeFacts::MachOBuildVersion
    valid = "cmd LC_BUILD_VERSION\nplatform MACOS\nminos 26.0\nsdk 26.2\nntools 1\n"
    parsed = parser.parse!(valid)
    parsed.platform.should eq("MACOS")
    parsed.minimum_macos_version.should eq("26.0")
    parsed.sdk_version.should eq("26.2")

    {valid + "platform MACOS\n",
     "cmd LC_BUILD_VERSION\nminos 26.0\nsdk 26.2\n",
     valid + "minos 26.0\n",
     "cmd LC_BUILD_VERSION\nplatform MACOS\nsdk 26.2\n",
     valid + "sdk 26.2\n",
     "cmd LC_BUILD_VERSION\nplatform MACOS\nminos 26.0\n",
     valid.sub("platform MACOS", "platform MACOS extra"),
     valid.sub("minos 26.0", "minos 26.0 extra"),
     valid.sub("sdk 26.2", "sdk 26.2 extra")}.each do |output|
      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        parser.parse!(output)
      end
      error.message.not_nil!.should contain("collector Mach-O build metadata")
    end
  end

  it "rejects install-name, dependency, and missing-symbol mismatches" do
    with_native_instance_runtime_manifest_copy("install-name-mismatch") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["collector"].as_h["install_name"] = JSON::Any.new("@rpath/libgc.1.dylib")
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("collector install name differs")
    end

    with_native_instance_runtime_manifest_copy("dependency-mismatch") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["collector"].as_h["dependencies"] = JSON::Any.new([] of JSON::Any)
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("collector dependencies differ")
    end

    with_native_instance_runtime_manifest_copy("symbol-mismatch") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        symbols = native_instance_runtime_extension(document)["collector"]["symbols"].as_h
        symbols["scanned_allocate"] = JSON::Any.new("GC_malloc_atomic")
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("unsupported collector symbol profile")
    end
  end

  it "rejects a collector C ABI signature that differs from the pinned profile" do
    with_native_instance_runtime_manifest_copy("abi-signature-mismatch") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        signatures = native_instance_runtime_extension(document)["collector"]["signatures"].as_h
        signatures["scanned_allocate"] = JSON::Any.new("void*(unsigned long)")
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("unsupported collector ABI profile")
    end
  end

  it "binds selective publication to the root policy independently of placement" do
    with_native_instance_runtime_manifest_copy("root-policy-switch") do |path|
      selective = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-store-reload-after-may-collect-v1")
      end
      legacy = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      legacy.publishes_roots_once?.should be_false
      legacy.clears_roots_after_last_use?.should be_false
      legacy.reuses_root_slots?.should be_false
      selective.reuses_root_slots?.should be_false
      selective.clears_roots_after_last_use?.should be_false
      legacy.profile_id.should eq(selective.profile_id)
      legacy.allocation_effects.should eq(selective.allocation_effects)
      legacy.target_key_sha256.should_not eq(selective.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { selective.assert_current! }
    end
  end

  it "separates last-use slot contents from registration and placement permission" do
    with_native_instance_runtime_manifest_copy("root-lifetime-switch") do |path|
      permanent = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-last-use-v3")
      end
      last_use = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      last_use.publishes_roots_once?.should be_true
      last_use.clears_roots_after_last_use?.should be_true
      last_use.reuses_root_slots?.should be_false
      last_use.root_table_lifetime.should eq("process")
      last_use.profile_id.should eq(permanent.profile_id)
      last_use.allocation_effects.should eq(AdamasV2::NativeInstanceAllocationEffect.flags(LastUseRootLifetime, NullTrapBeforeInitialization, MayCollect))
      last_use.target_key_sha256.should_not eq(permanent.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { permanent.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-reuse-v4")
      end
      reuse = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      reuse.publishes_roots_once?.should be_true
      reuse.clears_roots_after_last_use?.should be_true
      reuse.reuses_root_slots?.should be_true
      reuse.tracks_graph_lifetimes?.should be_false
      reuse.root_table_lifetime.should eq("process")
      reuse.profile_id.should eq(last_use.profile_id)
      reuse.allocation_effects.should eq(last_use.allocation_effects)
      reuse.target_key_sha256.should_not eq(last_use.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { last_use.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-graph-v5")
      end
      graph = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      graph.tracks_graph_lifetimes?.should be_true
      graph.releases_unselected_roots?.should be_false
      graph.reuses_root_slots?.should be_true
      graph.clears_roots_after_last_use?.should be_true
      graph.publishes_roots_once?.should be_true
      graph.root_table_lifetime.should eq("process")
      graph.profile_id.should eq(reuse.profile_id)
      graph.allocation_effects.should eq(reuse.allocation_effects)
      graph.target_key_sha256.should_not eq(reuse.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { reuse.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-branch-v6")
      end
      branch = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      branch.reuses_unselected_roots?.should be_false
      branch.releases_unselected_roots?.should be_true
      branch.tracks_graph_lifetimes?.should be_true
      branch.reuses_root_slots?.should be_true
      branch.clears_roots_after_last_use?.should be_true
      branch.publishes_roots_once?.should be_true
      branch.root_table_lifetime.should eq("process")
      branch.allocation_effects.should eq(graph.allocation_effects)
      branch.target_key_sha256.should_not eq(graph.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { graph.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-dynamic-reuse-v7")
      end
      dynamic = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      dynamic.reuses_unselected_roots?.should be_true
      dynamic.releases_unselected_roots?.should be_true
      dynamic.tracks_graph_lifetimes?.should be_true
      dynamic.reuses_root_slots?.should be_true
      dynamic.clears_roots_after_last_use?.should be_true
      dynamic.publishes_roots_once?.should be_true
      dynamic.root_table_lifetime.should eq("process")
      dynamic.allocation_effects.should eq(branch.allocation_effects)
      dynamic.target_key_sha256.should_not eq(branch.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { branch.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-factory-reuse-v8")
      end
      factory = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      dynamic.reuses_factory_roots?.should be_false
      factory.reuses_factory_roots?.should be_true
      factory.reuses_unselected_roots?.should be_true
      factory.releases_unselected_roots?.should be_true
      factory.tracks_graph_lifetimes?.should be_true
      factory.reuses_root_slots?.should be_true
      factory.clears_roots_after_last_use?.should be_true
      factory.publishes_roots_once?.should be_true
      factory.allocation_effects.should eq(dynamic.allocation_effects)
      factory.target_key_sha256.should_not eq(dynamic.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { dynamic.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-chain-reuse-v9")
      end
      chain = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      factory.relends_factory_roots?.should be_false
      chain.relends_factory_roots?.should be_true
      chain.reuses_factory_roots?.should be_true
      chain.publishes_roots_once?.should be_true
      chain.allocation_effects.should eq(factory.allocation_effects)
      chain.target_key_sha256.should_not eq(factory.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { factory.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-prefix-reuse-v10")
      end
      prefix = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      chain.preserves_root_loan_prefix?.should be_false
      prefix.preserves_root_loan_prefix?.should be_true
      prefix.relends_factory_roots?.should be_true
      prefix.reuses_factory_roots?.should be_true
      prefix.publishes_roots_once?.should be_true
      prefix.allocation_effects.should eq(chain.allocation_effects)
      prefix.target_key_sha256.should_not eq(chain.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { chain.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-component-reuse-v11")
      end
      components = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      prefix.replays_root_components?.should be_false
      components.replays_root_components?.should be_true
      components.preserves_root_loan_prefix?.should be_true
      components.publishes_roots_once?.should be_true
      components.allocation_effects.should eq(prefix.allocation_effects)
      components.target_key_sha256.should_not eq(prefix.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { prefix.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-proved-reuse-v12")
      end
      proved = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      components.reuses_proved_roots?.should be_false
      proved.reuses_proved_roots?.should be_true
      proved.replays_root_components?.should be_true
      proved.preserves_root_loan_prefix?.should be_true
      proved.allocation_effects.should eq(components.allocation_effects)
      proved.target_key_sha256.should_not eq(components.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { components.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-budget-reuse-v13")
      end
      budget = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      proved.reserves_root_search?.should be_false
      budget.reserves_root_search?.should be_true
      budget.reuses_proved_roots?.should be_true
      budget.allocation_effects.should eq(proved.allocation_effects)
      budget.target_key_sha256.should_not eq(proved.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { proved.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-deadline-reuse-v14")
      end
      deadline = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      budget.prices_root_deadlines?.should be_false
      deadline.prices_root_deadlines?.should be_true
      deadline.reserves_root_search?.should be_true
      deadline.reuses_proved_roots?.should be_true
      deadline.allocation_effects.should eq(budget.allocation_effects)
      deadline.target_key_sha256.should_not eq(budget.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { budget.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-fragment-reuse-v15")
      end
      fragment = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      deadline.prices_root_fragments?.should be_false
      fragment.prices_root_fragments?.should be_true
      fragment.prices_root_deadlines?.should be_true
      fragment.reserves_root_search?.should be_true
      fragment.reuses_proved_roots?.should be_true
      fragment.allocation_effects.should eq(deadline.allocation_effects)
      fragment.target_key_sha256.should_not eq(deadline.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { deadline.assert_current! }

      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] =
          JSON::Any.new("registered-static-root-table-offset-reuse-v16")
      end
      offset = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      fragment.prices_root_offsets?.should be_false
      offset.prices_root_offsets?.should be_true
      offset.prices_root_fragments?.should be_true
      offset.reserves_root_search?.should be_true
      offset.reuses_proved_roots?.should be_true
      offset.allocation_effects.should eq(fragment.allocation_effects)
      offset.target_key_sha256.should_not eq(fragment.target_key_sha256)
      expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /manifest changed/) { fragment.assert_current! }
    end
  end

  it "refuses selective publication with weakened root obligations" do
    {"store_before_may_collect", "reload_after_may_collect", "register_before_first_allocation",
     "unregister_before_exit"}.each do |key|
      with_native_instance_runtime_manifest_copy("changed-#{key}") do |path|
        rewrite_native_instance_runtime_manifest(path) do |document|
          policy = native_instance_runtime_extension(document)["root_policy"].as_h
          policy[key] = JSON::Any.new(!policy[key].as_bool)
        end
        SELECTIVE_INSTANCE_ROOT_POLICIES.each do |id|
          rewrite_native_instance_runtime_manifest(path) do |document|
            native_instance_runtime_extension(document)["root_policy"].as_h["id"] = JSON::Any.new(id)
          end
          expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /unsupported instance root policy/) do
            AdamasV2::NativeInstanceRuntimeFacts.load(path)
          end
        end
      end
    end
  end

  it "rejects a different collector build even when the manifest authenticates its bytes" do
    with_native_instance_runtime_manifest_copy("unreviewed-build") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        collector = native_instance_runtime_extension(document)["collector"].as_h
        copy = File.join(File.dirname(path), "unreviewed.dylib")
        File.write(copy, File.read(collector["library_path"].as_s) + "changed")
        collector["library_path"] = JSON::Any.new(copy)
        collector["library_sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(File.read(copy)))
      end
      SELECTIVE_INSTANCE_ROOT_POLICIES.each do |id|
        rewrite_native_instance_runtime_manifest(path) do |document|
          native_instance_runtime_extension(document)["root_policy"].as_h["id"] = JSON::Any.new(id)
        end
        expect_raises(AdamasV2::NativeInstanceRuntimeFactsError, /selective root publication requires/) do
          AdamasV2::NativeInstanceRuntimeFacts.load(path)
        end
      end
    end
  end

  it "rejects an unsupported root policy and deployment binding" do
    with_native_instance_runtime_manifest_copy("root-policy-mismatch") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["root_policy"].as_h["id"] = JSON::Any.new("unregistered")
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("unsupported instance root policy")
    end

    with_native_instance_runtime_manifest_copy("deployment-mismatch") do |path|
      rewrite_native_instance_runtime_manifest(path) do |document|
        native_instance_runtime_extension(document)["deployment"].as_h["executable_rpath"] = JSON::Any.new("/opt/homebrew/lib")
      end

      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        AdamasV2::NativeInstanceRuntimeFacts.load(path)
      end
      error.message.not_nil!.should contain("unsupported runtime bundle binding")
    end
  end

  it "rejects facts after the manifest bytes change" do
    with_native_instance_runtime_manifest_copy("stale-facts") do |path|
      facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      File.write(path, File.read(path) + " ")
      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        facts.assert_current!
      end
      error.message.not_nil!.should contain("manifest changed after runtime facts were issued")
    end
  end

  it "rejects collector bytes changed after facts are issued" do
    with_native_instance_runtime_manifest_copy("stale-library") do |path|
      document = JSON.parse(File.read(path))
      collector = native_instance_runtime_extension(document)["collector"]
      original_library = collector["library_path"].as_s
      copy_path = File.join(File.dirname(path), "libgc-copy.dylib")
      FileUtils.cp(original_library, copy_path)
      rewrite_native_instance_runtime_manifest(path) do |mutable_document|
        native_instance_runtime_extension(mutable_document)["collector"].as_h["library_path"] = JSON::Any.new(copy_path)
      end

      facts = AdamasV2::NativeInstanceRuntimeFacts.load(path)
      File.chmod(copy_path, 0o600)
      File.write(copy_path, File.read(copy_path) + "changed")
      error = expect_raises(AdamasV2::NativeInstanceRuntimeFactsError) do
        facts.assert_current!
      end
      error.message.not_nil!.should contain("collector library hash differs")
    end
  end
end
