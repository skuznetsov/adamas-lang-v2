module AdamasV2
  # Requires every MultiAssign node to be an authenticated direct statement
  # member. StatementMembershipIndex owns the source and lexical-route proof.
  private class MultiAssignmentOwnershipValidator
    FAILURE_PREFIX = "MultiAssign owner:"

    def initialize(@nodes : Array(SyntaxNode), @membership : StatementMembershipIndex)
    end

    def validate_ownership! : Nil
      @nodes.each do |node|
        next unless node.kind.multi_assign?
        next if @membership.direct_statement?(node.ref)

        raise ArgumentError.new("#{FAILURE_PREFIX} MultiAssign must be a direct authenticated statement member")
      end
    end
  end
end
