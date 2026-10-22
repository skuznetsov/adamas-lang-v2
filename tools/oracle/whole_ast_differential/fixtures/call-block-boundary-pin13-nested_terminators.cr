class B
  def run
    if ready
      @values.each do |outer|
        if outer
          @values.each do |inner|
            inner
          end
        end
        outer
      end
    else
      0
    end
  end
end
