defmodule Ohdio.Library.CollectionItem do
  @moduledoc "The place of an audiobook in a collection."
  use Ecto.Schema

  schema "collection_items" do
    field :position, :integer
    belongs_to :collection, Ohdio.Library.Collection
    belongs_to :audiobook, Ohdio.Library.Audiobook
  end
end
