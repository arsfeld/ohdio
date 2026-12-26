# Library with playlists: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show each playlist as one card, make failed and lost downloads visible and fixable, and offer a playlist as a zip.

**Architecture:** Two new tables link audiobooks to collections. `Ohdio.Library.Overview` works out states, counts and search in memory with no web code; two LiveViews render it through shared components. A song's Spotify details are stored on its audiobook, so retries never go back to Spotify.

**Tech stack:** Phoenix LiveView 1.1, Ecto on SQLite, Oban (Lite), daisyUI classes, `zstream` ~> 0.6.7 (tried: valid zip, UTF-8 names, missing file raises).

**Spec:** `docs/superpowers/specs/2026-12-26-library-playlists-design.md`

## Global constraints

- Run on `main`, in `~/Code/ohdio`, with the host's `mix`. `config/` is gitignored: `git add -u` plus new files by name.
- Commit messages are plain sentences and never mention Claude.
- **Do not push before Task 8**: a push builds the image that galactica pulls at midnight.
- 31 tests fail before this work. Task 5 fixes those in `LibraryTest` search and `LibraryLiveTest`; no other test may start failing. Baseline: `mix test 2>&1 | grep -E '^ +[0-9]+\) test'`.
- States, in order of precedence: `:active` (Downloading), `:ready` (Ready), `:missing` (File missing), `:failed` (Failed).
- No new requests to Spotify except `spotify.py list`, once per added URL.

## Review focus

1. A playlist song deleted while it downloads: no file or database row is left behind (Task 4).
2. Titles with `/`, `..`, quotes or only emoji: the zip entry stays in its folder and is never blank (Task 7).
3. Deleting a playlist that shares songs with another: the shared songs and files survive (Task 4).
4. Selecting items, then changing the filter: actions apply only to items still shown (Task 5).
5. An unknown filter, sort or collection id in the URL: the default view, or a redirect to the library with a message, not a crash (Tasks 5 and 6).

## Files

| File | Responsibility |
|---|---|
| `priv/repo/migrations/20261226210000_add_collections.exs` | `collections`, `collection_items`, `audiobooks.song` |
| `lib/ohdio/library/{collection,collection_item}.ex` | schemas |
| `lib/ohdio/library/overview.ex` | states, counts, filter, search, sort |
| `lib/ohdio/library.ex` | import, delete with files |
| `lib/ohdio/library/zip.ex` | names and streams of a collection's zip |
| `lib/ohdio_web/components/library_components.ex` | rows, filter tabs, selection bar, progress text |
| `lib/ohdio_web/live/library_live.ex` | overview page, rewritten |
| `lib/ohdio_web/live/collection_live.ex` | playlist page |
| `lib/ohdio_web/controllers/file_controller.ex` | zip action |

---

### Task 1: Keep a song's details and use them for every retry

**Files:** migration above (all three schema changes); `audiobook.ex`; `downloads.ex`; `download_worker.ex`; `metadata_extract_worker.ex`. Test: `enqueue_test.exs`, `spotify_test.exs`.

**Interfaces, produces:** `audiobooks.song :: map | nil`, cast by `Audiobook.changeset/2`. `Downloads.request_download(audiobook)` takes no options.

Migration: `collections(title null: false, url null: false, cover_image_url, timestamps)` with a unique index on `url`; `collection_items(collection_id, audiobook_id, position null: false)`, both references `on_delete: :delete_all`, unique index on the pair, index on `audiobook_id`; `audiobooks.song :map`.

- [ ] **Step 1: Write the failing tests** (`enqueue_test.exs`)

```elixir
@song %{"name" => "One", "url" => "https://open.spotify.com/track/1"}

test "a song whose details are known goes straight to the download, also on retry" do
  audiobook = audiobook_fixture(%{url: @song["url"], song: @song})
  assert {:ok, item} = Downloads.request_download(audiobook)
  {:ok, failed} = Downloads.update_queue_item(item, %{status: :failed})
  assert {:ok, _} = Downloads.retry_queue_item(failed)

  assert length(all_enqueued(worker: DownloadWorker)) == 2
  refute_enqueued(worker: MetadataExtractWorker)
end
```

In `spotify_test.exs`, replace `song:` job arguments with `song:` on the audiobook fixture, and assert that a single track's metadata job saves `song` on the audiobook.

