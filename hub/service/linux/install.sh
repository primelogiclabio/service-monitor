#!/usr/bin/env bash
# Installs the Service Monitor hub as a systemd service. Run as root; safe to run again to upgrade.
#
#   sudo ./install.sh [--jar PATH] [--java PATH] [--port N] [--install-dir DIR] [--config-dir DIR]
#                     [--data-dir DIR] [--dry-run]
#
# Layout: program /opt/svcmon-hub, settings /etc/svcmon-hub/application.yml, database /var/lib/svcmon-hub,
# log in the journal (journalctl -u svcmon-hub); the three folder options put them elsewhere. Runs as the
# system user svcmon-hub. An upgrade reads the folders back from the installed unit. An existing
# application.yml and database are never touched, except for its port line when you pass --port.
set -euo pipefail

NAME=svcmon-hub
DEFAULT_APP_DIR=/opt/$NAME
DEFAULT_CONF_DIR=/etc/$NAME
DEFAULT_DATA_DIR=/var/lib/$NAME
UNIT=/etc/systemd/system/$NAME.service

die() { echo "error: $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: sudo ./install.sh [--jar PATH] [--java PATH] [--port N] [--install-dir DIR] [--config-dir DIR]
                         [--data-dir DIR] [--dry-run]

  --jar PATH         hub jar to install (default: svcmon-hub-*.jar beside this script, as in the release
                     tarball, otherwise hub/target/svcmon-hub-*.jar of this repository)
  --java PATH        java 21+ to run it with (default: java from PATH)
  --port N           HTTP port (default 8080 for a new install). On an existing install it changes server.port
                     in application.yml; without --port the port already in that file is kept.
  --install-dir DIR  folder for the program (default /opt/svcmon-hub)
  --config-dir DIR   folder for application.yml (default /etc/svcmon-hub)
  --data-dir DIR     folder for the database and keys (default /var/lib/svcmon-hub), the only one the service
                     may write to
                     Each folder is for the hub alone: new, empty, or one an earlier install made. It cannot
                     be under /home, /root, /tmp or /var/tmp, which the service is kept out of. One folder of
                     your choice for everything: --config-dir DIR --install-dir DIR/app --data-dir DIR/data.
                     An upgrade finds the folders from the installed service, so the options can be left out
                     then; this installer does not move an install to other folders.
  --dry-run          print what the install would do and change nothing. In a terminal, run as root, it then
                     asks whether to go ahead (answer y or n, or type a different port number); otherwise it
                     only prints the plan.
EOF
}

