defmodule Cantella.Acquisition.HTTP do
  @moduledoc """
  Requests to Prowlarr and the Download Clients, which run on the user's
  own network: named as Cantella, and with the test plug in tests.
  """

  @version Mix.Project.config()[:version]

  @doc "A Req request with these options."
  def request(options) do
    [
      headers: [user_agent: "Cantella/#{@version}"],
      receive_timeout: 30_000,
      retry: false
    ]
    |> Keyword.merge(options)
    |> Keyword.merge(Application.get_env(:cantella, :acquisition, [])[:req_options] || [])
    |> Req.request()
  end

  @doc "Why a request failed, in words."
  def reason(%Req.Response{status: status}), do: "answered HTTP #{status}"
  def reason(%{reason: :econnrefused}), do: "refused the connection"
  def reason(%{reason: :nxdomain}), do: "isn't a known host name"
  def reason(%{reason: :timeout}), do: "didn't answer in time"
  def reason(%{reason: reason}) when is_atom(reason), do: "couldn't be reached (#{reason})"
  def reason(exception) when is_exception(exception), do: Exception.message(exception)
  def reason(other), do: inspect(other)
end
