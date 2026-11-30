require "./project_source_origin"
require "./scalar_ir"
require "./scalar_program"

module AdamasV2
  enum ProjectFunctionCandidateStatus
    SupportedScalarSignature
    UnsupportedSignature
  end

  # One parsed parameter declaration and its exact source-qualified syntax.
  # Child refs/spans survive even if the type is outside the scalar subset.
  class ProjectFunctionParameterFact
    getter syntax_ref : ProjectSourceRef
    getter span : SourceSpan
    getter name : String?
    getter name_span : SourceSpan?
    getter scalar_type : ScalarValueType?
    getter supported_shape : Bool

    @child_refs : Array(ProjectSourceRef)
    @child_spans : Array(SourceSpan)

    def initialize(
      @syntax_ref : ProjectSourceRef,
      @span : SourceSpan,
      @name : String?,
      @name_span : SourceSpan?,
      child_refs : Array(ProjectSourceRef),
      child_spans : Array(SourceSpan),
      @scalar_type : ScalarValueType?,
      @supported_shape : Bool,
    )
      @child_refs = child_refs.dup
      @child_spans = child_spans.dup
      raise ArgumentError.new("parameter syntax refs and spans must stay aligned") unless @child_refs.size == @child_spans.size
    end

    def child_refs : Array(ProjectSourceRef)
      @child_refs.dup
    end

    def child_spans : Array(SourceSpan)
      @child_spans.dup
    end

    def child_count : Int32
      @child_refs.size
    end

    def type_ref : ProjectSourceRef?
      @child_refs.size == 1 ? @child_refs.first : nil
    end

    def type_span : SourceSpan?
      @child_spans.size == 1 ? @child_spans.first : nil
    end
  end

  # Complete parsed signature evidence, independent of scalar support.
  class ProjectFunctionSignatureFact
    getter syntax_ref : ProjectSourceRef
    getter span : SourceSpan
    getter result_type_ref : ProjectSourceRef?
    getter result_type_span : SourceSpan?
    getter result_scalar_type : ScalarValueType?
    getter supported_shape : Bool

    @ordered_child_refs : Array(ProjectSourceRef)
    @ordered_child_spans : Array(SourceSpan)
    @parameters : Array(ProjectFunctionParameterFact)

    def initialize(
      @syntax_ref : ProjectSourceRef,
      @span : SourceSpan,
      ordered_child_refs : Array(ProjectSourceRef),
      ordered_child_spans : Array(SourceSpan),
      parameters : Array(ProjectFunctionParameterFact),
      @result_type_ref : ProjectSourceRef?,
      @result_type_span : SourceSpan?,
      @result_scalar_type : ScalarValueType?,
      @supported_shape : Bool,
    )
      @ordered_child_refs = ordered_child_refs.dup
      @ordered_child_spans = ordered_child_spans.dup
      @parameters = parameters.dup
      raise ArgumentError.new("signature syntax refs and spans must stay aligned") unless @ordered_child_refs.size == @ordered_child_spans.size
    end

    def ordered_child_refs : Array(ProjectSourceRef)
      @ordered_child_refs.dup
    end

    def ordered_child_spans : Array(SourceSpan)
      @ordered_child_spans.dup
    end

    def parameters : Array(ProjectFunctionParameterFact)
      @parameters.dup
    end

    def parameter_count : Int32
      @parameters.size
    end

    def ordered_child_count : Int32
      @ordered_child_refs.size
    end
  end

  class ProjectFunctionCandidate
    getter reference : FunctionRef
    getter name : String
    getter name_span : SourceSpan
    getter definition_span : SourceSpan
    getter definition_ref : ProjectSourceRef
    getter origin : ProjectSourceOrigin
    getter signature_fact : ProjectFunctionSignatureFact?
    getter status : ProjectFunctionCandidateStatus
    getter unsupported_reason : String?

    @parameter_types : Array(ScalarValueType)
    @result_type : ScalarValueType?
    @parameter_count : Int32

    def initialize(
      @reference : FunctionRef,
      @name : String,
      @name_span : SourceSpan,
      @definition_span : SourceSpan,
      @definition_ref : ProjectSourceRef,
      @origin : ProjectSourceOrigin,
      @signature_fact : ProjectFunctionSignatureFact?,
      @status : ProjectFunctionCandidateStatus,
      parameter_types : Array(ScalarValueType),
      @result_type : ScalarValueType?,
      @parameter_count : Int32,
      @unsupported_reason : String?,
    )
      @parameter_types = parameter_types.dup
    end

    def parameter_types : Array(ScalarValueType)
      @parameter_types.dup
    end

    def result_type : ScalarValueType?
      @result_type
    end

    def export_scope_error(export_kind : ScalarExportKind) : String?
      if @result_type.try { |type| !type.scoped_to?(export_kind) } ||
         @parameter_types.any? { |type| !type.scoped_to?(export_kind) }
        return "frame types require a root hosted frame C export" if @result_type.try(&.frame_type?) || @parameter_types.any?(&.frame_type?)
        return "borrowed byte types require a root BorrowedBytes C export"
      end
      if @result_type.try(&.call_scoped_handle?)
        "#{@result_type} cannot be returned from a helper"
      end
    end

    def parameter_count : Int32
      @parameter_count
    end

    def supported? : Bool
      @status.supported_scalar_signature?
    end
  end

  abstract class ProjectFunctionLookupResult
  end

  class ProjectFunctionUnknown < ProjectFunctionLookupResult
    getter name : String
    getter reason : String

    def initialize(@name : String, @reason : String)
    end
  end

  # This result is scoped only to the complete captured top-level free-function
  # inventory, never to all declarations Crystal may know about.
  class ProjectFunctionAbsentWithinCapturedTopLevelFreeFunctions < ProjectFunctionLookupResult
    getter name : String

    def initialize(@name : String)
    end
  end

  class ProjectFunctionUnique < ProjectFunctionLookupResult
    getter candidate : ProjectFunctionCandidate

    def initialize(@candidate : ProjectFunctionCandidate)
    end
  end

  class ProjectFunctionMultiple < ProjectFunctionLookupResult
    @candidates : Array(ProjectFunctionCandidate)

    def initialize(candidates : Array(ProjectFunctionCandidate))
      @candidates = candidates.dup
    end

    def candidates : Array(ProjectFunctionCandidate)
      @candidates.dup
    end
  end

  # Ordered declarations and signature facts over the bounded captured project
  # domain. This is not Crystal's global function namespace or precedence rule.
  class ProjectFunctionInventory
    getter owner : FunctionProgramOwner
    getter source_origins : ProjectSourceOrigins

    @candidates : Array(ProjectFunctionCandidate)
    @candidates_by_name : Hash(String, Array(ProjectFunctionCandidate))

    private def initialize(
      @owner : FunctionProgramOwner,
      @source_origins : ProjectSourceOrigins,
      candidates : Array(ProjectFunctionCandidate),
    )
      @candidates = candidates.dup
      @candidates_by_name = Hash(String, Array(ProjectFunctionCandidate)).new do |hash, name|
        hash[name] = [] of ProjectFunctionCandidate
      end
      @candidates.each { |candidate| @candidates_by_name[candidate.name] << candidate }
    end

    def self.build(origins : ProjectSourceOrigins) : ProjectFunctionInventory
      owner = FunctionProgramOwner.issue
      candidates = [] of ProjectFunctionCandidate
      origins.origins.each do |origin|
        top_level_refs(origin.tree).each do |node_ref|
          definition = origin.tree.resolve(node_ref)
          next unless definition.kind.function_def?

          qualified_ref = origin.ref(node_ref)
          slot = candidates.size.to_i64
          candidates << build_candidate(owner, slot, origin, qualified_ref, definition)
        end
      end
      new(owner, origins, candidates)
    end

    def candidates : Array(ProjectFunctionCandidate)
      @candidates.dup
    end

    # Count accessor lets bounded coordinators charge before requesting the
    # defensive candidate-array copy.
    def candidate_count : Int32
      @candidates.size
    end

    def candidates_named(name : String) : Array(ProjectFunctionCandidate)
      (@candidates_by_name[name]? || [] of ProjectFunctionCandidate).dup
    end

    def lookup_top_level_free_function(name : String) : ProjectFunctionLookupResult
      return ProjectFunctionUnknown.new(name, "empty function names are outside the captured inventory") if name.empty?

      matches = @candidates_by_name[name]?
      return ProjectFunctionAbsentWithinCapturedTopLevelFreeFunctions.new(name) unless matches
      return ProjectFunctionUnique.new(matches.first) if matches.size == 1

      ProjectFunctionMultiple.new(matches)
    end

    # The project snapshot does not model Crystal's full global declaration
    # environment, so callers must not interpret this domain as absent.
    def lookup_crystal_global(_name : String) : ProjectFunctionLookupResult
      ProjectFunctionUnknown.new(_name, "Crystal global function lookup is outside the captured project inventory")
    end

    def resolve(reference : FunctionRef) : ProjectFunctionCandidate
      reference.validate_for!(@owner, @candidates.size.to_i64)
      candidate = @candidates[reference.slot.to_i32]
      unless candidate.reference == reference
        raise ArgumentError.new("function inventory slot does not match its reference")
      end
      candidate
    end

    private def self.top_level_refs(tree : SyntaxTree) : Array(NodeRef)
      root = tree.resolve(tree.root)
      if root.kind.nop?
        [] of NodeRef
      elsif root.kind.expressions?
        root.children
      else
        [tree.root]
      end
    end

    private def self.build_candidate(
      owner : FunctionProgramOwner,
      slot : Int64,
      origin : ProjectSourceOrigin,
      definition_ref : ProjectSourceRef,
      definition : SyntaxNode,
    ) : ProjectFunctionCandidate
      name = definition.name || raise ArgumentError.new("validated FunctionDef has no name")
      name_span = definition.name_span || raise ArgumentError.new("validated FunctionDef has no name span")
      children = origin.tree.resolve(definition_ref.node_ref).children
      return unsupported_candidate(owner, slot, origin, definition_ref, definition, name, name_span, "function definition has an unsupported signature shape") unless children.size == 2

      signature = origin.tree.resolve(children.first)
      unless signature.kind.function_signature?
        return unsupported_candidate(owner, slot, origin, definition_ref, definition, name, name_span, "function definition has no supported signature node")
      end
      signature_fact, unsupported_reason = build_signature_fact(origin, children.first, signature)
      parameter_types = signature_fact.parameters.compact_map(&.scalar_type)
      result_type = signature_fact.result_scalar_type
      status = unsupported_reason ? ProjectFunctionCandidateStatus::UnsupportedSignature : ProjectFunctionCandidateStatus::SupportedScalarSignature
      ProjectFunctionCandidate.new(
        FunctionRef.new(owner, slot),
        name,
        name_span,
        definition.span,
        definition_ref,
        origin,
        signature_fact,
        status,
        parameter_types,
        result_type,
        signature_fact.parameters.size.to_i32,
        unsupported_reason
      )
    end

    private def self.unsupported_candidate(
      owner : FunctionProgramOwner,
      slot : Int64,
      origin : ProjectSourceOrigin,
      definition_ref : ProjectSourceRef,
      definition : SyntaxNode,
      name : String,
      name_span : SourceSpan,
      reason : String,
    ) : ProjectFunctionCandidate
      ProjectFunctionCandidate.new(
        FunctionRef.new(owner, slot),
        name,
        name_span,
        definition.span,
        definition_ref,
        origin,
        nil,
        ProjectFunctionCandidateStatus::UnsupportedSignature,
        [] of ScalarValueType,
        nil,
        0,
        reason
      )
    end

    private def self.build_signature_fact(
      origin : ProjectSourceOrigin,
      signature_ref : NodeRef,
      signature : SyntaxNode,
    ) : Tuple(ProjectFunctionSignatureFact, String?)
      child_refs = signature.children
      child_nodes = child_refs.map { |ref| origin.tree.resolve(ref) }
      qualified_child_refs = child_refs.map { |ref| origin.ref(ref) }
      child_spans = child_nodes.map(&.span)
      result_node = child_nodes.last?
      result_ref = child_refs.last?.try { |ref| origin.ref(ref) }
      result_span = result_node.try(&.span)
      result_type = child_refs.last?.try { |ref| scalar_type(origin.tree, ref) }
      parameters = [] of ProjectFunctionParameterFact
      unsupported_reason : String? = nil

      if child_refs.empty?
        unsupported_reason = "function signature has no explicit result type"
      else
        child_refs[0...-1].each do |parameter_ref|
          parameter = origin.tree.resolve(parameter_ref)
          parameter_child_refs = parameter.children
          parameter_child_nodes = parameter_child_refs.map { |ref| origin.tree.resolve(ref) }
          supported_shape = parameter.kind.parameter? && parameter_child_refs.size == 1 &&
                            type_syntax?(parameter_child_nodes.first?.try(&.kind) || SyntaxNodeKind::Nop)
          parameter_type = if supported_shape
                             scalar_type(origin.tree, parameter_child_refs.first)
                           else
                             nil
                           end
          unless supported_shape
            unsupported_reason ||= "function parameter syntax shape is outside the supported signature"
          end
          unless parameter_type
            unsupported_reason ||= "function parameter signature is outside the supported scalar types"
          end
          parameters << ProjectFunctionParameterFact.new(
            origin.ref(parameter_ref),
            parameter.span,
            parameter.name,
            parameter.name_span,
            parameter_child_refs.map { |ref| origin.ref(ref) },
            parameter_child_nodes.map(&.span),
            parameter_type,
            supported_shape
          )
        end

        unless result_node && type_syntax?(result_node.kind)
          unsupported_reason ||= "function result syntax is outside the supported signature"
        end
        unless result_type
          unsupported_reason ||= "function result signature is outside the supported scalar types"
        end
      end

      shape_ok = !child_refs.empty? && child_nodes[0...-1].all?(&.kind.parameter?) &&
                 result_node.try { |node| type_syntax?(node.kind) } == true && parameters.all?(&.supported_shape)
      fact = ProjectFunctionSignatureFact.new(
        origin.ref(signature_ref),
        signature.span,
        qualified_child_refs,
        child_spans,
        parameters,
        result_ref,
        result_span,
        result_type,
        shape_ok
      )
      {fact, unsupported_reason}
    end

    private def self.type_syntax?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType, SyntaxNodeKind::UnionType, SyntaxNodeKind::GroupedType)
    end

    def self.scalar_type(tree : SyntaxTree, ref : NodeRef) : ScalarValueType?
      type_node = tree.resolve(ref)
      spelling = case type_node.kind
                 when .type_name?
                   type_node.value
                 when .path?
                   return nil if type_node.path_is_absolute || type_node.children.size != 1
                   tree.resolve(type_node.children.first).name
                 else
                   return nil
                 end
      case spelling
      when "Int32"
        ScalarValueType::Int32
      when "Bool"
        ScalarValueType::Bool
      when "UInt64"
        ScalarValueType::UInt64 if tree.language_profile.experimental_adamas?
      when "UInt32", "ByteOffset", "ByteCount", "BorrowedBytes", "FrameStatus", "FrameOutput"
        ScalarValueType.parse(spelling.not_nil!) if tree.language_profile.experimental_adamas?
      else
        nil
      end
    end
  end
end