JAR=""
JAVA=""
PORT=""
APP_OPT=""
CONF_OPT=""
DATA_OPT=""
DRY_RUN=false
while [ $# -gt 0 ]; do
  case "$1" in
    --jar) [ $# -ge 2 ] || die "--jar needs a value"; JAR=$2; shift 2 ;;
    --java) [ $# -ge 2 ] || die "--java needs a value"; JAVA=$2; shift 2 ;;
    --port) [ $# -ge 2 ] || die "--port needs a value"; PORT=$2; shift 2 ;;
    --install-dir) { [ $# -ge 2 ] && [ -n "$2" ]; } || die "--install-dir needs a value"; APP_OPT=$2; shift 2 ;;
    --config-dir) { [ $# -ge 2 ] && [ -n "$2" ]; } || die "--config-dir needs a value"; CONF_OPT=$2; shift 2 ;;
    --data-dir) { [ $# -ge 2 ] && [ -n "$2" ]; } || die "--data-dir needs a value"; DATA_OPT=$2; shift 2 ;;
    --dry-run) DRY_RUN=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
done

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
IS_ROOT=false
[ "$(id -u)" -eq 0 ] && IS_ROOT=true

valid_port() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

# ---- 1. Look at the machine and the inputs. Nothing here changes anything. ----

problems=()
problem() { problems+=("$*"); }

[ "$IS_ROOT" = true ] || [ "$DRY_RUN" = true ] || problem "run as root (sudo ./install.sh)"
[ -d /run/systemd/system ] || problem "systemd is not running on this machine"
command -v curl >/dev/null || problem "curl is needed to check that the hub started"
if [ -n "$PORT" ] && ! valid_port "$PORT"; then problem "--port must be a number from 1 to 65535"; fi

if [ -z "$JAR" ]; then
  # A release tarball keeps the jar beside this script; a source checkout has it in hub/target.
  matches=("$SCRIPT_DIR"/svcmon-hub-*.jar)
  where="beside this script"
  if [ ! -f "${matches[0]}" ]; then
    matches=("$SCRIPT_DIR"/../../target/svcmon-hub-*.jar)
    where="in hub/target"
  fi
  if [ ! -f "${matches[0]}" ]; then
    problem "no jar found beside this script or in hub/target; build it (cd hub && mvn -DskipTests package) or pass --jar"
  elif [ "${#matches[@]}" -gt 1 ]; then
    problem "more than one jar $where; pick one with --jar"
  else
    JAR=${matches[0]}
  fi
elif [ ! -f "$JAR" ]; then
  problem "jar not found: $JAR"
  JAR=""
fi

major=""
if [ -z "$JAVA" ]; then
  JAVA=$(command -v java || true)
  [ -n "$JAVA" ] || problem "java not found on PATH; install Java 21 or pass --java"
fi
if [ -n "$JAVA" ]; then
  JAVA=$(readlink -f "$JAVA" || echo "$JAVA")
  # The path goes into the unit file's ExecStart, where spaces and % mean something else.
  bad_chars=false
  case "$JAVA" in *[[:space:]\|\&\\%]*) bad_chars=true ;; esac
  if [ ! -x "$JAVA" ]; then
    problem "not an executable: $JAVA"
  elif [ "$bad_chars" = true ]; then
    problem "java path has a character the unit file cannot hold: $JAVA"
  else
    major=$("$JAVA" -version 2>&1 | sed -n 's/.*version "\([0-9]*\).*/\1/p' | head -n 1)
    { [ -n "$major" ] && [ "$major" -ge 21 ]; } || problem "$JAVA is not Java 21 or newer"
  fi
fi

user_exists=false; id -u $NAME >/dev/null 2>&1 && user_exists=true
unit_exists=false; [ -f "$UNIT" ] && unit_exists=true
was_active=false; systemctl is-active --quiet $NAME 2>/dev/null && was_active=true

# The three folders: the option, else the one in the installed unit, else the default.

strip_slash() { local d=$1; while [ "${#d}" -gt 1 ] && [ "${d%/}" != "$d" ]; do d=${d%/}; done; printf '%s' "$d"; }
# True when folder $1 is inside folder $2.
inside() { case "$1" in "$2"/*) return 0 ;; esac; return 1; }

# What an earlier install wrote into the unit; empty where a line is not in the form this installer writes.
UNIT_APP=""
UNIT_CONF=""
UNIT_DATA=""
if [ "$unit_exists" = true ]; then
  UNIT_APP=$(strip_slash "$(sed -n "s|^ExecStart=.* -jar \(/[^ ]*\)/$NAME\.jar\( .*\)\{0,1\}\$|\1|p" "$UNIT" | head -n 1)")
  UNIT_CONF=$(strip_slash "$(sed -n 's|^ExecStart=.* --spring\.config\.additional-location=optional:file:\(/[^ ]*\)\( .*\)\{0,1\}$|\1|p' "$UNIT" | head -n 1)")
  UNIT_DATA=$(strip_slash "$(sed -n 's|^ReadWritePaths=-\{0,1\}\(/[^ ]*\).*|\1|p' "$UNIT" | head -n 1)")
fi

# A folder given as an option must be a plain absolute path (the unit file and application.yml hold it as it
# is), at least two levels deep, and somewhere the service can reach and that keeps its files.
valid_dir() {
  local opt=$1 d=$2
  case "$d" in
    /*) ;;
    *) problem "$opt must be an absolute path: $d"; return 1 ;;
  esac
  case "$d" in
    *[!A-Za-z0-9._/@+-]*) problem "$opt may hold only letters, digits, / and . _ - + @ (the unit file holds it as it is): $d"; return 1 ;;
    *//*|*/./*|*/../*|*/.|*/..) problem "$opt must be a plain path, without // or . or .. in it: $d"; return 1 ;;
    /home|/home/*|/root|/root/*|/tmp|/tmp/*|/var/tmp|/var/tmp/*)
      problem "$opt cannot be under /home, /root, /tmp or /var/tmp, which the service is kept out of: $d"; return 1 ;;
    /run|/run/*|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/boot|/boot/*)
      problem "$opt cannot be under /run, /proc, /sys, /dev or /boot: $d"; return 1 ;;
    /*/*) ;;
    *) problem "$opt must be a folder of its own, two levels deep or more (such as /srv/$NAME), not $d"; return 1 ;;
  esac
}

