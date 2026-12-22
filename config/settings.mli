open Core

module File_picker : sig
  type t =
    { include_ignored : bool
    ; max_candidates : int
    ; max_total_path_bytes : int
    }
  [@@deriving sexp, equal]
  val default : t
end

module Startup_layout : sig
  (** A standalone startup layout preset, applied like the palette's [Layout:] entries. *)
  type t =
    | Default
    | Silver
  [@@deriving sexp, equal]
end

type t =
  { completion_enabled : bool
  ; signature_help_enabled : bool
  ; completion_ghost_preview : bool
  ; completion_min_prefix_chars : int
  ; completion_prefer_local_snippets : bool
  ; completion_colors : (string * string) list
  ; line_numbers : bool
  ; relative_line_numbers : bool
  ; soft_wrap : bool
  ; document_decorations : bool
  ; startup_workspace : bool
  ; startup_silver_overview : bool
  ; startup_layout : Startup_layout.t option
  ; silver_auto_connect : bool
  ; restore_session : bool
  ; file_picker : File_picker.t
  ; theme : string
  ; snippets : Cobalt_completion.User_snippets.operation list
  }
[@@deriving sexp, equal]

val default : t

(** Checks and lowercases strict #RRGGBB completion colors for the eleven supported
    roles. Every entry is validated before repeated roles are resolved last-wins.
    Also checks positive file-picker limits, a positive minimum prefix, a nonempty
    theme, and all snippet operations
    against the builtin catalog. Theme existence is
    checked by the screen before applying the snapshot. *)
val validate : t -> t Or_error.t
