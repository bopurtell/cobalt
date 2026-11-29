(* Project-session buffers ([Session.snapshot_buffers], [Session.restore_buffers]):
   tabs, cursors, the active tab and the editor split survive a snapshot/restore
   round trip; missing files are skipped, stale cursors clamped. *)

open! Core
open Cobalt_core
open Cobalt_app
module P = Project_session

let width = Cell_width.f

let with_dir f =
  let root = Temp_fixture.scratch_dir "cobalt-session-project-" in
  let outside = Temp_fixture.scratch_dir "cobalt-session-outside-" in
  Exn.protect
    ~f:(fun () -> f root outside)
    ~finally:(fun () ->
      List.iter [ root; outside ] ~f:(fun d ->
        ignore (Core_unix.system (sprintf "rm -rf %s" (Filename.quote d)) : Core_unix.Exit_or_signal.t)))
;;

let write path text =
  Core_unix.mkdir_p (Filename.dirname path);
  Out_channel.write_all path ~data:text
;;

let start path =
  Session.create ~cell_width:width (Startup.open_path ~cell_width:width path |> Or_error.ok_exn)
;;

let open_ t path = fst (Session.open_or_activate ~must_exist:true t path |> Or_error.ok_exn)

let keys t notation =
  List.fold (Key_notation.keys notation) ~init:t ~f:(fun t input ->
    let t, _, _ = Session.handle_input t input in
    t)
;;

(* Put the active cursor at a display position, as a location request would. *)
let go t ~line ~column =
  let c = Option.value_exn (Session.active_controller t) in
  Session.replace_active t (Controller.jump c ~line ~column |> Or_error.ok_exn)
;;

let editor t = Controller.editor (Option.value_exn (Session.active_controller t))
let text t = Text_buffer.to_string (Editor.text (editor t))
let active_path t = Option.value_exn (Editor.path (editor t))

let rel ~root path =
  Option.value (String.chop_prefix path ~prefix:(root ^ "/")) ~default:path
;;

let print_buffers ?(outside = "\000") (b : P.Buffers.t) =
  let tabs =
    List.map b.tabs ~f:(fun tab ->
      { tab with path = String.substr_replace_all tab.path ~pattern:outside ~with_:"$OUT" })
  in
  print_s [%sexp ({ b with tabs } : P.Buffers.t)]
;;

let print_restored ~root ~outside (r : Session.Restored.t) =
  let scrub s =
    String.substr_replace_all s ~pattern:root ~with_:"$ROOT"
    |> String.substr_replace_all ~pattern:outside ~with_:"$OUT"
  in
  printf "opened %d\n" r.opened;
  List.iter r.skipped ~f:(fun (path, e) ->
    printf "skipped %s: %s\n" (scrub path) (scrub (Error.to_string_hum e)))
;;

let describe ?(outside = "\000") ~root t =
  let path id =
    Option.bind (Session.find t id) ~f:(fun c -> Editor.path (Controller.editor c))
    |> Option.value_map ~default:"?" ~f:(rel ~root)
    |> String.substr_replace_all ~pattern:outside ~with_:"$OUT"
  in
  let split =
    Option.map (Session.editor_split t) ~f:(fun s -> path s.other, s.active_secondary)
  in
  print_s
    [%message
      ""
        ~tabs:(List.map (Session.buffers t) ~f:(fun (id, _) -> path id) : string list)
        ~active:(Option.map (Session.active_id t) ~f:path : string option)
        (split : (string * bool) option)
        ~directory:(Option.is_some (Session.directory_buffer t) : bool)]
;;

let fixture root outside =
  write (Filename.concat root "a.ml") "let a = 1\nlet aa = 2\nlet aaa = 3\n";
  write (Filename.concat root "sub/b.ml") "b1\nb22\nb333\n";
  write (Filename.concat root "wide.txt") "é界x\n\t界z\tq\n";
  write (Filename.concat outside "o.txt") "outside\nfile\n";
  Core_unix.mkdir_p (Filename.concat root "dir")
;;

