require "./declared_failure_domain"

module AdamasV2
  # The authored C status codes are separate from the compiler's private tags.
  # Entries retain the order of the export's status expressions.
  class ScalarStatusMap
    getter domain : DeclaredFailureDomain

    @tags : Array(Int32)
    @codes : Array(Int32)
    @variant_names : Array(String)

    private def initialize(@domain : DeclaredFailureDomain, tags : Array(Int32), codes : Array(Int32), names : Array(String))
      @tags = tags.dup
      @codes = codes.dup
      @variant_names = names.dup
    end

    def self.capture(
      tree : SyntaxTree,
      domain : DeclaredFailureDomain,
      variants : Array(SyntaxNode),
      codes : Array(Int32),
    ) : self
      tags = variants.map do |variant|
        domain.tag(tree, variant) || raise ArgumentError.new("status variant is outside the declared failure domain")
      end
      unless tags.size == codes.size && tags.sort == domain.tags.sort &&
             codes.all? { |code| code > 0 } && codes.uniq.size == codes.size
        raise ArgumentError.new("status map must cover the failure domain once with distinct positive Int32 codes")
      end

      names = variants.map do |variant|
        variant.children.map { |ref| tree.resolve(ref).name.not_nil! }.join("::")
      end
      new(domain, tags, codes, names)
    end

    def tags : Array(Int32)
      @tags.dup
    end

    def codes : Array(Int32)
      @codes.dup
    end

    def variant_names : Array(String)
      @variant_names.dup
    end

    # C identifiers use the same word spelling as the hosted frame statuses.
    def c_suffixes : Array(String)
      @variant_names.map { |name| name.split("::").map { |part| part.underscore.upcase }.join("_") }
    end

    def c_names(export_name : String) : Array(String)
      prefix = export_name.underscore.upcase
      c_suffixes.map { |suffix| "#{prefix}_#{suffix}" }
    end

    def same_mapping?(other : ScalarStatusMap) : Bool
      @domain.includes?(other.domain) && other.domain.includes?(@domain) &&
        @tags == other.tags && @codes == other.codes && @variant_names == other.variant_names
    end
  end
end
