require "spec"
require "digest/sha256"
require "../support/pinned_crystal_source_workspace"

private PINNED_CRYSTAL_FIXTURE_ROOT               = AdamasV2::SpecSupport::PINNED_CRYSTAL_FIXTURE_ROOT
private PINNED_CRYSTAL_AUTHORITY                  = AdamasV2::SpecSupport::PINNED_CRYSTAL_AUTHORITY
private PINNED_CRYSTAL_MUTEX                      = AdamasV2::SpecSupport::PINNED_CRYSTAL_MUTEX
private PINNED_CRYSTAL_MU                         = AdamasV2::SpecSupport::PINNED_CRYSTAL_MU
private PINNED_CRYSTAL_NETINET_IN                 = AdamasV2::SpecSupport::PINNED_CRYSTAL_NETINET_IN
private PINNED_CRYSTAL_NETINET_TCP                = AdamasV2::SpecSupport::PINNED_CRYSTAL_NETINET_TCP
private PINNED_CRYSTAL_NETINET_IN_SHA256          = AdamasV2::SpecSupport::PINNED_CRYSTAL_NETINET_IN_SHA256
private PINNED_CRYSTAL_NETINET_TCP_SHA256         = AdamasV2::SpecSupport::PINNED_CRYSTAL_NETINET_TCP_SHA256
private PINNED_CRYSTAL_SANITIZE_SOURCE            = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_SOURCE
private PINNED_CRYSTAL_SANITIZE_HTML              = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_HTML
private PINNED_CRYSTAL_SANITIZE_TEXT              = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_TEXT
private PINNED_CRYSTAL_SANITIZE_WHITELIST         = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_WHITELIST
private PINNED_CRYSTAL_SANITIZE_SAFELIST          = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_SAFELIST
private PINNED_CRYSTAL_SANITIZE_PROCESSOR         = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_PROCESSOR
private PINNED_CRYSTAL_SANITIZE_EMPTY_GLOB        = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_EMPTY_GLOB
private PINNED_CRYSTAL_SANITIZE_SOURCE_SHA256     = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_SOURCE_SHA256
private PINNED_CRYSTAL_SANITIZE_HTML_SHA256       = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_HTML_SHA256
private PINNED_CRYSTAL_SANITIZE_TEXT_SHA256       = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_TEXT_SHA256
private PINNED_CRYSTAL_SANITIZE_WHITELIST_SHA256  = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_WHITELIST_SHA256
private PINNED_CRYSTAL_SANITIZE_SAFELIST_SHA256   = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_SAFELIST_SHA256
private PINNED_CRYSTAL_SANITIZE_PROCESSOR_SHA256  = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_PROCESSOR_SHA256
private PINNED_CRYSTAL_SANITIZE_EMPTY_GLOB_SHA256 = AdamasV2::SpecSupport::PINNED_CRYSTAL_SANITIZE_EMPTY_GLOB_SHA256
private PINNED_CRYSTAL_TARGET                     = AdamasV2::SpecSupport::PINNED_CRYSTAL_TARGET
private PINNED_CRYSTAL_AUTHORITY_SHA256           = AdamasV2::SpecSupport::PINNED_CRYSTAL_AUTHORITY_SHA256
private PINNED_CRYSTAL_MUTEX_SHA256               = AdamasV2::SpecSupport::PINNED_CRYSTAL_MUTEX_SHA256
private PINNED_CRYSTAL_MU_SHA256                  = AdamasV2::SpecSupport::PINNED_CRYSTAL_MU_SHA256
alias PinnedCrystalSourceWorkspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace

