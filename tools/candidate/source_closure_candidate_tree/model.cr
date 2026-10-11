require "json"
require "digest/sha256"
require "set"
require "./schema_identity"

module CandidateSourceClosureTree
  WIRE_SCHEMA = "adamas-v2-candidate-syntax-graph/v4"
  RUN_SCHEMA  = "adamas-v2-candidate-syntax-run/v1"
  VIEW_SCHEMA = "adamas-v2-verified-source-closure-view/v1"

  MAX_VIEW_BYTES           = 128 * 1024
  MAX_MEMBERS              = 256
  MAX_STATIC_V1_MEMBERS    = 128
  STATIC_SCHEMA_V1         = "adamas-v2-static-literal-local-require-closure/v1"
  STATIC_SCHEMA_V2         = "adamas-v2-static-literal-local-require-closure/v2"
  MAX_SOURCE_BYTES_EACH    = 64 * 1024
  MAX_SOURCE_BYTES_TOTAL   = 2 * 1024 * 1024
  MAX_ARTIFACT_BYTES_EACH  = 16 * 1024 * 1024
  MAX_ARTIFACT_BYTES_TOTAL = 256 * 1024 * 1024
  MAX_RUN_INDEX_BYTES      = 128 * 1024
  MAX_NODES                = 100_000

  struct Member
    getter order : Int32
    getter path : String
    getter byte_count : Int32
    getter sha256 : String

    def initialize(@order : Int32, @path : String, @byte_count : Int32, @sha256 : String)
    end
  end

  struct CaptureIdentity
    getter manifest_sha256 : String
    getter closure_sha256 : String
    getter head : String
    getter pin_version : String
    getter pin_commit : String
    getter pin_tree : String
    getter schema_sha256 : String
    getter schema_identity : CandidateSchemaIdentity

    def initialize(
      @manifest_sha256 : String,
      @closure_sha256 : String,
      @head : String,
      @pin_version : String,
      @pin_commit : String,
      @pin_tree : String,
      @schema_sha256 : String,
      candidate_schema_id : String? = nil,
    )
      @schema_identity = CandidateSchemaIdentity.for_id(candidate_schema_id)
    end
  end

  class VerifiedView
    getter identity : CaptureIdentity
    getter total_source_bytes : Int32
    getter edge_count : Int32

    @members : Array(Member)

    private def initialize(@identity : CaptureIdentity, members : Array(Member), @total_source_bytes : Int32, @edge_count : Int32)
      @members = members.dup
    end

    # Callers receive an independent roster so edits to one view cannot alter
    # the sealed order used by an active capture.
    def members : Array(Member)
      @members.dup
    end

    def self.load(path : String, expected_sha256 : String, expected_identity : CaptureIdentity) : VerifiedView
      raw = SecureIO.read_absolute_regular(path, MAX_VIEW_BYTES, "verified source view")
      observed = Digest::SHA256.hexdigest(raw)
      raise InputError.new("verified view differs from its caller-bound digest") unless observed == expected_sha256

      document = JSON.parse(String.new(raw)).as_h
      schema_identity = expected_identity.schema_identity
      wrapper_keys = %w[schema manifest_sha256 closure_sha256 head pin schema_sha256 source_unit_key_policy view]
      if schema_identity.versioned_envelope?
        wrapper_keys.concat(%w[candidate_schema_id candidate_schema_version])
      end
      require_keys(document, wrapper_keys, "verified source view")
      raise InputError.new("verified view schema is unsupported") unless document["schema"].as_s == schema_identity.view_schema
      if schema_identity.versioned_envelope?
        unless document["candidate_schema_id"].as_s == schema_identity.candidate_schema_id &&
               document["candidate_schema_version"].as_i64 == schema_identity.candidate_schema_version.to_i64
          raise InputError.new("verified view candidate schema identity differs from caller selection")
        end
      end

      policy = document["source_unit_key_policy"].as_h
      require_keys(policy, %w[workspace_id uri_template resolution_root_template envelope_fields], "SourceUnitKey policy")
      unless policy["workspace_id"].as_s == "adamas-v2-source-closure" &&
             policy["uri_template"].as_s == "source-closure://{manifest_sha256}/{member_path}" &&
             policy["resolution_root_template"].as_s == "closure:{closure_sha256}" &&
             policy["envelope_fields"].as_a.map(&.as_s) == %w[workspace_id uri resolution_root_id]
        raise InputError.new("SourceUnitKey policy differs from the reviewed derivation")
      end

      pin = document["pin"].as_h
      require_keys(pin, %w[version commit tree], "Pin identity")
      identity = CaptureIdentity.new(
        digest(document["manifest_sha256"].as_s, "manifest digest"),
        digest(document["closure_sha256"].as_s, "closure digest"),
        digest(document["head"].as_s, "HEAD", 40),
        pin["version"].as_s,
        digest(pin["commit"].as_s, "Pin commit", 40),
        digest(pin["tree"].as_s, "Pin tree", 40),
        digest(document["schema_sha256"].as_s, "schema-map digest"),
        schema_identity.candidate_schema_id,
      )
      unless identity.manifest_sha256 == expected_identity.manifest_sha256 &&
             identity.closure_sha256 == expected_identity.closure_sha256 &&
             identity.head == expected_identity.head &&
             identity.pin_version == expected_identity.pin_version &&
             identity.pin_commit == expected_identity.pin_commit &&
             identity.pin_tree == expected_identity.pin_tree &&
             identity.schema_sha256 == expected_identity.schema_sha256
        raise InputError.new("verified view identity differs from caller-bound capture inputs")
      end

      view = document["view"].as_h
      require_keys(view, %w[schema root head pin members edges counts closure_sha256 manifest_sha256], "verified view payload")
      static_schema = view["schema"].as_s
      member_cap = case static_schema
                   when STATIC_SCHEMA_V1
                     MAX_STATIC_V1_MEMBERS
                   when STATIC_SCHEMA_V2
                     MAX_MEMBERS
                   else
                     raise InputError.new("verified manifest schema is unsupported")
                   end
      raise InputError.new("verified view root differs from the current aggregator") unless view["root"].as_s == "src/adamas_v2.cr"
      raise InputError.new("view identity disagrees with its wrapper") unless view["head"].as_s == identity.head &&
                                                                              view["closure_sha256"].as_s == identity.closure_sha256 && view["manifest_sha256"].as_s == identity.manifest_sha256
      view_pin = view["pin"].as_h
      require_keys(view_pin, %w[version commit tree], "verified view Pin identity")
      unless view_pin["version"].as_s == identity.pin_version && view_pin["commit"].as_s == identity.pin_commit && view_pin["tree"].as_s == identity.pin_tree
        raise InputError.new("view Pin identity disagrees with its wrapper")
      end

      counts = view["counts"].as_h
      require_keys(counts, %w[cycle_back_edges external_edges external_names local_edges members source_bytes unresolved_inputs], "verified counts")
      count_members = count_i32(counts["members"], "member count", member_cap)
      total_source = count_i32(counts["source_bytes"], "source byte count", MAX_SOURCE_BYTES_TOTAL)
      local_edges = count_i32(counts["local_edges"], "local edge count", 2048)
      external_edges = count_i32(counts["external_edges"], "external edge count", 2048)
      cycle_edges = count_i32(counts["cycle_back_edges"], "cycle edge count", 2048)
      unresolved = count_i32(counts["unresolved_inputs"], "unresolved input count", 2048)
      raise InputError.new("verified source graph contains a cycle or unresolved edge") unless cycle_edges == 0 && unresolved == 0

      rows = view["members"].as_a
      raise InputError.new("verified member count is outside its profile bound") unless rows.size.in?(1..member_cap) && rows.size == count_members
      members = [] of Member
      paths = Set(String).new
      observed_total = 0_i32
      rows.each_with_index do |row, index|
        fields = row.as_h
        require_keys(fields, %w[order path bytes sha256], "verified member")
        order = count_i32(fields["order"], "member order", member_cap - 1)
        path = fields["path"].as_s
        byte_count = count_i32(fields["bytes"], "member byte count", MAX_SOURCE_BYTES_EACH)
        sha = digest(fields["sha256"].as_s, "member digest")
        unless order == index && safe_source_path?(path) && !paths.includes?(path)
          raise InputError.new("verified member row is duplicated or out of source order")
        end
        paths << path
        observed_total += byte_count
        raise InputError.new("verified source bytes exceed their run cap") if observed_total > MAX_SOURCE_BYTES_TOTAL
        members << Member.new(order, path, byte_count, sha)
      end
      raise InputError.new("verified root is not the first member") unless members.first.path == view["root"].as_s
      raise InputError.new("verified source byte count differs from member rows") unless observed_total == total_source

      edges = view["edges"].as_a
      raise InputError.new("verified edge count differs from its classification counts") unless edges.size == local_edges + external_edges && edges.size <= 2048
      external_names = Set(String).new
      member_paths = paths
      edges.each_with_index do |edge, index|
        fields = edge.as_h
        classification = fields["classification"].as_s
        if classification == "local"
          require_keys(fields, %w[classification line literal ordinal owner target walk_order], "local require edge")
          target = fields["target"].as_s
          raise InputError.new("local require edge targets a member outside the verified roster") unless member_paths.includes?(target)
        elsif classification == "external"
          require_keys(fields, %w[classification line literal ordinal owner pinned_source resolution_status walk_order], "external require edge")
          pinned = fields["pinned_source"].as_h
          require_keys(pinned, %w[bytes path resolution_basis sha256], "pinned external source")
          count_i32(pinned["bytes"], "pinned source byte count", 64 * 1024 * 1024)
          digest(pinned["sha256"].as_s, "pinned source digest")
          raise InputError.new("external edge has an unknown resolution status") unless fields["resolution_status"].as_s == "pinned_crystal_stdlib"
          external_names << fields["literal"].as_s
        else
          raise InputError.new("verified edge has an unknown classification")
        end
        owner = fields["owner"].as_s
        raise InputError.new("verified edge owner is outside the member roster") unless member_paths.includes?(owner)
        count_i32(fields["line"], "require source line", 2_147_483_647)
        count_i32(fields["ordinal"], "require owner ordinal", 2047)
        raise InputError.new("verified edge order is not contiguous") unless count_i32(fields["walk_order"], "require walk order", 2047) == index
      end
      unless external_names.size == count_i32(counts["external_names"], "external name count", 2048)
        raise InputError.new("verified external name count differs from edge rows")
      end

      new(identity, members, total_source, edges.size)
    rescue ex : JSON::ParseException
      raise InputError.new("verified source view is malformed JSON: #{ex.message}")
    rescue ex : KeyError | TypeCastError | IndexError
      raise InputError.new("verified source view has a malformed field: #{ex.message}")
    end

    def self.digest(value : String, label : String, length : Int32 = 64) : String
      pattern = length == 40 ? /\A[0-9a-f]{40}\z/ : /\A[0-9a-f]{64}\z/
      raise InputError.new("#{label} is not a lowercase SHA-256 identity") unless pattern.matches?(value)
      value
    end

    def self.count_i32(value : JSON::Any, label : String, maximum : Int32) : Int32
      integer = value.as_i64
      raise InputError.new("#{label} is outside its integer bound") unless integer >= 0 && integer <= maximum
      integer.to_i32
    rescue ex : TypeCastError
      raise InputError.new("#{label} is not an integer")
    end

    def self.require_keys(value : Hash(String, JSON::Any), keys : Array(String), label : String) : Nil
      raise InputError.new("#{label} has unexpected fields") unless value.keys.sort == keys.sort
    end

    def self.safe_source_path?(path : String) : Bool
      return false unless path.starts_with?("src/") && path.ends_with?(".cr") && !path.includes?('\\') && !path.includes?('\0')
      parts = path.split('/')
      parts.size >= 2 && parts.all? { |part| !part.empty? && part != "." && part != ".." }
    end
  end
end
