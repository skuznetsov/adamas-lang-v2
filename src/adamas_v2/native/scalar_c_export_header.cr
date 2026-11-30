module AdamasV2
  # The admitted ABI maps scalar integer values to their fixed-width C types.
  private struct ScalarCExportHeader
    STANDARD_HEADERS = %w(
      assert complex ctype errno fenv float inttypes iso646 limits locale math
      setjmp signal stdalign stdarg stdatomic stdbool stddef stdint stdio
      stdlib stdnoreturn string tgmath time wchar wctype
    )
    OPTIONAL_HEADERS     = %w(threads uchar)
    C23_OPTIONAL_HEADERS = %w(stdbit stdckdint)
    MACRO_CONFLICT       = "scalar export name expands to a macro"

    getter name : String
    @result_type : String
    @parameters : String

    def initialize(@name : String, parameter_types : Array(ScalarValueType), result_type : ScalarValueType)
      unless result_type.integer? && parameter_types.all?(&.integer?)
        raise ArgumentError.new("scalar C export header supports only Int32 and UInt64 parameters and result")
      end
      @result_type = c_type(result_type)
      @parameters = parameter_types.empty? ? "void" : parameter_types.map { |type| c_type(type) }.join(", ")
    end

    def declaration : String
      <<-C
      #pragma once
      #include <stdint.h>

      #if defined(__cplusplus)
      extern "C" {
      #endif

      #{@result_type} #{@name}(#{@parameters});

      #if defined(__cplusplus)
      }
      #endif

      C
    end

    def syntax_probe : String
      <<-C
      #include "scalar_export.h"
      static #{@result_type} (*const __adamas_export_probe)(#{@parameters}) = &#{@name};

      C
    end

    def name_probe : String
      String.build do |io|
        STANDARD_HEADERS.each { |header| io << "#include <" << header << ".h>\n" }
        OPTIONAL_HEADERS.each { |header| write_optional_header(io, header) }
        io << "#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 202311L\n"
        C23_OPTIONAL_HEADERS.each { |header| write_optional_header(io, header) }
        io << "#endif\n"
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

    private def write_optional_header(io : IO, header : String) : Nil
      io << "#if __has_include(<" << header << ".h>)\n"
      io << "#include <" << header << ".h>\n#endif\n"
    end

    private def c_type(type : ScalarValueType) : String
      case type
      when .int32?   then "int32_t"
      when .u_int64? then "uint64_t"
      else
        raise ArgumentError.new("scalar C export headers do not support #{type}")
      end
    end
  end
end
