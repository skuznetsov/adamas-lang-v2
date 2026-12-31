module AdamasV2
  # One code-bearing range in a source revision. Interpolation bodies are
  # separate scopes: their control keywords never share a stack with the
  # enclosing source expression.
  private struct RevisionLexicalScope
    getter start_byte : Int64
    getter end_byte : Int64
    getter root : Bool

    @tokens : Array(NamedCallArgumentsInterpolationToken)
    @atoms : Array(NamedCallArgumentsLexicalAtomFact)

    def initialize(
      @start_byte : Int64,
      @end_byte : Int64,
      @root : Bool,
      tokens : Array(NamedCallArgumentsInterpolationToken),
      atoms : Array(NamedCallArgumentsLexicalAtomFact),
    )
      @tokens = tokens.dup
      @atoms = atoms.dup
    end

    def tokens : Array(NamedCallArgumentsInterpolationToken)
      @tokens.dup
    end

    def atoms : Array(NamedCallArgumentsLexicalAtomFact)
      @atoms.dup
    end

    def token_at(start_byte : Int64, end_byte : Int64) : NamedCallArgumentsInterpolationToken?
      index = token_index_at(start_byte)
      token = @tokens[index]?
      token if token && token.start_byte == start_byte && token.end_byte == end_byte
    end

    def previous_token_at(start_byte : Int64, end_byte : Int64) : NamedCallArgumentsInterpolationToken?
      index = token_index_at(start_byte)
      token = @tokens[index]?
      return unless token && token.start_byte == start_byte && token.end_byte == end_byte

      index > 0 ? @tokens[index - 1]? : nil
    end

    private def token_index_at(start_byte : Int64) : Int32
      low = 0
      high = @tokens.size
      while low < high
        middle = (low + high) // 2
        if @tokens[middle].start_byte < start_byte
          low = middle + 1
        else
          high = middle
        end
      end
      low.to_i32
    end
  end

  # A closed literal atom retained only by the explicitly prefix-scoped API.
  # Child interpolation ranges are intentionally not exported from this type.
  private struct RevisionLexicalPrefixAtom
    getter start_byte : Int64
    getter finish_byte : Int64
    getter kind : String

    def initialize(@start_byte : Int64, @finish_byte : Int64, @kind : String)
    end
  end

  # Source-order facts bounded by the first incomplete code-scope boundary.
  # The parent identity and literal kind keep interpolation facts scoped to
  # the exact closed frame that admitted them.
  private struct RevisionLexicalPrefixScope
    getter scope_id : Int32
    getter parent_scope_id : Int32?
    getter parent_literal_start_byte : Int64?
    getter parent_literal_kind : String?
    getter start_byte : Int64
    getter end_byte : Int64
    getter root : Bool

    @tokens : Array(NamedCallArgumentsInterpolationToken)
    @atoms : Array(RevisionLexicalPrefixAtom)

    def initialize(
      @scope_id : Int32,
      @parent_scope_id : Int32?,
      @parent_literal_start_byte : Int64?,
      @parent_literal_kind : String?,
      @start_byte : Int64,
      @end_byte : Int64,
      @root : Bool,
      tokens : Array(NamedCallArgumentsInterpolationToken),
      atoms : Array(RevisionLexicalPrefixAtom),
    )
      @tokens = tokens.dup
      @atoms = atoms.dup
    end

    def tokens : Array(NamedCallArgumentsInterpolationToken)
      @tokens.dup
    end

    def atoms : Array(RevisionLexicalPrefixAtom)
      @atoms.dup
    end
  end

  # Literal-aware lexical ranges shared by source indexes. This is a bounded
  # framing projection, not a parser: each opaque literal contributes child
  # interpolation scopes, and each child is independently scanned for atoms.
  private class RevisionLexicalFacts
    getter complete : Bool
    getter prefix_code_end_byte : Int64

    @scopes : Array(RevisionLexicalScope)
    @root_scope_index : Int32?
    @code_tokens_by_span : Hash(Tuple(Int64, Int64), NamedCallArgumentsInterpolationToken)
    @prefix_code_scopes : Array(RevisionLexicalPrefixScope)
    @macro_marker_source_index : MacroMarkerSourceIndex?

    def initialize(
      @revision : SourceRevision,
      include_code_tokens : Bool = false,
      include_prefix_code_tokens : Bool = false,
      macro_nodes : Array(SyntaxNode)? = nil,
    )
      @scopes = [] of RevisionLexicalScope
      @root_scope_index = nil.as(Int32?)
      @code_tokens_by_span = {} of Tuple(Int64, Int64) => NamedCallArgumentsInterpolationToken
      @prefix_code_scopes = [] of RevisionLexicalPrefixScope
      @macro_marker_source_index = nil
      @complete = @revision.valid_utf8?
      @prefix_code_end_byte = @complete ? @revision.byte_size : 0_i64
      return unless @complete

      if macro_nodes && macro_nodes.any? do |node|
           node.kind.macro_def? || node.kind.macro_template_begin? ||
           node.kind.macro_template_if? || node.kind.macro_template_unless? ||
           node.kind.macro_template_for? || node.kind.regex_literal?
         end
        macro_index = MacroMarkerSourceIndex.new(@revision, macro_nodes)
        unless macro_index.complete?
          invalidate_facts!
          return
        end
        @macro_marker_source_index = macro_index
      end

      source_nodes = macro_nodes || [] of SyntaxNode
      inventory = NamedCallArgumentsInterpolationInventory.new(@revision, source_nodes)
      pending = [{0_i64, @revision.byte_size, true, nil, nil, nil}] of Tuple(Int64, Int64, Bool, Int32?, Int64?, String?)
      seen = Set(Tuple(Int64, Int64)).new
      enqueued = Set(Tuple(Int64, Int64)).new
      enqueued << {0_i64, @revision.byte_size}
      prefix_candidates = [] of RevisionLexicalPrefixScope
      prefix_token_spans = Set(Tuple(Int64, Int64)).new
      first_incomplete_end : Int64? = nil
      cursor = 0

      while cursor < pending.size
        range = pending[cursor]
        scope_range = {range[0], range[1]}
        unless seen.add?(scope_range)
          invalidate_facts!
          return
        end

        start_byte, end_byte, root, parent_scope_id, parent_literal_start_byte, parent_literal_kind = range
        unless start_byte >= 0 && start_byte <= end_byte && end_byte <= @revision.byte_size
          invalidate_facts!
          return
        end

        scope_id = cursor.to_i32
        scan_code_tokens = include_code_tokens || include_prefix_code_tokens
        scan = lexical_atoms(inventory, start_byte, end_byte, scan_code_tokens)

        tokens = scan.tokens
        if scan_code_tokens
          previous_token_finish = start_byte
          tokens.each do |token|
            unless token.start_byte >= previous_token_finish && token.start_byte < token.end_byte && token.end_byte <= end_byte
              invalidate_facts!
              return
            end
            previous_token_finish = token.end_byte

            if include_prefix_code_tokens && !prefix_token_spans.add?({token.start_byte, token.end_byte})
              invalidate_facts!
              return
            end
          end
        end

        atoms = scan.atoms
        previous_finish = start_byte
        atoms.each do |atom|
          unless atom.start_byte >= previous_finish && atom.start_byte < atom.finish_byte && atom.finish_byte <= end_byte
            invalidate_facts!
            return
          end

          previous_finish = atom.finish_byte
          previous_child_finish = atom.start_byte
          atom.interpolation_ranges.each do |child|
            child_start, child_end = child
            unless child_start >= atom.start_byte && child_start <= child_end && child_end <= atom.finish_byte &&
                   child_start >= previous_child_finish
              invalidate_facts!
              return
            end
            previous_child_finish = child_end
            unless enqueued.add?(child)
              invalidate_facts!
              return
            end
            pending << {child[0], child[1], false, scope_id, atom.start_byte, atom.kind}
          end
        end

        unless scan.complete
          @complete = false
          unless include_prefix_code_tokens
            @scopes.clear
            return
          end

          # A failed scope may still provide source-ordered facts before its
          # first unsupported boundary. The last emitted token is a safe
          # conservative bound; the scanner never emits a partial token.
          boundary = start_byte
          tokens.each { |token| boundary = Math.max(boundary, token.end_byte) }
          atoms.each { |atom| boundary = Math.max(boundary, atom.finish_byte) }
          first_incomplete_end = Math.min(first_incomplete_end || boundary, boundary)
        end

        if scan.complete
          retained_tokens = include_code_tokens ? tokens : [] of NamedCallArgumentsInterpolationToken
          @root_scope_index = @scopes.size.to_i32 if root
          @scopes << RevisionLexicalScope.new(start_byte, end_byte, root, retained_tokens, atoms)
        end

        if include_prefix_code_tokens
          prefix_atoms = atoms.map do |atom|
            RevisionLexicalPrefixAtom.new(atom.start_byte, atom.finish_byte, atom.kind)
          end
          prefix_candidates << RevisionLexicalPrefixScope.new(
            scope_id, parent_scope_id, parent_literal_start_byte, parent_literal_kind,
            start_byte, end_byte, root, tokens, prefix_atoms
          )
        end

        cursor += 1
      end

      if include_prefix_code_tokens
        @prefix_code_end_byte = first_incomplete_end || @revision.byte_size
        admitted_scopes = Set(Int32).new
        admitted_literal_atoms = {} of Int32 => Set(Int64)
        prefix_candidates.each do |scope|
          unless scope.root
            parent_id = scope.parent_scope_id
            parent_literal_start = scope.parent_literal_start_byte
            next unless parent_id && parent_literal_start && scope.parent_literal_kind.in?("string", "regex", "command", "macro")
            next unless admitted_scopes.includes?(parent_id)
            next unless admitted_literal_atoms[parent_id]?.try(&.includes?(parent_literal_start)) == true
          end
          next if !scope.root && scope.start_byte >= @prefix_code_end_byte

          bounded_end = Math.min(scope.end_byte, @prefix_code_end_byte)
          tokens = scope.tokens.select { |token| token.end_byte <= bounded_end }
          # Keep empty scopes when they are ancestors of a nested interpolation:
          # their authenticated framing is part of that child's provenance.
          atoms = scope.atoms.select { |atom| atom.finish_byte <= bounded_end }
          @prefix_code_scopes << RevisionLexicalPrefixScope.new(
            scope.scope_id, scope.parent_scope_id, scope.parent_literal_start_byte, scope.parent_literal_kind,
            scope.start_byte, bounded_end, scope.root, tokens, atoms
          )
          admitted_scopes << scope.scope_id
          admitted_literal_atoms[scope.scope_id] = atoms.each_with_object(Set(Int64).new) do |atom, starts|
            starts << atom.start_byte if atom.kind.in?("string", "regex", "command", "macro")
          end
        end
      end

      unless @complete
        @scopes.clear
        @root_scope_index = nil
        @code_tokens_by_span.clear
        return
      end

      if include_code_tokens
        @scopes.each do |scope|
          scope.tokens.each do |token|
            span = {token.start_byte, token.end_byte}
            if @code_tokens_by_span.has_key?(span)
              invalidate_facts!
              return
            end
            @code_tokens_by_span[span] = token
          end
        end
      end
    end

    def scopes : Array(RevisionLexicalScope)
      @scopes.dup
    end

    # Returns separately scoped source-order tokens through the first
    # incomplete boundary. Unlike +scopes+, these facts do not claim that the
    # full revision is complete and carry no child interpolation ranges.
    def prefix_code_scopes : Array(RevisionLexicalPrefixScope)
      @prefix_code_scopes.dup
    end

    # Returns one source-owned code token only when every root and nested
    # interpolation scope was framed and validated successfully.
    def code_token_at(start_byte : Int64, end_byte : Int64) : NamedCallArgumentsInterpolationToken?
      return nil unless @complete && start_byte < end_byte
      @code_tokens_by_span[{start_byte, end_byte}]?
    end

    # Returns the immediately preceding executable token in the same lexical
    # scope as an exact token span, using the scopes' sorted token indexes.
    def previous_code_token_at(start_byte : Int64, end_byte : Int64) : NamedCallArgumentsInterpolationToken?
      return nil unless @complete && start_byte < end_byte

      @scopes.each do |scope|
        next unless scope.token_at(start_byte, end_byte)

        return scope.previous_token_at(start_byte, end_byte)
      end
      nil
    end

    # Root declarations must use tokens from the revision's actual root code
    # scope. Tokens inside string/regex interpolation scopes are executable,
    # but cannot authenticate a direct source-root owner.
    def root_code_token_at?(start_byte : Int64, end_byte : Int64, spelling : String) : Bool
      return false unless @complete && start_byte < end_byte

      root_index = @root_scope_index || return false
      @scopes[root_index].token_at(start_byte, end_byte).try(&.text) == spelling
    end

    # A command literal is source-owned only when the complete lexical walk
    # in the supplied macro-owner context found one atom with these bounds;
    # this check does not discover omitted MacroDef owners independently.
    def command_literal_atom?(start_byte : Int64, end_byte : Int64) : Bool
      return false unless @complete && start_byte < end_byte

      matches = 0
      @scopes.each do |scope|
        scope.atoms.each do |atom|
          matches += 1 if atom.kind == "command" && atom.start_byte == start_byte && atom.finish_byte == end_byte
        end
      end
      matches == 1
    end

    # A regex literal is source-owned only when the complete lexical walk in
    # the supplied macro-owner context found one atom with these exact bounds.
    def regex_literal_atom?(start_byte : Int64, end_byte : Int64) : Bool
      return false unless @complete && start_byte < end_byte

      matches = 0
      @scopes.each do |scope|
        scope.atoms.each do |atom|
          matches += 1 if atom.kind == "regex" && atom.start_byte == start_byte && atom.finish_byte == end_byte
        end
      end
      matches == 1
    end

    private def invalidate_facts! : Nil
      @complete = false
      @scopes.clear
      @root_scope_index = nil
      @code_tokens_by_span.clear
      @prefix_code_scopes.clear
      @prefix_code_end_byte = 0_i64
    end

    # An authenticated macro template wrapper is one opaque atom in the
    # surrounding scope. Its embedded expressions remain child scopes, so
    # lexical checks see their calls without reading template text as code.
    private def lexical_atoms(
      inventory : NamedCallArgumentsInterpolationInventory,
      start_byte : Int64,
      end_byte : Int64,
      include_code_tokens : Bool,
    ) : NamedCallArgumentsLexicalAtomScanFact
      macro_index = @macro_marker_source_index
      return inventory.lexical_atoms(start_byte, end_byte, include_code_tokens) unless macro_index

      ranges = macro_index.macro_template_ranges
      expressions = macro_index.macro_expression_ranges
      contained = ranges.select { |range| range[0] >= start_byte && range[1] <= end_byte }
      if contained.empty? && expressions.any? do |expression|
           start_byte >= expression[0] && end_byte <= expression[1]
         end
        return inventory.lexical_atoms(start_byte, end_byte, include_code_tokens)
      end
      if ranges.any? do |range|
           range[0] < end_byte && range[1] > start_byte && !(range[0] >= start_byte && range[1] <= end_byte)
         end
        return incomplete_macro_scan
      end
      return inventory.lexical_atoms(start_byte, end_byte, include_code_tokens) if contained.empty?

      tokens = [] of NamedCallArgumentsInterpolationToken
      atoms = [] of NamedCallArgumentsLexicalAtomFact
      cursor = start_byte
      contained.each do |macro_range|
        macro_start, macro_end = macro_range
        return incomplete_macro_scan unless macro_start >= cursor && macro_end > macro_start

        segment = inventory.lexical_atoms(cursor, macro_start, include_code_tokens)
        return incomplete_macro_scan unless segment.complete
        tokens.concat(segment.tokens)
        atoms.concat(segment.atoms)

        child_ranges = expressions.select do |expression|
          expression[0] >= macro_start && expression[1] <= macro_end && expression[0] <= expression[1]
        end.sort_by(&.[0])
        atoms << NamedCallArgumentsLexicalAtomFact.new(macro_start, macro_end, "macro", child_ranges)
        cursor = macro_end
      end

      tail = inventory.lexical_atoms(cursor, end_byte, include_code_tokens)
      return incomplete_macro_scan unless tail.complete
      tokens.concat(tail.tokens)
      atoms.concat(tail.atoms)
      NamedCallArgumentsLexicalAtomScanFact.new(tokens, atoms, true)
    end

    private def incomplete_macro_scan : NamedCallArgumentsLexicalAtomScanFact
      NamedCallArgumentsLexicalAtomScanFact.new(
        [] of NamedCallArgumentsInterpolationToken,
        [] of NamedCallArgumentsLexicalAtomFact,
        false,
      )
    end
  end
end
