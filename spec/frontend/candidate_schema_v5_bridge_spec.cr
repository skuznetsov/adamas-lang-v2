require "../spec_helper"
require "digest/sha256"
require "json"
require "file_utils"
require "../../tools/candidate/source_closure_candidate_tree/secure_io"
require "../../tools/candidate/source_closure_candidate_tree/schema_identity"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

# The v5 digest is deliberately synthetic and serializer-only. It proves the
# selected digest survives the envelope without claiming that this draft has an
# independently loaded or authenticated v5 schema map.
V5_SERIALIZER_ONLY_SCHEMA_SHA256 = "f" * 64

private def candidate_v5_bridge_identity(
  candidate_schema_id : String? = nil,
  schema_sha256 : String? = nil,
) : CandidateSourceClosureTree::CaptureIdentity
  selected_id = candidate_schema_id || CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID
  selected_digest = schema_sha256 || if selected_id == CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID
    V5_SERIALIZER_ONLY_SCHEMA_SHA256
  else
    Digest::SHA256.hexdigest(File.read("tools/candidate/source_closure_candidate_schema_v4.json"))
  end
  CandidateSourceClosureTree::CaptureIdentity.new(
    "a" * 64,
    "b" * 64,
    "c" * 40,
    "1.21.1",
    "d" * 40,
    "e" * 40,
    selected_digest,
    candidate_schema_id,
  )
end

