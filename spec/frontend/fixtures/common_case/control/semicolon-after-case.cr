class Box
  def f(value : Int32) : Int32
    if value > 0
      case value
      when 1
        2
      end; 3
    end
  end
end
