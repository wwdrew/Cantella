# The web layer calls contexts and their submodules, always with the Scope

The web layer (`lib/cantella_web`) may call a context's submodules (`Catalogue.Grouping`, `Tagging.Locks`, `Discogs.Collection`) directly, not only the top-level façade. Anything that changes data, starts work (a search, a grab, a scan), or reads one User's own data takes the `Scope` first and authorizes inside the context. The web layer never touches `Repo` or builds queries; a test fails if it does.

We chose this over routing every web call through the façades because that meant about 150 pass-through functions that changed nothing about who may do what. Security doesn't come from the module a call goes through. It comes from the context refusing an unauthorized `Scope`. A hidden button is never the guard: LiveView events can be sent by hand. The Wanted page's Search, hidden from Viewers but unchecked behind it, let a Viewer start a search that grabs a download.

Unscoped functions the web layer may call are pure helpers (labels, kinds, formatting) and library-wide reads behind the page's own `on_mount` permission.
