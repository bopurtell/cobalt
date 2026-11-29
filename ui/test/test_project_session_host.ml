open! Core
open! Async
module Host = Cobalt_ui.Project_session_host
module Project_session = Cobalt_app.Project_session
module Ui_state = Cobalt_screen.Ui_state

let width = 120
let height = 40

let print_notice (severity, text) =
  print_s [%message (severity : Cobalt_error.Error.Severity.t) text]
;;

let%expect_test "restore notices" =
  print_notice (Host.restored_notice ~opened:0 ~skipped:[]);
  print_notice (Host.restored_notice ~opened:1 ~skipped:[]);
  print_notice (Host.restored_notice ~opened:6 ~skipped:[]);
  print_notice (Host.restored_notice ~opened:4 ~skipped:[ "a.ml"; "b.ml" ]);
  print_notice (Host.restored_notice ~opened:0 ~skipped:[ "a"; "b"; "c"; "d"; "e" ]);
  [%expect
    {|
    ((severity Info) "Restored session layout")
    ((severity Info) "Restored 1 tab")
    ((severity Info) "Restored 6 tabs")
    ((severity Warning) "Restored 4 tabs; skipped 2 missing: a.ml, b.ml")
    ((severity Warning) "Restored 0 tabs; skipped 5 missing: a, b, c and 2 more")
    |}];
  let host = Host.create ~state_dir:"/state" ~root:"/project" ~restore_at_startup:true () in
  let show ~startup result =
    print_s
      [%sexp
        (Host.load_notice host ~startup result
         : (Cobalt_error.Error.Severity.t * string) option)]
  in
  show ~startup:true Absent;
  show ~startup:true (Other_root "/elsewhere");
  show ~startup:false Absent;
  show ~startup:false (Other_root "/elsewhere");
  show ~startup:true (Unreadable (Error.of_string "bad"));
  [%expect
    {|
    ()
    ()
    ((Info "No saved session for /project"))
    ((Warning "The session file for /project names /elsewhere; not restored"))
    ((Warning
      "Session file was unreadable; moved to /state/sessions/2ca1f4ebdc59348f.sexp.bad"))
    |}];
  return ()
;;

(* A real directory session with three files, driven without a terminal. *)
let fixture () =
  let root = Filename_unix.realpath (Filename_unix.temp_dir "cobalt-session-host" "") in
  List.iter [ "a.txt"; "b.txt"; "c.txt" ] ~f:(fun name ->
    Out_channel.write_all (Filename.concat root name) ~data:"one\ntwo\nthree\n");
  let controller =
    Cobalt_app.Startup.open_path ~cell_width:Cobalt_screen.Cell_map.width root |> Or_error.ok_exn
  in
  root, Ui_state.create controller
;;

let tab path : Project_session.Tab.t = { path; line = 1; column = 1 }

let open_tabs ui ~root paths =
  fst
    (Ui_state.restore_buffers ui ~width ~height ~root
       { tabs = List.map paths ~f:tab; active = Some (List.length paths - 1); split = None })
;;

let keys ui text =
  fst
    (Ui_state.apply_all ui ~width ~height
       (List.map (String.to_list text) ~f:(fun c -> Ui_state.Input.Key (Cobalt_input.Key.char c))))
;;

let recorder () =
  let writes = Queue.create () in
  let save ~state_dir:_ (session : Project_session.t) =
    Queue.enqueue writes session;
    Ok ()
  in
  writes, save
;;

let drain_writes writes =
  let all = Queue.to_list writes in
  Queue.clear writes;
  List.map all ~f:(fun (session : Project_session.t) ->
    List.map session.buffers.tabs ~f:(fun tab -> sprintf "%s:%d" tab.path tab.line))
;;

let debounce = Time_ns.Span.of_ms 30.
let settle () = Clock_ns.after (Time_ns.Span.of_ms 120.)

let%expect_test "checkpoint: debounced, coalesced, ignores cursor moves; quit write is last" =
  let root, ui = fixture () in
  let writes, save = recorder () in
  let host = Host.create ~debounce ~save ~state_dir:"/unused" ~root ~restore_at_startup:false () in
  Host.observe host ui;
  let ui = open_tabs ui ~root [ "a.txt" ] in
  Host.observe host ui;
  let ui = open_tabs ui ~root [ "a.txt"; "b.txt" ] in
  Host.observe host ui;
  let%bind () = settle () in
  print_s [%sexp (drain_writes writes : string list list)];
  [%expect {| ((a.txt:1 b.txt:1)) |}];
  (* Cursor-only moves keep the key, so they arm no checkpoint. *)
  let ui = keys ui "jj" in
  Host.observe host ui;
  let%bind () = settle () in
  print_s [%sexp (drain_writes writes : string list list)];
  [%expect {| () |}];
  (* A change arms a checkpoint; quitting first wins, and the timer writes nothing. *)
  let ui = open_tabs ui ~root [ "c.txt" ] in
  Host.observe host ui;
  let%bind result = Host.finish host ui in
  print_s [%sexp (result : unit Or_error.t)];
  let%bind () = settle () in
  print_s [%sexp (drain_writes writes : string list list)];
  [%expect {|
    (Ok ())
    ((a.txt:1 b.txt:3 c.txt:1))
    |}];
  let%bind (_ : unit Or_error.t) = Host.finish host ui in
  Host.observe host (open_tabs ui ~root [ "a.txt" ]);
  let%bind () = settle () in
  print_s [%sexp (drain_writes writes : string list list)];
  [%expect {| () |}];
  return ()
;;

let%expect_test "forget suppresses saving until the next change" =
  let root, ui = fixture () in
  let state_dir = Filename_unix.temp_dir "cobalt-session-state" "" in
  let writes, save = recorder () in
  let host = Host.create ~debounce ~save ~state_dir ~root ~restore_at_startup:false () in
  Host.observe host ui;
  let ui = open_tabs ui ~root [ "a.txt" ] in
  Host.observe host ui;
  let%bind notice = Host.forget host ui in
  print_s [%sexp (String.is_prefix (snd notice) ~prefix:"Forgot session for " : bool)];
  let%bind () = settle () in
  let%bind result = Host.finish host (keys ui "j") in
  print_s [%sexp (result : unit Or_error.t), (drain_writes writes : string list list)];
  [%expect {|
    true
    ((Ok ()) ())
    |}];
  let host = Host.create ~debounce ~save ~state_dir ~root ~restore_at_startup:false () in
  Host.observe host ui;
  let%bind (_ : _) = Host.forget host ui in
  let ui = open_tabs ui ~root [ "a.txt"; "b.txt" ] in
  Host.observe host ui;
  let%bind result = Host.finish host ui in
  print_s [%sexp (result : unit Or_error.t), (drain_writes writes : string list list)];
  [%expect {| ((Ok ()) ((a.txt:1 b.txt:1))) |}];
  return ()
;;

let%expect_test "a failed write is reported by finish" =
  let root, ui = fixture () in
  let save ~state_dir:_ _ = Or_error.error_string "disk full" in
  let host = Host.create ~debounce ~save ~state_dir:"/unused" ~root ~restore_at_startup:false () in
  let%bind result = Host.finish host ui in
  print_s [%sexp (result : unit Or_error.t)];
  [%expect {| (Error "disk full") |}];
  return ()
;;
