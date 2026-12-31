require "spec"
require "json"
require "../../src/adamas_v2"
require "../../src/adamas_v2/cli/compile_command"

private def product_cli_test_snapshot(label : String, source : String = "def answer() : Int32\n  42\nend\n") : AdamasV2::ParsedSourceSnapshot
  key = AdamasV2::SourceUnitKey.new(
    "product-cli-spec-#{label}",
    "mem://product-cli/#{label}/main.cr",
    "product-cli-root-#{label}"
  )
  revision = AdamasV2::SourceRevision.capture(key, source.to_slice)
  parse = AdamasV2::Parser.new(revision, AdamasV2::ParseBudget.new(128, 20_000, 256)).parse
  parse.status.should eq(AdamasV2::ParseStatus::Complete), parse.issue.try(&.message)
  captured = AdamasV2::CapturedUnit.new("/virtual/product-cli/#{label}/main.cr", revision, 0_u64)
  units = {} of AdamasV2::SourceUnitKey => AdamasV2::CapturedUnit
  units[key] = captured
  parses = {} of AdamasV2::SourceUnitKey => AdamasV2::ParseResult
  parses[key] = parse
  sources = AdamasV2::ProjectSourceSnapshot.new(
    key,
    units,
    ([] of AdamasV2::LocalRequireEdge),
    AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
    AdamasV2::SourceCaptureStatus::Stable
  )
  AdamasV2::ParsedSourceSnapshot.new(
    sources,
    parses,
    ([] of AdamasV2::CompileDiagnostic),
    AdamasV2::CompileReadiness::ReadyForSemanticPhase
  )
end

private def split_await_command(checked = false, calls = [] of String)
  code = "def answer() : Int32\n  await reply()\n  await reply()\nend\n"
  AdamasV2::CompileCommand.new(compile: ->(options : AdamasV2::CompileCommandOptions) {
    calls << options.source
    snapshot = product_cli_test_snapshot(options.source, options.source == "edited" ? code.sub("  await", "   await") : code)
    path = snapshot.sources.units[snapshot.sources.root].canonical_absolute_path
    shift = options.source == "edited" ? 1_i64 : 0_i64
    first = AdamasV2::SchedulerLocation.new(path, 2, 3 + shift.to_i, 23_i64 + shift, 36_i64 + shift)
    second = AdamasV2::SchedulerLocation.new(path, 3, 3, 39_i64 + shift, 52_i64 + shift)
    declaration = AdamasV2::SchedulerLocation.new(path, 1, 1, 0_i64, 3_i64) if checked
    row = AdamasV2::SchedulerAwaitExplanation.new(first, "reply", declaration, "retained", "test",
      "Int32", 1, nil, 0, 1, nil)
    rows = [row, row.copy_with(decision: "serial"), row.copy_with(location: second)]
    case options.source
    when "moved"
      rows = [row.copy_with(instances: 2), row.copy_with(location: second, decision: "serial")]
    when "weaker"
      rows[1] = rows[1].copy_with(decision: "private")
    when "extra"
      rows[0] = row.copy_with(instances: 2)
    when "rebound"
      rows[1] = rows[1].copy_with(declaration: first.copy_with(path: "/virtual/other.adm"))
    when "more"
      rows[1] = rows[1].copy_with(instances: 2)
    when "merged"
      rows = [row.copy_with(instances: 2), row.copy_with(location: second, instances: 2)]
    end
    explanation = AdamasV2::SchedulerExplanation.new("answer", rows,
      AdamasV2::SchedulerMemoryLayout.new(64, 32, 1, 2, 0), 0, nil, 1, checked, false, [] of String, AdamasV2::SchedulerHeapExplanation.empty)
    AdamasV2::ProductCompileResult.new(snapshot, AdamasV2::NativeCompileResult.new(nil, nil, explanation: explanation))
  })
end

private class ProductCliCallbackProbe
  getter calls : Int32
  getter last_options : AdamasV2::CompileCommandOptions?

  @response : AdamasV2::ProductCompileResult

  def initialize(@response : AdamasV2::ProductCompileResult)
    @calls = 0
    @last_options = nil
  end

  def invoke(options : AdamasV2::CompileCommandOptions) : AdamasV2::ProductCompileResult
    @calls += 1
    @last_options = options
    @response
  end
end

private class ProductCliProjectRootFailureProbe
  def invoke(options : AdamasV2::CompileCommandOptions) : AdamasV2::ProductCompileResult
    raise AdamasV2::ProjectRootUnavailable.new("project root is missing or is not a directory")
  end
end

private def product_cli_valid_arguments : Array(String)
  [
    "--project-root", "/private/tmp/product-project",
    "--source", "main.cr",
    "--output-dir", "/private/tmp/product-output",
    "--toolchain-manifest", "/private/tmp/product-toolchain.json",
    "--target", "aarch64-apple-darwin25.6.0",
  ]
