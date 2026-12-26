defmodule Ohdio.Repo.Migrations.AddCollections do
  use Ecto.Migration

  def change do
    alter table(:audiobooks) do
      add :song, :map
    end

    create table(:collections) do
      add :title, :string, null: false
      add :url, :string, null: false
      add :cover_image_url, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:collections, [:url])

    create table(:collection_items) do
      add :collection_id, references(:collections, on_delete: :delete_all), null: false
      add :audiobook_id, references(:audiobooks, on_delete: :delete_all), null: false
      add :position, :integer, null: false
    end

    create unique_index(:collection_items, [:collection_id, :audiobook_id])
    create index(:collection_items, [:audiobook_id])
  end
end
