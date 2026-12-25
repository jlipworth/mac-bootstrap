#!/usr/bin/env bats

load test_helper

setup() {
  setup_test_env
  unset ZDOTDIR MB_ZSH_BINARY MB_CLT_WAIT_SECONDS MAC_SETUP_BRANCH MAC_SETUP_CHECKOUT
}

teardown() {
  teardown_test_env
}

create_usable_clt_dir() {
  local dev_dir="$1"
  mkdir -p "$dev_dir/usr/bin"
  printf '#!/bin/bash\nexit 0\n' >"$dev_dir/usr/bin/git"
  printf '#!/bin/bash\nexit 0\n' >"$dev_dir/usr/bin/make"
  chmod +x "$dev_dir/usr/bin/git" "$dev_dir/usr/bin/make"
}

@test "validate_platform detects Rosetta 2 and prints native Apple silicon guidance" {
  mock_command uname '
    case "${1:-}" in
      -s) printf "Darwin\n" ;;
      -m) printf "x86_64\n" ;;
      *) printf "Darwin\n" ;;
    esac
  '
  mock_command sysctl '
    [[ "$*" == "-in sysctl.proc_translated" ]] && printf "1\n"
  '
  export MB_BOOTSTRAP_PATH="/tmp/dir with space/bootstrap.sh"

  run validate_platform
  [ "$status" -ne 0 ]
  [[ "$output" == *"Rosetta 2"* ]]
  [[ "$output" == *"Apple silicon"* ]]
  [[ "$output" == *"arch -arm64"* ]]
  [[ "$output" == *"Open using Rosetta"* ]]
  [[ "$output" == *"Re-run"* ]]
}

@test "bootstrap_main --help and -h print usage without platform checks or side effects" {
  mock_command uname 'printf "Linux\n"'
  local projects="$TEST_ROOT/should-not-be-created"
  export MB_PROJECTS_DIR="$projects"

  run bootstrap_main --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
  [[ "$output" == *"MB_NONINTERACTIVE"* ]]
  [[ "$output" == *"MB_CLT_WAIT_SECONDS"* ]]
  [[ "$output" == *"MB_PROJECTS_DIR"* ]]
  [[ "$output" == *"MAC_SETUP_BRANCH"* ]]
  [ ! -e "$projects" ]
  [ ! -e "$HOME/.zprofile" ]

  run bootstrap_main -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
  [ ! -e "$projects" ]
}

@test "bootstrap_main fails fast on unknown CLI arguments" {
  run bootstrap_main --unknown-flag
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unknown argument: --unknown-flag"* ]]
  [[ "$output" == *"Re-run"* ]]

  run bootstrap_main --help --extra
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unknown argument: --extra"* ]]
}

@test "relative MB_BOOTSTRAP_PATH and MB_PROJECTS_DIR resolve cleanly even with CDPATH set" {
  local work_dir="$TEST_ROOT/work"
  local decoy_dir="$TEST_ROOT/cdpath-decoy"
  mkdir -p "$work_dir/scripts" "$work_dir/existing-projects" "$decoy_dir/scripts" "$decoy_dir/existing-projects" "$decoy_dir/new-projects"
  printf '#!/usr/bin/env bash\n' >"$work_dir/scripts/bootstrap.sh"
  chmod +x "$work_dir/scripts/bootstrap.sh"

  run /bin/bash -Eeuo pipefail -c '
    source "$1"
    export CDPATH="$2"
    cd "$3"
    bs="$(resolve_bootstrap_path "scripts/bootstrap.sh")"
    existing="$(resolve_dir_path "existing-projects")"
    missing="$(resolve_dir_path "new-projects/nested")"
    printf "BS=%s\nEXISTING=%s\nMISSING=%s\n" "$bs" "$existing" "$missing"
  ' _ "$BATS_TEST_DIRNAME/../lib/bootstrap.sh" "$decoy_dir" "$work_dir"

  [ "$status" -eq 0 ]
  [[ "$output" == *"BS=$work_dir/scripts/bootstrap.sh"* ]]
  [[ "$output" == *"EXISTING=$work_dir/existing-projects"* ]]
  [[ "$output" == *"MISSING=$work_dir/new-projects/nested"* ]]
  [[ "$output" != *"$decoy_dir"* ]]
}

