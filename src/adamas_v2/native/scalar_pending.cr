module AdamasV2
  # A single suspension point with a statically known continuation. Rebuild
  # the plan from the authenticated graph at publication and at emission.
  class ScalarPendingPlan
    enum Action
      Start  = 0
      Resume = 1
      Cancel = 2
    end

    enum Status
      Done           =  0
      Pending        =  1
      Cancelled      =  2
      Invalid        = -1
      CloseFailed    = -2
      NotNonblocking = -3
      PollFailed     = -4
      DescriptorLost = -5
      ClockFailed    = -6
    end

    getter entry : FunctionRef
    getter owner : FunctionRef
    getter reader : FunctionRef
    getter width : Int32
    getter words : Int32
    getter handle_word : Int32
    @offsets : Array(Int32)

    # Phase, state address and prefix length precede the record buffer.
    BUFFER_WORD =  3
    MAX_TASKS   = 64

    def initialize(bodies : Hash(FunctionRef, ProjectScalarFunctionBody), export : ProjectScalarExport,
                   body : ProjectScalarFunctionBody, plan : ScalarOwnedPlan, @width : Int32,
                   budget : ScalarCompileBudget)
      @entry = export.reference
      @owner = body.candidate.reference
      tree = body.tree
      pull = tree.resolve(plan.read)
      @reader = pull.function_ref.not_nil!
      outer = bodies[@entry]
      outer_tree = outer.tree
      root = outer_tree.resolve(outer_tree.root)
      call = outer_tree.resolve(root.children.first) if root.child_count == 1
      if export.name.in?("fcntl", "poll", "clock_gettime_nsec_np")
        raise ScalarMatchError.new(outer.candidate.definition_span, "await_bytes requires a distinct hosted export name")
      end
      unless !export.abi.status_map && !outer_tree.contracts && !tree.contracts &&
             outer.candidate.parameter_count == 1 && outer.candidate.result_type.try(&.int32?) &&
             body.candidate.parameter_count == 1 && call && call.kind.match_call? && call.function_ref == @owner
        raise ScalarMatchError.new(outer.candidate.definition_span, "await_bytes requires a direct Int32 export matching one owner with a single slot and no contracts")
      end
      transfer = tree.resolve(plan.acquire)
      check_slot!(outer_tree, call)
      check_slot!(tree, transfer)
      site = suspension_site(tree, pull)
      bodies.each do |ref, current|
        slot_read = if ref == @owner
                      transfer.children.first
                    elsif ref == @entry
                      call.children.first
                    end
        current.tree.nodes.each do |node|
          budget.consume!(node.span)
          if node.function_ref == @entry || (node.function_ref == @owner && node.ref != call.ref) ||
             (node.function_ref == @reader && !node.ref.in?(pull.ref, site.ref))
            raise ScalarMatchError.new(node.span, "await_bytes requires a single direct owner call and one pull site")
          end
          if ref == @owner && node.span.start_byte < transfer.span.start_byte &&
             (node.kind.success_return? || node.kind.failure_return? || node.kind.try_call?)
            raise ScalarMatchError.new(node.span, "await_bytes cannot exit before taking the descriptor")
          end
          if slot_read && node.local_slot == 0 && node.ref != slot_read
            raise ScalarMatchError.new(node.span, "await_bytes cannot retain or reuse the borrowed transfer slot")
          end
        end
      end

      @words = BUFFER_WORD + (@width + 7) // 8
      @offsets = [] of Int32
      tree.local_types.each_with_index do |type, slot|
        @offsets << @words
        next if slot == 0 # The transfer pointer stays invocation-local.
        case type
        when .enum_value?
          @words += 1 + tree.match_context.not_nil!.domains.payload_words
        when .int32?, .bool?, .u_int32?, .u_int64?
          @words += 1
        else
          raise ScalarMatchError.new(pull.span, "await_bytes requires pointer-free scalar locals")
        end
      end
      @handle_word = local_word(tree.resolve(pull.children.last).local_slot.not_nil!)
    end

    def local_word(slot : Int32) : Int32
      @offsets[slot]
    end

    private def check_slot!(tree : ScalarTree, call : ScalarNode) : Nil
      arg = tree.resolve(call.children.first)
      unless arg.kind.local_read? && arg.local_slot == 0 && tree.value_type(arg.ref).borrowed_int32?
        raise ScalarMatchError.new(call.span, "await_bytes requires direct forwarding of the transfer slot")
      end
    end

    private def suspension_site(tree : ScalarTree, pull : ScalarNode) : ScalarNode
      statements = tree.resolve(tree.root).children
      index = statements.index { |ref| tree.resolve(ref).kind.own_cursor? }.not_nil!
      loop_node = statements[index + 1]?.try { |ref| tree.resolve(ref) }
      if loop_node && loop_node.kind.while?
        condition, body = loop_node.children.map { |ref| tree.resolve(ref) }
        first = body.kind.sequence? ? body.children.first?.try { |ref| tree.resolve(ref) } : body
        if condition.kind.bool? && condition.bool_value && first && first.kind.match?
          site = tree.resolve(first.children.first)
          return site if site.kind.try_call? && site.function_ref == @reader
        end
      end
      raise ScalarMatchError.new(pull.span, "await_bytes requires an immediate while true loop starting with match try on the registered reader")
    end
  end
end
