require "json"
require "../../src/adamas_v2"

private def projection_revision(fixture : JSON::Any) : AdamasV2::SourceRevision
  unit = AdamasV2::SourceUnitKey.new("lexer-candidate", "mem://lexer-slice", "root")
  fields = fixture.as_h
  if encoded = fields["source_bytes"]?
    bytes = Bytes.new(encoded.as_a.size)
    encoded.as_a.each_with_index do |byte, index|
      bytes[index] = byte.as_i.to_u8
    end
    AdamasV2::SourceRevision.capture(unit, bytes)
  else
    AdamasV2::SourceRevision.capture(unit, fields["source"].as_s.to_slice)
  end
end

private def write_range(json : JSON::Builder, start_byte : Int64, end_byte : Int64) : Nil
  json.array do
    json.number(start_byte)
    json.number(end_byte)
  end
end

fixture_path = ARGV[0]? || "spec/frontend/fixtures/lexer_slice.json"
fixtures = JSON.parse(File.read(fixture_path))

output = JSON.build do |json|
  json.object do
    json.field "schema", 1
    json.field "candidate", "AdamasV2"
    json.field "cases" do
      json.array do
        fixtures["cases"].as_a.each do |fixture|
          revision = projection_revision(fixture)
          result = AdamasV2::Lexer.new(revision).lex
          json.object do
            json.field "name", fixture["name"].as_s
            json.field "status", result.status.to_s
            json.field "eof" do
              write_range(json, result.eof.start_byte, result.eof.end_byte)
            end
            json.field "items" do
              json.array do
                result.items.each do |item|
                  json.object do
                    case item
                    when AdamasV2::LexToken
                      json.field "kind", "token"
                      json.field "token", item.kind.to_s
                      json.field "text", item.value
                    when AdamasV2::LexTrivia
                      json.field "kind", "trivia"
                      json.field "trivia", item.kind.to_s
                      json.field "text", String.new(item.raw_bytes(revision))
                    when AdamasV2::LexUnsupported
                      json.field "kind", "unsupported"
                      json.field "unsupported", item.kind.to_s
                      json.field "text", String.new(item.raw_bytes(revision))
                    when AdamasV2::LexError
                      json.field "kind", "error"
                      json.field "code", item.diagnostic.code.to_s
                      json.field "message", item.diagnostic.message
                      json.field "text", String.new(item.raw_bytes(revision))
                    end
                    json.field "range" do
                      write_range(json, item.span.start_byte, item.span.end_byte)
                    end
                  end
                end
              end
            end
            json.field "raw_ledger" do
              json.array do
                result.raw_ledger.each do |range|
                  write_range(json, range.start_byte, range.end_byte)
                end
              end
            end
            if invalid = result.invalid_encoding
              json.field "covered_raw_range" do
                write_range(json, invalid.covered_raw_range.start_byte, invalid.covered_raw_range.end_byte)
              end
              json.field "offending_range" do
                write_range(json, invalid.diagnostic.offending_range.start_byte, invalid.diagnostic.offending_range.end_byte)
              end
            end
            json.field "roundtrip_bytes" do
              json.array do
                result.reconstruct(revision).each { |byte| json.number(byte.to_i) }
              end
            end
          end
        end
      end
    end
  end
end
puts output