- [ ] **Step 2: Run** `mix test test/ohdio/downloads test/ohdio/workers/spotify_test.exs`. Expected: the new assertions fail.
- [ ] **Step 3: Implement.** One private `job_for(audiobook, item)` in `Downloads` chooses the worker for both functions. `DownloadWorker` reads `audiobook.song`; the `"song"` job argument goes away. Fetch the audiobook fresh in `retry_queue_item/1`.
- [ ] **Step 4: Run the same command.** Expected: PASS.
- [ ] **Step 5: Commit** "Keep a Spotify song's details so retries do not ask for them again".

### Task 2: Import a playlist as a collection

**Files:** create the two schemas; modify `library.ex`, `metadata_extract_worker.ex`, `priv/spotify.py`, `test/support/fixtures/library_fixtures.ex`. Test: `test/ohdio/library/collection_test.exs`, `spotify_test.exs`.

**Interfaces, produces:**
- `%Collection{title, url, cover_image_url, items: [%CollectionItem{position, audiobook}], audiobooks}`; `items` preloads ordered by position, then id.
- `Library.import_collection(url, listing) :: {:ok, Collection.t(), [Audiobook.t()]} | {:error, term}`, where `listing` is `%{"name", "cover_url", "songs"}` and the list holds the distinct audiobooks in order.
- `collection_fixture(attrs, audiobooks)`.
- `spotify.py list` writes `{"name", "cover_url", "songs"}`; `cover_url` falls back to the first song's.

- [ ] **Step 1: Write the failing tests**
  - `import_collection` with songs One, Two, One gives positions `[1, 2]` for One and Two, title from `"name"`, and `song` saved on both.
  - Importing the same URL again with Three, One adds Three, moves One to position 2, keeps Two, and leaves one collection.
  - A song in two collections is one audiobook with two links.
  - An audiobook that already existed keeps its status and file, and gains `song`.
  - A listing with an invalid song (`"url" => "nope"`) returns `{:error, _}` and leaves no collection, link or audiobook.
  - Worker (`spotify_test.exs`): the playlist job leaves a collection called "Mix" with two songs, two queued items, and no placeholder audiobook; songs with a file are linked but not queued.
- [ ] **Step 2: Run** `mix test test/ohdio/library test/ohdio/workers/spotify_test.exs`. Expected: FAIL.
- [ ] **Step 3: Implement.** One `Repo.transaction` in `import_collection`; positions count distinct songs from 1. The worker then queues, and removes the placeholder last. Keep the log line `queued N of M tracks`.
- [ ] **Step 4: Run the same command.** Expected: PASS.
- [ ] **Step 5: Commit** "Import playlists and albums as collections that keep their name and order".

### Task 3: Work out states, counts and search

**Files:** create `lib/ohdio/library/overview.ex`. Test: `test/ohdio/library/overview_test.exs`.

**Interfaces, produces:**

```elixir
defmodule Ohdio.Library.Overview do
  defstruct entries: [], collections: [], counts: %{}
  # entry: %{audiobook, state, error, collections: [%{id, title}], position}
  # collection: %{collection, counts}
  # counts: %{all: n, active: n, ready: n, missing: n, failed: n}
  @spec load() :: t
  @spec load_collection(id) :: {:ok, Collection.t(), t} | :error
  @spec entries(t, filter: atom, search: String.t(), sort_by: atom, sort_order: atom) :: [entry]
  @spec cards(t, sort_by: atom, sort_order: atom) :: [{:collection, map} | {:entry, entry}]
  @spec matching_collections(t, String.t()) :: [map]
end
```

- [ ] **Step 1: Write the failing tests**
  - One test per state, plus: queued with a file is `:active`; completed with a missing file and a failed queue item is `:missing`; pending with no queue item is `:failed`; `error` carries the queue item's `error_message`.
  - Counts: a song in two playlists counts once in `counts` and once in each collection.
  - `entries(o, search: "noel")` finds "Un chant de Noël"; search also matches the author and the playlist title, and treats `%` literally.
  - `cards/2` returns collections and only the entries in no collection; date order uses each one's `inserted_at`; titles sort without regard to case or accents.
  - `load_collection/1` keeps playlist order when no sort is given, and returns `:error` for an unknown or non-numeric id.
