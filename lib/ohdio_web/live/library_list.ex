defmodule OhdioWeb.LibraryList do
  @moduledoc """
  What the library and playlist pages share: filter, search and sort kept in the URL,
  a selection with its actions, and updates while downloads run.

  A page calls `mount/3`, calls `handle_params/3` with its own path, and defines `load/1`,
  which reads its data and ends with `show/2`.
  """

  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView

  alias Ohdio.{Downloads, Library}
  alias Ohdio.Library.Overview

  @refresh_ms 1000
  @sorts %{"title" => :title, "author" => :author, "inserted_at" => :inserted_at}
  @orders %{"asc" => :asc, "desc" => :desc}

  @doc "`default_sort` is `{field, order}`, or `{nil, :asc}` to keep the entries' own order."
  def mount(socket, default_sort) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Ohdio.PubSub, "queue_updates")
      Phoenix.PubSub.subscribe(Ohdio.PubSub, "downloads")
    end

    socket
    |> assign(
      default_sort: default_sort,
      selected: MapSet.new(),
      details: nil,
      refreshing: false
    )
    |> attach_hook(:library_list_events, :handle_event, &handle_event/3)
    |> attach_hook(:library_list_info, :handle_info, &handle_info/2)
  end

  @doc """
  Reads the filter, search and sort from the URL; unknown values count as absent.

  Without a filter, only what has a file is shown.
  """
  def handle_params(socket, params, path) do
    {default_by, default_order} = socket.assigns.default_sort
    filters = Map.new(Overview.states(), &{to_string(&1), &1})
    sort_by = @sorts[params["sort"]]

    opts = [
      filter: Map.get(filters, params["filter"], :ready),
      search: if(is_binary(params["q"]), do: params["q"], else: ""),
      sort_by: sort_by || default_by,
      sort_order: if(sort_by, do: @orders[params["order"]] || :asc, else: default_order)
    ]

    socket |> assign(path: path, opts: opts) |> reload()
  end

  @doc "Shows the entries, and drops the ones that are no longer shown from the selection."
  def show(socket, entries) do
    ids = MapSet.new(entries, & &1.audiobook.id)
    details = socket.assigns.details

    assign(socket,
      shown: entries,
      selected: MapSet.intersection(socket.assigns.selected, ids),
      details: details && Enum.find(entries, &(&1.audiobook.id == details.audiobook.id))
    )
  end

  @doc "Queues entries that have no file, and says how many."
  def download_again(socket, entries) do
    queued =
      Enum.count(entries, fn entry ->
        # Existing files are left alone, so downloading a ready item would do nothing
        entry.state in [:missing, :failed] and
          match?({:ok, _}, Downloads.request_download(entry.audiobook))
      end)

    skipped = length(entries) - queued

    message =
      if skipped == 0,
        do: "#{queued} queued",
        else: "#{queued} queued, #{skipped} skipped (already downloaded or in the queue)"

    socket |> put_flash(:info, message) |> assign(selected: MapSet.new()) |> reload()
  end

  defp reload(socket), do: socket.view.load(socket)

  defp handle_event("filter", %{"filter" => filter}, socket),
    do: {:halt, patch(socket, filter: filter)}

  defp handle_event("search", %{"search" => search}, socket),
    do: {:halt, patch(socket, [search: search], replace: true)}

  # The entries' own order goes one way only
  defp handle_event("sort", %{"by" => "position"}, socket),
    do: {:halt, patch(socket, sort_by: nil, sort_order: :asc)}

  defp handle_event("sort", %{"by" => by}, socket) do
    opts = socket.assigns.opts
    same? = to_string(opts[:sort_by]) == by
    order = if same? and opts[:sort_order] == :asc, do: :desc, else: :asc
    {:halt, patch(socket, sort_by: by, sort_order: order)}
  end

  defp handle_event("toggle_selection", %{"id" => id}, socket) do
    selected = socket.assigns.selected

    selected =
      case Enum.find(socket.assigns.shown, &(to_string(&1.audiobook.id) == id)) do
        nil ->
          selected

        %{audiobook: %{id: id}} ->
          if id in selected, do: MapSet.delete(selected, id), else: MapSet.put(selected, id)
      end

    {:halt, assign(socket, selected: selected)}
  end

  defp handle_event("select_all", _params, socket),
    do: {:halt, assign(socket, selected: MapSet.new(socket.assigns.shown, & &1.audiobook.id))}

  defp handle_event("select_none", _params, socket),
    do: {:halt, assign(socket, selected: MapSet.new())}

  defp handle_event("download_selected", _params, socket),
    do: {:halt, download_again(socket, selected_entries(socket))}

  defp handle_event("delete_selected", _params, socket),
    do: {:halt, delete(socket, MapSet.to_list(socket.assigns.selected))}

  defp handle_event("show_details", %{"id" => id}, socket) do
    entry = Enum.find(socket.assigns.shown, &(to_string(&1.audiobook.id) == id))
    {:halt, assign(socket, details: entry)}
  end

  defp handle_event("close_details", _params, socket),
    do: {:halt, assign(socket, details: nil)}

  defp handle_event("delete_shown", _params, %{assigns: %{details: %{} = entry}} = socket),
    do: {:halt, socket |> assign(details: nil) |> delete([entry.audiobook.id])}

  defp handle_event(_event, _params, socket), do: {:cont, socket}

  # Downloads report often, and each report means reading everything again
  defp handle_info({event, _data}, socket) when event in [:queue_updated, :download_progress] do
    unless socket.assigns.refreshing, do: Process.send_after(self(), :refresh, @refresh_ms)
    {:halt, assign(socket, refreshing: true)}
  end

  defp handle_info(:refresh, socket),
    do: {:halt, socket |> assign(refreshing: false) |> reload()}

  defp handle_info(_message, socket), do: {:cont, socket}

  defp delete(socket, ids) do
    {:ok, count} = Library.delete_items(ids)
    socket |> put_flash(:info, "#{count} deleted") |> reload()
  end

  defp selected_entries(socket),
    do: Enum.filter(socket.assigns.shown, &(&1.audiobook.id in socket.assigns.selected))

  defp patch(socket, changes, patch_opts \\ []) do
    opts = Keyword.merge(socket.assigns.opts, changes)
    sort = {opts[:sort_by], opts[:sort_order]}

    params =
      %{"filter" => to_string(opts[:filter]), "q" => opts[:search]}
      |> Map.reject(fn {_, value} -> value in ["", "ready"] end)
      |> then(fn params ->
        if sort == socket.assigns.default_sort,
          do: params,
          else: Map.merge(params, %{"sort" => opts[:sort_by], "order" => opts[:sort_order]})
      end)

    query = if params == %{}, do: "", else: "?" <> URI.encode_query(params)
    push_patch(socket, [to: socket.assigns.path <> query] ++ patch_opts)
  end
end
