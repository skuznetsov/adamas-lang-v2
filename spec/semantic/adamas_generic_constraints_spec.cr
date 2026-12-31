require "../support/adamas_generic_inference"

private def contextual_fixture(calls : String, header = "same(a : type T, b : T) -> T")
  source = "def #{header}; a; end\n#{calls}\n"
  AdamasInvariantInferenceFixture.new(header.split('(').first, AdamasInvariantInferenceFixture.parse_invariant(source))
end

private def contextual_match(fixture, site, expected : AdamasV2::ProjectHirTypeKey? = nil)
  fixture.match(site, [] of AdamasV2::ProjectHirArgumentTypeFact, expected)
end

describe "G4b contextual literal inference" do
  it "synthesizes independent evidence before defaulting in both argument orders" do
    {
      "1_i32"   => "Int32",
      "1_u8"    => "UInt8",
      "[1_i32]" => "Array(Int32)",
      "[1]"     => "Array(Int32)",
      "[true]"  => "Array(Bool)",
    }.each do |literal, expected|
      dependent = literal.starts_with?("[") ? "[]" : "2"
      fixture = contextual_fixture("same(#{literal}, #{dependent})\nsame(#{dependent}, #{literal})")
      fixture.sites.size.should eq(2)
      fixture.sites.each do |site|
        result = contextual_match(fixture, site)
        result.should be_a(AdamasV2::ProjectHirFormalApplicable), "#{literal}: #{result.class}"
        result.as(AdamasV2::ProjectHirFormalApplicable).type_bindings.first.argument.to_s.should eq(expected)
      end
    end
  end

  it "does not guess the element type of an unconstrained empty literal" do
    fixture = contextual_fixture("same([], [])")
    site = fixture.sites.first
    failure = contextual_match(fixture, site).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.to_s.should eq("LiteralAnnotationRequired")
    failure.conflicting_argument.should eq(site.call_children.first)
  end
end

private def contextual_array(kind : AdamasV2::ProjectHirPrimitiveType)
  AdamasV2::ProjectHirApplicationTypeKey.new(
    AdamasV2::ProjectHirBuiltinTypeConstructor::Array, AdamasV2::ProjectHirPrimitiveTypeKey.new(kind)
  )
end

private def contextual_spelling(fixture, handle)
  span = fixture.sources.resolve(handle).span
  String.new(handle.source_ref.source_revision.bytes[span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32])
end

