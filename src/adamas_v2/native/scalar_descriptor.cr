module AdamasV2
  # A descriptor operation is the whole body of a typed, private adapter.
  # Recover the declaration, receiver and variant layouts on every validation.
  class ScalarDescriptorPlan
    getter source : NodeRef
    getter kind : ScalarNodeKind
    getter error_name : String
    getter error_tag : Int32
    getter short_tag = 0
    getter item_tag = 0
    getter end_tag = 0
    getter width = 0

    def self.kind?(tree : SyntaxTree, node : SyntaxNode) : ScalarNodeKind?
      return unless node.kind.try_propagation? && node.child_count == 1 && tree.language_profile.experimental_adamas?
      op = tree.resolve(node.children.first)
      return unless op.kind.call? && op.call_form.try(&.receiver_parenthesized?)
      case op.name
      when "take_fd"     then ScalarNodeKind::TakeFd if op.child_count == 2
      when "read_bytes"  then ScalarNodeKind::ReadBytes if op.child_count == 3
      when "await_bytes" then ScalarNodeKind::AwaitBytes if op.child_count == 3
      when "close_fd"    then ScalarNodeKind::CloseFd if op.child_count == 2
      end
    end

    def initialize(body : ScalarTree, node : ScalarNode)
      @kind = node.kind
      context = body.match_context
      candidate = context.try(&.candidate)
      domain = candidate.try(&.failure_domain)
      unless context && candidate && domain && body.export_kind.borrowed_int32? && body.failure_type.try(&.enum_value?) &&
             !body.contracts && candidate.parameter_count == 1 && candidate.result_type == @kind.export_call_result &&
             body.resolve(body.root).children == [node.ref]
        raise ScalarMatchError.new(node.span, "a descriptor adapter requires one parameter and a single typed try expression without contracts")
      end
      tree = context.domains.tree
      definition = tree.resolve(candidate.definition_ref.node_ref)
      roots = ScalarContractSyntax.statements(tree, tree.resolve(definition.children.last).children)
      syntax = tree.resolve(roots.first) if roots.size == 1
      unless syntax && ScalarDescriptorPlan.kind?(tree, syntax) == @kind &&
             syntax.span.start_byte == node.span.start_byte && syntax.span.end_byte == node.span.end_byte
        raise ScalarMatchError.new(node.span, "descriptor operation differs from its exact adapter body")
      end
      @source = syntax.ref
      args = tree.resolve(syntax.children.first).children
      receiver = tree.resolve(args.first)
      local = body.resolve(node.children.first)
      unless receiver.kind.var? && local.kind.local_read? && local.local_slot == 0 && receiver.name == local.name &&
             receiver.span.start_byte == local.span.start_byte && receiver.span.end_byte == local.span.end_byte
        raise ScalarMatchError.new(node.span, "a descriptor operation requires its exact parameter as receiver")
      end
      arity = @kind.descriptor_read? ? 2 : (@kind.close_fd? ? 1 : 0)
      @error_name, @error_tag = variant(context, domain, args.last, arity)
      return unless @kind.descriptor_read?

      short_name, @short_tag = variant(context, domain, args[1], 1)
      unless short_name == @error_name
        raise ScalarMatchError.new(node.span, "short and I/O failures must belong to the same read error type")
      end
      step = context.result_name(candidate)
      variants = context.domains.variants_for(step).not_nil!
      fields = context.domains.fields_for("#{step}::Item")
      item = variants["#{step}::Item"]?
      ending = variants["#{step}::End"]?
      unless item && ending && variants.size == 2 && context.domains.fields_for("#{step}::End").empty? &&
             fields.size.in?(1..DeclaredFailureDomains::MAX_PAYLOAD_WORDS) && fields.all?(&.type.int32?)
        raise ScalarMatchError.new(node.span, "#{@kind.to_s.underscore} requires a unit End and an Item of 1 to 64 Int32 bytes")
      end
      @item_tag, @end_tag, @width = item, ending, fields.size
    end

    private def variant(context : ScalarMatchContext, domain : DeclaredFailureDomain,
                        ref : NodeRef, arity : Int32) : Tuple(String, Int32)
      tree = context.domains.tree
      arg = tree.resolve(ref)
      tag = domain.tag(tree, arg)
      literal = context.literal(arg)
      unless tag && literal && (fields = domain.fields_for(literal[0])).size == arity && fields.all?(&.type.int32?)
        raise ScalarMatchError.new(arg.span, "expected a declared descriptor error variant with #{arity} Int32 fields")
      end
      {literal[0].partition("::")[0], tag}
    end

    # ScalarOwnedPlan verifies all call sites and protects the handle local.
    # Additionally, an OS operation cannot be orphaned or paired with a
    # fabricated acquisition, a simulated reader or a no-op closer.
    def self.validate_program!(bodies : Hash(FunctionRef, ProjectScalarFunctionBody),
                               export : ProjectScalarExport?, budget : ScalarCompileBudget) : ScalarPendingPlan?
      pending = Set(FunctionRef).new
      bodies.each { |ref, body| pending << ref if body.tree.descriptor }
      return if pending.empty?
      unless export && export.kind.borrowed_int32? && !export.name.in?("read", "close", "__error")
        raise ScalarMatchError.new(bodies[pending.first].candidate.definition_span, "descriptor streams require a distinct hosted export name")
      end
      awaiting = nil
      bodies.each_value do |body|
        tree = body.tree
        tree.nodes.each do |node|
          budget.consume!(node.span)
          if node.kind.borrowed_int32_load? || node.kind.borrowed_int32_store?
            raise ScalarMatchError.new(node.span, "the transferred descriptor slot cannot be loaded or stored directly")
          end
        end
        next unless plan = tree.owned_cursor
        refs = [plan.acquire, plan.read, plan.close].map { |ref| tree.resolve(ref).function_ref.not_nil! }
        take, read, close = refs.map { |ref| bodies[ref].tree.descriptor }
        next unless take || read || close
        unless take && take.kind.take_fd? && read && read.kind.descriptor_read? && close && close.kind.close_fd? &&
               take.error_name == read.error_name
          raise ScalarMatchError.new(tree.resolve(plan.acquire).span, "own requires matching take_fd, read_bytes or await_bytes, and close_fd adapters")
        end
        if read.kind.await_bytes?
          if awaiting
            raise ScalarMatchError.new(tree.resolve(plan.read).span, "await_bytes requires a single resumable owner")
          end
          awaiting = ScalarPendingPlan.new(bodies, export, body, plan, read.width, budget)
        end
        refs.each { |ref| pending.delete(ref) }
      end
      unless pending.empty?
        raise ScalarMatchError.new(bodies[pending.first].candidate.definition_span, "descriptor adapters require an own registration")
      end
      awaiting
    end
  end
end
