def probe
  consume(receiver.wait(argument)) { |item| item }
end
