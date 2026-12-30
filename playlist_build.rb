require 'date'
require 'fileutils'
require 'json'
require_relative 'pro_store'

module PlaylistBuild
  TOKEN = /v\d+(?:\.\d+)*(?![\w.])/i
  DATED = /\A(\d{1,2})\.(\d{1,2})\.(\d{2}) /
  ISO_DATED = /(\d{4})-(\d{2})-(\d{2})\z/
  DAY_NAMED = /\A(?:(?:Sun|Mon|Tue|Wed|Thu|Fri|Sat)\. )?(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\. (\d{1,2})(?:st|nd|rd|th)(?: [AP]M)?\z/i
  LEDGER =File.expand_path("~/.local/state/propresutils/playlists.json")
  WORDLESS = %w[intro turnaround interlude instrumental vamp ending outro].freeze

  class Refused < StandardError; end

  module_function

  def write(spec, date:)
    templates = ProStore.read("PlaylistTemplates")["templates"]
    template = spec["template"] ? templates.find { |t| t["name"] == spec["template"] } : from_slots(templates, spec["slots"])
    raise Refused, "no playlist template #{spec["template"].inspect}" unless template
    arrangements = spec["slots"].map { |slot| slot["doc"] }.uniq.to_h { |doc| [doc, arrangements_of(doc)] }
    built = items(template, spec["slots"], arrangements)
    changed = false
    library, node = place(ProStore.read("PlaylistLibrary"), spec["name"], built[:items])
    ProStore.write([[nil, library]], kind: "PlaylistLibrary") { |_, c| changed = c }
    uuid = node["meta"]["uuid"]
    record(uuid, spec["name"], date, sequence(node["children"]))
    {"playlist" => spec["name"], "uuid" => uuid, "changed" => changed, "missing" => built[:missing]}
  end

  def remove(names, template_named: false)
    clashing = names & template_names
    if clashing.any? && !template_named
      raise Refused, "#{clashing.map(&:inspect).join(", ")} shares a template's name; " \
                     "pass --template-named to remove the playlist anyway (templates are never touched)"
    end
    library = ProStore.deep_copy(ProStore.read("PlaylistLibrary"))
    missing = names.reject { |name| find_playlist(library["playlists"], name) }
    raise Refused, "no playlist #{missing.map(&:inspect).join(", ")}" if missing.any?
    drop(library["playlists"]) { |node| names.include?(node.dig("meta", "name")) }
    ProStore.write([[nil, library]], kind: "PlaylistLibrary")
    {"removed" => names}
  end

  def rename(old, new)
    library = ProStore.deep_copy(ProStore.read("PlaylistLibrary"))
    node = find_playlist(library["playlists"], old) or raise Refused, "no playlist #{old.inspect}"
    raise Refused, "#{new.inspect} is already a playlist" if find_playlist(library["playlists"], new)
    raise Refused, "#{new.inspect} is a template's name" if template_names.include?(new)
    node["meta"]["name"] = new
    ProStore.write([[nil, library]], kind: "PlaylistLibrary")
    uuid = node["meta"]["uuid"]
    entry = ledger.find { |e| e["uuid"] == uuid } and record(uuid, new, entry["date"], entry["items"])
    {"renamed" => old, "to" => new, "uuid" => uuid}
  end

  def backfill(name, date)
    node = find_playlist(ProStore.read("PlaylistLibrary")["playlists"], name) or raise Refused, "no playlist #{name.inspect}"
    raise Refused, "#{name.inspect} is a template's name" if template_names.include?(name)
    record(node["meta"]["uuid"], name, date.iso8601, sequence(node["children"]))
    {"recorded" => name, "uuid" => node["meta"]["uuid"], "date" => date.iso8601}
  end

  def past(before)
    ours = ledger.to_h { |e| [e["uuid"], e] }
    templates = template_names
    due = {"remove" => [], "ask" => []}
    playlists(ProStore.read("PlaylistLibrary")["playlists"]).each do |uuid, name|
      entry = ours[uuid]
      date = entry ? Date.iso8601(entry["date"]) : named_date(name, before)
      next unless date && date < before
      row = {"name" => name, "uuid" => uuid, "date" => date.iso8601}
      if entry.nil? then due["ask"] << row.merge("why" => "not in the ledger")
      elsif templates.include?(name) then due["ask"] << row.merge("why" => "named like a template")
      else due["remove"] << row
      end
    end
    due
  end

  def clear(before)
    due = past(before)
    return {"removed" => [], "ask" => due["ask"]} if due["remove"].empty?
    uuids = due["remove"].map { |row| row["uuid"] }
    library = ProStore.deep_copy(ProStore.read("PlaylistLibrary"))
    drop(library["playlists"]) { |node| uuids.include?(node.dig("meta", "uuid")) }
    ProStore.write([[nil, library]], kind: "PlaylistLibrary")
    save_ledger(ledger.reject { |e| uuids.include?(e["uuid"]) })
    {"removed" => due["remove"], "ask" => due["ask"]}
  end

  def named_date(name, near)
    if (m = name.match(DATED))
      month, day, year = m.captures.map(&:to_i)
      return Date.valid_date?(2000 + year, month, day) ? Date.new(2000 + year, month, day) : nil
    end
    if (m = name.match(ISO_DATED))
      return Date.valid_date?(*m.captures.map(&:to_i)) ? Date.new(*m.captures.map(&:to_i)) : nil
    end
    m = name.match(DAY_NAMED) or return nil
    month = Date::ABBR_MONTHNAMES.index(m[1].capitalize)
    day = m[2].to_i
    (near.year - 1..near.year + 1).filter_map { |y| Date.new(y, month, day) if Date.valid_date?(y, month, day) }
      .min_by { |date| (date - near).abs }
  end

  def ledger_path
    ENV["PROPRES_PLAYLIST_LEDGER"] || LEDGER
  end

  def ledger
    File.exist?(ledger_path) ? JSON.parse(File.read(ledger_path)) : []
  end

  def record(uuid, name, date, items)
    entry = {"uuid" => uuid, "name" => name, "date" => date}
    entry["items"] = items if items
    save_ledger(ledger.reject { |e| e["uuid"] == uuid } << entry)
  end

  def sequence(nodes)
    nodes.map do |node|
      type = node.dig("meta", "Kind", "item", "ItemType")
      [type["__tag"], node.dig("meta", "name"), doc_of("ItemType" => type)].compact
    end
  end

  def save_ledger(entries)
    FileUtils.mkdir_p(File.dirname(ledger_path))
    File.write(ledger_path, JSON.pretty_generate(entries) + "\n")
  end

  def template_names
    ProStore.read("PlaylistTemplates")["templates"].map { |t| t["name"] }
  end

  def playlists(nodes)
    nodes.flat_map do |node|
      own = node.dig("meta", "Kind", "__tag") == "playlist" ? [[node.dig("meta", "uuid"), node.dig("meta", "name")]] : []
      own + playlists(node["children"])
    end
  end

  def drop(nodes, &doomed)
    nodes.reject! { |node| node.dig("meta", "Kind", "__tag") == "playlist" && doomed.call(node) }
    nodes.each { |node| drop(node["children"], &doomed) }
  end

  def from_slots(templates, slots)
    headers = templates.flat_map { |t| t["playlist_items"] }.select { |item| header?(item) }
    raise Refused, "no template has a header to copy" if headers.empty?
    names = slots.map { |slot| slot["slot"] }.uniq
    named = names.to_h { |name| [name, headers.find { |header| header["name"] == name }] }
    taken = named.values.compact.map { |header| color(header) }
    spare = headers.uniq { |header| color(header) }.reject { |header| taken.include?(color(header)) }
    spare = headers if spare.empty?
    spare = spare.cycle
    {"playlist_items" => names.map { |name| (named[name] || spare.next).merge("name" => name) }}
  end

  def color(header)
    header.dig("ItemType", "header", "color")
  end

  def arrangements_of(doc)
    pres = presentation(doc)
    pres && (pres["arrangements"] || [])
  end

  def presentation(doc)
    ProStore.each_presentation(doc) { |path, pres| return pres if path == doc }
    nil
  end

  def songs(title, library)
    paths = []
    ProStore.each_presentation(library) { |path, _| paths << path }
    [false, true].each do |loose|
      docs = paths.select { |path| stems(path).any? { |stem| song_key(stem, loose) == song_key(title, loose) } }
      return docs.sort unless docs.empty?
    end
    []
  end

  def stems(path)
    parts = File.basename(path).split(" - ")
    (1..parts.size).map { |n| parts.first(n).join(" - ") }
  end

  def song_key(name, loose = false)
    name = name.gsub(/\([^)]*\)/, "") if loose
    name.unicode_normalize(:nfkd).downcase.gsub(/[^a-z0-9 ]/, "").squeeze(" ").strip
  end

  def resolve_arrangement(pco, names)
    return nil if pco.nil?
    return pco if names.include?(pco)
    token = pco[TOKEN] or return nil
    matches = names.select { |name| name[/\A#{TOKEN}/]&.casecmp?(token) }
    matches.one? ? matches.first : nil
  end

  def numbered(labels)
    labels.map { |label| label.downcase.strip }.map { |label| label.match?(/\d\z/) ? label : "#{label} 1" }
  end

  def match_arrangement(pres, pco, sequence)
    resolved = resolve_arrangement(pco, (pres["arrangements"] || []).map { |arr| arr["name"] })
    return {"resolved" => resolved} if resolved.nil? || sequence.empty?
    ours = order(pres, resolved)
    return {"resolved" => resolved} if same_order?(sequence, ours, worded(pres).values)
    {"resolved" => nil, "differs" => {"arrangement" => resolved, "plan" => numbered(sequence), "doc" => numbered(ours)}}
  end

  def same_order?(plan, ours, worded = ours)
    plan = numbered(plan)
    sections = numbered(worded).map { |label| section(label) }
    plays?(plan, numbered(ours), plan.uniq.to_h { |label| [label, readings(label, plan, sections)] })
  end

  def section(label)
    label.sub(/ \d+\z/, "")
  end

  def plays?(plan, ours, readings)
    return ours.empty? if plan.empty?
    label, *rest = plan
    readings[label].any? do |groups|
      ours.first(groups.size) == groups && plays?(rest, ours.drop(groups.size), readings.merge(label => [groups]))
    end
  end

  def readings(label, plan, sections)
    name = section(label)
    found = [[label]]
    found << [] if WORDLESS.include?(name) && !sections.include?(name)
    found << [label, label] if name == "refrain"
    others = plan.any? { |other| other != label && other.start_with?("#{name} ") }
    found << [label, label.succ] if label == "#{name} 1" && name != "verse" && !others
    found
  end

  def worded(pres)
    groups = ProStore.groups(pres).select { |group| pres["cues"].values_at(*ProStore.cue_ids(group)).compact.any? { |cue| ProStore.cue_text(cue) } }
    groups.to_h { |group| [ProStore.group_uuid(group), ProStore.group_name(group).to_s] }
  end

  def order(pres, name)
    names = worded(pres)
    arrangement = pres["arrangements"].find { |arr| arr["name"] == name }
    arrangement["group_identifiers_v2"].filter_map { |id| names[id] }
  end

  def items(template, slots, arrangements)
    sections = sections(template["playlist_items"])
    missing = []
    slots.each do |slot|
      targets = sections.select { |section| section[:name] == slot["slot"] }
      raise Refused, "no #{slot["slot"].inspect} header in #{template["name"]}" if targets.empty?
      arrs = arrangements[slot["doc"]]
      next missing << slot.merge("missing" => "doc") if arrs.nil?
      uuid = arrs.find { |arr| arr["name"] == slot["arrangement"] }&.dig("uuid")
      missing << slot.merge("missing" => "arrangement") if slot["arrangement"] && uuid.nil?
      fill(targets, slot, presentation_item(slot["doc"], uuid))
    end
    {items: sections.flat_map { |section| section[:items].map { |entry| tidy(entry[:item]) } }, missing: missing}
  end

  def sections(template_items)
    template_items.each_with_object([]) do |item, sections|
      sections << {name: item["name"], items: []} if header?(item)
      sections << {name: nil, items: []} if sections.empty?
      sections.last[:items] << {item: ProStore.deep_copy(item), filled: header?(item)}
    end
  end

  def fill(sections, slot, item)
    open = sections.flat_map { |section| section[:items] }.reject { |entry| entry[:filled] }
    entry = open.find { |e| doc_of(e[:item]) == slot["doc"] } || open.find { |e| tag(e[:item]) == "placeholder" }
    if entry.nil?
      raise Refused, "#{slot["slot"].inspect} is in the template more than once and has no placeholder left for #{slot["doc"]}" if sections.size > 1
      sections[0][:items] << (entry = {})
    end
    entry.replace(item: item, filled: true)
  end

  def tidy(item)
    return item unless tag(item) == "presentation"
    presentation_item(doc_of(item), item.dig("ItemType", "presentation", "arrangement"))
  end

  def presentation_item(doc, arrangement)
    {"name" => File.basename(doc), "is_hidden" => false, "ItemType" => {"__tag" => "presentation", "presentation" => {
      "arrangement_name" => "", "arrangement" => arrangement, "content_destination" => 0,
      "document_path" => {
        "RelativeFilePath" => {"__tag" => "local", "local" => {"root" => 10, "path" => "Libraries/#{doc}.pro"}},
        "platform" => 1, "Storage" => nil
      }
    }}}
  end

  def place(library, name, items)
    library = ProStore.deep_copy(library)
    node = find_playlist(library["playlists"], name) || new_playlist(library, name)
    old = node["children"]
    node["children"] = items.map { |item| item_node(item, take(old, item)) }
    [library, node]
  end

  def find_playlist(nodes, name)
    nodes.each do |node|
      return node if node.dig("meta", "Kind", "__tag") == "playlist" && node.dig("meta", "name") == name
      found = find_playlist(node["children"], name) and return found
    end
    nil
  end

  def new_playlist(library, name)
    node = {"meta" => {"uuid" => ProStore.new_uuid, "name" => name,
                       "Kind" => {"__tag" => "playlist", "playlist" => {"LinkData" => {"__tag" => nil}}}}, "children" => []}
    group = library["playlists"].find { |n| n.dig("meta", "Kind", "__tag") == "group" }
    (group ? group["children"] : library["playlists"]) << node
    node
  end

  def take(nodes, item)
    i = nodes.index do |node|
      type = node.dig("meta", "Kind", "item", "ItemType")
      node.dig("meta", "name") == item["name"] && type["__tag"] == tag(item) && doc_of("ItemType" => type) == doc_of(item)
    end
    i && nodes.delete_at(i)
  end

  def item_node(item, reuse)
    node = {"meta" => {"uuid" => reuse ? reuse.dig("meta", "uuid") : ProStore.new_uuid, "name" => item["name"],
                       "Kind" => {"__tag" => "item", "item" => {"is_hidden" => item["is_hidden"], "ItemType" => item["ItemType"]}}},
            "children" => []}
    reuse ? node.merge("id" => reuse["id"]) : node
  end

  def header?(item)
    tag(item) == "header"
  end

  def tag(item)
    item.dig("ItemType", "__tag")
  end

  def doc_of(item)
    path = item.dig("ItemType", "presentation", "document_path", "RelativeFilePath", "local", "path")
    path&.delete_prefix("Libraries/")&.delete_suffix(".pro")
  end
end