- [ ] **Step 2: Run** `mix test test/ohdio/library/overview_test.exs`. Expected: FAIL.
- [ ] **Step 3: Implement.** Three queries (audiobooks with queue items, links, collections), one `File.exists?` per completed item. Fold text with `String.normalize(:nfd)`, dropping `\p{Mn}`, then `String.downcase/1`.
- [ ] **Step 4: Run the same command.** Expected: PASS.
- [ ] **Step 5: Commit** "Work out what state each library item is in".

### Task 4: Delete items and playlists with their files

**Files:** `library.ex`, `download_worker.ex`, `metadata_extract_worker.ex`. Test: `test/ohdio/library/delete_test.exs`, `spotify_test.exs`.

**Interfaces, produces:**
- `Library.delete_items([id]) :: {:ok, count}`
- `Library.collection_delete_counts(collection) :: %{delete: n, keep: n}`
- `Library.delete_collection(collection) :: {:ok, count}`

- [ ] **Step 1: Write the failing tests**
  - `delete_items` removes rows, queue items and files, and ignores ids that are gone.
  - `delete_collection` on a playlist sharing one of three songs gives `%{delete: 2, keep: 1}` first; afterwards the shared song and its file exist and the other two do not.
  - A file that cannot be removed (the path is a directory) is logged and the rows are still deleted.
  - Download worker: `DownloadWorker.finish(queue_item, audiobook, path)`, called after the audiobook is deleted, returns `{:discard, :resource_not_found}` and the file is gone.
  - Metadata worker: a job for a deleted audiobook returns `{:discard, :resource_not_found}`.
- [ ] **Step 2: Run** `mix test test/ohdio/library test/ohdio/workers`. Expected: the new tests fail.
- [ ] **Step 3: Implement.** Rows in one transaction, then files. `finish/3` is the existing "save the result" part of `perform_download`, preceded by a fresh read of both records. A failed download of a deleted item is discarded the same way.
- [ ] **Step 4: Run the same command.** Expected: PASS, apart from baseline failures.
- [ ] **Step 5: Commit** "Delete library items together with their files, even while they download".

### Task 5: Library page

**Files:** create `library_components.ex`; rewrite `library_live.ex` and `library_live_test.exs`; remove `list_completed_audiobooks/1` and its tests (nothing else calls it).

**Interfaces**
- Consumes: Tasks 1, 3 and 4.
- Produces, in `OhdioWeb.LibraryComponents`: `filter_tabs/1`, `item_rows/1`, `selection_bar/1`, `progress_text(counts)`, `format_duration/1`, `parse_params(params) :: [filter:, search:, sort_by:, sort_order:]`, and `download_again(entries) :: {queued, skipped}`.

Fixed copy: tabs "All", "Downloading", "Failed", "File missing", each with its count; progress "204 of 211 downloaded, 7 failed", leaving out zero parts and adding ", 2 downloading" and ", 1 file missing"; flash "3 queued, 1 skipped (already in the queue)"; empty state "Nothing here". DOM ids for tests: `#filter-failed` and so on, `#collection-<id>`, `#item-<id>`, `#select-<id>`, `#select-all`, `#download-selected`, `#delete-selected`.

- [ ] **Step 1: Write the failing tests**
  - All: a playlist of three songs shows one card with its progress and no song titles; a book shows as a card.
  - `?filter=failed` shows a failed song as a row with its playlist and error. Tabs show the right counts.
  - Search "noel" patches the URL to `?q=noel`, shows "Noël" and a playlist whose title matches.
  - Select all under Failed, Download again: a job for each and the flash above; already queued items are skipped.
  - Select an item, switch to a filter that hides it, Delete: nothing is deleted.
  - Delete selected removes the rows from the page and the files.
  - `?filter=nope&sort=nope` renders All.
  - A `:queue_updated` broadcast after an item completes updates the page and keeps the selection.
- [ ] **Step 2: Run** `mix test test/ohdio_web/live/library_live_test.exs`. Expected: FAIL.
- [ ] **Step 3: Implement.** State comes from `handle_params`; controls use `push_patch`. Selecting intersects with what is shown on every load. PubSub messages set a one-second timer if none is running, and the timer reloads. Subscribe to `queue_updates` and to the topic `DownloadWorker.broadcast_progress/3` uses. Keep the detail pop-up, and the grid/list switch with its `ViewMode` hook, for the All view.
- [ ] **Step 4: Run the same command, then `mix test`.** Expected: PASS; only baseline failures remain.
- [ ] **Step 5: Commit** "Show playlists as cards and make failed downloads visible in the library".

### Task 6: Playlist page

