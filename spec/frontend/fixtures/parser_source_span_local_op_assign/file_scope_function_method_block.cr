top_value = 6
top_value+=2
top_value -= 1
top_value *= 3

def top_level_update(seed : Int32) : Int32
  current = seed
  current += 1
  current -= 2
  current *= 3
  nested = (current += 4)
  if nested > 0
    nested += 1
  else
    nested -= 1
  end
  while nested < 20
    nested += 1
  end
  nested
end

class LocalOpAssignOwner
  def update(seed : Int32) : Int32
    current = seed
    current += 1
    current -= 1
    current *= 2
    block_owner do |block_local|
      block_local += 1
    end
    current
  end

  private def self.update_private(seed : Int32) : Int32
    current = seed
    current += 1
    current
  end
end
