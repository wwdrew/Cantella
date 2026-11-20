defmodule Cantella.Media.Mutagen do
  @moduledoc """
  Reads and writes tags through one long-lived mutagen process (ADR-0002), talking JSON
  over a `{:packet, 4}` port to `priv/python/cantella_tags.py`.

  Requests are handled one at a time. Python is started on first use and
  restarted if it crashes or a request times out, so a bad file costs one
  error, not the reader.
  """
  use GenServer

  @request_timeout 30_000

  @type result :: %{tag_format: String.t() | nil, tags: map(), pictures: [map()]}

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @spec read(GenServer.server(), String.t()) :: {:ok, result} | {:error, String.t()}
  def read(server \\ __MODULE__, path) do
    with {:ok, result} <- request(server, %{op: "read", path: path}) do
      {:ok,
       %{tag_format: result["tag_format"], tags: result["tags"], pictures: result["pictures"]}}
    end
  end

  @doc "The embedded front cover (else the first picture), or nil if there are none."
  @spec front_cover(GenServer.server(), String.t()) ::
          {:ok, %{mime: String.t(), data: binary()} | nil} | {:error, String.t()}
  def front_cover(server \\ __MODULE__, path) do
    case request(server, %{op: "front_cover", path: path}) do
      {:ok, nil} -> {:ok, nil}
      {:ok, %{"mime" => mime, "data" => data}} -> {:ok, %{mime: mime, data: Base.decode64!(data)}}
      {:error, _} = error -> error
    end
  end

  @doc """
  Every embedded picture, in order: `%{type: 0..20, mime, description, data}`.
  MP4 covers are all front covers.
  """
  @spec pictures(GenServer.server(), String.t()) :: {:ok, [map()]} | {:error, String.t()}
  def pictures(server \\ __MODULE__, path) do
    with {:ok, pictures} <- request(server, %{op: "pictures", path: path}) do
      {:ok,
       for p <- pictures do
         %{
           type: p["type"],
           mime: p["mime"],
           description: p["description"],
           data: Base.decode64!(p["data"])
         }
       end}
    end
  end

  @doc """
  Changes the tags of the file at `path` in place: deletes the `delete`
  keys, then sets each key in `set` to its values. `tag_format` is
  `"vorbis"`, `"id3"` (saved as ID3v2.4, ADR-0002; also WAV/AIFF), `"mp4"`,
  or `"ape"` (WavPack). When `pictures` is a list
  (`%{"type", "mime", "description", "file"}`, the image read from `file`),
  the file's pictures become exactly those. Callers write to a copy and
  verify it before it replaces the real file.
  """
  @spec write(GenServer.server(), String.t(), String.t(), map(), [String.t()], [map()] | nil) ::
          :ok | {:error, String.t()}
  def write(server \\ __MODULE__, path, tag_format, set, delete, pictures \\ nil) do
    case request(server, %{
           op: "write",
           path: path,
           tag_format: tag_format,
           set: set,
           delete: delete,
           pictures: pictures
         }) do
      {:ok, nil} -> :ok
      {:error, _} = error -> error
    end
  end

  @doc "The mutagen version, proving the reader starts. Used by the image check in CI."
  def version(server \\ __MODULE__) do
    with {:ok, %{"mutagen" => version}} <- request(server, %{op: "ping"}), do: {:ok, version}
  end

  @doc "Starts a throwaway reader, pings it and stops it. For `bin/cantella eval`."
  def self_test do
    {:ok, pid} = GenServer.start(__MODULE__, [])
    result = version(pid)
    GenServer.stop(pid)
    result
  end

  defp request(server, request) do
    GenServer.call(server, {:request, request}, @request_timeout + 5_000)
  catch
    :exit, _ -> {:error, "Tag reader unavailable"}
  end

  ## Server

  @impl true
  def init(opts) do
    {:ok,
     %{
       port: nil,
       current: nil,
       queue: :queue.new(),
       timeout: Keyword.get(opts, :timeout, @request_timeout)
     }}
  end

  @impl true
  def handle_call({:request, request}, from, state) do
    {:noreply, state |> Map.update!(:queue, &:queue.in({from, request}, &1)) |> next()}
  end

  @impl true
  def handle_info({port, {:data, data}}, %{port: port, current: {from, timer, _token}} = state) do
    Process.cancel_timer(timer)

    reply =
      case Jason.decode!(data) do
        %{"ok" => true, "result" => result} -> {:ok, result}
        %{"ok" => false, "error" => error} -> {:error, error}
      end

    GenServer.reply(from, reply)
    {:noreply, next(%{state | current: nil})}
  end

  def handle_info({port, {:exit_status, _status}}, %{port: port} = state) do
    {:noreply, state |> fail_current("Tag reader crashed") |> Map.put(:port, nil) |> next()}
  end

  def handle_info({:timeout, token}, %{current: {_from, _timer, token}, port: port} = state) do
    Port.close(port)
    {:noreply, state |> fail_current("Timed out reading tags") |> Map.put(:port, nil) |> next()}
  end

  # Messages from a port we've already replaced.
  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{port: port}) when is_port(port), do: Port.close(port)
  def terminate(_reason, _state), do: :ok

  defp next(%{current: nil} = state) do
    case :queue.out(state.queue) do
      {:empty, _} ->
        state

      {{:value, {from, request}}, queue} ->
        state = %{state | queue: queue}

        case ensure_port(state) do
          {:ok, state} ->
            Port.command(state.port, Jason.encode!(request))
            token = make_ref()
            timer = Process.send_after(self(), {:timeout, token}, state.timeout)
            %{state | current: {from, timer, token}}

          {:error, message} ->
            GenServer.reply(from, {:error, message})
            next(state)
        end
    end
  end

  defp next(state), do: state

  defp fail_current(%{current: nil} = state, _message), do: state

  defp fail_current(%{current: {from, timer, _token}} = state, message) do
    Process.cancel_timer(timer)
    GenServer.reply(from, {:error, message})
    %{state | current: nil}
  end

  defp ensure_port(%{port: port} = state) when is_port(port), do: {:ok, state}

  defp ensure_port(state) do
    python = Application.fetch_env!(:cantella, :python)
    script = Application.app_dir(:cantella, "priv/python/cantella_tags.py")

    case System.find_executable(python) do
      nil ->
        {:error, "Python not found (#{python})"}

      executable ->
        port =
          Port.open({:spawn_executable, executable}, [
            :binary,
            :exit_status,
            {:packet, 4},
            args: ["-I", script]
          ])

        {:ok, %{state | port: port}}
    end
  end
end
