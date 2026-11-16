defmodule SongOrbit.Artwork.Folder do
  @moduledoc """
  The folder part of an Artwork Change: images written beside a Release's
  files. Each step is `%{"path", "from", "to"}`: the file at `path` should
  hold the image `from` (nil: no file) and is made to hold `to` (nil:
  removed). Whatever it replaces is kept in the `Store` first, so undoing
  it is the same steps reversed (#64, decision 7).
  """

  alias SongOrbit.Repo
  alias SongOrbit.Artwork.{Image, Store}
  alias SongOrbit.Tagging.TagChange

  @doc "Carries out a Tag Change's folder steps, recording how each went."
  def perform_change(%TagChange{details: %{"folder" => [_ | _] = steps} = details} = change) do
    change
    |> Ecto.Changeset.change(details: Map.put(details, "folder", Enum.map(steps, &perform/1)))
    |> Repo.update!()
  end

  def perform_change(change), do: change

  defp perform(%{"status" => "done"} = step), do: step

  # An edition's other image, downloaded only now it's wanted.
  defp perform(%{"download" => url, "to" => nil} = step) when is_binary(url) do
    case SongOrbit.Artwork.Client.download(url) do
      {:ok, image} ->
        perform(%{step | "to" => Store.put(image)})

      {:error, _} ->
        Map.merge(step, %{
          "status" => "failed",
          "error" => "Couldn't download it. Try again later."
        })
    end
  end

  defp perform(%{"path" => path, "from" => from, "to" => to} = step) do
    case current(path) do
      ^to ->
        Map.merge(step, %{"status" => "done", "error" => nil})

      ^from ->
        case write(path, to) do
          :ok -> Map.merge(step, %{"status" => "done", "error" => nil})
          {:error, reason} -> Map.merge(step, %{"status" => "failed", "error" => reason})
        end

      _other ->
        Map.merge(step, %{
          "status" => "failed",
          "error" => "It changed since the preview, so it was left alone"
        })
    end
  end

  @doc "The image a folder file holds now, or nil when there's none."
  def current(path) do
    case File.read(path) do
      {:ok, image} -> Image.sha256(image)
      {:error, _} -> nil
    end
  end

  defp write(path, nil) do
    # What's removed is kept, so it can come back.
    with {:ok, image} <- File.read(path) do
      Store.put(image)
      file_result(File.rm(path))
    else
      {:error, reason} -> {:error, "Couldn't remove it (#{reason})"}
    end
  end

  defp write(path, sha) do
    with {:ok, image} <- File.read(path), do: Store.put(image)

    tmp =
      Path.join(
        Path.dirname(path),
        ".#{Path.basename(path)}.#{System.unique_integer([:positive])}.writing"
      )

    try do
      with {:ok, image} <- Store.read(sha),
           :ok <- File.write(tmp, image),
           :ok <- File.rename(tmp, path) do
        :ok
      else
        {:error, reason} -> {:error, "Couldn't write it (#{reason})"}
      end
    after
      File.rm(tmp)
    end
  end

  defp file_result(:ok), do: :ok
  defp file_result({:error, reason}), do: {:error, "Couldn't remove it (#{reason})"}

  @doc "The steps that undo these: the ones that were done, reversed."
  def undo(steps) do
    for %{"status" => "done", "path" => path, "from" => from, "to" => to} <- Enum.reverse(steps),
        do: %{"path" => path, "from" => to, "to" => from}
  end
end
