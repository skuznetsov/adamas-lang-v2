module AdamasV2
  class ScalarLowerer
    @match_flow : ScalarMatchFlow?
    @match_bindings = {} of String => Int32
    @match_depth = 0

    private def lower_match(tree : SyntaxTree, node : SyntaxNode, flow : ScalarMatchFlow) : NodeRef
      subject = tree.resolve(node.children.first)
      if subject.kind.call? && subject.call_form.try(&.parenthesized_direct?) && (name = subject.name)
        lookup = flow.context.inventory.lookup_top_level_free_function(name)
        if lookup.is_a?(ProjectFunctionUnique) && lookup.candidate.fallible?
          return lower_call(tree, subject, wrapper: node)
        end
      end
      value = lower_node(tree, subject.ref)
      plan = ScalarMatchPlan.capture(tree, node, type_of(value), flow.subject_domain(value))
      arms = lower_match_arms(tree, plan)
      append(ScalarNodeKind::Match, node.span, nil, nil, nil, [value] + arms, match_plan: plan)
    end

    private def reject_match_write!(name : String, span : SourceSpan) : Nil
      if @match_bindings.has_key?(name)
        raise ScalarMatchError.new(span, "native match binding '#{name}' is read-only")
      end
    end

    private def lower_match_arms(tree : SyntaxTree, plan : ScalarMatchPlan, callee : FunctionRef? = nil) : Array(NodeRef)
      if slot = plan.binding_slot
        bind_local(ScalarMatchPlan.local_name(slot), plan.type)
        @match_flow.not_nil!.bind_success(slot, callee.not_nil!) if plan.type.enum_value?
      end
      @control_depth += 1
      @match_depth += 1
      begin
        plan.arms.map_with_index do |ref, index|
          if index == plan.success_index && (name = plan.binding_name)
            previous = @match_bindings[name]?
            @match_bindings[name] = plan.binding_slot.not_nil!
            begin
              lower_match_body(tree, ref)
            ensure
              if previous
                @match_bindings[name] = previous
              else
                @match_bindings.delete(name)
              end
            end
          else
            lower_match_body(tree, ref)
          end
        end
      ensure
        @control_depth -= 1
        @match_depth -= 1
      end
    end

    private def lower_match_body(tree : SyntaxTree, ref : NodeRef) : NodeRef
      node = tree.resolve(ref)
      return lower_node(tree, ref) unless node.kind.when_body? || node.kind.else_arm?
      refs = node.children
      children = refs.map { |child| lower_node(tree, child) }
      span = SourceSpan.new(@revision, tree.resolve(refs.first).span.start_byte, tree.resolve(refs.last).span.end_byte)
      append(ScalarNodeKind::Sequence, span, nil, nil, nil, children)
    end
  end
end
