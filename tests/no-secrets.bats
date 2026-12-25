#!/usr/bin/env bats

setup() {
  SCANNER="$BATS_TEST_DIRNAME/no-secrets.sh"
  TEST_ROOT="$(mktemp -d "${BATS_TEST_TMPDIR}/no-secrets.XXXXXX")"
  REPO_DIR="$TEST_ROOT/repo"
  MOCK_BIN="$TEST_ROOT/bin"
  mkdir -p "$REPO_DIR" "$MOCK_BIN"

  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR \
    GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX
  export GIT_CONFIG_GLOBAL=/dev/null
  export GIT_CONFIG_NOSYSTEM=1

  git -C "$REPO_DIR" init -q -b main
  printf 'hello world\n' >"$REPO_DIR/README.md"
  git -C "$REPO_DIR" add README.md
}

teardown() {
  rm -rf "$TEST_ROOT"
}

run_scanner() {
  (
    cd "$REPO_DIR"
    /bin/bash "$SCANNER"
  )
}

@test "passes on a clean repository" {
  run run_scanner
  [ "$status" -eq 0 ]
  [[ "$output" == *"passed the repository secret-shape scan"* ]]
}

@test "detects PEM, OpenSSH, and PGP private key headers without printing secret content" {
  local header secret_body
  for header in \
    "-----BEGIN ""PRIVATE KEY-----" \
    "-----BEGIN ""RSA PRIVATE KEY-----" \
    "-----BEGIN ""EC PRIVATE KEY-----" \
    "-----BEGIN ""DSA PRIVATE KEY-----" \
    "-----BEGIN ""OPENSSH PRIVATE KEY-----" \
    "-----BEGIN ""ENCRYPTED PRIVATE KEY-----" \
    "-----BEGIN ""PGP PRIVATE KEY BLOCK-----"; do
    secret_body="FAKEKEYMATERIAL987654321"
    printf '%s\n%s\n' "$header" "$secret_body" >"$REPO_DIR/key.pem"
    git -C "$REPO_DIR" add key.pem

    run run_scanner
    [ "$status" -eq 1 ]
    [[ "$output" == *"key.pem"* ]]
    [[ "$output" != *"$header"* ]]
    [[ "$output" != *"$secret_body"* ]]
  done
}

@test "detects GitHub classic and fine-grained token prefixes without printing token values" {
  local token
  for token in \
    "gh""p_""1234567890abcdefghij123456" \
    "gh""o_""1234567890abcdefghij123456" \
    "gh""u_""1234567890abcdefghij123456" \
    "gh""s_""1234567890abcdefghij123456" \
    "gh""r_""1234567890abcdefghij123456" \
    "github""_pat_""1234567890_abcdefghij123456"; do
    printf 'TOKEN=%s\n' "$token" >"$REPO_DIR/tokens.env"
    git -C "$REPO_DIR" add tokens.env

    run run_scanner
    [ "$status" -eq 1 ]
    [[ "$output" == *"tokens.env"* ]]
    [[ "$output" != *"$token"* ]]
  done
}

@test "detects OpenAI, Anthropic, and AWS key prefixes without printing key values" {
  local key
  for key in \
    "sk""-proj-""1234567890abcdef1234" \
    "sk""-svcacct-""1234567890abcdef1234" \
    "sk""-admin-""1234567890abcdef1234" \
    "sk""-ant-""api03-1234567890abcdef" \
    "sk""-""1234567890abcdef1234567890abcdef" \
    "AK""IA""0123456789ABCDEF" \
    "AS""IA""0123456789ABCDEF"; do
    printf 'API_KEY=%s\n' "$key" >"$REPO_DIR/api.env"
    git -C "$REPO_DIR" add api.env

    run run_scanner
    [ "$status" -eq 1 ]
    [[ "$output" == *"api.env"* ]]
    [[ "$output" != *"$key"* ]]
  done
}

@test "detects macOS FileVault recovery key shape without printing the key" {
  local prk="ABCD""-1234-""EFGH""-5678-""IJKL""-9012"
  printf 'backup: %s\n' "$prk" >"$REPO_DIR/filevault.txt"
  git -C "$REPO_DIR" add filevault.txt

  run run_scanner
  [ "$status" -eq 1 ]
  [[ "$output" == *"filevault.txt"* ]]
  [[ "$output" != *"$prk"* ]]
}

@test "detects case-insensitive recovery key assignments with unquoted and quoted values" {
  local line secret_val
  for line in \
    "RECOVERY""_KEY=""unquotedsecret99" \
    "recovery""_key: \"doublequotedsecret99\"" \
    "Recovery""_Key='singlequotedsecret99'" \
    "\"recovery""_key\": \"jsonsecret99\""; do
    secret_val="secret99"
    printf '%s\n' "$line" >"$REPO_DIR/config.yaml"
    git -C "$REPO_DIR" add config.yaml

    run run_scanner
    [ "$status" -eq 1 ]
    [[ "$output" == *"config.yaml"* ]]
    [[ "$output" != *"$secret_val"* ]]
  done
}

