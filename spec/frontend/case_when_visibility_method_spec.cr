require "../spec_helper"

private def parse_case_visibility_candidate(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-visibility-red", "mem://case-visibility/red", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def case_visibility_owner_donor_source(
  control_ancestor : Bool,
  prior_member : Bool = false,
) : String
  if control_ancestor
    <<-CRYSTAL
      class VisibilityOwner
        def choose(value : Int32) : Int32
          if value > 0
            case value
            when 0
              1
            else
              2
            end
          end
          value
        end
      end
      CRYSTAL
  elsif prior_member
    <<-CRYSTAL
      class VisibilityOwner
        VALUE = 7

        # Keep a real member and trivia before the visibility-owned method.
        def choose(value : Int32) : Int32
          case value
          when 0
            1
          else
            2
          end
          value
        end
      end
      CRYSTAL
  else
    <<-CRYSTAL
      class VisibilityOwner
        def choose(value : Int32) : Int32
          case value
          when 0
            1
          else
            2
          end
          value
        end
      end
      CRYSTAL
  end
end

private record CaseVisibilityOwnerCandidate,
  revision : AdamasV2::SourceRevision,
  arena_id : AdamasV2::ArenaId,
  root : AdamasV2::NodeRef,
  nodes : Array(AdamasV2::SyntaxNode)

private def case_visibility_shift_span(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
  insertion_byte : Int64,
  shift : Int64,
) : AdamasV2::SourceSpan
  start_byte = span.start_byte >= insertion_byte ? span.start_byte + shift : span.start_byte
  end_byte = span.end_byte > insertion_byte ? span.end_byte + shift : span.end_byte
  AdamasV2::SourceSpan.new(revision, start_byte, end_byte)
end

