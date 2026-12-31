require "../spec_helper"

private def hosted_scalar_root_fun_parse(
  source : String,
  profile : AdamasV2::SourceLanguageProfile = AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("hosted-scalar-root-fun", "mem://hosted-scalar-root-fun/root.adm", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def hosted_scalar_shift_span(
  span : AdamasV2::SourceSpan?,
  revision : AdamasV2::SourceRevision,
  offset : Int64 = 1_i64,
) : AdamasV2::SourceSpan?
  span.try { |value| AdamasV2::SourceSpan.new(revision, value.start_byte + offset, value.end_byte + offset) }
end

private def hosted_scalar_forge_wrapped_source(
  tree : AdamasV2::SyntaxTree,
  prefix : String,
  suffix : String,
  arena_name : String,
  source_text : String = String.new(tree.revision.bytes),
) : AdamasV2::SyntaxTree
  source = prefix + source_text + suffix
  offset = prefix.bytesize.to_i64
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, arena_name)
  nodes = tree.nodes.map do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      hosted_scalar_shift_span(node.span, revision, offset).not_nil!,
      node.name,
      node.value,
      children,
      node.call_form,
      hosted_scalar_shift_span(node.name_span, revision, offset),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      hosted_scalar_shift_span(node.end_span, revision, offset),
      node.integer_literal,
      node.block_parameters,
      hosted_scalar_shift_span(node.header_span, revision, offset),
      node.multi_assignment_layout,
      external_parameter_name: node.external_parameter_name.try do |metadata|
        AdamasV2::ExternalParameterNameMetadata.new(
          metadata.name,
          hosted_scalar_shift_span(metadata.span, revision, offset).not_nil!
        )
      end
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(
    revision,
    arena,
    root,
    nodes,
    language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas
  )
end

private def hosted_scalar_forge_comment_opener(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxTree
  hosted_scalar_forge_wrapped_source(tree, "#", "", "hosted-scalar-comment-fun-forgery")
end

private def hosted_scalar_forge_interpolation_end(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxTree
  original = String.new(tree.revision.bytes)
  definition = tree.nodes.find(&.kind.function_def?).not_nil!
  original_end_start = definition.span.end_byte - 3
  prefix = original.byte_slice(0, original_end_start.to_i)
  suffix_start = original_end_start + 3
  suffix = original.byte_slice(suffix_start.to_i, original.bytesize - suffix_start.to_i)
  interpolation = "\"\#{if true\n  0\nend}\""
  source = prefix + interpolation + suffix
  interpolation_end_start = original_end_start + interpolation.index("end").not_nil!.to_i64
  interpolation_end_end = interpolation_end_start + 3
  revision = AdamasV2::SourceRevision.capture(tree.revision.unit, source.to_slice)
  arena = AdamasV2::ArenaId.create(revision, "hosted-scalar-interpolation-end-forgery")
  nodes = tree.nodes.map do |node|
    span = if node.kind.function_def?
             AdamasV2::SourceSpan.new(revision, node.span.start_byte, interpolation_end_end)
           elsif node.ref == tree.root
             AdamasV2::SourceSpan.new(revision, node.span.start_byte, source.bytesize.to_i64)
           else
             AdamasV2::SourceSpan.new(revision, node.span.start_byte, node.span.end_byte)
           end
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    children = node.children.map { |child| AdamasV2::NodeRef.new(arena, child.index) }
    AdamasV2::SyntaxNode.new(
      ref,
      node.kind,
      span,
      node.name,
      node.value,
      children,
      node.call_form,
      hosted_scalar_shift_span(node.name_span, revision, 0_i64),
      node.path_is_absolute,
      node.is_struct,
      node.is_abstract,
      node.visibility,
      hosted_scalar_shift_span(node.end_span, revision, 0_i64),
      node.integer_literal,
      node.block_parameters,
      hosted_scalar_shift_span(node.header_span, revision, 0_i64),
      node.multi_assignment_layout,
      external_parameter_name: node.external_parameter_name.try do |metadata|
        AdamasV2::ExternalParameterNameMetadata.new(
          metadata.name,
          hosted_scalar_shift_span(metadata.span, revision, 0_i64).not_nil!
        )
      end
    )
  end
  root = AdamasV2::NodeRef.new(arena, tree.root.index)
  AdamasV2::SyntaxTree.new(
    revision,
    arena,
    root,
    nodes,
    language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas
  )
end

describe "hosted scalar root fun frontend admission" do
  it "parses typed parenthesized root fun declarations and authenticates only those exports" do
    source = "0\nfun adamas_checked_add(left : Int32, right : Int32) : Int32\n  left + right\nend\nfun zero() : Int32\n  0\nend\n1\n"
    result = hosted_scalar_root_fun_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    root = tree.resolve(tree.root)
    root.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    root.children.map { |ref| tree.resolve(ref).kind }.should eq([
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SyntaxNodeKind::FunctionDef,
      AdamasV2::SyntaxNodeKind::FunctionDef,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
    ])
    tree.root_c_exports.map(&.name).should eq(["adamas_checked_add", "zero"])
    tree.root_c_exports.each do |export|
      export.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
      source.byte_slice(export.span.start_byte.to_i, 3).should eq("fun")
    end
    first = tree.resolve(root.children[1])
    signature = tree.resolve(first.children.first)
    signature.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
    signature.children.size.should eq(3)
    signature.children[0...2].each do |parameter_ref|
      tree.resolve(parameter_ref).kind.should eq(AdamasV2::SyntaxNodeKind::Parameter)
    end

    commented = hosted_scalar_root_fun_parse("# leading\nfun exported() : Int32\n  1\nend\n# trailing")
    commented.status.should eq(AdamasV2::ParseStatus::Complete), commented.issue.try(&.message)
    commented.tree.not_nil!.root_c_exports.map(&.name).should eq(["exported"])
  end

  it "reads a keyword after fun as the name of the export" do
    names = AdamasV2::Lexer::KEYWORDS.to_a - ["as", "as?", "is_a?", "responds_to?", "nil?"]
    names.should contain("elsif")
    names.size.should be > 40
    # The body has its own chain, loop and named call, and a second export
    # follows, so a name that opens or closes a scope would move their ends.
    body = "  if x > 1\n    foo(a: 2)\n  elsif x > 0\n    foo(\"a\#{foo(a: 3)}\")\n  else\n    foo(4)\n  end\n" \
           "  while x > 9\n    foo(5)\n  end\n  x\nend\n"
    names.each do |name|
      result = hosted_scalar_root_fun_parse("fun #{name}(x : Int32) : Int32\n#{body}fun after() : Int32 no alloc\n  foo(a: 6)\nend\n")

      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{name}: #{result.issue.try(&.message)}"
      exports = result.tree.not_nil!.nodes.select(&.kind.function_def?)
      exports.map(&.name).should eq([name, "after"])
    end

    names.each do |name|
      hosted_scalar_root_fun_parse("fun #{name}(x : Int32) : Int32\n  foo(a: 2)\n")
        .issue.not_nil!.message.should eq("expected 'end' to close fun")
      hosted_scalar_root_fun_parse("fun #{name}(x : Int32) : Int32\n  foo(a: 2)\nend\nend\n")
        .issue.not_nil!.message.should eq("unexpected token end")
    end
  end

  it "does not admit root fun in Crystal or nested fun in an experimental body" do
    crystal = hosted_scalar_root_fun_parse(
      "fun exported() : Int32\n  1\nend\n",
      AdamasV2::SourceLanguageProfile::Crystal
    )
    crystal.status.should_not eq(AdamasV2::ParseStatus::Complete)
    crystal.tree.should be_nil

    nested = hosted_scalar_root_fun_parse(
      "fun outer() : Int32\n  fun inner() : Int32\n    1\n  end\n  2\nend\n"
    )
    nested.status.should_not eq(AdamasV2::ParseStatus::Complete)
    nested.tree.should be_nil
  end

  it "rejects unsupported fun signatures without falling back to MethodDef" do
    [
      "fun no_parens : Int32\n  1\nend\n",
      "fun untyped(value) : Int32\n  1\nend\n",
      "fun no_result()\n  1\nend\n",
    ].each do |source|
      result = hosted_scalar_root_fun_parse(source)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete)
      result.tree.should be_nil
    end
  end

  it "refuses G2 type notation at its marker in a root C export" do
    cases = [
      {"(items : Array of UInt64) : UInt64", "of", "'of' type notation"},
      {"(items : Array(Array of UInt64)) : UInt64", "of", "'of' type notation"},
      {"(callback : UInt64 -> UInt64) : UInt64", "->", "callback type notation"},
      {"(callback : -> UInt64) : UInt64", "->", "callback type notation"},
      {"(callback : Array(UInt64 -> UInt64)) : UInt64", "->", "callback type notation"},
      {"(value : type T) : UInt64", "type", "explicit type binder notation"},
      {"(value : Array(type T)) : UInt64", "type", "explicit type binder notation"},
      {"() : Array of UInt64", "of", "'of' type notation"},
      {"() : (UInt64 -> UInt64)", "->", "callback type notation"},
      {"() : type T", "type", "explicit type binder notation"},
    ]

    cases.each do |signature, marker, notation|
      source = "# café\nfun answer#{signature}\n  1_u64\nend\n"
      result = hosted_scalar_root_fun_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{signature}: #{result.issue.try(&.message)}"
      result.tree.should be_nil
      result.root.should be_nil
      issue = result.issue.not_nil!
      issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
      issue.message.should eq("#{notation} is outside the root C export slice. Use concrete ABI types")
      span = issue.range.as(AdamasV2::SourceSpan)
      span.validate_for!(result.revision)
      span.start_byte.should eq(source.byte_index(marker).not_nil!.to_i64)
      source.byte_slice(span.start_byte.to_i, span.end_byte.to_i - span.start_byte.to_i).should eq(marker)
    end
  end

  it "uses the expression's type owner inside a root C export typeof restriction" do
    source = "fun answer(value : UInt64) : typeof(value.as(UInt64 -> UInt64))\n  value\nend\n"
    result = hosted_scalar_root_fun_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    issue = result.issue.not_nil!
    issue.message.should eq("Proc types are outside the parser slice in this type position")
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(result.revision)
    span.start_byte.should eq(source.byte_index("->").not_nil!.to_i64)
    span.end_byte.should eq(span.start_byte + 2)
  end

  it "points a root C export with a definition result arrow to the result colon syntax" do
    source = "fun answer() -> UInt64\n  1_u64\nend\n"
    result = hosted_scalar_root_fun_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), result.issue.try(&.message)
    result.tree.should be_nil
    result.root.should be_nil
    issue = result.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("root C exports use ':' to introduce the result type")
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(result.revision)
    span.start_byte.should eq(source.byte_index("->").not_nil!.to_i64)
    span.end_byte.should eq(span.start_byte + 2)
  end

  it "projects either spelling of an Adamas zero-parameter def as a typed function" do
    [" : UInt64", ": UInt64", " :UInt64", ":UInt64",
     "() : UInt64", "(): UInt64", "() :UInt64", "():UInt64"].each do |suffix|
      source = "# café\ndef helper#{suffix}\n  1_u64\nend\n"
      signature = suffix.lstrip
      result = hosted_scalar_root_fun_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      definition = tree.resolve(tree.root)
      definition.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionDef)
      header = tree.resolve(definition.children.first)
      header.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionSignature)
      header.children.size.should eq(1)
      source.byte_slice(header.span.start_byte.to_i, signature.bytesize).should eq(signature)
      header.span.end_byte.should eq(header.span.start_byte + signature.bytesize)
      tree.root_c_exports.should be_empty
    end

    crystal = hosted_scalar_root_fun_parse(
      "def helper : UInt64\n  1_u64\nend\n",
      AdamasV2::SourceLanguageProfile::Crystal
    )
    crystal.status.should eq(AdamasV2::ParseStatus::Complete), crystal.issue.try(&.message)
    tree = crystal.tree.not_nil!
    tree.resolve(tree.root).kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
  end

  it "rejects a forged root fun with a bare def signature" do
    parsed = hosted_scalar_root_fun_parse("def helper : Int32; 1; end\n")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    error = expect_raises(ArgumentError) do
      hosted_scalar_forge_wrapped_source(
        parsed.tree.not_nil!, "", "", "hosted-scalar-bare-fun-forgery",
        source_text: "fun helper : Int32; 1; end\n"
      )
    end
    error.message.should eq("FunctionDef must be a source-authenticated root callable")
  end

  it "authenticates a return-bearing fun body through its lexical root opener" do
    result = hosted_scalar_root_fun_parse("fun early_return() : Int32\n  return 7\nend\n")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    tree.root_c_exports.map(&.name).should eq(["early_return"])
    definition = tree.root_c_exports.first
    body = tree.resolve(definition.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::FunctionBody)
    tree.resolve(body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Return)
  end

  it "keeps def and lib fun in their existing profiles and out of the export query" do
    adamas_def = hosted_scalar_root_fun_parse("def ordinary() : Int32\n  1\nend\n")
    adamas_def.status.should eq(AdamasV2::ParseStatus::Complete), adamas_def.issue.try(&.message)
    adamas_def.tree.not_nil!.root_c_exports.should be_empty

    crystal_lib = hosted_scalar_root_fun_parse(
      "lib C\n  fun ordinary(value : Int32) : Int32\nend\n",
      AdamasV2::SourceLanguageProfile::Crystal
    )
    crystal_lib.status.should eq(AdamasV2::ParseStatus::Complete), crystal_lib.issue.try(&.message)
    crystal_lib.tree.not_nil!.root_c_exports.should be_empty
  end

  it "does not authenticate a fun spelling that appears only inside a source comment" do
    parsed = hosted_scalar_root_fun_parse("fun exported() : Int32\n  1\nend\n")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    expect_raises(ArgumentError) do
      hosted_scalar_forge_comment_opener(parsed.tree.not_nil!)
    end
  end

  it "does not authenticate fun tokens borrowed from a string interpolation scope" do
    parsed = hosted_scalar_root_fun_parse("fun exported() : Int32\n  1\nend\n")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    error = expect_raises(ArgumentError) do
      hosted_scalar_forge_wrapped_source(
        parsed.tree.not_nil!,
        "\"\#{",
        "}\"",
        "hosted-scalar-interpolation-fun-forgery"
      )
    end
    error.message.should eq("FunctionDef must be a source-authenticated root callable")
  end

  it "does not authenticate a fun end borrowed from a string interpolation scope" do
    parsed = hosted_scalar_root_fun_parse("fun exported() : Int32\n  1\nend\n")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    expect_raises(ArgumentError) do
      hosted_scalar_forge_interpolation_end(parsed.tree.not_nil!)
    end
  end

  it "does not authenticate a root-shaped FunctionDef that omits an enclosing source control" do
    parsed = hosted_scalar_root_fun_parse("fun exported() : Int32\n  1\nend\n")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    error = expect_raises(ArgumentError) do
      hosted_scalar_forge_wrapped_source(
        parsed.tree.not_nil!,
        "if true\n",
        "\nend\n",
        "hosted-scalar-outer-control-fun-forgery"
      )
    end
    error.message.should eq("root C exports require a source-authenticated root statement sequence")
  end
end
