require "../spec_helper"
require "digest/sha256"
require "json"
require "file_utils"
require "../../tools/candidate/source_closure_candidate_tree/secure_io"
require "../../tools/candidate/source_closure_candidate_tree/schema_identity"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"
require "../../tools/candidate/source_closure_candidate_tree/capture_runner"

private def named_argument_domain_producer_identity(schema_sha256 : String) : CandidateSourceClosureTree::CaptureIdentity
  CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64,
    "b" * 64,
    "c" * 40,
    "1.21.1",
    "d" * 40,
    "e" * 40,
    schema_sha256,
    CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID,
  )
end

private def named_argument_domain_producer_view(
  identity : CandidateSourceClosureTree::CaptureIdentity,
  source : String,
) : String
  named_argument_domain_producer_view(identity, [{"src/adamas_v2.cr", source}])
end

private def named_argument_domain_producer_view(
  identity : CandidateSourceClosureTree::CaptureIdentity,
  sources : Array(Tuple(String, String)),
) : String
  members_json = sources.each_with_index.map do |entry, index|
    path = entry[0]
    source = entry[1]
    %({"order":#{index},"path":#{path.to_json},"bytes":#{source.bytesize},"sha256":"#{Digest::SHA256.hexdigest(source)}"})
  end.join(",")
  total_source_bytes = sources.sum { |entry| entry[1].bytesize }
  %({
    "schema":"#{identity.schema_identity.view_schema}",
    "candidate_schema_id":"#{identity.schema_identity.candidate_schema_id}",
    "candidate_schema_version":#{identity.schema_identity.candidate_schema_version},
    "manifest_sha256":"#{identity.manifest_sha256}",
    "closure_sha256":"#{identity.closure_sha256}",
    "head":"#{identity.head}",
    "pin":{"version":"#{identity.pin_version}","commit":"#{identity.pin_commit}","tree":"#{identity.pin_tree}"},
    "schema_sha256":"#{identity.schema_sha256}",
    "source_unit_key_policy":{
      "workspace_id":"adamas-v2-source-closure",
      "uri_template":"source-closure://{manifest_sha256}/{member_path}",
      "resolution_root_template":"closure:{closure_sha256}",
      "envelope_fields":["workspace_id","uri","resolution_root_id"]
    },
    "view":{
      "schema":"#{CandidateSourceClosureTree::STATIC_SCHEMA_V2}",
      "root":"src/adamas_v2.cr",
      "head":"#{identity.head}",
      "pin":{"version":"#{identity.pin_version}","commit":"#{identity.pin_commit}","tree":"#{identity.pin_tree}"},
      "members":[#{members_json}],
      "edges":[],
      "counts":{"cycle_back_edges":0,"external_edges":0,"external_names":0,"local_edges":0,"members":#{sources.size},"source_bytes":#{total_source_bytes},"unresolved_inputs":0},
      "closure_sha256":"#{identity.closure_sha256}",
      "manifest_sha256":"#{identity.manifest_sha256}"
    }
  })
end

private def named_argument_domain_map_kinds(schema_path : String) : Array(String)
  JSON.parse(File.read(schema_path)).as_h["enum_domains"].as_h["SyntaxNodeKind"].as_a.map(&.as_s)
end

private def named_argument_domain_identity(candidate_schema_id : String? = nil) : CandidateSourceClosureTree::CaptureIdentity
  schema_path = if candidate_schema_id == CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID
                  "tools/candidate/source_closure_candidate_schema_v5.json"
                else
                  "tools/candidate/source_closure_candidate_schema_v4.json"
                end
  CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64,
    "b" * 64,
    "c" * 40,
    "1.21.1",
    "d" * 40,
    "e" * 40,
    Digest::SHA256.hexdigest(File.read(schema_path)),
    candidate_schema_id,
  )
end

describe "candidate schema v4/v5 append-only producer domains" do
  it "keeps each serializer domain equal to its selected closed schema map" do
    named_argument_domain_map_kinds("tools/candidate/source_closure_candidate_schema_v4.json").should eq(
      CandidateSourceClosureTree::MemberSerializer::V4_SYNTAX_NODE_KINDS
    )
    named_argument_domain_map_kinds("tools/candidate/source_closure_candidate_schema_v5.json").should eq(
      CandidateSourceClosureTree::MemberSerializer::V5_SYNTAX_NODE_KINDS + %w(BeginRescue RescueArm RescueTypeList RangeLiteral TupleLiteral)
    )
    named_argument_domain_map_kinds("spec/frontend/fixtures/begin_rescue_wire_guard/held_v5_schema_map.json").should eq(
      CandidateSourceClosureTree::MemberSerializer::V5_SYNTAX_NODE_KINDS
    )
    CandidateSourceClosureTree::MemberSerializer::V4_SYNTAX_NODE_KINDS.should_not contain("NamedArgument")
    CandidateSourceClosureTree::MemberSerializer::V5_SYNTAX_NODE_KINDS.should contain("NamedArgument")
    CandidateSourceClosureTree::MemberSerializer::V4_SYNTAX_NODE_KINDS.should_not contain("TypeAlias")
    CandidateSourceClosureTree::MemberSerializer::V5_SYNTAX_NODE_KINDS.should contain("TypeAlias")
  end

  it "refuses a genuine named parse under held v4 while admitting it only under explicit v5" do
    source = "class NamedArgumentDomainProbe\n  def invoke\n    decode(enabled: true)\n  end\nend\n"
    member_path = "src/adamas_v2/frontend/named_argument_domain_fixture.cr"
    member = CandidateSourceClosureTree::Member.new(
      0,
      member_path,
      source.bytesize.to_i32,
      Digest::SHA256.hexdigest(source),
    )
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new(
        "adamas-v2-source-closure",
        "source-closure://#{"a" * 64}/#{member_path}",
        "closure:#{"b" * 64}",
      ),
      source.to_slice,
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.tree.not_nil!.nodes.any? { |node| node.kind.to_s == "NamedArgument" }.should be_true

    v4 = CandidateSourceClosureTree::MemberSerializer.new(named_argument_domain_identity, member, revision).serialize(parsed)
    v4.parse_status.should eq("Complete")
    v4.projection_status.should eq("Rejected")
    v4_document = JSON.parse(String.new(v4.bytes)).as_h
    v4_document["parse"].as_h["status"].as_s.should eq("Complete")
    v4_document["projection"].as_h["status"].as_s.should eq("Rejected")
    v4_document["projection"].as_h["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree")
    v4_document["projection"].as_h["issue"].as_h["message"].as_s.should contain(
      "outside the selected candidate schema domain"
    )
    v4_document["tree"].should eq(JSON::Any.new(nil))

    v5_identity = named_argument_domain_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)
    v5 = CandidateSourceClosureTree::MemberSerializer.new(v5_identity, member, revision).serialize(parsed)
    v5.parse_status.should eq("Complete")
    v5.projection_status.should eq("Complete")
    v5_document = JSON.parse(String.new(v5.bytes)).as_h
    v5_document["capture"].as_h["candidate_schema_id"].as_s.should eq(
      CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID
    )
    v5_document["capture"].as_h["candidate_schema_version"].as_i64.should eq(5_i64)
    v5_document["tree"].should_not eq(JSON::Any.new(nil))
    v5_document["tree"].as_h["nodes"].as_a.any? { |node| node.as_h["kind"].as_s == "NamedArgument" }.should be_true
  end

  it "preserves frozen c29d Begin trees while refusing current handlers outside v5" do
    fixture_root = "spec/frontend/fixtures/begin_rescue_expression/current-v5-successor-c29d791c"
    manifest_path = File.join(fixture_root, "capture-manifest.json")
    manifest = JSON.parse(File.read(manifest_path)).as_h
    schema_path = "tools/candidate/source_closure_candidate_schema_v5.json"
    schema_sha256 = Digest::SHA256.hexdigest(File.read(schema_path))
    historical_schema_path = "tools/candidate/schema_history/source_closure_candidate_schema_v5.c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c.json"
    historical_schema_bytes = File.read(historical_schema_path)
    historical_schema_sha256 = Digest::SHA256.hexdigest(historical_schema_bytes)

    schema_sha256.should eq("1c65fd0292f09014f6f25e6591e3b725800b0bb1dd4cd495ab0ffa8620140578")
    named_argument_domain_map_kinds(schema_path).should eq(
      CandidateSourceClosureTree::MemberSerializer::V5_SYNTAX_NODE_KINDS + %w(BeginRescue RescueArm RescueTypeList RangeLiteral TupleLiteral)
    )
    historical_schema_bytes.bytesize.should eq(26448)
    historical_schema_sha256.should eq("c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c")
    named_argument_domain_map_kinds(historical_schema_path).should eq(
      CandidateSourceClosureTree::MemberSerializer::V5_SYNTAX_NODE_KINDS + %w(BeginRescue RescueArm RescueTypeList)
    )
    historical_schema_sha256.should eq(manifest["successor_schema_sha256"].as_s)
    manifest["candidate_schema_id"].as_s.should eq(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)
    manifest["candidate_schema_version"].as_i64.should eq(5_i64)
    manifest["members"].as_a.map { |row| row.as_h["case"].as_s }.should eq(
      %w(assignment_control assignment_positive method_control method_positive)
    )

    identity = named_argument_domain_producer_identity(schema_sha256)
    producer_members = [] of Tuple(String, String)
    accepted_trees = [] of JSON::Any
    expected_paths = [] of String
    base = File.tempname(prefix: "begin-rescue-capture-roster", suffix: nil)
    repo_root = File.join(base, "repo")
    output_dir = File.join(base, "out")
    Dir.mkdir(base)
    Dir.mkdir(repo_root)
    Dir.mkdir(output_dir)
    Dir.mkdir(File.join(repo_root, "src"))

    begin
      manifest["members"].as_a.each_with_index do |row, index|
        fields = row.as_h
        case_name = fields["case"].as_s
        source_path = fields["source"].as_s
        source = File.read(source_path)
        source.bytesize.to_i64.should eq(fields["source_bytes"].as_i64)
        Digest::SHA256.hexdigest(source).should eq(fields["source_sha256"].as_s)

        candidate_path = fields["candidate"].as_s
        candidate_bytes = File.read(candidate_path)
        candidate_bytes.bytesize.to_i64.should eq(fields["candidate_bytes"].as_i64)
        Digest::SHA256.hexdigest(candidate_bytes).should eq(fields["candidate_sha256"].as_s)
        candidate = JSON.parse(candidate_bytes).as_h
        candidate["schema"].as_s.should eq(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)
        candidate["capture"].as_h["schema_sha256"].as_s.should eq(historical_schema_sha256)
        candidate["parse"].as_h["status"].as_s.should eq("Complete")
        candidate["projection"].as_h["status"].as_s.should eq("Complete")
        accepted_trees << candidate["tree"]

        historical_node_kinds = candidate["tree"].as_h["nodes"].as_a.map { |node| node.as_h["kind"].as_s }
        historical_family_counts = %w(BeginRescue RescueArm RescueTypeList).map do |kind|
          historical_node_kinds.count(kind)
        end
        expected_historical_family_counts = if case_name == "assignment_positive" || case_name == "method_positive"
                                              [1, 2, 2]
                                            else
                                              [0, 0, 0]
                                            end
        historical_family_counts.should eq(expected_historical_family_counts)

        revision = AdamasV2::SourceRevision.capture(
          AdamasV2::SourceUnitKey.new("c29d-v5-replay", "mem://#{case_name}", "root"),
          source.to_slice,
        )
        parsed = AdamasV2::Parser.new(revision).parse
        parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
        current_node_kinds = parsed.tree.not_nil!.nodes.map { |node| node.kind.to_s }
        if historical_family_counts[0] > 0
          current_node_kinds.should contain("ExceptionHandler")
          current_node_kinds.should_not contain("BeginRescue")
        else
          current_node_kinds.should_not contain("ExceptionHandler")
        end

        member_path = if index == 0
                        "src/adamas_v2.cr"
                      else
                        "src/begin_rescue/#{case_name}.cr"
                      end
        expected_paths << member_path
        absolute_path = File.join(repo_root, member_path)
        FileUtils.mkdir_p(File.dirname(absolute_path))
        File.write(absolute_path, source)
        producer_members << {member_path, source}
      end

      view_path = File.join(base, "verified-view.json")
      view_bytes = named_argument_domain_producer_view(identity, producer_members)
      File.write(view_path, view_bytes)
      view = CandidateSourceClosureTree::VerifiedView.load(
        view_path,
        Digest::SHA256.hexdigest(view_bytes),
        identity,
      )

      summary = CandidateSourceClosureTree::CaptureRunner.new(repo_root, output_dir, view).run
      summary.status.should eq("Complete")
      summary.member_count.should eq(4)
      summary.published_count.should eq(4)

      output_entries = Dir.entries(output_dir).select { |entry| entry != "." && entry != ".." }.sort
      output_entries.should eq(%w(member-000000.json member-000001.json member-000002.json member-000003.json run-index.json))
      index_bytes = File.read(File.join(output_dir, "run-index.json"))
      index = JSON.parse(index_bytes).as_h
      index["schema"].as_s.should eq(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_RUN_SCHEMA)
      index["status"].as_s.should eq("Complete")
      index["member_count"].as_i64.should eq(4_i64)
      index["stop"].as_nil.should be_nil
      capture = index["capture"].as_h
      capture["manifest_sha256"].as_s.should eq(identity.manifest_sha256)
      capture["closure_sha256"].as_s.should eq(identity.closure_sha256)
      capture["head"].as_s.should eq(identity.head)
      capture["pin"].as_h["version"].as_s.should eq(identity.pin_version)
      capture["pin"].as_h["commit"].as_s.should eq(identity.pin_commit)
      capture["pin"].as_h["tree"].as_s.should eq(identity.pin_tree)
      capture["schema_sha256"].as_s.should eq(schema_sha256)
      capture["candidate_schema_id"].as_s.should eq(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)
      capture["candidate_schema_version"].as_i64.should eq(5_i64)

      rows = index["members"].as_a
      rows.size.should eq(4)
      rows.each_with_index do |row, index_in_run|
        row_fields = row.as_h
        member_path = expected_paths[index_in_run]
        source = File.read(File.join(repo_root, member_path))
        source_sha256 = Digest::SHA256.hexdigest(source)
        row_fields["order"].as_i64.should eq(index_in_run.to_i64)
        row_fields["path"].as_s.should eq(member_path)
        row_fields["source_sha256"].as_s.should eq(source_sha256)
        row_fields["capture_status"].as_s.should eq("Published")
        row_fields["artifact"].as_s.should eq("member-#{index_in_run.to_s.rjust(6, '0')}.json")
        row_fields["parse_status"].as_s.should eq("Complete")
        historical_node_kinds = accepted_trees[index_in_run].as_h["nodes"].as_a.map { |node| node.as_h["kind"].as_s }
        historical_has_begin_rescue = historical_node_kinds.includes?("BeginRescue")
        expected_projection_status = historical_has_begin_rescue ? "Rejected" : "Complete"
        row_fields["projection_status"].as_s.should eq(expected_projection_status)

        artifact_bytes = File.read(File.join(output_dir, row_fields["artifact"].as_s))
        artifact_bytes.bytesize.to_i64.should eq(row_fields["artifact_bytes"].as_i64)
        Digest::SHA256.hexdigest(artifact_bytes).should eq(row_fields["artifact_sha256"].as_s)
        artifact = JSON.parse(artifact_bytes).as_h
        artifact["schema"].as_s.should eq(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)
        artifact["capture"].should eq(index["capture"])
        member = artifact["member"].as_h
        member["order"].as_i64.should eq(index_in_run.to_i64)
        member["path"].as_s.should eq(member_path)
        member["bytes"].as_i64.should eq(source.bytesize.to_i64)
        member["sha256"].as_s.should eq(source_sha256)
        source_unit = artifact["source_unit"].as_h
        source_unit["workspace_id"].as_s.should eq("adamas-v2-source-closure")
        source_unit["uri"].as_s.should eq("source-closure://#{identity.manifest_sha256}/#{member_path}")
        source_unit["resolution_root_id"].as_s.should eq("closure:#{identity.closure_sha256}")

        parse = artifact["parse"].as_h
        parse["status"].as_s.should eq("Complete")
        parse["issue"].as_nil.should be_nil
        projection = artifact["projection"].as_h
        projection["status"].as_s.should eq(expected_projection_status)
        if historical_has_begin_rescue
          issue = projection["issue"].as_h
          issue["code"].as_s.should eq("InvalidCandidateTree")
          issue["message"].as_s.should eq(
            "syntax tree contains a SyntaxNodeKind outside the selected candidate schema domain"
          )
          artifact["tree"].should eq(JSON::Any.new(nil))
        else
          projection["issue"].as_nil.should be_nil
          artifact["tree"].should eq(accepted_trees[index_in_run])
        end
      end
    ensure
      FileUtils.rm_rf(base)
    end
  end

  it "refuses predecessor, zero, and nonzero unknown rescue identities before normal capture publishes an artifact" do
    source = <<-CRYSTAL
      class ProducerGuardProbe
        def run
          begin
            1
          rescue problem: Domain::Primary | Domain::Fallback
            return 2
          end
        end
      end
      CRYSTAL
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("producer-guard-spec", "mem://producer-guard", "root"),
      source.to_slice,
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.tree.not_nil!.nodes.any? { |node| node.kind.to_s == "ExceptionHandler" }.should be_true
    parsed.tree.not_nil!.nodes.any? { |node| node.kind.to_s == "RescueArm" }.should be_true

    predecessor_path = "tools/candidate/schema_history/source_closure_candidate_schema_v5.48c3f04bfdfcf5722e553a05047212718f75f7ed0fa8b60d238b4702c2cd1a26.json"
    predecessor_sha256 = Digest::SHA256.hexdigest(File.read(predecessor_path))
    predecessor_sha256.should eq("48c3f04bfdfcf5722e553a05047212718f75f7ed0fa8b60d238b4702c2cd1a26")

    immediate_predecessor_path = "tools/candidate/schema_history/source_closure_candidate_schema_v5.241b0f3b054c60126dd5746a1fc437908b1470589bd259b41f466e1e624a711f.json"
    immediate_predecessor_bytes = File.read(immediate_predecessor_path)
    immediate_predecessor_sha256 = Digest::SHA256.hexdigest(immediate_predecessor_bytes)
    immediate_predecessor_bytes.bytesize.should eq(26261)
    immediate_predecessor_sha256.should eq("241b0f3b054c60126dd5746a1fc437908b1470589bd259b41f466e1e624a711f")

    {predecessor_sha256, immediate_predecessor_sha256, "0" * 64, "f" * 64}.each do |schema_sha256|
      base = File.tempname(prefix: "begin-rescue-capture-guard", suffix: nil)
      repo_root = File.join(base, "repo")
      output_dir = File.join(base, "out")
      source_dir = File.join(repo_root, "src")
      Dir.mkdir(base)
      Dir.mkdir(repo_root)
      Dir.mkdir(output_dir)
      Dir.mkdir(source_dir)

      begin
        File.write(File.join(source_dir, "adamas_v2.cr"), source)
        identity = named_argument_domain_producer_identity(schema_sha256)
        view_path = File.join(base, "verified-view.json")
        view_bytes = named_argument_domain_producer_view(identity, source)
        File.write(view_path, view_bytes)
        view = CandidateSourceClosureTree::VerifiedView.load(
          view_path,
          Digest::SHA256.hexdigest(view_bytes),
          identity,
        )

        error = expect_raises(CandidateSourceClosureTree::ProjectionRejected) do
          CandidateSourceClosureTree::CaptureRunner.new(repo_root, output_dir, view, 0).run
        end
        error.message.should eq(CandidateSourceClosureTree::MemberSerializer::BEGIN_RESCUE_GUARD_MESSAGE)
        Dir.entries(output_dir).select { |entry| entry != "." && entry != ".." }.should be_empty
      ensure
        FileUtils.rm_rf(base)
      end
    end
  end

  it "admits a RangeLiteral only under the exact successor map and refuses stale capture before publication" do
    source = <<-CRYSTAL
      private module CharacterLiteralSourceShape
        def self.read(bytes : Bytes, lower : Int32, upper : Int32) : Bytes
          prefix = lower
          CharacterLiteralLexeme.new(String.new(bytes[lower...upper]), upper + 1)
        end
      end
      CRYSTAL
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("producer-range-spec", "mem://producer-range", "root"),
      source.to_slice,
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    parsed.tree.not_nil!.nodes.any? { |node| node.kind.to_s == "RangeLiteral" }.should be_true

    current_schema_path = "tools/candidate/source_closure_candidate_schema_v5.json"
    current_schema_sha256 = Digest::SHA256.hexdigest(File.read(current_schema_path))
    current_schema_sha256.should eq("1c65fd0292f09014f6f25e6591e3b725800b0bb1dd4cd495ab0ffa8620140578")
    {current_schema_sha256, "c795601a6821e39d9558b6aba8fb0bd8e52c779d0b06e321afdc982cd3eeb6e7"}.each do |schema_sha256|
      base = File.tempname(prefix: "range-capture-identity", suffix: nil)
      repo_root = File.join(base, "repo")
      output_dir = File.join(base, "out")
      source_dir = File.join(repo_root, "src")
      Dir.mkdir(base)
      Dir.mkdir(repo_root)
      Dir.mkdir(output_dir)
      Dir.mkdir(source_dir)

      begin
        File.write(File.join(source_dir, "adamas_v2.cr"), source)
        identity = named_argument_domain_producer_identity(schema_sha256)
        view_path = File.join(base, "verified-view.json")
        view_bytes = named_argument_domain_producer_view(identity, source)
        File.write(view_path, view_bytes)
        view = CandidateSourceClosureTree::VerifiedView.load(
          view_path,
          Digest::SHA256.hexdigest(view_bytes),
          identity,
        )

        if schema_sha256 == current_schema_sha256
          summary = CandidateSourceClosureTree::CaptureRunner.new(repo_root, output_dir, view).run
          summary.status.should eq("Complete")
          summary.published_count.should eq(1)
          artifact = JSON.parse(File.read(File.join(output_dir, "member-000000.json"))).as_h
          artifact["parse"].as_h["status"].as_s.should eq("Complete")
          artifact["projection"].as_h["status"].as_s.should eq("Complete")
          has_range = artifact["tree"].as_h["nodes"].as_a.any? { |node| node.as_h["kind"].as_s == "RangeLiteral" }
          has_range.should be_true
        else
          error = expect_raises(CandidateSourceClosureTree::ProjectionRejected) do
            CandidateSourceClosureTree::CaptureRunner.new(repo_root, output_dir, view, 0).run
          end
          error.message.should eq(CandidateSourceClosureTree::MemberSerializer::EXCLUSIVE_INDEX_RANGE_GUARD_MESSAGE)
          Dir.entries(output_dir).select { |entry| entry != "." && entry != ".." }.should be_empty
        end
      ensure
        FileUtils.rm_rf(base)
      end
    end
  end
end
