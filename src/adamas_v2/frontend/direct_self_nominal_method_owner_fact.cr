module AdamasV2
  # Per-pass identity evidence for one authored direct `def self.name` member.
  # Preconditions: SyntaxTreeValidator has already validated this immutable
  # arena's revision, node/child refs, unique-parent map, and reachability.
  # Authentication rechecks the current parent map, source shell, and final
  # nominal owner; it is not an arena validator or transferable certificate.
  # The fact carries no parser or composition grant.
  private struct DirectSelfNominalMethodOwnerFact
    getter method_index : Int32
    getter receiver_index : Int32
    getter signature_index : Int32
    getter body_index : Int32
    getter nominal_body_index : Int32
    getter nominal_owner_index : Int32

    private def initialize(
      @method_index : Int32,
      @receiver_index : Int32,
      @signature_index : Int32,
      @body_index : Int32,
      @nominal_body_index : Int32,
      @nominal_owner_index : Int32,
    )
    end

    def self.authenticate(
      nodes : Array(SyntaxNode),
      layout : SyntaxSourceLayout,
      method_index : Int32,
      parents : Array(Int32),
    ) : DirectSelfNominalMethodOwnerFact?
      return nil if method_index < 0 || method_index >= nodes.size || parents.size != nodes.size
      method = nodes[method_index]?
      return nil unless method && method.kind.method_def? && method.children.size == 3

      receiver_ref = method.children[0]?
      signature_ref = method.children[1]?
      body_ref = method.children[2]?
      return nil unless receiver_ref && signature_ref && body_ref
      return nil unless valid_ref?(receiver_ref, nodes.size) && valid_ref?(signature_ref, nodes.size) && valid_ref?(body_ref, nodes.size)

      receiver_index = receiver_ref.index.to_i32
      signature_index = signature_ref.index.to_i32
      body_index = body_ref.index.to_i32
      receiver = nodes[receiver_index]
      signature = nodes[signature_index]
      body = nodes[body_index]
      return nil unless parents[receiver_index] == method_index && parents[signature_index] == method_index && parents[body_index] == method_index
      return nil unless receiver.kind.method_self_receiver? && signature.kind.method_signature? && body.kind.method_body?
      return nil unless valid_source_method_definition?(method, receiver, signature, body, layout)

      nominal_body_index = parents[method_index]?
      return nil unless nominal_body_index && nominal_body_index >= 0 && nominal_body_index < nodes.size
      nominal_body = nodes[nominal_body_index]
      return nil unless nominal_body.children.includes?(method.ref)

      nominal_owner_index = parents[nominal_body_index]?
      return nil unless nominal_owner_index && nominal_owner_index >= 0 && nominal_owner_index < nodes.size
      nominal_owner = nodes[nominal_owner_index]
      return nil unless member_body_of?(nominal_body, nominal_owner)

      new(method_index, receiver_index, signature_index, body_index, nominal_body_index, nominal_owner_index)
    end

    # Modules, classes and enums are the owners whose body takes methods.
    def self.member_body_of?(body : SyntaxNode, owner : SyntaxNode) : Bool
      return false unless owner.children.last? == body.ref

      (body.kind.nominal_body? && owner.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef)) ||
        (body.kind.enum_body? && owner.kind.enum_def?)
    end

    private def self.valid_ref?(ref : NodeRef, node_count : Int32) : Bool
      ref.index >= 0 && ref.index < node_count
    end

    private def self.valid_source_method_definition?(
      method : SyntaxNode,
      receiver : SyntaxNode,
      signature : SyntaxNode,
      body : SyntaxNode,
      layout : SyntaxSourceLayout,
    ) : Bool
      name = method.name
      name_span = method.name_span
      ending = method.end_span
      return false unless name && name_span && ending && method.span.start_byte < receiver.span.start_byte &&
                          layout.keyword_matches_at?(method.span.start_byte, "def") &&
                          layout.keyword_span_matches?(ending, "end") &&
                          method.span.end_byte == ending.end_byte && layout.span_matches?(receiver.span, "self") &&
                          layout.span_matches?(name_span, name) && name_span.start_byte >= receiver.span.end_byte

      receiver_start = method.span.start_byte + "def".bytesize
      return false unless receiver_start < receiver.span.start_byte &&
                          layout.skip_horizontal_only(receiver_start, receiver.span.start_byte) == receiver.span.start_byte &&
                          receiver.span.end_byte < name_span.start_byte

      dot = layout.skip_horizontal_only(receiver.span.end_byte, name_span.start_byte)
      return false unless dot && dot < name_span.start_byte && layout.span_matches_at?(dot, ".")
      return false unless layout.skip_horizontal_only(dot + 1, name_span.start_byte) == name_span.start_byte &&
                          name_span.end_byte <= signature.span.start_byte && signature.span.end_byte < body.span.start_byte

      layout.skip_control_separators(signature.span.end_byte, body.span.start_byte) == body.span.start_byte
    end
  end
end
