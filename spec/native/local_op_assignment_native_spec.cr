require "spec"
require "file_utils"
require "file/tempfile"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private LOCAL_OP_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private LOCAL_OP_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def local_op_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("local-op-native", "mem://local-op-native/#{label}", "root"),
    source.to_slice
  )
end

private def local_op_native_output(label : String) : String
  root = File.tempname(prefix: "adamas-local-op-native-#{Process.pid}-#{label}-", suffix: nil)
  Dir.mkdir(root)
  output = File.join(root, "artifact")
  raise ArgumentError.new("owned native output path unexpectedly exists") if File.exists?(output) || File.symlink?(output)
  output
end

private def assert_local_op_native_case(
  operator_text : String,
  stem : String,
  tag : AdamasV2::ScalarLocalOpAssignmentOperator,
  intrinsic : String,
  initial_value : Int32,
  rhs_value : Int32,
  final_expression : String,
  mode : String,
  expected_harness : String,
) : Nil
  label = "#{stem}-#{final_expression}-#{mode}"
  # The parser accepts a nested OpAssign in an expression RHS, while plain `=` is
  # statement-only. Keep the second compound update as a same-slot RHS effect.
  source = "counter = #{initial_value}\nresult = (counter #{operator_text} (counter += #{rhs_value}))\n#{final_expression}"
  revision = local_op_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  syntax_tree = parsed.tree.not_nil!
  syntax_ops = syntax_tree.nodes.select(&.kind.op_assign?)
  syntax_ops.size.should eq(2)
  syntax_op = syntax_ops.min_by(&.span.start_byte)
  nested_syntax_op = syntax_ops.max_by(&.span.start_byte)
  syntax_op.name.should eq(stem)
  nested_syntax_op.name.should eq("+")

  syntax_target = syntax_tree.resolve(syntax_op.children.first)
  syntax_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  syntax_target.name.should eq("counter")
  nested_syntax_target = syntax_tree.resolve(nested_syntax_op.children.first)
  nested_syntax_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  nested_syntax_target.name.should eq("counter")
  grouped_rhs = syntax_tree.resolve(syntax_op.children.last)
  grouped_rhs.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
  syntax_tree.resolve(grouped_rhs.children.first).ref.should eq(nested_syntax_op.ref)
  nested_rhs_syntax = syntax_tree.resolve(nested_syntax_op.children.last)
  nested_rhs_syntax.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
  nested_rhs_syntax.value.should eq(rhs_value.to_s)
  nested_literal_syntax = nested_rhs_syntax
  nested_literal_syntax.span.end_byte.should eq(
    nested_literal_syntax.span.start_byte + rhs_value.to_s.bytesize
  )
  source.byte_slice(
    nested_literal_syntax.span.start_byte.to_i32,
    (nested_literal_syntax.span.end_byte - nested_literal_syntax.span.start_byte).to_i32
  ).should eq(rhs_value.to_s)

  lowering = AdamasV2::ScalarLowerer.new(revision).lower(syntax_tree)
  lowering.success?.should be_true, lowering.diagnostic.try(&.message)
  tree = lowering.tree.not_nil!
  compound_nodes = tree.nodes.select(&.kind.local_op_assign_checked?)
  compound_nodes.size.should eq(2)
  compound = compound_nodes.find do |node|
    node.span.start_byte == syntax_op.span.start_byte && node.span.end_byte == syntax_op.span.end_byte
  end.not_nil!
  nested_compound = compound_nodes.find do |node|
    node.span.start_byte == nested_syntax_op.span.start_byte && node.span.end_byte == nested_syntax_op.span.end_byte
  end.not_nil!
  compound.kind.should eq(AdamasV2::ScalarNodeKind::LocalOpAssignChecked)
  compound.local_op_assignment_operator.not_nil!.should eq(tag)
  compound.name.should eq("counter")
  nested_compound.local_op_assignment_operator.not_nil!.should eq(AdamasV2::ScalarLocalOpAssignmentOperator::Add)
  nested_compound.name.should eq("counter")
  nested_compound.local_slot.should eq(compound.local_slot)

  operator_span = compound.operator_span.not_nil!
  operator_span.start_byte.should eq(syntax_op.name_span.not_nil!.start_byte)
  operator_span.end_byte.should eq(syntax_op.name_span.not_nil!.end_byte)
  source.byte_slice(operator_span.start_byte.to_i32, (operator_span.end_byte - operator_span.start_byte).to_i32).should eq(operator_text)
  nested_operator_span = nested_compound.operator_span.not_nil!
  nested_operator_span.start_byte.should eq(nested_syntax_op.name_span.not_nil!.start_byte)
  nested_operator_span.end_byte.should eq(nested_syntax_op.name_span.not_nil!.end_byte)
  source.byte_slice(nested_operator_span.start_byte.to_i32, (nested_operator_span.end_byte - nested_operator_span.start_byte).to_i32).should eq("+=")

  children = compound.children
  children.size.should eq(2)
  old_read = tree.resolve(children.first)
  old_read.kind.should eq(AdamasV2::ScalarNodeKind::LocalRead)
  old_read.local_slot.should eq(compound.local_slot)
  old_read.name.should eq("counter")
  old_read.span.start_byte.should eq(syntax_target.span.start_byte)
  old_read.span.end_byte.should eq(syntax_target.span.end_byte)
  rhs_syntax = syntax_tree.resolve(syntax_op.children.last)
  rhs_node = tree.resolve(children.last)
  rhs_node.kind.should eq(AdamasV2::ScalarNodeKind::Group)
  rhs_node.span.start_byte.should eq(rhs_syntax.span.start_byte)
  rhs_node.span.end_byte.should eq(rhs_syntax.span.end_byte)
  rhs_node.children.size.should eq(1)
  tree.resolve(rhs_node.children.first).ref.should eq(nested_compound.ref)

  nested_children = nested_compound.children
  nested_children.size.should eq(2)
  nested_old_read = tree.resolve(nested_children.first)
  nested_old_read.kind.should eq(AdamasV2::ScalarNodeKind::LocalRead)
  nested_old_read.local_slot.should eq(compound.local_slot)
  nested_old_read.name.should eq("counter")
  nested_old_read.span.start_byte.should eq(nested_syntax_target.span.start_byte)
  nested_old_read.span.end_byte.should eq(nested_syntax_target.span.end_byte)
  nested_rhs = tree.resolve(nested_children.last)
  nested_rhs.kind.should eq(AdamasV2::ScalarNodeKind::Int32Literal)
  nested_rhs.value.should eq(rhs_value)
  nested_rhs.span.start_byte.should eq(nested_literal_syntax.span.start_byte)
  nested_rhs.span.end_byte.should eq(nested_literal_syntax.span.end_byte)
  tree.value_type(compound.ref).should eq(AdamasV2::ScalarValueType::Int32)
  tree.local_names[compound.local_slot.not_nil!].should eq("counter")

  output = local_op_native_output(label)
  result = AdamasV2::NativeSliceCompiler.new(LOCAL_OP_NATIVE_MANIFEST).compile(
    revision, output, LOCAL_OP_NATIVE_TARGET, mode, true
  )
  result.success?.should be_true, result.diagnostic.try(&.message)
  result.executable_path.should_not be_nil

  # Bind the outer old-value temp, nested old-value temp, checked result temps,
  # and both stores. Sequence alone would miss an intrinsic fed by the wrong
  # local or a store that writes an unrelated result.
  llvm_lines = File.read(File.join(output, "module.ll")).lines
  slot = compound.local_slot.not_nil!
  local_load_indices = [] of Int32
  local_store_indices = [] of Int32
  intrinsic_indices = [] of Int32
  llvm_lines.each_with_index do |line, index|
    if line.includes?(" = load i32, ptr %local#{slot}, align 4")
      local_load_indices << index
    end
    if line.includes?("store i32") && line.includes?("ptr %local#{slot}, align 4")
      local_store_indices << index
    end
    if line.includes?(" = call { i32, i1 } @llvm.") && line.includes?(".with.overflow.i32")
      intrinsic_indices << index
    end
  end

  expected_counter_loads = final_expression == "counter" ? 3 : 2
  local_load_indices.size.should eq(expected_counter_loads)
  local_store_indices.size.should eq(3)
  expected_intrinsics = 2
  intrinsic_indices.size.should eq(expected_intrinsics)

  outer_load_index = local_load_indices[0]
  nested_load_index = local_load_indices[1]
  outer_load_temp = llvm_lines[outer_load_index].split(" = ").first.strip
  nested_load_temp = llvm_lines[nested_load_index].split(" = ").first.strip
  outer_load_index.should be < nested_load_index

  nested_rhs_operand = rhs_value.to_s

  nested_compound_calls = intrinsic_indices.select do |index|
    llvm_lines[index].includes?(
      "@llvm.sadd.with.overflow.i32(i32 #{nested_load_temp}, i32 #{nested_rhs_operand})"
    )
  end
  nested_compound_calls.size.should eq(1)
  nested_compound_index = nested_compound_calls.first
  nested_pair_temp = llvm_lines[nested_compound_index].split(" = ").first.strip
  nested_result_line = llvm_lines[nested_compound_index + 1].strip
  nested_result_temp = nested_result_line.split(" = ").first.strip
  nested_result_line.should eq(
    "#{nested_result_temp} = extractvalue { i32, i1 } #{nested_pair_temp}, 0"
  )

  outer_compound_calls = intrinsic_indices.select do |index|
    llvm_lines[index].includes?(
      "@llvm.#{intrinsic}.with.overflow.i32(i32 #{outer_load_temp}, i32 #{nested_result_temp})"
    )
  end
  outer_compound_calls.size.should eq(1)
  outer_compound_index = outer_compound_calls.first
  outer_pair_temp = llvm_lines[outer_compound_index].split(" = ").first.strip
  outer_result_line = llvm_lines[outer_compound_index + 1].strip
  outer_result_temp = outer_result_line.split(" = ").first.strip
  outer_result_line.should eq(
    "#{outer_result_temp} = extractvalue { i32, i1 } #{outer_pair_temp}, 0"
  )

  inner_store_index = local_store_indices[1]
  outer_store_index = local_store_indices[2]
  llvm_lines[inner_store_index].strip.should eq(
    "store i32 #{nested_result_temp}, ptr %local#{slot}, align 4"
  )
  llvm_lines[outer_store_index].strip.should eq(
    "store i32 #{outer_result_temp}, ptr %local#{slot}, align 4"
  )
  nested_load_index.should be < nested_compound_index
  nested_compound_index.should be < inner_store_index
  inner_store_index.should be < outer_compound_index
  outer_compound_index.should be < outer_store_index

  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq(expected_harness)
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(File.dirname(output)) if output
end

