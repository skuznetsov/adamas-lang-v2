require "../compiler/pinned_crystal_source_environment"
require "./macro_argument_applicability"

module AdamasV2
  enum PinnedCrystalMacroLookupReceiver
    Program
    ObjectInstance
    ObjectMetaclass
    ReferenceInstance
    ReferenceMetaclass
  end

  enum PinnedCrystalMacroLookupKind
    MacroSelected
    OrdinaryDefStop
    NotFound
  end

  # The semantic identity for which the v1 macro lookup facts were extracted.
  # Backend optimization is intentionally absent: it does not change Pin's
  # source-level macro lookup profile.
  struct PinnedCrystalMacroProfileIdentity
    @crystal_version : String
    @crystal_commit : String
    @pin_binary_sha256 : String
    @target : String
    @authority_sha256 : String
    @crystal_path_sha256 : String
    @prelude : String
    @compiler_flags : Array(String)

    def initialize(
      crystal_version : String,
      crystal_commit : String,
      pin_binary_sha256 : String,
      target : String,
      authority_sha256 : String,
      crystal_path_sha256 : String,
      prelude : String,
      compiler_flags : Array(String),
    )
      @crystal_version = String.new(crystal_version.to_slice)
      @crystal_commit = String.new(crystal_commit.to_slice)
      @pin_binary_sha256 = String.new(pin_binary_sha256.to_slice)
      @target = String.new(target.to_slice)
      @authority_sha256 = String.new(authority_sha256.to_slice)
      @crystal_path_sha256 = String.new(crystal_path_sha256.to_slice)
      @prelude = String.new(prelude.to_slice)
      @compiler_flags = compiler_flags.map { |flag| String.new(flag.to_slice) }
    end

    def self.from_source_profile(
      descriptor : PinnedCrystalProfileDescriptor,
      prelude : String,
      compiler_flags : Array(String),
    ) : PinnedCrystalMacroProfileIdentity
      new(
        descriptor.crystal_version,
        descriptor.crystal_commit,
        PinnedCrystalMacroProfile::PIN_BINARY_SHA256,
        descriptor.target,
        descriptor.authority_sha256,
        descriptor.crystal_path_sha256,
        prelude,
        compiler_flags,
      )
    end

    # Captured identity from the currently configured source lock. This is
    # compared against the profile's frozen measured identity; it is not
    # itself evidence that the locked source matches the extracted rows.
    def self.from_current_source_lock(prelude : String, compiler_flags : Array(String)) : PinnedCrystalMacroProfileIdentity
      new(
        PinnedCrystalProfileLock::CRYSTAL_VERSION,
        PinnedCrystalProfileLock::CRYSTAL_COMMIT,
        PinnedCrystalMacroProfile::PIN_BINARY_SHA256,
        PinnedCrystalProfileLock::TARGET,
        PinnedCrystalProfileLock::AUTHORITY_SHA256,
        PinnedCrystalProfileLock::CRYSTAL_PATH_SHA256,
        prelude,
        compiler_flags,
      )
    end

    def crystal_version : String
      String.new(@crystal_version.to_slice)
    end

    def crystal_commit : String
      String.new(@crystal_commit.to_slice)
    end

    def pin_binary_sha256 : String
      String.new(@pin_binary_sha256.to_slice)
    end

    def target : String
      String.new(@target.to_slice)
    end

    def authority_sha256 : String
      String.new(@authority_sha256.to_slice)
    end

    def crystal_path_sha256 : String
      String.new(@crystal_path_sha256.to_slice)
    end

    def prelude : String
      String.new(@prelude.to_slice)
    end

    def compiler_flags : Array(String)
      @compiler_flags.map { |flag| String.new(flag.to_slice) }
    end
  end

  # Pure local lookup facts for the measured Crystal 1.21.1 default-prelude
  # profile. This does not walk parents or interpret application source.
  class PinnedCrystalMacroProfile
    PIN_BINARY_SHA256 = "0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8"
    DEFAULT_PRELUDE   = "prelude"

    # The table is measured against these exact facts. Keep them independent
    # of PinnedCrystalProfileLock so a future lock change cannot rebrand v1.
    MEASURED_CRYSTAL_VERSION     = "1.21.1"
    MEASURED_CRYSTAL_COMMIT      = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
    MEASURED_TARGET              = "aarch64-apple-darwin25.6.0"
    MEASURED_AUTHORITY_SHA256    = "65476cf9ba0e191bd13540b7c6ee94373e98d08c15b0494211d6c111374f19f0"
    MEASURED_CRYSTAL_PATH_SHA256 = "3993cdd3d0d0a28b80aa5e6ad1dc2cd66e061e5517931b1722d2a3680d2c7040"

    @identity : PinnedCrystalMacroProfileIdentity
    @program_macros : Hash(String, Array(MacroArgumentSignature))
    @object_macros : Hash(String, Array(MacroArgumentSignature))
    @program_def_stops : Array(String)
    @object_instance_def_stops : Array(String)
    @object_metaclass_def_stops : Array(String)
    @reference_instance_def_stops : Array(String)
    @reference_metaclass_def_stops : Array(String)

    private def initialize(
      @identity : PinnedCrystalMacroProfileIdentity,
      @program_macros : Hash(String, Array(MacroArgumentSignature)),
      @object_macros : Hash(String, Array(MacroArgumentSignature)),
      program_def_stops : Array(String),
      object_instance_def_stops : Array(String),
      object_metaclass_def_stops : Array(String),
      reference_instance_def_stops : Array(String),
      reference_metaclass_def_stops : Array(String),
    )
      @program_def_stops = program_def_stops.map { |name| String.new(name.to_slice) }
      @object_instance_def_stops = object_instance_def_stops.map { |name| String.new(name.to_slice) }
      @object_metaclass_def_stops = object_metaclass_def_stops.map { |name| String.new(name.to_slice) }
      @reference_instance_def_stops = reference_instance_def_stops.map { |name| String.new(name.to_slice) }
      @reference_metaclass_def_stops = reference_metaclass_def_stops.map { |name| String.new(name.to_slice) }
    end

    def self.default_v1 : PinnedCrystalMacroProfile
      new(
        default_identity,
        PinnedCrystalMacroProfileRows.program_macros,
        PinnedCrystalMacroProfileRows.object_macros,
        PinnedCrystalMacroProfileRows.program_def_stops,
        PinnedCrystalMacroProfileRows.object_instance_def_stops,
        PinnedCrystalMacroProfileRows.object_metaclass_def_stops,
        PinnedCrystalMacroProfileRows.reference_instance_def_stops,
        PinnedCrystalMacroProfileRows.reference_metaclass_def_stops,
      )
    end

    def self.default_identity : PinnedCrystalMacroProfileIdentity
      PinnedCrystalMacroProfileIdentity.new(
        MEASURED_CRYSTAL_VERSION,
        MEASURED_CRYSTAL_COMMIT,
        PIN_BINARY_SHA256,
        MEASURED_TARGET,
        MEASURED_AUTHORITY_SHA256,
        MEASURED_CRYSTAL_PATH_SHA256,
        DEFAULT_PRELUDE,
        [] of String,
      )
    end

    def default_identity : PinnedCrystalMacroProfileIdentity
      PinnedCrystalMacroProfileIdentity.new(
        @identity.crystal_version,
        @identity.crystal_commit,
        @identity.pin_binary_sha256,
        @identity.target,
        @identity.authority_sha256,
        @identity.crystal_path_sha256,
        @identity.prelude,
        @identity.compiler_flags,
      )
    end

    def supports?(identity : PinnedCrystalMacroProfileIdentity) : Bool
      identity.crystal_version == @identity.crystal_version &&
        identity.crystal_commit == @identity.crystal_commit &&
        identity.pin_binary_sha256 == @identity.pin_binary_sha256 &&
        identity.target == @identity.target &&
        identity.authority_sha256 == @identity.authority_sha256 &&
        identity.crystal_path_sha256 == @identity.crystal_path_sha256 &&
        identity.prelude == @identity.prelude &&
        identity.compiler_flags == @identity.compiler_flags
    end

    # Returns only the local outcome at this exact receiver. A matching macro
    # wins before an ordinary Def stop, matching Crystal Type#lookup_macro.
    # Parent traversal, hooks, visibility, and application-owned Def identity
    # are outside this profile; `source_def_stop` is a derived hint for the
    # source-owned adapter and never authorizes a macro match.
    def lookup_local(
      receiver : PinnedCrystalMacroLookupReceiver,
      name : String,
      positional_count : Int32,
      named_external_names : Array(String)?,
      source_def_stop : Bool = false,
    ) : PinnedCrystalMacroLookupKind
      macros = case receiver
               when .program?
                 @program_macros[name]?
               when .object_instance?, .object_metaclass?
                 @object_macros[name]?
               else
                 nil
               end

      if signatures = macros
        return PinnedCrystalMacroLookupKind::MacroSelected if signatures.any?(&.matches?(positional_count, named_external_names))
      end

      default_stop = case receiver
                     when .program?
                       @program_def_stops.includes?(name)
                     when .object_instance?
                       @object_instance_def_stops.includes?(name)
                     when .object_metaclass?
                       @object_metaclass_def_stops.includes?(name)
                     when .reference_instance?
                       @reference_instance_def_stops.includes?(name)
                     when .reference_metaclass?
                       @reference_metaclass_def_stops.includes?(name)
                     end

      if default_stop || source_def_stop
        PinnedCrystalMacroLookupKind::OrdinaryDefStop
      else
        PinnedCrystalMacroLookupKind::NotFound
      end
    end
  end

  private class PinnedCrystalMacroProfileRows
    private def self.signature(
      formals : Array(Tuple(String, Bool)),
      splat_index : Int32? = nil,
      double_splat : Bool = false,
    ) : MacroArgumentSignature
      parameters = formals.map { |formal| MacroArgumentParameter.new(formal[0], formal[1]) }
      MacroArgumentSignature.new(parameters, splat_index, double_splat)
    end

    def self.program_macros : Hash(String, Array(MacroArgumentSignature))
      {
        "debugger" => [signature([] of Tuple(String, Bool))],
        "p!"       => [signature([{"exps", false}], 0)],
        "pp!"      => [signature([{"exps", false}], 0)],
        "record"   => [signature([{"__name", false}, {"properties", false}], 1, true)],
        "spawn"    => [signature([{"call", false}, {"", false}, {"name", true}, {"same_thread", true}], 1)],
      } of String => Array(MacroArgumentSignature)
    end

    def self.object_macros : Hash(String, Array(MacroArgumentSignature))
      {
        "class_getter"        => [signature([{"names", false}], 0)],
        "class_getter!"       => [signature([{"names", false}], 0)],
        "class_getter?"       => [signature([{"names", false}], 0)],
        "class_property"      => [signature([{"names", false}], 0)],
        "class_property!"     => [signature([{"names", false}], 0)],
        "class_property?"     => [signature([{"names", false}], 0)],
        "class_setter"        => [signature([{"names", false}], 0)],
        "def_clone"           => [signature([] of Tuple(String, Bool))],
        "def_equals"          => [signature([{"fields", false}], 0)],
        "def_equals_and_hash" => [signature([{"fields", false}], 0)],
        "def_hash"            => [signature([{"fields", false}], 0)],
        "delegate"            => [signature([{"methods", false}, {"to", false}], 0)],
        "forward_missing_to"  => [signature([{"delegate", false}])],
        "getter"              => [signature([{"names", false}], 0)],
        "getter!"             => [signature([{"names", false}], 0)],
        "getter?"             => [signature([{"names", false}], 0)],
        "property"            => [signature([{"names", false}], 0)],
        "property!"           => [signature([{"names", false}], 0)],
        "property?"           => [signature([{"names", false}], 0)],
        "setter"              => [signature([{"names", false}], 0)],
        "thread_local"        => [signature([{"decl", false}])],
      } of String => Array(MacroArgumentSignature)
    end

    # The controlled run's Program registry contains an application-owned
    # `record` Def. It is intentionally excluded from this default-prelude set.
    def self.program_def_stops : Array(String)
      [
        "__crystal_get_exception", "__crystal_malloc", "__crystal_malloc64", "__crystal_malloc_atomic",
        "__crystal_malloc_atomic64", "__crystal_once", "__crystal_personality", "__crystal_raise",
        "__crystal_raise_cast_failed", "__crystal_raise_overflow", "__crystal_raise_string", "__crystal_realloc",
        "__crystal_realloc64", "__divti3", "__fixdfti", "__fixsfti", "__fixunsdfti", "__fixunssfti",
        "__floattidf", "__floattisf", "__floatuntidf", "__floatuntisf", "__modti3", "__mulodi4",
        "__mulosi4", "__muloti4", "__udivti3", "__umodti3", "_carrying_mul", "_carrying_mul_add",
        "_fiber_get_stack_top", "_u128_div_rem", "`", "abort", "at_exit", "caller", "exit", "gets",
        "loop", "main", "p", "pp", "print", "printf", "puts", "raise", "raise_without_backtrace",
        "rand", "read_line", "sleep", "spawn", "sprintf", "system", "timeout_select_action",
      ] of String
    end

    def self.object_instance_def_stops : Array(String)
      ["!=", "!~", "==", "===", "=~", "class", "crystal_type_id", "dup", "hash", "in?", "inspect", "itself", "not_nil!", "pretty_inspect", "pretty_print", "tap", "to_s", "try", "unsafe_as"] of String
    end

    def self.object_metaclass_def_stops : Array(String)
      ["allocate", "set_crystal_type_id"] of String
    end

    def self.reference_instance_def_stops : Array(String)
      ["==", "dup", "exec_recursive", "exec_recursive_clone", "hash", "initialize", "inspect", "object_id", "pretty_print", "same?", "to_s"] of String
    end

    def self.reference_metaclass_def_stops : Array(String)
      ["allocate", "new", "pre_initialize", "unsafe_construct"] of String
    end
  end
end
