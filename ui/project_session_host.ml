open! Core
open! Async
module Project_session = Cobalt_app.Project_session
module Session = Cobalt_app.Session
module Ui_state = Cobalt_screen.Ui_state
module Severity = Cobalt_error.Error.Severity

(* What a checkpoint follows: tab membership and order, the active tab, the split and
   the layout. Cursors are left out, so cursor-only moves never arm a checkpoint. *)
module Key = struct
  type t =
    { tabs : string list
    ; active : int option
    ; split : Project_session.Buffers.split option
    ; layout : Project_session.Layout.t
    }
  [@@deriving equal]
end

type t =
  { state_dir : string
  ; root : string
  ; restore_at_startup : bool
  ; presentation : Project_session.Layout.presentation option
  ; silver_overview : bool
  ; debounce : Time_ns.Span.t
  ; save : state_dir:string -> Project_session.t -> unit Or_error.t
  ; mutable observed : Ui_state.t option (** Last state given to [observe]. *)
  ; mutable key : Key.t option (** Key of the last state that differed. *)
  ; mutable armed : bool (** A checkpoint timer is running. *)
  ; mutable suppressed : bool (** Forgotten; no write until the key changes. *)
  ; mutable pending : Project_session.t option (** Next write, coalesced. *)
  ; mutable writing : bool
  ; mutable idle : unit Ivar.t (** Filled when no write is pending or running. *)
  ; mutable last_written : Project_session.t option
  ; mutable last_result : unit Or_error.t
  ; mutable final : unit Or_error.t Deferred.t option
  }

let create
  ?(debounce = Time_ns.Span.of_sec 2.)
  ?(save = Project_session.save)
  ?presentation
  ?(silver_overview = false)
  ~state_dir
  ~root
  ~restore_at_startup
  ()
  =
  { state_dir
  ; root
  ; restore_at_startup
  ; presentation
  ; silver_overview
  ; debounce
  ; save
  ; observed = None
  ; key = None
  ; armed = false
  ; suppressed = false
  ; pending = None
  ; writing = false
  ; idle = Ivar.create_full ()
  ; last_written = None
  ; last_result = Ok ()
  ; final = None
  }
;;

let root t = t.root
let restore_at_startup t = t.restore_at_startup

let load t =
  let state_dir = t.state_dir
  and root = t.root in
  In_thread.run (fun () -> Project_session.load ~state_dir ~root)
;;

let prune_in_background t =
  let state_dir = t.state_dir in
  don't_wait_for
    (Deferred.ignore_m
       (Monitor.try_with (fun () ->
          In_thread.run (fun () ->
            ignore (Project_session.prune ~state_dir ~now:(Time_ns.now ()) () : int)))))
;;

(* Notices. *)

let plural n word = if n = 1 then sprintf "1 %s" word else sprintf "%d %ss" n word

let restored_notice ~opened ~skipped =
  match skipped with
  | [] when opened = 0 -> Severity.Info, "Restored session layout"
  | [] -> Severity.Info, sprintf "Restored %s" (plural opened "tab")
  | _ ->
    let shown = List.take skipped 3 in
    let more = List.length skipped - List.length shown in
    let names =
      String.concat ~sep:", " shown
      ^ if more > 0 then sprintf " and %d more" more else ""
    in
    ( Severity.Warning
    , sprintf "Restored %s; skipped %d missing: %s" (plural opened "tab")
        (List.length skipped) names )
;;

let load_notice t ~startup (result : Project_session.Load_result.t) =
  match result with
  | Restorable _ -> None
  | Unreadable _ ->
    Some
      ( Severity.Warning
      , sprintf "Session file was unreadable; moved to %s.bad"
          (Project_session.path ~state_dir:t.state_dir ~root:t.root) )
  | Absent when startup -> None
  | Absent -> Some (Severity.Info, sprintf "No saved session for %s" t.root)
  | Other_root _ when startup -> None
  | Other_root other ->
    Some (Severity.Warning, sprintf "The session file for %s names %s; not restored" t.root other)
;;

let notify ui (severity, text) = Ui_state.notify ui ~source:"session" ~severity text

(* Restore. *)

let startup_layout t (layout : Project_session.Layout.t) =
  let layout =
    Option.value_map t.presentation ~default:layout ~f:(fun presentation ->
      { layout with presentation })
  in
  if t.silver_overview
  then
    { layout with
      visible_tiles =
        List.dedup_and_sort ~compare:String.compare
          (Cobalt_tile.View_id.to_string Cobalt_screen.Silver_overview_tile.id
           :: layout.visible_tiles)
    }
  else layout
;;

let restore t ~startup ui ~width ~height (result : Project_session.Load_result.t) =
  let notice =
    match result with
    | Restorable session ->
      (match
         Or_error.try_with (fun () ->
           let ui, (restored : Session.Restored.t) =
             Ui_state.restore_buffers ui ~width ~height ~root:t.root session.buffers
           in
           let ui =
             Option.value_map session.layout ~default:ui ~f:(fun layout ->
               let layout = if startup then startup_layout t layout else layout in
               Ui_state.restore_layout ui ~width ~height layout)
           in
           ui, restored)
       with
       | Ok (restored_ui, restored) ->
         Some
           ( restored_ui
           , restored_notice ~opened:restored.opened ~skipped:(List.map restored.skipped ~f:fst) )
       | Error error ->
         Some (ui, (Severity.Error, "Session restore failed: " ^ Error.to_string_hum error)))
    | Absent | Other_root _ | Unreadable _ ->
      Option.map (load_notice t ~startup result) ~f:(fun notice -> ui, notice)
  in
  match notice with
  | None -> ui, None
  | Some (ui, notice) -> notify ui notice, Some notice
