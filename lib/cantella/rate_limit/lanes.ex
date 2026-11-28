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

  @identity ~w(identify sweep link_release release_details match_edition search name versions)
  @detail ~w(discography related cross_link collaborations collection)

  @doc "The lane for a job."
  def for_job(%Oban.Job{args: %{"asked" => true}}), do: :interactive

  def for_job(%Oban.Job{worker: worker, args: %{"task" => task}})
      when worker in ["Cantella.Discogs.Worker", "Cantella.MusicBrainz.Worker"] do
    cond do
      task in @identity -> :identity
      task in @detail -> :detail
      true -> :refresh
    end
  end

  def for_job(_job), do: :refresh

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
