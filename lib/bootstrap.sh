#!/usr/bin/env bash

readonly MAC_SETUP_REMOTE="https://github.com/jlipworth/mac-setup.git"
readonly HOMEBREW_INSTALL_URL="https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh"
readonly CODEX_INSTALL_URL="https://chatgpt.com/codex/install.sh"

log() { printf '[mac-bootstrap] %s\n' "$*"; }
warn() { printf '[mac-bootstrap] WARNING: %s\n' "$*" >&2; }
die() {
  printf '[mac-bootstrap] ERROR: %s\n' "$*" >&2
  printf '[mac-bootstrap] Re-run %q to resume after correcting the problem.\n' "${MB_BOOTSTRAP_PATH:-./bootstrap.sh}" >&2
  exit 1
}

is_interactive() {
  [[ "${MB_NONINTERACTIVE:-0}" != 1 && -t 0 && -t 1 ]]
}

command_exists() { command -v "$1" >/dev/null 2>&1; }

platform_os() { printf '%s\n' "${MB_TEST_OS:-$(uname -s)}"; }
platform_arch() { printf '%s\n' "${MB_TEST_ARCH:-$(uname -m)}"; }

validate_platform() {
  [[ "$(platform_os)" == Darwin ]] || die "This bootstrap supports macOS only."
  [[ "$(platform_arch)" == arm64 ]] || die "This bootstrap supports Apple silicon (arm64) only."
}

require_clt() {
  local wait_seconds="${MB_CLT_WAIT_SECONDS:-3600}"
  local started_at="$SECONDS"

  if xcode-select -p >/dev/null 2>&1; then
    log "Command Line Tools are installed."
    return
  fi

  log "Requesting the Command Line Tools installer."
  xcode-select --install >/dev/null 2>&1 || true
  [[ "$wait_seconds" =~ ^[0-9]+$ ]] || die "MB_CLT_WAIT_SECONDS must be a non-negative integer."
  log "Complete the Command Line Tools dialog; this bootstrap will continue automatically."

  while ! xcode-select -p >/dev/null 2>&1; do
    ((SECONDS - started_at < wait_seconds)) \
      || die "Command Line Tools were not installed within ${wait_seconds} seconds."
    sleep 5
  done

  log "Command Line Tools are installed."
}

download_review_and_run() (
  local name="$1" url="$2" expected_sha="$3"
  local tmp actual_sha cleanup
  tmp="$(mktemp "${TMPDIR:-/tmp}/mac-bootstrap.XXXXXX")"
  # Capture the quoted path in the trap command now. Bash 3.2 drops function
  # locals before running an EXIT trap when die exits, as it does on macOS.
  printf -v cleanup 'rm -f -- %q' "$tmp"
  # shellcheck disable=SC2064  # Expansion now is required for Bash 3.2 cleanup.
  trap "$cleanup" EXIT

  log "Downloading $name to a temporary file for verification."
  curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 "$url" --output "$tmp" \
    || die "$name download failed."

  if [[ -n "$expected_sha" ]]; then
    actual_sha="$(shasum -a 256 "$tmp" | awk '{print $1}')"
    [[ "$actual_sha" == "$expected_sha" ]] || die "$name checksum mismatch."
    log "$name checksum verified."
  else
    warn "$name checksum was not pinned; review the downloaded installer source before fleet use."
  fi

  /bin/bash "$tmp"
)

homebrew_bin() { printf '%s\n' '/opt/homebrew/bin/brew'; }
intel_homebrew_bin() { printf '%s\n' '/usr/local/bin/brew'; }

activate_homebrew() {
  local brew_bin shellenv
  brew_bin="$(homebrew_bin)"
  if [[ -x "$brew_bin" ]]; then
    shellenv="$("$brew_bin" shellenv bash)"
    eval "$shellenv"
  fi
}

require_sudo() {
  if sudo -n -v >/dev/null 2>&1; then
    return
  fi

  log "Homebrew requires administrator access; macOS may prompt for your password."
  sudo -v || die "Administrator access is required to install Homebrew."
}

