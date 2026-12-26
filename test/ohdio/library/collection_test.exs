defmodule Ohdio.Library.CollectionTest do
  use Ohdio.DataCase

  import Ohdio.LibraryFixtures

  alias Ohdio.Library
  alias Ohdio.Library.{Audiobook, Collection, CollectionItem}

  @url "https://open.spotify.com/playlist/abc"

  defp song(name),
    do: %{
      "name" => name,
      "artist" => "A",
      "duration" => 10,
      "cover_url" => "https://c/#{name}",
      "url" => "https://open.spotify.com/track/#{name}"
    }

  defp listing(names, name \\ "Mix"),
    do: %{"name" => name, "cover_url" => "https://c/mix", "songs" => Enum.map(names, &song/1)}

  defp songs(collection) do
    collection = Repo.preload(collection, [items: :audiobook], force: true)
    for item <- collection.items, do: {item.position, item.audiobook.title}
  end

  test "keeps the name and order, and lists a repeated song once" do
    assert {:ok, collection, audiobooks} =
             Library.import_collection(@url, listing(["One", "Two", "One"]))

    assert %{title: "Mix", url: @url, cover_image_url: "https://c/mix"} = collection
    assert songs(collection) == [{1, "One"}, {2, "Two"}]
    assert Enum.map(audiobooks, & &1.title) == ["One", "Two"]
    assert Enum.map(audiobooks, & &1.song["name"]) == ["One", "Two"]
  end

  test "importing again adds and reorders songs but removes none" do
    {:ok, first, _} = Library.import_collection(@url, listing(["One", "Two"]))
    {:ok, again, _} = Library.import_collection(@url, listing(["Three", "One"], "Renamed"))

    assert again.id == first.id
    assert again.title == "Renamed"
    assert Repo.aggregate(Collection, :count) == 1
    assert Enum.sort(songs(again)) == [{1, "Three"}, {2, "One"}, {2, "Two"}]
  end

  test "a song in two playlists is one audiobook" do
    {:ok, a, _} = Library.import_collection(@url, listing(["One"]))
    {:ok, b, _} = Library.import_collection(@url <> "2", listing(["One"]))

    assert songs(a) == [{1, "One"}]
    assert songs(b) == [{1, "One"}]
    assert Repo.aggregate(Audiobook, :count) == 1
  end

  test "a song that was already there keeps its status and file" do
    existing =
      audiobook_fixture(%{url: song("One")["url"], status: :completed, file_path: "/x/one.mp3"})

    {:ok, _, [imported]} = Library.import_collection(@url, listing(["One"]))

    assert imported.id == existing.id
    assert %{status: :completed, file_path: "/x/one.mp3", song: %{"name" => "One"}} = imported
  end

  test "a link copied from Spotify is the same playlist and the same song" do
    {:ok, first, [one]} = Library.import_collection(@url, listing(["One"]))

    for url <- [
          @url <> "?si=1234",
          "https://open.spotify.com/intl-fr/playlist/abc#x",
          "https://open.spotify.com/playlist/abc/"
        ] do
      assert {:ok, %{id: id, url: @url}, _} = Library.import_collection(url, listing(["One"]))
      assert id == first.id
    end

    assert {:error, _} = Library.create_audiobook(%{title: "x", url: one.url <> "?si=1234"})
    assert Repo.aggregate(Audiobook, :count) == 1
    # Other sites use the query to say what to play
    assert {:ok, %{url: "https://youtube.com/watch?v=1"}} =
             Library.create_audiobook(%{title: "x", url: "https://youtube.com/watch?v=1"})
  end

  test "a song that never got its details takes them from the listing" do
    audiobook_fixture(%{url: song("One")["url"], title: "Spotify track", author: "Unknown"})
    {:ok, _, [imported]} = Library.import_collection(@url, listing(["One"]))

    assert %{title: "One", author: "A", duration: 10, cover_image_url: "https://c/One"} = imported
  end

  test "nothing is saved when a song is invalid" do
    listing = listing(["One"])
    listing = Map.update!(listing, "songs", &(&1 ++ [%{song("Two") | "url" => "nope"}]))

    assert {:error, _} = Library.import_collection(@url, listing)
    for schema <- [Collection, CollectionItem, Audiobook], do: assert(Repo.all(schema) == [])
  end
end
