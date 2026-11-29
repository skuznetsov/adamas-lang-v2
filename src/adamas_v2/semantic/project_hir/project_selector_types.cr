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
    getter selector : String
    getter binding : String
    @when_true : Array(ProjectNominalSlotView)
    @when_false : Array(ProjectNominalSlotView)

    def initialize(@source : ProjectHirNodeHandle, @selector : String, @binding : String,
                   when_true : Array(ProjectNominalSlotView), when_false : Array(ProjectNominalSlotView))
      @when_true = when_true.dup
      @when_false = when_false.dup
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
