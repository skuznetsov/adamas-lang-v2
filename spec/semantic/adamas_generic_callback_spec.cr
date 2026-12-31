require "../support/adamas_generic_inference"

private def callback_fixture(arguments : String, signature = "x : type T, fn : T -> type R", body = "fn.call(x)",
                             result = "R", owner = "def examine(flag : Bool, n : Int32)")
  source = "def apply(#{signature}) -> #{result}\n  #{body}\nend\n"
  call = "apply(#{arguments})\n"
  source += owner.empty? ? call : "#{owner}\n  #{call}end\n"
  AdamasInvariantInferenceFixture.new("apply", AdamasInvariantInferenceFixture.parse_invariant(source))
end

private def callback_match(fixture, expected : AdamasV2::ProjectHirTypeKey? = nil)
  fixture.match(fixture.sites.first, [] of AdamasV2::ProjectHirArgumentTypeFact, expected)
end

private def callback_text(fixture, handle)
  span = fixture.sources.resolve(handle).span
  String.new(handle.source_ref.source_revision.bytes[span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32])
end

describe "G4c contextual callbacks" do
  it "takes a computed result from the checked callback after its input arrives" do
    fixture = callback_fixture("1, ->(v : Int32) { flag }")
    result = callback_match(fixture)
    result.should be_a(AdamasV2::ProjectHirFormalApplicable)
    result.as(AdamasV2::ProjectHirFormalApplicable).type_bindings.map(&.argument.to_s).should eq(["Int32", "Bool"])
  end

  it "refuses a callback that allocates inside a no alloc caller" do
    fixture = callback_fixture("1, ->(v : Int32) { [1] }", owner: "def examine(flag : Bool) : Bool no alloc")
    failure = callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.to_s.should eq("CallbackAllocates")
    callback_text(fixture, failure.conflicting_argument.not_nil!).should eq("[1]")
    callback_text(fixture, failure.no_alloc_contract.not_nil!).should eq("no alloc")
  end

  it "asks for an annotation when only the callback can supply its input" do
    fixture = callback_fixture("->(x) { x }", "fn : type T -> T", "fn", "T")
    failure = callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.to_s.should eq("CallbackAnnotationRequired")
    callback_text(fixture, failure.conflicting_argument.not_nil!).should eq("x")
  end
end

