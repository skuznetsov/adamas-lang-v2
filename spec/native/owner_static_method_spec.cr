require "spec"
require "digest/sha256"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private OWNER_STATIC_METHOD_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private OWNER_STATIC_METHOD_TARGET   = "aarch64-apple-darwin25.6.0"

private def owner_static_method_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("owner-static-native", "mem://owner-static-native/#{label}", "root"),
    source.to_slice
  )
end

private def owner_static_method_output(label : String) : String
  temporary = ENV["TMPDIR"]? || "/private/tmp"
  File.join(temporary, "owner-static-native-#{Process.pid}-#{label}")
end

private def owner_static_assert_native_value(source : String, label : String, expected : String, mode : String = "debug") : Nil
  output = owner_static_method_output(label)
  File.exists?(output).should be_false

  revision = owner_static_method_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

  native = AdamasV2::NativeSliceCompiler.new(OWNER_STATIC_METHOD_MANIFEST).compile(
    revision,
    output,
    OWNER_STATIC_METHOD_TARGET,
    mode,
    true
  )
  unless native.success?
    raise "expected native execution for #{label}, got #{native.diagnostic.try(&.code)}: #{native.diagnostic.try(&.message)}"
  end

  native.diagnostic.should be_nil
  executable = native.executable_path.not_nil!
  File.basename(executable).should eq("program")
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(executable, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq(expected)
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(output) if output && File.exists?(output)
end

private def owner_static_expect_guard(source : String, label : String) : Nil
  output = owner_static_method_output(label)
  File.exists?(output).should be_false

  revision = owner_static_method_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

  result = AdamasV2::NativeSliceCompiler.new(OWNER_STATIC_METHOD_MANIFEST).compile(
    revision,
    output,
    OWNER_STATIC_METHOD_TARGET,
    "debug",
    true
  )
  result.success?.should be_false
  diagnostic = result.diagnostic.not_nil!
  {
    AdamasV2::NativeDiagnosticCode::UnsupportedSyntax,
    AdamasV2::NativeDiagnosticCode::InvalidType,
    AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall,
  }.includes?(diagnostic.code).should be_true, "#{label}: #{diagnostic.code}: #{diagnostic.message}"
  File.exists?(output).should be_false
  Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
end

private def owner_static_expect_block_unsupported(source : String, label : String) : Nil
  output = owner_static_method_output(label)
  File.exists?(output).should be_false

  revision = owner_static_method_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

  tree = parsed.tree.not_nil!
  call_nodes = tree.nodes.select(&.kind.call_with_block?)
  call_nodes.size.should eq(1)
  call_with_block = call_nodes.first
  block = tree.resolve(call_with_block.children.last)
  block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
  block.block_parameters.map(&.name).should eq(["item"])

  result = AdamasV2::NativeSliceCompiler.new(OWNER_STATIC_METHOD_MANIFEST).compile(
    revision,
    output,
    OWNER_STATIC_METHOD_TARGET,
    "debug",
    true
  )
  result.success?.should be_false
  diagnostic = result.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), label
  diagnostic.message.should eq("syntax node is outside the scalar slice"), label
  diagnostic.range.should be_a(AdamasV2::SourceSpan), label
  diagnostic_span = diagnostic.range.as(AdamasV2::SourceSpan)
  diagnostic_span.validate_for!(revision)
  diagnostic_span.start_byte.should eq(call_with_block.span.start_byte), label
  diagnostic_span.end_byte.should eq(call_with_block.span.end_byte), label
  File.exists?(output).should be_false
  Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
ensure
  FileUtils.rm_rf(output) if output && File.exists?(output)
end

private def owner_static_expect_unsupported_parse(source : String, label : String) : Nil
  output = owner_static_method_output(label)
  File.exists?(output).should be_false

  revision = owner_static_method_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), label
  parsed.tree.should be_nil, label
  parsed.root.should be_nil, label
  parsed.issue.should_not be_nil, label

  native = AdamasV2::NativeSliceCompiler.new(OWNER_STATIC_METHOD_MANIFEST).compile(
    revision,
    output,
    OWNER_STATIC_METHOD_TARGET,
    "debug",
    true
  )
  native.success?.should be_false, label
  diagnostic = native.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax), label
  File.exists?(output).should be_false
  Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
end

private def owner_static_two_owner_source : String
  [
    "class Left",
    "  def self.answer : Int32",
    "    19",
    "  end",
    "end",
    "",
    "class Right",
    "  def self.answer : Int32",
    "    23",
    "  end",
    "end",
    "",
    "Left.answer() + Right.answer()",
    "",
  ].join("\n")
end

