require "json"
require "set"
require "./pinned_crystal_profile_paths"
require "./explain"

module AdamasV2
  struct CompileCommandOptions
    getter project_root : String
    getter source : String
    getter output_directory : String
    getter toolchain_manifest : String
    getter target : String
    getter mode : String
    getter pinned_profile : PinnedCrystalProfilePaths?
    getter experimental_adamas : Bool
    getter scheduler_replay : Bool
    getter scheduler_profile : Bool
    getter explain : Bool

    def initialize(
      @project_root : String,
      @source : String,
      @output_directory : String,
      @toolchain_manifest : String,
      @target : String,
      @mode : String,
      @pinned_profile : PinnedCrystalProfilePaths? = nil,
      @experimental_adamas : Bool = false,
      @scheduler_replay : Bool = false,
      @scheduler_profile : Bool = false,
      @explain : Bool = false,
    )
    end
  end

  private struct CompileCommandDiagnostic
    getter phase : String
    getter code : String
    getter message : String
    getter location : NamedTuple(path: String, start_byte: Int64, end_byte: Int64)?

    def initialize(
      @phase : String,
      @code : String,
      @message : String,
      @location : NamedTuple(path: String, start_byte: Int64, end_byte: Int64)?,
    )
    end
  end

  # Argument parsing and response formatting around the product compiler.
  class CompileCommand
    OPTIONS = {
      "--project-root"             => :project_root,
      "--source"                   => :source,
      "--output-dir"               => :output_directory,
      "--toolchain-manifest"       => :toolchain_manifest,
      "--target"                   => :target,
      "--mode"                     => :mode,
      "--pinned-crystal-authority" => :pinned_crystal_authority,
      "--pinned-crystal-src-root"  => :pinned_crystal_src_root,
      "--pinned-crystal-lib-root"  => :pinned_crystal_lib_root,
    }

    HELP = <<-TEXT
    Usage: adamas-v2 --project-root DIR --source FILE --output-dir DIR --toolchain-manifest FILE --target TRIPLE [--mode debug|release] [--experimental-adamas [--scheduler-replay|--scheduler-profile]] [--pinned-crystal-authority FILE --pinned-crystal-src-root DIR --pinned-crystal-lib-root DIR]
    See also: adamas-v2 explain --help
    TEXT

    EXPLAIN_HELP = <<-TEXT
    Usage: adamas explain FILE [--project-root DIR] [--toolchain-manifest FILE] [--target TRIPLE] [--mode debug|release] [--scheduler-replay|--scheduler-profile] [--json]
    Explain a scheduled .adm program without running it or publishing build artifacts.
    Defaults to the current directory, ADAMAS_TOOLCHAIN_MANIFEST, the pinned Darwin target and debug mode.
    The source can also be supplied with --source FILE.
    TEXT

    @compile : Proc(CompileCommandOptions, ProductCompileResult)

    def initialize(*, compile : Proc(CompileCommandOptions, ProductCompileResult))
      @compile = compile
    end

    def run(arguments : Array(String), stdout : IO, stderr : IO) : Int32
      if arguments == ["explain", "--help"]
        stdout.puts EXPLAIN_HELP
        return 0
      end
      if arguments == ["--help"]
        stdout << HELP
        return 0
      end

      human = arguments.first? == "explain" && !arguments.includes?("--json")
      options = parse_options(arguments)
      unless options
        if human
          stderr.puts EXPLAIN_HELP
          return 2
        end
        emit_response(
          stdout,
          "usage_error",
          nil,
          [CompileCommandDiagnostic.new("usage", "InvalidArguments", "invalid command-line arguments", nil)]
        )
        return 2
      end

      begin
        result = @compile.call(options)
        if options.explain && result.compiled?
          if report = result.native_result.try(&.explanation)
            root = result.snapshot.sources.canonical_project_root || File.expand_path(options.project_root)
            ExplainOutput.new(options, report, Path[root]).write(stdout, human)
            return 0
          end
          diagnostic = CompileCommandDiagnostic.new("native", "BackendFailure", "missing scheduler explanation", nil)
          return refuse(stdout, stderr, human, [diagnostic])
        end
        unless result.compiled?
          return refuse(stdout, stderr, human, diagnostics_for(result))
        end
        native = result.native_result.not_nil!
        emit_response(stdout, "compiled", native.executable_path, [] of CompileCommandDiagnostic, native.export_paths)
        0
      rescue error : ProjectRootUnavailable
        diagnostic = CompileCommandDiagnostic.new("invocation", "ProjectRootUnavailable", error.message || "project root is unavailable", nil)
        refuse(stdout, stderr, human, [diagnostic])
      end
    end

    private def parse_options(arguments : Array(String)) : CompileCommandOptions?
      values = {} of Symbol => String
      seen = Set(Symbol).new
      experimental_adamas = false
      scheduler_replay = false
      scheduler_profile = false
      explain = arguments.first? == "explain"
      index = explain ? 1 : 0

      while index < arguments.size
        option = arguments[index]
        if explain && option == "--json"
          return nil unless seen.add?(:json)
          index += 1
          next
        end
        if explain && !option.starts_with?("-")
          return nil if option.empty? || option.includes?('\0') || !seen.add?(:source)
          values[:source] = option
          index += 1
          next
        end
        if option == "--experimental-adamas"
          return nil if experimental_adamas
          experimental_adamas = true
          index += 1
          next
        end
        if option == "--scheduler-replay"
          return nil if scheduler_replay
          scheduler_replay = true
          index += 1
          next
        end
        if option == "--scheduler-profile"
          return nil if scheduler_profile
          scheduler_profile = true
          index += 1
          next
        end

        key = OPTIONS[option]?
        return nil unless key
        return nil if seen.includes?(key)

        value_index = index + 1
        return nil if value_index >= arguments.size

        value = arguments[value_index]
        return nil if value.empty? || value.includes?('\0') || value.starts_with?("--")
        values[key] = value
        seen << key
        index += 2
      end

      if explain
        return nil if seen.includes?(:output_directory)
        experimental_adamas = true
        values[:project_root] ||= Dir.current
        values[:target] ||= PinnedCrystalProfileLock::TARGET
        values[:toolchain_manifest] ||= ENV["ADAMAS_TOOLCHAIN_MANIFEST"]? || ""
        return nil if values[:toolchain_manifest].empty?
        values[:output_directory] = "" # Unused by the private explain stage.
      end
      required = [:project_root, :source, :output_directory, :toolchain_manifest, :target]
      return nil unless required.all? { |key| values.has_key?(key) }
      return nil if (scheduler_replay || scheduler_profile) && !experimental_adamas
      return nil if scheduler_replay && scheduler_profile
      mode = values[:mode]? || "debug"
      return nil unless mode.in?("debug", "release")

      profile_keys = [:pinned_crystal_authority, :pinned_crystal_src_root, :pinned_crystal_lib_root]
      profile_count = profile_keys.count { |key| seen.includes?(key) }
      return nil unless profile_count == 0 || profile_count == profile_keys.size
      pinned_profile = if profile_count == profile_keys.size
                         PinnedCrystalProfilePaths.new(
                           values[:pinned_crystal_authority],
                           values[:pinned_crystal_src_root],
                           values[:pinned_crystal_lib_root],
                         )
                       end

      CompileCommandOptions.new(
        values[:project_root],
        values[:source],
        values[:output_directory],
        values[:toolchain_manifest],
        values[:target],
        mode,
        pinned_profile,
        experimental_adamas,
        scheduler_replay,
        scheduler_profile,
        explain,
      )
    end

    private def refuse(stdout : IO, stderr : IO, human : Bool, diagnostics : Array(CompileCommandDiagnostic)) : Int32
      if human
        diagnostics.each do |diagnostic|
          if location = diagnostic.location
            stderr << location[:path] << " (byte " << location[:start_byte] << ") "
          end
          stderr.puts "#{diagnostic.code}  #{diagnostic.message}"
        end
      else
        emit_response(stdout, "refused", nil, diagnostics)
      end
      1
    end

    private def diagnostics_for(result : ProductCompileResult) : Array(CompileCommandDiagnostic)
      diagnostics = result.snapshot.diagnostics.map do |diagnostic|
        CompileCommandDiagnostic.new(
          diagnostic.phase.to_s,
          diagnostic.code.to_s,
          diagnostic.message,
          session_location(diagnostic, result.snapshot)
        )
      end

      if native = result.native_result
        diagnostic = native.diagnostic || raise ArgumentError.new("failed native result has no diagnostic")
        diagnostics << CompileCommandDiagnostic.new(
          "native",
          diagnostic.code.to_s,
          diagnostic.message,
          native_location(diagnostic.range, result.snapshot)
        )
      end

      if diagnostics.empty? && !result.native_result
        if diagnostic = pinned_source_refusal(result.snapshot)
          diagnostics << diagnostic
        end
      end

      diagnostics
    end

    private def pinned_source_refusal(snapshot : ParsedSourceSnapshot) : CompileCommandDiagnostic?
      sources = snapshot.sources
      return nil unless sources.closure_status.captured_with_pinned_sources? && sources.capture_status.stable?
      parses = snapshot.parses
      return nil unless parses.size == sources.unit_count && parses.values.all?(&.status.complete?)

      edge = sources.pinned_requires.select(&.resolution.resolved?).min_by?(&.ordinal)
      return nil unless edge
      captured = sources.units[edge.consumer]?
      return nil unless captured && captured.revision.id == edge.consumer_revision.id
      return nil unless valid_for_revision?(edge.source_range, captured.revision)

      location = {path: captured.canonical_absolute_path, start_byte: edge.source_range.start_byte, end_byte: edge.source_range.end_byte}
      CompileCommandDiagnostic.new(
        "compilation",
        "PinnedSourcesUnsupported",
        "captured pinned sources cannot enter the native compilation path",
        location
      )
    end

    private def emit_response(
      stdout : IO,
      status : String,
      executable_path : String?,
      diagnostics : Array(CompileCommandDiagnostic),
      export_paths : NamedTuple(object_path: String, header_path: String)? = nil,
    ) : Nil
      stdout << JSON.build do |json|
        json.object do
          json.field "schema_version", 1
          json.field "status", status
          json.field "executable_path", executable_path
          if export_paths
            json.field "object_path", export_paths[:object_path]
            json.field "header_path", export_paths[:header_path]
          end
          json.field "diagnostics" do
            json.array do
              diagnostics.each do |diagnostic|
                json.object do
                  json.field "phase", diagnostic.phase
                  json.field "code", diagnostic.code
                  json.field "message", diagnostic.message
                  if location = diagnostic.location
                    json.field "location" do
                      json.object do
                        json.field "path", location[:path]
                        json.field "start_byte", location[:start_byte]
                        json.field "end_byte", location[:end_byte]
                      end
                    end
                  else
                    json.field "location", nil
                  end
                end
              end
            end
          end
        end
      end
      stdout << '\n'
    end

    private def session_location(
      diagnostic : CompileDiagnostic,
      snapshot : ParsedSourceSnapshot,
    ) : NamedTuple(path: String, start_byte: Int64, end_byte: Int64)?
      unit = diagnostic.unit || return nil
      revision = diagnostic.revision || return nil
      range = diagnostic.range || return nil
      return nil unless revision.unit == unit
      captured = snapshot.sources.units[unit]?
      return nil unless captured && captured.revision.id == revision.id
      return nil unless valid_for_revision?(range, captured.revision)

      {path: captured.canonical_absolute_path, start_byte: range.start_byte, end_byte: range.end_byte}
    end

    private def native_location(
      range : SourceSpan | RawByteRange | Nil,
      snapshot : ParsedSourceSnapshot,
    ) : NamedTuple(path: String, start_byte: Int64, end_byte: Int64)?
      source_range = range || return nil
      matches = snapshot.sources.units.values.select do |captured|
        valid_for_revision?(source_range, captured.revision)
      end
      return nil unless matches.size == 1

      captured = matches.first
      {path: captured.canonical_absolute_path, start_byte: source_range.start_byte, end_byte: source_range.end_byte}
    end

    private def valid_for_revision?(range : SourceSpan | RawByteRange, revision : SourceRevision) : Bool
      range.validate_for!(revision)
      true
    rescue error : ArgumentError
      false
    end
  end
end