private def candidate_v5_bridge_view_document(
  identity : CandidateSourceClosureTree::CaptureIdentity,
) : Hash(String, JSON::Any)
  document = JSON.parse(%({
    "schema":"adamas-v2-verified-source-closure-view/v1",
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
      "schema":"adamas-v2-static-literal-local-require-closure/v1",
      "root":"src/adamas_v2.cr",
      "head":"#{identity.head}",
      "pin":{"version":"#{identity.pin_version}","commit":"#{identity.pin_commit}","tree":"#{identity.pin_tree}"},
      "members":[{"order":0,"path":"src/adamas_v2.cr","bytes":0,"sha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}],
      "edges":[],
      "counts":{"cycle_back_edges":0,"external_edges":0,"external_names":0,"local_edges":0,"members":1,"source_bytes":0,"unresolved_inputs":0},
      "closure_sha256":"#{identity.closure_sha256}",
      "manifest_sha256":"#{identity.manifest_sha256}"
    }
  })).as_h
  document["schema"] = JSON::Any.new(identity.schema_identity.view_schema)
  if identity.schema_identity.versioned_envelope?
    document["candidate_schema_id"] = JSON::Any.new(identity.schema_identity.candidate_schema_id)
    document["candidate_schema_version"] = JSON::Any.new(identity.schema_identity.candidate_schema_version.to_i64)
  end
  document
end

private def candidate_v5_bridge_publish_view(
  root : String,
  directory_fd : Int32,
  name : String,
  document : Hash(String, JSON::Any),
) : Tuple(String, Bytes)
  bytes = document.to_json.to_slice
  CandidateSourceClosureTree::SecureIO.write_exclusive_at(
    directory_fd,
    name,
    bytes,
    CandidateSourceClosureTree::MAX_VIEW_BYTES,
    "test verified view",
  )
  {File.join(root, name), bytes}
end

private def candidate_v5_bridge_expect_rejected(
  root : String,
  directory_fd : Int32,
  name : String,
  document : Hash(String, JSON::Any),
  expected_identity : CandidateSourceClosureTree::CaptureIdentity,
) : Nil
  path, bytes = candidate_v5_bridge_publish_view(root, directory_fd, name, document)
  expect_raises(CandidateSourceClosureTree::InputError) do
    CandidateSourceClosureTree::VerifiedView.load(
      path,
      Digest::SHA256.hexdigest(bytes),
      expected_identity,
    )
  end
end

describe "candidate schema v5 bridge envelope" do
  it "keeps omitted selection on the exact closed v4 route and rejects unknown IDs" do
    default = candidate_v5_bridge_identity
    explicit_v4 = candidate_v5_bridge_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID)
    default.schema_identity.candidate_schema_id.should eq("adamas-v2-candidate-syntax-graph/v4")
    default.schema_identity.candidate_schema_version.should eq(4)
    default.schema_identity.view_schema.should eq("adamas-v2-verified-source-closure-view/v1")
    default.schema_identity.run_schema.should eq("adamas-v2-candidate-syntax-run/v1")
    default.schema_identity.versioned_envelope?.should be_false
    expect_raises(CandidateSourceClosureTree::InputError) do
      CandidateSourceClosureTree::CandidateSchemaIdentity.for_id("adamas-v2-candidate-syntax-graph/v999")
    end
    default.schema_identity.candidate_schema_id.should eq(explicit_v4.schema_identity.candidate_schema_id)
  end

  it "serializes one identical positional-only member under explicit v4 and v5 envelopes" do
    source = "class BridgeProbe\n  def value\n    item : Int32? = nil\n    item\n  end\nend\n"
    member_path = "src/adamas_v2/frontend/typed_local_wire_fixture.cr"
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
    result = AdamasV2::Parser.new(revision).parse
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    v4_identity = candidate_v5_bridge_identity
    v4 = CandidateSourceClosureTree::MemberSerializer.new(v4_identity, member, revision).serialize(result)
    explicit_v4 = CandidateSourceClosureTree::MemberSerializer.new(
      candidate_v5_bridge_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID),
      member,
      revision,
    ).serialize(result)
    v5_identity = candidate_v5_bridge_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)
    v5 = CandidateSourceClosureTree::MemberSerializer.new(v5_identity, member, revision).serialize(result)
    experimental = AdamasV2::Parser.new(
      revision, language_profile: AdamasV2::SourceLanguageProfile::ExperimentalAdamas
    ).parse
    [v4_identity, v5_identity].each do |identity|
      expect_raises(CandidateSourceClosureTree::ProjectionRejected, "candidate source-closure wire requires the Crystal source profile") do
        CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(experimental)
      end
    end
    String.new(explicit_v4.bytes).should eq(String.new(v4.bytes))
    v4.parse_status.should eq("Complete")
    v4.projection_status.should eq("Complete")
    v5.parse_status.should eq("Complete")
    v5.projection_status.should eq("Complete")

    v4_document = JSON.parse(String.new(v4.bytes)).as_h
    v5_document = JSON.parse(String.new(v5.bytes)).as_h
    expected_artifact_keys = %w[schema candidate capture member source_unit parse projection tree]
    v4_document.keys.should eq(expected_artifact_keys)
    v5_document.keys.should eq(expected_artifact_keys)
    v4_document["schema"].as_s.should eq("adamas-v2-candidate-syntax-graph/v4")
    v5_document["schema"].as_s.should eq("adamas-v2-candidate-syntax-graph/v5")

    %w[candidate member parse projection source_unit tree].each do |key|
      v5_document[key].should eq(v4_document[key])
    end

    v4_capture = v4_document["capture"].as_h
    v5_capture = v5_document["capture"].as_h
    v4_capture.keys.should eq(%w[manifest_sha256 closure_sha256 head pin schema_sha256])
    v5_capture.keys.should eq(%w[manifest_sha256 closure_sha256 head pin schema_sha256 candidate_schema_id candidate_schema_version])
    %w[closure_sha256 head manifest_sha256 pin].each do |key|
      v5_capture[key].should eq(v4_capture[key])
    end
    v4_capture["schema_sha256"].as_s.should eq(v4_identity.schema_sha256)
    v5_capture["schema_sha256"].as_s.should eq(v5_identity.schema_sha256)
    (v4_capture["schema_sha256"] == v5_capture["schema_sha256"]).should be_false
    v5_identity.schema_sha256.should eq(V5_SERIALIZER_ONLY_SCHEMA_SHA256)
    v5_capture["candidate_schema_id"].as_s.should eq("adamas-v2-candidate-syntax-graph/v5")
    v5_capture["candidate_schema_version"].as_i64.should eq(5_i64)

    identity = CandidateSourceClosureTree::CandidateSchemaIdentity.for_id(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)
    identity.view_schema.should eq("adamas-v2-verified-source-closure-view/v2")
    identity.run_schema.should eq("adamas-v2-candidate-syntax-run/v2")
  end

  it "refuses a complete command-call shorthand as one whole v4/v5 projection" do
    sources = {
      {"command-donor", "class BridgeProbe\n  def run(io : IO)\n    join io, \", \"\n  end\nend\n", "Complete"},
      {"command-shorthand", "class BridgeProbe\n  def run(io : IO)\n    join io, \", \", &.inspect(io)\n  end\nend\n", "Rejected"},
      {"receiver-command-shorthand", "class BridgeProbe\n  def run(io : IO, receiver : BridgeProbe)\n    receiver.join io, \", \", &.inspect(io)\n  end\nend\n", "Rejected"},
    }
    identities = {
      {"v4", candidate_v5_bridge_identity},
      {"v5", candidate_v5_bridge_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)},
    }

    identities.each do |(version, identity)|
      sources.each do |(label, source, expected_projection_status)|
        member_path = "src/adamas_v2/frontend/command_shorthand_#{label}.cr"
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
        result = AdamasV2::Parser.new(revision).parse
        result.status.should eq(AdamasV2::ParseStatus::Complete), "#{version}/#{label}: #{result.issue.try(&.message)}"
        serialized = CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
        serialized.parse_status.should eq("Complete"), "#{version}/#{label}"
        serialized.projection_status.should eq(expected_projection_status), "#{version}/#{label}"
        document = JSON.parse(String.new(serialized.bytes)).as_h
        projection = document["projection"].as_h
        projection["status"].as_s.should eq(expected_projection_status), "#{version}/#{label}"
        if expected_projection_status == "Rejected"
          issue = projection["issue"].as_h
          issue["code"].as_s.should eq("InvalidCandidateTree"), "#{version}/#{label}"
          issue["message"].as_s.should eq(
            "command-call shorthand transport is guard-only in the V4/V5 wire profile"
          ), "#{version}/#{label}"
          document["tree"].should eq(JSON::Any.new(nil)), "#{version}/#{label}"
        else
          projection["issue"].should eq(JSON::Any.new(nil)), "#{version}/#{label}"
          document["tree"].should_not eq(JSON::Any.new(nil)), "#{version}/#{label}"
        end
      end
    end
  end

  it "refuses a complete command literal in both frozen v4/v5 projections" do
    source = "`echo adamas`\n"
    member_path = "src/adamas_v2/frontend/command_literal.cr"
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
    detail = parsed.issue.try { |issue| "#{issue.code}: #{issue.message}" }
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), detail
    command_tree = parsed.tree.not_nil!
    command = command_tree.resolve(command_tree.root)
    command.kind.to_s.should eq("CommandLiteral")
    command.span.start_byte.should eq(0)
    command.span.end_byte.should eq(source.bytesize.to_i32 - 1)

    identities = {
      {"v4", candidate_v5_bridge_identity},
      {"v5", candidate_v5_bridge_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)},
    }
    identities.each do |(version, identity)|
      serialized = CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(parsed)
      serialized.parse_status.should eq("Complete"), version
      serialized.projection_status.should eq("Rejected"), version
      document = JSON.parse(String.new(serialized.bytes)).as_h
      projection = document["projection"].as_h
      projection["status"].as_s.should eq("Rejected"), version
      projection["issue"].as_h["code"].as_s.should eq("InvalidCandidateTree"), version
      document["tree"].should eq(JSON::Any.new(nil)), version
    end
  end
