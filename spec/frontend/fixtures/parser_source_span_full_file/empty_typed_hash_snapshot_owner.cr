module AdamasV2
  class NominalIndexSnapshot
    def self.seal(inventory : NominalCapturedInventory, image : NominalRegistrationImage) : NominalIndexSnapshot
      slots = {} of Int64 => NominalSlotView
    end
  end
end
