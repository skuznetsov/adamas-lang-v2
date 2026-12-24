require "spec"
require "json"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private alias OwnershipCliBridge = AdamasV2::SpecSupport::NativeInstanceBridge

describe "CLI hybrid ownership selection" do
  it "elides proved release ownership while retaining counted debug and GC fallback" do
    pin_src, pin_lib = OwnershipCliBridge.pinned_roots
    crystal = File.join(File.dirname(pin_src), ".build", "crystal")
    root = File.realpath(File.expand_path("../..", __DIR__))
    fixture = File.join(root, "spec/native/fixtures/instance-bridge-thread-publication")
    fallback = File.join(root, "spec/native/fixtures/instance-bridge-recursive-retention")
    manifest = AdamasV2::SpecSupport.toolchain_manifest_path

    OwnershipCliBridge.with_scratch("cli-ownership") do |scratch|
      hybrid = File.join(scratch, "hybrid.json")
      document = JSON.parse(File.read(manifest))
      document["native_instance_runtime"].as_h["profile_id"] = JSON::Any.new("bdwgc-8.2.12-hybrid-arc-v1")
      File.write(hybrid, document.to_json)
      cli = File.join(scratch, "adamas-v2")
      Process.run(crystal, ["build", File.join(root, "bin/adamas-v2.cr"), "-o", cli],
        output: Process::Redirect::Inherit, error: Process::Redirect::Inherit).success?.should be_true

      compile = ->(project : String, profile : String, mode : String, label : String) do
        output = File.join(scratch, label)
        stdout, stderr = IO::Memory.new, IO::Memory.new
        args = [
          "--project-root", project, "--source", "main.cr", "--output-dir", output,
          "--toolchain-manifest", profile, "--target", AdamasV2::PinnedCrystalProfileLock::TARGET,
          "--mode", mode, "--pinned-crystal-authority", OwnershipCliBridge::PINNED_AUTHORITY,
          "--pinned-crystal-src-root", pin_src, "--pinned-crystal-lib-root", pin_lib,
        ]
        Process.run(cli, args, output: stdout, error: stderr).success?.should be_true, stderr.to_s
        response = JSON.parse(stdout.to_s)
        response["status"].as_s.should eq("compiled"), stdout.to_s
        response["executable_path"].as_s
      end

      debug = compile.call(fixture, hybrid, "debug", "debug")
      release = compile.call(fixture, hybrid, "release", "release")
      gc = compile.call(fallback, hybrid, "release", "gc")
      default = compile.call(fixture, manifest, "release", "default")

      document["native_instance_runtime"].as_h["profile_id"] = JSON::Any.new("bdwgc-8.2.12-hybrid-stack-v1")
      stack = File.join(scratch, "stack.json")
      File.write(stack, document.to_json)
      graph = File.join(root, "tools/benchmarks/graph_lifetime")
      executable = compile.call(graph, stack, "release", "stack")
      imports = IO::Memory.new
      Process.run("/usr/bin/nm", ["-u", executable], output: imports).success?.should be_true
      imports.to_s.should contain("_printf")
      imports.to_s.should_not match(/_(?:malloc|free|GC_)/)
      output = IO::Memory.new
      Process.run(executable, output: output).success?.should be_true
      output.to_s.should eq("55\n")

      joined = File.join(root, "spec/native/fixtures/instance-stack-joined")
      worker = compile.call(joined, stack, "release", "stack-joined")
      imports = IO::Memory.new
      Process.run("/usr/bin/nm", ["-u", worker], output: imports).success?.should be_true
      imports.to_s.should contain("_pthread_create")
      imports.to_s.should contain("_pthread_join")
      imports.to_s.should_not match(/_(?:malloc|free|GC_)/)
      output = IO::Memory.new
      Process.run(worker, output: output).success?.should be_true
      output.to_s.should eq("17\n17\n38\n13\n40\n15\n")

      updates = File.join(root, "spec/native/fixtures/instance-heap-update")
      { {stack, "frame"}, {hybrid, "heap"} }.each do |profile, storage|
        program = compile.call(updates, profile, "release", "update-#{storage}")
        symbols = IO::Memory.new
        Process.run("/usr/bin/nm", ["-u", program], output: symbols).success?.should be_true
        symbols.to_s.should contain("_pthread_join")
        symbols.to_s.should_not contain("_GC_")
        symbols.to_s.includes?("_malloc").should eq(storage == "heap")
        symbols.to_s.includes?("_free").should eq(storage == "heap")
        stdout = IO::Memory.new
        Process.run(program, output: stdout).success?.should be_true
        stdout.to_s.should eq("-2147483648\n-2147483646\n-2147483643\n-2147483642\n-2147483637\n107\n")
      end

      calls = File.join(root, "spec/native/fixtures/instance-bridge-field-calls")
      conditional = compile.call(calls, stack, "release", "conditional")
      imports = IO::Memory.new
      Process.run("/usr/bin/nm", ["-u", conditional], output: imports).success?.should be_true
      imports.to_s.should_not match(/_(?:malloc|free|GC_)/)
      output = IO::Memory.new
      Process.run(conditional, output: output).success?.should be_true
      output.to_s.should eq("13\n-4\n40\n40\n6\n42\n")
      conditional_gc = compile.call(calls, stack, "debug", "conditional-gc")

      factory = File.join(root, "spec/native/fixtures/instance-bridge-method-allocation")
      returned = compile.call(factory, stack, "release", "caller-owned")
      imports = IO::Memory.new
      Process.run("/usr/bin/nm", ["-u", returned], output: imports).success?.should be_true
      imports.to_s.should_not match(/_(?:malloc|free|GC_)/)
      output = IO::Memory.new
      Process.run(returned, output: output).success?.should be_true
      output.to_s.should eq("12\n38\n24\n")
      factory_gc = compile.call(factory, stack, "debug", "caller-gc")

      # Inspect actual arm64 allocation arguments. The Int32 object occupies
      # 8 bytes, and counted ARC adds an 8-byte prefix.
      { {debug, "0x10"}, {release, "0x8"} }.each do |executable, size|
        assembly = IO::Memory.new
        Process.run("/usr/bin/otool", ["-tvV", executable], output: assembly).success?.should be_true
        pattern = Regex.new("mov\\s+w0, ##{size}\\n(?:[^\\n]*\\n){0,2}[^\\n]*\\tbl\\s+[^\\n]*_malloc")
        assembly.to_s.scan(pattern).size.should eq(2), assembly.to_s
        result = IO::Memory.new
        Process.run(executable, output: result).success?.should be_true
        result.to_s.should eq("38\n13\n")
      end
      {gc, default, conditional_gc, factory_gc}.each do |executable|
        dependencies = IO::Memory.new
        Process.run("/usr/bin/otool", ["-L", executable], output: dependencies).success?.should be_true
        dependencies.to_s.should contain("@rpath/libgc.1.dylib")
      end
    end
  end
end
