(** Pure, non-interactive GitHub CLI command specifications and output handling. *)
val step
  :  ?kind:Cobalt_vcs.Exec.Kind.t
  -> ?stdin:Cobalt_vcs.Exec.Stdin.t
  -> ?stdout_limit:int
  -> cwd:string
  -> string list
  -> Cobalt_vcs.Job.Step.t

(** A single complete command result. Recognized failure categories become fixed
    diagnostics; messages never include raw stdout, stderr or launch errors, which
    may contain credentials. *)
val output : Cobalt_vcs.Job.Step_report.t list -> string Core.Or_error.t
