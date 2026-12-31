require "../support/adamas_generic_inference"

private def static_array_hir_fixture(source : String)
  parsed = AdamasLocalInferenceFixture.parse(source, AdamasV2::SourceLanguageProfile::ExperimentalAdamas)
  AdamasLocalInferenceFixture.new(parsed, "identity")
end

private def static_array_hir_key(
  fixture : AdamasLocalInferenceFixture,
  parameter_name : String,
) : AdamasV2::ProjectHirTypeKey?
  event = fixture.index.inventory.events.find! { |candidate| candidate.name == "examine" }
  signature_handle = event.signature.not_nil!
  tree = fixture.sources.tree_for(signature_handle.source_ref.unit_key)
  signature = fixture.sources.resolve(signature_handle)
  parameter_ref = signature.children.find! { |ref| tree.resolve(ref).name == parameter_name }
  type_ref = tree.resolve(parameter_ref).children.first
  types = AdamasV2::ProjectHirLocalTypes.for_candidate(fixture.index, fixture.candidate.event)
  types.resolve_root_annotation(fixture.sources.handle(signature_handle.source_ref.unit_key, tree, type_ref))
end

private def static_array_hir_fact(
  fixture : AdamasLocalInferenceFixture,
  site : AdamasV2::ProjectDeclarationCallSite,
  key : AdamasV2::ProjectHirTypeKey,
) : AdamasV2::ProjectHirArgumentTypeFact
  argument = fixture.sources.handle(site.call_children.first.source_ref)
  AdamasV2::ProjectHirArgumentTypeFact.new(argument, key)
end

