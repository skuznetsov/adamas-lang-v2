def probe
  consume(receiver.wait(argument))
end