# A folder given as an option, with no installed service that already uses it, must be the hub's alone: new,
# empty, or left by an earlier install (it holds the file $3, or belongs to the $NAME user).
ours_or_empty() {
  local opt=$1 d=$2 mark=$3
  [ -e "$d" ] || return 0
  [ -d "$d" ] || { problem "$opt is not a folder: $d"; return 1; }
  [ "$(stat -c %U "$d")" != "$NAME" ] || return 0
  # A dry run without root may not see inside; the real run, as root, does.
  { [ -r "$d" ] && [ -x "$d" ]; } || return 0
  [ -n "$(ls -A "$d")" ] || return 0
  [ ! -e "$d/$mark" ] || return 0
  problem "$opt $d already holds other files; choose a new or empty folder, for the hub alone"
  return 1
}

# Every folder above one that is not the default must belong to root and be writable only by root (and the root
# group), or another user could swap the folder for a link while the installer, as root, writes into it.
safe_parents() {
  local what=$1 p=$2 mode
  while [ "$p" != / ]; do
    p=${p%/*}
    p=${p:-/}
    [ -d "$p" ] || continue
    mode=$(stat -L -c %a "$p")
    if [ "$(stat -L -c %u "$p")" != 0 ] || (( 8#$mode & 8#002 )) ||
       { (( 8#$mode & 8#020 )) && [ "$(stat -L -c %g "$p")" != 0 ]; }; then
      problem "$p, above the $what folder, can be changed by users other than root (owner $(stat -L -c %U "$p"), mode $mode); choose a place only root can change"
      return 1
    fi
  done
}

# Sets the variable named $1 to the $6 folder: option $2's value $3, else the installed unit's $4, else the
# default $5; and the variable $1_SRC to where it came from, for the plan.
dirs_ok=true
pick_dir() {
  local var=$1 opt=$2 given=$3 found=$4 default=$5 what=$6 d src
  if [ -n "$given" ]; then
    d=$(strip_slash "$given")
    src=$opt
    if ! valid_dir "$opt" "$d"; then
      dirs_ok=false
    elif [ -n "$found" ] && [ "$d" != "$found" ]; then
      problem "the hub is installed with its $what folder in $found, not $d. This installer does not move an install: run uninstall.sh (it keeps the settings and data), move the folders yourself, then install with the new ones"
      dirs_ok=false
    fi
  elif [ -n "$found" ]; then
    d=$found
    src="from the installed service"
  else
    [ "$unit_exists" = false ] || problem "cannot find the $what folder in $UNIT; name it with $opt"
    d=$default
    src=default
  fi
  printf -v "$var" '%s' "$d"
  printf -v "${var}_SRC" '%s' "$src"
}
pick_dir APP_DIR --install-dir "$APP_OPT" "$UNIT_APP" "$DEFAULT_APP_DIR" program
pick_dir CONF_DIR --config-dir "$CONF_OPT" "$UNIT_CONF" "$DEFAULT_CONF_DIR" settings
pick_dir DATA_DIR --data-dir "$DATA_OPT" "$UNIT_DATA" "$DEFAULT_DATA_DIR" data
CONF=$CONF_DIR/application.yml

# The installer makes the data folder the home of the $NAME user, which outlives a plain uninstall. Without
# --data-dir, an install there would start over beside a database that is still in another folder.
if [ "$unit_exists" = false ] && [ "$user_exists" = true ] && [ -z "$DATA_OPT" ]; then
  user_home=$(strip_slash "$(getent passwd $NAME | cut -d: -f6)")
  if [ -n "$user_home" ] && [ "$user_home" != "$DATA_DIR" ] && [ -e "$user_home/svcmon.db" ]; then
    problem "an earlier install keeps its database in $user_home (the home of the $NAME user): install with the folders it used (--data-dir $user_home and the others)"
  fi
fi

if [ "$dirs_ok" = true ]; then
  [ "$APP_DIR" != "$CONF_DIR" ] || problem "the program and settings folders must be different folders: both are $APP_DIR"
  [ "$APP_DIR" != "$DATA_DIR" ] || problem "the program and data folders must be different folders: both are $APP_DIR"
  [ "$CONF_DIR" != "$DATA_DIR" ] || problem "the settings and data folders must be different folders: both are $CONF_DIR"
  # The service may write to the data folder, so nothing it runs or reads its settings from goes in there.
  ! inside "$APP_DIR" "$DATA_DIR" || problem "the program folder $APP_DIR cannot be inside the data folder $DATA_DIR"
  ! inside "$CONF_DIR" "$DATA_DIR" || problem "the settings folder $CONF_DIR cannot be inside the data folder $DATA_DIR"
  if [ "$unit_exists" = false ]; then
    [ -z "$APP_OPT" ] || ours_or_empty --install-dir "$APP_DIR" "$NAME.jar" || true
    [ -z "$CONF_OPT" ] || ours_or_empty --config-dir "$CONF_DIR" application.yml || true
    [ -z "$DATA_OPT" ] || ours_or_empty --data-dir "$DATA_DIR" svcmon.db || true
  fi
  [ "$APP_DIR" = "$DEFAULT_APP_DIR" ] || safe_parents program "$APP_DIR" || true
  [ "$CONF_DIR" = "$DEFAULT_CONF_DIR" ] || safe_parents settings "$CONF_DIR" || true
  [ "$DATA_DIR" = "$DEFAULT_DATA_DIR" ] || safe_parents data "$DATA_DIR" || true
fi

conf_exists=false; [ -e "$CONF" ] && conf_exists=true
db_exists=false; [ -e "$DATA_DIR/svcmon.db" ] && db_exists=true
conf_port=""
# The settings file is readable by root only; a dry run as another user cannot see the port in it.
[ -r "$CONF" ] && conf_port=$(sed -n -e 's/^  port: *\([0-9][0-9]*\).*/\1/p' -e 's/^server\.port: *\([0-9][0-9]*\).*/\1/p' "$CONF" | head -n 1)
# A kept settings file says where the hub keeps its database; the unit lets the service write to the data folder
# only, so the two must agree.
if [ -r "$CONF" ]; then
  conf_data=$(sed -n -e 's/^  data-dir: *//p' -e 's/^svcmon\.data-dir: *//p' "$CONF" | head -n 1 |
    sed -e 's/[[:space:]]*#.*$//' -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/")
  conf_data=$(strip_slash "$conf_data")
  case "$conf_data" in
    /*) [ "$conf_data" = "$DATA_DIR" ] ||
          problem "$CONF keeps the database in $conf_data, but the service would only be allowed to write to $DATA_DIR: pass --data-dir $conf_data, or change data-dir in $CONF" ;;
  esac
fi

# Sets PLAN_PORT and PLAN_PORT_NOTE: --port, else the port in the settings file, else 8080.
resolve_port() {
  if [ -n "$PORT" ]; then
    PLAN_PORT=$PORT
    if [ "$conf_exists" = true ] && [ "$PORT" != "$conf_port" ]; then
      PLAN_PORT_NOTE="--port; changes ${conf_port:-the port} in the settings file"
    else
      PLAN_PORT_NOTE="--port"
    fi
  elif [ "$conf_exists" = true ]; then
    PLAN_PORT=${conf_port:-8080}
    PLAN_PORT_NOTE="kept from $CONF"
  else
    PLAN_PORT=8080
    PLAN_PORT_NOTE="default; change it with --port"
  fi
}

# Prints what is listening on TCP port $1 and returns 0, or returns 1 when nothing is. The hub's own service
# does not count when it is running on that port: it is stopped before the new one starts.
port_busy() {
  local p=$1 listening who=""
  if [ "$was_active" = true ] && [ "$p" = "$conf_port" ]; then return 1; fi
  if command -v ss >/dev/null; then
    listening=$(ss -ltn "sport = :$p" 2>/dev/null | tail -n +2)
    [ -n "$listening" ] || return 1
    who=$(ss -ltnp "sport = :$p" 2>/dev/null | sed -n 's/.*users:(("\([^"]*\)",pid=\([0-9]*\).*/\1 (pid \2)/p' | head -n 1)
  elif (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null; then
    :
  else
    return 1
  fi
  echo "${who:-another program}"
}

resolve_port
BUSY=""
if [ -z "$PORT" ] || valid_port "$PORT"; then
  BUSY=$(port_busy "$PLAN_PORT" || true)
  # A dry run shows a busy port in the plan instead, so you can pick another at the prompt.
  [ -z "$BUSY" ] || [ "$DRY_RUN" = true ] || problem "port $PLAN_PORT is already in use by $BUSY; choose another with --port"
fi

# The unit file: the template with the java path and the folders filled in. The template spells out the default
# folders (the docs' by-hand steps use it as it is), so the three lines that hold them are rewritten whole.
TEMPLATE=$SCRIPT_DIR/$NAME.service
render_unit() {
  sed -e "s|@JAVA@|$JAVA|" \
      -e "s|^WorkingDirectory=.*|WorkingDirectory=$DATA_DIR|" \
      -e "s|^ExecStart=\([^ ]*\) -jar .*|ExecStart=\1 -jar $APP_DIR/$NAME.jar --spring.config.additional-location=optional:file:$CONF_DIR/|" \
      -e "s|^ReadWritePaths=.*|ReadWritePaths=$DATA_DIR|" "$TEMPLATE"
}
if [ ! -f "$TEMPLATE" ]; then
  problem "the unit template $NAME.service is missing beside this script"
elif [ "${#problems[@]}" -eq 0 ]; then
  unit_text=$(render_unit)
  for line in "WorkingDirectory=$DATA_DIR" "ReadWritePaths=$DATA_DIR" \
      "ExecStart=$JAVA -jar $APP_DIR/$NAME.jar --spring.config.additional-location=optional:file:$CONF_DIR/"; do
    grep -qxF -- "$line" <<<"$unit_text" || { problem "the unit template $TEMPLATE has no ${line%%=*} line to fill in"; break; }
  done
fi

if [ "${#problems[@]}" -gt 0 ]; then
  echo "Cannot install yet:" >&2
  printf '  - %s\n' "${problems[@]}" >&2
  exit 1
fi

# ---- 2. The plan ----

# Where a folder came from, after its path: nothing for the default.
src_note() { [ "$1" = default ] || printf ' (%s)' "$1"; }

print_plan() {
  local mode n=0
  if [ "$unit_exists" = true ]; then
    mode="upgrade: the service is installed; its settings and data are kept"
  elif [ "$conf_exists" = true ] || [ "$db_exists" = true ]; then
    mode="reinstall over settings and data left by an earlier install"
  else
    mode="new install"
  fi
  resolve_port
  local port=$PLAN_PORT status="free"
  BUSY=$(port_busy "$port" || true)
  [ -z "$BUSY" ] || status="IN USE by $BUSY"

  step() { n=$((n + 1)); printf '    %d. %s\n' "$n" "$*"; }
  echo "Install plan (nothing has been changed yet)"
  printf '  %-8s %s\n' "Mode" "$mode"
  printf '  %-8s %s\n' "Jar" "$JAR -> $APP_DIR/$NAME.jar$(src_note "$APP_DIR_SRC")"
  printf '  %-8s %s\n' "Settings" "$CONF$(src_note "$CONF_DIR_SRC")"
  printf '  %-8s %s\n' "Data" "$DATA_DIR$(src_note "$DATA_DIR_SRC")"
  printf '  %-8s %s\n' "Java" "$JAVA (version $major)"
  printf '  %-8s %s\n' "Port" "$port ($PLAN_PORT_NOTE) - $status"
  printf '  %-8s %s\n' "URL" "http://localhost:$port"
  echo "  Steps:"
  if [ "$user_exists" = true ]; then
    step "use the existing system user $NAME"
  else
    step "create the system user $NAME (no login shell)"
  fi
  step "create or reuse $APP_DIR (root), $CONF_DIR (root:$NAME, 0750) and $DATA_DIR ($NAME, 0750)"
  [ "$was_active" = false ] || step "stop the running $NAME service"
  step "install the jar as $APP_DIR/$NAME.jar"
  if [ "$conf_exists" = false ]; then
    step "write $CONF with port $port and the data folder $DATA_DIR (0640)"
  elif [ "$port" != "$conf_port" ]; then
    step "keep $CONF, changing only its port line to $port"
  else
    step "keep $CONF as it is"
  fi
  step "write the systemd unit $UNIT (runs $JAVA as $NAME, which may write only to $DATA_DIR), reload systemd and enable it at boot"
  step "start the service and wait up to 60 s for http://127.0.0.1:$port/api/v1/health"
  if [ "$db_exists" = true ]; then
    step "keep the existing database and its admin token"
  elif [ "$conf_exists" = false ]; then
    step "make an admin token for the new database: put it in the new settings file for the first start, check it works, print it once, remove it from the file"
  else
    step "no admin token is made here (existing settings file); the hub prints one to the journal on first start"
  fi
  echo "  Not touched: the firewall (open port $port yourself if agents connect from other machines), other services."
  [ "$IS_ROOT" = true ] || echo "  A real install needs root: run it with sudo."
  [ -z "$BUSY" ] || echo "  Blocked: port $port is in use by $BUSY, so the install would stop. Choose another with --port."
}

if [ "$DRY_RUN" = true ]; then
  print_plan
  if [ "$IS_ROOT" = false ] || [ ! -t 0 ] || [ ! -t 1 ]; then
    echo
    if [ -n "$BUSY" ]; then
      echo "Dry run only. The port is taken: choose another with --port before installing."
      exit 1
    fi
    echo "Dry run only. Run again without --dry-run (as root) to install."
    exit 0
  fi
  while true; do
    echo
    printf 'Proceed with the real installation? [y/N], or type a port number to change it: '
    read -r answer || answer=n
    case "$answer" in
      y|Y|yes|YES)
        if [ -n "$BUSY" ]; then
          echo "Port $PLAN_PORT is in use by $BUSY. Type another port number, or n to cancel."
          continue
        fi
        break
        ;;
      ''|n|N|no|NO) echo "Cancelled; nothing was changed."; exit 0 ;;
      *[!0-9]*) echo "Please answer y, n, or a port number." ;;
      *)
        if valid_port "$answer"; then
          PORT=$answer
          echo
          print_plan
        else
          echo "A port is a number from 1 to 65535."
        fi
        ;;
    esac
  done
  echo
