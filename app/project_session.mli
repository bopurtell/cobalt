open! Core

(** Per-project session state: where I was, never what I prefer.

    A session file records the open file tabs (paths, cursors), the editor split and
    the workspace layout of one project, so a later launch in that project can
    restore them. It never records a configuration setting ({!Cobalt_config_runtime}
    owns those) and never records buffer contents.

    Files live in [<state_dir>/sessions/<key>.sexp]; see {!state_dir} and {!path}.
    Each file names its own canonical root, and {!load} ignores a file whose root
    differs from the requested one. Design: cobalt-dev/project-sessions.md. *)

(** One file tab. [path] is relative to the session root when the file is strictly
    below it, otherwise absolute. [line] and [column] are one-based, with [column]
    a terminal display column, exactly as {!Session.Open_location.position}. *)
module Tab : sig
  type t =
    { path : string
    ; line : int
    ; column : int
    }
  [@@deriving sexp, equal]
end

module Buffers : sig
  (** [other] indexes [tabs]; [active_secondary] as {!Session.editor_split}. *)
  type split =
    { other : int
    ; active_secondary : bool
    }
  [@@deriving sexp, equal]

  (** [tabs] in tab order; [active] indexes [tabs] and is [None] only when [tabs] is
      empty. *)
  type t =
    { tabs : Tab.t list
    ; active : int option
    ; split : split option
    }
  [@@deriving sexp, equal]

  val empty : t
end

(** Workspace arrangement. Restored by applying [preset] (when present, through the
    ordinary layout-preset path), then [presentation], then [tiles]. Tile names are
    stable view identifiers chosen by the screen layer; unknown names are ignored on
    restore so older or newer files never fail. *)
module Layout : sig
  type presentation =
    | Workspace
    | Zen
    | Bare
  [@@deriving sexp, equal]

  type preset =
    | Default
    | Silver
  [@@deriving sexp, equal]

  type t =
    { presentation : presentation
    ; preset : preset option (** Last layout preset applied in the session, if any. *)
    ; visible_tiles : string list (** Sorted, deduplicated. *)
    ; directory_side : bool (** Side directory browser shown. *)
    }
  [@@deriving sexp, equal]
end

(** Last successful Silver binding: a hint for later auto-connect, never used to
    connect by itself. Phase 1 writes [None]. *)
module Silver_binding : sig
  type t =
    { endpoint : string
    ; project_root : string
    }
  [@@deriving sexp, equal]
end

type t =
  { root : string (** Canonical absolute project root. *)
  ; saved_at : Time_ns.Alternate_sexp.t
  ; buffers : Buffers.t
  ; layout : Layout.t option
  ; silver_binding : Silver_binding.t option
  }
[@@deriving sexp_of, equal]

(** Current on-disk format version. Files of any other version are treated as
    unreadable (see {!load}). *)
val version : int

(** {1 Locations} *)

(** [$XDG_STATE_HOME/cobalt] when that is an absolute nonempty path, else
    [$HOME/.local/state/cobalt]; [None] when neither is usable. *)
val state_dir : getenv:(string -> string option) -> string option

(** The project root for a startup [path] (a file or a directory, relative paths
    resolved against the current directory): the nearest directory, starting at
    [path] itself for a directory or its parent for a file, that contains [.git]
    (file or directory) or [dune-project]; the starting directory when there is no
    marker. Canonicalized with realpath when possible. Same markers as the file
    picker's [Project_root.find]. *)
val project_root : string -> string

(** Stable file key for a canonical root: 16 lowercase hex characters of its MD5. *)
val key : root:string -> string

(** [<state_dir>/sessions/<key root>.sexp]. *)
val path : state_dir:string -> root:string -> string

(** {1 Encoding} *)

val to_string : t -> string

(** Rejects other versions, malformed text, out-of-range indices, nonpositive
    positions and empty paths. *)
val of_string : string -> t Or_error.t

(** {1 Storage} *)

module Load_result : sig
  type nonrec t =
    | Restorable of t
    | Absent
    | Other_root of string (** File exists but names this other root; left alone. *)
    | Unreadable of Error.t (** Renamed to [<path>.bad] (replacing an older one). *)
  [@@deriving sexp_of]
end

(** Never raises. *)
val load : state_dir:string -> root:string -> Load_result.t

(** Atomic: write a temporary file in the same directory, fsync, rename. Creates
    [<state_dir>/sessions] (mode 0o700) as needed. Never raises; errors describe the
    path and cause. *)
val save : state_dir:string -> t -> unit Or_error.t

(** Remove this root's session file. Absent is success. *)
val forget : state_dir:string -> root:string -> unit Or_error.t

(** Delete [*.sexp] and [*.sexp.bad] files in [<state_dir>/sessions] whose mtime is
    older than [max_age] before [now]. At most once per day: records the last run in
    [<state_dir>/sessions/.pruned] and returns immediately when that is recent.
    Never raises; returns the number of files removed. *)
val prune : ?max_age:Time_ns.Span.t -> state_dir:string -> now:Time_ns.t -> unit -> int
