class MethodWhileCallBlockProbe
  def run
    loop do
      if true
        while false
          1
        end
      end
    end
    while false
      2
    end
  end
end