@test "require_clt rejects invalid MB_CLT_WAIT_SECONDS before invoking xcode-select --install" {
  is_interactive() { return 0; }
  local marker="$TEST_ROOT/install-called"
  export MB_TEST_INSTALL_MARKER="$marker"
  mock_command xcode-select '
    if [[ "$1" == "--install" ]]; then
      touch "$MB_TEST_INSTALL_MARKER"
    fi
    exit 1
  '

  export MB_CLT_WAIT_SECONDS="not-a-number"
  run require_clt
  [ "$status" -ne 0 ]
  [[ "$output" == *"MB_CLT_WAIT_SECONDS must be a non-negative integer"* ]]
  [ ! -e "$marker" ]

  export MB_CLT_WAIT_SECONDS="-5"
  run require_clt
  [ "$status" -ne 0 ]
  [[ "$output" == *"MB_CLT_WAIT_SECONDS must be a non-negative integer"* ]]
  [ ! -e "$marker" ]
}

@test "require_clt parses leading-zero MB_CLT_WAIT_SECONDS in base 10 under Bash 3.2" {
  mock_command xcode-select 'exit 1'

  run /bin/bash -Eeuo pipefail -c '
    source "$1"
    is_interactive() { return 0; }
    sleep() { SECONDS=$((SECONDS + 4)); }
    MB_CLT_WAIT_SECONDS=08 require_clt
  ' _ "$BATS_TEST_DIRNAME/../lib/bootstrap.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"within 8 seconds"* ]]
  [[ "$output" != *"value too great for base"* ]]

  run /bin/bash -Eeuo pipefail -c '
    source "$1"
    is_interactive() { return 0; }
    sleep() { SECONDS=$((SECONDS + 4)); }
    MB_CLT_WAIT_SECONDS=010 require_clt
  ' _ "$BATS_TEST_DIRNAME/../lib/bootstrap.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"within 10 seconds"* ]]
}

@test "require_clt fails fast when non-interactive and CLT is absent" {
  local marker="$TEST_ROOT/install-called"
  export MB_TEST_INSTALL_MARKER="$marker"
  mock_command xcode-select '
    if [[ "$1" == "--install" ]]; then
      touch "$MB_TEST_INSTALL_MARKER"
    fi
    exit 1
  '

  run require_clt
  [ "$status" -ne 0 ]
  [[ "$output" == *"interactive"* ]]
  [ ! -e "$marker" ]
}

@test "require_clt fails immediately on pre-existing broken developer dir without polling" {
  is_interactive() { return 0; }
  local dev_dir="$TEST_ROOT/broken-clt"
  local install_marker="$TEST_ROOT/install-called"
  local git_marker="$TEST_ROOT/git-called"
  mkdir -p "$dev_dir/usr/bin"
  export MB_TEST_CLT_DIR="$dev_dir"
  export MB_TEST_INSTALL_MARKER="$install_marker"
  export MB_TEST_GIT_MARKER="$git_marker"

  mock_command xcode-select '
    if [[ "$1" == "-p" ]]; then
      printf "%s\n" "$MB_TEST_CLT_DIR"
      exit 0
    fi
    if [[ "$1" == "--install" ]]; then
      touch "$MB_TEST_INSTALL_MARKER"
    fi
    exit 1
  '

  # Missing git/make: system_git_bin must not be invoked (avoids macOS GUI popup).
  printf '#!/bin/bash\ntouch "$MB_TEST_GIT_MARKER"\nexit 0\n' >"$TEST_ROOT/system-git"
  chmod +x "$TEST_ROOT/system-git"
  system_git_bin() { printf '%s\n' "$TEST_ROOT/system-git"; }

  run require_clt
  [ "$status" -ne 0 ]
  [[ "$output" == *"incomplete or unusable"* ]]
  [[ "$output" == *"xcodebuild -license accept"* ]]
  [[ "$output" == *"xcode-select --reset"* ]]
  [ ! -e "$install_marker" ]
  [ ! -e "$git_marker" ]

  # Present git/make, but system_git_bin --version fails (e.g., unaccepted Xcode license).
  create_usable_clt_dir "$dev_dir"
  printf '#!/bin/bash\nexit 69\n' >"$TEST_ROOT/system-git"
  chmod +x "$TEST_ROOT/system-git"

  run require_clt
  [ "$status" -ne 0 ]
  [[ "$output" == *"incomplete or unusable"* ]]
  [[ "$output" == *"xcodebuild -license accept"* ]]
  [ ! -e "$install_marker" ]
}

