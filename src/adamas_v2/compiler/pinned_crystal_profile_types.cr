module AdamasV2
  enum PinnedProfileRefusalCode
    AuthorityUnavailable
    AuthorityTooLarge
    MalformedAuthority
    DuplicateAuthorityKey
    UnknownAuthorityKey
    AuthorityBindingMismatch
    InventoryMismatch
    RootMismatch
    TargetMismatch
    InvalidRoot
    StaleProfile
    CandidateBlocked
  end

  class PinnedProfileRefusal
    getter code : PinnedProfileRefusalCode
    @message : String

    def initialize(@code : PinnedProfileRefusalCode, message : String)
      @message = String.new(message.to_slice)
    end

    def message : String
      String.new(@message.to_slice)
    end
  end

  enum PinnedRequireRefusalCode
    InvalidProfile
    TargetMismatch
    UnsupportedRequire
    OriginMismatch
    NotRegular
    Blocked
    StaleProfile
    CaptureFailure
    CaptureMismatch
  end

  class PinnedRequireNotFound
    @literal : String
    @origin_root_id : String?
    @target : String

    def initialize(literal : String, origin_root_id : String?, target : String)
      @literal = String.new(literal.to_slice)
      @origin_root_id = origin_root_id.try { |value| String.new(value.to_slice) }
      @target = String.new(target.to_slice)
    end

    def literal : String
      String.new(@literal.to_slice)
    end

    def origin_root_id : String?
      @origin_root_id.try { |value| String.new(value.to_slice) }
    end

    def target : String
      String.new(@target.to_slice)
    end
  end

  class PinnedRequireRefusal
    getter code : PinnedRequireRefusalCode
    @message : String
    @literal : String
    @origin_root_id : String?
    @target : String

    def initialize(@code : PinnedRequireRefusalCode, message : String, literal : String, origin_root_id : String?, target : String)
      @message = String.new(message.to_slice)
      @literal = String.new(literal.to_slice)
      @origin_root_id = origin_root_id.try { |value| String.new(value.to_slice) }
      @target = String.new(target.to_slice)
    end

    def message : String
      String.new(@message.to_slice)
    end

    def literal : String
      String.new(@literal.to_slice)
    end

    def origin_root_id : String?
      @origin_root_id.try { |value| String.new(value.to_slice) }
    end

    def target : String
      String.new(@target.to_slice)
    end
  end

  class PinnedRequireSelected
    @canonical_path : String
    @origin_root_id : String
    @resolution_root_id : String
    @target : String
    @search_root_id : String
    getter expansion_ordinal : Int32?
    getter expected_bytes : Int64
    @expected_sha256 : String

    def initialize(
      canonical_path : String,
      origin_root_id : String,
      resolution_root_id : String,
      target : String,
      search_root_id : String,
      @expansion_ordinal : Int32?,
      @expected_bytes : Int64,
      expected_sha256 : String,
    )
      @canonical_path = String.new(canonical_path.to_slice)
      @origin_root_id = String.new(origin_root_id.to_slice)
      @resolution_root_id = String.new(resolution_root_id.to_slice)
      @target = String.new(target.to_slice)
      @search_root_id = String.new(search_root_id.to_slice)
      @expected_sha256 = String.new(expected_sha256.to_slice)
    end

    def canonical_path : String
      String.new(@canonical_path.to_slice)
    end

    def origin_root_id : String
      String.new(@origin_root_id.to_slice)
    end

    def resolution_root_id : String
      String.new(@resolution_root_id.to_slice)
    end

    def target : String
      String.new(@target.to_slice)
    end

    def search_root_id : String
      String.new(@search_root_id.to_slice)
    end

    def expected_sha256 : String
      String.new(@expected_sha256.to_slice)
    end
  end

  # A relative wildcard is one locked, ordered expansion. Empty selections
  # represent an existing directory with no matching .cr files.
  class PinnedRequireExpansion
    @selections : Array(PinnedRequireSelected)
    @origin_root_id : String
    @target : String
    @search_root_id : String

    def initialize(selections : Array(PinnedRequireSelected), origin_root_id : String, target : String, search_root_id : String)
      @selections = selections.dup
      @origin_root_id = String.new(origin_root_id.to_slice)
      @target = String.new(target.to_slice)
      @search_root_id = String.new(search_root_id.to_slice)
    end

    def selections : Array(PinnedRequireSelected)
      @selections.dup
    end

    def origin_root_id : String
      String.new(@origin_root_id.to_slice)
    end

    def target : String
      String.new(@target.to_slice)
    end

    def search_root_id : String
      String.new(@search_root_id.to_slice)
    end
  end

  alias PinnedRequireResolution = PinnedRequireSelected | PinnedRequireExpansion | PinnedRequireNotFound | PinnedRequireRefusal

  class PinnedRequireCaptureSuccess
    getter captured : CapturedUnit
    getter selection : PinnedRequireSelected

    def initialize(@captured : CapturedUnit, @selection : PinnedRequireSelected)
    end
  end

  class PinnedRequireCaptureRefusal
    getter code : PinnedRequireRefusalCode
    getter selection : PinnedRequireSelected?
    getter failure : SourceCaptureFailure?
    @message : String

    def initialize(@code : PinnedRequireRefusalCode, message : String, @selection : PinnedRequireSelected? = nil, @failure : SourceCaptureFailure? = nil)
      @message = String.new(message.to_slice)
    end

    def message : String
      String.new(@message.to_slice)
    end
  end

  alias PinnedRequireCaptureResult = PinnedRequireCaptureSuccess | PinnedRequireCaptureRefusal

  class PinnedRequireRevalidationSuccess
    getter captured : CapturedUnit

    def initialize(@captured : CapturedUnit)
    end
  end

  class PinnedRequireRevalidationRefusal
    getter code : PinnedRequireRefusalCode
    getter captured : CapturedUnit
    getter failure : SourceRevalidationFailure?
    @message : String

    def initialize(@code : PinnedRequireRefusalCode, message : String, @captured : CapturedUnit, @failure : SourceRevalidationFailure? = nil)
      @message = String.new(message.to_slice)
    end

    def message : String
      String.new(@message.to_slice)
    end
  end

  alias PinnedRequireRevalidation = PinnedRequireRevalidationSuccess | PinnedRequireRevalidationRefusal
end
