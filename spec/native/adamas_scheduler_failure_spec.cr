require "../support/hosted_cleanup"

private JOIN_DECODER = <<-ADM
  enum DecodeError
    Invalid
    Bad(code : Int32)
  end

  def decode(x : Int32) : Int32 fails DecodeError no alloc
    if x == -1
      fail => DecodeError::Invalid
    end
    if x < 0
      fail => DecodeError::Bad(x)
    end
    x + 1
  end
  ADM

private def joined_result(source : String, mode : String) : String
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("joined-result") do |directory|
    root = File.join(directory, "main.adm")
    File.write(root, source)
    snapshot = AdamasV2::SpecSupport::HostedCleanup.session(directory).run(root_path: root)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
    result = compiler.compile(snapshot, File.join(directory, "out"), AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
    result.success?.should be_true, result.diagnostic.try(&.message)
    log = IO::Memory.new
    Process.run(result.executable_path.not_nil!, output: log, error: log).success?.should be_true, log.to_s
    log.to_s
  end
end

describe "typed scheduler failures" do
  {"debug", "release"}.each do |mode|
    it "matches the scalar failure channel for success, unit and payload errors in #{mode}" do
      {41 => 42, -1 => 17, -73 => -73}.each do |input, expected|
        source = <<-ADM
          #{JOIN_DECODER}
          match decode(#{input})
          when ok(value) then value
          when DecodeError::Invalid then 17
          when DecodeError::Bad(code) then code
          end
          ADM
        direct = joined_result(source, mode)
        direct.should eq("VALUE #{expected}\n")
        forked = source.sub("match decode(#{input})", "job = spawn decode(#{input})\nmatch job.join")
        joined_result(forked, mode).should eq(direct)
      end
    end

    it "checks failure transport, unwinding and runtime statuses in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler/typed_join")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read("#{path}.adm"), File.read("#{path}.c"),
        scheduler_selectors: [] of Int32)
    end

    it "closes a transferred writer on either outcome before the parent reads EOF in #{mode}" do
      path = File.join(__DIR__, "fixtures/hosted_scheduler/typed_pipe")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", File.read("#{path}.adm"), File.read("#{path}.c"),
        scheduler_selectors: [362, 363, 396, 397, 399, 406, 417])
    end
  end

  it "widens a propagated error by nominal identity and keeps a typed channel handle" do
    source = <<-ADM
      #{JOIN_DECODER}
      enum Other
        Bad(code : Int32)
      end
      def forward() : Int32 fails Other | DecodeError
        job = spawn decode(-42)
        try job.join
      end
      scope do
        handles = Channel(Task(DecodeError | Other)).new(1)
        task = spawn forward()
        handles.send(task)
        match handles.receive.join
        when ok(value) then value
        when Other::Bad(code) then code
        when DecodeError::Invalid then 0
        when DecodeError::Bad(code) if code < 0 then 0 - code
        when DecodeError::Bad(code) then 0
        end
      end
      ADM
    joined_result(source, "release").should eq("VALUE 42\n")
  end

  it "remaps an error set when propagation changes the tag order and payload width" do
    source = <<-ADM
      #{JOIN_DECODER}
      enum Extra
        Bad(code : Int32)
      end
      enum Bigger
        Bad(left : Int32, right : Int32)
      end
      def choose() : Int32 fails (Extra | DecodeError)
        fail => Extra::Bad(42)
      end
      def widen() : Int32 fails DecodeError | Bigger | Extra
        child = spawn choose()
        try child.join
      end
      job = spawn widen()
      match job.join
      when ok then 0
      when Bigger::Bad(a, b) then 1
      when DecodeError::Invalid then 2
      when DecodeError::Bad(code) then 3
      when Extra::Bad(code) then code
      end
      ADM
    joined_result(source, "release").should eq("VALUE 42\n")
  end

  it "preserves a false error through an unannotated forwarding worker" do
    source = <<-ADM
      def refuse() : Int32 fails Bool no alloc
        fail => false
      end
      def forward() : Int32 fails Bool
        child = spawn refuse()
        try child.join
      end
      job = spawn forward()
      match job.join
      when ok then 1
      when true then 2
      when false then 42
      end
      ADM
    joined_result(source, "debug").should eq("VALUE 42\n")
  end

  it "distinguishes equal Int32 payloads on opposite channels" do
    source = <<-ADM
      def same(okay : Bool) : Int32 fails Int32 no alloc
        if okay
          return 21
        end
        fail => 21
      end
      good = spawn same(true)
      bad = spawn same(false)
      n = 0
      match good.join
      when ok(value) then n = value
      else n = 100
      end
      match bad.join
      when ok then 0
      when 21 then n + 21
      else 1
      end
      ADM
    joined_result(source, "debug").should eq("VALUE 42\n")
  end

  {
    {"job.join", "requires match or try"},
    {"x = job.join\n42", "requires match or try"},
    {"job.join_for(1, 42)", "untimed join"},
    {"try job.join", "enclosing fallible worker"},
    {"match job.join\nwhen ok then 1\nwhen DecodeError::Invalid then 2\nend", "non-exhaustive"},
    {"match job.join\nwhen DecodeError::Invalid then 1\nelse 2\nend", "exhaustive ok"},
    {"match job.join\nwhen ok(n) if n > 0 then n\nelse 0\nend", "exhaustive ok"},
    {"match job.join\nwhen ok(n) then n\nwhen ok then 2\nelse 0\nend", "unreachable"},
    {"match job.join\nwhen ok(value) then value = 1\nelse 0\nend", "read-only"},
    {"match job.join\nwhen ok(check?) then 1\nelse 0\nend", "expected a name"},
    {"match job.join\nwhen ok(opaque()) then 1\nelse 0\nend", "expected a name"},
    {"match job.join\nwhen ok then 1\nwhen Other::Bad then 2\nelse 0\nend", "wrong enum type"},
    {"ch = Channel(Task).new(1)\nch.send(job)\n0", "expected Task"},
    {"ch = Channel(Task(Other)).new(1)\nch.send(job)\n0", "expected Task(Other)"},
    {"scope do\n job = spawn decode(41)\nend\n0", "outside its task scope"},
    {"spawn decode(41)\n0", "cannot be discarded"},
  }.each do |body, reason|
    it "rejects #{body.lines.first} (#{reason}) before publication" do
      source = "#{JOIN_DECODER}\nenum Other\n Bad\nend\njob = spawn decode(41)\n#{body}\n"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, reason)
    end
  end

  {
    {"def bad() : Int32 fails Other\n fail => DecodeError::Invalid\nend", "expected Other"},
    {"def bad() : Int32 fails Other\n job = spawn decode(41)\n try job.join\nend", "expected Other"},
    {"def bad() : Int32 fails Other\n job = spawn do\n  1\n end\n try job.join\nend", "requires a fallible join"},
    {"enum Leaked\n Work(job : Task)\nend\ndef bad() : Int32 fails Leaked\n 1\nend", "declared enum error set"},
    {"def bad() : Int32 fails Channel(Int32)\n 1\nend", "declared enum error set"},
    {"def bad() : Int32 fails Other | Other\n 1\nend", "declared enum error set"},
    {"def bad() : Int32 fails Other | Bool\n 1\nend", "declared enum error set"},
    {"alias Alias = Other\ndef bad() : Int32 fails Alias\n 1\nend", "declared enum error set"},
    {"enum Int8\n Bad\nend\ndef bad() : Int32 fails Int8\n 1\nend", "declared enum error set"},
  }.each do |extra, reason|
    it "checks every worker signature and body (#{reason})" do
      source = "#{JOIN_DECODER}\nenum Other\n Bad\nend\n#{extra}\nyield_now()\n0\n"
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, reason)
    end
  end

  it "proves effects even in a dead failure operand and an unreachable recovery arm" do
    worker = JOIN_DECODER.sub("if x < 0", "if false").sub("DecodeError::Bad(x)", "DecodeError::Bad(opaque())")
    recovery = "job = spawn decode(41)\nmatch job.join\nwhen ok(n) then n\nelse opaque()\nend"
    {"#{worker}\nyield_now()\n0\n", "#{JOIN_DECODER}\n#{recovery}\n"}.each do |source|
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "opaque", "NoAllocUnproven")
    end
  end
end
