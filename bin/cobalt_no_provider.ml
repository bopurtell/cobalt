let () =
  Cobalt_cli.run
    ~document_decorations:Cobalt_ui.Document_decoration_host.Factory.unavailable
    ~silver_overview:None ()
