class Probe
  def f
    @@counter += # RHS starts after comment
      [] of Int32
  end
end
