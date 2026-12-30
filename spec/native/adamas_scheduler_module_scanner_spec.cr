require "../support/hosted_cleanup"

private MODULE_SCANNER_FIXTURES   = File.join(__DIR__, "fixtures/hosted_scheduler/module_scanner")
private HOSTED_SCHEDULER_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

# In addition to fixed C expectations, take the end offset from the
# production lexer over a second corpus. Keep every case within one read.
private def module_scanner_client : String
  unit = AdamasV2::SourceUnitKey.new("scanner-oracle", "mem://scanner/comments", "root")
  cases = String.build do |io|
    {"", " ", "é", "a#b", "1234567890"}.each do |body|
      {"\r\n0", "\n0", "\0z", ""}.each do |tail|
        source = "x ##{body}#{tail}"
        revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
        items = AdamasV2::Lexer.new(revision).lex.items
        comment = items.select(AdamasV2::LexTrivia).find(&.kind.comment?).not_nil!
        comment.span.start_byte.should eq(2)
        stop = comment.span.end_byte
        if tail.starts_with?('\0')
          span = items.select(AdamasV2::LexUnsupported).first.span
          # The lexer assigns the entire unsupported suffix to this item.
          {span.start_byte, span.end_byte}.should eq({stop, source.bytesize})
        end
        io << "    check_case((const unsigned char[]){" << source.bytes.join(",") << "}, "
        io << source.bytesize << ", 2, " << stop << ");\n"
      end
    end
  end
  template = File.read(File.join(MODULE_SCANNER_FIXTURES, "main.c"))
  template.should contain("/* Lexer controls */")
  template.sub("/* Lexer controls */", cases)
end

describe "imported borrowed byte scanner" do
  {"debug", "release"}.each do |mode|
    it "keeps line-comment byte offsets across the native and replay paths without heap traffic in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(MODULE_SCANNER_FIXTURES, "main.adm")),
        module_scanner_client,
        modules: {"scanner.adm" => File.read(File.join(MODULE_SCANNER_FIXTURES, "scanner.adm"))},
        scheduler_selectors: [] of Int32, replay: true, compare_native: true,
        interposer: File.join(HOSTED_SCHEDULER_FIXTURES, "heap_observe.c"))
    end
  end
end
