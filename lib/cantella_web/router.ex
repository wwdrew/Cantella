defmodule CantellaWeb.Router do
  use CantellaWeb, :router

  import CantellaWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {CantellaWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug CantellaWeb.CSP
    plug :fetch_current_scope
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  # Before login: first-run setup and the login form.
  scope "/", CantellaWeb do
    pipe_through [:browser, :redirect_if_user_is_authenticated]

    get "/setup", SetupController, :new
    post "/setup", SetupController, :create
    get "/login", SessionController, :new
    post "/login", SessionController, :create
  end

  scope "/", CantellaWeb do
    pipe_through [:browser, :require_authenticated_user]

    delete "/logout", SessionController, :delete
    get "/settings/export", ExportController, :show
    get "/artwork/:hash", ArtworkController, :show
    get "/artwork/original/:hash", ArtworkController, :original

    # Each LiveView declares the permission it needs with
    # `on_mount {CantellaWeb.UserAuth, {:require, action}}`.
    live_session :authenticated,
      on_mount: [
        {CantellaWeb.UserAuth, :require_authenticated},
        {CantellaWeb.NavCounts, :default}
      ] do
      live "/", OverviewLive
      live "/admin/users", Admin.UsersLive
      live "/settings/storage-roots", Settings.StorageRootsLive
      live "/settings/integrations", Settings.IntegrationsLive
      live "/settings/conversion", Settings.ConversionLive
      live "/settings/rips", Settings.RipsLive
      live "/settings/backups", Settings.BackupLive
      live "/settings/replaygain", Settings.ReplayGainLive
      live "/settings/metadata-rules", Settings.MetadataRulesLive
      live "/settings/acquisition", Settings.AcquisitionLive
      live "/settings/download-rules", Settings.DownloadRulesLive
      live "/wanted", WantedLive
      live "/recycle-bin", RecycleBinLive
      live "/downloads", Downloads.DownloadsLive
      live "/downloads/search", Downloads.SearchLive
      live "/downloads/:id", Downloads.DownloadLive
      live "/settings/you", Settings.YourSettingsLive
      live "/library/import", Library.ImportLive
      live "/library/files", Library.AudioFilesLive
      live "/library/files/:id", Library.AudioFileLive
      live "/library/acoustid", Catalogue.AcoustIDDoubtfulLive
      live "/artists", Catalogue.ArtistsLive
      live "/artists/discogs", Catalogue.DiscogsCandidatesLive
      live "/artists/duplicates", Catalogue.DuplicateArtistsLive
      live "/artists/add", AddArtistLive
      live "/artists/:id", Catalogue.ArtistLive
      live "/releases", Catalogue.ReleasesLive
      live "/your-discogs", Catalogue.YourDiscogsLive
      live "/releases/discogs", Catalogue.EditionsLive, :discogs
      live "/releases/musicbrainz", Catalogue.EditionsLive, :musicbrainz
      live "/releases/suggestions", Catalogue.SuggestedValuesLive
      live "/releases/conflicts/:source", Catalogue.LinkConflictsLive
      live "/releases/matches", Catalogue.MatchReviewLive
      live "/releases/artwork", Catalogue.ArtworkLive
      live "/releases/rips", Catalogue.RipsLive
      live "/releases/rename", Catalogue.RenameAllLive
      live "/releases/replaygain", Catalogue.ReplayGainLive
      live "/releases/artwork/fix", Catalogue.ArtworkFixLive
      live "/releases/convert", Catalogue.ReleaseConvertLive
      live "/albums/:id", Catalogue.AlbumLive
      live "/box-sets", Catalogue.BoxSetsLive
      live "/box-sets/:id", Catalogue.BoxSetLive
      live "/releases/:id/artwork", Catalogue.ArtworkFixLive
      live "/releases/:id", Catalogue.ReleaseLive
      live "/releases/:id/edit", Catalogue.ReleaseEditLive
      live "/releases/:id/move", Catalogue.ReleaseMoveLive
      live "/releases/:id/rename", Catalogue.ReleaseRenameLive
      live "/releases/:id/convert", Catalogue.ReleaseConvertLive
      live "/releases/:id/revert", Catalogue.RevertLive, :release
      live "/artists/:id/revert", Catalogue.RevertLive, :artist
      live "/artists/:id/edit", Catalogue.ArtistEditLive
      live "/artists/:id/split", Catalogue.ArtistSplitLive
      live "/artists/:id/albums/:type/:item", Catalogue.DiscographyAlbumLive

      live "/artists/:id/albums/:type/:item/versions/:source/:version",
           Catalogue.DiscographyVersionLive

      live "/library/files/:id/revert", Catalogue.RevertLive, :file
      live "/renames", Renaming.RenamesLive
      live "/renames/:id", Renaming.RenameLive
      live "/conversions/copies", Catalogue.CopiesLive
      live "/conversions/:id", Catalogue.ConversionLive
      live "/tags/history", Tagging.TagHistoryLive
      live "/activity", ActivityJobsLive
      live "/metadata", MetadataLive
      live "/metadata/fill", MetadataFillLive
      live "/discover", DiscoverLive
      live "/tags/changes/:id", Tagging.TagChangeLive
      live "/search", Catalogue.SearchLive
    end
  end

  # Other scopes may use custom stacks.
  # scope "/api", CantellaWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:cantella, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard",
        metrics: CantellaWeb.Telemetry,
        csp_nonce_assign_key: :csp_nonce

      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
