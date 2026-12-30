require "./hosted_cleanup"

module AdamasV2::SpecSupport::SharedDecoder
  ALLOCATOR_IMPORT = /(?:^|_)(?:malloc|calloc|realloc|free|posix_memalign|aligned_alloc|valloc|memalign)(?:$|_)/

  def self.check(mode : String, fixture_directory : String) : Nil
    manifest_path = AdamasV2::SpecSupport.toolchain_manifest_path
    fixture_directory = File.expand_path(fixture_directory)
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("shared-decoder") do |directory|
      project = File.join(directory, "project")
      Dir.mkdir(project)
      {"decoder.adm", "from_c.adm", "from_stream.adm"}.each do |name|
        File.copy(File.join(fixture_directory, name), File.join(project, name))
      end

      session = AdamasV2::SpecSupport::HostedCleanup.session(project, project: true)
      host = compile(session, manifest_path, project, "from_c.adm", File.join(directory, "host"), mode)
      stream = compile(session, manifest_path, project, "from_stream.adm", File.join(directory, "stream"), mode)
      replay = compile(session, manifest_path, project, "from_stream.adm", File.join(directory, "replay"), mode, replay: true)

      host_header = File.join(File.dirname(host[:header_path]), "host_export.h")
      replay_header = File.join(File.dirname(replay[:header_path]), "replay_export.h")
      File.rename(host[:header_path], host_header)
      File.rename(replay[:header_path], replay_header)
      host = {object_path: host[:object_path], header_path: host_header}
      replay = {object_path: replay[:object_path], header_path: replay_header}
      File.file?(host[:header_path]).should be_true
      File.file?(replay[:header_path]).should be_true
      {host, stream, replay}.each { |paths| assert_no_allocator_imports(paths[:object_path], manifest_path) }

      manifest = JSON.parse(File.read(manifest_path))
      sdk = manifest["sdk"]
      clang = manifest["tools"]["clang"]["path"].as_s
      link_arguments = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path="))
      environment = {"DEVELOPER_DIR" => sdk["developer_dir"].as_s, "SDKROOT" => sdk["path"].as_s}
      harness = File.join(fixture_directory, "parity.c")
      interposer = File.join(File.dirname(fixture_directory), "heap_observe.c")
      executable = File.join(directory, "parity")
      interposer_log = IO::Memory.new
      arguments = link_arguments + %w(-std=c11 -Wall -Wextra -Werror) +
                  ["-I", File.dirname(host[:header_path]), "-I", File.dirname(stream[:header_path]),
                   "-I", File.dirname(replay[:header_path]), harness, "-x", "none",
                   host[:object_path], stream[:object_path], replay[:object_path], "-o", executable]

      interposer_path = File.join(directory, "heap_observe.dylib")
      interposer_arguments = link_arguments + %w(-std=c11 -Wall -Wextra -Werror -dynamiclib) +
                             [interposer, "-o", interposer_path]
      Process.run(clang, interposer_arguments, env: environment, output: interposer_log, error: interposer_log).success?.should be_true, interposer_log.to_s
      arguments << interposer_path
      link_log = IO::Memory.new
      Process.run(clang, arguments, env: environment, output: link_log, error: link_log).success?.should be_true, link_log.to_s

      run_log = IO::Memory.new
      status = Process.run(executable, output: run_log, error: run_log)
      status.success?.should be_true, "parity harness exited #{status}: #{run_log}"
      run_log.to_s.should eq("")
    end
  end

  private def self.compile(
    session : AdamasV2::CompileSession,
    manifest_path : String,
    project : String,
    root_name : String,
    output_directory : String,
    mode : String,
    *,
    replay : Bool = false,
  ) : NamedTuple(object_path: String, header_path: String)
    compiler = AdamasV2::NativeSliceCompiler.new(manifest_path, scheduler_replay: replay)
    product = AdamasV2::ProductCompiler.new(session: session, native_compiler: compiler).compile(
      root_path: File.join(project, root_name), output_directory: output_directory,
      target: AdamasV2::PinnedCrystalProfileLock::TARGET, mode: mode,
    )
    product.compiled?.should be_true, product.native_result.try(&.diagnostic).try(&.message) ||
                                      product.snapshot.diagnostics.first?.try(&.message)
    paths = product.native_result.not_nil!.export_paths.not_nil!
    File.file?(paths[:object_path]).should be_true
    File.file?(paths[:header_path]).should be_true
    paths
  end

  private def self.assert_no_allocator_imports(object_path : String, manifest_path : String) : Nil
    manifest = JSON.parse(File.read(manifest_path))
    nm = File.join(File.dirname(manifest["tools"]["clang"]["path"].as_s), "llvm-nm")
    imports = IO::Memory.new
    Process.run(nm, ["-u", "-j", object_path], output: imports).success?.should be_true, imports.to_s
    allocator_imports = imports.to_s.lines.map(&.strip).select { |symbol| symbol.matches?(ALLOCATOR_IMPORT) }
    allocator_imports.should be_empty, "published no alloc object imports allocator symbols: #{allocator_imports.join(", ")}"
  end
end
