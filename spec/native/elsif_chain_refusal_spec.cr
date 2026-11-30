require "spec"
require "file_utils"
require "../../src/adamas_v2"
require "../support/toolchain_manifest"

private ELSIF_CHAIN_NATIVE_MANIFEST = AdamasV2::SpecSupport.toolchain_manifest_path
private ELSIF_CHAIN_NATIVE_TARGET   = "aarch64-apple-darwin25.6.0"

private def elsif_native_revision(source : String, label : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("elsif-native-#{label}", "mem://elsif-native/#{label}", "root"),
    source.to_slice
  )
end

private def elsif_native_source_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def elsif_native_follow_chain(tree : AdamasV2::SyntaxTree, root : AdamasV2::SyntaxNode) : Array(AdamasV2::SyntaxNode)
  result = [root]
  current = root
  loop do
    break unless current.children.size == 3
    following = tree.resolve(current.children[2])
    break unless following.kind.if?
    break unless elsif_native_source_text(tree.revision, following.span).starts_with?("elsif ")
    current_end = current.end_span
    following_end = following.end_span
    break unless current_end && following_end &&
                 current_end.start_byte == following_end.start_byte &&
                 current_end.end_byte == following_end.end_byte
    result << following
    current = following
  end
  result
end

private def elsif_native_output(label : String) : String
  File.join(ENV["TMPDIR"]? || "/private/tmp", "elsif-chain-native-#{Process.pid}-#{label}")
end

describe "elsif chain native boundary" do
  it "refuses an outer chain root before lowering its non-scalar condition or arm" do
    source = <<-CRYSTAL
      class IfChainNativeRefusal
        def self.answer : Int32
          if unsupported_condition()
            unsupported_then()
          elsif terminal_condition()
            unsupported_terminal_then()
          else
            7
          end
        end
      end
      IfChainNativeRefusal.answer()
      CRYSTAL
    revision = elsif_native_revision(source, "outer-chain")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    outer = tree.nodes.find { |node| node.kind.if? && elsif_native_source_text(revision, node.span).starts_with?("if unsupported_condition") }.not_nil!
    arms = elsif_native_follow_chain(tree, outer)
    arms.size.should eq(2)

    result = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [outer.ref], outer.span)
    result.success?.should be_false
    result.tree.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("if/elsif chains are outside the native scalar slice")
    selected_span = diagnostic.range.as(AdamasV2::SourceSpan)
    selected_span.validate_for!(revision)
    selected_span.start_byte.should eq(outer.span.start_byte)
    selected_span.end_byte.should eq(outer.span.end_byte)
  end

  it "refuses a terminal elsif-started If selected alone, even though it has no outgoing chain edge" do
    source = <<-CRYSTAL
      class IfChainNativeTerminalRefusal
        def self.answer : Int32
          if unsupported_condition()
            unsupported_then()
          elsif terminal_condition()
            unsupported_terminal_then()
          else
            7
          end
        end
      end
      IfChainNativeTerminalRefusal.answer()
      CRYSTAL
    revision = elsif_native_revision(source, "terminal-chain-node")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    outer = tree.nodes.find { |node| node.kind.if? && elsif_native_source_text(revision, node.span).starts_with?("if unsupported_condition") }.not_nil!
    arms = elsif_native_follow_chain(tree, outer)
    arms.size.should eq(2)
    terminal = arms.last
    elsif_native_source_text(revision, terminal.span).should start_with("elsif terminal_condition")

    result = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [terminal.ref], terminal.span)
    result.success?.should be_false
    result.tree.should be_nil
    diagnostic = result.diagnostic.not_nil!
    diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    diagnostic.message.should eq("if/elsif chains are outside the native scalar slice")
    selected_span = diagnostic.range.as(AdamasV2::SourceSpan)
    selected_span.validate_for!(revision)
    selected_span.start_byte.should eq(terminal.span.start_byte)
    selected_span.end_byte.should eq(terminal.span.end_byte)
  end

  it "preserves execution of an ordinary scalar If" do
    source = <<-CRYSTAL
      class IfChainNativeControl
        def self.answer : Int32
          if true
            7
          else
            9
          end
        end
      end
      IfChainNativeControl.answer()
      CRYSTAL
    output = elsif_native_output("ordinary-if-control")
    File.exists?(output).should be_false
    revision = elsif_native_revision(source, "ordinary-if-control")
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    result = AdamasV2::NativeSliceCompiler.new(ELSIF_CHAIN_NATIVE_MANIFEST).compile(
      revision,
      output,
      ELSIF_CHAIN_NATIVE_TARGET,
      "debug",
      true
    )
    result.success?.should be_true, result.diagnostic.try(&.message)
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    Process.run(result.executable_path.not_nil!, output: stdout, error: stderr).success?.should be_true
    stdout.to_s.should eq("VALUE 7\n")
    stderr.to_s.should eq("")
  ensure
    FileUtils.rm_rf(output) if output && File.exists?(output)
  end
end
