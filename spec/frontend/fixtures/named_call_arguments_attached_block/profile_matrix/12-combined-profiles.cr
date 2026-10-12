class UnicodeProfile
  def 名(éléments) : Bool
    éléments.each do |élément|
      résultat = File.info?(éléments, follow_symlinks: false)
    end
  end
end

class InheritedProfile < Base
  def inspect(items) : Bool
    items.each do
      File.info?(items, follow_symlinks: false)
    end
  end
end

abstract class AbstractProfile
  def inspect(items)
    items.each do
      File.info?(items, follow_symlinks: false)
    end
  end
end

class GenericProfile(T)
  def inspect(items)
    items.each do
      File.info?(items, follow_symlinks: false)
    end
  end
end

struct StructProfile
  def inspect(items)
    items.each do
      File.info?(items, follow_symlinks: false)
    end
  end
end

class ComparisonProfile
  def ==(items)
    items.each do
      File.info?(items, follow_symlinks: false)
    end
  end
end

class NoParameterReturnProfile
  def inspect : Bool
    items = Path.new(".")
    items.each do
      File.info?(items, follow_symlinks: false)
    end
  end
end