let%expect_test "snapshot: tab order, relative/absolute paths, cursors, no directory buffers" =
  with_dir (fun root outside ->
    fixture root outside;
    let t = start root in
    let t = open_ t (Filename.concat root "a.ml") in
    let t = go t ~line:2 ~column:5 in
    let t = open_ t (Filename.concat outside "o.txt") in
    let t = go t ~line:2 ~column:3 in
    let t = Session.show_directory t (Filename.concat root "dir") |> Or_error.ok_exn in
    let t = open_ t (Filename.concat root "sub/b.ml") in
    let t = go t ~line:3 ~column:4 in
    let t = open_ t (Filename.concat root "a.ml") in
    let snap = Session.snapshot_buffers t ~root in
    let scrubbed =
      { snap with
        tabs =
          List.map snap.tabs ~f:(fun tab ->
            { tab with
              path = String.substr_replace_all tab.path ~pattern:outside ~with_:"$OUT"
            })
      }
    in
    print_buffers scrubbed;
    [%expect
      {|
      ((tabs
        (((path a.ml) (line 2) (column 5)) ((path $OUT/o.txt) (line 2) (column 3))
         ((path sub/b.ml) (line 3) (column 4))))
       (active (0)) (split ()))
      |}];
    (* A trailing slash or [.] on the root is normalized. *)
    assert (P.Buffers.equal snap (Session.snapshot_buffers t ~root:(root ^ "/./")));
    (* The snapshot validates as a session file. *)
    let file : P.t =
      { root; saved_at = Time_ns.epoch; buffers = snap; layout = None; silver_binding = None }
    in
    ignore (P.of_string (P.to_string file) |> Or_error.ok_exn : P.t);
    (* With the root elsewhere every path is absolute. *)
    let other = Session.snapshot_buffers t ~root:(Filename.concat root "sub") in
    print_s
      [%sexp
        (List.map other.tabs ~f:(fun tab ->
           String.substr_replace_all tab.path ~pattern:root ~with_:"$ROOT"
           |> String.substr_replace_all ~pattern:outside ~with_:"$OUT")
         : string list)];
    [%expect {| ($ROOT/a.ml $OUT/o.txt b.ml) |}];
    (* A session with only a directory buffer has no tabs. *)
    let empty = start root in
    print_buffers (Session.snapshot_buffers empty ~root);
    [%expect {| ((tabs ()) (active ()) (split ())) |}];
    Session.dispose t;
    Session.dispose empty)
;;

let round_trip ~root t =
  let snap = Session.snapshot_buffers t ~root in
  let fresh = start root in
  let restored, result = Session.restore_buffers fresh ~root snap in
  assert (List.is_empty result.skipped);
  assert (result.opened = List.length snap.tabs);
  let again = Session.snapshot_buffers restored ~root in
  if not (P.Buffers.equal snap again)
  then raise_s [%message "round trip differs" (snap : P.Buffers.t) (again : P.Buffers.t)];
  snap, restored
;;

let%expect_test "restore round trip: tabs, order, active, cursors and split" =
  with_dir (fun root outside ->
    fixture root outside;
    let t = start root in
    let t = open_ t (Filename.concat root "a.ml") in
    let t = go t ~line:3 ~column:7 in
    let t = open_ t (Filename.concat outside "o.txt") in
    let t = go t ~line:2 ~column:2 in
    let t = open_ t (Filename.concat root "sub/b.ml") in
    let t = go t ~line:2 ~column:3 in
    (* No split; the active tab is the middle one. *)
    let t = open_ t (Filename.concat outside "o.txt") in
    let _, restored = round_trip ~root t in
    describe ~outside ~root restored;
    [%expect
      {|
      ((tabs (a.ml $OUT/o.txt sub/b.ml)) (active ($OUT/o.txt)) (split ())
       (directory false))
      |}];
    print_s [%sexp (Editor.cursor_line (editor restored) : int), (Editor.cursor_column (editor restored) : int)];
    [%expect {| (1 1) |}];
    Session.dispose restored;
    (* Split, active in the secondary slot: b.ml (secondary) beside a.ml. *)
    let t = open_ t (Filename.concat root "a.ml") in
    let t = Session.split_open_file t (Filename.concat root "sub/b.ml") |> Or_error.ok_exn |> fst in
    let t = go t ~line:3 ~column:2 in
    let snap, restored = round_trip ~root t in
    print_buffers ~outside snap;
    describe ~outside ~root restored;
    [%expect
      {|
      ((tabs
        (((path a.ml) (line 3) (column 7)) ((path $OUT/o.txt) (line 2) (column 2))
         ((path sub/b.ml) (line 3) (column 2))))
       (active (2)) (split (((other 0) (active_secondary true)))))
      ((tabs (a.ml $OUT/o.txt sub/b.ml)) (active (sub/b.ml)) (split ((a.ml true)))
       (directory false))
      |}];
    Session.dispose restored;
    (* Focus the primary slot (a.ml): active_secondary false. *)
    let t = Session.focus_other_editor t |> Or_error.ok_exn in
    let t = go t ~line:1 ~column:5 in
    let snap, restored = round_trip ~root t in
    print_buffers ~outside snap;
    describe ~outside ~root restored;
    Session.dispose restored;
    Session.dispose t);
  [%expect {|
    ((tabs
      (((path a.ml) (line 1) (column 5)) ((path $OUT/o.txt) (line 2) (column 2))
       ((path sub/b.ml) (line 3) (column 2))))
     (active (0)) (split (((other 2) (active_secondary false)))))
    ((tabs (a.ml $OUT/o.txt sub/b.ml)) (active (a.ml)) (split ((sub/b.ml false)))
     (directory false))
    |}]
