require "./parcel"

second_package = Cabinet::Parcel.new(40)
first_package = Cabinet::Parcel.new(13)

puts(second_package.offset(2))
puts(first_package.offset(1))
