class Probe
  def self.answer(obj : Object) : Int32
    !obj.call do
      1
    end + 1
  end
end
