open! Core
open Cobalt_app
open Cobalt_core
open Cobalt_screen
module Settings = Cobalt_config_runtime.Settings

let width = 40
let height = 12
let editor ui = Controller.editor (Ui_state.controller ui)
let text ui = Text_buffer.to_string (Editor.text (editor ui))
let geometry ui = Ui_state.geometry ui ~width ~height
let frame ui = Frame.render ui ~width ~height
let run ui notation = Helpers.run ~width ~height ui (Helpers.keys notation)

let create ?(soft_wrap = true) source =
  Ui_state.apply_configuration (Helpers.ui source) { Settings.default with soft_wrap }
  |> Result.ok_or_failwith
;;

let document_rows ui =
  let g = (geometry ui).text in
  let frame = frame ui in
  List.iter frame.rows ~f:(fun row -> assert (Span.total_width row = width));
  List.init g.height ~f:(fun i ->
    let row = List.nth_exn frame.rows (g.y + i) in
    let prefix n =
      Span.take row ~n |> List.map ~f:(fun span -> span.Span.text) |> String.concat
    in
    String.drop_prefix (prefix (g.x + g.width)) (String.length (prefix g.x)))
;;

let check_cursor ui ~x ~y =
  let cursor = (frame ui).cursor |> Option.value_exn in
  let g = (geometry ui).text in
  assert (cursor.x = g.x + x && cursor.y = g.y + y)
;;

let%test_unit "soft wrap draws continuation rows but retains logical lines and edits" =
  let cols = (geometry (create "")).text.width in
  let first = String.make cols 'a' in
  let second = String.make cols 'b' in
  let source = first ^ second ^ "xyz\nnext" in
  let ui = create source in
  let rows = document_rows ui in
  assert (String.equal (List.nth_exn rows 0) first);
  assert (String.equal (List.nth_exn rows 1) second);
  assert (String.equal (String.strip (List.nth_exn rows 2)) "xyz");
  assert (String.equal (String.strip (List.nth_exn rows 3)) "next");
  assert (Text_buffer.line_count (Editor.text (editor ui)) = 2);
  let ui = run ui "$" in
  check_cursor ui ~x:2 ~y:2;
  assert ((Ui_state.fitted_scroll ui ~width ~height).left = 0);
  assert (Editor.cursor_line (editor ui) = 0);
  let ui = run ui "i!<Esc>" in
  assert (String.equal (text ui) (first ^ second ^ "xy!z\nnext"));
  let ui = run ui "u" in
  assert (String.equal (text ui) source);
  let ui = run ui "0j" in
  assert (Editor.cursor_line (editor ui) = 1);
  check_cursor ui ~x:0 ~y:3
;;

let%test_unit "cursor follows a wrapped long line through scroll and resize" =
  let cols = (geometry (create "")).text.width in
  let source = String.make (20 * cols + 3) 'a' ^ "\nlast" in
  let ui = run (create source) "$" in
  let check_visible ui ~width ~height =
    let g = (Ui_state.geometry ui ~width ~height).text in
    let cursor = (Frame.render ui ~width ~height).cursor |> Option.value_exn in
    assert (cursor.x >= g.x && cursor.x < g.x + g.width);
    assert (cursor.y >= g.y && cursor.y < g.y + g.height);
    assert ((Ui_state.fitted_scroll ui ~width ~height).left = 0)
  in
  check_visible ui ~width ~height;
  assert (Editor.cursor (editor ui) = 20 * cols + 2);
  let ui = Helpers.run ~width:64 ~height:8 ui [ Ui_state.Input.Resize ] in
  check_visible ui ~width:64 ~height:8;
  assert (Editor.cursor (editor ui) = 20 * cols + 2);
  assert (String.equal (text ui) source);
  let ui = Helpers.run ~width ~height ui [ Ui_state.Input.Resize ] in
  let ui = run ui "0" in
  check_cursor ui ~x:0 ~y:0;
  assert ((Ui_state.fitted_scroll ui ~width ~height).top = 0)
;;

