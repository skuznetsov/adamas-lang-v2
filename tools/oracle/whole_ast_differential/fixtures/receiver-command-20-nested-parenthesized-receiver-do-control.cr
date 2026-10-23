def probe
  consume(receiver.wait(argument)) do |item|
    item
  end
end
