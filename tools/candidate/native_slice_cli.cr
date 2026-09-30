require "json"
require "option_parser"
require "../../src/adamas_v2"

options = {
  "source"             => "",
  "output-dir"         => "",
  "toolchain-manifest" => File.expand_path("../../tools/native/toolchain-manifest.json", __DIR__),
  "target"             => "",
  "mode"               => "debug",
  "harness"            => "false",
}

begin
  OptionParser.parse do |parser|
    parser.banner = "Usage: native_slice_cli --source PATH --output-dir PATH --target TRIPLE [--mode debug|release] [--harness]"
    parser.on("--source PATH", "Source bytes to compile") { |value| options["source"] = value }
    parser.on("--output-dir PATH", "Fresh output directory to publish") { |value| options["output-dir"] = value }
    parser.on("--toolchain-manifest PATH", "Native toolchain manifest") { |value| options["toolchain-manifest"] = value }
    parser.on("--target TRIPLE", "Exact target declared in the native manifest") { |value| options["target"] = value }
    parser.on("--mode MODE", "debug or release") { |value| options["mode"] = value }
    parser.on("--harness", "Emit the test-only tagged outcome harness") { options["harness"] = "true" }
    parser.on("-h", "--help", "Show this help") do
      puts parser
      exit 0
    end
  end

  unless !options["source"].empty? && !options["output-dir"].empty? && !options["target"].empty?
    raise ArgumentError.new("--source, --output-dir, and --target are required")
  end

  source_path = File.expand_path(options["source"])
  source_text = File.read(source_path)
  bytes = source_text.to_slice
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("native-cli", source_path, File.expand_path(".")),
    bytes
  )
  result = AdamasV2::NativeSliceCompiler.new(options["toolchain-manifest"]).compile(
    revision,
    options["output-dir"],
    options["target"],
    options["mode"],
    options["harness"] == "true"
  )

  puts(JSON.build do |json|
    json.object do
      json.field "success", result.success?
      json.field "executable_path", result.executable_path
      json.field "diagnostic", result.diagnostic.try(&.message)
    end
  end)
  exit(result.success? ? 0 : 1)
rescue error : Exception
  puts(JSON.build do |json|
    json.object do
      json.field "success", false
      json.field "executable_path", nil
      json.field "diagnostic", error.message || "native candidate failed"
    end
  end)
  exit 2
end
