module AdamasV2
  # One authored, source-owned literal edge. Discovery is intentionally
  # limited to direct require/import statements; it performs no resolution or I/O.
  class DiscoveredLocalRequire
    getter literal : String
    getter source_range : SourceSpan
    getter module_import : Bool

    def initialize(literal : String, @source_range : SourceSpan, @module_import : Bool = false)
      @literal = String.new(literal.to_slice)
    end

    def module_import? : Bool
      @module_import
    end
  end

  class LocalRequireDiscovery
    def self.discover(parse_result : ParseResult) : Array(DiscoveredLocalRequire)
      return [] of DiscoveredLocalRequire unless parse_result.status.complete?

      revision = parse_result.revision
      tree = parse_result.tree.not_nil!
      raise ArgumentError.new("require discovery tree belongs to another revision") unless tree.revision.id == revision.id

      root = tree.resolve(tree.root)
      refs = if root.kind.expressions?
               root.children
             else
               [root.ref]
             end

      layout = SyntaxSourceLayout.new(revision, language_profile: parse_result.language_profile)
      requires = [] of DiscoveredLocalRequire
      refs.each do |ref|
        node = tree.resolve(ref)
        next unless node.kind.require?

        literal = node.value || raise ArgumentError.new("validated Require has no literal")
        node.span.validate_for!(revision)
        unless layout.valid_require_span?(node.span, literal)
          raise ArgumentError.new("Require span does not own its authored literal")
        end
        module_import = layout.import_span?(node.span, literal)
        requires << DiscoveredLocalRequire.new(literal, node.span, module_import)
      end
      requires
    end
  end
end
