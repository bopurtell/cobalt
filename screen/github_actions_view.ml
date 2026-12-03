open! Core
open Cobalt_input
module A = Cobalt_vcs_github.Actions
module Job = Cobalt_vcs.Job
module Nav = Cobalt_tile.Navigation
module Text = Cobalt_tile.Text_view
module Outcome = View_registry.Outcome
module Ask = View_registry.Ask
module Ui = Github_ui

let id = Cobalt_tile.View_id.of_string "github-actions"
let spec = Cobalt_tile.Spec.read_only_text id ~title:"GitHub Actions"

type request =
  | Detect
  | Runs
  | Jobs of A.run
  | Logs
  | Mutation of A.mutation

type feedback =
  | Notice of string
  | Read_error of string

type t =
  { cwd : string
  ; repo : A.repo option
  ; runs : A.run list
  ; run : A.run option
  ; jobs : A.job list
  ; run_selection : int Nav.Selection.t
  ; job_selection : int Nav.Selection.t
  ; text : Text.t option
  ; query : string
  ; sequence : int
  ; pending : (Job.Id.t * request) option
  ; feedback : feedback option
  }

type action =
  | Refresh
  | Poll
  | Move of Nav.Motion.t
  | Inspect
  | Back
  | Log of bool
  | Dispatch
  | Dispatch_fields of (string * string) list
  | Mutate of A.mutation
  | Cancel
  | Rerun of bool
  | Download
  | Download_to of int * string
  | Search
  | Find of string
  | Text of Text.Action.t
  | Finished of Job.Report.t

let run_keys t = List.map t.runs ~f:(fun (r : A.run) -> r.id)
let job_keys t = List.map t.jobs ~f:(fun (j : A.job) -> j.id)

module Layout = struct
  type t =
    { runs : Geometry.Rect.t option
    ; overview : Geometry.Rect.t option
    ; jobs : Geometry.Rect.t option
    ; steps : Geometry.Rect.t option
    }

  let compute ~width ~rows ~inspecting =
    let width = Int.max 0 width and rows = Int.max 0 rows in
    let rect x y width height = Some { Geometry.Rect.x; y; width; height } in
    if width >= (if inspecting then 110 else 80) && rows >= (if inspecting then 11 else 9)
    then (
      let left = Int.clamp_exn (width / 3) ~min:32 ~max:52 in
      let x = left + 1 in
      let right = width - x in
      let overview = rect x 0 right (if inspecting then 6 else rows) in
      let jobs_width = Int.max 41 (right / 2) in
      { runs = rect 0 0 left rows
      ; overview
      ; jobs = if inspecting then rect x 7 jobs_width (rows - 7) else None
      ; steps =
          if inspecting
          then rect (x + jobs_width + 1) 7 (right - jobs_width - 1) (rows - 7)
          else None
      })
    else if inspecting && width >= 65 && rows >= 11
    then (
      let jobs_width = Int.max 41 (width / 2) in
      { runs = None
      ; overview = rect 0 0 width 6
      ; jobs = rect 0 7 jobs_width (rows - 7)
      ; steps = rect (jobs_width + 1) 7 (width - jobs_width - 1) (rows - 7)
      })
    else if inspecting && rows >= 11
    then (
      let overview_height = if rows >= 18 then 6 else 0 in
      let top = if overview_height > 0 then overview_height + 1 else 0 in
      let jobs_height = (rows - top - 1) / 2 in
      { runs = None
      ; overview = if overview_height > 0 then rect 0 0 width overview_height else None
      ; jobs = rect 0 top width jobs_height
      ; steps = rect 0 (top + jobs_height + 1) width (rows - top - jobs_height - 1)
      })
    else if not inspecting && rows >= 14
    then (
      let top = rows / 2 in
      { runs = rect 0 0 width top
      ; overview = rect 0 (top + 1) width (rows - top - 1)
      ; jobs = None
      ; steps = None
      })
    else
      { runs = if inspecting then None else rect 0 0 width rows
      ; overview = None
      ; jobs = if inspecting then rect 0 0 width rows else None
      ; steps = None
      }
  ;;

  let content r =
    let policy : Tile_shell.Policy.t =
      { padding = 0; min_content_width = 4; min_content_height = 1; bare_labels = false }
    in
    (Tile_shell.layout policy r).content
  ;;

  let capacity rect = Option.value_map rect ~default:0 ~f:(fun r -> (content r).height)

  let width rect = Option.value_map rect ~default:0 ~f:(fun r -> (content r).width)
