class Box
  def f(value : Int32) : Int32
    if value > 0
      1; if value > 1
        case value
        when 2
          3
        end
      end
    end
  end
end
