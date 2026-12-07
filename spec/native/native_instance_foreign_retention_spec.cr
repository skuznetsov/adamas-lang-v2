require "spec"
require "../../src/adamas_v2"
require "../support/native_instance_bridge"
require "../support/native_instance_emission_observation"
require "../support/toolchain_manifest"

private FOREIGN_RETENTION_TARGET   = AdamasV2::PinnedCrystalProfileLock::TARGET
private FOREIGN_RETENTION_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private FOREIGN_RETENTION_FIXTURE  = File.realpath(File.expand_path("fixtures/instance-bridge-foreign-retention", __DIR__))
private FOREIGN_EMPTY_KEY_GUARD    = "::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_getspecific(key).null?\n"

private def native_foreign_retention_compiler(
  project_root : String,
  manifest : String = FOREIGN_RETENTION_MANIFEST,
) : AdamasV2::ProductCompiler
  provider = AdamasV2::FileSourceProvider.new(
    project_root: project_root,
    workspace_id: "native-instance-foreign-retention-spec",
    resolution_root_id: "native-instance-foreign-retention-spec-root",
  )
  configuration = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment
  session = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    pinned_configuration: configuration,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 8,
      max_require_edges: 16,
      max_dependency_depth: 4,
      max_file_bytes: 16_384_i64,
      max_aggregate_bytes: 65_536_i64,
      parse_budget: AdamasV2::ParseBudget.new(128, 20_000, 256),
    ),
  )
  AdamasV2::ProductCompiler.new(
    session: session,
    native_compiler: AdamasV2::NativeSliceCompiler.new(manifest, configuration),
  )
end

private def observe_native_foreign_retention(
  project_root : String,
  output : String,
  mode : String = "debug",
  *,
  report_enabled : Bool = false,
  transform_ir : Proc(String, String)? = nil,
  link_object : String? = nil,
) : AdamasV2::SpecSupport::NativeInstanceEmissionObservation
  observation = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.new(report_enabled, false, transform_ir, link_object)
  result = observation.capture do
    native_foreign_retention_compiler(project_root).compile(
      root_path: File.join(project_root, "main.cr"),
      output_directory: output,
      target: FOREIGN_RETENTION_TARGET,
      mode: mode,
    )
  end
  unless result.compiled?
    diagnostic = result.native_result.try(&.diagnostic).try(&.message) || "product compiler did not enter native compilation"
    raise "foreign-retention emission was declined: #{diagnostic}"
  end
  observation.assembler_input.should_not be_nil
  observation
end

private def replace_foreign_status_with_success(ir : String, function : String) : String
  lines = ir.lines(chomp: false)
  call = "call i32 @#{function}("
  index = lines.index(&.includes?(call)) || raise "expected one #{function} call in emitted IR"
  lines.count(&.includes?(call)).should eq(1)
  lhs = lines[index].split(" = ", 2).first
  lines[index] = "#{lhs} = add i32 0, 0\n"
  lines.join
end

private def observe_foreign_key_calls(ir : String) : String
  ir.gsub("@pthread_key_create(", "@adamas_spec_key_create(")
    .gsub("@pthread_key_delete(", "@adamas_spec_key_delete(")
end

