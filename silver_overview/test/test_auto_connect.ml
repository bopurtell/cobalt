(* Silver auto-connect through the composed adapter (Phase 3), with a share
   fixture and an in-process peer: no sockets, no real runtime directories. *)
open! Core
open Async
module Host = Cobalt_ui.Silver_overview_host
module Auto = Host.Auto_connect
module Status = Cobalt_screen.Status_field.Silver
module Flow = Silver_flow
module Testing = Silver_overview.Testing

let endpoint = "http://127.0.0.1:9"

(* Reject every flow request locally, so only project verification and the
   read-only catalog check reach the peer. *)
let flow_service project : Flow.service =
  { binding =
      { endpoint = Testing.endpoint project
      ; project_root = Testing.project_root project
      ; instance_id = Testing.instance_id project
      ; project_id = Testing.project_id project
      }
  ; catalog = (fun () -> return (Error "flow fixture"))
  ; prepare = (fun _ -> return (Error "flow fixture"))
  }
;;

type peer_state =
  { mutable requests : (string * string) list
  ; mutable unreachable : bool
  ; projects : (string * string) list (* project id, root reported by Silver *)
  }

let peer state ~endpoint:_ ~timeout:_ ~stop:_ ({ path; body; _ } : Silver_overview.request) =
  state.requests <- (path, body) :: state.requests;
  if state.unreachable then return (Error "unreachable")
  else
    let body =
      match path with
      | "/api/hello" -> "((protocol_versions (1))(capabilities (simulation))(instance_id peer))"
      | "/api/v1/snapshot" ->
        let projects =
          List.map state.projects ~f:(fun (id, root) -> sprintf "((id %s)(root ((path %S))))" id root)
        in
        sprintf "(Ok ((projects (%s))(jobs ())(artifacts ())(cursor ((instance_id peer)(sequence 0)))))"
          (String.concat ~sep:" " projects)
      | "/api/v1/simulation" ->
        "(Ok ((configured true)(discovery ())(discovery_digest ())(discovery_job ())\
         (discovery_error ())(attempts ())(detail ())))"
      | _ -> "(Error unexpected)"
    in
    return (Ok ({ status = 200; body } : Silver_overview.response))
;;

let publish file rows =
  let row (offer, project, root) =
    sprintf "((offer_id %s)(endpoint %s)(instance_id peer)(project_id %s)(project_root %S))"
      offer endpoint project root
  in
  let temporary = file ^ ".new" in
  Out_channel.write_all temporary
    ~data:("(cobalt-share-fixture-v1 " ^ String.concat ~sep:" " (List.map rows ~f:row) ^ ")");
  Core_unix.chmod temporary ~perm:0o600;
  Core_unix.rename ~src:temporary ~dst:file
;;

let rec wait_until ?(attempts = 200) f =
  if f () then return ()
  else if attempts = 0 then failwith "timed out"
  else Clock.after (Time_float.Span.of_ms 10.) >>= fun () -> wait_until ~attempts:(attempts - 1) f
;;

let create ?binding state =
  let factory =
    Option.value_exn
      (Cobalt_silver_composition.Silver_adapter.factory_with_flow_service ~peer:(peer state)
         flow_service)
  in
  factory ~test_default:None binding
;;

let auto host ~project_root = (Option.value_exn host.Host.auto_connect) ~project_root

let expect name actual expected =
  if not (Auto.equal_outcome actual expected)
  then
    raise_s [%message name (actual : Auto.outcome) (expected : Auto.outcome)]
;;

let starts_nothing state =
  (* Neither the explicit open-project path nor a provider discovery. *)
  List.for_all state.requests ~f:(fun (path, body) ->
    not (String.equal path "/api/v1/open-project")
    && not (String.is_substring body ~substring:"Discover"))
;;

