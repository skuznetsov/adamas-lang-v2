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
      plan = ScalarMatchPlan.capture(tree, node, type_of(value), flow.subject_domain(value), binding_slot: @local_names.size)
      arms = lower_match_arms(tree, plan)
      append(ScalarNodeKind::Match, node.span, nil, nil, nil, [value] + arms, match_plan: plan)
    end

    private def lower_enum_literal(tree : SyntaxTree, node : SyntaxNode, literal : Tuple(String, Int32)) : NodeRef
      path, tag = literal
      args = node.children.skip(1) if node.kind.variant_application?
      fields = @match_context.not_nil!.domains.fields_for(path)
      unless (args ? !fields.empty? && fields.size == args.size : fields.empty?)
        raise ScalarMatchError.new(node.span, "#{path} requires #{fields.size} fields")
      end
      children = [] of NodeRef
      args.try &.each_with_index do |ref, index|
        value = lower_node(tree, ref)
        field = fields[index]
        unless type_of(value) == field.type
          raise ScalarMatchError.new(tree.resolve(ref).span, "#{path} field '#{field.name}' requires #{field.enum_name || field.type}")
        end
        children << value
      end
      append(ScalarNodeKind::EnumLiteral, node.span, tag, nil, path, children)
    end

    private def reject_match_write!(name : String, span : SourceSpan) : Nil
      if @match_bindings.has_key?(name)
        raise ScalarMatchError.new(span, "native match binding '#{name}' is read-only")
      end
    end

    private def lower_match_arms(tree : SyntaxTree, plan : ScalarMatchPlan) : Array(NodeRef)
      bindings = plan.bindings
      bindings.each do |group|
        group.each do |binding|
          slot = bind_local(ScalarMatchPlan.local_name(binding.slot), binding.type)
          raise ArgumentError.new("noncontiguous private match slots") unless slot == binding.slot
          @match_flow.not_nil!.bind_field(binding)
        end
      end
      guards = plan.guards
      result = [] of NodeRef
      @control_depth += 1
      @match_depth += 1
      begin
        plan.arms.each_with_index do |ref, index|
          group = bindings[index]
          previous = group.map { |binding| @match_bindings[binding.name]? }
          group.each { |binding| @match_bindings[binding.name] = binding.slot }
          begin
            if guard = guards[index]
              start = @nodes.size
              test = lower_node(tree, guard)
              (start...@nodes.size).each { |i| @match_flow.not_nil!.validate_guard_node!(@nodes[i]) }
              unless type_of(test).bool?
                raise ScalarMatchError.new(tree.resolve(guard).span, "native match guard requires Bool")
              end
              result << test
            end
            result << lower_match_body(tree, ref)
          ensure
            group.each_with_index do |binding, i|
              if slot = previous[i]
                @match_bindings[binding.name] = slot
              else
                @match_bindings.delete(binding.name)
              end
            end
          end
        end
      ensure
        @control_depth -= 1
        @match_depth -= 1
      end
      result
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
