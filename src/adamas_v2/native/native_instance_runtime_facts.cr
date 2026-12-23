require "digest/sha256"
require "json"
require "./native_target_facts"

module AdamasV2
  class NativeInstanceRuntimeFactsError < Exception
  end

  # Effects a replacement for the issued scanned allocation and caller roots
  # must preserve. These are part of the runtime profile's semantics.
  @[Flags]
  enum NativeInstanceAllocationEffect
    ProcessRootLifetime
    NullTrapBeforeInitialization
    MayCollect
    LastUseRootLifetime
  end

  # Immutable metadata for the BDWGC-backed native instance runtime profiles.
  # This class validates link/runtime identities; it never loads the collector or
  # allocates a managed object.
  class NativeInstanceRuntimeFacts
    private VIRTUAL_SCALAR_PROFILE = "bdwgc-8.2.12-virtual-scalar-locals-v1"
    private VIRTUAL_GRAPH_PROFILE  = "bdwgc-8.2.12-virtual-graph-locals-v1"
    private PARTIAL_GRAPH_PROFILE  = "bdwgc-8.2.12-partial-graph-locals-v1"
    private HYBRID_ARC_PROFILE     = "bdwgc-8.2.12-hybrid-arc-v1"
    private HYBRID_STACK_PROFILE   = "bdwgc-8.2.12-hybrid-stack-v1"

    private PREFIX_ROOTS          = "registered-static-root-table-store-reload-after-may-collect-v1"
    private PUBLISH_ONCE_ROOTS    = "registered-static-root-table-publish-once-v2"
    private LAST_USE_ROOTS        = "registered-static-root-table-last-use-v3"
    private REUSE_ROOTS           = "registered-static-root-table-reuse-v4"
    private GRAPH_ROOTS           = "registered-static-root-table-graph-v5"
    private BRANCH_ROOTS          = "registered-static-root-table-branch-v6"
    private DYNAMIC_REUSE_ROOTS   = "registered-static-root-table-dynamic-reuse-v7"
    private FACTORY_REUSE_ROOTS   = "registered-static-root-table-factory-reuse-v8"
    private CHAIN_REUSE_ROOTS     = "registered-static-root-table-chain-reuse-v9"
    private PREFIX_REUSE_ROOTS    = "registered-static-root-table-prefix-reuse-v10"
    private COMPONENT_REUSE_ROOTS = "registered-static-root-table-component-reuse-v11"
    private PROVED_REUSE_ROOTS    = "registered-static-root-table-proved-reuse-v12"
    private BUDGET_REUSE_ROOTS    = "registered-static-root-table-budget-reuse-v13"
    private DEADLINE_REUSE_ROOTS  = "registered-static-root-table-deadline-reuse-v14"
    private FRAGMENT_REUSE_ROOTS  = "registered-static-root-table-fragment-reuse-v15"
    private OFFSET_REUSE_ROOTS    = "registered-static-root-table-offset-reuse-v16"
    private SELECTIVE_ROOTS       = {PUBLISH_ONCE_ROOTS, LAST_USE_ROOTS, REUSE_ROOTS, GRAPH_ROOTS, BRANCH_ROOTS, DYNAMIC_REUSE_ROOTS, FACTORY_REUSE_ROOTS, CHAIN_REUSE_ROOTS, PREFIX_REUSE_ROOTS, COMPONENT_REUSE_ROOTS, PROVED_REUSE_ROOTS, BUDGET_REUSE_ROOTS, DEADLINE_REUSE_ROOTS, FRAGMENT_REUSE_ROOTS, OFFSET_REUSE_ROOTS}
    # Changing the collector under the same ABI needs a new review of
    # address stability and process-long static root registration.
    private PUBLISH_ONCE_COLLECTOR_SHA256 = "5f74d1a03ba7a27860463522d16a9b4cbc6a648e93a5bb915c79652584443073"

    getter allocation_effects : NativeInstanceAllocationEffect

    # A closed program can choose owned storage before any GC request is
    # issued. All other programs keep the complete authenticated GC path.
    def permits_local_arc? : Bool
      @profile_id == HYBRID_ARC_PROFILE || permits_main_stack?
    end

    # Authorize bounded frame storage before issuing any heap request.
    # The effects of actual heap allocations stay unchanged on fallback.
    def permits_main_stack? : Bool
      @profile_id == HYBRID_STACK_PROFILE
    end

    # This permits SSA placement before committing to a heap request.
    # The effects of every physical allocation remain mandatory.
    def permits_virtual_scalar_locals? : Bool
      @profile_id == VIRTUAL_SCALAR_PROFILE || permits_virtual_graph_locals?
    end

    def permits_virtual_graph_locals? : Bool
      @profile_id == VIRTUAL_GRAPH_PROFILE || permits_partial_graph_locals?
    end

    def permits_partial_graph_locals? : Bool
      @profile_id == PARTIAL_GRAPH_PROFILE
    end

    struct MachOBuildVersion
      getter platform : String
      getter minimum_macos_version : String
      getter sdk_version : String

      def initialize(@platform : String, @minimum_macos_version : String, @sdk_version : String)
      end

      # Parse vtool's build-version fields without substring matching. Each
      # field must appear exactly once and contain exactly one value.
      def self.parse!(output : String) : MachOBuildVersion
        fields = Hash(String, Array(String)).new do |hash, key|
          hash[key] = [] of String
        end

        output.each_line do |line|
          parts = line.strip.split(/\s+/)
          next if parts.empty?

          key = parts[0]
          next unless key == "platform" || key == "minos" || key == "sdk"

          unless parts.size == 2 && !parts[1].empty?
            raise NativeInstanceRuntimeFactsError.new("collector Mach-O build metadata has an ambiguous #{key} field")
          end
          fields[key] << parts[1]
        end

        {"platform", "minos", "sdk"}.each do |key|
          unless fields[key].size == 1
            raise NativeInstanceRuntimeFactsError.new("collector Mach-O build metadata must contain exactly one #{key} field")
          end
        end

        new(fields["platform"][0], fields["minos"][0], fields["sdk"][0])
      end
    end

    @manifest_path : String
    @manifest_sha256 : String
    @target_facts : NativeTargetFacts
    @target_key_sha256 : String
    @profile_id : String
    @collector_name : String
    @collector_version : String
    @library_path : String
    @library_sha256 : String
    @library_install_name : String
    @dependency_install_names : Array(String)
    @architecture : String
    @minimum_macos_version : String
    @sdk_version : String
    @initialize_symbol : String
    @initialize_signature : String
    @scanned_allocation_symbol : String
    @scanned_allocation_signature : String
    @root_registration_symbol : String
    @root_registration_signature : String
    @root_policy_id : String
    @root_table_storage : String
    @root_table_lifetime : String
    @store_before_may_collect : Bool
    @reload_after_may_collect : Bool
    @register_before_first_allocation : Bool
    @unregister_before_exit : Bool
    @bundle_relative_library_path : String
    @bundle_install_name : String
    @executable_rpath : String

    private def initialize(
      @manifest_path : String,
      @manifest_sha256 : String,
      @target_facts : NativeTargetFacts,
      @target_key_sha256 : String,
      @profile_id : String,
      @collector_name : String,
      @collector_version : String,
      @library_path : String,
      @library_sha256 : String,
      @library_install_name : String,
      dependency_install_names : Array(String),
      @architecture : String,
      @minimum_macos_version : String,
      @sdk_version : String,
      @initialize_symbol : String,
      @initialize_signature : String,
      @scanned_allocation_symbol : String,
      @scanned_allocation_signature : String,
      @root_registration_symbol : String,
      @root_registration_signature : String,
      @root_policy_id : String,
      @root_table_storage : String,
      @root_table_lifetime : String,
      @store_before_may_collect : Bool,
      @reload_after_may_collect : Bool,
      @register_before_first_allocation : Bool,
      @unregister_before_exit : Bool,
      @bundle_relative_library_path : String,
      @bundle_install_name : String,
      @executable_rpath : String,
    )
      @dependency_install_names = dependency_install_names.dup
      @allocation_effects = required_allocation_effects
    end

    def self.load(manifest_path : String) : NativeInstanceRuntimeFacts
      path = File.expand_path(manifest_path)
      raw = File.read(path)
      manifest_sha256 = Digest::SHA256.hexdigest(raw)
      document = JSON.parse(raw)
      unless document["schema"].as_i == 1
        mismatch("unsupported native toolchain manifest schema")
      end
      unless document.as_h.has_key?("native_instance_runtime")
        mismatch("native toolchain manifest has no native_instance_runtime extension")
      end

      runtime = document["native_instance_runtime"]
      unless runtime["schema"].as_i == 1
        mismatch("unsupported native instance runtime schema")
      end
      unless runtime.as_h.keys.sort == ["collector", "deployment", "profile_id", "root_policy", "schema"]
        mismatch("native instance runtime extension has an unexpected shape")
      end

      profile_id = runtime["profile_id"].as_s
      unless {"bdwgc-8.2.12-scanned-instance-v1", VIRTUAL_SCALAR_PROFILE, VIRTUAL_GRAPH_PROFILE, PARTIAL_GRAPH_PROFILE, HYBRID_ARC_PROFILE, HYBRID_STACK_PROFILE}.includes?(profile_id)
        mismatch("unsupported native instance runtime profile")
      end

      collector = runtime["collector"]
      unless collector.as_h.keys.sort == [
               "architecture", "dependencies", "install_name", "library_path", "library_sha256",
               "minimum_macos_version", "name", "sdk_version", "signatures", "symbols", "version",
             ]
        mismatch("native instance collector facts have an unexpected shape")
      end
      collector_name = collector["name"].as_s
      collector_version = collector["version"].as_s
      unless collector_name == "bdw-gc" && collector_version == "8.2.12"
        mismatch("unsupported native instance collector identity")
      end

      library_path = collector["library_path"].as_s
      library_sha256 = collector["library_sha256"].as_s
      library_install_name = collector["install_name"].as_s
      architecture = collector["architecture"].as_s
      minimum_macos_version = collector["minimum_macos_version"].as_s
      sdk_version = collector["sdk_version"].as_s
      dependencies = collector["dependencies"].as_a.map(&.as_s)
      symbols = collector["symbols"]
      unless symbols.as_h.keys.sort == ["initialize", "register_roots", "scanned_allocate"]
        mismatch("native instance collector symbol facts have an unexpected shape")
      end
      initialize_symbol = symbols["initialize"].as_s
      scanned_allocation_symbol = symbols["scanned_allocate"].as_s
      root_registration_symbol = symbols["register_roots"].as_s
      unless initialize_symbol == "GC_init" &&
             scanned_allocation_symbol == "GC_malloc" &&
             root_registration_symbol == "GC_add_roots"
        mismatch("unsupported collector symbol profile")
      end
      signatures = collector["signatures"]
      unless signatures.as_h.keys.sort == ["initialize", "register_roots", "scanned_allocate"]
        mismatch("native instance collector ABI facts have an unexpected shape")
      end
      initialize_signature = signatures["initialize"].as_s
      scanned_allocation_signature = signatures["scanned_allocate"].as_s
      root_registration_signature = signatures["register_roots"].as_s
      unless initialize_signature == "void(void)" &&
             scanned_allocation_signature == "void*(size_t)" &&
             root_registration_signature == "void(void*,void*)"
        mismatch("unsupported collector ABI profile")
      end

      root_policy = runtime["root_policy"]
      unless root_policy.as_h.keys.sort == [
               "id", "lifetime", "register_before_first_allocation", "registration_range",
               "reload_after_may_collect", "slot_access", "storage", "store_before_may_collect",
               "unregister_before_exit",
             ]
        mismatch("native instance root policy has an unexpected shape")
      end
      root_policy_id = root_policy["id"].as_s
      root_table_storage = root_policy["storage"].as_s
      registration_range = root_policy["registration_range"].as_s
      root_table_lifetime = root_policy["lifetime"].as_s
      slot_access = root_policy["slot_access"].as_s
      store_before_may_collect = root_policy["store_before_may_collect"].as_bool
      reload_after_may_collect = root_policy["reload_after_may_collect"].as_bool
      register_before_first_allocation = root_policy["register_before_first_allocation"].as_bool
      unregister_before_exit = root_policy["unregister_before_exit"].as_bool
      unless (root_policy_id == PREFIX_ROOTS || SELECTIVE_ROOTS.includes?(root_policy_id)) &&
             root_table_storage == "module-static-pointer-table" &&
             registration_range == "low-inclusive-high-exclusive" &&
             root_table_lifetime == "process" &&
             slot_access == "volatile" &&
             store_before_may_collect &&
             reload_after_may_collect &&
             register_before_first_allocation &&
             !unregister_before_exit
        mismatch("unsupported instance root policy")
      end

      deployment = runtime["deployment"]
      unless deployment.as_h.keys.sort == ["executable_rpath", "install_name", "relative_library_path"]
        mismatch("native instance deployment facts have an unexpected shape")
      end
      bundle_relative_library_path = deployment["relative_library_path"].as_s
      bundle_install_name = deployment["install_name"].as_s
      executable_rpath = deployment["executable_rpath"].as_s
      unless bundle_relative_library_path == "lib/libgc.1.dylib" &&
             bundle_install_name == "@rpath/libgc.1.dylib" &&
             executable_rpath == "@executable_path/../lib"
        mismatch("unsupported runtime bundle binding")
      end

      target_facts = NativeTargetFacts.load(path)
      unless target_facts.class == NativeTargetFacts
        mismatch("runtime facts require target facts issued by NativeTargetFacts.load")
      end
      unless target_facts.manifest_sha256 == manifest_sha256
        mismatch("toolchain manifest changed while target and runtime facts were loading")
      end
      unless architecture == "arm64" && target_facts.normalized_llvm_triple.starts_with?("arm64-apple-macosx")
        mismatch("collector architecture differs from target")
      end
      unless minimum_macos_version == target_facts.minimum_macos_version
        mismatch("collector minimum OS differs from target")
      end

      verify_library_path!(library_path)
      verify_sha256!(library_path, library_sha256)
      if SELECTIVE_ROOTS.includes?(root_policy_id) && library_sha256 != PUBLISH_ONCE_COLLECTOR_SHA256
        mismatch("selective root publication requires the reviewed non-moving collector build")
      end
      verify_architecture!(library_path, architecture)
      verify_build_version!(library_path, minimum_macos_version, sdk_version)
      verify_install_name!(library_path, library_install_name)
      verify_dependencies!(library_path, library_install_name, dependencies)
      verify_symbols!(library_path, [initialize_symbol, scanned_allocation_symbol, root_registration_symbol])
      unless sha256_file(library_path) == library_sha256 && sha256_file(path) == manifest_sha256
        mismatch("native instance runtime inputs changed while facts were loading")
      end

      new(
        path,
        manifest_sha256,
        target_facts,
        target_facts.target_key_sha256,
        profile_id,
        collector_name,
        collector_version,
        library_path,
        library_sha256,
        library_install_name,
        dependencies,
        architecture,
        minimum_macos_version,
        sdk_version,
        initialize_symbol,
        initialize_signature,
        scanned_allocation_symbol,
        scanned_allocation_signature,
        root_registration_symbol,
        root_registration_signature,
        root_policy_id,
        root_table_storage,
        root_table_lifetime,
        store_before_may_collect,
        reload_after_may_collect,
        register_before_first_allocation,
        unregister_before_exit,
        bundle_relative_library_path,
        bundle_install_name,
        executable_rpath,
      )
    rescue error : NativeInstanceRuntimeFactsError
      raise error
    rescue error : Exception
      mismatch("native instance runtime facts validation failed: #{error.message}")
    end

    # Validate that a consumer received a value issued by this exact loader,
    # rather than a subclass that can override freshness checks or metadata.
    def self.assert_issued_current!(facts : NativeInstanceRuntimeFacts) : Nil
      unless facts.class == NativeInstanceRuntimeFacts
        mismatch("runtime facts must be issued by NativeInstanceRuntimeFacts.load")
      end
      facts.assert_current!
    end

    # The pinned Crystal macOS arm64 ABI models pthread_t as a pointer. Keep
    # this capability conditional on the exact authenticated target and check
    # the two Boehm thread entry points only when a joined-thread region exists.
    # The manifest schema remains unchanged: these names are additional
    # required exports from the already hash-authenticated collector dylib.
    def self.assert_joined_thread_supported!(facts : NativeInstanceRuntimeFacts) : Nil
      assert_issued_current!(facts)
      target = facts.target_facts
      unless target.declared_target == "aarch64-apple-darwin25.6.0" &&
             target.normalized_llvm_triple == "arm64-apple-macosx26.0.0" &&
             target.minimum_macos_version == "26.0"
        mismatch("joined-thread pthread handle carrier is not reviewed for this native target")
      end
      verify_symbols!(facts.library_path, ["GC_pthread_create", "GC_pthread_join"])
      facts.assert_current!
    end

    # This foreign-thread-specific corridor uses Darwin's pthread_key_t as an
    # unsigned long (i64 on the pinned arm64 target) and GC_base to recognize
    # an exact BDWGC object base. Keep its extra collector symbol check scoped
    # to programs that actually carry this source-issued instruction.
    def self.assert_foreign_retention_supported!(facts : NativeInstanceRuntimeFacts) : Nil
      assert_issued_current!(facts)
      target = facts.target_facts
      unless target.declared_target == "aarch64-apple-darwin25.6.0" &&
             target.normalized_llvm_triple == "arm64-apple-macosx26.0.0" &&
             target.minimum_macos_version == "26.0" &&
             target.sdk_version == "26.5"
        mismatch("foreign-retention pthread key ABI is not reviewed for this native target and SDK")
      end
      verify_symbols!(facts.library_path, ["GC_base"])
      facts.assert_current!
    end

    def manifest_sha256 : String
      @manifest_sha256.dup
    end

    # The same-manifest target facts used to issue this runtime profile. Layout
    # queries may consume this exact NativeTargetFacts snapshot.
    def target_facts : NativeTargetFacts
      @target_facts
    end

    def target_key_sha256 : String
      @target_key_sha256.dup
    end

    def profile_id : String
      @profile_id.dup
    end

    def collector_name : String
      @collector_name.dup
    end

    def collector_version : String
      @collector_version.dup
    end

    def library_path : String
      @library_path.dup
    end

    def library_sha256 : String
      @library_sha256.dup
    end

    def library_install_name : String
      @library_install_name.dup
    end

    def dependency_install_names : Array(String)
      @dependency_install_names.dup
    end

    def architecture : String
      @architecture.dup
    end

    def minimum_macos_version : String
      @minimum_macos_version.dup
    end

    def sdk_version : String
      @sdk_version.dup
    end

    def initialize_symbol : String
      @initialize_symbol.dup
    end

    def initialize_signature : String
      @initialize_signature.dup
    end

    def scanned_allocation_symbol : String
      @scanned_allocation_symbol.dup
    end

    def scanned_allocation_signature : String
      @scanned_allocation_signature.dup
    end

    def root_registration_symbol : String
      @root_registration_symbol.dup
    end

    def root_registration_signature : String
      @root_registration_signature.dup
    end

    def root_policy_id : String
      @root_policy_id.dup
    end

    def publishes_roots_once? : Bool
      SELECTIVE_ROOTS.includes?(@root_policy_id)
    end

    def clears_roots_after_last_use? : Bool
      @root_policy_id == LAST_USE_ROOTS || reuses_root_slots?
    end

    def reuses_root_slots? : Bool
      @root_policy_id == REUSE_ROOTS || tracks_graph_lifetimes?
    end

    def tracks_graph_lifetimes? : Bool
      @root_policy_id == GRAPH_ROOTS || releases_unselected_roots?
    end

    def releases_unselected_roots? : Bool
      @root_policy_id == BRANCH_ROOTS || reuses_unselected_roots?
    end

    def reuses_unselected_roots? : Bool
      @root_policy_id == DYNAMIC_REUSE_ROOTS || reuses_factory_roots?
    end

    def reuses_factory_roots? : Bool
      @root_policy_id == FACTORY_REUSE_ROOTS || relends_factory_roots?
    end

    def relends_factory_roots? : Bool
      @root_policy_id == CHAIN_REUSE_ROOTS || preserves_root_loan_prefix?
    end

    def preserves_root_loan_prefix? : Bool
      @root_policy_id == PREFIX_REUSE_ROOTS || replays_root_components?
    end

    def replays_root_components? : Bool
      @root_policy_id == COMPONENT_REUSE_ROOTS || reuses_proved_roots?
    end

    def reuses_proved_roots? : Bool
      @root_policy_id == PROVED_REUSE_ROOTS || reserves_root_search?
    end

    def reserves_root_search? : Bool
      @root_policy_id == BUDGET_REUSE_ROOTS || prices_root_deadlines?
    end

    def prices_root_deadlines? : Bool
      @root_policy_id == DEADLINE_REUSE_ROOTS || prices_root_fragments?
    end

    def prices_root_fragments? : Bool
      @root_policy_id == FRAGMENT_REUSE_ROOTS || prices_root_offsets?
    end

    def prices_root_offsets? : Bool
      @root_policy_id == OFFSET_REUSE_ROOTS
    end

    def required_allocation_effects : NativeInstanceAllocationEffect
      lifetime = clears_roots_after_last_use? ? NativeInstanceAllocationEffect::LastUseRootLifetime : NativeInstanceAllocationEffect::ProcessRootLifetime
      lifetime | NativeInstanceAllocationEffect.flags(NullTrapBeforeInitialization, MayCollect)
    end

    def root_table_storage : String
      @root_table_storage.dup
    end

    def root_table_lifetime : String
      @root_table_lifetime.dup
    end

    # Both policies require publication before collection and a reload
    # for each subsequent root use. Only v1 requires an immediate walk
    # of the entire prefix, including roots that are never read again.
    def store_before_may_collect? : Bool
      @store_before_may_collect
    end

    def reload_after_may_collect? : Bool
      @reload_after_may_collect
    end

    def register_before_first_allocation? : Bool
      @register_before_first_allocation
    end

    def unregister_before_exit? : Bool
      @unregister_before_exit
    end

    def bundle_relative_library_path : String
      @bundle_relative_library_path.dup
    end

    def bundle_install_name : String
      @bundle_install_name.dup
    end

    def executable_rpath : String
      @executable_rpath.dup
    end

    # Revalidate every byte input that makes this metadata snapshot current.
    # This performs no collector load or initialization.
    def assert_current! : Nil
      unless current_sha256_file(@manifest_path) == @manifest_sha256
        raise NativeInstanceRuntimeFactsError.new("toolchain manifest changed after runtime facts were issued")
      end
      @target_facts.assert_current!
      unless @target_facts.class == NativeTargetFacts &&
             @target_facts.manifest_sha256 == @manifest_sha256 &&
             @target_facts.target_key_sha256 == @target_key_sha256
        raise NativeInstanceRuntimeFactsError.new("native target key changed after runtime facts were issued")
      end
      verify_current_sha256!(@library_path, @library_sha256)
    rescue error : NativeInstanceRuntimeFactsError
      raise error
    rescue error : Exception
      raise NativeInstanceRuntimeFactsError.new("native instance runtime freshness check failed: #{error.message}")
    end

    private def verify_current_sha256!(path : String, expected : String) : Nil
      unless File.file?(path) && !File.symlink?(path) && current_sha256_file(path) == expected
        raise NativeInstanceRuntimeFactsError.new("collector library hash differs after runtime facts were issued")
      end
    end

    private def current_sha256_file(path : String) : String
      unless File.file?(path)
        raise NativeInstanceRuntimeFactsError.new("pinned native instance runtime input is missing: #{path}")
      end
      Digest::SHA256.hexdigest do |digest|
        File.open(path) do |file|
          digest.update(file)
        end
      end
    end

    private def self.verify_library_path!(path : String) : Nil
      unless path.starts_with?("/") && File.file?(path) && !File.symlink?(path)
        mismatch("collector library path must be an absolute regular non-symlink file")
      end
      unless File.realpath(path) == path
        mismatch("collector library path must be canonical")
      end
    end

    private def self.verify_sha256!(path : String, expected : String) : Nil
      unless sha256_file(path) == expected
        mismatch("collector library hash differs from the native manifest")
      end
    end

    private def self.verify_architecture!(path : String, expected : String) : Nil
      output = run_tool!("/usr/bin/lipo", ["-archs", path])
      unless output.strip == expected
        mismatch("collector architecture differs from its Mach-O file")
      end
    end

    private def self.verify_build_version!(path : String, minimum : String, sdk : String) : Nil
      output = run_tool!("/usr/bin/vtool", ["-show-build", path])
      build = MachOBuildVersion.parse!(output)
      unless build.platform == "MACOS" && build.minimum_macos_version == minimum
        mismatch("collector platform or minimum OS differs from the pinned dylib build metadata")
      end
      unless build.sdk_version == sdk
        mismatch("collector SDK differs from the pinned dylib build metadata")
      end
    end

    private def self.verify_install_name!(path : String, expected : String) : Nil
      lines = run_tool!("/usr/bin/otool", ["-D", path]).lines.map(&.strip).reject(&.empty?)
      unless lines.size == 2 && lines[1] == expected
        mismatch("collector install name differs from the native manifest")
      end
    end

    private def self.verify_dependencies!(path : String, install_name : String, dependencies : Array(String)) : Nil
      actual = [] of String
      run_tool!("/usr/bin/otool", ["-L", path]).each_line do |line|
        name = line.strip
        next if name.empty? || name.ends_with?(":")
        actual << name.split(" (", 2)[0]
      end
      expected = ([install_name] + dependencies).sort
      unless actual.sort == expected && dependencies.uniq == dependencies
        mismatch("collector dependencies differ from the native manifest")
      end
    end

    private def self.verify_symbols!(path : String, expected : Array(String)) : Nil
      symbols = [] of String
      run_tool!("/usr/bin/nm", ["-gU", path]).each_line do |line|
        parts = line.split(/\s+/).reject(&.empty?)
        if symbol = parts.last?
          symbols << symbol
        end
      end
      missing = expected.reject { |symbol| symbols.includes?("_#{symbol}") }
      unless missing.empty?
        mismatch("collector is missing a required runtime symbol: #{missing.join(", ")}")
      end
    end

    private def self.run_tool!(path : String, args : Array(String)) : String
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(path, args, output: stdout, error: stderr, clear_env: true)
      unless status.success?
        mismatch("runtime metadata tool failed: #{path} #{args.join(" ")}: #{stderr.to_s}")
      end
      stdout.to_s
    end

    private def self.sha256_file(path : String) : String
      unless File.file?(path)
        mismatch("pinned native instance runtime input is missing: #{path}")
      end
      Digest::SHA256.hexdigest do |digest|
        File.open(path) do |file|
          digest.update(file)
        end
      end
    end

    private def self.mismatch(message : String) : NoReturn
      raise NativeInstanceRuntimeFactsError.new(message)
    end
  end
end
