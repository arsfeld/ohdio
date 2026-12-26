# Library page with playlists

## Goal

The library page is for managing downloads: seeing what is there, what went wrong, and
fixing or deleting it. Listening happens elsewhere. One Spotify playlist can now add
hundreds of songs, which bury the books and make problems impossible to spot.

Success looks like this:

- A playlist takes up one card, whatever its size.
- Failed downloads and lost files can be found and fixed from the library.
- Retrying many songs does not send Spotify one request per song.

Today the page lists every completed item in one flat list. It never shows failed items,
shows items whose file is gone as if they were fine, and its search raises an error,
because the query uses `ilike`, which SQLite does not support. A playlist's name and order
are thrown away on import.

## Data

New table `collections`: `title`, `url` (unique), `cover_image_url`, timestamps. It holds
Spotify playlists and albums.

New table `collection_items`: `collection_id`, `audiobook_id`, `position`, unique on
(`collection_id`, `audiobook_id`), both references deleting with their parent. A song can be
in several playlists and is stored and downloaded once. A song listed twice in one playlist
appears once, at its first position.

New column `audiobooks.song` (map, nullable): the details `priv/spotify.py` listed. A
download needs them, and keeping them means a retry never asks Spotify again.

## Import

- `spotify.py list` writes `{"name", "cover_url", "songs"}` instead of a bare list. An album
  or playlist without a cover uses its first song's.
- The metadata worker creates the collection, or finds it by URL, and links every song at its
  position. It saves `song` on each audiobook, including ones that already existed, and queues
  those that have no file. As today, the placeholder entry for the playlist is then removed.
- Collection, songs and links are saved in one transaction. Downloads are queued after it, so
  a failure partway can be retried without duplicates.
- `Downloads.request_download/2` and `retry_queue_item/1` go straight to the download worker
  when the audiobook has `song`. The `:song` option goes away.

Playlists do not update themselves and there is no update button. Adding the same URL again
links and downloads what is new, and never removes anything.

**The existing playlist** is restored by adding its URL again after the deploy: one request to
Spotify, links to the 211 songs already there, and another try for the 7 that failed. The 204
downloaded songs are not downloaded again. No special migration code is needed.

## Item states

Each item has exactly one state, the first that applies:

| State | When |
|---|---|
| Downloading | its queue item is queued or processing |
| Ready | it is completed and its file exists |
| File missing | it is completed and its file does not exist |
| Failed | anything else, including items that never got as far as downloading |

`Ohdio.Library.Overview` loads the items, their queue items and links, checks the files once
per load, and returns states, counts and playlist totals. Filtering and searching happen in
memory, which is enough for thousands of items. Search ignores case and accents, so "noel"
finds "Noël".

## Library page (`/library`)

- **Filters with counts:** All, Downloading, Failed, File missing.
- **All** shows one card per playlist, and a card for each item that is in no playlist. A
  playlist card shows its cover, title and progress ("204 of 211 downloaded, 7 failed").
  Sorting and the grid/list switch stay.
- **Any other filter, or a search,** shows matching items as rows, songs included, each with
  the playlists it belongs to. A search also shows playlists whose title matches.
- **Selection** works on items, not playlist cards, with Download again and Delete. "Select
  all" selects what is currently shown.
- Filter, search and sort live in the URL, so Back returns to the same view.

## Playlist page (`/library/collections/:id`)

- Header with cover, title, progress and a link to Spotify.
- Rows in playlist order: number, title, artist, length, state, the error if it failed, and a
  link to download the file.
- **Retry failed** and **Download missing files**, shown only when there are any.
- The same filters and selection as the library page.
- **Download zip** gets every Ready song in one file; see below. Hidden when none is ready.
- **Delete playlist** deletes the playlist, its songs and their files, except songs that are in
  another playlist. The confirmation gives both numbers. A song that was added on its own
  before the playlist counts as part of the playlist.

## Zip download (`/files/collections/:id/zip`)

- Named after the playlist, with one folder inside. Files are named
  `001 - Title - Artist.mp3`, so any player keeps the playlist order. The number is the song's
  position, so a song that is not included leaves a gap.
- Built while it is sent, with the `zstream` library (no dependencies of its own), so nothing
  is written to disk or held in memory, however big the playlist. MP3s are stored without
  compression, which would gain nothing.
- Failed and missing songs are left out. The button says how many are in, such as
  "Download zip (204 songs)".
- The browser cannot show a percentage, because the total size is not sent.
- A song whose file disappears while the zip is being sent ends the download with an error,
  rather than producing a zip that looks complete.

## Behaviour to get right

- Both pages refresh as downloads progress, at most once a second, and keep the selection.
- Deleting removes database rows first, then files. A file that cannot be removed is logged.
- A song deleted while it is downloading: the worker finds its entry gone when it finishes,
  deletes the file it made, and discards the job.
- Items already queued are skipped by the bulk actions, and the message says how many were
  queued and how many skipped.

## Code

- `Ohdio.Library.Collection`, `CollectionItem`: schemas.
- `Ohdio.Library.Overview`: states, counts, filtering, search. No web code.
- `Ohdio.Library`: importing a collection, and deleting items and collections with their files
  (moved out of the LiveView).
- `OhdioWeb.LibraryLive` and `OhdioWeb.CollectionLive`, sharing rows, filters and selection
  through `OhdioWeb.LibraryComponents`. `library_live.ex` is 727 lines today and is split.

## Testing

- Overview: every state, counts, a song in two playlists, accents in search.
- Import: order, repeated songs, adding a URL twice, a failure partway.
- Retry: a song with details queues a download job and no metadata job.
- Deleting: shared songs survive, files go, and a download that was running cleans up.
- Zip: opens with a standard zip tool, order and accents in names, missing songs left out.
- Both pages: filters, search, bulk actions, delete.
- The existing library tests, part of the 31 that already fail, are updated to pass. The other
  failures are left alone.

## Deploy

Back up the database, deploy, check that the migrations ran, add the playlist URL again, and
check 211 songs in order with 204 downloaded. Download the zip through the public address and
check that it opens and holds 204 songs.

## Not included

Continuous play, playlist updates, changes to the queue page, zips of selected items, YouTube
playlists, and re-downloading the 77 items whose files are lost. The File missing filter lets you do that
last one yourself.
