require "spec"
require "../spec_helper"

private class AnnotationGuardResolverSpy < AdamasV2::ScalarCallResolver
  getter calls : Array(String)

  def initialize
    @calls = [] of String
  end

  def resolve(name : String, argument_count : Int32, span : AdamasV2::SourceSpan) : AdamasV2::ScalarResolvedCall
    @calls << name
    raise AdamasV2::ScalarCallResolutionError.new(AdamasV2::NativeDiagnostic.new(
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall,
      "resolver must not observe an expression beneath an unmodeled annotation",
      span
    ))
  end
end

private def annotation_guard_parse(source : String, label : String) : Tuple(AdamasV2::SourceRevision, AdamasV2::SyntaxTree)
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("annotation-native", "mem://annotation-native/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(revision).parse
  detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message} at #{issue.range.inspect}" }
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
  {revision, parsed.tree.not_nil!}
end

describe "annotation native guard" do
  it "refuses a whole Annotation before resolving payload calls or publishing partial IR" do
    source = "@[Meta(payload_call())]\n"
    revision, tree = annotation_guard_parse(source, "annotation-payload")
    annotation_node = tree.nodes.find(&.kind.annotation?).not_nil!

    admission = AdamasV2::ProjectNativeMacroCallAdmission.for_revision(
      AdamasV2::PinnedCrystalProfileLock::TARGET
    )
    admission.refusal_for_revision_effects(revision, tree).should_not be_nil

    resolver = AnnotationGuardResolverSpy.new
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [annotation_node.ref],
      annotation_node.span,
      call_resolver: resolver
    )
    lowered.success?.should be_false
    lowered.tree.should be_nil
    lowered.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    resolver.calls.should be_empty
  end

  it "refuses a whole AnnotationDef before publishing partial IR" do
    source = "annotation Hidden::Marker\nend\n"
    revision, tree = annotation_guard_parse(source, "annotation-definition")
    annotation_def = tree.nodes.find(&.kind.annotation_def?).not_nil!

    admission = AdamasV2::ProjectNativeMacroCallAdmission.for_revision(
      AdamasV2::PinnedCrystalProfileLock::TARGET
    )
    admission.refusal_for_revision_effects(revision, tree).should_not be_nil

    resolver = AnnotationGuardResolverSpy.new
    lowered = AdamasV2::ScalarLowerer.new(revision).lower_roots(
      tree,
      [annotation_def.ref],
      annotation_def.span,
      call_resolver: resolver
    )
    lowered.success?.should be_false
    lowered.tree.should be_nil
    lowered.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    resolver.calls.should be_empty
  end
end
