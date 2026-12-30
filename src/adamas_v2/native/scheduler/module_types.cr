module AdamasV2
  private class SchedulerProgram
    # A key is minted once per exact declaration in this sealed program.
    # It cannot be spelled as a source identifier. All structural interning
    # (tuples, task results, channels, unions) includes that key recursively.
    private record TypeBinding, name : String, key : String, tree : SyntaxTree, node : SyntaxNode do
      def exported? : Bool
        tree.module_export?(node)
      end
    end

    private alias TypeScope = Hash(String, TypeBinding)
    @type_scopes = {} of SyntaxTree => TypeScope
    @type_bindings = {} of String => TypeBinding
    @type_names = Set(String).new
    @signature_types = {} of NodeRef => Array(TypeBinding)
    @module_values = false

    private def self.value_modules?(origins : ProjectSourceOrigins) : Bool
      origins.adamas_modules? && origins.origins.any? do |origin|
        tree = origin.tree
        # Include private declarations in exporting files. A signature
        # cannot smuggle one through a plain exported function.
        tree.has_module_exports? && tree.nodes.any? do |node|
          type_declaration?(node) || (tree.module_export?(node) &&
            (node.kind.method_def? || (node.kind.function_def? && tree.adamas_async_worker?(node.name))))
        end
      end
    end

    def self.type_declaration?(node : SyntaxNode) : Bool
      node.kind.class_def? || node.kind.enum_def? || node.kind.type_alias?
    end

    private def register_project_types(origins : ProjectSourceOrigins) : Nil
      units = origins.origins
      units.each do |unit|
        scope = @type_scopes[unit.tree] = TypeScope.new
        in_source_tree(unit.tree) do
          sequence(@tree.resolve(@tree.root)).each do |node|
            next unless self.class.type_declaration?(node)
            name = simple_name(children(node).first)
            reject(node, "duplicate or reserved scheduled type '#{name}'") if scope.has_key?(name)
            key = "#{name}@#{unit.captured.discovery_ordinal}"
            binding = TypeBinding.new(name, key, @tree, node)
            scope[name] = @type_bindings[key] = binding
            @type_names << name
          end
        end
      end

      # Bind only original declarations. Never forward an imported scope.
      @type_bindings.each_value do |binding|
        next unless binding.exported?
        owner = origins.origin_for(binding.tree.revision.unit).not_nil!
        definition = owner.ref(binding.node.ref)
        units.each do |caller|
          next if owner.same?(caller) || !origins.admits_declaration?(caller, definition, owner)
          scope = @type_scopes[caller.tree]
          if scope.has_key?(binding.name)
            reject(binding.node, "ambiguous module type '#{binding.name}' in the same file scope")
          end
          scope[binding.name] = binding
        end
      end

      units.each do |unit|
        in_source_tree(unit.tree) do
          nodes = sequence(@tree.resolve(@tree.root))
          nodes.each do |node|
            next unless @tree.module_export?(node)
            # Signatures and layouts are public. Function bodies may use
            # private helpers and private intermediate values.
            if self.class.type_declaration?(node)
              validate_public_types(node)
            else
              bindings = [] of TypeBinding
              validate_public_types(children(node).first, bindings)
              @signature_types[node.ref] = bindings unless bindings.empty?
            end
          end
          collect_declarations(nodes)
        end
      end
      resolve_declarations
    end

    private def validate_public_types(node : SyntaxNode, signature : Array(TypeBinding)? = nil) : Nil
      if node.kind.path?
        name = @tree.resolve(node.children.first).name
        if binding = @type_scopes[@tree][name]?
          reject(node, "private type '#{name}' cannot appear in a module export") unless binding.exported?
          signature.try(&.push(binding))
        end
        return
      end
      children(node).each { |child| validate_public_types(child, signature) }
    end

    # Inference cannot turn an import into an implicit re-export. Check
    # the names written in the signature before transparent alias expansion.
    private def check_signature_visibility(call : SyntaxNode, callable : SyncHelper | Worker) : Nil
      return if callable.tree.same?(@tree)
      return unless bindings = @signature_types[callable.node.ref]?
      bindings.each do |binding|
        unless @type_scopes[@tree][binding.name]?.try(&.key) == binding.key
          reject(call, "type '#{binding.name}' is not visible here. Import its declaring module directly")
        end
      end
    end

    private def type_key(node : SyntaxNode, name : String) : String
      return name if @type_scopes.empty?
      if binding = @type_scopes[@tree][name]?
        return binding.key
      end
      if @type_names.includes?(name)
        reject(node, "type '#{name}' is not visible here. A direct import and export are required")
      end
      name
    end

    private def in_type_tree(key : String, &)
      tree = @type_bindings[key]?.try(&.tree) || @tree
      in_source_tree(tree) { yield }
    end

    # The single-tree failure index cannot authenticate a foreign enum.
    # Resolve the written arms before union normalization erases duplicates
    # and aliases, then check each payload in its declaration's own scope.
    private def collect_module_errors(node : SyntaxNode, errors : Array(Kind)) : Nil
      if (node.kind.grouped_type? && node.child_count == 1) || (node.kind.union_type? && node.child_count >= 2)
        children(node).each { |child| collect_module_errors(child, errors) }
        return
      end
      kind = module_error(node)
      reject(node, "duplicate error in a scheduled failure set") if errors.includes?(kind)
      errors << kind
    end

    @error_depths = {} of Kind => Int32

    private def module_error(node : SyntaxNode) : Kind
      name = simple_name(node)
      key = type_key(node, name)
      binding = @type_bindings[key]?
      unless binding && binding.node.kind.enum_def? && !DeclaredFailureDomains::RESERVED_NAMES.includes?(name)
        reject(node, "a scheduled failure must be Int32, Bool or a declared enum error set")
      end
      # Layout construction has already rejected cycles. Retain the depth
      # of cached subtrees so declaration order cannot bypass the limit.
      kind = @types[key]
      unless @error_depths.has_key?(kind)
        depth = 1
        in_source_tree(binding.tree) do
          children(children(binding.node).last).each do |member|
            children(member).each do |field|
              type = children(field).first
              next if simple_name(type).in?("Int32", "Bool", "UInt32", "UInt64")
              nested = module_error(type)
              depth = Math.max(depth, 1 + @error_depths[nested])
              if depth > DeclaredFailureDomains::MAX_LAYOUT_DEPTH
                reject(type, "a declared failure exceeds the nested enum depth limit")
              end
            end
          end
        end
        @error_depths[kind] = depth
      end
      kind
    end

    private def check_export_layout(key : String, kind : Kind) : Nil
      if kind.handles? && (binding = @type_bindings[key]?) && binding.exported?
        reject(binding.node, "exported value types cannot contain task or channel handles")
      end
    end
  end
end
