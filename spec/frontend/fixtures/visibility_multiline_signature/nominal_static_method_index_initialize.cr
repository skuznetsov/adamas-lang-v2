class Probe
private def initialize(
      @parse_result : ParseResult,
      @revision : SourceRevision,
      @syntax_tree : SyntaxTree,
      @snapshot : NominalIndexSnapshot,
      @certificate : OwnerContextCertificate,
      @table_owner : NominalStaticMethodTableOwner,
      records : Array(NominalStaticMethodRecord),
    )
  end
end
