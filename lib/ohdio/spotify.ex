defmodule Ohdio.Spotify do
  @moduledoc """
  What the workers share about Spotify URLs. `priv/spotify.py` does the actual work.
  """

  alias Ohdio.Scraper

  def script, do: Application.app_dir(:ohdio, "priv/spotify.py")

  def url?(url), do: Scraper.detect_url_type(url) == :spotify_track or collection?(url)

  @doc "Whether the URL stands for several tracks."
  def collection?(url),
    do: Scraper.detect_url_type(url) in [:spotify_playlist, :spotify_album]
end
