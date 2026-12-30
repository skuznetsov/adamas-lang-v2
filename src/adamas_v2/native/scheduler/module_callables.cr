module AdamasV2
  private class SchedulerProgram
    private alias WorkerScope = Hash(String, Worker)
    @worker_scopes = {} of SyntaxTree => WorkerScope
    @worker_definitions = [] of Worker

    private def worker_scope(tree : SyntaxTree = @tree) : WorkerScope
      @worker_scopes[tree] ||= WorkerScope.new
    end

    private def callable_named?(name : String, tree : SyntaxTree = @tree) : Bool
      (tree.same?(@root_tree) && @name == name) || worker_scope(tree).has_key?(name) || helper_scope(tree).has_key?(name)
    end

    private def register_worker(node : SyntaxNode, name : String, params : Array(Tuple(String, Kind)), task : Kind) : Nil
      # Imports must not change the meaning of a caller's scheduler syntax.
      if @tree.module_export?(node) && name.in?("await", "scope", "listen")
        reject(node, "reserved scheduler name '#{name}' cannot be exported as an async worker")
      end
      if params.any? { |_, kind| kind == Kind::ByteSlice }
        reject(node, "only an ordinary synchronous helper can borrow a Slice(UInt8) parameter")
      end
      entry = @elision.try(&.omitted.includes?(node.ref)) ? -1 : reserve
      worker = Worker.new(@tree, node, params, entry, task)
      worker_scope[name] = worker
      @worker_definitions << worker
    end

    private def reject_hidden_worker(call : SyntaxNode) : Nil
      return if worker_scope.has_key?(call.name)
      if @worker_definitions.any? { |worker| worker.node.name == call.name && worker.async? }
        reject(call, "async worker '#{call.name}' is not visible here. A direct import and export are required")
      end
    end

    private def register_module_callables(origins : ProjectSourceOrigins) : Nil
      origins.origins.each do |origin|
        next if origin.tree.same?(@root_tree)
        in_source_tree(origin.tree) do
          if entry = @tree.root_c_exports.first?
            reject(entry, "only the root module can declare a C entry")
          end
          sequence(@tree.resolve(@tree.root)).each do |node|
            next if node.kind.require? || self.class.type_declaration?(node)
            unless (node.kind.function_def? || (@module_values && node.kind.method_def?)) && (name = node.name)
              reject(node, "a scheduled dependency admits only imports, value declarations, async workers and synchronous #{helper_label}s")
            end
            if callable_named?(name) || name.in?("spawn", "yield_now", "sleep_ms")
              reject(node, "duplicate or reserved scheduled function '#{name}'")
            end
            params, task = signature(node, false)
            if @tree.adamas_async_worker?(name)
              register_worker(node, name, params, task)
            else
              unless @module_values || params.any? { |_, kind| kind == Kind::ByteSlice }
                reject(node, "a scheduled dependency requires a Slice(UInt8) helper")
              end
              register_sync_helper(node, name, params, task)
            end
          end
        end
      end

      # Bind declarations, never imported names. A diamond shares the
      # worker entry but does not make a leaf visible to an indirect caller.
      @worker_definitions.each { |worker| bind_module_callable(origins, worker) }
      @sync_helpers.each { |helper| bind_module_callable(origins, helper) }
    end

    private def bind_module_callable(origins : ProjectSourceOrigins, callable : Worker | SyncHelper) : Nil
      return unless callable.tree.module_export?(callable.node)
      target = origins.origin_for(callable.tree.revision.unit).not_nil!
      definition = target.ref(callable.node.ref)
      name = callable.node.name.not_nil!
      origins.origins.each do |caller|
        next if caller.same?(target) || !origins.admits_call?(caller, definition, target)
        if callable_named?(name, caller.tree)
          reject(callable.node, "ambiguous module function '#{name}' in the same file scope")
        end
        if callable.is_a?(Worker)
          worker_scope(caller.tree)[name] = callable
        else
          helper_scope(caller.tree)[name] = callable
        end
      end
    end
  end
end
