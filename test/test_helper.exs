Cantella.GatedStorageCheck.setup()
# CI runners are slow: background work in LiveViews (render_async) gets a second.
ExUnit.start(assert_receive_timeout: 1_000)
Ecto.Adapters.SQL.Sandbox.mode(Cantella.Repo, :manual)
