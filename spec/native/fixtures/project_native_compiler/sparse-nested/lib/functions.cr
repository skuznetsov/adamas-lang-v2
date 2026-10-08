def ignored_first(value : Int32) : Int32
  value + 100
end

def choose_later(value : Int32) : Int32
  finish(value)
end

def finish(value : Int32) : Int32
  value + 2
end
