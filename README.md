# ProPresUtils
Various Ruby scripts to assist with ProPresenter documents.

Depends on [RubyCommon](https://github.com/AustinLMayes/RubyCommon)

## Setup
ProPresenter 22+ keeps every document as a [Loro](https://loro.dev) snapshot in
`~/Library/Application Support/RenewedVision/ProPresenter/Workspaces/<uuid>/DocumentStore/workspace-v1.sqlite3`.
The scripts reach it through `pro_store.py`, which needs a venv on Python ≤ 3.14 (no `loro` wheels for 3.15 yet):

```
python3.13 -m venv .venv && .venv/bin/pip install -r requirements.txt
```

Keep `loro` pinned to the version ProPresenter bundles (`loro-ffi` in `ProCore.framework`).
Quit ProPresenter before running anything that writes. Writes also refuse while any shared row holds app edits it
hasn't synced up yet (`version_vector` ≠ `last_shared_version_vector`); `pro_store`'s own unsynced writes don't count.

## Scripts
`LIBRARY` is optional everywhere, e.g. `"Global Songs"`; without it every library is processed.

- `arrangement_extractor.rb OUT_DIR [LIBRARY]` - Extract song arrangements from documents and save them to text files
- `arrangement_importer.rb IN_DIR [LIBRARY]` - Import song arrangements from text files back into documents - useful for re-importing documents from text without losing arrangement data
- `bin/import-songs TEXT_DIR ARRANGEMENT_DIR LIBRARY` - Make a document for each exported text file `LIBRARY` doesn't have,
  with its arrangements. Existing documents are left alone; exit 1 if a file doesn't start with a section name
- `bin/compare-songs OLD_DIR NEW_DIR OUT.html` - A page of the exported files that differ, old beside new
- `bin/check-songs [--fix] LIBRARY[/NAME]` - List songs that look unfinished: no lyrics, unnamed sections, section names typed as
  lyrics, hidden or look-alike characters, `TAG:` arrangements that don't play that section, two songs with the same lyrics.
  `--fix` retypes look-alike letters and removes hidden characters
- `presentation_cleaner.rb [LIBRARY]` - Standardize PropPresenter presentations by:
    - Setting the corrent name/author information in CCLI metadata based on document name
    - Applying cut transitions to non-empty slides
    - Removing all transitions from empty slides
    - Adding "Visual" and "Spacer" slides and placing them appropriately
    - Clearing the selected arrangement
- `text_extractor.rb OUT_DIR [LIBRARY]` - Extract all text content from a document and save it to a text file that can be directly re-imported and result in the same base document
- `playlist.rb` / `playlist_extractor.rb` - Still read the pre-22 `Playlists/Library` file
- `bin/outline SPEC.json | EXPORT.json | --doc LIBRARY/NAME` - Validate a build spec (`schema/build-spec.json`) and print it as the dry-run outline, or print an existing doc the same way

- `bin/history LIBRARY/NAME [--at TIME]` - List a doc's edits by day, or print it as it was at `TIME` (a bare date means the end of that day) in the export format `bin/outline` reads. History starts at the 22 migration (2026-12-05)

- `bin/propres status | close | open | cycle COMMAND...` - Drive the app for unattended writers. `status` prints whether it's
  running and which rows still hold edits not shared yet. `close` waits for every row to sync, quits, answers only the
  "Are you sure you want to quit ProPresenter?" prompt in whatever window it shows up in and waits for the app to exit;
  any other dialog exits 2 with its text. An app that's still up after the wait gets SIGTERM, then SIGKILL, but only
  while nothing is pending; otherwise it exits 1 naming the unsynced rows and what's on screen. `open` launches it, waits until nothing is pending and the store has stopped changing, then hides it (an app
  that was already open is left alone). `cycle` opens to sync
  down, closes, runs `COMMAND`, reopens until the write has synced up, then closes again. It stays open only when it
  was already the frontmost app on an unlocked screen when `cycle` started, or when the write never synced. Needs
  Accessibility access for System Events

- `bin/notes-text FILE` - Sermon notes as plain text. `.docx` through `textutil`, `.pdf` through PDFKit, `.pages` by
  exporting through Pages

- `bin/scripture REFERENCE [--translation T] [--quote TEXT]` - Verse text as JSON, one entry per verse. Tries the
  installed `.rvbible`s, then bible-api.com (public domain only: KJV ASV WEB BBE YLT DARBY), then `--quote` as the notes'
  own text. With `--quote` it says whether the quote is the `full` verse, a `partial` of it, or `none`.
  `--match TEXT` scores every translation it can reach against the wording instead. `PROPRES_BIBLES` overrides the
  folder it looks in

- `bin/asset import [--workspace DIR] FILE...` - Copy files into the workspace's `Media/Assets`, reusing an asset with
  the same content and naming a clash `-1`, `-2` like the app. Prints each one's `Media/Assets` path, mean brightness and
  the styling it calls for (`S - BLACK` on a bright background, `S - White` otherwise). `bin/asset brightness FILE...`
  prints the last two without importing

- `bin/presentation new (--date YYYY-MM-DD | --keep) LIBRARY/NAME...` - Add empty docs to a library, for `write` to fill.
  Refuses a taken name. `--date` is the service a one-off is for: its ID goes in `~/.local/state/propresutils/one-offs.json`
  (`PROPRES_ONE_OFFS` overrides). `--keep` is for a doc that stays.
- `bin/presentation past --before YYYY-MM-DD` - The recorded one-offs and `bin/theme` pairs of services before that day,
  by ID with their current path, marking any a playlist still uses. Reads only.
- `bin/presentation clear UUID...` - Delete recorded one-offs by ID and drop them from the ledger. Refuses an ID that isn't
  recorded, and deletes nothing if a playlist still uses one. A renamed doc has a new ID, so it's never matched.
- `bin/presentation rename RENAMES.json` - Rename or move docs from a `{"LIBRARY/OLD": "LIBRARY/NEW"}` file, and repoint the
  playlists that use them. The new doc starts a fresh edit history.
- `bin/presentation delete LIBRARY/NAME...` - Remove docs from their library. All or none when one doesn't exist.
- `bin/presentation macro [--remove] [--slide N] MACRO LIBRARY/NAME...` - Put a macro on each doc's first slide, replacing
  one from the same collection (`LOOKS`), or take it off. `--slide N` uses slide N instead, counted from 1 in group order;
  a doc without that many slides is refused.
- `bin/presentation stage [--remove] [--slide N] LAYOUT LIBRARY/NAME...` - Set the confidence screen's stage layout from
  each doc's first slide (or slide N), or stop setting it.
- `bin/presentation background FROM-DOC LIBRARY/NAME...` - Copy the art on `FROM-DOC`'s first slide onto each doc's first
  slide, replacing any art there.
- `bin/cleanup CLEANUP.json` - After an event: take `macros` and `backgrounds` off the listed docs and delete the `delete` docs, keeping one
  that a playlist other than `playlist` uses. Lists live in `cleanups/`. Run it inside `bin/propres cycle`.
- `bin/presentation write SPEC.json` - Rebuild each of the spec's docs (they must already exist) from its groups and
  arrangements. An arrangement that only repeats the groups in order is refused: use `"arrangements": []`. Scripture slides are copies of their theme slide with the verse in `Scripture` and `Reference`, image
  files are imported into `Media/Assets` and `media-ref`s must already be there. An image with `"background": true`
  goes on the background layer, so it clears a verse in looks that hide slide content. Run it before `bin/playlist`, which
  pins the arrangements it makes. Each doc gets a stamp (plan, input hash, outline hash) in
  `~/.local/state/propresutils/stamps.json` (`PROPRES_STAMPS` overrides): rebuilding for the same plan after the doc
  was edited exits 3 instead of overwriting it, a new plan overwrites last week's

- `bin/presentation diff SPEC.json` / `merge SPEC.json ANSWERS.json` - For a doc that exit 3 refused. `diff` builds the
  spec in memory (nothing written or imported) and lists every group and arrangement as `same`, `differs`, `doc-only`
  or `spec-only`, with both sides' outline lines; repeated names are numbered (`(unnamed) #2`). `merge` takes that
  diff back with `"take": "doc"` or `"spec"` on every item that isn't `same`, refuses if the doc changed since the
  diff, and writes the doc's side or the spec's per item. Kept items go in the stamp, so a later `write` for the same
  plan exits 3 again rather than dropping them

- `bin/theme set NAME --with-title FILE --without-title FILE [--theme PATH] [--service-at TIME]` - Make or retarget
  the scripture theme pair `NAME NO TITLE` / `NAME TITLE` (in `02 GPC Standard/Theme` unless `--theme`), NO TITLE always
  right above TITLE in the theme's list; `bin/theme order` moves any `S - ` pair that isn't. Each slide is
  a copy of `S - BLACK` (bright with-title art) or `S - White` (otherwise) with its Blank as the background, so it's a
  placeholder to restyle. A slide already on that art is left alone, so a rerun keeps the restyle. A pair it made is
  recorded in `~/.local/state/propresutils/themes.json` (`PROPRES_THEMES` overrides). `bin/theme delete NAME` only
  deletes a recorded pair, `bin/theme prune [--now TIME]` deletes the ones whose `--service-at` is 14 days gone.
  `bin/theme list` prints every theme slide with its background

- `bin/playlist write SPEC.json` - Build the spec's playlist from its template, or rebuild it in place if one with that
  name exists. Each slot goes under the template header it names: onto the template's own item for that doc, else the
  next placeholder, else the end of the section. A header the template repeats only takes slots up to its placeholders.
  A doc that doesn't exist is left out and an arrangement that doesn't exist is left unset; both are listed under
  `missing`. With `"template": null` (a special event) the slots' own names become the headers, in slot order, colored
  like a template header of the same name or else the next template color not in use. `bin/playlist arrangements LIBRARY/NAME [--pco NAME]` lists a doc's arrangements, and with `--pco` picks
  the one whose `vN` token matches exactly (`v1` → `v1 - …`, never `v1.1`), or none when it isn't the only one.
  `--sequence 'Verse 1,Chorus 1'` (the plan's order) also leaves it out when the doc plays another order, listed as `differs`.
  Three differences count as the same order: a plan's Refrain that's the Refrain group twice, a section other than a verse that's two
  groups (`Chorus 1` and `Chorus 2`, when the plan names no other chorus), and a plan's vamp, intro, turnaround,
  interlude, instrumental, ending or outro that the doc has no words for. A doc's groups with no words (spacers, visuals) don't count; one with words
  does, whatever its name. Each has to hold every time the section plays.
  `bin/playlist song TITLE [--pco NAME] [--library LIBRARY]` finds the docs named `TITLE - …` in `Global Songs`,
  ignoring case and punctuation, then parentheticals (`Firm Foundation (He Wont)`) when nothing matched; with exactly
  one it adds what `arrangements` prints

## Tests
```
for t in test/*_test.rb; do ruby $t; done
```

`test/fixtures/<date>/` holds each service's docs as they stood at service start (`bin/history --at "<date> 10:00"`)
and `sources.json`, which points at that week's PCO plan and Dropbox notes.

## Backup/restore
```
.venv/bin/python pro_store.py backup "Global Songs/Joy - Chandler Moore" ~/pp-backups   # or a whole library
.venv/bin/python pro_store.py restore ~/pp-backups/"Global Songs/Joy - Chandler Moore.loro"
.venv/bin/python pro_store.py --kind PlaylistTemplates backup ~/pp-backups                   # one-row kinds save as <kind>.loro
.venv/bin/python pro_store.py --kind PlaylistTemplates restore ~/pp-backups/PlaylistTemplates.loro
```
Restore writes the old state as new edits, so ProPresenter and cloud sync treat it like any other change.

## Protos
`proto-gen.sh` dumps the protos from `ProCore.framework` (needs `protodump` and `protoc`). The Loro documents follow the
same schema: field names are kept, oneofs become a map holding `__tag` and the chosen field, UUIDs are plain strings,
repeated messages keyed by UUID become maps, and cue groups live in a tree (`cue_group_placements`).