private def assert_local_op_non_idempotent_rhs_case(final_expression : String, mode : String) : Nil
  label = "rhs-mutates-target-#{final_expression}-#{mode}"
  source = "counter = 2\nresult = (counter += (counter += 1))\n#{final_expression}"
  revision = local_op_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

  syntax_tree = parsed.tree.not_nil!
  syntax_ops = syntax_tree.nodes.select(&.kind.op_assign?)
  syntax_ops.size.should eq(2)
  outer_syntax_op = syntax_ops.min_by(&.span.start_byte)
  nested_syntax_op = syntax_ops.max_by(&.span.start_byte)
  outer_syntax_op.name.should eq("+")
  nested_syntax_op.name.should eq("+")
  outer_target = syntax_tree.resolve(outer_syntax_op.children.first)
  nested_target = syntax_tree.resolve(nested_syntax_op.children.first)
  outer_target.name.should eq("counter")
  nested_target.name.should eq("counter")
  grouped_rhs = syntax_tree.resolve(outer_syntax_op.children.last)
  grouped_rhs.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
  syntax_tree.resolve(grouped_rhs.children.first).ref.should eq(nested_syntax_op.ref)
  source.includes?("counter += (counter += 1)").should be_true

  lowering = AdamasV2::ScalarLowerer.new(revision).lower(syntax_tree)
  lowering.success?.should be_true, lowering.diagnostic.try(&.message)
  tree = lowering.tree.not_nil!
  compound_nodes = tree.nodes.select(&.kind.local_op_assign_checked?)
  compound_nodes.size.should eq(2)
  outer = compound_nodes.find do |node|
    node.span.start_byte == outer_syntax_op.span.start_byte && node.span.end_byte == outer_syntax_op.span.end_byte
  end.not_nil!
  nested = compound_nodes.find do |node|
    node.span.start_byte == nested_syntax_op.span.start_byte && node.span.end_byte == nested_syntax_op.span.end_byte
  end.not_nil!
  outer.local_op_assignment_operator.not_nil!.should eq(AdamasV2::ScalarLocalOpAssignmentOperator::Add)
  nested.local_op_assignment_operator.not_nil!.should eq(AdamasV2::ScalarLocalOpAssignmentOperator::Add)
  outer.local_slot.should eq(nested.local_slot)
  outer_rhs = tree.resolve(outer.children.last)
  outer_rhs.kind.should eq(AdamasV2::ScalarNodeKind::Group)
  outer_rhs.children.size.should eq(1)
  tree.resolve(outer_rhs.children.first).ref.should eq(nested.ref)
  tree.resolve(outer.children.first).kind.should eq(AdamasV2::ScalarNodeKind::LocalRead)
  tree.resolve(nested.children.first).kind.should eq(AdamasV2::ScalarNodeKind::LocalRead)

  output = local_op_native_output(label)
  result = AdamasV2::NativeSliceCompiler.new(LOCAL_OP_NATIVE_MANIFEST).compile(
    revision, output, LOCAL_OP_NATIVE_TARGET, mode, true
  )
  result.success?.should be_true, result.diagnostic.try(&.message)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq("VALUE 5\n")
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(File.dirname(output)) if output
end

