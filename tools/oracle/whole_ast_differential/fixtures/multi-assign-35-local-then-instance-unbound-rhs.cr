class Probe
  def run
    a, @b = a, a
    a
    @b
  end
end