describe "HIR StaticArray concrete type keys" do
  it "normalizes both source forms and keeps element, length, nesting and constructor identity" do
    fixture = static_array_hir_fixture(<<-ADAMAS)
      class Animal
      end

      struct Box(T)
      end

      private def identity(value)
        value
      end

      def examine(paren : StaticArray(Int32, 3), bracket : Int32[3], bare : StaticArray, other_length : Int32[4],
                  dynamic : Array(Int32), bytes : StaticArray(UInt8, 4), one_int : Int32[1],
                  nested_paren : StaticArray(Box(Animal), 2), nested_bracket : Box(Animal)[2],
                  nested_array : Array(StaticArray(Int32, 3)), truths : StaticArray(Bool, 2),
                  fixed_of_array : StaticArray(Array(Int32), 4), tuple_value : {Int32, Int32})
        identity(paren)
        identity(bracket)
      end
      ADAMAS

    paren = static_array_hir_key(fixture, "paren").not_nil!
    bracket = static_array_hir_key(fixture, "bracket").not_nil!
    static_array_hir_key(fixture, "bare").should be_nil
    other_length = static_array_hir_key(fixture, "other_length").not_nil!
    dynamic = static_array_hir_key(fixture, "dynamic").not_nil!
    bytes = static_array_hir_key(fixture, "bytes").not_nil!
    one_int = static_array_hir_key(fixture, "one_int").not_nil!
    nested_paren = static_array_hir_key(fixture, "nested_paren").not_nil!
    nested_bracket = static_array_hir_key(fixture, "nested_bracket").not_nil!
    nested_array = static_array_hir_key(fixture, "nested_array").not_nil!
    truths = static_array_hir_key(fixture, "truths").not_nil!
    fixed_of_array = static_array_hir_key(fixture, "fixed_of_array").not_nil!
    static_array_hir_key(fixture, "tuple_value").should be_nil

    paren.to_s.should eq("StaticArray(Int32, 3)")
    paren.should eq(bracket)
    paren.hash.should eq(bracket.hash)
    paren.should_not eq(other_length)
    paren.should_not eq(dynamic)
    bytes.should_not eq(one_int)
    nested_paren.should eq(nested_bracket)
    nested_array.to_s.should eq("Array(StaticArray(Int32, 3))")
    truths.to_s.should eq("StaticArray(Bool, 2)")
    fixed_of_array.to_s.should eq("StaticArray(Array(Int32), 4)")

    sites = fixture.sites
    sites.size.should eq(2)
    [paren, bracket].each_with_index do |key, position|
      fact = static_array_hir_fact(fixture, sites[position], key)
      matched = fixture.match(sites[position], [fact]).as(AdamasV2::ProjectHirFormalApplicable)
      matched.type_bindings.first.argument.should eq(key)
      matched.result_type.should eq(key)
    end
  end

  it "keeps static elements invariant, requires ordered arguments and enforces the local depth limit" do
    fixture = static_array_hir_fixture(<<-ADAMAS)
      class Animal
      end

      class Dog < Animal
      end

      private def identity(value)
        value
      end

      def examine(dog : Dog, animal : Animal, dogs : Dog[2], animals : StaticArray(Animal, 2),
                  reversed : StaticArray(4, Int32), wrong : StaticArray(Int32, Int32),
                  limit : Int32#{"[1]" * 8}, deeper : Int32#{"[1]" * 9})
      end
      ADAMAS
    types = AdamasV2::ProjectHirLocalTypes.for_candidate(fixture.index, fixture.candidate.event)
    dog = static_array_hir_key(fixture, "dog").not_nil!
    animal = static_array_hir_key(fixture, "animal").not_nil!
    types.assignable?(dog, animal).should be_true
    dogs = static_array_hir_key(fixture, "dogs").not_nil!
    animals = static_array_hir_key(fixture, "animals").not_nil!
    types.assignable?(dogs, animals).should be_false
    types.assignable?(animals, dogs).should be_false
    AdamasV2::ProjectHirTypeKey.supported?(dogs).should be_false
    static_array_hir_key(fixture, "reversed").should be_nil
    static_array_hir_key(fixture, "wrong").should be_nil
    static_array_hir_key(fixture, "limit").should_not be_nil
    static_array_hir_key(fixture, "deeper").should be_nil
  end

  it "accepts only positive values represented by the exact Int32 literal accessor" do
    fixture = static_array_hir_fixture(<<-ADAMAS)
      private def identity(value)
        value
      end

      def examine(decimal_separator : Int32[1_0], explicit_decimal : StaticArray(Int32, 10_i32),
                  explicit_hex : StaticArray(Int32, 0xA_i32), zero_bracket : Int32[0],
                  zero_generic : StaticArray(Int32, 0), huge_bracket : Int32[2147483648],
                  huge_generic : StaticArray(Int32, 2147483648), i64_bracket : Int32[4_i64],
                  i64_generic : StaticArray(Int32, 4_i64), named_bracket : Int32[Count],
                  named_generic : StaticArray(Int32, Count), large_int32 : Int32[100000],
                  max_int32 : StaticArray(Int32, 2147483647))
      end
      ADAMAS

    static_array_hir_key(fixture, "decimal_separator").not_nil!.to_s.should eq("StaticArray(Int32, 10)")
    static_array_hir_key(fixture, "explicit_decimal").not_nil!.to_s.should eq("StaticArray(Int32, 10)")
    static_array_hir_key(fixture, "explicit_hex").not_nil!.to_s.should eq("StaticArray(Int32, 10)")
    static_array_hir_key(fixture, "large_int32").not_nil!.to_s.should eq("StaticArray(Int32, 100000)")
    static_array_hir_key(fixture, "max_int32").not_nil!.to_s.should eq("StaticArray(Int32, 2147483647)")
    ["zero_bracket", "zero_generic", "huge_bracket", "huge_generic", "i64_bracket", "i64_generic",
     "named_bracket", "named_generic"].each do |name|
      static_array_hir_key(fixture, name).should be_nil, name
    end

    int32 = AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::Int32)
    expect_raises(ArgumentError) { AdamasV2::ProjectHirStaticArrayTypeKey.new(int32, 0) }
    expect_raises(ArgumentError) { AdamasV2::ProjectHirStaticArrayTypeKey.new(int32, -1) }
  end

  it "keeps the constructor fail-closed when StaticArray is shadowed in the captured root" do
    fixture = static_array_hir_fixture(<<-ADAMAS)
      class StaticArray
      end

      private def identity(value)
        value
      end

      def examine(paren : StaticArray(Int32, 3), bracket : Int32[3])
      end
      ADAMAS

    static_array_hir_key(fixture, "paren").should be_nil
    static_array_hir_key(fixture, "bracket").should be_nil
  end

  it "rejects source keys and checked facts owned by another capture" do
    source = <<-ADAMAS
      class Animal
      end

      private def identity(value)
        value
      end

      def examine(value : StaticArray(Animal, 3))
        identity(value)
      end
      ADAMAS
    fixture = static_array_hir_fixture(source)
    foreign = static_array_hir_fixture(source + "\n# changed capture\n")
    local_site = fixture.sites.first
    foreign_site = foreign.sites.first
    foreign_key = static_array_hir_key(foreign, "value").not_nil!
    local_types = AdamasV2::ProjectHirLocalTypes.for_candidate(fixture.index, fixture.candidate.event)

    local_types.valid?(foreign_key).should be_false
    foreign_key_fact = static_array_hir_fact(fixture, local_site, foreign_key)
    fixture.match(local_site, [foreign_key_fact]).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)

    foreign_fact = static_array_hir_fact(foreign, foreign_site, foreign_key)
    fixture.match(local_site, [foreign_fact]).should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
  end
end
