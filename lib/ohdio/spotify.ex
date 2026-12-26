defmodule Ohdio.Spotify do
  @moduledoc """
  What the workers share about Spotify URLs. `priv/spotify.py` does the actual work.
  """

  alias Ohdio.Scraper

  def script, do: Application.app_dir(:ohdio, "priv/spotify.py")

  def url?(url), do: Scraper.detect_url_type(url) == :spotify_track or collection?(url)

  @doc """
  The one form of a Spotify URL, so that a link is recognized when it is added again.

  Links copied from Spotify carry a tracking token (`?si=`) and sometimes a language.
  Other URLs are left alone, because their query can say what to play.
  """
  def canonical_url(url) when is_binary(url) do
    case Regex.run(
           ~r{^https?://open\.spotify\.com/(?:intl-[\w-]+/)?(track|playlist|album)/(\w+)}i,
           String.trim(url)
         ) do
      [_, type, id] -> "https://open.spotify.com/#{String.downcase(type)}/#{id}"
      nil -> url
    end
  end

  def canonical_url(url), do: url

  @doc "Whether the URL stands for several tracks."
  def collection?(url),
    do: Scraper.detect_url_type(url) in [:spotify_playlist, :spotify_album]
end
