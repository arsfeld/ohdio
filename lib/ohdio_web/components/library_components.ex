defmodule OhdioWeb.LibraryComponents do
  @moduledoc "What the library and playlist pages show. Events go to `OhdioWeb.LibraryList`."
  use OhdioWeb, :html

  @labels [
    ready: "Downloaded",
    active: "Downloading",
    failed: "Failed",
    missing: "File missing"
  ]

  @doc "Search, sort and filters."
  attr :opts, :list, required: true
  attr :counts, :map, required: true
  attr :ordered, :boolean, default: false, doc: "whether the items have an order of their own"
  slot :inner_block, doc: "more controls for the first row"

  def toolbar(assigns) do
    sorts = [inserted_at: "Date", title: "Title", author: "Artist"]
    sorts = if assigns.ordered, do: [{:position, "Order"} | sorts], else: sorts
    assigns = assign(assigns, labels: @labels, sorts: sorts)

    ~H"""
    <div class="space-y-3">
      <div class="flex items-center gap-2 flex-wrap">
        <.form
          for={%{}}
          id="search-form"
          phx-change="search"
          phx-submit="search"
          class="flex-1 min-w-48"
        >
          <input
            type="search"
            name="search"
            value={@opts[:search]}
            placeholder="Search titles, artists and playlists"
            aria-label="Search"
            autocomplete="off"
            phx-debounce="200"
            class="input input-sm w-full"
          />
        </.form>
        <div class="join">
          <button
            :for={{by, label} <- @sorts}
            id={"sort-#{by}"}
            phx-click="sort"
            phx-value-by={by}
            class={["join-item btn btn-sm", sorted_by?(@opts, by) && "btn-active"]}
          >
            {label}
            <.icon
              :if={@opts[:sort_by] == by}
              name={if @opts[:sort_order] == :asc, do: "hero-chevron-up", else: "hero-chevron-down"}
              class="size-3"
            />
          </button>
        </div>
        {render_slot(@inner_block)}
      </div>
      <div class="flex gap-2 flex-wrap">
        <button
          :for={{filter, label} <- @labels}
          id={"filter-#{filter}"}
          phx-click="filter"
          phx-value-filter={filter}
          aria-pressed={to_string(@opts[:filter] == filter)}
          class={["btn btn-sm", if(@opts[:filter] == filter, do: "btn-primary", else: "btn-ghost")]}
        >
          {label} <span class="opacity-60 tabular-nums">{@counts[filter]}</span>
        </button>
      </div>
    </div>
    """
  end

  @doc "Select all, and what can be done with the selection."
  attr :shown, :list, required: true
  attr :selected, :any, required: true

  def selection_bar(assigns) do
    assigns = assign(assigns, :count, MapSet.size(assigns.selected))

    ~H"""
    <div :if={@shown != []} class="flex items-center gap-2 flex-wrap min-h-8 text-sm">
      <button :if={@count == 0} id="select-all" phx-click="select_all" class="btn btn-xs btn-ghost">
        Select all {length(@shown)}
      </button>
      <%= if @count > 0 do %>
        <span class="tabular-nums">{@count} selected</span>
        <button id="download-selected" phx-click="download_selected" class="btn btn-xs">
          Download again
        </button>
        <button
          id="delete-selected"
          phx-click="delete_selected"
          data-confirm={"Delete #{ngettext("1 item and its file", "%{count} items and their files", @count)}?"}
          class="btn btn-xs btn-error btn-outline"
        >
          Delete
        </button>
        <button
          :if={@count < length(@shown)}
          id="select-all"
          phx-click="select_all"
          class="btn btn-xs btn-ghost"
        >
          Select all {length(@shown)}
        </button>
        <button id="select-none" phx-click="select_none" class="btn btn-xs btn-ghost">Clear</button>
      <% end %>
    </div>
    """
  end

  @doc "One item in a list, with the playlists it is in."
  attr :entry, :map, required: true
  attr :selected, :boolean, required: true

  def item_row(assigns) do
    ~H"""
    <li id={"item-#{@entry.audiobook.id}"} class="flex items-center gap-3 px-3 py-2">
      <.select_box entry={@entry} selected={@selected} />
      <span
        :if={@entry.position}
        class="w-8 shrink-0 text-right text-sm tabular-nums text-base-content/60"
      >
        {@entry.position}
      </span>
      <.cover url={@entry.audiobook.cover_image_url} class="size-10 shrink-0 rounded" />
      <div class="min-w-0 flex-1">
        <button
          phx-click="show_details"
          phx-value-id={@entry.audiobook.id}
          class="block max-w-full truncate text-left font-medium hover:underline cursor-pointer"
        >
          {@entry.audiobook.title}
        </button>
        <p class="truncate text-sm text-base-content/60">
          {@entry.audiobook.author}
          <span :for={collection <- @entry.collections}>
            · <.link
              navigate={~p"/library/collections/#{collection.id}"}
              class="hover:underline"
              phx-no-format
            >{collection.title}</.link>
          </span>
        </p>
        <p :if={@entry.state == :failed && @entry.error} class="text-sm text-error">
          {@entry.error}
        </p>
        <%!-- Beside the title there is no room for it on a phone --%>
        <div class="sm:hidden"><.state_badge state={@entry.state} /></div>
      </div>
      <div class="hidden sm:block"><.state_badge state={@entry.state} /></div>
      <span class="hidden sm:block w-14 text-right text-sm tabular-nums text-base-content/60">
        {format_duration(@entry.audiobook.duration)}
      </span>
      <.file_link entry={@entry} />
    </li>
    """
  end

  @doc "One item in the grid."
  attr :entry, :map, required: true
  attr :selected, :boolean, required: true

  def item_card(assigns) do
    ~H"""
    <div id={"item-#{@entry.audiobook.id}"} class="relative min-w-0">
      <div class="absolute left-2 top-2 z-10">
        <.select_box entry={@entry} selected={@selected} />
      </div>
      <button
        phx-click="show_details"
        phx-value-id={@entry.audiobook.id}
        class="block w-full text-left cursor-pointer"
      >
        <.cover url={@entry.audiobook.cover_image_url} class="aspect-square w-full rounded-lg" />
        <p class="mt-2 line-clamp-2 text-sm font-medium">{@entry.audiobook.title}</p>
        <p class="truncate text-xs text-base-content/60">{@entry.audiobook.author}</p>
      </button>
      <.state_badge state={@entry.state} />
    </div>
    """
  end

  @doc "One playlist in the grid."
  attr :item, :map, required: true

  def collection_card(assigns) do
    ~H"""
    <.link
      id={"collection-#{@item.collection.id}"}
      navigate={~p"/library/collections/#{@item.collection.id}"}
      class="block min-w-0"
    >
      <div class="relative">
        <.cover url={@item.collection.cover_image_url} class="aspect-square w-full rounded-lg" />
        <span class="absolute right-2 bottom-2 badge badge-sm badge-neutral">
          <.icon name="hero-queue-list" class="size-3" /> {ngettext(
            "1 song",
            "%{count} songs",
            @item.counts.all
          )}
        </span>
      </div>
      <p class="mt-2 line-clamp-2 text-sm font-medium">{@item.collection.title}</p>
      <p class="text-xs text-base-content/60">{progress_text(@item.counts)}</p>
    </.link>
    """
  end

  @doc "One playlist in a list."
  attr :item, :map, required: true

  def collection_row(assigns) do
    ~H"""
    <li id={"collection-#{@item.collection.id}"} class="px-3 py-2">
      <.link
        navigate={~p"/library/collections/#{@item.collection.id}"}
        class="flex items-center gap-3 group"
      >
        <.icon name="hero-queue-list" class="size-5 shrink-0 text-base-content/60" />
        <.cover url={@item.collection.cover_image_url} class="size-10 shrink-0 rounded" />
        <span class="min-w-0 flex-1">
          <span class="block truncate font-medium group-hover:underline">
            {@item.collection.title}
          </span>
          <span class="block text-sm text-base-content/60">{progress_text(@item.counts)}</span>
        </span>
        <.icon name="hero-chevron-right" class="size-4 shrink-0 text-base-content/60" />
      </.link>
    </li>
    """
  end

  @doc "The pop-up with an item's details and player."
  attr :entry, :map, required: true

  def details(assigns) do
    ~H"""
    <div id="details" class="modal modal-open" phx-window-keydown="close_details" phx-key="Escape">
      <div class="modal-box max-w-2xl" phx-click-away="close_details">
        <button
          phx-click="close_details"
          aria-label="Close"
          class="btn btn-sm btn-circle btn-ghost absolute right-2 top-2"
        >
          <.icon name="hero-x-mark" class="size-5" />
        </button>
        <div class="flex gap-4">
          <.cover url={@entry.audiobook.cover_image_url} class="size-32 shrink-0 rounded-lg" />
          <div class="min-w-0 space-y-1 pr-6">
            <h2 class="text-lg font-bold">{@entry.audiobook.title}</h2>
            <p class="text-sm text-base-content/60">{@entry.audiobook.author}</p>
            <p :if={@entry.audiobook.narrator} class="text-sm text-base-content/60">
              Narrated by {@entry.audiobook.narrator}
            </p>
            <p class="text-sm text-base-content/60">
              {[
                format_duration(@entry.audiobook.duration),
                format_file_size(@entry.audiobook.file_size)
              ]
              |> Enum.reject(&is_nil/1)
              |> Enum.join(" · ")}
            </p>
            <.state_badge state={@entry.state} />
            <p :if={@entry.state == :failed && @entry.error} class="text-sm text-error">
              {@entry.error}
            </p>
          </div>
        </div>
        <audio
          :if={@entry.state == :ready}
          controls
          preload="none"
          class="mt-4 w-full"
          src={~p"/files/audio/#{@entry.audiobook.id}"}
        />
        <div class="modal-action">
          <a href={@entry.audiobook.url} target="_blank" rel="noreferrer" class="btn btn-sm btn-ghost">
            Open source page
          </a>
          <button
            phx-click="delete_shown"
            data-confirm="Delete this item and its file?"
            class="btn btn-sm btn-error btn-outline"
          >
            Delete
          </button>
        </div>
      </div>
    </div>
    """
  end

  @doc "Shown when nothing matches."
  def empty(assigns) do
    ~H"""
    <p class="py-16 text-center text-base-content/60">Nothing here</p>
    """
  end

  attr :url, :string, required: true
  attr :class, :string, required: true

  def cover(assigns) do
    ~H"""
    <img
      :if={@url}
      src={@url}
      alt=""
      loading="lazy"
      class={["bg-base-300 object-cover", @class]}
    />
    <div :if={!@url} class={["flex items-center justify-center bg-base-300", @class]}>
      <.icon name="hero-musical-note" class="size-1/3 text-base-content/30" />
    </div>
    """
  end

  @doc "For example \"204 of 211 downloaded, 7 failed\"."
  def progress_text(counts) do
    others =
      for {state, label} <- [active: "downloading", failed: "failed", missing: nil],
          count = counts[state],
          count > 0 do
        ", #{count} #{label || ngettext("file missing", "files missing", count)}"
      end

    "#{counts.ready} of #{counts.all} downloaded#{others}"
  end

  def format_duration(nil), do: nil

  def format_duration(seconds) do
    pad = &String.pad_leading(to_string(&1), 2, "0")
    {hours, minutes, seconds} = {div(seconds, 3600), rem(div(seconds, 60), 60), rem(seconds, 60)}

    if hours > 0,
      do: "#{hours}:#{pad.(minutes)}:#{pad.(seconds)}",
      else: "#{minutes}:#{pad.(seconds)}"
  end

  defp format_file_size(nil), do: nil
  defp format_file_size(bytes), do: "#{Float.round(bytes / 1_048_576, 1)} MB"

  defp sorted_by?(opts, :position), do: opts[:sort_by] == nil
  defp sorted_by?(opts, by), do: opts[:sort_by] == by

  defp select_box(assigns) do
    ~H"""
    <input
      type="checkbox"
      id={"select-#{@entry.audiobook.id}"}
      checked={@selected}
      phx-click="toggle_selection"
      phx-value-id={@entry.audiobook.id}
      aria-label={"Select #{@entry.audiobook.title}"}
      class="checkbox checkbox-sm shrink-0 bg-base-100"
    />
    """
  end

  # Ready is what everything should be, so it needs no badge
  defp state_badge(assigns) do
    ~H"""
    <span :if={@state == :active} class="badge badge-sm badge-info shrink-0">Downloading</span>
    <span :if={@state == :failed} class="badge badge-sm badge-error shrink-0">Failed</span>
    <span :if={@state == :missing} class="badge badge-sm badge-warning shrink-0">File missing</span>
    """
  end

  defp file_link(assigns) do
    ~H"""
    <a
      :if={@entry.state == :ready}
      href={~p"/files/audio/#{@entry.audiobook.id}"}
      download
      aria-label={"Download #{@entry.audiobook.title}"}
      title="Download file"
      class="btn btn-xs btn-ghost btn-square"
    >
      <.icon name="hero-arrow-down-tray" class="size-4" />
    </a>
    <span :if={@entry.state != :ready} class="hidden sm:block w-6 shrink-0"></span>
    """
  end
end
