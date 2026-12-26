defmodule Ohdio.Downloads.Recovery do
  @moduledoc """
  Picks up work that a restart interrupted.

  Oban leaves a job it was running when the app was killed in the `executing` state, where
  nothing ever looks at it again. The app is the only node using its database, so at startup
  every `executing` job is such a leftover. `:rescue` must therefore run before Oban starts,
  and `:enqueue` after it, since it inserts jobs.
  """

  import Ecto.Query
  require Logger

  alias Ohdio.Downloads
  alias Ohdio.Downloads.QueueItem
  alias Ohdio.Repo

  @active_states ~w(available scheduled executing retryable)

  def child_spec(step) do
    %{id: {__MODULE__, step}, start: {__MODULE__, :start_link, [step]}, restart: :temporary}
  end

  @doc "Runs a step synchronously in the supervisor's start sequence, leaving no process."
  def start_link(step) do
    if Application.get_env(:ohdio, :recover_on_start, true), do: run(step)
    :ignore
  end

  defp run(:rescue), do: rescue_interrupted_jobs()
  defp run(:enqueue), do: enqueue_orphaned_items()

  @doc "Makes interrupted jobs available again, without counting the lost run as an attempt."
  def rescue_interrupted_jobs do
    {count, _} =
      Repo.update_all(from(j in Oban.Job, where: j.state == "executing"),
        set: [state: "available"],
        inc: [attempt: -1]
      )

    if count > 0, do: Logger.warning("Resuming #{count} jobs interrupted by a restart")
    count
  end

  @doc "Enqueues a job for each unfinished queue item that has none, and so would never run."
  def enqueue_orphaned_items do
    jobs = Repo.all(from j in Oban.Job, where: j.state in @active_states, select: j.args)
    audiobook_ids = MapSet.new(jobs, & &1["audiobook_id"])

    orphans =
      from(q in QueueItem, where: q.status in [:queued, :processing], preload: :audiobook)
      |> Repo.all()
      |> Enum.reject(&MapSet.member?(audiobook_ids, &1.audiobook_id))

    Enum.each(orphans, fn item ->
      Logger.warning("Queue item #{item.id} (audiobook #{item.audiobook_id}) had no job")
      {:ok, _} = Downloads.retry_queue_item(item)
    end)

    length(orphans)
  end
end
