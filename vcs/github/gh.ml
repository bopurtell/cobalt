open! Core
open Cobalt_vcs

let step ?(kind = Exec.Kind.Read) ?stdin ?stdout_limit ~cwd args =
  (* Override inherited debug and terminal-formatting flags. gh treats an empty
     GH_FORCE_TTY as absent, and CLICOLOR_FORCE=0 as not forcing color. *)
  let env =
    [ "GH_PROMPT_DISABLED", "1"
    ; "GH_PAGER", "cat"
    ; "GH_EDITOR", "true"
    ; "GH_DEBUG", ""
    ; "DEBUG", ""
    ; "GH_NO_UPDATE_NOTIFIER", "1"
    ; "GH_NO_EXTENSION_UPDATE_NOTIFIER", "1"
    ; "NO_COLOR", "1"
    ; "CLICOLOR", "0"
    ; "CLICOLOR_FORCE", "0"
    ; "GH_FORCE_TTY", ""
    ]
  in
  Job.Step.Run (Exec.Spec.create ~kind ?stdin ?stdout_limit ~cwd ~env "gh" args)
;;

(* Only fixed diagnostics leave this function: gh's stderr can include private
   repository names, URLs with credentials, echoed user input or HTTP traces. *)
let failure_reason code stderr =
  let stderr = String.lowercase stderr in
  let mentions phrases =
    List.exists phrases ~f:(fun substring -> String.is_substring stderr ~substring)
  in
  let http code =
    mentions [ sprintf "http %d" code; sprintf "status code: %d" code ]
  in
  let server_error =
    List.exists [ "http 5"; "status code: 5" ] ~f:(fun pattern ->
      Option.exists (String.substr_index stderr ~pattern) ~f:(fun index ->
        let next = index + String.length pattern in
        next + 1 < String.length stderr
        && Char.is_digit stderr.[next] && Char.is_digit stderr.[next + 1]))
  in
  if code = 4
     || mentions
          [ "not logged in"; "not authenticated"; "gh auth login"; "authentication required"
          ; "set the gh_token environment variable"
          ]
  then "authentication required; sign in with gh auth login"
  else if mentions [ "rate limit"; "rate-limit"; "too many requests" ] || http 429
  then "GitHub rate limit reached; retry later"
  else if mentions
            [ "branch protection"; "protected branch"; "repository rule"
            ; "required status check"; "required review"; "required approving review"
            ; "gh006"; "gh013"
            ]
  then "branch protection or repository rules prevent this operation"
  else if mentions [ "workflow_dispatch" ]
  then "workflow cannot be manually dispatched; check its workflow_dispatch trigger and inputs"
  else if mentions
            [ "logs are not available"; "logs not available"; "log is not available"
            ; "log not available"; "logs are not yet available"; "logs are not yet ready"
            ; "log is not yet available"; "log is not yet ready"
            ; "logs not yet available"; "log not yet available"
            ; "logs will be available"; "log will be available"
            ]
  then "run logs are not yet available; refresh after the run completes"
  else if http 401 || mentions [ "bad credentials"; "invalid token" ]
  then "authentication failed (HTTP 401); check gh authentication"
  else if http 403 || mentions
            [ "permission denied"; "resource not accessible"; "insufficient permission"
            ; "must have write access"; "not authorized"; "forbidden"
            ]
  then "permission denied; check repository access and token permissions"
  else if http 404 || mentions [ "could not resolve to a repository"; "repository not found" ]
  then "GitHub resource not found or inaccessible (HTTP 404)"
  else if http 422 || mentions [ "validation failed"; "unprocessable entity" ]
  then "GitHub rejected the request (HTTP 422); check the selected resource and inputs"
  else if server_error
  then "GitHub server error (HTTP 5xx); retry later"
  else "command failed; check repository access and the requested operation"
;;

let start_failure message =
  let message = String.lowercase message in
  if List.exists [ "no such file"; "not found"; "enoent" ]
       ~f:(fun substring -> String.is_substring message ~substring)
  then "could not start gh; install GitHub CLI or check PATH and the working directory"
  else "could not start gh; check GitHub CLI installation and the working directory"
;;

let output = function
  | [ { Job.Step_report.outcome = Ran result; _ } ] ->
    if result.cancelled || result.timed_out
    then Or_error.errorf "GitHub CLI: %s" (Exec.Result.status_hum result)
    else if result.stdout_truncated
    then Or_error.error_string "GitHub CLI output exceeded its capture limit"
    else if Exec.Result.succeeded result
    then Ok result.stdout
    else (
      match result.status with
      | Exited code ->
        Or_error.errorf "GitHub CLI (exit %d): %s" code (failure_reason code result.stderr)
      | Not_started message -> Or_error.errorf "GitHub CLI: %s" (start_failure message)
      | Signaled _ -> Or_error.error_string "GitHub CLI command was terminated")
  | [ { outcome = Skipped; _ } ] -> Or_error.error_string "GitHub CLI command was skipped"
  | _ -> Or_error.error_string "Expected one GitHub CLI command result"
;;
