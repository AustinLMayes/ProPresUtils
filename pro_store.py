#!/usr/bin/env python3
"""Read and write ProPresenter 22 documents in the workspace DocumentStore.

Every document is a Loro snapshot in workspace-v1.sqlite3. `read` prints each
document's deep value as a JSON line; `write` takes the desired deep value on
stdin and applies only the difference as new Loro ops, so history moves forward
and the app merges it like any other edit.
"""
import argparse
import base64
import hashlib
import json
import os
import re
import sqlite3
import subprocess
import sys
import time
import urllib.parse
import uuid
from collections import defaultdict

from loro import ID, ExportMode, LoroDoc, LoroMap, LoroMovableList, LoroTree, VersionVector

WORKSPACES = os.path.expanduser("~/Library/Application Support/RenewedVision/ProPresenter/Workspaces")
UUID_KEY = re.compile(r"^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$", re.I)
CONTAINERS = {"Map": LoroMap, "MovableList": LoroMovableList, "Tree": LoroTree}
WRITER = "pro_store"
TEMPLATE_ITEM = "root/templates/[]/playlist_items/[]"
LIBRARY_ITEM = "root/playlists/<node>/meta/Kind/item"
LIBRARY_NODE = "root/playlists/<node>/meta"
LIVE_VIDEO_NODE = "root/live_video_playlist_nodes/<node>/meta"
LIBRARIES = "root/rootLibrary/ChildType/libraryChildren/libraries"
NEVER_SHARED = 2
BLANK_PRESENTATION = {
    "name": "", "notes": "", "content_destination": 0, "value_array_migration_version": "1",
    "SlideShow": {"__tag": None}, "selected_arrangement": None, "arrangements": [], "cues": {}, "cue_group_placements": [],
    "timeline": {"duration": 300.0, "cues_v2": [], "loop": False, "timecode_enable": False, "timecode_offset": 0.0},
    "ccli": {"artwork": None, "copyright_year": 0, "publisher": None, "song_number": 0, "artist_credits": None,
             "author": None, "display": False, "song_title": None, "album": None},
    "chord_chart": {"Storage": None, "platform": 1, "RelativeFilePath": None},
}


def db_path():
    if os.environ.get("PROPRES_DB"):
        return os.environ["PROPRES_DB"]
    reg = sqlite3.connect(f"file:{urllib.parse.quote(WORKSPACES)}/registry-v1.sqlite3?mode=ro", uri=True)
    (root,) = reg.execute(
        "select w.root_path from workspaces w join meta m on m.key = 'active_local_uuid' and m.value = w.local_uuid"
    ).fetchone()
    return os.path.join(root, "DocumentStore", "workspace-v1.sqlite3")


def ensure_writable(db):
    if not os.environ.get("PROPRES_DB") and \
            subprocess.run(["pgrep", "-f", "ProPresenter.app/Contents/MacOS/"], capture_output=True).returncode == 0:
        sys.exit("ProPresenter is running, quit it first")
    unsynced = [f"{kind} {path or ''}".rstrip() for kind, path, ours in pending(db) if not ours]
    if unsynced:
        sys.exit("not synced yet, open ProPresenter and let it finish: " + ", ".join(unsynced))


def pending(db):
    for kind, path, snapshot, shared in db.execute(
        "select kind, core_path, snapshot, last_shared_version_vector from workspace_streams"
        " where version_vector != last_shared_version_vector"
        " or (last_shared_version_vector is null and scope = 0 and snapshot is not null)"
    ):
        shared = VersionVector.decode(shared) if shared else VersionVector()
        doc = load(snapshot)
        unshared = [c for c in changes(doc) if not shared.includes_id(ID(c.id.peer, c.id.counter + c.len - 1))]
        if unshared:
            yield kind, path, all(c.message == WRITER for c in unshared)


def to_json(v):
    if isinstance(v, bytes):
        return {"$bytes": base64.b64encode(v).decode()}
    if isinstance(v, dict):
        return {k: to_json(x) for k, x in v.items()}
    if isinstance(v, list):
        return [to_json(x) for x in v]
    return v


