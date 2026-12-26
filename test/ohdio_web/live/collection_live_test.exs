defmodule OhdioWeb.CollectionLiveTest do
  use OhdioWeb.ConnCase
  use Oban.Testing, repo: Ohdio.Repo

  import Phoenix.LiveViewTest
  import Ohdio.{DownloadsFixtures, LibraryFixtures}

  alias Ohdio.Library
  alias Ohdio.Library.Audiobook
  alias Ohdio.Workers.{DownloadWorker, MetadataExtractWorker}

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    path = Path.join(dir, "ready.mp3")
    File.write!(path, "x")
    song = &%{"name" => &1, "url" => "https://open.spotify.com/track/#{&1}"}

    ready =
      audiobook_fixture(%{title: "Zzz", duration: 185, status: :completed, file_path: path})

    failed = audiobook_fixture(%{title: "Mmm", status: :failed, song: song.("m")})
    queue_item_fixture(%{audiobook_id: failed.id, status: :failed, error_message: "no match"})
    missing = audiobook_fixture(%{title: "Aaa", status: :completed, song: song.("a")})
    collection = collection_fixture(%{title: "Lullabies"}, [ready, failed, missing])

    %{collection: collection, ready: ready, failed: failed, missing: missing}
  end

  defp queued_ids do
    for job <- all_enqueued(worker: DownloadWorker), do: job.args["audiobook_id"]
  end

  # Two more songs with files, around the ones without
  defp add_ready(ctx, titles) do
    for {title, position} <- Enum.with_index(titles, 4) do
      path = Path.join(ctx.tmp_dir, "#{title}.mp3")
      File.write!(path, "x")
      song = audiobook_fixture(%{title: title, status: :completed, file_path: path})

      Ohdio.Repo.insert!(%Ohdio.Library.CollectionItem{
        collection_id: ctx.collection.id,
        audiobook_id: song.id,
        position: position
      })
    end
  end

  test "shows the songs that have a file, in the playlist's order", ctx do
    %{conn: conn, collection: collection} = ctx
    add_ready(ctx, ["Nnn", "Bbb"])
    {:ok, view, html} = live(conn, ~p"/library/collections/#{collection.id}")

    assert html =~ "Lullabies"
    assert html =~ "3 of 5 downloaded, 1 failed, 1 file missing"
    assert has_element?(view, "a[href='#{collection.url}']")
    assert html =~ ~r/Zzz.*Nnn.*Bbb/s
    assert has_element?(view, "#item-#{ctx.ready.id}", "3:05")
    refute has_element?(view, "#item-#{ctx.failed.id}")
    refute has_element?(view, "#item-#{ctx.missing.id}")

    view |> element("#filter-failed") |> render_click()
    assert has_element?(view, "#item-#{ctx.failed.id}", "no match")
    view |> element("#filter-missing") |> render_click()
    assert has_element?(view, "#item-#{ctx.missing.id}", "File missing")
  end

  test "retries only what failed, without asking Spotify", %{conn: conn} = ctx do
    {:ok, view, _html} = live(conn, ~p"/library/collections/#{ctx.collection.id}")

    assert view |> element("#retry-failed") |> render_click() =~ "1 queued"
    assert queued_ids() == [ctx.failed.id]
    refute has_element?(view, "#retry-failed")

    view |> element("#download-missing") |> render_click()
    assert Enum.sort(queued_ids()) == Enum.sort([ctx.failed.id, ctx.missing.id])
    refute has_element?(view, "#download-missing")
    refute_enqueued(worker: MetadataExtractWorker)
  end

  test "retries everything that failed, also what a filter hides", %{conn: conn} = ctx do
    {:ok, view, _html} =
      live(conn, ~p"/library/collections/#{ctx.collection.id}?filter=missing")

    view |> element("#retry-failed") |> render_click()
    assert queued_ids() == [ctx.failed.id]
  end

  test "filters, sorts, searches and deletes like the library", %{conn: conn} = ctx do
    add_ready(ctx, ["Nnn", "Bbb"])
    path = ~p"/library/collections/#{ctx.collection.id}"
    {:ok, view, _html} = live(conn, path)

    view |> element("#sort-title") |> render_click()
    assert_patch(view, path <> "?order=asc&sort=title")
    assert render(view) =~ ~r/Bbb.*Nnn.*Zzz/s

    view |> form("#search-form", %{search: "ZZ"}) |> render_change()
    refute render(view) =~ "Bbb"

    view |> element("#select-#{ctx.ready.id}") |> render_click()
    view |> element("#delete-selected") |> render_click()
    assert_raise Ecto.NoResultsError, fn -> Library.get_audiobook!(ctx.ready.id) end
    refute File.exists?(ctx.ready.file_path)
  end

  test "offers a zip while there are songs to put in it", %{conn: conn} = ctx do
    {:ok, view, _html} = live(conn, ~p"/library/collections/#{ctx.collection.id}")
    zip = "a[href='/files/collections/#{ctx.collection.id}/zip']"
    assert has_element?(view, zip, "Download zip (1 song)")

    Library.delete_items([ctx.ready.id])
    send(view.pid, :refresh)
    refute has_element?(view, zip)
  end

  test "can go back to the playlist's order after sorting", %{conn: conn} = ctx do
    add_ready(ctx, ["Nnn", "Bbb"])
    path = ~p"/library/collections/#{ctx.collection.id}"
    {:ok, view, _html} = live(conn, path <> "?sort=title&order=asc")

    view |> element("#sort-position") |> render_click()
    assert_patch(view, path)
    assert render(view) =~ ~r/Zzz.*Nnn.*Bbb/s
  end

  test "searching does not match every song by the playlist's own name", %{conn: conn} = ctx do
    {:ok, view, _html} = live(conn, ~p"/library/collections/#{ctx.collection.id}")
    view |> form("#search-form", %{search: "lullabies"}) |> render_change()
    assert render(view) =~ "Nothing here"
  end

  test "deleting the playlist says what goes and what stays", %{conn: conn} = ctx do
    collection_fixture(%{title: "Other"}, [ctx.ready])
    {:ok, view, _html} = live(conn, ~p"/library/collections/#{ctx.collection.id}")

    assert view |> element("#delete-collection") |> render() =~
             "Delete this playlist, 2 songs and their files? 1 song in another playlist is kept."

    view |> element("#delete-collection") |> render_click()
    assert %{"info" => "Playlist deleted with 2 songs"} = assert_redirect(view, ~p"/library")
    assert [%{title: "Zzz"}] = Ohdio.Repo.all(Audiobook)
  end

  test "a playlist that is not there leads back to the library", %{conn: conn} = ctx do
    for id <- ["999", "abc"] do
      assert {:error,
              {:live_redirect, %{to: "/library", flash: %{"error" => "Playlist not found"}}}} =
               live(conn, "/library/collections/#{id}")
    end

    {:ok, view, _html} = live(conn, ~p"/library/collections/#{ctx.collection.id}")
    Library.delete_collection(ctx.collection)
    send(view.pid, :refresh)
    assert_redirect(view, ~p"/library")
  end
end
