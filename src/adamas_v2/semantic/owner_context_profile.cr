module AdamasV2
  enum NativeSemanticProfile
    NativeDefaultProfileV1
  end

  struct OwnerContextRootRegistration
    @name : String
    @kind : String
    @alias : Bool

    def initialize(name : String, kind : String, @alias : Bool)
      @name = name.dup
      @kind = kind.dup
    end

    def name : String
      @name.dup
    end

    def kind : String
      @kind.dup
    end

    def is_alias? : Bool
      @alias
    end
  end

  private class OwnerContextRootCatalog
    def self.rows : Array(Tuple(String, String, Bool))
      [
        {"$Slice:0", "Crystal::Const", false},
        {"$Slice:1", "Crystal::Const", false},
        {"ARGC_UNSAFE", "Crystal::Const", false},
        {"ARGF", "Crystal::Const", false},
        {"ARGV", "Crystal::Const", false},
        {"ARGV_UNSAFE", "Crystal::Const", false},
        {"AlwaysInline", "Crystal::AnnotationType", false},
        {"ArgumentError", "Crystal::NonGenericClassType", false},
        {"Array", "Crystal::GenericClassType", false},
        {"Atomic", "Crystal::GenericClassType", false},
        {"Base64", "Crystal::NonGenericModuleType", false},
        {"Bool", "Crystal::BoolType", false},
        {"Box", "Crystal::GenericClassType", false},
        {"Bytes", "Crystal::AliasType", true},
        {"CallConvention", "Crystal::AnnotationType", false},
        {"Channel", "Crystal::GenericClassType", false},
        {"Char", "Crystal::CharType", false},
        {"Class", "Crystal::MetaclassType", false},
        {"Comparable", "Crystal::GenericModuleType", false},
        {"Crystal", "Crystal::NonGenericModuleType", false},
        {"Deprecated", "Crystal::AnnotationType", false},
        {"Deque", "Crystal::GenericClassType", false},
        {"Dir", "Crystal::NonGenericClassType", false},
        {"DivisionByZeroError", "Crystal::NonGenericClassType", false},
        {"ENV", "Crystal::NonGenericModuleType", false},
        {"EOL", "Crystal::Const", false},
        {"Enum", "Crystal::NonGenericClassType", false},
        {"Enumerable", "Crystal::GenericModuleType", false},
        {"Errno", "Crystal::EnumType", false},
        {"Exception", "Crystal::NonGenericClassType", false},
        {"Experimental", "Crystal::AnnotationType", false},
        {"Extern", "Crystal::AnnotationType", false},
        {"Fiber", "Crystal::NonGenericClassType", false},
        {"File", "Crystal::NonGenericClassType", false},
        {"Flags", "Crystal::AnnotationType", false},
        {"Float", "Crystal::NonGenericClassType", false},
        {"Float32", "Crystal::FloatType", false},
        {"Float64", "Crystal::FloatType", false},
        {"GC", "Crystal::NonGenericModuleType", false},
        {"Hash", "Crystal::GenericClassType", false},
        {"IO", "Crystal::NonGenericClassType", false},
        {"IndexError", "Crystal::NonGenericClassType", false},
        {"Indexable", "Crystal::GenericModuleType", false},
        {"Int", "Crystal::NonGenericClassType", false},
        {"Int128", "Crystal::IntegerType", false},
        {"Int16", "Crystal::IntegerType", false},
        {"Int32", "Crystal::IntegerType", false},
        {"Int64", "Crystal::IntegerType", false},
        {"Int8", "Crystal::IntegerType", false},
        {"Intrinsics", "Crystal::NonGenericModuleType", false},
        {"InvalidByteSequenceError", "Crystal::NonGenericClassType", false},
        {"Iterable", "Crystal::GenericModuleType", false},
        {"Iterator", "Crystal::GenericModuleType", false},
        {"KeyError", "Crystal::NonGenericClassType", false},
        {"LLVM", "Crystal::NonGenericModuleType", false},
        {"LibC", "Crystal::LibType", false},
        {"LibCrystalMain", "Crystal::LibType", false},
        {"LibGC", "Crystal::LibType", false},
        {"LibIntrinsics", "Crystal::LibType", false},
        {"LibM", "Crystal::LibType", false},
        {"LibPCRE2", "Crystal::LibType", false},
        {"LibUnwind", "Crystal::LibType", false},
        {"Link", "Crystal::AnnotationType", false},
        {"Math", "Crystal::NonGenericModuleType", false},
        {"Mutex", "Crystal::AliasType", true},
        {"Naked", "Crystal::AnnotationType", false},
        {"NamedTuple", "Crystal::NamedTupleType", false},
        {"Nil", "Crystal::NilType", false},
        {"NilAssertionError", "Crystal::NonGenericClassType", false},
        {"NoInline", "Crystal::AnnotationType", false},
        {"NoReturn", "Crystal::NoReturnType", false},
        {"NotImplementedError", "Crystal::NonGenericClassType", false},
        {"Number", "Crystal::NonGenericClassType", false},
        {"Object", "Crystal::NonGenericClassType", false},
        {"OverflowError", "Crystal::NonGenericClassType", false},
        {"PROGRAM_NAME", "Crystal::Const", false},
        {"Packed", "Crystal::AnnotationType", false},
        {"Path", "Crystal::NonGenericClassType", false},
        {"Pointer", "Crystal::PointerType", false},
        {"PrettyPrint", "Crystal::NonGenericClassType", false},
        {"Primitive", "Crystal::AnnotationType", false},
        {"Proc", "Crystal::ProcType", false},
        {"Process", "Crystal::NonGenericClassType", false},
        {"Raises", "Crystal::AnnotationType", false},
        {"Random", "Crystal::NonGenericModuleType", false},
        {"Range", "Crystal::GenericClassType", false},
        {"Reference", "Crystal::NonGenericClassType", false},
        {"ReferenceStorage", "Crystal::GenericReferenceStorageType", false},
        {"Regex", "Crystal::NonGenericClassType", false},
        {"ReturnsTwice", "Crystal::AnnotationType", false},
        {"RuntimeError", "Crystal::NonGenericClassType", false},
        {"STDERR", "Crystal::Const", false},
        {"STDIN", "Crystal::Const", false},
        {"STDOUT", "Crystal::Const", false},
        {"Set", "Crystal::GenericClassType", false},
        {"Signal", "Crystal::EnumType", false},
        {"Slice", "Crystal::GenericClassType", false},
        {"StaticArray", "Crystal::StaticArrayType", false},
        {"Steppable", "Crystal::NonGenericModuleType", false},
        {"String", "Crystal::NonGenericClassType", false},
        {"Struct", "Crystal::NonGenericClassType", false},
        {"Symbol", "Crystal::SymbolType", false},
        {"Sync", "Crystal::NonGenericModuleType", false},
        {"System", "Crystal::NonGenericModuleType", false},
        {"SystemError", "Crystal::NonGenericModuleType", false},
        {"TargetFeature", "Crystal::AnnotationType", false},
        {"Termios", "Crystal::NonGenericModuleType", false},
        {"Thread", "Crystal::NonGenericClassType", false},
        {"ThreadLocal", "Crystal::AnnotationType", false},
        {"Time", "Crystal::NonGenericClassType", false},
        {"Tuple", "Crystal::TupleType", false},
        {"TypeCastError", "Crystal::NonGenericClassType", false},
        {"UInt128", "Crystal::IntegerType", false},
        {"UInt16", "Crystal::IntegerType", false},
        {"UInt32", "Crystal::IntegerType", false},
        {"UInt64", "Crystal::IntegerType", false},
        {"UInt8", "Crystal::IntegerType", false},
        {"Unicode", "Crystal::NonGenericModuleType", false},
        {"Union", "Crystal::GenericUnionType", false},
        {"VaList", "Crystal::NonGenericClassType", false},
        {"Value", "Crystal::NonGenericClassType", false},
        {"Void", "Crystal::VoidType", false},
        {"WasiError", "Crystal::EnumType", false},
        {"WinError", "Crystal::EnumType", false},
      ] of Tuple(String, String, Bool)
    end
  end

  module OwnerContextProfile
    PROFILE                              = NativeSemanticProfile::NativeDefaultProfileV1
    ROOT_REGISTRATION_COUNT              = 124
    SOURCE_ARTIFACT_SHA256               = "e7ad6d1a7151f83ad4268eed1aaf5e4129d2dd1034cf0a5327d349b5974e5898"
    PIN_COMMIT                           = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
    PIN_BINARY_SHA256                    = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"
    PIN_SOURCE_FINGERPRINT               = "d95e6e459d8d93fa75db3909abf8971c93ed6357a08dbc16a614ff919e9bac28"
    CAPTURE_RECORD_SHA256                = "3e60970961f8ba22f484de7d9b48841490035332f445c3f9b288b436e820d792"
    CAPTURE_RESULT_SHA256                = "2edbced22590bdc32edc448769098e259392a64ef288c27afc20146b2c3da0a6"
    CONTEXT_CAPTURE_RECORD_SHA256        = "b16dca31434f438c25fb9b72fadbc54aa6b959a5df586eae7994eb7f282dfc9f"
    CONTEXT_CAPTURE_RESULT_SHA256        = "2ee1991fbecda89fe86ee64827734fb96c72cc369702373c21cde29e4fa8d2ca"
    CONTEXT_VALIDATOR_SHA256             = "ac5e4fab1df23a33d9c88784826aed88de41f741a1548866b18e1c664aa4f1c8"
    CONTEXT_VALIDATOR_MUTATIONS_REJECTED = 66

    def self.root_registrations : Array(OwnerContextRootRegistration)
      OwnerContextRootCatalog.rows.map { |row| OwnerContextRootRegistration.new(row[0], row[1], row[2]) }
    end

    def self.root_registration(name : String) : OwnerContextRootRegistration?
      row = OwnerContextRootCatalog.rows.find { |entry| entry[0] == name }
      row.try { |entry| OwnerContextRootRegistration.new(entry[0], entry[1], entry[2]) }
    end

    def self.collides_with_root?(name : String) : Bool
      OwnerContextRootCatalog.rows.any? { |entry| entry[0] == name }
    end
  end
end
