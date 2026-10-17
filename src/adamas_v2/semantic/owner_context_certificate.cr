module AdamasV2
  enum OwnerContextUnavailableReason
    UnsupportedSemanticProfile
    InvalidParseResult
    SnapshotMismatch
    UnsupportedOwnerShape
    UnsupportedUnitEffects
    ProfileRootCollision
    OwnerNotCertified
  end

  abstract class OwnerContextIssueResult
  end

  class OwnerContextIssued < OwnerContextIssueResult
    getter certificate : OwnerContextCertificate

    def initialize(@certificate : OwnerContextCertificate)
    end
  end

  class OwnerContextUnavailable < OwnerContextIssueResult
    getter reason : OwnerContextUnavailableReason
    getter message : String

    def initialize(@reason : OwnerContextUnavailableReason, message : String)
      @message = message.dup
    end
  end

  private class OwnerContextOwnerBinding
    getter declaration_ref : NodeRef
    getter name_path_ref : NodeRef
    getter name_ref : NodeRef
    getter name : String

    def initialize(@declaration_ref : NodeRef, @name_path_ref : NodeRef, @name_ref : NodeRef, name : String)
      @name = name.dup
    end
  end

  private class OwnerContextValidatedUnit
    getter revision : SourceRevision
    getter tree : SyntaxTree
    getter snapshot : NominalIndexSnapshot
    getter node_count : Int64
    getter owners : Hash(NodeRef, OwnerContextOwnerBinding)

    def initialize(@revision : SourceRevision, @tree : SyntaxTree, @snapshot : NominalIndexSnapshot, node_count : Int64, owners : Hash(NodeRef, OwnerContextOwnerBinding))
      @node_count = node_count
      @owners = owners.dup
    end
  end

  private class OwnerContextUnitValidator
    def self.validate(parse_result : ParseResult, snapshot : NominalIndexSnapshot) : OwnerContextValidatedUnit | OwnerContextUnavailable
      unless parse_result.status.complete? && parse_result.issue.nil?
        return unavailable(OwnerContextUnavailableReason::InvalidParseResult, "owner context requires a complete parse result")
      end

      tree = parse_result.tree
      unless tree
        return unavailable(OwnerContextUnavailableReason::InvalidParseResult, "complete parse result has no syntax tree")
      end

      revision = parse_result.revision
      unless tree.revision.same?(revision) && tree.revision.id == revision.id &&
             snapshot.source_revision.same?(revision) && snapshot.arena_id == tree.arena_id
        return unavailable(OwnerContextUnavailableReason::SnapshotMismatch, "parse tree and nominal snapshot must bind the same source revision and arena")
      end

      nodes = tree.nodes
      node_count = nodes.size.to_i64
      tree.arena_id.validate_for!(revision)

      root_namespace = snapshot.root_namespace_ref
      unless root_namespace.owned_by?(snapshot.snapshot_id) && root_namespace.id == 0_i64
        return unavailable(OwnerContextUnavailableReason::SnapshotMismatch, "nominal snapshot has no canonical root namespace")
      end

      unless snapshot.require_refs.empty?
        return unavailable(OwnerContextUnavailableReason::UnsupportedUnitEffects, "required source units are outside the fixed owner profile")
      end
      unless snapshot.footprints.empty?
        return unavailable(OwnerContextUnavailableReason::UnsupportedUnitEffects, "nominal effects or unresolved registrations are outside the fixed owner profile")
      end

      root = tree.resolve(tree.root)
      root_refs = root.kind.expressions? ? root.children : [root.ref]
      root_nominals = [] of SyntaxNode
      root_nominal_refs = {} of NodeRef => Bool
      root_refs.each do |ref|
        node = tree.resolve(ref)
        next unless node.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef, SyntaxNodeKind::EnumDef)
        root_nominals << node
        root_nominal_refs[node.ref] = true
      end

      all_nominals = nodes.select do |node|
        node.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef, SyntaxNodeKind::EnumDef)
      end
      all_are_root_classes = all_nominals.all? do |node|
        node.kind.class_def? && root_nominal_refs.has_key?(node.ref)
      end
      unless all_nominals.size == root_nominals.size && all_are_root_classes
        return unavailable(OwnerContextUnavailableReason::UnsupportedOwnerShape, "only direct root non-abstract class declarations are certified")
      end

      bindings = {} of NodeRef => OwnerContextOwnerBinding
      event_by_declaration = snapshot.events.to_h { |event| {event.source_node_ref, event} }
      unless event_by_declaration.size == root_nominals.size && snapshot.events.size == root_nominals.size
        return unavailable(OwnerContextUnavailableReason::SnapshotMismatch, "nominal snapshot does not exactly cover direct root class declarations")
      end

      root_nominals.each_with_index do |owner, source_ordinal|
        unless owner.kind.class_def? && !owner.is_struct && !owner.is_abstract
          return unavailable(OwnerContextUnavailableReason::UnsupportedOwnerShape, "owner must be a direct root concrete class")
        end

        children = owner.children
        unless children.size == 2
          return unavailable(OwnerContextUnavailableReason::UnsupportedOwnerShape, "owner must have one simple path and no generic or explicit-parent header")
        end

        path = tree.resolve(children[0])
        unless path.kind.path? && !path.path_is_absolute && path.children.size == 1
          return unavailable(OwnerContextUnavailableReason::UnsupportedOwnerShape, "owner path must be one relative root segment")
        end

        name_ref = path.children.first
        name_node = tree.resolve(name_ref)
        name = name_node.name
        unless name_node.kind.path_segment? && name
          return unavailable(OwnerContextUnavailableReason::UnsupportedOwnerShape, "owner path must contain one source-owned name")
        end
        owner_name = name.not_nil!
        if OwnerContextProfile.collides_with_root?(owner_name)
          return unavailable(OwnerContextUnavailableReason::ProfileRootCollision, "owner name collides with the authenticated default root registry")
        end

        body = tree.resolve(children[1])
        unless body.kind.nominal_body? && body.children.all? { |member| tree.resolve(member).kind.method_def? }
          return unavailable(OwnerContextUnavailableReason::UnsupportedUnitEffects, "class body contains an unclassified declaration-time effect")
        end

        event = event_by_declaration[owner.ref]?
        return unavailable(OwnerContextUnavailableReason::SnapshotMismatch, "owner declaration is absent from the nominal snapshot") unless event
        slot_id = event.slot_id
        unless event.state.registered? && slot_id
          return unavailable(OwnerContextUnavailableReason::UnsupportedUnitEffects, "owner registration is unresolved or incompatible")
        end
        registered_slot_id = slot_id.not_nil!

        slot = snapshot.slot_for_declaration(owner.ref)
        return unavailable(OwnerContextUnavailableReason::SnapshotMismatch, "owner declaration has no nominal slot") unless slot

        contributions = slot.contributions
        unless slot.namespace_ref.owned_by?(snapshot.snapshot_id) &&
               slot.parent_slot_id == 0_i64 && slot.namespace_ref.id == slot.id && slot.name == owner_name &&
               slot.kind.class? && slot.generic_header.nil? && slot.id == registered_slot_id && contributions.size == 1
          return unavailable(OwnerContextUnavailableReason::UnsupportedOwnerShape, "owner must contribute once to a fresh root class slot")
        end

        contribution = contributions.first
        unless contribution.source_revision.same?(revision) && contribution.arena_id == tree.arena_id &&
               contribution.node_ref == owner.ref && contribution.name_path_ref == path.ref &&
               contribution.span.start_byte == owner.span.start_byte && contribution.span.end_byte == owner.span.end_byte &&
               event.event_ordinal == contribution.event_ordinal && event.event_ordinal == source_ordinal &&
               event.path_segment_refs == path.children && event.footprints.empty?
          return unavailable(OwnerContextUnavailableReason::SnapshotMismatch, "nominal slot contribution does not match the source-owned class declaration")
        end

        bindings[owner.ref] = OwnerContextOwnerBinding.new(owner.ref, path.ref, name_ref, owner_name)
      end

      OwnerContextValidatedUnit.new(revision, tree, snapshot, node_count, bindings)
    rescue ex : ArgumentError | IndexError
      unavailable(OwnerContextUnavailableReason::SnapshotMismatch, "parse tree or nominal snapshot failed structural binding validation")
    end

    private def self.unavailable(reason : OwnerContextUnavailableReason, message : String) : OwnerContextUnavailable
      OwnerContextUnavailable.new(reason, message)
    end
  end

  class FreshRootClassOwner
    getter declaration_ref : NodeRef
    getter name_path_ref : NodeRef
    getter name_ref : NodeRef
    getter name : String

    @certificate : OwnerContextCertificate

    def initialize(@certificate : OwnerContextCertificate, @declaration_ref : NodeRef, @name_path_ref : NodeRef, @name_ref : NodeRef, name : String)
      @name = name.dup
    end

    def owned_by?(certificate : OwnerContextCertificate) : Bool
      self.class == FreshRootClassOwner && certificate.class == OwnerContextCertificate &&
        @certificate.same?(certificate) && certificate.authenticates_owner_proof?(self)
    end
  end

  class OwnerContextCertificate
    getter profile : NativeSemanticProfile
    getter revision : SourceRevision
    getter tree : SyntaxTree
    getter snapshot : NominalIndexSnapshot

    @node_count : Int64
    @owners : Hash(NodeRef, OwnerContextOwnerBinding)

    private def initialize(unit : OwnerContextValidatedUnit, @profile : NativeSemanticProfile)
      @revision = unit.revision
      @tree = unit.tree
      @snapshot = unit.snapshot
      @node_count = unit.node_count
      @owners = unit.owners.dup
    end

    def self.issue(
      parse_result : ParseResult,
      snapshot : NominalIndexSnapshot,
      profile : NativeSemanticProfile? = NativeSemanticProfile::NativeDefaultProfileV1,
    ) : OwnerContextIssueResult
      unless self == OwnerContextCertificate
        return OwnerContextUnavailable.new(OwnerContextUnavailableReason::UnsupportedSemanticProfile, "owner certificates cannot be issued through a subtype")
      end
      unless parse_result.class == ParseResult
        return OwnerContextUnavailable.new(OwnerContextUnavailableReason::InvalidParseResult, "owner context requires the compiler ParseResult type")
      end
      unless snapshot.class == NominalIndexSnapshot
        return OwnerContextUnavailable.new(OwnerContextUnavailableReason::SnapshotMismatch, "owner context requires the compiler nominal snapshot type")
      end
      tree = parse_result.tree
      unless tree && tree.not_nil!.class == SyntaxTree && parse_result.revision.class == SourceRevision
        return OwnerContextUnavailable.new(OwnerContextUnavailableReason::InvalidParseResult, "owner context requires the compiler syntax tree and source revision types")
      end

      unless profile == NativeSemanticProfile::NativeDefaultProfileV1
        return OwnerContextUnavailable.new(OwnerContextUnavailableReason::UnsupportedSemanticProfile, "only the compiler-owned default semantic profile is available")
      end

      validated = OwnerContextUnitValidator.validate(parse_result, snapshot)
      if unavailable = validated.as?(OwnerContextUnavailable)
        return unavailable
      end

      OwnerContextIssued.new(new(validated.as(OwnerContextValidatedUnit), profile.not_nil!))
    end

    def bound_to?(revision : SourceRevision, tree : SyntaxTree, snapshot : NominalIndexSnapshot) : Bool
      self.class == OwnerContextCertificate && revision.class == SourceRevision &&
        tree.class == SyntaxTree && snapshot.class == NominalIndexSnapshot &&
        @revision.same?(revision) && @tree.same?(tree) && @snapshot.same?(snapshot) &&
        @revision.id == revision.id && @tree.revision.same?(revision) &&
        @tree.arena_id == tree.arena_id && @node_count == tree.node_count &&
        @snapshot.source_revision.same?(revision) && @snapshot.arena_id == tree.arena_id
    end

    def certify_fresh_root_class(tree : SyntaxTree, declaration_ref : NodeRef) : FreshRootClassOwner | OwnerContextUnavailable
      unless self.class == OwnerContextCertificate && tree.class == SyntaxTree &&
             bound_to?(@revision, tree, @snapshot)
        return OwnerContextUnavailable.new(OwnerContextUnavailableReason::SnapshotMismatch, "owner proof requires the exact issued tree and snapshot")
      end

      binding = @owners[declaration_ref]?
      unless binding
        return OwnerContextUnavailable.new(OwnerContextUnavailableReason::OwnerNotCertified, "declaration is not a certified fresh root class")
      end

      FreshRootClassOwner.new(self, binding.declaration_ref, binding.name_path_ref, binding.name_ref, binding.name)
    rescue ex : ArgumentError | IndexError
      OwnerContextUnavailable.new(OwnerContextUnavailableReason::OwnerNotCertified, "declaration reference is not owned by the issued tree")
    end

    # Called by FreshRootClassOwner#owned_by?; public field construction alone
    # cannot mint a usable proof because every field is compared with the
    # issuer's source-validated owner binding.
    def authenticates_owner_proof?(proof : FreshRootClassOwner) : Bool
      return false unless self.class == OwnerContextCertificate && proof.class == FreshRootClassOwner
      return false unless proof.declaration_ref.owner == @tree.arena_id
      return false unless proof.name_path_ref.owner == @tree.arena_id && proof.name_ref.owner == @tree.arena_id

      binding = @owners[proof.declaration_ref]?
      return false unless binding

      binding.name_path_ref == proof.name_path_ref && binding.name_ref == proof.name_ref && binding.name == proof.name
    end
  end

  class OwnerContextIssuer
    def self.issue(
      parse_result : ParseResult,
      snapshot : NominalIndexSnapshot,
      profile : NativeSemanticProfile? = NativeSemanticProfile::NativeDefaultProfileV1,
    ) : OwnerContextIssueResult
      OwnerContextCertificate.issue(parse_result, snapshot, profile)
    end
  end
end
