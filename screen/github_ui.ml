open! Core

let status state : Style.t =
  match String.lowercase (String.strip state) with
  | "open" | "success" | "successful" | "passed" | "approved" -> Diff_added
  | "failure" | "failed" | "error" | "timed_out" | "action_required"
  | "startup_failure" | "changes_requested" | "closed" -> Error
  | "in_progress" | "pending" | "queued" | "requested" | "waiting" | "expected"
  | "review_required" | "draft" -> Warning
  | "cancelled" | "canceled" | "skipped" | "neutral" | "stale"
  | "dismissed" -> Stale
  | "merged" -> Diff_hunk
  | _ -> Status
;;

let spans parts =
  List.concat_map parts ~f:(fun (style, text) ->
    Span.of_text text ~style ~special:Status_special)
  |> Span.merge
;;

let badge state =
  let style = status state in
  let symbol =
    match style with
    | Diff_added -> "✓"
    | Error -> "×"
    | Warning -> "◌"
    | Stale -> "–"
    | Diff_hunk -> "◆"
    | _ -> "?"
  in
  spans [ style, symbol ^ " " ^ state ]
;;

let row ~width cells =
  let width = Int.max 0 width in
  let cells = Span.take cells ~n:width in
  Span.merge (cells @ [ Span.blank Status (width - Span.total_width cells) ])
;;

let panel ~title ~focused ~width ~height body =
  let policy : Tile_shell.Policy.t =
    { padding = 0; min_content_width = 4; min_content_height = 1; bare_labels = false }
  in
  let layout = Tile_shell.layout policy { x = 0; y = 0; width; height } in
  let rows = Tile_shell.render layout ~focused { title; footer = None; body } in
  match rows with
  | heading :: rest when focused && layout.framed ->
    List.map heading ~f:(fun (span : Span.t) ->
      if Style.equal span.style Title then { span with style = Border_focused } else span)
    |> Span.merge
    |> fun heading -> heading :: rest
  | _ -> rows
;;

let beside ~left_width ~right_width ~height left right =
  let fit_row rows i ~width =
    row ~width (Option.value (List.nth rows i) ~default:[])
  in
  List.init (Int.max 0 height) ~f:(fun i ->
    Span.merge
      (fit_row left i ~width:left_width
       @ [ Span.blank Status 1 ]
       @ fit_row right i ~width:right_width))
;;
