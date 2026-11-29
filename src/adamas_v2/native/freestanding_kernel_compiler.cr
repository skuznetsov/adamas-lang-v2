module AdamasV2
  # Compiles the experimental boot entry through the ordinary scalar body
  # checker. The boot program supplies the stack and the result address.
  class FreestandingKernelCompiler
    def self.emit(revision : SourceRevision) : String | NativeDiagnostic
      parsed = Parser.new(revision).parse
      unless tree = parsed.tree
        issue = parsed.issue.not_nil!
        code = issue.code.unsupported_syntax? ? NativeDiagnosticCode::UnsupportedSyntax : NativeDiagnosticCode::ParseFailure
        return NativeDiagnostic.new(code, issue.message, issue.range)
      end

      root = tree.resolve(tree.root)
      entry = root
      if root.kind.expressions? && root.children.size == 1
        entry = tree.resolve(root.children.first)
      end
      unless entry.kind.function_def? && entry.name == "kernel_main"
        return NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax, "expected one top-level kernel_main definition", root.span)
      end

      signature = tree.resolve(entry.children.first)
      signature_parts = signature.children
      unless signature_parts.size == 2
        return invalid_signature(signature.span)
      end
      parameter_ref, result_ref = signature_parts
      parameter = tree.resolve(parameter_ref)
      unless int32_type?(tree, parameter.children.first) && int32_type?(tree, result_ref)
        return invalid_signature(signature.span)
      end

      argument = ScalarParameter.new(parameter.name.not_nil!, ScalarValueType::Int32, parameter.name_span.not_nil!, parameter_ref)
      body = tree.resolve(entry.children.last)
      lowered = ScalarLowerer.new(revision, freestanding_mmio: true).lower_roots(
        tree,
        body.children,
        body.span,
        [argument],
        budget: ScalarCompileBudget.new,
      )
      unless scalar = lowered.tree
        return lowered.diagnostic.not_nil!
      end
      unless scalar.result_type.int32?
        return NativeDiagnostic.new(NativeDiagnosticCode::InvalidType, "kernel_main must return Int32", body.span)
      end
      ScalarLLVMEmitter.new(scalar, false).emit_kernel_entry
    rescue error : NativeBackendAbort
      NativeDiagnostic.new(error.code, error.message.not_nil!)
    end

    private def self.int32_type?(tree : SyntaxTree, ref : NodeRef) : Bool
      type = tree.resolve(ref)
      case type.kind
      when .type_name?
        type.value == "Int32"
      when .path?
        !type.path_is_absolute && type.children.size == 1 && tree.resolve(type.children.first).name == "Int32"
      else
        false
      end
    end

    private def self.invalid_signature(span : SourceSpan) : NativeDiagnostic
      NativeDiagnostic.new(NativeDiagnosticCode::InvalidType, "expected kernel_main with one Int32 parameter and an Int32 result", span)
    end
  end
end
