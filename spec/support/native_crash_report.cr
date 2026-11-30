require "json"
require "system/user"

module AdamasV2::SpecSupport::NativeCrashReport
  def self.run(executable : String,
               output : Process::Redirect | IO = Process::Redirect::Close,
               error : Process::Redirect | IO = Process::Redirect::Close) : Process::Status
    started = Time.utc
    child = Process.new(executable, output: output, error: error)
    pid = child.pid
    status = child.wait
    {% if flag?(:darwin) %}
      clean(executable, pid, started) if status.signal_exit?
    {% end %}
    status
  end

  {% if flag?(:darwin) %}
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
      directory = File.join(owner.home_directory, "Library/Logs/DiagnosticReports")
      return unless Dir.exists?(directory)

      executable = File.realpath(executable)
      name = File.basename(executable)
      deadline = Time.instant + 3.seconds
      loop do
        Dir.glob(File.join(directory, "#{name}-*.ips")) do |path|
          info = File.info?(path, follow_symlinks: false)
          next unless info && info.file? && info.owner_id == owner.id && info.modification_time >= started
          if matches?(path, executable, name, pid) && File.delete?(path)
            return
          end
        end
        break if Time.instant >= deadline
        sleep 50.milliseconds
      end
    end

    private def self.matches?(path : String, executable : String, name : String, pid : Int64) : Bool
      report = File.open(path) do |file|
        file.gets # The first line contains crash-report metadata.
        ReportIdentity.from_json(file)
      end
      # macOS redacts volume paths. The child PID, parent PID, and time still bind the report.
      path_matches = report.path == executable ||
                     (executable.starts_with?("/Volumes/") && report.path == "/Volumes/VOLUME/*/#{name}")
      path_matches && report.name == name && report.pid == pid && report.parent_pid == Process.pid
    rescue File::Error | JSON::ParseException | JSON::SerializableError
      false # ReportCrash can still be writing the file.
    end
  {% end %}
end
