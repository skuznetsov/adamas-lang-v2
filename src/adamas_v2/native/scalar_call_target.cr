require "sync/mutex"
require "./nominal_static_method_ref"

module AdamasV2
  # A unique compiler-issued owner for one typed function table.
  class FunctionProgramOwner
    @@mutex = Sync::Mutex.new
    @@next_nonce = 0_u64

    @nonce : UInt64

    def self.issue : FunctionProgramOwner
      nonce = @@mutex.synchronize do
        raise OverflowError.new("function program owner space exhausted") if @@next_nonce == UInt64::MAX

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

  # A candidate function-table handle. Programs validate both owner and slot
  # before indexing; possession of a handle is never table authority by itself.
  class FunctionRef
    class OwnerMismatchError < ArgumentError
    end

    class InvalidIndexError < ArgumentError
    end

    getter owner : FunctionProgramOwner
    getter slot : Int64

    def initialize(@owner : FunctionProgramOwner, @slot : Int64)
    end

    def ==(other : self) : Bool
      @owner == other.@owner && @slot == other.@slot
    end

    def hash(hasher)
      @owner.hash(hasher)
      @slot.hash(hasher)
    end

    def validate_for!(expected_owner : FunctionProgramOwner, function_count : Int64) : Nil
      unless @owner == expected_owner
        raise OwnerMismatchError.new("function reference belongs to a different program")
      end

      if @slot < 0 || @slot >= function_count
        raise InvalidIndexError.new("function reference slot is out of range")
      end
    end
  end

  # The scalar IR transports exactly one target lane. The wrapped references
  # keep their own owner and slot checks; this tag never turns one lane into
  # authority for the other.
  class ScalarCallTarget
    getter reference : FunctionRef | NominalStaticMethodRef

    def initialize(@reference : FunctionRef | NominalStaticMethodRef)
    end

    def function_ref : FunctionRef?
      @reference.as?(FunctionRef)
    end

    def nominal_static_method_ref : NominalStaticMethodRef?
      @reference.as?(NominalStaticMethodRef)
    end

    def function? : Bool
      @reference.is_a?(FunctionRef)
    end

    def nominal_static_method? : Bool
      @reference.is_a?(NominalStaticMethodRef)
    end

    def ==(other : self) : Bool
      @reference == other.@reference
    end

    def hash(hasher)
      @reference.hash(hasher)
    end
  end
end
