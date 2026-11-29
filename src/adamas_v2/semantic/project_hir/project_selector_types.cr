require "./project_hir_primitive_authority"

module AdamasV2
  enum ProjectSelectorRefusalCode
    UnsupportedSource
    UnsupportedBody
    UnstableReceiver
    UnresolvedSelector
    InapplicableCall
    ResultMismatch
  end

  class ProjectSelectorPredicate
    getter source : ProjectHirNodeHandle
    getter binding : String
    @selectors : Array(String)
    @when_true : Array(ProjectNominalSlotView)
    @when_false : Array(ProjectNominalSlotView)

    # Keep the original single-selector constructor for existing callers.
    def initialize(source : ProjectHirNodeHandle, selector : String, binding : String,
                   when_true : Array(ProjectNominalSlotView), when_false : Array(ProjectNominalSlotView))
      initialize(source, [selector], binding, when_true, when_false)
    end

    def initialize(@source : ProjectHirNodeHandle, selectors : Array(String), @binding : String,
                   when_true : Array(ProjectNominalSlotView), when_false : Array(ProjectNominalSlotView))
      raise ArgumentError.new("a selector predicate needs at least one selector") if selectors.empty?
      @selectors = selectors.dup
      @when_true = when_true.dup
      @when_false = when_false.dup
    end

    def selector : String
      unless @selectors.size == 1
        raise ArgumentError.new("a selector predicate with multiple selectors has no singular selector")
      end
      @selectors.first
    end

    def selectors : Array(String)
      @selectors.dup
    end

    def when_true : Array(ProjectNominalSlotView)
      @when_true.dup
    end

    def when_false : Array(ProjectNominalSlotView)
      @when_false.dup
    end
  end

  class ProjectSelectorCall
    getter source : ProjectHirNodeHandle
    @alternatives : Array(ProjectNominalSlotView)

    def initialize(@source : ProjectHirNodeHandle, alternatives : Array(ProjectNominalSlotView))
      @alternatives = alternatives.dup
    end

    def alternatives : Array(ProjectNominalSlotView)
      @alternatives.dup
    end
  end

  class ProjectSelectorChecked
    getter result_type : ProjectHirPrimitiveType
    @predicates : Array(ProjectSelectorPredicate)
    @calls : Array(ProjectSelectorCall)

    def initialize(@result_type : ProjectHirPrimitiveType, predicates : Array(ProjectSelectorPredicate),
                   calls : Array(ProjectSelectorCall))
      @predicates = predicates.dup
      @calls = calls.dup
    end

    def predicates : Array(ProjectSelectorPredicate)
      @predicates.dup
    end

    def calls : Array(ProjectSelectorCall)
      @calls.dup
    end
  end

  record ProjectSelectorRefused,
    code : ProjectSelectorRefusalCode,
    message : String,
    source : ProjectHirNodeHandle? = nil,
    alternative : ProjectNominalSlotView? = nil

  alias ProjectSelectorResult = ProjectSelectorChecked | ProjectSelectorRefused

  private alias ProjectSelectorValue = ProjectHirPrimitiveType | Array(ProjectNominalSlotView)
  private alias ProjectSelectorBindings = Hash(String, ProjectSelectorValue)
end
