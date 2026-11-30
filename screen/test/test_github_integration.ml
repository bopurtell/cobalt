open! Core
open Cobalt_screen
open Cobalt_vcs

let width = 120
let height = 36
let run t keys = Helpers.run ~width ~height t (Helpers.keys keys)

let create ?layout () =
  let controller = Ui_state.controller (Helpers.ui ~path:"a.txt" "source text") in
  Ui_state.create ?layout
    ~views:[ Vcs_view.entry ~cwd:"/" ()
           ; Github_pr_view.entry ~cwd:"/" ()
           ; Github_actions_view.entry ~cwd:"/" ()
           ]
    controller
;;

let%test_unit "Git, pull requests and Actions are separate registered views and job owners" =
  let t = run (create ()) " gg" in
  let t, git_jobs = Ui_state.take_vcs_jobs t in
  let t = run t " gp" in
  let t, pr_jobs = Ui_state.take_vcs_jobs t in
  let t = run t " gr" in
  let t, actions_jobs = Ui_state.take_vcs_jobs t in
  assert (not (List.is_empty git_jobs));
  assert (not (List.is_empty pr_jobs));
  assert (not (List.is_empty actions_jobs));
  let jobs = git_jobs @ pr_jobs @ actions_jobs in
  assert (not (List.contains_dup (List.map jobs ~f:(fun job -> job.Job.id))
                 ~compare:Job.Id.compare));
  let lanes = List.filter_map jobs ~f:(fun job -> job.Job.lane) in
  assert (not (List.contains_dup lanes ~compare:String.compare));
  assert (Ui_state.github_actions_visible t ~width ~height);
  (* The first Actions request is still in flight, so polling must not replace it. *)
  let t = Helpers.run ~width ~height t [ Ui_state.Input.Github_actions_poll ] in
  let t, overlapping = Ui_state.take_vcs_jobs t in
  assert (List.is_empty overlapping);
  let t = run t " gp" in
  assert (not (Ui_state.github_actions_visible t ~width ~height));
  let t, _ = Ui_state.take_vcs_jobs t in
  let t = Helpers.run ~width ~height t [ Ui_state.Input.Github_actions_poll ] in
  let _, jobs = Ui_state.take_vcs_jobs t in
  assert (List.is_empty jobs)
;;

let%test_unit "GitHub views can be named in a hosted layout" =
  let layout =
    Sexp.of_string "((views ((Github_pr Tab) (Github_actions Split))))"
    |> Hosted_layout.t_of_sexp
  in
  assert (List.equal
            (fun (a, pa) (b, pb) ->
              Cobalt_tile.View_id.equal a b && Hosted_layout.Placement.equal pa pb)
            (Hosted_layout.placements layout)
            [ Github_pr_view.id, Tab; Github_actions_view.id, Split ]);
  let t = create ~layout () in
  assert (Ui_state.github_actions_visible t ~width ~height);
  assert (not (Ui_state.github_actions_visible t ~width:0 ~height:0))
;;

let finish t (job : Job.t) stdout =
  let steps = List.map job.steps ~f:(fun step ->
    { Job.Step_report.step
    ; outcome = Ran
        { status = Exited 0; stdout; stdout_truncated = false
        ; stderr = ""; stderr_truncated = false
        ; elapsed = Time_ns.Span.zero; timed_out = false; cancelled = false
        }
    })
  in
  let report : Job.Report.t =
    { id = job.id; lane = job.lane; kind = Job.kind job; steps; cancelled = false }
  in
  Helpers.run ~width ~height t [ Ui_state.Input.Vcs (Finished report) ]
;;

