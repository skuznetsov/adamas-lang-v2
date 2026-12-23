require "../support/native_instance_arc_product"

private alias ArcProduct = AdamasV2::SpecSupport::ArcProduct

describe "ProductCompiler hybrid ARC" do
  it "executes counted and elided ownership with real allocation and joined publication" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("arc-product") do |scratch|
      manifest = ArcProduct.arc_manifest(scratch)
      observer = AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(scratch, ArcProduct::ARC_OBSERVER, ArcProduct::ARC_PRODUCT_MANIFEST)
      source = File.read(File.join(ArcProduct::ARC_THREAD_FIXTURE, "main.cr"))
      synchronous = File.join(scratch, "sync")
      Dir.mkdir(synchronous)
      File.write(File.join(synchronous, "main.cr"), source.split("result = 0").first +
                                                    "puts(selected.bump(1))\nputs(first.add_again(2))\n")
      { {synchronous, false}, {ArcProduct::ARC_THREAD_FIXTURE, true} }.each do |project, threaded|
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq("38\n13\n")
        {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}.each do |optimization|
          counted = optimization.direct?
          %w(debug release).each do |mode|
            label = "#{threaded}-#{counted}-#{mode}"
            output = File.join(scratch, "plain-#{label}")
            ir = ArcProduct.arc_compile(project, output, manifest, mode, optimization)
            ir.should_not contain("@GC_malloc(")
            result = ArcProduct.arc_run(output)
            result[:code].should eq(0), result[:stderr]
            result[:stdout].should eq(oracle[:stdout])
            result[:stderr].should be_empty
            instrumented = File.join(scratch, "observed-#{label}")
            transform = ->(original : String) { ArcProduct.arc_instrument(original, counted, threaded) }
            ArcProduct.arc_compile(project, instrumented, manifest, mode, optimization, transform: transform, observer: observer)
            observed = ArcProduct.arc_run(instrumented)
            observed[:code].should eq(0), "#{label}: #{observed[:stderr]}"
            observed[:stdout].should eq(oracle[:stdout])
            observed[:stderr].should be_empty

            if !threaded
              failed = File.join(scratch, "failed-allocation-#{label}")
              fail_allocation = ->(original : String) do
                instrumented_ir = ArcProduct.arc_instrument(original, counted, false)
                instrumented_ir.gsub("@adamas_spec_malloc(", "@adamas_spec_fail_malloc(")
              end
              ArcProduct.arc_compile(project, failed, manifest, mode, optimization, transform: fail_allocation, observer: observer)
              failed_result = ArcProduct.arc_run(failed)
              failed_result[:signal].should eq(Signal::TRAP), "allocation failure must trap"
              failed_result[:stdout].should be_empty
            end

            if threaded && counted && mode == "release"
              {"create", "join"}.each do |operation|
                refused = File.join(scratch, "refused-#{operation}")
                fail_thread = ->(original : String) do
                  instrumented_ir = ArcProduct.arc_instrument(original, true, true)
                  instrumented_ir.gsub("@adamas_spec_pthread_#{operation}(", "@adamas_spec_refuse_#{operation}(")
                end
                ArcProduct.arc_compile(project, refused, manifest, mode, optimization, transform: fail_thread, observer: observer)
                failure = ArcProduct.arc_run(refused)
                failure[:code].should eq(1), failure[:stderr]
                failure[:stdout].should be_empty
                failure[:stderr].should be_empty
              end
            end

            if counted && mode == "debug"
              kind = threaded ? :atomic : :plain
              broken = File.join(scratch, "missing-release-#{label}")
              mutate = ->(original : String) { ArcProduct.arc_instrument(original, true, threaded, kind) }
              ArcProduct.arc_compile(project, broken, manifest, mode, optimization, transform: mutate, observer: observer)
              rejected = ArcProduct.arc_run(broken)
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
      manifest = ArcProduct.arc_manifest(scratch)
      observer = AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(scratch, ArcProduct::ARC_OBSERVER, ArcProduct::ARC_PRODUCT_MANIFEST)
      source = File.read(File.join(ArcProduct::ARC_THREAD_FIXTURE, "main.cr"))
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
        transform = ->(ir : String) { ArcProduct.arc_instrument(ir, optimization.direct?, true, local_aliases: 2) }
        ir = ArcProduct.arc_compile(project, output, manifest, "release", optimization, transform: transform, observer: observer)
        main = ir.split("define i32 @main() {", 2).last
        {"%allocated_1", "%allocated_0"}.each do |receiver|
          read = main.rindex!("(ptr #{receiver}, i32 ")
          release = optimization.direct? ? "_release(ptr #{receiver})" : "@adamas_spec_free(ptr #{receiver})"
          main.index!(release).should be > read
        end
        result = ArcProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(oracle[:stdout])
        result[:stderr].should be_empty
      end
    end
  end

  it "falls back to the collector for reference-containing shapes and the default profile" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("arc-fallback") do |scratch|
      manifest = ArcProduct.arc_manifest(scratch)
      { {ArcProduct::ARC_REFERENCE_FIXTURE, manifest}, {ArcProduct::ARC_THREAD_FIXTURE, ArcProduct::ARC_PRODUCT_MANIFEST} }.each_with_index do |(project, profile), index|
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        output = File.join(scratch, "fallback-#{index}")
        ir = ArcProduct.arc_compile(project, output, profile, "debug", AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, collector: true)
        ir.should contain("@GC_malloc(")
        ir.should_not contain("@adamas_arc_")
        ir.should_not contain("@adamas_atomic_")
        result = ArcProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(oracle[:stdout])
        result[:stderr].should be_empty
      end
    end
  end
end