private def assert_local_op_rhs_once_pin_core_case(mode : String) : Nil
  label = "rhs-once-nested-opassign-#{mode}"
  # The earlier Pin oracle used `calls = calls + 1`; simple `=` is not admitted
  # as a nested expression here. This is a native nested-OpAssign falsifier,
  # not same-source Pin parity.
  source = "counter = 2\ncalls = 0\nresult = (counter += (calls += 1))\nresult * 100 + calls * 10 + counter\n"
  revision = local_op_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  syntax_tree = parsed.tree.not_nil!
  syntax_ops = syntax_tree.nodes.select(&.kind.op_assign?)
  syntax_ops.size.should eq(2)
  outer_syntax_op = syntax_ops.min_by(&.span.start_byte)
  nested_syntax_op = syntax_ops.max_by(&.span.start_byte)
  outer_syntax_op.name.should eq("+")
  nested_syntax_op.name.should eq("+")
  syntax_tree.resolve(outer_syntax_op.children.first).name.should eq("counter")
  syntax_tree.resolve(nested_syntax_op.children.first).name.should eq("calls")
  grouped_rhs = syntax_tree.resolve(outer_syntax_op.children.last)
  grouped_rhs.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
  syntax_tree.resolve(grouped_rhs.children.first).ref.should eq(nested_syntax_op.ref)
  source.includes?("counter += (calls += 1)").should be_true

  lowering = AdamasV2::ScalarLowerer.new(revision).lower(syntax_tree)
  lowering.success?.should be_true, lowering.diagnostic.try(&.message)
  tree = lowering.tree.not_nil!
  compound_nodes = tree.nodes.select(&.kind.local_op_assign_checked?)
  compound_nodes.size.should eq(2)
  compound = compound_nodes.find do |node|
    node.span.start_byte == outer_syntax_op.span.start_byte && node.span.end_byte == outer_syntax_op.span.end_byte
  end.not_nil!
  nested_compound = compound_nodes.find do |node|
    node.span.start_byte == nested_syntax_op.span.start_byte && node.span.end_byte == nested_syntax_op.span.end_byte
  end.not_nil!
  compound.children.size.should eq(2)
  tree.resolve(compound.children.first).kind.should eq(AdamasV2::ScalarNodeKind::LocalRead)
  tree.resolve(compound.children.first).name.should eq("counter")
  compound_rhs = tree.resolve(compound.children.last)
  compound_rhs.kind.should eq(AdamasV2::ScalarNodeKind::Group)
  compound_rhs.children.size.should eq(1)
  tree.resolve(compound_rhs.children.first).ref.should eq(nested_compound.ref)
  nested_compound.name.should eq("calls")
  nested_compound.children.size.should eq(2)
  tree.resolve(nested_compound.children.first).kind.should eq(AdamasV2::ScalarNodeKind::LocalRead)
  tree.resolve(nested_compound.children.first).name.should eq("calls")

  output = local_op_native_output(label)
  result = AdamasV2::NativeSliceCompiler.new(LOCAL_OP_NATIVE_MANIFEST).compile(
    revision, output, LOCAL_OP_NATIVE_TARGET, mode, true
  )
  result.success?.should be_true, result.diagnostic.try(&.message)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  # counter/result=3 and calls=1 produce 313; repeating the nested RHS changes it.
  stdout.to_s.should eq("VALUE 313\n")
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(File.dirname(output)) if output
end

