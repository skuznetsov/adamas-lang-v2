class ImplicitAttachedNamedCallProbe
  protected def inspect
    each do |entry|
      decode(key: entry)
    end
  end
end
