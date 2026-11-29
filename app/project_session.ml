open! Core
open Cobalt_core

module Tab = struct
  type t =
    { path : string
    ; line : int
    ; column : int
    }
  [@@deriving sexp, equal]
end

module Buffers = struct
  type split =
    { other : int
    ; active_secondary : bool
    }
  [@@deriving sexp, equal]

  type t =
    { tabs : Tab.t list
    ; active : int option
    ; split : split option
    }
  [@@deriving sexp, equal]

  let empty = { tabs = []; active = None; split = None }
end

module Layout = struct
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
    ; preset : preset option
    ; visible_tiles : string list
    ; directory_side : bool
    }
  [@@deriving sexp, equal]
end

module Silver_binding = struct
  type t =
    { endpoint : string
    ; project_root : string
    }
  [@@deriving sexp, equal]
end

type t =
  { root : string
  ; saved_at : Time_ns.Alternate_sexp.t
  ; buffers : Buffers.t
  ; layout : Layout.t option
  ; silver_binding : Silver_binding.t option
  }
[@@deriving sexp_of, equal]

let version = 1

(* {1 Locations} *)

let state_dir ~getenv =
  let usable name =
    Option.filter (getenv name) ~f:(fun value ->
      (not (String.is_empty value)) && not (Filename.is_relative value))
  in
  match usable "XDG_STATE_HOME" with
  | Some dir -> Some (Filename.concat dir "cobalt")
  | None ->
    Option.map (usable "HOME") ~f:(fun home ->
      Filename.concat (Filename.concat home ".local/state") "cobalt")
;;

let stat_kind path =
  match Core_unix.stat path with
  | stats -> Some stats.st_kind
  | exception _ -> None
;;

let project_root path =
  let path = Resource.normalize ~cwd:(Core_unix.getcwd ()) path in
  let start =
    match stat_kind path with
    | Some S_DIR -> path
    | _ -> Filename.dirname path
  in
  let start =
    match Filename_unix.realpath start with
    | real -> real
    | exception _ -> start
  in
  let has_marker directory =
    List.exists [ ".git"; "dune-project" ] ~f:(fun marker ->
      Option.is_some (stat_kind (Filename.concat directory marker)))
  in
  let rec up directory =
    if has_marker directory
    then directory
    else (
      let parent = Filename.dirname directory in
      if String.equal parent directory then start else up parent)
  in
  up start
;;

let key ~root = String.prefix (Md5.to_hex (Md5.digest_string root)) 16
let sessions_dir state_dir = Filename.concat state_dir "sessions"

let path ~state_dir ~root =
  Filename.concat (sessions_dir state_dir) (key ~root ^ ".sexp")
;;

(* {1 Encoding} *)

module On_disk = struct
  (* Field order is the on-disk order; [version] first so a reader sees it early. *)
  type t =
    { version : int
    ; root : string
    ; saved_at : Time_ns.Alternate_sexp.t
    ; buffers : Buffers.t
    ; layout : Layout.t option
    ; silver_binding : Silver_binding.t option
    }
  [@@deriving sexp]
end

let validate (t : t) =
  let fail message = Or_error.error_string message in
  let { Buffers.tabs; active; split } = t.buffers in
  let count = List.length tabs in
  let in_range i = i >= 0 && i < count in
  if String.is_empty t.root || Filename.is_relative t.root
  then fail "Session root must be a nonempty absolute path"
  else if List.exists tabs ~f:(fun tab -> String.is_empty tab.path)
  then fail "Session tab has an empty path"
  else if List.exists tabs ~f:(fun tab -> String.mem tab.path '\000')
  then fail "Session tab path contains NUL"
  else if List.exists tabs ~f:(fun tab -> tab.line < 1 || tab.column < 1)
  then fail "Session tab position must be positive"
  else (
    match active, split with
    | None, _ when count > 0 -> fail "Session has tabs but no active tab"
    | None, Some _ -> fail "Session split without an active tab"
    | Some i, _ when not (in_range i) -> fail "Session active tab is out of range"
    | Some _, Some { other; _ } when not (in_range other) ->
      fail "Session split tab is out of range"
    | Some i, Some { other; _ } when i = other ->
      fail "Session split repeats the active tab"
    | _ -> Ok ())
;;

let to_string (t : t) =
  let disk : On_disk.t =
    { version
    ; root = t.root
    ; saved_at = t.saved_at
    ; buffers = t.buffers
    ; layout = t.layout
    ; silver_binding = t.silver_binding
    }
  in
  Sexp.to_string_hum (On_disk.sexp_of_t disk) ^ "\n"
;;

let file_version (sexp : Sexp.t) =
  match sexp with
  | List fields ->
    List.find_map fields ~f:(function
      | List [ Atom "version"; Atom v ] -> Some (Int.of_string_opt v)
      | _ -> None)
  | Atom _ -> None
;;

let of_string text =
  Or_error.try_with_join (fun () ->
    let sexp = Sexp.of_string text in
    match file_version sexp with
    | None -> Or_error.error_string "Session file has no version"
    | Some (Some v) when v = version ->
      let disk = On_disk.t_of_sexp sexp in
      let t =
        { root = disk.root
        ; saved_at = disk.saved_at
        ; buffers = disk.buffers
        ; layout = disk.layout
        ; silver_binding = disk.silver_binding
        }
      in
      Or_error.map (validate t) ~f:(fun () -> t)
    | Some (Some v) ->
      Or_error.error_s
        [%message "Unsupported session file version" ~found:(v : int) ~expected:(version : int)]
    | Some None -> Or_error.error_string "Session file version is not an integer")
  |> Result.map_error ~f:(fun error -> Error.tag error ~tag:"Cannot decode session")
;;

