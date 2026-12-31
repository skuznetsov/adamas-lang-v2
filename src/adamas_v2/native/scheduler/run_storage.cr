module AdamasV2
  private class SchedulerProgram
    # Record actual creation sites while emitting the dispatcher. An inline
    # block (including a continuation) belongs to its enclosing activation.
    # A named worker is charged again for every edge, even on repeated calls.
    private class RunStorage
      MAX_POOL_WORDS   = 4096
      MAX_BUFFER_BYTES = MAX_POOL_WORDS * sizeof(Int32)

      private class Body
        getter workers = [] of NodeRef
        getter tasks = 0
        getter scopes = 0
        getter channels = 0
        getter words = 0
        @last_launch = -1
        @last_scope = -1
        @last_channel = -1
        @last_pool = -1

        def launch(pc : Int32, worker : NodeRef? = nil) : Nil
          @last_launch = pc
          @tasks = Math.min(64, @tasks + 1)
          @workers << worker if worker && @tasks < 64
        end

        def scope(pc : Int32) : Nil
          @last_scope = pc
          @scopes = Math.min(64, @scopes + 1)
        end

        def pool(pc : Int32, words : Int32) : Nil
          @last_pool = pc
          @words = Math.min(MAX_POOL_WORDS, @words + words)
        end

        def channel(pc : Int32, width : Int32, capacity : Int32?) : Nil
          @last_channel = pc
          @channels = Math.min(64, @channels + 1)
          # Invalid input is rejected before touching the pool. An unknown
          # operand can take any legal capacity.
          count = capacity && capacity.in?(0..64) ? capacity : 64
          pool(pc, count * width)
        end

        # The back edge includes the condition and all handler bodies.
        def loop_from(start : Int32) : Nil
          @tasks = 64 if @last_launch >= start
          @scopes = 64 if @last_scope >= start
          @channels = 64 if @last_channel >= start
          @words = MAX_POOL_WORDS if @last_pool >= start
        end
      end

      getter body = Body.new
      @workers = {} of NodeRef => Body
      @frame = 1

      def initialize
        @root = @body
      end

      def worker(ref : NodeRef) : Nil
        @workers[ref] = @body = Body.new
      end

      # Locals, packed values and parked messages share one physical width.
      def frame(words : Int32) : Nil
        @frame = Math.max(@frame, words)
      end

      # Upper-bound total creations, without relying on cancellation or
      # recycling. At most 64 activations can be expanded. A repeated launch,
      # cycle or larger tree can also repeat its descendants' pool and scope
      # demands, so restore all cumulative limits together in that case.
      private def bounds
        tasks = 1
        scopes = channels = words = 0
        pending = [@root]
        while current = pending.pop?
          tasks += current.tasks
          return {64, 64, 64, MAX_POOL_WORDS} if tasks > 64
          scopes += current.scopes
          channels += current.channels
          words += current.words
          current.workers.each { |ref| pending << @workers[ref] }
        end
        {tasks, scopes.clamp(1, 64), channels.clamp(1, 64), words.clamp(1, MAX_POOL_WORDS)}
      end

      def emit(io : IO, descriptors : Int32, mux : Bool) : Nil
        tasks, scopes, channels, words = bounds
        io << "#define AD_RUN_TASKS #{tasks}\n"
        io << "#define AD_RUN_SCOPES #{scopes}\n"
        io << "#define AD_RUN_CHANNELS #{channels}\n"
        io << "#define AD_RUN_POOL #{words}\n"
        io << "#define AD_RUN_FDS #{descriptors}\n"
        io << "#define AD_RUN_LOCALS #{mux ? Math.max(40, @frame) : @frame}\n"
      end
    end

    protected getter storage = RunStorage.new
  end
end
