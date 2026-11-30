open! Core
open Cobalt_vcs
module A = Cobalt_vcs_github.Actions
module View = Cobalt_screen.Github_actions_view
module Registry = Cobalt_screen.View_registry

let repo : A.repo =
  { name = "owner/repo"
  ; url = "https://github.com/owner/repo"
  ; cwd = "/tmp"
  ; default_branch = "trunk"
  }
;;

let command = function
  | Job.Step.Run spec -> spec
  | _ -> failwith "Expected command"
;;

let report step stdout =
  [ { Job.Step_report.step
    ; outcome =
        Ran
          { status = Exited 0
          ; stdout
          ; stdout_truncated = false
          ; stderr = ""
          ; stderr_truncated = false
          ; timed_out = false
          ; cancelled = false
          ; elapsed = Time_ns.Span.zero
          }
    }
  ]
;;

let%test_unit "Actions parses runs and jobs, including unfinished ones" =
  let runs =
    A.listed
      (report
         (A.listing repo)
         {|[{"databaseId":123,"workflowName":"CI","displayTitle":"Test","status":"in_progress","conclusion":"","headBranch":"main","headSha":"123abc"}]|})
    |> Or_error.ok_exn
  in
  let run = List.hd_exn runs in
  assert (
    run.id = 123 && String.equal run.status "in_progress" && String.equal run.sha "123abc");
  let jobs =
    A.jobs_listed
      (report
         (A.jobs repo 123)
         {|{"jobs":[{"databaseId":45,"name":"build","status":"completed","conclusion":"failure","steps":[{"name":"compile","status":"completed","conclusion":"failure"}]}]}|})
    |> Or_error.ok_exn
  in
  let job = List.hd_exn jobs.jobs in
  assert (job.id = 45 && String.equal (List.hd_exn job.steps).conclusion "failure");
  assert (Or_error.is_error (A.listed (report (A.listing repo) "invalid")))
;;

let%test_unit "Actions requests pin the repository and dispatch JSON via stdin" =
  let spec =
    command
      (A.mutation
         repo
         (Dispatch
            { workflow = "ci.yml"
            ; ref_ = "main"
            ; inputs = [ "cold", "true"; "release_tag", "v1" ]
            }))
  in
  assert (Exec.Kind.equal spec.kind Network);
  assert (
    List.equal
      String.equal
      spec.args
      [ "workflow"
      ; "run"
      ; "--ref=main"
      ; "--json"
      ; "-R"
      ; "github.com/owner/repo"
      ; "--"
      ; "ci.yml"
      ]);
  assert (Exec.Stdin.equal spec.stdin (Data {|{"cold":"true","release_tag":"v1"}|}));
  let spec = command (A.logs repo 123 ~job:(Some 45) ~failed:true) in
  assert (List.mem spec.args "--log-failed" ~equal:String.equal);
  assert (List.mem spec.args "45" ~equal:String.equal);
  let spec = command (A.mutation repo (Rerun (123, true))) in
  assert (List.mem spec.args "--failed" ~equal:String.equal)
;;

let%test_unit "Actions registered as a tab" =
  let registry = Registry.create [ View.entry ~cwd:"/tmp" () ] in
  assert (Registry.installed registry View.id);
  assert (Registry.Placement.equal (Registry.opens_in registry View.id) Tab)
;;