@test "require_sudo fails fast when non-interactive without calling sudo -v" {
  local prompt_marker="$TEST_ROOT/sudo-prompted"
  export MB_TEST_SUDO_PROMPT="$prompt_marker"
  mock_command sudo '
    if [[ "$*" == "-n -v" ]]; then
      exit 1
    fi
    touch "$MB_TEST_SUDO_PROMPT"
    exit 0
  '

  run require_sudo
  [ "$status" -ne 0 ]
  [[ "$output" == *"Administrator access is required"* ]]
  [[ "$output" == *"sudo -v"* ]]
  [ ! -e "$prompt_marker" ]
}

@test "download_review_and_run passes bounded curl flags, accepts uppercase SHA-256, and reports digests on mismatch" {
  local payload='printf "installer-ran\n"'
  local upper_sha
  local curl_args_log="$TEST_ROOT/curl-args.log"
  upper_sha="$(printf '%s' "$payload" | shasum -a 256 | awk '{print $1}' | LC_ALL=C tr '[:lower:]' '[:upper:]')"
  export MB_TEST_PAYLOAD="$payload"
  export MB_TEST_CURL_LOG="$curl_args_log"
  mock_command curl '
    printf "%s\n" "$*" >"$MB_TEST_CURL_LOG"
    printf "%s" "$MB_TEST_PAYLOAD" > "${@: -1}"
  '

  run /bin/bash -Eeuo pipefail -c '
    source "$1"
    download_review_and_run test-installer https://example.invalid/install.sh "$2"
  ' _ "$BATS_TEST_DIRNAME/../lib/bootstrap.sh" "$upper_sha"
  [ "$status" -eq 0 ]
  [[ "$output" == *"checksum verified"* ]]
  [[ "$output" == *"installer-ran"* ]]
  [[ "$(cat "$curl_args_log")" == *"--connect-timeout 15"* ]]
  [[ "$(cat "$curl_args_log")" == *"--max-time 300"* ]]
  [[ "$(cat "$curl_args_log")" == *"--retry 3"* ]]
  [[ "$(cat "$curl_args_log")" == *"--retry-delay 2"* ]]
  [ -z "$(find "$TMPDIR" -type f -name 'mac-bootstrap.*' -print -quit)" ]

  local lower_actual
  lower_actual="$(printf '%s' "$upper_sha" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  run /bin/bash -Eeuo pipefail -c '
    source "$1"
    download_review_and_run test-installer https://example.invalid/install.sh "DEADBEEF"
  ' _ "$BATS_TEST_DIRNAME/../lib/bootstrap.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch"* ]]
  [[ "$output" == *"deadbeef"* ]]
  [[ "$output" == *"$lower_actual"* ]]
  [[ "$output" != *"installer-ran"* ]]
  [ -z "$(find "$TMPDIR" -type f -name 'mac-bootstrap.*' -print -quit)" ]
}

@test "download_review_and_run cleans up temp file and exits 143 on SIGTERM without executing installer" {
  mock_command curl '
    printf "echo SHOULD-NOT-RUN\n" > "${@: -1}"
    kill -TERM "$PPID"
  '

  run /bin/bash -Eeuo pipefail -c '
    source "$1"
    download_review_and_run test-installer https://example.invalid/install.sh ""
  ' _ "$BATS_TEST_DIRNAME/../lib/bootstrap.sh"
  [ "$status" -eq 143 ]
  [[ "$output" != *"SHOULD-NOT-RUN"* ]]
  [ -z "$(find "$TMPDIR" -type f -name 'mac-bootstrap.*' -print -quit)" ]
}

