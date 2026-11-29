(** Standalone project-session persistence: restore at startup or on request, a
    debounced checkpoint while the editor runs, and a final write on quit.

    Only the standalone CLI creates one ({!Editor_view.run}'s [project_session]);
    hosted, embedded and [--main-editor] editors have none, so they never read or
    write session files. File I/O runs in Async threads, one write at a time; a
    newer snapshot replaces a queued one, and once {!finish} starts no checkpoint is
    accepted, so the final write is never overtaken. Design:
    cobalt-dev/project-sessions.md. *)

open! Core
module Project_session = Cobalt_app.Project_session

type t

(** [restore_at_startup]: restore when the editor mounts (a directory launch without
    [--no-restore]). [presentation] and [silver_overview] are explicit CLI choices
    ([--workspace], [--bare], [--silver-*]) that beat the restored presentation, and
    the restored Silver overview tile, at startup only. [save] defaults to
    {!Project_session.save}; [debounce] to two seconds. *)
val create
  :  ?debounce:Time_ns.Span.t
  -> ?save:(state_dir:string -> Project_session.t -> unit Or_error.t)
  -> ?presentation:Project_session.Layout.presentation
  -> ?silver_overview:bool
  -> state_dir:string
  -> root:string
  -> restore_at_startup:bool
  -> unit
  -> t

val root : t -> string
val restore_at_startup : t -> bool

(** Read this root's session (in a thread). *)
val load : t -> Project_session.Load_result.t Async.Deferred.t

(** Prune old session files in the background, at most once a day; never fails. *)
val prune_in_background : t -> unit

(** Apply a loaded session: {!Cobalt_screen.Ui_state.restore_buffers}, then
    {!Cobalt_screen.Ui_state.restore_layout}, then one notification. [startup]
    applies the explicit CLI presentation choices and stays silent for an absent
    session or one naming another root. Never raises. Also returns the notification
    posted, if any. *)
val restore
  :  t
  -> startup:bool
  -> Cobalt_screen.Ui_state.t
  -> width:int
  -> height:int
  -> Project_session.Load_result.t
  -> Cobalt_screen.Ui_state.t * (Cobalt_error.Error.Severity.t * string) option

(** {1 Palette} *)

(** [Session: Restore last session] and [Session: Forget this project's session]. *)
val commands : Cobalt_palette.Catalog.Host_command.t list

val restore_command : string
val forget_command : string

(** Delete this root's session file (in a thread) and suppress saving until the
    next tab, split or layout change, so forgetting and then quitting leaves no file.
    Returns the notification. *)
val forget : t -> Cobalt_screen.Ui_state.t -> (Cobalt_error.Error.Severity.t * string) Async.Deferred.t

(** {1 Saving} *)

(** Call after each transition with the running state. The first call records the
    baseline; later calls arm one checkpoint [debounce] after the first change to
    tab membership, the active tab, the split or the layout. Cursor-only moves do
    not arm it. Ignored after {!finish}. *)
val observe : t -> Cobalt_screen.Ui_state.t -> unit

(** Final write of [ui] (normally the state after a successful quit), after any write
    in progress; idempotent (later calls return the first result). Skipped while
    saving is suppressed by {!forget}. *)
val finish : t -> Cobalt_screen.Ui_state.t -> unit Or_error.t Async.Deferred.t

(** {!finish} with the last observed state, for process shutdown (signals); [Ok]
    when nothing was observed. *)
val finish_latest : t -> unit Or_error.t Async.Deferred.t

(** The session as it would be written now. *)
val snapshot : t -> Cobalt_screen.Ui_state.t -> now:Time_ns.t -> Project_session.t

(** {1 Notices} *)

(** The restore notification: ["Restored 6 tabs"], or with skips
    ["Restored 4 tabs; skipped 2 missing: a.ml, b.ml"] (at most three names, then
    ["and N more"]); ["Restored session layout"] for a session without tabs. Warning
    when anything was skipped. *)
val restored_notice
  :  opened:int
  -> skipped:string list
  -> Cobalt_error.Error.Severity.t * string

(** The notification for a load result before restoring, if any: unreadable files
    always; absent and other-root only when not at startup. *)
val load_notice
  :  t
  -> startup:bool
  -> Project_session.Load_result.t
  -> (Cobalt_error.Error.Severity.t * string) option
