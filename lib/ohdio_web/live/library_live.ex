defmodule OhdioWeb.LibraryLive do
  use OhdioWeb, :live_view

  import OhdioWeb.LibraryComponents

  alias Ohdio.Library.Overview
  alias OhdioWeb.LibraryList

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Library", view_mode: "grid")
     |> LibraryList.mount({:inserted_at, :desc})}
  end

  @impl Phoenix.LiveView
  def handle_params(params, _uri, socket),
    do: {:noreply, LibraryList.handle_params(socket, params, ~p"/library")}

  # What is downloaded shows playlists as cards. Another filter or a search shows the items
  # themselves, because the ones it looks for are often inside a playlist
  def load(socket) do
    opts = socket.assigns.opts
    overview = Overview.load()
    searching? = String.trim(opts[:search]) != ""

    {cards, entries} =
      cond do
        opts[:filter] == :ready and not searching? ->
          cards = Overview.cards(overview, opts)
          {cards, for({:entry, entry} <- cards, do: entry)}

        searching? and opts[:filter] == :ready ->
          entries = Overview.entries(overview, opts)

          collections =
            overview
            |> Overview.matching_collections(opts[:search])
            |> Enum.filter(&(&1.counts.ready > 0))

          {Enum.map(collections, &{:collection, &1}) ++ Enum.map(entries, &{:entry, &1}), entries}

        true ->
          entries = Overview.entries(overview, opts)
          {Enum.map(entries, &{:entry, &1}), entries}
      end

    socket
    |> assign(
      cards: cards,
      counts: overview.counts,
      grid?: opts[:filter] == :ready and not searching?
    )
    |> LibraryList.show(entries)
  end

  @impl Phoenix.LiveView
  def handle_event("toggle_view", _params, socket) do
    view_mode = if socket.assigns.view_mode == "grid", do: "list", else: "grid"

    {:noreply,
     socket
     |> assign(:view_mode, view_mode)
     |> push_event("save_view_mode", %{view_mode: view_mode})}
  end

  def handle_event("set_view_mode", %{"view_mode" => view_mode}, socket)
      when view_mode in ["grid", "list"],
      do: {:noreply, assign(socket, :view_mode, view_mode)}

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="space-y-4" id="library-container" phx-hook="ViewMode">
        <.toolbar opts={@opts} counts={@counts}>
          <button
            :if={@grid?}
            phx-click="toggle_view"
            class="btn btn-sm btn-square"
            aria-label={if @view_mode == "grid", do: "Show as a list", else: "Show as a grid"}
            title={if @view_mode == "grid", do: "Show as a list", else: "Show as a grid"}
          >
            <.icon
              name={if @view_mode == "grid", do: "hero-bars-3", else: "hero-squares-2x2"}
              class="size-4"
            />
          </button>
        </.toolbar>
        <.selection_bar shown={@shown} selected={@selected} />

        <.empty :if={@cards == []} />
        <div
          :if={@cards != [] && @grid? && @view_mode == "grid"}
          class="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-6 gap-4"
        >
          <%= for card <- @cards do %>
            <%= case card do %>
              <% {:collection, item} -> %>
                <.collection_card item={item} />
              <% {:entry, entry} -> %>
                <.item_card entry={entry} selected={entry.audiobook.id in @selected} />
            <% end %>
          <% end %>
        </div>
        <ul
          :if={@cards != [] && !(@grid? && @view_mode == "grid")}
          class="divide-y divide-base-300 rounded-lg border border-base-300"
        >
          <%= for card <- @cards do %>
            <%= case card do %>
              <% {:collection, item} -> %>
                <.collection_row item={item} />
              <% {:entry, entry} -> %>
                <.item_row entry={entry} selected={entry.audiobook.id in @selected} />
            <% end %>
          <% end %>
        </ul>

        <.details :if={@details} entry={@details} />
      </div>
    </Layouts.app>
    """
  end
end
