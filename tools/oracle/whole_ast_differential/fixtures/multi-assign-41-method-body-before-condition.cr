class Probe
  def f
    a, @b = c, c if c = 1
    c
  end
end