private def assert_local_op_recursive_frame_case(mode : String) : Nil
  label = "recursive-frame-#{mode}"
  # Each frame updates its own local before recursing, then reads it afterward;
  # the outer call must still return 3 after the deepest call used 0.
  source = "recurse(3)\ndef recurse(n : Int32) : Int32\n  local = n\n  local += 0\n  if n == 0\n    0\n  else\n    recurse(n - 1)\n  end\n  local\nend"
  revision = local_op_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  syntax_tree = parsed.tree.not_nil!
  syntax_ops = syntax_tree.nodes.select(&.kind.op_assign?)
  syntax_ops.size.should eq(1)
  syntax_target = syntax_tree.resolve(syntax_ops.first.children.first)
  syntax_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  syntax_target.name.should eq("local")

  lowering = AdamasV2::ScalarProgramLowerer.new(revision, syntax_tree).lower
  lowering.success?.should be_true, lowering.diagnostic.try(&.message)
  program = lowering.program.not_nil!
  program.functions.size.should eq(1)
  function = program.functions.first
  compound_nodes = function.body.nodes.select(&.kind.local_op_assign_checked?)
  compound_nodes.size.should eq(1)
  compound = compound_nodes.first
  compound.local_op_assignment_operator.not_nil!.should eq(AdamasV2::ScalarLocalOpAssignmentOperator::Add)
  function.body.local_names[compound.local_slot.not_nil!].should eq("local")

  output = local_op_native_output(label)
  result = AdamasV2::NativeSliceCompiler.new(LOCAL_OP_NATIVE_MANIFEST).compile(
    revision, output, LOCAL_OP_NATIVE_TARGET, mode, true
  )
  result.success?.should be_true, result.diagnostic.try(&.message)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq("VALUE 3\n")
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(File.dirname(output)) if output
end

