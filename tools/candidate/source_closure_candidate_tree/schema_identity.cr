require "./secure_io"

module CandidateSourceClosureTree
  # A closed caller-selected route across candidate artifact, view, and run
  # envelopes. The three schema identities remain independent from static
  # manifest profiles and comparison selectors.
  struct CandidateSchemaIdentity
    V4_ID          = "adamas-v2-candidate-syntax-graph/v4"
    V5_ID          = "adamas-v2-candidate-syntax-graph/v5"
    V4_VIEW_SCHEMA = "adamas-v2-verified-source-closure-view/v1"
    V5_VIEW_SCHEMA = "adamas-v2-verified-source-closure-view/v2"
    V4_RUN_SCHEMA  = "adamas-v2-candidate-syntax-run/v1"
    V5_RUN_SCHEMA  = "adamas-v2-candidate-syntax-run/v2"

    getter candidate_schema_id : String
    getter candidate_schema_version : Int32
    getter view_schema : String
    getter run_schema : String

    private def initialize(
      @candidate_schema_id : String,
      @candidate_schema_version : Int32,
      @view_schema : String,
      @run_schema : String,
    )
    end

    def self.for_id(requested_id : String? = nil) : CandidateSchemaIdentity
      if requested_id.nil? || requested_id == V4_ID
        new(V4_ID, 4, V4_VIEW_SCHEMA, V4_RUN_SCHEMA)
      elsif requested_id == V5_ID
        new(V5_ID, 5, V5_VIEW_SCHEMA, V5_RUN_SCHEMA)
      else
        raise InputError.new("candidate schema identity is unsupported")
      end
    end

    def versioned_envelope? : Bool
      @candidate_schema_version == 5
    end
  end
end
