module PinFullAstProjection
  def self.encode_value(value : Crystal::Location, context : ProjectionContext, path : String, declared_type : String) : Json
    fields = JsonArray.new
    fields << field("filename", encode_value(value.filename, context, "#{path}.filename", "String | Crystal::VirtualFile | Nil"))
    fields << field("line_number", j(value.line_number))
    fields << field("column_number", j(value.column_number))
    object({
      "$record" => j("Crystal::Location"),
      "fields"  => array(fields),
    })
  end
end
