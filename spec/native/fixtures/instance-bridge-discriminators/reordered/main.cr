require "./north/element"
require "./south/element"

third_part = South::Element.new(31)
first_part = North::Element.new(7)
second_part = South::Element.new(19)

puts(second_part.slide(4))
puts(first_part.slide(10))
puts(third_part.slide(2))
