class Probe
  def inspect : Bool
    items = Path.new(".")
    items.each do
      File.info?(items, follow_symlinks: false)
    end
  end
end
