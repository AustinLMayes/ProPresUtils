require 'common'
require_relative 'pro_store'

IN_DIR = ARGV[0]
LIBRARY = ARGV[1]

error "Please provide an input directory!" unless IN_DIR.is_a? String
error "Input directory #{IN_DIR} does not exist!" unless Dir.exist? IN_DIR

arrangement_files = {}
Dir.chdir IN_DIR do
  Dir.glob("**/*.txt").each do |path|
    info "Getting arrangement from #{path}"
    arrangement_files[File.basename(path, ".txt")] = File.readlines(path).map(&:strip)
  end
end

def build_arrangements(pres, lines)
  existing = pres["arrangements"].to_h { |a| [a["name"], a["uuid"]] }
  groups = ProStore.groups(pres)
  arrangements = []
  lines.each do |line|
    if line.start_with? "Arrangement:"
      name = line.match(/Arrangement:\s*"(.*)"/)[1]
      arrangements << {"uuid" => existing[name] || ProStore.new_uuid, "name" => name, "group_identifiers_v2" => []}
    elsif line.length > 0 && arrangements.any?
      group = groups.find { |g| ProStore.group_name(g) == line }
      if group
        arrangements.last["group_identifiers_v2"] << ProStore.group_uuid(group)
      else
        warning " - No cue group named '#{line}' found, skipping"
      end
    end
  end
  arrangements
end

updated = {}
ProStore.each_presentation(LIBRARY) do |path, pres|
  name = File.basename(path)
  lines = arrangement_files.delete(name)
  next if lines.nil?
  info "Updating arrangement for presentation #{name}"
  arrangements = build_arrangements(pres, lines)
  if arrangements == pres["arrangements"]
    info " - No changes needed"
    next
  end
  pres["arrangements"] = arrangements
  updated[path] = pres
end

arrangement_files.each_key { |name| warning "No presentation found for arrangement file #{name}.txt" }

ProStore.write(updated) { |path, changed| info " - Arrangement updated for #{path}" if changed }
