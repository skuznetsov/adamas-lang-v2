require "../../src/adamas_v2"
require "../../src/adamas_v2/native/freestanding_kernel_compiler"

unless ARGV.size == 1 && File.extname(ARGV.first) == ".adm"
  STDERR.puts "usage: emit_kernel KERNEL.adm"
  exit 2
end

source_path = File.expand_path(ARGV.first)
begin
  source = File.read(source_path)
rescue error : File::Error
  STDERR.puts error.message
  exit 1
end

key = AdamasV2::SourceUnitKey.new("freestanding", source_path, "root")
revision = AdamasV2::SourceRevision.capture(key, source.to_slice)
case result = AdamasV2::FreestandingKernelCompiler.emit(revision)
when String
  STDOUT.print result
when AdamasV2::NativeDiagnostic
  STDERR.puts "#{source_path}: #{result.code}: #{result.message}"
  exit 1
end
