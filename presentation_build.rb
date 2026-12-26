require 'base64'
require 'digest'
require 'json'
require_relative 'asset'
require_relative 'outline'
require_relative 'pro_store'
require_relative 'state_file'

module PresentationBuild
  NAMESPACE = "propresutils/presentation"
  TEXT_RUN = /\A(?:\\[a-z]+-?\d* ?)+/

  class Refused < StandardError; end
  class Changed < Refused; end

  module_function

  def write(spec, spec_dir)
    workspace = ProStore.workspace_root
    stamps = stamps(workspace)
    current = current(spec)
    current.each { |path, pres| check(path, pres, stamps[path], spec["stamp"]["plan_id"]) }
    built, media = built(spec, spec_dir, current, workspace)
    {"docs" => save(built, spec["stamp"], stamps), "imported" => media.imported}
  end

  def stamps(workspace)
    StateFile.new(workspace, "stamps", "PROPRES_STAMPS")
  end

  def current(spec)
    spec["docs"].to_h { |doc| [doc["path"], presentation(doc["path"])] }
  end

  def built(spec, spec_dir, current, workspace, dry: false)
    themes = themes()
    media = Media.new(workspace, spec_dir, [*current.values, *themes.values], dry: dry)
    [spec["docs"].to_h { |doc| [doc["path"], build(doc, current[doc["path"]], themes, media)] }, media]
  end

  def save(built, stamp, stamps, kept = {})
    results = {}
    ProStore.write(built) { |path, changed| results[path] = changed }
    out = built.map do |path, _|
      stamps[path] = stamp.merge("doc_hash" => doc_hash(path, presentation(path)))
      stamps[path]["kept"] = kept[path] unless kept[path].to_a.empty?
      {"path" => path, "changed" => results[path], "stamp" => stamps[path]}
    end
    stamps.save
    out
  end

  def presentation(path)
    ProStore.each_presentation(path) { |doc_path, pres| return pres if doc_path == path }
    raise Refused, "no presentation at #{path}, make it with bin/presentation new"
  end

  def check(path, pres, stamp, plan_id)
    return unless stamp && stamp["plan_id"] == plan_id
    raise Changed, "#{path} keeps hand edits merged for plan #{plan_id}, merge it instead" if stamp["kept"]
    return if stamp["doc_hash"] == doc_hash(path, pres)
    raise Changed, "#{path} changed since it was built for plan #{plan_id}, merge it instead"
  end

  def doc_hash(path, pres)
    "sha256:#{Digest::SHA256.hexdigest(Outline.doc(path, pres).join("\n"))}"
  end

  def themes
    slides = {}
    ProStore.each_presentation(kind: "Theme") { |_, theme| theme["slides"].each { |slide| slides[slide["name"]] ||= slide } }
    slides
  end

  def build(doc, pres, themes, media)
    path = doc["path"]
    old = pres["cue_group_placements"].to_h { |node| [ProStore.group_uuid(node), node] }
    cues = {}
    nodes = doc["groups"].map do |group|
      node = ProStore.group_node(group["name"], nil, nil)
      node["meta"]["uuid"] = uuid(path, "group", group["name"])
      group["slides"].each_with_index do |slide, i|
        cue = reseed(cue(slide, group["theme"], themes, media, cut: i > 0), uuid(path, "cue", group["name"], i, JSON.generate(slide)))
        cues[cue["uuid"]] = cue
        node["children"] << ProStore.cue_node(cue["uuid"])
      end
      keep_ids(node, old[node["meta"]["uuid"]])
    end
    arrangements = doc["arrangements"].map do |arr|
      {"uuid" => uuid(path, "arrangement", arr["name"]), "name" => arr["name"],
       "group_identifiers_v2" => arr["groups"].map { |name| uuid(path, "group", name) }}
    end
    selected = pres["selected_arrangement"]
    pres.merge("cues" => cues, "cue_group_placements" => nodes, "arrangements" => arrangements,
               "selected_arrangement" => arrangements.any? { |arr| arr["uuid"] == selected } ? selected : nil)
  end

  def keep_ids(node, old)
    return node unless old
    ids = old["children"].to_h { |child| [child.dig("meta", "uuid"), child["id"]] }
    node["children"].each { |child| child["id"] = ids[child.dig("meta", "uuid")] if ids[child.dig("meta", "uuid")] }
    node.merge("id" => old["id"])
  end

  def cue(slide, theme_name, themes, media, cut: false)
    return scripture_cue(slide, themes[theme_name] || raise(Refused, "no theme slide #{theme_name.inspect}"), cut: cut) if slide["kind"] == "scripture"
    path = slide["kind"] == "image" ? media.import(slide["file"]) : media.existing(slide["asset"])
    cue = ProStore.blank_cue
    cue["actions"][0]["label"]["text"] = File.basename(path)
    cue["actions"] << ProStore.media_action(path, media.asset_id(path), *media.size(path), layer: slide["background"] ? 0 : 1)
    cue
  end

  def scripture_cue(slide, theme, cut: false)
    base = ProStore.deep_copy(theme["base_slide"])
    retext(element(base, "Scripture", theme), slide["text"])
    retext(element(base, "Reference", theme), slide["reference"])
    cue = ProStore.blank_cue
    cue["actions"][0]["label"]["text"] = slide["reference"]
    ProStore.slide(cue["actions"][0])["base_slide"] = base
    ProStore.slide(cue["actions"][0])["transition"] = ProStore.cut_transition if cut
    cue["actions"] += ProStore.deep_copy(theme["actions"])
    cue
  end

  def element(base, name, theme)
    base["elements"].find { |e| e.dig("element", "name") == name } ||
      raise(Refused, "theme slide #{theme["name"].inspect} has no #{name} element")
  end

  def retext(element, text)
    body = element["element"]["text"]
    head, _, run = Base64.decode64(body["rtf_data"]["$bytes"]).rpartition("\n\n")
    controls = run[TEXT_RUN] or raise Refused, "can't find the text in #{element.dig("element", "name")}"
    body["rtf_data"] = {"$bytes" => Base64.strict_encode64("#{head}\n\n#{controls}#{rtf_escape(text)}}")}
    attrs = body["attributes"]["custom_attributes"]
    whole = attrs.map { |attr| attr.dig("range", "end") }.max
    body["attributes"]["custom_attributes"] = attrs
      .select { |attr| attr.dig("Attribute", "__tag") != "original_font" && attr["range"] == {"end" => whole, "start" => 0} }
      .map { |attr| attr.merge("range" => {"end" => utf16_length(text), "start" => 0}) }
  end

  def rtf_escape(text)
    text.gsub(/[\\{}]/) { "\\#{_1}" }.gsub("\n", "\\\n").each_char.map do |char|
      next char if char.ord < 128
      char.encode("UTF-16BE").unpack("n*").map { |unit| "\\uc0\\u#{unit > 32767 ? unit - 65536 : unit} " }.join
    end.join
  end

  def utf16_length(text)
    text.encode("UTF-16LE").bytesize / 2
  end

  def reseed(value, id)
    n = 0
    walk = lambda do |v|
      case v
      when Hash then v.to_h { |k, x| [k, k == "uuid" && x.is_a?(String) ? uuid(id, n += 1) : walk.(x)] }
      when Array then v.map { |x| walk.(x) }
      else v
      end
    end
    walk.(value).merge("uuid" => id)
  end

  def uuid(*parts)
    hex = Digest::SHA1.hexdigest([NAMESPACE, *parts].join("\0"))[0, 32]
    hex[12] = "5"
    hex[16] = %w[8 9 a b][hex[16].to_i(16) & 3]
    hex.upcase.unpack("a8a4a4a4a12").join("-")
  end

  class Media
    attr_reader :imported

    def initialize(workspace, spec_dir, docs, dry: false)
      @workspace, @spec_dir, @dry, @imported = workspace, spec_dir, dry, []
      @library = Asset::Library.new(workspace)
      @ids, @sources = {}, {}
      docs.each { |doc| index(doc) }
    end

    def import(file)
      source = File.expand_path(file, @spec_dir)
      entry = @dry ? @library.target(source) : @library.import(source)
      @imported << entry["path"] if entry["imported"]
      @sources[entry["path"]] = source
      entry["path"]
    end

    def existing(path)
      return path if File.file?(File.join(@workspace, path))
      raise Refused, "#{path} isn't in #{@workspace}"
    end

    def asset_id(path)
      @ids[path] ||= ProStore.new_uuid
    end

    def size(path)
      Asset.size(@sources[path] || File.join(@workspace, path))
    end

    private

    def index(value)
      case value
      when Hash
        props = value["TypeProperties"]
        path = props&.dig(props["__tag"], "source", "SourceType", "file", "url", "RelativeFilePath", "local", "path")
        @ids[path] ||= value["asset_id"] if path && value["asset_id"]
        value.each_value { |v| index(v) }
      when Array then value.each { |v| index(v) }
      end
    end
  end
end
