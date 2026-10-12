class Probe
  def inspect(items)
    items.each do |élément|
      File.info?(items, follow_symlinks: false)
    end
  end
end