@test "install_homebrew prints one error banner and cleans up when installer fails" {
  local native_brew="$TEST_ROOT/opt/homebrew/bin/brew"
  export MB_TEST_NATIVE_BREW="$native_brew"
  homebrew_bin() { printf '%s\n' "$MB_TEST_NATIVE_BREW"; }
  intel_homebrew_bin() { printf '%s\n' "$TEST_ROOT/usr/local/bin/brew"; }
  mock_command sudo 'exit 0'
  mock_command curl 'printf "exit 7\n" > "${@: -1}"'

  run install_homebrew
  [ "$status" -eq 1 ]
  [[ "$output" == *"Homebrew installer failed."* ]]
  [ "$(printf '%s\n' "$output" | grep -c '\[mac-bootstrap\] ERROR:')" -eq 1 ]
  [ -z "$(find "$TMPDIR" -type f -name 'mac-bootstrap.*' -print -quit)" ]
}

@test "install_gh sets Homebrew no-cleanup/no-hints env vars and dies cleanly on failure" {
  local env_log="$TEST_ROOT/brew-env.log"
  export MB_TEST_ENV_LOG="$env_log"
  mock_command brew '
    printf "CLEANUP=%s HINTS=%s ARGS=%s\n" "${HOMEBREW_NO_INSTALL_CLEANUP:-}" "${HOMEBREW_NO_ENV_HINTS:-}" "$*" >"$MB_TEST_ENV_LOG"
    exit 1
  '

  run /bin/bash -Eeuo pipefail -c '
    source "$1"
    install_gh
  ' _ "$BATS_TEST_DIRNAME/../lib/bootstrap.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Failed to install GitHub CLI"* ]]
  [[ "$output" == *"Re-run"* ]]
  [ "$(cat "$env_log")" = "CLEANUP=1 HINTS=1 ARGS=install gh" ]
}

@test "authenticate_gh requires --active and suggests brew upgrade gh when post-login check fails" {
  is_interactive() { return 0; }
  mock_command open 'exit 0'
  mock_command gh '
    if [[ "$1" == "auth" && "$2" == "status" ]]; then
      [[ "$*" == "auth status --hostname github.com --active" ]] || exit 99
      exit 1
    fi
    exit 0
  '

  run authenticate_gh
  [ "$status" -ne 0 ]
  [[ "$output" == *"brew upgrade gh"* ]]
  [[ "$output" == *"Re-run"* ]]
}

@test "checkout_mac_setup clones with HTTPS remote and does not export MAC_SETUP_CHECKOUT" {
  local args_log="$TEST_ROOT/gh-clone-args.log"
  export MB_TEST_CLONE_LOG="$args_log"
  mock_command gh '
    printf "%s\n" "$*" >"$MB_TEST_CLONE_LOG"
    [[ "$1" == "repo" && "$2" == "clone" ]] || exit 1
    remote="$3"
    dest="$4"
    mkdir -p "$dest"
    git -C "$dest" init -q -b main
    git -C "$dest" remote add origin "$remote"
    printf "doctor-bootstrap:\n\t@echo doctor-ok\n" >"$dest/Makefile"
  '

  run /bin/bash -Eeuo pipefail -c '
    source "$1"
    checkout_mac_setup
    printf "VAR=%s\n" "$MAC_SETUP_CHECKOUT"
    if env | grep -q "^MAC_SETUP_CHECKOUT="; then
      printf "EXPORTED=yes\n"
    else
      printf "EXPORTED=no\n"
    fi
  ' _ "$BATS_TEST_DIRNAME/../lib/bootstrap.sh"

  [ "$status" -eq 0 ]
  [ "$(cat "$args_log")" = "repo clone https://github.com/jlipworth/mac-setup.git $MB_PROJECTS_DIR/mac-setup -- --branch main" ]
  [[ "$output" == *"doctor-ok"* ]]
  [[ "$output" == *"VAR=$MB_PROJECTS_DIR/mac-setup"* ]]
  [[ "$output" == *"EXPORTED=no"* ]]
}

