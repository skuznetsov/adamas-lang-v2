require "../support/hosted_cleanup"

private OWNED_CURSOR_FIXTURES = File.join(__DIR__, "fixtures/hosted_owned_cursor")

describe "hosted native owned cursor cleanup" do
  {"debug", "release"}.each do |mode|
    {"c", "cpp"}.each do |extension|
      it "preserves cursor outcomes and effects from #{extension} in #{mode}" do
        AdamasV2::SpecSupport::HostedCleanup.check(mode, extension,
          File.read(File.join(OWNED_CURSOR_FIXTURES, "cursor.adm")),
          File.read(File.join(OWNED_CURSOR_FIXTURES, "witness.c")))
      end
    end
  end
end
