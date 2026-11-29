open! Core
open Cobalt_core
open Cobalt_input
module Feedback = Cobalt_error.Error

type buffer = { id : Buffer_id.t; controller : Controller.t; generation : int }
(* Focus names a slot, not a buffer: both slots can display the same ID. *)
type editor_split = { other : Buffer_id.t; active_secondary : bool }
type placement = Major | Side
type directory_presentation =
  { buffer : Buffer_id.t; placement : placement; target_group : Group_id.t; return_target : Buffer_id.t option }
type directory_index =
  { source : Directory_buffer.t list
  ; by_id : Directory_buffer.t Buffer_id.Map.t
  ; by_path : Directory_buffer.t String.Map.t
  }
type t =
  { cwd : string
  ; startup_directory : string
  ; project_root : string
  ; cell_width : Cell_layout.Width.t
  ; keymap_config : Keymap.Config.t
  ; directory_config : Directory_buffer.Config.t
  ; order : Buffer_id.t list
  ; buffer_index : buffer Buffer_id.Map.t
  ; buffers : buffer list Lazy.t
  ; labels : (Buffer_id.t * string) list Lazy.t
  ; source_changes : Buffer_id.Set.t
  ; file_lifetimes : unit ref
  ; resources : Buffer_id.t String.Map.t
  ; active : Buffer_id.t option
  ; editor_split : editor_split option
  ; primary_views : Editor.Pane_view.t Buffer_id.Map.t
  ; secondary_views : Editor.Pane_view.t Buffer_id.Map.t
  ; next_id : int
  ; next_generation : int
  ; feedback : Feedback.t
  ; register : Register.t option
  ; clipboard : string option
  ; saved : Controller.Saved.t list
  ; directory_changes : string list
  ; closed : string list
  ; exited : bool
  ; empty_keymap : Keymap.t
   ; directories : Directory_buffer.t list
   ; directory_index : directory_index option ref
  ; directory : Buffer_id.t option
  ; remembered : Buffer_id.t option
  ; return_file : Buffer_id.t option
  ; placement : placement
  ; directory_focused : bool
  }

let ordered_buffers t = Lazy.force t.buffers
let buffers t = List.map (ordered_buffers t) ~f:(fun b -> b.id, b.controller)
let buffer_count t = Map.length t.buffer_index
let buffer_labels t = Lazy.force t.labels
(* IDs are monotonically allocated and tabs only append/remove, so map order is
   also tab order. [order] is retained for close-neighbour/navigation policy. *)
let snapshot index = lazy (Map.data index)
let same_file_lifetimes a b = phys_equal a.file_lifetimes b.file_lifetimes
let same_buffer_membership a b =
  phys_equal a.order b.order && phys_equal a.directories b.directories
;;
let labels buffers = lazy (Buffer_labels.create (List.map (Lazy.force buffers) ~f:(fun b ->
  b.id, Editor.path (Controller.editor b.controller))))
let reindex t bs =
  let buffer_index = Buffer_id.Map.of_alist_exn (List.map bs ~f:(fun b -> b.id, b)) in
  let buffers = lazy bs in
  { t with buffer_index; buffers }
;;
let active_id t = t.active
let editor_split t = t.editor_split
let active_editor_secondary t =
  Option.value_map t.editor_split ~default:false ~f:(fun s -> s.active_secondary)
;;
let editor_id t ~secondary =
  if Bool.equal secondary (active_editor_secondary t) then t.active
  else Option.map t.editor_split ~f:(fun s -> s.other)
;;
let pane_views t ~secondary = if secondary then t.secondary_views else t.primary_views
let with_pane_views t ~secondary views =
  if secondary then { t with secondary_views = views } else { t with primary_views = views }
;;
let group_id _ = Group_id.of_int 1
let startup_directory t = t.startup_directory
let project_root t = t.project_root
let exited t = t.exited
let normalize t = Resource.normalize ~cwd:t.cwd
let find t id = Map.find t.buffer_index id |> Option.map ~f:(fun b -> b.controller)
let source_generation t id = Map.find t.buffer_index id |> Option.map ~f:(fun b -> b.generation)
let take_source_changes t =
  let changes = Set.to_list t.source_changes |> List.map ~f:(fun id ->
    id, Option.map (Map.find t.buffer_index id) ~f:(fun b -> b.generation, b.controller)) in
  { t with source_changes = Buffer_id.Set.empty }, changes
