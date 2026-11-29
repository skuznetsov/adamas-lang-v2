module AdamasV2
  class FrontendSingleUnitParserPort < SingleUnitParserPort
    def parse(revision : SourceRevision, budget : ParseBudget) : ParseResult
      Parser.new(revision, budget).parse
    end

    def parse_unit(unit : CapturedUnit, budget : ParseBudget) : ParseResult
      return super if unit.language_profile.crystal?
      Parser.new(unit.revision, budget, language_profile: unit.language_profile).parse
    end
  end
end