module AdamasV2
  class ProjectNativeInstanceProgramBuilder
    def self.seal_without_foreign_key_preflight_for_spec(snapshot : ParsedSourceSnapshot) : ProjectNativeInstanceProgram
      budget = ProjectNominalIndexBudget.new(
        max_units: 8, max_nodes: 20_000_i64, max_require_edges: 16_i64, max_events: 20_000_i64,
        max_unit_depth: 4, max_ast_depth: 256, max_total_source_bytes: 65_536_i64,
      )
      origins = ProjectSourceOrigins.seal(snapshot, budget).as(ProjectSourceOriginsSealed).origins
      inventory = ProjectNativeInstanceInventory.build(origins, budget).as(ProjectNativeInstanceInventoryBuilt).inventory
      environment = SpecSupport::NativeInstanceBridge.pinned_environment
      bindings = ProjectNativeCoreBindingSet.build(environment, inventory).as(ProjectNativeCoreBindingsBuilt).bindings
      ProjectNativeInstanceProgramLowering.new(inventory, bindings).seal_without_foreign_key_preflight_for_spec
    end
  end

  private class ProjectNativeInstanceProgramLowering
    # Construct the otherwise complete source stream and let the program seal
    # check the private key independently of the builder's early refusal.
    def seal_without_foreign_key_preflight_for_spec : ProjectNativeInstanceProgram
      origins = @inventory.bridge.source_origins
      root = origins.root_origin
      statements = source_statements(root)
      start = statements.index!(&.kind.unless?)
      region = ProjectNativeInstanceForeignRetentionSource.resolve(root.tree, statements, start).not_nil!
      statements[0, start].select(&.kind.assign?).each { |statement| lower_assignment!(root, statement) }
      lower_foreign_retention!(root, statements[start], region)
      statements[start + region.statement_count..].each { |statement| lower_puts!(root, statement) }
      ProjectNativeInstanceProgram.issue(@inventory, @core_bindings, @instructions, validate_closure_and_get_require_order(origins))
    end
  end

  class ProjectNativeInstanceProgram
    def with_foreign_retention_for_spec(
      *,
      retained : ProjectNativeInstanceRootRef? = nil,
      empty_read_at : ProjectHirNodeHandle? = @foreign_retention.try(&.empty_read_at),
    ) : ProjectNativeInstanceProgram
      instructions = @instructions.map do |instruction|
        if instruction.is_a?(ProjectNativeInstanceForeignRetentionInstruction)
          ProjectNativeInstanceForeignRetentionInstruction.issue(
            instruction.borrowed,
            retained || instruction.retained,
            instruction.borrowed_at,
            instruction.acquired_at,
            empty_read_at,
            instruction.retained_at,
            instruction.retrieved_at,
            instruction.released_at,
            instruction.source,
          )
        else
          instruction
        end
      end
      self.class.issue(@inventory, @core_bindings, instructions, @require_order)
    end

    def without_alias_named_for_spec(name : String) : ProjectNativeInstanceProgram
      instructions = @instructions.reject do |instruction|
        instruction.is_a?(ProjectNativeInstanceAliasInstruction) && instruction.local_name == name
      end
      self.class.issue(@inventory, @core_bindings, instructions, @require_order)
    end
  end
end

