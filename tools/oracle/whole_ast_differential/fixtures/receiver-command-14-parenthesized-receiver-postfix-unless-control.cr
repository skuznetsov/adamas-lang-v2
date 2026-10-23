def probe
  receiver.wait(argument) unless ready
end