describe "G4c dependency and evidence checks" do
  it "waits for missing ordinary facts and replays them in either order" do
    fixture = callback_fixture("n, ->(v) { v > 0 }, flag", "x : type T, fn : T -> type R, other : R")
    site = fixture.sites.first
    facts = [fixture.fact(site, 0, :int32), fixture.fact(site, 2, :bool)]
    facts.each do |fact|
      pending = fixture.match(site, [fact]).as(AdamasV2::ProjectHirFormalPending)
      pending.missing_arguments.map(&.source_ref).should eq((facts - [fact]).map(&.argument.source_ref))
    end
    [facts, facts.reverse].each do |inputs|
      match = fixture.match(site, inputs).as(AdamasV2::ProjectHirFormalApplicable)
      match.type_bindings.map(&.argument.to_s).should eq(["Int32", "Bool"])
      proof = match.callback_evidence.first
      proof.source.should eq(site.call_children[1])
      proof.input_type.to_s.should eq("Int32")
      proof.output_type.to_s.should eq("Bool")
      callback_text(fixture, proof.result).should eq("v > 0")
      callback_text(fixture, proof.invocation).should eq("fn.call(x)")
      match.callback_evidence.clear
      match.callback_evidence.size.should eq(1)
    end
  end

  it "drains a two-callback pipeline in dependency order under both parameter orders" do
    {
      {"1, ->(a) { a > n }, ->(b) { b }", "x : type A, f : A -> type B, g : B -> type C", ["Int32", "Bool", "Bool"]},
      {"->(b) { b }, ->(a) { a > n }, 1", "g : type B -> type C, f : type A -> B, x : A", ["Bool", "Bool", "Int32"]},
    }.each do |args, params, expected|
      fixture = callback_fixture(args, params, "g.call(f.call(x))", "C")
      match = callback_match(fixture).as(AdamasV2::ProjectHirFormalApplicable)
      match.type_bindings.map(&.argument.to_s).should eq(expected)
      match.result_type.to_s.should eq("Bool")
      proofs = match.callback_evidence
      proofs.map(&.input_type.to_s).sort.should eq(["Bool", "Int32"])
      proofs.map(&.output_type.to_s).should eq(["Bool", "Bool"])
      proofs.map { |proof| callback_text(fixture, proof.invocation) }.sort.should eq(["f.call(x)", "g.call(f.call(x))"])
      capture = proofs.flat_map(&.captures).first
      callback_text(fixture, capture.read).should eq("n")
      callback_text(fixture, capture.declaration).should eq("n : Int32")
      capture.type_key.to_s.should eq("Int32")
    end
  end

  it "uses an explicit parameter as an anchor without coercing a typed operand" do
    fixture = callback_fixture("1, ->(v : UInt8) { v }")
    result = callback_match(fixture).as(AdamasV2::ProjectHirFormalApplicable)
    result.type_bindings.map(&.argument.to_s).should eq(["UInt8", "UInt8"])
    failure = callback_match(callback_fixture("300, ->(v : UInt8) { v }")).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.literal_out_of_range?.should be_true
    mismatch = callback_match(callback_fixture("1_i32, ->(v : UInt8) { v }")).as(AdamasV2::ProjectHirFormalNotApplicable)
    mismatch.reason.callback_parameter_mismatch?.should be_true
  end

  it "never uses a bare expected result to type itself or to type an empty body literal" do
    byte = AdamasV2::ProjectHirPrimitiveTypeKey.new(:u_int8)
    expected = AdamasV2::ProjectHirApplicationTypeKey.new(AdamasV2::ProjectHirBuiltinTypeConstructor::Array, byte)
    fixture = callback_fixture("1, ->(v) { 1 }")
    failure = callback_match(fixture, byte).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.result_type_mismatch?.should be_true
    fixture = callback_fixture("1, ->(v) { [] }")
    failure = callback_match(fixture, expected).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.literal_annotation_required?.should be_true
    callback_text(fixture, failure.conflicting_argument.not_nil!).should eq("[]")
    fixture = callback_fixture("->(x) { x }, ->(y) { y }", "f : type A -> type B, g : B -> A", "f", "A")
    failure = callback_match(fixture, byte).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.callback_annotation_required?.should be_true
    callback_text(fixture, failure.conflicting_argument.not_nil!).should eq("x")
  end

  it "keeps an independent callback output stronger than an invariant expected result" do
    byte = AdamasV2::ProjectHirPrimitiveTypeKey.new(:u_int8)
    expected = AdamasV2::ProjectHirApplicationTypeKey.new(AdamasV2::ProjectHirBuiltinTypeConstructor::Array, byte)
    {"1", "300", "1_i32"}.each_with_index do |literal, i|
      fixture = callback_fixture("1, ->(v) { #{literal} }", body: "[fn.call(x)]", result: "Array(R)")
      result = callback_match(fixture, expected)
      case i
      when 0
        result.as(AdamasV2::ProjectHirFormalApplicable).result_type.should eq(expected)
      when 1
        failure = result.as(AdamasV2::ProjectHirFormalNotApplicable)
        failure.reason.literal_out_of_range?.should be_true
        callback_text(fixture, failure.conflicting_argument.not_nil!).should eq("300")
      else
        failure = result.as(AdamasV2::ProjectHirFormalNotApplicable)
        failure.reason.result_type_mismatch?.should be_true
        witness = failure.result_conflict.not_nil!.witness.not_nil!
        callback_text(fixture, witness.argument).should eq("1_i32")
      end
    end
  end

  it "does not default an output before its callback has run" do
    fixture = callback_fixture("1, ->(v) { 1_u8 }, 300", "x : type T, fn : T -> type R, value : R")
    failure = callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.literal_out_of_range?.should be_true
    callback_text(fixture, failure.conflicting_argument.not_nil!).should eq("300")
    fixture = callback_fixture("1, ->(v) { 1_u8 }", "x : type T, fn : T -> T", result: "T")
    failure = callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.repeated_type_variable_mismatch?.should be_true
    callback_text(fixture, failure.explanation.not_nil!.conflict.argument).should eq("1_u8")
  end
