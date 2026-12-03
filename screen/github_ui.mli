(** Shared, cell-safe presentation for GitHub supporting views. *)

open! Core

(** Color for a GitHub state or check conclusion, ignoring case. *)
val status : string -> Style.t

(** A compact symbol followed by the supplied status label. *)
val badge : string -> Span.t list

(** Map styled text to visible cells, escaping control characters. *)
val spans : (Style.t * string) list -> Span.t list

(** Clip or pad to [width] cells, using {!Style.Status} for padding. *)
val row : width:int -> Span.t list -> Span.t list

(** A titled panel with a one-cell frame where room permits (at least 6 by 3
    cells). Otherwise the body occupies the entire allocation. *)
val panel
  :  title:string
  -> focused:bool
  -> width:int
  -> height:int
  -> Span.t list list
  -> Span.t list list

(** Place two allocations side by side with one neutral separator cell.
    Each allocation is independently clipped and padded. Negative sizes are
    treated as zero. *)
val beside
  :  left_width:int
  -> right_width:int
  -> height:int
  -> Span.t list list
  -> Span.t list list
  -> Span.t list list
