defmodule Cantella.RipLogs.Settings do
  @moduledoc false
  # Rip-log audit interval, verify concurrency, and database switches.

  alias Cantella.{Authorization, Repo, Settings}
  alias Cantella.Accounts.Scope

  @default_audit_days 30
  @databases ~w(accuraterip ctdb)

  @default_audit_days 30

  @doc """
  How often every checked file is checked again, in days, so bit rot is
  caught: it doesn't change a file's size or date, so a Scan never sees
  it (ADR-0004). 0 means never.
  """
  def audit_days, do: Settings.get("rip_audit_days", @default_audit_days)

  @doc "Sets how often the audit runs (0–365 days; 0 is never, nil the default)."
  def set_audit_days(%Scope{} = scope, days) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      case days do
        nil -> Settings.put("rip_audit_days", nil)
        n when is_integer(n) and n in 0..365 -> Settings.put("rip_audit_days", n)
        _ -> {:error, :invalid}
      end
      |> ok()
    end
  end

  @doc "How many files are decoded and checked at once."
  def concurrency, do: Settings.get("rip_verify_concurrency", 1)

  @doc "Sets how many checks run at once (1–32; nil is the default, 1)."
  def set_concurrency(%Scope{} = scope, n) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      case n do
        nil -> Settings.put("rip_verify_concurrency", nil)
        n when is_integer(n) and n in 1..32 -> Settings.put("rip_verify_concurrency", n)
        _ -> {:error, :invalid}
      end
      |> ok()
      |> tap(fn _ -> apply_concurrency() end)
    end
  end

  @databases ~w(accuraterip ctdb)

  @doc "Whether AccurateRip or CTDB is asked (both are, unless an Admin switches one off)."
  def database_on?(database) when database in @databases,
    do: Settings.get("rip_#{database}", true) != false

  @doc "Switches asking AccurateRip or CTDB on or off."
  def set_database(%Scope{} = scope, database, on)
      when database in @databases and is_boolean(on) do
    with :ok <- Authorization.authorize(scope, :manage_settings) do
      Settings.put("rip_#{database}", on)
      :ok
    end
  end

  defp ok({:error, _} = error), do: error
  defp ok(_), do: :ok

  @doc "Scales the checking queue to `concurrency/0`."
  def apply_concurrency do
    # Queues don't run under Oban's manual testing mode.
    if Oban.config().testing == :disabled do
      Oban.scale_queue(queue: :rip_verify, limit: concurrency())
    end

    :ok
  end

  @doc false
  def migrated? do
    Ecto.Migrator.migrations(Repo) |> Enum.all?(fn {status, _, _} -> status == :up end)
  end
end
