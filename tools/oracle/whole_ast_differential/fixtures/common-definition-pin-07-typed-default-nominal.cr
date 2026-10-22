class Probe
  def increment(x : Int32 = 1) : Int32
    x + 1
  end
end

Probe.new.increment
