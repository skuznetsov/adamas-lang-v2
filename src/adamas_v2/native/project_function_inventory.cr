require "./project_source_origin"
require "./scalar_ir"
require "./scalar_program"
require "./declared_failure_domain"
require "set"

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
    getter failure_restriction_ref : ProjectSourceRef?
    getter failure_restriction_span : SourceSpan?
    getter failure_type_ref : ProjectSourceRef?
    getter failure_type_span : SourceSpan?
    getter failure_scalar_type : ScalarValueType?
    getter no_alloc_restriction_ref : ProjectSourceRef?
    getter no_alloc_restriction_span : SourceSpan?
    getter no_raise_restriction_ref : ProjectSourceRef?
    getter no_raise_restriction_span : SourceSpan?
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
      @failure_restriction_ref : ProjectSourceRef?,
      @failure_restriction_span : SourceSpan?,
      @failure_type_ref : ProjectSourceRef?,
      @failure_type_span : SourceSpan?,
      @failure_scalar_type : ScalarValueType?,
      @no_alloc_restriction_ref : ProjectSourceRef?,
      @no_alloc_restriction_span : SourceSpan?,
      @supported_shape : Bool,
      @no_raise_restriction_ref : ProjectSourceRef? = nil,
      @no_raise_restriction_span : SourceSpan? = nil,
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
    getter failure_domain : DeclaredFailureDomain?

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
      @failure_domain : DeclaredFailureDomain? = nil,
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
      if @parameter_types.count(&.borrowed_int32?) > 1
        return "a scalar helper may receive at most one BorrowedInt32 slot"
      end
      if @result_type.try { |type| !type.scoped_to?(export_kind) } ||
         @parameter_types.any? { |type| !type.scoped_to?(export_kind) }
        return "BorrowedInt32 requires a root BorrowedInt32 C export" if @result_type.try(&.borrowed_int32?) || @parameter_types.any?(&.borrowed_int32?)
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

    def fallible? : Bool
      @signature_fact.try(&.failure_restriction_ref) != nil
    end

    def no_alloc? : Bool
      @signature_fact.try(&.no_alloc_restriction_ref) != nil
    end

    def no_alloc_span : SourceSpan?
      @signature_fact.try(&.no_alloc_restriction_span)
    end

    def no_raise? : Bool
      @signature_fact.try(&.no_raise_restriction_ref) != nil
    end

    def no_raise_span : SourceSpan?
      @signature_fact.try(&.no_raise_restriction_span)
    end

    def failure_type : ScalarValueType?
      @signature_fact.try(&.failure_scalar_type)
    end

    def failure_restriction_span : SourceSpan?
      @signature_fact.try(&.failure_restriction_span)
    end

    def failure_type_span : SourceSpan?
      @signature_fact.try(&.failure_type_span)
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
    private alias Bindings = Hash(String, Array(ProjectFunctionCandidate))
    @scopes = {} of ProjectSourceOrigin => Bindings
    getter name_conflict : ProjectFunctionCandidate?
    getter match_domains : DeclaredFailureDomains?
    @constructors = {} of Int64 => SyntaxNode
    @typed_failure_mode : Bool
    getter no_alloc_count : Int32
    getter no_raise_count : Int32
    @failure_domains : DeclaredFailureDomains
    @failure_declaration_refs : Set(NodeRef)
    @failure_member_refs = Set(NodeRef).new

    private def initialize(
      @owner : FunctionProgramOwner,
      @source_origins : ProjectSourceOrigins,
      candidates : Array(ProjectFunctionCandidate),
      @failure_domains : DeclaredFailureDomains,
    )
      @candidates = candidates.dup
      @no_alloc_count = @candidates.count(&.no_alloc?)
      @no_raise_count = @candidates.count(&.no_raise?)
      @typed_failure_mode = self.class.typed_failure_project?(@source_origins) && @candidates.any?(&.fallible?)
      @failure_declaration_refs = Set(NodeRef).new
      names = @candidates.compact_map(&.failure_domain).flat_map(&.type_names).to_set
      if self.class.typed_failure_project?(@source_origins) && @failure_domains.match_enabled?
        @match_domains = @failure_domains
        @candidates.each do |candidate|
          next unless signature = candidate.signature_fact
          refs = signature.parameters.compact_map { |param| param.type_ref if param.scalar_type.try(&.enum_value?) }
          if signature.result_scalar_type.try(&.enum_value?) && (result = signature.result_type_ref)
            refs << result
          end
          refs.each { |ref| @failure_domains.resolve(ref.node_ref).try { |domain| names << domain.type_names.first } }
        end
        @failure_domains.tree.nodes.each do |node|
          if node.kind.variant_application?
            @constructors[node.span.start_byte] = node
          end
          next unless node.kind.path? && !node.path_is_absolute && node.children.size == 2
          if name = @failure_domains.tree.resolve(node.children.first).name
            names << name
          end
        end
      end
      # A nested type can be used only through a wildcard or a field.
      pending = names.to_a
      while name = pending.pop?
        if declaration = @failure_domains.declaration_for(name)
          @failure_declaration_refs << declaration.ref
          @failure_domains.tree.resolve(declaration.children.last).children.each do |ref|
            @failure_member_refs << ref
            member = @failure_domains.tree.resolve(ref)
            next unless member.value == "payload"
            @failure_domains.fields_for("#{name}::#{member.name}").each do |field|
              if (nested = field.enum_name) && names.add?(nested)
                pending << nested
              end
            end
          end
        end
      end
      root = @source_origins.root_origin
      if @source_origins.adamas_modules?
        # Never forward another file's bindings. In a diamond only authored
        # exports of a direct target are visible, even after that target imports.
        exports = {} of SourceUnitKey => Array(ProjectFunctionCandidate)
        @source_origins.origins.each { |origin| @scopes[origin] = Bindings.new }
        @candidates.each do |candidate|
          origin = candidate.origin
          bind(@scopes[origin], candidate)
          if origin.tree.module_export?(origin.tree.resolve(candidate.definition_ref.node_ref))
            (exports[origin.unit_key] ||= [] of ProjectFunctionCandidate) << candidate
          end
        end
        @source_origins.require_edges.each do |edge|
          next unless declarations = exports[edge.target.not_nil!]?
          scope = @scopes[@source_origins.origin_for(edge.consumer).not_nil!]
          declarations.each { |candidate| bind(scope, candidate) }
        end
      else
        # The Crystal require closure retains its shared declaration domain.
        @scopes[root] = scope = Bindings.new
        @candidates.each { |candidate| bind(scope, candidate) }
      end
    end

    private def bind(scope : Bindings, candidate : ProjectFunctionCandidate) : Nil
      matches = scope[candidate.name] ||= [] of ProjectFunctionCandidate
      @name_conflict ||= candidate unless matches.empty?
      matches << candidate
    end

    private def bindings(caller : ProjectSourceOrigin) : Bindings
      raise ArgumentError.new("function lookup requires an origin of this project") unless @source_origins.owns?(caller)
      @scopes[@source_origins.adamas_modules? ? caller : @source_origins.root_origin]
    end

    def constructor_at(start_byte : Int64) : SyntaxNode?
      @constructors[start_byte]?
    end

    def typed_failure_mode? : Bool
      @typed_failure_mode
    end

    def self.build(origins : ProjectSourceOrigins) : ProjectFunctionInventory
      owner = FunctionProgramOwner.issue
      candidates = [] of ProjectFunctionCandidate
      failure_domains = DeclaredFailureDomains.new(origins.root_origin.tree)
      origins.origins.each do |origin|
        top_level_refs(origin.tree).each do |node_ref|
          definition = origin.tree.resolve(node_ref)
          next unless candidate_definition?(origins, origin, definition)

          qualified_ref = origin.ref(node_ref)
          slot = candidates.size.to_i64
          candidates << build_candidate(owner, slot, origin, qualified_ref, definition, failure_domains)
        end
      end
      new(owner, origins, candidates, failure_domains)
    end

    # This O(1) predicate checks project eligibility only. The preflight owns
    # the one source-tree scan that confirms a restriction is present, while
    # the inventory records whether any authored root restriction was admitted.
    def self.typed_failure_project?(origins : ProjectSourceOrigins) : Bool
      origins.origin_count == 1 && origins.root_origin.captured.language_profile.experimental_adamas? &&
        origins.root_origin.captured.canonical_absolute_path.ends_with?(".adm")
    end

    # Remove only closed declarations referenced by failures or an isolated
    # match program. Other nominal declarations remain executable barriers.
    def failure_declaration?(origin : ProjectSourceOrigin, node : SyntaxNode) : Bool
      return false unless origin.same?(@source_origins.root_origin) && self.class.typed_failure_project?(@source_origins)
      return false unless node.kind.enum_def? && @failure_declaration_refs.includes?(node.ref)
      origin.tree.resolve(node.ref).same?(node)
    rescue ArgumentError | IndexError
      false
    end

    def failure_member?(origin : ProjectSourceOrigin, node : SyntaxNode) : Bool
      origin.same?(@source_origins.root_origin) && node.kind.enum_member? &&
        @failure_member_refs.includes?(node.ref) && origin.tree.resolve(node.ref).same?(node)
    end

    def matches_failure_domain?(ref : NodeRef, domain : DeclaredFailureDomain) : Bool
      source = @failure_domains.resolve(ref)
      !!(source && source.type_names == domain.type_names && source.tags == domain.tags && source.includes?(domain))
    end

    def self.failure_method_definition?(origins : ProjectSourceOrigins, origin : ProjectSourceOrigin, node : SyntaxNode) : Bool
      return false unless typed_failure_project?(origins) && origin.same?(origins.root_origin) &&
                          node.kind.method_def? && node.children.size == 2

      signature = origin.tree.resolve(node.children.first)
      return false unless signature.kind.method_signature?
      children = signature.children
      children.pop if children.last?.try { |ref| origin.tree.resolve(ref).kind.no_raise_restriction? }
      children.pop if children.last?.try { |ref| origin.tree.resolve(ref).kind.no_alloc_restriction? }
      children.last?.try { |ref| origin.tree.resolve(ref).kind.failure_restriction? } == true
    end

    # The legacy scalar project indexes FunctionDef declarations across its
    # captured closure. Experimental Adamas typed failure is intentionally
    # narrower: only the parser's authored root MethodDef form in a standalone
    # .adm source can enter this same inventory. This predicate also governs
    # declaration filtering in the project validator and lowerer.
    def self.candidate_definition?(origins : ProjectSourceOrigins, origin : ProjectSourceOrigin, node : SyntaxNode) : Bool
      node.kind.function_def? || failure_method_definition?(origins, origin, node)
    end

    def candidates : Array(ProjectFunctionCandidate)
      @candidates.dup
    end

    # Count accessor lets bounded coordinators charge before requesting the
    # defensive candidate-array copy.
    def candidate_count : Int32
      @candidates.size
    end

    def candidates_named(name : String, caller : ProjectSourceOrigin = @source_origins.root_origin) : Array(ProjectFunctionCandidate)
      (bindings(caller)[name]? || [] of ProjectFunctionCandidate).dup
    end

    def lookup_top_level_free_function(name : String, caller : ProjectSourceOrigin = @source_origins.root_origin) : ProjectFunctionLookupResult
      return ProjectFunctionUnknown.new(name, "empty function names are outside the captured inventory") if name.empty?

      matches = bindings(caller)[name]?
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
      failure_domains : DeclaredFailureDomains,
    ) : ProjectFunctionCandidate
      name = definition.name || raise ArgumentError.new("validated FunctionDef has no name")
      name_span = definition.name_span || raise ArgumentError.new("validated FunctionDef has no name span")
      children = origin.tree.resolve(definition_ref.node_ref).children
      return unsupported_candidate(owner, slot, origin, definition_ref, definition, name, name_span, "function definition has an unsupported signature shape") unless children.size == 2

      signature = origin.tree.resolve(children.first)
      unless signature.kind.function_signature? || signature.kind.method_signature?
        return unsupported_candidate(owner, slot, origin, definition_ref, definition, name, name_span, "function definition has no supported signature node")
      end
      signature_fact, unsupported_reason, failure_domain = build_signature_fact(origin, children.first, signature, failure_domains)
      parameter_types = signature_fact.parameters.compact_map(&.scalar_type)
      result_type = signature_fact.result_scalar_type
      failure_type = signature_fact.failure_scalar_type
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
        unsupported_reason,
        failure_domain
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
      failure_domains : DeclaredFailureDomains,
    ) : Tuple(ProjectFunctionSignatureFact, String?, DeclaredFailureDomain?)
      child_refs = signature.children
      child_nodes = child_refs.map { |ref| origin.tree.resolve(ref) }
      no_raise_index = child_nodes.last?.try(&.kind.no_raise_restriction?) == true ? child_nodes.size - 1 : nil
      no_raise_node = no_raise_index.try { |index| child_nodes[index] }
      no_raise_ref = no_raise_index.try { |index| child_refs[index] }
      alloc_end = no_raise_index || child_nodes.size
      no_alloc_index = alloc_end > 0 && child_nodes[alloc_end - 1].kind.no_alloc_restriction? ? alloc_end - 1 : nil
      failure_end = no_alloc_index || alloc_end
      failure_index = failure_end > 0 && child_nodes[failure_end - 1].kind.failure_restriction? ? failure_end - 1 : nil
      signature_content_count = failure_end - (failure_index ? 1 : 0)
      no_alloc_node = no_alloc_index.try { |index| child_nodes[index] }
      no_alloc_ref = no_alloc_index.try { |index| child_refs[index] }
      failure_node = failure_index.try { |index| child_nodes[index] }
      failure_ref = failure_index.try { |index| child_refs[index] }
      failure_type_ref = failure_node.try { |node| node.children.first? }
      failure_type_node = failure_type_ref.try { |ref| origin.tree.resolve(ref) }
      result_index = signature_content_count - 1
      result_node = result_index >= 0 ? child_nodes[result_index]? : nil
      result_ref = result_index >= 0 ? child_refs[result_index]? : nil
      parameter_refs = result_index > 0 ? child_refs[0...result_index] : [] of NodeRef
      qualified_child_refs = child_refs.map { |ref| origin.ref(ref) }
      child_spans = child_nodes.map(&.span)
      result_qualified_ref = result_ref.try { |ref| origin.ref(ref) }
      result_span = result_node.try(&.span)
      result_type = result_ref.try { |ref| scalar_type(origin.tree, ref, failure_domains) }
      failure_restriction_ref = failure_ref.try { |ref| origin.ref(ref) }
      failure_restriction_span = failure_node.try(&.span)
      failure_qualified_type_ref = failure_type_ref.try { |ref| origin.ref(ref) }
      failure_type_span = failure_type_node.try(&.span)
      failure_domain = if failure_domains.tree.same?(origin.tree)
                         failure_type_ref.try { |ref| failure_domains.resolve(ref) }
                       end
      # A payload channel needs the same verified context as its constructors.
      failure_domain = nil if !failure_domains.match_enabled? && failure_domain.try(&.has_payload?)
      failure_type = if failure_domain
                       failure_domains.match_enabled? && failure_domains.payload_words > 0 ? ScalarValueType::EnumValue : ScalarValueType::Int32
                     else
                       failure_type_ref.try { |ref| typed_failure_type(origin.tree, ref, failure_domains) }
                     end
      parameters = [] of ProjectFunctionParameterFact
      unsupported_reason : String? = nil

      if result_node.nil?
        unsupported_reason = "function signature has no explicit result type"
      else
        parameter_refs.each do |parameter_ref|
          parameter = origin.tree.resolve(parameter_ref)
          parameter_child_refs = parameter.children
          parameter_child_nodes = parameter_child_refs.map { |ref| origin.tree.resolve(ref) }
          parameter_kind_supported = signature.kind.function_signature? ? parameter.kind.parameter? : parameter.kind.method_parameter?
          supported_shape = parameter_kind_supported && parameter_child_refs.size == 1 &&
                            type_syntax?(parameter_child_nodes.first?.try(&.kind) || SyntaxNodeKind::Nop)
          parameter_type = if supported_shape
                             scalar_type(origin.tree, parameter_child_refs.first, failure_domains)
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

        if failure_node
          unless failure_node.kind.failure_restriction? && failure_node.children.size == 1 && failure_type_ref &&
                 failure_type_node && type_syntax?(failure_type_node.kind)
            unsupported_reason ||= "failure restriction has an unsupported source shape"
          end
          unless failure_type
            if failure_type_ref && (builtin = scalar_type(origin.tree, failure_type_ref)) && builtin.typed_failure_payload? && failure_domains.shadowed?(builtin.to_s)
              unsupported_reason ||= "typed failure error type requires an unshadowed builtin #{builtin}"
            else
              unsupported_reason ||= "expected Int32, Bool, a declared error enum or a union of declared error enums"
            end
          end
        end
        if no_raise_node && !no_raise_node.children.empty?
          unsupported_reason ||= "no raise restriction has an unsupported source shape"
        end
        if no_alloc_node && !no_alloc_node.children.empty?
          unsupported_reason ||= "no alloc restriction has an unsupported source shape"
        end
      end

      expected_parameter_kind = signature.kind.function_signature? ? SyntaxNodeKind::Parameter : SyntaxNodeKind::MethodParameter
      shape_ok = !result_node.nil? && parameter_refs.all? { |ref| origin.tree.resolve(ref).kind == expected_parameter_kind } &&
                 result_node.try { |node| type_syntax?(node.kind) } == true && parameters.all?(&.supported_shape) &&
                 (failure_node.nil? || (failure_node.kind.failure_restriction? && failure_node.children.size == 1 &&
                                        failure_type_node.try { |node| type_syntax?(node.kind) } == true)) &&
                 (no_alloc_node.nil? || (no_alloc_node.kind.no_alloc_restriction? && no_alloc_node.children.empty?)) &&
                 (no_raise_node.nil? || (no_raise_node.kind.no_raise_restriction? && no_raise_node.children.empty?))
      fact = ProjectFunctionSignatureFact.new(
        origin.ref(signature_ref),
        signature.span,
        qualified_child_refs,
        child_spans,
        parameters,
        result_qualified_ref,
        result_span,
        result_type,
        failure_restriction_ref,
        failure_restriction_span,
        failure_qualified_type_ref,
        failure_type_span,
        failure_type,
        no_alloc_ref.try { |ref| origin.ref(ref) },
        no_alloc_node.try(&.span),
        shape_ok,
        no_raise_ref.try { |ref| origin.ref(ref) },
        no_raise_node.try(&.span)
      )
      {fact, unsupported_reason, failure_domain}
    end

    private def self.type_syntax?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType, SyntaxNodeKind::UnionType, SyntaxNodeKind::GroupedType)
    end

    def self.scalar_type(tree : SyntaxTree, ref : NodeRef, domains : DeclaredFailureDomains? = nil) : ScalarValueType?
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
      when "UInt32", "ByteOffset", "ByteCount", "BorrowedBytes", "BorrowedInt32", "FrameStatus", "FrameOutput"
        ScalarValueType.parse(spelling.not_nil!) if tree.language_profile.experimental_adamas?
      else
        if spelling && domains && domains.match_enabled? && domains.tree.same?(tree) && domains.declaration_for(spelling)
          ScalarValueType::EnumValue
        end
      end
    end

    private def self.typed_failure_type(tree : SyntaxTree, ref : NodeRef, domains : DeclaredFailureDomains) : ScalarValueType?
      node = tree.resolve(ref)
      spelling = case node.kind
                 when .type_name?
                   node.value
                 when .path?
                   return nil if node.path_is_absolute || node.children.size != 1
                   segment = tree.resolve(node.children.first)
                   return nil unless segment.kind.path_segment?
                   segment.name
                 else
                   nil
                 end
      return nil unless spelling.in?("Int32", "Bool")
      return nil if domains.shadowed?(spelling.not_nil!)
      scalar_type(tree, ref).try { |type| type if type.typed_failure_payload? }
    end
  end
end
