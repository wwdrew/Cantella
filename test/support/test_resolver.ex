defmodule Cantella.TestResolver do
  @moduledoc "No test looks a name up on the network."

  def getaddrs(_host, :inet), do: {:ok, [{93, 184, 216, 34}]}
  def getaddrs(_host, _family), do: {:error, :nxdomain}
end
