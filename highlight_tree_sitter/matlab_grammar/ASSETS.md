# MATLAB grammar assets

Vendored unchanged from [acristoffers/tree-sitter-matlab](https://github.com/acristoffers/tree-sitter-matlab)
at commit `1bdb8cf5e73620892a199f659ceb9c06d02e4b2f`.
The parser uses language ABI 15, supported by Cobalt's Tree-sitter runtime.
The upstream MIT `LICENSE` and Tree-sitter header notice `LICENSE.tree-sitter`
are preserved. Dune decompresses `parser.c.gz` and compiles the parser,
scanner and Cobalt binding locally; no network access or generator is required.

The predicate-free Cobalt query is `../matlab_queries.ml`. Provider configuration:
`tree-sitter-matlab.1bdb8cf5/cobalt-matlab-structural-v1`.

## Checksums (SHA-256)

| Asset | SHA-256 |
| --- | --- |
| Expanded `parser.c` | `b3116ef3d2be07789e8c9f81840cc0af189819f7b1c25929de5ce956db1b8d0b` |
| `parser.c.gz` (gzip -n -9) | `c3c38dbe55bb98e78c8103849c0ece06882a76385634e9a4364200e5924e26d6` |
| `scanner.c` | `9f5c0adbfd28531c14e2deb826dc22da0a6ad77f98e8d4b56dcab42751bd71cc` |
| `node-types.json` | `450fc5fbb777b9043d2f5c26bdee25a28b3d90d64b960e0958e7416bb8518e4e` |
| `tree_sitter/alloc.h` | `b29c1c9fb7cc82f58c84b376df1297d6e2737a1d655fd356db0859e3c29c2fea` |
| `tree_sitter/array.h` | `20e6ba85abb9d5b7e2e6dedf675c9424a057a06feee03aa3e2dd48a1cb4bf8a2` |
| `tree_sitter/parser.h` | `180b893c8734778fd32f372dfbc27bd6ad1cd2221f26150b31256ff6716320d2` |
| `LICENSE` | `8673f5acd59bfb3bd129760a57f72092d5e3c01e05837532eac9497cf8006a46` |
| `LICENSE.tree-sitter` | `5f9cf9fb6acb1972b35ae29119ce563bb60ec097656bc4b69b9bac2d04c7a147` |
