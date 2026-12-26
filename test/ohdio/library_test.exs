defmodule Ohdio.LibraryTest do
  use Ohdio.DataCase

  alias Ohdio.Library

  describe "audiobooks" do
    alias Ohdio.Library.Audiobook

    import Ohdio.LibraryFixtures

    @invalid_attrs %{
      status: nil,
      author: nil,
      title: nil,
      url: nil,
      narrator: nil,
      cover_image_url: nil,
      duration: nil,
      file_size: nil,
      file_path: nil
    }

    test "list_audiobooks/0 returns all audiobooks" do
      audiobook = audiobook_fixture()
      assert Library.list_audiobooks() == [audiobook]
    end

    test "get_audiobook!/1 returns the audiobook with given id" do
      audiobook = audiobook_fixture()
      assert Library.get_audiobook!(audiobook.id) == audiobook
    end

    test "create_audiobook/1 with valid data creates a audiobook" do
      valid_attrs = %{
        status: "some status",
        author: "some author",
        title: "some title",
        url: "some url",
        narrator: "some narrator",
        cover_image_url: "some cover_image_url",
        duration: 42,
        file_size: 42,
        file_path: "some file_path"
      }

      assert {:ok, %Audiobook{} = audiobook} = Library.create_audiobook(valid_attrs)
      assert audiobook.status == "some status"
      assert audiobook.author == "some author"
      assert audiobook.title == "some title"
      assert audiobook.url == "some url"
      assert audiobook.narrator == "some narrator"
      assert audiobook.cover_image_url == "some cover_image_url"
      assert audiobook.duration == 42
      assert audiobook.file_size == 42
      assert audiobook.file_path == "some file_path"
    end

    test "create_audiobook/1 with invalid data returns error changeset" do
      assert {:error, %Ecto.Changeset{}} = Library.create_audiobook(@invalid_attrs)
    end

    test "update_audiobook/2 with valid data updates the audiobook" do
      audiobook = audiobook_fixture()

      update_attrs = %{
        status: "some updated status",
        author: "some updated author",
        title: "some updated title",
        url: "some updated url",
        narrator: "some updated narrator",
        cover_image_url: "some updated cover_image_url",
        duration: 43,
        file_size: 43,
        file_path: "some updated file_path"
      }

      assert {:ok, %Audiobook{} = audiobook} = Library.update_audiobook(audiobook, update_attrs)
      assert audiobook.status == "some updated status"
      assert audiobook.author == "some updated author"
      assert audiobook.title == "some updated title"
      assert audiobook.url == "some updated url"
      assert audiobook.narrator == "some updated narrator"
      assert audiobook.cover_image_url == "some updated cover_image_url"
      assert audiobook.duration == 43
      assert audiobook.file_size == 43
      assert audiobook.file_path == "some updated file_path"
    end

    test "update_audiobook/2 with invalid data returns error changeset" do
      audiobook = audiobook_fixture()
      assert {:error, %Ecto.Changeset{}} = Library.update_audiobook(audiobook, @invalid_attrs)
      assert audiobook == Library.get_audiobook!(audiobook.id)
    end

    test "delete_audiobook/1 deletes the audiobook" do
      audiobook = audiobook_fixture()
      assert {:ok, %Audiobook{}} = Library.delete_audiobook(audiobook)
      assert_raise Ecto.NoResultsError, fn -> Library.get_audiobook!(audiobook.id) end
    end

    test "change_audiobook/1 returns a audiobook changeset" do
      audiobook = audiobook_fixture()
      assert %Ecto.Changeset{} = Library.change_audiobook(audiobook)
    end
  end
end
