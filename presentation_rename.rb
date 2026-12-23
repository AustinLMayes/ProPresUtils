require_relative 'pro_store'

module PresentationRename
  PLAYLISTS = %w[PlaylistLibrary PlaylistTemplates]

  class Refused < StandardError; end

  module_function

  def run(renames)
    docs = {}
    renames.each_key { |old| ProStore.each_presentation(old) { |path, pres| docs[path] = pres if path == old } }
    missing = renames.keys - docs.keys
    raise Refused, "no presentation at #{missing.join(", ")}" if missing.any?
    created = ProStore.create(*renames.values).to_h { |doc| [doc["path"], doc["uuid"]] }
    ProStore.write(renames.to_h { |old, new| [new, retitle(new, docs[old].merge("uuid" => created[new]))] })
    playlists = repoint(renames)
    ProStore.delete(*renames.keys)
    {"renamed" => renames, "playlist_items" => playlists}
  end

  def retitle(path, pres)
    title, author = File.basename(path).split(" - ", 2)
    pres["name"] = File.basename(path)
    if pres["ccli"]
      pres["ccli"]["song_title"] = title
      pres["ccli"]["author"] = author if author && author != "Hymn"
    end
    pres
  end

  def repoint(renames)
    files = renames.to_h { |old, new| ["Libraries/#{old}.pro", "Libraries/#{new}.pro"] }
    PLAYLISTS.sum do |kind|
      docs, count = {}, 0
      ProStore.each_presentation(kind: kind) do |path, value|
        found = links(value).select { |link| files[link["path"]] }
        next if found.empty?
        found.each { |link| link["path"] = files[link["path"]] }
        count += found.size
        docs[path] = value
      end
      ProStore.write(docs, kind: kind)
      count
    end
  end

  def links(node)
    case node
    when Hash then (node["path"].is_a?(String) ? [node] : []) + node.values.flat_map { |value| links(value) }
    when Array then node.flat_map { |value| links(value) }
    else []
    end
  end
end
