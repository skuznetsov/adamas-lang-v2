require "../support/native_instance_arc_product"

private alias JoinedArcProduct = AdamasV2::SpecSupport::ArcProduct

private JOINED_GRAPH_DEFINITIONS = <<-CRYSTAL
  class JoinedPayload
    def initialize(@value : ::Int32)
    end

    def bump(delta : ::Int32) : ::Int32
      @value &+ delta
    end
  end

  class JoinedHolder
    def initialize(@item : ::JoinedPayload)
    end

    def item(unused : ::Int32) : ::JoinedPayload
      @item
    end
  end

  CRYSTAL

private JOINED_GRAPH_CASES = {
  "getter_capture" => {<<-CRYSTAL, "18\n39\n", 3},
    child = JoinedPayload.new(17)
    holder = JoinedHolder.new(child)
    other = JoinedPayload.new(37)
    selected = holder.item(0)
    result = 0
    ::Thread.new { result = selected.bump(1) }.join
    puts(result)
    puts(other.bump(2))
    CRYSTAL
  "worker_getter" => {<<-CRYSTAL, "18\n39\n", 3},
    child = JoinedPayload.new(17)
    holder = JoinedHolder.new(child)
    other = JoinedPayload.new(37)
    selected = holder
    result = 0
    ::Thread.new { result = selected.item(0).bump(1) }.join
    puts(result)
    puts(other.bump(2))
    CRYSTAL
  "shared_after_join" => {<<-CRYSTAL, "18\n19\n19\n", 3},
    child = JoinedPayload.new(17)
    first = JoinedHolder.new(child)
    second = JoinedHolder.new(child)
    selected = first.item(0)
    saved = selected
    result = 0
    ::Thread.new { result = selected.bump(1) }.join
    puts(result)
    puts(second.item(0).bump(2))
    puts(saved.bump(2))
    CRYSTAL
}

