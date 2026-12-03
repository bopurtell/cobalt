open! Core
open Cobalt_vcs
module Pr = Cobalt_vcs_github.Pr
module Key = Cobalt_input.Key
module Text = Cobalt_tile.Text_view
module Content_key = Cobalt_tile.Content_key
module O = View_registry.Outcome
module A = View_registry.Ask

let id = Cobalt_tile.View_id.of_string "github-pr"

let spec =
  { (Cobalt_tile.Spec.read_only_text id ~title:"GitHub PRs") with
    role = Major
  ; accepts_tab = true
  }
;;

type page =
  | List
  | Detail
  | Diff

type purpose =
  | Detect
  | Listing
  | Details of int
  | Patch of int * string
  | Verify of int * string * Diff.t
  | Checkout_guard of int
  | Mutation of bool

type t =
  { cwd : string
  ; repo : Pr.repo option
  ; root : string option
  ; filter : Pr.Filter.t
  ; prs : Pr.summary list
  ; list_query : string
  ; text_query : string
  ; branch : string option
  ; selected : int
  ; detail : Pr.detail option
  ; page : page
  ; text : Text.t
  ; patch : (Diff.t * Vcs_diff_text.t) option
  ; pending : (Job.Id.t * purpose) list
  ; busy : bool
  ; status : string
  }

let new_text text = Text.create ~cell_width:Cell_map.width text

let create ~cwd () =
  { cwd
  ; repo = None
  ; root = None
  ; filter = Open
  ; prs = []
  ; list_query = ""
  ; text_query = ""
  ; branch = None
  ; selected = 0
  ; detail = None
  ; page = List
  ; text = new_text ""
  ; patch = None
  ; pending = []
  ; busy = false
  ; status = "Not loaded"
  }
;;

let key = Type_equal.Id.create ~name:"github-pr" (fun _ -> Sexp.Atom "github-pr")
let sequence = ref 0

let issue t purpose ?lane steps =
  Int.incr sequence;
  let id = { Job.Id.generation = -1001; sequence = !sequence } in
  let job = Job.create ~id ?lane steps |> Or_error.ok_exn in
  let pending =
    List.filter t.pending ~f:(fun (_, p) ->
      match purpose, p with
      | Detect, (Detect | Listing | Details _ | Patch _ | Verify _)
      | Listing, (Listing | Details _ | Patch _ | Verify _)
      | Details _, (Details _ | Patch _ | Verify _)
      | Patch _, (Patch _ | Verify _) -> false
      | _ -> true)
  in
  { t with pending = (id, purpose) :: pending }, job
;;

let visible t = List.filter t.prs ~f:(Pr.matches t.list_query)

let show_list t =
  { t with
    page = List
  ; status =
      (match t.page with
       | List -> t.status
       | Detail | Diff -> Printf.sprintf "%d pull requests (limit 100)" (List.length t.prs))
  ; detail = None
  ; patch = None
  ; pending =
      List.filter t.pending ~f:(fun (_, p) ->
        match p with
        | Details _ | Patch _ | Verify _ -> false
        | _ -> true)
  }
;;

let refresh t =
  match t.repo with
  | None ->
    issue
      { t with status = "Discovering repository…" }
      Detect
      ~lane:"github-pr:detect"
      [ Pr.detect ~cwd:t.cwd
      ; Job.Step.Run (Cobalt_vcs_git.Cli.read ~cwd:t.cwd [ "rev-parse"; "--show-toplevel" ])
      ]
  | Some repo ->
    issue
      { (show_list t) with status = "Loading pull requests…" }
      Listing
      ~lane:"github-pr:list"
      [ Pr.listing repo t.filter
      ; Job.Step.Run
          (Cobalt_vcs_git.Cli.read ~cwd:t.cwd [ "symbolic-ref"; "--quiet"; "--short"; "HEAD" ])
      ]
;;

let state (p : Pr.summary) = if p.draft && String.equal p.state "OPEN" then "DRAFT" else p.state

let state_style p = Github_ui.status (state p)
let state_badge p = Github_ui.badge (state p)

