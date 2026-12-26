defmodule Ohdio.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    # Log every job's start, finish, duration and failure
    Oban.Telemetry.attach_default_logger(encode: false, events: [:job, :queue])

    children = [
      OhdioWeb.Telemetry,
      Ohdio.Repo,
      {Ecto.Migrator,
       repos: Application.fetch_env!(:ohdio, :ecto_repos), skip: skip_migrations?()},
      {DNSCluster, query: Application.get_env(:ohdio, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Ohdio.PubSub},
      {Ohdio.Downloads.Recovery, :rescue},
      {Oban, Application.fetch_env!(:ohdio, Oban)},
      {Ohdio.Downloads.Recovery, :enqueue},
      # Rate limiter for HTTP requests
      Ohdio.Scraper.RateLimiter,
      # Start to serve requests, typically the last entry
      OhdioWeb.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Ohdio.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    OhdioWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp skip_migrations?() do
    # Run migrations automatically in all environments
    false
  end
end
