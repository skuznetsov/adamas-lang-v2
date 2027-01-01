module AdamasV2
  private class SchedulerProgram
    private def resolve_alias(node : SyntaxNode, name : String) : Kind
      if known = @types[name]?
        return known
      end
      reject(node, "recursive or excessively deep scheduled alias '#{name}'") if @building.size >= 32 || !@building.add?(name)
      kind = in_type_tree(name) { resolve_type(@aliases[name]) }
      @building.delete(name)
      @types[name] = kind
    end

    # Alternative order is independent of spelling, including aliases and T?.
    # Only a proven member can be injected. Padding is canonical for equality.
    private def union_type(node : SyntaxNode, args : Array(Kind)) : Kind
      reject(node, "a union cannot store an owned buffer") if args.any?(&.owns_buffer?)
      members = args.flat_map { |arg| arg.alternatives.empty? ? [arg] : arg.alternatives }.uniq.sort_by(&.name)
      reject(node, "empty scheduled union") if members.empty?
      return members.first if members.size == 1
      key = application(node, "Union", members)
      width = 1 + members.max_of(&.width)
      reject(node, "a scheduled union exceeds 64 words including its tag") if width > 64
      @types[key] ||= Kind.new(key, width, alternatives: members)
    end

    private def coerce(node : SyntaxNode, value : Value, kind : Kind) : Value
      return value if value.kind == kind
      tag = kind.alternatives.index(value.kind)
      reject(node, "expected #{kind} in scheduled expression") unless tag
      Value.new([tag.to_s] + value.words + Array.new(kind.width - 1 - value.words.size, "0"), kind)
    end

    private def tested_kind(node : SyntaxNode) : Kind
      node.kind.nil_predicate? ? @types["Nil"] : resolve_type(children(node).last)
    end

    private def type_test(node : SyntaxNode, value : Value) : Value
      tested = tested_kind(node)
      return Value.new("1", Kind::Bool) if value.kind == tested
      tag = value.kind.alternatives.index(tested)
      reject(node, "expected a member of #{value.kind} for the scheduled type test") unless tag
      Value.new("(#{value.code} == #{tag})", Kind::Bool)
    end

    # Narrow only a direct local with a proven single alternative. The slot
    # still holds the original tagged value after both arms, so read-only
    # views never need write-back or a tag update after suspension.
    private def branch_scope(test : SyntaxNode, body : SyntaxNode, positive : Bool, tail : Bool) : Bool
      unless (test.kind.nil_predicate? || test.kind.is_a_predicate?) && (subject = children(test).first).kind.var? &&
             (name = subject.name) && (binding = @frame.locals[name]?) && !binding.kind.alternatives.empty?
        return scoped(body, tail)
      end
      tested = tested_kind(test)
      members = binding.kind.alternatives.select { |member| (member == tested) == positive }
      return scoped(body, tail) unless members.size == 1
      @frame.locals[name] = Local.new(binding.slot + 1, members.first)
      @pattern_bindings << Set{name}
      continues = scoped(body, tail)
      @pattern_bindings.pop
      @frame.locals[name] = binding
      continues
    end
  end
end
