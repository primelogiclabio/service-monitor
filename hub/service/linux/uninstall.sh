#!/usr/bin/env bash
# Removes the Service Monitor hub service. Run as root.
#
#   sudo ./uninstall.sh [--purge] [--install-dir DIR] [--config-dir DIR] [--data-dir DIR]
#
# The folders are read from the installed unit (the defaults are /opt/svcmon-hub, /etc/svcmon-hub and
# /var/lib/svcmon-hub). Without --purge the settings, the database and the svcmon-hub user stay, so a later
# install picks up where this one left off. --purge deletes them too, which cannot be undone.
set -euo pipefail

NAME=svcmon-hub
UNIT=/etc/systemd/system/$NAME.service

die() { echo "error: $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: sudo ./uninstall.sh [--purge] [--install-dir DIR] [--config-dir DIR] [--data-dir DIR]

  --purge            also delete the settings file, the data folder and the svcmon-hub user
  --install-dir DIR  the folders install.sh was given. They are read from the installed service, so they are
  --config-dir DIR   needed only once it is gone: for a --purge after a plain uninstall of a hub that was
  --data-dir DIR     installed in folders of your choice.
EOF
}

strip_slash() { local d=$1; while [ "${#d}" -gt 1 ] && [ "${d%/}" != "$d" ]; do d=${d%/}; done; printf '%s' "$d"; }

PURGE=false
APP_DIR=""
CONF_DIR=""
DATA_DIR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --purge) PURGE=true; shift ;;
    --install-dir) { [ $# -ge 2 ] && [ -n "$2" ]; } || die "--install-dir needs a value"; APP_DIR=$(strip_slash "$2"); shift 2 ;;
    --config-dir) { [ $# -ge 2 ] && [ -n "$2" ]; } || die "--config-dir needs a value"; CONF_DIR=$(strip_slash "$2"); shift 2 ;;
    --data-dir) { [ $# -ge 2 ] && [ -n "$2" ]; } || die "--data-dir needs a value"; DATA_DIR=$(strip_slash "$2"); shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
done
[ "$(id -u)" -eq 0 ] || die "run as root (sudo ./uninstall.sh)"

# The folders: the option, else the one in the installed unit, else the default.
unit_found=false
if [ -f "$UNIT" ]; then
  unit_found=true
  [ -n "$APP_DIR" ] || APP_DIR=$(strip_slash "$(sed -n "s|^ExecStart=.* -jar \(/[^ ]*\)/$NAME\.jar\( .*\)\{0,1\}\$|\1|p" "$UNIT" | head -n 1)")
  [ -n "$CONF_DIR" ] || CONF_DIR=$(strip_slash "$(sed -n 's|^ExecStart=.* --spring\.config\.additional-location=optional:file:\(/[^ ]*\)\( .*\)\{0,1\}$|\1|p' "$UNIT" | head -n 1)")
  [ -n "$DATA_DIR" ] || DATA_DIR=$(strip_slash "$(sed -n 's|^ReadWritePaths=-\{0,1\}\(/[^ ]*\).*|\1|p' "$UNIT" | head -n 1)")
fi
# The installer makes the data folder the home of the svcmon-hub user, so once the unit is gone the user still
# says whether the hub was installed in folders of your choice; their names are then needed.
user_home=""
if id -u $NAME >/dev/null 2>&1; then
  user_home=$(strip_slash "$(getent passwd $NAME | cut -d: -f6)")
fi
if [ "$unit_found" = false ] && [ -n "$user_home" ] && [ "$user_home" != /var/lib/$NAME ] && [ -e "$user_home" ] &&
   { [ -z "$APP_DIR" ] || [ -z "$CONF_DIR" ] || [ -z "$DATA_DIR" ]; }; then
  purge_opt=""
  [ "$PURGE" = false ] || purge_opt="--purge "
  die "the service is gone, and the home of the $NAME user, $user_home, says the hub was installed in folders of your choice. Name all three: sudo ./uninstall.sh ${purge_opt}--install-dir DIR --config-dir DIR --data-dir DIR"
fi
APP_DIR=${APP_DIR:-/opt/$NAME}
CONF_DIR=${CONF_DIR:-/etc/$NAME}
DATA_DIR=${DATA_DIR:-/var/lib/$NAME}
for d in "$APP_DIR" "$CONF_DIR" "$DATA_DIR"; do
  case "$d" in
    *[!A-Za-z0-9._/@+-]*|*//*|*/./*|*/../*|*/.|*/..) die "not a folder this script removes anything from: $d" ;;
    /*/*) ;;
    *) die "not a folder this script removes anything from: $d" ;;
  esac
done

# Removes folder $1 when nothing is left in it, and says so.
remove_if_empty() {
  if [ ! -e "$1" ]; then
    :
  elif rmdir "$1" 2>/dev/null; then
    echo "removed the folder $1"
  else
    echo "kept $1: it still holds other files"
  fi
}

if systemctl cat $NAME >/dev/null 2>&1; then
  systemctl disable --now $NAME >/dev/null 2>&1 || true
fi
rm -f "$UNIT"
systemctl daemon-reload
systemctl reset-failed $NAME >/dev/null 2>&1 || true
[ "$unit_found" = false ] || echo "removed the service $NAME"
if [ -e "$APP_DIR/$NAME.jar" ]; then
  rm -f "$APP_DIR/$NAME.jar"
  echo "removed $APP_DIR/$NAME.jar"
fi
rm -f "$APP_DIR/.$NAME.jar.new"
remove_if_empty "$APP_DIR"

if [ "$PURGE" = true ]; then
  # The installer gives the data folder to the service user; a folder that is not theirs is not deleted.
  if [ ! -e "$DATA_DIR" ]; then
    :
  elif [ "$(stat -c %U "$DATA_DIR")" = "$NAME" ]; then
    rm -rf "$DATA_DIR"
    echo "deleted the data folder $DATA_DIR"
  else
    echo "kept $DATA_DIR: it does not belong to the $NAME user, so the installer did not make it"
  fi
  if [ -e "$CONF_DIR/application.yml" ]; then
    rm -f "$CONF_DIR/application.yml"
    echo "deleted $CONF_DIR/application.yml"
  fi
  remove_if_empty "$CONF_DIR"
  if id -u $NAME >/dev/null 2>&1; then
    if [ -n "$user_home" ] && [ "$user_home" != / ] && [ -e "$user_home" ]; then
      echo "kept the $NAME user: its home $user_home, the data folder it was made with, is still there"
    else
      userdel $NAME 2>/dev/null || true
      echo "deleted the $NAME user"
    fi
  fi
else
  echo "kept the settings ($CONF_DIR/application.yml) and the data ($DATA_DIR); add --purge to delete them"
  if [ "$APP_DIR" != /opt/$NAME ] || [ "$CONF_DIR" != /etc/$NAME ] || [ "$DATA_DIR" != /var/lib/$NAME ]; then
    echo "to install again with them: sudo ./install.sh --install-dir $APP_DIR --config-dir $CONF_DIR --data-dir $DATA_DIR"
    echo "to delete them later: sudo ./uninstall.sh --purge --install-dir $APP_DIR --config-dir $CONF_DIR --data-dir $DATA_DIR"
  fi
fi
