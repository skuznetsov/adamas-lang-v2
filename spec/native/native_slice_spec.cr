require "spec"
require "digest/sha256"
require "file_utils"
require "json"
require "../../src/adamas_v2"

private NATIVE_MANIFEST = File.expand_path("../../tools/native/toolchain-manifest.json", __DIR__)
private NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("native-spec", "mem://native-slice/#{label}", "root"),
    source.to_slice
  )
end

private def native_output(label : String) : String
  "/private/tmp/adamas-native-#{Process.pid}-#{label}"
end

private def assert_harness_outcome(source : String, label : String, mode : String, expected : String) : Nil
  output = native_output(label)
  FileUtils.rm_rf(output)
  revision = native_revision(source, label)
  result = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST).compile(revision, output, NATIVE_TARGET, mode, true)
  unless result.success?
    raise "native compile failed for #{label}: #{result.diagnostic.try(&.message)}"
  end
  result.diagnostic.should be_nil
  File.basename(result.executable_path.not_nil!).should eq("program")
  {"module.ll", "module.bc", "module.opt.bc", "module.o", "program"}.each do |name|
    File.file?(File.join(output, name)).should be_true
  end
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq(expected)
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(output) if output
end

private def assert_product_outcome(source : String, label : String, mode : String = "debug") : Nil
  output = native_output(label)
  FileUtils.rm_rf(output)
  revision = native_revision(source, label)
  result = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST).compile(revision, output, NATIVE_TARGET, mode, false)
  unless result.success?
    raise "native product compile failed for #{label}: #{result.diagnostic.try(&.message)}"
  end
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq("")
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(output) if output
end

