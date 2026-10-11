class VisibilityCaseProbe
  private def private_choose(value : Int32) : Int32
    case value
    when 0
      case value
      when 1
        11
      else
        12
      end
    else
      20
    end
    30
  end

  protected def protected_choose(value : Int32) : Int32
    case value
    when 1
      40
    else
      50
    end
  end
end