end

describe "candidate schema v5 verified-view identity boundary" do
  it "accepts minimal complete v4 and v5 views and refuses mismatched envelope identities" do
    root = File.tempname(prefix: "candidate-v5-view", suffix: nil)
    Dir.mkdir(root)
    directory_fd : Int32? = nil

    begin
      directory_fd = CandidateSourceClosureTree::SecureIO.open_absolute_directory(root, "test verified-view directory")
      v5_identity = candidate_v5_bridge_identity(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)
      v5_document = candidate_v5_bridge_view_document(v5_identity)
      v5_path, v5_bytes = candidate_v5_bridge_publish_view(root, directory_fd.not_nil!, "v5-valid.json", v5_document)
      loaded_v5 = CandidateSourceClosureTree::VerifiedView.load(
        v5_path,
        Digest::SHA256.hexdigest(v5_bytes),
        v5_identity,
      )
      loaded_v5.identity.schema_identity.candidate_schema_id.should eq(CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID)
      loaded_v5.identity.schema_identity.candidate_schema_version.should eq(5)
      loaded_v5.identity.schema_sha256.should eq(V5_SERIALIZER_ONLY_SCHEMA_SHA256)
      loaded_v5.members.size.should eq(1)

      v4_identity = candidate_v5_bridge_identity
      v4_document = candidate_v5_bridge_view_document(v4_identity)
      v4_path, v4_bytes = candidate_v5_bridge_publish_view(root, directory_fd.not_nil!, "v4-valid.json", v4_document)
      loaded_v4 = CandidateSourceClosureTree::VerifiedView.load(
        v4_path,
        Digest::SHA256.hexdigest(v4_bytes),
        v4_identity,
      )
      loaded_v4.identity.schema_identity.candidate_schema_id.should eq(CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID)
      loaded_v4.identity.schema_identity.candidate_schema_version.should eq(4)

      missing_id = candidate_v5_bridge_view_document(v5_identity)
      missing_id.delete("candidate_schema_id")
      candidate_v5_bridge_expect_rejected(root, directory_fd.not_nil!, "missing-id.json", missing_id, v5_identity)

      missing_version = candidate_v5_bridge_view_document(v5_identity)
      missing_version.delete("candidate_schema_version")
      candidate_v5_bridge_expect_rejected(root, directory_fd.not_nil!, "missing-version.json", missing_version, v5_identity)

      wrong_id = candidate_v5_bridge_view_document(v5_identity)
      wrong_id["candidate_schema_id"] = JSON::Any.new(CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID)
      candidate_v5_bridge_expect_rejected(root, directory_fd.not_nil!, "wrong-id.json", wrong_id, v5_identity)

      wrong_integer_version = candidate_v5_bridge_view_document(v5_identity)
      wrong_integer_version["candidate_schema_version"] = JSON::Any.new(4_i64)
      candidate_v5_bridge_expect_rejected(root, directory_fd.not_nil!, "wrong-integer-version.json", wrong_integer_version, v5_identity)

      boolean_version = candidate_v5_bridge_view_document(v5_identity)
      boolean_version["candidate_schema_version"] = JSON::Any.new(true)
      candidate_v5_bridge_expect_rejected(root, directory_fd.not_nil!, "boolean-version.json", boolean_version, v5_identity)

      v4_under_v5 = candidate_v5_bridge_view_document(v4_identity)
      candidate_v5_bridge_expect_rejected(root, directory_fd.not_nil!, "v4-under-v5.json", v4_under_v5, v5_identity)

      v5_under_v4 = candidate_v5_bridge_view_document(v5_identity)
      candidate_v5_bridge_expect_rejected(root, directory_fd.not_nil!, "v5-under-v4.json", v5_under_v4, v4_identity)
    ensure
      LibC.close(directory_fd.not_nil!) if directory_fd
      FileUtils.rm_rf(root)
    end
  end
end
