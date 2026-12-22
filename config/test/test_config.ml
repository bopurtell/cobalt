open Core
open Async
open Cobalt_config_runtime

let check condition message = if not condition then failwith message
let ok = function Ok value -> value | Error error -> failwith error
let error = function Error message -> message | Ok _ -> failwith "expected failure"
let contains text part = String.is_substring text ~substring:part

let rec remove path =
  match (Core_unix.lstat path).st_kind with
  | S_DIR ->
    Array.iter (Stdlib.Sys.readdir path) ~f:(fun name -> remove (Filename.concat path name));
    Core_unix.rmdir path
  | _ -> Core_unix.unlink path
;;

let main () =
  let root = Core_unix.mkdtemp "/tmp/cobalt-config-tests-" in
  Monitor.protect ~finally:(fun () -> In_thread.run (fun () -> remove root)) (fun () ->
    let path = Filename.concat root "user's config ; $(no shell).ml" in
    let marker = Filename.concat root "private directory" in
    let write source = Out_channel.write_all path ~data:source in
    let load source = write source; Loader.For_testing.load ~path () in
    let remember = sprintf "let () = let c = open_out %S in output_string c (Sys.getcwd ()); close_out c\n" marker in
    let check_clean () =
      let private_dir = In_channel.read_all marker in
      check (not (Stdlib.Sys.file_exists private_dir)) "private directory leaked"
    in
    let env entries name = List.Assoc.find entries name ~equal:String.equal in
    check (Option.equal String.equal
      (Loader.config_path ~getenv:(env [ "XDG_CONFIG_HOME", "/xdg"; "HOME", "/home/test" ]))
      (Some "/xdg/cobalt/config.ml")) "XDG path";
    List.iter [ ""; "relative" ] ~f:(fun xdg ->
      check (Option.equal String.equal
        (Loader.config_path ~getenv:(env [ "XDG_CONFIG_HOME", xdg; "HOME", "/home/test" ]))
        (Some "/home/test/.config/cobalt/config.ml")) "HOME fallback");
    check (Option.is_none (Loader.config_path ~getenv:(env []))) "no location";
    check (Option.is_none (Loader.config_path ~getenv:(env ["HOME", "relative"])))
      "relative HOME must not resolve configuration against cwd";
    let%bind missing = Loader.load ~path () in
    check (Settings.equal (ok missing) Settings.default) "missing defaults";
    let%bind absent_env = Loader.For_testing.load ~getenv:(env []) () in
    check (Settings.equal (ok absent_env) Settings.default) "missing environment defaults";
    let%bind result = load (remember ^ {|open Cobalt_config
let () =
  let words = String.split_on_char ',' "hello,world" in
  if List.length words = 2 then Completion.set_enabled false;
  Completion.set_ghost_preview true;
  Signature_help.set_enabled false;
  Completion.set_min_prefix_chars (List.fold_left (+) 0 [1; 2]);
  Completion.set_prefer_local_snippets false;
  View.set_line_numbers true;
  View.set_relative_line_numbers true;
  View.set_soft_wrap true;
  View.set_document_decorations true;
  View.set_startup_workspace true;
  View.set_startup_silver_overview false;
  View.set_startup_layout `Silver;
  Silver.set_auto_connect true;
  Session.set_restore false;
  File_picker.set_include_ignored true;
  File_picker.set_max_candidates 100_000;
  File_picker.set_max_total_path_bytes (64 * 1024 * 1024);
  Theme.set (String.concat "-" ["custom"; "theme"])
|}) in
    let expected : Settings.t =
      { completion_enabled = false; signature_help_enabled = false; completion_ghost_preview = true
      ; completion_min_prefix_chars = 3; completion_prefer_local_snippets = false
      ; completion_colors = []; line_numbers = true; relative_line_numbers = true
      ; soft_wrap = true
      ; document_decorations = true
      ; startup_workspace = true; startup_silver_overview = false
      ; startup_layout = Some Silver; silver_auto_connect = true; restore_session = false
      ; file_picker = { include_ignored = true; max_candidates = 100_000
                      ; max_total_path_bytes = 64 * 1024 * 1024 }
      ; theme = "custom-theme"; snippets = [] } in
    check (Settings.equal (ok result) expected) "real Stdlib configuration";
    check_clean ();
    let%bind defaults = load "let () = ()" in
    let defaults_startup_layout = (ok defaults).startup_layout in
    check (Settings.equal (ok defaults) Settings.default) "fresh defaults each load";
    check (Option.is_none defaults_startup_layout && not Settings.default.silver_auto_connect
           && Settings.default.restore_session) "new setting defaults";
    let%bind default_layout = load "let () = Cobalt_config.View.set_startup_layout `Default" in
    check ([%equal: Settings.Startup_layout.t option] (ok default_layout).startup_layout
      (Some Default)) "startup layout Default";
    check (Result.is_ok (Settings.validate { Settings.default with
      startup_layout = Some Silver; silver_auto_connect = true; restore_session = false }))
      "new settings validate";
    (* Project rules: the root comes from the loader, never the helper's cwd. *)
    let base = Filename_unix.realpath root in
    let dir parts = List.fold parts ~init:base ~f:Filename.concat in
    List.iter [ ["a"]; ["a"; "b"]; ["a"; "bc"]; ["a"; "b"; ".silver"] ] ~f:(fun parts ->
      Core_unix.mkdir (dir parts) ~perm:0o700);
    Out_channel.write_all (dir ["a"; "b"; "dune-project"]) ~data:"(lang dune 3.0)\n";
    Core_unix.symlink ~target:(dir ["a"]) ~link_name:(dir ["link"]);
    let probe = sprintf {|open Cobalt_config
let () =
  let cwd = Sys.getcwd () in
  let b v = if v then "T" else "F" in
  let o = function None -> "-" | Some s -> s in
  let under = List.map (fun p -> b (Project.under p))
    [ %S; %S; %S; "/"; %S; "a/b"; %S; %S; %S; %S ] in
  let markers = List.map (fun m -> b (Project.has_marker m))
    [ ".silver"; "dune-project"; "missing"; ""; "."; ".."; "../b"; ".silver/x" ] in
  Theme.set (String.concat "|"
    [ o (Project.root ()); o (Project.name ()); String.concat "" under
    ; String.concat "" markers; b (Sys.getcwd () = cwd) ])
|} (dir ["a"; "b"]) (dir ["a"; "b"] ^ "/") (dir ["a"]) (dir ["a"; "bc"])
      (dir ["a"; "b"; "c"]) (dir ["a"; "x"; ".."; "b"]) (dir ["link"])
      (dir ["link"; "b"]) in
    write probe;
    let%bind marked = Loader.For_testing.load ~project_root:(dir ["a"; "b"]) ~path () in
    check (String.equal (ok marked).theme
      (sprintf "%s|b|TTTTFFFTTT|TTFFFFFF|T" (dir ["a"; "b"])))
      ("Project rules with a root: " ^ (ok marked).theme);
    let%bind sibling = Loader.For_testing.load ~project_root:(dir ["a"; "bc"]) ~path () in
    check (String.equal (ok sibling).theme
      (sprintf "%s|bc|FFTTTFFFTF|FFFFFFFF|T" (dir ["a"; "bc"])))
      ("Project rules for a sibling-prefix root: " ^ (ok sibling).theme);
    let%bind rootless = Loader.For_testing.load ~path () in
    check (String.equal (ok rootless).theme "-|-|FFFFFFFFFF|FFFFFFFF|T")
      ("Project rules without a root: " ^ (ok rootless).theme);
    let roles = [ "background"; "selected_background"; "label"; "selected_label"
                ; "source"; "selected_source"; "detail"; "selected_detail"
                ; "match"; "selected_match"; "documentation" ] in
    let colors_equal = [%equal: (string * string) list] in
    let%bind colored = load (remember ^ {|open Cobalt_config
let () =
  List.iter (fun role -> Completion.set_color ~role "#Ab09EF")
    [ "background"; "selected_background"; "label"; "selected_label"
    ; "source"; "selected_source"; "detail"; "selected_detail"
    ; "match"; "selected_match"; "documentation" ];
  for _ = 1 to 20 do Cobalt_config.Completion.set_color ~role:"detail" "#C0fFeE" done;
  Signature_help.set_enabled false;
  View.set_line_numbers true;
  Theme.set "custom-theme";
  Snippets.set_collection_enabled ~collection:"hardcaml" false
|}) in
    let colored = ok colored in
    let expected_colors = List.filter_map roles ~f:(fun role ->
      if String.equal role "detail" then None else Some (role, "#ab09ef"))
      @ ["detail", "#c0ffee"] in
    check (colors_equal colored.completion_colors expected_colors)
      "all eleven colors, mixed-case RGB, repeated role last-wins, qualified setter";
    check_clean ();
    let%bind defaults = load "let () = ()" in
    check (Settings.equal (ok defaults) Settings.default) "fresh helper leaked colors";
    let%bind () = Deferred.List.iter ~how:`Sequential
      [ "Label", "#123456"; "", "#123456"; "selection", "#123456"
      ; "detail", "123456"; "detail", "#12345"; "detail", "#1234567"
      ; "detail", "#12345g"; "detail", " #123456"; "detail", "#123456\n"
      ; "detail", "#１２３４５６"; "detail", ""; "detail", "#123\00056" ]
      ~f:(fun (role, color) ->
        let%map result = load (remember ^ sprintf
          "let () = Cobalt_config.View.set_line_numbers true; Cobalt_config.Completion.set_color ~role:%S %S; Cobalt_config.Completion.set_color ~role:%S \"#abcdef\""
          role color role) in
        check (contains (error result) "Invalid_argument") "invalid color setter accepted";
        check_clean ();
        check (colors_equal colored.completion_colors expected_colors
               && colored.line_numbers && not colored.signature_help_enabled
               && String.equal colored.theme "custom-theme"
               && List.length colored.snippets = 1)
          "failed color load changed previous complete snapshot") in
    List.iter ["detail", "bad"; "unknown", "#123456"] ~f:(fun entry ->
      check (Result.is_error (Settings.validate
        { colored with completion_colors = [entry; "detail", "#123456"] }))
        "host accepted invalid entry before overwrite");
    let%bind bypassed = load (remember ^ {|let () =
  Cobalt_config.completion_colors := ["detail", "bad"; "detail", "#123456"]
|}) in
    check (contains (error bypassed) "Invalid settings result") "host color validation bypassed";
    check_clean ();
    let%bind oversized_colors = load (remember ^ {|let () =
  Cobalt_config.completion_colors := List.init 12 (fun _ -> "detail", "#123456")
|}) in
    check (contains (error oversized_colors) "11 entries") "writer color entry bound missing";
    check_clean ();
    let%bind result = load {config|open Cobalt_config
let () =
  Snippets.add ~id:"personal" ~prefix:"q" ~scope:["ocaml"; ".foo"]
    ~description:"quoted\ntext" {snip|${1|a\,b,c\|d|}
\$ \\ literal |} ${TM_FILENAME_BASE:untitled} $0|snip};
  Snippets.disable ~id:"sv.aff";
  Snippets.add ~id:"same" ~prefix:"old" "old";
  Snippets.disable ~id:"same";
  Snippets.add ~id:"same" ~prefix:"last" "last"
|config} in
    let settings = ok result in
    let module U = Cobalt_completion.User_snippets in
    let expected_body = {snip|${1|a\,b,c\|d|}
\$ \\ literal |} ${TM_FILENAME_BASE:untitled} $0|snip} in
    let expected_operations =
      [ U.Add { id = "personal"; prefix = "q"; scopes = ["ocaml"; ".foo"]
              ; collection = None; description = Some "quoted\ntext"; body = expected_body }
      ; U.Disable "sv.aff"
      ; U.Add { id = "same"; prefix = "old"; scopes = []; collection = None; description = None; body = "old" }
      ; U.Disable "same"
      ; U.Add { id = "same"; prefix = "last"; scopes = []; collection = None; description = None; body = "last" }
      ] in
    if not (List.equal U.equal_operation settings.snippets expected_operations) then
      failwith (sprintf "snippet round trip: expected %s, got %s"
        (Sexp.to_string_hum ([%sexp_of: U.operation list] expected_operations))
        (Sexp.to_string_hum ([%sexp_of: U.operation list] settings.snippets)));
    let%bind defaults = load "let () = ()" in
    check (List.is_empty (ok defaults).snippets) "fresh helper leaked snippet operations";
    let%bind collections = load {|open Cobalt_config
let () =
  Snippets.set_collection_enabled ~collection:"hardcaml" false;
  Snippets.add ~id:"tagged" ~prefix:"q" ~collection:"hardcaml.fsm" "tagged";
  Snippets.set_collection_enabled ~collection:"hardcaml.fsm" true;
  Snippets.set_collection_enabled ~collection:"hardcaml" false
|} in
    let collection_operations =
      [ U.Set_collection_enabled { collection = "hardcaml"; enabled = false }
      ; U.Add { id = "tagged"; prefix = "q"; scopes = []; collection = Some "hardcaml.fsm"
              ; description = None; body = "tagged" }
      ; U.Set_collection_enabled { collection = "hardcaml.fsm"; enabled = true }
      ; U.Set_collection_enabled { collection = "hardcaml"; enabled = false } ] in
    check (List.equal U.equal_operation (ok collections).snippets collection_operations)
      "collection metadata/toggle order round trip";
    let catalog = U.apply U.builtins (ok collections).snippets |> Or_error.ok_exn in
    check (List.is_empty (U.available catalog ~path:None)) "last parent toggle did not win";
    let%bind () = Deferred.List.iter ~how:`Sequential
      [ "Snippets.add ~id:\"bad.template\" ~prefix:\"q\" \"${UNKNOWN}\"", "bad.template", "body"
      ; "Snippets.add ~id:\"bad.scope\" ~prefix:\"q\" ~scope:[\"python\"] \"ok\"", "bad.scope", "unsupported scope"
      ; "Snippets.disable ~id:\" \"", "snippets[0]", "nonempty"
      ; "Snippets.add ~id:\"bad.prefix\" ~prefix:\" \" \"ok\"", "bad.prefix", "prefix"
      ; "Snippets.add ~id:\"bad.collection\" ~prefix:\"q\" ~collection:\"a..b\" \"ok\"", "bad.collection", "collection"
      ; "Snippets.set_collection_enabled ~collection:\"a.\" false", "snippets[0]", "collection"
      ] ~f:(fun (declaration, id, reason) ->
        let%map result = load ("open Cobalt_config\nlet () = " ^ declaration) in
        let message = error result in
        check (contains message "Invalid settings result" && contains message id && contains message reason)
          "host must reject invalid declarations with ID details") in
    let%bind result = load {|open Cobalt_config
let () = Snippets.add ~id:"invalid.first" ~prefix:"q" "${UNKNOWN}";
         Snippets.disable ~id:"invalid.first"
|} in
    check (contains (error result) "invalid.first") "overridden invalid template accepted";
    check (List.equal U.equal_operation settings.snippets expected_operations)
      "failed load changed previous immutable settings";
    Core_unix.unlink path;
    let%bind removed = Loader.load ~path () in
    check (Settings.equal (ok removed) Settings.default)
      "deleted configuration retained prior settings or snippet operations";
    let%bind result = load {|let () = for _ = 1 to 1000 do Cobalt_config.Snippets.disable ~id:"same" done|} in
    check (List.length (ok result).snippets = 1000) "1000 duplicate ordered operations rejected";
    let%bind result = load {|let () = for _ = 1 to 1000 do
  Cobalt_config.Snippets.set_collection_enabled ~collection:"hardcaml" false done|} in
    check (List.length (ok result).snippets = 1000) "1000 collection-only operations rejected";
    let%bind result = load {|let () = for _ = 1 to 1001 do
  Cobalt_config.Snippets.set_collection_enabled ~collection:"hardcaml" false done|} in
    check (contains (error result) "1000") "collection-only operation limit not enforced";
    let%bind result = load {|let () = for _ = 1 to 1001 do Cobalt_config.Snippets.disable ~id:"same" done|} in
    check (contains (error result) "1000") "operation limit not enforced";
    let%bind result = load {|let () = Cobalt_config.Snippets.add ~id:"huge" ~prefix:"q"
  (String.make (1024 * 1024) 'x')|} in
    check (contains (error result) "exceeds 1 MiB") "snippet serializer unbounded";
    let protocol = "COBALT_SETTINGS_2\ntrue\nfalse\n1\ntrue\nfalse\n76696d\n" in
    List.iter
      [ ""; "COBALT_SETTINGS_1\n"; protocol ^ "0"; protocol ^ "0\nextra\n"
      ; protocol ^ "01\n"; protocol ^ "-1\n"; protocol ^ "1001\n"
      ; protocol ^ "1\ndisable\n0g\n"; protocol ^ "1\nother\n"
      ; protocol ^ "1\nadd\n61\n62\n9999999999999999999999\n"
      ; protocol ^ "1\nadd\n61\n62\n0\ninvalid\n63\n"
      ; protocol ^ "1\ndisable\n61\ntrailing\n"
      ] ~f:(fun input ->
        check (Result.is_error (Loader.For_testing.decode input)) "malformed v2 protocol accepted");
    check (Result.is_ok (Loader.For_testing.decode (protocol ^ "0\n"))) "valid v2 protocol rejected";
    let legacy = Loader.For_testing.decode
      (protocol ^ "1\nadd\n61\n62\n0\nnone\n63\n") |> Or_error.ok_exn in
    check (List.equal U.equal_operation legacy.snippets
      [U.Add { id = "a"; prefix = "b"; scopes = []; collection = None; description = None; body = "c" }])
      "legacy v2 add did not default to untagged";
    check legacy.signature_help_enabled "legacy signature default";
    check (List.is_empty legacy.completion_colors) "v2 colors must default empty";
    check (not legacy.relative_line_numbers) "legacy relative numbers default off";
    check (Settings.File_picker.equal legacy.file_picker Settings.File_picker.default)
      "legacy file picker defaults";
    let protocol3 = String.substr_replace_first protocol ~pattern:"COBALT_SETTINGS_2" ~with_:"COBALT_SETTINGS_3" ^ "true\n" in
    List.iter ["1\ncollection\n612e\nfalse\n"; "1\ncollection\n61\ninvalid\n";
                "1\nadd\n61\n62\n0\ninvalid\nnone\n63\n"] ~f:(fun suffix ->
       check (Result.is_error (Loader.For_testing.decode (protocol3 ^ suffix))) "malformed v3 accepted");
    List.iter ["true"; "false"] ~f:(fun signature ->
      let prefix = String.substr_replace_first protocol ~pattern:"COBALT_SETTINGS_2" ~with_:"COBALT_SETTINGS_3" in
       let decoded = Loader.For_testing.decode (prefix ^ signature ^ "\n0\n") |> Or_error.ok_exn in
       check (List.is_empty decoded.completion_colors) "v3 colors must default empty";
      check (Bool.equal decoded.signature_help_enabled (String.equal signature "true"))
        "v3 signature field decoded incorrectly");
    let prefix3 = String.substr_replace_first protocol ~pattern:"COBALT_SETTINGS_2" ~with_:"COBALT_SETTINGS_3" in
    let protocol4 = String.substr_replace_first protocol3 ~pattern:"COBALT_SETTINGS_3" ~with_:"COBALT_SETTINGS_4" ^ "0\n" in
    let legacy4 = Loader.For_testing.decode (protocol4 ^ "0\n") |> Or_error.ok_exn in
    check (not legacy4.relative_line_numbers) "v4 relative numbers default off";
    let protocol5 = String.substr_replace_first protocol4 ~pattern:"COBALT_SETTINGS_4"
      ~with_:"COBALT_SETTINGS_5" ^ "0\n" in
    List.iter [true; false] ~f:(fun relative ->
      let decoded = Loader.For_testing.decode (protocol5 ^ Bool.to_string relative ^ "\n")
        |> Or_error.ok_exn in
      check (Bool.equal decoded.relative_line_numbers relative) "v5 relative setting roundtrip");
    List.iter [""; "true"; "TRUE\n"; "1\n"; "true\nextra\n"] ~f:(fun suffix ->
      check (Result.is_error (Loader.For_testing.decode (protocol5 ^ suffix)))
        "malformed v5 relative setting accepted");
    let protocol6 = String.substr_replace_first protocol5 ~pattern:"COBALT_SETTINGS_5"
      ~with_:"COBALT_SETTINGS_6" ^ "false\n" in
    let picker = Loader.For_testing.decode (protocol6 ^ "true\n100000\n67108864\n")
      |> Or_error.ok_exn in
    check (Settings.File_picker.equal picker.file_picker expected.file_picker)
      "v6 file picker roundtrip";
    check (not picker.startup_workspace && picker.startup_silver_overview)
      "v6 startup layout defaults";
    List.iter [""; "true\n"; "true\n100000\n"; "TRUE\n100000\n67108864\n";
               "true\n0\n67108864\n"; "true\n100000\n0\n"; "true\n-1\n1\n";
               "true\n01\n1\n"; "true\n1\n1\nextra\n"] ~f:(fun suffix ->
      check (Result.is_error (Loader.For_testing.decode (protocol6 ^ suffix)))
        "malformed v6 picker setting accepted");
    let protocol7 = String.substr_replace_first protocol6 ~pattern:"COBALT_SETTINGS_6"
      ~with_:"COBALT_SETTINGS_7" ^ "true\n100000\n67108864\n" in
    List.iter [""; "true\n"; "TRUE\nfalse\n"; "false\n0\n"; "true\nfalse\nextra\n"]
      ~f:(fun suffix ->
        check (Result.is_error (Loader.For_testing.decode (protocol7 ^ suffix)))
          "malformed v7 startup settings accepted");
    let legacy7 = Loader.For_testing.decode (protocol7 ^ "true\nfalse\n") |> Or_error.ok_exn in
    check (legacy7.startup_workspace && not legacy7.startup_silver_overview
           && Option.is_none legacy7.startup_layout && not legacy7.silver_auto_connect
           && legacy7.restore_session) "v7 decodes Phase 2 defaults";
    let protocol8 = String.substr_replace_first protocol7 ~pattern:"COBALT_SETTINGS_7"
      ~with_:"COBALT_SETTINGS_8" ^ "true\nfalse\n" in
    List.iter [ "none\nfalse\ntrue\n", None, false, true
              ; "default\ntrue\nfalse\n", Some Settings.Startup_layout.Default, true, false
              ; "silver\nfalse\nfalse\n", Some Silver, false, false ]
      ~f:(fun (suffix, layout, auto, restore) ->
        let decoded = Loader.For_testing.decode (protocol8 ^ suffix) |> Or_error.ok_exn in
        check ([%equal: Settings.Startup_layout.t option] decoded.startup_layout layout
               && Bool.equal decoded.silver_auto_connect auto
               && Bool.equal decoded.restore_session restore
               && not decoded.soft_wrap) "v8 Phase 2 settings and soft wrap default");
    List.iter [""; "none\n"; "none\nfalse\n"; "Silver\nfalse\ntrue\n"; "zen\nfalse\ntrue\n";
               "none\nFALSE\ntrue\n"; "none\nfalse\ntrue\nextra\n"] ~f:(fun suffix ->
      check (Result.is_error (Loader.For_testing.decode (protocol8 ^ suffix)))
        "malformed v8 settings accepted");
    let protocol9 = String.substr_replace_first protocol8 ~pattern:"COBALT_SETTINGS_8"
      ~with_:"COBALT_SETTINGS_9" ^ "none\nfalse\ntrue\n" in
    List.iter [true; false] ~f:(fun soft_wrap ->
      let decoded = Loader.For_testing.decode (protocol9 ^ Bool.to_string soft_wrap ^ "\n")
        |> Or_error.ok_exn in
      check (Bool.equal decoded.soft_wrap soft_wrap && not decoded.document_decorations)
        "v9 soft wrap roundtrip and document decorations default");
    List.iter [""; "true"; "TRUE\n"; "1\n"; "false\nextra\n"] ~f:(fun suffix ->
      check (Result.is_error (Loader.For_testing.decode (protocol9 ^ suffix)))
        "malformed v9 soft wrap accepted");
    let protocol10 = String.substr_replace_first protocol9 ~pattern:"COBALT_SETTINGS_9"
      ~with_:"COBALT_SETTINGS_10" ^ "true\n" in
    List.iter [true; false] ~f:(fun document_decorations ->
      let decoded = Loader.For_testing.decode
        (protocol10 ^ Bool.to_string document_decorations ^ "\n") |> Or_error.ok_exn in
      check (decoded.soft_wrap && Bool.equal decoded.document_decorations document_decorations)
        "v10 document decorations roundtrip");
    List.iter [""; "true"; "TRUE\n"; "1\n"; "false\nextra\n"] ~f:(fun suffix ->
      check (Result.is_error (Loader.For_testing.decode (protocol10 ^ suffix)))
        "malformed v10 document decorations accepted");
    let%bind () = Deferred.List.iter ~how:`Sequential
      ["set_max_candidates", 0; "set_max_candidates", -1;
       "set_max_total_path_bytes", 0; "set_max_total_path_bytes", -1]
      ~f:(fun (setter, value) ->
        let%map result = load (sprintf "let () = Cobalt_config.File_picker.%s (%d)" setter value) in
        check (contains (error result) "must be positive") "picker setter validation") in
    let hex text = String.concat (List.init (String.length text) ~f:(fun i ->
      sprintf "%02x" (Char.to_int text.[i]))) ^ "\n" in
    let pair role color = hex role ^ hex color in
    let decoded = Loader.For_testing.decode
      (protocol4 ^ "11\n" ^ String.concat (List.map roles ~f:(fun role -> pair role "#ABCdef")))
      |> Or_error.ok_exn in
    check (colors_equal decoded.completion_colors (List.map roles ~f:(fun role -> role, "#abcdef")))
      "eleven serialized colors rejected or not canonicalized";
    let decoded = Loader.For_testing.decode
      (protocol4 ^ "2\n" ^ pair "detail" "#ABCdef" ^ pair "detail" "#123456")
      |> Or_error.ok_exn in
    check (colors_equal decoded.completion_colors ["detail", "#123456"])
      "serialized duplicate normalization differs from setter";
    List.iter
      [ ""; "0"; "01\n"; "-1\n"; "12\n"; "99999999999999999999\n"
      ; "1\n"; "1\n0g\n"; "1\n" ^ hex "detail"
      ; "1\n" ^ pair "Detail" "#123456"
      ; "1\n" ^ pair "detail" "#abcdeg"
      ; "2\n" ^ pair "detail" "bad" ^ pair "detail" "#123456"
      ; "0\nextra\n" ] ~f:(fun suffix ->
        check (Result.is_error (Loader.For_testing.decode (protocol4 ^ suffix)))
          "malformed or excessive v4 colors accepted");
    List.iter [""; "0\n"; "TRUE\n0\n"; "1\n0\n"; "true"; "true\n0";
               "false\n0\nextra\n"; "true\n01\n"] ~f:(fun suffix ->
      check (Result.is_error (Loader.For_testing.decode (prefix3 ^ suffix)))
        "malformed v3 signature/framing accepted");
    let%bind result = load "open Cobalt_config\nlet () = Completion.set_min_prefix_chars 0" in
    check (contains (error result) "must be positive") "prefix validation";
    let%bind result = load "open Cobalt_config\nlet () = Theme.set \"  \"" in
    check (contains (error result) "nonempty") "theme validation";
    check (Result.is_error (Settings.validate { Settings.default with theme = "" })) "snapshot theme validation";
    let%bind result = load (remember ^ "let () = failwith \"config exception\"") in
    check (contains (error result) "config exception") "exception diagnostic";
    check_clean ();
    let%bind result = load "\nlet bad = this_name_does_not_exist\n" in
    let diagnostic = error result in
    check (contains diagnostic (Filename.basename path) && contains diagnostic "line 2")
      "original config filename/line";
    let runtime_marker = Filename.concat root "runtime must not start" in
    let mark_runtime = sprintf "let () = close_out (open_out %S)\n" runtime_marker in
    let%bind result = load (mark_runtime ^ "let bad = this_name_does_not_exist\n") in
    ignore (error result : string);
    check (not (Stdlib.Sys.file_exists runtime_marker)) "compile error executed configuration";
    let%bind result = load "let () = exit 7" in
    check (contains (error result) "7") "nonzero exit";
    let%bind result = load "let () = exit 0" in
    check (contains (error result) "Invalid settings result") "exit without protocol";
    write mark_runtime;
    let%bind result = Loader.For_testing.load ~path ~compiler:(Filename.concat root "missing compiler") () in
    ignore (error result : string);
    check (not (Stdlib.Sys.file_exists runtime_marker)) "missing compiler executed configuration";
    let%bind result = load {|let () =
  let chunk = String.make 8192 'x' in
  for _ = 1 to 256 do print_string chunk; prerr_string chunk done;
  print_endline "COBALT_SETTINGS_1\nfalse\nfalse\n0";
  Cobalt_config.View.set_line_numbers true
|} in
    check (ok result).line_numbers "stdout noise contaminated protocol";
    let%bind result = load {|let () =
  prerr_string (String.make (2 * 1024 * 1024) 'e');
  failwith "after oversized diagnostic"
|} in
    check (String.length (error result) <= 1024 * 1024 + 1024) "unbounded diagnostic";
    let%bind result = load {|let () = at_exit (fun () ->
  let c = open_out "settings.result" in output_string c "COBALT_SETTINGS_999\n"; close_out c)
|} in
    check (contains (error result) "malformed") "malformed result accepted";
    let%bind result = load {|let () = at_exit (fun () ->
  let c = open_out_bin "settings.result" in
  output_string c "COBALT_SETTINGS_2\ntrue\nfalse\n";
  output_string c (String.make (512 * 1024) '\000');
  output_string c "\ntrue\nfalse\n76696d2d636c6173736963\n"; close_out c)
|} in
    check (String.length (error result) <= 1024 * 1024 + 1024)
      "malformed protocol expanded diagnostic beyond limit";
    let%bind result = load {|let () = at_exit (fun () ->
  let c = open_out "settings.result" in
  output_string c "COBALT_SETTINGS_2\ntrue\nfalse\n1\ntrue\nfalse\n_1\n0\n"; close_out c)
|} in
    check (contains (error result) "encoding") "non-hex theme encoding accepted";
    let%bind result = load {|let () = at_exit (fun () ->
  let c = open_out "settings.result" in
  output_string c (String.make (1024 * 1024 + 1) 'x'); close_out c)
|} in
    check (contains (error result) "exceeds 1 MiB") "oversized result accepted";
    let%bind result = load "let () = Cobalt_config.theme := String.make (1024 * 1024) 'x'" in
    check (contains (error result) "exceeds 1 MiB") "writer did not bound result";
    let%bind result = load (String.make (1024 * 1024 + 1) ' ') in
    check (contains (error result) "exceeds 1 MiB") "oversized source accepted";
    (* Even bypassing setters cannot bypass host-side validation. *)
    let%bind result = load "let () = Cobalt_config.min_prefix_chars := -1" in
    check (contains (error result) "must be positive") "result validation";
    write (remember ^ "let () = while true do () done");
    let%bind result = Loader.For_testing.load ~path ~runtime_timeout:0.1 () in
    check (contains (error result) "timed out") "runtime deadline";
    check_clean ();
    (* Fake compiler is itself ordinary OCaml compiled with the real ocamlc.
       This exercises compile supervision without changing PATH globally. *)
    let fake_source = Filename.concat root "slow compiler.ml" in
    let fake_compiler = Filename.concat root "slow compiler.exe" in
    Out_channel.write_all fake_source ~data:(remember ^ "let () = while true do () done");
    let%bind () = Process.run_exn ~prog:"ocamlc" ~args:[ "-o"; fake_compiler; fake_source ] ()
      >>| fun _ -> () in
    Core_unix.unlink marker;
    let%bind result = Loader.For_testing.load ~path:(Filename.concat root "absent.ml")
      ~compiler:fake_compiler ~compile_timeout:0.1 () in
    check (Settings.equal (ok result) Settings.default) "missing file defaults with compiler override";
    check (not (Stdlib.Sys.file_exists marker)) "missing configuration started compiler";
    write "let () = ()";
    let%bind result = Loader.For_testing.load ~path ~compiler:fake_compiler ~compile_timeout:0.1 () in
    check (contains (error result) "timed out") "compile deadline";
    check_clean ();
    (* Use Stdlib's process facility to exercise descendant cleanup. *)
    let child_pid = Filename.concat root "child pid" in
    write (remember ^ sprintf {|let () =
  ignore (Sys.command %S);
  while true do () done
|} (sprintf "sleep 30 & printf '%%s' $! > %s" (Filename.quote child_pid)));
    let%bind result = Loader.For_testing.load ~path ~runtime_timeout:0.2 () in
    check (contains (error result) "timed out") "descendant test deadline";
    let pid = Int.of_string (In_channel.read_all child_pid) in
    let running pid =
      try
        let stat = In_channel.read_all (sprintf "/proc/%d/stat" pid) in
        let pos = String.rindex_exn stat ')' in
        not (Char.equal stat.[pos + 2] 'Z')
      with _ -> false
    in
    let rec wait_for_exit pid attempts =
      if running pid && attempts > 0 then (
        let%bind () = Clock_ns.after (Time_ns.Span.of_ms 10.) in
        wait_for_exit pid (attempts - 1))
      else return (not (running pid))
    in
    let%bind stopped = wait_for_exit pid 100 in
    check stopped "child survived process-group termination";
    check_clean ();
    let%bind result = load (remember ^ sprintf "let () = ignore (Sys.command %S)\n"
      (sprintf "sleep 30 & printf '%%s' $! > %s" (Filename.quote child_pid))) in
    check (Settings.equal (ok result) Settings.default) "successful parent result";
    let pid = Int.of_string (In_channel.read_all child_pid) in
    let%bind stopped = wait_for_exit pid 100 in
    check stopped "child survived successful parent exit";
    check_clean ();
    print_endline "configuration tests passed";
    return ())
;;

let () =
  don't_wait_for (
    let%bind result = Monitor.try_with main in
    match result with
    | Ok () -> Shutdown.exit 0
    | Error exn -> eprintf "%s\n%!" (Exn.to_string exn); Shutdown.exit 1);
  never_returns (Scheduler.go ())
