defmodule OhdioWeb.CollectionLive do
  @moduledoc "One playlist or album, with its songs in order."
  use OhdioWeb, :live_view

  import OhdioWeb.LibraryComponents

  alias Ohdio.Library
  alias Ohdio.Library.Overview
  alias OhdioWeb.LibraryList

  @impl Phoenix.LiveView
  def mount(%{"id" => id}, _session, socket),
    do: {:ok, socket |> assign(id: id) |> LibraryList.mount({nil, :asc})}

  @impl Phoenix.LiveView
  def handle_params(params, _uri, socket) do
    path = ~p"/library/collections/#{socket.assigns.id}"
    {:noreply, LibraryList.handle_params(socket, params, path)}
  end

  def load(socket) do
    case Overview.load_collection(socket.assigns.id) do
      {:ok, collection, overview} ->
        socket
        |> assign(
          page_title: collection.title,
          collection: collection,
          entries: overview.entries,
          counts: overview.counts,
          delete_counts: Library.collection_delete_counts(collection)
        )
        |> LibraryList.show(Overview.entries(overview, socket.assigns.opts))

      :error ->
        socket |> put_flash(:error, "Playlist not found") |> push_navigate(to: ~p"/library")
    end
  end

  @impl Phoenix.LiveView
  def handle_event("retry_failed", _params, socket), do: {:noreply, download(socket, :failed)}

  def handle_event("download_missing", _params, socket),
    do: {:noreply, download(socket, :missing)}

  def handle_event("delete_collection", _params, socket) do
    {:ok, count} = Library.delete_collection(socket.assigns.collection)

    {:noreply,
     socket
     |> put_flash(
       :info,
       "Playlist deleted with #{ngettext("1 song", "%{count} songs", count)}"
     )
     |> push_navigate(to: ~p"/library")}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # All of the playlist, whatever the filter shows
  defp download(socket, state) do
    entries = Enum.filter(socket.assigns.entries, &(&1.state == state))
    LibraryList.download_again(socket, entries)
  end

  defp delete_question(%{delete: delete, keep: keep}) do
    kept =
      if keep > 0 do
        " " <>
          ngettext(
            "1 song in another playlist is kept.",
            "%{count} songs in other playlists are kept.",
            keep
          )
      end

    songs = ngettext("1 song and its file", "%{count} songs and their files", delete)
    "Delete this playlist, #{songs}?#{kept}"
  end

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="space-y-4">
        <.link navigate={~p"/library"} class="btn btn-sm btn-ghost">
          <.icon name="hero-arrow-left" class="size-4" /> Library
        </.link>

        <div class="flex gap-4 sm:gap-6 items-start">
          <.cover
            url={@collection.cover_image_url}
            class="size-24 sm:size-40 shrink-0 rounded-lg"
          />
          <div class="min-w-0 space-y-2">
            <h1 class="text-xl sm:text-2xl font-bold">{@collection.title}</h1>
            <p class="text-sm text-base-content/60">{progress_text(@counts)}</p>
            <div class="flex gap-2 flex-wrap">
              <a
                :if={@counts.ready > 0}
                href={~p"/files/collections/#{@collection.id}/zip"}
                download
                class="btn btn-sm btn-primary"
              >
                <.icon name="hero-arrow-down-tray" class="size-4" />
                Download zip ({ngettext("1 song", "%{count} songs", @counts.ready)})
              </a>
              <button
                :if={@counts.failed > 0}
                id="retry-failed"
                phx-click="retry_failed"
                class="btn btn-sm"
              >
                Retry failed
              </button>
              <button
                :if={@counts.missing > 0}
                id="download-missing"
                phx-click="download_missing"
                class="btn btn-sm"
              >
                Download missing files
              </button>
              <a
                href={@collection.url}
                target="_blank"
                rel="noreferrer"
                class="btn btn-sm btn-ghost"
              >
                Open in Spotify
              </a>
              <button
                id="delete-collection"
                phx-click="delete_collection"
                data-confirm={delete_question(@delete_counts)}
                class="btn btn-sm btn-error btn-outline"
              >
                Delete playlist
              </button>
            </div>
          </div>
        </div>

        <.toolbar opts={@opts} counts={@counts} ordered />
        <.selection_bar shown={@shown} selected={@selected} />

        <.empty :if={@shown == []} />
        <ul
          :if={@shown != []}
          class="divide-y divide-base-300 rounded-lg border border-base-300"
        >
          <.item_row
            :for={entry <- @shown}
            entry={entry}
            selected={entry.audiobook.id in @selected}
          />
        </ul>

        <.details :if={@details} entry={@details} />
      </div>
    </Layouts.app>
    """
  end
end
