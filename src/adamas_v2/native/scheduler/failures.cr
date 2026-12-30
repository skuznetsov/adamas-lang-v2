module AdamasV2
  private class SchedulerProgram
    @failure_domains : DeclaredFailureDomains?

    # An exact read can propagate its intrinsic error alongside declared
    # errors, using the same task and observation rules as other failures.
    private def worker_task(marker : SyntaxNode) : Kind
      type = children(marker).first
      return task_type(marker, Kind::Int) if path?(type, "Int32")
      return task_type(marker, Kind::Bool) if path?(type, "Bool")
      errors = [] of Kind
      collect_worker_errors(type, errors)
      task_type(marker, union_type(type, errors))
    end

    # Validate each authored arm before union normalization. The builtin
    # belongs to scheduled code only. It cannot extend scalar ABI domains.
    private def collect_worker_errors(type : SyntaxNode, errors : Array(Kind)) : Nil
      if (type.kind.grouped_type? && type.child_count == 1) || (type.kind.union_type? && type.child_count >= 2)
        children(type).each { |child| collect_worker_errors(child, errors) }
        return
      end
      if path?(type, Kind::ExactReadError.name) && @types[type_key(type, Kind::ExactReadError.name)]? == Kind::ExactReadError
        kind = Kind::ExactReadError
      elsif @type_scopes.empty?
        index = @failure_domains ||= DeclaredFailureDomains.new(@tree)
        domain = index.resolve(type.ref)
        reject(type, "a scheduled failure must be Int32, Bool or a declared enum error set") unless domain
        kind = @types[domain.type_names.first]
      else
        kind = module_error(type)
      end
      reject(type, "duplicate error in a declared enum error set") if errors.includes?(kind)
      errors << kind
    end

    # A task handle stays one word. Its static type carries the exact error
    # domain, including through channels, aliases and aggregate snapshots.
    private def task_type(node : SyntaxNode, error : Kind) : Kind
      unless error.int? || error.bool? || !error.variants.empty? ||
             (!error.alternatives.empty? && error.alternatives.all? { |member| !member.variants.empty? })
        reject(node, "a scheduled failure must be Int32, Bool or a declared enum error set")
      end
      reject(node, "a scheduled failure cannot contain task or channel handles") if error.handles?
      reject(node, "a scheduled failure exceeds 63 words plus its outcome tag") if error.width >= 64
      @has_failure = true
      key = application(node, "Task", [error])
      @types[key] ||= Kind.new(key, failure: error)
    end

    # Keep the legacy Task and Task(E) identities for Int32. The inferred
    # handle of a value-returning worker includes both nominal types.
    private def with_result(node : SyntaxNode, task : Kind, success : Kind) : Kind
      return task if success.int?
      reject(node, "a scheduled result cannot contain task or channel handles") if success.handles?
      if success.width < 1 || success.width > (task.failure ? 63 : 64)
        reject(node, "a scheduled result exceeds its frame including any outcome tag")
      end
      key = "<task:#{success},#{task.failure}>"
      @types[key] ||= Kind.new(key, success: success, failure: task.failure)
    end

    # A completed task has no suspended send or receive. Keep the immutable
    # error there for every joiner, without another per-task payload buffer.
    private def fail_worker(error : Value) : Nil
      if target = @frame.helper_return
        return complete_helper(target, error, true)
      end
      unwind = @frame.scopes.empty? ? "" : "ad_scope_abort(r, t, #{@frame.scopes.size}); "
      if target = @frame.await_target
        target.exits << @cases.size
        @cases << "#{pack(error)}#{unwind}ad_fail_await(r, t, t->v[#{target.slot}], buffer, #{error.kind.width});"
      else
        @cases << "#{pack(error)}#{unwind}ad_finish_error(r, t, buffer, #{error.kind.width});"
      end
    end

    private def outcome_type(error : Kind, success : Kind = Kind::Int) : Kind
      key = "<join:#{success},#{error}>"
      @types[key] ||= Kind.new(key, 1 + Math.max(success.width, error.width), outcome: error,
        variants: {"ok" => [success], "error" => [error]})
    end

    # The runtime validates dynamic identity and parentage before it can
    # cancel anything. The result has exactly the shape of one join.
    private def first_success(node : SyntaxNode, args : Array(SyntaxNode), allow_outcome : Bool) : Value
      reject(node, "Task.first_success requires an enclosing task scope") if @frame.scopes.empty?
      reject(node, "Task.first_success requires 2..8 tasks") unless args.size.in?(2..8)
      tasks = args.map { |arg| expression(arg) }
      kind = tasks.first.kind
      unless kind.task? && tasks.all? { |task| task.kind == kind }
        reject(node, "Task.first_success requires tasks of the same type")
      end
      error = kind.failure
      reject(node, "a fallible race requires match or try") if error && !allow_outcome
      @has_race = true
      ids = tasks.map(&.code).join(", ")
      success = kind.result_type
      output(node, error ? outcome_type(error, success) : success) do |dst|
        "ad_first_success(r, t, (const int[]){#{ids}}, #{tasks.size}, #{dst}, #{success.width}, #{error.try(&.width) || 0});"
      end
    end

    # ad_join owns all waiting and cancellation rules. Only its successful
    # continuation may read the completed task, still in its owning group.
    private def join_outcome(node : SyntaxNode, id : String, error : Kind, success : Kind) : Value
      kind = outcome_type(error, success)
      dst = allocate(node, kind)
      emit("ad_join(r, t, #{id}, #{dst + 1}, #{success.width}, -1);")
      emit("ad_observe_join(r, t, #{id}, #{dst}, #{success.width}, #{error.width});")
      frame_value(dst, kind)
    end

    # An expanded set may insert names before existing ones and have a
    # wider largest member. Remap the outer tag and zero the new padding.
    private def widen_error(node : SyntaxNode, value : Value, target : Kind) : Value
      members = value.kind.alternatives
      return coerce(node, value, target) if members.empty? || value.kind == target
      tags = members.map do |member|
        target.alternatives.index(member) || reject(node, "expected #{target} in scheduled expression")
      end
      tag = tags.pop.to_s
      tags.each_with_index do |mapped, original|
        tag = "(#{value.code} == #{original} ? #{mapped} : #{tag})"
      end
      Value.new([tag] + value.words[1..] + Array.new(target.width - value.kind.width, "0"), target)
    end

    private def propagate_join(node : SyntaxNode, result : Value) : Value
      source = result.kind.outcome
      reject(node, "scheduled try requires a fallible join") unless source && !result.kind.settled?
      target = @frame.failure
      reject(node, "try requires an enclosing fallible worker") unless target
      error = Value.new(result.words[1, source.width], source)
      branch = reserve
      fail_worker(widen_error(node, error, target))
      @cases[branch] = "t->pc = #{result.code} ? #{branch + 1} : #{@cases.size};"
      success = result.kind.variants["ok"].first
      Value.new(result.words[1, success.width], success)
    end

    # The first discriminator separates success from error, even when both
    # are Int32. An error union has a second, nominal discriminator.
    private def outcome_pattern(node : SyntaxNode, kind : Kind, error : Kind?,
                                bindings : Array(PatternBinding), names : Set(String)) : Pattern
      capture_error = kind.settled? && error && node.name == "error"
      if (node.kind.var? || node.kind.call?) && (node.name == "ok" || capture_error)
        field = capture_error ? error.not_nil! : kind.variants["ok"].first
        if node.call_form == CallForm::ParenthesizedDirect && node.child_count == 1
          arg = children(node).first
          bare = arg.kind.var? || (arg.kind.call? && arg.call_form == CallForm::Implicit)
          unless bare && arg.child_count == 0 && (name = arg.name) && name != "self" && name != "_" &&
                 name.matches?(/\A[a-z_][a-zA-Z0-9_]*\z/) && @tree.revision.bytes[arg.span.start_byte.to_i32...arg.span.end_byte.to_i32] == name.to_slice
            reject(arg, "expected a name in #{node.name}(name)")
          end
          names << name
          bindings << PatternBinding.new(name, field, 1)
        elsif node.child_count != 0 || !(node.kind.var? || node.call_form == CallForm::Implicit)
          reject(node, "expected #{node.name} or #{node.name}(name) in a fallible match")
        end
        return Pattern.new(kind, capture_error ? 1 : 0, [pattern_wildcard(field)])
      end
      if kind.settled? && node.name == "cancelled" && node.child_count == 0 &&
         (node.kind.var? || (node.kind.call? && node.call_form == CallForm::Implicit))
        return Pattern.new(kind, error ? 2 : 1, [] of Pattern)
      end
      reject(node, "expected ok or cancelled for an infallible task") unless error
      if error.alternatives.empty?
        pattern = parse_scheduler_pattern(node, error, 1, bindings, names)
      else
        owner, _ = variant_path(node.kind.variant_application? ? children(node).first : node)
        tag = error.alternatives.index(owner)
        reject(node, "scheduled match variant is outside the declared error set") unless tag
        field = parse_scheduler_pattern(node, owner, 2, bindings, names)
        pattern = Pattern.new(error, tag, [field])
      end
      Pattern.new(kind, 1, [pattern])
    end
  end
end
