require 'minitest/autorun'
require 'json'
require 'open3'
require 'tmpdir'
require_relative '../presentation_build'
require_relative 'test_store'

class PresentationTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  FIXTURES = File.join(ROOT, "test/fixtures")
  SERMON = "Service Elements/_SERMON - SUNDAY"
  BLANK_ASSET = "E5F45BF9-30C8-41B8-9C63-671658868E30"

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
    {"PROPRES_DB" => @db, "PROPRES_STAMPS" => File.join(@dir, "stamps.json"), "PROPRES_ONE_OFFS" => File.join(@dir, "one-offs.json"),
     "PROPRES_THEMES" => File.join(@dir, "themes.json")}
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
      {kind: "Theme", path: theme["path"], value: theme["value"]},
      {kind: "PlaylistLibrary", trees: %w[playlists], value: {playlists: [
        playlist_node("Event", "Utility/Alpha", "Utility/CFC"), playlist_node("01 Sunday Standard", "Utility/CFC")]}},
      {kind: "Presentation", path: "Utility/Alpha", value: {name: ""}},
      {kind: "Presentation", path: "Utility/Song", value: sermon["value"], trees: %w[cue_group_placements]},
      {kind: "Presentation", path: "Utility/CFC", value: {name: ""}},
      {kind: "Groups", value: {groups: ["Verse 1", "Chorus 1", "Spacer", "Visual"].map { |name| {uuid: "G-#{name}", name: name, color: {red: 0.5, green: 0.5, blue: 0.5, alpha: 1.0}} }}},
      {kind: "Stage", value: {layouts: [{uuid: "S1", name: "Current"}, {uuid: "S2", name: "Current-Next"}]}},
      {kind: "Macros", value: {macro_collections: [{uuid: "L", name: "LOOKS", macros: [{uuid: "M1", name: "LOOK - Lyrics", actions: [
        {ActionTypeData: {__tag: "stage", stage: {stage_screen_assignments: [{screen: {parameter_name: "CONF", parameter_uuid: "C1"}}]}}}]},
                                                                                       {uuid: "M2", name: "LOOK - MIRROR Lyrics"}]}]}},
      {kind: "LibraryData", value: {rootLibrary: {ChildType: {libraryChildren: {libraries: [library("Utility", "Alpha", "CFC", "Song")]}}}}}
    ])
    assert status.success?, err
  end

  def playlist_node(name, *docs)
    items = docs.map do |doc|
      {meta: {name: doc, Kind: {__tag: "item", item: {ItemType: {__tag: "presentation", presentation: {
        document_path: file_url("Libraries/#{doc}.pro")}}}}}, children: []}
    end
    {meta: {name: name, Kind: {__tag: "playlist", playlist: {}}}, children: items}
  end

  def library(name, *docs)
    {url: file_url("Libraries/#{name}"),
     ChildType: {libraryItems: {items: docs.map { |doc| {url: file_url("Libraries/#{name}/#{doc}.pro")} }}}}
  end

  def file_url(path)
    {platform: 1, Storage: nil, RelativeFilePath: {__tag: "local", local: {root: 10, path: path}}}
  end

  def pro_store(*args)
    out, err, status = Open3.capture3(env, TestStore::PYTHON, File.join(ROOT, "pro_store.py"), *args)
    assert status.success?, err
    out
  end

  def run_write(spec = @spec)
    file = File.join(@spec_dir, "build-spec.json")
    File.write(file, JSON.generate(spec))
    Open3.capture3(env, File.join(ROOT, "bin/presentation"), "write", file)
  end

  def write(spec = @spec)
    out, err, status = run_write(spec)
    assert status.success?, err
    JSON.parse(out)
  end

  def doc
    out, err, status = Open3.capture3(env, TestStore::PYTHON, File.join(ROOT, "pro_store.py"), "read", SERMON)
    assert status.success?, err
    JSON.parse(out.lines.first)["value"]
  end

  def new_doc(path, *flags)
    Open3.capture3(env, File.join(ROOT, "bin/presentation"), "new", *(flags.empty? ? ["--keep"] : flags), path)
  end

  def presentation!(*args)
    out, err, status = Open3.capture3(env, File.join(ROOT, "bin/presentation"), *args)
    assert status.success?, err
    JSON.parse(out)
  end

  def one_offs
    JSON.parse(File.read(File.join(@dir, "one-offs.json")))
  end

  def test_new_adds_a_doc_that_write_can_fill
    path = "Utility/Candlelight - Luke 2"
    @spec["docs"][0]["path"] = path
    _, err, status = run_write
    refute status.success?
    assert_includes err, "make it with bin/presentation new"

    out, err, status = new_doc(path)
    assert status.success?, err
    uuid = JSON.parse(out)["uuid"]
    pending = JSON.parse(pro_store("sync"))["pending"]
    assert_equal ["LibraryData", "Presentation"], pending.map { |row| row["kind"] }.sort
    assert pending.all? { |row| row["ours"] }
    items = JSON.parse(pro_store("--kind", "LibraryData", "read"))
      .dig("value", "rootLibrary", "ChildType", "libraryChildren", "libraries", 0, "ChildType", "libraryItems", "items")
    assert_equal ["Alpha", "Candlelight - Luke 2", "CFC", "Song"],
                 items.map { |item| File.basename(item.dig("url", "RelativeFilePath", "local", "path"), ".pro") }

    write
    filled = JSON.parse(pro_store("read", path))["value"]
    assert_equal uuid, filled["uuid"]
    assert_equal @spec["docs"][0]["groups"].size, filled["cue_group_placements"].size
  end

  def test_new_takes_a_service_date_or_keep
    _, err, status = Open3.capture3(env, File.join(ROOT, "bin/presentation"), "new", "Utility/Reading")
    refute status.success?
    assert_match(/--date YYYY-MM-DD .* or --keep/, err)
    assert_empty pro_store("read", "Utility/Reading")

    out, err, status = new_doc("Utility/Kept")
    assert status.success?, err
    refute File.exist?(File.join(@dir, "one-offs.json"))

    out, err, status = new_doc("Utility/Reading", "--date", "2026-12-23")
    assert status.success?, err
    uuid = JSON.parse(out)["uuid"]
    assert_equal [{"uuid" => uuid, "path" => "Utility/Reading", "date" => "2026-12-23"}], one_offs
  end

  def test_past_lists_a_service_s_one_offs_and_theme_pairs_by_id
    reading = JSON.parse(new_doc("Utility/Reading", "--date", "2026-12-23")[0])["uuid"]
    later = JSON.parse(new_doc("Utility/Later", "--date", "2026-12-27")[0])["uuid"]
    File.write(File.join(@dir, "themes.json"), JSON.generate({@workspace => {
      "S - CANDLELIGHT READING" => {"theme" => "02 GPC Standard/Theme", "service_at" => "2026-12-24T01:00:00Z"},
      "S - Before You Go" => {"theme" => "02 GPC Standard/Theme", "service_at" => "2026-12-27T16:00:00Z"},
      "S - WED Advent" => {"theme" => "02 GPC Standard/Theme", "service_at" => nil}}}))

    due = presentation!("past", "--before", "2026-12-27")
    assert_equal [{"uuid" => reading, "path" => "Utility/Reading", "date" => "2026-12-23"}], due["docs"]
    assert_equal ["S - CANDLELIGHT READING"], due["themes"].map { |t| t["name"] }
    refute_includes due["docs"].map { |d| d["uuid"] }, later
  end

  def test_clear_deletes_only_recorded_ids_no_playlist_uses
    reading = JSON.parse(new_doc("Utility/Reading", "--date", "2026-12-23")[0])["uuid"]
    kept = JSON.parse(new_doc("Utility/Kept")[0])["uuid"]
    alpha = pro_store("ids").lines.map { |line| JSON.parse(line) }.find { |d| d["path"] == "Utility/Alpha" }["uuid"]
    File.write(File.join(@dir, "one-offs.json"), JSON.generate(one_offs << {"uuid" => alpha, "path" => "Utility/Alpha", "date" => "2026-12-23"}))

    _, err, status = Open3.capture3(env, File.join(ROOT, "bin/presentation"), "clear", reading, kept)
    refute status.success?
    assert_match(/not in the one-off ledger/, err)
    refute_empty pro_store("read", "Utility/Reading")

    assert presentation!("past", "--before", "2026-12-27")["docs"].find { |d| d["uuid"] == alpha }["used_by_a_playlist"]
    _, err, status = Open3.capture3(env, File.join(ROOT, "bin/presentation"), "clear", reading, alpha)
    refute status.success?
    assert_match(/a playlist still uses Utility\/Alpha/, err)
    refute_empty pro_store("read", "Utility/Reading")

    assert_equal({"deleted" => ["Utility/Reading"], "already_gone" => []}, presentation!("clear", reading))
    assert_empty pro_store("read", "Utility/Reading")
    refute_empty pro_store("read", "Utility/Kept")
    refute_empty pro_store("read", "Utility/Alpha")
    assert_equal [alpha], one_offs.map { |e| e["uuid"] }
  end

  def test_delete_undoes_new_and_leaves_the_other_docs
    library = -> { JSON.parse(pro_store("--kind", "LibraryData", "read"))["value"] }
    before = library.call
    path = @spec["docs"][0]["path"] = "Utility/Candlelight - Luke 2"
    assert new_doc(path)[2].success?
    delete = ->(*paths) { Open3.capture3(env, File.join(ROOT, "bin/presentation"), "delete", *paths) }

    refute delete.call(path, "Utility/Nope")[2].success?
    refute_empty pro_store("read", path)

    assert delete.call(path)[2].success?
    assert_empty pro_store("read", path)
    refute_empty pro_store("read", SERMON)
    assert_equal before, library.call
    assert_equal ["LibraryData"], JSON.parse(pro_store("sync"))["pending"].map { |row| row["kind"] }
  end

  def macro(*args)
    Open3.capture3(env, File.join(ROOT, "bin/presentation"), "macro", *args)
  end

  def first_slide_macros
    pres = doc
    pres["cues"][ProStore.cue_ids(ProStore.groups(pres).first).first]["actions"]
      .filter_map { |action| action.dig("ActionTypeData", "macro", "identification", "parameter_name") }
  end

  def test_macro_goes_on_the_first_slide_once_and_comes_off_again
    write
    clean = outline
    assert macro("LOOK - Lyrics", SERMON)[2].success?
    assert_equal ["LOOK - Lyrics"], first_slide_macros
    assert_equal 1, outline.grep(/action macro/).size

    assert macro("LOOK - MIRROR Lyrics", SERMON)[2].success?
    assert_equal ["LOOK - MIRROR Lyrics"], first_slide_macros
    out, = macro("LOOK - MIRROR Lyrics", SERMON)
    assert_equal false, JSON.parse(out).first["changed"]
    assert_equal 3, run_write[2].exitstatus

    assert macro("--remove", "LOOK - MIRROR Lyrics", SERMON)[2].success?
    assert_equal clean, outline
  end

  def test_cleanup_takes_macros_off_and_keeps_a_doc_another_playlist_uses
    write
    assert macro("LOOK - Lyrics", SERMON)[2].success?
    list = File.join(@dir, "cleanup.json")
    cleanup = lambda do |*docs|
      File.write(list, JSON.generate({playlist: "Event", macros: {"LOOK - Lyrics" => [SERMON]}, delete: docs}))
      Open3.capture3(env, File.join(ROOT, "bin/cleanup"), list)
    end

    out, err, status = cleanup.call("Utility/Alpha", "Utility/CFC", "Utility/Gone")
    refute status.success?
    assert_includes err, "another playlist uses them: Utility/CFC"
    assert_equal ["Utility/Alpha"], JSON.parse(out)["deleted"]
    assert_empty first_slide_macros
    assert_empty pro_store("read", "Utility/Alpha")
    refute_empty pro_store("read", "Utility/CFC")
    assert cleanup.call("Utility/Alpha")[2].success?
  end

  def test_background_copies_a_docs_art_and_cleanup_takes_it_off
    write
    name = File.basename(images.first)
    background = -> { Open3.capture3(env, File.join(ROOT, "bin/presentation"), "background", SERMON, "Utility/Song") }
    _, err, status = background.call
    assert status.success?, err
    assert_equal [name], song_art
    assert_equal false, JSON.parse(background.call[0]).first["changed"]

    list = File.join(@dir, "cleanup.json")
    File.write(list, JSON.generate({playlist: "Event", macros: {}, backgrounds: {name => ["Utility/Song"]}, delete: []}))
    assert Open3.capture3(env, File.join(ROOT, "bin/cleanup"), list)[2].success?
    assert_empty song_art
  end

  def song_art
    pres = JSON.parse(pro_store("read", "Utility/Song"))["value"]
    pres["cues"][ProStore.cue_ids(ProStore.groups(pres).first).first]["actions"]
      .select { |action| action.dig("ActionTypeData", "__tag") == "media" }.map { |action| Outline.media_name(action) }
  end

  def test_import_songs_rebuilds_what_the_exporters_wrote
    songs, arrangements, back = %w[songs arrangements back].map { |name| File.join(@dir, name).tap { |dir| Dir.mkdir(dir) } }
    text = "Verse 1\nIt's a test\nsecond line\n\nnext slide\n\nChorus 7\nÉcho {one}"
    order = "Arrangement: \"v1 - Test\"\nVisual\nChorus 7\nVerse 1\nSpacer\n"
    File.write(File.join(songs, "New - Band.txt"), text)
    File.write(File.join(songs, "Song.txt"), text)
    File.write(File.join(songs, "Bad.txt"), "no section name\nhere")
    File.write(File.join(arrangements, "New - Band.txt"), order)

    out, err, status = Open3.capture3(env, File.join(ROOT, "bin/import-songs"), songs, arrangements, "Utility")
    assert_equal 1, status.exitstatus
    assert_includes out, "1 created, 1 already there"
    assert_includes err, "Bad"

    {"text_extractor.rb" => text, "arrangement_extractor.rb" => order}.each do |exporter, expected|
      assert Open3.capture3(env, "ruby", File.join(ROOT, exporter), back, "Utility/New - Band")[2].success?
      assert_equal expected, File.read(File.join(back, "New - Band.txt"))
    end
  end

  def test_compare_songs_shows_edits_and_names_the_rest
    old, new = %w[old new].map { |name| File.join(@dir, name).tap { |dir| Dir.mkdir(dir) } }
    {"Same" => "a", "Edit" => "Verse 1\nNo one <else>", "Gone" => "c"}.each { |name, text| File.write(File.join(old, "#{name}.txt"), text) }
    {"Same" => "a", "Edit" => "Verse 1\nNo else", "Added" => "d"}.each { |name, text| File.write(File.join(new, "#{name}.txt"), text) }
    page = File.join(@dir, "page.html")
    out, err, status = Open3.capture3(File.join(ROOT, "bin/compare-songs"), old, new, page)
    assert status.success?, err
    assert_equal "1 edited, 1 new, 1 only in the old folder\n", out
    html = File.read(page)
    assert_includes html, %(<div class="del">-No one &lt;else&gt;</div>)
    assert_includes html, %(<div class="add">+No else</div>)
    refute_includes html, "Same"
  end

  def test_rename_keeps_the_doc_and_moves_its_playlist_items
    before = JSON.parse(pro_store("read", "Utility/Song"))["value"]
    file = File.join(@dir, "renames.json")
    rename = ->(names) { File.write(file, JSON.generate(names)); Open3.capture3(env, File.join(ROOT, "bin/presentation"), "rename", file) }
    out, err, status = rename.call("Utility/Song" => "Utility/Hymn", "Utility/Alpha" => "Utility/Beta")
    assert status.success?, err
    assert_equal 1, JSON.parse(out)["playlist_items"]

    after = JSON.parse(pro_store("read", "Utility/Hymn"))["value"]
    refute_equal before["uuid"], after["uuid"]
    assert_equal "Hymn", after["name"]
    assert_equal "Hymn", after["ccli"]["song_title"] if after["ccli"]
    content = ->(pres) { [pres["cues"], pres["arrangements"], ProStore.groups(pres).map { |g| [ProStore.group_name(g), ProStore.group_uuid(g), ProStore.cue_ids(g)] }] }
    assert_equal content.(before), content.(after)
    playlists = pro_store("--kind", "PlaylistLibrary", "read")
    assert_includes playlists, "Libraries/Utility/Beta.pro"
    refute_includes playlists, "Libraries/Utility/Alpha.pro"
    assert_empty pro_store("read", "Utility/Song")
    refute rename.call("Utility/Gone" => "Utility/Back")[2].success?
  end

  def test_check_songs_fixes_look_alike_letters_and_hidden_characters
    songs = File.join(@dir, "songs").tap { |dir| Dir.mkdir(dir) }
    File.write(File.join(songs, "Odd.txt"), "Verse 1\nMARK\ncaf\u00e9")
    assert Open3.capture3(env, File.join(ROOT, "bin/import-songs"), songs, songs, "Utility")[2].success?
    odd = JSON.parse(pro_store("read", "Utility/Odd"))
    typed = odd["value"]["cues"].values.find { |c| ProStore.cue_text(c) }
    PresentationBuild.retext(ProStore.slide(typed["actions"][0])["base_slide"]["elements"][0], "\u2060O'er fir\u0435\ncaf\u00e9")
    assert Open3.capture3(env, TestStore::PYTHON, File.join(ROOT, "pro_store.py"), "write", stdin_data: JSON.generate(odd))[2].success?
    assert Open3.capture3(env, "ruby", File.join(ROOT, "text_extractor.rb"), songs, "Utility/Odd")[2].success?
    assert_equal "Verse 1\nO'er fire\ncaf\u00e9", File.read(File.join(songs, "Odd.txt"))
    check = ->(*args) { Open3.capture3(env, File.join(ROOT, "bin/check-songs"), *args, "Utility/Odd") }

    assert_includes check.call[0], "look-alike"
    out, err, status = check.call("--fix")
    assert status.success?, out + err
    pres = JSON.parse(pro_store("read", "Utility/Odd"))["value"]
    cue = pres["cues"].values.find { |c| ProStore.cue_text(c) }
    assert_equal ["O'er fire", "caf\u00e9"], ProStore.cue_text(cue)
    text = ProStore.slide(cue["actions"][0])["base_slide"]["elements"][0]["element"]["text"]
    assert_equal [14], text["attributes"]["custom_attributes"].map { |attr| attr["range"]["end"] }.uniq
  end

  def test_stage_sets_the_confidence_layout_beside_a_macro
    write
    clean = outline
    stage = ->(*args) { Open3.capture3(env, File.join(ROOT, "bin/presentation"), "stage", *args) }
    assert macro("LOOK - Lyrics", SERMON)[2].success?
    assert stage.call("Current", SERMON)[2].success?
    assert stage.call("Current-Next", SERMON)[2].success?
    pres = doc
    actions = pres["cues"][ProStore.cue_ids(ProStore.groups(pres).first).first]["actions"]
    set = actions.filter_map { |action| action.dig("ActionTypeData", "stage", "stage_screen_assignments") }
    assert_equal [[{"screen" => {"parameter_name" => "CONF", "parameter_uuid" => "C1"},
                    "layout" => {"parameter_name" => "Current-Next", "parameter_uuid" => "S2"}}]], set
    assert_equal ["LOOK - Lyrics"], first_slide_macros
    assert_equal false, JSON.parse(stage.call("Current-Next", SERMON)[0]).first["changed"]
    refute stage.call("Nope", SERMON)[2].success?

    assert stage.call("--remove", "Current-Next", SERMON)[2].success?
    assert macro("--remove", "LOOK - Lyrics", SERMON)[2].success?
    assert_equal clean, outline
  end

  def slide_actions(number)
    pres = doc
    pres["cues"][ProStore.groups(pres).flat_map { |group| ProStore.cue_ids(group) }[number - 1]]["actions"]
  end

  def test_slide_puts_a_macro_and_a_stage_layout_on_a_later_slide
    write
    clean = outline
    first = slide_actions(1)
    stage = ->(*args) { Open3.capture3(env, File.join(ROOT, "bin/presentation"), "stage", *args) }
    _, err, status = macro("--slide", "2", "LOOK - Lyrics", SERMON)
    assert status.success?, err
    assert stage.call("--slide", "2", "Current", SERMON)[2].success?

    assert_equal first, slide_actions(1)
    second = slide_actions(2)
    assert_equal ["LOOK - Lyrics"], second.filter_map { |action| action.dig("ActionTypeData", "macro", "identification", "parameter_name") }
    assert_equal [["Current"]], second.filter_map { |action| action.dig("ActionTypeData", "stage", "stage_screen_assignments")&.map { |a| a.dig("layout", "parameter_name") } }

    assert stage.call("--remove", "--slide", "2", "Current", SERMON)[2].success?
    assert macro("--remove", "--slide", "2", "LOOK - Lyrics", SERMON)[2].success?
    assert_equal clean, outline

    %w[999 0 two].each do |number|
      _, err, status = macro("--slide", number, "LOOK - Lyrics", SERMON)
      refute status.success?, number
      assert_includes err, "slide"
    end
    assert_equal clean, outline
  end

  def test_an_unknown_macro_is_refused
    _, err, status = macro("LOOK - Nope", SERMON)
    refute status.success?
    assert_includes err, 'no macro "LOOK - Nope"'
  end

  def test_new_refuses_a_taken_name_and_an_unknown_library
    _, err, status = new_doc(SERMON.downcase)
    refute status.success?
    assert_includes err, "already exists"
    _, err, status = new_doc("Nope/X")
    refute status.success?
    assert_includes err, 'no library \'Nope\''
  end

  def test_an_older_version_writes_back_after_its_groups_were_replaced
    before = doc
    write
    refute_equal Outline.doc(SERMON, before), outline
    _, err, status = Open3.capture3(env, TestStore::PYTHON, File.join(ROOT, "pro_store.py"), "write",
                                    stdin_data: JSON.generate({path: SERMON, value: before}))
    assert status.success?, err
    assert_equal Outline.doc(SERMON, before), outline
  end

  def outline
    Outline.doc(SERMON, doc)
  end

  def edit_first_scripture(text)
    edited = doc
    cue = edited["cues"].values.find { |c| c["actions"][0].dig("label", "text") == "Luke 1:30" }
    PresentationBuild.retext(PresentationBuild.element(ProStore.slide(cue["actions"][0])["base_slide"], "Scripture", {}), text)
    input = JSON.generate({path: SERMON, value: edited})
    _, err, status = Open3.capture3(env, TestStore::PYTHON, File.join(ROOT, "pro_store.py"), "write", stdin_data: input)
    assert status.success?, err
  end

  def test_builds_the_sermon_doc_from_the_spec
    result = write

    assert result["docs"][0]["changed"]
    lines = outline
    assert_equal [SERMON, "  Blank", "    image Behold - Blank without Title.png", "  Title", "    image Behold - Title.png",
                  "  Luke 1:30-38",
                  "    Luke 1:30 | And the angel said unto her, Fear not, Mary: for thou hast found favour with God. | bg Behold - Blank without Title.png"],
                 lines.first(7)
    assert_includes lines, "    Acts 1:8 | But ye shall receive power, after that the Holy Ghost is come upon you: and ye shall be witnesses unto me both in Jerusalem, and in all Judaea, and in Samaria, and unto the uttermost part of the earth. | bg Behold - Blank with Title.png"
    assert_equal Outline.spec(@spec.merge("playlist" => nil)).grep(/arrangement/), lines.grep(/arrangement/)
    refute_includes lines, "  arrangement s: (empty)"
  end

  def test_each_verse_slide_is_labelled_and_referenced_with_that_verse
    write
    cue = doc["cues"].values.find { |c| c["actions"][0].dig("label", "text") == "Luke 1:37" }
    elements = ProStore.slide(cue["actions"][0])["base_slide"]["elements"]

    assert_equal [["Scripture", ["For with God nothing shall be impossible."]], ["Reference", ["Luke 1:37"]]],
                 elements.map { |e| [e.dig("element", "name"), ProStore.element_lines(e)] }
    assert_equal [[], [{"Attribute" => {"capitalization" => 1, "__tag" => "capitalization"}, "range" => {"end" => 9, "start" => 0}}]],
                 elements.map { |e| e.dig("element", "text", "attributes", "custom_attributes") }
  end

  def test_a_scripture_block_fades_in_then_cuts_between_its_verses
    write
    built = doc
    transitions = ProStore.groups(built).to_h do |node|
      [ProStore.group_name(node), ProStore.cue_ids(node).map { |id| ProStore.slide(built["cues"][id]["actions"][0])["transition"]&.dig("effect", "name") }]
    end

    assert_equal [nil, *["Cut"] * 8], transitions["Luke 1:30-38"]
    assert_equal [nil], transitions["Title"]
    assert_equal [nil], transitions["Blank"]
  end

  def test_images_are_imported_and_reuse_the_theme_background_asset
    result = write

    assert_equal images.map { |name| "Media/Assets/#{name}" }.sort, result["imported"].sort
    blank = doc["cues"].values.find { |c| c["actions"][0].dig("label", "text") == "Behold - Blank without Title.png" }
    element = blank["actions"][1].dig("ActionTypeData", "media", "element")
    assert_equal BLANK_ASSET, element["asset_id"]
    assert_equal({"height" => 4.0, "width" => 4.0}, element.dig("TypeProperties", "image", "drawing", "natural_size"))
  end

  def test_a_background_image_goes_on_the_background_layer
    slide = @spec["docs"][0]["groups"].flat_map { |g| g["slides"] }.find { |s| s["kind"] == "image" }
    slide["background"] = true
    write

    layers = doc["cues"].values.flat_map { |cue| cue["actions"] }.select { |a| a.dig("ActionTypeData", "__tag") == "media" }
      .to_h { |a| [Outline.media_name(a), a.dig("ActionTypeData", "media", "layer_type")] }
    assert_equal 0, layers[slide["file"]]
    assert_equal 1, layers[(images - [slide["file"]]).last]
  end

  def test_rewriting_the_same_spec_changes_nothing
    write
    before = doc

    result = write
    refute result["docs"][0]["changed"]
    assert_empty result["imported"]
    assert_equal before, doc
  end

  def test_refuses_a_doc_edited_since_it_was_built_for_this_plan
    write
    edit_first_scripture("Hand edited")
    before = doc

    _, err, status = run_write
    assert_equal 3, status.exitstatus
    assert_match(/changed since it was built for plan 86380455/, err)
    assert_equal before, doc
  end

  def test_a_new_plan_overwrites_last_weeks_edits
    write
    edit_first_scripture("Hand edited")
    next_week = @spec.merge("stamp" => @spec["stamp"].merge("plan_id" => "86380456"))

    assert write(next_week)["docs"][0]["changed"]
    assert_includes outline.join("\n"), "Fear not, Mary"
  end

  def test_scripture_text_keeps_quotes_braces_and_non_latin_characters
    text = "He said, “Fear not {Mary}” \\ — א \u{1F54A}\nSecond line"
    @spec["docs"][0]["groups"][2]["slides"][0]["text"] = text
    write

    cue = doc["cues"].values.find { |c| c["actions"][0].dig("label", "text") == "Luke 1:30" }
    scripture = ProStore.slide(cue["actions"][0])["base_slide"]["elements"][0]
    assert_equal text.split("\n"), ProStore.element_lines(scripture)
    assert_equal [], scripture.dig("element", "text", "attributes", "custom_attributes")
  end

  def test_unknown_theme_is_refused_before_anything_is_written
    before = doc
    @spec["docs"][0]["groups"][2]["theme"] = "S - NOPE"
    _, err, status = run_write

    refute status.success?
    assert_match(/no theme slide "S - NOPE"/, err)
    assert_equal before, doc
    refute File.exist?(File.join(@dir, "stamps.json"))
  end

  def test_missing_doc_is_refused
    @spec["docs"][0]["path"] = "Service Elements/_SERMON - NOPE"
    _, err, status = run_write

    refute status.success?
    assert_match(/no presentation at Service Elements\/_SERMON - NOPE/, err)
  end

  def test_element_lines_reads_cocoa_unicode_escapes
    rtf = "{\\rtf1\\ansi\\ansicpg1252\\cocoartf2907\n\\f0\\fs100 \\cf2 Yes I'v\\uc0\\u1077  got it\\\nOl\\'e9}"
    element = {"element" => {"text" => {"rtf_data" => {"$bytes" => Base64.strict_encode64(rtf)}}}}

    assert_equal ["Yes I'vе got it", "Olé"], ProStore.element_lines(element)
  end
end
