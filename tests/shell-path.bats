#!/usr/bin/env bats

load test_helper

setup() {
  setup_test_env
  unset ZDOTDIR MB_ZSH_BINARY
}

teardown() {
  teardown_test_env
}

mock_local_command() {
  local name="$1"
  mkdir -p "$HOME/.local/bin"
  cat >"$HOME/.local/bin/$name" <<'EOF'
#!/bin/bash
exit 0
EOF
  chmod +x "$HOME/.local/bin/$name"
}

@test "real /bin/zsh login shell resolves commands after persist_shell_path without sourcing .zshrc" {
  mock_local_command brew
  mock_local_command gh
  mock_local_command codex
  printf 'echo "should not source .zshrc" >&2\nexit 99\n' >"$HOME/.zshrc"

  run persist_shell_path
  [ "$status" -eq 0 ]

  run verify_login_shell_path
  [ "$status" -eq 0 ]
  [[ "$output" == *"clean Zsh login shell resolves"* ]]
  [[ "$output" != *"should not source .zshrc"* ]]
}

@test "real /bin/zsh login shell fails with empty profile even when inherited PATH provides commands" {
  if env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" /bin/zsh -lc 'command -v codex >/dev/null' </dev/null; then
    skip "system PATH or /etc/paths.d already provides codex"
  fi

  mock_command brew 'exit 0'
  mock_command gh 'exit 0'
  mock_command codex 'exit 0'
  : >"$HOME/.zprofile"

  command -v codex >/dev/null

  run verify_login_shell_path
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot resolve brew, gh, and codex"* ]]
  [[ "$output" == *"$HOME/.zprofile"* ]]
}

