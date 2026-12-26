defmodule Ohdio.Downloads.RecoveryTest do
  use Ohdio.DataCase
  use Oban.Testing, repo: Ohdio.Repo

  import Ohdio.{DownloadsFixtures, LibraryFixtures}

  alias Ohdio.Downloads
  alias Ohdio.Downloads.Recovery
  alias Ohdio.Workers.{DownloadWorker, MetadataExtractWorker}

  test "rescue_interrupted_jobs/0 makes executing jobs available without using an attempt" do
    {:ok, job} = Oban.insert(MetadataExtractWorker.new(%{audiobook_id: 1, url: "x"}))
    {:ok, done} = Oban.insert(MetadataExtractWorker.new(%{audiobook_id: 2, url: "y"}))

    Repo.update_all(from(j in Oban.Job, where: j.id == ^job.id),
      set: [state: "executing", attempt: 3]
    )

    Repo.update_all(from(j in Oban.Job, where: j.id == ^done.id),
      set: [state: "completed", attempt: 1]
    )

    assert Recovery.rescue_interrupted_jobs() == 1
    assert %{state: "available", attempt: 2} = Repo.get(Oban.Job, job.id)
    assert %{state: "completed", attempt: 1} = Repo.get(Oban.Job, done.id)
  end

  test "enqueue_orphaned_items/0 only enqueues unfinished items that have no job" do
    [orphan, stuck, with_metadata, with_download, finished] =
      for _ <- 1..5, do: audiobook_fixture()

    queue_item_fixture(%{audiobook_id: orphan.id})
    stuck_item = queue_item_fixture(%{audiobook_id: stuck.id, status: :processing})
    queue_item_fixture(%{audiobook_id: with_metadata.id})
    item = queue_item_fixture(%{audiobook_id: with_download.id})
    queue_item_fixture(%{audiobook_id: finished.id, status: :completed})

    Oban.insert(MetadataExtractWorker.new(%{audiobook_id: with_metadata.id, url: "x"}))
    Oban.insert(DownloadWorker.new(%{queue_item_id: item.id, audiobook_id: with_download.id}))

    assert Recovery.enqueue_orphaned_items() == 2

    assert_enqueued(worker: MetadataExtractWorker, args: %{audiobook_id: orphan.id})
    assert_enqueued(worker: MetadataExtractWorker, args: %{audiobook_id: stuck.id})
    assert Downloads.get_queue_item!(stuck_item.id).status == :queued
    assert length(all_enqueued()) == 4
    assert Recovery.enqueue_orphaned_items() == 0
  end
end