let detail_lines (d : Pr.detail) =
  let section name lines =
    [ Style.Status, ""; Style.Title, name ]
    @ if List.is_empty lines then [ Style.Hint, "None" ] else lines
  in
  let plain lines = List.map lines ~f:(fun line -> Style.Status, line) in
  [ Style.Title, Printf.sprintf "#%d %s" d.summary.number d.summary.title
  ; state_style d.summary, "[" ^ state d.summary ^ "]"
  ; Style.Hint, "@" ^ d.summary.author ^ "  " ^ d.head ^ " → " ^ d.base
  ]
  @ section "Description" (plain (if String.is_empty d.body then [] else [ d.body ]))
  @ section
      (sprintf "Checks (%d)" (List.length d.checks))
      (List.map d.checks ~f:(fun c ->
         Github_ui.status c.status, sprintf "[%s] %s" c.status c.name))
  @ section (sprintf "Files (%d)" (List.length d.files)) (plain d.files)
  @ section (sprintf "Comments (%d)" (List.length d.comments)) (plain d.comments)
  @ section (sprintf "Reviews (%d)" (List.length d.reviews)) (plain d.reviews)
  @ section
      "Inline review comments"
      (plain d.inline_comments)
;;

let detail_text d =
  String.concat ~sep:"\n" (List.map (detail_lines d) ~f:snd)
;;

let selected t = List.nth (visible t) t.selected

let selected_number t =
  match t.page, t.detail with
  | (Detail | Diff), Some d -> Some d.summary.number
  | _ -> Option.map (selected t) ~f:(fun p -> p.number)
;;