module Workspace = struct
  let controller = Cobalt_screen.Ui_state.controller (Helpers.ui ~path:"a.txt" "text")
  let context = Registry.Context.empty

  let signal registry signal =
    let registry, outcome =
      Registry.signal registry View.id signal ~controller ~context ~rows:20 ~width:100
    in
    registry, Option.value_exn outcome
  ;;

  let finish_steps registry (job : Job.t) steps =
    signal
      registry
      (Job
         (Finished
            { id = job.id
            ; lane = job.lane
            ; kind = Job.kind job
            ; steps
            ; cancelled = false
            }))
  ;;

  let finish registry (job : Job.t) stdout =
    finish_steps registry job (report (List.hd_exn job.steps) stdout)
  ;;

  let run registry name =
    Registry.run registry View.id name ~controller ~context ~rows:20 ~width:100
    |> Or_error.ok_exn
  ;;

  let answer registry response =
    Registry.answer registry View.id response ~controller ~context ~rows:20 ~width:100
  ;;

  let escape registry =
    let module Tile = Cobalt_tile in
    let primary = Tile.View_id.of_string "editor" in
    let host =
      Tile.Host.create
        ~leader:(Cobalt_input.Key.char ' ')
        ~primary
        (Tile.Spec.primary primary ~title:"Editor" :: Registry.specs registry)
      |> fun host -> Tile.Host.focus host View.id
    in
    match
      Registry.key
        registry
        View.id
        host
        Escape
        ~lookup:(fun _ -> Cobalt_input.Bindings.Unbound)
        ~controller
        ~context
        ~rows:20
        ~width:100
    with
    | Some (registry, _, Performed outcome) -> registry, outcome
    | _ -> failwith "Escape should perform the view's back action"
  ;;

  let open_runs runs =
    let registry, detect = signal (Registry.create [ View.entry ~cwd:"/tmp" () ]) Shown in
    let registry, listing =
      finish
        registry
        (List.hd_exn detect.jobs)
        {|{"nameWithOwner":"owner/repo","url":"https://github.com/owner/repo","defaultBranchRef":{"name":"trunk"}}|}
    in
    fst (finish registry (List.hd_exn listing.jobs) runs)
  ;;

  let content registry =
    Registry.render
      registry
      View.id
      controller
      ~hotkey_hints:true
      ~focused:true
      ~notice:None
      ~pending:None
      ~rows:20
      ~width:100
    |> Option.value_exn
  ;;

  let body registry =
    List.map (content registry).body ~f:(fun row ->
      String.concat (List.map row ~f:(fun span -> span.Cobalt_screen.Span.text)))
  ;;
end

let%test_unit "Actions confirms mutations and ignores stale read reports" =
  let open Workspace in
  let registry =
    open_runs
      {|[{"databaseId":123,"workflowName":"CI","displayTitle":"Test","status":"completed","conclusion":"failure","headBranch":"main","headSha":"123abc"}]|}
  in
  let registry, question = run registry "rerun-failed" in
  assert (List.is_empty question.jobs);
  assert (
    match question.ask with
    | Some (Confirm _) -> true
    | _ -> false);
  let registry, declined = answer registry No in
  assert (Option.is_none declined);
  let registry, read = run registry "refresh" in
  let registry, _ = run registry "rerun-all" in
  let registry, accepted = answer registry Yes in
  let mutation = List.hd_exn (Option.value_exn accepted).jobs in
  assert (Exec.Kind.equal (Job.kind mutation) Network);
  let registry, stale = finish registry (List.hd_exn read.jobs) "[]" in
  assert (List.is_empty stale.jobs);
  let registry, refreshed = finish registry mutation "" in
  assert (List.length refreshed.jobs = 1);
  let registry, _ = finish registry (List.hd_exn refreshed.jobs) "[]" in
  assert (
    String.is_substring
      (Option.value_exn (content registry).footer).text
      ~substring:"Requested rerun")
;;

let%test_unit "Actions polls even when no runs are active and shows empty states" =
  let open Workspace in
  let registry = open_runs "[]" in
  assert (
    List.exists
      (body registry)
      ~f:(String.is_substring ~substring:"No workflow runs found"));
  let registry, dispatch = run registry "dispatch" in
  (match dispatch.ask with
   | Some (Form { fields; _ }) ->
     assert (
       Option.equal
         String.equal
         (List.Assoc.find fields "ref" ~equal:String.equal)
         (Some "trunk"))
   | _ -> assert false);
  let registry = Registry.withdraw registry View.id in
  let registry, poll = signal registry (Request "poll") in
  let registry, _ =
    finish
      registry
      (List.hd_exn poll.jobs)
      {|[{"databaseId":123,"workflowName":"CI","displayTitle":"Test","status":"completed","conclusion":"success","headBranch":"feature","headSha":"123abc"}]|}
  in
  let registry, poll = signal registry (Request "poll") in
  assert (List.length poll.jobs = 1);
  let registry, _ =
    finish
      registry
      (List.hd_exn poll.jobs)
      {|[{"databaseId":123,"workflowName":"CI","displayTitle":"Test","status":"completed","conclusion":"success","headBranch":"feature","headSha":"123abc"}]|}
  in
  let _, dispatch = run registry "dispatch" in
  match dispatch.ask with
  | Some (Form { fields; _ }) ->
    assert (
      Option.equal
        String.equal
        (List.Assoc.find fields "workflow" ~equal:String.equal)
        (Some "CI"));
    assert (
      Option.equal
        String.equal
        (List.Assoc.find fields "ref" ~equal:String.equal)
        (Some "feature"))
  | _ -> assert false
