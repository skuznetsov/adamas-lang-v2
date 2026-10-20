class Example
  def choose(first, second)
    result = if first
      if second
        1
      else
        2
      end
    else
      3
    end
    result
  end
end
