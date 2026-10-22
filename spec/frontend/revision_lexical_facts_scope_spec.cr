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
