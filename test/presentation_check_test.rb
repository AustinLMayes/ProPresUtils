require 'minitest/autorun'
require 'json'
require 'open3'
require 'tmpdir'
require_relative '../presentation_build'
require_relative '../presentation_check'
require_relative 'test_store'

class PresentationCheckTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  FIXTURES = File.join(ROOT, "test/fixtures")
  SERMON = "Service Elements/_SERMON - SUNDAY"
  SONG = "Global Songs/Battle Belongs - Phil Wickham"
  PLAYLIST = "0B79E2E1-5777-4C81-B610-BBDADEBE01C7"
  SONG_MAIN = "5D51610F-8F01-42E7-B1E0-B0D887442994"

  def setup
    @dir = Dir.mktmpdir
    @db = File.join(@dir, "workspace/DocumentStore/workspace-v1.sqlite3")
    FileUtils.mkdir_p(File.dirname(@db))
    @theme = JSON.parse(File.read(File.join(FIXTURES, "themes/02 GPC Standard Theme.json")))
    @sermon = sermon
    @sermon_path = SERMON
    @items = [header("Worship"), item(SONG, SONG_MAIN), header("Sermon"), item(SERMON, uuid("arrangement", "Main"))]
    @ledger = [{"uuid" => PLAYLIST, "name" => "Sun. Dec. 27th", "date" => "2026-12-27", "items" => PlaylistBuild.sequence(@items)}]
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def env
    {"PROPRES_DB" => @db, "PROPRES_PLAYLIST_LEDGER" => File.join(@dir, "playlists.json"),
     "PROPRES_THEMES" => File.join(@dir, "themes.json")}
  end

  def uuid(*parts)
    PresentationBuild.uuid(SERMON, *parts)
  end

  def sermon
    slides = @theme["value"]["slides"].to_h { |slide| [slide["name"], slide] }
    verses = ["And he said, A certain man had two sons:", "And the younger of them said to his father,", "And not many days after"]
    doc = {
      "path" => SERMON,
      "groups" => [
        {"name" => "Luke 15:11-13", "theme" => "S - THEMED NO TITLE",
         "slides" => verses.each_with_index.map { |text, i| {"kind" => "scripture", "reference" => "Luke 15:#{11 + i}", "text" => text} }},
        {"name" => "Joshua 1:9", "theme" => "S - THEMED TITLE",
         "slides" => [{"kind" => "scripture", "reference" => "Joshua 1:9", "text" => "Have not I commanded thee?"}]}
      ],
      "arrangements" => [
        {"name" => "Main", "groups" => ["Joshua 1:9", "Luke 15:11-13"]},
        {"name" => "S - THEMED NO TITLE", "groups" => ["Luke 15:11-13"]},
        {"name" => "S - THEMED TITLE", "groups" => ["Joshua 1:9"]}
      ]
    }
    PresentationBuild.build(doc, {"name" => "_SERMON - SUNDAY", "cue_group_placements" => []}, slides, nil)
  end

  def header(name)
    PlaylistBuild.item_node({"name" => name, "is_hidden" => false,
                             "ItemType" => {"__tag" => "header", "header" => {"color" => {"red" => 1.0, "green" => 0.0, "blue" => 0.0, "alpha" => 1.0}}}}, nil)
  end

  def item(doc, arrangement)
    PlaylistBuild.item_node(PlaylistBuild.presentation_item(doc, arrangement), nil)
  end

  def build_store
    playlist = {"meta" => {"uuid" => PLAYLIST, "name" => "Sun. Dec. 27th", "Kind" => {"__tag" => "playlist", "playlist" => {"LinkData" => {"__tag" => nil}}}},
                "children" => @items}
    group = {"meta" => {"uuid" => "1F0C8675-2569-417E-9334-FF7B4BACAC84", "name" => "Services", "Kind" => {"__tag" => "group", "group" => {}}},
             "children" => [playlist]}
    FileUtils.rm_f(@db)
    _, err, status = TestStore.build(@db, [
      {kind: "Theme", path: @theme["path"], value: @theme["value"]},
      {kind: "Presentation", path: @sermon_path, value: @sermon, trees: %w[cue_group_placements]},
      {kind: "Presentation", path: SONG, value: {name: File.basename(SONG), arrangements: [{uuid: SONG_MAIN, name: "Main"}]}},
      {kind: "PlaylistLibrary", value: {playlists: [group]}, trees: %w[playlists]}
    ])
    assert status.success?, err
    File.write(env["PROPRES_PLAYLIST_LEDGER"], JSON.generate(@ledger))
  end

  def check(*args)
    build_store
    out, err, status = Open3.capture3(env, File.join(ROOT, "bin/presentation"), "check", *args)
    [out.lines(chomp: true) + err.lines(chomp: true), status]
  end

  def failed_lines(*args)
    lines, status = check("--date", "2026-12-27", *args)
    refute status.success?, lines.join("\n")
    lines.grep(/\AFAIL /)
  end

  def cue(label)
    @sermon["cues"].values.find { |cue| cue.dig("actions", 0, "label", "text") == label }
  end

  def elements(label)
    ProStore.slide(cue(label)["actions"][0])["base_slide"]["elements"]
  end

  def element(elements, name)
    elements.find { |e| e.dig("element", "name") == name }
  end

  def theme_slide(name)
    @theme["value"]["slides"].find { |slide| slide["name"] == name }
  end

  def test_a_clean_build_passes_every_area
    lines, status = check("--date", "2026-12-27")

    assert status.success?, lines.join("\n")
    assert_equal [
      "check 2026-12-27",
      "PASS theme S - THEMED: S - THEMED NO TITLE above S - THEMED TITLE, one Scripture and one Reference each",
      "PASS sermon #{SERMON}: 4 scripture slides, one Scripture and one matching Reference each",
      "PASS playlist Sun. Dec. 27th: 4 items, all resolve, in the order the build wrote",
      "check 2026-12-27 passed"
    ], lines
  end

  def test_a_second_reference_on_a_sermon_slide_fails_naming_the_slide
    elements("Luke 15:12") << ProStore.deep_copy(element(elements("Luke 15:12"), "Reference"))

    assert_equal ["FAIL sermon #{SERMON}: Luke 15:11-13 slide 2 (Luke 15:12): 2 Reference elements, not 1"], failed_lines
  end

  def test_a_letter_spaced_reference_still_reads_its_book
    body = element(elements("Luke 15:12"), "Reference")["element"]["text"]["rtf_data"]
    rtf = Base64.decode64(body["$bytes"]).sub("Luke 15:12", "\\kerning1\\expnd24\\expndtw120Luke 15:12")
    body["$bytes"] = Base64.strict_encode64(rtf)
    lines, status = check("--date", "2026-12-27")

    assert status.success?, lines.join("\n")
  end

  def test_placeholder_and_out_of_passage_references_fail
    PresentationBuild.retext(element(elements("Luke 15:11"), "Reference"), "Reference 0:0")
    PresentationBuild.retext(element(elements("Luke 15:13"), "Reference"), "Luke 15:14")
    elements("Joshua 1:9").reject! { |e| e.dig("element", "name") == "Scripture" }

    assert_equal [
      "FAIL sermon #{SERMON}: Luke 15:11-13 slide 1 (Luke 15:11): placeholder Reference \"Reference 0:0\"",
      "FAIL sermon #{SERMON}: Luke 15:11-13 slide 3 (Luke 15:13): Reference \"Luke 15:14\" isn't in Luke 15:11-13",
      "FAIL sermon #{SERMON}: Joshua 1:9 slide 1 (Joshua 1:9): 0 Scripture elements, not 1"
    ], failed_lines
  end

  def test_a_theme_pair_out_of_order_or_with_a_doubled_element_fails
    slides = @theme["value"]["slides"]
    slides.push(slides.delete(theme_slide("S - THEMED NO TITLE")))
    title = theme_slide("S - THEMED TITLE")["base_slide"]["elements"]
    title << ProStore.deep_copy(element(title, "Scripture"))

    assert_equal [
      "FAIL theme S - THEMED: S - THEMED NO TITLE isn't right above S - THEMED TITLE in #{@theme["path"]}, run bin/theme order",
      "FAIL theme S - THEMED: S - THEMED TITLE has 2 Scripture elements, not 1"
    ], failed_lines
  end

  def test_the_pair_bin_theme_recorded_for_the_service_is_checked_too
    File.write(env["PROPRES_THEMES"], JSON.generate(File.join(@dir, "workspace") => {
      "S - Gone" => {"theme" => @theme["path"], "service_at" => "2026-12-27T16:00:00Z"},
      "S - Last Week" => {"theme" => @theme["path"], "service_at" => "2026-12-20T16:00:00Z"}
    }))

    assert_equal ["FAIL theme S - Gone: no S - Gone NO TITLE or S - Gone TITLE slide in any theme"], failed_lines
  end

  def test_playlist_items_that_moved_or_dont_resolve_fail
    @items = [header("Sermon"), item(SERMON, "00000000-0000-4000-8000-000000000000"), header("Worship"), item("Global Songs/Gone", nil)]

    assert_equal [
      "FAIL playlist Sun. Dec. 27th: item 2 (_SERMON - SUNDAY): arrangement 00000000-0000-4000-8000-000000000000 isn't in #{SERMON}",
      "FAIL playlist Sun. Dec. 27th: item 4 (Gone): Global Songs/Gone isn't in the store",
      "FAIL playlist Sun. Dec. 27th: item 1 is header \"Sermon\", the build wrote header \"Worship\""
    ], failed_lines
  end

  def test_a_recorded_playlist_missing_from_the_library_fails
    @ledger[0]["uuid"] = "00000000-0000-4000-8000-000000000001"

    assert_equal ["FAIL playlist Sun. Dec. 27th: recorded playlist 00000000-0000-4000-8000-000000000001 isn't in the library"], failed_lines
  end

  def test_a_playlist_recorded_before_the_ledger_kept_items_still_passes
    @ledger[0].delete("items")
    lines, status = check("--date", "2026-12-27")

    assert status.success?, lines.join("\n")
    assert_includes lines, "PASS playlist Sun. Dec. 27th: 4 items, all resolve, order not recorded (built before bin/playlist write kept it)"
  end

  def test_a_sunday_without_its_sermon_doc_fails
    @items.pop
    @ledger[0]["items"].pop
    @sermon_path = "Service Elements/_SERMON - WED"

    assert_includes failed_lines, "FAIL sermon #{SERMON}: no #{SERMON} in the store"
  end

  def test_an_unbuilt_service_fails_unless_if_built_skips_it
    @ledger = []
    @sermon["arrangements"] = []
    assert_equal ["FAIL theme pair: no sermon arrangement or bin/theme record names a theme pair for 2026-12-27",
                  "FAIL playlist 2026-12-27: no playlist recorded for 2026-12-27, bin/playlist write records one"], failed_lines

    lines, status = check("--date", "2026-12-27", "--if-built")
    assert status.success?, lines.join("\n")
    assert_equal ["check 2026-12-27: nothing built for it yet, skipped"], lines
  end

  def test_the_default_date_is_the_next_recorded_service_else_the_coming_sunday
    @ledger << {"uuid" => "A", "name" => "Wed. Dec. 30th", "date" => "2026-12-30"} << {"uuid" => "B", "name" => "Sun. Dec. 20th", "date" => "2026-12-20"}
    File.write(env["PROPRES_PLAYLIST_LEDGER"], JSON.generate(@ledger))
    ENV["PROPRES_PLAYLIST_LEDGER"] = env["PROPRES_PLAYLIST_LEDGER"]

    assert_equal Date.new(2026, 12, 27), PresentationCheck.default_date(Date.new(2026, 12, 26))
    assert_equal Date.new(2026, 12, 27), PresentationCheck.default_date(Date.new(2026, 12, 27))
    assert_equal Date.new(2026, 12, 30), PresentationCheck.default_date(Date.new(2026, 12, 28))
    assert_equal Date.new(2027, 1, 3), PresentationCheck.default_date(Date.new(2026, 12, 31))
  ensure
    ENV.delete("PROPRES_PLAYLIST_LEDGER")
  end
end
