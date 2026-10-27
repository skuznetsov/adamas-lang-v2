require "../spec_helper"

module AdamasV2
  def self.revision_lexical_facts_scope_revision(source : String, label : String) : SourceRevision
    SourceRevision.capture(
      SourceUnitKey.new(
        "revision-lexical-facts-scope-spec",
        "mem://revision-lexical-facts-scope/#{label}",
        "root"
      ),
      source.to_slice
    )
  end

  def self.revision_lexical_facts_scope_marker : String
    String.build { |builder| builder << '#' << '{' }
  end

  def self.revision_lexical_facts_scope_occurrences(source : String, spelling : String) : Array(Int64)
    offsets = [] of Int64
    cursor = 0
    while found = source.index(spelling, cursor)
      offsets << found.to_i64
      cursor = found + spelling.bytesize
    end
    offsets
  end

  def self.revision_lexical_facts_scope_token_signature(token : NamedCallArgumentsInterpolationToken)
    {token.text, token.start_byte, token.end_byte, token.identifier, token.line_before}
  end

  def self.revision_lexical_facts_scope_snapshot(facts : RevisionLexicalFacts)
    facts.scopes.map do |scope|
      {
        scope.start_byte,
        scope.end_byte,
        scope.root,
        scope.tokens.map { |token| revision_lexical_facts_scope_token_signature(token) },
        scope.atoms.map do |atom|
          {atom.start_byte, atom.finish_byte, atom.kind, atom.interpolation_ranges}
        end,
      }
    end
  end

  describe RevisionLexicalFacts do
    it "exports nested quoted interpolation as ordered, bounded child scopes" do
      marker = AdamasV2.revision_lexical_facts_scope_marker
      source = "value = \"outer " + marker + " \"inner " + marker + "left} and " + marker + "right}\" }\"\n"
      revision = AdamasV2.revision_lexical_facts_scope_revision(source, "nested-quoted")
      facts = RevisionLexicalFacts.new(revision)

      facts.complete.should be_true
      scopes = facts.scopes
      scopes.size.should eq(4)
      scopes.map { |scope| scope.root }.should eq([true, false, false, false])

      marker_starts = AdamasV2.revision_lexical_facts_scope_occurrences(source, marker)
      marker_starts.size.should eq(3)
      close_starts = AdamasV2.revision_lexical_facts_scope_occurrences(source, "}")
      close_starts.size.should eq(3)

      outer_range = {marker_starts[0] + 2_i64, close_starts[2]}
      inner_left_range = {marker_starts[1] + 2_i64, close_starts[0]}
      inner_right_range = {marker_starts[2] + 2_i64, close_starts[1]}

      root_scope = scopes[0]
      outer_scope = scopes[1]
      left_scope = scopes[2]
      right_scope = scopes[3]
      root_scope.start_byte.should eq(0_i64)
      root_scope.end_byte.should eq(source.bytesize.to_i64)
      outer_scope.start_byte.should eq(outer_range[0])
      outer_scope.end_byte.should eq(outer_range[1])
      left_scope.start_byte.should eq(inner_left_range[0])
      left_scope.end_byte.should eq(inner_left_range[1])
      right_scope.start_byte.should eq(inner_right_range[0])
      right_scope.end_byte.should eq(inner_right_range[1])

      root_atom = root_scope.atoms.first
      root_atom.kind.should eq("string")
      root_atom.interpolation_ranges.should eq([outer_range])
      nested_string_atom = outer_scope.atoms.first
      nested_string_atom.kind.should eq("string")
      nested_string_atom.interpolation_ranges.should eq([inner_left_range, inner_right_range])
      left_scope.atoms.should be_empty
      right_scope.atoms.should be_empty

      scopes.each do |scope|
        previous_atom_finish = scope.start_byte
        scope.atoms.each do |atom|
          (atom.start_byte >= previous_atom_finish).should be_true
          (atom.start_byte < atom.finish_byte).should be_true
          (atom.finish_byte <= scope.end_byte).should be_true
          previous_atom_finish = atom.finish_byte

          previous_child_finish = atom.start_byte
          atom.interpolation_ranges.each do |child|
            child_start, child_finish = child
            (child_start >= atom.start_byte).should be_true
            (child_start < child_finish).should be_true
            (child_finish <= atom.finish_byte).should be_true
            (child_start >= previous_child_finish).should be_true
            previous_child_finish = child_finish
          end
        end
      end
    end

    it "withholds all scopes for a deferred escaped character at EOF" do
      source = "value = '" + "\\" + "u"
      facts = RevisionLexicalFacts.new(AdamasV2.revision_lexical_facts_scope_revision(source, "deferred-character-eof"))

      facts.complete.should be_false
      facts.scopes.should be_empty
    end

    it "guards heredoc introductions before body keywords enter an owner index" do
      source = "value = <<-DOC\nbegin rescue end\nDOC\n"
      revision = AdamasV2.revision_lexical_facts_scope_revision(source, "heredoc-guard")
      facts = RevisionLexicalFacts.new(revision)

      facts.complete.should be_false
      facts.scopes.should be_empty

      index = NamedCallArgumentsSourceIndex.new(revision)
      index.keyword_spans("begin").should be_nil
      index.keyword_spans("rescue").should be_nil
      index.keyword_spans("end").should be_nil
    end

    it "shields percent and escaped regex marker text after a prior bare call" do
      marker = AdamasV2.revision_lexical_facts_scope_marker
      source = "prior_call\n%q(" + marker + "begin rescue end)\n" +
               "prior_regex_call\n/\\" + marker + "begin rescue end/\n"
      revision = AdamasV2.revision_lexical_facts_scope_revision(source, "percent-regex-shielding")
      facts = RevisionLexicalFacts.new(revision)

      facts.complete.should be_true
      scopes = facts.scopes
      scopes.size.should eq(1)
      scopes.first.root.should be_true
      scopes.first.atoms.map { |atom| atom.kind }.should eq(["percent", "regex"])
      scopes.first.atoms.each do |atom|
        atom.interpolation_ranges.should be_empty
      end

      index = NamedCallArgumentsSourceIndex.new(revision)
      index.complete?.should be_true
      index.keyword_spans("begin").not_nil!.should be_empty
      index.keyword_spans("rescue").not_nil!.should be_empty
      index.keyword_spans("end").not_nil!.should be_empty
    end

    it "keeps normal division complete and preserves the keyword inventory" do
      source = "a / b\nbegin\nend\n"
      revision = AdamasV2.revision_lexical_facts_scope_revision(source, "division")
      facts = RevisionLexicalFacts.new(revision)

      facts.complete.should be_true
      facts.scopes.size.should eq(1)
      facts.scopes.first.root.should be_true

      index = NamedCallArgumentsSourceIndex.new(revision)
      index.complete?.should be_true
      begin_spans = index.keyword_spans("begin").not_nil!
      end_spans = index.keyword_spans("end").not_nil!
      begin_spans.size.should eq(1)
      end_spans.size.should eq(1)
      begin_spans.first.start_byte.should eq(source.index("begin").not_nil!.to_i64)
      end_spans.first.start_byte.should eq(source.index("end").not_nil!.to_i64)
    end

    it "excludes raw macro backticks from command atoms while retaining real command atoms" do
      source = "macro ignored\n  raw = `hidden`\nend\nvalue = `actual`\n"
      revision = AdamasV2.revision_lexical_facts_scope_revision(source, "macro-command-atom")
      parsed = Parser.new(revision).parse

      parsed.status.should eq(ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      command_nodes = tree.nodes.select(&.kind.command_literal?)
      command_nodes.size.should eq(1)
      command = command_nodes.first
      actual_start = source.index("`actual`").not_nil!.to_i64
      command.span.start_byte.should eq(actual_start)
      command.span.end_byte.should eq(actual_start + "`actual`".bytesize.to_i64)

      facts = RevisionLexicalFacts.new(
        revision,
        include_code_tokens: true,
        macro_nodes: tree.nodes,
      )
      facts.complete.should be_true
      hidden_start = source.index("`hidden`").not_nil!.to_i64
      facts.command_literal_atom?(hidden_start, hidden_start + "`hidden`".bytesize.to_i64).should be_false
      facts.command_literal_atom?(command.span.start_byte, command.span.end_byte).should be_true
    end

    it "keeps prefix facts separate from strict all-or-nothing revision facts" do
      marker = AdamasV2.revision_lexical_facts_scope_marker
      source = "!before\nvalue = \"" + marker + "!inside}\"\n!after\n\"unfinished " + marker + "!hidden"
      revision = AdamasV2.revision_lexical_facts_scope_revision(source, "prefix-before-incomplete-frame")

      strict = RevisionLexicalFacts.new(revision, include_code_tokens: true)
      strict.complete.should be_false
      strict.scopes.should be_empty
      strict.code_token_at(source.index("!before").not_nil!.to_i64,
        source.index("!before").not_nil!.to_i64 + 1_i64).should be_nil

      prefix = RevisionLexicalFacts.new(revision, include_prefix_code_tokens: true)
      prefix.complete.should be_false
      prefix.scopes.should be_empty
      prefix.code_token_at(source.index("!before").not_nil!.to_i64,
        source.index("!before").not_nil!.to_i64 + 1_i64).should be_nil

      prefix_end = prefix.prefix_code_end_byte
      after_bang = source.index("!after").not_nil!.to_i64
      hidden_bang = source.index("!hidden").not_nil!.to_i64
      (after_bang < prefix_end).should be_true
      (prefix_end <= hidden_bang).should be_true

      scopes = prefix.prefix_code_scopes
      scopes.size.should eq(2)
      root_scope = scopes.find(&.root).not_nil!
      child_scope = scopes.find { |scope| !scope.root }.not_nil!
      root_scope.end_byte.should eq(prefix_end)
      child_scope.parent_scope_id.should eq(root_scope.scope_id)
      child_scope.parent_literal_start_byte.should eq(source.index("\"").not_nil!.to_i64)
      child_scope.parent_literal_kind.should eq("string")
      child_scope.tokens.any? { |token| token.start_byte == source.index("!inside").not_nil!.to_i64 }.should be_true
      scopes.each do |scope|
        scope.tokens.each { |token| (token.end_byte <= prefix_end).should be_true }
        scope.atoms.each { |atom| (atom.finish_byte <= prefix_end).should be_true }
      end
      scopes.flat_map(&.tokens).any? { |token| token.start_byte >= hidden_bang }.should be_false
    end

    it "preserves strict nullable-index ternary tokens when prefix facts are also requested" do
      marker = AdamasV2.revision_lexical_facts_scope_marker
      plain = "flag ? values[0]? : nil\n!true"
      method_question = "flag ? value? : nil\n!true"
      interpolated = "value = \"inside " + marker + plain + "} after\"\n"

      { {plain, "nullable-index-ternary", true},
       {method_question, "method-question-ternary", false},
       {interpolated, "interpolated-nullable-index-ternary", true} }.each do |entry|
        source, label, has_nullable_index = entry
        revision = AdamasV2.revision_lexical_facts_scope_revision(source, label)
        strict = RevisionLexicalFacts.new(revision, include_code_tokens: true)
        strict_with_prefix = RevisionLexicalFacts.new(
          revision,
          include_code_tokens: true,
          include_prefix_code_tokens: true,
        )

        strict.complete.should be_true
        strict_with_prefix.complete.should be_true
        AdamasV2.revision_lexical_facts_scope_snapshot(strict).should eq(
          AdamasV2.revision_lexical_facts_scope_snapshot(strict_with_prefix)
        )

        strict.scopes.each do |scope|
          scope.tokens.each do |token|
            strict_at = strict.code_token_at(token.start_byte, token.end_byte).not_nil!
            combined_at = strict_with_prefix.code_token_at(token.start_byte, token.end_byte).not_nil!
            expected = AdamasV2.revision_lexical_facts_scope_token_signature(token)
            AdamasV2.revision_lexical_facts_scope_token_signature(strict_at).should eq(expected)
            AdamasV2.revision_lexical_facts_scope_token_signature(combined_at).should eq(expected)
          end
        end

        if has_nullable_index
          suffix_start = source.index("]?").not_nil!.to_i64
          strict.code_token_at(suffix_start, suffix_start + 1_i64).not_nil!.text.should eq("]")
          strict.code_token_at(suffix_start + 1_i64, suffix_start + 2_i64).not_nil!.text.should eq("?")
          strict_with_prefix.code_token_at(suffix_start, suffix_start + 1_i64).not_nil!.text.should eq("]")
          strict_with_prefix.code_token_at(suffix_start + 1_i64, suffix_start + 2_i64).not_nil!.text.should eq("?")
        end
      end
    end

    it "does not widen strict colon boundaries to arbitrary or spaced question marks" do
      { {"flag ? ? : nil\n", "standalone-question"},
       {"flag ? values[0] ? : nil\n", "spaced-index-question"} }.each do |entry|
        source, label = entry
        revision = AdamasV2.revision_lexical_facts_scope_revision(source, label)
        strict = RevisionLexicalFacts.new(revision, include_code_tokens: true)
        strict_with_prefix = RevisionLexicalFacts.new(
          revision,
          include_code_tokens: true,
          include_prefix_code_tokens: true,
        )

        strict.complete.should be_false
        strict.scopes.should be_empty
        strict.code_token_at(0_i64, 1_i64).should be_nil
        strict_with_prefix.complete.should be_false
        strict_with_prefix.scopes.should be_empty
        strict_with_prefix.code_token_at(0_i64, 1_i64).should be_nil
        AdamasV2.revision_lexical_facts_scope_snapshot(strict).should eq(
          AdamasV2.revision_lexical_facts_scope_snapshot(strict_with_prefix)
        )
      end
    end

    it "keeps malformed symbol-like bangs and incomplete literal scopes out of strict code facts" do
      marker = AdamasV2.revision_lexical_facts_scope_marker
      cases = {
        {":!", "operator-symbol-like-bang"},
        {":!true\n\"unfinished", "bang-before-incomplete-literal"},
        {"value = \"inside " + marker + ":!} after\"\n", "interpolated-operator-symbol-like-bang"},
      }

      cases.each do |entry|
        source, label = entry
        revision = AdamasV2.revision_lexical_facts_scope_revision(source, label)
        strict = RevisionLexicalFacts.new(revision, include_code_tokens: true)
        strict_with_prefix = RevisionLexicalFacts.new(
          revision,
          include_code_tokens: true,
          include_prefix_code_tokens: true,
        )

        strict.complete.should be_false
        strict.scopes.should be_empty
        strict_with_prefix.complete.should be_false
        strict_with_prefix.scopes.should be_empty
        AdamasV2.revision_lexical_facts_scope_snapshot(strict).should be_empty
        AdamasV2.revision_lexical_facts_scope_snapshot(strict_with_prefix).should be_empty

        bang_start = source.index("!").not_nil!.to_i64
        strict.code_token_at(bang_start, bang_start + 1_i64).should be_nil
        strict_with_prefix.code_token_at(bang_start, bang_start + 1_i64).should be_nil
      end
    end

    it "starts control blocks at each scope boundary and preserves postfix if" do
      marker = AdamasV2.revision_lexical_facts_scope_marker
      source = "value = one if other\nvalue = \"" + marker + "if flag\n  one if other\nend}\"\n"
      revision = AdamasV2.revision_lexical_facts_scope_revision(source, "scope-control-opener")
      facts = RevisionLexicalFacts.new(revision)

      facts.complete.should be_true
      facts.scopes.size.should eq(2)

      index = NamedCallArgumentsSourceIndex.new(revision)
      index.complete?.should be_true
      if_spans = index.keyword_spans("if").not_nil!
      if_spans.map(&.start_byte).should eq([
        source.index("if other").not_nil!.to_i64,
        source.index("if flag").not_nil!.to_i64,
        source.rindex("if other").not_nil!.to_i64,
      ])
      end_spans = index.keyword_spans("end").not_nil!
      end_spans.size.should eq(1)
      end_spans.first.start_byte.should eq(source.index("end}").not_nil!.to_i64)
    end
  end
end
