require "json"

module CandidateSourceClosureTree
  struct SerializedMember
    getter bytes : Bytes
    getter parse_status : String
    getter projection_status : String

    def initialize(@bytes : Bytes, @parse_status : String, @projection_status : String)
    end
  end

  class ArtifactCapExceeded < Exception
  end

  class ProjectionRejected < Exception
  end

  private class CappedJSONIO < IO
    getter size : Int32

    @memory : IO::Memory

    def initialize(@cap : Int32)
      @memory = IO::Memory.new
      @size = 0
    end

    def read(slice : Bytes) : Int32
      @memory.read(slice)
    end

    def write(slice : Bytes) : Nil
      next_size = @size.to_i64 + slice.size.to_i64
      raise ArtifactCapExceeded.new("member artifact exceeds #{@cap} bytes") if next_size > @cap
      @memory.write(slice)
      @size = next_size.to_i32
      nil
    end

    def flush : Nil
      @memory.flush
    end

    def tty? : Bool
      false
    end

    def pos : Int64
      @memory.pos
    end

    def pos=(value : Int64) : Int64
      @memory.pos = value
    end

    def seek(offset : Int64, whence : IO::Seek = IO::Seek::Set) : Nil
      @memory.seek(offset, whence)
      nil
    end

    def bytes : Bytes
      @memory.to_slice.dup
    end
  end

  private struct TreeView
    getter nodes : Array(AdamasV2::SyntaxNode)
    getter child_slots : Array(Array(Int32))
    getter start_bytes : Array(Int64)
    getter end_bytes : Array(Int64)
    getter root_slot : Int32

    def initialize(@nodes : Array(AdamasV2::SyntaxNode), @child_slots : Array(Array(Int32)),
                   @start_bytes : Array(Int64), @end_bytes : Array(Int64), @root_slot : Int32)
    end
  end

  class MemberSerializer
    # These are wire domains, not reflections of the currently compiled
    # parser enum. In particular, v4 must remain closed after the live parser
    # grows new kinds.
    V4_SYNTAX_NODE_KINDS = %w(
      Nop Expressions ExpressionsParen NumberLiteral Var Call CallWithBlock Block Assign OpAssign
      ClassVariable BoolLiteral If While FunctionDef FunctionSignature Parameter TypeName FunctionBody
      StringLiteral Require Path PathSegment TypeParameterList TypeParameter NominalBody EnumBody EnumMember
      ModuleDef ClassDef EnumDef VisibilityModifier InstanceVariable ReadInstanceVar TypeDeclaration
      TypedLocalDeclaration MethodDef MethodSignature MethodParameter InstanceVariableParameter MethodBody
      Unless Or Return MethodSelfReceiver SelfType And Ternary NilableType NilLiteral ParameterDefault
      NilPredicate NilableCast ShorthandBlock ImplicitBlockReceiver GenericType Case WhenArm WhenHeader
      WhenBody ElseArm UnionType GroupedType Not HashLiteral ArrayLiteral IsAPredicate CharLiteral
      MethodKeywordSeparator ProcLiteral ProcLiteralArrow ProcLiteralParameter ProcLiteralBody Break Next
    )
    V5_SYNTAX_NODE_KINDS    = V4_SYNTAX_NODE_KINDS + ["NamedArgument", "TypeAlias"]
    FROZEN_V4_V5_CALL_FORMS = %w(
      Operator Implicit ParenthesizedDirect ImplicitArguments NominalProperty Receiver
      ReceiverParenthesized ReceiverParenthesizedShorthand IndexRead IndexReadSafe IndexWrite
    )
    COMMAND_SHORTHAND_GUARD_MESSAGE               = "command-call shorthand transport is guard-only in the V4/V5 wire profile"
    COMMAND_NAMED_ARGUMENT_GUARD_MESSAGE          = "command-call named-argument transport is guard-only in the frozen V4/V5 wire profiles"
    NAMED_ATTACHED_BLOCK_GUARD_MESSAGE            = "attached-block named-call transport is guard-only in the frozen V4/V5 wire profiles"
    BEGIN_RESCUE_SUCCESSOR_SCHEMA_SHA256          = "a8c5077e75af68fad3f20561711025d40e8b12b1c2e4092fa816ad7c01b02fdb".as(String?)
    BEGIN_RESCUE_GUARD_MESSAGE                    = "Begin/Rescue transport is guard-only in this V5 wire profile"
    BEGIN_RESCUE_SYNTAX_NODE_KINDS                = %w(BeginRescue RescueArm RescueTypeList)
    EXCLUSIVE_INDEX_RANGE_SUCCESSOR_SCHEMA_SHA256 = "a8c5077e75af68fad3f20561711025d40e8b12b1c2e4092fa816ad7c01b02fdb".as(String?)
    EXCLUSIVE_INDEX_RANGE_GUARD_MESSAGE           = "RangeLiteral transport is guard-only in this V5 wire profile"
    EXCLUSIVE_INDEX_RANGE_SYNTAX_NODE_KINDS       = %w(RangeLiteral)
    TUPLE_LITERAL_SUCCESSOR_SCHEMA_SHA256         = "1c65fd0292f09014f6f25e6591e3b725800b0bb1dd4cd495ab0ffa8620140578".as(String?)
    TUPLE_LITERAL_GUARD_MESSAGE                   = "TupleLiteral transport requires the exact tuple-full-ast-v1 successor map"
    TUPLE_LITERAL_SYNTAX_NODE_KINDS               = %w(TupleLiteral)
    NUMERIC_GENERIC_ARGUMENT_GUARD_MESSAGE        = "numeric GenericType arguments are guard-only in the frozen V4/V5 wire profiles"
    ENUM_MEMBER_INITIALIZER_GUARD_MESSAGE         = "EnumMember initializer transport is outside the frozen V4/V5 wire profiles"

    def initialize(@capture : CaptureIdentity, @member : Member, @revision : AdamasV2::SourceRevision)
    end

    def serialize(result : AdamasV2::ParseResult) : SerializedMember
      raise ProjectionRejected.new("parser result is bound to another source revision") unless result.revision.same?(@revision)
      raise ProjectionRejected.new("candidate source-closure wire requires the Crystal source profile") unless result.language_profile.crystal?
      if result.status.complete?
        tree = result.tree || raise ProjectionRejected.new("Complete parse omitted its syntax tree")
        raise ProjectionRejected.new("Complete parse unexpectedly retained an issue") if result.issue
        preflight_begin_rescue_identity!(tree)
        preflight_exclusive_index_range_identity!(tree)
        preflight_tuple_literal_identity!(tree)
        serialize_complete(result, tree)
      else
        raise ProjectionRejected.new("non-Complete parse omitted its issue") unless result.issue
        raise ProjectionRejected.new("non-Complete parse exposed a syntax tree") if result.tree
        serialize_parse_issue(result)
      end
    end

    # New family nodes are an epoch boundary, not an ordinary projection
    # failure. Keep this check outside serialize_complete's typed-Rejected
    # recovery path so CaptureRunner cannot publish a misleading artifact for
    # a producer built against the predecessor or an unknown schema identity.
    private def preflight_begin_rescue_identity!(tree : AdamasV2::SyntaxTree) : Nil
      has_begin_rescue = tree.nodes.any? { |node| BEGIN_RESCUE_SYNTAX_NODE_KINDS.includes?(node.kind.to_s) }
      if has_begin_rescue && !begin_rescue_successor_identity?
        raise ProjectionRejected.new(BEGIN_RESCUE_GUARD_MESSAGE)
      end
    end

    private def preflight_exclusive_index_range_identity!(tree : AdamasV2::SyntaxTree) : Nil
      has_range = tree.nodes.any? { |node| EXCLUSIVE_INDEX_RANGE_SYNTAX_NODE_KINDS.includes?(node.kind.to_s) }
      if has_range && !exclusive_index_range_successor_identity?
        raise ProjectionRejected.new(EXCLUSIVE_INDEX_RANGE_GUARD_MESSAGE)
      end
    end

    private def preflight_tuple_literal_identity!(tree : AdamasV2::SyntaxTree) : Nil
      has_tuple = tree.nodes.any? { |node| TUPLE_LITERAL_SYNTAX_NODE_KINDS.includes?(node.kind.to_s) }
      if has_tuple && !tuple_literal_successor_identity?
        raise ProjectionRejected.new(TUPLE_LITERAL_GUARD_MESSAGE)
      end
    end

    private def serialize_complete(result : AdamasV2::ParseResult, tree : AdamasV2::SyntaxTree) : SerializedMember
      begin
        validate_selected_version_kind_domain!(tree)
        view = validate_tree!(tree, result.revision)
        bytes = encode(result, view, "Complete", nil)
        SerializedMember.new(bytes, result.status.to_s, "Complete")
      rescue ex : ArtifactCapExceeded
        bytes = encode(result, nil, "BudgetExceeded", {"ArtifactByteLimit", "candidate syntax projection exceeded the per-member artifact cap"})
        SerializedMember.new(bytes, result.status.to_s, "BudgetExceeded")
      rescue ex : ProjectionRejected
        bytes = encode(result, nil, "Rejected", {"InvalidCandidateTree", ex.message || "candidate syntax tree failed ownership validation"})
        SerializedMember.new(bytes, result.status.to_s, "Rejected")
      rescue ex : ArgumentError | IndexError
        bytes = encode(result, nil, "Rejected", {"InvalidCandidateTree", ex.message || "candidate syntax tree failed ownership validation"})
        SerializedMember.new(bytes, result.status.to_s, "Rejected")
      end
    end

    # Check every node against the exact selected wire domain before TreeView
    # construction. The v4 set is deliberately frozen instead of being
    # derived from AdamasV2::SyntaxNodeKind, whose live enum is allowed to
    # grow for v5.
    private def validate_selected_version_kind_domain!(tree : AdamasV2::SyntaxTree) : Nil
      if tree.nodes.any? { |node| node.kind.enum_member? && !node.children.empty? }
        raise ProjectionRejected.new(ENUM_MEMBER_INITIALIZER_GUARD_MESSAGE)
      end

      if tree.nodes.any? { |node| node.block_parameters.any?(&.contains_tuple?) }
        raise ProjectionRejected.new("recursive block parameter metadata is outside frozen V4/V5 projection")
      end

      has_command_shorthand = tree.nodes.any? do |node|
        form = node.call_form
        node.kind.call? && form.try(&.in?(AdamasV2::CallForm::ImplicitArguments,
          AdamasV2::CallForm::ReceiverCommandArguments)) == true &&
          node.children.last?.try { |ref| tree.resolve(ref).kind.shorthand_block? } == true
      end
      if has_command_shorthand
        raise ProjectionRejected.new(COMMAND_SHORTHAND_GUARD_MESSAGE)
      end

      has_command_named_argument = tree.nodes.any? do |node|
        form = node.call_form
        node.kind.call? && form.try(&.in?(AdamasV2::CallForm::ImplicitArguments,
          AdamasV2::CallForm::ReceiverCommandArguments)) == true &&
          node.children.any? { |ref| tree.resolve(ref).kind.named_argument? }
      end
      if has_command_named_argument
        raise ProjectionRejected.new(COMMAND_NAMED_ARGUMENT_GUARD_MESSAGE)
      end

      has_named_attached_block_call = tree.nodes.any? do |node|
        next false unless node.kind.call_with_block? && node.children.size == 2
        call = tree.resolve(node.children.first)
        call.kind.call? && call.children.any? do |ref|
          tree.resolve(ref).kind.named_argument?
        end
      end
      if has_named_attached_block_call
        raise ProjectionRejected.new(NAMED_ATTACHED_BLOCK_GUARD_MESSAGE)
      end

      has_begin_rescue = tree.nodes.any? { |node| BEGIN_RESCUE_SYNTAX_NODE_KINDS.includes?(node.kind.to_s) }
      has_range = tree.nodes.any? { |node| EXCLUSIVE_INDEX_RANGE_SYNTAX_NODE_KINDS.includes?(node.kind.to_s) }
      has_tuple = tree.nodes.any? { |node| TUPLE_LITERAL_SYNTAX_NODE_KINDS.includes?(node.kind.to_s) }
      begin_rescue_authorized = begin_rescue_successor_identity?
      range_authorized = exclusive_index_range_successor_identity?
      tuple_authorized = tuple_literal_successor_identity?
      if has_begin_rescue && !begin_rescue_authorized
        raise ProjectionRejected.new(BEGIN_RESCUE_GUARD_MESSAGE)
      end
      if has_range && !range_authorized
        raise ProjectionRejected.new(EXCLUSIVE_INDEX_RANGE_GUARD_MESSAGE)
      end
      if has_tuple && !tuple_authorized
        raise ProjectionRejected.new(TUPLE_LITERAL_GUARD_MESSAGE)
      end
      has_numeric_generic_argument = tree.nodes.any? do |node|
        node.kind.generic_type? && node.children.size > 1 && node.children[1..].any? do |ref|
          tree.resolve(ref).kind.number_literal?
        end
      end
      if has_numeric_generic_argument
        raise ProjectionRejected.new(NUMERIC_GENERIC_ARGUMENT_GUARD_MESSAGE)
      end
      allowed_kinds = case @capture.schema_identity.candidate_schema_version
                      when 4
                        V4_SYNTAX_NODE_KINDS
                      when 5
                        kinds = V5_SYNTAX_NODE_KINDS
                        kinds += BEGIN_RESCUE_SYNTAX_NODE_KINDS if begin_rescue_authorized
                        kinds += EXCLUSIVE_INDEX_RANGE_SYNTAX_NODE_KINDS if range_authorized
                        kinds += TUPLE_LITERAL_SYNTAX_NODE_KINDS if tuple_authorized
                        kinds
                      else
                        raise ProjectionRejected.new("selected candidate schema has no frozen SyntaxNodeKind domain")
                      end
      if tree.nodes.any? do |node|
           if form = node.call_form
             !FROZEN_V4_V5_CALL_FORMS.includes?(form.to_s)
           else
             false
           end
         end
        raise ProjectionRejected.new("syntax tree contains a CallForm outside the selected candidate schema domain")
      end
      if tree.nodes.any? { |node| !allowed_kinds.includes?(node.kind.to_s) }
        raise ProjectionRejected.new("syntax tree contains a SyntaxNodeKind outside the selected candidate schema domain")
      end
    end

    private def begin_rescue_successor_identity? : Bool
      expected = BEGIN_RESCUE_SUCCESSOR_SCHEMA_SHA256
      exact_epoch = !expected.nil? &&
                    (@capture.schema_sha256 == expected || @capture.schema_sha256 == TUPLE_LITERAL_SUCCESSOR_SCHEMA_SHA256)
      exact_epoch &&
        @capture.schema_identity.candidate_schema_id == CandidateSchemaIdentity::V5_ID &&
        @capture.schema_identity.candidate_schema_version == 5
    end

    private def exclusive_index_range_successor_identity? : Bool
      expected = EXCLUSIVE_INDEX_RANGE_SUCCESSOR_SCHEMA_SHA256
      exact_epoch = !expected.nil? &&
                    (@capture.schema_sha256 == expected || @capture.schema_sha256 == TUPLE_LITERAL_SUCCESSOR_SCHEMA_SHA256)
      exact_epoch &&
        @capture.schema_identity.candidate_schema_id == CandidateSchemaIdentity::V5_ID &&
        @capture.schema_identity.candidate_schema_version == 5
    end

    private def tuple_literal_successor_identity? : Bool
      expected = TUPLE_LITERAL_SUCCESSOR_SCHEMA_SHA256
      !expected.nil? &&
        @capture.schema_identity.candidate_schema_id == CandidateSchemaIdentity::V5_ID &&
        @capture.schema_identity.candidate_schema_version == 5 &&
        @capture.schema_sha256 == expected
    end

    private def serialize_parse_issue(result : AdamasV2::ParseResult) : SerializedMember
      output = CappedJSONIO.new(MAX_ARTIFACT_BYTES_EACH)
      JSON.build(output) do |json|
        json.object do
          emit_header(json)
          emit_source_unit(json)
          json.field "parse" do
            json.object do
              json.field "status", result.status.to_s
              json.field "issue" do
                issue = result.issue || raise ProjectionRejected.new("non-Complete result lost its issue")
                emit_issue(json, issue, result.revision)
              end
            end
          end
          json.field "projection" do
            json.object do
              json.field "status", "NotAttempted"
              json.field "issue", nil
            end
          end
          json.field "tree", nil
        end
      end
      SerializedMember.new(output.bytes, result.status.to_s, "NotAttempted")
    end

    private def encode(
      result : AdamasV2::ParseResult,
      tree : TreeView?,
      projection_status : String,
      projection_issue : Tuple(String, String)?,
    ) : Bytes
      output = CappedJSONIO.new(MAX_ARTIFACT_BYTES_EACH)
      JSON.build(output) do |json|
        json.object do
          emit_header(json)
          emit_source_unit(json)
          json.field "parse" do
            json.object do
              json.field "status", result.status.to_s
              json.field "issue", nil
            end
          end
          json.field "projection" do
            json.object do
              json.field "status", projection_status
              json.field "issue" do
                if issue = projection_issue
                  json.object do
                    json.field "code", issue[0]
                    json.field "message", issue[1]
                  end
                else
                  json.null
                end
              end
            end
          end
          json.field "tree" do
            if tree_view = tree
              emit_tree(json, tree_view, result.revision)
            else
              json.null
            end
          end
        end
      end
      output.bytes
    end

    private def validate_tree!(tree : AdamasV2::SyntaxTree, revision : AdamasV2::SourceRevision) : TreeView
      unless tree.revision.same?(revision) && tree.revision.id == revision.id && tree.revision.unit == revision.unit
        raise ProjectionRejected.new("syntax tree does not retain the exact parse revision")
      end
      arena = tree.arena_id
      arena.validate_for!(revision)
      nodes = tree.nodes
      count = nodes.size
      raise ProjectionRejected.new("syntax tree node table exceeds the wire node bound") unless count.in?(1..MAX_NODES)
      raise ProjectionRejected.new("syntax tree allocation count changed") unless tree.node_count == count.to_i64
      root = tree.root
      unless root.owner.same?(arena) && root.index == count.to_i64 - 1
        raise ProjectionRejected.new("syntax tree root is foreign or not the final allocation")
      end
      root.validate_for!(arena, count.to_i64)

      # A Complete ParseResult normally carries a SyntaxTree that already
      # passed the frontend's source/shape/owner validators. Reconstruct only
      # the newly admitted family before emission so the producer boundary
      # independently rechecks that proof against this exact revision/arena.
      if nodes.any? { |node| BEGIN_RESCUE_SYNTAX_NODE_KINDS.includes?(node.kind.to_s) }
        AdamasV2::SyntaxTree.new(revision, arena, root, nodes)
      end

      child_slots = Array(Array(Int32)).new(count) { [] of Int32 }
      starts = Array(Int64).new(count, 0_i64)
      ends = Array(Int64).new(count, 0_i64)
      parent_counts = Array(Int32).new(count, 0)

      nodes.each_with_index do |node, slot|
        ref = node.ref
        unless ref.owner.same?(arena) && ref.index == slot.to_i64
          raise ProjectionRejected.new("syntax node ref does not authenticate its exact arena slot")
        end
        ref.validate_for!(arena, count.to_i64)
        node.span.validate_for!(revision)
        starts[slot] = node.span.start_byte
        ends[slot] = node.span.end_byte
        node.name_span.try(&.validate_for!(revision))
        node.end_span.try(&.validate_for!(revision))
        node.header_span.try(&.validate_for!(revision))
        node.block_parameters.each do |parameter|
          parameter.name_span.validate_for!(revision)
        end

        node.children.each do |child|
          unless child.owner.same?(arena)
            raise ProjectionRejected.new("syntax child ref belongs to a foreign arena")
          end
          child.validate_for!(arena, slot.to_i64)
          child_slot = child.index.to_i32
          child_node = nodes[child_slot]
          unless child_node.ref == child && child_node.ref.owner.same?(arena)
            raise ProjectionRejected.new("syntax child ref does not resolve to its exact allocation")
          end
          unless child_node.span.start_byte >= node.span.start_byte && child_node.span.end_byte <= node.span.end_byte
            raise ProjectionRejected.new("syntax child span escapes its parent")
          end
          parent_counts[child_slot] += 1
          raise ProjectionRejected.new("syntax node has multiple parents") if parent_counts[child_slot] > 1
          child_slots[slot] << child_slot
        end
      end

      root_slot = root.index.to_i32
      raise ProjectionRejected.new("syntax root has a parent") unless parent_counts[root_slot] == 0
      count.times do |slot|
        next if slot == root_slot
        raise ProjectionRejected.new("syntax tree contains an orphan allocation") unless parent_counts[slot] == 1
      end

      reached = Array(Bool).new(count, false)
      pending = [root_slot]
      until pending.empty?
        slot = pending.pop
        raise ProjectionRejected.new("syntax graph contains a repeated or cyclic path") if reached[slot]
        reached[slot] = true
        child_slots[slot].each { |child| pending << child }
      end
      raise ProjectionRejected.new("syntax tree has an unreachable allocation") unless reached.all?

      TreeView.new(nodes, child_slots, starts, ends, root_slot)
    end

    private def emit_header(json : JSON::Builder) : Nil
      json.field "schema", @capture.schema_identity.candidate_schema_id
      json.field "candidate", "AdamasV2"
      json.field "capture" do
        json.object do
          json.field "manifest_sha256", @capture.manifest_sha256
          json.field "closure_sha256", @capture.closure_sha256
          json.field "head", @capture.head
          json.field "pin" do
            json.object do
              json.field "version", @capture.pin_version
              json.field "commit", @capture.pin_commit
              json.field "tree", @capture.pin_tree
            end
          end
          json.field "schema_sha256", @capture.schema_sha256
          if @capture.schema_identity.versioned_envelope?
            json.field "candidate_schema_id", @capture.schema_identity.candidate_schema_id
            json.field "candidate_schema_version", @capture.schema_identity.candidate_schema_version
          end
        end
      end
      json.field "member" do
        json.object do
          json.field "order", @member.order
          json.field "path", @member.path
          json.field "bytes", @member.byte_count
          json.field "sha256", @member.sha256
        end
      end
    end

    private def emit_source_unit(json : JSON::Builder) : Nil
      json.field "source_unit" do
        json.object do
          json.field "workspace_id", "adamas-v2-source-closure"
          json.field "uri", "source-closure://#{@capture.manifest_sha256}/#{@member.path}"
          json.field "resolution_root_id", "closure:#{@capture.closure_sha256}"
        end
      end
    end

    private def emit_issue(json : JSON::Builder, issue : AdamasV2::ParseIssue, revision : AdamasV2::SourceRevision) : Nil
      json.object do
        json.field "code", issue.code.to_s
        json.field "message", issue.message
        json.field "range" do
          case range = issue.range
          when AdamasV2::SourceSpan
            range.validate_for!(revision)
            emit_range(json, range.start_byte, range.end_byte, "SourceSpan")
          when AdamasV2::RawByteRange
            range.validate_for!(revision)
            emit_range(json, range.start_byte, range.end_byte, "RawByteRange")
          end
        end
      end
    end

    private def emit_range(json : JSON::Builder, start_byte : Int64, end_byte : Int64, kind : String? = nil) : Nil
      json.object do
        if range_kind = kind
          json.field "type", range_kind
        end
        json.field "revision_ref", "r0"
        json.field "start_byte", start_byte
        json.field "end_byte", end_byte
      end
    end

    private def emit_tree(json : JSON::Builder, tree : TreeView, revision : AdamasV2::SourceRevision) : Nil
      json.object do
        json.field "revision_ref", "r0"
        json.field "arena_ref", "a0"
        json.field "root" do
          emit_ref(json, tree.root_slot)
        end
        json.field "allocated_node_count", tree.nodes.size
        json.field "nodes" do
          json.array do
            tree.nodes.each_with_index do |node, slot|
              emit_node(json, node, slot, tree.child_slots[slot], revision)
            end
          end
        end
      end
    end

    private def emit_node(json : JSON::Builder, node : AdamasV2::SyntaxNode, slot : Int32,
                          child_slots : Array(Int32), revision : AdamasV2::SourceRevision) : Nil
      json.object do
        json.field "ref" { emit_ref(json, slot) }
        json.field "kind", node.kind.to_s
        json.field "span" do
          node.span.validate_for!(revision)
          emit_range(json, node.span.start_byte, node.span.end_byte)
        end
        json.field "name" do
          if value = node.name
            json.string(value)
          else
            json.null
          end
        end
        json.field "value" do
          if value = node.value
            json.string(value)
          else
            json.null
          end
        end
        json.field "call_form" do
          if value = node.call_form
            json.string(value.to_s)
          else
            json.null
          end
        end
        json.field "name_span" do
          if span = node.name_span
            span.validate_for!(revision)
            emit_range(json, span.start_byte, span.end_byte)
          else
            json.null
          end
        end
        json.field "path_is_absolute", node.path_is_absolute
        json.field "is_struct", node.is_struct
        json.field "is_abstract", node.is_abstract
        json.field "visibility" do
          if value = node.visibility
            json.string(value.to_s)
          else
            json.null
          end
        end
        json.field "end_span" do
          if span = node.end_span
            span.validate_for!(revision)
            emit_range(json, span.start_byte, span.end_byte)
          else
            json.null
          end
        end
        json.field "integer_literal" do
          if literal = node.integer_literal
            json.object do
              json.field "kind", literal.kind.to_s
              json.field "raw_spelling", literal.raw_spelling
              json.field "value" do
                json.object do
                  case value = literal.value
                  when Int64
                    json.field "type", "Int64"
                    json.field "decimal", value.to_s
                  when UInt64
                    json.field "type", "UInt64"
                    json.field "decimal", value.to_s
                  end
                end
              end
            end
          else
            json.null
          end
        end
        json.field "header_span" do
          if span = node.header_span
            span.validate_for!(revision)
            emit_range(json, span.start_byte, span.end_byte)
          else
            json.null
          end
        end
        json.field "children" do
          json.array do
            child_slots.each { |child| emit_ref(json, child) }
          end
        end
        json.field "block_parameters" do
          json.array do
            node.block_parameters.each do |parameter|
              parameter.name_span.validate_for!(revision)
              json.object do
                json.field "name", parameter.name
                json.field "name_span" do
                  emit_range(json, parameter.name_span.start_byte, parameter.name_span.end_byte)
                end
              end
            end
          end
        end
      end
    end

    private def emit_ref(json : JSON::Builder, slot : Int32) : Nil
      json.object do
        json.field "arena_ref", "a0"
        json.field "slot", slot
      end
    end
  end
end
