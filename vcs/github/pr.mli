open! Core
open Cobalt_vcs

module Filter : sig
  type t =
    | Open
    | Closed
    | All

  val name : t -> string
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

val detect : cwd:string -> Job.Step.t
val detected : cwd:string -> Job.Step_report.t list -> repo Or_error.t
val listing : repo -> Filter.t -> Job.Step.t
val listed : Job.Step_report.t list -> summary list Or_error.t
val details : repo -> int -> Job.Step.t
val inline_comments : repo -> int -> Job.Step.t
val matches : string -> summary -> bool
val detailed : Job.Step_report.t list -> detail Or_error.t
val diff : repo -> int -> Job.Step.t
val diff_text : Job.Step_report.t list -> (string * bool) Or_error.t
val checkout_status : repo -> Job.Step.t
val clean_for_checkout : Job.Step_report.t list -> unit Or_error.t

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

val mutation : repo -> mutation -> Job.Step.t list
