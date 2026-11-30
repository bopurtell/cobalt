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

val detect : cwd:string -> Job.Step.t
val detected : cwd:string -> Job.Step_report.t list -> repo Or_error.t
val listing : repo -> Job.Step.t
val listed : Job.Step_report.t list -> run list Or_error.t
val jobs : repo -> int -> Job.Step.t
val jobs_listed : Job.Step_report.t list -> job_snapshot Or_error.t
val logs : repo -> int -> job:int option -> failed:bool -> Job.Step.t
val log_text : Job.Step_report.t list -> string Or_error.t
val mutation : repo -> mutation -> Job.Step.t
