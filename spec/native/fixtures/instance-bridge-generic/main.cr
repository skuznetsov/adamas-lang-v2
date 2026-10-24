require "./left/cell"
require "./right/cell"

first_item = Left::Cell.new(7)
second_item = Right::Cell.new(19)
third_item = Right::Cell.new(29)
alias_item = first_item

puts(third_item.shift(11) + first_item.shift(4))
puts(alias_item.shift(2) + second_item.shift(5))