describe AdamasV2::NativeSliceCompiler do
  it "preserves no-value and full-width Int32 outcomes in debug and optimized release" do
    cases = {
      {"empty", "", "NO_VALUE\n"},
      {"trivia", "# only trivia\n;", "NO_VALUE\n"},
      {"zero", "0", "VALUE 0\n"},
      {"precedence", "1 + 2 * 3", "VALUE 7\n"},
      {"reassign", "a = 40; a = a + 2; a * 1", "VALUE 42\n"},
      {"maximum", "2147483647", "VALUE 2147483647\n"},
      {"square", "46340 * 46340", "VALUE 2147395600\n"},
    }
    {"debug", "release"}.each do |mode|
      cases.each do |label, source, expected|
        assert_harness_outcome(source, "#{label}-#{mode}", mode, expected)
      end
    end
  end

  it "reports checked overflow before later or enclosing computations in both modes" do
    cases = {
      {"add-overflow", "2147483647 + 1"},
      {"multiply-overflow", "50000 * 50000"},
      {"add-overflow-then-zero", "2147483647 + 1; 0"},
      {"multiply-overflow-then-zero", "50000 * 50000; 0"},
      {"nested-overflow", "0 * (2147483647 + 1)"},
    }
    {"debug", "release"}.each do |mode|
      cases.each do |label, source|
        assert_harness_outcome(source, "#{label}-#{mode}", mode, "OVERFLOW\n")
      end
    end
  end

  it "keeps successful product programs silent and makes product overflow fail nonzero" do
    assert_product_outcome("", "product-empty")
    assert_product_outcome("# only trivia\n;", "product-trivia")
    assert_product_outcome("1 + 2 * 3", "product-value")

    output = native_output("product-overflow")
    FileUtils.rm_rf(output)
    result = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST).compile(
      native_revision("2147483647 + 1; 0", "product-overflow"),
      output,
      NATIVE_TARGET,
      "debug",
      false
    )
    result.success?.should be_true
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
    status.success?.should be_false
    stdout.to_s.should eq("")
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "rejects unresolved names without publishing any output" do
    output = native_output("unresolved")
    FileUtils.rm_rf(output)
    result = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST).compile(
      native_revision("missing", "unresolved"), output, NATIVE_TARGET, "debug", true
    )
    result.success?.should be_false
    result.diagnostic.not_nil!.code.unresolved_implicit_call?.should be_true
    File.exists?(output).should be_false
    Dir.glob("/private/tmp/.#{File.basename(output)}.adamas-native-#{Process.pid}-*").should be_empty
  ensure
    FileUtils.rm_rf(output) if output
  end

  it "preserves every pre-existing output entry, including a dangling symlink" do
    compiler = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST)
    source = native_revision("1", "existing-output")

    directory = native_output("existing-directory")
    FileUtils.rm_rf(directory)
    Dir.mkdir(directory)
    sentinel = File.join(directory, "sentinel")
    File.write(sentinel, "preserve me")
    result = compiler.compile(source, directory, NATIVE_TARGET, "debug", true)
    result.success?.should be_false
    result.diagnostic.not_nil!.code.output_exists?.should be_true
    File.read(sentinel).should eq("preserve me")

    file = native_output("existing-file")
    FileUtils.rm_rf(file)
    File.write(file, "keep file")
    file_result = compiler.compile(source, file, NATIVE_TARGET, "debug", true)
    file_result.success?.should be_false
    file_result.diagnostic.not_nil!.code.output_exists?.should be_true
    File.read(file).should eq("keep file")

    symlink = native_output("dangling-symlink")
    FileUtils.rm_rf(symlink)
    File.symlink("missing-target", symlink)
    link_result = compiler.compile(source, symlink, NATIVE_TARGET, "debug", true)
    link_result.success?.should be_false
    link_result.diagnostic.not_nil!.code.output_exists?.should be_true
    File.symlink?(symlink).should be_true
  ensure
    FileUtils.rm_rf(directory) if directory
    FileUtils.rm_rf(file) if file
    FileUtils.rm_rf(symlink) if symlink
  end

  it "rejects target and manifest drift before creating output" do
    compiler = AdamasV2::NativeSliceCompiler.new(NATIVE_MANIFEST)
    source = native_revision("1", "target-and-manifest-drift")
    wrong_target_output = native_output("wrong-target")
    FileUtils.rm_rf(wrong_target_output)
    target_result = compiler.compile(source, wrong_target_output, "x86_64-apple-darwin25.6.0", "debug", true)
    target_result.success?.should be_false
    target_result.diagnostic.not_nil!.code.target_mismatch?.should be_true
    File.exists?(wrong_target_output).should be_false

    root = "/private/tmp/adamas-native-manifest-drift-#{Process.pid}"
    FileUtils.rm_rf(root)
    manifest_dir = File.join(root, "tools", "native")
    oracle_dir = File.join(root, "tools", "oracle")
    FileUtils.mkdir_p(manifest_dir)
    FileUtils.mkdir_p(oracle_dir)
    File.copy(File.expand_path("../../tools/oracle/oracle-manifest.json", __DIR__), File.join(oracle_dir, "oracle-manifest.json"))
    test_manifest = File.join(manifest_dir, "toolchain-manifest.json")

    drifted_toolchain = JSON.parse(File.read(NATIVE_MANIFEST))
    drifted_toolchain["tools"]["opt"].as_h["sha256"] = JSON::Any.new("0" * 64)
    File.write(test_manifest, drifted_toolchain.to_json)
    drift_output = File.join(root, "tool-hash-output")
    drift_result = AdamasV2::NativeSliceCompiler.new(test_manifest).compile(source, drift_output, NATIVE_TARGET, "debug", true)
    drift_result.success?.should be_false
    drift_result.diagnostic.not_nil!.code.toolchain_mismatch?.should be_true
    drift_result.diagnostic.not_nil!.message.should contain("hash differs")
    File.exists?(drift_output).should be_false

    inconsistent_macho = JSON.parse(File.read(NATIVE_MANIFEST))
    inconsistent_macho["mach_o"].as_h["minimum_version"] = JSON::Any.new("26.1")
    File.write(test_manifest, inconsistent_macho.to_json)
    macho_output = File.join(root, "macho-expectation-output")
    macho_result = AdamasV2::NativeSliceCompiler.new(test_manifest).compile(source, macho_output, NATIVE_TARGET, "debug", true)
    macho_result.success?.should be_false
    macho_result.diagnostic.not_nil!.code.toolchain_mismatch?.should be_true
    macho_result.diagnostic.not_nil!.message.should contain("Mach-O expectations")
    File.exists?(macho_output).should be_false
    Dir.glob(File.join(root, ".*.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(wrong_target_output) if wrong_target_output
    FileUtils.rm_rf(root) if root
  end

  it "cleans its private stage after a late manifested linker failure" do
    root = "/private/tmp/adamas-native-fail-#{Process.pid}"
    FileUtils.rm_rf(root)
    manifest_dir = File.join(root, "tools", "native")
    oracle_dir = File.join(root, "tools", "oracle")
    FileUtils.mkdir_p(manifest_dir)
    FileUtils.mkdir_p(oracle_dir)
    original = JSON.parse(File.read(NATIVE_MANIFEST))
    File.copy(File.expand_path("../../tools/oracle/oracle-manifest.json", __DIR__), File.join(oracle_dir, "oracle-manifest.json"))

    failing_clang = File.join(root, "clang-fails-after-version")
    File.write(failing_clang, "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo 'Homebrew clang version 22.1.8'; exit 0; fi\necho 'injected late link failure' >&2\nexit 78\n")
    File.chmod(failing_clang, 0o755)
    clang_tool = original["tools"]["clang"].as_h
    clang_tool["path"] = JSON::Any.new(failing_clang)
    clang_tool["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(File.read(failing_clang)))
    test_manifest = File.join(manifest_dir, "toolchain-manifest.json")
    File.write(test_manifest, original.to_json)

    output = File.join(root, "fresh-output")
    result = AdamasV2::NativeSliceCompiler.new(test_manifest).compile(
      native_revision("1 + 2", "late-link-failure"), output, NATIVE_TARGET, "debug", true
    )
    result.success?.should be_false
    result.diagnostic.not_nil!.code.backend_failure?.should be_true
    result.diagnostic.not_nil!.message.should contain("injected late link failure")
    File.exists?(output).should be_false
    Dir.glob(File.join(root, ".fresh-output.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "rejects foreign scalar handles and source-spelling mismatches before indexing or publication" do
    revision = native_revision("1", "scalar-validation")
    owner = AdamasV2::ArenaId.create(revision, "test")
    foreign_owner = AdamasV2::ArenaId.create(revision, "test")
    root_ref = AdamasV2::NodeRef.new(owner, 1_i64)
    literal_ref = AdamasV2::NodeRef.new(owner, 0_i64)
    literal = AdamasV2::ScalarNode.new(
      literal_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      1_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef
    )

    foreign_ref = AdamasV2::NodeRef.new(foreign_owner, 0_i64)
    foreign_root = AdamasV2::ScalarNode.new(
      root_ref,
      AdamasV2::ScalarNodeKind::Sequence,
      AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64),
      nil,
      nil,
      nil,
      [foreign_ref]
    )
    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
      AdamasV2::ScalarTree.new(revision, owner, root_ref, 0_i32, [literal, foreign_root])
    end

    mismatch_revision = native_revision("2", "scalar-spelling-mismatch")
    mismatch_owner = AdamasV2::ArenaId.create(mismatch_revision, "test")
    mismatch_leaf_ref = AdamasV2::NodeRef.new(mismatch_owner, 0_i64)
    mismatch_root_ref = AdamasV2::NodeRef.new(mismatch_owner, 1_i64)
    mismatched_literal = AdamasV2::ScalarNode.new(
      mismatch_leaf_ref,
      AdamasV2::ScalarNodeKind::Int32Literal,
      AdamasV2::SourceSpan.new(mismatch_revision, 0_i64, 1_i64),
      1_i32,
      nil,
      nil,
      [] of AdamasV2::NodeRef
    )
    mismatch_root = AdamasV2::ScalarNode.new(
      mismatch_root_ref,
      AdamasV2::ScalarNodeKind::Sequence,
      AdamasV2::SourceSpan.new(mismatch_revision, 0_i64, 1_i64),
      nil,
      nil,
      nil,
      [mismatch_leaf_ref]
    )
    expect_raises(ArgumentError) do
      AdamasV2::ScalarTree.new(mismatch_revision, mismatch_owner, mismatch_root_ref, 0_i32, [mismatched_literal, mismatch_root])
    end
  end
end