describe "G4b candidate-local checks" do
  it "checks heterogeneous array children after an independent invariant witness in either order" do
    fixture = contextual_fixture(<<-ADAMAS, "same(a : Array(type T), b : Array(T)) -> Array(T)")
      same([1_i32, 1_u8], [1_u8])
      same([1_u8, 1_i32], [1_i32])
      same([1, [2]], [[2]])
      same([[2], 1], [[2]])
      same([[2]], [1, [2]])
      same([[2]], [[2], 1])
    ADAMAS

    expected = [
      {"1_i32", "UInt8"},
      {"1_u8", "Int32"},
      {"1", "Array(Int32)"},
      {"1", "Array(Int32)"},
      {"1", "Array(Int32)"},
      {"1", "Array(Int32)"},
    ]
    fixture.sites.each_with_index do |site, i|
      failure = contextual_match(fixture, site).as(AdamasV2::ProjectHirFormalNotApplicable)
      failure.reason.literal_type_mismatch?.should be_true
      contextual_spelling(fixture, failure.conflicting_argument.not_nil!).should eq(expected[i][0])
      failure.literal_target.not_nil!.to_s.should eq(expected[i][1])
    end
  end

  it "reports depth mismatches as literal type mismatches after the valid witness settles" do
    fixture = contextual_fixture(
      "f(1, [2])\nf([2], 1)",
      "f(a : Array(type T), b : Array(T)) -> Array(T)"
    )
    fixture.sites.each do |site|
      failure = contextual_match(fixture, site).as(AdamasV2::ProjectHirFormalNotApplicable)
      failure.reason.literal_type_mismatch?.should be_true
      contextual_spelling(fixture, failure.conflicting_argument.not_nil!).should eq("1")
      failure.literal_target.not_nil!.to_s.should eq("Array(Int32)")
    end
  end

  it "retains explicit array anchors and checks heterogeneous literals without binding from a child" do
    fixture = contextual_fixture("same([1_i32, true], [])")
    failure = contextual_match(fixture, fixture.sites.first).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.reason.literal_type_mismatch?.should be_true
    contextual_spelling(fixture, failure.conflicting_argument.not_nil!).should eq("true")

    annotated = contextual_fixture(
      "same([1_i32] of UInt8, [1_u8])",
      "same(a : Array(type T), b : Array(T)) -> Array(T)"
    )
    annotation_failure = contextual_match(annotated, annotated.sites.first).as(AdamasV2::ProjectHirFormalNotApplicable)
    annotation_failure.reason.literal_type_mismatch?.should be_true
    contextual_spelling(annotated, annotation_failure.conflicting_argument.not_nil!).should eq("1_i32")
    annotation_failure.literal_target.not_nil!.to_s.should eq("UInt8")
  end

  it "keeps contextual defaults for a mixed explicit array and nested empty array" do
    fixture = contextual_fixture("same([1, 1_u8], [1_u8])\nsame([[], [1]], [[1]])")
    fixture.sites.each_with_index do |site, i|
      result = contextual_match(fixture, site).as(AdamasV2::ProjectHirFormalApplicable)
      result.result_type.to_s.should eq(i.zero? ? "Array(UInt8)" : "Array(Array(Int32))")
    end
  end

  it "checks integer ranges and uses the same source operand under reversal" do
    {"255", "0", "0xff", "256", "300", "-1"}.each_with_index do |number, i|
      fixture = contextual_fixture("same(#{number}, 1_u8)\nsame(1_u8, #{number})")
      fixture.sites.each_with_index do |site, position|
        outcome = contextual_match(fixture, site)
        if i < 3
          result = outcome.as(AdamasV2::ProjectHirFormalApplicable)
          result.result_type.to_s.should eq("UInt8")
          result.literal_evidence.count(&.contextual).should eq(1)
          contextual = result.literal_evidence.find!(&.contextual)
          contextual.literal.should eq(site.call_children[position])
          contextual.type_key.should eq(result.result_type)
          result.literal_evidence.clear
          result.literal_evidence.size.should eq(2)
        else
          failure = outcome.as(AdamasV2::ProjectHirFormalNotApplicable)
          failure.reason.literal_out_of_range?.should be_true
          failure.conflicting_argument.should eq(site.call_children[position])
          failure.literal_target.to_s.should eq("UInt8")
        end
      end
    end
  end

  it "keeps independent widths rigid and rejects integers against Boolean targets" do
    fixture = contextual_fixture("same(1_i32, 1_u8)\nsame(1_u8, 1_i32)\nsame(1, false)\nsame(true, 1)\nsame(2147483648, 0)")
    fixture.sites.each_with_index do |site, i|
      failure = contextual_match(fixture, site).as(AdamasV2::ProjectHirFormalNotApplicable)
      case i
      when 0, 1
        failure.reason.repeated_type_variable_mismatch?.should be_true
        failure.explanation.not_nil!.binding.argument.should eq(site.call_children.first)
      when 2, 3
        failure.reason.literal_type_mismatch?.should be_true
        failure.conflicting_argument.should eq(site.call_children[i - 2])
      else
        failure.reason.literal_out_of_range?.should be_true
        failure.literal_target.to_s.should eq("Int32")
      end
    end
  end

  it "defers defaults through nested literals and points at the failing element" do
    fixture = contextual_fixture(<<-ADAMAS)
      same([[]], [[1_i32]])
      same([[1_u8]], [[255]])
      same([1], [] of UInt8)
      same([] of UInt8, [300])
      same([], [300] of UInt8)
      same([1_i32, true], [])
      same([[]], [])
      ADAMAS
    expected = ["Array(Array(Int32))", "Array(Array(UInt8))", "Array(UInt8)"]
    fixture.sites.each_with_index do |site, i|
      outcome = contextual_match(fixture, site)
      if i < 3
        result = outcome.as(AdamasV2::ProjectHirFormalApplicable)
        result.result_type.to_s.should eq(expected[i])
        again = contextual_match(fixture, site).as(AdamasV2::ProjectHirFormalApplicable)
        again.literal_evidence.map { |e| {e.literal.source_ref, e.type_key, e.contextual} }.should eq(
          result.literal_evidence.map { |e| {e.literal.source_ref, e.type_key, e.contextual} }
        )
      else
        failure = outcome.as(AdamasV2::ProjectHirFormalNotApplicable)
        failure.reason.to_s.should eq(["LiteralOutOfRange", "LiteralOutOfRange", "LiteralTypeMismatch", "LiteralAnnotationRequired"][i - 3])
        contextual_spelling(fixture, failure.conflicting_argument.not_nil!).should eq(["300", "300", "true", "[]"][i - 3])
      end
    end
  end

  it "fills only unresolved invariant result positions and never changes an input witness" do
    bytes = contextual_array(:u_int8)
    {"push(xs : Array of type T, x : T) -> Array(T)", "put(x : type T, xs : Array(T)) -> Array(T)"}.each_with_index do |header, i|
      calls = ["1", "300", "1_i32"].map { |x| i.zero? ? "push([], #{x})" : "put(#{x}, [])" }
      fixture = contextual_fixture(calls.join("\n"), header)
      weak, large, explicit = fixture.sites
      contextual_match(fixture, weak).as(AdamasV2::ProjectHirFormalApplicable).result_type.to_s.should eq("Array(Int32)")
      contextual_match(fixture, weak, bytes).as(AdamasV2::ProjectHirFormalApplicable).result_type.should eq(bytes)
      failure = contextual_match(fixture, large, bytes).as(AdamasV2::ProjectHirFormalNotApplicable)
      failure.reason.literal_out_of_range?.should be_true
      failure.conflicting_argument.should eq(large.call_children[1 - i])
      refused = contextual_match(fixture, explicit, bytes).as(AdamasV2::ProjectHirFormalNotApplicable)
      refused.reason.result_type_mismatch?.should be_true
      conflict = refused.result_conflict.not_nil!
      conflict.actual.to_s.should eq("Array(Int32)")
      conflict.expected.should eq(bytes)
      conflict.witness.not_nil!.argument.should eq(explicit.call_children[1 - i])
    end
  end

  it "does not turn a bare result, a different binder or a previous candidate into evidence" do
    bytes = contextual_array(:u_int8)
    fixture = contextual_fixture("same([], [])\nsame(1, 2)")
    contextual_match(fixture, fixture.sites.first, bytes).as(AdamasV2::ProjectHirFormalNotApplicable).reason.literal_annotation_required?.should be_true
    failure = contextual_match(fixture, fixture.sites.last, bytes.argument).as(AdamasV2::ProjectHirFormalNotApplicable)
    failure.result_conflict.not_nil!.actual.to_s.should eq("Int32")
    failure.result_conflict.not_nil!.witness.should be_nil
    pair = contextual_fixture("pair([], [])\npair([1_i32], [1_u8])", "pair(a : Array(type T), b : Array(T)) -> Array(T)")
    site = pair.sites.first
    {bytes, contextual_array(:int32)}.each do |expected|
      result = contextual_match(pair, site, expected).as(AdamasV2::ProjectHirFormalApplicable)
      result.result_type.should eq(expected)
      result.literal_evidence.map(&.type_key).should eq([expected, expected])
    end
    contextual_match(pair, site).as(AdamasV2::ProjectHirFormalNotApplicable).reason.literal_annotation_required?.should be_true
    contextual_match(pair, pair.sites.last, bytes).as(AdamasV2::ProjectHirFormalNotApplicable).reason.invariant_type_argument_mismatch?.should be_true
    separate = contextual_fixture("pick([], [])", "pick(a : Array(type T), b : Array(type U)) -> Array(T)")
    rejected = contextual_match(separate, separate.sites.first, bytes).as(AdamasV2::ProjectHirFormalNotApplicable)
    rejected.conflicting_argument.should eq(separate.sites.first.call_children.last)
  end

  it "keeps unfinished expressions pending and rejects stale, duplicate or fabricated evidence" do
    fixture = contextual_fixture("same([], read())\nsame(read(), [])")
    bytes = contextual_array(:u_int8)
    fixture.sites.each_with_index do |site, i|
      read = site.call_children[1 - i]
      empty = site.call_children[i]
      pending = contextual_match(fixture, site, bytes).as(AdamasV2::ProjectHirFormalPending)
      pending.missing_arguments.should eq([read])
      fact = AdamasV2::ProjectHirArgumentTypeFact.new(read, bytes)
      result = fixture.match(site, [fact]).as(AdamasV2::ProjectHirFormalApplicable)
      result.result_type.should eq(bytes)
      foreign = fixture.sites[1 - i].call_children[i]
      {[fact, fact], [AdamasV2::ProjectHirArgumentTypeFact.new(foreign, bytes)],
       [AdamasV2::ProjectHirArgumentTypeFact.new(empty, bytes)]}.each do |bad|
        fixture.match(site, bad).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
      end
    end
  end

  it "requires a closed source environment for literal applications" do
    {"class Array; end", "class UInt8; end", "alias Array = Box", "class C\n  include Mix\nend", "mystery()"}.each do |barrier|
      fixture = contextual_fixture("#{barrier}\nsame([], [1_u8])")
      contextual_match(fixture, fixture.sites.first).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown), barrier
    end
  end
