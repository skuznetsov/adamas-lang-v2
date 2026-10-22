class H
 def run
  @items.each do |item|
   item; next_item
  end
 end
end
