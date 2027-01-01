require "./static_array"

module AdamasV2
  # Types are interned per program. Layout equality alone never licenses a
  # transfer. Only compiler-created, invocation-local channels carry handles.
  class SchedulerValueType
    getter name : String
    getter width : Int32
    getter element : SchedulerValueType?
    getter fields : Array(SchedulerValueType)
    getter readers = {} of String => Int32
    getter variants : Hash(String, Array(SchedulerValueType))
    getter alternatives : Array(SchedulerValueType)
    getter? indexed : ::Bool
    getter? handles : ::Bool
    getter? local_only : ::Bool
    getter? owns_buffer : ::Bool
    # Word offsets identify stored leaves even when getters alias a field
    # or several type parameters specialize to the same type.
    getter owner_offsets = [] of Int32
    getter static_array : SchedulerStaticArrayLayout?
    getter failure : SchedulerValueType?
    getter success : SchedulerValueType?
    getter outcome : SchedulerValueType?
    getter? settled : ::Bool
    getter completion_row : SchedulerValueType?

    def initialize(@name : String, @width = 1, *, @element = nil, @fields = [] of SchedulerValueType,
                   @variants = {} of String => Array(SchedulerValueType), @indexed = false,
                   @alternatives = [] of SchedulerValueType, @failure = nil, @success = nil, @outcome = nil, @settled = false,
                   @completion_row = nil, @local_only = false, @static_array = nil, @owns_buffer = false)
      if layout = @static_array
        @width = layout.words
        @fields = Array.new(layout.length, layout.element)
        @indexed = true
      end
      if @owns_buffer
        @owner_offsets << 0 if @fields.empty?
        base = 0
        @fields.each do |field|
          field.owner_offsets.each { |offset| @owner_offsets << base + offset }
          base += field.width
        end
      end
      @local_only ||= @fields.any?(&.local_only?) ||
                      @variants.any? { |_, fields| fields.any?(&.local_only?) } || @alternatives.any?(&.local_only?)
      @handles = task? || !@element.nil? || !@completion_row.nil? ||
                 @fields.any?(&.handles?) ||
                 @variants.any? { |_, fields| fields.any?(&.handles?) } || @alternatives.any?(&.handles?)
    end

    Int        = SchedulerValueType.new("Int32")
    Bool       = SchedulerValueType.new("Bool")
    Task       = SchedulerValueType.new("Task")
    Descriptor = SchedulerValueType.new("BorrowedInt32", local_only: true)
    ReadBuffer = SchedulerValueType.new("<read buffer>", 0, local_only: true) # Task metadata and pool storage only.
    # Only the borrow-specific lowering can construct this type. Keeping it
    # out of @types prevents general aggregate, union and message layouts.
    ByteSlice        = SchedulerValueType.new("Slice(UInt8)", 2, local_only: true)
    RecordPosition   = SchedulerValueType.new("RecordPosition", 2, local_only: true)
    FragmentPosition = SchedulerValueType.new("FragmentPosition", 5, local_only: true)
    CsvRow           = SchedulerValueType.new("<CSV row cursor>", 2, local_only: true)
    Unit             = SchedulerValueType.new("Unit", local_only: true)

    # Ordinals and payload positions must agree with ad_exact_result.
    ExactReadError = SchedulerValueType.new("ExactReadError", 3, variants: {
      "End"       => [] of SchedulerValueType,
      "Truncated" => [Int],
      "Failed"    => [Int, Int],
    })

    # Record errors carry the payload limit or physical partial progress.
    RecordError = SchedulerValueType.new("RecordError", 3, variants: {
      "TooLong" => [Int],
      "Failed"  => [Int, Int],
    })

    # The first two variants share the record reader's error layout.
    CsvError = SchedulerValueType.new("CsvError", 3, variants: {
      "TooLong"  => [Int],
      "Failed"   => [Int, Int],
      "Invalid"  => [Int],
      "Unclosed" => [Int],
    })

    # Failed(code, sent) follows the tag in ad_write_result.
    WriteError = SchedulerValueType.new("WriteError", 3, variants: {
      "Failed" => [Int, Int],
    })
    # Only a count travels in the outcome. The task retains the pointer.
    # This capability has no general message or aggregate layout.
    OwnedBytes      = SchedulerValueType.new("<owned bytes>", local_only: true, owns_buffer: true)
    AllocationError = SchedulerValueType.new("AllocationError", 2, variants: {
      "InvalidSize" => [Int],
      "OutOfMemory" => [Int],
    })
    ReadError = SchedulerValueType.new("ReadError", 2, variants: {
      "Failed" => [Int],
    })
    BufferError = SchedulerValueType.new("BufferError", 2, variants: {
      "TooSmall" => [Int],
    })
    ParseError = SchedulerValueType.new("ParseError", 2, variants: {
      "Invalid"   => [Int],
      "Overflow"  => [Int],
      "Underflow" => [Int],
    })
    BUILTIN_ERRORS = {ExactReadError, RecordError, CsvError, WriteError, ReadError, AllocationError, BufferError, ParseError}

    def int? : ::Bool
      self == Int
    end

    def bool? : ::Bool
      self == Bool
    end

    # A by-value record has named fields and no nested task or channel
    # handles. Among declared worker results only structs have this shape.
    def plain_record? : ::Bool
      !@indexed && !@fields.empty? && !@handles && !@local_only
    end

    def descriptor? : ::Bool
      self == Descriptor
    end

    def task? : ::Bool
      @name == "Task" || !@failure.nil? || !@success.nil?
    end

    def result_type : SchedulerValueType
      @success || Int
    end

    def unit? : ::Bool
      self == Unit
    end

    def channel? : ::Bool
      !@element.nil?
    end

    def to_s(io : IO) : Nil
      io << @name
    end
  end

  private class SchedulerProgram
    private alias Kind = SchedulerValueType

    # A numeric argument never enters the type table. The positions are
    # determined by stored declarations before any constructor is resolved.
    private alias TypeArgument = Kind | Int32
    private alias Bindings = Hash(String, TypeArgument)
    private record Declaration, node : SyntaxNode, parameters : Array(String), lengths : Set(String),
      fields : Hash(String, SyntaxNode), readers : Hash(String, Tuple(String, SyntaxNode))

    @types : Hash(String, Kind) = {
      "Int32" => Kind::Int, "Bool" => Kind::Bool, "Task" => Kind::Task, "Int64" => Kind.new("Int64", 2),
      "UInt8" => Kind.new("UInt8"), "UInt32" => Kind.new("UInt32"), "UInt64" => Kind.new("UInt64", 2),
      "Float32" => Kind.new("Float32"), "Float64" => Kind.new("Float64", 2),
      "String" => Kind.new("String"), "Char" => Kind.new("Char"), "Nil" => Kind.new("Nil"),
    }
    @aliases = {} of String => SyntaxNode
    @declarations = {} of String => Declaration
    @passive = {} of NodeRef => SyntaxTree
    @building = Set(String).new
    @tags = {} of Kind => Int32
    protected getter static_arrays = {} of Tuple(Kind, Int32) => Kind
    protected getter strings = {} of String => Int32

    def declaration?(tree : SyntaxTree, ref : NodeRef) : Bool
      @passive[ref]?.try(&.same?(tree)) == true
    end

    private def collect_declarations(nodes : Array(SyntaxNode)) : Nil
      nodes.each do |node|
        next unless self.class.type_declaration?(node)
        parts = children(node)
        name = simple_name(parts.shift)
        key = type_key(node, name)
        if @types.has_key?(name) || @declarations.has_key?(key) || @aliases.has_key?(key) ||
           name.in?("Union", "Channel", "BorrowedInt32", "Tuple", "StaticArray", "Unit", "Array", "Slice", "Pointer")
          reject(node, "duplicate or reserved scheduled type '#{name}'")
        end
        if node.kind.type_alias?
          reject(node, "expected a simple scheduled type alias") unless parts.size == 1
          @aliases[key] = parts.first
          @passive[node.ref] = @tree
          next
        end
        params = [] of String
        fields = {} of String => SyntaxNode
        readers = {} of String => Tuple(String, SyntaxNode)
        if node.kind.enum_def?
          reject(node, "scheduled enums require implicit ordinal tags") unless parts.size == 1 && parts.first.kind.enum_body?
          names = Set(String).new
          children(parts.first).each do |member|
            unless member.kind.enum_member? && names.add?(member.name.not_nil!) &&
                   (member.child_count == 0 || member.value == "payload")
              reject(member, "expected a distinct scheduled variant without an explicit tag")
            end
            field_names = Set(String).new
            children(member).each do |field|
              unless field.kind.enum_payload_field? && field.child_count == 1 && field_names.add?(field.name.not_nil!)
                reject(field, "expected distinct typed variant fields")
              end
            end
            @passive[member.ref] = @tree
          end
          reject(node, "empty scheduled enum") if names.empty?
        else
          if !node.is_struct || node.is_abstract
            unproven(node, "reference type '#{name}' has no by-value layout") if @no_alloc
            reject(node, "scheduled messages require a concrete value struct")
          end
          if parts.size == 2 && parts.first.kind.type_parameter_list?
            children(parts.shift).each do |param|
              parameter = param.name
              reject(param, "expected a distinct type parameter") unless param.kind.type_parameter? && param.child_count == 0 && parameter && !params.includes?(parameter)
              params << parameter
            end
          end
          reject(node, "expected a plain scheduled struct") unless parts.size == 1 && parts.first.kind.nominal_body?
          children(parts.first).each { |member| record_member(member, fields, readers) }
          reject(node, "scheduled structs require a typed field initializer") if fields.empty?
        end
        @declarations[key] = Declaration.new(node, params, Set(String).new, fields, readers)
      end
    end

    private def resolve_declarations : Nil
      bind_array_lengths
      # A previously declared type of the same name stays nominally distinct.
      Kind::BUILTIN_ERRORS.each do |error|
        name = error.name
        @types[name] = error unless @declarations.has_key?(name) || @aliases.has_key?(name)
      end
      validate_export_structs unless @type_bindings.empty?
      @aliases.each { |key, type| check_export_layout(key, resolve_alias(type, key)) }
      @declarations.each do |key, decl|
        nominal(decl.node, key, [] of TypeArgument) if decl.parameters.empty?
      end
    end

    private def record_member(member : SyntaxNode, fields : Hash(String, SyntaxNode),
                              readers : Hash(String, Tuple(String, SyntaxNode))) : Nil
      parts = children(member)
      if member.kind.call? && member.name == "getter" && member.call_form == CallForm::ImplicitArguments &&
         parts.size == 1 && parts.first.kind.type_declaration? && parts.first.child_count == 2
        field, type = children(parts.first)
        reject(member, "a getter must name a stored field") unless field.kind.var? && (name = field.name) && !readers.has_key?(name)
        readers[name] = {name, type}
        @passive[member.ref] = @passive[parts.first.ref] = @tree
        return
      end
      unless member.kind.method_def? && parts.size == 2 && parts.first.kind.method_signature? &&
             parts.last.kind.method_body? && (name = member.name) && !member.visibility
        reject(member, "scheduled structs admit only an empty initializer and field getters")
      end
      params = children(parts.first)
      values = children(parts.last)
      if name == "initialize"
        unless fields.empty? && !params.empty? && values.empty?
          unproven(member, "an executable initializer can hide allocations") if @no_alloc
          reject(member, "a scheduled struct requires one empty field initializer")
        end
        params.each do |param|
          key = param.name
          unless param.kind.instance_variable_parameter? && param.child_count == 1 && key &&
                 !param.external_parameter_name && !fields.has_key?(key)
            reject(param, "expected a distinct typed instance field parameter")
          end
          fields[key] = children(param).first
        end
      elsif params.size == 1 && values.size == 1 && values.first.kind.instance_variable? &&
            !readers.has_key?(name) && (field = values.first.name)
        readers[name] = {field.lchop("@"), params.first}
      else
        reject(member, "a scheduled getter must read exactly one stored field")
      end
    end

    private def simple_name(node : SyntaxNode) : String
      reject(node, "expected an unqualified scheduled type") unless node.kind.path? && !node.path_is_absolute && node.child_count == 1
      children(node).first.name.not_nil!
    end

    private def resolve_type(node : SyntaxNode, vars = Bindings.new, depth = 0, *, allow_owner = false) : Kind
      reject(node, "scheduled type exceeds 32 levels") if depth >= 32
      reject(node, "too many distinct scheduled types") if @types.size >= 4096
      if node.kind.path?
        name = simple_name(node)
        if parameter = vars[name]?
          reject(node, "length parameter '#{name}' cannot be used as a type") if parameter.is_a?(Int32)
          return parameter
        end
        name = type_key(node, name)
        if kind = @types[name]?
          return kind
        end
        return resolve_alias(node, name) if @aliases.has_key?(name)
        return nominal(node, name, [] of TypeArgument)
      end
      if node.kind.tuple_type? || node.kind.union_type? || node.kind.nilable_type?
        args = children(node).map { |part| resolve_type(part, vars, depth + 1) }
        return tuple_type(node, args) if node.kind.tuple_type?
        args << @types["Nil"] if node.kind.nilable_type?
        return union_type(node, args)
      end
      if node.kind.static_array_type?
        element, size = children(node)
        return fixed_array(size, resolve_type(element, vars, depth + 1), array_length(size, vars))
      end
      unless (node.kind.generic_type? || node.kind.generic_application?) && node.child_count >= 2
        reject(node, "expected a finite scheduled value type")
      end
      parts = children(node)
      name = simple_name(parts.shift)
      if vars.has_key?(name)
        reject(node, "a scheduled parameter cannot be a type constructor")
      end
      if name == "StaticArray"
        reject(node, "StaticArray requires an element type and a length") unless parts.size == 2
        return fixed_array(parts.last, resolve_type(parts.first, vars, depth + 1), array_length(parts.last, vars))
      end
      unless name.in?("Tuple", "Task", "Channel")
        key = type_key(node, name)
        decl = @declarations[key]?
        if decl && parts.size != decl.parameters.size
          reject(node, "wrong number of type arguments for '#{name}'")
        end
        actuals = [] of TypeArgument
        parts.each_with_index do |part, i|
          if decl && decl.lengths.includes?(decl.parameters[i])
            actuals << array_length(part, vars)
          else
            reject(part, "expected a type argument, received a length") if part.kind.number_literal?
            # Only a fresh local constructor or an owned worker formal
            # can introduce a resource. Never register ByteBuffer in the
            # general type table or let an alias change copy semantics.
            actual = if allow_owner && decl && path?(part, "ByteBuffer") && builtin_byte_type?("ByteBuffer")
                       unproven(part, "an owned buffer requires an allocating invocation") if no_alloc?
                       Kind::OwnedBytes
                     else
                       resolve_type(part, vars, depth + 1, allow_owner: allow_owner)
                     end
            # A phantom parameter has no field from which to recover its
            # ownership. Check actuals in the caller before substitution.
            if @type_bindings[key]?.try(&.exported?)
              check_export_value(part, actual)
            end
            actuals << actual
          end
        end
        return nominal(node, key, actuals)
      end
      args = parts.map { |part| resolve_type(part, vars, depth + 1) }
      reject(node, "a task, channel or tuple cannot store an owned buffer") if args.any?(&.owns_buffer?)
      case name
      when "Tuple"
        tuple_type(node, args)
      when "Task"
        reject(node, "expected Task(E) with one failure type") unless args.size == 1
        task_type(node, args.first)
      else
        reject(node, "expected Channel(T) with one element type") unless args.size == 1
        key = application(node, name, args)
        @types[key] ||= Kind.new(key, element: args.first)
      end
    end

    private def application(node : SyntaxNode, name : String, args : Array(Kind) | Array(TypeArgument)) : String
      return name if args.empty?
      reject(node, "scheduled type expression is too large") if args.size > 64 || args.sum(&.to_s.bytesize) > 4096
      "#{name}(#{args.join(",")})"
    end

    private def words(node : SyntaxNode, fields : Array(Kind)) : Int32
      count = 0
      fields.each do |field|
        count += field.width
        reject(node, "a scheduled value exceeds 64 words") if count > 64
      end
      count
    end

    private def tuple_type(node : SyntaxNode, args : Array(Kind)) : Kind
      if args.empty? || args.any?(&.local_only?)
        reject(node, "a tuple needs copyable scheduled values")
      end
      key = application(node, "Tuple", args)
      @types[key] ||= Kind.new(key, words(node, args), fields: args, indexed: true)
    end

    private alias ParameterRef = Tuple(String, String)

    # Only a stored array extent can introduce a length. A field of type
    # Inner(T, N) relays the role of Inner's second parameter to N. Follow
    # those edges backwards once per parameter, independent of declaration
    # order. A recursive reference alone supplies no evidence.
    private def bind_array_lengths : Nil
      pending = [] of ParameterRef
      edges = Hash(ParameterRef, Array(ParameterRef)).new { |h, ref| h[ref] = [] of ParameterRef }
      @declarations.each do |key, decl|
        next if decl.parameters.empty?
        in_type_tree(key) { collect_array_lengths(key, decl, edges, pending) }
      end
      while ref = pending.pop?
        owner, name = ref
        next unless @declarations[owner].lengths.add?(name)
        if uses = edges[ref]?
          pending.concat(uses)
        end
      end
    end

    private def collect_array_lengths(key : String, decl : Declaration,
                                      edges : Hash(ParameterRef, Array(ParameterRef)), pending : Array(ParameterRef)) : Nil
      fields = decl.fields.values
      while node = fields.pop?
        parts = children(node)
        application = node.kind.generic_type? || node.kind.generic_application?
        if node.kind.static_array_type? || (application && parts.size == 3 && path?(parts.first, "StaticArray"))
          size = parts.pop
          if size.kind.path?
            name = simple_name(size)
            reject(size, "undeclared array length '#{name}'") unless decl.parameters.includes?(name)
            pending << {key, name}
          end
        elsif application && parts.size >= 2
          base = simple_name(parts.shift)
          unless decl.parameters.includes?(base)
            target = type_key(node, base)
            if (inner = @declarations[target]?) && inner.parameters.size == parts.size
              parts.each_with_index do |part, index|
                next unless part.kind.path?
                name = simple_name(part)
                next unless decl.parameters.includes?(name)
                edges[{target, inner.parameters[index]}] << {key, name}
              end
            end
          end
        end
        fields.concat(parts)
      end
    end

    private def array_length(node : SyntaxNode, vars : Bindings) : Int32
      if node.kind.path?
        name = simple_name(node)
        length = vars[name]?
        reject(node, "expected a constant length, received type '#{name}'") unless length.is_a?(Int32)
        return length
      end
      length = node.integer_literal.try(&.int32_value)
      reject(node, "a static message array requires 1..64 words and a positive Int32 length") unless length && length.in?(1..64)
      length
    end

    private def fixed_array(node : SyntaxNode, element : Kind, n : Int32) : Kind
      if known = @static_arrays[{element, n}]?
        return known
      end
      layout = SchedulerStaticArrayLayout.checked?(element, n)
      reject(node, "a static message array requires 1..64 words of copyable elements") unless layout
      reject(node, "scheduled type expression is too large") if element.name.bytesize > 4096
      key = "StaticArray(#{element},#{n})"
      reject(node, "conflicting static array identity") if @types.has_key?(key)
      kind = Kind.new(key, static_array: layout)
      @types[key] = kind
      @static_arrays[{element, n}] = kind
    end

    private def nominal(node : SyntaxNode, name : String, args : Array(TypeArgument)) : Kind
      decl = @declarations[name]?
      unless decl
        unproven(node, "'#{name}' lacks a proven by-value layout") if @no_alloc
        reject(node, "'#{name}' is not a copyable scheduled value type")
      end
      reject(node, "wrong number of type arguments for '#{name}'") unless args.size == decl.parameters.size
      key = application(node, name, args)
      if known = @types[key]?
        return known
      end
      reject(node, "recursive or excessively deep scheduled layout '#{name}'") if @building.size >= 32 || !@building.add?(key)
      kind = in_type_tree(name) { build_nominal(decl, key, args) }
      # Export authority belongs to the declaration, not its application
      # spelling. Never intern an unchecked layout, even through an alias.
      check_export_layout(name, kind)
      @building.delete(key)
      @types[key] = kind
    end

    # Check parameter use before substitution erases the distinction
    # between two equal actuals. Nested layouts check their own parameters.
    private def stores_parameter?(type : SyntaxNode, param : String) : Bool
      return path?(type, param) if type.kind.path?
      (type.kind.generic_type? || type.kind.generic_application?) && children(type)[1..].any? { |part| stores_parameter?(part, param) }
    end

    private def build_nominal(decl : Declaration, key : String, args : Array(TypeArgument)) : Kind
      node = decl.node
      vars = decl.parameters.zip(args).to_h
      if node.kind.enum_def?
        variants = {} of String => Array(Kind)
        width = 1
        children(children(decl.node).last).each do |member|
          payload = children(member).map { |field| resolve_type(children(field).first, vars) }
          variants[member.name.not_nil!] = payload
          width = Math.max(width, words(member, payload) + 1)
        end
        reject(node, "a scheduled variant exceeds 64 words including its tag") if width > 64
        kind = Kind.new(key, width, variants: variants)
      else
        fields = decl.fields.values.map { |type| resolve_type(type, vars) }
        owning = fields.any?(&.owns_buffer?)
        vars.each do |param, arg|
          next unless arg.is_a?(Kind) && arg.owns_buffer?
          unless owning && decl.fields.any? { |_, type| stores_parameter?(type, param) }
            reject(node, "an owning specialization must store each owning parameter")
          end
        end
        if owning
          reject(node, "an owning struct cannot also store task or channel handles") if fields.any?(&.handles?)
          if decl.readers.any? { |reader, _| reader.in?("move", "borrow", "release") }
            reject(node, "an owning struct reserves move, borrow and release")
          end
        end
        kind = Kind.new(key, words(node, fields), fields: fields, owns_buffer: owning)
        decl.readers.each do |reader, info|
          field, type = info
          index = decl.fields.keys.index(field)
          reject(type, "getter does not match its stored field") unless index && resolve_type(type, vars) == fields[index]
          if bindings = @signature_types[type.ref]?
            @reader_types[{kind, reader}] = bindings
          end
          kind.readers[reader] = index
        end
      end
      kind
    end

    private def variant_path(node : SyntaxNode) : Tuple(Kind, String)
      reject(node, "expected Enum::Variant") unless node.kind.path? && !node.path_is_absolute && node.child_count == 2
      owner, key = children(node).map(&.name.not_nil!)
      kind = @types[type_key(node, owner)]?
      reject(node, "unknown scheduled variant #{owner}::#{key}") unless kind && kind.variants.has_key?(key)
      {kind, key}
    end

    private def variant_value(node : SyntaxNode, path : SyntaxNode, args : Array(SyntaxNode)) : Value
      kind, key = variant_path(path)
      types = kind.variants[key]
      payload = arguments(node, types, args)
      tag = kind.variants.keys.index(key).not_nil!
      Value.new([tag.to_s] + payload + Array.new(kind.width - 1 - payload.size, "0"), kind)
    end

    private def arguments(node : SyntaxNode, types : Array(Kind), args : Array(SyntaxNode)) : Array(String)
      reject(node, "wrong number of scheduled value fields") unless types.size == args.size
      args.map_with_index { |arg, i| typed_value(arg, types[i]).words }.flatten
    end

    private def project_field(node : SyntaxNode, object : Value, index : Int32) : Value
      fields = object.kind.fields
      reject(node, "index outside scheduled value") unless index >= 0 && index < fields.size
      offset = if layout = object.kind.static_array
                 index * layout.stride_words
               else
                 fields.first(index).sum(&.width)
               end
      kind = fields[index]
      Value.new(object.words[offset, kind.width], kind)
    end

    private def frame_value(slot : Int32, kind : Kind) : Value
      Value.new(Array.new(kind.width) { |i| "t->v[#{slot + i}]" }, kind, kind.descriptor? ? slot : nil)
    end

    private def assign_value(slot : Int32, value : Value) : String
      return "t->v[#{slot}] = #{value.code};" if value.kind.width == 1
      "#{pack(value)}ad_copy(&t->v[#{slot}], buffer, #{value.kind.width});"
    end

    # Explicit stores snapshot overlapping source words without introducing
    # hidden memcpy calls for constant aggregate initializers.
    private def pack(value : Value) : String
      @storage.frame(value.words.size)
      value.words.map_with_index { |word, i| "buffer[#{i}] = #{word}; " }.join
    end

    private def transport(kind : Kind) : String
      @storage.frame(kind.width)
      # The sign of a nonzero transport tag marks a handle-bearing layout.
      # Keep the classifier inside the type identity checked on every path.
      tag = @tags[kind] ||= (kind.handles? ? -1 : 1) * (@tags.size + 1)
      "#{tag}, #{kind.width}"
    end
  end
end
