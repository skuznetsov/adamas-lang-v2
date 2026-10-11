class NamedDirectCallArgumentProbe
  def invoke
    decode(
      "payload",
      enabled:
        true,
      retries: 3,
      nested: decorate(quoted: "ok"),
    )
  end
end
