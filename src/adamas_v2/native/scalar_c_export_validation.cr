module AdamasV2
  private class ScalarCExportValidation
    HEADER_DIALECTS = {
      {"c", "c11", "C11"},
      {"c", "gnu17", "GNU C17"},
      {"c", "c23", "C23"},
      {"c++", "c++17", "C++17"},
      {"c++", "c++20", "C++20"},
      {"c++", "c++23", "C++23"},
    }

    private alias HeaderProbeResult = Tuple(Process::Status, String) | Exception

    @environment : Hash(String, String?)

    def initialize(@toolchain : NativeToolchain, @manifest : JSON::Any, environment : Hash(String, String?))
      @environment = environment.merge({
        "LC_ALL"               => "C",
        "CPATH"                => nil,
        "C_INCLUDE_PATH"       => nil,
        "CPLUS_INCLUDE_PATH"   => nil,
        "CCC_OVERRIDE_OPTIONS" => nil,
      })
    end

    def validate!(header : ScalarCExportHeader, staging : String, span : SourceSpan) : Nil
      # The scheduled name probe also includes POSIX declarations. Preserve
      # the more specific libSystem diagnostic for functions such as close.
      validate_system_symbol!(header.name, staging, span) if header.scheduled?
      syntax_probe_path = File.join(staging, "scalar_export_header_check.c")
      File.write(syntax_probe_path, header.syntax_probe)
      validate_headers!(header, syntax_probe_path, span)
      File.delete(syntax_probe_path)
      header.symbols.each { |name| validate_system_symbol!(name, staging, span) } unless header.scheduled?
    rescue abort : NativeBackendAbort
      raise abort
    rescue Exception
      raise NativeBackendAbort.new(
        NativeDiagnosticCode::BackendFailure, "cannot check scalar C export name '#{header.name}' with the manifested toolchain", span,
      )
    end

    private def validate_headers!(header : ScalarCExportHeader, syntax_probe_path : String, span : SourceSpan) : Nil
      probe_directory = File.join(File.dirname(syntax_probe_path), "scalar_export_header_checks")
      Dir.mkdir(probe_directory)
      name_probe_path = File.join(probe_directory, "name.c")
      File.write(name_probe_path, header.name_probe)
      clang = @toolchain.tool_path("clang")
      pending = HEADER_DIALECTS.map do |language, standard, _|
        args = [
          "-target", @toolchain.target,
          "-isysroot", @manifest["sdk"]["path"].as_s,
          "-mmacosx-version-min=#{@manifest["minimum_macos_version"].as_s}",
          "-std=#{standard}", "-x", language,
          "-Werror", "-fno-color-diagnostics", "-fsyntax-only", "-", syntax_probe_path,
        ]
        completed = Channel(HeaderProbeResult).new(1)
        stderr_path = File.join(probe_directory, "#{standard}.stderr")
        spawn run_header_probe(clang, args, name_probe_path, stderr_path, completed)
        completed
      end

      # Drain every child before a refusal can cause its staging files to be removed.
      results = pending.map(&.receive)
      HEADER_DIALECTS.each_with_index do |dialect, index|
        label = dialect[2]
        result = results[index]
        raise result if result.is_a?(Exception)
        status, stderr = result
        next if status.success?

        name_failure = stderr.each_line.find { |line| line.matches?(/\Ascalar_export_name:\d+:\d+: error:/) }
        if status.exit_code == 1 && name_failure
          reason = if name_failure.ends_with?(ScalarCExportHeader::MACRO_CONFLICT)
                     "expands to a macro in #{label}"
                   elsif name_failure.includes?(ScalarCExportHeader::IDENTIFIER_MACRO_CONFLICT)
                     identifier = name_failure.split(ScalarCExportHeader::IDENTIFIER_MACRO_CONFLICT).last.strip
                     "declares identifier '#{identifier}' that expands to a macro in #{label}"
                   else
                     status_name = if header.kind.hosted_frame?
                                     HostedFrameStatus.values.find do |status|
                                       name_failure.includes?("'#{status.c_name}'")
                                     end.try(&.c_name)
                                   end
                     if status_name
                       "declares identifier '#{status_name}' that conflicts with a keyword or standard declaration in #{label}"
                     else
                       "conflicts with a keyword or standard declaration in #{label}"
                     end
                   end
          refuse_name!(header.name, reason, span)
        end
        raise NativeBackendAbort.new(
          NativeDiagnosticCode::BackendFailure, "cannot validate the generated #{label} header for scalar C export '#{header.name}'", span,
        )
      end
      FileUtils.rm_r(probe_directory)
    end

    private def run_header_probe(clang : String, args : Array(String), name_probe_path : String,
                                 stderr_path : String, completed : Channel(HeaderProbeResult)) : Nil
      result = begin
        # File descriptors avoid pipe-copy fibers during a failed process launch.
        File.open(name_probe_path) do |input|
          File.open(stderr_path, "w+") do |stderr|
            status = Process.run(clang, args, input: input, error: stderr, env: @environment)
            stderr.rewind
            {status, stderr.gets_to_end}
          end
        end
      rescue error : Exception
        error
      end
      completed.send(result)
    end

    private def validate_system_symbol!(name : String, staging : String, span : SourceSpan) : Nil
      sdk = @manifest["sdk"]
      stub = @manifest["link_inputs"].as_a.find { |entry| entry["name"].as_s == "SDK libSystem TAPI stub" }
      stub_path = File.join(sdk["path"].as_s, "usr", "lib", "libSystem.B.tbd")
      unless stub && File.expand_path(stub["path"].as_s) == File.expand_path(stub_path)
        raise NativeBackendAbort.new(NativeDiagnosticCode::ToolchainMismatch, "scalar C export requires its manifested SDK libSystem stub")
      end

      probe_path = File.join(staging, "scalar_export_system_symbol.dylib")
      args = [
        "-arch", "arm64",
        "-platform_version", "macos", @manifest["minimum_macos_version"].as_s, sdk["version"].as_s,
        "-dylib", "-u", "_abs", "-u", "_#{name}", stub_path, "-o", probe_path,
      ]
      stderr = IO::Memory.new
      status = Process.run(@manifest["resolved_linker"]["path"].as_s, args, error: stderr, env: @environment)
      File.delete?(probe_path)
      refuse_name!(name, "is already exported by macOS libSystem", span) if status.success?

      # Resolving _abs in the same link makes an unavailable stub a tool failure.
      expected = <<-TEXT
      Undefined symbols for architecture arm64:
        "_#{name}", referenced from:
            <initial-undefines>
      ld: symbol(s) not found for architecture arm64
      TEXT
      return if status.exit_code == 1 && stderr.to_s.strip == expected

      raise NativeBackendAbort.new(
        NativeDiagnosticCode::BackendFailure, "cannot check scalar C export name '#{name}' against macOS libSystem", span,
      )
    end

    private def refuse_name!(name : String, reason : String, span : SourceSpan) : NoReturn
      raise NativeBackendAbort.new(NativeDiagnosticCode::UnsupportedSyntax, "scalar C export name '#{name}' #{reason}", span)
    end
  end
end
