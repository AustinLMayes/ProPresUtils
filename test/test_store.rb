require 'json'
require 'open3'

module TestStore
  PYTHON = File.expand_path("../.venv/bin/python", __dir__)
  BUILD = <<~PY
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

  module_function

  def build(db, rows)
    Open3.capture3(PYTHON, "-c", BUILD, db, JSON.generate(rows))
  end
end
