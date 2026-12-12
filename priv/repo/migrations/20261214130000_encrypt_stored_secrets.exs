defmodule Cantella.Repo.Migrations.EncryptStoredSecrets do
  use Ecto.Migration

  alias Cantella.Secrets

  @columns [
    {"download_clients", "password"},
    {"download_clients", "api_key"},
    {"acquisition_indexers", "api_key"}
  ]

  # Every query here has `log: false`: some carry secrets.

  # Ciphertext is longer than what it hides, and session tokens are now
  # kept only as their hash: whoever reads the database can't log in.
  def up do
    for {table, column} <- @columns do
      execute "ALTER TABLE #{table} ALTER COLUMN #{column} TYPE text"
    end

    flush()
    convert(&if(Secrets.encrypted?(&1), do: &1, else: Secrets.encrypt(&1)))
    execute "UPDATE users_tokens SET token = sha256(token)"
  end

  def down do
    convert(&Secrets.decrypt/1)
    # Hashes can't be turned back: everyone logs in again.
    execute "DELETE FROM users_tokens"
  end

  defp convert(change) do
    for {table, column} <- @columns do
      %{rows: rows} =
        repo().query!("SELECT id, #{column} FROM #{table} WHERE #{column} IS NOT NULL", [],
          log: false
        )

      for [id, value] <- rows do
        repo().query!("UPDATE #{table} SET #{column} = $1 WHERE id = $2", [change.(value), id],
          log: false
        )
      end
    end

    %{rows: rows} =
      repo().query!("SELECT value->>'value' FROM settings WHERE key = 'prowlarr_api_key'", [],
        log: false
      )

    for [value] when is_binary(value) <- rows do
      repo().query!(
        "UPDATE settings SET value = jsonb_build_object('value', $1::text) WHERE key = 'prowlarr_api_key'",
        [change.(value)],
        log: false
      )
    end
  end
end
