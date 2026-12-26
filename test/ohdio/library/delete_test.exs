defmodule Ohdio.Library.DeleteTest do
  use Ohdio.DataCase
  use Oban.Testing, repo: Ohdio.Repo

  import ExUnit.CaptureLog
  import Ohdio.{DownloadsFixtures, LibraryFixtures}

  alias Ohdio.Downloads.QueueItem
  alias Ohdio.Library
  alias Ohdio.Library.{Audiobook, Collection, CollectionItem}
  alias Ohdio.Workers.{DownloadWorker, MetadataExtractWorker}

  @moduletag :tmp_dir

  defp with_file(dir, title) do
    path = Path.join(dir, "#{title}.mp3")
    File.write!(path, "x")
    audiobook_fixture(%{title: title, status: :completed, file_path: path})
  end

  test "delete_items/1 removes rows, queue items and files", %{tmp_dir: dir} do
    [a, b, kept] = for title <- ["a", "b", "kept"], do: with_file(dir, title)
    queue_item_fixture(%{audiobook_id: a.id})

    assert Library.delete_items([a.id, b.id, 999]) == {:ok, 2}

    assert [%{id: id}] = Repo.all(Audiobook)
    assert id == kept.id
    assert Repo.all(QueueItem) == []
    assert File.ls!(dir) == ["kept.mp3"]
  end

  test "delete_collection/1 keeps songs that are in another collection", %{tmp_dir: dir} do
    [a, b, shared] = for title <- ["a", "b", "shared"], do: with_file(dir, title)
    collection = collection_fixture(%{title: "One"}, [a, b, shared])
    other = collection_fixture(%{title: "Other"}, [shared])

    assert Library.collection_delete_counts(collection) == %{delete: 2, keep: 1}
    assert Library.delete_collection(collection) == {:ok, 2}

    assert [%{title: "shared"}] = Repo.all(Audiobook)
    assert [%{title: "Other"}] = Repo.all(Collection)
    assert [%{collection_id: id}] = Repo.all(CollectionItem)
    assert id == other.id
    assert File.ls!(dir) == ["shared.mp3"]
  end

  test "a file that another item also uses is kept", %{tmp_dir: dir} do
    # Items downloaded before file names were unique can share one
    a = with_file(dir, "same")
    audiobook_fixture(%{status: :completed, file_path: a.file_path})

    assert Library.delete_items([a.id]) == {:ok, 1}
    assert File.ls!(dir) == ["same.mp3"]
  end

  test "a file that cannot be removed is logged", %{tmp_dir: dir} do
    audiobook = audiobook_fixture(%{status: :completed, file_path: dir})

    assert capture_log(fn -> assert Library.delete_items([audiobook.id]) == {:ok, 1} end) =~ dir
    assert Repo.all(Audiobook) == []
  end

  test "a file that is already gone is not a problem" do
    audiobook = audiobook_fixture(%{status: :completed, file_path: "/nowhere/x.mp3"})
    assert capture_log(fn -> Library.delete_items([audiobook.id]) end) == ""
  end

  describe "deleting while a job runs" do
    test "a finished download of a deleted item leaves no file", %{tmp_dir: dir} do
      audiobook = with_file(dir, "a")
      item = queue_item_fixture(%{audiobook_id: audiobook.id})
      Repo.delete!(audiobook)

      assert DownloadWorker.finish(item, audiobook, audiobook.file_path) ==
               {:discard, :resource_not_found}

      assert File.ls!(dir) == []
    end

    test "a download whose queue entry was cleared is still kept", %{tmp_dir: dir} do
      audiobook = audiobook_fixture()
      item = queue_item_fixture(%{audiobook_id: audiobook.id})
      Repo.delete!(item)
      path = Path.join(dir, "a.mp3")
      File.write!(path, "x")

      assert {:ok, _} = DownloadWorker.finish(item, audiobook, path)
      assert %{status: :completed, file_path: ^path} = Library.get_audiobook!(audiobook.id)
    end

    test "a failed download of a deleted item is discarded" do
      song = %{"url" => "https://open.spotify.com/track/1"}
      audiobook = audiobook_fixture(%{url: song["url"], song: song})
      item = queue_item_fixture(%{audiobook_id: audiobook.id})
      Repo.delete!(audiobook)

      assert DownloadWorker.handle_error(item, audiobook, :spotify_download_failed) ==
               {:discard, :resource_not_found}
    end

    test "a download that fails after its file was made leaves no file" do
      downloads = Ohdio.FakeTools.install("exit 1")
      File.mkdir_p!(downloads)
      audiobook = audiobook_fixture(%{title: "Gone"})
      item = queue_item_fixture(%{audiobook_id: audiobook.id})
      File.write!(Path.join(downloads, "Gone_#{audiobook.id}.mp3"), "x")
      Repo.delete!(audiobook)

      DownloadWorker.handle_error(item, audiobook, :metadata_embed_failed)
      assert File.ls!(downloads) == []
    end

    test "a metadata job for a deleted item is discarded" do
      assert perform_job(MetadataExtractWorker, %{audiobook_id: 999, url: "https://x.y/z"}) ==
               {:discard, :resource_not_found}
    end
  end
end
