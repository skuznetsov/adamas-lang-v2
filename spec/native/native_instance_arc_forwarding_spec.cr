require "../support/native_instance_arc_product"

private alias ArcProduct = AdamasV2::SpecSupport::ArcProduct
private ARC_FORWARD_FIXTURE = File.join(__DIR__, "fixtures", "instance-arc-forwarding")

# Check liveness at the actual method boundary before either operand is
# consumed. Output and allocation balance cannot detect a stale, readable field.
private def observe_borrows(ir : String, forwarding_methods : Int32) : String
  pattern = /\ndefine internal (?:i32|ptr) @instance_method_\d+\(ptr %receiver, (?:i32|ptr) %argument\) \{\nentry:\n/
  # Only reachable methods enter the catalog. Require each forwarding
  # entry and the final scalar reader to carry the observer.
  entries = ir.scan(pattern)
  entries.count { |entry| entry[0].includes?("ptr %argument") }.should eq(forwarding_methods)
  entries.size.should eq(forwarding_methods + 1)
  observed = ir.gsub(pattern) do |entry|
    checks = "  call void @adamas_spec_borrow(ptr %receiver)\n"
    checks += "  call void @adamas_spec_borrow(ptr %argument)\n" if entry.includes?("ptr %argument")
    entry + checks
  end
  observed + "\ndeclare void @adamas_spec_borrow(ptr)\n"
end

describe "ProductCompiler borrowed formal ownership" do
  it "tracks both operands through selection, chaining, aliasing and joined publication" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("arc-forwarding") do |scratch|
      manifest = ArcProduct.arc_manifest(scratch)
      observer = AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(scratch, ArcProduct::ARC_OBSERVER, ArcProduct::ARC_PRODUCT_MANIFEST)
      source = File.read(File.join(ARC_FORWARD_FIXTURE, "main.cr"))
      prefix = source.split("selected = first.keep").first
      join = "selected = first.pick(second)\nresult = 0\n::Thread.new { result = selected.read(1) }.join\nputs(result)\nputs(first.read(2))\n"
      cases = {
        "chain"  => {source, "38\n13\n", 2},
        "pick"   => {prefix + "puts(first.pick(second).read(1))\n", "38\n", 0},
        "keep"   => {prefix + "puts(first.keep(second).read(-2))\n", "9\n", 0},
        "same"   => {prefix + "puts(first.pick(first).keep(first).read(1))\nputs(second.read(2))\n", "12\n39\n", 0},
        "thread" => {prefix + join, "38\n13\n", 1},
      }
      cases.each do |name, (body, expected, aliases)|
        project = File.join(scratch, name)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), body)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, "#{name}: #{oracle[:stderr]}"
        oracle[:stdout].should eq(expected)
        {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}.each do |optimization|
          %w(debug release).each do |mode|
            label = "#{name}-#{optimization}-#{mode}"
            plain = File.join(scratch, "plain-#{label}")
            ArcProduct.arc_compile(project, plain, manifest, mode, optimization)
            result = ArcProduct.arc_run(plain)
            result[:code].should eq(0), "#{label}: #{result[:stderr]}"
            result[:stdout].should eq(expected)
            result[:stderr].should be_empty
            transform = ->(ir : String) do
              instrumented = ArcProduct.arc_instrument(ir, optimization.direct?, name == "thread", second_aliases: aliases)
              observe_borrows(instrumented, name.in?("chain", "same") ? 2 : 1)
            end
            observed = File.join(scratch, "observed-#{label}")
            ArcProduct.arc_compile(project, observed, manifest, mode, optimization, transform: transform, observer: observer)
            result = ArcProduct.arc_run(observed)
            result[:code].should eq(0), "#{label}: #{result[:stderr]}"
            result[:stdout].should eq(expected)
            result[:stderr].should be_empty
          end
        end
      end
    end
  end

  it "detects an early drop before a forwarded receiver reads its field" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("arc-early-drop") do |scratch|
      manifest = ArcProduct.arc_manifest(scratch)
      observer = AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(scratch, ArcProduct::ARC_OBSERVER, ArcProduct::ARC_PRODUCT_MANIFEST)
      transform = ->(ir : String) do
        checked = observe_borrows(ArcProduct.arc_instrument(ir, false, false, second_aliases: 2), 2)
        read = checked.lines.find! { |line| line.includes?(" = call i32 @instance_method_") && line.includes?(", i32 1)") }
        drop = "  call void @adamas_spec_free(ptr %allocated_1)\n"
        checked.index!(drop).should be > checked.index!(read)
        checked.sub(drop, "").sub(read, "  call void @adamas_spec_quarantine(ptr %allocated_1)\n#{read}") +
        "\ndeclare void @adamas_spec_quarantine(ptr)\n"
      end
      %w(debug release).each do |mode|
        output = File.join(scratch, "early-#{mode}")
        ArcProduct.arc_compile(ARC_FORWARD_FIXTURE, output, manifest, mode, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, transform: transform, observer: observer)
        result = ArcProduct.arc_run(output)
        result[:code].should eq(42), result[:stderr]
        result[:stderr].should eq("arc observer: borrow after release\n")
        result[:stdout].should be_empty
      end
    end
  end
end
