defmodule Cantella.Encrypted do
  @moduledoc "A string field kept encrypted in the database (`Cantella.Secrets`)."
  use Ecto.Type

  alias Cantella.Secrets

  @impl true
  def type, do: :string

  @impl true
  def cast(value) when is_binary(value) or is_nil(value), do: {:ok, value}
  def cast(_), do: :error

  @impl true
  def dump(value) when is_binary(value) or is_nil(value), do: {:ok, Secrets.encrypt(value)}
  def dump(_), do: :error

  @impl true
  def load(value), do: {:ok, Secrets.decrypt(value)}
end
