defmodule Ohdio.Workers.MetadataExtractWorker do
  @moduledoc """
  Oban worker for extracting audiobook metadata with fallback to yt-dlp.

  This worker:
  1. Attempts to scrape metadata from OHdio pages
  2. Falls back to yt-dlp for URLs not supported by native scraping
  3. Updates the audiobook record with complete metadata
  4. Enqueues a download job if metadata extraction succeeds

  A Spotify playlist or album becomes a collection, with one audiobook and download per track.
  """
  use Oban.Worker, queue: :metadata, max_attempts: 3

  alias Ohdio.{Command, Library, Scraper, Downloads, Repo, Spotify}
  alias Ohdio.Workers.DownloadWorker
  require Logger

  # A site that refuses requests needs longer than Oban's default of some 20 seconds
  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: 120 * attempt * attempt

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"audiobook_id" => audiobook_id, "url" => url}} = job) do
    case Repo.get(Library.Audiobook, audiobook_id) do
      nil ->
        Logger.warning("Audiobook #{audiobook_id} not found for metadata job, discarding job")
        {:discard, :resource_not_found}

      audiobook ->
        process(audiobook, url, job)
    end
  end

  defp process(audiobook, url, job) do
    # Get existing queue item (created when URL was submitted)
    queue_item = Repo.get_by(Downloads.QueueItem, audiobook_id: audiobook.id)

    result =
      with {:collection, listing} <- extract_metadata(url, audiobook),
           # Deleted while Spotify was asked: importing would bring it back
           %{} <- Repo.reload(audiobook) || :deleted,
           {:ok, _collection, tracks} <- Library.import_collection(url, listing),
           do: {:tracks, tracks}

    case result do
      :deleted ->
        {:discard, :resource_not_found}

      {:tracks, tracks} ->
        queue_tracks(tracks, audiobook, queue_item)

      {:ok, updated_audiobook} ->
        # Ensure queue item exists (fallback for legacy jobs or category scrapes)
        queue_item =
          case queue_item do
            nil ->
              {:ok, qi} =
                Downloads.create_queue_item(%{
                  audiobook_id: updated_audiobook.id,
                  status: :queued,
                  priority: 5
                })

              qi

            existing_item ->
              existing_item
          end

        # Only enqueue download if file doesn't exist and queue item is queued
        file_exists? =
          case updated_audiobook.file_path do
            nil -> false
            path -> File.exists?(path)
          end

        cond do
          queue_item.status != :queued ->
            :ok

          file_exists? ->
            Logger.info("Audiobook #{updated_audiobook.id} is already downloaded")
            Downloads.update_queue_item(queue_item, %{status: :completed})

          true ->
            {:ok, _job} =
              %{queue_item_id: queue_item.id, audiobook_id: updated_audiobook.id}
              |> DownloadWorker.new()
              |> Oban.insert()
        end

        {:ok, %{audiobook_id: updated_audiobook.id}}

      {:error, reason} ->
        # Only the last attempt is final: a retry skips an item that is marked as failed
        final? = job.attempt >= job.max_attempts

        if final?, do: Library.update_audiobook(audiobook, %{status: :failed})

        # Mark queue item as failed so user sees the error in the UI
        if final? and queue_item != nil do
          Downloads.update_queue_item(queue_item, %{
            status: :failed,
            error_message: format_error(reason)
          })
        end

        {:error, reason}
    end
  end

  # The placeholder is the entry that stood for the whole collection until now
  defp queue_tracks(tracks, placeholder, queue_item) do
    queued = Enum.count(tracks, &queue_track/1)

    Logger.info(
      "[audiobook #{placeholder.id}] #{placeholder.url}: queued #{queued} of #{length(tracks)} tracks"
    )

    if queue_item, do: Downloads.delete_queue_item(queue_item)
    {:ok, _} = Library.delete_audiobook(placeholder)

    {:ok, %{queued: queued}}
  end

  # Returns whether the track was queued: not when it is already downloaded or in the queue
  defp queue_track(audiobook) do
    downloaded? = audiobook.file_path != nil and File.exists?(audiobook.file_path)
    not downloaded? and match?({:ok, _}, Downloads.request_download(audiobook))
  end

  defp format_error(reason) when is_atom(reason),
    do: Atom.to_string(reason) |> String.replace("_", " ")

  defp format_error(reason), do: inspect(reason)

  defp extract_metadata(url, audiobook) do
    url_type = Scraper.detect_url_type(url)

    case url_type do
      type when type in [:ohdio_audiobook, :ohdio_category] ->
        extract_ohdio_metadata(url, audiobook)

      type when type in [:spotify_track, :spotify_playlist, :spotify_album] ->
        extract_spotify_metadata(url, audiobook)

      :ytdlp_passthrough ->
        extract_ytdlp_metadata(url, audiobook)

      :unknown ->
        # Try yt-dlp as fallback
        extract_ytdlp_metadata(url, audiobook)
    end
  end

  defp extract_ohdio_metadata(url, audiobook) do
    case Scraper.scrape_audiobook(url) do
      {:ok, metadata} ->
        Library.update_audiobook(audiobook, %{
          title: metadata.title || audiobook.title,
          author: metadata.author || audiobook.author,
          narrator: metadata.narrator || audiobook.narrator,
          cover_image_url: metadata.thumbnail_url || audiobook.cover_image_url,
          duration: metadata.duration
        })

      {:error, reason} ->
        Logger.warning(
          "OHdio metadata extraction failed for #{url}, trying yt-dlp fallback: #{inspect(reason)}"
        )

        extract_ytdlp_metadata(url, audiobook)
    end
  end

  defp extract_spotify_metadata(url, audiobook) do
    temp_file = Path.join(System.tmp_dir!(), "ohdio_songs_#{audiobook.id}.json")

    try do
      with {_output, 0} <-
             Command.run("python3", [Spotify.script(), "list", url, temp_file],
               label: "audiobook #{audiobook.id}"
             ),
           {:ok, %{"songs" => [first | _]} = listing} <-
             temp_file |> File.read!() |> Jason.decode() do
        if Spotify.collection?(url) do
          {:collection, listing}
        else
          Library.update_audiobook(audiobook, %{
            title: first["name"] || audiobook.title,
            author: first["artist"] || audiobook.author,
            duration: first["duration"],
            cover_image_url: first["cover_url"] || audiobook.cover_image_url,
            song: first
          })
        end
      else
        _ -> {:error, :spotify_failed}
      end
    after
      File.rm(temp_file)
    end
  rescue
    e ->
      Logger.error("Error extracting Spotify metadata: #{inspect(e)}")
      {:error, :spotify_error}
  end

  defp extract_ytdlp_metadata(url, audiobook) do
    case Command.run("yt-dlp", ["--dump-json", "--no-playlist", url],
           label: "audiobook #{audiobook.id}",
           log_output: false
         ) do
      {output, 0} ->
        metadata = Jason.decode!(output)

        Library.update_audiobook(audiobook, %{
          title: metadata["title"] || audiobook.title,
          duration: metadata["duration"] && round(metadata["duration"]),
          cover_image_url: metadata["thumbnail"] || audiobook.cover_image_url
        })

      {_output, code} ->
        Logger.error("yt-dlp metadata extraction failed for #{url} (exit #{code})")
        {:error, :ytdlp_failed}
    end
  rescue
    e ->
      Logger.error("Error extracting metadata with yt-dlp: #{inspect(e)}")
      {:error, :ytdlp_error}
  end
end