;;

let tab path line column : P.Tab.t = { path; line; column }

let%expect_test "restore: missing and non-file tabs skipped, cursors clamped, split dropped" =
  with_dir (fun root outside ->
    fixture root outside;
    Core_unix.mkfifo (Filename.concat root "fifo") ~perm:0o600;
    let saved : P.Buffers.t =
      { tabs =
          [ tab "gone.ml" 1 1
          ; tab "a.ml" 99 1 (* past the end: last line *)
          ; tab "dir" 1 1
          ; tab "sub/b.ml" 2 50 (* past the line end: end of line *)
          ; tab "fifo" 1 1
          ; tab (Filename.concat outside "o.txt") 1 4
          ; tab (Filename.concat outside "missing.txt") 1 1
          ]
      ; active = Some 3
      ; split = Some { other = 6; active_secondary = false }
      }
    in
    let t, result = Session.restore_buffers (start root) ~root saved in
    print_restored ~root ~outside result;
    describe ~outside ~root t;
    print_buffers ~outside (Session.snapshot_buffers t ~root);
    Session.dispose t);
  [%expect {|
    opened 3
    skipped gone.ml: ("File no longer exists"
     $ROOT/gone.ml)
    skipped dir: ("Not a regular file"
     $ROOT/dir)
    skipped fifo: ("Not a regular file"
     $ROOT/fifo)
    skipped $OUT/missing.txt: ("File no longer exists"
     $OUT/missing.txt)
    ((tabs (a.ml sub/b.ml $OUT/o.txt)) (active (sub/b.ml)) (split ())
     (directory false))
    ((tabs
      (((path a.ml) (line 3) (column 1)) ((path sub/b.ml) (line 2) (column 3))
       ((path $OUT/o.txt) (line 1) (column 4))))
     (active (1)) (split ()))
    |}]
;;

let%expect_test "restore: saved active missing falls back to the first restored tab" =
  with_dir (fun root outside ->
    fixture root outside;
    let saved : P.Buffers.t =
      { tabs = [ tab "gone.ml" 1 1; tab "sub/b.ml" 1 1; tab "a.ml" 2 1 ]
      ; active = Some 0
      ; split = Some { other = 2; active_secondary = true }
      }
    in
    let t, result = Session.restore_buffers (start root) ~root saved in
    print_restored ~root ~outside result;
    describe ~outside ~root t;
    Session.dispose t;
    (* Nothing restored: the session, including its focused directory, is unchanged. *)
    let fresh = start root in
    let t, result =
      Session.restore_buffers fresh ~root { saved with tabs = [ tab "gone.ml" 1 1 ] }
    in
    print_restored ~root ~outside result;
    describe ~outside ~root t;
    assert (Option.is_some (Session.input_directory t));
    assert (Session.same_buffer_membership fresh t);
    Session.dispose t;
    (* Empty buffers restore nothing. *)
    let t, result = Session.restore_buffers (start root) ~root P.Buffers.empty in
    print_restored ~root ~outside result;
    Session.dispose t);
  [%expect {|
    opened 2
    skipped gone.ml: ("File no longer exists"
     $ROOT/gone.ml)
    ((tabs (sub/b.ml a.ml)) (active (sub/b.ml)) (split ((a.ml true)))
     (directory false))
    opened 0
    skipped gone.ml: ("File no longer exists"
     $ROOT/gone.ml)
    ((tabs ()) (active ()) (split ()) (directory true))
    opened 0
    |}]
;;

let%expect_test "restore: directory presentation" =
  with_dir (fun root outside ->
    fixture root outside;
    let saved : P.Buffers.t =
      { tabs = [ tab "a.ml" 2 3 ]; active = Some 0; split = None }
    in
    (* Major directory (Cobalt started on a directory): the file takes over, as an open does. *)
    let major = start root in
    assert (Option.is_some (Session.directory_presentation major));
    let t, _ = Session.restore_buffers major ~root saved in
    describe ~root t;
    print_s [%sexp (Option.is_some (Session.directory_presentation t) : bool)];
    Session.dispose t;
    (* Side directory: stays shown, unfocused. *)
    let side = Session.set_directory_placement (start root) Side in
    let t, _ = Session.restore_buffers side ~root saved in
    describe ~root t;
    print_s
      [%sexp
        (Option.is_some (Session.directory_presentation t) : bool)
      , (Option.is_some (Session.input_directory t) : bool)];
    Session.dispose t);
  [%expect {|
    ((tabs (a.ml)) (active (a.ml)) (split ()) (directory false))
    false
    ((tabs (a.ml)) (active (a.ml)) (split ()) (directory true))
    (true false)
    |}]
