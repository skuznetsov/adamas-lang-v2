module AdamasV2
  enum ProjectHirPrimitiveAuthorityRefusalCode
    InvalidProfile
    IncompleteSourceCoverage
    AmbiguousNominalContribution
    PrimitiveTypeCollision
    CoreSourceUnavailable
    CoreSourceMismatch
  end

  class ProjectHirPrimitiveAuthorityRefusal
    getter code : ProjectHirPrimitiveAuthorityRefusalCode
    @message : String

    def initialize(@code : ProjectHirPrimitiveAuthorityRefusalCode, message : String)
      @message = String.new(message.to_slice)
    end

    def message : String
      String.new(@message.to_slice)
    end
  end

  enum ProjectHirPrimitiveEvidenceRole
    TypeAnnotation
    Literal
  end

  enum ProjectHirPrimitiveUnknownReason
    ForeignSourceHandle
    UnsupportedTypeSyntax
    UnsupportedLiteralSyntax
    InvalidInt32Literal
  end

  class ProjectHirPrimitiveUnknown
    getter reason : ProjectHirPrimitiveUnknownReason
    getter source_handle : ProjectHirNodeHandle?

    def initialize(@reason : ProjectHirPrimitiveUnknownReason, @source_handle : ProjectHirNodeHandle? = nil)
    end
  end

  # Evidence is useful only after ProjectHirPrimitiveAuthority validates that
  # this exact object was issued for its exact source snapshot.
  class ProjectHirPrimitiveEvidence
    getter source_handle : ProjectHirNodeHandle
    getter role : ProjectHirPrimitiveEvidenceRole
    getter primitive_type : ProjectHirPrimitiveType
    getter int32_value : Int32?
    getter bool_value : Bool?

    def initialize(
      @source_handle : ProjectHirNodeHandle,
      @role : ProjectHirPrimitiveEvidenceRole,
      @primitive_type : ProjectHirPrimitiveType,
      @int32_value : Int32? = nil,
      @bool_value : Bool? = nil,
    )
      raise ArgumentError.new("primitive evidence requires an exact HIR source handle") unless @source_handle.class == ProjectHirNodeHandle
      if @role.type_annotation?
        raise ArgumentError.new("type-annotation evidence cannot contain a literal value") unless @int32_value.nil? && @bool_value.nil?
      elsif @primitive_type.int32?
        raise ArgumentError.new("Int32 literal evidence requires only an Int32 value") unless !@int32_value.nil? && @bool_value.nil?
      else
        raise ArgumentError.new("Bool literal evidence requires only a Bool value") unless !@bool_value.nil? && @int32_value.nil?
      end
    end
  end

  class ProjectHirPrimitiveKnown
    getter evidence : ProjectHirPrimitiveEvidence

    def initialize(@evidence : ProjectHirPrimitiveEvidence)
      raise ArgumentError.new("primitive Known result requires exact evidence") unless @evidence.class == ProjectHirPrimitiveEvidence
    end
  end

  alias ProjectHirPrimitiveResolution = ProjectHirPrimitiveKnown | ProjectHirPrimitiveUnknown

  class ProjectHirPrimitiveCoreSourceBinding
    @relative_path : String
    getter byte_count : Int64
    @sha256 : String

    def initialize(relative_path : String, @byte_count : Int64, sha256 : String)
      @relative_path = String.new(relative_path.to_slice)
      @sha256 = String.new(sha256.to_slice)
    end

    def relative_path : String
      String.new(@relative_path.to_slice)
    end

    def sha256 : String
      String.new(@sha256.to_slice)
    end
  end

  # This authority proves only a bounded primitive source boundary. Pinned core
  # captures are locked provenance, not parsed core-language semantics.
  class ProjectHirPrimitiveAuthority
    private CORE_SOURCE_ROWS = {
      {"int.cr", 76_929_i64, "724c2a98c24ddb251a9c05a928c5d0f387834262483badda37a496228e4416ed"},
      {"bool.cr", 1_758_i64, "64de537fcf7a55b3901bf9e792c5f3dfc705c06aba34118ea4942ae00bf810a6"},
      {"primitives.cr", 18_146_i64, "62fe263764198ee4be5ca4a3f5f723686fb233ce2201212927aa911093de80cf"},
    }

    @sources : ProjectHirSourceSnapshot
    @environment : PinnedCrystalSourceEnvironment
    @core_captures : Array(PinnedRequireCaptureSuccess)
    @issued : Hash(Tuple(ProjectNominalNodeRef, ProjectHirPrimitiveEvidenceRole), ProjectHirPrimitiveEvidence)

    private def initialize(
      @sources : ProjectHirSourceSnapshot,
      @environment : PinnedCrystalSourceEnvironment,
      captures : Array(PinnedRequireCaptureSuccess),
    )
      @core_captures = captures.dup
      @issued = {} of Tuple(ProjectNominalNodeRef, ProjectHirPrimitiveEvidenceRole) => ProjectHirPrimitiveEvidence
    end

    def self.bind(
      sources : ProjectHirSourceSnapshot,
      environment : PinnedCrystalSourceEnvironment,
    ) : ProjectHirPrimitiveAuthority | ProjectHirPrimitiveAuthorityRefusal
      unless sources.class == ProjectHirSourceSnapshot && environment.class == PinnedCrystalSourceEnvironment
        return refusal(ProjectHirPrimitiveAuthorityRefusalCode::InvalidProfile, "primitive authority requires exact source and pinned-environment classes")
      end
      unless locked_profile?(environment)
        return refusal(ProjectHirPrimitiveAuthorityRefusalCode::InvalidProfile, "pinned environment differs from the product-locked primitive profile")
      end

      source_result = validate_source_coverage(sources)
      return source_result if source_result.is_a?(ProjectHirPrimitiveAuthorityRefusal)

      captures = capture_core_sources(environment)
      return captures if captures.is_a?(ProjectHirPrimitiveAuthorityRefusal)
      new(sources, environment, captures.as(Array(PinnedRequireCaptureSuccess)))
    rescue ex : ArgumentError | IndexError | TypeCastError | File::Error | IO::Error
      refusal(ProjectHirPrimitiveAuthorityRefusalCode::IncompleteSourceCoverage, "source snapshot or pinned core provenance could not be validated")
    end

    # Call this before consuming any evidence field. The identity check rejects
    # structurally identical evidence constructed by callers or another issuer.
    def self.assert_issued_current!(
      authority : ProjectHirPrimitiveAuthority,
      evidence : ProjectHirPrimitiveEvidence,
    ) : Nil
      raise ArgumentError.new("primitive authority has an unsupported class") unless authority.class == ProjectHirPrimitiveAuthority
      authority.assert_issued_current!(evidence)
    end

    def self.assert_bound_to!(
      authority : ProjectHirPrimitiveAuthority,
      sources : ProjectHirSourceSnapshot,
      environment : PinnedCrystalSourceEnvironment,
    ) : Nil
      raise ArgumentError.new("primitive authority has an unsupported class") unless authority.class == ProjectHirPrimitiveAuthority
      authority.assert_bound_to!(sources, environment)
    end

    def resolve_type_annotation(handle : ProjectHirNodeHandle) : ProjectHirPrimitiveResolution
      classification = classify(handle, ProjectHirPrimitiveEvidenceRole::TypeAnnotation)
      case classification
      when Tuple(ProjectHirPrimitiveType, Int32?, Bool?)
        type, int32_value, bool_value = classification
        ProjectHirPrimitiveKnown.new(issue(handle, ProjectHirPrimitiveEvidenceRole::TypeAnnotation, type, int32_value, bool_value))
      when ProjectHirPrimitiveUnknownReason
        ProjectHirPrimitiveUnknown.new(classification, handle)
      else
        raise ArgumentError.new("primitive type classifier returned an unsupported result")
      end
    end

    def resolve_literal(handle : ProjectHirNodeHandle) : ProjectHirPrimitiveResolution
      classification = classify(handle, ProjectHirPrimitiveEvidenceRole::Literal)
      case classification
      when Tuple(ProjectHirPrimitiveType, Int32?, Bool?)
        type, int32_value, bool_value = classification
        ProjectHirPrimitiveKnown.new(issue(handle, ProjectHirPrimitiveEvidenceRole::Literal, type, int32_value, bool_value))
      when ProjectHirPrimitiveUnknownReason
        ProjectHirPrimitiveUnknown.new(classification, handle)
      else
        raise ArgumentError.new("primitive literal classifier returned an unsupported result")
      end
    end

    def assert_bound_to!(sources : ProjectHirSourceSnapshot, environment : PinnedCrystalSourceEnvironment) : Nil
      assert_bound_objects!(sources, environment)
    end

    def assert_issued_current!(evidence : ProjectHirPrimitiveEvidence) : Nil
      assert_issued_record!(evidence)
    end

    def core_source_bindings : Array(ProjectHirPrimitiveCoreSourceBinding)
      CORE_SOURCE_ROWS.each_with_index.map do |row, index|
        relative_path, expected_bytes, expected_sha256 = row
        capture = @core_captures[index]? || raise ArgumentError.new("primitive core capture set is incomplete")
        selection = capture.selection
        captured = capture.captured
        unless selection.expected_bytes == expected_bytes && selection.expected_sha256 == expected_sha256 &&
               captured.byte_count == expected_bytes && captured.content_sha256 == expected_sha256
          raise ArgumentError.new("primitive core capture no longer matches its locked source row")
        end
        ProjectHirPrimitiveCoreSourceBinding.new(
          relative_path,
          expected_bytes,
          expected_sha256,
        )
      end.to_a
    end

    private def assert_bound_objects!(sources : ProjectHirSourceSnapshot, environment : PinnedCrystalSourceEnvironment) : Nil
      raise ArgumentError.new("primitive authority is bound to another source snapshot") unless sources.class == ProjectHirSourceSnapshot && @sources.same?(sources)
      raise ArgumentError.new("primitive authority is bound to another pinned environment") unless environment.class == PinnedCrystalSourceEnvironment && @environment.same?(environment)
    end

    private def assert_issued_record!(evidence : ProjectHirPrimitiveEvidence) : Nil
      raise ArgumentError.new("primitive evidence has an unsupported class") unless evidence.class == ProjectHirPrimitiveEvidence
      source_handle = evidence.source_handle
      @sources.resolve(source_handle)
      issued = @issued[{source_handle.source_ref, evidence.role}]?
      raise ArgumentError.new("primitive evidence was not issued by this exact authority") unless issued && issued.not_nil!.same?(evidence)

      current = classify(source_handle, evidence.role)
      unless current.is_a?(Tuple(ProjectHirPrimitiveType, Int32?, Bool?)) &&
             current == {evidence.primitive_type, evidence.int32_value, evidence.bool_value}
        raise ArgumentError.new("primitive evidence no longer matches its source handle")
      end
    end

    private def classify(
      handle : ProjectHirNodeHandle,
      role : ProjectHirPrimitiveEvidenceRole,
    ) : Tuple(ProjectHirPrimitiveType, Int32?, Bool?) | ProjectHirPrimitiveUnknownReason
      return ProjectHirPrimitiveUnknownReason::ForeignSourceHandle unless handle.class == ProjectHirNodeHandle
      node = @sources.resolve(handle)
      case role
      when .type_annotation?
        return ProjectHirPrimitiveUnknownReason::UnsupportedTypeSyntax unless node.kind.path? && node.path_is_absolute && node.children.size == 1
        tree = @sources.tree_for(handle.source_ref.unit_key)
        segment = tree.resolve(node.children.first)
        return ProjectHirPrimitiveUnknownReason::UnsupportedTypeSyntax unless segment.kind.path_segment? && segment.children.empty?
        case segment.name
        when "Int32"
          {ProjectHirPrimitiveType::Int32, nil, nil}
        when "Bool"
          {ProjectHirPrimitiveType::Bool, nil, nil}
        else
          ProjectHirPrimitiveUnknownReason::UnsupportedTypeSyntax
        end
      when .literal?
        if node.kind.bool_literal? && node.children.empty?
          case node.value
          when "true"
            {ProjectHirPrimitiveType::Bool, nil, true}
          when "false"
            {ProjectHirPrimitiveType::Bool, nil, false}
          else
            ProjectHirPrimitiveUnknownReason::UnsupportedLiteralSyntax
          end
        elsif node.kind.number_literal?
          decimal_int32_literal(node)
        else
          ProjectHirPrimitiveUnknownReason::UnsupportedLiteralSyntax
        end
      else
        ProjectHirPrimitiveUnknownReason::UnsupportedLiteralSyntax
      end
    rescue ex : ArgumentError | IndexError | TypeCastError
      ProjectHirPrimitiveUnknownReason::ForeignSourceHandle
    end

    private def decimal_int32_literal(node : SyntaxNode) : Tuple(ProjectHirPrimitiveType, Int32?, Bool?) | ProjectHirPrimitiveUnknownReason
      payload = node.integer_literal
      return ProjectHirPrimitiveUnknownReason::UnsupportedLiteralSyntax unless payload && payload.kind == IntegerLiteralKind::DecimalInt32
      # The parser can preserve a signed numeric token as one NumberLiteral
      # node. Signed forms represent unary operations in Crystal, so only
      # unsigned source spellings are admitted as literal values here.
      return ProjectHirPrimitiveUnknownReason::UnsupportedLiteralSyntax if payload.raw_spelling.starts_with?('+') || payload.raw_spelling.starts_with?('-')
      result = BaseAwareIntegerLiteral.inspect(payload.raw_spelling)
      unless result.status.valid? && result.kind == IntegerLiteralKind::DecimalInt32 && result.value == payload.value
        return ProjectHirPrimitiveUnknownReason::InvalidInt32Literal
      end
      value = result.value
      return ProjectHirPrimitiveUnknownReason::InvalidInt32Literal unless value.is_a?(Int64) && value >= Int32::MIN.to_i64 && value <= Int32::MAX.to_i64
      {ProjectHirPrimitiveType::Int32, value.to_i32, nil}
    end

    private def issue(
      handle : ProjectHirNodeHandle,
      role : ProjectHirPrimitiveEvidenceRole,
      type : ProjectHirPrimitiveType,
      int32_value : Int32?,
      bool_value : Bool?,
    ) : ProjectHirPrimitiveEvidence
      key = {handle.source_ref, role}
      if existing = @issued[key]?
        return existing
      end
      evidence = ProjectHirPrimitiveEvidence.new(handle, role, type, int32_value, bool_value)
      @issued[key] = evidence
      evidence
    end

    private def self.locked_profile?(environment : PinnedCrystalSourceEnvironment) : Bool
      profile = environment.profile
      profile.class == PinnedCrystalProfileDescriptor &&
        environment.target == PinnedCrystalProfileLock::TARGET &&
        profile.target == PinnedCrystalProfileLock::TARGET &&
        profile.authority_sha256 == PinnedCrystalProfileLock::AUTHORITY_SHA256 &&
        profile.crystal_version == PinnedCrystalProfileLock::CRYSTAL_VERSION &&
        profile.crystal_commit == PinnedCrystalProfileLock::CRYSTAL_COMMIT &&
        profile.crystal_path_sha256 == PinnedCrystalProfileLock::CRYSTAL_PATH_SHA256 &&
        profile.pin_src_inventory_sha256 == PinnedCrystalProfileLock::PIN_SRC_INVENTORY_SHA256 &&
        profile.pin_lib_inventory_sha256 == PinnedCrystalProfileLock::PIN_LIB_INVENTORY_SHA256
    end

    private def self.validate_source_coverage(sources : ProjectHirSourceSnapshot) : Nil | ProjectHirPrimitiveAuthorityRefusal
      nominal = sources.nominal_index
      inventory = ProjectDeclarationInventory.from_snapshot(sources)
      unless nominal.source_declaration_coverage_state.complete? &&
             inventory.coverage_state.complete? &&
             nominal.source_declaration_unknowns.empty? &&
             inventory.unknowns.empty?
        return refusal(ProjectHirPrimitiveAuthorityRefusalCode::IncompleteSourceCoverage, "primitive authority requires complete declaration accounting and a barrier-free call inventory")
      end

      root = nominal.root_namespace_ref
      if nominal.footprints.any? { |footprint| footprint.could_affect?(root.id, "Int32") || footprint.could_affect?(root.id, "Bool") }
        return refusal(ProjectHirPrimitiveAuthorityRefusalCode::AmbiguousNominalContribution, "an unresolved nominal contribution can affect a root primitive name")
      end

      nominal.source_declaration_events.each do |event|
        next unless event.declaration_kind.in?(
                      ProjectDeclarationKind::Class,
                      ProjectDeclarationKind::Struct,
                      ProjectDeclarationKind::Module,
                      ProjectDeclarationKind::Enum,
                    )
        slot = nominal.slot_for_declaration(event.source_ref)
        return refusal(ProjectHirPrimitiveAuthorityRefusalCode::AmbiguousNominalContribution, "nominal declaration has no canonical source-owned slot") unless slot
        parent = nominal.parent_slot(slot.not_nil!)
        return refusal(ProjectHirPrimitiveAuthorityRefusalCode::AmbiguousNominalContribution, "nominal declaration has no canonical parent slot") unless parent
        if nominal.root_namespace?(parent.not_nil!.namespace_ref) && slot.not_nil!.name.in?("Int32", "Bool")
          return refusal(ProjectHirPrimitiveAuthorityRefusalCode::PrimitiveTypeCollision, "the application closure contributes to a locked root primitive name")
        end
      end
      nil
    rescue ex : ArgumentError | IndexError | TypeCastError
      refusal(ProjectHirPrimitiveAuthorityRefusalCode::IncompleteSourceCoverage, "declaration contribution ownership could not be validated")
    end

    private def self.capture_core_sources(environment : PinnedCrystalSourceEnvironment) : Array(PinnedRequireCaptureSuccess) | ProjectHirPrimitiveAuthorityRefusal
      root = environment.canonical_root_for("pin-src")
      resolution_root_id = environment.provider_resolution_root_id("pin-src")
      return refusal(ProjectHirPrimitiveAuthorityRefusalCode::CoreSourceUnavailable, "pinned source root has no locked provider") unless root && resolution_root_id

      captures = [] of PinnedRequireCaptureSuccess
      CORE_SOURCE_ROWS.each_with_index do |row, index|
        relative_path, expected_bytes, expected_sha256 = row
        entry = environment.authority_entry("pin-src", relative_path)
        unless entry && entry.kind == PinnedCrystalProfile::EntryKind::File &&
               entry.byte_count == expected_bytes && entry.sha256 == expected_sha256
          return refusal(ProjectHirPrimitiveAuthorityRefusalCode::CoreSourceMismatch, "pinned primitive source row differs from its reviewed source identity")
        end

        canonical_path = File.realpath(File.join(root.not_nil!, relative_path))
        selection = PinnedRequireSelected.new(
          canonical_path,
          "pin-src",
          resolution_root_id.not_nil!,
          environment.target,
          "primitive-authority:pin-src",
          nil,
          expected_bytes,
          expected_sha256,
        )
        case captured = environment.capture(selection, index.to_u64, PinnedCrystalProfileLock::SELECTED_SOURCE_MAX_BYTES)
        when PinnedRequireCaptureSuccess
          captures << captured
        when PinnedRequireCaptureRefusal
          return refusal(ProjectHirPrimitiveAuthorityRefusalCode::CoreSourceMismatch, "pinned primitive source bytes could not be authenticated")
        else
          return refusal(ProjectHirPrimitiveAuthorityRefusalCode::CoreSourceMismatch, "pinned primitive capture returned an unsupported result")
        end
      end
      captures
    rescue ex : ArgumentError | IndexError | File::Error | IO::Error
      refusal(ProjectHirPrimitiveAuthorityRefusalCode::CoreSourceUnavailable, "pinned primitive source files could not be captured")
    end

    private def self.refusal(code : ProjectHirPrimitiveAuthorityRefusalCode, message : String) : ProjectHirPrimitiveAuthorityRefusal
      ProjectHirPrimitiveAuthorityRefusal.new(code, message)
    end
  end
end
