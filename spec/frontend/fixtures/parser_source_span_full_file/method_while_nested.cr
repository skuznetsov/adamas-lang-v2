class MethodWhileNestedPin
  def run
    i = 0
    while i < 2
      if i == 0
        while false
          i = i + 1
        end
      end
      i = i + 1
    end
    i
  end
end
