open! Core
open Cobalt_screen

let text spans = String.concat (List.map spans ~f:(fun (span : Span.t) -> span.text))

let%test_unit "GitHub states share semantic colors" =
  List.iter
    [ "OPEN", Style.Diff_added
    ; "Success", Diff_added
    ; "FAILURE", Error
    ; "timed_out", Error
    ; "in_progress", Warning
    ; "pending", Warning
    ; "queued", Warning
    ; "cancelled", Stale
    ; "skipped", Stale
    ; "draft", Warning
    ; "merged", Diff_hunk
    ; "completed", Status
    ]
    ~f:(fun (state, style) ->
      assert (Style.equal (Github_ui.status state) style);
      let badge = Github_ui.badge state in
      assert (String.is_suffix (text badge) ~suffix:state);
      assert (List.for_all badge ~f:(fun span -> Style.equal span.style style)))
;;

let%test_unit "badge symbols occupy one display cell" =
  List.iter
    [ "success", "✓"; "failure", "×"; "queued", "◌"; "skipped", "–"
    ; "merged", "◆"; "unknown", "?" ]
    ~f:(fun (state, symbol) ->
      assert (Cell_map.total_width (Cell_map.glyphs symbol) = 1);
      let badge = Github_ui.badge state in
      assert (String.equal (text badge) (symbol ^ " " ^ state));
      assert (Span.total_width badge = String.length state + 2))
;;

let%test_unit "cell-safe text and padding" =
  let cells = Github_ui.spans [ Style.Diff_added, "界\n" ] in
  assert (not (String.contains (text cells) '\n'));
  assert (Span.total_width cells > 2);
  let clipped = Github_ui.row ~width:1 cells in
  assert (String.equal (text clipped) " ");
  let padded = Github_ui.row ~width:12 cells in
  assert (Span.total_width padded = 12);
  assert (Style.equal (List.last_exn padded).style Status)
;;

let%test_unit "panel dimensions and adaptive frame" =
  let body = [ Github_ui.spans [ Style.Status, "界body" ] ] in
  List.iter [ -1; 0; 1; 5; 6; 20; 120 ] ~f:(fun width ->
    List.iter [ -1; 0; 1; 2; 3; 10 ] ~f:(fun height ->
      let panel = Github_ui.panel ~title:"界 title" ~focused:true ~width ~height body in
      assert (List.length panel = Int.max 0 height);
      assert (List.for_all panel ~f:(fun row -> Span.total_width row = Int.max 0 width));
      if width >= 6 && height >= 3
      then (
        let heading = List.hd_exn panel in
        assert (String.is_prefix (text heading) ~prefix:"╭");
        assert (String.is_suffix (text heading) ~suffix:"╮");
        assert (List.for_all heading ~f:(fun s ->
          Style.equal s.style Border_focused || Style.equal s.style Title_special));
        assert (String.is_prefix (text (List.last_exn panel)) ~prefix:"╰"))
      else if width >= 2 && height >= 1
      then assert (String.is_prefix (text (List.hd_exn panel)) ~prefix:"界")));
  let unfocused = Github_ui.panel ~title:"PR" ~focused:false ~width:12 ~height:3 body in
  assert (Style.equal (List.hd_exn (List.hd_exn unfocused)).style Border)
;;

let%test_unit "beside independently crops and pads" =
  let left = [ Github_ui.spans [ Style.Error, "left" ]; []; [] ] in
  let right = [ Github_ui.spans [ Style.Warning, "界" ] ] in
  let rows = Github_ui.beside ~left_width:2 ~right_width:3 ~height:2 left right in
  assert (List.equal String.equal (List.map rows ~f:text) [ "le 界 "; "      " ]);
  assert (List.for_all rows ~f:(fun row -> Span.total_width row = 6));
  assert (Github_ui.beside ~left_width:0 ~right_width:0 ~height:1 [] []
          |> List.map ~f:text |> List.equal String.equal [ " " ])
;;
