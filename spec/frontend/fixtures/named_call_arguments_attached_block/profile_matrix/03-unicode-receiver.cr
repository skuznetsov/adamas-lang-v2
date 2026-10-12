class Probe
  def inspect(éléments)
    éléments.each do
      File.info?(éléments, follow_symlinks: false)
    end
  end
end
