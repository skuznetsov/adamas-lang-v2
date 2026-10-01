require "./nominal_index_types"
require "./nominal_inventory"
require "./nominal_prefix_resolver"
require "./nominal_registration"
require "./nominal_snapshot"
require "./nominal_query"

module AdamasV2
  class NominalIndexBuilder
    def self.build(parse_result : ParseResult) : NominalIndexBuildResult
      unless parse_result.status.complete?
        return NominalIndexUnavailable.new(
          parse_result.status,
          parse_result.issue,
          "parse result has no complete syntax tree"
        )
      end

      inventory = NominalCapturedUnitInventoryCollector.collect(parse_result)
      unless inventory
        return NominalIndexUnavailable.new(
          parse_result.status,
          parse_result.issue,
          "complete parse tree failed revision, arena, ref, or span validation"
        )
      end

      replay = NominalRegistrationReplay.replay(inventory)
      if image = replay.image
        NominalIndexIndexed.new(NominalIndexSnapshot.seal(inventory, image))
      else
        NominalIndexRejected.new(replay.diagnostics)
      end
    end
  end
end
