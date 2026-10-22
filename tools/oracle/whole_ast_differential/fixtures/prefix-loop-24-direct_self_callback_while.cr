module LoopTransferCallbackOwnerProbe
  def self.walk(index : Int32) : Tuple(Int32, Int32)?
    consume do
      while true
        break
      end
    end
    0
  end
end
