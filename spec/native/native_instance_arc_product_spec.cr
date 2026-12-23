require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/native_crash_report"
require "../support/native_instance_bridge"
require "../support/native_instance_emission_observation"
require "../support/toolchain_manifest"

private ARC_PRODUCT_MANIFEST  = AdamasV2::SpecSupport.toolchain_manifest_path
private ARC_THREAD_FIXTURE    = File.join(__DIR__, "fixtures", "instance-bridge-thread-publication")
private ARC_REFERENCE_FIXTURE = File.join(__DIR__, "fixtures", "instance-bridge-recursive-retention")
private ARC_OBSERVER          = File.join(__DIR__, "fixtures", "instance-arc-observer.c")

private def arc_manifest(scratch : String) : String
  document = JSON.parse(File.read(ARC_PRODUCT_MANIFEST))
  document["native_instance_runtime"].as_h["profile_id"] = JSON::Any.new("bdwgc-8.2.12-hybrid-arc-v1")
  path = File.join(scratch, "hybrid-manifest.json")
  File.write(path, document.to_json)
  path
end

private def arc_compile(
  project : String,
  output : String,
  manifest : String,
  mode : String,
  optimization : AdamasV2::NativeInstanceOptimizationMode,
  *,
  transform : Proc(String, String)? = nil,
  observer : String? = nil,
  collector : Bool = false,
) : String
  configuration = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
  provider = AdamasV2::FileSourceProvider.new(
    project_root: project,
    workspace_id: "arc-product-spec",
    resolution_root_id: "arc-product-spec-root",
  )
  session = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    pinned_configuration: configuration,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 8, max_require_edges: 16, max_dependency_depth: 4,
      max_file_bytes: 16_384_i64, max_aggregate_bytes: 65_536_i64,
      parse_budget: AdamasV2::ParseBudget.new(128, 20_000, 256),
    ),
  )
  compiler = AdamasV2::ProductCompiler.new(
    session: session,
    native_compiler: AdamasV2::NativeSliceCompiler.new(manifest, configuration, instance_optimization: optimization),
  )
  inspected = false
  if mode == "release" && !transform
    # Read the real optimized bitcode handed to llc, before any observer
    # could obscure malloc/free or alter the optimizer's view of their calls.
    inspect_bitcode = ->(path : String) do
      opt = JSON.parse(File.read(manifest))["tools"]["opt"]["path"].as_s
      text = IO::Memory.new
      Process.run(opt, ["-S", path, "-o", "-"], output: text).success?.should be_true
      optimized = text.to_s
      optimized.scan(/call .*?ptr @malloc\(/).size.should eq(2), optimized
      optimized.should contain("call void @llvm.trap(")
      optimized.should contain("call void @free(")
      if optimization.elide_local_ownership?
        optimized.should_not contain("atomicrmw")
        optimized.scan(/call void @free\(/).size.should eq(2)
      end
      inspected = true
      nil
    end
  end
  observation = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.new(false, false, transform, observer, inspect_bitcode)
  result = observation.capture do
    compiler.compile(root_path: File.join(project, "main.cr"), output_directory: output,
      target: AdamasV2::PinnedCrystalProfileLock::TARGET, mode: mode)
  end
  unless result.compiled?
    detail = result.native_result.try(&.diagnostic).try(&.message)
    raise "ARC product compilation failed: #{detail}; #{result.snapshot.diagnostics}"
  end
  inspected.should eq(!inspect_bitcode.nil?)
  bundle = File.join(output, "bundle")
  Dir.children(bundle).sort.should eq(collector ? %w(bin lib) : %w(bin))
  expected = ["/usr/lib/libSystem.B.dylib"]
  if collector
    File.file?(File.join(bundle, "lib/libgc.1.dylib")).should be_true
    expected << "@rpath/libgc.1.dylib"
  end
  executable = File.join(bundle, "bin/program")
  dependencies = IO::Memory.new
  Process.run("/usr/bin/otool", ["-L", executable], output: dependencies).success?.should be_true
  dependencies.to_s.lines.skip(1).map(&.split.first).to_a.sort.should eq(expected.sort)
  commands = IO::Memory.new
  Process.run("/usr/bin/otool", ["-l", executable], output: commands).success?.should be_true
  commands.to_s.lines.count { |line| line.strip == "cmd LC_RPATH" }.should eq(collector ? 1 : 0)
  observation.assembler_input.not_nil!
end

private def arc_instrument(ir : String, counted : Bool, threaded : Bool, omit : Symbol? = nil, *, local_aliases : Int32 = 0) : String
  ir.should contain("declare ptr @malloc(i64)")
  ir.should contain("declare void @free(ptr)")
  ir.should_not contain("@GC_malloc(")
  ir.should_not contain("@GC_add_roots(")
  ir.should_not contain("@GC_init(")
  ir.should_not contain("@instance_roots")
  ir.should_not contain("@GC_pthread_create(")
  ir.should_not contain("@GC_pthread_join(")
  allocation_size = counted ? 16 : 8
  ir.scan(/call ptr @malloc\(i64 #{allocation_size}\)/).size.should eq(2)
  if counted
    ir.scan(/store i64 1, ptr %counted_\d+, align 8/).size.should eq(2)
    ir.should contain("@adamas_arc_retain(")
    ir.should contain("@adamas_arc_release(")
    # Only the second object may acquire a worker owner.
    ir.lines.count { |line| line == "  call void @adamas_arc_retain(ptr %allocated_0)" }.should eq(local_aliases)
    ir.lines.count { |line| line == "  call void @adamas_arc_release(ptr %allocated_0)" }.should eq(local_aliases + 1)
    family = threaded ? "atomic" : "arc"
    ir.lines.count { |line| line == "  call void @adamas_#{family}_retain(ptr %allocated_1)" }.should eq(threaded ? 2 : 1)
    ir.lines.count { |line| line == "  call void @adamas_#{family}_release(ptr %allocated_1)" }.should eq(2)
    plain = ir.split("define internal void @adamas_arc_release(ptr %object) {", 2).last.split("\n}", 2).first
    plain.should contain("load i64, ptr %base, align 8")
    plain.should contain("store i64 %next, ptr %base, align 8")
    plain.should_not contain("atomicrmw")
    ir.should_not contain("atomicrmw") unless threaded
    if threaded
      ir.lines.count { |line| line == "  call void @adamas_atomic_release(ptr %worker_receiver)" }.should eq(1)
      ir.should contain("atomicrmw add ptr %base, i64 1 monotonic, align 8")
      ir.should contain("atomicrmw sub ptr %base, i64 1 acq_rel, align 8")
      ir.scan(/atomicrmw/).size.should eq(2)
    end
  else
    ir.should_not contain("@adamas_arc_")
    ir.should_not contain("@adamas_atomic_")
    ir.lines.count { |line| line == "  call void @free(ptr %allocated_0)" }.should eq(1)
    ir.lines.count { |line| line == "  call void @free(ptr %allocated_1)" }.should eq(1)
  end
  ir = ir.gsub("@malloc(", "@adamas_spec_malloc(").gsub("@free(", "@adamas_spec_free(")
  if threaded
    ir.should contain("@pthread_create(")
    ir.should contain("@pthread_join(")
    ir = ir.gsub("@pthread_create(", "@adamas_spec_pthread_create(")
      .gsub("@pthread_join(", "@adamas_spec_pthread_join(")
  end
  if kind = omit
    name = kind == :atomic ? "adamas_atomic_release" : "adamas_arc_release"
    call = ir.lines.find! { |line| line.includes?("call void @#{name}(") }
    ir = ir.sub("#{call}\n", "")
  end
  main = "define i32 @main() {\nentry:\n"
  ir.includes?(main).should be_true
  ir = ir.sub(main, "#{main}  call void @adamas_spec_begin(i32 #{counted ? 8 : 0})\n")
  ir.scan(/  ret i32 0\n/).size.should eq(1)
  ir = ir.sub("  ret i32 0\n", "  call void @adamas_spec_finish(i32 2, i32 #{threaded ? 1 : 0})\n  ret i32 0\n")
  ir + "\ndeclare void @adamas_spec_begin(i32)\ndeclare void @adamas_spec_finish(i32, i32)\n"
end

private def arc_run(output : String) : NamedTuple(code: Int32?, signal: Signal?, stdout: String, stderr: String)
  stdout, stderr = IO::Memory.new, IO::Memory.new
  status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"),
    output: stdout, error: stderr)
  {code: status.exit_code?, signal: status.exit_signal?, stdout: stdout.to_s, stderr: stderr.to_s}
end

describe "ProductCompiler hybrid ARC" do
  it "executes counted and elided ownership with real allocation and joined publication" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("arc-product") do |scratch|
      manifest = arc_manifest(scratch)
      observer = AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(scratch, ARC_OBSERVER, ARC_PRODUCT_MANIFEST)
      source = File.read(File.join(ARC_THREAD_FIXTURE, "main.cr"))
      synchronous = File.join(scratch, "sync")
      Dir.mkdir(synchronous)
      File.write(File.join(synchronous, "main.cr"), source.split("result = 0").first +
                                                    "puts(selected.bump(1))\nputs(first.add_again(2))\n")
      { {synchronous, false}, {ARC_THREAD_FIXTURE, true} }.each do |project, threaded|
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq("38\n13\n")
        {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}.each do |optimization|
          counted = optimization.direct?
          %w(debug release).each do |mode|
            label = "#{threaded}-#{counted}-#{mode}"
            output = File.join(scratch, "plain-#{label}")
            ir = arc_compile(project, output, manifest, mode, optimization)
            ir.should_not contain("@GC_malloc(")
            result = arc_run(output)
            result[:code].should eq(0), result[:stderr]
            result[:stdout].should eq(oracle[:stdout])
            result[:stderr].should be_empty
            instrumented = File.join(scratch, "observed-#{label}")
            transform = ->(original : String) { arc_instrument(original, counted, threaded) }
            arc_compile(project, instrumented, manifest, mode, optimization, transform: transform, observer: observer)
            observed = arc_run(instrumented)
            observed[:code].should eq(0), "#{label}: #{observed[:stderr]}"
            observed[:stdout].should eq(oracle[:stdout])
            observed[:stderr].should be_empty

            if !threaded
              failed = File.join(scratch, "failed-allocation-#{label}")
              fail_allocation = ->(original : String) do
                instrumented_ir = arc_instrument(original, counted, false)
                instrumented_ir.gsub("@adamas_spec_malloc(", "@adamas_spec_fail_malloc(")
              end
              arc_compile(project, failed, manifest, mode, optimization, transform: fail_allocation, observer: observer)
              failed_result = arc_run(failed)
              failed_result[:signal].should eq(Signal::TRAP), "allocation failure must trap"
              failed_result[:stdout].should be_empty
            end

            if threaded && counted && mode == "release"
              {"create", "join"}.each do |operation|
                refused = File.join(scratch, "refused-#{operation}")
                fail_thread = ->(original : String) do
                  instrumented_ir = arc_instrument(original, true, true)
                  instrumented_ir.gsub("@adamas_spec_pthread_#{operation}(", "@adamas_spec_refuse_#{operation}(")
                end
                arc_compile(project, refused, manifest, mode, optimization, transform: fail_thread, observer: observer)
                failure = arc_run(refused)
                failure[:code].should eq(1), failure[:stderr]
                failure[:stdout].should be_empty
                failure[:stderr].should be_empty
              end
            end

            if counted && mode == "debug"
              kind = threaded ? :atomic : :plain
              broken = File.join(scratch, "missing-release-#{label}")
              mutate = ->(original : String) { arc_instrument(original, true, threaded, kind) }
              arc_compile(project, broken, manifest, mode, optimization, transform: mutate, observer: observer)
              rejected = arc_run(broken)
              rejected[:code].should eq(42), rejected[:stderr]
              rejected[:stderr].should contain("allocation still live")
            end
          end
        end
      end
    end
  end

  it "keeps interleaved aliases and a captured receiver used again after join" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("arc-after-join") do |scratch|
      manifest = arc_manifest(scratch)
      observer = AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(scratch, ARC_OBSERVER, ARC_PRODUCT_MANIFEST)
      source = File.read(File.join(ARC_THREAD_FIXTURE, "main.cr"))
        .sub("result = 0", "copy = first\nlocal = copy\nresult = 0")
        .sub("puts(first.add_again(2))", "puts(local.add_again(2))\nputs(second.bump(3))\nputs(copy.bump(4))")
      project = File.join(scratch, "after-join")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("38\n13\n40\n15\n")
      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}.each do |optimization|
        output = File.join(scratch, optimization.to_s)
        transform = ->(ir : String) { arc_instrument(ir, optimization.direct?, true, local_aliases: 2) }
        ir = arc_compile(project, output, manifest, "release", optimization, transform: transform, observer: observer)
        main = ir.split("define i32 @main() {", 2).last
        {"%allocated_1", "%allocated_0"}.each do |receiver|
          read = main.rindex!("(ptr #{receiver}, i32 ")
          release = optimization.direct? ? "_release(ptr #{receiver})" : "@adamas_spec_free(ptr #{receiver})"
          main.index!(release).should be > read
        end
        result = arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(oracle[:stdout])
        result[:stderr].should be_empty
      end
    end
  end

  it "falls back to the collector for reference-containing shapes and the default profile" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("arc-fallback") do |scratch|
      manifest = arc_manifest(scratch)
      { {ARC_REFERENCE_FIXTURE, manifest}, {ARC_THREAD_FIXTURE, ARC_PRODUCT_MANIFEST} }.each_with_index do |(project, profile), index|
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        output = File.join(scratch, "fallback-#{index}")
        ir = arc_compile(project, output, profile, "debug", AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, collector: true)
        ir.should contain("@GC_malloc(")
        ir.should_not contain("@adamas_arc_")
        ir.should_not contain("@adamas_atomic_")
        result = arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(oracle[:stdout])
        result[:stderr].should be_empty
      end
    end
  end
end
