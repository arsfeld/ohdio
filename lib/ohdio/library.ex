defmodule Ohdio.Library do
  @moduledoc """
  The Library context.
  """

  import Ecto.Query, warn: false
  alias Ohdio.Repo
  require Logger

  alias Ohdio.Library.Audiobook
  alias Ohdio.Library.CategoryScrape
  alias Ohdio.Library.Collection
  alias Ohdio.Library.CollectionItem
  alias Ohdio.Spotify

  @doc """
  Returns the list of audiobooks.

  ## Examples

      iex> list_audiobooks()
      [%Audiobook{}, ...]

  """
  def list_audiobooks do
    Repo.all(Audiobook)
  end

  @doc """
  Gets a single audiobook.

  Raises `Ecto.NoResultsError` if the Audiobook does not exist.

  ## Examples

      iex> get_audiobook!(123)
      %Audiobook{}

      iex> get_audiobook!(456)
      ** (Ecto.NoResultsError)

  """
  def get_audiobook!(id), do: Repo.get!(Audiobook, id)

  @doc """
  Creates a audiobook.

  ## Examples

      iex> create_audiobook(%{field: value})
      {:ok, %Audiobook{}}

      iex> create_audiobook(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_audiobook(attrs) do
    %Audiobook{}
    |> Audiobook.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a audiobook.

  ## Examples

      iex> update_audiobook(audiobook, %{field: new_value})
      {:ok, %Audiobook{}}

      iex> update_audiobook(audiobook, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_audiobook(%Audiobook{} = audiobook, attrs) do
    audiobook
    |> Audiobook.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a audiobook.

  ## Examples

      iex> delete_audiobook(audiobook)
      {:ok, %Audiobook{}}

      iex> delete_audiobook(audiobook)
      {:error, %Ecto.Changeset{}}

  """
  def delete_audiobook(%Audiobook{} = audiobook) do
    Repo.delete(audiobook)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking audiobook changes.

  ## Examples

      iex> change_audiobook(audiobook)
      %Ecto.Changeset{data: %Audiobook{}}

  """
  def change_audiobook(%Audiobook{} = audiobook, attrs \\ %{}) do
    Audiobook.changeset(audiobook, attrs)
  end

  # Collection functions

  @doc """
  Saves a playlist or album as listed by `priv/spotify.py`, with its songs in order.

  Importing a URL again adds and reorders songs, but never removes any. Returns the
  collection and its listed audiobooks; nothing is saved when one of them is invalid.
  """
  def import_collection(url, %{"name" => name, "songs" => songs} = listing) do
    url = Spotify.canonical_url(url)

    # Immediate, because SQLite refuses to let a transaction that began by reading write
    # after something else did, such as a download that finishes
    import = fn ->
      collection =
        (Repo.get_by(Collection, url: url) || %Collection{})
        |> Collection.changeset(%{
          title: name,
          url: url,
          cover_image_url: listing["cover_url"]
        })
        |> save!()

      audiobooks =
        songs
        |> Enum.uniq_by(& &1["url"])
        |> Enum.with_index(1)
        |> Enum.map(fn {song, position} ->
          audiobook = import_song!(song)

          Repo.insert!(
            %CollectionItem{
              collection_id: collection.id,
              audiobook_id: audiobook.id,
              position: position
            },
            on_conflict: [set: [position: position]],
            conflict_target: [:collection_id, :audiobook_id]
          )

          audiobook
        end)

      {collection, audiobooks}
    end

    result = Repo.transaction(import, mode: :immediate)

    with {:ok, {collection, audiobooks}} <- result, do: {:ok, collection, audiobooks}
  end

  @doc "How many songs `delete_collection/1` would delete, and how many it would keep."
  def collection_delete_counts(%Collection{} = collection) do
    delete = length(own_ids(collection))
    all = Repo.aggregate(where(CollectionItem, collection_id: ^collection.id), :count)
    %{delete: delete, keep: all - delete}
  end

  @doc """
  Deletes a collection with its songs and their files, except songs in other collections.
  """
  def delete_collection(%Collection{} = collection) do
    delete_with_files(own_ids(collection), fn ->
      Repo.delete_all(where(Collection, id: ^collection.id))
    end)
  end

  @doc "Deletes audiobooks with their queue items and files."
  def delete_items(ids), do: delete_with_files(ids, fn -> :ok end)

  # The audiobooks that are in this collection only
  defp own_ids(collection) do
    elsewhere = from i in CollectionItem, where: i.collection_id != ^collection.id

    Repo.all(
      from i in CollectionItem,
        where: i.collection_id == ^collection.id,
        where: i.audiobook_id not in subquery(select(elsewhere, [i], i.audiobook_id)),
        select: i.audiobook_id
    )
  end

  # Files go last: a row without its file can be downloaded again, but a file without
  # its row would never be found
  defp delete_with_files(ids, also) do
    {:ok, paths} =
      Repo.transaction(fn ->
        {_, paths} =
          Repo.delete_all(from a in Audiobook, where: a.id in ^ids, select: a.file_path)

        also.()
        paths
      end)

    in_use = Repo.all(from a in Audiobook, where: a.file_path in ^paths, select: a.file_path)

    for path <- Enum.uniq(paths) -- [nil | in_use] do
      case File.rm(path) do
        {:error, reason} when reason != :enoent ->
          Logger.error("Could not delete #{path}: #{:file.format_error(reason)}")

        _ ->
          :ok
      end
    end

    Phoenix.PubSub.broadcast(
      Ohdio.PubSub,
      "queue_updates",
      {:queue_updated, %{action: :bulk_delete, count: length(paths)}}
    )

    {:ok, length(paths)}
  end

  defp import_song!(song) do
    details = %{
      title: song["name"],
      author: song["artist"],
      url: song["url"],
      duration: song["duration"],
      cover_image_url: song["cover_url"],
      song: song
    }

    case Repo.get_by(Audiobook, url: Spotify.canonical_url(song["url"])) do
      nil ->
        Audiobook.changeset(%Audiobook{}, details)

      # Added on its own, but Spotify never told its details: it only has a placeholder title
      %{song: nil, status: status} = audiobook when status != :completed ->
        Audiobook.changeset(audiobook, details)

      audiobook ->
        Audiobook.changeset(audiobook, %{song: song})
    end
    |> save!()
  end

  defp save!(changeset) do
    case Repo.insert_or_update(changeset) do
      {:ok, record} -> record
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  # CategoryScrape functions

  @doc """
  Returns the list of active category scrapes (scraping or recently completed).

  ## Examples

      iex> list_active_category_scrapes()
      [%CategoryScrape{}, ...]

  """
  def list_active_category_scrapes do
    CategoryScrape
    |> where([cs], cs.status in [:scraping, :failed])
    |> order_by([cs], desc: cs.inserted_at)
    |> limit(10)
    |> Repo.all()
  end

  @doc """
  Gets a single category_scrape.

  Raises `Ecto.NoResultsError` if the CategoryScrape does not exist.

  ## Examples

      iex> get_category_scrape!(123)
      %CategoryScrape{}

      iex> get_category_scrape!(456)
      ** (Ecto.NoResultsError)

  """
  def get_category_scrape!(id), do: Repo.get!(CategoryScrape, id)

  @doc """
  Creates a category_scrape.

  ## Examples

      iex> create_category_scrape(%{field: value})
      {:ok, %CategoryScrape{}}

      iex> create_category_scrape(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_category_scrape(attrs) do
    %CategoryScrape{}
    |> CategoryScrape.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a category_scrape.

  ## Examples

      iex> update_category_scrape(category_scrape, %{field: new_value})
      {:ok, %CategoryScrape{}}

      iex> update_category_scrape(category_scrape, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_category_scrape(%CategoryScrape{} = category_scrape, attrs) do
    category_scrape
    |> CategoryScrape.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a category_scrape.

  ## Examples

      iex> delete_category_scrape(category_scrape)
      {:ok, %CategoryScrape{}}

      iex> delete_category_scrape(category_scrape)
      {:error, %Ecto.Changeset{}}

  """
  def delete_category_scrape(%CategoryScrape{} = category_scrape) do
    Repo.delete(category_scrape)
  end
end