private def assert_local_op_overflow_case(
  mode : String,
  operator_text : String,
  intrinsic : String,
  initial_value : String,
  rhs_value : String,
) : Nil
  label = "overflow-#{intrinsic}-#{mode}"
  source = "counter = #{initial_value}\ncounter #{operator_text} #{rhs_value}\n0"
  revision = local_op_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  syntax_tree = parsed.tree.not_nil!
  syntax_tree.nodes.count(&.kind.op_assign?).should eq(1)

  lowering = AdamasV2::ScalarLowerer.new(revision).lower(syntax_tree)
  lowering.success?.should be_true, lowering.diagnostic.try(&.message)
  tree = lowering.tree.not_nil!
  tree.nodes.count(&.kind.local_op_assign_checked?).should eq(1)

  output = local_op_native_output(label)
  result = AdamasV2::NativeSliceCompiler.new(LOCAL_OP_NATIVE_MANIFEST).compile(
    revision, output, LOCAL_OP_NATIVE_TARGET, mode, true
  )
  result.success?.should be_true, result.diagnostic.try(&.message)

  # The checked intrinsic must branch to overflow before the compound store;
  # the only same-slot store after it belongs to the normal continuation.
  llvm_lines = File.read(File.join(output, "module.ll")).lines
  intrinsic_index = -1
  llvm_lines.each_with_index do |line, index|
    if line.includes?(" = call { i32, i1 } @llvm.#{intrinsic}.with.overflow.i32")
      intrinsic_index = index
    end
  end
  intrinsic_index.should be >= 0
  branch_index = -1
  (intrinsic_index + 1...llvm_lines.size).each do |index|
    line = llvm_lines[index]
    if line.includes?("label %overflow.") && line.includes?("label %continue.")
      branch_index = index
      break
    end
  end
  branch_index.should be > intrinsic_index
  branch_labels = llvm_lines[branch_index].split("label %")
  branch_labels.size.should eq(3)
  overflow_label = branch_labels[1].split(',').first
  continue_label = branch_labels[2].strip
  overflow_label_index = llvm_lines.index { |line| line.strip == "#{overflow_label}:" }.not_nil!
  continue_label_index = llvm_lines.index { |line| line.strip == "#{continue_label}:" }.not_nil!
  overflow_return_index = -1
  llvm_lines.each_with_index do |line, index|
    if index > overflow_label_index && line.strip == "ret i1 true"
      overflow_return_index = index
      break
    end
  end
  overflow_return_index.should be > overflow_label_index
  continue_label_index.should be > overflow_return_index

  slot_store_indices = [] of Int32
  llvm_lines.each_with_index do |line, index|
    if line.includes?("store i32") && line.includes?("ptr %local0, align 4")
      slot_store_indices << index
    end
  end
  slot_store_indices.size.should eq(2)
  compound_store_index = slot_store_indices.last
  compound_store_index.should be > continue_label_index
  store_in_overflow_block = llvm_lines[(overflow_label_index + 1)...overflow_return_index].any? do |line|
    line.includes?("store i32") && line.includes?("ptr %local0, align 4")
  end
  store_in_overflow_block.should be_false

  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq("OVERFLOW\n")
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(File.dirname(output)) if output
end

