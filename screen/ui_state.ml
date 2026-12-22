open! Core
open Cobalt_core
open Cobalt_input
open Cobalt_app
module Host = Cobalt_tile.Host
module View_id = Cobalt_tile.View_id
module Completion = Cobalt_completion.Model
module Snippet = Cobalt_completion.Snippet
module Query = Cobalt_error.Language_query
module Navigation_preview = Cobalt_navigation_preview_model.Model

module Pane_buffer = struct
  module T = struct type t = Buffer_id.t * bool [@@deriving sexp_of, compare, equal] end
  include T
  include Comparator.Make (T)
end

let viewport_owner session =
  let secondary = Option.is_none (Session.input_directory session)
    && Session.active_editor_secondary session in
  Option.map (Session.context_id session) ~f:(fun id -> id, secondary)
;;

type navigation_origin =
  { request : Query.request
  ; owner : Buffer_id.t option
  ; document : Controller.Document_id.t
  }

type destination_version =
  | Retained of Controller.Document_id.t * int
  | On_disk of Navigation_file_stamp.t option

type navigation_preview_key =
  { origin_serial : int
  ; identity : int
  ; target : Query.target
  ; retained : (Controller.Document_id.t * int) option
  }

type instance_context =
  { origin : navigation_origin
  ; source : string
  ; module_name : string
  ; module_range : Query.range
  ; module_offsets : (int * int) list
  ; hier_path : string option
  }

type snippet_session =
  { fields : Snippet.Session.t
  ; owner : Buffer_id.t option
  ; document : Controller.Document_id.t
  }

type snippet_picker_snapshot =
  { owner : Buffer_id.t option
  ; document : Controller.Document_id.t
  ; revision : int
  ; cursor : int
  ; mode : Mode.t
  }

type completion_session =
  { model : Completion.t
  ; token : Completion.Token.t
  ; owner : Buffer_id.t option
  ; document : Controller.Document_id.t
  ; installed : bool
  ; metadata : Cobalt_error.Completion_info.t String.Map.t
  ; resolving : (string * int) option
  ; base : Text_buffer.t
  ; base_cursor : int
  ; prefer_local_snippets : bool
  ; snippet_base : snippet_session option
  }

type completion_acceptance =
  { session : completion_session
  ; deadline : Time_ns.t
  }

type signature_session =
  { origin : navigation_origin
  ; mode : Mode.t
  ; help : Signature_overlay.t option
  ; active : bool
  }

type completion_words =
  { document : Controller.Document_id.t
  ; words : Completion.Buffer_words.t
  ; serial : int
  }

type word_index_request =
  { owner : Buffer_id.t option
  ; document : Controller.Document_id.t
  ; text : Text_buffer.t
  ; request : Completion.Request.t
  ; before : Completion.Buffer_words.t option
  }

module Message = struct
  type kind =
    | Info
    | Warning
    | Error
  [@@deriving sexp_of, equal]

  type t =
    { kind : kind
    ; text : string
    }
  [@@deriving sexp_of, equal]
end

module Input = struct
  type t =
    | Key of Key.t
    | Key_at of { key : Key.t; at : Time_ns.t }
    | Toggle_tick of Time_ns.t
    | Terminal of Cobalt_terminal.Model.event
    | Terminal_update of { generation : int; event : Cobalt_terminal.Model.event }
    | Terminal_session_update of { terminal : int; generation : int; event : Cobalt_terminal.Model.event }
    | Terminal_key of Cobalt_terminal.Model.key
    | Terminal_key_at of { key : Cobalt_terminal.Model.key; at : Time_ns.t }
    | Terminal_tick of Time_ns.t
    | Paste_start
    | Paste_end
    | Pointer of
        { action : [ `Left_click | `Drag | `Release | `Cancel | `Wheel_up | `Wheel_down ]
        ; x : int
        ; y : int
        }
    | Animation_tick of Time_ns.t
    | Resize
    | Source of Cobalt_error.Source_event.t
    | File_picker_snapshot of Cobalt_file_picker.Model.Discovery.t
    | File_picker_update of Cobalt_file_picker.Model.Discovery.Update.t
    | File_preview of Cobalt_file_preview_model.Model.snapshot
    | File_picker_work of Cobalt_file_picker.Model.Discovery.request
    | File_picker_accept of View_id.t Cobalt_file_picker.Model.Request.t
    | Content_picker_accept of (View_id.t Cobalt_content_picker.Model.intent [@sexp.opaque])
    | Line_picker_work of int
    | Content_picker_snapshot of (Cobalt_content_picker.Model.snapshot [@sexp.opaque])
    | Vcs of Cobalt_vcs.Event.t
    | Github_actions_poll
  [@@deriving sexp_of]
end

(* The selected session is the working set below; only inactive sessions live in
   the map. Switching saves/loads it without touching editor focus or requests. *)
type terminal_session =
  { started : bool
  ; generation : int
  ; snapshot : Cobalt_terminal.Model.snapshot option
  ; failure : string option
  ; size : (int * int) option
  ; preferred : Floating.Size.t option
  ; pending_j : (Time_ns.t * int) option
  ; inspection : Terminal_tile.inspection option
  ; cwd : string option
  }

let empty_terminal_session =
  { started = false; generation = 0; snapshot = None; failure = None
  ; size = None; preferred = None
  ; pending_j = None; inspection = None; cwd = None }
;;

type toggle_owner =
  | Editor_owner of Buffer_id.t option
  | Terminal_owner of int * int

type toggle_key =
  | Editor_key of Key.t
  | Shell_key of Cobalt_terminal.Model.key

type toggle_pending =
  { owner : toggle_owner
  ; text : string
  ; keys : toggle_key list (** Newest first; bounded by the ASCII prefix length. *)
  ; at : Time_ns.t
  }

type hidden_tile =
  | View of View_id.t
  | Editor of Pane_buffer.t
  | Directory of Buffer_id.t
  | Terminal of int
[@@deriving sexp_of, equal]

type t =
  { controller : Controller.t
  ; document_decorations_enabled : bool
  ; document_decorations_available : bool
  ; document_decorations_override : bool
  ; harness_requests : Cobalt_harness.Protocol.work list
  ; bsc_request : Bsc.request option
  ; bsc_serial : int
  ; bsc_running : bool
  ; bsc_basis : (int * int) Buffer_id.Map.t option
  ; harness_busy : bool
  ; harness_root : string option
  ; waveform : Waveform_tile.t option
  ; navigation : navigation_origin option
  ; navigation_serial : int
  ; signature : signature_session option
  ; signature_serial : int
  ; signature_help_enabled : bool
  ; hover : Hover_tile.t option
  ; destinations : Destination_picker_tile.t option
  ; instances : Instance_picker_tile.t option
  ; instance_origin : instance_context option
  ; active_instance : instance_context option
  ; context_revisions : int String.Map.t
  ; servers : Cobalt_error.Source_event.Server.t list option
  ; destination_versions : destination_version String.Map.t
  ; navigation_preview : Navigation_preview.request option
  ; navigation_preview_key : navigation_preview_key option
  ; navigation_preview_serial : int
  ; jump_history : Jump_history.t
  ; configuration_path : (string, string) Result.t
  ; file_picker_settings : Cobalt_config_runtime.Settings.File_picker.t
  ; soft_wrap : bool
  ; snippet : snippet_session option
  ; completion : completion_session option
  ; completion_acceptance : completion_acceptance option
  ; completion_serial : int
  ; user_snippets : Cobalt_completion.User_snippets.t
  (* Keep the base separate so removing configuration operations restores it,
     and late legacy replies can only replace the lower-priority layer. *)
  ; legacy_snippets : Cobalt_completion.User_snippets.t
  ; configuration_snippets : Cobalt_completion.User_snippets.operation list
  ; snippet_generation : int
  ; snippet_reload_requests : int list
  ; snippet_loading : bool
  ; completion_words : completion_words Buffer_id.Map.t
  ; word_index_request : word_index_request option
  ; completion_enabled : bool
  ; completion_ghost_enabled : bool
  ; completion_min_prefix_chars : int
  ; completion_prefer_local_snippets : bool
  ; configuration_theme_override : Cobalt_theme.Theme.t option
  ; completion_colors : (string * string) list
  ; config_generation : int
  ; config_reload_requests : int list
  ; config_loading : bool
  ; session : Session.t
  ; scrolls : (Scroll.t * int option) Map.M(Pane_buffer).t
  (* Detached viewports take precedence over cursor fitting, even for a pane
     that is not receiving key input. Buffer IDs are stable across placement. *)
  ; wheel_scrolls : Scroll.t Map.M(Pane_buffer).t
  ; paste_buffer : Buffer_id.t option
  ; prefs : Geometry.Prefs.t
  ; bare_prefs : Presentation.Bare_prefs.t
  ; workspace_prefs : Workspace.Prefs.t
  ; other_status_size : int (** Requested size for the inactive split axis. *)
  ; hotkey_hints : bool
  ; mouse_reporting : bool option (** [None] leaves terminal reporting to the host. *)
  ; editor_divider_drag : (Pane_buffer.t * Pane_buffer.t) option (** The visible pair, left to right. *)
  ; buffer_presentation : View_command.Buffer_presentation.t
  ; presentation : Presentation.t
  ; bare_return : Presentation.t
  ; directory_size : int
  ; hide_tabs : bool (** Rendering-only directory surface snapshot. *)
  ; host : Host.t (** Focus, capture prefix/notice, and paste owner. *)
  ; views : View_registry.t
  (** Problems, the demo report (installed only by [--demo-report]), history, and any
      further installed views, with their placements. *)
  ; tabs : Tab_strip.t (** View tabs' order among the file tabs, and the active one. *)
  ; hidden_tiles : hidden_tile list (** Newest first; independent of placement and lifetime. *)
  ; split : Workspace.Major_split.t (** Requested side and share of the split view. *)
  ; editor_split_side : Workspace.Major_split.Side.t
  ; editor_split_share : Workspace.Editor_split.t
  ; palette : Palette_tile.t option (** Open, and then focused, or closed. *)
  ; palette_caller : View_id.t option (** Underlying workspace focus for [hide]. *)
  ; palette_return : View_id.t option (** Focus restored by ordinary dismissal. *)
  ; palette_tile : hidden_tile option (** Exact workspace tile when the palette opened. *)
  ; silver_picker : (string * Silver_overview_tile.Target.t) list option
  ; silver_connections : (int * (string * Silver_overview_tile.Connection.row) list) option
  ; silver_connecting : int option
  ; silver_connection_generation : int
  ; silver_project_root : string option
  ; silver_auto_root : string option
  ; silver_auto_requested : bool
  ; silver_status : Status_field.Silver.t option
  ; silver_test : Silver_overview_tile.Test_action.t
  ; palette_silver_test : Silver_overview_tile.Test_action.t option
  ; silver_stage : Silver_stage_tile.Snapshot.t
  ; palette_silver_stage : Silver_stage_tile.Snapshot.t option
  ; terminal_visible : bool
  ; terminal_number : int
  ; terminal_sessions : terminal_session Int.Map.t
  ; terminal_cwd : string option
  ; terminal_started : bool
  ; terminal_generation : int
  ; terminal_snapshot : Cobalt_terminal.Model.snapshot option
  ; terminal_failure : string option
  ; terminal_size : (int * int) option
  ; terminal_preferred : Floating.Size.t option
  ; terminal_pending_j : (Time_ns.t * int) option
  ; toggle_pending : toggle_pending option
  ; external_terminal_toggles : int option list option (** [Some] delegates toggles to the outer host. *)
  ; host_commands : Cobalt_palette.Catalog.Host_command.t list
  ; hosted_silver_navigation : bool
  ; standalone_layouts : bool
  ; last_layout : View_command.Layout.t option
  (** The last preset {!apply_layout} applied, kept by later manual tile changes. *)
  ; host_command_requests : string list
  ; terminal_requests : (int * Cobalt_terminal.Model.request) list (** Newest first, stamped at enqueue. *)
  ; terminal_return : View_id.t
  ; terminal_prefix : Key.t list
  ; terminal_inspection : Terminal_tile.inspection option
  ; terminal_paste : (string list * int * bool) option (** Chunks, bytes, valid. *)
  ; theme : Cobalt_theme.Theme.t
  ; external_appearance : bool
  ; theme_picker : Theme_picker_tile.t option
  ; theme_picker_return : View_id.t
  ; snippet_picker : Snippet_picker_tile.t option
  ; snippet_picker_snapshot : snippet_picker_snapshot option
  ; palette_origin : View_id.t option
  (** The registered view the palette was opened over: its local commands are listed
      first, and it is not left until the palette closes. *)
  ; help : Help_tile.t option (** The [?] float, over its origin view. *)
  ; confirm : Confirm_tile.t option (** A view's pending confirmation, over it. *)
  ; prompt : Prompt_tile.t option (** A view's pending prompt, over it. *)
  ; popup : Popup_tile.t option
  (** A view's pending popup, over it; the help float may cover it ([?]). *)
  ; file_picker : View_id.t File_picker_tile.t option
  ; file_picker_release : unit -> unit
  ; file_picker_return : View_id.t
  ; file_requests : View_id.t Cobalt_file_picker.Model.Request.t list
  ; file_picker_activation : [ `Open | `Split ] option
  ; split_picker_serial : int
  ; split_picker_origin : (View_id.t * Buffer_id.t) option
  ; content_picker_activation : bool
  ; line_picker : Line_picker_tile.t option
  ; line_generation : int
  ; line_picker_return : View_id.t
  ; content_picker : View_id.t Content_picker_tile.t option
  ; content_picker_release : unit -> unit
  ; content_picker_return : View_id.t
  ; content_requests : View_id.t Cobalt_content_picker.Model.intent list
  ; scroll : Scroll.t
  ; rows : int option
  (** Text rows the scroll was last fitted for: when they change, the fit fills the
      viewport (see {!Scroll.fit}). *)
  ; animation : Animation.t
  ; animation_time : Time_ns.t option
  ; fitted_dimensions : (int * int) option
  ; exited : bool
  ; held : ((string * string) * Cobalt_error.Error.update * Text_buffer.t) list
  (** Diagnostic snapshots that arrived during Insert, newest per (source, resource),
      in arrival order, with the text at arrival; applied when Insert ends. *)
  ; source_attached : bool (** A diagnostic source runs ([--synthetic-checker]). *)
  ; sent_revisions : (int * int) Buffer_id.Map.t
  ; source_commands : Cobalt_error.Source_request.t list
  (** Restart/kill requests not yet taken, newest first. *)
  ; jobs : Cobalt_vcs.Job.t list (** Submitted by views, not yet taken; newest first. *)
  ; job_owners : View_id.t Cobalt_vcs.Job.Id.Map.t
  (** The view that submitted each job in flight (taken or not), until its
      [Finished] event. *)
  ; shown : View_id.t list
  (** Placed views already signalled [Shown]; a view leaves it when hidden. *)
  ; saves_signalled : int
  (** How many of the session's untaken saves ({!Session.saved}) views were
      signalled; reset when {!take_source_requests} takes them. *)
  ; changes_signalled : int
  (** Likewise for the paths directory saves changed ({!Session.directory_changes}),
      which {!take_source_requests} drops: they are no source request. *)
  }

let document_id = View_id.of_string "document"
let status_id = View_id.of_string "status"
let directory_id = View_id.of_string "directory"
let split_picker_token_prefix = "editor-split-picker-"
let demo_report_unavailable = "Demo report unavailable; launch with --demo-report"

let create
  ?layout
  ?(standalone_layouts = false)
  ?theme
  ?(prefs = Geometry.Prefs.default)
  ?(bare_prefs = Presentation.Bare_prefs.default)
  ?workspace_prefs
  ?(tiles_visible = true)
  ?(hotkey_hints = false)
  ?(buffer_presentation = View_command.Buffer_presentation.Top)
  ?directory_config
  ?(smear_enabled = false)
  ?(bare = false)
  ?report
  ?(source_attached = false)
  ?(views = [])
  controller
  =
  let placement = if tiles_visible then View_registry.Placement.Band else Hidden in
  let views =
    View_registry.create
      ([ View_registry.Entry.install ~placement Problems_tile.adapter Problems_tile.empty
       ; (match report with
          | Some items ->
            View_registry.Entry.install ~placement Report_tile.adapter (Report_tile.create items)
          | None ->
            View_registry.Entry.unavailable Report_tile.id ~title:Report_tile.spec.title
              ~notice:demo_report_unavailable)
         (* Keep History registered for focus, toggle, and explicit layouts,
            but leave it hidden in the ordinary startup workspace. *)
         ; View_registry.Entry.install History_tile.adapter History_tile.empty
        ; View_registry.Entry.install ~opens_in:Tab Language_servers_tile.adapter
            (Language_servers_tile.create ~source_attached)
       ]
       @ views)
    |> fun views ->
    Option.value_map layout ~default:views ~f:(fun layout ->
       View_registry.with_initial_placements views (Hosted_layout.placements layout))
  in
  let workspace_prefs =
    Option.value_map layout
      ~default:(Option.value workspace_prefs
        ~default:{ Workspace.Prefs.default with status_visible = tiles_visible })
      ~f:Hosted_layout.workspace_prefs
  in
  let session = Session.create ?directory_config ~cell_width:Cell_map.width controller in
  let session = if bare && Option.is_some (Session.active_id session)
    then Session.focus_directory session false else session in
  let controller = Option.value_exn (Session.active_controller session) in
  let split = Option.value_map layout ~default:Workspace.Major_split.default ~f:Hosted_layout.split in
  { controller
  ; navigation = None
  ; navigation_serial = 0
  ; signature = None
  ; signature_serial = 0
  ; signature_help_enabled = true
  ; harness_requests = []; harness_busy = false; harness_root = None; waveform = None
  ; bsc_request = None; bsc_serial = 0; bsc_running = false; bsc_basis = None
  ; hover = None
  ; destinations = None
  ; instances = None
  ; instance_origin = None
  ; active_instance = None
  ; context_revisions = String.Map.empty
  ; servers = None
  ; destination_versions = String.Map.empty
  ; navigation_preview = None
  ; navigation_preview_key = None
  ; navigation_preview_serial = 0
  ; jump_history = Jump_history.empty
  ; configuration_path = Error "Configuration path is unavailable"
  ; file_picker_settings = Cobalt_config_runtime.Settings.File_picker.default
  ; soft_wrap = Cobalt_config_runtime.Settings.default.soft_wrap
  ; snippet = None
  ; completion = None
  ; completion_acceptance = None
  ; completion_serial = 0
  ; user_snippets = Cobalt_completion.User_snippets.builtins
  ; legacy_snippets = Cobalt_completion.User_snippets.builtins
  ; configuration_snippets = []
  ; snippet_generation = 1
  ; snippet_reload_requests = [1]
  ; snippet_loading = true
  ; completion_words = Buffer_id.Map.empty
  ; word_index_request = None
  ; completion_enabled = true
  ; completion_ghost_enabled = false
  ; completion_min_prefix_chars = 1
  ; completion_prefer_local_snippets = true
  ; configuration_theme_override = theme
  ; completion_colors = []
  ; config_generation = 0
  ; config_reload_requests = []
  ; config_loading = false
  ; session
  ; scrolls = Map.empty (module Pane_buffer)
  ; wheel_scrolls = Map.empty (module Pane_buffer)
  ; editor_divider_drag = None
  ; paste_buffer = None
  ; prefs
  ; bare_prefs
  ; workspace_prefs
  ; other_status_size =
      (match workspace_prefs.split.axis with
       | Horizontal -> 6
       | Vertical -> 28)
  ; hotkey_hints
  ; mouse_reporting = None
  ; buffer_presentation
  ; presentation = (if bare then Bare else Workspace)
  ; bare_return = Workspace
  ; directory_size = 32
  ; hide_tabs = false
  ; host =
      Host.create
        ~leader:(Key.char ' ')
        ~primary:document_id
        ([ Cobalt_tile.Spec.primary document_id ~title:"Document"
         ; Cobalt_tile.Spec.companion status_id ~title:"Status"
         ]
         @ View_registry.specs views
          @ [ Palette_tile.spec
             ; Waveform_tile.spec
            ; Hover_tile.spec
            ; Destination_picker_tile.spec
            ; Instance_picker_tile.spec
            ; Terminal_tile.spec
            ; Theme_picker_tile.spec
            ; Snippet_picker_tile.spec
           ; File_picker_tile.spec
           ; Line_picker_tile.spec
           ; Content_picker_tile.spec
           ; Help_tile.spec
           ; Confirm_tile.spec
           ; Prompt_tile.spec
           ; Popup_tile.spec
           ; Cobalt_tile.Spec.read_only_text directory_id ~title:"Directory"
           ])
   ; views
   ; tabs = Tab_strip.empty
   ; hidden_tiles = []
    ; split
    ; editor_split_side = split.view_side
    ; editor_split_share = Workspace.Editor_split.of_major split
   ; palette = None
   ; palette_caller = None
   ; palette_return = None
   ; palette_tile = None
   ; silver_picker = None
   ; silver_connections = None
   ; silver_connecting = None
   ; silver_connection_generation = 0
   ; silver_project_root = None
   ; silver_auto_root = None
   ; silver_auto_requested = false
   ; silver_status = None
   ; silver_test = Unavailable "No Silver project is bound"
   ; palette_silver_test = None
   ; silver_stage = Silver_stage_tile.Snapshot.unavailable Silver_stage_tile.adapter_unavailable
   ; palette_silver_stage = None
  ; terminal_visible = false
  ; terminal_number = 1
  ; terminal_sessions = Int.Map.empty
  ; terminal_cwd = None
  ; terminal_started = false
  ; terminal_generation = 0
  ; terminal_snapshot = None
  ; terminal_failure = None
  ; terminal_size = None
  ; terminal_preferred = None
  ; terminal_pending_j = None
  ; toggle_pending = None
  ; external_terminal_toggles = None
  ; host_commands = []
  ; hosted_silver_navigation = false
  ; standalone_layouts
  ; last_layout = None
  ; host_command_requests = []
  ; terminal_requests = []
  ; terminal_return = document_id
  ; terminal_prefix = []
  ; terminal_inspection = None
  ; terminal_paste = None
  ; theme = Option.value theme ~default:Cobalt_theme.Theme.default
  ; external_appearance = false
  ; theme_picker = None
  ; theme_picker_return = document_id
  ; snippet_picker = None
  ; snippet_picker_snapshot = None
  ; palette_origin = None
  ; help = None
  ; confirm = None
  ; prompt = None
  ; popup = None
  ; file_picker = None
  ; file_picker_activation = None
  ; split_picker_serial = 0
  ; split_picker_origin = None
  ; content_picker_activation = false
  ; file_picker_release = (fun () -> ())
  ; file_picker_return = document_id
  ; file_requests = []
  ; line_picker = None
  ; line_generation = 0
  ; line_picker_return = document_id
  ; content_picker = None
  ; content_picker_release = (fun () -> ())
  ; content_picker_return = document_id
  ; content_requests = []
  ; scroll = Scroll.zero
  ; rows = None
  ; document_decorations_enabled = false
  ; document_decorations_available = false
  ; document_decorations_override = false
  ; animation = Animation.create ~enabled:smear_enabled
  ; animation_time = None
  ; fitted_dimensions = None
  ; exited = false
  ; held = []
  ; source_attached
  ; sent_revisions = Buffer_id.Map.empty
  ; source_commands = []
  ; jobs = []
  ; job_owners = Cobalt_vcs.Job.Id.Map.empty
  ; shown = []
  ; saves_signalled = 0
  ; changes_signalled = 0
  }
;;

let controller t = t.controller
let with_configuration_path t configuration_path = { t with configuration_path }
let file_picker_settings t = t.file_picker_settings
let soft_wrap t = t.soft_wrap
let terminal_snapshot t = t.terminal_snapshot
let terminal_inspection t = t.terminal_inspection
let terminal_generation t = t.terminal_generation
let terminal_failure t = t.terminal_failure
let terminal_visible t = t.terminal_visible
let terminal_key_pending t = Option.is_some t.terminal_pending_j
(* The existing foreground deadline tick also expires deferred completion
   acceptance, independently of animation and of further keyboard input. *)
let toggle_key_pending t = Option.is_some t.toggle_pending || Option.is_some t.completion_acceptance
let cancel_toggle_prefix t =
  if Option.is_none t.toggle_pending then t else { t with toggle_pending = None }
;;
let terminal_capturing t =
  Option.is_some t.terminal_paste
  || (t.terminal_visible && View_id.equal
        (Host.focused t.host ~available:(fun _ -> true)) Terminal_tile.id)
;;
let terminal_number t = t.terminal_number
let terminal_numbers t = List.sort (t.terminal_number :: Map.keys t.terminal_sessions) ~compare:Int.compare

let save_terminal t =
  let state =
    { started = t.terminal_started; generation = t.terminal_generation
    ; snapshot = t.terminal_snapshot; failure = t.terminal_failure
    ; size = t.terminal_size; preferred = t.terminal_preferred
    ; pending_j = t.terminal_pending_j; inspection = t.terminal_inspection
    ; cwd = t.terminal_cwd } in
  Map.set t.terminal_sessions ~key:t.terminal_number ~data:state
;;

let load_terminal t number sessions =
  let state = Map.find sessions number |> Option.value ~default:empty_terminal_session in
  { t with terminal_number = number; terminal_sessions = Map.remove sessions number
    ; terminal_started = state.started; terminal_generation = state.generation
    ; terminal_snapshot = state.snapshot; terminal_failure = state.failure
    ; terminal_size = state.size; terminal_preferred = state.preferred
    ; terminal_pending_j = state.pending_j; terminal_inspection = state.inspection
    ; terminal_cwd = state.cwd }
;;

let take_terminal_session_requests t =
  { t with terminal_requests = [] }, List.rev t.terminal_requests
;;

let take_terminal_requests t =
  let t, requests = take_terminal_session_requests t in
  t, List.map requests ~f:snd
;;
let theme t =
  let base = Option.value_map t.theme_picker ~f:Theme_picker_tile.preview ~default:t.theme in
  Cobalt_theme.Theme.with_completion_colors base t.completion_colors |> Or_error.ok_exn

let with_external_appearance t = { t with external_appearance = true }
let theme_picker t = t.theme_picker
let snippet_picker t = t.snippet_picker
let hover t = t.hover
let waveform t = t.waveform
let take_harness_requests t = { t with harness_requests = [] }, List.rev t.harness_requests
let take_bsc_request t = { t with bsc_request = None }, t.bsc_request
let destinations t = t.destinations
let instances t = t.instances

let module_offsets t ~encoding (range : Query.range) =
  let text = Text_buffer.to_string (Editor.text (Controller.editor t.controller)) in
  (* Convert only the server's negotiated encoding, once at discovery. *)
  match Query.offset encoding ~text range.start, Query.offset encoding ~text range.stop with
  | Some start, Some stop when start < stop -> [start, stop]
  | _ -> []
;;

let instance_context_current t (context : instance_context) =
  let editor = Controller.editor t.controller in
  let origin = context.origin in
  Option.equal Buffer_id.equal origin.owner (Session.context_id t.session)
  && Controller.Document_id.equal origin.document (Controller.document_id t.controller)
  && Editor.revision editor = origin.request.token.revision
  && Option.equal Int.equal (Option.bind origin.owner ~f:(Session.source_generation t.session))
       (Some origin.request.token.generation)
  && Editor.cursor_line editor >= context.module_range.start.line
  && Editor.cursor_line editor <= context.module_range.stop.line
  && not (List.is_empty context.module_offsets)
  && List.for_all context.module_offsets ~f:(fun (start, stop) ->
    Editor.cursor editor >= start && Editor.cursor editor < stop)
;;

let active_instance_label t =
  Option.bind t.active_instance ~f:(fun context ->
    if instance_context_current t context then
      Option.map context.hier_path ~f:(fun path -> "Instance: " ^ path)
    else None)
;;

let clear_stale_instance_notice t =
  match Cobalt_error.Error.notification (Controller.feedback t.controller) with
  | Some notice when String.equal notice.source "navigation"
      && String.is_prefix notice.text ~prefix:"Instance: "
      && not (Option.equal String.equal (Some notice.text) (active_instance_label t)) ->
    { t with controller = Controller.update_feedback t.controller Command_completed }
  | _ -> t
;;

let navigation_current t (origin : navigation_origin) =
  let editor = Controller.editor t.controller in
  Option.equal Buffer_id.equal origin.owner (Session.context_id t.session)
  && Controller.Document_id.equal origin.document (Controller.document_id t.controller)
  && Editor.revision editor = origin.request.token.revision
  && Editor.cursor editor = origin.request.cursor
  && Mode.equal (Editor.mode editor) Normal
  && Option.equal Int.equal
       (Option.bind origin.owner ~f:(Session.source_generation t.session))
       (Some origin.request.token.generation)
;;

let dismiss_navigation t =
  let source_commands = match t.navigation with
    | None -> t.source_commands
    | Some origin ->
      let queued = List.exists t.source_commands ~f:(function
        | Query request -> Completion.Token.equal request.token origin.request.token
        | _ -> false) in
      let commands = List.filter t.source_commands ~f:(function
        | Query request -> not (Completion.Token.equal request.token origin.request.token)
        | _ -> true) in
      if queued then commands else Cancel_query origin.request.token :: commands in
  let host = Host.invalidate_paste (Host.invalidate_paste t.host Hover_tile.id) Destination_picker_tile.id in
  let host = Host.invalidate_paste host Instance_picker_tile.id in
  let host = if Option.is_some t.hover || Option.is_some t.destinations || Option.is_some t.instances
    then Host.return host else host in
  { t with navigation = None; hover = None; destinations = None
    ; navigation_preview = None; navigation_preview_key = None
    ; instances = None; instance_origin = None
    ; destination_versions = String.Map.empty; host; source_commands }
;;

let dismiss_signature t =
  match t.signature with
  | None -> t
  | Some s ->
    let token = s.origin.request.token in
    let queued = List.exists t.source_commands ~f:(function
      | Query request -> Completion.Token.equal request.token token
      | _ -> false) in
    let commands = List.filter t.source_commands ~f:(function
      | Query request -> not (Completion.Token.equal request.token token)
      | _ -> true) in
    { t with signature = None; source_commands =
        if queued then commands else Cancel_query token :: commands }
;;

let signature_available t =
  let editor = Controller.editor t.controller in
  (Mode.equal (Editor.mode editor) Normal || Mode.equal (Editor.mode editor) Insert)
  && List.is_empty (Editor.block_insert_points editor)
  && Controller.Kind.equal (Controller.kind t.controller) File
  && View_id.equal (Host.focused t.host ~available:(fun _ -> true)) document_id
  && Option.is_none t.palette && Option.is_none t.popup && Option.is_none t.help
  && Option.is_none t.snippet && Option.is_none t.snippet_picker
  && not (Host.pasting t.host) && not t.terminal_visible
  && Option.is_none t.terminal_paste
;;

let signature_current t (s : signature_session) =
  let editor = Controller.editor t.controller in
  let origin = s.origin in
  signature_available t
  && Option.equal Buffer_id.equal origin.owner (Session.context_id t.session)
  && Controller.Document_id.equal origin.document (Controller.document_id t.controller)
  && Editor.revision editor = origin.request.token.revision
  && Editor.cursor editor = origin.request.cursor
  && Mode.equal (Editor.mode editor) s.mode
  && Option.equal Int.equal
       (Option.bind origin.owner ~f:(Session.source_generation t.session))
       (Some origin.request.token.generation)
;;

let signature_help_enabled t = t.signature_help_enabled
let signature_help t = Option.bind t.signature ~f:(fun s ->
  if signature_current t s then s.help else None)

let snippet_picker_current t =
  Option.exists t.snippet_picker_snapshot ~f:(fun s ->
    let editor = Controller.editor t.controller in
    Option.equal Buffer_id.equal s.owner (Session.context_id t.session)
    && Controller.Document_id.equal s.document (Controller.document_id t.controller)
    && s.revision = Editor.revision editor
    && s.cursor = Editor.cursor editor
    && Mode.equal s.mode (Editor.mode editor))
;;

let dismiss_snippet_picker t =
  if Option.is_none t.snippet_picker then t else
  { t with snippet_picker = None; snippet_picker_snapshot = None
    ; host = Host.return (Host.invalidate_paste t.host Snippet_picker_tile.id) }
;;
let session t = Session.replace_active t.session t.controller
let has_document t = Option.is_some (Session.context_id t.session)

let current_navigation_preview_key t =
  match t.navigation, t.destinations with
  | Some origin, Some picker when navigation_current t origin ->
    Option.bind (Destination_picker_tile.selected_identity picker) ~f:(fun identity ->
      Option.map (Destination_picker_tile.selected picker) ~f:(fun target ->
        let retained = Option.map (Session.find_resource (session t) target.path)
          ~f:(fun (_, controller) ->
            Controller.document_id controller, Editor.revision (Controller.editor controller)) in
        { origin_serial = origin.request.token.request; identity; target; retained }))
  | _ -> None
;;

let equal_navigation_preview_key a b =
  a.origin_serial = b.origin_serial && a.identity = b.identity
  && Query.equal_target a.target b.target
  && Option.equal (fun (ad, ar) (bd, br) ->
    Controller.Document_id.equal ad bd && ar = br) a.retained b.retained
;;

let navigation_preview_request t =
  if t.exited || not (Option.equal equal_navigation_preview_key
      t.navigation_preview_key (current_navigation_preview_key t)) then None
  else t.navigation_preview
;;

let same_navigation_preview_request a b =
  a.Navigation_preview.generation = b.Navigation_preview.generation
  && Query.equal_target a.target b.target
;;

let navigation_preview_target_current t target =
  let retained = Session.find_resource (session t) target.Query.path in
  match Map.find t.destination_versions (Session.normalize t.session target.path), retained with
  | Some (Retained (document, revision)), Some (_, controller) ->
    Controller.Document_id.equal document (Controller.document_id controller)
    && revision = Editor.revision (Controller.editor controller)
  | Some (Retained _), None | Some (On_disk _), Some _ -> false
  | _ -> true
;;

let navigation_preview_buffer t request =
  if not (Option.exists (navigation_preview_request t)
      ~f:(same_navigation_preview_request request)) then None else
  if not (navigation_preview_target_current t request.target) then
    Some (Navigation_preview.Invalid_target "Destination changed while choosing") else
  Option.map (Session.find_resource (session t) request.Navigation_preview.target.path)
    ~f:(fun (_, controller) ->
      let editor = Controller.editor controller in
      Navigation_preview.of_buffer ~revision:(Editor.revision editor) request.target (Editor.text editor))
;;

let reconcile_navigation_preview t =
  let key = current_navigation_preview_key t in
  if Option.equal equal_navigation_preview_key t.navigation_preview_key key then t else
  let serial = t.navigation_preview_serial + 1 in
  let request = Option.map key ~f:(fun key ->
    { Navigation_preview.generation = serial; target = key.target }) in
  let state = Option.map request ~f:(fun _ -> Navigation_preview.Loading) in
  { t with navigation_preview_key = key; navigation_preview = request
    ; navigation_preview_serial = serial
    ; destinations = Option.map t.destinations ~f:(fun picker ->
        Destination_picker_tile.with_preview picker state) }
;;

let receive_navigation_preview t (snapshot : Navigation_preview.snapshot) =
  let t = reconcile_navigation_preview t in
  if not (Option.exists (navigation_preview_request t)
      ~f:(same_navigation_preview_request snapshot.request)) then t else
  let retained = Option.bind t.navigation_preview_key ~f:(fun key -> key.retained) in
  let current = match snapshot.state, retained with
    | Ready { source = Buffer { revision }; _ }, Some (_, current) -> revision = current
    | Ready { source = Buffer _; _ }, None -> false
    | Ready { source = Disk _; _ }, Some _ -> false
    | _ -> true in
  if not current then t else
  let disk_current = match snapshot.state with
    | Ready { source = Disk { stamp = observed }; _ } ->
      let path = Session.normalize t.session snapshot.request.target.path in
      (match Map.find t.destination_versions path with
        | Some (On_disk (Some stamp)) ->
          Option.equal String.equal observed (Some (Navigation_file_stamp.to_string stamp))
          && Option.equal Navigation_file_stamp.equal (Some stamp) (Navigation_file_stamp.read path)
       | Some (On_disk None) | Some (Retained _) -> false
       | None -> true)
    | _ -> true in
  let state = if disk_current && navigation_preview_target_current t snapshot.request.target then snapshot.state
    else Navigation_preview.Invalid_target "Destination changed while choosing" in
  { t with destinations = Option.map t.destinations ~f:(fun picker ->
      Destination_picker_tile.with_preview picker (Some state)) }
;;

let completion_enabled t = t.completion_enabled
let completion_ghost_enabled t = t.completion_ghost_enabled

let snippet_current t (s : snippet_session) =
  let editor = Controller.editor t.controller in
  Option.equal Buffer_id.equal s.owner (Session.context_id t.session)
  && Controller.Document_id.equal s.document (Controller.document_id t.controller)
  && Mode.equal (Editor.mode editor) Insert
  && Editor.cursor editor = Snippet.Session.cursor s.fields
  && Snippet.Session.matches s.fields ~revision:(Editor.revision editor) ~text:(Editor.text editor)
;;

let snippet_ranges t =
  Option.value_map t.snippet ~default:[] ~f:(fun s ->
    if not (snippet_current t s) then [] else
    Option.value_map (Snippet.Session.active s.fields) ~default:[] ~f:(fun field -> field.ranges))
;;

let snippet_choices t =
  Option.bind t.snippet ~f:(fun s ->
    if snippet_current t s then Snippet.Session.choices s.fields else None)
;;

let completion_current t (c : completion_session) =
  let editor = Controller.editor t.controller in
  (* The planning model tracks the primary edit alone. A preceding linked
     occurrence can move the live caret; the snippet session tracks that caret. *)
  let cursor = match c.snippet_base, Completion.selected c.model with
    | Some _, Some candidate when c.installed -> candidate.primary.start + candidate.cursor
    | _ -> Editor.cursor editor in
  Option.equal Buffer_id.equal c.owner (Session.context_id t.session)
  && Controller.Document_id.equal c.document (Controller.document_id t.controller)
  && Mode.equal (Editor.mode editor) Insert
   && Completion.matches c.model ~revision:(Editor.revision editor) ~cursor
;;

let completion_candidates t =
  Option.value_map t.completion ~default:[] ~f:(fun c ->
    if completion_current t c then Completion.candidates c.model else [])
;;

let completion_prefix t =
  Option.value_map t.completion ~default:"" ~f:(fun c ->
    if completion_current t c then Completion.prefix c.model else "")
;;

let completion_selected t =
  Option.bind t.completion ~f:(fun c ->
    if completion_current t c then Completion.selected c.model else None)
;;

let completion_metadata c (candidate : Completion.Candidate.t) =
  match candidate.source with
  | Buffer | Snippet -> None
  | Lsp _ -> Map.find c.metadata candidate.id
;;

let completion_info t =
  Option.bind t.completion ~f:(fun c ->
    if not (completion_current t c) then None else
    Option.bind (Completion.selected c.model) ~f:(fun candidate ->
      completion_metadata c candidate))
;;

let completion_ghost t =
  if not t.completion_ghost_enabled then None else
    Option.bind t.completion ~f:(fun c ->
      if completion_current t c then Completion.ghost c.model else None)
;;

let dismiss_completion t =
  let completion = Option.first_some t.completion
    (Option.map t.completion_acceptance ~f:(fun pending -> pending.session)) in
  match completion with
  | None -> t
  | Some c ->
    let queued = List.exists t.source_commands ~f:(function
      | Complete request -> Completion.Token.equal request.token c.token
      | _ -> false) in
    let source_commands = List.filter t.source_commands ~f:(function
      | Complete request -> not (Completion.Token.equal request.token c.token)
      | Resolve_completion request -> not (Completion.Token.equal request.token c.token)
      | _ -> true) in
    { t with completion = None; completion_acceptance = None; word_index_request = None
    ; source_commands = if t.source_attached && not queued then Cancel_completion c.token :: source_commands
        else source_commands }
;;

let expire_completion_acceptance t ~at =
  match t.completion_acceptance with
  | Some pending when Time_ns.(at >= pending.deadline)
      || not (completion_current t pending.session) -> dismiss_completion t
  | _ -> t
;;

let apply_configuration ?theme_override t (settings : Cobalt_config_runtime.Settings.t) =
  match Cobalt_config_runtime.Settings.validate settings with
  | Error error -> Error (Error.to_string_hum error)
  | Ok _ ->
    match Cobalt_theme.Theme.find settings.theme with
    | None -> Error ("Unknown configuration theme: " ^ settings.theme)
    | Some configured_theme ->
      match Cobalt_completion.User_snippets.apply t.legacy_snippets settings.snippets with
      | Error error -> Error (Error.to_string_hum error)
      | Ok user_snippets ->
      let configuration_theme_override = Option.first_some theme_override t.configuration_theme_override in
      let theme = Option.value configuration_theme_override ~default:configured_theme in
      match Cobalt_theme.Theme.with_completion_colors theme settings.completion_colors with
      | Error error -> Error (Error.to_string_hum error)
      | Ok _ ->
       let line_numbers = Line_numbers.of_switches
         ~absolute:settings.line_numbers ~relative:settings.relative_line_numbers in
      let t = dismiss_signature (dismiss_snippet_picker (dismiss_completion t)) in
      let host = if Option.is_some t.theme_picker then
          Host.focus (Host.invalidate_paste t.host Theme_picker_tile.id) t.theme_picker_return
        else t.host in
       let t =
         if Bool.equal t.soft_wrap settings.soft_wrap then t
         else { t with scroll = Scroll.zero; rows = None
                ; scrolls = Map.empty (module Pane_buffer)
                ; wheel_scrolls = Map.empty (module Pane_buffer) } in
       Ok { t with completion_enabled = settings.completion_enabled
        ; signature_help_enabled = settings.signature_help_enabled
        ; completion_ghost_enabled = settings.completion_ghost_preview
        ; completion_min_prefix_chars = settings.completion_min_prefix_chars
        ; completion_prefer_local_snippets = settings.completion_prefer_local_snippets
        ; user_snippets; configuration_snippets = settings.snippets
        ; configuration_theme_override; theme; theme_picker = None; host
        ; completion_colors = settings.completion_colors
        ; file_picker_settings = settings.file_picker
        ; soft_wrap = settings.soft_wrap
        ; document_decorations_enabled =
            t.document_decorations_override || settings.document_decorations
        ; prefs = { t.prefs with line_numbers }
        ; bare_prefs = { line_numbers } }
;;

let take_config_reload_requests t =
  { t with config_reload_requests = [] }, List.rev t.config_reload_requests
;;

let reload_configuration t =
  let t = dismiss_signature (dismiss_snippet_picker t) in
  let generation = t.config_generation + 1 in
  { t with config_generation = generation; config_loading = true
    ; config_reload_requests = generation :: t.config_reload_requests }
;;

let receive_configuration t ~generation result =
  if generation <> t.config_generation || not t.config_loading then t else
  let t = dismiss_snippet_picker t in
  let result = Result.bind result ~f:(apply_configuration t) in
  let t, severity, text = match result with
    | Ok t -> t, Cobalt_error.Error.Severity.Info, "Configuration reloaded"
    | Error error -> t, Cobalt_error.Error.Severity.Error, "Could not reload configuration: " ^ error in
  { t with config_loading = false
    ; controller = Controller.update_feedback t.controller
        (Notify { source = "configuration"; scope = None; severity; text; history = true }) }
;;

let take_snippet_reload_requests t =
  { t with snippet_reload_requests = [] }, List.rev t.snippet_reload_requests
;;

let reload_snippets t =
  let t = dismiss_snippet_picker (dismiss_completion t) in
  let generation = t.snippet_generation + 1 in
  { t with snippet_generation = generation; snippet_loading = true
  ; snippet_reload_requests = generation :: t.snippet_reload_requests }
;;

let receive_snippets t ~generation result =
  if generation <> t.snippet_generation || not t.snippet_loading then t else
  let result = Result.bind result ~f:(fun legacy_snippets ->
    Cobalt_completion.User_snippets.apply legacy_snippets t.configuration_snippets
    |> Result.map ~f:(fun user_snippets -> legacy_snippets, user_snippets)
    |> Result.map_error ~f:Error.to_string_hum) in
  let t = dismiss_snippet_picker (dismiss_completion { t with snippet_loading = false }) in
  let t, severity, text = match result with
    | Ok (legacy_snippets, user_snippets) ->
      { t with legacy_snippets; user_snippets }, Cobalt_error.Error.Severity.Info, "Snippets reloaded"
    | Error error -> t, Cobalt_error.Error.Severity.Error, "Could not reload snippets: " ^ error in
  { t with controller = Controller.update_feedback t.controller
      (Notify { source = "snippets"; scope = None; severity; text; history = true }) }
;;

let resolve_completion t =
  match t.completion with
   | Some c when completion_current t c && t.source_attached && Option.is_none c.snippet_base ->
    (match Completion.selected c.model with
     | Some candidate when (match candidate.source with Lsp _ -> true | Buffer | Snippet -> false) ->
        let revision = Editor.revision (Controller.editor t.controller) in
        let identity = candidate.id, revision in
        (* A result for a deselected item can be dropped. Forget the marker on
           selection changes even if the new item needs no RPC, so revisiting a
           same-text/no-op candidate can issue another resolve. *)
        let c = if Option.equal [%equal: string * int] c.resolving (Some identity)
          then c else { c with resolving = None } in
        let t = { t with completion = Some c } in
       (match completion_metadata c candidate with
        | Some info when info.resolvable && Option.is_none info.additional
            && not (Option.equal [%equal: string * int] c.resolving (Some identity)) ->
          let source_commands = List.filter t.source_commands ~f:(function
            | Resolve_completion request -> not (Completion.Token.equal request.token c.token)
            | _ -> true) in
          { t with completion = Some { c with resolving = Some identity }
          ; source_commands = Resolve_completion { token = c.token; candidate_id = candidate.id; revision }
              :: source_commands }
        | _ -> t)
     | _ -> { t with completion = Some { c with resolving = None } })
  | _ -> t
;;

let apply_snippet_change t (s : snippet_session) change =
  let revision = Editor.revision (Controller.editor t.controller) in
  Option.bind (Or_error.ok change) ~f:(fun change ->
    Option.map (Controller.apply_insert_edits t.controller ~expected_revision:revision
      ~edits:[ Snippet.Session.edits change ] ~cursor:(Snippet.Session.cursor_after change)
      |> Or_error.ok) ~f:(fun controller ->
        let fields = Snippet.Session.applied change
            ~revision:(Editor.revision (Controller.editor controller)) in
        { t with controller; snippet = Some { s with fields } }))
;;

(* Nested templates and out-of-field edits cannot be applied through a linked
   placeholder. Plain identifier completions use the snippet's mirroring API. *)
let field_completion_allowed (c : completion_session) (candidate : Completion.Candidate.t) =
  match c.snippet_base with
  | None -> true
  | Some s ->
    Option.exists (Snippet.Session.active_range s.fields) ~f:(fun range ->
      Option.is_none candidate.snippet && List.is_empty candidate.additional
      && candidate.primary.start >= range.start && candidate.primary.stop <= range.stop
      && candidate.cursor = String.length candidate.primary.text)
;;

let install_completion t c plan =
  if not (completion_current t c) then dismiss_completion t else
  let editor = Controller.editor t.controller in
  match c.snippet_base, t.snippet with
  | Some base, Some live ->
    let model = Completion.applied c.model plan ~revision:(Editor.revision editor) in
    (match Completion.selected model,
           Snippet.Session.active_range base.fields,
           Snippet.Session.active_range live.fields with
     | Some candidate, Some original, Some current when field_completion_allowed c candidate ->
       let start, stop = match Snippet.Session.selection base.fields with
         | Some selection -> selection.start, selection.stop
         | None -> candidate.primary.start, candidate.primary.stop in
       (* Rebuild from the query snapshot, not the previously installed choice:
          candidates can replace different prefix ranges or leave a suffix. *)
       let replacement =
         Text_buffer.slice c.base ~pos:original.start ~len:(start - original.start)
         ^ candidate.primary.text
         ^ Text_buffer.slice c.base ~pos:stop ~len:(original.stop - stop) in
       (match apply_snippet_change t live
         (Snippet.Session.replace live.fields ~revision:(Editor.revision editor)
            ~text:(Editor.text editor) ~start:current.start ~stop:current.stop ~replacement) with
        | None -> dismiss_completion t
        | Some t ->
          let live = Option.value_exn t.snippet in
          let range = Snippet.Session.active_range live.fields |> Option.value_exn in
          let cursor = range.start + start - original.start + candidate.cursor in
          let fields = Snippet.Session.set_cursor live.fields cursor |> Or_error.ok_exn in
          let controller = Controller.apply_insert_edits t.controller
              ~expected_revision:(Editor.revision (Controller.editor t.controller))
              ~edits:[] ~cursor |> Or_error.ok_exn in
          let model = Completion.applied c.model plan
              ~revision:(Editor.revision (Controller.editor controller)) in
          { t with controller; snippet = Some { live with fields }
            ; completion = Some { c with model; installed = true } })
     | _ -> dismiss_completion t)
  | Some _, None -> dismiss_completion t
  | None, _ ->
  match Controller.apply_insert_edits t.controller
      ~expected_revision:(Editor.revision editor) ~edits:(Completion.edits plan)
      ~cursor:(Completion.cursor plan) with
  | Error _ -> dismiss_completion t
  | Ok controller ->
    let controller = Controller.cancel_pending controller in
    let model = Completion.applied c.model plan
        ~revision:(Editor.revision (Controller.editor controller)) in
    { t with controller; completion = Some { c with model; installed = true } }
;;

(* Resolve leaves the primary immutable. Rebuild a one-choice planning model from
   the captured base, acknowledge the already installed primary, and use its
   normal atomic finalization/rebase. Never interpret base offsets as live ones. *)
let resolved_finalize c ~revision =
  Option.bind (Completion.selected c.model) ~f:(fun selected ->
    Option.bind (completion_metadata c selected) ~f:(fun info ->
      Option.bind info.additional ~f:(fun additional ->
        let selected = { selected with additional } in
        Option.bind (Completion.start ~prefer_local_snippets:c.prefer_local_snippets ~token:c.token ~text:c.base ~cursor:c.base_cursor
          ~words:(Completion.Buffer_words.create Text_buffer.empty) ~limit:1 ())
          ~f:(fun (model, _) ->
            let source = match selected.source with Buffer | Snippet -> "" | Lsp source -> source in
            let model = Completion.receive model
              { token = c.token; source; candidates = [ selected ]; incomplete = false } in
            Option.bind (Completion.plan model Next) ~f:(fun plan ->
              Completion.finalize (Completion.applied model plan ~revision))))))
;;

let try_final_completion t c =
  if not c.installed || not (completion_current t c) then None else
  let revision = Editor.revision (Controller.editor t.controller) in
  let additional = Option.value_map (Completion.selected c.model) ~default:[] ~f:(fun selected ->
    Option.bind (completion_metadata c selected) ~f:(fun info -> info.additional)
    |> Option.value ~default:selected.additional) in
  let resolved = Option.exists (Completion.selected c.model) ~f:(fun selected ->
    Option.exists (completion_metadata c selected) ~f:(fun info -> Option.is_some info.additional)) in
  let plan = if resolved then resolved_finalize c ~revision else Completion.finalize c.model in
  match plan with
  | None -> if List.is_empty additional then Some t else None
  | Some plan ->
    match Controller.apply_insert_edits t.controller ~expected_revision:revision
        ~edits:(Completion.edits plan) ~cursor:(Completion.cursor plan) with
    | Error _ -> None
    | Ok controller -> Some { t with controller = Controller.cancel_pending controller }
;;

let apply_final_completion t c =
  Option.value (try_final_completion t c) ~default:t
;;

let finalize_completion t =
  let t = { t with snippet = None } in
  let t = match t.completion_acceptance with None -> t | Some _ -> dismiss_completion t in
  match t.completion with
  | Some c when Option.is_some c.snippet_base -> dismiss_completion t
  | Some c when completion_current t c && c.installed
      && Option.exists (Completion.selected c.model) ~f:(fun selected ->
        List.is_empty selected.additional && Option.exists (completion_metadata c selected) ~f:(fun info ->
          info.resolvable && Option.is_none info.additional)
        && Option.equal [%equal: string * int] c.resolving
          (Some (selected.id, Editor.revision (Controller.editor t.controller)))) ->
    (* Acceptance never waits. A single guarded continuation may finish imports
       while the exact accepted snapshot still exists; the menu is already gone. *)
    { t with completion = None; completion_acceptance = Some
        { session = c; deadline = Time_ns.add (Time_ns.now ()) (Time_ns.Span.of_int_sec 1) } }
  | Some c -> dismiss_completion (apply_final_completion t c)
  | None -> t
;;

let cycle_completion t direction =
  match t.completion with
  | Some c when completion_current t c ->
    Option.value_map (Completion.plan c.model direction) ~default:t
      ~f:(fun plan -> resolve_completion (install_completion t c plan))
  | _ -> dismiss_completion t
;;

let activate_snippet t template ~base =
  let editor = Controller.editor t.controller in
  match Snippet.Session.start template ~base
      ~revision:(Editor.revision editor) ~text:(Editor.text editor) with
  | Error _ -> t
  | Ok fields ->
    match Controller.apply_insert_edits t.controller
        ~expected_revision:(Editor.revision editor) ~edits:[]
        ~cursor:(Snippet.Session.cursor fields) with
    | Error _ -> t
    | Ok controller ->
      { t with controller; snippet = if Snippet.Session.finished fields then None else
          Some { fields; owner = Session.context_id t.session
               ; document = Controller.document_id controller } }
;;

(* Snippets never keep a deferred resolve continuation: imports known at Enter
   are finalized first, then the token is cancelled before fields become live. *)
let accept_completion t =
  match t.completion with
  | Some c when completion_current t c && c.installed ->
    (match Completion.selected c.model with
     | Some { snippet = Some template; cursor; _ } ->
       (match try_final_completion t c with
        | None -> dismiss_completion t
        | Some t ->
          let t = dismiss_completion t in
          let editor = Controller.editor t.controller in
           activate_snippet t template ~base:(Editor.cursor editor - cursor))
     | _ -> finalize_completion t)
  | _ -> finalize_completion t
;;

(* Keep the incremental index across queries and tab switches, keyed by both
   session buffer identity and controller document lifetime. *)
let start_completion ?(manual = false) t =
  let t = dismiss_completion t in
  let editor = Controller.editor t.controller in
  if (not manual && not t.completion_enabled) || not (has_document t)
     || not (Controller.Kind.equal (Controller.kind t.controller) File)
     || not (Mode.equal (Editor.mode editor) Insert)
     || not (List.is_empty (Editor.block_insert_points editor))
     || Host.pasting t.host
  then t else
  let serial = t.completion_serial + 1 in
  let owner = Session.context_id t.session in
  let generation = Option.bind owner ~f:(Session.source_generation (session t))
    |> Option.value ~default:0 in
  let token = { Completion.Token.resource = Option.value (Editor.path editor) ~default:""
    ; generation; revision = Editor.revision editor; request = serial } in
  let text = Editor.text editor in
  let document = Controller.document_id t.controller in
  let words = Option.bind owner ~f:(Map.find t.completion_words)
    |> Option.filter ~f:(fun cached -> Controller.Document_id.equal cached.document document)
    |> Option.map ~f:(fun cached -> cached.words) in
  let before = words in
  let words = match words with
    | None when Text_buffer.length text <= 16384 ->
      Completion.Buffer_words.Builder.step (Completion.Buffer_words.Builder.create text) ~budget:16384
    | None -> None
    | Some words -> Completion.Buffer_words.update_bounded words text ~budget:16384 in
  let t = Option.value_map owner ~default:t ~f:(fun id ->
    Option.value_map words ~default:t ~f:(fun words ->
      { t with completion_words = Map.set t.completion_words ~key:id ~data:{ document; words; serial } })) in
  match Completion.start ~prefer_local_snippets:t.completion_prefer_local_snippets ~token ~text ~cursor:(Editor.cursor editor)
      ?words ~limit:100 () with
  | None -> t
  | Some (model, request) ->
    let snippets = if Option.is_some t.snippet then [] else
      Cobalt_completion.User_snippets.candidates t.user_snippets
        ~path:(Editor.path editor) ~text ~cursor:(Editor.cursor editor) ~limit:100 in
    let model = Completion.receive model
        { token; source = "\000user-snippets"; candidates = snippets; incomplete = false } in
    let identifier_character = Option.exists (Text_buffer.prev_boundary text request.cursor)
      ~f:(fun previous -> previous >= request.fallback_start) in
    let preceding = Option.value_map (Text_buffer.prev_boundary text request.cursor)
      ~default:"" ~f:(fun at -> Text_buffer.slice text ~pos:at ~len:(request.cursor - at)) in
    let punctuation = List.mem [ "."; ":"; ">"; "/" ] preceding ~equal:String.equal in
    let rec prefix_chars at count =
      if at <= request.fallback_start then count else
      match Text_buffer.prev_boundary text at with
      | None -> count
      | Some previous -> prefix_chars previous (count + 1) in
    let outside_field = Option.exists t.snippet ~f:(fun s ->
      not (Option.exists (Snippet.Session.active_range s.fields) ~f:(fun range ->
        request.fallback_start >= range.start && request.cursor <= range.stop))) in
    if outside_field || (not manual && not punctuation
        && (not identifier_character
            || prefix_chars request.cursor 0 < t.completion_min_prefix_chars)) then t else
    let request = if punctuation && not manual then
        { request with trigger = Character preceding }
      else request in
    { t with completion_serial = serial
    ; word_index_request = (if Option.is_some words then None else
        Some { owner; document; text; request; before })
    ; completion = Some { model; token; owner; document = Controller.document_id t.controller; installed = false
        ; metadata = String.Map.empty; resolving = None; base = text; base_cursor = Editor.cursor editor
        ; prefer_local_snippets = t.completion_prefer_local_snippets; snippet_base = t.snippet }
    ; source_commands = if t.source_attached && not (String.is_empty token.resource)
        then Complete request :: t.source_commands else t.source_commands }
;;

let take_word_index_request t =
  let request = match t.completion, t.word_index_request with
    | Some c, Some r when Completion.Token.equal c.token r.request.token
        && not c.installed -> Some r
    | _ -> None in
  { t with word_index_request = request }, request
;;

let receive_word_index t (r : word_index_request) words =
  let controller = Option.bind r.owner ~f:(Session.find (session t)) in
  if t.exited || not (Option.exists controller ~f:(fun controller ->
      Controller.Document_id.equal r.document (Controller.document_id controller))) then t else
  let t = Option.value_map r.owner ~default:t ~f:(fun id ->
    if Option.exists (Map.find t.completion_words id) ~f:(fun cached ->
        Controller.Document_id.equal cached.document r.document && cached.serial > r.request.token.request)
    then t else
      { t with completion_words = Map.set t.completion_words ~key:id
          ~data:{ document = r.document; words; serial = r.request.token.request } }) in
  match t.completion with
  | Some c when completion_current t c && not c.installed
      && Controller.Document_id.equal c.document r.document
      && Option.equal Buffer_id.equal c.owner r.owner
      && Completion.Token.equal c.token r.request.token
      && c.base_cursor = r.request.cursor && phys_equal c.base r.text ->
    { t with word_index_request = None
    ; completion = Some { c with model = Completion.receive_words c.model r.request words } }
  | _ -> t
;;

let snippet_insertion_available t =
  let editor = Controller.editor t.controller in
  has_document t
  && Controller.Kind.equal (Controller.kind t.controller) File
  && Mode.equal (Editor.mode editor) Normal
  && List.is_empty (Editor.block_insert_points editor)
  && not (Host.pasting t.host)
;;

let insert_demo_snippet t =
  if not (snippet_insertion_available t) then t else
  let controller, _, _ = Controller.dispatch (Controller.cancel_pending t.controller)
      [ Editor (Enter_insert Before_cursor) ] in
  let editor = Controller.editor controller in
  let text = Editor.text editor and cursor = Editor.cursor editor in
  let serial = t.completion_serial + 1 in
  let token = { Completion.Token.resource = Option.value (Editor.path editor) ~default:""
    ; generation = 0; revision = Editor.revision editor; request = serial } in
  (* A single local candidate, without buffer words or a provider request. Keep
     the real planning/install/accept handoff, including its insert undo group. *)
  match Completion.start ~token ~text ~cursor
      ~words:(Completion.Buffer_words.create Text_buffer.empty) ~limit:1 () with
  | None -> t
  | Some (model, request) ->
    let template = Snippet.parse "assign ${1:signal} = ${2:value};\n// mirror: $1\n$0"
      |> Or_error.ok_exn in
    let expanded = Snippet.text template in
    let candidate : Completion.Candidate.t =
      { id = "development.insert-demo-snippet"; source = Lsp "development"
      ; label = "Insert demo snippet"; detail = None
      (* Match the existing prefix, but insert at [i]'s anchor without replacing it. *)
      ; filter_text = Text_buffer.slice text ~pos:request.fallback_start
          ~len:(cursor - request.fallback_start)
      ; sort_text = ""; primary = { start = cursor; stop = cursor; text = expanded }
      ; additional = []; cursor = String.length expanded; snippet = Some template } in
    let model = Completion.receive model
        { token; source = "development"; candidates = [candidate]; incomplete = false } in
    let t = { t with controller; completion_serial = serial
      ; completion = Some { model; token; owner = Session.context_id t.session
          ; document = Controller.document_id controller; installed = false
          ; metadata = String.Map.empty; resolving = None; base = text; base_cursor = cursor
          ; prefer_local_snippets = true; snippet_base = None } } in
    accept_completion (cycle_completion t Next)
;;

let prefs t = t.prefs
let bare_prefs t = t.bare_prefs
let workspace_prefs t = t.workspace_prefs
let hotkey_hints t = t.hotkey_hints
let mouse_reporting t = t.mouse_reporting
let cancel_editor_divider_drag t =
  if Option.is_none t.editor_divider_drag then t else { t with editor_divider_drag = None }
;;

let with_mouse_reporting t ~enabled =
  { t with
    mouse_reporting = Some enabled
  ; editor_divider_drag = (if enabled then t.editor_divider_drag else None)
  }
;;
let toggle_mouse t =
  match mouse_reporting t with
  | None -> t
  | Some enabled -> with_mouse_reporting t ~enabled:(not enabled)
;;
let buffer_presentation t = t.buffer_presentation
let presentation t = t.presentation
let zen t = Presentation.equal t.presentation Zen
let bare t = Presentation.equal t.presentation Bare
let suppress_workspace t = Presentation.suppress_workspace t.presentation
let leave_bare t = if bare t then { t with presentation = Workspace; rows = None } else t
let views t = t.views
let map_view t key ~f = { t with views = View_registry.map t.views key ~f }
let hide_initial_silver_overview t =
  { t with views = View_registry.set_placement t.views Silver_overview_tile.id Hidden }
;;

(* The session's file buffers for a view's context ([View_registry.Context]), by id,
   the active one's latest state included. *)
let context_files t =
  let session = session t in
  List.filter_map (Open_buffers.of_session session)
    ~f:(fun ({ id; label; modified; missing; active = _ } : Open_buffers.t) ->
      Option.bind (Session.find session id) ~f:(fun controller ->
        Option.map (Editor.path (Controller.editor controller)) ~f:(fun path ->
          id, { View_registry.Context.File.path; label; dirty = modified; missing })))
;;

let tile_hidden t tile = List.mem t.hidden_tiles tile ~equal:equal_hidden_tile
let view_hidden t id = tile_hidden t (View id)
let editor_hidden t id ~secondary = tile_hidden t (Editor (id, secondary))
let reveal_tile t tile =
  { t with hidden_tiles = List.filter t.hidden_tiles ~f:(fun hidden ->
      not (equal_hidden_tile tile hidden)) }
;;
let directory_hidden t =
  Option.exists (Session.directory_buffer t.session) ~f:(fun d -> tile_hidden t (Directory d.id))
;;

let view_visible t id =
  not (view_hidden t id)
  && Option.exists (View_registry.placement t.views id) ~f:(fun placement ->
    not (View_registry.Placement.equal placement Hidden))
;;

let split t = t.split
let view_title t id = (Host.spec t.host id).title

let tab_entries t =
  Tab_strip.entries t.tabs
    ~files:(List.map (Session.buffers t.session) ~f:fst)
    ~views:(View_registry.tabs t.views)
;;

(* The active view tab, while it is still placed as a tab. *)
let active_tab_view t =
  Option.filter (Tab_strip.active t.tabs) ~f:(fun id ->
    Option.exists (View_registry.placement t.views id) ~f:(fun placement ->
      View_registry.Placement.equal placement Tab))
;;

(* Hiding the active major tile does not select a different tab or bring a
   different file/directory to the foreground. The empty major slot is valid. *)
let major_visible t =
  match active_tab_view t with
  | Some id when not (bare t) -> not (view_hidden t id)
  | _ ->
    if Option.is_some (Session.input_directory t.session)
       && (Option.is_none (Session.active_id t.session)
           || Option.exists (Session.directory_presentation t.session) ~f:(fun p ->
                Poly.equal p.placement Major))
    then not (directory_hidden t)
    else Option.exists (Session.active_id t.session) ~f:(fun id ->
      not (editor_hidden t id ~secondary:(Session.active_editor_secondary t.session)))
;;

let active_tab t : Tab_strip.Entry.t option =
  match active_tab_view t with
  | Some id -> Some (View id)
  | None -> Option.map (Session.active_id t.session) ~f:(fun id -> Tab_strip.Entry.File id)
;;

(* Show the session's active file tab (or directory) instead of a view tab. *)
let file_tab t = { t with tabs = Tab_strip.activate t.tabs None }

let tab_label t id = Option.value (View_registry.label t.views id) ~default:(view_title t id)

let tab_item_entries t =
  let files = Open_buffers.of_session (session t) in
  let active_view = active_tab_view t in
  List.filter_map (tab_entries t) ~f:(function
    | (File id as entry) ->
      List.find files ~f:(fun file -> Buffer_id.equal file.id id)
      |> Option.map ~f:(fun file ->
        let item = Tab_strip.Item.of_file file in
        entry, { item with active = item.active && Option.is_none active_view })
    | (View id as entry) ->
      Some (entry,
        { Tab_strip.Item.label = tab_label t id
        ; active = Option.exists active_view ~f:(View_id.equal id)
        ; modified = false
        ; missing = false
        }))
;;

let tab_items t = List.map (tab_item_entries t) ~f:snd

(* Problems and history are always installed (see [create]). *)
let problems_tile t = Option.value_exn (View_registry.find t.views Problems_tile.key)
let history_tile t = Option.value_exn (View_registry.find t.views History_tile.key)
let report t = View_registry.find t.views Report_tile.key
let problems_visible t = view_visible t Problems_tile.id
let problems_current_document t = Problems_tile.current_document (problems_tile t)
let report_visible t = view_visible t Report_tile.id
let history_visible t = view_visible t History_tile.id
let palette t = t.palette
let help t = t.help
let confirm t = t.confirm
let prompt t = t.prompt
let popup t = t.popup
let file_picker t = t.file_picker
let file_picker_visible_stamp t = Option.map t.file_picker ~f:File_picker_tile.visible_stamp
let content_picker t = t.content_picker
let take_content_requests t = { t with content_requests = [] }, List.rev t.content_requests
let line_picker t = t.line_picker
let line_picker_generation t = t.line_generation

let take_file_requests t = { t with file_requests = [] }, List.rev t.file_requests
let take_vcs_jobs t = { t with jobs = [] }, List.rev t.jobs
;;
let wheel_scroll t =
  Option.bind (viewport_owner t.session) ~f:(Map.find t.wheel_scrolls)
;;

let scroll t = Option.value (wheel_scroll t) ~default:t.scroll

let message t =
  let feedback = Controller.feedback t.controller in
  let count = Problems.count feedback in
  let presented = Cobalt_error.Error.presented_problem feedback in
  let notification = Cobalt_error.Error.notification feedback in
  if bare t then
    Option.map notification ~f:(fun notification ->
      let kind = match notification.severity with
        | Hint | Info -> Message.Info | Warning -> Warning | Error -> Error in
      { Message.kind; text = notification.text })
  else match presented, notification with
  | Some _, Some notification ->
    let kind =
      match notification.severity with
      | Hint | Info -> Message.Info
      | Warning -> Warning
      | Error -> Error
    in
    let text =
      if count > 1
      then sprintf "[%d problems] %s" count notification.text
      else notification.text
    in
    Some { Message.kind; text }
  | _ ->
    let indicator =
      sprintf "[%d %s: Space v e]" count (if count = 1 then "problem" else "problems")
    in
    (match notification with
     | None when count = 0 -> None
     | None -> Some { Message.kind = Warning; text = indicator }
     | Some notification ->
       let kind =
         match notification.severity with
         | Hint | Info -> Message.Info
         | Warning -> Warning
         | Error -> Error
       in
       let text =
         if count = 0 then notification.text else indicator ^ " " ^ notification.text
       in
       Some { Message.kind; text })
;;

let pasting t = Host.pasting t.host || Option.is_some t.terminal_paste

let cancel_paste t =
  { t with host = Host.cancel_paste t.host; paste_buffer = None; terminal_paste = None }
;;

let take_clipboard t =
  let session, text = Session.take_clipboard (session t) in
  let controller = Option.value (Session.active_controller session) ~default:t.controller in
  { t with session; controller }, text
;;

let take_source_requests t =
  if not t.source_attached
  then (
    let session, _ = Session.take_saved (session t) in
    let session, _ = Session.take_directory_changes session in
    let session, _ = Session.take_closed session in
    let session, _ = Session.take_source_changes session in
    let controller = Option.value (Session.active_controller session) ~default:t.controller in
    { t with session; controller; source_commands = []; saves_signalled = 0; changes_signalled = 0 }, [])
  else (
    let session, saved = Session.take_saved (session t) in
    let session, _ = Session.take_directory_changes session in
    let session, closed = Session.take_closed session in
    let session, changes = Session.take_source_changes session in
    let sent_revisions, document = List.fold changes ~init:(t.sent_revisions, []) ~f:(fun (sent, requests) (id, current) ->
      match current with
      | None -> Map.remove sent id, requests
      | Some (generation, controller) ->
        let editor = Controller.editor controller in
        let previous = Map.find sent id in
        let sent = Map.set sent ~key:id ~data:(generation, Editor.revision editor) in
        match Editor.path editor with
        | None -> sent, requests
        | Some resource ->
          let same_lifetime = Option.exists previous ~f:(fun (old, _) -> old = generation) in
          let opened = if not same_lifetime then [ Cobalt_error.Source_request.Document_opened { resource; generation } ] else [] in
          let changed = if Option.equal Poly.equal previous (Some (generation, Editor.revision editor)) then [] else
            [ Cobalt_error.Source_request.Document_changed { resource; text = Text_buffer.to_string (Editor.text editor); revision = Editor.revision editor } ] in
          sent, List.rev_append (opened @ changed) requests) in
    let document = List.rev document in
    let saves = List.map saved ~f:(fun { Controller.Saved.path; revision } -> Cobalt_error.Source_request.Document_saved { resource = path; revision }) in
    let closes = List.map closed ~f:(fun resource -> Cobalt_error.Source_request.Document_closed { resource }) in
    let controller = Option.value (Session.active_controller session) ~default:t.controller in
    ( { t with session; controller; sent_revisions; source_commands = []; saves_signalled = 0; changes_signalled = 0 }
    , closes @ document @ saves @ List.rev t.source_commands ))
;;

let exited t = t.exited
let animation t = if bare t then Animation.create ~enabled:false else t.animation

let tab_rect ?(buffers_in_status = false) t ~(allocation : Geometry.Rect.t) =
  if not buffers_in_status && not t.hide_tabs
     && not (Option.is_some (Session.input_directory t.session)
       && Option.exists (Session.directory_presentation t.session) ~f:(fun p -> Poly.equal p.placement Side))
     && List.length (tab_entries t) > 1
     && not (suppress_workspace t) && allocation.width > 0 && allocation.height >= 3
  then Some { allocation with height = 1 }
  else None
;;

let directory_rect ?(buffers_in_status = false) t ~(allocation : Geometry.Rect.t) =
  let allocation = match tab_rect ~buffers_in_status t ~allocation with None -> allocation | Some _ ->
    { allocation with y = allocation.y + 1; height = allocation.height - 1 } in
  if not (bare t) && Option.is_some (Session.input_directory t.session) && Option.is_none (active_tab_view t)
     && allocation.height >= 2 && allocation.width > 0
  then Some { allocation with height = 1 } else None
;;

let geometry_in ?(buffers_in_status = false) ?split_tabs t ~allocation ~reserve_status_row =
  let below (rect : Geometry.Rect.t) rows =
    { rect with y = rect.y + rows; height = Int.max 0 (rect.height - rows) } in
  let header = directory_rect ~buffers_in_status t ~allocation in
  let allocation = match split_tabs with
    | Some tabs -> below allocation (if tabs then 2 else 1)
    | None ->
      let allocation = if Option.is_some (tab_rect ~buffers_in_status t ~allocation)
        then below allocation 1 else allocation in
      if Option.is_some header then below allocation 1 else allocation in
  Geometry.compute_in
    ~decorated:(not (bare t))
    (if bare t then { t.prefs with centered = false; offset = 0; left_padding = 0; line_numbers = t.bare_prefs.line_numbers }
     else if Option.is_some (Session.input_directory t.session) then
       if Option.exists (Session.directory_presentation t.session) ~f:(fun p -> Poly.equal p.placement Side)
       then { t.prefs with line_numbers = Absolute; centered = false; left_padding = 0 }
       else { t.prefs with line_numbers = Absolute }
     else t.prefs)
    ~allocation
    ~reserve_status_row
    ~line_count:(Text_buffer.line_count (Editor.text (Controller.editor t.controller)))
;;

let editor_companion t ~width ~height =
  (* Zen hides persistent workspace furniture, but this is part of the active
     editing flow, like the VCS tab itself. Only Bare suppresses it entirely. *)
  if bare t || Option.is_some (active_tab_view t)
     || Option.is_some (Session.input_directory t.session) || width < 80 || height < 8
  then None
  else Option.bind (Editor.path (Controller.editor t.controller)) ~f:(fun path ->
    Option.filter (View_registry.editor_companion t.views ~path) ~f:(fun id -> not (view_hidden t id)))
;;

let workspace t ~width ~height =
  let prefs = t.workspace_prefs in
  let companion = editor_companion t ~width ~height in
  let is_companion id = Option.exists companion ~f:(View_id.equal id) in
  let minors = if suppress_workspace t then [] else
    List.filter (View_registry.band t.views) ~f:(fun id -> not (is_companion id || view_hidden t id)) in
  let status_visible = prefs.status_visible && not (suppress_workspace t) && not (view_hidden t status_id) in
  Workspace.allocate
    ~document_visible:(major_visible t)
    ~minors
    ?split:(if suppress_workspace t then None
      else Option.bind (View_registry.split t.views) ~f:(fun id ->
        Option.some_if (not (is_companion id || view_hidden t id)) (id, t.split)))
    ?editors:(if suppress_workspace t || Option.is_some (active_tab_view t)
                  || Option.exists (Session.directory_presentation t.session) ~f:(fun p ->
                       Poly.equal p.placement Major && Option.is_some (Session.input_directory t.session))
       then None else Option.bind (Session.editor_split t.session) ~f:(fun split ->
          Option.some_if (not (editor_hidden t split.other ~secondary:(not split.active_secondary)))
           (split.active_secondary, t.editor_split_side, t.editor_split_share)))
    ?side:(match companion with
      | Some id -> Some (id, Int.clamp_exn (width * 2 / 5) ~min:30 ~max:60)
      | None -> Option.bind (Session.directory_presentation t.session) ~f:(fun p ->
        Option.some_if (Poly.equal p.placement Side && not (suppress_workspace t)
                        && not (directory_hidden t) && Option.is_some (Session.active_id t.session))
          (directory_id, t.directory_size)))
    { prefs with status_visible }
    ~allocation:{ Geometry.Rect.x = 0; y = 0; width; height }
;;

let visible_editor_pair t ~width ~height =
  let w = workspace t ~width ~height in
  Option.bind w.second_editor ~f:(fun other ->
    let active = w.document.rect in
    if active.width = 0 then None
    else if active.x < other.x then Some (active, other) else Some (other, active))
;;

let resize_editor_pair t ~(left : Geometry.Rect.t) ~(right : Geometry.Rect.t) ~column =
  let available = left.width + right.width in
  let minimum = Workspace.min_document_width in
  let left_width = Int.clamp_exn column ~min:(left.x + minimum)
    ~max:(left.x + available - minimum) - left.x in
  if left_width = left.width then t
  else
    let secondary = match t.editor_split_side with
      | Left -> left_width
      | Right -> available - left_width in
    { t with editor_split_share = Workspace.Editor_split.share ~secondary ~available; rows = None }
;;

let resize_editor_divider t ~width ~height ~column =
  Option.value_map (visible_editor_pair t ~width ~height) ~default:t
    ~f:(fun (left, right) -> resize_editor_pair t ~left ~right ~column)
;;

let buffers_in_status_in t (workspace : Workspace.t) =
  View_command.Buffer_presentation.equal t.buffer_presentation Status_rows
  && Option.exists workspace.status ~f:(fun pane ->
    let content = (Tile_shell.layout Tile_shell.Policy.status pane.rect).content in
    content.width > 0 && content.height > 0)
;;

let buffers_in_status t ~width ~height = buffers_in_status_in t (workspace t ~width ~height)

let workspace_tab_rect t (workspace : Workspace.t) =
  let allocation = workspace.document.rect in
  let allocation = Option.value_map workspace.second_editor ~default:allocation ~f:(fun other ->
    let x = Int.min allocation.x other.x in
    { allocation with x; width = Int.max (allocation.x + allocation.width) (other.x + other.width) - x }) in
  (* When the sidebar owns input, the strip still belongs to the file surface. *)
  let t = if Option.exists (Session.directory_presentation t.session) ~f:(fun p -> Poly.equal p.placement Side)
    then { t with session = Session.surface t.session ~directory:false } else t in
  if allocation.width = 0 || allocation.height = 0 then None
  else tab_rect ~buffers_in_status:(buffers_in_status_in t workspace) t ~allocation
;;

let split_tabs t (workspace : Workspace.t) =
  Option.map workspace.second_editor ~f:(fun _ -> Option.is_some (workspace_tab_rect t workspace))
;;

(* The active view tab's shell: the editor area below the tab strip, above any
   compact feedback row, like the document it covers. *)
let tab_view_layout t (workspace : Workspace.t) =
  let allocation = workspace.document.rect in
  let allocation =
    match tab_rect ~buffers_in_status:(buffers_in_status_in t workspace) t ~allocation with
    | None -> allocation
    | Some _ -> { allocation with y = allocation.y + 1; height = allocation.height - 1 }
  in
  let feedback = if workspace.reserve_status_row then 1 else 0 in
  let rect = { allocation with height = allocation.height - feedback } in
  Option.some_if (rect.width > 0 && rect.height > 0)
    (Tile_shell.layout Tile_shell.Policy.minor rect)
;;

let palette_placement ~width ~height =
  Floating.layout
    ~bounds:{ Geometry.Rect.x = 0; y = 0; width; height }
    ~preferred:{ width = 80; height = 14 }
    ~minimum:{ width = 14; height = 4 }
    ~policy:{ Tile_shell.Policy.minor with min_content_height = 2 }
;;

let palette_layout t ~width ~height =
  Option.bind t.palette ~f:(fun _ -> palette_placement ~width ~height)
;;

let terminal_layout t ~width ~height =
  if t.terminal_visible then Terminal_tile.placement_with_preferred ~preferred:t.terminal_preferred ~width ~height else None
;;

let theme_picker_layout t ~width ~height =
  Option.bind t.theme_picker ~f:(fun _ -> palette_placement ~width ~height)
;;

let snippet_picker_layout t ~width ~height =
  Option.bind t.snippet_picker ~f:(fun _ -> palette_placement ~width ~height)
;;

let hover_layout t ~width ~height =
  Option.bind t.hover ~f:(fun _ -> palette_placement ~width ~height)
;;
let waveform_layout t ~width ~height =
  Option.bind t.waveform ~f:(fun _ ->
    Floating.layout ~bounds:{ Geometry.Rect.x = 0; y = 0; width; height }
      ~preferred:{ width = Int.max 60 (width - 4); height = Int.max 10 (height - 4) }
      ~minimum:{ width = 20; height = 6 }
      ~policy:{ Tile_shell.Policy.minor with min_content_height = 4 })
;;
let destinations_layout t ~width ~height =
  Option.bind t.destinations ~f:(fun _ -> palette_placement ~width ~height)
;;
let instances_layout t ~width ~height =
  Option.bind t.instances ~f:(fun _ -> palette_placement ~width ~height)
;;

let picker_placement ~width ~height =
  Floating.layout
    ~bounds:{ Geometry.Rect.x = 0; y = 0; width; height }
    ~preferred:{ width = 80; height = 14 }
    ~minimum:{ width = 14; height = 5 }
    ~policy:{ Tile_shell.Policy.minor with min_content_height = 3 }
;;

let file_picker_layout t ~width ~height =
  Option.bind t.file_picker ~f:(fun _ ->
    Floating.place
      ~bounds:{ Geometry.Rect.x = 0; y = 0; width; height }
      ~preferred:{ width = (if width >= 104 then 175 else 80); height = 40 }
      ~minimum:{ width = 14; height = 5 }
    |> Option.map ~f:(fun rect ->
      let top_margin = if height - rect.height >= 2 then 1 else 0 in
      let rect = { rect with y = Int.max top_margin (rect.y - 2) } in
      Tile_shell.layout { Tile_shell.Policy.minor with min_content_height = 3 } rect))
;;

let line_picker_layout t ~width ~height =
  Option.bind t.line_picker ~f:(fun _ -> picker_placement ~width ~height)
;;

let content_picker_layout t ~width ~height =
  Option.bind t.content_picker ~f:(fun _ -> picker_placement ~width ~height)
;;

let help_placement help ~width ~height =
  Floating.layout
    ~bounds:{ Geometry.Rect.x = 0; y = 0; width; height }
    ~preferred:(Help_tile.preferred_size help)
    ~minimum:{ width = 14; height = 3 }
    ~policy:{ Tile_shell.Policy.minor with min_content_height = 1 }
;;

let help_layout t ~width ~height =
  Option.bind t.help ~f:(fun help -> help_placement help ~width ~height)
;;

let ask_placement ~preferred ~(minimum : Floating.Size.t) ~width ~height =
  Floating.layout
    ~bounds:{ Geometry.Rect.x = 0; y = 0; width; height }
    ~preferred
    ~minimum
    ~policy:{ Tile_shell.Policy.minor with min_content_height = minimum.height - 2 }
;;

let confirm_placement confirm ~width ~height =
  ask_placement ~preferred:(Confirm_tile.preferred_size confirm) ~minimum:Confirm_tile.minimum
    ~width ~height
;;

let prompt_placement ~width ~height =
  ask_placement ~preferred:Prompt_tile.preferred_size ~minimum:Prompt_tile.minimum ~width ~height
;;

let popup_placement popup ~width ~height =
  ask_placement ~preferred:(Popup_tile.preferred_size popup ~screen:width)
    ~minimum:Popup_tile.minimum
    ~width ~height
;;

let popup_layout t ~width ~height =
  Option.bind t.popup ~f:(fun popup -> popup_placement popup ~width ~height)
;;

let confirm_layout t ~width ~height =
  Option.bind t.confirm ~f:(fun confirm -> confirm_placement confirm ~width ~height)
;;

let prompt_layout t ~width ~height =
  Option.bind t.prompt ~f:(fun _ -> prompt_placement ~width ~height)
;;

let effective_floating floating t ~width ~height =
  match floating with
  | Some _ -> floating
  | None when Option.is_some t.palette -> Some (Palette_tile.id, palette_layout t ~width ~height)
  | None when Option.is_some t.waveform -> Some (Waveform_tile.id, waveform_layout t ~width ~height)
  | None when Option.is_some t.hover -> Some (Hover_tile.id, hover_layout t ~width ~height)
  | None when Option.is_some t.destinations -> Some (Destination_picker_tile.id, destinations_layout t ~width ~height)
  | None when Option.is_some t.instances -> Some (Instance_picker_tile.id, instances_layout t ~width ~height)
  | None when t.terminal_visible ->
    Some (Terminal_tile.id, terminal_layout t ~width ~height)
  | None when Option.is_some t.theme_picker ->
    Some (Theme_picker_tile.id, theme_picker_layout t ~width ~height)
  | None when Option.is_some t.snippet_picker ->
    Some (Snippet_picker_tile.id, snippet_picker_layout t ~width ~height)
  | None ->
    (match t.content_picker with
     | Some _ -> Some (Content_picker_tile.id, content_picker_layout t ~width ~height)
     | None -> match t.line_picker, t.file_picker with
       | Some _, _ -> Some (Line_picker_tile.id, line_picker_layout t ~width ~height)
       | None, Some _ -> Some (File_picker_tile.id, file_picker_layout t ~width ~height)
       | None, None ->
         (* Help may cover the popup it describes. *)
         (match t.help, t.confirm, t.prompt, t.popup with
          | Some _, _, _, _ -> Some (Help_tile.id, help_layout t ~width ~height)
          | None, Some _, _, _ -> Some (Confirm_tile.id, confirm_layout t ~width ~height)
          | None, None, Some _, _ -> Some (Prompt_tile.id, prompt_layout t ~width ~height)
          | None, None, None, Some _ -> Some (Popup_tile.id, popup_layout t ~width ~height)
          | None, None, None, None -> None))
;;

(* A supplied floating identity overrides its tiled placement, including when
   resize makes its layout unavailable. Otherwise resolve the live palette. A view
   tab has a layout only while active; a split or band view, while allocated. *)
let view_layout_in ?floating t (workspace : Workspace.t) id =
  if View_id.equal id document_id || view_hidden t id
  then None
  else match floating with
  | Some (floating_id, layout) when View_id.equal id floating_id -> layout
  | _ ->
    if View_id.equal id status_id
    then Option.map workspace.status ~f:(fun pane ->
      Tile_shell.layout Tile_shell.Policy.status pane.rect)
    else if not (bare t) && Option.exists (active_tab_view t) ~f:(View_id.equal id)
    then tab_view_layout t workspace
    else
      Option.map (Workspace.minor workspace id) ~f:(fun pane ->
        Tile_shell.layout Tile_shell.Policy.minor pane.rect)
;;

let view_layout ?floating t ~width ~height id =
  let floating = effective_floating floating t ~width ~height in
  view_layout_in ?floating t (workspace t ~width ~height) id
;;

let view_available ?floating t ~width ~height =
  let floating = effective_floating floating t ~width ~height in
  let workspace = workspace t ~width ~height in
  fun id ->
    View_id.equal id document_id
    || Option.is_some (view_layout_in ?floating t workspace id)
;;

let available t ~width ~height = view_available t ~width ~height

let side_layout t ~width ~height = view_layout t ~width ~height directory_id

let input_allocation t ~width ~height =
  let w = workspace t ~width ~height in
  match Session.input_directory t.session, side_layout t ~width ~height with
  | Some _, Some layout -> layout.content, false, None
  | _ -> w.document.rect, w.reserve_status_row, split_tabs t w
;;

let focused_view ?floating t ~width ~height =
  Host.focused t.host ~available:(view_available ?floating t ~width ~height)

let cursor_owner ?floating t ~width ~height =
  Option.filter (Host.cursor_owner t.host ~available:(view_available ?floating t ~width ~height))
    ~f:(fun id -> not (View_id.equal id document_id) || major_visible t)
;;

(* The active file buffer while it has the editor area's input: the document is
   focused and shows it (no view tab, no input directory, no float or view). *)
let input_buffer t ~width ~height =
  if View_id.equal (focused_view t ~width ~height) document_id
     && major_visible t
     && Option.is_none (active_tab_view t)
     && Option.is_none (Session.input_directory t.session)
  then Session.active_id t.session
  else None
;;

(* What a view may know when it performs an action ([View_registry.Context]): the
   session's file buffers, the active one's latest state included, and the one the
   user is in, computed only if the view asks. *)
let view_context t ~width ~height =
  let files = lazy (context_files t) in
  View_registry.Context.create
    ~active:(fun () ->
      Option.bind (input_buffer t ~width ~height) ~f:(fun id ->
        List.Assoc.find (Lazy.force files) id ~equal:Buffer_id.equal))
    (fun () -> List.map (Lazy.force files) ~f:snd)
;;

let saved_viewport scrolls id =
  Option.value (Option.bind id ~f:(Map.find scrolls)) ~default:(Scroll.zero, None)
;;

let surface t ~directory =
  let session = Session.surface (session t) ~directory in
  let id = viewport_owner session in
  let scroll, rows = if Option.equal Pane_buffer.equal id (viewport_owner t.session)
    then t.scroll, t.rows else saved_viewport t.scrolls id in
  { t with session; controller = Option.value (Session.active_controller session) ~default:t.controller
    ; scroll; rows; hide_tabs = directory
    ; tabs = (if directory then Tab_strip.activate t.tabs None else t.tabs)
    ; prefs = (if directory then { t.prefs with centered = false; left_padding = 0 } else t.prefs) }
;;

let other_editor_surface t =
  let session = Session.other_editor_surface (session t) in
  let scroll, rows = saved_viewport t.scrolls (viewport_owner session) in
  let controller = Option.value_exn (Session.active_controller session) in
  { t with session; controller; scroll; rows }
;;

let problems_focused t ~width ~height =
  View_id.equal (focused_view t ~width ~height) Problems_tile.id
;;

let minor_layout t ~width ~height id =
  if View_id.equal id status_id || View_id.equal id document_id
  then None
  else view_layout_in t (workspace t ~width ~height) id
;;

let github_actions_visible t ~width ~height =
  not t.exited && has_document t && view_visible t Github_actions_view.id
  && View_registry.installed t.views Github_actions_view.id
  && Option.exists (minor_layout t ~width ~height Github_actions_view.id)
       ~f:(fun layout ->
         let content = layout.content in
         content.width > 0 && content.height > 0
         && not (Option.exists (effective_floating None t ~width ~height) ~f:(fun (_, overlay) ->
           Option.exists overlay ~f:(fun overlay ->
             let outer = overlay.outer in
             outer.x <= content.x && outer.y <= content.y
             && outer.x + outer.width >= content.x + content.width
             && outer.y + outer.height >= content.y + content.height))))
;;

let silver_stage_spinner_visible t ~width ~height =
  not t.exited && has_document t && view_visible t Silver_stage_tile.id
  && Option.exists (View_registry.find t.views Silver_stage_tile.key) ~f:(fun stage ->
    Option.exists (minor_layout t ~width ~height Silver_stage_tile.id) ~f:(fun layout ->
      let content = layout.content in
      let floating = effective_floating None t ~width ~height in
      let focused = View_id.equal (focused_view ?floating t ~width ~height) Silver_stage_tile.id in
      let covered ~column ~row =
        Option.exists floating ~f:(fun (_, layout) ->
          Option.exists layout ~f:(fun layout ->
            let outer = layout.outer in
            let x = content.x + column and y = content.y + row in
            x >= outer.x && x < outer.x + outer.width
            && y >= outer.y && y < outer.y + outer.height))
      in
      Silver_stage_tile.spinner_visible stage ~focused ~rows:content.height
        ~width:content.width ~covered))
;;

(* A minor view's content viewport: what it scrolls by and wraps to. *)
let minor_rows t ~width ~height id =
  Option.value_map (view_layout t ~width ~height id) ~default:1
    ~f:(fun layout -> Int.max 1 layout.content.height)
;;

let minor_width t ~width ~height id =
  Option.value_map (view_layout t ~width ~height id) ~default:width
    ~f:(fun layout -> layout.content.width)
;;

let path t = Editor.path (Controller.editor t.controller)
let document t = Problems_tile.document (problems_tile t) (Controller.editor t.controller)

let fitted_problems t ~width ~height =
  Problems_tile.fit (problems_tile t) (Controller.feedback t.controller) ~document:(document t)
    ~rows:(minor_rows t ~width ~height Problems_tile.id)
    ~width:(minor_width t ~width ~height Problems_tile.id)
;;

let problem_navigation t ~width ~height =
  Problems_tile.selection (fitted_problems t ~width ~height)
;;

let selected_problem t ~width ~height =
  Problems_tile.selected (problems_tile t) (Controller.feedback t.controller) ~document:(document t)
    ~rows:(minor_rows t ~width ~height Problems_tile.id)
;;

(* A registered view's open read-only text, if any. *)
let text_view t id = View_registry.text_view t.views id

(* Where minor view [id]'s adapter wants the cursor in its [content] area. The palette
   puts a bar after its query; a view with open read-only text puts a block on its text
   cursor; others want none. *)
let cursor_intent t id ~(content : Geometry.Rect.t) : Cobalt_tile.Cursor.t option =
  if View_id.equal id Theme_picker_tile.id
  then Option.map t.theme_picker ~f:(Theme_picker_tile.cursor ~width:content.width)
  else if View_id.equal id Snippet_picker_tile.id
  then Option.map t.snippet_picker ~f:(Snippet_picker_tile.cursor ~width:content.width)
  else if View_id.equal id Destination_picker_tile.id
  then Option.map t.destinations ~f:(Destination_picker_tile.cursor ~width:content.width)
  else if View_id.equal id Instance_picker_tile.id
  then Option.map t.instances ~f:(Instance_picker_tile.cursor ~width:content.width)
  else if View_id.equal id Palette_tile.id
  then Option.map t.palette ~f:(Palette_tile.cursor ~width:content.width)
  else if View_id.equal id File_picker_tile.id
  then Option.map t.file_picker ~f:(File_picker_tile.cursor ~width:content.width)
  else if View_id.equal id Line_picker_tile.id
  then Option.map t.line_picker ~f:(Line_picker_tile.cursor ~width:content.width)
  else if View_id.equal id Content_picker_tile.id
  then Option.map t.content_picker ~f:(Content_picker_tile.cursor ~width:content.width)
  else if View_id.equal id Prompt_tile.id
  then Option.map t.prompt ~f:(Prompt_tile.cursor ~width:content.width)
  else
    Option.map (text_view t id) ~f:(fun view ->
      (* The view's own text area within its content, else all of it. *)
      let area =
        Option.value
          (View_registry.text_area t.views id ~rows:content.height ~width:content.width)
          ~default:{ Geometry.Rect.x = 0; y = 0; width = content.width; height = content.height }
      in
      let view = Cobalt_tile.Text_view.fit view ~width:area.width ~rows:area.height in
      let row, column = Cobalt_tile.Text_view.cursor_cell view ~width:area.width in
      { Cobalt_tile.Cursor.row = area.y + row - Cobalt_tile.Text_view.top view
      ; column = area.x + column
      ; shape = Block
      })
;;

let supporting_cursor ?floating t ~width ~height =
  match cursor_owner ?floating t ~width ~height with
  | None -> None
  | Some id when View_id.equal id document_id -> None
  | Some id ->
    Option.bind (view_layout ?floating t ~width ~height id) ~f:(fun (layout : Tile_shell.Layout.t) ->
      let content = layout.content in
      Option.bind (cursor_intent t id ~content) ~f:(fun { row; column; shape } ->
        Option.some_if
          (column >= 0 && column < content.width && row >= 0 && row < content.height)
          (content.x + column, content.y + row, shape)))
;;

let problem_details t = Problems_tile.details (problems_tile t)
let problem_detail_top t = Problems_tile.detail_top (problems_tile t)
let capture_notice t = Host.notice t.host

let capture_pending t =
  match Host.pending t.host with
  | [] -> None
  | keys -> Some (String.concat ~sep:" " (List.map keys ~f:Key.to_string_hum))
;;

let ask_origin t =
  List.find_map ~f:Fn.id
    [ Option.map t.confirm ~f:Confirm_tile.origin
    ; Option.map t.prompt ~f:Prompt_tile.origin
    ; Option.map t.popup ~f:Popup_tile.origin
    ]
;;

let is_ask id =
  View_id.equal id Confirm_tile.id
  || View_id.equal id Prompt_tile.id
  || View_id.equal id Popup_tile.id
;;

(* The registered view a float [id] floats over: help's view (through the popup it
   may cover), or a question's. *)
let float_origin t id =
  if View_id.equal id Help_tile.id
  then
    Option.bind t.help ~f:(fun help ->
      let origin = Help_tile.origin help in
      if View_id.equal origin Popup_tile.id then ask_origin t else Some origin)
  else if is_ask id
  then ask_origin t
  else None
;;

(* Close the question float, leaving its view's question pending. *)
let close_ask t =
  let host = Host.invalidate_paste t.host Prompt_tile.id in
  { t with confirm = None; prompt = None; popup = None; host }
;;

let flush_terminal_j t =
  match t.terminal_pending_j with
  | None -> t
  | Some (_, generation) ->
    let live = t.terminal_started && generation = t.terminal_generation
      && (match t.terminal_snapshot with
          | Some s -> Option.is_none s.exited
          | None -> Option.is_none t.terminal_failure) in
    let key : Cobalt_terminal.Model.key =
      { code = Char (Uchar.of_char 'j'); modifiers = Cobalt_terminal.Model.no_modifiers } in
    { t with terminal_pending_j = None
      ; terminal_requests = if live then (t.terminal_number, Key key) :: t.terminal_requests else t.terminal_requests }
;;

let adjust_terminal_size t steps ~width ~height =
  let p = Option.value t.terminal_preferred ~default:(Terminal_tile.default_size ~width ~height) in
  { t with terminal_preferred =
      Some { width = Int.clamp_exn (p.width + (10 * steps)) ~min:20 ~max:1000
      ; height = Int.clamp_exn (p.height + (2 * steps)) ~min:6 ~max:500 } }
;;

let reset_terminal_size t =
  { t with terminal_preferred = None }
;;

(* Close a view's capture-local state (details) when it stops being focused. *)
let leave t id =
  let t = match t.toggle_pending with
    | Some { owner = Editor_owner _; _ } when View_id.equal id document_id ->
      { t with toggle_pending = None }
    | Some { owner = Terminal_owner _; _ } when View_id.equal id Terminal_tile.id ->
      { t with toggle_pending = None }
    | _ -> t in
  let t = { t with host = Host.invalidate_paste t.host id } in
  if View_id.equal id Terminal_tile.id
  then { (flush_terminal_j t) with terminal_visible = false; terminal_prefix = []
    ; terminal_paste = Option.map t.terminal_paste ~f:(fun (_, _, _) -> [], 0, false) }
   else if View_registry.installed t.views id
   then if view_hidden t id then t
     else { t with views = View_registry.leave t.views id }
  else if View_id.equal id Waveform_tile.id
  then { t with waveform = None }
  else if View_id.equal id Theme_picker_tile.id
  then { t with theme_picker = None }
  else if View_id.equal id Snippet_picker_tile.id
  then { t with snippet_picker = None; snippet_picker_snapshot = None }
  else if View_id.equal id Hover_tile.id || View_id.equal id Destination_picker_tile.id
       || View_id.equal id Instance_picker_tile.id
  then dismiss_navigation t
  else if View_id.equal id Palette_tile.id
  then (* Leaving closes the palette and discards its query; nothing runs. *)
     { t with palette = None; palette_origin = None; palette_caller = None; palette_return = None
     ; palette_tile = None
      ; silver_picker = None; silver_connections = None; palette_silver_test = None
      ; palette_silver_stage = None }
  else if View_id.equal id Help_tile.id
  then { t with help = None }
  else if is_ask id
  then (* Leaving a question unanswered withdraws it: nothing runs. *)
    { (close_ask t) with
      views =
        Option.fold (ask_origin t) ~init:t.views ~f:View_registry.withdraw
    }
  else if View_id.equal id File_picker_tile.id
  then (
    Option.iter t.file_picker ~f:(fun picker ->
      File_picker_tile.cancel picker ~release:t.file_picker_release);
     { t with file_picker = None; file_picker_release = (fun () -> ()); split_picker_origin = None })
  else if View_id.equal id Line_picker_tile.id
  then (
    Option.iter t.line_picker ~f:(fun picker -> Line_picker_tile.cancel picker ~release:(fun () -> ()));
    { t with line_picker = None })
  else if View_id.equal id Content_picker_tile.id
  then (
    Option.iter t.content_picker ~f:(fun picker ->
      Content_picker_tile.cancel picker ~release:t.content_picker_release);
    { t with content_picker = None; content_picker_release = (fun () -> ()) })
  else t
;;

(* Every view with state to leave: the registered views, then the floats. *)
let leave_ids t =
  View_registry.ids t.views
  @ [ Waveform_tile.id; Terminal_tile.id; Hover_tile.id; Destination_picker_tile.id; Instance_picker_tile.id ]
  @ [ Snippet_picker_tile.id; Theme_picker_tile.id; Palette_tile.id; File_picker_tile.id; Line_picker_tile.id; Content_picker_tile.id; Help_tile.id
    ; Confirm_tile.id; Prompt_tile.id; Popup_tile.id ]
;;

let hide_terminal t ~width ~height =
  let previous = t.terminal_return in
  let t = leave t Terminal_tile.id in
  let host = Host.return t.host in
  let host = if available t ~width ~height previous then Host.focus host previous else host in
  { t with host; controller = Controller.cancel_pending t.controller }
;;

let terminal_running t =
  t.terminal_started
  && (match t.terminal_snapshot with
      | Some snapshot -> Option.is_none snapshot.exited
      | None -> Option.is_none t.terminal_failure)
;;

let terminal_cwd t =
  match Session.input_directory (session t) with
  | Some directory -> directory.path
  | None ->
    Option.value_map (Editor.path (Controller.editor t.controller))
      ~default:(Session.startup_directory (session t))
      ~f:(fun path -> Filename.dirname (Session.normalize (session t) path))
;;

let start_terminal t (layout : Tile_shell.Layout.t) =
  let rows = layout.content.height and cols = layout.content.width in
  let cwd = Option.value t.terminal_cwd ~default:(terminal_cwd t) in
  { t with terminal_started = true; terminal_snapshot = None; terminal_failure = None
    ; terminal_cwd = Some cwd
    ; terminal_generation = t.terminal_generation + 1
    ; terminal_pending_j = None
    ; terminal_prefix = []; terminal_inspection = None; terminal_size = Some (rows, cols)
    ; terminal_requests = (t.terminal_number, Start { cwd; rows; cols }) :: t.terminal_requests }
;;

let with_external_terminal t = { t with external_terminal_toggles = Some [] }

let with_host_commands t host_commands =
  if phys_equal t.host_commands host_commands then t else { t with host_commands }
;;

let with_hosted_silver_navigation t = { t with hosted_silver_navigation = true }

let silver_test_id = "silver.test"
let silver_stage_open_id = "silver.stage.open"
let silver_stage_toggle_id = "silver.stage.toggle"

let silver_layout_band =
  [ Silver_overview_tile.id; Silver_stage_tile.id; Silver_kickoff_tile.id ]
;;

let silver_layout_id = "layout.silver"
let silver_layout_unavailable = "Layout: Silver unavailable; the Silver adapter is not available in this session"
let silver_layout_available t = List.for_all silver_layout_band ~f:(View_registry.installed t.views)

let layout_entries t =
  let create ~id ~title ~keywords ?available layout =
    Cobalt_palette.Catalog.Entry.create ~id ~title ~keywords ?available
      ~priority_aliases:[ title ] (View (Apply_layout layout))
  in
  let silver_available = silver_layout_available t in
  [ create ~id:silver_layout_id ~title:"Layout: Silver"
      ~keywords:[ "layout silver"; "workspace preset"; "asic" ]
      ~available:(fun context -> silver_available && Mode.equal context.mode Normal) Silver
  ; create ~id:"layout.default" ~title:"Layout: Default"
      ~keywords:[ "layout default"; "workspace preset"; "reset layout" ] Default
  ]
;;

let silver_stage_entries t =
  let installed = View_registry.installed t.views Silver_stage_tile.id in
  let view_entries =
    Cobalt_palette.Catalog.Entry.create ~id:silver_stage_open_id
       ~title:Silver_stage_tile.title
       ~priority_aliases:(if installed then [ "st"; Silver_stage_tile.title; "silver stage checklist" ] else [ "st" ])
       ~keywords:[ "silver stages"; "open stage checklist"; "synth checklist"
                ; "timing checklist"; "routing checklist" ]
      ~available:(fun context -> installed && Mode.equal context.mode Normal)
      (View (Show_view Silver_stage_tile.id))
    :: (if installed then
          [ Cobalt_palette.Catalog.Entry.create_host ~id:silver_stage_toggle_id
              ~title:("Toggle " ^ Silver_stage_tile.title) () ]
        else [])
  in
  view_entries @ List.map Silver_stage_tile.Alias.all ~f:(fun alias ->
    let action = Silver_stage_tile.Snapshot.alias t.silver_stage alias in
    Cobalt_palette.Catalog.Entry.create_host ~id:(Silver_stage_tile.Alias.command_id alias)
      ~title:(Silver_stage_tile.Action.title alias action)
      ~priority_alias:(Silver_stage_tile.Alias.query alias) ~exact_only:true ())
;;

let update_silver_stage ~flow_selected t snapshot =
  let t = map_view t Silver_stage_tile.key ~f:(fun tile ->
    Silver_stage_tile.with_snapshot ~flow_selected tile snapshot)
  in
  { t with silver_stage = snapshot }
;;

let with_silver_stage = update_silver_stage ~flow_selected:false
let with_selected_silver_flow = update_silver_stage ~flow_selected:true

let silver_stage_alias ~matches =
  List.find Silver_stage_tile.Alias.all ~f:matches
;;

let palette_stage_alias t ~matches =
  Option.map (Option.both t.palette_silver_stage (silver_stage_alias ~matches))
    ~f:(fun (snapshot, alias) -> Silver_stage_tile.Snapshot.alias snapshot alias)
;;
let silver_connect_id = "silver.connect"
let silver_test_entry action =
  Cobalt_palette.Catalog.Entry.create_host ~id:silver_test_id
    ~title:(Silver_overview_tile.Test_action.title action) ~priority_alias:"test"
    ~exact_only:(match action with Unavailable _ -> true | _ -> false) ()
;;

let silver_connect_entry =
  Cobalt_palette.Catalog.Entry.create_host ~id:silver_connect_id
    ~title:"Silver: Discover/Connect…" ~aliases:[ "endpoint"; "silver connect" ] ()
;;

let with_silver_connection t ~project_root = { t with silver_project_root = Some project_root }

let silver_reconnect_id = "silver.reconnect-auto"

let silver_reconnect_entry =
  Cobalt_palette.Catalog.Entry.create_host ~id:silver_reconnect_id
    ~title:"Silver: Reconnect (auto)" ~aliases:[ "silver reconnect"; "silver auto" ] ()
;;

let with_silver_auto_connect t ~project_root = { t with silver_auto_root = Some project_root }

let take_silver_auto_connect t =
  match t.silver_auto_requested, t.silver_auto_root with
  | true, Some root -> { t with silver_auto_requested = false }, Some root
  | _ -> t, None
;;

let silver_status t = t.silver_status

let with_silver_status t status =
  if Option.equal Status_field.Silver.equal t.silver_status status then t
  else { t with silver_status = status }
;;

let with_silver_test t action =
  if Silver_overview_tile.Test_action.equal t.silver_test action then t
  else { t with silver_test = action }
;;

let take_host_command_requests t =
  match t.host_command_requests with
  | [] -> t, []
  | requests -> { t with host_command_requests = [] }, List.rev requests
;;

let take_external_terminal_toggles t =
  match t.external_terminal_toggles with
  | Some (_ :: _ as toggles) -> { t with external_terminal_toggles = Some [] }, List.rev toggles
  | Some [] | None -> t, []
;;

let emit_terminal_toggle t ~number toggles =
  if Host.pasting t.host || Option.is_some t.terminal_paste then t
  else
    { t with external_terminal_toggles = Some (number :: toggles)
    ; controller = Controller.cancel_pending t.controller
    }
;;

let toggle_terminal t ~width ~height =
  let t = finalize_completion t in
  match t.external_terminal_toggles with
  | Some toggles -> emit_terminal_toggle t ~number:None toggles
  | None ->
    if t.terminal_visible then hide_terminal t ~width ~height
    else if Host.pasting t.host || Option.is_some t.terminal_paste then t
    else match Terminal_tile.placement_with_preferred ~preferred:t.terminal_preferred ~width ~height with
      | None -> { t with host = Host.with_notice t.host "Tile Term cannot fit; needs at least 20 columns and 6 rows" }
      | Some layout ->
        let previous = focused_view t ~width ~height in
        let t = List.fold (leave_ids t) ~init:t ~f:leave in
         let t = { (reveal_tile t (Terminal t.terminal_number)) with
             terminal_visible = true; terminal_return = previous
          ; host = Host.focus t.host Terminal_tile.id
          ; controller = Controller.cancel_pending t.controller } in
        if t.terminal_started then
          { t with terminal_prefix = []; terminal_inspection =
            if terminal_running t then None else Some (Terminal_tile.inspect t.terminal_snapshot) }
        else start_terminal t layout
;;

let select_terminal t number ~width ~height =
  let t = finalize_completion t in
  if number <= 0 then
    { t with host = Host.with_notice t.host "Tile Term ID must be positive" }
  else match t.external_terminal_toggles with
  | Some toggles -> emit_terminal_toggle t ~number:(Some number) toggles
  | None when Host.pasting t.host || Option.is_some t.terminal_paste -> t
  | None when number = t.terminal_number -> toggle_terminal t ~width ~height
  | None ->
    let t = flush_terminal_j t in
    let t = if t.terminal_visible then hide_terminal t ~width ~height else t in
    let t = load_terminal t number (save_terminal t) in
    toggle_terminal { t with terminal_prefix = [] } ~width ~height
;;

(* Collection is bounded by payload bytes and therefore chunk count: at most one
   chunk per nonempty UTF-8 character, and 1 MiB including the child's optional
   bracket markers. Overflow drops the whole paste. Invalidated pastes keep
   swallowing input until their closing marker. *)
let terminal_paste_limit = (1024 * 1024) - 12

let collect_terminal_paste t text =
  match t.terminal_paste with
  | Some (chunks, bytes, true) when bytes + String.length text <= terminal_paste_limit ->
    if String.is_empty text then t else
      { t with terminal_paste = Some (text :: chunks, bytes + String.length text, true) }
  | Some _ -> { t with terminal_paste = Some ([], 0, false) }
  | None -> t
;;

let inspect_terminal t =
  match t.terminal_inspection with
  | Some _ -> t
  | None -> { t with terminal_inspection = Some (Terminal_tile.inspect t.terminal_snapshot)
                   ; terminal_prefix = [] }
;;

(* Full-fidelity terminal keys reach this adapter in every mode. Only inspection
   converts them to the deliberately smaller generic read-only key vocabulary. *)
let inspection_key (key : Cobalt_terminal.Model.key) =
  let module M = Cobalt_terminal.Model in
  if key.modifiers.alt then None else
  match key.code with
  | Char u when key.modifiers.ctrl ->
    Option.map (Uchar.to_char u) ~f:(fun c -> Key.Ctrl (Char.lowercase c))
  | Char u when Uchar.to_scalar u >= 32 && Uchar.to_scalar u <> 127 -> Some (Key.Char u)
  | Escape -> Some Key.Escape
  | Up -> Some (Key.char 'k') | Down -> Some (Key.char 'j')
  | Left -> Some (Key.char 'h') | Right -> Some (Key.char 'l')
  | Home -> Some (Key.char '0') | End -> Some (Key.char '$')
  | _ -> None
;;

let terminal_key_raw t ~width ~height ~open_palette (key : Cobalt_terminal.Model.key) =
  let module M = Cobalt_terminal.Model in
  let normal = not key.modifiers.alt && match key.code with
    | Char u -> let c = Uchar.to_scalar u in
      c = 0 || (key.modifiers.ctrl && (c = 32 || c = 64))
    | _ -> false in
  match t.terminal_paste with
  | Some _ ->
    (* Never embed terminal control sequences or bracket delimiters in Paste.
       Ordinary Unicode, tabs and line breaks survive; controls are dropped just
       as in editor paste. Modifiers never become key requests in a paste. *)
    let text = if key.modifiers.ctrl then
        (match key.code with
         | Char u -> (match Uchar.to_scalar u with
             | 77 | 109 -> "\r" | 74 | 106 -> "\n" | 73 | 105 -> "\t" | _ -> "")
         | _ -> "")
      else match key.code with
      | Char u ->
        let c = Uchar.to_scalar u in
        if c = 9 || c = 10 || c = 13 || (c >= 32 && not (c >= 127 && c <= 159))
        then Uchar.Utf8.to_string u else ""
      | Enter -> "\n" | Tab -> "\t" | _ -> "" in
    collect_terminal_paste t text
  | None when not (terminal_capturing t) -> t
  | None ->
    if normal then
      let t = inspect_terminal t in
      let inspection = Option.value_exn t.terminal_inspection in
      let rows = Option.value_map (terminal_layout t ~width ~height)
        ~default:1 ~f:(fun l -> l.content.height) in
      let inspection, _ = Terminal_tile.perform inspection ~rows Exit_visual in
      { t with terminal_inspection = Some inspection; terminal_prefix = [] }
    else
    match t.terminal_inspection with
    | None ->
      if terminal_running t then { t with terminal_requests = (t.terminal_number, M.Key key) :: t.terminal_requests } else t
    | Some inspection ->
      let module T = Cobalt_tile.Text_view in
      match inspection_key key with
      | None -> t
      | Some key ->
        let text = Terminal_tile.inspection_text inspection in
        let perform action =
          let rows = Option.value_map (terminal_layout t ~width ~height)
            ~default:1 ~f:(fun l -> l.content.height) in
          let inspection, effect = Terminal_tile.perform inspection ~rows action in
          let t = { t with terminal_inspection = Some inspection; terminal_prefix = [] } in
          match effect with
          | Some (T.Effect.Copy register) ->
            { t with controller = Controller.yank t.controller register
                   ; host = Host.with_notice t.host (T.Effect.describe_copy register) }
          | Some (Notice message) -> { t with host = Host.with_notice t.host message }
          | None -> t in
        if Key.equal key (Key.Ctrl 'v') then
          let rows = Option.value_map (terminal_layout t ~width ~height)
            ~default:1 ~f:(fun l -> l.content.height) in
          { t with terminal_inspection = Some (Terminal_tile.toggle_block inspection ~rows)
                 ; terminal_prefix = [] }
        else if Key.equal key Key.Escape then
          (match T.escape text with
           | Some action -> perform action
           | None -> { t with terminal_prefix = [] })
        else if (Key.equal key (Key.char 'i') || Key.equal key (Key.char 'a'))
                && terminal_running t then
          { t with terminal_inspection = None; terminal_prefix = [] }
        else if Key.equal key (Key.char 'r') && List.is_empty t.terminal_prefix && not (terminal_running t) then
          (match terminal_layout t ~width ~height with None -> t | Some layout -> start_terminal t layout)
        else
          let keys = t.terminal_prefix @ [ key ] in
          let digits, suffix = List.split_while keys ~f:(function
            | Key.Char u -> let n = Uchar.to_scalar u in n >= 48 && n <= 57
            | _ -> false) in
          let count = if List.is_empty digits then 1 else
            List.fold digits ~init:0 ~f:(fun n -> function
              | Key.Char u -> Int.min Cobalt_core.Command.max_count (n * 10 + Uchar.to_scalar u - 48)
              | _ -> n) |> Int.max 1 in
          let sequence s = List.equal Key.equal suffix (List.map (String.to_list s) ~f:Key.char) in
           if sequence " /" then
            if List.is_empty digits then hide_terminal t ~width ~height
            else select_terminal { t with terminal_prefix = [] } count ~width ~height
           else if sequence " cc" then open_palette { t with terminal_prefix = [] } ~width ~height
           else if sequence " tr" then { (reset_terminal_size t) with terminal_prefix = [] }
          else if sequence "+" || sequence "=" || sequence " t+" then
            { (adjust_terminal_size t count ~width ~height) with terminal_prefix = [] }
          else if sequence "-" || sequence " t-" then
            { (adjust_terminal_size t (-count) ~width ~height) with terminal_prefix = [] }
           else if sequence " " || sequence " t" || sequence " c" then { t with terminal_prefix = keys }
          else
          if Key.equal key (Key.char ' ') then { t with terminal_prefix = [ key ] }
          else match T.interpret text keys with
            | Action action -> perform action
            | Prefix -> { t with terminal_prefix = keys }
            | _ -> { t with terminal_prefix = [] }
;;

let terminal_j_expired t at =
  Option.exists t.terminal_pending_j ~f:(fun (started, _) ->
    Time_ns.Span.( >= ) (Time_ns.diff at started) (Time_ns.Span.of_ms 150.))
;;

let terminal_key t ~width ~height ~at ~open_palette (key : Cobalt_terminal.Model.key) =
  let module M = Cobalt_terminal.Model in
  let plain c = M.equal_key key { code = Char (Uchar.of_char c); modifiers = M.no_modifiers } in
  let t = if terminal_j_expired t at then flush_terminal_j t else t in
  if terminal_capturing t && terminal_running t && Option.is_none t.terminal_paste
     && Option.is_none t.terminal_inspection then
    if terminal_key_pending t && plain 'k' then
      inspect_terminal { t with terminal_pending_j = None }
    else
      let t = flush_terminal_j t in
      if plain 'j' then { t with terminal_pending_j = Some (at, t.terminal_generation) }
       else terminal_key_raw t ~width ~height ~open_palette key
   else terminal_key_raw (flush_terminal_j t) ~width ~height ~open_palette key
;;

let close_content_picker t ~width ~height =
  let previous = t.content_picker_return in
  let t = leave t Content_picker_tile.id in
  let host = Host.return t.host in
  let host = if available t ~width ~height previous then Host.focus host previous else host in
  { t with host; controller = Controller.cancel_pending t.controller }
;;

let close_file_picker t ~width ~height =
  let previous = t.file_picker_return in
  let t = leave t File_picker_tile.id in
  let host = Host.return t.host in
  let host = if available t ~width ~height previous then Host.focus host previous else host in
  { t with host; controller = Controller.cancel_pending t.controller }
;;

let close_line_picker t ~width ~height =
  let previous = t.line_picker_return in
  let t = leave t Line_picker_tile.id in
  let host = Host.return t.host in
  let host = if available t ~width ~height previous then Host.focus host previous else host in
  { t with host; controller = Controller.cancel_pending t.controller }
;;

(* Back to the editor area's input owner: a focused side directory, else the active
   view tab, which stands in for the document while it is shown. *)
let return_to_document t =
  let t = List.fold (leave_ids t) ~init:t ~f:leave in
  { t with
    toggle_pending = None
  ; host = (let host = Host.return t.host in
      if Option.is_some (Session.input_directory t.session)
         && Option.is_some (Session.active_id t.session)
         && Option.exists (Session.directory_presentation t.session) ~f:(fun p -> Poly.equal p.placement Side)
         && not (directory_hidden t)
      then Host.focus host directory_id
      else Option.filter (active_tab_view t) ~f:(fun id -> not (view_hidden t id))
        |> Option.value_map ~default:host ~f:(Host.focus host))
  ; animation = Animation.create ~enabled:(Animation.enabled t.animation)
  ; controller = Controller.cancel_pending t.controller
  }
;;

let close_palette ?(restore_workspace_caller = false) t ~width ~height =
  let caller = if restore_workspace_caller then t.palette_caller else t.palette_return in
  let t = leave t Palette_tile.id in
  match caller with
  | Some view when available t ~width ~height view ->
    { t with host = Host.focus t.host view
    ; controller = Controller.cancel_pending t.controller }
   | _ ->
     { t with host = Host.return t.host
     ; controller = Controller.cancel_pending t.controller }
;;

(* Closing help returns to the view it describes, which it never left, or to the
   document when that view is no longer available. *)
let close_help t ~width ~height =
  let origin = Option.map t.help ~f:Help_tile.origin in
  let t = leave t Help_tile.id in
  match origin with
  | Some origin when available t ~width ~height origin ->
    { t with host = Host.focus t.host origin }
  | Some _ | None -> return_to_document t
;;

(* Whether what help describes is still there: its view, or the popup it covers (a
   popup that lost its room or its view is withdrawn with its help, and says so). *)
let help_origin_shown t ~width ~height help =
  let origin = Help_tile.origin help in
  if View_id.equal origin Popup_tile.id
  then Option.is_some t.popup
  else available t ~width ~height origin
;;

(* A question float that lost its room or its view closes unanswered: the view's
   question is withdrawn, and focus returns to the view or the document. *)
let withdraw_ask t ~width ~height =
  let lost =
    match t.confirm, t.prompt, t.popup with
    | Some confirm, _, _ ->
      Some
        (Confirm_tile.id, Confirm_tile.title confirm, Option.is_none (confirm_layout t ~width ~height))
    | None, Some prompt, _ ->
      Some (Prompt_tile.id, Prompt_tile.title prompt, Option.is_none (prompt_layout t ~width ~height))
    | None, None, Some popup ->
      Some
        (Popup_tile.id, Popup_tile.title popup, Option.is_none (popup_placement popup ~width ~height))
    | None, None, None -> None
  in
  match lost, ask_origin t with
  | Some (id, title, no_room), Some origin
    when no_room || not (available t ~width ~height origin) ->
    (* Help over the popup goes with it. *)
    let t =
      if Option.exists t.help ~f:(fun help -> View_id.equal (Help_tile.origin help) id)
      then leave t Help_tile.id
      else t
    in
    let t = leave t id in
    let t =
      if available t ~width ~height origin
      then { t with host = Host.focus t.host origin }
      else return_to_document t
    in
    { t with host = Host.with_notice t.host (sprintf "%s closed; nothing ran" title) }
  | _ -> t
;;

let bsc_buffers session =
  List.map (Session.buffers session) ~f:(fun (id, controller) ->
    let editor = Controller.editor controller in
    id, (Option.value_exn (Session.source_generation session id), Editor.revision editor), editor)
;;

let clear_bsc t =
  { t with bsc_basis = None
  ; controller = Controller.update_feedback t.controller
      (Diagnostics_cleared { source = Bsc.source t.bsc_serial })
  }
;;

(* A package's finding can depend on any project input. Conservatively expire
   the whole run when any retained text changes, even in a different editor pane.
   Opening a clean file to follow a finding merely adds it to the observed set. *)
let validate_bsc t =
  match t.bsc_basis with
  | None -> t
  | Some basis ->
    let all = bsc_buffers (session t) in
    if List.exists all ~f:(fun (id, stamp, editor) ->
      match Map.find basis id with
      | Some old -> not ([%equal: int * int] old stamp)
      | None -> Editor.is_dirty editor)
    then (
      let text = sprintf "%s invalidated by editor changes; save and run again" (Bsc.source t.bsc_serial) in
      let t = clear_bsc t in
      let t = { t with controller = Controller.update_feedback t.controller
          (Notify { source = "BSC"; scope = None; severity = Warning; text; history = true }) } in
      (* A later input step may reinstall a buffered controller. Store the
         invalidation in the session as well, so those rows cannot reappear. *)
      let session = session t in
      { t with session; controller = Option.value (Session.active_controller session) ~default:t.controller })
    else { t with bsc_basis = Some (List.fold all ~init:basis ~f:(fun basis (key, data, _) ->
      Map.set basis ~key ~data)) }
;;

(* Fit each minor view's state to its viewport and source. When the source changes
   the text of open details, say so: the view never retargets a selection silently. *)
let synchronize t ~width ~height =
  let t = match t.signature with
    | Some s when not (signature_current t s) -> dismiss_signature t
    | _ -> t in
  (* A major view tab retains the session's file context; focus on the report is
     deliberately not used to decide which file's attachment to inspect. *)
  let file = Option.bind (Session.context_id t.session) ~f:(fun id ->
    List.Assoc.find (context_files t) id ~equal:Buffer_id.equal
    |> Option.map ~f:(fun file -> file.View_registry.Context.File.path)) in
  let t = { t with views = View_registry.map t.views Language_servers_tile.key
    ~f:(fun state -> Language_servers_tile.context state file) } in
  let t =
    if not t.terminal_visible then t else
    if not (View_id.equal (Host.focused t.host ~available:(fun _ -> true)) Terminal_tile.id)
       && not (Option.exists t.palette_caller ~f:(View_id.equal Terminal_tile.id))
    then leave t Terminal_tile.id
    else match terminal_layout t ~width ~height with
      | None -> hide_terminal t ~width ~height
      | Some layout ->
        let rows = layout.content.height and cols = layout.content.width in
        if Option.equal [%equal: int * int] t.terminal_size (Some (rows, cols)) then t
        else let t = flush_terminal_j t in
          { t with terminal_size = Some (rows, cols)
          ; terminal_requests = if terminal_running t then
              (t.terminal_number, Resize { rows; cols }) :: t.terminal_requests else t.terminal_requests }
  in
  let t = if Option.is_some t.theme_picker then
    if Option.is_none (theme_picker_layout t ~width ~height)
    then return_to_document t
    else if not (View_id.equal (Host.focused t.host ~available:(fun _ -> true)) Theme_picker_tile.id)
    then leave t Theme_picker_tile.id
    else t
    else t in
  let t = if Option.is_some t.snippet_picker then
    if Option.is_none (snippet_picker_layout t ~width ~height)
       || not (snippet_picker_current t)
    then dismiss_snippet_picker t
    else if not (View_id.equal (Host.focused t.host ~available:(fun _ -> true)) Snippet_picker_tile.id)
    then leave t Snippet_picker_tile.id
    else t
    else t in
  let t =
    if Option.is_some t.content_picker && Option.is_none (content_picker_layout t ~width ~height)
    then close_content_picker t ~width ~height else t in
  Option.iter t.content_picker ~f:(fun picker ->
    Content_picker_tile.fit picker ~rows:(minor_rows t ~width ~height Content_picker_tile.id));
  Option.iter t.line_picker ~f:(fun picker ->
    ignore (Line_picker_tile.validate picker t.controller : bool));
  let t =
    if Option.is_some t.line_picker && Option.is_none (line_picker_layout t ~width ~height)
    then close_line_picker t ~width ~height else t
  in
  Option.iter t.line_picker ~f:(fun picker ->
    Line_picker_tile.fit picker ~rows:(minor_rows t ~width ~height Line_picker_tile.id));
  let t =
    if Option.is_some t.file_picker && Option.is_none (file_picker_layout t ~width ~height)
    then close_file_picker t ~width ~height
    else t
  in
  Option.iter t.file_picker ~f:(fun picker ->
    File_picker_tile.fit picker ~rows:(minor_rows t ~width ~height File_picker_tile.id));
  let t =
    match t.help with
    | Some help
      when Option.is_none (help_layout t ~width ~height)
           || not (help_origin_shown t ~width ~height help) ->
      close_help t ~width ~height
    | Some _ | None -> t
  in
  let t = withdraw_ask t ~width ~height in
  let t = match t.navigation with
    | None -> t
    | Some origin ->
      let focus = Host.focused t.host ~available:(fun _ -> true) in
      let expected = if Option.is_some t.hover then Hover_tile.id
        else if Option.is_some t.destinations then Destination_picker_tile.id
        else if Option.is_some t.instances then Instance_picker_tile.id else document_id in
      if not (navigation_current t origin) || not (View_id.equal focus expected)
         || (Option.is_some t.hover && Option.is_none (hover_layout t ~width ~height))
         || (Option.is_some t.destinations && Option.is_none (destinations_layout t ~width ~height))
         || (Option.is_some t.instances && Option.is_none (instances_layout t ~width ~height))
      then dismiss_navigation t else t in
  let t = { t with
    hover = Option.map t.hover ~f:(fun hover -> Hover_tile.fit hover
      ~width:(minor_width t ~width ~height Hover_tile.id) ~rows:(minor_rows t ~width ~height Hover_tile.id))
    ; destinations = Option.map t.destinations ~f:(Destination_picker_tile.fit
      ~rows:(minor_rows t ~width ~height Destination_picker_tile.id))
    ; instances = Option.map t.instances ~f:(Instance_picker_tile.fit
      ~rows:(minor_rows t ~width ~height Instance_picker_tile.id))
    ; active_instance = Option.filter t.active_instance ~f:(instance_context_current t) } in
  let t = reconcile_navigation_preview t |> clear_stale_instance_notice in
  (* Suppressed side placement keeps its request/buffer, but must never retain
     invisible input focus. With no files, the directory remains the major surface. *)
  let t = if Option.is_some (Session.input_directory t.session)
      && Option.is_some (Session.active_id t.session)
       && Option.exists (Session.directory_presentation t.session) ~f:(fun p -> Poly.equal p.placement Side)
       && not (directory_hidden t)
      && Option.is_none (side_layout t ~width ~height)
    then
       let old = viewport_owner t.session in
      let scrolls = Option.value_map old ~default:t.scrolls ~f:(fun id -> Map.set t.scrolls ~key:id ~data:(t.scroll, t.rows)) in
      let session = Session.focus_directory (session t) false in
       let scroll, rows = saved_viewport scrolls (viewport_owner session) in
      { (return_to_document t) with session; controller = Option.value_exn (Session.active_controller session)
        ; scrolls; scroll; rows; paste_buffer = None }
    else t in
  let ids = View_registry.ids t.views in
  let before = List.map ids ~f:(text_view t) in
  let t =
    { t with
      views =
        View_registry.fit ?companion:(editor_companion t ~width ~height)
           ~skip:(view_hidden t)
          t.views t.controller ~viewport:(fun id ->
          minor_rows t ~width ~height id, minor_width t ~width ~height id)
    ; palette =
        Option.map t.palette
          ~f:(Palette_tile.fit ~rows:(minor_rows t ~width ~height Palette_tile.id))
    ; theme_picker = Option.map t.theme_picker
        ~f:(Theme_picker_tile.fit ~rows:(minor_rows t ~width ~height Theme_picker_tile.id))
    ; snippet_picker = Option.map t.snippet_picker
        ~f:(Snippet_picker_tile.fit ~rows:(minor_rows t ~width ~height Snippet_picker_tile.id))
    }
  in
  let after = List.map ids ~f:(text_view t) in
  let t =
    List.fold2_exn before after ~init:t ~f:(fun t before after ->
      match before, after with
      | Some before, Some after
        when not (String.equal (Cobalt_tile.Text_view.text before) (Cobalt_tile.Text_view.text after))
        ->
        let text =
          if Option.is_some (Cobalt_tile.Text_view.visual before)
          then "Details updated; selection cleared"
          else "Details updated"
        in
        { t with host = Host.with_notice t.host text }
     | _ -> t)
  in
  let t =
     match Host.reconcile t.host ~available:(available t ~width ~height) with
     | _, `Kept -> t
     | _, `Returned id when View_id.equal id Palette_tile.id -> close_palette t ~width ~height
     | _, `Returned _ -> return_to_document t
  in
  (* The hidden document never owns input while a view tab covers it. *)
  match active_tab_view t with
  | Some id
    when View_id.equal (focused_view t ~width ~height) document_id
         && available t ~width ~height id -> { t with host = Host.focus t.host id }
  | Some _ | None -> t
;;

let update_feedback t ~width ~height update =
  synchronize
    { t with controller = Controller.update_feedback t.controller update } ~width ~height
;;

let geometry t ~width ~height =
  let allocation, reserve_status_row, split_tabs = input_allocation t ~width ~height in
  geometry_in ~buffers_in_status:(buffers_in_status t ~width ~height) ?split_tabs t ~allocation ~reserve_status_row
;;

(* All tab paths share lifetime, viewport, prefix and paste reconciliation. Held
   diagnostics are released by the input assembly or the public lifecycle facade. *)
(* A session change that shows a file or a major directory also shows it instead of
   the active view tab: another active file, a newly presented major directory, or
   (unless [keep_view_tab], for focus moves) a directory giving up input. With
   [keep_focus] (a buffer closed under a view the user is in), neither the active tab
   nor focus moves. *)
let adopt_session_state ?(keep_view_tab = false) ?(keep_focus = false) t session ~width ~height =
  let t = if Session.same_file_lifetimes t.session session then t else
    { t with completion_words = Map.filteri t.completion_words ~f:(fun ~key ~data ->
        Option.exists (Session.find session key) ~f:(fun controller ->
          Controller.Document_id.equal data.document (Controller.document_id controller)))
    ; word_index_request = Option.filter t.word_index_request ~f:(fun r ->
        Option.exists r.owner ~f:(Session.has_buffer session)) } in
  (* Session-owned navigation (notably [Toggle_directory]) may consume its view
     command before it reaches the screen. An explicitly focused browser must
     become visible, including when its retained placement is a side pane. *)
  let t = if bare t && Option.is_none (Session.input_directory t.session)
      && Option.is_some (Session.input_directory session)
      && Option.is_some (Session.active_id session)
    then leave_bare t else t in
  let major_directory s =
    Option.is_some (Session.input_directory s)
    && Option.exists (Session.directory_presentation s) ~f:(fun p -> Poly.equal p.placement Major)
  in
  let t =
    if (not keep_focus)
       && ((not (Option.equal Buffer_id.equal (Session.active_id t.session) (Session.active_id session)))
           || (major_directory session && not (major_directory t.session))
           || ((not keep_view_tab)
               && Option.is_some (Session.input_directory t.session)
               && Option.is_none (Session.input_directory session)))
    then file_tab t
    else t
  in
  let retired = if Session.same_file_lifetimes t.session session then [] else
    List.filter_map (Session.buffers t.session) ~f:(fun (id, controller) ->
    if Option.equal Int.equal (Session.source_generation t.session id) (Session.source_generation session id)
    then None else Editor.path (Controller.editor controller)) in
  let t = { t with held = List.filter t.held ~f:(fun ((_, resource), _, _) ->
    not (List.mem retired (Session.normalize t.session resource) ~equal:String.equal))
    ; views = View_registry.map t.views Problems_tile.key ~f:(fun problems ->
        List.fold retired ~init:problems ~f:Problems_tile.forget_resource) } in
   let previous = viewport_owner t.session in
   let next = viewport_owner session in
   let changed = not (Option.equal Pane_buffer.equal previous next) in
  let t = if changed then { t with toggle_pending = None } else t in
  let placement_changed = not (Option.equal Poly.equal
    (Option.map (Session.directory_presentation t.session) ~f:(fun p -> p.placement))
    (Option.map (Session.directory_presentation session) ~f:(fun p -> p.placement))) in
  let tabs_changed = not (Bool.equal
    (Session.buffer_count t.session > 1)
    (Session.buffer_count session > 1)) in
   let scrolls = match previous with
     | None -> t.scrolls
     | Some id -> Map.set t.scrolls ~key:id ~data:(t.scroll, t.rows) in
   let collapsed = Option.is_some (Session.editor_split t.session)
     && Option.is_none (Session.editor_split session) in
   let opened = Option.is_none (Session.editor_split t.session)
     && Option.is_some (Session.editor_split session) in
   let promoted_editor =
     if not collapsed then None else
     Option.filter (Session.active_id session) ~f:(fun id ->
       Option.equal Buffer_id.equal (Session.editor_id t.session ~secondary:true) (Some id)
       && (Session.active_editor_secondary t.session
           || not (Option.equal Buffer_id.equal (Session.active_id t.session) (Some id)))) in
   let reassign_viewports map =
     if opened then
       Option.value_map (Session.editor_id session ~secondary:true) ~default:map ~f:(fun id ->
         Option.value_map (Map.find map (id, false)) ~default:map
           ~f:(fun data -> Map.set map ~key:(id, true) ~data))
     else if not collapsed then map else
     let map = match promoted_editor with
       | Some id ->
         Option.value_map (Map.find map (id, true)) ~default:(Map.remove map (id, false))
           ~f:(fun data -> Map.set map ~key:(id, false) ~data)
       | _ -> map in
     Map.filter_keys map ~f:(fun (_, secondary) -> not secondary) in
   let same_membership = Session.same_buffer_membership t.session session in
   let scrolls = reassign_viewports scrolls in
   let scrolls = if same_membership then scrolls else
     Map.filter_keys scrolls ~f:(fun (id, _) -> Session.has_buffer session id) in
   let wheel_scrolls = reassign_viewports t.wheel_scrolls in
   let wheel_scrolls = if same_membership then wheel_scrolls else
     Map.filter_keys wheel_scrolls ~f:(fun (id, _) -> Session.has_buffer session id) in
   let hidden_tiles = if same_membership && not collapsed then t.hidden_tiles else
     List.filter_map t.hidden_tiles ~f:(function
       | Editor (id, true) when collapsed ->
         Option.some_if (Option.equal Buffer_id.equal promoted_editor (Some id)) (Editor (id, false))
       | Editor (id, _) as tile ->
         Option.some_if (not (Option.equal Buffer_id.equal promoted_editor (Some id))
           && Session.has_buffer session id) tile
       | Directory id as tile -> Option.some_if (Session.has_buffer session id) tile
       | (View _ | Terminal _) as tile -> Some tile) in
  let controller = Option.value (Session.active_controller session)
    ~default:(Controller.with_feedback t.controller (Session.feedback session)) in
  let t = { t with session; controller; scrolls; wheel_scrolls; hidden_tiles; exited = Session.exited session
    ; toggle_pending = if Session.exited session then None else t.toggle_pending } in
  let t = if not changed then
    (if placement_changed then { t with rows = None; paste_buffer = None
        ; host = Host.return t.host; controller = Controller.cancel_pending t.controller
        ; animation = Animation.create ~enabled:(Animation.enabled t.animation) } else
    (if not tabs_changed then t else
       { t with rows = None; animation = Animation.create ~enabled:(Animation.enabled t.animation) }))
    else
     let scroll, rows = saved_viewport scrolls next in
    { (if keep_focus then t else return_to_document t) with scroll; rows; paste_buffer = None
      ; animation = Animation.create ~enabled:(Animation.enabled t.animation) } in
  let t = synchronize t ~width ~height in
  if (not keep_focus)
      && Option.is_some (Session.input_directory t.session) && Option.is_some (side_layout t ~width ~height)
      && Option.is_none t.palette
      && Option.is_none t.theme_picker
      && Option.is_none t.snippet_picker
      && Option.is_none t.file_picker && Option.is_none t.line_picker
      && Option.is_none t.content_picker && Option.is_none t.help
      && Option.is_none t.confirm && Option.is_none t.prompt && Option.is_none t.popup
  then { t with host = Host.focus t.host directory_id }
  else t
;;

let close_buffer_state ?keep_focus t ~width ~height id ~force =
  let session = session t in
  let resource = Option.bind (Session.find session id) ~f:(fun c -> Editor.path (Controller.editor c)) in
  let session, closed = Session.close_buffer session id ~force in
  let t = { t with held = List.filter t.held ~f:(fun ((_, resource), _, _) -> Option.is_some (Session.find_resource session resource)) } in
  let t = if not closed then t else Option.value_map resource ~default:t ~f:(fun resource ->
    { t with views = View_registry.map t.views Problems_tile.key ~f:(fun problems ->
        Problems_tile.forget_resource problems resource) }) in
  adopt_session_state ?keep_focus t session ~width ~height, closed
;;

(* Leave an active view tab for the active file tab, returning focus there. *)
let show_file_tab t =
  if Option.is_some (active_tab_view t) then return_to_document (file_tab t) else t
;;

let open_file_session t ~width ~height path =
  let t = dismiss_snippet_picker (finalize_completion t) in
  Or_error.map (Session.open_or_activate (session t) path) ~f:(fun (session, id) ->
    adopt_session_state { (show_file_tab t) with snippet = None } session ~width ~height, id)
;;

(* Activate view tab [id] and focus it, leaving the view focused before. *)
let show_view_tab t ~width ~height id =
  let t = leave_bare t in
  let current = focused_view t ~width ~height in
  let t = if View_id.equal current id then t else leave t current in
  { t with
    tabs = Tab_strip.activate t.tabs (Some id)
  ; host = Host.focus t.host id
  ; controller = Controller.cancel_pending t.controller
  ; rows = None
  }
;;

let select_file_tab t ~width ~height id =
  let t = finalize_completion t in
  match Session.activate (session t) id with
  | Error _ -> t
  | Ok session ->
    let t = adopt_session_state (show_file_tab t) session ~width ~height in
    if View_id.equal (focused_view t ~width ~height) document_id
    then t else return_to_document t
;;

(* File and view tabs cycle together, wrapping in strip order. From no active entry
   (a directory without files), forward starts at the first. *)
let switch_tab t ~width ~height ~direction =
  let entries = tab_entries t in
  let count = List.length entries in
  if count = 0
  then t
  else (
    let index =
      Option.bind (active_tab t) ~f:(fun active ->
        List.findi entries ~f:(fun _ entry -> Tab_strip.Entry.equal entry active))
      |> Option.map ~f:fst
    in
    let target =
      match index with
      | Some index -> List.nth_exn entries ((index + direction + count) % count)
      | None -> if direction > 0 then List.hd_exn entries else List.last_exn entries
    in
    match target with
    | View id -> show_view_tab t ~width ~height id
    | File target -> select_file_tab t ~width ~height target)
;;

(* The cursor's line and cells. A block insert's cursor is at its first insertion point,
   which before anything is typed can be inside a TAB or past the line's end, where the
   cursor's offset cannot be. *)
let cursor_cells editor =
  match Editor.block_insert_points editor with
  | (line, col) :: _ -> line, (col, 1)
  | [] ->
    let text = Editor.text editor in
    let line = Editor.cursor_line editor in
    ( line
    , Cell_layout.Index.cursor_span
        (Text_buffer.line_layout text ~width:Cell_map.width line)
        ~pos:(Editor.cursor editor - Text_buffer.line_start text line)
        ~insertion:
          (match Editor.mode editor with
           | Insert -> true
           | Normal | Visual _ -> false) )
;;

let editor_visual_layout ~enabled editor ~width =
  let text = Editor.text editor in
  let end_cursor =
    let line = Editor.cursor_line editor in
    if enabled && Mode.equal (Editor.mode editor) Insert
       && Editor.cursor editor = Text_buffer.line_end text line
    then
      let line, (column, _) = cursor_cells editor in
      Some (line, column)
    else None in
  Visual_layout.create
    ?end_cursor ~enabled text ~width
;;

let visual_layout t ~width =
  editor_visual_layout
    ~enabled:(soft_wrap t && Option.is_none (Session.input_directory t.session))
    (Controller.editor t.controller) ~width
;;

let fitted_scroll_in ?(buffers_in_status = false) ?split_tabs t ~allocation ~reserve_status_row =
  let editor = Controller.editor t.controller in
  let { Geometry.text = viewport; _ } = geometry_in ~buffers_in_status ?split_tabs t ~allocation ~reserve_status_row in
  let layout = visual_layout t ~width:viewport.width in
  let line_count = Visual_layout.count layout in
  let wrapped = soft_wrap t && Option.is_none (Session.input_directory t.session) in
  let reset_left scroll = if wrapped then { scroll with Scroll.left = 0 } else scroll in
  match wheel_scroll t with
  | Some scroll -> reset_left { scroll with top = Int.min scroll.top (line_count - 1) }
  | None ->
    let line, span = cursor_cells editor in
    let line, span = Visual_layout.cursor layout ~width:viewport.width ~line ~span in
    Scroll.fit
      (reset_left t.scroll)
      ~fill:(not ([%equal: int option] t.rows (Some viewport.height)))
      ~line
      ~span
      ~rows:viewport.height
      ~cols:viewport.width
      ~line_count
    |> reset_left
;;

let follow_cursor t =
  match viewport_owner t.session with
  | None -> t
  | Some id ->
    (match Map.find t.wheel_scrolls id with
     | None -> t
     | Some scroll -> { t with scroll; wheel_scrolls = Map.remove t.wheel_scrolls id })
;;

let cursor_position_in ?(buffers_in_status = false) ?split_tabs t ~allocation ~reserve_status_row =
  if not (has_document t) then None else
  let scroll = fitted_scroll_in ~buffers_in_status ?split_tabs t ~allocation ~reserve_status_row in
  let { Geometry.text = viewport; _ } = geometry_in ~buffers_in_status ?split_tabs t ~allocation ~reserve_status_row in
  let line, span = cursor_cells (Controller.editor t.controller) in
  let layout = visual_layout t ~width:viewport.width in
  let cursor_line, (start, _) = Visual_layout.cursor layout ~width:viewport.width ~line ~span in
  let x = start - scroll.left
  and y = cursor_line - scroll.top in
  if x >= 0 && x < viewport.width && y >= 0 && y < viewport.height
  then Some (viewport.x + x, viewport.y + y)
  else None
;;

let fitted_scroll t ~width ~height =
  let allocation, reserve_status_row, split_tabs = input_allocation t ~width ~height in
  fitted_scroll_in
    ~buffers_in_status:(buffers_in_status t ~width ~height)
    ?split_tabs
    t
    ~allocation
    ~reserve_status_row
;;

let cursor_position t ~width ~height =
  let allocation, reserve_status_row, split_tabs = input_allocation t ~width ~height in
  cursor_position_in
    ~buffers_in_status:(buffers_in_status t ~width ~height)
    ?split_tabs
    t
    ~allocation
    ~reserve_status_row
;;

type editor_pane =
  { buffer : Buffer_id.t
  ; secondary : bool
  ; allocation : Geometry.Rect.t
  ; geometry : Geometry.t
  ; scroll : Scroll.t
  ; focused : bool
  }

let editor_panes t ~width ~height =
  match Session.active_id t.session with
  | None -> []
  | Some _ when Option.is_some (active_tab_view t)
               || (Option.is_some (Session.input_directory t.session)
                   && Option.is_none (side_layout t ~width ~height)) -> []
  | Some active ->
    let workspace = workspace t ~width ~height in
    let buffers_in_status = buffers_in_status_in t workspace in
    let split_tabs = split_tabs t workspace in
    let reserve_status_row = workspace.reserve_status_row in
    let input = input_buffer t ~width ~height in
     let secondary = Session.active_editor_secondary t.session in
     let pane ui buffer ~secondary ~focused allocation =
       { buffer; secondary; allocation
      ; geometry = geometry_in ~buffers_in_status ?split_tabs ui ~allocation ~reserve_status_row
      ; scroll = fitted_scroll_in ~buffers_in_status ?split_tabs ui ~allocation ~reserve_status_row
       ; focused } in
     let other = Option.map2 workspace.second_editor (Session.editor_split t.session)
       ~f:(fun rect split -> pane (other_editor_surface t) split.other ~secondary:(not secondary) ~focused:false rect) in
     let active_ui = if Option.is_some (Session.input_directory t.session) then surface t ~directory:false else t in
     let front = if major_visible t then
       [ pane active_ui active ~secondary ~focused:(Option.equal Buffer_id.equal input (Some active)) workspace.document.rect ]
       else [] in
    List.sort (front @ Option.to_list other)
      ~compare:(fun a b -> Int.compare a.allocation.x b.allocation.x)
;;

let minor_cursor ?floating t ~width ~height =
  if View_id.equal (focused_view ?floating t ~width ~height) directory_id then
    Option.map (cursor_position t ~width ~height) ~f:(fun (x, y) -> x, y, Cobalt_tile.Cursor.Shape.Block)
  else supporting_cursor ?floating t ~width ~height
;;

let min_width = 20
let max_width = 500
let max_offset = 500

let apply_view (prefs : Geometry.Prefs.t) (view : View_command.t) : Geometry.Prefs.t =
  match view with
  | Toggle_centered -> { prefs with centered = not prefs.centered }
  | Toggle_absolute_numbers ->
    { prefs with line_numbers = Line_numbers.toggle_absolute prefs.line_numbers }
  | Toggle_relative_numbers ->
    { prefs with line_numbers = Line_numbers.toggle_relative prefs.line_numbers }
  | Reset -> Geometry.Prefs.default
  | Inspect_problems
  | Signature_help | Toggle_signature_help | Switch_companion
  | Hover | Go_to_declaration | Go_to_definition | Jump_back | Jump_forward
  | Find_references | Select_active_instance | Go_to_instantiation
  | Show_language_servers
  | Check_bsc_project | Build_bsc_project
  | Toggle_terminal
  | Select_terminal _
  | Adjust_terminal_size _ | Reset_terminal_size
   | Next_tab | Previous_tab | Present_buffers _ | Close_tab | Force_close_tab | Recreate_missing_file
  | Toggle_entry_mark | Mark_selection | Unmark_selection | Clear_directory_marks | Open_marked_files
  | Toggle_directory | Open_directory_entry | Directory_parent | Refresh_directory
  | Directory_major | Directory_side | Hide_directory | Focus_directory | Adjust_directory_size _
  | Toggle_problems_filter
  | Toggle_view _
  | Focus_view _
  | Place_view _
  | Focus_other_pane
  | Split_next_file
  | Split_file_picker
  | Swap_split
  | Adjust_split _
  | Equalize_split
  | Close_split
  | Run_view_command _
  | Request_view _
  | Restart_source
  | Kill_source
  | Scroll _
  | Toggle_smear
  | Toggle_document_decorations
  | Toggle_completion | Toggle_completion_ghost
  | Insert_demo_snippet
  | Insert_snippet | Open_configuration
  | Reload_snippets | Reload_configuration
  | Toggle_status
  | Toggle_hotkey_hints
  | Position_status _
  | Adjust_status_size _
  | Toggle_zen
  | Toggle_bare
    | Restore_editor_workspace | Apply_layout _ | Show_view _
   | Hide_focused_tile | Unhide_tile | Toggle_mouse
   | Open_theme_picker | Open_palette | Open_line_picker | Open_file_picker | Open_content_picker -> prefs
  | Shift cells ->
    { prefs with
      centered = true
    ; offset = Int.clamp_exn (prefs.offset + cells) ~min:(-max_offset) ~max:max_offset
    }
  | Adjust_width cells ->
    { prefs with
      centered = true
    ; width = Int.clamp_exn (prefs.width + cells) ~min:min_width ~max:max_width
    }
;;

let no_source = "No diagnostic source; launch with --synthetic-checker"

(* Why a view command naming a view that is not installed does nothing. *)
let view_unavailable t id =
  Option.value (View_registry.unavailable_notice t.views id)
    ~default:(sprintf "View %s unavailable" (View_id.to_string id))
;;

(* Feedback for [view], just applied to [before]: the requested value, then the effective
   one on this screen when it differs. *)
let view_feedback t ~before ~width ~height (view : View_command.t) : string option =
  let geometry = geometry t ~width ~height in
  let with_fit requested effective ~to_string =
    if requested = effective
    then to_string requested
    else sprintf "%s (%s fit)" (to_string requested) (to_string effective)
  in
  let signed n = if n = 0 then "0" else sprintf "%+d" n in
  match view with
  | Signature_help | Switch_companion
  | Hover | Go_to_declaration | Go_to_definition | Jump_back | Jump_forward
  | Find_references | Select_active_instance | Go_to_instantiation -> None
  | Toggle_signature_help -> Some (if t.signature_help_enabled
      then "Automatic signature help enabled" else "Automatic signature help disabled")
  | Toggle_completion -> Some (if t.completion_enabled then "Automatic completion enabled" else "Automatic completion disabled")
  | Toggle_completion_ghost -> Some (if t.completion_ghost_enabled then "Completion ghost enabled" else "Completion ghost disabled")
  | Insert_demo_snippet -> None
  | Insert_snippet -> Host.notice t.host
  | Open_configuration -> None
  | Reload_snippets | Reload_configuration -> None
  | Present_buffers presentation -> Some
      (match presentation with
       | Top -> "Open buffers in top strip"
       | Status_rows -> if zen t then "Buffer rows saved for workspace; zen"
         else if bare t then "Buffer rows saved for workspace; bare"
         else if buffers_in_status t ~width ~height then "Open buffers in status rows"
         else "Status rows requested (top strip fallback)")
  | Focus_other_pane when Option.is_some (Session.editor_split t.session) -> None
  | Focus_view _ | Focus_other_pane ->
    let focused = Host.spec t.host (focused_view t ~width ~height) in
    Some (Option.value (Host.notice t.host) ~default:(focused.title ^ " focused"))
  | Close_split when Option.is_some (Session.editor_split before.session) -> None
  | Split_next_file | Split_file_picker -> None
  | Place_view _ | Close_split -> Host.notice t.host
   | (Swap_split | Adjust_split _ | Equalize_split) when Option.is_some (Session.editor_split t.session) ->
     Some (match visible_editor_pair t ~width ~height with
       | None -> "Editor split not visible"
       | Some (left, right) -> sprintf "Editor split: %d / %d columns" left.width right.width)
   | Swap_split | Adjust_split _ | Equalize_split ->
    let split = t.split in
    let side =
      match split.view_side with
      | Left -> "left"
      | Right -> "right"
    in
    let w = workspace t ~width ~height in
     let rect = Option.bind (View_registry.split t.views) ~f:(fun id ->
       Option.map (Workspace.minor w id) ~f:(fun pane -> pane.rect)) in
    let columns = Option.value_map rect ~default:"not shown" ~f:(fun rect -> sprintf "%d columns" rect.width) in
     Some (sprintf "Split view %s %d%% (%s)" side split.percent columns)
  | Toggle_view id ->
    Some
      (if not (View_registry.installed t.views id)
       then view_unavailable t id
       else (
         let title = (Host.spec t.host id).title in
         if not (view_visible t id)
         then title ^ " hidden"
         else if Option.is_none (view_layout t ~width ~height id)
         then title ^ " requested (compact/zen)"
         else title ^ " shown"))
  | Run_view_command _ -> Host.notice t.host
  | Request_view _ -> None (* [request_view] posts its own refusals. *)
  | Toggle_entry_mark | Mark_selection | Unmark_selection | Clear_directory_marks | Open_marked_files
  | Toggle_directory | Open_directory_entry | Directory_parent | Refresh_directory -> None
  | Directory_major -> Option.map (Session.directory_presentation t.session) ~f:(fun _ -> "Directory in major tile")
  | Directory_side -> Option.map (Session.directory_presentation t.session) ~f:(fun _ ->
      if Option.is_some (side_layout t ~width ~height) then "Directory in left side tile" else "Directory side requested (compact/zen/no file)")
  | Hide_directory -> None
  | Focus_directory -> Option.map (Session.directory_presentation t.session) ~f:(fun _ ->
      if Option.is_some (Session.input_directory t.session) then "Directory focused" else "Editor focused")
  | Adjust_directory_size _ -> Some (sprintf "Directory width %d (requested)" t.directory_size)
  | Restart_source ->
    Some (if t.source_attached then "Diagnostic source restart requested" else no_source)
  | Check_bsc_project | Build_bsc_project -> None
  | Kill_source ->
    Some (if t.source_attached then "Diagnostic source kill requested" else no_source)
  | Close_tab | Force_close_tab ->
    (* Closing a view tab closes the view, with its notice; a file tab's close reports
       through the session. *)
    if Option.is_some (active_tab_view before) then Host.notice t.host else None
  | Inspect_problems | Show_language_servers | Scroll _ | Next_tab | Previous_tab | Recreate_missing_file -> None
  | Toggle_terminal | Select_terminal _ -> Host.notice t.host
  | Adjust_terminal_size _ | Reset_terminal_size ->
    Some (match t.terminal_preferred with
      | None -> "Tile Term size 80% of window"
      | Some p -> sprintf "Tile Term size %dx%d (requested)" p.width p.height)
     | Open_theme_picker | Open_palette | Open_line_picker | Open_file_picker | Open_content_picker -> Host.notice t.host
  | Toggle_problems_filter ->
    Some (if problems_current_document t then "Problems: current document" else "Problems: workspace")
  | Toggle_smear ->
    Some
      (if Animation.enabled t.animation
       then "Smear cursor enabled"
       else "Smear cursor disabled")
  | Toggle_document_decorations ->
    if not t.document_decorations_available then None
    else Some (if t.document_decorations_enabled
      then "Document decorations enabled" else "Document decorations disabled")
  | Toggle_hotkey_hints ->
    Some (if t.hotkey_hints then "Hotkey hints shown" else "Hotkey hints hidden")
  | Toggle_zen -> Some (if zen t then "Zen (status hidden)" else "Workspace restored")
  | Toggle_bare -> Some (if bare t then "Bare" else if zen t then "Zen restored" else "Workspace restored")
    | Restore_editor_workspace | Apply_layout _ | Show_view _
   | Hide_focused_tile | Unhide_tile | Toggle_mouse -> None
  | Toggle_status | Position_status _ | Adjust_status_size _ ->
    let requested = t.workspace_prefs in
    let location =
      match requested.split.axis, requested.split.first with
      | Horizontal, Status -> "left"
      | Horizontal, Document -> "right"
      | Vertical, Status -> "above"
       | Vertical, Document -> "below"
       | _, Minor _ -> "below"
    in
    let fitted = workspace t ~width ~height in
    let state =
      if zen t
      then "saved for workspace; zen"
      else if bare t then "saved for workspace; bare"
      else if not requested.status_visible
      then "hidden"
      else if Option.is_none fitted.status
      then "compact"
      else "shown"
    in
    let size =
      match fitted.status with
      | None -> Int.to_string requested.split.status_size
      | Some pane ->
        let effective =
          match requested.split.axis with
          | Horizontal -> pane.rect.width
          | Vertical -> pane.rect.height
        in
        with_fit requested.split.status_size effective ~to_string:Int.to_string
    in
    Some (sprintf "Status %s %s (%s)" location size state)
  | Toggle_centered -> Some (if t.prefs.centered then "Centered" else "Full width")
  | Toggle_absolute_numbers | Toggle_relative_numbers ->
    let style = if bare t then t.bare_prefs.line_numbers else t.prefs.line_numbers in
    let no_room = (not (Line_numbers.equal style Off)) && geometry.gutter.width = 0 in
    Some
      (sprintf
         "Line numbers: %s%s"
         (Line_numbers.to_string style)
         (if no_room then " (no room)" else ""))
  | Reset -> Some "Layout reset"
  | Shift _ -> Some ("Offset " ^ with_fit t.prefs.offset geometry.offset ~to_string:signed)
  | Adjust_width _ ->
    Some ("Width " ^ with_fit t.prefs.width geometry.text.width ~to_string:Int.to_string)
;;

(* [scroll] from the fitted scroll, with the cursor on screen. The new first line is kept
   within the document: [Ctrl-e] stops with the last line at the top. When the cursor line
   would leave the view, the cursor is moved by a counted [Up]/[Down], which keeps its
   preferred column. *)
let scroll_view t ~width ~height (scroll : View_command.Scroll.t) ~count =
  let t = follow_cursor t in
  let viewport = (geometry t ~width ~height).text in
  let rows = viewport.height in
  if rows <= 0
  then t
  else (
    let editor = Controller.editor t.controller in
    let layout = visual_layout t ~width:viewport.width in
    let line_count = Visual_layout.count layout in
    let last = line_count - 1 in
    let logical_line, span = cursor_cells editor in
    let line, (column, _) = Visual_layout.cursor layout ~width:viewport.width
      ~line:logical_line ~span in
    let top = t.scroll.top in
    let half = Int.max 1 (rows / 2) in
    let top, target =
      match scroll with
      | Line_down -> Int.min last (top + Option.value count ~default:1), line
      | Line_up -> Int.max 0 (top - Option.value count ~default:1), line
      | Half_page_down ->
        let n = Option.value count ~default:half in
        (* Down to showing the last line at the bottom, but never back up. *)
        Int.max top (Int.min (top + n) (line_count - rows)), Int.min last (line + n)
      | Half_page_up ->
        let n = Option.value count ~default:half in
        Int.max 0 (top - n), Int.max 0 (line - n)
      | Cursor_middle -> Int.max 0 (line - ((rows - 1) / 2)), line
      | Cursor_top -> line, line
      | Cursor_bottom -> Int.max 0 (line - rows + 1), line
    in
    let target = Int.clamp_exn target ~min:top ~max:(Int.min last (top + rows - 1)) in
    let controller =
      if target <> line && soft_wrap t && Option.is_none (Session.input_directory t.session)
      then
        let offset = Visual_layout.offset layout (Editor.text editor) ~row:target ~column in
        Result.ok (Controller.move_to_offset t.controller offset)
        |> Option.value ~default:t.controller
      else if target > line
      then Controller.move t.controller Down ~count:(Some (target - line))
      else if target < line
      then Controller.move t.controller Up ~count:(Some (line - target))
      else t.controller
    in
    { t with controller; scroll = { t.scroll with top } })
;;

(* A capture notice in the focused view's footer, also reported as feedback from it. *)
let pane_notice ?(severity = Cobalt_error.Error.Severity.Info) ?(history = false) t ~source text =
  { t with
    host = Host.with_notice t.host text
  ; controller =
      Controller.update_feedback
        t.controller
        (Notify
           { source = View_id.to_string source
           ; scope = path t
           ; severity
           ; text
           ; history
           })
  }
;;

(* What a view's read-only text asks for: copies go to the register and clipboard
   through the controller; rejections are capture notices from the view. *)
let text_effect t ~source (effect : Cobalt_tile.Text_view.Effect.t option) =
  match effect with
  | None -> t
  | Some (Copy register) ->
    { t with
      controller = Controller.yank t.controller register
    ; host = Host.with_notice t.host (Cobalt_tile.Text_view.Effect.describe_copy register)
    }
  | Some (Notice text) ->
    pane_notice t ~source (sprintf "%s: %s" (Host.spec t.host source).title text)
;;

(* Ask [source]'s question on a float over it, focused; the view is not left. A
   float that cannot fit, or a view no longer shown, withdraws the question with a
   notice instead. *)
let open_ask t ~width ~height ~source (question : View_registry.Ask.Question.t) =
  let t = close_ask t in
  let refuse title (minimum : Floating.Size.t) =
    pane_notice { t with views = View_registry.withdraw t.views source } ~source
      (sprintf "%s cannot fit; needs at least %d columns and %d rows; nothing ran" title
         minimum.width minimum.height)
  in
  if not (available t ~width ~height source)
  then
    pane_notice { t with views = View_registry.withdraw t.views source } ~source
      (sprintf "%s is not shown; nothing ran" (Host.spec t.host source).title)
  else (
    match question with
    | Confirm { title; message } ->
      let confirm = Confirm_tile.create ~origin:source ~title ~message in
      if Option.is_none (confirm_placement confirm ~width ~height)
      then refuse title Confirm_tile.minimum
      else { t with confirm = Some confirm; host = Host.focus t.host Confirm_tile.id }
     | Prompt { title; initial; validate } ->
      if Option.is_none (prompt_placement ~width ~height)
      then refuse title Prompt_tile.minimum
      else
        { t with
          prompt = Some (Prompt_tile.create ~origin:source ~title ~initial ~validate)
         ; host = Host.focus t.host Prompt_tile.id
         }
     | Form { title; fields } ->
       if Option.is_none (prompt_placement ~width ~height)
       then refuse title Prompt_tile.minimum
       else
         { t with
           prompt = Some (Prompt_tile.create_form ~origin:source ~title ~fields)
         ; host = Host.focus t.host Prompt_tile.id
         }
    | Popup { popup; enabled } ->
      let popup = Popup_tile.create ~enabled ~origin:source popup in
      if Option.is_none (popup_placement popup ~width ~height)
      then refuse (Popup_tile.title popup) Popup_tile.minimum
      else { t with popup = Some popup; host = Host.focus t.host Popup_tile.id })
;;

(* A view's error on the feedback line (kept in history), and in its footer when
   [footer] (a key's outcome; a signalled one leaves the focused view's footer
   alone). *)
let view_error t ~source ~footer text =
  let text = Cobalt_file_picker.Model.Candidate.display_text text in
  { t with
    host = (if footer then Host.with_notice t.host text else t.host)
  ; controller =
      Controller.update_feedback t.controller
        (Notify
           { source = View_id.to_string source
           ; scope = path t
           ; severity = Error
           ; text
           ; history = true
           })
  }
;;

let buffer_label session id =
  Option.value (List.Assoc.find (Session.buffer_labels session) id ~equal:Buffer_id.equal)
    ~default:"[unnamed]"
;;

(* [Location.contents]: write the file with exactly that text, unless the session
   holds unsaved changes for it, then reload a retained clean buffer from it. The
   session to open the file in, or why nothing was written. *)
let write_contents t ~path text =
  let session = session t in
  let retained = Session.find_resource session path in
  match retained with
  | Some (id, controller) when Editor.is_dirty (Controller.editor controller) ->
    Error
      (sprintf "%s has unsaved changes; save or undo them first; nothing written"
         (buffer_label session id))
  | Some _ | None ->
    (match Text_buffer.of_string text with
     | Error invalid ->
       Error
         (sprintf "cannot write %s: %s" path (Text_buffer.Invalid_text.to_string_hum invalid))
     | Ok text ->
       (match File_io.write path text with
        | Error error -> Error (sprintf "Failed to write %s: %s" path (Error.to_string_hum error))
        | Ok () ->
          Ok
            (match retained with
             | None -> session
             | Some _ -> fst (Session.reconcile session ~under:[ path ]))))
;;

(* Open a view's [location] as a picker opens a file: the file tab replaces a view
   tab, focus returns to the editor area (the other pane beside a split view), and the
   cursor goes to the line, clamped to the file. With [contents], the file is written
   first ([write_contents]). A failure is the view's notice. *)
let open_location t ~width ~height ~source
      ({ path; line; bsc_column; contents } : View_registry.Location.t)
  =
  let failed text =
    pane_notice t ~source
      (Cobalt_file_picker.Model.Candidate.display_text
         (sprintf "%s: %s" (Host.spec t.host source).title text))
  in
  let session =
    match contents with
    | None -> Ok (session t)
    | Some text -> write_contents t ~path text
  in
  let position controller =
    match line, bsc_column with
    | Some line, Some column ->
      let editor = Controller.editor controller in
      if Editor.is_dirty editor then Or_error.error_string "Unsaved buffer; save and run BSC again"
      else Or_error.map (Bsc.offset ~path (Editor.text editor) ~line ~column) ~f:Option.some
    | _ -> Ok None
  in
  match
    Result.bind session ~f:(fun session ->
      Session.open_or_activate ~must_exist:true
        ~validate:(fun controller -> Or_error.map (position controller) ~f:ignore) session path
      |> Result.map_error ~f:Error.to_string_hum)
  with
  | Error text -> failed text
  | Ok (session, _) ->
    let session =
      match line, bsc_column, Session.active_controller session with
      | Some _, Some _, Some controller ->
        let offset = position controller |> Or_error.ok_exn |> Option.value_exn in
        Session.replace_active session (Controller.place_cursor controller offset |> Or_error.ok_exn)
      | Some line, None, Some controller ->
        let lines = Text_buffer.line_count (Editor.text (Controller.editor controller)) in
        (match
           Controller.jump controller ~line:(Int.clamp_exn line ~min:1 ~max:(Int.max 1 lines))
             ~column:1
         with
         | Ok controller -> Session.replace_active session controller
         | Error _ -> session)
      | _ -> session
    in
    adopt_session_state (return_to_document (file_tab t)) session ~width ~height
;;

(* A view's [Outcome.reconcile]: the session rereads the retained file buffers within
   [roots] ([Session.reconcile], synchronous). Adopting the result keeps focus, the
   active tab and the scroll (buffer ids are unchanged); nothing is adopted when
   nothing changed. *)
let reconcile_buffers t ~width ~height roots =
  if List.is_empty roots
  then t
  else (
    let session, (reconciled : Session.Reconciled.t) =
      Session.reconcile (session t) ~under:roots
    in
    if List.is_empty
         (reconciled.reloaded @ reconciled.missing @ reconciled.dirty @ reconciled.busy
          @ List.map reconciled.failed ~f:fst)
    then t
    else adopt_session_state ~keep_view_tab:true t session ~width ~height)
;;

(* A view's [Outcome.save]: write each path's retained file buffer now, in order, as
   [:w] does. The first failure stops there, with the view's error; [false] then
   (the outcome's jobs must not run). Focus and the active tab stay. *)
let save_buffers t ~width ~height ~source ~footer paths =
  List.fold_until paths ~init:t ~finish:(fun t -> t, true) ~f:(fun t path ->
    let fail t text =
      Continue_or_stop.Stop
        ( view_error t ~source ~footer
            (sprintf "%s: %s; nothing ran" (view_title t source) text)
        , false )
    in
    let session = session t in
    match Session.find_resource session path with
    | None -> fail t (sprintf "%s is not open in a buffer" path)
    | Some (id, _) ->
      let session, result = Session.save_buffer session id in
      let t = adopt_session_state ~keep_view_tab:true ~keep_focus:true t session ~width ~height in
      (match result with
       | Ok () -> Continue_or_stop.Continue t
       | Error error -> fail t (Error.to_string_hum error)))
;;

(* After [dispose] closed the buffer the user was in: the disposing view, where it is
   placed, takes focus (its tab activated, its split or band pane focused). *)
let focus_disposing t ~width ~height id =
  match View_registry.placement t.views id with
  | Some Tab -> show_view_tab t ~width ~height id
  | Some (Split | Band) when available t ~width ~height id ->
    let current = focused_view t ~width ~height in
    let t = if View_id.equal current id then t else leave t current in
    { t with host = Host.focus t.host id; controller = Controller.cancel_pending t.controller }
  | Some (Hidden | Split | Band) | None -> t
;;

(* A view's [Outcome.dispose]: close each path's retained buffer, discarding unsaved
   changes, and delete the file. Closing the buffer the user is in moves focus to the
   view ([focus_disposing]); otherwise neither focus nor the active tab moves. *)
let dispose_files t ~width ~height ~source ~footer paths =
  if List.is_empty paths
  then t
  else (
    let normalize = Session.normalize t.session in
    let disposed = List.map paths ~f:normalize in
    let user_in =
      Option.exists (input_buffer t ~width ~height) ~f:(fun id ->
        Option.exists (Session.find (session t) id) ~f:(fun controller ->
          Option.exists (Editor.path (Controller.editor controller)) ~f:(fun path ->
            List.mem disposed (normalize path) ~equal:String.equal)))
    in
    let t =
      List.fold disposed ~init:t ~f:(fun t path ->
        let t =
          match Session.find_resource (session t) path with
          | None -> t
          | Some (id, _) ->
            fst
              (close_buffer_state ~keep_focus:(not user_in) t ~width ~height id ~force:true)
        in
        match File_io.remove path with
        | Ok () -> t
        | Error error ->
          view_error t ~source ~footer
            (sprintf "%s: could not delete %s: %s" (view_title t source) path
               (Error.to_string_hum error)))
    in
    if user_in then focus_disposing t ~width ~height source else t)
;;

(* A signalled action's outcome ([View_registry.Signal]): applied without moving focus
   or touching the focused view's capture state, in the order controller, reconcile,
   notice, open_file, save, jobs, dispose, ask (a failed save's error is the last
   word). A [`Post] notice goes to feedback
   only; [`Show], the effect and [return] are ignored; [open_file] and a question
   apply only while the view is focused (a question is withdrawn otherwise). Jobs
   whose id is in flight, or all of them after a failed save, are answered at once
   with their never-started report. Only [dispose] may move focus here; [show] is
   ignored ([request_view] applies it afterwards). *)
let rec apply_signal_outcome t ~width ~height ~source
          ({ View_registry.Outcome.controller; notice; jobs; reconcile; save; dispose; ask
           ; open_file; effect = _; return = _; show = _ } : _ View_registry.Outcome.t)
  =
  let t = reconcile_buffers { t with controller } ~width ~height reconcile in
  let t =
    match notice with
    | Some (`Post text) ->
      { t with
        controller =
          Controller.update_feedback t.controller
            (Notify
               { source = View_id.to_string source
               ; scope = path t
               ; severity = Info
               ; text
               ; history = false
               })
      }
    | Some (`Show _) | None -> t
  in
  let focused t = View_id.equal (focused_view t ~width ~height) source in
  let t =
    match open_file with
    | Some location when focused t -> open_location t ~width ~height ~source location
    | Some _ | None -> t
  in
  let t, saved = save_buffers t ~width ~height ~source ~footer:false save in
  let t = submit_jobs t ~width ~height ~source ~saved jobs in
  let t = dispose_files t ~width ~height ~source ~footer:false dispose in
  match ask with
  | None -> t
  | Some question when focused t -> open_ask t ~width ~height ~source question
  | Some _ -> { t with views = View_registry.withdraw t.views source }

(* Jobs go out unless their id is in flight, or [saved] is false (the outcome's save
   failed): those are answered with their never-started report instead. *)
and submit_jobs t ~width ~height ~source ~saved jobs =
  List.fold jobs ~init:t ~f:(fun t (job : Cobalt_vcs.Job.t) ->
    if (not saved) || Map.mem t.job_owners job.id
    then
      signal_view t ~width ~height source
        (View_registry.Signal.Job (Finished (Cobalt_vcs.Job.never_started job)))
    else
      { t with
        jobs = job :: t.jobs
      ; job_owners = Map.set t.job_owners ~key:job.id ~data:source
      })

(* Tell view [id] a signal; its action is performed in its own viewport. *)
and signal_view t ~width ~height id (signal : View_registry.Signal.t) =
  match
    View_registry.signal t.views id signal ~controller:t.controller ~context:(view_context t ~width ~height)
      ~rows:(minor_rows t ~width ~height id) ~width:(minor_width t ~width ~height id)
  with
  | views, None -> { t with views }
  | views, Some outcome ->
    apply_signal_outcome { t with views } ~width ~height ~source:id outcome
;;

(* What an adapter's action asks for, in order: the controller, reconciling buffers,
   a text effect, a notice, then returning to the document, showing its file tab
   over a view tab, then opening a file, then saving buffers, then its jobs (none
   after a failed save, whose error is then the last word), then disposing of files,
   then its question. *)
let apply_outcome t ~width ~height ~source
      { View_registry.Outcome.controller
      ; effect
      ; notice
      ; return
      ; open_file
      ; jobs
      ; reconcile
      ; save
      ; dispose
      ; ask
      ; show = _
      }
  =
  let t = reconcile_buffers { t with controller } ~width ~height reconcile in
  let t = text_effect t ~source effect in
  let t =
    match notice with
    | None -> t
    | Some (`Post text) -> pane_notice t ~source text
    | Some (`Show text) -> { t with host = Host.with_notice t.host text }
  in
  let t = if return then return_to_document (file_tab t) else t in
  let t = Option.value_map open_file ~default:t ~f:(open_location t ~width ~height ~source) in
  let t, saved = save_buffers t ~width ~height ~source ~footer:true save in
  let t = submit_jobs t ~width ~height ~source ~saved jobs in
  let t = dispose_files t ~width ~height ~source ~footer:true dispose in
  Option.value_map ask ~default:t ~f:(open_ask t ~width ~height ~source)
;;

(* A runner's event for a job in flight goes to the view that submitted it; [Finished]
   ends the job's ownership first, so the view may reuse nothing but can submit
   anew. Events of unknown jobs are dropped. *)
let receive_job t ~width ~height (event : Cobalt_vcs.Event.t) =
  let id = Cobalt_vcs.Event.job event in
  match Map.find t.job_owners id with
  | None -> t
  | Some owner ->
    let t =
      match event with
      | Finished _ -> { t with job_owners = Map.remove t.job_owners id }
      | Started _ | Output _ -> t
    in
    signal_view t ~width ~height owner (View_registry.Signal.Job event)
;;

(* A batch of runner events, then one synchronization. *)
let receive_jobs t ~width ~height events =
  synchronize
    (List.fold events ~init:t ~f:(fun t event -> receive_job t ~width ~height event)
     |> validate_bsc)
    ~width ~height
;;

(* After an input: [Shown] to views placed since they were last signalled, then one
   [Saved] with the files the input saved and then the paths its directory saves
   changed, to every installed view; then one synchronization if any view was told
   something. The active controller's save, if any, is moved into the session first
   (as [take_source_requests] does), so repeated saves of one buffer each count. *)
let signal_views t ~width ~height =
  let placed =
    List.filter_map (View_registry.placements t.views) ~f:(fun (id, placement) ->
      Option.some_if (not (View_registry.Placement.equal placement Hidden)) id)
  in
  let newly_shown =
    List.filter placed ~f:(fun id -> not (List.mem t.shown id ~equal:View_id.equal))
  in
  let t = { t with shown = placed } in
  let t =
    match Controller.take_saved t.controller with
    | _, None -> t
    | _, Some _ ->
      let session = session t in
      { t with
        session
      ; controller = Option.value (Session.active_controller session) ~default:t.controller
      }
  in
  let saved = Session.saved t.session in
  let changes = Session.directory_changes t.session in
  let fresh =
    List.map (List.drop saved t.saves_signalled) ~f:(fun (saved : Controller.Saved.t) ->
      saved.path)
    @ List.drop changes t.changes_signalled
  in
  let t =
    { t with
      saves_signalled = List.length saved
    ; changes_signalled = List.length changes
    }
  in
  let signals =
    List.map newly_shown ~f:(fun id -> id, View_registry.Signal.Shown)
    @
    match fresh with
    | [] -> []
    | paths ->
      List.map (View_registry.ids t.views) ~f:(fun id -> id, View_registry.Signal.Saved paths)
  in
  if List.is_empty signals
  then t
  else
    synchronize
      (List.fold signals ~init:t ~f:(fun t (id, signal) ->
         signal_view t ~width ~height id signal))
      ~width ~height
;;

(* Close the question float, refocus the view that asked (or return to the document
   when it is gone), and deliver [answer] to it. *)
let answer_ask t ~width ~height answer =
  match ask_origin t with
  | None -> return_to_document t
  | Some origin ->
    let t = close_ask t in
    let t =
      if available t ~width ~height origin
      then { t with host = Host.focus t.host origin }
      else return_to_document t
    in
    (match
       View_registry.answer t.views origin answer ~controller:t.controller ~context:(view_context t ~width ~height)
         ~rows:(minor_rows t ~width ~height origin) ~width:(minor_width t ~width ~height origin)
     with
     | views, None -> { t with views }
     | views, Some outcome -> apply_outcome { t with views } ~width ~height ~source:origin outcome)
;;

(* A local command by name, as its keys would run it: only in the focused view. *)
let run_view_command t ~width ~height id command =
  let title =
    if View_registry.installed t.views id then (Host.spec t.host id).title
    else View_id.to_string id
  in
  if not (View_id.equal (focused_view t ~width ~height) id)
  then { t with host = Host.with_notice t.host (sprintf "%s is not focused; nothing ran" title) }
  else (
    match
      View_registry.run t.views id command ~controller:t.controller ~context:(view_context t ~width ~height)
        ~rows:(minor_rows t ~width ~height id) ~width:(minor_width t ~width ~height id)
    with
    | Error error -> pane_notice t ~source:id (Error.to_string_hum error)
    | Ok (views, outcome) -> apply_outcome { t with views } ~width ~height ~source:id outcome)
;;

(* Enter a view through the same capture transition for keyboard and pointer. *)
let enter_view t ~width ~height id ~show =
  let title = (Host.spec t.host id).title in
  let current = focused_view t ~width ~height in
  if not (Mode.equal (Editor.mode (Controller.editor t.controller)) Normal)
  then
    { t with
      host =
        Host.with_notice t.host
          (sprintf "Leave Insert/Visual mode before focusing %s" (String.lowercase title))
    }
  else (
    let t = show { t with controller = Controller.cancel_pending t.controller } in
    if not (available t ~width ~height id)
    then { t with host = Host.with_notice t.host (title ^ " cannot fit in compact/zen layout") }
    else (
      let t = leave t current in
       { t with host = Host.focus t.host id }))
;;

(* Keyboard focus commands toggle; clicking an already focused view does not. *)
let toggle_focus t ~width ~height id ~show =
  if View_id.equal (focused_view t ~width ~height) id
  then return_to_document t
  else enter_view t ~width ~height id ~show
;;

(* The palette entries for [origin]'s local commands, first in the palette, with
   their keys as shortcuts. Ids are [local.<view>.<command>]; a malformed name is left
   out rather than refusing the palette. *)
let local_entries t origin =
  match origin with
  | None -> []
  | Some view ->
    let title = (Host.spec t.host view).title in
    View_registry.commands t.views view
    |> List.filter ~f:(fun (command : Cobalt_tile.Local_command.t) ->
      Cobalt_tile.Local_command.valid_name command.name
      && Cobalt_tile.Local_command.valid_name (View_id.to_string view)
      && not (String.is_empty (String.strip command.description)))
    |> List.stable_dedup ~compare:(fun (a : Cobalt_tile.Local_command.t) b ->
      String.compare a.name b.name)
    |> List.map ~f:(fun (command : Cobalt_tile.Local_command.t) ->
      ( Cobalt_palette.Catalog.Entry.create
          ~id:(sprintf "local.%s.%s" (View_id.to_string view) command.name)
          ~title:(sprintf "%s: %s" title command.description)
          ~keywords:[ "local"; String.lowercase title; command.name ]
          (View (Run_view_command { view; command = command.name }))
      , command.keys ))
;;

(* Open the palette for the document, focused, including in zen. It needs a framed
   query and result row. Over a registered view (or its help) it lists that view's
   local commands first and keeps the view as it is, to run one there; any other
   command, or closing, returns to the document as before. From another view it
   leaves that view. Refusal does not disturb the current focus. *)
let open_theme_picker t ~width ~height =
  if t.external_appearance
  then (
    let text = "Appearance is managed by the host" in
    { t with host = Host.with_notice t.host text
    ; controller = Controller.update_feedback t.controller
        (Notify { source = "appearance"; scope = None; severity = Info; text; history = false })
    })
  else (
    let t = finalize_completion t in
    if not (Mode.equal (Editor.mode (Controller.editor t.controller)) Normal)
       || Host.pasting t.host || Option.is_none (palette_placement ~width ~height)
    then { t with host = Host.with_notice t.host
      "Themes unavailable: finish paste, leave Insert/Visual, and allow at least 14 columns and 4 rows" }
    else
      let previous = match t.theme_picker with Some _ -> t.theme_picker_return
        | None -> focused_view t ~width ~height in
      let t = List.fold (leave_ids t) ~init:t ~f:leave in
      let picker = Theme_picker_tile.create t.theme in
      let t = { t with theme_picker = Some picker; theme_picker_return = previous
        ; host = Host.focus t.host Theme_picker_tile.id
        ; controller = Controller.cancel_pending t.controller } in
      { t with theme_picker = Some (Theme_picker_tile.fit picker
        ~rows:(minor_rows t ~width ~height Theme_picker_tile.id)) })
;;

let navigation_notice t text =
  { t with host = Host.with_notice t.host text
    ; controller = Controller.update_feedback t.controller
        (Notify { source = "navigation"; scope = None; severity = Info; text; history = false }) }
;;

let current_location t =
  Option.map (Editor.path (Controller.editor t.controller)) ~f:(fun path ->
    { Jump_history.path = Session.normalize t.session path
    ; offset = Editor.cursor (Controller.editor t.controller) })
;;

let disk_version = Navigation_file_stamp.read
;;

let reveal_navigation t ~width ~height ~path ~offset =
  let position = ref None in
  let validate controller =
    let open Or_error.Let_syntax in
    let%bind offset = offset (Controller.editor controller) in
    let%map _ = Editor.go_to_offset (Controller.editor controller) offset in
    position := Some offset in
  match Session.open_or_activate ~must_exist:true ~validate (session t) path with
  | Error error -> Error error
  | Ok (session, _) ->
    let controller = Option.value_exn (Session.active_controller session) in
    let offset = Option.value_exn !position in
    (match Controller.jump_offset controller offset with
     | Error error -> Error error
     | Ok controller ->
       let session = Session.replace_active session controller in
       let t = dismiss_navigation t in
       Ok (adopt_session_state (file_tab t) session ~width ~height))
;;

let jump_target t ~width ~height (target : Query.target) =
  let origin = current_location t in
  let offset editor =
    if Option.exists t.navigation ~f:(fun origin -> Query.equal_kind origin.request.kind Companion_files)
    then Ok (Editor.cursor editor) else
    let text = Text_buffer.to_string (Editor.text editor) in
    let range (range : Query.range) =
      match Query.offset target.encoding ~text range.start, Query.offset target.encoding ~text range.stop with
      | Some start, Some stop when start <= stop -> Some (start, stop)
      | _ -> None in
    match range target.range, range target.selection with
    | Some (start, stop), Some (selected, selected_stop)
        when start <= selected && selected_stop <= stop -> Ok selected
    | _ -> Or_error.error_string "Invalid navigation destination range" in
  match reveal_navigation t ~width ~height ~path:target.path ~offset with
  | Error error -> navigation_notice (dismiss_navigation t) (Error.to_string_hum error)
  | Ok t ->
    (match origin, current_location t with
     | Some origin, Some destination ->
       { t with jump_history = Jump_history.record t.jump_history ~origin ~destination }
     | _ -> t)
;;

let traverse_navigation t ~width ~height ~forward =
  if not (snippet_insertion_available t)
     || not (View_id.equal (focused_view t ~width ~height) document_id)
  then t else
  match current_location t with
  | None -> navigation_notice t "Jump history requires a named document"
  | Some current ->
    let peek = if forward then Jump_history.peek_forward else Jump_history.peek_back in
    match peek t.jump_history ~current with
    | None -> navigation_notice t "No further jump history"
    | Some (destination, jump_history) ->
      match reveal_navigation t ~width ~height ~path:destination.path
          ~offset:(fun _ -> Ok destination.offset) with
      | Error error -> navigation_notice t (Error.to_string_hum error)
      | Ok t -> { t with jump_history }
;;

let start_navigation t ~width ~height kind =
  let t = dismiss_signature (dismiss_navigation t) in
  let editor = Controller.editor t.controller in
  if not (snippet_insertion_available t)
     || not (View_id.equal (focused_view t ~width ~height) document_id)
     || Option.is_some (active_tab_view t)
  then navigation_notice t "Navigation requires a Normal document"
  else match Editor.path editor with
  | None -> navigation_notice t "Navigation requires a named document"
  | Some _ when not t.source_attached -> navigation_notice t "Language source unavailable"
  | Some path ->
    let serial = t.navigation_serial + 1 in
    let owner = Session.context_id t.session in
    let generation = Option.bind owner ~f:(Session.source_generation t.session)
      |> Option.value ~default:0 in
    let token = { Completion.Token.resource = Session.normalize t.session path
      ; generation; revision = Editor.revision editor; request = serial } in
    let request = { Query.token; cursor = Editor.cursor editor; kind } in
    { t with navigation_serial = serial
      ; navigation = Some { request; owner; document = Controller.document_id t.controller }
      ; controller = Controller.cancel_pending t.controller
      ; source_commands = Query request :: t.source_commands }
;;

let start_signature t ~automatic ~character ~retrigger =
  let t = dismiss_signature t in
  let editor = Controller.editor t.controller in
  if not (signature_available t) then t
  else match Editor.path editor with
  | None -> if automatic then t else navigation_notice t "Signature help requires a named document"
  | Some _ when not t.source_attached ->
    if automatic then t else navigation_notice t "Language source unavailable"
  | Some path ->
    let t = dismiss_navigation t in
    let serial = t.signature_serial + 1 in
    let owner = Session.context_id t.session in
    let generation = Option.bind owner ~f:(Session.source_generation t.session)
      |> Option.value ~default:0 in
    (* Disjoint serial domain also protects against replies from Normal navigation. *)
    let token = { Completion.Token.resource = Session.normalize t.session path
      ; generation; revision = Editor.revision editor; request = -serial } in
    let request = { Query.token; cursor = Editor.cursor editor
      ; kind = Signature_help { automatic; character; retrigger } } in
    { t with signature_serial = serial
      ; controller = if automatic then t.controller else Controller.cancel_pending t.controller
      ; signature = Some { origin = { request; owner; document = Controller.document_id t.controller }
          ; mode = Editor.mode editor; help = None; active = retrigger }
      ; source_commands = Query request :: t.source_commands }
;;

let source_serves t source resource =
  match t.servers with
  (* Direct/unmanaged sources have no inventory; retain conservative invalidation
     until the manager supplies an authoritative attachment snapshot. *)
  | None -> true
  | Some servers -> List.exists servers ~f:(fun server ->
      String.equal server.Cobalt_error.Source_event.Server.source source
      && List.mem server.resources resource ~equal:String.equal)
;;

let invalidate_source t source =
  let t = if Option.exists t.signature ~f:(fun s ->
    source_serves t source s.origin.request.token.resource) then dismiss_signature t else t in
  let completion = Option.first_some t.completion
    (Option.map t.completion_acceptance ~f:(fun pending -> pending.session)) in
  let t = if Option.exists completion ~f:(fun c -> source_serves t source c.token.resource)
    then dismiss_completion t else t in
  let affected = Option.exists t.navigation ~f:(fun origin ->
    match t.instance_origin with
    | Some context -> String.equal context.source source
    | None -> source_serves t source origin.request.token.resource) in
  let t = if affected then dismiss_navigation t else t in
  { t with active_instance = Option.filter t.active_instance ~f:(fun context ->
      not (String.equal context.source source)) }
;;

let receive_navigation t (reply : Query.reply) =
  match reply.kind with
  | Signature_help { automatic; _ } ->
    (match t.signature with
     | Some s when signature_current t s
         && Completion.Token.equal s.origin.request.token reply.token
         && s.origin.request.cursor = reply.cursor
         && Query.equal_kind s.origin.request.kind reply.kind ->
       (match reply.result with
        | Signature_result (Some help) when not (List.is_empty help.signatures) ->
          { t with signature = Some { s with help = Some (Signature_overlay.create help); active = true } }
        | Failed text when not automatic -> navigation_notice (dismiss_signature t) text
        | _ -> dismiss_signature t)
     | _ -> t)
  | _ ->
  (* Mutation is connection-wide even if its originating cursor has moved. *)
  let t = match reply.result with
    | Instance_activated _ when source_serves t reply.source
        (Option.value (Editor.path (Controller.editor t.controller)) ~default:"") ->
      let current_activation = Option.exists t.navigation ~f:(fun origin ->
        Completion.Token.equal origin.request.token reply.token
        && Query.equal_kind origin.request.kind reply.kind
        && navigation_current t origin) in
      let t = dismiss_completion { t with active_instance = None } in
      if current_activation then t else dismiss_navigation t
    | _ -> t in
  match t.navigation with
  | Some origin when navigation_current t origin
      && Completion.Token.equal origin.request.token reply.token
      && origin.request.cursor = reply.cursor && Query.equal_kind origin.request.kind reply.kind
      && View_id.equal (Host.focused t.host ~available:(fun _ -> true)) document_id
      && Option.is_none t.hover && Option.is_none t.destinations && Option.is_none t.instances ->
    let width, height = Option.value t.fitted_dimensions ~default:(80, 24) in
    (match reply.result with
     | Failed text -> navigation_notice (dismiss_navigation t) text
     | Hover_result None -> navigation_notice (dismiss_navigation t) "No hover information"
     | Locations [] -> navigation_notice (dismiss_navigation t)
         (match reply.kind with References -> "No references found"
          | Instantiation -> "No instantiation location (top-level or unavailable)"
           | _ -> "No destinations found")
     | Signature_result _ -> t
     | Companions paths ->
       let paths = List.dedup_and_sort paths ~compare:String.compare in
       (match paths with
        | [] -> navigation_notice (dismiss_navigation t) "No existing counterpart files"
        | [path] ->
          let offset editor = Ok (Editor.cursor editor) in
          let origin = current_location t in
          (match reveal_navigation t ~width ~height ~path ~offset with
           | Error error -> navigation_notice (dismiss_navigation t) (Error.to_string_hum error)
           | Ok t ->
             (match origin, current_location t with
              | Some origin, Some destination ->
                { t with jump_history = Jump_history.record t.jump_history ~origin ~destination }
              | _ -> t))
        | paths ->
          let position = { Query.line = 0; character = 0 } in
          let range = { Query.start = position; stop = position } in
          let targets = List.map paths ~f:(fun path ->
            { Query.path; range; selection = range; encoding = Utf8 }) in
          { t with destinations = Some (Destination_picker_tile.with_title
              (Destination_picker_tile.create targets) "Choose counterpart")
            ; navigation_preview = None; navigation_preview_key = None
            ; host = Host.focus t.host Destination_picker_tile.id })
     | Locations [target] when not (Query.equal_kind reply.kind References) -> jump_target t ~width ~height target
     | Instance_activated activated ->
       let context = Option.filter t.instance_origin ~f:(fun context ->
         String.equal context.source reply.source
         && String.equal context.module_name activated.module_name
         && match origin.request.kind with
            | Activate_instance selected -> Query.equal_instance_activated selected activated
            | _ -> false) in
       let t = dismiss_navigation t in
       (match context with
        | None -> t
        | Some context -> navigation_notice
            { t with active_instance = Some { context with hier_path = Some activated.hier_path } }
            ("Instance: " ^ activated.hier_path))
     | Instance_list list ->
       if List.is_empty list.instances then navigation_notice (dismiss_navigation t) "No instances found"
       else if Option.is_none (palette_placement ~width ~height) then
         navigation_notice (dismiss_navigation t) "Instances cannot fit"
       else
         let context = { origin; source = reply.source; module_name = list.module_name
            ; module_range = list.module_range; module_offsets = module_offsets t ~encoding:list.encoding list.module_range
           ; hier_path = None } in
         { t with instances = Some (Instance_picker_tile.create ~module_name:list.module_name
             ~active:list.active list.instances)
         ; instance_origin = Some context; host = Host.focus t.host Instance_picker_tile.id }
     | Hover_result (Some hover) ->
       if Option.is_none (palette_placement ~width ~height) then
         navigation_notice (dismiss_navigation t) "Hover cannot fit"
       else { t with hover = Some (Hover_tile.create hover); host = Host.focus t.host Hover_tile.id }
     | Locations targets ->
       if Option.is_none (palette_placement ~width ~height) then
         navigation_notice (dismiss_navigation t) "Destinations cannot fit"
       else
         let destination_versions = List.fold targets ~init:String.Map.empty ~f:(fun versions target ->
           let path = Session.normalize t.session target.Query.path in
           if Map.mem versions path then versions else
           match Session.find_resource (session t) path with
           | None -> Map.set versions ~key:path ~data:(On_disk (disk_version path))
           | Some (_, controller) -> Map.set versions ~key:path
               ~data:(Retained (Controller.document_id controller, Editor.revision (Controller.editor controller)))) in
         let picker = Destination_picker_tile.create targets in
         let picker = if Query.equal_kind reply.kind References
           then Destination_picker_tile.with_title picker "Find references" else picker in
          { t with destinations = Some picker; destination_versions
          ; navigation_preview = None; navigation_preview_key = None
          ; host = Host.focus t.host Destination_picker_tile.id })
  | _ -> t
;;

let open_snippet_picker t ~width ~height =
  if not (snippet_insertion_available t)
     || Option.is_some (active_tab_view t)
     || not (View_id.equal (focused_view t ~width ~height) document_id)
     || Option.is_none (palette_placement ~width ~height)
  then { t with host = Host.with_notice t.host "Insert snippet unavailable in this view or allocation" }
  else
    let editor = Controller.editor t.controller in
    let snapshot = { owner = Session.context_id t.session
      ; document = Controller.document_id t.controller
      ; revision = Editor.revision editor; cursor = Editor.cursor editor
      ; mode = Editor.mode editor } in
    let picker = Snippet_picker_tile.create
        (Cobalt_completion.User_snippets.available t.user_snippets ~path:(Editor.path editor)) in
    let t = List.fold (leave_ids t) ~init:t ~f:leave in
    let t = { t with snippet_picker = Some picker; snippet_picker_snapshot = Some snapshot
      ; controller = Controller.cancel_pending t.controller
      ; host = Host.focus t.host Snippet_picker_tile.id } in
    { t with snippet_picker = Some (Snippet_picker_tile.fit picker
        ~rows:(minor_rows t ~width ~height Snippet_picker_tile.id)) }
;;

let accept_snippet_picker t (item : Cobalt_completion.User_snippets.item) =
  if not (snippet_picker_current t) then dismiss_snippet_picker t else
  let t = dismiss_snippet_picker t in
  let controller, _, _ = Controller.dispatch (Controller.cancel_pending t.controller)
      [ Editor (Enter_insert Before_cursor) ] in
  let editor = Controller.editor controller in
  let text = Editor.text editor and cursor = Editor.cursor editor in
  match Cobalt_completion.User_snippets.instantiate t.user_snippets ~id:item.declaration.id
      ~path:(Editor.path editor) ~text ~cursor with
  | Error error -> pane_notice t ~source:Snippet_picker_tile.id (Error.to_string_hum error)
  | Ok candidate ->
    (* An explicit insertion has no completion prefix. Apply its zero-width edit
       in the ordinary insert undo group, then share accepted-snippet activation. *)
    match Controller.apply_insert_edits controller ~expected_revision:(Editor.revision editor)
        ~edits:[[candidate.primary]] ~cursor:(cursor + candidate.cursor) with
    | Error error -> pane_notice t ~source:Snippet_picker_tile.id (Error.to_string_hum error)
    | Ok controller ->
      let t = { t with controller = Controller.cancel_pending controller } in
      Option.value_map candidate.snippet ~default:t ~f:(fun template ->
        activate_snippet t template ~base:cursor)
;;

let workspace_caller t id =
  let rec underlying seen id =
    if List.mem seen id ~equal:View_id.equal then document_id else
    let origin =
      if View_id.equal id File_picker_tile.id then Some t.file_picker_return
      else if View_id.equal id Line_picker_tile.id then Some t.line_picker_return
      else if View_id.equal id Content_picker_tile.id then Some t.content_picker_return
      else if View_id.equal id Theme_picker_tile.id then Some t.theme_picker_return
      else if View_id.equal id Snippet_picker_tile.id || View_id.equal id Hover_tile.id
           || View_id.equal id Destination_picker_tile.id || View_id.equal id Instance_picker_tile.id
           || View_id.equal id Waveform_tile.id
      then Some document_id
      else float_origin t id in
    match origin with
    | Some origin -> underlying (id :: seen) origin
    | None when is_ask id || View_id.equal id Help_tile.id -> document_id
    | None -> id
  in
  underlying [] id
;;

let workspace_target t ~width ~height id =
  let w = workspace t ~width ~height in
  let rendered = w.document.rect.width > 0 && w.document.rect.height > 0 in
  if View_id.equal id document_id then
    if not rendered then None
    else match active_tab_view t with
    | Some id when not (bare t) ->
      Option.map (tab_view_layout t w) ~f:(fun _ -> View id)
    | _ ->
      if Option.is_some (Session.input_directory t.session) && Option.is_none (side_layout t ~width ~height)
      then Option.map (Session.input_directory t.session) ~f:(fun d -> Directory d.id)
       else Option.map (Session.active_id t.session) ~f:(fun id ->
         Editor (id, Session.active_editor_secondary t.session))
  else if View_id.equal id directory_id then
    Option.bind (side_layout t ~width ~height) ~f:(fun _ ->
      Option.map (Session.directory_buffer t.session) ~f:(fun d -> Directory d.id))
  else if View_id.equal id Terminal_tile.id then
    Option.map (terminal_layout t ~width ~height) ~f:(fun _ -> Terminal t.terminal_number)
  else
    Option.map (view_layout_in t w id) ~f:(fun _ -> View id)
;;

let open_palette t ~width ~height =
  let t = finalize_completion t in
  let notice text = { t with host = Host.with_notice t.host text } in
  let editor = Controller.editor t.controller in
  if not (has_document t)
  then notice "No file open; Space q quits the session"
  else if not (Mode.equal (Editor.mode editor) Normal)
  then notice "Leave Insert/Visual mode before opening the command palette"
  else if Option.is_none (palette_placement ~width ~height)
  then notice "Command palette cannot fit; needs at least 14 columns and 4 rows"
  else (
    let current = focused_view t ~width ~height in
    let caller = workspace_caller t current in
    let tile = workspace_target t ~width ~height caller in
    (* Help over a popup describes no view's commands; the popup is withdrawn. *)
    let origin =
      if View_registry.installed t.views current
      then Some current
      else
        Option.filter (Option.map t.help ~f:Help_tile.origin) ~f:(View_registry.installed t.views)
    in
    let local = local_entries t origin in
    let globals =
      Cobalt_palette.Catalog.entries Cobalt_palette.Catalog.default
      |> List.filter ~f:(fun entry ->
        not (List.exists [ View_command.Insert_demo_snippet; Insert_snippet ] ~f:(fun command ->
           Option.exists (Cobalt_palette.Catalog.Entry.action entry) ~f:(fun action ->
             Keymap.Action.equal action (View command))))
        || (snippet_insertion_available t && View_id.equal current document_id))
      |> Cobalt_palette.Catalog.create |> Or_error.ok_exn
    in
     let catalog =
      Cobalt_palette.Catalog.create
         (List.map local ~f:fst @ Cobalt_palette.Catalog.entries globals
            @ (if t.standalone_layouts then layout_entries t else [])
           @ [ silver_test_entry t.silver_test ]
           @ silver_stage_entries t
            @ Silver_kickoff_tile.palette_entries
                ~installed:(View_registry.installed t.views Silver_kickoff_tile.id)
                ~review_installed:(View_registry.installed t.views Silver_kickoff_tile.review_id)
          @ (if Option.is_some t.silver_project_root then [ silver_connect_entry ] else [])
          @ if Option.is_some t.silver_auto_root then [ silver_reconnect_entry ] else [])
      |> Result.ok |> Option.value ~default:globals
       |> fun catalog ->
       (* A hosted Silver workspace declares its exact navigation aliases.
          Delegate only when this screen has no local destination. *)
       let delegate_aliases =
         if not t.hosted_silver_navigation then []
         else List.filter_map
           [ Silver_overview_tile.id, "silver-overview.focus", "ov"
           ; Silver_stage_tile.id, silver_stage_open_id, "st"
           ]
           ~f:(fun (view, id, alias) ->
             Option.some_if (not (View_registry.installed t.views view))
               (Cobalt_palette.Catalog.Id.of_string id, alias))
       in
       Cobalt_palette.Catalog.with_host_commands ~delegate_aliases catalog t.host_commands
    in
    let palette =
      Palette_tile.create
        catalog
        { mode = Editor.mode editor }
        ~token:document_id
        ~bindings:(Bindings.to_list (Keymap.bindings (Controller.keymap t.controller)))
        ~shortcuts:
          (List.map local ~f:(fun (entry, keys) -> Cobalt_palette.Catalog.Entry.id entry, keys))
    in
    let t =
       { (if View_registry.installed t.views current || View_id.equal current Terminal_tile.id
         then t
         else leave (leave t current) Popup_tile.id) with
        controller = Controller.cancel_pending t.controller
       ; palette = Some palette
       ; palette_origin = origin
         ; palette_caller = Some caller
         ; palette_return = Some (Option.value origin ~default:current)
         ; palette_tile = tile
       ; palette_silver_test = Some t.silver_test
       ; palette_silver_stage = Some t.silver_stage
      }
    in
    { t with
      host = Host.focus t.host Palette_tile.id
    ; palette =
        Some (Palette_tile.fit palette ~rows:(minor_rows t ~width ~height Palette_tile.id))
    })
;;

(* Reuse the query float, but its result identities now refer only to the
   captured target list, never to a later catalog with the same row index. *)
let open_silver_picker t ~width ~height =
  let targets =
    View_registry.find t.views Silver_overview_tile.key
    |> Option.value_map ~default:[] ~f:Silver_overview_tile.targets
  in
  match targets with
  | [] ->
    pane_notice (close_palette t ~width ~height) ~source:Silver_overview_tile.id
      "No test suites or variants are available; nothing ran"
  | targets ->
    let entries =
      List.mapi targets ~f:(fun i target -> sprintf "silver.pick.%d" i, target)
    in
    let catalog =
      List.map entries ~f:(fun (id, target) ->
        Cobalt_palette.Catalog.Entry.create_host ~id
          ~title:(Silver_overview_tile.Target.summary target) ())
      |> Cobalt_palette.Catalog.create |> Or_error.ok_exn
    in
    let palette =
      Palette_tile.create ~title:"Choose a Silver test" ~empty:"No matching tests"
        ~instructions:"Tab selects | Enter runs | Esc cancels" catalog { mode = Normal }
        ~token:document_id ~bindings:[]
      |> Palette_tile.fit ~rows:(minor_rows t ~width ~height Palette_tile.id)
    in
    { t with palette = Some palette; silver_picker = Some entries }
  ;;

let connection_catalog entries =
  List.map entries ~f:(fun (id, (row : Silver_overview_tile.Connection.row)) ->
    let title = Cobalt_file_picker.Model.Candidate.display_text row.title in
    Cobalt_palette.Catalog.Entry.create_host ~id ~title ())
  |> Cobalt_palette.Catalog.create |> Or_error.ok_exn
;;

let open_silver_connections t ~width ~height =
  let generation = t.silver_connection_generation + 1 in
  let palette =
    Palette_tile.create ~title:"Silver: Discover/Connect…" ~empty:"Looking for Silver shares…"
      ~instructions:"Tab chooses | Type URL for editor root | Enter connects | Esc cancels"
      (connection_catalog []) { mode = Normal } ~token:document_id ~bindings:[]
    |> Palette_tile.fit ~rows:(minor_rows t ~width ~height Palette_tile.id)
  in
  let t =
    map_view t Silver_overview_tile.key ~f:(fun tile ->
      Silver_overview_tile.enqueue tile (Connections generation))
  in
  { t with palette = Some palette; silver_connections = Some (generation, [])
  ; silver_connection_generation = generation }
;;

let receive_silver_connections t ~generation (lookup : Silver_overview_tile.Connection.lookup) =
  match t.silver_connections, t.palette with
  | Some (current, _), Some palette when generation = current ->
    let entries =
      List.mapi lookup.rows ~f:(fun i row -> sprintf "silver.share.%d" i, row)
    in
    let empty =
      let reason =
        Option.value lookup.error ~default:
          (if List.is_empty entries then "No Silver project shares" else "No matching Silver shares")
      in
      reason ^ " · type a URL for the editor root"
    in
    let host = Option.value_map lookup.error ~default:t.host ~f:(Host.with_notice t.host) in
    { t with silver_connections = Some (generation, entries)
    ; host
    ; palette = Some (Palette_tile.with_catalog palette (connection_catalog entries)
                      |> Fn.flip Palette_tile.with_empty empty) }
  | _ -> t
;;

let editor_slot_error t =
  match View_registry.split t.views, Session.editor_split t.session, Session.active_id t.session with
  | Some id, _, _ -> Some (sprintf "%s occupies the split; close it (Space s c) or move it to a tab first" (view_title t id))
  | _, Some _, _ -> Some "Two editors are already open; select a tab in the focused pane"
  | _, _, None -> Some "Open a file before splitting"
  | _ -> None
;;

(* A refused workspace request is visible from the editor as well as a
   captured view, whose footer might otherwise keep an older notice. *)
let workspace_notice t ~width ~height text =
  let t =
    { t with
      controller =
        Controller.update_feedback t.controller
          (Notify { source = "workspace"; scope = None; severity = Info; text; history = false })
    }
  in
  if View_id.equal (focused_view t ~width ~height) document_id
  then t
  else { t with host = Host.with_notice t.host text }
;;

let focus_workspace t id =
  { t with host = Host.focus (Host.return t.host) id
  ; controller = Controller.cancel_pending t.controller
  ; animation = Animation.create ~enabled:(Animation.enabled t.animation) }
;;

let restore_editor_workspace t ~width ~height =
  let session = session t in
  match Session.active_id session with
  | None -> workspace_notice t ~width ~height "No file editor to restore; nothing ran"
  | Some _ ->
    let current = focused_view t ~width ~height in
    (* A generic hide keeps the major tab selected. Clear its selection even
       when the host already reports document focus on the empty surface. *)
    let t = leave t current |> file_tab in
    let t =
      { t with
        hidden_tiles = List.filter t.hidden_tiles ~f:(function
          | Editor _ -> false
          | Directory _ | View _ | Terminal _ -> true)
      ; presentation =
          if suppress_workspace t && Option.is_some (Session.editor_split session)
          then Workspace else t.presentation
      ; rows = None
      }
    in
    let t =
      if Option.is_none (Session.input_directory session) then t
      else adopt_session_state ~keep_focus:true t (Session.focus_directory session false)
          ~width ~height
    in
    focus_workspace t document_id
;;

(* [~notify:false] (session restore) applies the same preset without its notice. *)
let apply_layout ?(notify = true) t ~width ~height (layout : View_command.Layout.t) =
  let workspace_notice t ~width ~height text =
    if notify then workspace_notice t ~width ~height text else t in
  if not t.standalone_layouts then
    workspace_notice t ~width ~height "Layout presets are only available in standalone Cobalt"
  else if View_command.Layout.equal layout Silver && not (silver_layout_available t) then
    workspace_notice t ~width ~height silver_layout_unavailable
  else (
    let band =
      match layout with
      | Silver -> silver_layout_band
      | Default -> [ Problems_tile.id; Report_tile.id; Silver_overview_tile.id ]
    in
    let layout_views =
      silver_layout_band
      @ [ Problems_tile.id; Report_tile.id; History_tile.id; Silver_kickoff_tile.review_id ]
    in
    (* A preset replaces the band and view tabs, not a retained two-file split or
       a split occupied by an unrelated view. Entries and their state stay live. *)
    let extra_split =
      Option.filter (View_registry.split t.views) ~f:(fun id ->
        not (List.mem layout_views id ~equal:View_id.equal))
    in
    let placements =
      List.map band ~f:(fun id -> id, View_registry.Placement.Band)
      @ Option.to_list (Option.map extra_split ~f:(fun id -> id, View_registry.Placement.Split))
    in
    let t =
      if Option.is_some (Session.active_id (session t)) then restore_editor_workspace t ~width ~height
      else focus_workspace (file_tab (leave t (focused_view t ~width ~height))) document_id
    in
    let hidden_tiles =
      List.filter t.hidden_tiles ~f:(function
        | View id -> Option.equal View_id.equal (Some id) extra_split
        | Directory _ | Editor _ | Terminal _ -> true)
    in
    let t =
      { t with
        views = View_registry.with_placements t.views placements
      ; workspace_prefs = { Workspace.Prefs.default with status_visible = true }
      ; other_status_size = 6
      ; presentation = Workspace
      ; bare_return = Workspace
      ; hide_tabs = false
      ; hidden_tiles
      ; rows = None
      ; last_layout = Some layout
      }
    in
    workspace_notice t ~width ~height
      (match layout with Silver -> "Layout: Silver" | Default -> "Layout: Default"))
;;

let fallback_workspace t ~width ~height ?preferred () =
  let w = workspace t ~width ~height in
  let matching = Option.filter preferred ~f:(fun id ->
    if View_id.equal id document_id then major_visible t && Option.is_none (active_tab_view t)
    else available t ~width ~height id) in
  let id = match matching with
    | Some id -> id
    | None ->
      match active_tab_view t with
      | Some id when available t ~width ~height id -> id
      | _ when w.document.rect.width > 0 && w.document.rect.height > 0 -> document_id
      | _ ->
        List.find_map w.minors ~f:(fun pane ->
          match pane.id with
          | Minor id when (Host.spec t.host id).focusable -> Some id
          | _ -> None)
        |> Option.value ~default:document_id
  in
  if View_id.equal id directory_id && Option.is_none (Session.input_directory t.session)
  then
    let session = Session.focus_directory (session t) true in
    focus_workspace (adopt_session_state ~keep_view_tab:true ~keep_focus:true t session ~width ~height) id
  else focus_workspace t id
;;

let hide_focused_tile t ~width ~height =
  let target =
    if Option.is_some t.palette then t.palette_tile
    else workspace_target t ~width ~height (workspace_caller t (focused_view t ~width ~height)) in
  let t = if Option.is_some t.palette then
      close_palette ~restore_workspace_caller:true t ~width ~height else t in
  let current = focused_view t ~width ~height in
  let caller = workspace_caller t current in
  let t = if View_id.equal current caller then t
    else focus_workspace (leave (leave t current) Popup_tile.id) caller in
  (* A captured buffer/terminal is not interchangeable with a newer tile in
     the same slot, even if the host focus ID is unchanged. *)
  match target, workspace_target t ~width ~height caller with
  | Some tile, Some live when equal_hidden_tile tile live ->
    let t =
      { t with hidden_tiles = tile :: t.hidden_tiles; toggle_pending = None
      ; host = Host.invalidate_paste t.host caller } in
    (match tile with
     | Terminal _ ->
       let previous = t.terminal_return in
       fallback_workspace (leave t Terminal_tile.id) ~width ~height ~preferred:previous ()
     | Editor _ ->
       let t =
          if Option.is_some (workspace t ~width ~height).second_editor then
            Result.ok (Session.focus_other_editor (session t))
            |> Option.value_map ~default:t ~f:(fun session ->
              adopt_session_state ~keep_view_tab:true ~keep_focus:true t session ~width ~height)
         else t in
       fallback_workspace t ~width ~height ()
     | Directory _ when View_id.equal caller directory_id ->
       let session = Session.focus_directory (session t) false in
       let t = adopt_session_state ~keep_view_tab:true ~keep_focus:true t session ~width ~height in
       fallback_workspace t ~width ~height ()
     | Directory _ | View _ -> fallback_workspace t ~width ~height ())
  | _ -> { t with host = Host.with_notice t.host "No focused workspace tile to hide" }
;;

let hidden_tile_exists t = function
  | View id when View_id.equal id status_id -> t.workspace_prefs.status_visible
  | View id -> Option.exists (View_registry.placement t.views id) ~f:(fun placement ->
      not (View_registry.Placement.equal placement Hidden))
  | Editor (id, _) | Directory id -> Session.has_buffer t.session id
  | Terminal number -> number = t.terminal_number || Map.mem t.terminal_sessions number
;;

let has_hidden_tile t = List.exists t.hidden_tiles ~f:(hidden_tile_exists t)

let unhide_tile t ~width ~height =
  let t = if Option.is_some t.palette then close_palette t ~width ~height else t in
  let release_focus t = fallback_workspace t ~width ~height
      ~preferred:(focused_view t ~width ~height) () in
  match List.filter t.hidden_tiles ~f:(hidden_tile_exists t) with
  | [] -> { t with hidden_tiles = []; host = Host.with_notice t.host "No hidden workspace tile" }
  | Terminal number :: rest ->
    (match Terminal_tile.placement_with_preferred ~preferred:t.terminal_preferred ~width ~height with
     | None -> { t with host = Host.with_notice t.host "Tile Term cannot fit; needs at least 20 columns and 6 rows" }
     | Some _ ->
       let previous = focused_view t ~width ~height in
       let t = if number = t.terminal_number then t else
           let t = flush_terminal_j t in
           load_terminal t number (save_terminal t) in
       focus_workspace { t with hidden_tiles = rest; terminal_visible = true; terminal_return = previous }
         Terminal_tile.id)
  | tile :: rest ->
    let t = { t with hidden_tiles = rest } in
    (match tile with
     | View id when Option.equal View_registry.Placement.equal
         (View_registry.placement t.views id) (Some Tab) ->
       let t = { t with tabs = Tab_strip.activate t.tabs (Some id) } in
       if available t ~width ~height id then focus_workspace t id else release_focus t
     | View id when available t ~width ~height id && (Host.spec t.host id).focusable ->
       focus_workspace t id
      | Editor (id, secondary) ->
        (* Restore the original pane when it is still present. In a single
           editor, a hidden tab is restored by selecting its buffer. *)
        let session = session t in
        let restored = if Bool.equal secondary (Session.active_editor_secondary session)
            || Option.is_none (Session.editor_split session)
          then Ok session else Session.focus_other_editor session in
        (match Or_error.bind restored ~f:(fun session -> Session.activate session id) with
        | Error _ -> release_focus t
        | Ok session -> focus_workspace
            (adopt_session_state ~keep_view_tab:true ~keep_focus:true (file_tab t) session ~width ~height)
            document_id)
     | Directory id when Option.exists (Session.directory_buffer t.session) ~f:(fun d ->
         Buffer_id.equal id d.id) && Option.is_some (side_layout t ~width ~height) ->
       fallback_workspace t ~width ~height ~preferred:directory_id ()
     | Directory id when Option.equal Buffer_id.equal (Session.context_id t.session) (Some id)
                         && Option.is_none (active_tab_view t) && major_visible t ->
       focus_workspace t document_id
     | Directory id ->
       let restored =
         Option.bind (Session.find_directory t.session id) ~f:(fun directory ->
           Result.ok (Session.show_directory (session t) directory.path)) in
       (match restored with
        | None -> release_focus t
        | Some session ->
          let t = adopt_session_state ~keep_view_tab:true ~keep_focus:true (file_tab t)
              session ~width ~height in
          if Option.is_some (side_layout t ~width ~height) then focus_workspace t directory_id
          else release_focus t)
     | View _ -> release_focus t
     | Terminal _ -> assert false)
;;

(* Provider assembly boundary. The frontend owns discovery; release cancels it
   on every close path, before queued session acceptance. *)
let can_open_file_picker t ~width ~height =
  not t.exited
  && Mode.equal (Editor.mode (Controller.editor t.controller)) Normal
   && Option.is_some (picker_placement ~width ~height)
  && not (Host.pasting t.host)
;;

let open_file_picker ?(split = false) t ~width ~height ~discovery ~release =
  let t = finalize_completion t in
  match (if split then editor_slot_error t else None) with
  | Some text -> release (); workspace_notice t ~width ~height text
  | None when not (can_open_file_picker t ~width ~height) ->
    release ();
    { t with host = Host.with_notice t.host
        "Files unavailable: finish paste, leave Insert/Visual, and allow at least 14 columns and 5 rows" }
  | None ->
    let previous = match t.file_picker with
      | Some _ -> t.file_picker_return
      | None -> focused_view t ~width ~height in
    let t = leave t (focused_view t ~width ~height) in
    let serial = t.split_picker_serial + Bool.to_int split in
    let origin = if split then Option.map (Session.active_id t.session) ~f:(fun id ->
      View_id.of_string (split_picker_token_prefix ^ Int.to_string serial), id) else None in
    let token = Option.value_map origin ~default:document_id ~f:fst in
    let picker = File_picker_tile.create ~token ~discovery in
    let t = { t with file_picker = Some picker; file_picker_release = release
      ; split_picker_origin = origin; split_picker_serial = serial
      ; file_picker_return = previous; controller = Controller.cancel_pending t.controller
      ; host = Host.focus t.host File_picker_tile.id } in
    File_picker_tile.fit picker ~rows:(minor_rows t ~width ~height File_picker_tile.id);
    t
;;

let open_line_picker t ~width ~height =
  let t = finalize_completion t in
  if not (can_open_file_picker t ~width ~height)
  then { t with host = Host.with_notice t.host
    "Document lines unavailable: finish paste, leave Insert/Visual, and allow at least 14 columns and 5 rows" }
  else (
    let previous = match t.line_picker with
      | Some _ -> t.line_picker_return
      | None -> focused_view t ~width ~height in
    let t = leave t (focused_view t ~width ~height) in
    let picker = Line_picker_tile.create t.controller in
    let t = { t with line_picker = Some picker; line_generation = t.line_generation + 1
      ; line_picker_return = previous; controller = Controller.cancel_pending t.controller
      ; host = Host.focus t.host Line_picker_tile.id } in
    Line_picker_tile.fit picker ~rows:(minor_rows t ~width ~height Line_picker_tile.id);
    t)
;;

let open_content_picker t ~width ~height ~snapshot ~release =
  let t = finalize_completion t in
  if not (can_open_file_picker t ~width ~height) then (release (); t)
  else (
    let previous = match t.content_picker with
      | Some _ -> t.content_picker_return
      | None -> focused_view t ~width ~height in
    let t = leave t (focused_view t ~width ~height) in
    let picker = Content_picker_tile.create ~token:document_id ~snapshot in
    let t = { t with content_picker = Some picker; content_picker_release = release
      ; content_picker_return = previous; controller = Controller.cancel_pending t.controller
      ; host = Host.focus t.host Content_picker_tile.id } in
    Content_picker_tile.fit picker ~rows:(minor_rows t ~width ~height Content_picker_tile.id);
    t)
;;

(* Close view [id] from any placement, through the registry. Its tab, if active,
   gives way to the active file tab; focus in it returns. *)
let close_view t ~width ~height id =
  let focused = View_id.equal (focused_view t ~width ~height) id in
  let t =
    { (reveal_tile t (View id)) with
      views = View_registry.close t.views id
    ; host = Host.invalidate_paste t.host id
    ; rows = None
    }
  in
  let t = if Option.is_some (active_tab_view t) then t else file_tab t in
  if focused then return_to_document t else t
;;

let split_needs = Workspace.min_document_width + Workspace.gap + Workspace.min_split_width
let editor_split_needs = 2 * Workspace.min_document_width + Workspace.gap

let refuse_view_split t ~width ~height =
  let text = "Two file editors occupy the split; close it first (Space s c)" in
  workspace_notice { t with host = Host.with_notice t.host text } ~width ~height text
;;

(* Move installed view [id] out of its placement into [placement]. A tab is added
   after the active entry and activated; tab and split views are focused when they
   can be shown. The notice says where the view went. *)
let place_view t ~width ~height id (placement : View_registry.Placement.t) =
  if View_registry.Placement.equal placement Split && Option.is_some (Session.editor_split t.session)
  then refuse_view_split t ~width ~height else
  let t = if View_registry.Placement.equal placement Hidden then t else
      leave_bare (reveal_tile t (View id)) in
  let title = view_title t id in
  let previous = View_registry.placement t.views id in
  let was_active_tab = Option.exists (active_tab_view t) ~f:(View_id.equal id) in
  let focus t =
    let current = focused_view t ~width ~height in
    if not (available t ~width ~height id)
    then t
    else (
      let t = if View_id.equal current id then t else leave t current in
      { t with host = Host.focus t.host id })
  in
  let notice text t = { t with host = Host.with_notice t.host text } in
  let t = { t with rows = None; controller = Controller.cancel_pending t.controller } in
  match placement with
  | Hidden -> notice (title ^ " closed") (close_view t ~width ~height id)
  | Tab when Option.equal View_registry.Placement.equal previous (Some Tab) ->
    notice (title ^ " in tab strip") (show_view_tab t ~width ~height id)
  | Tab ->
    let after = active_tab t in
    let views = View_registry.set_placement t.views id Tab in
    let tabs =
      Tab_strip.add t.tabs
        ~files:(List.map (Session.buffers t.session) ~f:fst)
        ~views:(View_registry.tabs views) id ~after
    in
    notice (title ^ " in tab strip") (focus { t with views; tabs })
  | Band | Split ->
    let t = { t with views = View_registry.set_placement t.views id placement } in
    let t = if was_active_tab then file_tab t else t in
    let t =
      match placement with
      | Split -> focus t
      | Hidden | Band | Tab -> t
    in
    let shown = Option.is_some (view_layout t ~width ~height id) in
    let where =
      match placement with
      | Split when shown -> " in split"
      | Split when zen t -> " split requested (zen)"
      | Split -> sprintf " split hidden: needs %d columns" split_needs
      | Hidden | Band | Tab when shown -> " in bottom band"
      | Hidden | Band | Tab -> " band requested (compact/zen)"
    in
    notice (title ^ where) t
;;

(* Show hidden view [id] where it opens ([View_registry.opens_in]): in the band, as a
   tab added after the active entry and activated, or in the split (closing the view
   there). *)
let show_hidden t ~width ~height id =
  if view_hidden t id && Option.exists (View_registry.placement t.views id) ~f:(fun placement ->
       not (View_registry.Placement.equal placement Hidden))
  then reveal_tile t (View id)
  else if View_registry.Placement.equal (View_registry.opens_in t.views id) Split
      && Option.is_some (Session.editor_split t.session)
  then refuse_view_split t ~width ~height else
  let t = leave_bare (reveal_tile t (View id)) in
  match View_registry.opens_in t.views id with
  | Band -> { t with views = View_registry.set_placement t.views id Band }
  | Split -> { t with views = View_registry.set_placement t.views id Split; rows = None }
  | Tab ->
    let after = active_tab t in
    let views = View_registry.set_placement t.views id Tab in
    let tabs =
      Tab_strip.add t.tabs
        ~files:(List.map (Session.buffers t.session) ~f:fst)
        ~views:(View_registry.tabs views) id ~after
    in
    { t with views; tabs; rows = None }
  | Hidden -> t
;;

(* The view a placement command names: [None] is the focused registered view, or the
   one that help, a question or a popup floats over. *)
let place_named t ~width ~height view placement =
  let focused = focused_view t ~width ~height in
  let focused =
    if View_registry.installed t.views focused
    then Some focused
    else Option.filter (float_origin t focused) ~f:(View_registry.installed t.views)
  in
  match view, focused with
  | None, Some focused -> place_view t ~width ~height focused placement
  | None, None -> { t with host = Host.with_notice t.host "No view focused; focus a view to move it" }
  | Some id, _ when View_registry.installed t.views id -> place_view t ~width ~height id placement
  | Some id, _ -> { t with host = Host.with_notice t.host (view_unavailable t id) }
;;

(* [Focus_view] of installed view [id]: show it (a hidden view where it opens, a view
   tab activated) and focus it, or return to the document when it is focused. *)
let focus_view t ~width ~height id =
  if Option.equal View_registry.Placement.equal (View_registry.placement t.views id) (Some Hidden)
     && View_registry.Placement.equal (View_registry.opens_in t.views id) Split
     && Option.is_some (Session.editor_split t.session)
  then refuse_view_split t ~width ~height else
  let t = leave_bare (reveal_tile t (View id)) in
  match View_registry.placement t.views id with
  | Some _ when Option.exists (editor_companion t ~width ~height) ~f:(View_id.equal id) ->
    toggle_focus t ~width ~height id ~show:Fn.id
  | Some Tab
    when Option.exists (active_tab_view t) ~f:(View_id.equal id)
         && View_id.equal (focused_view t ~width ~height) id ->
    (* The focused view tab gives way to the active file tab. *)
    return_to_document (file_tab t)
  | Some Tab ->
    toggle_focus t ~width ~height id ~show:(fun t ->
      { t with tabs = Tab_strip.activate t.tabs (Some id); rows = None })
  | Some (Hidden | Band | Split) | None ->
    toggle_focus t ~width ~height id ~show:(fun t ->
      if view_visible t id then t else show_hidden t ~width ~height id)
;;

(* Unlike the focus hotkey, palette destinations never toggle away from their
   target. They can be band views, so leave Zen/Bare as needed. *)
let show_and_focus_view t ~width ~height id =
  if not (View_registry.installed t.views id)
  then workspace_notice t ~width ~height (view_unavailable t id ^ "; nothing ran")
  else (
    let current = focused_view t ~width ~height in
    if View_id.equal current id then t
    else (
      let show t =
        let t = leave_bare t in
        let t = if view_visible t id then t else show_hidden t ~width ~height id in
        match View_registry.placement t.views id with
        | Some Tab -> { t with tabs = Tab_strip.activate t.tabs (Some id); rows = None }
        | _ -> t
      in
      let shown = show t in
      let shown =
        if suppress_workspace shown && not (available shown ~width ~height id)
        then show { t with presentation = Workspace; rows = None }
        else shown
      in
      let shown =
        if View_id.equal id Silver_kickoff_tile.id && not (available shown ~width ~height id)
        then
          (* A narrow window can clip the Runner behind the other band tiles.
             Use the same compact selector in a tab instead of opening Review
             or changing any other view's placement. *)
          place_view (reveal_tile shown (View id)) ~width ~height id Tab
        else shown
      in
      if available shown ~width ~height id
      then focus_workspace (leave shown current) id
      else workspace_notice t ~width ~height
          (view_title t id ^ " cannot fit in this layout; nothing ran")))
;;

(* [Request_view]: a named request to view [id], focused or not, as a signal. An
   outcome's [show] then shows and focuses the view as [Focus_view] does, unless it is
   focused already (a hidden view is signalled [Shown] after the input, as any newly
   placed view is). *)
let request_view t ~width ~height id request =
  if not (View_registry.installed t.views id)
  then workspace_notice t ~width ~height (view_unavailable t id)
  else (
    match
      View_registry.signal t.views id (Request request) ~controller:t.controller
        ~context:(view_context t ~width ~height) ~rows:(minor_rows t ~width ~height id)
        ~width:(minor_width t ~width ~height id)
    with
    | views, None ->
      workspace_notice { t with views } ~width ~height
        (sprintf "%s: nothing to do for %s" (view_title t id) request)
    | views, Some outcome ->
      let t = apply_signal_outcome { t with views } ~width ~height ~source:id outcome in
      if outcome.show && not (View_id.equal (focused_view t ~width ~height) id)
      then focus_view t ~width ~height id
      else t)
;;

(* In the major split, focus the split view or return to the active tab. *)
let focus_other_pane t ~width ~height =
  match Session.editor_split t.session, View_registry.split t.views with
  | Some _, _ when Option.is_some (workspace t ~width ~height).second_editor ->
    let session = Session.focus_other_editor (session t) |> Or_error.ok_exn in
    let t = adopt_session_state t session ~width ~height in
    workspace_notice t ~width ~height "Other editor focused"
  | Some _, _ ->
    workspace_notice t ~width ~height "The other editor is hidden; return to the split or make room for both panes"
  | None, Some id when available t ~width ~height id ->
    let current = focused_view t ~width ~height in
    if View_id.equal current id
    then return_to_document t
    else (
      let t = leave t current in
      { t with host = Host.focus t.host id; controller = Controller.cancel_pending t.controller })
  | None, _ -> { t with host = Host.with_notice t.host "No split view shown" }
;;

let close_split t ~width ~height =
  match Session.editor_split t.session, View_registry.split t.views with
  | Some _, _ ->
    let t = adopt_session_state { t with rows = None }
      (Session.close_editor_split (session t)) ~width ~height in
    workspace_notice t ~width ~height "Editor split closed; no file tabs closed"
  | None, Some id -> place_view t ~width ~height id Hidden
  | None, None -> { t with host = Host.with_notice t.host "No split view" }
;;

let show_editor_split t session ~width ~height =
  let t = adopt_session_state (return_to_document (file_tab t)) session ~width ~height in
  let text = if Option.is_some (workspace t ~width ~height).second_editor then "Editor split opened"
    else if suppress_workspace t then "Editor split requested (zen/bare)"
    else sprintf "Editor split hidden: needs %d editor columns and 4 rows" editor_split_needs in
  workspace_notice t ~width ~height text
;;

let split_next_file t ~width ~height =
  match editor_slot_error t with
  | Some text -> workspace_notice t ~width ~height text
  | None ->
    let session = session t in
    let active = Option.value_exn (Session.active_id session) in
    let files = List.map (Session.buffer_labels session) ~f:fst in
    let earlier, rest = List.split_while files ~f:(fun id -> not (Buffer_id.equal active id)) in
    match List.hd (List.drop rest 1 @ earlier) with
    | None -> workspace_notice t ~width ~height "No other file tab; pick a file for the split (Space s o)"
    | Some id ->
      (match Session.split_with session id with
       | Ok session -> show_editor_split t session ~width ~height
       | Error error -> workspace_notice t ~width ~height (Error.to_string_hum error))
;;

let adjust_split t ~width ~height points =
  match Session.editor_split t.session with
  | None -> { t with split = Workspace.Major_split.adjust t.split points; rows = None }
  | Some split ->
    Option.value_map (visible_editor_pair t ~width ~height) ~default:t
      ~f:(fun (left, right) ->
        let available = left.width + right.width in
        let points = Int.clamp_exn points ~min:(-100) ~max:100 in
        let cells = ((available * Int.abs points) + 50) / 100 in
        let focused_left = match t.editor_split_side with
          | Left -> split.active_secondary
          | Right -> not split.active_secondary in
        let shift = if Bool.equal focused_left (points > 0) then cells else -cells in
        resize_editor_pair t ~left ~right ~column:(left.x + left.width + shift))
;;

let apply_view_command t ~width ~height (view : View_command.t) =
  let t = if View_command.equal view Reload_configuration then t else finalize_completion t in
  let t = if not (View_command.equal view Reload_configuration) && Option.is_some t.theme_picker
    then return_to_document t else t in
  let t = dismiss_snippet_picker t in
  let t = match view with
    | Directory_major | Directory_side | Focus_directory | Toggle_directory -> leave_bare t
    | _ -> t in
  match view with
  | Signature_help -> start_signature t ~automatic:false ~character:None ~retrigger:false
  | Toggle_signature_help ->
    let t = dismiss_signature t in
    { t with signature_help_enabled = not t.signature_help_enabled }
  | Switch_companion -> start_navigation t ~width ~height Query.Companion_files
  | Hover -> start_navigation t ~width ~height Query.Hover
  | Go_to_declaration -> start_navigation t ~width ~height Query.Declaration
  | Go_to_definition -> start_navigation t ~width ~height Query.Definition
  | Find_references -> start_navigation t ~width ~height Query.References
  | Select_active_instance -> start_navigation t ~width ~height Query.Instances
  | Go_to_instantiation -> start_navigation t ~width ~height Query.Instantiation
  | Jump_back -> traverse_navigation t ~width ~height ~forward:false
  | Jump_forward -> traverse_navigation t ~width ~height ~forward:true
  | Toggle_completion -> { t with completion_enabled = not t.completion_enabled }
  | Toggle_completion_ghost -> { t with completion_ghost_enabled = not t.completion_ghost_enabled }
  | Insert_demo_snippet -> insert_demo_snippet t
  | Insert_snippet -> open_snippet_picker t ~width ~height
  | Open_configuration ->
    let failed text =
      { t with host = Host.with_notice t.host text
        ; controller = Controller.update_feedback t.controller
            (Notify { source = "configuration"; scope = path t; severity = Error
              ; text; history = true }) } in
    (match t.configuration_path with
     | Error error -> failed error
     | Ok path ->
       match open_file_session t ~width ~height path with
       | Ok (t, _) -> t
       | Error error -> failed (Error.to_string_hum error))
  | Reload_snippets -> reload_snippets t
  | Reload_configuration -> reload_configuration t
  | Toggle_terminal -> toggle_terminal t ~width ~height
  | Select_terminal number -> select_terminal t number ~width ~height
  | Adjust_terminal_size steps -> adjust_terminal_size t steps ~width ~height
  | Reset_terminal_size -> reset_terminal_size t
  | Restore_editor_workspace -> restore_editor_workspace t ~width ~height
  | Apply_layout layout -> apply_layout t ~width ~height layout
  | Show_view id -> show_and_focus_view t ~width ~height id
  | Hide_focused_tile | Unhide_tile ->
    let t =
      if View_command.equal view Hide_focused_tile
      then hide_focused_tile t ~width ~height
      else unhide_tile t ~width ~height
    in
    Option.value_map (Host.notice t.host) ~default:t ~f:(workspace_notice t ~width ~height)
  | Toggle_mouse ->
    let t = toggle_mouse t in
    workspace_notice t ~width ~height
      (match mouse_reporting t with
       | Some true -> "Mouse enabled"
       | Some false -> "Mouse disabled"
       | None -> "Mouse toggling is unavailable here; nothing ran")
  | Toggle_bare ->
    if bare t then { t with presentation = t.bare_return; rows = None }
    else (
      let previous = t.presentation in
      let t = return_to_document (file_tab t) in
      let session = session t in
      let session = if Option.is_some (Session.active_id session)
        then Session.focus_directory session false else session in
      let t = { t with presentation = Bare; bare_return = previous
        ; host = Host.return t.host; paste_buffer = None
        ; file_picker_activation = None; content_picker_activation = false
        ; rows = None; animation_time = None } in
      adopt_session_state t session ~width ~height)
  | Present_buffers buffer_presentation ->
    { t with buffer_presentation; rows = None
      ; animation = Animation.create ~enabled:(Animation.enabled t.animation) }
  | Directory_major ->
    adopt_session_state (file_tab t) (Session.set_directory_placement (session t) Major) ~width ~height
  | Directory_side ->
    adopt_session_state t (Session.set_directory_placement (session t) Side) ~width ~height
  | Hide_directory ->
    adopt_session_state ~keep_view_tab:true t (Session.hide_directory (session t)) ~width ~height
  | Recreate_missing_file -> adopt_session_state t (Session.recreate_current (session t)) ~width ~height
  | Focus_directory ->
    let s = session t in
    let s = if Option.is_none (Session.directory_buffer s) then Session.set_directory_placement s Side
      else Session.focus_directory s (Option.is_none (Session.input_directory s) || Option.is_none (Session.active_id s)) in
    adopt_session_state ~keep_view_tab:true t s ~width ~height
  | Adjust_directory_size cells ->
    { t with directory_size = Int.clamp_exn (t.directory_size + cells) ~min:16 ~max:500; rows = None
      ; animation = Animation.create ~enabled:(Animation.enabled t.animation) }
  | Toggle_entry_mark | Mark_selection | Unmark_selection | Clear_directory_marks | Open_marked_files
  | Toggle_directory | Open_directory_entry | Directory_parent | Refresh_directory ->
    let session, _, _ = Session.dispatch (session t) [ View view ] in
    adopt_session_state t session ~width ~height
  | Next_tab -> switch_tab t ~width ~height ~direction:1
  | Previous_tab -> switch_tab t ~width ~height ~direction:(-1)
  | Close_tab | Force_close_tab ->
    (* An active view tab closes as [Place_view] to [Hidden] would, with its notice. *)
    (match active_tab_view t, Session.active_id (session t) with
     | Some id, _ -> place_view t ~width ~height id Hidden
     | None, None -> t
     | None, Some id -> fst (close_buffer_state t ~width ~height id ~force:(View_command.equal view Force_close_tab)))
  | Open_palette -> open_palette t ~width ~height
  | Open_theme_picker -> open_theme_picker t ~width ~height
  | Open_line_picker -> open_line_picker t ~width ~height
  | Open_file_picker -> { t with file_picker_activation = Some `Open }
  | Split_file_picker ->
    (match editor_slot_error t with
     | None -> { t with file_picker_activation = Some `Split }
     | Some text -> workspace_notice t ~width ~height text)
  | Split_next_file -> split_next_file t ~width ~height
  | Open_content_picker -> { t with content_picker_activation = true }
  | Focus_view id ->
    if not (View_registry.installed t.views id)
    then { t with host = Host.with_notice t.host (view_unavailable t id) }
    else focus_view t ~width ~height id
  | Toggle_view id ->
    if not (View_registry.installed t.views id)
    then t
    else if view_visible t id
    then close_view t ~width ~height id
    else show_hidden t ~width ~height id
  | Place_view { view; placement } -> place_named t ~width ~height view placement
  | Focus_other_pane -> focus_other_pane t ~width ~height
   | Swap_split ->
     if Option.is_none (Session.editor_split t.session)
     then { t with split = Workspace.Major_split.swap t.split; rows = None }
     else
       let editor_split_side = match t.editor_split_side with Left -> Workspace.Major_split.Side.Right | Right -> Left in
       { t with editor_split_side; rows = None }
   | Adjust_split points -> adjust_split t ~width ~height points
   | Equalize_split ->
     if Option.is_none (Session.editor_split t.session)
     then { t with split = { t.split with percent = 50 }; rows = None }
     else if Option.is_none (visible_editor_pair t ~width ~height) then t
     else { t with editor_split_share = Workspace.Editor_split.equalized; rows = None }
  | Close_split -> close_split t ~width ~height
  | Run_view_command { view; command } -> run_view_command t ~width ~height view command
  | Request_view { view; request } when String.equal (View_id.to_string view) "quick-harness" ->
    if t.harness_busy then { t with host = Host.with_notice t.host "Quick-Harness is already busy" }
    else
      let location = Option.value_or_thunk (path t) ~default:(fun () ->
        Option.value t.harness_root ~default:(Session.startup_directory (session t))) in
      let dirty = Session.buffers (session t) |> List.filter_map ~f:(fun (_, controller) ->
        let editor = Controller.editor controller in
        if Editor.is_dirty editor then Editor.path editor else None) in
      { t with harness_busy = true
        ; harness_requests = { action = request; location; dirty } :: t.harness_requests
        ; host = Host.with_notice t.host "Quick-Harness working..." }
  | Request_view { view; request } -> request_view t ~width ~height view request
  | Check_bsc_project | Build_bsc_project ->
    if t.bsc_running then { t with host = Host.with_notice t.host "A BSC command is already running" }
    else
      let session = session t in
      let directory = match Session.input_directory session, path t with
        | Some directory, _ -> directory.path
        | None, Some path -> Filename.dirname path
        | None, None -> Session.project_root session in
      let action = if View_command.equal view Check_bsc_project then Bsc.Check else Bsc.Build in
      let id = t.bsc_serial + 1 in
      let all = bsc_buffers session in
      let dirty = List.filter_map all ~f:(fun (_, _, editor) ->
        if Editor.is_dirty editor then Editor.path editor else None) in
      let basis = Buffer_id.Map.of_alist_exn (List.map all ~f:(fun (id, stamp, _) -> id, stamp)) in
      let t = clear_bsc t in
      let text = sprintf "%s (%s): running on saved files" (Bsc.source id) (Bsc.action_name action) in
      { t with bsc_request = Some { id; action; directory; dirty }
      ; bsc_serial = id; bsc_running = true; bsc_basis = Some basis
      ; host = Host.with_notice t.host text
      ; controller = Controller.update_feedback t.controller
          (Notify { source = "BSC"; scope = Some directory; severity = Info; text; history = true }) }
  | Restart_source when t.source_attached ->
    let t = dismiss_signature (dismiss_completion (dismiss_navigation { t with active_instance = None; context_revisions = String.Map.empty })) in
    { t with source_commands = Restart :: t.source_commands }
  | Kill_source when t.source_attached ->
    let t = dismiss_signature (dismiss_completion (dismiss_navigation { t with active_instance = None; context_revisions = String.Map.empty })) in
    { t with source_commands = Kill :: t.source_commands }
  | Restart_source | Kill_source -> t
  | Show_language_servers ->
    let t = if t.source_attached then
      { t with source_commands = Inspect :: t.source_commands } else t in
    let t = leave_bare t in
    let t = place_view t ~width ~height Language_servers_tile.id Tab in
    { t with tabs = Tab_strip.activate t.tabs (Some Language_servers_tile.id)
           ; host = Host.focus t.host Language_servers_tile.id; rows = None }
  | Toggle_problems_filter ->
    { t with views = View_registry.map t.views Problems_tile.key ~f:Problems_tile.toggle_filter }
  | Inspect_problems ->
    { t with controller = Controller.update_feedback t.controller Inspect_next }
  | Scroll { scroll; count } -> scroll_view t ~width ~height scroll ~count
  | Toggle_smear ->
    { t with
      animation = Animation.set_enabled t.animation (not (Animation.enabled t.animation))
    }
  | Toggle_document_decorations ->
    { t with document_decorations_enabled = not t.document_decorations_enabled }
  | Toggle_hotkey_hints -> { t with hotkey_hints = not t.hotkey_hints }
  | Toggle_zen ->
    { t with presentation = (if zen t then Workspace else Zen); rows = None }
  | Toggle_status ->
    { t with
      workspace_prefs =
        { t.workspace_prefs with status_visible = not t.workspace_prefs.status_visible }
    }
  | Position_status position ->
    let axis, first =
      match position with
      | Left -> Workspace.Split.Axis.Horizontal, Workspace.Pane_id.Status
      | Right -> Horizontal, Document
      | Above -> Vertical, Status
      | Below -> Vertical, Document
    in
    let split = t.workspace_prefs.split in
    let status_size, other_status_size =
      if Workspace.Split.Axis.equal axis split.axis
      then split.status_size, t.other_status_size
      else t.other_status_size, split.status_size
    in
    { t with
      other_status_size
    ; workspace_prefs = { status_visible = true; split = { axis; first; status_size } }
    }
  | Adjust_status_size cells ->
    let split = t.workspace_prefs.split in
    let minimum =
      match split.axis with
      | Horizontal -> Workspace.min_status_width
      | Vertical -> Workspace.min_status_height
    in
    let status_size = Int.clamp_exn (split.status_size + cells) ~min:minimum ~max:500 in
    { t with
      workspace_prefs = { t.workspace_prefs with split = { split with status_size } }
    }
  | Toggle_absolute_numbers when bare t ->
    { t with bare_prefs = { line_numbers = Line_numbers.toggle_absolute t.bare_prefs.line_numbers } }
  | Toggle_relative_numbers when bare t ->
    { t with bare_prefs = { line_numbers = Line_numbers.toggle_relative t.bare_prefs.line_numbers } }
  | Reset when bare t -> { t with bare_prefs = Presentation.Bare_prefs.default }
  | Toggle_centered
  | Shift _
  | Adjust_width _
  | Toggle_absolute_numbers
  | Toggle_relative_numbers
  | Reset -> { t with prefs = apply_view t.prefs view }
;;

let split_shown t ~width ~height =
  let w = workspace t ~width ~height in
  Option.is_some w.second_editor
  || Option.exists (View_registry.split t.views) ~f:(fun id -> Option.is_some (Workspace.minor w id))
;;

(* After a resize, say when the split view stopped or started fitting. It stays in
   the split placement either way. [before] is whether it fit the last dimensions. *)
let split_notice t ~before ~width ~height =
  match before with
  | Some before when not (suppress_workspace t) && Bool.(before <> split_shown t ~width ~height) ->
    let text = match View_registry.split t.views, Session.editor_split t.session with
      | Some id, _ -> Some (if before
          then sprintf "%s split hidden: needs %d columns" (view_title t id) split_needs
          else view_title t id ^ " split restored")
      | None, Some _ -> Some (if before
          then sprintf "Editor split hidden: needs %d editor columns and 4 rows" editor_split_needs
          else "Editor split restored")
      | None, None -> None in
    Option.value_map text ~default:t ~f:(fun text ->
      { t with controller = Controller.update_feedback t.controller
        (Notify { source = "workspace"; scope = None; severity = Info; text; history = false }) })
  | _ -> t
;;

(* What follows a controller step, whether keyed or dispatched: its view commands in
   order, then at most one notification. A keymap notice, which only a keyed step has,
   wins over layout feedback for the last view command. *)
let finish_step t ~width ~height ~controller ~views ~keymap_notice =
  let t = { t with controller } in
  let before, t =
    List.fold views ~init:(t, t) ~f:(fun (_, t) view ->
      t, apply_view_command t ~width ~height view)
  in
  let notification =
    match keymap_notice, List.last views with
    | Some text, _ -> Some (Cobalt_error.Error.Severity.Warning, "keymap", text, true)
    | None, Some view ->
      (* Layout feedback is transient chatter; history keeps keymap notices only. *)
      Option.map (view_feedback t ~before ~width ~height view) ~f:(fun text ->
        Cobalt_error.Error.Severity.Info, "workspace", text, false)
    | None, None -> None
  in
  match notification with
  | None -> t
  | Some (severity, source, text, history) ->
    { t with
      controller =
        Controller.update_feedback
          t.controller
          (Notify { source; scope = None; severity; text; history })
    }
;;

let snippet_command t command =
  Option.bind t.snippet ~f:(fun s ->
    let editor = Controller.editor t.controller in
    let text = Editor.text editor and revision = Editor.revision editor in
    match command with
    | Command.Move _ ->
      let controller, _, _ = Controller.dispatch t.controller [ Keymap.Action.Editor command ] in
      let after = Controller.editor controller in
      if Editor.revision after <> revision
         || not (Snippet.Session.matches s.fields ~revision:(Editor.revision after) ~text:(Editor.text after))
      then None
      else Option.bind (Snippet.Session.set_cursor s.fields (Editor.cursor after) |> Or_error.ok)
          ~f:(fun fields ->
            (* Ordinary movement commits Insert history. Use its destination,
               but keep the original transaction while editing linked fields. *)
            Option.map (Controller.apply_insert_edits t.controller
              ~expected_revision:revision ~edits:[] ~cursor:(Editor.cursor after)
              |> Or_error.ok) ~f:(fun controller ->
                { t with controller; snippet = Some { s with fields } }))
    | _ ->
    let change = match command with
      | Command.Insert_text inserted -> Snippet.Session.insert s.fields ~revision ~text inserted
      | Delete_backward | Delete_soft_tab_backward _ | Delete_forward ->
        let cursor = Snippet.Session.cursor s.fields in
        let range = match Snippet.Session.selection s.fields with
          | Some range -> Some range
          | None ->
            if Command.equal command Delete_forward then
              Option.map (Text_buffer.next_boundary text cursor)
                ~f:(fun stop -> { Snippet.start = cursor; stop })
            else
              (* Use the ordinary editor's display-column-aware soft-tab rule,
                 then validate its range against the active field before mirroring. *)
              let after, _ = Editor.dispatch editor command in
              let start = Editor.cursor after in
              if start = cursor then None else Some { Snippet.start; stop = cursor } in
        (match range with
         | None -> Or_error.error_string "No character in snippet field"
         | Some range -> Snippet.Session.replace s.fields ~revision ~text
             ~start:range.start ~stop:range.stop ~replacement:"")
      | _ -> Or_error.error_string "Command leaves snippet" in
    apply_snippet_change t s change)
;;

let feed_snippet t ~width ~height input =
  let controller, actions = Controller.feed_input t.controller input in
  let rec perform t = function
    | [] ->
      finish_step t ~width ~height ~controller:t.controller ~views:[]
        ~keymap_notice:(Keymap.notice (Controller.keymap t.controller)), Controller.Status.Running
    | (Keymap.Action.Editor command :: remaining as actions) ->
      (match snippet_command t command with
       | Some t -> perform t remaining
       | None -> dispatch t actions)
    | actions -> dispatch t actions
  and dispatch t actions =
    let controller, views, status = Controller.dispatch t.controller actions in
    finish_step { t with snippet = None } ~width ~height ~controller ~views
      ~keymap_notice:(Keymap.notice (Controller.keymap controller)), status in
  perform { t with controller } actions
;;

let navigate_snippet t direction =
  match t.snippet with
  | None -> t
  | Some s ->
    let fields = Snippet.Session.navigate s.fields direction in
    (match Controller.apply_insert_edits t.controller
        ~expected_revision:(Editor.revision (Controller.editor t.controller))
        ~edits:[] ~cursor:(Snippet.Session.cursor fields) with
     | Error _ -> { t with snippet = None }
     | Ok controller ->
       { t with controller = Controller.cancel_pending controller
       ; snippet = if Snippet.Session.finished fields then None else Some { s with fields } })
;;

let feed t ~width ~height (input : Keymap.Input.t) =
  let t = match t.snippet with
    | Some s when not (snippet_current t s) -> { t with snippet = None }
    | _ -> t in
  let accepting = not (List.is_empty (completion_candidates t)) in
  match input with
  | Key (Ctrl 'k') when signature_available t
      && Mode.equal (Editor.mode (Controller.editor t.controller)) Insert ->
    start_signature t ~automatic:false ~character:None ~retrigger:false, Controller.Status.Running
  | Key (Ctrl ('g' | 'b' as key)) when
      Mode.equal (Editor.mode (Controller.editor t.controller)) Insert
      && Option.is_some (signature_help t) ->
    { t with controller = Controller.cancel_pending t.controller
      ; signature = Option.map t.signature ~f:(fun s ->
        { s with help = Option.map s.help ~f:(fun help ->
            Signature_overlay.cycle help (if Char.equal key 'g' then 1 else -1)) }) },
    Controller.Status.Running
  | Key (Ctrl 'n') when Mode.equal (Editor.mode (Controller.editor t.controller)) Insert ->
    (if Option.is_some t.snippet then
       if accepting then cycle_completion t Next else start_completion ~manual:true t
     else start_completion ~manual:true (finalize_completion t)), Controller.Status.Running
  | Key (Ctrl 'p') when Option.is_some t.snippet && accepting ->
    cycle_completion t Previous, Controller.Status.Running
  | Key (Tab | Shift_tab as key) when Option.is_some t.snippet ->
    navigate_snippet (dismiss_completion t) (if Key.equal key Tab then Next else Previous), Controller.Status.Running
  | Key (Ctrl ('e' | 'y' as key)) when
      Option.exists t.snippet ~f:(fun s -> Option.is_some (Snippet.Session.choices s.fields)) ->
    let t = dismiss_completion { t with controller = Controller.cancel_pending t.controller } in
    let s = Option.value_exn t.snippet in
    let editor = Controller.editor t.controller in
    let change = Snippet.Session.cycle_choice s.fields (if Char.equal key 'e' then Next else Previous)
        ~revision:(Editor.revision editor) ~text:(Editor.text editor) in
    Option.value (apply_snippet_change t s change) ~default:{ t with snippet = None }, Controller.Status.Running
  | Key Enter when Option.is_some t.snippet && accepting ->
    let t = if Option.exists t.completion ~f:(fun c -> c.installed) then t
      else cycle_completion t Next in
    dismiss_completion t, Controller.Status.Running
  | Key _ when Option.is_some t.snippet ->
    let revision = Editor.revision (Controller.editor t.controller) in
    let t, status = feed_snippet (dismiss_completion t) ~width ~height input in
    let t = match input with
      | Key (Char _ | Backspace | Delete | Ctrl 'h') when
          Editor.revision (Controller.editor t.controller) <> revision -> start_completion t
      | _ -> t in
    t, status
  | Key (Tab | Shift_tab as key) when accepting ->
    cycle_completion t (if Key.equal key Tab then Next else Previous), Controller.Status.Running
  | Key Enter when accepting ->
    let t = if Option.exists t.completion ~f:(fun c -> c.installed) then t
      else cycle_completion t Next in
    accept_completion t, Controller.Status.Running
  | _ ->
  let t = finalize_completion t in
  let revision = Editor.revision (Controller.editor t.controller) in
  let session, views, status = Session.handle_input (session t) input in
  let t = adopt_session_state t session ~width ~height in
  let controller = Option.value (Session.active_controller session) ~default:(Controller.with_feedback t.controller (Session.feedback session)) in
  let t = finish_step
      { t with session }
      ~width
      ~height
      ~controller
      ~views
      ~keymap_notice:(Keymap.notice (Controller.keymap controller)) in
  let t = match input with
    | Key (Char _ | Backspace | Delete | Ctrl 'h') when
        Editor.revision (Controller.editor t.controller) <> revision -> start_completion t
    | _ -> t in
  t, status
;;

(* Open [help] over what it describes, which is not left. *)
let open_help_float t ~width ~height help =
  if Option.is_none (help_placement help ~width ~height)
  then { t with host = Host.with_notice t.host "Help cannot fit; needs at least 14 columns and 3 rows" }
  else { t with help = Some help; host = Host.focus t.host Help_tile.id }
;;

(* Open help for registered view [origin], over it: the view is not left. *)
let open_help t ~width ~height origin =
  let title = (Host.spec t.host origin).title in
  open_help_float t ~width ~height
    (Help_tile.create ~origin ~title (View_registry.commands t.views origin))
;;

(* [?] in the popup: its keys, in help over it; closing help returns to it. *)
let open_popup_help t ~width ~height popup =
  open_help_float t ~width ~height
    (Help_tile.of_entries ~origin:Popup_tile.id ~title:(Popup_tile.title popup)
       (Popup_tile.help popup))
;;

(* Workspace commands typed in a captured view, or in help or a question over one,
   post no layout feedback: a placement notice shows in the footer of [footer], that
   view or float. When a placement command or a view tab's close closed that view
   (or the float's view), or moved it where it cannot keep focus, that footer is gone
   and the notice would be lost, so it goes to the feedback line as it would from the
   editor pane. *)
let placement_notice_from_view t ~width ~height ~footer (view : View_command.t) =
  let footer_kept =
    let origin =
      if View_id.equal footer Help_tile.id || is_ask footer
      then float_origin t footer
      else Some footer
    in
    View_id.equal (focused_view t ~width ~height) footer
    && Option.exists origin ~f:(available t ~width ~height)
  in
  match view, Host.notice t.host with
  | (Place_view _ | Close_split | Close_tab | Force_close_tab), Some text when not footer_kept ->
    { t with
      controller =
        Controller.update_feedback
          t.controller
          (Notify { source = "workspace"; scope = None; severity = Info; text; history = false })
    }
  | _ -> t
;;

(* A key typed into captured view [id]: the host decides, then the view's adapter
   performs its own actions. This is the only place adapters meet the host. *)
let feed_capture t ~width ~height id key =
  match
    View_registry.key t.views id t.host key
      ~lookup:(Keymap.lookup (Controller.keymap t.controller))
      ~controller:t.controller
      ~context:(view_context t ~width ~height)
      ~rows:(minor_rows t ~width ~height id)
      ~width:(minor_width t ~width ~height id)
  with
  | None -> return_to_document t
  | Some (views, host, step) ->
    let t = { t with views; host } in
    (match step with
     | Handled -> t
     | Return -> return_to_document t
     | Notice text -> pane_notice t ~source:id text
     | Workspace view ->
       placement_notice_from_view
         (apply_view_command t ~width ~height view)
         ~width
         ~height
         ~footer:id
         view
     | Help -> open_help t ~width ~height id
     | Performed outcome -> apply_outcome t ~width ~height ~source:id outcome)
;;

(* A finished paste for minor view [id], which started it and accepts paste. It is never
   redirected: if [id] is no longer allocated it is dropped with a notice. Each
   adapter that accepts paste takes the text here, beside its keys in {!feed_capture},
   and sanitizes it itself. *)
let paste_capture t ~width ~height id text =
  let title = (Host.spec t.host id).title in
  if not (available t ~width ~height id)
  then pane_notice t ~source:id (sprintf "%s closed; paste dropped" title)
  else (
    match t.palette with
    | _ when View_id.equal id Theme_picker_tile.id ->
      { t with theme_picker = Option.map t.theme_picker ~f:(fun picker ->
          Theme_picker_tile.update picker ~rows:(minor_rows t ~width ~height id) (Paste text)) }
    | _ when View_id.equal id Snippet_picker_tile.id ->
      { t with snippet_picker = Option.map t.snippet_picker ~f:(fun picker ->
          Snippet_picker_tile.update picker ~rows:(minor_rows t ~width ~height id) (Paste text)) }
    | _ when View_id.equal id Destination_picker_tile.id ->
      { t with destinations = Option.map t.destinations ~f:(fun picker ->
          Destination_picker_tile.update picker ~rows:(minor_rows t ~width ~height id) (Paste text)) }
    | _ when View_id.equal id Instance_picker_tile.id ->
      { t with instances = Option.map t.instances ~f:(fun picker ->
          Instance_picker_tile.update picker ~rows:(minor_rows t ~width ~height id) (Paste text)) }
    | _ when View_id.equal id Content_picker_tile.id ->
      Option.iter t.content_picker ~f:(fun picker ->
        Content_picker_tile.update picker ~rows:(minor_rows t ~width ~height id) (Paste text));
      t
    | _ when View_id.equal id Line_picker_tile.id ->
      Option.iter t.line_picker ~f:(fun picker ->
        Line_picker_tile.update picker ~rows:(minor_rows t ~width ~height id) (Paste text));
      t
    | _ when View_id.equal id File_picker_tile.id ->
      Option.iter t.file_picker ~f:(fun picker ->
        File_picker_tile.update picker ~rows:(minor_rows t ~width ~height id) (Paste text));
      t
    | _ when View_id.equal id Prompt_tile.id ->
      { t with prompt = Option.map t.prompt ~f:(fun prompt -> Prompt_tile.update prompt (Paste text)) }
    | Some palette when View_id.equal id Palette_tile.id ->
      { t with
        palette =
          Some
            (Palette_tile.update
               palette
               ~rows:(minor_rows t ~width ~height id)
               (Paste text))
      }
    | Some _ | None -> pane_notice t ~source:id (sprintf "%s: paste unsupported" title))
;;

(* Editor actions close the palette and return to the document; caller-sensitive
   actions close it as they consume or restore the captured target. *)
let accept_palette t ~width ~height palette =
  let editor = Controller.editor t.controller in
  let context : Cobalt_palette.Catalog.Context.t option =
    Option.some_if
      (View_id.equal (Cobalt_palette.Palette.token palette) document_id)
      { Cobalt_palette.Catalog.Context.mode = Editor.mode editor }
  in
   let refuse text = pane_notice (close_palette t ~width ~height) ~source:Palette_tile.id text in
   let launch target =
     let t = close_palette t ~width ~height in
     map_view t Silver_overview_tile.key ~f:(fun tile ->
       Silver_overview_tile.enqueue tile (Launch target))
   in
    let run_stage intent =
      let t = close_palette t ~width ~height in
      map_view t Silver_stage_tile.key ~f:(fun tile -> Silver_stage_tile.enqueue tile intent)
    in
  let selected = Cobalt_palette.Palette.accept palette ~context in
  let connect =
    Option.map (Option.both t.silver_connections t.silver_project_root)
      ~f:(fun ((generation, entries), project_root) ->
        let query = String.strip (Cobalt_palette.Palette.query palette) in
        let selection : Silver_overview_tile.Connection.selection option =
          if String.is_substring query ~substring:"://"
          then Some (Manual { endpoint = query; project_root })
          else
            match selected with
            | Execute { target = Host id; _ } ->
              List.Assoc.find entries id ~equal:String.equal
              |> Option.map ~f:(fun (row : Silver_overview_tile.Connection.row) ->
                Silver_overview_tile.Connection.Share row.id)
            | _ -> None
        in
        match selection with
        | None -> { t with host = Host.with_notice t.host "Choose a Silver share or type a URL" }
        | Some selection ->
          let t = close_palette t ~width ~height in
          let t = { t with silver_connecting = Some generation
                         ; host = Host.with_notice t.host "Connecting to Silver…" } in
          map_view t Silver_overview_tile.key ~f:(fun tile ->
            Silver_overview_tile.enqueue tile (Connect { generation; selection })))
  in
  match connect, selected with
  | Some t, _ -> t, Controller.Status.Running
  | None, No_selection -> { t with host = Host.with_notice t.host "No matching command" }, Running
  | None, Target_gone _ -> refuse "The palette's document is gone; nothing ran", Running
   | None, Unavailable { id; _ }
     when String.equal (Cobalt_palette.Catalog.Id.to_string id) silver_layout_id ->
     refuse silver_layout_unavailable, Running
    | None, Unavailable { id; _ }
      when String.equal (Cobalt_palette.Catalog.Id.to_string id) Silver_kickoff_tile.open_command_id ->
      let notice = View_registry.unavailable_notice t.views Silver_kickoff_tile.id
        |> Option.value ~default:(Silver_kickoff_tile.title ^ " is unavailable here") in
      refuse (notice ^ "; nothing ran"), Running
    | None, Unavailable { id; _ } ->
    let title =
      Option.value_map
         (Cobalt_palette.Catalog.find Cobalt_palette.Catalog.default id)
         ~default:(let id = Cobalt_palette.Catalog.Id.to_string id in
           if String.equal id silver_stage_open_id then Silver_stage_tile.title else id)
        ~f:Cobalt_palette.Catalog.Entry.title
    in
    refuse (sprintf "%s is unavailable here; nothing ran" title), Running
  | None, Execute { target = Host id; _ } when Option.is_some t.silver_picker ->
    (match List.Assoc.find (Option.value_exn t.silver_picker) id ~equal:String.equal with
     | Some target -> launch target, Running
     | None -> refuse "The test selection is unavailable; nothing ran", Running)
   | None, Execute { target = Host id; _ } when String.equal id silver_test_id ->
    (match t.palette_silver_test with
     | Some (Run target) -> launch target, Running
     | Some Pick -> open_silver_picker t ~width ~height, Running
     | Some (Unavailable reason) -> refuse (sprintf "Run test: %s; nothing ran" reason), Running
      | None -> refuse "Run test is unavailable; nothing ran", Running)
      | None, Execute { target = Host id; _ } when String.equal id silver_stage_toggle_id ->
        if view_visible t Silver_stage_tile.id
        then place_view (close_palette t ~width ~height) ~width ~height Silver_stage_tile.id Hidden, Running
        else apply_view_command (close_palette t ~width ~height) ~width ~height
            (Show_view Silver_stage_tile.id), Running
   | None, Execute { target = Host id; _ }
     when Option.is_some (silver_stage_alias ~matches:(fun alias ->
       String.equal id (Silver_stage_tile.Alias.command_id alias))) ->
     (match palette_stage_alias t ~matches:(fun alias ->
        String.equal id (Silver_stage_tile.Alias.command_id alias)) with
      | Some (Ready intent) -> run_stage intent, Running
       | Some (Blocked reason) ->
         pane_notice (close_palette t ~width ~height) ~source:Silver_stage_tile.id
           ~severity:Error ~history:true (reason ^ "; nothing ran"), Running
      | None -> refuse "Silver stage launch unavailable; nothing ran", Running)
  | None, Execute { target = Host id; _ } when String.equal id silver_connect_id
                                               && Option.is_some t.silver_project_root ->
    open_silver_connections t ~width ~height, Running
  | None, Execute { target = Host id; _ } when String.equal id silver_reconnect_id
                                               && Option.is_some t.silver_auto_root ->
    { (close_palette t ~width ~height) with silver_auto_requested = true }, Running
  | None, Execute { target = Host id; _ } ->
     (* The rows are a snapshot taken on open; a host can withdraw a command
        before Enter. Only requests, never callbacks, live in the UI state. *)
     if not (List.exists t.host_commands ~f:(fun command ->
       String.equal command.id id))
     then refuse "The host command is no longer available; nothing ran", Running
     else
        let t = close_palette t ~width ~height in
        { t with host_command_requests = id :: t.host_command_requests }, Running
    | None, Execute { target = Native (View (Run_view_command { view; _ } as command)); _ } ->
    (* A local command runs in the view the palette was opened over, refocused. *)
    let origin = t.palette_origin in
    let t = leave t Palette_tile.id in
    (match origin with
     | Some origin when View_id.equal origin view && available t ~width ~height view ->
       let t =
         { t with
           host = Host.focus t.host view
         ; controller = Controller.cancel_pending t.controller
         }
       in
       apply_view_command t ~width ~height command, Running
      | Some _ | None -> refuse "The palette's view is gone; nothing ran", Running)
   | None, Execute { target = Native (View ((Hide_focused_tile | Unhide_tile) as command)); _ } ->
     (* These commands close the float themselves, after consuming its captured tile. *)
     apply_view_command t ~width ~height command, Running
     | None, Execute { target = Native (View ((Restore_editor_workspace | Apply_layout _ | Show_view _) as command)); _ } ->
      apply_view_command (close_palette ~restore_workspace_caller:true t ~width ~height)
        ~width ~height command, Running
    | None, Execute { target = Native (View Toggle_mouse); _ } ->
      apply_view_command (close_palette t ~width ~height) ~width ~height Toggle_mouse, Running
   | None, Execute { target = Native action; _ } ->
    (* Moving "the focused view" moves the view the palette was opened over. *)
    let action : Keymap.Action.t =
      match action, t.palette_origin with
      | View (Place_view { view = None; placement }), Some origin ->
        View (Place_view { view = Some origin; placement })
      | _ -> action
    in
    let t = return_to_document t in
     let session, views, status = Session.dispatch (session t) [ action ] in
     let t = adopt_session_state t session ~width ~height in
    let controller = Option.value (Session.active_controller session) ~default:(Controller.with_feedback t.controller (Session.feedback session)) in
    finish_step { t with session } ~width ~height ~controller ~views ~keymap_notice:None, status
;;

(* A key typed into the open palette. Every character is query text (it accepts text),
   so only Escape and Ctrl-c are the host's; Tab/Shift-Tab reach result navigation. *)
let feed_palette t ~width ~height palette key =
  let host, (decision : _ Host.Decision.t) =
    Host.key
      t.host
      key
      ~lookup:(Keymap.lookup (Controller.keymap t.controller))
      ~content:Palette_tile.interpret
      ~escape:None
      ~hint:Palette_tile.hint
  in
   let t = { t with host } in
   let query = String.strip (Cobalt_palette.Palette.query (Palette_tile.palette palette)) in
  match decision with
  | Handled -> t, Controller.Status.Running
   | Return -> close_palette t ~width ~height, Running
  | Notice text -> { t with host = Host.with_notice t.host text }, Running
  | Workspace view -> apply_view_command t ~width ~height view, Running
   | Content (Event (Next | Previous))
      when Option.is_none t.silver_picker && Option.is_none t.silver_connections
           && ((match t.palette_silver_test with
                | Some (Unavailable _) -> String.Caseless.equal query "test"
                | _ -> false)
               || Option.is_some (palette_stage_alias t ~matches:(fun alias ->
                    String.Caseless.equal query (Silver_stage_tile.Alias.query alias)))) ->
     t, Running
   | Content (Event event) ->
    ( { t with
        palette =
          Some
            (Palette_tile.update
               palette
               ~rows:(minor_rows t ~width ~height Palette_tile.id)
               event)
      }
    , Running )
  | Content Accept -> accept_palette t ~width ~height (Palette_tile.palette palette)
;;

let route t ~width ~height key =
  match Host.capturing t.host ~available:(available t ~width ~height) with
  | Some id when View_id.equal id Instance_picker_tile.id ->
    let host, decision = Host.key t.host key
      ~lookup:(Keymap.lookup (Controller.keymap t.controller))
      ~content:Instance_picker_tile.interpret ~escape:None ~hint:Palette_tile.hint in
    let t = { t with host } in
    (match decision, t.instances with
     | Return, _ -> dismiss_navigation t, Controller.Status.Running
     | Content (Event event), Some picker ->
       { t with instances = Some (Instance_picker_tile.update picker
           ~rows:(minor_rows t ~width ~height id) event) }, Running
     | Content Accept, Some picker ->
       (match t.navigation, t.instance_origin, Instance_picker_tile.selected picker with
        | Some origin, Some context, Some selected when navigation_current t origin ->
          let t = start_navigation (dismiss_completion (dismiss_navigation t)) ~width ~height
            (Activate_instance { module_name = context.module_name; hier_path = selected.hier_path }) in
          { t with instance_origin = Some context; active_instance = None }, Running
        | _, _, None -> navigation_notice t "No matching instance", Running
        | _ -> navigation_notice (dismiss_navigation t) "Instance is no longer current", Running)
     | Workspace command, _ -> apply_view_command (dismiss_navigation t) ~width ~height command, Running
     | Notice text, _ -> { t with host = Host.with_notice t.host text }, Running
     | _ -> t, Running)
  | Some id when View_id.equal id Waveform_tile.id ->
    (match key, t.waveform with
     | Escape, _ -> { t with waveform = None; host = Host.return t.host }, Controller.Status.Running
     | key, _ when Cobalt_input.Key.equal key (Cobalt_input.Key.char 'q') ->
       { t with waveform = None; host = Host.return t.host }, Running
     | key, Some wave ->
       { t with waveform = Some (Waveform_tile.key wave key
           ~width:(minor_width t ~width ~height id) ~rows:(minor_rows t ~width ~height id)) }, Running
     | _, None -> { t with host = Host.return t.host }, Running)
  | Some id when View_id.equal id Hover_tile.id ->
    let host, decision = Host.key t.host key
      ~lookup:(Keymap.lookup (Controller.keymap t.controller))
      ~content:Hover_tile.interpret ~escape:None ~hint:Palette_tile.hint in
    let t = { t with host } in
    (match decision, t.hover with
     | Return, _ | Content Close, _ -> dismiss_navigation t, Controller.Status.Running
     | Content (Scroll motion), Some hover ->
       { t with hover = Some (Hover_tile.scroll hover
           ~width:(minor_width t ~width ~height id) ~rows:(minor_rows t ~width ~height id) motion) }, Running
     | Workspace command, _ -> apply_view_command (dismiss_navigation t) ~width ~height command, Running
     | Notice text, _ -> { t with host = Host.with_notice t.host text }, Running
     | _ -> t, Running)
  | Some id when View_id.equal id Destination_picker_tile.id ->
    let host, decision = Host.key t.host key
      ~lookup:(Keymap.lookup (Controller.keymap t.controller))
      ~content:Destination_picker_tile.interpret ~escape:None ~hint:Palette_tile.hint in
    let t = { t with host } in
    (match decision, t.destinations with
     | Return, _ -> dismiss_navigation t, Controller.Status.Running
     | Content (Event event), Some picker ->
       { t with destinations = Some (Destination_picker_tile.update picker
           ~rows:(minor_rows t ~width ~height id) event) }, Running
     | Content Accept, Some picker ->
       (match t.navigation, Destination_picker_tile.selected picker with
        | Some origin, Some target when navigation_current t origin ->
          let version = Map.find t.destination_versions (Session.normalize t.session target.path) in
          let current = match version with
            | None -> Query.equal_kind origin.request.kind Companion_files
            | Some (On_disk None) -> false
            | Some (On_disk (Some version)) ->
              Option.is_none (Session.find_resource (session t) target.path)
              && Option.equal Navigation_file_stamp.equal (Some version) (disk_version (Session.normalize t.session target.path))
            | Some (Retained (document, revision)) ->
              Option.exists (Session.find_resource (session t) target.path) ~f:(fun (_, controller) ->
                Controller.Document_id.equal document (Controller.document_id controller)
                && revision = Editor.revision (Controller.editor controller)) in
          if current then jump_target t ~width ~height target, Running
          else navigation_notice (dismiss_navigation t) "Destination changed while choosing", Running
        | _, None -> navigation_notice t "No matching destination", Running
        | _ -> navigation_notice (dismiss_navigation t) "Destination is no longer current", Running)
     | Workspace command, _ -> apply_view_command (dismiss_navigation t) ~width ~height command, Running
     | Notice text, _ -> { t with host = Host.with_notice t.host text }, Running
     | _ -> t, Running)
  | Some id when View_id.equal id Snippet_picker_tile.id ->
    let host, decision = Host.key t.host key
      ~lookup:(Keymap.lookup (Controller.keymap t.controller))
      ~content:Snippet_picker_tile.interpret ~escape:None ~hint:Palette_tile.hint in
    let t = { t with host } in
    (match decision, t.snippet_picker with
     | Return, _ -> dismiss_snippet_picker t, Controller.Status.Running
     | Content (Event event), Some picker ->
       { t with snippet_picker = Some (Snippet_picker_tile.update picker
           ~rows:(minor_rows t ~width ~height id) event) }, Running
     | Content Accept, Some picker ->
       (match Snippet_picker_tile.selected picker with
        | None -> { t with host = Host.with_notice t.host "No matching snippet" }, Running
        | Some item -> accept_snippet_picker t item, Running)
     | Workspace command, _ -> apply_view_command (dismiss_snippet_picker t) ~width ~height command, Running
     | Notice text, _ -> { t with host = Host.with_notice t.host text }, Running
     | _ -> t, Running)
  | Some id when View_id.equal id Theme_picker_tile.id ->
    let host, decision = Host.key t.host key
      ~lookup:(Keymap.lookup (Controller.keymap t.controller))
      ~content:Theme_picker_tile.interpret ~escape:None ~hint:Palette_tile.hint in
    let t = { t with host } in
    let close t =
      let previous = t.theme_picker_return in
      let t = leave t Theme_picker_tile.id in
      let host = Host.return t.host in
      { t with host = (if available t ~width ~height previous
        then Host.focus host previous else host) } in
    (match decision, t.theme_picker with
     | Return, _ -> close t, Controller.Status.Running
     | Content (Event event), Some picker ->
       { t with theme_picker = Some (Theme_picker_tile.update picker
          ~rows:(minor_rows t ~width ~height id) event) }, Running
     | Content Accept, Some picker ->
       (match Theme_picker_tile.selected picker with
        | None -> { t with host = Host.with_notice t.host "No matching theme" }, Running
        | Some theme -> close { t with theme }, Running)
     | Workspace command, _ -> apply_view_command (close t) ~width ~height command, Running
     | Notice text, _ -> { t with host = Host.with_notice t.host text }, Running
     | _ -> t, Running)
  | Some id when View_id.equal id Content_picker_tile.id ->
    let host, decision = Host.key t.host key
      ~lookup:(Keymap.lookup (Controller.keymap t.controller))
      ~content:Content_picker_tile.interpret ~escape:None ~hint:Palette_tile.hint in
    let t = { t with host } in
    let t = match decision, t.content_picker with
      | Return, _ -> close_content_picker t ~width ~height
      | Content Accept, Some picker ->
        let updated = ref t in
        Content_picker_tile.accept picker
          ~release:(fun () ->
            t.content_picker_release ();
            updated := close_content_picker t ~width ~height)
          ~consume:(fun request ->
            updated := { !updated with content_requests = request :: !updated.content_requests });
        !updated
      | Content (Event event), Some picker ->
        Content_picker_tile.update picker ~rows:(minor_rows t ~width ~height id) event; t
      | Notice text, _ -> { t with host = Host.with_notice t.host text }
      | Workspace view, _ -> apply_view_command t ~width ~height view
      | Handled, _ | Content _, None -> t in
    t, Controller.Status.Running
  | Some id when View_id.equal id Line_picker_tile.id ->
    let host, decision = Host.key t.host key
      ~lookup:(Keymap.lookup (Controller.keymap t.controller))
      ~content:Line_picker_tile.interpret ~escape:None ~hint:Palette_tile.hint in
    let t = { t with host } in
    let t = match decision, t.line_picker with
      | Return, _ -> close_line_picker t ~width ~height
      | Content Accept, Some picker ->
        let updated = ref t in
        let result = Line_picker_tile.accept picker
          ~current:(fun () -> !updated.controller)
          ~release:(fun () -> updated := close_line_picker !updated ~width ~height) in
        (match result with
         | Ok None -> !updated
         | Ok (Some controller) -> { !updated with controller }
         | Error error -> pane_notice (close_line_picker !updated ~width ~height)
             ~source:id (Error.to_string_hum error))
      | Content (Event event), Some picker ->
        Line_picker_tile.update picker ~rows:(minor_rows t ~width ~height id) event; t
      | Notice text, _ -> { t with host = Host.with_notice t.host text }
      | Workspace view, _ -> apply_view_command t ~width ~height view
      | Handled, _ | Content _, None -> t
    in
    t, Controller.Status.Running
  | Some id when View_id.equal id directory_id ->
    (* A directory is a modal document, not a details/palette capture. In
       particular Space, Visual Enter, search and mark bindings use its keymap. *)
    if Key.equal key Tab && not (Mode.equal (Editor.mode (Controller.editor t.controller)) Insert) then
      apply_view_command t ~width ~height Focus_directory, Controller.Status.Running
    else feed t ~width ~height (Key key)
  | Some id when View_id.equal id Help_tile.id ->
    let host, decision = Host.key t.host key
      ~lookup:(Keymap.lookup (Controller.keymap t.controller))
      ~content:Help_tile.interpret ~escape:None ~hint:Help_tile.hint in
    let t = { t with host } in
    let t = match decision, t.help with
      | (Return | Content Close), _ -> close_help t ~width ~height
      | Content (Scroll motion), Some help ->
        { t with help = Some (Help_tile.scroll help ~rows:(minor_rows t ~width ~height id) motion) }
      | Notice text, _ -> { t with host = Host.with_notice t.host text }
      | Workspace view, _ ->
        placement_notice_from_view
          (apply_view_command t ~width ~height view)
          ~width
          ~height
          ~footer:id
          view
      | Handled, _ | Content _, None -> t
    in
    t, Controller.Status.Running
  | Some id when View_id.equal id Confirm_tile.id || View_id.equal id Prompt_tile.id ->
    (* Ctrl-c declines here, beside Escape and Tab, which return. *)
    let decline = Key.equal key (Ctrl 'c') in
    let t =
      if View_id.equal id Confirm_tile.id
      then (
        let host, decision =
          if decline then t.host, Host.Decision.Return
          else Host.key t.host key
              ~lookup:(Keymap.lookup (Controller.keymap t.controller))
              ~content:Confirm_tile.interpret ~escape:None ~hint:Confirm_tile.hint
        in
        let t = { t with host } in
        match decision with
        | Content Yes -> answer_ask t ~width ~height Yes
        | Return | Content No -> answer_ask t ~width ~height No
        | Notice text -> { t with host = Host.with_notice t.host text }
        | Workspace view ->
          placement_notice_from_view
            (apply_view_command t ~width ~height view)
            ~width
            ~height
            ~footer:id
            view
        | Handled -> t)
       else (
         let prompt = Option.value_exn t.prompt in
         let host, decision =
           if decline || (Key.equal key Tab && not (Prompt_tile.is_form prompt))
           then t.host, Host.Decision.Return
          else Host.key t.host key
              ~lookup:(Keymap.lookup (Controller.keymap t.controller))
               ~content:(Prompt_tile.interpret prompt) ~escape:None ~hint:(Prompt_tile.hint prompt)
        in
        let t = { t with host } in
        match decision, t.prompt with
        | Return, _ -> answer_ask t ~width ~height No
        | Content Accept, Some prompt ->
          (match Prompt_tile.accept prompt with
            | Ok answer -> answer_ask t ~width ~height answer
           | Error prompt -> { t with prompt = Some prompt })
        | Content (Edit event), Some prompt ->
          { t with prompt = Some (Prompt_tile.update prompt event) }
        | Notice text, _ -> { t with host = Host.with_notice t.host text }
        | Workspace view, _ ->
          placement_notice_from_view
            (apply_view_command t ~width ~height view)
            ~width
            ~height
            ~footer:id
            view
        | Handled, _ | Content _, None -> t)
    in
    t, Controller.Status.Running
  | Some id when View_id.equal id Popup_tile.id ->
    (* Escape is the popup's own (it clears a pending dash first); Tab, which
       returns, and Ctrl-c decline, as do q and Escape without a dash. *)
    let host, decision =
      if Key.equal key (Ctrl 'c')
      then t.host, Host.Decision.Return
      else
        Host.key t.host key
          ~lookup:(Keymap.lookup (Controller.keymap t.controller))
          ~content:Popup_tile.interpret ~escape:(Some Popup_tile.Escape) ~hint:Popup_tile.hint
    in
    let t = { t with host } in
    let t =
      match decision, t.popup with
      | (Return | Content Close), _ -> answer_ask t ~width ~height No
      | Content Escape, Some popup ->
        (match Popup_tile.escape popup with
         | `Close -> answer_ask t ~width ~height No
         | `Updated popup -> { t with popup = Some popup })
      | Content (Press key), Some popup ->
        (match Popup_tile.press popup key with
         | `Updated popup -> { t with popup = Some popup }
         | `Choose (key, enabled) -> answer_ask t ~width ~height (Choose { key; enabled })
         | `Unbound (popup, hint) ->
           { t with popup = Some popup; host = Host.with_notice t.host hint })
      | Content Help, Some popup -> open_popup_help t ~width ~height popup
      | Notice text, _ -> { t with host = Host.with_notice t.host text }
      | Workspace view, _ ->
        placement_notice_from_view
          (apply_view_command t ~width ~height view)
          ~width
          ~height
          ~footer:id
          view
      | Handled, _ | Content _, None -> t
    in
    t, Controller.Status.Running
  | Some id when View_id.equal id Palette_tile.id ->
    (match t.palette with
     | Some palette -> feed_palette t ~width ~height palette key
     | None -> return_to_document t, Controller.Status.Running)
  | Some id when View_id.equal id File_picker_tile.id ->
    let host, decision = Host.key t.host key
      ~lookup:(Keymap.lookup (Controller.keymap t.controller))
      ~content:File_picker_tile.interpret ~escape:None ~hint:Palette_tile.hint in
    let t = { t with host } in
    let t = match decision, t.file_picker with
      | Return, _ -> close_file_picker t ~width ~height
      | Content Accept, Some picker ->
        let updated = ref t in
        File_picker_tile.accept picker
          ~release:(fun () ->
            t.file_picker_release ();
            updated := close_file_picker t ~width ~height)
          ~consume:(fun request ->
            updated := { !updated with file_requests = request :: !updated.file_requests
              ; split_picker_origin = t.split_picker_origin });
        !updated
      | Content (Event event), Some picker ->
        File_picker_tile.update picker ~rows:(minor_rows t ~width ~height id) event; t
      | Notice text, _ -> { t with host = Host.with_notice t.host text }
      | Workspace view, _ -> apply_view_command t ~width ~height view
      | Handled, _ | Content _, None -> t
    in
    t, Controller.Status.Running
  | Some id -> feed_capture t ~width ~height id key, Controller.Status.Running
  | None when not (major_visible t) ->
    (* The primary host ID is also the empty surface. Workspace bindings remain
       available, but document keys never edit the covered buffer. *)
    let module B = Bindings in
    let lookup = Keymap.lookup (Controller.keymap t.controller) in
    (match lookup (Host.pending t.host @ [ key ]) with
     | B.Bound (Editor (Quit | Force_quit as command)) ->
       let t = focus_workspace t document_id in
       let session, _, status = Session.dispatch (session t) [ Editor command ] in
       let t = adopt_session_state ~keep_view_tab:true ~keep_focus:true t session ~width ~height in
       t, status
     | _ ->
       let host, decision =
         Host.key t.host key ~lookup ~content:(fun _ -> Cobalt_tile.Content_key.Unbound)
           ~escape:None ~hint:"Space c c opens the command palette" in
       let t = { t with host } in
       match decision with
       | Workspace command -> apply_view_command t ~width ~height command, Controller.Status.Running
       | Return | Handled | Content _ -> t, Running
       | Notice text -> { t with host = Host.with_notice host text }, Running)
  | None -> feed t ~width ~height (Key key)
;;

let refit t ~width ~height =
  let t = synchronize t ~width ~height in
  if not (major_visible t) && (Option.is_none (Session.input_directory t.session)
                             || Option.is_none (side_layout t ~width ~height))
  then { t with fitted_dimensions = Some (width, height) }
  else
  { t with
    scroll = fitted_scroll t ~width ~height
  ; rows = Some (geometry t ~width ~height).text.height
  ; fitted_dimensions = Some (width, height)
  }
;;

(* Diagnostic lists wait while Insert lasts (Neovim's [update_in_insert = false]); a
   checker starting or stopping is an event and applies at once. The revision is
   stamped on arrival, so a held unversioned list is behind the edits made since. *)
(* A list for the open document is matched against the text it arrived with. *)
(* The views are not synchronized here: {!receive_all} does it once for a whole batch,
   since fitting the problems view sorts every standing finding. *)
let apply_source t update ~text =
  let t =
    match (update : Cobalt_error.Error.update) with
    | Diagnostics_received { source; resource; _ } ->
       { t with views = View_registry.map t.views Problems_tile.key ~f:(fun problems ->
           Problems_tile.applied problems ~source ~resource ~text) }
    | _ -> t
  in
  { t with controller = Controller.update_feedback t.controller update }
;;

let rec receive t (event : Cobalt_error.Source_event.t) =
  (* Arrival can race the frontend tick, including queued source batches. *)
  let t = expire_completion_acceptance t ~at:(Time_ns.now ()) in
  match event with
  | Instance_context_changed { source; revision; module_name; hier_path } ->
    if Option.exists (Map.find t.context_revisions source) ~f:(fun previous -> revision <= previous)
    then t else
    let pending = match t.navigation, t.instance_origin with
      | Some origin, Some context when String.equal context.source source ->
        (match origin.request.kind with
         | Activate_instance choice when
             Option.value_map module_name ~default:true ~f:(String.equal choice.module_name)
             && Option.value_map hier_path ~default:true ~f:(String.equal choice.hier_path) -> Some (origin, context)
         | _ -> None)
      | _ -> None in
    let active_instance = Option.filter t.active_instance ~f:(fun context ->
      not (String.equal context.source source)
      || (Option.equal String.equal module_name (Some context.module_name)
          && Option.equal String.equal hier_path context.hier_path)) in
    let t = invalidate_source t source in
    let t = { t with active_instance
      ; context_revisions = Map.set t.context_revisions ~key:source ~data:revision } in
    (* Within the affected pool, preserve only the mutation acknowledgement
       continuation. Old read-only results and discovery choices are discarded. *)
    (match pending with
     | None -> t
     | Some (origin, context) ->
       { t with navigation = Some origin; instance_origin = Some context
         ; source_commands = List.filter t.source_commands ~f:(function
             | Cancel_query token -> not (Completion.Token.equal token origin.request.token)
             | _ -> true) })
  | Query_result reply -> receive_navigation t reply
  | Completion reply ->
    (match t.completion with
     | Some c when completion_current t c ->
       let reply = { reply with candidates = List.filter reply.candidates
           ~f:(field_completion_allowed c) } in
       resolve_completion { t with completion = Some { c with model = Completion.receive c.model reply } }
      | _ -> t)
  | Completion_metadata { token; source; items } ->
    let pending = Option.is_none t.completion in
    let current = Option.first_some t.completion
      (Option.map t.completion_acceptance ~f:(fun pending -> pending.session)) in
    (match current with
     | Some c when Completion.Token.equal c.token token && completion_current t c ->
       let revision = Editor.revision (Controller.editor t.controller) in
       let metadata = List.fold (List.take items 1000) ~init:c.metadata ~f:(fun metadata info ->
         let candidate = List.find (Completion.candidates c.model) ~f:(fun candidate ->
           String.equal candidate.id info.Cobalt_error.Completion_info.candidate_id
           && match candidate.source with Lsp provider -> String.equal provider source | Buffer | Snippet -> false) in
         let selected = Option.exists (Completion.selected c.model) ~f:(fun candidate ->
           String.equal candidate.id info.candidate_id) in
         let valid = match info.revision with
           | None -> not pending && Option.is_none info.additional
           | Some at -> at = revision && selected
             && Option.equal [%equal: string * int] c.resolving (Some (info.candidate_id, at)) in
         if Option.is_none candidate || not valid then metadata else
         (* An out-of-order initial metadata event must not erase a resolved item. *)
         match Map.find metadata info.candidate_id with
         | Some previous when Option.is_some previous.additional && Option.is_none info.revision -> metadata
         | _ -> Map.set metadata ~key:info.candidate_id ~data:info) in
       let c = { c with metadata } in
       if pending then
         let ready = Option.exists (Completion.selected c.model) ~f:(fun selected ->
           Option.exists (Map.find metadata selected.id) ~f:(fun info -> Option.is_some info.additional)) in
         if ready then dismiss_completion
           (apply_final_completion { t with completion = Some c; completion_acceptance = None } c)
          else { t with completion_acceptance = Option.map t.completion_acceptance
            ~f:(fun pending -> { pending with session = c }) }
       else resolve_completion { t with completion = Some c }
     | _ -> t)
  | Servers servers ->
    let t = List.fold (Option.value t.servers ~default:[]) ~init:t ~f:(fun t previous ->
      let unchanged = List.exists servers ~f:(fun server ->
        String.equal server.Cobalt_error.Source_event.Server.source previous.source
        && Cobalt_error.Source_event.Server.equal_status server.status previous.status) in
      if unchanged then t else
        invalidate_source { t with context_revisions = Map.remove t.context_revisions previous.source }
          previous.source) in
    { t with servers = Some servers; views = View_registry.map t.views Language_servers_tile.key
        ~f:(fun state -> Language_servers_tile.inventory state servers) }
  | Owned { event = Servers _ as event; _ } -> receive t event
  | Owned { resource; generation; event } ->
    (match Session.find_resource (session t) resource with
     | Some (id, _) when Option.equal Int.equal (Session.source_generation t.session id) (Some generation) -> receive t event
     | _ -> t)
  | event ->
  let owner = match event with
    | Diagnostics { resource; _ } -> Session.find_resource (session t) resource
    | _ -> None in
  let editor = Option.map owner ~f:(fun (_, c) -> Controller.editor c) in
  let update =
    Cobalt_error.Source_event.to_update event ~current_revision:(Option.value_map editor ~default:(-1) ~f:Editor.revision)
  in
  let text = Option.value_map editor ~default:Text_buffer.empty ~f:Editor.text in
  match event with
  | Diagnostics { source; resource; _ } when Option.exists editor ~f:(fun e -> Mode.equal (Editor.mode e) Insert) ->
    let key = source, resource in
    { t with
      held =
        List.filter t.held ~f:(fun (held, _, _) ->
          not ([%equal: string * string] held key))
        @ [ key, update, text ]
    }
  | Stopped { source; _ } | Unavailable { source; _ } | Started { source; _ } ->
    apply_source (invalidate_source
      { t with context_revisions = Map.remove t.context_revisions source } source) update ~text
  | Diagnostics _ -> apply_source t update ~text
  | Owned _ | Servers _ | Completion _ | Completion_metadata _ | Query_result _
  | Instance_context_changed _ -> assert false
;;

let receive_all t ~width ~height events =
  synchronize (List.fold events ~init:t ~f:receive) ~width ~height
;;

let release_held t ~width ~height =
  let held, ready = List.partition_tf t.held ~f:(fun ((_, resource), _, _) ->
    Option.exists (Session.find_resource (session t) resource) ~f:(fun (_, c) -> Mode.equal (Editor.mode (Controller.editor c)) Insert)) in
    List.fold ready ~init:{ t with held } ~f:(fun t (_, update, text) -> apply_source t update ~text)
    |> synchronize ~width ~height
;;

type pointer_pane =
  { target_owner : Pane_buffer.t
  ; target_text : Text_buffer.t
  ; text_rect : Geometry.Rect.t
  ; target_scroll : Scroll.t
  ; target_directory : Cobalt_app.Directory_buffer.t option
  ; target_layout : Visual_layout.t
  }

let contains (rect : Geometry.Rect.t) ~x ~y =
  x >= rect.x && x - rect.x < rect.width && y >= rect.y && y - rect.y < rect.height
;;

let directory_pointer_pane t ~width ~height ~(side : Tile_shell.Layout.t option) =
  Option.bind (Session.directory_buffer (session t)) ~f:(fun directory ->
    let pane (ui : t) ~allocation ~reserve_status_row ~buffers_in_status =
      Some
        { target_owner = directory.id, false
        ; target_text = Editor.text (Controller.editor ui.controller)
        ; text_rect = (geometry_in ui ~allocation ~reserve_status_row ~buffers_in_status).text
        ; target_scroll = fitted_scroll_in ui ~allocation ~reserve_status_row ~buffers_in_status
         ; target_directory = Some directory
         ; target_layout = Visual_layout.create ~enabled:false
             (Editor.text (Controller.editor ui.controller)) ~width:0
        } in
    match side with
    | Some layout ->
      pane (surface t ~directory:true) ~allocation:layout.content
        ~reserve_status_row:false ~buffers_in_status:false
    | None when major_visible t && Option.is_some (Session.input_directory t.session) && Option.is_none (active_tab_view t) ->
      let w = workspace t ~width ~height in
      pane t ~allocation:w.document.rect ~reserve_status_row:w.reserve_status_row
        ~buffers_in_status:(buffers_in_status_in t w)
    | None -> None)
;;

let pointer_pane t ~file_ui ~width ~height ~side ~x ~y ~text_only =
  match side with
  | Some layout when contains layout.Tile_shell.Layout.outer ~x ~y ->
    Option.filter (directory_pointer_pane t ~width ~height ~side)
      ~f:(fun pane -> contains pane.text_rect ~x ~y)
  | _ ->
    match if Option.is_none side then directory_pointer_pane t ~width ~height ~side else None with
    | Some pane -> Option.some_if (contains pane.text_rect ~x ~y) pane
    | None ->
      let panes = editor_panes file_ui ~width ~height in
      (* Split chrome can take focus, but only a text cell places the cursor.
         The shared tab and feedback rows are not owned by either pane. *)
      let split_body_is_focusable = not text_only && List.length panes = 2
        && not (Option.exists (workspace_tab_rect file_ui (workspace file_ui ~width ~height))
          ~f:(contains ~x ~y)) in
      List.find_map panes ~f:(fun pane ->
        let in_split_body =
          split_body_is_focusable && contains pane.allocation ~x ~y
          && not (contains pane.geometry.status ~x ~y)
        in
        if not (in_split_body || contains pane.geometry.text ~x ~y) then None
        else Option.map (Session.find (session file_ui) pane.buffer) ~f:(fun controller ->
          { target_owner = pane.buffer, pane.secondary
          ; target_text = Editor.text (Controller.editor controller)
          ; text_rect = pane.geometry.text
          ; target_scroll = pane.scroll
           ; target_directory = None
           ; target_layout = editor_visual_layout ~enabled:(soft_wrap file_ui)
               (Controller.editor controller) ~width:pane.geometry.text.width
          }))
;;

let pointer_focusable t id =
  View_registry.installed t.views id && (Host.spec t.host id).focusable && not (view_hidden t id)
;;

let pointer_view t (w : Workspace.t) ~width ~height ~x ~y =
  (* Match the tiled layers in Frame.prepare_document, not the registry's requested
     placements. The title label is a target, but its surrounding border isn't. *)
  let is_heading id (layout : Tile_shell.Layout.t) =
    contains layout.title ~x ~y
    && (not layout.framed ||
      let focused = View_id.equal (focused_view t ~width ~height) id in
      let notice, pending =
        if focused then capture_notice t, capture_pending t else None, None in
      let title =
        View_registry.render t.views id t.controller ~hotkey_hints:t.hotkey_hints
          ~focused ~notice ~pending ~width:layout.content.width ~rows:layout.content.height
        |> Option.value_map ~default:(View_id.to_string id) ~f:(fun content -> content.title)
      in
      contains (Tile_shell.heading layout ~title) ~x ~y)
  in
  let hits id =
    not (View_id.equal id directory_id) && pointer_focusable t id
    && Option.exists (view_layout_in t w id) ~f:(fun layout ->
      contains layout.content ~x ~y || is_heading id layout)
  in
  match Option.filter (active_tab_view t) ~f:hits with
  | Some _ as target -> target
  | None ->
    List.find_map w.minors ~f:(fun pane ->
      match pane.id with Minor id when hits id -> Some id | _ -> None)
;;

let pointer_blocked t ~width ~height =
  not (has_document t) || pasting t
  || Option.is_some (effective_floating None t ~width ~height)
  || Option.is_some (Keymap.search_preview (Controller.keymap t.controller))
;;

(* Like Frame.prepare, lay out the file surface independently of the directory
   input owner when the side shell is drawn alongside it. *)
let pointer_file_surface t side =
  if Option.is_some side then surface t ~directory:false else t
;;

let pointer_editor_divider t ~width ~height =
  let side = side_layout t ~width ~height in
  let file_ui = pointer_file_surface t side in
  let w = workspace file_ui ~width ~height in
  match Session.active_id file_ui.session, Session.editor_split file_ui.session, w.second_editor with
  | Some active, Some split, Some other when w.document.rect.width > 0 ->
    let active, other =
      ((active, split.active_secondary), w.document.rect),
      ((split.other, not split.active_secondary), other) in
    let left, right = if (snd active).x < (snd other).x then active, other else other, active in
    let left_owner, left = left and right_owner, right = right in
    let x = left.x + left.width in
    let y = left.y + Bool.to_int (Option.is_some (workspace_tab_rect file_ui w)) in
    let rect =
      { Geometry.Rect.x
      ; y
      ; width = right.x - x
      ; height = left.y + left.height - Bool.to_int w.reserve_status_row - y
      }
    in
    Option.some_if (rect.width = Workspace.gap && rect.height > 0)
      ((left_owner, right_owner), rect)
  | _ -> None
;;

let apply_pointer_click_or_wheel t ~width ~height ~x ~y ~action =
  if x < 0 || x >= width || y < 0 || y >= height then t
  else
    let side = side_layout t ~width ~height in
    let file_ui = pointer_file_surface t side in
    let covered = Option.exists side ~f:(fun layout -> contains layout.outer ~x ~y) in
    let target = match action with
      | `Left_click when not covered ->
        let w = workspace file_ui ~width ~height in
        let tab = Option.bind (workspace_tab_rect file_ui w) ~f:(fun rect ->
          if not (contains rect ~x ~y) then None
          else
            let entries = tab_item_entries file_ui in
            Option.bind (File_tabs.hit (List.map entries ~f:snd) ~width:rect.width ~column:(x - rect.x))
              ~f:(fun i -> Option.map (List.nth entries i) ~f:fst)) in
        (match tab with
         | Some tab -> Some (`Tab tab)
         | None ->
           Option.map (pointer_view file_ui w ~width ~height ~x ~y) ~f:(fun id -> `View id))
      | _ -> None in
    let settle t = release_held t ~width ~height |> refit ~width ~height in
    let focus id ~show =
      if View_id.equal (focused_view t ~width ~height) id
      then t
      else (
        let t = enter_view t ~width ~height id ~show:(fun t -> show (dismiss_completion t)) in
        if View_id.equal (focused_view t ~width ~height) id
        then
          settle
            { t with snippet = None
            ; animation = Animation.create ~enabled:(Animation.enabled t.animation) }
          |> signal_views ~width ~height
        else t)
    in
    match target with
    | Some (`Tab (File id)) ->
      let t = select_file_tab (dismiss_completion t) ~width ~height id in
      settle { t with controller = Controller.cancel_pending t.controller; toggle_pending = None }
    | Some (`Tab (View id)) ->
      let show t = { t with tabs = Tab_strip.activate t.tabs (Some id); rows = None } in
      (* A hidden view can still have a title in the strip. Do not select it, or
         move focus to a tab whose shell would disappear on activation. *)
      if pointer_focusable t id && available (show t) ~width ~height id
      then focus id ~show
      else t
    | Some (`View id) ->
      if available t ~width ~height id then focus id ~show:Fn.id else t
    | None ->
       match pointer_pane t ~file_ui ~width ~height ~side ~x ~y ~text_only:(not (Poly.equal action `Left_click)) with
      | None -> t
      | Some pane ->
        let text = pane.target_text in
        let scroll = pane.target_scroll in
        let line_count = Visual_layout.count pane.target_layout in
        match action with
        | (`Wheel_up | `Wheel_down) as wheel ->
          (* Do not refit or signal the view host: even background panes retain
             their complete editor state. Limit the last page without snapping
             backwards from an existing keyboard scroll past that limit. *)
          let step = match wheel with `Wheel_up -> -3 | `Wheel_down -> 3 in
          let limit = Int.max scroll.top (line_count - pane.text_rect.height) in
          let top = Int.clamp_exn (scroll.top + step) ~min:0 ~max:limit in
          if top = scroll.top then t
          else
             { t with wheel_scrolls = Map.set t.wheel_scrolls ~key:pane.target_owner
                 ~data:{ scroll with top }
             ; animation = (if Option.equal Pane_buffer.equal (viewport_owner t.session) (Some pane.target_owner)
                then Animation.create ~enabled:(Animation.enabled t.animation)
                else t.animation) }
         | `Left_click ->
           let line = scroll.top + (y - pane.text_rect.y) in
           let placeholder = Option.exists pane.target_directory ~f:(fun d ->
             List.is_empty d.entries && not (Cobalt_app.Directory_buffer.is_dirty d)) in
           let place = contains pane.text_rect ~x ~y && line < line_count && not placeholder in
           let focus = if Option.is_some pane.target_directory && Option.is_some side
             then directory_id else document_id in
           let already_focused =
             View_id.equal focus (focused_view t ~width ~height)
             && Option.equal Pane_buffer.equal (viewport_owner t.session) (Some pane.target_owner) in
           if not place && (already_focused || Option.is_some pane.target_directory) then t
           else
             let t = dismiss_completion t in
             let t = if View_id.equal focus (focused_view t ~width ~height)
               then t else return_to_document t in
             let session = session t in
             let id, secondary = pane.target_owner in
             let focused =
               if Option.equal Pane_buffer.equal (viewport_owner session) (Some pane.target_owner)
               then Ok session
               else if Option.is_some pane.target_directory then Ok (Session.focus_directory session true)
               else if Bool.equal secondary (Session.active_editor_secondary session)
               then Session.activate session id
               else Session.focus_other_editor session in
             let positioned = Result.bind focused ~f:(fun session ->
               if not place then Ok session
               else
                  let offset = if Option.is_some pane.target_directory then
                    Text_buffer.line_start text line else
                    let column = scroll.left + (x - pane.text_rect.x) in
                    Visual_layout.offset pane.target_layout text ~row:line ~column in
                 let controller = Option.value_exn (Session.active_controller session) in
                 Result.map (Controller.place_cursor controller offset) ~f:(Session.replace_active session))
             in
             match positioned with
             | Error _ -> t
             | Ok session ->
               let t = adopt_session_state t session ~width ~height in
               let t = if not place then follow_cursor t else
                 { t with scroll; rows = Some pane.text_rect.height
                 ; wheel_scrolls = Map.remove t.wheel_scrolls pane.target_owner } in
               settle
                 { t with toggle_pending = None
                 ; snippet = None
                 ; animation = Animation.create ~enabled:(Animation.enabled t.animation)
                 }
;;

let apply_pointer t ~width ~height ~x ~y
    ~(action : [ `Left_click | `Drag | `Release | `Cancel | `Wheel_up | `Wheel_down ]) =
  match action with
  | `Cancel -> cancel_editor_divider_drag t
  | (`Drag | `Release) when Option.is_none t.editor_divider_drag -> t
  | _ when pointer_blocked t ~width ~height -> cancel_editor_divider_drag t
  | `Drag | `Release ->
    (* Once grabbed, the pointer may leave the divider or the workspace
       entirely. Check that the same pane pair still owns the divider. *)
    (match t.editor_divider_drag, pointer_editor_divider t ~width ~height with
     | Some (left, right), Some ((live_left, live_right), _)
       when Pane_buffer.equal left live_left && Pane_buffer.equal right live_right ->
       let resized = resize_editor_divider t ~width ~height ~column:x in
       let t = if phys_equal t resized then t else
         { resized with animation = Animation.create ~enabled:(Animation.enabled t.animation) } in
       if Poly.equal action `Release then cancel_editor_divider_drag t else t
     | _ -> cancel_editor_divider_drag t)
  | `Left_click ->
    let t = cancel_editor_divider_drag t in
    (match pointer_editor_divider t ~width ~height with
     | Some (owners, divider) when contains divider ~x ~y ->
       { t with editor_divider_drag = Some owners }
     | _ -> apply_pointer_click_or_wheel t ~width ~height ~x ~y ~action:`Left_click)
  | (`Wheel_up | `Wheel_down) as action ->
    apply_pointer_click_or_wheel t ~width ~height ~x ~y ~action
;;

let toggle_owner t ~width ~height =
  if terminal_capturing t then
    if terminal_running t && Option.is_none t.terminal_inspection
       && Option.is_none t.terminal_paste
    then Some (Terminal_owner (t.terminal_number, t.terminal_generation)) else None
  else if not (Host.pasting t.host)
          && View_id.equal (focused_view t ~width ~height) document_id
          && major_visible t
          && Mode.equal (Editor.mode (Controller.editor t.controller)) Insert
  then Some (Editor_owner (Session.context_id t.session))
  else None
;;

let same_toggle_owner a b = match a, b with
  | Editor_owner a, Editor_owner b -> Option.equal Buffer_id.equal a b
  | Terminal_owner (a, g), Terminal_owner (b, h) -> a = b && g = h
  | _ -> false
;;

let toggle_expired pending at =
  Time_ns.Span.( >= ) (Time_ns.diff at pending.at) (Time_ns.Span.of_ms 200.)
;;

(* ASCII only. A maximal prefix is at most [max_int]'s digits plus one space.
   Range checking precedes multiplication, including for same-length overflow. *)
let toggle_step text c =
  let digit c = Char.(c >= '0' && c <= '9') in
  let positive c = Char.(c >= '1' && c <= '9') in
  if String.is_empty text then
    if Char.equal c ' ' || positive c then `Hold (String.of_char c) else `Literal
  else if Char.equal (String.suffix text 1).[0] ' ' then
    if Char.equal c '/' then
      if String.equal text " " then `Match None
      else `Match (Some (Int.of_string (String.drop_suffix text 1)))
    else `Literal
  else if Char.equal c ' ' then `Hold (text ^ " ")
  else if digit c && String.length text < String.length (Int.to_string Int.max_value) then
    let n = Int.of_string text and d = Char.to_int c - Char.to_int '0' in
    if n <= (Int.max_value - d) / 10 then `Hold (text ^ String.of_char c)
    else `Literal
  else `Literal
;;

let rec apply t ~width ~height (input : Input.t) =
  match input with
  | Pointer _ when t.exited -> t, Controller.Status.Exit
  | Pointer _ when Option.equal Bool.equal t.mouse_reporting (Some false) -> t, Running
  | Pointer { x; y; action } -> apply_pointer t ~width ~height ~x ~y ~action |> validate_bsc, Running
  | _ ->
   let t = match input with
     | Key _ | Key_at _ | Terminal_key _ | Terminal_key_at _ | Paste_start | Resize ->
       cancel_editor_divider_drag t
     | _ -> t in
   let t = match input with
    | Key (Escape | Ctrl 'c') | Key_at { key = (Escape | Ctrl 'c'); _ } | Paste_start -> dismiss_signature t
    | _ -> t in
  let t = match input with
    | Key (Escape | Ctrl 'c') | Key_at { key = (Escape | Ctrl 'c'); _ }
        when Option.is_some t.navigation && Option.is_none t.hover && Option.is_none t.destinations
          && Option.is_none t.instances ->
      dismiss_navigation t
    | Paste_start when Option.is_some t.navigation && Option.is_none t.destinations
        && Option.is_none t.instances -> dismiss_navigation t
    | _ -> t in
  (* Even a key held by the timed toggle recognizer ends the opportunity for
     deferred edits. It need not have changed revision/cursor yet. *)
  let t = match input, t.completion_acceptance with
    | (Key _ | Key_at _ | Terminal_key _ | Terminal_key_at _ | Paste_start), Some _ ->
      dismiss_completion t
    | _ -> t in
  if t.exited
  then t, Controller.Status.Exit
  else (
     let next, status = apply_running t ~width ~height input in
      let next = match next.signature with
        | Some s when not (signature_current next s) -> dismiss_signature next
        | _ -> next in
     let next = match next.snippet with
       | Some s when not (snippet_current next s)
           || not (View_id.equal (focused_view next ~width ~height) document_id) ->
         { next with snippet = None }
       | _ -> next in
     let next = expire_completion_acceptance next ~at:(Time_ns.now ()) in
    let next = match next.toggle_pending with
      | Some pending when next.exited || not (Option.exists (toggle_owner next ~width ~height)
          ~f:(same_toggle_owner pending.owner)) -> { next with toggle_pending = None }
      | _ -> next in
    match (next, status), input with
    | (t, Controller.Status.Exit), _ -> t, Controller.Status.Exit
    | ( (t, Running)
      , ( Terminal _ | Terminal_update _ | Terminal_session_update _ | Animation_tick _ | Line_picker_work _ | File_picker_work _ | File_preview _
        | File_picker_snapshot _ | File_picker_update _ | Content_picker_snapshot _ ) ) ->
      (* Bounded background turns neither save nor place views. *)
      t, Running
     | (t, Running), _ ->
       (* This is after the input turn adopts its final controller. Earlier view
          fits may run while [feed] still owns a pre-feedback controller. *)
       let t = signal_views t ~width ~height in
       let had_basis = Option.is_some t.bsc_basis in
       let t = validate_bsc t in
       (if had_basis && Option.is_none t.bsc_basis then synchronize t ~width ~height else t), Running)

and apply_running t ~width ~height (input : Input.t) : t * Controller.Status.t =
  match input with
  | Key key -> apply_running t ~width ~height (Key_at { key; at = Time_ns.now () })
  | Toggle_tick at ->
    let t = expire_completion_acceptance t ~at in
    (match t.toggle_pending with
     | Some pending when toggle_expired pending at -> flush_toggle t ~width ~height
     | Some pending when not (Option.exists (toggle_owner t ~width ~height)
         ~f:(same_toggle_owner pending.owner)) -> { t with toggle_pending = None }, Running
     | _ -> t, Running)
  | Key_at { key; at } when not (terminal_capturing t) ->
    let c = match key with
      | Key.Char u -> Uchar.to_char u
      | _ -> None in
    timed_toggle t ~width ~height ~at ~c ~key:(Editor_key key)
      ~literal:(fun t -> apply_regular t ~width ~height (Input.Key key))
   | Paste_start when Option.is_some t.toggle_pending ->
    let t, _ = flush_toggle t ~width ~height in
    apply_running t ~width ~height Paste_start
  | Terminal_session_update { terminal; generation; event } ->
    if terminal = t.terminal_number then
      apply_running t ~width ~height (Terminal_update { generation; event })
    else if not (Map.mem t.terminal_sessions terminal) then t, Running
    else
      let selected = t.terminal_number in
      let paste = t.terminal_paste in
      let background = load_terminal t terminal (save_terminal t) in
      (* A background exit must not invalidate the selected session's paste. *)
      let background = { background with terminal_paste = None } in
      let background, _ = apply_running background ~width ~height (Terminal_update { generation; event }) in
      let t = load_terminal background selected (save_terminal background) in
      { t with terminal_paste = paste }, Running
  | Terminal_update { generation; event } ->
    if generation <> t.terminal_generation then t, Running
    else apply_running t ~width ~height (Terminal event)
  | Terminal (Snapshot snapshot) ->
    let t = if Option.is_some snapshot.exited then flush_terminal_j t else t in
    let t = { t with terminal_snapshot = Some snapshot
      ; terminal_failure = None
      ; terminal_paste = if Option.is_some snapshot.exited then
          Option.map t.terminal_paste ~f:(fun _ -> [], 0, false)
        else t.terminal_paste } in
    (if Option.is_some snapshot.exited then inspect_terminal t else t), Running
  | Terminal (Failed error) ->
    let t = flush_terminal_j t in
    let t = { t with terminal_failure = Some error } in
    (if terminal_running t then t else inspect_terminal t), Running
  | Terminal_key key ->
    apply_running t ~width ~height (Terminal_key_at { key; at = Time_ns.now () })
  | Terminal_tick at ->
    (if terminal_j_expired t at then flush_terminal_j t else t), Running
  | Terminal_key_at { key; at } ->
    let t = synchronize t ~width ~height in
    let c = if key.modifiers.ctrl || key.modifiers.alt then None else
      match key.code with Char u -> Uchar.to_char u | _ -> None in
    timed_toggle t ~width ~height ~at ~c ~key:(Shell_key key)
      ~literal:(fun t ->
        synchronize (terminal_key t ~width ~height ~at ~open_palette key) ~width ~height, Controller.Status.Running)
  | Paste_start when terminal_capturing t ->
    let t = flush_terminal_j t in
    let t = synchronize t ~width ~height in
    if Option.is_some t.terminal_paste then t, Running else
      { t with terminal_prefix = []
        ; terminal_paste = Some ([], 0, t.terminal_visible && terminal_running t
          && Option.is_none t.terminal_inspection) }, Running
  | Paste_end when Option.is_some t.terminal_paste ->
    let t = synchronize t ~width ~height in
    let chunks, _, valid = Option.value_exn t.terminal_paste in
    let t = { t with terminal_paste = None } in
    if valid && terminal_running t then
      { t with terminal_requests = (t.terminal_number, Paste (String.concat (List.rev chunks))) :: t.terminal_requests }, Running
    else
      let notice = if Option.is_some t.terminal_inspection then Cobalt_tile.Text_view.read_only
         else "Tile Term paste dropped (closed, exited, or exceeded 1 MiB)" in
      { t with host = Host.with_notice t.host notice }, Running
  | Key_at { key; at } ->
    (* Compatibility for headless callers; the frontend uses Terminal_key so no
       modifiers, navigation keys or Unicode information are lost. *)
    let module M = Cobalt_terminal.Model in
    let code, modifiers = match key with
      | Char u -> M.Char u, M.no_modifiers
      | Ctrl c -> M.Char (Uchar.of_char c), { M.no_modifiers with ctrl = true }
      | Enter -> M.Enter, M.no_modifiers
      | Tab -> M.Tab, M.no_modifiers
      | Shift_tab -> M.Tab, { M.no_modifiers with shift = true }
      | Escape -> M.Escape, M.no_modifiers
      | Backspace -> M.Backspace, M.no_modifiers
      | Delete -> M.Delete, M.no_modifiers
      | Left -> M.Left, M.no_modifiers
      | Right -> M.Right, M.no_modifiers
      | Home -> M.Home, M.no_modifiers
      | End -> M.End, M.no_modifiers in
    apply_running t ~width ~height (Terminal_key_at { key = { code; modifiers }; at })
  | Content_picker_accept request ->
    let position = ref None in
    let validate controller =
      let editor = Controller.editor controller in
      let text = Editor.text editor in
      let index = request.line - 1 in
      let invalid () = Or_error.error_string "Content result changed or invalid; reopen search (on disk)" in
      if request.line <= 0 || index >= Cobalt_core.Text_buffer.line_count text
      then invalid () else
      let line = Cobalt_core.Text_buffer.line_text text index in
      (* rg includes the final LF in raw lines; the editor's line API excludes it.
         Unsupported CR/CRLF is rejected by file IO, never normalized. *)
      let raw = line ^ (if Cobalt_core.Text_buffer.line_end text index < Cobalt_core.Text_buffer.length text
        then "\n" else "") in
      if not (String.equal raw request.expected_text)
         || String.is_empty request.literal || request.byte_column < 0
         || request.end_byte <= request.byte_column || request.end_byte > String.length line
         || request.end_byte - request.byte_column <> String.length request.literal
         || not (String.equal (String.sub line ~pos:request.byte_column
              ~len:(request.end_byte - request.byte_column)) request.literal)
      then invalid () else
      let offset = Cobalt_core.Text_buffer.line_start text index in
      Or_error.bind (Editor.display_position_of_offset editor (offset + request.end_byte)) ~f:(fun _ ->
        Or_error.map (Editor.display_position_of_offset editor (offset + request.byte_column))
          ~f:(fun p -> position := Some p)) in
    let t = match Session.open_or_activate ~must_exist:true ~validate (session t) request.path with
      | Ok (session, _) ->
        let line, column = Option.value_exn !position in
        let controller = Controller.jump (Option.value_exn (Session.active_controller session))
          ~line ~column |> Or_error.ok_exn in
        adopt_session_state (return_to_document (file_tab t)) (Session.replace_active session controller) ~width ~height
      | Error error ->
        let text = Cobalt_file_picker.Model.Candidate.display_text (Error.to_string_hum error) in
        { t with host = Host.with_notice t.host text;
          controller = Controller.update_feedback t.controller
            (Notify { source = "content picker"; scope = path t; severity = Error; text; history = true }) } in
    release_held t ~width ~height, Running
  | File_picker_accept request ->
    let report (t : t) error =
      let text = Cobalt_file_picker.Model.Candidate.display_text (Error.to_string_hum error) in
      { t with host = Host.with_notice t.host text;
        controller = Controller.update_feedback t.controller
          (Notify { source = "file picker"; scope = path t; severity = Error;
            text; history = true }) } in
    let t = if View_id.equal request.token document_id then
      match Session.open_or_activate ~must_exist:true (session t) request.path with
      | Ok (session, _) -> adopt_session_state (return_to_document (file_tab t)) session ~width ~height
      | Error error -> report t error
    else match t.split_picker_origin with
      | Some (token, origin) when View_id.equal request.token token && Option.is_none t.file_picker ->
        let t = { t with split_picker_origin = None } in
        (match editor_slot_error t with
         | Some text -> workspace_notice t ~width ~height text
         | None when not (Option.equal Buffer_id.equal (Some origin) (Session.active_id t.session)) ->
           workspace_notice t ~width ~height "Split picker's original file is no longer active; nothing opened"
         | None ->
           (match Session.split_open_file (session t) request.path with
            | Ok (session, _) -> show_editor_split t session ~width ~height
            | Error error -> report t error))
      | _ -> t in
    release_held t ~width ~height, Running
  | Content_picker_snapshot snapshot ->
    Option.iter t.content_picker ~f:(fun picker ->
      if Content_picker_tile.install picker snapshot then
        Content_picker_tile.fit picker ~rows:(minor_rows t ~width ~height Content_picker_tile.id));
    t, Running
  | Line_picker_work generation ->
    Option.iter t.line_picker ~f:(fun picker ->
      if generation = t.line_generation && Line_picker_tile.validate picker t.controller then (
        Line_picker_tile.work picker ~budget:128;
        if not (Cobalt_line_picker.Lines.busy (Line_picker_tile.session picker))
        then Line_picker_tile.fit picker ~rows:(minor_rows t ~width ~height Line_picker_tile.id)));
    t, Running
  | File_picker_snapshot snapshot ->
    Option.iter t.file_picker ~f:(fun picker -> ignore (File_picker_tile.install picker snapshot : bool));
    t, Running
  | File_picker_update update ->
    Option.iter t.file_picker ~f:(fun picker -> ignore (File_picker_tile.install_update picker update : bool));
    t, Running
  | File_preview snapshot ->
    Option.iter t.file_picker ~f:(fun picker ->
      ignore (File_picker_tile.install_preview picker snapshot : bool));
    t, Running
  | File_picker_work request ->
    Option.iter t.file_picker ~f:(fun picker ->
       let current = Cobalt_file_picker.Model.discovery_request
        (Cobalt_file_picker.Interaction.model (File_picker_tile.session picker)) in
      if Cobalt_file_picker.Model.Discovery.equal_request current request then (
        File_picker_tile.work picker ~budget:128;
        if not (Cobalt_file_picker.Interaction.busy (File_picker_tile.session picker))
        then File_picker_tile.fit picker ~rows:(minor_rows t ~width ~height File_picker_tile.id)));
    t, Running
  | _ -> apply_regular t ~width ~height input

and flush_toggle t ~width ~height : t * Controller.Status.t =
  match t.toggle_pending with
  | None -> t, Running
  | Some pending ->
    let t = { t with toggle_pending = None } in
    if not (Option.exists (toggle_owner t ~width ~height) ~f:(same_toggle_owner pending.owner))
    then t, Running
    else
      List.fold (List.rev pending.keys) ~init:(t, Controller.Status.Running)
        ~f:(fun (t, status) key ->
          if Controller.Status.equal status Exit then t, status else
          match key with
          | Editor_key key -> apply_regular t ~width ~height (Input.Key key)
          | Shell_key key ->
            terminal_key t ~width ~height ~at:pending.at ~open_palette key, Running)

and timed_toggle t ~width ~height ~at ~c ~key
    ~(literal : t -> t * Controller.Status.t) : t * Controller.Status.t =
  let owner = toggle_owner t ~width ~height in
  let t = match t.toggle_pending with
    | Some pending when not (Option.exists owner ~f:(same_toggle_owner pending.owner)) ->
      { t with toggle_pending = None }
    | _ -> t in
  let t, _ = match t.toggle_pending with
    | Some pending when toggle_expired pending at -> flush_toggle t ~width ~height
    | _ -> t, Running in
  match owner with
  | None -> literal t
  | Some owner ->
    let text = Option.value_map t.toggle_pending ~default:"" ~f:(fun p -> p.text) in
    match Option.value_map c ~default:`Literal ~f:(toggle_step text) with
    | `Hold text ->
      let keys = key :: Option.value_map t.toggle_pending ~default:[] ~f:(fun p -> p.keys) in
      let t = match owner with Terminal_owner _ -> flush_terminal_j t | Editor_owner _ -> t in
      { t with toggle_pending = Some { owner; text; keys; at } }, Running
    | `Match number ->
      let t = finalize_completion (flush_terminal_j { t with toggle_pending = None }) in
      let t = match number with
        | None -> toggle_terminal t ~width ~height
        | Some n -> select_terminal t n ~width ~height in
      synchronize t ~width ~height, Running
    | `Literal ->
      if String.is_empty text then literal t else
        let t, _ = flush_toggle t ~width ~height in
        timed_toggle t ~width ~height ~at ~c ~key ~literal

and apply_regular t ~width ~height (input : Input.t) =
  let before = Controller.editor t.controller in
  let owner = Session.context_id t.session in
  let eligible = signature_available t && Mode.equal (Editor.mode before) Insert in
  let retrigger = Option.exists t.signature ~f:(fun s -> s.active && signature_current t s) in
  let next, status = apply_regular_inner t ~width ~height input in
  let after = Controller.editor next.controller in
  let edited = Editor.revision before <> Editor.revision after
    && Controller.Document_id.equal (Controller.document_id t.controller) (Controller.document_id next.controller)
    && Option.equal Buffer_id.equal owner (Session.context_id next.session) in
  let next = if edited then dismiss_signature next else next in
  let next = if edited && eligible && next.signature_help_enabled && signature_available next
      && Mode.equal (Editor.mode after) Insert
      && (match input with Key _ -> true | _ -> false)
    then
      let character =
        let old_text = Editor.text before and text = Editor.text after in
        let cursor = Editor.cursor after in
        if Text_buffer.length text <= Text_buffer.length old_text || cursor <= 0
           || (match input with Key (Char _ | Enter | Tab) -> false | _ -> true)
        then None else
        Option.map (Text_buffer.prev_boundary text cursor) ~f:(fun start ->
          Text_buffer.slice text ~pos:start ~len:(cursor - start)) in
      start_signature next ~automatic:true ~character ~retrigger
    else next in
  next, status

and apply_regular_inner t ~width ~height (input : Input.t) =
  let t = match input with Paste_start -> finalize_completion t | _ -> t in
  (* Start from what is on screen: the stored scroll may predate a resize. *)
  let t = match input with
    | Animation_tick _ when Option.equal [%equal: int * int]
        t.fitted_dimensions (Some (width, height)) -> t
    | Resize ->
      let t = flush_terminal_j t in
      Option.iter t.file_picker ~f:File_picker_tile.clear_preview;
      let before =
        Option.map t.fitted_dimensions ~f:(fun (width, height) -> split_shown t ~width ~height)
      in
      let t = synchronize t ~width ~height in
      split_notice { t with fitted_dimensions = Some (width, height) } ~before ~width ~height
    | _ -> refit t ~width ~height in
  match input with
  | Resize -> t, Running
  | Pointer _ | Key_at _ | Toggle_tick _ | Terminal _ | Terminal_update _ | Terminal_session_update _ | Terminal_key _ | Terminal_key_at _ | Terminal_tick _ -> assert false
  | Source event -> receive_all t ~width ~height [ event ], Running
  | Vcs event -> receive_jobs t ~width ~height [ event ], Running
  | Github_actions_poll ->
    let t =
      if github_actions_visible t ~width ~height
      then signal_view t ~width ~height Github_actions_view.id (Request "poll")
      else t
    in
    t, Running
     | File_preview _ | File_picker_snapshot _ | File_picker_update _ | File_picker_work _ | File_picker_accept _ | Content_picker_accept _ | Line_picker_work _ | Content_picker_snapshot _ -> assert false
  | Animation_tick now ->
    let dt =
      Option.value_map t.animation_time ~default:0.017 ~f:(fun previous ->
        Time_ns.diff now previous |> Time_ns.Span.to_sec)
    in
    ( { t with animation = Animation.tick t.animation ~dt; animation_time = Some now }
    , Running )
  | Key _ | Paste_start | Paste_end ->
    let before = cursor_position t ~width ~height in
    let before_workspace = t.workspace_prefs
    and before_focus = focused_view t ~width ~height
    and before_placements = View_registry.placements t.views
    and before_presentation = t.presentation in
     let before_buffer = viewport_owner t.session in
    let before_controller = t.controller in
    let t, status =
      match input with
       | Paste_start ->
          ( { t with host = Host.paste_start t.host ~available:(available t ~width ~height); paste_buffer = Session.context_id t.session }
        , Controller.Status.Running )
      | Paste_end ->
        (match Host.paste_end t.host with
         | host, `Not_pasting -> { t with host }, Running
          | host, `Deliver (owner, text) when View_id.equal owner document_id ->
            if Option.equal Buffer_id.equal t.paste_buffer (Session.context_id t.session) && major_visible t
            then feed ~width ~height { t with host } (Paste text)
            else { t with host }, Running
         | host, `Deliver (owner, text) ->
           paste_capture { t with host } ~width ~height owner text, Running
         | host, `Reject (owner, text) -> pane_notice { t with host } ~source:owner text, Running)
      | Key key when Host.pasting t.host -> { t with host = Host.paste_key t.host key }, Running
        | Key key when not (has_document t) ->
          feed t ~width ~height (Key key)
        | Key key -> route ~width ~height t key
         | Pointer _ | Key_at _ | Toggle_tick _ | Terminal _ | Terminal_update _ | Terminal_session_update _ | Terminal_key _ | Terminal_key_at _ | Terminal_tick _ -> assert false
       | Animation_tick _ | Resize | Source _ | Vcs _ | Github_actions_poll | File_preview _ | File_picker_snapshot _ | File_picker_update _ | File_picker_work _ | File_picker_accept _ | Content_picker_accept _ | Line_picker_work _ | Content_picker_snapshot _ -> assert false
    in
    let t =
      let before = Controller.editor before_controller and after = Controller.editor t.controller in
       if Option.equal Pane_buffer.equal before_buffer (viewport_owner t.session)
         && (Controller.motion_serial before_controller <> Controller.motion_serial t.controller
             || Editor.cursor before <> Editor.cursor after
             || Editor.revision before <> Editor.revision after
             || not (Controller.Document_id.equal (Controller.document_id before_controller)
                       (Controller.document_id t.controller)))
      then follow_cursor t
      else t in
    let t = release_held t ~width ~height in
    let t = refit t ~width ~height in
    let after = cursor_position t ~width ~height in
    let was_active = Animation.active t.animation in
    let animation =
      if bare t || (not (Workspace.Prefs.equal before_workspace t.workspace_prefs))
           || not (Option.equal Pane_buffer.equal before_buffer (viewport_owner t.session))
         || not
              ([%equal: (View_id.t * View_registry.Placement.t) list]
                 before_placements (View_registry.placements t.views))
         || not (View_id.equal before_focus (focused_view t ~width ~height))
         || not (Presentation.equal before_presentation t.presentation)
      then Animation.create ~enabled:(Animation.enabled t.animation)
      else Animation.retarget t.animation ~from:before ~to_:after
    in
    ( { t with
        animation
      ; animation_time =
          (if (not was_active) && Animation.active animation
           then None
           else t.animation_time)
      ; exited = Controller.Status.equal status Exit
      }
    , status )
;;

(* Consecutive [Source] inputs, as a frontend delivers a batch of source events, are
   one step: the same result as applying them one by one, with one synchronization.
   Consecutive [Vcs] inputs (a runner's batch) likewise. *)
let apply_all ?(after_step = Fn.id) t ~width ~height inputs =
  let steps =
    List.group inputs ~break:(fun (a : Input.t) (b : Input.t) ->
      match a, b with
      | Source _, Source _ | Vcs _, Vcs _ -> false
      | _ -> true)
  in
  List.fold_until
    steps
    ~init:t
    ~f:(fun t step ->
      let result =
        match step with
        | Source _ :: _ when t.exited -> t, Controller.Status.Exit
        | Source _ :: _ ->
          let t = refit t ~width ~height in
          ( receive_all
              t
              ~width
              ~height
              (List.filter_map step ~f:(function
                 | Input.Source event -> Some event
                 | _ -> None))
          , Controller.Status.Running )
        | Vcs _ :: _ when t.exited -> t, Controller.Status.Exit
        | Vcs _ :: _ ->
          let t = refit t ~width ~height in
          ( receive_jobs t ~width ~height
              (List.filter_map step ~f:(function
                 | Input.Vcs event -> Some event
                 | _ -> None))
            |> signal_views ~width ~height
          , Controller.Status.Running )
        | [ input ] -> apply t ~width ~height input
        | _ -> assert false
      in
      match result with
       | t, Running -> Continue (after_step t)
      | t, Exit -> Stop (t, Controller.Status.Exit))
    ~finish:(fun t -> t, Running)
;;

let adopt_session t session ~width ~height =
  release_held (adopt_session_state { t with snippet = None } session ~width ~height) ~width ~height
;;

let take_file_picker_activation t =
  { t with file_picker_activation = None }, t.file_picker_activation
;;

let is_split_file_request (request : View_id.t Cobalt_file_picker.Model.Request.t) =
  String.is_prefix (View_id.to_string request.token) ~prefix:split_picker_token_prefix
;;

let take_content_picker_activation t =
  { t with content_picker_activation = false }, t.content_picker_activation
;;

let with_notice ?(source = "file picker") t text =
  let text = Cobalt_file_picker.Model.Candidate.display_text text in
  { t with host = Host.with_notice t.host text;
    controller = Controller.update_feedback t.controller
      (Notify { source; scope = path t; severity = Error;
        text; history = true }) }
;;

let with_silver_result t result =
  let severity, text =
    match result with
    | Ok text -> Cobalt_error.Error.Severity.Info, text
    | Error text -> Cobalt_error.Error.Severity.Error, text
  in
  let text = Cobalt_file_picker.Model.Candidate.display_text text in
  { t with
    host = Host.with_notice t.host text
  ; controller = Controller.update_feedback t.controller
      (Notify { source = "silver-overview"; scope = None; severity; text; history = true })
  }
;;

let receive_silver_connect_result t ~generation result =
  if Option.equal Int.equal t.silver_connecting (Some generation)
  then with_silver_result { t with silver_connecting = None } result
  else t
;;

let document_decorations_enabled t = t.document_decorations_enabled
let document_decorations_available t = t.document_decorations_available
let enable_document_decorations_override t =
  { t with document_decorations_override = true; document_decorations_enabled = true }
;;
let with_document_decorations ?enabled t ~available =
  { t with document_decorations_available = available
    ; document_decorations_enabled = Option.value enabled ~default:t.document_decorations_enabled }
;;

let open_file t ~width ~height path =
  Or_error.map (open_file_session t ~width ~height path) ~f:(fun (t, id) ->
    release_held t ~width ~height, id)
;;

let open_location t ~width ~height request =
  Result.map (Session.open_location (session t) request) ~f:(fun (session, id) ->
    let t = return_to_document (file_tab t) in
    (* Any remaining paste bytes still belong to their start owner, not the
       location the host just opened (which might be in the same document). *)
    let t = { t with host = Host.invalidate_paste t.host document_id } in
    adopt_session t session ~width ~height, id)
;;
let receive_harness t ~width ~height ~request result =
  let t = { t with harness_busy = false } in
  match result with
  | Error error -> with_notice ~source:"Quick-Harness" t error
  | Ok (Cobalt_harness.Protocol.Created { root; entry }, _) ->
    (match open_file t ~width ~height entry with
     | Error error -> with_notice ~source:"Quick-Harness" t (Error.to_string_hum error)
     | Ok (t, _) -> { t with harness_root = Some root
         ; host = Host.with_notice t.host ("Created scratch: " ^ root) })
  | Ok (Finished run, wave) ->
    let t = { t with harness_root = Some run.project_root } in
    let summary = sprintf "Quick-Harness %s: %s (exit %d). Log: %s"
      run.run_id run.status run.exit_code run.log_path in
    let t = { t with host = Host.with_notice t.host summary
      ; controller = Controller.update_feedback t.controller
          (Notify { source = "Quick-Harness"; scope = Some run.project_root
            ; severity = (if run.exit_code = 0 then Info else Error); text = summary; history = true }) } in
    if String.equal request "log" then
      (match open_file t ~width ~height run.log_path with
       | Ok (t, _) -> t | Error error -> with_notice t (Error.to_string_hum error))
    else match wave with
      | Some (Ok wave) ->
        let t = return_to_document t |> dismiss_navigation in
        { t with waveform = Some (Waveform_tile.create wave run (Option.value_exn run.waveform))
          ; host = Host.focus t.host Waveform_tile.id }
      | Some (Error error) -> with_notice ~source:"Quick-Harness" t (summary ^ " | VCD: " ^ error)
      | None -> { t with host = Host.with_notice t.host (summary ^ " | No waveform artifact") }
;;
let receive_bsc t ~width ~height (request : Bsc.request) (result : Bsc.result) =
  if t.exited || not t.bsc_running || request.id <> t.bsc_serial then t else
  let t = validate_bsc t in
  let source = Bsc.source request.id in
  let current = Option.is_some t.bsc_basis in
  let controller =
    if not current then t.controller else
    let grouped = String.Map.of_alist_multi result.findings in
    Map.fold grouped ~init:t.controller ~f:(fun ~key:resource ~data:findings controller ->
      Controller.update_feedback controller
        (Diagnostics_received { source; resource; findings; revision = None; current_revision = 0 }))
  in
  let text = sprintf "%s (%s): %s%s" source (Bsc.action_name request.action) result.status
    (if current then "" else " — findings discarded after editor changes; save and run again") in
  let severity : Cobalt_error.Error.Severity.t =
    if not result.success then Error else if current then Info else Warning in
  synchronize { t with bsc_running = false
    ; bsc_basis = if List.is_empty result.findings then None else t.bsc_basis
    ; host = Host.with_notice t.host text
    ; controller = Controller.update_feedback controller
        (Notify { source = "BSC"; scope = Some result.root; severity; text; history = true }) } ~width ~height
;;

let activate_buffer t ~width ~height id =
  let t = finalize_completion t in
  Or_error.map (Session.activate (session t) id) ~f:(fun session ->
    adopt_session (return_to_document (file_tab t)) session ~width ~height)
;;
let show_directory ?select t ~width ~height path =
  let t = finalize_completion t in
  Or_error.map (Session.show_directory ?select (session t) path) ~f:(fun session -> adopt_session (leave_bare t) session ~width ~height)
;;
let open_directory t ~width ~height path =
  let open Or_error.Let_syntax in
  let%bind () =
    Or_error.try_with (fun () ->
      if Filename.is_relative path
      then failwith "Directory path must be absolute";
      if not (Poly.equal (Core_unix.stat path).st_kind Core_unix.S_DIR)
      then failwith "Path is not a directory")
  in
  (* Like hosted open_location, validate before changing the live editing
     context. Session.show_directory finishes that context on success. *)
  let%map session = Session.show_directory (session t) path in
  let session = Session.set_directory_placement session Major in
  let t = return_to_document (file_tab (leave_bare t)) in
  let t = { t with host = Host.invalidate_paste t.host document_id } in
  adopt_session t session ~width ~height
;;
let close_buffer t ~width ~height id ~force =
  let t = finalize_completion t in
  let t, closed = close_buffer_state t ~width ~height id ~force in
  release_held t ~width ~height, closed
;;
let close_current t ~width ~height ~force =
  match Session.active_id (session t) with
  | None -> t, false
  | Some id -> close_buffer t ~width ~height id ~force
;;
let save_all t ~width ~height =
  let t = finalize_completion t in
  let session, results = Session.save_all (session t) in
  adopt_session t session ~width ~height, results
;;
let quit_session t ~width ~height ~force =
  let t = finalize_completion t in
  let session, status = Session.quit (session t) ~force in
  adopt_session t session ~width ~height, status
;;

(* Project session layout ([Project_session.Layout]). Tile names are view ids. *)

let status_tile_visible t = t.workspace_prefs.status_visible && not (view_hidden t status_id)

(* A registered view shown beside the document in Workspace presentation: placed in
   the band or the split and not hidden by [hide]. View tabs are excluded; they belong
   to the tab strip, like file tabs. Independent of Zen/Bare and of screen size. *)
let view_tile_visible t id =
  (not (view_hidden t id))
  && Option.exists (View_registry.placement t.views id) ~f:(function
    | Band | Split -> true
    | Hidden | Tab -> false)
;;

let side_directory_shown t =
  Option.exists (Session.directory_presentation t.session) ~f:(fun p ->
    Poly.equal p.placement Session.Side)
  && not (directory_hidden t)
;;

let layout_snapshot t : Project_session.Layout.t =
  let visible_tiles =
    (if status_tile_visible t then [ View_id.to_string status_id ] else [])
    @ List.filter_map (View_registry.ids t.views) ~f:(fun id ->
      Option.some_if (view_tile_visible t id) (View_id.to_string id))
    |> List.dedup_and_sort ~compare:String.compare
  in
  { presentation =
      (match t.presentation with
       | Workspace -> Workspace
       | Zen -> Zen
       | Bare -> Bare)
  ; preset =
      Option.map t.last_layout ~f:(fun (layout : View_command.Layout.t) :
        Project_session.Layout.preset ->
        match layout with
        | Default -> Default
        | Silver -> Silver)
  ; visible_tiles
  ; directory_side = side_directory_shown t
  }
;;

(* Make the visible view tiles exactly [names] (installed ones; others ignored). Hides
   first, so a freed split can be reused; shows where the view opens, the band when
   that is a tab or an occupied split. No notices; focus returns to the document only
   when a closed view had it. *)
let restore_view_tiles t ~width ~height names =
  let wanted = String.Set.of_list names in
  let wants id = Set.mem wanted (View_id.to_string id) in
  let t = reveal_tile t (View status_id) in
  let t =
    { t with
      workspace_prefs = { t.workspace_prefs with status_visible = wants status_id }
    ; rows = None
    }
  in
  let ids = View_registry.ids t.views in
  let t =
    List.fold ids ~init:t ~f:(fun t id ->
      if view_tile_visible t id && not (wants id) then close_view t ~width ~height id else t)
  in
  List.fold ids ~init:t ~f:(fun t id ->
    if (not (wants id)) || view_tile_visible t id
    then t
    else (
      let t = reveal_tile t (View id) in
      match View_registry.placement t.views id with
      | None | Some (Band | Split) -> t
      | Some ((Hidden | Tab) as previous) ->
        let placement : View_registry.Placement.t =
          match View_registry.opens_in t.views id with
          | Split
            when Option.is_none (Session.editor_split t.session)
                 && Option.is_none (View_registry.split t.views) -> Split
          | Split | Band | Tab | Hidden -> Band
        in
        let was_active_tab = Option.exists (active_tab_view t) ~f:(View_id.equal id) in
        let t =
          { t with views = View_registry.set_placement t.views id placement; rows = None }
        in
        if View_registry.Placement.equal previous Tab && was_active_tab then file_tab t else t))
;;

(* The side browser as [Directory_side] shows it (the remembered or startup
   directory), with input left in the file editor when there is one. *)
let restore_side_directory t ~width ~height =
  if side_directory_shown t
  then t
  else (
    let t =
      Option.value_map (Session.directory_buffer t.session) ~default:t ~f:(fun d ->
        reveal_tile t (Directory d.id))
    in
    if side_directory_shown t
    then t
    else (
      let session = Session.set_directory_placement (session t) Side in
      let session =
        if Option.is_some (Session.active_id session)
        then Session.focus_directory session false
        else session
      in
      adopt_session_state ~keep_view_tab:true ~keep_focus:true t session ~width ~height))
;;

(* Through the same toggles as [Space v z] and the Bare binding, so [bare_return]
   stays coherent. *)
let restore_presentation t ~width ~height (presentation : Project_session.Layout.presentation) =
  match presentation with
  | Bare -> if bare t then t else apply_view_command t ~width ~height Toggle_bare
  | Workspace | Zen ->
    let t = if bare t then apply_view_command t ~width ~height Toggle_bare else t in
    let want_zen =
      match presentation with
      | Zen -> true
      | Workspace | Bare -> false
    in
    if Bool.equal (zen t) want_zen then t else apply_view_command t ~width ~height Toggle_zen
;;

let restore_layout t ~width ~height (layout : Project_session.Layout.t) =
  let original = t in
  try
    let t =
      match layout.preset with
      | None -> t
      | Some _ when not t.standalone_layouts -> t
      | Some preset ->
        let preset : View_command.Layout.t =
          match preset with
          | Default -> Default
          | Silver -> Silver
        in
        if View_command.Layout.equal preset Silver && not (silver_layout_available t)
        then t
        else apply_layout ~notify:false t ~width ~height preset
    in
    let t = restore_view_tiles t ~width ~height layout.visible_tiles in
    let t = if layout.directory_side then restore_side_directory t ~width ~height else t in
    restore_presentation t ~width ~height layout.presentation
  with
  | _ -> original
;;

(* Configuration's [startup_layout]: the palette preset without its notice, keeping
   the presentation (Zen, Workspace or Bare) the startup already chose. *)
let apply_startup_layout t ~width ~height (layout : View_command.Layout.t) =
  if not t.standalone_layouts
     || (View_command.Layout.equal layout Silver && not (silver_layout_available t))
  then t
  else (
    let presentation : Project_session.Layout.presentation =
      if bare t then Bare else if zen t then Zen else Workspace
    in
    let t = apply_layout ~notify:false t ~width ~height layout in
    restore_presentation t ~width ~height presentation)
;;

let last_layout t = t.last_layout

let restore_buffers t ~width ~height ~root buffers =
  let session, restored = Session.restore_buffers (session t) ~root buffers in
  adopt_session t session ~width ~height, restored
;;

let notify ?(history = true) t ~source ~severity text =
  let text = Cobalt_file_picker.Model.Candidate.display_text text in
  { t with
    controller =
      Controller.update_feedback t.controller
        (Notify { source; scope = None; severity; text; history })
  }
;;
