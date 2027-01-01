require "./image"

module AdamasV2
  class Arm64Guest
    # Each input gets a new VM. Include the last valid positive seed,
    # overflow in the parent, overflow in the worker and typed failures.
    CASES = {
      {20, 0, 42}, {0, 0, 2}, {-7, 0, -6}, {Int32::MIN, 0, Int32::MIN + 1},
      {1_073_741_822, 0, 2_147_483_646}, {1_073_741_823, 8, 0}, {Int32::MAX, 8, 0},
    }

    # Mode, guest classification, expected EC, faulting instruction offset,
    # interrupted SP. These instructions are part of the verified boot page.
    FAULTS = {
      {1, "UndefinedInstruction", 0, 0x80, 0x80000},
      {2, "FloatingPointTrap", 7, 0x88, 0x80000},
      {3, "StackAlignment", 38, 0x94, 0x7fff8},
      {4, "DataAlignment", 37, 0xa4, 0x80000},
    }

    # Two consecutive returns in the same VM. Include both signed limits
    # of the composite service and an input whose second result stays zero.
    SERVICES = {
      {20, 21, 42}, {-7, -6, -12}, {-1, 0, 0},
      {-1_073_741_825, -1_073_741_824, Int32::MIN}, {1_073_741_822, 1_073_741_823, 2_147_483_646},
    }

    record Report, exits : Array(JSON::Any), faults : Array(JSON::Any), services : Array(JSON::Any)

    protected def self.build_host(work : String, rx_bytes : Int32) : String
      host = File.join(work, "hypervisor")
      sdk = JSON.parse(File.read(File.expand_path("../toolchain-manifest.json", __DIR__)))["sdk"]["path"].as_s
      args = ["clang", "-isysroot", sdk, "-DADAMAS_RX_BYTES=#{rx_bytes}"] + %w(-std=c11 -O2 -Wall -Wextra -Werror -framework Hypervisor) +
             [File.join(__DIR__, "hypervisor.c"), "-o", host]
      unless Process.run("/usr/bin/xcrun", args, error: Process::Redirect::Inherit).success?
        raise "building the Apple Silicon VM host failed"
      end
      sign = ["--force", "--sign", "-", "--entitlements", File.join(__DIR__, "hypervisor.entitlements"), host]
      unless Process.run("/usr/bin/codesign", sign, error: Process::Redirect::Inherit).success?
        raise "signing the temporary VM host failed"
      end
      host
    end

    private def run_vm(host : String, code : Bytes, args : Array(String), expected_exit = 0) : JSON::Any
      output = IO::Memory.new
      result = Process.run(host, args, input: IO::Memory.new(code), output: output, error: Process::Redirect::Inherit)
      raise "Hypervisor.framework boot failed for #{args} (#{result})" unless result.normal_exit? && result.exit_code == expected_exit
      data = JSON.parse(output.to_s)
      unless data["detail"].as_i == 0 && data["cleanup"].as_i == 0 && data["el"].as_i == 1
        raise "unexpected guest state: #{data}"
      end
      data
    end

    def boot(work : String, bytes : Bytes) : Report
      code = verified_code(bytes)
      host = Arm64Guest.build_host(work, code.size)
      exits = [] of JSON::Any
      CASES.each do |seed, status, value|
        data = run_vm(host, code, [seed.to_s])
        unless data["status"].as_i == status && data["value"].as_i == value &&
               data["sp"].as_i == 0x80000 && data["pc"].as_i == BASE + 0x40 &&
               data["esr"].as_i == 0x5a000ada
          raise "unexpected guest result for #{seed}: #{data}"
        end
        data.as_h["seed"] = JSON::Any.new(seed.to_i64)
        exits << data
      end
      faults = [] of JSON::Any
      FAULTS.each do |kind, name, ec, offset, sp|
        data = run_vm(host, code, ["20", kind.to_s], expected_exit: 2)
        esr = data["fault_esr"].as_i64
        unless data["status"].as_i == 0 && data["value"].as_i == kind &&
               data["pc"].as_i == BASE + 0x148 && data["esr"].as_i == 0x5a000adb &&
               data["sp"].as_i == 0x60000 && data["fault_sp"].as_i == sp &&
               data["fault_elr"].as_i64 == BASE + offset && (data["fault_spsr"].as_i64 & 0x1003df) == 0x3c5 &&
               ((esr >> 26) & 63) == ec && (esr & 0x02000000) != 0
          raise "unexpected #{name} report: #{data}"
        end
        # Only the data probe requires a valid FAR. Verify DFSC, write and FnV.
        if ec == 37 && ((esr & 0x47f) != 0x61 || data["fault_far"].as_i64 != 0x7fff1)
          raise "unexpected data abort: #{data}"
        end
        data.as_h["fault"] = JSON::Any.new(name)
        data.as_h["far_valid"] = JSON::Any.new(ec == 37)
        faults << data
      end
      services = [] of JSON::Any
      SERVICES.each do |seed, first, result|
        data = run_vm(host, code, [seed.to_s, "5"])
        unless data["status"].as_i == 0 && data["first"].as_i == first && data["value"].as_i == result &&
               data["sp"].as_i == 0x7fff0 && data["pc"].as_i == BASE + 0x1a4 && data["esr"].as_i == 0x5a000ade &&
               data["svc_esrs"].as_a.map(&.as_i64) == [0x56001234, 0x56009234] &&
               data["svc_elrs"].as_a.map(&.as_i64) == [BASE + 0x194, BASE + 0x1a0] &&
               data["svc_spsrs"].as_a.map(&.as_i64) == [0x600003c5, 0x900003c5_i64]
          raise "unexpected SVC return for #{seed}: #{data}"
        end
        data.as_h["seed"] = JSON::Any.new(seed.to_i64)
        services << data
      end
      Report.new(exits, faults, services)
    end
  end
end