end

let fit t ~rows ~width =
  let layout = Layout.compute ~width ~rows ~inspecting:(Option.is_some t.run) in
  { t with
    run_selection =
      Nav.Selection.fit t.run_selection (run_keys t) ~equal:Int.equal
        ~rows:(Layout.capacity layout.runs)
  ; job_selection =
      Nav.Selection.fit t.job_selection (job_keys t) ~equal:Int.equal
        ~rows:(Layout.capacity layout.jobs)
  ; text = Option.map t.text ~f:(Text.fit ~rows ~width)
  }
;;

let hint =
  "j/k Enter inspect | r refresh | l/L logs | d dispatch | c cancel | f/F rerun | a \
   artifacts"
;;

let key =
  Type_equal.Id.create ~name:"github-actions" (fun _ -> Sexp.Atom "github-actions")
;;

let text s = Some (Text.create ~cell_width:Cell_map.width s)

let selected_run t =
  match t.run with
  | Some _ as r -> r
  | None -> List.nth t.runs t.run_selection.index
;;

let selected_job t =
  match t.run with
  | None -> None
  | Some _ -> List.nth t.jobs t.job_selection.index
;;

let selected_job_id t = Option.map (selected_job t) ~f:(fun (j : A.job) -> j.id)

let submit t controller request step =
  let sequence = t.sequence + 1 in
  let job_id = { Job.Id.generation = -1002; sequence } in
  let lane =
    match request with
    | Mutation _ -> None
    | _ -> Some "github-actions:read"
  in
  match Job.create ~id:job_id ?lane [ step ] with
  | Error e ->
    { t with feedback = Some (Notice (Error.to_string_hum e)) }, Outcome.create controller
  | Ok job ->
    ( { t with sequence; pending = Some (job_id, request) }
    , Outcome.create ~jobs:[ job ] controller )
;;

let refresh t controller =
  match t.repo with
  | None -> submit t controller Detect (A.detect ~cwd:t.cwd)
  | Some repo -> submit t controller Runs (A.listing repo)
;;

let mutation_success = function
  | A.Dispatch { workflow; ref_; _ } -> sprintf "Dispatched %s at %s" workflow ref_
  | Cancel id -> sprintf "Cancellation requested for run %d" id
  | Rerun (id, failed) ->
    sprintf
      "Requested rerun of %s jobs for run %d"
      (if failed then "failed" else "all")
      id
  | Download (id, dir) -> sprintf "Downloaded artifacts for run %d to %s" id dir
;;

let loading_logs t =
  match t.pending with
  | Some (_, Logs) -> true
  | _ -> false
;;

let close_jobs t =
  { t with
    run = None
  ; jobs = []
  ; job_selection = Nav.Selection.empty
  ; pending =
      (match t.pending with
       | Some (_, Jobs _) | Some (_, Logs) -> None
       | p -> p)
  }
;;

