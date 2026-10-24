require "./vault/unit"

left_unit = Vault::Unit.new(11)
right_unit = Vault::Unit.new(37)
shared_unit = right_unit

puts(shared_unit.bump(3))
puts(right_unit.bump(5))
puts(left_unit.bump(7))