;;

(* Saving. *)

let snapshot t ui ~now : Project_session.t =
  { root = t.root
  ; saved_at = now
  ; buffers = Session.snapshot_buffers (Ui_state.session ui) ~root:t.root
  ; layout = Some (Ui_state.layout_snapshot ui)
  ; silver_binding = None
  }
;;

let same_contents (a : Project_session.t) (b : Project_session.t) =
  Project_session.equal a { b with saved_at = a.saved_at }
;;

(* One write at a time; [pending] holds only the newest snapshot. *)
let rec drain t =
  match t.pending with
  | None ->
    t.writing <- false;
    Ivar.fill_if_empty t.idle ()
  | Some session ->
    t.pending <- None;
    if Option.exists t.last_written ~f:(same_contents session)
    then drain t
    else (
      let state_dir = t.state_dir
      and save = t.save in
      upon
        (Monitor.try_with_or_error (fun () -> In_thread.run (fun () -> save ~state_dir session)))
        (fun result ->
          let result = Or_error.join result in
          t.last_result <- result;
          if Result.is_ok result then t.last_written <- Some session;
          drain t))
;;

let write t session =
  t.pending <- Some session;
  if not t.writing
  then (
    t.writing <- true;
    if Ivar.is_full t.idle then t.idle <- Ivar.create ();
    drain t)
;;

let key t ui : Key.t =
  let buffers = Session.snapshot_buffers (Ui_state.session ui) ~root:t.root in
  { tabs = List.map buffers.tabs ~f:(fun (tab : Project_session.Tab.t) -> tab.path)
  ; active = buffers.active
  ; split = buffers.split
  ; layout = Ui_state.layout_snapshot ui
  }
;;

(* Constant-time predicates first; the key (paths and layout) only when they differ. *)
let maybe_changed previous ui =
  let a = Ui_state.session previous
  and b = Ui_state.session ui in
  not
    (Session.same_buffer_membership a b
     && Option.equal Cobalt_app.Buffer_id.equal (Session.active_id a) (Session.active_id b)
     && Option.equal
          (fun (x : Session.editor_split) (y : Session.editor_split) ->
            Cobalt_app.Buffer_id.equal x.other y.other
            && Bool.equal x.active_secondary y.active_secondary)
          (Session.editor_split a) (Session.editor_split b)
     && Project_session.Layout.equal
          (Ui_state.layout_snapshot previous)
          (Ui_state.layout_snapshot ui))
;;

let checkpoint t =
  t.armed <- false;
  match t.final, t.observed with
  | Some _, _ | _, None -> ()
  | None, Some _ when t.suppressed -> ()
  | None, Some ui -> write t (snapshot t ui ~now:(Time_ns.now ()))
;;

let observe t ui =
  if Option.is_none t.final && not (Ui_state.exited ui)
  then (
    let previous = t.observed in
    t.observed <- Some ui;
    match previous with
    | None -> t.key <- Some (key t ui)
    | Some previous ->
      if maybe_changed previous ui
      then (
        let key = key t ui in
        if not (Option.equal Key.equal t.key (Some key))
        then (
          t.key <- Some key;
          t.suppressed <- false;
          if not t.armed
          then (
            t.armed <- true;
            upon (Clock_ns.after t.debounce) (fun () -> checkpoint t)))))
;;

let finish t ui =
  match t.final with
  | Some final -> final
  | None ->
    let final =
      if t.suppressed
      then (
        t.pending <- None;
        Ivar.read t.idle >>| fun () -> Ok ())
      else (
        write t (snapshot t ui ~now:(Time_ns.now ()));
        Ivar.read t.idle >>| fun () -> t.last_result)
    in
    t.final <- Some final;
    final
;;

let finish_latest t =
  match t.final, t.observed with
  | Some final, _ -> final
  | None, None -> return (Ok ())
  | None, Some ui -> finish t ui
;;

(* Palette. *)

let restore_command = "session.restore"
let forget_command = "session.forget"

let commands : Cobalt_palette.Catalog.Host_command.t list =
  [ { id = restore_command
    ; title = "Session: Restore last session"
    ; aliases = [ "restore session"; "project session" ]
    }
  ; { id = forget_command
    ; title = "Session: Forget this project's session"
    ; aliases = [ "forget session"; "delete session" ]
    }
  ]
;;

let forget t ui =
  let state_dir = t.state_dir
  and root = t.root in
  (* Suppress at once: a checkpoint already queued must not recreate the file. *)
  t.suppressed <- true;
  t.pending <- None;
  t.key <- Some (key t ui);
  let%map result =
    let%bind () = Ivar.read t.idle in
    Monitor.try_with_or_error (fun () ->
      In_thread.run (fun () -> Project_session.forget ~state_dir ~root))
    >>| Or_error.join
  in
  t.last_written <- None;
  match result with
  | Ok () -> Severity.Info, sprintf "Forgot session for %s" root
  | Error error -> Severity.Error, "Cannot forget session: " ^ Error.to_string_hum error
;;
