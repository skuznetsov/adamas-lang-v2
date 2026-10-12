class Probe < Base
  def inspect(items)
    items.each do
      File.info?(items, follow_symlinks: false)
    end
  end
end
