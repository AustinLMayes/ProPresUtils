require 'minitest/autorun'
require 'json'
require 'open3'
require 'tmpdir'
require_relative '../presentation_build'
require_relative 'test_store'

class MergeTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  FIXTURES = File.join(ROOT, "test/fixtures")
  SERMON = "Service Elements/_SERMON - SUNDAY"
  ACTS = "Repent, and be baptized every one of you."

  def setup
    @dir = Dir.mktmpdir
    @workspace = File.join(@dir, "workspace")
    @db = File.join(@workspace, "DocumentStore/workspace-v1.sqlite3")
    FileUtils.mkdir_p([File.dirname(@db), File.join(@workspace, "Media/Assets")])
    @spec_dir = File.join(@dir, "week")
    FileUtils.mkdir_p(@spec_dir)
    @spec = JSON.parse(File.read(File.join(FIXTURES, "2026-12-20/build-spec.json")))
    @spec.delete("playlist")
    images.each_with_index { |name, i| bmp(name, i * 10, 0, 0) }
    build_store
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def env
    {"PROPRES_DB" => @db, "PROPRES_STAMPS" => File.join(@dir, "stamps.json")}
  end

  def images
    @spec["docs"][0]["groups"].flat_map { |g| g["slides"] }.select { |s| s["kind"] == "image" }.map { |s| s["file"] }
  end

  def bmp(name, *rgb)
    pixels = ([rgb.reverse] * 16).flatten.pack("C*")
    header = ["BM", 54 + pixels.bytesize, 0, 54, 40, 4, -4, 1, 24, 0, pixels.bytesize, 2835, 2835, 0, 0]
    File.binwrite(File.join(@spec_dir, name), header.pack("a2V4l<2v2V6") + pixels)
  end

  def build_store
    sermon = JSON.parse(File.read(File.join(FIXTURES, "2026-12-20/_SERMON - SUNDAY.json")))
    theme = JSON.parse(File.read(File.join(FIXTURES, "themes/02 GPC Standard Theme.json")))
    _, err, status = TestStore.build(@db, [
      {kind: "Presentation", path: SERMON, value: sermon["value"], trees: %w[cue_group_placements]},
      {kind: "Theme", path: theme["path"], value: theme["value"]}
    ])
    assert status.success?, err
  end

  def spec_file(spec = @spec)
    file = File.join(@spec_dir, "build-spec.json")
    File.write(file, JSON.generate(spec))
    file
  end

  def presentation(*args, spec: @spec)
    Open3.capture3(env, File.join(ROOT, "bin/presentation"), args[0], spec_file(spec), *args[1..])
  end

  def run!(*args, spec: @spec)
    out, err, status = presentation(*args, spec: spec)
    assert status.success?, err
    JSON.parse(out)
  end

  def doc
    out, err, status = Open3.capture3(env, TestStore::PYTHON, File.join(ROOT, "pro_store.py"), "read", SERMON)
    assert status.success?, err
    JSON.parse(out.lines.first)["value"]
  end

  def save(value)
    input = JSON.generate({path: SERMON, value: value})
    _, err, status = Open3.capture3(env, TestStore::PYTHON, File.join(ROOT, "pro_store.py"), "write", stdin_data: input)
    assert status.success?, err
  end

  def outline
    Outline.doc(SERMON, doc)
  end

  def edit_first_scripture(text)
    edited = doc
    cue = edited["cues"].values.find { |c| c["actions"][0].dig("label", "text") == "Luke 1:30" }
    PresentationBuild.retext(PresentationBuild.element(ProStore.slide(cue["actions"][0])["base_slide"], "Scripture", {}), text)
    save(edited)
  end

  def add_group_to_main(name)
    edited = doc
    cue = ProStore.deep_copy(edited["cues"].values.first).merge("uuid" => ProStore.new_uuid)
    edited["cues"][cue["uuid"]] = cue
    node = ProStore.group_node(name, nil, nil)
    node["children"] << ProStore.cue_node(cue["uuid"])
    edited["cue_group_placements"].insert(2, node)
    edited["arrangements"].find { |a| a["name"] == "Main" }["group_identifiers_v2"] << node["meta"]["uuid"]
    save(edited)
  end

  def answer(diff, takes)
    diff["docs"].each do |d|
      (d["groups"] + d["arrangements"]).each { |item| item["take"] = takes[item["name"]] if takes[item["name"]] }
    end
    file = File.join(@dir, "answers.json")
    File.write(file, JSON.generate(diff))
    file
  end

  def edited_week
    run!("write")
    edit_first_scripture("Hand edited")
    @spec["docs"][0]["groups"].find { |g| g["name"] == "Acts 2:38" }["slides"][0]["text"] = ACTS
  end

  def test_diff_lists_each_group_and_arrangement_against_the_fresh_build
    edited_week
    diff = run!("diff")["docs"][0]

    assert_equal SERMON, diff["path"]
    assert_equal PresentationBuild.doc_hash(SERMON, doc), diff["doc_hash"]
    differs = diff["groups"].reject { |g| g["status"] == "same" }
    assert_equal [["Luke 1:30-38", "differs"], ["Acts 2:38", "differs"]], differs.map { |g| [g["name"], g["status"]] }
    luke = differs[0]
    assert_match(/\ALuke 1:30 \| Hand edited \|/, luke["doc"][0])
    assert_match(/\ALuke 1:30 \| And the angel said unto her/, luke["spec"][0])
    assert_equal luke["doc"][1..], luke["spec"][1..]
    assert_match(/#{ACTS}/, differs[1]["spec"][0])
    assert_equal %w[same same same], diff["arrangements"].map { |a| a["status"] }
  end

  def test_diff_writes_nothing_and_imports_nothing
    before = doc
    diff = run!("diff")["docs"][0]

    assert_equal before, doc
    assert_empty Dir.children(File.join(@workspace, "Media/Assets"))
    refute File.exist?(File.join(@dir, "stamps.json"))
    assert_equal ["image Behold - Blank without Title.png"], diff["groups"].find { |g| g["name"] == "Blank" }["spec"]
    assert_equal ["(unnamed)", "(unnamed) #2", "(unnamed) #3"],
                 diff["groups"].select { |g| g["status"] == "doc-only" }.map { |g| g["name"] }
  end

  def test_merge_onto_a_hand_build_keeps_its_unnamed_groups_apart
    answers = answer(run!("diff"), Hash.new("doc").merge("Luke 1:38" => "spec", "Matthew 2:1-2" => "spec"))
    unnamed = ProStore.groups(doc).reject { |n| ProStore.group_name(n).to_s != "" }.map { |n| ProStore.cue_ids(n).size }

    run!("merge", answers)
    assert_equal unnamed, ProStore.groups(doc).select { |n| ProStore.group_name(n).to_s == "" }.map { |n| ProStore.cue_ids(n).size }
  end

  def test_merge_keeps_the_hand_edit_and_takes_the_spec_fix
    edited_week
    answers = answer(run!("diff"), "Luke 1:30-38" => "doc", "Acts 2:38" => "spec")

    result = run!("merge", answers)
    assert result["docs"][0]["changed"]
    lines = outline.join("\n")
    assert_includes lines, "Luke 1:30 | Hand edited |"
    assert_includes lines, "Acts 2:38 | #{ACTS} |"
    assert_equal ["Luke 1:30-38"], result["docs"][0]["stamp"]["kept"]
  end

  def test_a_rebuild_for_the_same_plan_refuses_after_a_merge_kept_edits
    edited_week
    run!("merge", answer(run!("diff"), "Luke 1:30-38" => "doc", "Acts 2:38" => "spec"))
    before = doc

    _, err, status = presentation("write")
    assert_equal 3, status.exitstatus
    assert_match(/keeps hand edits/, err)
    assert_equal before, doc
  end

  def test_taking_the_spec_everywhere_equals_a_fresh_build_and_stamps_nothing_kept
    edited_week
    result = run!("merge", answer(run!("diff"), "Luke 1:30-38" => "spec", "Acts 2:38" => "spec"))
    merged = outline

    refute result["docs"][0]["stamp"].key?("kept")
    refute run!("write")["docs"][0]["changed"]
    assert_equal merged, outline
  end

  def test_merge_refuses_an_unanswered_group
    edited_week
    answers = answer(run!("diff"), "Luke 1:30-38" => "doc")
    before = doc

    _, err, status = presentation("merge", answers)
    refute status.success?
    assert_match(/group "Acts 2:38" needs a take/, err)
    assert_equal before, doc
  end

  def test_merge_refuses_a_take_that_isnt_doc_or_spec
    edited_week
    answers = answer(run!("diff"), "Luke 1:30-38" => "keep", "Acts 2:38" => "spec")
    before = doc

    _, err, status = presentation("merge", answers)
    refute status.success?
    assert_match(/group "Luke 1:30-38" needs a take \(doc or spec\)/, err)
    assert_equal before, doc
  end

  def test_merge_refuses_a_doc_edited_since_the_diff
    edited_week
    answers = answer(run!("diff"), "Luke 1:30-38" => "doc", "Acts 2:38" => "spec")
    edit_first_scripture("Edited again")
    before = doc

    _, err, status = presentation("merge", answers)
    refute status.success?
    assert_match(/changed since the diff/, err)
    assert_equal before, doc
  end

  def test_a_kept_hand_added_group_stays_where_it_was_with_its_arrangement
    run!("write")
    add_group_to_main("Extra")
    diff = run!("diff")["docs"][0]
    assert_equal [["Extra", "doc-only"]], diff["groups"].reject { |g| g["status"] == "same" }.map { |g| [g["name"], g["status"]] }
    assert_equal "differs", diff["arrangements"].find { |a| a["name"] == "Main" }["status"]

    run!("merge", answer({"docs" => [diff]}, "Extra" => "doc", "Main" => "doc"))
    lines = outline
    assert_equal ["  Blank", "  Title", "  Extra", "  Luke 1:30-38"], lines.grep(/\A  [^ ]/).first(4)
    assert_match(/arrangement Main: .* → Title → Extra\z/, lines.grep(/arrangement Main/)[0])
  end

  def test_dropping_a_group_a_kept_arrangement_still_plays_is_refused
    run!("write")
    add_group_to_main("Extra")
    before = doc

    _, err, status = presentation("merge", answer(run!("diff"), "Extra" => "spec", "Main" => "doc"))
    refute status.success?
    assert_match(/arrangement "Main" plays group "Extra", which the merge leaves out/, err)
    assert_equal before, doc
  end

  def test_a_renamed_group_kept_beside_its_spec_original_gets_its_own_uuid
    run!("write")
    edited = doc
    ProStore.groups(edited).find { |n| ProStore.group_name(n) == "Slide 7" }["meta"]["Kind"]["group"]["name"] = "Slide 7 (moved)"
    save(edited)

    run!("merge", answer(run!("diff"), "Slide 7 (moved)" => "doc", "Slide 7" => "spec", "Main" => "spec"))
    groups = ProStore.groups(doc)
    assert_equal groups.size, groups.map { |n| ProStore.group_uuid(n) }.uniq.size
    assert_includes outline.grep(/arrangement Main/)[0], "→ Slide 7 →"
  end
end
