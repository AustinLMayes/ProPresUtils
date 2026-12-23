require_relative 'presentation_build'

module PresentationMacro
  module_function

  def add(name, docs)
    macro = find(name)
    change(docs) do |actions|
      next actions if actions.any? { |action| uuid(action) == macro["parameter_uuid"] }
      actions.reject { |action| collection(action) == macro["parent_collection"]["parameter_uuid"] } + [action(macro)]
    end
  end

  def remove(name, docs)
    macro = find(name)
    change(docs) { |actions| actions.reject { |action| uuid(action) == macro["parameter_uuid"] } }
  end

  def change(docs)
    updated = docs.to_h do |path|
      pres = PresentationBuild.presentation(path)
      cue = first_cue(pres) or raise PresentationBuild::Refused, "#{path} has no slides"
      cue["actions"] = yield cue["actions"]
      [path, pres]
    end
    results = []
    ProStore.write(updated) { |path, changed| results << {"path" => path, "changed" => changed} }
    results
  end

  def first_cue(pres)
    pres["cues"][ProStore.groups(pres).flat_map { |group| ProStore.cue_ids(group) }.first]
  end

  def find(name)
    ProStore.read("Macros")["macro_collections"].each do |collection|
      macro = collection["macros"].find { |m| m["name"] == name } or next
      return {"parameter_name" => name, "parameter_uuid" => macro["uuid"],
              "parent_collection" => {"parameter_name" => collection["name"], "parameter_uuid" => collection["uuid"]}}
    end
    raise PresentationBuild::Refused, "no macro #{name.inspect}"
  end

  def action(macro)
    {"uuid" => ProStore.new_uuid, "name" => "", "isEnabled" => true, "type" => 23, "duration" => 0.0, "delay_time" => 0.0,
     "label" => {"color" => nil, "text" => nil},
     "ActionTypeData" => {"__tag" => "macro", "macro" => {"identification" => macro}}}
  end

  def uuid(action)
    action.dig("ActionTypeData", "macro", "identification", "parameter_uuid")
  end

  def collection(action)
    action.dig("ActionTypeData", "macro", "identification", "parent_collection", "parameter_uuid")
  end
end
