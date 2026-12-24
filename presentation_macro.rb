require_relative 'presentation_build'

module PresentationMacro
  module_function

  def add(name, docs, slide: 1)
    macro = find(name)
    change(docs, slide) do |actions|
      next actions if actions.any? { |action| uuid(action) == macro["parameter_uuid"] }
      actions.reject { |action| collection(action) == macro["parent_collection"]["parameter_uuid"] } + [action(macro)]
    end
  end

  def remove(name, docs, slide: 1)
    macro = find(name)
    change(docs, slide) { |actions| actions.reject { |action| uuid(action) == macro["parameter_uuid"] } }
  end

  def add_stage(name, docs, slide: 1)
    layout = ProStore.read("Stage")["layouts"].find { |l| l["name"] == name } or
      raise PresentationBuild::Refused, "no stage layout #{name.inspect}"
    assignment = {"screen" => confidence_screen, "layout" => {"parameter_name" => name, "parameter_uuid" => layout["uuid"]}}
    change(docs, slide) do |actions|
      next actions if actions.any? { |action| layouts(action).include?(layout["uuid"]) }
      actions.reject { |action| stage(action) } + [stage_action(assignment)]
    end
  end

  def remove_stage(name, docs, slide: 1)
    change(docs, slide) do |actions|
      actions.reject { |action| assignments(action).any? { |a| a.dig("layout", "parameter_name") == name } }
    end
  end

  def add_background(from, docs)
    media = first_cue(PresentationBuild.presentation(from))["actions"].find { |action| media?(action) } or
      raise PresentationBuild::Refused, "#{from} has no background on its first slide"
    file = Outline.media_name(media)
    change(docs) do |actions|
      next actions if actions.any? { |action| media?(action) && Outline.media_name(action) == file }
      copy = ProStore.deep_copy(media).merge("uuid" => ProStore.new_uuid)
      copy["ActionTypeData"]["media"]["element"]["uuid"] = ProStore.new_uuid
      actions.reject { |action| media?(action) } + [copy]
    end
  end

  def remove_background(file, docs)
    change(docs) { |actions| actions.reject { |action| media?(action) && Outline.media_name(action) == file } }
  end

  def media?(action)
    action.dig("ActionTypeData", "__tag") == "media"
  end

  def confidence_screen
    actions = ProStore.read("Macros")["macro_collections"].flat_map { |c| c["macros"] }.flat_map { |m| m["actions"] || [] }
    actions.flat_map { |action| assignments(action) }.map { |a| a["screen"] }.find { |s| s["parameter_name"] == "CONF" } or
      raise PresentationBuild::Refused, "no macro sets the CONF screen, can't tell its id"
  end

  def change(docs, slide = 1)
    updated = docs.to_h do |path|
      pres = PresentationBuild.presentation(path)
      cue = cue(pres, slide) or raise PresentationBuild::Refused, "#{path} has no slide #{slide}"
      cue["actions"] = yield cue["actions"]
      [path, pres]
    end
    results = []
    ProStore.write(updated) { |path, changed| results << {"path" => path, "changed" => changed} }
    results
  end

  def first_cue(pres)
    cue(pres, 1)
  end

  def cue(pres, slide)
    return unless slide.is_a?(Integer) && slide >= 1
    pres["cues"][ProStore.groups(pres).flat_map { |group| ProStore.cue_ids(group) }[slide - 1]]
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

  def stage_action(assignment)
    {"uuid" => ProStore.new_uuid, "name" => "Stage", "isEnabled" => true, "type" => 1, "duration" => 0.0, "delay_time" => 0.0,
     "label" => {"color" => nil, "text" => nil},
     "ActionTypeData" => {"__tag" => "stage", "stage" => {"stage_screen_assignments" => [assignment], "slide_target" => 0}}}
  end

  def stage(action)
    action.dig("ActionTypeData", "stage")
  end

  def assignments(action)
    stage(action)&.fetch("stage_screen_assignments") || []
  end

  def layouts(action)
    assignments(action).map { |a| a.dig("layout", "parameter_uuid") }
  end

  def uuid(action)
    action.dig("ActionTypeData", "macro", "identification", "parameter_uuid")
  end

  def collection(action)
    action.dig("ActionTypeData", "macro", "identification", "parent_collection", "parameter_uuid")
  end
end