fi

# ---- 3. The install. Everything below changes the machine. ----

if [ "$user_exists" = false ]; then
  useradd --system --user-group --home-dir "$DATA_DIR" --no-create-home \
    --shell "$(command -v nologin || echo /usr/sbin/nologin)" $NAME
  echo "created system user $NAME"
fi

install -d -m 0755 -o root -g root "$APP_DIR"
install -d -m 0750 -o root -g $NAME "$CONF_DIR"
install -d -m 0750 -o $NAME -g $NAME "$DATA_DIR"

if [ "$was_active" = true ]; then
  systemctl stop $NAME
fi

# Copy beside the target and rename, so a half-written jar is never in place.
install -m 0644 -o root -g root "$JAR" "$APP_DIR/.$NAME.jar.new"
mv -f "$APP_DIR/.$NAME.jar.new" "$APP_DIR/$NAME.jar"

# The hub prints a new database's admin token once, into the journal. For a fresh install the installer
# instead puts a token of its own in the new settings file for the first start only, checks it works, shows
# it to you once and takes it out of the file again. A settings file that already exists is only ever edited
# for --port, and only its port line.
TOKEN=""
if [ "$conf_exists" = true ]; then
  echo "kept existing $CONF"
  if [ -z "$PORT" ]; then
    PORT=${conf_port:-8080}
  elif [ "$PORT" != "$conf_port" ]; then
    if grep -q '^  port:' "$CONF"; then
      sed -i "s/^  port:.*/  port: $PORT/" "$CONF"
    elif grep -q '^server\.port:' "$CONF"; then
      sed -i "s/^server\.port:.*/server.port: $PORT/" "$CONF"
    elif grep -q '^server:' "$CONF"; then
      sed -i "/^server:/a\\  port: $PORT" "$CONF"
    else
      printf '\nserver:\n  port: %s\n' "$PORT" >>"$CONF"
    fi
    echo "set the port to $PORT in $CONF"
  fi
