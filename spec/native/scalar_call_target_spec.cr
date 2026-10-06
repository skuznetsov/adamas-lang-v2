require "spec"
require "../../src/adamas_v2/native/scalar_call_target"

describe AdamasV2::ScalarCallTarget do
  it "keeps function and nominal-method slot zero in distinct target lanes" do
    function_owner = AdamasV2::FunctionProgramOwner.issue
    method_owner = AdamasV2::NominalStaticMethodTableOwner.issue
    function_ref = AdamasV2::FunctionRef.new(function_owner, 0_i64)
    method_ref = AdamasV2::NominalStaticMethodRef.issue(method_owner, 0_i64)

    AdamasV2::FunctionRef.new(function_owner, 0_i64).validate_for!(function_owner, 1_i64)
    method_ref.validate_for!(method_owner, 1_i64)

    function_target = AdamasV2::ScalarCallTarget.new(function_ref)
    method_target = AdamasV2::ScalarCallTarget.new(method_ref)

    function_target.function?.should be_true
    function_target.nominal_static_method?.should be_false
    function_target.function_ref.should eq(function_ref)
    function_target.nominal_static_method_ref.should be_nil

    method_target.function?.should be_false
    method_target.nominal_static_method?.should be_true
    method_target.function_ref.should be_nil
    method_target.nominal_static_method_ref.should eq(method_ref)

    function_target.should_not eq(method_target)
    method_target.reference.should be_a(AdamasV2::NominalStaticMethodRef)
  end

  it "rejects a nominal-method reference from another table owner before lookup" do
    expected_owner = AdamasV2::NominalStaticMethodTableOwner.issue
    foreign_owner = AdamasV2::NominalStaticMethodTableOwner.issue
    reference = AdamasV2::NominalStaticMethodRef.issue(foreign_owner, 0_i64)

    expect_raises(AdamasV2::NominalStaticMethodRef::OwnerMismatchError) do
      reference.validate_for!(expected_owner, 1_i64)
    end
  end

  it "rejects negative, empty-table, past-end, and maximum nominal slots" do
    owner = AdamasV2::NominalStaticMethodTableOwner.issue

    {-1_i64, 1_i64, Int64::MAX}.each do |slot|
      reference = AdamasV2::NominalStaticMethodRef.issue(owner, slot)
      expect_raises(AdamasV2::NominalStaticMethodRef::InvalidIndexError) do
        reference.validate_for!(owner, 1_i64)
      end
    end

    empty_table_ref = AdamasV2::NominalStaticMethodRef.issue(owner, 0_i64)
    expect_raises(AdamasV2::NominalStaticMethodRef::InvalidIndexError) do
      empty_table_ref.validate_for!(owner, 0_i64)
    end
  end

  it "preserves existing function owner and bounds checks on its lane" do
    owner = AdamasV2::FunctionProgramOwner.issue
    foreign = AdamasV2::FunctionProgramOwner.issue

    expect_raises(AdamasV2::FunctionRef::OwnerMismatchError) do
      AdamasV2::FunctionRef.new(foreign, 0_i64).validate_for!(owner, 1_i64)
    end

    {-1_i64, 1_i64, Int64::MAX}.each do |slot|
      expect_raises(AdamasV2::FunctionRef::InvalidIndexError) do
        AdamasV2::FunctionRef.new(owner, slot).validate_for!(owner, 1_i64)
      end
    end

    AdamasV2::FunctionRef.new(owner, 0_i64).validate_for!(owner, 1_i64)
    expect_raises(AdamasV2::FunctionRef::InvalidIndexError) do
      AdamasV2::FunctionRef.new(owner, 0_i64).validate_for!(owner, 0_i64)
    end
  end
end
