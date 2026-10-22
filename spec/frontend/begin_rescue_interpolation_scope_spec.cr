require "../spec_helper"

module AdamasV2
  def self.begin_rescue_scope_revision(source : String, label : String) : SourceRevision
    SourceRevision.capture(
      SourceUnitKey.new(
        "begin-rescue-interpolation-scope-spec",
        "mem://begin-rescue-interpolation-scope/#{label}",
        "root"
      ),
      source.to_slice
    )
  end

  def self.begin_rescue_scope_interpolation_open : String
    String.build { |builder| builder << '#' << '{' }
  end

  def self.begin_rescue_scope_keyword_starts(index : ExceptionHandlerSourceIndex, spelling : String) : Array(Int64)
    index.keyword_spans(spelling).not_nil!.map(&.start_byte)
  end

  describe ExceptionHandlerSourceIndex do
    it "keeps outer and interpolation Begin/rescue/end facts in their own lexical scopes" do
      interpolation_open = AdamasV2.begin_rescue_scope_interpolation_open
      source = "def run\n" +
               "  begin\n" +
               "    value = \"begin rescue end " + interpolation_open + "begin\n" +
               "      text = \"begin rescue end\"\n" +
               "      protected_work # begin rescue end }\n" +
               "    rescue InnerFault\n" +
               "      inner_recover\n" +
               "    end} begin rescue end\"\n" +
               "    outer_work # begin rescue end }\n" +
               "  rescue OuterFault\n" +
               "    outer_recover\n" +
               "  end\n" +
               "end\n"
      revision = AdamasV2.begin_rescue_scope_revision(source, "outer-and-inner")
      index = ExceptionHandlerSourceIndex.new(revision)

      index.source_inventory_complete?.should be_true
      index.begin_keyword_spans.should_not be_nil

      outer_begin = source.byte_index("  begin\n").not_nil!.to_i64 + 2
      inner_begin = source.byte_index(interpolation_open + "begin\n").not_nil!.to_i64 + interpolation_open.bytesize.to_i64
      inner_rescue = source.byte_index("    rescue InnerFault").not_nil!.to_i64 + 4
      outer_rescue = source.byte_index("  rescue OuterFault").not_nil!.to_i64 + 2
      inner_end = source.byte_index("    end} begin rescue end").not_nil!.to_i64 + 4
      outer_end = source.byte_index("  end\n").not_nil!.to_i64 + 2
      method_end = source.bytesize.to_i64 - "end\n".bytesize.to_i64

      AdamasV2.begin_rescue_scope_keyword_starts(index, "begin").should eq([outer_begin, inner_begin])
      AdamasV2.begin_rescue_scope_keyword_starts(index, "rescue").should eq([inner_rescue, outer_rescue])
      AdamasV2.begin_rescue_scope_keyword_starts(index, "end").should eq([inner_end, outer_end, method_end])

      index.begin_keyword_spans.not_nil!.each do |span|
        index.includes_begin_token?(span).should be_true
        index.keyword_at?(span, "begin").should be_true
      end
    end

    it "does not turn keyword spellings in text or comments into Begin/rescue/end facts" do
      source = "value = \"begin rescue end\"\n" +
               "# begin rescue end }\n"
      index = ExceptionHandlerSourceIndex.new(AdamasV2.begin_rescue_scope_revision(source, "lookalikes-only"))

      index.source_inventory_complete?.should be_true
      index.begin_keyword_spans.not_nil!.should be_empty
      index.keyword_spans("rescue").not_nil!.should be_empty
      index.keyword_spans("end").not_nil!.should be_empty
    end

    it "withholds all marker facts when an interpolation scope is unterminated" do
      interpolation_open = AdamasV2.begin_rescue_scope_interpolation_open
      source = "def run\n  value = \"prefix " + interpolation_open +
               "begin\n    protected_work\n  rescue InnerFault\n    recover\n"
      index = ExceptionHandlerSourceIndex.new(AdamasV2.begin_rescue_scope_revision(source, "unterminated-interpolation"))

      index.source_inventory_complete?.should be_false
      index.begin_keyword_spans.should be_nil
      index.keyword_spans("rescue").should be_nil
      index.keyword_spans("end").should be_nil
    end
  end
end
