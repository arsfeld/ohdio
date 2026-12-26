defmodule Ohdio.LibraryFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `Ohdio.Library` context.
  """

  @doc """
  Generate a audiobook.
  """
  def audiobook_fixture(attrs \\ %{}) do
    # Generate unique URL to avoid conflicts
    unique_id = System.unique_integer([:positive])

    {:ok, audiobook} =
      attrs
      |> Enum.into(%{
        author: "Test Author",
        cover_image_url: "https://example.com/cover.jpg",
        duration: 3600,
        file_path: nil,
        file_size: nil,
        narrator: "Test Narrator",
        status: :pending,
        title: "Test Audiobook",
        url: "https://example.com/audiobook/#{unique_id}"
      })
      |> Ohdio.Library.create_audiobook()

    audiobook
  end

  @doc """
  Generate a collection holding the given audiobooks, in order.
  """
  def collection_fixture(attrs \\ %{}, audiobooks) do
    alias Ohdio.Library.{Collection, CollectionItem}

    unique_id = System.unique_integer([:positive])

    collection =
      %Collection{
        title: "Mix",
        url: "https://open.spotify.com/playlist/#{unique_id}",
        cover_image_url: "https://example.com/mix.jpg"
      }
      |> Map.merge(attrs)
      |> Ohdio.Repo.insert!()

    for {audiobook, position} <- Enum.with_index(audiobooks, 1) do
      Ohdio.Repo.insert!(%CollectionItem{
        collection_id: collection.id,
        audiobook_id: audiobook.id,
        position: position
      })
    end

    collection
  end
end
