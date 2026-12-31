require "./project_hir_typed_call_types"

module AdamasV2
  enum ProjectHirBuiltinTypeConstructor
    Array
  end

  # Exact identity for a direct source-owned root nominal in one sealed project
  # snapshot. The displayed name is descriptive; equality uses snapshot and slot.
  class ProjectHirSourceRootTypeKey < ProjectHirTypeKey
    @snapshot_identity : ProjectNominalSnapshotIdentity
    @slot_id : Int64
    @printable_name : String

    def initialize(snapshot : ProjectNominalIndexSnapshot, slot : ProjectNominalSlotView)
      raise ArgumentError.new("source-root type key requires an exact nominal snapshot") unless snapshot.class == ProjectNominalIndexSnapshot
      raise ArgumentError.new("source-root type key requires an exact nominal slot") unless slot.class == ProjectNominalSlotView
      canonical = snapshot.root_slot_named(slot.name)
      raise ArgumentError.new("source-root type key requires a canonical direct root slot") unless canonical && canonical.same?(slot)
      parent = snapshot.parent_slot(slot)
      raise ArgumentError.new("source-root type key requires a canonical root parent") unless parent && snapshot.root_namespace?(parent.namespace_ref)

      @snapshot_identity = snapshot.identity
      @slot_id = slot.id
      @printable_name = String.new(slot.name.to_slice)
    end

    def printable_name : String
      String.new(@printable_name.to_slice)
    end

    def belongs_to?(snapshot : ProjectNominalIndexSnapshot) : Bool
      snapshot.class == ProjectNominalIndexSnapshot && @snapshot_identity.same?(snapshot.identity)
    end

    def identifies?(slot : ProjectNominalSlotView) : Bool
      slot.class == ProjectNominalSlotView && @slot_id == slot.id && @printable_name == slot.name
    end

    def to_s(io : IO) : Nil
      io << @printable_name
    end

    def ==(other : ProjectHirTypeKey) : Bool
      other.class == ProjectHirSourceRootTypeKey &&
        @snapshot_identity.same?(other.as?(ProjectHirSourceRootTypeKey).not_nil!.@snapshot_identity) &&
        @slot_id == other.as?(ProjectHirSourceRootTypeKey).not_nil!.@slot_id
    end

    def hash(hasher)
      self.class.hash(hasher)
      @snapshot_identity.hash(hasher)
      @slot_id.hash(hasher)
    end
  end

  # Applications are invariant. Source generic constructors are carried only
  # as exact identities; this key does not assert any generic ancestry.
  class ProjectHirApplicationTypeKey < ProjectHirTypeKey
    getter constructor : ProjectHirBuiltinTypeConstructor | ProjectHirSourceRootTypeKey
    getter argument : ProjectHirTypeKey

    def initialize(
      @constructor : ProjectHirBuiltinTypeConstructor | ProjectHirSourceRootTypeKey,
      @argument : ProjectHirTypeKey,
    )
      unless @constructor.class == ProjectHirBuiltinTypeConstructor || @constructor.class == ProjectHirSourceRootTypeKey
        raise ArgumentError.new("application type constructor has an unsupported class")
      end
      unless @argument.class.in?(
               ProjectHirPrimitiveTypeKey,
               ProjectHirSourceRootTypeKey,
               ProjectHirApplicationTypeKey,
               ProjectHirStaticArrayTypeKey
             )
        raise ArgumentError.new("application type argument has an unsupported class")
      end
    end

    def to_s(io : IO) : Nil
      @constructor.to_s(io)
      io << '('
      @argument.to_s(io)
      io << ')'
    end

    def ==(other : ProjectHirTypeKey) : Bool
      other.class == ProjectHirApplicationTypeKey &&
        @constructor == other.as?(ProjectHirApplicationTypeKey).not_nil!.@constructor &&
        @argument == other.as?(ProjectHirApplicationTypeKey).not_nil!.@argument
    end

    def hash(hasher)
      self.class.hash(hasher)
      @constructor.hash(hasher)
      @argument.hash(hasher)
    end
  end

  # StaticArray keeps its element type and positive Int32 count as separate
  # identity components. The count is not another type argument.
  class ProjectHirStaticArrayTypeKey < ProjectHirTypeKey
    getter element : ProjectHirTypeKey
    getter length : Int32

    def initialize(@element : ProjectHirTypeKey, @length : Int32)
      unless @element.class.in?(
               ProjectHirPrimitiveTypeKey,
               ProjectHirSourceRootTypeKey,
               ProjectHirApplicationTypeKey,
               ProjectHirStaticArrayTypeKey
             )
        raise ArgumentError.new("static array element has an unsupported class")
      end
      raise ArgumentError.new("static array length must be positive") unless @length > 0
    end

    def to_s(io : IO) : Nil
      io << "StaticArray(" << @element << ", " << @length << ')'
    end

    def ==(other : ProjectHirTypeKey) : Bool
      other.class == ProjectHirStaticArrayTypeKey &&
        @element == other.as?(ProjectHirStaticArrayTypeKey).not_nil!.@element &&
        @length == other.as?(ProjectHirStaticArrayTypeKey).not_nil!.@length
    end

    def hash(hasher)
      self.class.hash(hasher)
      @element.hash(hasher)
      @length.hash(hasher)
    end
  end
end
