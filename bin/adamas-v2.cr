require "../src/adamas_v2"
require "../src/adamas_v2/cli/compile_command"

module AdamasV2
  command = CompileCommand.new(compile: ->(options : CompileCommandOptions) {
    pinned_configuration = options.pinned_profile.try { |profile| profile.load(options.target) }

    source_provider = begin
      FileSourceProvider.new(
        project_root: options.project_root,
        workspace_id: "adamas-product-cli",
        resolution_root_id: "adamas-product-cli"
      )
    rescue error : File::Error | ArgumentError
      raise ProjectRootUnavailable.new("project root is missing or is not a directory")
    end

    session = CompileSession.new(
      source_provider: source_provider,
      unit_parser: FrontendSingleUnitParserPort.new,
      pinned_configuration: pinned_configuration,
      experimental_adamas: options.experimental_adamas,
      budget: CompileSessionBudget.new(
        max_units: 8,
        max_require_edges: 16,
        max_dependency_depth: 4,
        max_file_bytes: 65_536_i64,
        max_aggregate_bytes: 65_536_i64,
        parse_budget: ParseBudget.new(128, 20_000, 256)
      )
    )
    ProductCompiler.new(
      session: session,
      native_compiler: NativeSliceCompiler.new(
        options.toolchain_manifest,
        pinned_configuration.as?(PinnedCrystalSourceEnvironment),
        instance_optimization: options.mode == "release" ? NativeInstanceOptimizationMode::ElideLocalOwnership : NativeInstanceOptimizationMode::Direct,
        scheduler_replay: options.scheduler_replay,
        scheduler_profile: options.scheduler_profile,
        scheduler_explain: options.explain,
      )
    ).compile(
      root_path: File.expand_path(options.source, source_provider.context.canonical_project_root),
      output_directory: options.output_directory,
      target: options.target,
      mode: options.mode
    )
  })

  exit(command.run(ARGV, STDOUT, STDERR))
end
