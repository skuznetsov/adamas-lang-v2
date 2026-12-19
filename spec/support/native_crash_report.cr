require "json"
require "system/user"

module AdamasV2::SpecSupport::NativeCrashReport
  def self.matches_executable_path?(reported_path : String, executable : String,
                                    canonical_owner_home : String? = nil) : Bool
    return false unless reported_path.starts_with?("/") && executable.starts_with?("/")
    return true if reported_path == executable

    path = reported_path
    if canonical_owner_home
      owner_alias = "/Users/USER"
      canonical_path = Path.posix(canonical_owner_home)
      valid_canonical = canonical_owner_home.starts_with?("/") && canonical_owner_home != "/" &&
                        !canonical_owner_home.includes?('*') &&
                        canonical_path.normalize.to_s == canonical_owner_home
      if valid_canonical && executable.starts_with?("#{canonical_owner_home}/") &&
         reported_path.starts_with?("#{owner_alias}/")
        path = "#{canonical_owner_home}#{reported_path.byte_slice(owner_alias.bytesize)}"
        return true if path == executable
      end
    end

    actual = Path.posix(executable)
    name = actual.basename
    return false if name.empty? || name.includes?('*') || actual.normalize.to_s != executable

    suffix = "/*/#{name}"
    return false unless path.ends_with?(suffix)
    prefix = path.byte_slice(0, path.bytesize - suffix.bytesize)
    return false if prefix.empty? || prefix.includes?('*') || Path.posix(prefix).normalize.to_s != prefix

    # ReportCrash can also redact the volume name itself.
    return true if prefix == "/Volumes/VOLUME" && executable.starts_with?("/Volumes/")

    directory = "#{prefix}/"
    # The mask stands for all hidden directories between the prefix and the executable.
    executable.starts_with?(directory) && executable.byte_slice(directory.bytesize).includes?('/')
  end

  def self.run(executable : String,
               output : Process::Redirect | IO = Process::Redirect::Close,
               error : Process::Redirect | IO = Process::Redirect::Close,
               args : Enumerable(String)? = nil) : Process::Status
    {% if flag?(:darwin) %}
      # ReportCrash can suppress repeated crashes under one executable name.
      # Give each probe its own basename within the caller's scratch directory.
      probe = File.tempfile("adamas-spec-trap-", nil, dir: File.dirname(executable))
      probe_path = probe.path
      probe.close
      File.copy(executable, probe_path)
      executable = probe_path
    {% end %}

    started = Time.utc
    child = Process.new(executable, args: args, output: output, error: error)
    pid = child.pid
    status = child.wait
    {% if flag?(:darwin) %}
      clean(executable, pid, started) if status.signal_exit?
    {% end %}
    status
  ensure
    {% if flag?(:darwin) %}
      File.delete?(probe_path) if probe_path
    {% end %}
  end

  {% if flag?(:darwin) %}
    private WAIT_SECONDS = {{ read_file("#{__DIR__}/native_crash_report_wait_seconds.txt").strip.to_i }}

    private struct ReportIdentity
      include JSON::Serializable

      getter pid : Int64
      @[JSON::Field(key: "parentPid")]
      getter parent_pid : Int64
      @[JSON::Field(key: "procName")]
      getter name : String
      @[JSON::Field(key: "procPath")]
      getter path : String
    end

    private def self.clean(executable : String, pid : Int64, started : Time) : Nil
      owner = System::User.find_by?(id: LibC.getuid.to_s)
      return unless owner
      # ReportCrash uses the account's home, even under the private test HOME.
      clean(executable, pid, started, owner.home_directory, owner.id, ->{ Time.instant }) do |interval|
        sleep interval
      end
    end

    private def self.clean(executable : String, pid : Int64, started : Time,
                           owner_home : String, owner_id : String, monotonic : -> Time::Instant,
                           &pause : Time::Span -> Nil) : Nil
      directory = File.join(owner_home, "Library/Logs/DiagnosticReports")
      return unless Dir.exists?(directory)

      canonical_owner_home = File.realpath(owner_home)
      executable = File.realpath(executable)
      name = File.basename(executable)
      deadline = monotonic.call + WAIT_SECONDS.seconds
      loop do
        Dir.glob(File.join(directory, "#{name}-*.ips")) do |path|
          info = File.info?(path, follow_symlinks: false)
          next unless info && info.file? && info.owner_id == owner_id && info.modification_time >= started
          if matches?(path, executable, name, pid, canonical_owner_home) && File.delete?(path)
            return
          end
        end
        break if monotonic.call >= deadline
        yield 50.milliseconds
      end
    end

    private def self.matches?(path : String, executable : String, name : String, pid : Int64,
                              canonical_owner_home : String) : Bool
      report = File.open(path) do |file|
        file.gets # The first line contains crash-report metadata.
        ReportIdentity.from_json(file)
      end
      # The child PID, parent PID, and time bind even reports with redacted paths.
      path_matches = matches_executable_path?(report.path, executable, canonical_owner_home)
      path_matches && report.name == name && report.pid == pid && report.parent_pid == Process.pid
    rescue File::Error | JSON::ParseException | JSON::SerializableError
      false # ReportCrash can still be writing the file.
    end
  {% end %}
end
