require "option_parser"
require "./host"

private def publish(path : String, bytes : Bytes)
  temp = File.tempfile("adamas-kernel", ".elf", dir: File.dirname(path))
  begin
    temp.write(bytes)
    temp.close
    File.link(temp.path, path) # Exclusive publication, including dangling links.
  ensure
    temp.close
    temp.delete
  end
end

begin
  verify_only = false
  output = nil.as(String?)
  check = nil.as(String?)
  OptionParser.parse do |options|
    options.banner = "Usage: test_arm64_guest.sh [--verify-only] [--output ELF | --check-elf ELF]"
    options.on("--verify-only", "Check the linked image without starting a VM") { verify_only = true }
    options.on("--output ELF", "Save the verified image at a new path") { |path| output = path }
    options.on("--check-elf ELF", "Compare a saved image with a fresh build before use") { |path| check = path }
    options.on("--help", "Show usage") { puts options; exit }
  end
  raise ArgumentError.new("unexpected arguments") unless ARGV.empty?
  raise ArgumentError.new("choose either --output or --check-elf") if check && output
  work = File.tempname("adamas-guest", nil)
  Dir.mkdir(work, 0o700)
  begin
    image = AdamasV2::Arm64Guest.build(work)
    bytes = image.elf
    if path = check
      File.open(path) do |file|
        raise ArgumentError.new("unexpected ELF size") unless file.size == image.elf.size
        bytes = Bytes.new(image.elf.size)
        file.read_fully(bytes)
        raise ArgumentError.new("unexpected ELF size") if file.read_byte
      end
    end
    code = image.verified_code(bytes)
    report = image.boot(work, bytes) unless verify_only
    output.try { |path| publish(path, bytes) }
    puts({status: verify_only ? "verified" : "booted", target: AdamasV2::Arm64Guest::TARGET,
          elf_sha256: Digest::SHA256.hexdigest(bytes), elf_bytes: bytes.size, rx_bytes: code.size,
          run_bytes: image.proof.memory.run_bytes, heap_peak_bytes: image.proof.heap.not_nil!.peak_bytes,
          fault_run_bytes: image.fault_proof.memory.run_bytes, fault_heap_peak_bytes: image.fault_proof.heap.not_nil!.peak_bytes,
          svc_run_bytes: image.svc_proof.memory.run_bytes, svc_heap_peak_bytes: image.svc_proof.heap.not_nil!.peak_bytes,
          no_alloc: "proved", no_alloc_scope: "guest_entry_through_hvc", exits: report.try(&.exits) || [] of JSON::Any,
          faults: report.try(&.faults) || [] of JSON::Any,
          services: report.try(&.services) || [] of JSON::Any}.to_json)
  ensure
    FileUtils.rm_r(work)
  end
rescue error
  STDERR.puts "arm64-guest: #{error.message}"
  exit 1
end
