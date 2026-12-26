require "spec"
require "file_utils"
require "json"
require "random/secure"
require "../../src/adamas_v2/native/project_native_instance_layout"
require "../support/toolchain_manifest"

private def native_target_manifest_path : String
  AdamasV2::SpecSupport.toolchain_manifest_path
end

private def with_native_target_manifest_copy(label : String, &block : String ->) : Nil
  root = File.join(
    Dir.tempdir,
    "adamas-native-target-facts-#{Process.pid}-#{Random::Secure.rand(UInt64).to_s(16)}"
  )
  Dir.mkdir(root, 0o700)
  path = File.join(root, "#{label}.json")
  File.write(path, File.read(native_target_manifest_path))
  begin
    yield path
  ensure
    FileUtils.rm_rf(root)
  end
end

private def rewrite_native_target_manifest(path : String, &block : JSON::Any ->) : Nil
  document = JSON.parse(File.read(path))
  yield document
  File.write(path, document.to_json)
end

module AdamasV2
  class SpoofedNativeTargetFacts < NativeTargetFacts
    def initialize
      @manifest_path = ""
      @manifest_sha256 = ""
      @declared_target = ""
      @normalized_llvm_triple = ""
      @llvm_data_layout = ""
      @minimum_macos_version = ""
      @sdk_path = ""
      @sdk_version = ""
      @sdk_settings_path = ""
      @sdk_settings_sha256 = ""
      @sdk_tapi_path = ""
      @sdk_tapi_sha256 = ""
      @sdk_digest_sha256 = ""
      @llvm_version = ""
      @clang_path = ""
      @clang_sha256 = ""
      @llvm_library_path = ""
      @llvm_library_sha256 = ""
      @target_key_sha256 = ""
    end

    def assert_current! : Nil
    end
  end
end

