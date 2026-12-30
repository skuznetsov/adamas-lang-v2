require "./project_function_inventory"

module AdamasV2
  # These are separate proof obligations. They share the traversal and the
  # current primitive operations, never a verdict or a set of visited bodies.
  private enum ScalarEffect
    NoAlloc
    NoRaise

    def label : String
      no_raise? ? "no raise" : "no alloc"
    end

    def diagnostic_code : NativeDiagnosticCode
      no_raise? ? NativeDiagnosticCode::NoRaiseUnproven : NativeDiagnosticCode::NoAllocUnproven
    end

    def description : String
      no_raise? ? "unwinding" : "allocation"
    end
  end

  # The proof is local to a sealed inventory. Walk all annotated roots first,
  # including uncalled declarations, then each distinct resolved callee once.
  # Cycles are allowed. A visited edge alone proves nothing: every body in the
  # cycle must pass the same closed operation check before publication.
  private class ProjectScalarEffectCheck
    @parents = {} of FunctionRef => FunctionRef?
    @pending = [] of FunctionRef

    def initialize(@inventory : ProjectFunctionInventory, @budget : ScalarCompileBudget, @effect : ScalarEffect)
    end

    def check(&body_for : ProjectFunctionCandidate -> ScalarTree) : NativeDiagnostic?
      @inventory.candidates.each do |candidate|
        if @effect.no_alloc?
          next unless candidate.no_alloc?
          span = candidate.no_alloc_span
        else
          next unless candidate.no_raise?
          span = candidate.no_raise_span
        end
        raise ArgumentError.new("#{@effect.label} candidate lost its restriction span") unless span
        enqueue(candidate.reference, nil, span)
      end
      cursor = 0
      while cursor < @pending.size
        reference = @pending[cursor]
        cursor += 1
        candidate = @inventory.resolve(reference)
        tree = yield candidate
        @budget.consume!(candidate.definition_span, tree.root.index.to_i32 + 1)
        tree.nodes.each do |node|
          case node.kind
          when .function_call?, .try_call?, .handled_call?, .match_call?
            unless target = node.function_ref
              return refusal(candidate, node.span, "call target has no closed #{@effect.description} effect")
            end
            origins = @inventory.source_origins
            if origins.adamas_modules?
              callee = @inventory.resolve(target)
              unless origins.admits_call?(candidate.origin, callee.definition_ref, callee.origin)
                return refusal(candidate, node.span, "call target is outside the caller's module scope")
              end
            end
            enqueue(target, reference, node.span)
          else
            next if ProjectScalarEffectCheck.closed_primitive?(node.kind)
            return refusal(candidate, node.span, "unknown #{@effect.description} effect for #{node.kind}")
          end
        end
      end
      nil
    end

    # Only primitives proven BOTH allocation-free and non-unwinding belong
    # here. Scalar overflow uses an ordinary status return or llvm.trap,
    # including on the C path. A raising runtime must not reuse that rule.
    # Calls are checked against their own exact, source-bound tables.
    def self.closed_primitive?(kind : ScalarNodeKind) : Bool
      case kind
      when .sequence?, .group?, .int32_literal?, .bool?, .local_read?, .assign?,
           .stack_object_init?, .stack_object_read?,
           .add_checked?, .subtract_checked?, .multiply_checked?, .positive?, .negate_checked?,
           .boolean_not?, .compare?, .compare_chain?, .and?, .or?, .if?, .unless?, .while?,
           .local_op_assign_checked?, .discard_assign?, .subtract_wrapping?,
           .in_half_open_range?, .in_int32_list?, .not_in_half_open_range?, .not_in_int32_list?,
           .u_int64_literal?, .u_int32_literal?, .byte_count_from_u_int64?, .borrowed_bytes_start?,
           .borrowed_bytes_size?, .borrowed_bytes_null?, .u_int32_to_u_int64?, .frame_status_literal?,
           .defer_call?, .own_cursor?, .cursor_break?, .take_fd?, .success_return?, .borrowed_int32_load?, .borrowed_int32_store?,
           .frame_stage_output?, .failure_variant?, .try_read_u16_be?, .take_u16_be?, .failure_return?,
           .union_wrap?, .union_is_int32?, .union_is_bool?, .enum_literal?, .match?
        true
      else
        false
      end
    end

    # A rejected source operation has no IR. Attribute it to the same resolved
    # call path without inferring purity or an actual allocation from a name.
    def explain(
      candidate : ProjectFunctionCandidate,
      diagnostic_origin : ProjectSourceOrigin,
      diagnostic : NativeDiagnostic,
    ) : NativeDiagnostic
      return diagnostic unless diagnostic.code.unsupported_syntax? || diagnostic.code.unresolved_implicit_call?
      # A diagnostic owned by another source must retain that ownership.
      # Its byte offsets cannot be interpreted as part of this candidate.
      return diagnostic unless candidate.origin.same?(diagnostic_origin)
      span = diagnostic.range.as?(SourceSpan) || return diagnostic
      span.validate_for!(diagnostic_origin.revision)
      tree = diagnostic_origin.tree
      refusal(candidate, span, ProjectScalarEffectCheck.source_reason(tree, span, diagnostic, @budget, @effect))
    end

    def self.source_reason(tree : SyntaxTree, span : SourceSpan, diagnostic : NativeDiagnostic, budget : ScalarCompileBudget, effect : ScalarEffect) : String
      budget.consume!(span, tree.node_count.to_i32)
      node = tree.nodes.find { |item| item.span.start_byte == span.start_byte && item.span.end_byte == span.end_byte }
      case node.try(&.kind)
      when SyntaxNodeKind::Call
        call = node.not_nil!
        target = call_name(tree, call)
        if effect.no_alloc? && call.name == "new" && call.receiver_argument_children
          "constructor '#{target}' may allocate on the heap, no stack placement proof"
        else
          "unknown #{effect.description} effect of call '#{target}' (#{diagnostic.message})"
        end
      when SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::NonemptyArrayLiteral,
           SyntaxNodeKind::HashLiteral, SyntaxNodeKind::NonemptyHashLiteral, SyntaxNodeKind::TypedHashLiteral
        return "collection construction has no proven non-unwinding runtime" if effect.no_raise?
        "collection literal may allocate on the heap, no fixed storage proof"
      else
        "unknown #{effect.description} effect (#{diagnostic.message})"
      end
    end

    # Include a short type name for the failing call without copying
    # argument values or arbitrary receiver expressions into diagnostics.
    private def self.call_name(tree : SyntaxTree, call : SyntaxNode) : String
      name = call.name || "<unknown>"
      return name unless receiver_ref = call.receiver_argument_children.try(&.first)
      receiver = tree.resolve(receiver_ref)
      return name unless receiver.kind.path? || receiver.kind.generic_application?
      span = receiver.span
      length = span.end_byte - span.start_byte
      return name unless length.in?(1..96)
      text = String.build do |io|
        length.times { |i| io.write_byte(tree.revision.byte_at(span.start_byte + i)) }
      end
      text.matches?(/\A[A-Z][A-Za-z0-9_:(), ]*\z/) ? "#{text}.#{name}" : name
    end

    private def enqueue(target : FunctionRef, parent : FunctionRef?, span : SourceSpan) : Nil
      return if @parents.has_key?(target)
      @budget.consume!(span)
      @parents[target] = parent
      @pending << target
    end

    private def refusal(candidate : ProjectFunctionCandidate, span : SourceSpan, reason : String) : NativeDiagnostic
      path = [candidate.name]
      while parent = @parents[candidate.reference]
        candidate = @inventory.resolve(parent)
        path << candidate.name
      end
      NativeDiagnostic.new(@effect.diagnostic_code, "cannot prove #{@effect.label} for #{path.reverse!.join(" -> ")}: #{reason}", span)
    end
  end
end
