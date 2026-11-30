module AdamasV2
  # The admitted ABI maps every parameter and the result from Int32 to int32_t.
  private struct ScalarCExportHeader
    STANDARD_HEADERS = %w(
      assert complex ctype errno fenv float inttypes iso646 limits locale math
      setjmp signal stdalign stdarg stdatomic stdbool stddef stdint stdio
      stdlib stdnoreturn string tgmath time wchar wctype
    )
    MACRO_CONFLICT = "scalar export name expands to a macro"

    getter name : String
    @parameters : String

    def initialize(@name : String, arity : Int32)
      @parameters = arity.zero? ? "void" : Array.new(arity, "int32_t").join(", ")
    end

    def declaration : String
      <<-C
      #pragma once
      #include <stdint.h>

      #if defined(__cplusplus)
      extern "C" {
      #endif

      int32_t #{@name}(#{@parameters});

      #if defined(__cplusplus)
      }
      #endif

      C
    end

    def syntax_probe : String
      <<-C
      #include "scalar_export.h"
      static int32_t (*const __adamas_export_probe)(#{@parameters}) = &#{@name};

      C
    end

    def name_probe : String
      String.build do |io|
        STANDARD_HEADERS.each { |header| io << "#include <" << header << ".h>\n" }
        # Some SDKs omit the C11 thread and Unicode headers.
        {"threads", "uchar"}.each do |header|
          io << "#if __has_include(<" << header << ".h>)\n"
          io << "#include <" << header << ".h>\n#endif\n"
        end
        io << <<-C
        #line 1 "scalar_export_name"
        #if defined(#{@name})
        #error #{MACRO_CONFLICT}
        #else
        typedef struct { unsigned char byte; } #{@name};
        #endif

        C
      end
    end
  end
end
