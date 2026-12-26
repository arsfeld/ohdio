defmodule Ohdio.Workers.SpotifyTest do
  use Ohdio.DataCase
  use Oban.Testing, repo: Ohdio.Repo

  import Ohdio.{DownloadsFixtures, LibraryFixtures}

  alias Ohdio.{Downloads, FakeTools, Library}
  alias Ohdio.Library.Audiobook
  alias Ohdio.Workers.{DownloadWorker, MetadataExtractWorker}

  @playlist "https://open.spotify.com/playlist/abc"

  # python3 spotify.py list URL FILE
  @save ~S"""
  cat > "$4" <<'JSON'
  {"name":"Mix","cover_url":"https://c/mix","songs":[
    {"name":"One","artist":"A","duration":10,"cover_url":"https://c/1","url":"https://open.spotify.com/track/1"},
    {"name":"Two","artist":"B","duration":20,"cover_url":"https://c/2","url":"https://open.spotify.com/track/2"}]}
  JSON
  """

  @save_one ~S"""
  echo '{"name":"One","songs":[{"name":"One","artist":"A","duration":10,"url":"https://open.spotify.com/track/1"}]}' > "$4"
  """

  # python3 spotify.py download SONG_FILE OUTPUT
  @download ~S(cp "$3" "$4")

  defp playlist do
    audiobook = audiobook_fixture(%{url: @playlist, title: "Spotify playlist"})
    {audiobook, queue_item_fixture(%{audiobook_id: audiobook.id})}
  end

  defp run_metadata(audiobook, opts \\ []) do
    perform_job(MetadataExtractWorker, %{audiobook_id: audiobook.id, url: audiobook.url}, opts)
  end

  defp wait_for(file, tries \\ 200) do
    cond do
      File.exists?(file) -> :ok
      tries == 0 -> flunk("#{file} never appeared")
      true -> Process.sleep(10) && wait_for(file, tries - 1)
    end
  end

  test "a playlist becomes one queued download per track" do
    FakeTools.install(@save)
    {audiobook, _item} = playlist()

    assert {:ok, _} = run_metadata(audiobook)

    refute Repo.get(Audiobook, audiobook.id)
    assert [%{title: "Mix"} = collection] = Repo.all(Ohdio.Library.Collection)
    assert length(Repo.preload(collection, :items).items) == 2
    items = Downloads.list_queue_items_filtered(status: :queued)
    assert Enum.sort(Enum.map(items, & &1.audiobook.title)) == ["One", "Two"]
    assert Enum.sort(Enum.map(items, & &1.audiobook.song["name"])) == ["One", "Two"]
    assert length(all_enqueued(worker: DownloadWorker)) == 2
  end

  test "a playlist leaves tracks that are already downloaded alone" do
    downloads = FakeTools.install(@save)
    File.mkdir_p!(downloads)
    file = Path.join(downloads, "one.mp3")
    File.write!(file, "x")

    audiobook_fixture(%{
      url: "https://open.spotify.com/track/1",
      status: :completed,
      file_path: file
    })

    {audiobook, _item} = playlist()
    assert {:ok, _} = run_metadata(audiobook)
    assert [%{audiobook: %{title: "Two"}}] = Downloads.list_queue_items_filtered([])
    assert Repo.aggregate(Ohdio.Library.CollectionItem, :count) == 2
  end

  test "a download job for a playlist hands over to the metadata worker" do
    {audiobook, item} = playlist()

    assert :ok =
             perform_job(DownloadWorker, %{queue_item_id: item.id, audiobook_id: audiobook.id})

    assert Downloads.get_queue_item!(item.id).status == :queued
    assert_enqueued(worker: MetadataExtractWorker, args: %{audiobook_id: audiobook.id})
  end

  test "tracks with the same title each get their own file" do
    downloads = FakeTools.install(@download)

    paths =
      for n <- 1..2 do
        track =
          audiobook_fixture(%{
            title: "Intro",
            url: "https://open.spotify.com/track/#{n}",
            song: %{url: "https://open.spotify.com/track/#{n}"}
          })

        item = queue_item_fixture(%{audiobook_id: track.id})

        assert {:ok, _} =
                 perform_job(DownloadWorker, %{
                   queue_item_id: item.id,
                   audiobook_id: track.id
                 })

        path = Library.get_audiobook!(track.id).file_path
        assert Path.dirname(path) == downloads
        assert Jason.decode!(File.read!(path)) == %{"url" => track.url}
        path
      end

    assert length(Enum.uniq(paths)) == 2
  end

  test "downloading an item again saves how it ended" do
    for {script, before, ending} <- [
          {@download, :completed, :completed},
          {"exit 1", :failed, :failed}
        ] do
      FakeTools.install(script)

      track =
        audiobook_fixture(%{
          url: "https://open.spotify.com/track/#{ending}",
          status: before,
          song: %{url: "x"}
        })

      item = queue_item_fixture(%{audiobook_id: track.id, max_attempts: 1})

      ExUnit.CaptureLog.capture_log(fn ->
        perform_job(DownloadWorker, %{
          queue_item_id: item.id,
          audiobook_id: track.id
        })
      end)

      assert Library.get_audiobook!(track.id).status == ending
      assert Downloads.get_queue_item!(item.id).status == ending
    end
  end

  test "an item without an author can be downloaded" do
    FakeTools.install(@download)

    track =
      audiobook_fixture(%{
        url: "https://open.spotify.com/track/1",
        author: nil,
        song: %{url: "x"}
      })

    item = queue_item_fixture(%{audiobook_id: track.id})

    assert {:ok, _} =
             perform_job(DownloadWorker, %{
               queue_item_id: item.id,
               audiobook_id: track.id
             })

    assert %{status: :completed, author: "Unknown"} = Library.get_audiobook!(track.id)
  end

  test "a single track is downloaded with the details that were looked up" do
    FakeTools.install(@save_one)

    track = audiobook_fixture(%{url: "https://open.spotify.com/track/1"})
    queue_item_fixture(%{audiobook_id: track.id})

    assert {:ok, _} = run_metadata(track)
    assert %{"name" => "One"} = Library.get_audiobook!(track.id).song
    assert_enqueued(worker: DownloadWorker, args: %{audiobook_id: track.id})
  end

  test "a failed metadata attempt stays queued until the last one" do
    FakeTools.install("exit 1")
    {audiobook, item} = playlist()

    ExUnit.CaptureLog.capture_log(fn ->
      assert {:error, _} = run_metadata(audiobook, attempt: 1)
      assert Downloads.get_queue_item!(item.id).status == :queued
      assert {:error, _} = run_metadata(audiobook, attempt: 3)
      assert Downloads.get_queue_item!(item.id).status == :failed
    end)
  end

  test "a playlist that is deleted while it is read does not come back" do
    # The fake lists the songs only once the entry is gone
    FakeTools.install("touch $4.started; while [ ! -e $4.go ]; do sleep 0.01; done\n" <> @save)
    {audiobook, _item} = playlist()
    file = Path.join(System.tmp_dir!(), "ohdio_songs_#{audiobook.id}.json")
    on_exit(fn -> for end_ <- [".started", ".go"], do: File.rm(file <> end_) end)

    job = Task.async(fn -> run_metadata(audiobook) end)
    wait_for(file <> ".started")
    {:ok, 1} = Library.delete_items([audiobook.id])
    File.touch!(file <> ".go")

    assert {:discard, :resource_not_found} = Task.await(job)
    assert Repo.all(Ohdio.Library.Collection) == []
    assert Repo.all(Audiobook) == []
  end

  test "a playlist that cannot be saved ends as failed" do
    FakeTools.install(~S(echo '{"name":"Mix","songs":[{"name":"One","url":"nope"}]}' > "$4"))
    {audiobook, item} = playlist()

    assert {:error, _} = run_metadata(audiobook, attempt: 3)
    assert Downloads.get_queue_item!(item.id).status == :failed
  end

  test "an item whose file already exists is completed instead of left queued" do
    downloads =
      FakeTools.install(@save_one)

    File.mkdir_p!(downloads)
    file = Path.join(downloads, "one.mp3")
    File.write!(file, "x")
    track = audiobook_fixture(%{url: "https://open.spotify.com/track/1", file_path: file})
    item = queue_item_fixture(%{audiobook_id: track.id})

    assert {:ok, _} = run_metadata(track)
    assert Downloads.get_queue_item!(item.id).status == :completed
    refute_enqueued(worker: DownloadWorker)
  end
end