end

describe "G4c capture, use and allocation boundaries" do
  it "checks the body and its capture anew for each call under the authored no alloc contract" do
    owner = "def examine(n : Int32) : Int32 no alloc"
    fixture = callback_fixture("1, ->(v) { v + n }", owner: owner)
    result = callback_match(fixture).as(AdamasV2::ProjectHirFormalApplicable)
    proof = result.callback_evidence.first
    callback_text(fixture, proof.no_alloc_contract.not_nil!).should eq("no alloc")
    proof.allocation.should be_nil
    capture = proof.captures.first
    callback_text(fixture, capture.read).should eq("n")
    callback_text(fixture, capture.declaration).should eq("n : Int32")
    proof.captures.clear
    proof.captures.size.should eq(1)
    fixture = callback_fixture("1, ->(n) { n }", owner: owner)
    callback_match(fixture).as(AdamasV2::ProjectHirFormalApplicable).callback_evidence.first.captures.should be_empty
  end

  it "refuses mutable and non-scalar captures at the actual read" do
    {"def examine(n : Array(Int32))", "def examine(n : Int32)\n  n = 2"}.each do |owner|
      fixture = callback_fixture("1, ->(v) { n }", owner: owner)
      failure = callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable)
      failure.reason.callback_capture_unsafe?.should be_true
      callback_text(fixture, failure.conflicting_argument.not_nil!).should eq("n")
    end
  end

  it "checks the exact callee use even when every concrete input has the same type" do
    {"fn", "x", "save(fn)", "fn.call(fn.call(x))", "fn.call(x)\n  fn.call(x)", "fn.call(y)", "fn(x)"}.each do |body|
      fixture = callback_fixture("1, ->(v) { v }, 1", "x : type T, fn : T -> type R, y : type U", body)
      result = callback_match(fixture)
      result.as(AdamasV2::ProjectHirFormalNotApplicable).reason.callback_use_mismatch?.should be_true, body
    end
    fixture = callback_fixture("1, ->(v) { v }", "x : type T, fn : T -> type R", result: "T")
    callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable).reason.callback_use_mismatch?.should be_true
  end

  it "keeps unsupported effects and escaping bodies out of no alloc evidence" do
    {"helper(v)", "->(w : Int32) { v }", "v\n    true"}.each do |expression|
      fixture = callback_fixture("1, ->(v) { #{expression} }", owner: "def examine() : Int32 no alloc")
      result = callback_match(fixture)
      result.as(AdamasV2::ProjectHirFormalApplicabilityUnknown).reason.unsupported_callback_body?.should be_true, expression
    end
  end

  it "identifies the allocation site in a callback and in a surrounding result constructor" do
    {"[v]", "[1]", "[] of Int32"}.each do |expr|
      fixture = callback_fixture("1, ->(v) { #{expr} }")
      result = callback_match(fixture).as(AdamasV2::ProjectHirFormalApplicable)
      result.result_type.to_s.should eq("Array(Int32)")
      callback_text(fixture, result.callback_evidence.first.allocation.not_nil!).should eq(expr)
      fixture = callback_fixture("1, ->(v) { #{expr} }", owner: "def examine() : Int32 no alloc")
      failure = callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable)
      failure.reason.callback_allocates?.should be_true
      callback_text(fixture, failure.conflicting_argument.not_nil!).should eq(expr)
    end
    fixture = callback_fixture("1, ->(v) { v }", body: "[fn.call(x)]", result: "Array(R)", owner: "def examine() : Int32 no alloc")
    failure = callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.callback_allocates?.should be_true
    callback_text(fixture, failure.conflicting_argument.not_nil!).should eq("[fn.call(x)]")
    callback_text(fixture, failure.no_alloc_contract.not_nil!).should eq("no alloc")
  end

  it "refuses stale and supplied callback facts and never treats an untyped Proc as a scalar" do
    fixture = callback_fixture("1, ->(v) { v }")
    site = fixture.sites.first
    foreign = callback_fixture("1, ->(v) { true }")
    [fixture.fact(site, 1, :bool), foreign.fact(foreign.sites.first, 1, :bool)].each do |fact|
      fixture.match(site, [fact]).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
    end
    fixture = callback_fixture("1, ->(v) { true }", "x : type T, fn : T", "x", "T")
    site = fixture.sites.first
    fixture.match(site, [fixture.fact(site, 1, :int32)]).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
  end
