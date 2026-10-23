def probe
  receiver.wait(argument) if ready
end