end

describe "G4b nominal and delayed witnesses" do
  it "does not widen a bare pair from the expected array and waits for a late invariant" do
    source = <<-ADAMAS
      abstract class Animal; end
      class Dog < Animal; end
      class Cat < Animal; end
      def pack(xs : Array(type T), a : T, b : T) -> Array(T); xs; end
      def examine(animals : Array(Animal), dog : Dog, cat : Cat)
        pack([], dog, cat)
        pack([], dog, dog)
        pack(animals, dog, cat)
      end
      ADAMAS
    fixture = AdamasInvariantInferenceFixture.new("pack", AdamasInvariantInferenceFixture.parse_invariant(source))
    animals = fixture.type_of("animals").not_nil!
    mixed, dogs, complete = fixture.sites
    {mixed, dogs, complete}.each do |site|
      facts = site.call_children[1..].map do |child|
        type = fixture.type_of(fixture.sources.resolve(child).name.not_nil!).not_nil!
        AdamasV2::ProjectHirArgumentTypeFact.new(child, type)
      end
      {facts, facts.reverse}.each do |ordered|
        fixture.match(site, [ordered.first], animals).should be_a(AdamasV2::ProjectHirFormalPending)
        outcome = fixture.match(site, ordered, animals)
        if site.same?(mixed)
          failure = outcome.as(AdamasV2::ProjectHirFormalNotApplicable)
          failure.reason.repeated_type_variable_mismatch?.should be_true
          failure.explanation.not_nil!.binding.argument.should eq(site.call_children[1])
          failure.conflicting_argument.should eq(site.call_children[2])
        elsif site.same?(dogs)
          conflict = outcome.as(AdamasV2::ProjectHirFormalNotApplicable).result_conflict.not_nil!
          conflict.actual.to_s.should eq("Array(Dog)")
          conflict.witness.not_nil!.argument.should eq(site.call_children[1])
        else
          outcome.as(AdamasV2::ProjectHirFormalPending).missing_arguments.should eq([site.call_children.first])
          late = AdamasV2::ProjectHirArgumentTypeFact.new(site.call_children.first, animals)
          fixture.match(site, ordered + [late], animals).as(AdamasV2::ProjectHirFormalApplicable).result_type.should eq(animals)
        end
      end
    end
  end
