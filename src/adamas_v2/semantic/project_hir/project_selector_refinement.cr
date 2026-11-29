require "./project_selector_members"

module AdamasV2
  # Checks one authored body against a finite, declared receiver domain and
  # the declared contracts of called methods. The result is a semantic
  # query, independent of method body validation and native representation.
  class ProjectSelectorRefinement
    private class Refusal < Exception
      getter result : ProjectSelectorRefused

      def initialize(@result : ProjectSelectorRefused)
        super(@result.message)
      end
    end

    @predicates = [] of ProjectSelectorPredicate
    @calls = [] of ProjectSelectorCall

    private def initialize(@members : ProjectSelectorMembers)
    end

    def self.check(
      sources : ProjectHirSourceSnapshot,
      declaration : ProjectHirNodeHandle,
      environment : PinnedCrystalSourceEnvironment,
    ) : ProjectSelectorResult
      unless sources.class == ProjectHirSourceSnapshot && environment.class == PinnedCrystalSourceEnvironment
        return ProjectSelectorRefused.new(ProjectSelectorRefusalCode::UnsupportedSource, "selector checking requires exact source and environment classes")
      end
      begin
        node = sources.resolve(declaration)
      rescue ArgumentError
        return ProjectSelectorRefused.new(ProjectSelectorRefusalCode::UnsupportedSource, "function handle is foreign to the source snapshot")
      end
      unit = declaration.source_ref.unit_key
      unless sources.parse_keys == [unit] && ProjectSelectorPrelude.supports?(environment)
        return ProjectSelectorRefused.new(ProjectSelectorRefusalCode::UnsupportedSource, "selector checking requires one source unit and the reviewed default prelude", declaration)
      end

      inventory = ProjectDeclarationInventory.from_snapshot(sources)
      events = inventory.events
      unless inventory.coverage_state.complete? && sources.nominal_index.footprints.empty? &&
             inventory.call_sites.all?(&.enclosing_callable) &&
             !ProjectSelectorMembers.affected_by_core_reopen?(sources, events)
        return ProjectSelectorRefused.new(ProjectSelectorRefusalCode::UnsupportedSource, "declarations could change the closed member inventory", declaration)
      end
      unless events.any? { |event| event.source_ref == declaration.source_ref && event.declaration_kind.function? && event.callable_owner_category.root? }
        return ProjectSelectorRefused.new(ProjectSelectorRefusalCode::UnsupportedSource, "the selected declaration must be a root function", declaration)
      end
      primitives = ProjectHirPrimitiveAuthority.bind(sources, environment)
      if primitives.is_a?(ProjectHirPrimitiveAuthorityRefusal)
        return ProjectSelectorRefused.new(ProjectSelectorRefusalCode::UnsupportedSource, primitives.message, declaration)
      end
      members = ProjectSelectorMembers.new(sources, unit, sources.tree_for(unit), primitives, events)
      new(members).check_function(node)
    rescue ex : Refusal
      ex.result
    end

    protected def check_function(node : SyntaxNode) : ProjectSelectorChecked
      parts = @members.children(node)
      unless parts.size == 2 && parts.first.kind.function_signature? && parts.last.kind.function_body?
        refuse(ProjectSelectorRefusalCode::UnsupportedBody, node, "an explicit root function signature and body are required")
      end
      header, body = parts
      layout = @members.signature(header, SyntaxNodeKind::Parameter)
      refuse(ProjectSelectorRefusalCode::UnsupportedBody, header, "explicit positional parameter and result types are required") unless layout
      parameters, result_node = layout
      result = @members.resolve_annotation(result_node).as?(ProjectHirPrimitiveType)
      refuse(ProjectSelectorRefusalCode::UnsupportedBody, result_node, "the root function must declare a supported primitive result") unless result

      bindings = ProjectSelectorBindings.new
      parameters.each do |parameter|
        value = @members.resolve_annotation(@members.children(parameter).first)
        refuse(ProjectSelectorRefusalCode::UnsupportedBody, parameter, "parameter needs a primitive or a closed set of concrete structs") unless value
        name = parameter.name.not_nil!
        refuse(ProjectSelectorRefusalCode::UnsupportedBody, parameter, "parameter binding is repeated") if bindings.has_key?(name)
        bindings[name] = value
      end

      actual, _ = evaluate(body, bindings)
      refuse(ProjectSelectorRefusalCode::ResultMismatch, body, "body result differs from the declared primitive result") unless actual == result
      ProjectSelectorChecked.new(result, @predicates, @calls)
    end

    private def evaluate(node : SyntaxNode, bindings : ProjectSelectorBindings) : Tuple(ProjectSelectorValue, ProjectSelectorBindings)
      case node.kind
      when .function_body?, .expressions?, .expressions_paren?
        sequence(node, bindings)
      when .var?
        value = bindings[node.name]?
        refuse(ProjectSelectorRefusalCode::UnsupportedBody, node, "local is unavailable on this path") unless value
        {value, bindings}
      when .bool_literal?, .number_literal?
        literal = @members.literal(node)
        refuse(ProjectSelectorRefusalCode::UnsupportedBody, node, "expected a supported primitive literal") unless literal
        {literal.primitive_type, bindings}
      when .assign?
        target, rhs = @members.children(node)
        name = target.name
        refuse(ProjectSelectorRefusalCode::UnsupportedBody, target, "assignment needs a local target") unless target.kind.var? && name
        value, updated = evaluate(rhs, bindings)
        {value, updated.merge({name => value})}
      when .if?
        conditional(node, bindings)
      when .call?
        evaluate_call(node, bindings)
      when .responds_to_predicate?, .and?, .or?, .not?
        when_true, when_false = condition(node, bindings)
        {ProjectHirPrimitiveType::Bool, join(when_true, when_false).not_nil!}
      else
        refuse(ProjectSelectorRefusalCode::UnsupportedBody, node, "expression has unsupported control flow or binding effects")
      end
    end

    private def sequence(node : SyntaxNode, bindings : ProjectSelectorBindings) : Tuple(ProjectSelectorValue, ProjectSelectorBindings)
      result = nil
      @members.children(node).each do |child|
        result, bindings = evaluate(child, bindings)
      end
      refuse(ProjectSelectorRefusalCode::UnsupportedBody, node, "expected a nonempty expression sequence") unless result
      {result, bindings}
    end

    private def conditional(node : SyntaxNode, bindings : ProjectSelectorBindings) : Tuple(ProjectSelectorValue, ProjectSelectorBindings)
      test, yes, no = @members.children(node)
      if yes.kind.nop? || no.kind.nop?
        refuse(ProjectSelectorRefusalCode::UnsupportedBody, node, "selector flow needs nonempty if and else branches")
      end
      when_true, when_false = condition(test, bindings)
      return evaluate(yes, when_true.not_nil!) unless when_false
      return evaluate(no, when_false) unless when_true

      left, after_yes = evaluate(yes, when_true)
      right, after_no = evaluate(no, when_false)
      value = join_value(left, right)
      refuse(ProjectSelectorRefusalCode::ResultMismatch, node, "if branches have incompatible result types") unless value
      {value, join(after_yes, after_no).not_nil!}
    end

    private def condition(node : SyntaxNode, bindings : ProjectSelectorBindings) : Tuple(ProjectSelectorBindings?, ProjectSelectorBindings?)
      case node.kind
      when .responds_to_predicate?
        partition(node, bindings)
      when .not?
        when_true, when_false = condition(@members.children(node).first, bindings)
        {when_false, when_true}
      when .and?
        left, right = @members.children(node)
        left_true, left_false = condition(left, bindings)
        return {nil, left_false} unless left_true
        right_true, right_false = condition(right, left_true)
        {right_true, join(left_false, right_false)}
      when .or?
        left, right = @members.children(node)
        left_true, left_false = condition(left, bindings)
        return {left_true, nil} unless left_false
        right_true, right_false = condition(right, left_false)
        {join(left_true, right_true), right_false}
      when .expressions_paren?
        if node.children.size == 1
          condition(@members.children(node).first, bindings)
        else
          bool_condition(node, bindings)
        end
      when .bool_literal?
        literal = @members.literal(node)
        refuse(ProjectSelectorRefusalCode::UnsupportedBody, node, "expected a Boolean literal") unless literal
        literal.bool_value ? {bindings, nil} : {nil, bindings}
      else
        bool_condition(node, bindings)
      end
    end

    private def bool_condition(node : SyntaxNode, bindings : ProjectSelectorBindings) : Tuple(ProjectSelectorBindings, ProjectSelectorBindings)
      value, updated = evaluate(node, bindings)
      refuse(ProjectSelectorRefusalCode::UnsupportedBody, node, "selector flow expects a Boolean condition") unless value == ProjectHirPrimitiveType::Bool
      {updated, updated}
    end

    private def partition(node : SyntaxNode, bindings : ProjectSelectorBindings) : Tuple(ProjectSelectorBindings?, ProjectSelectorBindings?)
      receiver, operand = @members.children(node)
      name = receiver.name
      alternatives = bindings[name]?
      unless receiver.kind.var? && name && alternatives.is_a?(Array)
        refuse(ProjectSelectorRefusalCode::UnstableReceiver, receiver, "bind the closed receiver value to a local before testing its selector")
      end

      selector_nodes = if operand.kind.symbol_literal?
                         [operand]
                       elsif operand.kind.nonempty_array_literal?
                         @members.children(operand)
                       else
                         refuse(ProjectSelectorRefusalCode::UnsupportedBody, operand, "selector operand must be a symbol or a nonempty symbol list")
                       end
      unless !selector_nodes.empty? && selector_nodes.all?(&.kind.symbol_literal?)
        refuse(ProjectSelectorRefusalCode::UnsupportedBody, operand, "selector list must contain one or more symbols")
      end
      selectors = selector_nodes.map(&.value.not_nil!)
      selector_nodes.each do |selector_node|
        if ProjectSelectorPrelude.reserved?(selector_node.value.not_nil!)
          # Preserve the original single-symbol refusal location. Lists identify
          # the exact guarded name that makes the partition unresolved.
          refusal_node = operand.kind.nonempty_array_literal? ? selector_node : node
          refuse(ProjectSelectorRefusalCode::UnresolvedSelector, refusal_node, "the selector can come from the pinned prelude")
        end
      end

      when_true, when_false = alternatives.partition do |slot|
        selectors.all? { |selector| @members.selector_present?(slot, selector) }
      end
      @predicates << ProjectSelectorPredicate.new(@members.handle(node), selectors, name, when_true, when_false)
      {
        when_true.empty? ? nil : bindings.merge({name => when_true.as(ProjectSelectorValue)}),
        when_false.empty? ? nil : bindings.merge({name => when_false.as(ProjectSelectorValue)}),
      }
    end

    private def evaluate_call(node : SyntaxNode, bindings : ProjectSelectorBindings) : Tuple(ProjectSelectorValue, ProjectSelectorBindings)
      unless node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
        refuse(ProjectSelectorRefusalCode::UnsupportedBody, node, "only explicit positional member calls have known binding effects")
      end
      children = @members.children(node)
      receiver = children.shift
      alternatives = bindings[receiver.name]?
      unless receiver.kind.var? && alternatives.is_a?(Array)
        refuse(ProjectSelectorRefusalCode::UnstableReceiver, receiver, "member call needs a closed local receiver")
      end
      selector = node.name.not_nil!
      if ProjectSelectorPrelude.reserved?(selector)
        refuse(ProjectSelectorRefusalCode::UnresolvedSelector, node, "the member call may resolve in the pinned prelude")
      end

      actual = children.map do |argument|
        value, bindings = evaluate(argument, bindings)
        primitive = value.as?(ProjectHirPrimitiveType)
        refuse(ProjectSelectorRefusalCode::InapplicableCall, node, "expected a primitive positional argument") unless primitive
        primitive
      end
      result = nil
      alternatives.each do |slot|
        type = @members.call_type(slot, selector, actual)
        refuse(ProjectSelectorRefusalCode::InapplicableCall, node, "no unique applicable public signature for #{slot.name}##{selector}", slot) unless type
        result = result ? join_value(result, type) : type
        refuse(ProjectSelectorRefusalCode::ResultMismatch, node, "the member has an incompatible result type", slot) unless result
      end
      @calls << ProjectSelectorCall.new(@members.handle(node), alternatives)
      {result.not_nil!, bindings}
    end

    # Branches share their input map. Writes and joins allocate a replacement
    # map, so a later assignment never reuses the previous binding's proof.
    private def join(left : ProjectSelectorBindings?, right : ProjectSelectorBindings?) : ProjectSelectorBindings?
      return right unless left
      return left unless right

      joined = ProjectSelectorBindings.new
      left.each do |name, first|
        if (second = right[name]?) && (value = join_value(first, second))
          joined[name] = value
        end
      end
      joined
    end

    private def join_value(left : ProjectSelectorValue, right : ProjectSelectorValue) : ProjectSelectorValue?
      return left if left == right
      return unless left.is_a?(Array) && right.is_a?(Array)
      (left + right).uniq(&.id)
    end

    private def refuse(code : ProjectSelectorRefusalCode, node : SyntaxNode, message : String, alternative : ProjectNominalSlotView? = nil) : NoReturn
      raise Refusal.new(ProjectSelectorRefused.new(code, message, @members.handle(node), alternative))
    end
  end
end
