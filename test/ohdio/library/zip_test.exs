defmodule Ohdio.Library.ZipTest do
  use Ohdio.DataCase

  import Ohdio.LibraryFixtures

  alias Ohdio.Library.{Overview, Zip}

  @moduletag :tmp_dir

  defp song(dir, title, attrs \\ %{}) do
    path = Path.join(dir, "#{System.unique_integer([:positive])}.mp3")
    File.write!(path, "audio of #{title}")

    %{title: title, author: "A", status: :completed, file_path: path}
    |> Map.merge(attrs)
    |> audiobook_fixture()
  end

  defp stream(collection) do
    {:ok, collection, overview} = Overview.load_collection(collection.id)
    Zip.stream(collection, overview.entries)
  end

  defp unzip(collection) do
    body = collection |> stream() |> Enum.to_list() |> IO.iodata_to_binary()
    {:ok, files} = :zip.unzip(body, [:memory])
    for {name, content} <- files, do: {to_string(name), content}
  end

  test "holds the songs that are there, numbered by their place", %{tmp_dir: dir} do
    lost = audiobook_fixture(%{title: "Lost", status: :completed})
    collection = collection_fixture([song(dir, "Été"), lost, song(dir, "Three", %{author: "C"})])

    assert unzip(collection) == [
             {"Mix/001 - Été - A.mp3", "audio of Été"},
             {"Mix/003 - Three - C.mp3", "audio of Three"}
           ]
  end

  test "awkward titles stay inside the folder", %{tmp_dir: dir} do
    songs = for title <- ["a/b\\c", "..", "🎵", "???", "x\ny"], do: song(dir, title)
    collection = collection_fixture(%{title: "../Mix/."}, songs)

    names = for {name, _} <- unzip(collection), do: name

    assert names == [
             "-Mix-/001 - a-b-c - A.mp3",
             "-Mix-/002 - Untitled - A.mp3",
             "-Mix-/003 - 🎵 - A.mp3",
             "-Mix-/004 - Untitled - A.mp3",
             "-Mix-/005 - x y - A.mp3"
           ]
  end

  test "numbers get wider for long playlists", %{tmp_dir: dir} do
    collection = collection_fixture([song(dir, "One")])
    Repo.update_all(Ohdio.Library.CollectionItem, set: [position: 1000])
    assert [{"Mix/1000 - One - A.mp3", _}] = unzip(collection)
  end

  test "a file that disappears stops the zip", %{tmp_dir: dir} do
    song = song(dir, "One")
    stream = stream(collection_fixture([song]))
    File.rm!(song.file_path)
    assert_raise File.Error, fn -> Stream.run(stream) end
  end
end
