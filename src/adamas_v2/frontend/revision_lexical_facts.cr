module AdamasV2
  # One code-bearing range in a source revision. Interpolation bodies are
  # separate scopes: their control keywords never share a stack with the
  # enclosing source expression.
  private struct RevisionLexicalScope
    getter start_byte : Int64
    getter end_byte : Int64
    getter root : Bool

    @atoms : Array(NamedCallArgumentsLexicalAtomFact)

    def initialize(@start_byte : Int64, @end_byte : Int64, @root : Bool, atoms : Array(NamedCallArgumentsLexicalAtomFact))
      @atoms = atoms.dup
    end

    def atoms : Array(NamedCallArgumentsLexicalAtomFact)
      @atoms.dup
    end
  end

  # Literal-aware lexical ranges shared by source indexes. This is a bounded
  # framing projection, not a parser: each opaque literal contributes child
  # interpolation scopes, and each child is independently scanned for atoms.
  private class RevisionLexicalFacts
    getter complete : Bool

    @scopes : Array(RevisionLexicalScope)

    def initialize(@revision : SourceRevision)
      @scopes = [] of RevisionLexicalScope
      @complete = @revision.valid_utf8?
      return unless @complete

      inventory = NamedCallArgumentsInterpolationInventory.new(@revision)
      pending = [{0_i64, @revision.byte_size, true}]
      seen = Set(Tuple(Int64, Int64)).new
      enqueued = Set(Tuple(Int64, Int64)).new
      enqueued << {0_i64, @revision.byte_size}
      cursor = 0

      while cursor < pending.size
        range = pending[cursor]
        scope_range = {range[0], range[1]}
        unless seen.add?(scope_range)
          @complete = false
          @scopes.clear
          return
        end

        start_byte, end_byte, root = range
        unless start_byte >= 0 && start_byte <= end_byte && end_byte <= @revision.byte_size
          @complete = false
          @scopes.clear
          return
        end

        scan = inventory.lexical_atoms(start_byte, end_byte)
        unless scan.complete
          @complete = false
          @scopes.clear
          return
        end

        atoms = scan.atoms
        previous_finish = start_byte
        atoms.each do |atom|
          unless atom.start_byte >= previous_finish && atom.start_byte < atom.finish_byte && atom.finish_byte <= end_byte
            @complete = false
            @scopes.clear
            return
          end

          previous_finish = atom.finish_byte
          previous_child_finish = atom.start_byte
          atom.interpolation_ranges.each do |child|
            child_start, child_end = child
            unless child_start >= atom.start_byte && child_start <= child_end && child_end <= atom.finish_byte &&
                   child_start >= previous_child_finish
              @complete = false
              @scopes.clear
              return
            end
            previous_child_finish = child_end
            unless enqueued.add?(child)
              @complete = false
              @scopes.clear
              return
            end
            pending << {child[0], child[1], false}
          end
        end

        @scopes << RevisionLexicalScope.new(start_byte, end_byte, root, atoms)
        cursor += 1
      end
    end

    def scopes : Array(RevisionLexicalScope)
      @scopes.dup
    end
  end
end
