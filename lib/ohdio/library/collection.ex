defmodule Ohdio.Library.Collection do
  @moduledoc """
  A Spotify playlist or album, whose songs are audiobooks. A song can be in several.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Ohdio.Library.CollectionItem

  schema "collections" do
    field :title, :string
    field :url, :string
    field :cover_image_url, :string

    has_many :items, CollectionItem, preload_order: [asc: :position, asc: :id]
    has_many :audiobooks, through: [:items, :audiobook]

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(collection, attrs) do
    collection
    |> cast(attrs, [:title, :url, :cover_image_url])
    |> validate_required([:title, :url])
    |> unique_constraint(:url)
  end
end
