require "../support/adamas_generic_inference"

private def private_fixture(source : String)
  AdamasInvariantInferenceFixture.new("identity", AdamasInvariantInferenceFixture.parse_invariant(source))
end

private def private_identity(body = "value", calls = "")
  private_fixture("private def identity(value)\n  #{body}\nend\n#{calls}\n")
end

private def match_private(f, i, expected : AdamasV2::ProjectHirTypeKey? = nil)
  f.match(f.sites[i], [] of AdamasV2::ProjectHirArgumentTypeFact, expected)
end

describe "G5 private declaration inference" do
  it "instantiates the same private declaration independently at each use" do
    ["value", "return value"].each do |body|
      f = private_identity(body, "identity(1_i32)\nidentity(true)\nidentity([1_i32])")
      f.sites.size.should eq(3)
      ["Int32", "Bool", "Array(Int32)"].each_with_index do |type, i|
        result = match_private(f, i)
        result.should be_a(AdamasV2::ProjectHirFormalApplicable), "#{body} / #{type}: #{result.class}"
        applied = result.as(AdamasV2::ProjectHirFormalApplicable)
        applied.type_bindings.map(&.argument.to_s).should eq([type])
        applied.result_type.to_s.should eq(type)
      end
    end
  end
end

private def private_proof(f)
  f.index.private_signature(f.candidate.event).as(AdamasV2::ProjectHirPrivateGenericSignature)
end