def from_json(v):
    if isinstance(v, dict):
        if v.keys() == {"$bytes"}:
            return base64.b64decode(v["$bytes"])
        return {k: from_json(x) for k, x in v.items()}
    if isinstance(v, list):
        return [from_json(x) for x in v]
    return v


def load(snapshot):
    doc = LoroDoc()
    doc.set_record_timestamp(True)
    doc.import_(snapshot)
    return doc


def rows(db, kind, prefix=None):
    sql = "select document_id, core_path, snapshot from workspace_streams where kind = ? and scope = 0"
    args = [kind]
    if prefix:
        sql += " and (core_path = ? or core_path like ? escape '\\')"
        args += [prefix, prefix.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "/%"]
    return db.execute(sql + " order by core_path", args)


def document(db, kind, path):
    row = db.execute(
        "select document_id, snapshot from workspace_streams where kind = ? and scope = 0 and core_path is ?",
        (kind, path),
    ).fetchone()
    if row is None:
        sys.exit(f"no {kind} at {path}")
    return row


def changes(doc):
    for peer, (_, end) in doc.oplog_vv.to_spans().inner().items():
        counter = 0
        while counter < end:
            change = doc.get_change(ID(peer, counter))
            yield change
            counter += change.len


def version_at(doc, at):
    vv, stopped = VersionVector(), set()
    for change in changes(doc):
        peer = change.id.peer
        if peer in stopped or change.timestamp > at:
            stopped.add(peer)
            continue
        vv.set_end(ID(peer, change.id.counter + change.len))
    return vv


def save(db, document_id, doc):
    snapshot = doc.export(ExportMode.Snapshot())
    db.execute(
        "update workspace_streams set snapshot = ?, version_vector = ?, sha256 = ?, byte_count = ?, updated_at_ms = ?"
        " where document_id = ? and scope = 0",
        (snapshot, doc.oplog_vv.encode(), hashlib.sha256(snapshot).digest(), len(snapshot),
         int(time.time() * 1000), document_id),
    )


class Schema:
    """Container type and value type per path pattern, learned from every document of a kind."""

    def __init__(self, db, kind):
        self.db, self.kind, self.types = db, kind, None

    def at(self, path):
        if self.types is None:
            self.types = defaultdict(set)
            for (snapshot,) in self.db.execute("select snapshot from workspace_streams where kind = ?", (self.kind,)):
                self._walk(load(snapshot).get_map("root"), "root")
            if self.kind == "PlaylistLibrary":
                self._borrow(self.types, LIVE_VIDEO_NODE, LIBRARY_NODE)
                templates = Schema(self.db, "PlaylistTemplates")
                templates.at("root")
                self._borrow(templates.types, TEMPLATE_ITEM, LIBRARY_ITEM)
        return self.types.get(path, set())

    def _borrow(self, types, prefix, onto):
        for known, kinds in list(types.items()):
            if known.startswith(prefix):
                self.types[onto + known.removeprefix(prefix)] |= kinds

    def container(self, path):
        return next((t for t in self.at(path) if t in CONTAINERS), None)

    def _walk(self, v, path):
        if hasattr(v, "container"):
            v = v.container
        elif hasattr(v, "value"):
            v = v.value
        self.types[path].add(type(v).__name__.removeprefix("Loro"))
        if isinstance(v, LoroMap):
            for k in v.keys():
                self._walk(v.get(k), f"{path}/{key_pattern(k)}")
        elif isinstance(v, LoroMovableList):
            for i in range(len(v)):
                self._walk(v.get(i), path + "/[]")
        elif isinstance(v, LoroTree):
            for node in v.nodes():
                if not v.is_node_deleted(node):
                    self._walk(v.get_meta(node), path + "/<node>/meta")
        elif isinstance(v, dict):
            for k, x in v.items():
                self._walk(x, f"{path}/{key_pattern(k)}")


def key_pattern(k):
    return "{uuid}" if UUID_KEY.match(k) else k