describe AdamasV2::PinnedCrystalSourceEnvironment do
  it "preserves the exact locked Sanitize wildcard fixtures" do
    {
      {PINNED_CRYSTAL_SANITIZE_SOURCE, 64_i64, PINNED_CRYSTAL_SANITIZE_SOURCE_SHA256},
      {PINNED_CRYSTAL_SANITIZE_HTML, 11_405_i64, PINNED_CRYSTAL_SANITIZE_HTML_SHA256},
      {PINNED_CRYSTAL_SANITIZE_TEXT, 759_i64, PINNED_CRYSTAL_SANITIZE_TEXT_SHA256},
      {PINNED_CRYSTAL_SANITIZE_WHITELIST, 1_804_i64, PINNED_CRYSTAL_SANITIZE_WHITELIST_SHA256},
      {PINNED_CRYSTAL_SANITIZE_SAFELIST, 2_269_i64, PINNED_CRYSTAL_SANITIZE_SAFELIST_SHA256},
      {PINNED_CRYSTAL_SANITIZE_PROCESSOR, 3_190_i64, PINNED_CRYSTAL_SANITIZE_PROCESSOR_SHA256},
      {PINNED_CRYSTAL_SANITIZE_EMPTY_GLOB, 496_i64, PINNED_CRYSTAL_SANITIZE_EMPTY_GLOB_SHA256},
    }.each do |path, bytes, sha256|
      File.size(path).should eq(bytes)
      Digest::SHA256.hexdigest(File.read(path)).should eq(sha256)
    end
  end

  it "issues a lock-bound environment from the exact authority and sparse canonical roots" do
    File.size(PINNED_CRYSTAL_AUTHORITY).should eq(274_410_i64)
    Digest::SHA256.hexdigest(File.read(PINNED_CRYSTAL_AUTHORITY)).should eq(PINNED_CRYSTAL_AUTHORITY_SHA256)
    File.size(PINNED_CRYSTAL_MUTEX).should eq(2_647_i64)
    Digest::SHA256.hexdigest(File.read(PINNED_CRYSTAL_MUTEX)).should eq(PINNED_CRYSTAL_MUTEX_SHA256)
    File.size(PINNED_CRYSTAL_MU).should eq(12_561_i64)
    Digest::SHA256.hexdigest(File.read(PINNED_CRYSTAL_MU)).should eq(PINNED_CRYSTAL_MU_SHA256)
    File.size(PINNED_CRYSTAL_NETINET_IN).should eq(1_037_i64)
    Digest::SHA256.hexdigest(File.read(PINNED_CRYSTAL_NETINET_IN)).should eq(PINNED_CRYSTAL_NETINET_IN_SHA256)
    File.size(PINNED_CRYSTAL_NETINET_TCP).should eq(93_i64)
    Digest::SHA256.hexdigest(File.read(PINNED_CRYSTAL_NETINET_TCP)).should eq(PINNED_CRYSTAL_NETINET_TCP_SHA256)

    workspace = PinnedCrystalSourceWorkspace.new
    begin
      loaded = workspace.load_profile
      loaded.should be_a(AdamasV2::PinnedCrystalSourceEnvironment)
      environment = loaded.as(AdamasV2::PinnedCrystalSourceEnvironment)
      environment.profile.target.should eq(PINNED_CRYSTAL_TARGET)
      environment.profile.authority_sha256.should eq(PINNED_CRYSTAL_AUTHORITY_SHA256)
      environment.profile.crystal_commit.should eq("73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef")

      # Candidate expansion ordinal is per search root; capture ordinal is
      # caller/session-wide and does not depend on selected source size.
      resolved = environment.resolve(PINNED_CRYSTAL_TARGET, nil, "project/main.cr", "sync/mutex")
      resolved.should be_a(AdamasV2::PinnedRequireSelected)
      selection = resolved.as(AdamasV2::PinnedRequireSelected)
      selection.canonical_path.should eq(File.join(workspace.pin_src_root, "sync", "mutex.cr"))
      selection.origin_root_id.should eq("pin-src")
      selection.search_root_id.should eq("pin-src")
      selection.resolution_root_id.should eq("pinned-crystal:#{PINNED_CRYSTAL_AUTHORITY_SHA256}:pin-src")
      selection.expansion_ordinal.should eq(0)
      selection.expected_bytes.should eq(2_647_i64)
      selection.expected_sha256.should eq(PINNED_CRYSTAL_MUTEX_SHA256)

      capture_result = environment.capture(selection, 7_u64, 16_777_216_i64)
      capture_result.should be_a(AdamasV2::PinnedRequireCaptureSuccess)
      captured = capture_result.as(AdamasV2::PinnedRequireCaptureSuccess).captured
      captured.discovery_ordinal.should eq(7_u64)
      String.new(captured.revision.bytes).should eq(File.read(PINNED_CRYSTAL_MUTEX))

      revalidated = environment.revalidate(selection, captured, 16_777_216_i64)
      revalidated.should be_a(AdamasV2::PinnedRequireRevalidationSuccess)

      original = File.read(selection.canonical_path)
      File.write(selection.canonical_path, "X" + original.byte_slice(1, original.bytesize - 1))
      changed_after_capture = environment.revalidate(selection, captured, 16_777_216_i64)
      changed_after_capture.should be_a(AdamasV2::PinnedRequireRevalidationRefusal)
      changed_after_capture.as(AdamasV2::PinnedRequireRevalidationRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::CaptureMismatch)
    ensure
      workspace.remove
    end
  end

  it "selects an authenticated direct relative target and refuses a changed file size before selection" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      loaded = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      consumer = File.join(workspace.pin_src_root, "sync", "mutex.cr")

      resolved = loaded.resolve(PINNED_CRYSTAL_TARGET, "pin-src", consumer, "./mu")
      resolved.should be_a(AdamasV2::PinnedRequireSelected)
      resolved.as(AdamasV2::PinnedRequireSelected).canonical_path.should eq(File.join(workspace.pin_src_root, "sync", "mu.cr"))
      resolved.as(AdamasV2::PinnedRequireSelected).expansion_ordinal.should be_nil

      File.write(File.join(workspace.pin_src_root, "sync", "mu.cr"), "changed\n")
      changed = loaded.resolve(PINNED_CRYSTAL_TARGET, "pin-src", consumer, "./mu")
      changed.should be_a(AdamasV2::PinnedRequireRefusal)
      changed.as(AdamasV2::PinnedRequireRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::StaleProfile)

      target_path = File.join(workspace.pin_src_root, "sync", "mu.cr")
      FileUtils.cp(PINNED_CRYSTAL_MU, target_path)
      selected_before_content_change = loaded.resolve(PINNED_CRYSTAL_TARGET, "pin-src", consumer, "./mu").as(AdamasV2::PinnedRequireSelected)
      original = File.read(target_path)
      same_size_change = "X" + original.byte_slice(1, original.bytesize - 1)
      File.write(target_path, same_size_change)
      capture_after_change = loaded.capture(selected_before_content_change, 8_u64, 16_777_216_i64)
      capture_after_change.should be_a(AdamasV2::PinnedRequireCaptureRefusal)
      capture_after_change.as(AdamasV2::PinnedRequireCaptureRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::CaptureMismatch)
    ensure
      workspace.remove
    end
  end

  it "expands a relative wildcard in locked path order, independent of creation order" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      environment = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      consumer = File.join(workspace.pin_src_root, "sync", "mutex.cr")
      result = AdamasV2::PinnedCrystalRequireResolver.new(environment).resolve(
        PINNED_CRYSTAL_TARGET,
        "pin-src",
        consumer,
        "../lib_c/wasm32-wasi/c/netinet/*",
      )

      result.should be_a(AdamasV2::PinnedRequireExpansion)
      expansion = result.as(AdamasV2::PinnedRequireExpansion)
      selections = expansion.selections
      selections.map(&.canonical_path).should eq([
        File.join(workspace.pin_src_root, "lib_c", "wasm32-wasi", "c", "netinet", "in.cr"),
        File.join(workspace.pin_src_root, "lib_c", "wasm32-wasi", "c", "netinet", "tcp.cr"),
      ])
      selections.each_with_index do |selection, index|
        selection.origin_root_id.should eq("pin-src")
        selection.expansion_ordinal.should eq(index)
      end

      selections.clear
      expansion.selections.size.should eq(2)
    ensure
      workspace.remove
    end
  end

  it "expands locked direct and recursive Sanitize wildcards and distinguishes empty from absent" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      environment = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      resolver = AdamasV2::PinnedCrystalRequireResolver.new(environment)
      consumer = File.join(workspace.pin_lib_root, "sanitize", "src", "sanitize.cr")
      policy_dir = File.join(workspace.pin_lib_root, "sanitize", "src", "policy")

      direct = resolver.resolve(PINNED_CRYSTAL_TARGET, "pin-lib", consumer, "./policy/*")
      direct.should be_a(AdamasV2::PinnedRequireExpansion)
      direct_expansion = direct.as(AdamasV2::PinnedRequireExpansion)
      direct_expansion.selections.map(&.canonical_path).should eq([
        File.join(policy_dir, "html_sanitizer.cr"),
        File.join(policy_dir, "text.cr"),
        File.join(policy_dir, "whitelist.cr"),
      ])
      direct_expansion.selections.each_with_index do |selection, index|
        selection.origin_root_id.should eq("pin-lib")
        selection.expansion_ordinal.should eq(index)
      end

      recursive = resolver.resolve(PINNED_CRYSTAL_TARGET, "pin-lib", consumer, "./policy/**")
      recursive.should be_a(AdamasV2::PinnedRequireExpansion)
      recursive.as(AdamasV2::PinnedRequireExpansion).selections.map(&.canonical_path).should eq([
        File.join(policy_dir, "html_sanitizer.cr"),
        File.join(policy_dir, "text.cr"),
        File.join(policy_dir, "whitelist.cr"),
        File.join(policy_dir, "html_sanitizer", "safelist.cr"),
      ])

      empty = resolver.resolve(PINNED_CRYSTAL_TARGET, "pin-lib", consumer, "../scripts/*")
      empty.should be_a(AdamasV2::PinnedRequireExpansion)
      empty.as(AdamasV2::PinnedRequireExpansion).selections.empty?.should be_true

      absent = resolver.resolve(PINNED_CRYSTAL_TARGET, "pin-lib", consumer, "../missing/*")
      absent.should be_a(AdamasV2::PinnedRequireNotFound)
    ensure
      workspace.remove
    end
  end

  it "refuses a live unlisted source in a locked wildcard directory" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      environment = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      consumer = File.join(workspace.pin_lib_root, "sanitize", "src", "sanitize.cr")
      unlisted = File.join(workspace.pin_lib_root, "sanitize", "src", "policy", "unlisted.cr")
      File.write(unlisted, "1\n")

      result = AdamasV2::PinnedCrystalRequireResolver.new(environment).resolve(
        PINNED_CRYSTAL_TARGET,
        "pin-lib",
        consumer,
        "./policy/*",
      )
      result.should be_a(AdamasV2::PinnedRequireRefusal)
      result.as(AdamasV2::PinnedRequireRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::StaleProfile)
    ensure
      workspace.remove
    end
  end

  it "blocks a symlinked member of a locked wildcard directory" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      environment = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      policy_dir = File.join(workspace.pin_lib_root, "sanitize", "src", "policy")
      text_path = File.join(policy_dir, "text.cr")
      whitelist_path = File.join(policy_dir, "whitelist.cr")
      File.delete(text_path)
      File.symlink(whitelist_path, text_path)

      result = AdamasV2::PinnedCrystalRequireResolver.new(environment).resolve(
        PINNED_CRYSTAL_TARGET,
        "pin-lib",
        File.join(workspace.pin_lib_root, "sanitize", "src", "sanitize.cr"),
        "./policy/*",
      )
      result.should be_a(AdamasV2::PinnedRequireRefusal)
      result.as(AdamasV2::PinnedRequireRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::Blocked)
    ensure
      workspace.remove
    end
  end

  it "rejects wildcard syntax outside the supported terminal forms" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      environment = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      resolver = AdamasV2::PinnedCrystalRequireResolver.new(environment)
      consumer = File.join(workspace.pin_lib_root, "sanitize", "src", "sanitize.cr")

      {"./policy/*/safelist", "./policy/***"}.each do |literal|
        result = resolver.resolve(PINNED_CRYSTAL_TARGET, "pin-lib", consumer, literal)
        result.should be_a(AdamasV2::PinnedRequireRefusal)
        result.as(AdamasV2::PinnedRequireRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::UnsupportedRequire)
      end
    ensure
      workspace.remove
    end
  end

  it "revalidates expansion selections against their locked content digests" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      environment = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      consumer = File.join(workspace.pin_lib_root, "sanitize", "src", "sanitize.cr")
      resolver = AdamasV2::PinnedCrystalRequireResolver.new(environment)
      expanded = resolver.resolve(PINNED_CRYSTAL_TARGET, "pin-lib", consumer, "./policy/*")
        .as(AdamasV2::PinnedRequireExpansion)
      selection = expanded.selections.first
      captured = environment.capture(selection, 12_u64, 16_777_216_i64)
        .as(AdamasV2::PinnedRequireCaptureSuccess).captured

      original = File.read(selection.canonical_path)
      changed = "X" + original.byte_slice(1, original.bytesize - 1)
      File.write(selection.canonical_path, changed)

      revalidated = environment.revalidate(selection, captured, 16_777_216_i64)
      revalidated.should be_a(AdamasV2::PinnedRequireRevalidationRefusal)
      revalidated.as(AdamasV2::PinnedRequireRevalidationRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::CaptureMismatch)

      recaptured = environment.capture(selection, 13_u64, 16_777_216_i64)
      recaptured.should be_a(AdamasV2::PinnedRequireCaptureRefusal)
      recaptured.as(AdamasV2::PinnedRequireCaptureRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::CaptureMismatch)
    ensure
      workspace.remove
    end
  end

  it "refuses a newly present earlier pin-lib target root instead of retaining stale root order" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      environment = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      target_root = File.join(workspace.pin_lib_root, "lib_c", "aarch64-darwin")
      FileUtils.mkdir_p(target_root)

      result = environment.resolve(PINNED_CRYSTAL_TARGET, nil, "project/main.cr", "sync/mutex")
      result.should be_a(AdamasV2::PinnedRequireRefusal)
      result.as(AdamasV2::PinnedRequireRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::StaleProfile)
    ensure
      workspace.remove
    end
  end

  it "refuses a live pin-lib candidate shadow that was absent in the locked inventory" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      environment = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      shadow = File.join(workspace.pin_lib_root, "sync", "mutex.cr")
      FileUtils.mkdir_p(File.dirname(shadow))
      File.write(shadow, "shadow\n")

      result = environment.resolve(PINNED_CRYSTAL_TARGET, nil, "project/main.cr", "sync/mutex")
      result.should be_a(AdamasV2::PinnedRequireRefusal)
      result.as(AdamasV2::PinnedRequireRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::StaleProfile)
    ensure
      workspace.remove
    end
  end

  it "rejects symlink root aliases and never issues a profile from a caller-selected root alias" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      alias_root = File.join(workspace.root, "pin-src-alias")
      File.symlink(workspace.pin_src_root, alias_root)
      result = AdamasV2::PinnedCrystalSourceEnvironment.load(
        workspace.authority_path,
        PINNED_CRYSTAL_TARGET,
        alias_root,
        workspace.pin_lib_root,
      )
      result.should be_a(AdamasV2::PinnedProfileRefusal)
      result.as(AdamasV2::PinnedProfileRefusal).code.should eq(AdamasV2::PinnedProfileRefusalCode::InvalidRoot)
    ensure
      workspace.remove
    end
  end

  it "returns a typed target refusal instead of issuing a profile for a different target" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      result = workspace.load_profile("aarch64-apple-darwin")
      result.should be_a(AdamasV2::PinnedProfileRefusal)
      result.as(AdamasV2::PinnedProfileRefusal).code.should eq(AdamasV2::PinnedProfileRefusalCode::TargetMismatch)
    ensure
      workspace.remove
    end
  end

  it "refuses changed authority bytes before issuing a lock-bound profile" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      File.write(workspace.authority_path, File.read(workspace.authority_path) + " ")
      result = workspace.load_profile
      result.should be_a(AdamasV2::PinnedProfileRefusal)
      result.as(AdamasV2::PinnedProfileRefusal).code.should eq(AdamasV2::PinnedProfileRefusalCode::AuthorityBindingMismatch)
    ensure
      workspace.remove
    end
  end

  it "rejects forged selection and capture metadata for same-size post-lock source bytes" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      environment = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      resolved = environment.resolve(PINNED_CRYSTAL_TARGET, nil, "project/main.cr", "sync/mutex")
      selection = resolved.as(AdamasV2::PinnedRequireSelected)
      capture_result = environment.capture(selection, 9_u64, 16_777_216_i64)
      captured = capture_result.as(AdamasV2::PinnedRequireCaptureSuccess).captured

      original = File.read(selection.canonical_path)
      changed = "X" + original.byte_slice(1, original.bytesize - 1)
      File.write(selection.canonical_path, changed)
      forged_revision = AdamasV2::SourceRevision.capture(captured.key, changed.to_slice)
      forged_captured = AdamasV2::CapturedUnit.new(
        captured.canonical_absolute_path,
        forged_revision,
        captured.discovery_ordinal,
      )
      forged_selection = AdamasV2::PinnedRequireSelected.new(
        selection.canonical_path,
        selection.origin_root_id,
        selection.resolution_root_id,
        selection.target,
        selection.search_root_id,
        selection.expansion_ordinal,
        forged_captured.byte_count,
        forged_captured.content_sha256,
      )

      result = environment.revalidate(forged_selection, forged_captured, 16_777_216_i64)
      result.should be_a(AdamasV2::PinnedRequireRevalidationRefusal)
      result.as(AdamasV2::PinnedRequireRevalidationRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::InvalidProfile)
    ensure
      workspace.remove
    end
  end

  it "blocks a symlink candidate shadow rather than following it or falling through" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      environment = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      shadow_dir = File.join(workspace.pin_lib_root, "sync")
      Dir.mkdir(shadow_dir)
      File.symlink(File.join(workspace.pin_src_root, "sync", "mutex.cr"), File.join(shadow_dir, "mutex.cr"))

      result = environment.resolve(PINNED_CRYSTAL_TARGET, nil, "project/main.cr", "sync/mutex")
      result.should be_a(AdamasV2::PinnedRequireRefusal)
      result.as(AdamasV2::PinnedRequireRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::Blocked)
    ensure
      workspace.remove
    end
  end

  it "blocks a non-directory candidate ancestor instead of using a later pinned root" do
    workspace = PinnedCrystalSourceWorkspace.new
    begin
      environment = workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
      File.write(File.join(workspace.pin_lib_root, "sync"), "blocked ancestor\n")

      result = environment.resolve(PINNED_CRYSTAL_TARGET, nil, "project/main.cr", "sync/mutex")
      result.should be_a(AdamasV2::PinnedRequireRefusal)
      result.as(AdamasV2::PinnedRequireRefusal).code.should eq(AdamasV2::PinnedRequireRefusalCode::Blocked)
    ensure
      workspace.remove
    end
  end

  it "defensively copies an optional origin on a not-found result" do
    origin = String.new("pin-src".to_slice)
    missing = AdamasV2::PinnedRequireNotFound.new("missing", origin, PINNED_CRYSTAL_TARGET)
    origin.to_unsafe[0] = 'X'.ord.to_u8
    missing.origin_root_id.should eq("pin-src")
    exposed = missing.origin_root_id.not_nil!
    exposed.to_unsafe[0] = 'Y'.ord.to_u8
    missing.origin_root_id.should eq("pin-src")
  end
end

describe AdamasV2::PinnedCrystalProfile::AuthorityDecoder do
  it "rejects duplicate decoded object keys before a usable environment can be issued" do
    raw = File.read(PINNED_CRYSTAL_AUTHORITY)
    duplicated = raw.sub("{", "{\"schema\":\"adamas-v2-pinned-source-authority/v1\",")
    decoded = AdamasV2::PinnedCrystalProfile::AuthorityDecoder.decode(duplicated.to_slice)
    decoded.should be_a(AdamasV2::PinnedProfileRefusal)
    decoded.as(AdamasV2::PinnedProfileRefusal).code.should eq(AdamasV2::PinnedProfileRefusalCode::DuplicateAuthorityKey)
  end
end
