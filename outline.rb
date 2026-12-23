require_relative 'pro_store'

module Outline
  module_function

  def spec(spec)
    service, stamp = spec["service"], spec["stamp"]
    lines = ["#{service["date"]} #{service["type"]} #{service["title"].inspect}, PCO plan #{stamp["plan_id"]}"]
    spec["docs"].each do |doc|
      groups = doc["groups"].map { |g| [g["name"], g["theme"], g["slides"].map { |s| spec_slide(s) }] }
      arrangements = doc["arrangements"].map { |a| [a["name"], a["groups"]] }
      lines += render(doc["path"], groups, arrangements, doc["mentioned"] || [])
    end
    lines += playlist(spec["playlist"]) if spec["playlist"]
    lines + (spec["flags"] || []).map { |f| "flag: #{f}" }
  end

  def doc(path, pres)
    nodes = ProStore.groups(pres)
    names = nodes.to_h { |n| [ProStore.group_uuid(n), ProStore.group_name(n)] }
    groups = nodes.map { |n| [ProStore.group_name(n), nil, cues(pres, n)] }
    arrangements = pres["arrangements"].map { |a| [a["name"], a["group_identifiers_v2"].map { |id| names[id] || "?" }] }
    render(path, groups, arrangements, [])
  end

  def cues(pres, node)
    ProStore.cue_ids(node).map { |id| cue(pres["cues"][id]) }
  end

  def render(path, groups, arrangements, mentioned)
    lines = [path]
    groups.each do |name, theme, slides|
      lines << "  #{name.to_s.empty? ? "(unnamed)" : name}#{" [#{theme}]" if theme}"
      lines += slides.map { |s| "    #{s}" }
    end
    arrangements.each { |name, seq| lines << "  arrangement #{name}: #{seq.empty? ? "(empty)" : seq.join(" → ")}" }
    lines << "  mentioned, not built: #{mentioned.join(", ")}" unless mentioned.empty?
    lines
  end

  def spec_slide(slide)
    case slide["kind"]
    when "image" then "image #{File.basename(slide["file"])}"
    when "media-ref" then "image #{File.basename(slide["asset"])}"
    else "#{slide["reference"]} | #{slide["text"]} | #{slide["translation"]}"
    end
  end

  def cue(cue)
    label, texts, media, other = nil, [], [], []
    cue["actions"].each do |action|
      if (pres_slide = ProStore.slide(action))
        label ||= action.dig("label", "text")
        texts += pres_slide["base_slide"]["elements"].map { |e| element_text(e) }
      elsif action.dig("ActionTypeData", "__tag") == "media"
        media << media_name(action)
      else
        other << "action #{action.dig("ActionTypeData", "__tag")}"
      end
    end
    texts = texts.compact.reject { |t| t == "ref #{label}" }
    return ["image #{media.first}", *other].join(" | ") if texts.empty? && media.size == 1
    [label, *texts, *media.map { |m| "bg #{m}" }, *other].compact.join(" | ")
  end

  def element_text(element)
    text = ProStore.element_lines(element).join(" / ")
    return nil if text.empty?
    element.dig("element", "name") == "Reference" ? "ref #{text}" : text
  end

  def media_name(action)
    props = action.dig("ActionTypeData", "media", "element", "TypeProperties")
    path = props&.dig(props["__tag"], "source", "SourceType", "file", "url", "RelativeFilePath", "local", "path")
    path ? File.basename(path) : "?"
  end

  def playlist(playlist)
    ["playlist #{playlist["name"].inspect} from #{playlist["template"] || "its slots"}"] +
      playlist["slots"].map { |s| "  #{s["slot"]}: #{s["doc"]} [#{s["arrangement"] || "no arrangement"}]" }
  end
end
