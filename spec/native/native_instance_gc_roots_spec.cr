require "json"
require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private NATIVE_INSTANCE_GC_FIXTURES = File.join(__DIR__, "fixtures", "instance-bridge-gc")

private def run_gc_probe_tool(
  tool : String,
  arguments : Array(String),
  scratch : String,
  environment : Hash(String, String?),
) : Nil
  output = IO::Memory.new
  status = Process.run(tool, arguments, chdir: scratch, env: environment, output: output, error: output)
  status.success?.should be_true, "#{File.basename(tool)} #{status}: #{output}"
end

private def with_gc_probe(fixture : String, &)
  manifest_path = AdamasV2::SpecSupport.toolchain_manifest_path
  runtime = AdamasV2::NativeInstanceRuntimeFacts.load(manifest_path)
  manifest = JSON.parse(File.read(manifest_path))
  environment = {
    "DEVELOPER_DIR" => manifest["sdk"]["developer_dir"].as_s,
    "SDKROOT"       => manifest["sdk"]["path"].as_s,
    "LDFLAGS"       => nil,
    "CPPFLAGS"      => nil,
  }
  clang = manifest["tools"]["clang"]["path"].as_s
  link_arguments = manifest["link_arguments"].as_a.map(&.as_s)
  compile_arguments = link_arguments.reject(&.starts_with?("-fuse-ld="))
  source = File.join(NATIVE_INSTANCE_GC_FIXTURES, "#{fixture}.c")

  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-gc-probe") do |scratch|
    %w(-O0 -O2).each do |optimization|
      object = File.join(scratch, "#{fixture}.o")
      executable = File.join(scratch, "#{fixture}#{optimization}")
      compile = [optimization, "-std=c11", "-fno-lto", "-Wall", "-Wextra", "-Werror"]
      run_gc_probe_tool(
        clang, compile + compile_arguments + ["-c", source, "-o", object], scratch, environment,
      )
      run_gc_probe_tool(
        clang, link_arguments + ["-Wl,-headerpad_max_install_names", object, runtime.library_path, "-o", executable],
        scratch, environment,
      )
      run_gc_probe_tool(
        "/usr/bin/install_name_tool", ["-change", runtime.library_install_name, runtime.library_path, executable],
        scratch, environment,
      )
      yield executable, optimization, scratch
    end
  end
end

describe "Pinned native instance collector" do
  it "distinguishes registration of mapped roots from stores to static roots" do
    with_gc_probe("caller_roots") do |executable, optimization, scratch|
      {
        "rooted"              => "collection preserved 11 37\n",
        "unrooted"            => "collection cleared the first weak link\n",
        "static-unregistered" => "collection preserved 11 37\n",
        "static-drop-store"   => "collection cleared the first weak link\n",
        "static-reuse-slot"   => "collection cleared the first weak link\n",
      }.each do |mode, expected|
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(executable, [mode], chdir: scratch, clear_env: true, output: stdout, error: stderr)
        status.exit_code?.should eq(0), "#{optimization} #{mode} #{status}: #{stderr}"
        stdout.to_s.should eq(expected)
        stderr.to_s.should be_empty
      end
    end
  end

  it "observes automatic collection on success and null on bounded exhaustion" do
    with_gc_probe("allocation_effects") do |executable, optimization, scratch|
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(executable, chdir: scratch, clear_env: true, output: stdout, error: stderr)
      status.exit_code?.should eq(0), "#{optimization} #{status}: #{stderr}"
      stdout.to_s.should eq("instance allocation entered collection and succeeded\n" \
                            "instance allocation returned null with a capped heap\n")
      stderr.to_s.should be_empty
    end
  end
end
