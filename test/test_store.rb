require 'json'
require 'open3'

module TestStore
  PYTHON = File.expand_path("../.venv/bin/python", __dir__)
  BUILD = <<~PY
    import json, sqlite3, sys, uuid
    from loro import ExportMode, LoroDoc, LoroMap, LoroMovableList, LoroTree

    PLAIN = {"color", "document_path", "url"}

    def fill(m, value):
        for k, v in value.items():
            if isinstance(v, dict) and k not in PLAIN:
                fill(m.insert_container(k, LoroMap()), v)
            elif v == [] or k in ("templates", "playlist_items", "libraries", "items"):
                items = m.insert_container(k, LoroMovableList())
                for i, item in enumerate(v):
                    fill(items.insert_container(i, LoroMap()), item)
            else:
                m.insert(k, v)

    def add_nodes(tree, parent, nodes):
        for i, node in enumerate(nodes):
            tid = tree.create_at(i, parent)
            fill(tree.get_meta(tid), node["meta"])
            add_nodes(tree, tid, node["children"])

    db = sqlite3.connect(sys.argv[1])
    db.execute("create table workspace_streams (document_id, scope, kind, core_path, snapshot, version_vector, sha256,"
               " byte_count, updated_at_ms, last_shared_version_vector, last_shared_version_vector_absence_reason,"
               " location_type, availability, core_path_key)")
    for row in json.loads(sys.argv[2]):
        doc = LoroDoc()
        root = doc.get_map("root")
        for k, v in row["value"].items():
            if k in row.get("trees", []):
                tree = root.insert_container(k, LoroTree())
                tree.enable_fractional_index(0)
                add_nodes(tree, None, v)
            else:
                fill(root, {k: v}) if row["kind"].startswith(("Playlist", "Library")) else root.insert(k, v)
        doc.commit()
        snapshot = doc.export(ExportMode.Snapshot())
        vv = doc.oplog_vv.encode()
        db.execute("insert into workspace_streams values (?, 0, ?, ?, ?, ?, ?, ?, 0, ?, null, ?, 0, ?)",
                   (uuid.uuid4().bytes, row["kind"], row.get("path"), snapshot, vv, b"", len(snapshot), vv,
                    int("path" in row), row.get("path", "").lower() or None))
    db.commit()
  PY

  module_function

  CONTAINERS = <<~PY
    import json, sqlite3, sys
    from loro import LoroDoc, LoroMap

    def nested(m, path=""):
        for k in m.keys():
            v = m.get(k)
            if hasattr(v, "container"):
                yield path + k
                if isinstance(v.container, LoroMap):
                    yield from nested(v.container, path + k + "/")

    for (snapshot,) in sqlite3.connect(sys.argv[1]).execute("select snapshot from workspace_streams where kind = ?", (sys.argv[2],)):
        doc = LoroDoc()
        doc.import_(snapshot)
        tree = doc.get_map("root").get(sys.argv[3]).container
        nodes = [tree.get_meta(n) for n in tree.nodes() if not tree.is_node_deleted(n)]
        print(json.dumps([[m.get("name").value if "name" in m.keys() else None, sorted(nested(m))] for m in nodes]))
  PY

  def containers(db, kind, tree)
    out, err, status = Open3.capture3(PYTHON, "-c", CONTAINERS, db, kind, tree)
    raise err unless status.success?
    out.lines.flat_map { |line| JSON.parse(line) }
  end

  def build(db, rows)
    Open3.capture3(PYTHON, "-c", BUILD, db, JSON.generate(rows))
  end
end
