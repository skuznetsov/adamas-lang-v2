require "digest/sha256"

lib LibC
  fun dlopen(path : UInt8*, mode : Int32) : Void*
  fun dlsym(handle : Void*, symbol : UInt8*) : Void*
  fun dlclose(handle : Void*) : Int32
end

module AdamasV2
  enum NativeInstanceFieldCarrier
    Int32
    Bool
    Reference
    Int32Array
  end

  private class NativeLLVMTargetDataError < Exception
  end

  private struct NativeLLVMInstanceLayoutFacts
    getter size_bytes : UInt64
    getter alignment_bytes : UInt32
    getter header_offset_bytes : UInt64
    getter header_alignment_bytes : UInt32
    getter field_offsets_bytes : Array(UInt64)
    getter field_size_bytes : Array(UInt64)
    getter field_alignment_bytes : Array(UInt32)

    def initialize(
      @size_bytes : UInt64,
      @alignment_bytes : UInt32,
      @header_offset_bytes : UInt64,
      @header_alignment_bytes : UInt32,
      @field_offsets_bytes : Array(UInt64),
      @field_size_bytes : Array(UInt64),
      @field_alignment_bytes : Array(UInt32),
    )
    end
  end

  private class NativeLLVMTargetData
    RTLD_NOW   = 0x2
    RTLD_LOCAL = 0x4

    CODEGEN_LEVEL_DEFAULT = 2
    RELOC_MODE_DEFAULT    = 0
    CODE_MODEL_DEFAULT    = 0

    REQUIRED_SYMBOLS = [
      "LLVMGetVersion",
      "LLVMInitializeAArch64TargetInfo",
      "LLVMInitializeAArch64Target",
      "LLVMInitializeAArch64TargetMC",
      "LLVMNormalizeTargetTriple",
      "LLVMDisposeMessage",
      "LLVMGetTargetFromTriple",
      "LLVMCreateTargetMachine",
      "LLVMDisposeTargetMachine",
      "LLVMCreateTargetDataLayout",
      "LLVMDisposeTargetData",
      "LLVMCopyStringRepOfTargetData",
      "LLVMContextCreate",
      "LLVMContextDispose",
      "LLVMInt1TypeInContext",
      "LLVMInt32TypeInContext",
      "LLVMPointerTypeInContext",
      "LLVMStructTypeInContext",
      "LLVMArrayType2",
      "LLVMABISizeOfType",
      "LLVMABIAlignmentOfType",
      "LLVMOffsetOfElement",
    ]

    private class DynamicLibrary
      @handle : Void*
      @functions : Hash(String, Void*)
      @closed : Bool

      def initialize(path : String)
        @handle = Pointer(Void).null
        @functions = {} of String => Void*
        @closed = false
        @handle = LibC.dlopen(path.to_unsafe, RTLD_NOW | RTLD_LOCAL)
        raise NativeLLVMTargetDataError.new("cannot load pinned LLVM shared library") if @handle.null?
        REQUIRED_SYMBOLS.each do |name|
          address = LibC.dlsym(@handle, name.to_unsafe)
          if address.null?
            LibC.dlclose(@handle)
            @closed = true
            @handle = Pointer(Void).null
            raise NativeLLVMTargetDataError.new("pinned LLVM is missing required symbol #{name}")
          end
          @functions[name] = address
        end
      end

      def close : Nil
        return if @closed
        @closed = true
        LibC.dlclose(@handle)
        nil
      end

      def address(name : String) : Void*
        @functions[name]
      end

      def verify_version!(expected : String) : Nil
        major = 0_u32
        minor = 0_u32
        patch = 0_u32
        Proc(UInt32*, UInt32*, UInt32*, Nil).new(address("LLVMGetVersion"), Pointer(Void).null)
          .call(pointerof(major), pointerof(minor), pointerof(patch))
        actual = "#{major}.#{minor}.#{patch}"
        unless actual == expected
          raise NativeLLVMTargetDataError.new("pinned LLVM C API version differs from the manifest: #{actual}")
        end
      end

      def initialize_aarch64_target : Nil
        Proc(Nil).new(address("LLVMInitializeAArch64TargetInfo"), Pointer(Void).null).call
        Proc(Nil).new(address("LLVMInitializeAArch64Target"), Pointer(Void).null).call
        Proc(Nil).new(address("LLVMInitializeAArch64TargetMC"), Pointer(Void).null).call
      end

      def normalize_triple(triple : String) : String
        pointer = Proc(UInt8*, UInt8*).new(address("LLVMNormalizeTargetTriple"), Pointer(Void).null)
          .call(triple.to_unsafe)
        raise NativeLLVMTargetDataError.new("LLVM returned a null normalized target triple") if pointer.null?
        begin
          String.new(pointer)
        ensure
          dispose_message(pointer.as(Void*))
        end
      end

      def target_for_triple(triple : String) : Void*
        target = Pointer(Void).null
        message = Pointer(UInt8).null
        status = Proc(UInt8*, Void**, UInt8**, Int32).new(address("LLVMGetTargetFromTriple"), Pointer(Void).null)
          .call(triple.to_unsafe, pointerof(target), pointerof(message))
        if status != 0
          detail = message.null? ? "unknown target error" : String.new(message)
          dispose_message(message.as(Void*)) unless message.null?
          raise NativeLLVMTargetDataError.new("LLVM rejected normalized target triple: #{detail}")
        end
        dispose_message(message.as(Void*)) unless message.null?
        raise NativeLLVMTargetDataError.new("LLVM returned a null target") if target.null?
        target
      end

      def create_target_machine(target : Void*, triple : String) : Void*
        machine = Proc(Void*, UInt8*, UInt8*, UInt8*, Int32, Int32, Int32, Void*)
          .new(address("LLVMCreateTargetMachine"), Pointer(Void).null)
          .call(
            target,
            triple.to_unsafe,
            "generic".to_unsafe,
            "".to_unsafe,
            CODEGEN_LEVEL_DEFAULT,
            RELOC_MODE_DEFAULT,
            CODE_MODEL_DEFAULT,
          )
        raise NativeLLVMTargetDataError.new("LLVM could not create the pinned target machine") if machine.null?
        machine
      end

      def create_target_data_layout(machine : Void*) : Void*
        data = Proc(Void*, Void*).new(address("LLVMCreateTargetDataLayout"), Pointer(Void).null).call(machine)
        raise NativeLLVMTargetDataError.new("LLVM could not create TargetData") if data.null?
        data
      end

      def data_layout(data : Void*) : String
        pointer = Proc(Void*, UInt8*).new(address("LLVMCopyStringRepOfTargetData"), Pointer(Void).null).call(data)
        raise NativeLLVMTargetDataError.new("LLVM returned a null TargetData layout") if pointer.null?
        begin
          String.new(pointer)
        ensure
          dispose_message(pointer.as(Void*))
        end
      end

      def query_instance_layout(
        data : Void*,
        field_carriers : Array(NativeInstanceFieldCarrier),
        array_lengths : Array(Int32),
      ) : NativeLLVMInstanceLayoutFacts
        context = Proc(Void*).new(address("LLVMContextCreate"), Pointer(Void).null).call
        raise NativeLLVMTargetDataError.new("LLVM could not create a type context") if context.null?
        begin
          int1 = Proc(Void*, Void*).new(address("LLVMInt1TypeInContext"), Pointer(Void).null).call(context)
          int32 = Proc(Void*, Void*).new(address("LLVMInt32TypeInContext"), Pointer(Void).null).call(context)
          pointer = Proc(Void*, UInt32, Void*).new(address("LLVMPointerTypeInContext"), Pointer(Void).null)
            .call(context, 0_u32)
          if int1.null? || int32.null? || pointer.null?
            raise NativeLLVMTargetDataError.new("LLVM could not create the required field types")
          end

          element_types = [int32]
          field_types = [] of Void*
          array_type = Proc(Void*, UInt64, Void*).new(address("LLVMArrayType2"), Pointer(Void).null)
          remaining = array_lengths.dup
          field_carriers.each do |carrier|
            field_type = case carrier
                         when NativeInstanceFieldCarrier::Int32
                           int32
                         when NativeInstanceFieldCarrier::Bool
                           int1
                         when NativeInstanceFieldCarrier::Reference
                           pointer
                         when NativeInstanceFieldCarrier::Int32Array
                           length = remaining.shift? || raise NativeLLVMTargetDataError.new("native instance array carrier has no length")
                           array_type.call(int32, length.to_u64)
                         else
                           raise NativeLLVMTargetDataError.new("unsupported native instance field carrier")
                         end
            raise NativeLLVMTargetDataError.new("LLVM could not create a field type") if field_type.null?
            field_types << field_type
            element_types << field_type
          end
          instance_type = Proc(Void*, Void**, UInt32, Int32, Void*)
            .new(address("LLVMStructTypeInContext"), Pointer(Void).null)
            .call(context, element_types.to_unsafe, element_types.size.to_u32, 0)
          raise NativeLLVMTargetDataError.new("LLVM could not create the instance struct type") if instance_type.null?

          size = Proc(Void*, Void*, UInt64).new(address("LLVMABISizeOfType"), Pointer(Void).null)
          alignment = Proc(Void*, Void*, UInt32).new(address("LLVMABIAlignmentOfType"), Pointer(Void).null)
          offset = Proc(Void*, Void*, UInt32, UInt64).new(address("LLVMOffsetOfElement"), Pointer(Void).null)

          field_offsets = [] of UInt64
          field_sizes = [] of UInt64
          field_alignments = [] of UInt32
          field_types.each_with_index do |field_type, index|
            field_offsets << offset.call(data, instance_type, (index + 1).to_u32)
            field_sizes << size.call(data, field_type)
            field_alignments << alignment.call(data, field_type)
          end
          NativeLLVMInstanceLayoutFacts.new(
            size.call(data, instance_type),
            alignment.call(data, instance_type),
            offset.call(data, instance_type, 0_u32),
            alignment.call(data, int32),
            field_offsets,
            field_sizes,
            field_alignments,
          )
        ensure
          Proc(Void*, Nil).new(address("LLVMContextDispose"), Pointer(Void).null).call(context)
        end
      end

      private def dispose_message(pointer : Void*) : Nil
        Proc(Void*, Nil).new(address("LLVMDisposeMessage"), Pointer(Void).null).call(pointer)
      end
    end

    def self.inspect_target(
      library_path : String,
      library_sha256 : String,
      expected_llvm_version : String,
      expected_triple : String,
    ) : String
      with_target_data(library_path, library_sha256, expected_llvm_version, expected_triple) do |_library, _machine, data, layout|
        layout
      end
    end

    def self.instance_layout(
      library_path : String,
      library_sha256 : String,
      expected_llvm_version : String,
      expected_triple : String,
      expected_data_layout : String,
      field_carriers : Array(NativeInstanceFieldCarrier),
      array_lengths : Array(Int32),
    ) : NativeLLVMInstanceLayoutFacts
      with_target_data(library_path, library_sha256, expected_llvm_version, expected_triple) do |library, _machine, data, layout|
        unless layout == expected_data_layout
          raise NativeLLVMTargetDataError.new("live LLVM TargetData differs from validated target facts")
        end
        library.query_instance_layout(data, field_carriers, array_lengths)
      end
    end

    private def self.with_target_data(
      library_path : String,
      library_sha256 : String,
      expected_llvm_version : String,
      expected_triple : String,
      &
    )
      actual_sha256 = sha256_file(library_path)
      unless actual_sha256 == library_sha256
        raise NativeLLVMTargetDataError.new("pinned LLVM shared library hash differs from the manifest")
      end

      library = DynamicLibrary.new(library_path)
      machine = Pointer(Void).null
      data = Pointer(Void).null
      begin
        library.verify_version!(expected_llvm_version)
        library.initialize_aarch64_target
        unless library.normalize_triple(expected_triple) == expected_triple
          raise NativeLLVMTargetDataError.new("LLVM does not preserve the pinned canonical target triple")
        end
        target = library.target_for_triple(expected_triple)
        machine = library.create_target_machine(target, expected_triple)
        data = library.create_target_data_layout(machine)
        layout = library.data_layout(data)
        yield library, machine, data, layout
      ensure
        unless data.null?
          Proc(Void*, Nil).new(library.address("LLVMDisposeTargetData"), Pointer(Void).null).call(data)
        end
        unless machine.null?
          Proc(Void*, Nil).new(library.address("LLVMDisposeTargetMachine"), Pointer(Void).null).call(machine)
        end
        library.close
      end
    end

    private def self.sha256_file(path : String) : String
      unless File.file?(path)
        raise NativeLLVMTargetDataError.new("pinned LLVM shared library is missing")
      end
      Digest::SHA256.hexdigest do |digest|
        File.open(path) do |file|
          digest.update(file)
        end
      end
    end
  end
end
