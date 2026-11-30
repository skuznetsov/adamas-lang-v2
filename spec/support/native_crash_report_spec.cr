require "spec"
require "./native_crash_report"

describe AdamasV2::SpecSupport::NativeCrashReport do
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