@test "checkout_mac_setup rejects broken symlinks without deleting them" {
  local checkout="$MB_PROJECTS_DIR/mac-setup"
  ln -s "$TEST_ROOT/does-not-exist" "$checkout"

  run checkout_mac_setup
  [ "$status" -ne 0 ]
  [[ "$output" == *"broken symlink"* ]]
  [ -L "$checkout" ]
}

@test "checkout_mac_setup accepts Git worktrees with a .git file" {
  local bare_parent="$TEST_ROOT/primary-repo"
  local checkout="$MB_PROJECTS_DIR/mac-setup"
  mkdir -p "$bare_parent"
  git -C "$bare_parent" init -q -b scratch
  git -C "$bare_parent" remote add origin "$MAC_SETUP_REMOTE"
  printf 'doctor-bootstrap:\n\t@echo worktree-doctor-ok\n' >"$bare_parent/Makefile"
  git -C "$bare_parent" add Makefile
  git -C "$bare_parent" -c user.name=Test -c user.email=test@example.invalid commit -q -m "init"
  git -C "$bare_parent" worktree add -q -b main "$checkout"

  [ -f "$checkout/.git" ]
  run checkout_mac_setup
  [ "$status" -eq 0 ]
  [[ "$output" == *"worktree-doctor-ok"* ]]
}

@test "checkout_mac_setup accepts exact SSH origins for jlipworth/mac-setup and rejects other SSH repos" {
  local checkout="$MB_PROJECTS_DIR/mac-setup"
  mkdir -p "$checkout"
  git -C "$checkout" init -q -b main
  git -C "$checkout" remote add origin "$MAC_SETUP_REMOTE"
  printf 'doctor-bootstrap:\n\t@echo ssh-doctor-ok\n' >"$checkout/Makefile"

  local url
  for url in \
    "git@github.com:jlipworth/mac-setup" \
    "git@github.com:jlipworth/mac-setup.git" \
    "ssh://git@github.com/jlipworth/mac-setup" \
    "ssh://git@github.com/jlipworth/mac-setup.git"; do
    git -C "$checkout" remote set-url origin "$url"
    run checkout_mac_setup
    [ "$status" -eq 0 ]
    [[ "$output" == *"ssh-doctor-ok"* ]]
  done

  git -C "$checkout" remote set-url origin "git@github.com:other-owner/mac-setup.git"
  run checkout_mac_setup
  [ "$status" -ne 0 ]
  [[ "$output" == *"unexpected origin"* ]]
}

@test "run_step preserves set -Eeuo pipefail and per-command die prints resume guidance" {
  local checkout="$MB_PROJECTS_DIR/mac-setup"
  mkdir -p "$checkout"
  git -C "$checkout" init -q -b main
  git -C "$checkout" remote add origin "$MAC_SETUP_REMOTE"
  printf 'doctor-bootstrap:\n\t@exit 2\n' >"$checkout/Makefile"

  run /bin/bash -Eeuo pipefail -c '
    source "$1"
    run_step private-checkout checkout_mac_setup
    echo "SHOULD-NOT-CONTINUE"
  ' _ "$BATS_TEST_DIRNAME/../lib/bootstrap.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Bootstrap doctor checks failed"* ]]
  [[ "$output" == *"Re-run"* ]]
  [[ "$output" != *"SHOULD-NOT-CONTINUE"* ]]

  # Verify errexit remains active inside run_step (never wrapped in || die).
  run /bin/bash -Eeuo pipefail -c '
    source "$1"
    failing_step() {
      false
      echo "ERREXIT-DISABLED"
    }
    run_step check-errexit failing_step
  ' _ "$BATS_TEST_DIRNAME/../lib/bootstrap.sh"
  [ "$status" -ne 0 ]
  [[ "$output" != *"ERREXIT-DISABLED"* ]]
}

