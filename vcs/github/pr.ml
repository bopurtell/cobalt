open! Core
open Cobalt_vcs

module Filter = struct
  type t =
    | Open
    | Closed
    | All

  let name = function
    | Open -> "open"
    | Closed -> "closed"
    | All -> "all"
  ;;
end

type repo =
  { name : string
  ; url : string
  ; cwd : string
  ; default_branch : string option
  }

type summary =
  { number : int
  ; title : string
  ; state : string
  ; author : string
  ; draft : bool
  }

type check =
  { name : string
  ; status : string
  }

type detail =
  { summary : summary
  ; body : string
  ; base : string
  ; head : string
  ; sha : string
  ; comments : string list
  ; checks : check list
  ; files : string list
  ; reviews : string list
  ; inline_comments : string list
  }

let json reports f =
  Or_error.bind (Gh.output reports) ~f:(fun text ->
    Or_error.try_with (fun () -> f (Yojson.Safe.from_string text)))
;;

let member = Yojson.Safe.Util.member

let string j key =
  match member key j with
  | `String s -> s
  | _ -> ""
;;

let list j key =
  match member key j with
  | `List l -> l
  | _ -> []
;;

let author j =
  match member "author" j with
  | `Assoc _ as a -> string a "login"
  | _ -> "unknown"
;;

let detect ~cwd =
  Gh.step ~cwd [ "repo"; "view"; "--json"; "nameWithOwner,url,defaultBranchRef" ]
;;

let detected ~cwd reports =
  json reports (fun j ->
    let name = string j "nameWithOwner"
    and url = string j "url" in
    if String.is_empty name then failwith "No GitHub repository";
    let default_branch =
      match member "defaultBranchRef" j with
      | `Assoc _ as branch ->
        Option.some_if (not (String.is_empty (string branch "name"))) (string branch "name")
      | _ -> None
    in
    { name; url; cwd; default_branch })
;;

let hostname repo =
  match String.split repo.url ~on:'/' with
  | ("https:" | "http:") :: "" :: host :: _ when not (String.is_empty host) -> host
  | _ -> "github.com"
;;

let step ?kind ?stdin repo args =
  let host = hostname repo in
  let name = if String.equal host "github.com" then repo.name else host ^ "/" ^ repo.name in
  Gh.step ?kind ?stdin ~cwd:repo.cwd (args @ [ "-R"; name ])
;;

let summary_fields = "number,title,state,author,isDraft"

let summary j =
  { number = Yojson.Safe.Util.to_int (member "number" j)
  ; title = string j "title"
  ; state = string j "state"
  ; author = author j
  ; draft = Poly.equal (member "isDraft" j) (`Bool true)
  }
;;

let listing repo filter =
  step
    repo
    [ "pr"; "list"; "--state"; Filter.name filter; "--limit"; "100"; "--json"; summary_fields ]
;;

let listed reports = json reports (fun j -> List.map (Yojson.Safe.Util.to_list j) ~f:summary)

let details repo n =
  step
    repo
    [ "pr"
    ; "view"
    ; Int.to_string n
    ; "--json"
    ; summary_fields
      ^ ",body,baseRefName,headRefName,headRefOid,comments,statusCheckRollup,files,reviews"
    ]
;;

let inline_comments repo n =
  Gh.step
    ~cwd:repo.cwd
    [ "api"
    ; "--paginate"
    ; "--slurp"
    ; "repos/" ^ repo.name ^ "/pulls/" ^ Int.to_string n ^ "/comments"
    ; "--hostname"
    ; hostname repo
    ]
;;

let detailed reports =
  let primary, inline =
    match reports with
    | first :: more -> [ first ], more
    | [] -> [], []
  in
  let inline_comments =
    match inline with
    | [] -> []
    | _ ->
      (match
         json inline (fun j ->
           let comments =
             Yojson.Safe.Util.to_list j
             |> List.concat_map ~f:(function
               | `List items -> items
               | item -> [ item ])
           in
           List.map comments ~f:(fun c ->
             let author =
               match member "user" c with
               | `Assoc _ as u -> string u "login"
               | _ -> "unknown"
             in
             let line =
               match member "line" c with
               | `Int n -> Int.to_string n
               | _ -> "outdated"
             in
             Printf.sprintf
               "%s:%s %s @%s: %s"
               (string c "path")
               line
               (string c "side")
               author
               (string c "body")))
       with
       | Ok comments -> comments
       | Error _ -> [ "Inline review comments unavailable" ])
  in
  json primary (fun j ->
    let messages key =
      List.map (list j key) ~f:(fun c ->
        author c ^ " " ^ string c "state" ^ ": " ^ string c "body")
    in
    { summary = summary j
    ; body = string j "body"
    ; base = string j "baseRefName"
    ; head = string j "headRefName"
    ; sha = string j "headRefOid"
    ; comments = messages "comments"
    ; reviews = messages "reviews"
    ; inline_comments
    ; checks =
         List.map (list j "statusCheckRollup") ~f:(fun c ->
           let first fields =
             List.find_map fields ~f:(fun field ->
               let value = string c field in
               Option.some_if (not (String.is_empty value)) value)
           in
           { name = Option.value (first [ "name"; "context" ]) ~default:"Unnamed check"
           ; status =
               Option.value (first [ "conclusion"; "state"; "status" ]) ~default:"UNKNOWN"
           })
    ; files = List.map (list j "files") ~f:(fun f -> string f "path")
    })
