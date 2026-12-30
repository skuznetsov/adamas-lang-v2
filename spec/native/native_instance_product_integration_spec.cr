require "spec"
require "digest/sha256"
require "file_utils"
require "json"
require "../../src/adamas_v2"
require "../support/native_crash_report"
require "../support/native_instance_bridge"
require "../support/native_instance_emission_observation"
require "../support/toolchain_manifest"

private NATIVE_INSTANCE_PRODUCT_ROOT       = AdamasV2::SpecSupport.toolchain_manifest_path
private NATIVE_INSTANCE_PRODUCT_TARGET     = AdamasV2::PinnedCrystalProfileLock::TARGET
private NATIVE_INSTANCE_PRODUCT_FIXTURE    = File.realpath(File.expand_path("fixtures/instance-bridge-basic", __DIR__))
private NATIVE_INSTANCE_DISCRIMINATOR_ROOT = File.realpath(File.expand_path("fixtures/instance-bridge-discriminators", __DIR__))
private NATIVE_INSTANCE_RECURSIVE_FIXTURE  = File.realpath(File.expand_path("fixtures/instance-bridge-recursive-retention", __DIR__))

private def native_instance_product_compiler(
  project_root : String,
  pinned : Bool = true,
  manifest : String = NATIVE_INSTANCE_PRODUCT_ROOT,
  *,
  experimental_adamas : Bool = false,
  instance_optimization : AdamasV2::NativeInstanceOptimizationMode = AdamasV2::NativeInstanceOptimizationMode::Direct,
) : AdamasV2::ProductCompiler
  provider = AdamasV2::FileSourceProvider.new(
    project_root: project_root,
    workspace_id: "native-instance-product-spec",
    resolution_root_id: "native-instance-product-spec-root",
  )
  configuration = pinned ? AdamasV2::SpecSupport::NativeInstanceBridge.pinned_environment : nil
  session = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    pinned_configuration: configuration,
    experimental_adamas: experimental_adamas,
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
    native_compiler: AdamasV2::NativeSliceCompiler.new(manifest, configuration, instance_optimization: instance_optimization),
  )
end

private def native_instance_failure_detail(result : AdamasV2::ProductCompileResult) : String
  if diagnostic = result.native_result.try(&.diagnostic)
    return diagnostic.message
  end
  snapshot = result.snapshot
  issues = snapshot.diagnostics
  unless issues.empty?
    return issues.map { |entry| "#{entry.phase}/#{entry.code}: #{entry.message}" }.join("; ")
  end
  "No diagnostic (readiness=#{snapshot.readiness}, pinned_sources=#{snapshot.sources.contains_pinned_sources?})"
end

private def observe_native_instance_emission(
  source_root : String,
  output : String,
  mode : String = "debug",
  *,
  report_enabled : Bool = false,
  add_metadata : Bool = false,
  transform_ir : Proc(String, String)? = nil,
  link_object : String? = nil,
  instance_optimization : AdamasV2::NativeInstanceOptimizationMode = AdamasV2::NativeInstanceOptimizationMode::Direct,
  manifest : String = NATIVE_INSTANCE_PRODUCT_ROOT,
) : AdamasV2::SpecSupport::NativeInstanceEmissionObservation
  observation = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.new(report_enabled, add_metadata, transform_ir, link_object)
  result = observation.capture do
    native_instance_product_compiler(source_root, manifest: manifest, instance_optimization: instance_optimization).compile(
      root_path: File.join(source_root, "main.cr"),
      output_directory: output,
      target: NATIVE_INSTANCE_PRODUCT_TARGET,
      mode: mode,
    )
  end
  unless result.compiled?
    diagnostic = native_instance_failure_detail(result)
    raise "ProductCompiler declined emission observation for #{source_root}: #{diagnostic}"
  end
  observation.assembler_input.should_not be_nil
  observation
end

private def write_native_reference_project(directory : String, return_expression : String, main : String) : Nil
  File.write(File.join(directory, "main.cr"), <<-CRYSTAL)
    class Counter
      def initialize(@value : ::Int32)
      end

      def forward(other : ::Counter) : ::Counter
        #{return_expression}
      end

      def bump(delta : ::Int32) : ::Int32
        @value + delta
      end
    end

    #{main}
    CRYSTAL
end

private def compile_native_instance_probe_host(scratch : String, fixture : String) : String
  AdamasV2::SpecSupport::NativeInstanceBridge.compile_probe_host(scratch, fixture, NATIVE_INSTANCE_PRODUCT_ROOT)
end

private def replace_native_instance_ir_line(ir : String, line : String, replacement : String) : String
  ir.lines.count { |candidate| candidate == line }.should eq(1), "expected one emitted IR line: #{line}"
  ir.sub("#{line}\n", "#{replacement}\n")
end

private def native_instance_function(ir : String, symbol : String, result_type : String = "i32") : String
  start = ir.index("define internal #{result_type} @#{symbol}(") || raise "missing function #{symbol}"
  finish = ir.index("\n}", start) || raise "unterminated function #{symbol}"
  ir.byte_slice(start, finish + 2 - start)
end

private def poison_native_local_field(ir : String, symbol : String) : String
  body = native_instance_function(ir, symbol)
  store = body.lines.find! { |line| line.includes?("store i32 %argument, ptr %constructor_field_") }
  changed = replace_native_instance_ir_line(body + "\n", store, store.sub("i32 %argument", "i32 100")).rstrip
  ir.sub(body, changed)
end

private def normalize_native_check_ids(body : String) : String
  body.gsub(/(method_\d+_(?:checked_pair|overflow(?:_fail|_ok)?)_)\d+/) { "#{$1}N" }
end

private def instrument_native_static_roots(ir : String, variant : Symbol) : String
  ir = expose_native_root_slots(ir)
  first_ready = "allocation_ready_0:"
  ir = replace_native_instance_ir_line(ir, first_ready, "#{first_ready}\n  call void @adamas_spec_watch_first(ptr %allocated_0)")
  first_store = "  store volatile ptr %allocated_0, ptr %root_slot_0"
  second_store = "  store volatile ptr %allocated_1, ptr %root_slot_1"
  case variant
  when :unregistered
    ir = replace_native_instance_ir_line(ir, "  call void @GC_add_roots(ptr @instance_roots, ptr %root_table_end)", "")
  when :drop_store
    ir = replace_native_instance_ir_line(ir, first_store, "")
  when :reuse_slot
    ir = replace_native_instance_ir_line(ir, second_store, "  store volatile ptr %allocated_1, ptr %root_slot_0")
  when :wrong_first_slot
    ir = replace_native_instance_ir_line(ir, first_store, "  store volatile ptr @instance_roots, ptr %root_slot_0")
    ir = replace_native_instance_ir_line(ir, "  ret i32 0", "#{first_store}\n  ret i32 0")
  when :late_first_store, :late_second_store, :duplicate_second_slot
    store = variant == :late_first_store ? first_store : second_store
    replacement = variant == :duplicate_second_slot ? "  store volatile ptr %allocated_0, ptr %root_slot_1" : ""
    ir = replace_native_instance_ir_line(ir, store, replacement)
    ir = replace_native_instance_ir_line(ir, "  ret i32 0", "#{store}\n  ret i32 0")
  end
  ir + "\ndeclare void @adamas_spec_watch_first(ptr)\n"
end

private def expose_native_root_slots(ir : String) : String
  ir = replace_native_instance_ir_line(ir, "define i32 @main() {", "define i32 @adamas_spec_program() {")
  ir = ir.gsub("@GC_malloc(", "@adamas_spec_allocate(")
  ir + <<-LLVM

    define ptr @adamas_spec_root_slots() {
    entry:
      ret ptr @instance_roots
    }

    LLVM
end

private def instrument_native_returned_roots(
  ir : String,
  variant : Symbol,
  first_call = "  call void @instance_method_0(ptr %receiver_0, i32 11, ptr %root_slot_1)",
  second_call = "  call void @instance_method_0(ptr %receiver_1, i32 37, ptr %root_slot_3)",
) : String
  ir = expose_native_root_slots(ir)
  first_handoff = "  call void @adamas_spec_handoff(i32 1)"
  second_handoff = "  call void @adamas_spec_handoff(i32 3)"
  first_replacement = "#{first_call}\n#{first_handoff}"
  second_replacement = "#{second_call}\n#{second_handoff}"
  case variant
  when :late_handoff
    first_replacement = <<-LLVM
        %probe_result = alloca ptr
      #{first_call.sub("%root_slot_1", "%probe_result")}
      #{first_handoff}
        %late_result = load volatile ptr, ptr %probe_result
        store volatile ptr %late_result, ptr %root_slot_1
      LLVM
  when :wrong_handoff
    ir += "\n@adamas_spec_wrong_handoff = private constant %instance_class_0 { i32 0, i32 11 }\n"
    first_replacement = <<-LLVM
      #{first_call}
        %saved_handoff = load volatile ptr, ptr %root_slot_1
        store volatile ptr @adamas_spec_wrong_handoff, ptr %root_slot_1
      #{first_handoff}
        store volatile ptr %saved_handoff, ptr %root_slot_1
      LLVM
  when :wrong_prior_root
    second_replacement = <<-LLVM
        %saved_result = load volatile ptr, ptr %root_slot_1
        store volatile ptr @instance_roots, ptr %root_slot_1
      #{second_call}
        store volatile ptr %saved_result, ptr %root_slot_1
      #{second_handoff}
      LLVM
  when :lost_first_result
    ir = replace_native_instance_ir_line(ir, "  ret i32 0", "  store volatile ptr null, ptr %root_slot_1\n  ret i32 0")
  end
  ir = replace_native_instance_ir_line(ir, first_call, first_replacement)
  ir = replace_native_instance_ir_line(ir, second_call, second_replacement)
  ir + "\ndeclare void @adamas_spec_handoff(i32)\n"
end

private NATIVE_INSTANCE_THREAD_PUBLICATION = File.join(__DIR__, "fixtures", "instance-bridge-thread-publication")

private NATIVE_INSTANCE_THREAD_GRAPH   = File.join(__DIR__, "fixtures", "instance-bridge-thread-graph")
private NATIVE_INSTANCE_THREAD_CAPTURE = File.join(__DIR__, "fixtures", "instance-bridge-thread-capture")
private NATIVE_INSTANCE_THREAD_FORWARD = File.join(__DIR__, "fixtures", "instance-bridge-thread-forward")

private def native_thread_forward_source(returned : String) : String
  original = File.read(File.join(NATIVE_INSTANCE_THREAD_FORWARD, "main.cr"))
  source = original.sub("def pick(other : ::Payload) : ::Payload\n    self", "def pick(other : ::Payload) : ::Payload\n    #{returned}")
  source.should_not eq(original) if returned == "other"
  source
end

private def check_native_thread_forwarding(source : String, expected : String, *, roots : Int32 = 5, &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-thread-forward") do |scratch|
    project = File.join(scratch, "source")
    Dir.mkdir(project)
    File.write(File.join(project, "main.cr"), source)
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq(expected)
    %w(debug release).each do |mode|
      output = File.join(scratch, mode)
      observed = observe_native_instance_emission(project, output, mode: mode, report_enabled: true)
      baseline = observe_native_instance_emission(project, File.join(scratch, "baseline-#{mode}"), mode: mode)
      observed.assembler_input.should eq(baseline.assembler_input)
      report = observed.report.not_nil!
      # Joined programs must keep both getter and formal-return calls.
      AdamasV2::LLVMNativeInstanceEmitter.emit(report.instance_plan,
        AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields).should eq(observed.assembler_input)
      AdamasV2::LLVMNativeInstanceEmitter.emit(report.instance_plan,
        AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores).should eq(observed.assembler_input)
      AdamasV2::LLVMNativeInstanceEmitter.emit(report.instance_plan,
        AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields).should eq(observed.assembler_input)
      # The fresh allocation needs its own caller root even when unselected.
      report.program.root_slot_count.should eq(roots)
      report.thread_publications.size.should eq(roots)
      report.thread_escapes.size.should eq(roots)
      yield report, observed.assembler_input.not_nil!
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout, error: stderr)
      status.exit_code?.should eq(oracle[:exit_code]), "#{mode}: #{stderr}"
      stdout.to_s.should eq(oracle[:stdout])
      stderr.to_s.should be_empty
    end
  end
end

private def instrument_native_joined_thread(ir : String, variant : Symbol, *, probe_getter : Bool = false) : String
  if probe_getter
    start = ir.index("define internal ptr @adamas_thread_entry(") || raise "missing thread entry"
    finish = ir.index("\n}", start) || raise "unterminated thread entry"
    worker = ir[start...finish]
    anchor = worker.lines.find! { |line| line.includes?("%worker_getter_result = call ptr @") }
    anchor.should contain("(ptr %worker_receiver, i32 7)")
    worker.should contain("(ptr %worker_getter_result, i32 1)")
  else
    anchor = "  %worker_context_receiver_slot = getelementptr inbounds %thread_context, ptr %opaque_context, i32 0, i32 0"
  end
  ir = replace_native_instance_ir_line(ir, anchor, "  call void @adamas_spec_check_worker()\n#{anchor}")
  if variant == :early_read
    result = "  %worker_joined_result = load i32, ptr %worker_context_result_slot, align 4"
    join = "  %thread_join_status = call i32 @GC_pthread_join(ptr %worker_handle_value, ptr null)"
    ir = replace_native_instance_ir_line(ir, result, "")
    ir = replace_native_instance_ir_line(ir, join, "#{result}\n#{join}")
  end
  case variant
  when :synchronous
    ir = ir.gsub("@GC_pthread_create(", "@adamas_spec_sync_create(").gsub("@GC_pthread_join(", "@adamas_spec_sync_join(")
  when :deferred, :early_read
    ir = ir.gsub("@GC_pthread_create(", "@adamas_spec_defer_create(").gsub("@GC_pthread_join(", "@adamas_spec_defer_join(")
  when :failed_create
    ir = ir.gsub("@GC_pthread_create(", "@adamas_spec_refuse_create(")
  when :failed_join
    ir = ir.gsub("@GC_pthread_create(", "@adamas_spec_defer_create(").gsub("@GC_pthread_join(", "@adamas_spec_refuse_join(")
  end
  ir + "\ndeclare void @adamas_spec_check_worker()\n"
end

private NATIVE_INSTANCE_RETURN_ALLOCATION  = File.join(__DIR__, "fixtures", "instance-bridge-method-allocation")
private NATIVE_INSTANCE_STACK_TRIAL        = File.join(__DIR__, "fixtures", "instance-bridge-stack-trial")
private NATIVE_INSTANCE_PENDING_STACK_GAPS = AdamasV2::ProjectNativeInstanceStackProofGap::RootTransitions |
                                             AdamasV2::ProjectNativeInstanceStackProofGap::AllocationFailure |
                                             AdamasV2::ProjectNativeInstanceStackProofGap::CollectorEntry

private def native_instance_allocation_call(
  plan : AdamasV2::ProjectNativeInstanceEmissionPlan,
  method : AdamasV2::ProjectNativeInstanceMethodIR,
) : String
  allocation = method.allocation.not_nil!
  klass = plan.class_for(method.method.owner)
  "  %value_#{allocation.result_id} = call ptr @GC_malloc(i64 #{klass.layout.size_bytes})"
end

private def native_instance_stack_trial_header(
  plan : AdamasV2::ProjectNativeInstanceEmissionPlan,
  ir : AdamasV2::ProjectNativeInstanceMethodIR,
) : String
  "define internal i32 @#{plan.method_symbol(ir)}(ptr %receiver, i32 %argument, ptr %result_root) {"
end

# Try one narrowly scoped ABI in the real backend's test observation. Refuse
# any unaccounted-for use of a retired slot when rewriting the survivors.
private def project_native_instance_stack_trial(
  ir : String,
  projection : AdamasV2::ProjectNativeInstanceStackRootProjection,
  *,
  keep_checked_request : Bool = false,
) : String
  # This test-only rewrite renumbers individual instructions, never loop bounds.
  ir.should_not match(/call void @instance_(republish|reload)_roots\(/)
  plan = projection.plan
  local = projection.method_ir
  symbol = plan.method_symbol(local)
  local_calls = projection.retired_calls
  local_calls.each do |call|
    slot = plan.invocation_root_slot(call.result_id).not_nil!
    arguments = "ptr %receiver_#{call.result_id}, i32 #{call.argument}"
    before = "  %value_#{call.result_id} = call i32 @#{symbol}(#{arguments}, ptr %root_slot_#{slot})"
    ir = replace_native_instance_ir_line(ir, before, "  %value_#{call.result_id} = call i32 @#{symbol}(#{arguments})")
  end

  allocation = local.allocation.not_nil!
  klass = plan.class_for(local.method.owner)
  header = native_instance_stack_trial_header(plan, local)
  ir = replace_native_instance_ir_line(ir, header, header.sub(", ptr %result_root", ""))
  scope = symbol.sub("instance_", "")
  raw = "%value_#{allocation.result_id}"
  checked_request = <<-LLVM
    #{native_instance_allocation_call(plan, local)}
      %allocation_is_null_#{scope} = icmp eq ptr #{raw}, null
      br i1 %allocation_is_null_#{scope}, label %allocation_failed_#{scope}, label %allocation_ready_#{scope}
    allocation_failed_#{scope}:
      call void @llvm.trap()
      unreachable
    allocation_ready_#{scope}:
    LLVM
  heap_allocation = "#{checked_request}\n  store volatile ptr #{raw}, ptr %result_root"
  ir.includes?(heap_allocation + "\n").should be_true, "expected the emitted heap allocation in #{symbol}"
  stack = "  #{raw} = alloca %instance_class_#{klass.class_id}, align #{klass.layout.alignment_bytes}"
  # Negative control: keep the checked request but still read the stack record.
  stack = checked_request.gsub(raw, "%unused_heap") + "\n" + stack if keep_checked_request
  ir = ir.sub(heap_allocation, stack)

  old_count = plan.root_slot_count
  new_count = projection.root_slot_count
  old_count.times do |slot|
    address = "  %root_slot_#{slot} = getelementptr inbounds [#{old_count} x ptr], ptr @instance_roots, i64 0, i64 "
    compact_slot = projection.projected_slot(slot)
    ir = replace_native_instance_ir_line(ir, "#{address}#{slot}", compact_slot ? "#{address}#{compact_slot}" : "")
  end
  retired_calls = local_calls.map { |call| "call_#{call.result_id}" }
  lines = ir.lines.reject do |line|
    transition = line.match(/%(?:pre|post)_root_(call_\d+|\d+)_(\d+)\b/)
    transition && (retired_calls.includes?(transition[1]) || projection.projected_slot(transition[2].to_i).nil?)
  end
  ir = lines.join("\n") + "\n"
  old_end = "  %root_table_end = getelementptr inbounds [#{old_count} x ptr], ptr @instance_roots, i64 0, i64 #{old_count}"
  ir = replace_native_instance_ir_line(ir, old_end, old_end.sub(/#{old_count}\z/, new_count.to_s))
  ir = ir.gsub("[#{old_count} x ptr]", "[#{new_count} x ptr]")
  ir.gsub(/%root_slot_(\d+)\b/) do |_slot, match|
    slot = match[1].to_i
    projected = projection.projected_slot(slot) || raise "stack trial still uses retired root slot #{slot}"
    "%root_slot_#{projected}"
  end
end

private def instrument_native_heap_root_lifetime(
  ir : String,
  projection : AdamasV2::ProjectNativeInstanceStackRootProjection,
  variant : Symbol,
) : String
  plan = projection.plan
  plan.root_slot_count.should eq(6)
  ir = expose_native_root_slots(ir)
  return ir if variant == :retained

  calls = projection.retired_calls
  calls.each_with_index do |call, index|
    slot = plan.invocation_root_slot(call.result_id).not_nil!
    address = "%root_slot_#{slot}"
    # Anchor the lifetime intervention to the call that owns this slot.
    # Selective publication has no synthetic post-allocation loads.
    calls_to_slot = ir.lines.select { |line| line.includes?("call ") && line.ends_with?("ptr #{address})") }
    calls_to_slot.size.should eq(1), "expected one allocating call for #{address}"
    boundary = calls_to_slot.first
    clear = "  store volatile ptr null, ptr #{address}"
    if index == calls.size - 1
      return_line = "  ret i32 0"
      case variant
      when :late_second_clear
        ir = replace_native_instance_ir_line(ir, return_line, "#{clear}\n#{return_line}")
        next
      when :hidden_second_root
        rooted = "%adamas_spec_saved_root"
        clear = "  #{rooted} = load volatile ptr, ptr #{address}\n#{clear}"
        retain = "  store volatile ptr #{rooted}, ptr @adamas_spec_extra_root"
        ir = replace_native_instance_ir_line(ir, return_line, "#{retain}\n#{return_line}")
        ir += "\n@adamas_spec_extra_root = internal global ptr null\n"
      end
    end
    ir = replace_native_instance_ir_line(ir, boundary, "#{boundary}\n#{clear}")
  end

  ir = redirect_native_local_allocation(ir, projection, "adamas_spec_refuse_second_local") if variant == :failed_allocation
  ir
end

private def redirect_native_local_allocation(
  ir : String,
  projection : AdamasV2::ProjectNativeInstanceStackRootProjection,
  symbol : String,
) : String
  plan = projection.plan
  local = projection.method_ir
  allocation = native_instance_allocation_call(plan, local)
  entry = "#{native_instance_stack_trial_header(plan, local)}\nentry:\n#{allocation.sub("@GC_malloc(", "@adamas_spec_allocate(")}\n"
  ir.includes?(entry).should be_true, "expected the emitted local heap allocation"
  ir.sub(entry, entry.sub("@adamas_spec_allocate(", "@#{symbol}(")) + "\ndeclare ptr @#{symbol}(i64)\n"
end

# Keep the rooted heap record and copy its initialized bytes just before the
# leaf call. The leaf observer receives the same pointer as its field read.
private def instrument_native_stack_copy(
  ir : String,
  projection : AdamasV2::ProjectNativeInstanceStackRootProjection,
  variant : Symbol,
) : String
  plan = projection.plan
  local = projection.method_ir
  allocation = local.allocation.not_nil!
  klass = plan.class_for(local.method.owner)
  copy_type = "%instance_class_#{klass.class_id}"
  alignment = klass.layout.alignment_bytes
  heap = "%value_#{allocation.result_id}"
  call = local.operations.find!(&.kind.call_int32?)
  leaf = call.scalar_call.not_nil!
  symbol = plan.method_symbol(leaf.target)
  before = "  %value_#{call.result_id} = call i32 @#{symbol}(ptr #{heap}, i32 #{leaf.argument})"
  receiver = variant == :heap_receiver ? heap : "%stack_record"
  copy = <<-LLVM
      %stack_record = alloca #{copy_type}, align #{alignment}
      %initialized_record = load #{copy_type}, ptr #{heap}, align #{alignment}
      store #{copy_type} %initialized_record, ptr %stack_record, align #{alignment}
    #{before.sub("ptr #{heap},", "ptr #{receiver},")}
    LLVM

  ir = instrument_native_heap_root_lifetime(ir, projection, variant == :released_root ? :released : :retained)
  ir = redirect_native_local_allocation(ir, projection, "adamas_spec_collect_local") unless variant == :skipped_collection
  ir = replace_native_instance_ir_line(ir, before, copy)
  leaf_entry = "define internal i32 @#{symbol}(ptr %receiver, i32 %argument) {\nentry:\n"
  ir.includes?(leaf_entry).should be_true, "expected the emitted scalar leaf"
  ir = ir.sub(leaf_entry, leaf_entry + "  call void @adamas_spec_check_local_receiver(ptr %receiver)\n")
  if variant == :heap_field_read
    start = ir.index!(leaf_entry)
    finish = ir.index!("\n}", start)
    leaf = ir[start...finish]
    reads = leaf.lines.select { |line| line.includes?("getelementptr inbounds %instance_class_") && line.includes?("ptr %receiver,") }
    reads.size.should eq(1), "expected exactly one leaf field read"
    leaf = leaf.sub(reads.first, reads.first.sub("ptr %receiver,", "ptr %field_receiver,"))
    leaf = leaf.sub(leaf_entry, leaf_entry + "  %field_receiver = call ptr @adamas_spec_local_heap(ptr %receiver)\n")
    ir = ir[0...start] + leaf + ir[finish..]
    ir += "\ndeclare ptr @adamas_spec_local_heap(ptr)\n"
  end
  ir + "\ndeclare void @adamas_spec_check_local_receiver(ptr)\n"
end

private def check_native_method_allocation_order(ir : String, local : Bool) : Nil
  start = ir.index!(" @instance_method_0(")
  body = ir[start...ir.index!("\n}", start)]
  steps = [
    "%value_2 = call ptr @GC_malloc(",
    "%allocation_is_null_method_0 = icmp eq ptr %value_2, null",
    "br i1 %allocation_is_null_method_0, label %allocation_failed_method_0, label %allocation_ready_method_0",
    "allocation_failed_method_0:",
    "call void @llvm.trap()",
    "unreachable",
    "allocation_ready_method_0:",
    "store volatile ptr %value_2, ptr %result_root",
    "store i32 0, ptr %header_method_0,",
    "store i32 %argument, ptr %constructor_field_method_0_0,",
    local ? "%value_3 = call i32 @instance_method_1(ptr %value_2, i32 1)" : "ret void",
  ]
  positions = steps.map { |step| body.index!(step) }
  positions.should eq(positions.sort), body
end

private def check_native_method_field_effects(report : AdamasV2::SpecSupport::NativeInstanceReceiverReport, local : Bool) : Nil
  method = report.program.invocations.first.method_ir
  allocation = method.allocation.not_nil!
  initializer = method.field_initialization.not_nil!.initializer.not_nil!
  write = initializer.field_writes.first
  construction = AdamasV2::ProjectNativeInstanceFieldWitness.new(allocation.source, write.field.declaration, write.source)
  build = report.method_taints.find! { |summary| summary.scope == method.method.declaration }
  leaf_ir = if local
              method.operations.find!(&.kind.call_int32?).scalar_call.not_nil!.target
            else
              report.program.invocations.find! { |invocation| invocation.method_ir.method.name == "bump" }.method_ir
            end
  leaf = report.method_taints.find! { |summary| summary.scope == leaf_ir.method.declaration }
  field_read = leaf_ir.operations.first
  leaf.field_read_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)
  leaf.field_initialization_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownAbsent)
  leaf.coverage_gap.should be_nil
  leaf.dependencies.should be_empty
  leaf.evidence.should eq(leaf_ir.operations.map(&.source))
  leaf.field_read.should eq(AdamasV2::ProjectNativeInstanceFieldWitness.new(leaf.scope, write.field.declaration, field_read.source))

  build.field_initialization_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)
  build.field_initialization.should eq(construction)
  build.coverage_gap.should be_nil
  build.evidence.first(2).should eq([allocation.source, write.source])

  analysis = AdamasV2::ProjectNativeInstanceTaintAnalysis
  before_write = analysis.query(method, max_operations: 1)
  before_write.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
  before_write.field_initialization_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::Unknown)
  before_write.field_initialization.should be_nil
  before_write.evidence.should eq([allocation.source])
  before_write.dependencies.should be_empty

  after_write = analysis.query(method, max_operations: 2)
  after_write.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
  after_write.field_initialization.should eq(construction)
  after_write.field_initialization_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)
  after_write.field_read_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::Unknown)
  after_write.evidence.should eq([allocation.source, write.source])
  after_write.dependencies.should eq([initializer.method.declaration])

  if local
    call = method.operations.find!(&.kind.call_int32?)
    build.field_read_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)
    read = AdamasV2::ProjectNativeInstanceFieldWitness.new(allocation.source, write.field.declaration, field_read.source)
    build.field_read.should eq(read)
    build.dependencies.should eq([initializer.method.declaration, leaf.scope])
    build.evidence.should eq([allocation.source, write.source, call.source] + leaf.evidence + [method.operations.last.source])

    before_read = analysis.query(method, max_operations: 3)
    before_read.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
    before_read.field_initialization_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)
    before_read.field_initialization.should eq(construction)
    before_read.field_read_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::Unknown)
    before_read.evidence.should eq(build.evidence.first(3))
    before_read.dependencies.should eq(build.dependencies)

    after_read = analysis.query(method, max_operations: 4)
    after_read.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
    after_read.field_read_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)
    after_read.field_read.should eq(read)
  else
    build.field_read_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownAbsent)
    build.field_read.should be_nil
    build.dependencies.should eq([initializer.method.declaration])
    build.evidence.should eq([allocation.source, write.source, method.operations.last.source])
  end
end

private def native_reference_program_output(output : String) : String
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout, error: stderr)
  status.success?.should be_true, stderr.to_s
  stdout.to_s
end

private def check_native_scalar_local_calls(fixture : String, expected : String, object_count : Int32 = 1) : Nil
  oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
  oracle[:success].should be_true, oracle[:stderr]
  oracle[:stdout].should eq(expected)

  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-calls") do |scratch|
    %w(debug release).each do |mode|
      inputs = {} of AdamasV2::NativeInstanceOptimizationMode => String
      symbols = nil.as(Tuple(String, String, String, String)?)
      {AdamasV2::NativeInstanceOptimizationMode::Direct,
       AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
       AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields,
       AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores}.each do |optimization|
        output = File.join(scratch, "#{mode}-#{optimization}")
        observed = observe_native_instance_emission(fixture, output, mode,
          report_enabled: true, instance_optimization: optimization)
        plan = observed.report.not_nil!.instance_plan
        symbols = {
          plan.method_symbol(plan.method_irs.find!(&.method.name.==("local"))),
          plan.method_symbol(plan.method_irs.find!(&.method.name.==("step"))),
          plan.method_symbol(plan.method_irs.find!(&.method.name.==("shift"))),
          plan.method_symbol(plan.method_irs.find!(&.method.name.==("read"))),
        }
        inputs[optimization] = observed.assembler_input.not_nil!
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout, error: stderr)
        status.exit_code?.should eq(oracle[:exit_code])
        stdout.to_s.should eq(oracle[:stdout])
        stderr.to_s.should be_empty
      end

      local, step, shift, read = symbols.not_nil!
      direct = inputs[AdamasV2::NativeInstanceOptimizationMode::Direct]
      forwarded = inputs[AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields]
      inputs[AdamasV2::NativeInstanceOptimizationMode::EmptySchedule].should eq(direct)
      direct_local = native_instance_function(direct, local)
      forwarded_local = native_instance_function(forwarded, local)
      direct_local.scan(/call i32 @#{step}\(/).size.should eq(2)
      direct_local.scan(/call i32 @#{shift}\(/).size.should eq(object_count)
      direct_local.should contain("call i32 @#{read}(")
      {step, shift, read}.each do |leaf|
        forwarded_local.should_not contain("call i32 @#{leaf}(")
        normalize_native_check_ids(native_instance_function(forwarded, leaf)).should eq(
          normalize_native_check_ids(native_instance_function(direct, leaf)))
      end
      {direct_local, forwarded_local}.each do |body|
        body.scan(/call .*@GC_malloc\(/).size.should eq(object_count)
        body.scan(/icmp eq ptr /).size.should eq(object_count)
        roots = body.scan(/store volatile ptr %\w+, ptr (%\w+)/).map(&.[1])
        roots.size.should eq(object_count)
        roots.uniq.size.should eq(object_count)
      end
      forwarded_local.scan(/load i32, ptr /).size.should eq(0)
      # Header, two initializers and one shift per object, plus both arms of two steps.
      forwarded_local.scan(/store i32 /).size.should eq(4 * object_count + 4)
      # Each extra allocation protects both arms of the preceding step.
      # Later shifts consume the SSA values even for the omitted stores.
      writes = forwarded_local.lines.select { |line| line.includes?("store i32 %forward_") }
      writes.size.should eq(4 + object_count)
      expected = forwarded_local
      writes[(object_count - 1) * 2...4].each { |line| expected = expected.sub("#{line}\n", "") }
      inputs[AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores].should eq(forwarded.sub(forwarded_local, expected))
      if object_count == 2
        # SSA can produce the right stdout even when a write uses the other object's address.
        receivers = forwarded_local.scan(/(%\w+) = call ptr @GC_malloc\(/).map(&.[1])
        fields = forwarded_local.scan(/(%constructor_field_\w+_0) = getelementptr inbounds [^,]+, ptr (%\w+), i32 0, i32 1/)
        fields.map(&.[2]).should eq(receivers)
        left, right = fields.map(&.[1])
        writes = forwarded_local.scan(/store i32 [^,]+, ptr (%constructor_field_\w+_0),/).map(&.[1])
        writes.should eq([left, left, left, right, right, right, left, right])
      end
      forwarded_local.scan(/ = phi i32 /).size.should eq(2)
      forwarded_local.scan(/call \{ i32, i1 \} @llvm\.sadd\.with\.overflow\.i32/).size.should eq(3)
      # Each joined value must reach a later operation in the caller.
      merges = forwarded_local.scan(/(%forward_merge_\w+) = phi i32 /).map(&.[1])
      merges.size.should eq(2)
      merges.each do |merge|
        forwarded_local.lines.count { |line| line.includes?(merge) }.should be >= 2
      end
    end
  end
end

describe "ProductCompiler native instance integration" do
  it "preserves mixed local reference identities across allocation and return" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-mixed-locals")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("10\n16\n")

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-mixed-local-fields") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          output = File.join(scratch, "#{mode}-#{schedule}")
          observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true,
            transform_ir: ->(ir : String) { expose_native_root_slots(ir) }, link_object: host,
            instance_optimization: schedule)
          ir = observed.assembler_input.not_nil!
          plan = observed.report.not_nil!.instance_plan
          plan.root_slot_count.should eq(7)
          executable = File.join(output, "bundle", "bin", "program")
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = Process.run(executable, clear_env: true, output: stdout, error: stderr)
          status.success?.should be_true, "#{mode} #{schedule}: #{stderr}"
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should be_empty
          {"SelfMixed", "Mixed"}.each do |owner|
            method = plan.method_irs.find! { |entry| entry.method.name == "local" && entry.method.owner.qualified_name == owner }
            symbol = plan.method_symbol(method)
            body = native_instance_function(ir, symbol)
            step = plan.method_irs.find! { |entry| entry.method.name == "step" && entry.method.owner.qualified_name == owner }
            step_symbol = plan.method_symbol(step)
            body.scan(/store ptr .*ptr %constructor_field_/).size.should eq(2)
            body.scan(/store volatile ptr %\w+, ptr %\w+/).size.should eq(2)
            body.scan(/icmp eq ptr /).size.should eq(2)
            body.scan(/call ptr @adamas_spec_allocate\(/).size.should eq(2)
            if schedule.scalar_replace_local_fields?
              body.should_not contain("call i32 @#{step_symbol}(")
              body.should contain("phi i32")
              first_allocation = body.split("call ptr @adamas_spec_allocate(")[1]
              scalar_store = first_allocation.match(/store i32 [^\n]*ptr %constructor_field_[^\n]*_0,/).not_nil!
              ref_store = first_allocation.match(/store ptr [^\n]*ptr %constructor_field_[^\n]*_1,/).not_nil!
              ref_store.begin(0).should be < first_allocation.index("phi i32").not_nil!
              first_allocation.index("phi i32").not_nil!.should be < scalar_store.begin(0)
            else
              body.should contain("call i32 @#{step_symbol}(")
              first_allocation = body.split("call ptr @adamas_spec_allocate(")[1]
              scalar_store = first_allocation.match(/store i32 [^\n]*ptr %constructor_field_[^\n]*_0,/).not_nil!
              scalar_store.begin(0).should be < first_allocation.index("call i32 @#{step_symbol}(").not_nil!
            end
            if mode == "debug" && schedule.scalar_replace_local_fields?
              reference_store = body.lines.find! { |line| !!(line =~ /store ptr [^,]+, ptr %constructor_field_.*_1,/) }
              {:drop, :wrong}.each do |mutation|
                replacement = mutation == :drop ? "" : reference_store.sub(/store ptr [^,]+,/, "store ptr %receiver,")
                transform = ->(ir : String) do
                  exposed = expose_native_root_slots(ir)
                  replace_native_instance_ir_line(exposed, reference_store, replacement)
                end
                mutant = File.join(scratch, "#{owner}-#{mutation}")
                observe_native_instance_emission(fixture, mutant, mode, transform_ir: transform, link_object: host,
                  instance_optimization: schedule)
                executable = File.join(mutant, "bundle", "bin", "program")
                stdout, stderr = IO::Memory.new, IO::Memory.new
                status = Process.run(executable, clear_env: true, output: stdout, error: stderr)
                status.exit_code?.should eq(13)
                stderr.to_s.should contain("invalid mixed object")
                stdout, stderr = IO::Memory.new, IO::Memory.new
                status = Process.run(executable, ["unchecked"], clear_env: true, output: stdout, error: stderr)
                status.success?.should be_true, stderr.to_s
                stdout.to_s.should eq(oracle[:stdout])
                stderr.to_s.should be_empty
              end
            end
          end
        end
      end
    end
  end

  it "materializes scalar-replaced local fields at allocation and return boundaries" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-live-groups")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("15\n-6\n8\n21\n8\n")

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-sroa-boundaries") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true,
          transform_ir: ->(ir : String) { expose_native_root_slots(ir) }, link_object: host,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        plan = observed.report.not_nil!.instance_plan
        local = plan.method_symbol(plan.method_irs.find!(&.method.name.==("local")))
        body = native_instance_function(observed.assembler_input.not_nil!, local)
        body.scan(/call ptr @adamas_spec_allocate\(/).size.should eq(2)
        body.scan(/icmp eq ptr /).size.should eq(2)
        body.scan(/store volatile ptr %\w+, ptr %\w+/).size.should eq(2)
        body.scan(/load i32, ptr /).size.should eq(0)
        body.scan(/call \{ i32, i1 \} @llvm\.sadd\.with\.overflow\.i32/).size.should eq(3)
        body.scan(/ = phi i32 /).size.should eq(2)
        fields = body.scan(/(%\w+) = getelementptr inbounds [^,]+, ptr %\w+, i32 0, i32 ([12])\b/)
          .map { |match| {match[1], match[2]} }.to_h
        stores = body.lines.select { |line| line.includes?("store i32 ") && (pointer = line.match(/ptr (%\w+),/)) && fields.has_key?(pointer[1]) }
        # The first object is published before the second allocation. Its
        # remaining update and both fields of the second object reach return.
        stores.size.should eq(5)
        stores.map { |line| fields[line.match(/ptr (%\w+),/).not_nil![1]] }.sort.should eq(["1", "1", "1", "2", "2"])
        first_interval = body.split("call ptr @adamas_spec_allocate(")[1]
        stores.count { |line| first_interval.includes?(line) }.should eq(2)

        executable = File.join(output, "bundle", "bin", "program")
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = Process.run(executable, ["0", "6", "live-fields"], clear_env: true, output: stdout, error: stderr)
        status.success?.should be_true, stderr.to_s
        stdout.to_s.should eq(oracle[:stdout])
        stderr.to_s.should be_empty
        {3, 5}.each do |request|
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(executable,
            args: [request.to_s, "6", "live-fields"], output: stdout, error: stderr)
          status.exit_signal?.should eq(Signal::TRAP)
          stdout.to_s.should eq(request == 3 ? "" : "15\n")
          stderr.to_s.should eq("refusing heap request #{request}\n")
        end
        if mode == "debug"
          baseline = observe_native_instance_emission(fixture, File.join(scratch, "forwarded"), mode,
            report_enabled: true, instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
          {"step", "shift", "read"}.each do |name|
            symbol = plan.method_symbol(plan.method_irs.find!(&.method.name.==(name)))
            normalize_native_check_ids(native_instance_function(observed.assembler_input.not_nil!, symbol)).should eq(
              normalize_native_check_ids(native_instance_function(baseline.assembler_input.not_nil!, symbol)))
          end
          first_object = body.match(/(%\w+) = call ptr @adamas_spec_allocate\(/).not_nil![1]
          first_fields = body.scan(/(%\w+) = getelementptr inbounds [^,]+, ptr (%\w+), i32 0, i32 1\b/)
            .select { |match| match[2] == first_object }.map(&.[1])
          first_writes = stores.select { |line| first_fields.any? { |field| line.includes?("ptr #{field},") } }
          first_writes.size.should eq(2)
          first_writes.each_with_index do |write, boundary|
            mutant = ->(ir : String) do
              changed = replace_native_instance_ir_line(body + "\n", write, "").rstrip
              exposed = expose_native_root_slots(ir)
              exposed.should contain(body)
              exposed.sub(body, changed)
            end
            mutant_output = File.join(scratch, "missing-boundary-#{boundary}")
            observe_native_instance_emission(fixture, mutant_output, mode, transform_ir: mutant, link_object: host,
              instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = Process.run(File.join(mutant_output, "bundle", "bin", "program"),
              ["0", "6", "live-fields"], clear_env: true, output: stdout, error: stderr)
            status.exit_code?.should eq(13)
            stderr.to_s.should contain("invalid field 1 after request #{boundary + 2}:")
          end
        end
      end
    end
  end

  it "elides overwritten local stores across calls and preserves checked traps" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-field-sequence/main.cr"))
    source = template.sub("@value + delta\n    @value = @value &+ delta\n    @value = @value + delta\n    @value &- delta",
      "@value = @value + delta\n    @value")
    source.should_not eq(template)
    source = source.sub("result.bump(3)", "result.bump(3)\n    result.bump(4)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-elide-local") do |scratch|
      {"normal" => 13, "overflow" => 2147483647, "allocation" => 13}.each do |label, initial|
        project = File.join(scratch, label)
        Dir.mkdir(project)
        variant = source.sub("owner.local(13)", "owner.local(#{initial})")
        if label == "allocation"
          variant = variant.sub("result.bump(3)\n    result.bump(4)",
            "result.bump(3)\n    unused = ::Counter.new(value)\n    result.bump(4)")
        elsif label == "overflow"
          # The checked result has no remaining consumer. Its trap is the
          # only observable effect before a completely independent overwrite.
          variant = variant.sub("result.bump(4)", "result.replace(4)").sub("end\n\nowner",
            "\n  def replace(delta : ::Int32) : ::Int32\n    @value = delta\n    @value\n  end\nend\n\nowner")
        end
        File.write(File.join(project, "main.cr"), variant)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        if label != "overflow"
          oracle[:success].should be_true, oracle[:stderr]
        else
          oracle[:success].should be_false
          oracle[:stderr].should contain("OverflowError")
        end
        %w(debug release).each do |mode|
          inputs = {} of AdamasV2::NativeInstanceOptimizationMode => String
          local = ""
          {AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields,
           AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores,
           AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |optimization|
            output = File.join(scratch, "#{label}-#{mode}-#{optimization}")
            observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
              instance_optimization: optimization)
            plan = observed.report.not_nil!.instance_plan
            local = plan.method_symbol(plan.method_irs.find!(&.method.name.==("local")))
            inputs[optimization] = observed.assembler_input.not_nil!
            stdout, stderr = IO::Memory.new, IO::Memory.new
            executable = File.join(output, "bundle", "bin", "program")
            if label == "overflow"
              status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, output: stdout, error: stderr)
              status.exit_signal?.should eq(Signal::TRAP)
              stdout.to_s.should be_empty
            else
              status = Process.run(executable, clear_env: true, output: stdout, error: stderr)
              status.exit_code?.should eq(oracle[:exit_code])
              stdout.to_s.should eq(oracle[:stdout])
              stderr.to_s.should be_empty
            end
          end
          forwarded = inputs[AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields]
          elided = inputs[AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores]
          before = native_instance_function(forwarded, local)
          after = native_instance_function(elided, local)
          stores = before.lines.select { |line| line.includes?("store i32 ") && line.includes?("ptr %constructor_field_") }
          if label == "allocation"
            stores.size.should eq(4)
            after.should eq(before)
          else
            stores.size.should eq(3)
            after.scan(/store i32 .*ptr %constructor_field_/).size.should eq(2)
            after.should eq(before.sub("#{stores[1]}\n", ""))
          end
          after.scan(/call \{ i32, i1 \} @llvm\.sadd\.with\.overflow\.i32/).size.should eq(label == "overflow" ? 1 : 2)
          elided.should eq(forwarded.sub(before, after))
          scalar = native_instance_function(inputs[AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields], local)
          scalar.scan(/store i32 .*ptr %constructor_field_/).size.should eq(label == "allocation" ? 3 : 1)
          scalar.scan(/call \{ i32, i1 \} @llvm\.sadd\.with\.overflow\.i32/).size.should eq(label == "overflow" ? 1 : 2)
        end
      end
    end
  end

  it "forwards a field sequence that stores the argument and returns the field" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-field-sequence")
    source = File.read(File.join(fixture, "main.cr"))
    original = "    @value + delta\n    @value = @value &+ delta\n    @value = @value + delta\n    @value &- delta"
    source.includes?(original).should be_true
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-sequence-argument") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source.sub(original, "    @value = delta\n    @value"))
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("3\n3\n5\n3\n")
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode,
          report_enabled: true, instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
        plan = observed.report.not_nil!.instance_plan
        local = plan.method_symbol(plan.method_irs.find!(&.method.name.==("local")))
        leaf = plan.method_symbol(plan.method_irs.find!(&.method.name.==("bump")))
        ir = observed.assembler_input.not_nil!
        body = native_instance_function(ir, local)
        body.should_not contain("call i32 @#{leaf}(")
        body.scan(/store i32 %argument, ptr %constructor_field_/).size.should eq(1)
        body.scan(/store i32 3, ptr %constructor_field_/).size.should eq(1)
        body.scan(/load i32, ptr /).size.should eq(0)
        native_instance_function(ir, leaf).scan(/load i32, ptr %method_\d+_field_0/).size.should eq(1)
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(File.join(output, "bundle", "bin", "program"), output: stdout, error: stderr)
        status.success?.should be_true, stderr.to_s
        stdout.to_s.should eq(oracle[:stdout])
        stderr.to_s.should be_empty
      end
    end
  end

  it "preserves checked traps in discarded and overwritten field sequence computations" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-field-sequence")
    source = File.read(File.join(fixture, "main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-sequence-traps") do |scratch|
      # The first case traps in the discarded expression. The second reaches
      # the checked field assignment after the wrapping assignment.
      {"discarded" => 2147483647, "assigned" => 2147483643}.each do |name, initial|
        project = File.join(scratch, name)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source.sub("owner.local(13)", "owner.local(#{initial})"))
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_false
        oracle[:stderr].should contain("OverflowError")
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{name}-#{mode}")
          observed = observe_native_instance_emission(project, output, mode,
            report_enabled: true, instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_symbol(plan.method_irs.find!(&.method.name.==("local")))
          leaf = plan.method_symbol(plan.method_irs.find!(&.method.name.==("bump")))
          body = native_instance_function(observed.assembler_input.not_nil!, local)
          body.should_not contain("call i32 @#{leaf}(")
          body.scan(/call \{ i32, i1 \} @llvm\.sadd\.with\.overflow\.i32/).size.should eq(2)
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(
            File.join(output, "bundle", "bin", "program"), output: stdout, error: stderr)
          status.exit_signal?.should eq(Signal::TRAP)
          stdout.to_s.should be_empty
        end
      end
    end
  end

  it "forwards independent scalar fields while preserving shared writes and allocation effects" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-multi-field")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("43\n32\n14\n40\n24\n43\n")

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-multi-field") do |scratch|
      %w(debug release).each do |mode|
        inputs = {} of AdamasV2::NativeInstanceOptimizationMode => String
        local = leaf = ""
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(fixture, output, mode,
            report_enabled: true, instance_optimization: optimization)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_symbol(plan.method_irs.find!(&.method.name.==("local")))
          leaf = plan.method_symbol(plan.method_irs.find!(&.method.name.==("bump")))
          inputs[optimization] = observed.assembler_input.not_nil!
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(oracle[:exit_code])
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should be_empty
        end

        direct = inputs[AdamasV2::NativeInstanceOptimizationMode::Direct]
        forwarded = inputs[AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields]
        inputs[AdamasV2::NativeInstanceOptimizationMode::EmptySchedule].should eq(direct)
        direct_local = native_instance_function(direct, local)
        body = native_instance_function(forwarded, local)
        direct_local.should contain("call i32 @#{leaf}(")
        body.should_not contain("call i32 @#{leaf}(")
        body.should contain("@GC_malloc(")
        body.should contain("icmp eq ptr")
        body.should contain("store volatile ptr")

        # Check distinct addresses and the values written to each field in order.
        pointers = (0..1).map do |field|
          body.match(/(%constructor_field_\w+_#{field}) = getelementptr .*?, i32 #{field + 1}\n/).not_nil![1]
        end
        pointers[0].should_not eq(pointers[1])
        stores = body.scan(/store i32 ([^,]+), ptr (%constructor_field_\w+), align /).map { |match| {match[1], match[2]} }
        stores.size.should eq(6)
        stores[0].should eq({"%argument", pointers[0]})
        stores[1].should eq({"40", pointers[1]})
        stores.map(&.[1]).should eq([pointers[0], pointers[1], pointers[1], pointers[0], pointers[1], pointers[0]])
        right_wrap = body.match(/(%forward_\d+) = add i32 40, 3/).not_nil![1]
        left_checked = body.match(/(%forward_\d+) = extractvalue \{ i32, i1 \} .*?, 0/).not_nil![1]
        right_checked = body.scan(/(%forward_\d+) = extractvalue \{ i32, i1 \} .*?, 0/).last[1]
        left_wrap = body.match(/(%forward_\d+) = add i32 #{Regex.escape(left_checked)}, 3/).not_nil![1]
        stores[2..].map(&.[0]).should eq([right_wrap, left_checked, right_checked, left_wrap])
        body.should contain("i32 #{right_wrap}, i32 3)")
        body.should contain(" = sub i32 #{right_checked}, 3")
        body.scan(/load i32, ptr /).size.should eq(0)
        leaf_body = native_instance_function(direct, leaf)
        leaf_body.should contain("_field_0 = getelementptr")
        leaf_body.should contain("_field_1 = getelementptr")
        normalize_native_check_ids(native_instance_function(forwarded, leaf)).should eq(normalize_native_check_ids(leaf_body))

        if mode == "debug"
          # Corrupt only the shared leaf's right-field store. The shared calls
          # must expose the heap mutation even when the local result is forwarded.
          transform = ->(ir : String) do
            shared = native_instance_function(ir, leaf)
            left_pointer = shared.match(/(%method_\d+_field_0) = getelementptr/).not_nil![1]
            right_pointer = shared.match(/(%method_\d+_field_1) = getelementptr/).not_nil![1]
            store = shared.lines.reverse.find! { |line| line.includes?("store i32 ") && line.includes?("ptr #{right_pointer},") }
            ir.sub(shared, replace_native_instance_ir_line(shared + "\n", store, store.sub(right_pointer, left_pointer)).rstrip)
          end
          output = File.join(scratch, "collapsed-shared-field")
          observe_native_instance_emission(fixture, output, mode, transform_ir: transform,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
          stdout = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout)
          status.success?.should be_true
          stdout.to_s.should_not eq(oracle[:stdout])

          # Replay the right checked addition using its stale constructor value.
          stale = ->(ir : String) do
            local_body = native_instance_function(ir, local)
            pattern = /@llvm\.sadd\.with\.overflow\.i32\(i32 #{Regex.escape(right_wrap)}, i32 3\)/
            local_body.scan(pattern).size.should eq(1)
            ir.sub(local_body, local_body.sub(pattern, "@llvm.sadd.with.overflow.i32(i32 40, i32 3)"))
          end
          output = File.join(scratch, "stale-forwarded-field")
          observe_native_instance_emission(fixture, output, mode, transform_ir: stale,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
          stdout = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout)
          status.success?.should be_true
          stdout.to_s.should eq("40\n32\n14\n40\n24\n40\n")
        end
      end
    end
  end

  it "refuses incomplete, mistyped and unsupported multi-field constructors before publication" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-multi-field/main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-multi-field-refusal") do |scratch|
      {
        "root-arity"  => {template.sub("Counter.new(7, 29)", "Counter.new(7)"), "constructor arguments must match"},
        "local-arity" => {template.sub("::Counter.new(value, 40)", "::Counter.new(value)"), "constructor requires matching Int32 fields"},
        "overflow"    => {template.sub("value, 40", "value, 2147483648"), "constructor literal must fit Int32"},
        "wide"        => {template.sub("value, 40", "value, 40_i64"), "constructor literal must fit Int32"},
        "expression"  => {template.sub("value, 40", "value, value - 1"), "constructor argument requires"},
        "mixed"       => {template.sub("@right : ::Int32", "@right : ::Counter"), "reference initializer argument must name a previously constructed ::Counter local"},
      }.each do |label, pair|
        project = File.join(scratch, label)
        Dir.mkdir(project)
        root = File.join(project, "main.cr")
        File.write(root, pair[0])
        output = File.join(scratch, "#{label}-out")
        result = native_instance_product_compiler(project).compile(
          root_path: root, output_directory: output, target: NATIVE_INSTANCE_PRODUCT_TARGET, mode: "debug",
        )
        result.compiled?.should be_false, label
        result.native_result.not_nil!.diagnostic.not_nil!.message.should contain(pair[1])
        File.exists?(output).should be_false
      end
    end
  end

  it "still requests each multi-field object and traps before using a refused allocation" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-multi-field")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-multi-field-requests") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(NATIVE_INSTANCE_STACK_TRIAL, "heap_request_count.c"))
      counted = ->(ir : String) do
        ir = replace_native_instance_ir_line(ir, "define i32 @main() {", "define i32 @adamas_spec_program() {")
        ir.gsub("@GC_malloc(", "@adamas_spec_counted_allocate(")
      end
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observe_native_instance_emission(fixture, output, mode, transform_ir: counted, link_object: host,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
        executable = File.join(output, "bundle", "bin", "program")
        stdout, stderr = IO::Memory.new, IO::Memory.new
        Process.run(executable, ["0"], clear_env: true, output: stdout, error: stderr).success?.should be_true
        stdout.to_s.should eq("43\n32\n14\n40\n24\n43\n")
        stderr.to_s.should eq("heap requests 3\n")
        {2 => "", 3 => "43\n32\n14\n40\n24\n"}.each do |request, prefix|
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [request.to_s], output: stdout, error: stderr)
          status.exit_signal?.should eq(Signal::TRAP)
          stdout.to_s.should eq(prefix)
          stderr.to_s.should eq("refusing heap request #{request}\n")
        end
      end
    end
  end

  it "preserves checked overflow in a forwarded secondary scalar field" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-multi-field")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-multi-field-overflow") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = File.read(File.join(fixture, "main.cr"))
      File.write(File.join(project, "main.cr"), source.sub("::Counter.new(value, 40)", "::Counter.new(value, 2147483643)"))
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      oracle[:stderr].should contain("OverflowError")
      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true, instance_optimization: optimization)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_symbol(plan.method_irs.find!(&.method.name.==("local")))
          native_instance_function(observed.assembler_input.not_nil!, local).includes?("@llvm.sadd.with.overflow.i32").should eq(optimization.forward_local_fields?)
          stdout = IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"), output: stdout)
          status.exit_signal?.should eq(Signal::TRAP)
          stdout.to_s.should be_empty
        end
      end
    end
  end

  it "joins divergent local field states through the product compiler" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-field-join")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("7\n-2\n13\n3\n-2147483642\n")

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-join") do |scratch|
      %w(debug release).each do |mode|
        inputs = {} of AdamasV2::NativeInstanceOptimizationMode => String
        symbols = nil.as(Tuple(String, String)?)
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(fixture, output, mode,
            report_enabled: true, instance_optimization: optimization)
          plan = observed.report.not_nil!.instance_plan
          symbols = {
            plan.method_symbol(plan.method_irs.find!(&.method.name.==("local"))),
            plan.method_symbol(plan.method_irs.find!(&.method.name.==("bump"))),
          }
          inputs[optimization] = observed.assembler_input.not_nil!
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(oracle[:exit_code])
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should be_empty
        end
        local, leaf = symbols.not_nil!
        direct = inputs[AdamasV2::NativeInstanceOptimizationMode::Direct]
        forwarded = inputs[AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields]
        inputs[AdamasV2::NativeInstanceOptimizationMode::EmptySchedule].should eq(direct)
        direct_local = native_instance_function(direct, local)
        forwarded_local = native_instance_function(forwarded, local)
        direct_local.should contain("call i32 @#{leaf}(")
        forwarded_local.should_not contain("call i32 @#{leaf}(")
        forwarded_local.should contain("@GC_malloc(")
        forwarded_local.should contain("store volatile ptr")
        forwarded_local.scan(/load i32, ptr /).size.should eq(0)
        forwarded_local.should contain("br i1 ")
        forwarded_local.scan(/ = phi i32 /).size.should eq(3)
        forwarded_local.should contain("@llvm.sadd.with.overflow.i32")
        forwarded_local.scan(/store i32 /).size.should eq(9)
        normalize_native_check_ids(native_instance_function(forwarded, leaf)).should eq(
          normalize_native_check_ids(native_instance_function(direct, leaf)))

        if mode == "debug"
          host = compile_native_instance_probe_host(scratch, File.join(NATIVE_INSTANCE_STACK_TRIAL, "heap_request_count.c"))
          transform = ->(ir : String) do
            ir = replace_native_instance_ir_line(ir, "define i32 @main() {", "define i32 @adamas_spec_program() {")
            ir.gsub("@GC_malloc(", "@adamas_spec_counted_allocate(")
          end
          output = File.join(scratch, "counted")
          observe_native_instance_emission(fixture, output, mode, transform_ir: transform, link_object: host,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
          executable = File.join(output, "bundle", "bin", "program")
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(executable, ["0"], clear_env: true, output: stdout, error: stderr)
          status.success?.should be_true
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should eq("heap requests 4\n")
          {2 => "", 3 => "7\n", 4 => "7\n-2\n13\n3\n"}.each do |request, prefix|
            stdout = IO::Memory.new
            stderr = IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [request.to_s], output: stdout, error: stderr)
            status.exit_signal?.should eq(Signal::TRAP)
            stdout.to_s.should eq(prefix)
            stderr.to_s.should eq("refusing heap request #{request}\n")
          end
        end
      end
    end
  end

  it "refuses unsupported field branches before publishing the product" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-field-join/main.cr"))
    shape = "an Int32 method supports only Int32 and Bool assignments"
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-branch-refusal") do |scratch|
      {
        "ternary"           => {template.sub("@other = delta", "@other = delta > 0 ? delta : +delta"), shape},
        "compound"          => {template.sub("@value = @value + delta", "@value ||= delta"), shape},
        "result"            => {template.sub("    @value\n  end", "    +@value\n  end"), shape},
        "unknown-condition" => {template.sub("@value > 0", "@value & 1"), "a condition in an Int32 method joins comparisons of two Int32 values"},
        "branch-call"       => {template.sub("@other = delta", "@other = bump(delta)"), "an Int32 method cannot call itself, directly or through another method"},
      }.each do |label, pair|
        project = File.join(scratch, label)
        Dir.mkdir(project)
        root = File.join(project, "main.cr")
        File.write(root, pair[0])
        output = File.join(scratch, "#{label}-out")
        result = native_instance_product_compiler(project).compile(
          root_path: root, output_directory: output, target: NATIVE_INSTANCE_PRODUCT_TARGET, mode: "debug",
        )
        result.compiled?.should be_false, label
        result.native_result.not_nil!.diagnostic.not_nil!.message.should contain(pair[1])
        File.exists?(output).should be_false
      end
    end
  end

  it "traps on a taken checked overflow in a joined local field" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-field-join")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-join-overflow") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = File.read(File.join(fixture, "main.cr")).split("owner = Counter.new", 2).first
      source = source.sub("result.bump(-3)", "result.bump(3)")
      File.write(File.join(project, "main.cr"), source + "owner = Counter.new(0, 40)\nputs(owner.local(2147483647))\n")
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      oracle[:stderr].should contain("OverflowError")

      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observe_native_instance_emission(project, output, mode, instance_optimization: optimization)
          stdout = IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"), output: stdout)
          status.exit_signal?.should eq(Signal::TRAP)
          stdout.to_s.should be_empty
        end
      end
    end
  end

  it "preserves incoming fields across nested one-sided joins" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-nested-field-join") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), <<-CRYSTAL)
        class Counter
          def initialize(@value : ::Int32, @other : ::Int32)
          end

          def local(value : ::Int32) : ::Int32
            result = ::Counter.new(value, 40)
            result.bump(3)
          end

          def bump(delta : ::Int32) : ::Int32
            if @value > 0
              if @value > delta
                @value = @value + delta
              else
                @other = @other &- delta
              end
            else
              @value = @value &- delta
            end
            @value
          end
        end

        owner = Counter.new(7, 40)
        puts(owner.local(5))
        puts(owner.local(3))
        puts(owner.local(1))
        puts(owner.local(0))
        puts(owner.local(-1))
        puts(owner.bump(-3))
        CRYSTAL
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("8\n3\n1\n-3\n-4\n4\n")
      {AdamasV2::NativeInstanceOptimizationMode::Direct,
       AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
        output = File.join(scratch, optimization.to_s)
        observed = observe_native_instance_emission(project, output, report_enabled: true, instance_optimization: optimization)
        plan = observed.report.not_nil!.instance_plan
        local = plan.method_symbol(plan.method_irs.find!(&.method.name.==("local")))
        body = native_instance_function(observed.assembler_input.not_nil!, local)
        if optimization.forward_local_fields?
          body.scan(/load i32, ptr /).size.should eq(0)
          body.scan(/ = phi i32 /).size.should be >= 2
          body.should contain("@llvm.sadd.with.overflow.i32")
        end
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout, error: stderr)
        status.exit_code?.should eq(oracle[:exit_code])
        stdout.to_s.should eq(oracle[:stdout])
        stderr.to_s.should be_empty
      end
    end
  end

  it "forwards a local field sequence while preserving shared writes and allocation effects" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-field-sequence")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("16\n10\n18\n20\n")

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-sequence") do |scratch|
      %w(debug release).each do |mode|
        inputs = {} of AdamasV2::NativeInstanceOptimizationMode => String
        symbols = nil.as(Tuple(String, String)?)
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(fixture, output, mode,
            report_enabled: true, instance_optimization: optimization)
          plan = observed.report.not_nil!.instance_plan
          symbols = {
            plan.method_symbol(plan.method_irs.find!(&.method.name.==("local"))),
            plan.method_symbol(plan.method_irs.find!(&.method.name.==("bump"))),
          }
          inputs[optimization] = observed.assembler_input.not_nil!
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(oracle[:exit_code])
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should be_empty
        end
        local, leaf = symbols.not_nil!
        direct = inputs[AdamasV2::NativeInstanceOptimizationMode::Direct]
        forwarded = inputs[AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields]
        inputs[AdamasV2::NativeInstanceOptimizationMode::EmptySchedule].should eq(direct)
        direct_local = native_instance_function(direct, local)
        forwarded_local = native_instance_function(forwarded, local)
        direct_local.should contain("call i32 @#{leaf}(")
        forwarded_local.should_not contain("call i32 @#{leaf}(")
        forwarded_local.starts_with?(direct_local.split("  %value_3 = call i32", 2).first).should be_true
        forwarded_local.should contain("@GC_malloc(")
        forwarded_local.should contain("icmp eq ptr")
        forwarded_local.should contain("store volatile ptr")
        forwarded_local.should contain("store i32 %argument, ptr %constructor_field_")
        direct_leaf = native_instance_function(direct, leaf)
        direct_leaf.scan(/load i32, ptr %method_\d+_field_0/).size.should eq(4)
        direct_leaf.scan(/store i32 /).size.should eq(2)
        forwarded_local.scan(/load i32, ptr /).size.should eq(0)
        field_stores = forwarded_local.lines.select { |line| line.includes?("store i32 ") && line.includes?("ptr %constructor_field_") }
        field_stores.size.should eq(3)
        pointers = field_stores.map { |line| line.match(/ptr (%constructor_field_\w+)/).try(&.[1]) }
        pointers.should eq([pointers.first] * 3)
        pointers.first.should_not be_nil
        # The local return value could be correct even with stale heap writes.
        wrapped = forwarded_local.match(/(%forward_\d+) = add i32 %argument, 3/).not_nil![1]
        checked = forwarded_local.scan(/(%forward_\d+) = extractvalue \{ i32, i1 \} .*?, 0/).last[1]
        field_stores[1].should contain("store i32 #{wrapped},")
        field_stores[2].should contain("store i32 #{checked},")
        forwarded_local.should contain(" = sub i32 #{checked}, 3")
        forwarded_local.scan(/call \{ i32, i1 \} @llvm\.sadd\.with\.overflow\.i32/).size.should eq(2)
        forwarded_local.scan(/ = add i32 /).size.should eq(1)
        forwarded_local.scan(/ = sub i32 /).size.should eq(1)
        normalize_native_check_ids(native_instance_function(forwarded, leaf)).should eq(
          normalize_native_check_ids(native_instance_function(direct, leaf)))

        if mode == "debug"
          # Feed the second checked addition the stale constructor value.
          # Shared calls still use the unmodified leaf.
          transform = ->(ir : String) do
            body = native_instance_function(ir, local)
            pattern = /@llvm\.sadd\.with\.overflow\.i32\(i32 %forward_\d+, i32 3\)/
            body.scan(pattern).size.should eq(1)
            changed = body.sub(pattern, "@llvm.sadd.with.overflow.i32(i32 %argument, i32 3)")
            ir.sub(body, changed)
          end
          output = File.join(scratch, "stale-value")
          observe_native_instance_emission(fixture, output, mode, transform_ir: transform,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
          stdout = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout)
          status.success?.should be_true
          stdout.to_s.should eq("13\n10\n18\n17\n")
        end
      end
    end
  end

  it "forwards scalar calls in order across local field joins" do
    check_native_scalar_local_calls(File.join(__DIR__, "fixtures/instance-bridge-field-calls"), "13\n-4\n40\n40\n6\n42\n")
  end

  it "preserves scalar local alias identity across calls and branches" do
    check_native_scalar_local_calls(File.join(__DIR__, "fixtures/instance-bridge-field-alias"), "13\n-4\n40\n40\n6\n21\n6\n")
  end

  it "preserves independent live groups across interleaved updates and repeated invocations" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-live-groups")
    check_native_scalar_local_calls(fixture, "15\n-6\n8\n21\n8\n", 2)
    source = File.read(File.join(fixture, "main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-live-groups") do |scratch|
      # Only the final receiver changes. Both objects start with the same values.
      File.write(File.join(scratch, "main.cr"), source.sub("a.read(1)", "mirror.read(1)"))
      check_native_scalar_local_calls(scratch, "23\n12\n8\n21\n8\n", 2)
      third = source.sub("again = left", "c = ::Counter.new(value, 40)\n    last = c\n    last.shift(-7)\n    again = left")
      File.write(File.join(scratch, "main.cr"), third.sub("a.read(1)", "last.read(1)"))
      check_native_scalar_local_calls(scratch, "1\n-14\n8\n21\n8\n", 3)
    end
  end

  it "publishes all live groups before the next allocation and traps at the refused request" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-live-groups")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-live-roots") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      %w(debug release).each do |mode|
        {false, true}.each do |overlap|
          observe = ->(ir : String) do
            ir.should contain("@instance_roots = internal global [6 x ptr]")
            if overlap
              # Mutate the second slot to alias the first, leaving all SSA computations intact.
              gep = "getelementptr inbounds ptr, ptr %result_root, i64 1"
              ir.scan(gep).size.should eq(1)
              ir = ir.sub(gep, "getelementptr inbounds ptr, ptr %result_root, i64 0")
            end
            expose_native_root_slots(ir)
          end
          output = File.join(scratch, "#{mode}-#{overlap}")
          observe_native_instance_emission(fixture, output, mode, transform_ir: observe, link_object: host,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
          executable = File.join(output, "bundle", "bin", "program")
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = Process.run(executable, ["0", "6"], clear_env: true, output: stdout, error: stderr)
          if overlap
            status.exit_code?.should eq(9)
            stderr.to_s.should eq("invalid root 1 after request 3\n")
            next
          end
          status.success?.should be_true, stderr.to_s
          stdout.to_s.should eq("15\n-6\n8\n21\n8\n")
          stderr.to_s.should be_empty
          {3 => "", 5 => "15\n"}.each do |request, prefix|
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [request.to_s, "6"], output: stdout, error: stderr)
            status.exit_signal?.should eq(Signal::TRAP)
            stdout.to_s.should eq(prefix)
            stderr.to_s.should eq("refusing heap request #{request}\n")
          end
        end
      end
    end
  end

  it "refuses invalid local aliases before publishing the product" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-field-alias/main.cr"))
    alias_error = "bind a fresh local to an already constructed local or alias"
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-alias-refusal") do |scratch|
      {
        "self"             => {template.sub("first = obj", "first = self"), alias_error},
        "parameter"        => {template.sub("first = obj", "first = value"), alias_error},
        "rebind"           => {template.sub("second = first", "first = obj\n    second = first"), alias_error},
        "parameter-rebind" => {template.sub("first = obj", "value = obj"), alias_error},
        "original-rebind"  => {template.sub("second = first", "obj = first\n    second = first"), alias_error},
        "early-use"        => {template.sub("second = first", "second.step(1)\n    second = first"), "call the scalar method on the exact constructed local"},
        "new-rebind"       => {template.sub("second = first", "first = ::Counter.new(value, 40)\n    second = first"), alias_error},
        "other-owner"      => {template.sub("first = obj", "first = ::Other.new(value, 40)"), "requires an exact constructor of a known class"},
        "unknown"          => {template.sub("first = obj", "first = missing"), alias_error},
        "scalar-call"      => {template.sub("first = obj", "first = obj.step(2)"), "a method that returns a new object of its own class"},
        "field-store"      => {template.sub("first = obj", "@value = obj"), alias_error},
        "terminal"         => {template.sub("third.read(1)", "last = third"), "end the local allocation method with a scalar call"},
      }.each do |label, pair|
        project = File.join(scratch, label)
        Dir.mkdir(project)
        root = File.join(project, "main.cr")
        File.write(root, pair[0])
        output = File.join(scratch, "#{label}-out")
        result = native_instance_product_compiler(project).compile(
          root_path: root, output_directory: output, target: NATIVE_INSTANCE_PRODUCT_TARGET, mode: "debug",
        )
        result.compiled?.should be_false, label
        result.native_result.not_nil!.diagnostic.not_nil!.message.should contain(pair[1]), label
        File.exists?(output).should be_false
      end
    end
  end

  it "refuses an unproven intermediate local call before publishing the product" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-field-calls/main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-call-refusal") do |scratch|
      {
        "receiver" => {"self.step(-2)", "exact constructed local"},
        "argument" => {"obj.step(missing)", "a decimal Int32 literal, an Int32 parameter, or one +, &+ or &- of them"},
        "target"   => {"obj.unknown(-2)", "exact scalar method of the object's class"},
        "reentry"  => {"obj.local(-2)", "cannot reenter its allocating method"},
        "rebind"   => {"obj = ::Counter.new(value, 42)", "bind a fresh local to an already constructed local or alias"},
      }.each do |label, pair|
        project = File.join(scratch, label)
        Dir.mkdir(project)
        root = File.join(project, "main.cr")
        File.write(root, template.sub("obj.step(-2)", pair[0]))
        output = File.join(scratch, "#{label}-out")
        result = native_instance_product_compiler(project).compile(
          root_path: root, output_directory: output, target: NATIVE_INSTANCE_PRODUCT_TARGET, mode: "debug",
        )
        result.compiled?.should be_false, label
        result.native_result.not_nil!.diagnostic.not_nil!.message.should contain(pair[1])
        File.exists?(output).should be_false
      end
    end
  end

  it "preserves checked overflow in a discarded intervening call" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-field-calls")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-calls-overflow") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = File.read(File.join(fixture, "main.cr")).split("owner = Counter.new", 2).first
      File.write(File.join(project, "main.cr"), source + "owner = Counter.new(0, 40)\nputs(owner.local(2147483647))\n")
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      oracle[:stderr].should contain("OverflowError")

      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields,
         AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(project, output, mode,
            report_enabled: true, instance_optimization: optimization)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_symbol(plan.method_irs.find!(&.method.name.==("local")))
          body = native_instance_function(observed.assembler_input.not_nil!, local)
          body.scan(/call \{ i32, i1 \} @llvm\.sadd\.with\.overflow\.i32/).size.should eq(
            optimization.field_forwarding_enabled? ? 3 : 0)
          stdout = IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"), output: stdout)
          status.exit_signal?.should eq(Signal::TRAP)
          stdout.to_s.should be_empty
        end
      end
    end
  end

  it "forwards the local field instead of calling the scalar leaf" do
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(NATIVE_INSTANCE_STACK_TRIAL)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("14\n18\n12\n38\n24\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-local-forward") do |scratch|
      symbols = nil.as(Tuple(String, String)?)
      {"debug", "release"}.each do |mode|
        inputs = {} of AdamasV2::NativeInstanceOptimizationMode => String
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(NATIVE_INSTANCE_STACK_TRIAL, output, mode,
            report_enabled: true, instance_optimization: optimization)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_symbol(plan.method_irs.find!(&.method.name.==("local")))
          leaf = plan.method_symbol(plan.method_irs.find!(&.method.name.==("bump")))
          symbols = {local, leaf}
          ir = observed.assembler_input.not_nil!
          inputs[optimization] = ir
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(oracle[:exit_code])
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should eq("")
        end
        local, leaf = symbols.not_nil!
        direct = inputs[AdamasV2::NativeInstanceOptimizationMode::Direct]
        forwarded = inputs[AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields]
        inputs[AdamasV2::NativeInstanceOptimizationMode::EmptySchedule].should eq(direct)
        direct_body = native_instance_function(direct, local)
        forwarded_body = native_instance_function(forwarded, local)
        direct_body.includes?("call i32 @#{leaf}(").should be_true
        forwarded_body.includes?("call i32 @#{leaf}(").should be_false
        forwarded_body.includes?("@llvm.sadd.with.overflow.i32").should be_true
        prefix = direct_body.split("  %value_3 = call i32", 2).first
        prefix.should_not eq(direct_body)
        forwarded_body.starts_with?(prefix).should be_true
        prefix.includes?("@GC_malloc(").should be_true
        prefix.includes?("store volatile ptr").should be_true
        prefix.includes?("store i32 %argument, ptr %constructor_field_").should be_true
        normalize_native_check_ids(native_instance_function(forwarded, leaf)).should eq(
          normalize_native_check_ids(native_instance_function(direct, leaf)))
        normalize_native_check_ids(forwarded.sub(forwarded_body, "<local>")).should eq(
          normalize_native_check_ids(direct.sub(direct_body, "<local>")))

        if mode == "debug"
          {AdamasV2::NativeInstanceOptimizationMode::Direct             => "101\n101\n12\n38\n24\n",
           AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields => oracle[:stdout]}.each do |optimization, expected|
            transform = ->(ir : String) { poison_native_local_field(ir, local) }
            output = File.join(scratch, "poison-#{optimization}")
            observe_native_instance_emission(NATIVE_INSTANCE_STACK_TRIAL, output, mode,
              transform_ir: transform, instance_optimization: optimization)
            stdout = IO::Memory.new
            status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout)
            status.success?.should be_true
            stdout.to_s.should eq(expected)
          end
        end
      end
    end
  end

  it "preserves wrapping arithmetic and checked overflow when forwarding local fields" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-local-forward-arithmetic") do |scratch|
      {
        "wrapping-add" => {"&+", 2147483647, "add i32", "-2147483646\n"},
        "wrapping-sub" => {"&-", -2147483648, "sub i32", "2147483645\n"},
        "checked"      => {"+", 2147483647, "@llvm.sadd.with.overflow.i32", nil},
      }.each do |name, (operator, initial, instruction, expected)|
        project = File.join(scratch, name)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), <<-CRYSTAL)
          class Counter
            def initialize(@value : ::Int32)
            end

            def local(value : ::Int32) : ::Int32
              result = ::Counter.new(value)
              result.bump(3)
            end

            def bump(delta : ::Int32) : ::Int32
              @value #{operator} delta
            end
          end

          owner = Counter.new(0)
          puts(owner.local(#{initial}))
          CRYSTAL
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        if expected
          oracle[:success].should be_true, oracle[:stderr]
          oracle[:stdout].should eq(expected)
        else
          oracle[:success].should be_false
          oracle[:stderr].should contain("OverflowError")
        end
        {"debug", "release"}.each do |mode|
          output = File.join(scratch, "#{name}-#{mode}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_symbol(plan.method_irs.find!(&.method.name.==("local")))
          leaf = plan.method_symbol(plan.method_irs.find!(&.method.name.==("bump")))
          body = native_instance_function(observed.assembler_input.not_nil!, local)
          body.includes?(instruction).should be_true
          body.includes?("call i32 @#{leaf}(").should be_false
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          executable = File.join(output, "bundle", "bin", "program")
          status = if expected
                     Process.run(executable, output: stdout, error: stderr)
                   else
                     AdamasV2::SpecSupport::NativeCrashReport.run(executable, output: stdout, error: stderr)
                   end
          if expected
            status.success?.should be_true
            stdout.to_s.should eq(expected)
            stderr.to_s.should eq("")
          else
            status.success?.should be_false
            status.exit_signal?.should eq(Signal::TRAP)
            stdout.to_s.should eq("")
          end
        end
      end
    end
  end
  it "preserves the source diagnostic when observation stops before native compilation" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-early-refusal") do |scratch|
      File.write(File.join(scratch, "main.cr"), "def (\n")
      output = File.join(scratch, "output")
      error = expect_raises(Exception, /ProductCompiler declined emission observation/) do
        observe_native_instance_emission(scratch, output)
      end
      error.message.not_nil!.should match(/Parse\/ParseFailure: \S+/)
      File.exists?(output).should be_false
    end
  end

  it "forwards reference field snapshots across stores without changing writes, allocations or roots" do
    fixture = File.realpath(File.join(__DIR__, "fixtures/instance-bridge-field-flow"))
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("91\n17\n12\n38\n12\n17\n13\n39\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-snapshots") do |scratch|
      %w(debug release).each do |mode|
        original = nil
        AdamasV2::NativeInstanceOptimizationMode.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true,
            instance_optimization: optimization)
          native_reference_program_output(output).should eq(oracle[:stdout])
          ir = observed.assembler_input.not_nil!
          plan = observed.report.not_nil!.instance_plan
          getter = plan.method_symbol(plan.method_irs.find!(&.method.name.==("item")))
          writer = plan.method_symbol(plan.method_irs.find!(&.method.name.==("replace")))
          ir.scan(/call i32 @#{writer}\(/).size.should eq(2)
          native_instance_function(ir, writer).should contain("store ptr %argument, ptr")
          ir.scan(/call ptr @GC_malloc\(/).size.should eq(5)
          ir.should contain("@instance_roots = internal global [5 x ptr]")
          ir.scan(/call void @GC_add_roots\(/).size.should eq(1)

          schedule = AdamasV2::NativeInstanceOptimizationSchedule
          forwards = schedule.reference_forwards(plan, optimization)
          getters = plan.program.invocations.select(&.method_ir.method.name.==("item"))
          if optimization.field_forwarding_enabled?
            getters.map { |call| forwards[call] }.should eq([0, 1, 0, 0].map { |id| AdamasV2::ProjectNativeInstanceRootRef.new(id) })
            schedule.reference_forwards(plan, optimization, max_transfers: 0).should be_empty
            limited = schedule.reference_forwards(plan, optimization, max_transfers: 1)
            limited.keys.should eq([getters[0], getters[2]])
            ir.scan(/call ptr @#{getter}\(/).size.should eq(0)
            # The temporary in first.local occupies slot 1 before the second
            # payload is constructed. Logical object 1 therefore lives in slot 2.
            getters.zip([0, 2, 0, 0]).each do |call, slot|
              ir.lines.should contain("  %value_#{call.result_id} = load volatile ptr, ptr %root_slot_#{slot}")
            end
          else
            forwards.should be_empty
            ir.scan(/call ptr @#{getter}\(/).size.should eq(4)
            original ||= ir
            ir.should eq(original)
          end
        end
      end
    end
  end

  it "follows a holder reached through another reference field and charges both reads" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-field-flow/main.cr"))
    envelope = <<-CRYSTAL
      class Envelope
        def initialize(@owner : ::Holder)
        end

        def holder(unused : ::Int32) : ::Holder
          @owner
        end
      end

      CRYSTAL
    source = source.sub("first = Payload", envelope + "\nfirst = Payload")
    source = source.sub("copy = left", "envelope = Envelope.new(left)\ncopy = envelope.holder(0)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-chain") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("91\n17\n12\n38\n12\n17\n13\n39\n")
      optimization = AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields
      output = File.join(scratch, "output")
      observed = observe_native_instance_emission(project, output, "release", report_enabled: true,
        instance_optimization: optimization)
      native_reference_program_output(output).should eq(oracle[:stdout])
      plan = observed.report.not_nil!.instance_plan
      reads = plan.program.invocations.select(&.method_ir.method.result_type.kind.reference?)
      schedule = AdamasV2::NativeInstanceOptimizationSchedule
      complete = schedule.reference_forwards(plan, optimization)
      reads.map { |read| complete[read] }.should eq([2, 0, 1, 0, 0].map { |id| AdamasV2::ProjectNativeInstanceRootRef.new(id) })
      limited = schedule.reference_forwards(plan, optimization, max_transfers: 1)
      limited.keys.should eq([reads[0], reads[3]])
      # The store through copy depends on the outer getter, even though the
      # following read uses the original name of the holder.
      schedule.reference_forwards(plan, optimization, max_transfers: 2).has_key?(reads[2]).should be_false
      # Both the receiver and the restored value depend on the same outer
      # getter. Count the shared invocation only once, even at the limit.
      flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(plan.program)
      final = reads.last
      flow.origin_of_result(final, max_transfers: 3).unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::BudgetExhausted)
      exact = flow.origin_of_result(final, max_transfers: 4)
      exact.allocation.try(&.logical_object_id).should eq(0)
      restore = plan.program.invocations.select(&.method_ir.method.name.==("replace")).last
      exact.transfers.map(&.result_id).should eq([final, reads[0], restore, reads[1]].map(&.result_id))
      flow.origin_of_result(final, max_transfers: 64).should eq(exact)
      ir = observed.assembler_input.not_nil!
      reads.each do |read|
        ir.should_not contain("call ptr @#{plan.method_symbol(read.method_ir)}(")
      end
    end
  end

  it "forwards a factory result stored through an alias after a scalar method allocation" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-field-flow/main.cr"))
    fresh = <<-CRYSTAL
        def fresh(value : ::Int32) : ::Payload
          result = ::Payload.new(value)
          result
        end
      CRYSTAL
    source = source.sub("  def local", fresh + "\n\n  def local")
    source = source.sub("second = Payload.new(37)", "second = first.fresh(37)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-factory-alias") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("91\n17\n12\n38\n12\n17\n13\n39\n")
      output = File.join(scratch, "output")
      observed = observe_native_instance_emission(project, output, "release", report_enabled: true,
        instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
      native_reference_program_output(output).should eq(oracle[:stdout])
      plan = observed.report.not_nil!.instance_plan
      reads = plan.program.invocations.select(&.method_ir.method.name.==("item"))
      flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(plan.program)
      origin = flow.origin_of_result(reads[1], max_transfers: plan.program.invocations.size)
      origin.allocation.should eq(plan.program.returned_allocations.first)
      getter = plan.method_symbol(reads.first.method_ir)
      ir = observed.assembler_input.not_nil!
      ir.scan(/call ptr @#{getter}\(/).size.should eq(0)
      # Slot 1 belongs to the allocation inside first.local.
      reads.zip([0, 2, 0, 0]).each do |call, slot|
        ir.lines.should contain("  %value_#{call.result_id} = load volatile ptr, ptr %root_slot_#{slot}")
      end
    end
  end

  it "forwards getters of distinct factory results while retaining their roots and snapshots" do
    # Reuse the two factory calls and both stores, without the joined worker.
    fixture = File.join(__DIR__, "fixtures/instance-bridge-invocation-identity/main.cr")
    source = File.read(fixture).split("result = 0", 2).first + <<-CRYSTAL
      current = holder.item(0)
      puts(holder.replace(saved, 0))
      restored = holder.item(0)
      puts(got.bump(1))
      puts(current.bump(1))
      puts(restored.bump(2))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-factory-field-forward") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("17\n17\n17\n72\n12\n73\n")
      %w(debug release).each do |mode|
        original = nil
        AdamasV2::NativeInstanceOptimizationMode.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: optimization)
          native_reference_program_output(output).should eq(oracle[:stdout])
          ir = observed.assembler_input.not_nil!
          plan = observed.report.not_nil!.instance_plan
          reads = plan.program.invocations.select(&.method_ir.method.name.==("item"))
          getter = plan.method_symbol(reads.first.method_ir)
          schedule = AdamasV2::NativeInstanceOptimizationSchedule
          forwards = schedule.reference_forwards(plan, optimization)
          unless optimization.field_forwarding_enabled?
            forwards.should be_empty
            ir.scan(/call ptr @#{getter}\(/).size.should eq(3)
            original ||= ir
            ir.should eq(original)
            next
          end

          ir.scan(/call ptr @#{getter}\(/).size.should eq(0)
          first, second = plan.program.returned_allocations
          first.operation.same?(second.operation).should be_true
          [first, second].map(&.logical_object_id).should eq([2, 3])
          [first, second].map { |obj| plan.invocation_root_slot(obj.invocation.result_id) }.should eq([1, 2])
          forwards.keys.should eq(reads)
          expected_refs = [second, first, second].map { |obj| AdamasV2::ProjectNativeInstanceResultRef.new(obj.invocation.result_id) }
          reads.map { |read| forwards[read] }.should eq(expected_refs)
          # A read after a store costs three transfers including the factory.
          # Restoring the saved result adds the forwarding call, store and read.
          schedule.reference_forwards(plan, optimization, max_transfers: 2).should be_empty
          schedule.reference_forwards(plan, optimization, max_transfers: 3).keys.should eq(reads.first(2))
          schedule.reference_forwards(plan, optimization, max_transfers: 5).keys.should eq(reads.first(2))
          schedule.reference_forwards(plan, optimization, max_transfers: 6).should eq(forwards)

          # Here pick returns self, unlike pick in the chained receiver fixture.
          # Keep every factory call, root spill/reload, store and failure edge.
          expected = original.not_nil!
          reads.zip([2, 1, 2]).each do |read, slot|
            id = read.result_id
            pair = "  %receiver_#{id} = load volatile ptr, ptr %root_slot_3\n" +
                   "  %value_#{id} = call ptr @#{getter}(ptr %receiver_#{id}, i32 0)\n"
            expected = expected.sub(pair, "  %value_#{id} = load volatile ptr, ptr %root_slot_#{slot}\n")
          end
          ir.should eq(expected_projected_calls(expected, plan, {"pick" => :self}))
        end
      end
    end
  end

  it "invalidates only the possibly mutated holder after a recursive field store" do
    source = File.read(File.join(NATIVE_INSTANCE_RECURSIVE_FIXTURE, "main.cr"))
    source = source.sub("puts(holder.left", "peer = RecursionHolder.new(initial)\nbefore = holder.item(0)\nputs(holder.left")
    source += "\nuntouched = peer.item(0)\nputs(untouched.bump(2))\nputs(before.bump(3))\n"
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-invalidation") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("37\n72\n5\n6\n")
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
        native_reference_program_output(output).should eq(oracle[:stdout])
        plan = observed.report.not_nil!.instance_plan
        getter = plan.method_symbol(plan.method_irs.find!(&.method.name.==("item")))
        reads = plan.program.invocations.select(&.method_ir.method.name.==("item"))
        ir = observed.assembler_input.not_nil!
        ir.scan(/call ptr @#{getter}\(/).size.should eq(1)
        ir.should contain("%value_#{reads[1].result_id} = call ptr @#{getter}(")
        [reads[0], reads[2]].each do |call|
          ir.lines.should contain("  %value_#{call.result_id} = load volatile ptr, ptr %root_slot_0")
        end
      end
    end
  end

  it "invalidates all possible holders on a write through an unresolved receiver" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-field-flow/main.cr"))
    route = <<-CRYSTAL
      class Route
        def initialize(@owner : ::Holder)
        end

        def redirect(owner : ::Holder, depth : ::Int32) : ::Int32
          @owner = owner
          if depth > 0
            self.redirect(owner, depth &- 1)
          else
            23
          end
        end

        def holder(unused : ::Int32) : ::Holder
          @owner
        end
      end
      CRYSTAL
    source = source.split("copy = left").first.sub("first = Payload", route + "\n\nfirst = Payload")
    source += <<-CRYSTAL
      route = Route.new(right)
      puts(route.redirect(left, 0))
      unknown = route.holder(0)
      puts(unknown.replace(second, 0))
      a = left.item(0)
      b = right.item(0)
      puts(a.bump(1))
      puts(b.bump(1))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-field-unresolved-receiver") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("91\n23\n17\n38\n12\n")
      output = File.join(scratch, "output")
      optimization = AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields
      observed = observe_native_instance_emission(project, output, "release", report_enabled: true,
        instance_optimization: optimization)
      native_reference_program_output(output).should eq(oracle[:stdout])
      plan = observed.report.not_nil!.instance_plan
      AdamasV2::NativeInstanceOptimizationSchedule.reference_forwards(plan, optimization).should be_empty
      ir = observed.assembler_input.not_nil!
      getter = plan.method_symbol(plan.method_irs.find!(&.method.name.==("item")))
      ir.scan(/call ptr @#{getter}\(/).size.should eq(2)
    end
  end

  it "runs recursive reference calls and distinguishes a direct store from the recursive edge" do
    fixture = NATIVE_INSTANCE_RECURSIVE_FIXTURE
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-recursive-retention") do |scratch|
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("37\n72\n")

      baseline = observe_native_instance_emission(fixture, File.join(scratch, "baseline"))
      baseline.report.should be_nil
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true)
        native_reference_program_output(output).should eq(oracle[:stdout])
        observed.assembler_input.should eq(baseline.assembler_input)
        report = observed.report.not_nil!
        report.receivers.last.origin.unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::UnresolvedReference)

        methods = report.program.method_irs
        left = methods.find!(&.method.name.==("left"))
        right = methods.find!(&.method.name.==("right"))
        new_methods = [left, right]
        edges = new_methods.map { |ir| ir.reference_tail.not_nil!.call.not_nil!.source.source_ref }
        facts = report.method_retentions.to_h { |fact| {fact.scope.source_ref, fact} }
        left_fact = facts[left.method.declaration.source_ref]
        right_fact = facts[right.method.declaration.source_ref]
        left_fact.retention_state.unknown?.should be_true
        left_fact.retention_unknown_reason.try(&.recursive_edge?).should be_true
        left_fact.no_escape_unknown_reason.try(&.recursive_edge?).should be_true
        left_fact.witness.should be_nil
        right_fact.retention_state.known_present?.should be_true
        right_fact.retention_unknown_reason.should be_nil
        right_fact.no_escape_unknown_reason.try(&.reference_retained?).should be_true
        store = right.reference_tail.not_nil!.store.not_nil!
        right_fact.witness.should eq(store)
        snapshot = report.source_snapshot
        snapshot.resolve(store.source).kind.assign?.should be_true
        snapshot.resolve(store.field.declaration).name.should eq("item")

        new_methods.reverse_each do |ir|
          scope = ir.method.declaration.source_ref
          original = facts[scope]
          reversed = AdamasV2::ProjectNativeInstanceRetentionAnalysis.query(report.program, ir, max_methods: 2)
          reversed.retention_state.should eq(original.retention_state)
          reversed.no_escape.unknown?.should be_true
          reversed.witness.should eq(original.witness)
          reversed.coverage_complete.should be_true
          reversed.dependencies.map(&.source_ref).should eq(original.dependencies.map(&.source_ref))
          reversed.dependencies.map(&.source_ref).should contain(store.source.source_ref)
          reversed.unresolved_cycle_edges.map(&.source_ref).should eq(edges)
          original.unresolved_cycle_edges.map(&.source_ref).should eq(edges)
          taint = report.method_taints.find! { |summary| summary.scope.source_ref == scope }
          taint.coverage_gap.try(&.uncovered_operation?).should be_true
          taint.field_read_state.unknown?.should be_true
        end

        zero = AdamasV2::ProjectNativeInstanceRetentionAnalysis.query(report.program, right, max_methods: 0)
        zero.retention_state.unknown?.should be_true
        zero.retention_unknown_reason.try(&.budget_exhausted?).should be_true
        zero.no_escape.unknown?.should be_true
        one = AdamasV2::ProjectNativeInstanceRetentionAnalysis.query(report.program, right, max_methods: 1)
        one.retention_state.known_present?.should be_true
        one.witness.should eq(store)
        one.no_escape.unknown?.should be_true
        one.coverage_complete.should be_false
        one.unresolved_cycle_edges.should be_empty
        if mode == "debug"
          expect_raises(ArgumentError, "reference tail call differs from exact source target or pinned arithmetic") do
            left.with_forged_reference_tail_for_spec
          end
          expect_raises(ArgumentError, "reference tail omits its source field store") do
            right.with_forged_reference_tail_for_spec(omit_store: true)
          end
        end
      end
    end
  end

  it "requires complete acyclic coverage to prove that the reference is not retained" do
    source = File.read(File.join(NATIVE_INSTANCE_RECURSIVE_FIXTURE, "main.cr"))
    no_store = source.sub("    @item = item\n", "")
    last_call = /    if depth > 0\n      self\.left[^\n]*\n    else\n      37\n    end/
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-retention-controls") do |scratch|
      {
        cycle:         {no_store, "37\n4\n"},
        acyclic:       {no_store.sub(last_call, "    37"), "37\n4\n"},
        acyclic_store: {source.sub(last_call, "    37"), "37\n72\n"},
        negative:      {source.sub("holder.left(retained, 3)", "holder.right(retained, -1)"), "37\n72\n"},
      }.each do |kind, (program_source, expected_stdout)|
        project = File.join(scratch, kind.to_s)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), program_source)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected_stdout)
        output = File.join(scratch, "#{kind}-output")
        observed = observe_native_instance_emission(project, output, report_enabled: true)
        native_reference_program_output(output).should eq(oracle[:stdout])
        report = observed.report.not_nil!
        methods = report.program.method_irs
        left = methods.find!(&.method.name.==("left"))
        right = methods.find!(&.method.name.==("right"))
        report.method_retentions.map(&.scope.source_ref).to_set.should eq(Set{left.method.declaration.source_ref, right.method.declaration.source_ref})
        if kind == :acyclic
          report.receivers.last.receiver_object_id.should eq(0)
          report.method_retentions.each do |fact|
            fact.coverage_complete.should be_true
            fact.retention_state.known_absent?.should be_true
            fact.no_escape.no_escape?.should be_true
            fact.unresolved_cycle_edges.should be_empty
          end
          short = AdamasV2::ProjectNativeInstanceRetentionAnalysis.query(report.program, left, max_methods: 1)
          short.coverage_complete.should be_false
          short.retention_unknown_reason.try(&.budget_exhausted?).should be_true
          short.no_escape.unknown?.should be_true
        elsif kind == :acyclic_store
          right_store = right.reference_tail.not_nil!.store.not_nil!
          report.method_retentions.each do |fact|
            fact.coverage_complete.should be_true
            fact.retention_state.known_present?.should be_true
            fact.witness.should eq(right_store)
            fact.no_escape.unknown?.should be_true
            fact.unresolved_cycle_edges.should be_empty
          end
        elsif kind == :cycle
          report.receivers.last.receiver_object_id.should eq(0)
          report.method_retentions.each do |fact|
            fact.coverage_complete.should be_true
            fact.retention_state.unknown?.should be_true
            fact.retention_unknown_reason.try(&.recursive_edge?).should be_true
            fact.no_escape.unknown?.should be_true
            fact.unresolved_cycle_edges.size.should eq(2)
          end
        end
      end
    end
  end

  it "refuses a recursive counter update outside the sealed body shape" do
    source = File.read(File.join(NATIVE_INSTANCE_RECURSIVE_FIXTURE, "main.cr"))
    {
      {"increment", "depth &- 1", "depth &+ 1"},
      {"guard-threshold", "    @item = item\n    if depth > 0", "    @item = item\n    if depth > 1"},
      {"decrement-amount", "self.left(item, depth &- 1)", "self.left(item, depth &- 2)"},
      {"forwarded-reference", "self.left(item, depth &- 1)", "self.left(@item, depth &- 1)"},
      {"self-store", "    @item = item\n", "    @item = @item\n"},
    }.each do |label, original, replacement|
      mutated_source = source.sub(original, replacement)
      mutated_source.should_not eq(source), "#{label} substitution did not match the fixture"

      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-retention-refusal-#{label}") do |scratch|
        entry = File.join(scratch, "main.cr")
        File.write(entry, mutated_source)
        output = File.join(scratch, "output")
        result = native_instance_product_compiler(scratch).compile(
          root_path: entry,
          output_directory: output,
          target: NATIVE_INSTANCE_PRODUCT_TARGET,
          mode: "debug",
        )
        result.compiled?.should be_false, label
        diagnostic = result.native_result.not_nil!.diagnostic.not_nil!
        diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), label
        diagnostic.message.should contain("reference-tail body requires an optional exact field store and a literal or guarded same-receiver tail call"), label
        File.exists?(output).should be_false, label
      end
    end
  end

  it "distinguishes local and returned method allocations without changing emitted code" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-escape") do |scratch|
      source_root = File.join(scratch, "project")
      Dir.mkdir(source_root)
      previous_scope : AdamasV2::ProjectHirNodeHandle? = nil
      {
        local:    {"::Int32", "fresh.bump(1)", "puts(owner.build(11))\nputs(owner.build(37))"},
        returned: {"::Counter", "fresh", "first = owner.build(11)\nsecond = owner.build(37)\nputs(first.bump(1))\nputs(second.bump(1))"},
      }.each do |kind, (return_type, expression, main)|
        File.write(File.join(source_root, "main.cr"), <<-CRYSTAL)
          class Counter
            def initialize(@value : ::Int32)
            end

            def build(value : ::Int32) : #{return_type}
              fresh = ::Counter.new(value)
              #{expression}
            end

            def bump(delta : ::Int32) : ::Int32
              @value + delta
            end
          end

          owner = Counter.new(7)
          #{main}
          CRYSTAL
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq("12\n38\n")

        {"debug", "release"}.each do |mode|
          output = File.join(scratch, "#{kind}-#{mode}")
          observation = observe_native_instance_emission(source_root, output, mode: mode, report_enabled: true)
          report = observation.report.not_nil!
          check_native_method_field_effects(report, local: kind == :local)
          report.method_placements.size.should eq(1)
          assessment = report.method_placements.first
          fact = assessment.escape
          expected_escape = kind == :local ? AdamasV2::ProjectNativeInstanceEscape::NoEscape : AdamasV2::ProjectNativeInstanceEscape::EscapesToCaller
          fact.escape.should eq(expected_escape), "escape of #{kind} allocation in #{mode}"
          fact.unknown_reason.should be_nil
          snapshot = report.source_snapshot
          if kind == :returned
            old_scope = previous_scope.not_nil!
            expect_raises(ArgumentError, "HIR node handle belongs to another snapshot") { snapshot.resolve(old_scope) }
          end
          snapshot.resolve(fact.scope).name.should eq("build")
          snapshot.resolve(fact.allocation.not_nil!).name.should eq("new")
          fact.evidence.first.should eq(fact.allocation)
          fact.evidence[1].should eq(assessment.field_effects.field_initialization.not_nil!.source)
          report.escape_by_allocation.should eq({0 => :unknown})
          ir = observation.assembler_input.not_nil!
          ir.should contain("@instance_roots = internal global [3 x ptr] zeroinitializer")

          check_native_method_allocation_order(ir, local: kind == :local)
          if kind == :local
            fact.dependencies.map { |source| snapshot.resolve(source).name }.should eq(["bump"])
            fact.evidence[2..].map { |source| snapshot.resolve(source).name }.should eq(["bump", "@value", "+", nil, "bump"])
            ir.should contain("call i32 @instance_method_0(ptr %receiver_0, i32 11, ptr %root_slot_1)")
            ir.should contain("call i32 @instance_method_0(ptr %receiver_1, i32 37, ptr %root_slot_2)")
          else
            fact.dependencies.should be_empty
            fact.evidence[2..].map { |source| snapshot.resolve(source).name }.should eq(["fresh"])
          end

          if mode == "debug"
            plan = report.instance_plan
            assessment.field_effects.field_initialization_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)
            assessment.layout.target_key_sha256.should eq(plan.runtime_facts.target_key_sha256)
            assessment.layout.field_carriers.should eq([AdamasV2::NativeInstanceFieldCarrier::Int32])
            assessment.observability_blocker.should be_nil
            remaining = NATIVE_INSTANCE_PENDING_STACK_GAPS
            uncovered_observability = remaining | AdamasV2::ProjectNativeInstanceStackProofGap::Observability
            if kind == :local
              previous_scope = assessment.escape.scope
              assessment.stack_proof_gaps.should eq(remaining)
              short_escape = AdamasV2::ProjectNativeInstancePlacementAnalysis.query(plan, max_escape_operations: 3, max_field_operations: 7).first
              short_escape.stack_proof_gaps.should eq(uncovered_observability | AdamasV2::ProjectNativeInstanceStackProofGap::Escape)
              short_escape.escape.unknown_reason.should eq(AdamasV2::ProjectNativeInstanceEscapeUnknown::BudgetExhausted)
              short_escape.field_effects.coverage_gap.should be_nil
              short_escape.root_projection.should be_nil
              short_fields = AdamasV2::ProjectNativeInstancePlacementAnalysis.query(plan, max_escape_operations: 7, max_field_operations: 3).first
              short_fields.stack_proof_gaps.should eq(uncovered_observability | AdamasV2::ProjectNativeInstanceStackProofGap::FieldEffects)
              short_fields.escape.should eq(fact)
              short_fields.field_effects.coverage_gap.should eq(AdamasV2::ProjectNativeInstanceTaintGap::BudgetExhausted)
              short_fields.root_projection.should be_nil
            else
              assessment.stack_proof_gaps.should eq(uncovered_observability | AdamasV2::ProjectNativeInstanceStackProofGap::Escape)
              assessment.root_projection.should be_nil
            end
            plain = observe_native_instance_emission(source_root, File.join(scratch, "#{kind}-plain"))
            plain.report.should be_nil
            plain.assembler_input.should eq(ir)

            method = report.program.invocations.first.method_ir
            expect_raises(ArgumentError, "field initialization must write the exact sealed initializer field to the allocated receiver using the source argument") do
              method.with_forged_constructor_argument_for_spec
            end
            if kind == :local
              expect_raises(ArgumentError, "local allocation call must use the exact constructed receiver") do
                method.with_forged_local_receiver_for_spec
              end
            end
            budget = kind == :local ? 7 : 3
            short = AdamasV2::ProjectNativeInstanceEscapeAnalysis.query(method, max_operations: budget - 1)
            short.escape.should eq(AdamasV2::ProjectNativeInstanceEscape::Unknown)
            short.unknown_reason.should eq(AdamasV2::ProjectNativeInstanceEscapeUnknown::BudgetExhausted)
            short.evidence.should eq(fact.evidence.first(budget - 1))
            short.dependencies.should eq(fact.dependencies)
            AdamasV2::ProjectNativeInstanceEscapeAnalysis.query(method, max_operations: budget).should eq(fact)
          end

          stdout = IO::Memory.new
          stderr = IO::Memory.new
          executable = File.join(output, "bundle", "bin", "program")
          status = Process.run(executable, clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(oracle[:exit_code]), "#{kind} #{mode} #{status}: #{stderr}"
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should be_empty
        end
      end
    end
  end

  it "refuses emission plans with incompatible runtime allocation effects" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-allocation-contract") do |scratch|
      observation = observe_native_instance_emission(NATIVE_INSTANCE_STACK_TRIAL, File.join(scratch, "output"), report_enabled: true)
      report = observation.report.not_nil!
      plan = report.instance_plan
      candidate = report.method_placements.find!(&.escape.escape.no_escape?)
      candidate.root_projection.not_nil!.plan.same?(plan).should be_true
      candidate.stack_proof_gaps.should eq(NATIVE_INSTANCE_PENDING_STACK_GAPS)

      effects = plan.runtime_facts.allocation_effects
      last_use = AdamasV2::NativeInstanceRuntimeFacts.load(last_use_test_manifest(scratch))
      {
        last_use.allocation_effects,
        effects & ~AdamasV2::NativeInstanceAllocationEffect::ProcessRootLifetime,
        effects & ~AdamasV2::NativeInstanceAllocationEffect::NullTrapBeforeInitialization,
        effects & ~AdamasV2::NativeInstanceAllocationEffect::MayCollect,
        effects | ~AdamasV2::NativeInstanceAllocationEffect::All,
      }.each do |replacement|
        incompatible = plan.runtime_facts.with_allocation_effects_for_spec(replacement)
        error = expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError, "instance emission requires process roots") do
          AdamasV2::ProjectNativeInstanceEmissionPlan.build(plan.program, incompatible)
        end
        error.code.should eq("UnsupportedAllocationEffects"), "replacement effects #{replacement.value}"
      end

      expect_raises(AdamasV2::ProjectNativeInstanceEmissionPlanError, /selected slot lifetime/) do
        AdamasV2::ProjectNativeInstanceEmissionPlan.build(plan.program, last_use.with_allocation_effects_for_spec(effects))
      end
      last_use_plan = AdamasV2::ProjectNativeInstanceEmissionPlan.build(plan.program, last_use)
      placements = AdamasV2::ProjectNativeInstancePlacementAnalysis.query(last_use_plan, max_escape_operations: nil, max_field_operations: nil)
      placements.find!(&.escape.escape.no_escape?).stack_proof_gaps.should eq(NATIVE_INSTANCE_PENDING_STACK_GAPS)
    end
  end

  it "leaves observability open when construction can have an implicit observer" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-observer") do |scratch|
      source = <<-CRYSTAL
        class Counter
          def initialize(@value : ::Int32)
          end

          def build(value : ::Int32) : ::Int32
            fresh = ::Counter.new(value)
            fresh.bump(1)
          end

          def bump(delta : ::Int32) : ::Int32
            @value + delta
          end
        end

        owner = Counter.new(7)
        puts(owner.build(11))
        CRYSTAL
      finalizer = "  def finalize : ::Int32\n    0\n  end\n"
      finalizer_class = ->(name : String) { "class #{name}\n  def initialize(@value : ::Int32)\n  end\n#{finalizer}end\n" }
      {
        "Counter"  => source.sub("end\n\nowner", "#{finalizer}end\n\nowner"),
        "Observer" => finalizer_class.call("Observer") + source.sub("owner = Counter.new", "observer = Observer.new(1)\nowner = Counter.new"),
      }.each do |owner, candidate|
        project = File.join(scratch, owner)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), candidate)
        observation = observe_native_instance_emission(project, File.join(scratch, "#{owner}-output"), report_enabled: true)
        report = observation.report.not_nil!
        report.method_placements.size.should eq(1), owner
        assessment = report.method_placements.first
        assessment.escape.escape.no_escape?.should be_true, owner
        assessment.field_effects.coverage_gap.should be_nil, owner
        klass = report.program.inventory.class_for_path([owner]).not_nil!
        blocker = klass.method("finalize", 0).not_nil!.declaration
        assessment.observability_blocker.should eq(blocker), owner
        last_use = AdamasV2::NativeInstanceRuntimeFacts.load(last_use_test_manifest(scratch))
        conservative = AdamasV2::ProjectNativeInstanceEmissionPlan.build(report.program, last_use)
        AdamasV2::LLVMNativeInstanceEmitter.emit(conservative).should eq(observation.assembler_input), owner
        assessment.stack_proof_gaps.observability?.should be_true, owner
        assessment.stack_proof_gaps.root_transitions?.should be_true, owner
        assessment.root_projection.should be_nil, owner
        AdamasV2::LLVMNativeInstanceEmitter.emit(report.instance_plan,
          AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields).should eq(observation.assembler_input), owner
        AdamasV2::LLVMNativeInstanceEmitter.emit(report.instance_plan,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores).should eq(observation.assembler_input), owner
        AdamasV2::LLVMNativeInstanceEmitter.emit(report.instance_plan,
          AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields).should eq(observation.assembler_input), owner
      end
    end
  end

  it "retains both strong branches through a foreign slot without exposing their children directly" do
    source_root = File.join(__DIR__, "fixtures/instance-bridge-foreign-branch")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-foreign-branch") do |scratch|
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("12\n38\n17\n94\n38\n")
      baseline = observe_native_instance_emission(source_root, File.join(scratch, "baseline"))
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observation = observe_native_instance_emission(source_root, output, mode, report_enabled: true)
        observation.assembler_input.should eq(baseline.assembler_input)
        native_reference_program_output(output).should eq(oracle[:stdout])
        report = observation.report.not_nil!
        allocations = report.program.constructions
        allocations.size.should eq(8)
        pair = allocations[6]
        fields = report.instance_plan.class_for(pair.klass.type_key).reference_fields
        fields.map(&.field).should eq(pair.klass.fields)
        fields.map(&.offset_bytes).should eq([8_u64, 16_u64])
        report.field_retentions[6].map(&.witness.not_nil!.retained).should eq([allocations[3], allocations[4]])
        facts = report.foreign_escapes
        facts.map(&.escape).should eq([
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot, # first payload
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot, # second payload
          AdamasV2::ProjectNativeInstanceEscape::NoEscape,             # borrowed only
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot, # left holder
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot, # right holder
          AdamasV2::ProjectNativeInstanceEscape::NoEscape,             # unused holder
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot, # pair
          AdamasV2::ProjectNativeInstanceEscape::NoEscape,             # replacement after release
        ])
        facts.each { |fact| fact.unknown_reason.should be_nil }
        facts[0].path.map(&.holder).should eq([allocations[6], allocations[3]])
        facts[0].path.map(&.retained).should eq([allocations[3], allocations[0]])
        facts[1].path.map(&.holder).should eq([allocations[6], allocations[4]])
        facts[1].path.map(&.retained).should eq([allocations[4], allocations[1]])
        facts[3].path.map(&.retained).should eq([allocations[3]])
        facts[4].path.map(&.retained).should eq([allocations[4]])
        {0, 1}.each do |index|
          pair_write = allocations[6].initializer.field_writes[index]
          holder_write = allocations[3 + index].initializer.field_writes.first
          facts[index].path[0].argument_source.should eq(pair.argument_sources[index])
          facts[index].path[0].source.should eq(pair_write.source)
          facts[index].path[1].source.should eq(holder_write.source)
          facts[index].path.map(&.call_source).should eq([allocations[6].call_source, allocations[3 + index].call_source])
        end
        {2, 5, 6, 7}.each { |index| facts[index].path.should be_empty }
        report.foreign_effects.each_with_index do |effect, index|
          expected = {2, 6}.includes?(index) ? AdamasV2::ProjectNativeInstanceEffectState::KnownPresent : AdamasV2::ProjectNativeInstanceEffectState::KnownAbsent
          effect.ffi_exposed.should eq(expected)
        end
        report.foreign_effects[6].foreign_retained.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)
      end
    end
  end

  it "roots each zero-argument receiver before its self write in cyclic foreign escape" do
    project = File.join(__DIR__, "fixtures", "instance-bridge-foreign-self")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-foreign-self") do |scratch|
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("17\n")
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observation = observe_native_instance_emission(project, output, mode, report_enabled: true)
        native_reference_program_output(output).should eq(oracle[:stdout])
        ir = observation.assembler_input.not_nil!
        3.times do |id|
          rooted = ir.index!("store volatile ptr %allocated_#{id}, ptr %root_slot_#{id}")
          pointer = "%constructor_field_#{id}_0"
          ir.should match(/#{pointer} = getelementptr inbounds [^,]+, ptr %allocated_#{id}, i32 0, i32 1/)
          ir.index!("store ptr %allocated_#{id}, ptr #{pointer},").should be > rooted
        end
        facts = observation.report.not_nil!.foreign_escapes
        facts.map(&.escape).should eq([
          AdamasV2::ProjectNativeInstanceEscape::NoEscape,
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot,
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot,
        ])
      end
    end
  end

  it "traces mutual and self cycles through cyclic foreign escape" do
    source_root = File.join(__DIR__, "fixtures", "instance-bridge-foreign-cycle")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-foreign-cycle") do |scratch|
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("17\n17\n38\n12\n72\n12\n38\n72\n")
      baseline = observe_native_instance_emission(source_root, File.join(scratch, "baseline"))
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observation = observe_native_instance_emission(source_root, output, mode, report_enabled: true)
        observation.assembler_input.should eq(baseline.assembler_input)
        native_reference_program_output(output).should eq(oracle[:stdout])
        report = observation.report.not_nil!
        allocations = report.program.constructions
        allocations.size.should eq(7)
        first, second, self_payload, borrowed, a, b, c = allocations
        flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(report.program)
        [{a, [first, b]}, {b, [second, a]}, {c, [self_payload, c]}].each do |holder, expected|
          edges, unresolved = flow.foreign_strong_edges(holder)
          unresolved.should be_false
          targets = edges.map(&.retained)
          targets.should eq(expected), "expected #{holder.local_name} to retain #{expected.map(&.logical_object_id)}, got #{targets.map(&.logical_object_id)}"
        end
        facts = report.foreign_escapes
        facts.map(&.escape).should eq([
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot,
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot,
          AdamasV2::ProjectNativeInstanceEscape::NoEscape,
          AdamasV2::ProjectNativeInstanceEscape::NoEscape,
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot,
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot,
          AdamasV2::ProjectNativeInstanceEscape::NoEscape,
        ])
        facts.each { |fact| fact.unknown_reason.should be_nil }
        facts[0].path.map(&.holder).should eq([a])
        facts[0].path.map(&.retained).should eq([first])
        facts[1].path.map(&.holder).should eq([a, b])
        facts[1].path.map(&.retained).should eq([b, second])
        facts[4].path.should be_empty
        facts[5].path.map(&.retained).should eq([b])
        {2, 3, 6}.each { |index| facts[index].path.should be_empty }
        report.foreign_effects[3].ffi_exposed.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)
        report.foreign_effects[3].foreign_retained.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownAbsent)
      end
    end
  end

  it "preserves the graph at the foreign retention boundary" do
    source_root = File.join(__DIR__, "fixtures/instance-bridge-foreign-graph")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-foreign-graph") do |scratch|
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("17\n38\n17\n72\n")
      baseline = observe_native_instance_emission(source_root, File.join(scratch, "baseline"))
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observation = observe_native_instance_emission(source_root, output, mode, report_enabled: true)
        observation.assembler_input.should eq(baseline.assembler_input)
        native_reference_program_output(output).should eq(oracle[:stdout])
        report = observation.report.not_nil!
        allocations = report.program.constructions
        allocations.size.should eq(7)
        facts = report.foreign_escapes
        facts.map(&.escape).should eq([
          AdamasV2::ProjectNativeInstanceEscape::NoEscape,             # GC_base borrows the first payload.
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot, # The second payload is in the holder at the boundary.
          AdamasV2::ProjectNativeInstanceEscape::NoEscape,             # The third payload is stored after release.
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot,
          AdamasV2::ProjectNativeInstanceEscape::NoEscape,
          AdamasV2::ProjectNativeInstanceEscape::EscapesToForeignSlot,
          AdamasV2::ProjectNativeInstanceEscape::NoEscape,
        ])
        facts.each { |fact| fact.unknown_reason.should be_nil }
        report.escape_by_allocation.values.should eq(Array.new(7, :unknown))
        {0, 2, 4, 6}.each { |index| facts[index].path.should be_empty }
        facts[5].path.should be_empty
        facts[1].path.map(&.holder).should eq([allocations[5], allocations[3]])
        facts[1].path.map(&.retained).should eq([allocations[3], allocations[1]])
        facts[3].path.map(&.holder).should eq([allocations[5]])
        facts[3].path.map(&.retained).should eq([allocations[3]])
        facts[1].path.first.source.should eq(allocations[5].initializer.field_writes.first.source)
        replace = report.instance_plan.method_irs.find! { |ir| ir.method.name == "replace" }
        facts[1].path.last.source.should eq(replace.reference_tail.not_nil!.store.not_nil!.source)
        first_replace = report.program.invocations.find! { |call| call.method_ir.method.name == "replace" }
        facts[1].path.last.call_source.should eq(first_replace.source)
        facts[1].retained_at.should eq(report.foreign_effects[5].retained_at)
        facts[1].released_at.should eq(report.foreign_effects[5].released_at)
        facts[1].retained_at.should_not be_nil
        facts[1].released_at.should_not be_nil
        report.foreign_effects[0].ffi_exposed.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)
        report.foreign_effects[0].foreign_retained.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownAbsent)
        {1, 3}.each do |index|
          report.foreign_effects[index].foreign_retained.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownAbsent)
        end
        report.foreign_effects[5].foreign_retained.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)
      end
    end
  end

  it "leaves local observability open across thread and foreign boundaries" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-observer-boundary") do |scratch|
      {
        "thread-publication" => "ThreadCounter",
        "foreign-retention"  => "ForeignCounter",
      }.each do |fixture, klass|
        method = <<-CRYSTAL
            def build(value : ::Int32) : ::Int32
              fresh = ::#{klass}.new(value)
              fresh.bump(1)
            end
          CRYSTAL
        original = File.read(File.join(__DIR__, "fixtures", "instance-bridge-#{fixture}", "main.cr"))
        source = original.sub("  def bump", "#{method}\n\n  def bump") + "\nputs(first.build(11))\n"
        project = File.join(scratch, fixture)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source)
        observation = observe_native_instance_emission(project, File.join(scratch, "#{fixture}-output"), report_enabled: true)
        report = observation.report.not_nil!
        report.method_placements.size.should eq(1), fixture
        assessment = report.method_placements.first
        boundary = (report.program.joined_thread || report.program.foreign_retention).not_nil!
        assessment.escape.escape.no_escape?.should be_true, fixture
        assessment.field_effects.coverage_gap.should be_nil, fixture
        assessment.observability_blocker.should eq(boundary.source), fixture
        assessment.stack_proof_gaps.observability?.should be_true, fixture
        assessment.root_projection.should be_nil, fixture
        AdamasV2::LLVMNativeInstanceEmitter.emit(report.instance_plan,
          AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields).should eq(observation.assembler_input), fixture
        AdamasV2::LLVMNativeInstanceEmitter.emit(report.instance_plan,
          AdamasV2::NativeInstanceOptimizationMode::ElideLocalStores).should eq(observation.assembler_input), fixture
        AdamasV2::LLVMNativeInstanceEmitter.emit(report.instance_plan,
          AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields).should eq(observation.assembler_input), fixture
      end
    end
  end

  it "refuses reentry from a method-local allocation before lowering the call" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-local-reentry") do |scratch|
      source = File.join(scratch, "main.cr")
      File.write(source, <<-CRYSTAL)
        class Counter
          def initialize(@value : ::Int32)
          end

          def build(value : ::Int32) : ::Int32
            fresh = ::Counter.new(value)
            fresh.build(1)
          end
        end

        owner = Counter.new(7)
        puts(owner.build(11))
        CRYSTAL
      output = File.join(scratch, "output")
      result = native_instance_product_compiler(scratch).compile(
        root_path: source,
        output_directory: output,
        target: NATIVE_INSTANCE_PRODUCT_TARGET,
        mode: "debug",
      )
      result.compiled?.should be_false
      result.native_result.not_nil!.diagnostic.not_nil!.message.should contain("a method-local allocation cannot reenter its allocating method")
      File.exists?(output).should be_false
    end
  end

  it "reports the exact source publication of one of two live instances" do
    original = File.read(File.join(NATIVE_INSTANCE_THREAD_PUBLICATION, "main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-thread-publication") do |scratch|
      {"first", "second"}.each_with_index do |receiver, slot|
        source_root = File.join(scratch, receiver)
        Dir.mkdir(source_root)
        File.write(File.join(source_root, "main.cr"), original.sub("selected = second", "selected = #{receiver}"))
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(slot == 0 ? "12\n13\n" : "38\n13\n")

        baseline = observe_native_instance_emission(source_root, File.join(scratch, "#{receiver}-baseline"))
        prior_allocation = nil
        {"debug", "release"}.each do |mode|
          output = File.join(scratch, "#{receiver}-#{mode}")
          observed = observe_native_instance_emission(source_root, output, mode: mode, report_enabled: true)
          observed.assembler_input.should eq(baseline.assembler_input)
          report = observed.report.not_nil!
          program = report.program
          join = program.joined_thread.not_nil!
          join.invocation.method_ir.method.name.should eq("bump")
          program.invocations.map(&.method_ir.method.name).should eq(["add_again"])
          allocations = program.constructions
          witness = AdamasV2::ProjectNativeInstanceThreadPublication.new(allocations[slot], join.source, join.invocation.source)
          report.thread_publications[slot].should eq(AdamasV2::ProjectNativeInstancePublicationFact.new(:known_present, witness, nil))
          report.thread_publications[1 - slot].should eq(AdamasV2::ProjectNativeInstancePublicationFact.new(:known_absent, nil, nil))
          report.thread_escapes[slot].escape.escapes_to_thread?.should be_true
          report.thread_escapes[slot].path.should be_empty
          report.thread_escapes[1 - slot].escape.no_escape?.should be_true
          flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
          flow.thread_publication(allocations[slot], max_operations: 0).should eq(
            AdamasV2::ProjectNativeInstancePublicationFact.new(:unknown, nil, :budget_exhausted),
          )
          if foreign_allocation = prior_allocation
            flow.thread_publication(foreign_allocation, max_operations: 1).should eq(
              AdamasV2::ProjectNativeInstancePublicationFact.new(:unknown, nil, :unresolved_reference),
            )
          end
          prior_allocation = allocations[slot]
          expect_raises(ArgumentError, "receiver call differs from exact source local") do
            program.with_thread_capture_for_spec(1 - slot)
          end

          stdout = IO::Memory.new
          stderr = IO::Memory.new
          executable = File.join(output, "bundle", "bin", "program")
          status = Process.run(executable, clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(oracle[:exit_code]), "#{receiver} #{mode} #{status}: #{stderr}"
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should be_empty
        end
      end
    end
  end

  it "traces the joined thread graph through the worker getter" do
    source_root = NATIVE_INSTANCE_THREAD_GRAPH
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("17\n17\n38\n72\n")

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-joined-thread-graph") do |scratch|
      baseline = observe_native_instance_emission(source_root, File.join(scratch, "baseline"))
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(source_root, output, mode, report_enabled: true)
        observed.assembler_input.should eq(baseline.assembler_input)
        report = observed.report.not_nil!
        program = report.program
        join = program.joined_thread.not_nil!
        getter = join.getter_call.not_nil!
        getter.method_ir.method.name.should eq("item")
        join.invocation.method_ir.method.name.should eq("bump")
        allocations = program.constructions
        allocations.size.should eq(6)
        first, second, third, a, b, c = allocations
        report.thread_publications.each_with_index do |publication, index|
          if index == b.logical_object_id
            witness = AdamasV2::ProjectNativeInstanceThreadPublication.new(b, join.source, getter.source)
            publication.should eq(AdamasV2::ProjectNativeInstancePublicationFact.new(:known_present, witness, nil))
          else
            publication.should eq(AdamasV2::ProjectNativeInstancePublicationFact.new(:known_absent, nil, nil))
          end
        end
        report.foreign_escapes.should be_empty
        facts = report.thread_escapes
        facts.map(&.escape.escapes_to_thread?).should eq([true, true, false, true, true, false])
        facts[0].path.map(&.holder).should eq([b, a])
        facts[0].path.map(&.retained).should eq([a, first])
        facts[1].path.map(&.holder).should eq([b])
        facts[1].path.map(&.retained).should eq([second])
        facts[3].path.map(&.retained).should eq([a])
        facts[4].path.should be_empty
        {2, 5}.each { |index| facts[index].path.should be_empty }
        {0, 1, 3, 4}.each do |index|
          facts[index].published_at.should eq(join.published_at)
          facts[index].joined_at.should eq(join.source)
        end
        expect_raises(ArgumentError, "receiver call differs from exact source local") { program.with_thread_capture_for_spec(3) }
        # Another valid getter in this same source has the right return type,
        # but it is not the receiver of the worker's scalar call.
        decoy = program.invocations.find! { |call| call.method_ir.method.name == "item" }
        expect_raises(ArgumentError, "receiver call differs from exact source local") do
          program.with_thread_binding_for_spec(decoy, join.published_at)
        end
        expect_raises(ArgumentError, "joined thread differs from the exact source region") do
          program.with_thread_binding_for_spec(getter, getter.source)
        end
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        executable = File.join(output, "bundle", "bin", "program")
        status = Process.run(executable, clear_env: true, output: stdout, error: stderr)
        status.exit_code?.should eq(oracle[:exit_code]), "#{mode}: #{stderr}"
        stdout.to_s.should eq(oracle[:stdout])
        stderr.to_s.should be_empty
      end
    end
  end

  it "executes the joined thread graph getter on the worker" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-thread-graph-worker") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(NATIVE_INSTANCE_THREAD_PUBLICATION, "compiled_worker.c"))
      # Neither worker method is otherwise needed in this variant.
      source_root = File.join(scratch, "self-cycle")
      Dir.mkdir(source_root)
      source = File.read(File.join(NATIVE_INSTANCE_THREAD_GRAPH, "main.cr"))
        .sub("selected = b", "selected = c").split("c_item =").first
      File.write(File.join(source_root, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("17\n17\n72\n")
      %w(debug release).each do |mode|
        {:intact, :synchronous}.each do |variant|
          output = File.join(scratch, "#{mode}-#{variant}")
          transform = ->(ir : String) { instrument_native_joined_thread(ir, variant, probe_getter: true) }
          observe_native_instance_emission(source_root, output, mode: mode, transform_ir: transform, link_object: host)
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(variant == :synchronous ? 23 : 0), "#{mode}: #{stderr}"
          if variant == :synchronous
            stderr.to_s.should eq("joined worker ran on the main thread\n")
          else
            stdout.to_s.should eq(oracle[:stdout])
            stderr.to_s.should be_empty
          end
        end
      end
    end
  end

  it "publishes the captured main getter result to a joined thread without reloading the original holder" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-thread-capture") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(NATIVE_INSTANCE_THREAD_PUBLICATION, "compiled_worker.c"))
      original = File.read(File.join(NATIVE_INSTANCE_THREAD_CAPTURE, "main.cr"))
      # Both programs overwrite the holder and the final getter's field.
      # A saved payload stays at 37. Reading through the saved node sees 11.
      node = original.sub("payload.bump(1)", "saved.item(7).bump(1)")
      collision = node.sub("puts(a.replace(b, 0))\ngot = a.link(0)", "got = b.link(0)\nputs(a.replace(b, 0))")
      variants = {
        scalar:    {original, [2, 1, 0], 38},
        node:      {node, [1, 0], 12},
        collision: {collision, [0], 12},
      }
      variants.each do |variant, (source, ids, result)|
        worker_reads_field = variant != :scalar
        source_root = File.join(scratch, variant.to_s)
        Dir.mkdir(source_root)
        File.write(File.join(source_root, "main.cr"), source)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq("17\n17\n17\n#{result}\n")
        %w(debug release).each do |mode|
          output = File.join(source_root, mode)
          transform = ->(ir : String) { instrument_native_joined_thread(ir, :intact, probe_getter: worker_reads_field) }
          observed = observe_native_instance_emission(source_root, output, mode: mode, report_enabled: true,
            transform_ir: transform, link_object: host)
          # Instrumentation changes assembler input, so compare against the same probe without reporting.
          probed = observe_native_instance_emission(source_root, File.join(source_root, "baseline-#{mode}"), mode: mode,
            transform_ir: transform, link_object: host)
          observed.assembler_input.should eq(probed.assembler_input)
          report = observed.report.not_nil!
          program = report.program
          join = program.joined_thread.not_nil!
          allocations = program.constructions
          allocations.size.should eq(6)
          first, second, _, _, b, _ = allocations
          capture = join.capture
          ref = capture.receiver.as(AdamasV2::ProjectNativeInstanceResultRef)
          main_call = program.invocations.find! { |call| call.result_id == ref.value_id }
          flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
          origin = flow.origin_of_result(main_call, max_transfers: program.invocations.size)
          expected = worker_reads_field ? b : second
          origin.allocation.should eq(expected)
          origin.transfers.map(&.result_id).should eq(ids)
          origin.transfers.first.call_source.should eq(main_call.source)
          if worker_getter = join.getter_call
            worker_getter.result_id.should eq(0)
            join.invocation.receiver.should eq(AdamasV2::ProjectNativeInstanceResultRef.new(0))
            (main_call.result_id == worker_getter.result_id).should eq(variant == :collision)
            foreign_result = flow.origin_of_result(worker_getter, max_transfers: program.invocations.size)
            foreign_result.allocation.should be_nil
            foreign_result.unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::UnresolvedReference)
          end
          report.thread_publications.each_with_index do |publication, index|
            if index == expected.logical_object_id
              publication.state.known_present?.should be_true
              witness = publication.witness.not_nil!
              witness.allocation.should eq(expected)
              witness.call_source.should eq(capture.source)
              witness.join_source.should eq(join.source)
              witness.transfers.should eq(origin.transfers)
            else
              publication.state.known_absent?.should be_true
            end
          end
          report.thread_escapes.each_with_index do |fact, index|
            reachable = index == expected.logical_object_id || (worker_reads_field && index == first.logical_object_id)
            fact.escape.escapes_to_thread?.should eq(reachable)
            if reachable
              fact.transfers.should eq(origin.transfers)
            else
              fact.escape.no_escape?.should be_true
              fact.path.should be_empty
            end
          end
          if worker_reads_field
            report.thread_escapes[first.logical_object_id].path.map(&.holder).should eq([b])
          end
          # A different getter result of the same nominal type cannot replace the captured local.
          decoy_id = worker_reads_field ? 3 : 4
          decoy = program.invocations.find! { |call| call.result_id == decoy_id }
          decoy.method_ir.method.result_type.nominal_key.should eq(main_call.method_ir.method.result_type.nominal_key)
          expect_raises(ArgumentError, "receiver call differs from exact source local") do
            program.with_thread_binding_for_spec(capture, join.published_at, AdamasV2::ProjectNativeInstanceResultRef.new(decoy_id))
          end
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(oracle[:exit_code]), "#{variant} #{mode}: #{stderr}"
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should be_empty
        end
      end
    end
  end

  {"self" => {0, "12"}, "other" => {1, "38"}}.each do |returned, (selected_link, expected)|
    it "publishes only the #{returned} reference forwarding path to a joined worker" do
      check_native_thread_forwarding(native_thread_forward_source(returned), "17\n#{expected}\n") do |report, ir|
        ir.should match(/call void @instance_method_\d+\(ptr %receiver_2, i32 71, ptr %root_slot_4\)/)
        program = report.program
        join = program.joined_thread.not_nil!
        ref = join.capture.receiver.as(AdamasV2::ProjectNativeInstanceResultRef)
        call = program.invocations.find! { |invocation| invocation.result_id == ref.value_id }
        flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
        origin = flow.origin_of_result(call, max_transfers: program.invocations.size)
        allocation = program.constructions[selected_link]
        origin.allocation.should eq(allocation)
        origin.transfers.map(&.result_id).should eq([5, 3 + selected_link, selected_link])
        origin.transfers.map { |transfer| report.source_snapshot.resolve(transfer.call_source).name }.should eq(["pick", "pick", "item"])
        origin.transfers.map { |transfer| report.source_snapshot.resolve(transfer.return_source).name }.should eq([returned, returned, "@item"])
        report.thread_publications.each_with_index do |publication, index|
          if index == allocation.logical_object_id
            publication.state.known_present?.should be_true
            witness = publication.witness.not_nil!
            witness.allocation.should eq(allocation)
            witness.transfers.should eq(origin.transfers)
          else
            publication.state.known_absent?.should be_true
          end
        end
        report.thread_escapes.each_with_index do |fact, index|
          fact.escape.escapes_to_thread?.should eq(index == allocation.logical_object_id)
          if index == allocation.logical_object_id
            fact.transfers.should eq(origin.transfers)
          else
            fact.escape.no_escape?.should be_true
            fact.path.should be_empty
          end
        end
        decoy_id = 1 - selected_link
        decoy = program.invocations.find! { |invocation| invocation.result_id == decoy_id }
        decoy.method_ir.method.result_type.nominal_key.should eq(call.method_ir.method.result_type.nominal_key)
        expect_raises(ArgumentError, "receiver call differs from exact source local") do
          program.with_thread_binding_for_spec(join.capture, join.published_at, AdamasV2::ProjectNativeInstanceResultRef.new(decoy_id))
        end
      end
    end
  end

  {"direct" => false, "forwarded" => true}.each do |variant, forwarded|
    it "publishes the exact invocation allocation through a #{variant} path" do
      fixture = File.realpath(File.join(__DIR__, "fixtures", "instance-bridge-invocation-identity"))
      source = File.read(File.join(fixture, "main.cr"))
      source = source.sub("saved = got.pick(first)", "saved = second") unless forwarded
      check_native_thread_forwarding(source, "17\n17\n72\n12\n", roots: 4) do |report|
        program = report.program
        returned = program.returned_allocations
        returned.size.should eq(2)
        first, second = returned
        first.call_source.should eq(second.call_source)
        first.invocation.result_id.should_not eq(second.invocation.result_id)
        first.logical_object_id.should eq(2)
        second.logical_object_id.should eq(3)
        report.instance_plan.invocation_root_slot(first.invocation.result_id).should eq(1)
        report.instance_plan.invocation_root_slot(second.invocation.result_id).should eq(2)
        join = program.joined_thread.not_nil!
        ref = join.capture.receiver.as(AdamasV2::ProjectNativeInstanceResultRef)
        call = program.invocations.find! { |invocation| invocation.result_id == ref.value_id }
        flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
        origin = flow.origin_of_result(call, max_transfers: program.invocations.size)
        origin.allocation.should eq(second)
        origin.transfers.map { |transfer| report.source_snapshot.resolve(transfer.call_source).name }
          .should eq(forwarded ? ["pick", "item", "replace", "fresh"] : ["fresh"])
        terminal = origin.transfers.last
        terminal.result_id.should eq(second.invocation.result_id)
        terminal.call_source.should eq(second.invocation.source)
        terminal.argument_source.should eq(second.invocation.argument_source)
        report.thread_publications.each_with_index do |publication, index|
          if index == second.logical_object_id
            publication.state.known_present?.should be_true
            publication.witness.not_nil!.allocation.should eq(second)
            publication.witness.not_nil!.transfers.should eq(origin.transfers)
          else
            publication.state.known_absent?.should be_true
          end
        end
        report.thread_escapes.each_with_index do |escape, index|
          if index == second.logical_object_id
            escape.escape.escapes_to_thread?.should be_true
            escape.transfers.should eq(origin.transfers)
          else
            escape.escape.no_escape?.should be_true
          end
        end
      end
    end
  end

  {
    "field" => {native_thread_forward_source("self").sub("from_left = left.pick(extra)",
      "puts(first_holder.replace(extra, 0))\nreread = first_holder.item(0)\nfrom_left = reread.pick(right)"), "17\n17\n72\n"},
    "receiver" => {native_thread_forward_source("self").sub("left.pick(extra)", "extra.pick(left)"), "17\n72\n"},
    "argument" => {native_thread_forward_source("other").sub("extra.pick(right)", "right.pick(extra)"), "17\n72\n"},
  }.each do |variant, (source, expected)|
    it "publishes a fresh result through the #{variant} forwarding path" do
      check_native_thread_forwarding(source, expected) do |report|
        program = report.program
        allocation = program.returned_allocations.first
        origin = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program).thread_capture_origin(max_transfers: program.invocations.size)
        origin.allocation.should eq(allocation)
        origin.transfers.last.result_id.should eq(allocation.invocation.result_id)
        report.thread_publications.each_with_index do |fact, index|
          fact.state.known_present?.should eq(index == allocation.logical_object_id)
          fact.state.known_absent?.should eq(index != allocation.logical_object_id)
        end
        report.thread_escapes.each_with_index do |fact, index|
          fact.escape.escapes_to_thread?.should eq(index == allocation.logical_object_id)
          fact.escape.no_escape?.should eq(index != allocation.logical_object_id)
        end
      end
    end
  end

  it "refuses incompatible joined thread graph workers" do
    original = File.read(File.join(NATIVE_INSTANCE_THREAD_GRAPH, "main.cr"))
    factory = <<-CRYSTAL
      def fresh(value : ::Int32) : ::Payload
        child = ::Payload.new(value)
        child
      end
    CRYSTAL
    allocates = original.sub("class Payload\n", "class Payload\n#{factory}\n")
      .sub("selected.item(7)", "second.fresh(7)")
    variants = {
      checked:    {original.sub("@value &+ delta", "@value + delta"), "worker method limited to a field read and wrapping Int32 arithmetic"},
      nested:     {original.sub("selected.item(7)", "selected.link(0).item(7)"), "receiver call must use a local object binding"},
      allocating: {allocates, "worker getter must directly read one reference field"},
      argument:   {original.sub("selected.item(7)", "selected.item(first)"), "unsuffixed decimal Int32 literals"},
      detached:   {original.sub(" }.join", " }"), "object construction requires"},
    }
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-thread-graph-refusal") do |scratch|
      variants.each do |name, (content, message)|
        project = File.join(scratch, name.to_s)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), content)
        output = File.join(project, "output")
        result = native_instance_product_compiler(project).compile(
          root_path: File.join(project, "main.cr"),
          output_directory: output,
          target: NATIVE_INSTANCE_PRODUCT_TARGET,
          mode: "debug",
        )
        result.compiled?.should be_false, "admitted #{name}"
        diagnostic = native_instance_failure_detail(result)
        diagnostic.should contain(message), "#{name}: #{diagnostic}"
        File.exists?(output).should be_false
      end
    end
  end

  it "runs the worker off the main thread and consumes its result only after join" do
    source_root = NATIVE_INSTANCE_THREAD_PUBLICATION
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-thread-runtime-probe") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(source_root, "compiled_worker.c"))
      variants = {
        intact:        {0, "38\n13\n", ""},
        synchronous:   {23, "", "joined worker ran on the main thread\n"},
        deferred:      {0, "38\n13\n", ""},
        early_read:    {0, "0\n13\n", ""},
        failed_create: {1, "", ""},
        failed_join:   {1, "", ""},
      }
      {"debug", "release"}.each do |mode|
        variants.each do |variant, (expected_exit, expected_output, expected_error)|
          output = File.join(scratch, "#{mode}-#{variant}")
          transform = ->(ir : String) { instrument_native_joined_thread(ir, variant) }
          observe_native_instance_emission(source_root, output, mode: mode, transform_ir: transform, link_object: host)
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          executable = File.join(output, "bundle", "bin", "program")
          status = Process.run(executable, clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(expected_exit), "#{mode} #{variant} #{status}: #{stderr}"
          stdout.to_s.should eq(expected_output)
          stderr.to_s.should eq(expected_error)
        end
      end
    end
  end

  it "refuses unsealed thread shapes before publishing an artifact" do
    original = File.read(File.join(NATIVE_INSTANCE_THREAD_PUBLICATION, "main.cr"))
    variants = {
      relative:     {original.sub("::Thread.new", "Thread.new"), "joined thread requires a private result local"},
      detached:     {original.sub(" }.join", " }"), "object construction requires"},
      checked:      {original.sub("@value &+ delta", "@value + delta"), "worker method limited to a field read and wrapping Int32 arithmetic"},
      reused:       {original + "puts(result)\n", "joined thread requires a private result local"},
      reopened:     {"class Thread\n  def initialize(@value : ::Int32)\n  end\nend\n\n" + original, "source contributions to the prelude name Thread"},
      singleton:    {"def Thread.new(name : String? = nil, &block : ->) : self\n  Thread.current\nend\n\n" + original, "Parse/ParseFailure: function name form is outside the parser slice"},
      repeated:     {original + "again = 0\n::Thread.new { again = selected.bump(1) }.join\nputs(again)\n", "only one joined thread"},
      experimental: {original, "in the pinned Crystal source profile"},
    }
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-thread-refusals") do |scratch|
      variants.each do |name, (content, message)|
        source_root = File.join(scratch, name.to_s)
        Dir.mkdir(source_root)
        experimental = name == :experimental
        source = File.join(source_root, experimental ? "main.adm" : "main.cr")
        File.write(source, content)
        output = File.join(source_root, "output")
        result = native_instance_product_compiler(source_root, experimental_adamas: experimental).compile(
          root_path: source,
          output_directory: output,
          target: NATIVE_INSTANCE_PRODUCT_TARGET,
          mode: "debug",
        )
        result.compiled?.should be_false, "admitted #{name}"
        diagnostic = native_instance_failure_detail(result)
        diagnostic.should contain(message), "#{name}: #{diagnostic}"
        File.exists?(output).should be_false
      end
    end
  end

  # The file decides, not the session: a computed negative index counts from the
  # end in Crystal source and is out of bounds in Adamas source.
  it "takes the index rule of an array from its source file" do
    program = <<-CRYSTAL
      class Row
        def initialize
          @cells = StaticArray(::Int32, 2).new(0)
        end

        def at(index : ::Int32) : ::Int32
          @cells[index]
        end
      end

      row = Row.new
      puts(row.at(-1))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-array-language") do |scratch|
      {"main.cr" => {0, nil, "0\n"}, "main.adm" => {nil, Signal::TRAP, ""}}.each do |name, expected|
        source = File.join(scratch, name)
        File.write(source, program)
        output = File.join(scratch, "output-#{name}")
        result = native_instance_product_compiler(scratch, experimental_adamas: true).compile(
          root_path: source, output_directory: output, target: NATIVE_INSTANCE_PRODUCT_TARGET, mode: "debug")
        result.compiled?.should be_true, native_instance_failure_detail(result)
        stdout = IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"), output: stdout, error: IO::Memory.new)
        {status.exit_code?, status.exit_signal?, stdout.to_s}.should eq(expected)
      end
    end
  end

  it "runs a method allocation twice and keeps both returned references usable" do
    source_root = NATIVE_INSTANCE_RETURN_ALLOCATION
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
    oracle[:success].should be_true
    oracle[:stdout].should eq("12\n38\n24\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-allocated-return") do |scratch|
      {"debug", "release"}.each do |mode|
        output = File.join(scratch, mode)
        observation = observe_native_instance_emission(source_root, output, mode: mode, report_enabled: true)
        report = observation.report.not_nil!
        allocation = report.program.invocations.first.method_ir
        expect_raises(ArgumentError, "allocated return must use the exact constructed reference") do
          allocation.with_forged_allocated_return_for_spec
        end
        report.receivers.map(&.receiver_object_id).should eq([0, 0, 2, 3, 1])

        stdout = IO::Memory.new
        stderr = IO::Memory.new
        executable = File.join(output, "bundle", "bin", "program")
        status = Process.run(executable, clear_env: true, output: stdout, error: stderr)
        status.exit_code?.should eq(oracle[:exit_code]), "#{mode} #{status}: #{stderr}"
        stdout.to_s.should eq(oracle[:stdout])
        stderr.to_s.should be_empty
      end
    end
  end

  it "checks each caller slot at allocating calls, handoff, and collection after thread exit" do
    source_root = NATIVE_INSTANCE_RETURN_ALLOCATION
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
    oracle[:success].should be_true
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-return-roots") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(source_root, "compiled_roots.c"))
      variants = {
        intact:            {0, ""},
        late_handoff:      {10, "invalid returned root slot 1 at handoff\n"},
        wrong_handoff:     {10, "invalid returned root slot 1 at handoff\n"},
        wrong_prior_root:  {9, "invalid root slot 1 before allocation 4\n"},
        lost_first_result: {7, "first returned object lost after collection\n"},
      }
      {"debug", "release"}.each do |mode|
        variants.each do |variant, (expected_exit, expected_stderr)|
          output = File.join(scratch, "#{mode}-#{variant}")
          transform = ->(ir : String) { instrument_native_returned_roots(ir, variant) }
          observe_native_instance_emission(source_root, output, mode: mode, transform_ir: transform, link_object: host)
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          executable = File.join(output, "bundle", "bin", "program")
          status = Process.run(executable, clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(expected_exit), "#{mode} #{variant} #{status}: #{stderr}"
          after_collection = expected_exit == 7 ? "" : "collection preserved 11 37\n"
          stdout.to_s.should eq(oracle[:stdout] + after_collection)
          stderr.to_s.should eq(expected_stderr)
        end
      end
    end
  end

  it "retires only the local call slots in a mixed stack and heap trial" do
    source_root = NATIVE_INSTANCE_STACK_TRIAL
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("14\n18\n12\n38\n24\n")

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-stack-trial") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(NATIVE_INSTANCE_RETURN_ALLOCATION, "compiled_roots.c"))
      variants = {
        intact:                {0, "", "collection preserved 11 37\n"},
        late_handoff:          {10, "invalid returned root slot 1 at handoff\n", "collection preserved 11 37\n"},
        wrong_at_collection:   {9, "invalid root slot 1 before allocation 3\n", "collection preserved 11 37\n"},
        lost_first_result:     {7, "first returned object lost after collection\n", ""},
        stack_address_in_root: {11, "non-null future root slot 3 before allocation 2\n", "collection preserved 11 37\n"},
      }
      {"debug", "release"}.each do |mode|
        output = File.join(scratch, mode)
        observation = observe_native_instance_emission(source_root, output, mode: mode, report_enabled: true)
        report = observation.report.not_nil!
        plan = report.instance_plan
        plan.root_slot_count.should eq(6)
        plan.program.invocations.compact_map { |invocation| plan.invocation_root_slot(invocation.result_id) }.should eq([1, 2, 4, 5])
        local = plan.method_irs.find!(&.method.name.==("local"))
        assessment = report.method_placements.find!(&.escape.scope.==(local.method.declaration))
        assessment.layout.size_bytes.should eq(8)
        assessment.stack_proof_gaps.should eq(NATIVE_INSTANCE_PENDING_STACK_GAPS)
        projection = assessment.root_projection.not_nil!
        projection.plan.same?(plan).should be_true
        projection.method_ir.same?(local).should be_true
        projection.retired_calls.map(&.argument).should eq([13, 17])
        projection.root_slot_count.should eq(4)
        (0...plan.root_slot_count).map { |slot| projection.projected_slot(slot) }.should eq([0, nil, 1, 2, nil, 3])
        returned = report.method_placements.find!(&.escape.escape.escapes_to_caller?)
        returned.stack_proof_gaps.escape?.should be_true
        returned.root_projection.should be_nil

        stdout = IO::Memory.new
        status = Process.run(File.join(output, "bundle", "bin", "program"), clear_env: true, output: stdout)
        status.exit_code?.should eq(oracle[:exit_code]), "#{mode} heap baseline #{status}"
        stdout.to_s.should eq(oracle[:stdout])

        variants.each do |variant, (expected_exit, expected_stderr, collected)|
          output = File.join(scratch, "#{mode}-#{variant}")
          transform = ->(ir : String) do
            ir.should eq(observation.assembler_input)
            trial_report = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!
            trial = trial_report.instance_plan
            candidate = trial_report.method_placements.find!(&.escape.escape.no_escape?)
            candidate.stack_proof_gaps.should eq(NATIVE_INSTANCE_PENDING_STACK_GAPS)
            trial_projection = candidate.root_projection.not_nil!
            trial_projection.plan.same?(trial).should be_true
            trial_projection.plan.same?(plan).should be_false
            projected = project_native_instance_stack_trial(ir, trial_projection)
            projected.should contain("@instance_roots = internal global [4 x ptr] zeroinitializer")
            projected.should contain("%root_table_end = getelementptr inbounds [4 x ptr], ptr @instance_roots, i64 0, i64 4")
            stack_allocation = "  %value_2 = alloca %instance_class_0, align #{candidate.layout.alignment_bytes}"
            projected.should contain(stack_allocation)
            if variant == :stack_address_in_root
              leaked = <<-LLVM
                #{stack_allocation}
                  %future_root = getelementptr inbounds [4 x ptr], ptr @instance_roots, i64 0, i64 3
                  store volatile ptr %value_2, ptr %future_root
                LLVM
              projected = replace_native_instance_ir_line(projected, stack_allocation, leaked)
            end
            returned_calls = trial.program.invocations.select do |call|
              call.method_ir.allocation && call.method_ir.method.result_type.kind.reference?
            end
            first, second = returned_calls.zip([1, 3]).map do |call, slot|
              "  call void @#{trial.method_symbol(call.method_ir)}(ptr %receiver_#{call.result_id}, i32 #{call.argument}, ptr %root_slot_#{slot})"
            end
            instrumented = instrument_native_returned_roots(projected, variant, first, second)
            bridge_allocation = "  %allocated_1 = call ptr @adamas_spec_allocate(i64 #{candidate.layout.size_bytes})"
            collecting = bridge_allocation.sub("spec_allocate", "spec_collecting_allocate")
            if variant == :wrong_at_collection
              collecting = <<-LLVM
                  %saved_bridge_root = load volatile ptr, ptr %root_slot_1
                  store volatile ptr @instance_roots, ptr %root_slot_1
                #{collecting}
                  store volatile ptr %saved_bridge_root, ptr %root_slot_1
                LLVM
            end
            instrumented = replace_native_instance_ir_line(instrumented, bridge_allocation, collecting)
            instrumented + "\ndeclare ptr @adamas_spec_collecting_allocate(i64)\n"
          end
          observe_native_instance_emission(source_root, output, mode: mode, report_enabled: true, transform_ir: transform, link_object: host)
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), ["3"], clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(expected_exit), "#{mode} #{variant} #{status}: #{stderr}"
          stdout.to_s.should eq(oracle[:stdout] + collected)
          stderr.to_s.should eq(expected_stderr)
        end

        failure = ->(ir : String) do
          entry = "#{native_instance_stack_trial_header(plan, local)}\nentry:\n"
          allocation = local.allocation.not_nil!
          before = entry + native_instance_allocation_call(plan, local) + "\n"
          ir.includes?(before).should be_true
          ir.sub(before, "#{entry}  %value_#{allocation.result_id} = inttoptr i64 0 to ptr\n")
        end
        failed_output = File.join(scratch, "#{mode}-allocation-failure")
        observe_native_instance_emission(source_root, failed_output, mode: mode, transform_ir: failure)
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(failed_output, "bundle", "bin", "program"), output: stdout, error: stderr)
        status.exit_signal?.should eq(Signal::TRAP), "#{mode} local allocation failure #{status}: #{stderr}"
        stdout.to_s.should be_empty
        stderr.to_s.should be_empty
      end
    end
  end

  it "counts projected heap requests and traps at surviving allocations" do
    source_root = NATIVE_INSTANCE_STACK_TRIAL
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("14\n18\n12\n38\n24\n")

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-heap-requests") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(source_root, "heap_request_count.c"))
      {"debug", "release"}.each do |mode|
        {:ordinary, :forwarded, :projected, :kept_request}.each do |placement|
          output = File.join(scratch, "#{mode}-#{placement}")
          optimization = placement == :forwarded ? AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields : AdamasV2::NativeInstanceOptimizationMode::Direct
          transform = ->(ir : String) do
            report = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!
            projection = report.method_placements.find!(&.escape.escape.no_escape?).root_projection.not_nil!
            projection.plan.same?(report.instance_plan).should be_true
            if placement.in?({:projected, :kept_request})
              ir = project_native_instance_stack_trial(ir, projection, keep_checked_request: placement == :kept_request)
            end
            ir = replace_native_instance_ir_line(ir, "define i32 @main() {", "define i32 @adamas_spec_program() {")
            ir.gsub("@GC_malloc(", "@adamas_spec_counted_allocate(")
          end
          observe_native_instance_emission(source_root, output, mode: mode, report_enabled: true,
            transform_ir: transform, link_object: host, instance_optimization: optimization)
          executable = File.join(output, "bundle", "bin", "program")

          # Refusing request six traps in the ordinary program. A projected
          # program without the two local requests never reaches it.
          projected = placement == :projected
          successes = projected ? [0, 6] : [0]
          successes.each do |request|
            stdout = IO::Memory.new
            stderr = IO::Memory.new
            status = Process.run(executable, [request.to_s], clear_env: true, output: stdout, error: stderr)
            status.success?.should be_true, "#{mode} #{placement} request #{request} #{status}: #{stderr}"
            stdout.to_s.should eq(oracle[:stdout])
            stderr.to_s.should eq("heap requests #{projected ? 4 : 6}\n")
          end

          # The bridge constructor moves from request 4 to 3. The second
          # returned object moves from 6 to 4. Keep the host independent
          # of the plan's slot numbers and identify progress by actual IO.
          failures = projected ? {3 => "14\n", 4 => "14\n18\n"} : {4 => "14\n", 6 => "14\n18\n"}
          # Each local call must still make and check its own request before
          # publishing its result, even when its field read was forwarded.
          failures.merge!({2 => "", 5 => "14\n"}) if placement.in?({:ordinary, :forwarded})
          failures.each do |request, prefix|
            stdout = IO::Memory.new
            stderr = IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [request.to_s], output: stdout, error: stderr)
            status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{placement} request #{request} #{status}: #{stderr}"
            stdout.to_s.should eq(prefix)
            stderr.to_s.should eq("refusing heap request #{request}\n")
          end
        end
      end
    end
  end

  it "distinguishes clearing local heap roots from keeping them through collection" do
    source_root = NATIVE_INSTANCE_STACK_TRIAL
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
    oracle[:success].should be_true, oracle[:stderr]

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-heap-lifetime") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(source_root, "heap_lifetime.c"))
      variants = {
        retained:           {0, "", oracle[:stdout]},
        released:           {0, "", oracle[:stdout]},
        late_second_clear:  {7, "invalid root slot 4 before allocation 6\n", "14\n18\n"},
        hidden_second_root: {9, "released object in slot 4 survived collection\n", oracle[:stdout]},
        failed_allocation:  {nil, "", "14\n"},
      }
      {"debug", "release"}.each do |mode|
        variants.each do |variant, (exit_code, expected_error, expected_output)|
          output = File.join(scratch, "#{mode}-#{variant}")
          transform = ->(ir : String) do
            report = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!
            projection = report.method_placements.find!(&.escape.escape.no_escape?).root_projection.not_nil!
            projection.plan.same?(report.instance_plan).should be_true
            instrument_native_heap_root_lifetime(ir, projection, variant)
          end
          observe_native_instance_emission(source_root, output, mode: mode, report_enabled: true, transform_ir: transform, link_object: host)
          executable = File.join(output, "bundle", "bin", "program")
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          if variant == :failed_allocation
            status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, output: stdout, error: stderr)
            status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{variant} #{status}: #{stderr}"
          else
            args = variant == :retained ? ["retained"] : [] of String
            status = Process.run(executable, args, clear_env: true, output: stdout, error: stderr)
            status.exit_code?.should eq(exit_code), "#{mode} #{variant} #{status}: #{stderr}"
          end
          stdout.to_s.should eq(expected_output)
          stderr.to_s.should eq(expected_error)
        end
      end
    end
  end

  it "reads a stack copy while preserving the checked heap allocation and root" do
    source_root = NATIVE_INSTANCE_STACK_TRIAL
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
    oracle[:success].should be_true, oracle[:stderr]

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-stack-effects") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(source_root, "heap_lifetime.c"))
      variants = {
        intact:             {0, "", oracle[:stdout]},
        heap_receiver:      {11, "local receiver for slot 1 is outside the worker stack\n", ""},
        heap_field_read:    {0, "", oracle[:stdout]},
        skipped_collection: {10, "local allocation at slot 1 skipped probe collection\n", ""},
        released_root:      {7, "invalid root slot 1 before allocation 3\n", "14\n"},
      }
      {"debug", "release"}.each do |mode|
        variants.each do |variant, (exit_code, expected_error, expected_output)|
          output = File.join(scratch, "#{mode}-#{variant}")
          transform = ->(ir : String) do
            report = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!
            candidate = report.method_placements.find!(&.escape.escape.no_escape?)
            candidate.stack_proof_gaps.should eq(NATIVE_INSTANCE_PENDING_STACK_GAPS)
            projection = candidate.root_projection.not_nil!
            projection.plan.same?(report.instance_plan).should be_true
            instrument_native_stack_copy(ir, projection, variant)
          end
          observe_native_instance_emission(source_root, output, mode: mode, report_enabled: true, transform_ir: transform, link_object: host)
          executable = File.join(output, "bundle", "bin", "program")
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(executable, ["stack-copy"], clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(exit_code), "#{mode} #{variant} #{status}: #{stderr}"
          stdout.to_s.should eq(expected_output)
          stderr.to_s.should eq(expected_error)

          if variant == :heap_field_read
            stdout = IO::Memory.new
            stderr = IO::Memory.new
            status = Process.run(executable, ["stack-copy", "perturb"], clear_env: true, output: stdout, error: stderr)
            status.exit_code?.should eq(0), "#{mode} heap field mutant #{status}: #{stderr}"
            stdout.to_s.should eq(oracle[:stdout])
            stderr.to_s.should be_empty
          end
          next unless variant == :intact
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(executable, ["stack-copy", "perturb"], clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(0), "#{mode} perturb #{status}: #{stderr}"
          stdout.to_s.should eq("114\n118\n12\n38\n24\n")
          stderr.to_s.should be_empty
          {"fail-first" => "", "fail-second" => "14\n"}.each do |failure, prefix|
            stdout = IO::Memory.new
            stderr = IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: ["stack-copy", failure], output: stdout, error: stderr)
            status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{failure} #{status}: #{stderr}"
            stdout.to_s.should eq(prefix)
            stderr.to_s.should be_empty
          end
        end
      end
    end
  end

  it "refuses an allocated return that changes the constructor argument or returns another object" do
    fixture = File.read(File.join(NATIVE_INSTANCE_RETURN_ALLOCATION, "main.cr"))
    {
      {"::Counter.new(value)", "::Counter.new(value - 1)", "constructor argument requires"},
      {"    result\n", "    self\n", "return the local bound by the construction assignment"},
    }.each do |original, replacement, diagnostic|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-return-shape") do |scratch|
        source = File.join(scratch, "main.cr")
        File.write(source, fixture.sub(original, replacement))
        output = File.join(scratch, "output")
        result = native_instance_product_compiler(scratch).compile(
          root_path: source,
          output_directory: output,
          target: NATIVE_INSTANCE_PRODUCT_TARGET,
          mode: "debug",
        )
        result.compiled?.should be_false
        result.native_result.not_nil!.diagnostic.not_nil!.message.should contain(diagnostic)
        File.exists?(output).should be_false
      end
    end
  end

  it "checks all prior static root slots at each allocation and after the program thread exits" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-static-roots") do |scratch|
      source_root = File.join(__DIR__, "fixtures", "instance-bridge-gc")
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
      oracle[:success].should be_true
      oracle[:stdout].should eq("1\n")
      host = compile_native_instance_probe_host(scratch, File.join(source_root, "compiled_roots.c"))
      lost_first = "first object lost after collection\n"
      variants = {
        intact:                {0, ""},
        unregistered:          {0, ""},
        drop_store:            {7, lost_first},
        reuse_slot:            {7, lost_first},
        late_first_store:      {9, "invalid root slot 0 before allocation 2\n"},
        wrong_first_slot:      {9, "invalid root slot 0 before allocation 2\n"},
        late_second_store:     {9, "invalid root slot 1 before allocation 3\n"},
        duplicate_second_slot: {9, "invalid root slot 1 before allocation 3\n"},
      }

      {"debug", "release"}.each do |mode|
        variants.each do |variant, expected|
          expected_exit, expected_stderr = expected
          output = File.join(scratch, "#{mode}-#{variant}")
          transform = ->(ir : String) { instrument_native_static_roots(ir, variant) }
          observe_native_instance_emission(source_root, output, mode: mode, transform_ir: transform, link_object: host)

          stdout = IO::Memory.new
          stderr = IO::Memory.new
          executable = File.join(output, "bundle", "bin", "program")
          status = Process.run(executable, clear_env: true, output: stdout, error: stderr)
          status.exit_code?.should eq(expected_exit), "#{mode} #{variant} #{status}: #{stderr}"
          if expected_exit == 7
            stdout.to_s.should eq(oracle[:stdout])
          else
            stdout.to_s.should eq(oracle[:stdout] + "collection preserved 11 37\n")
          end
          stderr.to_s.should eq(expected_stderr)
        end
      end
    end
  end

  it "compiles the pinned multi-unit instance source and matches its executable oracle" do
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(NATIVE_INSTANCE_PRODUCT_FIXTURE)
    oracle[:success].should be_true
    oracle[:stdout].should eq("34\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-product") do |scratch|
      output = File.join(scratch, "output")
      result = native_instance_product_compiler(NATIVE_INSTANCE_PRODUCT_FIXTURE).compile(
        root_path: File.join(NATIVE_INSTANCE_PRODUCT_FIXTURE, "main.cr"),
        output_directory: output,
        target: NATIVE_INSTANCE_PRODUCT_TARGET,
        mode: "debug",
      )
      unless result.compiled?
        diagnostic = native_instance_failure_detail(result)
        raise "ProductCompiler declined the pinned instance fixture: #{diagnostic}"
      end
      native = result.native_result.not_nil!
      native.success?.should be_true
      native.executable_path.should eq(File.join(output, "bundle", "bin", "program"))

      executable = native.executable_path.not_nil!
      collector = File.join(output, "bundle", "lib", "libgc.1.dylib")
      File.file?(executable).should be_true
      File.file?(collector).should be_true
      AdamasV2::SpecSupport::NativeInstanceBridge.verify_strict_signature(executable)[:success].should be_true
      AdamasV2::SpecSupport::NativeInstanceBridge.verify_strict_signature(collector)[:success].should be_true

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      status = Process.run(executable, [] of String, output: stdout, error: stderr)
      status.exit_code.should eq(oracle[:exit_code])
      status.success?.should be_true
      stdout.to_s.should eq(oracle[:stdout])
      stderr.to_s.should eq("")
      Dir.glob(File.join(output, "**", "*.bc")).should be_empty
      Dir.glob(File.join(output, "**", "*.o")).should be_empty
      Dir.glob(File.join(output, "**", "work")).should be_empty
    end
  end

  it "publishes the nested executable through an owned symlinked output parent" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-symlink-parent") do |scratch|
      real_parent = File.join(scratch, "real-parent")
      FileUtils.mkdir_p(real_parent)
      linked_parent = File.join(scratch, "linked-parent")
      File.symlink(real_parent, linked_parent)
      output = File.join(linked_parent, "output")
      result = native_instance_product_compiler(NATIVE_INSTANCE_PRODUCT_FIXTURE).compile(
        root_path: File.join(NATIVE_INSTANCE_PRODUCT_FIXTURE, "main.cr"),
        output_directory: output,
        target: NATIVE_INSTANCE_PRODUCT_TARGET,
        mode: "debug",
      )
      unless result.compiled?
        diagnostic = native_instance_failure_detail(result)
        raise "ProductCompiler declined the symlink-parent instance fixture: #{diagnostic}"
      end
      executable = result.native_result.not_nil!.executable_path.not_nil!
      executable.should eq(File.join(output, "bundle", "bin", "program"))
      File.file?(executable).should be_true
    end
  end

  it "tracks renamed owners, multiple objects, call order, and alias identity against Pin" do
    cases = {
      File.join(NATIVE_INSTANCE_DISCRIMINATOR_ROOT, "renamed"),
      File.join(NATIVE_INSTANCE_DISCRIMINATOR_ROOT, "reordered"),
      File.join(NATIVE_INSTANCE_DISCRIMINATOR_ROOT, "alias-first"),
      File.join(NATIVE_INSTANCE_DISCRIMINATOR_ROOT, "alias-second"),
    }
    cases.each_with_index do |source_root, fixture_index|
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source_root)
      oracle[:success].should be_true
      {"debug", "release"}.each do |mode|
        label = "#{fixture_index}-#{mode}"
        AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-owner-#{label}") do |scratch|
          output = File.join(scratch, "output")
          result = native_instance_product_compiler(source_root).compile(
            root_path: File.join(source_root, "main.cr"),
            output_directory: output,
            target: NATIVE_INSTANCE_PRODUCT_TARGET,
            mode: mode,
          )
          unless result.compiled?
            diagnostic = native_instance_failure_detail(result)
            raise "ProductCompiler declined discriminator fixture #{label}: #{diagnostic}"
          end
          executable = result.native_result.not_nil!.executable_path.not_nil!
          executable.should eq(File.join(output, "bundle", "bin", "program"))
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(executable, [] of String, output: stdout, error: stderr)
          status.exit_code.should eq(oracle[:exit_code])
          status.success?.should be_true
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should eq("")
          File.file?(File.join(output, "bundle", "lib", "libgc.1.dylib")).should be_true
          Dir.glob(File.join(output, "**", "*.bc")).should be_empty
          Dir.glob(File.join(output, "**", "*.o")).should be_empty
          Dir.glob(File.join(output, "**", "work")).should be_empty
        end
      end
    end
  end

  {"alias-first" => [0, 1, 0], "alias-second" => [1, 1, 0]}.each do |name, receiver_ids|
    it "reports sealed receiver facts at the emission handoff for #{name}" do
      source_root = File.join(NATIVE_INSTANCE_DISCRIMINATOR_ROOT, name)
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-handoff-#{name}") do |scratch|
        baseline = observe_native_instance_emission(source_root, File.join(scratch, "baseline"))
        observed = observe_native_instance_emission(source_root, File.join(scratch, "observed"), report_enabled: true)
        marked = observe_native_instance_emission(source_root, File.join(scratch, "marked"), report_enabled: true, add_metadata: true)
        release = observe_native_instance_emission(source_root, File.join(scratch, "release"), mode: "release")

        baseline.report.should be_nil
        release.report.should be_nil
        baseline_input = baseline.assembler_input.not_nil!
        observed.assembler_input.should eq(baseline_input)
        marked.report.should_not be_nil
        marked.assembler_input.should_not eq(baseline_input)
        marked.assembler_input.should eq(baseline_input + AdamasV2::SpecSupport::NativeInstanceEmissionObservation::METADATA)
        release.assembler_input.should eq(baseline_input)

        report = observed.report.not_nil!
        report.receivers.map(&.receiver_object_id).should eq(receiver_ids)
        report.escape_by_allocation.should eq({0 => :unknown, 1 => :unknown})
        report.manifest_sha256.should eq(Digest::SHA256.hexdigest(File.read(NATIVE_INSTANCE_PRODUCT_ROOT)))

        method_path = File.join(source_root, "vault", "unit.cr")
        root_path = File.join(source_root, "main.cr")
        report.source_units.map(&.uri).should eq([method_path, root_path])
        report.receivers.map do |receiver|
          receiver.call_source.source_ref.unit_key.should eq(report.source_units.last)
          call = report.source_snapshot.resolve(receiver.call_source)
          call.name.should eq("bump")
          receiver.method_declaration.source_ref.unit_key.should eq(report.source_units.first)
          report.source_snapshot.resolve(receiver.method_declaration).name.should eq("bump")
          report.source_snapshot.tree_for(receiver.call_source.source_ref.unit_key).resolve(call.children.first).name
        end.should eq(["shared_unit", "right_unit", "left_unit"])
      end
    end
  end

  {"self" => {0, "12\n"}, "other" => {1, "38\n"}}.each do |returned, expectation|
    it "passes a source reference returned from #{returned} to the next receiver call" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-reference-#{returned}") do |scratch|
        expected_id, expected_line = expectation
        write_native_reference_project(scratch, returned, <<-CRYSTAL)
          first = Counter.new(11)
          second = Counter.new(37)
          chosen = first.forward(second)
          shared = chosen
          puts(shared.bump(1))
          twice = first.forward(shared)
          puts(twice.bump(1))
          CRYSTAL
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(scratch)
        oracle[:success].should be_true
        oracle[:stdout].should eq(expected_line * 2)

        baseline = observe_native_instance_emission(scratch, File.join(scratch, "baseline"))
        baseline.report.should be_nil
        {"debug", "release"}.each do |mode|
          output = File.join(scratch, mode)
          observation = observe_native_instance_emission(scratch, output, mode: mode, report_enabled: true)
          report = observation.report.not_nil!
          predicted_stdout = String.build do |stdout|
            report.program.invocations.zip(report.receivers).each do |invocation, receiver|
              if invocation.method_ir.method.result_type.kind.int32?
                stdout.puts(receiver.origin.allocation.not_nil!.as(AdamasV2::ProjectNativeInstanceConstructInstruction).initial_value.as(Int32) + invocation.argument.as(Int32))
              end
            end
          end

          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), output: stdout, error: stderr)
          status.success?.should be_true
          stdout.to_s.should eq(predicted_stdout)
          predicted_stdout.should eq(oracle[:stdout])
          stderr.to_s.should be_empty

          ir = observation.assembler_input.not_nil!
          ir.should eq(baseline.assembler_input)
          ir.should contain("@instance_roots = internal global [2 x ptr]")
          ir.should contain("%value_0 = call ptr @instance_method_0(ptr %receiver_0, ptr %argument_0)")
          ir.should contain("%value_1 = call i32 @instance_method_1(ptr %value_0, i32 1)")
          ir.should contain("%value_2 = call ptr @instance_method_0(ptr %receiver_2, ptr %value_0)")
          ir.should contain("%value_3 = call i32 @instance_method_1(ptr %value_2, i32 1)")
          ir.should contain(returned == "self" ? "ret ptr %receiver" : "ret ptr %argument")

          report.receivers.map(&.receiver_object_id).should eq([0, expected_id, 0, expected_id])
          report.escape_by_allocation.should eq({0 => :unknown, 1 => :unknown})
          report.source_snapshot.resolve(report.receivers.last.origin.allocation.not_nil!.call_source).name.should eq("new")

          root_call, short_call, _, long_call = report.program.invocations
          expect_raises(ArgumentError, "reference return must preserve the exact source formal") do
            root_call.method_ir.with_swapped_reference_return_for_spec
          end

          expected_transfers = returned == "self" ? [2] : [2, 0]
          budget = expected_transfers.size
          short_first = AdamasV2::ProjectNativeInstanceReferenceFlow.new(report.program)
          limited = short_first.origin_of_receiver(long_call, max_transfers: budget - 1)
          limited.unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::BudgetExhausted)
          limited.transfers.map(&.result_id).should eq(expected_transfers.first(budget - 1))
          limited.allocation.should be_nil
          short_origin = short_first.origin_of_receiver(short_call, max_transfers: 1)
          long_origin = short_first.origin_of_receiver(long_call, max_transfers: budget)

          long_first = AdamasV2::ProjectNativeInstanceReferenceFlow.new(report.program)
          long_first.origin_of_receiver(long_call, max_transfers: budget).should eq(long_origin)
          long_first.origin_of_receiver(short_call, max_transfers: 1).should eq(short_origin)
          long_first.origin_of_receiver(long_call, max_transfers: budget - 1).should eq(limited)
          long_first.origin_of_receiver(root_call, max_transfers: 0).allocation.not_nil!.logical_object_id.should eq(0)
          long_origin.transfers.map(&.result_id).should eq(expected_transfers)
          long_origin.transfers.map do |transfer|
            report.source_snapshot.resolve(transfer.call_source).name.should eq("forward")
            report.source_snapshot.resolve(transfer.return_source).name
          end.should eq([returned] * budget)
        end
      end
    end
  end

  {
    {"result used as Int32", "self", "first = Counter.new(11)\nputs(first.forward(first))", "instance call must produce Int32 here"},
    {"Int32 argument", "self", "first = Counter.new(11)\nchosen = first.forward(1)\nputs(chosen.bump(1))", "reference argument must name an object of ::Counter"},
    {
      "different nominal argument",
      "self",
      <<-CRYSTAL,
        class OtherCounter
          def initialize(@value : ::Int32)
          end
        end
        first = Counter.new(11)
        second = OtherCounter.new(37)
        chosen = first.forward(second)
        puts(chosen.bump(1))
        CRYSTAL
      "reference argument must name an object of ::Counter",
    },
    {"allocation in method body", "Counter.new(11)", "first = Counter.new(11)\nchosen = first.forward(first)\nputs(chosen.bump(1))", "reference-forwarding methods must return self or the exact reference parameter"},
  }.each do |label, returned, main, message|
    it "refuses a native reference call with #{label}" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-reference-refusal") do |scratch|
        write_native_reference_project(scratch, returned, main)
        output = File.join(scratch, "output")
        result = native_instance_product_compiler(scratch).compile(
          root_path: File.join(scratch, "main.cr"),
          output_directory: output,
          target: NATIVE_INSTANCE_PRODUCT_TARGET,
          mode: "debug",
        )
        result.compiled?.should be_false
        result.native_result.not_nil!.diagnostic.not_nil!.message.should contain(message)
        File.exists?(output).should be_false
      end
    end
  end

  it "refuses selected instance compilation when the runtime profile has drifted" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-profile-drift") do |scratch|
      manifest = File.join(scratch, "toolchain-manifest.json")
      stale = File.read(NATIVE_INSTANCE_PRODUCT_ROOT).sub(
        "\"profile_id\": \"bdwgc-8.2.12-scanned-instance-v1\"",
        "\"profile_id\": \"stale-bdwgc-profile\"",
      )
      stale.should_not eq(File.read(NATIVE_INSTANCE_PRODUCT_ROOT))
      File.write(manifest, stale)
      output = File.join(scratch, "output")
      result = native_instance_product_compiler(NATIVE_INSTANCE_PRODUCT_FIXTURE, manifest: manifest).compile(
        root_path: File.join(NATIVE_INSTANCE_PRODUCT_FIXTURE, "main.cr"),
        output_directory: output,
        target: NATIVE_INSTANCE_PRODUCT_TARGET,
        mode: "debug",
      )
      result.snapshot.readiness.ready_for_semantic_phase?.should be_true
      result.compiled?.should be_false
      result.native_result.not_nil!.diagnostic.not_nil!.message.should contain("unsupported native instance runtime profile")
      File.exists?(output).should be_false
      Dir.glob(File.join(scratch, ".output.adamas-native-*")).should be_empty
    end
  end

  it "rejects absolute, parent-traversing, and outside-stage artifact paths" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-path-guards") do |scratch|
      stage = File.join(scratch, "stage")
      FileUtils.mkdir_p(stage)
      AdamasV2::NativeInstanceArtifactPaths.resolve_relative(stage, "bundle/bin/program").should eq(File.join(stage, "bundle/bin/program"))
      AdamasV2::NativeInstanceArtifactPaths.resolve_relative(stage, "/tmp/outside/program").should be_nil
      AdamasV2::NativeInstanceArtifactPaths.resolve_relative(stage, "../outside/program").should be_nil
      AdamasV2::NativeInstanceArtifactPaths.resolve_relative(stage, "bundle/../../outside/program").should be_nil

      outside = File.join(scratch, "outside")
      FileUtils.mkdir_p(outside)
      AdamasV2::NativeInstanceArtifactPaths.relative_from_backend(stage, File.join(outside, "program")).should be_nil
      AdamasV2::NativeInstanceArtifactPaths.relative_from_backend(stage, "/tmp/../outside/program").should be_nil
    end
  end

  it "matches Pin for wrapping overflow" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-overflow") do |scratch|
      wrapping_project = File.join(scratch, "wrapping")
      FileUtils.mkdir_p(wrapping_project)
      File.write(File.join(wrapping_project, "main.cr"), <<-CRYSTAL)
        class Counter
          def initialize(@value : ::Int32)
          end

          def add(delta : ::Int32) : ::Int32
            @value &+ delta
          end
        end

        counter = Counter.new(2147483647)
        puts(counter.add(1))
        CRYSTAL
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(wrapping_project)
      oracle[:success].should be_true
      oracle[:stdout].should eq("-2147483648\n")
      wrapping_output = File.join(scratch, "wrapping-output")
      wrapping = native_instance_product_compiler(wrapping_project).compile(
        root_path: File.join(wrapping_project, "main.cr"),
        output_directory: wrapping_output,
        target: NATIVE_INSTANCE_PRODUCT_TARGET,
        mode: "debug",
      )
      unless wrapping.compiled?
        diagnostic = native_instance_failure_detail(wrapping)
        raise "ProductCompiler refused wrapping instance program: #{diagnostic}"
      end
      wrapping_executable = wrapping.native_result.not_nil!.executable_path.not_nil!
      wrapping_stdout = IO::Memory.new
      wrapping_stderr = IO::Memory.new
      wrapping_status = Process.run(wrapping_executable, [] of String, output: wrapping_stdout, error: wrapping_stderr)
      wrapping_status.success?.should be_true
      wrapping_status.exit_code.should eq(oracle[:exit_code])
      wrapping_stdout.to_s.should eq(oracle[:stdout])
      wrapping_stderr.to_s.should eq("")
    end
  end

  it "matches Pin for binary Int32 wrapping subtraction in debug and release" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-wrapping-subtraction") do |scratch|
      project = File.join(scratch, "project")
      FileUtils.mkdir_p(project)
      File.write(File.join(project, "main.cr"), <<-CRYSTAL)
        class Counter
          def initialize(@value : ::Int32)
          end

          def subtract(delta : ::Int32) : ::Int32
            @value &- delta
          end
        end

        low = Counter.new(-2147483648)
        high = Counter.new(2147483647)
        puts(low.subtract(1))
        puts(high.subtract(-1))
        CRYSTAL

      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true
      oracle[:exit_code].should eq(0)
      oracle[:stdout].should eq("2147483647\n-2147483648\n")

      {"debug", "release"}.each do |mode|
        output = File.join(scratch, "output-#{mode}")
        result = native_instance_product_compiler(project).compile(
          root_path: File.join(project, "main.cr"),
          output_directory: output,
          target: NATIVE_INSTANCE_PRODUCT_TARGET,
          mode: mode,
        )
        unless result.compiled?
          diagnostic = native_instance_failure_detail(result)
          raise "ProductCompiler refused binary wrapping subtraction in #{mode}: #{diagnostic}"
        end

        executable = result.native_result.not_nil!.executable_path.not_nil!
        collector = File.join(output, "bundle", "lib", "libgc.1.dylib")
        File.file?(executable).should be_true
        File.file?(collector).should be_true
        AdamasV2::SpecSupport::NativeInstanceBridge.verify_strict_signature(executable)[:success].should be_true
        AdamasV2::SpecSupport::NativeInstanceBridge.verify_strict_signature(collector)[:success].should be_true

        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(executable, [] of String, output: stdout, error: stderr)
        status.success?.should be_true
        status.exit_code.should eq(oracle[:exit_code])
        stdout.to_s.should eq(oracle[:stdout])
        stderr.to_s.should eq("")
        Dir.glob(File.join(output, "**", "*.bc")).should be_empty
        Dir.glob(File.join(output, "**", "*.o")).should be_empty
      end
    end
  end

  it "runs the actual CLI with the pinned profile and publishes its nested executable" do
    pin_src, pin_lib = AdamasV2::SpecSupport::NativeInstanceBridge.pinned_roots
    pin_source_root = File.realpath(File.expand_path("..", pin_src))
    crystal = File.join(pin_source_root, ".build", "crystal")
    repo_root = File.realpath(File.expand_path("../..", __DIR__))
    cli = File.join(repo_root, "bin", "adamas-v2.cr")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(NATIVE_INSTANCE_PRODUCT_FIXTURE)
    oracle[:success].should be_true

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-cli") do |scratch|
      {"debug", "release"}.each do |mode|
        output = File.join(scratch, "output-#{mode}")
        arguments = [
          "run", cli, "--",
          "--project-root", NATIVE_INSTANCE_PRODUCT_FIXTURE,
          "--source", "main.cr",
          "--output-dir", output,
          "--toolchain-manifest", NATIVE_INSTANCE_PRODUCT_ROOT,
          "--target", NATIVE_INSTANCE_PRODUCT_TARGET,
          "--mode", mode,
          "--pinned-crystal-authority", AdamasV2::SpecSupport::NativeInstanceBridge::PINNED_AUTHORITY,
          "--pinned-crystal-src-root", pin_src,
          "--pinned-crystal-lib-root", pin_lib,
        ]
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(crystal, arguments, chdir: repo_root, output: stdout, error: stderr)
        status.success?.should be_true, stderr.to_s
        response = JSON.parse(stdout.to_s)
        response["status"].as_s.should eq("compiled")
        executable = response["executable_path"].as_s
        executable.should eq(File.join(output, "bundle", "bin", "program"))
        File.file?(executable).should be_true
        collector = File.join(output, "bundle", "lib", "libgc.1.dylib")
        File.file?(collector).should be_true
        AdamasV2::SpecSupport::NativeInstanceBridge.verify_strict_signature(executable)[:success].should be_true
        AdamasV2::SpecSupport::NativeInstanceBridge.verify_strict_signature(collector)[:success].should be_true
        native_stdout = IO::Memory.new
        native_stderr = IO::Memory.new
        native_status = Process.run(executable, [] of String, output: native_stdout, error: native_stderr)
        native_status.success?.should be_true
        native_status.exit_code.should eq(oracle[:exit_code])
        native_stdout.to_s.should eq(oracle[:stdout])
        native_stderr.to_s.should eq("")
        Dir.glob(File.join(output, "**", "*.bc")).should be_empty
        Dir.glob(File.join(output, "**", "*.o")).should be_empty
        Dir.glob(File.join(output, "**", "work")).should be_empty
      end
    end
  end

  it "refuses selected constructor programs without a profile or required output" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-terminal-refusal") do |scratch|
      no_profile_output = File.join(scratch, "no-profile-output")
      no_profile = native_instance_product_compiler(NATIVE_INSTANCE_PRODUCT_FIXTURE, pinned: false).compile(
        root_path: File.join(NATIVE_INSTANCE_PRODUCT_FIXTURE, "main.cr"),
        output_directory: no_profile_output,
        target: NATIVE_INSTANCE_PRODUCT_TARGET,
        mode: "debug",
      )
      no_profile.snapshot.readiness.ready_for_semantic_phase?.should be_true
      no_profile.compiled?.should be_false
      no_profile.native_result.not_nil!.diagnostic.not_nil!.message.should contain("selected instance program requires the pinned Crystal source profile")
      File.exists?(no_profile_output).should be_false

      malformed_project = File.join(scratch, "constructor-only")
      FileUtils.mkdir_p(malformed_project)
      File.write(File.join(malformed_project, "main.cr"), <<-CRYSTAL)
        class Counter
          def initialize(@value : ::Int32)
          end

          def increment(delta : ::Int32) : ::Int32
            @value + delta
          end
        end

        counter = Counter.new(1)
        CRYSTAL
      malformed_output = File.join(scratch, "malformed-output")
      malformed = native_instance_product_compiler(malformed_project).compile(
        root_path: File.join(malformed_project, "main.cr"),
        output_directory: malformed_output,
        target: NATIVE_INSTANCE_PRODUCT_TARGET,
        mode: "debug",
      )
      malformed.snapshot.readiness.ready_for_semantic_phase?.should be_true
      malformed.compiled?.should be_false
      malformed.native_result.not_nil!.diagnostic.not_nil!.message.should contain("selected instance program refused source")
      File.exists?(malformed_output).should be_false
      Dir.glob(File.join(scratch, ".malformed-output.adamas-native-*")).should be_empty
    end
  end

  it "keeps the existing graph route available without an instance profile" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-graph-control") do |scratch|
      project = File.join(scratch, "project")
      FileUtils.mkdir_p(project)
      File.write(File.join(project, "main.cr"), <<-CRYSTAL)
        def plus_one(value : ::Int32)
          value + 1
        end

        plus_one(41)
        CRYSTAL
      output = File.join(scratch, "output")
      result = native_instance_product_compiler(project, pinned: false).compile(
        root_path: File.join(project, "main.cr"),
        output_directory: output,
        target: NATIVE_INSTANCE_PRODUCT_TARGET,
        mode: "debug",
      )
      result.snapshot.readiness.ready_for_semantic_phase?.should be_true
      result.compiled?.should be_true, result.native_result.try { |native| native.diagnostic.try(&.message) }
      executable = result.native_result.not_nil!.executable_path.not_nil!
      executable.should eq(File.join(output, "program"))
      status = Process.run(executable)
      status.success?.should be_true
    end
  end

  it "refuses selected runtime target drift without creating an output" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-target-drift") do |scratch|
      manifest = File.join(scratch, "toolchain-manifest.json")
      stale = File.read(NATIVE_INSTANCE_PRODUCT_ROOT).sub(
        "\"normalized_llvm_triple\": \"arm64-apple-macosx26.0.0\"",
        "\"normalized_llvm_triple\": \"x86_64-apple-macosx26.0.0\"",
      )
      stale.should_not eq(File.read(NATIVE_INSTANCE_PRODUCT_ROOT))
      File.write(manifest, stale)

      output = File.join(scratch, "output")
      result = native_instance_product_compiler(NATIVE_INSTANCE_PRODUCT_FIXTURE, manifest: manifest).compile(
        root_path: File.join(NATIVE_INSTANCE_PRODUCT_FIXTURE, "main.cr"),
        output_directory: output,
        target: NATIVE_INSTANCE_PRODUCT_TARGET,
        mode: "release",
      )
      result.snapshot.readiness.ready_for_semantic_phase?.should be_true
      result.compiled?.should be_false
      result.native_result.not_nil!.diagnostic.not_nil!.message.should contain("selected instance runtime or target facts were rejected")
      File.exists?(output).should be_false
      Dir.glob(File.join(scratch, ".output.adamas-native-*")).should be_empty
    end
  end

  it "reports an existing destination before instance lowering and preserves its contents" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-preserve-output") do |scratch|
      project = File.join(scratch, "constructor-only")
      FileUtils.mkdir_p(project)
      File.write(File.join(project, "main.cr"), <<-CRYSTAL)
        class Counter
          def initialize(@value : ::Int32)
          end

          def increment(delta : ::Int32) : ::Int32
            @value + delta
          end
        end

        counter = Counter.new(1)
        CRYSTAL
      output = File.join(scratch, "output")
      FileUtils.mkdir_p(output)
      marker = File.join(output, "previous-release.txt")
      File.write(marker, "previous output remains")
      result = native_instance_product_compiler(project).compile(
        root_path: File.join(project, "main.cr"),
        output_directory: output,
        target: NATIVE_INSTANCE_PRODUCT_TARGET,
        mode: "debug",
      )
      result.snapshot.readiness.ready_for_semantic_phase?.should be_true
      result.compiled?.should be_false
      result.native_result.not_nil!.diagnostic.not_nil!.message.should contain("native output destination already exists")
      File.read(marker).should eq("previous output remains")
      Dir.glob(File.join(scratch, ".output.adamas-native-*")).should be_empty
    end
  end

  it "runs a reference retained by a typed instance field" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-retention") do |scratch|
      fixture = File.join(__DIR__, "fixtures/instance-bridge-retention/main.cr")
      source = File.read(fixture)
      {"first" => "12\n", "second" => "38\n"}.each_with_index do |(selected, expected), selected_id|
        project = File.join(scratch, selected)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source.sub("selected = second", "selected = #{selected}"))
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)
        baseline = observe_native_instance_emission(project, File.join(scratch, "#{selected}-baseline"))

        %w(debug release).each do |mode|
          output = File.join(scratch, "#{selected}-#{mode}")
          observation = observe_native_instance_emission(project, output, mode, report_enabled: true)
          ir = observation.assembler_input.not_nil!
          ir.should eq(baseline.assembler_input)
          ir.should contain("type { i32, ptr }")
          ir.should contain("store ptr %constructor_argument_2, ptr %constructor_field_2_0, align 8")

          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(File.join(output, "bundle", "bin", "program"), output: stdout, error: stderr)
          status.success?.should be_true, stderr.to_s
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should be_empty

          report = observation.report.not_nil!
          report.field_retentions.map(&.size).should eq([0, 0, 1])
          program = report.program
          flow = AdamasV2::ProjectNativeInstanceReferenceFlow.new(program)
          program.constructions.map { |allocation| flow.field_retention(allocation, max_operations: 1).state }.should eq([
            AdamasV2::ProjectNativeInstanceEffectState::KnownAbsent,
            AdamasV2::ProjectNativeInstanceEffectState::KnownAbsent,
            AdamasV2::ProjectNativeInstanceEffectState::KnownPresent,
          ])
          constructions = program.constructions
          holder = constructions.last
          retained = constructions[selected_id]
          plan = report.instance_plan
          plan.class_for(retained.klass.type_key).reference_fields.should be_empty
          plan.class_for(holder.klass.type_key).reference_fields.should eq([
            AdamasV2::ProjectNativeInstanceReferenceField.new(holder.klass.fields.first, 8_u64),
          ])
          witness = report.field_retentions.last.first.witness.not_nil!
          write = holder.initializer.field_writes.first
          witness.should eq(AdamasV2::ProjectNativeInstanceFieldRetention.new(holder, retained, write, write.value_id))
          report.source_snapshot.resolve(holder.argument_source).name.should eq("selected")
          report.source_snapshot.resolve(witness.write.field.declaration).name.should eq("item")
          report.receivers.map(&.receiver_object_id).should eq([2, selected_id])
          report.escape_by_allocation.should eq({0 => :unknown, 1 => :unknown, 2 => :unknown})

          item, bump = program.invocations
          origin = report.receivers.last.origin
          origin.transfers.map(&.field_retention).should eq([witness])
          origin.transfers.first.return_source.should eq(item.method_ir.operations.last.source)
          report.source_snapshot.resolve(origin.transfers.first.return_source).name.should eq("@item")
          field_query = report.method_taints.find! { |summary| summary.scope == item.method_ir.method.declaration }
          field_query.field_read_state.should eq(AdamasV2::ProjectNativeInstanceEffectState::KnownPresent)

          flow.field_retention(holder, max_operations: 0).unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::BudgetExhausted)
          flow.field_retention(holder, max_operations: 1).should eq(report.field_retentions.last.first)
          flow.origin_of_receiver(bump, max_transfers: 1).should eq(origin)
          flow.origin_of_receiver(bump, max_transfers: 0).unknown_reason.should eq(AdamasV2::ProjectNativeInstanceReferenceUnknown::BudgetExhausted)
          flow.origin_of_receiver(bump, max_transfers: 1).should eq(origin)

          program.with_retention_operand_for_spec(selected_id).constructions.last.initial_value.should eq(AdamasV2::ProjectNativeInstanceRootRef.new(selected_id))
          expect_raises(ArgumentError, "constructor operand differs from its exact source value or field type") do
            program.with_retention_operand_for_spec(1 - selected_id)
          end
        end
      end
    end
  end

  it "refuses a reference field initializer outside the exact construction profile" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-retention-refusal") do |scratch|
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-retention/main.cr"))
      other_class = <<-CRYSTAL
        class OtherCounter
          def initialize(@value : ::Int32)
          end
        end

        CRYSTAL
      {
        "nominal" => other_class + source.sub("second = Counter.new(37)", "second = OtherCounter.new(37)"),
        "result"  => source.sub("puts(kept.bump(1))", "another = Holder.new(kept)"),
      }.each do |label, candidate|
        project = File.join(scratch, label)
        Dir.mkdir(project)
        root_path = File.join(project, "main.cr")
        File.write(root_path, candidate)
        output = File.join(scratch, "#{label}-output")
        result = native_instance_product_compiler(project).compile(
          root_path: root_path,
          output_directory: output,
          target: NATIVE_INSTANCE_PRODUCT_TARGET,
          mode: "debug",
        )
        result.compiled?.should be_false
        result.native_result.not_nil!.diagnostic.not_nil!.message.should contain("reference initializer argument must name a previously constructed ::Counter local")
        File.exists?(output).should be_false
      end
    end
  end

  it "traces the emitted strong reference field after direct roots are cleared" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-retention-gc") do |scratch|
      project = File.join(__DIR__, "fixtures/instance-bridge-retention")
      host = compile_native_instance_probe_host(scratch, File.join(project, "compiled_roots.c"))
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observe_native_instance_emission(
          project, output, mode,
          transform_ir: ->(ir : String) { expose_native_root_slots(ir) },
          link_object: host,
        )
        executable = File.join(output, "bundle", "bin", "program")
        {"intact"        => {0, "38\nretained 37\n", ""},
         "atomic-holder" => {7, "38\n", "retained object lost after collection\n"}}.each do |scenario, (code, expected_stdout, expected_stderr)|
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(executable, [scenario], output: stdout, error: stderr)
          status.exit_code?.should eq(code), "#{mode} #{scenario} #{status}: #{stderr}"
          stdout.to_s.should eq(expected_stdout)
          stderr.to_s.should eq(expected_stderr)
        end
      end
    end
  end

  it "compiles checked overflow operations and reports a nonzero runtime result" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-instance-checked-overflow") do |scratch|
      project = File.join(scratch, "checked")
      FileUtils.mkdir_p(project)
      File.write(File.join(project, "main.cr"), <<-CRYSTAL)
        class Counter
          def initialize(@value : ::Int32)
          end

          def add(delta : ::Int32) : ::Int32
            @value + delta
          end
        end

        counter = Counter.new(2147483647)
        puts(counter.add(1))
        CRYSTAL
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      output = File.join(scratch, "output")
      result = native_instance_product_compiler(project).compile(
        root_path: File.join(project, "main.cr"),
        output_directory: output,
        target: NATIVE_INSTANCE_PRODUCT_TARGET,
        mode: "debug",
      )
      result.compiled?.should be_true, result.native_result.try { |native| native.diagnostic.try(&.message) }
      executable = result.native_result.not_nil!.executable_path.not_nil!
      status = AdamasV2::SpecSupport::NativeCrashReport.run(executable)
      status.success?.should be_false
      status.exit_code?.should_not eq(0)
    end
  end
end

private def expected_factory_getter_ir(original : String, plan, forwards) : String
  expected = original
  forwards.each do |read, reference|
    slot = case reference
           when AdamasV2::ProjectNativeInstanceRootRef
             plan.construction_root_slot(reference.slot)
           when AdamasV2::ProjectNativeInstanceResultRef
             plan.invocation_result_root_slot(reference.value_id).not_nil!
           else
             raise "Unexpected forwarded reference"
           end
    id = read.result_id
    getter = plan.method_symbol(read.method_ir)
    pair = /  %receiver_#{id} = load volatile ptr, ptr %root_slot_[0-9]+\n  %value_#{id} = call ptr @#{getter}\(ptr %receiver_#{id}, i32 0\)\n/
    expected.scan(pair).size.should eq(1)
    expected = expected.sub(pair, "  %value_#{id} = load volatile ptr, ptr %root_slot_#{slot}\n")
  end
  expected
end

private def assert_factory_getter_ir_delta(original : String, ir : String, plan, forwards)
  # All remaining calls, stores, roots and failure edges must be unchanged.
  ir.should eq(expected_factory_getter_ir(original, plan, forwards))
end

# Select from the fixture's source contract independently of the emitted IR.
private def expected_projected_calls(expected : String, plan, returns : Hash(String, Symbol)) : String
  start = expected.index("define i32 @main() {").not_nil!
  finish = expected.index("\n}", start).not_nil! + 2
  main = expected.byte_slice(start, finish - start)
  plan.program.invocations.each do |call|
    next unless operand = returns[call.method_ir.method.name]?
    id = call.result_id
    symbol = plan.method_symbol(call.method_ir)
    # Preserve both operand loads, including the discarded operand's root.
    invocation = /  %value_#{id} = call ptr @#{symbol}\(ptr (%\w+), ptr (%\w+)\)\n/
    main.scan(invocation).size.should eq(1)
    match = main.match(invocation).not_nil!
    selected = operand == :self ? match[1] : match[2]
    main = main.sub(invocation, "").gsub(/%value_#{id}\b/, selected)
  end
  expected.byte_slice(0, start) + main + expected.byte_slice(finish, expected.bytesize - finish)
end

describe "ProductCompiler factory field forwarding" do
  it "rejects mismatched factory arguments and writes before publication" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-factory-fields/main.cr"))
    {
      {"factory.fresh(first_payload)", "factory.fresh(factory)", "reference argument must name an object of ::Payload"},
      {"::Holder.new(other, 17)", "::Holder.new(17, 17)", "constructor argument requires"},
      {"::Holder.new(other, 17)", "::Holder.new(other, other)", "constructor argument requires"},
      {"::Holder.new(other, 17)", "::Holder.new(other)", "constructor arguments must match the sealed initializer formals"},
      {"::Holder.new(other, 17)", "::Holder.new(other, 2147483648)", "constructor literal must fit Int32"},
      {"::Holder.new(other, 17)", "::Payload.new(other, 17)", "requires an exact constructor of a known class"},
    }.each do |original, replacement, diagnostic|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-factory-refusal") do |scratch|
        root = File.join(scratch, "main.cr")
        File.write(root, template.sub(original, replacement))
        output = File.join(scratch, "out")
        result = native_instance_product_compiler(scratch).compile(
          root_path: root, output_directory: output, target: NATIVE_INSTANCE_PRODUCT_TARGET, mode: "debug",
        )
        result.compiled?.should be_false, replacement
        result.native_result.not_nil!.diagnostic.not_nil!.message.should contain(diagnostic)
        File.exists?(output).should be_false
      end
    end
  end

  it "forwards a later constructor's self link and argument from the selected factory result" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-selected-factory")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("29\n29\n12\n72\n23\n13\n74\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-selected-factory") do |scratch|
      %w(debug release).each do |mode|
        original = nil
        {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true, instance_optimization: optimization)
          native_reference_program_output(output).should eq(oracle[:stdout])
          ir = observed.assembler_input.not_nil!
          plan = observed.report.not_nil!.instance_plan
          plan.root_slot_count.should eq(7)
          plan.program.returned_allocations.map { |object| plan.invocation_result_root_slot(object.invocation.result_id) }.should eq([4, 6])
          if optimization.direct?
            original = ir
          else
            forwards = AdamasV2::NativeInstanceOptimizationSchedule.reference_forwards(plan, optimization)
            forwards.size.should eq(6)
            assert_factory_getter_ir_delta(original.not_nil!, ir, plan, forwards)
          end
        end
      end
    end
  end

  it "compares multi-field factory results, self links and saved references with Pin" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-factory-fields")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("17\n17\n12\n72\n23\n13\n74\n")

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-factory-fields") do |scratch|
      %w(debug release).each do |mode|
        original = nil
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(fixture, output, mode,
            report_enabled: true, instance_optimization: optimization)
          native_reference_program_output(output).should eq(oracle[:stdout])
          ir = observed.assembler_input.not_nil!
          plan = observed.report.not_nil!.instance_plan
          reads = plan.program.invocations.select { |call| {"item", "link", "tag"}.includes?(call.method_ir.method.name) }
          items = reads.select(&.method_ir.method.name.==("item"))
          items.size.should eq(4)
          report = observed.report.not_nil!
          placement = report.method_placements.first
          placement.escape.escape.escapes_to_caller?.should be_true
          placement.stack_proof_gaps.pointer_edges?.should be_true
          placement.root_projection.should be_nil
          retentions = report.field_retentions
          retentions.size.should eq(5)
          plan.program.returned_allocations.each_with_index do |made, index|
            item, link = retentions[made.logical_object_id].map(&.witness.not_nil!)
            item.retained.same?(plan.program.constructions[index]).should be_true
            link.retained.same?(made).should be_true
          end
          forwards = AdamasV2::NativeInstanceOptimizationSchedule.reference_forwards(plan, optimization)
          unless optimization.forward_local_fields?
            forwards.should be_empty
            original ||= ir
            ir.should eq(original)
            next
          end

          # The saved second payload survives replacement through the alias.
          forwards.size.should eq(6)
          items.each { |read| forwards.has_key?(read).should be_true }
          forwards[items[0]].should_not eq(forwards[items[1]])
          forwards[items[0]].should eq(forwards[items[2]])
          forwards[items[1]].should eq(forwards[items[3]])
          links = reads.select(&.method_ir.method.name.==("link"))
          links.size.should eq(2)
          returned = plan.program.returned_allocations
          returned.size.should eq(2)
          links.zip(returned).each do |link, allocation|
            forwards[link].should eq(AdamasV2::ProjectNativeInstanceResultRef.new(allocation.invocation.result_id))
          end
          assert_factory_getter_ir_delta(original.not_nil!, ir, plan, forwards)
          factory = plan.method_symbol(plan.method_irs.find!(&.method.name.==("fresh")))
          ir.scan(/call void @#{factory}\(/).size.should eq(2)
          ir.scan(/call ptr @GC_malloc\(/).size.should eq(4)
          ir.should contain("@instance_roots = internal global [#{plan.root_slot_count} x ptr] zeroinitializer")
          plan.root_slot_count.should eq(5)
          ir.scan(/call void @GC_add_roots\(/).size.should eq(1)
        end
      end
    end
  end

  it "forwards an earlier factory result through two fields until one is replaced" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-factory-chain")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("23\n72\n74\n13\n17\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("nested-factory") do |scratch|
      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |opt|
          output = File.join(scratch, "#{mode}-#{opt}")
          observed = observe_native_instance_emission(fixture, output, mode,
            report_enabled: true, instance_optimization: opt)
          native_reference_program_output(output).should eq(oracle[:stdout])
          plan = observed.report.not_nil!.instance_plan
          plan.root_slot_count.should eq(4)
          next unless opt.forward_local_fields?
          forwards = AdamasV2::NativeInstanceOptimizationSchedule.reference_forwards(plan, opt)
          forwards.size.should eq(4)
          child, made = plan.program.returned_allocations
          forwards.values.count(AdamasV2::ProjectNativeInstanceResultRef.new(child.invocation.result_id)).should eq(2)
          forwards.values.count(AdamasV2::ProjectNativeInstanceResultRef.new(made.invocation.result_id)).should eq(1)
          forwards.values.count(AdamasV2::ProjectNativeInstanceRootRef.new(0)).should eq(1)
        end
      end
    end
  end
end

describe "ProductCompiler factory heap refusal" do
  it "requests both returned objects and traps when either allocation is refused" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-factory-fields")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-factory-heap-requests") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(NATIVE_INSTANCE_STACK_TRIAL, "heap_request_count.c"))
      counted = ->(ir : String) do
        ir = replace_native_instance_ir_line(ir, "define i32 @main() {", "define i32 @adamas_spec_program() {")
        ir.gsub("@GC_malloc(", "@adamas_spec_counted_allocate(")
      end
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observe_native_instance_emission(fixture, output, mode, transform_ir: counted, link_object: host,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
        executable = File.join(output, "bundle", "bin", "program")
        stdout, stderr = IO::Memory.new, IO::Memory.new
        Process.run(executable, ["0"], clear_env: true, output: stdout, error: stderr).success?.should be_true
        stdout.to_s.should eq("17\n17\n12\n72\n23\n13\n74\n")
        stderr.to_s.should eq("heap requests 5\n")
        {4, 5}.each do |request|
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [request.to_s], output: stdout, error: stderr)
          status.exit_signal?.should eq(Signal::TRAP)
          stdout.to_s.should be_empty
          stderr.to_s.should eq("refusing heap request #{request}\n")
        end
      end
    end
  end
end

describe "ProductCompiler scalar factory results" do
  it "preserves both scalar fields on distinct returned objects" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-scalar-factory") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), <<-CRYSTAL)
        class Pair
          def initialize(@left : ::Int32, @right : ::Int32)
          end

          def fresh(value : ::Int32) : ::Pair
            made = ::Pair.new(value, 29)
            made
          end

          def left(unused : ::Int32) : ::Int32
            @left &+ unused
          end

          def right(unused : ::Int32) : ::Int32
            @right &+ unused
          end
        end

        factory = Pair.new(99, 101)
        first = factory.fresh(7)
        second = factory.fresh(13)
        puts(first.left(0))
        puts(first.right(0))
        puts(second.left(0))
        puts(second.right(0))
        CRYSTAL
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("7\n29\n13\n29\n")
      %w(debug release).each do |mode|
        direct = nil
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(project, output, mode,
            report_enabled: true, instance_optimization: optimization)
          native_reference_program_output(output).should eq(oracle[:stdout])
          ir = observed.assembler_input.not_nil!
          plan = observed.report.not_nil!.instance_plan
          factory = plan.method_symbol(plan.method_irs.find!(&.method.name.==("fresh")))
          ir.scan(/call void @#{factory}\(/).size.should eq(2)
          ir.scan(/call ptr @GC_malloc\(/).size.should eq(2)
          ir.should contain("@instance_roots = internal global [#{plan.root_slot_count} x ptr] zeroinitializer")
          plan.root_slot_count.should eq(3)
          ir.scan(/call void @GC_add_roots\(/).size.should eq(1)
          unless optimization.forward_local_fields?
            direct ||= ir
            ir.should eq(direct)
          end
        end
      end
    end
  end
end

describe "ProductCompiler factory reference arguments" do
  it "distinguishes two reference operands from a reference and an Int32 tail counter" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-factory-chain/main.cr"))
      .sub("fresh(other : ::Payload)", "fresh(other : ::Payload, saved : ::Payload)")
      .sub("::Holder.new(17, other, other)", "::Holder.new(17, other, saved)")
      .sub("factory.fresh(child)", "factory.fresh(child, first_payload)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("two-reference-factory") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(scratch)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("23\n72\n14\n13\n17\n")
      output = File.join(scratch, "out")
      opt = AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields
      observed = observe_native_instance_emission(scratch, output, "release",
        report_enabled: true, instance_optimization: opt)
      native_reference_program_output(output).should eq(oracle[:stdout])
      plan = observed.report.not_nil!.instance_plan
      forwards = AdamasV2::NativeInstanceOptimizationSchedule.reference_forwards(plan, opt)
      backup = plan.program.invocations.find!(&.method_ir.method.name.==("backup"))
      forwards[backup].should eq(AdamasV2::ProjectNativeInstanceRootRef.new(0))
    end
  end

  it "forwards distinct, repeated and previously returned arguments in constructor order" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-factory-arguments")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("23\n12\n33\n74\n105\n17\n16\n17\n")

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("factory-reference-arguments") do |scratch|
      %w(debug release).each do |mode|
        original = nil
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(fixture, output, mode,
            report_enabled: true, instance_optimization: optimization)
          native_reference_program_output(output).should eq(oracle[:stdout])
          ir = observed.assembler_input.not_nil!
          plan = observed.report.not_nil!.instance_plan
          forwards = AdamasV2::NativeInstanceOptimizationSchedule.reference_forwards(plan, optimization)
          plan.root_slot_count.should eq(7)
          # Four direct constructions and two factory allocation sites.
          ir.scan(/call ptr @GC_malloc\(/).size.should eq(6)
          ir.scan(/call void @GC_add_roots\(/).size.should eq(1)
          factory = plan.method_symbol(plan.method_irs.find!(&.method.name.==("fresh")))
          ir.scan(/call void @#{factory}\(/).size.should eq(2)
          unless optimization.forward_local_fields?
            forwards.should be_empty
            original ||= ir
            ir.should eq(original)
            next
          end

          child, made, duplicate = plan.program.returned_allocations
          child_ref = AdamasV2::ProjectNativeInstanceResultRef.new(child.invocation.result_id)
          made_ref = AdamasV2::ProjectNativeInstanceResultRef.new(made.invocation.result_id)
          first_ref = AdamasV2::ProjectNativeInstanceRootRef.new(0)
          token_ref = AdamasV2::ProjectNativeInstanceRootRef.new(1)
          replacement_ref = AdamasV2::ProjectNativeInstanceRootRef.new(3)
          reads = plan.program.invocations.select { |call| {"left", "right", "token", "link"}.includes?(call.method_ir.method.name) }
          reads.size.should eq(9)
          expected_refs = [token_ref, first_ref, first_ref, replacement_ref, child_ref, token_ref, made_ref, first_ref, first_ref]
          forwards.size.should eq(reads.size)
          reads.zip(expected_refs).each do |read, reference|
            forwards[read].should eq(reference)
          end

          assert_factory_getter_ir_delta(original.not_nil!, ir, plan, forwards)
        end
      end
    end
  end

  it "rejects wrong middle and later argument types and constructor arity" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-factory-arguments/main.cr"))
    {
      {"factory.fresh(saved_right, saved_token, child)", "factory.fresh(saved_right, saved_token, 7)", "reference argument must name an object of ::Payload"},
      {"factory.fresh(saved_right, saved_token, child)", "factory.fresh(saved_right, child, child)", "reference argument must name an object of ::Token"},
      {"factory.fresh(saved_right, saved_token, child)", "factory.fresh(saved_right, saved_token, token)", "reference argument must name an object of ::Payload"},
      {"factory.fresh(saved_right, saved_token, child)", "factory.fresh(saved_right, saved_token)", "receiver name and arity do not resolve on the exact object"},
      {"::Holder.new(right, token, left, 17)", "::Holder.new(right, token, 17)", "constructor arguments must match the sealed initializer formals"},
      {"::Holder.new(right, token, left, 17)", "::Holder.new(right, left, left, 17)", "constructor argument requires"},
    }.each do |original, replacement, diagnostic|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("factory-argument-refusal") do |scratch|
        root = File.join(scratch, "main.cr")
        File.write(root, template.sub(original, replacement))
        output = File.join(scratch, "out")
        result = native_instance_product_compiler(scratch).compile(
          root_path: root, output_directory: output, target: NATIVE_INSTANCE_PRODUCT_TARGET, mode: "debug",
        )
        result.compiled?.should be_false, replacement
        result.native_result.not_nil!.diagnostic.not_nil!.message.should contain(diagnostic)
        File.exists?(output).should be_false
      end
    end
  end
end

describe "ProductCompiler computed factory allocation order" do
  it "roots the local allocations of scalar producers before their consuming factories" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-stack-trial/main.cr"))
    source = template.partition("owner = Counter.new(7)")[0] + <<-CRYSTAL
      owner = Counter.new(7)
      first = owner.fresh(owner.local(1) + (owner.local(2) + owner.bump(0)))
      second = first.fresh(first.local(5) + first.bump(0))
      puts(first.bump(0))
      puts(second.bump(0))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("computed-factory-producers") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("12\n18\n")
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-bridge-live-groups/root_order.c"))
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          transform_ir: ->(ir : String) { expose_native_root_slots(ir) }, link_object: host,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
        plan = observed.report.not_nil!.instance_plan
        plan.root_slot_count.should eq(6)
        plan.program.returned_allocations.map { |a| plan.invocation_root_slot(a.invocation.result_id) }.should eq([3, 5])
        executable = File.join(output, "bundle", "bin", "program")
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = Process.run(executable, ["0", "6"], clear_env: true, output: stdout, error: stderr)
        status.success?.should be_true, stderr.to_s
        stdout.to_s.should eq(oracle[:stdout])
        stderr.to_s.should be_empty

        # Refuse the second producer's allocation, before the first factory can run.
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: ["3", "6"], output: stdout, error: stderr)
        status.exit_signal?.should eq(Signal::TRAP)
        stdout.to_s.should be_empty
        stderr.to_s.should eq("refusing heap request 3\n")
      end
    end
  end
end

describe "ProductCompiler mixed factory arguments" do
  it "preserves reordered scalar and reference arguments across fresh allocations" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-factory-mixed-arguments")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("23\n12\n33\n74\n17\n13\n75\n16\n29\n19\n17\n37\n43\n78\n47\n41\n")

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("factory-mixed") do |scratch|
      %w(debug release).each do |mode|
        original = nil
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(fixture, output, mode,
            report_enabled: true, instance_optimization: optimization)
          native_reference_program_output(output).should eq(oracle[:stdout])
          ir = observed.assembler_input.not_nil!
          plan = observed.report.not_nil!.instance_plan
          plan.root_slot_count.should eq(8)
          ir.scan(/call ptr @GC_malloc\(/).size.should eq(7)
          ir.scan(/call void @GC_add_roots\(/).size.should eq(1)
          ir.should contain("@instance_roots = internal global [8 x ptr] zeroinitializer")
          {"fresh" => 2, "from_ref" => 1, "from_number" => 1}.each do |name, count|
            factory = plan.method_symbol(plan.method_irs.find!(&.method.name.==(name)))
            ir.scan(/call void @#{factory}\(/).size.should eq(count)
          end
          forwards = AdamasV2::NativeInstanceOptimizationSchedule.reference_forwards(plan, optimization)
          unless optimization.forward_local_fields?
            forwards.should be_empty
            original ||= ir
            ir.should eq(original)
            next
          end

          made = plan.program.returned_allocations.first
          made_ref = AdamasV2::ProjectNativeInstanceResultRef.new(made.invocation.result_id)
          first_ref = AdamasV2::ProjectNativeInstanceRootRef.new(0)
          second_ref = AdamasV2::ProjectNativeInstanceRootRef.new(1)
          replacement_ref = AdamasV2::ProjectNativeInstanceRootRef.new(2)
          reads = plan.program.invocations.select { |call| {"left", "right", "link"}.includes?(call.method_ir.method.name) }
          expected = [first_ref, replacement_ref, second_ref, made_ref, second_ref, first_ref, first_ref, second_ref]
          reads.size.should eq(expected.size)
          forwards.size.should eq(expected.size)
          reads.zip(expected).each { |read, reference| forwards[read].should eq(reference) }
          assert_factory_getter_ir_delta(original.not_nil!, ir, plan, forwards)
        end
      end
    end
  end

  it "refuses invalid mixed argument kinds and missing arguments before creating artifacts" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-factory-mixed-arguments/main.cr"))
    {
      {"factory.fresh(first, 13, second, 17)", "factory.fresh(first, second, second, 17)", "unsuffixed decimal Int32 literals"},
      {"factory.fresh(first, 13, second, 17)", "factory.fresh(first, 13, 7, 17)", "reference argument must name an object of ::Payload"},
      {"factory.fresh(first, 13, second, 17)", "factory.fresh(first, 13, second)", "receiver name and arity do not resolve on the exact object"},
      {"::Holder.new(second, right, first, left)", "::Holder.new(second, first, left, right)", "constructor argument requires"},
      {"::Holder.new(second, right, first, left)", "::Holder.new(second, right, first)", "constructor arguments must match the sealed initializer formals"},
    }.each do |original, replacement, diagnostic|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("factory-mixed-refusal") do |scratch|
        root = File.join(scratch, "main.cr")
        File.write(root, template.sub(original, replacement))
        output = File.join(scratch, "out")
        result = native_instance_product_compiler(scratch).compile(
          root_path: root, output_directory: output, target: NATIVE_INSTANCE_PRODUCT_TARGET, mode: "debug",
        )
        result.compiled?.should be_false, replacement
        result.native_result.not_nil!.diagnostic.not_nil!.message.should contain(diagnostic)
        File.exists?(output).should be_false
      end
    end
  end

  it "publishes each mixed result in its own root before collection and traps on refusal" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-factory-mixed-arguments")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("factory-mixed-heap") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-bridge-live-groups/root_order.c"))
      %w(debug release).each do |mode|
        {false, true}.each do |wrong_slot|
          observe = ->(ir : String) do
            ir.should contain("@instance_roots = internal global [8 x ptr]")
            if wrong_slot
              call = ir.lines.find! { |line| line.includes?("call void @instance_method_") && line.ends_with?(", ptr %root_slot_4)") }
              ir = replace_native_instance_ir_line(ir, call, call.sub("%root_slot_4", "%root_slot_5"))
            end
            expose_native_root_slots(ir)
          end
          output = File.join(scratch, "#{mode}-#{wrong_slot}")
          observe_native_instance_emission(fixture, output, mode, transform_ir: observe, link_object: host,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
          executable = File.join(output, "bundle", "bin", "program")
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = Process.run(executable, ["0", "8"], clear_env: true, output: stdout, error: stderr)
          if wrong_slot
            status.exit_code?.should eq(9)
            stderr.to_s.should eq("invalid root 4 after request 5\n")
            next
          end
          status.success?.should be_true, stderr.to_s
          stdout.to_s.should eq("23\n12\n33\n74\n17\n13\n75\n16\n29\n19\n17\n37\n43\n78\n47\n41\n")
          stderr.to_s.should be_empty
          (5..8).each do |request|
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [request.to_s, "8"], output: stdout, error: stderr)
            status.exit_signal?.should eq(Signal::TRAP)
            stdout.to_s.should be_empty
            stderr.to_s.should eq("refusing heap request #{request}\n")
          end
        end
      end
    end
  end
end

describe "ProductCompiler computed factory arguments" do
  it "evaluates scalar expressions once in source order and preserves aliased saved references" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-factory-computed-arguments")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("0\n22\n16\n13\n12\n13\n17\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("computed-factory") do |scratch|
      %w(debug release).each do |mode|
        original = nil
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(fixture, output, mode,
            report_enabled: true, instance_optimization: optimization)
          native_reference_program_output(output).should eq(oracle[:stdout])
          ir = observed.assembler_input.not_nil!
          plan = observed.report.not_nil!.instance_plan
          factory = plan.method_symbol(plan.method_irs.find!(&.method.name.==("fresh")))
          ir.scan(/call void @#{factory}\(/).size.should eq(1)
          ir.scan(/call ptr @GC_malloc\(/).size.should eq(5)
          ir.scan(/call void @GC_add_roots\(/).size.should eq(1)
          unless optimization.forward_local_fields?
            original ||= ir
            ir.should eq(original)
            next
          end
          forwards = AdamasV2::NativeInstanceOptimizationSchedule.reference_forwards(plan, optimization)
          reads = plan.program.invocations.select { |call| {"left", "right"}.includes?(call.method_ir.method.name) }
          reads.size.should eq(3)
          forwards.size.should eq(3)
          reads.each { |read| forwards[read].should eq(AdamasV2::ProjectNativeInstanceRootRef.new(0)) }
          assert_factory_getter_ir_delta(original.not_nil!, ir, plan, forwards)
        end
      end
    end
  end

  it "checks publication and traps on factory refusal after evaluating arguments" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-factory-computed-arguments")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("computed-factory-roots") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-bridge-live-groups/root_order.c"))
      transform = ->(ir : String) { expose_native_root_slots(ir) }
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observe_native_instance_emission(fixture, output, mode, transform_ir: transform, link_object: host,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
        executable = File.join(output, "bundle", "bin", "program")
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = Process.run(executable, ["0", "5"], clear_env: true, output: stdout, error: stderr)
        status.success?.should be_true, stderr.to_s
        stdout.to_s.should eq("0\n22\n16\n13\n12\n13\n17\n")
        stderr.to_s.should be_empty
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: ["5", "5"], output: stdout, error: stderr)
        status.exit_signal?.should eq(Signal::TRAP)
        stdout.to_s.should eq("0\n")
        stderr.to_s.should eq("refusing heap request 5\n")
      end
    end
  end

  it "traps on first or middle overflow before later effects or factory allocation" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-factory-computed-arguments")
    template = File.read(File.join(fixture, "main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("computed-factory-overflow") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "mark_order.c"))
      {
        "success" => {template, "mark 1 after request 4\nmark 2 after request 4\nmark 4 after request 4\n"},
        "first"   => {template.sub("state.mark(1) + 2", "state.read(0) + 2147483647"), ""},
        "middle"  => {template.sub("(state.mark(2) + 3)", "(state.read(0) + 2147483647)"), "mark 1 after request 4\n"},
      }.each do |name, (source, trace)|
        project = File.join(scratch, "source-#{name}")
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should eq(name == "success"), oracle[:stderr]
        oracle[:stderr].should contain("OverflowError") unless name == "success"
        %w(debug release).each do |mode|
          baseline = observe_native_instance_emission(project, File.join(scratch, "base-#{name}-#{mode}"), mode,
            report_enabled: true, instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
          plan = baseline.report.not_nil!.instance_plan
          symbol = plan.method_symbol(plan.method_irs.find!(&.method.name.==("mark")))
          transform = ->(ir : String) do
            body = native_instance_function(ir, symbol)
            body.includes?("entry:\n").should be_true
            instrumented = body.sub("entry:\n", "entry:\n  call void @adamas_spec_mark(i32 %argument)\n")
            ir = ir.sub(body, instrumented)
            ir = expose_native_root_slots(ir)
            ir + "\ndeclare void @adamas_spec_mark(i32)\n"
          end
          output = File.join(scratch, "probe-#{name}-#{mode}")
          observe_native_instance_emission(project, output, mode, transform_ir: transform, link_object: host,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
          executable = File.join(output, "bundle", "bin", "program")
          stdout, stderr = IO::Memory.new, IO::Memory.new
          # Refuse request five to expose any allocation before an overflow.
          fail_at = name == "success" ? "0" : "5"
          status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [fail_at, "5"], output: stdout, error: stderr)
          if name == "success"
            status.success?.should be_true, stderr.to_s
            stdout.to_s.should eq(oracle[:stdout])
          else
            status.exit_signal?.should eq(Signal::TRAP)
            stdout.to_s.should eq("0\n")
          end
          stderr.to_s.should eq(trace)
        end
      end
    end
  end
end

describe "ProductCompiler inline factory references" do
  it "retains getter and sibling factory results in source order across mutation and collection" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-factory-inline-references")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("12\n39\n23\n44\n51\n43\n36\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("inline-factory-references") do |scratch|
      %w(debug release).each do |mode|
        original = nil
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
         AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
          output = File.join(scratch, "#{mode}-#{optimization}")
          observed = observe_native_instance_emission(fixture, output, mode,
            report_enabled: true, instance_optimization: optimization)
          native_reference_program_output(output).should eq(oracle[:stdout])
          ir = observed.assembler_input.not_nil!
          plan = observed.report.not_nil!.instance_plan
          plan.root_slot_count.should eq(9)
          # Four main sites and two shared factory bodies serve nine requests.
          ir.scan(/call ptr @GC_malloc\(/).size.should eq(6)
          ir.scan(/call void @GC_add_roots\(/).size.should eq(1)
          {"create" => 3, "fresh" => 2, "replace" => 1}.each do |name, count|
            symbol = plan.method_symbol(plan.method_irs.find!(&.method.name.==(name)))
            ir.scan(/call (?:void|i32) @#{symbol}\(/).size.should eq(count)
          end
          unless optimization.forward_local_fields?
            original ||= ir
            ir.should eq(original)
            next
          end
          forwards = AdamasV2::NativeInstanceOptimizationSchedule.reference_forwards(plan, optimization)
          forwards.size.should eq(6)
          assert_factory_getter_ir_delta(original.not_nil!, ir, plan, forwards)
        end
      end
    end
  end

  it "rejects wrong result types and calls outside inline factory arguments before publication" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-factory-inline-references/main.cr"))
    {
      {"(factory.left(0))", "factory.fresh(first, 5, second)", "reference argument must produce ::Payload"},
      {"(factory.left(0))", "first.bump(0)", "instance call must produce a reference"},
      {"alias_factory.replace(replacement, 0)", "alias_factory.replace(factory.right(0), 0)", "reference argument must name an object of ::Payload"},
    }.each do |original, replacement, diagnostic|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("inline-factory-refusal") do |scratch|
        root = File.join(scratch, "main.cr")
        File.write(root, template.sub(original, replacement))
        output = File.join(scratch, "out")
        result = native_instance_product_compiler(scratch).compile(
          root_path: root, output_directory: output, target: NATIVE_INSTANCE_PRODUCT_TARGET, mode: "debug",
        )
        result.compiled?.should be_false, replacement
        result.native_result.not_nil!.diagnostic.not_nil!.message.should contain(diagnostic)
        File.exists?(output).should be_false
      end
    end
  end

  it "checks inline call order and each root before collection and on allocation refusal" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-factory-inline-references")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("inline-factory-roots") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-bridge-factory-computed-arguments/mark_order.c"))
      opt = AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields
      %w(debug release).each do |mode|
        observed = observe_native_instance_emission(fixture, File.join(scratch, "base-#{mode}"), mode,
          report_enabled: true, instance_optimization: opt)
        plan = observed.report.not_nil!.instance_plan
        transform = ->(ir : String) do
          # The setter's counter and each child factory's input are distinct.
          {"replace" => "%counter", "create" => "%argument"}.each do |name, value|
            symbol = plan.method_symbol(plan.method_irs.find!(&.method.name.==(name)))
            body = native_instance_function(ir, symbol, name == "create" ? "void" : "i32")
            ir = ir.sub(body, body.sub("entry:\n", "entry:\n  call void @adamas_spec_mark(i32 #{value})\n"))
          end
          expose_native_root_slots(ir) + "\ndeclare void @adamas_spec_mark(i32)\n"
        end
        {AdamasV2::NativeInstanceOptimizationMode::Direct, opt}.each do |schedule|
          output = File.join(scratch, "probe-#{mode}-#{schedule}")
          observe_native_instance_emission(fixture, output, mode, transform_ir: transform, link_object: host,
            instance_optimization: schedule)
          executable = File.join(output, "bundle", "bin", "program")
          # Four constructions precede the mutation. Child requests 5, 7 and 8
          # precede their respective enclosing factory requests 6 and 9.
          marks = [{0, 4}, {37, 4}, {41, 6}, {47, 7}]
          [0, 5, 6, 7, 8, 9].each do |refuse|
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [refuse.to_s, "9"], output: stdout, error: stderr)
            trace = marks.select { |_, count| refuse == 0 || count < refuse }.join { |value, count| "mark #{value} after request #{count}\n" }
            if refuse == 0
              status.success?.should be_true, stderr.to_s
              stdout.to_s.should eq("12\n39\n23\n44\n51\n43\n36\n")
            else
              status.exit_signal?.should eq(Signal::TRAP)
              stdout.to_s.should be_empty
              trace += "refusing heap request #{refuse}\n"
            end
            stderr.to_s.should eq(trace)
          end
        end
      end
    end
  end
end

describe "ProductCompiler chained receivers" do
  # Each fixture has four main roots. Refuse every subsequent allocation
  # separately and check how much output preceded that particular trap.
  [
    {
      name: "chained", slots: 11, getters: 5,
      calls: {"fresh" => 5, "create" => 2, "mark" => 2, "replace" => 1},
      marks: [{1, 5}, {2, 7}],
      stdout: "23\n11\n1\n3\n17\n11\n3\n",
      lines_before_trap: [1, 1, 1, 1, 1, 4, 5],
    },
    {
      name: "forwarded", slots: 9, getters: 3,
      calls: {"keep" => 4, "pick" => 5, "create" => 4, "mark" => 4, "fresh" => 1, "replace" => 1},
      marks: [{1, 4}, {2, 5}, {4, 7}, {8, 8}],
      stdout: "39\n14\n23\n18\n44\n24\n3\n16\n15\n",
      lines_before_trap: [0, 2, 2, 7, 7],
    },
  ].each do |chain|
    fixture = File.join(__DIR__, "fixtures/instance-bridge-#{chain[:name]}-receivers")
    it "preserves #{chain[:name]} receiver provenance, snapshots and evaluation across schedules" do
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(chain[:stdout])
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("chained-receivers") do |scratch|
        %w(debug release).each do |mode|
          original = nil
          {AdamasV2::NativeInstanceOptimizationMode::Direct,
           AdamasV2::NativeInstanceOptimizationMode::EmptySchedule,
           AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |optimization|
            output = File.join(scratch, "#{mode}-#{optimization}")
            observed = observe_native_instance_emission(fixture, output, mode,
              report_enabled: true, instance_optimization: optimization)
            native_reference_program_output(output).should eq(oracle[:stdout])
            ir = observed.assembler_input.not_nil!
            plan = observed.report.not_nil!.instance_plan
            plan.root_slot_count.should eq(chain[:slots])
            # Four main constructions and two shared factory bodies.
            ir.scan(/call ptr @GC_malloc\(/).size.should eq(6)
            ir.scan(/call void @GC_add_roots\(/).size.should eq(1)
            chain[:calls].each do |name, count|
              symbol = plan.method_symbol(plan.method_irs.find!(&.method.name.==(name)))
              expected_count = optimization.forward_local_fields? && {"keep", "pick"}.includes?(name) ? 0 : count
              ir.scan(/call (?:void|i32|ptr) @#{symbol}\(/).size.should eq(expected_count), name
            end
            unless optimization.forward_local_fields?
              original ||= ir
              ir.should eq(original)
              next
            end
            forwards = AdamasV2::NativeInstanceOptimizationSchedule.reference_forwards(plan, optimization)
            forwards.size.should eq(chain[:getters])
            if chain[:name] == "forwarded"
              forwards.keys.each { |call| call.direct_reference_getter?.should be_true }
              expected = expected_factory_getter_ir(original.not_nil!, plan, forwards)
              ir.should eq(expected_projected_calls(expected, plan, {"keep" => :self, "pick" => :argument}))
            else
              assert_factory_getter_ir_delta(original.not_nil!, ir, plan, forwards)
            end
          end
        end
      end
    end

    it "publishes #{chain[:name]} results before collection and evaluates the receiver before its arguments" do
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("chained-receiver-roots") do |scratch|
        host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-bridge-factory-computed-arguments/mark_order.c"))
        %w(debug release).each do |mode|
          opt = AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields
          baseline = observe_native_instance_emission(fixture, File.join(scratch, "base-#{mode}"), mode,
            report_enabled: true, instance_optimization: opt)
          plan = baseline.report.not_nil!.instance_plan
          symbol = plan.method_symbol(plan.method_irs.find!(&.method.name.==("mark")))
          transform = ->(ir : String) do
            body = native_instance_function(ir, symbol)
            instrumented = body.sub("entry:\n", "entry:\n  call void @adamas_spec_mark(i32 %argument)\n")
            expose_native_root_slots(ir.sub(body, instrumented)) + "\ndeclare void @adamas_spec_mark(i32)\n"
          end
          {AdamasV2::NativeInstanceOptimizationMode::Direct, opt}.each do |schedule|
            output = File.join(scratch, "probe-#{mode}-#{schedule}")
            observe_native_instance_emission(fixture, output, mode, transform_ir: transform, link_object: host,
              instance_optimization: schedule)
            executable = File.join(output, "bundle", "bin", "program")
            ([0] + (5..chain[:slots]).to_a).each do |refuse|
              stdout, stderr = IO::Memory.new, IO::Memory.new
              status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [refuse.to_s, chain[:slots].to_s], output: stdout, error: stderr)
              trace = chain[:marks].select { |_, count| refuse == 0 || count < refuse }.join { |value, count| "mark #{value} after request #{count}\n" }
              if refuse == 0
                status.success?.should be_true, stderr.to_s
                stdout.to_s.should eq(chain[:stdout])
              else
                status.exit_signal?.should eq(Signal::TRAP)
                lines = chain[:lines_before_trap][refuse - 5]
                stdout.to_s.should eq(chain[:stdout].lines(chomp: false).first(lines).join)
                trace += "refusing heap request #{refuse}\n"
              end
              stderr.to_s.should eq(trace)
            end
          end
        end
      end
    end
  end

  it "preserves getter snapshots across a chained write and nested factory argument" do
    declarations = File.read(File.join(__DIR__, "fixtures/instance-bridge-factory-chain/main.cr")).split("first_payload = ", 2).first
    source = declarations + <<-CRYSTAL
    first = Payload.new(11)
    second = Payload.new(71)
    factory = Holder.new(99, first, first)
    saved = (factory.link(0).item(0))
    puts(factory.link(0).replace(second, 0))
    made = factory.fresh(factory.link(0).item(0).create(saved.bump(2)))
    puts(made.link(0).item(0).bump(3))
    puts(factory.link(0).item(0).bump(1))
    puts(saved.bump(1))
    CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("chained-receiver-write") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(scratch)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("23
16
72
12
")
      {AdamasV2::NativeInstanceOptimizationMode::Direct,
       AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |schedule|
        output = File.join(scratch, schedule.to_s)
        observe_native_instance_emission(scratch, output, "release",
          report_enabled: true, instance_optimization: schedule)
        native_reference_program_output(output).should eq(oracle[:stdout])
      end
    end
  end

  it "selects by the returned formal even when the argument replaces the receiver's source field" do
    declarations = File.read(File.join(__DIR__, "fixtures/instance-bridge-forwarded-receivers/main.cr")).split("saved = ", 2).first
    # Give the effectful Int32 update the old name of the self projection.
    source = declarations.sub("def keep(", "def left(").sub("def pick(", "def right(").sub("def add(", "def keep(") + <<-CRYSTAL
    puts(factory.item(0).left(second.create(factory.replace(second, 0))).keep(1))
    puts(factory.item(0).keep(0))
    puts(first.keep(0))
    puts(first.left(second).right(factory.item(0)).left(first).keep(1))
    CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("forwarded-snapshot") do |scratch|
      File.write(File.join(scratch, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(scratch)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("12\n37\n12\n38\n")
      {AdamasV2::NativeInstanceOptimizationMode::Direct,
       AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields}.each do |schedule|
        output = File.join(scratch, schedule.to_s)
        observed = observe_native_instance_emission(scratch, output, "release",
          report_enabled: true, instance_optimization: schedule)
        native_reference_program_output(output).should eq(oracle[:stdout])
        plan = observed.report.not_nil!.instance_plan
        ir = observed.assembler_input.not_nil!
        {"left" => 3, "right" => 1, "keep" => 4}.each do |name, count|
          symbol = plan.method_symbol(plan.method_irs.find!(&.method.name.==(name)))
          expected = schedule.forward_local_fields? && name != "keep" ? 0 : count
          ir.scan(/call (?:ptr|i32) @#{symbol}\(/).size.should eq(expected), name
        end
      end
    end
  end

  it "traps on overflow in either discarded operand before the factory can allocate" do
    declarations = File.read(File.join(__DIR__, "fixtures/instance-bridge-forwarded-receivers/main.cr")).split("saved = ", 2).first
    overflow = "second.create(state.mark(1) + 2147483647)"
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("forwarded-overflow") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-bridge-live-groups/root_order.c"))
      {"keep" => "first.keep(#{overflow})", "pick" => "#{overflow}.pick(first)"}.each do |name, expression|
        project = File.join(scratch, name)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), declarations + "puts(#{expression}.add(0))\n")
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_false
        oracle[:stderr].should contain("OverflowError")
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{name}-#{mode}")
          observe_native_instance_emission(project, output, mode, transform_ir: ->(ir : String) { expose_native_root_slots(ir) },
            link_object: host, instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ForwardLocalFields)
          executable = File.join(output, "bundle", "bin", "program")
          stdout, stderr = IO::Memory.new, IO::Memory.new
          # Request five would also trap, but the refusal probe would print a diagnostic.
          status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: ["5", "5"], output: stdout, error: stderr)
          status.exit_signal?.should eq(Signal::TRAP)
          stdout.to_s.should be_empty
          stderr.to_s.should be_empty
        end
      end
    end
  end

  it "rejects a computed argument of the wrong class even when the method returns self" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-forwarded-receivers/main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("forwarded-receiver-refusal") do |scratch|
      root = File.join(scratch, "main.cr")
      File.write(root, source.sub("first.keep(second.create(state.mark(1)))", "first.keep(factory.fresh(first))"))
      output = File.join(scratch, "out")
      result = native_instance_product_compiler(scratch).compile(
        root_path: root, output_directory: output, target: NATIVE_INSTANCE_PRODUCT_TARGET, mode: "debug",
      )
      result.compiled?.should be_false
      native_instance_failure_detail(result).should contain("reference argument must produce ::Payload")
      File.exists?(output).should be_false
    end
  end

  it "rejects unsupported receiver producers before publishing output" do
    template = File.read(File.join(__DIR__, "fixtures/instance-bridge-chained-receivers/main.cr"))
    {
      "constructor" => {"Payload.new(7)", ["receiver local does not name a previously bound object", "receiver call must use a local object binding"]},
      "scalar"      => {"state.value(0)", ["instance call must produce a reference"]},
    }.each do |name, (producer, diagnostics)|
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("chained-receiver-refusal") do |scratch|
        root = File.join(scratch, "main.cr")
        File.write(root, template.sub("factory.item(0).create(state.mark(1))", "#{producer}.create(state.mark(1))"))
        output = File.join(scratch, "out")
        result = native_instance_product_compiler(scratch).compile(
          root_path: root, output_directory: output, target: NATIVE_INSTANCE_PRODUCT_TARGET, mode: "debug",
        )
        result.compiled?.should be_false, name
        diagnostic = native_instance_failure_detail(result)
        diagnostics.any? { |message| diagnostic.includes?(message) }.should be_true, "#{name}: #{diagnostic}"
        File.exists?(output).should be_false
      end
    end
  end
end

describe "ProductCompiler local linked scalar reads" do
  it "forwards self links after alias updates and preserves external leaf reads" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-local-links")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("13\n-12\n38\n72\n39\n74\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-linked-reads") do |scratch|
      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          output = File.join(scratch, "#{mode}-#{schedule}")
          observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true,
            instance_optimization: schedule)
          native_reference_program_output(output).should eq(oracle[:stdout])
          plan = observed.report.not_nil!.instance_plan
          ir = observed.assembler_input.not_nil!
          {"SelfLink", "Holder"}.each do |owner|
            local = plan.method_irs.find! { |entry| entry.method.name == "local" && entry.method.owner.qualified_name == owner }
            getter = plan.method_irs.find! { |entry| entry.method.name == "link" && entry.method.owner.qualified_name == owner }
            leaf_owner = owner == "SelfLink" ? owner : "Payload"
            leaf = plan.method_irs.find! { |entry| entry.method.name == "read" && entry.method.owner.qualified_name == leaf_owner }
            body = native_instance_function(ir, plan.method_symbol(local))
            getter_call = "call ptr @#{plan.method_symbol(getter)}("
            if schedule.scalar_replace_local_fields?
              body.should_not contain(getter_call)
              if owner == "SelfLink"
                # Both the barrier and the linked read are forwarded.
                body.scan(/call i32 @#{plan.method_symbol(leaf)}\(/).size.should eq(0)
              else
                body.scan(/call i32 @#{plan.method_symbol(leaf)}\(/).size.should eq(2)
              end
            else
              body.scan(/call ptr @#{plan.method_symbol(getter)}\(/).size.should eq(owner == "SelfLink" ? 1 : 2)
              body.scan(/call i32 @#{plan.method_symbol(leaf)}\(/).size.should eq(2)
            end
          end
        end
      end
    end
  end
end

describe "ProductCompiler local linked root boundaries" do
  it "publishes scalar updates and exact links before every collection or refused allocation" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-local-links")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-link-roots") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          output = File.join(scratch, "#{mode}-#{schedule}")
          observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true,
            transform_ir: ->(ir : String) { expose_native_root_slots(ir) }, link_object: host,
            instance_optimization: schedule)
          observed.report.not_nil!.instance_plan.root_slot_count.should eq(12)
          executable = File.join(output, "bundle", "bin", "program")
          {0, 6, 12}.each do |refuse|
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [refuse.to_s], output: stdout, error: stderr)
            if refuse == 0
              status.success?.should be_true, stderr.to_s
              stdout.to_s.should eq("13\n-12\n38\n72\n39\n74\n")
              stderr.to_s.should be_empty
            else
              status.exit_signal?.should eq(Signal::TRAP), "request #{refuse}: #{stderr}"
              lines = (refuse - 5) // 2
              stdout.to_s.should eq(["13\n", "-12\n", "38\n", "72\n"].first(lines).join)
              stderr.to_s.should eq("refusing heap request #{refuse}\n")
            end
          end
        end
      end
    end
  end
end

describe "ProductCompiler local linked checked reads" do
  it "traps on a discarded external read before the terminal read can return" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-local-links")
    source = File.read(File.join(fixture, "main.cr"))
      .sub("first = Payload.new(37)", "first = Payload.new(2147483646)")
      .sub("first.read(2)", "first.read(0)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-link-overflow") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      oracle[:stderr].should contain("OverflowError")
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          output = File.join(scratch, "#{mode}-#{schedule}")
          observe_native_instance_emission(project, output, mode,
            transform_ir: ->(ir : String) { expose_native_root_slots(ir) }, link_object: host,
            instance_optimization: schedule)
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
            args: ["0", "overflow"], output: stdout, error: stderr)
          status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{schedule}: exit #{status.exit_code?} stdout #{stdout} stderr #{stderr}"
          stdout.to_s.should eq("13\n-12\n")
          stderr.to_s.should be_empty
        end
      end
    end
  end
end

describe "ProductCompiler local graph scalar forwarding" do
  it "elides two distinct local graph getters but keeps checked calls on an external child" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-links/main.cr"))
      .sub("def initialize(@value : ::Int32, @link : ::Payload)\n  end", <<-CRYSTAL)
        def initialize(@value : ::Int32, @link : ::Payload)
            @back = self
          end

          def back(unused : ::Int32) : ::Holder
            @back
          end
        CRYSTAL
      .gsub("    item.link(0).read", "    item.back(8).link(0).read")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-path-argument") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("13\n-12\n38\n72\n39\n74\n")
      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          output = File.join(scratch, "#{mode}-#{schedule}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: schedule)
          native_reference_program_output(output).should eq(oracle[:stdout])
          plan = observed.report.not_nil!.instance_plan
          methods = plan.method_irs.select(&.method.owner.qualified_name.==("Holder"))
          local = methods.find!(&.method.name.==("local"))
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
          %w(back link).each do |name|
            getter = methods.find!(&.method.name.==(name))
            body.scan(/call ptr @#{plan.method_symbol(getter)}\(/).size.should eq(schedule.scalar_replace_local_fields? ? 0 : 2)
          end
          leaf = plan.method_irs.find! { |entry| entry.method.name == "read" && entry.method.owner.qualified_name == "Payload" }
          body.scan(/call i32 @#{plan.method_symbol(leaf)}\(/).size.should eq(2)
        end
      end
    end
  end

  it "forwards current scalars across aliased and rewired local edges" do
    {"instance-bridge-local-graphs" => {3, 3, "34\n11\n"},
     "instance-bridge-local-paths"  => {5, 2, "41\n11\n"}}.each do |fixture_name, (links, reads, expected)|
      fixture = File.join(__DIR__, "fixtures", fixture_name)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(expected)
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-graph-reads") do |scratch|
        %w(debug release).each do |mode|
          {AdamasV2::NativeInstanceOptimizationMode::Direct,
           AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
            output = File.join(scratch, "#{mode}-#{schedule}")
            observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true,
              instance_optimization: schedule)
            native_reference_program_output(output).should eq(oracle[:stdout])
            plan = observed.report.not_nil!.instance_plan
            ir = observed.assembler_input.not_nil!
            local = plan.method_irs.find! { |entry| entry.method.name == "local" && entry.method.owner.qualified_name == "Node" }
            link = plan.method_irs.find! { |entry| entry.method.name == "link" && entry.method.owner.qualified_name == "Node" }
            read = plan.method_irs.find! { |entry| entry.method.name == "read" && entry.method.owner.qualified_name == "Node" }
            replace = plan.method_irs.find! { |entry| entry.method.name == "replace" && entry.method.owner.qualified_name == "Node" }
            step = plan.method_irs.find! { |entry| entry.method.name == "step" && entry.method.owner.qualified_name == "Node" }
            body = native_instance_function(ir, plan.method_symbol(local))
            body.scan(/call ptr @#{plan.method_symbol(link)}\(/).size.should eq(schedule.scalar_replace_local_fields? ? 0 : links)
            body.scan(/call i32 @#{plan.method_symbol(read)}\(/).size.should eq(schedule.scalar_replace_local_fields? ? 0 : reads)
            body.scan(/call i32 @#{plan.method_symbol(replace)}\(/).size.should eq(6)
            body.scan(/call i32 @#{plan.method_symbol(step)}\(/).size.should eq(schedule.scalar_replace_local_fields? ? 0 : 2)
            if fixture_name == "instance-bridge-local-paths" && !schedule.scalar_replace_local_fields?
              arguments = body.scan(/call ptr @#{plan.method_symbol(link)}\(ptr [^,]+, i32 (-?\d+)\)/).map { |match| match[1].to_i }
              arguments.should eq([1, 2, 3, 4, 5])
            end
            body.scan(/call ptr @GC_malloc\(/).size.should eq(5)
          end
        end
      end
    end
  end
end

describe "ProductCompiler local graph root boundaries" do
  it "publishes exact links and scalars across collection and allocation refusal" do
    {"instance-bridge-local-graphs" => "34\n11\n",
     "instance-bridge-local-paths"  => "41\n11\n"}.each do |fixture_name, expected|
      fixture = File.join(__DIR__, "fixtures", fixture_name)
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-graph-roots") do |scratch|
        host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-bridge-local-graphs/root_order.c"))
        %w(debug release).each do |mode|
          {AdamasV2::NativeInstanceOptimizationMode::Direct,
           AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
            output = File.join(scratch, "#{mode}-#{schedule}")
            observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true,
              transform_ir: ->(ir : String) { expose_native_root_slots(ir) }, link_object: host,
              instance_optimization: schedule)
            observed.report.not_nil!.instance_plan.root_slot_count.should eq(6)
            executable = File.join(output, "bundle", "bin", "program")
            (0..6).each do |refuse|
              stdout, stderr = IO::Memory.new, IO::Memory.new
              status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [refuse.to_s], output: stdout, error: stderr)
              if refuse == 0
                status.success?.should be_true, stderr.to_s
                stdout.to_s.should eq(expected)
                stderr.to_s.should be_empty
              else
                status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{schedule} request #{refuse}: #{stderr}"
                stdout.to_s.should be_empty
                stderr.to_s.should eq("refusing heap request #{refuse}\n")
              end
            end
          end
        end
      end
    end
  end
end

describe "ProductCompiler local graph checked reads" do
  it "traps on a discarded linked read before later rewiring" do
    {"instance-bridge-local-graphs", "instance-bridge-local-paths"}.each do |fixture_name|
      fixture = File.join(__DIR__, "fixtures", fixture_name)
      source = File.read(File.join(fixture, "main.cr"))
        .sub("::Node.new(20)", "::Node.new(2147483646)")
        .sub("b_alias.step(3)", "b_alias.step(0)")
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-graph-overflow") do |scratch|
        project = File.join(scratch, "source")
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_false
        oracle[:stderr].should contain("OverflowError")
        host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-bridge-local-graphs/root_order.c"))
        %w(debug release).each do |mode|
          {AdamasV2::NativeInstanceOptimizationMode::Direct,
           AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
            output = File.join(scratch, "#{mode}-#{schedule}")
            observe_native_instance_emission(project, output, mode,
              transform_ir: ->(ir : String) { expose_native_root_slots(ir) }, link_object: host,
              instance_optimization: schedule)
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
              args: ["0", "overflow"], output: stdout, error: stderr)
            status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{schedule}: exit #{status.exit_code?} stdout #{stdout} stderr #{stderr}"
            stdout.to_s.should be_empty
            stderr.to_s.should be_empty
          end
        end
      end
    end
  end
end

describe "ProductCompiler conditional local links" do
  it "forwards conditional local links after alias writes" do
    fixture = File.join(__DIR__, "fixtures", "instance-bridge-local-choice")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("24\n11\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-choice-ir") do |scratch|
      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          output = File.join(scratch, "#{mode}-#{schedule}")
          observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true,
            instance_optimization: schedule)
          native_reference_program_output(output).should eq(oracle[:stdout])
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" && entry.method.owner.qualified_name == "Node" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
          {"link" => "ptr", "read" => "i32", "step" => "i32", "replace" => "i32"}.each do |name, type|
            method = plan.method_irs.find! { |entry| entry.method.name == name && entry.method.owner.qualified_name == "Node" }
            count = case name
                    when "replace" then 1
                    when "step"    then schedule.scalar_replace_local_fields? ? 0 : 2
                    else                schedule.scalar_replace_local_fields? ? 0 : 1
                    end
            body.scan(/call #{type} @#{plan.method_symbol(method)}\(/).size.should eq(count)
          end
          if schedule.scalar_replace_local_fields?
            body.should match(/%link_condition_\d+ = /)
            body.should match(/%link_argument_\d+ = select i1 %link_condition_\d+, ptr /)
            body.should match(/%linked_scalar_\d+ = select i1 %link_condition_\d+, i32 /)
            body.should contain("@llvm.sadd.with.overflow.i32")
          end
          body.scan(/call ptr @GC_malloc\(/).size.should eq(4)
        end
      end
    end
  end

  it "publishes conditional local links and scalars across collection and refusal" do
    fixture = File.join(__DIR__, "fixtures", "instance-bridge-local-choice")
    source = File.read(File.join(fixture, "main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-choice-roots") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      { {"positive", false, false, "24\n11\n"},
       {"negative", true, false, "35\n11\n"},
       {"zero", false, false, "35\n11\n"},
       {"same-negative", true, true, "24\n11\n"} }.each do |(choice, negative, same, expected)|
        project = File.join(scratch, choice)
        Dir.mkdir(project)
        variant = negative ? source.sub("owner.local(10)", "owner.local(-10)") : source
        variant = variant.sub("owner.local(10)", "owner.local(0)") if choice == "zero"
        variant = variant.sub("a.replace(c, 0)", "a.replace(b, 0)") if same
        File.write(File.join(project, "main.cr"), variant)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)
        %w(debug release).each do |mode|
          {AdamasV2::NativeInstanceOptimizationMode::Direct,
           AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
            output = File.join(scratch, "#{choice}-#{mode}-#{schedule}")
            observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
              transform_ir: ->(ir : String) { expose_native_root_slots(ir) }, link_object: host,
              instance_optimization: schedule)
            plan = observed.report.not_nil!.instance_plan
            plan.root_slot_count.should eq(5)
            llvm = observed.assembler_input.not_nil!
            getter = plan.method_irs.find! { |entry| entry.method.name == "link" }
            llvm.scan(/call ptr @#{plan.method_symbol(getter)}\(/).size.should eq(schedule.scalar_replace_local_fields? ? 0 : 1)
            llvm.scan(/= select i1 %link_condition_\d+, i32 /).size.should eq(schedule.scalar_replace_local_fields? && !same ? 1 : 0)
            executable = File.join(output, "bundle", "bin", "program")
            (0..5).each do |refuse|
              stdout, stderr = IO::Memory.new, IO::Memory.new
              status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [refuse.to_s, choice], output: stdout, error: stderr)
              if refuse == 0
                status.success?.should be_true, stderr.to_s
                stdout.to_s.should eq(expected)
                stderr.to_s.should be_empty
              else
                status.exit_signal?.should eq(Signal::TRAP), "#{choice} #{mode} #{schedule} request #{refuse}: #{stderr}"
                stdout.to_s.should be_empty
                stderr.to_s.should eq("refusing heap request #{refuse}\n")
              end
            end
          end
        end
      end
    end
  end

  it "checks only the selected conditional local scalar" do
    fixture = File.join(__DIR__, "fixtures", "instance-bridge-local-choice")
    source = File.read(File.join(fixture, "main.cr")).sub("::Node.new(20)", "::Node.new(2147483644)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-choice-overflow") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      {false, true}.each do |negative|
        project = File.join(scratch, "source-#{negative}")
        Dir.mkdir(project)
        variant = negative ? source.sub("owner.local(10)", "owner.local(-10)") : source
        File.write(File.join(project, "main.cr"), variant)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        if negative
          oracle[:success].should be_true, oracle[:stderr]
          oracle[:stdout].should eq("35\n11\n")
        else
          oracle[:success].should be_false
          oracle[:stderr].should contain("OverflowError")
        end
        %w(debug release).each do |mode|
          {AdamasV2::NativeInstanceOptimizationMode::Direct,
           AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
            output = File.join(scratch, "#{negative}-#{mode}-#{schedule}")
            observe_native_instance_emission(project, output, mode,
              transform_ir: ->(ir : String) { expose_native_root_slots(ir) }, link_object: host,
              instance_optimization: schedule)
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
              args: ["0", negative ? "large-negative" : "large-positive"], output: stdout, error: stderr)
            if negative
              status.success?.should be_true, stderr.to_s
              stdout.to_s.should eq(oracle[:stdout])
            else
              status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{schedule}: #{stderr}"
              stdout.to_s.should be_empty
            end
            stderr.to_s.should be_empty
          end
        end
      end
    end
  end
end

describe "ProductCompiler multiple local links" do
  it "preserves correlated links and unselected objects across collection and refusal" do
    fixture = File.join(__DIR__, "fixtures", "instance-bridge-local-branches")
    source = File.read(File.join(fixture, "main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-branches-roots") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      { {0, "55\n11\n"}, {1, "24\n11\n"}, {10, "24\n11\n"},
       {11, "55\n11\n"}, {20, "55\n11\n"}, {21, "24\n11\n"} }.each do |(input, expected)|
        project = File.join(scratch, "source-#{input}")
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source.sub("owner.local(10)", "owner.local(#{input})"))
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)
        %w(debug release).each do |mode|
          {AdamasV2::NativeInstanceOptimizationMode::Direct,
           AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
            output = File.join(scratch, "#{input}-#{mode}-#{schedule}")
            observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
              transform_ir: ->(ir : String) { expose_native_root_slots(ir) }, link_object: host,
              instance_optimization: schedule)
            plan = observed.report.not_nil!.instance_plan
            plan.root_slot_count.should eq(7)
            if input == 10
              local = plan.method_irs.find! { |entry| entry.method.name == "local" && entry.method.owner.qualified_name == "Node" }
              getter = plan.method_irs.find! { |entry| entry.method.name == "link" && entry.method.owner.qualified_name == "Node" }
              body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
              body.scan(/call ptr @#{plan.method_symbol(getter)}\(/).size.should eq(schedule.scalar_replace_local_fields? ? 0 : 2)
              body.scan(/= icmp sgt i32 %argument, /).size.should eq(3)
              body.scan(/= select i1 %link_condition_\d+, ptr /).size.should eq(7)
              body.scan(/= select i1 %link_condition_\d+, i32 /).size.should eq(schedule.scalar_replace_local_fields? ? 3 : 0)
              body.scan(/@llvm.sadd.with.overflow.i32/).size.should eq(schedule.scalar_replace_local_fields? ? 3 : 0)
              body.scan(/call ptr @adamas_spec_allocate\(/).size.should eq(6)
            end
            executable = File.join(output, "bundle", "bin", "program")
            # The first six requests precede every branch. Exercise each
            # refusal there once and the post-merge boundary for all inputs.
            (input == 10 ? (0..7).to_a : [0, 7]).each do |refuse|
              stdout, stderr = IO::Memory.new, IO::Memory.new
              status = AdamasV2::SpecSupport::NativeCrashReport.run(executable,
                args: [refuse.to_s, input.to_s], output: stdout, error: stderr)
              if refuse == 0
                status.success?.should be_true, "#{mode} #{schedule} #{input}: #{stderr}"
                stdout.to_s.should eq(oracle[:stdout])
                stderr.to_s.should be_empty
              else
                status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{schedule} #{input} request #{refuse}: #{stderr}"
                stdout.to_s.should be_empty
                stderr.to_s.should eq("refusing heap request #{refuse}\n")
              end
            end
          end
        end
      end
    end
  end

  it "checks only the selected value after nested link merges" do
    fixture = File.join(__DIR__, "fixtures", "instance-bridge-local-branches")
    source = File.read(File.join(fixture, "main.cr")).sub("::Node.new(20)", "::Node.new(2147483644)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-branches-overflow") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      {10, 11}.each do |input|
        project = File.join(scratch, "source-#{input}")
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source.sub("owner.local(10)", "owner.local(#{input})"))
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        if input == 10
          oracle[:success].should be_false
          oracle[:stderr].should contain("OverflowError")
        else
          oracle[:success].should be_true, oracle[:stderr]
          oracle[:stdout].should eq("55\n11\n")
        end
        %w(debug release).each do |mode|
          {AdamasV2::NativeInstanceOptimizationMode::Direct,
           AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
            output = File.join(scratch, "#{input}-#{mode}-#{schedule}")
            observe_native_instance_emission(project, output, mode,
              transform_ir: ->(ir : String) { expose_native_root_slots(ir) }, link_object: host,
              instance_optimization: schedule)
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
              args: ["0", input.to_s, "large"], output: stdout, error: stderr)
            if input == 10
              status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{schedule}: #{stderr}"
              stdout.to_s.should be_empty
            else
              status.success?.should be_true, stderr.to_s
              stdout.to_s.should eq(oracle[:stdout])
            end
            stderr.to_s.should be_empty
          end
        end
      end
    end
  end
end

private def expose_native_independent_roots(ir : String) : String
  count = ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1]
  expose_native_root_slots(ir) + <<-LLVM

    define i32 @adamas_spec_root_count() {
    entry:
      ret i32 #{count}
    }

    LLVM
end

describe "ProductCompiler independent local links" do
  it "preserves independent guards, strong stores and aliases across collection" do
    fixture = File.join(__DIR__, "fixtures", "instance-bridge-local-independent")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("24\n35\n35\n46\n11\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-independent-roots") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          output = File.join(scratch, "#{mode}-#{schedule}")
          observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true,
            transform_ir: ->(ir : String) { expose_native_independent_roots(ir) }, link_object: host,
            instance_optimization: schedule)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" && entry.method.owner.qualified_name == "Node" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
          proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, schedule)
          proof.scalarized?(local).should eq(schedule.scalar_replace_local_fields?)
          body.scan(/call ptr @adamas_spec_allocate\(/).size.should eq(7)
          {"link" => "ptr", "step" => "i32", "read" => "i32"}.each do |name, type|
            method = plan.method_irs.find! { |entry| entry.method.name == name && entry.method.owner.qualified_name == "Node" }
            count = schedule.scalar_replace_local_fields? ? 0 : {"link" => 2, "step" => 3, "read" => 1}[name]
            body.scan(/call #{type} @#{plan.method_symbol(method)}\(/).size.should eq(count)
          end
          if schedule.scalar_replace_local_fields?
            body.should match(/%linked_scalar_\d+ = select i1 /)
            body.should contain("@llvm.sadd.with.overflow.i32")
            short = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, schedule, max_field_operations: 1)
            short.scalarized?(local).should be_false
            local.operations.each do |op|
              short.forwards.has_key?(op).should be_false
              short.materializations_before(op).should be_empty
            end
          end
          executable = File.join(output, "bundle", "bin", "program")
          [0, 1, 2, 3, 4, 5, 6, 7, 8, 15, 22, 29].each do |refuse|
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(executable,
              args: [refuse.to_s], output: stdout, error: stderr)
            if refuse == 0
              status.success?.should be_true, "#{mode} #{schedule}: #{stderr}"
              stdout.to_s.should eq(oracle[:stdout])
              stderr.to_s.should be_empty
            else
              completed = refuse < 2 ? 0 : (refuse - 2) // 7
              expected_prefix = ["24\n", "35\n", "35\n", "46\n"].first(completed).join
              stdout.to_s.should eq(expected_prefix)
              status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{schedule} request #{refuse}: #{stderr}"
              stderr.to_s.should eq("refusing heap request #{refuse}\n")
            end
          end
        end
      end
    end
  end

  it "keeps physical roots and setters when discarded guard history would exceed 32 cells" do
    fixture = File.join(__DIR__, "fixtures", "instance-bridge-local-independent")
    # Four extra cuts per axis plus zero produce 6 x 6 raw cells. The
    # original writes restore all links before the next allocation.
    history = String.build do |io|
      1.upto(4) do |cut|
        %w(x y).each do |axis|
          io << "    if #{axis} > #{cut}\n      a.replace(b, 0)\n    else\n      a.replace(d, 0)\n    end\n"
        end
      end
    end
    source = File.read(File.join(fixture, "main.cr")).sub("    if x > 0", history + "    if x > 0")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-reduced-roots") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("24\n35\n35\n46\n11\n")
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      output = File.join(scratch, "optimized")
      schedule = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      observed = observe_native_instance_emission(project, output, "release", report_enabled: true,
        transform_ir: ->(ir : String) { expose_native_independent_roots(ir) }, link_object: host,
        instance_optimization: schedule)
      plan = observed.report.not_nil!.instance_plan
      local = plan.method_irs.find! { |entry| entry.method.name == "local" }
      setter = plan.method_irs.find! { |entry| entry.method.name == "replace" }
      getter = plan.method_irs.find! { |entry| entry.method.name == "link" }
      AdamasV2::NativeInstanceOptimizationSchedule.run(plan, schedule).scalarized?(local).should be_true
      body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
      body.scan(/call ptr @adamas_spec_allocate\(/).size.should eq(7)
      body.scan(/call i32 @#{plan.method_symbol(setter)}\(/).size.should eq(13)
      body.should_not contain("call ptr @#{plan.method_symbol(getter)}(")
      stdout, stderr = IO::Memory.new, IO::Memory.new
      status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
        args: ["0"], output: stdout, error: stderr)
      status.success?.should be_true, stderr.to_s
      stderr.to_s.should be_empty
      stdout.to_s.should eq(oracle[:stdout])
    end
  end

  it "merges overwritten links and ignores impossible nested guards across a large product" do
    fixture = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    source = fixture.split("\nowner = Node.new(10)").first
    # Split x a second time after splitting y. The last choice uses z.
    source = source.sub("    if x > 0\n      if y > 0", "    if y > 1\n      if x > 10")
    source = source.sub("    if y > 0\n      hub2", "    if z > 2\n      hub2")
    [false, true].each do |oversized|
      formals = oversized ? "z : ::Int32, u : ::Int32, v : ::Int32" : "z : ::Int32"
      program = source.sub("y : ::Int32)", "y : ::Int32, #{formals})")
      if oversized
        # These writes are overwritten before any link is consumed. The raw
        # guard product reaches 48 while the live projection is unchanged.
        extra = ["u", "v"].map do |name|
          "    if #{name} > 0\n      a.replace(b, 0)\n    else\n      a.replace(d, 0)\n    end\n"
        end.join
        program = program.sub("    if x > 0", extra + "    if x > 0")
        # The inner false arm cannot run. The following write restores hub
        # on every reachable path before it is read.
        nested = "    if x > 10\n      if x > 0\n        hub.replace(b, 0)\n      else\n        hub.replace(d, 0)\n      end\n    else\n      hub.replace(c, 0)\n    end\n"
        program = program.sub("    if y > 1\n      if x > 10", nested + "    if y > 1\n      if x > 10")
      end
      expected = IO::Memory.new
      text = String.build do |io|
        io << program << "\nowner = Node.new(10)\n"
        [0, 10, 11].each do |x|
          [1, 2].each do |y|
            [2, 3].each do |z|
              io << "puts(owner.local(#{x}, #{y}, #{z}#{oversized ? ", 1, 0" : ""}))\n"
              expected.puts(x > 0 ? (y > 1 && x > 10 ? 24 : 35) : (z > 2 ? 35 : 46))
            end
          end
        end
      end
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-independent-product") do |scratch|
        project = File.join(scratch, "project")
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), text)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected.to_s)
        bodies = {AdamasV2::NativeInstanceOptimizationMode::Direct,
                  AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.map do |schedule|
          output = File.join(scratch, schedule.to_s)
          observed = observe_native_instance_emission(project, output, "release", report_enabled: true, instance_optimization: schedule)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, schedule)
          proof.scalarized?(local).should eq(schedule.scalar_replace_local_fields?)
          stdout = IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"), output: stdout)
          status.success?.should be_true
          stdout.to_s.should eq(oracle[:stdout])
          native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
        end
        (bodies[0] == bodies[1]).should be_false
      end
    end
  end

  it "shares non-adjacent equal maps while retaining the guards that distinguish them" do
    fixture = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    prefix = fixture.split("  def local(").first
    source = prefix + <<-CRYSTAL
        def local(x : ::Int32, y : ::Int32) : ::Int32
          a = ::Node.new(10)
          low = ::Node.new(20)
          high = ::Node.new(30)
          if x > 0
            if y > 0
              a.replace(low, 0)
            else
              a.replace(high, 0)
            end
          else
            if y > 0
              a.replace(high, 0)
            else
              a.replace(low, 0)
            end
          end
          barrier = ::Node.new(99)
          a.link(0).read(1)
        end
      end

      owner = Node.new(10)
      puts(owner.local(0, 0))
      puts(owner.local(0, 1))
      puts(owner.local(1, 0))
      puts(owner.local(1, 1))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-equal-maps") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("21\n31\n31\n21\n")
      {AdamasV2::NativeInstanceOptimizationMode::Direct,
       AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
        output = File.join(scratch, schedule.to_s)
        observed = observe_native_instance_emission(project, output, "release", report_enabled: true, instance_optimization: schedule)
        plan = observed.report.not_nil!.instance_plan
        local = plan.method_irs.find! { |entry| entry.method.name == "local" }
        # Four paths share two maps. Each map contributes one reference
        # read and one scalar read, even when its regions are disconnected.
        effects = AdamasV2::ProjectNativeInstanceTaintAnalysis.query(local, max_operations: 256)
        effects.coverage_gap.should be_nil
        effects.field_accesses.count(&.kind.field_read?).should eq(4)
        getter = plan.method_irs.find! { |entry| entry.method.name == "link" }
        setter = plan.method_irs.find! { |entry| entry.method.name == "replace" }
        AdamasV2::NativeInstanceOptimizationSchedule.run(plan, schedule).scalarized?(local).should eq(schedule.scalar_replace_local_fields?)
        body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
        body.scan(/call ptr @#{plan.method_symbol(getter)}\(/).size.should eq(schedule.scalar_replace_local_fields? ? 0 : 1)
        body.scan(/call i32 @#{plan.method_symbol(setter)}\(/).size.should eq(1)
        stdout = IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"), output: stdout)
        status.success?.should be_true
        stdout.to_s.should eq(oracle[:stdout])
      end
    end
  end

  it "falls back for sixty-four distinct physical link maps beyond the budget" do
    fixture = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    prefix = fixture.split("  def local(").first
    receivers = %w(a b c d hub hub2)
    axes = (0..5).map { |i| "x#{i}" }
    source = String.build do |io|
      io << prefix << "  def local(#{axes.map { |axis| "#{axis} : ::Int32" }.join(", ")}) : ::Int32\n"
      io << "    low = ::Node.new(20)\n    high = ::Node.new(30)\n"
      receivers.each_with_index { |receiver, i| io << "    #{receiver} = ::Node.new(#{40 + i})\n" }
      # Each independent guard changes a different physical field. No
      # subsequent store overwrites it, so all 64 whole maps remain distinct.
      receivers.each_with_index do |receiver, i|
        io << "    if #{axes[i]} > 0\n      #{receiver}.replace(high, 0)\n    else\n      #{receiver}.replace(low, 0)\n    end\n"
      end
      io << "    a.link(0).read(1)\n  end\nend\n\nowner = Node.new(10)\n"
      io << "puts(owner.local(1, 0, 1, 0, 1, 0))\nputs(owner.local(0, 1, 0, 1, 0, 1))\n"
    end
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-distinct-product") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("31\n21\n")
      bodies = {AdamasV2::NativeInstanceOptimizationMode::Direct,
                AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.map do |schedule|
        output = File.join(scratch, schedule.to_s)
        observed = observe_native_instance_emission(project, output, "release", report_enabled: true, instance_optimization: schedule)
        plan = observed.report.not_nil!.instance_plan
        local = plan.method_irs.find! { |entry| entry.method.name == "local" }
        AdamasV2::NativeInstanceOptimizationSchedule.run(plan, schedule).scalarized?(local).should be_false
        stdout = IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"), output: stdout)
        status.success?.should be_true
        stdout.to_s.should eq(oracle[:stdout])
        native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
      end
      bodies[0].should eq(bodies[1])
    end
  end

  it "checks overflow only for the selected scalar after independent guards" do
    fixture = File.join(__DIR__, "fixtures", "instance-bridge-local-independent")
    source = File.read(File.join(fixture, "main.cr")).sub("::Node.new(20)", "::Node.new(2147483644)")
    source = source.split("\nowner = Node.new(10)").first + "\nowner = Node.new(10)\n"
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("local-independent-overflow") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      { {0, "1, 1"}, {1, "1, 0"}, {2, "0, 1"}, {3, "0, 0"} }.each do |(choice, args)|
        project = File.join(scratch, "source-#{choice}")
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source + "puts(owner.local(#{args}))\n")
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        if choice == 0
          oracle[:success].should be_false
          oracle[:stderr].should contain("OverflowError")
        else
          oracle[:success].should be_true, oracle[:stderr]
          oracle[:stdout].should eq(choice == 3 ? "46\n" : "35\n")
        end
        %w(debug release).each do |mode|
          {AdamasV2::NativeInstanceOptimizationMode::Direct,
           AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
            output = File.join(scratch, "#{choice}-#{mode}-#{schedule}")
            observe_native_instance_emission(project, output, mode,
              transform_ir: ->(ir : String) { expose_native_independent_roots(ir) }, link_object: host,
              instance_optimization: schedule)
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
              args: ["0", choice.to_s, "1"], output: stdout, error: stderr)
            if choice == 0
              status.exit_signal?.should eq(Signal::TRAP), stderr.to_s
              stdout.to_s.should be_empty
            else
              status.success?.should be_true, stderr.to_s
              stdout.to_s.should eq(oracle[:stdout])
            end
            stderr.to_s.should be_empty
          end
        end
      end
    end
  end
end

describe "ProductCompiler scalar projection conditions" do
  it "selects only the live scalar receiver across independent physical link maps" do
    fixture = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-independent/main.cr"))
    prefix = fixture.split("  def local(").first
    cases = {
      "independent" => {
        <<-BODY,
          if x > 0
            hub.replace(b, 0)
          else
            hub.replace(c, 0)
          end
          if y > 0
            spare.replace(b, 0)
          else
            spare.replace(c, 0)
          end
          barrier = ::Node.new(99)
          hub.link(0).read(1)
        BODY
        "21\n21\n31\n31\n", 1,
      },
      "same-receiver" => {
        <<-BODY,
          b.replace(shared, 0)
          c.replace(shared, 0)
          if x > 0
            hub.replace(b, 0)
          else
            hub.replace(c, 0)
          end
          if y > 0
            spare.replace(b, 0)
          else
            spare.replace(c, 0)
          end
          barrier = ::Node.new(99)
          hub.link(0).link(0).read(1)
        BODY
        "41\n41\n41\n41\n", 0,
      },
      "updated-payload" => {
        <<-BODY,
          if x > 0
            hub.replace(b, 0)
          else
            hub.replace(c, 0)
          end
          if y > 0
            spare.replace(b, 0)
          else
            spare.replace(c, 0)
          end
          hub.link(0).read(1)
          b.step(3)
          c.step(4)
          barrier = ::Node.new(99)
          hub.link(0).read(1)
        BODY
        "24\n24\n35\n35\n", 2,
      },
    }
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("scalar-projection-conditions") do |scratch|
      cases.each do |name, (body, expected, selects)|
        project = File.join(scratch, name)
        Dir.mkdir(project)
        source = prefix + <<-CRYSTAL
          def local(x : ::Int32, y : ::Int32) : ::Int32
            b = ::Node.new(20)
            c = ::Node.new(30)
            shared = ::Node.new(40)
            hub = ::Node.new(50)
            spare = ::Node.new(60)
        #{body}
          end
        end

        owner = Node.new(10)
        puts(owner.local(1, 1))
        puts(owner.local(1, 0))
        puts(owner.local(0, 1))
        puts(owner.local(0, 0))
        CRYSTAL
        File.write(File.join(project, "main.cr"), source)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)
        setter_bodies = [] of String
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          output = File.join(scratch, "#{name}-#{schedule}")
          observed = observe_native_instance_emission(project, output, "release", report_enabled: true, instance_optimization: schedule)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          setter = plan.method_irs.find! { |entry| entry.method.name == "replace" }
          ir = observed.assembler_input.not_nil!
          setter_bodies << native_instance_function(ir, plan.method_symbol(setter))
          setter_bodies.last.should contain("store ptr ")
          local_body = native_instance_function(ir, plan.method_symbol(local))
          local_body.scan(/call i32 @#{plan.method_symbol(setter)}\(/).size.should eq(name == "same-receiver" ? 4 : 2)
          local_body.scan(/= select i1 %link_condition_\d+, ptr /).size.should eq(2)
          if schedule.scalar_replace_local_fields?
            {"link" => "ptr", "read" => "i32"}.each do |method_name, result_type|
              method = plan.method_irs.find! { |entry| entry.method.name == method_name }
              local_body.should_not contain("call #{result_type} @#{plan.method_symbol(method)}(")
            end
          end
          if schedule.scalar_replace_local_fields?
            local_body.scan(/= select i1 [^\n]+, i32 /).size.should eq(selects), name
            local_body.should_not match(/= or i1 /)
          end
          native_reference_program_output(output).should eq(oracle[:stdout])
        end
        setter_bodies[1].should eq(setter_bodies[0])
      end
    end
  end

  it "emits a common scalar subtree once under distinct physical assignments" do
    project = File.join(__DIR__, "fixtures", "instance-bridge-local-shared-select")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("24\n24\n35\n35\n35\n46\n35\n46\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("shared-select") do |scratch|
      mode = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
      output = File.join(scratch, "release")
      observed = observe_native_instance_emission(project, output, "release", report_enabled: true, instance_optimization: mode)
      plan = observed.report.not_nil!.instance_plan
      local = plan.method_irs.find! { |entry| entry.method.name == "local" }
      proof = AdamasV2::NativeInstanceOptimizationSchedule.run(plan, mode)
      proof.scalarized?(local).should be_true
      # The last store splits by y. Under either y, x <= 0 must reuse
      # the same z choice even though the other holder has a different link.
      selects = proof.forwards[local.operations[-2]].selections
      selects.map(&.guard.parameter_id).should eq([3, 1, 1, 2])
      {selects[1].low, selects[2].low}.should eq({0, 0})
      {selects.last.high, selects.last.low}.should eq({1, 2})
      body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
      body.scan(/= select i1 %link_condition_\d+, i32 /).size.should eq(4)
      body.should_not contain(" = or i1 ")
      native_reference_program_output(output).should eq(oracle[:stdout])
    end
  end
end

private def virtual_scalar_test_manifest(scratch : String, graph : Bool = false) : String
  manifest = JSON.parse(File.read(NATIVE_INSTANCE_PRODUCT_ROOT))
  profile = graph ? "bdwgc-8.2.12-virtual-graph-locals-v1" : "bdwgc-8.2.12-virtual-scalar-locals-v1"
  manifest["native_instance_runtime"].as_h["profile_id"] = JSON::Any.new(profile)
  path = File.join(scratch, "virtual-#{graph ? "graph" : "scalar"}-manifest.json")
  File.write(path, manifest.to_json)
  path
end

describe "ProductCompiler virtual graph locals" do
  it "keeps correlated scalar choices through shared paths without materializing pointers" do
    {"independent" => "24\n35\n35\n46\n11\n", "shared-select" => "24\n24\n35\n35\n35\n46\n35\n46\n"}.each do |name, expected|
      project = File.join(__DIR__, "fixtures", "instance-bridge-local-#{name}")
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq(expected)
      AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("virtual-choices") do |scratch|
        manifest = virtual_scalar_test_manifest(scratch, graph: true)
        %w(debug release).each do |mode|
          output = File.join(scratch, mode)
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, manifest: manifest)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          ir = observed.assembler_input.not_nil!
          body = native_instance_function(ir, plan.method_symbol(local))
          ir.should contain("@instance_roots = internal global [1 x ptr]")
          body.should_not contain("@GC_malloc(")
          body.should_not contain("%result_root")
          body.should_not match(/select i1 [^\n]+, ptr /)
          # Virtual pointers disappear, but comparisons feeding scalar
          # selections must still be emitted and shared by their consumers.
          comparisons = body.scan(/(%link_condition_\d+) = icmp sgt i32 ([^,\n]+), (-?\d+)\n/)
          conditions = comparisons.map(&.[1])
          scalar_guards = body.scan(/= select i1 (%link_condition_\d+), i32 /).map(&.[1])
          scalar_guards.should_not be_empty
          comparisons.map { |match| {match[2], match[3]} }.uniq.size.should eq(comparisons.size)
          scalar_guards.uniq.sort.should eq(conditions.sort)
          body.should contain("@llvm.sadd.with.overflow.i32")
          native_reference_program_output(output).should eq(oracle[:stdout])
        end
      end
    end
  end

  it "traps on a discarded checked read through a virtual cycle before rewiring" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-local-paths/main.cr"))
      .sub("::Node.new(20)", "::Node.new(2147483646)")
      .sub("b_alias.step(3)", "b_alias.step(0)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("virtual-cycle-overflow") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      oracle[:stderr].should contain("OverflowError")
      manifest = virtual_scalar_test_manifest(scratch, graph: true)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, manifest: manifest)
        plan = observed.report.not_nil!.instance_plan
        local = plan.method_irs.find! { |entry| entry.method.name == "local" }
        body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
        body.should_not contain("@GC_malloc(")
        body.should contain("@llvm.sadd.with.overflow.i32")
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
          output: stdout, error: stderr)
        status.exit_signal?.should eq(Signal::TRAP)
        stdout.to_s.should be_empty
        stderr.to_s.should be_empty
      end
    end
  end

  it "retires cyclic local graphs while preserving physical roots across collection" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-local-graphs")
    original = File.read(File.join(fixture, "main.cr"))
    main = <<-CRYSTAL
    owner = Node.new(10)
    puts(owner.local(10))
    puts(owner.local(50))
    survivor = Node.new(23)
    puts(owner.replace(survivor, 0))
    puts(survivor.replace(owner, 0))
    barrier = Node.new(99)
    puts(owner.link(0).read(1))
    puts(survivor.link(0).read(1))
    puts(barrier.read(1))
    CRYSTAL
    source = original.sub("owner = Node.new(10)\nputs(owner.local(10))\nputs(owner.read(1))", main)
    source.should_not eq(original)

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("virtual-graph-roots") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("34\n34\n17\n17\n24\n11\n100\n")
      manifest = virtual_scalar_test_manifest(scratch, graph: true)
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "retired_graph_roots.c"))

      %w(debug release).each do |mode|
        schedule = AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields
        # Inspect original emission independently of the allocation probe.
        { {"scalar", virtual_scalar_test_manifest(scratch)},
         {"graph", manifest} }.each do |name, runtime|
          output = File.join(scratch, "#{mode}-#{name}-original")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: schedule, manifest: runtime)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" && entry.method.owner.qualified_name == "Node" }
          replace = plan.method_irs.find! { |entry| entry.method.name == "replace" && entry.method.owner.qualified_name == "Node" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
          if name == "graph"
            body.should_not contain("@GC_malloc(")
            body.should_not contain("@#{plan.method_symbol(replace)}(")
          else
            body.should contain("@GC_malloc(")
            body.should contain("@#{plan.method_symbol(replace)}(")
          end
          native_reference_program_output(output).should eq(oracle[:stdout])
        end

        output = File.join(scratch, "#{mode}-graph-probe")
        observe_native_instance_emission(project, output, mode, transform_ir: ->(ir : String) { expose_native_root_slots(ir) },
          link_object: host, instance_optimization: schedule, manifest: manifest)
        executable = File.join(output, "bundle", "bin", "program")
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = Process.run(executable, ["0", "0"], clear_env: true, output: stdout, error: stderr)
        status.success?.should be_true, "#{mode}: #{stderr}"
        stdout.to_s.should eq(oracle[:stdout])
        stderr.to_s.should eq("physical roots preserved 3\n")

        # Dropping the self-linked root after the producer exits must lose
        # that object while preserving the cycle.
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = Process.run(executable, ["0", "1"], clear_env: true, output: stdout, error: stderr)
        status.exit_code?.should eq(7), "#{mode}: #{stderr}"
        stdout.to_s.should eq(oracle[:stdout])
        stderr.to_s.should eq("lost physical object 2\n")

        {1 => "", 2 => "34\n34\n", 3 => "34\n34\n17\n17\n"}.each do |request, prefix|
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [request.to_s, "0"], output: stdout, error: stderr)
          status.exit_signal?.should eq(Signal::TRAP), "#{mode} request #{request}: #{stderr}"
          stdout.to_s.should eq(prefix)
          stderr.to_s.should eq("refusing heap request #{request}\n")
        end
      end
    end
  end
end

describe "ProductCompiler virtual scalar locals" do
  it "eliminates only private scalar requests under the explicit runtime profile" do
    source = NATIVE_INSTANCE_STACK_TRIAL
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("14\n18\n12\n38\n24\n")

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("virtual-scalar-locals") do |scratch|
      virtual_manifest = virtual_scalar_test_manifest(scratch)
      host = compile_native_instance_probe_host(scratch, File.join(source, "virtual_roots.c"))

      %w(debug release).each do |mode|
        { {"direct", NATIVE_INSTANCE_PRODUCT_ROOT, AdamasV2::NativeInstanceOptimizationMode::Direct},
         {"strict", NATIVE_INSTANCE_PRODUCT_ROOT, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
         {"virtual", virtual_manifest, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields} }.each do |name, runtime, schedule|
          output = File.join(scratch, "#{mode}-#{name}")
          transform = ->(ir : String) { expose_native_root_slots(ir) }
          observed = observe_native_instance_emission(source, output, mode, report_enabled: true,
            transform_ir: transform, link_object: host, instance_optimization: schedule, manifest: runtime)
          report = observed.report.not_nil!
          plan = report.instance_plan
          local = plan.method_irs.find! { |ir| ir.method.name == "local" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
          if name == "virtual"
            body.should_not contain("@GC_malloc(")
            body.should_not contain("@adamas_spec_allocate(")
            body.should_not contain("%result_root")
            observed.assembler_input.not_nil!.should contain("@instance_roots = internal global [4 x ptr]")
          else
            body.should contain("@adamas_spec_allocate(")
            body.should contain("%result_root")
          end

          executable = File.join(output, "bundle", "bin", "program")
          placement = name == "virtual" ? "virtual" : "strict"
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = Process.run(executable, [placement, "0"], clear_env: true, output: stdout, error: stderr)
          status.success?.should be_true, "#{mode} #{name}: #{stderr}"
          stdout.to_s.should eq(oracle[:stdout])
          stderr.to_s.should eq("heap requests #{name == "virtual" ? 4 : 6}\n")

          failures = name == "virtual" ? {2 => "14\n", 3 => "14\n", 4 => "14\n18\n"} : {2 => "", 4 => "14\n", 6 => "14\n18\n"}
          failures.each do |request, prefix|
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [placement, request.to_s], output: stdout, error: stderr)
            status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{name} request #{request}: #{stderr}"
            stdout.to_s.should eq(prefix)
            stderr.to_s.should eq("refusing heap request #{request}\n")
          end
        end
      end

      output = File.join(scratch, "virtual-uninstrumented")
      observe_native_instance_emission(source, output, "release", manifest: virtual_manifest,
        instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      native_reference_program_output(output).should eq(oracle[:stdout])

      # Temporarily replace the first factory result in its compacted
      # slot. The checker must catch the wrong live object at the next
      # request even though the slot would be restored before the read.
      corrupt = ->(ir : String) do
        ir = expose_native_root_slots(ir)
        request = "  %allocated_1 = call ptr @adamas_spec_allocate(i64 8)"
        replace_native_instance_ir_line(ir, request, [
          "  %saved = load volatile ptr, ptr %root_slot_1",
          "  %wrong = load volatile ptr, ptr %root_slot_0",
          "  store volatile ptr %wrong, ptr %root_slot_1",
          request,
          "  store volatile ptr %saved, ptr %root_slot_1",
        ].join("\n"))
      end
      %w(debug release).each do |mode|
        output = File.join(scratch, "#{mode}-virtual-corrupt-root")
        observe_native_instance_emission(source, output, mode, transform_ir: corrupt, link_object: host,
          manifest: virtual_manifest, instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = Process.run(File.join(output, "bundle", "bin", "program"), ["virtual", "0"], clear_env: true, output: stdout, error: stderr)
        status.exit_code?.should eq(7)
        stdout.to_s.should eq("14\n")
        stderr.to_s.should eq("invalid root 1 after 2 requests\n")
      end
    end
  end

  it "virtualizes aliases and joins for multiple locals while preserving checked arithmetic" do
    source = File.join(__DIR__, "fixtures/instance-bridge-live-groups")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(source)
    oracle[:success].should be_true, oracle[:stderr]

    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("virtual-scalar-groups") do |scratch|
      manifest = virtual_scalar_test_manifest(scratch)
      host = compile_native_instance_probe_host(scratch, File.join(NATIVE_INSTANCE_STACK_TRIAL, "heap_request_count.c"))
      original = File.read(File.join(source, "main.cr"))
      # The first local feeds the return value. The second is otherwise
      # dead, but its checked update must still execute on the taken arm.
      cases = {"normal" => source}
      {"live"      => original.sub("puts(owner.local(7))", "puts(owner.local(2147483647))"),
       "discarded" => original.sub("mirror.step(-2)", "mirror.step(2147483647)")}.each do |name, changed|
        changed.should_not eq(original)
        overflow = File.join(scratch, name)
        Dir.mkdir(overflow)
        File.write(File.join(overflow, "main.cr"), changed)
        overflow_oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(overflow)
        overflow_oracle[:success].should be_false
        overflow_oracle[:stderr].should contain("OverflowError")
        cases[name] = overflow
      end

      %w(debug release).each do |mode|
        cases.each do |name, project|
          output = File.join(scratch, "#{mode}-#{name}")
          transform = ->(ir : String) do
            ir = replace_native_instance_ir_line(ir, "define i32 @main() {", "define i32 @adamas_spec_program() {")
            ir.gsub("@GC_malloc(", "@adamas_spec_counted_allocate(")
          end
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            transform_ir: transform, link_object: host, manifest: manifest,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |ir| ir.method.name == "local" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
          body.should_not contain("@adamas_spec_counted_allocate(")
          body.should_not contain("%result_root")
          ir = observed.assembler_input.not_nil!
          ir.should contain("@instance_roots = internal global [2 x ptr]")
          body.should contain("call { i32, i1 } @llvm.sadd.with.overflow.i32")
          executable = File.join(output, "bundle", "bin", "program")
          stdout, stderr = IO::Memory.new, IO::Memory.new
          if name != "normal"
            status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: ["0"], output: stdout, error: stderr)
            status.exit_signal?.should eq(Signal::TRAP), "#{mode} #{name}: #{stderr}"
            stdout.to_s.should be_empty
          else
            status = Process.run(executable, ["0"], clear_env: true, output: stdout, error: stderr)
            status.success?.should be_true, "#{mode}: #{stderr}"
            stdout.to_s.should eq(oracle[:stdout])
            stderr.to_s.should eq("heap requests 2\n")
          end
        end
      end
    end
  end
end

private def partial_graph_test_manifest(scratch : String) : String
  manifest = JSON.parse(File.read(NATIVE_INSTANCE_PRODUCT_ROOT))
  manifest["native_instance_runtime"].as_h["profile_id"] = JSON::Any.new("bdwgc-8.2.12-partial-graph-locals-v1")
  path = File.join(scratch, "partial-graph-manifest.json")
  File.write(path, manifest.to_json)
  path
end

describe "ProductCompiler partial graph locals" do
  it "preserves returned transitive cycles and checked effects while retiring dead incoming graphs" do
    project = File.join(__DIR__, "fixtures/instance-bridge-partial-graphs")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("12\n34\n51\n72\n34\n51\n11\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("partial-graph") do |scratch|
      manifest = partial_graph_test_manifest(scratch)
      %w(debug release).each do |mode|
        {
          {"direct", NATIVE_INSTANCE_PRODUCT_ROOT, AdamasV2::NativeInstanceOptimizationMode::Direct},
          {"default-runtime", NATIVE_INSTANCE_PRODUCT_ROOT, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
          {"partial", manifest, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
        }.each do |name, runtime, schedule|
          output = File.join(scratch, "#{mode}-#{name}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: schedule, manifest: runtime)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local), "void")
          body.scan(/call ptr @GC_malloc\(/).size.should eq(name == "partial" ? 3 : 6)
          if name == "partial"
            body.should contain("@llvm.sadd.with.overflow.i32")
          end
          native_reference_program_output(output).should eq(oracle[:stdout])
        end
      end
    end
  end

  it "keeps both physical alternatives and selects the right edge per invocation" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-partial-graphs")
    source = File.read(File.join(fixture, "main.cr")).sub("    first.replace(second, 0)", <<-CRYSTAL_BODY
    if value > 20
      first.replace(second, 0)
    else
      first.replace(third, 0)
    end
    CRYSTAL_BODY
    )
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("partial-graph-choice") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("12\n51\n12\n72\n34\n51\n11\n")
      manifest = partial_graph_test_manifest(scratch)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, manifest: manifest)
        plan = observed.report.not_nil!.instance_plan
        local = plan.method_irs.find! { |entry| entry.method.name == "local" }
        body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local), "void")
        body.scan(/call ptr @GC_malloc\(/).size.should eq(3)
        native_reference_program_output(output).should eq(oracle[:stdout])
      end
    end
  end

  it "traps on a checked effect on a retired partial graph node" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-partial-graphs")
    source = File.read(File.join(fixture, "main.cr")).sub("::Node.new(20)", "::Node.new(2147483647)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("partial-graph-overflow") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      oracle[:stderr].should contain("OverflowError")
      manifest = partial_graph_test_manifest(scratch)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, manifest: manifest)
        plan = observed.report.not_nil!.instance_plan
        local = plan.method_irs.find! { |entry| entry.method.name == "local" }
        body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local), "void")
        body.scan(/call ptr @GC_malloc\(/).size.should eq(3)
        body.should contain("@llvm.sadd.with.overflow.i32")
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
          output: stdout, error: stderr)
        status.exit_signal?.should eq(Signal::TRAP)
        stdout.to_s.should be_empty
        stderr.to_s.should be_empty
      end
    end
  end
end

private def instrument_partial_graph_roots(ir : String) : String
  count = ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1]
  expose_native_root_slots(ir) + <<-LLVM

    define i64 @adamas_spec_root_count() {
    entry:
      ret i64 #{count}
    }

    LLVM
end

private def check_partial_graph_survivors(executable : String, mode : String, expected_stdout : String) : Nil
  {0 => {0, "partial graph roots preserved 7\n"},
   1 => {7, "lost transitive physical objects 2 3\n"},
   2 => {0, "preserved through links alone 2 3\n"}}.each do |probe, (code, diagnostic)|
    stdout, stderr = IO::Memory.new, IO::Memory.new
    status = Process.run(executable, ["0", probe.to_s], clear_env: true, output: stdout, error: stderr)
    status.exit_code?.should eq(code), "#{mode} probe #{probe}: #{stderr}"
    stdout.to_s.should eq(expected_stdout)
    stderr.to_s.should eq(diagnostic)
  end
  (1..7).each do |request|
    stdout, stderr = IO::Memory.new, IO::Memory.new
    status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: [request.to_s, "0"], output: stdout, error: stderr)
    status.exit_signal?.should eq(Signal::TRAP), "#{mode} request #{request}: #{stderr}"
    stdout.to_s.should be_empty
    stderr.to_s.should eq("refusing heap request #{request}\n")
  end
end

describe "ProductCompiler partial graph GC" do
  it "returns an alias of the second physical node after a virtual predecessor" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-partial-graphs")
    original = File.read(File.join(fixture, "main.cr"))
    source = original.sub("    first = ::Node.new(value)\n    dead_a = ::Node.new(20)",
      "    dead_a = ::Node.new(20)\n    first = ::Node.new(value)")
    source.should_not eq(original)
    source = source.sub("    first\n  end\nend", "    selected = second\n    selected\n  end\nend")
    source.should contain("    selected = second\n    selected\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("partial-graph-alias") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("34\n51\n12\n34\n51\n72\n11\n")
      manifest = partial_graph_test_manifest(scratch)
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "partial_graph_roots.c"))
      %w(debug release).each do |mode|
        {
          {"direct", NATIVE_INSTANCE_PRODUCT_ROOT, AdamasV2::NativeInstanceOptimizationMode::Direct},
          {"default-runtime", NATIVE_INSTANCE_PRODUCT_ROOT, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
          {"partial", manifest, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
        }.each do |name, runtime, schedule|
          output = File.join(scratch, "#{mode}-#{name}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: schedule, manifest: runtime)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local), "void")
          body.scan(/call ptr @GC_malloc\(/).size.should eq(name == "partial" ? 3 : 6)
          native_reference_program_output(output).should eq(oracle[:stdout])
        end
        output = File.join(scratch, "#{mode}-gc")
        observe_native_instance_emission(project, output, mode,
          transform_ir: ->(ir : String) { instrument_partial_graph_roots(ir) }, link_object: host,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, manifest: manifest)
        executable = File.join(output, "bundle", "bin", "program")
        check_partial_graph_survivors(executable, mode, oracle[:stdout])
      end
    end
  end

  it "returns the last allocation after intervening calls and retires its entire prefix" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-partial-graphs")
    source = File.read(File.join(fixture, "main.cr"))
      .sub("incoming = ::Node.new(60)", "incoming = ::Node.new(value)")
      .sub("    incoming.replace(first, 0)\n    first\n  end", "    first.replace(incoming, 0)\n    incoming\n  end")
    source = source.split("puts(one.read(1))", 2).first + <<-CRYSTAL
    puts(one.read(1))
    puts(one.replace(two, 0))
    puts(one.link(0).read(1))
    puts(two.read(1))
    puts(owner.read(1))
    CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("partial-graph-last") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("12\n17\n72\n72\n11\n")
      manifest = partial_graph_test_manifest(scratch)
      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          output = File.join(scratch, "#{mode}-#{schedule}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: schedule, manifest: manifest)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          local.returned_allocation_index.should eq(5)
          plan.program.returned_allocations.map { |object| plan.invocation_result_root_slot(object.invocation.result_id) }.should eq([6, 12])
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local), "void")
          body.scan(/call ptr @GC_malloc\(/).size.should eq(schedule.direct? ? 6 : 1)
          native_reference_program_output(output).should eq(oracle[:stdout])
        end
      end
    end
  end

  it "preserves transitive partial graph roots after the producer thread exits" do
    project = File.join(__DIR__, "fixtures/instance-bridge-partial-graphs")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
    oracle[:success].should be_true, oracle[:stderr]
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("partial-graph-gc") do |scratch|
      manifest = partial_graph_test_manifest(scratch)
      host = compile_native_instance_probe_host(scratch, File.join(project, "partial_graph_roots.c"))
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observe_native_instance_emission(project, output, mode, transform_ir: ->(ir : String) { instrument_partial_graph_roots(ir) },
          link_object: host, instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, manifest: manifest)
        executable = File.join(output, "bundle", "bin", "program")
        check_partial_graph_survivors(executable, mode, oracle[:stdout])
        # Omit the first returned node's root store in the emitted method.
        broken_output = File.join(scratch, "#{mode}-missing-store")
        transform = ->(ir : String) do
          plan = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          body = native_instance_function(ir, plan.method_symbol(local), "void")
          store = body.lines.find! { |line| line.matches?(/store volatile ptr %value_\d+, ptr %result_root$/) }
          instrument_partial_graph_roots(ir.sub(body, body.sub(store, "")))
        end
        observe_native_instance_emission(project, broken_output, mode, report_enabled: true, transform_ir: transform,
          link_object: host, instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, manifest: manifest)
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = Process.run(File.join(broken_output, "bundle", "bin", "program"), ["0", "0"], clear_env: true, output: stdout, error: stderr)
        status.exit_code?.should eq(8), "#{mode} missing root store: #{stderr}"
        stdout.to_s.should be_empty
        stderr.to_s.should eq("invalid prior root before request 3\n")
      end
    end
  end
end

private def check_choice_roots(output : String, mode : String, expected_stdout : String, roots : Int32) : Nil
  executable = File.join(output, "bundle", "bin", "program")
  {0 => {0, "independent factory roots preserved #{roots}\n"},
   1 => {7, "lost unrooted physical object #{roots - 1}\n"}}.each do |probe, (code, diagnostic)|
    stdout, stderr = IO::Memory.new, IO::Memory.new
    status = Process.run(executable, [probe.to_s, roots.to_s], clear_env: true, output: stdout, error: stderr)
    status.exit_code?.should eq(code), "#{mode} probe #{probe}: #{status} #{stderr}"
    stdout.to_s.should eq(expected_stdout)
    stderr.to_s.should eq(diagnostic)
  end
end

private def check_factory_guards(name : String, expected : String, *, roots : Int32, &)
  fixture = File.join(__DIR__, "fixtures/instance-bridge-#{name}")
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch(name) do |scratch|
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq(expected)
    host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-bridge-independent-factories/choice_roots.c"))
    manifest = partial_graph_test_manifest(scratch)
    %w(debug release).each do |mode|
      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each_with_index do |schedule, index|
        output = File.join(scratch, "#{mode}-#{index}")
        observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true,
          instance_optimization: schedule, manifest: manifest,
          transform_ir: ->(ir : String) { instrument_partial_graph_roots(ir) }, link_object: host)
        plan = observed.report.not_nil!.instance_plan
        factory = plan.method_irs.find! { |entry| entry.method.name == "choose" }
        body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(factory), "ptr")
        slots = body.scan(/store volatile ptr %\w+, ptr (%result_root(?:_\d+)?)\n/).map(&.[1])
        slots.size.should eq(4)
        yield body, slots, schedule.direct?
        check_choice_roots(output, "#{mode} #{schedule}", oracle[:stdout], roots)
      end
    end
  end
end

describe "ProductCompiler dynamic graph returns" do
  it "propagates range proofs through nested factory selections while retaining physical roots" do
    expected = "45\n45\n23\n23\n23\n23\n34\n34\n34\n34\n45\n45\n12\n100\n"
    check_factory_guards("propagated-ranges", expected, roots: 54) do |body, _slots, direct|
      comparisons = body.scan(/(%link_condition_\d+) = icmp sgt i32 %argument, (\d+)\n/)
      comparisons.map(&.[2]).sort.should eq(direct ? %w(10 15 20 25 30 35) : %w(10 20 30 35))
      selections = body.scan(/= select i1 %link_condition_\d+, ptr /)
      selections.size.should eq(direct ? 6 : 4)
    end
  end

  it "reduces repeated and inverted factory guards while retaining every physical root" do
    check_factory_guards("nested-guards", "12\n34\n34\n100\n", roots: 14) do |body, slots, direct|
      conditions = body.scan(/(%link_condition_\d+) = icmp sgt i32 %argument, 0\n/)
      conditions.size.should eq(1)
      selections = body.scan(/= select i1 (%link_condition_\d+), ptr /)
      selections.size.should eq(direct ? 3 : 1)
      selections.each { |selection| selection[1].should eq(conditions.first[1]) }
      unless direct
        body.should match(/select i1 #{conditions.first[1]}, ptr #{slots[0]}, ptr #{slots[2]}\n/)
      end
    end
  end

  it "reduces implied threshold guards without losing physical roots" do
    check_factory_guards("threshold-guards", "12\n23\n23\n23\n34\n34\n100\n", roots: 26) do |body, slots, direct|
      comparisons = body.scan(/(%link_condition_\d+) = icmp sgt i32 %argument, (\d+)\n/)
      comparisons.map(&.[2]).sort.should eq(direct ? %w(10 15 20) : %w(10 20))
      body.scan(/= select i1 %link_condition_\d+, ptr /).size.should eq(direct ? 4 : 2)
      unless direct
        conditions = comparisons.to_h { |match| {match[2], match[1]} }
        middle = body.match(/(%\w+) = select i1 #{conditions["10"]}, ptr #{slots[1]}, ptr #{slots[2]}\n/).not_nil![1]
        body.should match(/select i1 #{conditions["20"]}, ptr #{slots[0]}, ptr #{middle}\n/)
      end
    end
  end

  it "reduces equivalent threshold branches without losing physical roots" do
    check_factory_guards("equivalent-guards", "34\n23\n23\n23\n23\n12\n34\n100\n", roots: 30) do |body, slots, direct|
      comparisons = body.scan(/(%link_condition_\d+) = icmp sgt i32 %argument, (\d+)\n/)
      if direct
        comparisons.map(&.[2]).sort.should eq(%w(10 15 20))
        body.scan(/= select i1 %link_condition_\d+, ptr /).size.should eq(4)
      else
        comparisons.map(&.[2]).sort.should eq(%w(10 20))
        body.scan(/= select i1 %link_condition_\d+, ptr /).size.should eq(2)
        conditions = comparisons.to_h { |match| {match[2], match[1]} }
        middle = body.match(/(%\w+) = select i1 #{conditions["10"]}, ptr #{slots[1]}, ptr #{slots[2]}\n/).not_nil![1]
        body.should match(/select i1 #{conditions["20"]}, ptr #{slots[0]}, ptr #{middle}\n/)
      end
    end
  end

  it "reuses a masked inverse selection across a collecting allocation" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-inverted-choice")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("inverted-choice") do |scratch|
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("72\n72\n12\n93\n73\n13\n100\n")
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-bridge-independent-factories/choice_roots.c"))
      manifest = partial_graph_test_manifest(scratch)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields,
          manifest: manifest, transform_ir: ->(ir : String) { instrument_partial_graph_roots(ir) }, link_object: host)
        calls = observed.report.not_nil!.instance_plan.program.invocations
        ir = observed.assembler_input.not_nil!
        producers = calls.select { |call| call.method_ir.method.name == "choose" }
        items = calls.select { |call| call.method_ir.method.name == "item" }
        links = calls.select { |call| call.method_ir.method.name == "link" }
        reads = calls.select { |call| call.method_ir.method.name == "read" }
        producers.size.should eq(3)
        items.size.should eq(3)
        links.size.should eq(3)
        reads.size.should eq(7)
        ir.should contain("@instance_roots = internal global [14 x ptr]")
        ir.scan(/%choice_root_\w+ = select i1 /).size.should eq(6)
        barrier = ir.rindex("call ptr @adamas_spec_allocate(").not_nil!
        producers.each_with_index do |producer, index|
          # A and B both yield Y for item. The link's inner choice
          # distinguishes B from C, where the item predicate is inverted.
          comparisons = ir.scan(/(%\w+) = icmp eq ptr %selected_root_#{producer.result_id}, %root_slot_\d+\n/)
          comparisons.size.should eq(2)
          item = items[index]
          link = links[index]
          item_slot = ir.match(/%value_#{item.result_id} = load volatile ptr, ptr (%\w+)\n/).not_nil![1]
          link_slot = ir.match(/%value_#{link.result_id} = load volatile ptr, ptr (%\w+)\n/).not_nil![1]
          item_select = ir.match(/#{item_slot} = select i1 (%\w+), ptr %\w+, ptr %\w+\n/).not_nil!
          outer = ir.match(/#{link_slot} = select i1 (%\w+), ptr %\w+, ptr #{item_slot}\n/).not_nil!
          item_select[1].should_not eq(outer[1])
          comparisons.map(&.[1]).should contain(item_select[1])
          comparisons.map(&.[1]).should contain(outer[1])
          ir.index("%value_#{item.result_id} = load volatile ptr, ptr #{item_slot}\n").not_nil!.should be < barrier
          ir.index("%value_#{link.result_id} = load volatile ptr, ptr #{link_slot}\n").not_nil!.should be > barrier
          ir.should contain("%receiver_#{reads[index].result_id} = load volatile ptr, ptr #{item_slot}\n")
          ir.should contain("%receiver_#{reads[index + 3].result_id} = load volatile ptr, ptr #{link_slot}\n")
        end
        check_choice_roots(output, mode, oracle[:stdout], 14)
      end
    end
  end

  it "projects repeated targets without losing predicates needed by later getters" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-repeated-choice")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("repeated-choice") do |scratch|
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(fixture)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("12\n72\n72\n13\n13\n73\n100\n")
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-bridge-independent-factories/choice_roots.c"))
      manifest = partial_graph_test_manifest(scratch)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(fixture, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields,
          manifest: manifest, transform_ir: ->(ir : String) { instrument_partial_graph_roots(ir) }, link_object: host)
        plan = observed.report.not_nil!.instance_plan
        ir = observed.assembler_input.not_nil!
        calls = plan.program.invocations
        producers = calls.select { |call| call.method_ir.method.name == "choose" }
        items = calls.select { |call| call.method_ir.method.name == "item" }
        links = calls.select { |call| call.method_ir.method.name == "link" }
        reads = calls.select { |call| call.method_ir.method.name == "read" }
        producers.size.should eq(3)
        items.size.should eq(3)
        links.size.should eq(3)
        ir.should contain("@instance_roots = internal global [13 x ptr]")
        # The item targets are [left, right, right] and the link targets
        # are [left, left, right]. Each needs a different predicate.
        producers.each do |producer|
          ir.scan(/icmp eq ptr %selected_root_#{producer.result_id}, %root_slot_\d+\n/).size.should eq(2)
        end
        barrier = ir.rindex("call ptr @adamas_spec_allocate(").not_nil!
        (items + links).each_with_index do |getter, index|
          prefix = "%choice_root_#{getter.result_id}"
          ir.scan(/#{prefix}_cmp_\d+ = icmp eq ptr /).size.should eq(1)
          selects = ir.scan(/(#{prefix}_select_\d+) = select i1 /)
          selects.size.should eq(1)
          slot = selects.first[1]
          ir.index("%value_#{getter.result_id} = load volatile ptr, ptr #{slot}\n").not_nil!.should be < barrier
          ir.index("%receiver_#{reads[index].result_id} = load volatile ptr, ptr #{slot}\n").not_nil!.should be > barrier
        end
        check_choice_roots(output, mode, oracle[:stdout], 13)
      end
    end
  end

  it "reuses equivalent fields of each selected holder across collection" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-repeated-choice")
    original = File.read(File.join(fixture, "main.cr"))
    source = original.sub("second = ::Holder.new(right, left)", "second = ::Holder.new(right, right)")
      .sub("barrier = Node.new(99)\n", "")
      .sub("al = a.link(0)", "barrier = Node.new(99)\nal = a.link(0)")
    source.should_not eq(original)
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("equivalent-choice-fields") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("12\n72\n72\n13\n73\n73\n100\n")
      manifest = partial_graph_test_manifest(scratch)
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-bridge-independent-factories/choice_roots.c"))
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields,
          manifest: manifest, transform_ir: ->(ir : String) { instrument_partial_graph_roots(ir) }, link_object: host)
        calls = observed.report.not_nil!.instance_plan.program.invocations
        ir = observed.assembler_input.not_nil!
        items = calls.select { |call| call.method_ir.method.name == "item" }
        links = calls.select { |call| call.method_ir.method.name == "link" }
        reads = calls.select { |call| call.method_ir.method.name == "read" }
        items.size.should eq(3)
        links.size.should eq(3)
        reads.size.should eq(7)
        ir.scan(/%choice_root_\w+ = select i1 /).size.should eq(3)
        barrier = ir.rindex("call ptr @adamas_spec_allocate(").not_nil!
        slots = [] of String
        items.each_with_index do |item, index|
          slot = ir.match(/%value_#{item.result_id} = load volatile ptr, ptr (%\w+)\n/).not_nil![1]
          slots << slot
          ir.index("%value_#{item.result_id} = load volatile ptr, ptr #{slot}\n").not_nil!.should be < barrier
          ir.index("%value_#{links[index].result_id} = load volatile ptr, ptr #{slot}\n").not_nil!.should be > barrier
          ir.should contain("%receiver_#{reads[index].result_id} = load volatile ptr, ptr #{slot}\n")
          ir.should contain("%receiver_#{reads[index + 3].result_id} = load volatile ptr, ptr #{slot}\n")
        end
        slots.uniq.size.should eq(3)
        check_choice_roots(output, mode, oracle[:stdout], 13)
      end
    end
  end

  it "combines independent factory choices and reloads the saved selection after collection" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-independent-factories")
    original = File.read(File.join(fixture, "main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("independent-factory-choices") do |scratch|
      manifest = partial_graph_test_manifest(scratch)
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "choice_roots.c"))
      # Reverse both levels. Each call takes both arms across the two inputs.
      flipped = original.sub("local(11)", "local(91)").sub("local(71)", "local(21)")
        .sub("a = factory.wrap(left, right, 1)", "a = factory.wrap(left, right, 0)")
        .sub("b = factory.wrap(left, right, 0)", "b = factory.wrap(left, right, 1)")
      {
        {"original", original, "17\n12\n75\n72\n15\n11\n11\n72\n13\n14\n11\n"},
        {"flipped", flipped, "17\n22\n95\n92\n25\n11\n92\n11\n23\n24\n11\n"},
      }.each do |variant, source, expected|
        project = File.join(scratch, variant)
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), source)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(expected)
        %w(debug release).each do |mode|
          {
            {"direct", NATIVE_INSTANCE_PRODUCT_ROOT, AdamasV2::NativeInstanceOptimizationMode::Direct},
            {"forwarded", NATIVE_INSTANCE_PRODUCT_ROOT, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
            {"partial", manifest, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
          }.each do |name, runtime, schedule|
            output = File.join(scratch, "#{variant}-#{mode}-#{name}")
            gc = name == "partial"
            observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
              instance_optimization: schedule, manifest: runtime,
              transform_ir: gc ? ->(ir : String) { instrument_partial_graph_roots(ir) } : nil,
              link_object: gc ? host : nil)
            plan = observed.report.not_nil!.instance_plan
            ir = observed.assembler_input.not_nil!
            roots = gc ? 11 : 13
            ir.should contain("@instance_roots = internal global [#{roots} x ptr]")
            {"item" => 4, "link" => 5}.each do |method_name, count|
              method = plan.method_irs.find! { |entry| entry.method.name == method_name }
              calls = plan.program.invocations.select { |call| call.method_ir == method }
              calls.size.should eq(count)
              calls.each_with_index do |call, index|
                id = call.result_id
                # The selected alias was overwritten. Its own next read is
                # exact, but either independent cycle may now be stale.
                keep = name == "direct" || (method_name == "link" && index >= 3)
                ir.includes?("%value_#{id} = call ptr @#{plan.method_symbol(method)}(").should eq(keep)
                if !keep && method_name == "link" && index == 2
                  ir.should contain("%value_#{id} = load volatile ptr, ptr %root_slot_0\n")
                end
              end
            end
            if name != "direct"
              saved = plan.program.invocations.find!(&.direct_reference_getter?)
              read = plan.program.invocations.find! { |call| call.method_ir.method.name == "read" }
              ir.should contain("%receiver_#{read.result_id} = load volatile ptr, ptr %choice_root_#{saved.result_id}_select_0\n")
              # The four independent selections share ordinals in pairs.
              # Each comparison feeds every projection of its own producer.
              factories = plan.program.invocations.select(&.method_ir.return_choice)
              factories.size.should eq(4)
              predicates = factories.map do |factory|
                comparisons = ir.scan(/(%\w+) = icmp eq ptr %selected_root_#{factory.result_id}, %root_slot_\d+\n/)
                comparisons.size.should eq(1)
                comparisons.first[1]
              end
              predicates.uniq.size.should eq(4)
              items = plan.program.invocations.select { |call| call.method_ir.method.name == "item" }
              item_slots = items.map do |item|
                ir.match(/%value_#{item.result_id} = load volatile ptr, ptr (%\w+)\n/).not_nil![1]
              end
              item_slots[0].should_not eq(item_slots[1])
              item_slots[2].should eq(item_slots[1])
              item_slots[3].should eq(item_slots[0])
              {0, 1}.each do |index|
                ir.should contain("#{item_slots[index]} = select i1 #{predicates[2 + index]}, ptr ")
              end
              if gc
                # The instrumented allocator collects between the two uses
                # of the second holder. Only the slot address is reused.
                before = ir.index("%value_#{items[1].result_id} = load volatile ptr").not_nil!
                request = ir.index("call ptr @adamas_spec_allocate(", before).not_nil!
                request.should be < ir.index("%value_#{items[2].result_id} = load volatile ptr, ptr #{item_slots[1]}\n").not_nil!
              end
              links = plan.program.invocations.select { |call| call.method_ir.method.name == "link" }
              nested = [] of Tuple(String, String)
              links.first(2).each_with_index do |link, index|
                slot = ir.match(/%value_#{link.result_id} = load volatile ptr, ptr (%\w+)\n/).not_nil![1]
                selection = ir.match(/#{slot} = select i1 #{predicates[2 + index]}, ptr (%\w+), ptr (%\w+)\n/).not_nil!
                arms = Set{selection[1], selection[2]}
                arms.size.should eq(2)
                predicates.first(2).each do |predicate|
                  arms.any? { |arm| ir.includes?("#{arm} = select i1 #{predicate}, ptr ") }.should be_true
                end
                nested << {selection[1], selection[2]}
              end
              nested[0].should eq(nested[1])
              ir.scan(/%choice_root_\w+ = select i1 /).size.should eq(6)
            end
            unless gc
              native_reference_program_output(output).should eq(oracle[:stdout])
              next
            end
            check_choice_roots(output, "#{mode} #{variant}", oracle[:stdout], 11)
          end
        end
      end
    end
  end

  it "preserves a selected self link and item across a second factory call" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-selected-factory/main.cr")
    original = File.read(fixture)
    source = original.sub("  def bump", "  def make(value : ::Int32) : ::Payload\n    obj = ::Payload.new(value)\n    obj\n  end\n\n  def bump")
      .sub("another : ::Payload) : ::Holder", "another : ::Payload, choice : ::Int32) : ::Holder")
      .sub("    chosen = made\n    chosen", "    if choice > 0\n      made\n    else\n      discarded\n    end")
    source = source.split("first_payload =", 2).first + <<-CRYSTAL
      first_payload = Payload.new(11)
      second_payload = first_payload.make(71)
      factory = Holder.new(first_payload, 99)
      first = factory.fresh(first_payload, second_payload, 0)
      saved = first.link(0).item(0)
      second = factory.fresh(first_payload, second_payload, 1)
      current = second.link(0).item(0)
      puts(saved.bump(1))
      puts(current.bump(1))
      CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("selected-factory-self-item") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("12\n72\n")
      %w(debug release).each do |mode|
        {AdamasV2::NativeInstanceOptimizationMode::Direct,
         AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          output = File.join(scratch, "#{mode}-#{schedule}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true, instance_optimization: schedule)
          plan = observed.report.not_nil!.instance_plan
          ir = observed.assembler_input.not_nil!
          calls = plan.program.invocations
          factories = calls.select { |call| call.method_ir.method.name == "fresh" }
          factories.size.should eq(2)
          payload = calls.find! { |call| call.method_ir.method.name == "make" }
          constructed = plan.construction_root_slot(0)
          returned = plan.invocation_result_root_slot(payload.result_id).not_nil!
          constructed.should_not eq(returned)
          %w(link item).each do |name|
            method = plan.method_irs.find! { |entry| entry.method.name == name && entry.method.owner.qualified_name == "Holder" }
            ir.scan(/call ptr @#{plan.method_symbol(method)}\(/).size.should eq(schedule.scalar_replace_local_fields? ? 0 : 2)
          end
          if schedule.scalar_replace_local_fields?
            items = calls.select { |call| call.method_ir.method.name == "item" }
            items.size.should eq(2)
            bumps = calls.select { |call| call.method_ir.method.name == "bump" }
            items.each_with_index do |item, index|
              # The true arm returns the second constructor. Its item comes
              # from make(), while the other arm holds a main construction.
              id = item.result_id
              target = "%choice_root_#{id}_select_1"
              slot = plan.invocation_root_slot(factories[index].result_id).not_nil! + 1
              ir.should contain("%choice_root_#{id}_cmp_1 = icmp eq ptr %selected_root_#{factories[index].result_id}, %root_slot_#{slot}\n")
              ir.should contain("#{target} = select i1 %choice_root_#{id}_cmp_1, ptr %root_slot_#{returned}, ptr %root_slot_#{constructed}\n")
              ir.should contain("%value_#{id} = load volatile ptr, ptr #{target}\n")
              ir.should contain("%receiver_#{bumps[index].result_id} = load volatile ptr, ptr #{target}\n")
            end
          end
          native_reference_program_output(output).should eq(oracle[:stdout])
        end
      end
    end
  end

  it "selects a physical root slot at the return and reloads it at each use" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-partial-graphs")
    original = File.read(File.join(fixture, "main.cr"))
    source = original.sub("    first = ::Node.new(value)\n    dead_a = ::Node.new(20)",
      "    dead_a = ::Node.new(20)\n    first = ::Node.new(value)")
    source.should_not eq(original)
    source = source.sub("    first\n  end\nend", <<-CRYSTAL_BODY
        selected = second
        if value > 11
          selected
        else
          third
        end
      end
      end
      CRYSTAL_BODY
    )
    source.should contain("if value > 11")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("dynamic-graph-return") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("51\n12\n34\n34\n51\n72\n11\n")
      manifest = partial_graph_test_manifest(scratch)
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "partial_graph_roots.c"))
      %w(debug release).each do |mode|
        {
          {"direct", NATIVE_INSTANCE_PRODUCT_ROOT, AdamasV2::NativeInstanceOptimizationMode::Direct},
          {"default", NATIVE_INSTANCE_PRODUCT_ROOT, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
          {"partial", manifest, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
        }.each do |name, runtime, schedule|
          output = File.join(scratch, "#{mode}-#{name}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: schedule, manifest: runtime)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          ir = observed.assembler_input.not_nil!
          body = native_instance_function(ir, plan.method_symbol(local), "ptr")
          body.scan(/call ptr @GC_malloc\(/).size.should eq(name == "partial" ? 3 : 6)
          body.should match(/select i1 .*ptr %result_root(?:_\d+)?, ptr %result_root(?:_\d+)?/)
          selections = ir.scan(/(%selected_root_\d+) = call ptr @#{plan.method_symbol(local)}\(/)
          selections.size.should eq(2)
          selections.each do |selection|
            ir.should contain("load volatile ptr, ptr #{selection[1]}")
          end
          link = plan.method_irs.find! { |entry| entry.method.name == "link" && entry.method.owner.qualified_name == "Node" }
          link_calls = ir.scan(/call ptr @#{plan.method_symbol(link)}\(/).size
          link_calls.should eq(name == "direct" ? 6 : 0)
          if name != "direct"
            getters = plan.program.invocations.select { |call| call.method_ir == link }
            getters.size.should eq(6)
            getters.each do |getter|
              ir.should match(/%value_#{getter.result_id} = load volatile ptr, ptr %(?:choice_root_\d+_select_\d+|selected_root_\d+|root_slot_\d+)\b/)
            end
          end
          native_reference_program_output(output).should eq(oracle[:stdout])
        end
        output = File.join(scratch, "#{mode}-gc")
        observe_native_instance_emission(project, output, mode,
          transform_ir: ->(ir : String) { instrument_partial_graph_roots(ir) }, link_object: host,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, manifest: manifest)
        check_partial_graph_survivors(File.join(output, "bundle", "bin", "program"), mode, oracle[:stdout])
      end
    end
  end

  it "retains both possible graphs and preserves mutations through the selected identity" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-partial-graphs")
    original = File.read(File.join(fixture, "main.cr"))
    source = original.sub("    first\n  end\nend", <<-CRYSTAL_BODY
        if value > 11
          first
        else
          dead_a
        end
      end
      end
      CRYSTAL_BODY
    )
    source.should_not eq(original)
    source = source.split("puts(one.read(1))", 2).first + <<-CRYSTAL_MAIN
      puts(one.step(1))
      puts(one.link(0).read(1))
      puts(one.link(0).link(0).read(0))
      puts(two.step(2))
      puts(two.link(0).read(1))
      puts(two.link(0).link(0).link(0).read(0))
      puts(owner.read(1))
      saved = one.link(0)
      puts(one.replace(two, 0))
      puts(saved.read(1))
      puts(one.link(0).read(1))
      puts(one.read(1))
      CRYSTAL_MAIN
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("dynamic-graph-closures") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("23\n41\n23\n73\n34\n73\n11\n17\n41\n74\n24\n")
      manifest = partial_graph_test_manifest(scratch)
      %w(debug release).each do |mode|
        {
          {"direct", NATIVE_INSTANCE_PRODUCT_ROOT, AdamasV2::NativeInstanceOptimizationMode::Direct},
          {"default", NATIVE_INSTANCE_PRODUCT_ROOT, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
          {"partial", manifest, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields},
        }.each do |name, runtime, schedule|
          output = File.join(scratch, "#{mode}-#{name}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: schedule, manifest: runtime)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local), "ptr")
          body.scan(/call ptr @GC_malloc\(/).size.should eq(name == "partial" ? 5 : 6)
          body.should match(/select i1 .*ptr %result_root(?:_\d+)?, ptr %result_root(?:_\d+)?/)
          ir = observed.assembler_input.not_nil!
          link = plan.method_irs.find! { |entry| entry.method.name == "link" && entry.method.owner.qualified_name == "Node" }
          getters = plan.program.invocations.select { |call| call.method_ir == link }
          getters.size.should eq(9)
          overwrite = plan.program.invocations.find! { |call| call.method_ir.method.name == "replace" }
          saved, fresh = getters[-2], getters[-1]
          ir.should match(/%value_#{overwrite.result_id} = call i32 @#{plan.method_symbol(overwrite.method_ir)}\(/)
          if name == "direct"
            ir.scan(/call ptr @#{plan.method_symbol(link)}\(/).size.should eq(9)
          else
            ir.scan(/call ptr @#{plan.method_symbol(link)}\(/).size.should eq(0)
            ir.should match(/%value_#{saved.result_id} = load volatile ptr, ptr %/)
            factory = plan.method_irs.find! { |entry| entry.method.name == "local" && entry.method.owner.qualified_name == "Node" }
            two = plan.program.invocations.select { |call| call.method_ir == factory }.last
            ir.should contain("%value_#{fresh.result_id} = load volatile ptr, ptr %selected_root_#{two.result_id}")
          end
          native_reference_program_output(output).should eq(oracle[:stdout])
        end
      end
    end
  end

  it "selects all four nested leaves and preserves slots through keep and pick" do
    original = File.read(File.join(__DIR__, "fixtures/instance-bridge-partial-graphs/main.cr"))
    source = original.split("    first\n  end\nend", 2).first + <<-CRYSTAL
        if value > 30
          if value > 70
            second
          else
            third
          end
        else
          if value > 10
            first
          else
            dead_b
          end
        end
      end

      def keep(other : ::Node) : ::Node
        self
      end

      def pick(other : ::Node) : ::Node
        other
      end
    end

    owner = Node.new(10)
    high = owner.local(71)
    a = owner.local(11).keep(high)
    b = high.pick(owner.local(30 + 1))
    low = owner.local(10)
    puts(a.read(1))
    puts(b.read(1))
    puts(high.read(1))
    puts(low.read(1))
    CRYSTAL
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("nested-graph-return") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("12\n51\n34\n41\n")
      manifest = partial_graph_test_manifest(scratch)
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields, manifest: manifest)
        plan = observed.report.not_nil!.instance_plan
        ir = observed.assembler_input.not_nil!
        ir.should contain("@instance_roots = internal global [21 x ptr]")
        factories = plan.program.invocations.select { |call| call.method_ir.method.name == "local" }
        reads = plan.program.invocations.select { |call| call.method_ir.method.name == "read" }
        factories.size.should eq(4)
        reads.size.should eq(4)
        [1, 2, 0, 3].each_with_index do |factory, index|
          ir.should contain("%receiver_#{reads[index].result_id} = load volatile ptr, ptr %selected_root_#{factories[factory].result_id}\n")
        end
        native_reference_program_output(output).should eq(oracle[:stdout])
      end
    end
  end
end

describe "ProductCompiler repeated projected field reads" do
  it "checks overflow after a write through the selected alias" do
    fixture = File.join(__DIR__, "fixtures", "instance-bridge-selective-writes")
    source = File.read(File.join(fixture, "main.cr")).sub("b = ::Node.new(20)", "b = ::Node.new(2147483644)")
    source = source.sub("    a.link(0).read(4)", "    a.link(0).read(1)\n    a.link(0).read(0)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("selective-overflow") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      oracle[:stderr].should contain("OverflowError")
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        observed.assembler_input.not_nil!.scan(/= select i1 %link_condition_\d+, i32 /).size.should eq(2)
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
          output: stdout, error: stderr)
        status.exit_signal?.should eq(Signal::TRAP), stderr.to_s
        stdout.to_s.should be_empty
      end
    end
  end

  it "retains selections across unrelated scalar and link writes but refreshes after an alias write" do
    project = File.join(__DIR__, "fixtures", "instance-bridge-selective-writes")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("27\n34\n34\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("selective-writes") do |scratch|
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        plan = observed.report.not_nil!.instance_plan
        local = plan.method_irs.find! { |entry| entry.method.name == "local" }
        body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
        selected = body.scan(/(%linked_scalar_\d+) = select i1 %link_condition_\d+, i32 /).map(&.[1])
        selected.size.should eq(2)
        adds = body.scan(/@llvm\.sadd\.with\.overflow\.i32\(i32 (%linked_scalar_\d+), i32 (\d+)\)/)
        adds.map { |m| {m[1], m[2].to_i} }.should eq([
          {selected[0], 1}, {selected[0], 2}, {selected[0], 3}, {selected[1], 4},
        ])
        native_reference_program_output(output).should eq(oracle[:stdout])
      end
    end
  end

  it "keeps x and y selections distinct when a setter reorders identical leaves" do
    project = File.join(__DIR__, "fixtures", "instance-bridge-reordered-maps")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("25\n35\n25\n35\n11\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("reordered-maps") do |scratch|
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        native_reference_program_output(output).should eq(oracle[:stdout])
        observed.assembler_input.not_nil!.scan(/= select i1 %link_condition_\d+, i32 /).size.should eq(2)
      end
    end
  end

  it "shares field selection until an alias writes the selected field" do
    project = File.join(__DIR__, "fixtures", "instance-bridge-read-ranges")
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq("27\n34\n34\n")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("read-ranges") do |scratch|
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        plan = observed.report.not_nil!.instance_plan
        local = plan.method_irs.find! { |entry| entry.method.name == "local" }
        body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
        selected = body.scan(/(%linked_scalar_\d+) = select i1 %link_condition_\d+, i32 /).map(&.[1])
        selected.size.should eq(2)
        # Each read keeps its own checked add. The alias update also adds 3.
        adds = body.scan(/@llvm\.sadd\.with\.overflow\.i32\(i32 (%linked_scalar_\d+), i32 (\d+)\)/)
        adds.map { |m| {m[1], m[2].to_i} }.should eq([
          {selected[0], 1}, {selected[0], 2}, {selected[1], 3}, {selected[1], 4},
        ])
        body.scan(/call ptr @GC_malloc\(/).size.should eq(4)
        native_reference_program_output(output).should eq(oracle[:stdout])
      end
    end
  end

  it "publishes both link targets before collection after a shared read" do
    fixture = File.join(__DIR__, "fixtures", "instance-bridge-local-choice")
    source = File.read(File.join(fixture, "main.cr")).sub("    barrier =",
      "    a.link(0).read(2)\n    a.step(1)\n    a.link(0).read(3)\n    barrier =")
    # The longer trace needs the nested-choice budget. Preserve the
    # observer's positive/negative split for every input.
    source = source.sub("      a.replace(b, 0)",
      "      if value > 5\n        a.replace(b, 0)\n      else\n        a.replace(b, 0)\n      end")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("read-ranges-gc") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(fixture, "root_order.c"))
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          transform_ir: ->(ir : String) { expose_native_root_slots(ir) }, link_object: host,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        plan = observed.report.not_nil!.instance_plan
        plan.root_slot_count.should eq(5)
        # Two reads before the fifth request share one selection. The last
        # read must rebuild it after the allocation and forced collection.
        observed.assembler_input.not_nil!.scan(/= select i1 %link_condition_\d+, i32 /).size.should eq(2)
        executable = File.join(output, "bundle", "bin", "program")
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(executable, args: ["0", "updated-holder"], output: stdout, error: stderr)
        status.success?.should be_true, stderr.to_s
        stdout.to_s.should eq(oracle[:stdout])
        stderr.to_s.should be_empty
      end
    end
  end

  it "traps in either discarded checked read even when the final read is safe" do
    fixture = File.join(__DIR__, "fixtures", "instance-bridge-read-ranges")
    source = File.read(File.join(fixture, "main.cr")).sub("b = ::Node.new(20)", "b = ::Node.new(2147483646)")
    # No later alias update or read may account for the expected trap.
    source = source.sub("    b_alias.step(3)\n    a.link(0).read(3)\n    a.link(0).read(4)", "    a.link(0).read(0)")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("read-ranges-overflow") do |scratch|
      {1, 2}.each do |first|
        project = File.join(scratch, "source-#{first}")
        Dir.mkdir(project)
        variant = source.sub("    a.link(0).read(1)\n    a.link(0).read(2)",
          "    a.link(0).read(#{first})\n    a.link(0).read(#{3 - first})")
        File.write(File.join(project, "main.cr"), variant)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_false
        oracle[:stderr].should contain("OverflowError")
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{mode}-#{first}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
          llvm = observed.assembler_input.not_nil!
          llvm.scan(/= select i1 %link_condition_\d+, i32 /).size.should eq(1)
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
            output: stdout, error: stderr)
          status.exit_signal?.should eq(Signal::TRAP), stderr.to_s
          stdout.to_s.should be_empty
        end
      end
    end
  end
end

private def check_link_restoration_at_collection(fixture : String, before : Int32, partial : Bool = false, &)
  observer = File.read(File.join(__DIR__, "fixtures/instance-bridge-guarded-write/observe.c"))
  last = "    a.link(0).link(0).read(#{before})"
  source = File.read(File.join(__DIR__, "fixtures", fixture, "main.cr")).sub(last,
    "#{last}\n    barrier = ::Node.new(99)\n    a.link(0).link(0).read(#{before + 1})")
  if partial
    source = source.sub("if value > 10\n      hub.replace(b, 0)", "if value > 11\n      hub.replace(b, 0)")
    observer = observer.sub("input > 10 ? 2 : 5", "input > 11 ? 2 : 5")
  end
  check_physical_link_roots(source, observer, partial ? {3, 2} : nil) { |adds| yield adds }
end

private def check_physical_link_roots(source, observer_source, select_counts, &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("guarded-link-gc") do |scratch|
    project = File.join(scratch, "source")
    Dir.mkdir(project)
    File.write(File.join(project, "main.cr"), source)
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
    oracle[:success].should be_true, oracle[:stderr]
    observer = File.join(scratch, "observe.c")
    File.write(observer, observer_source)
    host = compile_native_instance_probe_host(scratch, observer)
    %w(debug release).each do |mode|
      output = File.join(scratch, mode)
      observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
        transform_ir: ->(ir : String) {
          count = ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1]
          expose_native_root_slots(ir) + "\ndefine i64 @adamas_spec_root_count() { ret i64 #{count} }\n"
        }, link_object: host,
        instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      plan = observed.report.not_nil!.instance_plan
      local = plan.method_irs.find! { |entry| entry.method.name == "local" }
      body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
      adds = body.scan(/@llvm\.sadd\.with\.overflow\.i32\(i32 (%linked_scalar_\d+(?:_\d+)?), i32 (\d+)\)/)
      if select_counts
        barrier = body.rindex(" = call ptr @adamas_spec_allocate(") || raise "missing collection allocation"
        prior = body[0...barrier].scan(/(%linked_scalar_\d+(?:_\d+)?) = select/).map(&.[1])
        prior.size.should eq(select_counts[0]), body
        after = body[barrier..]
        after.scan(/= select i1 %link_condition_\d+, i32 /).size.should eq(select_counts[1]), body
        after.scan(/i32 (%linked_scalar_\d+(?:_\d+)?)/).each do |operand|
          prior.should_not contain(operand[1]), body
        end
      end
      yield adds
      stdout, stderr = IO::Memory.new, IO::Memory.new
      status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
        output: stdout, error: stderr)
      status.success?.should be_true, stderr.to_s
      stdout.to_s.should eq(oracle[:stdout])
    end
  end
end

describe "ProductCompiler guarded link writes" do
  it "publishes the changed physical link across collection on the unreachable path" do
    check_link_restoration_at_collection("instance-bridge-guarded-write", 2) do |adds|
      adds.map(&.[2]).should eq(["1", "2", "3"])
      adds[0][1].should eq(adds[1][1])
      adds[2][1].should_not eq(adds[1][1])
    end
  end

  it "shares a projected value only when the changed link is unreachable" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-guarded-write")
    original = File.read(File.join(fixture, "main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("guarded-link-write") do |scratch|
      {10, 11}.each do |threshold|
        project = File.join(scratch, "source-#{threshold}")
        Dir.mkdir(project)
        source = original.sub("    if value > 10\n      hub.replace", "    if value > #{threshold}\n      hub.replace")
        File.write(File.join(project, "main.cr"), source)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(threshold == 10 ? "42\n22\n22\n" : "42\n52\n22\n")
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{mode}-#{threshold}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
          selected = body.scan(/(%linked_scalar_\d+(?:_\d+)?) = select i1 %link_condition_\d+, i32 /).map(&.[1])
          native_reference_program_output(output).should eq(oracle[:stdout])
          selected.size.should eq(threshold == 10 ? 1 : 3), body
          adds = body.scan(/@llvm\.sadd\.with\.overflow\.i32\(i32 (%linked_scalar_\d+(?:_\d+)?), i32 (\d+)\)/)
          adds.map { |m| {m[1], m[2].to_i} }.should eq([
            {selected[0], 1}, {selected.last, 2},
          ])
        end
      end
    end
  end
end

describe "ProductCompiler guarded scalar writes" do
  it "preserves guarded arithmetic and refreshes overlapping projected values" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-guarded-write/scalar.cr")
    original = File.read(fixture)
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("guarded-scalar-write") do |scratch|
      {10, 9}.each do |delta|
        project = File.join(scratch, "source-#{delta}")
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), original.sub("b.change(10)", "b.change(#{delta})"))
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(delta == 10 ? "11\n12\n32\n" : "11\n21\n32\n")
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{mode}-#{delta}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
          adds = body.scan(/@llvm\.sadd\.with\.overflow\.i32\(i32 (%linked_scalar_\d+(?:_\d+)?), i32 (\d+)\)/)
          adds.map(&.[2]).should eq(["1", "2"]), body
          native_reference_program_output(output).should eq(oracle[:stdout])
          if delta == 10
            adds[0][1].should eq(adds[1][1]), body
          else
            adds[0][1].should_not eq(adds[1][1]), body
          end
        end
      end

      project = File.join(scratch, "overflow")
      Dir.mkdir(project)
      source = original.split("puts(owner.local(", 2).first + "puts(owner.local(2147483647))\n"
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      oracle[:stderr].should contain("OverflowError")
      %w(debug release).each do |mode|
        output = File.join(scratch, "overflow-#{mode}")
        observe_native_instance_emission(project, output, mode,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
          output: stdout, error: stderr)
        status.exit_signal?.should eq(Signal::TRAP), stderr.to_s
        stdout.to_s.should be_empty
      end
    end
  end
end

describe "ProductCompiler compensating link writes" do
  it "splices dominating projections on both sides of a changed guard" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-partial-restoration")
    source = File.read(File.join(fixture, "main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("partial-link-splice") do |scratch|
      {10, 11}.each do |middle_threshold|
        project = File.join(scratch, "source-#{middle_threshold}")
        Dir.mkdir(project)
        # At 11 the second variant observes b, while the final read observes d.
        variant = source.sub("if value > 10\n      hub.replace(d, 0)",
          "if value > #{middle_threshold}\n      hub.replace(d, 0)")
        File.write(File.join(project, "main.cr"), variant)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq("43\n43\n53\n23\n23\n63\n63\n")
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{mode}-#{middle_threshold}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
          adds = body.scan(/@llvm\.sadd\.with\.overflow\.i32\(i32 (%linked_scalar_\d+(?:_\d+)?), i32 (\d+)\)/)
          adds.map(&.[2]).should eq(["1", "2", "3"]), body
          native_reference_program_output(output).should eq(oracle[:stdout])
          final = body.lines.find! { |line| line.includes?("#{adds[2][1]} = select") }
          if middle_threshold == 10
            body.scan(/= select i1 %link_condition_\d+, i32 /).size.should eq(5), body
            final.should contain("i32 #{adds[0][1]}, i32 #{adds[1][1]}")
          else
            final.should_not contain("i32 #{adds[1][1]}")
          end
        end
      end
    end
  end

  it "restores partial selections safely across collection" do
    check_link_restoration_at_collection("instance-bridge-compensating-writes", 3, partial: true) do |adds|
      adds.map(&.[2]).should eq(["1", "2", "3", "4"])
      adds[2][1].should_not eq(adds[1][1])
      adds.first(3).map(&.[1]).should_not contain(adds[3][1])
    end
  end

  it "checks overflow in the changed arm after a partial restoration" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-compensating-writes")
    source = File.read(File.join(fixture, "main.cr")).sub("d = ::Node.new(50)", "d = ::Node.new(2147483647)")
    source = source.sub("if value > 10\n      hub.replace(d, 0)", "if value > 11\n      hub.replace(d, 0)")
    source = source.sub("if value > 10\n      hub.replace(b, 0)", "if value > 11\n      hub.replace(b, 0)")
    source = source.split("puts(owner.local(10))", 2).first + "puts(owner.local(11))\n"
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("partial-link-overflow") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      oracle[:stderr].should contain("OverflowError")
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        plan = observed.report.not_nil!.instance_plan
        local = plan.method_irs.find! { |entry| entry.method.name == "local" }
        body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
        body.scan(/@llvm\.sadd\.with\.overflow\.i32\(i32 %linked_scalar_\d+(?:_\d+)?, i32 (\d+)\)/).map(&.[1]).should eq(["1", "2", "3"]), body
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
          output: stdout, error: stderr)
        status.exit_signal?.should eq(Signal::TRAP), stderr.to_s
        stdout.to_s.should be_empty
      end
    end
  end

  it "reuses the first projection after restoration while preserving the intermediate read" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-compensating-writes")
    original = File.read(File.join(fixture, "main.cr"))
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("compensating-links") do |scratch|
      {10, 11}.each do |threshold|
        project = File.join(scratch, "source-#{threshold}")
        Dir.mkdir(project)
        source = original.sub("if value > 10\n      hub.replace(b, 0)", "if value > #{threshold}\n      hub.replace(b, 0)")
        File.write(File.join(project, "main.cr"), source)
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(threshold == 10 ? "43\n23\n23\n" : "43\n53\n23\n")
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{mode}-#{threshold}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
          selected = body.scan(/(%linked_scalar_\d+(?:_\d+)?) = select i1 %link_condition_\d+, i32 /).map(&.[1])
          adds = body.scan(/@llvm\.sadd\.with\.overflow\.i32\(i32 (%linked_scalar_\d+(?:_\d+)?), i32 (\d+)\)/)
          native_reference_program_output(output).should eq(oracle[:stdout])
          adds.map(&.[2]).should eq(["1", "2", "3"]), body
          selected.size.should eq(threshold == 10 ? 2 : 3), body
          adds[0][1].should eq(selected[0]), body
          adds[1][1].should eq(selected[1]), body
          adds[1][1].should_not eq(adds[0][1]), body
          adds[2][1].should eq(threshold == 10 ? selected[0] : selected.last), body
          if threshold == 11
            first = body.lines.find! { |line| line.includes?("#{selected[0]} = select") }
              .match(/i32 ([^, ]+), i32 ([^, ]+)/).not_nil!
            final = body.lines.find! { |line| line.includes?("#{selected[2]} = select") }
              .match(/i32 ([^, ]+), i32 ([^, ]+)/).not_nil!
            final[1].should eq(first[1]), body
            final[2].should eq(selected[1]), body
          end
        end
      end
    end
  end

  it "keeps restored links and roots physically valid during collection" do
    check_link_restoration_at_collection("instance-bridge-compensating-writes", 3) do |adds|
      adds.map(&.[2]).should eq(["1", "2", "3", "4"])
      adds[1][1].should_not eq(adds[0][1])
      adds[2][1].should eq(adds[0][1])
      adds[3][1].should_not eq(adds[2][1])
    end
  end

  it "retains checked arithmetic on the intermediate projection" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-compensating-writes")
    source = File.read(File.join(fixture, "main.cr")).sub("d = ::Node.new(50)", "d = ::Node.new(2147483647)")
    source = source.split("puts(owner.local(10))", 2).first + "puts(owner.local(11))\n"
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("compensating-links-overflow") do |scratch|
      project = File.join(scratch, "source")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_false
      oracle[:stderr].should contain("OverflowError")
      %w(debug release).each do |mode|
        output = File.join(scratch, mode)
        observe_native_instance_emission(project, output, mode,
          instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
        stdout, stderr = IO::Memory.new, IO::Memory.new
        status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle", "bin", "program"),
          output: stdout, error: stderr)
        status.exit_signal?.should eq(Signal::TRAP), stderr.to_s
        stdout.to_s.should be_empty
      end
    end
  end
end

private def joint_projection_source(cut : Int32) : String
  # Shift the producer and the first path together. The last path still
  # needs y > 0, leaving y == 1 uncovered when x <= 0 and the cut is 1.
  File.read(File.join(__DIR__, "fixtures/instance-bridge-proof-coverage/main.cr"))
    .gsub(/if y > 0(?=\n +a\.replace\(hub, 0\))/, "if y > #{cut}")
end

private def check_projection_values(source : String, expected : String)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("projection-hole") do |scratch|
    project = File.join(scratch, "source")
    Dir.mkdir(project)
    File.write(File.join(project, "main.cr"), source)
    oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
    oracle[:success].should be_true, oracle[:stderr]
    oracle[:stdout].should eq(expected)
    %w(debug release).each do |mode|
      output = File.join(scratch, mode)
      observe_native_instance_emission(project, output, mode,
        instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields)
      native_reference_program_output(output).should eq(oracle[:stdout])
    end
  end
end

private def ordered_projection_source(cut : Int32) : String
  File.read(File.join(__DIR__, "fixtures/instance-bridge-proof-order/main.cr"))
    .sub("if q > 20\n      if y > 1", "if q > 20\n      if y > #{cut}")
end

describe "ProductCompiler disjoint ranges" do
  it "uses the original scalar only on paths covered by the reordered proofs" do
    # Widening the fourth path admits y == 1. At x == 15 it now reads
    # through hub to c (30), while the original scalar is still d (15).
    check_projection_values(ordered_projection_source(1), "22\n32\n22\n32\n17\n62\n")
    check_projection_values(ordered_projection_source(0), "22\n32\n22\n32\n32\n62\n")
  end

  it "rebuilds the selection after collection when a later proof makes a cheaper split" do
    observer = File.read(File.join(__DIR__, "fixtures/instance-bridge-guarded-write/observe.c"))
      .sub("input != 10 + (int32_t)barriers", "input != 5 * (int32_t)barriers - 5")
      .sub("barriers == 3", "barriers == 6")
    {1, 0}.each do |cut|
      program = ordered_projection_source(cut)
        .sub("    a.link(0).link(0).read(2)", "    a.link(0).link(0).read(2)\n    barrier = ::Node.new(99)\n    a.link(0).link(0).read(3)")
      target = cut == 1 ? "input == 15 ? 0 : 2" : "2"
      host = observer.sub("input > 10 ? 2 : 5", "input == 20 ? 5 : #{target}")
      check_physical_link_roots(program, host, {16 - cut, 12}) do |adds|
        adds.map(&.[2]).should eq(["1", "2", "3"])
      end
    end
  end

  it "returns the fresh value in a one-integer hole between proofs" do
    # The first call reads b (20), while the old producer would read d (-1).
    check_projection_values(joint_projection_source(1), "22\n32\n22\n62\n")
  end

  it "expires a joint proof at allocation and keeps the physical links across collection" do
    observer = File.read(File.join(__DIR__, "fixtures/instance-bridge-guarded-write/observe.c"))
      .sub("input != 10 + (int32_t)barriers", "input != (int32_t)barriers - 1")
      .sub("input > 10 ? 2 : 5", "input == 2 ? 5 : 2")
      .sub("barriers == 3", "barriers == 4")
    {0, 1}.each do |cut|
      program = joint_projection_source(cut)
        .sub("    a.link(0).link(0).read(2)", "    a.link(0).link(0).read(2)\n    barrier = ::Node.new(99)\n    a.link(0).link(0).read(3)")
      check_physical_link_roots(program, observer, {9 + cut, 7}) do |adds|
        adds.map(&.[2]).should eq(["1", "2", "3"])
      end
    end
  end

  it "keeps the physical links and expires a shared range proof at allocation" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-proof-reuse/main.cr"))
      .sub("    a.link(0).link(0).read(2)", "    a.link(0).link(0).read(2)\n    barrier = ::Node.new(99)\n    a.link(0).link(0).read(3)")
    # Both outer visits use hub, while the gap must publish hub2.
    observer = File.read(File.join(__DIR__, "fixtures/instance-bridge-guarded-write/observe.c"))
      .sub("input != 10 + (int32_t)barriers", "input != 1 + 10 * (int32_t)barriers")
      .sub("input > 10 ? 2 : 5", "input == 11 ? 5 : 2")
    {0, 1}.each do |old_cut|
      # At 1 the shifted producer reaches d. It cannot replace the
      # shared y selection even though it still agrees above 20.
      program = source.sub("if x > 0", "if x > #{old_cut}")
      check_physical_link_roots(program, observer, {5 + old_cut, 4}) do |adds|
        adds.map(&.[2]).should eq(["1", "2", "3"])
      end
    end
  end

  it "preserves shared projections and a boundary mismatch" do
    fixture = File.join(__DIR__, "fixtures/instance-bridge-disjoint-ranges")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("disjoint-ranges") do |scratch|
      source = File.read(File.join(fixture, "main.cr"))
      near = File.join(scratch, "near")
      Dir.mkdir(near)
      # At x == 11 the old projection now reaches d instead of hub.
      File.write(File.join(near, "main.cr"), source.sub("if x > 10", "if x > 11"))
      {fixture, near}.each_with_index do |project, index|
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq("32\n22\n52\n52\n32\n22\n")
        %w(debug release).each do |mode|
          output = File.join(scratch, "#{index}-#{mode}")
          observed = observe_native_instance_emission(project, output, mode, report_enabled: true,
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields,
            manifest: partial_graph_test_manifest(scratch))
          plan = observed.report.not_nil!.instance_plan
          local = plan.method_irs.find! { |entry| entry.method.name == "local" }
          body = native_instance_function(observed.assembler_input.not_nil!, plan.method_symbol(local))
          selects = body.scan(/(%linked_scalar_\d+(?:_\d+)?) = select i1 (%link_condition_\d+), i32 ([^,\n]+), i32 ([^\n]+)/)
          selects.size.should eq(index == 0 ? 5 : 6), body
          # The old root represents hub on both outer ranges and d in the middle.
          # The new projection may reuse it on both outer ranges only when
          # x == 11 still reaches hub in the old projection.
          old_root = selects[2][1]
          if index == 0
            selects[3][4].should eq(old_root), body
            selects[4][3].should eq(old_root), body
            selects[4][4].should eq(selects[3][1]), body
          else
            selects[3..].none? { |choice| choice[3] == old_root || choice[4] == old_root }.should be_true, body
          end
          native_reference_program_output(output).should eq(oracle[:stdout])
        end
      end
    end
  end

  it "preserves six roots and recomputes the entire selection after allocation" do
    source = File.read(File.join(__DIR__, "fixtures/instance-bridge-disjoint-ranges/main.cr"))
    # The observer reads x from the first object and the link from the second.
    source = source.sub("    a = ::Node.new(1)", "    d = ::Node.new(x)\n    a = ::Node.new(1)")
      .sub("    d = ::Node.new(40)\n", "")
      .sub("    a.link(0).link(0).read(2)", "    a.link(0).link(0).read(2)\n    barrier = ::Node.new(99)\n    a.link(0).link(0).read(3)")
    source = source.split("\nowner = ", 2).first + "\nowner = Node.new(0)\nputs(owner.local(-1, 1))\nputs(owner.local(1, 1))\nputs(owner.local(11, -1))\n"
    observer = File.read(File.join(__DIR__, "fixtures/instance-bridge-guarded-write/observe.c"))
      .sub("input != 10 + (int32_t)barriers", "barriers >= 3 || input != ((int32_t[]){-1, 1, 11})[barriers]")
      .sub("input > 10 ? 2 : 5", "(input > 10 || input <= 0) ? 2 : 5")
    check_physical_link_roots(source, observer, {5, 3}) do |adds|
      adds.map(&.[2]).should eq(["1", "2", "3"])
    end
  end
end

# Trace the actual volatile operations, including the loop body. Each allocation
# forces a collection, and the observer compares values with encoded addresses.
private def instrument_native_root_walk(ir : String, wrong_store : Bool) : String
  ir = ir.gsub("@GC_malloc(", "@adamas_spec_allocate(")
  if wrong_store
    original = "  store volatile ptr %root, ptr %slot"
    ir.scan(/#{Regex.escape(original)}/).size.should eq(1)
    ir = ir.sub(original, "  store volatile ptr %root, ptr @instance_roots")
  end

  helper = nil.as(Char?)
  lines = [] of String
  ir.each_line do |line|
    if line.starts_with?("define internal void @instance_republish_roots(")
      helper = 'R'
    elsif line.starts_with?("define internal void @instance_reload_roots(")
      helper = 'P'
    elsif line == "}"
      helper = nil
    end
    lines << line
    if helper
      if match = line.match(/\A  (%\w+) = load volatile ptr, ptr (%\w+)\z/)
        lines << "  call void @adamas_spec_root_event(i32 #{helper.ord}, ptr #{match[2]}, ptr #{match[1]})"
      elsif match = line.match(/\A  store volatile ptr (%\w+), ptr (%\w+|@instance_roots)\z/)
        lines << "  call void @adamas_spec_root_event(i32 #{'S'.ord}, ptr #{match[2]}, ptr #{match[1]})"
      end
    elsif match = line.match(/\A  (%pre_root_\w+) = load volatile ptr, ptr (%root_slot_\d+)\z/)
      lines << "  call void @adamas_spec_root_event(i32 #{'R'.ord}, ptr #{match[2]}, ptr #{match[1]})"
    elsif match = line.match(/\A  store volatile ptr (%pre_root_\w+), ptr (%root_slot_\d+)\z/)
      lines << "  call void @adamas_spec_root_event(i32 #{'S'.ord}, ptr #{match[2]}, ptr #{match[1]})"
    elsif match = line.match(/\A  (%post_root_\w+) = load volatile ptr, ptr (%root_slot_\d+)\z/)
      lines << "  call void @adamas_spec_root_event(i32 #{'P'.ord}, ptr #{match[2]}, ptr #{match[1]})"
    end
  end
  lines.join("\n") + <<-LLVM

    declare void @adamas_spec_root_event(i32, ptr, ptr)
    define ptr @adamas_spec_root_slots() {
    entry:
      ret ptr @instance_roots
    }

    LLVM
end

private def expected_native_root_walk(count : Int32) : String
  String.build do |io|
    count.times do |allocation|
      allocation.times do |slot|
        io << "R #{slot} #{slot}\nS #{slot} #{slot}\n"
      end
      io << "A #{allocation}\n"
      (allocation + 1).times do |slot|
        io << "P #{slot} #{slot}\n"
      end
    end
  end
end

describe "Native instance root walk" do
  it "visits and republishes every physical slot in order across collections" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-root-walk") do |scratch|
      count = 12
      source = <<-CRYSTAL
        class Counter
          def initialize(@value : ::Int32)
          end

          def bump(delta : ::Int32) : ::Int32
            @value + delta
          end
        end

        CRYSTAL
      count.times { |i| source += "counter_#{i} = Counter.new(#{i})\n" }
      source += "puts(counter_#{count - 1}.bump(0))\n"
      File.write(File.join(scratch, "main.cr"), source)
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-root-walk.c"))
      expected = expected_native_root_walk(count)
      # The legacy policy remains available as a quadratic negative control.
      manifest = JSON.parse(File.read(NATIVE_INSTANCE_PRODUCT_ROOT))
      manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-store-reload-after-may-collect-v1")
      legacy_manifest = File.join(scratch, "legacy-manifest.json")
      File.write(legacy_manifest, manifest.to_json)

      {"debug", "release"}.each do |mode|
        {false, true}.each do |wrong_store|
          output = File.join(scratch, "#{mode}-#{wrong_store}")
          transform = ->(ir : String) { instrument_native_root_walk(ir, wrong_store) }
          observe_native_instance_emission(scratch, output, mode: mode, transform_ir: transform, link_object: host, manifest: legacy_manifest)
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(File.join(output, "bundle/bin/program"), clear_env: true, output: stdout, error: stderr)
          status.success?.should be_true, stderr.to_s
          stdout.to_s.should eq("#{count - 1}\n")
          if wrong_store
            expected_lines = expected.lines
            actual_lines = stderr.to_s.lines
            mismatch = (0...expected_lines.size).find { |index| expected_lines[index] != actual_lines[index]? }
            mismatch.should_not be_nil
            expected_lines[mismatch.not_nil!].should eq("S 1 1")
            actual_lines[mismatch.not_nil!]?.should eq("S 0 1")
          else
            stderr.to_s.should eq(expected)
          end
        end
      end
    end
  end
end

# Observe every volatile root access on this straight-line construction/use
# path. The allocator and each use force a collection and check live slots.
private def instrument_selective_native_roots(ir : String, variant : Symbol) : String
  ir = ir.gsub("@GC_malloc(", "@adamas_spec_allocate(")
  if variant == :wrong_store
    ir = replace_native_instance_ir_line(ir,
      "  store volatile ptr %allocated_1, ptr %root_slot_1",
      "  store volatile ptr %allocated_0, ptr %root_slot_1")
  elsif variant == :wrong_use
    line = ir.lines.find! { |entry| entry.matches?(/%receiver_\d+ = load volatile ptr, ptr %root_slot_1\z/) }
    ir = replace_native_instance_ir_line(ir, line, line.sub("%root_slot_1", "%root_slot_0"))
  end

  count = ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1]
  lines = [] of String
  stores = 0
  loads = 0
  ir.each_line do |line|
    if match = line.match(/\A  (%\w+) = load volatile ptr, ptr (%root_slot_\d+)\z/)
      lines << "  call void @adamas_spec_before_use()"
      lines << line
      lines << "  call void @adamas_spec_root_event(i32 #{'U'.ord}, ptr #{match[2]}, ptr #{match[1]})"
      loads += 1
    elsif match = line.match(/\A  store volatile ptr (%\w+), ptr (%root_slot_\d+|%result_root(?:_\d+)?)\z/)
      lines << line
      lines << "  call void @adamas_spec_root_event(i32 #{'S'.ord}, ptr #{match[2]}, ptr #{match[1]})"
      stores += 1
    else
      line.includes?("load volatile ptr").should be_false, "unobserved root load: #{line}"
      line.includes?("store volatile ptr").should be_false, "unobserved root store: #{line}"
      lines << line
    end
  end
  stores.should be > 0
  loads.should be > 0
  lines.join("\n") + <<-LLVM

    declare void @adamas_spec_before_use()
    declare void @adamas_spec_root_event(i32, ptr, ptr)
    define ptr @adamas_spec_root_slots() {
    entry:
      ret ptr @instance_roots
    }
    define i64 @adamas_spec_root_count() {
    entry:
      ret i64 #{count}
    }

    LLVM
end

private def expected_selective_native_roots(count : Int32) : String
  String.build do |io|
    count.times do |index|
      io << "G A #{index}\nA #{index}\nS #{index} #{index}\n"
    end
    count.times do |index|
      io << "G U #{count}\nU #{index} #{index}\n"
    end
  end
end

describe "ProductCompiler selective root publication" do
  it "publishes once and loads only at use across forced collections" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-selective-roots") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-selective-root.c"))
      {8, 16}.each do |count|
        project = File.join(scratch, "project-#{count}")
        FileUtils.mkdir_p(project)
        source = <<-CRYSTAL
          class Counter
            def initialize(@value : ::Int32)
            end

            def bump(delta : ::Int32) : ::Int32
              @value + delta
            end
          end

          CRYSTAL
        count.times { |i| source += "counter_#{i} = Counter.new(#{i})\n" }
        count.times { |i| source += "puts(counter_#{i}.bump(0))\n" }
        File.write(File.join(project, "main.cr"), source)
        expected = expected_selective_native_roots(count)
        expected_output = (0...count).join("\n") + "\n"

        {"debug", "release"}.each do |mode|
          variants = count == 8 ? {:intact, :wrong_store, :wrong_use} : {:intact}
          variants.each do |variant|
            output = File.join(scratch, "#{count}-#{mode}-#{variant}")
            transform = ->(ir : String) { instrument_selective_native_roots(ir, variant) }
            observe_native_instance_emission(project, output, mode: mode, transform_ir: transform, link_object: host)
            stdout = IO::Memory.new
            stderr = IO::Memory.new
            status = Process.run(File.join(output, "bundle/bin/program"), clear_env: true, output: stdout, error: stderr)
            case variant
            when :wrong_store
              status.exit_code?.should eq(13), stderr.to_s
              stderr.to_s.should contain("invalid live root 1 at A 2")
            when :wrong_use
              status.success?.should be_true, stderr.to_s
              stderr.to_s.should eq(expected.sub("U 1 1\n", "U 0 0\n"))
              stdout.to_s.should eq(expected_output.sub("1\n", "0\n"))
            else
              status.success?.should be_true, stderr.to_s
              stdout.to_s.should eq(expected_output)
              stderr.to_s.should eq(expected)
            end
          end
        end
      end
    end
  end
end

describe "ProductCompiler selective factory roots" do
  it "publishes callee allocations into caller slots and reloads receivers at use" do
    project = File.join(__DIR__, "fixtures/instance-bridge-method-allocation")
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-selective-factory") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-selective-root.c"))
      expected = <<-TRACE
        G A 0
        A 0
        S 0 0
        G U 1
        U 0 0
        G A 1
        A 1
        S 1 1
        G A 2
        A 2
        S 2 2
        G U 3
        U 0 0
        G A 3
        A 3
        S 3 3
        G U 4
        U 1 1
        G U 4
        U 3 3
        G U 4
        U 2 2

        TRACE
      {"debug", "release"}.each do |mode|
        output = File.join(scratch, mode)
        transform = ->(ir : String) { instrument_selective_native_roots(ir, :intact) }
        observe_native_instance_emission(project, output, mode: mode, transform_ir: transform, link_object: host)
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(File.join(output, "bundle/bin/program"), clear_env: true, output: stdout, error: stderr)
        status.success?.should be_true, stderr.to_s
        stdout.to_s.should eq("12\n38\n24\n")
        stderr.to_s.should eq(expected)
      end
    end
  end
end

private def last_use_test_manifest(scratch : String, *, partial : Bool = false) : String
  manifest = JSON.parse(File.read(partial ? partial_graph_test_manifest(scratch) : NATIVE_INSTANCE_PRODUCT_ROOT))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-last-use-v3")
  path = File.join(scratch, "last-use-manifest.json")
  File.write(path, manifest.to_json)
  path
end

# Check the actual published slots before allocations and at program exit.
# The host also observes disappearing links after the producer thread exits.
private def instrument_last_use_native_roots(ir : String, variant : Symbol) : String
  first_clear = "  store volatile ptr null, ptr %root_slot_0"
  final_clear = "  store volatile ptr null, ptr %root_slot_2"
  ir.lines.count { |line| line == first_clear }.should eq(1)
  ir.lines.count { |line| line == final_clear }.should eq(1)
  case variant
  when :wrong_clear
    ir = replace_native_instance_ir_line(ir, first_clear, "  store volatile ptr null, ptr %root_slot_1")
  when :clear_live
    ir = replace_native_instance_ir_line(ir, first_clear, "#{first_clear}\n  store volatile ptr null, ptr %root_slot_1")
  when :missing_clear
    ir = replace_native_instance_ir_line(ir, first_clear, "")
  when :missing_final, :retain_final
    ir = replace_native_instance_ir_line(ir, final_clear, "")
  when :empty_read
    load = ir.lines.find! { |line| line.ends_with?(" = load volatile ptr, ptr %root_slot_1") }
    ir = replace_native_instance_ir_line(ir, load, "  store volatile ptr null, ptr %root_slot_1\n#{load}")
  end
  ir = instrument_partial_graph_roots(ir)
  loads = ir.scan(/load volatile ptr/).size
  loads.should be > 0
  ir = ir.gsub(/  (%\w+) = load volatile ptr, ptr %\w+(?=\n)/) do |line, match|
    "#{line}\n  call void @adamas_spec_check_load(ptr #{match[1]})"
  end
  ir.scan(/call void @adamas_spec_check_load/).size.should eq(loads)
  start = ir.index("define i32 @adamas_spec_program() {") || raise "missing program"
  finish = ir.index("\n}", start) || raise "unterminated program"
  body = ir.byte_slice(start, finish - start)
  before_exit = variant == :retain_final ? "  call void @adamas_spec_expect_retained()\n" : ""
  body = replace_native_instance_ir_line(body + "\n", "  ret i32 0",
    "#{before_exit}  call void @adamas_spec_finish()\n  ret i32 0").rstrip
  ir.sub(ir.byte_slice(start, finish - start), body) + <<-LLVM

    declare void @adamas_spec_finish()
    declare void @adamas_spec_check_load(ptr)
    declare void @adamas_spec_expect_retained()

    LLVM
end

describe "ProductCompiler last-use root lifetimes" do
  it "keeps saved dynamic choices rooted across a field overwrite and collection" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("last-use-choices") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      source = File.read(File.join(__DIR__, "fixtures/instance-bridge-independent-factories/main.cr"))
      source = source.sub("later = Node.new(10)\n", "").sub("puts(saved.read(1))", "later = Node.new(10)\nputs(saved.read(1))")
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("17\n12\n75\n72\n15\n11\n11\n72\n13\n14\n11\n")
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-last-use.c"))
      manifest = last_use_test_manifest(scratch, partial: true)
      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
        roots = schedule.direct? ? 13 : 11
        {"debug", "release"}.each do |mode|
          output = File.join(scratch, "#{mode}-#{roots}")
          transform = ->(ir : String) { instrument_last_use_native_roots(ir, :intact) }
          observation = observe_native_instance_emission(project, output, mode, manifest: manifest,
            instance_optimization: schedule, transform_ir: transform, link_object: host)
          ir = observation.assembler_input.not_nil!
          ir.should contain("@instance_roots = internal global [#{roots} x ptr]")
          ir.scan(/store volatile ptr null, ptr %root_slot_\d+\n/).size.should eq(roots)
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = Process.run(File.join(output, "bundle/bin/program"), clear_env: true, output: stdout, error: stderr)
          status.success?.should be_true, "#{mode} #{schedule} #{status}: #{stderr}"
          stderr.to_s.should be_empty
          stdout.to_s.should eq(oracle[:stdout] + "all links collected\n")
        end
      end
    end
  end

  it "retires dead roots while preserving a live alias across collection" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("native-last-use") do |scratch|
      project = File.join(scratch, "project")
      FileUtils.mkdir_p(project)
      File.write(File.join(project, "main.cr"), <<-CRYSTAL)
        class Counter
          def initialize(@value : ::Int32)
          end

          def bump(delta : ::Int32) : ::Int32
            @value + delta
          end
        end

        first = Counter.new(11)
        second = Counter.new(37)
        alias_second = second
        puts(first.bump(1))
        third = Counter.new(53)
        puts(alias_second.bump(1))
        puts(third.bump(1))
        CRYSTAL
      manifest_path = last_use_test_manifest(scratch)
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-last-use.c"))
      {"debug", "release"}.each do |mode|
        variants = mode == "debug" ? {:intact, :wrong_clear, :clear_live, :missing_clear, :missing_final, :empty_read, :retain_final} : {:intact, :retain_final}
        variants.each do |variant|
          output = File.join(scratch, "#{mode}-#{variant}")
          transform = ->(ir : String) { instrument_last_use_native_roots(ir, variant) }
          observation = observe_native_instance_emission(project, output, mode: mode, report_enabled: true,
            transform_ir: transform, link_object: host, manifest: manifest_path)
          observation.report.not_nil!.instance_plan.root_slot_count.should eq(3)
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = Process.run(File.join(output, "bundle/bin/program"), clear_env: true, output: stdout, error: stderr)
          case variant
          when :wrong_clear, :missing_clear
            status.exit_code?.should eq(13), stderr.to_s
            stderr.to_s.should eq("invalid root slot 0 at allocation 2\n")
          when :clear_live
            status.exit_code?.should eq(13), stderr.to_s
            stderr.to_s.should eq("invalid root slot 1 at allocation 2\n")
          when :missing_final
            status.exit_code?.should eq(13), stderr.to_s
            stderr.to_s.should eq("invalid root slot 2 at exit 3\n")
          when :empty_read
            status.exit_code?.should eq(20), stderr.to_s
            stderr.to_s.should eq("empty root read after 3 allocations\n")
          else
            status.success?.should be_true, stderr.to_s
            stderr.to_s.should be_empty
            link_result = variant == :retain_final ? "retained final link" : "all links collected"
            stdout.to_s.should eq("12\n38\n54\n#{link_result}\n")
          end
        end
      end
    end
  end
end

private def root_reuse_test_manifest(scratch : String, *, partial : Bool = false) : String
  manifest = JSON.parse(File.read(partial ? partial_graph_test_manifest(scratch) : NATIVE_INSTANCE_PRODUCT_ROOT))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-reuse-v4")
  path = File.join(scratch, "root-reuse-manifest.json")
  File.write(path, manifest.to_json)
  path
end

# Observe each actual publication, including publications inside allocating
# methods. The host collects immediately after the volatile store.
private def instrument_root_reuse(ir : String, variant : Symbol, publications : Int32) : String
  ir = ir.gsub("@GC_malloc(", "@adamas_spec_allocate(")
  published = 0
  cleared = false
  lines = [] of String
  ir.each_line do |line|
    if match = line.match(/\A  store volatile ptr (%\w+), ptr (%root_slot_\d+|%result_root(?:_\d+)?)\z/)
      published += 1
      if variant == :wrong_slot && published == 3
        lines << "  store volatile ptr #{match[1]}, ptr %root_slot_1"
      elsif variant == :stale_value && published == 3
        lines << "  %spec_stale_root = load volatile ptr, ptr %root_slot_1"
        lines << "  store volatile ptr %spec_stale_root, ptr #{match[2]}"
      elsif variant != :missing_store || published != 3
        lines << line
      end
      if variant == :premature_clear && published == 2
        lines << "  store volatile ptr null, ptr %root_slot_1"
      end
      lines << "  call void @adamas_spec_published()"
    elsif variant == :missing_clear && !cleared && line == "  store volatile ptr null, ptr %root_slot_0"
      cleared = true
    else
      lines << line
    end
  end
  published.should eq(publications)
  cleared.should be_true if variant == :missing_clear
  ir = instrument_partial_graph_roots(lines.join("\n"))
  start = ir.index("define i32 @adamas_spec_program() {") || raise "missing program"
  finish = ir.index("\n}", start) || raise "unterminated program"
  body = ir.byte_slice(start, finish - start)
  body = replace_native_instance_ir_line(body + "\n", "  ret i32 0",
    "  call void @adamas_spec_finish()\n  ret i32 0").rstrip
  ir.sub(ir.byte_slice(start, finish - start), body) + <<-LLVM

    declare void @adamas_spec_published()
    declare void @adamas_spec_finish()

    LLVM
end

describe "ProductCompiler reusable root slots" do
  it "reuses a dead slot while preserving a live alias across collections" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-reuse") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), <<-CRYSTAL)
        class Counter
          def initialize(@value : ::Int32)
          end

          def bump(delta : ::Int32) : ::Int32
            @value + delta
          end
        end

        first = Counter.new(11)
        second = Counter.new(37)
        alias_second = second
        puts(first.bump(1))
        third = Counter.new(53)
        puts(alias_second.bump(1))
        puts(third.bump(1))
        CRYSTAL
      manifest = root_reuse_test_manifest(scratch)
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-root-reuse.c"))
      {"debug", "release"}.each do |mode|
        variants = mode == "debug" ? {:intact, :premature_clear, :wrong_slot, :stale_value, :missing_store, :missing_clear} : {:intact}
        variants.each do |variant|
          output = File.join(scratch, "#{mode}-#{variant}")
          transform = ->(ir : String) { instrument_root_reuse(ir, variant, 3) }
          observation = observe_native_instance_emission(project, output, mode, manifest: manifest,
            transform_ir: transform, link_object: host)
          ir = observation.assembler_input.not_nil!
          ir.should contain("@instance_roots = internal global [2 x ptr]")
          stores = ir.scan(/store volatile ptr %allocated_\d+, ptr %root_slot_(\d+)/)
          expected_slots = case variant
                           when :stale_value, :missing_store then ["0", "1"]
                           when :wrong_slot                  then ["0", "1", "1"]
                           else                                   ["0", "1", "0"]
                           end
          stores.map(&.[1]).should eq(expected_slots)
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = Process.run(File.join(output, "bundle/bin/program"), clear_env: true, output: stdout, error: stderr)
          case variant
          when :premature_clear
            status.exit_code?.should eq(13), stderr.to_s
            stderr.to_s.should eq("invalid slot 1 at publication 2\n")
          when :wrong_slot, :stale_value, :missing_store
            status.exit_code?.should eq(13), stderr.to_s
            stderr.to_s.should eq("invalid slot 0 at publication 3\n")
          when :missing_clear
            status.exit_code?.should eq(13), stderr.to_s
            stderr.to_s.should eq("invalid slot 0 at allocation 2\n")
          else
            status.success?.should be_true, stderr.to_s
            stderr.to_s.should be_empty
            stdout.to_s.should eq("12\n38\n54\nall generations collected\n")
          end
        end
      end
    end
  end

  it "reuses a contiguous range across allocating method calls" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("method-root-reuse") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), <<-CRYSTAL)
        class Node
          def initialize(@value : ::Int32)
            @link = self
          end

          def replace(other : ::Node, unused : ::Int32) : ::Int32
            @link = other
            17
          end

          def link(unused : ::Int32) : ::Node
            @link
          end

          def read(delta : ::Int32) : ::Int32
            @value + delta
          end

          def local(value : ::Int32) : ::Node
            first = ::Node.new(value)
            second = ::Node.new(30)
            first.replace(second, 0)
            first
          end
        end

        owner = Node.new(10)
        one = owner.local(11)
        puts(one.read(1))
        puts(one.link(0).read(1))
        two = owner.local(71)
        puts(two.read(1))
        puts(two.link(0).read(1))
        puts(owner.read(1))
        CRYSTAL
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("12\n31\n72\n31\n11\n")
      manifest = root_reuse_test_manifest(scratch)
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-root-reuse.c"))
      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
        {"debug", "release"}.each do |mode|
          output = File.join(scratch, "#{schedule}-#{mode}")
          transform = ->(ir : String) { instrument_root_reuse(ir, :intact, 3) }
          observation = observe_native_instance_emission(project, output, mode, manifest: manifest,
            instance_optimization: schedule, transform_ir: transform, link_object: host)
          ir = observation.assembler_input.not_nil!
          ir.should contain("@instance_roots = internal global [3 x ptr]")
          ir.should contain("getelementptr inbounds ptr, ptr %result_root, i64 1")
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = Process.run(File.join(output, "bundle/bin/program"), clear_env: true, output: stdout, error: stderr)
          status.success?.should be_true, stderr.to_s
          stderr.to_s.should be_empty
          stdout.to_s.should eq(oracle[:stdout] + "all generations collected\n")
        end
      end
    end
  end
end

describe "ProductCompiler root reuse fallback" do
  it "keeps distinct roots when construction has an implicit observer" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("root-reuse-observer") do |scratch|
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), <<-CRYSTAL)
        class Counter
          def initialize(@value : ::Int32)
          end

          def finalize : ::Int32
            0
          end

          def bump(delta : ::Int32) : ::Int32
            @value + delta
          end
        end

        first = Counter.new(11)
        second = Counter.new(37)
        puts(first.bump(1))
        third = Counter.new(53)
        puts(second.bump(1))
        puts(third.bump(1))
        CRYSTAL
      manifest = root_reuse_test_manifest(scratch)
      {"debug", "release"}.each do |mode|
        output = File.join(scratch, mode)
        observation = observe_native_instance_emission(project, output, mode, report_enabled: true, manifest: manifest)
        report = observation.report.not_nil!
        AdamasV2::ProjectNativeInstancePlacementAnalysis.implicit_observer(report.instance_plan).should_not be_nil
        ir = observation.assembler_input.not_nil!
        ir.should contain("@instance_roots = internal global [3 x ptr]")
        ir.scan(/store volatile ptr %allocated_\d+, ptr %root_slot_(\d+)/).map(&.[1]).should eq(["0", "1", "2"])
        ir.should_not contain("store volatile ptr null, ptr %root_slot_")
        native_reference_program_output(output).should eq("12\n38\n54\n")
      end
    end
  end
end

private def graph_lifetime_test_manifest(scratch : String, *, partial : Bool = false) : String
  manifest = JSON.parse(File.read(partial ? partial_graph_test_manifest(scratch) : NATIVE_INSTANCE_PRODUCT_ROOT))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-graph-v5")
  path = File.join(scratch, "graph-lifetime-manifest.json")
  File.write(path, manifest.to_json)
  path
end

# Observe the actual publications. The second setter has a unique
# argument so the overwrite boundary is independent of generated method IDs.
private def instrument_graph_lifetimes(ir : String, variant : Symbol) : String
  setters = ir.lines.select { |line| line.includes?("@instance_method_") && line.includes?("i32 71)") }
  setters.size.should eq(1)
  setter = setters.first
  if variant == :late_clear
    start = ir.index(setter).not_nil! + setter.bytesize
    finish = ir.index("call ptr @GC_malloc(", start) || raise "missing allocation after overwrite"
    between = ir.byte_slice(start, finish - start)
    clear = "  store volatile ptr null, ptr %root_slot_1"
    between.lines.count { |line| line == clear }.should eq(1)
    ir = ir.sub(between, between.sub(clear, ""))
  end

  before = variant == :early_clear ? "  store volatile ptr null, ptr %root_slot_1\n" : ""
  ir = replace_native_instance_ir_line(ir, setter, "#{before}  call void @adamas_spec_before_overwrite()\n#{setter}")
  ir = ir.gsub("@GC_malloc(", "@adamas_spec_allocate(")
  publications = 0
  lines = [] of String
  ir.each_line do |line|
    lines << line
    if line.matches?(/\A  store volatile ptr %allocated_\d+, ptr %root_slot_\d+\z/)
      if variant == :early_saved && publications == 3
        lines << "  store volatile ptr null, ptr %root_slot_1"
      end
      lines << "  call void @adamas_spec_published()"
      publications += 1
    end
  end
  publications.should eq(4)
  ir = instrument_partial_graph_roots(lines.join("\n"))
  start = ir.index("define i32 @adamas_spec_program() {") || raise "missing program"
  finish = ir.index("\n}", start) || raise "unterminated program"
  body = ir.byte_slice(start, finish - start)
  body = replace_native_instance_ir_line(body + "\n", "  ret i32 0",
    "  call void @adamas_spec_finish()\n  ret i32 0").rstrip
  ir.sub(ir.byte_slice(start, finish - start), body) + <<-LLVM

    declare void @adamas_spec_before_overwrite()
    declare void @adamas_spec_published()
    declare void @adamas_spec_finish()

    LLVM
end

describe "ProductCompiler graph root lifetimes" do
  it "keeps a saved descendant across two cuts, slot reuse and collection with partial SROA" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("graph-cuts") do |scratch|
      manifest = graph_lifetime_test_manifest(scratch, partial: true)
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      template = File.read(File.join(__DIR__, "fixtures/instance-bridge-partial-graphs/main.cr"))
      File.write(File.join(project, "main.cr"), template.split("owner = Node.new", 2).first + <<-CRYSTAL)
        owner = Node.new(10)
        first = owner.local(11)
        second = first.link(0)
        saved = second.link(0)
        replacement = Node.new(37)
        puts(first.replace(replacement, 7))
        puts(second.replace(replacement, 8))
        later = Node.new(91)
        puts(saved.read(1))
        puts(saved.link(0).link(0).read(1))
        puts(later.read(1))
        puts(owner.read(1))
        CRYSTAL
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("17\n17\n51\n38\n92\n11\n")
      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
        second, saved = schedule.direct? ? {3, 5} : {2, 3}
        publish = "  store volatile ptr %allocated_2, ptr %root_slot_#{second}"
        transform = ->(ir : String) do
          replace_native_instance_ir_line(ir, publish, "#{publish}\n  call void @GC_gcollect()") + "\ndeclare void @GC_gcollect()\n"
        end
        output = File.join(scratch, schedule.to_s)
        observation = observe_native_instance_emission(project, output, "release", manifest: manifest,
          instance_optimization: schedule, transform_ir: transform)
        ir = observation.assembler_input.not_nil!
        ir.should contain("@instance_roots = internal global [#{schedule.direct? ? 7 : 5} x ptr]")
        reuse = ir.index(publish).not_nil!
        ir.index("store volatile ptr null, ptr %root_slot_#{second}").not_nil!.should be < reuse
        ir.index("store volatile ptr null, ptr %root_slot_#{saved}").not_nil!.should be > reuse
        native_reference_program_output(output).should eq(oracle[:stdout])
      end
    end
  end

  it "reuses an overwritten target's slot while retaining saved getter results" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("graph-lifetimes") do |scratch|
      manifest = graph_lifetime_test_manifest(scratch)
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-graph-lifetime.c"))
      {false, true}.each do |saved|
        project = File.join(scratch, saved ? "saved" : "plain")
        Dir.mkdir(project)
        save = saved ? "saved = holder.link(0)" : ""
        read = saved ? "puts(saved.read(1))" : ""
        File.write(File.join(project, "main.cr"), <<-CRYSTAL)
          class Node
            def initialize(@value : ::Int32)
              @link = self
            end

            def replace(other : ::Node, unused : ::Int32) : ::Int32
              @link = other
              17
            end

            def link(unused : ::Int32) : ::Node
              @link
            end

            def read(delta : ::Int32) : ::Int32
              @value + delta
            end
          end

          holder = Node.new(10)
          old = Node.new(20)
          puts(holder.replace(old, 70))
          #{save}
          replacement = Node.new(30)
          puts(holder.replace(replacement, 71))
          later = Node.new(40)
          puts(holder.link(0).read(1))
          #{read}
          puts(later.read(1))
          CRYSTAL
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        oracle[:stdout].should eq(saved ? "17\n17\n31\n21\n41\n" : "17\n17\n31\n41\n")
        unless saved
          baseline = observe_native_instance_emission(project, File.join(scratch, "v4"),
            manifest: root_reuse_test_manifest(scratch))
          baseline.assembler_input.not_nil!.should contain("@instance_roots = internal global [4 x ptr]")
        end
        {"debug", "release"}.each do |mode|
          variants = mode == "release" ? {:intact} : (saved ? {:intact, :early_saved} : {:intact, :early_clear, :late_clear})
          variants.each do |variant|
            output = File.join(scratch, "#{saved}-#{mode}-#{variant}")
            transform = ->(ir : String) { instrument_graph_lifetimes(ir, variant) }
            observation = observe_native_instance_emission(project, output, mode, manifest: manifest,
              transform_ir: transform, link_object: host)
            ir = observation.assembler_input.not_nil!
            roots = saved ? 4 : 3
            ir.should contain("@instance_roots = internal global [#{roots} x ptr]")
            stores = ir.scan(/store volatile ptr %allocated_\d+, ptr %root_slot_(\d+)/).map(&.[1])
            stores.should eq(saved ? ["0", "1", "2", "3"] : ["0", "1", "2", "1"])
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = Process.run(File.join(output, "bundle/bin/program"), clear_env: true, output: stdout, error: stderr)
            case variant
            when :early_clear
              status.exit_code?.should eq(13), stderr.to_s
              stderr.to_s.should eq("invalid slot 1 at overwrite 3\n")
            when :late_clear
              status.exit_code?.should eq(13), stderr.to_s
              stderr.to_s.should eq("invalid slot 1 at allocation 3\n")
            when :early_saved
              status.exit_code?.should eq(13), stderr.to_s
              stderr.to_s.should eq("invalid slot 1 at publication 4\n")
            else
              status.success?.should be_true, stderr.to_s
              stderr.to_s.should be_empty
              stdout.to_s.should eq(oracle[:stdout] + "all graph links collected\n")
            end
          end
        end
      end
    end
  end
end

private def choice_graph_lifetime_source(choice : Int32) : String
  <<-CRYSTAL
    class Node
      def initialize(@value : ::Int32)
        @link = self
      end

      def replace(other : ::Node, unused : ::Int32) : ::Int32
        @link = other
        17
      end

      def link(unused : ::Int32) : ::Node
        @link
      end

      def read(delta : ::Int32) : ::Int32
        @value + delta
      end

      def choose(value : ::Int32) : ::Node
        dead = ::Node.new(20)
        first = ::Node.new(value)
        child = ::Node.new(30)
        second = ::Node.new(40)
        other = ::Node.new(50)
        incoming = ::Node.new(60)
        first.replace(child, 0)
        second.replace(other, 0)
        incoming.replace(first, 0)
        dead.replace(incoming, 0)
        if value > 30
          first
        else
          second
        end
      end
    end

    owner = Node.new(10)
    chosen = owner.choose(#{choice})
    saved = chosen.link(0)
    later = Node.new(80)
    puts(chosen.read(1))
    newest = Node.new(90)
    puts(saved.read(1))
    puts(later.read(1))
    puts(newest.read(1))
    puts(owner.read(1))
    CRYSTAL
end

# Collect at each real publication and retirement, including factory-local
# stores through the caller's result-root pointer.
private def instrument_choice_graph_lifetimes(ir : String) : String
  # Place the probe after the factory and its releases, before the next
  # pointer load or call, even when the getter itself was forwarded.
  factory = ir.match(/%selected_root_\d+ = call ptr @instance_method_\d+\(/) || raise "missing factory"
  start = factory.end
  operation = ir.match(/\n  (?:%[\w.]+ = (?:load volatile ptr|call )|call )/, start) || raise "missing operation after factory"
  ir = ir.insert(operation.begin + 1, "  call void @adamas_spec_after_choice()\n")
  ir = ir.gsub("@GC_malloc(", "@adamas_spec_allocate(")
  stores = 0
  lines = [] of String
  ir.each_line do |line|
    lines << line
    if match = line.match(/\A  store volatile ptr (?:%[\w.]+|null), ptr (%(?:root_slot_\d+|result_root(?:_\d+)?))\z/)
      lines << "  call void @adamas_spec_root_event(ptr #{match[1]})"
      stores += 1
    end
  end
  stores.should be > 0
  ir = instrument_partial_graph_roots(lines.join("\n"))
  start = ir.index("define i32 @adamas_spec_program() {") || raise "missing program"
  finish = ir.index("\n}", start) || raise "unterminated program"
  body = ir.byte_slice(start, finish - start)
  body = replace_native_instance_ir_line(body + "\n", "  ret i32 0",
    "  call void @adamas_spec_finish()\n  ret i32 0").rstrip
  ir.sub(ir.byte_slice(start, finish - start), body) + <<-LLVM

    declare void @adamas_spec_root_event(ptr)
    declare void @adamas_spec_after_choice()
    declare void @adamas_spec_finish()

    LLVM
end

private def branch_graph_test_manifest(scratch : String, *, partial : Bool) : String
  manifest = JSON.parse(File.read(graph_lifetime_test_manifest(scratch, partial: partial)))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-branch-v6")
  path = File.join(scratch, "branch-graph-manifest.json")
  File.write(path, manifest.to_json)
  path
end

describe "ProductCompiler dynamic graph root lifetimes" do
  it "retires incoming factory nodes and releases only the unselected graph under the branch policy" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("choice-graph-lifetimes") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-choice-lifetime.c"))
      {false, true}.each do |shared|
        {11, 71}.each do |choice|
          project = File.join(scratch, "project-#{choice}")
          project += "-shared" if shared
          Dir.mkdir(project)
          source = choice_graph_lifetime_source(choice)
          if shared
            source = source.sub("second.replace(other, 0)", "second.replace(child, 0)\n        child.replace(other, 0)")
              .sub("saved = chosen.link(0)", "saved = chosen.link(0)\n    puts(chosen.replace(owner, 0))")
              .sub("puts(saved.read(1))", "puts(saved.read(1))\n    puts(saved.link(0).read(1))")
          end
          File.write(File.join(project, "main.cr"), source)
          oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
          oracle[:success].should be_true, oracle[:stderr]
          expected = if shared
                       choice == 11 ? "17\n41\n31\n51\n81\n91\n11\n" : "17\n72\n31\n51\n81\n91\n11\n"
                     else
                       choice == 11 ? "41\n51\n81\n91\n11\n" : "72\n31\n81\n91\n11\n"
                     end
          oracle[:stdout].should eq(expected)
          {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
            partial = !schedule.direct?
            {"debug", "release"}.each do |mode|
              (shared ? [true] : [false, true]).each do |branch|
                manifest = branch ? branch_graph_test_manifest(scratch, partial: partial) : graph_lifetime_test_manifest(scratch, partial: partial)
                output = File.join(scratch, "#{choice}-#{schedule}-#{mode}-#{branch}-#{shared}")
                observation = observe_native_instance_emission(project, output, mode, report_enabled: true,
                  manifest: manifest, instance_optimization: schedule,
                  transform_ir: ->(ir : String) { instrument_choice_graph_lifetimes(ir) }, link_object: host)
                ir = observation.assembler_input.not_nil!
                physical = ->(input : String) { input.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1].to_i }
                roots = physical.call(ir)
                if !shared && !branch
                  baseline = observe_native_instance_emission(project, File.join(scratch, "v4-#{choice}-#{schedule}-#{mode}"), mode,
                    report_enabled: true, manifest: root_reuse_test_manifest(scratch, partial: partial), instance_optimization: schedule)
                  {physical.call(baseline.assembler_input.not_nil!), roots}.should eq(partial ? {7, 6} : {9, 7})
                end
                roots.should eq(partial ? 6 : 7) unless shared
                ir.should contain("icmp sgt i32 %argument, 30")
                ir.should match(/select i1 %link_condition_\d+, ptr %result_root(?:_\d+)?, ptr %result_root(?:_\d+)?/)
                stdout, stderr = IO::Memory.new, IO::Memory.new
                status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"),
                  args: [partial ? "1" : "0", branch ? "1" : "0", choice.to_s, shared ? "1" : "0"], output: stdout, error: stderr)
                status.success?.should be_true, "#{choice} #{schedule} #{mode} branch=#{branch} shared=#{shared} (#{status}): #{stderr}"
                stderr.to_s.should be_empty
                stdout.to_s.should eq(oracle[:stdout] + "all choice links collected\n")
              end
            end
          end
        end
      end
    end
  end
end

private def dynamic_reuse_source(choice : Int32) : String
  <<-CRYSTAL
    class Node
      def initialize(@value : ::Int32)
        @link = self
      end

      def replace(other : ::Node, unused : ::Int32) : ::Int32
        @link = other
        17
      end

      def link(unused : ::Int32) : ::Node
        @link
      end

      def read(delta : ::Int32) : ::Int32
        @value + delta
      end

      def choose(value : ::Int32) : ::Node
        first = ::Node.new(value)
        child = ::Node.new(30)
        second = ::Node.new(40)
        other = ::Node.new(50)
        first.replace(child, 0)
        second.replace(other, 0)
        if value > 30
          first
        else
          second
        end
      end
    end

    owner = Node.new(10)
    chosen = owner.choose(#{choice})
    saved = chosen.link(0)
    later = Node.new(80)
    newest = Node.new(90)
    extra = Node.new(100)
    puts(later.read(1))
    puts(newest.read(1))
    puts(extra.read(1))
    puts(chosen.read(1))
    puts(saved.read(1))
    puts(owner.read(1))
    CRYSTAL
end

private def dynamic_reuse_manifest(scratch : String, *, partial : Bool) : String
  manifest = JSON.parse(File.read(branch_graph_test_manifest(scratch, partial: partial)))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-dynamic-reuse-v7")
  path = File.join(scratch, "dynamic-reuse-manifest.json")
  File.write(path, manifest.to_json)
  path
end

private def instrument_dynamic_reuse(ir : String) : String
  ir = ir.gsub("@GC_malloc(", "@adamas_spec_allocate(")
  stores = 0
  lines = [] of String
  ir.each_line do |line|
    lines << line
    if match = line.match(/\A  store volatile ptr (?:%[\w.]+|null), ptr (%(?:root_slot_\d+|borrowed_root_\d+|result_root(?:_\d+)?))\z/)
      lines << "  call void @adamas_spec_root_event(ptr #{match[1]})"
      stores += 1
    end
  end
  stores.should be > 0
  ir = instrument_partial_graph_roots(lines.join("\n"))
  start = ir.index("define i32 @adamas_spec_program() {") || raise "missing program"
  finish = ir.index("\n}", start) || raise "unterminated program"
  body = ir.byte_slice(start, finish - start)
  body = replace_native_instance_ir_line(body + "\n", "  ret i32 0",
    "  call void @adamas_spec_finish()\n  ret i32 0").rstrip
  ir.sub(ir.byte_slice(start, finish - start), body) + <<-LLVM

    declare void @adamas_spec_root_event(ptr)
    declare void @adamas_spec_finish()

    LLVM
end

# Exchange the two incoming addresses of one loan. This must select a live
# slot on each branch and be rejected by the runtime identity probe.
private def corrupt_dynamic_reuse(ir : String) : String
  phi = ir.match(/%borrowed_root_\d+ = phi ptr \[ (%root_slot_\d+), %retire_\d+_\d+ \], \[ (%root_slot_\d+), %retire_\d+_\d+ \]/) || raise "missing two-arm loan"
  left, right = phi[1], phi[2]
  left.should_not eq(right)
  changed = phi[0].sub(left, "%temporary_donor").sub(right, left).sub("%temporary_donor", right)
  ir.sub(phi[0], changed)
end

describe "ProductCompiler dynamically reused root slots" do
  it "borrows only unselected slots while preserving selected graphs across collections" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("dynamic-reuse") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-dynamic-reuse.c"))
      {11, 71}.each do |choice|
        project = File.join(scratch, "project-#{choice}")
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), dynamic_reuse_source(choice))
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        expected = choice == 11 ? "81\n91\n101\n41\n51\n11\n" : "81\n91\n101\n72\n31\n11\n"
        oracle[:stdout].should eq(expected)
        {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          partial = !schedule.direct?
          {"debug", "release"}.each do |mode|
            baseline = observe_native_instance_emission(project, File.join(scratch, "v6-#{choice}-#{schedule}-#{mode}"), mode,
              manifest: branch_graph_test_manifest(scratch, partial: partial), instance_optimization: schedule)
            output = File.join(scratch, "v7-#{choice}-#{schedule}-#{mode}")
            observation = observe_native_instance_emission(project, output, mode, report_enabled: true,
              manifest: dynamic_reuse_manifest(scratch, partial: partial), instance_optimization: schedule,
              transform_ir: ->(ir : String) { instrument_dynamic_reuse(ir) }, link_object: host)
            count = ->(ir : String) { ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1].to_i }
            roots = count.call(observation.assembler_input.not_nil!)
            {count.call(baseline.assembler_input.not_nil!), roots}.should eq({8, 6})
            observation.assembler_input.not_nil!.scan(/%borrowed_root_\d+ = phi ptr/).size.should eq(2)
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"),
              args: [choice.to_s], output: stdout, error: stderr)
            status.success?.should be_true, "#{choice} #{schedule} #{mode} (#{status}): #{stderr}"
            stderr.to_s.should be_empty
            stdout.to_s.should eq(expected + "all dynamic roots collected\n")
            if choice == 11 && schedule.direct? && mode == "debug"
              broken = File.join(scratch, "wrong-donor")
              observe_native_instance_emission(project, broken, mode,
                manifest: dynamic_reuse_manifest(scratch, partial: partial), instance_optimization: schedule,
                transform_ir: ->(ir : String) { instrument_dynamic_reuse(corrupt_dynamic_reuse(ir)) }, link_object: host)
              broken_stdout, broken_stderr = IO::Memory.new, IO::Memory.new
              broken_status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(broken, "bundle/bin/program"),
                args: [choice.to_s], output: broken_stdout, error: broken_stderr)
              broken_status.exit_code?.should eq(21), broken_stderr.to_s
              broken_stderr.to_s.should contain("borrower 5 used slot")
              broken_stdout.to_s.should be_empty
            end
          end
        end
      end
    end
  end
end

private def factory_reuse_source(choice : Int32, second : Int32? = nil) : String
  result = second ? "if value > 70\n      child\n    else\n      result\n    end" : "result.replace(child, 0)\n    result"
  <<-CRYSTAL
    class Node
      def initialize(@value : ::Int32)
        @link = self
      end

      def replace(other : ::Node, unused : ::Int32) : ::Int32
        @link = other
        17
      end

      def link(unused : ::Int32) : ::Node
        @link
      end

      def read(delta : ::Int32) : ::Int32
        @value + delta
      end

      def choose(value : ::Int32) : ::Node
        first = ::Node.new(value)
        child = ::Node.new(30)
        second = ::Node.new(40)
        other = ::Node.new(50)
        first.replace(child, 0)
        second.replace(other, 0)
        if value > 30
          first
        else
          second
        end
      end

      def make(value : ::Int32) : ::Node
        child = ::Node.new(value)
        result = ::Node.new(60)
        #{result}
      end
    end

    owner = Node.new(10)
    chosen = owner.choose(#{choice})
    made = owner.make(#{second || 80})
    child = made.link(0)
    puts(made.read(1))
    puts(child.read(1))
    puts(chosen.read(1))
    puts(chosen.link(0).read(1))
    puts(owner.read(1))
    CRYSTAL
end

private def factory_reuse_manifest(scratch : String, *, partial : Bool) : String
  manifest = JSON.parse(File.read(dynamic_reuse_manifest(scratch, partial: partial)))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-factory-reuse-v8")
  path = File.join(scratch, "factory-reuse-manifest.json")
  File.write(path, manifest.to_json)
  path
end

describe "ProductCompiler reused factory root ranges" do
  it "retires only the unselected borrower before the first read on all four return paths" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("factory-choice") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-factory-reuse.c"))
      {11, 71}.each do |choice|
        {20, 80}.each do |second|
          project = File.join(scratch, "project-#{choice}-#{second}")
          Dir.mkdir(project)
          File.write(File.join(project, "main.cr"), factory_reuse_source(choice, second))
          oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
          oracle[:success].should be_true, oracle[:stderr]
          output = File.join(scratch, "selected-#{choice}-#{second}")
          observe_native_instance_emission(project, output, "release",
            manifest: factory_reuse_manifest(scratch, partial: true),
            instance_optimization: AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields,
            transform_ir: ->(ir : String) {
              input = instrument_dynamic_reuse(ir)
              selected = input.lines.select(&.starts_with?("  %selected_root_")).select(&.includes?(" = call ptr @instance_method_"))
              selected.size.should eq(2)
              slot = selected.last.split(" = ").first.strip
              read = input.lines.find!(&.ends_with?(" = load volatile ptr, ptr #{slot}"))
              replace_native_instance_ir_line(input, read, "  call void @adamas_spec_first_read()\n#{read}") +
              "\ndeclare void @adamas_spec_first_read()\n"
            }, link_object: host)
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"),
            args: [choice.to_s, second > 70 ? "5" : "6"], output: stdout, error: stderr)
          status.success?.should be_true, "#{choice} #{second} (#{status}): #{stderr}"
          stderr.to_s.should be_empty
          stdout.to_s.should eq(oracle[:stdout] + "all factory roots collected\n")
        end
      end
    end
  end

  it "borrows the selected contiguous donor range for every later factory survivor" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("factory-reuse") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-factory-reuse.c"))
      {11, 71}.each do |choice|
        project = File.join(scratch, "project-#{choice}")
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), factory_reuse_source(choice))
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        expected = choice == 11 ? "61\n81\n41\n51\n11\n" : "61\n81\n72\n31\n11\n"
        oracle[:stdout].should eq(expected)
        {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          partial = !schedule.direct?
          {"debug", "release"}.each do |mode|
            baseline = observe_native_instance_emission(project, File.join(scratch, "v7-#{choice}-#{schedule}-#{mode}"), mode,
              manifest: dynamic_reuse_manifest(scratch, partial: partial), instance_optimization: schedule)
            output = File.join(scratch, "v8-#{choice}-#{schedule}-#{mode}")
            observation = observe_native_instance_emission(project, output, mode, report_enabled: true,
              manifest: factory_reuse_manifest(scratch, partial: partial), instance_optimization: schedule,
              transform_ir: ->(ir : String) { instrument_dynamic_reuse(ir) }, link_object: host)
            count = ->(ir : String) { ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1].to_i }
            count.call(baseline.assembler_input.not_nil!).should eq(7)
            count.call(observation.assembler_input.not_nil!).should eq(5)
            observation.assembler_input.not_nil!.scan(/%borrowed_root_\d+ = phi ptr/).size.should be >= 2
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"),
              args: [choice.to_s], output: stdout, error: stderr)
            status.success?.should be_true, "#{choice} #{schedule} #{mode} (#{status}): #{stderr}"
            stderr.to_s.should be_empty
            stdout.to_s.should eq(expected + "all factory roots collected\n")
            if choice == 11 && schedule.direct? && mode == "debug"
              broken = File.join(scratch, "wrong-factory-base")
              observe_native_instance_emission(project, broken, mode,
                manifest: factory_reuse_manifest(scratch, partial: partial), instance_optimization: schedule,
                transform_ir: ->(ir : String) { instrument_dynamic_reuse(corrupt_dynamic_reuse(ir)) }, link_object: host)
              broken_stdout, broken_stderr = IO::Memory.new, IO::Memory.new
              broken_status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(broken, "bundle/bin/program"),
                args: [choice.to_s], output: broken_stdout, error: broken_stderr)
              broken_status.exit_code?.should eq(21), broken_stderr.to_s
              broken_stderr.to_s.should contain("factory object")
            end
          end
        end
      end
    end
  end
end

private def chain_reuse_source(choice : Int32, second : Int32, *, reopen : Bool) : String
  extra = reopen ? "extra = owner.single(100)\nputs(extra.read(1))" : ""
  <<-CRYSTAL
    class Node
      def initialize(@value : ::Int32)
        @link = self
      end

      def replace(other : ::Node, unused : ::Int32) : ::Int32
        @link = other
        17
      end

      def link(unused : ::Int32) : ::Node
        @link
      end

      def read(delta : ::Int32) : ::Int32
        @value + delta
      end

      def choose(value : ::Int32) : ::Node
        first = ::Node.new(value)
        child = ::Node.new(30)
        second = ::Node.new(40)
        other = ::Node.new(50)
        first.replace(child, 0)
        second.replace(other, 0)
        if value > 30
          first
        else
          second
        end
      end

      def make(value : ::Int32) : ::Node
        child = ::Node.new(value)
        result = ::Node.new(60)
        if value > 70
          child
        else
          result
        end
      end

      def single(value : ::Int32) : ::Node
        result = ::Node.new(value)
        result
      end
    end

    owner = Node.new(10)
    chosen = owner.choose(#{choice})
    made = owner.make(#{second})
    last = owner.single(90)
    puts(last.read(1))
    #{extra}
    puts(made.read(1))
    puts(chosen.read(1))
    puts(chosen.link(0).read(1))
    puts(owner.read(1))
    CRYSTAL
end

private def chain_reuse_manifest(scratch : String, *, partial : Bool, prefix : Bool = false) : String
  manifest = JSON.parse(File.read(factory_reuse_manifest(scratch, partial: partial)))
  policy = prefix ? "registered-static-root-table-prefix-reuse-v10" : "registered-static-root-table-chain-reuse-v9"
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new(policy)
  path = File.join(scratch, "chain-reuse-manifest.json")
  File.write(path, manifest.to_json)
  path
end

# Reverse the two dynamic donors of C. Both addresses dominate its loan
# selection, but the reversed choice would overwrite B's surviving object.
private def corrupt_chain_donor(ir : String) : String
  phi = ir.lines.reverse.find! do |line|
    line.includes?(" = phi ptr ") && line.split(" = phi ptr ").last.scan(/%borrowed_root_\d+/).map(&.[0]).uniq.size == 2
  end
  prefix, incoming = phi.split(" = phi ptr ")
  donors = incoming.scan(/%borrowed_root_\d+/).map(&.[0]).uniq
  changed = prefix + " = phi ptr " + incoming.gsub(/%borrowed_root_\d+/) { |name| name == donors[0] ? donors[1] : donors[0] }
  replace_native_instance_ir_line(ir, phi, changed)
end

private def omit_chain_clear(ir : String) : String
  # The two arms retire one B slot each. Preserve the later cleanup so the
  # probe must detect the missing clear before C is published.
  clears = ir.lines.select(&.starts_with?("  store volatile ptr null, ptr %borrowed_root_")).first(2)
  clears.size.should eq(2)
  clears.each { |line| ir = ir.sub("#{line}\n", "") }
  ir
end

private def check_chain_root_loans(*, reopen : Bool)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("chain-reuse") do |scratch|
    host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-chain-reuse.c"))
    {11, 71}.each do |choice|
      {20, 80}.each do |second|
        project = File.join(scratch, "project-#{choice}-#{second}")
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), chain_reuse_source(choice, second, reopen: reopen))
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        expected = "91\n#{reopen ? "101\n" : ""}#{second > 70 ? 81 : 61}\n#{choice > 30 ? "72\n31" : "41\n51"}\n11\n"
        oracle[:stdout].should eq(expected)
        {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |schedule|
          partial = !schedule.direct?
          mode = partial ? "release" : "debug"
          old = observe_native_instance_emission(project, File.join(scratch, "v8-#{choice}-#{second}-#{schedule}"), mode,
            manifest: factory_reuse_manifest(scratch, partial: partial), instance_optimization: schedule)
          output = File.join(scratch, "v9-#{choice}-#{second}-#{schedule}")
          observed = observe_native_instance_emission(project, output, mode,
            manifest: chain_reuse_manifest(scratch, partial: partial), instance_optimization: schedule,
            transform_ir: ->(ir : String) { instrument_dynamic_reuse(ir) }, link_object: host)
          count = ->(ir : String) { ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1].to_i }
          {count.call(old.assembler_input.not_nil!), count.call(observed.assembler_input.not_nil!)}.should eq({6, 5})
          stdout, stderr = IO::Memory.new, IO::Memory.new
          args = [choice.to_s, second.to_s]
          args << "reopen" if reopen
          status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"),
            args: args, output: stdout, error: stderr)
          status.success?.should be_true, "#{choice} #{second} #{schedule} (#{status}): #{stderr}"
          stderr.to_s.should be_empty
          stdout.to_s.should eq(expected + "all chain roots collected\n")
          if !reopen && choice == 11 && second == 20 && schedule.direct?
            {
              {"wrong-donor", ->(ir : String) { corrupt_chain_donor(ir) }, 21, "C used slot"},
              {"missing-clear", ->(ir : String) { omit_chain_clear(ir) }, 23, "B donor"},
            }.each do |name, mutate, code, diagnostic|
              broken = File.join(scratch, name)
              observe_native_instance_emission(project, broken, mode,
                manifest: chain_reuse_manifest(scratch, partial: partial), instance_optimization: schedule,
                transform_ir: ->(ir : String) { instrument_dynamic_reuse(mutate.call(ir)) }, link_object: host)
              broken_stdout, broken_stderr = IO::Memory.new, IO::Memory.new
              broken_status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(broken, "bundle/bin/program"),
                args: args, output: broken_stdout, error: broken_stderr)
              broken_status.exit_code?.should eq(code), broken_stderr.to_s
              broken_stderr.to_s.should contain(diagnostic)
              broken_stdout.to_s.should be_empty
            end
          end
        end
      end
    end
  end
end

describe "ProductCompiler chained root loans" do
  it "re-lends only the unselected B slot after A lends its unselected range" do
    check_chain_root_loans(reopen: false)
  end

  it "reopens an expired donor while the selected sibling and ancestor remain live" do
    check_chain_root_loans(reopen: true)
  end
end

describe "ProductCompiler bounded root loans" do
  it "retains the first factory loan and conservatively publishes the later allocation" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("bounded-chain-loans") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-chain-reuse.c"))
      {11, 71}.each do |choice|
        {20, 80}.each do |second|
          project = File.join(scratch, "project-#{choice}-#{second}")
          Dir.mkdir(project)
          File.write(File.join(project, "main.cr"), chain_reuse_source(choice, second, reopen: false))
          oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
          oracle[:success].should be_true, oracle[:stderr]
          {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |optimization|
            partial = !optimization.direct?
            mode = partial ? "release" : "debug"
            manifest = chain_reuse_manifest(scratch, partial: partial, prefix: true)
            output = File.join(scratch, "prefix-#{choice}-#{second}-#{mode}")
            transform = ->(original : String) do
              plan = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!.instance_plan
              original.should contain("@instance_roots = internal global [5 x ptr]")
              # Replay costs 36 visits. Spend seven to borrow both B slots
              # and four of the five required to borrow C's single slot.
              ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, optimization, max_choice_visits: 47)
              ir.should contain("@instance_roots = internal global [6 x ptr]")
              ir.scan(/%borrowed_root_\d+ = phi ptr/).size.should eq(2)
              instrument_dynamic_reuse(ir)
            end
            observe_native_instance_emission(project, output, mode, report_enabled: true, manifest: manifest,
              instance_optimization: optimization, transform_ir: transform, link_object: host)
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"),
              args: [choice.to_s, second.to_s, "static"], output: stdout, error: stderr)
            status.success?.should be_true, "#{choice} #{second} #{mode} (#{status}): #{stderr}"
            stderr.to_s.should be_empty
            stdout.to_s.should eq(oracle[:stdout] + "all chain roots collected\n")
            next unless choice == 11 && second == 20 && optimization.direct?

            # Keep the six-slot table but redirect C into B's live slot.
            # The observer must reject the address before the next read.
            broken = File.join(scratch, "overlap")
            overlap = ->(original : String) do
              ir = transform.call(original)
              line = ir.lines.find!(&.ends_with?(", i32 90, ptr %root_slot_5)"))
              replace_native_instance_ir_line(ir, line, line.sub("%root_slot_5", "%borrowed_root_6"))
            end
            observe_native_instance_emission(project, broken, mode, report_enabled: true, manifest: manifest,
              instance_optimization: optimization, transform_ir: overlap, link_object: host)
            bad_out, bad_err = IO::Memory.new, IO::Memory.new
            rejected = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(broken, "bundle/bin/program"),
              args: [choice.to_s, second.to_s, "static"], output: bad_out, error: bad_err)
            rejected.exit_code?.should eq(21), bad_err.to_s
            bad_err.to_s.should contain("static C reused object")
            bad_out.to_s.should be_empty
          end
        end
      end
    end
  end
end

private def component_reuse_manifest(scratch : String, *, partial : Bool) : String
  manifest = JSON.parse(File.read(chain_reuse_manifest(scratch, partial: partial)))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-component-reuse-v11")
  path = File.join(scratch, "component-reuse-manifest.json")
  File.write(path, manifest.to_json)
  path
end

# Delete only the first component's conditional clears. The later allocation
# must observe the discarded graph still rooted, even if conservative GC would
# otherwise hide the missing retirement.
private def omit_component_clears(ir : String) : String
  first = ir.match(/^retire_\d+_\d+:$/m) || raise "missing first component retirement"
  result_id = first[0].match(/retire_(\d+)_/).not_nil![1]
  start = first.begin(0)
  finish = ir.index("retire_done_#{result_id}:", start) || raise "missing retirement end"
  section = ir.byte_slice(start, finish - start)
  clears = section.lines.select(&.starts_with?("  store volatile ptr null, ptr "))
  clears.size.should eq(4)
  clears.each { |line| section = section.sub("#{line}\n", "") }
  ir.sub(ir.byte_slice(start, finish - start), section)
end

describe "ProductCompiler independent root components" do
  it "keeps a proved component when the next factory exhausts the shared budget" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("independent-components") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-component-lifetime.c"))
      {11, 71}.each do |choice|
        {20, 80}.each do |second|
          project = File.join(scratch, "project-#{choice}-#{second}")
          Dir.mkdir(project)
          File.write(File.join(project, "main.cr"), chain_reuse_source(choice, second, reopen: false))
          oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
          oracle[:success].should be_true, oracle[:stderr]
          {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |optimization|
            partial = !optimization.direct?
            mode = partial ? "release" : "debug"
            manifest = component_reuse_manifest(scratch, partial: partial)
            output = File.join(scratch, "mixed-#{choice}-#{second}-#{mode}")
            transform = ->(original : String) do
              plan = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!.instance_plan
              # The first component needs 25 visits and the second needs 11 more.
              ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, optimization, max_choice_visits: 30)
              ir.scan(/^retire_\d+_\d+:$/m).size.should eq(2)
              ir.should_not match(/%borrowed_root_\d+ = phi ptr/)
              baseline = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, optimization, max_choice_visits: 0)
              baseline.should_not match(/^retire_\d+_\d+:$/m)
              instrument_dynamic_reuse(ir)
            end
            observe_native_instance_emission(project, output, mode, report_enabled: true, manifest: manifest,
              instance_optimization: optimization, transform_ir: transform, link_object: host)
            stdout, stderr = IO::Memory.new, IO::Memory.new
            status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"),
              args: [choice.to_s], output: stdout, error: stderr)
            status.success?.should be_true, "#{choice} #{second} #{mode} (#{status}): #{stderr}"
            stderr.to_s.should be_empty
            stdout.to_s.should eq(oracle[:stdout] + "all component roots collected\n")
            next unless choice == 11 && second == 20 && optimization.direct?

            broken = File.join(scratch, "missing-clears")
            mutate = ->(original : String) do
              plan = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!.instance_plan
              ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, optimization, max_choice_visits: 30)
              instrument_dynamic_reuse(omit_component_clears(ir))
            end
            observe_native_instance_emission(project, broken, mode, report_enabled: true, manifest: manifest,
              instance_optimization: optimization, transform_ir: mutate, link_object: host)
            bad_out, bad_err = IO::Memory.new, IO::Memory.new
            rejected = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(broken, "bundle/bin/program"),
              args: [choice.to_s], output: bad_out, error: bad_err)
            rejected.exit_code?.should eq(23), bad_err.to_s
            bad_err.to_s.should contain("discarded first component")
            bad_out.to_s.should be_empty
          end
        end
      end
    end
  end
end

private def proved_root_loan_node : String
  <<-CRYSTAL
    class Node
      def initialize(@value : ::Int32)
        @link = self
      end

      def replace(other : ::Node, unused : ::Int32) : ::Int32
        @link = other
        17
      end

      def link(unused : ::Int32) : ::Node
        @link
      end

      def read(delta : ::Int32) : ::Int32
        @value + delta
      end

      def striped(value : ::Int32) : ::Node
        first = ::Node.new(value)
        second = ::Node.new(40)
        child = ::Node.new(30)
        other = ::Node.new(60)
        first.replace(child, 0)
        second.replace(other, 0)
        if value > 30
          first
        else
          second
        end
      end

      def pick(value : ::Int32) : ::Node
        first = ::Node.new(value)
        second = ::Node.new(40)
        if value > 30
          first
        else
          second
        end
      end

      def wide(value : ::Int32) : ::Node
        first = ::Node.new(value)
        child = ::Node.new(30)
        second = ::Node.new(50)
        other = ::Node.new(60)
        first.replace(child, 0)
        second.replace(other, 0)
        if value > 70
          first
        else
          second
        end
      end

      def single(value : ::Int32) : ::Node
        result = ::Node.new(value)
        result
      end
    end

    owner = Node.new(10)
    CRYSTAL
end

private def proved_root_loan_source(choice : Int32, wide : Int32) : String
  <<-CRYSTAL
    #{proved_root_loan_node}
    picked = owner.pick(#{choice})
    made = owner.wide(#{wide})
    last = owner.single(90)
    puts(last.read(1))
    puts(made.read(1))
    puts(made.link(0).read(1))
    puts(picked.read(1))
    puts(picked.link(0).read(1))
    puts(owner.read(1))
    CRYSTAL
end

private def proved_root_loan_manifest(scratch : String, *, partial : Bool, policy : String = "proved-reuse-v12") : String
  manifest = JSON.parse(File.read(component_reuse_manifest(scratch, partial: partial)))
  manifest["native_instance_runtime"]["root_policy"].as_h["id"] = JSON::Any.new("registered-static-root-table-#{policy}")
  path = File.join(scratch, "#{policy}-#{partial}.json")
  File.write(path, manifest.to_json)
  path
end

private def proved_root_count(ir : String) : Int32
  ir.match(/@instance_roots = internal global \[(\d+) x ptr\]/).not_nil![1].to_i
end

private def check_proved_root_loans(*, split_budget : Bool)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("proved-root-loans") do |scratch|
    host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-proved-reuse.c"))
    {11, 71}.each do |choice|
      {20, 80}.each do |wide|
        project = File.join(scratch, "project-#{choice}-#{wide}")
        Dir.mkdir(project)
        File.write(File.join(project, "main.cr"), proved_root_loan_source(choice, wide))
        oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
        oracle[:success].should be_true, oracle[:stderr]
        expected = "91\n#{wide > 70 ? "81\n31" : "51\n61"}\n#{choice > 30 ? 72 : 41}\n#{choice > 30 ? 72 : 41}\n11\n"
        oracle[:stdout].should eq(expected)
        {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |optimization|
          partial = !optimization.direct?
          mode = partial ? "release" : "debug"
          # At 24, the legacy replay consumes a guard visit before wide
          # fails. The split budget preserves five visits for the loan.
          budget = split_budget ? 24 : 25
          baseline_policy = split_budget ? "v12-limited" : "v11"
          baseline_manifest = if split_budget
                                proved_root_loan_manifest(scratch, partial: partial)
                              else
                                component_reuse_manifest(scratch, partial: partial)
                              end
          baseline_output = File.join(scratch, "#{baseline_policy}-#{choice}-#{wide}-#{mode}")
          baseline = ->(original : String) do
            plan = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!.instance_plan
            ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, optimization, max_choice_visits: budget)
            proved_root_count(ir).should eq(8)
            ir.scan(/^retire_\d+_\d+:$/m).size.should eq(2)
            ir.should_not match(/%borrowed_root_\d+ = phi ptr/)
            ir
          end
          observe_native_instance_emission(project, baseline_output, mode, report_enabled: true,
            manifest: baseline_manifest, instance_optimization: optimization, transform_ir: baseline)
          native_reference_program_output(baseline_output).should eq(oracle[:stdout])

          output = File.join(scratch, "#{split_budget ? "v13" : "v12"}-#{choice}-#{wide}-#{mode}")
          transform = ->(original : String) do
            plan = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!.instance_plan
            ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, optimization, max_choice_visits: budget)
            proved_root_count(ir).should eq(7)
            ir.scan(/^retire_\d+_\d+:$/m).size.should eq(2)
            ir.scan(/%borrowed_root_\d+ = phi ptr/).size.should eq(1)
            instrument_dynamic_reuse(ir)
          end
          observe_native_instance_emission(project, output, mode, report_enabled: true,
            manifest: proved_root_loan_manifest(scratch, partial: partial, policy: split_budget ? "budget-reuse-v13" : "proved-reuse-v12"), instance_optimization: optimization,
            transform_ir: transform, link_object: host)
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"),
            args: [choice.to_s], output: stdout, error: stderr)
          status.success?.should be_true, "#{choice} #{wide} #{mode} (#{status}): #{stderr}"
          stderr.to_s.should be_empty
          stdout.to_s.should eq(oracle[:stdout] + "all proved roots collected\n")

          next unless choice == 11 && wide == 20 && optimization.direct?
          broken = File.join(scratch, "wrong-donor")
          mutate = ->(original : String) { corrupt_dynamic_reuse(transform.call(original)) }
          observe_native_instance_emission(project, broken, mode, report_enabled: true,
            manifest: proved_root_loan_manifest(scratch, partial: partial, policy: split_budget ? "budget-reuse-v13" : "proved-reuse-v12"), instance_optimization: optimization,
            transform_ir: mutate, link_object: host)
          bad_out, bad_err = IO::Memory.new, IO::Memory.new
          rejected = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(broken, "bundle/bin/program"),
            args: [choice.to_s], output: bad_out, error: bad_err)
          rejected.exit_code?.should eq(21), bad_err.to_s
          bad_err.to_s.should contain("last used slot")
          bad_out.to_s.should be_empty
        end
      end
    end
  end
end

describe "ProductCompiler proved root loans" do
  it "borrows from a completed component across an interrupted wide replay" do
    check_proved_root_loans(split_budget: false)
  end

  it "preserves loan visits when a wide replay exceeds its budget" do
    check_proved_root_loans(split_budget: true)
  end
end

private def deadline_root_loan_source(first : Int32, second : Int32, wide : Int32) : String
  <<-CRYSTAL
    #{proved_root_loan_node}
    picked = owner.pick(#{first})
    picked2 = owner.pick(#{second})
    made = owner.wide(#{wide})
    last = owner.single(90)
    puts(made.read(1))
    puts(made.link(0).read(1))
    puts(picked2.read(1))
    puts(picked.read(1))
    puts(picked.link(0).read(1))
    puts(last.read(1))
    puts(owner.read(1))
    CRYSTAL
end

private def fragmented_root_loan_source(first : Int32, second : Int32, wide : Int32) : String
  <<-CRYSTAL
    #{proved_root_loan_node}
    striped = owner.striped(#{first})
    picked = owner.pick(#{second})
    made = owner.wide(#{wide})
    puts(made.read(1))
    puts(picked.read(1))
    puts(striped.read(1))
    puts(owner.read(1))
    CRYSTAL
end

private def omit_second_deadline_clears(ir : String) : String
  start = ir.index("retire_1_0:") || raise "missing second retirement"
  finish = ir.index("retire_done_1:", start) || raise "missing second retirement end"
  section = ir.byte_slice(start, finish - start)
  clears = section.lines.select(&.starts_with?("  store volatile ptr null, ptr "))
  clears.size.should eq(2)
  clears.each { |line| section = section.sub("#{line}\n", "") }
  ir.sub(ir.byte_slice(start, finish - start), section)
end

private def check_second_root_retirement(*, striped : Bool)
  policies = striped ? {"deadline-reuse-v14", "fragment-reuse-v15"} : {"budget-reuse-v13", "deadline-reuse-v14"}
  budget = striped ? 32 : 30
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("deadline-root-search") do |scratch|
    host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-proved-reuse.c"))
    { {11, 71, 20}, {71, 11, 80} }.each do |first, second, wide|
      project = File.join(scratch, "project-#{first}")
      Dir.mkdir(project)
      source = striped ? fragmented_root_loan_source(first, second, wide) : deadline_root_loan_source(first, second, wide)
      File.write(File.join(project, "main.cr"), source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      if striped
        expected = "#{wide > 70 ? 81 : 51}\n#{second > 30 ? 72 : 41}\n#{first > 30 ? 72 : 41}\n11\n"
        oracle[:stdout].should eq(expected)
      end
      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |optimization|
        partial = !optimization.direct?
        mode = partial ? "release" : "debug"
        policies.each_with_index do |policy, index|
          retire_second = index == 1
          manifest = proved_root_loan_manifest(scratch, partial: partial, policy: policy)
          output = File.join(scratch, "#{first}-#{mode}-#{policy}")
          transform = ->(original : String) do
            plan = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!.instance_plan
            ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, optimization, max_choice_visits: budget)
            proved_root_count(ir).should eq(striped ? 11 : 10)
            ir.scan(/^retire_\d+_\d+:$/m).size.should eq(retire_second ? 4 : 2)
            ir.should_not match(/%borrowed_root_\d+ = phi ptr/)
            instrument_dynamic_reuse(ir)
          end
          observe_native_instance_emission(project, output, mode, report_enabled: true, manifest: manifest,
            instance_optimization: optimization, transform_ir: transform, link_object: host)
          args = [first.to_s, second.to_s, retire_second ? "1" : "0"]
          args << "striped" if striped
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"),
            args: args, output: stdout, error: stderr)
          status.success?.should be_true, "#{first} #{second} #{mode} #{policy} (#{status}): #{stderr}"
          stderr.to_s.should be_empty
          stdout.to_s.should eq(oracle[:stdout] + "all proved roots collected\n")

          next unless first == 11 && optimization.direct? && retire_second
          broken = File.join(scratch, "missing-second-clears")
          mutate = ->(original : String) do
            plan = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!.instance_plan
            ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, optimization, max_choice_visits: budget)
            instrument_dynamic_reuse(omit_second_deadline_clears(ir))
          end
          observe_native_instance_emission(project, broken, mode, report_enabled: true, manifest: manifest,
            instance_optimization: optimization, transform_ir: mutate, link_object: host)
          bad_out, bad_err = IO::Memory.new, IO::Memory.new
          rejected = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(broken, "bundle/bin/program"),
            args: args, output: bad_out, error: bad_err)
          rejected.exit_code?.should eq(23), bad_err.to_s
          bad_err.to_s.should contain("second discarded before wide")
          bad_out.to_s.should be_empty
        end
      end
    end
  end
end

describe "ProductCompiler deadline-aware root search" do
  it "retires both picks when the later singleton cannot borrow" do
    check_second_root_retirement(striped: false)
  end
end

describe "ProductCompiler fragmented root loans" do
  it "avoids reserving replay for a wide request across interleaved holes" do
    check_second_root_retirement(striped: true)
  end
end

describe "ProductCompiler deadline-aware root loans" do
  it "keeps the eligible 24-visit loan layout" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("deadline-eligible-loan") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-proved-reuse.c"))
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), proved_root_loan_source(11, 20))
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |optimization|
        partial = !optimization.direct?
        mode = partial ? "release" : "debug"
        previous : String? = nil
        {"budget-reuse-v13", "deadline-reuse-v14", "offset-reuse-v16"}.each do |policy|
          output = File.join(scratch, "#{mode}-#{policy}")
          transform = ->(original : String) do
            plan = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!.instance_plan
            ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, optimization, max_choice_visits: 24)
            proved_root_count(ir).should eq(7)
            ir.scan(/%borrowed_root_\d+ = phi ptr/).size.should eq(1)
            if previous
              ir.should eq(previous)
            else
              previous = ir
            end
            instrument_dynamic_reuse(ir)
          end
          observe_native_instance_emission(project, output, mode, report_enabled: true,
            manifest: proved_root_loan_manifest(scratch, partial: partial, policy: policy),
            instance_optimization: optimization, transform_ir: transform, link_object: host)
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"),
            args: ["11"], output: stdout, error: stderr)
          status.success?.should be_true, "#{mode} #{policy} (#{status}): #{stderr}"
          stderr.to_s.should be_empty
          stdout.to_s.should eq(oracle[:stdout] + "all proved roots collected\n")
        end
      end
    end
  end
end

private def offset_root_loan_source : String
  <<-CRYSTAL
    #{proved_root_loan_node}
    picked = owner.wide(11)
    saved = picked.link(0)
    made = owner.pick(80)
    extra = owner.wide(80)
    puts(made.read(1))
    puts(extra.read(1))
    puts(extra.link(0).read(1))
    puts(saved.read(1))
    puts(owner.read(1))
    CRYSTAL
end

describe "ProductCompiler offset-aware root loans" do
  it "avoids reserving an impossible contiguous loan while keeping saved children rooted" do
    AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("offset-root-loan") do |scratch|
      host = compile_native_instance_probe_host(scratch, File.join(__DIR__, "fixtures/instance-proved-reuse.c"))
      project = File.join(scratch, "project")
      Dir.mkdir(project)
      File.write(File.join(project, "main.cr"), offset_root_loan_source)
      oracle = AdamasV2::SpecSupport::NativeInstanceBridge.run_pinned(project)
      oracle[:success].should be_true, oracle[:stderr]
      oracle[:stdout].should eq("81\n81\n31\n61\n11\n")
      {AdamasV2::NativeInstanceOptimizationMode::Direct, AdamasV2::NativeInstanceOptimizationMode::ScalarReplaceLocalFields}.each do |optimization|
        partial = !optimization.direct?
        mode = partial ? "release" : "debug"
        {"fragment-reuse-v15", "offset-reuse-v16"}.each do |policy|
          output = File.join(scratch, "#{mode}-#{policy}")
          transform = ->(original : String) do
            plan = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!.instance_plan
            ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, optimization, max_choice_visits: 34)
            proved_root_count(ir).should eq(11)
            ir.scan(/^retire_\d+_\d+:$/m).size.should eq(policy == "offset-reuse-v16" ? 4 : 2)
            ir.should_not match(/%borrowed_root_\d+ = phi ptr/)
            instrument_dynamic_reuse(ir)
          end
          observe_native_instance_emission(project, output, mode, report_enabled: true,
            manifest: proved_root_loan_manifest(scratch, partial: partial, policy: policy),
            instance_optimization: optimization, transform_ir: transform, link_object: host)
          stdout, stderr = IO::Memory.new, IO::Memory.new
          status = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(output, "bundle/bin/program"),
            args: ["11", policy == "offset-reuse-v16" ? "offset-retire" : "offset"], output: stdout, error: stderr)
          status.success?.should be_true, "#{mode} #{policy} (#{status}): #{stderr}"
          stderr.to_s.should be_empty
          stdout.to_s.should eq(oracle[:stdout] + "all proved roots collected\n")

          next unless optimization.direct? && policy == "offset-reuse-v16"
          broken = File.join(scratch, "missing-offset-clears")
          mutate = ->(original : String) do
            plan = AdamasV2::SpecSupport::NativeInstanceEmissionObservation.active.not_nil!.report.not_nil!.instance_plan
            ir = AdamasV2::LLVMNativeInstanceEmitter.emit(plan, optimization, max_choice_visits: 34)
            instrument_dynamic_reuse(omit_component_clears(ir))
          end
          observe_native_instance_emission(project, broken, mode, report_enabled: true,
            manifest: proved_root_loan_manifest(scratch, partial: partial, policy: policy),
            instance_optimization: optimization, transform_ir: mutate, link_object: host)
          bad_out, bad_err = IO::Memory.new, IO::Memory.new
          rejected = AdamasV2::SpecSupport::NativeCrashReport.run(File.join(broken, "bundle/bin/program"),
            args: ["11", "offset-retire"], output: bad_out, error: bad_err)
          rejected.exit_code?.should eq(23), bad_err.to_s
          bad_err.to_s.should contain("offset discarded child")
          bad_out.to_s.should be_empty
        end
      end
    end
  end
end
