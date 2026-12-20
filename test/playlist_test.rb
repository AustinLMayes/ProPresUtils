require 'minitest/autorun'
require 'json'
require 'open3'
require 'tmpdir'
require_relative '../playlist_build'

class PlaylistTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  FIXTURES = File.join(ROOT, "test/fixtures")
  MAIN = "0E7C0D0B-4F43-4D2A-9C8E-3A6F0F6B8D11"
  BUILD_STORE = <<~PY
    import json, sqlite3, sys, uuid
    from loro import ExportMode, LoroDoc, LoroTree

    def add_nodes(tree, parent, nodes):
        for i, node in enumerate(nodes):
            tid = tree.create_at(i, parent)
            meta = tree.get_meta(tid)
            for k, v in node["meta"].items():
                meta.insert(k, v)
            add_nodes(tree, tid, node["children"])

    db = sqlite3.connect(sys.argv[1])
    db.execute("create table workspace_streams (document_id, scope, kind, core_path, snapshot, version_vector, sha256,"
               " byte_count, updated_at_ms, last_shared_version_vector, last_shared_version_vector_absence_reason)")
    for row in json.loads(sys.argv[2]):
        doc = LoroDoc()
        root = doc.get_map("root")
        for k, v in row["value"].items():
            if k in row.get("trees", []):
                tree = root.insert_container(k, LoroTree())
                tree.enable_fractional_index(0)
                add_nodes(tree, None, v)
            else:
                root.insert(k, v)
        doc.commit()
        snapshot = doc.export(ExportMode.Snapshot())
        vv = doc.oplog_vv.encode()
        db.execute("insert into workspace_streams values (?, 0, ?, ?, ?, ?, ?, ?, 0, ?, null)",
                   (uuid.uuid4().bytes, row["kind"], row.get("path"), snapshot, vv, b"", len(snapshot), vv))
    db.commit()
  PY

  def setup
    @dir = Dir.mktmpdir
    @db = File.join(@dir, "workspace-v1.sqlite3")
    @spec = JSON.parse(File.read(File.join(FIXTURES, "2026-12-20/build-spec.json")))
    @arrangements = JSON.parse(File.read(File.join(FIXTURES, "2026-12-20/arrangements.json")))
    @arrangements["Service Elements/_SERMON - SUNDAY"] << {"uuid" => MAIN, "name" => "Main"}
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

  def build_store(templates: self.templates)
    rows = [
      {kind: "PlaylistTemplates", value: templates},
      {kind: "PlaylistLibrary", value: JSON.parse(File.read(File.join(FIXTURES, "2026-12-20/PlaylistLibrary.json"))),
       trees: %w[playlists live_video_playlist_nodes]}
    ] + @arrangements.map { |path, arrs| {kind: "Presentation", path: path, value: {name: File.basename(path), arrangements: arrs}} }
    _, err, status = Open3.capture3(python, "-c", BUILD_STORE, @db, JSON.generate(rows))
    assert status.success?, err
  end

  def playlist(*args)
    Open3.capture3({"PROPRES_DB" => @db}, File.join(ROOT, "bin/playlist"), *args)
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

  def test_arrangements_of_a_missing_doc_fail
    build_store
    _, err, status = playlist("arrangements", "Global Songs/Nope")

    refute status.success?
    assert_match(/Nope/, err)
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
