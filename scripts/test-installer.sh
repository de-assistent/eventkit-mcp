#!/bin/bash
# Tests the eventkit-mcp command (support/eventkit-mcp) without touching this Mac: each case runs it
# in a temporary HOME with a fake app bundle, and with stubs for every command that would reach
# launchd, the network, the app or the system (launchctl, curl, lsof, open, sudo, sleep, sw_vers,
# plutil, pkgutil, tccutil) first on PATH. The stubs keep their state in files in the case's folder.
#
#   scripts/test-installer.sh
#
# Needs only macOS (bash 3.2, /usr/bin/plutil). Refuses to run when a stub would not be the one
# found on PATH, so the real launchctl is never called.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO/support/eventkit-mcp"
LABEL="nl.de-assistent.eventkit-mcp"
STUBBED="launchctl curl lsof open sudo sleep sw_vers plutil pkgutil tccutil"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/eventkit-mcp-installer.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
STUBS="$WORK/stubs"
mkdir -p "$STUBS"
TEST_PATH="$STUBS:/usr/bin:/bin:/usr/sbin:/sbin"

# --- Stubs ----------------------------------------------------------------------------------
# Every call is appended to $STUB_STATE/calls. A service counts as loaded while
# $STUB_STATE/loaded/<label> exists; it holds the pid. A label in $STUB_STATE/bootstrap-fails
# cannot be started.

stub() {
  printf '#!/bin/bash\nset -euo pipefail\nstate="${STUB_STATE:?no STUB_STATE}"\n%s\n' "$2" > "$STUBS/$1"
  chmod +x "$STUBS/$1"
}

stub launchctl '
echo "launchctl $*" >> "$state/calls"
mkdir -p "$state/loaded"
case "$1" in
  print)
    label="${2##*/}"
    [ -f "$state/loaded/$label" ] || exit 113
    printf "%s = {\n\tstate = running\n\tpid = %s\n}\n" "$2" "$(cat "$state/loaded/$label")" ;;
  bootout)
    label="${2##*/}"
    [ -f "$state/loaded/$label" ] || exit 3
    rm -f "$state/loaded/$label" ;;
  bootstrap)
    plist="$3"
    /usr/bin/plutil -lint -s "$plist" || { echo "launchctl stub: $plist is not a valid plist" >&2; exit 5; }
    label="$(/usr/bin/plutil -extract Label raw -o - "$plist")"
    [ "$(cat "$state/bootstrap-fails" 2>/dev/null)" != "$label" ] || exit 5
    program="$(/usr/bin/plutil -extract ProgramArguments.0 raw -o - "$plist")"
    [ -x "$program" ] || { echo "launchctl stub: no program $program" >&2; exit 2; }
    [ ! -f "$state/loaded/$label" ] || exit 37
    echo 4242 > "$state/loaded/$label" ;;
  *) echo "launchctl stub: unexpected $*" >&2; exit 64 ;;
esac'

# /health: answers while the new service is loaded, as $STUB_STATE/health says: ok (default),
# noconfig (config.json does not load), busy (a call to the store runs too long: 503 with the
# JSON-RPC error the server sends, see Sources/EventKitMCPCore/App.swift) or down.
stub curl '
echo "curl $*" >> "$state/calls"
mode="$(cat "$state/health" 2>/dev/null || echo ok)"
[ -f "$state/loaded/nl.de-assistent.eventkit-mcp" ] && [ "$mode" != down ] || exit 7
if [ "$mode" = busy ]; then
  # Like curl: -f turns an HTTP error into exit 22 without a body.
  case " $* " in *" -f"*) exit 22 ;; esac
  case " $* " in *" -i "*) printf "HTTP/1.1 503 Service Unavailable\r\nContent-Type: application/json\r\nServer: eventkit-mcp/0.7.1\r\n\r\n" ;; esac
  printf "%s" "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32603,\"message\":\"Internal error: A call to Calendar or Reminders has been running for 61.5 seconds\"},\"id\":null}"
  exit 0
fi
case " $* " in *" -i "*) printf "HTTP/1.1 200 OK\r\nServer: eventkit-mcp/0.7.1\r\nContent-Type: text/plain\r\n\r\n" ;; esac
if [ "$mode" = noconfig ]; then printf "ok\nconfig: not loaded\n"; else printf "ok\nconfig: ok\n"; fi'

