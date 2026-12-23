require 'common'
require_relative 'pro_store'

CLEAR_VISUALS = true

def fix_name(path, presentation)
  file_name = File.basename(path)

  if presentation["name"] != file_name
    info " - Updating name from '#{presentation["name"]}' to '#{file_name}'"
    presentation["name"] = file_name
  end

  if file_name.include?("-")
    title, author = file_name.split("-", 2).map(&:strip)
    ccli = presentation["ccli"]

    if ccli["song_title"] != title
      info " - Setting CCLI song title to '#{title}'"
      ccli["song_title"] = title
    end

    if author.downcase != "hymn" && ccli["author"] != author
      info " - Setting CCLI author to '#{author}'"
      ccli["author"] = author
    end
  end
end

def find_group(presentation, name)
  presentation["cue_group_placements"].find { |node| ProStore.group_name(node)&.downcase == name }
end

def add_cue(presentation, group)
  cue = ProStore.blank_cue
  presentation["cues"][cue["uuid"]] = cue
  group["children"] << ProStore.cue_node(cue["uuid"])
end

def add_spacer(presentation)
  tree = presentation["cue_group_placements"]
  spacer = find_group(presentation, "spacer")
  return if spacer && tree.index(spacer) == 1

  if spacer
    warning " - Spacer group found but not at correct position, moving"
    tree.delete(spacer)
  else
    spacer = ProStore.group_node("Spacer", {"red" => 0.0, "green" => 0.0, "blue" => 0.0, "alpha" => 1.0}, "FE4C597C-0E8C-44C4-A038-AFA1D720CE6A")
    add_cue(presentation, spacer)
  end
  tree.insert(1, spacer)
end

def add_visual(presentation)
  tree = presentation["cue_group_placements"]
  visual = find_group(presentation, "visual")

  if visual.nil?
    visual = ProStore.group_node("Visual", {"red" => 0.999996, "green" => 1.0, "blue" => 1.0, "alpha" => 1.0}, "0504D58C-15F3-47D9-8081-1438C0CF60C4")
    tree.unshift(visual)
  elsif tree.index(visual) != 0
    warning " - Visual group found but not at start, moving to start"
    tree.delete(visual)
    tree.unshift(visual)
    return if visual["children"].length == 1
  end

  if CLEAR_VISUALS
    visual["children"].reject! do |child|
      cue_id = child.dig("meta", "uuid")
      next false unless presentation["cues"][cue_id]&.dig("actions")&.length.to_i > 1
      presentation["cues"].delete(cue_id)
      true
    end
  end

  if visual["children"].empty?
    add_cue(presentation, visual)
  elsif visual["children"].length > 1
    warning " - Multiple visual cues found, keeping only the first"
    visual["children"].drop(1).each { |child| presentation["cues"].delete(child.dig("meta", "uuid")) }
    visual["children"] = visual["children"].take(1)
  end
end

CUT_TRANSITION = {
  "duration" => 0.0,
  "favorite_uuid" => "22E1DAE1-54DE-44B1-91F0-93C0932091E0",
  "effect" => {
    "name" => "Cut", "render_id" => "AB29D07B-E9E2-4E0A-93BD-AD3EA58120FA", "behavior_description" => "Cut.",
    "category" => "None", "enabled" => false, "variables" => []
  }
}

def fix_transitions(presentation)
  presentation["cues"].each_value do |cue|
    cue["actions"].each do |action|
      pres_slide = ProStore.slide(action)
      next if pres_slide.nil?

      has_text = pres_slide["base_slide"]["elements"].any? { |element| ProStore.element_lines(element).any? }
      if has_text
        pres_slide["transition"] ||= CUT_TRANSITION.merge("effect" => CUT_TRANSITION["effect"].merge("uuid" => ProStore.new_uuid))
      else
        pres_slide.delete("transition")
      end
    end
  end
end

def clean(path, pres)
  fix_name(path, pres)
  pres["selected_arrangement"] = nil
  add_visual(pres)
  add_spacer(pres)
  fix_transitions(pres)
end

if $PROGRAM_NAME == __FILE__
  updated = {}
  ProStore.each_presentation(ARGV[0]) do |path, pres|
    debug "Cleaning presentation #{path}"
    original = ProStore.deep_copy(pres)
    clean(path, pres)

    if pres == original
      debug " - No changes needed"
    else
      info " - Changes detected"
      updated[path] = pres
    end
  end

  ProStore.write(updated) { |path, changed| info "Saved #{path}" if changed }
end
