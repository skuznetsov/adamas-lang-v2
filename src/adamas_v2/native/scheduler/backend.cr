require "./program"
require "./expressions"

module AdamasV2
  private class SchedulerProgram
    # Embed the version-matched runtime in the compiler. No runtime source
    # path or local checkout is needed when invoking the compiled CLI.
    RUNTIME = {{ read_file("#{__DIR__}/types.h") }} + "\n" +
              {{ read_file("#{__DIR__}/runtime.c") }} + "\n" +
              {{ read_file("#{__DIR__}/channels.c") }}

    def source(harness : Bool) : String
      String.build do |io|
        io << RUNTIME << "\n"
        io << "static void ad_step(ad_run *r, ad_task *t) {\n  switch (t->pc) {\n"
        @cases.each_with_index do |action, i|
          io << "  case " << i << ": { " << action << " return; }\n"
        end
        io << "  default: ad_fail(r, AD_INVALID, t->pc);\n  }\n}\n"
        if name = @name
          wrapper(io, name)
        else
          io << "#include <stdio.h>\n" if harness
          io << "int main(void) { ad_run r = {0}; ad_execute(&r, NULL, 0);\n"
          if harness
            io << %(if (r.error == AD_OVERFLOW) { puts("OVERFLOW"); return 0; }\n)
            io << %(if (!r.error) printf("VALUE %d\\n", r.tasks[0].result);\n)
          end
          io << "return r.error; }\n"
        end
      end
    end

    private def wrapper(io : IO, name : String) : Nil
      io << "#include \"scalar_export.h\"\n"
      ScalarCExportHeader::SCHEDULER_STATUSES.each do |status|
        io << "_Static_assert(AD_#{status} == #{name.underscore.upcase}_#{status}, \"scheduler status ABI\");\n"
      end
      signature = @params.map_with_index { |(_, kind), i| "int32_t #{kind.descriptor? ? "*" : ""}a#{i}" }
      signature << "struct #{name}_result *out"
      io << "int32_t #{name}(#{signature.join(", ")}) {\n"
      io << "  if (!out || (uintptr_t)out % _Alignof(struct #{name}_result)) return AD_INVALID;\n"
      io << "  ad_run r = {0};\n"
      slots = [] of String
      @params.each_with_index do |(_, kind), i|
        if kind.descriptor?
          io << "  if (!a#{i} || ad_overlap((uintptr_t)a#{i}, sizeof(*a#{i}), (uintptr_t)out, sizeof(*out))) return AD_INVALID;\n"
          io << "  r.tasks[0].v[#{i}] = #{slots.size};\n"
          slots << "a#{i}"
        else
          io << "  r.tasks[0].v[#{i}] = a#{i};\n"
        end
      end
      pointers = slots.empty? ? "NULL" : "(int32_t *[]){#{slots.join(", ")}}"
      io << "  ad_execute(&r, #{pointers}, #{slots.size});\n"
      io << "  out->value = r.error ? 0 : r.tasks[0].result;\n"
      io << "  out->detail = r.detail; out->cleanup = r.cleanup; return r.error;\n}\n"
    end
  end

  private class LLVMScalarBackend
    def compile_scheduler(program : SchedulerProgram, stage : String, destination : String, mode : String, harness : Bool) : NativeCompileResult
      if name = program.name
        header = ScalarCExportHeader.new(name, scheduled_slots: program.params.map { |_, kind| kind.descriptor? })
        File.write(File.join(stage, "scalar_export.h"), header.declaration)
        ScalarCExportValidation.new(@toolchain, @manifest, tool_environment).validate!(header, stage, program.span)
      end
      path = File.join(stage, "scheduled.c")
      ir = File.join(stage, "scheduled.ll")
      File.write(path, program.source(harness))
      # Clang lowers only compiler-owned C. Reuse the manifested LLVM
      # verifier, optimization pipeline, target CPU and publication checks.
      args = @toolchain.link_arguments.reject(&.starts_with?("-fuse-ld=")) +
             %w(-std=c11 -Werror -Wno-tautological-compare -fno-color-diagnostics -S -emit-llvm -Xclang -disable-O0-optnone) +
             [path, "-o", ir]
      env = tool_environment.merge({"CPATH" => nil, "C_INCLUDE_PATH" => nil, "CCC_OVERRIDE_OPTIONS" => nil})
      log = IO::Memory.new
      unless Process.run(@toolchain.tool_path("clang"), args, env: env, output: log, error: log).success?
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "scheduler compilation failed: #{log.to_s.strip}", program.span)
      end
      stem = File.join(stage, program.name ? "scalar_export" : "module")
      object = compile_object(stem, File.read(ir), mode, keep_intermediates: false)
      File.delete(path)
      File.delete(ir)
      validate_relocatable_mach_o!(object)
      if program.name
        NativeCompileResult.new(nil, nil, export_paths: {
          object_path: File.join(destination, "scalar_export.o"),
          header_path: File.join(destination, "scalar_export.h"),
        })
      else
        exe = File.join(stage, "program")
        run!("clang", [object, "-o", exe] + @toolchain.link_arguments)
        validate_mach_o!(exe)
        File.delete(object)
        NativeCompileResult.new(File.join(destination, "program"), nil)
      end
    end
  end
end