let perform t controller ~context:_ ~rows:height ~width action =
  let t = fit t ~rows:height ~width in
  let done_ t = t, Outcome.create controller in
  let message s = done_ { t with feedback = Some (Notice s) } in
  let confirm mutation label =
    ( t
    , Outcome.create
        controller
        ~ask:
          (Ask.Confirm
             { title = "GitHub Actions"
             ; message = label
             ; yes = Mutate mutation
             ; no = None
             }) )
  in
  let with_run f =
    Option.value_map (selected_run t) ~default:(message "Select a run first") ~f
  in
  match action with
  | Finished report ->
    (match t.pending with
     | Some (job_id, request) when Job.Id.equal job_id report.id ->
       let t =
         { t with
           pending = None
         ; feedback =
             (match t.feedback with
              | Some (Read_error _) -> None
              | other -> other)
         }
       in
       let result value f =
         match value with
         | Ok value -> f value
         | Error e ->
           done_ { t with feedback = Some (Read_error (Error.to_string_hum e)) }
       in
       (match request with
        | Detect ->
          result (A.detected ~cwd:t.cwd report.steps) (fun repo ->
            refresh { t with repo = Some repo } controller)
        | Runs ->
          result (A.listed report.steps) (fun runs ->
            let t = { t with runs } in
            match t.repo, t.run with
            | Some repo, Some previous ->
              let run =
                List.find runs ~f:(fun (r : A.run) -> r.id = previous.id)
                |> Option.value ~default:previous
              in
              submit { t with run = Some run } controller (Jobs run) (A.jobs repo run.id)
            | _ -> done_ t)
        | Jobs run ->
          result (A.jobs_listed report.steps) (fun snapshot ->
            let run =
              { run with
                status = Option.value snapshot.run_status ~default:run.status
              ; conclusion = Option.value snapshot.run_conclusion ~default:run.conclusion
              }
            in
            let runs =
              List.map t.runs ~f:(fun (r : A.run) -> if r.id = run.id then run else r)
            in
            done_ { t with run = Some run; jobs = snapshot.jobs; runs })
        | Logs ->
          result (A.log_text report.steps) (fun log ->
            let log =
              if String.is_empty (String.strip log)
              then "No log output available"
              else log
            in
            done_ { t with text = text log; query = ""; feedback = None })
        | Mutation mutation ->
          (match Cobalt_vcs_github.Gh.output report.steps with
           | Error e ->
             let message = "Operation failed: " ^ Error.to_string_hum e in
             ( { t with feedback = Some (Notice message) }
             , Outcome.create ~notice:(`Post message) controller )
           | Ok _ ->
             let message = mutation_success mutation in
             let t, outcome =
               refresh { t with feedback = Some (Notice message); text = None } controller
             in
             t, { outcome with notice = Some (`Post message) }))
     | _ -> done_ t)
  | Text action ->
    (match t.text with
     | None -> done_ t
     | Some view ->
       let view, effect = Text.perform view ~rows:height ~width action in
       { t with text = Some view }, Outcome.create ?effect controller)
  | Find query ->
    (match t.text with
     | None -> done_ t
     | Some view ->
       let haystack = Text.text view in
       let pos =
         String.substr_index
           haystack
           ~pattern:query
           ~pos:(Int.min (String.length haystack) (Text.cursor view + 1))
       in
       let pos = Option.first_some pos (String.substr_index haystack ~pattern:query) in
       (match pos with
        | None -> message "No match"
        | Some pos ->
          done_ { t with query; text = Some (Text.jump view pos); feedback = None }))
  | Search ->
    ( t
    , Outcome.create
        controller
        ~ask:
          (Ask.Prompt
             { title = "Search log or steps"
             ; initial = t.query
             ; validate =
                 (fun s -> if String.is_empty s then Some "Enter search text" else None)
             ; accept = (fun s -> Find s)
             ; cancel = None
             }) )
  | Move _ when loading_logs t -> message "Escape cancels the pending log request"
  | Move motion ->
    let layout = Layout.compute ~width ~rows:height ~inspecting:(Option.is_some t.run) in
    (match t.run with
     | None ->
       done_
         { t with
           run_selection =
             Nav.Selection.move
               t.run_selection
               (run_keys t)
               ~equal:Int.equal
                ~rows:(Layout.capacity layout.runs)
               motion
         }
     | Some _ ->
       done_
         { t with
           job_selection =
             Nav.Selection.move
               t.job_selection
               (job_keys t)
               ~equal:Int.equal
                ~rows:(Layout.capacity layout.jobs)
               motion
         })
  | Mutate mutation ->
    (match t.pending, t.repo with
     | Some (_, Mutation _), _ -> message "Wait for the current operation to finish"
     | _, None -> message "Refresh to detect repository"
     | _, Some repo ->
       submit
         { t with feedback = None }
         controller
         (Mutation mutation)
         (A.mutation repo mutation))
  | Back ->
    if loading_logs t
    then
      refresh
        { t with pending = None; feedback = Some (Notice "Log request cancelled") }
        controller
    else if Option.is_some t.text
    then done_ { t with text = None }
    else done_ (close_jobs t)
  | _
    when Option.exists t.pending ~f:(fun (_, request) ->
           match request with
           | Mutation _ -> true
           | _ -> false) -> message "Wait for the current operation to finish"
  | Refresh -> refresh { t with text = None; feedback = None } controller
  | Poll -> refresh t controller
  | Inspect ->
    (match t.repo, t.run with
     | Some repo, None ->
       with_run (fun run ->
         submit
           { t with
             run = Some run
           ; jobs = []
           ; job_selection = Nav.Selection.empty
           ; feedback = None
           }
           controller
           (Jobs run)
           (A.jobs repo run.id))
     | _, Some _ ->
       (match selected_job t with
        | None -> message "No jobs"
        | Some job ->
          let lines =
            List.map job.steps ~f:(fun (s : A.step) ->
              sprintf "%s [%s %s]" s.name s.status s.conclusion)
          in
          done_
            { t with
              text =
                text
                  (String.concat
                     ~sep:"\n"
                     (job.name
                      ::
                      (if List.is_empty lines then [ "No steps reported yet" ] else lines)
                     ))
            ; query = ""
            })
     | _ -> message "Refresh to detect the repository")
  | Log failed ->
    (match t.repo with
     | None -> message "Refresh to detect the repository"
     | Some repo ->
       with_run (fun run ->
         let job = selected_job_id t in
         submit
           { t with feedback = None }
           controller
           Logs
           (A.logs repo run.id ~job ~failed)))
  | Dispatch ->
    let selected = selected_run t in
    let default_ref =
      Option.value_map t.repo ~default:"" ~f:(fun repo -> repo.default_branch)
    in
    let ref_ =
      match selected with
      | Some run when not (String.is_empty run.branch) -> run.branch
      | _ -> default_ref
    in
    ( t
    , Outcome.create
        controller
        ~ask:
          (Ask.Form
             { title = "Dispatch workflow"
             ; fields =
                 [ ( "workflow"
                   , Option.value_map selected ~default:"" ~f:(fun run -> run.workflow) )
                 ; "ref", ref_
                 ; "inputs (JSON)", "{}"
                 ]
             ; accept = (fun fields -> Dispatch_fields fields)
             }) )
  | Dispatch_fields fields ->
    let field name =
      List.Assoc.find fields name ~equal:String.equal |> Option.value ~default:""
    in
    let workflow = String.strip (field "workflow")
    and ref_ = String.strip (field "ref") in
    if String.is_empty workflow || String.is_empty ref_
    then message "Workflow and ref are required"
    else (
      match
        Or_error.try_with (fun () ->
          Yojson.Safe.from_string (field "inputs (JSON)")
          |> Yojson.Safe.Util.to_assoc
          |> List.map ~f:(fun (k, v) ->
            ( k
            , match v with
              | `String s -> s
              | `Bool _ | `Int _ | `Float _ -> Yojson.Safe.to_string v
              | _ -> failwith "Inputs must be strings, numbers or booleans" )))
      with
      | Error e -> message (Error.to_string_hum e)
      | Ok inputs ->
        confirm
          (A.Dispatch { workflow; ref_; inputs })
          (sprintf "Dispatch %s at %s?" workflow ref_))
  | Cancel ->
    with_run (fun run -> confirm (A.Cancel run.id) (sprintf "Cancel run %d?" run.id))
  | Rerun failed ->
    with_run (fun run ->
      confirm
        (A.Rerun (run.id, failed))
        (sprintf "Rerun %s jobs for run %d?" (if failed then "failed" else "all") run.id))
  | Download ->
    with_run (fun run ->
      ( t
      , Outcome.create
          controller
          ~ask:
            (Ask.Prompt
               { title = "Artifact destination directory"
               ; initial = Filename.concat t.cwd (sprintf "artifacts-%d" run.id)
               ; validate =
                   (fun s ->
                     if Filename.is_relative s
                     then Some "Enter an absolute directory"
                     else None)
               ; accept = (fun s -> Download_to (run.id, s))
               ; cancel = None
               }) ))
  | Download_to (id, dir) ->
    confirm
      (A.Download (id, dir))
      (sprintf "Download artifacts of run %d into %s?" id dir)
