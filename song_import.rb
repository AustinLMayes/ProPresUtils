require 'common'
require_relative 'presentation_build'
require_relative 'presentation_cleaner'
require_relative 'text_clean'

module SongImport
  THEME = "LYRICS - White"

  module_function

  def run(text_dir, arrangement_dir, library)
    names = Dir.children(text_dir).select { |file| file.end_with?(".txt") }.map { |file| File.basename(file, ".txt") }.sort
    existing = []
    ProStore.each_presentation(library) { |path, _| existing << path.downcase }
    names, kept = names.partition { |name| !existing.include?("#{library}/#{name}".downcase) }
    parsed = names.to_h { |name| [name, parse(File.read(File.join(text_dir, "#{name}.txt")))] }
    unreadable, parsed = parsed.partition { |_, groups| groups.nil? }.map(&:to_h)
    ProStore.create(*parsed.keys.map { |name| "#{library}/#{name}" }) if parsed.any?
    docs = parsed.to_h do |name, groups|
      path = "#{library}/#{name}"
      file = File.join(arrangement_dir, "#{name}.txt")
      [path, build(path, groups, File.exist?(file) ? File.readlines(file).map(&:strip) : [])]
    end
    ProStore.write(docs)
    {"created" => docs.keys, "kept" => kept, "unreadable" => unreadable.keys}
  end

  def parse(text)
    groups = []
    TextClean.clean(text).split(/\n{2,}/).each do |block|
      lines = block.split("\n").reject(&:empty?)
      next if lines.empty?
      groups << {"name" => lines.shift, "slides" => []} if lines.size > 1 && group(lines.first)
      return if groups.empty?
      groups.last["slides"] << lines.join("\n")
    end
    groups unless groups.empty?
  end

  def group(name)
    standard[name] || standard[name.sub(/ \d+\z/, " 1")]
  end

  def standard
    @standard ||= ProStore.read("Groups")["groups"].to_h { |group| [group["name"], group] }
  end

  def theme
    @theme ||= PresentationBuild.themes[THEME] or raise PresentationBuild::Refused, "no theme slide #{THEME.inspect}"
  end

  def build(path, groups, arrangement_lines)
    pres = PresentationBuild.presentation(path)
    groups.each do |parsed|
      known = standard[parsed["name"]]
      node = ProStore.group_node(parsed["name"], group(parsed["name"])["color"], known && known["uuid"])
      parsed["slides"].each do |text|
        cue = cue(text)
        pres["cues"][cue["uuid"]] = cue
        node["children"] << ProStore.cue_node(cue["uuid"])
      end
      pres["cue_group_placements"] << node
    end
    clean(path, pres)
    pres["arrangements"] = arrangements(pres, arrangement_lines)
    pres
  end

  def cue(text)
    base = ProStore.deep_copy(theme["base_slide"])
    PresentationBuild.retext(PresentationBuild.element(base, "Main Slide Text", theme), text)
    cue = ProStore.blank_cue
    ProStore.slide(cue["actions"][0])["base_slide"] = base
    PresentationBuild.reseed(cue, ProStore.new_uuid)
  end

  def arrangements(pres, lines)
    existing = pres["arrangements"].to_h { |a| [a["name"], a["uuid"]] }
    groups = ProStore.groups(pres)
    built = []
    lines.each do |line|
      if line.start_with? "Arrangement:"
        name = line.match(/Arrangement:\s*"(.*)"/)[1]
        built << {"uuid" => existing[name] || ProStore.new_uuid, "name" => name, "group_identifiers_v2" => []}
      elsif line.length > 0 && built.any?
        group = groups.find { |g| ProStore.group_name(g) == line }
        if group
          built.last["group_identifiers_v2"] << ProStore.group_uuid(group)
        else
          warning " - No cue group named '#{line}' found, skipping"
        end
      end
    end
    built
  end
end