;;

let%expect_test "restore into a session that already has the file open and dirty" =
  with_dir (fun root outside ->
    fixture root outside;
    let a = Filename.concat root "a.ml" in
    let t = start a in
    let a_id = Option.value_exn (Session.active_id t) in
    let t = keys t "ggiDIRTY <Esc>" in
    (* Another file changes the active tab; then the file on disk is rewritten. *)
    let t = open_ t (Filename.concat root "sub/b.ml") in
    write a "rewritten\n";
    let saved : P.Buffers.t =
      { tabs = [ tab "sub/b.ml" 1 1; tab "a.ml" 2 4 ]; active = Some 1; split = None }
    in
    let t, result = Session.restore_buffers t ~root saved in
    print_restored ~root ~outside result;
    describe ~root t;
    assert (Option.equal Buffer_id.equal (Session.active_id t) (Some a_id));
    assert (Session.buffer_count t = 2);
    print_endline (text t);
    print_s [%sexp (Editor.is_dirty (editor t) : bool), (Editor.cursor_line (editor t) : int), (Editor.cursor_column (editor t) : int)];
    Session.dispose t);
  [%expect {|
    opened 2
    ((tabs (a.ml sub/b.ml)) (active (a.ml)) (split ()) (directory false))
    DIRTY let a = 1
    let aa = 2
    let aaa = 3

    (true 1 3)
    |}]
;;

let%expect_test "restore leaves Insert mode as a location request does" =
  with_dir (fun root outside ->
    fixture root outside;
    let t = start (Filename.concat root "a.ml") in
    let t = keys t "ix" in
    assert (Mode.equal (Editor.mode (editor t)) Insert);
    let saved : P.Buffers.t = { tabs = [ tab "a.ml" 3 2 ]; active = Some 0; split = None } in
    let t, result = Session.restore_buffers t ~root saved in
    print_restored ~root ~outside result;
    print_s [%sexp (Editor.mode (editor t) : Mode.t), (Editor.cursor_line (editor t) : int), (Editor.cursor_column (editor t) : int)];
    print_endline (text t);
    Session.dispose t);
  [%expect {|
    opened 1
    (Normal 2 1)
    xlet a = 1
    let aa = 2
    let aaa = 3
    |}]
;;

let%expect_test "wide characters and TABs: every column round-trips exactly" =
  with_dir (fun root outside ->
    fixture root outside;
    let wide = Filename.concat root "wide.txt" in
    let t = open_ (start root) wide in
    let lines = [ 1, 5; 2, 18 ] in
    let seen = ref [] in
    List.iter lines ~f:(fun (line, max_column) ->
      for column = 1 to max_column do
        let t = go t ~line ~column in
        let offset = Editor.cursor (editor t) in
        let snap, restored = round_trip ~root t in
        let tab = List.hd_exn snap.tabs in
        assert (Editor.cursor (editor restored) = offset);
        seen := (line, column, tab.column, offset) :: !seen;
        Session.dispose restored
      done);
    (* requested column -> snapshot column (display) and byte offset *)
    List.iter (List.rev !seen) ~f:(fun (line, column, saved, offset) ->
      printf "%d:%d -> col %d byte %d\n" line column saved offset);
    Session.dispose t);
  [%expect {|
    1:1 -> col 1 byte 0
    1:2 -> col 2 byte 2
    1:3 -> col 2 byte 2
    1:4 -> col 4 byte 5
    1:5 -> col 4 byte 5
    2:1 -> col 1 byte 7
    2:2 -> col 1 byte 7
    2:3 -> col 1 byte 7
    2:4 -> col 1 byte 7
    2:5 -> col 1 byte 7
    2:6 -> col 1 byte 7
    2:7 -> col 1 byte 7
    2:8 -> col 1 byte 7
    2:9 -> col 9 byte 8
    2:10 -> col 9 byte 8
    2:11 -> col 11 byte 11
    2:12 -> col 12 byte 12
    2:13 -> col 12 byte 12
    2:14 -> col 12 byte 12
    2:15 -> col 12 byte 12
    2:16 -> col 12 byte 12
    2:17 -> col 17 byte 13
    2:18 -> col 17 byte 13
    |}]
;;
