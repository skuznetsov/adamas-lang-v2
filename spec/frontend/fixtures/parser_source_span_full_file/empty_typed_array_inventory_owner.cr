module AdamasV2
  private class NominalCapturedUnitInventoryCollector
    private def initialize(
      @result : ParseResult,
      @tree : SyntaxTree,
      @nodes : Array(SyntaxNode),
      @max_nodes : Int64?,
      @max_require_edges : Int64?,
      @max_events : Int64?,
      @max_ast_depth : Int32?,
    )
      @paths = {} of NodeRef => NominalCapturedPath
      @declarations = [] of NominalDeclarationFact
      @require_refs = [] of NodeRef
      @events = [] of NominalCapturedEvent
    end
  end
end
