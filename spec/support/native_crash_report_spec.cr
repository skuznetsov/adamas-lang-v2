require "spec"
require "file_utils"
require "./native_crash_report"

{% if flag?(:darwin) %}
  module AdamasV2::SpecSupport::NativeCrashReport
    def self.clean_in_test_home(executable : String, pid : Int64, started : Time, home : String,
                                monotonic : -> Time::Instant, &pause : Time::Span -> Nil) : Nil
      clean(executable, pid, started, home, LibC.getuid.to_s, monotonic, &pause)
    end
  end
{% end %}

# Keep assertion locations outside the macro that registers the Darwin example.
private def check_delayed_crash_report_cleanup : Nil
  home = File.tempname("adamas-crash-report-test-", nil)
  Dir.mkdir(home, 0o700)
  begin
    reports = File.join(home, "Library/Logs/DiagnosticReports")
    Dir.mkdir_p(reports)
    executable = File.join(File.realpath(home), "program")
    File.touch(executable)
    pid = 123_i64
    started = Time.utc(2025, 1, 1)
    identity = {pid: pid, parentPid: Process.pid, procName: "program", procPath: executable}
    stale = File.join(reports, "program-stale.ips")
    wrong_pid = File.join(reports, "program-wrong-pid.ips")
    delayed = File.join(reports, "program-delayed.ips")
    File.write(stale, "{}\n#{identity.to_json}")
    File.touch(stale, started - 1.second)
    File.write(wrong_pid, "{}\n#{identity.merge(pid: pid + 1).to_json}")
    File.touch(wrong_pid, started + 1.second)

    clock_start = Time.instant
    elapsed = 0.milliseconds
    clock = -> { clock_start + elapsed }
    AdamasV2::SpecSupport::NativeCrashReport.clean_in_test_home(executable, pid, started, home, clock) do |interval|
      elapsed += interval
      raise "cleanup exceeded the bounded wait" if elapsed >= 5500.milliseconds
      if elapsed == 4050.milliseconds
        File.write(delayed, "{}\n#{identity.to_json}")
        File.touch(delayed, started + 1.second)
      end
    end

    elapsed.total_milliseconds.should eq(4050)
    Dir.children(reports).sort.should eq(["program-stale.ips", "program-wrong-pid.ips"])
  ensure
    FileUtils.rm_rf(home)
  end
end

describe AdamasV2::SpecSupport::NativeCrashReport do
  {% if flag?(:darwin) %}
    it "removes a delayed owned report and preserves unrelated reports" do
      check_delayed_crash_report_cleanup
    end
  {% end %}

  describe ".matches_executable_path?" do
    it "accepts the exact canonical executable path" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/private/tmp/runner-123/program",
        "/private/tmp/runner-123/program"
      ).should be_true
    end

    it "accepts one masked directory below a literal absolute prefix" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/private/tmp/*/program",
        "/private/tmp/runner-123/program"
      ).should be_true
    end

    it "accepts a mask hiding multiple directories below the same prefix" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/private/tmp/*/program",
        "/private/tmp/adamas-frontier-diagnostics/report-probe/program"
      ).should be_true
    end

    it "binds a ReportCrash account-home path to the canonical owner home" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/Users/USER/Library/Caches/*/program",
        "/System/Volumes/Data/Users/sergey/Library/Caches/com.example/cache/program",
        "/System/Volumes/Data/Users/sergey"
      ).should be_true
    end

    it "binds a broad account-home mask to the canonical owner home" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/Users/USER/*/program",
        "/System/Volumes/Data/Users/sergey/Library/Caches/com.example/cache/program",
        "/System/Volumes/Data/Users/sergey"
      ).should be_true
    end

    it "accepts an unmasked account-home path only after exact home substitution" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/Users/USER/Library/Caches/com.example/program",
        "/System/Volumes/Data/Users/sergey/Library/Caches/com.example/program",
        "/System/Volumes/Data/Users/sergey"
      ).should be_true
    end

    it "rejects an executable in a cousin directory of the owner home" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/Users/USER/*/program",
        "/System/Volumes/Data/Users/sergey-cousin/cache/program",
        "/System/Volumes/Data/Users/sergey"
      ).should be_false
    end

    it "rejects a lookalike account-home prefix" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/Users/USER2/*/program",
        "/System/Volumes/Data/Users/sergey/Library/Caches/cache/program",
        "/System/Volumes/Data/Users/sergey"
      ).should be_false
    end

    it "preserves the external-volume redaction pattern" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/Volumes/VOLUME/*/program",
        "/Volumes/ExternalDisk/runner-123/program"
      ).should be_true
    end

    it "rejects a masked path with a different literal prefix" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/private/var/*/program",
        "/private/tmp/runner-123/program"
      ).should be_false
    end

    it "requires the literal prefix to end at a path boundary" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/private/tmp/*/program",
        "/private/tmp-other/runner-123/program"
      ).should be_false
    end

    it "rejects a mask followed by another literal intermediate directory" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/private/tmp/*/nested/program",
        "/private/tmp/runner-123/nested/program"
      ).should be_false
    end

    it "requires the mask to hide at least one directory" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/private/tmp/*/program",
        "/private/tmp/program"
      ).should be_false
    end

    it "rejects a different executable basename" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/private/tmp/*/other",
        "/private/tmp/runner-123/program"
      ).should be_false
    end

    it "rejects a mask embedded in a path component" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/private/tmp/run*ner/program",
        "/private/tmp/runner/program"
      ).should be_false
    end

    it "rejects a multi-character mask" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/private/tmp/**/program",
        "/private/tmp/runner/program"
      ).should be_false
    end

    it "rejects more than one masked directory" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/private/*/*/program",
        "/private/tmp/runner/program"
      ).should be_false
    end

    it "rejects relative and malformed absolute paths" do
      matcher = AdamasV2::SpecSupport::NativeCrashReport
      matcher.matches_executable_path?("private/tmp/*/program", "/private/tmp/runner/program").should be_false
      matcher.matches_executable_path?("/private/tmp//*/program", "/private/tmp/runner/program").should be_false
      matcher.matches_executable_path?("/private/tmp/*/../program", "/private/tmp/runner/program").should be_false
    end

    it "does not overlap external-volume redaction with non-volume paths" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/Volumes/VOLUME/*/program",
        "/private/tmp/runner-123/program"
      ).should be_false
    end

    it "does not confuse a literal volume path with the redacted volume pattern" do
      AdamasV2::SpecSupport::NativeCrashReport.matches_executable_path?(
        "/Volumes/VOLUME/runner-123/program",
        "/Volumes/ExternalDisk/runner-123/program"
      ).should be_false
    end
  end
end
