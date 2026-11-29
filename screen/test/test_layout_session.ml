open! Core
open Cobalt_app
open Cobalt_screen
module Layout = Project_session.Layout

(* Project session layout: [Ui_state.layout_snapshot] and [Ui_state.restore_layout]. *)

let width = Test_layout_presets.width
let height = Test_layout_presets.height
let command = Test_layout_presets.command
let run = Test_layout_presets.run
let create = Test_layout_presets.create
let assert_band = Test_layout_presets.assert_band
let silver_band = Test_layout_presets.silver_band
let snapshot = Ui_state.layout_snapshot
let show ui = print_s [%sexp (snapshot ui : Layout.t)]
let focus ui = Ui_state.focused_view ui ~width ~height
let message ui = Option.map (Ui_state.message ui) ~f:(fun (m : Ui_state.Message.t) -> m.text)
let active ui = Session.active_id (Ui_state.session ui)

(* Restore with the invariants every restore keeps: no notice or feedback, the same
   buffers and active buffer, and document focus when the document had it. *)
let restore ui layout =
  let restored = Ui_state.restore_layout ui ~width ~height layout in
  assert (Option.equal String.equal (message ui) (message restored));
  assert (Option.equal String.equal (Ui_state.capture_notice ui) (Ui_state.capture_notice restored));
  assert (Option.equal Buffer_id.equal (active ui) (active restored));
  assert (
    List.equal Buffer_id.equal
      (List.map (Session.buffers (Ui_state.session ui)) ~f:fst)
      (List.map (Session.buffers (Ui_state.session restored)) ~f:fst));
  if Cobalt_tile.View_id.equal (focus ui) Ui_state.document_id
  then assert (Cobalt_tile.View_id.equal (focus restored) Ui_state.document_id);
  restored
;;

(* Snapshot, restore onto a fresh state, and require the same snapshot. *)
let round_trip ?(target = create ()) ui =
  let layout = snapshot ui in
  let restored = restore target layout in
  if not (Layout.equal layout (snapshot restored))
  then
    raise_s
      [%message "round trip" (layout : Layout.t) ~restored:(snapshot restored : Layout.t)];
  restored
;;

let%expect_test "fresh state: workspace, no preset, startup tiles" =
  show (create ());
  [%expect
    {|
    ((presentation Workspace) (preset ())
     (visible_tiles (problems silver-overview status)) (directory_side false))
    |}];
  show (Helpers.ui "x");
  [%expect
    {|
    ((presentation Workspace) (preset ()) (visible_tiles ())
     (directory_side false))
    |}];
  let ui = Ui_state.restore_layout (create ()) ~width ~height (snapshot (create ())) in
  show ui;
  [%expect
    {|
    ((presentation Workspace) (preset ())
     (visible_tiles (problems silver-overview status)) (directory_side false))
    |}]
;;

let%expect_test "Default preset round trips" =
  let ui = command (create ()) "Layout: Default" in
  show ui;
  [%expect
    {|
    ((presentation Workspace) (preset (Default))
     (visible_tiles (problems silver-overview status)) (directory_side false))
    |}];
  let restored = round_trip ui in
  assert_band restored [ Problems_tile.id; Silver_overview_tile.id ];
  assert (
    Option.equal Cobalt_input.View_command.Layout.equal (Ui_state.last_layout restored) (Some Default))
;;

let%expect_test "Silver preset round trips; manual tile changes keep the preset" =
  let ui = command (create ()) "Layout: Silver" in
  show ui;
  [%expect
    {|
    ((presentation Workspace) (preset (Silver))
     (visible_tiles (silver-kickoff silver-overview silver-stage status))
     (directory_side false))
    |}];
  let restored = round_trip ui in
  assert_band restored silver_band;
  assert (Option.is_some (Ui_state.view_layout restored ~width ~height Ui_state.status_id));
  assert (not (Ui_state.view_visible restored Problems_tile.id));
  (* Hide Overview after the preset: the preset is still the last one applied. *)
  let ui = command ui "ov" |> Fn.flip command "hide" in
  let ui = run ui "<Esc>" in
  show ui;
  [%expect
    {|
    ((presentation Workspace) (preset (Silver))
     (visible_tiles (silver-kickoff silver-stage status)) (directory_side false))
    |}];
  let restored = round_trip ui in
  assert (not (Ui_state.view_visible restored Silver_overview_tile.id));
  assert (Ui_state.view_visible restored Silver_stage_tile.id);
  (* Status off is a tile too. *)
  let ui = run ui " vt" in
  let restored = round_trip ui in
  assert (Option.is_none (Ui_state.view_layout restored ~width ~height Ui_state.status_id))
;;

let%expect_test "Silver unavailable: the preset is skipped, the rest applied" =
  let ui = run (command (create ()) "Layout: Silver") " vz" in
  let target = create ~views:[] () in
  let restored = restore target (snapshot ui) in
  show restored;
  [%expect
    {|
    ((presentation Zen) (preset ()) (visible_tiles (status))
     (directory_side false))
    |}];
  assert (Ui_state.zen restored);
  assert (not (Ui_state.view_visible restored Problems_tile.id))
;;

let%expect_test "Zen remembers its band; leaving Zen after restore shows it" =
  let ui = run (command (create ()) "Layout: Silver") " vz" in
  show ui;
  [%expect
    {|
    ((presentation Zen) (preset (Silver))
     (visible_tiles (silver-kickoff silver-overview silver-stage status))
     (directory_side false))
    |}];
  let restored = round_trip ui in
  assert (Ui_state.zen restored);
  assert (Option.is_none (Ui_state.view_layout restored ~width ~height Silver_stage_tile.id));
  let unzen = run restored " vz" in
  assert (not (Ui_state.zen unzen));
  assert_band unzen silver_band;
  assert (Option.is_some (Ui_state.view_layout unzen ~width ~height Silver_stage_tile.id))