class Patcher:
    def __init__(self, schema):
        self.schema = schema

    def cast(self, v, path):
        if isinstance(v, int) and not isinstance(v, bool) and "float" in self.schema.at(path):
            return float(v)
        if isinstance(v, dict):
            return {k: self.cast(x, f"{path}/{key_pattern(k)}") for k, x in v.items()}
        return v

    def new_container(self, want, path):
        kind = self.schema.container(path) if want is not None else None
        if kind is None and isinstance(want, (dict, list)) and not self.schema.at(path):
            raise ValueError(f"no schema for {path}, can't tell if it's a container")
        return CONTAINERS[kind]() if kind else None

    def apply(self, c, want, path):
        if isinstance(c, LoroMap):
            self.map(c, want, path)
        elif isinstance(c, LoroMovableList):
            self.list(c, want, path)
        else:
            self.tree(c, want, path)

    def map(self, m, want, path):
        for k in m.keys():
            if k not in want:
                m.delete(k)
        for k, w in want.items():
            sub = f"{path}/{key_pattern(k)}"
            cur = m.get(k) if k in m.keys() else None
            if cur is not None and hasattr(cur, "container") and w is not None:
                self.apply(cur.container, w, sub)
                continue
            fresh = self.new_container(w, sub)
            if fresh is not None:
                self.apply(m.insert_container(k, fresh), w, sub)
            elif cur is None or hasattr(cur, "container") or cur.value != w:
                m.insert(k, self.cast(w, sub))

    def item(self, lst, i, w, path):
        cur = lst.get(i)
        if hasattr(cur, "container") and w is not None:
            self.apply(cur.container, w, path)
            return
        fresh = self.new_container(w, path)
        if fresh is not None:
            self.apply(lst.set_container(i, fresh), w, path)
        elif hasattr(cur, "container") or cur.value != w:
            lst.set(i, self.cast(w, path))

    def insert(self, lst, i, w, path):
        fresh = self.new_container(w, path)
        if fresh is not None:
            self.apply(lst.insert_container(i, fresh), w, path)
        else:
            lst.insert(i, self.cast(w, path))

    def list(self, lst, want, path):
        path += "/[]"
        keys = [self.uuid_of(lst.get(i)) for i in range(len(lst.get_value()))]
        wanted = [w.get("uuid") if isinstance(w, dict) else None for w in want]
        if keys and wanted and all(keys) and all(wanted):
            for i in reversed(range(len(keys))):
                if keys[i] not in wanted:
                    lst.delete(i, 1)
                    del keys[i]
            for i, (uuid, w) in enumerate(zip(wanted, want)):
                if uuid not in keys:
                    self.insert(lst, i, w, path)
                    keys.insert(i, uuid)
                    continue
                j = keys.index(uuid)
                if j != i:
                    lst.mov(j, i)
                    keys.insert(i, keys.pop(j))
                self.item(lst, i, w, path)
            return
        for i, w in enumerate(want[: len(keys)]):
            self.item(lst, i, w, path)
        if len(keys) > len(want):
            lst.delete(len(want), len(keys) - len(want))
        for i, w in enumerate(want[len(keys):], len(keys)):
            self.insert(lst, i, w, path)

    @staticmethod
    def uuid_of(v):
        if hasattr(v, "container") and isinstance(v.container, LoroMap) and "uuid" in v.container.keys():
            return v.container.get("uuid").value
        return None

    def tree(self, t, want, path):
        t.enable_fractional_index(0)
        key = lambda tid: f"{tid.counter}@{tid.peer}"
        ids = {key(n): n for n in t.nodes() if not t.is_node_deleted(n)}
        kept = set()

        def place(parent, nodes):
            for i, node in enumerate(nodes):
                tid = ids.get(node.get("id"))
                if tid is None or key(tid) in kept:
                    tid = t.create_at(i, parent)
                else:
                    siblings = [key(s) for s in t.children(parent) or []]
                    if key(tid) not in siblings or siblings.index(key(tid)) != i:
                        t.mov_to(tid, i, parent)
                kept.add(key(tid))
                self.map(t.get_meta(tid), node.get("meta", {}), path + "/<node>/meta")
                place(tid, node.get("children", []))

        place(None, want)
        for key, tid in ids.items():
            if key not in kept:
                t.delete(tid)


def cmd_read(db, args):
    for _, path, snapshot in rows(db, args.kind, args.prefix):
        print(json.dumps({"path": path, "value": to_json(load(snapshot).get_deep_value()["root"])}))


