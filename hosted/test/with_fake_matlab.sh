set -eu

test_exe=$1
fake_server=$(realpath "$2")
root=$(mktemp -d "$PWD/hosted-matlab-XXXXXX")
trap 'rm -f "$root/first.m" "$root/matlab-language-server" "$root/lsp.log" "$root/payloads.log"; rmdir "$root"' EXIT
printf 'answer = 42;\n' > "$root/first.m"
cat > "$root/matlab-language-server" <<'EOF'
#!/bin/sh
test "$#" = 1 && test "$1" = --stdio || exit 1
exec "$HOSTED_LSP_FAKE_SERVER" -log "$HOSTED_LSP_TEST_ROOT/lsp.log" -payload-log "$HOSTED_LSP_TEST_ROOT/payloads.log"
EOF
chmod 700 "$root/matlab-language-server"
MATLAB_LANGUAGE_SERVER="$root/matlab-language-server" MATLAB_INSTALL_PATH= \
    HOSTED_LSP_FAKE_SERVER="$fake_server" HOSTED_LSP_TEST_ROOT="$root" \
    HOSTED_LSP_TEST_FILE=first.m HOSTED_LSP_TEST_SERVER=matlab-language-server HOSTED_LSP_TEST_LANGUAGE_ID=matlab \
    "$test_exe"