;;

let diff repo n = step repo [ "pr"; "diff"; Int.to_string n; "--color"; "never" ]

let diff_text reports =
  match reports with
  | [ { Job.Step_report.outcome = Ran r; _ } ] when Exec.Result.cut_at_limit r ->
    Ok (r.stdout, true)
  | _ -> Or_error.map (Gh.output reports) ~f:(fun s -> s, false)
;;

let checkout_status repo =
  Job.Step.Run
    (Cobalt_vcs_git.Cli.read
       ~cwd:repo.cwd
       [ "status"; "--porcelain=v1"; "-z"; "--untracked-files=all" ])
;;

let clean_for_checkout = function
  | [ { Job.Step_report.outcome = Ran r; _ } ]
    when Exec.Result.succeeded r && not r.stdout_truncated ->
    if String.is_empty r.stdout
    then Ok ()
    else Or_error.error_string "Checkout refused: the worktree has local changes"
  | _ -> Or_error.error_string "Checkout refused: git status failed"
;;

type merge_method =
  | Merge_commit
  | Squash
  | Rebase

type mutation =
  | Create of
      { title : string
      ; body : string
      ; base : string
      ; head : string
      }
  | Edit of
      { number : int
      ; title : string
      ; body : string
      }
  | Comment of int * string
  | Review of int * bool * string
  | Checkout of int
  | Merge of
      { number : int
      ; sha : string
      ; method_ : merge_method
      }
  | Inline of
      { number : int
      ; sha : string
      ; path : string
      ; line : int
      ; left : bool
      ; body : string
      }

let mutation repo action =
  let run = step ~kind:Exec.Kind.Network repo in
  let pr verb n args = run ([ "pr"; verb; Int.to_string n ] @ args) in
  match action with
  | Create { title; body; base; head } ->
    [ run
        ([ "pr"; "create"; "--title=" ^ title; "--body=" ^ body; "--head=" ^ head ]
         @ if String.is_empty base then [] else [ "--base=" ^ base ])
    ]
  | Edit { number; title; body } ->
    [ pr "edit" number [ "--title=" ^ title; "--body=" ^ body ] ]
  | Comment (n, body) -> [ pr "comment" n [ "--body=" ^ body ] ]
  | Review (n, approve, body) ->
    [ pr
        "review"
        n
        ([ (if approve then "--approve" else "--request-changes") ]
         @ if String.is_empty body then [] else [ "--body=" ^ body ])
    ]
  | Checkout n ->
    [ Job.Step.Run (Exec.Spec.create ~kind:Mutate ~cwd:repo.cwd "git" [ "diff"; "--quiet" ])
    ; Job.Step.Run
        (Exec.Spec.create ~kind:Mutate ~cwd:repo.cwd "git" [ "diff"; "--cached"; "--quiet" ])
    ; pr "checkout" n []
    ]
  | Merge { number; sha; method_ } ->
    let flag =
      match method_ with
      | Merge_commit -> "--merge"
      | Squash -> "--squash"
      | Rebase -> "--rebase"
    in
    [ pr "merge" number [ flag; "--match-head-commit=" ^ sha ] ]
  | Inline { number; sha; path; line; left; body } ->
    let data =
      `Assoc
        [ "commit_id", `String sha
        ; "path", `String path
        ; "line", `Int line
        ; "side", `String (if left then "LEFT" else "RIGHT")
        ; "body", `String body
        ]
    in
    [ Gh.step
        ~kind:Network
        ~stdin:(Data (Yojson.Safe.to_string data))
        ~cwd:repo.cwd
        [ "api"
        ; "--method"
        ; "POST"
        ; "repos/" ^ repo.name ^ "/pulls/" ^ Int.to_string number ^ "/comments"
        ; "--input"
        ; "-"
        ; "--hostname"
        ; hostname repo
        ]
    ]
;;

let matches query (p : summary) =
  let query = String.lowercase (String.strip query) in
  let number = Int.to_string p.number in
  List.exists
    [ p.title; p.author; number; "#" ^ number ]
    ~f:(fun s -> String.is_substring (String.lowercase s) ~substring:query)
;;