describe "G5 declaration ownership and negative evidence" do
  it "preserves the declaration without calls, after caller edits and after reordering" do
    declaration = "private def identity(value)\n  value\nend\n"
    variants = ["", "identity(1_i32)\n", "identity([])\n"]
    ["true", "1_i32", "[1_i32]"].each_permutation do |args|
      variants << args.join { |arg| "identity(#{arg})\n" }
    end
    normalized = variants.flat_map { |calls| [declaration + calls, calls + declaration] }.map do |source|
      f = private_fixture(source)
      proof = private_proof(f)
      proof.should be(private_proof(f))
      f.sources.resolve(proof.parameter).name.should eq("value")
      f.sources.resolve(proof.expression).name.should eq("value")
      proof.body.source_ref.should eq(f.candidate.body.not_nil!.source_ref)
      shape = proof.shape
      shape.forall_variables.first.declaration_ref.should eq(f.candidate.event.source_ref)
      f.sites.each_with_index do |site, i|
        arg = f.sources.resolve(site.call_children.first)
        result = match_private(f, i)
        if arg.kind.array_literal?
          result.as(AdamasV2::ProjectHirFormalNotApplicable).reason.literal_annotation_required?.should be_true
        else
          call = result.as(AdamasV2::ProjectHirFormalApplicable)
          call.type_bindings.first.parameter.should eq(shape.forall_variables.first)
          expected = arg.kind.bool_literal? ? "Bool" : arg.kind.number_literal? ? "Int32" : "Array(Int32)"
          call.result_type.to_s.should eq(expected)
        end
      end
      event = f.candidate.event
      {event.name, event.visibility.to_s, f.sources.resolve(proof.parameter).name, proof.class.name,
       shape.forall_variables.map(&.position), shape.parameter_positions, shape.restrictions.map(&.array_depth),
       shape.result_position, shape.result_array_depth, shape.named_bound.try(&.position)}.to_json
    end
    normalized.uniq.should eq([%(["identity","Private","value","AdamasV2::ProjectHirPrivateGenericSignature",[0],[0],[0],0,0,null])])
  end

  it "requires annotations at the declaration even without a caller or with only numeric calls" do
    ["value + value", "value.missing()", "value()", "@value", "value if true", "value = 1_i32\n  value", "1_i32", "identity(value)",
     "if value\n    value\n  else\n    value\n  end", "return value\n  value", "other(value)"].each do |body|
      ["", "identity(1_i32)"].each do |calls|
        f = private_identity(body, calls)
        issue = f.index.private_signature(f.candidate.event).as(AdamasV2::ProjectHirPrivateSignatureIssue)
        issue.declaration.source_ref.should eq(f.candidate.event.source_ref)
        issue.source.source_ref.should eq(f.candidate.body.not_nil!.source_ref)
        issue.message.should contain("explicit type annotations")
        match_private(f, -1).should_not be_a(AdamasV2::ProjectHirFormalApplicable) unless calls.empty?
      end
    end
    ["value, other", "value = 1_i32"].each do |params|
      f = private_fixture("private def identity(#{params})\n  value\nend\n")
      f.index.private_signature(f.candidate.event).should be_a(AdamasV2::ProjectHirPrivateSignatureIssue)
    end
  end

  it "leaves explicit, public, protected, class and Crystal declarations alone" do
    src = "private def identity(value)\n  value\nend\n"
    fixtures = [private_fixture(src.sub("private ", "")), private_fixture(src.sub("private", "protected")),
                private_fixture(src.sub("(value)", "(value : Int32)")), private_fixture("class Thing\n#{src}end\n"),
                AdamasLocalInferenceFixture.new(AdamasLocalInferenceFixture.parse(src), "identity")]
    fixtures.each { |f| f.index.private_signature(f.candidate.event).should be_nil }
  end

  it "rejects foreign events, sites and body handles even over the same parsed source" do
    f = private_identity(calls: "identity(true)")
    foreign = AdamasLocalInferenceFixture.new(f.parsed, "identity")
    f.index.private_signature(foreign.candidate.event).should be_nil
    f.match(foreign.sites.first, [] of AdamasV2::ProjectHirArgumentTypeFact).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
    [nil, foreign.candidate.body, private_proof(f).expression].each do |body|
      template = AdamasV2::ProjectCallableCandidateTemplate.new(f.candidate.event, body)
      result = AdamasV2::ProjectHirTypeUnifier.match_local_formals(f.index, f.sites.first, template, [] of AdamasV2::ProjectHirArgumentTypeFact, f.sources)
      result.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
    end
  end

  it "keeps literal defaults, arity, pending arguments and expected-result checks local to each call" do
    f = private_identity(calls: "identity(1)\nidentity([])\nidentity(1, 2)\nidentity(read())\nidentity(true)")
    uint8 = AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::UInt8)
    match_private(f, 0, uint8).as(AdamasV2::ProjectHirFormalNotApplicable).reason.result_type_mismatch?.should be_true
    match_private(f, 1).as(AdamasV2::ProjectHirFormalNotApplicable).reason.literal_annotation_required?.should be_true
    match_private(f, 2).as(AdamasV2::ProjectHirFormalNotApplicable).reason.arity_mismatch?.should be_true
    match_private(f, 3).should be_a(AdamasV2::ProjectHirFormalPending)
    match_private(f, 4).as(AdamasV2::ProjectHirFormalApplicable).result_type.to_s.should eq("Bool")
  end
end

describe "G5 use-site authority" do
  it "preserves a checked nominal key and keeps the diagnostic formal name out of lookup" do
    f = private_fixture(<<-ADAMAS)
      class T
      end
      private def identity(x)
        x
      end
      def examine(v : T)
        identity(v)
      end
      ADAMAS
    site = f.sites.first
    app = f.match(site, f.facts(site)).as(AdamasV2::ProjectHirFormalApplicable)
    app.result_type.should eq(f.type_of("v"))
    app.type_bindings.first.parameter.should eq(private_proof(f).shape.forall_variables.first)
  end

  it "refuses a forged scalar demand for an authored literal" do
    f = private_identity(calls: "identity(true)\nidentity(1_i32)\nidentity([])")
    f.sites.each_with_index do |site, i|
      demand = i == 1 ? AdamasV2::ProjectCallableScalarType::Bool : AdamasV2::ProjectCallableScalarType::Int32
      AdamasV2::ProjectCallableBatchSession.new(f.index).select(site, [demand]).should_not be_a(AdamasV2::ProjectCallableLookupFound)
    end
  end
end