# Inspect the actual handoff and edge releases before substituting the observer.
# A borrowed child in the worker is kept alive by its published holder.
private def observe_joined_graph(ir : String, counted : Bool, name : String, allocations : Int32, quarantine : Bool = false) : String
  raise "joined graph fell back to the collector" if ir.includes?("@GC_malloc(")
  ir.should_not contain("@GC_malloc(")
  ir.scan(/call ptr @malloc\(i64 /).size.should eq(allocations)
  main = ir.split("define i32 @main() {", 2).last
  if counted
    child_family = name == "worker_getter" ? "arc" : "atomic"
    holder_family = name == "worker_getter" ? "atomic" : "arc"
    main.should contain("@adamas_#{child_family}_retain(ptr %allocated_0)")
    main.should contain("@adamas_#{child_family}_release(ptr %allocated_0)")
    main.should_not match(/@adamas_#{child_family == "arc" ? "atomic" : "arc"}_(?:retain|release)\(ptr %allocated_0\)/)
    main.should contain("@adamas_#{holder_family}_release(ptr %allocated_1)")
    main.should_not match(/@adamas_#{holder_family == "arc" ? "atomic" : "arc"}_(?:retain|release)\(ptr %allocated_1\)/)
    if name == "worker_getter"
      main.rindex!("@adamas_#{holder_family}_release(ptr %allocated_1)").should be > main.index!("call i32 @pthread_join(")
    end
    main.rindex!("@adamas_#{child_family}_release(ptr %allocated_0)").should be > main.index!("call i32 @pthread_join(")
    ir.should contain("call void @adamas_atomic_release(ptr %worker_receiver)")
    if name != "worker_getter"
      main.should contain("call void @adamas_arc_release(ptr %allocated_1)\n  call void @adamas_atomic_release(ptr %allocated_0)")
      if name == "shared_after_join"
        main.should contain("call void @adamas_arc_release(ptr %allocated_2)\n  call void @adamas_atomic_release(ptr %allocated_0)")
      end
    end
  else
    ir.should_not contain("@adamas_arc_")
    ir.should_not contain("@adamas_atomic_")
    allocations.times do |id|
      main.lines.count { |line| line == "  call void @free(ptr %allocated_#{id})" }.should eq(1)
    end
    main.index!("call void @free(ptr %allocated_0)").should be > main.index!("call i32 @pthread_join(")
    if name == "worker_getter"
      main.index!("call void @free(ptr %allocated_1)").should be > main.index!("call i32 @pthread_join(")
    end
  end

  observed = ir.gsub("@malloc(", "@adamas_spec_malloc(").gsub("@free(", "@adamas_spec_free(")
    .gsub("@pthread_create(", "@adamas_spec_pthread_create(")
    .gsub("@pthread_join(", "@adamas_spec_pthread_join(")
  observed.should contain("call i32 @adamas_spec_pthread_create(")
  observed.should contain("call i32 @adamas_spec_pthread_join(")
  entry = "define i32 @main() {\nentry:\n"
  observed.includes?(entry).should be_true
  observed = observed.sub(entry, "#{entry}  call void @adamas_spec_begin(i32 #{counted ? 8 : 0})\n")
  observed.scan(/  ret i32 0\n/).size.should eq(1)
  observed = observed.sub("  ret i32 0\n", "  call void @adamas_spec_finish(i32 #{allocations}, i32 1)\n  ret i32 0\n")
  methods = /\ndefine internal (?:i32|ptr) @instance_method_\d+\(ptr %receiver, i32 %argument\) \{\nentry:\n/
  entries = observed.scan(methods)
  entries.size.should eq(2)
  observed = observed.gsub(methods) { |method| method + "  call void @adamas_spec_borrow(ptr %receiver)\n" }
  if name == "worker_getter"
    create = observed.lines.find! { |line| line.includes?("call i32 @adamas_spec_pthread_create(") }
    expect = "  call void @adamas_spec_expect_borrow(ptr %allocated_0)\n"
    expect += "  call void @adamas_spec_quarantine(ptr %allocated_0)\n" if quarantine
    observed = observed.sub(create, "#{expect}#{create}")
  else
    quarantine.should be_false
  end
  observed + "\ndeclare void @adamas_spec_begin(i32)\ndeclare void @adamas_spec_finish(i32, i32)\ndeclare void @adamas_spec_borrow(ptr)\ndeclare void @adamas_spec_expect_borrow(ptr)\ndeclare void @adamas_spec_quarantine(ptr)\n"
end

describe "ProductCompiler hybrid ARC joined reference graphs" do
  it "preserves the published object and its ownership edges" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("arc-joined-graph") do |scratch|
      manifest = JoinedArcProduct.arc_manifest(scratch)
      observer = AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(scratch, JoinedArcProduct::ARC_OBSERVER, JoinedArcProduct::ARC_PRODUCT_MANIFEST)
      JOINED_GRAPH_CASES.each do |name, (body, expected, allocations)|
        project = File.join(scratch, name)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), JOINED_GRAPH_DEFINITIONS + body)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, "#{name}: #{oracle[:stderr]}"
        oracle[:stdout].should eq(expected)
        {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership}.each do |optimization|
          %w(debug release).each do |mode|
            output = File.join(scratch, "#{name}-#{optimization}-#{mode}")
            ir = JoinedArcProduct.arc_compile(project, output, manifest, mode, optimization, expected_allocations: allocations)
            ir.should_not contain("@GC_malloc(")
            result = JoinedArcProduct.arc_run(output)
            result[:code].should eq(0), "#{name}: #{result[:stderr]}"
            result[:stdout].should eq(expected)
            result[:stderr].should be_empty
            observed = File.join(scratch, "observed-#{name}-#{optimization}-#{mode}")
            transform = ->(original : String) { observe_joined_graph(original, optimization.direct?, name, allocations) }
            JoinedArcProduct.arc_compile(project, observed, manifest, mode, optimization, transform: transform, observer: observer, expected_allocations: allocations)
            checked = JoinedArcProduct.arc_run(observed)
            checked[:code].should eq(0), "#{name}: #{checked[:stderr]}"
            checked[:stdout].should eq(expected)
            checked[:stderr].should be_empty
          end
        end
      end
    end
  end

  it "rejects a child invalidated before its holder is published" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("arc-joined-graph-quarantine") do |scratch|
      manifest = JoinedArcProduct.arc_manifest(scratch)
      observer = AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(scratch, JoinedArcProduct::ARC_OBSERVER, JoinedArcProduct::ARC_PRODUCT_MANIFEST)
      project = File.join(scratch, "worker")
      Dir.mkdir(project)
      body, _, allocations = JOINED_GRAPH_CASES["worker_getter"]
      File.write(File.join(project, "main.cr"), JOINED_GRAPH_DEFINITIONS + body)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        transform = ->(original : String) { observe_joined_graph(original, false, "worker_getter", allocations, quarantine: true) }
        JoinedArcProduct.arc_compile(project, output, manifest, mode, AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          transform: transform, observer: observer, expected_allocations: allocations)
        result = JoinedArcProduct.arc_run(output)
        result[:code].should eq(42), result[:stderr]
        result[:stderr].should eq("arc observer: borrowed child dead at publication\n")
        result[:stdout].should be_empty
      end
    end
  end
end
