#!/usr/bin/env bash
# Installs the hub as a service on this machine, checks it, upgrades it, then removes it; then does it again in
# one folder of your choice. CI runs it on a disposable runner; do not run it on a machine that already has a
# svcmon-hub service or data.
#
#   sudo ./smoke-test.sh [path-to-jar]
set -euo pipefail

NAME=svcmon-hub
PORT=18080
URL=http://127.0.0.1:$PORT
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
JAR_ARGS=()
[ $# -lt 1 ] || JAR_ARGS=(--jar "$1")

fail() { echo "FAIL: $*" >&2; journalctl -u $NAME --no-pager -n 40 >&2 || true; exit 1; }
check() { local what=$1; shift; "$@" || fail "$what"; echo "ok: $what"; }
healthy() { curl -fsS "$URL/api/v1/health" >/dev/null; }
token_works() { curl -fsS -H "Authorization: Bearer $1" "$URL/api/v1/hub" >/dev/null; }
gone() { ! "$@" >/dev/null 2>&1; }

[ "$(id -u)" -eq 0 ] || fail "run as root"
! systemctl cat $NAME >/dev/null 2>&1 || fail "$NAME is already installed here; refusing to touch it"
# The second pass installs in one folder of your choice, a level below a folder the installer makes.
CUSTOM=/srv/svcmon-smoke-test/hub
[ ! -e "${CUSTOM%/*}" ] || fail "${CUSTOM%/*} exists already; refusing to touch it"

echo "== fresh install, through the dry-run prompt when a terminal can be faked"
if command -v script >/dev/null; then
  cmd=$(printf '%q ' "$DIR/install.sh" "${JAR_ARGS[@]}" --dry-run --port $PORT)
  out=$( { sleep 2; echo y; sleep 1; } | script -qefc "$cmd" /dev/null | tr -d '\r' ) || fail "install through the prompt failed: $out"
  check "the prompt was shown and accepted" grep -q "Proceed with the real installation?" <<<"$out"
else
  out=$("$DIR/install.sh" "${JAR_ARGS[@]}" --port $PORT)
fi
echo "$out"
TOKEN=$(echo "$out" | grep -o 'svm_a_[0-9a-f]\{64\}' | head -n 1)
check "install printed an admin token" test -n "$TOKEN"
check "service is active" systemctl is-active --quiet $NAME
check "service starts at boot" systemctl is-enabled --quiet $NAME
check "health answers on the chosen port" healthy
check "the printed token is accepted" token_works "$TOKEN"
check "the token is not left in the settings file" gone grep -q bootstrap-admin-token /etc/$NAME/application.yml
check "the token is not in the journal" gone sh -c "journalctl -u $NAME --no-pager | grep -q '$TOKEN'"
check "settings file is not world readable" test "$(stat -c %a /etc/$NAME/application.yml)" = 640
check "runs as the service user" test "$(ps -o uid= -p "$(systemctl show -p MainPID --value $NAME)" | tr -d ' ')" = "$(id -u $NAME)"
check "database is in the data folder" test -f /var/lib/$NAME/svcmon.db

echo "== a dry run now plans an upgrade and changes nothing"
plan=$("$DIR/install.sh" "${JAR_ARGS[@]}" --dry-run)
check "the plan says upgrade" grep -q "Mode     upgrade" <<<"$plan"
check "the plan keeps the port from the settings file" grep -q "Port     $PORT (kept from /etc/$NAME/application.yml)" <<<"$plan"
check "the service is still healthy" healthy

echo "== upgrade (run again)"
out=$("$DIR/install.sh" "${JAR_ARGS[@]}")
echo "$out"
check "upgrade keeps the old port from the settings file" healthy
check "upgrade keeps the admin token valid" token_works "$TOKEN"
check "upgrade prints no second token" gone sh -c "echo '$out' | grep -q 'svm_a_'"

echo "== change the port"
OLD_URL=$URL
PORT=18081
URL=http://127.0.0.1:$PORT
out=$("$DIR/install.sh" "${JAR_ARGS[@]}" --port $PORT)
echo "$out"
check "health answers on the new port" healthy
check "the old port is closed" gone curl -fsS "$OLD_URL/api/v1/health"
check "the settings file has the new port" grep -qx '  port: 18081' /etc/$NAME/application.yml
check "the admin token is still valid on the new port" token_works "$TOKEN"

echo "== restart"
systemctl restart $NAME
for _ in $(seq 1 60); do healthy && break; sleep 1; done
check "healthy after a restart" healthy
check "token still valid after a restart" token_works "$TOKEN"

echo "== uninstall, keeping data"
"$DIR/uninstall.sh"
check "service is gone" gone systemctl cat $NAME
check "program folder is gone" test ! -e /opt/$NAME
check "the hub no longer answers" gone healthy
check "settings are kept" test -f /etc/$NAME/application.yml
check "database is kept" test -f /var/lib/$NAME/svcmon.db
check "service user is kept" id -u $NAME

echo "== reinstall over kept data, then purge"
out=$("$DIR/install.sh" "${JAR_ARGS[@]}")
echo "$out"
check "reinstall prints no new token" gone sh -c "echo '$out' | grep -q 'svm_a_'"
check "reinstall keeps the old token valid" token_works "$TOKEN"
"$DIR/uninstall.sh" --purge
check "settings are deleted" test ! -e /etc/$NAME
check "database is deleted" test ! -e /var/lib/$NAME
check "service user is deleted" gone id -u $NAME

echo "== one folder of your choice: install, upgrade without the options, uninstall, purge"
PORT=18082
URL=http://127.0.0.1:$PORT
FOLDERS=(--config-dir "$CUSTOM" --install-dir "$CUSTOM/app" --data-dir "$CUSTOM/data")
standard_untouched() { test ! -e /opt/$NAME && test ! -e /etc/$NAME && test ! -e /var/lib/$NAME; }
out=$("$DIR/install.sh" "${JAR_ARGS[@]}" --port $PORT "${FOLDERS[@]}")
echo "$out"
TOKEN=$(echo "$out" | grep -o 'svm_a_[0-9a-f]\{64\}' | head -n 1)
check "install printed an admin token" test -n "$TOKEN"
check "health answers" healthy
check "the printed token is accepted" token_works "$TOKEN"
check "the jar is in the chosen program folder" test -f "$CUSTOM/app/$NAME.jar"
check "the settings file is in the chosen folder, not world readable" test "$(stat -c %a "$CUSTOM/application.yml")" = 640
check "the database is in the chosen data folder" test -f "$CUSTOM/data/svcmon.db"
check "the data folder belongs to the service user" test "$(stat -c %U "$CUSTOM/data")" = $NAME
check "the service may write only to the chosen data folder" grep -qx "ReadWritePaths=$CUSTOM/data" /etc/systemd/system/$NAME.service
check "nothing went to the standard folders" standard_untouched

plan=$("$DIR/install.sh" "${JAR_ARGS[@]}" --dry-run)
check "a dry run without the options plans an upgrade" grep -q "Mode     upgrade" <<<"$plan"
check "in the folders of the installed service" grep -qF "Data     $CUSTOM/data (from the installed service)" <<<"$plan"
out=$("$DIR/install.sh" "${JAR_ARGS[@]}" --data-dir /srv/svcmon-elsewhere 2>&1) && code=0 || code=$?
check "another data folder is refused" test "$code" -eq 1
check "because the installer does not move an install" grep -q "does not move an install" <<<"$out"
check "and the service is still healthy" healthy

out=$("$DIR/install.sh" "${JAR_ARGS[@]}")
echo "$out"
check "an upgrade without the options keeps the token valid" token_works "$TOKEN"
check "and the database where it was" test -f "$CUSTOM/data/svcmon.db"
check "and still puts nothing in the standard folders" standard_untouched

"$DIR/uninstall.sh"
check "service is gone" gone systemctl cat $NAME
check "the program folder is gone" test ! -e "$CUSTOM/app"
check "settings are kept" test -f "$CUSTOM/application.yml"
check "database is kept" test -f "$CUSTOM/data/svcmon.db"
out=$("$DIR/install.sh" "${JAR_ARGS[@]}" --dry-run 2>&1) && code=0 || code=$?
check "an install without the options is refused" test "$code" -eq 1
check "because the kept database is elsewhere" grep -qF "an earlier install keeps its database in $CUSTOM/data" <<<"$out"

out=$("$DIR/install.sh" "${JAR_ARGS[@]}" "${FOLDERS[@]}")
echo "$out"
check "a reinstall with the options over the kept data keeps the token valid" token_works "$TOKEN"
"$DIR/uninstall.sh"
out=$("$DIR/uninstall.sh" --purge 2>&1) && code=0 || code=$?
check "once the service is gone, a purge without the folders is refused" test "$code" -eq 1
check "and asks for them" grep -q "Name all three" <<<"$out"
check "and deletes nothing" test -f "$CUSTOM/data/svcmon.db"
"$DIR/uninstall.sh" --purge "${FOLDERS[@]}"
check "a purge with the options deletes the data" test ! -e "$CUSTOM/data"
check "and the settings" test ! -e "$CUSTOM/application.yml"
check "and the folder, now empty" test ! -e "$CUSTOM"
check "but not the folder above it" test -d "${CUSTOM%/*}"
check "service user is deleted" gone id -u $NAME
rmdir "${CUSTOM%/*}"

echo "All checks passed."
