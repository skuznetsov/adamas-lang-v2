class ProbeCallTarget
  def write(value : Int32) : Int32
    build_items()[next_index()] = value
  end
end