@test "persist_shell_path and real /bin/zsh verify_login_shell_path honor ZDOTDIR with spaces" {
  export ZDOTDIR="$TEST_ROOT/zsh config dir"
  mock_local_command brew
  mock_local_command gh
  mock_local_command codex

  run persist_shell_path
  [ "$status" -eq 0 ]
  [ -f "$ZDOTDIR/.zprofile" ]
  [ ! -e "$HOME/.zprofile" ]

  run persist_shell_path
  [ "$status" -eq 0 ]
  [ "$(grep -Fxc -- '[[ -x /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv zsh)"' "$ZDOTDIR/.zprofile")" -eq 1 ]
  [ "$(grep -Fxc -- 'export PATH="$HOME/.local/bin:$PATH"' "$ZDOTDIR/.zprofile")" -eq 1 ]
  [ "$(grep -Fxc -- 'typeset -U path PATH' "$ZDOTDIR/.zprofile")" -eq 1 ]

  run verify_login_shell_path
  [ "$status" -eq 0 ]
  [[ "$output" == *"clean Zsh login shell resolves"* ]]
}

@test "verify_login_shell_path failure reports the resolved ZDOTDIR profile path" {
  export ZDOTDIR="$TEST_ROOT/zsh config dir"
  mock_command zsh '
    [[ "$1" == "-lc" ]]
    [[ "$ZDOTDIR" == "'"$ZDOTDIR"'" ]]
    exit 1
  '
  export MB_ZSH_BINARY="$MOCK_BIN/zsh"

  run verify_login_shell_path
  [ "$status" -ne 0 ]
  [[ "$output" == *"$ZDOTDIR/.zprofile"* ]]
}

@test "persist_shell_path handles .zprofile without a trailing newline and stays idempotent" {
  local profile="$HOME/.zprofile"
  printf 'export EXISTING_VAR=1' >"$profile"

  run persist_shell_path
  [ "$status" -eq 0 ]

  [ "$(head -n 1 "$profile")" = "export EXISTING_VAR=1" ]
  [ "$(grep -Fxc -- 'export EXISTING_VAR=1' "$profile")" -eq 1 ]
  [ "$(grep -Fxc -- '[[ -x /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv zsh)"' "$profile")" -eq 1 ]
  [ "$(grep -Fxc -- 'export PATH="$HOME/.local/bin:$PATH"' "$profile")" -eq 1 ]
  [ "$(grep -Fxc -- 'typeset -U path PATH' "$profile")" -eq 1 ]
  [ -z "$(tail -c 1 "$profile")" ]

  local first_run
  first_run="$(cat "$profile")"

  run persist_shell_path
  [ "$status" -eq 0 ]
  [ "$(cat "$profile")" = "$first_run" ]
}

@test "persist_shell_path does not duplicate legacy v0.1.x brew shellenv" {
  local profile="$HOME/.zprofile"
  printf 'eval "$(/opt/homebrew/bin/brew shellenv)"\n' >"$profile"

  run persist_shell_path
  [ "$status" -eq 0 ]

  [ "$(grep -c '/opt/homebrew/bin/brew shellenv' "$profile")" -eq 1 ]
  [ "$(grep -Fxc -- 'eval "$(/opt/homebrew/bin/brew shellenv)"' "$profile")" -eq 1 ]
  [ "$(grep -Fxc -- 'export PATH="$HOME/.local/bin:$PATH"' "$profile")" -eq 1 ]
  [ "$(grep -Fxc -- 'typeset -U path PATH' "$profile")" -eq 1 ]
}

@test "persist_shell_path does not duplicate existing brew shellenv zsh" {
  local profile="$HOME/.zprofile"
  printf 'eval "$(/opt/homebrew/bin/brew shellenv zsh)"\n' >"$profile"

  run persist_shell_path
  [ "$status" -eq 0 ]

  [ "$(grep -c '/opt/homebrew/bin/brew shellenv' "$profile")" -eq 1 ]
  [ "$(grep -Fxc -- 'eval "$(/opt/homebrew/bin/brew shellenv zsh)"' "$profile")" -eq 1 ]
}

@test "persist_shell_path supplements commented brew shellenv and Intel /usr/local/bin/brew" {
  local profile="$HOME/.zprofile"
  cat >"$profile" <<'EOF'
# eval "$(/opt/homebrew/bin/brew shellenv)"
eval "$(/usr/local/bin/brew shellenv)"
EOF

  run persist_shell_path
  [ "$status" -eq 0 ]
  [ "$(grep -Fxc -- '[[ -x /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv zsh)"' "$profile")" -eq 1 ]

  run persist_shell_path
  [ "$status" -eq 0 ]
  [ "$(grep -Fxc -- '[[ -x /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv zsh)"' "$profile")" -eq 1 ]
}

@test "install_codex skips re-downloading when ~/.local/bin/codex already exists off PATH" {
  mock_local_command codex
  mock_command curl 'echo "should not download codex" >&2; exit 99'

  ! command -v codex >/dev/null 2>&1

  run install_codex
  [ "$status" -eq 0 ]
  [[ "$output" == *"Codex CLI is installed."* ]]
  [[ "$output" != *"should not download codex"* ]]

  activate_local_bin
  [ "$(command -v codex)" = "$HOME/.local/bin/codex" ]
  local path_after_first="$PATH"
  activate_local_bin
  [ "$PATH" = "$path_after_first" ]
}

@test "activate_homebrew runs brew shellenv bash and prefers native Homebrew over Intel brew" {
  local native_dir="$TEST_ROOT/opt/homebrew/bin"
  local native_brew="$native_dir/brew"
  local args_log="$TEST_ROOT/brew-args.log"
  mkdir -p "$native_dir"
  cat >"$native_brew" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >"$args_log"
printf 'export PATH="%s:\$PATH"\n' "$native_dir"
EOF
  chmod +x "$native_brew"

  mock_command brew 'echo "intel brew should not be activated" >&2; exit 99'

  homebrew_bin() { printf '%s\n' "$native_brew"; }

  activate_homebrew
  [ "$(cat "$args_log")" = "shellenv bash" ]
  [ "$(command -v brew)" = "$native_brew" ]
}

@test "install_homebrew warns on Intel brew, installs native Homebrew, and leaves Intel untouched" {
  export TMPDIR="$TEST_ROOT/tmp"
  mkdir -p "$TMPDIR"

  local intel_dir="$TEST_ROOT/usr/local/bin"
  local intel_brew="$intel_dir/brew"
  local native_dir="$TEST_ROOT/opt/homebrew/bin"
  local native_brew="$native_dir/brew"
  mkdir -p "$intel_dir"
  cat >"$intel_brew" <<'EOF'
#!/bin/bash
exit 0
EOF
  chmod +x "$intel_brew"
  export PATH="$intel_dir:$PATH"
  export MB_TEST_NATIVE_BREW="$native_brew"

  homebrew_bin() { printf '%s\n' "$MB_TEST_NATIVE_BREW"; }
  intel_homebrew_bin() { printf '%s\n' "$TEST_ROOT/usr/local/bin/brew"; }

  mock_command sudo 'exit 0'
  cat >"$MOCK_BIN/curl" <<'EOF'
#!/bin/bash
out="${@: -1}"
cat >"$out" <<'INSTALLER'
#!/bin/bash
mkdir -p "$(dirname "$MB_TEST_NATIVE_BREW")"
cat >"$MB_TEST_NATIVE_BREW" <<'BREW'
#!/bin/bash
[[ "$1" == "shellenv" && "$2" == "bash" ]] || exit 1
printf 'export PATH="%s:$PATH"\n' "$(dirname "$0")"
BREW
chmod +x "$MB_TEST_NATIVE_BREW"
INSTALLER
EOF
  chmod +x "$MOCK_BIN/curl"

  run install_homebrew
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING:"* ]]
  [[ "$output" == *"Intel Homebrew"* ]]
  [[ "$output" == *"/opt/homebrew"* ]]
  [ -x "$native_brew" ]
  [ -x "$intel_brew" ]
}

@test "install_homebrew fails post-install check when only Intel brew exists on PATH" {
  export TMPDIR="$TEST_ROOT/tmp"
  mkdir -p "$TMPDIR"

  local intel_dir="$TEST_ROOT/usr/local/bin"
  local intel_brew="$intel_dir/brew"
  local native_brew="$TEST_ROOT/opt/homebrew/bin/brew"
  mkdir -p "$intel_dir"
  cat >"$intel_brew" <<'EOF'
#!/bin/bash
exit 0
EOF
  chmod +x "$intel_brew"
  export PATH="$intel_dir:$PATH"
  export MB_TEST_NATIVE_BREW="$native_brew"

  homebrew_bin() { printf '%s\n' "$MB_TEST_NATIVE_BREW"; }
  intel_homebrew_bin() { printf '%s\n' "$TEST_ROOT/usr/local/bin/brew"; }

  mock_command sudo 'exit 0'
  mock_command curl 'printf "#!/bin/bash\nexit 0\n" >"${@: -1}"'

  run install_homebrew
  [ "$status" -ne 0 ]
  [[ "$output" == *"WARNING:"* ]]
  [[ "$output" == *"native Homebrew is not available"* ]]
  [[ "$output" == *"$native_brew"* ]]
}

@test "persist_shell_path and verify_login_shell_path work under macOS /bin/bash -Eeuo pipefail with unset optional vars" {
  mock_local_command brew
  mock_local_command gh
  mock_local_command codex

  run /bin/bash -Eeuo pipefail -c '
    unset ZDOTDIR USER LOGNAME
    source "$1"
    persist_shell_path
    verify_login_shell_path
  ' _ "$BATS_TEST_DIRNAME/../lib/bootstrap.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"clean Zsh login shell resolves"* ]]
}