;;

let interpret t keys : action Cobalt_tile.Content_key.t =
  let char c = List.equal Key.equal keys [ Key.char c ] in
  match t.text with
  | Some view ->
    if char '/'
    then Action Search
    else if char 'n' && not (String.is_empty t.query)
    then Action (Find t.query)
    else Cobalt_tile.Content_key.map (Text.interpret view keys) ~f:(fun a -> Text a)
  | None ->
    if char 'r'
    then Action Refresh
    else if char 'b' && (Option.is_some t.run || loading_logs t)
    then Action Back
    else if char 'l'
    then Action (Log false)
    else if char 'L'
    then Action (Log true)
    else if char 'd'
    then Action Dispatch
    else if char 'c'
    then Action Cancel
    else if char 'f'
    then Action (Rerun true)
    else if char 'F'
    then Action (Rerun false)
    else if char 'a'
    then Action Download
    else (
      match keys with
      | [ Enter ] -> Action Inspect
      | _ -> Cobalt_tile.Content_key.map (Nav.interpret keys) ~f:(fun m -> Move m))
;;

let commands t =
  let command name c label =
    Cobalt_tile.Local_command.create name ~keys:[ Key.char c ] label
  in
  match t.text with
  | Some view ->
    (command "search" '/' "Search text"
     ::
     (if String.is_empty t.query
      then []
      else [ command "next-match" 'n' "Next search match" ]))
    @ Text.commands view
  | None ->
    Nav.commands
    @ [ Cobalt_tile.Local_command.create "inspect" ~keys:[ Enter ] "Inspect run or job"
      ; command "refresh" 'r' "Refresh"
      ; command "logs" 'l' "Full logs"
      ; command "failed-logs" 'L' "Failed logs"
      ; command "dispatch" 'd' "Dispatch workflow"
      ; command "cancel" 'c' "Cancel run"
      ; command "rerun-failed" 'f' "Rerun failed jobs"
      ; command "rerun-all" 'F' "Rerun all jobs"
      ; command "artifacts" 'a' "Download artifacts"
      ]
    @
    if Option.is_some t.run || loading_logs t
    then [ command "back" 'b' "Back or cancel log request" ]
    else []
