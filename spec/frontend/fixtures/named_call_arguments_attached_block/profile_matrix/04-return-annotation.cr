class Probe
  def inspect(items) : Bool
    items.each do
      File.info?(items, follow_symlinks: false)
    end
  end
end
