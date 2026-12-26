require 'json'
require 'time'
require_relative 'asset'
require_relative 'presentation_build'
require_relative 'pro_store'
require_relative 'state_file'

module ThemeBuild
  THEME = "02 GPC Standard/Theme"
  CATEGORIES = ["NO TITLE", "TITLE"]
  KEEP = 14 * 24 * 60 * 60

  class Refused < StandardError; end

  module_function

  def list
    themes.flat_map do |path, theme|
      theme["slides"].map { |slide| {"theme" => path, "name" => slide["name"], "background" => background(slide)} }
    end
  end

  def set(name, title:, no_title:, theme: THEME, service_at: nil)
    raise Refused, "theme sets are named \"S - …\", not #{name.inspect}" unless name.start_with?("S - ")
    workspace = ProStore.workspace_root
    all = themes
    doc = all[theme] or raise Refused, "no theme #{theme}"
    brightness = Asset.brightness(title)
    style = slide_named(all, Asset.styling(brightness))
    media = PresentationBuild::Media.new(workspace, Dir.pwd, all.values)
    fresh = slide_names(name).none? { |slide| find(doc, slide) }
    slides = slide_names(name).zip([no_title, title]).map do |slide, file|
      place(doc, theme, slide, style, media.import(file), media)
    end
    pair_up(doc)
    changed = write(theme, doc)
    registry = registry(workspace)
    if fresh
      registry[name] = {"theme" => theme, "service_at" => service_at}
      registry.save
    end
    {"theme" => theme, "brightness" => brightness, "styling" => style["name"], "changed" => changed,
     "registered" => !registry[name].nil?, "slides" => slides, "imported" => media.imported}
  end

  def delete(name)
    registry = registry(ProStore.workspace_root)
    raise Refused, "#{name} wasn't made by bin/theme, delete it in ProPresenter" unless registry[name]
    remove(registry, [name])
  end

  def prune(now)
    registry = registry(ProStore.workspace_root)
    due = registry.select { |_, entry| entry["service_at"] && Time.parse(entry["service_at"]) + KEEP <= now }
    remove(registry, due.keys)
  end

  def order
    themes.filter_map do |path, doc|
      before = doc["slides"].map { |slide| slide["name"] }
      pair_up(doc)
      after = doc["slides"].map { |slide| slide["name"] }
      next if before == after
      write(path, doc)
      {"theme" => path, "slides" => after}
    end
  end

  def pair_up(doc)
    slides = doc["slides"]
    slides.map { |slide| slide["name"] }.grep(/\AS - .+ NO TITLE\z/).each do |no_title|
      title = slides.index { |slide| slide["name"] == no_title.delete_suffix(" NO TITLE") + " TITLE" } or next
      at = slides.index { |slide| slide["name"] == no_title }
      next if at < title
      slides.insert(title, slides.delete_at(at))
    end
    doc
  end

  def remove(registry, names)
    all = themes
    names.group_by { |name| registry[name]["theme"] }.each do |theme, group|
      next unless all[theme]
      gone = group.flat_map { |name| slide_names(name) }
      all[theme]["slides"].reject! { |slide| gone.include?(slide["name"]) }
      write(theme, all[theme])
    end
    names.each { |name| registry.delete(name) }
    registry.save
    {"deleted" => names}
  end

  def place(doc, theme, name, style, path, media)
    i = doc["slides"].index { |slide| slide["name"] == name }
    return {"name" => name, "background" => path, "action" => "unchanged"} if i && background(doc["slides"][i]) == path
    slide = {
      "actions" => [ProStore.media_action(path, media.asset_id(path), *media.size(path), layer: 0)],
      "base_slide" => PresentationBuild.reseed(ProStore.deep_copy(style["base_slide"]), PresentationBuild.uuid("theme", theme, name, path)),
      "name" => name
    }
    i ? doc["slides"][i] = slide : doc["slides"] << slide
    {"name" => name, "background" => path, "action" => i ? "retargeted" : "created"}
  end

  def themes
    all = {}
    ProStore.each_presentation(kind: "Theme") { |path, theme| all[path] = theme }
    all
  end

  def slide_names(name)
    CATEGORIES.map { |cat| "#{name} #{cat}" }
  end

  def find(doc, name)
    doc["slides"].find { |slide| slide["name"] == name }
  end

  def slide_named(all, name)
    all.each_value { |theme| (slide = find(theme, name)) and return slide }
    raise Refused, "no theme slide #{name.inspect}"
  end

  def background(slide)
    slide["actions"].filter_map do |action|
      action.dig("ActionTypeData", "media", "element", "TypeProperties", "image", "source", "SourceType", "file", "url",
                 "RelativeFilePath", "local", "path")
    end.first
  end

  def write(theme, doc)
    changed = false
    ProStore.write([[theme, doc]], kind: "Theme") { |_, c| changed = c }
    changed
  end

  def registry(workspace)
    StateFile.new(workspace, "themes", "PROPRES_THEMES")
  end
end
