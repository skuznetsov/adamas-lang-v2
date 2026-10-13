require "file_utils"
require "random/secure"
require "../../src/adamas_v2"

module AdamasV2
  module SpecSupport
    PINNED_CRYSTAL_FIXTURE_ROOT     = File.join(__DIR__, "..", "compiler", "fixtures", "pinned-crystal-profile")
    PINNED_CRYSTAL_AUTHORITY        = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "source-authority-v1.json")
    PINNED_CRYSTAL_MUTEX            = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "sync", "mutex.cr")
    PINNED_CRYSTAL_MU               = File.join(PINNED_CRYSTAL_FIXTURE_ROOT, "sync", "mu.cr")
    PINNED_CRYSTAL_TARGET           = "aarch64-apple-darwin25.6.0"
    PINNED_CRYSTAL_AUTHORITY_SHA256 = "65476cf9ba0e191bd13540b7c6ee94373e98d08c15b0494211d6c111374f19f0"
    PINNED_CRYSTAL_MUTEX_SHA256     = "fc37403fa96bc9765e855d5f316aa72041463ccc287a84abca94aa368dadd7a7"
    PINNED_CRYSTAL_MU_SHA256        = "c1575464715a50ddcac80cae2b6f5bab148cd2318c0fad22d2186c0f729472eb"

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
        FileUtils.cp(PINNED_CRYSTAL_AUTHORITY, authority_path)
        FileUtils.cp(PINNED_CRYSTAL_MUTEX, File.join(pin_src_root, "sync", "mutex.cr"))
        FileUtils.cp(PINNED_CRYSTAL_MU, File.join(pin_src_root, "sync", "mu.cr"))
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
