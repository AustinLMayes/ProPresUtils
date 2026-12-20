require 'minitest/autorun'
require 'json'
require 'open3'
require 'tmpdir'
require_relative '../asset'

class AssetTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def setup
    @dir = Dir.mktmpdir
    @workspace = File.join(@dir, "workspace")
    @assets = File.join(@workspace, "Media/Assets")
    FileUtils.mkdir_p(@assets)
    @library = Asset::Library.new(@workspace)
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def bmp(name, *rgb)
    row = ([rgb.reverse] * 4).flatten.pack("C*")
    pixels = row * 4
    header = ["BM", 54 + pixels.bytesize, 0, 54, 40, 4, -4, 1, 24, 0, pixels.bytesize, 2835, 2835, 0, 0]
    path = File.join(@dir, name)
    File.binwrite(path, header.pack("a2V4l<2v2V6") + pixels)
    path
  end

  def test_import_copies_a_new_file
    res = @library.import(bmp("Behold - Blank 1.bmp", 0, 0, 0))
    assert_equal({"path" => "Media/Assets/Behold - Blank 1.bmp", "imported" => true}, res.slice("path", "imported"))
    assert File.exist?(File.join(@assets, "Behold - Blank 1.bmp"))
  end

  def test_import_reuses_an_asset_with_the_same_content
    FileUtils.cp(bmp("old.bmp", 20, 30, 40), File.join(@assets, "Behold - Title.bmp"))
    res = @library.import(bmp("Behold Title.bmp", 20, 30, 40))
    assert_equal({"path" => "Media/Assets/Behold - Title.bmp", "imported" => false}, res.slice("path", "imported"))
    assert_equal ["Behold - Title.bmp"], Dir.children(@assets)
  end

  def test_import_renames_a_name_clash_like_the_app
    FileUtils.cp(bmp("a.bmp", 0, 0, 0), File.join(@assets, "Blank.bmp"))
    FileUtils.cp(bmp("b.bmp", 9, 9, 9), File.join(@assets, "Blank-1.bmp"))
    res = @library.import(bmp("Blank.bmp", 255, 255, 255))
    assert_equal "Media/Assets/Blank-2.bmp", res["path"]
    assert res["imported"]
  end

  def test_brightness_and_styling
    dark = Asset.brightness(bmp("dark.bmp", 10, 10, 30))
    bright = Asset.brightness(bmp("bright.bmp", 240, 230, 200))
    assert_in_delta 0.047, dark, 0.01
    assert_in_delta 0.9, bright, 0.02
    assert_equal "S - White", Asset.styling(dark)
    assert_equal "S - BLACK", Asset.styling(bright)
  end

  def test_cli_import_and_brightness
    white = bmp("white.bmp", 255, 255, 255)
    out, err, status = Open3.capture3(File.join(ROOT, "bin/asset"), "import", "--workspace", @workspace, white)
    assert status.success?, err
    assert_equal [{"file" => white, "path" => "Media/Assets/white.bmp", "imported" => true, "brightness" => 1.0, "styling" => "S - BLACK"}],
      JSON.parse(out)
    out, err, status = Open3.capture3(File.join(ROOT, "bin/asset"), "brightness", white)
    assert status.success?, err
    assert_equal [{"file" => white, "brightness" => 1.0, "styling" => "S - BLACK"}], JSON.parse(out)
  end

  def test_workspace_root_follows_the_store
    db = File.join(@workspace, "DocumentStore/workspace-v1.sqlite3")
    out, err, status = Open3.capture3({"PROPRES_DB" => db}, File.join(ROOT, ".venv/bin/python"), File.join(ROOT, "pro_store.py"), "root")
    assert status.success?, err
    assert_equal @workspace, out.strip
    refute File.exist?(db)
  end
end
