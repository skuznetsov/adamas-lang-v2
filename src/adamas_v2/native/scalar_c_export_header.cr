module AdamasV2
  # The admitted ABI maps every parameter and the result from Int32 to int32_t.
  private struct ScalarCExportHeader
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
      #ifdef #{@name}
      #error scalar export name expands as a macro
      #endif
      static int32_t (*const __adamas_export_probe)(#{@parameters}) = &#{@name};

      C
    end
  end
end
