require 'minitest/autorun'
require_relative '../build_spec'

class BuildSpecTest < Minitest::Test
  def spec
    @spec ||= JSON.parse(File.read(File.join(__dir__, "fixtures/2026-12-20/build-spec.json")))
  end

  def sermon
    spec["docs"][0]
  end

  def test_fixture_is_valid
    assert_empty BuildSpec.errors(spec)
  end

  def test_missing_key
    spec["stamp"].delete("input_hash")
    assert_equal ["$.stamp: missing input_hash"], BuildSpec.errors(spec)
  end

  def test_unknown_key
    spec["service"]["series"] = "Behold"
    assert_equal ["$.service: unknown key series"], BuildSpec.errors(spec)
  end

  def test_scripture_slide_is_one_verse
    sermon["groups"][2]["slides"][0]["reference"] = "Luke 1:30-38"
    assert_equal ["$.docs[0].groups[2].slides[0].reference: must match ^.+ \\d+:\\d+$"], BuildSpec.errors(spec)
  end

  def test_slide_reports_the_closest_kind
    sermon["groups"][2]["slides"][0].delete("translation")
    assert_equal ["$.docs[0].groups[2].slides[0]: missing translation"], BuildSpec.errors(spec)
  end

  def test_media_ref_slide
    sermon["groups"][0]["slides"] = [{"kind" => "media-ref", "asset" => "Media/Assets/Behold - Blank without Title.png"}]
    assert_empty BuildSpec.errors(spec)
  end

  def test_slot_without_arrangement
    assert_nil spec["playlist"]["slots"][0]["arrangement"]
    spec["playlist"]["slots"][0]["arrangement"] = 1
    assert_equal ["$.playlist.slots[0].arrangement: must be string or null"], BuildSpec.errors(spec)
  end

  def test_arrangement_names_unknown_group
    sermon["arrangements"][0]["groups"] << "Slide 8"
    assert_equal ['$.docs[0]: arrangement "Main" names unknown group "Slide 8"'], BuildSpec.errors(spec)
  end

  def test_arrangement_that_only_repeats_the_groups
    sermon["arrangements"][0]["groups"] = sermon["groups"].map { |g| g["name"] }
    assert_equal ['$.docs[0]: arrangement "Main" only repeats the groups in order, leave it out'], BuildSpec.errors(spec)
    sermon["arrangements"] = []
    assert_empty BuildSpec.errors(spec)
  end

  def test_scripture_group_needs_theme
    sermon["groups"][2].delete("theme")
    assert_equal ['$.docs[0]: scripture group "Luke 1:30-38" has no theme'], BuildSpec.errors(spec)
  end

  def test_group_defined_twice
    sermon["groups"] << sermon["groups"][1]
    assert_equal ['$.docs[0]: group "Title" defined twice'], BuildSpec.errors(spec)
  end
end
