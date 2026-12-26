# Loops over Int32 array fields. The array benchmark compares them with Rust.
class Samples
  def initialize
    @items = StaticArray(::Int32, 256).new(0)
    @marks = StaticArray(::Int32, 256).new(0)
  end

  # Permute the numbers below 256. With an odd step each number occurs once.
  def fill(step : ::Int32) : ::Int32
    index = 0
    value = 1
    while 256 > index
      @items[index] = value
      value = value &+ step
      while value > 255
        value = value &- 256
      end
      index = index + 1
    end
    value
  end

  # Read in order.
  def sum(count : ::Int32) : ::Int32
    total = 0
    index = 0
    while count > index
      total = total &+ @items[index]
      index = index + 1
    end
    total
  end

  # Each read gives the next index.
  def follow(count : ::Int32) : ::Int32
    index = 0
    left = count
    while left > 0
      index = @items[index]
      left = left &- 1
    end
    index
  end

  # The values of one array are indices of the other.
  def tally(count : ::Int32) : ::Int32
    index = 0
    while count > index
      @marks[@items[index]] = @marks[@items[index]] &+ 1
      index = index + 1
    end
    @marks[0]
  end

  # Mark the multiples of each prime and count the primes below the limit.
  def primes(limit : ::Int32) : ::Int32
    clear = 0
    while limit > clear
      @marks[clear] = 0
      clear = clear + 1
    end
    found = 0
    number = 2
    while limit > number
      if 1 > @marks[number]
        found = found &+ 1
        multiple = number + number
        while limit > multiple
          @marks[multiple] = 1
          multiple = multiple + number
        end
      end
      number = number + 1
    end
    found
  end

  # Insert each value into the sorted part before it.
  def sort(count : ::Int32) : ::Int32
    sorted = 1
    while count > sorted
      value = @items[sorted]
      hole = sorted
      left = sorted
      while left > 0
        before = @items[left &- 1]
        if before > value
          @items[left] = before
          left = left &- 1
          hole = left
        else
          left = 0
        end
      end
      @items[hole] = value
      sorted = sorted + 1
    end
    @items[0]
  end
end

samples = Samples.new
puts(samples.fill(77))
puts(samples.sum(256))
puts(samples.sum(10))
puts(samples.follow(5))
puts(samples.tally(200))
puts(samples.primes(256))
puts(samples.sort(16))
puts(samples.sum(10))
puts(samples.sort(256))
puts(samples.follow(9))
puts(samples.sum(0))
