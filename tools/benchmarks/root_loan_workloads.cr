# Source workloads for the native-instance root-loan planner.
# Each group keeps all four results alive until construction is complete.
module RootLoanWorkloads
  def self.source(family : String, groups : Int32) : String
    raise ArgumentError.new("groups must be positive") unless groups > 0
    unless {"chain", "fragmented", "striped"}.includes?(family)
      raise ArgumentError.new("unknown root-loan workload: #{family}")
    end

    String.build do |io|
      io << <<-CRYSTAL
      class Node
        def initialize(@value : ::Int32)
          @link = self
        end

        def replace(other : ::Node, unused : ::Int32) : ::Int32
          @link = other
          17
        end

        def link(unused : ::Int32) : ::Node
          @link
        end

        def step(delta : ::Int32) : ::Int32
          @value = @value + delta
          @value
        end

        def read(delta : ::Int32) : ::Int32
          @value + delta
        end

      CRYSTAL
      io << '\n'
      { {"wide", 8}, {"middle", 4}, {"pick", 2} }.each do |name, count|
        io << "  def #{name}(flag : ::Int32) : ::Node\n"
        count.times { |i| io << "    n#{i} = ::Node.new(#{i + 10})\n" }
        if family == "striped" && count > 2
          # Alternate the two arms in allocation order. Every dropped slot
          # is isolated by a retained slot, so no width-2 loan can fit.
          2.times do |arm|
            (count // 2 - 1).times do |offset|
              from = arm + 2 * offset
              io << "    n#{from}.replace(n#{from + 2}, 0)\n"
            end
          end
          io << "    if flag > 0\n      n0\n    else\n      n1\n    end\n"
        elsif family == "fragmented" && count == 8
          # Each arm retains two pairs separated in allocation order by
          # the other arm's pairs. The two free islands cannot fit width 4.
          { {0, 1}, {1, 4}, {4, 5}, {2, 3}, {3, 6}, {6, 7} }.each do |edge|
            io << "    n#{edge[0]}.replace(n#{edge[1]}, 0)\n"
          end
          io << "    if flag > 0\n      n0\n    else\n      n2\n    end\n"
        else
          half = count // 2
          2.times do |arm|
            start = arm * half
            (half - 1).times { |offset| io << "    n#{start + offset}.replace(n#{start + offset + 1}, 0)\n" }
          end
          io << "    if flag > 0\n      n0\n    else\n      n#{half}\n    end\n"
        end
        io << "  end\n"
      end
      io << "end\nowner = Node.new(1)\n"
      groups.times do |i|
        io << "a#{i} = owner.wide(#{i})\nb#{i} = owner.middle(#{i})\nc#{i} = owner.pick(#{i})\nd#{i} = Node.new(99)\n"
      end
      groups.times do |i|
        io << "puts(d#{i}.read(1))\nputs(c#{i}.read(1))\nputs(b#{i}.read(1))\nputs(a#{i}.read(1))\n"
      end
      io << "puts(owner.read(1))\n"
    end
  end
end
