#!/usr/bin/env bash

readonly MAC_SETUP_REPO="jlipworth/mac-setup"
readonly MAC_SETUP_REMOTE="https://github.com/${MAC_SETUP_REPO}.git"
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

platform_os() { uname -s; }
platform_arch() { uname -m; }

is_rosetta() {
  local translated=""
  if command_exists sysctl; then
    translated="$(sysctl -in sysctl.proc_translated 2>/dev/null || true)"
  elif [[ -x /usr/sbin/sysctl ]]; then
    translated="$(/usr/sbin/sysctl -in sysctl.proc_translated 2>/dev/null || true)"
  fi
  [[ "$translated" == "1" ]]
}

resolve_bootstrap_path() {
  local path="$1"
  local dir base resolved_dir
  if [[ -f "$path" ]]; then
    dir="$(dirname -- "$path")"
    base="$(basename -- "$path")"
    if resolved_dir="$(CDPATH='' cd -- "$dir" 2>/dev/null && pwd)"; then
      if [[ "$resolved_dir" == "/" ]]; then
        printf '/%s\n' "$base"
      else
        printf '%s/%s\n' "$resolved_dir" "$base"
      fi
      return 0
    fi
  fi
  printf '%s\n' "$path"
}

resolve_dir_path() {
  local path="$1"
  local dir base suffix=""

  if [[ -z "$path" ]]; then
    printf '\n'
    return 0
  fi

  while [[ "$path" == */ && "$path" != "/" ]]; do
    path="${path%/}"
  done

  if [[ -d "$path" ]]; then
    if dir="$(CDPATH='' cd -- "$path" 2>/dev/null && pwd)"; then
      printf '%s\n' "$dir"
      return 0
    fi
  fi

  if [[ "$path" == /* ]]; then
    printf '%s\n' "$path"
    return 0
  fi

  dir="$path"
  while [[ ! -d "$dir" ]]; do
    base="$(basename -- "$dir")"
    dir="$(dirname -- "$dir")"
    if [[ -n "$suffix" ]]; then
      suffix="$base/$suffix"
    else
      suffix="$base"
    fi
    if [[ "$dir" == "/" || "$dir" == "." ]]; then
      break
    fi
  done

  if dir="$(CDPATH='' cd -- "$dir" 2>/dev/null && pwd)"; then
    if [[ -z "$suffix" ]]; then
      printf '%s\n' "$dir"
    elif [[ "$dir" == "/" ]]; then
      printf '/%s\n' "$suffix"
    else
      printf '%s/%s\n' "$dir" "$suffix"
    fi
    return 0
  fi

  printf '%s\n' "$path"
}

validate_platform() {
  local os arch bootstrap_cmd
  os="$(platform_os)" || die "Failed to determine operating system."
  arch="$(platform_arch)" || die "Failed to determine CPU architecture."

  [[ "$os" == Darwin ]] || die "This bootstrap supports macOS only."
  if [[ "$arch" == arm64 ]]; then
    return
  fi
  if [[ "$arch" == x86_64 ]] && is_rosetta; then
    printf -v bootstrap_cmd '%q' "${MB_BOOTSTRAP_PATH:-./bootstrap.sh}"
    die "This shell is running under Rosetta 2; native Apple silicon (arm64) execution is required. Re-run with 'arch -arm64 /bin/bash ${bootstrap_cmd}' or disable \"Open using Rosetta\" for your terminal app."
  fi
  die "This bootstrap supports Apple silicon (arm64) only."
}

system_git_bin() { printf '%s\n' '/usr/bin/git'; }

clt_dev_dir() {
  local dev_dir
  dev_dir="$(xcode-select -p 2>/dev/null)" || return 1
  [[ -n "$dev_dir" ]] || return 1
  printf '%s\n' "$dev_dir"
}

clt_is_usable() {
  local dev_dir="${1:-}" git_bin
  if [[ -z "$dev_dir" ]]; then
    dev_dir="$(clt_dev_dir)" || return 1
  fi
  [[ -x "$dev_dir/usr/bin/git" && -x "$dev_dir/usr/bin/make" ]] || return 1
  git_bin="$(system_git_bin)"
  [[ -x "$git_bin" ]] || return 1
  "$git_bin" --version >/dev/null 2>&1
}

require_clt() {
  local wait_seconds="${MB_CLT_WAIT_SECONDS:-3600}"
  local started_at="$SECONDS"
  local dev_dir=""

  [[ "$wait_seconds" =~ ^[0-9]+$ ]] || die "MB_CLT_WAIT_SECONDS must be a non-negative integer."
  wait_seconds=$((10#$wait_seconds))

  if dev_dir="$(clt_dev_dir)"; then
    if clt_is_usable "$dev_dir"; then
      log "Command Line Tools are installed."
      return
    fi
    die "Developer tools at $dev_dir are incomplete or unusable. Accept the Xcode license with 'sudo xcodebuild -license accept' or reset with 'sudo xcode-select --reset' (and reinstall Command Line Tools if needed)."
  fi

  is_interactive || die "Command Line Tools are not installed and require an interactive macOS session. Run 'xcode-select --install' interactively."

  log "Requesting the Command Line Tools installer."
  xcode-select --install >/dev/null 2>&1 || true
  log "Complete the Command Line Tools dialog; this bootstrap will continue automatically."

  while ! clt_is_usable; do
    ((SECONDS - started_at < wait_seconds)) \
      || die "Command Line Tools were not installed within ${wait_seconds} seconds."
    sleep 5
  done

  log "Command Line Tools are installed."
}

download_review_and_run() (
  local name="$1" url="$2" expected_sha="$3"
  local tmp actual_sha expected_sha_norm actual_sha_norm cleanup
  tmp="$(mktemp "${TMPDIR:-/tmp}/mac-bootstrap.XXXXXX")" \
    || die "Failed to create a temporary file for $name."
  # Capture the quoted path in the trap command now. Bash 3.2 drops function
  # locals before running an EXIT trap when die exits, as it does on macOS.
  printf -v cleanup 'rm -f -- %q' "$tmp"
  # shellcheck disable=SC2064  # Expansion now is required for Bash 3.2 cleanup.
  trap "$cleanup" EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP

  log "Downloading $name to a temporary file for verification."
  curl \
    --fail \
    --silent \
    --show-error \
    --location \
    --proto '=https' \
    --tlsv1.2 \
    --connect-timeout 15 \
    --max-time 300 \
    --retry 3 \
    --retry-delay 2 \
    "$url" \
    --output "$tmp" \
    || die "$name download failed."

  if [[ -n "$expected_sha" ]]; then
    actual_sha="$(shasum -a 256 "$tmp" | awk '{print $1}')" \
      || die "Failed to compute SHA-256 checksum for $name."
    expected_sha_norm="$(printf '%s' "$expected_sha" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
    actual_sha_norm="$(printf '%s' "$actual_sha" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
    [[ -n "$actual_sha_norm" && "$actual_sha_norm" == "$expected_sha_norm" ]] \
      || die "$name checksum mismatch (expected $expected_sha_norm, actual $actual_sha_norm)."
    log "$name checksum verified."
  else
    warn "$name checksum was not pinned; review the downloaded installer source before fleet use."
  fi

  /bin/bash "$tmp" || die "$name failed."
)

homebrew_bin() { printf '%s\n' '/opt/homebrew/bin/brew'; }
intel_homebrew_bin() { printf '%s\n' '/usr/local/bin/brew'; }

activate_homebrew() {
  local brew_bin shellenv
  brew_bin="$(homebrew_bin)"
  if [[ -x "$brew_bin" ]]; then
    shellenv="$("$brew_bin" shellenv bash)" \
      || die "Failed to load Homebrew shell environment from $brew_bin."
    eval "$shellenv" \
      || die "Failed to apply Homebrew shell environment from $brew_bin."
  fi
}

require_sudo() {
  if sudo -n -v >/dev/null 2>&1; then
    return
  fi

  is_interactive || die "Administrator access is required; cache credentials with 'sudo -v' or run interactively."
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
    "Homebrew installer" "$HOMEBREW_INSTALL_URL" "${HOMEBREW_INSTALL_SHA256:-}" || return
  activate_homebrew
  [[ -x "$brew_bin" ]] || die "Homebrew installer completed but native Homebrew is not available at $brew_bin."
}

install_gh() {
  if command_exists gh; then
    log "GitHub CLI is installed."
    return
  fi
  HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1 brew install gh \
    || die "Failed to install GitHub CLI with Homebrew."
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
    "Codex installer" "$CODEX_INSTALL_URL" "${CODEX_INSTALL_SHA256:-}" || return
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
    printf '\n' >>"$profile" || die "Failed to update $profile."
  fi
  printf '%s\n' "$line" >>"$profile" || die "Failed to update $profile."
}

persist_shell_path() {
  local profile
  profile="$(profile_path)"

  mkdir -p "$(dirname -- "$profile")" || die "Failed to create profile directory for $profile."
  touch "$profile" || die "Failed to create or update $profile."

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
  local profile check_cmd check_output missing_cmds
  local check_rc=0
  profile="$(profile_path)"
  # shellcheck disable=SC2016
  check_cmd='missing=""; command -v brew >/dev/null || missing="${missing:+$missing, }brew"; command -v gh >/dev/null || missing="${missing:+$missing, }gh"; command -v codex >/dev/null || missing="${missing:+$missing, }codex"; [[ -z "$missing" ]] || { printf "MB_MISSING_CMDS=%s\n" "$missing"; exit 1; }'

  [[ -x "$zsh_binary" ]] || die "The macOS Zsh executable is missing: $zsh_binary"

  if [[ -n "${ZDOTDIR:-}" ]]; then
    check_output="$(
      env -i \
        HOME="$HOME" \
        USER="${USER:-}" \
        LOGNAME="${LOGNAME:-}" \
        ZDOTDIR="$ZDOTDIR" \
        PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
        "$zsh_binary" -lc "$check_cmd" </dev/null
    )" || check_rc=$?
  else
    check_output="$(
      env -i \
        HOME="$HOME" \
        USER="${USER:-}" \
        LOGNAME="${LOGNAME:-}" \
        PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
        "$zsh_binary" -lc "$check_cmd" </dev/null
    )" || check_rc=$?
  fi

  if ((check_rc != 0)); then
    missing_cmds="$(printf '%s\n' "$check_output" | sed -n 's/^MB_MISSING_CMDS=//p' | tail -n 1)"
    if [[ -n "$missing_cmds" ]]; then
      die "A clean Zsh login shell cannot resolve ${missing_cmds}; ensure its directory is added to $profile."
    fi
    die "A clean Zsh login shell cannot resolve brew, gh, and codex; check $profile and ensure each command's directory is added to it."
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
    --clipboard \
    || die "GitHub CLI login failed."
  configure_gh_git
}

configure_gh_git() {
  GH_PROMPT_DISABLED=1 gh auth setup-git --hostname github.com \
    || die "GitHub authentication succeeded but the Git HTTPS credential helper could not be configured."
}

authenticate_gh() {
  if gh auth status --hostname github.com --active >/dev/null 2>&1; then
    configure_gh_git
    log "GitHub CLI is authenticated."
    return
  fi
  is_interactive || die "GitHub authentication requires an interactive terminal. Run: GH_PROMPT_DISABLED=1 gh auth login --hostname github.com --git-protocol https --web --clipboard (if an older gh is installed, run 'brew upgrade gh' first)"
  login_gh
  gh auth status --hostname github.com --active >/dev/null 2>&1 \
    || die "GitHub authentication was not completed (if an older gh is installed, run 'brew upgrade gh' and retry)."
}

authenticate_codex() {
  if codex login status >/dev/null 2>&1; then
    log "Codex CLI is authenticated."
    return
  fi
  is_interactive || die "Codex authentication requires an interactive terminal. Run: codex login"
  codex login || die "Codex CLI login failed."
  codex login status >/dev/null 2>&1 || die "Codex authentication was not completed."
}

normalized_git_url() {
  local url="$1"
  printf '%s\n' "${url%.git}"
}

is_expected_mac_setup_remote() {
  local actual
  actual="$(normalized_git_url "$1")"
  case "$actual" in
    "https://github.com/${MAC_SETUP_REPO}" | \
      "git@github.com:${MAC_SETUP_REPO}" | \
      "ssh://git@github.com/${MAC_SETUP_REPO}")
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

checkout_mac_setup() {
  local projects_dir checkout
  projects_dir="$(resolve_dir_path "${MB_PROJECTS_DIR:-$HOME/Projects}")"
  checkout="$projects_dir/mac-setup"
  local expected_branch="${MAC_SETUP_BRANCH:-main}"
  local actual_remote actual_branch

  mkdir -p "$projects_dir" || die "Failed to create projects directory: $projects_dir"
  if [[ -L "$checkout" && ! -e "$checkout" ]]; then
    die "$checkout is a broken symlink; remove or repair it and resume."
  elif [[ ! -e "$checkout" ]]; then
    gh repo clone "$MAC_SETUP_REMOTE" "$checkout" -- --branch "$expected_branch" \
      || die "Failed to clone $MAC_SETUP_REPO into $checkout."
  elif [[ ! -e "$checkout/.git" ]]; then
    die "$checkout exists but is not a Git checkout; move it aside and resume."
  fi

  actual_remote="$(git -C "$checkout" remote get-url origin 2>/dev/null || true)"
  is_expected_mac_setup_remote "$actual_remote" \
    || die "$checkout has unexpected origin: ${actual_remote:-<missing>}"

  actual_branch="$(git -C "$checkout" branch --show-current)" \
    || die "Failed to inspect the current Git branch in $checkout."
  [[ "$actual_branch" == "$expected_branch" ]] \
    || die "$checkout is on branch ${actual_branch:-<detached>}; expected $expected_branch."

  make -C "$checkout" doctor-bootstrap \
    || die "Bootstrap doctor checks failed in $checkout."
  MAC_SETUP_CHECKOUT="$checkout"
}

print_handoff() {
  local checkout projects_dir bootstrap_path
  if [[ -n "${MAC_SETUP_CHECKOUT:-}" ]]; then
    checkout="$(resolve_dir_path "$MAC_SETUP_CHECKOUT")"
  else
    projects_dir="$(resolve_dir_path "${MB_PROJECTS_DIR:-$HOME/Projects}")"
    checkout="$projects_dir/mac-setup"
  fi
  bootstrap_path="$(resolve_bootstrap_path "${MB_BOOTSTRAP_PATH:-./bootstrap.sh}")"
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
Bootstrap resume:        $(printf '%q' "$bootstrap_path")
EOF
}

print_usage() {
  cat <<'EOF'
Usage: bootstrap.sh [-h|--help]

Minimal, resumable bootstrap for a newly erased Apple-silicon Mac.

Options:
  -h, --help    Show this help message and exit.

Environment variables:
  MB_NONINTERACTIVE        Set to 1 to fail fast instead of prompting or waiting.
  MB_CLT_WAIT_SECONDS      Seconds to wait for Command Line Tools (default: 3600).
  MB_PROJECTS_DIR          Parent directory for mac-setup (default: $HOME/Projects).
  MAC_SETUP_BRANCH         Expected branch for mac-setup (default: main).
  HOMEBREW_INSTALL_SHA256  Optional SHA-256 digest to pin the Homebrew installer.
  CODEX_INSTALL_SHA256     Optional SHA-256 digest to pin the Codex installer.
EOF
}

run_step() {
  local name="$1"
  shift
  log "STEP: $name"
  "$@"
}

bootstrap_main() {
  if (($# > 0)); then
    case "$1" in
      -h | --help)
        if (($# > 1)); then
          shift
          MB_BOOTSTRAP_PATH="$(resolve_bootstrap_path "${MB_BOOTSTRAP_PATH:-$0}")"
          export MB_BOOTSTRAP_PATH
          die "Unknown argument: $1"
        fi
        print_usage
        return 0
        ;;
      *)
        MB_BOOTSTRAP_PATH="$(resolve_bootstrap_path "${MB_BOOTSTRAP_PATH:-$0}")"
        export MB_BOOTSTRAP_PATH
        die "Unknown argument: $1"
        ;;
    esac
  fi

  MB_BOOTSTRAP_PATH="$(resolve_bootstrap_path "${MB_BOOTSTRAP_PATH:-$0}")"
  export MB_BOOTSTRAP_PATH
  if [[ -n "${MB_PROJECTS_DIR:-}" ]]; then
    MB_PROJECTS_DIR="$(resolve_dir_path "$MB_PROJECTS_DIR")"
    export MB_PROJECTS_DIR
  fi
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
