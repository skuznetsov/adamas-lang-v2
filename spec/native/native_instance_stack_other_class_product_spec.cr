require "../support/native_instance_arc_product"

private alias OtherClassProduct = AdamasV2::SpecSupport::ArcProduct
private OTHER_CLASS_PROFILE = "bdwgc-8.2.12-hybrid-stack-v1"
private OTHER_CLASS_PROJECT = File.join(__DIR__, "fixtures", "instance-stack-other-class")
private OTHER_CLASS_OUTPUT  = "31\n140\n57\n142\n51\n41\n1020\n10\n20\n"

# A 4-byte type id precedes the fields: Small 8, Wide 28, Node 12, Cell 16
# and Holder 24 with padding. The order follows the methods of Node.
private OTHER_CLASS_SITES = [8, 28, 8, 28, 12, 8, 16, 16, 16, 16, 16, 24]

private def check_other_class_ir(ir : String) : Nil
  {"@GC_", "@malloc(", "@free(", "@adamas_arc_", "@adamas_atomic_", "atomicrmw", "@instance_roots"}.each do |forbidden|
    ir.should_not contain(forbidden)
  end
end

private def other_class_refusal(scratch : String, label : String, source : String) : String
  project = File.join(scratch, label)
  Dir.mkdir(project)
  File.write(File.join(project, "main.cr"), source)
  manifest = OtherClassProduct.arc_manifest(scratch, OTHER_CLASS_PROFILE)
  output = File.join(scratch, "#{label}-out")
  message = expect_raises(Exception, "ARC product compilation failed") do
    OtherClassProduct.arc_compile(project, output, manifest, "debug",
      AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership)
  end.message.not_nil!
  File.exists?(output).should be_false
  message
end