end

describe "G4c source and effect isolation" do
  it "checks a root call and limits the number of obligations per candidate" do
    root = callback_fixture("1, ->(v) { v > 0 }", owner: "")
    callback_match(root).as(AdamasV2::ProjectHirFormalApplicable).result_type.to_s.should eq("Bool")
    [32, 33].each do |count|
      args = Array.new(count) { |i| "->(v#{i}) { v#{i} }" }
      params = Array.new(count) { |i| "f#{i} : T -> T" }
      body = count.times.reduce("x") { |input, i| "f#{i}.call(#{input})" }
      fixture = callback_fixture("1, " + args.join(", "), "x : type T, " + params.join(", "), body, "T")
      result = callback_match(fixture)
      if count == 32
        result.as(AdamasV2::ProjectHirFormalApplicable).callback_evidence.size.should eq(count)
      else
        result.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
      end
    end
  end

  it "requires exact input equality for a callback even when an ordinary argument can be a subtype" do
    source = <<-ADAMAS
      abstract class Animal
      end
      class Dog < Animal
      end
      def apply(xs : Array(type T), x : T, fn : T -> type R) -> R
        fn.call(x)
      end
      def examine(xs : Array(Animal), x : Dog)
        apply(xs, x, ->(v : Dog) { v })
        apply(xs, x, ->(v) { v })
      end
      ADAMAS
    fixture = AdamasInvariantInferenceFixture.new("apply", AdamasInvariantInferenceFixture.parse_invariant(source))
    matches = fixture.sites.map do |site|
      facts = ["xs", "x"].map_with_index do |name, i|
        AdamasV2::ProjectHirArgumentTypeFact.new(site.call_children[i], fixture.type_of(name).not_nil!)
      end
      fixture.match(site, facts)
    end
    failure = matches.first.as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.callback_parameter_mismatch?.should be_true
    failure.explanation.not_nil!.reason.should eq(failure.reason)
    matches.last.as(AdamasV2::ProjectHirFormalApplicable).result_type.to_s.should eq("Animal")
  end

  it "rechecks captures and effects on the same declaration with matching substitutions in either order" do
    source = <<-ADAMAS
      def apply(x : type T, fn : T -> type R) -> R
        fn.call(x)
      end
      def clean(n : Int32) : Int32 no alloc
        apply(1, ->(v) { v + n })
      end
      def bad(n : Array(Int32)) : Int32 no alloc
        apply(1, ->(v) { v + n })
      end
      def heap()
        apply(1, ->(v) { [v] })
      end
      def forbidden() : Int32 no alloc
        apply(1, ->(v) { [v] })
      end
      ADAMAS
    fixture = AdamasInvariantInferenceFixture.new("apply", AdamasInvariantInferenceFixture.parse_invariant(source))
    fixture.sites.size.should eq(4)
    [fixture.sites, fixture.sites.reverse].each do |sites|
      sites.each do |site|
        result = fixture.match(site, [] of AdamasV2::ProjectHirArgumentTypeFact)
        case fixture.sites.index(site)
        when 0
          proof = result.as(AdamasV2::ProjectHirFormalApplicable).callback_evidence.first
          proof.no_alloc_contract.should_not be_nil
          proof.captures.size.should eq(1)
        when 1
          result.as(AdamasV2::ProjectHirFormalNotApplicable).reason.callback_capture_unsafe?.should be_true
        when 2
          proof = result.as(AdamasV2::ProjectHirFormalApplicable).callback_evidence.first
          proof.allocation.should_not be_nil
          proof.no_alloc_contract.should be_nil
        when 3
          result.as(AdamasV2::ProjectHirFormalNotApplicable).reason.callback_allocates?.should be_true
        end
      end
    end
  end

  it "does not give a typed call or an unused array argument effect authority" do
    owner = "def examine() : Int32 no alloc"
    fixture = callback_fixture("read(), ->(v) { v }", owner: owner)
    site = fixture.sites.first
    callback_match(fixture).should be_a(AdamasV2::ProjectHirFormalPending)
    fixture.match(site, [fixture.fact(site, 0, :int32)]).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
    fixture = callback_fixture("1, ->(v) { v }, [1]", "x : type T, fn : T -> type R, extra : type E", owner: owner)
    failure = callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.callback_allocates?.should be_true
    callback_text(fixture, failure.conflicting_argument.not_nil!).should eq("[1]")
    callback_text(fixture, failure.no_alloc_contract.not_nil!).should eq("no alloc")
  end

  it "keeps an unresolved or invalid callback separate from a checked scalar" do
    fixture = callback_fixture("1, 2")
    callback_match(fixture).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
    fixture = callback_fixture("1, ->(v : Int32, w : Int32) { v }")
    callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable).reason.arity_mismatch?.should be_true
    fixture = callback_fixture("true, ->(v) { v > 1 }")
    failure = callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.callback_operand_mismatch?.should be_true
    callback_text(fixture, failure.conflicting_argument.not_nil!).should eq("v")
  end
