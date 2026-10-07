module AdamasV2
  class FrontendSingleUnitParserPort < SingleUnitParserPort
    def parse(revision : SourceRevision, budget : ParseBudget) : ParseResult
      Parser.new(revision, budget).parse
    end
  end
end