describe "ProductCompiler method-local objects of another class" do
  it "matches Crystal without a collector and sizes every object by its class" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("stack-other-class") do |scratch|
      manifest = OtherClassProduct.arc_manifest(scratch, OTHER_CLASS_PROFILE)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(OTHER_CLASS_PROJECT)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(OTHER_CLASS_OUTPUT)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        inspect = ->(optimized : String) { check_other_class_ir(optimized) }
        ir = OtherClassProduct.arc_compile(OTHER_CLASS_PROJECT, output, manifest, mode,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership,
          inspect_optimized: mode == "release" ? inspect : nil)
        check_other_class_ir(ir)
        methods, main = ir.split("define i32 @main() {", 2)
        main.scan(/ = alloca i8, i64 \d+, align 8/).size.should eq(2)
        sizes = methods.scan(/ = alloca i8, i64 (\d+), align 8/).map(&.[1].to_i)
        sizes.should eq(OTHER_CLASS_SITES)
        result = OtherClassProduct.arc_run(output)
        result[:code].should eq(0), "#{mode}: #{result[:stderr]}"
        result[:stdout].should eq(OTHER_CLASS_OUTPUT)
        result[:stderr].should be_empty
      end
    end
  end

  it "matches Crystal with the collector in every optimization mode" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("collector-other-class") do |scratch|
      # A virtual object needs no allocation. The scalar profile covers small,
      # wide and mixed. The graph profile adds cells. The choice in choose
      # stays physical as it does within one class, and so does a Holder
      # because it refers to an object of the caller.
      cases = [
        {"scanned-instance-v1", AdamasV2::NativeInstanceOptimizationMode::Direct, OTHER_CLASS_SITES},
        {"scanned-instance-v1", AdamasV2::NativeInstanceOptimizationMode::EmptySchedule, OTHER_CLASS_SITES},
        {"scanned-instance-v1", AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields, OTHER_CLASS_SITES},
        {"scanned-instance-v1", AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores, OTHER_CLASS_SITES},
        {"scanned-instance-v1", AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, OTHER_CLASS_SITES},
        {"virtual-scalar-locals-v1", AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, OTHER_CLASS_SITES[5..]},
        {"partial-graph-locals-v1", AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, [16, 16, 16, 24]},
      ]
      # Main creates Node first. The other ids follow the order of methods.
      ids = {12 => 0, 8 => 1, 28 => 2, 16 => 3, 24 => 4}
      cases.each do |profile, optimization, sites|
        manifest = OtherClassProduct.arc_manifest(scratch, "bdwgc-8.2.12-#{profile}")
        %w(debug release).each do |mode|
          label = "#{mode}-#{profile}-#{optimization}"
          output = File.join(scratch, label)
          ir = OtherClassProduct.arc_compile(OTHER_CLASS_PROJECT, output, manifest, mode, optimization, collector: true)
          methods = ir.split("define i32 @main() {", 2).first
          methods.scan(/call ptr @GC_malloc\(i64 (\d+)\)/).map(&.[1].to_i).should eq(sites), label
          methods.scan(/store i32 (\d+), ptr %header_method_/).map(&.[1].to_i).should eq(sites.map { |size| ids[size] }), label
          result = OtherClassProduct.arc_run(output)
          result[:code].should eq(0), "#{label}: #{result[:stderr]}"
          result[:stdout].should eq(OTHER_CLASS_OUTPUT), label
        end
      end
    end
  end

  it "keeps the collector when a class that only methods create has a finalizer" do
    source = File.read(File.join(OTHER_CLASS_PROJECT, "main.cr"))
      .sub("class Small\n", "class Small\n  def finalize : ::Int32\n    1\n  end\n\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("other-class-finalizer") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      manifest = OtherClassProduct.arc_manifest(scratch, OTHER_CLASS_PROFILE)
      ir = OtherClassProduct.arc_compile(project, File.join(scratch, "out"), manifest, "debug",
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, collector: true)
      ir.should contain("@GC_malloc(")
    end
  end

  it "counts each object by its own class at the exact frame limit" do
    source = File.read(File.join(OTHER_CLASS_PROJECT, "main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("other-class-limit") do |scratch|
      manifest = OtherClassProduct.arc_manifest(scratch, OTHER_CLASS_PROFILE)
      # Every Node takes 16 bytes and the largest method frame, `mixed`,
      # takes 8 + 32 + 16. Counting its objects as Nodes would give 48 and
      # wrongly admit 253 objects: 253 * 16 + 48 = 4096.
      {252 => false, 253 => true}.each do |objects, collector|
        project = File.join(scratch, "project-#{objects}")
        Dir.mkdir(project)
        padding = (0...objects - 2).map { |i| "p#{i} = Node.new(1, 2)" }.join("\n")
        File.write(File.join(project, "main.cr"), source.sub("first = Node.new(10, 11)", "#{padding}\nfirst = Node.new(10, 11)"))
        output = File.join(scratch, "out-#{objects}")
        ir = OtherClassProduct.arc_compile(project, output, manifest, "debug",
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalOwnership, collector: collector)
        ir.includes?("@GC_malloc(").should eq(collector)
        result = OtherClassProduct.arc_run(output)
        result[:code].should eq(0), result[:stderr]
        result[:stdout].should eq(OTHER_CLASS_OUTPUT)
      end
    end
  end

  it "refuses to mix classes or to return an object of another class" do
    source = File.read(File.join(OTHER_CLASS_PROJECT, "main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("other-class-refusal") do |scratch|
      other_class_refusal(scratch, "argument", source.sub("first.link(second, 0)\n    second.add(2)", "first.link(small, 0)\n    second.add(2)"))
        .should contain("requires two objects of the same class")
      other_class_refusal(scratch, "receiver", source.sub("first.link(second, 0)\n    second.add(2)", "small.link(second, 0)\n    second.add(2)"))
        .should contain("requires two objects of the same class")
      other_class_refusal(scratch, "method", source.sub("made.first(100)", "made.small(100)"))
        .should contain("requires an exact scalar method of the object's class")
      other_class_refusal(scratch, "unknown", source.sub("::Small.new(value)", "::Missing.new(value)"))
        .should contain("requires an exact constructor of a known class")
      other_class_refusal(scratch, "relative", source.sub("::Small.new(value)", "Small.new(value)"))
        .should contain("requires an exact constructor of a known class")
      factory = "  def small(value : ::Int32) : ::Node\n    made = ::Small.new(value)\n    made\n  end"
      other_class_refusal(scratch, "returned", source.sub("  def small(value : ::Int32) : ::Int32\n    made = ::Small.new(value)\n    made.add(1)\n  end", factory)
        .sub("puts(first.small(30))", "third = first.small(30)"))
        .should contain("allocated return requires an exact same-owner constructor")
    end
  end
end