end

describe "G4c contextual regression cases" do
  it "checks the documented scalar comparison under its own caller contract" do
    fixture = callback_fixture("1, ->(v) { v > n }", owner: "def examine(n : Int32) : Bool no alloc")
    proof = callback_match(fixture).as(AdamasV2::ProjectHirFormalApplicable).callback_evidence.first
    proof.input_type.to_s.should eq("Int32")
    proof.output_type.to_s.should eq("Bool")
    callback_text(fixture, proof.no_alloc_contract.not_nil!).should eq("no alloc")
    callback_text(fixture, proof.captures.first.declaration).should eq("n : Int32")
  end

  it "preserves an invariant expected input across a self edge" do
    byte = AdamasV2::ProjectHirPrimitiveTypeKey.new(:u_int8)
    expected = AdamasV2::ProjectHirApplicationTypeKey.new(AdamasV2::ProjectHirBuiltinTypeConstructor::Array, byte)
    signature = "x : type T, fn : T -> T"
    fixture = callback_fixture("1, ->(v) { v }", signature, "[fn.call(x)]", "Array(T)")
    proof = callback_match(fixture, expected).as(AdamasV2::ProjectHirFormalApplicable).callback_evidence.first
    proof.input_type.should eq(byte)
    proof.output_type.should eq(byte)
    fixture = callback_fixture("1, ->(v) { 1_i32 }", signature, "[fn.call(x)]", "Array(T)")
    failure = callback_match(fixture, expected).as(AdamasV2::ProjectHirFormalNotApplicable)
    conflict = failure.result_conflict.not_nil!
    conflict.actual.to_s.should eq("Array(Int32)")
    conflict.expected.should eq(expected)
    callback_text(fixture, conflict.witness.not_nil!.argument).should eq("1_i32")
  end

  it "reports a known array allocation even when its drop effect would also be unknown" do
    fixture = callback_fixture("[1], ->(v) { 1 }", owner: "def examine() : Int32 no alloc")
    failure = callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.callback_allocates?.should be_true
    callback_text(fixture, failure.conflicting_argument.not_nil!).should eq("[1]")
    callback_text(fixture, failure.no_alloc_contract.not_nil!).should eq("no alloc")
  end

  it "does not request an annotation for an already contradictory input or producer" do
    base = callback_fixture("[1_i32, true], ->(v) { v }")
    chain = callback_fixture("1, ->(a) { [1_i32, true] }, ->(b) { b }",
      "x : type A, f : A -> type B, g : B -> type C", "g.call(f.call(x))", "C")
    {base, chain}.each do |fixture|
      failure = callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable)
      failure.reason.literal_type_mismatch?.should be_true
      callback_text(fixture, failure.conflicting_argument.not_nil!).should eq("true")
      failure.literal_target.to_s.should eq("Int32")
    end
  end
