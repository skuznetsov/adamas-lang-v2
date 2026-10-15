class ReturnWhileIndexReadFiveRoutesProbe
  def run(samples : Array(Int32), cursor : Int32, bound : Int32, selector : Int32, assignment_index : Int32, result_index : Int32, branch_index : Int32) : Int32
    while cursor < samples[bound]
      if samples[selector] == 1
        marker = samples[assignment_index]
        if marker > 0
          return samples[result_index]
        elsif samples[branch_index] > 0
          marker += 1
        else
          marker = 0
        end
      end
      cursor += 1
    end
    0
  end
end
