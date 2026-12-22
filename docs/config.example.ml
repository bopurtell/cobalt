open Cobalt_config

(* These are the built-in defaults. Keep only the settings you want to change.
   Palette/keybinding changes are session-only. Reload configuration rebuilds
   supported defaults and executes this file again. *)
let () =
  Completion.set_enabled true;
  Completion.set_ghost_preview false;
  Completion.set_min_prefix_chars 1;
  Completion.set_prefer_local_snippets true;
  Signature_help.set_enabled true;
  View.set_line_numbers false;
  View.set_relative_line_numbers false; (* Set both number switches true for hybrid. *)
  View.set_soft_wrap false;
  View.set_document_decorations false;
  View.set_startup_workspace false; (* Set true to start outside Zen. *)
  View.set_startup_silver_overview true; (* Set false to hide it on ordinary launches. *)
  (* View.set_startup_layout `Silver; -- unset by default; see the project rule below. *)
  Silver.set_auto_connect false;
  Session.set_restore true; (* false: do not restore the project's session at startup. *)
  File_picker.set_include_ignored false;
  File_picker.set_max_candidates 50_000;
  File_picker.set_max_total_path_bytes (8 * 1024 * 1024);
  Theme.set "vim-classic"

(* Per-project rules: Project.root/name/has_marker/under describe the opened
   project. Silver projects keep their configuration in a .silver/ directory:
   let () =
     if Project.has_marker ".silver" then begin
       View.set_startup_workspace true;
       View.set_startup_layout `Silver;
       Silver.set_auto_connect true
     end
*)

(* Optional completion-menu overrides (otherwise colors follow the theme):
   let () =
     Completion.set_color ~role:"selected_background" "#283447";
     Completion.set_color ~role:"detail" "#b8d7a3";
     Completion.set_color ~role:"selected_detail" "#c9e8b4"
*)

(* All snippet collections are enabled by default. For example:
   let () =
     Snippets.set_collection_enabled ~collection:"hardcaml" false;
     Snippets.set_collection_enabled ~collection:"hardcaml.design" true

   Snippets.add and Snippets.disable can follow here; see snippets.example.ml.
   Reload configuration validates settings and snippets together. *)