;;

let activity t =
  match t.pending with
  | Some (_, Detect) -> Some "Detecting repository…"
  | Some (_, Runs) -> Some "Refreshing runs…"
  | Some (_, Jobs _) -> Some "Loading jobs…"
  | Some (_, Logs) -> Some "Loading logs… Escape cancels"
  | Some (_, Mutation _) -> Some "Submitting operation…"
  | None -> None
;;

let empty_state t =
  match activity t with
  | Some label -> label
  | None ->
    (match t.repo, t.run with
     | None, _ -> "Repository unavailable. Press r to retry."
     | Some _, None -> "No workflow runs found. Press d to dispatch or r to refresh."
     | Some _, Some _ -> "No jobs reported for this run yet.")
;;

let result status conclusion = if String.is_empty conclusion then status else conclusion

let badge status conclusion = Ui.badge (result status conclusion)

let prefix selected =
  Ui.spans [ (if selected then Style.Title else Style.Hint), (if selected then "› " else "  ") ]
;;

let run_rows t ~width =
  List.drop t.runs t.run_selection.top
  |> List.mapi ~f:(fun i (r : A.run) ->
    prefix (i + t.run_selection.top = t.run_selection.index)
    @ badge r.status r.conclusion
    @ Ui.spans [ Status, sprintf " #%d %s" r.id r.title ]
    @ (if String.is_empty r.branch then [] else Ui.spans [ Hint, " · " ^ r.branch ])
    |> Span.keep_left ~n:width ~marker_style:Hint)
