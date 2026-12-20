require 'json'
require 'net/http'
require 'open3'
require 'rexml/document'
require 'uri'

module Scripture
  INSTALLED = File.expand_path("~/Library/Application Support/RenewedVision/RVBibles/v2")
  ONLINE = %w[KJV ASV WEB BBE YLT DARBY]
  BOOKS = {
    "GEN" => "Genesis", "EXO" => "Exodus", "LEV" => "Leviticus", "NUM" => "Numbers", "DEU" => "Deuteronomy",
    "JOS" => "Joshua", "JDG" => "Judges", "RUT" => "Ruth", "1SA" => "1 Samuel", "2SA" => "2 Samuel", "1KI" => "1 Kings",
    "2KI" => "2 Kings", "1CH" => "1 Chronicles", "2CH" => "2 Chronicles", "EZR" => "Ezra", "NEH" => "Nehemiah",
    "EST" => "Esther", "JOB" => "Job", "PSA" => "Psalm", "PRO" => "Proverbs", "ECC" => "Ecclesiastes",
    "SNG" => "Song of Solomon", "ISA" => "Isaiah", "JER" => "Jeremiah", "LAM" => "Lamentations", "EZK" => "Ezekiel",
    "DAN" => "Daniel", "HOS" => "Hosea", "JOL" => "Joel", "AMO" => "Amos", "OBA" => "Obadiah", "JON" => "Jonah",
    "MIC" => "Micah", "NAM" => "Nahum", "HAB" => "Habakkuk", "ZEP" => "Zephaniah", "HAG" => "Haggai",
    "ZEC" => "Zechariah", "MAL" => "Malachi", "MAT" => "Matthew", "MRK" => "Mark", "LUK" => "Luke", "JHN" => "John",
    "ACT" => "Acts", "ROM" => "Romans", "1CO" => "1 Corinthians", "2CO" => "2 Corinthians", "GAL" => "Galatians",
    "EPH" => "Ephesians", "PHP" => "Philippians", "COL" => "Colossians", "1TH" => "1 Thessalonians",
    "2TH" => "2 Thessalonians", "1TI" => "1 Timothy", "2TI" => "2 Timothy", "TIT" => "Titus", "PHM" => "Philemon",
    "HEB" => "Hebrews", "JAS" => "James", "1PE" => "1 Peter", "2PE" => "2 Peter", "1JN" => "1 John", "2JN" => "2 John",
    "3JN" => "3 John", "JUD" => "Jude", "REV" => "Revelation"
  }
  ALIASES = {
    "psalms" => "PSA", "ps" => "PSA", "pss" => "PSA", "song" => "SNG", "songofsongs" => "SNG", "canticles" => "SNG",
    "jn" => "JHN", "jhn" => "JHN", "mk" => "MRK", "mrk" => "MRK", "lk" => "LUK", "mt" => "MAT", "phil" => "PHP",
    "php" => "PHP", "phm" => "PHM", "philem" => "PHM", "jas" => "JAS", "jud" => "JUD", "jdg" => "JDG", "judg" => "JDG",
    "ezk" => "EZK", "jol" => "JOL", "nam" => "NAM", "revelations" => "REV"
  }
  ROMAN = {"i" => "1", "first" => "1", "ii" => "2", "second" => "2"}
  HEADING = /\A(?:mt|mte|h|toc|ide|rem|s|ms|mr|r|d|cl|cp|sp|imt|is|ip)\d*\z/

  class Failed < StandardError; end

  Reference = Struct.new(:book, :chapter, :first, :last) do
    def self.parse(text)
      m = text.strip.match(/\A(.+?)\.?\s*(\d+):(\d+)(?:\s*[-–]\s*(\d+))?\z/) or raise Failed, "#{text}: not a Book C:V reference"
      book = Scripture.book_code(m[1]) or raise Failed, "#{text}: unknown book #{m[1].inspect}"
      first = m[3].to_i
      new(book, m[2].to_i, first, (m[4] || first).to_i)
    end

    def label(verse)
      "#{BOOKS[book]} #{chapter}:#{verse}"
    end

    def to_s
      first == last ? label(first) : "#{label(first)}-#{last}"
    end

    def verses
      (first..last).to_a
    end
  end

  class Bible
    def initialize(dirs: [ENV["PROPRES_BIBLES"] || INSTALLED], http: Scripture.method(:get))
      @http = http
      @installed = dirs.flat_map { |dir| Dir.glob(File.join(dir, "*.rvbible")) }.to_h { |file| [abbreviation(file), file] }
      @books = {}
    end

    def lookup(text, translation: "KJV", quote: nil)
      ref = Reference.parse(text)
      translation = translation.upcase
      source, verses = sourced(ref, translation) || notes(ref, quote)
      raise Failed, "#{ref}: no installed or online #{translation}, and no --quote to take from the notes" if source.nil?
      res = {"reference" => ref.to_s, "translation" => translation, "source" => source, "verses" => verses}
      quote && source != "notes" ? res.merge("quote" => Scripture.compare(quote, verses.map { |v| v["text"] }.join(" "))) : res
    end

    def match(text, quote)
      ref = Reference.parse(text)
      scores = (@installed.keys | ONLINE).filter_map do |translation|
        source, verses = sourced(ref, translation)
        next if verses.nil?
        {"translation" => translation, "source" => source, "score" => Scripture.compare(quote, verses.map { |v| v["text"] }.join(" "))["score"]}
      rescue Failed
        nil
      end
      scores.sort_by.with_index { |s, i| [-s["score"], i] }
    end

    private

    def sourced(ref, translation)
      if @installed[translation]
        ["installed", installed(ref, translation)]
      elsif ONLINE.include?(translation) && (verses = online(ref, translation))
        ["online", verses]
      end
    end

    def notes(ref, quote)
      return if quote.nil?
      ["notes", [{"reference" => ref.label(ref.first), "text" => quote}]]
    end

    def installed(ref, translation)
      chapter = (@books[[translation, ref.book]] ||= usx_verses(unzip(@installed[translation], "USX/#{ref.book}.usx")))
      ref.verses.map do |verse|
        text = chapter[[ref.chapter, verse]] or raise Failed, "#{ref.label(verse)}: not in the installed #{translation}"
        {"reference" => ref.label(verse), "text" => text}
      end
    end

    def online(ref, translation)
      body = @http.call("https://bible-api.com/#{URI.encode_www_form_component(ref.to_s)}?translation=#{translation.downcase}")
      return if body.nil?
      found = JSON.parse(body)["verses"].to_h { |v| [v["verse"], Scripture.squeeze(v["text"])] }
      return unless ref.verses.all? { |verse| found[verse] }
      ref.verses.map { |verse| {"reference" => ref.label(verse), "text" => found[verse]} }
    end

    def abbreviation(file)
      REXML::Document.new(unzip(file, "metadata.xml")).elements["//identification/abbreviation"].text.strip.upcase
    end

    def unzip(file, entry)
      out, err, status = Open3.capture3("unzip", "-p", file, entry)
      raise Failed, "#{File.basename(file)}: #{entry}: #{err.strip}" unless status.success?
      out.force_encoding("UTF-8").delete_prefix("\uFEFF")
    end

    def usx_verses(xml)
      verses = Hash.new { |h, k| h[k] = +"" }
      at = {}
      walk = lambda do |node|
        node.children.each do |child|
          if child.is_a?(REXML::Text)
            verses[[at[:chapter], at[:verse]]] << child.value if at[:verse]
            next
          end
          next unless child.is_a?(REXML::Element)
          case child.name
          when "chapter" then at = {chapter: child["number"].to_i} if child["number"]
          when "verse" then at[:verse] = child["eid"] ? nil : child["number"].to_i
          when "note", "figure" then next
          when "para"
            next if child["style"].to_s.match?(HEADING)
            verses[[at[:chapter], at[:verse]]] << " " if at[:verse]
            walk.(child)
          else walk.(child)
          end
        end
      end
      walk.(REXML::Document.new(xml).root)
      verses.transform_values { |text| Scripture.squeeze(text) }
    end
  end

  module_function

  def book_code(name)
    key = name.downcase.sub(/\A(iii|ii|i|first|second|third)\b/) { |n| ROMAN.fetch(n, "3") }.gsub(/[^a-z0-9]/, "")
    names = BOOKS.transform_values { |book| book.downcase.delete(" ") }
    prefixed = names.select { |_, book| book.start_with?(key) }.keys
    ALIASES[key] || names.key(key) || (prefixed.first if prefixed.size == 1)
  end

  def squeeze(text)
    text.gsub(/\s+/, " ").gsub(/\s+([,.;:!?’”)])/, '\1').strip
  end

  def words(text)
    text.downcase.tr("‘’“”", "''\"\"").gsub(/[^a-z0-9' ]/, " ").delete("'").split
  end

  def compare(quote, verse)
    q, v = words(quote), words(verse)
    return {"match" => "full", "score" => 1.0} if q == v
    return {"match" => "partial", "score" => 1.0} if !q.empty? && v.each_cons(q.size).include?(q)
    {"match" => "none", "score" => (lcs(q, v).to_f / [q.size, 1].max).round(3)}
  end

  def lcs(a, b)
    row = Array.new(b.size + 1, 0)
    a.each do |x|
      prev = 0
      b.each_with_index do |y, j|
        prev, row[j + 1] = row[j + 1], x == y ? prev + 1 : [row[j + 1], row[j]].max
      end
    end
    row.last
  end

  def get(url)
    res = Net::HTTP.get_response(URI(url))
    res.is_a?(Net::HTTPSuccess) ? res.body : nil
  rescue SocketError, SystemCallError, Net::OpenTimeout, Net::ReadTimeout
    nil
  end
end