;;

let%expect_test "Bare round trips and leaves to the presentation before it" =
  let ui = run (command (create ()) "Layout: Default") " vB" in
  assert (Ui_state.bare ui);
  let restored = round_trip ui in
  assert (Ui_state.bare restored);
  (* The preset puts the target in Workspace first, so Bare returns there. *)
  let left = run restored " vB" in
  assert (Presentation.equal (Ui_state.presentation left) Workspace);
  assert_band left [ Problems_tile.id; Silver_overview_tile.id ];
  (* Without a preset, Bare returns to the target's own presentation. *)
  let layout = { (snapshot ui) with preset = None } in
  let restored = restore (run (create ()) " vz") layout in
  assert (Ui_state.bare restored);
  assert (Presentation.equal (Ui_state.presentation (run restored " vB")) Zen);
  (* And restoring Workspace or Zen onto a Bare state leaves Bare. *)
  let restored = restore ui { layout with presentation = Zen } in
  assert (Ui_state.zen restored);
  let restored = restore ui { layout with presentation = Workspace } in
  assert (Presentation.equal (Ui_state.presentation restored) Workspace);
  [%expect {| |}]
;;

let%expect_test "unknown and uninstalled names are ignored; unlisted tiles are hidden" =
  let layout =
    { Layout.presentation = Workspace
    ; preset = None
    ; visible_tiles = [ "no-such-view"; "demo-report"; "history"; "terminal"; "document" ]
    ; directory_side = false
    }
  in
  let restored = restore (create ()) layout in
  show restored;
  [%expect
    {|
    ((presentation Workspace) (preset ()) (visible_tiles (history))
     (directory_side false))
    |}];
  assert_band restored [ History_tile.id ];
  assert (Option.is_none (Ui_state.view_layout restored ~width ~height Ui_state.status_id));
  (* Restoring onto a state where a closed view had focus returns to the document. *)
  let focused = run (create ()) " vo" in
  assert (Cobalt_tile.View_id.equal (focus focused) Problems_tile.id);
  let restored = restore focused layout in
  assert (Cobalt_tile.View_id.equal (focus restored) Ui_state.document_id);
  assert (not (Ui_state.view_visible restored Problems_tile.id));
  (* Every snapshot restores onto any state. *)
  let states =
    [ create (); create ~views:[] (); Helpers.ui "x"; command (create ()) "Layout: Silver"
    ; run (create ()) " vB"; create ~standalone_layouts:false ()
    ]
  in
  List.iter states ~f:(fun target ->
    List.iter states ~f:(fun source -> ignore (restore target (snapshot source) : Ui_state.t)))
;;

let%expect_test "directory_side shows the startup browser without taking focus" =
  Test_editor_split.with_files (fun root a b _ ->
    let ui = Test_editor_split.create a in
    let ui, _ = Ui_state.open_file ui ~width ~height b |> Or_error.ok_exn in
    assert (not (snapshot ui).directory_side);
    let layout = { (snapshot ui) with directory_side = true } in
    let restored = restore ui layout in
    assert (Layout.equal (snapshot restored) layout);
    assert (Option.is_some (Ui_state.side_layout restored ~width ~height));
    assert (Option.is_none (Session.input_directory (Ui_state.session restored)));
    let directory = Session.directory_buffer (Ui_state.session restored) |> Option.value_exn in
    assert (String.equal directory.path root);
    (* Already shown: nothing changes. *)
    let again = restore restored layout in
    assert (Layout.equal (snapshot again) layout);
    (* [false] leaves an existing browser alone. *)
    let kept = restore restored { layout with directory_side = false } in
    assert (Option.is_some (Ui_state.side_layout kept ~width ~height));
    (* The user's own side browser snapshots as shown, and hidden as not. *)
    let side = run (run ui " ds") "<Tab>" in
    assert (Option.is_some (Ui_state.side_layout side ~width ~height));
    assert (snapshot side).directory_side;
    Session.dispose (Ui_state.session restored);
    Session.dispose (Ui_state.session side));
  [%expect {| |}]
;;

let%expect_test "configured startup layout: preset without notice, presentation kept" =
  let start ui layout =
    let configured = Ui_state.apply_startup_layout ui ~width ~height layout in
    assert (Option.equal String.equal (message ui) (message configured));
    configured
  in
  let ui = start (create ()) Silver in
  show ui;
  assert_band ui silver_band;
  (* Zen and Bare survive; leaving them shows the configured band. *)
  let zen = start (run (create ()) " vz") Silver in
  assert (Ui_state.zen zen);
  assert_band (run zen " vz") silver_band;
  let bare = start (run (create ()) " vB") Silver in
  assert (Ui_state.bare bare);
  assert_band (run bare " vB") silver_band;
  (* Silver without the adapter, and hosted editors: unchanged. *)
  let unavailable = create ~views:[] () in
  show (start unavailable Silver);
  let hosted = create ~standalone_layouts:false () in
  show (start hosted Default);
  show (start (create ()) Default);
  [%expect
    {|
    ((presentation Workspace) (preset (Silver))
     (visible_tiles (silver-kickoff silver-overview silver-stage status))
     (directory_side false))
    ((presentation Workspace) (preset ()) (visible_tiles (problems status))
     (directory_side false))
    ((presentation Workspace) (preset ())
     (visible_tiles (problems silver-overview status)) (directory_side false))
    ((presentation Workspace) (preset (Default))
     (visible_tiles (problems silver-overview status)) (directory_side false))
    |}]
;;
