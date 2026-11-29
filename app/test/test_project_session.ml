open! Core
module P = Cobalt_app.Project_session

let rec remove_tree path =
  match Core_unix.lstat path with
  | { st_kind = S_DIR; _ } ->
    (try Core_unix.chmod path ~perm:0o700 with _ -> ());
    Array.iter (Sys_unix.readdir path) ~f:(fun name -> remove_tree (Filename.concat path name));
    Core_unix.rmdir path
  | _ -> Core_unix.unlink path
  | exception Core_unix.Unix_error (ENOENT, _, _) -> ()
;;

let with_dir f =
  let dir =
    Filename_unix.realpath
      (Core_unix.mkdtemp (Filename.concat Filename.temp_dir_name "cobalt-project-session-"))
  in
  Exn.protect ~f:(fun () -> f dir) ~finally:(fun () -> remove_tree dir)
;;

let exists path = Option.is_some (Option.try_with (fun () -> Core_unix.lstat path))
let saved_at = Time_ns.of_string_with_utc_offset "2026-11-29 19:02:11.123456789Z"

let sample ?(root = "/home/user/project") () : P.t =
  { root
  ; saved_at
  ; buffers =
      { tabs =
          [ { path = "src/workbench.ml"; line = 120; column = 9 }
          ; { path = "/etc/hosts"; line = 1; column = 1 }
          ]
      ; active = Some 0
      ; split = Some { other = 1; active_secondary = false }
      }
  ; layout =
      Some
        { presentation = Workspace
        ; preset = Some Silver
        ; visible_tiles = [ "history"; "silver_overview" ]
        ; directory_side = true
        }
  ; silver_binding = None
  }
;;

let%expect_test "encode/decode round trip" =
  let t = sample () in
  let text = P.to_string t in
  print_string text;
  [%expect
    {|
    ((version 1) (root /home/user/project)
     (saved_at "2026-11-29 19:02:11.123456789Z")
     (buffers
      ((tabs
        (((path src/workbench.ml) (line 120) (column 9))
         ((path /etc/hosts) (line 1) (column 1))))
       (active (0)) (split (((other 1) (active_secondary false))))))
     (layout
      (((presentation Workspace) (preset (Silver))
        (visible_tiles (history silver_overview)) (directory_side true))))
     (silver_binding ()))
    |}];
  let decoded = P.of_string text |> Or_error.ok_exn in
  assert (P.equal t decoded);
  let other =
    { t with
      buffers = P.Buffers.empty
    ; layout = None
    ; silver_binding = Some { endpoint = "http://127.0.0.1:30900"; project_root = t.root }
    }
  in
  assert (P.equal other (P.of_string (P.to_string other) |> Or_error.ok_exn))
;;

let%expect_test "decoding rejections" =
  let t = sample () in
  let reject name (t : P.t) =
    match P.of_string (P.to_string t) with
    | Ok _ -> printf "%s: ACCEPTED\n" name
    | Error e -> printf "%s: %s\n" name (Error.to_string_hum e)
  in
  let tabs = t.buffers.tabs in
  let with_buffers b = { t with buffers = b } in
  let tab0 = List.hd_exn tabs in
  let with_tab0 tab = with_buffers { t.buffers with tabs = tab :: List.tl_exn tabs } in
  reject "active out of range" (with_buffers { t.buffers with active = Some 2 });
  reject "negative active" (with_buffers { t.buffers with active = Some (-1) });
  reject "tabs without active" (with_buffers { t.buffers with active = None; split = None });
  reject
    "split other out of range"
    (with_buffers { t.buffers with split = Some { other = 5; active_secondary = true } });
  reject
    "split other = active"
    (with_buffers { t.buffers with split = Some { other = 0; active_secondary = true } });
  reject "zero line" (with_tab0 { tab0 with line = 0 });
  reject "negative column" (with_tab0 { tab0 with column = -3 });
  reject "empty path" (with_tab0 { tab0 with path = "" });
  reject "empty root" { t with root = "" };
  reject "relative root" { t with root = "project" };
  [%expect
    {|
    active out of range: ("Cannot decode session" "Session active tab is out of range")
    negative active: ("Cannot decode session" "Session active tab is out of range")
    tabs without active: ("Cannot decode session" "Session has tabs but no active tab")
    split other out of range: ("Cannot decode session" "Session split tab is out of range")
    split other = active: ("Cannot decode session" "Session split repeats the active tab")
    zero line: ("Cannot decode session" "Session tab position must be positive")
    negative column: ("Cannot decode session" "Session tab position must be positive")
    empty path: ("Cannot decode session" "Session tab has an empty path")
    empty root: ("Cannot decode session" "Session root must be a nonempty absolute path")
    relative root: ("Cannot decode session" "Session root must be a nonempty absolute path")
    |}];
  let text = P.to_string t in
  let bump v = String.substr_replace_first text ~pattern:"(version 1)" ~with_:v in
  List.iter
    [ "version 2", bump "(version 2)"
    ; "version 0", bump "(version 0)"
    ; "version word", bump "(version one)"
    ; "no version", bump ""
    ; "garbage", "(((("
    ; "empty", ""
    ; "atom", "cobalt"
    ]
    ~f:(fun (name, text) ->
      match P.of_string text with
      | Ok _ -> printf "%s: ACCEPTED\n" name
      | Error _ -> printf "%s: rejected\n" name);
  [%expect
    {|
    version 2: rejected
    version 0: rejected
    version word: rejected
    no version: rejected
    garbage: rejected
    empty: rejected
    atom: rejected
    |}];
  (match P.of_string (bump "(version 2)") with
   | Error e -> print_endline (Error.to_string_hum e)
   | Ok _ -> ());
  [%expect
    {|
    ("Cannot decode session"
     ("Unsupported session file version" (found 2) (expected 1)))
    |}]