;;

let overview_rows t =
  match selected_run t with
  | None -> [ Ui.spans [ Hint, empty_state t ] ]
  | Some r ->
    let completed =
      List.count t.jobs ~f:(fun (j : A.job) -> String.equal j.status "completed")
    in
    [ Ui.spans [ Title, sprintf "%s  #%d " r.workflow r.id ] @ badge r.status r.conclusion
    ; Ui.spans [ Status, r.title ]
    ; Ui.spans [ Hint, "branch "; Status, r.branch; Hint, "  commit "; Status, String.prefix r.sha 12 ]
    ; Ui.spans
       [ Hint,
          (if Option.is_some t.run
           then
             if List.is_empty t.jobs
             then "└─ " ^ empty_state t
             else sprintf "└─ Jobs  %d/%d complete" completed (List.length t.jobs)
           else "Enter to load job overview") ]
    ]
;;

let status_name_row ~width ~prefix badge name =
  let name = Ui.spans [ Status, " " ^ name ] in
  let full = prefix @ badge @ name in
  let spans =
    if Span.total_width full <= width then full else prefix @ Span.take badge ~n:1 @ name
  in
  Span.keep_left spans ~n:width ~marker_style:Hint
;;

let job_rows t ~width =
  let total = List.length t.jobs in
  List.drop t.jobs t.job_selection.top
  |> List.mapi ~f:(fun i (j : A.job) ->
    let index = i + t.job_selection.top in
    let branch =
      prefix (index = t.job_selection.index)
      @ Ui.spans [ Hint, (if index = total - 1 then "└─ " else "├─ ") ]
    in
    status_name_row ~width ~prefix:branch (badge j.status j.conclusion) j.name)
;;

let step_rows t ~width =
  match selected_job t with
  | None -> [ Ui.spans [ Hint, "Select a job to see its steps" ] ]
  | Some job ->
    let completed =
      List.count job.steps ~f:(fun (s : A.step) -> String.equal s.status "completed")
    in
    let heading =
      if width <= 0 then []
      else
        let view = Text.create ~cell_width:Cell_map.width job.name in
        Tile_text.text_view view ~width ~rows:(Text.row_count view ~width)
        |> List.map ~f:(List.map ~f:(fun (span : Span.t) ->
          if Style.equal span.style Status then { span with style = Title } else span))
    in
    (badge job.status job.conclusion
     @ Ui.spans [ Hint, sprintf "  %d/%d steps" completed (List.length job.steps) ])
    :: heading
    @ (if List.is_empty job.steps
        then [ Ui.spans [ Hint, "No steps reported yet" ] ]
        else
          List.map job.steps ~f:(fun (s : A.step) ->
            status_name_row ~width ~prefix:[] (badge s.status s.conclusion) s.name))
;;

