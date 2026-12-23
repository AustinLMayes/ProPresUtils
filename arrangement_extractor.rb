require 'common'
require_relative 'pro_store'
require_relative 'text_clean'

OUT_DIR = ARGV[0]
LIBRARY = ARGV[1]

error "Please provide an output directory!" unless OUT_DIR.is_a? String
Dir.mkdir(OUT_DIR) unless Dir.exist? OUT_DIR

def extract(presentation)
  groups = ProStore.groups(presentation).to_h { |group| [ProStore.group_uuid(group), ProStore.group_name(group)] }
  lines = []
  presentation["arrangements"].each do |arrangement|
    lines << "Arrangement: \"#{arrangement["name"]}\""
    arrangement["group_identifiers_v2"].each do |id|
      group_name = groups[id]
      next if group_name == "Group"
      lines << group_name
    end
    lines << ""
  end
  lines
end

ProStore.each_presentation(LIBRARY) do |path, pres|
  info "Getting text from #{path}"
  lines = extract(pres)
  next if lines.empty?
  out_path = File.join(OUT_DIR, File.basename(path) + ".txt")
  res = TextClean.clean(lines.join("\n"))
  if File.exist?(out_path) && File.read(out_path) == res
    debug "No changes for #{out_path}, skipping"
    next
  end
  info "Writing text to #{out_path}"
  File.write(out_path, res)
end
