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
    @reader_types = {} of Tuple(Kind, String) => Array(TypeBinding)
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
              # Struct interfaces are checked field by field after the
              # graph of type and length parameters is complete.
              validate_public_types(node) unless node.kind.class_def?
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
          require_public_type(node, binding, signature)
        end
        return
      end
      children(node).each { |child| validate_public_types(child, signature) }
    end

    private def require_public_type(node : SyntaxNode, binding : TypeBinding, signature : Array(TypeBinding)?) : Nil
      reject(node, "private type '#{binding.name}' cannot appear in a module export") unless binding.exported?
      signature.try(&.push(binding))
    end

    # Check the open interface once, after role propagation and before any
    # alias can demand a specialization. Never invent a layout for a binder.
    private def validate_export_structs : Nil
      @declarations.each do |key, decl|
        next unless decl.node.kind.class_def? && @type_bindings[key]?.try(&.exported?)
        in_type_tree(key) do
          decl.fields.each_value { |type| validate_template_type(type, decl) }
          decl.readers.each_value do |field, type|
            reject(type, "a getter must name a stored field") unless decl.fields.has_key?(field)
            bindings = [] of TypeBinding
            validate_template_type(type, decl, bindings)
            @signature_types[type.ref] = bindings unless bindings.empty?
          end
        end
      end
    end

    private def validate_template_type(node : SyntaxNode, decl : Declaration,
                                       signature : Array(TypeBinding)? = nil, depth = 0) : Nil
      # Concrete structs have a full layout check below. Record their
      # reader dependencies under the same visibility rule as templates.
      return validate_public_types(node, signature) if decl.parameters.empty?
      reject(node, "scheduled type exceeds 32 levels") if depth >= 32
      parts = children(node)
      if node.kind.tuple_type? || node.kind.union_type? || node.kind.nilable_type?
        reject(node, "a tuple needs copyable scheduled values") if node.kind.tuple_type? && parts.empty?
        parts.each { |part| validate_template_type(part, decl, signature, depth + 1) }
        return
      end

      if node.kind.static_array_type?
        name = "StaticArray"
      elsif node.kind.path?
        name = simple_name(node)
        parts.clear
      elsif (node.kind.generic_type? || node.kind.generic_application?) && parts.size >= 2
        name = simple_name(parts.shift)
      else
        reject(node, "expected a type argument, received a length") if node.kind.number_literal?
        reject(node, "expected a finite scheduled value type")
      end

      # Binders shadow declarations in the defining file.
      if decl.parameters.includes?(name)
        reject(node, "a scheduled parameter cannot be a type constructor") unless parts.empty?
        reject(node, "length parameter '#{name}' cannot be used as a type") if decl.lengths.includes?(name)
        return
      end
      if name.in?("Task", "Channel")
        reject(node, "exported value types cannot contain task or channel handles")
      end
      target = nil
      if name == "StaticArray"
        reject(node, "StaticArray requires an element type and a length") unless parts.size == 2
      elsif name != "Tuple" || parts.empty?
        key = type_key(node, name)
        if binding = @type_bindings[key]?
          require_public_type(node, binding, signature)
        elsif !@types.has_key?(key)
          unproven(node, "'#{name}' lacks a proven by-value layout")
        end
        target = @declarations[key]?
        if parts.size != (target.try(&.parameters.size) || 0)
          reject(node, "wrong number of type arguments for '#{name}'")
        end
      end
      parts.each_with_index do |part, index|
        if (name == "StaticArray" && index == 1) || (target && target.lengths.includes?(target.parameters[index]))
          if part.kind.path?
            length = simple_name(part)
            reject(part, "expected a constant length, received type '#{length}'") unless decl.lengths.includes?(length)
          else
            array_length(part, Bindings.new)
          end
        else
          validate_template_type(part, decl, signature, depth + 1)
        end
      end
    end

    # Inference cannot turn an import into an implicit re-export. Check
    # the names written in the signature before transparent alias expansion.
    private def check_signature_visibility(call : SyntaxNode, callable : SyncHelper | Worker) : Nil
      return if callable.tree.same?(@tree)
      check_visible_types(call, @signature_types[callable.node.ref]?)
    end

    private def check_visible_types(call : SyntaxNode, bindings : Array(TypeBinding)?) : Nil
      return unless bindings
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
      return name if Kind::BUILTIN_ERRORS.any? { |error| name == error.name }
      if @type_names.includes?(name)
        reject(node, "type '#{name}' is not visible here. A direct import and export are required")
      end
      name
    end

    private def in_type_tree(key : String, &)
      tree = @type_bindings[key]?.try(&.tree) || @tree
      in_source_tree(tree) { yield }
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
      if (binding = @type_bindings[key]?) && binding.exported?
        check_export_value(binding.node, kind)
      end
    end

    private def check_export_value(node : SyntaxNode, kind : Kind) : Nil
      reject(node, "exported value types cannot contain task or channel handles") if kind.handles?
      reject(node, "exported value types require self-contained storage") if kind.local_only?
    end
  end
end