(* {1 Storage} *)

module Load_result = struct
  type nonrec t =
    | Restorable of t
    | Absent
    | Other_root of string
    | Unreadable of Error.t
  [@@deriving sexp_of]
end

let io_error ~path ~what exn =
  Error.create_s [%message what (path : string) ~cause:(exn : exn)]
;;

let quarantine path error =
  let bad = path ^ ".bad" in
  match Core_unix.rename ~src:path ~dst:bad with
  | () -> error
  | exception exn ->
    Error.of_list [ error; io_error ~path:bad ~what:"Cannot set aside session file" exn ]
;;

let load ~state_dir ~root : Load_result.t =
  try
    let path = path ~state_dir ~root in
    match In_channel.read_all path with
    | exception Sys_error _ when Option.is_none (stat_kind path) -> Absent
    | exception exn ->
      Unreadable (quarantine path (io_error ~path ~what:"Cannot read session file" exn))
    | text ->
      (match of_string text with
       | Error error -> Unreadable (quarantine path (Error.tag error ~tag:path))
       | Ok t when String.equal t.root root -> Restorable t
       | Ok t -> Other_root t.root)
  with
  | exn -> Unreadable (Error.of_exn exn)
;;

let rec mkdir_p ~perm dir =
  match Core_unix.mkdir dir ~perm with
  | () -> ()
  | exception Core_unix.Unix_error (EEXIST, _, _) -> ()
  | exception Core_unix.Unix_error (ENOENT, _, _) ->
    let parent = Filename.dirname dir in
    if String.equal parent dir then failwithf "Cannot create %s" dir ();
    mkdir_p ~perm parent;
    (match Core_unix.mkdir dir ~perm with
     | () -> ()
     | exception Core_unix.Unix_error (EEXIST, _, _) -> ())
;;

let fsync_dir dir =
  (* Best effort: make the rename itself durable. *)
  try
    let fd = Core_unix.openfile dir ~mode:[ O_RDONLY ] in
    Exn.protect
      ~f:(fun () -> Core_unix.fsync fd)
      ~finally:(fun () -> Core_unix.close fd)
  with
  | _ -> ()
;;

(* O_EXCL plus pid and a per-process counter keep concurrent writers apart. *)
let temp_counter = ref 0

let write_atomically ~path ~data =
  let dir = Filename.dirname path in
  let temp =
    Filename.concat
      dir
      (sprintf
         ".%s.%d.%d.tmp"
         (Filename.basename path)
         (Pid.to_int (Core_unix.getpid ()))
         (incr temp_counter;
          !temp_counter))
  in
  match
    let fd = Core_unix.openfile temp ~mode:[ O_WRONLY; O_CREAT; O_EXCL ] ~perm:0o600 in
    Exn.protect
      ~f:(fun () ->
        let length = String.length data in
        let written = Core_unix.write_substring fd ~buf:data ~pos:0 ~len:length in
        if written <> length then failwith "short write";
        Core_unix.fsync fd)
      ~finally:(fun () -> Core_unix.close fd);
    Core_unix.rename ~src:temp ~dst:path
  with
  | () -> fsync_dir dir
  | exception exn ->
    (try Core_unix.unlink temp with
     | _ -> ());
    raise exn
;;

let save ~state_dir (t : t) =
  let path = path ~state_dir ~root:t.root in
  match validate t with
  | Error error -> Error (Error.tag error ~tag:"Refusing to save invalid session")
  | Ok () ->
    (try
       mkdir_p ~perm:0o700 (sessions_dir state_dir);
       write_atomically ~path ~data:(to_string t);
       Ok ()
     with
     | exn -> Error (io_error ~path ~what:"Cannot save session" exn))
;;

let forget ~state_dir ~root =
  let path = path ~state_dir ~root in
  match Core_unix.unlink path with
  | () -> Ok ()
  | exception Core_unix.Unix_error (ENOENT, _, _) -> Ok ()
  | exception exn -> Error (io_error ~path ~what:"Cannot forget session" exn)
;;

let prune_marker = ".pruned"
let default_max_age = Time_ns.Span.of_day 90.

let prune ?(max_age = default_max_age) ~state_dir ~now () =
  try
    let dir = sessions_dir state_dir in
    let marker = Filename.concat dir prune_marker in
    let last_run =
      Option.try_with (fun () ->
        Time_ns.Alternate_sexp.t_of_sexp (Sexp.of_string (String.strip (In_channel.read_all marker))))
    in
    let recent =
      match last_run with
      | Some last ->
        Time_ns.( <= ) last now && Time_ns.Span.( < ) (Time_ns.diff now last) Time_ns.Span.day
      | None -> false
    in
    if recent || not (Option.equal Poly.equal (stat_kind dir) (Some S_DIR))
    then 0
    else (
      let cutoff = Time_ns.sub now max_age in
      let removed =
        Array.fold (Sys_unix.readdir dir) ~init:0 ~f:(fun removed name ->
          if not (String.is_suffix name ~suffix:".sexp" || String.is_suffix name ~suffix:".sexp.bad")
          then removed
          else (
            let file = Filename.concat dir name in
            match Core_unix.lstat file with
            | { st_kind = S_REG; st_mtime; _ }
              when Time_ns.( < ) (Time_ns.of_span_since_epoch (Time_ns.Span.of_sec st_mtime)) cutoff ->
              (match Core_unix.unlink file with
               | () -> removed + 1
               | exception _ -> removed)
            | _ | (exception _) -> removed))
      in
      (try
         write_atomically
           ~path:marker
           ~data:(Sexp.to_string (Time_ns.Alternate_sexp.sexp_of_t now) ^ "\n")
       with
       | _ -> ());
      removed)
  with
  | _ -> 0
;;