**Files:** create `collection_live.ex`, `test/ohdio_web/live/collection_live_test.exs`; route `live "/library/collections/:id", CollectionLive`.

- [ ] **Step 1: Write the failing tests**
  - Songs appear in playlist order with number, artist, length, state and error, under the title, progress and a link to the Spotify URL.
  - `#retry-failed` queues only failed songs; `#download-missing` only missing ones; each is absent when its count is 0. No metadata job is created.
  - Filter, search and bulk delete work as on the library page.
  - `#delete-collection` has a `data-confirm` with both numbers, "Delete this playlist, 2 songs and their files? 1 song in another playlist is kept.", and then redirects to `/library`.
  - `/library/collections/999` and `/library/collections/abc` redirect to `/library` with "Playlist not found". Deleting the playlist in another tab does the same on the next refresh.
- [ ] **Step 2: Run** `mix test test/ohdio_web/live/collection_live_test.exs`. Expected: FAIL.
- [ ] **Step 3: Implement** with the components and `parse_params/1` from Task 5. Default order is the playlist's.
- [ ] **Step 4: Run the same command.** Expected: PASS.
- [ ] **Step 5: Commit** "Add a page for each playlist".

### Task 7: Zip download

**Files:** `mix.exs` (`{:zstream, "~> 0.6.7"}`), create `lib/ohdio/library/zip.ex`, `test/ohdio/library/zip_test.exs`; modify `file_controller.ex`, `file_controller_test.exs`, `router.ex` (`get "/files/collections/:id/zip", FileController, :collection_zip`), `collection_live.ex`.

**Interfaces, produces:** `Library.Zip.name(collection) :: String.t()`; `Library.Zip.stream(collection, entries) :: Enumerable.t()`.

- [ ] **Step 1: Write the failing tests**
  - The response, opened with `:zip.unzip(body, [:memory])`, holds `Mix/001 - Été - A.mp3` and `Mix/003 - Three - C.mp3` with the files' bytes, when song 2 has no file.
  - Titles `a/b`, `..` and `"🎵"`: every entry has exactly one `/`, no part is `..`, and an empty name becomes "Untitled".
  - Headers: `application/zip`, and `content-disposition` with an ASCII `filename` and a UTF-8 `filename*`.
  - A file that disappears raises while streaming, so the response never ends normally.
  - Unknown collection, or one with nothing ready: 404.
  - The page shows "Download zip (2 songs)", and no button when none is ready.
- [ ] **Step 2: Run** `mix test test/ohdio/library/zip_test.exs test/ohdio_web/controllers`. Expected: FAIL.
- [ ] **Step 3: Implement.** `Zstream.zip(entries, zip64: true)`, `Zstream.Coder.Stored`, `File.stream!(path, 65_536)`. Send with `send_chunked/2` and `chunk/2`, stopping on `{:error, _}`. Pad positions to three digits, or more if the playlist needs it. Unlike the existing `sanitize_filename`, also strip control characters and leading dots.
- [ ] **Step 4: Run the same command.** Expected: PASS, apart from the three baseline content-type failures.
- [ ] **Step 5: Commit** "Download a playlist as a zip".

### Task 8: Check it by eye, deploy and restore the playlist

- [ ] **Step 1:** `mix format --check-formatted`, `mix compile --warnings-as-errors`, full `mix test`. Expected: no failures outside the baseline.
- [ ] **Step 2:** Run the app on raider against a **copy** of galactica's database with Oban queues off. Import a listing of the 211 songs built from that database, so Spotify is not asked. Screenshot both pages at desktop and phone widths, with all filters, and look at them. Loading either page should take under 500 ms.
- [ ] **Step 3:** Push and wait for the image. On galactica: check that no job is running, back up the database as `ohdio_prod.pre-collections.db` with SQLite's `.backup`, pull, check the image revision, restart.
- [ ] **Step 4:** Check that `/`, `/library` answer 200 and that the audiobook count is unchanged.
- [ ] **Step 5:** Add `https://open.spotify.com/playlist/0I3aEQyxrT9CJZStbEQ9fE` once. Expected: a collection called "Berceuses pour endormir bébé" with 211 songs in order, 204 ready, 7 retried, and no downloaded song queued.
- [ ] **Step 6:** Download the zip from `https://ohdio.arsfeld.one` and check with `python3 -m zipfile -t` that it is whole and holds one file per ready song.
