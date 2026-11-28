defmodule Cantella.Repo.Migrations.SplitDiscogsMusicbrainzQueues do
  use Ecto.Migration

  # Discogs and MusicBrainz jobs used to share one queue each. Now there's one
  # per lane (ADR-0014), and nothing runs the old ones, so the jobs still
  # waiting move to the queue they'd be queued in today. Finished jobs keep
  # the name they ran under. Kept in step with `Cantella.RateLimit.Lanes`.
  @identity ~w(identify sweep link_release release_details match_edition search name versions)
  @detail ~w(discography related cross_link collaborations collection)
  @services ~w(discogs musicbrainz)
  @waiting "('available', 'scheduled', 'retryable')"

  def up do
    for service <- @services, do: execute(move_up_sql(service))
  end

  def down do
    for service <- @services, do: execute(move_down_sql(service))
  end

  @doc false
  def move_up_sql(service) do
    """
    UPDATE oban_jobs SET queue = CASE
      WHEN args->>'asked' = 'true' OR args->>'task' = ANY(#{list(@identity)})
        THEN '#{service}_identity'
      WHEN args->>'task' = ANY(#{list(@detail)})
        THEN '#{service}_detail'
      ELSE '#{service}_refresh'
    END
    WHERE queue = '#{service}' AND state IN #{@waiting}
    """
  end

  @doc false
  def move_down_sql(service) do
    """
    UPDATE oban_jobs SET queue = '#{service}'
    WHERE queue IN ('#{service}_identity', '#{service}_detail', '#{service}_refresh')
      AND state IN #{@waiting}
    """
  end

  defp list(tasks), do: "ARRAY[" <> Enum.map_join(tasks, ", ", &"'#{&1}'") <> "]::text[]"
end
