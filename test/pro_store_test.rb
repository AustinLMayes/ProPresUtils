require 'minitest/autorun'
require 'json'
require 'open3'
require 'tmpdir'

class ProStoreTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  BUILD_STORE = <<~PY
    import json, sqlite3, sys, uuid
    from loro import ExportMode, LoroDoc
    db = sqlite3.connect(sys.argv[1])
    db.execute("create table workspace_streams (document_id, scope, kind, core_path, snapshot, version_vector, sha256,"
               " byte_count, updated_at_ms, last_shared_version_vector, last_shared_version_vector_absence_reason)")
    for row in json.loads(sys.argv[2]):
        doc = LoroDoc()
        root = doc.get_map("root")
        for k, v in row["value"].items():
            root.insert(k, v)
        doc.commit()
        shared = doc.oplog_vv.encode()
        if row.get("pending"):
            root.insert("name", row["pending"])
            doc.commit()
        local = row["scope"] == 1
        snapshot = doc.export(ExportMode.Snapshot())
        db.execute("insert into workspace_streams values (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)",
                   (uuid.uuid4().bytes, row["scope"], row["kind"], row.get("path"), snapshot, doc.oplog_vv.encode(),
                    b"", len(snapshot), None if local else shared, 2 if local else None))
    db.commit()
  PY

  def build(pending: nil)
    rows = [
      {kind: "PlaylistTemplates", scope: 0, value: {templates: "01 Sunday Standard"}},
      {kind: "PlaylistTemplates", scope: 1, value: {templates: "device only"}, pending: "unshared"},
      {kind: "Presentation", scope: 0, path: "Songs/A", value: {name: "A"}, pending: pending}
    ]
    _, err, status = Open3.capture3(python, "-c", BUILD_STORE, @db, JSON.generate(rows))
    assert status.success?, err
  end

  def setup
    @dir = Dir.mktmpdir
    @db = File.join(@dir, "workspace-v1.sqlite3")
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def python
    File.join(ROOT, ".venv/bin/python")
  end

  def pro_store(*args, stdin: "")
    Open3.capture3({"PROPRES_DB" => @db}, python, File.join(ROOT, "pro_store.py"), *args, stdin_data: stdin)
  end

  def write_templates(value)
    pro_store("--kind", "PlaylistTemplates", "write", stdin: JSON.generate({path: nil, value: {templates: value}}))
  end

  def templates
    out, err, status = pro_store("--kind", "PlaylistTemplates", "read")
    assert status.success?, err
    docs = out.lines.map { |line| JSON.parse(line) }
    assert_equal [nil], docs.map { |doc| doc["path"] }
    docs.first["value"]["templates"]
  end

  def test_writes_row_without_core_path
    build
    out, err, status = write_templates("02 Wednesday Standard")
    assert status.success?, err
    assert_equal({"path" => nil, "changed" => true}, JSON.parse(out))
    assert_equal "02 Wednesday Standard", templates
  end

  def test_backs_up_and_restores_row_without_core_path
    build
    out, err, status = pro_store("--kind", "PlaylistTemplates", "backup", @dir)
    assert status.success?, err
    backup = File.join(@dir, "PlaylistTemplates.loro")
    assert_equal [backup], out.lines(chomp: true)
    assert status.success?, write_templates("changed")[1]

    _, err, status = pro_store("--kind", "PlaylistTemplates", "restore", backup)
    assert status.success?, err
    assert_equal "01 Sunday Standard", templates
    assert write_templates("after restore")[2].success?
  end

  def test_refuses_write_while_app_edits_are_unsynced
    build(pending: "edited in the app")
    _, err, status = write_templates("02 Wednesday Standard")
    refute status.success?
    assert_includes err, "Presentation Songs/A"
    assert_equal "01 Sunday Standard", templates
  end

  def sync
    out, err, status = pro_store("sync")
    assert status.success?, err
    JSON.parse(out)
  end

  def test_sync_lists_unshared_rows_and_who_wrote_them
    build(pending: "edited in the app")
    assert_equal [{"kind" => "Presentation", "path" => "Songs/A", "ours" => false}], sync["pending"]
  end

  def test_sync_is_clear_until_a_write_then_marks_it_ours
    build
    assert_equal({"updated_at_ms" => 0, "pending" => []}, sync)
    assert write_templates("first")[2].success?
    state = sync
    assert_equal [{"kind" => "PlaylistTemplates", "path" => nil, "ours" => true}], state["pending"]
    assert_operator state["updated_at_ms"], :>, 0
  end

  def test_a_write_carries_the_time_it_was_made
    build
    before = Time.now.to_i
    _, err, status = pro_store("--kind", "Presentation", "write", stdin: JSON.generate({path: "Songs/A", value: {name: "B"}}))
    assert status.success?, err
    out, err, status = pro_store("history", "Songs/A")
    assert status.success?, err
    assert_operator JSON.parse(out.lines.last)["timestamp"], :>=, before
  end

  def test_own_unsynced_writes_dont_block_the_next
    build
    assert write_templates("first")[2].success?
    _, err, status = write_templates("second")
    assert status.success?, err
    assert_equal "second", templates
  end
end
