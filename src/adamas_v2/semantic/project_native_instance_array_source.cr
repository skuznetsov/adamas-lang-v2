require "../native/project_source_origin"

module AdamasV2
  # One `@name = StaticArray(::Int32, N).new(0)` statement of an initializer.
  class ProjectNativeInstanceArrayWrite
    getter statement : SyntaxNode
    getter target : SyntaxNode
    getter type_name : SyntaxNode
    getter length : Int32

    def initialize(@statement : SyntaxNode, @target : SyntaxNode, @type_name : SyntaxNode, @length : Int32)
    end

    def field_name : String
      @target.name.not_nil![1..]
    end
  end

  # The only source form of an inline array field. The type name is relative
  # because the parser admits no absolute base there, so the inventory must
  # also prove that no other declaration can own the name.
  class ProjectNativeInstanceArraySource
    TYPE_NAME = "StaticArray"
    # Pinned Crystal needs minutes for a longer array and crashes at 65_536.
    MAX_LENGTH = 32_768

    # Returns the statements only when the whole body consists of them. A
    # computed negative index is out of bounds in Adamas source but counts from
    # the end in Crystal, so this profile takes only the Crystal rule.
    def self.writes(origin : ProjectSourceOrigin, body : SyntaxNode) : Array(ProjectNativeInstanceArrayWrite)?
      return nil unless origin.tree.language_profile.crystal?
      return nil unless body.kind.method_body? && !body.children.empty?
      refs = body.children
      if refs.size == 1 && (only = origin.tree.resolve(refs.first)).kind.expressions?
        refs = only.children
      end
      writes = [] of ProjectNativeInstanceArrayWrite
      refs.each do |ref|
        writes << (write(origin, origin.tree.resolve(ref)) || return nil)
      end
      writes.empty? ? nil : writes
    end

    private def self.write(origin : ProjectSourceOrigin, statement : SyntaxNode) : ProjectNativeInstanceArrayWrite?
      return nil unless statement.kind.assign? && statement.children.size == 2
      target, value = statement.children.map { |ref| origin.tree.resolve(ref) }
      name = target.name
      return nil unless target.kind.instance_variable? && target.children.empty? &&
                        name && name.starts_with?('@') && !name.starts_with?("@@") && name.size > 1
      return nil unless value.kind.call? && value.name == "new" && value.children.size == 2 &&
                        value.call_form.try(&.receiver_parenthesized?) == true
      type, fill = value.children.map { |ref| origin.tree.resolve(ref) }
      return nil unless type.kind.generic_application? && type.children.size == 3
      base, element, count = type.children.map { |ref| origin.tree.resolve(ref) }
      type_name = segment(origin, base, TYPE_NAME, absolute: false) || return nil
      return nil unless segment(origin, element, "Int32", absolute: true)
      length = decimal(count) || return nil
      return nil unless 1 <= length <= MAX_LENGTH && decimal(fill) == 0
      ProjectNativeInstanceArrayWrite.new(statement, target, type_name, length)
    end

    private def self.segment(origin : ProjectSourceOrigin, path : SyntaxNode, name : String, *, absolute : Bool) : SyntaxNode?
      return nil unless path.kind.path? && path.path_is_absolute == absolute && path.children.size == 1
      part = origin.tree.resolve(path.children.first)
      part if part.kind.path_segment? && part.name == name && part.children.empty?
    end

    # The unsuffixed decimal spelling, without a sign or separators.
    private def self.decimal(node : SyntaxNode) : Int32?
      return nil unless node.kind.number_literal? && node.children.empty? && node.integer_literal.try(&.kind.decimal?) == true
      text = node.value || return nil
      return nil unless text.each_char.all?(&.ascii_number?)
      text.to_i32?
    end
  end
end
