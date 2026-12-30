require "./scalar_failure_handler"
require "./scalar_match_plan"
require "./scalar_match_context"
require "./scalar_call_target"
require "./scalar_local_op_assignment_plan"
require "./scalar_stack_object_profile"
require "./scalar_contracts"
require "./scalar_scope"
require "./scalar_owned"
require "./scalar_descriptor"
require "./scalar_pending"
require "./hosted_frame_abi"

module AdamasV2
  enum ScalarExportKind
    Scalar
    BorrowedBytes
    HostedFrame
    BorrowedInt32

    def borrows_bytes? : Bool
      borrowed_bytes? || hosted_frame?
    end
  end

  enum ScalarValueType
    NoValue
    Int32
    Bool
    UInt64
    UInt32
    ByteOffset
    ByteCount
    BorrowedBytes
    FrameStatus
    FrameOutput
    Int32OrBool
    # The unread part of a view. It has no source spelling.
    ByteRemainder
    EnumValue
    BorrowedInt32

    def integer? : ::Bool
      int32? || u_int64?
    end

    def byte_unit? : ::Bool
      byte_offset? || byte_count?
    end

    def unsigned? : ::Bool
      u_int64? || u_int32? || byte_unit?
    end

    def ordered? : ::Bool
      int32? || unsigned?
    end

    def borrowed_byte_type? : ::Bool
      byte_view? || byte_unit? || u_int32?
    end

    def byte_view? : ::Bool
      borrowed_bytes? || byte_remainder?
    end

    def frame_type? : ::Bool
      frame_status? || frame_output?
    end

    def scoped_to?(export_kind : ScalarExportKind) : ::Bool
      return export_kind.borrowed_int32? if borrowed_int32?
      return export_kind.hosted_frame? if frame_type?
      return export_kind.borrows_bytes? if borrowed_byte_type?
      true
    end

    def call_scoped_handle? : ::Bool
      byte_view? || frame_output? || borrowed_int32?
    end

    def typed_failure_payload? : ::Bool
      int32? || bool?
    end
  end

  enum ScalarNodeKind
    Sequence
    Group
    Int32Literal
    Bool
    LocalRead
    StackObjectInit
    StackObjectRead
    Assign
    AddChecked
    SubtractChecked
    MultiplyChecked
    Positive
    NegateChecked
    BooleanNot
    Compare
    CompareChain
    And
    Or
    FunctionCall
    If
    Unless
    While
    LocalOpAssignChecked
    DiscardAssign
    SubtractWrapping
    InHalfOpenRange
    InInt32List
    NotInHalfOpenRange
    NotInInt32List
    UInt64Literal
    UInt32Literal
    ByteCountFromUInt64
    BorrowedBytesStart
    BorrowedBytesSize
    BorrowedBytesNull
    UInt32ToUInt64
    FrameStatusLiteral
    FrameStageOutput
    TryCall
    HandledCall
    FailureVariant
    TryReadU16BE
    TakeU16BE
    FailureReturn
    UnionWrap
    UnionIsInt32
    UnionIsBool
    EnumLiteral
    Match
    MatchCall
    StackMethodCall
    BorrowedInt32Load
    BorrowedInt32Store
    TakeFd
    ReadBytes
    AwaitBytes
    CloseFd
    DeferCall
    OwnCursor
    CursorBreak
    SuccessReturn

    def cleanup_capture?(type : ScalarValueType) : ::Bool
      (local_read? || integer_literal? || bool?) && (!type.call_scoped_handle? || type.borrowed_int32?)
    end

    def union_test? : ::Bool
      !union_test_type.nil?
    end

    def union_test_type : ScalarValueType?
      case self
      when .union_is_int32? then ScalarValueType::Int32
      when .union_is_bool?  then ScalarValueType::Bool
      end
    end

    def call? : ::Bool
      function_call? || stack_method_call? || try_call? || handled_call? || match_call?
    end

    def integer_literal? : ::Bool
      int32_literal? || u_int64_literal? || u_int32_literal?
    end

    def checked_binary_result(left : ScalarValueType, right : ScalarValueType) : ScalarValueType?
      return left if left == right && (left.int32? || (left.u_int64? && (add_checked? || subtract_checked?)))
      return ScalarValueType::ByteOffset if add_checked? && left.byte_offset? && right.byte_count?
      return ScalarValueType::ByteCount if subtract_checked? && left.byte_unit? && left == right
      nil
    end

    def descriptor? : ::Bool
      take_fd? || descriptor_read? || close_fd?
    end

    def descriptor_read? : ::Bool
      read_bytes? || await_bytes?
    end

    def export_call_result : ScalarValueType?
      case self
      when .byte_count_from_u_int64?, .borrowed_bytes_size? then ScalarValueType::ByteCount
      when .borrowed_bytes_start?                           then ScalarValueType::ByteOffset
      when .borrowed_bytes_null?                            then ScalarValueType::Bool
      when .try_read_u16_be?, .take_u16_be?                 then ScalarValueType::UInt32
      when .u_int32_to_u_int64?                             then ScalarValueType::UInt64
      when .borrowed_int32_load?, .take_fd?, .close_fd?     then ScalarValueType::Int32
      when .descriptor_read?                                then ScalarValueType::EnumValue
      when .frame_stage_output?, .borrowed_int32_store?     then ScalarValueType::NoValue
      end
    end

    def export_call_operands : Tuple(ScalarValueType) | Tuple(ScalarValueType, ScalarValueType) | Tuple(ScalarValueType, ScalarValueType, ScalarValueType)
      case self
      when .borrowed_int32_load?, .take_fd? then {ScalarValueType::BorrowedInt32}
      when .descriptor_read?, .close_fd?    then {ScalarValueType::Int32}
      when .borrowed_int32_store?           then {ScalarValueType::BorrowedInt32, ScalarValueType::Int32}
      when .byte_count_from_u_int64?        then {ScalarValueType::UInt64}
      when .try_read_u16_be?                then {ScalarValueType::BorrowedBytes, ScalarValueType::ByteOffset, ScalarValueType::Int32}
      when .take_u16_be?                    then {ScalarValueType::BorrowedBytes, ScalarValueType::Int32}
      when .u_int32_to_u_int64?             then {ScalarValueType::UInt32}
      when .frame_stage_output?             then {ScalarValueType::FrameOutput, ScalarValueType::UInt32, ScalarValueType::UInt32}
      else                                       {ScalarValueType::BorrowedBytes}
      end
    end

    # A remainder supports only its size and another take.
    def reads_byte_remainder? : ::Bool
      borrowed_bytes_size? || take_u16_be?
    end

    def export_operand?(index : ::Int32, type : ScalarValueType) : ::Bool
      return true if index == 0 && type.byte_remainder? && reads_byte_remainder?
      export_call_operands[index]? == type
    end

    def membership? : ::Bool
      in_half_open_range? || in_int32_list? || not_in_half_open_range? || not_in_int32_list?
    end

    def half_open_membership? : ::Bool
      in_half_open_range? || not_in_half_open_range?
    end

    def negated_membership? : ::Bool
      not_in_half_open_range? || not_in_int32_list?
    end
  end

  # An early return or typed failure does not contribute a value
  # to its continuation. A loop and a short-circuit RHS can both be skipped.
  private module ScalarFailureFlow
    def self.terminates?(kind : ScalarNodeKind, children : Array(NodeRef), plan : ScalarMatchPlan? = nil, &terminates : NodeRef -> Bool) : Bool
      case kind
      when .match?, .match_call?                              then plan.not_nil!.arm_refs(children).all? { |ref| yield ref }
      when .failure_return?, .success_return?, .cursor_break? then true
      when .sequence?                                         then children.any? { |child| yield child }
      when .group?                                            then yield children.first
      when .if?, .unless?                                     then children.size == 3 && yield(children[1]) && yield(children[2])
      else                                                         false
      end
    end

    def self.arm_type(
      then_type : ScalarValueType,
      else_type : ScalarValueType,
      then_exits : Bool,
      else_exits : Bool,
    ) : ScalarValueType?
      return else_type if then_exits
      return then_type if else_exits
      then_type if then_type == else_type && !then_type.no_value?
    end
  end

  enum CompareMiddlePolicy
    ReuseNumber
    ReadLocalAgain
    MaterializeOnce
  end

  enum NativeDiagnosticCode
    ParseFailure
    UnresolvedImplicitCall
    UnsupportedSyntax
    InvalidType
    BudgetExceeded
    InvalidScalarTree
    ToolchainMismatch
    TargetMismatch
    OutputExists
    BackendFailure
    NoAllocUnproven
    InvalidContract
    NoRaiseUnproven
  end

  class NativeDiagnostic
    getter code : NativeDiagnosticCode
    getter message : String
    getter range : SourceSpan | RawByteRange | Nil

    def initialize(@code : NativeDiagnosticCode, @message : String, @range : SourceSpan | RawByteRange | Nil = nil)
    end

    def self.unresolved_implicit_call(name : String, span : SourceSpan, *, suggest_parentheses : Bool) : NativeDiagnostic
      message = "unresolved implicit call #{name}"
      message += ". Write '#{name}()' for a scalar function call" if suggest_parentheses
      new(NativeDiagnosticCode::UnresolvedImplicitCall, message, span)
    end
  end

  # Immutable scalar IR payload. Children are copied on input and output.
  class ScalarNode
    getter ref : NodeRef
    getter kind : ScalarNodeKind
    getter span : SourceSpan
    getter value : Int32 | UInt64 | Nil
    getter local_slot : Int32?
    getter name : String?
    getter bool_value : Bool?
    getter call_target : ScalarCallTarget?
    getter call_result_type : ScalarValueType?
    getter function_name_span : SourceSpan?
    getter function_syntax_ref : NodeRef?
    getter local_op_assignment_operator : ScalarLocalOpAssignmentOperator?
    getter operator_span : SourceSpan?
    getter handler : ScalarFailureHandler?
    getter match_plan : ScalarMatchPlan?

    @comparison_operators : Array(String)
    @comparison_middle_policies : Array(CompareMiddlePolicy)

    @children : Array(NodeRef)

    def initialize(
      @ref : NodeRef,
      @kind : ScalarNodeKind,
      @span : SourceSpan,
      @value : Int32 | UInt64 | Nil,
      @local_slot : Int32?,
      @name : String?,
      children : Array(NodeRef),
      @bool_value : Bool? = nil,
      comparison_operators : Array(String)? = nil,
      comparison_middle_policies : Array(CompareMiddlePolicy)? = nil,
      function_ref : FunctionRef? = nil,
      @call_result_type : ScalarValueType? = nil,
      @function_name_span : SourceSpan? = nil,
      @function_syntax_ref : NodeRef? = nil,
      call_target : ScalarCallTarget? = nil,
      @local_op_assignment_operator : ScalarLocalOpAssignmentOperator? = nil,
      @operator_span : SourceSpan? = nil,
      @handler : ScalarFailureHandler? = nil,
      @match_plan : ScalarMatchPlan? = nil,
    )
      if function_ref && call_target
        raise ArgumentError.new("scalar call cannot carry two target lanes")
      end
      @call_target = call_target || (function_ref ? ScalarCallTarget.new(function_ref) : nil)
      @children = children.dup
      @comparison_operators = (comparison_operators || [] of String).map(&.dup)
      @comparison_middle_policies = (comparison_middle_policies || [] of CompareMiddlePolicy).dup
    end

    # Kept for function-slice callers while the IR transports a tagged target.
    def function_ref : FunctionRef?
      @call_target.try(&.function_ref)
    end

    def nominal_static_method_ref : NominalStaticMethodRef?
      @call_target.try(&.nominal_static_method_ref)
    end

    def children : Array(NodeRef)
      @children.dup
    end

    def child_count : Int32
      @children.size
    end

    def comparison_operators : Array(String)
      @comparison_operators.map(&.dup)
    end

    def comparison_middle_policies : Array(CompareMiddlePolicy)
      @comparison_middle_policies.dup
    end

    def comparison_metadata_empty? : Bool
      @comparison_operators.empty? && @comparison_middle_policies.empty?
    end
  end

  # A validated scalar tree belongs to one source revision and one freshly
  # issued arena. The compile API never accepts caller-supplied scalar trees.
  class ScalarTree
    getter revision : SourceRevision
    getter arena_id : ArenaId
    getter root : NodeRef
    getter local_count : Int32
    getter language_profile : SourceLanguageProfile
    getter export_kind : ScalarExportKind
    getter? allows_local_union : Bool
    getter failure_type : ScalarValueType?
    getter match_context : ScalarMatchContext?
    getter stack_object_profile : ScalarStackObjectProfile?
    getter contracts : ScalarContracts?
    getter? has_cleanup = false
    getter owned_cursor : ScalarOwnedPlan?
    getter descriptor : ScalarDescriptorPlan?

    # Validated private field storage for one invocation before LLVM
    # promotion. Ordinary locals and nested call frames are excluded.
    getter stack_object_bytes : Int32 = 0
    @stack_receivers = {} of NodeRef => ScalarStackObjectProfile::Shape

    def stack_receiver(ref : NodeRef) : ScalarStackObjectProfile::Shape
      @stack_receivers[ref]
    end

    @nodes : Array(ScalarNode)
    @local_types : Array(ScalarValueType)
    @local_names : Array(String)
    @node_types : Array(ScalarValueType)
    @terminating_nodes : Array(Bool)
    @discard_assignment_lexical_facts : RevisionLexicalFacts?
    @discard_assignment_source_layout : SyntaxSourceLayout?
    @membership_source_layout : SyntaxSourceLayout?
    @scalar_source_layout : SyntaxSourceLayout?

    def initialize(
      @revision : SourceRevision,
      @arena_id : ArenaId,
      @root : NodeRef,
      @local_count : Int32,
      nodes : Array(ScalarNode),
      local_types : Array(ScalarValueType)? = nil,
      local_names : Array(String)? = nil,
      *,
      @language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
      @export_kind : ScalarExportKind = ScalarExportKind::Scalar,
      @failure_type : ScalarValueType? = nil,
      @allows_local_union : Bool = false,
      @match_context : ScalarMatchContext? = nil,
      @stack_object_profile : ScalarStackObjectProfile? = nil,
      contract_source : ScalarContractSource? = nil,
    )
      @nodes = nodes.dup
      @local_types = local_types ? local_types.dup : Array(ScalarValueType).new(@local_count, ScalarValueType::Int32)
      @local_names = local_names ? local_names.map(&.dup) : [] of String
      @node_types = [] of ScalarValueType
      @terminating_nodes = [] of Bool
      @discard_assignment_lexical_facts = nil
      @discard_assignment_source_layout = nil
      @scalar_source_layout = nil
      validate!
      @contracts = ScalarContracts.new(contract_source, self) if contract_source
    end

    def nodes : Array(ScalarNode)
      @nodes.dup
    end

    def uses_local_union? : Bool
      @allows_local_union && @node_types.includes?(ScalarValueType::Int32OrBool)
    end

    def local_types : Array(ScalarValueType)
      @local_types.dup
    end

    def local_names : Array(String)
      @local_names.map(&.dup)
    end

    def result_type : ScalarValueType
      @node_types[@root.index.to_i32]
    end

    def value_type(ref : NodeRef) : ScalarValueType
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @node_types[ref.index.to_i32]
    end

    def terminates?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @language_profile.experimental_adamas? ? @terminating_nodes[ref.index.to_i32] : false
    end

    def resolve(ref : NodeRef) : ScalarNode
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32]
    end

    def validate! : Nil
      @node_types.clear
      @terminating_nodes.clear
      if @allows_local_union && (!@language_profile.experimental_adamas? || !@export_kind.scalar? || @failure_type)
        raise ArgumentError.new("private scalar unions require the Adamas scalar C library scope")
      end
      if !@allows_local_union && @local_types.any?(&.int32_or_bool?)
        raise ArgumentError.new("union locals require the private scalar union scope")
      end
      if (failure_type = @failure_type) &&
         (!@language_profile.experimental_adamas? || !(failure_type.typed_failure_payload? ||
         (failure_type.enum_value? && @match_context.try(&.candidate).try(&.failure_type) == failure_type)))
        raise ArgumentError.new("typed failure requires a supported Adamas scalar error type")
      end
      raise ArgumentError.new("scalar tree requires valid UTF-8 source") unless @revision.valid_utf8?
      raise ArgumentError.new("scalar local count cannot be negative") if @local_count < 0
      raise ArgumentError.new("scalar local type count must match local count") unless @local_types.size == @local_count
      unless @local_names.empty? || @local_names.size == @local_count
        raise ArgumentError.new("scalar local name count must match local count")
      end
      unless @local_names.all? { |name| !name.empty? && name != "_" } && @local_names.uniq.size == @local_names.size
        raise ArgumentError.new("scalar local names must be nonempty, non-discard, and unique")
      end
      if @local_types.any? { |type| type.no_value? }
        raise ArgumentError.new("scalar locals must have a value type")
      end
      if !@language_profile.experimental_adamas? && @local_types.any?(&.u_int64?)
        raise ArgumentError.new("UInt64 scalar locals require the ExperimentalAdamas source profile")
      end
      if (@export_kind.borrows_bytes? || @export_kind.borrowed_int32?) && !@language_profile.experimental_adamas?
        raise ArgumentError.new("borrowed and frame export scopes require the ExperimentalAdamas source profile")
      end
      unless @local_types.all? { |type| type.scoped_to?(@export_kind) || (type.u_int32? && !@stack_object_profile.nil?) }
        raise ArgumentError.new("scalar locals must be available in the root export scope")
      end
      raise ArgumentError.new("scalar tree node count exceeds supported indexing") if @nodes.size > Int32::MAX
      @arena_id.validate_for!(@revision)
      @root.validate_for!(@arena_id, @nodes.size.to_i64)
      raise ArgumentError.new("scalar tree root must be its final arena node") unless @root.index == @nodes.size.to_i64 - 1

      flow = @match_context.try { |context| ScalarMatchFlow.new(context) }
      if flow
        flow.validate_bindings!(@nodes, @local_names, @local_types, @revision)
      elsif @local_types.any?(&.enum_value?) || @local_names.any?(&.starts_with?("$match:"))
        raise ArgumentError.new("private match locals require a source context")
      end
      if profile = @stack_object_profile
        unless profile.class == ScalarStackObjectProfile && @language_profile.experimental_adamas? && profile.tree.revision.same?(@revision)
          raise ArgumentError.new("stack object profile belongs to another source")
        end
      end
      stack_bindings = {} of String => Tuple(ScalarStackObjectProfile::Shape, Int32)
      stack_bytes = 0
      source = @revision.bytes
      registration = nil
      adapter = nil
      @nodes.each_with_index do |node, index|
        adapter = node if node.kind.descriptor?
        if node.kind.defer_call? || node.kind.own_cursor?
          raise ArgumentError.new("only one function-scope cleanup is supported") if registration
          registration = node.ref
        end
        node.ref.validate_for!(@arena_id, @nodes.size.to_i64)
        node.span.validate_for!(@revision)
        raise ArgumentError.new("scalar node ref index must match its arena slot") unless node.ref.index == index.to_i64
        unless node.kind.compare_chain? || node.comparison_metadata_empty?
          raise ArgumentError.new("comparison metadata is only valid on CompareChain nodes")
        end
        unless (node.kind.match? || node.kind.match_call?) == !node.match_plan.nil? &&
               (flow || !(node.match_plan || node.kind.enum_literal? || node.call_result_type.try(&.enum_value?)))
          raise ArgumentError.new("match metadata requires a source-bound match node")
        end
        unless node.kind.handled_call? == !node.handler.nil?
          raise ArgumentError.new("only handled calls carry a failure handler")
        end
        unless node.kind.call? || (node.call_target.nil? && node.call_result_type.nil? && node.function_name_span.nil? && node.function_syntax_ref.nil?)
          raise ArgumentError.new("function-call metadata requires a scalar call node")
        end
        unless node.kind.local_op_assign_checked? || node.kind.subtract_wrapping? || (node.local_op_assignment_operator.nil? && node.operator_span.nil?)
          raise ArgumentError.new("operator metadata is only valid on LocalOpAssignChecked or SubtractWrapping nodes")
        end
        children = [] of ScalarNode
        node.children.each do |child|
          child.validate_for!(@arena_id, index.to_i64)
          child_node = @nodes[child.index.to_i32]
          if child_node.kind.failure_variant? && !(node.kind.failure_return? || (node.kind.try_read_u16_be? && children.size == 2) ||
             (node.kind.take_u16_be? && children.size == 1))
            raise ArgumentError.new("an error variant cannot be used as an ordinary value")
          end
          if type_for(child_node).byte_remainder? && !node.kind.reads_byte_remainder?
            raise ArgumentError.new("a byte remainder supports only size and take_u16_be")
          end
          unless child_node.span.start_byte >= node.span.start_byte && child_node.span.end_byte <= node.span.end_byte
            raise ArgumentError.new("scalar child span must be contained in its parent")
          end
          if previous = children.last?
            if child_node.span.start_byte < previous.span.end_byte
              raise ArgumentError.new("scalar child spans must be ordered and non-overlapping")
            end
          end
          children << child_node
        end
        validate_shape!(source, node, children)
        if node.kind.stack_method_call?
          profile = @stack_object_profile || raise ArgumentError.new("stack call has no source profile")
          syntax = profile.source_node(SyntaxNodeKind::Call, node.span)
          receiver = profile.method_receiver(syntax)
          binding = receiver && stack_bindings[receiver]?
          source_args = syntax.children.skip(1)
          unless binding && node.local_slot == binding[1] && syntax.ref == node.function_syntax_ref &&
                 syntax.name == node.name && node.function_ref && source_args.size == children.size &&
                 children.each_with_index.all? { |child, i| original = profile.tree.resolve(source_args[i]).span
                 child.span.start_byte == original.start_byte && child.span.end_byte == original.end_byte }
            raise ArgumentError.new("stack method requires its original bound receiver and arguments")
          end
          @stack_receivers[node.ref] = binding[0]
        end
        if node.kind.stack_object_init? || node.kind.stack_object_read?
          profile = @stack_object_profile || raise ArgumentError.new("stack object requires its source profile")
          syntax = profile.source_node(node.kind.stack_object_init? ? SyntaxNodeKind::Assign : SyntaxNodeKind::Call, node.span)
          name = node.name.not_nil!
          slot = node.local_slot.not_nil!
          if node.kind.stack_object_init?
            shape = profile.assignment_constructor(syntax) || raise ArgumentError.new("stack initializer differs from its source")
            target = profile.tree.resolve(syntax.children.first)
            ctor = profile.tree.resolve(syntax.children.last)
            args = ctor.children.skip(1)
            unless profile.initializer?(syntax.ref) && target.kind.var? && target.name == name &&
                   !stack_bindings.has_key?(name) && !@local_names.includes?(name) &&
                   args.size == shape.fields.size && children.size == args.size &&
                   slot >= 0 && slot + args.size <= @local_count &&
                   children.each_with_index.all? { |child, i| type_for(child) == shape.field_type(i) && child.span.start_byte == profile.tree.resolve(args[i]).span.start_byte &&
                   child.span.end_byte == profile.tree.resolve(args[i]).span.end_byte } &&
                   shape.fields.each_with_index.all? { |field, i| @local_names[slot + i]? == ScalarStackObjectProfile.slot_name(name, field) && @local_types[slot + i] == shape.field_type(i) }
              raise ArgumentError.new("stack initializer slots differ from their exact source")
            end
            stack_bytes += shape.storage_bytes
            raise ArgumentError.new("stack object storage exceeds the per function budget") if stack_bytes > ScalarStackObjectProfile::MAX_BYTES
            stack_bindings[name] = {shape, slot}
          else
            binding = stack_bindings[name]?
            field = binding && binding[0].getter_field(syntax.name || "")
            unless profile.getter_receiver(syntax) == name &&
                   binding && field && slot == binding[1] + field
              raise ArgumentError.new("stack getter differs from its exact initialized field")
            end
          end
        end
        if plan = node.match_plan
          flow.not_nil!.validate_plan!(node, plan, children, @node_types)
        end
        if @language_profile.experimental_adamas?
          @terminating_nodes << ScalarFailureFlow.terminates?(node.kind, node.children, node.match_plan) { |child| terminates?(child) }
        end
        @node_types << inferred_type(node)
        flow.try(&.record(node, @node_types.last))
      end
      flow.try(&.validate_result!(resolve(@root)))

      parent_count = Array(Int32).new(@nodes.size, 0)
      @nodes.each do |node|
        node.children.each do |child|
          child_index = child.index.to_i32
          parent_count[child_index] += 1
          raise ArgumentError.new("scalar nodes cannot have multiple parents") if parent_count[child_index] > 1
        end
      end
      raise ArgumentError.new("scalar root cannot have a parent") unless parent_count[@root.index.to_i32] == 0
      @nodes.each_with_index do |_, index|
        next if index == @root.index

        raise ArgumentError.new("every non-root scalar node must have one parent") unless parent_count[index] == 1
      end

      reachable = Array(Bool).new(@nodes.size, false)
      pending = [@root.index.to_i32]
      until pending.empty?
        index = pending.pop
        next if reachable[index]

        reachable[index] = true
        @nodes[index].children.each { |child| pending << child.index.to_i32 }
      end
      raise ArgumentError.new("scalar tree contains unreachable nodes") unless reachable.all?
      raise ArgumentError.new("scalar tree root must be a Sequence") unless resolve(@root).kind.sequence?
      if registration && !resolve(@root).children.includes?(registration)
        raise ArgumentError.new("only one direct function-scope cleanup is supported")
      end
      @descriptor = adapter.try { |operation| ScalarDescriptorPlan.new(self, operation) }
      @has_cleanup = !registration.nil?
      @owned_cursor = if registration && (marker = resolve(registration)).kind.own_cursor?
                        ScalarOwnedPlan.new(self, marker)
                      end
      if !@owned_cursor && @nodes.any?(&.kind.cursor_break?)
        raise ArgumentError.new("cursor break requires a registered cursor")
      end
      flow.try(&.validate_scopes!(@nodes, @root))
      validate_byte_takes!
      @stack_object_bytes = stack_bytes
    end

    # A take gives the unread bytes one new name. Every borrowed view of a hosted
    # call names the whole C input, so the first take ends all of them. Such a take
    # is a statement of the function body, so source order is run order. A take that
    # stores the rest under the name it reads can also be a statement of a loop.
    private def validate_byte_takes! : Nil
      remainder_count = @local_types.count(&.byte_remainder?)
      statements = resolve(@root).children.map { |ref| resolve(ref) }
      takes = byte_take_statements(statements)
      loop_takes = @nodes.select(&.kind.while?).flat_map do |node|
        body = resolve(node.children.last)
        byte_take_statements(body.kind.sequence? ? body.children.map { |ref| resolve(ref) } : [body])
      end
      unless takes.size + loop_takes.size == @nodes.count(&.kind.take_u16_be?)
        raise ArgumentError.new("take_u16_be must be a statement of the function body or of a loop body")
      end
      loop_takes.each do |statement, take|
        raise ArgumentError.new("a take in a loop must keep its name") unless rebinds_remainder?(take)
        unless byte_take_targets_match?(statement, take)
          raise ArgumentError.new("take_u16_be must name its value and remainder in the source")
        end
      end
      raise ArgumentError.new("a byte remainder requires its take") if takes.empty? && remainder_count > 0
      return if takes.empty?

      if takes.last[0].ref == statements.last.ref
        raise ArgumentError.new("take_u16_be cannot be the result of a function")
      end

      input_ended = nil.as(Int64?)
      ended = {} of Int32 => Int64
      started = {} of Int32 => Int64
      takes.each do |statement, take|
        unless byte_take_targets_match?(statement, take)
          raise ArgumentError.new("take_u16_be must name its value and remainder in the source")
        end
        next if rebinds_remainder?(take)

        receiver = resolve(take.children.first)
        position = receiver.span.start_byte
        first = if type_for(receiver).borrowed_bytes?
                  input_ended ||= position
                else
                  ended.put_if_absent(receiver.local_slot.not_nil!, position)
                end
        raise ArgumentError.new("a view can be taken only once") unless first == position
        if slot = take.local_slot
          unless started.put_if_absent(slot, take.span.end_byte) == take.span.end_byte
            raise ArgumentError.new("a byte remainder requires one take")
          end
        end
      end
      raise ArgumentError.new("a byte remainder requires its take") unless started.size == remainder_count
      @nodes.each do |node|
        next unless node.kind.local_read?
        slot = node.local_slot.not_nil!
        last = type_for(node).borrowed_bytes? ? input_ended : ended[slot]?
        if last && node.span.start_byte > last
          raise ArgumentError.new("a view cannot be read after its take")
        end
        if (first = started[slot]?) && node.span.start_byte < first
          raise ArgumentError.new("a byte remainder cannot be read before its take")
        end
      end
    end

    private def byte_take_statements(statements : Array(ScalarNode)) : Array(Tuple(ScalarNode, ScalarNode))
      statements.compact_map do |statement|
        next unless statement.kind.assign? || statement.kind.discard_assign?
        value = resolve(statement.children.first)
        {statement, value} if value.kind.take_u16_be?
      end
    end

    private def rebinds_remainder?(take : ScalarNode) : Bool
      take.local_slot == resolve(take.children.first).local_slot
    end

    private def byte_take_targets_match?(statement : ScalarNode, take : ScalarNode) : Bool
      layout = scalar_source_layout
      cursor = statement.span.start_byte
      finish = take.span.start_byte
      {statement.name || "_", ",", take.name || "_", "="}.each do |spelling|
        cursor = layout.skip_complete_syntax_trivia(cursor, finish) || return false
        return false unless cursor + spelling.bytesize <= finish && bytes_equal?(@revision.bytes, cursor, cursor + spelling.bytesize, spelling)
        cursor += spelling.bytesize
      end
      layout.skip_complete_syntax_trivia(cursor, finish) == finish
    end

    private def validate_shape!(source : Bytes, node : ScalarNode, children : Array(ScalarNode)) : Nil
      case node.kind
      when .sequence?
        unless no_payload?(node)
          raise ArgumentError.new("scalar Sequence nodes cannot carry a payload")
        end
        if children.empty?
          unless node.span.start_byte == 0 && node.span.end_byte == 0
            raise ArgumentError.new("empty scalar Sequence must use the zero-width origin span")
          end
        elsif node.span.start_byte != children.first.span.start_byte || node.span.end_byte != children.last.span.end_byte
          raise ArgumentError.new("scalar Sequence span must cover its first through last statement")
        end
      when .group?
        unless no_payload?(node) && children.size == 1
          raise ArgumentError.new("scalar Group nodes require one child and no payload")
        end
        unless node.span.start_byte < children.first.span.start_byte && node.span.end_byte > children.first.span.end_byte &&
               source[node.span.start_byte.to_i32] == '('.ord.to_u8 && source[(node.span.end_byte - 1).to_i32] == ')'.ord.to_u8
          raise ArgumentError.new("scalar Group span must match parenthesis delimiters")
        end
      when .union_wrap?
        unless @allows_local_union && no_payload?(node) && children.size == 1 &&
               (type_for(children.first).int32? || type_for(children.first).bool?) &&
               node.span.start_byte == children.first.span.start_byte
          raise ArgumentError.new("private union wrap requires one Int32 or Bool operand at the start of its span")
        end
      when .union_test?
        unless @allows_local_union && no_payload?(node) && children.size == 1 && type_for(children.first).int32_or_bool? &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte > children.first.span.end_byte
          raise ArgumentError.new("private union test requires one union receiver followed by its type test")
        end
      when .int32_literal?
        value = node.value
        unless value.is_a?(Int32) && node.bool_value.nil? && node.local_slot.nil? && node.name.nil? && children.empty?
          raise ArgumentError.new("Int32 literal requires one value and no children or other payload")
        end
        unless int32_literal_matches?(source, node.span, value)
          raise ArgumentError.new("Int32 literal spelling does not match its source span")
        end
      when .u_int64_literal?
        value = node.value
        unless @language_profile.experimental_adamas? && value.is_a?(UInt64) && node.bool_value.nil? &&
               node.local_slot.nil? && node.name.nil? && children.empty?
          raise ArgumentError.new("UInt64 literal requires the Adamas profile, one UInt64 value, and no other payload")
        end
        unless uint64_literal_matches?(source, node.span, value)
          raise ArgumentError.new("UInt64 literal spelling does not match its source span")
        end
      when .u_int32_literal?
        value = node.value
        unless (@export_kind.borrows_bytes? || (@language_profile.experimental_adamas? && @stack_object_profile)) && value.is_a?(UInt64) && value <= UInt32::MAX && node.bool_value.nil? &&
               node.local_slot.nil? && node.name.nil? && children.empty? && uint32_literal_matches?(source, node.span, value)
          raise ArgumentError.new("UInt32 literal requires an exact source spelling in a borrowed export or stack object profile")
        end
      when .failure_variant?
        unless @failure_type.try { |t| t.int32? || t.enum_value? } && node.value.is_a?(Int32) && node.bool_value.nil? &&
               node.local_slot.nil? && node.name.nil? && children.empty?
          raise ArgumentError.new("declared failure requires one private discriminator")
        end
      when .frame_status_literal?
        value = node.value
        unless @export_kind.hosted_frame? && value.is_a?(Int32) && HostedFrameStatus.from_value?(value) &&
               node.bool_value.nil? && node.local_slot.nil? && node.name.nil? && children.empty?
          raise ArgumentError.new("FrameStatus requires a closed status literal in a hosted frame export")
        end
      when .take_u16_be?
        slot = node.local_slot
        name = node.name
        receiver = children.first?
        unless @export_kind.borrows_bytes? && @failure_type && node.value.nil? && node.bool_value.nil? && children.size == 2 &&
               receiver && receiver.kind.local_read? && type_for(receiver).byte_view? && children.last.kind.failure_variant?
          raise ArgumentError.new("take_u16_be requires a named view and a declared error in its .adm export scope")
        end
        unless slot ? (name && slot >= 0 && slot < @local_count && @local_types[slot].byte_remainder? && @local_names[slot]? == name) : name.nil?
          raise ArgumentError.new("take_u16_be requires a matching remainder local")
        end
      when .byte_count_from_u_int64?, .borrowed_bytes_start?, .borrowed_bytes_size?, .borrowed_bytes_null?,
           .try_read_u16_be?, .u_int32_to_u_int64?, .frame_stage_output?, .borrowed_int32_load?, .borrowed_int32_store?, .descriptor?
        expected = node.kind.export_call_operands
        if node.kind.try_read_u16_be? && (!@failure_type || !children.last?.try(&.kind.failure_variant?))
          raise ArgumentError.new("a fallible read requires a declared failure operand")
        end
        unless (@export_kind.borrows_bytes? || @export_kind.borrowed_int32?) && expected.all?(&.scoped_to?(@export_kind)) &&
               no_payload?(node) && children.size == expected.size &&
               children.each_with_index.all? { |child, index| node.kind.export_operand?(index, type_for(child)) }
          raise ArgumentError.new("export intrinsic requires its exact operand types in its .adm export scope")
        end
      when .bool?
        value = node.bool_value
        unless node.value.nil? && node.local_slot.nil? && node.name.nil? && !value.nil? && children.empty?
          raise ArgumentError.new("Bool literal requires one Bool payload and no children or other payload")
        end
        unless bytes_equal?(source, node.span.start_byte, node.span.end_byte, value.to_s)
          raise ArgumentError.new("Bool literal spelling does not match its source span")
        end
      when .enum_literal?
        name = node.name
        unless node.value.is_a?(Int32) && name && node.local_slot.nil? && node.bool_value.nil? &&
               bytes_equal?(source, node.span.start_byte, node.span.start_byte + name.bytesize, name)
          raise ArgumentError.new("enum literal must retain its exact variant name")
        end
        @match_context.not_nil!.validate_literal!(node, children) { |child| type_for(child) }
      when .match?
        raise ArgumentError.new("match cannot carry a value payload") unless no_payload?(node)
      when .stack_object_init?, .stack_object_read?
        slot = node.local_slot
        unless node.value.nil? && node.bool_value.nil? && slot && slot >= 0 && slot < @local_count &&
               node.name && (node.kind.stack_object_init? ? !children.empty? : children.empty?)
          raise ArgumentError.new("stack object node requires a valid slot and name")
        end
      when .local_read?
        slot = node.local_slot
        name = node.name
        unless node.value.nil? && node.bool_value.nil? && slot && slot >= 0 && slot < @local_count && name && !name.empty? && name != "_" && children.empty?
          raise ArgumentError.new("LocalRead requires a valid slot and name, with no children/value")
        end
        unless bytes_equal?(source, node.span.start_byte, node.span.end_byte, name)
          raise ArgumentError.new("local name does not match its source span")
        end
        if !@local_names.empty? && @local_names[slot] != name && @local_names[slot] != ScalarMatchPlan.local_name(slot)
          raise ArgumentError.new("local name does not match its slot")
        end
      when .assign?
        slot = node.local_slot
        name = node.name
        unless node.value.nil? && node.bool_value.nil? && slot && slot >= 0 && slot < @local_count && name && !name.empty? && name != "_" &&
               children.size == 1 && !type_for(children.first).no_value? && !type_for(children.first).borrowed_int32? && type_for(children.first) == @local_types[slot]
          raise ArgumentError.new("Assign requires a valid slot/name and one exactly typed value child")
        end
        unless node.span.start_byte + name.bytesize <= children.first.span.start_byte
          raise ArgumentError.new("Assign target and value spans overlap")
        end
        unless bytes_equal?(source, node.span.start_byte, node.span.start_byte + name.bytesize, name) &&
               contains_byte?(source, node.span.start_byte + name.bytesize, children.first.span.start_byte, '='.ord.to_u8) &&
               node.span.end_byte == children.first.span.end_byte
          raise ArgumentError.new("Assign payload or source span does not match its target/value")
        end
        if !@local_names.empty? && @local_names[slot] != name
          raise ArgumentError.new("assignment name does not match its slot")
        end
      when .discard_assign?
        unless no_payload?(node) && children.size == 1 && !type_for(children.first).no_value? &&
               node.span.start_byte < children.first.span.start_byte && node.span.end_byte == children.first.span.end_byte
          raise ArgumentError.new("DiscardAssign requires one value child and no local or other payload")
        end
        unless children.first.kind.take_u16_be? || plain_discard_assignment_source?(node.span.start_byte, children.first.span.start_byte)
          raise ArgumentError.new("DiscardAssign source span must begin with `_` and contain the exact plain `=` token")
        end
      when .local_op_assign_checked?
        slot = node.local_slot
        name = node.name
        operator = node.local_op_assignment_operator
        operator_span = node.operator_span
        unless node.value.nil? && node.bool_value.nil? && slot && slot >= 0 && slot < @local_count && name && !name.empty? &&
               operator && operator_span && children.size == 2 && children.first.kind.local_read? &&
               children.all? { |child| type_for(child).int32? } && @local_types[slot].int32?
          raise ArgumentError.new("LocalOpAssignChecked requires a valid Int32 local, operator metadata, and two Int32 children")
        end

        old_value = children.first
        right_value = children.last
        unless old_value.local_slot == slot && old_value.name == name &&
               old_value.span.start_byte == node.span.start_byte &&
               old_value.span.end_byte == node.span.start_byte + name.bytesize &&
               node.span.end_byte == right_value.span.end_byte
          raise ArgumentError.new("LocalOpAssignChecked target read and expression span do not match its local payload")
        end
        if !@local_names.empty? && @local_names[slot] != name
          raise ArgumentError.new("LocalOpAssignChecked name does not match its slot")
        end
        unless bytes_equal?(source, old_value.span.start_byte, old_value.span.end_byte, name)
          raise ArgumentError.new("LocalOpAssignChecked target name does not match its source span")
        end

        operator_span.validate_for!(@revision)
        spelling = ScalarLocalOpAssignmentPlan.spelling(operator)
        unless operator_span.start_byte >= old_value.span.end_byte &&
               operator_span.end_byte <= right_value.span.start_byte &&
               bytes_equal?(source, operator_span.start_byte, operator_span.end_byte, spelling)
          raise ArgumentError.new("LocalOpAssignChecked operator span does not match its source token")
        end
      when .add_checked?, .subtract_checked?, .multiply_checked?
        unless no_payload?(node) && children.size == 2 &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte
          raise ArgumentError.new("checked arithmetic node requires two ordered operands and no payload")
        end
        type = type_for(children.first)
        unless node.kind.checked_binary_result(type, type_for(children.last))
          raise ArgumentError.new("checked arithmetic node has unsupported operand types")
        end
        operator = case node.kind
                   when .add_checked?      then "+"
                   when .subtract_checked? then "-"
                   else                         "*"
                   end
        left_end = children.first.span.end_byte
        right_start = children.last.span.start_byte
        valid_operator = if type.u_int64? || type.byte_unit?
                           exact_scalar_operator_gap?(left_end, right_start, operator)
                         else
                           contains_byte?(source, left_end, right_start, operator.byte_at(0))
                         end
        unless valid_operator
          raise ArgumentError.new("checked arithmetic operator is absent from the operand source gap")
        end
      when .subtract_wrapping?
        operator_span = node.operator_span || raise ArgumentError.new("wrapping subtraction has no operator source span")
        unless wrapping_subtract_no_payload?(node) && children.size == 2 && children.all? { |child| type_for(child).int32? } &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte
          raise ArgumentError.new("wrapping subtraction requires two ordered Int32 children and an exact operator span")
        end
        facts = @discard_assignment_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true)
        operator_span.validate_for!(@revision)
        unless wrapping_subtract_source_corridor_matches?(facts, node, children.first, children.last, operator_span)
          raise ArgumentError.new("wrapping subtraction must authenticate its exact operator and complete operand corridor")
        end
      when .positive?, .negate_checked?
        unless no_payload?(node) && children.size == 1 && type_for(children.first).int32? &&
               node.span.start_byte < children.first.span.start_byte && node.span.end_byte == children.first.span.end_byte
          raise ArgumentError.new("unary arithmetic node requires one ordered Int32 child and no payload")
        end
        operator = node.kind.positive? ? '+'.ord.to_u8 : '-'.ord.to_u8
        unless source[node.span.start_byte.to_i32] == operator
          raise ArgumentError.new("unary arithmetic operator does not match its source span")
        end
      when .boolean_not?
        operand = children.first?
        layout = scalar_source_layout
        unless @language_profile.experimental_adamas? && no_payload?(node) && children.size == 1 && operand &&
               type_for(operand).bool? && node.span.start_byte < operand.span.start_byte &&
               node.span.end_byte == operand.span.end_byte && layout.valid_prefix_not_token?(node.span.start_byte) &&
               @revision.byte_at(node.span.start_byte) == '!'.ord.to_u8 &&
               layout.skip_complete_syntax_trivia(node.span.start_byte + 1, operand.span.start_byte) == operand.span.start_byte
          raise ArgumentError.new("BooleanNot requires one source-owned prefix ! token and one Bool operand")
        end
      when .membership?
        validate_membership!(node, children)
      when .and?, .or?
        validate_logical!(node, children)
      when .compare?
        name = node.name
        unless node.value.nil? && node.bool_value.nil? && node.local_slot.nil? && name && children.size == 2 &&
               node.comparison_metadata_empty? &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte
          raise ArgumentError.new("Compare requires an operator and two ordered operands")
        end
        left_type = type_for(children.first)
        right_type = type_for(children.last)
        valid = case name
                when "<", "<=", ">", ">="
                  left_type == right_type && left_type.ordered?
                when "==", "!="
                  left_type == right_type && (left_type.ordered? || left_type.bool?)
                else
                  false
                end
        raise ArgumentError.new("Compare operands or operator are outside the scalar type rules") unless valid
        unless comparison_operator_gap?(source, children.first.span.end_byte, children.last.span.start_byte, name, left_type)
          raise ArgumentError.new("comparison operator is absent from the operand source gap")
        end
      when .compare_chain?
        operators = node.comparison_operators
        policies = node.comparison_middle_policies
        unless node.value.nil? && node.bool_value.nil? && node.local_slot.nil? && node.name.nil? && children.size >= 3 &&
               operators.size == children.size - 1 && operators.size >= 2 && policies.size == children.size - 2 &&
               node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte
          raise ArgumentError.new("CompareChain requires ordered operands, matching operators and middle policies, and no scalar payload")
        end

        operators.each_with_index do |operator, index|
          unless operator.in?("<", "<=", ">", ">=", "==", "!=")
            raise ArgumentError.new("CompareChain contains an unsupported operator")
          end
          left_type = type_for(children[index])
          right_type = type_for(children[index + 1])
          valid = left_type == right_type && (left_type.ordered? || (left_type.bool? && operator.in?("==", "!=")))
          raise ArgumentError.new("CompareChain edge operands are outside the scalar type rules") unless valid
          unless comparison_operator_gap?(source, children[index].span.end_byte, children[index + 1].span.start_byte, operator, left_type)
            raise ArgumentError.new("CompareChain operator is absent from its operand source gap")
          end
        end

        policies.each_with_index do |policy, index|
          middle = children[index + 1]
          compatible = case policy
                       when .reuse_number?
                         middle.kind.integer_literal?
                       when .read_local_again?
                         middle.kind.local_read?
                       when .materialize_once?
                         !middle.kind.integer_literal? && !middle.kind.local_read? && !type_for(middle).no_value?
                       else
                         false
                       end
          raise ArgumentError.new("CompareChain middle policy does not match its lowered operand kind") unless compatible
        end
      when .call?
        target = node.call_target
        result_type = node.call_result_type
        name = node.name
        name_span = node.function_name_span
        syntax_ref = node.function_syntax_ref
        unless node.value.nil? && node.bool_value.nil? && (node.kind.stack_method_call? == !node.local_slot.nil?) && target && result_type && name && !name.empty? &&
               name_span && syntax_ref && call_value_type?(result_type) && !result_type.call_scoped_handle? &&
               children.first(children.size - (node.match_plan.try(&.tail_count) || 0)).all? { |child| call_value_type?(type_for(child)) } &&
               node.span.start_byte < node.span.end_byte
          raise ArgumentError.new("FunctionCall requires a name, owner reference, supported result hint, and value arguments")
        end
        name_span.validate_for!(@revision)
        target_ref = target.reference
        source_name_position_valid = if node.kind.match_call?
                                       @language_profile.experimental_adamas? && target_ref.is_a?(FunctionRef) &&
                                         scalar_source_layout.receiver_free_identifier_token_at?(node.span.start_byte, node.span.start_byte + 5, "match")
                                     elsif handler = node.handler
                                       keyword = handler.keyword
                                       @language_profile.experimental_adamas? && target_ref.is_a?(FunctionRef) &&
                                         name_span.start_byte > node.span.start_byte + keyword.bytesize &&
                                         scalar_source_layout.receiver_free_identifier_token_at?(node.span.start_byte, node.span.start_byte + keyword.bytesize, keyword)
                                     elsif node.kind.try_call?
                                       @failure_type && target_ref.is_a?(FunctionRef) &&
                                         ((name_span.start_byte >= node.span.start_byte + 3 &&
                                           scalar_source_layout.receiver_free_identifier_token_at?(node.span.start_byte, node.span.start_byte + 3, "try")) ||
                                           (@language_profile.experimental_adamas? && name_span.start_byte == node.span.start_byte &&
                                             node.span.end_byte < @revision.byte_size &&
                                             bytes_equal?(source, node.span.end_byte - 2, node.span.end_byte + 1, ")?.")))
                                     else
                                       case target_ref
                                       when FunctionRef
                                         node.kind.stack_method_call? ? name_span.start_byte > node.span.start_byte : name_span.start_byte == node.span.start_byte
                                       when NominalStaticMethodRef
                                         name_span.start_byte > node.span.start_byte
                                       end
                                     end
        unless source_name_position_valid && name_span.end_byte <= node.span.end_byte - 2 &&
               bytes_equal?(source, name_span.start_byte, name_span.end_byte, name)
          raise ArgumentError.new("FunctionCall name does not match its source span")
        end
        unless children.all? do |child|
                 child.span.start_byte >= name_span.end_byte && child.span.end_byte < node.span.end_byte
               end
          raise ArgumentError.new("FunctionCall arguments must be inside its source span")
        end
        if children.empty? && node.span.end_byte <= name_span.end_byte + 1
          raise ArgumentError.new("zero-argument FunctionCall span must include parentheses")
        end
      when .cursor_break?
        unless @language_profile.experimental_adamas? && @failure_type.try(&.enum_value?) && no_payload?(node) && children.empty? &&
               node.span.end_byte == node.span.start_byte + 5 &&
               scalar_source_layout.keyword_token_at?(node.span.start_byte, node.span.end_byte, "break")
          raise ArgumentError.new("an owned cursor loop accepts a bare break statement")
        end
      when .own_cursor?
        unless @language_profile.experimental_adamas? && no_payload?(node) && @failure_type.try(&.enum_value?) &&
               @match_context && children.size == 2 && children.all? { |call| call.kind.try_call? && call.function_ref }
          raise ArgumentError.new("own requires two fallible calls in a typed cursor owner")
        end
      when .defer_call?
        call = children.first?
        unless @language_profile.experimental_adamas? && no_payload?(node) && children.size == 1 && call &&
               call.kind.function_call? && call.function_ref &&
               scalar_source_layout.receiver_free_identifier_token_at?(node.span.start_byte, node.span.start_byte + 5, "defer") &&
               call.span.start_byte > node.span.start_byte + 5 && call.span.end_byte < node.span.end_byte &&
               call.children.all? { |ref| resolve(ref).kind.cleanup_capture?(type_for_ref(ref)) }
          raise ArgumentError.new("defer requires one concrete call with value captures")
        end
      when .success_return?
        operand = children.first?
        unless @language_profile.experimental_adamas? && no_payload?(node) && children.size == 1 && operand &&
               !type_for(operand).no_value? && !type_for(operand).call_scoped_handle? &&
               node.span.end_byte == operand.span.end_byte &&
               scalar_source_layout.keyword_token_at?(node.span.start_byte, node.span.start_byte + 6, "return") &&
               scalar_source_layout.skip_horizontal_only(node.span.start_byte + 6, operand.span.start_byte) == operand.span.start_byte
          raise ArgumentError.new("return requires one same-line result value")
        end
      when .failure_return?
        validate_failure_return!(node, children)
      when .if?, .unless?
        validate_conditional!(source, node, children)
      when .while?
        unless no_payload?(node) && children.size == 2
          raise ArgumentError.new("While requires condition and body, with no payload")
        end
        condition_type = type_for(children[0])
        unless condition_type.int32? || condition_type.bool?
          raise ArgumentError.new("While requires a Bool/Int32 condition")
        end
        unless bytes_equal?(source, node.span.start_byte, node.span.start_byte + 5, "while") &&
               bytes_equal?(source, node.span.end_byte - 3, node.span.end_byte, "end")
          raise ArgumentError.new("While source span must include its condition and matching end")
        end
      end
    end

    private def validate_failure_return!(node : ScalarNode, children : Array(ScalarNode)) : Nil
      operand = children.first?
      unless @failure_type && no_payload?(node) && children.size == 1 && operand &&
             type_for(operand) == @failure_type && node.span.end_byte == operand.span.end_byte
        raise ArgumentError.new("FailureReturn requires one value matching the declared error type")
      end
      start = node.span.start_byte
      value_start = operand.span.start_byte
      layout = scalar_source_layout
      arrow = layout.skip_horizontal_only(start + 4, value_start)
      unless arrow && arrow + 2 <= value_start &&
             layout.receiver_free_identifier_token_at?(start, start + 4, "fail") &&
             layout.operator_token_at?(arrow, arrow + 2, "=>") &&
             layout.skip_horizontal_only(arrow + 2, value_start) == value_start
        raise ArgumentError.new("FailureReturn requires the exact 'fail =>' source tokens")
      end
    end

    private def validate_conditional!(source : Bytes, node : ScalarNode, children : Array(ScalarNode)) : Nil
      unless no_payload?(node) && children.size.in?(2, 3)
        raise ArgumentError.new("scalar conditional requires a condition and its source arms")
      end
      condition, then_arm = children
      condition_type = type_for(condition)
      unless condition_type.bool? || (node.kind.if? && condition_type.int32?)
        raise ArgumentError.new("scalar conditional has an unsupported condition type")
      end
      keyword = node.kind.if? ? "if" : "unless"
      ending = node.span.end_byte - 3
      prefix_valid = if node.kind.if?
                       bytes_equal?(source, node.span.start_byte, node.span.start_byte + 2, keyword) &&
                         bytes_equal?(source, ending, node.span.end_byte, "end")
                     else
                       layout = scalar_source_layout
                       @language_profile.experimental_adamas? &&
                         layout.keyword_token_at?(node.span.start_byte, node.span.start_byte + keyword.bytesize, keyword) &&
                         layout.keyword_token_at?(ending, node.span.end_byte, "end")
                     end
      unless prefix_valid
        raise ArgumentError.new("scalar conditional span must include its prefix and matching end")
      end
      if else_arm = children[2]?
        unless ScalarFailureFlow.arm_type(type_for(then_arm), type_for(else_arm), terminates?(then_arm.ref), terminates?(else_arm.ref)) &&
               contains_keyword?(source, then_arm.span.end_byte, else_arm.span.start_byte, "else")
          raise ArgumentError.new("scalar conditional requires compatible arms and an exact else")
        end
      elsif !terminates?(then_arm.ref) ||
            scalar_source_layout.skip_complete_control_separators(then_arm.span.end_byte, ending) != ending
        raise ArgumentError.new("a scalar conditional without else requires a terminating arm")
      end
    end

    private def validate_membership!(node : ScalarNode, children : Array(ScalarNode)) : Nil
      half_open = node.kind.half_open_membership?
      negated = node.kind.negated_membership?
      valid_arity = half_open ? children.size == 3 : children.size >= 2
      unless no_payload?(node) && valid_arity && type_for(children.first).int32? &&
             node.span.start_byte == children.first.span.start_byte && children.skip(1).all?(&.kind.int32_literal?)
        raise ArgumentError.new("scalar membership requires one Int32 operand and literal Int32 bounds or entries")
      end

      layout = @membership_source_layout ||= SyntaxSourceLayout.new(@revision)
      unless MembershipSyntax.constant_spans_match?(layout, node.span, children.first.span, children.skip(1).map(&.span), half_open, negated)
        raise ArgumentError.new("scalar membership operands do not match the authored range or list")
      end
    end

    private def validate_logical!(node : ScalarNode, children : Array(ScalarNode)) : Nil
      unless @language_profile.experimental_adamas?
        raise ArgumentError.new("scalar logical operators require the ExperimentalAdamas source profile")
      end
      unless no_payload?(node) && children.size == 2 &&
             children.all? { |child| type_for(child).bool? } &&
             node.span.start_byte == children.first.span.start_byte &&
             node.span.end_byte == children.last.span.end_byte
        raise ArgumentError.new("scalar logical operators require two ordered Bool operands and no payload")
      end

      layout = scalar_source_layout
      left_end = children.first.span.end_byte
      right_start = children.last.span.start_byte
      operator = node.kind.and? ? "&&" : "||"
      word = node.kind.and? ? "and" : "or"
      operator_start = layout.skip_horizontal_only(left_end, right_start)
      unless operator_start
        raise ArgumentError.new("scalar logical operator has no authenticated source corridor")
      end

      if layout.span_matches_at?(operator_start, operator)
        operator_end = operator_start + operator.bytesize.to_i64
        unless layout.operator_token_at?(operator_start, operator_end, operator) &&
               layout.skip_complete_syntax_trivia(operator_end, right_start) == right_start
          raise ArgumentError.new("scalar logical operator does not match its exact source token")
        end
      elsif layout.logical_word_start(word, left_end, right_start) != operator_start
        raise ArgumentError.new("scalar logical operator does not match its exact source token")
      end
    end

    private def inferred_type(node : ScalarNode) : ScalarValueType
      return ScalarValueType::NoValue if terminates?(node.ref)

      if type = node.kind.export_call_result
        return type
      end

      case node.kind
      when .sequence?
        node.children.empty? ? ScalarValueType::NoValue : type_for_ref(node.children.last)
      when .group?
        type_for_ref(node.children.first)
      when .int32_literal?, .failure_variant?, .multiply_checked?, .subtract_wrapping?, .positive?, .negate_checked?
        ScalarValueType::Int32
      when .u_int64_literal?
        ScalarValueType::UInt64
      when .u_int32_literal?
        ScalarValueType::UInt32
      when .frame_status_literal?
        ScalarValueType::FrameStatus
      when .add_checked?, .subtract_checked?
        left, right = node.children
        node.kind.checked_binary_result(type_for_ref(left), type_for_ref(right)).not_nil!
      when .local_op_assign_checked?
        ScalarValueType::Int32
      when .union_wrap?
        ScalarValueType::Int32OrBool
      when .bool?, .boolean_not?, .compare?, .compare_chain?, .membership?, .and?, .or?, .union_test?
        ScalarValueType::Bool
      when .stack_object_init?
        ScalarValueType::NoValue
      when .stack_object_read?
        @local_types[node.local_slot.not_nil!]
      when .local_read?
        @local_types[node.local_slot.not_nil!]
      when .assign?
        type_for_ref(node.children.first)
      when .discard_assign?
        type_for_ref(node.children.first)
      when .if?, .unless?
        children = node.children
        return ScalarValueType::NoValue unless else_arm = children[2]?
        then_arm = children[1]
        ScalarFailureFlow.arm_type(type_for_ref(then_arm), type_for_ref(else_arm), terminates?(then_arm), terminates?(else_arm)).not_nil!
      when .while?, .failure_return?, .success_return?, .defer_call?, .own_cursor?, .cursor_break?
        ScalarValueType::NoValue
      when .enum_literal?
        ScalarValueType::EnumValue
      when .match?, .match_call?
        node.match_plan.not_nil!.result_type(node.children) { |ref| terminates?(ref) ? nil : type_for_ref(ref) }
      when .call?
        node.call_result_type || raise ArgumentError.new("FunctionCall has no result type hint")
      else
        raise ArgumentError.new("unknown scalar node kind")
      end
    end

    private def type_for(node : ScalarNode) : ScalarValueType
      @node_types[node.ref.index.to_i32]
    end

    private def type_for_ref(ref : NodeRef) : ScalarValueType
      @node_types[ref.index.to_i32]
    end

    private def call_value_type?(type : ScalarValueType) : Bool
      !type.no_value? && !type.int32_or_bool? && (!type.u_int64? || @language_profile.experimental_adamas?) && (type.scoped_to?(@export_kind) || (type.u_int32? && @stack_object_profile.try(&.mixed?) == true))
    end

    private def no_payload?(node : ScalarNode) : Bool
      node.value.nil? && node.bool_value.nil? && node.local_slot.nil? && node.name.nil? &&
        node.comparison_metadata_empty? && node.call_target.nil? && node.call_result_type.nil? &&
        node.function_name_span.nil? && node.function_syntax_ref.nil? &&
        node.local_op_assignment_operator.nil? && node.operator_span.nil?
    end

    private def wrapping_subtract_no_payload?(node : ScalarNode) : Bool
      node.value.nil? && node.bool_value.nil? && node.local_slot.nil? && node.name.nil? &&
        node.comparison_metadata_empty? && node.call_target.nil? && node.call_result_type.nil? &&
        node.function_name_span.nil? && node.function_syntax_ref.nil? &&
        node.local_op_assignment_operator.nil? && !node.operator_span.nil?
    end

    private def wrapping_subtract_source_corridor_matches?(
      facts : RevisionLexicalFacts,
      node : ScalarNode,
      left : ScalarNode,
      right : ScalarNode,
      operator_span : SourceSpan,
    ) : Bool
      return false unless facts.complete
      return false unless operator_span.start_byte >= left.span.end_byte && operator_span.end_byte <= right.span.start_byte

      scope : RevisionLexicalScope? = nil
      facts.scopes.each do |candidate|
        next unless candidate.start_byte <= node.span.start_byte && node.span.end_byte <= candidate.end_byte
        if current = scope
          scope = candidate if candidate.end_byte - candidate.start_byte < current.end_byte - current.start_byte
        else
          scope = candidate
        end
      end
      selected_scope = scope
      return false unless selected_scope

      gap_start = left.span.end_byte
      gap_end = right.span.start_byte
      return false if selected_scope.atoms.any? { |atom| atom.start_byte < gap_end && atom.finish_byte > gap_start }

      operator_seen = false
      selected_scope.tokens.each do |token|
        next if token.end_byte <= gap_start || token.start_byte >= gap_end
        return false if operator_seen || token.line_before || token.start_byte != operator_span.start_byte ||
                        token.end_byte != operator_span.end_byte || token.text != "&-"
        operator_seen = true
      end
      operator_seen
    end

    private def bytes_equal?(source : Bytes, start_byte : Int64, end_byte : Int64, expected : String) : Bool
      return false if start_byte < 0 || end_byte < start_byte || end_byte > source.size
      return false unless end_byte - start_byte == expected.bytesize

      expected.each_byte.with_index do |byte, index|
        return false unless source[(start_byte + index).to_i32] == byte
      end
      true
    end

    private def int32_literal_matches?(source : Bytes, span : SourceSpan, expected : Int32) : Bool
      start_byte = span.start_byte
      end_byte = span.end_byte
      return false if start_byte < 0 || end_byte <= start_byte || end_byte > source.size

      spelling = String.new(source[start_byte.to_i32...end_byte.to_i32])
      return false unless SyntaxSourceLayout.new(@revision).bare_decimal_span_matches?(span, spelling)

      decimal = DecimalBareInt64Literal.inspect(spelling)
      if decimal.status.valid? && decimal.value
        value = decimal.value.not_nil!
        return value.in?(Int32::MIN.to_i64..Int32::MAX.to_i64) && value == expected.to_i64
      end

      typed = BaseAwareIntegerLiteral.inspect(spelling)
      return false unless typed.status.valid? && typed.kind.try(&.in?(IntegerLiteralKind::DecimalInt32, IntegerLiteralKind::HexInt32))

      value = typed.value
      value.is_a?(Int64) && value.in?(Int32::MIN.to_i64..Int32::MAX.to_i64) && value == expected.to_i64
    end

    private def uint64_literal_matches?(source : Bytes, span : SourceSpan, expected : UInt64) : Bool
      return false unless span.end_byte > span.start_byte

      spelling = String.new(source[span.start_byte.to_i32...span.end_byte.to_i32])
      return false unless scalar_source_layout.bare_decimal_span_matches?(span, spelling)
      return true if DecimalUInt64Literal.decode(spelling) == expected

      decoded = BaseAwareIntegerLiteral.inspect(spelling)
      decoded.status.valid? && decoded.kind == IntegerLiteralKind::HexUInt64 && decoded.value == expected
    end

    private def uint32_literal_matches?(source : Bytes, span : SourceSpan, expected : UInt64) : Bool
      return false unless span.end_byte > span.start_byte

      spelling = String.new(source[span.start_byte.to_i32...span.end_byte.to_i32])
      decoded = BaseAwareIntegerLiteral.inspect(spelling)
      decoded.status.valid? && decoded.kind.in?(IntegerLiteralKind::DecimalUInt32, IntegerLiteralKind::HexUInt32) &&
        decoded.value == expected && scalar_source_layout.span_matches?(span, spelling)
    end

    private def scalar_source_layout : SyntaxSourceLayout
      # The prefix in "match !flag" is valid only after a contextual
      # opener in this revision. Use the same syntax facts as the parser.
      @scalar_source_layout ||= SyntaxSourceLayout.new(@revision, @match_context.try(&.domains.tree.nodes), language_profile: @language_profile)
    end

    private def exact_scalar_operator_gap?(left_end : Int64, right_start : Int64, operator : String) : Bool
      layout = scalar_source_layout
      start = layout.skip_complete_syntax_trivia(left_end, right_start)
      return false unless start

      finish = start + operator.bytesize
      finish <= right_start && layout.operator_token_at?(start, finish, operator) &&
        layout.skip_complete_syntax_trivia(finish, right_start) == right_start
    end

    private def comparison_operator_gap?(source : Bytes, left_end : Int64, right_start : Int64, operator : String, type : ScalarValueType) : Bool
      if type.unsigned?
        exact_scalar_operator_gap?(left_end, right_start, operator)
      else
        contains_spelling?(source, left_end, right_start, operator)
      end
    end

    private def contains_byte?(source : Bytes, start_byte : Int64, end_byte : Int64, expected : UInt8) : Bool
      index = start_byte
      while index < end_byte
        return true if source[index.to_i32] == expected

        index += 1_i64
      end
      false
    end

    private def plain_discard_assignment_source?(start_byte : Int64, value_start_byte : Int64) : Bool
      return false if start_byte < 0 || value_start_byte <= start_byte + 1 || value_start_byte > @revision.byte_size

      facts = @discard_assignment_lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true)
      return false unless facts.code_token_at(start_byte, start_byte + 1).try(&.text) == "_"

      layout = @discard_assignment_source_layout ||= SyntaxSourceLayout.new(@revision)
      operator_start = layout.skip_syntax_trivia(start_byte + 1, value_start_byte)
      return false unless operator_start && operator_start < value_start_byte
      return false unless facts.code_token_at(operator_start, operator_start + 1).try(&.text) == "="

      layout.skip_syntax_trivia(operator_start + 1, value_start_byte) == value_start_byte
    end

    private def contains_spelling?(source : Bytes, start_byte : Int64, end_byte : Int64, expected : String) : Bool
      return false if start_byte < 0 || end_byte < start_byte || end_byte > source.size
      return false if end_byte - start_byte < expected.bytesize

      last = end_byte - expected.bytesize
      index = start_byte
      while index <= last
        matched = true
        expected.each_byte.with_index do |byte, offset|
          unless source[(index + offset).to_i32] == byte
            matched = false
            break
          end
        end
        return true if matched

        index += 1_i64
      end
      false
    end

    private def contains_keyword?(source : Bytes, start_byte : Int64, end_byte : Int64, keyword : String) : Bool
      return false if start_byte < 0 || end_byte < start_byte || end_byte > source.size

      index = start_byte
      last = end_byte - keyword.bytesize
      while index <= last
        if bytes_equal?(source, index, index + keyword.bytesize, keyword)
          left_boundary = index == start_byte || !identifier_byte?(source[(index - 1).to_i32])
          right_index = index + keyword.bytesize
          right_boundary = right_index == end_byte || !identifier_byte?(source[right_index.to_i32])
          return true if left_boundary && right_boundary
        end
        index += 1_i64
      end
      false
    end

    private def identifier_byte?(byte : UInt8) : Bool
      byte == '_'.ord.to_u8 || (byte >= 'a'.ord.to_u8 && byte <= 'z'.ord.to_u8) ||
        (byte >= 'A'.ord.to_u8 && byte <= 'Z'.ord.to_u8) || (byte >= '0'.ord.to_u8 && byte <= '9'.ord.to_u8)
    end
  end
end
