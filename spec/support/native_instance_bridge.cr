require "file_utils"
require "json"
require "random/secure"

module AdamasV2
  module SpecSupport
    module NativeInstanceBridge
      PINNED_AUTHORITY = File.realpath(File.expand_path("../compiler/fixtures/pinned-crystal-profile/source-authority-v1.json", __DIR__))
      PINNED_TARGET    = PinnedCrystalProfileLock::TARGET

      def self.pinned_roots : Tuple(String, String)
        entries = ENV.fetch("CRYSTAL_PATH", "").split(':').map { |path| File.expand_path(path) }
        pin_src = entries.find do |path|
          File.basename(path) == "src" &&
            File.file?(File.join(path, "primitives.cr")) &&
            File.file?(File.join(path, "kernel.cr"))
        end
        pin_lib = entries.find do |path|
          File.basename(path) == "lib" && File.directory?(path)
        end
        raise "CRYSTAL_PATH must include pinned source and library roots" unless pin_src && pin_lib
        {File.realpath(pin_src.not_nil!), File.realpath(pin_lib.not_nil!)}
      end

      def self.pinned_environment : PinnedCrystalSourceEnvironment
        pin_src, pin_lib = pinned_roots
        result = PinnedCrystalSourceEnvironment.load(PINNED_AUTHORITY, PINNED_TARGET, pin_src, pin_lib)
        raise "pinned Crystal source environment was rejected" unless result.is_a?(PinnedCrystalSourceEnvironment)
        result.as(PinnedCrystalSourceEnvironment)
      end

      def self.with_scratch(prefix : String, &block : String -> T) : T forall T
        unless prefix.matches?(/\A[a-zA-Z0-9_-]+\z/)
          raise "scratch prefix contains unsupported characters"
        end

        temp_parent = File.realpath(ENV.fetch("TMPDIR"))
        root = nil.as(String?)
        identity = nil.as(File::Info?)
        8.times do
          candidate = File.join(temp_parent, "#{prefix}-#{Random::Secure.rand(UInt64).to_s(16)}")
          begin
            Dir.mkdir(candidate, 0o700)
          rescue File::AlreadyExistsError
            next
          end
          root = File.realpath(candidate)
          identity = File.info(candidate, false)
          break
        end
        raise "could not reserve an owned scratch directory" unless root && identity
        scratch = root.not_nil!
        original = identity.not_nil!
        unless File.realpath(File.dirname(scratch)) == temp_parent && !File.symlink?(scratch)
          raise "scratch directory escaped TMPDIR or became a symlink"
        end

        begin
          yield scratch
        ensure
          current = File.info?(scratch, false)
          unless current && current.directory? && !current.symlink? && original.same_file?(current)
            raise "refusing to remove a changed scratch directory"
          end
          FileUtils.rm_rf(scratch)
        end
      end

      def self.run_pinned(
        project_root : String,
        source : String = "main.cr",
      ) : NamedTuple(success: Bool, exit_code: Int32, stdout: String, stderr: String)
        pin_src, _pin_lib = pinned_roots
        source_root = File.realpath(File.expand_path("..", pin_src))
        crystal = File.join(source_root, ".build", "crystal")
        unless File.file?(crystal) && (File.info(crystal).permissions.value & 0o111) != 0
          raise "pinned Crystal executable is unavailable under the CRYSTAL_PATH source root"
        end

        project = File.realpath(project_root)
        entrypoint = File.realpath(File.expand_path(source, project))
        unless entrypoint.starts_with?(project + File::SEPARATOR)
          raise "pinned oracle entrypoint escapes its fixture root"
        end

        inherited_path = ENV.fetch("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
        child_path = (["/opt/homebrew/bin"] + inherited_path.split(':')).uniq.join(':')
        child_env = {
          "PATH"              => child_path,
          "CRYSTAL_PATH"      => ENV.fetch("CRYSTAL_PATH"),
          "HOME"              => ENV.fetch("HOME"),
          "TMPDIR"            => ENV.fetch("TMPDIR"),
          "TMP"               => ENV.fetch("TMP", ENV.fetch("TMPDIR")),
          "TEMP"              => ENV.fetch("TEMP", ENV.fetch("TMPDIR")),
          "CRYSTAL_CACHE_DIR" => ENV.fetch("CRYSTAL_CACHE_DIR"),
          "XDG_CACHE_HOME"    => ENV.fetch("XDG_CACHE_HOME"),
          "LANG"              => ENV.fetch("LANG", "C"),
          "LC_ALL"            => ENV.fetch("LC_ALL", "C"),
        }
        {"SDKROOT", "MACOSX_DEPLOYMENT_TARGET"}.each do |key|
          if value = ENV[key]?
            child_env[key] = value
          end
        end

        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(
          crystal,
          ["run", entrypoint],
          env: child_env,
          clear_env: true,
          chdir: project,
          output: stdout,
          error: stderr,
        )
        {
          success:   status.success?,
          exit_code: status.exit_code,
          stdout:    stdout.to_s,
          stderr:    stderr.to_s,
        }
      end

      def self.verify_strict_signature(path : String) : NamedTuple(success: Bool, exit_code: Int32, stdout: String, stderr: String)
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(
          "/usr/bin/codesign",
          ["--verify", "--strict", "--verbose=2", path],
          output: stdout,
          error: stderr,
        )
        {
          success:   status.success?,
          exit_code: status.exit_code,
          stdout:    stdout.to_s,
          stderr:    stderr.to_s,
        }
      end

      def self.compile_probe_host(scratch : String, fixture : String, manifest_path : String) : String
        manifest = JSON.parse(File.read(manifest_path))
        sdk = manifest["sdk"]
        environment = {
          "DEVELOPER_DIR" => sdk["developer_dir"].as_s,
          "SDKROOT"       => sdk["path"].as_s,
          "LDFLAGS"       => nil,
          "CPPFLAGS"      => nil,
        }
        target = manifest["link_arguments"].as_a.map(&.as_s).reject(&.starts_with?("-fuse-ld="))
        object = File.join(scratch, "probe_host.o")
        arguments = %w(-O2 -std=c11 -fno-lto -Wall -Wextra -Werror) + target + ["-c", fixture, "-o", object]
        diagnostic = IO::Memory.new
        status = Process.run(manifest["tools"]["clang"]["path"].as_s, arguments, env: environment, output: diagnostic, error: diagnostic)
        raise "compile instance probe host #{status}: #{diagnostic}" unless status.success?
        object
      end
    end
  end
end
