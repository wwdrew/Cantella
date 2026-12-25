defmodule CantellaWeb.Catalogue.ArtistPhotoComponent do
  @moduledoc """
  Changes an Artist's photo in place: take the wrong one off, paste a web
  address, upload a picture, or choose from what Deezer and Wikimedia Commons
  show under the Artist's name. A photo chosen here stays: looking the Artist
  up again leaves it alone, until "Use the one Cantella finds" is pressed.
  Only Cantella's own record changes; no file or tag is touched.
  """
  use CantellaWeb, :live_component

  alias Cantella.ArtistProfiles

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(open: false, candidates: :idle, error: nil)
     |> allow_upload(:photo,
       accept: ~w(.jpg .jpeg .png .webp),
       max_entries: 1,
       max_file_size: 15_000_000
     )}
  end

  @impl true
  def update(assigns, socket), do: {:ok, assign(socket, assigns)}

  @impl true
  def handle_event("open", _params, socket) do
    %{scope: scope, artist_id: id} = socket.assigns

    {:noreply,
     socket
     |> assign(open: true, candidates: :loading, error: nil)
     |> start_async(:candidates, fn -> ArtistProfiles.candidates(scope, id) end)}
  end

  def handle_event("close", _params, socket),
    do: {:noreply, assign(socket, open: false, error: nil)}

  def handle_event("remove", _params, socket) do
    {:noreply, done(socket, ArtistProfiles.remove_photo(socket.assigns.scope, id(socket)))}
  end

  def handle_event("use-found", _params, socket) do
    {:noreply, done(socket, ArtistProfiles.use_found_photo(socket.assigns.scope, id(socket)))}
  end

  def handle_event("from-url", %{"url" => url}, socket) do
    {:noreply,
     done(socket, ArtistProfiles.set_photo_from_url(socket.assigns.scope, id(socket), url))}
  end

  def handle_event("validate", _params, socket), do: {:noreply, socket}

  def handle_event("upload", _params, socket) do
    scope = socket.assigns.scope
    artist_id = id(socket)

    results =
      consume_uploaded_entries(socket, :photo, fn %{path: path}, _entry ->
        {:ok, ArtistProfiles.set_photo(scope, artist_id, File.read!(path))}
      end)

    case results do
      [] -> {:noreply, assign(socket, error: "Choose a picture first.")}
      [result | _] -> {:noreply, done(socket, result)}
    end
  end

  def handle_event("pick", %{"index" => index}, socket) do
    with list when is_list(list) <- socket.assigns.candidates,
         {i, ""} <- Integer.parse(index),
         %{} = candidate <- Enum.at(list, i) do
      {:noreply,
       done(socket, ArtistProfiles.choose_candidate(socket.assigns.scope, id(socket), candidate))}
    else
      _ -> {:noreply, assign(socket, error: "That choice is no longer there. Open it again.")}
    end
  end

  @impl true
  def handle_async(:candidates, {:ok, {:ok, found}}, socket),
    do: {:noreply, assign(socket, candidates: found)}

  def handle_async(:candidates, _failed, socket), do: {:noreply, assign(socket, candidates: [])}

  defp id(socket), do: socket.assigns.artist_id

  defp done(socket, :ok), do: assign(socket, open: false, error: nil)
  defp done(socket, {:error, why}), do: assign(socket, error: message(why))

  defp message(:unauthorized), do: "Only an Editor can change the photo."
  defp message(:unreadable), do: "That isn't a picture Cantella can read."
  defp message(:unavailable), do: "That source isn't answering right now. Try again in a moment."
  defp message(:not_found), do: "That artist isn't in the catalogue."

  @impl true
  def render(assigns) do
    ~H"""
    <div id="artist-photo-editor" class="text-sm">
      <button
        :if={!@open}
        id="change-photo"
        type="button"
        phx-click="open"
        phx-target={@myself}
        class="btn btn-ghost btn-xs"
      >
        <.icon name="hero-photo" class="size-3.5" /> Change photo
      </button>

      <div :if={@open} id="photo-panel" class="mt-2 space-y-4 rounded-xl border border-base-300 p-4">
        <div class="flex items-center justify-between gap-3">
          <p class="font-medium">Change the photo</p>
          <button
            id="close-photo"
            type="button"
            phx-click="close"
            phx-target={@myself}
            class="btn btn-ghost btn-xs"
          >
            Close
          </button>
        </div>
        <p class="text-muted">
          Only Cantella's own record changes. Your files and tags are not touched, and a photo
          chosen here is kept when the artist is looked up again.
        </p>
        <p :if={@error} id="photo-error" class="text-error">{@error}</p>

        <div class="flex flex-wrap gap-2">
          <button
            :if={@profile && @profile.photo_hash}
            id="remove-photo"
            type="button"
            phx-click="remove"
            phx-target={@myself}
            class="btn btn-sm"
          >
            <.icon name="hero-trash" class="size-4" /> This photo is wrong: remove it
          </button>
          <button
            :if={@profile && @profile.photo_by_hand}
            id="use-found-photo"
            type="button"
            phx-click="use-found"
            phx-target={@myself}
            class="btn btn-sm btn-ghost"
          >
            Use the one Cantella finds
          </button>
        </div>

        <form id="photo-url-form" phx-submit="from-url" phx-target={@myself} class="flex gap-2">
          <input
            type="url"
            name="url"
            placeholder="Paste the address of a picture"
            autocomplete="off"
            class="input input-sm w-96 max-w-full"
          />
          <button class="btn btn-sm">Use it</button>
        </form>

        <form
          id="photo-upload-form"
          phx-submit="upload"
          phx-change="validate"
          phx-target={@myself}
          class="flex flex-wrap items-center gap-2"
        >
          <.live_file_input upload={@uploads.photo} class="file-input file-input-sm" />
          <button class="btn btn-sm" disabled={@uploads.photo.entries == []}>Upload it</button>
          <span :for={entry <- @uploads.photo.entries} class="text-muted">
            <span :for={err <- upload_errors(@uploads.photo, entry)}>
              {upload_error(err)}
            </span>
          </span>
        </form>

        <div id="photo-candidates" class="space-y-2">
          <p class="font-medium">Or choose one that matches the name</p>
          <p :if={@candidates == :loading} class="text-muted">Looking on Deezer and Wikimedia…</p>
          <p :if={@candidates == []} id="no-photo-candidates" class="text-muted">
            Nothing found under that name. Paste an address or upload a picture instead.
          </p>
          <div :if={is_list(@candidates)} class="flex flex-wrap gap-3">
            <button
              :for={{c, i} <- Enum.with_index(@candidates || [])}
              id={"photo-candidate-#{i}"}
              type="button"
              phx-click="pick"
              phx-value-index={i}
              phx-target={@myself}
              class="group w-28 space-y-1 text-left"
            >
              <img
                src={c.thumb}
                alt=""
                loading="lazy"
                referrerpolicy="no-referrer"
                class="size-28 rounded-lg object-cover ring-1 ring-base-300 group-hover:ring-primary"
              />
              <span class="block truncate text-xs">{c.label}</span>
              <span class="block text-xs text-muted">{c.source}</span>
            </button>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp upload_error(:too_large), do: "That picture is too big (15 MB at most)."
  defp upload_error(:not_accepted), do: "Use a JPG, PNG or WebP picture."
  defp upload_error(_), do: "That picture can't be used."
end
