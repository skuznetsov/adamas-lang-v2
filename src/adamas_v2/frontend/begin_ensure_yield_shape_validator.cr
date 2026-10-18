require "set"

module AdamasV2
  # Checks only the immutable shapes introduced by the bounded ensure/yield
  # grammar. Lexical authenticity and owner routes belong to the owner pass.
  private class BeginEnsureYieldShapeValidator
    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode))
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      case node.kind
      when .yield?
        unless children.empty? && plain_leaf?(node) && node.header_span.nil? && node.end_span.nil? &&
               node.name.nil? && node.value.nil?
          raise ArgumentError.new("Yield requires an exact payload-free leaf")
        end
      when .begin_ensure?
        header = node.header_span
        ending = node.end_span
        protected_body = children[0]?
        ensure_arm = children[1]?
        unless children.size == 2 && protected_body && ensure_arm && ensure_arm.kind.ensure_arm? &&
               plain_container?(node) && header && ending &&
               @layout.keyword_span_matches?(header, "begin") && @layout.keyword_span_matches?(ending, "end") &&
               node.span.start_byte == header.start_byte && node.span.end_byte == ending.end_byte &&
               protected_body.span.start_byte >= header.end_byte && ensure_arm.span.end_byte <= ending.start_byte &&
               valid_body_root?(protected_body)
          raise ArgumentError.new("BeginEnsure requires protected and EnsureArm children with exact begin/end spans")
        end
      when .ensure_arm?
        header = node.header_span
        body = children.first?
        unless children.size == 1 && body && plain_container?(node) && header &&
               @layout.keyword_span_matches?(header, "ensure") && node.end_span.nil? &&
               node.span.start_byte == header.start_byte && node.span.end_byte == body.span.end_byte &&
               body.span.start_byte >= header.end_byte && valid_body_root?(body)
          raise ArgumentError.new("EnsureArm requires one cleanup body and an exact ensure header span")
        end
      else
        raise ArgumentError.new("BeginEnsureYieldShapeValidator received a different syntax kind")
      end
    end

    # Only these statement-body wrappers are transparent. Ordinary expression
    # subtrees remain opaque here, so a nested Call argument or value does not
    # inherit statement-root authority. The loop prevents wrappers from hiding
    # deferred control, declaration, no-op, or callback roots.
    def valid_body_root?(body : SyntaxNode) : Bool
      pending = [body]
      seen = Set(Int32).new
      until pending.empty?
        node = pending.pop
        index = node.ref.index.to_i32
        return false unless seen.add?(index)

        children = resolved_children(node)
        return false unless children
        case node.kind
        when .expressions?
          return false unless children.size >= 2 && valid_sequence?(children)
          children.each { |child| pending << child }
        when .expressions_paren?
          return false unless children.size == 1
          pending << children.first
        else
          return false if deferred_body_root?(node)
        end
      end
      true
    end

    private def deferred_body_root?(node : SyntaxNode) : Bool
      node.kind.in?(SyntaxNodeKind::Nop,
        SyntaxNodeKind::If, SyntaxNodeKind::Unless, SyntaxNodeKind::While,
        SyntaxNodeKind::Case, SyntaxNodeKind::WhenArm, SyntaxNodeKind::WhenHeader,
        SyntaxNodeKind::WhenBody, SyntaxNodeKind::ElseArm,
        SyntaxNodeKind::Return, SyntaxNodeKind::Break, SyntaxNodeKind::Next,
        SyntaxNodeKind::BeginRescue, SyntaxNodeKind::RescueArm, SyntaxNodeKind::RescueTypeList,
        SyntaxNodeKind::BeginEnsure, SyntaxNodeKind::EnsureArm,
        SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef, SyntaxNodeKind::EnumDef,
        SyntaxNodeKind::NominalBody, SyntaxNodeKind::EnumBody, SyntaxNodeKind::EnumMember,
        SyntaxNodeKind::TypeDeclaration, SyntaxNodeKind::TypedLocalDeclaration,
        SyntaxNodeKind::TypeAlias, SyntaxNodeKind::Include, SyntaxNodeKind::VisibilityModifier,
        SyntaxNodeKind::TypeName, SyntaxNodeKind::PathSegment, SyntaxNodeKind::TypeParameterList,
        SyntaxNodeKind::TypeParameter, SyntaxNodeKind::NilableType, SyntaxNodeKind::GenericType,
        SyntaxNodeKind::UnionType, SyntaxNodeKind::GroupedType,
        SyntaxNodeKind::FunctionDef, SyntaxNodeKind::FunctionSignature, SyntaxNodeKind::Parameter,
        SyntaxNodeKind::FunctionBody, SyntaxNodeKind::MethodDef, SyntaxNodeKind::MethodSignature,
        SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter,
        SyntaxNodeKind::MethodBody, SyntaxNodeKind::MethodSelfReceiver, SyntaxNodeKind::SelfType,
        SyntaxNodeKind::ParameterDefault, SyntaxNodeKind::MethodBlockParameter,
        SyntaxNodeKind::ProcType, SyntaxNodeKind::ProcTypeInputs, SyntaxNodeKind::NamedTypeArgument,
        SyntaxNodeKind::WildcardType, SyntaxNodeKind::NamedArgument, SyntaxNodeKind::MethodKeywordSeparator,
        SyntaxNodeKind::ProcLiteral, SyntaxNodeKind::ProcLiteralArrow,
        SyntaxNodeKind::ProcLiteralParameter, SyntaxNodeKind::ProcLiteralBody,
        SyntaxNodeKind::Block, SyntaxNodeKind::CallWithBlock, SyntaxNodeKind::ShorthandBlock,
        SyntaxNodeKind::ImplicitBlockReceiver, SyntaxNodeKind::WhenImplicitReceiver)
    end

    private def valid_sequence?(children : Array(SyntaxNode)) : Bool
      children.each_cons(2).all? do |pair|
        pair[0].span.end_byte <= pair[1].span.start_byte &&
          has_statement_separator?(pair[0].span.end_byte, pair[1].span.start_byte)
      end
    end

    private def has_statement_separator?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte > end_byte
      cursor = start_byte
      found = false
      while cursor < end_byte
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8
          cursor += 1
        when 0x0a_u8, ';'.ord.to_u8
          found = true
          cursor += 1
        when 0x0d_u8
          return false if cursor + 1 >= end_byte || @revision.byte_at(cursor + 1) != 0x0a_u8
          found = true
          cursor += 2
        when 0x23_u8
          cursor += 1
          while cursor < end_byte && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
          return false if cursor == end_byte
        else
          return false
        end
      end
      found
    end

    private def resolved_children(node : SyntaxNode) : Array(SyntaxNode)?
      children = [] of SyntaxNode
      node.children.each do |ref|
        child = @nodes[ref.index.to_i32]?
        return nil unless child
        children << child
      end
      children
    end

    private def plain_leaf?(node : SyntaxNode) : Bool
      node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute && !node.is_struct &&
        !node.is_abstract && node.visibility.nil? && node.integer_literal.nil? && node.block_parameters.empty?
    end

    private def plain_container?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.integer_literal.nil? && node.block_parameters.empty?
    end
  end
end
