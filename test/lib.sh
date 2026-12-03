# Test helpers. Plain bash (3.2+), no test framework to install.
# shellcheck shell=bash

PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; return 0; }

is() { # name got want
  if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "got '$2', want '$3'"; fi
}
check() { # name command... — passes if the command succeeds
  local name=$1; shift
  if "$@"; then ok "$name"; else no "$name" "failed: $*"; fi
}
check_not() { # name command... — passes if the command fails
  local name=$1; shift
  if "$@"; then no "$name" "unexpectedly succeeded: $*"; else ok "$name"; fi
}
section() { printf '\n%s\n' "$1"; }
finish() {
  printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
  [ "$FAIL" -eq 0 ]
}

# Never talk to a real ccmux: these leak in when the tests are run from inside one.
unset TMUX TMUX_PANE CCMUX_AGENT_ID CCMUX_SOCKET CCMUX_STATE_DIR CCMUX_DEBUG
export CCMUX_CONFIG=/dev/null