install_homebrew() {
  local brew_bin intel_brew_bin
  brew_bin="$(homebrew_bin)"
  intel_brew_bin="$(intel_homebrew_bin)"

  activate_homebrew
  if [[ -x "$brew_bin" ]]; then
    log "Homebrew is installed."
    return
  fi

  if [[ -x "$intel_brew_bin" ]]; then
    warn "Intel Homebrew was detected at $intel_brew_bin; installing native Apple-silicon Homebrew at /opt/homebrew and leaving it untouched."
  elif command_exists brew; then
    warn "Non-native Homebrew was detected at $(command -v brew); installing native Apple-silicon Homebrew at /opt/homebrew and leaving it untouched."
  fi

  require_sudo
  NONINTERACTIVE=1 download_review_and_run \
    "Homebrew installer" "$HOMEBREW_INSTALL_URL" "${HOMEBREW_INSTALL_SHA256:-}"
  activate_homebrew
  [[ -x "$brew_bin" ]] || die "Homebrew installer completed but native Homebrew is not available at $brew_bin."
}

install_gh() {
  if command_exists gh; then
    log "GitHub CLI is installed."
    return
  fi
  brew install gh
  command_exists gh || die "GitHub CLI installation did not produce a gh command."
}

activate_local_bin() {
  if [[ -d "$HOME/.local/bin" && ":${PATH:-}:" != *":$HOME/.local/bin:"* ]]; then
    export PATH="$HOME/.local/bin${PATH:+:$PATH}"
  fi
}

install_codex() {
  activate_local_bin
  if command_exists codex; then
    log "Codex CLI is installed."
    return
  fi
  CODEX_NON_INTERACTIVE=1 download_review_and_run \
    "Codex installer" "$CODEX_INSTALL_URL" "${CODEX_INSTALL_SHA256:-}"
  activate_local_bin
  command_exists codex || die "Codex installer completed but codex is not available."
}

profile_path() {
  printf '%s\n' "${ZDOTDIR:-$HOME}/.zprofile"
}

ensure_profile_line() {
  local profile="$1" line="$2"
  if grep -Fqx -- "$line" "$profile" 2>/dev/null; then
    return
  fi
  if [[ -s "$profile" && -n "$(tail -c 1 "$profile")" ]]; then
    printf '\n' >>"$profile"
  fi
  printf '%s\n' "$line" >>"$profile"
}

persist_shell_path() {
  local profile
  profile="$(profile_path)"

  mkdir -p "$(dirname "$profile")"
  touch "$profile"

  ensure_profile_line "$profile" '# Added by mac-bootstrap for fresh-host command availability.'
  # These expressions must remain literal so the login shell evaluates them.
  if ! grep -Eq -- '^[^#]*/opt/homebrew/bin/brew shellenv([[:space:]]|[)"'\'']|$)' "$profile"; then
    # shellcheck disable=SC2016
    ensure_profile_line "$profile" '[[ -x /opt/homebrew/bin/brew ]] && eval "$(/opt/homebrew/bin/brew shellenv zsh)"'
  fi
  # shellcheck disable=SC2016
  ensure_profile_line "$profile" 'export PATH="$HOME/.local/bin:$PATH"'
  ensure_profile_line "$profile" 'typeset -U path PATH'

  log "Persisted Homebrew and user-local commands in $profile."
}

verify_login_shell_path() {
  local zsh_binary="${MB_ZSH_BINARY:-/bin/zsh}"
  local profile check_cmd
  profile="$(profile_path)"
  check_cmd='command -v brew >/dev/null && command -v gh >/dev/null && command -v codex >/dev/null'

  [[ -x "$zsh_binary" ]] || die "The macOS Zsh executable is missing: $zsh_binary"

  if [[ -n "${ZDOTDIR:-}" ]]; then
    env -i \
      HOME="$HOME" \
      USER="${USER:-}" \
      LOGNAME="${LOGNAME:-}" \
      ZDOTDIR="$ZDOTDIR" \
      PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
      "$zsh_binary" -lc "$check_cmd" </dev/null \
      || die "A clean Zsh login shell cannot resolve brew, gh, and codex; check $profile."
  else
    env -i \
      HOME="$HOME" \
      USER="${USER:-}" \
      LOGNAME="${LOGNAME:-}" \
      PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
      "$zsh_binary" -lc "$check_cmd" </dev/null \
      || die "A clean Zsh login shell cannot resolve brew, gh, and codex; check $profile."
  fi

  log "A clean Zsh login shell resolves brew, gh, and codex."
}