describe AdamasV2::ProjectNativeInstanceLayout do
  it "binds target facts to pinned Clang and LLVM TargetData and measures mixed fields" do
    target = AdamasV2::NativeTargetFacts.load(native_target_manifest_path)
    target.declared_target.should eq("aarch64-apple-darwin25.6.0")
    target.normalized_llvm_triple.should eq("arm64-apple-macosx26.0.0")
    target.llvm_data_layout.should eq("e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32")
    target.target_key_sha256.size.should eq(64)
    target.sdk_digest_sha256.size.should eq(64)

    two_fields = AdamasV2::ProjectNativeInstanceLayout.query(
      target,
      [
        AdamasV2::NativeInstanceFieldCarrier::Bool,
        AdamasV2::NativeInstanceFieldCarrier::Int32,
      ]
    )
    two_fields.size_bytes.should eq(12_u64)
    two_fields.alignment_bytes.should eq(4_u32)
    two_fields.header_offset_bytes.should eq(0_u64)
    two_fields.header_alignment_bytes.should eq(4_u32)
    two_fields.field_offsets_bytes.should eq([4_u64, 8_u64])
    two_fields.field_alignment_bytes.should eq([1_u32, 4_u32])
    two_fields.field_carriers.should eq([
      AdamasV2::NativeInstanceFieldCarrier::Bool,
      AdamasV2::NativeInstanceFieldCarrier::Int32,
    ])
    two_fields.target_key_sha256.should eq(target.target_key_sha256)
    two_fields.representation_profile_sha256.size.should eq(64)

    three_fields = AdamasV2::ProjectNativeInstanceLayout.query(
      target,
      [
        AdamasV2::NativeInstanceFieldCarrier::Bool,
        AdamasV2::NativeInstanceFieldCarrier::Int32,
        AdamasV2::NativeInstanceFieldCarrier::Bool,
      ]
    )
    three_fields.size_bytes.should eq(16_u64)
    three_fields.alignment_bytes.should eq(4_u32)
    three_fields.field_offsets_bytes.should eq([4_u64, 8_u64, 12_u64])
    three_fields.field_alignment_bytes.should eq([1_u32, 4_u32, 1_u32])

    header_only = AdamasV2::ProjectNativeInstanceLayout.query(
      target,
      [] of AdamasV2::NativeInstanceFieldCarrier,
    )
    header_only.size_bytes.should eq(4_u64)
    header_only.alignment_bytes.should eq(4_u32)
    header_only.header_offset_bytes.should eq(0_u64)
    header_only.field_offsets_bytes.should be_empty

    8.times do |index|
      carriers = if index.even?
                   [AdamasV2::NativeInstanceFieldCarrier::Bool, AdamasV2::NativeInstanceFieldCarrier::Int32]
                 else
                   [AdamasV2::NativeInstanceFieldCarrier::Int32, AdamasV2::NativeInstanceFieldCarrier::Bool]
                 end
      repeated = AdamasV2::ProjectNativeInstanceLayout.query(target, carriers)
      repeated.alignment_bytes.should eq(4_u32)
      repeated.field_offsets_bytes.should eq([4_u64, 8_u64])
    end

    offsets = two_fields.field_offsets_bytes
    offsets.clear
    two_fields.field_offsets_bytes.should eq([4_u64, 8_u64])
    carriers = two_fields.field_carriers
    carriers.clear
    two_fields.field_carriers.size.should eq(2)
  end

  it "measures a strong reference field with the pinned pointer layout" do
    target = AdamasV2::NativeTargetFacts.load(native_target_manifest_path)
    reference_field = AdamasV2::ProjectNativeInstanceLayout.query(
      target,
      [AdamasV2::NativeInstanceFieldCarrier::Reference],
    )

    reference_field.size_bytes.should eq(16_u64)
    reference_field.alignment_bytes.should eq(8_u32)
    reference_field.header_offset_bytes.should eq(0_u64)
    reference_field.header_alignment_bytes.should eq(4_u32)
    reference_field.field_offsets_bytes.should eq([8_u64])
    reference_field.field_size_bytes.should eq([8_u64])
    reference_field.field_alignment_bytes.should eq([8_u32])
    reference_field.field_carriers.should eq([AdamasV2::NativeInstanceFieldCarrier::Reference])
    reference_field.representation_profile_sha256.size.should eq(64)
  end

  it "measures inline Int32 arrays and requires one length for each" do
    target = AdamasV2::NativeTargetFacts.load(native_target_manifest_path)
    query = ->(lengths : Array(Int32)) do
      AdamasV2::ProjectNativeInstanceLayout.query(target, [
        AdamasV2::NativeInstanceFieldCarrier::Int32Array,
        AdamasV2::NativeInstanceFieldCarrier::Bool,
        AdamasV2::NativeInstanceFieldCarrier::Int32Array,
        AdamasV2::NativeInstanceFieldCarrier::Reference,
      ], lengths)
    end
    layout = query.call([3, 1])
    layout.array_lengths.should eq([3, 1])
    layout.field_offsets_bytes.should eq([4_u64, 16_u64, 20_u64, 24_u64])
    layout.field_size_bytes.should eq([12_u64, 1_u64, 4_u64, 8_u64])
    layout.field_alignment_bytes.should eq([4_u32, 1_u32, 4_u32, 8_u32])
    layout.size_bytes.should eq(32_u64)
    layout.alignment_bytes.should eq(8_u32)
    query.call([4, 1]).size_bytes.should eq(40_u64)
    query.call([1, 3]).representation_profile_sha256.should_not eq(layout.representation_profile_sha256)

    [[] of Int32, [3], [3, 1, 1], [0, 1], [3, -1]].each do |lengths|
      error = expect_raises(AdamasV2::NativeTargetFactsError) { query.call(lengths) }
      error.message.not_nil!.should contain("each native instance array carrier needs one positive length")
    end
  end

  it "rejects invalid enum values instead of treating them as Int32" do
    target = AdamasV2::NativeTargetFacts.load(native_target_manifest_path)
    invalid = AdamasV2::NativeInstanceFieldCarrier.new(99)
    error = expect_raises(AdamasV2::NativeTargetFactsError) do
      AdamasV2::ProjectNativeInstanceLayout.query(target, [invalid])
    end
    error.message.not_nil!.should contain("unsupported native instance field carrier")
  end

  it "rejects a subclass that overrides facts freshness checks" do
    forged = AdamasV2::SpoofedNativeTargetFacts.new
    error = expect_raises(AdamasV2::NativeTargetFactsError) do
      AdamasV2::ProjectNativeInstanceLayout.query(forged, [] of AdamasV2::NativeInstanceFieldCarrier)
    end
    error.message.not_nil!.should contain("facts issued by NativeTargetFacts.load")
  end

  it "rejects a manifest target whose fresh Clang triple does not match the declared canonical triple" do
    with_native_target_manifest_copy("target-mismatch") do |path|
      rewrite_native_target_manifest(path) do |document|
        document.as_h["target"] = JSON::Any.new("x86_64-apple-macosx26.0.0")
        arguments = document["link_arguments"].as_a
        arguments[1] = JSON::Any.new("x86_64-apple-macosx26.0.0")
      end

      error = expect_raises(AdamasV2::NativeTargetFactsError) do
        AdamasV2::NativeTargetFacts.load(path)
      end
      error.message.not_nil!.should contain("target triple differs")
    end
  end

  it "rejects a manifest DataLayout that disagrees with the pinned Clang query" do
    with_native_target_manifest_copy("layout-mismatch") do |path|
      rewrite_native_target_manifest(path) do |document|
        document["native_target_layout"].as_h["llvm_data_layout"] = JSON::Any.new("e-p:64:64")
      end

      error = expect_raises(AdamasV2::NativeTargetFactsError) do
        AdamasV2::NativeTargetFacts.load(path)
      end
      error.message.not_nil!.should contain("DataLayout differs")
    end
  end

  it "rejects an unsupported target layout extension schema" do
    with_native_target_manifest_copy("extension-schema-mismatch") do |path|
      rewrite_native_target_manifest(path) do |document|
        document["native_target_layout"].as_h["schema"] = JSON::Any.new(2_i64)
      end

      error = expect_raises(AdamasV2::NativeTargetFactsError) do
        AdamasV2::NativeTargetFacts.load(path)
      end
      error.message.not_nil!.should contain("unsupported native target layout extension schema")
    end
  end

  it "rejects a changed pinned LLVM library digest before loading it" do
    with_native_target_manifest_copy("llvm-hash-mismatch") do |path|
      rewrite_native_target_manifest(path) do |document|
        input = document["link_inputs"].as_a.find do |candidate|
          candidate["name"].as_s == "LLVM shared library"
        end.not_nil!
        input.as_h["sha256"] = JSON::Any.new("0" * 64)
      end

      error = expect_raises(AdamasV2::NativeTargetFactsError) do
        AdamasV2::NativeTargetFacts.load(path)
      end
      error.message.not_nil!.should contain("pinned LLVM shared library hash differs")
    end
  end

  it "rejects a deployment minimum whose canonical Clang triple changes" do
    with_native_target_manifest_copy("minimum-mismatch") do |path|
      rewrite_native_target_manifest(path) do |document|
        root = document.as_h
        root["minimum_macos_version"] = JSON::Any.new("26.1")
        arguments = root["link_arguments"].as_a
        arguments[4] = JSON::Any.new("-mmacosx-version-min=26.1")
        root["mach_o"].as_h["minimum_version"] = JSON::Any.new("26.1")
      end

      error = expect_raises(AdamasV2::NativeTargetFactsError) do
        AdamasV2::NativeTargetFacts.load(path)
      end
      error.message.not_nil!.should contain("target triple differs")
    end
  end

  it "rejects an SDK version that does not match its hashed SDK settings" do
    with_native_target_manifest_copy("sdk-mismatch") do |path|
      rewrite_native_target_manifest(path) do |document|
        document["sdk"].as_h["version"] = JSON::Any.new("26.4")
      end

      error = expect_raises(AdamasV2::NativeTargetFactsError) do
        AdamasV2::NativeTargetFacts.load(path)
      end
      error.message.not_nil!.should contain("SDK settings version differs")
    end
  end

  it "rejects SDK settings that do not belong to the declared SDK root" do
    with_native_target_manifest_copy("sdk-settings-path-mismatch") do |path|
      rewrite_native_target_manifest(path) do |document|
        document["sdk"].as_h["settings_path"] = JSON::Any.new(File.join(File.dirname(path), "SDKSettings.json"))
      end

      error = expect_raises(AdamasV2::NativeTargetFactsError) do
        AdamasV2::NativeTargetFacts.load(path)
      end
      error.message.not_nil!.should contain("SDK settings path does not identify")
    end
  end

  it "rejects a changed SDK TAPI digest before accepting target facts" do
    with_native_target_manifest_copy("sdk-tapi-hash-mismatch") do |path|
      rewrite_native_target_manifest(path) do |document|
        input = document["link_inputs"].as_a.find do |candidate|
          candidate["name"].as_s == "SDK libSystem TAPI stub"
        end.not_nil!
        input.as_h["sha256"] = JSON::Any.new("0" * 64)
      end

      error = expect_raises(AdamasV2::NativeTargetFactsError) do
        AdamasV2::NativeTargetFacts.load(path)
      end
      error.message.not_nil!.should contain("SDK libSystem TAPI stub hash differs")
    end
  end

  it "rejects target facts after the manifest changes" do
    with_native_target_manifest_copy("stale-facts") do |path|
      target = AdamasV2::NativeTargetFacts.load(path)
      File.write(path, File.read(path) + " ")
      error = expect_raises(AdamasV2::NativeTargetFactsError) do
        AdamasV2::ProjectNativeInstanceLayout.query(target, [] of AdamasV2::NativeInstanceFieldCarrier)
      end
      error.message.not_nil!.should contain("manifest changed")
    end
  end
end
