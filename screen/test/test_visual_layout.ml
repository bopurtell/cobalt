open! Core
open Cobalt_core
open Cobalt_screen

let text source = Text_buffer.of_string source |> Result.ok |> Option.value_exn

let rows layout =
  List.init (Visual_layout.count layout) ~f:(fun i ->
    let row = Visual_layout.row layout i |> Option.value_exn in
    row.line, row.left, Array.to_list row.glyphs |> List.map ~f:(fun g -> g.text))
;;

let%test_unit "recent edits rewrap changed lines and shift unchanged suffix rows" =
  let before = text "prefix words\nmiddle\nsuffix words" in
  let original = Visual_layout.create ~enabled:true before ~width:6 in
  let after = Text_buffer.replace before ~pos:13 ~len:6 "new\nmore"
    |> Result.ok |> Option.value_exn in
  let updated = Visual_layout.create ~enabled:true after ~width:6 in
  let fresh = Visual_layout.create ~enabled:true (text (Text_buffer.to_string after)) ~width:6 in
  assert ([%equal: (int * int * string list) list] (rows updated) (rows fresh));
  let reverted = Visual_layout.create ~enabled:true before ~width:6 in
  assert ([%equal: (int * int * string list) list] (rows original) (rows reverted))
;;

let%test_unit "full end-of-line caret gets a temporary visual row" =
  let text = text "abcdefgh\nnext" in
  let normal = Visual_layout.create ~enabled:true text ~width:4 in
  let insertion = Visual_layout.create ~enabled:true ~end_cursor:(0, 8) text ~width:4 in
  assert (Visual_layout.count normal = 3);
  assert (Visual_layout.count insertion = 4);
  assert ([%equal: int * (int * int)]
    (Visual_layout.cursor insertion ~width:4 ~line:0 ~span:(8, 1)) (2, (0, 1)));
  assert (Visual_layout.offset insertion text ~row:2 ~column:0 = 8);
  assert (Visual_layout.line insertion 3 = 1)
;;