else
  PORT=${PORT:-8080}
  token_line=""
  if [ "$db_exists" = false ]; then
    TOKEN="svm_a_$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    token_line="  bootstrap-admin-token: $TOKEN"
  fi
  umask 077
  cat >"$CONF" <<EOF
# Service Monitor hub settings. Every key in the README's configuration table can be set here;
# restart the service after editing (systemctl restart $NAME).
server:
  port: $PORT
svcmon:
  data-dir: $DATA_DIR
$token_line
EOF
  umask 022
  chown root:$NAME "$CONF"
  chmod 0640 "$CONF"
  [ -n "$token_line" ] || sed -i '${/^$/d}' "$CONF"
fi

drop_token() {
  # Never leave the bootstrap token in the settings file, whatever happened.
  if [ -n "$TOKEN" ] && [ -f "$CONF" ]; then
    sed -i '/^  bootstrap-admin-token:/d' "$CONF"
  fi
}
trap drop_token EXIT

render_unit >"$UNIT"
chmod 0644 "$UNIT"
systemctl daemon-reload
systemctl enable $NAME >/dev/null 2>&1
systemctl restart $NAME

url=http://127.0.0.1:$PORT
up=false
for _ in $(seq 1 60); do
  if curl -fsS "$url/api/v1/health" >/dev/null 2>&1; then up=true; break; fi
  sleep 1
