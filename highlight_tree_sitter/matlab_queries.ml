let source = {|
[
 "arguments" "break" "case" "catch" "classdef" "continue" "else" "elseif"
 "end" "endfunction" "enumeration" "events" "for" "function" "global"
 "if" "methods" "otherwise" "parfor" "persistent" "properties" "return"
 "spmd" "switch" "try" "while"
 (end_keyword)
] @keyword

[(comment) (line_continuation)] @comment
(string) @string
(command_argument) @string
[(escape_sequence) (formatting_sequence)] @escape
(number) @number
(identifier) @variable

(function_definition name: (identifier) @function)
(function_signature name: (identifier) @function)
(function_call name: (identifier) @function)
(handle_operator (identifier) @function)
(validation_functions (identifier) @function)
(command_name) @function
(class_definition name: (identifier) @type)
(field_expression field: (identifier) @property)
(property name: (identifier) @property)

[
 "+" ".+" "-" ".-" "*" ".*" "/" "./" "\\" ".\\" "^" ".^"
 "|" "&" "?" "@" "<" "<=" ">" ">=" "==" "~=" "=" "&&" "||" ":" "~"
] @operator
(postfix_operator ["'" ".'"] @operator)
[";" "," "." "(" ")" "[" "]" "{" "}"] @punctuation
|}
