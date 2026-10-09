module AdamasV2
  class ExpressionParser
    def standalone_proc_probe
      ->(value : Int32) { value }
    end

    def initialize(@session : ParseSession)
      @arithmetic = NominalArithmeticParser.new(
        @session,
        ->(context : StatementContext, grant : IndexWriteStatementGrant?) { parse_atom_with_postfix(context, grant) },
        ->(receiver : NodeRef, context : StatementContext, grant : IndexWriteStatementGrant?) { parse_receiver_postfix(receiver, context, grant) }
      )
    end
  end
end
