module AdamasV2
  # Recognize one private key lifetime. The syntax tree authenticates token
  # ownership. This matcher authenticates the ABI and the data flow within it.
  private record ProjectNativeInstanceForeignRetentionSource,
    key_local : String,
    borrowed_local : String,
    retained_local : String,
    borrowed_at : SyntaxNode,
    acquired_at : SyntaxNode,
    empty_read_at : SyntaxNode?,
    retained_at : SyntaxNode,
    retrieved_at : SyntaxNode,
    released_at : SyntaxNode do
    LIBRARY_NAME    = "ForeignSlot"
    STATEMENT_COUNT = 6

    private enum AbiType
      Int32
      UInt64
      VoidPointer
      UInt64Pointer
      Destructor
      NoReturn
    end

    private SIGNATURES = {
      "gc_base"             => {"GC_base", [AbiType::VoidPointer], AbiType::VoidPointer},
      "pthread_key_create"  => {nil, [AbiType::UInt64Pointer, AbiType::Destructor], AbiType::Int32},
      "pthread_setspecific" => {nil, [AbiType::UInt64, AbiType::VoidPointer], AbiType::Int32},
      "pthread_getspecific" => {nil, [AbiType::UInt64], AbiType::VoidPointer},
      "pthread_key_delete"  => {nil, [AbiType::UInt64], AbiType::Int32},
      "exit"                => {nil, [AbiType::Int32], AbiType::NoReturn},
    }

    def self.root_library(tree : SyntaxTree) : SyntaxNode?
      root = tree.resolve(tree.root)
      return root if root.kind.lib_def?
      return unless root.kind.expressions?
      root.children.each do |ref|
        statement = tree.resolve(ref)
        return statement if statement.kind.lib_def?
      end
      nil
    end

    def self.library_matches?(inventory : ProjectNativeInstanceInventory, library : SyntaxNode) : Bool
      origins = inventory.bridge.source_origins
      tree = origins.root_origin.tree
      return false unless origins.origin_count == 1 && tree.language_profile.crystal? && library.kind.lib_def?
      return false unless tree.nodes.count(&.kind.lib_def?) == 1
      index = inventory.bridge.hir_snapshot.nominal_index
      return false if {LIBRARY_NAME, "Int32", "UInt64", "Void", "Pointer", "NoReturn"}.any? { |name| index.root_slot_named(name) }

      path, body = children(tree, library)
      return false unless path?(tree, path, LIBRARY_NAME, absolute: false) && body.kind.lib_body?
      declarations = children(tree, body)
      declarations.size == SIGNATURES.size && declarations.map(&.name).uniq.size == declarations.size &&
        declarations.all? { |declaration| signature_matches?(tree, declaration) }
    end

    def self.resolve(tree : SyntaxTree, statements : Array(SyntaxNode), index : Int32) : self?
      return unless index >= 0 && index + STATEMENT_COUNT <= statements.size
      start, initialization, create_guard = statements[index, 3]

      borrow = guarded_call(tree, start, "gc_base", 1)
      return unless borrow
      borrowed_at, expected_address = borrow
      borrowed_local = cast_local(tree, tree.resolve(borrowed_at.children[1]))
      return unless borrowed_local && cast_local(tree, expected_address) == borrowed_local

      return unless initialization.kind.assign? && initialization.children.size == 2
      target, zero = children(tree, initialization)
      key = target.name
      return unless target.kind.var? && key && key != borrowed_local && literal?(zero, "0_u64")

      create = guarded_call(tree, create_guard, "pthread_key_create", 2)
      return unless create && literal?(create[1], "0")
      _, address, destructor = children(tree, create[0])
      return unless address.kind.pointer_of? && address.children.size == 1 &&
                    local?(tree.resolve(address.children.first), key) && destructor.kind.nil_literal?

      empty_read_at = empty_key_read(tree, statements[index + 3], key)
      set_index = index + (empty_read_at ? 4 : 3)
      return unless set_index + 3 <= statements.size
      set_guard, get_guard, delete_guard = statements[set_index, 3]
      set = guarded_call(tree, set_guard, "pthread_setspecific", 2)
      return unless set && literal?(set[1], "0")
      retained_at = set[0]
      _, set_key, set_address = children(tree, retained_at)
      retained_local = cast_local(tree, set_address)
      return unless local?(set_key, key) && retained_local && retained_local != key

      get = guarded_call(tree, get_guard, "pthread_getspecific", 1)
      return unless get && local?(tree.resolve(get[0].children[1]), key) && cast_local(tree, get[1]) == retained_local
      delete = guarded_call(tree, delete_guard, "pthread_key_delete", 1)
      return unless delete && local?(tree.resolve(delete[0].children[1]), key) && literal?(delete[1], "0")

      new(key, borrowed_local, retained_local, borrowed_at, create[0], empty_read_at, retained_at, get[0], delete[0])
    end

    def statement_count : Int32
      STATEMENT_COUNT + (empty_read_at ? 1 : 0)
    end

    record KeyAccess, node : SyntaxNode, rebinding : Bool

    def outside_key_access(tree : SyntaxTree, statements : Array(SyntaxNode), index : Int32) : KeyAccess?
      pending = [] of NodeRef
      region_end = index + statement_count
      statements.each_with_index do |statement, position|
        next if position >= index && position < region_end
        pending << statement.ref
        read : SyntaxNode? = nil
        rebind : SyntaxNode? = nil
        while ref = pending.pop?
          node = tree.resolve(ref)
          case node.kind
          when .class_def?, .module_def?, .lib_def?, .function_def?, .method_def?, .macro_def?, .require?
            next
          when .block?
            shadows_key = node.block_parameters.any? do |parameter|
              parameter.named_leaves.any? { |leaf| leaf.name == key_local }
            end
            next if shadows_key
          when .proc_literal?
            header = node.children[0...-1]
            shadows_key = header.any? do |child|
              parameter = tree.resolve(child)
              parameter.kind.proc_literal_parameter? && parameter.name == key_local
            end
            if shadows_key
              pending.concat(header)
              next
            end
          when .assign?
            target = tree.resolve(node.children.first)
            if key_variable?(target)
              rebind = target if !rebind || target.span.start_byte < rebind.span.start_byte
              pending << node.children.last
              next
            end
          when .var?
            read = node if key_variable?(node) && (!read || node.span.start_byte < read.span.start_byte)
          end
          pending.concat(node.children)
        end
        # A simple assignment only binds on its left, but its value can still
        # read the key. Operations such as += read their target as well.
        return KeyAccess.new(read, false) if read
        return KeyAccess.new(rebind, true) if rebind
      end
      nil
    end

    private def key_variable?(node : SyntaxNode) : Bool
      node.kind.var? && node.name == key_local
    end

    private def self.signature_matches?(tree : SyntaxTree, node : SyntaxNode) : Bool
      name = node.name
      return false unless node.kind.lib_function_decl? && name && (expected = SIGNATURES[name]?)
      external, inputs, result = expected
      parts = children(tree, node)
      if external
        mapping = parts.shift?
        return false unless mapping && mapping.kind.lib_external_name? && mapping.value == external
      end
      return false unless parts.size == 2
      parameters, restriction = parts
      return false unless parameters.kind.lib_function_parameters? && parameters.children.size == inputs.size &&
                          restriction.kind.lib_function_result? && restriction.children.size == 1 &&
                          abi_type?(tree, tree.resolve(restriction.children.first), result)

      parameters.children.zip(inputs).all? do |ref, type|
        parameter = tree.resolve(ref)
        parameter.kind.lib_function_parameter? && parameter.children.size == 1 &&
          abi_type?(tree, tree.resolve(parameter.children.first), type)
      end
    end

    private def self.abi_type?(tree : SyntaxTree, node : SyntaxNode, type : AbiType) : Bool
      case type
      in .int32?           then path?(tree, node, "Int32", absolute: true)
      in .u_int64?         then path?(tree, node, "UInt64", absolute: true)
      in .no_return?       then path?(tree, node, "NoReturn", absolute: true)
      in .void_pointer?    then pointer?(tree, node, "Void")
      in .u_int64_pointer? then pointer?(tree, node, "UInt64")
      in .destructor?
        return false unless node.kind.proc_type? && node.children.size == 1
        inputs = tree.resolve(node.children.first)
        inputs.kind.proc_type_inputs? && inputs.children.size == 1 &&
          pointer?(tree, tree.resolve(inputs.children.first), "Void")
      end
    end

    private def self.guarded_call(tree : SyntaxTree, node : SyntaxNode, name : String, arity : Int32) : Tuple(SyntaxNode, SyntaxNode)?
      comparison = guarded_condition(tree, node)
      return unless comparison && comparison.kind.call? && comparison.name == "==" &&
                    comparison.call_form.try(&.operator?) == true && comparison.children.size == 2
      call, expected = children(tree, comparison)
      {call, expected} if foreign_call?(tree, call, name, arity)
    end

    private def self.empty_key_read(tree : SyntaxTree, node : SyntaxNode, key : String) : SyntaxNode?
      condition = guarded_condition(tree, node)
      return unless condition && condition.kind.call? && condition.name == "null?" &&
                    condition.call_form.try(&.receiver?) == true && condition.children.size == 1
      call = tree.resolve(condition.children.first)
      call if foreign_call?(tree, call, "pthread_getspecific", 1) && local?(tree.resolve(call.children[1]), key)
    end

    private def self.guarded_condition(tree : SyntaxTree, node : SyntaxNode) : SyntaxNode?
      return unless node.kind.unless? && node.children.size == 3
      condition, failure, alternative = children(tree, node)
      condition if alternative.kind.nop? && foreign_call?(tree, failure, "exit", 1) && literal?(tree.resolve(failure.children[1]), "1")
    end

    private def self.foreign_call?(tree : SyntaxTree, node : SyntaxNode, name : String, arity : Int32) : Bool
      node.kind.call? && node.name == name && node.call_form.try(&.receiver_parenthesized?) == true &&
        node.children.size == arity + 1 && path?(tree, tree.resolve(node.children.first), LIBRARY_NAME, absolute: true)
    end

    private def self.cast_local(tree : SyntaxTree, node : SyntaxNode) : String?
      return unless node.kind.cast? && node.children.size == 2
      value, type = children(tree, node)
      value.name if value.kind.var? && pointer?(tree, type, "Void")
    end

    private def self.children(tree : SyntaxTree, node : SyntaxNode) : Array(SyntaxNode)
      node.children.map { |ref| tree.resolve(ref) }
    end

    private def self.local?(node : SyntaxNode, name : String) : Bool
      node.kind.var? && node.name == name
    end

    private def self.literal?(node : SyntaxNode, spelling : String) : Bool
      node.kind.number_literal? && node.integer_literal.try(&.raw_spelling) == spelling
    end

    private def self.pointer?(tree : SyntaxTree, node : SyntaxNode, pointee : String) : Bool
      node.kind.pointer_type? && node.children.size == 1 && path?(tree, tree.resolve(node.children.first), pointee, absolute: true)
    end

    private def self.path?(tree : SyntaxTree, node : SyntaxNode, name : String, *, absolute : Bool) : Bool
      node.kind.path? && node.path_is_absolute == absolute && node.children.size == 1 &&
        tree.resolve(node.children.first).name == name
    end
  end
end
