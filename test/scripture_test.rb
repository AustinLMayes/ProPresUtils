require 'minitest/autorun'
require 'json'
require 'open3'
require 'tmpdir'
require_relative '../scripture'

class ScriptureTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  USX = <<~XML
    <usx version="2.0"><book code="JHN" style="id">John</book><para style="mt">John</para>
    <chapter number="3" style="c" />
    <para style="p"><verse number="16" style="v" />For God so <char style="wj">loved</char> the world<note caller="+" style="f">Or thus</note>,</para>
    <para style="q"> that he gave his Son.</para><para style="s">God sends</para>
    <para style="p"><verse number="17" style="v" />For God sent not his Son to condemn.</para>
    <chapter number="4" style="c" /><para style="p"><verse number="16" style="v" />Wrong chapter.</para></usx>
  XML
  KJV_JOHN_3_16 = "For God so loved the world, that he gave his only begotten Son, that whosoever believeth in him should not perish, but have everlasting life."

  def setup
    @dir = Dir.mktmpdir
    build = File.join(@dir, "build")
    FileUtils.mkdir_p(File.join(build, "USX"))
    File.write(File.join(build, "metadata.xml"), "<DBLMetadata><identification><abbreviation>tst</abbreviation></identification></DBLMetadata>")
    File.write(File.join(build, "USX/JHN.usx"), USX)
    _, err, status = Open3.capture3("zip", "-qr", File.join(@dir, "tst-en.rvbible"), "metadata.xml", "USX", chdir: build)
    assert status.success?, err
    @urls = []
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def bible(online = {})
    http = lambda do |url|
      @urls << url
      online[url[/translation=(\w+)/, 1]]
    end
    Scripture::Bible.new(dirs: [@dir], http: http)
  end

  def online_verse(text)
    JSON.generate({"verses" => [{"book_id" => "JHN", "chapter" => 3, "verse" => 16, "text" => "#{text}\n"}]})
  end

  def test_parses_book_names_and_abbreviations
    {
      "1 Cor 13:4-5" => ["1CO", 13, 4, 5, "1 Corinthians 13:4"], "Ps 23:1" => ["PSA", 23, 1, 1, "Psalm 23:1"],
      "Phil. 4:13" => ["PHP", 4, 13, 13, "Philippians 4:13"], "Jn 3:16" => ["JHN", 3, 16, 16, "John 3:16"],
      "Song of Solomon 2:4" => ["SNG", 2, 4, 4, "Song of Solomon 2:4"], "II Timothy 3:16" => ["2TI", 3, 16, 16, "2 Timothy 3:16"],
      "Philemon 1:6" => ["PHM", 1, 6, 6, "Philemon 1:6"]
    }.each do |text, (book, chapter, first, last, label)|
      ref = Scripture::Reference.parse(text)
      assert_equal [book, chapter, first, last], [ref.book, ref.chapter, ref.first, ref.last], text
      assert_equal label, ref.label(first), text
    end
    assert_raises(Scripture::Failed) { Scripture::Reference.parse("Hezekiah 1:1") }
    assert_raises(Scripture::Failed) { Scripture::Reference.parse("John 3") }
  end

  def test_installed_bible_comes_first
    res = bible.lookup("John 3:16-17", translation: "tst")
    assert_equal "installed", res["source"]
    assert_equal "TST", res["translation"]
    assert_equal [{"reference" => "John 3:16", "text" => "For God so loved the world, that he gave his Son."},
      {"reference" => "John 3:17", "text" => "For God sent not his Son to condemn."}], res["verses"]
    assert_empty @urls
  end

  def test_online_when_not_installed
    res = bible("web" => online_verse("For God so loved the world.")).lookup("John 3:16", translation: "WEB")
    assert_equal "online", res["source"]
    assert_equal [{"reference" => "John 3:16", "text" => "For God so loved the world."}], res["verses"]
    assert_equal 1, @urls.size
  end

  def test_notes_when_no_bible_has_it
    res = bible.lookup("John 3:16", translation: "NKJV", quote: "For God so loved the world")
    assert_equal "notes", res["source"]
    assert_equal [{"reference" => "John 3:16", "text" => "For God so loved the world"}], res["verses"]
    refute res.key?("quote"), "a quote taken from the notes can't be checked against itself"
    assert_empty @urls
  end

  def test_fails_without_any_source
    error = assert_raises(Scripture::Failed) { bible.lookup("John 3:16", translation: "NKJV") }
    assert_includes error.message, "NKJV"
  end

  def test_quote_is_full_partial_or_neither
    assert_equal "full", bible.lookup("John 3:16", translation: "TST", quote: "for God so loved the world that he gave his Son")["quote"]["match"]
    assert_equal "partial", bible.lookup("John 3:16", translation: "TST", quote: "“For God so loved the world”")["quote"]["match"]
    assert_equal "none", bible.lookup("John 3:16", translation: "TST", quote: "God is love")["quote"]["match"]
  end

  def test_match_scores_every_translation
    scores = bible("kjv" => online_verse(KJV_JOHN_3_16), "web" => online_verse("For God so loved the world, that he gave his one and only Son"))
      .match("John 3:16", "that he gave his only begotten Son")
    assert_equal "KJV", scores.first["translation"]
    assert_equal 1.0, scores.first["score"]
    assert_equal %w[KJV WEB TST], scores.map { |s| s["translation"] }.first(3)
    assert_includes scores.map { |s| s["source"] }, "installed"
  end

  def test_real_kjv
    dir = Scripture::INSTALLED
    skip "no KJV installed" unless File.exist?(File.join(dir, "kjv-en.rvbible"))
    res = Scripture::Bible.new(dirs: [dir], http: ->(_) { flunk "went online" }).lookup("John 3:16")
    assert_equal ["installed", "KJV", KJV_JOHN_3_16], [res["source"], res["translation"], res["verses"].first["text"]]
  end

  def test_cli_reports_lookup_as_json
    out, err, status = Open3.capture3({"PROPRES_BIBLES" => @dir}, File.join(ROOT, "bin/scripture"), "John 3:17", "--translation", "TST",
      "--quote", "sent not his Son")
    assert status.success?, err
    res = JSON.parse(out)
    assert_equal ["installed", "partial"], [res["source"], res["quote"]["match"]]
  end
end
