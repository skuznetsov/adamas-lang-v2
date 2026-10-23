def probe
  receiver.wait(argument) do |item|
    item
  end
end
