defmodule Ohdio.Workers.DownloadWorker do
  @moduledoc """
  Oban worker for downloading audiobooks with yt-dlp and embedding metadata with FFmpeg.

  This worker:
  1. Checks if queue is paused and waits if necessary
  2. Downloads audiobook using yt-dlp
  3. Embeds metadata using FFmpeg
  4. Broadcasts progress updates via PubSub
  5. Updates audiobook and queue item status
  """
  use Oban.Worker, queue: :downloads, max_attempts: 3

  alias Ohdio.{Command, Library, Downloads, Scraper, Repo, Spotify}
  require Logger

  # Configuration is fetched at runtime to support environment variables
  defp download_dir do
    Application.get_env(:ohdio, :downloads, [])
    |> Keyword.get(:output_dir, "priv/static/downloads")
  end

  defp min_disk_space_mb do
    Application.get_env(:ohdio, :downloads, [])
    |> Keyword.get(:min_disk_space_mb, 100)
  end

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"queue_item_id" => queue_item_id, "audiobook_id" => audiobook_id}
      }) do
    # Check if queue item and audiobook still exist
    # If not, discard the job (they may have been deleted by user)
    with {:ok, queue_item} <- fetch_queue_item(queue_item_id),
         {:ok, audiobook} <- fetch_audiobook(audiobook_id) do
      cond do
        # The metadata worker looks up the song, and splits a playlist into its songs
        Spotify.url?(audiobook.url) and audiobook.song == nil ->
          {:ok, _} = Downloads.retry_queue_item(queue_item)
          :ok

        Downloads.paused?() ->
          Logger.info("[audiobook #{audiobook_id}] queue is paused, trying again in 60s")
          {:snooze, 60}

        true ->
          process_download(queue_item, audiobook)
      end
    else
      {:error, :not_found, resource} ->
        Logger.warning(
          "#{resource} not found for download job (queue_item: #{queue_item_id}, audiobook: #{audiobook_id}), discarding job"
        )

        {:discard, :resource_not_found}
    end
  end

  defp fetch_queue_item(queue_item_id) do
    case Repo.get(Downloads.QueueItem, queue_item_id) do
      nil -> {:error, :not_found, "Queue item"}
      queue_item -> {:ok, queue_item}
    end
  end

  defp fetch_audiobook(audiobook_id) do
    case Repo.get(Library.Audiobook, audiobook_id) do
      nil -> {:error, :not_found, "Audiobook"}
      audiobook -> {:ok, audiobook}
    end
  end

  defp process_download(queue_item, audiobook) do
    # Keep the updated records: against the old ones, going back to the status they
    # were read with (downloading a completed item again) is no change and is not saved
    {:ok, queue_item} = Downloads.update_queue_item(queue_item, %{status: :processing})

    # Every status but pending needs an author
    author = if audiobook.author in [nil, ""], do: "Unknown", else: audiobook.author

    {:ok, audiobook} =
      Library.update_audiobook(audiobook, %{status: :downloading, author: author})

    # Broadcast progress
    broadcast_progress(audiobook.id, :started, 0)

    # Validate download directory and disk space
    case validate_download_prerequisites(download_dir()) do
      :ok ->
        perform_download(queue_item, audiobook)

      {:error, reason} ->
        error_msg = format_error_message(reason)
        Logger.error("Download prerequisites failed for audiobook #{audiobook.id}: #{error_msg}")
        handle_error(queue_item, audiobook, reason)
    end
  end

  defp perform_download(queue_item, audiobook) do
    output_path = output_path(audiobook)

    # Download with yt-dlp
    case download_audiobook(audiobook.url, output_path, audiobook.id, audiobook.song) do
      {:ok, final_path} ->
        # Embed metadata with FFmpeg. Songs arrive with their tags and cover
        case if(audiobook.song, do: :ok, else: embed_metadata(final_path, audiobook)) do
          :ok ->
            finish(queue_item, audiobook, final_path)

          {:error, reason} ->
            handle_error(queue_item, audiobook, reason)
        end

      {:error, reason} ->
        handle_error(queue_item, audiobook, reason)
    end
  end

  # Sanitize filename - ASCII only to avoid encoding issues. The id keeps apart
  # audiobooks with the same title, which would otherwise reuse each other's file
  defp output_path(audiobook),
    do: Path.join(download_dir(), "#{sanitize_filename(audiobook.title)}_#{audiobook.id}.mp3")

  @doc false
  # The user may have deleted either record while the download ran
  def finish(queue_item, audiobook, path) do
    case reload(queue_item, audiobook) do
      {_, nil} ->
        Logger.info("[audiobook #{audiobook.id}] deleted while downloading, removing its file")
        File.rm(path)
        {:discard, :resource_not_found}

      {queue_item, audiobook} ->
        file_size = File.stat!(path).size
        attrs = %{status: :completed, file_path: path, file_size: file_size}

        result =
          Repo.transaction(fn ->
            with {:ok, _} <- Library.update_audiobook(audiobook, attrs),
                 {:ok, _} <- update_status(queue_item, :completed) do
              :ok
            else
              {:error, changeset} -> Repo.rollback(changeset)
            end
          end)

        case result do
          {:ok, _} ->
            broadcast_progress(audiobook.id, :completed, 100)
            {:ok, %{file_path: path, file_size: file_size}}

          {:error, reason} ->
            Logger.error("Failed to update records after download: #{inspect(reason)}")
            handle_error(queue_item, audiobook, :record_update_failed)
        end
    end
  end

  defp reload(queue_item, audiobook) do
    {Repo.get(Downloads.QueueItem, queue_item.id), Repo.get(Library.Audiobook, audiobook.id)}
  end

  defp update_status(nil, _status), do: {:ok, nil}

  defp update_status(queue_item, status),
    do: Downloads.update_queue_item(queue_item, %{status: status})

  # Sanitize filename to ASCII-only characters to avoid encoding issues
  defp sanitize_filename(title) do
    title
    # Normalize Unicode to decomposed form, then remove non-ASCII
    |> String.normalize(:nfd)
    |> String.replace(~r/[^\x00-\x7F]/, "")
    # Keep only alphanumeric, spaces, and hyphens
    |> String.replace(~r/[^a-zA-Z0-9\s-]/, "")
    # Replace whitespace with underscores
    |> String.replace(~r/\s+/, "_")
    # Remove consecutive underscores
    |> String.replace(~r/_+/, "_")
    # Trim underscores from ends
    |> String.trim("_")
    # Limit length
    |> String.slice(0, 200)
    # Fallback if empty
    |> then(fn s -> if s == "", do: "untitled", else: s end)
  end

  # Sanitize string for safe logging (removes non-printable and problematic Unicode)
  defp sanitize_for_logging(str) when is_binary(str) do
    str
    |> String.replace(~r/[^\x20-\x7E]/, "")
    |> String.slice(0, 100)
  end

  defp sanitize_for_logging(nil), do: ""

  defp download_audiobook(url, output_path, audiobook_id, song) do
    url_type = Scraper.detect_url_type(url)
    Logger.debug("Detected URL type: #{inspect(url_type)} for #{url}")

    if song do
      execute_spotify_download(song, output_path, audiobook_id)
    else
      # For OHdio URLs, extract the actual m3u8 playlist URL first
      with {:ok, download_url} <- resolve_download_url(url, url_type) do
        Logger.debug(
          "Resolved download URL: #{inspect(download_url)}, output: #{inspect(output_path)}"
        )

        execute_ytdlp_download(download_url, output_path, audiobook_id)
      end
    end
  rescue
    e ->
      Logger.error("Error during download: #{inspect(e)}")
      Logger.error("Stacktrace: #{Exception.format_stacktrace(__STACKTRACE__)}")
      {:error, :download_error}
  end

  defp resolve_download_url(url, url_type) do
    case url_type do
      type when type in [:ohdio_audiobook, :ohdio_category] ->
        Logger.info("Extracting playlist URL from OHdio page...")

        case extract_ohdio_playlist_url(url) do
          {:ok, playlist_url} ->
            Logger.info("Extracted playlist URL: #{playlist_url}")
            {:ok, playlist_url}

          {:error, _reason} ->
            {:error, :playlist_extraction_failed}
        end

      _ ->
        # For other URLs, use the URL directly
        {:ok, url}
    end
  end

  defp execute_ytdlp_download(download_url, output_path, audiobook_id) do
    # Validate inputs are strings
    unless is_binary(download_url) and is_binary(output_path) do
      Logger.error(
        "Invalid arguments for yt-dlp: download_url=#{inspect(download_url)}, output_path=#{inspect(output_path)}"
      )

      {:error, :invalid_arguments}
    else
      args = [
        "-f",
        "bestaudio",
        "-o",
        output_path,
        "--extract-audio",
        "--audio-format",
        "mp3",
        # One progress line every 10 seconds
        "--newline",
        "--progress-delta",
        "10",
        download_url
      ]

      case Command.run("yt-dlp", args, label: "audiobook #{audiobook_id}") do
        {_output, 0} ->
          # yt-dlp might add extension, find the actual file
          actual_path =
            if File.exists?(output_path) do
              output_path
            else
              # Try with .mp3 extension added
              Path.rootname(output_path) <> ".mp3"
            end

          if File.exists?(actual_path) do
            broadcast_progress(audiobook_id, :downloading, 50)
            {:ok, actual_path}
          else
            {:error, :file_not_found}
          end

        {_output, _code} ->
          {:error, :download_failed}
      end
    end
  end

  defp extract_ohdio_playlist_url(url) do
    # Fetch the OHdio page HTML
    case Ohdio.Scraper.HttpClient.get(url) do
      {:ok, html_content} ->
        # Extract the playlist URL using the PlaylistExtractor
        Ohdio.Scraper.PlaylistExtractor.extract_playlist_url(html_content, url)

      {:error, reason} ->
        Logger.error("Failed to fetch OHdio page: #{inspect(reason)}")
        {:error, :page_fetch_failed}
    end
  end

  defp execute_spotify_download(song, output_path, audiobook_id) do
    song_file = Path.join(System.tmp_dir!(), "ohdio_song_#{audiobook_id}.json")
    File.write!(song_file, Jason.encode!(song))

    try do
      case Command.run("python3", [Spotify.script(), "download", song_file, output_path],
             label: "audiobook #{audiobook_id}"
           ) do
        {_output, 0} ->
          broadcast_progress(audiobook_id, :downloading, 50)
          {:ok, output_path}

        {_output, _code} ->
          {:error, :spotify_download_failed}
      end
    after
      File.rm(song_file)
    end
  end

  defp embed_metadata(file_path, audiobook) do
    temp_path = file_path <> ".tmp.mp3"

    args = [
      # Replace a leftover from an interrupted run instead of asking about it
      "-y",
      "-i",
      file_path,
      "-metadata",
      "title=#{audiobook.title}",
      "-metadata",
      "artist=#{audiobook.author}",
      "-metadata",
      "album_artist=#{audiobook.narrator}",
      "-codec",
      "copy",
      temp_path
    ]

    # Log with sanitized title to avoid JSON encoding issues with emoji
    Logger.info("Embedding metadata for: #{sanitize_for_logging(audiobook.title)}")

    case Command.run("ffmpeg", ["-hide_banner", "-nostats" | args],
           label: "audiobook #{audiobook.id}"
         ) do
      {_output, 0} ->
        # Replace original with metadata-embedded version
        File.rm!(file_path)
        File.rename!(temp_path, file_path)
        :ok

      {_output, _code} ->
        # Clean up temp file if it exists
        File.rm(temp_path)
        {:error, :metadata_embed_failed}
    end
  rescue
    e ->
      Logger.error("Error embedding metadata: #{inspect(e)}")
      {:error, :metadata_embed_error}
  end

  @doc false
  def handle_error(queue_item, audiobook, reason) do
    case queue_item && reload(queue_item, audiobook) do
      {%{} = queue_item, %{} = audiobook} ->
        record_failure(queue_item, audiobook, reason)

      _ ->
        # Deleted while downloading, or its queue entry was cleared: nothing to try again
        case Repo.get(Library.Audiobook, audiobook.id) do
          nil -> File.rm(output_path(audiobook))
          audiobook -> Library.update_audiobook(audiobook, %{status: :failed})
        end

        {:discard, :resource_not_found}
    end
  end

  defp record_failure(queue_item, audiobook, reason) do
    # Increment attempts
    updated_attempts = queue_item.attempts + 1
    error_message = format_error_message(reason)

    if updated_attempts >= queue_item.max_attempts do
      # Max attempts reached, mark as failed
      Logger.error(
        "Audiobook #{audiobook.id} failed after #{updated_attempts} attempts: #{error_message}"
      )

      Downloads.update_queue_item(queue_item, %{
        status: :failed,
        attempts: updated_attempts,
        error_message: error_message
      })

      Library.update_audiobook(audiobook, %{status: :failed})

      broadcast_progress(audiobook.id, :failed, 0)

      {:error, reason}
    else
      # Retry
      Logger.warning(
        "Audiobook #{audiobook.id} failed (attempt #{updated_attempts}/#{queue_item.max_attempts}): #{error_message}, retrying..."
      )

      Downloads.update_queue_item(queue_item, %{attempts: updated_attempts})
      {:error, reason}
    end
  end

  defp broadcast_progress(audiobook_id, status, progress) do
    Phoenix.PubSub.broadcast(
      Ohdio.PubSub,
      "downloads",
      {:download_progress, %{audiobook_id: audiobook_id, status: status, progress: progress}}
    )
  end

  defp validate_download_prerequisites(download_dir) do
    with :ok <- ensure_directory_exists(download_dir),
         :ok <- check_directory_writable(download_dir),
         :ok <- check_disk_space(download_dir) do
      :ok
    end
  end

  defp ensure_directory_exists(dir) do
    case File.mkdir_p(dir) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.error("Failed to create download directory #{dir}: #{inspect(reason)}")
        {:error, {:directory_creation_failed, reason}}
    end
  end

  defp check_directory_writable(dir) do
    test_file = Path.join(dir, ".write_test_#{:os.system_time(:millisecond)}")

    case File.write(test_file, "test") do
      :ok ->
        File.rm(test_file)
        :ok

      {:error, reason} ->
        Logger.error("Download directory #{dir} is not writable: #{inspect(reason)}")
        {:error, {:directory_not_writable, reason}}
    end
  end

  defp check_disk_space(dir) do
    # Get available disk space (in bytes)
    case get_available_disk_space(dir) do
      {:ok, available_bytes} ->
        # Require configured minimum free space
        min_space_mb = min_disk_space_mb()
        min_required = min_space_mb * 1024 * 1024

        if available_bytes >= min_required do
          :ok
        else
          available_mb = div(available_bytes, 1024 * 1024)

          Logger.error(
            "Insufficient disk space: #{available_mb}MB available, need at least #{min_space_mb}MB"
          )

          {:error, {:insufficient_disk_space, available_mb}}
        end

      {:error, reason} ->
        Logger.warning("Could not check disk space: #{inspect(reason)}, proceeding anyway")
        :ok
    end
  end

  defp get_available_disk_space(dir) do
    case System.cmd("df", ["-k", dir]) do
      {output, 0} ->
        # Parse df output to get available space
        lines = String.split(output, "\n", trim: true)

        if length(lines) >= 2 do
          # Second line contains the stats
          stats = lines |> Enum.at(1) |> String.split() |> Enum.filter(&(&1 != ""))
          # Available space is typically the 4th column (in KB)
          available_kb = stats |> Enum.at(3) |> String.to_integer()
          {:ok, available_kb * 1024}
        else
          {:error, :parse_error}
        end

      {_error, _code} ->
        {:error, :command_failed}
    end
  rescue
    _ -> {:error, :unexpected_error}
  end

  defp format_error_message(error) do
    case error do
      {:directory_creation_failed, reason} ->
        "Failed to create download directory: #{inspect(reason)}"

      {:directory_not_writable, reason} ->
        "Download directory is not writable: #{inspect(reason)}"

      {:insufficient_disk_space, available_mb} ->
        "Insufficient disk space: only #{available_mb}MB available, need at least #{min_disk_space_mb()}MB"

      :playlist_extraction_failed ->
        "Failed to extract media URL from OHdio page"

      :page_fetch_failed ->
        "Failed to fetch OHdio page for playlist extraction"

      :invalid_arguments ->
        "Invalid arguments provided to download command"

      :file_not_found ->
        "Downloaded file not found after completion"

      :download_failed ->
        "Download command failed - possible reasons: invalid URL, region lock, premium content, or network issue"

      :download_error ->
        "Unexpected error during download"

      :metadata_embed_failed ->
        "FFmpeg failed to embed metadata"

      :metadata_embed_error ->
        "Unexpected error while embedding metadata"

      :directory_read_error ->
        "Failed to read download directory after completion"

      :spotify_download_failed ->
        "The song could not be downloaded from YouTube Music, or has no match there"

      :record_update_failed ->
        "Failed to update database records after successful download"

      _ ->
        "Unknown error: #{inspect(error)}"
    end
  end
end
