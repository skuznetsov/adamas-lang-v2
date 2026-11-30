require "./scalar_c_export_abi"

module AdamasV2
  # The admitted ABI maps scalar values and borrowed views to fixed-width C parameters.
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
      unless ScalarCExportABI.supported?(parameter_types, result_type)
        raise ArgumentError.new("scalar C export header signature is outside the validated ABI")
      end
      @result_type = c_type(result_type)
      c_parameters = parameter_types.flat_map do |type|
        if type.borrowed_bytes?
          ["const uint8_t *", "uint64_t"]
        else
          [c_type(type)]
        end
      end
      @parameters = c_parameters.empty? ? "void" : c_parameters.join(", ")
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
      when .u_int32? then "uint32_t"
      else
        raise ArgumentError.new("scalar C export headers do not support #{type}")
      end
    end
  end
end