;;
(* A bounded, derived one-slot cache keyed by the exact immutable list. Sharing
   it across snapshots is safe: alternating snapshots can evict but never read
   another snapshot's controllers. Every directory update replaces the list. *)
let directory_index t =
  match !(t.directory_index) with
  | Some index when phys_equal index.source t.directories -> index
  | _ ->
    let index =
      { source = t.directories
      ; by_id = Buffer_id.Map.of_alist_exn (List.map t.directories ~f:(fun d -> d.id, d))
      ; by_path = String.Map.of_alist_exn (List.map t.directories ~f:(fun d -> d.path, d)) } in
    t.directory_index := Some index;
    index
;;
let find_directory t id = Map.find (directory_index t).by_id id
let find_directory_path t path = Map.find (directory_index t).by_path path
let directory_buffer t = Option.bind t.directory ~f:(find_directory t)
let input_directory t = if t.directory_focused then directory_buffer t else None
let context_id t = if t.directory_focused then t.directory else t.active
let directory_presentation t = Option.map t.directory ~f:(fun buffer ->
  { buffer; placement = t.placement; target_group = group_id t; return_target = t.return_file })
let has_buffer t id = Map.mem t.buffer_index id || Option.is_some (find_directory t id)
let active_controller t = Option.map (match input_directory t with Some d -> Some d.controller | None -> Option.bind t.active ~f:(find t)) ~f:(fun c ->
  Controller.with_register (Controller.with_feedback c t.feedback) t.register)
let find_resource t resource =
  let resource = normalize t resource in
  Option.bind (Map.find t.resources resource) ~f:(fun id -> Option.map (find t id) ~f:(fun c -> id, c))
;;
type resource_buffer = File_buffer of Buffer_id.t * Controller.t | Directory_buffer of Directory_buffer.t
let find_resource_buffer t resource =
  match find_resource t resource with
  | Some (id, controller) -> Some (File_buffer (id, controller))
  | None -> Option.map (find_directory_path t (normalize t resource)) ~f:(fun d -> Directory_buffer d)
;;

let create ?(cwd = Core_unix.getcwd ()) ?project_root ?keymap_config ?(directory_config = Directory_buffer.Config.default) ~cell_width controller =
  let keymap_config = Option.value keymap_config ~default:(Keymap.config (Controller.keymap controller)) in
  let path = Editor.path (Controller.editor controller) in
  let controller = Option.value_map path ~default:controller ~f:(fun p -> Controller.with_path controller (Resource.normalize ~cwd p)) in
  let directory_start = Controller.Kind.equal (Controller.kind controller) Directory in
  let startup_directory = Option.value_map path ~default:cwd ~f:(fun p -> if directory_start then Resource.normalize ~cwd p else Filename.dirname (Resource.normalize ~cwd p)) in
  let project_root = Resource.normalize ~cwd (Option.value project_root ~default:startup_directory) in
  let directories = if directory_start then [ Directory_buffer.load ~config:directory_config ~id:(Buffer_id.of_int 1) ~path:startup_directory ~cell_width ~keymap_config () |> Or_error.ok_exn ] else [] in
  if directory_start then Controller.close controller;
  let bs = if directory_start then [] else [ { id = Buffer_id.of_int 1; controller; generation = 1 } ] in
  let buffers = lazy bs in
  { cwd; startup_directory; project_root
   ; cell_width; keymap_config; directory_config; buffers; labels = labels buffers
   ; order = List.map bs ~f:(fun b -> b.id)
   ; buffer_index = Buffer_id.Map.of_alist_exn (List.map bs ~f:(fun b -> b.id, b))
   ; source_changes = Buffer_id.Set.of_list (List.map bs ~f:(fun b -> b.id))
   ; file_lifetimes = ref ()
  ; resources = (if directory_start then String.Map.empty else Option.value_map path ~default:String.Map.empty ~f:(fun p -> String.Map.singleton (Resource.normalize ~cwd p) (Buffer_id.of_int 1)))
    ; active = (if directory_start then None else Some (Buffer_id.of_int 1))
     ; editor_split = None; primary_views = Buffer_id.Map.empty; secondary_views = Buffer_id.Map.empty
     ; next_id = 2; next_generation = 2; feedback = Controller.feedback controller
  ; register = Editor.unnamed_register (Controller.editor controller); clipboard = None
  ; saved = []; directory_changes = []; closed = []; exited = false; empty_keymap = Keymap.create keymap_config
   ; directories; directory = (if directory_start then Some (Buffer_id.of_int 1) else None)
   ; directory_index = ref None
   ; remembered = (if directory_start then Some (Buffer_id.of_int 1) else None); return_file = None
   ; placement = Major; directory_focused = directory_start }
;;

(* A known session save may change size/times, not entry identity. Keep pending
   directory proposals compatible with those writes without adopting replacements. *)
let refresh_tracked_resource t path =
  match Option.try_with (fun () -> Directory_buffer.fingerprint path) with
  | None -> t
  | Some ((dev, ino, kind, _, _, _) as actual) ->
    { t with directories = List.map t.directories ~f:(fun d ->
      let name = Filename.basename path in
      if not (String.equal d.path (Filename.dirname path)) then d else
      match Map.find d.fingerprints name with
      | Some (old_dev, old_ino, old_kind, _, _, _)
        when dev = old_dev && ino = old_ino && Poly.equal kind old_kind ->
        { d with fingerprints = Map.set d.fingerprints ~key:name ~data:actual }
      | _ -> d) }
;;

let replace_active t controller =
  let controller, clipboard = Controller.take_clipboard controller in
  let controller, saved = Controller.take_saved controller in
  let t = if t.directory_focused then t else Option.value_map t.active ~default:t ~f:(fun id ->
    let b = Map.find_exn t.buffer_index id in
    let old_editor = Controller.editor b.controller and editor = Controller.editor controller in
    let path_changed = not (Option.equal String.equal (Editor.path old_editor) (Editor.path editor)) in
    let generation = if path_changed then t.next_generation else b.generation in
    let buffer_index = Map.set t.buffer_index ~key:id ~data:{ b with controller; generation } in
    let buffers = snapshot buffer_index in
    { t with buffer_index; buffers
      ; labels = (if path_changed then labels buffers else t.labels)
      ; file_lifetimes = (if path_changed then ref () else t.file_lifetimes)
      ; next_generation = (if path_changed then t.next_generation + 1 else t.next_generation)
      ; resources = (if not path_changed then t.resources else
          let resources = Option.value_map (Editor.path old_editor) ~default:t.resources ~f:(Map.remove t.resources) in
          Option.value_map (Editor.path editor) ~default:resources ~f:(fun path -> Map.set resources ~key:path ~data:id))
      ; closed = (if path_changed then t.closed @ Option.to_list (Editor.path old_editor) else t.closed)
      ; source_changes = (if path_changed || Editor.revision old_editor <> Editor.revision editor
          then Set.add t.source_changes id else t.source_changes) }) in
  let t = { t with
    directories = (if not t.directory_focused then t.directories else
      List.map t.directories ~f:(fun d -> if Option.equal Buffer_id.equal t.directory (Some d.id) then { d with controller } else d))
  ; feedback = Controller.feedback controller
  ; register = Editor.unnamed_register (Controller.editor controller)
  ; clipboard = Option.first_some clipboard t.clipboard
  ; saved = t.saved @ Option.to_list saved } in
  Option.value_map saved ~default:t ~f:(fun saved -> refresh_tracked_resource t saved.path)
;;

let install t c = Controller.with_register (Controller.with_feedback c t.feedback) t.register
let dispose t = List.iter (ordered_buffers t) ~f:(fun b -> Controller.close b.controller); List.iter t.directories ~f:(fun d -> Controller.close d.controller)
let notify t text =
  { t with feedback = Feedback.apply t.feedback (Notify { source = "session"; scope = None; severity = Error; text; history = true }) }
;;
let recoverable t = List.filter (ordered_buffers t) ~f:(fun b -> Editor.is_dirty (Controller.editor b.controller) || Controller.is_missing b.controller)
let dirty_directories t = List.filter t.directories ~f:Directory_buffer.is_dirty
let relocate moves path =
  Option.value (List.find_map moves ~f:(fun (source, destination) ->
    if String.equal path source then Some destination
    else if String.is_prefix path ~prefix:(source ^ "/")
    then Some (destination ^ String.drop_prefix path (String.length source)) else None)) ~default:path
;;

let check_resource_moves t moves =
  Or_error.try_with (fun () ->
    let paths = List.filter_map (ordered_buffers t) ~f:(fun b -> Editor.path (Controller.editor b.controller))
      @ List.map t.directories ~f:(fun d -> d.path) in
    let destinations = List.map paths ~f:(relocate moves) in
    List.iter moves ~f:(fun (_, destination) ->
      if List.exists paths ~f:(fun path ->
        (String.equal path destination || String.is_prefix path ~prefix:(destination ^ "/"))
        && String.equal (relocate moves path) path)
      then failwith "Rename destination belongs to an already open resource; close that buffer first");
    if Set.length (String.Set.of_list destinations) <> List.length destinations
    then failwith "Rename conflicts with an already open resource; close that buffer first")
;;

let reconcile_paths t moves =
  let next = ref t.next_generation in
  let closed = ref t.closed in
  let feedback = ref t.feedback in
  let changed = ref t.source_changes in
  let buffers = List.map (ordered_buffers t) ~f:(fun b ->
    match Editor.path (Controller.editor b.controller) with
    | None -> b
    | Some path ->
      let destination = relocate moves path in
      if String.equal path destination then b else (
        closed := !closed @ [ path ];
        feedback := List.fold (Feedback.Diagnostics.collections (Feedback.diagnostics !feedback))
          ~init:(Feedback.forget_resource !feedback path) ~f:(fun feedback collection ->
            if String.equal (normalize t collection.resource) path
            then Feedback.forget_resource feedback collection.resource else feedback);
        let generation = !next in incr next;
        changed := Set.add !changed b.id;
        { b with controller = Controller.reassociate b.controller destination; generation })) in
  let resources = List.fold buffers ~init:String.Map.empty ~f:(fun resources b ->
    Option.value_map (Editor.path (Controller.editor b.controller)) ~default:resources
      ~f:(fun path -> Map.set resources ~key:path ~data:b.id)) in
  let directories = List.map t.directories ~f:(fun d ->
    let path = relocate moves d.path in
    if String.equal path d.path then d else
      { d with path; controller = Controller.reassociate d.controller path }) in
  let t = reindex t buffers in
  { t with resources; directories; closed = !closed; feedback = !feedback
    ; labels = (if !next = t.next_generation then t.labels else labels t.buffers)
    ; source_changes = !changed
    ; file_lifetimes = (if !next = t.next_generation then t.file_lifetimes else ref ())
    ; saved = List.map t.saved ~f:(fun saved -> { saved with Controller.Saved.path = relocate moves saved.path })
    ; next_generation = !next; startup_directory = relocate moves t.startup_directory }
;;

(* Absolute paths an apply changed, in syscall order; a staging name renamed on again
   within the same apply is internal and dropped, one left behind by a failure is not. *)
let changed_paths (d : Directory_buffer.t) applied =
  let path name = Resource.normalize ~cwd:d.path name in
  let renamed_from = function Directory_plan.Rename r -> Some (path r.source) | _ -> None in
  let renamed_to = function Directory_plan.Rename r -> Some (path r.destination) | _ -> None in
  let rec go earlier = function
    | [] -> []
    | operation :: later ->
      let paths = match operation with
        | Directory_plan.Create_file name | Create_directory name -> [ path name ]
        | Delete r -> [ path r.source ]
        | Copy r -> [ path r.destination ]
        | Rename r ->
          (if List.exists earlier ~f:(fun o -> Option.equal String.equal (renamed_to o) (Some (path r.source))) then [] else [ path r.source ])
          @ (if List.exists later ~f:(fun o -> Option.equal String.equal (renamed_from o) (Some (path r.destination))) then [] else [ path r.destination ]) in
      paths @ go (operation :: earlier) later in
  List.fold (go [] applied) ~init:(String.Set.empty, []) ~f:(fun (seen, paths) path ->
    if Set.mem seen path then seen, paths else Set.add seen path, path :: paths) |> snd |> List.rev
;;

let directory_save ?before_mutation t d =
  match Directory_buffer.plan d with
  | Error error -> notify t ("Invalid directory plan: " ^ Error.to_string_hum error)
  | Ok operations ->
    let moves = List.filter_map operations ~f:(function
      | Directory_plan.Rename r -> Some (normalize t (Filename.concat d.path r.source), Resource.normalize ~cwd:d.path r.destination)
      | _ -> None) in
    let coordination = Or_error.bind (check_resource_moves t moves) ~f:(fun () -> Or_error.try_with (fun () ->
      List.iter operations ~f:(fun operation ->
        let destination = match operation with
          | Directory_plan.Rename r -> Some r.destination | Copy r -> Some r.destination | _ -> None in
        Option.iter destination ~f:(fun name ->
          let path = Resource.normalize ~cwd:d.path name in
          if (match operation with Copy _ -> true | _ -> false) &&
            (Map.mem t.resources path || List.exists t.directories ~f:(fun other -> String.equal other.path path))
          then failwith "Copy destination belongs to an open resource; close it first";
          List.iter t.directories ~f:(fun other ->
            if not (Buffer_id.equal other.id d.id) && Directory_buffer.is_dirty other &&
              (String.equal other.path (Filename.dirname path) || String.is_prefix (Filename.dirname path) ~prefix:(other.path ^ "/"))
            then failwith "Destination directory has pending edits; save or undo those edits first"));
        match operation with
        | Delete r -> List.iter t.directories ~f:(fun other ->
            if Directory_buffer.is_dirty other && String.equal other.path (Filename.concat d.path r.source)
            then failwith "Deleted directory has pending edits; save or undo them first")
        | _ -> ()))) in
    match coordination with
    | Error error -> notify t (Error.to_string_hum error)
    | Ok () ->
      let reserved_paths = List.filter_map (ordered_buffers t) ~f:(fun b -> Editor.path (Controller.editor b.controller))
        @ List.map t.directories ~f:(fun d -> d.path) in
      let result = Directory_apply.apply ~reserved_paths ?before_mutation d in
      let t = { t with directory_changes = t.directory_changes @ changed_paths d result.applied } in
      let t = reconcile_paths t result.moves in
      let t = reindex t (List.map (ordered_buffers t) ~f:(fun b ->
        if Option.exists (Editor.path (Controller.editor b.controller)) ~f:(fun path ->
          List.exists result.deleted ~f:(fun deleted -> String.equal path deleted || String.is_prefix path ~prefix:(deleted ^ "/")))
        then { b with controller = Controller.mark_missing b.controller } else b)) in
      let fresh, refresh_error = if Option.is_some result.error then result.buffer, None else
        match Directory_buffer.load ~previous:result.buffer ~id:d.id ~path:d.path
          ~cell_width:t.cell_width ~keymap_config:t.keymap_config () with
        | Ok fresh -> Controller.close result.buffer.controller; fresh, None
        | Error error -> result.buffer, Some error in
      let t = { t with directories = List.map t.directories ~f:(fun old ->
         if Buffer_id.equal old.id d.id then fresh else old) } in
      let removed, directories = List.partition_tf t.directories ~f:(fun cached ->
        List.exists result.deleted ~f:(String.equal cached.path)) in
      List.iter removed ~f:(fun cached -> Controller.close cached.controller);
      let retained id = not (List.exists removed ~f:(fun cached -> Buffer_id.equal cached.id id)) in
      let t = { t with directories;
        directory = Option.map t.directory ~f:(fun id -> if retained id then id else d.id);
        remembered = Option.map t.remembered ~f:(fun id -> if retained id then id else d.id) } in
      let cache_errors = ref [] in
      let t = List.fold result.affected ~init:t ~f:(fun t path ->
        { t with directories = List.map t.directories ~f:(fun cached ->
          if Buffer_id.equal cached.id d.id || not (String.equal cached.path path) || Directory_buffer.is_dirty cached then cached
          else match Directory_buffer.load ~previous:cached ~id:cached.id ~path:cached.path ~cell_width:t.cell_width ~keymap_config:t.keymap_config () with
            | Ok fresh -> Controller.close cached.controller; fresh
            | Error error -> cache_errors := (cached.path, error) :: !cache_errors; cached) }) in
      let t = if result.completed = 0 then t else List.fold result.affected ~init:t ~f:refresh_tracked_resource in
      let text = Directory_plan.summary operations ^
        (match result.error with None -> "; directory saved" | Some error ->
          sprintf "; apply stopped after %d mutations: %s; actual backing paths reconciled; unresolved edits retained, save to retry"
            result.completed (Error.to_string_hum error)) ^
         Option.value_map refresh_error ~default:"" ~f:(fun error ->
           "; applied baseline retained, listing refresh failed: " ^ Error.to_string_hum error ^ "; refresh with Space r") ^
         String.concat (List.map !cache_errors ~f:(fun (path, error) ->
           "; affected listing refresh failed for " ^ Directory_identity.encode_name path ^ ": " ^ Error.to_string_hum error ^ "; visit it and refresh with Space r")) in
      let t = if Option.is_none result.error then t else
        let t = List.fold result.moves ~init:t ~f:(fun t (source, destination) ->
          notify t ("Actual backing: " ^ Directory_identity.encode_name (Filename.basename source)
            ^ " -> " ^ Directory_identity.encode_name (Filename.basename destination))) in
        let t = if List.is_empty result.applied then t else
          notify t ("Completed mutations: " ^ Directory_plan.summary result.applied) in
        match Directory_buffer.plan result.buffer with
        | Ok remaining -> notify t ("Remaining intent: " ^ Directory_plan.summary remaining)
        | Error _ -> t in
      { t with feedback = Feedback.apply t.feedback (Notify { source = "session"; scope = Some d.path
        ; severity = (if Option.is_none result.error && Option.is_none refresh_error && List.is_empty !cache_errors then Info else Error); text; history = true }) }
;;
let names bs = String.concat ~sep:", " (List.map bs ~f:(fun b -> Option.value (Controller.display_path b.controller) ~default:"[unnamed]"))

let context_exit editor =
  match Editor.mode editor with
  | Insert -> Some Command.Exit_insert
  | Visual _ -> Some Command.Exit_visual
  | Normal -> None
;;

let finish_context ?(preserve_visual = false) t =
  match active_controller t with
  | None -> t
  | Some c ->
    let command = match context_exit (Controller.editor c) with
      | Some Exit_visual when preserve_visual && not t.directory_focused -> None
      | command -> command in
    let c = match command with None -> c | Some command -> let c, _, _ = Controller.dispatch (install t c) [ Editor command ] in c in
    replace_active t (Controller.cancel_pending c)
;;

let remember_editor t =
  let secondary = active_editor_secondary t in
  Option.value_map t.active ~default:t ~f:(fun id ->
    let controller = Map.find_exn t.buffer_index id |> fun b -> b.controller in
    with_pane_views t ~secondary (Map.set (pane_views t ~secondary) ~key:id
      ~data:(Editor.pane_view (Controller.editor controller))))
;;

let pane_controller t ~secondary id =
  let c = Option.value_exn (find t id) in
  match Map.find (pane_views t ~secondary) id with
  | Some view -> Controller.with_pane_view c view
  | None when Option.is_some t.editor_split
      && Option.equal Buffer_id.equal (editor_id t ~secondary:(not secondary)) (Some id) ->
    Controller.with_pane_view ~copy:true c (Editor.pane_view (Controller.editor c))
  | None -> c
;;

let enter_editor t id controller =
  let t = { t with active = Some id; directory = (match t.placement with Major -> None | Side -> t.directory)
    ; directory_focused = false; empty_keymap = Keymap.reset t.empty_keymap } in
  replace_active t (Controller.cancel_pending (install t controller))
;;

let activate t id =
  if t.exited then Or_error.error_string "Session has exited"
  else match find t id with
  | None -> Or_error.error_string "Buffer is not open"
  | Some _ when Option.equal Buffer_id.equal t.active (Some id) && not t.directory_focused -> Ok t
  | Some _ ->
    let t = finish_context ~preserve_visual:(Option.is_some t.editor_split) t in
    if Option.equal Buffer_id.equal t.active (Some id) then
      Ok (enter_editor t id (Option.value_exn (find t id)))
    else
      let t = if Option.is_some t.editor_split then remember_editor t else t in
      let controller = if Option.is_some t.editor_split
        then pane_controller t ~secondary:(active_editor_secondary t) id
        else Option.value_exn (find t id) in
      Ok (enter_editor t id controller)
;;

let focus_other_editor t =
  if t.exited then Or_error.error_string "Session has exited"
  else match t.editor_split with
  | None -> Or_error.error_string "No second editor"
  | Some split ->
    let t = finish_context ~preserve_visual:true t |> remember_editor in
    let secondary = not split.active_secondary in
    let controller = pane_controller t ~secondary split.other in
    let editor_split = Some { other = Option.value_exn t.active; active_secondary = secondary } in
    Ok (enter_editor { t with editor_split } split.other controller)
;;

let open_or_activate_with ?(activate = activate) ~must_exist ~open_failed ~validate t path =
  let path = normalize t path in
  let activate t id =
    Result.map_error (activate t id) ~f:open_failed
    |> Result.map ~f:(fun t -> t, id)
  in
  if t.exited then Error (open_failed (Error.of_string "Session has exited"))
  else if Option.is_some (find_directory_path t path)
  then Error (open_failed (Error.of_string "Resource belongs to a directory buffer; navigate or refresh it instead"))
  else match find_resource t path with
  | Some (id, controller) -> Result.bind (validate controller) ~f:(fun () -> activate t id)
  | None ->
    let loaded = Controller.open_file ~must_exist ~keymap_config:t.keymap_config ~cell_width:t.cell_width path in
    Result.bind (Result.map_error loaded ~f:open_failed) ~f:(fun controller ->
      match validate controller with
      | Error error -> Controller.close controller; Error error
      | Ok () ->
         let id = Buffer_id.of_int t.next_id in
         let order = t.order @ [ id ] in
         let buffer_index = Map.set t.buffer_index ~key:id ~data:{ id; controller; generation = t.next_generation } in
         let buffers = snapshot buffer_index in
         let t = { t with order; buffer_index; buffers; labels = labels buffers
           ; file_lifetimes = ref ()
           ; source_changes = Set.add t.source_changes id
           ; resources = Map.set t.resources ~key:path ~data:id; next_id = t.next_id + 1; next_generation = t.next_generation + 1 } in
          (match activate t id with
           | Ok _ as result -> result
           | Error _ as result -> Controller.close controller; result))
;;

let open_or_activate ?(must_exist = false) ?(validate = fun _ -> Ok ()) t path =
  (* Callback exceptions are rejection too: never leak a newly loaded controller. *)
  let validate controller = Or_error.join (Or_error.try_with (fun () -> validate controller)) in
  open_or_activate_with ~must_exist ~open_failed:Fn.id ~validate t path
;;

let split_with t id =
  if t.exited then Or_error.error_string "Session has exited"
  else match t.active with
  | None -> Or_error.error_string "Open a file before splitting"
  | Some active when Buffer_id.equal active id ->
    Or_error.error_string "Choose a different file for the second editor"
  | Some _ when Option.is_some t.editor_split ->
    Or_error.error_string "Two editors are already open; select a tab in the focused pane"
  | Some active ->
    (match find t id with
     | None -> Or_error.error_string "Buffer is not open"
     | Some _ ->
       let t = finish_context ~preserve_visual:true t |> remember_editor in
       let controller = Option.value_exn (find t id) in
       let editor_split = Some { other = active; active_secondary = true } in
       Ok (enter_editor { t with editor_split } id controller))
;;

let split_open_file t path =
  open_or_activate_with ~activate:split_with ~must_exist:true ~open_failed:Fn.id
    ~validate:(fun _ -> Ok ()) t path
;;

let close_editor_split t =
  { t with editor_split = None; primary_views = Buffer_id.Map.empty; secondary_views = Buffer_id.Map.empty }
;;

(* This is a drawing snapshot; it must not run modal transitions or mutate the
   stored owner of either pane. *)
let other_editor_surface t =
  match t.editor_split with
  | None -> t
  | Some split ->
    let secondary = not split.active_secondary in
    let controller = pane_controller t ~secondary split.other in
    let b = Map.find_exn t.buffer_index split.other in
    let buffer_index = Map.set t.buffer_index ~key:b.id ~data:{ b with controller } in
    { t with active = Some split.other; directory_focused = false; buffer_index
    ; editor_split = Some { other = Option.value_exn t.active; active_secondary = secondary } }
;;

module Open_location = struct
  type position = { line : int; column : int }

  type request =
    { project_root : string
    ; relative_file : string
    ; position : position option
    }

  type failure =
    | Session_exited
    | Wrong_project of { expected : string; requested : string }
    | Invalid_relative_file of string
    | Target_unavailable of Error.t
    | Invalid_position of Error.t
  [@@deriving sexp_of]

  let to_error = function
    | Session_exited -> Error.of_string "Session has exited"
    | Wrong_project { expected; requested } ->
      Error.create_s [%message "Wrong project" (expected : string) (requested : string)]
    | Invalid_relative_file path ->
      Error.create_s [%message "Expected a relative file below the project root" (path : string)]
    | Target_unavailable error -> Error.tag error ~tag:"Cannot open location"
    | Invalid_position error -> Error.tag error ~tag:"Invalid location position"
  ;;
end

(* Document navigation for the active file, as a location request performs it:
   finish Insert/Visual first, then jump to [position] of the resulting editor. *)
let jump_active t ~position =
  let t = match active_controller t with
    | Some controller when Option.is_some (context_exit (Controller.editor controller)) ->
      finish_context t
    | _ -> t
  in
  let controller = Option.value_exn (active_controller t) in
  let line, column = position (Controller.editor controller) in
  Or_error.map (Controller.jump controller ~line ~column) ~f:(replace_active t)
;;

let open_location (t : t) (request : Open_location.request) =
  let open Open_location in
  let root = t.project_root in
  if t.exited then Error Session_exited
  else if Filename.is_relative request.project_root
          || String.contains request.project_root '\000'
          || not (String.equal root (normalize t request.project_root))
  then Error (Wrong_project { expected = root; requested = request.project_root })
  else
    let file = request.relative_file in
    let path = Resource.normalize ~cwd:root file in
    if not (Filename.is_relative file) || String.contains file '\000'
       || String.equal path root || not (Resource.within ~root path)
    then Error (Invalid_relative_file file)
    else
      let validate controller =
        match request.position with
        | None -> Ok ()
        | Some { line; column } ->
          (* Preview the same modal exit without touching the live controller
             or its mutable highlight runtime. Counted block insert can change
             the text on exit, so validate against that resulting snapshot. *)
          Or_error.try_with_join (fun () ->
            let editor = Controller.editor controller in
            let editor = Option.value_map (context_exit editor) ~default:editor
              ~f:(fun command -> fst (Editor.dispatch editor command)) in
            Or_error.map (Editor.go_to_display_position editor ~line ~column) ~f:ignore)
          |> Result.map_error ~f:(fun error -> Invalid_position error)
      in
      Result.map
        (open_or_activate_with ~must_exist:true ~open_failed:(fun e -> Target_unavailable e) ~validate t path)
        ~f:(fun (t, id) ->
          match request.position with
          | None -> t, id
          | Some { line; column } ->
            (* Activation selected the validated controller. Finishing its
               mode uses the same exit command as validation above. *)
            jump_active t ~position:(fun _ -> line, column) |> Or_error.ok_exn, id)
;;

let show_directory ?select t path =
  if t.exited then Or_error.error_string "Session has exited" else
  let path = normalize t path in
  let cached = find_directory_path t path in
  let loaded = if Map.mem t.resources path then Or_error.error_string "Resource belongs to an open file buffer; close it before browsing a replacement directory"
    else match cached with Some d -> Ok d | None ->
    Directory_buffer.load ~config:t.directory_config ~id:(Buffer_id.of_int t.next_id) ~path ~cell_width:t.cell_width ~keymap_config:t.keymap_config () in
  Or_error.map loaded ~f:(fun d ->
    let t = finish_context ~preserve_visual:(Option.is_some t.editor_split) t in
    let d = if Option.is_none cached then d else
      find_directory t d.id |> Option.value_exn in
    let d = Option.value_map select ~default:d ~f:(Directory_buffer.select d) in
    let d = { d with controller = Controller.cancel_pending d.controller } in
    { t with directories = d :: List.filter t.directories ~f:(fun old -> not (Buffer_id.equal old.id d.id))
      ; directory = Some d.id; remembered = Some d.id; directory_focused = true
      ; return_file = (if Option.is_none t.directory then t.active else t.return_file)
      ; next_id = (if Option.is_none cached then t.next_id + 1 else t.next_id) })
;;

let update_directory t d =
  { t with directories = List.map t.directories ~f:(fun old ->
      if Buffer_id.equal old.id d.Directory_buffer.id then d else old) }
;;

(* Placement/focus changes cancel prefixes, but do not discard the directory's
   selection or editing state. Only explicit file opening finishes Visual. *)
let focus_directory t focused =
  let leaving_insert = Option.exists (active_controller t) ~f:(fun c -> Mode.equal (Editor.mode (Controller.editor c)) Insert) in
  let t = if (focused && not t.directory_focused) || leaving_insert
    then finish_context ~preserve_visual:(Option.is_some t.editor_split) t else t in
  let t = match active_controller t with None -> t | Some c -> replace_active t (Controller.cancel_pending c) in
  let focused = focused && Option.is_some t.directory in
  let t = { t with directory_focused = focused } in
  match active_controller t with None -> t | Some c -> replace_active t (Controller.cancel_pending c)
;;

let set_directory_placement t placement =
  let t = { t with placement } in
  match directory_buffer t with
  | Some _ -> focus_directory t true
  | None ->
    let path = Option.value_map t.remembered ~default:t.startup_directory ~f:(fun id ->
      (find_directory t id |> Option.value_exn).path) in
    (match show_directory t path with Ok t -> t | Error e -> notify t (Error.to_string_hum e))
;;

let hide_directory t =
  if Option.is_none t.active then notify t "No file to return to" else
  let t = focus_directory t false in
  { t with directory = None }
;;

(* Read-only presentation snapshot for rendering the other retained surface. *)
let surface t ~directory =
  if directory then { t with directory_focused = true; placement = Major }
  else { t with directory_focused = false }
;;

(** Both batch sources resolve backing resources in listing order. A duplicate
    resource shares its first outcome, including mark clearing on success. *)
let batch_open t d entries ~clear_marks =
  let t, outcomes, first, opened, failed, skipped =
    List.fold entries ~init:(t, String.Map.empty, None, 0, 0, 0)
      ~f:(fun (t, outcomes, first, opened, failed, skipped) e ->
        let path = normalize t (Filename.concat d.Directory_buffer.path e.Directory_identity.Entry.name) in
        match Map.find outcomes path with
        | Some _ -> t, outcomes, first, opened, failed, skipped
        | None ->
          let outcome, t, first =
            if Directory_buffer.is_directory path || Directory_identity.Kind.equal e.kind Unsupported
            then `Skipped, notify t ("Batch skipped: " ^ Directory_identity.encode_name e.name), first
            else match Or_error.bind (Or_error.try_with (fun () ->
              if not (Poly.equal (Core_unix.stat path).st_kind Core_unix.S_REG)
              then failwith "Unsupported file kind")) ~f:(fun () -> open_or_activate t path) with
              | Ok (t, id) -> `Opened, t, Option.first_some first (Some id)
              | Error error -> `Failed, notify t (Directory_identity.encode_name e.name ^ ": " ^ Error.to_string_hum error), first in
          t, Map.set outcomes ~key:path ~data:outcome, first,
          opened + (if Poly.equal outcome `Opened then 1 else 0),
          failed + (if Poly.equal outcome `Failed then 1 else 0),
          skipped + (if Poly.equal outcome `Skipped then 1 else 0)) in
  (* Fetch the retained controller: successful opening finished its Visual context. *)
  let retained = find_directory t d.id |> Option.value_exn in
  let marks = if not clear_marks then retained.marks else
    List.fold entries ~init:retained.marks ~f:(fun marks e ->
      if Option.exists (Map.find outcomes (normalize t (Filename.concat d.path e.name)))
        ~f:(Poly.equal `Opened) then Set.remove marks e.id else marks) in
  let t = update_directory t { retained with marks } in
  let t = Option.value_map first ~default:t ~f:(fun id -> activate t id |> Or_error.ok_exn) in
  { t with feedback = Feedback.apply t.feedback (Notify { source = "session"; scope = None
    ; severity = (if failed = 0 && skipped = 0 then Info else Error)
    ; text = sprintf "Batch open: %d opened, %d failed, %d skipped" opened failed skipped; history = true }) }
;;

let navigation t (view : View_command.t) =
  let result = match view, input_directory t with
    | (Toggle_entry_mark | Mark_selection | Unmark_selection | Open_marked_files | Open_directory_entry), Some d
      when Result.is_error (Directory_buffer.rows d) ->
      Or_error.map (Directory_buffer.rows d) ~f:(fun _ -> t)
    | (Toggle_entry_mark | Mark_selection), Some d
      when List.exists (if View_command.equal view Toggle_entry_mark then
          Option.to_list (Directory_buffer.selected_row d) else Directory_buffer.selection_rows d)
        ~f:(fun r -> match r.Directory_identity.Row.identity with Existing _ -> false | Fresh | Copy _ -> true) ->
      Or_error.error_string "New rows require save before marking/opening"
    | Toggle_entry_mark, Some d -> Ok (update_directory t (Directory_buffer.toggle_mark d))
    | Mark_selection, Some d -> Ok (update_directory t (Directory_buffer.mark_selection d ~marked:true))
    | Unmark_selection, Some d -> Ok (update_directory t (Directory_buffer.mark_selection d ~marked:false))
    | Clear_directory_marks, Some d -> Ok (update_directory t { d with marks = Int.Set.empty })
    | Open_marked_files, Some d -> Ok (batch_open t d (Directory_buffer.marked_entries d) ~clear_marks:true)
    | Open_directory_entry, Some d when Option.is_some (Editor.selection (Controller.editor d.controller)) ->
      let fresh = List.count (Directory_buffer.selection_rows d) ~f:(fun r -> match r.Directory_identity.Row.identity with Existing _ -> false | Fresh | Copy _ -> true) in
      let t = batch_open t d (Directory_buffer.selection_entries d) ~clear_marks:false in
      Ok (if fresh = 0 then t else notify t (sprintf "%d new rows require save before opening" fresh))
    | View_command.Toggle_directory, None ->
      let path = Option.bind (active_controller t) ~f:(fun c -> Editor.path (Controller.editor c)) in
      let parent = Option.value_map path ~default:t.startup_directory ~f:Filename.dirname in
      (* A file's parent is a main-area toggle, regardless of the browser's
         last placement. Commit the move only after the parent opens. *)
      Or_error.map
        (show_directory ?select:(Option.map path ~f:Filename.basename) { t with return_file = t.active } parent)
        ~f:(fun t -> { t with placement = Major })
    | Toggle_directory, Some _ ->
      (match Option.first_some (Option.filter t.return_file ~f:(fun id -> Option.is_some (find t id))) t.active with
       | Some id -> activate t id
       | None -> Ok (notify t "No file to return to"))
    | Directory_parent, Some d -> show_directory ~select:(Filename.basename d.path) t (Filename.dirname d.path)
    | Refresh_directory, Some d ->
      Or_error.map (Directory_buffer.load ~previous:d ~id:d.id ~path:d.path ~cell_width:t.cell_width ~keymap_config:t.keymap_config ()) ~f:(fun fresh ->
        Controller.close d.controller;
        { t with directories = fresh :: List.filter t.directories ~f:(fun old -> not (Buffer_id.equal old.id d.id)) })
    | Open_directory_entry, Some d ->
      (match Directory_buffer.selected d with
       | None -> Ok (notify t (if Option.is_some (Directory_buffer.selected_row d)
           then "New row requires save before opening" else "No entry on this row"))
       | Some e ->
         let path = Filename.concat d.path e.name in
         if Directory_buffer.is_directory path then show_directory t path
         else if Directory_identity.Kind.equal e.kind Unsupported then Or_error.error_string ("Unsupported entry: " ^ Directory_identity.encode_name e.name)
         else Or_error.bind (Or_error.try_with (fun () ->
           if not (Poly.equal (Core_unix.stat path).st_kind Core_unix.S_REG) then failwith "Unsupported file kind"))
           ~f:(fun () -> Or_error.map (open_or_activate t path) ~f:fst))
    | _ -> Ok t in
  match result with Ok t -> t | Error error -> notify t (Error.to_string_hum error)
;;

let quit t ~force =
  if t.exited then t, Controller.Status.Exit else
  let dirty = recoverable t in
  let directories = dirty_directories t in
  if not force && (not (List.is_empty dirty) || not (List.is_empty directories))
  then notify t ("Unsaved changes: " ^ String.concat ~sep:", "
    (List.filter [ names dirty; String.concat ~sep:", " (List.map directories ~f:(fun d -> Directory_identity.encode_name d.path)) ] ~f:(fun s -> not (String.is_empty s)))
    ^ "; save them or force quit (Space Q)"), Controller.Status.Running
  else (dispose t; { t with exited = true }, Controller.Status.Exit)
;;

let save_as t id path =
  let path = normalize t path in
  match find t id with
  | None -> Or_error.error_string "File buffer is not open"
  | Some controller ->
    if Map.mem t.resources path && not (Option.equal Buffer_id.equal (Map.find t.resources path) (Some id))
      || Option.is_some (find_directory_path t path)
    then Or_error.error_string "Save-as destination belongs to another open resource" else
    Or_error.map (Controller.save_as (install t controller) path) ~f:(fun controller ->
      let t = Option.value_map (Editor.path (Controller.editor (Option.value_exn (find t id)))) ~default:t
        ~f:(fun old -> reconcile_paths t [ old, path ]) in
      let active = t.active and directory_focused = t.directory_focused in
      let t = replace_active { t with active = Some id; directory_focused = false } controller in
      let directories = List.map t.directories ~f:(fun d ->
        if Directory_buffer.is_dirty d || not (String.equal d.path (Filename.dirname path)) then d else
        match Directory_buffer.load ~previous:d ~id:d.id ~path:d.path ~cell_width:t.cell_width ~keymap_config:t.keymap_config () with
        | Ok fresh -> Controller.close d.controller; fresh | Error _ -> d) in
      { t with active; directory_focused; directories; resources = Map.set t.resources ~key:path ~data:id })
;;

let recreate_current t =
  match active_controller t with
  | None -> notify t "No file buffer to recreate"
  | Some _ when t.directory_focused -> notify t "Recreate targets a missing file tab, not a directory"
  | Some c ->
    match Controller.recreate (install t c) with
    | Error error -> notify t (Error.to_string_hum error)
    | Ok c ->
      let t = replace_active t c in
      { t with directories = List.map t.directories ~f:(fun d ->
        if Directory_buffer.is_dirty d || not (Option.exists (Editor.path (Controller.editor c))
          ~f:(fun path -> String.equal (Filename.dirname path) d.path)) then d else
        match Directory_buffer.load ~previous:d ~id:d.id ~path:d.path ~cell_width:t.cell_width ~keymap_config:t.keymap_config () with
        | Ok fresh -> Controller.close d.controller; fresh
        | Error _ -> d) }
;;

let rec dispatch t actions =
  if t.exited then t, [], Controller.Status.Exit
  else match actions with
  | [] -> t, [], Controller.Status.Running
  | Keymap.Action.View Recreate_missing_file :: rest -> dispatch (recreate_current t) rest
   | Keymap.Action.View (Toggle_directory | Open_directory_entry | Directory_parent | Refresh_directory
       | Toggle_entry_mark | Mark_selection | Unmark_selection | Clear_directory_marks | Open_marked_files as view) :: rest ->
    dispatch (navigation t view) rest
  | Keymap.Action.Editor (Quit | Force_quit as command) :: rest ->
    let t, status = quit t ~force:(Command.equal command Force_quit) in
    if Controller.Status.equal status Exit then t, [], status else dispatch t rest
  | Keymap.Action.Editor Save :: rest when t.directory_focused ->
    let t = Option.value_map (input_directory t) ~default:t ~f:(directory_save t) in
    dispatch t rest
  | Keymap.Action.Editor Reload :: rest when t.directory_focused ->
    dispatch (notify t "Directory reload is unavailable; undo edits then refresh (Space r)") rest
  | _ ->
    let prefix, rest = List.split_while actions ~f:(function
      | Keymap.Action.Editor (Quit | Force_quit) -> false
      | Keymap.Action.View Recreate_missing_file -> false
      | Keymap.Action.Editor (Save | Reload) when t.directory_focused -> false
      | Keymap.Action.View (Toggle_directory | Open_directory_entry | Directory_parent | Refresh_directory
          | Toggle_entry_mark | Mark_selection | Unmark_selection | Clear_directory_marks | Open_marked_files) -> false
      | _ -> true) in
    let rejected = t.directory_focused && List.exists prefix ~f:(function
      | Keymap.Action.Editor command -> not (Directory_buffer.allows command)
      | View _ -> false) in
    let t = if rejected then notify t "Directory action unavailable" else t in
    let prefix = if not t.directory_focused then prefix else List.filter prefix ~f:(function
      | Keymap.Action.Editor command -> Directory_buffer.allows command
      | View _ -> true) in
    let t, views = match active_controller t with
      | None -> t, List.filter_map prefix ~f:(function Keymap.Action.View view -> Some view | Editor _ -> None)
      | Some c ->
        let c, views, _ = Controller.dispatch (install t c) prefix in
        replace_active t c, views in
    let t, tail, status = dispatch t rest in
    t, views @ tail, status
;;

let handle_input t input =
  match active_controller t with
  | None ->
    let empty_keymap, actions = Keymap.feed t.empty_keymap ~mode:Normal input in
    dispatch { t with empty_keymap } actions
  | Some c -> let c, actions = Controller.feed_input (install t c) input in dispatch (replace_active t c) actions
;;

let save_current t = let t, _, _ = dispatch t [ Editor Save ] in t
let save_all t =
  if t.exited then t, [] else
  let original = t.active in
  let directory = t.directory in
  let directory_focused = t.directory_focused in
   let targets = List.map (recoverable t) ~f:(fun b -> b.id, `File b)
    @ List.map (dirty_directories t) ~f:(fun d -> d.id, `Directory d)
    |> List.sort ~compare:(fun (a, _) (b, _) -> Buffer_id.compare a b) in
  let t, results = List.fold targets ~init:(t, []) ~f:(fun (t, results) (id, target) ->
    match target with
    | `Directory _ ->
      let d = find_directory t id |> Option.value_exn in
      let t = directory_save t d in
      let d = find_directory t id |> Option.value_exn in
      t, results @ [ id, not (Directory_buffer.is_dirty d) ]
    | `File original ->
      let b = Map.find_exn t.buffer_index original.id in
      let c, _, _ = Controller.dispatch (install t b.controller) [ Editor Save ] in
      let t = replace_active { t with active = Some b.id; directory = None; directory_focused = false } c in
       t, results @ [ id, not (Controller.is_missing c || Editor.is_dirty (Controller.editor c)) ]) in
  let failures = List.count results ~f:(fun (_, ok) -> not ok) in
  let feedback = Feedback.apply t.feedback (Notify { source = "session"; scope = None
    ; severity = (if failures = 0 then Info else Error)
    ; text = sprintf "Save all: %d saved, %d failed" (List.length results - failures) failures; history = true }) in
  { t with active = original; directory; directory_focused; feedback }, results
;;

let save_buffer t id =
  if t.exited then t, Or_error.error_string "Session has exited" else
  match Map.find t.buffer_index id with
  | None -> t, Or_error.error_string "Not an open file buffer"
  | Some b ->
    let c, _, _ = Controller.dispatch (install t b.controller) [ Editor Save ] in
    let _, saved = Controller.take_saved c in
    let result = match saved, Editor.message (Controller.editor c) with
      | Some _, _ -> Ok ()
      | None, _ when Controller.is_missing c -> Or_error.error_string
          "Missing backing file: text retained; recreate it or save as"
      | None, Some (Editor.Message.Error text) -> Or_error.error_string text
      | None, (Some (Info _) | None) -> Or_error.error_string "Not written" in
    let active = t.active and directory_focused = t.directory_focused in
    let t = replace_active { t with active = Some id; directory_focused = false } c in
    { t with active; directory_focused }, result
;;

let close_buffer t id ~force =
  if t.exited then t, false else
  match find t id with
  | None ->
    (match find_directory t id with
     | None -> t, false
     | Some d when Directory_buffer.is_dirty d && not force ->
        notify t ("Unsaved directory: " ^ Directory_identity.encode_name d.path ^ "; save/retry, undo edits, or explicitly force close"), false
     | Some d ->
       Controller.close d.controller;
       let t = { t with directories = List.filter t.directories ~f:(fun old -> not (Buffer_id.equal old.id id))
         ; directory = Option.filter t.directory ~f:(fun current -> not (Buffer_id.equal current id))
         ; remembered = Option.filter t.remembered ~f:(fun current -> not (Buffer_id.equal current id)) } in
       let t = { t with directory_focused = t.directory_focused && Option.is_some t.directory } in
       let t = if Option.is_some t.active || Option.is_some t.directory then t else
         match show_directory t t.startup_directory with Ok t -> t | Error e -> notify t (Error.to_string_hum e) in
       t, true)
   | Some c when (Controller.is_missing c || Editor.is_dirty (Controller.editor c)) && not force ->
    notify t ("Unsaved buffer: " ^ Option.value (Editor.path (Controller.editor c)) ~default:"[unnamed]" ^ "; save it (Space w) or force close (Space b C)"), false
  | Some c ->
    let was_active = Option.equal Buffer_id.equal t.active (Some id) in
    let t = if was_active then finish_context t else t in
    Controller.close c;
    let index = List.findi_exn t.order ~f:(fun _ current -> Buffer_id.equal current id) |> fst in
    let order = List.filter t.order ~f:(fun current -> not (Buffer_id.equal current id)) in
    let buffer_index = Map.remove t.buffer_index id in
     let active = if was_active then
        match t.editor_split with
        | Some split when not (Buffer_id.equal split.other id) -> Some split.other
        | Some _ | None -> List.nth order (Int.min index (List.length order - 1))
        else t.active in
     let editor_split = Option.filter t.editor_split ~f:(fun split ->
        not (was_active || Buffer_id.equal split.other id)) in
     let buffer_index = match t.editor_split with
       | Some split when was_active && not (Buffer_id.equal split.other id) ->
         let b = Map.find_exn buffer_index split.other in
         let controller = pane_controller t ~secondary:(not split.active_secondary) b.id in
         Map.set buffer_index ~key:b.id ~data:{ b with controller }
       | _ -> buffer_index in
     let buffers = snapshot buffer_index in
     let retained_views views = if Option.is_none editor_split then Buffer_id.Map.empty else Map.remove views id in
    let resources = Option.value_map (Editor.path (Controller.editor c)) ~default:t.resources ~f:(fun path -> Map.remove t.resources path) in
    let feedback = Option.value_map (Editor.path (Controller.editor c)) ~default:t.feedback ~f:(fun resource ->
      List.fold (Feedback.Diagnostics.collections (Feedback.diagnostics t.feedback)) ~init:(Feedback.forget_resource t.feedback resource)
        ~f:(fun feedback collection -> if String.equal (normalize t collection.resource) resource
          then Feedback.forget_resource feedback collection.resource else feedback)) in
      let t = { t with order; buffer_index; buffers; labels = labels buffers; resources; active; editor_split; feedback
       ; primary_views = retained_views t.primary_views; secondary_views = retained_views t.secondary_views
      ; file_lifetimes = ref ()
      ; source_changes = Set.add t.source_changes id
      ; empty_keymap = (if was_active then Keymap.reset t.empty_keymap else t.empty_keymap)
      ; closed = t.closed @ Option.to_list (Editor.path (Controller.editor c)) } in
    let t = if not was_active then t else match active_controller t with None -> t | Some c -> replace_active t (Controller.cancel_pending (install t c)) in
    let t = if Option.is_none t.active && Option.is_some t.directory then focus_directory t true else t in
    let t = if Option.is_some t.active || Option.is_some t.directory then t else
      let path = Option.value_map t.remembered ~default:t.startup_directory ~f:(fun id ->
        (find_directory t id |> Option.value_exn).path) in
      match show_directory t path with Ok t -> t | Error error -> notify t (Error.to_string_hum error) in
    t, true
;;
module Reconciled = struct
  type t =
    { reloaded : Buffer_id.t list
    ; missing : Buffer_id.t list
    ; dirty : Buffer_id.t list
    ; busy : Buffer_id.t list
    ; failed : (Buffer_id.t * Error.t) list
    }
  [@@deriving sexp_of]

  let empty = { reloaded = []; missing = []; dirty = []; busy = []; failed = [] }
end

let reconcile t ~under =
  let within path = List.exists under ~f:(fun root -> Resource.within ~root path) in
  let report = ref Reconciled.empty in
  let note f = report := f !report in
  let changed = ref t.source_changes in
  let buffers = List.map (ordered_buffers t) ~f:(fun b ->
    match Editor.path (Controller.editor b.controller) with
    | Some path when within path ->
      let controller, (disk : Controller.Disk.t) = Controller.reconcile_with_disk b.controller in
      (match disk with
       | Unchanged -> ()
       | Reloaded ->
         changed := Set.add !changed b.id;
         note (fun r -> { r with reloaded = r.reloaded @ [ b.id ] })
       | Missing -> note (fun r -> { r with missing = r.missing @ [ b.id ] })
       | Dirty -> note (fun r -> { r with dirty = r.dirty @ [ b.id ] })
       | Busy -> note (fun r -> { r with busy = r.busy @ [ b.id ] })
       | Failed error -> note (fun r -> { r with failed = r.failed @ [ b.id, error ] }));
      { b with controller }
    | Some _ | None -> b) in
  let report = !report in
  if [%equal: Buffer_id.t list] (report.reloaded @ report.missing @ report.dirty @ report.busy
       @ List.map report.failed ~f:fst) []
  then t, report
  else (
    let t = reindex t buffers in
    let t = { t with source_changes = !changed } in
    let label id = Option.value (List.Assoc.find (buffer_labels t) id ~equal:Buffer_id.equal) ~default:"[unnamed]" in
    let path id = Option.value_map (find t id) ~default:"" ~f:(fun c -> Option.value (Editor.path (Controller.editor c)) ~default:"") in
    let identity id = { Feedback.Identity.source = "file"; kind = Reload; resource = path id } in
    let feedback = List.fold report.reloaded ~init:t.feedback ~f:(fun feedback id ->
      Feedback.apply feedback (Resolve (identity id))) in
    let feedback = List.fold report.failed ~init:feedback ~f:(fun feedback (id, error) ->
      Feedback.apply feedback (Failed (identity id, Error,
        sprintf "Failed to reload %s: %s" (path id) (Error.to_string_hum error)))) in
    let part title ids = if List.is_empty ids then [] else
      [ title ^ ": " ^ String.concat ~sep:", " (List.map ids ~f:label) ] in
    let parts = part "Reloaded from disk" report.reloaded
      @ part "Deleted on disk (kept, marked missing)" report.missing
      @ part "Not reloaded, unsaved changes" report.dirty
      @ part "Not reloaded in Insert/Visual mode" report.busy in
    let feedback = if List.is_empty parts then feedback else
      Feedback.apply feedback (Notify { source = "session"; scope = None
        ; severity = (if List.is_empty (report.missing @ report.dirty @ report.busy) then Info else Warning)
        ; text = String.concat ~sep:"; " parts; history = true }) in
    { t with feedback }, report)
;;

let close_current t ~force = match t.active with None -> t, false | Some id -> close_buffer t id ~force
let feedback t = t.feedback
let take_clipboard t = { t with clipboard = None }, t.clipboard
let take_saved t = { t with saved = [] }, t.saved
let saved t = t.saved
let take_directory_changes t = { t with directory_changes = [] }, t.directory_changes
let directory_changes t = t.directory_changes
let take_closed t = { t with closed = [] }, t.closed

(* Project sessions. *)

let below_root ~root path =
  if String.equal path root || not (Resource.within ~root path) then None
  else
    let prefix = if String.is_suffix root ~suffix:"/" then root else root ^ "/" in
    String.chop_prefix path ~prefix
;;

let snapshot_buffers t ~root : Project_session.Buffers.t =
  let root = normalize t root in
  let other_slot = Option.filter t.editor_split ~f:(fun split ->
    not (Option.equal Buffer_id.equal t.active (Some split.other))) in
  let files = List.filter_map (ordered_buffers t) ~f:(fun b ->
    if not (Controller.Kind.equal (Controller.kind b.controller) File) then None
    else Option.map (Editor.path (Controller.editor b.controller)) ~f:(fun path ->
      (* The other editor slot shows its own cursor for its buffer. *)
      let controller = match other_slot with
        | Some split when Buffer_id.equal split.other b.id ->
          pane_controller t ~secondary:(not split.active_secondary) b.id
        | _ -> b.controller in
      let editor = Controller.editor controller in
      let line, column = Editor.display_position_of_offset editor (Editor.cursor editor)
        |> Result.ok |> Option.value ~default:(1, 1) in
      let path = Option.value (below_root ~root path) ~default:path in
      b.id, { Project_session.Tab.path; line; column })) in
  let index id = Option.bind id ~f:(fun id ->
    List.findi files ~f:(fun _ (b, _) -> Buffer_id.equal b id) |> Option.map ~f:fst) in
  let active = match index t.active with
    | Some _ as active -> active
    | None -> if List.is_empty files then None else Some 0 in
  let split = Option.bind other_slot ~f:(fun split ->
    Option.bind (index (Some split.other)) ~f:(fun other ->
      if Option.equal Int.equal (Some other) active then None
      else Some { Project_session.Buffers.other; active_secondary = split.active_secondary })) in
  { tabs = List.map files ~f:snd; active; split }
;;

module Restored = struct
  type t =
    { opened : int
    ; skipped : (string * Error.t) list
    }
  [@@deriving sexp_of]
end

(* Same document navigation as [open_location], but a position the retained text
   no longer reaches is clamped to the last line / the end of its line. *)
let clamped_position t ~line ~column editor =
  let text = Editor.text editor in
  (* The empty line after a final newline is not a line of the file. *)
  let count = Text_buffer.line_count text in
  let last = if count > 1 && String.is_empty (Text_buffer.line_text text (count - 1)) then count - 1 else count in
  let line = Int.clamp_exn line ~min:1 ~max:last in
  let width = Cell_layout.Index.total_width (Text_buffer.line_layout text ~width:t.cell_width (line - 1)) in
  line, Int.clamp_exn column ~min:1 ~max:(width + 1)
;;

let restore_tab t ~root (tab : Project_session.Tab.t) =
  Or_error.try_with_join (fun () ->
    let path = if Filename.is_relative tab.path then Resource.normalize ~cwd:root tab.path
      else normalize t tab.path in
    let regular () =
      match Core_unix.stat path with
      | { st_kind = S_REG; _ } -> Ok ()
      | _ -> Or_error.error_s [%message "Not a regular file" path]
      | exception Core_unix.Unix_error (ENOENT, _, _) -> Or_error.error_s [%message "File no longer exists" path]
      | exception exn -> Or_error.error_s [%message "Cannot open" path (exn : exn)] in
    (* Retained buffers are activated as they are, even when missing on disk. Never
       start reading a FIFO or device. *)
    let checked = if Option.is_some (find_resource t path) then Ok () else regular () in
    Or_error.bind checked ~f:(fun () ->
      let validate c =
        if Controller.Kind.equal (Controller.kind c) File then Ok ()
        else Or_error.error_s [%message "Not a file" path] in
      Or_error.map (open_or_activate ~must_exist:true ~validate t path) ~f:(fun (t, id) ->
        let t = match jump_active t ~position:(clamped_position t ~line:tab.line ~column:tab.column) with
          | Ok t -> t
          | Error _ -> t in
        t, id)))
;;

let restore_buffers t ~root (saved : Project_session.Buffers.t) =
  let root = normalize t root in
  let t, ids, skipped = List.fold saved.tabs ~init:(t, [], []) ~f:(fun (t, ids, skipped) tab ->
    match restore_tab t ~root tab with
    | Ok (t, id) -> t, Some id :: ids, skipped
    | Error error -> t, None :: ids, (tab.path, error) :: skipped) in
  let ids = Array.of_list (List.rev ids) in
  let restored i = if i >= 0 && i < Array.length ids then ids.(i) else None in
  let restored_active = Option.first_some (Option.bind saved.active ~f:restored)
    (Array.find_map ids ~f:Fn.id) in
  let arrange t active =
    let split = Option.bind saved.split ~f:(fun split ->
      Option.bind (restored split.other) ~f:(fun other ->
        Option.some_if (not (Buffer_id.equal other active)) (other, split.active_secondary))) in
    let plain () = Or_error.ok (activate t active) |> Option.value ~default:t in
    match split with
    | None -> plain ()
    | Some (other, active_secondary) ->
      let t = if Option.is_some t.editor_split then close_editor_split t else t in
      (* [split_with] puts its argument in the active secondary slot. *)
      let split = if active_secondary
        then Or_error.bind (activate t other) ~f:(fun t -> split_with t active)
        else Or_error.bind (activate t active) ~f:(fun t ->
          Or_error.bind (split_with t other) ~f:focus_other_editor) in
      (match split with Ok t -> t | Error _ -> plain ())
  in
  let t = match restored_active with
    | None -> t
    | Some active -> Option.value (Option.try_with (fun () -> arrange t active)) ~default:t in
  t, { Restored.opened = Array.count ids ~f:Option.is_some; skipped = List.rev skipped }
;;

module For_testing = struct
  let save_directory t id ~before_mutation =
    let d = find_directory t id |> Option.value_exn in
    directory_save ~before_mutation t d
  ;;
end
