require "digest/sha256"
require "./native_target_facts"

module AdamasV2
  # Exact TargetData layout for an instance with the pinned i32 type-id header.
  # Offsets and alignments are in bytes and come from LLVM's TargetData API.
  struct ProjectNativeInstanceLayout
    @target_key_sha256 : String
    @representation_profile_sha256 : String
    @field_carriers : Array(NativeInstanceFieldCarrier)
    @array_lengths : Array(Int32)
    @size_bytes : UInt64
    @alignment_bytes : UInt32
    @header_offset_bytes : UInt64
    @header_alignment_bytes : UInt32
    @field_offsets_bytes : Array(UInt64)
    @field_size_bytes : Array(UInt64)
    @field_alignment_bytes : Array(UInt32)

    private def initialize(
      target_key_sha256 : String,
      representation_profile_sha256 : String,
      field_carriers : Array(NativeInstanceFieldCarrier),
      array_lengths : Array(Int32),
      size_bytes : UInt64,
      alignment_bytes : UInt32,
      header_offset_bytes : UInt64,
      header_alignment_bytes : UInt32,
      field_offsets_bytes : Array(UInt64),
      field_size_bytes : Array(UInt64),
      field_alignment_bytes : Array(UInt32),
    )
      @target_key_sha256 = target_key_sha256.dup
      @representation_profile_sha256 = representation_profile_sha256.dup
      @field_carriers = field_carriers.dup
      @array_lengths = array_lengths.dup
      @size_bytes = size_bytes
      @alignment_bytes = alignment_bytes
      @header_offset_bytes = header_offset_bytes
      @header_alignment_bytes = header_alignment_bytes
      @field_offsets_bytes = field_offsets_bytes.dup
      @field_size_bytes = field_size_bytes.dup
      @field_alignment_bytes = field_alignment_bytes.dup
    end

    # The lengths belong to the array carriers, in field order.
    def self.query(
      target_facts : NativeTargetFacts,
      field_carriers : Array(NativeInstanceFieldCarrier),
      array_lengths : Array(Int32) = [] of Int32,
    ) : ProjectNativeInstanceLayout
      unless target_facts.class == NativeTargetFacts
        raise NativeTargetFactsError.new("instance layout query requires facts issued by NativeTargetFacts.load")
      end
      target_facts.assert_current!
      carriers = field_carriers.dup
      carriers.each do |carrier|
        case carrier
        when NativeInstanceFieldCarrier::Int32, NativeInstanceFieldCarrier::Bool, NativeInstanceFieldCarrier::Reference, NativeInstanceFieldCarrier::Int32Array
        else
          raise NativeTargetFactsError.new("unsupported native instance field carrier")
        end
      end
      lengths = array_lengths.dup
      unless lengths.size == carriers.count(&.int32_array?) && lengths.all?(&.positive?)
        raise NativeTargetFactsError.new("each native instance array carrier needs one positive length")
      end
      measured = NativeLLVMTargetData.instance_layout(
        target_facts.llvm_library_path,
        target_facts.llvm_library_sha256,
        target_facts.llvm_version,
        target_facts.normalized_llvm_triple,
        target_facts.llvm_data_layout,
        carriers,
        lengths,
      )
      new(
        target_facts.target_key_sha256,
        representation_profile(carriers, lengths),
        carriers,
        lengths,
        measured.size_bytes,
        measured.alignment_bytes,
        measured.header_offset_bytes,
        measured.header_alignment_bytes,
        measured.field_offsets_bytes,
        measured.field_size_bytes,
        measured.field_alignment_bytes,
      )
    end

    def target_key_sha256 : String
      @target_key_sha256.dup
    end

    def representation_profile_sha256 : String
      @representation_profile_sha256.dup
    end

    def field_carriers : Array(NativeInstanceFieldCarrier)
      @field_carriers.dup
    end

    def array_lengths : Array(Int32)
      @array_lengths.dup
    end

    def size_bytes : UInt64
      @size_bytes
    end

    def alignment_bytes : UInt32
      @alignment_bytes
    end

    def header_offset_bytes : UInt64
      @header_offset_bytes
    end

    def header_alignment_bytes : UInt32
      @header_alignment_bytes
    end

    def field_offsets_bytes : Array(UInt64)
      @field_offsets_bytes.dup
    end

    def field_size_bytes : Array(UInt64)
      @field_size_bytes.dup
    end

    def field_alignment_bytes : Array(UInt32)
      @field_alignment_bytes.dup
    end

    private def self.representation_profile(carriers : Array(NativeInstanceFieldCarrier), lengths : Array(Int32)) : String
      remaining = lengths.each
      field_list = carriers.map do |carrier|
        case carrier
        when NativeInstanceFieldCarrier::Int32
          "i32"
        when NativeInstanceFieldCarrier::Bool
          "i1"
        when NativeInstanceFieldCarrier::Reference
          "ptr"
        when NativeInstanceFieldCarrier::Int32Array
          "[#{remaining.next} x i32]"
        end
      end.join(",")
      Digest::SHA256.hexdigest("project-native-instance-layout-v1|header=i32|packed=false|fields=#{field_list}")
    end
  end
end
