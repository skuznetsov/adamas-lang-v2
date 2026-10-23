class MutexWitness
  def run
    cv.value.wait pointerof(@mu)
  end
end
