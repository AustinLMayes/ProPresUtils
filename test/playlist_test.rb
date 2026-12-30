require 'minitest/autorun'
require 'json'
require 'open3'
require 'tmpdir'
require_relative '../playlist_build'
require_relative 'test_store'

class PlaylistTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  FIXTURES = File.join(ROOT, "test/fixtures")
  MAIN = "0E7C0D0B-4F43-4D2A-9C8E-3A6F0F6B8D11"

  def setup
    @dir = Dir.mktmpdir
    @db = File.join(@dir, "workspace-v1.sqlite3")
    @ledger = File.join(@dir, "state/playlists.json")
    @spec = JSON.parse(File.read(File.join(FIXTURES, "2026-12-20/build-spec.json")))
    @arrangements = JSON.parse(File.read(File.join(FIXTURES, "2026-12-20/arrangements.json")))
    @arrangements["Service Elements/_SERMON - SUNDAY"] << {"uuid" => MAIN, "name" => "Main"}
    @songs = {}
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def python
    File.join(ROOT, ".venv/bin/python")
  end

  def templates
    JSON.parse(File.read(File.join(FIXTURES, "playlists/PlaylistTemplates.json")))
  end

  def hand_built_library
    JSON.parse(File.read(File.join(FIXTURES, "2026-12-20/PlaylistLibrary.json")))
  end

  def build_store(templates: self.templates, library: hand_built_library)
    rows = [
      {kind: "PlaylistTemplates", value: templates},
      {kind: "PlaylistLibrary", value: library, trees: %w[playlists live_video_playlist_nodes]}
    ] + @arrangements.map do |path, arrs|
      {kind: "Presentation", path: path, trees: %w[cue_group_placements],
       value: {"name" => File.basename(path), "arrangements" => arrs, **@songs.fetch(path, {})}}
    end
    _, err, status = TestStore.build(@db, rows)
    assert status.success?, err
  end

  def song(arrangements, wordless: [])
    sermon = JSON.parse(File.read(File.join(FIXTURES, "2026-12-20/_SERMON - SUNDAY.json")))["value"]
    words = sermon["cues"].values.find { |cue| ProStore.cue_text(cue) }
    blank = ProStore.blank_cue
    nodes = arrangements.values.flatten.uniq.to_h do |name|
      node = ProStore.group_node(name, nil, nil)
      node["children"] << ProStore.cue_node((wordless.include?(name) ? blank : words)["uuid"])
      [name, node]
    end
    {"cues" => {words["uuid"] => words, blank["uuid"] => blank}, "cue_group_placements" => nodes.values,
     "arrangements" => arrangements.map { |name, names| {"uuid" => ProStore.new_uuid, "name" => name, "group_identifiers_v2" => names.map { |n| ProStore.group_uuid(nodes[n]) }} }}
  end

  def playlist(*args)
    Open3.capture3({"PROPRES_DB" => @db, "PROPRES_PLAYLIST_LEDGER" => @ledger}, File.join(ROOT, "bin/playlist"), *args)
  end

  def write(playlist_spec)
    spec_file = File.join(@dir, "spec.json")
    File.write(spec_file, JSON.generate(@spec.merge("playlist" => playlist_spec)))
    out, err, status = playlist("write", spec_file)
    assert status.success?, err
    JSON.parse(out)
  end

  def library
    out, err, status = Open3.capture3({"PROPRES_DB" => @db}, python, File.join(ROOT, "pro_store.py"),
                                      "--kind", "PlaylistLibrary", "read")
    assert status.success?, err
    JSON.parse(out)["value"]
  end

  def stored(kind)
    Open3.capture3({"PROPRES_DB" => @db}, "sqlite3", @db, "select hex(snapshot) from workspace_streams where kind = '#{kind}'")[0]
  end

  def playlist_node(name)
    library["playlists"].flat_map { |group| group["children"] }.find { |node| node["meta"]["name"] == name }
  end

  def items(name)
    playlist_node(name)["children"].map { |node| [node["meta"]["name"], node["meta"]["Kind"]] }
  end

  def kinds(name)
    playlist_node(name)["children"].map do |node|
      type = node.dig("meta", "Kind", "item", "ItemType")
      [node["meta"]["name"], type["__tag"], type.dig("presentation", "arrangement")]
    end
  end

  def test_rebuilds_the_hand_built_playlist_from_the_spec
    build_store
    result = write(@spec["playlist"])

    assert result["changed"]
    assert_empty result["missing"]
    expected = items("01 Sunday Standard").map do |name, kind|
      next [name, kind] unless name == "_SERMON - SUNDAY"
      sermon = JSON.parse(JSON.generate(kind))
      sermon["item"]["ItemType"]["presentation"]["arrangement"] = MAIN
      [name, sermon]
    end
    assert_equal expected, items("Christmas for Christ Sunday")
  end

  def test_new_playlist_goes_in_the_existing_group
    build_store
    write(@spec["playlist"])

    assert_equal [["PLAYLIST", ["01 Sunday Standard", "Christmas for Christ Sunday"]]],
                 library["playlists"].map { |group| [group["meta"]["name"], group["children"].map { |n| n["meta"]["name"] }] }
  end

  def test_writes_into_a_library_with_no_playlists_left
    emptied = hand_built_library
    hand_built = emptied["playlists"].flat_map { |group| group["children"] }.find { |node| node["meta"]["name"] == "01 Sunday Standard" }
    emptied["playlists"].each { |group| group["children"] = [] }
    build_store(library: emptied)

    assert write(@spec["playlist"])["changed"]
    assert_equal hand_built["children"].map { |node| node["meta"]["name"] }, items("Christmas for Christ Sunday").map(&:first)
  end

  def test_rewriting_the_same_spec_changes_nothing
    build_store
    write(@spec["playlist"])
    uuids = playlist_node("Christmas for Christ Sunday")["children"].map { |n| n["meta"]["uuid"] }

    assert_equal false, write(@spec["playlist"])["changed"]
    assert_equal uuids, playlist_node("Christmas for Christ Sunday")["children"].map { |n| n["meta"]["uuid"] }
  end

  def test_rewrite_updates_the_playlist_in_place
    build_store
    write(@spec["playlist"])
    slots = @spec["playlist"]["slots"].reject { |s| s["doc"] == "Utility/CFC" }
    slots.find { |s| s["doc"] == "Global Songs/What A God - SEU Worship" }["arrangement"] = "v1.1 - Extended"

    assert write(@spec["playlist"].merge("slots" => slots))["changed"]
    assert_equal 1, library["playlists"][0]["children"].count { |n| n["meta"]["name"] == "Christmas for Christ Sunday" }
    names = kinds("Christmas for Christ Sunday")
    refute names.any? { |name, _, _| name == "CFC" }
    assert_includes names, ["What A God - SEU Worship", "presentation", "F334767F-0BDE-497D-9B0C-6F54F4F5E93C"]
  end

  def test_remove_drops_the_playlist_and_its_items
    build_store
    write(@spec["playlist"])
    templates_before = stored("PlaylistTemplates")
    out, err, status = playlist("remove", "01 Sunday Standard", "--template-named")

    assert status.success?, err
    assert_equal templates_before, stored("PlaylistTemplates")
    assert_equal({"removed" => ["01 Sunday Standard"]}, JSON.parse(out))
    assert_equal [["PLAYLIST", ["Christmas for Christ Sunday"]]],
                 library["playlists"].map { |group| [group["meta"]["name"], group["children"].map { |n| n["meta"]["name"] }] }
    left = TestStore.containers(@db, "PlaylistLibrary", "playlists").map(&:first)
    assert_equal ["PLAYLIST", "Christmas for Christ Sunday", *items("Christmas for Christ Sunday").map(&:first)].sort, left.sort
  end

  def ledger
    JSON.parse(File.read(@ledger))
  end

  def run_ok(*args)
    out, err, status = playlist(*args)
    assert status.success?, err
    JSON.parse(out)
  end

  def hand_made(*names)
    library = hand_built_library
    names.each_with_index do |name, i|
      uuid = format("00000000-0000-4000-8000-%012d", i + 1)
      library["playlists"][0]["children"] << {"meta" => {"uuid" => uuid, "name" => name,
                                                          "Kind" => {"__tag" => "playlist", "playlist" => {"LinkData" => {"__tag" => nil}}}},
                                              "children" => []}
    end
    library
  end

  def test_write_records_the_playlist_uuid_and_service_date_in_the_ledger
    build_store
    result = write(@spec["playlist"].merge("name" => "Sun. Dec. 20th"))

    assert_equal playlist_node("Sun. Dec. 20th")["meta"]["uuid"], result["uuid"]
    items = PlaylistBuild.sequence(playlist_node("Sun. Dec. 20th")["children"])
    assert_equal [{"uuid" => result["uuid"], "name" => "Sun. Dec. 20th", "date" => "2026-12-20", "items" => items}], ledger
    assert_equal [["header", "Sermon"], ["presentation", "_SERMON - SUNDAY", "Service Elements/_SERMON - SUNDAY"]], items[10, 2]
  end

  def test_clear_removes_a_past_ledger_playlist_and_only_asks_about_a_same_named_one_it_never_made
    build_store(library: hand_made("Sun. Dec. 20th"))
    ours = write(@spec["playlist"].merge("name" => "Christmas for Christ Sunday"))["uuid"]
    run_ok("rename", "Christmas for Christ Sunday", "Sun. Dec. 20th AM")
    templates_before = stored("PlaylistTemplates")
    result = run_ok("clear", "--before", "2026-12-23")

    assert_equal [{"name" => "Sun. Dec. 20th AM", "uuid" => ours, "date" => "2026-12-20"}], result["removed"]
    assert_equal [{"name" => "Sun. Dec. 20th", "uuid" => "00000000-0000-4000-8000-000000000001", "date" => "2026-12-20",
                   "why" => "not in the ledger"}], result["ask"]
    assert_nil playlist_node("Sun. Dec. 20th AM")
    refute_nil playlist_node("Sun. Dec. 20th")
    refute_nil playlist_node("01 Sunday Standard")
    assert_equal templates_before, stored("PlaylistTemplates")
    assert_empty ledger
  end

  def test_clear_never_removes_a_ledger_playlist_renamed_like_a_template
    build_store(library: hand_made("02 Wednesday Standard"))
    uuid = "00000000-0000-4000-8000-000000000001"
    FileUtils.mkdir_p(File.dirname(@ledger))
    File.write(@ledger, JSON.generate([{"uuid" => uuid, "name" => "Wed. Dec. 16th", "date" => "2026-12-16"}]))
    before = [library, stored("PlaylistTemplates")]
    result = run_ok("clear", "--before", "2026-12-23")

    assert_empty result["removed"]
    assert_equal [{"name" => "02 Wednesday Standard", "uuid" => uuid, "date" => "2026-12-16", "why" => "named like a template"}], result["ask"]
    assert_equal before, [library, stored("PlaylistTemplates")]
  end

  def test_past_asks_about_every_dated_name_style_it_has_no_record_of_and_skips_upcoming_and_undated_ones
    build_store(library: hand_made("12.20.26 Sunday AM", "Sun. Dec. 20th PM", "Dec. 20th", "Sunday AM Service 2026-12-20",
                                   "Sun. Jan. 3rd", "12.27.26 Sunday AM", "Christmas Candlelight Service", "13.40.26 Typo"))
    result = run_ok("past", "--before", "2026-12-23")

    assert_empty result["remove"]
    assert_equal ["12.20.26 Sunday AM", "Sun. Dec. 20th PM", "Dec. 20th", "Sunday AM Service 2026-12-20"], result["ask"].map { |r| r["name"] }
    assert_equal ["2026-12-20"], result["ask"].map { |r| r["date"] }.uniq
  end

  def test_past_leaves_a_ledger_playlist_whose_service_hasnt_happened
    build_store
    write(@spec["playlist"].merge("name" => "Sun. Dec. 20th"))

    assert_equal({"remove" => [], "ask" => []}, run_ok("past", "--before", "2026-12-20"))
    assert_equal ["Sun. Dec. 20th"], run_ok("past", "--before", "2026-12-21")["remove"].map { |r| r["name"] }
  end

  def test_clear_with_nothing_due_writes_nothing
    build_store
    before = stored("PlaylistLibrary")

    assert_equal({"removed" => [], "ask" => []}, run_ok("clear", "--before", "2026-12-23"))
    assert_equal before, stored("PlaylistLibrary")
  end

  def test_record_backfills_an_existing_playlist_and_rename_keeps_the_ledger_in_step
    build_store(library: hand_made("Sunday AM Service 2026-12-27"))
    recorded = run_ok("record", "Sunday AM Service 2026-12-27", "--date", "2026-12-27")
    run_ok("rename", "Sunday AM Service 2026-12-27", "Sun. Dec. 27th")

    assert_equal "00000000-0000-4000-8000-000000000001", recorded["uuid"]
    assert_equal [{"uuid" => recorded["uuid"], "name" => "Sun. Dec. 27th", "date" => "2026-12-27", "items" => []}], ledger
    _, err, status = playlist("record", "01 Sunday Standard", "--date", "2026-12-20")
    refute status.success?
    assert_includes err, "is a template's name"
  end

    def test_rename_changes_only_the_name
      build_store
      write(@spec["playlist"].merge("name" => "Sunday AM Service 2026-12-27"))
      before = playlist_node("Sunday AM Service 2026-12-27")
      out, err, status = playlist("rename", "Sunday AM Service 2026-12-27", "Dec. 27th AM")

      assert status.success?, err
      assert_equal({"renamed" => "Sunday AM Service 2026-12-27", "to" => "Dec. 27th AM", "uuid" => before["meta"]["uuid"]}, JSON.parse(out))
      assert_nil playlist_node("Sunday AM Service 2026-12-27")
      after = playlist_node("Dec. 27th AM")
      assert_equal before.merge("meta" => before["meta"].merge("name" => "Dec. 27th AM")), after
    end

    def test_rename_refuses_a_missing_playlist_a_taken_name_or_a_template_name_and_writes_nothing
      build_store
      write(@spec["playlist"])
      before = [library, stored("PlaylistTemplates")]
      {["Nope", "Dec. 27th"] => %(no playlist "Nope"),
       ["Christmas for Christ Sunday", "01 Sunday Standard"] => %("01 Sunday Standard" is already a playlist),
       ["Christmas for Christ Sunday", "02 Wednesday Standard"] => %("02 Wednesday Standard" is a template's name)}.each do |args, message|
        _, err, status = playlist("rename", *args)
        refute status.success?
        assert_includes err, message
      end
      assert_equal before, [library, stored("PlaylistTemplates")]
    end

  def test_remove_refuses_a_playlist_named_like_a_template_and_writes_nothing
    build_store
    before = [library, stored("PlaylistTemplates")]
    _, err, status = playlist("remove", "01 Sunday Standard")

    refute status.success?
    assert_includes err, %("01 Sunday Standard" shares a template's name)
    assert_equal before, [library, stored("PlaylistTemplates")]
  end

  def test_remove_refuses_a_playlist_that_isnt_there_and_writes_nothing
    build_store
    before = library
    _, err, status = playlist("remove", "01 Sunday Standard", "Sunday AM Service 2026-12-27", "--template-named")

    refute status.success?
    assert_includes err, %(no playlist "Sunday AM Service 2026-12-27")
    assert_equal before, library
  end

  def test_slots_fill_placeholders_in_order
    build_store
    write({"name" => "Prayer Gathering", "template" => "03 Prayer Gathering", "slots" => [
      {"slot" => "Opener", "doc" => "Global Songs/Heaven - UPCI Music", "arrangement" => "v1 - UPCI Music"},
      {"slot" => "Worship", "doc" => "Global Songs/I Know A Name - Elevation Worship", "arrangement" => nil},
      {"slot" => "Worship", "doc" => "Global Songs/Ask Me Why - Michael Bethany", "arrangement" => nil}
    ]})

    assert_equal [
      ["Pre Service", "header", nil], ["_PREPOST-BRAND", "presentation", nil],
      ["Opener", "header", nil], ["Heaven - UPCI Music", "presentation", "FC4A4048-8691-41AC-8F8E-40DDEEE748BC"],
      ["Preliminaries", "header", nil], ["_PRELIM-BRAND", "presentation", nil],
      ["Worship", "header", nil], ["I Know A Name - Elevation Worship", "presentation", nil],
      ["Personal Prayer", "header", nil], ["_PRAYER-LOOP", "presentation", nil],
      ["Worship", "header", nil], ["Ask Me Why - Michael Bethany", "presentation", nil],
      ["Post Service", "header", nil], ["_PREPOST-BRAND", "presentation", nil]
    ], kinds("Prayer Gathering")
  end

  def test_unfilled_placeholders_stay
    build_store
    write({"name" => "Prayer Gathering", "template" => "03 Prayer Gathering", "slots" => []})

    assert_equal ["Song 1", "Song 2", "Song 3"], kinds("Prayer Gathering").select { |_, tag, _| tag == "placeholder" }.map(&:first)
  end

  def test_unfilled_template_docs_drop_the_booth_path_like_the_app
    build_store
    write({"name" => "Prayer Gathering", "template" => "03 Prayer Gathering", "slots" => []})

    path = items("Prayer Gathering").find { |name, _| name == "_PRAYER-LOOP" }[1].dig("item", "ItemType", "presentation", "document_path")
    assert_equal({"__tag" => "local", "local" => {"root" => 10, "path" => "Libraries/Service Elements/_PRAYER-LOOP.pro"}},
                 path["RelativeFilePath"])
    assert_nil path["Storage"]
  end

  def test_a_slot_naming_a_template_doc_fills_it_before_a_placeholder
    with_guest = templates
    sunday = with_guest["templates"].find { |t| t["name"] == "01 Sunday Standard" }
    sermon = sunday["playlist_items"].index { |item| item["name"] == "Sermon" }
    sunday["playlist_items"].insert(sermon + 1, {"uuid" => "D0C5A7E1-0000-4000-8000-000000000001", "is_hidden" => false,
                                                 "name" => "Guest", "ItemType" => {"__tag" => "placeholder", "placeholder" => {}}})
    build_store(templates: with_guest)
    write({"name" => "S", "template" => "01 Sunday Standard", "slots" => [
      {"slot" => "Sermon", "doc" => "Service Elements/_SERMON - SUNDAY", "arrangement" => "Main"}
    ]})

    assert_equal [["Sermon", "header", nil], ["Guest", "placeholder", nil], ["_SERMON - SUNDAY", "presentation", MAIN]],
                 kinds("S")[6, 3]
  end

  def test_a_slot_past_the_placeholders_of_a_repeated_header_is_refused
    build_store
    spec_file = File.join(@dir, "spec.json")
    songs = 3.times.map { {"slot" => "Worship", "doc" => "Global Songs/Heaven - UPCI Music", "arrangement" => nil} }
    File.write(spec_file, JSON.generate(@spec.merge("playlist" => {"name" => "PG", "template" => "03 Prayer Gathering", "slots" => songs})))
    _, err, status = playlist("write", spec_file)

    refute status.success?
    assert_match(/Worship.*more than once/, err)
    assert_nil playlist_node("PG")
  end

  def test_without_a_template_the_slots_make_the_headers
    @arrangements["Service Elements/_SERMON - WED"] = [{"uuid" => "E1", "name" => "Luke 2"}, {"uuid" => "E2", "name" => "Light"}]
    build_store
    spec = {"name" => "Christmas Candlelight Service", "template" => nil, "slots" => [
      {"slot" => "Pre Service", "doc" => "Service Elements/_PREPOST-BRAND", "arrangement" => nil},
      {"slot" => "Candlelight", "doc" => "Service Elements/_SERMON - WED", "arrangement" => "Luke 2"},
      {"slot" => "Candlelight", "doc" => "Global Songs/Heaven - UPCI Music", "arrangement" => "v1 - UPCI Music"},
      {"slot" => "Candlelight", "doc" => "Service Elements/_SERMON - WED", "arrangement" => "Light"}
    ]}
    result = write(spec)

    assert_empty result["missing"]
    assert_equal [
      ["Pre Service", "header", nil], ["_PREPOST-BRAND", "presentation", nil],
      ["Candlelight", "header", nil], ["_SERMON - WED", "presentation", "E1"],
      ["Heaven - UPCI Music", "presentation", "FC4A4048-8691-41AC-8F8E-40DDEEE748BC"], ["_SERMON - WED", "presentation", "E2"]
    ], kinds(spec["name"])
    assert_equal false, write(spec)["changed"]
  end

  def test_headers_without_a_template_each_get_their_own_color
    build_store
    names = ["Pre Service", "Opening", "The Christmas Story", "Candlelight", "Post Service"]
    write({"name" => "C", "template" => nil,
           "slots" => names.map { |name| {"slot" => name, "doc" => "Service Elements/_PREPOST-BRAND", "arrangement" => nil} }})

    sunday = templates["templates"].find { |t| t["name"] == "01 Sunday Standard" }["playlist_items"]
      .to_h { |item| [item["name"], item.dig("ItemType", "header", "color")] }
    got = items("C").to_h { |name, kind| [name, kind.dig("item", "ItemType", "header", "color")] }.slice(*names)
    assert_equal sunday.values_at("Pre Service", "Opener", "Preliminaries", "Worship", "Post Service"), got.values
    assert_equal got.values.uniq, got.values
  end

  def test_new_items_nest_loro_containers_the_way_the_app_does
    build_store
    before = TestStore.containers(@db, "PlaylistLibrary", "playlists").map(&:last).uniq
    write({"name" => "Prayer Gathering", "template" => "03 Prayer Gathering", "slots" => []})
    after = TestStore.containers(@db, "PlaylistLibrary", "playlists")

    item = %w[Kind Kind/item Kind/item/ItemType]
    assert_includes before, %w[Kind Kind/playlist Kind/playlist/LinkData]
    assert_empty after.reject { |_, nested| nested.include?("Kind") }
    assert_equal [%w[Kind Kind/group], %w[Kind Kind/playlist Kind/playlist/LinkData],
                  item + %w[Kind/item/ItemType/header Kind/item/ItemType/header/actions],
                  item + %w[Kind/item/ItemType/placeholder],
                  item + %w[Kind/item/ItemType/presentation]].sort, after.map(&:last).uniq.sort
  end

  def test_unknown_slot_is_refused
    build_store
    spec_file = File.join(@dir, "spec.json")
    File.write(spec_file, JSON.generate(@spec.merge("playlist" => {"name" => "X", "template" => "01 Sunday Standard",
                                                                   "slots" => [{"slot" => "Countdown", "doc" => "Utility/CFC", "arrangement" => nil}]})))
    _, err, status = playlist("write", spec_file)

    refute status.success?
    assert_match(/Countdown/, err)
  end

  def test_missing_song_and_arrangement_are_reported_and_the_rest_slotted
    build_store
    slots = @spec["playlist"]["slots"] + [
      {"slot" => "Worship", "doc" => "Global Songs/Not In The Library", "arrangement" => "v1 - Live"},
      {"slot" => "Altar", "doc" => "Global Songs/Heaven - UPCI Music", "arrangement" => "v2 - Acoustic"}
    ]
    result = write(@spec["playlist"].merge("slots" => slots))

    assert_equal [
      {"slot" => "Worship", "doc" => "Global Songs/Not In The Library", "arrangement" => "v1 - Live", "missing" => "doc"},
      {"slot" => "Altar", "doc" => "Global Songs/Heaven - UPCI Music", "arrangement" => "v2 - Acoustic", "missing" => "arrangement"}
    ], result["missing"]
    names = kinds("Christmas for Christ Sunday")
    refute names.any? { |name, _, _| name == "Not In The Library" }
    assert_equal ["Altar", "header", nil], names[13]
    assert_equal ["Heaven - UPCI Music", "presentation", nil], names[14]
  end

  def test_arrangements_lists_names_and_resolves_the_pco_token
    build_store
    out, err, status = playlist("arrangements", "Global Songs/What A God - SEU Worship", "--pco", "v1")

    assert status.success?, err
    assert_equal({"doc" => "Global Songs/What A God - SEU Worship",
                  "arrangements" => ["v1 - Full", "v1.1 - Extended", "v1.2 - TAG: Bridge", "v1.3 - ONLY Extended"],
                  "pco" => "v1", "resolved" => "v1 - Full"}, JSON.parse(out))
  end

  def test_a_doubled_refrain_a_split_section_and_a_vamp_play_the_same_order
    ours = ["Verse 1", "Chorus 1", "Chorus 2", "Refrain 1", "Refrain 1", "Bridge 1", "Bridge 1", "Chorus 1", "Chorus 2", "Refrain 1", "Refrain 1"]
    plan = ["Intro 1", "Verse 1", "Chorus 1", "Refrain 1", "Vamp 1", "Bridge 1", "Bridge 1", "Chorus 1", "Refrain 1", "Ending 1"]

    assert PlaylistBuild.same_order?(plan, ours)
    assert PlaylistBuild.same_order?(["Verse", "Chorus", "Bridge"], ["Verse 1", "Chorus 1", "Chorus 2", "Bridge 1"])
    assert PlaylistBuild.same_order?(["Verse 1", "Refrain 1"], ["Verse 1", "Refrain 1"])
    assert PlaylistBuild.same_order?(["Refrain 1", "Refrain 1"], ["Refrain 1", "Refrain 1"])
    assert PlaylistBuild.same_order?(["Verse 1", "Vamp 1"], ["Verse 1", "Vamp"])
    %w[Intro Turnaround Interlude Instrumental Vamp Ending Outro].each { |name| assert PlaylistBuild.same_order?([name, "Verse 1"], ["Verse 1"]), name }
  end

  def test_any_other_difference_plays_another_order
    {"a verse the plan leaves out" => [["Verse 1", "Chorus 1"], ["Verse 1", "Verse 2", "Chorus 1"]],
     "a verse the doc leaves out" => [["Verse 1", "Verse 2", "Chorus 1"], ["Verse 1", "Chorus 1"]],
     "a repeat that isn't a refrain" => [["Verse 1", "Bridge 1"], ["Verse 1", "Bridge 1", "Bridge 1"]],
     "a chorus the plan names itself" => [["Chorus 1", "Verse 1", "Chorus 2"], ["Chorus 1", "Chorus 2", "Verse 1", "Chorus 2"]],
     "a third chorus the plan doesn't have" => [["Chorus 1", "Chorus 2"], ["Chorus 1", "Chorus 2", "Chorus 3"]],
     "a third chorus after only the second" => [["Verse 1", "Chorus 2"], ["Verse 1", "Chorus 2", "Chorus 3"]],
     "a second chorus when the plan names a third" => [["Chorus 1", "Chorus 3"], ["Chorus 1", "Chorus 2", "Chorus 3"]],
     "a verse after the second" => [["Verse 2"], ["Verse 2", "Verse 3"]],
     "only the second half of a split" => [["Chorus 1"], ["Chorus 2"]],
     "a split played backwards" => [["Chorus 1"], ["Chorus 2", "Chorus 1"]],
     "a refrain tripled" => [["Refrain 1"], ["Refrain 1", "Refrain 1", "Refrain 1"]],
     "a vamp with words the plan doesn't have" => [["Verse 1", "Bridge 1"], ["Verse 1", "Vamp 1", "Bridge 1"]],
     "an outro with words the plan doesn't have" => [["Verse 1"], ["Verse 1", "Outro"]],
     "a chorus the doc leaves out" => [["Verse 1", "Chorus 1"], ["Verse 1"]],
     "a bridge the doc leaves out" => [["Verse 1", "Bridge 1"], ["Verse 1"]],
     "a refrain the doc leaves out" => [["Verse 1", "Refrain 1"], ["Verse 1"]],
     "a chorus the doc leaves out at the end" => [["Verse 1", "Ending Chorus"], ["Verse 1"]],
     "a section split only once" => [["Chorus 1", "Verse 1", "Chorus 1"], ["Chorus 1", "Chorus 2", "Verse 1", "Chorus 1"]],
     "a refrain doubled only once" => [["Refrain 1", "Verse 1", "Refrain 1"], ["Refrain 1", "Refrain 1", "Verse 1", "Refrain 1"]],
     "another order" => [["Verse 1", "Chorus 1"], ["Chorus 1", "Verse 1"]],
     "a missing tag at the end of a long song" => [["Verse 1", "Chorus 1", "Verse 2", "Chorus 1", "Bridge 1", "Tag 1"],
                                                   ["Verse 1", "Chorus 1", "Verse 2", "Chorus 1", "Bridge 1"]]
    }.each { |what, (plan, ours)| refute PlaylistBuild.same_order?(plan, ours), what }
  end

  def test_an_arrangement_in_another_order_is_left_blank_even_when_a_sibling_plays_the_plan
    pres = song({"v1 - Full" => ["Verse 1", "Chorus 1", "Bridge 1"], "v1.1 - TAG" => ["Verse 1", "Chorus 1"]})

    assert_equal({"resolved" => "v1 - Full"}, PlaylistBuild.match_arrangement(pres, "v1", ["Verse 1", "Chorus 1", "Bridge 1"]))
    assert_equal({"resolved" => "v1 - Full"}, PlaylistBuild.match_arrangement(pres, "v1", []))
    assert_equal({"resolved" => nil}, PlaylistBuild.match_arrangement(pres, "v2", ["Verse 1", "Chorus 1"]))
    assert_equal({"resolved" => nil, "differs" => {"arrangement" => "v1 - Full", "plan" => ["verse 1", "chorus 1"],
                                                    "doc" => ["verse 1", "chorus 1", "bridge 1"]}},
                 PlaylistBuild.match_arrangement(pres, "v1", ["Verse 1", "Chorus 1"]))
  end

  def test_a_group_counts_by_its_words_and_not_its_name
    plan = ["Verse 1", "Vamp 1", "Bridge 1"]
    pres = song({"v1 - Full" => ["Verse 1", "Vamp 1", "Bridge 1", "Outro"]})

    assert_equal ["verse 1", "vamp 1", "bridge 1", "outro 1"], PlaylistBuild.match_arrangement(pres, "v1", plan).dig("differs", "doc")
    assert_equal "v1 - Full", PlaylistBuild.match_arrangement(pres, "v1", plan + ["Outro 1"])["resolved"]

    pres = song({"v1 - Full" => ["Visual", "Verse 1", "Spacer", "Bridge 1", "Outro"]}, wordless: %w[Visual Spacer Outro])
    assert_equal "v1 - Full", PlaylistBuild.match_arrangement(pres, "v1", plan)["resolved"]
    assert_nil PlaylistBuild.match_arrangement(pres, "v1", ["Intro 1", "Vamp 1"])["resolved"]
    assert_equal "v1 - Full", PlaylistBuild.match_arrangement(pres, "v1", [" Verse 1", " Bridge 1 "])["resolved"]
  end

  def test_words_the_arrangement_skips_or_starts_late_still_count
    pres = song({"v1 - Full" => ["Verse 1", "Bridge 1"], "v1.1 - Vamp" => ["Verse 1", "Vamp 2", "Bridge 1"]})
    assert_nil PlaylistBuild.match_arrangement(pres, "v1", ["Verse 1", "Vamp 1", "Bridge 1"])["resolved"]
    assert_equal "v1 - Full", PlaylistBuild.match_arrangement(pres, "v1", ["Verse 1", "Outro 1", "Bridge 1"])["resolved"]

    blank = ProStore.blank_cue
    pres["cues"][blank["uuid"]] = blank
    pres["cue_group_placements"].last["children"].unshift(ProStore.cue_node(blank["uuid"]))
    assert_nil PlaylistBuild.match_arrangement(pres, "v1", ["Verse 1"])["resolved"]
    assert_equal ["Verse 1", "Vamp 2", "Bridge 1"], PlaylistBuild.order(pres, "v1.1 - Vamp")
  end

  def test_song_leaves_the_arrangement_blank_when_the_sequence_differs
    @songs["Global Songs/Ask Me Why - Michael Bethany"] = song({"v1 - Full" => ["Verse 1", "Chorus 1", "Chorus 2"]})
    build_store

    out, err, status = playlist("song", "Ask Me Why", "--pco", "v1", "--sequence", "Verse 1,Chorus 1")
    assert status.success?, err
    assert_equal "v1 - Full", JSON.parse(out)["resolved"]

    out, err, status = playlist("song", "Ask Me Why", "--pco", "v1", "--sequence", "Verse 1,Chorus 1,Verse 1")
    assert status.success?, err
    assert_nil JSON.parse(out).fetch("resolved")
    assert_equal "v1 - Full", JSON.parse(out).dig("differs", "arrangement")
  end

  def test_arrangements_of_a_missing_doc_fail
    build_store
    _, err, status = playlist("arrangements", "Global Songs/Nope")

    refute status.success?
    assert_match(/Nope/, err)
  end

  def test_song_finds_the_doc_by_pco_title_and_resolves_the_arrangement
    @arrangements["Global Songs/Heaven Came Down - Hymn"] = [{"uuid" => "B1", "name" => "v1 - Hymn"}]
    @arrangements["Global Songs/Firm Foundation (He Won’t) - Cody Carnes"] = [{"uuid" => "C1", "name" => "v1 - Live"}]
    build_store

    out, err, status = playlist("song", "Ask Me Why", "--pco", "v1 - Overflow (Live)")
    assert status.success?, err
    assert_equal({"title" => "Ask Me Why", "docs" => ["Global Songs/Ask Me Why - Michael Bethany"],
                  "doc" => "Global Songs/Ask Me Why - Michael Bethany",
                  "arrangements" => ["v1 - Original Recording", "v1.1 - No Reprise"],
                  "pco" => "v1 - Overflow (Live)", "resolved" => "v1 - Original Recording"}, JSON.parse(out))

    out, = playlist("song", "Heaven")
    assert_equal ["Global Songs/Heaven - UPCI Music"], JSON.parse(out)["docs"]
    out, = playlist("song", "Firm Foundation (He Wont)")
    assert_equal ["Global Songs/Firm Foundation (He Won’t) - Cody Carnes"], JSON.parse(out)["docs"]
  end

  def test_song_drops_parentheticals_only_when_nothing_matches_exactly
    @arrangements["Global Songs/More Than Able - Elevation Worship"] = [{"uuid" => "D1", "name" => "v1 - Live"}]
    @arrangements["Global Songs/Heaven (Reprise) - UPCI Music"] = [{"uuid" => "D2", "name" => "v1 - Reprise"}]
    build_store

    out, = playlist("song", "More Than Able (Live)")
    assert_equal ["Global Songs/More Than Able - Elevation Worship"], JSON.parse(out)["docs"]
    out, = playlist("song", "Heaven")
    assert_equal ["Global Songs/Heaven - UPCI Music"], JSON.parse(out)["docs"]
  end

  def test_song_lists_every_candidate_and_picks_none_when_it_isnt_one
    @arrangements["Global Songs/Heaven - Live"] = [{"uuid" => "B2", "name" => "v1 - Live"}]
    build_store

    out, err, status = playlist("song", "heaven", "--pco", "v1")
    assert status.success?, err
    assert_equal({"title" => "heaven", "docs" => ["Global Songs/Heaven - Live", "Global Songs/Heaven - UPCI Music"]},
                 JSON.parse(out))

    out, = playlist("song", "Not A Song We Have")
    assert_equal({"title" => "Not A Song We Have", "docs" => []}, JSON.parse(out))
  end

  def test_resolve_takes_the_one_exact_token
    names = ["v1 - Full", "v1.1 - Extended", "v2 - Acoustic", "v3 - Live", "v3 - Short", "Main"]

    assert_equal "v1 - Full", PlaylistBuild.resolve_arrangement("v1", names)
    assert_equal "v1 - Full", PlaylistBuild.resolve_arrangement("V1", names)
    assert_equal "v1.1 - Extended", PlaylistBuild.resolve_arrangement("v1.1", names)
    assert_equal "v2 - Acoustic", PlaylistBuild.resolve_arrangement("v2 (key of G)", names)
    assert_equal "Main", PlaylistBuild.resolve_arrangement("Main", names)
    assert_nil PlaylistBuild.resolve_arrangement("v3", names)
    assert_nil PlaylistBuild.resolve_arrangement("v4", names)
    assert_nil PlaylistBuild.resolve_arrangement("Default", names)
    assert_nil PlaylistBuild.resolve_arrangement(nil, names)
  end
end