end

describe "G4c blocked inputs" do
  it "authenticates ordinary scalar reads under no alloc even when a type fact was supplied" do
    owner = "def examine(n : Int32) : Int32 no alloc"
    {"allocating_helper", "n"}.each do |name|
      fixture = callback_fixture("#{name}, ->(v) { v }", owner: owner)
      site = fixture.sites.first
      {AdamasV2::ProjectHirPrimitiveType::Bool, AdamasV2::ProjectHirPrimitiveType::Int32}.each do |key|
        result = fixture.match(site, [fixture.fact(site, 0, key)])
        if name == "n" && key.int32?
          result.should be_a(AdamasV2::ProjectHirFormalApplicable)
        else
          result.is_a?(AdamasV2::ProjectHirFormalApplicabilityUnknown).should be_true, "#{name} #{key}"
        end
      end
    end
  end

  it "distinguishes missing Array layers from genuinely open elements at a blocked input" do
    {"1", "1_i32", "[]"}.each do |text|
      fixture = callback_fixture("#{text}, ->(v) { v }", "xs : Array(type T), fn : T -> type R", "fn.call(xs)")
      failure = callback_match(fixture).as(AdamasV2::ProjectHirFormalNotApplicable)
      if text == "[]"
        failure.reason.literal_annotation_required?.should be_true
      else
        failure.reason.invariant_constructor_mismatch?.should be_true
      end
      callback_text(fixture, failure.conflicting_argument.not_nil!).should eq(text)
    end
    fixture = callback_fixture("[], ->(v) { v }", "x : type T, fn : T -> T", "[fn.call(x)]", "Array(T)")
    failure = callback_match(fixture, AdamasV2::ProjectHirPrimitiveTypeKey.new(:int32)).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.result_type_mismatch?.should be_true
    conflict = failure.result_conflict.not_nil!
    conflict.actual.should be_nil
    conflict.required_array_depth.should eq(1)
  end

  it "starts a feedback chain from a real default or an invariant expected result, in either order" do
    byte = AdamasV2::ProjectHirPrimitiveTypeKey.new(:u_int8)
    expected = AdamasV2::ProjectHirApplicationTypeKey.new(AdamasV2::ProjectHirBuiltinTypeConstructor::Array, byte)
    {
      {"1, ->(a) { a }, ->(b) { b }", "x : type A, f : A -> type B, g : B -> A"},
      {"->(b) { b }, ->(a) { a }, 1", "g : type B -> type A, f : A -> B, x : A"},
    }.each do |args, signature|
      fixture = callback_fixture(args, signature, "g.call(f.call(x))", "A")
      result = callback_match(fixture).as(AdamasV2::ProjectHirFormalApplicable)
      result.type_bindings.map(&.argument.to_s).should eq(["Int32", "Int32"])
      fixture = callback_fixture(args, signature, "[g.call(f.call(x))]", "Array(A)")
      result = callback_match(fixture, expected).as(AdamasV2::ProjectHirFormalApplicable)
      result.type_bindings.map(&.argument.to_s).should eq(["UInt8", "UInt8"])
    end
  end
end
