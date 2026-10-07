class ParentSlot
  def could_affect?(parent_slot_id : Int64, name : String) : Bool
    (!@parent_slot_id || @parent_slot_id == parent_slot_id) && @all_names
  end
end
