class NamedReceiverCallArgumentProbe
  def invoke
    target = Config
    target.configure("fast", mode: target.mode(enabled: true), attempts: 3)
  end
end