@test "does not false-positive on empty recovery key assignments, prose, public keys, or UUIDs" {
  {
    printf '%s=\n' "RECOVERY""_KEY"
    printf '%s=   \n' "RECOVERY""_KEY"
    printf '%s=""\n' "RECOVERY""_KEY"
    printf "%s=''\n" "RECOVERY""_KEY"
    printf '%s:\n' "recovery""_key"
    printf '%s: ""\n' "recovery""_key"
    printf "%s: ''\n" "recovery""_key"
    printf '%s: "   "\n' "recovery""_key"
    printf 'Do not commit a %s to git.\n' "recovery""_key"
    printf '%s\n' '-----BEGIN PUBLIC KEY-----'
    printf '%s\n' '-----BEGIN PGP PUBLIC KEY BLOCK-----'
    printf '%s\n' '550E8400-E29B-41D4-A716-446655440000'
    printf 'my_%s\n' "gh""p_""1234567890abcdefghij123456"
    printf '%s\n' "AK""IA""0123456789ABCDEFG"
    printf '%s\n' "abcd-1234-efgh-5678-ijkl-9012"
  } >"$REPO_DIR/docs.md"
  git -C "$REPO_DIR" add docs.md

  run run_scanner
  [ "$status" -eq 0 ]
  [[ "$output" == *"passed the repository secret-shape scan"* ]]
}

@test "detects an unstaged working-tree secret in a tracked file" {
  local token="gh""p_""workingtree1234567890abcdef"
  printf 'clean\n' >"$REPO_DIR/tracked.txt"
  git -C "$REPO_DIR" add tracked.txt
  printf '%s\n' "$token" >"$REPO_DIR/tracked.txt"

  run run_scanner
  [ "$status" -eq 1 ]
  [[ "$output" == *"tracked.txt"* ]]
  [[ "$output" == *"working tree"* ]]
  [[ "$output" != *"$token"* ]]
}

@test "scans the entire repository even when invoked from a subdirectory" {
  local token="sk""-ant-""subdir1234567890abcdef"
  mkdir -p "$REPO_DIR/nested/dir"
  printf '%s\n' "$token" >"$REPO_DIR/top-level.env"
  git -C "$REPO_DIR" add top-level.env

  run /bin/bash -c 'cd "$1" && /bin/bash "$2"' _ "$REPO_DIR/nested/dir" "$SCANNER"
  [ "$status" -eq 1 ]
  [[ "$output" == *"top-level.env"* ]]
  [[ "$output" != *"$token"* ]]
}

@test "detects a staged-only secret removed from the working tree" {
  local token="gh""p_""stagedonly1234567890abcdef"
  printf '%s\n' "$token" >"$REPO_DIR/staged-secret.txt"
  git -C "$REPO_DIR" add staged-secret.txt
  rm "$REPO_DIR/staged-secret.txt"

  run run_scanner
  [ "$status" -eq 1 ]
  [[ "$output" == *"staged-secret.txt"* ]]
  [[ "$output" == *"staged index"* ]]
  [[ "$output" != *"$token"* ]]
}

@test "detects a staged secret after the working tree file is overwritten with clean text" {
  local token="sk""-proj-""stagedoverwritten123456"
  printf '%s\n' "$token" >"$REPO_DIR/overwritten.txt"
  git -C "$REPO_DIR" add overwritten.txt
  printf 'clean replacement\n' >"$REPO_DIR/overwritten.txt"

  run run_scanner
  [ "$status" -eq 1 ]
  [[ "$output" == *"overwritten.txt"* ]]
  [[ "$output" == *"staged index"* ]]
  [[ "$output" != *"$token"* ]]
}

@test "detects a secret inside a tracked binary file containing NUL bytes" {
  local token="gh""p_""binaryfile1234567890abcdef"
  printf '\000\001\377\376%s\000\002' "$token" >"$REPO_DIR/payload.bin"
  git -C "$REPO_DIR" add payload.bin

  run run_scanner
  [ "$status" -eq 1 ]
  [[ "$output" == *"payload.bin"* ]]
  [[ "$output" != *"$token"* ]]
}

@test "fails closed when git is missing from PATH" {
  local empty_bin="$TEST_ROOT/empty-bin"
  mkdir -p "$empty_bin"

  run env PATH="$empty_bin" /bin/bash "$SCANNER"
  [ "$status" -ne 0 ]
  [[ "$output" == *"git is required"* ]]
}

@test "fails closed when git grep exits with error code 2" {
  cat >"$MOCK_BIN/git" <<EOF
#!/bin/bash
if [[ "\$1" == "rev-parse" ]]; then
  printf '%s\n' "$REPO_DIR"
  exit 0
fi
exit 2
EOF
  chmod +x "$MOCK_BIN/git"

  run env PATH="$MOCK_BIN:/usr/bin:/bin" /bin/bash -c 'cd "$1" && /bin/bash "$2"' _ "$REPO_DIR" "$SCANNER"
  [ "$status" -eq 2 ]
  [[ "$output" == *"secret scanner error"* ]]
}

@test "fails closed when staged index git grep exits with error code 2" {
  cat >"$MOCK_BIN/git" <<EOF
#!/bin/bash
if [[ "\$1" == "rev-parse" ]]; then
  printf '%s\n' "$REPO_DIR"
  exit 0
fi
for arg in "\$@"; do
  if [[ "\$arg" == "--cached" ]]; then
    exit 2
  fi
done
exit 1
EOF
  chmod +x "$MOCK_BIN/git"

  run env PATH="$MOCK_BIN:/usr/bin:/bin" /bin/bash -c 'cd "$1" && /bin/bash "$2"' _ "$REPO_DIR" "$SCANNER"
  [ "$status" -eq 2 ]
  [[ "$output" == *"staged index"* ]]
  [[ "$output" == *"secret scanner error"* ]]
}

@test "fails closed outside a git repository" {
  local outside="$TEST_ROOT/outside"
  mkdir -p "$outside"

  run /bin/bash -c 'cd "$1" && /bin/bash "$2"' _ "$outside" "$SCANNER"
  [ "$status" -ne 0 ]
  [[ "$output" == *"secret scanner error"* ]]
}