let notice text = `Show text
let nonblank s = if String.is_empty (String.strip s) then Some "Enter non-empty text" else None

let prompt title accept =
  A.Prompt { title; initial = ""; validate = nonblank; accept; cancel = None }
;;

type action =
  | Refresh
  | Move of int
  | Filter
  | Search
  | Search_query of string
  | Search_next
  | Select
  | Back
  | Toggle
  | Leave
  | Create
  | Edit
  | Comment
  | Approve
  | Reject
  | Checkout
  | Merge
  | Confirm_merge of Pr.detail * string
  | Inline
  | Jump of
      { file : bool
      ; forward : bool
      }
  | Mutate of Pr.mutation
  | Text of Text.Action.t
  | Finished of Job.Report.t

let signal _ = function
  | View_registry.Signal.Shown -> Some Refresh
  | Job (Finished r) -> Some (Finished r)
  | _ -> None
;;

let is c k = Key.equal k (Key.char c)

let interpret t keys : action Cobalt_tile.Content_key.t =
  match keys with
  | [ g; r ] when is 'g' g && is 'r' r -> Action Refresh
  | [ k ] when is 'q' k -> Action Leave
  | [ k ] when is 'R' k -> Action Refresh
  | [ k ] when is 'F' k -> Action Filter
  | [ k ] when is '/' k -> Action Search
  | [ k ] when is 'n' k && not (Poly.equal t.page List) -> Action Search_next
  | [ k ] when is 'N' k -> Action Create
  | [ k ] when is 'E' k -> Action Edit
  | [ k ] when is 'C' k -> Action Comment
  | [ k ] when is 'A' k -> Action Approve
  | [ k ] when is 'X' k -> Action Reject
  | [ k ] when is 'O' k -> Action Checkout
  | [ k ] when is 'M' k -> Action Merge
  | [ k ] when is 'I' k && Poly.equal t.page Diff -> Action Inline
  | [ k ] when Poly.equal t.page Diff && (is ']' k || is '[' k) ->
    Action (Jump { file = false; forward = is ']' k })
  | [ k ] when Poly.equal t.page Diff && (is '}' k || is '{' k) ->
    Action (Jump { file = true; forward = is '}' k })
  | [ Key.Tab ] -> Action Toggle
  | [ Key.Enter ] when Poly.equal t.page List -> Action Select
  | [ k ] when Poly.equal t.page List && is 'j' k -> Action (Move 1)
  | [ k ] when Poly.equal t.page List && is 'k' k -> Action (Move (-1))
  | [ k ] when Poly.equal t.page List && is 'g' k -> Prefix
  | [ g; g' ] when Poly.equal t.page List && is 'g' g && is 'g' g' ->
    Action (Move (-t.selected))
  | [ k ] when Poly.equal t.page List && is 'G' k ->
    Action (Move (List.length (visible t) - t.selected - 1))
  | _ when not (Poly.equal t.page List) ->
    Content_key.map (Text.interpret t.text keys) ~f:(fun a -> Text a)
  | _ -> Unbound
;;

let escape t = if Poly.equal t.page List then None else Some Back

let dirty_worktree t context =
  match t.root with
  | None -> true
  | Some root -> not (List.is_empty (View_registry.Context.dirty_within context ~root))
;;

let wide ~rows ~width = rows >= 6 && width >= 88
let list_width width = Int.min 42 (width / 3)

let panel_content ~rows ~width =
  let policy : Tile_shell.Policy.t =
    { padding = 0; min_content_width = 4; min_content_height = 1; bare_labels = false }
  in
  (Tile_shell.layout policy { x = 0; y = 0; width; height = rows }).content
;;

let text_area t ~rows ~width =
  match t.page with
  | List -> None
  | Detail | Diff ->
    let x = if wide ~rows ~width then list_width width + 1 else 0 in
    let content = panel_content ~rows ~width:(width - x) in
    Some { content with x = content.x + x }
;;

let finish t controller ~context (r : Job.Report.t) =
  let outcome ?notice ?(jobs = []) ?(reconcile = []) t =
    t, O.create ?notice ~jobs ~reconcile controller
  in
  let fail t e =
    let status = Error.to_string_hum e in
    outcome ~notice:(`Post status) { t with status }
  in
  match List.Assoc.find t.pending r.id ~equal:Job.Id.equal with
  | None -> outcome t
  | Some purpose ->
    let t = { t with pending = List.Assoc.remove t.pending r.id ~equal:Job.Id.equal } in
    let use result f =
      match result with
      | Ok x -> f x
      | Error e -> fail t e
    in
    (match purpose with
     | Detect ->
       (match r.steps with
        | repo :: root :: _ ->
          use (Pr.detected ~cwd:t.cwd [ repo ]) (fun repo ->
            let root =
              match root.outcome with
              | Ran x when Exec.Result.succeeded x && not x.stdout_truncated ->
                let root = String.chop_suffix_if_exists x.stdout ~suffix:"\n" in
                if Filename.is_absolute root then Some root else None
              | _ -> None
            in
            let t, job = refresh { t with repo = Some repo; root } in
            outcome ~jobs:[ job ] t)
        | _ -> fail t (Error.of_string "Repository discovery failed"))
     | Listing ->
       let reports, branch =
         match r.steps with
         | first :: { outcome = Ran result; _ } :: _
           when Exec.Result.succeeded result && not result.stdout_truncated ->
           let branch = String.chop_suffix_if_exists result.stdout ~suffix:"\n" in
           [ first ], Option.some_if (not (String.is_empty branch)) branch
         | first :: _ -> [ first ], None
         | [] -> [], None
       in
       use (Pr.listed reports) (fun prs ->
         let previous = selected_number t in
         let selected =
           Option.value
             (List.findi
                (List.filter prs ~f:(Pr.matches t.list_query))
                ~f:(fun _ p -> Option.equal Int.equal previous (Some p.number))
              |> Option.map ~f:fst)
             ~default:0
         in
         outcome
           { t with
             prs
           ; branch
           ; selected
           ; status = Printf.sprintf "%d pull requests (limit 100)" (List.length prs)
           })
     | Details n ->
       use (Pr.detailed r.steps) (fun d ->
         if not (Int.equal n d.summary.number)
         then outcome t
         else
           outcome
             { t with
               detail = Some d
             ; page = Detail
             ; text = new_text (detail_text d)
             ; text_query = ""
             ; status = "Details"
             })
     | Patch (n, sha) ->
       use
         (Or_error.bind (Pr.diff_text r.steps) ~f:(fun (text, cut) ->
            Cobalt_vcs_git.Diff_output.parse Diff.Limits.default ~cut text))
         (fun diff ->
           match t.detail with
           | Some d when n = d.summary.number && String.equal sha d.sha ->
             let repo = Option.value_exn t.repo in
             let t, job =
               issue t (Verify (n, sha, diff)) ~lane:"github-pr:verify" [ Pr.details repo n ]
             in
             outcome ~jobs:[ job ] t
           | _ -> outcome t)
     | Verify (n, sha, diff) ->
       use (Pr.detailed r.steps) (fun d ->
         if n <> d.summary.number || not (String.equal sha d.sha)
         then fail t (Error.of_string "PR head changed while fetching diff; refresh details")
         else (
           let patch = Vcs_diff_text.of_diff diff in
           let d =
             match t.detail with
             | Some previous -> { d with inline_comments = previous.inline_comments }
             | None -> d
           in
           outcome
             { t with
               detail = Some d
             ; page = Diff
             ; patch = Some (diff, patch)
             ; text = new_text (Vcs_diff_text.text patch)
             ; text_query = ""
             ; status = "Changed files and diff"
             }))
     | Checkout_guard number ->
       let refused message = fail { t with busy = false } (Error.of_string message) in
       (match Pr.clean_for_checkout r.steps with
        | Error e -> fail { t with busy = false } e
        | Ok () when r.cancelled -> refused "Checkout cancelled"
        | Ok () when dirty_worktree t context ->
          refused "Checkout refused: no worktree or unsaved buffers"
        | Ok () ->
          (match t.repo with
           | None -> refused "No repository"
           | Some repo ->
             let t, job = issue t (Mutation true) (Pr.mutation repo (Checkout number)) in
             outcome ~jobs:[ job ] t))
     | Mutation checkout ->
       let reconcile = if checkout then Option.to_list t.root else [] in
       let status =
         if Job.Report.succeeded r
         then "GitHub operation completed"
         else (
           match Job.Report.first_failure r with
           | Some { step = Run spec; _ } when String.equal spec.prog "git" ->
             "Checkout refused: local changes or git status failed"
           | Some step ->
             (match Cobalt_vcs_github.Gh.output [ step ] with
              | Error e -> Error.to_string_hum e
              | Ok _ -> "GitHub operation failed")
           | None -> "GitHub operation cancelled")
       in
       let t, job = refresh { t with busy = false } in
       outcome ~jobs:[ job ] ~reconcile ~notice:(`Post status) t)
;;

let perform t controller ~context ~rows ~width action =
  let width, rows =
    match text_area t ~rows ~width with
    | None -> width, rows
    | Some rect -> rect.width, rect.height
  in
  let out ?notice ?ask ?(jobs = []) ?(return = false) ?effect t =
    t, O.create ?notice ?ask ~jobs ~return ?effect controller
  in
  let error s = out ~notice:(notice s) t in
  let submit (t', job) = out ~jobs:[ job ] t' in
  let with_number f =
    if List.exists t.pending ~f:(fun (_, p) ->
         match p with
         | Detect | Listing -> true
         | _ -> false)
    then error "Pull requests are loading"
    else (
      match selected_number t with
      | None -> error "Select a pull request first"
      | Some n -> f n)
  in
  let ask a = out ~ask:a t in
  match action with
  | Finished r -> finish t controller ~context r
  | Refresh -> if t.busy then error "A GitHub operation is running" else submit (refresh t)
  | Leave -> out ~return:true t
  | Back ->
    (match Text.escape t.text with
     | Some a ->
       let text, effect = Text.perform t.text ~width ~rows a in
       out ?effect { t with text }
     | None -> out (show_list t))
  | Move delta ->
    out
      { (show_list t) with
        selected = Int.max 0 (Int.min (List.length (visible t) - 1) (t.selected + delta))
      }
  | Search ->
    ask
      (A.Prompt
         { title =
             (if Poly.equal t.page List
              then "Filter PRs (title, number, author)"
              else "Search text")
         ; initial = (if Poly.equal t.page List then t.list_query else t.text_query)
         ; validate = (fun _ -> None)
         ; accept = (fun query -> Search_query query)
         ; cancel = None
         })
  | Search_query query when Poly.equal t.page List ->
    let previous = selected_number t in
    let t = show_list { t with list_query = query } in
    let selected =
      Option.value_map
        (List.findi (visible t) ~f:(fun _ p -> Option.equal Int.equal previous (Some p.number)))
        ~default:0
        ~f:fst
    in
    out { t with selected }
  | Search_query query when String.is_empty query -> out { t with text_query = "" }
  | Search_query query ->
    let query = String.lowercase query in
    (match String.substr_index (String.lowercase (Text.text t.text)) ~pattern:query with
     | None -> out ~notice:(notice "No text match") { t with text_query = query }
     | Some pos -> out { t with text_query = query; text = Text.jump t.text pos })
  | Search_next ->
    if String.is_empty t.text_query
    then error "Use / to search first"
    else (
      let text = String.lowercase (Text.text t.text) in
      let query = t.text_query in
      let next =
        String.substr_index
          text
          ~pos:(Int.min (String.length text) (Text.cursor t.text + 1))
          ~pattern:query
      in
      match Option.first_some next (String.substr_index text ~pattern:query) with
      | None -> error "No text match"
      | Some pos -> out { t with text = Text.jump t.text pos })
  | Filter ->
    if t.busy
    then error "A GitHub operation is running"
    else (
      let filter =
        match t.filter with
        | Open -> Pr.Filter.Closed
        | Closed -> All
        | All -> Open
      in
      submit (refresh { t with filter }))
  | Select ->
    with_number (fun n ->
      match t.repo with
      | None -> error "No repository"
      | Some repo ->
        submit
          (issue
             { t with status = "Loading details…" }
             (Details n)
             ~lane:"github-pr:detail"
             [ Pr.details repo n; Pr.inline_comments repo n ]))
  | Toggle ->
    (match t.page, t.detail, t.repo with
     | List, _, _ ->
       with_number (fun n ->
         match t.repo with
         | None -> error "No repository"
         | Some repo ->
            submit
              (issue
                 { t with status = "Loading details…" }
                (Details n)
                ~lane:"github-pr:detail"
                [ Pr.details repo n; Pr.inline_comments repo n ]))
     | Detail, Some d, Some repo ->
       submit
         (issue
            { t with status = "Loading diff…" }
            (Patch (d.summary.number, d.sha))
            ~lane:"github-pr:patch"
            [ Pr.diff repo d.summary.number ])
     | Diff, Some d, _ ->
       out
         { t with
           page = Detail
         ; text = new_text (detail_text d)
         ; text_query = ""
         ; patch = None
         ; status = "Details"
         }
     | _ -> error "No details loaded")
  | Text a ->
    let text, effect = Text.perform t.text ~width ~rows a in
    out ?effect { t with text }
  | Jump { file; forward } ->
    (match t.patch with
     | None -> error "No diff loaded"
     | Some (_, layout) ->
       let starts =
         if file then Vcs_diff_text.file_starts layout else Vcs_diff_text.hunk_starts layout
       in
       let cursor = Text.cursor t.text in
       let next =
         if forward
         then List.find starts ~f:(fun pos -> pos > cursor)
         else List.find (List.rev starts) ~f:(fun pos -> pos < cursor)
       in
       (match next with
        | None -> error "No further diff location"
        | Some pos -> out { t with text = Text.jump t.text pos }))
  | Create ->
    let value fields key =
      List.Assoc.find fields key ~equal:String.equal |> Option.value ~default:""
    in
    ask
      (A.Form
         { title = "Create pull request"
         ; fields =
             [ "Title", ""
             ; "Body", ""
             ; ( "Base"
               , Option.value (Option.bind t.repo ~f:(fun r -> r.default_branch)) ~default:"" )
             ; "Head", Option.value t.branch ~default:""
             ]
         ; accept =
             (fun fields ->
               Mutate
                 (Create
                    { title = value fields "Title"
                    ; body = value fields "Body"
                    ; base = value fields "Base"
                    ; head = value fields "Head"
                    }))
         })
  | Edit ->
    (match t.detail with
     | None -> error "Open PR details first"
     | Some d ->
       ask
         (A.Form
            { title = "Edit pull request"
            ; fields = [ "Title", d.summary.title; "Body", d.body ]
            ; accept =
                (fun fields ->
                  let value k =
                    List.Assoc.find fields k ~equal:String.equal |> Option.value ~default:""
                  in
                  Mutate
                    (Edit
                       { number = d.summary.number
                       ; title = value "Title"
                       ; body = value "Body"
                       }))
            }))
  | Comment ->
    with_number (fun n -> ask (prompt "PR comment" (fun body -> Mutate (Comment (n, body)))))
  | Approve ->
    with_number (fun n ->
      ask
        (A.Form
           { title = "Approve pull request"
           ; fields = [ "Message (optional)", "" ]
           ; accept =
               (fun fields ->
                 Mutate
                   (Review
                      ( n
                      , true
                      , Option.value
                          (List.Assoc.find fields "Message (optional)" ~equal:String.equal)
                          ~default:"" )))
           }))
  | Reject ->
    with_number (fun n ->
      ask (prompt "Request changes" (fun body -> Mutate (Review (n, false, body)))))
  | Merge ->
    (match t.detail with
     | None -> error "Inspect PR details before merging (Enter)"
     | Some d when String.is_empty d.sha -> error "No inspected head SHA; refresh PR details"
     | Some d ->
       ask
         (A.Form
            { title = "Merge pull request"
            ; fields = [ "Method (merge/squash/rebase)", "merge" ]
            ; accept =
                (fun fields ->
                  Confirm_merge
                    ( d
                    , Option.value
                        (List.Assoc.find
                           fields
                           "Method (merge/squash/rebase)"
                           ~equal:String.equal)
                        ~default:"" ))
            }))
  | Confirm_merge (d, method_text) ->
    let method_ =
      match String.lowercase (String.strip method_text) with
      | "merge" -> Some Pr.Merge_commit
      | "squash" -> Some Squash
      | "rebase" -> Some Rebase
      | _ -> None
    in
    (match method_ with
     | None -> error "Choose merge, squash or rebase"
     | Some method_ ->
       ask
         (A.Confirm
            { title = "Confirm PR merge"
            ; message =
                Printf.sprintf
                  "%s PR #%d at inspected head %s?"
                  method_text
                  d.summary.number
                  d.sha
            ; yes = Mutate (Merge { number = d.summary.number; sha = d.sha; method_ })
            ; no = None
            }))
  | Checkout ->
    if dirty_worktree t context
    then error "Checkout refused: no worktree or unsaved buffers"
    else
      with_number (fun n ->
        ask
          (A.Confirm
             { title = "Checkout pull request"
             ; message = Printf.sprintf "Checkout PR #%d in the local worktree?" n
             ; yes = Mutate (Checkout n)
             ; no = None
             }))
  | Inline ->
    let target =
      let open Option.Let_syntax in
      let%bind d = t.detail in
      let%bind diff, layout = t.patch in
      let%bind pos = Vcs_diff_text.position_at layout (Text.cursor t.text) in
      let%bind file = List.nth diff.files pos.file in
      let%bind h = pos.hunk in
      let%bind hunk = List.nth file.hunks h in
      let%bind l = pos.line in
      let%bind line = List.nth hunk.lines l in
      let left = Diff.Line.Kind.equal line.kind Removed in
      let%bind number = if left then line.old_line else line.new_line in
      if String.is_empty d.sha || number <= 0 || not (Diff.File.line_actions file)
      then None
      else Some (d, Diff.File.path file, number, left)
    in
    (match target with
     | None -> error "Select a line in a reviewable diff hunk"
     | Some (d, path, line, left) ->
       ask
         (prompt (Printf.sprintf "Review %s:%d" path line) (fun body ->
            Mutate (Inline { number = d.summary.number; sha = d.sha; path; line; left; body }))))
  | Mutate mutation ->
    if t.busy
    then error "A GitHub operation is running"
    else (
      match t.repo with
      | None -> error "No repository"
      | Some repo ->
        let invalid =
          match mutation with
          | Create { title; head; _ } ->
            List.exists [ title; head ] ~f:(fun s -> Option.is_some (nonblank s))
          | Edit { title; _ } -> Option.is_some (nonblank title)
          | _ -> false
        in
        if invalid
        then error "Title and head must be non-empty"
        else (
          match mutation with
          | Checkout _ when dirty_worktree t context ->
            error "Checkout refused: no worktree or unsaved buffers"
          | Checkout n ->
            submit
              (issue
                 { t with busy = true; status = "Checking local worktree…" }
                 (Checkout_guard n)
                 ~lane:"github-pr:checkout-guard"
                 [ Pr.checkout_status repo ])
          | _ ->
            submit
              (issue
                 { t with busy = true; status = "Applying GitHub operation…" }
                 (Mutation false)
                 (Pr.mutation repo mutation))))
;;

let fit t ~rows ~width =
  match text_area t ~rows ~width with
  | None -> t
  | Some rect -> { t with text = Text.fit t.text ~rows:rect.height ~width:rect.width }
;;

let hint = "R refresh F state / search Enter details Tab diff ? commands q leave"

let list_body t ~width ~rows =
  let header_rows = if rows > 1 then 1 else 0 in
  let available = Int.max 0 (rows - header_rows) in
  let top = Int.max 0 (t.selected - Int.max 0 (available - 1)) in
  let heading =
    if not (String.is_empty t.list_query)
    then sprintf "%d matches for %s" (List.length (visible t)) t.list_query
    else if Poly.equal t.page List
    then t.status
    else sprintf "%d pull requests" (List.length t.prs)
  in
  (if header_rows > 0 || List.is_empty (visible t)
   then [ Tile_text.row Style.Hint heading ~width ]
   else [])
  @ List.filter_mapi (visible t) ~f:(fun i p ->
    if i < top || i >= top + available
    then None
    else
      Some
        (Github_ui.row ~width
           (Github_ui.spans
              [ (if i = t.selected then Style.Title else Style.Hint),
                (if i = t.selected then "> " else "  ") ^ sprintf "#%d " p.number
              ]
            @ state_badge p
            @ Github_ui.spans
                [ (if i = t.selected then Style.Title else Style.Status), " " ^ p.title
                ; Style.Hint, " @" ^ p.author
                ])))
;;

let summary_body t ~width =
  match selected t with
  | None -> [ Tile_text.row Style.Hint "No pull request selected" ~width ]
  | Some p ->
    [ Tile_text.row Style.Title (sprintf "#%d %s" p.number p.title) ~width
    ; Github_ui.row ~width (state_badge p)
    ; Tile_text.row Style.Hint ("@" ^ p.author) ~width
    ; Tile_text.row Style.Status "" ~width
    ; Tile_text.row Style.Hint "Enter or Tab to load details" ~width
    ]
;;

let detail_styles d =
  let _, styles =
    List.fold (detail_lines d) ~init:(0, Int.Map.empty) ~f:(fun acc (style, text) ->
      List.fold (String.split text ~on:'\n') ~init:acc ~f:(fun (offset, styles) line ->
        offset + String.length line + 1, Map.set styles ~key:offset ~data:style))
  in
  styles
;;

let text_body t ~width ~rows =
  let text = Text.fit t.text ~width ~rows in
  let body = Tile_text.text_view text ~width ~rows in
  let style_at =
    match t.page, t.detail, t.patch with
    | Detail, Some d, _ ->
      let styles = detail_styles d in
      fun offset -> Option.value (Map.find styles offset) ~default:Style.Status
    | Diff, _, Some (_, layout) ->
      fun offset ->
        Option.value_map (Vcs_diff_text.kind_at_start layout offset)
          ~default:Style.Status ~f:Vcs_diff_text.Kind.style
    | _ -> fun _ -> Style.Status
  in
  let styles =
    Text.map_visible_rows text ~width ~rows ~f:(fun row -> style_at row.line_start)
  in
  List.map2_exn styles body ~f:(fun style spans ->
    List.map spans ~f:(fun (span : Span.t) ->
      if Style.equal span.style Status then { span with style } else span))
;;

let render t ~hotkey_hints:_ ~focused ~notice ~pending ~width ~rows =
  let title =
    "GitHub PRs"
    ^ Option.value_map t.repo ~default:"" ~f:(fun r -> ": " ^ r.name)
    ^ " [" ^ Pr.Filter.name t.filter ^ "]"
  in
  let list_panel width =
    let content = panel_content ~rows ~width in
    Github_ui.panel ~title:"Pull requests" ~focused:(focused && Poly.equal t.page List)
      ~width ~height:rows (list_body t ~width:content.width ~rows:content.height)
  in
  let overview_panel width =
    let content = panel_content ~rows ~width in
    let title, body =
      match t.page with
      | List -> "Overview", summary_body t ~width:content.width
      | Detail -> "Overview", text_body t ~width:content.width ~rows:content.height
      | Diff ->
        sprintf "#%d · Diff (I inline comment)" (Option.value (selected_number t) ~default:0),
        text_body t ~width:content.width ~rows:content.height
    in
    Github_ui.panel ~title ~focused:(focused && not (Poly.equal t.page List))
      ~width ~height:rows body
  in
  let body =
    if wide ~rows ~width
    then (
      let left_width = list_width width in
      let right_width = width - left_width - 1 in
      Github_ui.beside ~left_width ~right_width ~height:rows
        (list_panel left_width) (overview_panel right_width))
    else if Poly.equal t.page List then list_panel width else overview_panel width
  in
  let default =
    match t.page with
    | List -> hint
    | Detail | Diff -> t.status ^ " | " ^ hint
  in
  { Tile_shell.Content.title
  ; body
  ; footer = Some (Tile_shell.Label.footer ~notice ~pending ~default)
  }
;;

let commands t =
  let command name keys description =
    Cobalt_tile.Local_command.create name ~keys description
  in
  let c name k description = command name [ Key.char k ] description in
  [ c "refresh" 'R' "Refresh pull requests"
  ; c "filter" 'F' "Cycle open, closed, all"
  ; c "search" '/' "Search PRs or text"
  ; c "create" 'N' "Create pull request"
  ; c "edit" 'E' "Edit pull request"
  ; c "comment" 'C' "Comment"
  ; c "approve" 'A' "Approve"
  ; c "request-changes" 'X' "Request changes"
  ; c "checkout" 'O' "Checkout"
  ; c "merge" 'M' "Merge"
  ; c "leave" 'q' "Leave"
  ]
  @ [ command "toggle-diff" [ Key.Tab ] "Switch between list, details and diff" ]
  @
  match t.page with
  | List ->
    [ command "select" [ Key.Enter ] "Inspect selected pull request"
    ; c "next" 'j' "Next pull request"
    ; c "previous" 'k' "Previous pull request"
    ]
  | Detail -> c "search-next" 'n' "Next text match" :: Text.commands t.text
  | Diff ->
    [ c "search-next" 'n' "Next text match"
    ; c "inline-comment" 'I' "Comment on diff line"
    ; c "next-file" '}' "Jump to next changed file"
    ; c "previous-file" '{' "Jump to previous changed file"
    ; c "next-hunk" ']' "Jump to next hunk"
    ; c "previous-hunk" '[' "Jump to previous hunk"
    ]
    @ Text.commands t.text
;;

let adapter =
  { View_registry.Adapter.spec
  ; key
  ; fit = (fun t _ ~rows ~width -> fit t ~rows ~width)
  ; leave =
      (fun t ->
        let text, _ = Text.perform t.text ~rows:1 ~width:1 Exit_visual in
        { t with text })
  ; text_view = (fun t -> if Poly.equal t.page List then None else Some t.text)
  ; interpret
  ; escape
  ; hint
  ; perform
  ; commands
  ; signal
  ; text_area
  ; label = (fun _ -> None)
  ; render = (fun t _ -> render t)
  }
;;

let entry ~cwd () = View_registry.Entry.install ~opens_in:Tab adapter (create ~cwd ())