# Listening is the new service, by its pid, while it answers.
stub lsof '
echo "lsof $*" >> "$state/calls"
pid=""
while [ $# -gt 0 ]; do [ "$1" = -p ] && pid="$2"; shift; done
mode="$(cat "$state/health" 2>/dev/null || echo ok)"
[ "$mode" != down ] && [ -n "$pid" ] && [ "$pid" = "$(cat "$state/loaded/nl.de-assistent.eventkit-mcp" 2>/dev/null)" ]'

# `open -W -n --stdout F --stderr F <app> --args access|check` prints what the app would. The
# arguments are also logged one by one, each in [ ], as "open args: [..][..]". `--args settings`
# is the window: it writes $STUB_STATE/settings-config as config.json when that file exists, as
# adding a person there does, and otherwise is closed without one.
stub open '
echo "open $*" >> "$state/calls"
echo "open args: $(printf "[%s]" "$@")" >> "$state/calls"
out=/dev/null app="" command=""
while [ $# -gt 0 ]; do
  case "$1" in
    --stdout) out="$2"; shift ;;
    --stderr) shift ;;
    --args) command="${2:-}"; break ;;
    -*) ;;
    *) app="$1" ;;
  esac
  shift
done
[ -d "$app" ] || { echo "open stub: no app $app" >&2; exit 1; }
case "$command" in
  access) echo "${ACCESS_LINE:-ACCESS OK}" > "$out" ;;
  check) echo "CHECK OK" > "$out" ;;
  settings)
    if [ -f "$state/settings-config" ]; then
      mkdir -p "$HOME/Library/Application Support/eventkit-mcp"
      cp "$state/settings-config" "$HOME/Library/Application Support/eventkit-mcp/config.json"
    fi ;;
esac'

