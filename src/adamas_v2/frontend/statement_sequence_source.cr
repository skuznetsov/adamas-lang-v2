module AdamasV2
  # Resolves the direct statement members of a body-content node. This class
  # proves sequence geometry only; it does not infer lexical ownership or
  # authorize any statement kind.
  private class StatementSequenceSource
    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    # Returns the content ref itself, or the immediate refs of an Expressions
    # or NominalBody structural sequence, once their arena and source
    # separators have been authenticated. This proves geometry only: a
    # NominalBody result does not admit arbitrary nominal members as statements.
    # Empty sequences remain empty; a Nop remains a singleton.
    def direct_members(body : SyntaxNode) : Array(NodeRef)?
      owner = body.ref.owner
      owner.validate_for!(@revision)
      return nil unless resolve(body.ref, owner) == body

      body.span.validate_for!(@revision)
      members = if body.kind.expressions? || body.kind.nominal_body?
                  resolved_children(body, owner) || return nil
                else
                  [body]
                end
      return nil unless valid_sequence_geometry?(body, members, owner)

      members.map(&.ref)
    rescue ArgumentError
      nil
    end

    private def resolved_children(content : SyntaxNode, owner : ArenaId) : Array(SyntaxNode)?
      members = [] of SyntaxNode
      content.children.each do |ref|
        member = resolve(ref, owner)
        return nil unless member
        members << member
      end
      members
    end

    private def resolve(ref : NodeRef, owner : ArenaId) : SyntaxNode?
      ref.validate_for!(owner, @nodes.size.to_i64)
      return nil if ref.index < 0

      candidate = @nodes[ref.index.to_i32]?
      candidate if candidate && candidate.ref == ref
    end

    private def valid_sequence_geometry?(
      body : SyntaxNode,
      members : Array(SyntaxNode),
      owner : ArenaId,
    ) : Bool
      members.each do |member|
        return false unless resolve(member.ref, owner) == member
        member.span.validate_for!(@revision)
      end

      if body.kind.expressions? || body.kind.nominal_body?
        if members.empty?
          return body.span.start_byte == body.span.end_byte
        end

        first = members.first
        last = members.last
        return false unless first && last &&
                            body.span.start_byte == first.span.start_byte &&
                            body.span.end_byte == last.span.end_byte
      end

      members.each_cons_pair do |left, right|
        left_end = @layout.expression_consumed_end(left) do |ref|
          resolve(ref, owner)
        end
        return false unless left_end && left.span.end_byte <= left_end &&
                            left_end <= right.span.start_byte &&
                            @layout.complete_statement_separator_gap?(left_end, right.span.start_byte)
      end

      true
    end
  end
end
