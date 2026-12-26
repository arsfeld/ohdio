defmodule Ohdio.Library.Overview do
  @moduledoc """
  The state of everything in the library: what is ready, downloading, lost or failed.

  Loads it all and filters in memory, which is fast enough for thousands of items and
  allows searching without regard to accents, which SQLite cannot do.
  """

  import Ecto.Query, warn: false

  alias Ohdio.Library.{Audiobook, Collection, CollectionItem}
  alias Ohdio.Repo

  # The largest SQLite can look up
  @max_id 9_223_372_036_854_775_807

  @states [:active, :ready, :missing, :failed]

  defstruct entries: [], collections: [], counts: %{}

  @doc "The states an item can be in, by precedence."
  def states, do: @states

  @doc "Loads the whole library."
  def load do
    links = Repo.all(from i in CollectionItem, order_by: [i.position, i.id])
    collections = Repo.all(from c in Collection, order_by: c.id)
    entries = load_entries(Audiobook, links, collections)
    by_id = Map.new(entries, &{&1.audiobook.id, &1})
    links_by_collection = Enum.group_by(links, & &1.collection_id, & &1.audiobook_id)

    %__MODULE__{
      entries: entries,
      counts: count(entries),
      collections:
        for collection <- collections do
          ids = Map.get(links_by_collection, collection.id, [])
          # An item added since the links were read is not there yet
          songs = ids |> Enum.map(&by_id[&1]) |> Enum.reject(&is_nil/1)
          %{collection: collection, counts: count(songs)}
        end
    }
  end

  @doc """
  Loads one collection, with its entries in the collection's order.

  The entries' `collections` are the other ones they are in.
  """
  def load_collection(id) do
    with {id, ""} when id <= @max_id <- Integer.parse(to_string(id)),
         %Collection{} = collection <- Repo.get(Collection, id) do
      ids = from i in CollectionItem, where: i.collection_id == ^id, select: i.audiobook_id
      links = Repo.all(from i in CollectionItem, where: i.audiobook_id in subquery(ids))
      collections = Repo.all(Collection)

      positions =
        for link <- links, link.collection_id == id, into: %{} do
          {link.audiobook_id, {link.position, link.id}}
        end

      entries =
        from(a in Audiobook, where: a.id in subquery(ids))
        |> load_entries(Enum.reject(links, &(&1.collection_id == id)), collections)
        |> Enum.filter(&Map.has_key?(positions, &1.audiobook.id))
        |> Enum.sort_by(&positions[&1.audiobook.id])
        |> Enum.map(&%{&1 | position: elem(positions[&1.audiobook.id], 0)})

      {:ok, collection, %__MODULE__{entries: entries, counts: count(entries)}}
    else
      _ -> :error
    end
  end

  @doc """
  The entries that match, in their own order unless sorted.

  Options: `:filter` (a state or `:all`), `:search`, `:sort_by` (`:title`, `:author` or
  `:inserted_at`) and `:sort_order`.
  """
  def entries(%__MODULE__{entries: entries}, opts) do
    filter = Keyword.get(opts, :filter, :all)
    search = fold(opts[:search])

    entries
    |> Enum.filter(&(filter == :all or &1.state == filter))
    |> Enum.filter(&matches?(&1, search))
    |> sort(opts, & &1.audiobook)
  end

  @doc """
  The collections and the entries that are in none, sorted together.

  Takes the options of `entries/2`, without `:search`. A collection matches the filter
  when one of its songs does.
  """
  def cards(%__MODULE__{} = overview, opts) do
    filter = Keyword.get(opts, :filter, :all)

    collections =
      for item <- overview.collections,
          filter == :all or item.counts[filter] > 0,
          do: {:collection, item}

    loose =
      for entry <- overview.entries,
          entry.collections == [],
          filter == :all or entry.state == filter,
          do: {:entry, entry}

    sort(collections ++ loose, opts, fn
      {:collection, %{collection: collection}} -> collection
      {:entry, entry} -> entry.audiobook
    end)
  end

  @doc "The collections whose title matches."
  def matching_collections(%__MODULE__{collections: collections}, search) do
    search = fold(search)
    Enum.filter(collections, &String.contains?(fold(&1.collection.title), search))
  end

  defp load_entries(query, links, collections) do
    titles = Map.new(collections, &{&1.id, &1.title})

    collections_of =
      Enum.group_by(
        links,
        & &1.audiobook_id,
        &%{id: &1.collection_id, title: titles[&1.collection_id]}
      )

    for audiobook <- Repo.all(from a in query, preload: :queue_items) do
      queue_item = List.first(audiobook.queue_items)

      %{
        audiobook: audiobook,
        state: state(audiobook, queue_item),
        error: queue_item && queue_item.error_message,
        collections: Map.get(collections_of, audiobook.id, []),
        position: nil
      }
    end
  end

  defp state(_audiobook, %{status: status}) when status in [:queued, :processing], do: :active

  defp state(%{status: :completed, file_path: path}, _queue_item),
    do: if(path && File.exists?(path), do: :ready, else: :missing)

  defp state(_audiobook, _queue_item), do: :failed

  defp count(entries) do
    @states
    |> Map.new(&{&1, 0})
    |> Map.merge(Enum.frequencies_by(entries, & &1.state))
    |> Map.put(:all, length(entries))
  end

  defp matches?(entry, search) do
    texts = [
      entry.audiobook.title,
      entry.audiobook.author | Enum.map(entry.collections, & &1.title)
    ]

    search == "" or Enum.any?(texts, &String.contains?(fold(&1), search))
  end

  defp sort(items, opts, record) do
    order = opts[:sort_order] || :asc

    case opts[:sort_by] do
      nil -> items
      :inserted_at -> Enum.sort_by(items, &record.(&1).inserted_at, {order, DateTime})
      :title -> Enum.sort_by(items, &fold(record.(&1).title), order)
      # Collections have no author and go by their title
      :author -> Enum.sort_by(items, &author(record.(&1)), order)
    end
  end

  defp author(%{author: author, title: title}), do: {fold(author), fold(title)}
  defp author(%{title: title}), do: {fold(title), ""}

  # Lower case without accents, for comparing
  defp fold(nil), do: ""

  defp fold(text) do
    text
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.downcase()
    |> String.trim()
  end
end
