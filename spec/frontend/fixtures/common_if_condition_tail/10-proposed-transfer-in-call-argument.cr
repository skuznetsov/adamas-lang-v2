class CommonIfTransferCallArgument
  def run(flag : Bool) : Int32
    while true
      consume(if flag
        next
      else
        0
      end)
    end
    0
  end
end
