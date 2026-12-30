require "../support/hosted_cleanup"

private LOOP_FIXTURES = File.join(__DIR__, "fixtures/hosted_pending_fd")
private LOOP_STREAM   = File.read(File.join(LOOP_FIXTURES, "stream.adm"))

describe "hosted Adamas descriptor event loop" do
  {"debug", "release"}.each do |mode|
    {"c", "cpp"}.each do |extension|
      it "runs independent readers without host polling or resumption from #{extension} in #{mode}" do
        AdamasV2::SpecSupport::HostedCleanup.check(mode, extension, LOOP_STREAM,
          File.read(File.join(LOOP_FIXTURES, "event_loop.c")), pending: true)
      end
    end

    it "bounds each ready reader and shares one deadline across interruptions in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", LOOP_STREAM,
        File.read(File.join(LOOP_FIXTURES, "event_loop_interruptions.c")), pending: true)
    end

    it "isolates failed cancellations and retains combined work and cleanup errors in #{mode}" do
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", LOOP_STREAM,
        File.read(File.join(LOOP_FIXTURES, "event_loop_close.c")), pending: true)
    end

    it "runs the frame decoder on independent sockets with EOF at each byte in #{mode}" do
      source = File.read(File.join(__DIR__, "fixtures/hosted_owned_fd/frames.adm")).sub("read_bytes", "await_bytes")
      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", source,
        File.read(File.join(LOOP_FIXTURES, "event_loop_frames.c")), pending: true)
    end
  end

  {"poll", "clock_gettime_nsec_np"}.each do |name|
    it "reserves the event loop import #{name}" do
      source = LOOP_STREAM.sub("fun pump(", "fun #{name}(")
      AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "distinct hosted export name")
    end
  end
end