@test "end-to-end bootstrap_main succeeds under /bin/bash -Eeuo pipefail using seams and relative paths" {
  local work_dir="$TEST_ROOT/run-dir"
  local decoy_dir="$TEST_ROOT/cdpath-decoy"
  local clt_dir="$TEST_ROOT/clt"
  local native_brew_dir="$TEST_ROOT/opt/homebrew/bin"
  local native_brew="$native_brew_dir/brew"
  mkdir -p "$work_dir" "$decoy_dir/rel-projects" "$native_brew_dir" "$HOME/.local/bin"

  printf '#!/usr/bin/env bash\n' >"$work_dir/bootstrap.sh"
  chmod +x "$work_dir/bootstrap.sh"
  create_usable_clt_dir "$clt_dir"

  cat >"$native_brew" <<EOF
#!/bin/bash
if [[ "\$1" == "shellenv" && "\$2" == "bash" ]]; then
  printf 'export PATH="%s:\$PATH"\n' "$native_brew_dir"
  exit 0
fi
if [[ "\$1" == "install" && "\$2" == "gh" ]]; then
  [[ "\${HOMEBREW_NO_INSTALL_CLEANUP:-}" == "1" ]] || exit 1
  [[ "\${HOMEBREW_NO_ENV_HINTS:-}" == "1" ]] || exit 1
  cat >"$native_brew_dir/gh" <<'GH'
#!/bin/bash
case "\$*" in
  "auth status --hostname github.com --active") exit 0 ;;
  "auth setup-git --hostname github.com") exit 0 ;;
esac
if [[ "\$1" == "repo" && "\$2" == "clone" ]]; then
  remote="\$3"
  dest="\$4"
  mkdir -p "\$dest"
  git -C "\$dest" init -q -b main
  git -C "\$dest" remote add origin "\$remote"
  printf 'doctor-bootstrap:\n\t@echo e2e-doctor-ok\n' >"\$dest/Makefile"
  exit 0
fi
exit 1
GH
  chmod +x "$native_brew_dir/gh"
  exit 0
fi
exit 1
EOF
  chmod +x "$native_brew"

  cat >"$HOME/.local/bin/codex" <<'EOF'
#!/bin/bash
[[ "$*" == "login status" ]]
EOF
  chmod +x "$HOME/.local/bin/codex"

  mock_command uname '
    case "${1:-}" in
      -s) printf "Darwin\n" ;;
      -m) printf "arm64\n" ;;
      *) printf "Darwin\n" ;;
    esac
  '
  export MB_TEST_CLT_DIR="$clt_dir"
  mock_command xcode-select '[[ "$1" == "-p" ]] && printf "%s\n" "$MB_TEST_CLT_DIR"'
  mock_command zsh '
    [[ "$1" == "-lc" ]]
    [[ "$2" == *"command -v brew"* ]]
    [[ "$2" == *"command -v gh"* ]]
    [[ "$2" == *"command -v codex"* ]]
  '

  run /bin/bash -Eeuo pipefail -c '
    lib_path="$1"
    decoy_dir="$2"
    native_brew="$3"
    clt_dir="$4"
    work_dir="$5"
    source "$lib_path"
    export CDPATH="$decoy_dir"
    export MB_ZSH_BINARY="$MOCK_BIN/zsh"
    export MB_BOOTSTRAP_PATH="./bootstrap.sh"
    export MB_PROJECTS_DIR="rel-projects"
    homebrew_bin() { printf "%s\n" "$native_brew"; }
    system_git_bin() { printf "%s\n" "$clt_dir/usr/bin/git"; }
    cd "$work_dir"
    bootstrap_main
  ' _ "$BATS_TEST_DIRNAME/../lib/bootstrap.sh" "$decoy_dir" "$native_brew" "$clt_dir" "$work_dir"

  [ "$status" -eq 0 ]
  [[ "$output" == *"e2e-doctor-ok"* ]]
  [[ "$output" == *"Private setup checkout: $work_dir/rel-projects/mac-setup"* ]]
  [[ "$output" == *"Bootstrap resume:"*"$work_dir/bootstrap.sh"* ]]
  [[ "$output" != *"$decoy_dir"* ]]
  [ -f "$HOME/.zprofile" ]
  [ -x "$native_brew_dir/gh" ]
}