end

private def product_cli_command(probe : ProductCliCallbackProbe) : AdamasV2::CompileCommand
  AdamasV2::CompileCommand.new(
    compile: ->(options : AdamasV2::CompileCommandOptions) { probe.invoke(options) }
  )
end

private def product_cli_root_failure_command : AdamasV2::CompileCommand
  probe = ProductCliProjectRootFailureProbe.new
  AdamasV2::CompileCommand.new(
    compile: ->(options : AdamasV2::CompileCommandOptions) { probe.invoke(options) }
  )
end

describe AdamasV2::CompileCommand do
  it "forwards validated options and serializes a compiled result as one JSON line" do
    snapshot = product_cli_test_snapshot("compiled")
    executable = "/private/tmp/product-output/program"
    probe = ProductCliCallbackProbe.new(AdamasV2::ProductCompileResult.new(
      snapshot,
      AdamasV2::NativeCompileResult.new(executable, nil)
    ))
    stdout = IO::Memory.new
    stderr = IO::Memory.new

    exit_code = product_cli_command(probe).run(
      product_cli_valid_arguments + ["--mode", "release"],
      stdout,
      stderr
    )

    exit_code.should eq(0)
    stderr.to_s.should eq("")
    stdout.to_s.lines.size.should eq(1)
    response = JSON.parse(stdout.to_s)
    response["schema_version"].as_i.should eq(1)
    response["status"].as_s.should eq("compiled")
    response["executable_path"].as_s.should eq(executable)
    response.as_h.keys.sort.should eq(["diagnostics", "executable_path", "schema_version", "status"])
    response["diagnostics"].as_a.should be_empty

    options = probe.last_options.not_nil!
    options.project_root.should eq("/private/tmp/product-project")
    options.source.should eq("main.cr")
    options.output_directory.should eq("/private/tmp/product-output")
    options.toolchain_manifest.should eq("/private/tmp/product-toolchain.json")
    options.target.should eq("aarch64-apple-darwin25.6.0")
    options.mode.should eq("release")
    options.pinned_profile.should be_nil
    options.experimental_adamas.should be_false
    options.scheduler_replay.should be_false
    options.scheduler_profile.should be_false
    probe.calls.should eq(1)
  end

  it "reports a library object and header together in a successful compile response" do
    snapshot = product_cli_test_snapshot("exported")
    object_path = "/private/tmp/product-output/scalar_export.o"
    header_path = "/private/tmp/product-output/scalar_export.h"
    probe = ProductCliCallbackProbe.new(AdamasV2::ProductCompileResult.new(
      snapshot,
      AdamasV2::NativeCompileResult.new(nil, nil, export_paths: {object_path: object_path, header_path: header_path})
    ))
    stdout = IO::Memory.new
    stderr = IO::Memory.new

    product_cli_command(probe).run(product_cli_valid_arguments, stdout, stderr).should eq(0)
    stderr.to_s.should eq("")
    response = JSON.parse(stdout.to_s)
    response["schema_version"].as_i.should eq(1)
    response["status"].as_s.should eq("compiled")
    response["executable_path"].raw.should be_nil
    response["object_path"].as_s.should eq(object_path)
    response["header_path"].as_s.should eq(header_path)
    response["diagnostics"].as_a.should be_empty
  end

  it "accepts the experimental switch alongside a complete pinned-profile path tuple" do
    snapshot = product_cli_test_snapshot("pinned-profile-options")
    probe = ProductCliCallbackProbe.new(AdamasV2::ProductCompileResult.new(
      snapshot,
      AdamasV2::NativeCompileResult.new("/private/tmp/product-output/program", nil)
    ))
    profile_arguments = [
      "--pinned-crystal-authority", "/private/tmp/source-authority-v1.json",
      "--pinned-crystal-src-root", "/private/tmp/crystal/src",
      "--pinned-crystal-lib-root", "/private/tmp/crystal/lib",
    ]
    stdout = IO::Memory.new
    stderr = IO::Memory.new

    exit_code = product_cli_command(probe).run(
      ["--experimental-adamas"] + product_cli_valid_arguments + profile_arguments,
      stdout,
      stderr
    )

    exit_code.should eq(0)
    stderr.to_s.should eq("")
    JSON.parse(stdout.to_s)["status"].as_s.should eq("compiled")
    options = probe.last_options.not_nil!
    options.experimental_adamas.should be_true
    options.scheduler_replay.should be_false
    options.scheduler_profile.should be_false
    profile = options.pinned_profile.not_nil!
    profile.authority_path.should eq("/private/tmp/source-authority-v1.json")
    profile.pin_src_root.should eq("/private/tmp/crystal/src")
    profile.pin_lib_root.should eq("/private/tmp/crystal/lib")
    probe.calls.should eq(1)
  end

  it "accepts an option-looking source path when explicitly relative" do
    snapshot = product_cli_test_snapshot("option-looking-source")
    probe = ProductCliCallbackProbe.new(AdamasV2::ProductCompileResult.new(
      snapshot,
      AdamasV2::NativeCompileResult.new("/private/tmp/product-output/program", nil)
    ))
    arguments = product_cli_valid_arguments
    arguments[3] = "./--help"
    stdout = IO::Memory.new
    stderr = IO::Memory.new

    exit_code = product_cli_command(probe).run(arguments, stdout, stderr)

    exit_code.should eq(0)
    stderr.to_s.should eq("")
    JSON.parse(stdout.to_s)["status"].as_s.should eq("compiled")
    probe.last_options.not_nil!.source.should eq("./--help")
    probe.calls.should eq(1)
  end

  it "rejects malformed arguments before invoking the compile callback" do
    snapshot = product_cli_test_snapshot("usage")
    probe = ProductCliCallbackProbe.new(AdamasV2::ProductCompileResult.new(
      snapshot,
      AdamasV2::NativeCompileResult.new("/private/tmp/product-output/program", nil)
    ))
    command = product_cli_command(probe)
    valid = product_cli_valid_arguments
    duplicate = valid + ["--source", "other.cr"]
    invalid_mode = valid + ["--mode", "profile"]
    source_help_value = valid.dup
    source_help_value[3] = "--help"
    source_mode_value = valid.dup
    source_mode_value[3] = "--mode"
    missing = valid[0...-2]
    profile_flags = [
      "--pinned-crystal-authority", "/private/tmp/source-authority-v1.json",
      "--pinned-crystal-src-root", "/private/tmp/crystal/src",
      "--pinned-crystal-lib-root", "/private/tmp/crystal/lib",
    ]
    partial_profile_tuples = [
      [profile_flags[0], profile_flags[1]],
      [profile_flags[2], profile_flags[3]],
      [profile_flags[4], profile_flags[5]],
      profile_flags[0..3],
      [profile_flags[0], profile_flags[1], profile_flags[4], profile_flags[5]],
      [profile_flags[2], profile_flags[3], profile_flags[4], profile_flags[5]],
    ]
    profile_options = [
      "--pinned-crystal-authority",
      "--pinned-crystal-src-root",
      "--pinned-crystal-lib-root",
    ]
    complete_profile_arguments = valid + profile_flags
    malformed_profile_values = [] of Array(String)
    profile_options.each_with_index do |option, option_index|
      value_index = valid.size + option_index * 2 + 1
      ["", "bad\0path", "--pinned-crystal-authority"].each do |value|
        arguments = complete_profile_arguments.dup
        arguments[value_index] = value
        malformed_profile_values << arguments
      end
      malformed_profile_values << complete_profile_arguments + [option, "duplicate"]
    end
    malformed_profile_values << valid + profile_flags[0...-1]
    cases = [
      ["--unknown"],
      ["positional.cr"],
      valid + ["--experimental-adamas", "--experimental-adamas"],
      valid + ["--scheduler-replay"],
      valid + ["--experimental-adamas", "--scheduler-replay", "--scheduler-replay"],
      valid + ["--scheduler-profile"],
      valid + ["--experimental-adamas", "--scheduler-profile", "--scheduler-profile"],
      valid + ["--experimental-adamas", "--scheduler-replay", "--scheduler-profile"],
      valid + ["--experimental-adamas", "--scheduler-profile", "--scheduler-replay"],
      valid + ["--experimental-adamas", "true"],
      duplicate,
      invalid_mode,
      source_help_value,
      source_mode_value,
      missing,
      ["--source"],
      ["--source", ""],
      ["--source", "bad\0path.cr"],
      ["--help", "main.cr"],
      ["--help", "--source"],
    ] + partial_profile_tuples.map { |tuple| valid + tuple } + malformed_profile_values

    cases.each do |arguments|
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      command.run(arguments, stdout, stderr).should eq(2), "accepted arguments: #{arguments.inspect}"
      stderr.to_s.should eq("")
      stdout.to_s.lines.size.should eq(1)
      response = JSON.parse(stdout.to_s)
      response["schema_version"].as_i.should eq(1)
      response["status"].as_s.should eq("usage_error")
      response["diagnostics"].as_a.first["code"].as_s.should eq("InvalidArguments")
    end
    probe.calls.should eq(0)
  end

  it "accepts scheduler replay only with the experimental Adamas profile" do
    snapshot = product_cli_test_snapshot("scheduler-replay")
    probe = ProductCliCallbackProbe.new(AdamasV2::ProductCompileResult.new(
      snapshot,
      AdamasV2::NativeCompileResult.new("/private/tmp/product-output/program", nil)
    ))
    stdout = IO::Memory.new
    stderr = IO::Memory.new

    exit_code = product_cli_command(probe).run(
      product_cli_valid_arguments + ["--experimental-adamas", "--scheduler-replay"],
      stdout,
      stderr
    )

    exit_code.should eq(0)
    stderr.to_s.should eq("")
    JSON.parse(stdout.to_s)["status"].as_s.should eq("compiled")
    options = probe.last_options.not_nil!
    options.experimental_adamas.should be_true
    options.scheduler_replay.should be_true
    options.scheduler_profile.should be_false
    probe.calls.should eq(1)
  end

  it "accepts scheduler profiling only with the experimental Adamas profile" do
    snapshot = product_cli_test_snapshot("scheduler-profile")
    probe = ProductCliCallbackProbe.new(AdamasV2::ProductCompileResult.new(
      snapshot,
      AdamasV2::NativeCompileResult.new("/private/tmp/product-output/program", nil)
    ))
    stdout = IO::Memory.new
    stderr = IO::Memory.new

    exit_code = product_cli_command(probe).run(
      product_cli_valid_arguments + ["--experimental-adamas", "--scheduler-profile"],
      stdout,
      stderr
    )

    exit_code.should eq(0)
    stderr.to_s.should eq("")
    JSON.parse(stdout.to_s)["status"].as_s.should eq("compiled")
    options = probe.last_options.not_nil!
    options.experimental_adamas.should be_true
    options.scheduler_replay.should be_false
    options.scheduler_profile.should be_true
    probe.calls.should eq(1)
  end

  it "prints standalone help without invoking compilation or emitting JSON" do
    snapshot = product_cli_test_snapshot("help")
    probe = ProductCliCallbackProbe.new(AdamasV2::ProductCompileResult.new(
      snapshot,
      AdamasV2::NativeCompileResult.new("/private/tmp/product-output/program", nil)
    ))
    stdout = IO::Memory.new
    stderr = IO::Memory.new

    exit_code = product_cli_command(probe).run(["--help"], stdout, stderr)

    exit_code.should eq(0)
    stdout.to_s.should contain("--project-root")
    stdout.to_s.should contain("--scheduler-replay")
    stdout.to_s.should contain("--scheduler-profile")
    stdout.to_s.starts_with?("{").should be_false
    stderr.to_s.should eq("")
    probe.calls.should eq(0)
  end

  it "serializes a typed project-root construction failure without inventing a source location" do
    stdout = IO::Memory.new
    stderr = IO::Memory.new

    exit_code = product_cli_root_failure_command.run(product_cli_valid_arguments, stdout, stderr)

    exit_code.should eq(1)
    stderr.to_s.should eq("")
    stdout.to_s.lines.size.should eq(1)
    response = JSON.parse(stdout.to_s)
    response["schema_version"].as_i.should eq(1)
    response["status"].as_s.should eq("refused")
    response["executable_path"].as_nil.should be_nil
    diagnostic = response["diagnostics"].as_a.first
    diagnostic["phase"].as_s.should eq("invocation")
    diagnostic["code"].as_s.should eq("ProjectRootUnavailable")
    diagnostic["location"].as_nil.should be_nil
  end

  it "serializes native codes and only maps ranges to their owning captured revision" do
    snapshot = product_cli_test_snapshot("diagnostics")
    captured = snapshot.sources.units.values.first
    owned_span = AdamasV2::SourceSpan.new(captured.revision, 0_i64, 3_i64)
    refusal = AdamasV2::ProductCompileResult.new(
      snapshot,
      AdamasV2::NativeCompileResult.new(nil, AdamasV2::NativeDiagnostic.new(
        AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
        "construct is outside the native subset",
        owned_span
      ))
    )
    probe = ProductCliCallbackProbe.new(refusal)
    stdout = IO::Memory.new
    stderr = IO::Memory.new

    exit_code = product_cli_command(probe).run(product_cli_valid_arguments, stdout, stderr)

    exit_code.should eq(1)
    stderr.to_s.should eq("")
    stdout.to_s.lines.size.should eq(1)
    response = JSON.parse(stdout.to_s)
    response["schema_version"].as_i.should eq(1)
    response["status"].as_s.should eq("refused")
    response["executable_path"].as_nil.should be_nil
    diagnostic = response["diagnostics"].as_a.first
    diagnostic["code"].as_s.should eq("UnsupportedSyntax")
    diagnostic["message"].as_s.should eq("construct is outside the native subset")
    diagnostic["location"]["path"].as_s.should eq(captured.canonical_absolute_path)
    diagnostic["location"]["start_byte"].as_i.should eq(0)
    diagnostic["location"]["end_byte"].as_i.should eq(3)
    probe.calls.should eq(1)

    foreign_key = AdamasV2::SourceUnitKey.new("foreign", "mem://foreign/main.cr", "foreign")
    foreign_revision = AdamasV2::SourceRevision.capture(foreign_key, "foreign".to_slice)
    foreign_span = AdamasV2::SourceSpan.new(foreign_revision, 0_i64, 2_i64)
    foreign_result = AdamasV2::ProductCompileResult.new(
      snapshot,
      AdamasV2::NativeCompileResult.new(nil, AdamasV2::NativeDiagnostic.new(
        AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
        "foreign range must not be attributed to the root",
        foreign_span
      ))
    )
    foreign_probe = ProductCliCallbackProbe.new(foreign_result)
    foreign_stdout = IO::Memory.new
    foreign_stderr = IO::Memory.new
    product_cli_command(foreign_probe).run(product_cli_valid_arguments, foreign_stdout, foreign_stderr).should eq(1)
    foreign_diagnostic = JSON.parse(foreign_stdout.to_s)["diagnostics"].as_a.first
    foreign_diagnostic["location"].as_nil.should be_nil

    root_key = snapshot.sources.root
    root_revision = AdamasV2::SourceRevision.capture(
      root_key,
      "require \"./helper\"\ndef answer() : Int32\n  42\nend\n".to_slice
    )
    root_unit = AdamasV2::CapturedUnit.new("/virtual/product-cli/diagnostics/main.cr", root_revision, 0_u64)
    root_parse = AdamasV2::Parser.new(root_revision, AdamasV2::ParseBudget.new(128, 20_000, 256)).parse
    root_parse.status.should eq(AdamasV2::ParseStatus::Complete), root_parse.issue.try(&.message)

    dependency_key = AdamasV2::SourceUnitKey.new("dependency", "mem://dependency/helper.cr", "dependency")
    dependency_revision = AdamasV2::SourceRevision.capture(dependency_key, "def helper\n  7\nend\n".to_slice)
    dependency = AdamasV2::CapturedUnit.new("/virtual/product-cli/diagnostics/helper.cr", dependency_revision, 1_u64)
    dependency_units = {} of AdamasV2::SourceUnitKey => AdamasV2::CapturedUnit
    dependency_units[root_key] = root_unit
    dependency_units[dependency_key] = dependency
    dependency_parses = {} of AdamasV2::SourceUnitKey => AdamasV2::ParseResult
    dependency_parses[root_key] = root_parse
    dependency_parses[dependency_key] = AdamasV2::Parser.new(
      dependency_revision,
      AdamasV2::ParseBudget.new(128, 20_000, 256)
    ).parse
    require_edge = AdamasV2::LocalRequireEdge.new(
      root_key,
      root_revision,
      "./helper",
      AdamasV2::SourceSpan.new(root_revision, 8_i64, 18_i64),
      0_u64,
      dependency_key,
      AdamasV2::LocalRequireResolution::Resolved
    )
    dependency_sources = AdamasV2::ProjectSourceSnapshot.new(
      root_key,
      dependency_units,
      [require_edge],
      AdamasV2::SourceClosureStatus::CapturedForLocalProfile,
      AdamasV2::SourceCaptureStatus::Stable
    )
    dependency_snapshot = AdamasV2::ParsedSourceSnapshot.new(
      dependency_sources,
      dependency_parses,
      snapshot.diagnostics,
      snapshot.readiness
    )
    dependency_span = AdamasV2::SourceSpan.new(dependency_revision, 4_i64, 10_i64)
    dependency_result = AdamasV2::ProductCompileResult.new(
      dependency_snapshot,
      AdamasV2::NativeCompileResult.new(nil, AdamasV2::NativeDiagnostic.new(
        AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
        "dependency range must retain its captured owner",
        dependency_span
      ))
    )
    dependency_probe = ProductCliCallbackProbe.new(dependency_result)
    dependency_stdout = IO::Memory.new
    dependency_stderr = IO::Memory.new
    product_cli_command(dependency_probe).run(product_cli_valid_arguments, dependency_stdout, dependency_stderr).should eq(1)
    dependency_diagnostic = JSON.parse(dependency_stdout.to_s)["diagnostics"].as_a.first
    dependency_diagnostic["location"]["path"].as_s.should eq(dependency.canonical_absolute_path)
  end

  it "refuses source drift even when both individual compilations succeed" do
    [%w(--diff), %w(--check --diff), %w(--suggest)].each do |flags|
      snapshots = [product_cli_test_snapshot("same"), product_cli_test_snapshot("same", "def answer() : Int32\n  43\nend\n")]
      command = AdamasV2::CompileCommand.new(compile: ->(options : AdamasV2::CompileCommandOptions) {
        explanation = AdamasV2::SchedulerExplanation.new("answer", [] of AdamasV2::SchedulerAwaitExplanation,
          AdamasV2::SchedulerMemoryLayout.new(64, 32, 1, 2, 0), 0, nil, 1, true, options.scheduler_replay, [] of String,
          AdamasV2::SchedulerHeapExplanation.empty)
        native = AdamasV2::NativeCompileResult.new(nil, nil, explanation: explanation)
        AdamasV2::ProductCompileResult.new(snapshots.shift, native)
      })
      stdout = IO::Memory.new
      command.run(["explain"] + flags + %w(main.adm --scheduler-replay --json --toolchain-manifest manifest), stdout, IO::Memory.new).should eq(1)
      result = JSON.parse(stdout.to_s)
      result["side"].as_s.should eq("after")
      result["diagnostics"][0]["code"].as_s.should eq("SourceChanged")
      %w(before after awaits no_alloc_delta report violations suggestions comparison).each { |key| result[key]?.should be_nil }
      snapshots.should be_empty
    end
  end

  it "reports only retained rows and avoids extrapolating static copies to launches" do
    calls = [] of String
    command = split_await_command(true, calls)
    buffer = IO::Memory.new
    command.run(%w(explain --suggest extra --json --toolchain-manifest manifest), buffer, IO::Memory.new).should eq(0)
    calls.should eq(["extra"])
    result = JSON.parse(buffer.to_s)
    result["suggestions"].as_a.map(&.["row"].as_i).should eq([0, 2])
    result["report"]["awaits"][0]["instances"].as_i.should eq(2)
    result["suggestions"][0]["avoidable_copy_bytes_per_launch"].as_i.should eq(8)
    result["memory"]["run_bytes_saved"].raw.should be_nil
    result["comparison"].raw.should be_nil
  end

  it "bounds heap trials, checks their captured bytes and rejects unrelated dispatcher changes" do
    header = "def answer() : Int32\n"
    pause = "  yield_now()\n"
    source = header + pause * 7 + "  42\nend\n"
    edits = Array.new(7) do |i|
      offset = (header.bytesize + i * pause.bytesize + 2).to_i64
      site = AdamasV2::SchedulerLocation.new("/virtual/product-cli/heap/main.cr", i + 2, 3, offset, offset + 11)
      AdamasV2::SchedulerHeapEdit.new(:ReleaseAtYield, site, "bytes", pc: i)
    end
    paths = [] of String
    command = AdamasV2::CompileCommand.new(compile: ->(options : AdamasV2::CompileCommandOptions) {
      steps = Array.new(7) { |i| "t->pc = #{i + 1}; " }
      run = 64
      text = source
      trial = options.source != "main.adm"
      if trial
        path = File.join(options.project_root, options.source)
        i = paths.size
        paths << path
        text = File.read(path)
        text.should eq(header + pause * i + "  bytes.release\n" + pause * (6 - i) + "  42\nend\n")
        steps[i] += "ad_buffer_release(r, t);"
        case i
        when 0 then text += "\n"            # changed capture
        when 1 then run += 8                # changed layout
        when 2 then steps[6] = "t->pc = 0;" # same count, changed successor
        end
      end
      evidence = AdamasV2::SchedulerHeapEvidence.new(edits, steps, false)
      heap = AdamasV2::SchedulerHeapExplanation.new(trial ? 37_i64 : 56_i64, "test", 0, [] of AdamasV2::SchedulerHeapSite, evidence)
      report = AdamasV2::SchedulerExplanation.new("answer", [] of AdamasV2::SchedulerAwaitExplanation,
        AdamasV2::SchedulerMemoryLayout.new(run, 32, 1, 2, 0), 0, nil, 1, false, false, [] of String, heap)
      AdamasV2::ProductCompileResult.new(product_cli_test_snapshot("heap", text), AdamasV2::NativeCompileResult.new(nil, nil, explanation: report))
    })
    buffer = IO::Memory.new
    command.run(%w(explain --suggest main.adm --json --toolchain-manifest manifest), buffer, IO::Memory.new).should eq(0)
    advice = JSON.parse(buffer.to_s)["heap_advice"]
    paths.size.should eq(6)
    paths.none? { |path| File.exists?(path) }.should be_true
    advice["status"].as_s.should eq("partial")
    advice["trials"].as_i.should eq(advice["trial_limit"].as_i)
    advice["blocked"].as_a.size.should eq(2)
    advice["review_required"].as_a.size.should eq(1)
    advice["suggestions"].as_a.size.should eq(3)
  end

  it "never reports a measured native comparison for an unavailable or unproved variant" do
    %w(primary secondary drift unchecked mismatch).each do |failure|
      calls = [] of Bool
      command = AdamasV2::CompileCommand.new(compile: ->(options : AdamasV2::CompileCommandOptions) {
        replay = options.scheduler_replay
        calls << replay
        snapshot = product_cli_test_snapshot("same")
        if failure == "drift" && !replay
          snapshot = product_cli_test_snapshot("same", "def edited() : Int32\n  43\nend\n")
          native = nil
        elsif failure == (replay ? "primary" : "secondary")
          native = AdamasV2::NativeCompileResult.new("/unexpected-product", nil)
        else
          explanation = AdamasV2::SchedulerExplanation.new("answer", [] of AdamasV2::SchedulerAwaitExplanation,
            AdamasV2::SchedulerMemoryLayout.new(64, 32, 1, 2, 0), 0, nil, 1,
            replay || failure != "unchecked", replay || failure == "mismatch", [] of String, AdamasV2::SchedulerHeapExplanation.empty)
          native = AdamasV2::NativeCompileResult.new(nil, nil, explanation: explanation)
        end
        AdamasV2::ProductCompileResult.new(snapshot, native)
      })
      buffer = IO::Memory.new
      args = %w(explain --suggest main.adm --scheduler-replay --json --toolchain-manifest manifest)
      rc = command.run(args, buffer, IO::Memory.new)
      result = JSON.parse(buffer.to_s)
      if failure == "primary"
        rc.should eq(1)
        calls.should eq([true])
        result["status"].as_s.should eq("refused")
        result["diagnostics"][0]["code"].as_s.should eq("BackendFailure")
        %w(report suggestions comparison memory).each { |key| result[key]?.should be_nil }
      elsif failure == "drift"
        rc.should eq(1)
        calls.should eq([true, false])
        result["diagnostics"][0]["code"].as_s.should eq("SourceChanged")
        result["side"].as_s.should eq("after")
        %w(report suggestions comparison memory).each { |key| result[key]?.should be_nil }
      else
        rc.should eq(0)
        calls.should eq([true, false])
        result["report"]["variant"].as_s.should eq("replay")
        comparison = result["comparison"]
        comparison["status"].as_s.should eq("unavailable")
        comparison["code"].as_s.should eq({"secondary" => "BackendFailure", "unchecked" => "NoAllocNotProved", "mismatch" => "VariantMismatch"}[failure])
        %w(native run_bytes_saved task_array_bytes_saved frame_words_saved).each { |key| comparison[key]?.should be_nil }
      end
    end
  end

  it "rejects invalid or empty CI rules before compiling either side" do
    probe = ProductCliCallbackProbe.new(AdamasV2::ProductCompileResult.new(product_cli_test_snapshot("usage"), nil))
    command = product_cli_command(probe)
    args = %w(explain --json --toolchain-manifest manifest main.adm)
    bad = [
      %w(--suggest --diff --scheduler-replay), %w(--suggest --check --require-no-alloc), %w(--suggest --baseline ref),
      %w(--suggest second), %w(--suggest --suggest), %w(--suggest --max-run-bytes 1),
      %w(--baseline), ["--baseline", ""], %w(--baseline --json), %w(--baseline ref --baseline other), %w(--baseline ref second),
      %w(--diff --baseline ref second), %w(--check --baseline ref second), %w(--baseline ref --max-run-bytes 1),
      %w(--baseline ref --output-dir out),
      %w(--check), %w(--require-no-alloc), %w(--max-run-bytes 1), %w(--diff after --min-elided-awaits 1),
      %w(--check --check after), %w(--check --require-no-alloc --require-no-alloc),
      %w(--check after --max-run-bytes 1 --max-run-bytes 2), %w(--check --min-elided-awaits 0),
      %w(--check --max-frame-words), %w(--check --max-task-bytes --json),
      %w(--check --diff --require-no-alloc), %w(--check after third), %w(--check --source after), %w(--diff after third),
    ]
    %w(-1 +1 1.5 1_0 1e3 0x10 2147483648).each { |v| bad << %w(--check after --max-pool-bytes) + [v] }
    bad.each do |flags|
      command.run(args + flags, IO::Memory.new, IO::Memory.new).should eq(2), flags.join(" ")
    end
    command.run(product_cli_valid_arguments + %w(--suggest), IO::Memory.new, IO::Memory.new).should eq(2)
    command.run(product_cli_valid_arguments + %w(--baseline ref), IO::Memory.new, IO::Memory.new).should eq(2)
    command.run(product_cli_valid_arguments + %w(--check --require-no-alloc), IO::Memory.new, IO::Memory.new).should eq(2)
    probe.calls.should eq(0)
  end

  it "protects saved split decisions and compiles just the candidate across relocated roots" do
    path = File.tempname("adamas-baseline", ".json")
    calls = [] of String
    command = split_await_command(true, calls)
    run = ->(label : String, flags : Array(String), expected : Int32) do
      stream = IO::Memory.new
      args = %w(explain --json --toolchain-manifest manifest --baseline) + [path, label, "--project-root", "/virtual/product-cli/#{label}"]
      command.run(args + flags, stream, IO::Memory.new).should eq(expected), stream.to_s
      JSON.parse(stream.to_s)
    end
    begin
      digest = run.call("original", [] of String, 0)["sha256"]
      saved = File.read(path)
      JSON.parse(saved)["identities"].as_a.size.should eq(2)
      diff = run.call("original", %w(--diff), 0)
      diff["before"]["baseline_sha256"].should eq(digest)
      diff["heap_delta"]["status"].as_s.should eq("comparable")
      diff["memory_delta"]["heap_peak_bytes"].as_i.should eq(0)
      diff["awaits"]["sites"][0]["before"].as_a.map(&.as_i).should eq([0, 1])
      diff["changed"].as_bool.should be_false
      moved = run.call("moved", %w(--check), 3)
      moved["violations"][0]["code"].as_s.should eq("AwaitElisionRegressed")
      edited = run.call("edited", %w(--check --diff), 3)
      edited["violations"][0]["code"].as_s.should eq("AwaitSiteAmbiguous")
      edited["report"]["awaits"]["sites"][0]["group_changed"].as_bool.should be_false
      calls.should eq(%w(original original moved edited))

      calls.clear
      [%w(--scheduler-profile), %w(--scheduler-replay), %w(--target x86_64-unknown-linux-gnu)].each do |flags|
        run.call("original", %w(--diff) + flags, 1)["diagnostics"][0]["code"].as_s.should eq("BaselineMismatch")
      end
      File.read(path).should eq(saved)
      # Even a recomputed checksum does not make invalid copy counts legal.
      fields = JSON.parse(saved).as_h
      fields.delete("sha256")
      fields["report"]["awaits"][0].as_h["instances"] = JSON::Any.new(0_i64)
      fields["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(fields.to_json))
      [fields.to_pretty_json + "\n", saved.sub(%("kind":), %("schema_version": 1, "kind":)),
       saved.sub(%("run_bytes": 64), %("run_bytes": 65)), saved.sub(%("object": true), %("object": false)),
       saved.sub(%("main.cr"), %("../main.cr")), saved.sub(%("schema_version": 1), %("schema_version": 2))].each do |bad|
        bad.should_not eq(saved)
        File.write(path, bad)
        refused = run.call("original", %w(--check), 1)
        refused["diagnostics"][0]["code"].as_s.should eq("InvalidBaseline")
        refused["side"].as_s.should eq("before")
        refused["report"]?.should be_nil
      end
      calls.should be_empty
    ensure
      File.delete?(path)
    end
  end

  it "protects the original spans even when totals or ambiguous multisets match" do
    command = split_await_command
    args = %w(explain --check --json --toolchain-manifest manifest)
    {
      "original moved"                       => "AwaitElisionRegressed",
      "original weaker"                      => "AwaitElisionRegressed",
      "original extra"                       => "AwaitElisionRegressed",
      "more original"                        => "AwaitElisionRegressed",
      "original edited"                      => "AwaitSiteAmbiguous",
      "original rebound"                     => "AwaitSiteUnmatched",
      "original --min-elided-awaits 1"       => "TooFewElidedAwaits",
      "more --min-elided-awaits 1"           => "TooFewElidedAwaits",
      "original --max-run-bytes 0"           => "MemoryLimitExceeded",
      "original original --require-no-alloc" => "NoAllocRequired",
    }.each do |flags, code|
      stream = IO::Memory.new
      command.run(args + flags.split, stream, IO::Memory.new).should eq(3), flags
      JSON.parse(stream.to_s)["violations"].as_a.map(&.["code"].as_s).should eq([code]), flags
    end
    ["weaker original", "original more", "merged edited", "original original", "original --max-frame-words 0"].each do |flags|
      command.run(args + flags.split, IO::Memory.new, IO::Memory.new).should eq(0), flags
    end
  end

  it "keeps split decisions and copy counts at one span without pairing edited duplicates" do
    command = split_await_command
    args = %w(explain --diff --json --toolchain-manifest manifest)
    command.run(args + %w(original merged third), IO::Memory.new, IO::Memory.new).should eq(2)
    stream = IO::Memory.new
    command.run(args + %w(original merged), stream, IO::Memory.new).should eq(0)
    diff = JSON.parse(stream.to_s)
    diff["awaits"]["changed"].as_i.should eq(2)
    diff["awaits"]["sites"][0]["before"].as_a.map(&.as_i).should eq([0, 1])
    diff["awaits"]["sites"][0]["after"].as_a.map(&.as_i).should eq([0])
    stream = IO::Memory.new
    command.run(args + %w(original edited), stream, IO::Memory.new).should eq(0)
    ambiguous = JSON.parse(stream.to_s)
    ambiguous["complete"].as_bool.should be_false
    ambiguous["changed"].raw.should be_nil
    ambiguous["awaits"]["ambiguous"].as_i.should eq(1)
    ambiguous["awaits"]["sites"][0]["after"].as_a.map(&.as_i).should eq([0, 1, 2])
  end
end
