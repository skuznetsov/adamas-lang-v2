def probe
  receiver_command_fresh = receiver.wait ready
  receiver_command_fresh
end
