require "./scalar_c_export_abi"

module AdamasV2
  # The admitted ABI maps scalar values and borrowed views to fixed-width C parameters.
  private struct ScalarCExportHeader
    STANDARD_HEADERS = %w(
      assert complex ctype errno fenv float inttypes iso646 limits locale math
      setjmp signal stdalign stdarg stdatomic stdbool stddef stdint stdio
      stdlib stdnoreturn string tgmath time wchar wctype
    )
    OPTIONAL_HEADERS          = %w(threads uchar)
    C23_OPTIONAL_HEADERS      = %w(stdbit stdckdint)
    MACRO_CONFLICT            = "scalar export name expands to a macro"
    IDENTIFIER_MACRO_CONFLICT = "scalar C export identifier expands to a macro:"

    getter name : String
    getter kind : ScalarExportKind
    @result_type : String
    @parameters : String

    def initialize(
      @name : String,
      parameter_types : Array(ScalarValueType),
      result_type : ScalarValueType,
      export_kind : ScalarExportKind? = nil,
    )
      @kind = ScalarCExportABI.kind(parameter_types, result_type) ||
              raise ArgumentError.new("scalar C export header signature is outside the validated ABI")
      if export_kind && export_kind != @kind
        raise ArgumentError.new("scalar C export header kind differs from the validated signature")
      end
      unless ScalarCExportABI.supported?(parameter_types, result_type)
        raise ArgumentError.new("scalar C export header signature is outside the validated ABI")
      end

      @result_type = @kind.hosted_frame? ? "int32_t" : c_type(result_type)
      c_parameters = if @kind.hosted_frame?
                       ["const uint8_t *", "uint64_t", "struct #{HostedFrameABI::RESULT_TAG} *"]
                     else
                       parameter_types.flat_map do |type|
                         if type.borrowed_bytes?
                           ["const uint8_t *", "uint64_t"]
                         else
                           [c_type(type)]
                         end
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

      #{declaration_body}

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
        io << "#line 1 \"scalar_export_name\"\n"
        identifiers.each do |identifier|
          if identifier == @name
            io << "#if defined(" << identifier << ")\n#error " << MACRO_CONFLICT << "\n#endif\n"
          else
            io << "#if defined(" << identifier << ")\n#error " << IDENTIFIER_MACRO_CONFLICT << " " << identifier << "\n#endif\n"
          end
        end
        ordinary_identifiers.each do |identifier|
          io << "typedef struct { unsigned char byte; } " << identifier << ";\n"
        end
      end
    end

    private def declaration_body : String
      String.build do |io|
        io << hosted_frame_declarations << "\n" if @kind.hosted_frame?
        io << @result_type << " " << @name << "(" << @parameters << ");\n"
      end
    end

    private def hosted_frame_declarations : String
      kind_field, payload_size_field = HostedFrameABI::FIELDS
      statuses = HostedFrameStatus.values.map do |status|
        "  #{status.c_name} = #{status.value}"
      end.join(",\n")
      <<-C
      struct #{HostedFrameABI::RESULT_TAG} {
        uint32_t #{kind_field};
        uint32_t #{payload_size_field};
      };

      enum {
      #{statuses}
      };
      C
    end

    private def identifiers : Array(String)
      names = [@name]
      if @kind.hosted_frame?
        names << HostedFrameABI::RESULT_TAG
        names.concat(HostedFrameABI::FIELDS.to_a)
        HostedFrameStatus.values.each { |status| names << status.c_name }
      end
      names.uniq
    end

    private def ordinary_identifiers : Array(String)
      names = [@name]
      if @kind.hosted_frame?
        HostedFrameStatus.values.each { |status| names << status.c_name }
      end
      names.uniq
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
