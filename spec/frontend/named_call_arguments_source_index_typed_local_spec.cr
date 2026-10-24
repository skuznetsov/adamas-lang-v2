require "../spec_helper"

private def typed_local_index_revision(source : String, name : String) : AdamasV2::SourceRevision
  AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("named-call-typed-local-index", "mem://named-call-typed-local-index/#{name}", "root"),
    source.to_slice
  )
end

module AdamasV2
  describe "named-call source indexing for contextual typed locals" do
    it "frames contextual targets at a lexical scope start without weakening failure on incomplete source" do
      {"type : Int32 = 1\n", "for : Int32=1\n"}.each_with_index do |source, index|
        revision = typed_local_index_revision(source, "root-target-#{index}")
        lexical = RevisionLexicalFacts.new(revision, include_code_tokens: true)
        lexical.complete.should be_true, source
        source_index = NamedCallArgumentsSourceIndex.new(revision)
        source_index.complete?.should be_true, source
      end

      lexically_incomplete = typed_local_index_revision("text = \"unterminated\n", "unclosed-literal")
      RevisionLexicalFacts.new(lexically_incomplete, include_code_tokens: true).complete.should be_false
      NamedCallArgumentsSourceIndex.new(lexically_incomplete).complete?.should be_false

      delimiter_incomplete = typed_local_index_revision("type : Int32 = (\n", "unclosed-expression")
      RevisionLexicalFacts.new(delimiter_incomplete, include_code_tokens: true).complete.should be_true
      source_index = NamedCallArgumentsSourceIndex.new(delimiter_incomplete)
      source_index.complete?.should be_false
      source_index.calls.should be_empty
      source_index.occurrences.should be_empty
    end

    it "keeps adjacent contextual labels distinct from spaced typed-local declarations" do
      source = "consume(type: 1)\nconsume(type : Int32 = 1)\n"
      revision = typed_local_index_revision(source, "label-and-declaration")
      source_index = NamedCallArgumentsSourceIndex.new(revision)

      source_index.complete?.should be_true
      source_index.calls.size.should eq(2)
      occurrences = source_index.occurrences
      occurrences.size.should eq(1)
      occurrences.first.name.should eq("type")
      label_span = occurrences.first.name_span
      String.new(revision.bytes[label_span.start_byte.to_i...label_span.end_byte.to_i]).should eq("type")
      revision.bytes[label_span.end_byte.to_i].should eq(':'.ord.to_u8)
    end

    it "keeps a genuine if opener distinct from calls around named calls" do
      source = "if ready\n  consume(inside: 1)\nend\n"
      revision = typed_local_index_revision(source, "genuine-if-block")
      source_index = NamedCallArgumentsSourceIndex.new(revision)

      source_index.complete?.should be_true
      source_index.calls.map do |call|
        String.new(revision.bytes[call.name_span.start_byte.to_i...call.name_span.end_byte.to_i])
      end.should eq(["consume"])
      source_index.occurrences.map(&.name).should eq(["inside"])
    end
  end
end
