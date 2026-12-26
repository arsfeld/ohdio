defmodule Ohdio.Library.Zip do
  @moduledoc """
  A collection's songs as one zip, made while it is sent: nothing is written to disk, and
  only a small part of one song is in memory at a time.
  """

  # Characters that some system refuses in file names; slashes become dashes
  @forbidden ~r/[<>:"|?*]/
  @slashes ~r{[/\\]}
  @control ~r/[\x00-\x1f\x7f]+/

  @doc "The zip's name, without extension, which is also the folder inside it."
  def name(collection), do: clean(collection.title, 80)

  @doc """
  The bytes of the zip. Holds the entries that are ready, each numbered by its place.

  Raises when a file disappears halfway, because the zip would be incomplete.
  """
  def stream(collection, entries) do
    folder = name(collection)
    width = max(3, entries |> Enum.map(&digits/1) |> Enum.max(fn -> 0 end))

    entries
    |> Enum.filter(&(&1.state == :ready))
    |> Enum.map(fn %{audiobook: audiobook, position: position} ->
      number = String.pad_leading(to_string(position), width, "0")
      title = clean(audiobook.title, 80)
      author = clean(audiobook.author || "Unknown", 40)
      file = "#{number} - #{title} - #{author}#{Path.extname(audiobook.file_path)}"

      # MP3s do not get smaller, so they are stored as they are
      Zstream.entry("#{folder}/#{file}", File.stream!(audiobook.file_path, 65_536),
        coder: Zstream.Coder.Stored
      )
    end)
    |> Zstream.zip(zip64: true)
  end

  defp digits(entry), do: entry.position |> to_string() |> String.length()

  defp clean(text, length) do
    text
    |> String.replace(@slashes, "-")
    |> String.replace(@forbidden, "")
    |> String.replace(@control, " ")
    |> String.slice(0, length)
    |> String.replace(~r/^[\s.]+|[\s.]+$/u, "")
    |> case do
      "" -> "Untitled"
      name -> name
    end
  end
end
