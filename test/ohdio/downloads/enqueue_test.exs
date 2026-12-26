defmodule Ohdio.Downloads.EnqueueTest do
  use Ohdio.DataCase
  use Oban.Testing, repo: Ohdio.Repo

  import Ohdio.{DownloadsFixtures, LibraryFixtures}

  alias Ohdio.Downloads
  alias Ohdio.Workers.{DownloadWorker, MetadataExtractWorker}

  defp assert_job(audiobook) do
    assert_enqueued(
      worker: MetadataExtractWorker,
      args: %{audiobook_id: audiobook.id, url: audiobook.url}
    )
  end

  describe "request_download/1" do
    test "creates a queue item together with the job that runs it" do
      audiobook = audiobook_fixture()
      assert {:ok, item} = Downloads.request_download(audiobook)
      assert item.status == :queued
      assert_job(audiobook)
    end

    test "queues a completed item again" do
      audiobook = audiobook_fixture()
      old = queue_item_fixture(%{audiobook_id: audiobook.id, status: :completed})
      assert {:ok, item} = Downloads.request_download(audiobook)
      assert item.id == old.id
      assert item.status == :queued
      assert_job(audiobook)
    end

    test "refuses an item that is already queued or processing" do
      for status <- [:queued, :processing] do
        audiobook = audiobook_fixture()
        queue_item_fixture(%{audiobook_id: audiobook.id, status: status})
        assert {:error, :already_queued} = Downloads.request_download(audiobook)
      end

      refute_enqueued(worker: MetadataExtractWorker)
    end
  end

  test "an item that was just deleted is not queued" do
    audiobook = audiobook_fixture()
    item = queue_item_fixture(%{audiobook_id: audiobook.id, status: :failed})
    Ohdio.Repo.delete!(audiobook)

    assert Downloads.request_download(audiobook) == {:error, :not_found}
    assert Downloads.retry_queue_item(item) == {:error, :not_found}
    assert all_enqueued() == []
  end

  test "retry_queue_item/1 enqueues a job and gives the item all its attempts back" do
    audiobook = audiobook_fixture()

    failed =
      queue_item_fixture(%{
        audiobook_id: audiobook.id,
        status: :failed,
        attempts: 3,
        error_message: "boom"
      })

    assert {:ok, item} = Downloads.retry_queue_item(failed)
    assert %{status: :queued, attempts: 0, error_message: nil} = item
    assert_job(audiobook)
  end

  test "a song whose details are known goes straight to the download, also on retry" do
    song = %{"name" => "One", "url" => "https://open.spotify.com/track/1"}
    audiobook = audiobook_fixture(%{url: song["url"], song: song})

    assert {:ok, item} = Downloads.request_download(audiobook)
    {:ok, failed} = Downloads.update_queue_item(item, %{status: :failed})
    assert {:ok, _} = Downloads.retry_queue_item(failed)

    assert length(all_enqueued(worker: DownloadWorker)) == 2
    refute_enqueued(worker: MetadataExtractWorker)
  end
end
