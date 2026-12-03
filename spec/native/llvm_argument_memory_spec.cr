require "json"
require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

private LLVM_ARGUMENT_MEMORY_FIXTURES = File.join(__DIR__, "fixtures", "llvm_argument_memory")

private def run_llvm_argument_memory_command(
  program : String,
  arguments : Array(String),
  scratch : String,
  environment : Hash(String, String?),
) : Nil
  output = IO::Memory.new
  status = Process.run(program, arguments, chdir: scratch, env: environment, output: output, error: output)
  status.success?.should be_true, "#{File.basename(program)} failed: #{output}"
end

describe "LLVM argument memory effects" do
  it "checks tag reloads and catches a false read-only declaration" do
    manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
    sdk = manifest["sdk"]
    environment = {
      "DEVELOPER_DIR" => sdk["developer_dir"].as_s,
      "SDKROOT"       => sdk["path"].as_s,
      "LDFLAGS"       => nil,
      "CPPFLAGS"      => nil,
    }
    tools = manifest["tools"]
    opt = tools["opt"]["path"].as_s
    llc = tools["llc"]["path"].as_s
    clang = tools["clang"]["path"].as_s
    link_arguments = manifest["link_arguments"].as_a.map(&.as_s)
    compile_arguments = link_arguments.reject(&.starts_with?("-fuse-ld="))

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("llvm-argument-memory") do |scratch|
      layout = manifest["native_target_layout"]
      header = <<-LLVM
        target datalayout = "#{layout["llvm_data_layout"].as_s}"
        target triple = "#{layout["normalized_llvm_triple"].as_s}"
        LLVM
      source = File.read(File.join(LLVM_ARGUMENT_MEMORY_FIXTURES, "caller.ll"))
      observer = "declare i32 @observe_variant_tag(ptr)"
      source.lines.count { |line| line == observer }.should eq(1)
      annotated = source.sub(observer, "#{observer} memory(argmem: read)")

      {"plain" => source, "read-only" => annotated}.each do |name, ir|
        File.write(File.join(scratch, "#{name}.ll"), "#{header}\n#{ir}")
        run_llvm_argument_memory_command(
          opt, ["-S", "-passes=default<O2>,verify", "#{name}.ll", "-o", "#{name}.opt.ll"], scratch, environment,
        )
        run_llvm_argument_memory_command(
          llc, ["-filetype=obj", "#{name}.opt.ll", "-o", "#{name}.o"], scratch, environment,
        )
      end

      File.read(File.join(scratch, "plain.opt.ll")).should contain("load i32")
      File.read(File.join(scratch, "read-only.opt.ll")).should_not contain("load i32")

      host = File.join(LLVM_ARGUMENT_MEMORY_FIXTURES, "host.c")
      {"reader" => 0, "writer" => 1}.each do |name, writes|
        arguments = ["-O2", "-fno-lto", "-std=c11", "-Wall", "-Wextra", "-Werror", "-DWRITE_VARIANT_TAG=#{writes}"]
        run_llvm_argument_memory_command(
          clang, arguments + compile_arguments + ["-c", host, "-o", "#{name}.o"], scratch, environment,
        )
      end

      # The mismatched declaration calibrates the C check on the pinned toolchain.
      stale_tag = "tag 1: expected result 10, got 1, observer read 1\n"
      {
        {"reader-plain", "reader.o", "plain.o", 0, ""},
        {"reader-read-only", "reader.o", "read-only.o", 0, ""},
        {"writer-plain", "writer.o", "plain.o", 0, ""},
        {"writer-mislabeled", "writer.o", "read-only.o", 1, stale_tag},
      }.each do |executable, host_object, caller_object, expected_exit, expected_stderr|
        run_llvm_argument_memory_command(
          clang, ["-fno-lto", host_object, caller_object] + link_arguments + ["-o", executable], scratch, environment,
        )
        stderr = IO::Memory.new
        status = Process.run(File.join(scratch, executable), chdir: scratch, env: environment, error: stderr)
        exit_code = status.exit_code?
        outcome = exit_code ? "exited with #{exit_code}" : "terminated with status #{status}"
        exit_code.should eq(expected_exit), "#{executable} #{outcome}: #{stderr}"
        stderr.to_s.should eq(expected_stderr)
      end
    end
  end
end
