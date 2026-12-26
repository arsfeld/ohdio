"""Spotify support for the workers, on top of spotdl's modules.

    spotify.py list URL OUT.json          write the name, cover and songs of a track, album
                                          or playlist
    spotify.py download SONG.json OUT.mp3 find a listed song on YouTube Music and download it

The spotdl command asks Spotify about every song again, even when given a file with the
details, and Spotify then starts refusing requests partway through a playlist. Here `list`
reads a collection as a whole, and `download` never creates a Spotify client, so it only
fetches the cover image from there.
"""

import json
import logging
import sys
from pathlib import Path

from spotdl.types.album import Album
from spotdl.types.playlist import Playlist
from spotdl.types.song import Song
from spotdl.utils.config import DEFAULT_CONFIG, get_spotdl_path
from spotdl.utils.spotify import SpotifyClient


def list_songs(url, out):
    SpotifyClient.init(
        client_id=DEFAULT_CONFIG["client_id"],
        client_secret=DEFAULT_CONFIG["client_secret"],
        no_cache=True,
    )

    if "/playlist/" in url:
        # Playlists can hold podcasts and local files, which spotdl leaves out
        meta, songs = Playlist.get_metadata(url)
    elif "/album/" in url:
        meta, songs = Album.get_metadata(url)
    else:
        songs = [Song.from_url(url)]
        meta = {"name": songs[0].display_name}

    if not songs:
        sys.exit(f"No songs in {url}")

    listing = {
        "name": meta["name"],
        # Albums come without a cover of their own
        "cover_url": meta.get("cover_url") or songs[0].cover_url,
        "songs": [song.json for song in songs],
    }
    Path(out).write_text(json.dumps(listing), encoding="utf-8")
    print(f"Found {len(songs)} songs in {meta['name']}")


def download(song_file, out):
    from spotdl.download.downloader import Downloader

    song = json.loads(Path(song_file).read_text(encoding="utf-8"))

    # spotdl asks Spotify for the song again when one of these is missing
    song["genres"] = song.get("genres") or []
    song["album_id"] = song.get("album_id") or ""
    song["album_artist"] = song.get("album_artist") or song["artist"]
    for key in ("disc_number", "disc_count", "track_number", "tracks_count"):
        song[key] = song.get(key) or 1
    # Tags that cannot be written as None
    for key in ("publisher", "date", "isrc"):
        song[key] = song.get(key) or ""

    # spotdl fails if another download creates this folder at the same moment
    (get_spotdl_path() / "temp").mkdir(exist_ok=True)

    downloader = Downloader(
        {
            "output": str(Path(out).with_suffix("")) + ".{output-ext}",
            "format": "mp3",
            "bitrate": "320k",
            "simple_tui": True,
            "threads": 1,
        }
    )
    _song, path = downloader.download_song(Song.from_missing_data(**song))

    if path is None or not Path(out).exists():
        # A retry would keep a file that is there, even one that failed to be tagged
        Path(out).unlink(missing_ok=True)
        sys.exit("\n".join(downloader.errors) or "Not downloaded")


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(message)s", stream=sys.stdout)
    {"list": list_songs, "download": download}[sys.argv[1]](*sys.argv[2:])
