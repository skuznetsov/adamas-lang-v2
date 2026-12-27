module AdamasV2
  # The program is minted only from the already sealed Adamas syntax tree.
  # Neither task entry points nor C expressions are supplied by callers.
  private class SchedulerProgram
    enum Kind
      Int
      Bool
      Channel
      Task
      Descriptor
      Unit
    end

    record Local, slot : Int32, kind : Kind
    record Value, code : String, kind : Kind, descriptor_slot : Int32? = nil
    record Worker, node : SyntaxNode, params : Array(Tuple(String, Kind)), entry : Int32

    # A spawn copies the parent's scalar slots. Channels and tasks are
    # invocation-local handles. A captured descriptor moves exactly once.
    private class Frame
      property locals : Hash(String, Local)
      property slots : Int32
      property used = Set(Int32).new
      property moved = Set(Int32).new
      property depth = 0
      property? typed_result = false
      property loop_head : Int32? = nil
      property breaks = [] of Int32

      def initialize(@locals = {} of String => Local, @slots = 0)
      end
    end

    getter name : String?
    getter params = [] of Tuple(String, Kind)
    getter span : SourceSpan
    getter cases = [] of String
    @workers = {} of String => Worker
    @frame = Frame.new

    def self.lower?(origins : ProjectSourceOrigins) : self?
      tree = origins.root_origin.tree
      return unless tree.language_profile.experimental_adamas?
      return unless scheduled?(tree)
      program = new(tree)
      if origins.origin_count != 1 || origins.require_edge_count != 0
        raise NativeBackendAbort.new(NativeDiagnosticCode::UnsupportedSyntax,
          "scheduled tasks require a single Adamas source unit", program.span)
      end
      program.lower
      program
    end

    private def self.scheduled?(tree : SyntaxTree) : Bool
      nodes = tree.nodes
      declared = Set(String).new
      nodes.each do |decl|
        next unless decl.kind.function_def? || decl.kind.method_def?
        declared << decl.name.not_nil!
      end
      nodes.any? do |node|
        next false unless node.kind.call?
        case node.name
        when "spawn", "yield_now", "sleep_ms"
          node.call_form.in?(CallForm::Implicit, CallForm::ImplicitArguments, CallForm::ParenthesizedDirect) &&
            !declared.includes?(node.name)
        when "await_bytes"
          node.child_count == 2 && node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized) &&
            !tree.root_c_exports.empty? && !declared.includes?("await_bytes")
        when "new"
          next false if node.child_count == 0
          type = tree.resolve(node.children.first)
          type.kind.generic_application? && type.child_count > 0 && path?(tree, tree.resolve(type.children.first), "Channel")
        else
          false
        end
      end
    end

    def self.path?(tree : SyntaxTree, node : SyntaxNode, name : String) : Bool
      node.kind.path? && !node.path_is_absolute && node.child_count == 1 && tree.resolve(node.children.first).name == name
    end

    private def initialize(@tree : SyntaxTree)
      @span = @tree.resolve(@tree.root).span
    end

    protected def lower : Nil
      root = @tree.resolve(@tree.root)
      statements = sequence(root)
      exports = @tree.root_c_exports
      reject(exports[1], "a scheduled program supports one root fun") if exports.size > 1
      export = exports.first?
      body = [] of SyntaxNode
      reserve # Stable entry zero, even with named workers.
      statements.each do |node|
        unless node.kind.function_def?
          reject(node, "a scheduled export admits only worker definitions at file scope") if export
          body << node
          next
        end
        name = node.name.not_nil!
        reject(node, "duplicate or reserved scheduled function '#{name}'") if @workers.has_key?(name) || @name == name || name.in?("spawn", "yield_now", "sleep_ms")
        if export && node.ref == export.ref
          unless name.matches?(/\A[A-Za-z][A-Za-z0-9_]*\z/) && name != "main" && name.downcase != "ad" && !name.starts_with?("ad_")
            reject(node, "a scheduled export requires a C identifier outside main and the ad_ runtime namespace")
          end
          @name = name
          @span = node.name_span || node.span
          @params = signature(node, true)
          body = function_body(node)
        else
          @workers[name] = Worker.new(node, signature(node, false), reserve)
        end
      end
      @frame = frame_for(@params, export)
      jump(0, @cases.size)
      statements(body, true)
      @workers.each_value do |worker|
        @frame = frame_for(worker.params, worker.node)
        jump(worker.entry, @cases.size)
        statements(function_body(worker.node), true)
      end
    end

    private def signature(node : SyntaxNode, exported : Bool) : Array(Tuple(String, Kind))
      parts = children(node)
      reject(node, "scheduled functions require a plain signature without effects or contracts") unless parts.size == 2 && parts.first.kind.function_signature? && parts.last.kind.function_body?
      items = children(parts.first)
      reject(node, "scheduled functions must return Int32") unless !items.empty? && path?(items.last, "Int32")
      items.pop
      names = Set(String).new
      items.map do |param|
        unless param.kind.parameter? && param.child_count == 1 && !param.external_parameter_name && (name = param.name) && names.add?(name)
          reject(param, "expected a unique, typed scheduled function parameter")
        end
        type = children(param).first
        kind = if path?(type, "Int32")
                 Kind::Int
               elsif !exported && channel_type?(type)
                 Kind::Channel
               elsif !exported && path?(type, "Bool")
                 Kind::Bool
               elsif path?(type, "BorrowedInt32")
                 Kind::Descriptor
               else
                 reject(type, "scheduled parameters require Int32, BorrowedInt32, or a worker channel or Bool")
               end
        {name, kind}
      end
    end

    private def frame_for(params : Array(Tuple(String, Kind)), declaration : SyntaxNode?) : Frame
      @frame = Frame.new
      if declaration
        reject(declaration, "scheduled functions must produce Int32") if function_body(declaration).empty?
        @frame.typed_result = true
      end
      params.each do |name, kind|
        @frame.locals[name] = Local.new(allocate(@tree.resolve(@tree.root)), kind)
      end
      @frame
    end

    private def function_body(node : SyntaxNode) : Array(SyntaxNode)
      children(children(node).last).flat_map { |part| sequence(part) }
    end

    private def sequence(node : SyntaxNode) : Array(SyntaxNode)
      node.kind.expressions? ? children(node) : [node]
    end

    private def children(node : SyntaxNode) : Array(SyntaxNode)
      node.children.map { |ref| @tree.resolve(ref) }
    end

    private def path?(node : SyntaxNode, name : String) : Bool
      self.class.path?(@tree, node, name)
    end

    private def channel_type?(node : SyntaxNode) : Bool
      return false unless (node.kind.generic_type? || node.kind.generic_application?) && node.child_count == 2
      args = children(node)
      path?(args[0], "Channel") && path?(args[1], "Int32")
    end

    private def reject(node : SyntaxNode, message : String) : NoReturn
      raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidType, message, node.span)
    end

    private def allocate(node : SyntaxNode) : Int32
      slot = @frame.slots
      reject(node, "a scheduled task exceeds 64 scalar frame slots") if slot >= 64
      @frame.slots += 1
      slot
    end

    private def reserve : Int32
      index = @cases.size
      @cases << ""
      index
    end

    private def jump(index : Int32, target : Int32) : Nil
      @cases[index] = "t->pc = #{target};"
    end

    # Every step installs its successor before calling a helper. A blocked
    # transfer resumes at the successor, never at the operation itself.
    private def emit(action : String) : Nil
      @cases << "t->pc = #{@cases.size + 1}; #{action}"
    end

    private def statements(nodes : Array(SyntaxNode), tail : Bool = false) : Nil
      @cases << "ad_finish(r, t, 0);" if tail && nodes.empty?
      nodes.each_with_index do |node, i|
        statement(node, tail && i == nodes.size - 1)
      end
    end

    private def scoped(node : SyntaxNode, tail : Bool = false) : Nil
      locals = @frame.locals.dup
      slots = @frame.slots
      @frame.depth += 1
      statements(sequence(node), tail)
      @frame.depth -= 1
      @frame.locals = locals
      @frame.slots = slots
    end

    private def statement(node : SyntaxNode, tail : Bool) : Nil
      parts = children(node)
      # Scratch values survive suspension through their consuming step.
      # Only bindings that remain in scope need slots in the next statement.
      base = @frame.slots
      case node.kind
      when .if?, .unless?
        test = condition(parts[0])
        @frame.slots = base
        branch = reserve
        yes = @cases.size
        scoped(parts[1], tail)
        skip = reserve
        no = @cases.size
        scoped(parts[2], tail)
        jump(skip, @cases.size)
        yes, no = no, yes if node.kind.unless?
        @cases[branch] = "t->pc = #{test} ? #{yes} : #{no};"
        return
      when .while?, .until?
        reject(node, "scheduled functions must produce Int32") if tail && @frame.typed_result?
        start = @cases.size
        @frame.depth += 1
        test = condition(parts[0])
        @frame.depth -= 1
        @frame.slots = base
        branch = reserve
        previous_head, previous_breaks = @frame.loop_head, @frame.breaks
        @frame.loop_head, @frame.breaks = start, [] of Int32
        scoped(parts[1])
        jump(reserve, start)
        done = @cases.size
        @frame.breaks.each { |pc| jump(pc, done) }
        @frame.loop_head, @frame.breaks = previous_head, previous_breaks
        yes, no = branch + 1, done
        yes, no = no, yes if node.kind.until?
        @cases[branch] = "t->pc = #{test} ? #{yes} : #{no};"
        @cases << "ad_finish(r, t, 0);" if tail
        return
      when .break?, .next?
        head = @frame.loop_head
        reject(node, "loop control requires a local loop without a value") unless head && parts.empty?
        if node.kind.break?
          @frame.breaks << reserve
        else
          jump(reserve, head)
        end
        return
      when .return?
        reject(node, "a scheduled return requires one Int32") unless parts.size == 1
        result = integer(parts[0])
        @cases << "ad_finish(r, t, #{result});"
        @frame.slots = base
        return
      when .assign?, .op_assign?
        target, rhs = parts
        reject(target, "a scheduled assignment requires a local") unless target.kind.var?
        name = target.name.not_nil!
        previous = @frame.locals[name]?
        if node.kind.op_assign?
          current = local(target)
          value = arithmetic(node, current, expression(rhs))
        else
          value = expression(rhs)
        end
        if value.kind.unit? || value.kind.descriptor? || (previous && value.kind != previous.kind)
          reject(node, "a scheduled assignment requires a stable, copyable local type")
        end
        @frame.slots = base
        slot = previous.try(&.slot) || allocate(target)
        @frame.locals[name] = Local.new(slot, value.kind)
        emit("t->v[#{slot}] = #{value.code};")
        value = Value.new("t->v[#{slot}]", value.kind)
      when .nop?
        value = Value.new("0", Kind::Unit)
      else
        value = expression(node)
        emit("(void)(#{value.code});") unless tail || value.kind.unit?
        @frame.slots = base
      end
      if tail
        reject(node, "scheduled functions must produce Int32") if @frame.typed_result? && !value.kind.int?
        reject(node, "scheduled task results must be Int32") unless value.kind.int? || value.kind.unit?
        @cases << "ad_finish(r, t, #{value.code});"
      end
    end
  end
end