private def case_visibility_copy_node(
  node : AdamasV2::SyntaxNode,
  children : Array(AdamasV2::NodeRef) = node.children,
  span : AdamasV2::SourceSpan = node.span,
  visibility : AdamasV2::DeclarationVisibility? = node.visibility,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    node.kind,
    span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def case_visibility_rebuild_authenticated_node(
  old_index : Int32,
  old_nodes : Array(AdamasV2::SyntaxNode),
  revision : AdamasV2::SourceRevision,
  insertion_byte : Int64,
  shift : Int64,
  arena : AdamasV2::ArenaId,
  rebuilt_nodes : Array(AdamasV2::SyntaxNode),
  old_to_new : Array(AdamasV2::NodeRef?),
  method_ref : AdamasV2::NodeRef,
  wrapper_prefix : String,
  wrapper_visibility : AdamasV2::DeclarationVisibility,
) : AdamasV2::NodeRef
  if mapped = old_to_new[old_index]
    return mapped
  end

  node = old_nodes[old_index]
  children = [] of AdamasV2::NodeRef
  node.children.each do |child|
    mapped_child = case_visibility_rebuild_authenticated_node(
      child.index.to_i32,
      old_nodes,
      revision,
      insertion_byte,
      shift,
      arena,
      rebuilt_nodes,
      old_to_new,
      method_ref,
      wrapper_prefix,
      wrapper_visibility
    )
    if node.kind.nominal_body? && child == method_ref
      method = rebuilt_nodes[mapped_child.index.to_i32]
      wrapper_ref = AdamasV2::NodeRef.new(arena, rebuilt_nodes.size.to_i64)
      wrapper_span = AdamasV2::SourceSpan.new(revision, insertion_byte, method.span.end_byte)
      rebuilt_nodes << AdamasV2::SyntaxNode.new(
        wrapper_ref,
        AdamasV2::SyntaxNodeKind::VisibilityModifier,
        wrapper_span,
        nil,
        nil,
        [mapped_child],
        visibility: wrapper_visibility
      )
      children << wrapper_ref
    else
      children << mapped_child
    end
  end

  span = case_visibility_shift_span(revision, node.span, insertion_byte, shift)
  if node.kind.nominal_body? && !children.empty?
    first = rebuilt_nodes[children.first.index.to_i32]
    last = rebuilt_nodes[children.last.index.to_i32]
    span = AdamasV2::SourceSpan.new(revision, first.span.start_byte, last.span.end_byte)
  end
  name_span = node.name_span.try { |candidate| case_visibility_shift_span(revision, candidate, insertion_byte, shift) }
  end_span = node.end_span.try { |candidate| case_visibility_shift_span(revision, candidate, insertion_byte, shift) }
  header_span = node.header_span.try { |candidate| case_visibility_shift_span(revision, candidate, insertion_byte, shift) }
  parameters = node.block_parameters.map do |parameter|
    AdamasV2::BlockParameterMetadata.new(
      parameter.name,
      case_visibility_shift_span(revision, parameter.name_span, insertion_byte, shift)
    )
  end
  ref = AdamasV2::NodeRef.new(arena, rebuilt_nodes.size.to_i64)
  rebuilt_nodes << AdamasV2::SyntaxNode.new(
    ref,
    node.kind,
    span,
    node.name,
    node.value,
    children,
    node.call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    end_span,
    node.integer_literal,
    parameters,
    header_span
  )
  old_to_new[old_index] = ref
  ref
end

private def case_visibility_reindex_omission_node(
  old_index : Int32,
  old_nodes : Array(AdamasV2::SyntaxNode),
  revision : AdamasV2::SourceRevision,
  arena : AdamasV2::ArenaId,
  rebuilt_nodes : Array(AdamasV2::SyntaxNode),
  old_to_new : Array(AdamasV2::NodeRef?),
  wrapper_ref : AdamasV2::NodeRef,
  dropped_refs : Array(AdamasV2::NodeRef),
) : AdamasV2::NodeRef
  if mapped = old_to_new[old_index]
    return mapped
  end

  node = old_nodes[old_index]
  children = [] of AdamasV2::NodeRef
  node.children.each do |child|
    if dropped_refs.includes?(child)
      next unless child == wrapper_ref

      wrapper = old_nodes[child.index.to_i32]
      method_ref = wrapper.children.first
      children << case_visibility_reindex_omission_node(
        method_ref.index.to_i32,
        old_nodes,
        revision,
        arena,
        rebuilt_nodes,
        old_to_new,
        wrapper_ref,
        dropped_refs
      )
    else
      children << case_visibility_reindex_omission_node(
        child.index.to_i32,
        old_nodes,
        revision,
        arena,
        rebuilt_nodes,
        old_to_new,
        wrapper_ref,
        dropped_refs
      )
    end
  end

  span = node.span
  if node.kind.nominal_body? && !children.empty?
    first = rebuilt_nodes[children.first.index.to_i32]
    last = rebuilt_nodes[children.last.index.to_i32]
    span = AdamasV2::SourceSpan.new(revision, first.span.start_byte, last.span.end_byte)
  end
  ref = AdamasV2::NodeRef.new(arena, rebuilt_nodes.size.to_i64)
  rebuilt_nodes << AdamasV2::SyntaxNode.new(
    ref,
    node.kind,
    span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
  old_to_new[old_index] = ref
  ref
end

private def case_visibility_authenticated_wrapper_tree(
  control_ancestor : Bool,
  label : String,
  wrapper_prefix : String = "private ",
  wrapper_visibility : AdamasV2::DeclarationVisibility = AdamasV2::DeclarationVisibility::Private,
  prior_member : Bool = false,
) : CaseVisibilityOwnerCandidate
  source = case_visibility_owner_donor_source(control_ancestor, prior_member)
  source_revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-visibility-owner-donor", "mem://case-visibility-owner/#{label}", "root"),
    source.to_slice
  )
  parsed = AdamasV2::Parser.new(source_revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), "donor #{label}: #{parsed.issue.try(&.message)}"
  donor = parsed.tree.not_nil!
  method_index = donor.nodes.index(&.kind.method_def?).not_nil!
  method = donor.nodes[method_index]
  insertion_byte = method.span.start_byte
  updated_source = String.build do |io|
    io.write(source.byte_slice(0, insertion_byte.to_i32).to_slice)
    io << wrapper_prefix
    io.write(source.byte_slice(insertion_byte.to_i32, source.bytesize - insertion_byte.to_i32).to_slice)
  end
  updated_revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-visibility-owner-authenticated", "mem://case-visibility-owner/#{label}", "root"),
    updated_source.to_slice
  )
  shift = wrapper_prefix.bytesize.to_i64
  arena = AdamasV2::ArenaId.create(updated_revision, "case-visibility-owner-authenticated-#{label}")
  old_nodes = donor.nodes
  old_to_new = Array(AdamasV2::NodeRef?).new(old_nodes.size, nil)
  nodes = [] of AdamasV2::SyntaxNode
  root = case_visibility_rebuild_authenticated_node(
    donor.root.index.to_i32,
    old_nodes,
    updated_revision,
    insertion_byte,
    shift,
    arena,
    nodes,
    old_to_new,
    method.ref,
    wrapper_prefix,
    wrapper_visibility
  )
  CaseVisibilityOwnerCandidate.new(updated_revision, arena, root, nodes)
