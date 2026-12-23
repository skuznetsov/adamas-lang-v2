require "spec"
require "../../src/adamas_v2/native/native_instance_root_loan_index"

private alias LoanIndex = AdamasV2::NativeInstanceRootLoanIndex
private alias LoanBound = AdamasV2::NativeInstanceRootLoanIndex::Bound

describe AdamasV2::NativeInstanceRootLoanIndex do
  it "charges incompatible maxima and excludes reserved starts from the width bound" do
    index = LoanIndex.new(2) { |i| i == 0 ? LoanBound.new(4, 3) : LoanBound.new(1, 10) }
    candidates = [] of Int32?
    index.each_candidate(2, 5) { |pos| candidates << pos }
    candidates.should eq([nil])
    index[0] = LoanBound.new(4, -1)
    index.each_candidate(2, 5) { fail "a busy start still contributes width" }
    index[0] = LoanBound.new(4, 5)
    index.each_candidate(2, 5) { |pos| candidates << pos }
    candidates.should eq([nil, 0])
  end

  it "preserves linear first-fit order through reservations and reopenings" do
    random = Random.new(173_u64)
    {1, 3, 17, 65}.each do |size|
      leaves = Array.new(size) { LoanBound.new(random.rand(1..8), random.rand(0..31)) }
      index = LoanIndex.new(size) { |i| leaves[i] }
      128.times do
        at = random.rand(size)
        deadline = random.rand(2) == 0 ? -1 : random.rand(0..31)
        index[at] = leaves[at] = LoanBound.new(leaves[at].width, deadline)
        width, last = random.rand(1..8), random.rand(0..31)
        expected = (0...size).select { |i| leaves[i].width >= width && leaves[i].deadline >= last }
        actual = [] of Int32
        index.each_candidate(width, last) { |pos| actual << pos if pos }
        actual.should eq(expected)
      end
    end
  end
end
