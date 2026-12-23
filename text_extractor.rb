require 'common'
require_relative 'pro_store'
require_relative 'text_clean'

OUT_DIR = ARGV[0]
LIBRARY = ARGV[1]

error "Please provide an output directory!" unless OUT_DIR.is_a? String
Dir.mkdir(OUT_DIR) unless Dir.exist? OUT_DIR

def extract(presentation)
  lines = []
  ProStore.groups(presentation).each do |group|
    content = ProStore.cue_ids(group).filter_map { |id| presentation["cues"][id] }.filter_map { |cue| ProStore.cue_text(cue) }
    next if content.empty?
    lines << ProStore.group_name(group)
    content.each do |plain|
      plain = plain.map do |line|
        # curly apostrophes to straight
        line = TextClean.clean(line.gsub("’", "'"))
        # remove non ASCII characters (keep accented letters)
        line.encode("UTF-8", invalid: :replace, undef: :replace, replace: '')
      end
      lines << plain.join("\n")
      lines << ""
    end
  end
  lines
end

ProStore.each_presentation(LIBRARY) do |path, pres|
  debug "Getting text from #{path}"
  lines = extract(pres)
  next if lines.empty?
  out_path = File.join(OUT_DIR, File.basename(path) + ".txt")
  res = []
  lines.each_with_index do |line, index|
    res << line
    res << "\n" unless index >= lines.length - 2
  end
  if File.exist?(out_path)
    existing = File.read(out_path)
    if existing == res.join
      debug "No changes for #{out_path}, skipping"
      next
    end
  end
  info "Writing text to #{out_path}"
  File.write(out_path, res.join)
end
