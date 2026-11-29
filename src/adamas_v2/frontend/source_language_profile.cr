module AdamasV2
  enum SourceLanguageProfile
    Crystal
    ExperimentalAdamas

    def accepts_path?(path : String) : Bool
      case self
      when .crystal?             then path.ends_with?(".cr")
      when .experimental_adamas? then path.ends_with?(".adm")
      else                            false
      end
    end
  end
end
