require "../spec_helper"

private COMPOSITIONAL_TYPE_GRAMMAR      = "Envelope(path: String?, payload: Array((Int32 | Symbol)))?"
private COMPOSITIONAL_TYPE_GRAMMAR_BASE = "Envelope(path: String?, payload: Array((Int32 | Symbol)))"

private def compositional_type_grammar_parse(
  source : String,
  label : String,
  budget : AdamasV2::ParseBudget = AdamasV2::ParseBudget.new,
) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "compositional-type-grammar",
      "mem://compositional-type-grammar/#{label}",
      "root"
    ),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision, budget).parse}
end

private def compositional_type_grammar_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def compositional_type_grammar_expect_complete(
  source : String,
  label : String,
) : {AdamasV2::SourceRevision, AdamasV2::SyntaxTree}
  revision, result = compositional_type_grammar_parse(source, label)
  issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{issue}"
  result.issue.should be_nil
  tree = result.tree.not_nil!
  tree.nodes.each { |node| node.span.validate_for!(revision) }
  {revision, tree}
end

describe "context-independent recursive type grammar" do
  it "admits an underscore as a method restriction type atom" do
    source = "def string(value : _) : Nil\nend\n"
    revision, tree = compositional_type_grammar_expect_complete(source, "wildcard-method-type-atom")
    function = tree.resolve(tree.root)
    function.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
    signature = tree.resolve(function.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)

    parameter = tree.resolve(signature.children.first)
    parameter.kind.should eq(AdamasV2::SyntaxNodeKind::Parameter)
    parameter.children.size.should eq(1)
    restriction = tree.resolve(parameter.children.first)
    restriction.kind.should eq(AdamasV2::SyntaxNodeKind::WildcardType)
    compositional_type_grammar_text(revision, restriction.span).should eq("_")
    restriction.span.start_byte.should eq(source.index("_").not_nil!.to_i64)
    restriction.span.end_byte.should eq(restriction.span.start_byte + 1_i64)

    result_type = tree.resolve(signature.children.last)
    result_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    compositional_type_grammar_text(revision, result_type.span).should eq("Nil")
  end

  it "composes wildcard atoms through recursive aliases and FFI slots" do
    source = "alias Deep = Array(Array(_))\n" +
             "alias Shapes = {(_ | Int32), _?, _*}\n" +
             "alias Transform = _ -> _\n" +
             "lib WildcardTypes\n  fun inspect(value : _) : _\nend\n"
    revision, tree = compositional_type_grammar_expect_complete(source, "wildcard-recursive-composition")
    wildcards = tree.nodes.select(&.kind.wildcard_type?)
    wildcards.size.should eq(8)

    wildcards.each do |wildcard|
      wildcard.span.end_byte.should eq(wildcard.span.start_byte + 1_i64)
      compositional_type_grammar_text(revision, wildcard.span).should eq("_")
    end

    shapes_alias = tree.nodes.find do |node|
      node.kind.to_s == "TypeAlias" && compositional_type_grammar_text(revision, node.span).starts_with?("alias Shapes =")
    end.not_nil!
    shapes = tree.resolve(shapes_alias.children.last)
    shapes.kind.should eq(AdamasV2::SyntaxNodeKind::TupleType)
    shapes.children.size.should eq(3)

    grouped_union = tree.resolve(shapes.children[0])
    grouped_union.kind.should eq(AdamasV2::SyntaxNodeKind::GroupedType)
    tree.resolve(grouped_union.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)

    nullable = tree.resolve(shapes.children[1])
    nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.resolve(nullable.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::WildcardType)

    pointer = tree.resolve(shapes.children[2])
    pointer.kind.should eq(AdamasV2::SyntaxNodeKind::PointerType)
    tree.resolve(pointer.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::WildcardType)
  end

  it "composes Path, named GenericType, NilableType, GroupedType, and UnionType across declaration owners" do
    cases = [
      {
        "free-function-parameter-and-result",
        "def compose(value : #{COMPOSITIONAL_TYPE_GRAMMAR}) : #{COMPOSITIONAL_TYPE_GRAMMAR}\n  value\nend\n",
        2,
      },
      {
        "nominal-method-parameter-and-result",
        "class RecursiveOwner\n  def compose(value : #{COMPOSITIONAL_TYPE_GRAMMAR}) : #{COMPOSITIONAL_TYPE_GRAMMAR}\n    value\n  end\nend\n",
        2,
      },
      {
        "module-type-alias",
        "module RecursiveAliasOwner\n  alias EnvelopeType = #{COMPOSITIONAL_TYPE_GRAMMAR}\nend\n",
        1,
      },
      {
        "typed-local",
        "class RecursiveLocalOwner\n  def value\n    result : #{COMPOSITIONAL_TYPE_GRAMMAR} = nil\n    result\n  end\nend\n",
        1,
      },
      {
        "proc-literal-parameter",
        "class RecursiveProcOwner\n  def callback\n    ->(value : #{COMPOSITIONAL_TYPE_GRAMMAR}) { value }\n  end\nend\n",
        1,
      },
      {
        "property-field-and-getter",
        "class RecursiveMemberOwner\n  @field : #{COMPOSITIONAL_TYPE_GRAMMAR}\n  property item : #{COMPOSITIONAL_TYPE_GRAMMAR}\n  getter reader : #{COMPOSITIONAL_TYPE_GRAMMAR}\nend\n",
        3,
      },
      {
        "nominal-defaulted-recursive-parameter",
        "class RecursiveDefaultOwner\n  def collect(items : Array((Int32 | String)) = [] of Array((Int32 | String)))\n    items\n  end\nend\n",
        0,
      },
    ]

    cases.each do |label, source, expected_envelopes|
      revision, tree = compositional_type_grammar_expect_complete(source, label)
      envelopes = tree.nodes.select do |node|
        node.kind.generic_type? &&
          compositional_type_grammar_text(revision, node.span) == COMPOSITIONAL_TYPE_GRAMMAR_BASE
      end
      envelopes.size.should eq(expected_envelopes), label
    end
  end

  it "composes fixed-size array type suffixes through common type owners" do
    cases = [
      {
        "free-function-parameter-and-result",
        "def fixed_bytes(value : UInt8[128]) : UInt8[128]\n  value\nend\n",
        2,
      },
      {
        "module-type-alias",
        "module FixedArrayAliasOwner\n  alias Bytes = UInt8[128]\nend\n",
        1,
      },
      {
        "typed-local",
        "class FixedArrayLocalOwner\n  def make\n    buffer : UInt8[128] = nil\n  end\nend\n",
        1,
      },
      {
        "proc-literal-parameter",
        "class FixedArrayProcOwner\n  def callback\n    ->(value : UInt8[128]) { value }\n  end\nend\n",
        1,
      },
      {
        "property-field-and-getter",
        "class FixedArrayMemberOwner\n  @bytes : UInt8[128]\n  property bytes : UInt8[128]\n  getter reader : UInt8[128]\nend\n",
        3,
      },
      {
        "nested-generic-argument",
        "def batch(value : Array(UInt8[128]))\n  value\nend\n",
        1,
      },
      {
        "ordinary-cast-target",
        "class FixedArrayCastOwner\n  def cast(value : UInt8)\n    value.as(UInt8[128])\n  end\nend\n",
        1,
      },
      {
        "is-a-target",
        "class FixedArrayPredicateOwner\n  def predicate(value : UInt8)\n    value.is_a?(UInt8[128])\n  end\nend\n",
        1,
      },
    ]

    cases.each do |label, source, expected_count|
      revision, tree = compositional_type_grammar_expect_complete(source, "fixed-array-#{label}")
      array_types = tree.nodes.select do |node|
        node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType &&
          compositional_type_grammar_text(revision, node.span) == "UInt8[128]"
      end
      array_types.size.should eq(expected_count), label

      array_types.each do |array_type|
        array_type.kind.common_type_root?.should be_true, label
        array_type.children.size.should eq(2), label
        element_type = tree.resolve(array_type.children[0])
        element_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path), label
        compositional_type_grammar_text(revision, element_type.span).should eq("UInt8"), label
        size = tree.resolve(array_type.children[1])
        size.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), label
        size.value.should eq("128"), label
        compositional_type_grammar_text(revision, size.span).should eq("128"), label
      end

      if label == "ordinary-cast-target"
        cast = tree.nodes.find { |node| node.kind.to_s == "Cast" }.not_nil!
        target = tree.resolve(cast.children.last)
        target.kind.should eq(AdamasV2::SyntaxNodeKind::StaticArrayType)
        compositional_type_grammar_text(revision, target.span).should eq("UInt8[128]")
      elsif label == "is-a-target"
        predicate = tree.nodes.find { |node| node.kind.to_s == "IsAPredicate" }.not_nil!
        target = tree.resolve(predicate.children.last)
        target.kind.should eq(AdamasV2::SyntaxNodeKind::StaticArrayType)
        compositional_type_grammar_text(revision, target.span).should eq("UInt8[128]")
      end
    end
  end

  it "keeps fixed-array type suffixes distinct from ordinary index reads" do
    source = "def read_first(values : Array(UInt8), buffer : UInt8[128]) : UInt8\n  values[0]\n  UInt8[128]\nend\n"
    revision, tree = compositional_type_grammar_expect_complete(source, "fixed-array-index-lane")

    array_type = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType }.not_nil!
    compositional_type_grammar_text(revision, array_type.span).should eq("UInt8[128]")

    index_reads = tree.nodes.select do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::IndexRead &&
        compositional_type_grammar_text(revision, node.span) == "values[0]"
    end
    index_reads.size.should eq(1)
    tree.nodes.none? do |node|
      node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType &&
        compositional_type_grammar_text(revision, node.span) == "values[0]"
    end.should be_true

    value_brackets = tree.nodes.select do |node|
      node.kind.call? && node.call_form == AdamasV2::CallForm::IndexRead &&
        compositional_type_grammar_text(revision, node.span) == "UInt8[128]"
    end
    value_brackets.size.should eq(1)
    value_brackets.first.name.should eq("[]")
    value_brackets.first.children.map do |reference|
      compositional_type_grammar_text(revision, tree.resolve(reference).span)
    end.should eq(["UInt8", "128"])
  end

  it "keeps static-array size operands in the shared type grammar" do
    source = <<-CR
      def named_size(value : UInt8[Count])
        value
      end
      def union_size(value : UInt8[UInt32 | UInt64])
        value
      end
      def nested_size(value : UInt8[UInt8[4]])
        value
      end
      def pointer_arrays(value : UInt8*[2][3])
        value
      end
      def union_arms(value : UInt8[4] | UInt16[8])
        value
      end
      def typeof_size(value : UInt8)
        value.is_a?(UInt8[typeof(0)])
      end
    CR
    revision, tree = compositional_type_grammar_expect_complete(source, "fixed-array-composition")

    named = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType &&
        compositional_type_grammar_text(revision, node.span) == "UInt8[Count]"
    end.not_nil!
    named.children.map { |reference| tree.resolve(reference).kind }
      .should eq([AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::Path])
    compositional_type_grammar_text(revision, tree.resolve(named.children[1]).span).should eq("Count")

    sized_union = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType &&
        compositional_type_grammar_text(revision, node.span) == "UInt8[UInt32 | UInt64]"
    end.not_nil!
    size_union = tree.resolve(sized_union.children[1])
    size_union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    compositional_type_grammar_text(revision, size_union.span).should eq("UInt32 | UInt64")

    nested = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType &&
        compositional_type_grammar_text(revision, node.span) == "UInt8[UInt8[4]]"
    end.not_nil!
    nested_size = tree.resolve(nested.children[1])
    nested_size.kind.should eq(AdamasV2::SyntaxNodeKind::StaticArrayType)
    compositional_type_grammar_text(revision, nested_size.span).should eq("UInt8[4]")

    pointer_outer = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType &&
        compositional_type_grammar_text(revision, node.span) == "UInt8*[2][3]"
    end.not_nil!
    pointer_inner = tree.resolve(pointer_outer.children[0])
    pointer_inner.kind.should eq(AdamasV2::SyntaxNodeKind::StaticArrayType)
    compositional_type_grammar_text(revision, pointer_inner.span).should eq("UInt8*[2]")
    tree.resolve(pointer_inner.children[0]).kind.to_s.should eq("PointerType")
    compositional_type_grammar_text(revision, tree.resolve(pointer_inner.children[1]).span).should eq("2")
    compositional_type_grammar_text(revision, tree.resolve(pointer_outer.children[1]).span).should eq("3")

    union = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::UnionType &&
        compositional_type_grammar_text(revision, node.span) == "UInt8[4] | UInt16[8]"
    end.not_nil!
    union.children.map { |reference| tree.resolve(reference).kind }
      .should eq([
        AdamasV2::SyntaxNodeKind::StaticArrayType,
        AdamasV2::SyntaxNodeKind::StaticArrayType,
      ])

    predicate = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::IsAPredicate }.not_nil!
    target = tree.resolve(predicate.children.last)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::StaticArrayType)
    compositional_type_grammar_text(revision, target.span).should eq("UInt8[typeof(0)]")
    target.children.size.should eq(2)
    target_element = tree.resolve(target.children.first)
    target_element.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    compositional_type_grammar_text(revision, target_element.span).should eq("UInt8")
    target_size = tree.resolve(target.children.last)
    target_size.kind.should eq(AdamasV2::SyntaxNodeKind::TypeOf)
    compositional_type_grammar_text(revision, target_size.span).should eq("typeof(0)")
    target_size.children.size.should eq(1)
    compositional_type_grammar_text(revision, tree.resolve(target_size.children.first).span).should eq("0")
  end

  it "retains measured signed, zero, and floating numeric size spellings" do
    source = "alias ZeroSize = UInt8[0]\nalias SignedSize = UInt8[-1]\nalias FloatingSize = UInt8[1.5]\n"
    revision, tree = compositional_type_grammar_expect_complete(source, "fixed-array-numeric-sizes")

    {
      {"UInt8[0]", "0"},
      {"UInt8[-1]", "-1"},
      {"UInt8[1.5]", "1.5"},
    }.each do |type_text, size_text|
      array_type = tree.nodes.find do |node|
        node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType &&
          compositional_type_grammar_text(revision, node.span) == type_text
      end.not_nil!
      numeric = tree.resolve(array_type.children.last)
      numeric.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), type_text
      numeric.kind.common_type_root?.should be_false, type_text
      compositional_type_grammar_text(revision, numeric.span).should eq(size_text), type_text
      if integer = numeric.integer_literal
        integer.raw_spelling.should eq(size_text), type_text
      else
        numeric.float_literal.not_nil!.raw_spelling.should eq(size_text), type_text
      end
    end
  end

  it "preserves static-array brackets and size spans across type trivia" do
    source = "def spaced(value : UInt8[\n128\n])\n  value\nend\n"
    revision, tree = compositional_type_grammar_expect_complete(source, "fixed-array-trivia")
    array_type = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::StaticArrayType &&
        compositional_type_grammar_text(revision, node.span) == "UInt8[\n128\n]"
    end.not_nil!
    array_type.children.size.should eq(2)
    compositional_type_grammar_text(revision, tree.resolve(array_type.children.first).span).should eq("UInt8")
    compositional_type_grammar_text(revision, tree.resolve(array_type.children.last).span).should eq("128")
  end

  it "preserves the recursive child shape and exact spans of named generic type arguments" do
    source = "def compose(value : #{COMPOSITIONAL_TYPE_GRAMMAR}) : Int32\n  1\nend\n"
    revision, tree = compositional_type_grammar_expect_complete(source, "recursive-shape")

    nullable = tree.nodes.find do |node|
      node.kind.nilable_type? &&
        compositional_type_grammar_text(revision, node.span) == COMPOSITIONAL_TYPE_GRAMMAR
    end.not_nil!
    nullable.children.size.should eq(1)
    envelope = tree.resolve(nullable.children.first)
    envelope.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    compositional_type_grammar_text(revision, envelope.span).should eq(COMPOSITIONAL_TYPE_GRAMMAR_BASE)
    envelope.children.size.should eq(3)

    base = tree.resolve(envelope.children.first)
    base.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    tree.resolve(base.children.first).name.should eq("Envelope")

    path_argument = tree.resolve(envelope.children[1])
    path_argument.kind.to_s.should eq("NamedTypeArgument")
    path_argument.name.should eq("path")
    path_argument.children.size.should eq(1)
    path_nullable = tree.resolve(path_argument.children.first)
    path_nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    compositional_type_grammar_text(revision, path_nullable.span).should eq("String?")
    tree.resolve(path_nullable.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    payload_argument = tree.resolve(envelope.children[2])
    payload_argument.kind.to_s.should eq("NamedTypeArgument")
    payload_argument.name.should eq("payload")
    payload_argument.children.size.should eq(1)
    array = tree.resolve(payload_argument.children.first)
    array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    compositional_type_grammar_text(revision, array.span).should eq("Array((Int32 | Symbol))")
    array.children.size.should eq(2)
    tree.resolve(array.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    grouped = tree.resolve(array.children.last)
    grouped.kind.to_s.should eq("GroupedType")
    compositional_type_grammar_text(revision, grouped.span).should eq("(Int32 | Symbol)")
    grouped.children.size.should eq(1)
    union = tree.resolve(grouped.children.first)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    compositional_type_grammar_text(revision, union.span).should eq("Int32 | Symbol")
    union.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::Path,
      AdamasV2::SyntaxNodeKind::Path,
    ])
    union.children.map { |ref| compositional_type_grammar_text(revision, tree.resolve(ref).span) }
      .should eq(["Int32", "Symbol"])
  end

  it "admits recursive typed-hash keys and nilable generic values at top, free, and nominal owners" do
    hash_source = "{} of Hash(String, Symbol) => Array(Tuple(Int32, Int32))?"
    cases = [
      {"top-level", "#{hash_source}\n"},
      {"free-function", "def typed_hash() : Int32\n  #{hash_source}\nend\n"},
      {"nominal-method", "class TypedHashOwner\n  def typed_hash\n    #{hash_source}\n  end\nend\n"},
    ]

    cases.each do |label, source|
      revision, tree = compositional_type_grammar_expect_complete(source, "typed-hash-#{label}")
      hashes = tree.nodes.select { |node| node.kind.to_s == "HashLiteral" }
      hashes.size.should eq(1), label
      hash = hashes.first
      compositional_type_grammar_text(revision, hash.span).should eq(hash_source)
      hash.children.size.should eq(2)

      key = tree.resolve(hash.children[0])
      key.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
      compositional_type_grammar_text(revision, key.span).should eq("Hash(String, Symbol)")
      key.children.size.should eq(3)
      tree.resolve(key.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      key.children.skip(1).map { |ref| tree.resolve(ref).kind }
        .should eq([AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::Path])

      nullable_value = tree.resolve(hash.children[1])
      nullable_value.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
      compositional_type_grammar_text(revision, nullable_value.span).should eq("Array(Tuple(Int32, Int32))?")
      nullable_value.children.size.should eq(1)
      array = tree.resolve(nullable_value.children.first)
      array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
      array.children.size.should eq(2)
      tuple = tree.resolve(array.children.last)
      tuple.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
      tuple.children.size.should eq(3)
      tuple.children.skip(1).map { |ref| tree.resolve(ref).kind }
        .should eq([AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::Path])
    end
  end

  it "admits recursive empty-array element types while keeping them type-owned" do
    source = "class TypedArrayOwner\n  def values\n    [] of Array(Hash(String, Symbol)?)?\n  end\nend\n"
    revision, tree = compositional_type_grammar_expect_complete(source, "typed-array-recursive")
    arrays = tree.nodes.select { |node| node.kind.to_s == "ArrayLiteral" }
    arrays.size.should eq(1)
    array_literal = arrays.first
    compositional_type_grammar_text(revision, array_literal.span).should eq("[] of Array(Hash(String, Symbol)?)?")
    array_literal.children.size.should eq(1)
    nullable = tree.resolve(array_literal.children.first)
    nullable.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    array_type = tree.resolve(nullable.children.first)
    array_type.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    hash_type = tree.resolve(array_type.children.last)
    hash_type.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    tree.resolve(hash_type.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
  end

  it "keeps GenericApplication values and IsA target types on distinct lanes" do
    source = <<-CR
      class TypeLaneOwner
        def value
          Array(Int32).new
        end

        def predicate(value : Int32)
          value.is_a?(Array(Int32))
        end
      end
      CR
    revision, tree = compositional_type_grammar_expect_complete(source, "value-and-is-a-lanes")

    applications = tree.nodes.select { |node| node.kind.to_s == "GenericApplication" }
    applications.size.should eq(1)
    compositional_type_grammar_text(revision, applications.first.span).should eq("Array(Int32)")

    predicates = tree.nodes.select { |node| node.kind.to_s == "IsAPredicate" }
    predicates.size.should eq(1)
    predicate = predicates.first
    predicate.children.size.should eq(2)
    target = tree.resolve(predicate.children.last)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    compositional_type_grammar_text(revision, target.span).should eq("Array(Int32)")
    tree.nodes.none? { |node| node.kind.to_s == "GenericApplication" && node.span == target.span }.should be_true
  end

  it "admits a grouped union argument in an expression GenericApplication" do
    source = "class GroupedGenericApplicationOwner\n  def value\n    Array((Int32 | String)).new\n  end\nend\n"
    revision, tree = compositional_type_grammar_expect_complete(source, "generic-application-grouped-union")

    applications = tree.nodes.select { |node| node.kind.to_s == "GenericApplication" }
    applications.size.should eq(1)
    application = applications.first
    compositional_type_grammar_text(revision, application.span).should eq("Array((Int32 | String))")
    application.children.size.should eq(2)

    base = tree.resolve(application.children.first)
    base.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    compositional_type_grammar_text(revision, base.span).should eq("Array")

    grouped = tree.resolve(application.children.last)
    grouped.kind.should eq(AdamasV2::SyntaxNodeKind::GroupedType)
    compositional_type_grammar_text(revision, grouped.span).should eq("(Int32 | String)")
    grouped.children.size.should eq(1)
    union = tree.resolve(grouped.children.first)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    compositional_type_grammar_text(revision, union.span).should eq("Int32 | String")
    union.children.map { |ref| compositional_type_grammar_text(revision, tree.resolve(ref).span) }
      .should eq(["Int32", "String"])
  end

  it "shares nullable generic arguments with the recursive IsA target grammar" do
    source = "class TypeLaneOwner\n  def predicate(value : Int32)\n    value.is_a?(Array(Int32?))\n  end\nend\n"
    revision, tree = compositional_type_grammar_expect_complete(source, "is-a-nullable-target")
    predicate = tree.nodes.find { |node| node.kind.to_s == "IsAPredicate" }.not_nil!
    target = tree.resolve(predicate.children.last)
    target.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    compositional_type_grammar_text(revision, target.span).should eq("Array(Int32?)")
    nullable_argument = tree.resolve(target.children.last)
    nullable_argument.kind.should eq(AdamasV2::SyntaxNodeKind::NilableType)
    compositional_type_grammar_text(revision, nullable_argument.span).should eq("Int32?")
    tree.resolve(nullable_argument.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    typeof_source = "def typed(value : Array(typeof(value))) : Int32\n  1\nend\n"
    typeof_revision, typeof_tree = compositional_type_grammar_expect_complete(
      typeof_source,
      "generic-typeof-atom"
    )
    typeof_node = typeof_tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::TypeOf }.not_nil!
    generic_type = typeof_tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::GenericType && node.children.includes?(typeof_node.ref)
    end.not_nil!
    compositional_type_grammar_text(typeof_revision, generic_type.span).should eq("Array(typeof(value))")
    generic_type.children.size.should eq(2)
    compositional_type_grammar_text(typeof_revision, typeof_tree.resolve(generic_type.children.first).span)
      .should eq("Array")
    typeof_operand = typeof_tree.resolve(typeof_node.children.first)
    typeof_operand.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    typeof_operand.name.should eq("value")
  end

  it "holds out a Proc whose input list spans a comma inside a generic type" do
    # Pinned Crystal reads one Proc argument with two inputs in both cases.
    ["Array", "Hash"].each do |name|
      source = "# café\nalias Probe = #{name}(String, Int32 -> Int32)\n"
      revision, result = compositional_type_grammar_parse(source, "generic-proc-comma-#{name}")
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should eq("Proc types are outside the parser slice in this type position")
      span = issue.range.as(AdamasV2::SourceSpan)
      span.validate_for!(revision)
      span.start_byte.should eq(source.byte_index("->").not_nil!.to_i64)
      compositional_type_grammar_text(revision, span).should eq("->")
    end

    revision, tree = compositional_type_grammar_expect_complete(
      "alias Probe = Hash(String, Int32)\n",
      "generic-type-comma"
    )
    generic = tree.resolve(tree.resolve(tree.root).children.last)
    generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    generic.children.skip(1).map { |ref| compositional_type_grammar_text(revision, tree.resolve(ref).span) }
      .should eq(["String", "Int32"])
  end

  it "admits positional numeric generic arguments and keeps malformed or splat forms tree-free" do
    malformed = "def malformed(value : Envelope(path: String?, payload: Array((Int32 | Symbol)) : Int32\n  1\nend\n"
    _revision, malformed_result = compositional_type_grammar_parse(malformed, "malformed-recursive-type")
    malformed_result.status.complete?.should be_false
    malformed_result.tree.should be_nil
    malformed_result.root.should be_nil
    malformed_result.issue.should_not be_nil

    numeric_source = "def numeric(value : Array(1)) : Int32\n  1\nend\n"
    numeric_revision, numeric_tree = compositional_type_grammar_expect_complete(
      numeric_source,
      "numeric-generic-argument"
    )
    numeric_generic = numeric_tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::GenericType &&
        compositional_type_grammar_text(numeric_revision, node.span) == "Array(1)"
    end.not_nil!
    numeric_generic.children.size.should eq(2)
    array_name = numeric_tree.resolve(numeric_generic.children.first)
    array_name.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    compositional_type_grammar_text(numeric_revision, array_name.span).should eq("Array")
    numeric_argument = numeric_tree.resolve(numeric_generic.children.last)
    numeric_argument.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    numeric_argument.value.should eq("1")
    numeric_argument.span.start_byte.should eq(numeric_generic.span.start_byte + "Array(".bytesize)
    numeric_argument.span.end_byte.should eq(numeric_argument.span.start_byte + 1)
    compositional_type_grammar_text(numeric_revision, numeric_argument.span).should eq("1")

    {
      {"splat", "Array(*Item)"},
      {"sizeof-array-size", "UInt8[sizeof(UInt32)]"},
      {"instance-sizeof-array-size", "UInt8[instance_sizeof(Foo)]"},
      {"alignof-array-size", "UInt8[alignof(UInt32)]"},
      {"instance-alignof-array-size", "UInt8[instance_alignof(Foo)]"},
      {"offsetof-array-size", "UInt8[offsetof(Foo, @value)]"},
    }.each do |label, type_source|
      source = "def unsupported(value : #{type_source}) : Int32\n  1\nend\n"
      _revision, result = compositional_type_grammar_parse(source, "unsupported-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end

  it "composes source-owned tuple types across common type owners" do
    cases = [
      {
        "free-function-signature",
        "def tuple_value(value : {NodeRef, ParseToken}) : {NodeRef, ParseToken}\n  nil\nend\n",
        2,
      },
      {
        "nominal-method-signature",
        "class TupleOwner\n  def tuple_value(value : {NodeRef, ParseToken}) : {NodeRef, ParseToken}\n    nil\n  end\nend\n",
        2,
      },
      {
        "module-alias",
        "module TupleAliasOwner\n  alias Pair = {NodeRef, ParseToken}\nend\n",
        1,
      },
      {
        "nested-common-types",
        "def nested_tuple(value : Array({NodeRef, Hash(String, ParseToken?) | Nil})) : Int32\n  1\nend\n",
        1,
      },
      {
        "nested-tuple-element",
        "def nested_tuple(value : {NodeRef, {String, Symbol}}) : Int32\n  1\nend\n",
        2,
      },
      {
        "proc-literal-typed-formal",
        "class TupleProcOwner\n  def value\n    ->(item : {NodeRef, ParseToken}) { item }\n  end\nend\n",
        1,
      },
      {
        "method-block-proc-input-and-output",
        "class TupleBlockOwner\n  def visit(&callback : {NodeRef, ParseToken} -> {String, Symbol}) : Bool\n    true\n  end\nend\n",
        2,
      },
      {
        "empty-typed-array-element",
        "class TupleArrayOwner\n  def values\n    [] of {NodeRef, ParseToken}\n  end\nend\n",
        1,
      },
      {
        "typed-hash-key-and-value",
        "{} of {NodeRef, ParseToken} => Array({String, Symbol})?\n",
        2,
      },
    ]

    cases.each do |label, source, expected_count|
      revision, tree = compositional_type_grammar_expect_complete(source, "tuple-type-#{label}")
      tuple_types = tree.nodes.select { |node| node.kind.to_s == "TupleType" }
      tuple_types.size.should eq(expected_count), label
      tuple_types.each do |tuple|
        tuple.span.validate_for!(revision)
        tuple_text = compositional_type_grammar_text(revision, tuple.span)
        tuple_text.starts_with?("{").should be_true, label
        tuple_text.ends_with?("}").should be_true, label
        tuple.children.should_not be_empty, label
      end
    end
  end

  it "preserves tuple type element order and measured delimiter layouts" do
    cases = [
      {"single", "def one(value : {NodeRef}) : Int32\n  1\nend\n", "{NodeRef}", ["NodeRef"]},
      {"trailing-comma", "def one(value : {NodeRef,}) : Int32\n  1\nend\n", "{NodeRef,}", ["NodeRef"]},
      {
        "multiline-comments",
        "def pair(value : {\n  # first element\n  NodeRef, # separator\n  ParseToken,\n}) : Int32\n  1\nend\n",
        "{\n  # first element\n  NodeRef, # separator\n  ParseToken,\n}",
        ["NodeRef", "ParseToken"],
      },
      {
        "crlf-after-trailing-comma",
        "def pair(value : {\r\n  NodeRef,\r\n  ParseToken,\r\n}) : Int32\r\n  1\r\nend\r\n",
        "{\r\n  NodeRef,\r\n  ParseToken,\r\n}",
        ["NodeRef", "ParseToken"],
      },
      {
        "nested-union-and-generic",
        "def pair(value : Array(({NodeRef, Hash(String, ParseToken?)} | Nil))?) : Int32\n  1\nend\n",
        "{NodeRef, Hash(String, ParseToken?)}",
        ["NodeRef", "Hash(String, ParseToken?)"],
      },
    ]

    cases.each do |label, source, expected_tuple_text, expected_elements|
      revision, tree = compositional_type_grammar_expect_complete(source, "tuple-layout-#{label}")
      tuple = tree.nodes.find do |node|
        node.kind.to_s == "TupleType" && compositional_type_grammar_text(revision, node.span) == expected_tuple_text
      end.not_nil!
      tuple.children.map do |ref|
        compositional_type_grammar_text(revision, tree.resolve(ref).span)
      end.should eq(expected_elements), label
      tuple.children.each { |ref| tree.resolve(ref).span.validate_for!(revision) }
    end
  end

  it "keeps empty, malformed, and named-tuple forms outside TupleType" do
    [
      {"empty", "def empty(value : {}) : Int32\n  1\nend\n"},
      {"missing-separator", "def bad(value : {NodeRef ParseToken}) : Int32\n  1\nend\n"},
      {"double-separator", "def bad(value : {NodeRef,, ParseToken}) : Int32\n  1\nend\n"},
      {"newline-before-close-without-trailing-comma", "def bad(value : {NodeRef, ParseToken\n}) : Int32\n  1\nend\n"},
      {"missing-closer", "def bad(value : {NodeRef, ParseToken) : Int32\n  1\nend\n"},
    ].each do |label, source|
      _revision, result = compositional_type_grammar_parse(source, "tuple-malformed-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
      result.issue.should_not be_nil, label
    end

    named_source = "def named(value : {first: NodeRef, second: ParseToken}) : Int32\n  1\nend\n"
    _revision, named_result = compositional_type_grammar_parse(named_source, "named-tuple-is-distinct")
    named_result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    named_result.tree.should be_nil
    named_result.root.should be_nil
    named_result.issue.should_not be_nil
  end

  it "keeps malformed common generic, union, and fixed-array syntax rejected" do
    malformed_types = [
      {"generic", "def bad(value : Array(Int32 : Int32\n  1\nend\n"},
      {"union", "def bad(value : Int32 || String) : Int32\n  1\nend\n"},
      {"static-array-grouped-proc-size", "def bad(value : UInt8[(Int32 -> Int32)]) : Int32\n  1\nend\n"},
      {"static-array-missing-closer", "def bad(value : UInt8[128) : Int32\n  1\nend\n"},
      {"static-array-extra-size", "def bad(value : UInt8[1, 2]) : Int32\n  1\nend\n"},
      {"static-array-empty-size", "def bad(value : UInt8[]) : Int32\n  1\nend\n"},
    ]

    malformed_types.each do |label, source|
      _revision, result = compositional_type_grammar_parse(source, "malformed-common-type-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Rejected), label
      result.tree.should be_nil, label
      result.root.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end

  it "enforces the existing node budget on recursively nested type trees" do
    nested_type = "Int32"
    12.times { nested_type = "Array(#{nested_type})" }
    source = "def nested(value : #{nested_type}) : Int32\n  1\nend\n"
    revision, complete = compositional_type_grammar_parse(source, "recursive-type-budget-complete")
    complete.status.should eq(AdamasV2::ParseStatus::Complete), complete.issue.try(&.message)
    complete_tree = complete.tree.not_nil!
    complete_tree.nodes.count(&.kind.generic_type?).should eq(12)

    limited_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "compositional-type-grammar",
        "mem://compositional-type-grammar/recursive-type-budget-limited",
        "root"
      ),
      revision.bytes
    )
    limited = AdamasV2::Parser.new(
      limited_revision,
      AdamasV2::ParseBudget.new(max_nodes: complete_tree.nodes.size - 1)
    ).parse
    limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    limited.tree.should be_nil
    limited.root.should be_nil
  end

  it "enforces the existing nesting budget on recursively nested type trees" do
    nested_type = "Int32"
    12.times { nested_type = "Array(#{nested_type})" }
    source = "def nested(value : #{nested_type}) : Int32\n  1\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "compositional-type-grammar",
        "mem://compositional-type-grammar/recursive-type-nesting-limited",
        "root"
      ),
      source.to_slice
    )
    limited = AdamasV2::Parser.new(
      revision,
      AdamasV2::ParseBudget.new(max_nesting: 4)
    ).parse
    limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    limited.tree.should be_nil
    limited.root.should be_nil
  end

  it "classifies top-level typed literals once per statement and restores the next statement context" do
    cases = [
      {"array-first", "[] of Item\n", "ArrayLiteral", "[] of Item"},
      {"hash-first", "{} of Key => Value\n", "HashLiteral", "{} of Key => Value"},
      {"array-after-char", "'{'\n[] of Item\n", "ArrayLiteral", "[] of Item"},
      {"hash-after-char", "'{'\n{} of Key => Value\n", "HashLiteral", "{} of Key => Value"},
      {"array-after-floor-division", "4 // 2\n[] of Item\n", "ArrayLiteral", "[] of Item"},
      {"hash-after-floor-division", "4 // 2\n{} of Key => Value\n", "HashLiteral", "{} of Key => Value"},
      {"array-after-semicolon", "1; [] of Item\n", "ArrayLiteral", "[] of Item"},
      {"hash-after-semicolon", "1; {} of Key => Value\n", "HashLiteral", "{} of Key => Value"},
    ]

    cases.each do |label, source, expected_kind, literal_text|
      revision, tree = compositional_type_grammar_expect_complete(source, "top-level-#{label}")
      literals = tree.nodes.select { |node| node.kind.to_s == expected_kind }
      literals.size.should eq(1), label

      literal = literals.first
      start_byte = source.index(literal_text).not_nil!.to_i64
      literal.span.start_byte.should eq(start_byte), label
      literal.span.end_byte.should eq(start_byte + literal_text.bytesize.to_i64), label
      compositional_type_grammar_text(revision, literal.span).should eq(literal_text), label

      if expected_kind == "ArrayLiteral"
        literal.children.size.should eq(1), label
        element_type = tree.resolve(literal.children.first)
        element_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path), label
        compositional_type_grammar_text(revision, element_type.span).should eq("Item"), label
      else
        literal.children.size.should eq(2), label
        ["Key", "Value"].each_with_index do |name, index|
          type = tree.resolve(literal.children[index])
          type.kind.should eq(AdamasV2::SyntaxNodeKind::Path), label
          compositional_type_grammar_text(revision, type.span).should eq(name), label
        end
      end

      if label.includes?("after-char")
        chars = tree.nodes.select do |node|
          node.kind.to_s == "CharLiteral" && compositional_type_grammar_text(revision, node.span) == "'{'"
        end
        chars.size.should eq(1), label
      elsif label.includes?("after-floor-division")
        divisions = tree.nodes.select do |node|
          node.kind.to_s == "Call" && node.name == "//" &&
            compositional_type_grammar_text(revision, node.span) == "4 // 2"
        end
        divisions.size.should eq(1), label
      end
    end

    following_declarations = [
      {"array-semicolon-before-function", "[] of Item; def f() : Int32; 1; end\n", "ArrayLiteral", "[] of Item"},
      {"hash-newline-before-function", "{} of Key => Value\ndef f() : Int32; 1; end\n", "HashLiteral", "{} of Key => Value"},
    ]

    following_declarations.each do |label, source, expected_kind, literal_text|
      revision, tree = compositional_type_grammar_expect_complete(source, "top-level-#{label}")
      literal = tree.nodes.find { |node| node.kind.to_s == expected_kind }.not_nil!
      start_byte = source.index(literal_text).not_nil!.to_i64
      literal.span.start_byte.should eq(start_byte), label
      compositional_type_grammar_text(revision, literal.span).should eq(literal_text), label

      result_types = tree.nodes.select do |node|
        node.kind.to_s == "Path" && compositional_type_grammar_text(revision, node.span) == "Int32"
      end
      result_types.size.should eq(1), label
      result_type = result_types.first
      result_type.span.start_byte.should eq(source.index("Int32").not_nil!.to_i64), label
      result_type.span.end_byte.should eq(result_type.span.start_byte + 5_i64), label
    end
  end
end
