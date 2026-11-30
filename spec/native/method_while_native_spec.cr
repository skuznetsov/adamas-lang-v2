require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private METHOD_WHILE_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private METHOD_WHILE_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def method_while_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("method-while-native", "mem://method-while-native/#{label}", "root"),
    source.to_slice
  )
end

private def method_while_native_output(label : String) : String
  temporary = ENV["TMPDIR"]? || "/private/tmp"
  File.join(temporary, "method-while-native-#{Process.pid}-#{label}")
end

private def method_while_native_assert_value(source : String, label : String, expected : String) : Nil
  output = method_while_native_output(label)
  File.exists?(output).should be_false

  revision = method_while_native_revision(source, label)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

  result = AdamasV2::NativeSliceCompiler.new(METHOD_WHILE_NATIVE_MANIFEST).compile(
    revision,
    output,
    METHOD_WHILE_NATIVE_TARGET,
    "debug",
    true
  )
  result.success?.should be_true, result.diagnostic.try(&.message)
  result.diagnostic.should be_nil
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(result.executable_path.not_nil!, output: stdout, error: stderr)
  status.success?.should be_true
  stdout.to_s.should eq(expected)
  stderr.to_s.should eq("")
ensure
  FileUtils.rm_rf(output) if output && File.exists?(output)
end

describe "method-level while native boundary" do
  it "executes a finite loop with comparison and nested if conditions through an owner method" do
    source = <<-CRYSTAL
      class MethodWhileNativeOwner
        def self.answer : Int32
          i = 0
          total = 0
          while i < 3
            if i == 1
              total = total + 1
            else
              total = total + i
            end
            i = i + 1
          end
          total
        end
      end
      MethodWhileNativeOwner.answer()
      CRYSTAL

    method_while_native_assert_value(source, "comparison-nested-if", "VALUE 3\n")
  end

  it "executes a loop controlled by a mutable local Bool" do
    source = <<-CRYSTAL
      class MethodWhileBoolNativeOwner
        def self.answer : Int32
          i = 0
          keep_going = true
          while keep_going
            i = i + 1
            keep_going = i < 2
          end
          i
        end
      end
      MethodWhileBoolNativeOwner.answer()
      CRYSTAL

    method_while_native_assert_value(source, "mutable-local-bool", "VALUE 2\n")
  end

  it "executes a false-condition loop without changing its method-local value" do
    source = <<-CRYSTAL
      class MethodWhileFalseNativeOwner
        def self.answer : Int32
          value = 7
          while false
            value = 99
          end
          value
        end
      end
      MethodWhileFalseNativeOwner.answer()
      CRYSTAL

    method_while_native_assert_value(source, "false-condition", "VALUE 7\n")
  end

  it "executes nested finite method loops and returns their iteration count" do
    source = <<-CRYSTAL
      class MethodWhileNestedNativeOwner
        def self.answer : Int32
          outer = 0
          inner = 0
          count = 0
          while outer < 2
            inner = 0
            while inner < 3
              count = count + 1
              inner = inner + 1
            end
            outer = outer + 1
          end
          count
        end
      end
      MethodWhileNestedNativeOwner.answer()
      CRYSTAL

    method_while_native_assert_value(source, "nested-finite", "VALUE 6\n")
  end

  it "keeps a method-tail while as NoValue and refuses it at the Int32 native boundary" do
    source = <<-CRYSTAL
      class MethodWhileNoValueTailOwner
        def self.answer : Int32
          while false
            1
          end
        end
      end
      MethodWhileNoValueTailOwner.answer()
      CRYSTAL
    output = method_while_native_output("no-value-tail")
    File.exists?(output).should be_false

    revision = method_while_native_revision(source, "no-value-tail")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "answer" }.not_nil!
    method_body = tree.resolve(method.children.last)
    method_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    method_body.children.size.should eq(1)
    tail = tree.resolve(method_body.children.first)
    tail.kind.should eq(AdamasV2::SyntaxNodeKind::While)

    result = AdamasV2::NativeSliceCompiler.new(METHOD_WHILE_NATIVE_MANIFEST).compile(
      revision,
      output,
      METHOD_WHILE_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_false
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::InvalidType)
    diagnostic.message.should eq("nominal static method body must have Int32 type")
    File.exists?(output).should be_false
    Dir.glob(File.join(File.dirname(output), ".#{File.basename(output)}.adamas-native-#{Process.pid}-*")).should be_empty
  ensure
    FileUtils.rm_rf(output) if output && File.exists?(output)
  end
end
