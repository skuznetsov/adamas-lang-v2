require "digest/sha256"
require "json"

module CandidateSourceClosureTree
  private struct RunRow
    getter member : Member
    getter capture_status : String
    getter artifact_name : String?
    getter artifact_bytes : Int32?
    getter artifact_sha256 : String?
    getter parse_status : String?
    getter projection_status : String?

    def initialize(
      @member : Member,
      @capture_status : String,
      @artifact_name : String? = nil,
      @artifact_bytes : Int32? = nil,
      @artifact_sha256 : String? = nil,
      @parse_status : String? = nil,
      @projection_status : String? = nil,
    )
    end
  end

  struct CaptureSummary
    getter status : String
    getter member_count : Int32
    getter published_count : Int32
    getter artifact_bytes : Int64
    getter index_sha256 : String?
    getter probe_member : Member?
    getter parse_status : String?
    getter projection_status : String?
    getter artifact_sha256 : String?

    def initialize(
      @status : String,
      @member_count : Int32,
      @published_count : Int32,
      @artifact_bytes : Int64,
      @index_sha256 : String? = nil,
      @probe_member : Member? = nil,
      @parse_status : String? = nil,
      @projection_status : String? = nil,
      @artifact_sha256 : String? = nil,
    )
    end

    def to_json(json : JSON::Builder) : Nil
      json.object do
        json.field "status", @status
        json.field "member_count", @member_count
        json.field "published_count", @published_count
        json.field "artifact_bytes", @artifact_bytes
        optional_string(json, "index_sha256", @index_sha256)
        if member = @probe_member
          json.field "probe_member" do
            json.object do
              json.field "order", member.order
              json.field "path", member.path
              json.field "sha256", member.sha256
            end
          end
        else
          json.field "probe_member", nil
        end
        optional_string(json, "parse_status", @parse_status)
        optional_string(json, "projection_status", @projection_status)
        optional_string(json, "artifact_sha256", @artifact_sha256)
      end
    end

    private def optional_string(json : JSON::Builder, name : String, value : String?) : Nil
      if text = value
        json.field name, text
      else
        json.field name, nil
      end
    end
  end

  class CaptureRunner
    @members : Array(Member)
    @identity : CaptureIdentity
    @member_order : Int32?

    def initialize(
      @repo_root : String,
      @output_dir : String,
      view : VerifiedView,
      member_order : Int32? = nil,
    )
      # A subclass could replace the authenticated roster or identity through
      # virtual getters. Admit only the value created by VerifiedView.load,
      # then retain one defensive roster copy for this run.
      raise InputError.new("capture requires an exact verified source view") unless view.class == VerifiedView
      @identity = view.identity
      @members = view.members
      if order = member_order
        raise InputError.new("member probe order is outside the verified roster") unless order >= 0 && order < @members.size
      end
      @member_order = member_order
    end

    def run : CaptureSummary
      root_fd = SecureIO.open_absolute_directory(@repo_root, "repository root")
      begin
        directory_fd = SecureIO.open_absolute_directory(@output_dir, "candidate capture output")
        begin
          if order = @member_order
            capture_probe(root_fd, directory_fd, @members[order])
          else
            capture_roster(root_fd, directory_fd)
          end
        ensure
          LibC.close(directory_fd)
        end
      ensure
        LibC.close(root_fd)
      end
    end

    private def capture_probe(root_fd : Int32, directory_fd : Int32, member : Member) : CaptureSummary
      source = read_authenticated_source(root_fd, member)
      result, revision = parse_source(member, source)
      serialized = MemberSerializer.new(@identity, member, revision).serialize(result)
      name = artifact_name(member.order)
      SecureIO.write_exclusive_at(directory_fd, name, serialized.bytes, MAX_ARTIFACT_BYTES_EACH, "member probe artifact")
      CaptureSummary.new(
        "ProbePublished",
        @members.size.to_i32,
        1,
        serialized.bytes.size.to_i64,
        nil,
        member,
        serialized.parse_status,
        serialized.projection_status,
        Digest::SHA256.hexdigest(serialized.bytes),
      )
    end

    private def capture_roster(root_fd : Int32, directory_fd : Int32) : CaptureSummary
      sources = @members.map { |member| read_authenticated_source(root_fd, member) }
      rows = [] of RunRow
      artifact_total = 0_i64
      terminal_status : String? = nil
      terminal_reason : String? = nil
      terminal_member : Member? = nil

      @members.each_with_index do |member, index|
        source = sources[index]
        result, revision = parse_source(member, source)
        serialized = MemberSerializer.new(@identity, member, revision).serialize(result)
        projected_total = artifact_total + serialized.bytes.size.to_i64

        # Reserve the full index cap so the terminal index can always be
        # sealed without exceeding the combined run artifact bound.
        if projected_total + MAX_RUN_INDEX_BYTES.to_i64 > MAX_ARTIFACT_BYTES_TOTAL.to_i64
          rows << RunRow.new(member, "BudgetExceeded")
          terminal_status = "BudgetExceeded"
          terminal_reason = "combined artifact bytes reached the run cap"
          terminal_member = member
          break
        end

        name = artifact_name(member.order)
        row = RunRow.new(
          member,
          "Published",
          name,
          serialized.bytes.size.to_i32,
          Digest::SHA256.hexdigest(serialized.bytes),
          serialized.parse_status,
          serialized.projection_status,
        )
        begin
          SecureIO.write_exclusive_at(directory_fd, name, serialized.bytes, MAX_ARTIFACT_BYTES_EACH, name)
        rescue ex : OutputError
          rows << RunRow.new(member, "WriteRejected")
          terminal_status = "WriteRejected"
          terminal_reason = ex.message || "member artifact publication was refused"
          terminal_member = member
          break
        end

        rows << row
        artifact_total = projected_total
      end

      if terminal_status
        next_order = rows.size
        while next_order < @members.size
          rows << RunRow.new(@members[next_order], "NotAttempted")
          next_order += 1
        end
      end

      status = terminal_status || "Complete"
      terminal = if member = terminal_member
                   {member.order, member.path, terminal_reason || status}
                 else
                   nil
                 end
      index_bytes = encode_index(rows, status, terminal)
      if index_bytes.size > MAX_RUN_INDEX_BYTES || artifact_total + index_bytes.size.to_i64 > MAX_ARTIFACT_BYTES_TOTAL.to_i64
        raise OutputError.new("candidate run index cannot be published within the combined artifact cap")
      end

      SecureIO.write_exclusive_at(directory_fd, "run-index.json", index_bytes, MAX_RUN_INDEX_BYTES, "candidate run index")
      CaptureSummary.new(
        status,
        @members.size.to_i32,
        rows.count { |row| row.capture_status == "Published" }.to_i32,
        artifact_total + index_bytes.size.to_i64,
        Digest::SHA256.hexdigest(index_bytes),
      )
    end

    private def read_authenticated_source(root_fd : Int32, member : Member) : Bytes
      source = SecureIO.read_member(root_fd, member.path, MAX_SOURCE_BYTES_EACH)
      unless source.size == member.byte_count && Digest::SHA256.hexdigest(source) == member.sha256
        raise InputError.new("source member changed from its verified manifest binding: #{member.path}")
      end
      source
    end

    private def parse_source(member : Member, source : Bytes) : Tuple(AdamasV2::ParseResult, AdamasV2::SourceRevision)
      key = AdamasV2::SourceUnitKey.new(
        "adamas-v2-source-closure",
        "source-closure://#{@identity.manifest_sha256}/#{member.path}",
        "closure:#{@identity.closure_sha256}",
      )
      revision = AdamasV2::SourceRevision.capture(key, source)
      result = AdamasV2::Parser.new(revision, AdamasV2::ParseBudget.new).parse
      unless result.revision.same?(revision)
        raise ProjectionRejected.new("parser result is bound to a different source revision")
      end
      {result, revision}
    end

    private def artifact_name(order : Int32) : String
      "member-#{order.to_s.rjust(6, '0')}.json"
    end

    private def encode_index(rows : Array(RunRow), status : String, stop : Tuple(Int32, String, String)?) : Bytes
      output = CappedJSONIO.new(MAX_RUN_INDEX_BYTES)
      JSON.build(output) do |json|
        json.object do
          json.field "schema", @identity.schema_identity.run_schema
          json.field "capture" do
            json.object do
              json.field "manifest_sha256", @identity.manifest_sha256
              json.field "closure_sha256", @identity.closure_sha256
              json.field "head", @identity.head
              json.field "pin" do
                json.object do
                  json.field "version", @identity.pin_version
                  json.field "commit", @identity.pin_commit
                  json.field "tree", @identity.pin_tree
                end
              end
              json.field "schema_sha256", @identity.schema_sha256
              if @identity.schema_identity.versioned_envelope?
                json.field "candidate_schema_id", @identity.schema_identity.candidate_schema_id
                json.field "candidate_schema_version", @identity.schema_identity.candidate_schema_version
              end
            end
          end
          json.field "status", status
          json.field "member_count", @members.size
          json.field "members" do
            json.array do
              rows.each do |row|
                json.object do
                  json.field "order", row.member.order
                  json.field "path", row.member.path
                  json.field "source_sha256", row.member.sha256
                  json.field "capture_status", row.capture_status
                  optional_string(json, "artifact", row.artifact_name)
                  optional_integer(json, "artifact_bytes", row.artifact_bytes)
                  optional_string(json, "artifact_sha256", row.artifact_sha256)
                  optional_string(json, "parse_status", row.parse_status)
                  optional_string(json, "projection_status", row.projection_status)
                end
              end
            end
          end
          json.field "stop" do
            if value = stop
              json.object do
                json.field "order", value[0]
                json.field "path", value[1]
                json.field "reason", value[2]
              end
            else
              json.null
            end
          end
        end
      end
      output.bytes
    end

    private def optional_string(json : JSON::Builder, name : String, value : String?) : Nil
      if text = value
        json.field name, text
      else
        json.field name, nil
      end
    end

    private def optional_integer(json : JSON::Builder, name : String, value : Int32?) : Nil
      if integer = value
        json.field name, integer
      else
        json.field name, nil
      end
    end
  end
end
