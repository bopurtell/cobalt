open! Core
open Cobalt_core
open Cobalt_app
open Cobalt_input

module Span = Span

module Cursor = struct
  type shape =
    | Block
    | Bar
  [@@deriving sexp_of, equal]

  type t =
    { x : int
    ; y : int
    ; shape : shape
    }
  [@@deriving sexp_of, equal]
end

module Floating_layer = struct
  type t =
    { id : Cobalt_tile.View_id.t
    ; layout : Tile_shell.Layout.t
    ; content : Tile_shell.Content.t
    ; cursor : Cobalt_tile.Cursor.t option
    }
end

type t =
  { width : int
  ; height : int
  ; rows : Span.t list list
  ; cursor : Cursor.t option
  ; smear : (int * int) list
  }
[@@deriving sexp_of]

let floating_layer ?allocation ?floating ui ~width ~height =
    let hotkey_hints = Ui_state.hotkey_hints ui in
    match floating with
    | Some _ -> floating
    | None when Option.is_some allocation -> None
    | None when Option.is_some (Ui_state.palette ui) ->
      Option.bind (Ui_state.palette_layout ui ~width ~height) ~f:(fun layout ->
        Option.map (Ui_state.palette ui) ~f:(fun palette ->
          let content = layout.content in
          { Floating_layer.id = Palette_tile.id
          ; layout
          ; content = Palette_tile.render ~hotkey_hints ?notice:(Ui_state.capture_notice ui)
              palette ~width:content.width ~rows:content.height
          ; cursor = Some (Palette_tile.cursor palette ~width:content.width)
          }))
    | None when Option.is_some (Ui_state.waveform ui) ->
      Option.bind (Ui_state.waveform_layout ui ~width ~height) ~f:(fun layout ->
        Option.map (Ui_state.waveform ui) ~f:(fun wave ->
          { Floating_layer.id = Waveform_tile.id; layout
          ; content = Waveform_tile.render wave ~width:layout.content.width ~rows:layout.content.height
          ; cursor = None }))
    | None when Option.is_some (Ui_state.hover ui) ->
      Option.bind (Ui_state.hover_layout ui ~width ~height) ~f:(fun layout ->
        Option.map (Ui_state.hover ui) ~f:(fun hover ->
          { Floating_layer.id = Hover_tile.id; layout
          ; content = (let content = Hover_tile.render ~hotkey_hints ?notice:(Ui_state.capture_notice ui)
              hover ~width:layout.content.width ~rows:layout.content.height in
              match Ui_state.active_instance_label ui with
              | None -> content
              | Some label -> { content with title = content.title ^ " · " ^ label })
          ; cursor = None }))
    | None when Option.is_some (Ui_state.destinations ui) ->
      Option.bind (Ui_state.destinations_layout ui ~width ~height) ~f:(fun layout ->
        Option.map (Ui_state.destinations ui) ~f:(fun picker ->
          { Floating_layer.id = Destination_picker_tile.id; layout
          ; content = Destination_picker_tile.render ~hotkey_hints ?notice:(Ui_state.capture_notice ui)
              picker ~width:layout.content.width ~rows:layout.content.height
          ; cursor = Some (Destination_picker_tile.cursor picker ~width:layout.content.width) }))
    | None when Option.is_some (Ui_state.instances ui) ->
      Option.bind (Ui_state.instances_layout ui ~width ~height) ~f:(fun layout ->
        Option.map (Ui_state.instances ui) ~f:(fun picker ->
          { Floating_layer.id = Instance_picker_tile.id; layout
          ; content = Instance_picker_tile.render ~hotkey_hints ?notice:(Ui_state.capture_notice ui)
              picker ~width:layout.content.width ~rows:layout.content.height
          ; cursor = Some (Instance_picker_tile.cursor picker ~width:layout.content.width) }))
    | None when Ui_state.terminal_visible ui ->
      Option.map (Ui_state.terminal_layout ui ~width ~height) ~f:(fun layout ->
        let content = layout.content in
        { Floating_layer.id = Terminal_tile.id; layout
         ; content = Terminal_tile.render ~hotkey_hints ~number:(Ui_state.terminal_number ui) (Ui_state.terminal_snapshot ui)
             ?inspection:(Ui_state.terminal_inspection ui)
            ~failure:(Ui_state.terminal_failure ui) ~width:content.width ~rows:content.height
         ; cursor = Terminal_tile.cursor (Ui_state.terminal_snapshot ui)
               ?inspection:(Ui_state.terminal_inspection ui)
              ~width:content.width ~rows:content.height })
    | None when Option.is_some (Ui_state.theme_picker ui) ->
      Option.bind (Ui_state.theme_picker_layout ui ~width ~height) ~f:(fun layout ->
        Option.map (Ui_state.theme_picker ui) ~f:(fun picker ->
          let content = layout.content in
          { Floating_layer.id = Theme_picker_tile.id; layout
          ; content = Theme_picker_tile.render ~hotkey_hints ?notice:(Ui_state.capture_notice ui)
              picker ~width:content.width ~rows:content.height
          ; cursor = Some (Theme_picker_tile.cursor picker ~width:content.width) }))
    | None when Option.is_some (Ui_state.snippet_picker ui) ->
      Option.bind (Ui_state.snippet_picker_layout ui ~width ~height) ~f:(fun layout ->
        Option.map (Ui_state.snippet_picker ui) ~f:(fun picker ->
          let content = layout.content in
          { Floating_layer.id = Snippet_picker_tile.id; layout
          ; content = Snippet_picker_tile.render ~hotkey_hints ?notice:(Ui_state.capture_notice ui)
              picker ~width:content.width ~rows:content.height
          ; cursor = Some (Snippet_picker_tile.cursor picker ~width:content.width) }))
    | None when Option.is_some (Ui_state.content_picker ui) ->
      Option.bind (Ui_state.content_picker_layout ui ~width ~height) ~f:(fun layout ->
        Option.map (Ui_state.content_picker ui) ~f:(fun picker ->
          let content = layout.content in
          { Floating_layer.id = Content_picker_tile.id; layout
           ; content = Content_picker_tile.render ~hotkey_hints ?notice:(Ui_state.capture_notice ui)
              picker ~width:content.width ~rows:content.height
          ; cursor = Some (Content_picker_tile.cursor picker ~width:content.width) }))
    | None when Option.is_some (Ui_state.line_picker ui) ->
      Option.bind (Ui_state.line_picker_layout ui ~width ~height) ~f:(fun layout ->
        Option.map (Ui_state.line_picker ui) ~f:(fun picker ->
          ignore (Line_picker_tile.validate picker (Ui_state.controller ui) : bool);
          let content = layout.content in
          { Floating_layer.id = Line_picker_tile.id
          ; layout
           ; content = Line_picker_tile.render ~hotkey_hints ?notice:(Ui_state.capture_notice ui)
              picker ~width:content.width ~rows:content.height
          ; cursor = Some (Line_picker_tile.cursor picker ~width:content.width)
          }))
     | None when Option.is_some (Ui_state.file_picker ui) ->
       Option.bind (Ui_state.file_picker_layout ui ~width ~height) ~f:(fun layout ->
         Option.map (Ui_state.file_picker ui) ~f:(fun picker ->
           let content = layout.content in
           { Floating_layer.id = File_picker_tile.id
           ; layout
           ; content = File_picker_tile.render ~hotkey_hints ?notice:(Ui_state.capture_notice ui)
               picker ~width:content.width ~rows:content.height
           ; cursor = Some (File_picker_tile.cursor picker ~width:content.width)
           }))
     | None when Option.is_some (Ui_state.help ui) ->
       Option.bind (Ui_state.help_layout ui ~width ~height) ~f:(fun layout ->
         Option.map (Ui_state.help ui) ~f:(fun help ->
           let content = layout.content in
           { Floating_layer.id = Help_tile.id
           ; layout
           ; content = Help_tile.render ~hotkey_hints ?notice:(Ui_state.capture_notice ui)
               help ~width:content.width ~rows:content.height
           ; cursor = None
           }))
     | None when Option.is_some (Ui_state.confirm ui) ->
       Option.bind (Ui_state.confirm_layout ui ~width ~height) ~f:(fun layout ->
         Option.map (Ui_state.confirm ui) ~f:(fun confirm ->
           let content = layout.content in
           { Floating_layer.id = Confirm_tile.id
           ; layout
           ; content = Confirm_tile.render ?notice:(Ui_state.capture_notice ui)
               confirm ~width:content.width ~rows:content.height
           ; cursor = None
           }))
     | None when Option.is_some (Ui_state.prompt ui) ->
       Option.bind (Ui_state.prompt_layout ui ~width ~height) ~f:(fun layout ->
         Option.map (Ui_state.prompt ui) ~f:(fun prompt ->
           let content = layout.content in
           { Floating_layer.id = Prompt_tile.id
           ; layout
           ; content = Prompt_tile.render ~hotkey_hints ?notice:(Ui_state.capture_notice ui)
               prompt ~width:content.width ~rows:content.height
           ; cursor = Some (Prompt_tile.cursor prompt ~width:content.width)
           }))
     | None when Option.is_some (Ui_state.popup ui) ->
       Option.bind (Ui_state.popup_layout ui ~width ~height) ~f:(fun layout ->
         Option.map (Ui_state.popup ui) ~f:(fun popup ->
           let content = layout.content in
           { Floating_layer.id = Popup_tile.id
           ; layout
           ; content =
               Popup_tile.render ~hotkey_hints ?notice:(Ui_state.capture_notice ui)
                 ?pending:(Ui_state.capture_pending ui) popup ~width:content.width
                 ~rows:content.height
           ; cursor = None
           }))
      | None -> None
