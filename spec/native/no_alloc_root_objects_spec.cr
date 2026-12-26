require "../spec_helper"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

module AdamasV2
  def self.root_object_ir_for_spec(program : ProjectScalarProgram) : String
    plan = ProjectScalarEmissionPlan.build(program)
    ScalarLLVMEmitter.new(program.main, false, nil, nil, program, plan).emit
  end
end

private def root_object_origins(parsed) : AdamasV2::ProjectSourceOrigins
  budget = AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 4, max_nodes: 20_000_i64, max_require_edges: 4_i64, max_events: 20_000_i64,
    max_unit_depth: 2, max_ast_depth: 256, max_total_source_bytes: 65_536_i64,
  )
  AdamasV2::ProjectSourceOrigins.seal(parsed, budget).as(AdamasV2::ProjectSourceOriginsSealed).origins
end

private def root_object_source(body : String, init_body = "", extra = "") : String
  <<-ADM
    class LocalPair
      def initialize(@value : Int32, @other : Int32)
        #{init_body}
      end
      def read() : Int32
        @value
      end
      def second() : Int32
        @other
      end
    end
    def f(x : Int32) : Int32 no alloc
      #{body}
    end
    #{extra}
    f(42)
    ADM
end

private def root_object_snapshot(project : String, source : String, extension = "adm")
  session = AdamasV2::CompileSession.new(
    source_provider: AdamasV2::FileSourceProvider.new(
      project_root: project, workspace_id: "root-object", resolution_root_id: "project",
    ),
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 4, max_require_edges: 4, max_dependency_depth: 1,
      max_file_bytes: 32_768_i64, max_aggregate_bytes: 32_768_i64, parse_budget: AdamasV2::ParseBudget.new,
    ),
    experimental_adamas: true,
  )
  root = File.join(project, "main.#{extension}")
  File.write(root, source)
  session.run(root_path: root)
end