private def assert_local_op_loop_case(mode : String) : Nil
  label = "loop-sum-#{mode}"
  source = "sum = 0\ni = 1\nwhile i <= 3\n  sum += i\n  i = i + 1\nend\nsum"
  revision = local_op_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  syntax_tree = parsed.tree.not_nil!
  syntax_ops = syntax_tree.nodes.select(&.kind.op_assign?)
  syntax_ops.size.should eq(1)
  syntax_target = syntax_tree.resolve(syntax_ops.first.children.first)
  syntax_target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
  syntax_target.name.should eq("sum")

  lowering = AdamasV2::ScalarLowerer.new(revision).lower(syntax_tree)
  lowering.success?.should be_true, lowering.diagnostic.try(&.message)
  tree = lowering.tree.not_nil!
  compound_nodes = tree.nodes.select(&.kind.local_op_assign_checked?)
  compound_nodes.size.should eq(1)
  compound = compound_nodes.first
  compound.local_op_assignment_operator.not_nil!.should eq(AdamasV2::ScalarLocalOpAssignmentOperator::Add)
  tree.local_names[compound.local_slot.not_nil!].should eq("sum")
  loop_node = tree.nodes.find(&.kind.while?).not_nil!
  loop_body = tree.resolve(loop_node.children.last)
  loop_body.kind.should eq(AdamasV2::ScalarNodeKind::Sequence)
  loop_body.children.count { |child| tree.resolve(child).kind.local_op_assign_checked? }.should eq(1)

  output = local_op_native_output(label)
  result = AdamasV2::NativeSliceCompiler.new(LOCAL_OP_NATIVE_MANIFEST).compile(
    revision, output, LOCAL_OP_NATIVE_TARGET, mode, true
  )
  result.success?.should be_true, result.diagnostic.try(&.message)
  result.executable_path.should_not be_nil
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq("VALUE 6\n")
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(File.dirname(output)) if output
end

private def assert_local_op_nested_right_associated_case(mode : String) : Nil
  label = "nested-right-associated-#{mode}"
  source = "a = 1\nb = 2\nresult = (a += b += 3)\na * 100 + b * 10 + result\n"
  revision = local_op_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  syntax_tree = parsed.tree.not_nil!
  syntax_writes = syntax_tree.nodes.select(&.kind.op_assign?)
  syntax_writes.size.should eq(2)
  syntax_outer = syntax_writes.find { |node| syntax_tree.resolve(node.children.first).name == "a" }.not_nil!
  syntax_inner = syntax_writes.find { |node| syntax_tree.resolve(node.children.first).name == "b" }.not_nil!
  syntax_tree.resolve(syntax_outer.children.last).ref.should eq(syntax_inner.ref)

  lowering = AdamasV2::ScalarLowerer.new(revision).lower(syntax_tree)
  lowering.success?.should be_true, lowering.diagnostic.try(&.message)
  tree = lowering.tree.not_nil!
  compounds = tree.nodes.select(&.kind.local_op_assign_checked?)
  compounds.size.should eq(2)
  outer = compounds.find { |node| node.name == "a" }.not_nil!
  inner = compounds.find { |node| node.name == "b" }.not_nil!
  tree.resolve(outer.children.last).ref.should eq(inner.ref)
  tree.value_type(outer.ref).should eq(AdamasV2::ScalarValueType::Int32)

  output = local_op_native_output(label)
  result = AdamasV2::NativeSliceCompiler.new(LOCAL_OP_NATIVE_MANIFEST).compile(
    revision, output, LOCAL_OP_NATIVE_TARGET, mode, true
  )
  result.success?.should be_true, result.diagnostic.try(&.message)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  # Expected from right-associated evaluation: b=5, a=6, result=6.
  stdout.to_s.should eq("VALUE 656\n")
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(File.dirname(output)) if output
end

private def assert_local_op_if_arm_case(flag_value : Bool, mode : String) : Nil
  label = "both-if-arms-#{flag_value}-#{mode}"
  source = "flag = #{flag_value}\nsum = 3\nif flag\n  sum += 4\nelse\n  sum -= 1\nend\nsum\n"
  revision = local_op_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  syntax_tree = parsed.tree.not_nil!
  syntax_writes = syntax_tree.nodes.select(&.kind.op_assign?)
  syntax_writes.size.should eq(2)
  syntax_writes.each do |write|
    syntax_tree.resolve(write.children.first).name.should eq("sum")
  end

  lowering = AdamasV2::ScalarLowerer.new(revision).lower(syntax_tree)
  lowering.success?.should be_true, lowering.diagnostic.try(&.message)
  tree = lowering.tree.not_nil!
  compounds = tree.nodes.select(&.kind.local_op_assign_checked?)
  compounds.size.should eq(2)
  compounds.map(&.local_slot).uniq.size.should eq(1)
  compounds.each do |compound|
    tree.local_names[compound.local_slot.not_nil!].should eq("sum")
  end

  output = local_op_native_output(label)
  result = AdamasV2::NativeSliceCompiler.new(LOCAL_OP_NATIVE_MANIFEST).compile(
    revision, output, LOCAL_OP_NATIVE_TARGET, mode, true
  )
  result.success?.should be_true, result.diagnostic.try(&.message)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  expected = flag_value ? "VALUE 7\n" : "VALUE 2\n"
  stdout.to_s.should eq(expected)
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(File.dirname(output)) if output
end