;;

let overlay_floating rows (layer : Floating_layer.t) ~focused =
  let outer = layer.layout.outer in
  let layer_rows = Array.of_list (Tile_shell.render layer.layout ~focused layer.content) in
  List.mapi rows ~f:(fun y row ->
    if y < outer.y || y >= outer.y + outer.height
    then row
    else Span.overlay row ~x:outer.x ~width:outer.width layer_rows.(y - outer.y))
;;

let rec prepare_document ?highlights ?decorations ?allocation ?reserve_status_row ?floating
    ?(inactive_editor = false) ?split_tabs ui ~width ~height =
  let width = Int.max 0 width
  and height = Int.max 0 height in
  let floating = floating_layer ?allocation ?floating ui ~width ~height in
  let floating_view =
    match floating with
    | Some layer -> Some (layer.id, Some layer.layout)
     | None when Option.is_some allocation ->
          Some ((if Option.is_some (Ui_state.waveform ui) then Waveform_tile.id
             else if Option.is_some (Ui_state.hover ui) then Hover_tile.id
             else if Option.is_some (Ui_state.destinations ui) then Destination_picker_tile.id
             else if Option.is_some (Ui_state.instances ui) then Instance_picker_tile.id
             else if Option.is_some (Ui_state.theme_picker ui) then Theme_picker_tile.id
            else if Option.is_some (Ui_state.snippet_picker ui) then Snippet_picker_tile.id
            else if Option.is_some (Ui_state.content_picker ui) then Content_picker_tile.id
           else if Option.is_some (Ui_state.line_picker ui) then Line_picker_tile.id
          else if Option.is_some (Ui_state.file_picker ui) then File_picker_tile.id
          else if Option.is_some (Ui_state.help ui) then Help_tile.id
          else if Option.is_some (Ui_state.confirm ui) then Confirm_tile.id
          else if Option.is_some (Ui_state.prompt ui) then Prompt_tile.id
          else if Option.is_some (Ui_state.popup ui) then Popup_tile.id else Palette_tile.id), None)
    | None -> None
  in
  let explicit_allocation = Option.is_some allocation in
  let workspace = Ui_state.workspace ui ~width ~height in
  let split_tabs = if explicit_allocation then split_tabs else Ui_state.split_tabs ui workspace in
  let in_editor_split = Option.is_some split_tabs in
  let buffers_in_status = not explicit_allocation && Ui_state.buffers_in_status ui ~width ~height in
  let pane_relative = Option.is_some allocation || Option.is_some workspace.status
    || not (List.is_empty workspace.minors)
    || Option.is_some (Ui_state.tab_rect ~buffers_in_status ui ~allocation:workspace.document.rect) in
  let minor_panes = if Option.is_some allocation then [] else workspace.minors in
  let allocation, default_reservation, status_pane =
    match allocation with
    | None -> workspace.document.rect, workspace.reserve_status_row, workspace.status
    | Some (rect : Geometry.Rect.t) ->
      let x = Int.clamp_exn rect.x ~min:0 ~max:width in
      let y = Int.clamp_exn rect.y ~min:0 ~max:height in
      let right = Int.clamp_exn (rect.x + Int.max 0 rect.width) ~min:x ~max:width in
      let bottom = Int.clamp_exn (rect.y + Int.max 0 rect.height) ~min:y ~max:height in
      { Geometry.Rect.x; y; width = right - x; height = bottom - y }, true, None
  in
  let reserve_status_row = Option.value reserve_status_row ~default:default_reservation in
  let editor = Controller.editor (Ui_state.controller ui) in
  let text = Editor.text editor in
  let decorations =
    (* The caller owns document identity and provider/configuration generations.
       The retained source object independently binds prepared geometry to text.
       Directory surfaces never consume file decorations. *)
    match decorations with
    | None -> None
    | Some (expected_key, prepared) ->
      if Decoration.is_empty prepared
         || not (Decoration.matches prepared expected_key)
         || Cobalt_decoration.Snapshot.Key.revision expected_key <> Editor.revision editor
         || not (Decoration.matches_source prepared text)
         || Option.is_some (Session.input_directory (Ui_state.session ui))
         || (match Editor.mode editor with Visual _ -> true | Normal | Insert -> false)
         || not (List.is_empty (Editor.block_insert_points editor))
      then None
      else Some prepared
  in
  let key, snapshot =
    Option.value highlights ~default:(Controller.highlights (Ui_state.controller ui))
  in
  let highlights =
    if Cobalt_highlight.Snapshot.matches snapshot key
       && Cobalt_highlight.Snapshot.Key.revision key = Editor.revision editor
    then Some snapshot else None
  in
  let cursor_line = Editor.cursor_line editor in
  let geometry = Ui_state.geometry_in ~buffers_in_status ?split_tabs ui ~allocation ~reserve_status_row in
  let scroll = Ui_state.fitted_scroll_in ~buffers_in_status ?split_tabs ui ~allocation ~reserve_status_row in
  let { Geometry.tile
      ; border
      ; padding
      ; gutter
      ; gutter_digits
      ; text = viewport
      ; status = _
      ; offset = _
      ; areas
      }
    =
    geometry
  in
  let fields = Status.fields ui in
  let title = if in_editor_split then None else List.find_map areas ~f:(fun area ->
    match area.Geometry.Area.layout with
    | Border_title -> Some (Status.render area fields)
    | Status_row -> None) in
  (* A border can still be present when the filename cannot fit in its title. *)
  let title_has_path = Option.exists title ~f:(List.exists ~f:(fun span ->
    not (Style.equal span.Span.style Border))) in
  let buffers = Ui_state.tab_items ui in
  let tab_rect =
    if inactive_editor then None
    else if in_editor_split then Ui_state.workspace_tab_rect ui workspace
    else Ui_state.tab_rect ~buffers_in_status ui ~allocation in
  let tab_row = Option.map tab_rect ~f:(fun rect ->
    rect, File_tabs.render_items buffers ~width:rect.width) in
  let directory = Session.input_directory (Ui_state.session ui) in
  let directory_label (d : Cobalt_app.Directory_buffer.t) ~width ~show_path =
    let pending = if not (Cobalt_app.Directory_buffer.is_dirty d) then "" else
      match Cobalt_app.Directory_buffer.plan d with
      | Ok operations -> sprintf "* %d pending | " (List.length operations)
      | Error _ -> "* invalid plan | " in
    let counts = sprintf "%s%d marked" pending (Set.length d.marks) in
    let label = if explicit_allocation then counts else "Directory: " ^ counts in
    let hint text = Span.of_text text ~style:Hint ~special:Hint in
    let spans =
      if not show_path then Span.take (hint label) ~n:width
      else
        let path = hint (Directory_identity.encode_name d.path) in
        let prefix = hint (label ^ " | ") in
        let prefix = if width - Span.total_width prefix >= 4 then prefix
          else hint (counts ^ " | ") in
        let prefix = if width - Span.total_width prefix >= 4 then prefix else [] in
        prefix @ Span.keep_right path ~n:(width - Span.total_width prefix) ~marker_style:Hint
    in
    spans @ [ Span.blank Hint (width - Span.total_width spans) ]
  in
  let header = Option.map (Ui_state.directory_rect ~buffers_in_status ui ~allocation) ~f:(fun rect ->
    rect, directory_label (Option.value_exn directory) ~width:rect.width ~show_path:(not title_has_path)) in
  (* A directory's path belongs in the title or its fallback header, not also in
     the compact status row or separate Status tile. File status is unchanged. *)
  let status_fields =
    if inactive_editor then []
    else if in_editor_split || (Option.is_some directory && (title_has_path || Option.is_some header))
    then List.filter fields ~f:(fun field ->
      not (Status_field.Id.equal field.Status_field.id Filename))
    else fields
  in
  (* Status and minor views share the tile shell; adapters fill its content area. *)
  let status_tile = Option.map status_pane ~f:(fun pane ->
    let layout = Tile_shell.layout Tile_shell.Policy.status pane.Workspace.Pane.rect in
    let body = Status_tile.body ~rect:layout.content status_fields
      (if buffers_in_status then buffers else []) in
    layout.outer,
    Array.of_list (Tile_shell.render layout ~focused:false { title = "Status"; footer = None; body }))
  in
  (* Each minor pane's content comes from its adapter; only the focused view shows the
     host's capture notice and pending prefix. *)
  let focused_view = Ui_state.focused_view ?floating:floating_view ui ~width ~height in
  let editor_focused = not inactive_editor && Cobalt_tile.View_id.equal focused_view Ui_state.document_id in
  let editor_header = Option.map split_tabs ~f:(fun tabs ->
    let rect = { allocation with y = allocation.y + Bool.to_int tabs; height = 1 } in
    let label = Option.value_map (Session.active_id (Ui_state.session ui))
      ~default:"[unnamed]" ~f:(fun id ->
        Option.value (List.Assoc.find (Session.buffer_labels (Ui_state.session ui)) id ~equal:Cobalt_app.Buffer_id.equal)
          ~default:"[unnamed]") in
    let suffix = if Controller.is_missing (Ui_state.controller ui) then " [missing]"
      else if Editor.is_dirty editor then " [+]" else "" in
    let style : Style.t = if editor_focused then Title else Hint in
    let marker = if editor_focused then "> " else "  " in
    let spans = Span.create style marker ~width:2 ::
      Span.keep_right (Span.of_text (label ^ suffix) ~style ~special:Title_special)
        ~n:(rect.width - 3) ~marker_style:Title_special in
    let remaining = rect.width - Span.total_width spans in
    rect, spans @ [ Span.blank style 1; Span.blank Status (remaining - 1) ]) in
  let hotkey_hints = Ui_state.hotkey_hints ui in
  let view_tile id (layout : Tile_shell.Layout.t) =
    let width = layout.content.width and rows = layout.content.height in
    let focused = Cobalt_tile.View_id.equal focused_view id in
    let notice, pending =
      if focused then Ui_state.capture_notice ui, Ui_state.capture_pending ui else None, None in
    let content : Tile_shell.Content.t =
      match
        View_registry.render (Ui_state.views ui) id (Ui_state.controller ui)
          ~hotkey_hints ~focused ~notice ~pending ~width ~rows
      with
      | Some content -> content
      | None -> { title = Cobalt_tile.View_id.to_string id; footer = None; body = [] }
    in
    layout.outer, Array.of_list (Tile_shell.render layout ~focused content) in
  (* The active view tab covers the document's tile; the split view is a minor pane. *)
  let tab_view = if explicit_allocation then None else
    Option.bind (Ui_state.active_tab_view ui) ~f:(fun id ->
      Option.map (Ui_state.minor_layout ui ~width ~height id) ~f:(view_tile id)) in
  let minor_tiles = Option.to_list tab_view @ List.filter_map minor_panes ~f:(fun (pane : Workspace.Pane.t) ->
    match pane.id with
    | Document | Status -> None
    | Minor id when Cobalt_tile.View_id.equal id Ui_state.directory_id -> None
    | Minor id -> Some (view_tile id (Option.value_exn (Ui_state.minor_layout ui ~width ~height id)))) in
  let second_editor =
    if explicit_allocation then None else
     Option.map workspace.second_editor ~f:(fun rect ->
      let width = rect.width and height = rect.height in
      let local = { rect with x = 0; y = 0 } in
      let render = prepare_document ~inactive_editor:true ?split_tabs ~allocation:local
         ~reserve_status_row (Ui_state.other_editor_surface ui) ~width ~height in
      let frame = render (Animation.create ~enabled:false) in
      rect, Array.of_list frame.rows) in
  let search =
    match Keymap.search_preview (Controller.keymap (Ui_state.controller ui)) with
    | Some query when not (String.is_empty query) -> Some (query, false, Editor.Search_case.(match Editor.search_case editor with Sensitive -> true | Insensitive -> false | Smart -> String.exists query ~f:(fun c -> Char.(c >= 'A' && c <= 'Z'))), None)
    | Some _ | None -> Editor.search_state editor
  in
  let visual_layout = Ui_state.visual_layout ui ~width:viewport.width in
  let visual_count = Visual_layout.count visual_layout in
  let matches =
    match search with
    | None -> []
    | Some (query, _, _, _) when String.is_empty query -> []
    | Some (query, whole_word, case_sensitive, current) ->
       if viewport.height <= 0 || viewport.width <= 0 || scroll.top >= visual_count
      then []
      else
       let first = Visual_layout.byte_start visual_layout text scroll.top in
       let last_row = Int.min (visual_count - 1) (scroll.top + viewport.height - 1) in
       let stop = Visual_layout.byte_stop visual_layout text last_row in
      (* A multiline literal can begin above the viewport and still overlap it.
         Look back only far enough for such a match, aligned to UTF-8. *)
      let rec align at =
        if Text_buffer.is_boundary text at then at else align (at + 1)
      in
      let start = align (Int.max 0 (first - String.length query + 1)) in
      let rec loop at acc =
        if at >= stop then List.rev acc
        else
          let acc =
            if at + String.length query > first
               && Search_match.matches text ~query ~whole_word ~case_sensitive ~at
            then (at, String.length query, current) :: acc else acc
          in
          loop (Option.value_exn (Text_buffer.next_boundary text at)) acc
      in
      loop start []
  in
  let matches = Array.of_list matches in
  let search_highlighter first =
    (* Rows need not be constructed in screen order. Start each line with a
       binary lookup, then advance monotonically as its glyphs are visited. *)
    let rec lower_bound lo hi =
      if lo = hi then lo
      else
        let mid = lo + (hi - lo) / 2 in
        let start, len, _ = matches.(mid) in
        if start + len <= first then lower_bound (mid + 1) hi
        else lower_bound lo mid
    in
    let index = ref (lower_bound 0 (Array.length matches)) in
    fun offset ->
      while !index < Array.length matches
            && (let start, len, _ = matches.(!index) in start + len <= offset) do
        incr index
      done;
      if !index = Array.length matches then None
      else
        let start, _, current = matches.(!index) in
        if start > offset then None
        else Some (if Option.value_map current ~default:false ~f:(Int.equal start)
                   then `Current else `Match)
  in
  let selection = Editor.selection editor in
  let snippet_ranges = Ui_state.snippet_ranges ui in
  let snippet_highlight offset =
    List.exists snippet_ranges ~f:(fun range ->
      offset >= range.start
      && (offset < range.stop || (range.start = range.stop && offset = range.start))) in
  let block = Editor.block editor in
  (* A block insert's points, all drawn as styled cells: the first, the cursor's own,
     in its own style, so that the theme can color it, which it cannot do for the
     terminal cursor (hidden meanwhile). They are never animated. *)
  let insert_points =
    List.mapi (Editor.block_insert_points editor) ~f:(fun i (line, col) ->
      line, (col, if i = 0 then `Insert_cursor else `Insert_point))
  in
  (* Blank cells up to and including a point past the line's end, so it can be drawn:
     before anything is typed, [A] can aim past a short line's end. *)
  let extend_to_point glyphs ~left ~line_length ~total point =
    match point with
    | Some col when col >= total ->
      let blank ~kind col width =
        { Cell_map.Glyph.pos = line_length; col; width; text = String.make width ' '; kind }
      in
      Array.concat
        [ glyphs
         ; (let first = Int.max total left in
             let stop = Int.min col (left + viewport.width) in
            if stop > first then [| blank ~kind:Tab first (stop - first) |] else [||])
         ; (if col >= left && col < left + viewport.width
            then [| blank ~kind:Plain col 1 |] else [||])
        ]
    | Some _ | None -> glyphs
  in
  (* A block edge inside a TAB highlights only the TAB's cells within the block, so
     the TAB is drawn as separate runs of spaces at the edges. *)
  let split_tab_glyphs glyphs ~edges =
    Array.concat_map glyphs ~f:(fun (glyph : Cell_map.Glyph.t) ->
      match glyph.kind with
      | Plain | Escape -> [| glyph |]
      | Tab ->
        let stop = glyph.col + glyph.width in
        let cuts =
          List.filter edges ~f:(fun edge -> edge > glyph.col && edge < stop)
          |> List.dedup_and_sort ~compare:Int.compare
        in
        let bounds = (glyph.col :: cuts) @ [ stop ] in
        List.zip_exn (List.drop_last_exn bounds) (List.tl_exn bounds)
        |> List.map ~f:(fun (col, stop) ->
          { glyph with col; width = stop - col; text = String.make (stop - col) ' ' })
        |> Array.of_list)
  in
  let area_on_row layout y =
    List.find areas ~f:(fun { rect; layout = l; _ } ->
      Geometry.Area.equal_layout l layout && y >= rect.y && y < rect.y + rect.height)
  in
  let rule n = String.concat (List.init n ~f:(fun _ -> "─")) in
  let tile_row y =
    let inner = padding + gutter.width + viewport.width in
    if border && y = tile.y
    then (
      let top =
        match title with
        | Some spans -> spans
        | None -> [ Span.create Border (rule inner) ~width:inner ]
      in
      [ Span.create Border "╭" ~width:1 ] @ top @ [ Span.create Border "╮" ~width:1 ])
    else if border && y = tile.y + tile.height - 1
    then [ Span.create Border ("╰" ^ rule inner ^ "╯") ~width:(inner + 2) ]
    else (
      let visual_row = scroll.top + (y - viewport.y) in
      let wrapped = Visual_layout.row visual_layout visual_row in
      let line = Visual_layout.line visual_layout visual_row in
      let left = Option.value_map wrapped ~default:scroll.left ~f:(fun row -> row.left) in
      let final = Option.value_map wrapped ~default:true ~f:(fun row -> row.final) in
      let on_cursor_line = line = cursor_line in
      let exists = visual_row < visual_count in
      (* Styled as text, so the cursor line's highlight runs across it. *)
      let padding_spans =
        if padding = 0
        then []
        else
          [ Span.blank (Style.document ~current_line:(exists && on_cursor_line) ()) padding ]
      in
      let gutter_spans =
        if gutter.width = 0
        then []
        else if not exists
        then [ Span.blank Gutter gutter.width ]
        else if Option.exists wrapped ~f:(fun row -> row.continuation)
        then [ Span.blank (if on_cursor_line then Gutter_cursor_line else Gutter) gutter.width ]
        else
          [ Span.create
               (if on_cursor_line then Gutter_cursor_line else Gutter)
               (match directory with
                | Some d ->
                   let label = Option.value_map (Cobalt_app.Directory_buffer.row_at d line) ~default:"" ~f:(fun e ->
                      (if Option.exists (Cobalt_app.Directory_buffer.backing_entry d e) ~f:(fun entry -> Set.mem d.marks entry.id) then "*" else " ") ^
                     (match e.kind with File -> "f" | Directory -> "d" | Symlink -> "@" | Unsupported -> "!")) in
                  String.prefix (String.make (Int.max 0 (gutter.width - String.length label - 1)) ' ' ^ label ^ " ") gutter.width
                | None -> Line_numbers.label
                  (if Ui_state.bare ui then (Ui_state.bare_prefs ui).line_numbers
                   else (Ui_state.prefs ui).line_numbers)
                  ~digits:gutter_digits
                  ~line
                  ~cursor_line)
              ~width:gutter.width
          ]
      in
      let text_spans =
         if Option.exists directory ~f:(fun d -> List.is_empty d.entries && not (Cobalt_app.Directory_buffer.is_dirty d)) && line = 0
            && Mode.equal (Editor.mode editor) Normal then
          let hint = String.prefix "(empty directory)" viewport.width in
          [ Span.create Hint (hint ^ String.make (viewport.width - String.length hint) ' ') ~width:viewport.width ]
        else if not exists
        then [ Span.blank (Style.document ()) viewport.width ]
        else (
          let text_style, special_style =
            Style.document ~current_line:on_cursor_line (),
            Style.document ~current_line:on_cursor_line ~special:true ()
          in
          let line_start = Text_buffer.line_start text line in
           let row_start = Visual_layout.byte_start visual_layout text visual_row in
           let search_highlight = search_highlighter row_start in
          let layout = Text_buffer.line_layout text ~width:Cell_map.width line in
          let line_length = Cell_layout.Index.length layout in
          (* Reveal all presentation roles on the active source line. *)
          let decoration = if on_cursor_line then None else decorations in
          let syntax =
            Option.map highlights ~f:(fun snapshot ->
               let lookup = Cobalt_highlight.Snapshot.lookup_from snapshot row_start in
              fun (glyph : Cell_map.Glyph.t) ->
                if glyph.pos >= line_length then Style.Syntax.Plain
                else lookup (line_start + glyph.pos))
          in
          let syntax =
            match decoration with
            | None -> syntax
            | Some prepared ->
              let lookup = Decoration.role_lookup_from prepared ~line_start in
              Some (fun (glyph : Cell_map.Glyph.t) ->
                if glyph.pos >= line_length then Style.Syntax.Plain
                else match lookup glyph with
                  | Some ((Accent | Literal | Muted) as role) ->
                    Decoration.syntax_of_role role
                  | Some _ | None -> Option.value_map syntax ~default:Style.Syntax.Plain
                      ~f:(fun lookup -> lookup glyph))
          in
          (* Rich semantics are independent of syntax: emphasis changes fonts,
             and code can add a surface without erasing token categories. Only
             actual source cells receive them, never synthetic insertion padding. *)
          let decoration_style =
            Option.map decoration ~f:(fun prepared ->
              let lookup = Decoration.role_lookup_from prepared ~line_start in
              fun (glyph : Cell_map.Glyph.t) ->
                if glyph.pos >= line_length then None
                else match lookup glyph with
                  | Some (Accent | Literal | Muted) | None -> None
                  | Some _ as role -> role)
          in
           let glyphs =
             match wrapped with
             | Some row -> row.glyphs
             | None -> Cell_layout.Index.window layout ~left ~cols:viewport.width
           in
          let glyphs =
            match decoration with
            | None -> glyphs
            | Some prepared -> Decoration.apply prepared ~line_start glyphs
          in
          let block_columns =
            match block with
            | Some block when line >= block.first_line && line <= block.last_line ->
              (* An open right edge covers every real glyph, without measuring
                 offscreen EOL. Synthetic insert padding is excluded below. *)
              Some (block.left, Option.value block.right ~default:Int.max_value)
            | Some _ | None -> None
          in
          let point = List.Assoc.find insert_points line ~equal:Int.equal in
          let glyphs =
             match point with
             | _ when not final -> glyphs
             | None ->
              if snippet_highlight (line_start + line_length)
               then extend_to_point glyphs ~left ~line_length
                  ~total:(Cell_layout.Index.total_width layout)
                  (Some (Cell_layout.Index.total_width layout))
              else glyphs
            | Some (col, _) when Option.is_none (Cell_layout.Index.pos_of_column layout col) ->
               extend_to_point glyphs ~left ~line_length
                ~total:(Cell_layout.Index.total_width layout) (Some col)
            | Some _ -> glyphs
          in
          (* A point inside a TAB marks only its own cell. *)
          let edges =
            (match block_columns with
             | Some (left, stop) -> [ left; stop ]
             | None -> [])
            @ match point with
            | Some (col, _) -> [ col; col + 1 ]
            | None -> []
          in
           let glyphs = if List.is_empty edges then glyphs else split_tab_glyphs glyphs ~edges in
           Span.of_glyphs
              ?syntax
              ?decoration:decoration_style
             glyphs
             ~left
            ~cols:viewport.width
             ~text:text_style
             ~special:special_style
              ~highlight:(fun glyph ->
                let offset = line_start + glyph.pos in
                match point with
                | Some (col, style)
                  when glyph.width > 0 && glyph.col <= col && col < glyph.col + glyph.width ->
                  Some style
                | Some _ | None when snippet_highlight offset ->
                  Some `Selection
                | Some _ | None when glyph.pos >= line_length -> None
                | Some _ | None ->
                match selection with
                | Some { kind = `Blockwise; _ } ->
                  (match block_columns with
                   | Some (left, stop)
                     when glyph.width > 0 && glyph.col < stop && glyph.col + glyph.width > left ->
                     Some `Selection
                   | Some _ | None -> search_highlight offset)
                | Some { Editor.Selection.anchor; active; kind = `Linewise } when line >= Int.min (Text_buffer.line_of_offset text anchor) (Text_buffer.line_of_offset text active) && line <= Int.max (Text_buffer.line_of_offset text anchor) (Text_buffer.line_of_offset text active) -> Some `Selection
                | Some { Editor.Selection.anchor; active; kind = `Characterwise } when offset >= Int.min anchor active && offset <= Int.max anchor active -> Some `Selection
                | _ -> search_highlight offset))
      in
      let side = if border then [ Span.create Border "│" ~width:1 ] else [] in
      side @ padding_spans @ gutter_spans @ text_spans @ side)
  in
  let empty_workspace =
    not explicit_allocation && workspace.document.rect.width = 0
    && Option.is_none workspace.second_editor && Option.is_none workspace.status
    && List.is_empty workspace.minors in
  let rows =
    List.init height ~f:(fun y ->
      let document =
        if empty_workspace && y < 2 && width > 0 then (
           let message = if y = 0 then "No tile shown - Space c c opens the command palette"
             else (Option.first_some (Ui_state.capture_notice ui)
                 (Option.map (Ui_state.message ui) ~f:(fun message -> message.text))
               |> Option.value ~default:"") in
          let spans = Span.take (Span.of_text message ~style:Hint ~special:Hint) ~n:width in
          let used = Span.total_width spans in
          [ { Geometry.Rect.x = 0; y; width = used; height = 1 }, spans ])
        else if allocation.width = 0 || allocation.height = 0 then
          (match tab_row with
           | Some (rect, spans) when y = rect.y -> [ rect, spans ]
           | _ -> [])
        else match Option.first_some editor_header header with
        | Some (rect, spans) when y = rect.y -> [ rect, spans ]
        | _ -> match tab_row, area_on_row Status_row y with
        | Some (rect, spans), _ when y = rect.y -> [ rect, spans ]
        | _, Some area ->
          let fields =
            if Ui_state.zen ui then
              List.filter status_fields ~f:(fun (field : Status_field.t) ->
                not (Status_field.Id.equal field.id Mode
                     || Status_field.Id.equal field.id Filename))
            else status_fields
          in
          let spans =
            match directory with
            | Some d when Ui_state.bare ui && List.is_empty fields ->
              (* Keep the bare listing at the top and leave feedback alone. *)
              directory_label d ~width:area.rect.width ~show_path:true
            | _ -> Status.render area fields
          in
          let spans = if Ui_state.bare ui then List.map spans ~f:(fun span ->
            if Style.equal span.Span.style Status
            then { span with style = Style.document () } else span) else spans in
          [ area.rect, spans ]
        | _, None when Option.exists tab_view ~f:(fun ((rect : Geometry.Rect.t), _) ->
            y >= rect.y && y < rect.y + rect.height) -> []
        | _, None when y >= tile.y && y < tile.y + tile.height -> [ tile, tile_row y ]
        | _, None -> []
      in
      let status = match status_tile with
        | Some (rect, rows) when y >= rect.y && y < rect.y + rect.height -> [ rect, rows.(y - rect.y) ]
        | Some _ | None -> []
      in
      let minors = List.filter_map minor_tiles ~f:(fun (rect, rows) ->
        if y >= rect.y && y < rect.y + rect.height then Some (rect, rows.(y - rect.y))
        else None) in
      let other = match second_editor with
        | Some (rect, rows) when y >= rect.y && y < rect.y + rect.height
             && not (Option.exists tab_rect ~f:(fun tabs -> tabs.y = y)) -> [ rect, rows.(y - rect.y) ]
        | Some _ | None -> [] in
      let segments = List.sort (document @ status @ minors @ other) ~compare:(fun (a, _) (b, _) -> Int.compare a.x b.x) in
      let spans, right = List.fold segments ~init:([], 0) ~f:(fun (spans, right) (rect, content) ->
        spans @ [ Span.blank Backdrop (rect.x - right) ] @ content, rect.x + rect.width)
      in
      Span.merge (spans @ [ Span.blank Backdrop (width - right) ]))
  in
  let rows =
    match floating with
    | None -> rows
    | Some layer ->
      overlay_floating rows layer ~focused:(Cobalt_tile.View_id.equal focused_view layer.id)
  in
  let document_cursor =
    not inactive_editor && Option.exists (Ui_state.cursor_owner ?floating:floating_view ui ~width ~height)
      ~f:(Cobalt_tile.View_id.equal Ui_state.document_id) in
  let covered_by_float (x, y) =
    Option.exists floating ~f:(fun layer ->
      let rect = layer.layout.outer in
      x >= rect.x && x < rect.x + rect.width
      && y >= rect.y && y < rect.y + rect.height)
  in
  let cursor =
    if inactive_editor then None
    else if not document_cursor
    then
      (* A focused minor view's cursor, the one other terminal-cursor owner. *)
      let position =
        match floating with
        | Some layer when Option.exists
            (Ui_state.cursor_owner ?floating:floating_view ui ~width ~height)
            ~f:(Cobalt_tile.View_id.equal layer.id) ->
          Option.bind layer.cursor ~f:(fun intent ->
            let content = layer.layout.content in
            let x = content.x + intent.column and y = content.y + intent.row in
            Option.some_if
              (intent.column >= 0 && intent.column < content.width
               && intent.row >= 0 && intent.row < content.height
               && x >= 0 && x < width && y >= 0 && y < height)
              (x, y, intent.shape))
        | Some _ | None -> Ui_state.minor_cursor ?floating:floating_view ui ~width ~height
      in
      Option.map position ~f:(fun (x, y, shape) ->
        { Cursor.x
        ; y
        ; shape =
            (match (shape : Cobalt_tile.Cursor.Shape.t) with
             | Block -> Block
             | Bar -> Bar)
        })
    else if not (List.is_empty insert_points)
    then None
    else
       Option.map (Ui_state.cursor_position_in ~buffers_in_status ?split_tabs ui ~allocation ~reserve_status_row) ~f:(fun (x, y) ->
        { Cursor.x = x
        ; y
        ; shape =
            (match Editor.mode editor with
             | Normal | Visual _ -> Block
             | Insert -> Bar)
        })
  in
  let cursor =
    Option.filter cursor ~f:(fun cursor ->
      cursor.x >= 0 && cursor.x < width && cursor.y >= 0 && cursor.y < height
      && (not document_cursor || not (covered_by_float (cursor.x, cursor.y))))
  in
  (* Completion is an opaque document overlay, never a host view: it cannot take
     keyboard focus or the terminal cursor, and is clipped to the text pane. *)
  let rows =
    match cursor, floating with
    | Some anchor, None when document_cursor ->
      let rows = match Ui_state.completion_ghost ui with
        | None -> rows
        | Some ghost ->
          let spans = Span.of_text ghost.text ~style:Hint ~special:Hint in
          let cols = Int.min (Span.total_width spans)
              (viewport.x + viewport.width - anchor.x) in
          List.mapi rows ~f:(fun y row -> if y = anchor.y && cols > 0 then
            Span.overlay row ~x:anchor.x ~width:cols (Span.take spans ~n:cols) else row) in
      let candidates = Ui_state.completion_candidates ui in
      let prefix = Ui_state.completion_prefix ui in
      let selected = Ui_state.completion_selected ui in
      let info = Ui_state.completion_info ui in
      (* Bound bytes before decoding server metadata, then let Span escape control
         characters and clip by terminal cells (including wide Unicode). *)
      let bounded s =
        let rec boundary n =
          if n > 0 && n < String.length s && Char.to_int s.[n] land 0xc0 = 0x80
          then boundary (n - 1) else n in
        String.prefix s (boundary (Int.min 256 (String.length s))) in
      let documentation = Option.bind info ~f:(fun info -> info.documentation)
        |> Option.value_map ~default:[] ~f:(fun text ->
          List.take (String.split (bounded text) ~on:'\n') 3) in
      let index = Option.value (List.findi candidates ~f:(fun _ c ->
        Option.exists selected ~f:(fun s -> Cobalt_completion.Model.Candidate.equal s c))
        |> Option.map ~f:fst) ~default:0 in
      let below = viewport.y + viewport.height - anchor.y - 1 in
      let above = anchor.y - viewport.y in
      let down = Option.is_some (Ui_state.signature_help ui)
        || below >= Int.min 8 (List.length candidates) || below >= above in
      let available = if down then below else above in
      let doc_count = Int.min (List.length documentation) (Int.max 0 (available - 1)) in
      let count = Int.min 8 (Int.min (List.length candidates) (available - doc_count)) in
      if count <= 0 then (
        match Ui_state.snippet_choices ui with
        | None | Some [] -> rows
        | Some choices when List.is_empty candidates ->
          (* Bound alternatives before allocating/decoding spans, as for the
             completion menu. A valid choice list can contain thousands of empty
             options even though its retained text fits the snippet budget. *)
          let hint = " Ctrl-e/y: " ^ String.concat ~sep:" | "
              (List.map (List.take choices 8) ~f:bounded) in
          let content = Span.of_text hint ~style:Hint ~special:Hint in
          let cols = Int.min viewport.width (Span.total_width content + 1) in
          let y = if below > 0 then anchor.y + 1 else anchor.y - 1 in
          if cols <= 1 || y < viewport.y || y >= viewport.y + viewport.height then rows else
          let x = Int.max viewport.x (Int.min anchor.x (viewport.x + viewport.width - cols)) in
          let content = Span.take content ~n:(cols - 1) in
          List.mapi rows ~f:(fun line row -> if line <> y then row else
            Span.overlay row ~x ~width:cols
              (content @ [ Span.blank Hint (cols - Span.total_width content) ]))
        | Some _ -> rows)
      else
      let first = Int.max 0 (index - count + 1) in
      let visible = List.take (List.drop candidates first) count in
       let labels = List.map visible ~f:(fun c ->
         let chosen = Option.exists selected ~f:(Cobalt_completion.Model.Candidate.equal c) in
         let label = bounded c.label in
         let glyphs = Cell_map.glyphs label in
         let matches = not (String.is_empty prefix) && String.is_prefix label ~prefix
           && Array.for_all glyphs ~f:(fun g ->
             g.pos >= String.length prefix || Cell_map.Kind.equal g.kind Plain) in
         (* Keep zero-width marks in the base cell's style, even when the typed
            byte prefix ends between that base and its combining marks. Decode
            the whole label so TAB columns and escaped metadata stay intact. *)
         let preceding = ref None in
         Array.to_list glyphs |> List.filter_map ~f:(fun g ->
           let style = Style.completion ~selected:chosen
               (if matches && g.pos < String.length prefix then Match else Label) in
           if g.width = 0 then
             Option.map !preceding ~f:(fun style -> Span.create style g.text ~width:0)
           else (
             preceding := if Cell_map.Kind.equal g.kind Plain then Some style else None;
             Some (Span.create style g.text ~width:g.width))) |> Span.merge) in
      let label_width = List.fold labels ~init:0 ~f:(fun n label ->
        Int.max n (Span.total_width label)) in
      let menu = List.map2_exn visible labels ~f:(fun c label ->
        let chosen = Option.exists selected ~f:(Cobalt_completion.Model.Candidate.equal c) in
         let style part = Style.completion ~selected:chosen part in
        let provider = match c.source with
          | Buffer -> "buffer"
          | Snippet -> "snippet"
          | Lsp _ -> "LSP" in
        let detail = if chosen then Option.first_some
            (Option.bind info ~f:(fun info -> info.detail)) c.detail else c.detail in
         [ Span.create (style (if chosen then Match else Padding))
             (if chosen then ">" else " ") ~width:1
         ; Span.blank (style Padding) 1 ]
         @ label
         @ [ Span.blank (style Padding) (label_width - Span.total_width label + 2) ]
         @ Span.of_text ("[" ^ provider ^ "]") ~style:(style Source) ~special:(style Source)
         @ Option.value_map detail ~default:[] ~f:(fun d ->
             [ Span.blank (style Padding) 2 ]
             @ Span.of_text (bounded d) ~style:(style Detail) ~special:(style Detail))
         |> fun spans -> spans, style Padding) in
       let menu = menu @ List.map (List.take documentation doc_count) ~f:(fun text ->
         [ Span.blank (Style.completion Padding) 2 ]
         @ Span.of_text text ~style:(Style.completion Documentation)
             ~special:(Style.completion Documentation), Style.completion Padding) in
       let cols = Int.min 60 (Int.min viewport.width
         (Int.max 16 (1 + List.fold menu ~init:0 ~f:(fun n (row, _) -> Int.max n (Span.total_width row))))) in
      let x = Int.max viewport.x (Int.min anchor.x (viewport.x + viewport.width - cols)) in
      let y = if down then anchor.y + 1 else anchor.y - List.length menu in
      List.mapi rows ~f:(fun line row ->
        match List.nth menu (line - y) with
        | None -> row
         | Some (content, style) ->
           let content = Span.take content ~n:(Int.max 0 (cols - 1)) in
          Span.overlay row ~x ~width:cols
            (content @ [ Span.blank style (cols - Span.total_width content) ]))
    | _ -> rows
  in
   let rows = match cursor, floating, Ui_state.signature_help ui with
     | Some anchor, None, Some help when document_cursor ->
       let content = Signature_overlay.rows help in
       let above = anchor.y - viewport.y in
       let below = viewport.y + viewport.height - anchor.y - 1 in
       (* Completion owns the lower side while signatures own the upper side.
          At the top edge, completion has priority; neither overlay covers the cursor. *)
       let down = above = 0 && List.is_empty (Ui_state.completion_candidates ui) in
       let available = if down then below else above in
       let content = List.take content available in
       let cols = Int.min viewport.width (Int.min 78
         (1 + List.fold content ~init:0 ~f:(fun n row -> Int.max n (Span.total_width row)))) in
       let x = Int.max viewport.x (Int.min anchor.x (viewport.x + viewport.width - cols)) in
       let y = if down then anchor.y + 1 else anchor.y - List.length content in
       List.mapi rows ~f:(fun line row -> match List.nth content (line - y) with
         | None -> row
         | Some spans ->
           let spans = Span.take spans ~n:(Int.max 0 (cols - 1)) in
           Span.overlay row ~x ~width:cols
             (spans @ [Span.blank Status (cols - Span.total_width spans)]))
     | _ -> rows in
   fun animation ->
    let smear =
      (if Ui_state.bare ui || not document_cursor then [] else Animation.cells animation ~width ~height)
      |> List.filter ~f:(fun (x, y) ->
        not (covered_by_float (x, y))
        && (not pane_relative
            || (x >= viewport.x && x < viewport.x + viewport.width
                && y >= viewport.y && y < viewport.y + viewport.height))) in
    let cursor = if not (Ui_state.bare ui) && document_cursor && Animation.active animation then None else cursor in
    { width; height; rows; cursor; smear }
;;

let prepare ?highlights ?decorations ?allocation ?reserve_status_row ?floating ?stage_spinner
    ui ~width ~height =
  let ui = match stage_spinner with
    | None -> ui
    | Some frame ->
      Ui_state.map_view ui Silver_stage_tile.key ~f:(fun stage ->
        Silver_stage_tile.with_spinner stage frame)
  in
  if Ui_state.has_document ui then
    match allocation, Ui_state.side_layout ui ~width ~height with
    | None, Some layout ->
      let floating = floating_layer ?floating ui ~width ~height in
      let file_overlay = prepare_document ?highlights ?decorations ?floating (Ui_state.surface ui ~directory:false) ~width ~height in
      let file = file_overlay (Animation.create ~enabled:false) in
      (* File decorations are intentionally not forwarded to the directory. *)
      let dir = prepare_document (Ui_state.surface ui ~directory:true)
        ~allocation:{ Geometry.Rect.x = 0; y = 0; width = layout.content.width; height = layout.content.height }
        ~reserve_status_row:false ~width:layout.content.width ~height:layout.content.height
        (Animation.create ~enabled:false) in
      let focused = Cobalt_tile.View_id.equal (Ui_state.focused_view ui ~width ~height) Ui_state.directory_id in
      let side = Tile_shell.render layout ~focused { title = "Directory"; footer = None; body = dir.rows } in
      (* The side pane is disjoint from the base document/status/band. Its omitted
         area is backdrop, so cutting that leading run must not introduce the
         clipping marker used by text labels ([Span.keep_right]). *)
      let rec drop_backdrop spans n = match spans with
        | [] -> []
        | span :: rest when n >= span.Span.width -> drop_backdrop rest (n - span.width)
        | span :: rest when n > 0 -> Span.blank span.style (span.width - n) :: rest
        | _ -> spans in
       let rows = List.mapi file.rows ~f:(fun y row ->
        if y < layout.outer.y || y >= layout.outer.y + layout.outer.height then row else
        let tail = drop_backdrop row (layout.outer.x + layout.outer.width) in
         Span.merge (Span.take row ~n:layout.outer.x @ List.nth_exn side (y - layout.outer.y) @ tail)) in
      (* Floats cover the entire workspace, including the directory side pane. *)
      let rows = Option.fold floating ~init:rows ~f:(fun rows layer ->
        let focused_view = Ui_state.focused_view ~floating:(layer.id, Some layer.layout) ui ~width ~height in
        overlay_floating rows layer ~focused:(Cobalt_tile.View_id.equal focused_view layer.id)) in
      let side_cursor = Option.map (Ui_state.cursor_position ui ~width ~height) ~f:(fun (x, y) -> { Cursor.x; y; shape = Block }) in
      fun animation ->
        let file = file_overlay animation in
        let cursor = if focused then side_cursor else file.cursor in
        { file with rows; cursor; smear = (if focused then [] else file.smear) }
    | _ -> prepare_document ?highlights ?decorations ?allocation ?reserve_status_row ?floating ui ~width ~height
  else
    let width = Int.max 0 width and height = Int.max 0 height in
    let messages =
      [ "No file open - Space q to quit"
      ; "Directory fallback: " ^ Cobalt_core.Directory_identity.encode_name (Session.startup_directory (Ui_state.session ui)) ] in
    let rows = List.init height ~f:(fun y ->
      let text = Option.value_map (List.nth messages y) ~default:"" ~f:(fun message -> String.prefix message width) in
      [ { Span.text = text ^ String.make (width - String.length text) ' '; width; style = Hint } ]) in
    fun _ -> { width; height; rows; cursor = None; smear = [] }
;;

let render ?highlights ?decorations ?allocation ?reserve_status_row ?floating ui ~width ~height =
  prepare ?highlights ?decorations ?allocation ?reserve_status_row ?floating ui ~width ~height
    (Ui_state.animation ui)
;;

module Cache = struct
  type frame = t

  type 'a entry =
    { width : int
    ; height : int
    ; overlay : Animation.t -> frame
    ; base : 'a
    ; file_stamp : (int * int * int) option
    ; theme : Cobalt_theme.Theme.t
    ; decorations : (Cobalt_decoration.Snapshot.Key.t * Decoration.t) option
    ; stage_spinner : Silver_stage_tile.Spinner.t option
    }

  type 'a t = { mutable entry : 'a entry option }

  let create () = { entry = None }
  let invalidate t = t.entry <- None

  let apply_inputs ?after_step t ui ~width ~height inputs =
    let eligible = not (List.is_empty inputs)
      && List.for_all inputs ~f:(function Ui_state.Input.File_picker_work _ | Animation_tick _ -> true | _ -> false)
       && Option.exists t.entry ~f:(fun entry -> entry.width = width && entry.height = height
         && Cobalt_theme.Theme.equal entry.theme (Ui_state.theme ui)) in
    let before = Ui_state.file_picker_visible_stamp ui in
    let next, status = Ui_state.apply_all ?after_step ui ~width ~height inputs in
    if not eligible || not (Cobalt_theme.Theme.equal (Ui_state.theme ui) (Ui_state.theme next))
       || not (Option.equal [%equal: int * int * int] before (Ui_state.file_picker_visible_stamp next)) then
      invalidate t;
    next, status
  ;;

  let get ?decorations ?stage_spinner t ui ~width ~height ~draw_base =
    (* Re-check before cache lookup, not only on a prepare miss: a retained
       decorated row must never bypass the current source/key freshness gates. *)
    let decorations = Option.bind decorations ~f:(fun (key, prepared) ->
      let source_ui = if Option.is_some (Ui_state.side_layout ui ~width ~height)
        then Ui_state.surface ui ~directory:false else ui in
      let hidden_by_tab = Option.exists (Ui_state.active_tab_view source_ui) ~f:(fun id ->
        Option.is_some (Ui_state.minor_layout source_ui ~width ~height id)) in
      let controller = Ui_state.controller source_ui in
      if hidden_by_tab || Controller.Kind.equal (Controller.kind controller) Directory
      then None else (
        let editor = Controller.editor controller in
        Option.some_if
          (Decoration.matches prepared key
           && Cobalt_decoration.Snapshot.Key.revision key = Editor.revision editor
           && Decoration.matches_source prepared (Editor.text editor))
          (key, prepared))) in
    let same_decorations a b =
      Option.equal (fun (key, prepared) (other_key, other_prepared) ->
        Cobalt_decoration.Snapshot.Key.equal key other_key
        && phys_equal prepared other_prepared) a b in
    let entry = match t.entry with
        | Some entry when entry.width = width && entry.height = height
            && Cobalt_theme.Theme.equal entry.theme (Ui_state.theme ui)
            && same_decorations entry.decorations decorations
            && Option.equal Silver_stage_tile.Spinner.equal entry.stage_spinner stage_spinner
          && Option.equal [%equal: int * int * int] entry.file_stamp (Ui_state.file_picker_visible_stamp ui) -> entry
      | _ ->
        let overlay = prepare ?decorations ?stage_spinner ui ~width ~height in
        let base = draw_base (overlay (Animation.create ~enabled:false)) in
         let entry = { width; height; overlay; base; file_stamp = Ui_state.file_picker_visible_stamp ui
            ; theme = Ui_state.theme ui; decorations; stage_spinner } in
        t.entry <- Some entry;
        entry in
    entry.overlay (Ui_state.animation ui), entry.base
  ;;
end

let to_string t =
  let rows =
    List.map t.rows ~f:(fun spans ->
      String.concat (List.map spans ~f:(fun (s : Span.t) -> s.text)) ^ "|")
  in
  let cursor =
    match t.cursor with
    | None -> "cursor: none"
    | Some { x; y; shape } -> sprintf !"cursor: %d,%d %{sexp:Cursor.shape}" x y shape
  in
  String.concat ~sep:"\n" (rows @ [ cursor ])
;;

let to_string_styled t =
  List.map t.rows ~f:(fun spans ->
    String.concat
      ~sep:" "
      (List.map spans ~f:(fun (s : Span.t) ->
          sprintf "%s[%s]" (Style.to_string_hum s.style) s.text)))
  |> String.concat ~sep:"\n"
;;
