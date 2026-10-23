def probe
  receiver.wait(argument) { |item| item }
end