private def compile_root_object(source : String, success : Bool, extension = "adm")
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-object") do |project|
    parsed = root_object_snapshot(project, source, extension)
    parsed.readiness.ready_for_semantic_phase?.should be_true, parsed.diagnostics.first?.try(&.message)
    if success
      origins = root_object_origins(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      lowered = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
      lowered.success?.should be_true, lowered.unavailable.try(&.diagnostic.message)
      ir = AdamasV2.root_object_ir_for_spec(lowered.program.not_nil!)
      ir.should contain("%local1 = alloca i32, align 4")
      ir.should contain("%local2 = alloca i32, align 4")
      ir.should contain("load i32, ptr %local1, align 4")
      ir.should_not match(/@malloc|@calloc|@GC_|@realloc/)
    end
    compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
    {"debug", "release"}.each do |mode|
      destination = File.join(project, mode)
      result = compiler.compile(parsed, destination, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
      result.success?.should eq(success), result.diagnostic.try(&.message)
      if success
        stdout = IO::Memory.new
        err = IO::Memory.new
        Process.run(result.executable_path.not_nil!, output: stdout, error: err).success?.should be_true, err.to_s
        stdout.to_s.should eq("VALUE 42\n")
      else
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::NoAllocUnproven), diagnostic.message
        diagnostic.message.should contain("cannot prove no alloc for f")
        revision = parsed.sources.units[parsed.sources.root].revision
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        span.validate_for!(revision)
        String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should_not be_empty
        File.exists?(destination).should be_false
      end
    end
  end
end

describe "no alloc root scalar objects" do
  it "executes a closed object using fixed Int32 slots" do
    compile_root_object(root_object_source("a = LocalPair.new(x, 1)\n  a.read()"), true)
  end

  it "checks an unmarked helper reached by a marked function" do
    helper = <<-ADM
      def helper(x : Int32) : Int32
        a = LocalPair.new(x, 1)
        a.read() + a.second() - 1
      end
      ADM
    compile_root_object(root_object_source("helper(x)", extra: helper), true)
  end

  it "checks only the promised closure even when another class occurs in a dead helper" do
    extra = <<-ADM
      class Spare
        def initialize(@value : Int32)
        end
        def read() : Int32
          @value
        end
      end
      def unused(x : Int32) : Int32
        tmp = Spare.new(x)
        tmp.read()
      end
      ADM
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-object-closure") do |project|
      {extra, extra.split("def unused").first}.each do |declarations|
        parsed = root_object_snapshot(project, root_object_source("a = LocalPair.new(x, 1)\n  a.read()", extra: declarations))
        parsed.readiness.ready_for_semantic_phase?.should be_true, parsed.diagnostics.first?.try(&.message)
        origins = root_object_origins(parsed)
        inventory = AdamasV2::ProjectFunctionInventory.build(origins)
        checker = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin)
        checker.check_contract_bodies(AdamasV2::ScalarCompileBudget.new).should be_nil
        lowered = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
        lowered.success?.should be_true, lowered.unavailable.try(&.diagnostic.message)
        lowered.program.not_nil!.reachable_bodies.values.map(&.candidate.name).should eq(["f"])
      end
    end
  end

  it "distinguishes an object getter from the borrowed bytes size intrinsic in the same body" do
    source = <<-ADM
      class LocalCount
        def initialize(@value : Int32)
        end
        def size() : Int32
          @value
        end
      end
      fun adamas_read_u16_be(bytes : BorrowedBytes) : UInt32 no alloc
        item = LocalCount.new(42)
        _ = item.size()
        _ = bytes.size()
        1_u32
      end
      ADM
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-object-getter") do |project|
      parsed = root_object_snapshot(project, source)
      parsed.readiness.ready_for_semantic_phase?.should be_true, parsed.diagnostics.first?.try(&.message)
      origins = root_object_origins(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      lowered = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
      lowered.success?.should be_true, lowered.unavailable.try(&.diagnostic.message)
      program = lowered.program.not_nil!
      nodes = program.resolve(program.export.not_nil!.reference).tree.nodes
      nodes.count(&.kind.stack_object_read?).should eq(1)
      nodes.count(&.kind.borrowed_bytes_size?).should eq(1)
      ir = AdamasV2.root_object_ir_for_spec(program)
      ir.should_not match(/@GC_|@malloc|@calloc/)
      # A declaration cannot replace the source type that authenticates the ABI.
      {source.gsub("LocalCount", "BorrowedBytes"), source.sub(" no alloc", "")}.each do |invalid|
        rejected = root_object_origins(root_object_snapshot(project, invalid))
        candidates = AdamasV2::ProjectFunctionInventory.build(rejected)
        result = AdamasV2::ProjectScalarProgramLowerer.new(rejected, candidates, rejected.root_origin).lower
        result.success?.should be_false
        result.unavailable.not_nil!.diagnostic.message.should contain("a scalar C library admits only")
      end
    end
  end

  it "keeps the class profile off for unmarked Adamas and Crystal" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-object-profiles") do |project|
      source = root_object_source("a = LocalPair.new(x, 1)\n  a.read()").sub(" no alloc", "")
      parsed = root_object_snapshot(project, source)
      parsed.readiness.ready_for_semantic_phase?.should be_true
      origins = root_object_origins(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      inventory.no_alloc_count.should eq(0)
      lowered = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
      lowered.success?.should be_false
      crystal = root_object_snapshot(project, source, "cr")
      crystal.readiness.ready_for_semantic_phase?.should be_true
      AdamasV2::ScalarStackObjectProfile.build(root_object_origins(crystal)).should be_nil
    end
  end

  it "rejects a constructor argument that initializes its own target" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-object-shadow") do |project|
      parsed = root_object_snapshot(project, root_object_source("a = LocalPair.new((a = 9), 1)\n  a.read()"))
      parsed.readiness.ready_for_semantic_phase?.should be_false
      parsed.diagnostics.first.message.should contain("still initializing")
    end
  end

  it "rejects effects, aliases, escapes, reassignment and builtins" do
    [
      root_object_source("a = LocalPair.new(x, 1)\n  a.read()", "puts(1)"),
      root_object_source("a = LocalPair.new(x, 1)\n  b = a\n  b.read()"),
      root_object_source("a = LocalPair.new(x, 1)\n  a"),
      root_object_source("a = LocalPair.new(x, 1)\n  a = 2\n  a"),
      root_object_source("x = LocalPair.new(x, 1)\n  x.read()"),
      root_object_source("a = LocalPair.new(x, 1)\n  a.read()").gsub("LocalPair", "Box"),
      root_object_source("a = LocalPair.new(x, 1)\n  a.read()").gsub("LocalPair", "Object"),
      root_object_source("a = LocalPair.new(x, 1)\n  a.read()").gsub("LocalPair", "Reference"),
      root_object_source("a = LocalPair.new(x, 1)\n  a.read()").gsub("read()", "finalize()"),
    ].each { |source| compile_root_object(source, false) }
  end
end

describe "scalar object placement proof" do
  it "binds getter results to the exact source field even when another slot has the same type" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-object-slot") do |project|
      parsed = root_object_snapshot(project, root_object_source("a = LocalPair.new(x, 1)\n  a.read()"))
      origins = root_object_origins(parsed)
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      lowered = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
      tree = lowered.program.not_nil!.reachable_bodies.values.first.tree
      nodes = tree.nodes
      read = nodes.find!(&.kind.stack_object_read?)
      nodes[read.ref.index.to_i] = AdamasV2::ScalarNode.new(read.ref, read.kind, read.span, nil,
        read.local_slot.not_nil! + 1, read.name, read.children)
      expect_raises(ArgumentError, /stack getter differs/) do
        AdamasV2::ScalarTree.new(tree.revision, tree.arena_id, tree.root, tree.local_count, nodes,
          tree.local_types, tree.local_names, language_profile: tree.language_profile,
          stack_object_profile: tree.stack_object_profile)
      end
    end
  end

  it "counts each field once and starts each function with its own allowance" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-object-size") do |project|
      {512, 513}.each do |count|
        pairs = count.times.map { |i| "p#{i} = LocalPair.new(x, 1)" }.join("\n  ")
        source = root_object_source("a = LocalPair.new(x, 2)\n  helper(a.read())",
          extra: "def helper(x : Int32) : Int32\n  #{pairs}\n  p0.read()\nend")
        parsed = root_object_snapshot(project, source)
        parsed.readiness.ready_for_semantic_phase?.should be_true, parsed.diagnostics.first?.try(&.message)
        origins = root_object_origins(parsed)
        inventory = AdamasV2::ProjectFunctionInventory.build(origins)
        lowered = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
        if count == 512
          lowered.success?.should be_true, lowered.unavailable.try(&.diagnostic.message)
          sizes = lowered.program.not_nil!.reachable_bodies.values.to_h { |body| {body.candidate.name, body.tree.stack_object_bytes} }
          sizes.should eq({"f" => 8, "helper" => 4096})
        else
          error = lowered.unavailable.not_nil!.diagnostic
          error.code.no_alloc_unproven?.should be_true, error.message
          error.message.should contain("f -> helper")
          error.message.should contain("storage exceeds 4096 bytes")
        end
      end
    end
  end
end