end

describe "G4b authority and bounds" do
  it "prevents incomplete coverage from silently accepting fabricated scalar defaults" do
    fixture = contextual_fixture("mystery()\nsame(1, 2)\nsame(1_i32, 2_i32)")
    fixture.sites.each do |site|
      contextual_match(fixture, site).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
      wrong = [0, 1].map { |i| fixture.fact(site, i, AdamasV2::ProjectHirPrimitiveType::Bool) }
      fixture.match(site, wrong).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
    end
  end

  it "requires every nested result constructor and respects the depth limit" do
    fixture = contextual_fixture("pick([], [])", "pick(a : Array(type T), b : Array(T)) -> Array(Array(T))")
    site = fixture.sites.first
    bytes = contextual_array(:u_int8)
    nested = AdamasV2::ProjectHirApplicationTypeKey.new(AdamasV2::ProjectHirBuiltinTypeConstructor::Array, bytes)
    result = contextual_match(fixture, site, nested).as(AdamasV2::ProjectHirFormalApplicable)
    result.result_type.should eq(nested)
    result.type_bindings.first.argument.should eq(bytes.argument)
    result.literal_evidence.map(&.type_key).should eq([bytes, bytes])
    contextual_match(fixture, site, bytes).as(AdamasV2::ProjectHirFormalNotApplicable).reason.result_type_mismatch?.should be_true
    limit = AdamasV2::ProjectHirLocalTypes::MAX_TYPE_DEPTH
    {limit, limit + 1}.each do |depth|
      literal = "[" * depth + "1" + "]" * depth
      deep = contextual_fixture("same([], #{literal})")
      match = contextual_match(deep, deep.sites.first)
      if depth == limit
        match.should be_a(AdamasV2::ProjectHirFormalApplicable)
      else
        match.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
      end
    end
  end

  it "delays range checks until a nonliteral's kind is known" do
    fixture = contextual_fixture("same(300, load())\nsame(load(), 300)")
    fixture.sites.each_with_index do |site, i|
      contextual_match(fixture, site).as(AdamasV2::ProjectHirFormalPending).missing_arguments.should eq([site.call_children[1 - i]])
      {AdamasV2::ProjectHirPrimitiveType::Bool, AdamasV2::ProjectHirPrimitiveType::UInt8}.each do |kind|
        result = fixture.match(site, [fixture.fact(site, 1 - i, kind)]).as(AdamasV2::ProjectHirFormalNotApplicable)
        result.reason.to_s.should eq(kind.bool? ? "LiteralTypeMismatch" : "LiteralOutOfRange")
        result.conflicting_argument.should eq(site.call_children[i])
      end
      int = fixture.fact(site, 1 - i, AdamasV2::ProjectHirPrimitiveType::Int32)
      fixture.match(site, [int]).as(AdamasV2::ProjectHirFormalApplicable).result_type.to_s.should eq("Int32")
      fabricated = fixture.fact(site, i, AdamasV2::ProjectHirPrimitiveType::Int32)
      fixture.match(site, [fabricated, int]).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
    end
  end

  it "checks default overflow before narrowing and keeps unsupported suffixes out of inference" do
    {"3_000_000_000", "-2147483649", "0x80000000", "0xffffffffffffffff"}.each do |number|
      fixture = contextual_fixture("same(1, #{number})\nsame(#{number}, 1)")
      fixture.sites.each_with_index do |site, i|
        error = contextual_match(fixture, site).as(AdamasV2::ProjectHirFormalNotApplicable)
        error.reason.literal_out_of_range?.should be_true
        error.conflicting_argument.should eq(site.call_children[1 - i])
        error.literal_target.to_s.should eq("Int32")
      end
    end
    {"1_i64", "1_u64", "1_u32", "1.0"}.each do |number|
      fixture = contextual_fixture("same(1, #{number})")
      contextual_match(fixture, fixture.sites.first).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown), number
    end
  end

  it "does not transfer candidate coverage, local UInt8 or a foreign fact to a scalar instance" do
    fixture = contextual_fixture("same([], load())")
    foreign = contextual_fixture("same([], load())")
    bytes = contextual_array(:u_int8)
    AdamasV2::ProjectHirLocalTypes.new(fixture.sources).valid?(bytes).should be_false
    fact = AdamasV2::ProjectHirArgumentTypeFact.new(foreign.sites.first.call_children.last, bytes)
    fixture.match(fixture.sites.first, [fact]).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
    AdamasV2::ProjectHirTypeKey.supported?(bytes.argument).should be_false
    raw = [bytes.argument, bytes.argument] of AdamasV2::ProjectHirTypeKey
    AdamasV2::ProjectHirTypeUnifier.match_formals(
      fixture.index, fixture.sites.first, fixture.candidate, raw, fixture.sources
    ).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
  end