# sudo is only for `uninstall --force`, and only in a case that allows it ($STUB_STATE/sudo-ok);
# anywhere else it fails. It removes nothing outside the folder of the case, whatever it is asked.
stub sudo '
echo "sudo $*" >> "$state/calls"
[ -f "$state/sudo-ok" ] || { echo "sudo stub: this case does not allow sudo" >&2; exit 1; }
base="$(dirname "$state")"
case "${1:-}" in
  rm)
    [ "${2:-}" = "-rf" ] || { echo "sudo stub: unexpected rm $*" >&2; exit 1; }
    shift 2
    for path in "$@"; do
      case "$path" in
        "$base"/*) ;;
        *) echo "sudo stub: refusing to remove $path, outside the case" >&2; exit 1 ;;
      esac
    done
    /bin/rm -rf "$@" ;;
  pkgutil) shift; pkgutil "$@" ;;
  *) echo "sudo stub: unexpected sudo $*" >&2; exit 1 ;;
esac'
# The receipt of the .pkg is there while $STUB_STATE/receipt exists.
stub pkgutil '
echo "pkgutil $*" >> "$state/calls"
case "${1:-}" in
  --pkg-info) [ -f "$state/receipt" ] ;;
  --forget) rm -f "$state/receipt" ;;
  *) echo "pkgutil stub: unexpected pkgutil $*" >&2; exit 1 ;;
esac'
stub tccutil 'echo "tccutil $*" >> "$state/calls"'
stub sleep ':'
stub sw_vers 'echo 26.1'
# plutil only reads and writes the files it is given, all inside the case folder.
stub plutil 'exec /usr/bin/plutil "$@"'

# --- Refuse to run without the stubs ----------------------------------------------------------

for name in $STUBBED; do
  [ -x "$STUBS/$name" ] || { echo "test-installer: no stub for $name" >&2; exit 2; }
  found="$(PATH="$TEST_PATH" command -v "$name")"
  [ "$found" = "$STUBS/$name" ] || { echo "test-installer: $name resolves to $found, not the stub" >&2; exit 2; }
done
# A command called by its full path would get past the stubs.
if grep -nE '/(usr/)?s?bin/(launchctl|curl|lsof|open|sudo|sleep|sw_vers|plutil|pkgutil|tccutil)' "$SCRIPT"; then
  echo "test-installer: support/eventkit-mcp calls a stubbed command by its full path" >&2
  exit 2
fi

# --- Cases --------------------------------------------------------------------------------------

PASSED=0
FAILED=0
CASE_NAME=""
OUTPUT=""
STATUS=0

# A new Mac: HOME, the stubs' state and a fake app, all in a folder of this case. $2 is the name
# of the folder everything is in (to test odd characters in paths).
new_mac() {
  CASE_NAME="$1"
  BASE="$WORK/cases/${2:-$1}"
  H="$BASE/home"
  STATE="$BASE/state"
  mkdir -p "$H" "$STATE/loaded" "$BASE/tmp"
  : > "$STATE/calls"
  TMP="$BASE/tmp"
  APP="$BASE/apps/EventKit MCP.app"
  make_app "$APP" 0.7.1 eventkit-mcp
  cp "$REPO/support/config.example.json" "$REPO/support/$LABEL.plist" "$APP/Contents/Resources/"
  SUPPORT="$H/Library/Application Support/eventkit-mcp"
  AGENT="$H/Library/LaunchAgents/$LABEL.plist"
  LOG="$H/Library/Logs/eventkit-mcp.log"
  # What `run` starts, and with which EVENTKIT_MCP_APP and PATH.
  RUN_SCRIPT="$SCRIPT"
  RUN_APP="$APP"
  RUN_PATH="$TEST_PATH"
}

# An app bundle. Its program logs each argument in [ ] as "app program ran: [..][..]" and exits
# with the status in $STATE/app-exit (1 when there is none). Install reaches the app only through
# `open`, so the program must never run there.
make_app() {
  local app="$1" version="$2" program="$3"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cat > "$app/Contents/MacOS/$program" <<PROGRAM
#!/bin/bash
echo "app program ran: \$(printf '[%s]' "\$@")" >> "$STATE/calls"
exit "\$(cat "$STATE/app-exit" 2>/dev/null || echo 1)"
PROGRAM
  chmod +x "$app/Contents/MacOS/$program"
  /usr/bin/plutil -create xml1 "$app/Contents/Info.plist"
  /usr/bin/plutil -insert CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
}

with_config() {
  mkdir -p "$SUPPORT"
  cp "$REPO/support/config.example.json" "$SUPPORT/config.json"
}

# Runs the command as this case's user, with nothing of the real environment.
run() {
  set +e
  OUTPUT="$(env -i HOME="$H" PATH="$RUN_PATH" TMPDIR="$TMP" STUB_STATE="$STATE" EVENTKIT_MCP_APP="$RUN_APP" \
    "$RUN_SCRIPT" "$@" 2>&1)"
  STATUS=$?
  set -e
}

# Runs the command without EVENTKIT_MCP_APP, from a copy whose .pkg app is $SYSTEM in this case's
# folder instead of the one in /Library, so an installed .pkg on this Mac plays no part.
without_override() {
  SYSTEM="$BASE/system/EventKit MCP.app"
  local text line='SYSTEM_APP="/Library/Application Support/eventkit-mcp/$NAME.app"' replacement="SYSTEM_APP=\"$SYSTEM\""
  text="$(cat "$SCRIPT")"
  case "$text" in *"$line"*) ;; *) echo "test-installer: no line $line in $SCRIPT" >&2; exit 2 ;; esac
  text=${text/"$line"/"$replacement"}
  # The command the .pkg installs, in this case's folder as well.
  SYSTEM_COMMAND="$BASE/system/bin/eventkit-mcp"
  line='SYSTEM_COMMAND="/usr/local/bin/eventkit-mcp"'
  case "$text" in *"$line"*) ;; *) echo "test-installer: no line $line in $SCRIPT" >&2; exit 2 ;; esac
  text=${text/"$line"/"SYSTEM_COMMAND=\"$SYSTEM_COMMAND\""}
  mkdir -p "$BASE/copy"
  printf '%s\n' "$text" > "$BASE/copy/eventkit-mcp"
  chmod +x "$BASE/copy/eventkit-mcp"
  RUN_SCRIPT="$BASE/copy/eventkit-mcp"
  RUN_APP=""
}

# A LaunchAgent that starts the app $1.
agent_for() {
  mkdir -p "$(dirname "$AGENT")"
  /usr/bin/plutil -create xml1 "$AGENT"
  /usr/bin/plutil -insert Label -string "$LABEL" "$AGENT"
  /usr/bin/plutil -insert ProgramArguments -array "$AGENT"
  /usr/bin/plutil -insert ProgramArguments.0 -string "$1/Contents/MacOS/eventkit-mcp" "$AGENT"
}

forget_calls() { : > "$STATE/calls"; }

check() {
  local what="$1"
  shift
  if "$@"; then
    PASSED=$((PASSED + 1))
  else
    FAILED=$((FAILED + 1))
    echo "FAIL [$CASE_NAME] $what"
    sed 's/^/    | /' <<<"$OUTPUT"
    sed 's/^/    calls: /' "$STATE/calls"
  fi
}

says() { grep -qF -- "$1" <<<"$OUTPUT"; }
says_line() { grep -qxF -- "$1" <<<"$OUTPUT"; }
called() { grep -qF -- "$1" "$STATE/calls"; }
called_line() { grep -qxF -- "$1" "$STATE/calls"; }
# What `open -W -n --stdout F --stderr F ...` was given after those options.
open_target() { sed -n 's/^open args: \[-W\]\[-n\]\[--stdout\]\[[^]]*\]\[--stderr\]\[[^]]*\]//p' "$STATE/calls"; }
loaded() { [ -f "$STATE/loaded/$1" ]; }
status_is() { [ "$STATUS" = "$1" ]; }
fails() { [ "$STATUS" != 0 ]; }
not() { ! "$@"; }
plist_value() { /usr/bin/plutil -extract "$2" raw -o - "$1" 2>/dev/null; }
mode_of() { stat -f %Lp "$1"; }
# The line number of the first call containing $1 (999999 when there is none).
call_line() { grep -nF -- "$1" "$STATE/calls" | head -n 1 | cut -d: -f1 | grep . || echo 999999; }
before() { [ "$(call_line "$1")" -lt "$(call_line "$2")" ]; }

# A fresh install, asserted, as the start of later cases.
installed() {
  with_config
  run install
  check "the first install succeeds" status_is 0
  forget_calls
}

new_mac "fresh install"
with_config
config_before="$(cat "$SUPPORT/config.json")"
run install
check "exits 0" status_is 0
check "says it runs" says "Running on http://127.0.0.1:8790/mcp"
check "makes a token" test -f "$SUPPORT/token"
check "the token has 64 characters" [ "$(tr -d '\n' < "$SUPPORT/token" | wc -c | tr -d ' ')" = 64 ]
check "the token is mode 600" [ "$(mode_of "$SUPPORT/token")" = 600 ]
check "the folder is mode 700" [ "$(mode_of "$SUPPORT")" = 700 ]
check "config.json is not touched" [ "$(cat "$SUPPORT/config.json")" = "$config_before" ]
check "config.example.json is made" test -f "$SUPPORT/config.example.json"
check "the LaunchAgent is a valid plist" /usr/bin/plutil -lint -s "$AGENT"
check "the LaunchAgent starts the app" [ "$(plist_value "$AGENT" ProgramArguments.0)" = "$APP/Contents/MacOS/eventkit-mcp" ]
check "the LaunchAgent serves" [ "$(plist_value "$AGENT" ProgramArguments.1)" = serve ]
check "the LaunchAgent logs to the log" [ "$(plist_value "$AGENT" StandardErrorPath)" = "$LOG" ]
check "the service is loaded" loaded "$LABEL"
check "asks for access through open" called "--args access"
check "checks the config through open" called "--args check"
check "never runs the app program directly" not called "app program ran"
check "never uses sudo" not called "sudo"

new_mac "install without config.json, the window is closed without one"
run install
check "fails" fails
check "says the window opens" says "The settings window opens on this Mac now"
check "opens the window through open, waiting, as a new instance" [ "$(open_target)" = "[$APP][--args][settings]" ]
check "says to run it again at the Mac" says "again at the Mac itself (not over SSH)"
check "says how to write one by hand" says "cp \"$SUPPORT/config.example.json\" \"$SUPPORT/config.json\""
check "says install is not finished" says "install is not finished"
check "no longer points at check" not says "check lists every"
check "asks for no access" not called "--args access"
check "starts nothing" not called "bootstrap"
check "writes no LaunchAgent" test ! -e "$AGENT"
check "makes no token" test ! -e "$SUPPORT/token"
check "makes no config.json" test ! -e "$SUPPORT/config.json"

new_mac "install without config.json, the window makes one"
cp "$REPO/support/config.example.json" "$STATE/settings-config"
run install
check "exits 0" status_is 0
check "opens the window first" before "--args settings" "--args access"
check "then goes on with access and check" called "--args check"
check "does not stop" not says "install is not finished"
check "says it runs" says "Running on http://127.0.0.1:8790/mcp"
check "makes a token" test -f "$SUPPORT/token"
check "the service is loaded" loaded "$LABEL"
forget_calls
run install
check "a second install opens no window" not called "--args settings"

new_mac "install without access"
with_config
set +e
OUTPUT="$(env -i HOME="$H" PATH="$TEST_PATH" TMPDIR="$TMP" STUB_STATE="$STATE" EVENTKIT_MCP_APP="$APP" \
  ACCESS_LINE="Calendar:  NOT allowed" "$SCRIPT" install 2>&1)"
STATUS=$?
set -e
check "fails" fails
check "touches no service" not called "launchctl"
check "writes no LaunchAgent" test ! -e "$AGENT"

new_mac "update, the service answers"
installed
token_before="$(cat "$SUPPORT/token")"
# A token others may read (copied by hand, say) is made private again.
chmod 644 "$SUPPORT/token"
run install
check "exits 0" status_is 0
check "makes the token mode 600 again" [ "$(mode_of "$SUPPORT/token")" = 600 ]
check "stops the running service first" before "launchctl bootout gui/$(id -u)/$LABEL" "launchctl bootstrap"
check "starts it again" loaded "$LABEL"
check "keeps the token" [ "$(cat "$SUPPORT/token")" = "$token_before" ]

new_mac "update, the service does not answer"
installed
echo down > "$STATE/health"
run install
check "fails" fails
check "says the LaunchAgent is still loaded" says "The LaunchAgent is still loaded"
check "the agent stays loaded" loaded "$LABEL"
check "the LaunchAgent stays" test -f "$AGENT"

new_mac "update, the LaunchAgent cannot start"
installed
echo "$LABEL" > "$STATE/bootstrap-fails"
run install
check "fails" fails
check "says how to start it" says "could not start the LaunchAgent; try: launchctl bootstrap"

new_mac "a leftover folder of another service is ignored"
leftover="$H/Library/Application Support/another-service"
mkdir -p "$leftover"
printf 'old%061d\n' 7 > "$leftover/token"
cp "$REPO/support/config.example.json" "$leftover/config.json"
listing_before="$(ls -lR "$leftover")"
with_config
run install
check "exits 0" status_is 0
check "makes its own token" [ "$(cat "$SUPPORT/token")" != "$(cat "$leftover/token")" ]
check "does not mention it" not says "another-service"
check "calls nothing with it" not called "another-service"
check "leaves it as it is" [ "$(ls -lR "$leftover")" = "$listing_before" ]

new_mac "update with a leftover folder of another service"
installed
leftover="$H/Library/Application Support/another-service"
mkdir -p "$leftover"
cp -p "$SUPPORT/token" "$leftover/token"
cp "$SUPPORT/config.json" "$leftover/config.json"
listing_before="$(ls -lR "$leftover")"
config_before="$(cat "$SUPPORT/config.json")"
token_before="$(cat "$SUPPORT/token")"
run install
check "exits 0" status_is 0
check "config.json is not touched" [ "$(cat "$SUPPORT/config.json")" = "$config_before" ]
check "keeps the token" [ "$(cat "$SUPPORT/token")" = "$token_before" ]
check "stops the running service first" before "launchctl bootout gui/$(id -u)/$LABEL" "launchctl bootstrap"
check "starts it again" loaded "$LABEL"
check "does not mention the folder" not says "another-service"
check "calls nothing with it" not called "another-service"
check "leaves it as it is" [ "$(ls -lR "$leftover")" = "$listing_before" ]

new_mac "uninstall"
installed
touch "$LOG"
run uninstall
check "exits 0" status_is 0
check "stops the service" not loaded "$LABEL"
check "removes the LaunchAgent" test ! -e "$AGENT"
check "keeps config.json" test -f "$SUPPORT/config.json"
check "keeps the token" test -f "$SUPPORT/token"
check "keeps the log" test -f "$LOG"

new_mac "uninstall --purge"
installed
touch "$LOG"
mkdir -p "$H/Library/Application Support/eventkit-mcp-backup" "$H/Library/Application Support/other"
touch "$H/Library/Logs/other.log" "$H/Library/Logs/eventkit-mcp.log.1" "$H/Library/LaunchAgents/other.plist"
run uninstall --purge
check "exits 0" status_is 0
check "stops the service" not loaded "$LABEL"
check "removes the LaunchAgent" test ! -e "$AGENT"
check "removes its folder" test ! -e "$SUPPORT"
check "removes its log" test ! -e "$LOG"
check "keeps the app" test -x "$APP/Contents/MacOS/eventkit-mcp"
check "keeps a folder with a longer name" test -d "$H/Library/Application Support/eventkit-mcp-backup"
check "keeps other folders" test -d "$H/Library/Application Support/other"
check "keeps other logs" test -f "$H/Library/Logs/other.log"
check "keeps a log with a longer name" test -f "$H/Library/Logs/eventkit-mcp.log.1"
check "keeps other LaunchAgents" test -f "$H/Library/LaunchAgents/other.plist"

# The files the .pkg installs, with its receipt, in this case's folder (after without_override).
pkg_installed() {
  make_app "$SYSTEM" 0.7.1 eventkit-mcp
  mkdir -p "$(dirname "$SYSTEM_COMMAND")"
  touch "$SYSTEM_COMMAND" "$STATE/receipt"
}

new_mac "uninstall --force"
installed
touch "$LOG"
without_override
pkg_installed
touch "$STATE/sudo-ok"
mkdir -p "$H/Library/Application Support/eventkit-mcp-backup"
run uninstall --force
check "exits 0" status_is 0
check "stops the service" not loaded "$LABEL"
check "removes the LaunchAgent" test ! -e "$AGENT"
check "removes its folder" test ! -e "$SUPPORT"
check "removes its log" test ! -e "$LOG"
check "withdraws the Calendar access" called_line "tccutil reset Calendar $LABEL"
check "withdraws the Reminders access" called_line "tccutil reset Reminders $LABEL"
check "removes the .pkg's app and its folder" test ! -e "$(dirname "$SYSTEM")"
check "removes the command" test ! -e "$SYSTEM_COMMAND"
check "removes the receipt" test ! -e "$STATE/receipt"
check "forgets the receipt through sudo" called_line "sudo pkgutil --forget nl.de-assistent.eventkit-mcp.pkg"
check "keeps a folder with a longer name" test -d "$H/Library/Application Support/eventkit-mcp-backup"
check "says nothing is left" says "Nothing of EventKit MCP is left"

new_mac "uninstall --force when sudo fails"
installed
without_override
pkg_installed
run uninstall --force
check "fails" fails
check "says what to do by hand" says "By hand: sudo rm -rf"
check "keeps the .pkg's app" test -d "$SYSTEM"
check "keeps the command" test -e "$SYSTEM_COMMAND"
check "keeps the receipt" test -f "$STATE/receipt"
check "has stopped the service" not loaded "$LABEL"
check "has removed its folder" test ! -e "$SUPPORT"

new_mac "uninstall --force without a .pkg"
installed
without_override
run uninstall --force
check "exits 0" status_is 0
check "removes its folder" test ! -e "$SUPPORT"
check "withdraws the access" called "tccutil reset Calendar"
check "does not call sudo" not called "sudo"

new_mac "uninstall with an unknown option"
installed
run uninstall --everything
check "fails" fails
check "names the options" says "uninstall [--purge | --force]"
check "leaves the service running" loaded "$LABEL"
check "keeps config.json" test -f "$SUPPORT/config.json"

new_mac "uninstall --purge with a .pkg"
installed
without_override
pkg_installed
run uninstall --purge
check "exits 0" status_is 0
check "points to --force" says "uninstall --force removes everything"
check "keeps the .pkg's app" test -d "$SYSTEM"
check "does not call sudo" not called "sudo"
check "leaves the access alone" not called "tccutil"

new_mac "paths with # & and a space" "a #1 & co"
with_config
run install
check "exits 0" status_is 0
check "the LaunchAgent is a valid plist" /usr/bin/plutil -lint -s "$AGENT"
check "the LaunchAgent starts the app" [ "$(plist_value "$AGENT" ProgramArguments.0)" = "$APP/Contents/MacOS/eventkit-mcp" ]
check "the LaunchAgent logs to the log" [ "$(plist_value "$AGENT" StandardOutPath)" = "$LOG" ]
check "the service is loaded" loaded "$LABEL"
run status
check "status finds the app" says "LaunchAgent:  $LABEL loaded (starts $APP)"
run uninstall --purge
check "uninstall --purge exits 0" status_is 0
check "removes its folder" test ! -e "$SUPPORT"
check "keeps the app" test -x "$APP/Contents/MacOS/eventkit-mcp"

new_mac "status, healthy"
installed
run status
check "exits 0" status_is 0
check "shows the app" says "App:          $APP"
check "shows the version" says "Version:      0.7.1"
check "shows the config" says "(present)"
check "shows the LaunchAgent" says "LaunchAgent:  $LABEL loaded (starts $APP)"
check "says it answers" says "Server:       answering on http://127.0.0.1:8790/mcp, running version 0.7.1"
check "changes nothing" not called "launchctl boot"

new_mac "status, config does not load"
installed
echo noconfig > "$STATE/health"
run status
check "exits 0" status_is 0
check "says config.json does not load" says "but config.json does not load, so /mcp answers 503"

new_mac "status, stopped"
installed
rm -f "$STATE/loaded/$LABEL"
run status
check "exits 0" status_is 0
check "says the LaunchAgent is not loaded" says "LaunchAgent:  $LABEL not loaded"
check "says nothing answers" says "Server:       not answering"

new_mac "status, a store call runs too long"
installed
echo busy > "$STATE/health"
run status
check "exits 0" status_is 0
check "gives the reason from the 503" says "Server:       running version 0.7.1, but /health answers 503: Internal error: A call to Calendar or Reminders has been running for 61.5 seconds (log: $LOG)"
check "does not say it is not answering" not says "not answering"

# --- Which app (find_app) ---------------------------------------------------------------------
# Without EVENTKIT_MCP_APP the candidates are the app the LaunchAgent starts, the .pkg's app
# ($SYSTEM, see without_override) and a build from source in the user's folder.

new_mac "which app: the newest of .pkg and build from source"
without_override
make_app "$SYSTEM" 0.8.0 eventkit-mcp
make_app "$SUPPORT/EventKit MCP.app" 0.7.1 eventkit-mcp
run status
check "takes the .pkg's newer app" says_line "App:          $SYSTEM"
check "shows its version" says_line "Version:      0.8.0"
make_app "$SUPPORT/EventKit MCP.app" 0.8.1 eventkit-mcp
run status
check "takes a newer build from source" says_line "App:          $SUPPORT/EventKit MCP.app"
run version
check "version is the one of that app" [ "$OUTPUT" = 0.8.1 ]

new_mac "which app: versions compare by number, not as text"
without_override
make_app "$SYSTEM" 0.9.1 eventkit-mcp
make_app "$SUPPORT/EventKit MCP.app" 0.10.0 eventkit-mcp
other="$BASE/elsewhere/EventKit MCP.app"
make_app "$other" 0.9.0 eventkit-mcp
agent_for "$other"
run status
check "0.10.0 is newer than 0.9.1" says_line "App:          $SUPPORT/EventKit MCP.app"

new_mac "which app: the LaunchAgent's app is the newest"
without_override
make_app "$SYSTEM" 0.8.0 eventkit-mcp
make_app "$SUPPORT/EventKit MCP.app" 0.8.0 eventkit-mcp
other="$BASE/elsewhere/EventKit MCP.app"
make_app "$other" 0.9.0 eventkit-mcp
agent_for "$other"
run status
check "takes the LaunchAgent's app" says_line "App:          $other"

new_mac "which app: equal versions"
without_override
make_app "$SYSTEM" 0.8.0 eventkit-mcp
make_app "$SUPPORT/EventKit MCP.app" 0.8.0 eventkit-mcp
other="$BASE/elsewhere/EventKit MCP.app"
make_app "$other" 0.8.0 eventkit-mcp
agent_for "$other"
run status
check "the LaunchAgent's app comes first" says_line "App:          $other"
rm -f "$AGENT"
run status
check "then the .pkg's app" says_line "App:          $SYSTEM"
rm -rf "$SYSTEM"
run status
check "then the build from source" says_line "App:          $SUPPORT/EventKit MCP.app"

new_mac "which app: one without its program does not count"
without_override
make_app "$SYSTEM" 0.9.0 eventkit-mcp
rm -f "$SYSTEM/Contents/MacOS/eventkit-mcp"
make_app "$SUPPORT/EventKit MCP.app" 0.8.0 eventkit-mcp
run status
check "takes the app that has its program" says_line "App:          $SUPPORT/EventKit MCP.app"

new_mac "which app: none"
without_override
run version
check "fails" fails
check "says where it looked" says "EventKit MCP.app not found in /Library/Application Support/eventkit-mcp or ~/Library/Application Support/eventkit-mcp"
run status
check "status still answers" status_is 0
check "status says it found none" says_line "App:          not found"

new_mac "which app: EVENTKIT_MCP_APP overrides the others"
without_override
make_app "$SYSTEM" 0.9.0 eventkit-mcp
make_app "$SUPPORT/EventKit MCP.app" 0.9.0 eventkit-mcp
other="$BASE/elsewhere/EventKit MCP.app"
make_app "$other" 0.9.0 eventkit-mcp
agent_for "$other"
make_app "$APP" 0.1.0 eventkit-mcp
RUN_APP="$APP"
run status
check "takes EVENTKIT_MCP_APP, though it is the oldest" says_line "App:          $APP"

# --- The command in messages (command_name) ---------------------------------------------------

new_mac "command name: a build from source, not on PATH"
cp "$SCRIPT" "$APP/Contents/Resources/eventkit-mcp"
inside="$(printf '%q' "$APP/Contents/Resources/eventkit-mcp")"
run status
check "status names the copy in the app by its full path" says "(run: $inside install)"
run install
check "install without config.json names it too" says "Run $inside install again at the Mac itself"
with_config
run install
check "a finished install names it too" says "Change which calendars and lists each person may use with: $inside settings"

# (A colon in the folder name would split PATH.)
new_mac "command name: on PATH" "command name on PATH"
cp "$SCRIPT" "$APP/Contents/Resources/eventkit-mcp"
mkdir -p "$BASE/bin"
cp "$SCRIPT" "$BASE/bin/eventkit-mcp"
RUN_PATH="$BASE/bin:$TEST_PATH"
run status
check "status uses the short name" says "(run: eventkit-mcp install)"
with_config
run install
check "install uses the short name" says "Change which calendars and lists each person may use with: eventkit-mcp settings"

new_mac "command name: no copy in the app"
run status
check "status names this script by its full path" says "(run: $(printf '%q' "$SCRIPT") install)"

# --- Commands passed on to the app ------------------------------------------------------------

new_mac "version"
run version
check "exits 0" status_is 0
check "prints the app's version" [ "$OUTPUT" = 0.7.1 ]
check "reads it without running the app" not called "app program ran"
check "opens nothing" not called "open"
run --version
check "--version prints it too" [ "$OUTPUT" = 0.7.1 ]

new_mac "serve and validate"
echo 0 > "$STATE/app-exit"
run serve --config "$H/a b/config.json" ""
check "serve exits 0" status_is 0
check "serve starts the app's program with the arguments as given" called_line "app program ran: [serve][--config][$H/a b/config.json][]"
run validate --config "$H/x.json"
check "validate starts the app's program with the arguments as given" called_line "app program ran: [validate][--config][$H/x.json]"
check "neither goes through open" not called "open"
echo 3 > "$STATE/app-exit"
run serve
check "passes on the app's exit status" status_is 3

new_mac "access and check"
run access --person "a b"
check "access exits 0" status_is 0
check "access goes through open, waiting, as a new instance" [ "$(open_target)" = "[$APP][--args][access][--person][a b]" ]
forget_calls
run check
check "check exits 0" status_is 0
check "check goes through open, waiting, as a new instance" [ "$(open_target)" = "[$APP][--args][check]" ]
check "neither runs the app's program directly" not called "app program ran"

new_mac "settings"
run settings
check "exits 0 without config.json" status_is 0
check "without config.json reads nothing first" not called "app program ran"
check "without config.json opens the window to add people" called_line "open args: [$APP]"
check "and makes no config.json itself" test ! -e "$SUPPORT/config.json"
forget_calls
mkdir -p "$SUPPORT"
ln -s "$BASE/nowhere.json" "$SUPPORT/config.json"
echo 1 > "$STATE/app-exit"
run settings
check "a link to nothing is read first, not taken for no config.json" called_line "app program ran: [validate]"
check "and refused" fails
check "then opens nothing" not called "open"
rm -f "$SUPPORT/config.json"
forget_calls
with_config
echo 0 > "$STATE/app-exit"
run settings
check "exits 0" status_is 0
check "reads config.json with the app's program first" called_line "app program ran: [validate]"
check "then opens the app, which shows the window without arguments" called_line "open args: [$APP]"
check "in that order" before "app program ran: [validate]" "open args:"
forget_calls
echo 1 > "$STATE/app-exit"
run settings
check "fails when config.json does not load" fails
check "says to fix config.json" says "fix config.json first"
check "then opens nothing" not called "open"

# With status, which removes nothing, in case the check itself were broken.
new_mac "no HOME"
set +e
OUTPUT="$(env -i HOME= PATH="$TEST_PATH" STUB_STATE="$STATE" "$SCRIPT" status 2>&1)"
STATUS=$?
set -e
check "refuses" fails
check "says why" says "HOME is not set to a folder"
check "calls nothing" [ ! -s "$STATE/calls" ]

echo "test-installer: $PASSED passed, $FAILED failed"
[ "$FAILED" = 0 ]
