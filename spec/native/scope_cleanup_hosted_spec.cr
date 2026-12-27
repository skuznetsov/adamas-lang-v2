require "../support/hosted_cleanup"

private SCOPE_CLEANUP_FIXTURES = File.join(__DIR__, "fixtures/hosted_scope_cleanup")

private def check_scope_cleanup(mode : String, extension : String, *, source : String? = nil, client : String? = nil, trap : Bool = false) : Nil
  AdamasV2::SpecSupport::HostedCleanup.check(mode, extension,
    source || File.read(File.join(SCOPE_CLEANUP_FIXTURES, "hosted_scope_cleanup.adm")),
    client || File.read(File.join(SCOPE_CLEANUP_FIXTURES, "witness.c")), trap: trap)
end

describe "hosted native scope cleanup" do
  {"debug", "release"}.each do |mode|
    {"c", "cpp"}.each do |extension|
      it "runs the generated header and object from #{extension} in #{mode}" do
        check_scope_cleanup(mode, extension)
      end
    end

    it "preserves a direct unsigned C result through cleanup in #{mode}" do
      source = <<-ADM
        def release(n : UInt64) : Int32
          requires(n > 0_u64)
          0
        end

        fun forward(n : UInt64) : UInt64 no alloc no raise
          defer(release(n))
          return n
        end
        ADM
      client = <<-C
        #include "scalar_export.h"
        int main(void) {
          return forward(UINT64_MAX) != UINT64_MAX;
        }
        C
      check_scope_cleanup(mode, "c", source: source, client: client)
    end

    # A failed read used to return straight from the byte emitter. Compare
    # identical short inputs with and without a deliberately trapping cleanup.
    {
      {"hosted_borrowed_bytes/export.adm", "def read_u16_be", "adamas_read_u16_be(b, 1, 0)"},
      {"hosted_native_frame/frame.adm", "def read_header", "struct decoded_frame out;\n  adamas_decode_frame(b, 1, &out)"},
    }.each do |fixture, entry, call|
      it "runs cleanup on short input in #{fixture} in #{mode}" do
        source = File.read(File.join(__DIR__, "fixtures", fixture))
        client = <<-C
          #include "scalar_export.h"
          #include <sys/resource.h>
          int main(void) {
            const struct rlimit limit = {0, 0};
            if (setrlimit(RLIMIT_CORE, &limit) != 0) return 2;
            const uint8_t b[1] = {0};
            #{call};
            return 0;
          }
          C
        check_scope_cleanup(mode, "c", source: source, client: client)
        signature = source.lines.find(&.starts_with?(entry)).not_nil!
        source = source.sub(signature, <<-ADM)
          def release(n : Int32) : Int32
            requires(n > 0)
            n
          end

          #{signature}
            defer(release(0))
          ADM
        check_scope_cleanup(mode, "c", source: source, client: client, trap: true)
      end
    end
  end
end
