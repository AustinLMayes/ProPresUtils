require 'minitest/autorun'
require_relative '../outline'

class OutlineTest < Minitest::Test
  FIXTURES = File.join(__dir__, "fixtures/2026-12-20")

  def spec
    @spec ||= JSON.parse(File.read(File.join(FIXTURES, "build-spec.json")))
  end

  def doc_lines
    export = JSON.parse(File.read(File.join(FIXTURES, "_SERMON - SUNDAY.json")))
    Outline.doc(export["path"], export["value"])
  end

  def test_doc_cues_in_order
    assert_equal [
      "Service Elements/_SERMON - SUNDAY",
      "  (unnamed)",
      "    image Behold - Blank without Title.png",
      "    Luke 1:30 | And the angel said unto her, Fear not, Mary: for thou hast found favour with God. | ref Luke 1:30-38 | bg Behold - Blank without Title.png"
    ], doc_lines.first(4)
  end

  def test_doc_drops_reference_matching_label
    assert_includes doc_lines, "  Luke 1:38"
    assert_includes doc_lines, "    Luke 1:38 | And Mary said, Behold the handmaid of the Lord; be it unto me according to thy word. And the angel departed from her. | bg Behold - Blank without Title.png"
  end

  def test_doc_groups_and_arrangement
    assert_equal ["  (unnamed)", "  Luke 1:38", "  (unnamed)", "  Matthew 2:1-2", "  Matthew 2:9-11", "  (unnamed)"],
      doc_lines.select { |l| l.start_with?("  ") && !l.start_with?("    ", "  arrangement") }
    assert_equal "  arrangement s: (empty)", doc_lines.last
  end

  def test_spec
    lines = Outline.spec(spec)
    assert_equal ['2026-12-20 sunday-am "Christmas for Christ Sunday", PCO plan 86380455', "Service Elements/_SERMON - SUNDAY",
      "  Blank", "    image Behold - Blank without Title.png", "  Title", "    image Behold - Title.png",
      "  Luke 1:30-38 [S - THEMED NO TITLE]",
      "    Luke 1:30 | And the angel said unto her, Fear not, Mary: for thou hast found favour with God. | KJV"], lines.first(8)
    assert_includes lines, "  arrangement S - THEMED NO TITLE: Luke 1:30-38"
    assert_includes lines, "  Opener: Global Songs/Heaven - UPCI Music [v1 - UPCI Music]"
    assert_includes lines, "  Pre Service: Service Elements/_PREPOST-BRAND [no arrangement]"
  end

  def test_spec_media_ref_mentions_and_flags
    doc = spec["docs"][0]
    doc["groups"][0]["slides"] = [{"kind" => "media-ref", "asset" => "Media/Assets/Behold - Blank without Title.png"}]
    doc["mentioned"] = ["John 6:35", "John 21:15-19"]
    spec["flags"] = ["Blank with Title copied from Blank without Title"]
    lines = Outline.spec(spec)
    assert_equal "    image Behold - Blank without Title.png", lines[3]
    assert_includes lines, "  mentioned, not built: John 6:35, John 21:15-19"
    assert_equal "flag: Blank with Title copied from Blank without Title", lines.last
  end
end
