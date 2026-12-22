open! Core
open Cobalt_highlight
open Cobalt_highlight_tree_sitter

let%test_unit "MATLAB highlights functions, matrices, comments, strings and transpose" =
  let provider = Provider.create ~language:Matlab in
  let document = Snapshot.Document_id.create () in
  let source = {|function result = transform(x)
% Matrix calculation
matrix = [1, 2; 3, 4];
transposed = matrix';
product = matrix .* x;
label = 'hello';
message = "world";
if x > 0
    result = sum(product);
else
    result = 0;
end
end
|} in
  List.iteri [ "sum"; "mean" ] ~f:(fun revision call ->
    let source = String.substr_replace_first source ~pattern:"sum" ~with_:call in
    let key = Provider.key provider ~document ~revision in
    let result = Provider.highlight_incremental provider ~key ~source in
    if not (Provider.Status.equal result.status (Highlighted { syntax_errors = false }))
    then raise_s [%sexp "unexpected MATLAB highlight status", (result.status : Provider.Status.t)];
    List.iter
      [ "function", Category.Keyword; "transform", Function
      ; "% Matrix calculation", Comment; "matrix", Variable; "1", Number
      ; "'", Operator; ".*", Operator; "'hello'", String; "\"world\"", String
      ; "if", Keyword; call, Function; "else", Keyword; "end", Keyword
      ] ~f:(fun (token, category) ->
        let start = String.substr_index_exn source ~pattern:token in
        for i = start to start + String.length token - 1 do
          [%test_result: Category.t] (Snapshot.category_at result.snapshot i) ~expect:category
        done));
  [%test_result: int] (Provider.incremental_count provider) ~expect:1;
  Provider.close provider
;;

let%test_unit "MATLAB highlighting survives incomplete edits and recognizes block comments" =
  let provider = Provider.create ~language:Matlab in
  let document = Snapshot.Document_id.create () in
  let prefix = {|%{
Documentation with 'quotes'
%}
values = [1, 5, 9];
tail = values(end);
|} in
  List.iteri [ "result = ("; "result = (tail + 2);" ] ~f:(fun revision suffix ->
    let source = prefix ^ suffix in
    let key = Provider.key provider ~document ~revision in
    let result = Provider.highlight_incremental provider ~key ~source in
    let fresh = Provider.create ~language:Matlab in
    let expected = Provider.highlight fresh ~key ~source in
    assert (Provider.Status.equal result.status expected.status);
    assert (Provider.Status.equal result.status (Highlighted { syntax_errors = revision = 0 }));
    [%test_result: Snapshot.Range.t list] (Snapshot.ranges result.snapshot)
      ~expect:(Snapshot.ranges expected.snapshot);
    List.iter [ "Documentation with 'quotes'", Category.Comment; "end", Keyword; "9", Number ]
      ~f:(fun (token, category) ->
        let start = String.substr_index_exn source ~pattern:token in
        for i = start to start + String.length token - 1 do
          [%test_result: Category.t] (Snapshot.category_at result.snapshot i) ~expect:category
        done);
    Provider.close fresh);
  Provider.close provider
;;
