require "./image"

module AdamasV2
  class Arm64Guest
    # Each input gets a new VM. Include the last valid positive seed,
    # overflow in the parent, overflow in the worker and typed failures.
    CASES = {
      {20, 0, 42}, {0, 0, 2}, {-7, 0, -6}, {Int32::MIN, 0, Int32::MIN + 1},
      {1_073_741_822, 0, 2_147_483_646}, {1_073_741_823, 8, 0}, {Int32::MAX, 8, 0},
    }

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

    def boot(work : String, bytes : Bytes) : Array(JSON::Any)
      code = verified_code(bytes)
      host = Arm64Guest.build_host(work, code.size)
      exits = [] of JSON::Any
      CASES.each do |seed, status, value|
        output = IO::Memory.new
        result = Process.run(host, [seed.to_s], input: IO::Memory.new(code), output: output, error: Process::Redirect::Inherit)
        raise "Hypervisor.framework boot failed for #{seed} (#{result})" unless result.success?
        data = JSON.parse(output.to_s)
        unless data["status"].as_i == status && data["value"].as_i == value &&
               data["detail"].as_i == 0 && data["cleanup"].as_i == 0 &&
               data["el"].as_i == 1 && data["sp"].as_i == 0x80000 &&
               data["pc"].as_i == BASE + BOOT_BYTES && data["esr"].as_i == 0x5a000ada
          raise "unexpected guest result for #{seed}: #{data}"
        end
        data.as_h["seed"] = JSON::Any.new(seed.to_i64)
        exits << data
      end
      exits
    end
  end
end
