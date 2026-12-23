require "../support/native_instance_arc_product"

private alias ArcProduct = AdamasV2::SpecSupport::ArcProduct

# Observe the actual method boundary before any field load. Allocation balance
# alone cannot distinguish a stale but still readable child.
private def observe_graph(ir : String, counted : Bool) : String
  ir.should_not contain("@GC_malloc(")
  ir.should_not contain("atomicrmw")
  ir.scan(/call ptr @malloc\(i64 /).size.should eq(3)
  main = ir.split("define i32 @main() {", 2).last
  first_child_read = main.index!(" = call i32 @instance_method_")
  {1, 2}.each do |id|
    release = counted ? "  call void @adamas_arc_release(ptr %allocated_#{id})" : "  call void @free(ptr %allocated_#{id})"
    main.index!(release).should be < first_child_read
  end
  if counted
    # Each construction retains its field once. Each holder drop releases
    # the corresponding edge immediately after dropping the holder itself.
    # The two getter results acquire their own owners as well.
    retain_child = "  call void @adamas_arc_retain(ptr %allocated_0)\n"
    release_child = "  call void @adamas_arc_release(ptr %allocated_0)\n"
    main.lines.count { |line| line == retain_child.rstrip }.should eq(4)
    main.lines.count { |line| line == release_child.rstrip }.should eq(5)
    {1, 2}.each do |id|
      construction = main.split("%counted_#{id} = call ptr @malloc", 2).last.split("%value_0 = call", 2).first
      construction.split("%header_#{id} =", 2).first.scan(/call void @adamas_arc_retain\(ptr %allocated_0\)/).size.should eq(1)
      main.should contain("  call void @adamas_arc_release(ptr %allocated_#{id})\n#{release_child}")
    end
  else
    ir.should_not contain("@adamas_arc_")
    {0, 1, 2}.each do |id|
      main.lines.count { |line| line == "  call void @free(ptr %allocated_#{id})" }.should eq(1)
    end
  end
  ir = ir.gsub("@malloc(", "@adamas_spec_malloc(").gsub("@free(", "@adamas_spec_free(")
  main_entry = "define i32 @main() {\nentry:\n"
  ir.includes?(main_entry).should be_true
  ir = ir.sub(main_entry, "#{main_entry}  call void @adamas_spec_begin(i32 #{counted ? 8 : 0})\n")
  ir.scan(/  ret i32 0\n/).size.should eq(1)
  ir = ir.sub("  ret i32 0\n", "  call void @adamas_spec_finish(i32 3, i32 0)\n  ret i32 0\n")
  pattern = /\ndefine internal (?:i32|ptr) @instance_method_\d+\(ptr %receiver, i32 %argument\) \{\nentry:\n/
  entries = ir.scan(pattern)
  entries.count { |entry| entry[0].includes?("define internal ptr ") }.should eq(1), entries.map(&.[0]).join("\n")
  entries.count { |entry| entry[0].includes?("define internal i32 ") }.should eq(1), entries.map(&.[0]).join("\n")
  ir = ir.gsub(pattern) { |entry| entry + "  call void @adamas_spec_borrow(ptr %receiver)\n" }
  ir + "\ndeclare void @adamas_spec_begin(i32)\ndeclare void @adamas_spec_finish(i32, i32)\ndeclare void @adamas_spec_borrow(ptr)\n"
end

describe "ProductCompiler hybrid ARC immutable reference graphs" do
  it "preserves shared children after the last holder uses" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("arc-graph") do |scratch|
      project = File.join(File.expand_path("fixtures", __DIR__), "instance-arc-graph")
      manifest = ArcProduct.arc_manifest(scratch)
      observer = AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(scratch, ArcProduct::ARC_OBSERVER, ArcProduct::ARC_PRODUCT_MANIFEST)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("18\n19\n")

      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}.each do |optimization|
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{optimization}-#{mode}")
          ir = ArcProduct.arc_compile(project, output, manifest, mode, optimization, expected_allocations: 3)
          ir.should_not contain("@GC_malloc(")
          ir.should_not contain("atomicrmw")
          result = ArcProduct.arc_run(output)
          result[:code].should eq(0), result[:stderr]
          result[:stdout].should eq(oracle[:stdout])
          result[:stderr].should be_empty

          observed = File.join(scratch, "observed-#{optimization}-#{mode}")
          transform = ->(original : String) { observe_graph(original, optimization.direct?) }
          ArcProduct.arc_compile(project, observed, manifest, mode, optimization, transform: transform, observer: observer)
          checked = ArcProduct.arc_run(observed)
          checked[:code].should eq(0), checked[:stderr]
          checked[:stdout].should eq(oracle[:stdout])
          checked[:stderr].should be_empty
        end
      end
    end
  end

  it "rejects an early child drop before the saved getter result is read" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("arc-graph-early-drop") do |scratch|
      project = File.join(File.expand_path("fixtures", __DIR__), "instance-arc-graph")
      manifest = ArcProduct.arc_manifest(scratch)
      observer = AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(scratch, ArcProduct::ARC_OBSERVER, ArcProduct::ARC_PRODUCT_MANIFEST)
      transform = ->(original : String) do
        checked = observe_graph(original, false)
        read = checked.lines.find! { |line| line.includes?(" = call i32 @instance_method_") }
        drop = "  call void @adamas_spec_free(ptr %allocated_0)\n"
        checked.index!(drop).should be > checked.index!(read)
        checked.sub(drop, "").sub(read, "  call void @adamas_spec_quarantine(ptr %allocated_0)\n#{read}") +
        "\ndeclare void @adamas_spec_quarantine(ptr)\n"
      end
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        ArcProduct.arc_compile(project, output, manifest, mode, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          transform: transform, observer: observer)
        result = ArcProduct.arc_run(output)
        result[:code].should eq(42), result[:stderr]
        result[:stderr].should eq("arc observer: borrow after release\n")
        result[:stdout].should be_empty
      end
    end
  end
end
