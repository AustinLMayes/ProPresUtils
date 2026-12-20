require 'minitest/autorun'
require 'json'
require 'open3'
require 'time'
require 'tmpdir'

class HistoryTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  DOC = "Service Elements/_SERMON - SUNDAY"
  EDITS = [[nil, "migrated"], ["2026-12-06 08:56", "12/6"], ["2026-12-06 14:45", "12/6 cleanup"], ["2026-12-11 17:40", "12/13"]]
  BUILD_STORE = <<~PY
    import json, sqlite3, sys
    from loro import ExportMode, LoroDoc
    doc = LoroDoc()
    for at, name in json.loads(sys.argv[3]):
        doc = doc.fork()
        if at:
            doc.set_next_commit_timestamp(at)
        doc.get_map("root").insert("name", name)
        doc.commit()
    db = sqlite3.connect(sys.argv[1])
    db.execute("create table workspace_streams (document_id, scope, kind, core_path, snapshot)")
    db.execute("insert into workspace_streams values (x'00', 0, 'Presentation', ?, ?)", (sys.argv[2], doc.export(ExportMode.Snapshot())))
    db.commit()
  PY

  def setup
    @dir = Dir.mktmpdir
    @db = File.join(@dir, "workspace-v1.sqlite3")
    edits = EDITS.map { |at, name| [at && Time.parse(at).to_i, name] }
    _, err, status = Open3.capture3(File.join(ROOT, ".venv/bin/python"), "-c", BUILD_STORE, @db, DOC, JSON.generate(edits))
    assert status.success?, err
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def history(*args)
    out, err, status = Open3.capture3({"PROPRES_DB" => @db}, File.join(ROOT, "bin/history"), *args)
    [out, err, status]
  end

  def name_at(at)
    out, err, status = history(DOC, "--at", at)
    assert status.success?, err
    export = JSON.parse(out)
    assert_equal DOC, export["path"]
    export["value"]["name"]
  end

  def test_lists_edit_days
    out, err, status = history(DOC)
    assert status.success?, err
    assert_equal ["unstamped  1 ops", "2026-12-06 Sun 08:56-14:45  2 ops", "2026-12-11 Fri 17:40  1 ops"], out.lines(chomp: true)
  end

  def test_at_time_keeps_earlier_edits_only
    assert_equal "12/6", name_at("2026-12-06 12:00")
  end

  def test_at_includes_edit_at_that_minute
    assert_equal "12/6", name_at("2026-12-06 08:56")
  end

  def test_at_date_means_end_of_day
    assert_equal "12/6 cleanup", name_at("2026-12-06")
  end

  def test_unstamped_history_comes_before_everything
    assert_equal "migrated", name_at("2026-12-01")
  end

  def test_after_last_edit_is_current
    assert_equal "12/13", name_at("2026-12-20 12:00")
  end

  def test_unknown_doc
    _, err, status = history("Service Elements/_SERMON - WED", "--at", "2026-12-06")
    refute status.success?
    assert_includes err, "no Presentation at Service Elements/_SERMON - WED"
  end
end
