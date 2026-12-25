#!/usr/bin/env bash
set -Eeuo pipefail

if ! command -v git >/dev/null 2>&1; then
  echo "secret scanner error: git is required" >&2
  exit 1
fi

rc=0
repo_root="$(git rev-parse --show-toplevel)" || rc=$?
if ((rc != 0)); then
  echo "secret scanner error: failed to locate git repository root (git exited $rc)" >&2
  exit "$rc"
fi
if [[ -z "$repo_root" ]]; then
  echo "secret scanner error: git returned an empty repository root" >&2
  exit 1
fi

cd "$repo_root"

# Portable ERE patterns (avoid \b and \<, which silently fail on macOS git grep -E).
# Every pattern is passed via -e so leading hyphens are never parsed as options.
case_sensitive_args=(
  -e '-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY( BLOCK)?-----'
  -e '(^|[^A-Za-z0-9_])(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})'
  -e '(^|[^A-Za-z0-9_])(sk-(proj|svcacct|admin|ant)-[A-Za-z0-9_-]{16,}|sk-[A-Za-z0-9]{32,}|A(KIA|SIA)[0-9A-Z]{16}([^A-Za-z0-9]|$))'
  -e '(^|[^A-Za-z0-9])[A-Z0-9]{4}(-[A-Z0-9]{4}){5}([^A-Za-z0-9]|$)'
)

case_insensitive_args=(
  -e '(^|[^A-Za-z0-9])recovery_key["'\'']?[[:space:]]*[=:][[:space:]]*([^[:space:]"'\'']|"[[:space:]]*[^"[:space:]]|'\''[[:space:]]*[^'\''[:space:]])'
)

found=0
matches=()

add_match() {
  local entry="$1"
  local existing
  if ((${#matches[@]} > 0)); then
    for existing in "${matches[@]}"; do
      if [[ "$existing" == "$entry" ]]; then
        return 0
      fi
    done
  fi
  matches+=("$entry")
}

scan_git_grep() {
  local scope="$1"
  shift
  local output=""
  local grep_rc=0
  local file

  # Omit -I so binary tracked files are scanned natively; use -l so values are never printed.
  output="$(LC_ALL=C GIT_PAGER=cat git grep --no-color -l -E "$@" --)" || grep_rc=$?
  case "$grep_rc" in
    0)
      found=1
      while IFS= read -r file; do
        if [[ -n "$file" ]]; then
          add_match "$scope: $file"
        fi
      done <<<"$output"
      ;;
    1) ;;
    *)
      echo "secret scanner error ($scope): git grep exited $grep_rc" >&2
      exit "$grep_rc"
      ;;
  esac
}

scan_git_grep "working tree" "${case_sensitive_args[@]}"
scan_git_grep "working tree" -i "${case_insensitive_args[@]}"
scan_git_grep "staged index" --cached "${case_sensitive_args[@]}"
scan_git_grep "staged index" --cached -i "${case_insensitive_args[@]}"

if ((found != 0)); then
  echo "prohibited secret-shaped content found:" >&2
  if ((${#matches[@]} > 0)); then
    printf '  %s\n' "${matches[@]}" >&2
  fi
  exit 1
fi

echo "tracked content passed the repository secret-shape scan"