let dashboard t ~width ~rows ~focused =
  let inspecting = Option.is_some t.run in
  let layout = Layout.compute ~width ~rows ~inspecting in
  let part rect ~title ~focused lines =
    Option.map rect ~f:(fun (r : Geometry.Rect.t) ->
      r, Ui.panel ~title ~focused ~width:r.width ~height:r.height lines)
  in
  let list_or_empty lines =
    if List.is_empty lines then [ Ui.spans [ Hint, empty_state t ] ] else lines
  in
  let parts =
    List.filter_opt
      [ part layout.runs ~title:(sprintf "Runs · %d" (List.length t.runs))
          ~focused:(focused && not inspecting)
          (list_or_empty (run_rows t ~width:(Layout.width layout.runs)))
      ; part layout.overview ~title:"Run overview" ~focused:false (overview_rows t)
      ; part layout.jobs ~title:(sprintf "Job overview · %d" (List.length t.jobs))
          ~focused:(focused && inspecting)
          (list_or_empty (job_rows t ~width:(Layout.width layout.jobs)))
      ; part layout.steps ~title:"Steps · selected job" ~focused:false
          (step_rows t ~width:(Layout.width layout.steps))
      ]
  in
  List.init (Int.max 0 rows) ~f:(fun y ->
    List.fold parts ~init:[ Span.blank Status (Int.max 0 width) ]
      ~f:(fun row ((r : Geometry.Rect.t), lines) ->
        if y < r.y || y >= r.y + r.height
        then row
        else
          match List.nth lines (y - r.y) with
          | Some line -> Span.overlay row ~x:r.x ~width:r.width line
          | None -> row))
;;

let render t _ ~hotkey_hints ~focused ~notice ~pending ~width ~rows:height
  : Tile_shell.Content.t
  =
  let t = fit t ~rows:height ~width in
  let body =
    match t.text with
    | Some view -> Tile_text.text_view view ~width ~rows:height
    | None -> dashboard t ~width ~rows:height ~focused
  in
  let title =
    "GitHub Actions"
    ^ Option.value_map t.repo ~default:"" ~f:(fun r -> ": " ^ r.name)
    ^ (let layout = Layout.compute ~width ~rows:height ~inspecting:(Option.is_some t.run) in
       if Option.is_some t.text || Option.is_none layout.overview
       then Option.value_map t.run ~default:"" ~f:(fun r -> sprintf " / %s #%d" r.workflow r.id)
       else "")
  in
  let default =
    let feedback = Option.map t.feedback ~f:(function Notice s | Read_error s -> s) in
    match activity t, feedback with
    | Some activity, Some feedback -> feedback ^ " | " ^ activity
    | Some label, None | None, Some label -> label
    | None, None ->
      (match t.text with
       | Some view ->
         Tile_text.text_footer ~hotkey_hints view ~width ~rows:height
         ^ if hotkey_hints then " | / search n next Esc back" else ""
       | None -> if hotkey_hints then hint else "r refresh")
  in
  { title; body; footer = Some (Tile_shell.Label.footer ~notice ~pending ~default) }
;;

let adapter : (t, action) View_registry.Adapter.t =
  { spec
  ; key
  ; fit = (fun t _ ~rows ~width -> fit t ~rows ~width)
  ; leave = (fun t -> close_jobs { t with text = None })
  ; text_view = (fun t -> t.text)
  ; interpret
  ; escape =
      (fun t ->
        match t.text with
        | Some view ->
          Some (Option.value_map (Text.escape view) ~default:Back ~f:(fun a -> Text a))
        | None -> if loading_logs t || Option.is_some t.run then Some Back else None)
  ; hint
  ; perform
  ; commands
  ; signal =
      (fun t -> function
        | Shown -> Some Refresh
        | Job (Finished report) -> Some (Finished report)
        | Request "poll" when Option.is_none t.pending && Option.is_none t.text ->
          Some Poll
        | _ -> None)
  ; text_area = (fun _ ~rows:_ ~width:_ -> None)
  ; label = (fun _ -> None)
  ; render
  }
;;

let entry ~cwd () =
  View_registry.Entry.install
    ~opens_in:Tab
    adapter
    { cwd
    ; repo = None
    ; runs = []
    ; run = None
    ; jobs = []
    ; run_selection = Nav.Selection.empty
    ; job_selection = Nav.Selection.empty
    ; text = None
    ; query = ""
    ; sequence = 0
    ; pending = None
    ; feedback = None
    }
;;
