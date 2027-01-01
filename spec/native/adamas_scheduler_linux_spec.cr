require "../support/hosted_cleanup"
require "../support/module_awaits"

private alias AwaitProjects = AdamasV2::SpecSupport::ModuleAwaits

private module LinuxSchedulerSpec
  STANDALONE = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/linux/standalone.adm"))
  TIMER      = "fun sentinel() : Int32 no alloc\n sleep_ms(2)\n 42\nend\n"

  def self.manifest(arch : String) : String
    File.expand_path("../../tools/native/linux-#{arch}.json", __DIR__)
  end

  def self.local_profile(dir : String, arch : String) : Tuple(String, JSON::Any)
    document = JSON.parse(File.read(manifest(arch)))
    path = File.join(dir, "tools", "native", "manifest.json")
    Dir.mkdir_p(File.dirname(path))
    oracle = document["oracle_manifest"]["path"].as_s
    Dir.mkdir_p(File.dirname(File.join(dir, oracle)))
    File.copy(File.expand_path("../../#{oracle}", __DIR__), File.join(dir, oracle))
    {path, document}
  end

  def self.compile(directory : String, source : String, arch : String, mode = "debug",
                   *, harness = false, profile = manifest(arch), replay = false, scheduler_profile = false, explain = false) : AdamasV2::NativeCompileResult
    target = "#{arch}-unknown-linux-gnu"
    root = File.join(directory, "main.adm")
    File.write(root, source)
    snapshot = AdamasV2::SpecSupport::HostedCleanup.session(directory).run(root_path: root, target: target)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    AdamasV2::NativeSliceCompiler.new(profile, scheduler_replay: replay, scheduler_profile: scheduler_profile, scheduler_explain: explain).compile(snapshot, File.join(directory, "out"), target, mode, harness: harness)
  end

  def self.generic_module_project : Hash(String, String)
    {
      "types.adm" => <<-ADM,
        export struct Batch(T, N)
          getter values : T[N]
          def initialize(@values : StaticArray(T, N))
          end
        end
        ADM
      "worker.adm" => <<-ADM,
        import "./types"
        export async def sum(batch : Batch(Int32, 2)) : Int32 no alloc
          batch.values[0] + batch.values[1]
        end
        ADM
      "main.adm" => <<-ADM,
        import "./types"
        import "./worker"
        fun total() : Int32 no alloc
          scope do
            batch = Batch(Int32, 2).new(StaticArray(Int32, 2).new(21))
            await sum(batch)
          end
        end
        ADM
    }
  end

  def self.slice_view_project(root_no_alloc : Bool = true) : Hash(String, String)
    root_effect = root_no_alloc ? " no alloc" : ""
    {
      "main.adm" => <<-ADM,
        import "./decoder"

        fun read_second(feed : BorrowedInt32) : Int32#{root_effect}
          buffer = StaticArray(UInt8, 4096).uninitialized
          count = await feed.read_into(buffer, 4096)
          second(buffer.slice(0, count))
        end
        ADM
      "decoder.adm" => <<-ADM,
        export def first(bytes : Slice(UInt8)) : Int32 no alloc
          bytes[0]
        end

        export def second(bytes : Slice(UInt8)) : Int32 no alloc
          first(bytes.slice(1))
        end
        ADM
    }
  end

  def self.slice_refill_project : Hash(String, String)
    files = slice_view_project
    files["main.adm"] = <<-ADM
      import "./decoder"

      fun read_second(feed : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 4096).uninitialized
        count = await feed.read_into(buffer, 4096)
        view = buffer.slice(0, count)
        value = second(view)
        more = await feed.read_into(buffer, 1)
        value + more
      end
      ADM
    files
  end

  def self.nested_refill_project : Hash(String, String)
    files = slice_view_project
    files["main.adm"] = <<-ADM
      import "./decoder"

      fun read_second(feed : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 4096).uninitialized
        count = await feed.read_into(buffer, 4096)
        view = buffer.slice(0, count)
        value = 0
        while count >= 2
          value = second(view)
          more = await feed.read_into(buffer, 1)
          while more > 0
            value += buffer[0]
            more -= 1
            next
          end
          break
        end
        value
      end
      ADM
    files
  end

  def self.scope_refill_project : Hash(String, String)
    files = slice_view_project
    files["main.adm"] = <<-ADM
      import "./decoder"

      fun read_second(feed : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 4096).uninitialized
        count = await feed.read_into(buffer, 4096)
        view = buffer.slice(0, count)
        value = 0
        while count >= 2
          value = second(view)
          more = await feed.read_into(buffer, 1)
          scope do
            scope do
              if more == 0
                scope.cancel
              end
              value += buffer[0]
            end
            break
          end
        end
        value
      end
      ADM
    files
  end

  def self.reachable_refill_project : Hash(String, String)
    files = slice_view_project
    files["main.adm"] = <<-ADM
      import "./decoder"

      fun read_second(feed : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 4096).uninitialized
        count = await feed.read_into(buffer, 4096)
        if count < 2
          return -1
        end
        view = buffer.slice(0, count)
        value = second(view)
        more = await feed.read_into(buffer, 1)
        if false
          value += second(view)
        end
        return value + more
        second(view)
      end
      ADM
    files
  end

  def self.known_refill_project : Hash(String, String)
    files = reachable_refill_project
    files["main.adm"] = files["main.adm"].sub("view = buffer.slice", "enabled = false\nview = buffer.slice")
      .sub("if false", "if enabled")
    files
  end

  def self.refined_refill_project : Hash(String, String)
    files = reachable_refill_project
    files["main.adm"] = files["main.adm"].sub("if false", "if count < 2")
    files
  end

  def self.related_refill_project : Hash(String, String)
    files = reachable_refill_project
    files["main.adm"] = files["main.adm"].sub("feed : BorrowedInt32", "feed : BorrowedInt32, limit : Int32")
      .sub("view = buffer.slice", "if count < limit\nreturn -1\nend\nview = buffer.slice")
      .sub("if false", "if limit > count")
    files
  end

  def self.saved_refill_project : Hash(String, String)
    files = related_refill_project
    files["main.adm"] = files["main.adm"].sub("if count < limit", "too_short = count < limit\nif too_short")
    files
  end

  def self.shadow_refill_project : Hash(String, String)
    files = slice_view_project
    files["main.adm"] = <<-ADM
      import "./decoder"

      fun read_second(feed : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 4096).uninitialized
        count = await feed.read_into(buffer, 4096)
        view = buffer.slice(0, count)
        value = second(view)
        more = await feed.read_into(buffer, 1)
        match more
        when view if view > 0 then value + view
        else value
        end
      end
      ADM
    files
  end

  # One tag, a width-word result, two parameters and one checked sum.
  # The ordinary caller needs only the task ID, tag and result.
  def self.record_project(width : Int32, prelude = "") : Hash(String, String)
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
          #{prelude}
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

  def self.compile_project(directory : String, files : Hash(String, String), arch : String, mode = "debug",
                           *, profile = manifest(arch), replay = false, explain = false) : AdamasV2::NativeCompileResult
    files.each { |name, source| File.write(File.join(directory, name), source) }
    root = File.join(directory, "main.adm")
    target = "#{arch}-unknown-linux-gnu"
    snapshot = AdamasV2::SpecSupport::HostedCleanup.session(directory, project: true).run(root_path: root, target: target)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    AdamasV2::NativeSliceCompiler.new(profile, scheduler_replay: replay, scheduler_explain: explain)
      .compile(snapshot, File.join(directory, "out"), target, mode)
  end

  # Keep a copy of the actual pre-O2 module inside the scratch profile.
  # An unused allocation could disappear under O2, so poison it here.
  def self.observe_ir(dir : String, helper : String? = nil) : Tuple(String, String)
    path, document = local_profile(dir, "aarch64")
    clang = document["tools"]["clang"].as_h
    wrapper = File.join(File.dirname(path), "test-clang")
    ir = File.join(File.dirname(path), "observed.ll")
    File.write(wrapper, <<-SH)
      #!/bin/sh
      set -eu
      "#{clang["path"].as_s}" "$@"
      for output do :; done
      case "$output" in
        */build/scheduled.ll)
          cp "$output" "#{ir}"
          cp "${output%.ll}.c" "#{ir}.c"
          if [ -n "#{helper}" ]; then
            awk '{print} /^define internal .*@#{helper}[(]/ { print "  %unexpected = call ptr @malloc(i64 16)" }
              END { print "declare ptr @malloc(i64)" }' "$output" > "$output.tmp"
            mv "$output.tmp" "$output"
          fi
          ;;
      esac
      SH
    File.chmod(wrapper, 0o700)
    clang["path"] = JSON::Any.new(wrapper)
    clang["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(File.read(wrapper)))
    File.write(path, document.to_json)
    {path, ir}
  end

  def self.step(ir : String) : String
    File.read(ir)[/^define internal [^\n]*@ad_step\(.*?^\}/m]
  end

  def self.dispatch(source : String | Hash(String, String), *, replay = false) : Tuple(String, String, String)
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-elision") do |dir|
      profile, ir = observe_ir(dir)
      result = if source.is_a?(String)
                 compile(dir, source, "aarch64", "release", profile: profile, replay: replay)
               else
                 compile_project(dir, source, "aarch64", "release", profile: profile, replay: replay)
               end
      result.success?.should be_true, result.diagnostic.try(&.message)
      paths = result.export_paths.not_nil!
      check_elf(paths[:object_path], "aarch64", 1)
      {step(ir), Digest::SHA256.hexdigest(File.read(paths[:object_path])), File.read(paths[:header_path])}
    end
  end

  def self.check_elf(path : String, arch : String, kind : Int32) : Nil
    bytes = File.read(path).to_slice
    bytes[0, 7].should eq("\x7fELF\x02\x01\x01".to_slice)
    bytes[16].should eq(kind)
    bytes[18].should eq(arch == "x86_64" ? 62 : 183)
    tools = JSON.parse(File.read(manifest(arch)))["tools"]
    nm = File.join(File.dirname(tools["llc"]["path"].as_s), "llvm-nm")
    log = IO::Memory.new
    Process.run(nm, ["-ju", path], output: log, error: log).success?.should be_true, log.to_s
    log.to_s.strip.should eq(kind == 1 && arch == "aarch64" ? "__stack_chk_guard" : "")
  end
end

describe "Linux scheduler no alloc publication" do
  it "rejects a hidden allocation in the imported generic value path before optimization" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-generic-effect") do |dir|
      profile, _ = LinuxSchedulerSpec.observe_ir(dir, "ad_step")
      result = LinuxSchedulerSpec.compile_project(dir, LinuxSchedulerSpec.generic_module_project,
        "aarch64", "release", profile: profile)
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
      diagnostic.message.should contain("unverified call malloc in ad_step")
      File.exists?(File.join(dir, "out")).should be_false
    end
  end

  {
    "G6e" => LinuxSchedulerSpec.slice_refill_project,
    "G6m" => LinuxSchedulerSpec.nested_refill_project,
    "G6n" => LinuxSchedulerSpec.shadow_refill_project,
    "G6o" => LinuxSchedulerSpec.scope_refill_project,
    "G6p" => LinuxSchedulerSpec.reachable_refill_project,
    "G6q" => LinuxSchedulerSpec.known_refill_project,
    "G6r" => LinuxSchedulerSpec.refined_refill_project,
    "G6s" => LinuxSchedulerSpec.related_refill_project,
    "G6t" => LinuxSchedulerSpec.saved_refill_project,
  }.each do |gate, files|
    it "rejects an injected allocation in the #{gate} refill path before publication" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-slice-refill-effect") do |dir|
        profile, ir = LinuxSchedulerSpec.observe_ir(dir, "ad_step")
        result = LinuxSchedulerSpec.compile_project(dir, files,
          "aarch64", "release", profile: profile)
        LinuxSchedulerSpec.step(ir).includes?("@ad_slice_get(").should be_true
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in ad_step")
        Dir.children(dir).sort.should eq(%w(decoder.adm main.adm tools))
      end
    end

    {"aarch64", "x86_64"}.each do |arch|
      it "proves #{gate} refill after the last imported slice consumer on #{arch}" do
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-slice-refill") do |dir|
          explained = LinuxSchedulerSpec.compile_project(dir, files, arch, "release", explain: true)
          explained.success?.should be_true, explained.diagnostic.try(&.message)
          report = explained.explanation.not_nil!
          report.no_alloc?.should be_true
          report.heap.not_nil!.peak_bytes.should eq(0)

          published = LinuxSchedulerSpec.compile_project(dir, files, arch, "release")
          published.success?.should be_true, published.diagnostic.try(&.message)
          LinuxSchedulerSpec.check_elf(published.export_paths.not_nil![:object_path], arch, 1)
        end
      end
    end
  end

  {"aarch64", "x86_64"}.each do |arch|
    it "proves an imported generic value across a no alloc scheduled entry on #{arch}" do
      files = LinuxSchedulerSpec.generic_module_project
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-generic-module") do |dir|
        explained = LinuxSchedulerSpec.compile_project(dir, files, arch, "release", explain: true)
        explained.success?.should be_true, explained.diagnostic.try(&.message)
        explained.export_paths.should be_nil
        report = explained.explanation.not_nil!
        report.no_alloc?.should be_true
        report.heap.not_nil!.peak_bytes.should eq(0)
        report.buffer_operations.should be_empty

        published = LinuxSchedulerSpec.compile_project(dir, files, arch, "release")
        published.success?.should be_true, published.diagnostic.try(&.message)
        LinuxSchedulerSpec.check_elf(published.export_paths.not_nil![:object_path], arch, 1)
      end
    end

    {
      {"static array specializations", {"static_tile"}},
      {"streaming records", {"record_stream", "record_resume", "record_position"}},
      {"streaming CSV", {"csv_stream", "csv_resume", "csv_capacity"}},
      {"streaming fragments", {"record_fragments", "csv_fragments", "long_fragments"}},
      {"borrowed field and line iteration", {"split_borrowed", "split_stream"}},
    }.each do |label, fixtures|
      it "proves #{label} on #{arch}" do
        fixtures.each do |fixture|
          source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler", "#{fixture}.adm"))
          AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-byte-iteration") do |dir|
            result = LinuxSchedulerSpec.compile(dir, source, arch, "release", explain: true)
            result.success?.should be_true, result.diagnostic.try(&.message)
            report = result.explanation.not_nil!
            report.no_alloc?.should be_true
            report.heap.not_nil!.peak_bytes.should eq(0)
            report.buffer_operations.should be_empty
            published = LinuxSchedulerSpec.compile(dir, source, arch, "release")
            published.success?.should be_true, published.diagnostic.try(&.message)
            LinuxSchedulerSpec.check_elf(published.export_paths.not_nil![:object_path], arch, 1)
          end
        end
      end
    end

    it "proves decimal parsing over borrowed bytes and interned strings on #{arch}" do
      {"parse_borrowed", "decimal_conversion", "parse_numbers"}.each do |fixture|
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler", "#{fixture}.adm"))
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-parse") do |dir|
          result = LinuxSchedulerSpec.compile(dir, source, arch, "release", explain: true)
          result.success?.should be_true, result.diagnostic.try(&.message)
          report = result.explanation.not_nil!
          report.no_alloc?.should be_true
          report.heap.not_nil!.peak_bytes.should eq(0)
          if fixture == "decimal_conversion"
            report.buffer_operations.map(&.bytes_bound).should eq([24])
          elsif fixture == "parse_borrowed"
            report.buffer_operations.should be_empty
          end
          published = LinuxSchedulerSpec.compile(dir, source, arch, "release")
          published.success?.should be_true, published.diagnostic.try(&.message)
          LinuxSchedulerSpec.check_elf(published.export_paths.not_nil![:object_path], arch, 1)
        end
      end
    end

    it "proves bounded formatting with runtime integers and transported floats on #{arch}" do
      decimal = <<-ADM
        fun packet(n : Int32) : Int32 no alloc
          dst = StaticArray(UInt8, 20).uninitialized
          match format_into(dst, n)
          when ok(count)
            first = dst[0]
            match format_into(dst, 18446744073709551615_u64)
            when ok(written) then first + count + written + dst[19]
            when BufferError::TooSmall(required) then 0 - required
            end
          when BufferError::TooSmall(required) then 0 - required
          end
        end
        ADM
      floats = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/fraction_text.adm"))
      { {decimal, [11, 20]}, {floats, [4, 4]} }.each do |source, sizes|
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-format") do |dir|
          result = LinuxSchedulerSpec.compile(dir, source, arch, "release", explain: true)
          result.success?.should be_true, result.diagnostic.try(&.message)
          report = result.explanation.not_nil!
          report.no_alloc?.should be_true
          report.buffer_operations.map(&.bytes_bound).should eq(sizes)
          report.heap.not_nil!.peak_bytes.should eq(0)
          published = LinuxSchedulerSpec.compile(dir, source, arch, "release")
          published.success?.should be_true, published.diagnostic.try(&.message)
          LinuxSchedulerSpec.check_elf(published.export_paths.not_nil![:object_path], arch, 1)
        end
      end
    end

    it "proves bounded UTF-8 and binary replacement on #{arch} in release" do
      source = <<-ADM
        fun convert() : Int32 no alloc
          dst = StaticArray(UInt8, 4096).uninitialized
          match "#{"é" * 2048}".encode_into(dst)
          when ok(n) then n + dst[4095]
          when BufferError::TooSmall(required) then 0 - required
          end
          match {0_u8, 255_u8}.copy_into(dst)
          when ok(n) then n + dst[1]
          when BufferError::TooSmall(required) then 0 - required
          end
        end
        ADM
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-buffer-pairs") do |dir|
        result = LinuxSchedulerSpec.compile(dir, source, arch, "release", explain: true)
        result.success?.should be_true, result.diagnostic.try(&.message)
        result.export_paths.should be_nil
        report = result.explanation.not_nil!
        report.no_alloc?.should be_true
        report.buffer_operations.map(&.bytes_bound).should eq([4096, 2])
        published = LinuxSchedulerSpec.compile(dir, source, arch, "release")
        published.success?.should be_true, published.diagnostic.try(&.message)
        LinuxSchedulerSpec.check_elf(published.export_paths.not_nil![:object_path], arch, 1)
      end
    end
  end

  it "proves direct and late UTF-8 results in AArch64 release objects" do
    # The short direct form previously produced an unprovable cmlt/bsl.
    direct = <<-ADM
      fun packet() : Int32 no alloc
        dst = StaticArray(UInt8, 4).uninitialized
        match "hé".encode_into(dst)
        when ok(n) then n + dst[1]
        when BufferError::TooSmall(required) then 0 - required
        end
      end
      ADM
    late = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/pair_late.adm"))
    { {direct, [3]}, {late, [8, 9]} }.each do |source, bounds|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-encode") do |dir|
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", explain: true)
        result.success?.should be_true, result.diagnostic.try(&.message)
        report = result.explanation.not_nil!
        report.no_alloc?.should be_true
        report.buffer_operations.map(&.bytes_bound).should eq(bounds)
        published = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release")
        published.success?.should be_true, published.diagnostic.try(&.message)
        LinuxSchedulerSpec.check_elf(published.export_paths.not_nil![:object_path], "aarch64", 1)
      end
    end
  end

  it "proves the stack checks of a large AArch64 first-success dispatcher" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-first-success") do |dir|
      source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/first_success.adm"))
      result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release")
      result.success?.should be_true, result.diagnostic.try(&.message)
      LinuxSchedulerSpec.check_elf(result.export_paths.not_nil![:object_path], "aarch64", 1)
    end
  end

  {false, true}.each do |replay|
    it "emits the same AArch64 object and header for async calls and explicit spawn (replay=#{replay})" do
      reference = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/awaiting.adm"))
      source = reference.gsub("\ndef ", "\nasync def ").gsub("= spawn ", "= ")
      source.should contain("async def forward")
      source.should_not contain("spawn ")
      products = {source, reference}.map do |program|
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-async") do |dir|
          result = LinuxSchedulerSpec.compile(dir, program, "aarch64", "release", replay: replay)
          result.success?.should be_true, result.diagnostic.try(&.message)
          paths = result.export_paths.not_nil!
          {Digest::SHA256.hexdigest(File.read(paths[:object_path])), File.read(paths[:header_path])}
        end
      end
      products.first.should eq(products.last)
    end

    it "emits the same AArch64 object and header for await and join (replay=#{replay})" do
      source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/awaiting.adm"))
      source.should contain("= await ")
      source.should contain("match await ")
      source.should contain("try await ")
      reference = source.gsub(/\bawait (\w+)\b/) { |_, m| "#{m[1]}.join" }
      reference.should_not match(/\bawait\b/)
      products = {source, reference}.map do |program|
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-await") do |dir|
          result = LinuxSchedulerSpec.compile(dir, program, "aarch64", "release", replay: replay)
          result.success?.should be_true, result.diagnostic.try(&.message)
          paths = result.export_paths.not_nil!
          {Digest::SHA256.hexdigest(File.read(paths[:object_path])), File.read(paths[:header_path])}
        end
      end
      products.first.should eq(products.last)
    end
  end

  it "removes both native task edges before O2 and leaves replay identical to explicit spawn" do
    source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/elision.adm"))
    reference = source.gsub("async def ", "def ").gsub("await ", "await spawn ")
    {false, true}.each do |replay|
      step, product, header = LinuxSchedulerSpec.dispatch(source, replay: replay)
      ordinary, baseline, original_header = LinuxSchedulerSpec.dispatch(reference, replay: replay)
      header.should eq(original_header)
      ordinary.should contain("@ad_spawn(")
      ordinary.should contain("@ad_join(")
      if replay
        step.should eq(ordinary)
        product.should eq(baseline)
      else
        step.should_not contain("@ad_spawn(")
        step.should_not contain("@ad_join(")
        step.should contain("@llvm.smul.with.overflow.i32(")
        step.should contain("@llvm.sadd.with.overflow.i32(")
        product.should_not eq(baseline)
      end
    end
  end

  it "elides serial scalar and record awaits with same-named private declarations across modules" do
    {AwaitProjects.serial, AwaitProjects.serial_records}.each do |files|
      step = LinuxSchedulerSpec.dispatch(files).first
      replay = LinuxSchedulerSpec.dispatch(files, replay: true).first
      replay.scan("@ad_spawn(").size.should eq(5)
      replay.scan("@ad_join(").size.should eq(5)
      step.should_not match(/@ad_(spawn|join|hold_await)\(/)
      step.scan("@llvm.smul.with.overflow.i32(").size.should eq(1)
      step.scan("@llvm.sadd.with.overflow.i32(").size.should eq(4)
    end
  end

  it "keeps private turns for infallible records and retains any shared worker entry" do
    { {AwaitProjects.parallel_records, 4, 2, 0},
     {AwaitProjects.flag_result, 1, 0, 0},
     {AwaitProjects.shared_record, 5, 2, 1} }.each do |files, original, retained, record_entries|
      step = LinuxSchedulerSpec.dispatch(files).first
      replay = LinuxSchedulerSpec.dispatch(files, replay: true).first
      replay.scan("@ad_spawn(").size.should eq(original)
      step.scan("@ad_spawn(").size.should eq(retained)
      step.scan("@ad_hold_await(").size.should eq(original - retained)
      step.should_not match(/@ad_(hold_typed_await|observe_join)\(/)
      step.scan("@ad_finish_value(").size.should eq(record_entries)
    end
  end

  it "falls back only when the expanded record frame exceeds 64 words" do
    {1, 60, 61, 62}.each do |width|
      step = LinuxSchedulerSpec.dispatch(LinuxSchedulerSpec.record_project(width)).first
      step.scan("@ad_observe_join(").size.should eq(1)
      step.scan("@ad_hold_typed_await(").size.should eq(width <= 60 ? 1 : 0)
      step.scan("@ad_spawn(").size.should eq(width <= 60 ? 0 : 1)
      step.scan("@ad_join(").size.should eq(width <= 60 ? 0 : 1)
    end
  end

  it "retains tasks that yield or use a channel before returning an imported record" do
    {"yield_now()", "gate = Channel(Int32).new(1)\n  gate.send(n)\n  n = gate.receive"}.each do |prelude|
      step = LinuxSchedulerSpec.dispatch(LinuxSchedulerSpec.record_project(1, prelude)).first
      step.scan("@ad_spawn(").size.should eq(1)
      step.should_not contain("@ad_hold_typed_await(")
    end
  end

  it "checks effects in imported constructors and dormant record workers before elision" do
    {true, false}.each do |reachable|
      files = AwaitProjects.serial_records
      if reachable
        files["left.adm"] = files["left.adm"].sub("Box.new(n + 2)", "Box.new(opaque())")
      else
        files["left.adm"] += "\nasync def unused() : Reading\n  Reading.new(opaque(), false, 0)\nend\n"
      end
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-record-effect") do |dir|
        result = LinuxSchedulerSpec.compile_project(dir, files, "aarch64", "release")
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        Dir.children(dir).sort.should eq(files.keys.sort)
      end
    end
  end

  {"parallel_await" => "ad_hold_await", "typed_elision" => "ad_hold_typed_await"}.each do |fixture, hold|
    it "emits the same private turns and object for single-file and imported #{fixture}" do
      flat = File.read(File.join(AwaitProjects::FIXTURES, "#{fixture}.adm"))
      reference = LinuxSchedulerSpec.dispatch(flat)
      step, object, header = LinuxSchedulerSpec.dispatch(AwaitProjects.split(fixture))
      step.scan("@#{hold}(").size.should eq(2)
      step.should eq(reference[0])
      object.should eq(reference[1])
      header.should eq(reference[2])
    end
  end

  it "keeps the other module's private leaf when its caller saves a handle" do
    files = AwaitProjects.serial
    files["main.adm"] = <<-ADM
      import "./left"
      import "./right"
      fun pair(n : Int32) : Int32 no alloc
        scope do
          a = left(n)
          b = right(n, 0)
          (await a) + await b
        end
      end
      ADM
    files["right.adm"] = files["right.adm"].sub("await leaf(n)", "saved = leaf(n)\n    await saved")
    step = LinuxSchedulerSpec.dispatch(files).first
    step.scan("@ad_spawn(").size.should eq(3)
    step.scan("@ad_join(").size.should eq(3)
    step.scan("@ad_hold_await(").size.should eq(1)
    step.scan("@ad_finish_await(").size.should eq(1)
    step.should contain("@llvm.smul.with.overflow.i32(")
    timed = files.merge({"main.adm" => files["main.adm"].sub("a = left", "sleep_ms(1)\n    a = left")})
    ordinary = LinuxSchedulerSpec.dispatch(timed).first
    ordinary.scan("@ad_spawn(").size.should eq(4)
    ordinary.should_not contain("@ad_hold_await(")
  end

  it "keeps each observation and a shared imported entry across a diamond" do
    files = {
      "types.adm" => "export enum Fault\n  Bad(code : Int32)\nend\n",
      "leaf.adm"  => <<-ADM,
        import "./types"
        export async def leaf(n : Int32) : Int32 fails Fault
          if n < 0
            fail => Fault::Bad(n)
          end
          n + 1
        end
        ADM
      "middle.adm" => <<-ADM,
        import "./types"
        import "./leaf"
        export async def middle(n : Int32) : Int32 fails Fault
          scope do
            value = try await leaf(n)
            value * 2
          end
        end
        ADM
      "main.adm" => <<-ADM,
        import "./types"
        import "./leaf"
        import "./middle"
        fun probe(n : Int32) : Int32
          scope do
            saved = leaf(1)
            match await middle(n)
            when ok(value) then value
            when Fault::Bad(code) then code
            end
            match await saved
            when ok(value) then value
            when Fault::Bad(code) then code
            end
          end
        end
        ADM
    }
    step = LinuxSchedulerSpec.dispatch(files).first
    step.scan("@ad_spawn(").size.should eq(1)
    step.scan("@ad_join(").size.should eq(1)
    step.scan("@ad_hold_typed_await(").size.should eq(2)
    step.scan("@ad_observe_join(").size.should eq(3)
    step.scan("@ad_fail_await(").size.should eq(2)
    # These 57 locals fill the original 64-word frame. One more fails before elision.
    locals = (0...57).map { |i| "v#{i} = 1" }.join("\n")
    files["main.adm"] = files["main.adm"].sub("saved =", "#{locals}\n    saved =")
    full = LinuxSchedulerSpec.dispatch(files).first
    full.scan("@ad_spawn(").size.should eq(3)
    full.should_not contain("@ad_hold_typed_await(")
  end

  it "removes typed launches under try await and match await but keeps each observation turn" do
    source = <<-ADM
      enum Fault
        Bad(code : Int32)
      end
      async def leaf(n : Int32) : Int32 fails Fault no alloc
        if n < 0
          fail => Fault::Bad(n)
        end
        n + 1
      end
      async def forward(n : Int32) : Int32 fails Fault no alloc
        scope do
          value = try await leaf(n)
          value * 2
        end
      end
      fun check(n : Int32) : Int32 no alloc
        scope do
          match await forward(n)
          when ok(value) then value
          when Fault::Bad(code) then code
          end
        end
      end
      ADM
    reference = source.gsub("async def ", "def ").gsub("await ", "await spawn ")
    {false, true}.each do |replay|
      step, product, header = LinuxSchedulerSpec.dispatch(source, replay: replay)
      ordinary, baseline, original_header = LinuxSchedulerSpec.dispatch(reference, replay: replay)
      header.should eq(original_header)
      ordinary.scan("@ad_spawn(").size.should eq(2)
      ordinary.scan("@ad_join(").size.should eq(2)
      step.scan("@ad_observe_join(").size.should eq(2)
      if replay
        step.should eq(ordinary)
        product.should eq(baseline)
      else
        step.should_not contain("@ad_spawn(")
        step.should_not contain("@ad_join(")
        step.scan("@ad_hold_typed_await(").size.should eq(2)
        step.scan("@ad_fail_await(").size.should eq(2)
        step.should contain("@llvm.smul.with.overflow.i32(")
        step.should contain("@llvm.sadd.with.overflow.i32(")
        product.should_not eq(baseline)
      end
    end
  end

  it "isolates nested match bindings and stops evaluating arguments on a typed failure" do
    source = <<-ADM
      enum Fault
        Bad(code : Int32)
      end

      async def leaf(n : Int32) : Int32 fails Fault no alloc
        if n < 0
          fail => Fault::Bad(n)
        end
        n - 1
      end

      async def add(n : Int32, extra : Int32) : Int32 fails Fault no alloc
        value = n + extra
        return value
      end

      async def adjust(n : Int32, limit : Int32) : Int32 fails Fault no alloc
        scope do
          match await leaf(n)
          when ok(value)
            result = try await add((try await leaf(value)), limit + 1)
            return result + value
          when Fault::Bad(code) if code == -1 then return 17
          when Fault::Bad(code) then return code
          end
        end
      end

      fun guarded(n : Int32, limit : Int32) : Int32 no alloc
        scope do
          saved = leaf(-8)
          match await saved
          when ok then return -101
          when Fault::Bad(code) then
            if code != -8
              return -102
            end
          end
          answer = 0
          match await adjust(n, limit)
          when ok(value) then answer = value
          when Fault::Bad(code) then answer = code
          end
          match await saved
          when ok then return -103
          when Fault::Bad(code) then return answer + code
          end
        end
      end
      ADM
    step = LinuxSchedulerSpec.dispatch(source).first
    step.scan("@ad_spawn(").size.should eq(1)
    step.scan("@ad_join(").size.should eq(2)
    step.scan("@ad_hold_typed_await(").size.should eq(4)
    step.scan("@ad_observe_join(").size.should eq(6)

    client = <<-C
      #include "scalar_export.h"
      int main(void) {
          struct guarded_result out;
          if (guarded(5, 2, &out) || out.value != 2) return 1;
          if (guarded(-1, 2, &out) || out.value != 9) return 2;
          if (guarded(-2, 2, &out) || out.value != -10) return 3;
          /* The first argument fails only for n == 0 here. */
          if (guarded(0, INT32_MAX, &out) || out.value != -9) return 4;
          return guarded(1, INT32_MAX, &out) != GUARDED_OVERFLOW || out.detail || out.cleanup;
      }
      C
    AdamasV2::SpecSupport::HostedCleanup.check("release", "c", source, client, scheduler_selectors: [] of Int32)

    dead = source.sub("n - 1", "if false\n opaque()\n end\n n - 1")
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(dead, "opaque", "NoAllocUnproven")
  end

  it "retains public typed entries and falls back on recursion, effects or an oversized private frame" do
    worker = <<-ADM
      async def leaf(n : Int32) : Int32 fails Int32 no alloc
        if n < 0
          fail => n
        end
        n + 1 + 1 + 1 + 1
      end

      ADM
    caller = <<-ADM
      fun root() : Int32 no alloc
        scope do
          match await leaf(4)
          when ok(value) then value
          else 0
          end
        end
      end
      ADM
    public = caller.sub("match await leaf(4)", "job = leaf(7)\n match await job\n when ok then 1\n else 0\n end\n match await leaf(4)")
    step = LinuxSchedulerSpec.dispatch(worker + public).first
    step.scan("@ad_spawn(").size.should eq(1)
    step.scan("@ad_join(").size.should eq(1)
    step.scan("@ad_hold_typed_await(").size.should eq(1)
    step.scan("@ad_observe_join(").size.should eq(2)

    locals = (0...59).map { |i| "v#{i} = 1" }.join("\n")
    {worker + caller.sub("match await", "#{locals}\n match await"),
     worker + caller.sub("match await", "sleep_ms(1)\n match await"),
     worker.sub("if n", "yield_now()\n if n") + caller,
     worker.sub("if n", "scope do\n other = leaf(n)\n try await other\n end\n if n") + caller,
     worker.sub("if n", "scope do\n try await leaf(n)\n end\n if n") + caller}.each do |source|
      ordinary = LinuxSchedulerSpec.dispatch(source).first
      ordinary.should_not contain("@ad_hold_typed_await(")
      ordinary.should contain("@ad_spawn(")
      ordinary.should contain("@ad_join(")
    end
  end

  it "fuses both private awaits while keeping the two parallel launches and public joins" do
    source = <<-ADM
      async def leaf(x : Int32) : Int32 no alloc
        x + 1
      end
      async def middle(x : Int32) : Int32 no alloc
        scope do
          (await leaf(x)) * 2
        end
      end
      async def run(x : Int32) : Int32 no alloc
        scope do
          await middle(x)
        end
      end
      fun pair(x : Int32) : Int32 no alloc
        scope do
          first = run(x)
          second = run(3)
          (await first) + await second
        end
      end
      ADM
    reference = source.gsub("async def ", "def ").gsub("= run(", "= spawn run(")
      .gsub("await leaf(", "await spawn leaf(").gsub("await middle(", "await spawn middle(")
    {false, true}.each do |replay|
      step, product, header = LinuxSchedulerSpec.dispatch(source, replay: replay)
      ordinary, baseline, original_header = LinuxSchedulerSpec.dispatch(reference, replay: replay)
      header.should eq(original_header)
      ordinary.scan("@ad_spawn(").size.should eq(4)
      ordinary.scan("@ad_join(").size.should eq(4)
      if replay
        step.should eq(ordinary)
        product.should eq(baseline)
      else
        step.scan("@ad_spawn(").size.should eq(2)
        step.scan("@ad_join(").size.should eq(2)
        step.scan("@ad_hold_await(").size.should eq(2)
        step.should contain("@llvm.smul.with.overflow.i32(")
        step.should contain("@llvm.sadd.with.overflow.i32(")
        product.should_not eq(baseline)
      end
    end
  end

  it "keeps a materialized entry for shared helpers and rejects unsafe worker expansions" do
    leaf = "async def leaf(n : Int32) : Int32 no alloc\n n + 1\nend\n"
    parallel = <<-ADM
      fun pair() : Int32 no alloc
        scope do
          job = spawn do
            scope do
              await leaf(3)
            end
          end
          saved = leaf(5)
          (await job) + await saved
        end
      end
      ADM
    mixed = leaf + parallel
    step = LinuxSchedulerSpec.dispatch(mixed).first
    step.scan("@ad_hold_await(").size.should eq(1)
    step.scan("@ad_spawn(").size.should eq(2)
    step.scan("@ad_join(").size.should eq(2)

    locals = (0...62).map { |i| "v#{i} = 1" }.join("\n")
    full = mixed.sub("n + 1", "n + 1 + 1 + 1").sub("await leaf(3)", "#{locals}\n await leaf(v0)")
    growing = mixed.sub("n + 1", "n + 1 + 1 + 1 + 1").sub("await leaf(3)", "await leaf(3)\n" * 20)
    {mixed.sub("saved = ", "sleep_ms(1)\n saved = "),
     mixed.sub("pair()", "pair(fd : BorrowedInt32)").sub("saved = ", "fd.await_bytes(1)\n saved = "),
     mixed.sub("n + 1", "yield_now()\n n + 1"),
     mixed.sub("n + 1", "scope do\n await leaf(n)\n end"),
     full, growing}.each do |source|
      ordinary = LinuxSchedulerSpec.dispatch(source).first
      ordinary.should_not contain("@ad_hold_await(")
      ordinary.should contain("@ad_spawn(")
      ordinary.should contain("@ad_join(")
    end
  end

  %w(ad_hold_await ad_reserve_await ad_available_id ad_finish_await ad_step).each do |helper|
    it "rejects malloc inside #{helper} on the parallel await path before publication" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-private-effect") do |dir|
        path, ir = LinuxSchedulerSpec.observe_ir(dir, helper)
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/parallel_await.adm"))
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path)
        step = LinuxSchedulerSpec.step(ir)
        step.should contain("@ad_hold_await(")
        step.should contain("@ad_spawn(")
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in #{helper}")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end

  %w(ad_hold_typed_await ad_fail_await ad_observe_join ad_finish_await ad_step).each do |helper|
    it "rejects malloc inside #{helper} on the typed await path before publication" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-typed-await-effect") do |dir|
        path, ir = LinuxSchedulerSpec.observe_ir(dir, helper)
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/typed_elision.adm"))
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path)
        step = LinuxSchedulerSpec.step(ir)
        step.should contain("@ad_hold_typed_await(")
        step.should contain("@ad_observe_join(")
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in #{helper}")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end

  it "rejects an injected allocation in a profile counter before publication" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-profile-effect") do |dir|
      path, ir = LinuxSchedulerSpec.observe_ir(dir, "ad_profile_add")
      source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/profile.adm"))
      result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path, scheduler_profile: true)
      File.read(ir).should contain("call void @ad_profile_add(")
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
      diagnostic.message.should contain("unverified call malloc in ad_profile_add")
      Dir.children(dir).sort.should eq(%w(main.adm tools))
    end
  end

  %w(ad_reactor_close ad_reactor_open ad_reactor_update ad_reactor_change
    ad_reactor_forget ad_reactor_prepare ad_reactor_wait).each do |helper|
    it "rejects malloc inside #{helper} on the Linux readiness path before publication" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-reactor-effect") do |dir|
        path, ir = LinuxSchedulerSpec.observe_ir(dir, helper)
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/profile.adm"))
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path, scheduler_profile: true)
        File.read(ir).should match(/^define internal .*@#{helper}\(/m)
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in #{helper}")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end

  {false, true}.each do |replay|
    {
      {"streaming records", "record_resume", {"ad_record_next", "ad_record_result"}},
      {"streaming CSV", "csv_resume", {"ad_csv_scan", "ad_csv_tail", "ad_csv_field"}},
      {"streaming CSV fragments", "csv_fragments", {"ad_csv_transition", "ad_csv_fragment", "ad_fragment_refill", "ad_fragment_resume"}},
      {"streaming record fragments", "record_fragments", {"ad_record_fragment", "ad_fragment_save"}},
    }.each do |label, fixture, helpers|
      helpers.each do |helper|
        it "rejects a hidden allocation in #{label} via #{helper} (replay=#{replay})" do
          AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-record-effect") do |dir|
            source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler", "#{fixture}.adm"))
            profile, ir = LinuxSchedulerSpec.observe_ir(dir, helper)
            result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: profile, replay: replay)
            if fixture.ends_with?("_fragments")
              LinuxSchedulerSpec.step(ir).should contain("@ad_fragment_scan(")
              File.read(ir).should contain("call void @ad_fragment_refill(")
            else
              LinuxSchedulerSpec.step(ir).should contain("@ad_record_next(")
              File.read(ir).should contain("call void @ad_record_result(")
            end
            diagnostic = result.diagnostic.not_nil!
            diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
            diagnostic.message.should contain("unverified call malloc in #{helper}")
            Dir.children(dir).sort.should eq(%w(main.adm tools))
          end
        end
      end
    end

    it "rejects a hidden allocation in borrowed field and line iteration (replay=#{replay})" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-split-effect") do |dir|
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/split_stream.adm"))
        profile, ir = LinuxSchedulerSpec.observe_ir(dir, "ad_slice_next")
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: profile, replay: replay)
        LinuxSchedulerSpec.step(ir).scan("@ad_slice_next(").size.should eq(2)
        scanner = File.read(ir)[/^define internal [^\n]*@ad_slice_next\(.*?^\}/m]
        scanner.should_not match(/@(?:ad_copy|llvm\.memcpy|llvm\.memmove)\(/)
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in ad_slice_next")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end

  it "passes only two frame words per nested byte slice argument" do
    source = <<-ADM
      def first(bytes : Slice(UInt8)) : Int32 no alloc
        bytes[0]
      end
      def second(bytes : Slice(UInt8)) : Int32 no alloc
        first(bytes.slice(1))
      end
      fun read_second(feed : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 4096).uninitialized
        n = await feed.read_into(buffer)
        second(buffer.slice(0, n))
      end
      ADM
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-slice-frame") do |dir|
      profile, ir = LinuxSchedulerSpec.observe_ir(dir)
      result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: profile)
      result.success?.should be_true, result.diagnostic.try(&.message)
      step = LinuxSchedulerSpec.step(ir)
      step.scan("@ad_buffer_init(").size.should eq(1)
      step.scan("@ad_read_into(").size.should eq(1)
      step.scan("@ad_slice_make(").size.should eq(2)
      step.scan("@ad_slice_get(").size.should eq(1)
      step.scan("@ad_copy(").size.should eq(2)
      step.should_not match(/@(?:ad_spawn|llvm\.memcpy|llvm\.memmove)/)
      generated = File.read("#{ir}.c")
      generated.scan(/ad_copy\(&t->v\[\d+\], buffer, (\d+)\)/).map(&.[1]).should eq(%w(2 2))
    end
  end

  {"module_reports"      => %w(main.adm types.adm decoder.adm),
   "module_async"        => %w(main.adm types.adm decoder.adm worker.adm),
   "module_await"        => %w(main.adm left.adm right.adm),
   "module_record_await" => %w(main.adm types.adm leaf.adm worker.adm)}.each do |fixture, names|
    {false, true}.each do |replay|
      it "checks #{fixture} before optimization and in each ELF object (replay=#{replay})" do
        files = {} of String => String
        names.each do |file|
          source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler", fixture, file))
          # Unannotated callers and callees still pass through the whole-run proof.
          files[file] = replay ? source : source.gsub(" no alloc", "")
        end
        {"x86_64", "aarch64"}.each do |arch|
          {"debug", "release"}.each do |mode|
            AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-module-reports") do |dir|
              result = LinuxSchedulerSpec.compile_project(dir, files, arch, mode, replay: replay)
              result.success?.should be_true, result.diagnostic.try(&.message)
              LinuxSchedulerSpec.check_elf(result.export_paths.not_nil![:object_path], arch, 1)
            end
          end
        end
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-module-effect") do |dir|
          profile, ir = LinuxSchedulerSpec.observe_ir(dir, "ad_step")
          result = LinuxSchedulerSpec.compile_project(dir, files, "aarch64", "release", profile: profile, replay: replay)
          step = LinuxSchedulerSpec.step(ir)
          if fixture == "module_await"
            step.scan("@ad_spawn(").size.should eq(replay ? 5 : 0)
            step.should contain("@llvm.smul.with.overflow.i32(")
          elsif fixture == "module_record_await"
            step.scan("@ad_spawn(").size.should eq(replay ? 3 : 1)
            step.scan("@ad_hold_typed_await(").size.should eq(replay ? 0 : 2)
            widths = step.scan(/@ad_observe_join\([^\n]*i32 noundef (\d+), i32 noundef (\d+)\)/)
            widths.map { |match| {match[1], match[2]} }.sort.should eq([{"3", "2"}, {"3", "6"}])
          else
            step.should contain("@ad_slice_get(")
          end
          diagnostic = result.diagnostic.not_nil!
          diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
          diagnostic.message.should contain("unverified call malloc in ad_step")
          Dir.children(dir).sort.should eq((names + ["tools"]).sort)
        end
      end
    end
  end

  it "publishes imported Slice helpers for Linux targets, modes, and native/replay lowering" do
    files = LinuxSchedulerSpec.slice_view_project
    {false, true}.each do |replay|
      {"x86_64", "aarch64"}.each do |arch|
        {"debug", "release"}.each do |mode|
          AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-imported-slice") do |dir|
            result = LinuxSchedulerSpec.compile_project(dir, files, arch, mode, replay: replay)
            result.success?.should be_true, result.diagnostic.try(&.message)
            LinuxSchedulerSpec.check_elf(result.export_paths.not_nil![:object_path], arch, 1)
          end
        end
      end
    end
  end

  {false, true}.each do |replay|
    it "passes imported Slice metadata as two words without copying bytes in pre-optimization C and IR (replay=#{replay})" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-imported-slice-ir") do |dir|
        profile, ir = LinuxSchedulerSpec.observe_ir(dir)
        result = LinuxSchedulerSpec.compile_project(dir, LinuxSchedulerSpec.slice_view_project,
          "aarch64", "release", profile: profile, replay: replay)
        result.success?.should be_true, result.diagnostic.try(&.message)

        step = LinuxSchedulerSpec.step(ir)
        step.includes?("@ad_slice_make(").should be_true
        step.includes?("@ad_slice_get(").should be_true
        step.includes?("@ad_copy(").should be_true
        ir_metadata_words = step.scan(/call void @ad_copy\(ptr noundef [^,]+, ptr noundef [^,]+, i32 noundef (\d+)\)/).map(&.[1])
        ir_metadata_words.should eq(%w(2 2))
        step.matches?(/@(?:llvm\.memcpy|llvm\.memmove)\(/).should be_false

        generated = File.read("#{ir}.c")
        generated.includes?("ad_slice_make(").should be_true
        generated.includes?("ad_slice_get(").should be_true
        generated.matches?(/\b(?:memcpy|memmove)\s*\(/).should be_false
        metadata_copies = generated.scan(/ad_copy\(&t->v\[\d+\], buffer, (\d+)\)/).map(&.[1])
        metadata_copies.should eq(%w(2 2))
      end
    end
  end

  {false, true}.each do |replay|
    it "rejects an injected allocation in the imported Slice closure before publication (replay=#{replay})" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-imported-slice-effect") do |dir|
        files = LinuxSchedulerSpec.slice_view_project(root_no_alloc: replay)
        control_dir = File.join(dir, "control")
        Dir.mkdir(control_dir)
        control = LinuxSchedulerSpec.compile_project(control_dir, files, "aarch64", "release", replay: replay)
        control.success?.should be_true, control.diagnostic.try(&.message)

        profile, ir = LinuxSchedulerSpec.observe_ir(dir, "ad_step")
        result = LinuxSchedulerSpec.compile_project(dir, files,
          "aarch64", "release", profile: profile, replay: replay)
        LinuxSchedulerSpec.step(ir).includes?("@ad_slice_get(").should be_true
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("ad_step")
        Dir.children(dir).sort.should eq(%w(control decoder.adm main.adm tools))
      end
    end
  end

  { {"from_c", false}, {"from_stream", false}, {"from_stream", true} }.each do |entry, replay|
    it "checks direct byte loads and rejects malloc in the shared decoder for #{entry} (replay=#{replay})" do
      fixtures = File.join(__DIR__, "fixtures/hosted_scheduler/shared_decoder")
      files = {
        "main.adm"    => File.read(File.join(fixtures, "#{entry}.adm")),
        "decoder.adm" => File.read(File.join(fixtures, "decoder.adm")),
      }
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-shared-decoder") do |dir|
        profile, ir = LinuxSchedulerSpec.observe_ir(dir)
        result = LinuxSchedulerSpec.compile_project(dir, files, "aarch64", "release", profile: profile, replay: replay)
        result.success?.should be_true, result.diagnostic.try(&.message)
        step = LinuxSchedulerSpec.step(ir)
        step.includes?("@ad_slice_make(").should be_true
        step.scan(/call void @ad_slice_get\(/).size.should eq(2)
        step.matches?(/@llvm\.mem(?:cpy|move)/).should be_false
        if entry == "from_c"
          module_ir = File.read(ir)
          module_ir.includes?("@ad_borrow_valid(").should be_true
          module_ir.includes?("@ad_buffer_init(").should be_false
          module_ir.matches?(/@llvm\.mem(?:cpy|move)/).should be_false
          getter = module_ir[/^define internal [^\n]*@ad_slice_get\(.*?^\}/m]
          getter.should match(/getelementptr inbounds (?:nuw )?i8,/)
          getter.should contain("load i8,")
        end
      end

      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-decoder-effect") do |dir|
        profile, _ = LinuxSchedulerSpec.observe_ir(dir, "ad_slice_get")
        result = LinuxSchedulerSpec.compile_project(dir, files, "aarch64", "release", profile: profile, replay: replay)
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in ad_slice_get")
        File.exists?(File.join(dir, "out")).should be_false
      end
    end
  end

  %w(ad_slice_make ad_slice_get).each do |helper|
    it "rejects malloc in #{helper} before optimization or publication" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-slice-effect") do |dir|
        path, ir = LinuxSchedulerSpec.observe_ir(dir, helper)
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/slice_reports.adm"))
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path)
        LinuxSchedulerSpec.step(ir).should contain("@#{helper}(")
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in #{helper}")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end

  {"ad_exact_result" => false, "ad_replay_transfer" => true}.each do |helper, replay|
    it "rejects malloc in #{helper} on the exact input path before publication" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-exact-effect") do |dir|
        path, ir = LinuxSchedulerSpec.observe_ir(dir, helper)
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/exact_regions.adm"))
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path, replay: replay)
        LinuxSchedulerSpec.step(ir).should contain("@ad_read_into(")
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in #{helper}")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end

  %w(ad_write_all ad_write_progress ad_write_result ad_replay_write_all).each do |helper|
    it "rejects malloc in #{helper} on the borrowed output path before publication" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-write-effect") do |dir|
        path, ir = LinuxSchedulerSpec.observe_ir(dir, helper)
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/write_all.adm"))
        replay = helper == "ad_replay_write_all"
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path, replay: replay)
        LinuxSchedulerSpec.step(ir).should contain("@ad_write_all(")
        progress = File.read(ir)[/^define internal [^\n]*@ad_write_progress\(.*?^\}/m]
        progress.should contain(replay ? "@ad_replay_write_all(" : "@ad_sys_write(")
        progress.should_not match(/@llvm\.(memcpy|memmove)/)
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in #{helper}")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end

  %w(ad_buffer_init ad_buffer_release ad_buffer_get ad_read_into ad_read_progress ad_replay_read_into).each do |helper|
    it "rejects malloc inside #{helper} on the bounded read_into path before publication" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-read-into-effect") do |dir|
        path, ir = LinuxSchedulerSpec.observe_ir(dir, helper)
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/read_into.adm"))
        replay = helper == "ad_replay_read_into"
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path, replay: replay)
        step = LinuxSchedulerSpec.step(ir)
        step.should contain("@ad_buffer_init(")
        step.should contain("@ad_buffer_get(")
        step.should contain("@ad_read_into(")
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in #{helper}")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end

  it "keeps the scheduler when suspension, handles, recursion or retained slots are possible" do
    worker = "async def one() : Int32 no alloc\n 1\nend\n"
    caller = "fun entry() : Int32 no alloc\n scope do\n await one()\n end\nend\n"
    sibling = worker + caller.sub("await one()", "other = one()\n await one()")
    LinuxSchedulerSpec.dispatch(sibling).first.scan("@ad_spawn(").size.should eq(2)
    {worker.sub(" 1", " sleep_ms(1)\n 1") + caller,
     worker + caller.sub("await one()", "job = one()\n await job"),
     worker.sub(" 1", " scope do\n await one()\n end") + caller,
     worker + caller.sub("await one()", "await one()\n" * 64),
     worker + caller.sub("await one()", "while false\n await one()\n end\n 1"),
     worker + worker.sub("one()", "unused()") + caller}.each do |source|
      step = LinuxSchedulerSpec.dispatch(source).first
      step.should contain("@ad_spawn(")
      step.should contain("@ad_join(")
    end
  end

  it "charges the root task, nested worker scopes and expansion size before eliding" do
    worker = "async def one() : Int32 no alloc\n 1\nend\n"
    caller = "fun entry() : Int32 no alloc\n scope do\n await one()\n end\nend\n"
    full = worker + caller.sub("await one()", "await one()\n" * 63)
    LinuxSchedulerSpec.dispatch(full).first.should_not contain("@ad_spawn(")

    scoped = worker.sub(" 1", " scope do\n 1\n end")
    {63, 64}.each do |depth|
      source = scoped + "fun entry() : Int32 no alloc\n" + "scope do\n" * depth + "await one()\n" + "end\n" * (depth + 1)
      step = LinuxSchedulerSpec.dispatch(source).first
      step.includes?("@ad_spawn(").should eq(depth == 64)
    end

    repeated = worker.sub(" 1", " 1 + 1 + 1 + 1 + 1 + 1") + caller.sub("await one()", "await one()\n" * 6)
    LinuxSchedulerSpec.dispatch(repeated).first.should contain("@ad_spawn(")
  end

  it "bounds expression depth across workers even when every source body is shallow" do
    # Both call graphs fit the task and scope tables. Expanding the second
    # would nest more than 2,600 parentheses in a single expression.
    {0, 42}.each do |groups|
      workers = (0...63).map do |i|
        arg = i == 0 ? "seed" : "await layer#{i - 1}(seed)"
        expression = "(" * groups + arg + ")" * groups
        "async def layer#{i}(seed : Int32) : Int32 no alloc\n scope do\n #{expression}\n end\nend\n"
      end
      source = workers.join + "fun chain(seed : Int32) : Int32 no alloc\n scope do\n await layer62(seed)\n end\nend\n"
      step = LinuxSchedulerSpec.dispatch(source).first
      step.includes?("@ad_spawn(").should eq(groups > 0)
    end
  end

  it "bypasses the outer loop only for native turns without timer or listener arbitration" do
    dir = File.join(__DIR__, "fixtures/hosted_scheduler")
    untimed = File.read(File.join(dir, "profile.adm"))
    LinuxSchedulerSpec.dispatch(untimed).first.should contain("@ad_local_next(")
    LinuxSchedulerSpec.dispatch(untimed, replay: true).first.should_not contain("@ad_local_next(")
    LinuxSchedulerSpec.dispatch(LinuxSchedulerSpec::TIMER).first.should_not contain("@ad_local_next(")
    mux = File.read(File.join(dir, "multiplex.adm"))
    LinuxSchedulerSpec.dispatch(mux).first.should_not contain("@ad_local_next(")
    loops = File.read(File.join(dir, "quantum.adm"))
    LinuxSchedulerSpec.dispatch(loops).first.should contain("@ad_quanta(")
    LinuxSchedulerSpec.dispatch(loops, replay: true).first.should_not contain("@ad_quanta(")
    timed = loops.sub("total = 0", "sleep_ms(1)\n    total = 0")
    LinuxSchedulerSpec.dispatch(timed).first.should_not contain("@ad_quanta(")
  end

  it "initializes only published scheduler storage before admission" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-run-init") do |dir|
      source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/multiplex.adm"))
      profile, ir = LinuxSchedulerSpec.observe_ir(dir)
      result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: profile)
      result.success?.should be_true, result.diagnostic.try(&.message)
      wrapper = File.read(ir)[/^define [^\n]*@multiplex\(.*?^\}/m]
      wrapper.should_not contain("@ad_zero(")
      wrapper.scan("@ad_init(").size.should eq(1)
      wrapper.partition("@ad_execute(").first.should contain("@ad_init(")
    end
  end

  it "bounds private checkpoints across tasks, checked exits and aggregate writes through word 63" do
    loops = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/quantum.adm"))
    high = <<-ADM
      fun high(n : Int32) : Int32 no alloc
        scope do
          child = spawn do
            1
          end
          i = 0
          while i < n
            i += 1
            #{Array.new(59) { |j| "a#{j} = #{j}" }.join("\n")}
            pair = {a0, i}
          end
          child.join
        end
      end
      ADM
    empty = <<-ADM
      fun empty(n : Int32) : Int32 no alloc
        scope do
          spawn do
            1
          end
          while n > 0
            break
          end
          2
        end
      end
      ADM
    # The checked add after join writes word 6 even on overflow. In
    # high, only the second word of the aggregate reaches the last slot.
    [{loops, 2, 5}, {high, 1, 63}, {empty, 0, 0}].each do |source, first, words|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-checkpoint") do |dir|
        profile, ir = LinuxSchedulerSpec.observe_ir(dir)
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: profile)
        result.success?.should be_true, result.diagnostic.try(&.message)
        generated = File.read("#{ir}.c")
        generated.lines.select(&.starts_with?("#define AD_CHECKPOINT_")).should eq([
          "#define AD_CHECKPOINT_FIRST #{first}",
          "#define AD_CHECKPOINT_WORDS #{words}",
        ])
      end
    end
  end

  it "splits at a visible boundary but keeps any crossing private jump in one checkpoint" do
    split = <<-ADM
      async def worker(n : Int32) : Int32 no alloc
        yield_now()
        i = 0
        while i < n
          i += 1
        end
        i
      end

      fun split(n : Int32, x0 : Int32, x1 : Int32, x2 : Int32) : Int32 no alloc
        scope do
          a = worker(n)
          b = worker(n)
          pair = {a.join, b.join}
          x = x0
          y = x1
          x + y
        end
      end
      ADM
    # Without the yield the worker entry jumps straight into its first
    # private assignment from below the proposed cut. Both loop slots
    # must then be covered from that entry as well.
    # A second loop preserves the visible boundary, but now both
    # entries flush the shared locals at slots 1 and 10.
    shared = split.sub("x + y", "while x < x2\n      x += 1\n    end\n    x + y")
    [split, split.sub("yield_now()", ""), shared].each_with_index do |source, i|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-region") do |dir|
        profile, ir = LinuxSchedulerSpec.observe_ir(dir)
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: profile)
        result.success?.should be_true, result.diagnostic.try(&.message)
        generated = File.read("#{ir}.c")
        generated.should contain("#define AD_CHECKPOINT_FIRST 1\n#define AD_CHECKPOINT_WORDS 10\n")
        if i == 0
          generated.should contain("#define AD_REGION_PC 16\n")
          generated.should contain("#define AD_LOW_FIRST 4\n#define AD_LOW_WORDS 7\n")
          generated.should contain("#define AD_HIGH_FIRST 1\n#define AD_HIGH_WORDS 2\n")
        else
          generated.should_not contain("#define AD_REGION_PC ")
          if i == 2
            generated.should contain("ad_flush:\n  t->v[1] = ad_v1;")
            generated.should contain("t->v[10] = ad_v10;\nad_stop:")
          end
        end
      end
    end
  end

  it "classifies every PC and tests only pure mixed exits before a trial" do
    source = <<-ADM
      fun lanes(limit : Int32) : Int32 no alloc
        peer = spawn do
          1
        end
        i = 0
        #{"i += 1\n" * 64}
        while i < limit
          yield_now()
          i += 1
        end
        if i == limit
          i += 1
        else
          yield_now()
        end
        if i > 0 && peer.join > 0
          i += 2
        end
        i + 3
      end
      ADM
    {false, true}.each do |profile|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-span-admission") do |dir|
        path, ir = LinuxSchedulerSpec.observe_ir(dir)
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path, scheduler_profile: profile)
        result.success?.should be_true, result.diagnostic.try(&.message)
        generated = File.read("#{ir}.c")
        gate = generated[/^static int ad_may_span\([^\n]*\) \{\n.*?^\}/m]
        mixed = generated[/^static int ad_mixed_span\([^\n]*\) \{\n.*?^\}/m]
        size = gate[/unsigned pc = \(unsigned\)t->pc;\n  if \(pc >= (\d+)\) return 0;/, 1].to_i
        gate.should contain("switch (pc >> 6)")
        gate.should contain("uint64_t bit = UINT64_C(1) << (pc & 63);")
        gate.should contain("if (allow & bit) return 1;\n  if (!(mixed & bit)) return 0;\n  return ad_mixed_span(t);")
        kinds = Array.new(size, 0)
        gate.scan(/case (\d+): allow = UINT64_C\((\d+)\); mixed = UINT64_C\((\d+)\); break;/) do |row|
          block, allow, test = row[1].to_i, row[2].to_u64, row[3].to_u64
          (allow & test).should eq(0)
          64.times do |i|
            bit = 1_u64 << i
            next if (allow | test) & bit == 0
            kinds[64 * block + i] = (allow & bit) == 0 ? 2 : 1
          end
        end
        step = generated[/^static void ad_step\([^\n]*\) \{\n.*?^\}/m]
        # The loop yields on true. The second branch yields on false.
        branches = step.scan(/case (\d+): \{ t->pc = (.+?) \? \d+ : \d+;/)
        branches.size.should eq(3)
        branches.first[1].to_i.should be >= 64
        kinds.size.should eq(step.scan(/case \d+: \{/).size)
        branches.first(2).each { |branch| kinds[branch[1].to_i].should eq(2) }
        kinds.count(2).should eq(2)
        mixed.should contain("case #{branches[0][1]}: return !(#{branches[0][2]});")
        mixed.should contain("case #{branches[1][1]}: return #{branches[1][2]};")
        # The && edge must write its temporary before testing it, and
        # the final checked sum must keep its ordinary overflow check.
        store = step.match(/case (\d+): \{ t->v\[\d+\] = .*?; t->pc = .*? \?/).not_nil!
        kinds[store[1].to_i].should eq(1)
        sum = step.match(/case (\d+): \{ t->pc = \d+; if \(__builtin_add_overflow\(t->v\[\d+\], 3,/).not_nil!
        kinds[sum[1].to_i].should eq(0)
        mixed.should_not contain("ad_fail(")
        gate.should_not contain("ad_fail(")
      end
    end
  end

  it "omits predicate dispatch when both loop exits can continue privately" do
    source = <<-ADM
      fun lanes(limit : Int32) : Int32 no alloc
        peer = spawn do
          1
        end
        i = 0
        while i < limit
          i += 1
        end
        i += 1
        i + peer.join
      end
      ADM
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-span-direct") do |dir|
      path, ir = LinuxSchedulerSpec.observe_ir(dir)
      result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path)
      result.success?.should be_true, result.diagnostic.try(&.message)
      generated = File.read("#{ir}.c")
      generated.should_not contain("ad_mixed_span")
      generated.should contain("if (allow & bit) return 1;")
    end
  end

  it "keeps the turn for a private identity copy and snapshots overlapping permutations" do
    source = <<-ADM
      fun swap(x : Int32, y : Int32) : Int32 no alloc
        pair = {x, y}
        peer = spawn do
          1
        end
        pair = pair
        pair = {pair[1], pair[0]}
        pair = {pair[0], x}
        i = 0
        while i < x
          i += 1
        end
        pair[0] * 2 + pair[1] + i + peer.join
      end
      ADM
    {false, true}.each do |profile|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-span-frame") do |dir|
        path, ir = LinuxSchedulerSpec.observe_ir(dir)
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path, scheduler_profile: profile)
        result.success?.should be_true, result.diagnostic.try(&.message)
        generated = File.read("#{ir}.c")
        span = generated[/^static int ad_span\([^\n]*\) \{\n.*?^\}/m]
        step = generated[/^static void ad_step\([^\n]*\) \{\n.*?^\}/m]
        step.scan("ad_copy(").size.should eq(4)
        span.scan("ad_copy(").size.should eq(3)
        span.should contain("buffer[0] = t->v[3]; buffer[1] = t->v[2]; ad_copy(&t->v[2], buffer, 2);")
        span.should contain("buffer[0] = t->v[2]; buffer[1] = t->v[0]; ad_copy(&t->v[2], buffer, 2);")
        same = step.match(/case (\d+): \{ t->pc = (\d+); buffer\[0\] = t->v\[2\]; buffer\[1\] = t->v\[3\]; ad_copy\(&t->v\[2\], buffer, 2\);/).not_nil!
        span.should contain("ad_pc#{same[1]}:\n  if (n >= limit) goto ad_stop;\n#if AD_PROFILE\n  lane->trace[n] = pc;\n#endif\n  ++n;\n  { pc = #{same[2]};")
        span.should contain("[[clang::always_inline]] ad_fail(r, AD_OVERFLOW, 0);")
        step.should_not contain("[[clang::always_inline]]")
      end
    end
  end

  it "peels only a unique private read_into continuation from the span selector" do
    source = <<-ADM
      fun scan(feed : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 64).uninitialized
        n = await feed.read_into(buffer)
        scope do
          peer = spawn do
            1
          end
          i = 0
          sum = 0
          while i < n
            byte = buffer[i]
            sum += byte
            i += 1
          end
          sum + peer.join
        end
      end
      ADM
    twice = source.sub("n = await", "await feed.read_into(buffer)\nn = await")
    before_scope = source.sub("n = await", "n = 0\nawait")
    unproved = source.sub("i < n", "i <= n")
    { {source, false}, {source, true}, {twice, false}, {before_scope, false}, {unproved, false} }.each do |program, profile|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-read-resume") do |dir|
        path, ir = LinuxSchedulerSpec.observe_ir(dir)
        result = LinuxSchedulerSpec.compile(dir, program, "aarch64", "release", profile: path, scheduler_profile: profile)
        result.success?.should be_true, result.diagnostic.try(&.message)
        generated = File.read("#{ir}.c")
        span = generated[/^static int ad_span\([^\n]*\) \{\n.*?^\}/m]
        span.should contain("ad_first") unless program == unproved
        if program == source
          resume = generated[/t->pc = (\d+); ad_read_into\(r, t,/, 1]
          span.should contain("if (r->error) return 0;\n  if (pc == #{resume}) goto ad_pc#{resume};\n  switch (pc) {")
          span.should_not contain("case #{resume}:")
          span.should contain("ad_pc#{resume}:\n  if (n >= limit) goto ad_stop;")
        else
          span.should contain("if (r->error) return 0;\n  switch (pc) {")
        end
        span.should contain("default: return 0;")
      end
    end
  end

  it "inlines a checked prefix read into the private span and proves that body before publication" do
    source = <<-ADM
      fun scan(feed : BorrowedInt32, limit : Int32) : Int32 no alloc
        scope do
          child = spawn do
            buffer = StaticArray(UInt8, 64).uninitialized
            n = await feed.read_into(buffer)
            i = 0
            sum = 0
            while i < n
              byte = buffer[i]
              sum += byte
              i += 1
            end
            sum
          end
          i = 0
          while i < limit
            i += 1
          end
          child.join
        end
      end
      ADM
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-private-read") do |dir|
      path, ir = LinuxSchedulerSpec.observe_ir(dir, "ad_span")
      result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path)
      LinuxSchedulerSpec.step(ir).should contain("@ad_buffer_get(")
      span = File.read(ir)[/^define internal [^\n]*@ad_span\(.*?^\}/m]
      span.should_not contain("@ad_buffer_get(")
      span.should_not contain("@ad_buffer_load(")
      span.should contain("load i8,")
      body = File.read("#{ir}.c")[/^static int ad_span\([^\n]*\) \{\n.*?^\}/m]
      # A resumed span may reach the read without crossing the loop guard.
      body.should match(/ad_buffer_load\(r, t, [^\n]+; \}\n  if \(r->error\) goto ad_stop;/)
      guard = body.match(/ad_enter(\d+):\n  if \(t->v\[(\d+)\] < 0 \|\| t->v\[(\d+)\] > t->read_count\) goto ad_pc\1;/)
      guard.should_not be_nil
      # Both a fresh visit from the preheader and a resume at the
      # header must charge the same bound as a fast backedge. The
      # checked fallback must not jump back into its own guard.
      head = guard.not_nil![1]
      cost = body.match(/limit - n >= (\d+)\) goto ad_loop#{head};/).not_nil![1]
      body.should contain("case #{head}: goto ad_first#{head};")
      body.should contain("ad_first#{head}:\n  if (limit - n >= #{cost}) goto ad_enter#{head};\n  if (limit - n >= 2 &&")
      body.should contain("ad_pc#{head}:\n  if (n >= limit) goto ad_stop;")
      body.partition("ad_first#{head}:")[0].should contain("if (pc == #{head}) goto ad_first#{head};")
      read = head.to_i + 1
      body.should contain("case #{read}: goto ad_pc#{read};")
      body.should_not contain("ad_first#{read}:")
      index = guard.not_nil![2]
      bound = guard.not_nil![3]
      body.should contain("#{guard.not_nil![0]}\n  ad_offset = t->v[#{index}] < t->v[#{bound}] ? 4 * t->read_base : 0;")
      fast = body.partition("ad_loop#{guard.not_nil![1]}:")[2]
      fast.should_not contain("ad_buffer_load(")
      # Only the fast increment has crossed the strict comparison. A
      # resumed span may begin at the addition with any signed index.
      trip, _, peer = fast.partition("goto ad_loop#{guard.not_nil![1]};")
      # Keeping a redundant error test here yields the same release
      # object as the checked addition on the regional monitor.
      trip.should match(/ad_v\d+ = ad_v#{index} \+ 1; \}\n  if \(pc == \d+\) goto ad_loop/)
      trip.should_not contain("__builtin_add_overflow(ad_v#{index}, 1,")
      trip.should_not contain("t->read_base")
      # The direct byte load cannot fail. The sum still can.
      load = trip.match(/ad_v(\d+) = \(\(unsigned char \*\)&r->pool\)\[ad_offset \+ ad_v#{index}\]; \}\n  if \(pc == \d+\) goto ad_loop/)
      load.should_not be_nil
      trip.should match(/__builtin_add_overflow\([^\n]+; \}\n  if \(r->error\) goto ad_flush;/)
      # The peer reuses the frame slot in a different loop.
      peer.should contain("__builtin_add_overflow(ad_v#{index}, 1,")
      body.should contain("__builtin_add_overflow(t->v[#{index}], 1,")
      dst = load.not_nil![1]
      # A short entry may retire just the test and read. Neither the
      # copied locals nor the next action are authorized by this check.
      short = body.partition("ad_first#{head}:")[2].partition("ad_pc#{head}:")[0]
      short.should contain("if (limit - n >= 2 && t->v[#{index}] >= 0 && t->v[#{index}] < t->v[#{bound}] && t->v[#{bound}] <= t->read_count) {")
      short.should contain("lane->trace[n] = #{head};\n    lane->trace[n + 1] = #{read};\n#endif\n    n += 2;")
      short.should contain("t->v[#{dst}] = ((unsigned char *)&r->pool)[4 * t->read_base + t->v[#{index}]];\n    pc = #{read + 1};\n    goto ad_pc#{read + 1};")
      body.should contain("ad_pc#{read + 1}:\n  if (n >= limit) goto ad_stop;")
      body.should contain("ad_v#{dst} = t->v[#{dst}];")
      body.partition("ad_flush:")[2].should contain("t->v[#{dst}] = ad_v#{dst};")
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
      diagnostic.message.should contain("unverified call malloc in ad_span")
      Dir.children(dir).sort.should eq(%w(main.adm tools))
    end
  end

  it "keeps checked prefix reads for unproved bounds, writes and side entries" do
    source = <<-ADM
      fun scan(feed : BorrowedInt32, j : Int32) : Int32 no alloc
        buffer = StaticArray(UInt8, 64).uninitialized
        n = await feed.read_into(buffer)
        scope do
          peer = spawn do
            1
          end
          sum = 0
          i = 0
          while i < n
            byte = buffer[i]
            sum += byte
            i += 1
          end
          sum + peer.join
        end
      end
      ADM
    {
      source.sub("i < n", "i <= n"),
      source.sub("buffer[i]", "buffer[j]"),
      source.sub("i += 1", "i -= 1"),
      source.sub("i += 1", "i += 2"),
      source.sub("i += 1", "i = 2147483647\ni += 1"),
      source.sub("i += 1", "n += 1\ni += 1"),
      source.sub("i += 1", "await feed.read_into(buffer)\ni += 1"),
      source.sub("i += 1", "if byte == 0\n  i = -1\nelse\n  i += 1\nend"),
      # The previous loop can jump directly to this header inside ad_span.
      source.sub("while i < n", "while j < 0\n  j += 1\nend\nwhile i < n"),
    }.each do |program|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-checked-prefix") do |dir|
        profile, ir = LinuxSchedulerSpec.observe_ir(dir)
        result = LinuxSchedulerSpec.compile(dir, program, "aarch64", "release", profile: profile)
        result.success?.should be_true, result.diagnostic.try(&.message)
        body = File.read("#{ir}.c")[/^static int ad_span\([^\n]*\) \{\n.*?^\}/m]
        body.should match(/ad_buffer_load\(r, t, [^\n]+; \}\n  if \(r->error\) goto ad_stop;/), program
        body.should_not match(/(?:ad_v\d+|t->v\[\d+\]) \+ 1;/), program
        body.should_not contain(" > t->read_count) goto ad_pc"), program
        body.should_not contain("((unsigned char *)&r->pool)["), program
        body.should_not contain("ad_offset"), program
        body.should_not contain("ad_first"), program
      end
    end
  end

  it "checks the second read and both advances after a proven prefix load" do
    source = <<-ADM
      fun scan(feed : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 64).uninitialized
        n = await feed.read_into(buffer)
        scope do
          peer = spawn do
            1
          end
          i = 0
          while i < n
            byte = buffer[i]
            other = buffer[n]
            i += 1
            i += 1
          end
          i + peer.join
        end
      end
      ADM
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-prefix-twice") do |dir|
      profile, ir = LinuxSchedulerSpec.observe_ir(dir)
      result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: profile)
      result.success?.should be_true, result.diagnostic.try(&.message)
      body = File.read("#{ir}.c")[/^static int ad_span\([^\n]*\) \{\n.*?^\}/m]
      fast = body.partition(" > t->read_count) goto ad_pc")[2]
      fast.should match(/\(\(unsigned char \*\)&r->pool\)\[ad_offset \+ [^\n]+; \}\n  if \(pc == \d+\) goto ad_loop/)
      # The next byte is outside the initialized prefix. It must still
      # stop and publish loop locals on the failing turn.
      fast.should match(/ad_buffer_load\(r, t, [^\n]+; \}\n  if \(r->error\) goto ad_flush;/)
      fast.scan(/__builtin_add_overflow\(ad_v\d+, 1,/).size.should eq(2)
    end
  end

  it "selects a private PC only on span entry, including loop backedges" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-private-span") do |dir|
      source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/quantum.adm"))
      source = source.sub("sum += 2", "if j < seed\n  sum += 2\nelse\n  sum += 1\n  sum += 1\nend")
      profile, ir = LinuxSchedulerSpec.observe_ir(dir)
      result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: profile)
      result.success?.should be_true, result.diagnostic.try(&.message)
      span = File.read(ir)[/^define internal [^\n]*@ad_span\(.*?^\}/m]
      # Only a nonempty span publishes its successor. The ordinary
      # dispatcher still publishes before helpers that can suspend.
      generated = File.read("#{ir}.c")
      body = generated[/^static int ad_span\([^\n]*\) \{\n.*?^\}/m]
      body.scan("t->pc = ").size.should eq(1)
      body.should contain("if (n) t->pc = pc;")
      body.should contain("lane->trace[n] = pc;")
      body.should contain("if (r->error) return 0;")
      checked = body.scan(/__builtin_\w+_overflow/).size
      checked.should be > 0
      body.scan(/if \(r->error\) goto ad_(?:stop|flush);/).size.should eq(checked)
      # Both the guarded tail and faults need the latest loop words.
      # A short span must never enter the scalarized copy by fallthrough.
      body.should contain("ad_flush:")
      jump = body.match(/limit - n >= \d+\) goto ad_enter(\d+);/).not_nil![1]
      entry = body.partition("ad_enter#{jump}:\n")[2].partition("goto ad_loop#{jump};")[0]
      words = entry.scan(/ad_v(\d+) = t->v\[\1\];/).map(&.[1])
      words.should_not be_empty
      loop_body, _, flush = body.partition("ad_flush:")
      fast = loop_body.partition("ad_loop#{jump}:\n")[2]
      fast.should contain("goto ad_flush;")
      fast.should contain("goto ad_pc#{jump};")
      words.each do |word|
        store = "t->v[#{word}] = ad_v#{word};"
        flush.partition("ad_stop:")[0].scan(store).size.should eq(1)
        fast.should contain(store)
        fast.gsub(store, "").should_not contain("t->v[#{word}]")
      end
      generated[/^static void ad_step\([^\n]*\) \{\n.*?^\}/m].should contain("t->pc = ")
      # Only the initial error guard reaches the selector. No direct
      # or conditional loop backedge may re-enter that block.
      selector = span.partition("switch i32").first.scan(/^(\d+):/m).last[1]
      span.scan(/label %#{selector}\b/).size.should eq(1)
      span.scan("switch i32").size.should eq(1)
      # The parent needs six turns. The child needs two tests, the
      # longer of two arms (three or four turns), an increment and a
      # backedge. Charging the shorter arm would overrun the last turn.
      span.should match(/icmp sge i32 %\d+, 6\b/)
      span.should match(/icmp sge i32 %\d+, 9\b/)
      span.partition("switch i32").first.scan(/^  br i1 /m).size.should eq(1)
      span.should contain("@llvm.sadd.with.overflow.i32(")
      span.should_not contain("indirectbr")
    end
  end

  it "rejects an allocation injected into the actual elided dispatcher before publication" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-elided-effect") do |dir|
      path, ir = LinuxSchedulerSpec.observe_ir(dir, "ad_step")
      source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/elision.adm"))
      {false, true}.each do |explain|
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path, explain: explain)
        result.explanation.should be_nil
        LinuxSchedulerSpec.step(ir).should_not contain("@ad_spawn(")
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in ad_step")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end

  %w(ad_init ad_zero ad_channel_new ad_first_success ad_race_decide ad_issue_ticket ad_all_settled ad_then
    ad_as_completed ad_next_completed ad_notify_completed ad_settlement_child ad_settlement_row
    ad_spawn ad_scope_enter ad_scope_leave ad_scope_release ad_scope_abort
    ad_join ad_observe_join ad_finish_error ad_finish_value ad_copy_success ad_result_words ad_step ad_recv ad_receive_closed ad_expire
    ad_mux_arm ad_mux_wait ad_mux_scan ad_mux_schedule ad_watch_io ad_poll ad_execute ad_reject_prefix
    ad_may_span ad_mixed_span ad_span ad_quanta ad_save_lane ad_restore_lane ad_io_turns ad_local_allowed ad_local_next ad_profile_dispatch ad_profile_sample
    ad_replay_poll ad_replay_transfer ad_replay_dispatch).each do |helper|
    it "refuses an allocation in #{helper} before publishing the scheduler" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-race-effect") do |dir|
        path, _ = LinuxSchedulerSpec.observe_ir(dir, helper)
        replay = helper.starts_with?("ad_replay_")
        fixture = case helper
                  when "ad_as_completed", "ad_next_completed", "ad_notify_completed", "ad_settlement_child", "ad_settlement_row"
                    "completions"
                  when "ad_spawn", "ad_scope_enter", "ad_scope_leave", "ad_scope_release", "ad_scope_abort"
                    "regions"
                  when "ad_join", "ad_observe_join", "ad_finish_error"
                    "awaiting"
                  when "ad_finish_value", "ad_copy_success", "ad_result_words"
                    "framed_regions"
                  when "ad_step", "ad_recv", "ad_receive_closed", "ad_expire"
                    "listening"
                  when "ad_channel_new", "ad_mux_arm", "ad_mux_wait", "ad_mux_scan", "ad_mux_schedule", "ad_watch_io", "ad_poll"
                    "multiplex"
                  when "ad_local_allowed", "ad_local_next", "ad_profile_dispatch", "ad_profile_sample", "ad_execute", "ad_reject_prefix"
                    "profile"
                  when "ad_io_turns"
                    "reactor"
                  when "ad_may_span", "ad_mixed_span", "ad_span", "ad_quanta", "ad_save_lane", "ad_restore_lane"
                    "quantum"
                  when "ad_all_settled" then "settled"
                  when "ad_then"        then "continuations"
                  else                       replay ? "first_pipe" : "first_success"
                  end
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler", "#{fixture}.adm"))
        result = LinuxSchedulerSpec.compile(dir, source, "aarch64", "release", profile: path, replay: replay,
          scheduler_profile: helper.in?("ad_profile_dispatch", "ad_profile_sample"))
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
        diagnostic.message.should contain("unverified call malloc in #{helper}")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end

  {"x86_64", "aarch64"}.each do |arch|
    {"debug", "release"}.each do |mode|
      it "publishes only the checked #{arch} object and public header in #{mode}" do
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-scheduler") do |dir|
          source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/heap_probe.adm"))
          result = LinuxSchedulerSpec.compile(dir, source, arch, mode)
          result.success?.should be_true, result.diagnostic.try(&.message)
          Dir.children(File.join(dir, "out")).sort.should eq(%w(scalar_export.h scalar_export.o))
          paths = result.export_paths.not_nil!
          File.read(paths[:header_path]).should contain("struct heap_probe_result")
          LinuxSchedulerSpec.check_elf(paths[:object_path], arch, 1)
        end
      end

      it "proves nested byte slices and typed errors for #{arch} in #{mode}" do
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/slice_reports.adm"))
        {false, true}.each do |replay|
          AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-slice-reports") do |dir|
            result = LinuxSchedulerSpec.compile(dir, source, arch, mode, replay: replay)
            result.success?.should be_true, result.diagnostic.try(&.message)
            LinuxSchedulerSpec.check_elf(result.export_paths.not_nil![:object_path], arch, 1)
          end
        end
      end

      it "proves typed results and bounded reads together for #{arch} in #{mode}" do
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/framed_regions.adm"))
        {false, true}.each do |replay|
          AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-framed-regions") do |dir|
            result = LinuxSchedulerSpec.compile(dir, source, arch, mode, replay: replay)
            result.success?.should be_true, result.diagnostic.try(&.message)
            LinuxSchedulerSpec.check_elf(result.export_paths.not_nil![:object_path], arch, 1)
          end
        end
      end

      it "publishes the bounded read_into buffer object and public header in #{mode}" do
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-read-into") do |dir|
          source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/read_into.adm"))
          result = LinuxSchedulerSpec.compile(dir, source, arch, mode)
          result.success?.should be_true, result.diagnostic.try(&.message)
          paths = result.export_paths.not_nil!
          header = File.read(paths[:header_path])
          header.should contain("struct read_into_result")
          header.should_not contain("site_hits")
          header.should_not contain("ADAMAS_PROFILE_STDIO")
          LinuxSchedulerSpec.check_elf(paths[:object_path], arch, 1)
        end
      end

      it "links a standalone #{arch} worker in #{mode} with and without the test driver" do
        {true, false}.each do |harness|
          AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-standalone") do |dir|
            report = LinuxSchedulerSpec.compile(dir, LinuxSchedulerSpec::STANDALONE, arch, mode, harness: harness, explain: true)
            report.success?.should be_true, report.diagnostic.try(&.message)
            report.explanation.not_nil!.no_alloc?.should be_true
            report.executable_path.should be_nil
            Dir.children(dir).should eq(["main.adm"])
            result = LinuxSchedulerSpec.compile(dir, LinuxSchedulerSpec::STANDALONE, arch, mode, harness: harness)
            result.success?.should be_true, result.diagnostic.try(&.message)
            Dir.children(File.join(dir, "out")).should eq(["program"])
            LinuxSchedulerSpec.check_elf(result.executable_path.not_nil!, arch, 2)
          end
        end
      end
    end

    it "accepts multiword channel traffic without any kernel entries on #{arch}" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-channel") do |dir|
        source = File.read(File.join(__DIR__, "fixtures/hosted_scheduler/messages.adm"))
          .sub(/fun [^\n]+ : Int32\n/) { |line| line.chomp + " no alloc\n" }
        result = LinuxSchedulerSpec.compile(dir, source, arch, "release")
        result.success?.should be_true, result.diagnostic.try(&.message)
        path = result.export_paths.not_nil![:object_path]
        tools = JSON.parse(File.read(LinuxSchedulerSpec.manifest(arch)))["tools"]
        log = IO::Memory.new
        Process.run(tools["llvm_objdump"]["path"].as_s, ["-d", path], output: log).success?.should be_true
        log.to_s.should_not match(/\s(syscall|svc)\b/)
      end
    end

    it "rejects unproven effects, other native lanes, conflicting exports and target drift on #{arch}" do
      source = LinuxSchedulerSpec::TIMER
      {
        {source.sub(" no alloc", ""), "TargetMismatch"},
        {"1 + 2\n", "TargetMismatch"},
        {source.sub("42", "unverified()"), "NoAllocUnproven"},
        {source.sub("sentinel", "read"), "UnsupportedSyntax"},
        {source.sub("sentinel", "template"), "UnsupportedSyntax"},
        {source.sub("sentinel", "r"), "UnsupportedSyntax"},
      }.each do |sample, code|
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-refusal") do |dir|
          result = LinuxSchedulerSpec.compile(dir, sample, arch)
          result.success?.should be_false, sample
          result.diagnostic.not_nil!.code.to_s.should eq(code), result.diagnostic.not_nil!.message
          Dir.children(dir).should eq(["main.adm"])
        end
      end
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-revision") do |dir|
        revision = AdamasV2::SourceRevision.capture(
          AdamasV2::SourceUnitKey.new("linux-spec", "mem://linux/entry.adm", "root"), source.to_slice)
        result = AdamasV2::NativeSliceCompiler.new(LinuxSchedulerSpec.manifest(arch))
          .compile(revision, File.join(dir, "out"), "#{arch}-unknown-linux-gnu")
        result.diagnostic.not_nil!.code.to_s.should eq("TargetMismatch")
        Dir.children(dir).should be_empty
      end
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-mismatch") do |dir|
        other = arch == "x86_64" ? "aarch64" : "x86_64"
        result = LinuxSchedulerSpec.compile(dir, source, arch, profile: LinuxSchedulerSpec.manifest(other))
        result.diagnostic.not_nil!.code.to_s.should eq("TargetMismatch")
        Dir.children(dir).should eq(["main.adm"])
      end
    end

    it "removes the stage if llc emits the wrong ELF machine for #{arch}" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-late-refusal") do |dir|
        path, document = LinuxSchedulerSpec.local_profile(dir, arch)
        llc = document["tools"]["llc"].as_h
        wrapper = File.join(File.dirname(path), "test-llc")
        # Simulate a toolchain regression after IR verification. Write only
        # the e_machine field of the compiler's private output object.
        File.write(wrapper, <<-SH)
          #!/bin/sh
          set -eu
          "#{llc["path"].as_s}" "$@"
          if [ "$1" != "--version" ]; then
            for output do :; done
            case "$output" in
              */build/scheduled.o) printf '\\000\\000' | dd of="$output" bs=1 seek=18 conv=notrunc 2>/dev/null ;;
              *) exit 1 ;;
            esac
          fi
          SH
        File.chmod(wrapper, 0o700)
        llc["path"] = JSON::Any.new(wrapper)
        llc["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(File.read(wrapper)))
        File.write(path, document.to_json)
        {false, true}.each do |explain|
          result = LinuxSchedulerSpec.compile(dir, LinuxSchedulerSpec::TIMER, arch, profile: path, explain: explain)
          result.explanation.should be_nil
          diagnostic = result.diagnostic.not_nil!
          diagnostic.code.to_s.should eq("NoAllocUnproven"), diagnostic.message
          diagnostic.message.should contain("expected ELF64")
          Dir.children(dir).sort.should eq(%w(main.adm tools))
        end
      end
    end

    it "refuses a changed disassembler pin before publishing for #{arch}" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("linux-tools") do |dir|
        path, document = LinuxSchedulerSpec.local_profile(dir, arch)
        document["tools"]["llvm_objdump"].as_h["sha256"] = JSON::Any.new("0" * 64)
        File.write(path, document.to_json)
        result = LinuxSchedulerSpec.compile(dir, LinuxSchedulerSpec::TIMER, arch, profile: path)
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.to_s.should eq("ToolchainMismatch")
        diagnostic.message.should contain("llvm_objdump executable hash")
        Dir.children(dir).sort.should eq(%w(main.adm tools))
      end
    end
  end
end
