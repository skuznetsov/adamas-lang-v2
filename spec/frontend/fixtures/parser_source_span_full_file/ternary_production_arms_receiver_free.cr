module AdamasV2
  private class TernaryCollectorOwner
    def collect(result : ParseResult) : NominalCapturedInventory?
      outcome = collect_bounded(result, nil, nil, nil, nil)
      outcome.is_a?(NominalInventoryCollected) ? outcome.inventory : nil
    end
  end
end
