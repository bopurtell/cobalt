open! Core
open Cobalt_vcs
module Pr = Cobalt_vcs_github.Pr
module View = Cobalt_screen.Github_pr_view

let repo : Pr.repo =
  { name = "o/r"
  ; url = "https://github.com/o/r"
  ; cwd = "/work"
  ; default_branch = Some "oxcaml"
  }
;;

let report step stdout =
  { Job.Step_report.step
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
;;

let%test_unit "PR summary and repository-scoped state filter" =
  let step = Pr.listing repo Closed in
  let reports =
    [ report
        step
        {|[{"number":42,"title":"Fix it","state":"CLOSED","author":{"login":"octo"},"isDraft":false}]|}
    ]
  in
  let summaries = Pr.listed reports |> Or_error.ok_exn in
  assert (List.length summaries = 1);
  let p = List.hd_exn summaries in
  assert (p.number = 42 && String.equal p.author "octo");
  List.iter [ "fix"; "#42"; "42"; "OCTO"; "" ] ~f:(fun query -> assert (Pr.matches query p));
  assert (not (Pr.matches "another" p));
  match step with
  | Run spec ->
    assert (
      List.equal
        String.equal
        spec.args
        [ "pr"
        ; "list"
        ; "--state"
        ; "closed"
        ; "--limit"
        ; "100"
        ; "--json"
        ; "number,title,state,author,isDraft"
        ; "-R"
        ; "o/r"
        ])
  | _ -> assert false
;;

let%test_unit "Inline review uses JSON stdin and explicit side and commit" =
  let steps =
    Pr.mutation
      repo
      (Inline
         { number = 42
         ; sha = "deadbeef"
         ; path = "a b.txt"
         ; line = 3
         ; left = true
         ; body = "-literal\nreview"
         })
  in
  match steps with
  | [ Run spec ] ->
    assert (Exec.Kind.equal spec.kind Network);
    (match spec.stdin with
     | Data text ->
       assert (String.is_substring text ~substring:{|"side":"LEFT"|});
       assert (String.is_substring text ~substring:{|"commit_id":"deadbeef"|});
       assert (String.is_substring text ~substring:{|"line":3|})
     | Null -> assert false)
  | _ -> assert false
;;

let%test_unit "Registered PR workspace opens in a tab" =
  let registry = Cobalt_screen.View_registry.create [ View.entry ~cwd:"/work" () ] in
  assert (
    Cobalt_screen.View_registry.Placement.equal
      (Cobalt_screen.View_registry.opens_in registry View.id)
      Tab)
;;

let%test_unit "Checkout status refuses tracked and untracked changes" =
  let step = Pr.checkout_status repo in
  assert (Result.is_ok (Pr.clean_for_checkout [ report step "" ]));
  assert (Result.is_error (Pr.clean_for_checkout [ report step " M file\000" ]));
  assert (Result.is_error (Pr.clean_for_checkout [ report step "?? new\000" ]))
;;

module Registry = Cobalt_screen.View_registry

let loaded_registry () =
  let controller = Cobalt_screen.Ui_state.controller (Helpers.ui "") in
  let context = Registry.Context.empty in
  let registry = Registry.create [ View.entry ~cwd:"/work" () ] in
  let signal registry signal =
    let registry, outcome =
      Registry.signal registry View.id signal ~controller ~context ~rows:20 ~width:100
    in
    registry, Option.value_exn outcome
  in
  let finish registry (job : Job.t) results =
    let steps = List.map2_exn job.steps results ~f:report in
    let r : Job.Report.t =
      { id = job.id; lane = job.lane; kind = Job.kind job; steps; cancelled = false }
    in
    signal registry (Job (Finished r))
  in
  let registry, shown = signal registry Shown in
  let registry, discover =
    finish
      registry
      (List.hd_exn shown.jobs)
      [ {|{"nameWithOwner":"o/r","url":"https://github.com/o/r","defaultBranchRef":{"name":"oxcaml"}}|}
      ; "/work\n"
      ]
  in
  let registry, _ =
    finish
      registry
      (List.hd_exn discover.jobs)
       [ {|[{"number":42,"title":"Fix it","state":"OPEN","author":{"login":"octo"},"isDraft":false},{"number":43,"title":"Another change","state":"OPEN","author":{"login":"alice"},"isDraft":false},{"number":44,"title":"In progress","state":"OPEN","isDraft":true},{"number":45,"title":"Finished","state":"MERGED"},{"number":46,"title":"Abandoned","state":"CLOSED"}]|}
      ; "feature\n"
      ]
  in
  let command registry name =
    Registry.run registry View.id name ~controller ~context ~rows:20 ~width:100
    |> Or_error.ok_exn
  in
  registry, controller, context, command, finish
;;

let%test_unit "PR mutations require confirmations and checkout observes dirty buffers" =
  let registry, controller, context, command, finish = loaded_registry () in
  let registry, merge = command registry "merge" in
  assert (List.is_empty merge.jobs);
  assert (Option.is_none merge.ask && Option.is_some merge.notice);
  let registry, select = command registry "select" in
  let registry, _ =
    finish
      registry
      (List.hd_exn select.jobs)
      [ {|{"number":42,"title":"Fix it","state":"OPEN","headRefOid":"abcdef"}|}; "[]" ]
  in
  let registry, merge = command registry "merge" in
  (match merge.ask with
   | Some (Form _) -> ()
   | _ -> assert false);
  let registry, confirm =
    Registry.answer
      registry
      View.id
      (Fields [ "Method (merge/squash/rebase)", "squash" ])
      ~controller
      ~context
      ~rows:20
      ~width:100
  in
  let confirm = Option.value_exn confirm in
  assert (List.is_empty confirm.jobs);
  (match confirm.ask with
   | Some (Confirm _) -> ()
   | _ -> assert false);
  let registry, no =
    Registry.answer registry View.id No ~controller ~context ~rows:20 ~width:100
  in
  assert (Option.is_none no);
  let registry, checkout = command registry "checkout" in
  assert (List.is_empty checkout.jobs);
  let dirty =
    Registry.Context.create (fun () ->
      [ { path = "/work/a.txt"; label = "a.txt"; dirty = true; missing = false } ])
  in
  let _, answer =
    Registry.answer registry View.id Yes ~controller ~context:dirty ~rows:20 ~width:100
  in
  let answer = Option.value_exn answer in
  assert (List.is_empty answer.jobs);
  assert (Option.is_some answer.notice)
;;

let%test_unit "Diff cursor maps removed line to LEFT using verified PR head" =
  let registry, controller, context, command, finish = loaded_registry () in
  let details =
    {|{"number":42,"title":"Fix it","state":"OPEN","headRefOid":"abcdef","author":{"login":"octo"}}|}
  in
  let registry, select = command registry "select" in
  let registry, _ = finish registry (List.hd_exn select.jobs) [ details; "[]" ] in
  let registry, diff = command registry "toggle-diff" in
  let registry, verify =
    finish
      registry
      (List.hd_exn diff.jobs)
      [ "diff --git a/file b/file\n\
         --- a/file\n\
         +++ b/file\n\
         @@ -10,2 +10,2 @@\n\
         -old\n\
         +new\n\
        \ context\n"
      ]
  in
  let registry, _ = finish registry (List.hd_exn verify.jobs) [ details ] in
  let registry, search = command registry "search" in
  assert (Option.is_some search.ask);
  let registry, _ =
    Registry.answer registry View.id (Text "OLD") ~controller ~context ~rows:20 ~width:100
  in
  let registry, _ = command registry "search-next" in
  let registry, ask = command registry "inline-comment" in
  (match ask.ask with
   | Some (Prompt _) -> ()
   | _ -> assert false);
  let _, answer =
    Registry.answer
      registry
      View.id
      (Text "Please adjust")
      ~controller
      ~context
      ~rows:20
      ~width:100
  in
  let job = List.hd_exn (Option.value_exn answer).jobs in
  match job.steps with
  | [ Run { stdin = Data text; _ } ] ->
    assert (String.is_substring text ~substring:{|"line":10|});
    assert (String.is_substring text ~substring:{|"side":"LEFT"|});
    assert (String.is_substring text ~substring:{|"commit_id":"abcdef"|});
    assert (String.is_substring text ~substring:{|"path":"file"|})
  | _ -> assert false
;;

let%test_unit "Search list by author selects matching PR, and state filter remains independent"
  =
  let registry, controller, context, command, _ = loaded_registry () in
  let registry, search = command registry "search" in
  assert (Option.is_some search.ask);
  let registry, _ =
    Registry.answer registry View.id (Text "ALICE") ~controller ~context ~rows:20 ~width:100
  in
  let registry, select = command registry "select" in
  (match (List.hd_exn select.jobs).steps with
   | Run spec :: _ -> assert (List.mem spec.args "43" ~equal:String.equal)
   | _ -> assert false);
  let _ =
    List.fold [ "closed"; "all"; "open" ] ~init:registry ~f:(fun registry state ->
      let registry, filter = command registry "filter" in
      (match (List.hd_exn filter.jobs).steps with
       | Run spec :: _ -> assert (List.mem spec.args state ~equal:String.equal)
       | _ -> assert false);
      registry)
  in
  ()
;;

let%test_unit "Create form uses repository default and current local branch" =
  let registry, _, _, command, _ = loaded_registry () in
  let _, create = command registry "create" in
  match create.ask with
  | Some (Form { fields; _ }) ->
    assert (
      Option.equal
        String.equal
        (List.Assoc.find fields "Base" ~equal:String.equal)
        (Some "oxcaml"));
    assert (
      Option.equal
        String.equal
        (List.Assoc.find fields "Head" ~equal:String.equal)
        (Some "feature"))
  | _ -> assert false
;;

let%test_unit "Confirmed rebase merge is pinned to inspected head" =
  let registry, controller, context, command, finish = loaded_registry () in
  let registry, selected = command registry "select" in
  let registry, _ =
    finish
      registry
      (List.hd_exn selected.jobs)
      [ {|{"number":42,"title":"Fix it","state":"OPEN","headRefOid":"abcdef"}|}; "[]" ]
  in
  let registry, _ = command registry "merge" in
  let registry, confirm =
    Registry.answer
      registry
      View.id
      (Fields [ "Method (merge/squash/rebase)", "rebase" ])
      ~controller
      ~context
      ~rows:20
      ~width:100
  in
  assert (List.is_empty (Option.value_exn confirm).jobs);
  let _, answer =
    Registry.answer registry View.id Yes ~controller ~context ~rows:20 ~width:100
  in
  match (List.hd_exn (Option.value_exn answer).jobs).steps with
  | [ Run spec ] ->
    assert (List.mem spec.args "--rebase" ~equal:String.equal);
    assert (List.mem spec.args "--match-head-commit=abcdef" ~equal:String.equal)
  | _ -> assert false
;;

let%test_unit "Existing inline review comments appear in inspected details" =
  let registry, _, _, command, finish = loaded_registry () in
  let registry, select = command registry "select" in
  let registry, _ =
    finish
      registry
      (List.hd_exn select.jobs)
      [ {|{"number":42,"title":"Fix it","state":"OPEN","headRefOid":"abcdef"}|}
      ; {|[[{"path":"file","line":10,"side":"LEFT","user":{"login":"alice"},"body":"Please explain"}]]|}
      ]
  in
  let text =
    Registry.text_view registry View.id |> Option.value_exn |> Cobalt_tile.Text_view.text
  in
  assert (String.is_substring text ~substring:"file:10 LEFT @alice: Please explain")
;;

let%test_unit "PR panels show state and check colors, and fit the text viewport" =
  let registry, controller, _, command, finish = loaded_registry () in
  let module Screen = Cobalt_screen in
  let render registry ~rows ~width =
    let content =
      Registry.render
        registry View.id controller
        ~hotkey_hints:true ~focused:true ~notice:None ~pending:None ~rows ~width
      |> Option.value_exn
    in
    assert (List.length content.body = rows);
    List.iter content.body ~f:(fun row -> assert (Screen.Span.total_width row = width));
    content.body
  in
  let has body substring style =
    List.exists body ~f:(List.exists ~f:(fun (s : Screen.Span.t) ->
      Screen.Style.equal s.style style && String.is_substring s.text ~substring))
  in
  let list = render registry ~rows:20 ~width:100 in
  assert (has list "Pull requests" Border_focused);
  assert (has list "Overview" Title);
  assert (has list "OPEN" Diff_added);
  assert (has list "DRAFT" Warning);
  assert (has list "MERGED" Diff_hunk);
  assert (has list "CLOSED" Error);
  let registry, selected = command registry "select" in
  let registry, _ =
    finish registry (List.hd_exn selected.jobs)
      [ {|{"number":42,"title":"Fix it","state":"OPEN","headRefOid":"abcdef","statusCheckRollup":[{"name":"build","status":"COMPLETED","conclusion":"SUCCESS"},{"name":"lint","status":"COMPLETED","conclusion":"FAILURE"},{"context":"deploy","state":"PENDING"},{"name":"optional","status":"COMPLETED","conclusion":"SKIPPED"}]}|}
      ; "[]"
      ]
  in
  let overview = render registry ~rows:24 ~width:100 in
  assert (has overview "Overview" Border_focused);
  assert (has overview "Pull requests" Title);
  assert (has overview "SUCCESS" Diff_added);
  assert (has overview "FAILURE" Error);
  assert (has overview "PENDING" Warning);
  assert (has overview "SKIPPED" Stale);
  let narrow = render registry ~rows:24 ~width:35 in
  assert (has narrow "SUCCESS" Diff_added);
  List.iter [ 100, 2; 2, 1; 0, 0 ] ~f:(fun (width, rows) ->
    ignore (render registry ~rows ~width : Screen.Span.t list list));
  let wide_area = Registry.text_area registry View.id ~rows:24 ~width:100 |> Option.value_exn in
  let narrow_area = Registry.text_area registry View.id ~rows:24 ~width:35 |> Option.value_exn in
  assert (wide_area.x > narrow_area.x && narrow_area.x = 1);
  assert (narrow_area.width = 33 && narrow_area.height = 22)
;;

let%test_unit "All merge methods use a pinned head argument" =
  List.iter
    [ Pr.Merge_commit, "--merge"; Squash, "--squash"; Rebase, "--rebase" ]
    ~f:(fun (method_, flag) ->
      match Pr.mutation repo (Merge { number = 42; sha = "abcdef"; method_ }) with
      | [ Run spec ] ->
        assert (List.mem spec.args flag ~equal:String.equal);
        assert (List.mem spec.args "--match-head-commit=abcdef" ~equal:String.equal)
      | _ -> assert false)
;;
