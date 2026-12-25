setup_test_env() {
  TEST_ROOT="$(mktemp -d "${BATS_TEST_TMPDIR}/mac-bootstrap.XXXXXX")"
  MOCK_BIN="$TEST_ROOT/bin"
  mkdir -p "$MOCK_BIN" "$TEST_ROOT/home" "$TEST_ROOT/projects" "$TEST_ROOT/tmp"
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR \
    GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX \
    HOMEBREW_INSTALL_SHA256 CODEX_INSTALL_SHA256 MAC_SETUP_BRANCH \
    MB_CLT_WAIT_SECONDS MB_ZSH_BINARY MB_BOOTSTRAP_PATH ZDOTDIR CDPATH
  export TEST_ROOT MOCK_BIN
  export HOME="$TEST_ROOT/home"
  export TMPDIR="$TEST_ROOT/tmp"
  export MB_PROJECTS_DIR="$TEST_ROOT/projects"
  export MB_NONINTERACTIVE=1
  export PATH="$MOCK_BIN:/usr/bin:/bin:/usr/sbin:/sbin"
  mock_command sudo 'echo "unexpected sudo call in test: $*" >&2; exit 99'
  mock_command curl 'echo "unexpected curl call in test: $*" >&2; exit 99'
  # shellcheck source=lib/bootstrap.sh
  source "$BATS_TEST_DIRNAME/../lib/bootstrap.sh"
}

teardown_test_env() {
  rm -rf "$TEST_ROOT"
}

mock_command() {
  local name="$1"
  shift
  cat >"$MOCK_BIN/$name" <<EOF
#!/bin/bash
$*
EOF
  chmod +x "$MOCK_BIN/$name"
}