def cmd_write(db, args):
    ensure_writable(db)
    patcher = Patcher(Schema(db, args.kind))
    with db:
        for line in sys.stdin:
            if not line.strip():
                continue
            req = json.loads(line)
            row = document(db, args.kind, req["path"])
            doc = load(row[1])
            before = doc.oplog_vv
            patcher.map(doc.get_map("root"), from_json(req["value"]), "root")
            doc.commit_with(commit_msg=WRITER)
            changed = doc.oplog_vv != before
            if changed:
                save(db, row[0], doc)
            print(json.dumps({"path": req["path"], "changed": changed}))


def cmd_create(db, args):
    ensure_writable(db)
    library_id, snapshot = document(db, "LibraryData", None)
    libraries = load(snapshot)
    library_patcher, patcher = Patcher(Schema(db, "LibraryData")), Patcher(Schema(db, "Presentation"))
    with db:
        for path in args.paths:
            if db.execute("select 1 from workspace_streams where kind = 'Presentation' and core_path_key = ?",
                          (path.lower(),)).fetchone():
                sys.exit(f"{path} already exists")
            items, at = library_items(libraries, path.rpartition("/")[0]), 0
            entries = [i["url"]["RelativeFilePath"]["local"]["path"].lower() for i in items.get_deep_value()]
            file = f"Libraries/{path}.pro"
            while at < len(entries) and entries[at] < file.lower():
                at += 1
            url = {"platform": 1, "Storage": None, "RelativeFilePath": {"__tag": "local", "local": {"root": 10, "path": file}}}
            library_patcher.insert(items, at, {"url": url}, f"{LIBRARIES}/[]/ChildType/libraryItems/items/[]")

            document_id = uuid.uuid4()
            doc = LoroDoc()
            doc.set_record_timestamp(True)
            patcher.map(doc.get_map("root"), {**BLANK_PRESENTATION, "uuid": str(document_id).upper()}, "root")
            doc.commit_with(commit_msg=WRITER)
            db.execute(
                "insert into workspace_streams (document_id, scope, location_type, kind, core_path, core_path_key, availability,"
                " snapshot, version_vector, sha256, byte_count, updated_at_ms, last_shared_version_vector_absence_reason)"
                " values (?, 0, 1, 'Presentation', ?, ?, 0, x'', x'', zeroblob(32), 0, 0, ?)",
                (document_id.bytes, path, path.lower(), NEVER_SHARED))
            save(db, document_id.bytes, doc)
            print(json.dumps({"path": path, "uuid": str(document_id).upper()}))
        libraries.commit_with(commit_msg=WRITER)
        save(db, library_id, libraries)


def cmd_delete(db, args):
    ensure_writable(db)
    library_id, snapshot = document(db, "LibraryData", None)
    libraries = load(snapshot)
    ids = []
    for path in args.paths:
        ids.append(document(db, "Presentation", path)[0])
        items = library_items(libraries, path.rpartition("/")[0])
        entries = [i["url"]["RelativeFilePath"]["local"]["path"] for i in items.get_deep_value()]
        items.delete(entries.index(f"Libraries/{path}.pro"), 1)
    libraries.commit_with(commit_msg=WRITER)
    with db:
        db.executemany("delete from workspace_streams where document_id = ? and scope = 0", [(i,) for i in ids])
        save(db, library_id, libraries)
    print(json.dumps({"deleted": args.paths}))


def library_items(doc, name):
    libraries = doc.get_by_str_path(LIBRARIES).container
    for i in range(len(libraries)):
        library = libraries.get(i).container
        if library.get_deep_value()["url"]["RelativeFilePath"]["local"]["path"] == f"Libraries/{name}":
            return library.get("ChildType").container.get("libraryItems").container.get("items").container
    sys.exit(f"no library {name!r}")


def cmd_history(db, args):
    doc = load(document(db, args.kind, args.path)[1])
    if args.at is None:
        for change in sorted(changes(doc), key=lambda c: c.lamport):
            print(json.dumps({"timestamp": change.timestamp, "peer": change.id.peer, "counter": change.id.counter,
                              "ops": change.len}))
        return
    vv = version_at(doc, args.at)
    if vv == VersionVector():
        sys.exit(f"{args.path} has no edits before {args.at}")
    doc.checkout(doc.vv_to_frontiers(vv))
    if doc.state_vv != vv:
        sys.exit(f"{args.path}: edits before {args.at} depend on later ones")
    print(json.dumps({"path": args.path, "value": to_json(doc.get_deep_value()["root"])}))