;;

let print_load (result : P.Load_result.t) =
  match result with
  | Restorable t -> printf "Restorable %s\n" t.root
  | Absent -> print_endline "Absent"
  | Other_root root -> printf "Other_root %s\n" root
  | Unreadable _ -> print_endline "Unreadable"
;;

let%expect_test "load: absent, restorable, other root, unreadable" =
  with_dir (fun state_dir ->
    let root = "/home/user/project" in
    let path = P.path ~state_dir ~root in
    print_load (P.load ~state_dir ~root);
    [%expect {| Absent |}];
    (* Missing state dir entirely is also Absent. *)
    print_load (P.load ~state_dir:(Filename.concat state_dir "nope") ~root);
    [%expect {| Absent |}];
    P.save ~state_dir (sample ~root ()) |> Or_error.ok_exn;
    (match P.load ~state_dir ~root with
     | Restorable t -> assert (P.equal t (sample ~root ()))
     | other -> print_load other);
    [%expect {| |}];
    (* A file at this root's key naming another root is left untouched. *)
    let foreign = P.to_string (sample ~root:"/elsewhere" ()) in
    Out_channel.write_all path ~data:foreign;
    print_load (P.load ~state_dir ~root);
    [%expect {| Other_root /elsewhere |}];
    assert (String.equal (In_channel.read_all path) foreign);
    assert (not (exists (path ^ ".bad")));
    (* Version mismatch: Unreadable, renamed to .bad. *)
    let v2 =
      String.substr_replace_first
        (P.to_string (sample ~root ()))
        ~pattern:"(version 1)"
        ~with_:"(version 2)"
    in
    Out_channel.write_all path ~data:v2;
    print_load (P.load ~state_dir ~root);
    [%expect {| Unreadable |}];
    assert (not (exists path));
    assert (String.equal (In_channel.read_all (path ^ ".bad")) v2);
    print_load (P.load ~state_dir ~root);
    [%expect {| Absent |}];
    (* A later decode error replaces the older .bad. *)
    Out_channel.write_all path ~data:"((garbage";
    print_load (P.load ~state_dir ~root);
    [%expect {| Unreadable |}];
    assert (not (exists path));
    assert (String.equal (In_channel.read_all (path ^ ".bad")) "((garbage"))
;;

let%test_unit "save creates nested sessions dir 0o700 and is atomic" =
  with_dir (fun dir ->
    let state_dir = Filename.concat dir "a/b/cobalt" in
    let t = sample () in
    P.save ~state_dir t |> Or_error.ok_exn;
    let sessions = Filename.concat state_dir "sessions" in
    let perm = (Core_unix.stat sessions).st_perm land 0o777 in
    [%test_result: int] perm ~expect:0o700;
    [%test_result: string list]
      (Sys_unix.readdir sessions |> Array.to_list)
      ~expect:[ P.key ~root:t.root ^ ".sexp" ];
    (* Overwrite in place; no temporaries are left behind. *)
    let t' = { t with buffers = P.Buffers.empty } in
    P.save ~state_dir t' |> Or_error.ok_exn;
    [%test_result: int] (Array.length (Sys_unix.readdir sessions)) ~expect:1;
    match P.load ~state_dir ~root:t.root with
    | Restorable loaded -> assert (P.equal loaded t')
    | _ -> assert false)
;;

let%expect_test "save failures are errors, not exceptions" =
  with_dir (fun dir ->
    let state_dir = Filename.concat dir "state" in
    let sessions = Filename.concat state_dir "sessions" in
    Core_unix.mkdir_p sessions;
    Core_unix.chmod sessions ~perm:0o500;
    (match P.save ~state_dir (sample ()) with
     | Ok () -> print_endline "saved?!"
     | Error _ -> print_endline "error");
    [%expect {| error |}];
    [%test_result: int] (Array.length (Sys_unix.readdir sessions)) ~expect:0;
    Core_unix.chmod sessions ~perm:0o700;
    (* The state dir is a regular file. *)
    let file = Filename.concat dir "file" in
    Out_channel.write_all file ~data:"";
    (match P.save ~state_dir:file (sample ()) with
     | Ok () -> print_endline "saved?!"
     | Error _ -> print_endline "error");
    [%expect {| error |}];
    (* Invalid sessions are refused rather than written. *)
    let t = sample () in
    match P.save ~state_dir { t with buffers = { t.buffers with active = Some 9 } } with
    | Ok () -> print_endline "saved?!"
    | Error e -> print_endline (Error.to_string_hum e));
  [%expect
    {| ("Refusing to save invalid session" "Session active tab is out of range") |}]
;;

let%test_unit "forget" =
  with_dir (fun state_dir ->
    let root = "/r" in
    P.forget ~state_dir ~root |> Or_error.ok_exn;
    P.save ~state_dir (sample ~root ()) |> Or_error.ok_exn;
    assert (exists (P.path ~state_dir ~root));
    P.forget ~state_dir ~root |> Or_error.ok_exn;
    assert (not (exists (P.path ~state_dir ~root)));
    P.forget ~state_dir ~root |> Or_error.ok_exn)
;;

let%expect_test "prune" =
  with_dir (fun state_dir ->
    let now = Time_ns.of_string_with_utc_offset "2026-11-29 12:00:00Z" in
    (* No sessions dir: nothing to do, nothing created. *)
    [%test_result: int] (P.prune ~state_dir ~now ()) ~expect:0;
    assert (not (exists (Filename.concat state_dir "sessions")));
    let sessions = Filename.concat state_dir "sessions" in
    Core_unix.mkdir_p sessions;
    let file ?(age_days = 0.) name =
      let path = Filename.concat sessions name in
      Out_channel.write_all path ~data:"x";
      let t =
        Time_ns.sub now (Time_ns.Span.of_day age_days)
        |> Time_ns.to_span_since_epoch
        |> Time_ns.Span.to_sec
      in
      Core_unix.utimes path ~access:t ~modif:t
    in
    file "old.sexp" ~age_days:100.;
    file "old.sexp.bad" ~age_days:91.;
    file "new.sexp" ~age_days:10.;
    file "unrelated.txt" ~age_days:400.;
    let listing () =
      Sys_unix.readdir sessions
      |> Array.to_list
      |> List.sort ~compare:String.compare
      |> String.concat ~sep:" "
      |> print_endline
    in
    printf "removed %d\n" (P.prune ~state_dir ~now ());
    listing ();
    [%expect
      {|
      removed 2
      .pruned new.sexp unrelated.txt
      |}];
    (* Within a day of the last run: nothing happens, even for old files. *)
    file "stale.sexp" ~age_days:200.;
    printf "removed %d\n" (P.prune ~state_dir ~now:(Time_ns.add now (Time_ns.Span.of_hr 23.)) ());
    [%expect {| removed 0 |}];
    (* A day later it runs again; a custom max_age applies. *)
    let later = Time_ns.add now (Time_ns.Span.of_hr 25.) in
    printf "removed %d\n" (P.prune ~max_age:(Time_ns.Span.of_day 5.) ~state_dir ~now:later ());
    listing ();
    [%expect
      {|
      removed 2
      .pruned unrelated.txt
      |}];
    (* A marker from the future (clock moved back) does not block pruning. *)
    file "older.sexp" ~age_days:200.;
    printf "removed %d\n" (P.prune ~state_dir ~now ());
    [%expect {| removed 1 |}];
    (* A garbled marker does not block pruning either. *)
    Out_channel.write_all (Filename.concat sessions ".pruned") ~data:"junk";
    file "oldest.sexp" ~age_days:300.;
    printf "removed %d\n" (P.prune ~state_dir ~now ());
    [%expect {| removed 1 |}])
;;

let%expect_test "state_dir" =
  let show env =
    let getenv name = List.Assoc.find env name ~equal:String.equal in
    print_s [%sexp (P.state_dir ~getenv : string option)]
  in
  show [ "XDG_STATE_HOME", "/xdg"; "HOME", "/home/u" ];
  show [ "XDG_STATE_HOME", "relative/xdg"; "HOME", "/home/u" ];
  show [ "XDG_STATE_HOME", ""; "HOME", "/home/u" ];
  show [ "HOME", "/home/u" ];
  show [ "XDG_STATE_HOME", "/xdg" ];
  show [];
  show [ "HOME", "" ];
  [%expect
    {|
    (/xdg/cobalt)
    (/home/u/.local/state/cobalt)
    (/home/u/.local/state/cobalt)
    (/home/u/.local/state/cobalt)
    (/xdg/cobalt)
    ()
    ()
    |}]
;;

let%expect_test "key and path" =
  print_endline (P.key ~root:"/home/user/project");
  print_endline (P.path ~state_dir:"/s" ~root:"/home/user/project");
  [%expect
    {|
    90722f2638004be0
    /s/sessions/90722f2638004be0.sexp
    |}];
  let k = P.key ~root:"/other" in
  assert (String.length k = 16);
  assert (String.for_all k ~f:(fun c -> Char.is_digit c || Char.between c ~low:'a' ~high:'f'));
  assert (String.equal k (P.key ~root:"/other"));
  assert (not (String.equal k (P.key ~root:"/other/")))
;;

let%test_unit "project_root" =
  with_dir (fun dir ->
    let mk path = Core_unix.mkdir_p (Filename.concat dir path) in
    let touch path = Out_channel.write_all (Filename.concat dir path) ~data:"" in
    mk "repo/.git";
    mk "repo/sub/lib/deep";
    touch "repo/sub/dune-project";
    touch "repo/sub/lib/file.ml";
    mk "worktree/src";
    touch "worktree/.git";
    touch "worktree/src/a.ml";
    mk "plain/inner";
    touch "plain/inner/x.txt";
    let check ?(cwd = dir) path expect =
      let actual =
        Core_unix.chdir cwd;
        P.project_root path
      in
      [%test_result: string] ~message:path actual ~expect:(Filename.concat dir expect)
    in
    let here = Core_unix.getcwd () in
    Exn.protect
      ~finally:(fun () -> Core_unix.chdir here)
      ~f:(fun () ->
        (* Nearest marker wins: dune-project in sub beats .git in repo. *)
        check (Filename.concat dir "repo/sub/lib/file.ml") "repo/sub";
        check (Filename.concat dir "repo/sub/lib/deep") "repo/sub";
        check (Filename.concat dir "repo/sub") "repo/sub";
        check (Filename.concat dir "repo") "repo";
        check (Filename.concat dir "repo/.git") "repo";
        (* A missing file starts at its parent. *)
        check (Filename.concat dir "repo/missing.ml") "repo";
        (* .git as a file (worktree). *)
        check (Filename.concat dir "worktree/src/a.ml") "worktree";
        check (Filename.concat dir "worktree/src") "worktree";
        (* No marker: the starting directory itself (dir has no markers above it in /tmp). *)
        check (Filename.concat dir "plain/inner/x.txt") "plain/inner";
        check (Filename.concat dir "plain/inner") "plain/inner";
        (* Relative paths resolve against the current directory. *)
        check ~cwd:(Filename.concat dir "repo") "sub/lib/file.ml" "repo/sub";
        check ~cwd:(Filename.concat dir "repo/sub/lib") "." "repo/sub";
        check ~cwd:(Filename.concat dir "repo/sub/lib") "../../x" "repo";
        (* Symlinked start directories are canonicalized. *)
        Core_unix.symlink
          ~target:(Filename.concat dir "repo/sub/lib")
          ~link_name:(Filename.concat dir "link");
        check (Filename.concat dir "link") "repo/sub";
        check (Filename.concat dir "link/file.ml") "repo/sub"))
;;
