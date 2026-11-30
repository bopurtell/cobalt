open! Core
open Cobalt_vcs

type repo =
  { name : string
  ; url : string
  ; cwd : string
  ; default_branch : string
  }

type run =
  { id : int
  ; workflow : string
  ; title : string
  ; status : string
  ; conclusion : string
  ; branch : string
  ; sha : string
  }

type step =
  { name : string
  ; status : string
  ; conclusion : string
  }

type job =
  { id : int
  ; name : string
  ; status : string
  ; conclusion : string
  ; steps : step list
  }

type job_snapshot =
  { jobs : job list
  ; run_status : string option
  ; run_conclusion : string option
  }

type mutation =
  | Dispatch of
      { workflow : string
      ; ref_ : string
      ; inputs : (string * string) list
      }
  | Cancel of int
  | Rerun of int * bool
  | Download of int * string

let detect ~cwd =
  Gh.step ~cwd [ "repo"; "view"; "--json"; "nameWithOwner,url,defaultBranchRef" ]
;;

let member = Yojson.Safe.Util.member

let string j key =
  match member key j with
  | `String s -> s
  | `Null -> ""
  | _ -> failwith ("Invalid " ^ key)
;;

let int j key = Yojson.Safe.Util.to_int (member key j)

let list j key =
  match member key j with
  | `Null -> []
  | value -> Yojson.Safe.Util.to_list value
;;

let json reports f =
  Or_error.bind (Gh.output reports) ~f:(fun text ->
    Or_error.try_with (fun () -> f (Yojson.Safe.from_string text)))
;;

let detected ~cwd reports =
  json reports (fun j ->
    let name = string j "nameWithOwner"
    and url = string j "url" in
    if String.is_empty name then failwith "No GitHub repository";
    let default_branch =
      match member "defaultBranchRef" j with
      | `Null -> ""
      | branch -> string branch "name"
    in
    { name; url; cwd; default_branch })
;;

let command ?kind ?stdin ?stdout_limit repo args =
  let target =
    match String.chop_prefix repo.url ~prefix:"https://" with
    | Some path -> path
    | None -> repo.name
  in
  let before, after = List.split_while args ~f:(fun arg -> not (String.equal arg "--")) in
  Gh.step ?kind ?stdin ?stdout_limit ~cwd:repo.cwd (before @ [ "-R"; target ] @ after)
;;

let listing repo =
  command
    repo
    [ "run"
    ; "list"
    ; "--limit"
    ; "50"
    ; "--json"
    ; "databaseId,workflowName,displayTitle,status,conclusion,headBranch,headSha"
    ]
;;

let listed reports =
  json reports (fun j ->
    List.map (Yojson.Safe.Util.to_list j) ~f:(fun j ->
      { id = int j "databaseId"
      ; workflow = string j "workflowName"
      ; title = string j "displayTitle"
      ; status = string j "status"
      ; conclusion = string j "conclusion"
      ; branch = string j "headBranch"
      ; sha = string j "headSha"
      }))
;;

let jobs repo id =
  command repo [ "run"; "view"; Int.to_string id; "--json"; "jobs,status,conclusion" ]
;;

let jobs_listed reports =
  json reports (fun j ->
    let optional_string key =
      match member key j with
      | `Null -> None
      | `String value -> Some value
      | _ -> failwith ("Invalid " ^ key)
    in
    { run_status = optional_string "status"
    ; run_conclusion = optional_string "conclusion"
    ; jobs =
        List.map (list j "jobs") ~f:(fun j ->
          { id = int j "databaseId"
          ; name = string j "name"
          ; status = string j "status"
          ; conclusion = string j "conclusion"
          ; steps =
              List.map (list j "steps") ~f:(fun j ->
                { name = string j "name"
                ; status = string j "status"
                ; conclusion = string j "conclusion"
                })
          })
    })
;;

let logs repo id ~job ~failed =
  command
    ~stdout_limit:(16 * 1024 * 1024)
    repo
    ([ "run"; "view"; Int.to_string id; (if failed then "--log-failed" else "--log") ]
     @ Option.value_map job ~default:[] ~f:(fun id -> [ "--job"; Int.to_string id ]))
;;

let log_text reports =
  match reports with
  | [ { Job.Step_report.outcome = Ran r; _ } ] when Exec.Result.cut_at_limit r ->
    Ok (r.stdout ^ "\n[Log truncated at output limit]\n")
  | _ -> Gh.output reports
;;

let mutation repo = function
  | Dispatch { workflow; ref_; inputs } ->
    let data = `Assoc (List.map inputs ~f:(fun (key, value) -> key, `String value)) in
    command
      ~kind:Network
      ~stdin:(Data (Yojson.Safe.to_string data))
      repo
      [ "workflow"; "run"; "--ref=" ^ ref_; "--json"; "--"; workflow ]
  | Cancel id -> command ~kind:Network repo [ "run"; "cancel"; Int.to_string id ]
  | Rerun (id, failed) ->
    command
      ~kind:Network
      repo
      ([ "run"; "rerun"; Int.to_string id ] @ if failed then [ "--failed" ] else [])
  | Download (id, dir) ->
    command ~kind:Network repo [ "run"; "download"; Int.to_string id; "--dir=" ^ dir ]
;;
