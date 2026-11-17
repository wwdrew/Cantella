defmodule SongOrbitWeb.Settings.ConversionLive do
  @moduledoc """
  Conversion settings (#37): which ffmpeg converts, what it can encode,
  and each target format's quality. The AAC encoder in use is the best
  one the ffmpeg has, and says so.
  """
  use SongOrbitWeb, :live_view

  alias SongOrbit.Conversion
  alias SongOrbit.Conversion.Ffmpeg

  on_mount {SongOrbitWeb.UserAuth, {:require, :manage_settings}}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Conversion") |> load()}
  end

  defp load(socket) do
    ffmpeg = Conversion.ffmpeg()

    assign(socket,
      ffmpeg_path: Conversion.ffmpeg_path(),
      ffmpeg: ffmpeg,
      aac_encoder: with({:ok, f} <- ffmpeg, do: Conversion.aac_encoder(f), else: (_ -> nil)),
      missing: with({:ok, f} <- ffmpeg, do: Conversion.missing_formats(f), else: (_ -> [])),
      settings: Conversion.settings(),
      concurrency: Conversion.concurrency(),
      cores: System.schedulers_online()
    )
  end

  @impl true
  def handle_event("ffmpeg", %{"path" => path}, socket) do
    case Conversion.set_ffmpeg_path(socket.assigns.current_scope, path) do
      :ok ->
        {:noreply, socket |> put_flash(:info, "Saved.") |> load()}

      {:error, :not_ffmpeg} ->
        {:noreply, put_flash(socket, :error, "That isn't an ffmpeg SongOrbit can run.")}
    end
  end

  def handle_event("check-again", _params, socket) do
    :ok = Ffmpeg.forget()
    {:noreply, socket |> put_flash(:info, "Checked again.") |> load()}
  end

  def handle_event("quality", %{"format" => format} = params, socket) do
    case Conversion.set_quality(
           socket.assigns.current_scope,
           format,
           params,
           params["encoder"]
         ) do
      :ok ->
        {:noreply,
         socket |> put_flash(:info, "#{Conversion.format_name(format)} saved.") |> load()}

      _ ->
        {:noreply, put_flash(socket, :error, "That's out of range; nothing was saved.")}
    end
  end

  def handle_event("concurrency", %{"n" => n}, socket) do
    n = if n in [nil, ""], do: nil, else: String.to_integer(n)

    case Conversion.set_concurrency(socket.assigns.current_scope, n) do
      :ok -> {:noreply, socket |> put_flash(:info, "Saved.") |> load()}
      _ -> {:noreply, put_flash(socket, :error, "Give a number from 1 to 32.")}
    end
  rescue
    ArgumentError -> {:noreply, put_flash(socket, :error, "Give a number from 1 to 32.")}
  end

  def handle_event("reset", _params, socket) do
    :ok = Conversion.reset_quality(socket.assigns.current_scope)
    {:noreply, socket |> put_flash(:info, "Back to the defaults.") |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} socket={@socket}>
      <.header>
        Conversion
        <:subtitle>How Copies in other formats are encoded. Only Admins change these.</:subtitle>
      </.header>

      <section id="conversion-ffmpeg" class="space-y-3">
        <h2 class="text-lg font-semibold">ffmpeg</h2>
        <.form for={%{}} id="conversion-ffmpeg-form" phx-submit="ffmpeg" class="flex flex-wrap gap-2">
          <input
            type="text"
            name="path"
            id="conversion-ffmpeg-path"
            value={@ffmpeg_path}
            class="input w-96 max-w-full font-mono text-sm"
            autocomplete="off"
          />
          <button type="submit" class="btn">Save</button>
          <button
            type="button"
            id="conversion-check-again"
            phx-click="check-again"
            class="btn btn-ghost"
          >
            Check again
          </button>
        </.form>
        <p class="text-sm text-base-content/60">
          A path to an ffmpeg build, or a name on the PATH. The stock ffmpeg in SongOrbit's image only has
          ffmpeg's own AAC encoder; a build with Fraunhofer FDK AAC gives true VBR AAC on Linux.
        </p>

        <%= case @ffmpeg do %>
          <% {:ok, ffmpeg} -> %>
            <dl id="conversion-ffmpeg-found" class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm">
              <dt class="text-base-content/60">Version</dt>
              <dd>
                {ffmpeg.version} <span class="font-mono text-base-content/60">{ffmpeg.path}</span>
              </dd>
              <dt class="text-base-content/60">AAC encoder</dt>
              <dd id="conversion-aac-encoder">
                {if @aac_encoder, do: Conversion.encoder_name(@aac_encoder), else: "None"}
              </dd>
            </dl>
            <p :if={@missing != []} id="conversion-missing" class="text-sm text-warning">
              This ffmpeg can't make {Enum.map_join(@missing, ", ", &Conversion.format_name/1)}.
            </p>
          <% {:error, :not_found} -> %>
            <p id="conversion-ffmpeg-missing" class="text-sm text-error">
              There's no ffmpeg at {@ffmpeg_path}, so nothing can be converted.
            </p>
          <% {:error, _} -> %>
            <p id="conversion-ffmpeg-missing" class="text-sm text-error">
              {@ffmpeg_path} doesn't answer as ffmpeg, so nothing can be converted.
            </p>
        <% end %>
      </section>

      <section id="conversion-concurrency" class="mt-10 space-y-2">
        <h2 class="text-lg font-semibold">Encodes at once</h2>
        <.form
          for={%{}}
          id="conversion-concurrency-form"
          phx-submit="concurrency"
          class="flex items-center gap-2 text-sm"
        >
          <input
            type="number"
            name="n"
            id="conversion-concurrency-n"
            value={@concurrency}
            min="1"
            max="32"
            class="input input-sm w-20"
          /> at once <span class="text-base-content/60">(this machine has {@cores} cores)</span>
          <button class="btn btn-sm">Save</button>
        </.form>
      </section>

      <section id="conversion-formats" class="mt-10 space-y-6">
        <div class="flex items-center gap-3">
          <h2 class="text-lg font-semibold">Quality</h2>
          <button
            id="conversion-reset"
            phx-click="reset"
            data-confirm="Put every format back to its default quality?"
            class="btn btn-xs btn-ghost ml-auto"
          >
            Back to defaults
          </button>
        </div>
        <p class="text-sm text-base-content/60">
          Lossy files are never converted to another lossy format, and nothing is ever raised above its
          source: those are copied as they are.
        </p>

        <div class="space-y-3">
          <h3 class="font-medium">{Conversion.format_name("aac")}</h3>
          <.aac_form
            encoder="aac_at"
            settings={@settings["aac"]["aac_at"]}
            in_use={@aac_encoder == "aac_at"}
          />
          <.aac_form
            encoder="libfdk_aac"
            settings={@settings["aac"]["libfdk_aac"]}
            in_use={@aac_encoder == "libfdk_aac"}
          />
          <.aac_form encoder="aac" settings={@settings["aac"]["aac"]} in_use={@aac_encoder == "aac"} />
        </div>

        <.form
          for={%{}}
          id="conversion-opus"
          phx-submit="quality"
          class="flex flex-wrap items-center gap-2 text-sm"
        >
          <input type="hidden" name="format" value="opus" />
          <span class="w-28 font-medium">Opus</span>
          <input
            type="number"
            name="bitrate"
            value={@settings["opus"]["bitrate"]}
            min="6"
            max="510"
            class="input input-sm w-24"
          /> kbps
          <select name="vbr" class="select select-sm w-40">
            <option
              :for={{v, l} <- [{"on", "VBR"}, {"constrained", "Constrained VBR"}, {"off", "CBR"}]}
              value={v}
              selected={@settings["opus"]["vbr"] == v}
            >
              {l}
            </option>
          </select>
          <button class="btn btn-sm">Save</button>
        </.form>

        <.form
          for={%{}}
          id="conversion-mp3"
          phx-submit="quality"
          class="flex flex-wrap items-center gap-2 text-sm"
        >
          <input type="hidden" name="format" value="mp3" />
          <span class="w-28 font-medium">MP3</span>
          <select name="mode" class="select select-sm w-28">
            <option value="vbr" selected={@settings["mp3"]["mode"] == "vbr"}>VBR</option>
            <option value="cbr" selected={@settings["mp3"]["mode"] == "cbr"}>CBR</option>
          </select>
          VBR V<input
            type="number"
            name="vbr"
            value={@settings["mp3"]["vbr"]}
            min="0"
            max="9"
            class="input input-sm w-16"
          /> or CBR
          <select name="bitrate" class="select select-sm w-24">
            <option
              :for={b <- [128, 160, 192, 224, 256, 320]}
              value={b}
              selected={@settings["mp3"]["bitrate"] == b}
            >
              {b}
            </option>
          </select>
          kbps <button class="btn btn-sm">Save</button>
        </.form>

        <p class="flex items-center gap-2 text-sm">
          <span class="w-28 font-medium">ALAC</span>
          <span class="text-base-content/60">Lossless; nothing to set.</span>
        </p>

        <.form
          for={%{}}
          id="conversion-flac"
          phx-submit="quality"
          class="flex flex-wrap items-center gap-2 text-sm"
        >
          <input type="hidden" name="format" value="flac" />
          <span class="w-28 font-medium">FLAC</span>
          Compression
          <input
            type="number"
            name="compression"
            value={@settings["flac"]["compression"]}
            min="0"
            max="8"
            class="input input-sm w-16"
          />
          <input type="hidden" name="reduce" value="false" />
          <label class="label cursor-pointer gap-2">
            <input
              type="checkbox"
              name="reduce"
              value="true"
              checked={@settings["flac"]["reduce"]}
              class="checkbox checkbox-sm"
            /> Reduce hi-res to 16-bit 44.1 kHz
          </label>
          <button class="btn btn-sm">Save</button>
        </.form>
      </section>
    </Layouts.app>
    """
  end

  attr :encoder, :string, required: true
  attr :settings, :map, required: true
  attr :in_use, :boolean, required: true

  defp aac_form(assigns) do
    ~H"""
    <.form
      for={%{}}
      id={"conversion-aac-#{@encoder}"}
      phx-submit="quality"
      class={["flex flex-wrap items-center gap-2 rounded-box p-2 text-sm", @in_use && "bg-base-200"]}
    >
      <input type="hidden" name="format" value="aac" />
      <input type="hidden" name="encoder" value={@encoder} />
      <span class="w-48">
        {Conversion.encoder_name(@encoder)}
        <span
          :if={@in_use}
          id={"conversion-aac-#{@encoder}-in-use"}
          class="badge badge-primary badge-xs"
        >
          In use
        </span>
      </span>
      <%= case @encoder do %>
        <% "aac_at" -> %>
          <select name="mode" class="select select-sm w-40">
            <option
              :for={
                {v, l} <- [
                  {"tvbr", "True VBR"},
                  {"cvbr", "Constrained VBR"},
                  {"abr", "ABR"},
                  {"cbr", "CBR"}
                ]
              }
              value={v}
              selected={@settings["mode"] == v}
            >
              {l}
            </option>
          </select>
          TVBR
          <select name="tvbr" class="select select-sm w-20">
            <option :for={v <- Conversion.tvbr_values()} value={v} selected={@settings["tvbr"] == v}>
              {v}
            </option>
          </select>
          or
          <input
            type="number"
            name="bitrate"
            value={@settings["bitrate"]}
            min="32"
            max="320"
            class="input input-sm w-20"
          /> kbps
        <% "libfdk_aac" -> %>
          <select name="mode" class="select select-sm w-28">
            <option value="vbr" selected={@settings["mode"] == "vbr"}>VBR</option>
            <option value="cbr" selected={@settings["mode"] == "cbr"}>CBR</option>
          </select>
          VBR mode
          <input
            type="number"
            name="vbr"
            value={@settings["vbr"]}
            min="1"
            max="5"
            class="input input-sm w-16"
          /> or
          <input
            type="number"
            name="bitrate"
            value={@settings["bitrate"]}
            min="32"
            max="320"
            class="input input-sm w-20"
          /> kbps
        <% "aac" -> %>
          <input
            type="number"
            name="bitrate"
            value={@settings["bitrate"]}
            min="32"
            max="320"
            class="input input-sm w-20"
          /> kbps
          <span class="text-base-content/60">(its VBR is experimental, so a fixed bitrate)</span>
      <% end %>
      <button class="btn btn-sm">Save</button>
    </.form>
    """
  end
end
