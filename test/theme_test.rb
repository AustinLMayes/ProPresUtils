require 'minitest/autorun'
require 'json'
require 'open3'
require 'tmpdir'
require_relative '../theme_build'
require_relative 'test_store'

class ThemeTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  THEME = "02 GPC Standard/Theme"
  BEHOLD_TITLE = "Media/Assets/Behold - Blank with Title.png"
  BEHOLD_TITLE_ASSET = "BAB796B9-578F-426C-AA4C-CFA6FF20C6B6"

  def setup
    @dir = Dir.mktmpdir
    @workspace = File.join(@dir, "workspace")
    @db = File.join(@workspace, "DocumentStore/workspace-v1.sqlite3")
    @week = File.join(@dir, "week")
    FileUtils.mkdir_p([File.dirname(@db), File.join(@workspace, "Media/Assets"), @week])
    @fixture = JSON.parse(File.read(File.join(ROOT, "test/fixtures/themes/02 GPC Standard Theme.json")))
    _, err, status = TestStore.build(@db, [{kind: "Theme", path: THEME, value: @fixture["value"]}])
    assert status.success?, err
    bmp(File.join(@week, "Bright - Blank with Title.png"), 250, 250, 240)
    bmp(File.join(@week, "Bright - Blank without Title.png"), 230, 230, 230)
    bmp(File.join(@week, "Dark - Blank with Title.png"), 20, 10, 30)
    bmp(File.join(@week, "Dark - Blank without Title.png"), 0, 0, 0)
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def env
    {"PROPRES_DB" => @db, "PROPRES_THEMES" => File.join(@dir, "themes.json")}
  end

  def bmp(file, *rgb)
    pixels = ([rgb.reverse] * 16).flatten.pack("C*")
    header = ["BM", 54 + pixels.bytesize, 0, 54, 40, 4, -4, 1, 24, 0, pixels.bytesize, 2835, 2835, 0, 0]
    File.binwrite(file, header.pack("a2V4l<2v2V6") + pixels)
  end

  def theme(*args)
    Open3.capture3(env, File.join(ROOT, "bin/theme"), *args, chdir: @week)
  end

  def theme!(*args)
    out, err, status = theme(*args)
    assert status.success?, err
    JSON.parse(out)
  end

  def set(name, art, *extra)
    theme!("set", name, "--with-title", "#{art} - Blank with Title.png", "--without-title", "#{art} - Blank without Title.png", *extra)
  end

  def slides
    out, err, status = Open3.capture3(env, TestStore::PYTHON, File.join(ROOT, "pro_store.py"), "--kind", "Theme", "read", THEME)
    assert status.success?, err
    JSON.parse(out.lines.first)["value"]["slides"]
  end

  def slide(name)
    slides.find { |s| s["name"] == name }
  end

  def registry
    JSON.parse(File.read(File.join(@dir, "themes.json"))).values.first
  end

  def without_uuids(value)
    case value
    when Hash then value.reject { |k, _| k == "uuid" }.transform_values { |v| without_uuids(v) }
    when Array then value.map { |v| without_uuids(v) }
    else value
    end
  end

  def media(slide)
    slide["actions"][0].dig("ActionTypeData", "media")
  end

  def test_lists_theme_slides_with_their_backgrounds
    listed = theme!("list")

    assert_equal @fixture["value"]["slides"].map { |s| s["name"] }, listed.map { |s| s["name"] }
    assert_equal({"theme" => THEME, "name" => "S - THEMED TITLE", "background" => BEHOLD_TITLE},
                 listed.find { |s| s["name"] == "S - THEMED TITLE" })
    assert_nil listed.find { |s| s["name"] == "S - BLACK" }["background"]
  end

  def test_bright_art_gets_a_placeholder_pair_styled_from_s_black
    result = set("S - WED Advent", "Bright")

    assert_equal "S - BLACK", result["styling"]
    assert_equal %w[created created], result["slides"].map { |s| s["action"] }
    black = slide("S - BLACK")
    assert_equal ["S - WED Advent NO TITLE", "S - WED Advent TITLE"], slides.last(2).map { |s| s["name"] }
    {"TITLE" => "Bright - Blank with Title.png", "NO TITLE" => "Bright - Blank without Title.png"}.each do |cat, file|
      built = slide("S - WED Advent #{cat}")
      assert_equal without_uuids(black["base_slide"]), without_uuids(built["base_slide"])
      refute_equal black["base_slide"]["uuid"], built["base_slide"]["uuid"]
      assert_equal 0, media(built)["layer_type"]
      assert_equal "Media/Assets/#{file}", ThemeBuild.background(built)
      assert_equal({"height" => 4.0, "width" => 4.0}, media(built).dig("element", "TypeProperties", "image", "drawing", "natural_size"))
    end
    assert_equal({"S - WED Advent" => {"theme" => THEME, "service_at" => nil}}, registry)
  end

  def test_dark_art_takes_s_white_styling
    assert_equal "S - White", set("S - PM Hope", "Dark")["styling"]
    assert_equal without_uuids(slide("S - White")["base_slide"]), without_uuids(slide("S - PM Hope TITLE")["base_slide"])
  end

  def test_rerunning_the_same_art_keeps_the_slides
    set("S - WED Advent", "Bright")
    before = slides

    result = set("S - WED Advent", "Bright")
    refute result["changed"]
    assert_equal %w[unchanged unchanged], result["slides"].map { |s| s["action"] }
    assert_empty result["imported"]
    assert_equal before, slides
  end

  def test_retargeting_the_sunday_pair_keeps_its_place_and_stays_unregistered
    names = slides.map { |s| s["name"] }

    result = set("S - THEMED", "Dark")
    assert_equal %w[retargeted retargeted], result["slides"].map { |s| s["action"] }
    refute result["registered"]
    assert_equal names, slides.map { |s| s["name"] }
    assert_equal "Media/Assets/Dark - Blank with Title.png", ThemeBuild.background(slide("S - THEMED TITLE"))
    assert_equal without_uuids(slide("S - White")["base_slide"]), without_uuids(slide("S - THEMED NO TITLE")["base_slide"])

    _, err, status = theme("delete", "S - THEMED")
    refute status.success?
    assert_match(/wasn't made by bin\/theme/, err)
    assert_equal names, slides.map { |s| s["name"] }
  end

  def test_art_already_in_the_workspace_reuses_its_asset
    FileUtils.cp(File.join(@week, "Dark - Blank with Title.png"), File.join(@workspace, BEHOLD_TITLE))

    result = set("S - Christmas", "Dark")
    assert_equal ["Media/Assets/Dark - Blank without Title.png"], result["imported"]
    built = slide("S - Christmas TITLE")
    assert_equal BEHOLD_TITLE, ThemeBuild.background(built)
    assert_equal BEHOLD_TITLE_ASSET, media(built).dig("element", "asset_id")
  end

  def test_delete_removes_a_pair_it_made
    names = slides.map { |s| s["name"] }
    set("S - WED Advent", "Bright")

    assert_equal({"deleted" => ["S - WED Advent"]}, theme!("delete", "S - WED Advent"))
    assert_equal names, slides.map { |s| s["name"] }
    assert_empty registry
  end

  def test_prune_deletes_one_offs_fourteen_days_after_their_service
    set("S - Old", "Bright", "--service-at", "2026-12-01T10:00:00-05:00")
    set("S - Edge", "Bright", "--service-at", "2026-12-06T12:00:00Z")
    set("S - Recent", "Dark", "--service-at", "2026-12-10T10:00:00-05:00")
    set("S - WED Advent", "Dark")

    assert_equal({"deleted" => ["S - Old", "S - Edge"]}, theme!("prune", "--now", "2026-12-20T12:00:00Z"))
    names = slides.map { |s| s["name"] }
    refute_includes names, "S - Old TITLE"
    refute_includes names, "S - Edge NO TITLE"
    assert_includes names, "S - Recent TITLE"
    assert_includes names, "S - WED Advent NO TITLE"
    assert_equal ["S - Recent", "S - WED Advent"], registry.keys
  end

  def test_order_puts_no_title_above_title_and_keeps_each_slide
    set("S - Advent", "Bright")
    set("S - Hope", "Dark")
    flipped = slides
    names = flipped.map { |s| s["name"] }
    a, b = names.index("S - Advent NO TITLE"), names.index("S - Advent TITLE")
    flipped[a], flipped[b] = flipped[b], flipped[a]
    store_write(THEME, read_theme.merge("slides" => flipped))
    refute_equal names, slides.map { |s| s["name"] }
    before = slides.to_h { |s| [s["name"], s] }

    result = theme!("order")
    assert_equal [THEME], result.map { |r| r["theme"] }
    after = slides
    order = after.map { |s| s["name"] }
    assert_equal order.index("S - Advent NO TITLE") + 1, order.index("S - Advent TITLE")
    assert_equal names.reject { |n| n.start_with?("S - Advent") }, order.reject { |n| n.start_with?("S - Advent") }
    after.each { |s| assert_equal before[s["name"]], s }
    assert_empty theme!("order")
  end

  def read_theme
    out, err, status = Open3.capture3(env, TestStore::PYTHON, File.join(ROOT, "pro_store.py"), "--kind", "Theme", "read", THEME)
    assert status.success?, err
    JSON.parse(out.lines.first)["value"]
  end

  def store_write(path, value)
    _, err, status = Open3.capture3(env, TestStore::PYTHON, File.join(ROOT, "pro_store.py"), "--kind", "Theme", "write",
                                    stdin_data: JSON.generate({path: path, value: value}))
    assert status.success?, err
  end

  def test_names_outside_the_s_sets_are_refused
    before = slides
    _, err, status = theme("set", "LYRICS - White", "--with-title", "Bright - Blank with Title.png", "--without-title", "Dark - Blank with Title.png")

    refute status.success?
    assert_match(/theme sets are named "S - …"/, err)
    assert_equal before, slides
  end
end
