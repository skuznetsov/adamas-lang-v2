require "digest/sha256"
require "file_utils"
require "json"
require "set"
require "./project_scalar_emission_plan"
require "./mixed_stack_plan"
require "./llvm_scalar_contracts"
require "./llvm_scalar_scope"
require "./llvm_scalar_owned"
require "./llvm_scalar_descriptor"
require "./llvm_scalar_pending"
require "./llvm_scalar_event_loop"
require "./project_native_call_graph_emission_plan"
require "./scalar_c_export_abi"
require "./scalar_optimization"
require "./scalar_c_export_header"
require "./scalar_c_export_validation"
require "./native_target_facts"
require "./scheduler/object_proof"

module AdamasV2
  private class NativeBackendAbort < Exception
    getter code : NativeDiagnosticCode
    getter range : SourceSpan?

    def initialize(@code : NativeDiagnosticCode, message : String, @range : SourceSpan? = nil)
      super(message)
    end
  end

  private class NativeToolchain
    getter target : String

    @manifest_path : String
    @root : String
    @document : JSON::Any
    @target : String

    def initialize(@manifest_path : String)
      @manifest_path = File.expand_path(@manifest_path)
      @root = File.expand_path("../..", File.dirname(@manifest_path))
      @document = JSON.parse(File.read(@manifest_path))
      @target = @document["target"].as_s
    end

    def verify! : Nil
      verify_oracle_manifest!
      verify_sdk!
      verify_declared_arguments!
      verify_tools!
      verify_resolved_linker!
      verify_link_inputs!
    rescue abort : NativeBackendAbort
      raise abort
    rescue error : Exception
      raise NativeBackendAbort.new(NativeDiagnosticCode::ToolchainMismatch, "native toolchain verification failed: #{error.message}")
    end

    def tool_path(name : String) : String
      @document["tools"][name]["path"].as_s
    end

    def link_arguments : Array(String)
      @document["link_arguments"].as_a.map(&.as_s)
    end

    private def verify_oracle_manifest! : Nil
      reference = @document["oracle_manifest"]
      path = File.expand_path(File.join(@root, reference["path"].as_s))
      verify_hash!(path, reference["sha256"].as_s, "pinned oracle manifest")
    end

    private def verify_sdk! : Nil
      sdk = @document["sdk"]
      settings_path = sdk["settings_path"].as_s
      verify_hash!(settings_path, sdk["settings_sha256"].as_s, "SDK settings")
      settings = JSON.parse(File.read(settings_path))
      version = settings["Version"].as_s?
      unless version == sdk["version"].as_s
        mismatch("SDK settings version differs from the native manifest")
      end

      configured_sdk = File.expand_path(sdk["path"].as_s)
      unless File.directory?(configured_sdk)
        mismatch("declared macOS SDK is unavailable")
      end
      verify_hash!(@document["link_inputs"].as_a.find { |input| input["name"].as_s == "SDK libSystem TAPI stub" }.not_nil!["path"].as_s,
        @document["link_inputs"].as_a.find { |input| input["name"].as_s == "SDK libSystem TAPI stub" }.not_nil!["sha256"].as_s,
        "SDK libSystem TAPI stub")
    end

    private def verify_tools! : Nil
      @document["tools"].as_h.each do |name, tool|
        path = tool["path"].as_s
        verify_hash!(path, tool["sha256"].as_s, "#{name} executable")
        args = tool["version_args"].as_a.map(&.as_s)
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        environment = {
          "DEVELOPER_DIR" => @document["sdk"]["developer_dir"].as_s,
          "SDKROOT"       => @document["sdk"]["path"].as_s,
          "LDFLAGS"       => nil,
          "CPPFLAGS"      => nil,
        }
        status = Process.run(path, args, output: stdout, error: stderr, env: environment)
        unless status.success?
          mismatch("#{name} version probe failed: #{stderr.to_s.strip}")
        end
        version_output = stdout.to_s + stderr.to_s
        unless version_output.includes?(tool["version_contains"].as_s)
          mismatch("#{name} version output differs from the native manifest: #{version_output.inspect}")
        end
      end
      unless @document["llvm_version"].as_s == "22.1.8"
        mismatch("unsupported LLVM version in native manifest")
      end
    end

    private def verify_resolved_linker! : Nil
      linker = @document["resolved_linker"]
      expected_path = linker["path"].as_s
      environment = tool_environment
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(linker["resolver"].as_s, linker["resolver_args"].as_a.map(&.as_s), output: stdout, error: stderr, env: environment)
      unless status.success? && stdout.to_s.strip == expected_path
        mismatch("xcrun did not resolve the declared native linker: #{stdout.to_s.strip}")
      end

      verify_hash!(expected_path, linker["sha256"].as_s, "resolved linker executable")
      version_stdout = IO::Memory.new
      version_stderr = IO::Memory.new
      version_status = Process.run(expected_path, linker["version_args"].as_a.map(&.as_s), output: version_stdout, error: version_stderr, env: environment)
      version_output = version_stdout.to_s + version_stderr.to_s
      unless version_status.success? && version_output.includes?(linker["version_contains"].as_s)
        mismatch("resolved linker version differs from the native manifest: #{version_output.inspect}")
      end
    end

    private def verify_link_inputs! : Nil
      @document["link_inputs"].as_a.each do |input|
        verify_hash!(input["path"].as_s, input["sha256"].as_s, input["name"].as_s)
      end
    end

    private def verify_declared_arguments! : Nil
      sdk = @document["sdk"]
      expected = [
        "-target", @target,
        "-isysroot", sdk["path"].as_s,
        "-mmacosx-version-min=#{@document["minimum_macos_version"].as_s}",
        "-fuse-ld=/usr/bin/ld",
      ]
      unless link_arguments == expected
        mismatch("native link arguments must explicitly pin target, SDK, deployment minimum, and /usr/bin/ld")
      end
      unless @document["tools"]["linker"]["path"].as_s == "/usr/bin/ld"
        mismatch("native linker path must be /usr/bin/ld")
      end
      resolved_linker = @document["resolved_linker"]
      unless resolved_linker["resolver"].as_s == "/usr/bin/xcrun" &&
             resolved_linker["resolver_args"].as_a.map(&.as_s) == ["--find", "ld"] &&
             resolved_linker["path"].as_s == File.join(sdk["developer_dir"].as_s, "usr/bin/ld")
        mismatch("resolved linker must be the explicit DeveloperDir tool selected by xcrun")
      end
      mach_o = @document["mach_o"]
      unless mach_o["cpu_type"].as_s == "arm64" &&
             mach_o["platform"].as_s == "macOS" &&
             mach_o["minimum_version"].as_s == @document["minimum_macos_version"].as_s &&
             mach_o["sdk_version"].as_s == sdk["version"].as_s
        mismatch("Mach-O expectations do not match the declared native target")
      end
    end

    private def verify_hash!(path : String, expected : String, name : String) : Nil
      unless File.file?(path)
        mismatch("#{name} is missing: #{path}")
      end
      actual = File.open(path) { |file| Digest::SHA256.hexdigest(file) }
      unless actual == expected
        mismatch("#{name} hash differs from the native manifest: #{path}")
      end
    end

    private def tool_environment : Hash(String, String?)
      {
        "DEVELOPER_DIR" => @document["sdk"]["developer_dir"].as_s,
        "SDKROOT"       => @document["sdk"]["path"].as_s,
        "LDFLAGS"       => nil,
        "CPPFLAGS"      => nil,
      }
    end

    private def mismatch(message : String) : NoReturn
      raise NativeBackendAbort.new(NativeDiagnosticCode::ToolchainMismatch, message)
    end
  end

  private class ScalarLLVMEmitter
    include ScalarContractEmission

    @tree : ScalarTree
    @program : ScalarProgram?
    @emission_plan : ScalarEmissionPlan?
    @project_program : ProjectScalarProgram?
    @project_emission_plan : ProjectScalarEmissionPlan?
    @pending_owner : ScalarPendingPlan?
    @graph_program : ProjectNativeCallGraphProgram?
    @graph_emission_plan : ProjectNativeCallGraphEmissionPlan?
    @harness : Bool
    @local_types : Array(ScalarValueType)
    @lines : Array(String)
    @next_temporary : Int32
    @next_label : Int32
    @export_transport_symbols : Bool
    @direct_export : Tuple(FunctionRef | NominalStaticMethodRef, String)? = nil
    @status_map : ScalarStatusMap? = nil
    @export_optimization : ScalarOptimizationMode? = nil
    @known_union_tests : Hash(NodeRef, Bool)? = nil

    def initialize(
      @tree : ScalarTree,
      @harness : Bool,
      @program : ScalarProgram? = nil,
      @emission_plan : ScalarEmissionPlan? = nil,
      @project_program : ProjectScalarProgram? = nil,
      @project_emission_plan : ProjectScalarEmissionPlan? = nil,
      @graph_program : ProjectNativeCallGraphProgram? = nil,
      @graph_emission_plan : ProjectNativeCallGraphEmissionPlan? = nil,
      @mixed_plan : MixedStackPlan? = nil,
    )
      if mixed = @mixed_plan
        unless mixed.class == MixedStackPlan && mixed.main.same?(@tree) && !@program && !@project_program && !@graph_program
          raise ArgumentError.new("mixed emission requires its own validated main")
        end
      end
      if program = @program
        raise ArgumentError.new("single-unit, project, and graph programs cannot share one emitter") if @project_program || @project_emission_plan || @graph_program || @graph_emission_plan
        plan = @emission_plan || raise ArgumentError.new("program emission requires a scalar emission plan")
        raise ArgumentError.new("scalar emission plan belongs to another program") unless plan.bound_to?(program)
      elsif @emission_plan
        raise ArgumentError.new("scalar emission plan requires its bound program")
      end
      if project_program = @project_program
        raise ArgumentError.new("project programs require exact validated input") unless project_program.class == ProjectScalarProgram
        plan = @project_emission_plan || raise ArgumentError.new("project emission requires a project emission plan")
        raise ArgumentError.new("project emission plan belongs to another program") unless plan.bound_to?(project_program)
      elsif @project_emission_plan
        raise ArgumentError.new("project emission plan requires its bound project program")
      end
      if graph_program = @graph_program
        raise ArgumentError.new("graph programs require exact validated input") unless graph_program.class == ProjectNativeCallGraphProgram
        plan = @graph_emission_plan || raise ArgumentError.new("graph emission requires a graph emission plan")
        raise ArgumentError.new("graph emission plan belongs to another program") unless plan.bound_to?(graph_program)
      elsif @graph_emission_plan
        raise ArgumentError.new("graph emission plan requires its bound graph program")
      end
      if (@program || @emission_plan) && (@project_program || @project_emission_plan || @graph_program || @graph_emission_plan) ||
         (@project_program || @project_emission_plan) && (@graph_program || @graph_emission_plan)
        raise ArgumentError.new("scalar, project, and graph emission inputs are mutually exclusive")
      end
      @local_types = @tree.local_types
      @lines = [] of String
      @next_temporary = 0
      @next_label = 0
      @export_transport_symbols = false
    end

    def emit : String
      @lines << "source_filename = \"adamas-v2-scalar\""
      emit_checked_arithmetic_declarations
      if @harness || @mixed_plan.try(&.prints?)
        @lines << "declare i32 @printf(ptr, ...)"
      end
      add_format("fmt_root", "%d\n") if @mixed_plan.try(&.prints?)
      if @harness
        add_format("fmt_no_value", "NO_VALUE\n")
        add_format("fmt_value", "VALUE %d\n")
        add_format("fmt_bool", "VALUE_BOOL %s\n")
        add_format("fmt_overflow", "OVERFLOW\n")
        add_format("bool_true", "true")
        add_format("bool_false", "false")
      end
      @lines << ""
      if @program || @project_program || @graph_program || @mixed_plan
        entries = if mixed = @mixed_plan
                    mixed.callable_entries
                  elsif graph_plan = @graph_emission_plan
                    graph_plan.callable_entries
                  elsif project_plan = @project_emission_plan
                    project_plan.callable_entries
                  else
                    plan = @emission_plan || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "program has no scalar emission plan")
                    plan.callable_entries
                  end
        entries.each { |entry| emit_callable(entry) }
        @lines << ""
      end
      emit_evaluator
      @lines << ""
      @harness ? emit_harness_main : emit_product_main
      @lines.join("\n") + "\n"
    end

    def emit_export(optimization : ScalarOptimizationMode) : String
      plan = @project_emission_plan
      unless plan && plan.class == ProjectScalarEmissionPlan
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "scalar export requires a validated project plan")
      end
      export = plan.program.export || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "project has no validated scalar export")
      entry = plan.export_entry || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "project scalar export has no validated emission entry")
      export_kind = export.kind
      @export_transport_symbols = true
      # The sealed integer export graph needs no overflow status or ABI adapter.
      if export_kind.scalar? && !plan.callable_entries.any?(&.body.failure_type)
        @direct_export = {entry.reference, export.name}
      end
      @export_optimization = optimization unless optimization.direct?
      @lines << "source_filename = \"adamas-v2-scalar-export\""
      emit_checked_arithmetic_declarations
      if plan.callable_entries.any?(&.body.descriptor)
        @lines << "declare i64 @read(i32, ptr, i64)"
        @lines << "declare i32 @close(i32)"
        @lines << "declare ptr @__error()"
        @lines << "declare i32 @fcntl(i32, i32, ...)" if plan.pending
      end
      if export_kind.hosted_frame?
        @lines << "%adamas.frame.stage = type { i32, i32, i1 }"
      end
      @lines << ""
      plan.callable_entries.each { |callable| emit_callable(callable) }
      case export_kind
      when .hosted_frame?
        emit_hosted_frame_export_wrapper(entry, export)
      when .borrowed_bytes?, .borrowed_int32?, .scalar?
        if pending = plan.pending
          emit_pending_export_wrapper(entry, export, pending)
          emit_event_loop(export, pending)
        elsif !@direct_export && !export.abi.status_map
          emit_result_export_wrapper(entry, export)
        end
      end
      @lines.join("\n") + "\n"
    end

    private def emit_callable(entry : ScalarEmissionEntry) : Nil
      @tree = entry.body
      reset_scope
      @known_union_tests = @export_optimization.try { |mode| ScalarOptimizationSchedule.run(@tree, mode) }
      @local_types = @tree.local_types
      @next_temporary = 0
      @next_label = 0

      parameter_types = entry.parameter_types
      arguments = incoming_arguments(parameter_types)
      failure_type = @tree.failure_type
      if failure_type && !@project_program
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "typed failure requires a scalar project function")
      end
      export = @project_program.try(&.export)
      @status_map = export && export.reference == entry.reference ? export.abi.status_map : nil
      result_type = entry.result_type
      if @status_map
        arguments << "ptr %result"
        return_type = "i32"
      elsif @direct_export
        return_type = llvm_type(result_type)
      else
        arguments << "ptr %result"
        arguments << "ptr %error" if failure_type
        return_type = failure_type ? "i2" : "i1"
      end
      @pending_owner = nil
      if pending = @project_emission_plan.try(&.pending)
        if entry.reference == pending.reader
          arguments << "ptr %pending.buffer" << "ptr %pending.position" << "ptr %pending.budget"
        elsif entry.reference == pending.owner || entry.reference == pending.entry
          @pending_owner = pending if entry.reference == pending.owner
          arguments << "ptr %pending.state" << "ptr %pending.budget"
        end
      end
      public_name = @status_map ? export.not_nil!.name : direct_export_name(entry)
      linkage = public_name ? "" : "internal "
      @lines << "define #{linkage}#{return_type} @#{public_name || transport_symbol(entry)}(#{arguments.join(", ")}) {"
      @lines << "entry:"
      if adapter = @tree.descriptor
        emit_descriptor_adapter(adapter)
        @lines << "}" << ""
        return
      end
      if @status_map
        @lines << "  %missing.output = icmp eq ptr %result, null"
        @lines << "  br i1 %missing.output, label %export.invalid, label %export.invoke"
        emit_label("export.invalid")
        @lines << "  ret i32 -1"
        emit_label("export.invoke")
      end
      emit_local_allocations
      if @tree.has_cleanup?
        emit_owned_allocations if @tree.owned_cursor
        @lines << "  %scope.value = alloca #{llvm_type(result_type)}#{local_alignment(result_type)}"
      end
      parameter_types.each_with_index do |type, index|
        @lines << "  store #{llvm_type(type)} %arg#{index}, ptr %local#{index}, align #{llvm_alignment(type)}"
      end
      emit_tree_scratch_allocations
      if @pending_owner
        @lines << "  %pending.buffer = getelementptr i64, ptr %pending.state, i64 #{ScalarPendingPlan::BUFFER_WORD}"
        @lines << "  %pending.position = getelementptr i64, ptr %pending.state, i64 2"
        @lines << "  %pending.phase = load i64, ptr %pending.state, align 8"
        @lines << "  %pending.resume = icmp eq i64 %pending.phase, 2"
        @lines << "  br i1 %pending.resume, label %pending.continue, label %pending.start"
        emit_label("pending.start")
      end
      @tree.contracts.try { |checks| emit_contract_checks(checks.preconditions) }

      last_value = emit_value(@tree.root)
      unless @tree.terminates?(@tree.root)
        case result_type
        when .int32?, .u_int32?, .u_int64?, .byte_offset?, .byte_count?, .bool?, .frame_status?, .enum_value?
          value = last_value || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "function result has no LLVM value")
          emit_success_exit(result_type, value)
        else
          raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "function has no supported result storage")
        end
      end
      emit_scope_completion(result_type)
      @lines << "}"
      @lines << ""
    end

    private def emit_local_allocations : Nil
      @local_types.each_with_index do |type, slot|
        if slot != 0 && (pending = @pending_owner)
          @lines << "  %local#{slot} = getelementptr i64, ptr %pending.state, i64 #{pending.local_word(slot)}"
        else
          @lines << "  %local#{slot} = alloca #{llvm_type(type)}#{local_alignment(type)}"
        end
      end
    end

    private def emit_tree_scratch_allocations : Nil
      @tree.nodes.each do |node|
        if node.kind.if? || node.kind.unless?
          type = @tree.value_type(node.ref)
          unless type.no_value?
            @lines << "  %ifout#{node.ref.index} = alloca #{llvm_type(type)}#{local_alignment(type)}"
          end
        elsif node.kind.and? || node.kind.or?
          @lines << "  %logicout#{node.ref.index} = alloca i1, align 1"
        elsif node.kind.compare_chain?
          @lines << "  %chainout#{node.ref.index} = alloca i1, align 1"
          node.comparison_middle_policies.each_with_index do |policy, middle_index|
            next unless policy.materialize_once?

            type = @tree.value_type(node.children[middle_index + 1])
            @lines << "  %chainmid#{node.ref.index}_#{middle_index} = alloca #{llvm_type(type)}, align #{llvm_alignment(type)}"
          end
        elsif node.kind.match? || node.kind.match_call?
          type = @tree.value_type(node.ref)
          unless type.no_value?
            @lines << "  %matchout#{node.ref.index} = alloca #{llvm_type(type)}#{local_alignment(type)}"
          end
        end
        if node.kind.call? && !@direct_export
          # Registration operands describe adapters. Their outcomes have
          # dedicated storage and no call-site consumer.
          if (plan = @tree.owned_cursor) && node.ref.in?(plan.read, plan.close)
            next
          end
          type = node.call_result_type || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "FunctionCall has no result type")
          @lines << "  %callout#{node.ref.index} = alloca #{llvm_type(type)}, align #{llvm_alignment(type)}"
          if node.kind.try_call? || node.kind.handled_call? || node.kind.match_call?
            target = resolve_call_entry(node)
            error_type = target.body.failure_type || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "TryCall target has no typed failure")
            @lines << "  %callerr#{node.ref.index} = alloca #{llvm_type(error_type)}, align #{llvm_alignment(error_type)}"
          end
        end
      end
    end

    private def emit_evaluator : Nil
      reset_scope
      @tree = @program.try(&.main) || @project_program.try(&.main) || @graph_program.try(&.main) || @mixed_plan.try(&.main) || @tree
      if @tree.failure_type
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "standalone scalar evaluation cannot return typed failure")
      end
      @local_types = @tree.local_types
      @next_temporary = 0
      @next_label = 0
      linkage = @project_program.try(&.source_origins.adamas_modules?) ? "internal " : ""
      @lines << "define #{linkage}i1 @adamas_eval(ptr %out_int, ptr %out_bool, ptr %has_value, ptr %is_bool) {"
      @lines << "entry:"
      emit_local_allocations
      emit_tree_scratch_allocations
      @lines << "  store i1 false, ptr %has_value, align 1"
      @lines << "  store i1 false, ptr %is_bool, align 1"
      root = @tree.resolve(@tree.root)
      last_value = nil.as(String?)
      root.children.each do |child|
        last_value = emit_value(child)
        if @mixed_plan.try(&.prints?(child))
          @lines << "  call i32 (ptr, ...) @printf(ptr @fmt_root, i32 #{last_value.not_nil!})"
        end
      end
      case @tree.result_type
      when .int32?
        value = last_value || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "Int32 result has no LLVM value")
        @lines << "  store i32 #{value}, ptr %out_int, align 4"
        @lines << "  store i1 false, ptr %is_bool, align 1"
        @lines << "  store i1 true, ptr %has_value, align 1"
      when .u_int32?, .byte_offset?, .byte_count?, .borrowed_bytes?, .byte_remainder?, .enum_value?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "standalone scalar evaluation cannot return #{@tree.result_type}")
      when .bool?
        value = last_value || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "Bool result has no LLVM value")
        @lines << "  store i1 #{value}, ptr %out_bool, align 1"
        @lines << "  store i1 true, ptr %is_bool, align 1"
        @lines << "  store i1 true, ptr %has_value, align 1"
      when .u_int64?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "standalone scalar evaluation cannot return UInt64")
      when .no_value?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "NoValue result unexpectedly has an LLVM value") if last_value
      end
      @lines << "  ret i1 false"
      @lines << "}"
    end

    private def emit_value(ref : NodeRef) : String?
      node = @tree.resolve(ref)
      case node.kind
      when .sequence?
        last = nil.as(String?)
        node.children.each do |child|
          last = emit_value(child)
          break if @tree.terminates?(child)
        end
        last
      when .group?
        emit_value(node.children.first)
      when .int32_literal?, .u_int32_literal?, .u_int64_literal?
        node.value.not_nil!.to_s
      when .failure_variant?
        tag = node.value.not_nil!.to_s
        @tree.failure_type.try(&.enum_value?) ? enum_tag_constant(tag) : tag
      when .enum_literal?
        emit_enum_literal(node)
      when .bool?
        node.bool_value.not_nil! ? "true" : "false"
      when .union_wrap?
        emit_union_wrap(node)
      when .union_test?
        emit_union_test(node)
      when .stack_object_init?
        slot = node.local_slot.not_nil!
        node.children.each_with_index do |child, index|
          value = emit_value(child).not_nil!
          emit_store(@local_types[slot + index], value, "%local#{slot + index}")
        end
        @tree.contracts.try { |checks| emit_contract_checks(checks.invariants(node.ref)) }
        nil
      when .stack_object_read?
        temporary = temp
        slot = node.local_slot.not_nil!
        type = @local_types[slot]
        @lines << "  #{temporary} = load #{llvm_type(type)}, ptr %local#{slot}#{local_alignment(type)}"
        temporary
      when .local_read?
        temporary = temp
        slot = node.local_slot.not_nil!
        type = @local_types[slot]
        @lines << "  #{temporary} = load #{llvm_type(type)}, ptr %local#{slot}#{local_alignment(type)}"
        temporary
      when .assign?
        value = emit_value(node.children.first).not_nil!
        slot = node.local_slot.not_nil!
        emit_store(@local_types[slot], value, "%local#{slot}")
        value
      when .discard_assign?
        emit_value(node.children.first).not_nil!
      when .local_op_assign_checked?
        # The first child loads the old slot before any RHS effects. The
        # checked helper returns only on its non-overflow continuation, so the
        # store cannot occur on the overflow path.
        old_value = emit_value(node.children.first).not_nil!
        right_value = emit_value(node.children.last).not_nil!
        operator = node.local_op_assignment_operator ||
                   raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "LocalOpAssignChecked has no operator")
        value = emit_checked_arithmetic(ScalarLocalOpAssignmentPlan.intrinsic(operator), old_value, right_value)
        slot = node.local_slot || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "LocalOpAssignChecked has no local slot")
        @lines << "  store i32 #{value}, ptr %local#{slot}, align 4"
        value
      when .add_checked?, .subtract_checked?, .multiply_checked?
        left = emit_value(node.children.first).not_nil!
        right = emit_value(node.children.last).not_nil!
        value_type = @tree.value_type(node.ref)
        intrinsic = case node.kind
                    when .add_checked?      then value_type.u_int64? || value_type.byte_unit? ? "uadd" : "sadd"
                    when .subtract_checked? then value_type.u_int64? || value_type.byte_unit? ? "usub" : "ssub"
                    else
                      "smul"
                    end
        emit_checked_arithmetic(intrinsic, left, right, value_type)
      when .subtract_wrapping?
        left = emit_value(node.children.first).not_nil!
        right = emit_value(node.children.last).not_nil!
        result = temp
        @lines << "  #{result} = sub i32 #{left}, #{right}"
        result
      when .positive?
        emit_value(node.children.first)
      when .negate_checked?
        operand = emit_value(node.children.first).not_nil!
        emit_checked_arithmetic("ssub", "0", operand)
      when .boolean_not?
        operand = emit_value(node.children.first).not_nil!
        result = temp
        @lines << "  #{result} = xor i1 #{operand}, true"
        result
      when .compare?
        emit_comparison(node)
      when .compare_chain?
        emit_compare_chain(node)
      when .membership?
        emit_membership(node)
      when .and?, .or?
        emit_logical(node)
      when .if?
        emit_if(node)
      when .unless?
        emit_if(node, invert_condition: true)
      when .while?
        emit_while(node)
      when .match?
        emit_match(node)
      when .match_call?
        emit_match_call(node)
      when .call?
        emit_call(node)
      when ScalarNodeKind::FailureReturn
        emit_failure_return(node)
      when .success_return?
        operand = node.children.first
        value = emit_value(operand).not_nil!
        emit_success_exit(@tree.value_type(operand), value)
        nil
      when .cursor_break?
        emit_owned_break
        nil
      when .own_cursor?
        register_owned(node)
        nil
      when .defer_call?
        register_cleanup(@tree.resolve(node.children.first))
        nil
      when ScalarNodeKind::ByteCountFromUInt64
        emit_byte_count_from_uint64(node)
      when ScalarNodeKind::BorrowedInt32Load, ScalarNodeKind::BorrowedInt32Store
        emit_borrowed_int32(node)
      when ScalarNodeKind::BorrowedBytesStart
        emit_borrowed_bytes_start(node)
      when ScalarNodeKind::BorrowedBytesSize
        emit_borrowed_bytes_size(node)
      when ScalarNodeKind::BorrowedBytesNull
        emit_borrowed_bytes_null(node)
      when ScalarNodeKind::TryReadU16BE
        emit_borrowed_read_u16_be(node)
      when ScalarNodeKind::TakeU16BE
        emit_take_u16_be(node)
      when ScalarNodeKind::UInt32ToUInt64
        emit_uint32_to_uint64(node)
      when ScalarNodeKind::FrameStatusLiteral
        emit_frame_status_literal(node)
      when ScalarNodeKind::FrameStageOutput
        emit_frame_stage_output(node)
      else
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "unknown scalar node in LLVM emitter")
      end
    end

    private def resolve_call_entry(node : ScalarNode) : ScalarEmissionEntry
      call_target = node.call_target || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "scalar call has no tagged target")
      if mixed = @mixed_plan
        mixed.resolve(call_target)
      elsif graph_plan = @graph_emission_plan
        graph_plan.resolve(call_target)
      elsif project_plan = @project_emission_plan
        project_plan.resolve(call_target)
      else
        plan = @emission_plan || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "scalar call requires a validated emission plan")
        plan.resolve(call_target)
      end
    end

    private def emit_call(node : ScalarNode) : String
      target = resolve_call_entry(node)
      parameter_types = target.parameter_types
      arguments = node.children
      values = [] of String
      if node.kind.stack_method_call?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "stack receiver requires a mixed plan") unless @mixed_plan
        first = node.local_slot.not_nil!
        fields = @tree.stack_receiver(node.ref).field_types
        unless parameter_types.first(fields.size) == fields
          raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "receiver fields differ from the target")
        end
        fields.each_with_index do |type, i|
          value = temp
          @lines << "  #{value} = load #{llvm_type(type)}, ptr %local#{first + i}#{local_alignment(type)}"
          values << "#{llvm_type(type)} #{value}"
        end
        parameter_types = parameter_types.skip(fields.size)
      end
      failure_type = target.body.failure_type
      if node.kind.try_call?
        unless failure_type && failure_type == @tree.failure_type
          raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "TryCall requires matching typed failure channels")
        end
      elsif handler = node.handler
        unless failure_type && arguments.size == parameter_types.size + handler.arms.size
          raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "handled call lost its failure channel or arms")
        end
        arguments = arguments.first(parameter_types.size)
      elsif failure_type
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "FunctionCall target unexpectedly has typed failure")
      end
      unless arguments.size == parameter_types.size
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "scalar call argument count differs from validated target")
      end
      unless node.call_result_type == target.result_type
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "scalar call result type differs from validated target")
      end

      arguments.each_with_index do |argument, index|
        value = emit_value(argument).not_nil!
        unless @tree.value_type(argument) == parameter_types[index]
          raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "scalar call argument type differs from validated target")
        end
        values << "#{llvm_type(parameter_types[index])} #{value}"
      end
      emit_invocation(node, target, values)
    end

    private def emit_fallible_status(node : ScalarNode, target : ScalarEmissionEntry, values : Array(String)) : String
      if cached = emit_owned_status(node)
        return cached
      end
      values << "ptr %callerr#{node.ref.index}"
      resumable = @project_emission_plan.try(&.pending).try(&.owner) == target.reference
      values << "ptr %pending.state" << "ptr %pending.budget" if resumable
      status = temp
      @lines << "  #{status} = call i2 @#{transport_symbol(target)}(#{values.join(", ")})"
      if resumable
        # Suspension bypasses the export's typed handlers and result store.
        @lines << "  %pending.suspended = icmp eq i2 #{status}, 3"
        @lines << "  br i1 %pending.suspended, label %pending.yield, label %pending.finish"
        emit_label("pending.yield")
        @lines << "  ret i1 false"
        emit_label("pending.finish")
      end
      status
    end

    private def emit_invocation(node : ScalarNode, target : ScalarEmissionEntry, values : Array(String)) : String
      failure_type = target.body.failure_type
      if @direct_export
        result = temp
        @lines << "  #{result} = call #{llvm_type(target.result_type)} @#{transport_symbol(target)}(#{values.join(", ")})"
        return result
      end

      values << "ptr %callout#{node.ref.index}"
      label_id = @next_label
      @next_label += 1
      if failure_type
        status = emit_fallible_status(node, target, values)
        success_label = "call.success.#{label_id}"
        failure_label = "call.failure.#{label_id}"
        overflow_label = "call.overflow.#{label_id}"
        invalid_label = "call.invalid.#{label_id}"
        @lines << "  switch i2 #{status}, label %#{invalid_label} ["
        @lines << "    i2 0, label %#{success_label}"
        @lines << "    i2 1, label %#{failure_label}"
        @lines << "    i2 2, label %#{overflow_label}"
        @lines << "  ]"
        emit_label(failure_label)
        error = temp
        @lines << "  #{error} = load #{llvm_type(failure_type)}, ptr %callerr#{node.ref.index}, align #{llvm_alignment(failure_type)}"
        if handler = node.handler
          emit_failure_handler(node, handler, error, failure_type, label_id, success_label, invalid_label)
        else
          emit_store(failure_type, error, "%error")
          emit_typed_failure_exit
        end
        emit_label(overflow_label)
        emit_overflow_exit
        emit_label(invalid_label)
        @lines << "  unreachable"
        emit_label(success_label)
      else
        status = temp
        @lines << "  #{status} = call i1 @#{transport_symbol(target)}(#{values.join(", ")})"
        overflow_label = "call.overflow.#{label_id}"
        continue_label = "call.continue.#{label_id}"
        @lines << "  br i1 #{status}, label %#{overflow_label}, label %#{continue_label}"
        emit_label(overflow_label)
        emit_overflow_exit
        emit_label(continue_label)
      end

      result_type = target.result_type
      result = temp
      @lines << "  #{result} = load #{llvm_type(result_type)}, ptr %callout#{node.ref.index}, align #{llvm_alignment(result_type)}"
      result
    end

    private def emit_failure_handler(node : ScalarNode, handler : ScalarFailureHandler, error : String, failure_type : ScalarValueType,
                                     label_id : Int32, success_label : String, invalid_label : String) : Nil
      tags = handler.tags
      unless tags.empty?
        tag = failure_type.enum_value? ? emit_enum_tag(error) : error
        @lines << "  switch i32 #{tag}, label %#{invalid_label} ["
        tags.each_with_index { |tag, index| @lines << "    i32 #{tag}, label %recover.#{label_id}.#{index}" }
        @lines << "  ]"
      end
      if handler.status_export?
        map = @status_map || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "unbound C status mapping")
        map.codes.each_with_index do |code, index|
          emit_label("recover.#{label_id}.#{index}")
          @lines << "  ret i32 #{code}"
        end
      else
        node.children.last(handler.arms.size).each_with_index do |arm, index|
          emit_label("recover.#{label_id}.#{index}") unless tags.empty?
          value = emit_value(arm).not_nil!
          emit_store(node.call_result_type.not_nil!, value, "%callout#{node.ref.index}")
          @lines << "  br label %#{success_label}"
        end
      end
    end

    private def emit_match(node : ScalarNode) : String?
      plan = node.match_plan || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "Match has no dispatch plan")
      children = node.children
      subject_ref = children.first
      subject = emit_value(subject_ref) || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "Match subject has no LLVM value")
      subject_type = @tree.value_type(subject_ref)
      label_id = @next_label
      @next_label += 1
      invalid_label = "match.invalid.#{label_id}"
      ordered = plan.guard_count > 0 || plan.tests.any? { |tests| !tests.empty? }
      if ordered
        emit_match_search(children, plan, subject, subject_type, (0...plan.arm_count).to_a, label_id, invalid_label)
      else
        emit_match_switch(plan, subject, subject_type, label_id, invalid_label)
      end
      emit_label(invalid_label)
      @lines << "  unreachable"
      emit_match_arms(node, plan, plan.arm_refs(children), label_id,
        ordered ? nil : subject, ordered ? nil : subject_type)
    end

    private def emit_match_call(node : ScalarNode) : String?
      plan = node.match_plan || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "MatchCall has no dispatch plan")
      target = resolve_call_entry(node)
      failure_type = target.body.failure_type || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "MatchCall target has no typed failure")
      success_indices = plan.success_indices
      unless !@direct_export && node.call_result_type == target.result_type && !success_indices.empty?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "MatchCall requires a typed result and success arms")
      end

      children = node.children
      parameter_types = target.parameter_types
      argument_count = parameter_types.size
      arms = plan.arm_refs(children)
      unless arms.size == plan.arm_count
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "MatchCall arms differ from its dispatch plan")
      end
      values = [] of String
      children.first(argument_count).each_with_index do |argument, index|
        type = parameter_types[index]
        unless @tree.value_type(argument) == type
          raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "MatchCall argument type differs from validated target")
        end
        value = emit_value(argument) || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "MatchCall argument has no LLVM value")
        values << "#{llvm_type(type)} #{value}"
      end
      values << "ptr %callout#{node.ref.index}"
      status = emit_fallible_status(node, target, values)

      label_id = @next_label
      @next_label += 1
      success_label = "match.success.#{label_id}"
      failure_label = "match.failure.#{label_id}"
      overflow_label = "match.overflow.#{label_id}"
      invalid_label = "match.invalid.#{label_id}"
      ordered = plan.guard_count > 0 || plan.tests.any? { |tests| !tests.empty? } || success_indices.size != 1
      @lines << "  switch i2 #{status}, label %#{invalid_label} ["
      if ordered
        @lines << "    i2 0, label %#{success_label}"
      else
        @lines << "    i2 0, label %match.arm.#{label_id}.#{success_indices.first}"
      end
      @lines << "    i2 1, label %#{failure_label}"
      @lines << "    i2 2, label %#{overflow_label}"
      @lines << "  ]"
      if ordered
        emit_label(success_label)
        result = temp
        @lines << "  #{result} = load #{llvm_type(target.result_type)}, ptr %callout#{node.ref.index}, align #{llvm_alignment(target.result_type)}"
        emit_match_search(children, plan, result, target.result_type, success_indices, label_id, invalid_label)
      end
      emit_label(failure_label)
      error = temp
      @lines << "  #{error} = load #{llvm_type(failure_type)}, ptr %callerr#{node.ref.index}, align #{llvm_alignment(failure_type)}"
      if ordered
        success_set = success_indices.to_set
        indices = (0...plan.arm_count).reject { |index| success_set.includes?(index) }
        emit_match_search(children, plan, error, failure_type, indices, label_id, invalid_label)
      else
        emit_match_switch(plan, error, failure_type, label_id, invalid_label)
      end
      emit_label(overflow_label)
      emit_overflow_exit
      emit_label(invalid_label)
      @lines << "  unreachable"
      emit_match_arms(node, plan, arms, label_id, nil, nil, ordered ? nil : failure_type)
    end

    # The switch fast path is valid only when each matching key has one arm
    # and no guard or nested test can fall through to a later arm.
    private def emit_match_switch(plan : ScalarMatchPlan, subject : String, type : ScalarValueType,
                                  label_id : Int32, invalid_label : String) : Nil
      unless type.bool? || type.int32? || type.u_int32? || type.u_int64? || type.enum_value? || type.byte_unit? || type.frame_status?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "Match subject has no supported switch type")
      end
      switch_type = type.enum_value? ? "i32" : llvm_type(type)
      switch_value = type.enum_value? ? emit_enum_tag(subject) : subject
      default_label = if index = plan.fallback_index
                        "match.arm.#{label_id}.#{index}"
                      else
                        invalid_label
                      end
      keys = plan.keys
      if keys.all?(&.empty?)
        @lines << "  br label %#{default_label}"
      else
        @lines << "  switch #{switch_type} #{switch_value}, label %#{default_label} ["
        keys.each_with_index do |arm_keys, index|
          arm_keys.each { |key| @lines << "    #{switch_type} #{key}, label %match.arm.#{label_id}.#{index}" }
        end
        @lines << "  ]"
      end
    end

    # Search only the arms belonging to the current value channel. Each guard
    # is evaluated after its pattern and bindings, and false resumes the search.
    private def emit_match_search(children : Array(NodeRef), plan : ScalarMatchPlan, subject : String, type : ScalarValueType,
                                  indices : Array(Int32), label_id : Int32, invalid_label : String) : Nil
      guards = plan.guard_refs(children)
      keys = plan.keys
      tests = plan.tests
      bindings = plan.bindings
      first = indices.first?
      @lines << "  br label %#{first ? "match.search.#{label_id}.#{first}" : invalid_label}"
      indices.each_with_index do |index, position|
        search_label = "match.search.#{label_id}.#{index}"
        prepare_label = "match.prepare.#{label_id}.#{index}"
        next_label = if following = indices[position + 1]?
                       "match.search.#{label_id}.#{following}"
                     else
                       invalid_label
                     end
        test_label = "match.test.#{label_id}.#{index}.0"
        matched_label = tests[index].empty? ? prepare_label : test_label
        emit_label(search_label)
        if keys[index].empty?
          @lines << "  br label %#{matched_label}"
        else
          matched = emit_match_key_test(subject, type, keys[index])
          @lines << "  br i1 #{matched}, label %#{matched_label}, label %#{next_label}"
        end
        tests[index].each_with_index do |test, test_index|
          emit_label("match.test.#{label_id}.#{index}.#{test_index}")
          value = emit_match_component(subject, type, test.offset, test.type)
          matched = emit_match_key_test(value, test.type, [test.key])
          following_test = test_index + 1 < tests[index].size ? "match.test.#{label_id}.#{index}.#{test_index + 1}" : prepare_label
          @lines << "  br i1 #{matched}, label %#{following_test}, label %#{next_label}"
        end
        emit_label(prepare_label)
        emit_match_bindings(bindings[index], subject, type)
        if guard = guards[index]
          condition = emit_value(guard) || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "Match guard has no LLVM value")
          @lines << "  br i1 #{condition}, label %match.arm.#{label_id}.#{index}, label %#{next_label}"
        else
          @lines << "  br label %match.arm.#{label_id}.#{index}"
        end
      end
    end

    private def emit_match_key_test(subject : String, type : ScalarValueType, keys : Array(String)) : String
      value = type.enum_value? ? emit_enum_tag(subject) : subject
      storage = type.enum_value? ? "i32" : llvm_type(type)
      result : String? = nil
      keys.each do |key|
        matched = temp
        @lines << "  #{matched} = icmp eq #{storage} #{value}, #{key}"
        if previous = result
          combined = temp
          @lines << "  #{combined} = or i1 #{previous}, #{matched}"
          result = combined
        else
          result = matched
        end
      end
      result || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "Match key test is empty")
    end

    private def emit_match_component(subject : String, subject_type : ScalarValueType, offset : Int32, type : ScalarValueType,
                                     width : Int32 = 1) : String
      if offset == 0 && subject_type == type
        return subject
      end
      unless subject_type.enum_value? && enum_word_count > 1
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "Match field requires a packed enum subject")
      end
      if type.enum_value?
        value = "zeroinitializer"
        width.times do |word_index|
          value = emit_enum_insert(value, emit_enum_word(subject, offset + word_index), word_index)
        end
        value
      else
        emit_from_word(type, emit_enum_word(subject, offset))
      end
    end

    private def emit_match_bindings(bindings : Array(ScalarMatchBinding), subject : String, type : ScalarValueType) : Nil
      bindings.each do |binding|
        unless @local_types[binding.slot] == binding.type
          raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "Match binding type differs from its local")
        end
        value = emit_match_component(subject, type, binding.offset, binding.type, binding.width)
        emit_store(binding.type, value, "%local#{binding.slot}")
      end
    end

    private def emit_match_arms(node : ScalarNode, plan : ScalarMatchPlan, arms : Array(NodeRef), label_id : Int32,
                                subject : String? = nil, subject_type : ScalarValueType? = nil,
                                call_failure_type : ScalarValueType? = nil) : String?
      unless arms.size == plan.arm_count
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "Match arms differ from its dispatch plan")
      end
      type = @tree.value_type(node.ref)
      merge_label = "match.merge.#{label_id}"
      bindings = plan.bindings
      success_indices = plan.success_indices.to_set
      arms.each_with_index do |arm, index|
        emit_label("match.arm.#{label_id}.#{index}")
        if !bindings[index].empty? && (subject || call_failure_type)
          if subject && subject_type
            emit_match_bindings(bindings[index], subject, subject_type)
          else
            success = success_indices.includes?(index)
            binding_type = success ? node.call_result_type.not_nil! : call_failure_type.not_nil!
            pointer = success ? "%callout#{node.ref.index}" : "%callerr#{node.ref.index}"
            value = temp
            @lines << "  #{value} = load #{llvm_type(binding_type)}, ptr #{pointer}#{local_alignment(binding_type)}"
            emit_match_bindings(bindings[index], value, binding_type)
          end
        end
        value = emit_value(arm)
        next if @tree.terminates?(arm)
        unless type.no_value?
          value ||= raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "Match arm has no LLVM value")
          emit_store(type, value, "%matchout#{node.ref.index}")
        end
        @lines << "  br label %#{merge_label}"
      end
      return nil if @tree.terminates?(node.ref)
      emit_label(merge_label)
      return nil if type.no_value?

      result = temp
      @lines << "  #{result} = load #{llvm_type(type)}, ptr %matchout#{node.ref.index}#{local_alignment(type)}"
      result
    end

    # All private enums in a source unit share the same word layout when any
    # variant carries a payload. Unit-only programs keep the original i32 ABI.
    private def enum_word_count : Int32
      1 + (@tree.match_context.try(&.domains.payload_words) || 0)
    end

    private def enum_tag_constant(tag : String) : String
      return tag if enum_word_count == 1
      "[" + (["i64 #{tag}"] + Array.new(enum_word_count - 1, "i64 0")).join(", ") + "]"
    end

    private def emit_enum_word(value : String, offset : Int32) : String
      unless enum_word_count > 1 && offset >= 0 && offset < enum_word_count
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "enum word offset is outside its private layout")
      end
      result = temp
      @lines << "  #{result} = extractvalue #{llvm_type(ScalarValueType::EnumValue)} #{value}, #{offset}"
      result
    end

    private def emit_enum_tag(value : String) : String
      return value if enum_word_count == 1
      word = emit_enum_word(value, 0)
      tag = temp
      @lines << "  #{tag} = trunc i64 #{word} to i32"
      tag
    end

    private def emit_to_word(type : ScalarValueType, value : String) : String
      return value if type.u_int64? || type.byte_unit?
      conversion = case type
                   when .bool?, .u_int32?       then "zext"
                   when .int32?, .frame_status? then "sext"
                   else
                     raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "unsupported enum field type")
                   end
      result = temp
      @lines << "  #{result} = #{conversion} #{llvm_type(type)} #{value} to i64"
      result
    end

    private def emit_from_word(type : ScalarValueType, word : String) : String
      return word if type.u_int64? || type.byte_unit?
      unless type.bool? || type.int32? || type.u_int32? || type.frame_status?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "unsupported enum field type")
      end
      result = temp
      @lines << "  #{result} = trunc i64 #{word} to #{llvm_type(type)}"
      result
    end

    private def emit_enum_insert(value : String, word : String, offset : Int32) : String
      unless enum_word_count > 1 && offset >= 0 && offset < enum_word_count
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "enum word offset is outside its private layout")
      end
      result = temp
      @lines << "  #{result} = insertvalue #{llvm_type(ScalarValueType::EnumValue)} #{value}, i64 #{word}, #{offset}"
      result
    end

    private def emit_enum_literal(node : ScalarNode) : String
      tag = node.value.not_nil!.to_s
      context = @tree.match_context || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "enum literal requires a match context")
      fields = context.domains.fields_for(node.name.not_nil!)
      children = node.children
      unless fields.size == children.size
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "enum literal fields differ from its declared layout")
      end
      return tag if enum_word_count == 1
      value = enum_tag_constant(tag)
      fields.each_with_index do |field, index|
        child = emit_value(children[index]) || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "enum field has no value")
        if field.type.enum_value?
          field.width.times do |word_index|
            word = emit_enum_word(child, word_index)
            value = emit_enum_insert(value, word, field.offset + word_index)
          end
        else
          value = emit_enum_insert(value, emit_to_word(field.type, child), field.offset)
        end
      end
      value
    end

    private def emit_borrowed_int32(node : ScalarNode) : String?
      pointer = emit_value(node.children.first).not_nil!
      if node.kind.borrowed_int32_load?
        value = temp
        @lines << "  #{value} = load volatile i32, ptr #{pointer}, align 4"
        value
      else
        value = emit_value(node.children.last).not_nil!
        @lines << "  store volatile i32 #{value}, ptr #{pointer}, align 4"
        nil
      end
    end

    private def llvm_type(type : ScalarValueType) : String
      case type
      when .int32?                          then "i32"
      when .frame_status?                   then "i32"
      when .enum_value?                     then enum_word_count == 1 ? "i32" : "[#{enum_word_count} x i64]"
      when .u_int32?                        then "i32"
      when .u_int64?                        then "i64"
      when .byte_offset?, .byte_count?      then "i64"
      when .byte_view?                      then "{ ptr, i64 }"
      when .frame_output?, .borrowed_int32? then "ptr"
      when .bool?                           then "i1"
      when .int32_or_bool?                  then LOCAL_UNION_TYPE
      else
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "NoValue has no LLVM storage type")
      end
    end

    private def llvm_alignment(type : ScalarValueType) : Int32
      case type
      when .int32?, .frame_status?, .u_int32?       then 4
      when .enum_value?                             then enum_word_count == 1 ? 4 : 8
      when .u_int64?                                then 8
      when .byte_offset?, .byte_count?, .byte_view? then 8
      when .frame_output?, .borrowed_int32?         then 8
      else                                               1
      end
    end

    private def local_alignment(type : ScalarValueType) : String
      type.int32_or_bool? ? "" : ", align #{llvm_alignment(type)}"
    end

    private def emit_store(type : ScalarValueType, value : String, pointer : String) : Nil
      @lines << "  store #{llvm_type(type)} #{value}, ptr #{pointer}#{local_alignment(type)}"
    end

    private def emit_failure_return(node : ScalarNode) : Nil
      failure_type = @tree.failure_type || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "FailureReturn requires a typed failure channel")
      operand = node.children.first? || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "FailureReturn has no payload")
      value = emit_value(operand) || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "FailureReturn payload has no LLVM value")
      unless @tree.value_type(operand) == failure_type
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "FailureReturn payload differs from the enclosing error type")
      end
      emit_store(failure_type, value, "%error")
      emit_typed_failure_exit
      nil
    end

    private def emit_overflow_exit : Nil
      if @direct_export || @status_map
        @lines << "  call void @llvm.trap()"
        @lines << "  unreachable"
      elsif @tree.failure_type
        @lines << "  ret i2 2"
      else
        @lines << "  ret i1 true"
      end
    end

    private def emit_comparison(node : ScalarNode) : String
      left_ref, right_ref = node.children
      left = emit_value(left_ref).not_nil!
      right = emit_value(right_ref).not_nil!
      left_type = @tree.value_type(left_ref)
      emit_comparison_values(node.name.not_nil!, left_type, left, right)
    end

    private def emit_membership(node : ScalarNode) : String
      constants = node.children
      value = emit_value(constants.shift).not_nil!
      values = constants.map { |ref| emit_value(ref).not_nil! }
      emit_membership_values(value, values, node.kind.half_open_membership?, node.kind.negated_membership?)
    end

    private def emit_membership_values(value : String, constants : Array(String), half_open : Bool, negated : Bool) : String
      type = ScalarValueType::Int32
      if half_open
        lower, upper = constants
        at_least_lower = emit_comparison_values(">=", type, value, lower)
        below_upper = emit_comparison_values("<", type, value, upper)
        result = temp
        @lines << "  #{result} = and i1 #{at_least_lower}, #{below_upper}"
      else
        result = emit_comparison_values("==", type, value, constants.shift)
        constants.each do |constant|
          matched = emit_comparison_values("==", type, value, constant)
          combined = temp
          @lines << "  #{combined} = or i1 #{result}, #{matched}"
          result = combined
        end
      end
      if negated
        complement = temp
        @lines << "  #{complement} = xor i1 #{result}, true"
        complement
      else
        result
      end
    end

    private def emit_comparison_values(operator : String, left_type : ScalarValueType, left : String, right : String) : String
      predicate = case operator
                  when "<"  then left_type.unsigned? ? "ult" : "slt"
                  when "<=" then left_type.unsigned? ? "ule" : "sle"
                  when ">"  then left_type.unsigned? ? "ugt" : "sgt"
                  when ">=" then left_type.unsigned? ? "uge" : "sge"
                  when "==" then "eq"
                  when "!=" then "ne"
                  else
                    raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "unknown comparison operator")
                  end
      type = llvm_type(left_type)
      result = temp
      @lines << "  #{result} = icmp #{predicate} #{type} #{left}, #{right}"
      result
    end

    private def emit_compare_chain(node : ScalarNode) : String
      operands = node.children
      operators = node.comparison_operators
      policies = node.comparison_middle_policies
      chain_id = @next_label
      @next_label += 1
      false_label = "chain.false.#{chain_id}"
      merge_label = "chain.merge.#{chain_id}"
      first_value = emit_value(operands.first).not_nil!

      operators.each_with_index do |operator, edge_index|
        left_ref = operands[edge_index]
        left = if edge_index == 0
                 first_value
               else
                 emit_compare_middle_value(node, left_ref, policies[edge_index - 1], edge_index - 1)
               end
        right_ref = operands[edge_index + 1]
        right = emit_value(right_ref).not_nil!
        if edge_index < policies.size && policies[edge_index].materialize_once?
          emit_store_compare_middle(node, edge_index, right_ref, right)
        end
        comparison = emit_comparison_values(operator, @tree.value_type(left_ref), left, right)

        if edge_index + 1 < operators.size
          next_label = "chain.next.#{chain_id}.#{edge_index}"
          @lines << "  br i1 #{comparison}, label %#{next_label}, label %#{false_label}"
          emit_label(next_label)
        else
          @lines << "  store i1 #{comparison}, ptr %chainout#{node.ref.index}, align 1"
          @lines << "  br label %#{merge_label}"
        end
      end

      emit_label(false_label)
      @lines << "  store i1 false, ptr %chainout#{node.ref.index}, align 1"
      @lines << "  br label %#{merge_label}"
      emit_label(merge_label)
      result = temp
      @lines << "  #{result} = load i1, ptr %chainout#{node.ref.index}, align 1"
      result
    end

    private def emit_logical(node : ScalarNode) : String
      left_ref, right_ref = node.children
      left = emit_value(left_ref).not_nil!
      label_id = @next_label
      @next_label += 1
      right_label = "logic.right.#{label_id}"
      short_label = "logic.short.#{label_id}"
      merge_label = "logic.merge.#{label_id}"

      if node.kind.and?
        @lines << "  br i1 #{left}, label %#{right_label}, label %#{short_label}"
      else
        @lines << "  br i1 #{left}, label %#{short_label}, label %#{right_label}"
      end

      emit_label(short_label)
      short_value = node.kind.or? ? "true" : "false"
      @lines << "  store i1 #{short_value}, ptr %logicout#{node.ref.index}, align 1"
      @lines << "  br label %#{merge_label}"

      emit_label(right_label)
      right = emit_value(right_ref).not_nil!
      @lines << "  store i1 #{right}, ptr %logicout#{node.ref.index}, align 1"
      @lines << "  br label %#{merge_label}"

      emit_label(merge_label)
      result = temp
      @lines << "  #{result} = load i1, ptr %logicout#{node.ref.index}, align 1"
      result
    end

    private def emit_compare_middle_value(
      node : ScalarNode,
      ref : NodeRef,
      policy : CompareMiddlePolicy,
      middle_index : Int32,
    ) : String
      case policy
      when .reuse_number?
        emit_value(ref).not_nil!
      when .read_local_again?
        emit_value(ref).not_nil!
      when .materialize_once?
        temporary = temp
        type = @tree.value_type(ref)
        @lines << "  #{temporary} = load #{llvm_type(type)}, ptr %chainmid#{node.ref.index}_#{middle_index}, align #{llvm_alignment(type)}"
        temporary
      else
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "unknown comparison middle policy")
      end
    end

    private def emit_store_compare_middle(node : ScalarNode, middle_index : Int32, ref : NodeRef, value : String) : Nil
      emit_store(@tree.value_type(ref), value, "%chainmid#{node.ref.index}_#{middle_index}")
    end

    private def emit_checked_arithmetic(
      intrinsic : String,
      left : String,
      right : String,
      value_type : ScalarValueType = ScalarValueType::Int32,
    ) : String
      unless value_type.integer? || value_type.byte_unit?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "checked arithmetic requires an integer storage type")
      end
      storage_type = llvm_type(value_type)
      pair_type = "{ #{storage_type}, i1 }"
      pair = temp
      result = temp
      overflow = temp
      label_id = @next_label
      @next_label += 1
      overflow_label = "overflow.#{label_id}"
      continue_label = "continue.#{label_id}"
      @lines << "  #{pair} = call #{pair_type} @llvm.#{intrinsic}.with.overflow.#{storage_type}(#{storage_type} #{left}, #{storage_type} #{right})"
      @lines << "  #{result} = extractvalue #{pair_type} #{pair}, 0"
      @lines << "  #{overflow} = extractvalue #{pair_type} #{pair}, 1"
      @lines << "  br i1 #{overflow}, label %#{overflow_label}, label %#{continue_label}"
      @lines << "#{overflow_label}:"
      emit_overflow_exit
      emit_label(continue_label)
      result
    end

    private def emit_if(node : ScalarNode, invert_condition : Bool = false) : String?
      condition_ref = node.children[0]
      then_ref = node.children[1]
      else_ref = node.children[2]?
      condition = emit_value(condition_ref).not_nil!
      truth = condition_value(condition_ref, condition)
      label_id = @next_label
      @next_label += 1
      then_label = "if.then.#{label_id}"
      else_label = "if.else.#{label_id}"
      merge_label = "if.merge.#{label_id}"
      else_target = else_ref ? else_label : merge_label
      true_target = invert_condition ? else_target : then_label
      false_target = invert_condition ? then_label : else_target
      @lines << "  br i1 #{truth}, label %#{true_target}, label %#{false_target}"

      emit_if_arm(node, then_ref, then_label, merge_label)
      emit_if_arm(node, else_ref, else_label, merge_label) if else_ref

      return nil if @tree.terminates?(node.ref)
      emit_label(merge_label)
      type = @tree.value_type(node.ref)
      return nil if type.no_value?

      result = temp
      @lines << "  #{result} = load #{llvm_type(type)}, ptr %ifout#{node.ref.index}#{local_alignment(type)}"
      result
    end

    private def emit_if_arm(node : ScalarNode, arm : NodeRef, label : String, merge_label : String) : Nil
      emit_label(label)
      value = emit_value(arm)
      return if @tree.terminates?(arm)

      type = @tree.value_type(node.ref)
      unless type.no_value?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "conditional arm has no LLVM value") unless value
        emit_store(type, value, "%ifout#{node.ref.index}")
      end
      @lines << "  br label %#{merge_label}"
    end

    private def emit_while(node : ScalarNode) : Nil
      condition_ref, body_ref = node.children
      label_id = @next_label
      @next_label += 1
      condition_label = "while.cond.#{label_id}"
      body_label = "while.body.#{label_id}"
      exit_label = "while.exit.#{label_id}"
      @lines << "  br label %#{condition_label}"
      emit_label(condition_label)
      @tree.contracts.try { |checks| emit_contract_checks(checks.invariants(node.ref)) }
      condition = emit_value(condition_ref).not_nil!
      truth = condition_value(condition_ref, condition)
      @lines << "  br i1 #{truth}, label %#{body_label}, label %#{exit_label}"
      emit_label(body_label)
      enclosing_exit = @owned_loop_exit
      @owned_loop_exit = exit_label if @owned
      emit_value(body_ref)
      @owned_loop_exit = enclosing_exit
      @lines << "  br label %#{condition_label}" unless @tree.terminates?(body_ref)
      emit_label(exit_label)
      nil
    end

    private def condition_value(ref : NodeRef, value : String) : String
      case @tree.value_type(ref)
      when .bool?
        value
      when .int32?
        # Every Int32 is truthy in Crystal, including zero. The expression
        # has already been evaluated, so its checked effects are preserved.
        "true"
      else
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "condition has no supported truthiness")
      end
    end

    private def emit_label(label : String) : Nil
      @lines << "#{label}:"
    end

    private def emit_product_main : Nil
      @lines << "define i32 @main() {"
      @lines << "entry:"
      @lines << "  %out_int = alloca i32, align 4"
      @lines << "  %out_bool = alloca i1, align 1"
      @lines << "  %has_value = alloca i1, align 1"
      @lines << "  %is_bool = alloca i1, align 1"
      @lines << "  %overflow_result = call i1 @adamas_eval(ptr %out_int, ptr %out_bool, ptr %has_value, ptr %is_bool)"
      @lines << "  br i1 %overflow_result, label %overflow_path, label %success"
      @lines << "overflow_path:"
      @lines << "  call void @llvm.trap()"
      @lines << "  unreachable"
      @lines << "success:"
      @lines << "  ret i32 0"
      @lines << "}"
    end

    private def emit_result_export_wrapper(entry : ScalarEmissionEntry, export : ProjectScalarExport) : Nil
      result_type = export.abi.result_type
      arguments = c_export_arguments(export.abi)
      call_arguments = incoming_arguments(entry.parameter_types)
      call_arguments << "ptr %result"
      @lines << "define #{llvm_type(result_type)} @#{export.name}(#{arguments.join(", ")}) {"
      @lines << "entry:"
      if export.kind.borrowed_int32?
        @lines << "  %missing.slot = icmp eq ptr %arg0, null"
        @lines << "  br i1 %missing.slot, label %export.invalid, label %export.invoke"
        emit_label("export.invalid")
        @lines << "  call void @llvm.trap()"
        @lines << "  unreachable"
        emit_label("export.invoke")
      end
      @lines << "  %result = alloca #{llvm_type(result_type)}, align #{llvm_alignment(result_type)}"
      if export.kind.borrowed_bytes?
        borrowed = temp
        aggregate = temp
        @lines << "  #{borrowed} = insertvalue { ptr, i64 } poison, ptr %arg0_data, 0"
        @lines << "  #{aggregate} = insertvalue { ptr, i64 } #{borrowed}, i64 %arg0_extent, 1"
        call_arguments[0] = "{ ptr, i64 } #{aggregate}"
      end
      status = temp
      @lines << "  #{status} = call i1 @#{transport_symbol(entry)}(#{call_arguments.join(", ")})"
      @lines << "  br i1 #{status}, label %export.overflow, label %export.continue"
      @lines << "export.overflow:"
      @lines << "  call void @llvm.trap()"
      @lines << "  unreachable"
      @lines << "export.continue:"
      @lines << "  %value = load #{llvm_type(result_type)}, ptr %result, align #{llvm_alignment(result_type)}"
      @lines << "  ret #{llvm_type(result_type)} %value"
      @lines << "}"
    end

    private def transport_symbol(entry : ScalarEmissionEntry) : String
      direct_export_name(entry) || (@export_transport_symbols ? ".#{entry.symbol}" : entry.symbol)
    end

    private def direct_export_name(entry : ScalarEmissionEntry) : String?
      if (export = @direct_export) && entry.reference == export[0]
        export[1]
      end
    end

    private def incoming_arguments(parameter_types : Array(ScalarValueType)) : Array(String)
      parameter_types.map_with_index do |type, index|
        "#{llvm_type(type)} %arg#{index}"
      end
    end

    private def c_export_arguments(abi : ScalarCExportABI) : Array(String)
      arguments = [] of String
      abi.each_parameter do |type, access, index|
        case access
        when ScalarCExportABI::BorrowAccess::ReadOnly
          arguments << "ptr %arg#{index}_data" << "i64 %arg#{index}_extent"
        when ScalarCExportABI::BorrowAccess::ExclusiveInt32
          arguments << "ptr %arg#{index}"
        when ScalarCExportABI::BorrowAccess::StagedOutput
          arguments << "ptr %arg#{index}_output"
        else
          arguments << "#{llvm_type(type)} %arg#{index}"
        end
      end
      arguments
    end

    private def emit_checked_arithmetic_declarations : Nil
      @lines << "declare { i32, i1 } @llvm.sadd.with.overflow.i32(i32, i32)"
      @lines << "declare { i32, i1 } @llvm.ssub.with.overflow.i32(i32, i32)"
      @lines << "declare { i32, i1 } @llvm.smul.with.overflow.i32(i32, i32)"
      @lines << "declare { i64, i1 } @llvm.uadd.with.overflow.i64(i64, i64)"
      @lines << "declare { i64, i1 } @llvm.usub.with.overflow.i64(i64, i64)"
      @lines << "declare void @llvm.trap()"
    end

    private def emit_harness_main : Nil
      @lines << "define i32 @main() {"
      @lines << "entry:"
      @lines << "  %out_int = alloca i32, align 4"
      @lines << "  %out_bool = alloca i1, align 1"
      @lines << "  %has_value = alloca i1, align 1"
      @lines << "  %is_bool = alloca i1, align 1"
      @lines << "  %overflow_result = call i1 @adamas_eval(ptr %out_int, ptr %out_bool, ptr %has_value, ptr %is_bool)"
      @lines << "  br i1 %overflow_result, label %overflow_path, label %success"
      @lines << "overflow_path:"
      emit_printf("fmt_overflow")
      @lines << "  ret i32 0"
      @lines << "success:"
      @lines << "  %present = load i1, ptr %has_value, align 1"
      @lines << "  br i1 %present, label %print_value, label %print_no_value"
      @lines << "print_no_value:"
      emit_printf("fmt_no_value")
      @lines << "  br label %exit"
      @lines << "print_value:"
      @lines << "  %value_is_bool = load i1, ptr %is_bool, align 1"
      @lines << "  br i1 %value_is_bool, label %print_bool, label %print_int"
      @lines << "print_int:"
      @lines << "  %value = load i32, ptr %out_int, align 4"
      emit_printf("fmt_value", "%value")
      @lines << "  br label %exit"
      @lines << "print_bool:"
      @lines << "  %bool_value = load i1, ptr %out_bool, align 1"
      @lines << "  br i1 %bool_value, label %print_bool_true, label %print_bool_false"
      @lines << "print_bool_true:"
      emit_printf_string("bool_true")
      @lines << "  br label %exit"
      @lines << "print_bool_false:"
      emit_printf_string("bool_false")
      @lines << "  br label %exit"
      @lines << "exit:"
      @lines << "  ret i32 0"
      @lines << "}"
    end

    private def emit_printf(name : String, value : String? = nil) : Nil
      text = name.sub("fmt_", "")
      format = {"no_value" => "NO_VALUE\n", "value" => "VALUE %d\n", "bool" => "VALUE_BOOL %s\n", "overflow" => "OVERFLOW\n"}[text]
      length = format.bytesize + 1
      pointer = temp
      @lines << "  #{pointer} = getelementptr inbounds [#{length} x i8], ptr @#{name}, i64 0, i64 0"
      if value
        @lines << "  call i32 (ptr, ...) @printf(ptr #{pointer}, i32 #{value})"
      else
        @lines << "  call i32 (ptr, ...) @printf(ptr #{pointer})"
      end
    end

    private def emit_printf_string(name : String) : Nil
      length = (name == "bool_true" ? 4 : 5) + 1
      pointer = temp
      format_pointer = temp
      @lines << "  #{pointer} = getelementptr inbounds [#{length} x i8], ptr @#{name}, i64 0, i64 0"
      @lines << "  #{format_pointer} = getelementptr inbounds [#{"VALUE_BOOL %s\n".bytesize + 1} x i8], ptr @fmt_bool, i64 0, i64 0"
      @lines << "  call i32 (ptr, ...) @printf(ptr #{format_pointer}, ptr #{pointer})"
    end

    private def add_format(name : String, text : String) : Nil
      bytes = text.to_slice
      escaped = String.build do |output|
        bytes.each do |byte|
          if byte >= 0x20_u8 && byte <= 0x7e_u8 && byte != '"'.ord.to_u8 && byte != '\\'.ord.to_u8
            output << byte.chr
          else
            output << '\\'
            output << byte.to_s(16).upcase.rjust(2, '0')
          end
        end
        output << "\\00"
      end
      @lines << "@#{name} = private unnamed_addr constant [#{bytes.size + 1} x i8] c\"#{escaped}\", align 1"
    end

    private def temp : String
      name = "%t#{@next_temporary}"
      @next_temporary += 1
      name
    end
  end

  private class LLVMScalarBackend
    @manifest : JSON::Any

    def initialize(@toolchain : NativeToolchain, @manifest_path : String)
      @manifest = JSON.parse(File.read(@manifest_path))
    end

    def compile(tree : ScalarTree, staging : String, harness : Bool, mode : String) : String
      if tree.nodes.any?(&.kind.function_call?)
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "FunctionCall requires a validated ScalarProgram")
      end
      compile_emitter(ScalarLLVMEmitter.new(tree, harness), staging, mode)
    end

    def compile(program : ScalarProgram, staging : String, harness : Bool, mode : String) : String
      plan = ScalarEmissionPlan.build(program)
      compile_emitter(ScalarLLVMEmitter.new(program.main, harness, program, plan), staging, mode)
    rescue error : ArgumentError
      raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "scalar program validation failed: #{error.message}")
    end

    def compile(plan : MixedStackPlan, staging : String, harness : Bool, mode : String) : String
      compile_emitter(ScalarLLVMEmitter.new(plan.main, harness, mixed_plan: plan), staging, mode)
    end

    def compile(plan : ProjectScalarEmissionPlan, staging : String, harness : Bool, mode : String) : String
      unless plan.class == ProjectScalarEmissionPlan
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "project backend requires an exact validated emission plan")
      end
      program = plan.program
      unless program.class == ProjectScalarProgram && plan.bound_to?(program)
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "project emission plan is not bound to its exact program")
      end
      # The testing harness owns printf. Only the product object is closed.
      proof = module_proof_span(program) unless harness
      compile_emitter(ScalarLLVMEmitter.new(program.main, harness, nil, nil, program, plan), staging, mode, proof)
    rescue error : ArgumentError | IndexError | OverflowError
      raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "project emission validation failed: #{error.message}")
    end

    def compile_export(
      plan : ProjectScalarEmissionPlan, staging : String, mode : String, optimization : ScalarOptimizationMode,
    ) : NamedTuple(object_path: String, header_path: String)
      unless plan.class == ProjectScalarEmissionPlan
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "scalar export requires an exact validated project emission plan")
      end
      program = plan.program
      unless program.class == ProjectScalarProgram && plan.bound_to?(program)
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "scalar export plan is not bound to its exact project program")
      end

      export = program.export || raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "project has no validated scalar export")
      header_path = File.join(staging, "scalar_export.h")
      header = ScalarCExportHeader.new(export.name, export.abi, descriptor: plan.callable_entries.any?(&.body.descriptor), pending: plan.pending)
      File.write(header_path, header.declaration)
      ScalarCExportValidation.new(@toolchain, @manifest, tool_environment).validate!(header, staging, export.span)

      ir = emit_export_ir(plan, optimization)
      object_path = compile_object(File.join(staging, "scalar_export"), ir, mode, keep_intermediates: false)
      validate_relocatable_mach_o!(object_path)
      if span = module_proof_span(program)
        SchedulerObjectProof.verify_scalar_module!(object_path, export.name, span)
      end
      {object_path: object_path, header_path: header_path}
    rescue abort : NativeBackendAbort
      raise abort
    rescue error : NativeTargetFactsError
      raise NativeBackendAbort.new(NativeDiagnosticCode::ToolchainMismatch, "private scalar union requires validated target layout: #{error.message}")
    rescue error : ArgumentError | IndexError | OverflowError
      raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "project scalar export validation failed: #{error.message}")
    rescue error : Exception
      raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "scalar export compilation failed: #{error.message}")
    end

    def emit_export_ir(plan : ProjectScalarEmissionPlan, optimization : ScalarOptimizationMode) : String
      program = plan.program
      emitter = ScalarLLVMEmitter.new(program.main, false, nil, nil, program, plan)
      return emitter.emit_export(ScalarOptimizationMode::Direct) unless plan.uses_local_union?

      target = NativeTargetFacts.load(@manifest_path)
      unless target.declared_target == @toolchain.target
        raise NativeBackendAbort.new(NativeDiagnosticCode::ToolchainMismatch, "private scalar union target differs from the export toolchain target")
      end
      layout = %(target datalayout = "#{target.llvm_data_layout}"\ntarget triple = "#{target.normalized_llvm_triple}"\n\n)
      layout + emitter.emit_export(optimization)
    end

    def compile(plan : ProjectNativeCallGraphEmissionPlan, staging : String, harness : Bool, mode : String) : String
      unless plan.class == ProjectNativeCallGraphEmissionPlan
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "graph backend requires an exact validated emission plan")
      end
      program = plan.program
      unless program.class == ProjectNativeCallGraphProgram && plan.bound_to?(program)
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "graph emission plan is not bound to its exact program")
      end
      plan.validate!
      compile_emitter(ScalarLLVMEmitter.new(program.main, harness, nil, nil, nil, nil, program, plan), staging, mode)
    rescue error : ScalarBudgetExceeded
      raise NativeBackendAbort.new(NativeDiagnosticCode::BudgetExceeded, "graph emission validation exceeded its aggregate budget: #{error.message}")
    rescue error : ArgumentError | IndexError | OverflowError
      raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "graph emission validation failed: #{error.message}")
    end

    private def module_proof_span(program : ProjectScalarProgram) : SourceSpan?
      return unless program.source_origins.adamas_modules? && program.inventory.no_alloc_count > 0
      program.inventory.candidates.find(&.no_alloc?).not_nil!.no_alloc_span.not_nil!
    end

    private def compile_emitter(emitter : ScalarLLVMEmitter, staging : String, mode : String, proof : SourceSpan? = nil) : String
      object_path = compile_object(File.join(staging, "module"), emitter.emit, mode)
      SchedulerObjectProof.verify_scalar_module!(object_path, "main", proof) if proof
      executable_path = File.join(staging, "program")
      run!("clang", [object_path, "-o", executable_path] + @toolchain.link_arguments)
      validate_mach_o!(executable_path)
      executable_path
    end

    private def compile_object(stem : String, ir : String, mode : String, *, keep_intermediates : Bool = true, scheduler_no_alloc : Bool = false) : String
      ir_path = "#{stem}.ll"
      bitcode_path = "#{stem}.bc"
      optimized_path = "#{stem}.opt.bc"
      object_path = "#{stem}.o"
      File.write(ir_path, ir)
      run!("llvm_as", [ir_path, "-o", bitcode_path])
      passes = mode == "release" ? "default<O2>,verify" : "verify"
      cpu = NativeTargetCPU.tool_arguments(@toolchain.target)
      # opt can use the processor only when the module names its target.
      run!("opt", cpu + ["-passes=#{passes}", bitcode_path, "-o", optimized_path])
      # In unoptimized Darwin scheduler IR, LLVM can reuse the entry
      # canary in a leaf predicate. Keep a distinct exit load as required
      # by the object proof. Release and ordinary scalar code are unchanged.
      machine = scheduler_no_alloc && mode == "debug" ? %w(-enable-misched=false) : [] of String
      run!("llc", cpu + machine + ["-mtriple=#{@toolchain.target}", "-filetype=obj", optimized_path, "-o", object_path])
      unless keep_intermediates
        [ir_path, bitcode_path, optimized_path].each { |path| File.delete(path) }
      end
      object_path
    end

    private def validate_relocatable_mach_o!(path : String) : Nil
      contents = File.read(path)
      bytes = contents.to_slice
      unless bytes.size >= 32 && little_u32(bytes, 0) == 0xfeedfacf_u32
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "scalar export output is not a 64-bit little-endian Mach-O object")
      end
      unless little_u32(bytes, 4) == 0x0100000c_u32
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "scalar export Mach-O CPU type is not arm64")
      end
      unless little_u32(bytes, 12) == 1_u32
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "scalar export Mach-O file type is not a relocatable object")
      end
    rescue abort : NativeBackendAbort
      raise abort
    rescue error : Exception
      raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "cannot validate scalar export Mach-O object: #{error.message}")
    end

    private def run!(name : String, args : Array(String)) : Nil
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(@toolchain.tool_path(name), args, output: stdout, error: stderr, env: tool_environment)
      unless status.success?
        message = "#{name} failed (#{status.exit_code}): #{stderr.to_s.strip}"
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, message)
      end
    rescue abort : NativeBackendAbort
      raise abort
    rescue error : Exception
      raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "cannot run #{name}: #{error.message}")
    end

    private def tool_environment : Hash(String, String?)
      sdk = @manifest["sdk"]
      {
        "DEVELOPER_DIR" => sdk["developer_dir"].as_s,
        "SDKROOT"       => sdk["path"].as_s,
        "LDFLAGS"       => nil,
        "CPPFLAGS"      => nil,
      }
    end

    private def validate_mach_o!(path : String) : Nil
      contents = File.read(path)
      bytes = contents.to_slice
      unless bytes.size >= 32 && little_u32(bytes, 0) == 0xfeedfacf_u32
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "linked output is not a 64-bit little-endian Mach-O")
      end
      unless little_u32(bytes, 4) == 0x0100000c_u32
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "linked Mach-O CPU type is not arm64")
      end
      unless little_u32(bytes, 12) == 2_u32
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "linked Mach-O file type is not an executable")
      end
      command_count = little_u32(bytes, 16)
      command_bytes_end = 32_i64 + little_u32(bytes, 20).to_i64
      if command_bytes_end > bytes.size
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "truncated Mach-O load-command area")
      end
      cursor = 32
      build_version_count = 0
      command_count.times do
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "truncated Mach-O load command") if cursor + 8 > command_bytes_end
        command = little_u32(bytes, cursor)
        command_size = little_u32(bytes, cursor + 4)
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "invalid Mach-O load command size") if command_size < 8 || cursor + command_size > command_bytes_end
        if command == 0x32_u32
          raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "invalid LC_BUILD_VERSION size") if command_size < 24
          platform = little_u32(bytes, cursor + 8)
          minimum = little_u32(bytes, cursor + 12)
          sdk = little_u32(bytes, cursor + 16)
          expected = @manifest["mach_o"]
          unless platform == 1 && minimum == packed_version(expected["minimum_version"].as_s) && sdk == packed_version(expected["sdk_version"].as_s)
            raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "linked Mach-O deployment or SDK version differs from the native manifest")
          end
          build_version_count += 1
        end
        cursor += command_size
      end
      unless cursor == command_bytes_end
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "Mach-O load-command sizes do not match sizeofcmds")
      end
      unless build_version_count == 1
        raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "linked Mach-O must have one LC_BUILD_VERSION command")
      end
    rescue abort : NativeBackendAbort
      raise abort
    rescue error : Exception
      raise NativeBackendAbort.new(NativeDiagnosticCode::BackendFailure, "cannot validate linked Mach-O: #{error.message}")
    end

    private def little_u32(bytes : Bytes, offset : Int32) : UInt32
      raise IndexError.new("truncated 32-bit Mach-O field") if offset < 0 || offset + 4 > bytes.size
      bytes[offset].to_u32 |
        (bytes[offset + 1].to_u32 << 8) |
        (bytes[offset + 2].to_u32 << 16) |
        (bytes[offset + 3].to_u32 << 24)
    end

    private def packed_version(version : String) : UInt32
      parts = version.split('.').map(&.to_u32)
      raise ArgumentError.new("version requires major and minor components") if parts.size < 2 || parts.size > 3
      patch = parts[2]? || 0_u32
      raise ArgumentError.new("version component is outside Mach-O encoding") if parts[0] > 0xffff_u32 || parts[1] > 0xff_u32 || patch > 0xff_u32
      (parts[0] << 16) | (parts[1] << 8) | patch
    end
  end
end

require "./llvm_scalar_byte_emitter"
require "./llvm_scalar_frame_emitter"
require "./llvm_scalar_union_emitter"
