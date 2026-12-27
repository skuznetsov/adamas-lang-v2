module AdamasV2
  # One local acquisition and two authenticated operations. The syntax
  # supplies the pair constructor, never layout offsets or LLVM tag values.
  class ScalarOwnedPlan
    getter source : NodeRef
    getter acquire : NodeRef
    getter read : NodeRef
    getter close : NodeRef
    getter end_tag : Int32
    getter combined_tag : Int32
    getter primary_width : Int32
    getter cleanup_width : Int32
    @primary_tags : Array(Int32)

    def primary_tags : Array(Int32)
      @primary_tags.dup
    end

    def initialize(body : ScalarTree, marker : ScalarNode)
      context = body.match_context.not_nil!
      tree = context.domains.tree
      owner = context.candidate
      @read, @close = marker.children
      pull = body.resolve(@read)
      release = body.resolve(@close)
      read_function = context.inventory.resolve(pull.function_ref.not_nil!)
      close_function = context.inventory.resolve(release.function_ref.not_nil!)
      wrapper = tree.parent_of(pull.function_syntax_ref.not_nil!)
      syntax = tree.parent_of(wrapper.ref) if wrapper
      unless owner && syntax && ScalarScopeSyntax.ownership?(tree, syntax) &&
             syntax.call_form == CallForm::ParenthesizedDirect && syntax.child_count == 4 &&
             syntax.span.start_byte == marker.span.start_byte && syntax.span.end_byte == marker.span.end_byte
        raise ScalarMatchError.new(marker.span, "own requires an exact direct registration")
      end
      @source = syntax.ref
      parts = syntax.children
      [pull, release].each_with_index do |call, index|
        operation = tree.resolve(parts[index + 1])
        unless operation.kind.try_propagation? && operation.children == [call.function_syntax_ref] &&
               operation.span.start_byte == call.span.start_byte && operation.span.end_byte == call.span.end_byte
          raise ScalarMatchError.new(operation.span, "own requires direct read and close calls with try")
        end
      end

      pair = tree.resolve(parts.last)
      literal = context.literal(pair)
      unless pair.kind.path? && literal
        raise ScalarMatchError.new(pair.span, "own requires a declared combined failure variant")
      end
      path, @combined_tag = literal
      combined = path.partition("::")[0]
      fields = context.domains.fields_for(path)
      primary = fields[0]?.try(&.enum_name)
      cleanup = fields[1]?.try(&.enum_name)
      unless primary && cleanup && fields.size == 2 && [primary, cleanup, combined].uniq.size == 3 &&
             context.domains.variants_for(combined).try(&.size) == 1
        raise ScalarMatchError.new(pair.span, "combined failure needs two distinct enum fields for work and close")
      end
      @primary_width = fields.first.width
      @cleanup_width = fields.last.width
      @primary_tags = context.domains.variants_for(primary).not_nil!.values
      errors = [primary, cleanup, combined].sort
      unless owner.failure_domain.try(&.type_names.sort) == errors &&
             read_function.failure_domain.try(&.type_names.sort) == errors &&
             close_function.failure_domain.try(&.type_names) == [cleanup] &&
             read_function.result_type.try(&.enum_value?) && close_function.result_type.try(&.int32?)
        raise ScalarMatchError.new(marker.span, "owner and pull must declare work, close and combined failures, and close must return Int32 with only the close failure")
      end
      step = context.result_name(read_function)
      variants = context.domains.variants_for(step).not_nil!
      ending = variants["#{step}::End"]?
      unless ending && variants.size == 2 && context.domains.fields_for("#{step}::End").empty? &&
             !context.domains.fields_for("#{step}::Item").empty? && !errors.includes?(step)
        raise ScalarMatchError.new(pull.span, "owned pull must return a distinct enum with Item fields and a unit End")
      end
      @end_tag = ending
      @acquire = validate_binding!(body, marker, tree.resolve(parts.first), owner, primary)
    end

    # A local handle is consumed by the registration. Only the exact two
    # operations may subsequently read its slot. Reconstruct this from IR
    # even for unused functions or a tree revalidated at publication.
    private def validate_binding!(body : ScalarTree, marker : ScalarNode, handle : SyntaxNode,
                                  owner : ProjectFunctionCandidate, primary : String) : NodeRef
      statements = body.resolve(body.root).children
      index = statements.index(marker.ref).not_nil!
      binding = body.resolve(statements[index - 1]) if index > 0
      if binding && binding.kind.assign?
        acquired = body.resolve(binding.children.first)
        slot = binding.local_slot
      end
      unless handle.kind.var? && binding && slot && slot >= owner.parameter_count && binding.name == handle.name &&
             acquired && acquired.kind.try_call? && acquired.call_result_type.try(&.int32?) &&
             body.match_context.not_nil!.inventory.resolve(acquired.function_ref.not_nil!).failure_domain.try(&.type_names) == [primary]
        raise ScalarMatchError.new(handle.span, "own requires the immediately preceding fresh Int32 local from a fallible acquisition")
      end

      pull = body.resolve(@read)
      release = body.resolve(@close)
      args = pull.children.map { |ref| body.resolve(ref) }
      unless args.size.in?(1, 2) && release.child_count == args.size && args.last.local_slot == slot &&
             (args.size == 1 || body.value_type(args.first.ref).borrowed_int32?) &&
             args.all?(&.kind.local_read?)
        raise ScalarMatchError.new(pull.span, "owned calls require the handle, optionally preceded by a borrowed Int32 slot")
      end
      slots = args.map(&.local_slot)
      allowed = Set(NodeRef){binding.ref}
      nodes = body.nodes
      validate_loops!(body, marker, pull) if nodes.any?(&.kind.cursor_break?)
      nodes.each do |node|
        unless node.function_ref && node.function_ref.in?(pull.function_ref, release.function_ref)
          check_work_error!(body, node) if node.span.start_byte >= marker.span.end_byte
          next
        end
        arguments = node.children.first(args.size)
        unless node.span.start_byte >= marker.span.start_byte && arguments.size == slots.size &&
               arguments.each_with_index.all? { |ref, i| (arg = body.resolve(ref)).kind.local_read? && arg.local_slot == slots[i] }
          raise ScalarMatchError.new(node.span, "owned calls must use the exact registered arguments")
        end
        allowed << arguments.last
      end
      nodes.each do |node|
        if node.local_slot == slot && !allowed.includes?(node.ref)
          raise ScalarMatchError.new(node.span, "owned handle cannot be reassigned, copied or passed outside its registered operations")
        end
      end
      acquired.ref
    end

    # A break closes only the innermost loop making the registered pull.
    # A nested housekeeping loop cannot end the surrounding cursor.
    private def validate_loops!(body : ScalarTree, marker : ScalarNode, pull : ScalarNode) : Nil
      pending = [{body.root, nil.as(NodeRef?)}]
      pulling = Set(NodeRef).new
      breaks = {} of NodeRef => ScalarNode
      while entry = pending.pop?
        ref, loop_ref = entry
        node = body.resolve(ref)
        if node.kind.while?
          condition, statements = node.children
          pending << {condition, nil} << {statements, ref}
          next
        end
        if node.kind.cursor_break?
          unless loop_ref && node.span.start_byte >= marker.span.end_byte
            raise ScalarMatchError.new(node.span, "break requires a registered cursor loop")
          end
          breaks[loop_ref] = node
        elsif loop_ref && node.function_ref == pull.function_ref
          pulling << loop_ref
        end
        node.children.each { |child| pending << {child, loop_ref} }
      end
      breaks.each do |ref, node|
        unless pulling.includes?(ref)
          raise ScalarMatchError.new(node.span, "break requires a pull in the same cursor loop")
        end
      end
    end

    # C and Both travel through the public pull channel on replay. A raw
    # reader or new work error cannot impersonate a completed close. That
    # would lose one of two unrelated failures when completing the scope.
    private def check_work_error!(body : ScalarTree, node : ScalarNode) : Nil
      if node.kind.failure_return?
        value = body.resolve(node.children.first)
        return if value.kind.enum_literal? && @primary_tags.includes?(value.value)
      elsif node.kind.try_call?
        callee = body.match_context.not_nil!.inventory.resolve(node.function_ref.not_nil!)
        return if callee.failure_domain.try(&.tags.all? { |tag| @primary_tags.includes?(tag) })
      else
        return
      end
      raise ScalarMatchError.new(node.span, "only the owned operations may propagate close or combined failures")
    end

    # Validate the adapters against their actual bodies, including
    # uncalled fallible definitions. A helper cannot call the raw closer
    # behind the owner's back, even with a reconstructed integer token.
    def self.validate_program!(bodies : Hash(FunctionRef, ProjectScalarFunctionBody), main : ScalarTree?,
                               budget : ScalarCompileBudget) : Nil
      return unless bodies.any? { |_, body| body.tree.owned_cursor }
      openers = Set(FunctionRef).new
      reserved = Set(FunctionRef).new
      readers = {} of FunctionRef => ScalarOwnedPlan
      bodies.each_value do |body|
        tree = body.tree
        next unless plan = tree.owned_cursor
        read = tree.resolve(plan.read).function_ref.not_nil!
        close = tree.resolve(plan.close).function_ref.not_nil!
        openers << tree.resolve(plan.acquire).function_ref.not_nil!
        reserved << read << close
        readers[read] = plan
      end
      readers.each { |ref, plan| plan.validate_reader!(bodies[ref].tree, budget) }
      pending = [] of Tuple(FunctionRef, SourceSpan)
      trees = bodies.values.map(&.tree)
      trees << main if main
      trees.each do |tree|
        registration = tree.owned_cursor.try { |plan| tree.resolve(plan.read).span.start_byte }
        allowed = tree.owned_cursor.try do |plan|
          [tree.resolve(plan.read).function_ref, tree.resolve(plan.close).function_ref]
        end
        tree.nodes.each do |node|
          budget.consume!(node.span)
          next unless target = node.function_ref
          pending << {target, node.span} if registration && node.span.start_byte >= registration
          if openers.includes?(target) && tree.owned_cursor.try(&.acquire) != node.ref
            raise ScalarMatchError.new(node.span, "an owned acquisition requires its own immediate registration")
          end
          if reserved.includes?(target) && !allowed.try(&.includes?(target))
            raise ScalarMatchError.new(node.span, "owned read and close cannot be called outside their registration")
          end
        end
      end

      # An adapter or processing helper must not re-enter an owner while
      # the outer obligation is live. Walk each reached body at most once.
      checked = Set(FunctionRef).new
      while edge = pending.pop?
        target, span = edge
        next unless checked.add?(target)
        tree = bodies[target].tree
        if tree.owned_cursor
          raise ScalarMatchError.new(span, "nested or reentrant owned cursor calls are not supported")
        end
        tree.nodes.each do |node|
          budget.consume!(node.span)
          if child = node.function_ref
            pending << {child, node.span}
          end
        end
      end
    end

    protected def validate_reader!(tree : ScalarTree, budget : ScalarCompileBudget) : Nil
      tree.nodes.each do |node|
        budget.consume!(node.span)
        check_work_error!(tree, node)
      end
    end
  end
end