;;

let%test_unit "Actions preserves run identity through reorder, job refresh, and back" =
  let open Workspace in
  let registry =
    open_runs
      {|[{"databaseId":11,"workflowName":"First","status":"completed"},{"databaseId":22,"workflowName":"Second","status":"queued"}]|}
  in
  let registry, _ = run registry "next" in
  let registry, loading = run registry "inspect" in
  assert (List.exists (body registry) ~f:(String.is_substring ~substring:"Loading jobs"));
  let registry, _ =
    finish
      registry
      (List.hd_exn loading.jobs)
      {|{"jobs":[{"databaseId":222,"name":"job of second","status":"queued"}]}|}
  in
  let registry, refresh = signal registry (Request "poll") in
  let registry, jobs =
    finish
      registry
      (List.hd_exn refresh.jobs)
      {|[{"databaseId":22,"workflowName":"Second","status":"completed","conclusion":"success"},{"databaseId":11,"workflowName":"First","status":"completed"}]|}
  in
  assert (String.is_substring (content registry).title ~substring:"completed success");
  let registry, _ =
    finish
      registry
      (List.hd_exn jobs.jobs)
      {|{"status":"completed","conclusion":"failure","jobs":[{"databaseId":222,"name":"job of second","status":"completed"}]}|}
  in
  assert (String.is_substring (content registry).title ~substring:"completed failure");
  let registry, _ = run registry "back" in
  let registry, cancel = run registry "cancel" in
  (match cancel.ask with
   | Some (Confirm { message; _ }) -> assert (String.is_substring message ~substring:"22")
   | _ -> assert false);
  let registry = Registry.withdraw registry View.id in
  let registry, _ = run registry "next" in
  let registry, _ = run registry "inspect" in
  assert (
    not (List.exists (body registry) ~f:(String.is_substring ~substring:"job of second")))
;;

let%test_unit "Actions cancels pending logs without leaving the run list" =
  let open Workspace in
  let registry =
    open_runs {|[{"databaseId":123,"workflowName":"CI","status":"completed"}]|}
  in
  let registry, log = run registry "logs" in
  let registry, replacement = escape registry in
  let old_job = List.hd_exn log.jobs
  and new_job = List.hd_exn replacement.jobs in
  assert (Option.equal String.equal old_job.lane new_job.lane);
  let registry, _ = finish registry old_job "stale log" in
  assert (Option.is_none (Registry.text_view registry View.id));
  let registry, _ =
    finish
      registry
      new_job
      {|[{"databaseId":123,"workflowName":"CI","status":"completed"}]|}
  in
  let registry, log = run registry "logs" in
  let registry, _ = finish registry (List.hd_exn log.jobs) "" in
  let text = Option.value_exn (Registry.text_view registry View.id) in
  assert (String.equal (Cobalt_tile.Text_view.text text) "No log output available");
  let _, poll =
    Registry.signal
      registry
      View.id
      (Request "poll")
      ~controller
      ~context
      ~rows:20
      ~width:100
  in
  assert (Option.is_none poll)
;;

let%test_unit "Actions reports mutation failures and remains available to refresh" =
  let open Workspace in
  let registry =
    open_runs {|[{"databaseId":123,"workflowName":"CI","status":"completed"}]|}
  in
  let registry, _ = run registry "cancel" in
  let registry, accepted = answer registry Yes in
  let job = List.hd_exn (Option.value_exn accepted).jobs in
  let steps =
    List.map
      (report (List.hd_exn job.steps) "")
      ~f:(fun step ->
        match step.Job.Step_report.outcome with
        | Ran result -> { step with outcome = Ran { result with status = Exited 1 } }
        | _ -> assert false)
  in
  let registry, outcome = finish_steps registry job steps in
  assert (List.is_empty outcome.jobs);
  assert (
    String.is_substring
      (Option.value_exn (content registry).footer).text
      ~substring:"Operation failed");
  let _, next = signal registry (Request "poll") in
  assert (List.length next.jobs = 1)
;;
