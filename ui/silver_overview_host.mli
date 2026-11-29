(** Frontend seam for the optional Silver adapter. The frontend gets display
    rows, captured test selections and opaque share IDs, never Silver protocol
    values. *)

module Display_row = Cobalt_screen.Silver_overview_tile.Display_row
module Field = Cobalt_screen.Silver_overview_tile.Field
module Target = Cobalt_screen.Silver_overview_tile.Target
module Test_action = Cobalt_screen.Silver_overview_tile.Test_action
module Stage = Cobalt_screen.Silver_stage_tile
module Connection = Cobalt_screen.Silver_overview_tile.Connection

module Auto_connect : sig
  (** Result of one Silver auto-connect attempt for the session's project. *)
  type outcome =
    | Connected of { name : string; project_root : string }
    | Ambiguous of int  (** Several live offers for this project; none chosen. *)
    | No_share of { error : string option }
    | Failed of string  (** The single matching offer did not verify. *)
    | Already_bound  (** An existing binding is never replaced. *)
    | Superseded  (** A newer connect or auto-connect request, or shutdown. *)
  [@@deriving sexp_of, equal]

  (** The notice to show, as [(severity, text, history)]; [None] for [Superseded]. *)
  val notice : outcome -> (Cobalt_error.Error.Severity.t * string * bool) option
end

type binding =
  { endpoint : string
  ; project_root : string
  ; run : string option
  }

type t =
  { rows : unit -> Display_row.t list
  ; connection_status : unit -> Cobalt_screen.Status_field.Silver.t
    (** Cached verified binding and latest connection attempt; no I/O. *)
  ; targets : unit -> Target.t list
  ; status_first : unit -> bool
  ; test_action : unit -> Test_action.t
  ; apply_settings : Target.t -> (string * string) list -> (unit, string) result
  ; launch : Target.t -> (string, string) result Async.Deferred.t
  ; stages : unit -> Stage.Snapshot.t
  ; launch_stage : Stage.Intent.t -> (string, string) result Async.Deferred.t
  ; set_stage_visible : bool -> unit
  ; watch_stage : Stage.Watch.t -> (unit, string) result
  ; connections : generation:int -> Connection.lookup Async.Deferred.t
  ; connect : Connection.selection -> (string, string) result option Async.Deferred.t
  ; show : unit -> unit
  ; hide : unit -> unit
  ; refresh : unit -> unit
  ; revision : unit -> int
  ; await_change : after:int -> unit Async.Deferred.t
  ; shutdown : unit -> unit
  ; kickoff : Silver_kickoff_host.t option
  ; auto_connect : (project_root:string -> Auto_connect.outcome Async.Deferred.t) option
  }
(** [rows], [connection_status], [targets], [test_action], [stages], and
    [revision] are synchronous cached reads. [launch_stage] is the single revalidating stage dispatch for
    both the checklist and the three exact aliases.
    [set_stage_visible] controls local ASIC polling, not the test attempt
    observer. [watch_stage] changes or refreshes observation only.
    [apply_settings] atomically updates session settings without running a test.
    [launch] is the single dispatch for both tile and palette. Both must validate
    the captured digest against the current binding and catalog. Launch results
    are display-ready and distinguish rejection from unconfirmed delivery.
     [connect] verifies a new binding before replacing the current one, and
     returns [None] for superseded requests. [hide]
    may abandon local observation, but not the command binding or pending launches.
    [shutdown] permanently stops local observation and is idempotent.
    [auto_connect] is [None] when the factory was given an explicit binding
    (CLI flags win). Otherwise it reads the live share offers (no daemon is
    contacted or started by the lookup), keeps those whose canonical project root
    equals [project_root], and connects through the share path only when exactly
    one matches and nothing is bound or connecting. It never retries. *)

type factory = (test_default:(string * string option) option -> binding option -> t) option

val entry : t option -> Cobalt_screen.View_registry.Entry.t
val stage_entry : t option -> Cobalt_screen.View_registry.Entry.t
val synchronize : Cobalt_screen.Ui_state.t -> t -> Cobalt_screen.Ui_state.t
val take_stage_intents
  : Cobalt_screen.Ui_state.t -> Cobalt_screen.Ui_state.t * Stage.Intent.t list
val take_stage_watches
  : Cobalt_screen.Ui_state.t -> Cobalt_screen.Ui_state.t * Stage.Watch.t list
val take_intents : Cobalt_screen.Ui_state.t
  -> Cobalt_screen.Ui_state.t * Cobalt_screen.Silver_overview_tile.Intent.t list