let%test_unit "a visible Actions run list polls without changing focus" =
  let t, jobs = run (create ()) " gr" |> Ui_state.take_vcs_jobs in
  let t = finish t (List.hd_exn jobs)
      {|{"nameWithOwner":"owner/repo","url":"https://github.com/owner/repo"}|}
  in
  let t, jobs = Ui_state.take_vcs_jobs t in
  let runs =
    {|[{"databaseId":123,"workflowName":"CI","displayTitle":"Test","status":"in_progress","conclusion":"","headBranch":"main","headSha":"123abc"}]|}
  in
  let t = finish t (List.hd_exn jobs) runs in
  let t, _ = Ui_state.take_vcs_jobs t in
  let focused = Ui_state.focused_view t ~width ~height in
  let t = Helpers.run ~width ~height t [ Ui_state.Input.Github_actions_poll ] in
  let t, jobs = Ui_state.take_vcs_jobs t in
  assert (List.length jobs = 1);
  assert (Cobalt_tile.View_id.equal focused (Ui_state.focused_view t ~width ~height));
  let t = finish t (List.hd_exn jobs) runs in
  let t = run t " gp" in
  let t, _ = Ui_state.take_vcs_jobs t in
  (* No Actions request is pending now, but the inactive tab still must not poll. *)
  let t = Helpers.run ~width ~height t [ Ui_state.Input.Github_actions_poll ] in
  let t, jobs = Ui_state.take_vcs_jobs t in
  assert (List.is_empty jobs);
  let t = run t " gr" in
  assert (Ui_state.github_actions_visible t ~width ~height);
  let t, _ = Ui_state.take_vcs_jobs t in
  let t = Helpers.run ~width ~height t [ Ui_state.Input.Github_actions_poll ] in
  let _, jobs = Ui_state.take_vcs_jobs t in
  assert (List.length jobs = 1)
;;

let%test_unit "GitHub CLI specs are noninteractive and failures omit raw output" =
  let step = Cobalt_vcs_github.Gh.step ~cwd:"/" [ "pr"; "list" ] in
  let spec = match step with Run spec -> spec | Read_file _ -> assert false in
  assert (String.equal spec.prog "gh");
  assert (not spec.stream);
  List.iter
    [ "GH_PROMPT_DISABLED", "1"; "GH_PAGER", "cat"
    ; "GH_DEBUG", ""; "DEBUG", ""; "GH_FORCE_TTY", ""
    ; "NO_COLOR", "1"; "CLICOLOR", "0"; "CLICOLOR_FORCE", "0"
    ]
    ~f:(fun (name, value) ->
      assert (Option.equal String.equal
                (List.Assoc.find spec.env name ~equal:String.equal) (Some value)));
  let result : Exec.Result.t =
    { status = Exited 0; stdout = "[]"; stdout_truncated = false
    ; stderr = ""; stderr_truncated = false
    ; cancelled = false; timed_out = false; elapsed = Time_ns.Span.zero
    }
  in
  let output result =
    Cobalt_vcs_github.Gh.output [ { step; outcome = Ran result } ]
  in
  assert (String.equal (output result |> Or_error.ok_exn) "[]");
  assert (Or_error.is_error (output { result with stdout_truncated = true }));
  let check status stderr expected =
    let secret = "ghp_PRIVATE_TEST_TOKEN" in
    match output { result with status; stdout = secret; stderr = stderr ^ " " ^ secret } with
    | Ok _ -> assert false
    | Error error ->
      let message = Error.to_string_hum error in
      assert (String.is_substring message ~substring:expected);
      assert (not (String.is_substring message ~substring:secret))
  in
  List.iter
    [ "unrecognized failure", "command failed"
    ; "To get started with GitHub CLI, please run: gh auth login", "authentication required"
    ; "HTTP 401: Bad credentials", "authentication failed"
    ; "HTTP 403: Resource not accessible by integration", "permission denied"
    ; "HTTP 404: Not Found", "resource not found"
    ; "HTTP 422: Unprocessable Entity", "rejected the request"
    ; "HTTP 429: Too Many Requests", "rate limit"
    ; "HTTP 503: Service Unavailable", "server error"
    ; "HTTP 403: API rate limit exceeded", "rate limit"
    ; "GraphQL: Protected branch rules prevent merging", "branch protection"
    ; "HTTP 422: Workflow does not have 'workflow_dispatch' trigger", "manually dispatched"
    ; "run 123 is still in progress; logs will be available when it is complete", "logs are not yet available"
    ; "GraphQL: Must have write access to repository", "permission denied"
    ]
    ~f:(fun (stderr, expected) -> check (Exited 1) stderr expected);
  check (Exited 4) "" "authentication required";
  check (Not_started "gh: No such file or directory: ghp_PRIVATE_TEST_TOKEN") "" "install GitHub CLI";
  check (Signaled "ghp_PRIVATE_TEST_TOKEN") "" "terminated"
;;
