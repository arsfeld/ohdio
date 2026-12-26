defmodule Ohdio.Library.OverviewTest do
  use Ohdio.DataCase

  import Ohdio.{DownloadsFixtures, LibraryFixtures}

  alias Ohdio.Library.Overview

  @moduletag :tmp_dir

  defp ready(tmp_dir, attrs) do
    path = Path.join(tmp_dir, "#{System.unique_integer([:positive])}.mp3")
    File.write!(path, "x")
    audiobook_fixture(Map.merge(%{status: :completed, file_path: path}, attrs))
  end

  defp state(audiobook) do
    Enum.find(Overview.load().entries, &(&1.audiobook.id == audiobook.id)).state
  end

  defp titles(entries), do: Enum.map(entries, & &1.audiobook.title)

  describe "states" do
    test "queued and processing items are active, even with a file", %{tmp_dir: dir} do
      for status <- [:queued, :processing] do
        audiobook = ready(dir, %{})
        queue_item_fixture(%{audiobook_id: audiobook.id, status: status})
        assert state(audiobook) == :active
      end
    end

    test "a completed item with its file is ready", %{tmp_dir: dir} do
      assert state(ready(dir, %{})) == :ready
    end

    test "a completed item without its file is missing, whatever its queue item says" do
      gone = audiobook_fixture(%{status: :completed, file_path: "/nowhere/x.mp3"})
      queue_item_fixture(%{audiobook_id: gone.id, status: :failed})
      assert state(gone) == :missing
      assert state(audiobook_fixture(%{status: :completed})) == :missing
    end

    test "anything else is failed, with the reason when there is one" do
      failed = audiobook_fixture(%{status: :failed})
      queue_item_fixture(%{audiobook_id: failed.id, status: :failed, error_message: "boom"})
      never_queued = audiobook_fixture()

      assert state(failed) == :failed
      assert state(never_queued) == :failed
      entries = Overview.load().entries
      assert Enum.find(entries, &(&1.audiobook.id == failed.id)).error == "boom"
      assert Enum.find(entries, &(&1.audiobook.id == never_queued.id)).error == nil
    end
  end

  test "a song in two playlists counts once overall and once in each", %{tmp_dir: dir} do
    shared = ready(dir, %{title: "Shared"})
    collection_fixture(%{title: "A"}, [shared, audiobook_fixture()])
    collection_fixture(%{title: "B"}, [shared])
    overview = Overview.load()

    assert overview.counts == %{all: 2, active: 0, ready: 1, missing: 0, failed: 1}

    assert Map.new(overview.collections, &{&1.collection.title, &1.counts}) == %{
             "A" => %{all: 2, active: 0, ready: 1, missing: 0, failed: 1},
             "B" => %{all: 1, active: 0, ready: 1, missing: 0, failed: 0}
           }

    entry = Enum.find(overview.entries, &(&1.audiobook.id == shared.id))
    assert Enum.sort(Enum.map(entry.collections, & &1.title)) == ["A", "B"]
  end

  describe "entries/2" do
    test "filters by state" do
      audiobook_fixture(%{title: "Lost", status: :completed})
      audiobook_fixture(%{title: "Broken"})
      overview = Overview.load()

      assert titles(Overview.entries(overview, filter: :missing)) == ["Lost"]
      assert titles(Overview.entries(overview, filter: :failed)) == ["Broken"]
      assert length(Overview.entries(overview, filter: :all)) == 2
    end

    test "searches title, author and playlist, without regard to case or accents" do
      audiobook_fixture(%{title: "Un chant de Noël", author: "Lucie"})
      song = audiobook_fixture(%{title: "Sleep", author: "Éloïse"})
      collection_fixture(%{title: "Bébé 100%"}, [song])
      overview = Overview.load()

      assert titles(Overview.entries(overview, search: "noel")) == ["Un chant de Noël"]
      assert titles(Overview.entries(overview, search: " NOËL ")) == ["Un chant de Noël"]
      assert titles(Overview.entries(overview, search: "eloise")) == ["Sleep"]
      assert titles(Overview.entries(overview, search: "bebe")) == ["Sleep"]
      assert titles(Overview.entries(overview, search: "%")) == ["Sleep"]

      assert [%{collection: %{title: "Bébé 100%"}}] =
               Overview.matching_collections(overview, "bebe")

      assert Overview.matching_collections(overview, "noel") == []
    end
  end

  test "cards hold playlists and only the items outside them, sorted together" do
    song = audiobook_fixture(%{title: "Song"})
    collection_fixture(%{title: "émile", inserted_at: ~U[2026-01-02 00:00:00Z]}, [song])
    for title <- ["zoo", "Abc"], do: audiobook_fixture(%{title: title})
    Repo.update_all(Ohdio.Library.Audiobook, set: [inserted_at: ~U[2026-01-01 00:00:00Z]])

    title = fn
      {:collection, c} -> c.collection.title
      {:entry, e} -> e.audiobook.title
    end

    cards = &Enum.map(Overview.cards(Overview.load(), &1), title)
    assert cards.(sort_by: :title, sort_order: :asc) == ["Abc", "émile", "zoo"]
    assert cards.(sort_by: :title, sort_order: :desc) == ["zoo", "émile", "Abc"]
    assert hd(cards.(sort_by: :inserted_at, sort_order: :desc)) == "émile"
  end

  describe "load_collection/1" do
    test "keeps the playlist's order" do
      [b, a] = for title <- ["B", "A"], do: audiobook_fixture(%{title: title})
      audiobook_fixture(%{title: "Elsewhere"})
      collection = collection_fixture([b, a])

      assert {:ok, %{title: "Mix"}, overview} = Overview.load_collection("#{collection.id}")
      assert overview.counts.all == 2

      assert [{1, "B"}, {2, "A"}] =
               for(e <- overview.entries, do: {e.position, e.audiobook.title})

      assert titles(Overview.entries(overview, [])) == ["B", "A"]
      assert titles(Overview.entries(overview, sort_by: :title, sort_order: :asc)) == ["A", "B"]
    end

    test "returns :error for an id that does not exist" do
      assert Overview.load_collection("99999999999999999999") == :error

      for id <- ["999", "abc", "1x", ""], do: assert(Overview.load_collection(id) == :error)
    end
  end
end
