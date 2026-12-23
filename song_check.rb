require_relative 'pro_store'
require_relative 'text_clean'

module SongCheck
  LOOKALIKE = /[\u0400-\u04ff\u0080-\u0084\u0086-\u009f\u00ad\u200b-\u200f\u2028-\u202f\u2060-\u2064\ufeff\ufffd]/
  LABEL = /\A(verse|chorus|bridge|tag|refrain|vamp|(pre|post) chorus) ?\d\z/i

  ESCAPE = /\\uc0\\u(\d+) (?!\\u\d)/

  module_function

  def fix(library)
    fixed = {}
    ProStore.each_presentation(library) do |path, pres|
      texts = pres["cues"].values.flat_map { |cue| cue["actions"] }.filter_map { |action| ProStore.slide(action) }
        .flat_map { |slide| slide["base_slide"]["elements"] }.filter_map { |element| element.dig("element", "text") }
      fixed[path] = pres if texts.map { |text| clean(text) }.any?
    end
    ProStore.write(fixed)
    fixed.keys
  end

  def clean(text)
    return unless text["rtf_data"]
    rtf = Base64.decode64(text["rtf_data"]["$bytes"]).force_encoding("UTF-8")
    removed = 0
    plain = rtf.gsub(ESCAPE) do |escape|
      char = [$1.to_i].pack("U")
      cleaned = TextClean.clean(char)
      removed += 1 if cleaned.empty?
      cleaned == char ? escape : cleaned
    end
    return if plain == rtf
    ranges = text["attributes"]["custom_attributes"].map { |attr| attr["range"] }
    return if removed > 0 && ranges.uniq.size > 1
    ranges.each { |range| range["end"] -= removed }
    text["rtf_data"] = {"$bytes" => Base64.strict_encode64(plain)}
  end

  def run(library)
    songs = {}
    ProStore.each_presentation(library) { |path, pres| songs[path] = pres }
    songs.flat_map { |path, pres| problems(pres).map { |problem| "#{path}: #{problem}" } } + duplicates(songs)
  end

  def problems(pres)
    lines = lyrics(pres)
    sections = ProStore.groups(pres).to_h { |group| [ProStore.group_uuid(group), ProStore.group_name(group).to_s] }
    out = []
    out << "no lyrics" if lines.empty?
    out << "a section has no name" if sections.value?("")
    lines.grep(LOOKALIKE).each { |line| out << "hidden or look-alike character in #{line.gsub(LOOKALIKE, "[?]").inspect}" }
    lines.grep(LABEL).each { |line| out << "section name typed as a lyric: #{line.inspect}" }
    out + pres["arrangements"].filter_map { |arr| arrangement(arr, arr["group_identifiers_v2"].map { |id| sections[id].to_s }) }
  end

  def arrangement(arr, order)
    played = order.map { |name| name.downcase.sub(/ \d+\z/, "") }
    return "#{arr["name"].inspect} plays no lyrics" if (played - ["visual", "spacer"]).empty?
    missing = arr["name"][/tag: *(.*)/i, 1].to_s.downcase.split(%r{[/,&+]}).map(&:strip).reject { |tag| played.any? { |name| tag.start_with?(name) } }
    "#{arr["name"].inspect} plays #{order.join(", ")}" if missing.any?
  end

  def duplicates(songs)
    songs.group_by { |_, pres| lyrics(pres) }.reject { |lines, same| lines.empty? || same.size == 1 }
      .map { |_, same| "same lyrics: #{same.map(&:first).join(" and ")}" }
  end

  def lyrics(pres)
    ProStore.groups(pres).flat_map { |group| ProStore.cue_ids(group) }.filter_map { |id| pres["cues"][id] }.flat_map { |cue| ProStore.cue_text(cue) || [] }
  end
end
