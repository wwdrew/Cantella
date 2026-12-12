defmodule Cantella.DataDir do
  @moduledoc """
  Cantella's own data folder (`DATA_DIR`): artwork, Tag Snapshot skeletons,
  backups and the Recycle Bin, unless they're set elsewhere.
  """

  @doc "The folder, as configured."
  def root, do: Application.fetch_env!(:cantella, :data_dir)

  @doc "A path inside it."
  def path(part_or_parts), do: Path.join([root() | List.wrap(part_or_parts)])
end
