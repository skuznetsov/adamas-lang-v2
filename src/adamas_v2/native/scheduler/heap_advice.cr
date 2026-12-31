module AdamasV2
  # Live compiler evidence only. A saved bound cannot establish that a
  # particular source edit preserves the scheduler's instruction stream.
  record SchedulerHeapEdit, code : Symbol, location : SchedulerLocation,
    owner : String? = nil, later_release : SchedulerLocation? = nil,
    pc : Int32? = nil, later_pc : Int32? = nil, loop_body : SchedulerLocation? = nil

  class SchedulerHeapEvidence
    getter edits : Array(SchedulerHeapEdit)
    getter? drain_hazard : Bool
    protected getter steps : Array(String)

    def initialize(@edits, @steps, @drain_hazard)
    end

    # Allocating programs use the unfused dispatcher. Require identical
    # actions at every PC except for the specified yield/release exchange.
    def release_only?(edit : SchedulerHeapEdit, other : self) : Bool
      at = edit.pc
      return false unless edit.code == :ReleaseAtYield && at && at >= 0 && @steps[at]? && @steps.size == other.steps.size
      later = edit.later_pc
      return false if later.nil? != edit.later_release.nil?
      return false if later && (later <= at || !@steps[later]?)
      @steps.each_with_index.all? do |action, pc|
        if pc == at || pc == later
          pause = "t->pc = #{pc + 1}; "
          release = "#{pause}ad_buffer_release(r, t);"
          action == (pc == at ? pause : release) && other.steps[pc] == (pc == at ? release : pause)
        else
          action == other.steps[pc]
        end
      end
    end
  end

  private class SchedulerProgram
    # Each lexical statement list tracks its own owner. A later reference,
    # including one in a nested arm, invalidates the entire earlier window.
    private class HeapWindow
      getter name : String
      property pause : SchedulerLocation?
      property pc : Int32?
      property launch : SchedulerLocation?

      def initialize(@name)
      end

      def finish(analysis : HeapAnalysis, release : SchedulerLocation? = nil, later_pc : Int32? = nil) : Nil
        return unless start = launch
        if turn = pause
          analysis.edits << SchedulerHeapEdit.new(:ReleaseAtYield, turn, name, release, pc, later_pc)
        else
          analysis.edits << SchedulerHeapEdit.new(:ReleaseBeforeLaunch, start, name, release)
        end
      end
    end

    private def heap_mentions?(node : SyntaxNode, name : String) : Bool
      (node.kind.var? && node.name == name) || node.children.any? { |ref| heap_mentions?(@tree.resolve(ref), name) }
    end

    private def heap_window(window : HeapWindow?, node : SyntaxNode, name : String,
                            first : Int32, from : Int32) : HeapWindow?
      facts = @facts.not_nil!
      return if @frame.owned.try(&.name) != name || @frame.borrowed? || heap_mentions?(node, name)
      window ||= HeapWindow.new(name)
      if !window.launch && !window.pause && node.kind.call? && node.name == "yield_now" &&
         node.child_count == 0 && @cases.size == first + 1
        window.pause = facts.location(node)
        window.pc = first
      end
      events = @frame.heap.not_nil!.events
      if !window.launch && (from...events.size).any? { |i| events[i].is_a?(HeapLaunch) }
        window.launch = facts.location(node)
      end
      window
    end

    private def heap_loop_edit(node : SyntaxNode) : SchedulerHeapEdit?
      return if @frame.scopes.empty?
      body = children(node).last
      facts = @facts.not_nil!
      SchedulerHeapEdit.new(:DrainLoop, facts.location(node), loop_body: facts.location(body))
    end
  end
end
