defmodule OhdioWeb.LibraryLiveTest do
  use OhdioWeb.ConnCase
  use Oban.Testing, repo: Ohdio.Repo

  import Phoenix.LiveViewTest
  import Ohdio.{DownloadsFixtures, LibraryFixtures}

  alias Ohdio.{Downloads, Library}
  alias Ohdio.Library.Audiobook

  @moduletag :tmp_dir

  defp ready(dir, attrs \\ %{}) do
    path = Path.join(dir, "#{System.unique_integer([:positive])}.mp3")
    File.write!(path, "x")
    audiobook_fixture(Map.merge(%{status: :completed, file_path: path}, attrs))
  end

  defp count, do: Ohdio.Repo.aggregate(Audiobook, :count)

  test "a playlist is one card with its progress, beside the books", %{conn: conn, tmp_dir: dir} do
    songs = [ready(dir, %{title: "Song 1"}), audiobook_fixture(%{title: "Song 2"})]
    collection = collection_fixture(%{title: "Lullabies"}, songs)
    book = ready(dir, %{title: "Book"})

    {:ok, view, _html} = live(conn, ~p"/library")

    card = view |> element("#collection-#{collection.id}") |> render()
    assert card =~ "Lullabies"
    assert card =~ "1 of 2 downloaded, 1 failed"
    assert has_element?(view, "#item-#{book.id}", "Book")
    refute render(view) =~ "Song 1"
  end

  test "opens on what has a file, and nothing else", %{conn: conn, tmp_dir: dir} do
    ready(dir, %{title: "Fine"})
    audiobook_fixture(%{title: "Broken"})
    audiobook_fixture(%{title: "Lost", status: :completed})
    active = audiobook_fixture(%{title: "Coming"})
    queue_item_fixture(%{audiobook_id: active.id})
    empty = collection_fixture(%{title: "Hopeless"}, [audiobook_fixture()])

    for path <- [~p"/library", ~p"/library?filter=all", ~p"/library?q=e"] do
      {:ok, view, html} = live(conn, path)
      assert html =~ "Fine"
      for title <- ["Broken", "Lost", "Coming"], do: refute(html =~ title)
      refute has_element?(view, "#collection-#{empty.id}")
      refute has_element?(view, "#filter-all")
      assert has_element?(view, "#filter-ready[aria-pressed=true]", "1")
    end
  end

  test "the filters show their counts, and matching songs with playlist and error", ctx do
    song = audiobook_fixture(%{title: "Broken", status: :failed})
    queue_item_fixture(%{audiobook_id: song.id, status: :failed, error_message: "no match"})
    collection_fixture(%{title: "Lullabies"}, [song, ready(ctx.tmp_dir, %{title: "Fine"})])
    audiobook_fixture(%{title: "Lost", status: :completed})

    {:ok, view, _html} = live(ctx.conn, ~p"/library")
    assert has_element?(view, "#filter-ready", "1")
    assert has_element?(view, "#filter-missing", "1")

    view |> element("#filter-failed", "1") |> render_click()
    assert_patch(view, ~p"/library?filter=failed")

    row = view |> element("#item-#{song.id}") |> render()
    for text <- ["Broken", "Lullabies", "no match"], do: assert(row =~ text)
    refute render(view) =~ "Fine"
    refute render(view) =~ "Lost"
  end

  test "searching ignores accents, and finds songs and playlists", ctx do
    %{conn: conn, tmp_dir: dir} = ctx
    ready(dir, %{title: "Un chant de Noël"})
    song = ready(dir, %{title: "Sleep"})
    collection = collection_fixture(%{title: "Noëls"}, [song])
    ready(dir, %{title: "Other"})

    {:ok, view, _html} = live(conn, ~p"/library")
    view |> form("#search-form", %{search: "noel"}) |> render_change()
    assert_patch(view, ~p"/library?q=noel")

    html = render(view)
    assert html =~ "Un chant de Noël"
    assert html =~ "Sleep"
    assert has_element?(view, "#collection-#{collection.id}")
    refute html =~ "Other"
  end

  test "sorting is kept in the URL and turns around on a second click", ctx do
    %{conn: conn, tmp_dir: dir} = ctx
    for title <- ["Beta", "Alpha"], do: ready(dir, %{title: title})
    {:ok, view, _html} = live(conn, ~p"/library")

    view |> element("#sort-title") |> render_click()
    assert_patch(view, ~p"/library?order=asc&sort=title")
    assert render(view) =~ ~r/Alpha.*Beta/s

    view |> element("#sort-title") |> render_click()
    assert_patch(view, ~p"/library?order=desc&sort=title")
    assert render(view) =~ ~r/Beta.*Alpha/s
  end

  test "unknown parameters are ignored", %{conn: conn, tmp_dir: dir} do
    ready(dir, %{title: "Book"})
    {:ok, _view, html} = live(conn, ~p"/library?filter=nope&sort=nope&order=nope")
    assert html =~ "Book"
  end

  test "an empty library says so", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/library")
    assert html =~ "Nothing here"
  end

  describe "selection" do
    test "downloads all shown items again, skipping what is already queued", %{conn: conn} do
      failed = for _ <- 1..3, do: audiobook_fixture()
      {:ok, view, _html} = live(conn, ~p"/library?filter=failed")

      view |> element("#select-all") |> render_click()
      # One is queued elsewhere after the page was loaded
      {:ok, _} = Downloads.request_download(hd(failed))
      html = view |> element("#download-selected") |> render_click()

      assert html =~ "2 queued, 1 skipped (already downloaded or in the queue)"
      assert length(all_enqueued(worker: Ohdio.Workers.MetadataExtractWorker)) == 3
      refute has_element?(view, "#delete-selected")
    end

    test "deletes the selected items and their files", %{conn: conn, tmp_dir: dir} do
      [gone, kept] = for title <- ["Gone", "Kept"], do: ready(dir, %{title: title})
      {:ok, view, _html} = live(conn, ~p"/library")

      view |> element("#select-#{gone.id}") |> render_click()
      html = view |> element("#delete-selected") |> render_click()

      assert html =~ "1 deleted"
      refute has_element?(view, "#item-#{gone.id}")
      refute File.exists?(gone.file_path)
      assert File.exists?(kept.file_path)
    end

    test "does not reach items that a filter hides", %{conn: conn, tmp_dir: dir} do
      book = ready(dir)
      audiobook_fixture()
      {:ok, view, _html} = live(conn, ~p"/library")

      view |> element("#select-#{book.id}") |> render_click()
      view |> element("#filter-failed") |> render_click()
      refute has_element?(view, "#delete-selected")
      render_click(view, "delete_selected")

      assert count() == 2
    end

    test "select all leaves out the songs behind a playlist card", ctx do
      %{conn: conn, tmp_dir: dir} = ctx
      collection_fixture([ready(dir)])
      book = ready(dir)
      {:ok, view, _html} = live(conn, ~p"/library")

      view |> element("#select-all") |> render_click()
      view |> element("#delete-selected") |> render_click()

      assert count() == 1
      assert_raise Ecto.NoResultsError, fn -> Library.get_audiobook!(book.id) end
    end
  end

  test "a finished download appears, and the selection stays", %{conn: conn, tmp_dir: dir} do
    book = ready(dir)
    audiobook = audiobook_fixture()
    item = queue_item_fixture(%{audiobook_id: audiobook.id})
    {:ok, view, _html} = live(conn, ~p"/library")
    refute has_element?(view, "#item-#{audiobook.id}")
    view |> element("#select-#{book.id}") |> render_click()

    path = Path.join(dir, "a.mp3")
    File.write!(path, "x")
    {:ok, _} = Ohdio.Workers.DownloadWorker.finish(item, audiobook, path)
    # The page waits a second to collect updates
    send(view.pid, :refresh)

    assert has_element?(view, "#item-#{audiobook.id}")
    assert has_element?(view, "#delete-selected")
  end

  test "details open and close, and hold the file", %{conn: conn, tmp_dir: dir} do
    book = ready(dir, %{narrator: "Someone"})
    {:ok, view, _html} = live(conn, ~p"/library")

    assert view |> element("#item-#{book.id} [phx-click=show_details]") |> render_click() =~
             "Narrated by"

    assert has_element?(view, "#details audio")
    render_click(view, "close_details")
    refute has_element?(view, "#details")
  end

  test "the list view shows the same cards", %{conn: conn, tmp_dir: dir} do
    collection = collection_fixture([ready(dir)])
    book = ready(dir)
    {:ok, view, _html} = live(conn, ~p"/library")
    render_click(view, "set_view_mode", %{"view_mode" => "list"})

    assert has_element?(view, "#collection-#{collection.id}")
    assert has_element?(view, "#item-#{book.id}")
  end
end