let%test_unit "mouse clicks on continuation rows use the original character offsets" =
  let cols = (geometry (create "")).text.width in
  let source = String.make cols 'a' ^ "bcd\nnext" in
  let ui = create source in
  let g = (geometry ui).text in
  let ui =
    Helpers.run ~width ~height ui
      [ Ui_state.Input.Pointer { action = `Left_click; x = g.x + 1; y = g.y + 1 } ]
  in
  assert (Editor.cursor (editor ui) = cols + 1);
  check_cursor ui ~x:1 ~y:1;
  let ui = run ui "x" in
  assert (String.equal (text ui) (String.make cols 'a' ^ "bd\nnext"))
;;

let%test_unit "continuation rows preserve UTF-8 glyphs and cell-based cursor placement" =
  let cols = (geometry (create "")).text.width in
  let prefix = String.make cols 'a' in
  let source = prefix ^ "界éz\nnext" in
  let ui = create source in
  assert (String.equal (String.strip (List.nth_exn (document_rows ui) 1)) "界éz");
  let ui = run ui "$" in
  check_cursor ui ~x:3 ~y:1;
  let g = (geometry ui).text in
  let ui =
    Helpers.run ~width ~height ui
      [ Ui_state.Input.Pointer { action = `Left_click; x = g.x + 1; y = g.y + 1 } ]
  in
  assert (Editor.cursor (editor ui) = String.length prefix);
  check_cursor ui ~x:0 ~y:1;
  let ui = run ui "x" in
  assert (String.equal (text ui) (prefix ^ "éz\nnext"))
;;

let%test_unit "prose wraps at word boundaries and overlong words fall back to cell wrapping" =
  let cols = (geometry (create "")).text.width in
  let prefix = String.concat (List.init ((cols - 1) / 5) ~f:(fun _ -> "word ")) in
  let source = prefix ^ "sentence\nnext" in
  let ui = create source in
  let rows = document_rows ui in
  assert (String.equal (String.strip (List.nth_exn rows 0)) (String.strip prefix));
  assert (String.equal (String.strip (List.nth_exn rows 1)) "sentence");
  assert (String.equal (String.strip (List.nth_exn rows 2)) "next");
  let ui = run ui "$" in
  check_cursor ui ~x:7 ~y:1;
  assert (Editor.cursor (editor ui) = String.length prefix + 7);
  let long_word = String.make (2 * cols + 2) 'z' in
  let source = prefix ^ long_word ^ "\nnext" in
  let ui = create source in
  let rows = document_rows ui in
  assert (List.exists rows ~f:(String.equal (String.make cols 'z')));
  let rendered_word =
    String.concat rows |> String.filter ~f:(Char.equal 'z')
  in
  assert (String.equal rendered_word long_word);
  assert (String.equal (text ui) source)
;;

let%test_unit "a wide glyph straddling the wrap edge moves whole to the next row" =
  let cols = (geometry (create "")).text.width in
  let prefix = String.make (cols - 1) 'a' in
  let source = prefix ^ "界z\nnext" in
  let ui = create source in
  let rows = document_rows ui in
  assert (String.equal (List.nth_exn rows 0) (prefix ^ " "));
  assert (String.equal (String.strip (List.nth_exn rows 1)) "界z");
  let ui = run ui "$" in
  check_cursor ui ~x:2 ~y:1;
  let ui = run ui "h" in
  check_cursor ui ~x:0 ~y:1;
  assert (Editor.cursor (editor ui) = String.length prefix);
  assert (String.equal (text ui) source)
;;

let%test_unit "disabled soft wrap keeps logical rows and horizontal scrolling" =
  let cols = (geometry (create ~soft_wrap:false "")).text.width in
  let source = String.make cols 'a' ^ String.make cols 'b' ^ "xyz\nnext" in
  let ui = create ~soft_wrap:false source in
  assert (String.equal (String.strip (List.nth_exn (document_rows ui) 1)) "next");
  let ui = run ui "$" in
  assert ((Ui_state.fitted_scroll ui ~width ~height).left > 0);
  let cursor = (frame ui).cursor |> Option.value_exn in
  assert (cursor.y = (geometry ui).text.y);
  assert (String.equal (text ui) source)
;;
