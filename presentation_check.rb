require 'date'
require 'set'
require 'time'
require_relative 'playlist_build'
require_relative 'pro_store'
require_relative 'scripture'
require_relative 'theme_build'

module PresentationCheck
  SERMON = "Service Elements/_SERMON - SUNDAY"
  PAIR = /\A(S - .+?) (?:NO )?TITLE\z/

  Result = Struct.new(:area, :subject, :summary, :problems) do
    def ok?
      problems.empty?
    end

    def lines
      return ["PASS #{area} #{subject}: #{summary}"] if ok?
      problems.map { |problem| "FAIL #{area} #{subject}: #{problem}" }
    end
  end

  module_function

  def default_date(today = Date.today)
    upcoming = PlaylistBuild.ledger.map { |entry| Date.iso8601(entry["date"]) }.select { |date| date >= today }
    upcoming.min || today + (7 - today.wday) % 7
  end

  def built?(date)
    PlaylistBuild.ledger.any? { |entry| entry["date"] == date.iso8601 }
  end

  def run(date)
    entries = PlaylistBuild.ledger.select { |entry| entry["date"] == date.iso8601 }
    library = ProStore.read("PlaylistLibrary")["playlists"]
    playlists = entries.map { |entry| [entry, find(library, entry["uuid"])] }
    paths = ProStore.ids.values.to_set
    docs = playlists.flat_map { |_, node| node ? node["children"].filter_map { |item| doc_of(item) } : [] }
    docs << SERMON if date.sunday?
    docs = docs.uniq.select { |doc| paths.include?(doc) }.to_h { |doc| [doc, PlaylistBuild.presentation(doc)] }
    pairs = pairs(date, docs.values)
    themes = ThemeBuild.themes
    [
      *(pairs.empty? ? [no_pair(date)] : pairs.map { |pair| theme_pair(themes, pair) }),
      *(date.sunday? && !docs[SERMON] ? [Result.new("sermon", SERMON, nil, ["no #{SERMON} in the store"])] : []),
      *docs.filter_map { |path, pres| scripture(path, pres) },
      *(entries.empty? ? [no_playlist(date)] : playlists.map { |entry, node| playlist(entry, node, paths, docs) })
    ]
  end

  def pairs(date, presentations)
    named = presentations.flat_map { |pres| (pres["arrangements"] || []).filter_map { |arr| arr["name"][PAIR, 1] } }
    registry = ThemeBuild.registry(ProStore.workspace_root)
    dated = registry.select { |_, entry| entry["service_at"] && Time.parse(entry["service_at"]).getlocal.to_date == date }
    (named + dated.keys).uniq
  end

  def no_pair(date)
    Result.new("theme", "pair", nil, ["no sermon arrangement or bin/theme record names a theme pair for #{date.iso8601}"])
  end

  def theme_pair(themes, pair)
    names = ThemeBuild.slide_names(pair)
    path, doc = themes.find { |_, theme| names.any? { |name| ThemeBuild.find(theme, name) } }
    return Result.new("theme", pair, nil, ["no #{names.join(" or ")} slide in any theme"]) unless doc
    at = names.map { |name| doc["slides"].index { |slide| slide["name"] == name } }
    problems = names.zip(at).select { |_, i| i.nil? }.map { |name, _| "no #{name} slide in #{path}" }
    problems << "#{names[0]} isn't right above #{names[1]} in #{path}, run bin/theme order" if at.all? && at[0] + 1 != at[1]
    names.zip(at).each do |name, i|
      next unless i
      elements = doc["slides"][i]["base_slide"]["elements"]
      %w[Scripture Reference].each do |element|
        n = elements.count { |e| e.dig("element", "name") == element }
        problems << "#{name} has #{n} #{element} elements, not 1" unless n == 1
      end
    end
    Result.new("theme", pair, "#{names[0]} above #{names[1]}, one Scripture and one Reference each", problems)
  end

  def scripture(path, pres)
    slides = 0
    problems = []
    (pres["cue_group_placements"] ? ProStore.groups(pres) : []).each do |group|
      name = ProStore.group_name(group).to_s
      passage = reference(name)
      ProStore.cue_ids(group).each_with_index do |id, i|
        cue = pres["cues"][id] or next
        elements = cue["actions"].filter_map { |action| ProStore.slide(action) }.flat_map { |slide| slide["base_slide"]["elements"] }
        texts = elements.group_by { |e| e.dig("element", "name") }.slice("Scripture", "Reference")
          .transform_values { |found| found.map { |e| ProStore.element_lines(e).join(" ") } }
        next if texts.empty?
        slides += 1
        where = "#{name.empty? ? "unnamed group" : name} slide #{i + 1} (#{cue.dig("actions", 0, "label", "text") || id})"
        problems.concat(slide_problems(texts, passage).map { |problem| "#{where}: #{problem}" })
      end
    end
    return if slides.zero? && path != SERMON
    Result.new("sermon", path, "#{slides} scripture slides, one Scripture and one matching Reference each", problems)
  end

  def slide_problems(texts, passage)
    scripture, refs = texts.fetch("Scripture", []), texts.fetch("Reference", [])
    problems = []
    problems << "#{scripture.size} Scripture elements, not 1" unless scripture.size == 1
    problems << "#{refs.size} Reference elements, not 1" unless refs.size == 1
    problems << "empty Scripture" if scripture.any?(&:empty?)
    refs.uniq.each do |text|
      if text.match?(/\b0:0\b/) then problems << "placeholder Reference #{text.inspect}"
      elsif !(shown = reference(text)) then problems << "Reference #{text.inspect} isn't a Book C:V reference"
      elsif passage && !within?(shown, passage) then problems << "Reference #{text.inspect} isn't in #{passage}"
      end
    end
    problems
  end

  def reference(text)
    Scripture::Reference.parse(text)
  rescue Scripture::Failed
    nil
  end

  def within?(shown, passage)
    shown.book == passage.book && shown.chapter == passage.chapter && shown.first >= passage.first && shown.last <= passage.last
  end

  def no_playlist(date)
    Result.new("playlist", date.iso8601, nil, ["no playlist recorded for #{date.iso8601}, bin/playlist write records one"])
  end

  def playlist(entry, node, paths, docs)
    return Result.new("playlist", entry["name"], nil, ["recorded playlist #{entry["uuid"]} isn't in the library"]) unless node
    problems = node["children"].each_with_index.filter_map do |item, i|
      doc = doc_of(item) or next
      label = "item #{i + 1} (#{item.dig("meta", "name")})"
      next "#{label}: #{doc} isn't in the store" unless paths.include?(doc)
      arrangement = item.dig("meta", "Kind", "item", "ItemType", "presentation", "arrangement")
      next unless arrangement && docs[doc]
      "#{label}: arrangement #{arrangement} isn't in #{doc}" if (docs[doc]["arrangements"] || []).none? { |arr| arr["uuid"] == arrangement }
    end
    live = PlaylistBuild.sequence(node["children"])
    summary = "#{live.size} items, all resolve, "
    if (built = entry["items"])
      summary += "in the order the build wrote"
      at = (0...[built.size, live.size].max).find { |i| built[i] != live[i] }
      problems << "item #{at + 1} is #{describe(live[at])}, the build wrote #{describe(built[at])}" if at
    else
      summary += "order not recorded (built before bin/playlist write kept it)"
    end
    Result.new("playlist", entry["name"], summary, problems)
  end

  def describe(step)
    step ? "#{step[0]} #{step[1].inspect}" : "nothing"
  end

  def find(nodes, uuid)
    nodes.each do |node|
      return node if node.dig("meta", "Kind", "__tag") == "playlist" && node.dig("meta", "uuid") == uuid
      found = find(node["children"], uuid) and return found
    end
    nil
  end

  def doc_of(node)
    PlaylistBuild.doc_of("ItemType" => node.dig("meta", "Kind", "item", "ItemType"))
  end
end