def cmd_sync(db, args):
    (updated_at_ms,) = db.execute("select coalesce(max(updated_at_ms), 0) from workspace_streams").fetchone()
    rows = [{"kind": kind, "path": path, "ours": ours} for kind, path, ours in pending(db)]
    print(json.dumps({"updated_at_ms": updated_at_ms, "pending": rows}))


def cmd_ids(db, args):
    for document_id, path in db.execute(
            "select document_id, core_path from workspace_streams where kind = ? and scope = 0 and core_path is not null"
            " order by core_path", (args.kind,)):
        print(json.dumps({"uuid": str(uuid.UUID(bytes=document_id)).upper(), "path": path}))


def cmd_backup(db, args):
    for _, path, snapshot in rows(db, args.kind, args.prefix):
        out = os.path.join(args.dir, (path or args.kind) + ".loro")
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with open(out, "wb") as f:
            f.write(snapshot)
        print(out)


def backed_up_row(db, kind, backup, file):
    uuid = backup.get_deep_value()["root"].get("uuid")
    if uuid is None:
        return document(db, kind, None)
    document_id = bytes.fromhex(uuid.replace("-", ""))
    row = db.execute("select snapshot from workspace_streams where document_id = ? and scope = 0", (document_id,)).fetchone()
    if row is None:
        sys.exit(f"{file}: document {uuid} no longer exists in the workspace")
    return document_id, row[0]


def cmd_restore(db, args):
    ensure_writable(db)
    patcher = Patcher(Schema(db, args.kind))
    with db:
        for file in args.files:
            with open(file, "rb") as f:
                backup = load(f.read())
            document_id, snapshot = backed_up_row(db, args.kind, backup, file)
            doc = load(snapshot)
            if doc.frontiers_to_vv(backup.oplog_frontiers) is not None:
                doc.revert_to(backup.oplog_frontiers)
            else:
                patcher.map(doc.get_map("root"), backup.get_deep_value()["root"], "root")
            doc.commit_with(commit_msg=WRITER)
            save(db, document_id, doc)
            print(f"restored {file}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kind", default="Presentation")
    sub = parser.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("read", help="print each document as a JSON line")
    p.add_argument("prefix", nargs="?", help="library, e.g. 'Global Songs', or one document path")
    sub.add_parser("write", help="apply JSON lines {path, value} from stdin")
    p = sub.add_parser("create", help="add empty presentations to their library")
    p.add_argument("paths", nargs="+", help="LIBRARY/NAME")
    p = sub.add_parser("delete", help="remove presentations from their library")
    p.add_argument("paths", nargs="+", help="LIBRARY/NAME")
    p = sub.add_parser("history", help="list a document's edits, or print it as it was at a unix time")
    p.add_argument("path")
    p.add_argument("--at", type=int)
    sub.add_parser("sync", help="print rows with edits not shared yet, and when the store last changed")
    sub.add_parser("ids", help="print each document's uuid and path as a JSON line")
    p = sub.add_parser("backup", help="save raw snapshots to DIR/<path>.loro, or DIR/<kind>.loro for a kind with one row")
    p.add_argument("prefix", nargs="?")
    p.add_argument("dir")
    p = sub.add_parser("restore", help="bring documents back to the state in .loro backups")
    p.add_argument("files", nargs="+")
    sub.add_parser("root", help="print the workspace folder the store belongs to")
    args = parser.parse_args()
    if args.cmd == "root":
        print(os.path.dirname(os.path.dirname(db_path())))
        return
    db = sqlite3.connect(db_path(), timeout=10)
    {"read": cmd_read, "write": cmd_write, "create": cmd_create, "delete": cmd_delete, "history": cmd_history, "sync": cmd_sync, "ids": cmd_ids, "backup": cmd_backup,
     "restore": cmd_restore}[args.cmd](db, args)


if __name__ == "__main__":
    main()
