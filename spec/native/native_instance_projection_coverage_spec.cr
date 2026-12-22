require "../spec_helper"

module AdamasV2::NativeInstanceOptimizationSchedule
  # Exercise the private proof geometry without exposing a production API.
  private class ProjectionEquivalence
    def check_coverage_for_spec(proofs, scope)
      {covered?(proofs, scope), @remaining}
    end

    def self.coverage_for_spec(boxes : Array(Array(Tuple(Int64, Int64))), query : Array(Tuple(Int64, Int64)), budget : Int32)
      checker = new(budget)
      proofs = boxes.map do |box|
        bounds = Scope.new(Range.new)
        box.each_with_index { |pair, axis| bounds[axis] = Range.new(pair[0], pair[1]) }
        BranchProof.new(bounds, bounds.dup)
      end
      scope = Scope.new(Range.new)
      query.each_with_index { |pair, axis| scope[axis] = Range.new(pair[0], pair[1]) }
      checker.check_coverage_for_spec(proofs, scope)
    end
  end

  def self.projection_coverage_for_spec(boxes, query, budget = ProjectNativeInstanceLinkStates::MAX_TRANSFER_VISITS)
    ProjectionEquivalence.coverage_for_spec(boxes, query, budget)
  end
end

describe "native instance projection proof coverage" do
  it "covers shuffled signed intervals and rejects a one-value hole" do
    min = Int32::MIN.to_i64
    max = Int32::MAX.to_i64
    whole = [{min - 1, max}]
    boxes = [[{max - 1, max}], [{min - 1, min}], [{min, max - 1}]]
    AdamasV2::NativeInstanceOptimizationSchedule.projection_coverage_for_spec(boxes, whole)[0].should be_true
    boxes[2] = [{min, max - 2}]
    AdamasV2::NativeInstanceOptimizationSchedule.projection_coverage_for_spec(boxes, whole)[0].should be_false
  end

  it "preserves correlations across a pinwheel tiling" do
    lo = Int32::MIN.to_i64 - 1
    hi = Int32::MAX.to_i64
    l = {lo, 0_i64}
    m = {0_i64, 1_i64}
    h = {1_i64, hi}
    lm = {lo, 1_i64}
    mh = {0_i64, hi}
    boxes = [[lm, h], [h, mh], [mh, l], [l, lm], [m, m]]
    whole = [{lo, hi}, {lo, hi}]
    AdamasV2::NativeInstanceOptimizationSchedule.projection_coverage_for_spec(boxes, whole)[0].should be_true
    boxes.pop
    AdamasV2::NativeInstanceOptimizationSchedule.projection_coverage_for_spec(boxes, whole)[0].should be_false
  end

  it "rejects an unfinished proof when the visit budget is exhausted" do
    boxes = [[{0_i64, 1_i64}], [{1_i64, 2_i64}]]
    query = [{0_i64, 2_i64}]
    AdamasV2::NativeInstanceOptimizationSchedule.projection_coverage_for_spec(boxes, query, 0)[0].should be_false
    AdamasV2::NativeInstanceOptimizationSchedule.projection_coverage_for_spec(boxes, query, 2).should eq({false, 0})
    AdamasV2::NativeInstanceOptimizationSchedule.projection_coverage_for_spec(boxes, query, 3).should eq({true, 0})
  end

  it "agrees with integer enumeration for overlapping boxes and subqueries" do
    l = {-2_i64, -1_i64}
    m = {-1_i64, 0_i64}
    h = {0_i64, 1_i64}
    lm = {-2_i64, 0_i64}
    mh = {-1_i64, 1_i64}
    all = {-2_i64, 1_i64}
    candidates = [[lm, mh], [mh, lm], [l, all], [all, h],
                  [h, mh], [mh, h], [lm, l], [m, all]]
    intervals = [l, m, h, lm, mh, all]
    (0...256).each do |mask|
      boxes = candidates.each_with_index.compact_map { |box, i| box if (mask & (1 << i)) != 0 }.to_a
      intervals.each do |x|
        intervals.each do |y|
          expected = (-1..1).all? do |a|
            (-1..1).all? do |b|
              next true unless x[0] < a <= x[1] && y[0] < b <= y[1]
              boxes.any? { |box| box[0][0] < a <= box[0][1] && box[1][0] < b <= box[1][1] }
            end
          end
          AdamasV2::NativeInstanceOptimizationSchedule.projection_coverage_for_spec(boxes, [x, y])[0].should eq(expected)
        end
      end
    end
  end
end