end

describe "ordinary Case in visibility-wrapped receiver-free methods" do
  it "preserves source-authored nominal owner identity forms for Case visibility" do
    [
      {
        "abstract # comment before owner\nclass C\n  private def choose\n    case true\n    when true\n      1\n    end\n  end\nend\n",
        ["C"], false, true, "C",
      },
      {
        "class Namespace::C\n  private def choose\n    case true\n    when true\n      1\n    end\n  end\nend\n",
        ["Namespace", "C"], false, false, "Namespace::C",
      },
      {
        "class ::C\n  private def choose\n    case true\n    when true\n      1\n    end\n  end\nend\n",
        ["C"], true, false, "::C",
      },
      {
        "class ÅC\n  private def choose\n    case true\n    when true\n      1\n    end\n  end\nend\n",
        ["ÅC"], false, false, "ÅC",
      },
      {
        "class \u{01C5}C\n  private def choose\n    case true\n    when true\n      1\n    end\n  end\nend\n",
        ["\u{01C5}C"], false, false, "\u{01C5}C",
      },
      {
        "class \u{1C89}C\n  private def choose\n    case true\n    when true\n      1\n    end\n  end\nend\n",
        ["\u{1C89}C"], false, false, "\u{1C89}C",
      },
    ].each do |source, expected_names, expected_absolute, expected_abstract, expected_path|
      result = parse_case_visibility_candidate(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

      tree = result.tree.not_nil!
      owner = tree.nodes.find(&.kind.class_def?).not_nil!
      owner.is_abstract.should eq(expected_abstract)
      path = tree.resolve(owner.children.first)
      path.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
      path.path_is_absolute.should eq(expected_absolute)
      segments = path.children.map { |ref| tree.resolve(ref) }
      segments.map(&.name).should eq(expected_names)
      path_slice = source.byte_slice(
        path.span.start_byte.to_i32,
        (path.span.end_byte - path.span.start_byte).to_i32
      )
      path_slice.should eq(expected_path)
      segments.each_with_index do |segment, index|
        source_segment = source.byte_slice(
          segment.span.start_byte.to_i32,
          (segment.span.end_byte - segment.span.start_byte).to_i32
        )
        source_segment.should eq(expected_names[index])
      end
    end

    # U+2160 is a Roman numeral (category Nl), not a Lu/Lt constant starter.
    # This is a genuine Parser rejection control; the Python owner-wire probe
    # separately labels its corresponding mutation as synthetic.
    invalid_source = "class ⅠC\n  private def choose\n    case true\n    when true\n      1\n    end\n  end\nend\n"
    invalid = parse_case_visibility_candidate(invalid_source)
    invalid.status.should_not eq(AdamasV2::ParseStatus::Complete)
  end

  it "owns private and protected method bodies without capturing siblings" do
    source = File.read("spec/frontend/fixtures/parser_source_span_case_when_visibility/visibility_wrapped_receiver_free.cr")
    result = parse_case_visibility_candidate(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    wrappers = tree.nodes.select(&.kind.visibility_modifier?).sort_by(&.span.start_byte)
    wrappers.size.should eq(2)
    wrappers.map(&.visibility).should eq([
      AdamasV2::DeclarationVisibility::Private,
      AdamasV2::DeclarationVisibility::Protected,
    ])
    class_node = tree.resolve(tree.root)
    class_node.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    nominal_body = tree.resolve(class_node.children.last)
    nominal_body.kind.should eq(AdamasV2::SyntaxNodeKind::NominalBody)
    nominal_body.children.should eq(wrappers.map(&.ref))

    private_method = tree.resolve(wrappers[0].children.first)
    private_method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    private_body = tree.resolve(private_method.children.last)
    private_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    private_expressions = tree.resolve(private_body.children.first)
    private_expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    private_statements = private_expressions.children.map { |ref| tree.resolve(ref) }
    private_statements.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::Case,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
    ])
    private_case = private_statements[0]
    private_sibling = private_statements[1]
    private_case.end_span.should_not be_nil
    private_case.span.end_byte.should eq(private_case.end_span.not_nil!.end_byte)
    private_case.span.end_byte.should be < private_sibling.span.start_byte
    sibling_start = private_sibling.span.start_byte.to_i32
    sibling_length = (private_sibling.span.end_byte - private_sibling.span.start_byte).to_i32
    source.byte_slice(sibling_start, sibling_length).should eq("30")
    private_when_arm = tree.resolve(private_case.children[1])
    private_when_body = tree.resolve(private_when_arm.children[1])
    private_when_body.children.size.should eq(1)
    tree.resolve(private_when_body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Case)

    protected_method = tree.resolve(wrappers[1].children.first)
    protected_method.kind.should eq(AdamasV2::SyntaxNodeKind::MethodDef)
    protected_body = tree.resolve(protected_method.children.last)
    protected_body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    protected_body.children.size.should eq(1)
    tree.resolve(protected_body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Case)

    cases = tree.nodes.select(&.kind.case?)
    cases.size.should eq(3)
    cases.each do |case_node|
      case_node.end_span.should_not be_nil
      case_node.span.end_byte.should eq(case_node.end_span.not_nil!.end_byte)
    end

    nested_source = <<-CRYSTAL
      class NestedVisibilityCase
        private def choose(value : Int32) : Int32
          case value
          when 0
            101
            case value
            when 1
              111
            else
              112
            end
            102
          else
            201
            case value
            when 2
              211
            else
              212
            end
            202
          end
        end
      end
      CRYSTAL
    nested_result = parse_case_visibility_candidate(nested_source)
    nested_result.status.should eq(AdamasV2::ParseStatus::Complete), nested_result.issue.try(&.message)

    nested_tree = nested_result.tree.not_nil!
    outer_case = nested_tree.nodes.select(&.kind.case?).min_by(&.span.start_byte)
    outer_case.children.size.should eq(3)
    when_arm = nested_tree.resolve(outer_case.children[1])
    when_body = nested_tree.resolve(when_arm.children[1])
    when_statements = when_body.children.map { |ref| nested_tree.resolve(ref) }
    when_statements.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SyntaxNodeKind::Case,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
    ])
    when_statements[0].span.end_byte.should be < when_statements[1].span.start_byte
    when_statements[1].span.end_byte.should be < when_statements[2].span.start_byte
    when_statements[1].span.end_byte.should eq(when_statements[1].end_span.not_nil!.end_byte)
    nested_source.byte_slice(
      when_statements[0].span.start_byte.to_i32,
      (when_statements[0].span.end_byte - when_statements[0].span.start_byte).to_i32
    ).should eq("101")
    nested_source.byte_slice(
      when_statements[2].span.start_byte.to_i32,
      (when_statements[2].span.end_byte - when_statements[2].span.start_byte).to_i32
    ).should eq("102")

    else_arm = nested_tree.resolve(outer_case.children[2])
    else_statements = else_arm.children.map { |ref| nested_tree.resolve(ref) }
    else_statements.map(&.kind).should eq([
      AdamasV2::SyntaxNodeKind::NumberLiteral,
      AdamasV2::SyntaxNodeKind::Case,
      AdamasV2::SyntaxNodeKind::NumberLiteral,
    ])
    else_statements[0].span.end_byte.should be < else_statements[1].span.start_byte
    else_statements[1].span.end_byte.should be < else_statements[2].span.start_byte
    else_statements[1].span.end_byte.should eq(else_statements[1].end_span.not_nil!.end_byte)
    nested_source.byte_slice(
      else_statements[0].span.start_byte.to_i32,
      (else_statements[0].span.end_byte - else_statements[0].span.start_byte).to_i32
    ).should eq("201")
    nested_source.byte_slice(
      else_statements[2].span.start_byte.to_i32,
      (else_statements[2].span.end_byte - else_statements[2].span.start_byte).to_i32
    ).should eq("202")
    nested_tree.nodes.count(&.kind.case?).should eq(3)
  end

  it "preserves an ordinary If in a visibility Case arm when no Case is beneath it" do
    source = <<-CRYSTAL
      class C
        private def choose(value : Int32)
          case value
          when 0
            if true
              1
            end
          else
            2
          end
        end
      end
      CRYSTAL
    result = parse_case_visibility_candidate(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    case_node = tree.nodes.find(&.kind.case?).not_nil!
    when_arm = tree.resolve(case_node.children[1])
    when_body = tree.resolve(when_arm.children[1])
    when_body.children.size.should eq(1)
    tree.resolve(when_body.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::If)
    tree.nodes.count(&.kind.case?).should eq(1)
  end

  it "admits Case in ordinary control bodies and preserves unsupported in-pattern syntax" do
    [
      {"class C\n  private def choose(value : Int32)\n    if value == 0\n      case value\n      when 0\n        1\n      end\n    end\n  end\nend\n", 1},
      {"class C\n  private def choose(value : Int32)\n    case value\n    when 0\n      if value == 0\n        case value\n        when 1\n          2\n        end\n      end\n    else\n      3\n    end\n  end\nend\n", 2},
      {"class C\n  protected def choose(value : Int32)\n    case value\n    when 0\n      unless value == 0\n        case value\n        when 1\n          2\n        end\n      end\n    else\n      3\n    end\n  end\nend\n", 2},
    ].each do |source, case_count|
      result = parse_case_visibility_candidate(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      cases = tree.nodes.select(&.kind.case?).sort_by(&.span.start_byte)
      cases.size.should eq(case_count)
      cases.each do |case_node|
        case_node.span.start_byte.should eq(source.index("case value").not_nil!.to_i64) if case_count == 1
        case_node.end_span.should_not be_nil
        case_node.span.end_byte.should eq(case_node.end_span.not_nil!.end_byte)
      end
    end

    invalid_pattern = "class C\n  private def choose(value : Int32)\n    case value\n    in 0\n      1\n    end\n  end\nend\n"
    result = parse_case_visibility_candidate(invalid_pattern)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported)
    result.tree.should be_nil
  end

  it "keeps visibility source authentication while publishing a source-authentic control Case" do
    # The non-control donor proves that the wrapper's source keyword, span,
    # child, and final nominal placement are all genuine before the same
    # remapping is used for the If -> Case ancestry falsifier.
    direct_candidate = case_visibility_authenticated_wrapper_tree(false, "direct")
    direct = AdamasV2::SyntaxTree.new(
      direct_candidate.revision,
      direct_candidate.arena_id,
      direct_candidate.root,
      direct_candidate.nodes
    )
    wrapped_method = direct.nodes.find(&.kind.method_def?).not_nil!
    wrapped_wrapper = direct.nodes.find(&.kind.visibility_modifier?).not_nil!
    wrapped_wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    wrapped_wrapper.children.should eq([wrapped_method.ref])
    direct.resolve(direct.root).kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)

    control_source = case_visibility_owner_donor_source(true)
    controlled = case_visibility_authenticated_wrapper_tree(true, "control-ancestor")
    controlled_tree = AdamasV2::SyntaxTree.new(
      controlled.revision, controlled.arena_id, controlled.root, controlled.nodes
    )
    controlled_tree.nodes.count(&.kind.case?).should eq(1)
    if_node = controlled_tree.nodes.find(&.kind.if?).not_nil!
    if_node.children.size.should eq(3)
    controlled_case = controlled_tree.resolve(if_node.children[1])
    controlled_case.kind.case?.should be_true
    controlled_case.span.start_byte.should eq(control_source.index("case value").not_nil!.to_i64 + "private ".bytesize)

    wrong_keyword = direct.nodes
    wrapper_index = wrong_keyword.index(&.kind.visibility_modifier?).not_nil!
    wrong_keyword[wrapper_index] = case_visibility_copy_node(
      wrong_keyword[wrapper_index], visibility: AdamasV2::DeclarationVisibility::Protected
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(direct.revision, direct.arena_id, direct.root, wrong_keyword)
    end

    wrong_span = direct.nodes
    wrapper = wrong_span[wrapper_index]
    wrong_span[wrapper_index] = case_visibility_copy_node(
      wrapper,
      span: AdamasV2::SourceSpan.new(direct.revision, wrapper.span.start_byte + 1, wrapper.span.end_byte)
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(direct.revision, direct.arena_id, direct.root, wrong_span)
    end

    wrong_child = direct.nodes
    method = wrong_child.find(&.kind.method_def?).not_nil!
    wrong_child[wrapper_index] = case_visibility_copy_node(wrong_child[wrapper_index], [method.children.first])
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(direct.revision, direct.arena_id, direct.root, wrong_child)
    end

    # Rebase the same candidate tree onto equal-width source bytes with a
    # different authored prefix. The forged Private metadata must not inherit
    # authority from the donor's formerly valid source range.
    remapped_donor = case_visibility_authenticated_wrapper_tree(false, "source-remapped", "public  ")
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(
        remapped_donor.revision,
        remapped_donor.arena_id,
        remapped_donor.root,
        remapped_donor.nodes
      )
    end

    non_nominal_owner = direct.nodes
    nominal_index = non_nominal_owner.index(&.kind.nominal_body?).not_nil!
    nominal = non_nominal_owner[nominal_index]
    non_nominal_owner[nominal_index] = AdamasV2::SyntaxNode.new(
      nominal.ref,
      AdamasV2::SyntaxNodeKind::Expressions,
      nominal.span,
      nil,
      nil,
      nominal.children
    )
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(direct.revision, direct.arena_id, direct.root, non_nominal_owner)
    end
  end

  it "rejects a source-authored visibility method whose candidate wrapper was omitted" do
    [
      {"private ", AdamasV2::DeclarationVisibility::Private, "private-omission", false, false},
      {"protected ", AdamasV2::DeclarationVisibility::Protected, "protected-omission", false, false},
      {"private ", AdamasV2::DeclarationVisibility::Private, "private-after-member-omission", true, true},
    ].each do |wrapper_prefix, visibility, label, prior_member, drop_prior_member|
      candidate = case_visibility_authenticated_wrapper_tree(
        false, label, wrapper_prefix, visibility, prior_member
      )
      AdamasV2::SyntaxTree.new(
        candidate.revision, candidate.arena_id, candidate.root, candidate.nodes
      )

      method = candidate.nodes.find(&.kind.method_def?).not_nil!
      wrapper_index = candidate.nodes.index(&.kind.visibility_modifier?).not_nil!
      candidate.nodes[wrapper_index].visibility.should eq(visibility)
      nominal_index = candidate.nodes.index do |node|
        node.kind.nominal_body? && node.children.includes?(candidate.nodes[wrapper_index].ref)
      end.not_nil!

      wrapper_ref = candidate.nodes[wrapper_index].ref
      dropped_refs = [wrapper_ref]
      if drop_prior_member
        nominal = candidate.nodes[nominal_index]
        prior_children = nominal.children.reject { |child| child == wrapper_ref }
        prior_children.size.should eq(1)
        dropped_refs << prior_children.first
      end

      forged_arena = AdamasV2::ArenaId.create(candidate.revision, "case-visibility-omission-#{label}")
      forged_nodes = [] of AdamasV2::SyntaxNode
      old_to_new = Array(AdamasV2::NodeRef?).new(candidate.nodes.size, nil)
      forged_root = case_visibility_reindex_omission_node(
        candidate.root.index.to_i32,
        candidate.nodes,
        candidate.revision,
        forged_arena,
        forged_nodes,
        old_to_new,
        wrapper_ref,
        dropped_refs
      )
      forged_root.index.should eq(forged_nodes.size.to_i64 - 1)

      expect_raises(ArgumentError) do
        AdamasV2::SyntaxTree.new(
          candidate.revision, forged_arena, forged_root, forged_nodes
        )
      end
    end
  end
end
