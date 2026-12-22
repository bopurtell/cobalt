open! Core
open Cobalt_core

type row =
  { line : int
  ; left : int
  ; glyphs : Cell_layout.Glyph.t array
  ; continuation : bool
  ; final : bool
  }

type t =
  | Logical of int
  | Wrapped of row array * (int * row) option

let blank (g : Cell_layout.Glyph.t) =
  match g.kind with
  | Tab -> true
  | Plain -> String.equal g.text " "
  | Escape -> false
;;

let wrap_lines text ~width ~first_line ~last_line =
  let rows = ref [] in
  for line = first_line to last_line do
    let glyphs = Cell_map.glyphs (Text_buffer.line_text text line) in
    let length = Array.length glyphs in
    let emit first stop =
      let left = if first = length then 0 else glyphs.(first).col in
      rows := { line; left; glyphs = Array.sub glyphs ~pos:first ~len:(stop - first)
              ; continuation = first > 0; final = stop = length } :: !rows
    in
    let rec next first =
      let left = glyphs.(first).col in
      let rec scan i boundary =
        if i = length then i
        else
          let g = glyphs.(i) in
          if g.col > left && g.width > 0 && g.col + g.width - left > width
          then Option.value boundary ~default:i
          else
            let boundary =
              if blank g then Some (i + 1)
              else if g.width = 0 && Option.value boundary ~default:0 = i
              then Some (i + 1)
              else boundary in
            scan (i + 1) boundary
      in
      let stop = scan first None in
      emit first stop;
      if stop < length then next stop
    in
    if length = 0 then emit 0 0 else next 0
  done;
  Array.of_list_rev !rows
;;

let wrap text ~width =
  wrap_lines text ~width ~first_line:0 ~last_line:(Text_buffer.line_count text - 1)
;;

let first_row rows line =
  let rec search lo hi =
    if lo = hi then lo
    else
      let mid = lo + (hi - lo) / 2 in
      if rows.(mid).line < line then search (mid + 1) hi else search lo mid
  in
  search 0 (Array.length rows)
;;

let rewrap ~before ~after ~width rows =
  match Text_buffer.recent_changed_range ~before ~after with
  | `Unchanged -> Some rows
  | `Unknown -> None
  | `Changed (start, old_stop, new_stop) ->
    let first_line = Text_buffer.line_of_offset before start in
    let old_last = Text_buffer.line_of_offset before old_stop in
    let new_last = Text_buffer.line_of_offset after new_stop in
    let first = first_row rows first_line in
    let stop = first_row rows (old_last + 1) in
    let prefix = Array.sub rows ~pos:0 ~len:first in
    let changed = wrap_lines after ~width ~first_line ~last_line:new_last in
    let suffix = Array.sub rows ~pos:stop ~len:(Array.length rows - stop) in
    let shift = new_last - old_last in
    let suffix = if shift = 0 then suffix else
      Array.map suffix ~f:(fun row -> { row with line = row.line + shift }) in
    Some (Array.concat [ prefix; changed; suffix ])
;;

(* A small cache shared by frame, input and viewport fitting. Text snapshots are
   immutable; cursor-only transitions retain the same text. *)
let cache = ref []

let create ?end_cursor ~enabled text ~width =
  if not enabled || width <= 0 then Logical (Text_buffer.line_count text)
  else
    let hit, rest = List.partition_tf !cache ~f:(fun (cached, cols, _) ->
      phys_equal cached text && cols = width) in
    let entry = match hit with
      | entry :: _ -> entry
      | [] ->
        let rows = List.find_map rest ~f:(fun (before, cols, rows) ->
          if cols = width then rewrap ~before ~after:text ~width rows else None) in
        text, width, Option.value_or_thunk rows ~default:(fun () -> wrap text ~width) in
    cache := List.take (entry :: rest) 4;
    let _, _, rows = entry in
    let extra = Option.bind end_cursor ~f:(fun (line, col) ->
      let index = first_row rows (line + 1) in
      let previous = rows.(index - 1) in
      Option.some_if (col - previous.left >= width)
        (index, { line; left = col; glyphs = [||]; continuation = true; final = true })) in
    Wrapped (rows, extra)
;;

let count = function
  | Logical n -> n
  | Wrapped (rows, extra) -> Array.length rows + Bool.to_int (Option.is_some extra)
;;

let row t i =
  match t with
  | Logical _ -> None
  | Wrapped (rows, extra) ->
    let at index =
      if index < 0 || index >= Array.length rows then None else Some rows.(index) in
    match extra with
    | Some (index, row) when index = i -> Some row
    | Some (index, _) when i > index -> at (i - 1)
    | Some _ | None -> at i
;;

let line t i =
  match row t i with Some row -> row.line | None -> i
;;

let byte_start t text i =
  let start = Text_buffer.line_start text (line t i) in
  match row t i with
  | Some row when not (Array.is_empty row.glyphs) -> start + row.glyphs.(0).pos
  | Some row when row.continuation -> Text_buffer.line_end text row.line
  | Some _ | None -> start
;;

let byte_stop t text i =
  match row t i with
  | Some row when not row.final -> byte_start t text (i + 1)
  | Some _ | None -> Text_buffer.line_end text (line t i)
;;

let cursor t ~width ~line ~span:(col, cells) =
  match t with
  | Logical _ -> line, (col, cells)
  | Wrapped (rows, extra) ->
    let rec search lo hi =
      if lo = hi then lo - 1
      else
        let mid = lo + (hi - lo) / 2 in
        let row = rows.(mid) in
        if row.line < line || (row.line = line && row.left <= col)
        then search (mid + 1) hi
        else search lo mid
    in
    let i = Int.max 0 (search 0 (Array.length rows)) in
    match extra with
    | Some (index, row) when row.line = line && col >= row.left -> index, (0, 1)
    | _ ->
      let col = Int.clamp_exn (col - rows.(i).left) ~min:0 ~max:(Int.max 0 (width - 1)) in
      let index = match extra with Some (index, _) when i >= index -> i + 1 | _ -> i in
      index, (col, Int.min cells (Int.max 1 (width - col)))
;;

let offset t text ~row:index ~column =
  let line = line t index in
  let start = Text_buffer.line_start text line in
  let layout = Text_buffer.line_layout text ~width:Cell_map.width line in
  match row t index with
  | None ->
    start + Option.value (Cell_layout.Index.pos_of_column layout column)
      ~default:(Cell_layout.Index.length layout)
  | Some row ->
    let col = row.left + column in
    let glyph = Array.find row.glyphs ~f:(fun g -> g.width > 0 && col < g.col + g.width) in
    let pos =
      match glyph with
      | Some g -> g.pos
      | None when row.final -> Cell_layout.Index.length layout
      | None ->
        Array.find (Array.rev row.glyphs) ~f:(fun g -> g.width > 0)
        |> Option.value_map ~default:0 ~f:(fun g -> g.pos)
    in
    start + pos
;;