done
$up || die "the hub did not answer on $url within 60 seconds; see: journalctl -u $NAME -n 50"

if [ -n "$TOKEN" ]; then
  ok=false
  for _ in $(seq 1 10); do
    if curl -fsS -H "Authorization: Bearer $TOKEN" "$url/api/v1/hub" >/dev/null 2>&1; then ok=true; break; fi
    sleep 1
  done
  $ok || die "the hub is up but did not accept its new admin token; see: journalctl -u $NAME -n 50"
fi
drop_token

echo
echo "Service Monitor hub is running: $url  (service $NAME, starts at boot)"
echo "  program   $APP_DIR/$NAME.jar"
echo "  settings  $CONF"
echo "  database  $DATA_DIR"
echo "  log       journalctl -u $NAME  (the start-up summary lists what it watches)"
if [ -n "$TOKEN" ]; then
  echo
  echo "Admin token (shown once, store it somewhere safe; only its hash is kept):"
  echo "  $TOKEN"
elif [ "$db_exists" = true ] && [ "$was_active" = true ]; then
  echo "Upgraded; the existing database and admin token are unchanged."
else
  echo "No admin token was created by this run. A new database prints one to the journal on first start"
  echo "(journalctl -u $NAME | grep -A1 'New admin token'); for an existing database keep the token you have."
fi
