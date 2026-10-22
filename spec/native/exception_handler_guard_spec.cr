require "spec"
require "../../src/adamas_v2"

private def exception_handler_native_refusal(source : String, label : String) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("exception-handler-native-guard", "mem://exception-handler-native/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  issue = parsed.issue.try { |item| "#{item.code}: #{item.message}" }
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), issue

  tree = parsed.tree.not_nil!
  handlers = tree.nodes.select { |node| node.kind.to_s == "ExceptionHandler" }
  handlers.size.should eq(1)
  handler = handlers.first

  lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(tree, [handler.ref], handler.span)
  lowered.success?.should be_false
  lowered.tree.should be_nil
  diagnostic = lowered.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  diagnostic.range.should be_a(AdamasV2::SourceSpan)
  refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
  refused_span.validate_for!(revision)
  refused_span.start_byte.should eq(handler.span.start_byte)
  refused_span.end_byte.should eq(handler.span.end_byte)
end

private def exception_handler_program_native_refusal(source : String, label : String) : Nil
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("exception-handler-native-guard", "mem://exception-handler-native/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  issue = parsed.issue.try { |item| "#{item.code}: #{item.message}" }
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), issue

  tree = parsed.tree.not_nil!
  handlers = tree.nodes.select { |node| node.kind.to_s == "ExceptionHandler" }
  handlers.size.should eq(1)
  handler = handlers.first

  lowered = AdamasV2::ScalarProgramLowerer.new(revision, tree, parse_result: parsed).lower
  lowered.success?.should be_false
  lowered.program.should be_nil
  diagnostic = lowered.diagnostic.not_nil!
  diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  diagnostic.range.should be_a(AdamasV2::SourceSpan)
  refused_span = diagnostic.range.as(AdamasV2::SourceSpan)
  refused_span.validate_for!(revision)
  refused_span.start_byte.should eq(handler.span.start_byte)
  refused_span.end_byte.should eq(handler.span.end_byte)
end

describe "exception handler native lowering guard" do
  it "refuses an explicit begin handler before constructing scalar IR" do
    source = <<-CR
      class ExceptionHandlerNativeExplicit
        def recover
          begin
            work
          rescue exception : Fault
            1
          end
        end
      end
      CR

    exception_handler_native_refusal(source, "explicit")
  end

  it "refuses an implicit typed method-tail handler before constructing scalar IR" do
    source = <<-CR
      def recover() : Int32
        work
      rescue exception : Fault
        1
      end
      CR

    exception_handler_native_refusal(source, "method-tail")
  end

  it "refuses a reachable top-level typed FunctionDef handler in whole-program lowering" do
    source = <<-CR
      def recover() : Int32
        work
      rescue Fault
        1
      end

      recover()
      CR

    exception_handler_program_native_refusal(source, "program-method-tail")
  end
end
