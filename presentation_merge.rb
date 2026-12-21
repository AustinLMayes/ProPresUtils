require_relative 'presentation_build'

module PresentationMerge
  Refused = PresentationBuild::Refused
  TAKES = %w[doc spec]

  module_function

  def diff(spec, spec_dir)
    workspace = ProStore.workspace_root
    current = PresentationBuild.current(spec)
    fresh, = PresentationBuild.built(spec, spec_dir, current, workspace, dry: true)
    {"docs" => current.map { |path, pres| doc_diff(path, pres, fresh[path]) }}
  end

  def merge(spec, spec_dir, answers)
    workspace = ProStore.workspace_root
    current = PresentationBuild.current(spec)
    dry, = PresentationBuild.built(spec, spec_dir, current, workspace, dry: true)
    takes = current.to_h { |path, pres| [path, takes(doc_diff(path, pres, dry[path]), answers)] }
    fresh, media = PresentationBuild.built(spec, spec_dir, current, workspace)
    merged = current.to_h { |path, pres| [path, combine(path, pres, fresh[path], takes[path])] }
    kept = takes.transform_values { |t| t.values.flat_map { |items| items.select { |_, take| take == "doc" }.keys } }
    docs = PresentationBuild.save(merged, spec["stamp"], PresentationBuild.stamps(workspace), kept)
    {"docs" => docs, "imported" => media.imported}
  end

  def doc_diff(path, pres, fresh)
    {"path" => path, "doc_hash" => PresentationBuild.doc_hash(path, pres),
     "groups" => compare(group_lines(pres), group_lines(fresh)),
     "arrangements" => compare(arrangement_lines(pres), arrangement_lines(fresh))}
  end

  def groups(pres)
    keyed(ProStore.groups(pres)) { |node| ProStore.group_name(node) }
  end

  def arrangements(pres)
    keyed(pres["arrangements"]) { |arr| arr["name"] }
  end

  def keyed(items)
    seen = Hash.new(0)
    items.to_h do |item|
      name = yield(item).to_s
      name = "(unnamed)" if name.empty?
      [(seen[name] += 1) == 1 ? name : "#{name} ##{seen[name]}", item]
    end
  end

  def group_lines(pres)
    groups(pres).transform_values { |node| Outline.cues(pres, node) }
  end

  def arrangement_lines(pres)
    keys = group_keys(pres)
    arrangements(pres).transform_values { |arr| arr["group_identifiers_v2"].map { |id| keys[id] || "?" } }
  end

  def group_keys(pres)
    groups(pres).to_h { |key, node| [ProStore.group_uuid(node), key] }
  end

  def compare(doc, spec)
    order(doc.keys, spec.keys).map do |name|
      status = !spec.key?(name) ? "doc-only" : !doc.key?(name) ? "spec-only" : doc[name] == spec[name] ? "same" : "differs"
      next {"name" => name, "status" => status} if status == "same"
      {"name" => name, "status" => status, "doc" => doc[name], "spec" => spec[name]}
    end
  end

  def order(doc, spec)
    doc.each_with_index.reduce(spec.dup) do |names, (name, i)|
      next names if names.include?(name)
      after = doc[0...i].reverse.find { |prev| names.include?(prev) }
      names.insert(after ? names.index(after) + 1 : 0, name)
    end
  end

  def takes(diff, answers)
    answer = answers["docs"].find { |doc| doc["path"] == diff["path"] } or raise Refused, "no answers for #{diff["path"]}"
    raise Refused, "#{diff["path"]} changed since the diff, diff it again" unless answer["doc_hash"] == diff["doc_hash"]
    %w[groups arrangements].to_h do |kind|
      given = answer[kind].to_h { |item| [[item["name"], item["status"]], item["take"]] }
      open = diff[kind].reject { |item| item["status"] == "same" }
      [kind, open.to_h do |item|
        take = given[[item["name"], item["status"]]]
        raise Refused, "#{kind.chomp("s")} #{item["name"].inspect} needs a take (doc or spec)" unless TAKES.include?(take)
        [item["name"], take]
      end]
    end
  end

  def combine(path, pres, fresh, takes)
    nodes = pick(groups(pres), groups(fresh), takes["groups"])
    nodes = unclash(nodes, path, "group") { |node| node["meta"] }
    cues = nodes.each_with_object({}) do |(_, node, take), all|
      source = take == "doc" ? pres : fresh
      ProStore.cue_ids(node).each { |id| all[id] = source["cues"][id] }
    end
    arrangements = merged_arrangements(pres, fresh, nodes, takes["arrangements"], path)
    selected = pres["selected_arrangement"]
    pres.merge("cues" => cues, "cue_group_placements" => nodes.map { |_, node, _| node }, "arrangements" => arrangements,
               "selected_arrangement" => arrangements.any? { |arr| arr["uuid"] == selected } ? selected : nil)
  end

  def merged_arrangements(pres, fresh, nodes, takes, path)
    uuids = nodes.to_h { |key, node, _| [key, ProStore.group_uuid(node)] }
    keys = {"doc" => group_keys(pres), "spec" => group_keys(fresh)}
    picked = unclash(pick(arrangements(pres), arrangements(fresh), takes), path, "arrangement") { |arr| arr }
    picked.map do |name, arr, take|
      ids = arr["group_identifiers_v2"].filter_map do |id|
        next unless (key = keys[take][id])
        uuids[key] || raise(Refused, "arrangement #{name.inspect} plays group #{key.inspect}, which the merge leaves out")
      end
      arr.merge("group_identifiers_v2" => ids)
    end
  end

  def pick(doc, spec, takes)
    order(doc.keys, spec.keys).filter_map do |key|
      take = takes.fetch(key, "doc")
      item = (take == "doc" ? doc : spec)[key]
      [key, item, take] if item
    end
  end

  def unclash(picked, path, kind)
    held = picked.filter_map { |_, item, take| yield(item)["uuid"] if take == "doc" }
    picked.map do |key, item, take|
      next [key, item, take] unless take == "spec" && held.include?(yield(item)["uuid"])
      item = ProStore.deep_copy(item)
      yield(item)["uuid"] = PresentationBuild.uuid(path, kind, key, "merged")
      [key, item, take]
    end
  end
end
