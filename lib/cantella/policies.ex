defmodule Cantella.Policies do
  @moduledoc """
  Standing Policies (GLOSSARY): built-in rules an Editor switches on once.
  Cantella checks the library on a schedule and proposes Tag Changes that
  still wait for an Editor to write. Nothing is written by itself.
  """

  import Ecto.Query

  alias Cantella.{Authorization, Repo, Settings, Suggestions, Tagging}
  alias Cantella.Accounts.{Scope, User}
  alias Cantella.Suggestions.Accept
  alias Cantella.Tagging.{TagChange, TagChangeFile}

  @policies [
    %{
      id: "fill_agreed",
      name: "Fill empty fields where sources agree",
      summary:
        "When every linked source gives the same value for a field the files leave empty, propose a Tag Change. Conflicts and differs stay for you to settle. Nothing is written until you approve it."
    }
  ]

  @doc "Every built-in Policy, with whether it's on and how many Releases it would propose for."
  def list do
    for policy <- @policies do
      Map.merge(policy, %{
        enabled: enabled?(policy.id),
        waiting: waiting_count(policy.id),
        last_run_at: last_run_at(policy.id)
      })
    end
  end

  @doc "Whether Policy `id` is switched on."
  def enabled?(id), do: Settings.get(setting_key(id), false) == true

  @doc "Switches Policy `id` on or off. Admins only."
  def set_enabled(%Scope{} = scope, id, on) when is_boolean(on) do
    with :ok <- Authorization.authorize(scope, :manage_settings),
         true <- known?(id) or {:error, :unknown} do
      Settings.put(setting_key(id), on)
      :ok
    end
  end

  @doc "Runs every enabled Policy (scheduled). Proposes Tag Changes; never writes."
  def run_due do
    case actor_scope() do
      nil ->
        :ok

      scope ->
        for %{id: id} <- @policies, enabled?(id), do: run_policy(id, scope)
        :ok
    end
  end

  @doc """
  Runs Policy `id` now: proposes Tag Changes for what it finds. Returns
  `{:ok, proposed_count}`. The Policy must be enabled.
  """
  def run(%Scope{} = scope, id) do
    with :ok <- Authorization.authorize(scope, :edit_library),
         true <- known?(id) or {:error, :unknown},
         true <- enabled?(id) or {:error, :disabled} do
      {:ok, run_policy(id, scope)}
    end
  end

  @doc "How many Releases Policy `id` would propose for right now (no side effects)."
  def waiting_count("fill_agreed"), do: length(proposable("fill_agreed"))
  def waiting_count(_id), do: 0

  defp run_policy("fill_agreed", scope) do
    proposed =
      for %{release: release, gaps: gaps} <- proposable("fill_agreed"),
          not already_proposed?(release.id, "fill_agreed"),
          {:ok, %{release: release}} <- [Tagging.editor(scope, release.id)],
          fields = Enum.map(gaps, & &1.field),
          track_wanted = track_wants(fields, gaps),
          edits = Accept.edits(release, fields),
          tracks = Accept.track_edits(release, track_wanted),
          {:ok, plan} <- [Tagging.plan(scope, release, %{release: edits, tracks: tracks})],
          plan.files != [] or plan.unwritable != [],
          accepted = Map.new(gaps, &{to_string(&1.field), &1.sources}),
          {:ok, _change} <- [
            Tagging.propose_change(scope, release, plan,
              details: %{"policy" => "fill_agreed", "accepted" => accepted}
            )
          ] do
        release.id
      end

    remember_run!("fill_agreed")
    length(proposed)
  end

  defp run_policy(_id, _scope), do: 0

  # Empty gaps only — differs and conflicts stay on Suggested values.
  defp proposable("fill_agreed") do
    for %{release: release, gaps: gaps} <- Suggestions.gaps(Suggestions.waiting_all()),
        gaps = Enum.filter(gaps, &(&1.kind == :gap)),
        gaps != [],
        do: %{release: release, gaps: gaps}
  end

  defp proposable(_), do: []

  defp track_wants(fields, gaps) do
    for field <- fields,
        %{field: ^field, track_edits: edits} <- gaps,
        is_map(edits),
        track_id <- Map.keys(edits),
        do: {:track, track_id, field}
  end

  defp already_proposed?(release_id, policy_id) do
    Repo.exists?(
      from c in TagChange,
        join: f in TagChangeFile,
        on: f.tag_change_id == c.id,
        where: c.release_id == ^release_id,
        where: fragment("?->>'policy' = ?", c.details, ^policy_id),
        where: f.status in [:unwritten, :pending, :conflict]
    )
  end

  defp actor_scope do
    case Repo.one(
           from u in User,
             where: u.role in [:admin, :editor] and is_nil(u.disabled_at),
             order_by: [asc: u.role, asc: u.inserted_at],
             limit: 1
         ) do
      nil -> nil
      user -> Scope.for_user(user)
    end
  end

  defp known?(id), do: Enum.any?(@policies, &(&1.id == id))
  defp setting_key(id), do: "policy_#{id}"
  defp run_key(id), do: "policy_#{id}_last_run"

  defp last_run_at(id) do
    case Settings.get(run_key(id)) do
      iso when is_binary(iso) ->
        case DateTime.from_iso8601(iso) do
          {:ok, at, _} -> at
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp remember_run!(id) do
    Settings.put(
      run_key(id),
      DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    )
  end
end
