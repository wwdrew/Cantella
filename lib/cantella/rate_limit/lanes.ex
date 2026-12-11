defmodule Cantella.RateLimit.Lanes do
  @moduledoc """
  Which `Cantella.RateLimit` lane a background job's requests use.

  Every Oban job gets one when it starts, so no job has to say. A job an
  Editor asked for (`"asked": true`) is `:interactive`. Otherwise it's by
  what the job does for Discogs and MusicBrainz; everything else is
  `:refresh`, the lowest, so unlabelled background work can't crowd out
  the work that finds out what the library is.
  """

  alias Cantella.RateLimit

  @identity ~w(identify sweep link_release release_details match_edition master_link search name versions)
  @detail ~w(discography related cross_link collaborations collection)

  @doc "The lane for a job."
  def for_job(%Oban.Job{args: %{"asked" => true}}), do: :interactive

  def for_job(%Oban.Job{worker: worker, args: %{"task" => task}})
      when worker in ["Cantella.Discogs.Worker", "Cantella.MusicBrainz.Worker"],
      do: for_task(task)

  def for_job(_job), do: :refresh

  @doc "The lane for what a Discogs or MusicBrainz job does."
  def for_task(task) when task in @identity, do: :identity
  def for_task(task) when task in @detail, do: :detail
  def for_task(_task), do: :refresh

  @services [:discogs, :musicbrainz]
  @groups [:identity, :detail, :refresh]

  @doc """
  The Oban queue a `service` (`:discogs` or `:musicbrainz`) job with these
  args goes in: one per lane, so a long job in one can't hold up the others
  (ADR-0014). A job an Editor asked for goes in the identity queue, first
  in line. With `queue_split: false` (tests) there's one queue per service.
  """
  def queue(service, args) when service in @services do
    if split?() do
      group =
        case for_job(%Oban.Job{worker: worker(service), args: args}) do
          :interactive -> :identity
          lane -> lane
        end

      :"#{service}_#{group}"
    else
      service
    end
  end

  @doc "Every queue a service's jobs may be in, including its old single one."
  def queues(service) when service in @services,
    do: [service | for(group <- @groups, do: :"#{service}_#{group}")]

  @doc "The same, as the strings Oban stores."
  def queue_names(service), do: Enum.map(queues(service), &Atom.to_string/1)

  defp split?, do: Application.get_env(:cantella, :queue_split, true)

  defp worker(:discogs), do: "Cantella.Discogs.Worker"
  defp worker(:musicbrainz), do: "Cantella.MusicBrainz.Worker"

  @doc "Attaches to Oban, so each job's process is put in its lane as it starts."
  def attach do
    :telemetry.attach(
      "cantella-rate-limit-lanes",
      [:oban, :job, :start],
      &__MODULE__.handle_event/4,
      nil
    )
  end

  @doc false
  # Runs in the job's own process, so the lane is still set when it performs.
  def handle_event(_event, _measurements, %{job: job}, _config),
    do: RateLimit.put_lane(for_job(job))
end