private def assert_local_op_nominal_static_case(mode : String) : Nil
  label = "nominal-static-#{mode}"
  source = <<-CR
    class LocalOpStaticNative
      def self.answer : Int32
        value = 5
        value += 2
        value
      end
    end
    LocalOpStaticNative.answer()
    CR
  revision = local_op_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  syntax_tree = parsed.tree.not_nil!
  program_result = AdamasV2::ScalarProgramLowerer.new(
    revision, syntax_tree, parse_result: parsed
  ).lower
  program_result.success?.should be_true, program_result.diagnostic.try(&.message)
  program = program_result.program.not_nil!
  index = program.nominal_method_index.not_nil!
  record = index.records.find { |candidate| candidate.definition_name == "answer" }.not_nil!
  record.body.nodes.count(&.kind.local_op_assign_checked?).should eq(1)

  output = local_op_native_output(label)
  result = AdamasV2::NativeSliceCompiler.new(LOCAL_OP_NATIVE_MANIFEST).compile(
    revision, output, LOCAL_OP_NATIVE_TARGET, mode, true
  )
  result.success?.should be_true, result.diagnostic.try(&.message)
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq("VALUE 7\n")
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(File.dirname(output)) if output
end

private def local_op_tree_with_forged_metadata(
  tree : AdamasV2::ScalarTree,
  operator : AdamasV2::ScalarLocalOpAssignmentOperator?,
  operator_span : AdamasV2::SourceSpan?,
) : AdamasV2::ScalarTree
  nodes = tree.nodes.map do |node|
    if node.kind.local_op_assign_checked?
      AdamasV2::ScalarNode.new(
        node.ref,
        node.kind,
        node.span,
        node.value,
        node.local_slot,
        node.name,
        node.children,
        bool_value: node.bool_value,
        comparison_operators: node.comparison_operators,
        comparison_middle_policies: node.comparison_middle_policies,
        call_result_type: node.call_result_type,
        function_name_span: node.function_name_span,
        function_syntax_ref: node.function_syntax_ref,
        call_target: node.call_target,
        local_op_assignment_operator: operator,
        operator_span: operator_span
      )
    else
      node
    end
  end
  AdamasV2::ScalarTree.new(
    tree.revision,
    tree.arena_id,
    tree.root,
    tree.local_count,
    nodes,
    tree.local_types,
    tree.local_names
  )
end

