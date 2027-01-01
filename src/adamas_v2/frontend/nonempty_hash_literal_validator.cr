module AdamasV2
  # Rechecks nonempty-hash child order, pair markers, and separators against
  # scanner events from the exact source revision used by the syntax tree.
  private class NonemptyHashLiteralValidator
    def initialize(
      @revision : SourceRevision,
      @source_index : DelimitedListSourceIndex,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
    )
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      refs = node.children
      node.span.validate_for!(@revision)
      node.ref.owner.validate_for!(@revision)

      unless input.revision.id == @revision.id && node.kind.nonempty_hash_literal? &&
             valid_metadata_absence?(node) && children.size >= 2 && children.size.even? &&
             children.size == refs.size &&
             children.each_with_index.all? { |child, index|
               child.ref.owner == node.ref.owner && child.ref == refs[index] &&
               (SyntaxNodeExpressionValidator.ordinary_expression_kind?(child.kind) || child.kind.assign? ||
               (index.odd? && child.kind.control_transfer?))
             }
        raise ArgumentError.new("NonemptyHashLiteral requires ordered key/value expression pairs and no metadata")
      end

      previous_end = node.span.start_byte
      children.each do |child|
        child.ref.owner.validate_for!(@revision)
        child.span.validate_for!(@revision)
        unless child.span.start_byte >= previous_end && child.span.start_byte < child.span.end_byte &&
               child.span.end_byte < node.span.end_byte
          raise ArgumentError.new("NonemptyHashLiteral children must be nonempty, source ordered, and contained by its braces")
        end
        previous_end = child.span.end_byte
      end

      closing_start = node.span.end_byte - 1
      unless node.span.start_byte < closing_start &&
             @source_index.valid_brace_pair?(node.span.start_byte, closing_start)
        raise ArgumentError.new("NonemptyHashLiteral requires one source-owned brace pair")
      end

      first_key = children[0]
      unless @source_index.trivia_corridor?(node.span.start_byte + 1, first_key.span.start_byte)
        raise ArgumentError.new("NonemptyHashLiteral requires only trivia before its first key")
      end

      pair_count = children.size // 2
      pair_count.times do |pair_index|
        key = children[pair_index * 2]
        value = children[pair_index * 2 + 1]
        key_end = @layout.expression_consumed_end(key, @nodes)
        raise ArgumentError.new("NonemptyHashLiteral key has no authenticated consumed extent") unless key_end
        value_end = @layout.expression_consumed_end(value, @nodes)
        raise ArgumentError.new("NonemptyHashLiteral value has no authenticated consumed extent") unless value_end
        unless @source_index.fat_arrow_gap?(
                 key_end,
                 value.span.start_byte,
                 allow_newline_before_arrow: pair_index > 0,
               )
          raise ArgumentError.new("NonemptyHashLiteral requires one source-owned => between each key and value")
        end

        next if pair_index + 1 == pair_count

        next_key = children[(pair_index + 1) * 2]
        unless @source_index.comma_gap?(value_end, next_key.span.start_byte, trailing: false)
          raise ArgumentError.new("NonemptyHashLiteral requires one source-owned comma between each pair")
        end
      end

      last_value = children.last
      last_value_end = @layout.expression_consumed_end(last_value, @nodes)
      unless last_value_end && @source_index.comma_gap?(last_value_end, closing_start, trailing: true)
        raise ArgumentError.new("NonemptyHashLiteral requires only source-owned trailing trivia and an optional comma")
      end
    end

    def validate_typed!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      refs = node.children
      node.span.validate_for!(@revision)
      node.ref.owner.validate_for!(@revision)

      unless input.revision.id == @revision.id && node.kind.typed_hash_literal? &&
             valid_metadata_absence?(node) && children.size == 3 && refs.size == 3 &&
             children.each_with_index.all? { |child, index|
               child.ref.owner == node.ref.owner && child.ref == refs[index]
             } && children[0].kind.nonempty_hash_literal? &&
             children[1].kind.common_type_root? && children[2].kind.common_type_root?
        raise ArgumentError.new("TypedHashLiteral requires one hash body followed by key/value type roots and no metadata")
      end

      body = children[0]
      key_type = children[1]
      value_type = children[2]
      [body, key_type, value_type].each do |child|
        child.ref.owner.validate_for!(@revision)
        child.span.validate_for!(@revision)
      end

      unless body.span.start_byte == node.span.start_byte &&
             body.span.start_byte < body.span.end_byte &&
             body.span.end_byte < key_type.span.start_byte &&
             key_type.span.start_byte < key_type.span.end_byte &&
             key_type.span.end_byte <= value_type.span.start_byte &&
             value_type.span.start_byte < value_type.span.end_byte &&
             value_type.span.end_byte == node.span.end_byte
        raise ArgumentError.new("TypedHashLiteral children must be ordered and contained by the full suffix span")
      end

      of_start = @layout.skip_horizontal_only(body.span.end_byte, key_type.span.start_byte)
      unless of_start && of_start + 2 <= key_type.span.start_byte &&
             @source_index.trivia_corridor?(body.span.end_byte, of_start) &&
             @source_index.keyword_at?(of_start, "of") &&
             @source_index.trivia_corridor?(of_start + 2, key_type.span.start_byte)
        raise ArgumentError.new("TypedHashLiteral requires a same-line source-owned 'of' keyword after its hash body")
      end

      unless @source_index.fat_arrow_gap?(key_type.span.end_byte, value_type.span.start_byte, allow_newline_before_arrow: false)
        raise ArgumentError.new("TypedHashLiteral requires one source-owned => between key and value type roots")
      end
    end

    private def valid_metadata_absence?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty?
    end
  end
end
