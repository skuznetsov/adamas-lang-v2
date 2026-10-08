require "json"

module PinFullAstProjection
  alias Json = JSON::Any
  alias JsonObject = Hash(String, Json)
  alias JsonArray = Array(Json)
  alias IdentityKey = Tuple(UInt8, UInt64)
  alias IdentityObject = Crystal::ASTNode | Crystal::VirtualFile

  PIN_VERSION = "1.21.1"
  PIN_COMMIT  = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
  PIN_TREE    = "730a7bb495489de56f9d9681e2f6fbcf86d64794"

  MAX_SOURCE_BYTES   = 65_536
  MAX_ARTIFACT_BYTES = 16 * 1024 * 1024
  MAX_RUN_BYTES      = 256 * 1024 * 1024

  class ProjectionUnsupported < Exception
    getter context : String
    getter reason : String

    def initialize(@context : String, @reason : String)
      super("ProjectionUnsupported at #{@context}: #{@reason}")
    end
  end

  class ProjectionLimit < Exception
    getter context : String
    getter reason : String

    def initialize(@context : String, @reason : String)
      super("ProjectionLimit at #{@context}: #{@reason}")
    end
  end

  def self.j(value : String) : Json
    Json.new(value)
  end

  def self.j(value : Bool) : Json
    Json.new(value)
  end

  def self.j(value : Int32) : Json
    Json.new(value.to_i64)
  end

  def self.j(value : Int64) : Json
    Json.new(value)
  end

  def self.j(value : Nil) : Json
    Json.new(nil)
  end

  def self.object(value : JsonObject) : Json
    Json.new(value)
  end

  def self.array(value : JsonArray) : Json
    Json.new(value)
  end

  def self.field(name : String, value : Json) : Json
    object({
      "name"  => j(name),
      "value" => value,
    })
  end

  def self.reference(kind : String, id : Int64, type_name : String) : Json
    object({
      "$ref" => j(id),
      "kind" => j(kind),
      "type" => j(type_name),
    })
  end

  # A single first-encounter identity table covers AST nodes and VirtualFiles.
  # IDs are allocated before fields are visited, so legal backlinks never recurse
  # into duplicate objects. Locations are inline value records, not identities.
  class ProjectionContext
    getter object_rows : Array(Json)
    getter objects : Array(IdentityObject)

    @ids : Hash(IdentityKey, Int64)

    def initialize
      @ids = Hash(IdentityKey, Int64).new
      @objects = [] of IdentityObject
      @object_rows = [] of Json
    end

    def ref_ast(node : Crystal::ASTNode) : Json
      id = intern({1_u8, node.object_id}, node)
      PinFullAstProjection.reference("ast", id, node.class.name.to_s)
    end

    def ref_virtual_file(file : Crystal::VirtualFile) : Json
      id = intern({2_u8, file.object_id}, file)
      PinFullAstProjection.reference("virtual_file", id, "Crystal::VirtualFile")
    end

    def put_row(id : Int64, identity_kind : String, type_name : String, fields : Json) : Nil
      @object_rows[id.to_i] = PinFullAstProjection.object({
        "id"            => PinFullAstProjection.j(id),
        "identity_kind" => PinFullAstProjection.j(identity_kind),
        "type"          => PinFullAstProjection.j(type_name),
        "fields"        => fields,
      })
    end

    private def intern(key : IdentityKey, object : IdentityObject) : Int64
      if found = @ids[key]?
        return found
      end

      id = @objects.size.to_i64
      @ids[key] = id
      @objects << object
      @object_rows << PinFullAstProjection.object({
        "id"            => PinFullAstProjection.j(id),
        "identity_kind" => PinFullAstProjection.j("pending"),
        "type"          => PinFullAstProjection.j("pending"),
        "fields"        => PinFullAstProjection.j(nil),
      })
      id
    end
  end
end