describe AdamasV2::ScalarLowerer do
  it "emits the compound result and stored target value consistently in both modes" do
    {"debug", "release"}.each do |mode|
      {
        {"+=", "+", AdamasV2::ScalarLocalOpAssignmentOperator::Add, "sadd", 2, 1, "5"},
        {"-=", "-", AdamasV2::ScalarLocalOpAssignmentOperator::Subtract, "ssub", 8, -5, "5"},
        {"*=", "*", AdamasV2::ScalarLocalOpAssignmentOperator::Multiply, "smul", 2, 1, "6"},
      }.each do |operator_text, stem, tag, intrinsic, initial_value, rhs_value, expected_value|
        {"result", "counter"}.each do |final_expression|
          assert_local_op_native_case(
            operator_text, stem, tag, intrinsic, initial_value, rhs_value,
            final_expression, mode, "VALUE #{expected_value}\n"
          )
        end
      end
    end
  end

  it "rejects a bound non-Int32 target before lowering a value that could fit" do
    source = "flag = true\nflag += 1\n"
    revision = local_op_native_revision(source, "bool-target")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    result = AdamasV2::ScalarLowerer.new(revision).lower(parsed.tree.not_nil!)
    result.success?.should be_false
    result.tree.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
    diagnostic.range.as(AdamasV2::SourceSpan).start_byte.should eq(source.index("flag +=").not_nil!.to_i64)
  end

  it "checks a bound Bool target before an unsupported compound RHS" do
    source = "flag = true\nflag += \"not scalar\"\n"
    revision = local_op_native_revision(source, "bool-before-unsupported-rhs")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    syntax_tree = parsed.tree.not_nil!
    assignment = syntax_tree.nodes.find(&.kind.op_assign?).not_nil!
    target = syntax_tree.resolve(assignment.children.first)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    target.name.should eq("flag")

    lowered = AdamasV2::ScalarLowerer.new(revision).lower(syntax_tree)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
    range = diagnostic.range.as(AdamasV2::SourceSpan)
    range.start_byte.should eq(target.span.start_byte)
    range.end_byte.should eq(target.span.end_byte)

    # Control: the same RHS is outside this scalar slice for a valid target.
    rhs_control_source = "flag = 1\nflag += \"not scalar\"\n"
    rhs_control_revision = local_op_native_revision(rhs_control_source, "unsupported-rhs-control")
    rhs_control_parse = AdamasV2::Parser.new(rhs_control_revision).parse
    rhs_control_parse.status.should eq(AdamasV2::ParseStatus::Complete), rhs_control_parse.issue.try(&.message)
    rhs_control = AdamasV2::ScalarLowerer.new(rhs_control_revision).lower(rhs_control_parse.tree.not_nil!)
    rhs_control.success?.should be_false
    rhs_control.tree.should be_nil
    rhs_diagnostic = rhs_control.diagnostic.not_nil!
    rhs_diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    rhs_range = rhs_diagnostic.range.as(AdamasV2::SourceSpan)
    rhs_start = rhs_control_source.index("\"not scalar\"").not_nil!.to_i64
    rhs_range.start_byte.should eq(rhs_start)
    rhs_range.end_byte.should eq(rhs_start + "\"not scalar\"".bytesize.to_i64)
  end

  it "keeps a compound-updated local in its recursive frame in both modes" do
    {"debug", "release"}.each do |mode|
      assert_local_op_recursive_frame_case(mode)
    end
  end

  it "admits /= in the syntax tree and refuses it in the scalar lowering" do
    source = "counter = 1\ncounter /= 2\n"
    revision = local_op_native_revision(source, "division-assignment-scalar-refusal")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    syntax_tree = parsed.tree.not_nil!
    assignment = syntax_tree.nodes.find(&.kind.op_assign?).not_nil!
    assignment.name.should eq("/")
    operator_span = assignment.name_span.not_nil!
    operator_start = source.index("/=").not_nil!.to_i64
    operator_span.start_byte.should eq(operator_start)
    operator_span.end_byte.should eq(operator_start + 2_i64)

    lowered = AdamasV2::ScalarLowerer.new(revision).lower(syntax_tree)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("compound operator is outside the scalar slice")
    refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
    refused_span.validate_for!(revision)
    refused_span.start_byte.should eq(assignment.span.start_byte)
    refused_span.end_byte.should eq(assignment.span.end_byte)
  end

  it "evaluates a side-effecting nested OpAssign RHS once in both modes" do
    # The earlier Pin core used simple `=`; this native nested-OpAssign source
    # is a separate falsifier, not same-source Pin parity. The Pin puts wrapper
    # also differs from this harness.
    {"debug", "release"}.each do |mode|
      assert_local_op_rhs_once_pin_core_case(mode)
      {"result", "counter"}.each do |final_expression|
        assert_local_op_non_idempotent_rhs_case(final_expression, mode)
      end
    end
  end

  it "carries a local compound update through a finite loop in both modes" do
    {"debug", "release"}.each do |mode|
      assert_local_op_loop_case(mode)
    end
  end

  it "routes overflow from each local compound operator before its slot store in both modes" do
    {"debug", "release"}.each do |mode|
      {
        {"+=", "sadd", "2147483647", "1"},
        {"-=", "ssub", "-2147483647", "2"},
        {"*=", "smul", "50000", "50000"},
      }.each do |operator_text, intrinsic, initial_value, rhs_value|
        assert_local_op_overflow_case(mode, operator_text, intrinsic, initial_value, rhs_value)
      end
    end
  end

  it "rejects forged operator tags and spans against the source token" do
    source = "counter = 1\ncounter += 2\n"
    revision = local_op_native_revision(source, "forged-op-metadata")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    lowered = AdamasV2::ScalarLowerer.new(revision).lower(parsed.tree.not_nil!)
    lowered.success?.should be_true, lowered.diagnostic.try(&.message)
    tree = lowered.tree.not_nil!
    compound = tree.nodes.find(&.kind.local_op_assign_checked?).not_nil!
    span = compound.operator_span.not_nil!

    wrong_span = AdamasV2::SourceSpan.new(revision, span.start_byte + 1, span.end_byte)
    expect_raises(ArgumentError) do
      local_op_tree_with_forged_metadata(
        tree,
        AdamasV2::ScalarLocalOpAssignmentOperator::Add,
        wrong_span
      )
    end
    expect_raises(ArgumentError) do
      local_op_tree_with_forged_metadata(
        tree,
        AdamasV2::ScalarLocalOpAssignmentOperator::Subtract,
        span
      )
    end
  end
  it "preserves nested right-associated local updates in both modes" do
    {"debug", "release"}.each do |mode|
      assert_local_op_nested_right_associated_case(mode)
    end
  end

  it "keeps seeded updates in both if arms visible to a later read in both modes" do
    {"debug", "release"}.each do |mode|
      {true, false}.each do |flag_value|
        assert_local_op_if_arm_case(flag_value, mode)
      end
    end
  end

  it "lowers a local compound update through the admitted nominal-static method path" do
    {"debug", "release"}.each do |mode|
      assert_local_op_nominal_static_case(mode)
    end
  end
end
