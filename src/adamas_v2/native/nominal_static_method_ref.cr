require "sync/mutex"

module AdamasV2
  # Opaque identity for one immutable nominal static-method table. A ref is
  # meaningful only when resolved by the index that owns this identity.
  class NominalStaticMethodTableOwner
    @@mutex = Sync::Mutex.new
    @@next_nonce = 0_u64

    @nonce : UInt64

    def self.issue : NominalStaticMethodTableOwner
      nonce = @@mutex.synchronize do
        raise OverflowError.new("nominal method table owner space exhausted") if @@next_nonce == UInt64::MAX

        @@next_nonce += 1_u64
      end
      new(nonce)
    end

    private def initialize(@nonce : UInt64)
    end

    def ==(other : self) : Bool
      @nonce == other.@nonce
    end

    def hash(hasher)
      @nonce.hash(hasher)
    end
  end

  # A method-table handle is deliberately distinct from FunctionRef. It does
  # not grant lookup authority; the owning immutable index or graph validator
  # must validate the table owner and dense slot against its source-bound entry.
  class NominalStaticMethodRef
    class OwnerMismatchError < ArgumentError
    end

    class InvalidIndexError < ArgumentError
    end

    getter slot : Int64

    @owner : NominalStaticMethodTableOwner

    def self.issue(owner : NominalStaticMethodTableOwner, slot : Int64) : NominalStaticMethodRef
      new(owner, slot)
    end

    private def initialize(@owner : NominalStaticMethodTableOwner, @slot : Int64)
    end

    def ==(other : self) : Bool
      return false unless self.class == NominalStaticMethodRef && other.class == NominalStaticMethodRef
      return false unless @owner.class == NominalStaticMethodTableOwner && other.@owner.class == NominalStaticMethodTableOwner

      @owner == other.@owner && @slot == other.@slot
    end

    def hash(hasher)
      @owner.hash(hasher)
      @slot.hash(hasher)
    end

    def validate_for!(expected_owner : NominalStaticMethodTableOwner, record_count : Int64) : Nil
      unless self.class == NominalStaticMethodRef
        raise ArgumentError.new("nominal method reference must be an exact ref")
      end
      unless @owner.class == NominalStaticMethodTableOwner && expected_owner.class == NominalStaticMethodTableOwner
        raise OwnerMismatchError.new("nominal method reference requires exact table owners")
      end

      unless @owner == expected_owner
        raise OwnerMismatchError.new("nominal method reference belongs to a different index")
      end

      if @slot < 0 || @slot >= record_count
        raise InvalidIndexError.new("nominal method reference slot is out of range")
      end
    end
  end
end