describe "owner-static native boundary" do
  it "rejects a real parsed IndexWrite at its exact scalar lowering span" do
    source = <<-CRYSTAL
      class IndexWriteNativeGuard
        def write(items : Array(Int32), value : Int32) : Int32
          items[0] = value
        end
      end
      CRYSTAL
    revision = owner_static_method_revision(source, "index-write-direct-lowering")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    write = tree.nodes.find! { |node| node.kind.call? && node.call_form.try(&.index_write?) == true }

    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [write.ref], write.span)
    lowered.success?.should be_false
    lowered.tree.should be_nil
    diagnostic = lowered.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.range.should be_a(AdamasV2::SourceSpan)
    rejected_span = diagnostic.range.as(AdamasV2::SourceSpan)
    rejected_span.validate_for!(revision)
    rejected_span.start_byte.should eq(write.span.start_byte)
    rejected_span.end_byte.should eq(write.span.end_byte)
  end

  it "keeps numeric receiver calls parsed but unsupported by the scalar native slice" do
    source = <<-CRYSTAL
      class NumericReceiver
        def self.answer : Int32
          2.to_i32
        end
      end

      NumericReceiver.answer()
      CRYSTAL
    owner_static_expect_guard(source, "guard-numeric-receiver-call")
  end

  it "rejects the parsed parameterized block node as UnsupportedSyntax without artifacts" do
    source = <<-CRYSTAL
      class BlockMethod
        def self.answer : Int32
          1.times do |item|
            item
          end
          42
        end
      end
      BlockMethod.answer()
    CRYSTAL
    owner_static_expect_block_unsupported(source, "guard-parameterized-call-block-method")
  end

  it "executes the measured two-owner source as VALUE 42" do
    source = owner_static_two_owner_source
    source.bytesize.should eq(142)
    Digest::SHA256.hexdigest(source).should eq("d8538203974b74826b65d8cc184a1db94e6e3f5054a3dd65d7ce220aefb5c1b3")
    owner_static_assert_native_value(source, "two-owner-value42", "VALUE 42\n")
  end

  it "preserves owner-to-body identity across noncommutative calls" do
    source = <<-CRYSTAL
      class Left
        def self.answer : Int32
          10 + 9
        end
      end

      class Right
        def self.answer : Int32
          3 * 7 + 2
        end
      end

      Left.answer() * 2 + Right.answer()
      CRYSTAL
    owner_static_assert_native_value(source, "noncommutative-owner-body-value61", "VALUE 61\n")
  end

  it "executes renamed owners and renamed methods in reversed source order" do
    source = <<-CRYSTAL
      class South
        def self.combine : Int32
          10
        end
      end

      class North
        def self.merge : Int32
          32
        end
      end

      North.merge() + South.combine()
      CRYSTAL
    owner_static_assert_native_value(source, "renamed-permuted-value42", "VALUE 42\n")
  end

  it "keeps function slot zero distinct from method slot zero in debug and release" do
    source = <<-CRYSTAL
      def answer() : Int32
        9
      end

      class Left
        def self.answer : Int32
          33
        end
      end

      answer() + Left.answer()
      CRYSTAL
    {"debug", "release"}.each do |mode|
      owner_static_assert_native_value(source, "function-and-method-slots-#{mode}", "VALUE 42\n", mode)
    end
  end

  it "uses a local method definition when the name also exists as inherited macro data" do
    source = <<-CRYSTAL
      class FreshGetter
        def self.getter : Int32
          42
        end
      end

      FreshGetter.getter()
      CRYSTAL
    owner_static_assert_native_value(source, "getter-macro-name-value42", "VALUE 42\n")
  end

  it "keeps a third renamed owner and method independent of source order" do
    source = <<-CRYSTAL
      class Cedar
        def self.total : Int32
          17
        end
      end

      class Birch
        def self.fold : Int32
          13
        end
      end

      class Maple
        def self.finish : Int32
          12
        end
      end

      Maple.finish() + Birch.fold() + Cedar.total()
      CRYSTAL
    owner_static_assert_native_value(source, "third-renamed-permuted-value42", "VALUE 42\n")
  end

  it "supports repeated owner calls alongside an admitted top-level local" do
    source = <<-CRYSTAL
      class Repeated
        def self.value : Int32
          17
        end
      end

      offset = 8
      Repeated.value() + offset + Repeated.value()
      CRYSTAL
    owner_static_assert_native_value(source, "repeated-calls-with-local", "VALUE 42\n")
  end

  it "propagates checked overflow from an owner call through top-level arithmetic" do
    source = <<-CRYSTAL
      class Maximum
        def self.value : Int32
          2147483647
        end
      end

      Maximum.value() + 1
      CRYSTAL
    {"debug", "release"}.each do |mode|
      owner_static_assert_native_value(source, "owner-call-overflow-#{mode}", "OVERFLOW\n", mode)
    end
  end

  it "rejects a method added by reopening String without publishing artifacts" do
    source = <<-CRYSTAL
      class String
        def self.answer : Int32
          42
        end
      end

      String.answer()
      CRYSTAL
    owner_static_expect_guard(source, "guard-string-reopen")
  end

  it "rejects a call on the wrong declared owner" do
    owner_static_expect_guard(<<-CRYSTAL, "guard-wrong-owner")
        class Left
          def self.local : Int32
            7
          end
        end
        class Right
          def self.answer : Int32
            23
          end
        end
        Left.answer()
        CRYSTAL
  end

  it "rejects a missing owner method" do
    owner_static_expect_guard(<<-CRYSTAL, "guard-missing-method")
        class Left
          def self.answer : Int32
            19
          end
        end
        Left.absent()
        CRYSTAL
  end

  it "rejects a wrong-arity owner call" do
    owner_static_expect_guard(<<-CRYSTAL, "guard-wrong-arity")
        class Left
          def self.answer : Int32
            19
          end
        end
        Left.answer(1)
        CRYSTAL
  end

  it "does not use a same-named top-level function as an explicit-owner fallback" do
    owner_static_expect_guard(<<-CRYSTAL, "guard-no-global-fallback")
        def answer() : Int32
          42
        end
        class Left
          def self.local : Int32
            7
          end
        end
        Left.answer()
        CRYSTAL
  end

  it "rejects constructor dispatch without publishing artifacts" do
    owner_static_expect_guard(<<-CRYSTAL, "guard-constructor-new-call")
      class Factory
        def self.new : Int32
          7
        end
      end
      Factory.new()
      CRYSTAL
  end

  it "rejects an unused constructor owner before publishing another owner's result" do
    owner_static_expect_guard(<<-CRYSTAL, "guard-unused-constructor-owner")
      class UnusedFactory
        def self.new : Int32
          7
        end
      end

      class Used
        def self.answer : Int32
          42
        end
      end

      Used.answer()
      CRYSTAL
  end

  it "rejects an ordinary function call inside an owner method before publication" do
    owner_static_expect_guard(<<-CRYSTAL, "guard-owner-method-body-call")
      def helper() : Int32
        7
      end

      class CalledBody
        def self.answer : Int32
          helper()
        end
      end

      CalledBody.answer()
      CRYSTAL
  end

  it "rejects an owner-qualified call inside another owner method before publication" do
    owner_static_expect_guard(<<-CRYSTAL, "guard-owner-qualified-method-body-call")
      class Callee
        def self.value : Int32
          19
        end
      end

      class Caller
        def self.answer : Int32
          Callee.value()
        end
      end

      Caller.answer()
      CRYSTAL
  end

  it "executes arithmetic in a receiver-qualified method body" do
    owner_static_assert_native_value(<<-CRYSTAL, "owner-method-body-arithmetic-value42", "VALUE 42\n")
      class ArithmeticBody
        def self.answer : Int32
          19 + 23
        end
      end

      ArithmeticBody.answer()
      CRYSTAL
  end

  it "preserves precedence and left association inside an owner method body" do
    owner_static_assert_native_value(<<-CRYSTAL, "owner-method-body-arithmetic-precedence", "VALUE 9\n")
      class ArithmeticPrecedence
        def self.answer : Int32
          10 - 3 * 2 + (10 - 3 - 2)
        end
      end

      ArithmeticPrecedence.answer()
      CRYSTAL
  end

  it "executes assignment-valued If branches in an owner method" do
    owner_static_assert_native_value(<<-CRYSTAL, "owner-method-body-assignment-rhs-if-value53", "VALUE 53\n")
      class AssignmentRhsIfNativeRuntimeProbe
        def self.answer : Int32
          flag = true
          true_result = if flag
            11
          else
            13
          end

          flag = false
          false_result = if flag
            20
          else
            40
          end

          zero = 0
          zero_result = if zero
            2
          else
            7
          end

          true_result + false_result + zero_result
        end
      end

      AssignmentRhsIfNativeRuntimeProbe.answer()
      CRYSTAL
  end

  it "propagates checked overflow raised inside an owner method body" do
    source = <<-CRYSTAL
      class ArithmeticOverflow
        def self.answer : Int32
          2147483647 + 1
        end
      end

      ArithmeticOverflow.answer()
      CRYSTAL
    {"debug", "release"}.each do |mode|
      owner_static_assert_native_value(source, "owner-method-body-overflow-#{mode}", "OVERFLOW\n", mode)
    end
  end

  it "keeps a nominal kind collision parser-complete and native fail-closed" do
    owner_static_expect_guard(<<-CRYSTAL, "guard-int32-class-collision")
      class Int32
        def self.answer : Int32
          42
        end
      end
      Int32.answer()
      CRYSTAL
  end

  it "keeps an executable class-body assignment effect and rejects the owner call" do
    owner_static_expect_guard(<<-CRYSTAL, "guard-class-body-effect")
      class Effectful
        @@seed = 19
        def self.answer : Int32
          42
        end
      end
      Effectful.answer()
      CRYSTAL
  end

  it "rejects an unused effectful class even when a separate eligible owner is called" do
    owner_static_expect_guard(<<-CRYSTAL, "guard-unused-class-body-effect")
      class UnusedEffect
        @@seed = 19
        def self.answer : Int32
          42
        end
      end

      class Used
        def self.answer : Int32
          23
        end
      end

      Used.answer()
      CRYSTAL
  end
end
