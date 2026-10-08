require "./reference_preflight"

module PinFullAstProjection
  def self.project(root : Crystal::ASTNode) : Json
    validate_reference_preflight(root)

    context = ProjectionContext.new
    root_ref = context.ref_ast(root)
    index = 0

    while index < context.objects.size
      identity = context.objects[index]
      case identity
      when Crystal::ASTNode
        type_name, fields = project_ast_fields(identity, context)
        context.put_row(index.to_i64, "ast", type_name, array(fields))
      when Crystal::VirtualFile
        fields = JsonArray.new
        fields << field("macro", encode_value(identity.macro, context, "Crystal::VirtualFile.macro", "Crystal::Macro"))
        fields << field("source", encode_value(identity.source, context, "Crystal::VirtualFile.source", "String"))
        fields << field("expanded_location", encode_value(identity.expanded_location, context, "Crystal::VirtualFile.expanded_location", "Crystal::Location?"))
        context.put_row(index.to_i64, "virtual_file", "Crystal::VirtualFile", array(fields))
      else
        raise ProjectionUnsupported.new("identity_table[#{index}]", "unbound identity object #{identity.class.name}")
      end
      index += 1
    end

    validate_backlinks(context.objects)
    validate_reference_table(context.object_rows)
    validate_reference_cycles(context.object_rows)

    object({
      "root"    => root_ref,
      "objects" => array(context.object_rows),
    })
  end

  # Validate identity edges before full field projection evaluates computed
  # Location getters such as Expressions#location, which can recurse through
  # malformed cyclic ASTs. This isolated context contains only source-mapped
  # AST-reference fields; the published projection below remains unchanged.
  private def self.validate_reference_preflight(root : Crystal::ASTNode) : Nil
    context = ProjectionContext.new
    context.ref_ast(root)
    index = 0

    while index < context.objects.size
      identity = context.objects[index]
      case identity
      when Crystal::ASTNode
        fields = project_ast_reference_fields(identity, context)
        context.put_row(index.to_i64, "ast", identity.class.name.to_s, array(fields))
      else
        raise ProjectionUnsupported.new("reference_preflight[#{index}]", "non-AST identity entered the AST-reference-only context: #{identity.class.name}")
      end
      index += 1
    end

    validate_backlinks(context.objects)
    validate_reference_table(context.object_rows)
    validate_reference_cycles(context.object_rows)
  end

  private def self.validate_backlinks(objects : Array(IdentityObject)) : Nil
    objects.each_with_index do |identity, index|
      case identity
      when Crystal::Call
        if block = identity.block
          backlink = block.call
          unless backlink && backlink.object_id == identity.object_id
            raise ProjectionUnsupported.new("identity_table[#{index}].block.call", "Call.block and Block.call are not reciprocal identities")
          end
        end
      when Crystal::Block
        if call = identity.call
          owner_block = call.block
          unless owner_block && owner_block.object_id == identity.object_id
            raise ProjectionUnsupported.new("identity_table[#{index}].call.block", "Block.call and Call.block are not reciprocal identities")
          end
        end
      end
    end
  end

  private def self.validate_reference_table(rows : Array(Json)) : Nil
    rows.each_with_index do |row, index|
      row_hash = row.as_h
      unless row_hash["id"].as_i64 == index.to_i64
        raise ProjectionUnsupported.new("objects[#{index}].id", "identity table is not densely ordered")
      end
      raise ProjectionUnsupported.new("objects[#{index}].fields", "projection contains an unfinished object") if row_hash["fields"].raw.nil?
      validate_refs(row, rows, "objects[#{index}]")
    end
  end

  private def self.validate_reference_cycles(rows : Array(Json)) : Nil
    edges = [] of Tuple(Int64, Int64, String, String)
    rows.each_with_index do |row, index|
      row_hash = row.as_h
      owner_id = row_hash["id"].as_i64
      fields = row_hash["fields"].as_a
      fields.each do |field_json|
        field_hash = field_json.as_h
        field_name = field_hash["name"].as_s
        collect_reference_edges(field_hash["value"], owner_id, field_name, "objects[#{index}].#{field_name}", edges)
      end
    end

    adjacency = Array(Array(Int32)).new(rows.size) { [] of Int32 }
    reverse = Array(Array(Int32)).new(rows.size) { [] of Int32 }
    edges.each do |edge|
      owner_id, target_id, _field_name, _path = edge
      owner_index = owner_id.to_i
      target_index = target_id.to_i
      adjacency[owner_index] << target_index
      reverse[target_index] << owner_index
    end

    # Iterative Kosaraju classification keeps every reference-edge occurrence
    # visible. Only one exact reciprocal Call/Block pair is a source-backed
    # identity cycle; extra paths and parallel edges remain cycles to reject.
    visited = Array(Bool).new(rows.size, false)
    finish_order = [] of Int32
    rows.each_index do |start_index|
      next if visited[start_index]
      visited[start_index] = true
      frames = [{start_index, 0}] of Tuple(Int32, Int32)
      until frames.empty?
        frame_index = frames.size - 1
        node_index, neighbor_index = frames[frame_index]
        neighbors = adjacency[node_index]
        if neighbor_index < neighbors.size
          target_index = neighbors[neighbor_index]
          frames[frame_index] = {node_index, neighbor_index + 1}
          unless visited[target_index]
            visited[target_index] = true
            frames << {target_index, 0}
          end
        else
          frames.pop
          finish_order << node_index
        end
      end
    end

    assigned = Array(Bool).new(rows.size, false)
    components = [] of Array(Int32)
    finish_order.reverse_each do |start_index|
      next if assigned[start_index]
      component = [] of Int32
      work = [start_index]
      assigned[start_index] = true
      until work.empty?
        node_index = work.pop
        component << node_index
        reverse[node_index].each do |source_index|
          unless assigned[source_index]
            assigned[source_index] = true
            work << source_index
          end
        end
      end
      components << component
    end

    component_ids = Array(Int32).new(rows.size, -1)
    components.each_with_index do |component, component_index|
      component.each { |node_index| component_ids[node_index] = component_index }
    end
    component_edges = Array(Array(Tuple(Int64, Int64, String, String))).new(components.size) do
      [] of Tuple(Int64, Int64, String, String)
    end
    edges.each do |edge|
      owner_component = component_ids[edge[0].to_i]
      target_component = component_ids[edge[1].to_i]
      if owner_component == target_component
        component_edges[owner_component] << edge
      end
    end

    components.each_with_index do |component, component_index|
      internal_edges = component_edges[component_index]
      cyclic = component.size > 1 || internal_edges.any? { |edge| edge[0] == edge[1] }
      next unless cyclic

      call_indexes = component.select { |node_index| rows[node_index].as_h["type"].as_s == "Crystal::Call" }
      block_indexes = component.select { |node_index| rows[node_index].as_h["type"].as_s == "Crystal::Block" }
      admitted = component.size == 2 && call_indexes.size == 1 && block_indexes.size == 1 && internal_edges.size == 2
      if admitted
        call_id = call_indexes.first.to_i64
        block_id = block_indexes.first.to_i64
        expected_call_edge = {call_id, block_id, "block", "objects[#{call_id}].block"}
        expected_block_edge = {block_id, call_id, "call", "objects[#{block_id}].call"}
        admitted = internal_edges.includes?(expected_call_edge) && internal_edges.includes?(expected_block_edge)
      end

      unless admitted
        context = internal_edges.empty? ? "identity_table" : internal_edges[0][3]
        raise ProjectionUnsupported.new(context, "unclassified identity-reference cycle component #{component} with #{internal_edges.size} internal edge occurrences")
      end
    end
  end

  private def self.collect_reference_edges(value : Json, owner_id : Int64, field_name : String, path : String, edges : Array(Tuple(Int64, Int64, String, String))) : Nil
    case raw = value.raw
    when Hash(String, Json)
      if reference_id = raw["$ref"]?
        edges << {owner_id, reference_id.as_i64, field_name, path}
      else
        raw.each do |key, nested|
          collect_reference_edges(nested, owner_id, field_name, "#{path}.#{key}", edges)
        end
      end
    when Array(Json)
      raw.each_with_index do |nested, index|
        collect_reference_edges(nested, owner_id, field_name, "#{path}[#{index}]", edges)
      end
    end
  end

  private def self.validate_refs(value : Json, rows : Array(Json), path : String) : Nil
    case raw = value.raw
    when Hash(String, Json)
      if reference_id = raw["$ref"]?
        id = reference_id.as_i64
        unless id >= 0 && id < rows.size
          raise ProjectionUnsupported.new(path, "reference id #{id} is outside the identity table")
        end
        reference_kind = raw["kind"].as_s
        reference_type = raw["type"].as_s
        target = rows[id.to_i].as_h
        expected_kind = target["identity_kind"].as_s
        expected_type = target["type"].as_s
        unless reference_kind == expected_kind && reference_type == expected_type
          raise ProjectionUnsupported.new(path, "reference #{id} type/kind differs from its identity-table target")
        end
      else
        raw.each do |key, nested|
          validate_refs(nested, rows, "#{path}.#{key}")
        end
      end
    when Array(Json)
      raw.each_with_index do |nested, nested_index|
        validate_refs(nested, rows, "#{path}[#{nested_index}]")
      end
    end
  end
end