end

describe "G4b order independence" do
  it "agrees with the admissible target sets for all 400 ordered pairs" do
    # Model the small domain by sets, independently of the constraint solver.
    # A fixed operand wins over every default. An empty array has no default.
    i, u, b = "Int32", "UInt8", "Bool"
    ai, au, ab = "Array(Int32)", "Array(UInt8)", "Array(Bool)"
    aai, aau = "Array(Array(Int32))", "Array(Array(UInt8))"
    weak = {
      "1" => {i, [i, u]}, "255" => {i, [i, u]}, "256" => {i, [i]}, "-1" => {i, [i]},
      "2147483648" => {i, [] of String}, "[]" => {nil, [ai, au, ab, aai, aau]},
      "[1]" => {ai, [ai, au]}, "[256]" => {ai, [ai]}, "[[]]" => {nil, [aai, aau]},
      "[[255]]" => {aai, [aai, aau]}, "[[],[1]]" => {aai, [aai, aau]},
    }
    fixed = {"1_i32" => i, "1_u8" => u, "true" => b, "[1_i32]" => ai, "[] of UInt8" => au,
             "[true]" => ab, "[[0_i32]]" => aai, "[[0_u8]]" => aau, "[1, 0_u8]" => au}
    literals = weak.keys + fixed.keys
    literals.size.should eq(20)
    literals.each do |left|
      fixture = contextual_fixture(literals.map { |right| "same(#{left}, #{right})" }.join("\n"))
      fixture.sites.size.should eq(literals.size)
      fixture.sites.zip(literals).each do |site, right|
        pair = {left, right}
        candidates = pair.compact_map { |lit| fixed[lit]? }
        candidates = pair.compact_map { |lit| weak[lit][0] } if candidates.empty?
        domains = pair.map { |lit| weak[lit]?.try(&.[1]) || [fixed[lit]] }
        expected = candidates.find { |target| domains.all?(&.includes?(target)) }
        result = contextual_match(fixture, site)
        if expected
          result.as(AdamasV2::ProjectHirFormalApplicable).result_type.to_s.should eq(expected), "#{left}, #{right}"
        else
          result.should be_a(AdamasV2::ProjectHirFormalNotApplicable), "#{left}, #{right}"
        end
      end
    end
  end
end

describe "G4b unresolved literal diagnostics" do
  it "distinguishes a missing invariant result wrapper from an unsolved element" do
    fixture = contextual_fixture("box(1)", "box(a : type T) -> Array(T)")
    expected = AdamasV2::ProjectHirPrimitiveTypeKey.new(:int32)
    refused = contextual_match(fixture, fixture.sites.first, expected).as(AdamasV2::ProjectHirFormalNotApplicable)
    refused.reason.result_type_mismatch?.should be_true
    conflict = refused.result_conflict.not_nil!
    conflict.expected.should eq(expected)
    conflict.actual.should be_nil
    conflict.witness.should be_nil
    conflict.required_array_depth.should eq(1)
  end

  it "never mistakes a heterogeneous nested array for an empty literal needing context" do
    fixture = contextual_fixture("same([1, [2]], [])\nsame([], [[2], 1])\nsame([[]], [[1_i32, true]])")
    fixture.sites.each do |site|
      failure = contextual_match(fixture, site).as(AdamasV2::ProjectHirFormalNotApplicable)
      failure.reason.literal_type_mismatch?.should be_true
      failure.literal_target.should_not be_nil
    end
  end
end
