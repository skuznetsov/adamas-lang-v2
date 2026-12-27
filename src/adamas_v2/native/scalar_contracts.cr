require "./scalar_contract_predicate"

module AdamasV2
  # The call spelling is contextual. Crystal source and calls on an
  # explicit receiver keep their ordinary meaning.
  module ScalarContractSyntax
    def self.directive?(tree : SyntaxTree, node : SyntaxNode) : Bool
      tree.language_profile.experimental_adamas? && node.kind.call? &&
        node.call_form.in?(CallForm::ParenthesizedDirect, CallForm::ImplicitArguments) &&
        node.name.in?("requires", "ensures", "invariant", "old") &&
        !tree.adamas_root_callable?(node.name.not_nil!)
    end

    def self.misplaced(node : SyntaxNode) : String
      case node.name
      when "old"       then "old is available only in ensures"
      when "invariant" then "invariant belongs at the start of a while body or in an immutable initializer"
      else                  "#{node.name} belongs at the start of a typed function or method"
      end
    end

    def self.contains?(tree : SyntaxTree, refs : Array(NodeRef), *, include_cleanup : Bool = false) : Bool
      return false unless tree.language_profile.experimental_adamas?
      pending = refs.dup
      while ref = pending.pop?
        node = tree.resolve(ref)
        return true if directive?(tree, node) || (include_cleanup && (ScalarScopeSyntax.obligation?(tree, node) || ScalarDescriptorPlan.kind?(tree, node)))
        pending.concat(node.children)
      end
      false
    end

    # Uncalled definitions must still honor their explicit obligations.
    def self.requires_validation?(candidate : ProjectFunctionCandidate) : Bool
      contains?(candidate.origin.tree, [candidate.definition_ref.node_ref], include_cleanup: true)
    end

    def self.statements(tree : SyntaxTree, refs : Array(NodeRef)) : Array(NodeRef)
      refs.flat_map do |ref|
        child = tree.resolve(ref)
        child.kind.expressions? ? child.children : [ref]
      end
    end

    def self.prefix(tree : SyntaxTree, refs : Array(NodeRef), *, invariant : Bool = false) : Int32
      return 0 unless tree.language_profile.experimental_adamas?
      refs.each_with_index do |ref, index|
        node = tree.resolve(ref)
        return index unless directive?(tree, node) && (invariant ? node.name == "invariant" : node.name.in?("requires", "ensures"))
      end
      refs.size
    end

    def self.predicate(tree : SyntaxTree, clause : SyntaxNode, kind : ScalarContractKind,
                       bindings : Hash(String, ScalarContractBinding), result : ScalarValueType?,
                       budget : ScalarCompileBudget?) : ScalarContractExpression
      budget.try(&.consume!(clause.span))
      unless clause.call_form == CallForm::ParenthesizedDirect && clause.child_count == 1
        raise ScalarContractError.new(clause.span, "#{clause.name} requires exactly one parenthesized Bool expression")
      end
      ScalarContractExpression.build(tree, clause.children.first, kind, bindings, result, budget)
    end
  end

  # One transient input, consumed after ScalarTree has validated its slots.
  record ScalarContractSource, tree : SyntaxTree, roots : Array(NodeRef),
    parameter_count : Int32, result : ScalarValueType?, budget : ScalarCompileBudget?

  # Derive every guard from the original syntax after validating the scalar
  # slots. There is no public constructor that accepts a pre-built predicate
  # or lets a caller attach guards from another function or revision.
  class ScalarContracts
    @pre = [] of ScalarContractExpression
    @post = [] of ScalarContractExpression
    @invariants = {} of NodeRef => Array(ScalarContractExpression)
    @roots : Array(NodeRef)
    @source : SyntaxTree
    @parameter_count : Int32
    @result : ScalarValueType?

    def preconditions : Array(ScalarContractExpression)
      @pre.dup
    end

    def postconditions : Array(ScalarContractExpression)
      @post.dup
    end

    def invariants(ref : NodeRef) : Array(ScalarContractExpression)
      @invariants[ref]?.try(&.dup) || [] of ScalarContractExpression
    end

    def bound_to?(source : SyntaxTree, roots : Array(NodeRef), count : Int32, result : ScalarValueType?) : Bool
      @source.same?(source) && @roots == roots && @parameter_count == count && @result == result
    end

    def initialize(input : ScalarContractSource, scalar : ScalarTree)
      @source = input.tree
      @roots = roots = input.roots.dup
      @parameter_count = input.parameter_count
      @result = input.result
      budget = input.budget
      unless @source.revision.same?(scalar.revision) && scalar.language_profile.experimental_adamas? &&
             @source.language_profile == scalar.language_profile && @parameter_count.in?(0..scalar.local_count)
        raise ArgumentError.new("contract source or argument slots differ from scalar IR")
      end
      names = scalar.local_names
      types = scalar.local_types
      bindings = {} of String => ScalarContractBinding
      @parameter_count.times { |i| bindings[names[i]] = ScalarContractBinding.new(i, types[i]) }
      result_shadowed = names.includes?("result")
      prefix = ScalarContractSyntax.prefix(@source, roots)
      roots.first(prefix).each do |ref|
        clause = @source.resolve(ref)
        unless @result
          raise ScalarContractError.new(clause.span, "#{clause.name} belongs at the start of a typed function or method")
        end
        if clause.name == "requires"
          raise ScalarContractError.new(clause.span, "requires must precede ensures") unless @post.empty?
          @pre << ScalarContractSyntax.predicate(@source, clause, ScalarContractKind::Requires, bindings, nil, budget)
        else
          if result_shadowed
            raise ScalarContractError.new(clause.span, "ensures reserves result for the successful return value")
          end
          @post << ScalarContractSyntax.predicate(@source, clause, ScalarContractKind::Ensures, bindings, @result, budget)
        end
      end
      # Match loop heads by their complete source ranges, including nested
      # loops. Never make a local declared later visible to an earlier head.
      loops = {} of Tuple(Int64, Int64) => Array(NodeRef)
      pending = roots.skip(prefix)
      while ref = pending.pop?
        node = @source.resolve(ref)
        if node.kind.while?
          body = ScalarContractSyntax.statements(@source, [node.children.last])
          count = ScalarContractSyntax.prefix(@source, body, invariant: true)
          if count > 0
            loops[{node.span.start_byte, node.span.end_byte}] = body.first(count)
            pending << node.children.first
            pending.concat(body.skip(count))
            next
          end
        end
        if ScalarContractSyntax.directive?(@source, node)
          raise ScalarContractError.new(node.span, ScalarContractSyntax.misplaced(node))
        end
        pending.concat(node.children)
      end
      scalar.nodes.each do |node|
        if node.kind.assign? && (slot = node.local_slot)
          bindings[names[slot]] = ScalarContractBinding.new(slot, types[slot])
        elsif node.kind.while? && (refs = loops.delete({node.span.start_byte, node.span.end_byte}))
          @invariants[node.ref] = refs.map do |ref|
            ScalarContractSyntax.predicate(@source, @source.resolve(ref), ScalarContractKind::Invariant, bindings, nil, budget)
          end
        elsif node.kind.stack_object_init? && (profile = scalar.stack_object_profile) && profile.invariants?
          syntax = profile.source_node(SyntaxNodeKind::Assign, node.span)
          shape = profile.assignment_constructor(syntax).not_nil!
          @invariants[node.ref] = shape.invariants(@source, node.local_slot.not_nil!, budget) if shape.invariants?
        end
      end
      raise ArgumentError.new("loop invariant has no matching scalar loop") unless loops.empty?
    end
  end
end
