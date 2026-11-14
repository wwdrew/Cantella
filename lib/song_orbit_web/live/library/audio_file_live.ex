defmodule SongOrbitWeb.Library.AudioFileLive do
  use SongOrbitWeb, :live_view

  alias SongOrbit.{Library, TagSnapshots}
  alias SongOrbitWeb.Format

  on_mount {SongOrbitWeb.UserAuth, {:require, :view_library}}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Library.get_audio_file(socket.assigns.current_scope, id) do
      {:ok, file} ->
        {:ok,
         socket
         |> assign(:page_title, Path.basename(file.relative_path))
         |> assign(:file, file)
         |> assign(:baseline, TagSnapshots.get_baseline(file))}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "That file isn't in the library.")
         |> push_navigate(to: ~p"/library/files")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.link navigate={~p"/library/files"} class="text-sm text-base-content/70 hover:underline">
        ← Files
      </.link>
      <.header>
        {Path.basename(@file.relative_path)}
        <:subtitle>
          <span class="font-mono">{@file.relative_path}</span> in {@file.storage_root.name}
        </:subtitle>
      </.header>

      <div :if={@file.missing_since} id="file-missing" class="alert alert-warning text-sm">
        A Scan couldn't find this file on {Format.datetime(@file.missing_since)}.
      </div>
      <div :if={@file.inspection_error} id="inspection-error" class="alert alert-error text-sm">
        Couldn't read everything: {@file.inspection_error}
      </div>
      <p :if={is_nil(@file.inspected_at)} id="not-inspected" class="text-sm text-base-content/70">
        Details haven't been read yet. They're read after each Scan.
      </p>

      <section id="technical" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">Technical</h2>
        <dl class="grid grid-cols-2 gap-x-6 gap-y-2 text-sm sm:grid-cols-4">
          <.fact label="Format">{format(@file)}</.fact>
          <.fact label="Duration">{Format.duration(@file.duration_ms)}</.fact>
          <.fact label="Bitrate">{@file.bitrate && "#{round(@file.bitrate / 1000)} kbps"}</.fact>
          <.fact label="Sample rate">{@file.sample_rate && "#{@file.sample_rate / 1000} kHz"}</.fact>
          <.fact label="Bit depth">{@file.bit_depth && "#{@file.bit_depth}-bit"}</.fact>
          <.fact label="Channels">{channels(@file.channels)}</.fact>
          <.fact label="Size">{Format.size(@file.size)}</.fact>
          <.fact label="Modified">{Format.datetime(@file.mtime)}</.fact>
        </dl>
      </section>

      <section id="snapshots" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">Tag Snapshots</h2>
        <div :if={@baseline} id="baseline" class="text-sm">
          <p>
            <.icon name="hero-shield-check" class="size-4 text-success" />
            Baseline taken {Format.datetime(@baseline.inserted_at)}. The file as SongOrbit first found
            it can be restored byte for byte.
          </p>
          <dl class="mt-3 grid grid-cols-1 gap-x-6 gap-y-2 sm:grid-cols-3">
            <.fact label="Snapshot size">{Format.size(@baseline.skeleton_size)}</.fact>
            <.fact label="Audio Payload hash">
              <span class="font-mono text-xs">{short_hash(@baseline.audio_hash)}</span>
            </.fact>
            <.fact label="Audio since then">
              {if @file.audio_hash == @baseline.audio_hash, do: "Unchanged", else: "Changed"}
            </.fact>
          </dl>
        </div>
        <p :if={!@baseline && @file.snapshot_error} id="no-snapshot" class="text-sm text-warning">
          No Tag Snapshot: {@file.snapshot_error}. SongOrbit won't change this file's tags.
        </p>
        <p
          :if={!@baseline && !@file.snapshot_error}
          id="snapshot-pending"
          class="text-sm text-base-content/70"
        >
          Not taken yet. It's taken when the file's details are read.
        </p>
      </section>

      <section id="tags" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">
          Tags
          <span :if={@file.tag_format} class="ml-1 text-sm font-normal text-base-content/60">
            {@file.tag_format}
          </span>
        </h2>
        <p :if={@file.tags == %{}} class="text-sm text-base-content/70">No tags.</p>
        <table :if={@file.tags != %{}} class="w-full text-sm">
          <tbody class="divide-y divide-base-200">
            <tr :for={{key, values} <- Enum.sort_by(@file.tags, &String.downcase(elem(&1, 0)))}>
              <th class="w-1/3 py-1.5 pr-4 text-left align-top font-mono text-xs font-normal text-base-content/70">
                {key}
              </th>
              <td class="py-1.5 break-words">
                <div :for={value <- values}>{value}</div>
              </td>
            </tr>
          </tbody>
        </table>
      </section>

      <section :if={@file.pictures != []} id="pictures" class="rounded-lg border border-base-300 p-4">
        <h2 class="mb-3 font-semibold">Embedded pictures</h2>
        <ul class="space-y-1 text-sm">
          <li :for={picture <- @file.pictures}>
            {picture["type"]} · {picture["mime"]} · {Format.size(picture["size"])}
            <span :if={picture["width"]}>· {picture["width"]}×{picture["height"]}</span>
            <span :if={picture["description"] not in [nil, ""]} class="text-base-content/60">
              · {picture["description"]}
            </span>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  slot :inner_block, required: true

  defp fact(assigns) do
    ~H"""
    <div>
      <dt class="text-xs text-base-content/60">{@label}</dt>
      <dd class="tabular-nums">{render_slot(@inner_block) || "—"}</dd>
    </div>
    """
  end

  defp format(%{codec: nil} = file), do: file.format |> to_string() |> String.upcase()
  defp format(file), do: "#{file.format |> to_string() |> String.upcase()} (#{file.codec})"

  defp channels(nil), do: nil
  defp channels(1), do: "Mono"
  defp channels(2), do: "Stereo"
  defp channels(n), do: "#{n} channels"

  defp short_hash(hash), do: hash |> Base.encode16(case: :lower) |> binary_part(0, 16)
end
