require 'date'
require 'fileutils'
require 'json'
require 'time'
require_relative 'presentation_cleanup'
require_relative 'pro_store'
require_relative 'theme_build'

module OneOffs
  LEDGER = File.expand_path("~/.local/state/propresutils/one-offs.json")

  class Refused < StandardError; end

  module_function

  def create(paths, date:)
    ProStore.create(*paths).each do |doc|
      record(doc["uuid"], doc["path"], date.iso8601) if date
    end
  end

  def past(before)
    live = ProStore.ids
    used = PresentationCleanup.others(nil)
    docs = ledger.filter_map do |entry|
      next unless Date.iso8601(entry["date"]) < before
      path = live[entry["uuid"]]
      row = entry.merge("path" => path)
      row["gone"] = true unless path
      row["used_by_a_playlist"] = true if path && used.include?(path)
      row
    end
    {"docs" => docs, "themes" => themes_before(before)}
  end

  def clear(uuids)
    ours = ledger.to_h { |entry| [entry["uuid"], entry] }
    unknown = uuids - ours.keys
    raise Refused, "not in the one-off ledger, so not deleting: #{unknown.join(", ")}" if unknown.any?
    live = ProStore.ids
    paths = uuids.filter_map { |uuid| live[uuid] }
    used = paths & PresentationCleanup.others(nil)
    raise Refused, "a playlist still uses #{used.join(", ")}, so not deleting anything" if used.any?
    ProStore.delete(*paths) if paths.any?
    save(ledger.reject { |entry| uuids.include?(entry["uuid"]) })
    {"deleted" => paths, "already_gone" => uuids.reject { |uuid| live[uuid] }}
  end

  def themes_before(before)
    registry = ThemeBuild.registry(ProStore.workspace_root)
    registry.select { |_, entry| entry["service_at"] && Time.parse(entry["service_at"]).getlocal.to_date < before }
      .map { |name, entry| {"name" => name, "theme" => entry["theme"], "service_at" => entry["service_at"]} }
  end

  def path
    ENV["PROPRES_ONE_OFFS"] || LEDGER
  end

  def ledger
    File.exist?(path) ? JSON.parse(File.read(path)) : []
  end

  def record(uuid, doc_path, date)
    save(ledger.reject { |entry| entry["uuid"] == uuid } << {"uuid" => uuid, "path" => doc_path, "date" => date})
  end

  def save(entries)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.pretty_generate(entries) + "\n")
  end
end