let main () =
  let temp = Core_unix.mkdtemp (Filename.concat Filename.temp_dir_name "cobalt-auto-connect") in
  let temp = Filename_unix.realpath temp in
  (* Nothing below may read real Silver runtime state. *)
  List.iter [ "HOME"; "XDG_RUNTIME_DIR"; "XDG_STATE_HOME"; "XDG_CONFIG_HOME" ] ~f:(fun key ->
    (Core_unix.putenv [@alert "-unsafe_multidomain"]) ~key ~data:temp);
  let fixture = Filename.concat temp "shares.sexp" in
  (Core_unix.putenv [@alert "-unsafe_multidomain"]) ~key:"COBALT_SILVER_SHARE_FIXTURE"
    ~data:fixture;
  let alpha = Filename.concat temp "alpha" in
  let beta = Filename.concat temp "beta" in
  let alpha_link = Filename.concat temp "alpha-link" in
  Core_unix.mkdir alpha;
  Core_unix.mkdir beta;
  Core_unix.symlink ~target:alpha ~link_name:alpha_link;
  let state () = { requests = []; unreachable = false; projects = [ "alpha", alpha; "beta", beta ] } in
  (* One matching offer among others connects through the share path. *)
  publish fixture [ "share-alpha", "alpha", alpha; "share-beta", "beta", beta ];
  let s = state () in
  let host = create s in
  let%bind outcome = auto host ~project_root:alpha in
  expect "one match" outcome (Connected { name = "alpha"; project_root = alpha });
  assert (
    Option.equal String.equal
      (Option.map (Auto.notice outcome) ~f:snd3)
      (Some "Silver: connected to alpha (auto)"));
  assert (
    Status.equal (host.connection_status ()) (Connected { project_root = alpha; endpoint }));
  let%bind () =
    wait_until (fun () -> List.exists s.requests ~f:(fun (path, _) -> String.equal path "/api/v1/simulation"))
  in
  assert (starts_nothing s);
  assert (List.exists s.requests ~f:(fun (_, body) -> String.is_substring body ~substring:"(project alpha)"));
  (* An existing binding is never replaced, even by a better-looking offer. *)
  publish fixture [ "share-beta", "beta", beta ];
  let%bind outcome = auto host ~project_root:beta in
  expect "bound" outcome Already_bound;
  assert (
    Status.equal (host.connection_status ()) (Connected { project_root = alpha; endpoint }));
  host.shutdown ();
  (* Two matching offers (two Silver windows): never guess. *)
  publish fixture [ "share-one", "alpha", alpha; "share-two", "alpha", alpha ];
  let s = state () in
  let host = create s in
  let%bind outcome = auto host ~project_root:alpha in
  expect "two matches" outcome (Ambiguous 2);
  assert (List.is_empty s.requests);
  assert (Status.equal (host.connection_status ()) Disconnected);
  host.shutdown ();
  (* A non-matching offer only: quiet notice, no I/O and no retry. *)
  publish fixture [ "share-beta", "beta", beta ];
  let s = state () in
  let host = create s in
  let revision = host.revision () in
  let%bind outcome = auto host ~project_root:alpha in
  expect "no match" outcome (No_share { error = None });
  (match Auto.notice outcome with
   | Some (_, text, history) ->
     assert (String.equal text "No Silver share for this project; open Share with Cobalt… in Silver");
     assert (not history)
   | None -> assert false);
  publish fixture [ "share-alpha", "alpha", alpha ];
  let%bind () = Clock.after (Time_float.Span.of_ms 300.) in
  assert (List.is_empty s.requests);
  assert (host.revision () = revision);
  assert (Status.equal (host.connection_status ()) Disconnected);
  (* Zero offers. *)
  publish fixture [];
  let%bind outcome = auto host ~project_root:alpha in
  expect "zero offers" outcome (No_share { error = None });
  assert (List.is_empty s.requests);
  host.shutdown ();
  (* Canonicalization: a symlinked and slash-suffixed share root matches the
     realpath project root; the binding records Silver's verified root. *)
  publish fixture [ "share-link", "alpha", alpha_link ^ "//./" ];
  let s = { (state ()) with projects = [ "alpha", alpha_link ^ "//./" ] } in
  let host = create s in
  let%bind outcome = auto host ~project_root:alpha in
  (match outcome with
   | Connected { name = "alpha"; _ } -> ()
   | outcome -> raise_s [%message "symlink" (outcome : Auto.outcome)]);
  host.shutdown ();
  (* A failed verification leaves the binding unset; a later call may try again. *)
  publish fixture [ "share-alpha", "alpha", alpha ];
  let s = { (state ()) with unreachable = true } in
  let host = create s in
  let%bind outcome = auto host ~project_root:alpha in
  (match outcome with
   | Failed _ -> ()
   | outcome -> raise_s [%message "unreachable" (outcome : Auto.outcome)]);
  assert (starts_nothing s);
  (match host.connection_status () with
   | Failed None -> ()
   | status -> raise_s [%message "failed status" (Status.equal status Disconnected : bool)]);
  s.unreachable <- false;
  let%bind outcome = auto host ~project_root:alpha in
  expect "retry after failure" outcome (Connected { name = "alpha"; project_root = alpha });
  host.shutdown ();
  (* A manual Discover/Connect binding is not replaced. *)
  publish fixture [ "share-beta", "beta", beta; "share-alpha", "alpha", alpha ];
  let s = state () in
  let host = create s in
  let%bind lookup = host.connections ~generation:1 in
  let beta_row =
    List.find_exn lookup.rows ~f:(fun row -> String.is_substring row.title ~substring:"/beta")
  in
  let%bind connected = host.connect (Share beta_row.id) in
  assert (Option.exists connected ~f:Result.is_ok);
  let%bind outcome = auto host ~project_root:alpha in
  expect "manual binding kept" outcome Already_bound;
  assert (Status.equal (host.connection_status ()) (Connected { project_root = beta; endpoint }));
  host.shutdown ();
  (* Explicit CLI flags win: no auto-connect operation at all. *)
  let host = create ~binding:{ endpoint; project_root = alpha; run = None } (state ()) in
  assert (Option.is_none host.auto_connect);
  host.shutdown ();
  (* After shutdown nothing connects. *)
  let s = state () in
  let host = create s in
  host.shutdown ();
  let%bind outcome = auto host ~project_root:alpha in
  expect "stopped" outcome Superseded;
  assert (List.is_empty s.requests);
  (* Relative roots never match. *)
  let%map matches =
    Silver_connection.Share.lookup ~file:fixture >>= fun lookup ->
    Silver_connection.Share.for_project lookup.shares ~project_root:"alpha"
  in
  assert (List.is_empty matches);
  Core_unix.unlink fixture;
  Core_unix.unlink alpha_link;
  List.iter [ alpha; beta; temp ] ~f:Core_unix.rmdir;
  print_endline "Silver auto-connect: one match, ambiguity, no match, canonical roots, bindings kept"
;;

let () =
  don't_wait_for (main () >>| fun () -> Shutdown.shutdown 0);
  never_returns (Scheduler.go ())
;;