describe "native instance foreign retention" do
  it "preserves the exact borrowed and retained same-class objects in debug and release" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-foreign-retention") do |scratch|
      fixture = File.read(File.join(FOREIGN_RETENTION_FIXTURE, "main.cr"))
      {
        "second" => {"38\n12\n", 0, 1},
        "first"  => {"12\n38\n", 1, 0},
      }.each do |selected, (expected, borrowed_id, retained_id)|
        project = File.join(scratch, selected)
        Dir.mkdir(project)
        source = fixture.sub("selected = second", "selected = #{selected}")
        if selected == "first"
          source = source.sub(
            "::ForeignSlot.gc_base(first.as(::Void*)) == first.as(::Void*)",
            "::ForeignSlot.gc_base(second.as(::Void*)) == second.as(::Void*)",
          )
          source = source.sub("puts(first.bump(1))", "puts(second.bump(1))")
        end
        File.write(File.join(project, "main.cr"), source)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)

        %w(debug release).each do |mode|
          baseline = observe_native_foreign_retention(project, File.join(scratch, "#{selected}-#{mode}-baseline"), mode)
          output = File.join(scratch, "#{selected}-#{mode}")
          observation = observe_native_foreign_retention(project, output, mode, report_enabled: true)
          observation.assembler_input.should eq(baseline.assembler_input)
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), output: stdout, error: stderr)
          status.success?.should be_true, "native #{mode}: #{stderr}"
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should be_empty

          ir = observation.assembler_input.not_nil!
          ir.should contain("call i32 @pthread_key_create(")
          ir.should contain("call i32 @pthread_setspecific(")
          ir.should contain("call ptr @pthread_getspecific(")
          ir.should contain("call i32 @pthread_key_delete(")
          ir.should contain("%foreign_retention_borrowed = load volatile ptr, ptr %root_slot_#{borrowed_id}")
          ir.should contain("%foreign_retention_retained = load volatile ptr, ptr %root_slot_#{retained_id}")
          ir.should contain("%foreign_retention_base = call ptr @GC_base(ptr %foreign_retention_borrowed)")
          ir.should contain("%foreign_retention_setspecific_status = call i32 @pthread_setspecific(i64 %foreign_retention_key_value, ptr %foreign_retention_retained)")
          ir.should contain("%foreign_retention_value_matches = icmp eq ptr %foreign_retention_tls_value, %foreign_retention_retained")

          report = observation.report.not_nil!
          effects = report.foreign_effects
          effects.size.should eq(2)
          effects.map(&.ffi_exposed).should eq([
            AdamasV2::ProjectNativeInstanceEffectState::KnownPresent,
            AdamasV2::ProjectNativeInstanceEffectState::KnownPresent,
          ])
          effects.map(&.foreign_retained).should eq([
            retained_id == 0 ? AdamasV2::ProjectNativeInstanceEffectState::KnownPresent : AdamasV2::ProjectNativeInstanceEffectState::KnownAbsent,
            retained_id == 1 ? AdamasV2::ProjectNativeInstanceEffectState::KnownPresent : AdamasV2::ProjectNativeInstanceEffectState::KnownAbsent,
          ])

          witness = report.program.foreign_retention.not_nil!
          witness.borrowed.should eq(AdamasV2::ProjectNativeInstanceRootRef.new(borrowed_id))
          witness.retained.should eq(AdamasV2::ProjectNativeInstanceRootRef.new(retained_id))
          snapshot = report.source_snapshot
          snapshot.resolve(witness.borrowed_at).name.should eq("gc_base")
          snapshot.resolve(witness.retained_at).name.should eq("pthread_setspecific")
          snapshot.resolve(witness.retrieved_at).name.should eq("pthread_getspecific")
          snapshot.resolve(witness.released_at).name.should eq("pthread_key_delete")
          snapshot.resolve(witness.source).kind.unless?.should be_true
          witness.empty_read_at.should be_nil
          expect_raises(ArgumentError, "foreign retention differs from its exact source calls") do
            report.program.with_foreign_retention_for_spec(empty_read_at: witness.retrieved_at)
          end

          borrowed_fact = effects[borrowed_id]
          borrowed_fact.borrowed_at.should eq(witness.borrowed_at)
          borrowed_fact.retained_at.should be_nil
          borrowed_fact.foreign_retained.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownAbsent)
          retained_fact = effects[retained_id]
          retained_fact.borrowed_at.should be_nil
          retained_fact.retained_at.should eq(witness.retained_at)
          retained_fact.retrieved_at.should eq(witness.retrieved_at)
          retained_fact.released_at.should eq(witness.released_at)

          allocation = report.program.constructions[retained_id]
          flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(report.program)
          flow.foreign_effects(allocation, max_operations: 1).should eq(retained_fact)
          flow.foreign_effects(allocation, max_operations: 0).unknown_reason.should eq(
            AdamasV2::ProjectNativeInstanceReferenceUnknown::BudgetExhausted,
          )
          flow.foreign_effects(report.program.constructions[borrowed_id], max_operations: 1).should eq(borrowed_fact)

          expect_raises(ArgumentError, "foreign retention differs from its exact source operands") do
            report.program.with_foreign_retention_for_spec(retained: AdamasV2::ProjectNativeInstanceRootRef.new(borrowed_id))
          end

          if selected == "second" && mode == "debug"
            failed_output = File.join(scratch, "missing-store")
            failed_observation = observe_native_foreign_retention(
              project,
              failed_output,
              mode,
              transform_ir: ->(input : String) { replace_foreign_status_with_success(input, "pthread_setspecific") },
            )
            failed_ir = failed_observation.assembler_input.not_nil!
            failed_ir.should_not contain("call i32 @pthread_setspecific(")
            failed_status_out = IO::Memory.new
            failed_status_err = IO::Memory.new
            failed_status = Process.run(
              File.join(failed_output, "bundle", "bin", "program"),
              output: failed_status_out,
              error: failed_status_err,
            )
            failed_status.exit_code?.should eq(1)
            failed_status_out.to_s.should be_empty
            failed_status_err.to_s.should be_empty
          end
        end
      end
    end
  end

  it "observes an empty private slot before storing and consumes the exact key in debug and release" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-key-lifetime") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = File.read(File.join(FOREIGN_RETENTION_FIXTURE, "main.cr"))
      store = source.index!("::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_setspecific")
      File.write(File.join(project, "main.cr"), source.insert(store, FOREIGN_EMPTY_KEY_GUARD))
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("38\n12\n")
      host = AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(
        scratch, File.join(FOREIGN_RETENTION_FIXTURE, "key_lifetime.c"), FOREIGN_RETENTION_MANIFEST,
      )

      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observation = observe_native_foreign_retention(
          project,
          output,
          mode,
          report_enabled: true,
          transform_ir: ->(input : String) { observe_foreign_key_calls(input) },
          link_object: host,
        )
        ir = observation.assembler_input.not_nil!
        ir.scan(/call ptr @pthread_getspecific\(i64 %foreign_retention_key_value\)/).size.should eq(2)
        ir.should contain("icmp eq ptr %foreign_retention_initial_value, null")
        report = observation.report.not_nil!
        witness = report.program.foreign_retention.not_nil!
        snapshot = report.source_snapshot
        snapshot.resolve(witness.acquired_at).name.should eq("pthread_key_create")
        empty_read = snapshot.resolve(witness.empty_read_at.not_nil!)
        empty_read.name.should eq("pthread_getspecific")
        empty_read.span.end_byte.should be < snapshot.resolve(witness.retained_at).span.start_byte
        expect_raises(ArgumentError, "foreign retention differs from its exact source calls") do
          report.program.with_foreign_retention_for_spec(empty_read_at: witness.retrieved_at)
        end
        expect_raises(ArgumentError, "foreign retention differs from its exact source calls") do
          report.program.with_foreign_retention_for_spec(empty_read_at: nil)
        end

        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(File.join(output, "bundle", "bin", "program"), output: stdout, error: stderr)
        status.exit_code?.should eq(0), "native #{mode}: #{stderr}"
        stdout.to_s.should eq(oracle[:stdout])
        stderr.to_s.should be_empty

        missing_delete = File.join(scratch, "#{mode}-missing-delete")
        observe_native_foreign_retention(
          project,
          missing_delete,
          mode,
          transform_ir: ->(input : String) { observe_foreign_key_calls(replace_foreign_status_with_success(input, "pthread_key_delete")) },
          link_object: host,
        )
        failure_out = IO::Memory.new
        failure_err = IO::Memory.new
        failure = Process.run(File.join(missing_delete, "bundle", "bin", "program"), output: failure_out, error: failure_err)
        failure.exit_code?.should eq(70)
        failure_out.to_s.should eq(oracle[:stdout])
        failure_err.to_s.should eq("owned TLS key was not consumed\n")
      end
    end
  end

  it "refuses an altered ABI or a pointer comparison against another same-class local" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-foreign-refusal") do |scratch|
      source = File.read(File.join(FOREIGN_RETENTION_FIXTURE, "main.cr"))
      wrong_width = source.sub(
        "pthread_key_create(key : ::UInt64*",
        "pthread_key_create(key : ::UInt32*",
      )
      wrong_width.should_not eq(source)
      wrong_comparison = source.sub(
        "::ForeignSlot.pthread_getspecific(key) == selected.as(::Void*)",
        "::ForeignSlot.pthread_getspecific(key) == first.as(::Void*)",
      )
      wrong_comparison.should_not eq(source)
      selected_as_key = source.gsub(/\bkey\b/, "selected")
      selected_as_key.should_not eq(source)
      private_key_violation = source.sub("selected = second\n", "selected = second\nkey = first\n")
        .sub("puts(first.bump(1))", "puts(key.bump(1))")
      private_key_violation.should_not eq(source)
      wrong_initial_key = source.insert(source.index!("::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_setspecific"),
        FOREIGN_EMPTY_KEY_GUARD.sub("(key)", "(0_u64)"))

      {
        "wrong-width"             => wrong_width,
        "wrong-same-class"        => wrong_comparison,
        "key-overwrites-object"   => selected_as_key,
        "key-used-outside-region" => private_key_violation,
        "wrong-initial-key"       => wrong_initial_key,
      }.each do |label, candidate|
        project = File.join(scratch, label)
        Dir.mkdir(project)
        root_path = File.join(project, "main.cr")
        File.write(root_path, candidate)
        output = File.join(scratch, "#{label}-output")
        result = native_foreign_retention_compiler(project).compile(
          root_path: root_path,
          output_directory: output,
          target: FOREIGN_RETENTION_TARGET,
          mode: "debug",
        )
        result.compiled?.should be_false, label
        File.exists?(output).should be_false, label
        Dir.glob(File.join(scratch, ".#{label}-output.adamas-native-*")).should be_empty
        if label == "key-used-outside-region"
          expect_raises(ArgumentError, "foreign retention differs from its exact source operands") do
            AdamasV2::ProjectNativeInstanceProgramBuilder.seal_without_foreign_key_preflight_for_spec(result.snapshot)
          end
        end
      end
    end
  end

  it "refuses reuse of the private key after its consuming call before publishing" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-consumed-key") do |scratch|
      source = File.read(File.join(FOREIGN_RETENTION_FIXTURE, "main.cr"))
      source = source.insert(source.index!("::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_setspecific"), FOREIGN_EMPTY_KEY_GUARD)
      continuation = source.index!("puts(selected.bump(1))")
      {
        "read"           => "::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_getspecific(key) == selected.as(::Void*)",
        "write"          => "::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_setspecific(key, selected.as(::Void*)) == 0",
        "delete"         => "::ForeignSlot.exit(1) unless ::ForeignSlot.pthread_key_delete(key) == 0",
        "copy"           => "saved = key",
        "read-in-rebind" => "key = key",
        "op-assign"      => "key += 1_u64",
        "capture"        => "2.times { puts(key) }",
        "proc-capture"   => "->(other : ::Int32) { key }",
      }.each do |label, reuse|
        project = File.join(scratch, label)
        Dir.mkdir(project)
        root_path = File.join(project, "main.cr")
        File.write(root_path, source.insert(continuation, reuse + "\n"))
        output = File.join(scratch, "#{label}-output")
        result = native_foreign_retention_compiler(project).compile(
          root_path: root_path,
          output_directory: output,
          target: FOREIGN_RETENTION_TARGET,
          mode: "debug",
        )
        result.compiled?.should be_false, label
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType), label
        diagnostic.message.should contain("foreign key 'key' was consumed by 'pthread_key_delete'"), label
        range = diagnostic.range.not_nil!
        key_start = continuation + reuse.rindex!("key")
        {range.start_byte, range.end_byte}.should eq({key_start, key_start + 3}), label
        File.exists?(output).should be_false, label
        Dir.glob(File.join(scratch, ".#{label}-output.adamas-native-*")).should be_empty
      end
    end
  end

  it "distinguishes a fresh binding from reading the consumed key" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-key-binding") do |scratch|
      source = File.read(File.join(FOREIGN_RETENTION_FIXTURE, "main.cr"))
      continuation = source.index!("puts(selected.bump(1))")
      root_path = File.join(scratch, "main.cr")
      {
        "rebind"          => {"key = 5_u64", "rebinding the private foreign key 'key' is outside the native instance slice"},
        "function-local"  => {"def twice(key : ::Int32) : ::Int32\n  key &+ key\nend", "root execution admits only object bindings and pinned puts"},
        "block-parameter" => {"2.times { |key| puts(key) }", "root execution admits only object bindings and pinned puts"},
        "proc-parameter"  => {"->(key : ::Int32) { key }", "root execution admits only object bindings and pinned puts"},
      }.each do |label, (statement, message)|
        File.write(root_path, source.insert(continuation, statement + "\n"))
        output = File.join(scratch, "#{label}-output")
        result = native_foreign_retention_compiler(scratch).compile(
          root_path: root_path,
          output_directory: output,
          target: FOREIGN_RETENTION_TARGET,
          mode: "debug",
        )
        result.compiled?.should be_false, label
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), label
        diagnostic.message.should contain(message), label
        if label == "rebind"
          range = diagnostic.range.not_nil!
          {range.start_byte, range.end_byte}.should eq({continuation, continuation + 3}), label
        end
        File.exists?(output).should be_false, label
      end
    end
  end

  it "refuses a foreign library with an added declaration" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-foreign-library-refusal") do |scratch|
      source = File.read(File.join(FOREIGN_RETENTION_FIXTURE, "main.cr"))
      widened = source.sub(
        "  fun exit(status : ::Int32) : ::NoReturn",
        "  fun exit(status : ::Int32) : ::NoReturn\n  fun extra_symbol() : ::Int32",
      )
      widened.should_not eq(source)
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      root_path = File.join(project, "main.cr")
      File.write(root_path, widened)
      output = File.join(scratch, "output")
      result = native_foreign_retention_compiler(project).compile(
        root_path: root_path,
        output_directory: output,
        target: FOREIGN_RETENTION_TARGET,
        mode: "debug",
      )
      result.compiled?.should be_false
      File.exists?(output).should be_false
    end
  end

  it "seals an otherwise unused same-class alias into the root source order" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-foreign-alias-seal") do |scratch|
      source = File.read(File.join(FOREIGN_RETENTION_FIXTURE, "main.cr"))
      source = source.sub("selected = second\n", "selected = second\nsame_class_alias = first\n")
      source.should_not eq(File.read(File.join(FOREIGN_RETENTION_FIXTURE, "main.cr")))
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      observation = observe_native_foreign_retention(project, File.join(scratch, "output"), report_enabled: true)
      program = observation.report.not_nil!.program
      alias_instruction = program.aliases.find! { |instruction| instruction.local_name == "same_class_alias" }
      alias_instruction.reference.should eq(AdamasV2::ProjectNativeInstanceRootRef.new(0))
      expect_raises(ArgumentError, "foreign retention requires the exact root statement order") do
        program.without_alias_named_for_spec("same_class_alias")
      end
    end
  end
end
