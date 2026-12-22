open! Core

type row =
  { line : int
  ; left : int
  ; glyphs : Cobalt_core.Cell_layout.Glyph.t array
  ; continuation : bool
  ; final : bool
  }

type t

val create : ?end_cursor:int * int -> enabled:bool -> Cobalt_core.Text_buffer.t -> width:int -> t
val count : t -> int
val row : t -> int -> row option
val line : t -> int -> int
val byte_start : t -> Cobalt_core.Text_buffer.t -> int -> int
val byte_stop : t -> Cobalt_core.Text_buffer.t -> int -> int
val cursor : t -> width:int -> line:int -> span:int * int -> int * (int * int)
val offset : t -> Cobalt_core.Text_buffer.t -> row:int -> column:int -> int
