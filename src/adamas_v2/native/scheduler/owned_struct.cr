module AdamasV2
  private class SchedulerProgram
    # Project from a live local or a lexical loan. A projection containing
    # the owner is an intermediate path only, never a copyable expression.
    private def owner_field(node : SyntaxNode) : Value?
      return unless node.kind.call? && node.child_count == 1 &&
                    node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
      receiver = children(node).first
      if binding = owner_binding(receiver)
        object = frame_value(binding.slot, binding.kind)
      else
        object = owner_field(receiver)
      end
      return unless object && object.kind.owns_buffer? && (index = object.kind.readers[node.name]?)
      check_visible_types(node, @reader_types[{object.kind, node.name.not_nil!}]?)
      project_field(node, object, index)
    end

    # Writable destinations continue to require a directly owned buffer.
    private def readable_buffer?(node : SyntaxNode) : Bool
      read_buffer?(node) || owner_field(node).try(&.kind) == Kind::OwnedBytes
    end

    private def owner_type_name(kind : Kind) : String
      kind.name.gsub(Kind::OwnedBytes.name, "ByteBuffer")
    end

    # The buffer itself remains in the task's cleanup slot even if a
    # later argument fails or suspends. Only metadata and a zero marker
    # travel in frame words. A child takes the pointer after admission.
    private def move_words(arg : SyntaxNode, kind : Kind) : Array(String)
      unless owned_operation?(arg, "move")
        reject(arg, "#{owner_type_name(kind)} requires an explicit move")
      end
      source = children(arg).first
      binding = @frame.locals[source.name.not_nil!]
      unless binding.kind == kind
        reject(arg, "a move requires the exact owning specialization #{owner_type_name(kind)}")
      end
      consume_owned(source, pending: true)
      kind == Kind::OwnedBytes ? ["0"] : frame_value(binding.slot, kind).words
    end

    private def construct_owner(node : SyntaxNode, kind : Kind, args : Array(SyntaxNode)) : Value
      reject(node, "wrong number of scheduled value fields") unless args.size == kind.fields.size
      words = args.map_with_index do |arg, i|
        field = kind.fields[i]
        field.owns_buffer? ? move_words(arg, field) : typed_value(arg, field).words
      end.flatten
      Value.new(words, kind)
    end
  end
end