login_gh() {
  # Avoid gh's terminal UI: it can hang in remote terminals that do not answer
  # cursor-position queries. Authentication still happens in GitHub's browser
  # device flow, with the short-lived code copied to the local clipboard.
  open https://github.com/login/device || warn "Could not open the GitHub device page automatically; use the URL printed by gh."
  GH_PROMPT_DISABLED=1 gh auth login \
    --hostname github.com \
    --git-protocol https \
    --web \
    --clipboard
  configure_gh_git
}

configure_gh_git() {
  GH_PROMPT_DISABLED=1 gh auth setup-git --hostname github.com \
    || die "GitHub authentication succeeded but the Git HTTPS credential helper could not be configured."
}

authenticate_gh() {
  if gh auth status --hostname github.com >/dev/null 2>&1; then
    configure_gh_git
    log "GitHub CLI is authenticated."
    return
  fi
  is_interactive || die "GitHub authentication requires an interactive terminal. Run: GH_PROMPT_DISABLED=1 gh auth login --hostname github.com --git-protocol https --web --clipboard"
  login_gh
  gh auth status --hostname github.com >/dev/null 2>&1 || die "GitHub authentication was not completed."
}

authenticate_codex() {
  if codex login status >/dev/null 2>&1; then
    log "Codex CLI is authenticated."
    return
  fi
  is_interactive || die "Codex authentication requires an interactive terminal. Run: codex login"
  codex login
  codex login status >/dev/null 2>&1 || die "Codex authentication was not completed."
}

normalized_git_url() {
  local url="$1"
  printf '%s\n' "${url%.git}"
}

checkout_mac_setup() {
  local projects_dir="${MB_PROJECTS_DIR:-$HOME/Projects}"
  local checkout="$projects_dir/mac-setup"
  local expected_branch="${MAC_SETUP_BRANCH:-main}"
  local actual_remote actual_branch

  mkdir -p "$projects_dir"
  if [[ ! -e "$checkout" ]]; then
    gh repo clone jlipworth/mac-setup "$checkout" -- --branch "$expected_branch"
  elif [[ ! -d "$checkout/.git" ]]; then
    die "$checkout exists but is not a Git checkout; move it aside and resume."
  fi

  actual_remote="$(git -C "$checkout" remote get-url origin 2>/dev/null || true)"
  [[ "$(normalized_git_url "$actual_remote")" == "$(normalized_git_url "$MAC_SETUP_REMOTE")" ]] \
    || die "$checkout has unexpected origin: ${actual_remote:-<missing>}"

  actual_branch="$(git -C "$checkout" branch --show-current)"
  [[ "$actual_branch" == "$expected_branch" ]] \
    || die "$checkout is on branch ${actual_branch:-<detached>}; expected $expected_branch."

  make -C "$checkout" doctor-bootstrap
  MAC_SETUP_CHECKOUT="$checkout"
  export MAC_SETUP_CHECKOUT
}

print_handoff() {
  local checkout="${MAC_SETUP_CHECKOUT:-${MB_PROJECTS_DIR:-$HOME/Projects}/mac-setup}"
  cat <<EOF

Public bootstrap is complete.

Private setup checkout: $checkout

Next for an erased or freshly configured Mac:
  1. Close this Terminal window and open a new one so its login PATH is loaded.
  2. cd $(printf '%q' "$checkout")
  3. make plan HOST=<host-id>
  4. Confirm the displayed identity, workflow, capabilities, and checkpoints.
  5. Follow the private fresh-host runbook one gated action at a time.

IMPORTANT: Do not run 'make all' when the host plan reports WORKFLOW: fresh.
It is the Migration Assistant path, not the erased-host workflow.

Optional re-check:       make doctor-bootstrap
Desktop Codex handoff:   codex app
Bootstrap resume:        $(printf '%q' "${MB_BOOTSTRAP_PATH:-./bootstrap.sh}")
EOF
}

run_step() {
  local name="$1"
  shift
  log "STEP: $name"
  "$@"
}

bootstrap_main() {
  MB_BOOTSTRAP_PATH="${MB_BOOTSTRAP_PATH:-$0}"
  export MB_BOOTSTRAP_PATH
  run_step platform validate_platform
  run_step command-line-tools require_clt
  run_step homebrew install_homebrew
  run_step github-cli install_gh
  run_step codex-cli install_codex
  run_step shell-path persist_shell_path
  run_step shell-path-verification verify_login_shell_path
  run_step github-auth authenticate_gh
  run_step codex-auth authenticate_codex
  run_step private-checkout checkout_mac_setup
  run_step handoff print_handoff
}
