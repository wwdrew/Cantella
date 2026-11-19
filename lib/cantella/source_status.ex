defmodule Cantella.SourceStatus do
  @moduledoc """
  How an outside source last answered, kept in Settings under `key`:
  when it last answered, since when it hasn't, and whether it refused
  Cantella's key. Shared by the similar-artists sources.
  """

  alias Cantella.Settings

  @doc "`%{refused, last_ok_at, failing_since}`."
  def get(key) do
    stored = Settings.get(key, %{})

    %{
      refused: stored["refused"] == true,
      last_ok_at: datetime(stored["last_ok_at"]),
      failing_since: datetime(stored["failing_since"])
    }
  end

  @doc """
  Records a request's result, calling `changed` when the source starts or
  stops failing or refusing.
  """
  def record(key, result, changed) do
    now = DateTime.to_iso8601(DateTime.utc_now())

    changes =
      case result do
        {:error, :refused} -> %{"refused" => true}
        {:error, :unavailable} -> %{"failing_since" => :keep}
        _answered -> %{"refused" => false, "failing_since" => nil, "last_ok_at" => now}
      end

    update(key, changes, now, changed)
  end

  @doc "Forgets a refusal, as at startup: the key may have changed."
  def forget_refusal(key, changed), do: update(key, %{"refused" => false}, nil, changed)

  defp update(key, changes, now, changed) do
    before = Settings.get(key, %{})

    changes =
      if changes["failing_since"] == :keep,
        do: %{changes | "failing_since" => before["failing_since"] || now},
        else: changes

    after_ = Map.merge(before, changes)
    Settings.put(key, after_)

    if Map.take(before, ["refused", "failing_since"]) !=
         Map.take(after_, ["refused", "failing_since"]),
       do: changed.()

    :ok
  end

  defp datetime(nil), do: nil

  defp datetime(iso) do
    {:ok, dt, _} = DateTime.from_iso8601(iso)
    dt
  end
end
