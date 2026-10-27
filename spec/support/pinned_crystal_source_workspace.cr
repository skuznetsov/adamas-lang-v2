require "file_utils"
require "random/secure"
require "../../src/adamas_v2"

module AdamasV2
  module SpecSupport
    PINNED_CRYSTAL_FIXTURE_ROOT               = File.join(__DIR__, "..", "compiler", "fixtures", "pinned-crystal-profile")
    PINNED_CRYSTAL_AUTHORITY                  = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "source-authority-v1.json")
    PINNED_CRYSTAL_MUTEX                      = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "sync", "mutex.cr")
    PINNED_CRYSTAL_MU                         = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "sync", "mu.cr")
    PINNED_CRYSTAL_NETINET_IN                 = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "lib_c", "wasm32-wasi", "c", "netinet", "in.cr")
    PINNED_CRYSTAL_NETINET_TCP                = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "lib_c", "wasm32-wasi", "c", "netinet", "tcp.cr")
    PINNED_CRYSTAL_SANITIZE_SOURCE            = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "lib", "sanitize", "src", "sanitize.cr")
    PINNED_CRYSTAL_SANITIZE_HTML              = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "lib", "sanitize", "src", "policy", "html_sanitizer.cr")
    PINNED_CRYSTAL_SANITIZE_TEXT              = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "lib", "sanitize", "src", "policy", "text.cr")
    PINNED_CRYSTAL_SANITIZE_WHITELIST         = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "lib", "sanitize", "src", "policy", "whitelist.cr")
    PINNED_CRYSTAL_SANITIZE_SAFELIST          = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "lib", "sanitize", "src", "policy", "html_sanitizer", "safelist.cr")
    PINNED_CRYSTAL_SANITIZE_PROCESSOR         = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "lib", "sanitize", "src", "processor.cr")
    PINNED_CRYSTAL_SANITIZE_EMPTY_GLOB        = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "lib", "sanitize", "scripts", "generate-docs.sh")
    PINNED_CRYSTAL_TARGET                     = "aarch64-apple-darwin25.6.0"
    PINNED_CRYSTAL_AUTHORITY_SHA256           = "65476cf9ba0e191bd13540b7c6ee94373e98d08c15b0494211d6c111374f19f0"
    PINNED_CRYSTAL_MUTEX_SHA256               = "fc37403fa96bc9765e855d5f316aa72041463ccc287a84abca94aa368dadd7a7"
    PINNED_CRYSTAL_MU_SHA256                  = "c1575464715a50ddcac80cae2b6f5bab148cd2318c0fad22d2186c0f729472eb"
    PINNED_CRYSTAL_NETINET_IN_SHA256          = "3a9c3b36013698d0420da655cde38727e22c93aeb1647e2e769f89aca02eae94"
    PINNED_CRYSTAL_NETINET_TCP_SHA256         = "d40574562d3006dd8bbad43c54defa9f4ba6d024c8662d45dcc7292dffb568d3"
    PINNED_CRYSTAL_SANITIZE_SOURCE_SHA256     = "c64c1b036204d202219eef7cdde8350b3c48aa73dcb1560a6b87706d92abeb47"
    PINNED_CRYSTAL_SANITIZE_HTML_SHA256       = "eeb7d998d7766970ec7e9c7ba82becf3ef6d30ca64007606fad1c0f88f1e93fd"
    PINNED_CRYSTAL_SANITIZE_TEXT_SHA256       = "aad5923d22226a6e61e4ccf8c0940702f44123b9df8607a2fb645aa291fcae7c"
    PINNED_CRYSTAL_SANITIZE_WHITELIST_SHA256  = "99261e10a8820b3fb324cb9792cfce6b0e67f90a87b39f3ee72e30320bd7c175"
    PINNED_CRYSTAL_SANITIZE_SAFELIST_SHA256   = "6e04e1d5226cdeb3f08366685ff9f06451e610da81f3ec52478d174918b89af5"
    PINNED_CRYSTAL_SANITIZE_PROCESSOR_SHA256  = "295f67010a4dea96515d38a2aa9891c3115951ab86d8d2e4c0fef3e9bcfe9b6c"
    PINNED_CRYSTAL_SANITIZE_EMPTY_GLOB_SHA256 = "c12335c0837c8a7a680a622f4abb950c5cfc2d7e9028a00005fede35d33cdacd"

    # Creates a sparse, disposable live-root view from the exact portable
    # authority and selected source fixtures. It never issues a trusted
    # profile directly; callers must use the production loader.
    class PinnedCrystalSourceWorkspace
      getter root : String

      @identity : File::Info?
      @owned : Bool

      def initialize
        @root = ""
        @identity = nil
        @owned = false
        8.times do
          candidate = File.join(Dir.tempdir, "adamas-v2-pinned-profile-#{Random::Secure.rand(UInt64).to_s(16)}")
          begin
            Dir.mkdir(candidate, 0o700)
          rescue File::AlreadyExistsError
            next
          end
          @root = candidate
          @identity = File.info(candidate, false)
          @owned = true
          @root = File.realpath(candidate)
          break
        end
        raise "could not reserve a pinned-profile workspace" unless @owned
        begin
          verify_identity!
          prepare_sparse_roots!
        rescue error : Exception
          remove
          raise error
        end
      end

      def authority_path : String
        File.join(@root, "source-authority-v1.json")
      end

      def pin_src_root : String
        File.join(@root, "pin-src")
      end

      def pin_lib_root : String
        File.join(@root, "pin-lib")
      end

      def load_profile(target : String = PINNED_CRYSTAL_TARGET) : PinnedCrystalSourceEnvironment | PinnedProfileRefusal
        PinnedCrystalSourceEnvironment.load(authority_path, target, pin_src_root, pin_lib_root)
      end

      def remove : Nil
        return unless @owned
        current = File.info?(@root, false)
        return unless current && current.directory? && !current.symlink?
        return unless identity = @identity
        return unless identity.same_file?(current)
        FileUtils.rm_rf(@root)
        @owned = false
        @identity = nil
      end

      private def prepare_sparse_roots! : Nil
        Dir.mkdir(pin_src_root, 0o700)
        Dir.mkdir(pin_lib_root, 0o700)
        FileUtils.mkdir_p(File.join(pin_src_root, "lib_c", "aarch64-darwin"))
        FileUtils.mkdir_p(File.join(pin_src_root, "sync"))
        FileUtils.mkdir_p(File.join(pin_src_root, "lib_c", "wasm32-wasi", "c", "netinet"))
        FileUtils.mkdir_p(File.join(pin_lib_root, "sanitize", "src", "policy", "html_sanitizer"))
        FileUtils.mkdir_p(File.join(pin_lib_root, "sanitize", "scripts"))
        FileUtils.cp(PINNED_CRYSTAL_AUTHORITY, authority_path)
        FileUtils.cp(PINNED_CRYSTAL_MUTEX, File.join(pin_src_root, "sync", "mutex.cr"))
        FileUtils.cp(PINNED_CRYSTAL_MU, File.join(pin_src_root, "sync", "mu.cr"))
        FileUtils.cp(PINNED_CRYSTAL_NETINET_TCP, File.join(pin_src_root, "lib_c", "wasm32-wasi", "c", "netinet", "tcp.cr"))
        FileUtils.cp(PINNED_CRYSTAL_NETINET_IN, File.join(pin_src_root, "lib_c", "wasm32-wasi", "c", "netinet", "in.cr"))
        FileUtils.cp(PINNED_CRYSTAL_SANITIZE_EMPTY_GLOB, File.join(pin_lib_root, "sanitize", "scripts", "generate-docs.sh"))
        FileUtils.cp(PINNED_CRYSTAL_SANITIZE_SOURCE, File.join(pin_lib_root, "sanitize", "src", "sanitize.cr"))
        FileUtils.cp(PINNED_CRYSTAL_SANITIZE_PROCESSOR, File.join(pin_lib_root, "sanitize", "src", "processor.cr"))
        FileUtils.cp(PINNED_CRYSTAL_SANITIZE_WHITELIST, File.join(pin_lib_root, "sanitize", "src", "policy", "whitelist.cr"))
        FileUtils.cp(PINNED_CRYSTAL_SANITIZE_TEXT, File.join(pin_lib_root, "sanitize", "src", "policy", "text.cr"))
        FileUtils.cp(PINNED_CRYSTAL_SANITIZE_HTML, File.join(pin_lib_root, "sanitize", "src", "policy", "html_sanitizer.cr"))
        FileUtils.cp(PINNED_CRYSTAL_SANITIZE_SAFELIST, File.join(pin_lib_root, "sanitize", "src", "policy", "html_sanitizer", "safelist.cr"))
      end

      private def verify_identity! : Nil
        info = File.info(@root, false)
        raise "pinned-profile workspace is not a real directory" unless info.directory? && !info.symlink?
        raise "pinned-profile workspace is not mode 0700" unless info.permissions.value == 0o700
        raise "pinned-profile workspace identity changed" unless identity = @identity
        raise "pinned-profile workspace identity changed" unless identity.same_file?(info)
      end
    end
  end
end
