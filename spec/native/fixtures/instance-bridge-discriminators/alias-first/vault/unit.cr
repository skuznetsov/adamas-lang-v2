module Vault
  class Unit
    def initialize(@balance : ::Int32)
    end

    def bump(amount : ::Int32) : ::Int32
      @balance + amount
    end
  end
end
