require "../support/hosted_cleanup"
require "../support/module_awaits"

private alias ExplainAwaits = AdamasV2::SpecSupport::ModuleAwaits

private module SchedulerExplainSpec
  def self.manifest : String
    File.expand_path("../../tools/native/linux-aarch64.json", __DIR__)
  end

  def self.fixture(name : String) : Hash(String, String)
    root = File.join(__DIR__, "fixtures/hosted_scheduler", name)
    %w(main.adm worker.adm leaf.adm types.adm).to_h do |file|
      {file, File.read(File.join(root, file))}
    end
  end

  def self.compile_project(directory : String, files : Hash(String, String), *, replay = false) : AdamasV2::NativeCompileResult
    files.each { |name, source| File.write(File.join(directory, name), source) }
    root = File.join(directory, "main.adm")
    target = "aarch64-unknown-linux-gnu"
    snapshot = AdamasV2::SpecSupport::HostedCleanup.session(directory, project: true).run(root_path: root, target: target)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    AdamasV2::NativeSliceCompiler.new(manifest, scheduler_replay: replay, scheduler_explain: true)
      .compile(snapshot, File.join(directory, "out"), target, "release")
  end

  def self.record_project(width : Int32) : Hash(String, String)
    fields = Array.new(width) { |i| "@v#{i} : Int32" }.join(", ")
    args = (Array.new(width - 1, "n") << "n + delta").join(", ")
    {
      "types.adm" => <<-ADM,
        export enum Fault
          Bad
        end
        export struct Sample
          def initialize(#{fields})
          end
        end
        ADM
      "worker.adm" => <<-ADM,
        import "./types"
        export async def sample(n : Int32, delta : Int32) : Sample fails Fault no alloc
          Sample.new(#{args})
        end
        ADM
      "main.adm" => <<-ADM,
        import "./types"
        import "./worker"
        fun total() : Int32 no alloc
          scope do
            match await sample(39, 3)
            when ok then 42
            when Fault::Bad then 0
            end
          end
        end
        ADM
    }
  end

  def self.output_files(directory : String) : Array(String)
    return [] of String unless Dir.exists?(directory)

    Dir.children(directory).flat_map do |name|
      path = File.join(directory, name)
      File.directory?(path) ? output_files(path) : [path]
    end
  end

  def self.no_products(result : AdamasV2::NativeCompileResult, output : String) : Nil
    result.executable_path.should be_nil
    result.export_paths.should be_nil
    output_files(output).should be_empty
  end
end

describe "native scheduler explanation" do
  it "reports typed chain widths and keeps saved-handle awaits retained" do
    {false, true}.each do |replay|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduler-explain-records") do |dir|
        result = SchedulerExplainSpec.compile_project(dir, SchedulerExplainSpec.fixture("module_record_await"), replay: replay)
        result.success?.should be_true, result.diagnostic.try(&.message)
        result.diagnostic.should be_nil
        SchedulerExplainSpec.no_products(result, File.join(dir, "out"))

        report = result.explanation.not_nil!
        report.awaits.size.should eq(6)
        report.no_alloc?.should be_true
        report.frame_words.should be > 0
        report.memory.run_bytes.should be > 0
        report.memory.task_bytes.should be > 0
        report.memory.pool_bytes.should eq(4)
        report.memory.frame_capacity_words.should eq(report.frame_words)
        report.memory.task_capacity.should eq(4)
        report.memory.task_bytes.should be < 640
        report.memory.run_bytes.should be < 61_312

        report.awaits.each do |await|
          File.expand_path(await.path).should eq(await.path)
          await.line.should be > 0
          await.column.should be > 0
          await.reason.should match(/[A-Za-z]/)
          await.instances.should be > 0
        end
        private_sites = report.awaits.select { |await| await.decision == "private" }
        retained_sites = report.awaits.select { |await| await.decision == "retained" }
        if replay
          private_sites.should be_empty
          retained_sites.size.should eq(6)
        else
          private_sites.size.should eq(2)
          retained_sites.size.should eq(4)
          private_sites.map { |await| {await.success_words, await.error_words} }
            .should contain({3, 2})
          private_sites.map { |await| {await.success_words, await.error_words} }
            .should contain({3, 6})
          retained_sites.select { |await| await.callee.nil? }.size.should eq(4)
        end
      end
    end
  end

  it "reports a borrowed output as typed I/O with no extra storage at equal frame size" do
    writer = <<-ADM
      fun relay(feed : BorrowedInt32, sink : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 16).uninitialized
        n = await feed.read_into(buffer)
        match await sink.write_all(buffer.slice(1, n - 1))
        when ok(sent) then sent
        when WriteError::Failed(code, sent) then code * 100 + sent
        end
      end
      ADM
    reader = writer.sub("write_all(buffer.slice(1, n - 1))", "read_exactly_into(buffer, buffer.slice(1, n - 1).size)")
      .sub("WriteError::Failed", "ExactReadError::Failed").sub("100 + sent", "100 + sent\n  else -1")
    {false, true}.each do |replay|
      output, input = [writer, reader].map do |source|
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("explain-write") do |dir|
          result = SchedulerExplainSpec.compile_project(dir, {"main.adm" => source}, replay: replay)
          result.success?.should be_true, result.diagnostic.try(&.message)
          SchedulerExplainSpec.no_products(result, File.join(dir, "out"))
          result.explanation.not_nil!
        end
      end
      output.no_alloc?.should be_true
      output.frame_words.should eq(input.frame_words)
      output.memory.task_bytes.should eq(input.memory.task_bytes)
      output.memory.run_bytes.should eq(input.memory.run_bytes)
      site = output.awaits.last
      site.callee.should eq("write_all")
      site.decision.should eq("io")
      site.reason.should contain("descriptor write")
      site.error_type.should eq("WriteError")
      site.success_words.should eq(1)
      site.error_words.should eq(3)
      site.separate_observation?.should be_false
    end
  end

  it "reports same-named serial leaves by source site and static copy count" do
    {false, true}.each do |replay|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduler-explain-serial") do |dir|
        result = SchedulerExplainSpec.compile_project(dir, ExplainAwaits.serial_records, replay: replay)
        result.success?.should be_true, result.diagnostic.try(&.message)
        SchedulerExplainSpec.no_products(result, File.join(dir, "out"))

        report = result.explanation.not_nil!
        report.awaits.size.should eq(5)
        report.awaits.map { |await| {await.path, await.location.start_byte} }.uniq.size.should eq(5)
        report.awaits.map { |await| {await.path, await.line, await.column} }.uniq.size.should eq(5)
        report.awaits.each do |await|
          File.expand_path(await.path).should eq(await.path)
          await.line.should be > 0
          await.column.should be > 0
          await.reason.should match(/[A-Za-z]/)
          await.error_words.should eq(0)
        end
        report.awaits.sum(&.instances).should eq(replay ? 5 : 6)

        same_named = report.awaits.select { |await| await.callee.try(&.split("::").last) == "leaf" }
        same_named.size.should eq(2)
        same_named.map(&.path).uniq.size.should eq(2)
        same_named.map(&.path).map { |path| File.basename(path) }.sort.should eq(["left.adm", "right.adm"])
        same_named.each do |await|
          await.declaration.not_nil!.path.should eq(await.path)
        end

        if replay
          report.awaits.each { |await| await.decision.should eq("retained") }
        else
          report.awaits.each { |await| await.decision.should eq("serial") }
        end
      end
    end
  end

  it "locates a typed-chain suspension in the imported worker, including for its caller" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("explain-nested-blocker") do |dir|
      files = SchedulerExplainSpec.fixture("module_record_await")
      files["leaf.adm"] = files["leaf.adm"].sub("  if x < 0", "  yield_now()\n  if x < 0")
      result = SchedulerExplainSpec.compile_project(dir, files)
      result.success?.should be_true, result.diagnostic.try(&.message)
      calls = result.explanation.not_nil!.awaits.select(&.callee)
      calls.size.should eq(2)
      calls.each do |site|
        site.decision.should eq("retained")
        blocker = site.blockers.not_nil!.first
        blocker.code.should eq(:TypedOperation)
        blocker.reason.should contain("yield_now")
        location = blocker.location.not_nil!
        File.basename(location.path).should eq("leaf.adm")
        location.line.should eq(4)
      end
    end
  end

  it "falls back from a 64-word private frame at 61 result words" do
    {60, 61}.each do |width|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduler-explain-frame") do |dir|
        result = SchedulerExplainSpec.compile_project(dir, SchedulerExplainSpec.record_project(width))
        result.success?.should be_true, result.diagnostic.try(&.message)
        SchedulerExplainSpec.no_products(result, File.join(dir, "out"))

        report = result.explanation.not_nil!
        report.awaits.size.should eq(1)
        await = report.awaits.first
        await.success_words.should eq(width)
        report.memory.frame_capacity_words.should eq(report.frame_words)
        if width == 60
          await.decision.should eq("private")
          report.frame_words.should eq(64)
        else
          await.decision.should eq("retained")
          report.frame_words.should eq(63)
          await.blockers.not_nil!.first.code.should eq(:FrameLimit)
          await.reason.should contain("65")
          await.reason.should contain("64")
        end
      end
    end
  end

  it "does not return a scheduler explanation when source admission refuses" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scheduler-explain-refusal") do |dir|
      files = ExplainAwaits.serial_records
      files["left.adm"] = files["left.adm"].sub("Box.new(n + 2)", "Box.new(opaque())")
      result = SchedulerExplainSpec.compile_project(dir, files)
      result.success?.should be_false
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.to_s.should eq("NoAllocUnproven")
      result.explanation.should be_nil
      SchedulerExplainSpec.no_products(result, File.join(dir, "out"))
    end
  end
end
