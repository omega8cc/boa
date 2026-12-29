#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

_pthOml="/var/log/boa/mysql.incident.log"
_pthLdg="/var/log/boa/mysql.restart.ledger"
_pthCdn="/run/mysql-monitor.cooldown"
_pthLch="/run/boa_mysql_restart_latched.pid"

# Defaults before the cnf source below so the cnf value wins; the
# variable is the supported switch, the marker stays honoured for
# one release while fleets converge.
_INSTANT_BUSY_MYSQL_ACTION=NO
_MYSQLADMIN_MONITOR=NO

# The real uids of BOA's own work: root, aegir and each account's backend
# user (home /data/disk/<name>), as whom root runs the account's tasks and
# queued restores; never a web, FTP or shell login, which can give its own
# process any command line.
_boa_run_uids() {
  local _l=""
  _l=$(getent passwd 2> /dev/null \
    | awk -F: '$3 == 0 || $1 == "aegir" || $6 ~ /^\/data\/disk\/[^\/]+\/?$/ { printf "%s%s", s, $3; s = "," }')
  echo "${_l:-0}"
}

_provision_running() {
  # Genuine task EXECUTIONS only. BOA spawns them as
  #   su -s /bin/bash - <user> -c "<php> /usr/bin/drush @<site> provision-<task>"
  # so a real task always carries the drush command token somewhere in its
  # process tree, and the php/su process running it always has provision on its
  # command line. The bare substring match this replaces reported "running" for
  # any command line that merely MENTIONED a provision path -- a checksum, an
  # editor, an operator's ssh probe, a monitoring loop. Mirrored from
  # night/night.inc.sh on purpose: this tool has no library to source.
  local _bU=""
  _bU="$(_boa_run_uids)"
  pgrep -u "${_bU}" -U "${_bU}" -f '(^| )provision-[a-z0-9-]+( |$)' > /dev/null 2>&1 && return 0
  # The front-end dispatch phase of a task carries no provision-* token: the
  # backend child is spawned only after bootstrap, and the post-hooks run after
  # it exits, so those windows were invisible. ( |$) is LOAD-BEARING -- without
  # it this also matches hosting-tasks and hosting-dispatch, the per-minute
  # pollers, which would pin the gate ON and disable every nightly cleanup.
  pgrep -u "${_bU}" -U "${_bU}" -f "hosting-task( |$)" > /dev/null 2>&1 && return 0
  pgrep -u "${_bU}" -U "${_bU}" -f "^([^ ]*/)?(php[0-9.]*|su|env|drush[0-9]*)( |$).*provision" > /dev/null 2>&1 && return 0
  return 1
}

_check_root() {
  if [ "$(id -u)" -eq 0 ]; then
    # shellcheck disable=SC1091
    [ -e "/root/.barracuda.cnf" ] && source /root/.barracuda.cnf
    chmod a+w /dev/null
  else
    echo "ERROR: This script should be run as a root user"
    exit 1
  fi
}
_check_root

# Run only on fully installed system
# Whether this box finished installing lives in /etc/boa/control. A stamp an
# earlier release wrote in /var/log/boa is copied there first, and still counts
# when the copy cannot be made: a box never reads as not installed.
_rnp_installed() {
  local _n="/etc/boa/control/reset_no_new_password.pid"
  local _o="/var/log/boa/reset_no_new_password.pid"
  [ -e "${_n}" ] && return 0
  [ -e "${_o}" ] || return 1
  mkdir -p /etc/boa/control 2> /dev/null
  chmod 0755 /etc/boa /etc/boa/control 2> /dev/null
  { cp "${_o}" "${_n}.$$" && chmod 0644 "${_n}.$$" \
    && mv -f "${_n}.$$" "${_n}"; } 2> /dev/null || rm -f "${_n}.$$" 2> /dev/null
  return 0
}
_rnp_installed || exit 0

# Stand down ENTIRELY during a controlled SQL maintenance window. A Percona
# upgrade or an xmass/xoct/xcopy migration deliberately stops, locks, dumps, restores
# or restarts MySQL, and ANY action from this watchdog -- auto-heal restart,
# high-load restart, busy restart, long-query kill -- races that into a corrupt
# xtrabackup snapshot, a broken replica, writes lost past the position an xmass
# cutover captured (DATA LOSS: a restart between its final position read and
# the promotion, or mid target promote -- the cutover takes no read lock, its
# 503 gate and parked cron + runners are the write barrier), or a half-applied
# 5.7->8.0 DD upgrade (the ibdata1 lock loop). The operation holds
# /run/boa_sql_maintenance.pid for its critical section and clears it at the
# end. A relay-first xmass cutover clears it on the promoted box before that box
# takes relayed visitors, so the renames' DB work runs under this watchdog as
# ordinary client work; the demoted box keeps it to the end of the cutover, and
# a rename-first cutover keeps it on both boxes through the renames. A STALE
# marker (>4h, e.g. an operation that died without cleanup) is ignored so
# auto-heal can never be disabled forever; /run is tmpfs so it also clears on
# reboot.
if [ -e "/run/boa_sql_maintenance.pid" ]; then
  if [ -n "$(find /run/boa_sql_maintenance.pid -mmin +240 2>/dev/null)" ]; then
    rm -f /run/boa_sql_maintenance.pid
  else
    exit 0
  fi
fi

# The gate above is read once per pass and a pass lives for up to a minute, so
# an operation that starts during it would still meet its restart or its kill.
# Each action that can hit that operation asks again and ends the pass.
_sql_maint_held() {
  [ -n "$(find /run/boa_sql_maintenance.pid -mmin -240 2>/dev/null)" ]
}

# Sanitize to allow only digits and minus sign
export _B_NICE=${_B_NICE//[^0-9-]/}

# Validate and set default if necessary
if ! [[ "${_B_NICE}" =~ ^-?[0-9]+$ ]]; then
  _B_NICE=0
fi

# Clamp the value within -20 to 19
if (( _B_NICE < -20 )); then
  _B_NICE=-20
elif (( _B_NICE > 19 )); then
  _B_NICE=19
fi

renice ${_B_NICE} -p $$ &> /dev/null

export _SQL_MAX_TTL=${_SQL_MAX_TTL//[^0-9]/}
: "${_SQL_MAX_TTL:=3600}"

export _SQL_LOW_MAX_TTL=${_SQL_LOW_MAX_TTL//[^0-9]/}
: "${_SQL_LOW_MAX_TTL:=60}"

export _LOAD_THRESHOLD=${_LOAD_THRESHOLD//[^0-9.]/}
: "${_LOAD_THRESHOLD:=33.0}" # Example: 1-minute load above 33 indicates high load

export _THREAD_THRESHOLD=${_THREAD_THRESHOLD//[^0-9]/}
: "${_THREAD_THRESHOLD:=99}" # Example: More than 99 MySQL threads

# An incident snapshot (sqlsnap.sh) is taken when this many site queries have
# been running for this many seconds or longer at the same time.
export _SQL_STALL_SECS=${_SQL_STALL_SECS//[^0-9]/}
_SQL_STALL_SECS="${_SQL_STALL_SECS:0:5}"
: "${_SQL_STALL_SECS:=30}"
_SQL_STALL_SECS=$(( 10#${_SQL_STALL_SECS} ))
(( _SQL_STALL_SECS < 5 )) && _SQL_STALL_SECS=30
export _SQL_STALL_COUNT=${_SQL_STALL_COUNT//[^0-9]/}
_SQL_STALL_COUNT="${_SQL_STALL_COUNT:0:5}"
: "${_SQL_STALL_COUNT:=10}"
_SQL_STALL_COUNT=$(( 10#${_SQL_STALL_COUNT} ))
(( _SQL_STALL_COUNT < 2 )) && _SQL_STALL_COUNT=10

###
### Flap control for the auto-heal. A restart that has to be repeated is evidence
### the restart is not the remedy, so the second one is spaced out (cooldown) and
### the run of them is capped (circuit-breaker). Every value can be overridden
### from /root/.barracuda.cnf.
###
_sql_flap_num() {
  # Normalise one operator-supplied number: digits only, and with any leading
  # zeros stripped. Bash reads a zero-padded number as octal inside $(( )),
  # where 08 is a hard error and 0900 is not 900 -- either would quietly corrupt
  # the window arithmetic below and leave the breaker silently never opening,
  # which is the one failure this whole mechanism must not have. Falls back to
  # the given default when nothing usable is left.
  local _v="${1//[^0-9]/}"
  while [ "${#_v}" -gt 1 ] && [ "${_v:0:1}" = "0" ]; do
    _v="${_v:1}"
  done
  [ -n "${_v}" ] || _v="$2"
  printf '%s' "${_v}"
}

_SQL_COOLDOWN_SECS=$(_sql_flap_num "${_SQL_COOLDOWN_SECS}" 120)   # Minimum gap between two auto-heals

_SQL_FLAP_MAX=$(_sql_flap_num "${_SQL_FLAP_MAX}" 3)               # Auto-heals tolerated inside the window
# Zero would latch the breaker before the first legitimate recovery could run.
[ "${_SQL_FLAP_MAX}" -lt 1 ] && _SQL_FLAP_MAX=1

_SQL_FLAP_WINDOW_SECS=$(_sql_flap_num "${_SQL_FLAP_WINDOW_SECS}" 3600) # Window those auto-heals are counted in
# The window has to be wide enough to still hold _SQL_FLAP_MAX heals at the pace
# this watchdog itself enforces, or the oldest entry ages out before the breaker
# can count it and the circuit never opens -- silently, and worst on exactly the
# big boxes it exists for, where confirming the outage, stopping a wedged server
# and waiting out a multi-gigabyte buffer pool can put minutes between heals on
# top of the cooldown. Floor it at that pace so a narrowed window cannot disable
# the breaker by accident.
_SQL_FLAP_FLOOR=$(( _SQL_FLAP_MAX * (_SQL_COOLDOWN_SECS + 240) ))
if [ "${_SQL_FLAP_WINDOW_SECS}" -lt "${_SQL_FLAP_FLOOR}" ]; then
  _SQL_FLAP_WINDOW_SECS="${_SQL_FLAP_FLOOR}"
fi

_SQL_FLAP_LATCH_MINS=$(_sql_flap_num "${_SQL_FLAP_LATCH_MINS}" 60)     # Cool-off before an open circuit re-arms

###
### Atomic lock/unlock to prevent TOCTOU race
###
_manage_single_lock() {
  _SELF_NAME="${_SELF_NAME:-$(basename "$0")}"
  for _L in "/opt/local/bin/lock.inc" "/opt/local/lib/lock.inc"; do
    [ -r "${_L}" ] && . "${_L}" && break
  done
  if [ -n "${_SINGLE_INSTANCE_LIB_VER:-}" ] && command -v _single_instance_lock >/dev/null 2>&1; then
    # use shared lock if available
    _single_instance_lock
  else
    # -------- legacy pgrep guard ---------
    # Exit if more than 2 instances of this script are running
    _SCRIPT=$(basename "$0")
    _CNT=$(pgrep -u root -U root -fc "(^|(^| )[^ ]*bash )[^ ]*/${_SCRIPT//./\\.}( |$)")
    if (( _CNT > 2 )); then
      echo "Too many ${_SCRIPT} running $(date) (count=${_CNT})" >> /var/log/boa/too.many.log
      exit 0
    fi
  fi
}
_manage_single_lock

###
### Load + normalize _INCIDENT_REPORT
###
### Legacy values:
###   NO  becomes OFF (see below)
###   YES becomes MINI (see below)
###
### Current values:
###   OFF  == Total silence, no email alerts
###   ALL  == Very noisy, good for debugging
###   MINI == Only the most important alerts (default)
###   CRIT == Only critical if _lvl=ALERT
###
_normalize_incident_report() {
  : "${_INCIDENT_REPORT:=MINI}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT^^}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT//[^A-Z]/}"
  ###
  ### Map legacy + validate
  ###
  case "${_INCIDENT_REPORT}" in
    NO)   _INCIDENT_REPORT="OFF"  ;;
    YES)  _INCIDENT_REPORT="MINI" ;;
    OFF|ALL|MINI|CRIT) : ;;
    *)    _INCIDENT_REPORT="MINI" ;;
  esac
}
_normalize_incident_report

_incident_email_report() {
  if ! _check_uptime_grace_period >/dev/null; then return 1; fi
  if [ -n "${_MY_EMAIL}" ] && [ "${_INCIDENT_REPORT}" != "OFF" ]; then
    # One alert per cooldown, not one per heal. The restart storm this watchdog
    # was rebuilt around sent nine near-identical mails in fourteen minutes, and
    # an operator cannot tell one flap from nine faults that way. Nothing is
    # lost: every incident is still written to the log below, and the mail body
    # is the tail of that log, so the next alert carries the ones held back.
    # The caller passes its own key as $2 to keep a class of alert on its own
    # cooldown, and classes that are not the same incident must not share one:
    # the circuit-breaker page has its own so it is never held behind the heal
    # mails it explains, and backup contention has its own so a busy backup
    # window cannot swallow the page that says the database went down. An older
    # lock.inc sends as before.
    local _sfx=""
    if command -v _incident_email_ratelimit >/dev/null 2>&1; then
      if ! _incident_email_ratelimit "${2:-mysql}"; then
        echo "$(date) INFO: alert for '${1}' held back, one was already sent this cooldown" >> ${_pthOml}
        return 1
      fi
      if [ "${_INCIDENT_SUPPRESSED:-0}" -gt 0 ]; then
        _sfx=" (+${_INCIDENT_SUPPRESSED} more since the last alert)"
      fi
    fi
    _hName="$(cat /etc/hostname 2>/dev/null | tr -d '\n' || hostname -f 2>/dev/null)"
    echo "Sending Incident Report Email on $(date)" >> ${_pthOml}
    s-nail -s "Incident Report: ${1}${_sfx} on ${_hName} at $(date)" ${_MY_EMAIL} < <(tail -n 200 "${_pthOml}")
  fi
}

_sql_flap_prune_ledger() {
  # Count the auto-heals recorded within the flap window and rewrite the ledger
  # with only those, so it stays small and needs no rotation. Result in the
  # global _SQL_FLAP_COUNT. Reads via redirect, not a pipe, so the counter is
  # incremented in this shell and not in a subshell that discards it.
  #
  # An entry stamped in the future can only come from a backwards clock step; it
  # is dropped rather than counted, because the breaker must never latch on a
  # clock artefact and refuse a genuine recovery.
  #
  # The ledger outlives a reboot, but the flap history does not: restarts from
  # before the box came up say nothing about this boot, and counting them could
  # latch the breaker during the post-boot window where alerts are suppressed --
  # a latch nobody is paged about. So never look further back than boot time.
  local _cut _boot _line _stamp _tmp
  _SQL_FLAP_COUNT=0
  [ -s "${_pthLdg}" ] || return 0
  _cut=$(( $1 - _SQL_FLAP_WINDOW_SECS ))
  _boot=$(awk '{print int($1)}' /proc/uptime 2>/dev/null)
  _boot="${_boot//[^0-9]/}"
  if [ -n "${_boot}" ] && [ "$(( $1 - _boot ))" -gt "${_cut}" ]; then
    _cut=$(( $1 - _boot ))
  fi
  _tmp="${_pthLdg}.$$"
  : > "${_tmp}" 2>/dev/null || return 0
  while read -r _line; do
    _stamp="${_line//[^0-9]/}"
    [ -n "${_stamp}" ] || continue
    if [ "${_stamp}" -gt "${_cut}" ] && [ "${_stamp}" -le "$1" ]; then
      echo "${_stamp}" >> "${_tmp}"
      _SQL_FLAP_COUNT=$(( _SQL_FLAP_COUNT + 1 ))
    fi
  done < "${_pthLdg}"
  mv -f "${_tmp}" "${_pthLdg}" 2>/dev/null || rm -f "${_tmp}"
}

_sql_flap_breaker_is_open() {
  # The open circuit is a latched refusal to auto-restart MySQL, cleared by an
  # operator (remove the file) or by the cool-off. Age comes from the file mtime
  # with the same `find -mmin` idiom the SQL-maintenance stand-down uses above,
  # so a forgotten latch can never disable auto-healing permanently.
  [ -e "${_pthLch}" ] || return 1
  if [ -n "$(find "${_pthLch}" -mmin "+${_SQL_FLAP_LATCH_MINS}" 2>/dev/null)" ]; then
    rm -f "${_pthLch}"
    # Opening the circuit already discarded the history, and nothing is counted
    # while it is open. Clear it again anyway so the invariant "a re-armed
    # breaker starts counting at zero" holds however the ledger got there.
    rm -f "${_pthLdg}"
    echo "$(date) MySQL auto-restart re-armed after the ${_SQL_FLAP_LATCH_MINS} min cool-off" >> ${_pthOml}
    return 1
  fi
  return 0
}

###
### A stall that holds every query keeps the load low while it lasts (the
### waiting queries sleep) and raises it only when it ends, so second.sh's load
### tiers see it too late. Many site queries running long at once is its own
### shape, and so is a process list that does not come back within ten
### seconds while mysqld runs: save the state while it is still there
### (sqlsnap.sh keeps one set per cooldown). Root's own long work, the backup
### dumps among it, is not counted. Not gated on the web pause markers: a
### pause is when it matters.
###
# True while the last snapshot of this kind is inside its cooldown, or the
# snapshot is off or not there: nothing to start.
_sql_snapshot_skip() {
  local _mins
  [ -e "/var/xdrago/monitor/check/sqlsnap.sh" ] || return 0
  [ "${_INCIDENT_SNAPSHOT^^}" = "NO" ] && return 0
  _mins="${_SQLSNAP_COOLDOWN_MINS//[^0-9]/}"
  _mins="${_mins:0:4}"
  _mins=$(( 10#${_mins:-15} ))
  (( _mins < 1 )) && _mins=1
  [ -e "/run/boa_sqlsnap.$1.last" ] \
    && [ -z "$(find "/run/boa_sqlsnap.$1.last" -mmin "+${_mins}" 2>/dev/null)" ]
}

# Start a snapshot; with a second argument, wait (ten seconds at most) until
# it has read the box, which a restart or heal right after would take away.
_sql_snapshot_start() {
  local _kind="sql" _ref _m _i
  [[ "$1" == sql-down* ]] && _kind="down"
  _ref="$(date +%s)"
  # Without this run's lock: it would be held until the snapshot ends.
  (
    [[ "${_LOCK_FD:-}" =~ ^[0-9]+$ ]] && exec {_LOCK_FD}>&-
    exec bash /var/xdrago/monitor/check/sqlsnap.sh "$1" "${_pthOml}"
  ) > /dev/null 2>&1 &
  [ -n "${2:-}" ] || return 0
  for _i in $(seq 1 20); do
    _m="$(stat -c %Y "/run/boa_sqlsnap.${_kind}.boxdone" 2>/dev/null)"
    [[ "${_m}" =~ ^[0-9]+$ ]] && (( _m >= _ref )) && return 0
    sleep 0.5
  done
}

###
### Every call to MySQL ends. A server that takes the connection and then
### stops answering would hold the call, with it this pass and, through the
### pass's lock, every later one, so that nothing would ever heal it.
### --connect-timeout ends a call the server never greets; `timeout` ends one
### left waiting in the login or in a query, and needs its -k: mysqladmin
### catches the TERM and waits on.
###
### A call that ran out of time leaves its connection behind in the server.
### One a pass would use them all up, and the refusal for too many of them
### reads as an answer, so nobody would heal the server: for a minute after
### such a call nothing but the health check's ping is asked.
###
_pthCto="/run/boa_sql_call_timeout.last"

_sql_calls_held() {
  [ -n "$(find "${_pthCto}" -mmin -1 2>/dev/null)" ]
}

_sql_call() {
  # Usage: _sql_call <seconds> <mysql or mysqladmin command line>
  # Returns the client's own status, or 124 when it ran out of time: no answer,
  # never an empty one.
  local _secs="$1" _rc
  shift
  timeout -k 2 "${_secs}" "$@"
  _rc=$?
  if [ "${_rc}" -eq 124 ] || [ "${_rc}" -eq 137 ]; then
    _sql_calls_held \
      || echo "$(date) INFO: MySQL left a call of this watchdog unanswered for ${_secs}s; only its ping is asked for the next minute" >> ${_pthOml}
    touch "${_pthCto}"
    return 124
  fi
  return "${_rc}"
}

_mysql_flush_hosts() {
  _sql_calls_held && return 0
  if pgrep -x mysqld >/dev/null 2>&1 \
    && [ -e "/run/mysqld/mysqld.sock" ] \
    && [ -e "/run/mysqld/mysqld.pid" ]; then
    # NO_WRITE_TO_BINLOG: the host-cache flush is a LOCAL remedy. The bare form
    # is binlogged, so under GTID it minted one errant local transaction per
    # watchdog pass on every 5.7 replica -- a standing mirror accumulated
    # ~1440/day of its own UUID, which a later failback can no longer fetch
    # once binlogs rotate (1236). 8.4 removed FLUSH HOSTS; this form errors
    # silently there exactly like the old call did.
    _sql_call 10 mysql -u root --connect-timeout=3 -e "FLUSH NO_WRITE_TO_BINLOG HOSTS" &> /dev/null
  fi
}

_mysql_is_answering() {
  # Authoritative liveness probe. A reply of ANY kind -- including an auth error
  # -- proves the server is up and accepting connections. `timeout -k` bounds a
  # server that hangs after its greeting; --connect-timeout bounds one that never
  # sends it. Uses /root/.my.cnf implicitly.
  # Root at its max_user_connections cap is refused the same way (ERROR 1203):
  # the server answered, and calling it down would restart it under whatever
  # holds those connections.
  local _out
  _out=$(timeout -k 2 5 mysqladmin -u root --connect-timeout=2 ping 2>&1)
  case "${_out}" in
    *"is alive"*|*"denied"*|*"Too many connections"*|*"max_user_connections"*) return 0 ;;
    *) return 1 ;;
  esac
}

_sql_call_failed() {
  # <status of a call>: true when the server left it unanswered, or when it
  # failed and the server no longer answers its ping either. An ordinary error
  # from a server that answers is not that.
  [ "$1" -eq 0 ] && return 1
  [ "$1" -eq 124 ] && return 0
  ! _mysql_is_answering
}

###
### A clean stop is left alone while it works. `service mysql stop` and
### `restart` ask the server to end and wait for it: a big one stops answering
### at once and then flushes for a minute or more, and a heal in the middle of
### it would kill it. The stop is known by its own process, so nothing has to
### be written or cleared for it, and it is found whichever init script the
### box runs.
###
_proc_stat() {
  # The fields of /proc/<pid>/stat after the name, which may hold blanks, in
  # _STAT: 1 the parent, 2 the process group, 11 and 12 the CPU ticks, 19 the
  # start tick.
  local _l=""
  _STAT=()
  { read -r _l < "/proc/$1/stat"; } 2>/dev/null || return 1
  read -r -a _STAT <<< "${_l##*) }"
  [ "${#_STAT[@]}" -gt 19 ]
}

_clk_tck() {
  local _hz
  _hz=$(getconf CLK_TCK 2>/dev/null)
  [[ "${_hz}" =~ ^[1-9][0-9]*$ ]] || _hz=100
  echo "${_hz}"
}

_sql_stop_running() {
  # Root's own init script for MySQL, run with stop or restart. Not one older
  # than 660 seconds: it waits ten minutes for the server at most. Not the
  # helper a start leaves behind (see stamp_later there), which carries the
  # same command line for up to a day: a script's subshell is never the head
  # of its process group, and that one has outlived its script. Nor a subshell
  # of either: its parent is in the list and is judged by itself.
  local _p _now _hz _all
  _now=$(_proc_stat self && echo "${_STAT[19]}")
  [ -n "${_now}" ] || return 1
  _hz=$(_clk_tck)
  _all=$(pgrep -u root -U root -f '^([^ ]*/)?(ba|da)?sh (-[^ ]+ )*/etc/init\.d/mysql (stop|restart)$' 2>/dev/null)
  for _p in ${_all}; do
    _proc_stat "${_p}" || continue
    grep -qx "${_STAT[1]}" <<< "${_all}" && continue
    [ $(( (_now - _STAT[19]) / _hz )) -le 660 ] || continue
    [ "${_STAT[1]}" -eq 1 ] && [ "${_STAT[2]}" -ne "${_p}" ] && continue
    return 0
  done
  return 1
}

_mysqld_work() {
  # The one mysqld (the oldest), as "<pid>/<start tick> <CPU ticks used>
  # <bytes written>"; nothing when there is none.
  local _p _w
  _p=$(pgrep -o -x mysqld 2>/dev/null) || return 1
  _proc_stat "${_p}" || return 1
  _w=$(awk '/^write_bytes:/ {print $2}' "/proc/${_p}/io" 2>/dev/null)
  echo "${_p}/${_STAT[19]} $(( _STAT[11] + _STAT[12] )) ${_w:-0}"
}

_sql_stop_works() {
  # True, with one line in the log, when the stop that runs is doing its work:
  # the server used at least 0.2 seconds of CPU or wrote at least 1 MB within
  # ten seconds. A server with nothing to do ticks a few times in that while,
  # so "it moved at all" would hold for a hung one too. No server left, or
  # another one than ten seconds before, means the stop is over and the start
  # of a restart runs: a heal now would start a second server beside it, or
  # kill it in its first seconds.
  local _a _b _ms _kb _why
  local -a _x _y
  _a=$(_mysqld_work)
  _b=""
  if [ -n "${_a}" ]; then
    sleep 10
    _b=$(_mysqld_work)
  fi
  read -r -a _x <<< "${_a}"
  read -r -a _y <<< "${_b}"
  if [ -z "${_b}" ]; then
    _why="the server has ended"
  elif [ "${_x[0]}" != "${_y[0]}" ]; then
    _why="the server has ended and a new one runs"
  else
    _ms=$(( (_y[1] - _x[1]) * 1000 / $(_clk_tck) ))
    _kb=$(( (_y[2] - _x[2]) / 1024 ))
    [ "${_ms}" -ge 200 ] || [ "${_kb}" -ge 1024 ] || return 1
    _why="the server works on it (${_ms} ms of CPU and ${_kb} KB written in 10 s)"
  fi
  echo "$(date) INFO: MySQL is being stopped or restarted by its init script: ${_why}, not answering by design; standing down" >> ${_pthOml}
  return 0
}

_sql_restart() {
  # Minimal-blast-radius recovery: a DB fault heals ONLY the DB. Never stop
  # nginx/php-fpm, drop caches, wipe the cache or kill php from here -- that
  # amplifies a DB blip into a site-wide outage and a cache stampede (the
  # observed restart storm).
  #
  # A server that answers at all is not something to restart: return at once so
  # the caller's real remedies (flush-hosts, long-query kill) still run and no
  # incident is logged or emailed for a non-event. This also catches a DB that
  # recovered on its own between detection and here (e.g. a mysqld_safe respawn).
  if _mysql_is_answering; then
    return 0
  fi
  # Not answering because a maintenance operation stopped it after this pass
  # passed the gate: starting it now is the race the gate exists to prevent.
  _sql_maint_held && exit 0
  # Not answering by design: a server that has not written its pid file yet
  # is still starting -- crash recovery, the conversion of a 5.7 datadir
  # (its stage file in the datadir says which stage), or the server-side
  # upgrade that follows it -- minutes to hours on a big datadir, and it
  # accepts no connection until it is done. A hung server that once served
  # has its pid file. A restart here would throw the work away and the next
  # tick would do it again, whatever the maintenance marker's age. Logged
  # once a tick, no incident, no heal.
  if pgrep -x mysqld > /dev/null 2>&1 && [ ! -e "/run/mysqld/mysqld.pid" ]; then
    if [ -s "/var/lib/mysql/mysql_dd_upgrade_info" ]; then
      echo "$(date) INFO: mysqld is converting the data dictionary (stage $(od -An -tu4 /var/lib/mysql/mysql_dd_upgrade_info 2>/dev/null | tr -dc '0-9') of 6), not answering by design; standing down" >> ${_pthOml}
    else
      echo "$(date) INFO: mysqld is starting (no pid file yet: recovery or upgrade), not answering by design; standing down" >> ${_pthOml}
    fi
    return 0
  fi
  # Not answering because its init script is stopping it, and it works on that:
  # end the pass, its later calls would only ask a server on its way down. A
  # stop that does no work is a hung server, healed like any other.
  if _sql_stop_running; then
    _sql_stop_works && exit 0
    _sql_maint_held && exit 0
  fi
  # Flap control. A database that was just auto-restarted and is down AGAIN is
  # not one another restart will fix; repeating the heal is what turned a 1s blip
  # into nine whole-stack teardowns in fourteen minutes on one busy hosted box
  # with the most cache to lose and the largest herd behind it. Two guards,
  # cheapest first: a cooldown that spaces consecutive heals, and a breaker that
  # latches once _SQL_FLAP_MAX heals have run inside _SQL_FLAP_WINDOW_SECS and
  # then refuses to act at all, pages once, and waits for an operator.
  local _now _ts _gap
  _now=$(date +%s)
  if _sql_flap_breaker_is_open; then
    echo "$(date) $1 incident: CIRCUIT OPEN, auto-restart refused -- see ${_pthLch}" >> ${_pthOml}
    echo >> ${_pthOml}
    # A server left wedged by the breaker is still worth a record, once per
    # cooldown: no restart follows, so nothing waits for it.
    _sql_snapshot_skip down || _sql_snapshot_start "sql-down-latched"
    exit 0
  fi
  if [ -s "${_pthCdn}" ]; then
    _ts=$(tr -dc '0-9' 2>/dev/null < "${_pthCdn}")
    if [ -n "${_ts}" ]; then
      _gap=$(( _now - _ts ))
      # A negative gap means the clock stepped backwards: treat the stamp as
      # unusable and act, instead of freezing the watchdog until it catches up.
      if [ "${_gap}" -ge 0 ] && [ "${_gap}" -lt "${_SQL_COOLDOWN_SECS}" ]; then
        echo "$(date) INFO: MySQL not answering but in cooldown (${_gap}s < ${_SQL_COOLDOWN_SECS}s); skipping restart" >> ${_pthOml}
        exit 0
      fi
    fi
  fi
  _sql_flap_prune_ledger "${_now}"
  if [ "${_SQL_FLAP_COUNT}" -ge "${_SQL_FLAP_MAX}" ]; then
    echo "$(date) CIRCUIT OPEN: ${_SQL_FLAP_COUNT} MySQL auto-restarts in the last ${_SQL_FLAP_WINDOW_SECS} seconds, so auto-restart is now disabled. Fix the cause, then delete this file to re-arm it; it also re-arms on its own ${_SQL_FLAP_LATCH_MINS} minutes after this stamp." > "${_pthLch}"
    # The latch now carries the whole state of the breaker, so the history that
    # opened it goes with it. Otherwise an operator who fixes the cause and does
    # what the latch file tells them -- delete it -- would be re-latched and
    # re-paged on those same stale entries, and left refusing the restart they
    # just enabled. Re-arming, by hand or by cool-off, starts counting at zero.
    rm -f "${_pthLdg}"
    echo "$(date) $1 incident: CIRCUIT OPEN after ${_SQL_FLAP_COUNT} auto-restarts within ${_SQL_FLAP_WINDOW_SECS}s -- refusing to restart MySQL again" >> ${_pthOml}
    _sql_snapshot_skip down || _sql_snapshot_start "sql-down-latched"
    _incident_email_report "CIRCUIT OPEN: MySQL auto-restart disabled after ${_SQL_FLAP_COUNT} restarts" "mysql-circuit"
    echo >> ${_pthOml}
    exit 0
  fi
  # Record the attempt BEFORE acting: a heal that ends this script (or the box)
  # must still leave evidence, or the breaker forgets the restart ever happened.
  echo "${_now}" >> "${_pthLdg}"
  # Genuinely not answering. Recover mysqld and nothing else.
  touch /run/boa_mysql_auto_healing.pid
  if [ ! -d "/run/mysqld" ]; then
    mkdir -p /run/mysqld
    chown -R mysql:root /run/mysqld
  fi
  # What the server was doing goes with the restart: save the box's view of
  # it first (sqlsnap.sh reads the threads before it asks the database), and
  # wait for that only while there is a mysqld whose threads a restart ends.
  if ! _sql_snapshot_skip down; then
    if pgrep -x mysqld > /dev/null 2>&1; then
      _sql_snapshot_start "sql-down" wait
    else
      _sql_snapshot_start "sql-down"
    fi
  fi
  if pgrep -x mysqld > /dev/null 2>&1; then
    # Present but not answering = wedged/deadlocked. A plain start would no-op on
    # the live PID, so force a db-only restart (stop the hung mysqld, start fresh).
    echo "$(date) $1 incident: mysqld present but not answering -- db-only restart" >> ${_pthOml}
    bash /var/xdrago/move_sql.sh dbrestart
  else
    echo "$(date) $1 incident: mysqld absent -- starting it" >> ${_pthOml}
    bash /var/xdrago/move_sql.sh start
  fi
  if _mysql_is_answering; then
    echo "$(date) $1 incident response completed: MySQL answering" >> ${_pthOml}
  else
    echo "$(date) $1 incident response completed: MySQL still not answering" >> ${_pthOml}
  fi
  # Hold the next auto-heal off for the cooldown window. Stamped after the action
  # so the gap is measured from when this heal finished, matching nginx.sh/php.sh.
  date +%s > "${_pthCdn}"
  _incident_email_report "$1"
  echo >> ${_pthOml}
  [ -e "/run/boa_mysql_auto_healing.pid" ] && rm -f /run/boa_mysql_auto_healing.pid
  exit 0
}

_mysql_proc_kill() {
  # Returns 1 when the server no longer answers: the caller ends its loop.
  local _rc=0
  _xtime=${_xtime//[^0-9]/}
  echo "Monitoring process ${_each} by ${_xuser} running for ${_xtime} seconds"

  if [[ -n "${_xtime}" && ${_xtime} -gt ${_limit} ]]; then
    echo "Killing process ${_each} by ${_xuser} after ${_xtime} seconds"
    _xkill=$(_sql_call 5 mysqladmin -u root --connect-timeout=3 kill ${_each} 2>&1)
    _rc=$?
    [ "${_rc}" -eq 124 ] && _xkill="no answer within 5 s"
    _times=$(date)
    _load=$(cat /proc/loadavg)

    # Log the _load and the process killing details
    echo "${_load}" >> /var/log/boa/sql_watch.log
    echo "${_times} ${_each} ${_xuser} ${_xtime} ${_xkill}" >> /var/log/boa/sql_watch.log
  fi
  _sql_call_failed "${_rc}" && return 1
  return 0
}

_mysql_proc_control() {
  # Returns 1 when the server left a call unanswered, now or within the last
  # minute: the caller ends its rounds, and the next pass checks the server's
  # health at once.
  local _rc
  _sql_maint_held && exit 0
  _sql_calls_held && return 1
  # Control file to enable _SQLMONITOR
  if [ "${_MYSQLADMIN_MONITOR}" = "YES" ] \
    || [ -e "/etc/boa/.mysqladmin.monitor.cnf" ]; then
    _SQLMONITOR=YES
  fi

  # Log the MySQL process list if _SQLMONITOR is enabled
  for _f in .debug_slow_query.pid .nodebug_slow_query.pid; do
    [ -e "/root/${_f}" ] && [ ! -e "/var/log/boa/${_f}" ] && cp -a "/root/${_f}" /var/log/boa/ 2>/dev/null
  done
  if [[ "${_SQLMONITOR}" == "YES" ]]; then
    [ -e "/var/xdrago/log/mysqladmin.monitor.log" ] && mv -f /var/xdrago/log/mysqladmin.monitor.log /var/log/boa/
    [ -e "/var/log/boa/.nodebug_slow_query.pid" ] && rm -f /var/log/boa/.nodebug_slow_query.pid
    if [ ! -e "/var/log/boa/.debug_slow_query.pid" ]; then
      # Marked as done only once all three are: a server that did not answer
      # is asked again, not left without its slow log.
      _sql_call 5 mysql -u root --connect-timeout=3 -e "SET GLOBAL slow_query_log = 'ON';" &> /dev/null \
        && _sql_call 5 mysql -u root --connect-timeout=3 -e "SET GLOBAL long_query_time = 5;" &> /dev/null \
        && _sql_call 5 mysql -u root --connect-timeout=3 -e "SET GLOBAL slow_query_log_file = '/var/log/mysql/sql-slow-query.log';" &> /dev/null \
        && touch /var/log/boa/.debug_slow_query.pid
      _sql_calls_held && return 1
    fi
    echo "$(date 2>&1)" >> /var/log/boa/mysqladmin.monitor.log
    echo "$(_sql_call 10 mysqladmin -u root --connect-timeout=3 proc -v 2>&1)" >> /var/log/boa/mysqladmin.monitor.log
    _sql_calls_held && return 1
  else
    [ -e "/var/log/boa/.debug_slow_query.pid" ] && rm -f /var/log/boa/.debug_slow_query.pid
    if [ ! -e "/var/log/boa/.nodebug_slow_query.pid" ]; then
      if _sql_call 5 mysql -u root --connect-timeout=3 -e "SET GLOBAL slow_query_log = 'OFF';" &> /dev/null; then
        touch /var/log/boa/.nodebug_slow_query.pid
        [ -e "/var/log/boa/mysqladmin.monitor.log" ] && rm -f /var/log/boa/mysqladmin.monitor.log
        [ -e "/var/log/mysql/sql-slow-query.log" ] && rm -f /var/log/mysql/sql-slow-query.log
      fi
      _sql_calls_held && return 1
    fi
  fi

  # Default TTL _limit in seconds (can be adjusted)
  _limit=${1:-3600}

  # Get all MySQL processes and extract PID, user, and running time. Asked
  # for by name: the old positional parse of formatted output shifted
  # whenever a column was blank (NULL db, empty host), so the time tested
  # could be some other field entirely -- on the path that kills.
  # Read through SHOW FULL PROCESSLIST, never information_schema.processlist:
  # the view takes InnoDB's dictionary mutex on every read, so in a
  # dictionary stall it would wait with the sites. Columns by position
  # (Id, User, Host, db, Command, Time), split on tabs so a blank field keeps
  # its place; this run's own connection is root's and skipped below. The
  # status is the client's own, not awk's: no answer is not an empty list.
  _mysql_proc_list=$(_sql_call 10 mysql --connect-timeout=3 -BNe "SHOW FULL PROCESSLIST" 2>/dev/null \
    | awk -F '\t' '$1 ~ /^[0-9]+$/ && $5 != "Daemon" && $5 !~ /^Binlog Dump/ && $2 != "system user" { gsub(/ /, "_", $2); print $1, $2, $6 }'
    exit "${PIPESTATUS[0]}")
  _rc=$?
  _sql_call_failed "${_rc}" && return 1

  # Iterate over _each process
  echo "${_mysql_proc_list}" | while read -r _each _xuser _xtime; do
    _each=${_each//[^0-9]/}
    _xuser=${_xuser//[^0-9a-z_]/}
    _xtime=${_xtime//[^0-9]/}

    # Skip root user processes
    if [[ "${_xuser}" == "root" ]]; then
      echo "Skipping root process: ${_each}"
      continue
    fi

    if [[ -n "${_each}" && "${_each}" -gt 5 && -n "${_xtime}" ]]; then
      echo "Process ID: ${_each}, User: ${_xuser}, Time: ${_xtime} seconds"

      # The limit is computed fresh for every process: it used to be lowered
      # once a problematic user matched and never restored, so a single
      # short-TTL user dragged every later process in the pass down with it.
      _limit=${_SQL_MAX_TTL}
      if [[ -e "/etc/boa/.sql.problematic.users.cnf" ]]; then
        for _XQ in $(cat /etc/boa/.sql.problematic.users.cnf | cut -d '#' -f1 | sort | uniq); do
          if [[ "${_xuser}" == "${_XQ}" ]]; then
            echo "Problematic user detected: ${_xuser}, applying lower limit"
            _limit=${_SQL_LOW_MAX_TTL}
          fi
        done
      fi

      _mysql_proc_kill || exit 1
    fi
  done || return 1
  return 0
}

_sql_busy_detection() {
  if [ -e "/var/log/daemon.log" ]; then
    _SQL_LOG="/var/log/daemon.log"
  else
    _SQL_LOG="/var/log/syslog"
  fi
  if [ -e "${_SQL_LOG}" ]; then
    if [ `tail --lines=333 ${_SQL_LOG} \
      | grep --count "Too many connections"` -gt 111 ]; then
      if ! _provision_running; then
        _sql_restart "BUSY MySQL"
      fi
    fi
  fi
  if [ "${_INSTANT_BUSY_MYSQL_ACTION}" = "YES" ] \
    || [ -e "/etc/boa/.instant.busy.mysql.action.cnf" ]; then
    # File-existence check instead of cat'ing the cleartext root password
    # into a shell variable just to test its non-emptiness. The mysql call
    # below uses /root/.my.cnf credentials implicitly via `mysql -u root`.
    _IS_MYSQLD_RUNNING=$(pgrep -x mysqld)
    if [ ! -z "${_IS_MYSQLD_RUNNING}" ] && [ -s /root/.my.pass.txt ] \
      && ! _sql_calls_held; then
      _MYSQL_CONN_TEST=$(_sql_call 5 mysql -u root --connect-timeout=3 -e "status" 2>&1)
      if [[ "${_MYSQL_CONN_TEST}" =~ "Too many connections" ]]; then
        # This used to call _sql_restart, which could never act: the trigger
        # above proves the server is ANSWERING, and _mysql_is_answering counts
        # "Too many connections" as alive, so _sql_restart returned at its first
        # line every time. The opt-in silently did nothing.
        #
        # Route it to the remedies that actually relieve connection saturation.
        # Both also run later in an ordinary pass, but the later long-query
        # sweep is suppressed while max_load/critical_load markers exist -- which
        # is exactly the regime that produces this saturation -- so running them
        # here is what makes the opt-in mean something.
        if ! _provision_running; then
          echo "INSTANT BUSY MySQL: relieving connection saturation"
          _mysql_flush_hosts
          _mysql_proc_control "${_SQL_MAX_TTL}"
        else
          echo "INSTANT BUSY MySQL: an Aegir/Provision task is in flight -- deferring"
        fi
      fi
    fi
  fi
}

_sql_stall_snapshot() {
  local _out _n _rc _why="" _mins _alert=YES _stamp="/run/boa_sqlstall.alert.last"
  # A stall is mailed as well as recorded: the server keeps answering its
  # ping, so nothing else here would tell anyone. One STALL line and one mail
  # per cooldown (the snapshot's), and never a restart or a kill: a server
  # working through a dictionary wait must not be restarted under it.
  _mins="${_SQLSNAP_COOLDOWN_MINS//[^0-9]/}"
  _mins="${_mins:0:4}"
  _mins=$(( 10#${_mins:-15} ))
  (( _mins < 1 )) && _mins=1
  [ -e "${_stamp}" ] && [ -z "$(find "${_stamp}" -mmin "+${_mins}" 2>/dev/null)" ] && _alert=NO
  # Nothing to ask while the snapshot and the alert are both inside their cooldowns.
  _sql_snapshot_skip sql && [ "${_alert}" = "NO" ] && return 0
  _sql_calls_held && return 0
  # SHOW PROCESSLIST, not the information_schema view: the view takes InnoDB's
  # dictionary mutex on every read, so in the very stall this looks for it
  # would wait with the sites, and each run would leave one more root
  # connection stuck behind it. Counted by column position (Id, User, Host, db,
  # Command, Time); a warning line has no numeric Id and is never counted.
  _out=$(_sql_call 10 mysql --connect-timeout=3 -BNe "SHOW PROCESSLIST" 2>&1)
  _rc=$?
  _n=""
  if [ "${_rc}" -eq 0 ]; then
    _n=$(awk -F '\t' -v s="${_SQL_STALL_SECS}" '$1 ~ /^[0-9]+$/ && $5 !~ /^(Sleep|Daemon|Binlog Dump|Binlog Dump GTID|Killed)$/ && $6 ~ /^[0-9]+$/ && $6 + 0 >= s && $2 !~ /^(root|system user|event_scheduler)$/ { c++ } END { print c + 0 }' <<< "${_out}")
  fi
  if [ "${_rc}" -eq 124 ] \
    || { [ "${_rc}" -ne 0 ] && [[ "${_out}" =~ ERROR\ (2002|2003|2006|2013|1040|1135) ]]; }; then
    # No answer in time, no connection taken or kept (a full backlog, a
    # drop before the greeting, no connection or thread left even for root)
    # while mysqld runs.
    _why="sql-noanswer"
  elif [ "${_rc}" -eq 0 ] && [[ "${_n}" =~ ^[0-9]+$ ]] && (( 10#${_n} >= _SQL_STALL_COUNT )); then
    _why="sql-stall"
  fi
  [ -n "${_why}" ] || return 0
  # A heal below may restart the server: the snapshot reads the box first.
  _sql_snapshot_skip sql || _sql_snapshot_start "${_why}" wait
  [ "${_alert}" = "YES" ] || return 0
  if [ "${_why}" = "sql-stall" ]; then
    touch "${_stamp}"
    echo "$(date) STALL incident: ${_n} site queries running ${_SQL_STALL_SECS}s or longer while MySQL answers its ping" >> ${_pthOml}
  elif _mysql_is_answering; then
    touch "${_stamp}"
    echo "$(date) STALL incident: MySQL answers its ping but its process list did not come back within 10 s" >> ${_pthOml}
  else
    # Not answering at all: the down path heals and mails that.
    return 0
  fi
  _incident_email_report "STALL: MySQL answers but its queries wait" "mysql-stall"
  echo >> ${_pthOml}
}

_mysql_high_load() {

  # Get the current 1-minute load average
  _LOAD=$(awk '{print $1}' /proc/loadavg)

  # Get the mysqld process ID
  _MYSQL_PID=$(pidof mysqld)

  # Count threads for the mysqld process (subtracting the header)
  _MYSQL_THREADS=$(ps -T -p "${_MYSQL_PID}" | tail -n +2 | wc -l)

  echo "Current load average: ${_LOAD}"
  echo "Current MySQL thread count: ${_MYSQL_THREADS}"

  # Compare against thresholds; use bc for floating point comparison
  if (( $(echo "${_LOAD} > ${_LOAD_THRESHOLD}" | bc -l) )) && [ "${_MYSQL_THREADS}" -gt "${_THREAD_THRESHOLD}" ]; then
    echo "High load and excessive MySQL threads detected. Restarting MySQL..."
    # Gated like the busy path below: a Provision task churns connections and
    # threads by design, and restarting under it loses the task's work. The DOWN
    # path (_mysql_health_check_fix) stays UNgated on purpose -- a server that
    # fails four live probes is a real outage and must be healed regardless.
    if ! _provision_running; then
      _sql_restart "HIGH LOAD MySQL"
    else
      echo "HIGH LOAD MySQL: an Aegir/Provision task is in flight -- not restarting"
    fi
  else
    echo "System operating normally."
  fi
}

_if_mydumper_is_locked() {
  _sql_maint_held && exit 0
  _OCT_NR=$(ls /data/disk | wc -l)
  if [ -n "${_OCT_NR}" ] && [ "${_OCT_NR}" -ge 1 ]; then
    if [ "${_OCT_NR}" -ge 6 ]; then
      _MULTI_MX=$(( _OCT_NR * 3 ))
    else
      _MULTI_MX=$(( _OCT_NR * 5 ))
    fi
    if [ "${_OCT_NR}" -lt 4 ]; then
      _MULTI_MX=$(( _OCT_NR + 10 ))
    fi
  fi
  # Execution forms only: the su wrapper and its bash child both count (the
  # thresholds were set on that pair), an editor or a grep naming the script
  # never does -- the counts are the triggers of the kills below
  local _bU=""
  _bU="$(_boa_run_uids)"
  # aegir.sh runs counted by root's su of each, twice (the thresholds were set
  # on the su and its bash child): an account's own process carries any title
  _AR_C=$(pgrep -u root -U root -fc '(^|(^| )[^ ]*bash )/data/disk/[^/ ]+/aegir\.sh$' 2> /dev/null)
  _AR_C=$(( 2 * ${_AR_C:-0} ))
  _DR_C="$(pgrep -u "${_bU}" -U "${_bU}" -fc '^"?[^ ]*php[0-9]*"? (.*[ /])?drush\.php( |$)')"
  _MD_C="$(pgrep -u root -U root -fc '^[^ ]*mydumper( |$)')"
  # SIGKILL, as autoupboa's reaper sends: on SIGTERM mydumper skips the jobs
  # left, still writes its metadata and exits 0 (or 1 after a retried
  # flush), so a dump cut short would read as whole to every caller; one
  # stopped while its table flush waits was seen to hang for good after it
  # took the global read lock, holding every write on the box.
  if [ "${_MD_C}" -gt 0 ]; then
    if [ "${_AR_C}" -gt "${_MULTI_MX}" ]; then
      pkill -9 -u root -U root -f '^[^ ]*mydumper( |$)'
      pkill -u "${_bU}" -U "${_bU}" -f '(^|(^| )[^ ]*bash )/data/disk/[^/ ]+/aegir\.sh$'
      echo "$(date) TOO MANY (${_AR_C}) aegir.sh required killing mydumper" >> ${_pthOml}
      echo >> ${_pthOml}
      _incident_email_report "TOO MANY (${_AR_C}) aegir.sh required killing mydumper" "mysql-mydumper"
    fi
    if [ "${_DR_C}" -gt "${_MULTI_MX}" ]; then
      pkill -9 -u root -U root -f '^[^ ]*mydumper( |$)'
      pkill -u "${_bU}" -U "${_bU}" -f '^"?[^ ]*php[0-9]*"? (.*[ /])?drush\.php( |$)'
      echo "$(date) TOO MANY (${_DR_C}) drush.php required killing mydumper" >> ${_pthOml}
      echo >> ${_pthOml}
      _incident_email_report "TOO MANY (${_DR_C}) drush.php required killing mydumper" "mysql-mydumper"
    fi
  fi
}

_mysql_health_check_fix() {
  # A momentarily missing process/socket/pid is NOT proof of a hard outage:
  # mysqld_safe (the SysV supervisor) respawns an unexpectedly dead mysqld within
  # ~1-2s, during which the socket and pid are legitimately absent. Acting on that
  # self-healing window -- restarting a recovering DB, wiping the cache and bouncing
  # the whole web stack -- is what turned a 1s blip into a 14-minute restart storm.
  # Confirm a genuine outage with the live probe across a short grace; stand down
  # the moment the server answers. Only sustained silence counts as DOWN.
  _mysql_is_answering && return 0
  local _try
  for _try in 1 2 3 4; do
    sleep 3
    _mysql_is_answering && return 0
  done
  _sql_restart "DOWN MySQL"
}

###
### Is this box PROMOTED, or just missing its marker for a moment?
###
# A bare /root/.standby.cnf gap is NOT a promotion. 'xmass sync --live'
# treats a missing marker on its target as an accident and rewrites it on
# every run, so a gap of seconds is an ORDINARY event on a healthy mirror
# -- and every hold that follows the marker alone releases inside it. That
# is not theoretical: a measured 24 s gap cleared super_read_only here, the
# nginx watchdog then read the database as unlocked and opened the web
# tier, and the standby's own panel writes killed the replica's SQL thread
# on a duplicate key 38 s later.
#
# PROMOTED is what the cutover and the nginx watchdog already mean by it:
# the marker gone AND (a role probe that RAN CLEAN and found no replica
# config, or the cutover's promoted latch) AND no LOST-replica breadcrumb
# from second.sh over a database that is still locked. A box that still
# carries a replica config is not promoted whatever its marker says -- it
# keeps applying the source's binlog, so a local write is a divergence and
# an errant own-UUID GTID. A promotion by hand is therefore "remove the
# marker AND reset the replica", which the operator must do anyway; until
# then every hold is KEPT and the reason is logged once per episode.
#
# Cutover invariants this must not change: step 11.5 unlocks the database,
# strips the hold block and publishes the latch ITSELF while the marker is
# still present, so nothing here is waited on; step 15 then removes marker
# and latch together, and this function's release branch returns at its own
# grep because the block is already gone. A re-seed rewrites both.
_standby_role_probe() {
  # 0 = the probe RAN CLEAN and this box carries NO replica config.
  # The return code decides, never emptiness alone: 8.4 removed the SLAVE
  # dialect and 5.7 lacks the REPLICA one, so the first call legitimately
  # fails on 5.7, and a refused or dropped connection would otherwise read
  # as "no replica config" on a running replica. Sets _STANDBY_ROLE_WHY so
  # the caller's single line says which of the two answers it got.
  local _rpl _rc
  _rpl=$(_sql_call 10 mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
    -e "SHOW REPLICA STATUS\G" 2>/dev/null)
  _rc=$?
  if [ "${_rc}" -ne "0" ] && [ "${_rc}" -ne "124" ]; then
    _rpl=$(_sql_call 10 mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
      -e "SHOW SLAVE STATUS\G" 2>/dev/null)
    _rc=$?
  fi
  if [ "${_rc}" -eq "124" ]; then
    _STANDBY_ROLE_WHY="the role probe got no answer in time"
    return 1
  fi
  if [ "${_rc}" -ne "0" ]; then
    _STANDBY_ROLE_WHY="the role probe did not run clean (credentials?)"
    return 1
  fi
  if [ -n "${_rpl}" ]; then
    _STANDBY_ROLE_WHY="a replica config is still present"
    return 1
  fi
  _STANDBY_ROLE_WHY=""
  return 0
}

_standby_sro() {
  # Prints super_read_only, ON or OFF; nothing when it could not be read, and
  # returns 124 when the server did not answer in time.
  local _o
  _o=$(_sql_call 10 mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
    -sNe "SHOW VARIABLES LIKE 'super_read_only'" 2>/dev/null) || return $?
  awk '{print $2}' <<< "${_o}"
}

_standby_sql_role_cache() {
  # Stamp the read that just ran and keep its answer beside the stamp:
  # KEEP caches the reason phrase this pass computed (the next passes in
  # this minute quote the same one), RELEASE drops the file so no pass can
  # ever release on a remembered answer.
  local _stm="${1}" _ans="${2}"
  touch "${_stm}" 2>/dev/null
  if [ "${3}" = "KEEP" ]; then
    { printf '%s\n' "${_STANDBY_ROLE_WHY}" > "${_ans}"; } 2>/dev/null
  else
    rm -f "${_ans}"
  fi
  return 0
}

_standby_sql_promoted() {
  # The latch is read first because it costs one file test, and because it
  # is the answer the cutover PROVED at step 11.5. It is not the durable
  # half: second.sh reaps it as soon as the marker is gone (it only ever
  # qualifies a marker), so on a box promoted by hand the probe is what
  # answers -- which is why the probe, not the latch, is the reason logged.
  #
  # Throttled to one probe a minute, exactly like the nginx watchdog's
  # marker-gap arm and for the same reason: the half-promoted box this
  # answers on is a state the operator may leave alone for days, and at
  # nine passes a minute the two watchdogs together spent 20 to 40 mysql
  # clients a minute on it against a replica that is applying the source's
  # binlog. The nginx arm's stamp is the shared key; the reason phrase is
  # the cached answer, in a file of this script's own because the two
  # vocabularies differ (a box with no replica config and a locked DB is
  # LOCKED there, and promoted here unless second.sh's lost breadcrumb
  # says otherwise).
  #
  # Only a KEEP is ever cached. The release is the irreversible half -- it
  # clears super_read_only and strips this healer's own retry key -- so it
  # is always taken on a fresh read, and the worst a stale cache can do is
  # leave the lock on for the minute the marker arm already waits. The
  # cache is read only while the STAMP is there, and second.sh reaps that
  # stamp every minute the marker is gone, so nothing can be pinned across
  # a re-seed.
  local _stm="/run/boa_standby_role_probed.pid"
  local _ans="/run/boa_standby_sql_answer"
  [ -e "/root/.standby.cnf" ] && return 1
  if [ -e "/var/log/boa/.standby_promoted.pid" ]; then
    _STANDBY_ROLE_WHY=""
    return 0
  fi
  if [ -e "${_stm}" ] && [ -n "$(find "${_ans}" -mmin -1 2>/dev/null)" ]; then
    _STANDBY_ROLE_WHY=$(head -1 "${_ans}" 2>/dev/null)
    [ -n "${_STANDBY_ROLE_WHY}" ] && return 1
  fi
  # "No replica config" alone is not a promotion: second.sh classifies a
  # box with no config whose DB is still read-only as a LOST replica (a
  # RESET REPLICA ALL by hand, a failed re-init) and KEEPS the marker
  # there. Its breadcrumb is the discriminator this predicate cannot read
  # for itself -- super_read_only is what the release below CLEARS, so
  # testing it as evidence of promotion would be circular -- and its
  # marker-gap reap deliberately spares that breadcrumb, so it survives
  # the very gap this answers in. Honoured only while the runtime is still
  # locked: that IS the lost state, and an operator who unlocked the box
  # by hand has already answered the question the breadcrumb asks, which
  # is what lets this healer strip its own cnf block afterwards.
  if [ -e "/run/boa_standby_lost_logged.pid" ]; then
    local _lost_sro
    _lost_sro=$(_standby_sro)
    if [ "$?" -eq 124 ]; then
      _STANDBY_ROLE_WHY="super_read_only was not answered in time"
      _standby_sql_role_cache "${_stm}" "${_ans}" KEEP
      return 1
    fi
    if [ "${_lost_sro}" != "OFF" ]; then
      _STANDBY_ROLE_WHY="there is no replica config but the DB is still locked -- a LOST replica, never promoted (second.sh); reset the replica, then remove /run/boa_standby_lost_logged.pid, or clear super_read_only by hand"
      _standby_sql_role_cache "${_stm}" "${_ans}" KEEP
      return 1
    fi
  fi
  if _standby_role_probe; then
    _standby_sql_role_cache "${_stm}" "${_ans}" RELEASE
    return 0
  fi
  _standby_sql_role_cache "${_stm}" "${_ans}" KEEP
  return 1
}

_standby_sql_hold() {
  # DB half of the passive-mirror hold (2026-08-25 ruling): super_read_only
  # refuses DDL/DML from every connection including root while exempting the
  # replication appliers -- the only MECHANICAL guard for local writes on a
  # replica (gate-by-gate found two escapees after the previous audit wave).
  # xmass sets it at init and clears it at promotion; this loop is the
  # drift-healer in BOTH directions and the RETROFIT for standing mirrors
  # built by pre-hold bytes (their cnf lacks the block -- append it once and
  # lock the runtime, no hands on the box).
  #
  # Stands down while an xmass window is in flight -- xmass itself drives
  # this lock through the init and the cutover, and the watchdog must not
  # fight its own tool. The WEB hold does not share this signal: it follows
  # the database, so an init never opens a mirror's web tier; do not
  # re-align the two. Also stands down whenever the server is not answering
  # (never poke a recovering DB). serve.cnf does NOT exempt: serve is a
  # web-only preview, never a write channel.
  # Ten minutes LONGER than second.sh honours the same signal: at its 2880
  # that watchdog drops the leftover marker of a promoted box, once a minute,
  # while this one runs many times a minute -- on a shared ceiling the
  # retrofit below won the race and locked a promoted production database
  # whose cutover had parked with the marker still present.
  [ -n "$(find /run/boa_xmass_init.pid /root/.standby.init.pid -mmin -2890 2>/dev/null)" ] && return 0
  local _cnf="" _d _sro _rc _inc_dir
  # The dir my.cnf ACTUALLY reads first (same parse as the xmass writer) --
  # a box whose include layout changed across a Percona upgrade can carry a
  # stale twin in an unread candidate dir.
  _inc_dir=$(grep -hE '^[[:space:]]*!includedir[[:space:]]' /etc/mysql/my.cnf 2>/dev/null \
    | head -1 \
    | sed -E 's/^[[:space:]]*!includedir[[:space:]]+//; s#/[[:space:]]*$##; s/[[:space:]]*$//')
  for _d in "${_inc_dir}" /etc/mysql/conf.d /etc/mysql/percona-server.conf.d \
    /etc/mysql/mysql.conf.d /etc/mysql; do
    [ -n "${_d}" ] || continue
    if [ -r "${_d}/xmass_gtid.cnf" ]; then
      _cnf="${_d}/xmass_gtid.cnf"
      break
    fi
  done
  # File tests are all a NORMAL box ever pays here: no cnf, or no marker and
  # no hold block, means nothing to do -- the mysql ping happens only when a
  # branch below will actually act.
  [ -z "${_cnf}" ] && return 0
  if [ ! -e "/root/.standby.cnf" ] \
    && ! grep -q "xmass-standby-hold" "${_cnf}" 2>/dev/null; then
    return 0
  fi
  _sql_calls_held && return 0
  _mysql_is_answering || return 0
  if [ -e "/root/.standby.cnf" ]; then
    # The marker is back (the sync restores it, or an init rewrote it): the
    # kept-hold episode is over, and a leaked stamp would swallow the next
    # one's line.
    [ -e "/run/boa_standby_sqlkept_logged.pid" ] \
      && rm -f /run/boa_standby_sqlkept_logged.pid
    # HOLD: assert runtime, and persist across restarts/reboots via the cnf.
    # Only a box that IS an xmass replica carries xmass_gtid.cnf (checked
    # above); never lock a box whose replication this tool did not set up.
    if ! grep -q "xmass-standby-hold" "${_cnf}" 2>/dev/null; then
      # Retrofit path for standing mirrors built by pre-hold bytes -- never
      # on a box the cutover PROMOTED. Step 11.5 strips the block while the
      # marker is still there (step 15 not reached yet, a parked resume, a
      # removal that could not be confirmed) and leaves a line saying so;
      # once the in-flight signal has aged out, a re-append here would lock
      # a promoted production database again -- and its web tier with it,
      # since the web hold follows this lock. Keyed on that line, not on a
      # role probe: a mirror that lost its replica config must still be
      # converted and locked, and a probe cannot tell the two apart.
      if grep -q "xmass-promoted-unlock" "${_cnf}" 2>/dev/null; then
        if [ ! -e "/run/boa_standby_noretrofit_logged.pid" ]; then
          touch /run/boa_standby_noretrofit_logged.pid
          echo "$(date) SQL replication standby: marker present on a box the cutover already promoted (hold block stripped at promotion) -- NOT locking it; the marker is a leftover, VERIFY THIS BOX" >> ${_pthOml}
        fi
        return 0
      fi
      rm -f /run/boa_standby_noretrofit_logged.pid
      # The cnf is [mysqld]-scoped to the end of file, so appending stays in
      # section.
      {
        echo "# xmass-standby-hold (cleared at promotion)"
        echo "read_only                    = ON"
        echo "super_read_only              = ON"
      } >> "${_cnf}"
      echo "$(date) SQL replication standby: persisted super_read_only in ${_cnf}" >> ${_pthOml}
    elif [ -e "/run/boa_standby_noretrofit_logged.pid" ]; then
      # The block is back (a re-seed rewrote the cnf): the episode the stamp
      # belongs to is over, and a leaked stamp would swallow the next one's
      # line. second.sh reaps it when the marker goes.
      rm -f /run/boa_standby_noretrofit_logged.pid
    fi
    _sro=$(_standby_sro)
    _rc=$?
    if [ "${_rc}" -eq 124 ]; then
      echo "$(date) SQL replication standby: super_read_only not answered in time -- hold NOT asserted, retrying in a minute" >> ${_pthOml}
    elif [ -z "${_sro}" ]; then
      # The liveness probe counts an auth error as alive (it is), so an
      # unreadable variable here means broken credentials -- a mechanical
      # guard must never fail SILENTLY.
      echo "$(date) SQL replication standby: super_read_only unreadable (credentials?) -- hold NOT asserted" >> ${_pthOml}
    elif [ "${_sro}" != "ON" ]; then
      # lock_wait_timeout bounds the wait SET GLOBAL read_only takes on
      # in-flight transactions -- an unbounded wait from a per-minute cron
      # would pile up wedged watchdog runs behind one long transaction. Each
      # of the two takes two locks in a row, so the call's own limit is above
      # four such waits: it is for a server that stopped answering.
      _sql_call 45 mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
        -e "SET SESSION lock_wait_timeout=10; SET GLOBAL read_only=ON; SET GLOBAL super_read_only=ON;" 2>/dev/null
      # Verify the flip landed -- a timed-out SET errors silently above and
      # the next pass retries; log truthfully either way. A call left
      # unanswered is not followed by another one.
      _sro=""
      _sql_calls_held || _sro=$(_standby_sro)
      if [ "${_sro}" = "ON" ]; then
        echo "$(date) SQL replication standby: locked DB read-only (super_read_only=ON)" >> ${_pthOml}
      else
        echo "$(date) SQL replication standby: lock attempt did NOT land (readback '${_sro:-empty}') -- retrying next pass" >> ${_pthOml}
      fi
    fi
  else
    # RELEASE: only ever on a box whose cnf carries OUR hold block -- a
    # deliberate operator read_only on a non-mirror box is not ours to
    # clear -- and only on a box that reads as PROMOTED. Handles a
    # promotion by hand (marker removed AND the replica reset, no cutover
    # ran) and any cutover interrupted between steps 11.5 and 15. The cnf
    # strip happens ONLY after the runtime readback proves the unlock
    # landed: the block is this healer's only retry key, and stripping it
    # on a failed unlock would leave the box read-only forever with
    # nothing left to notice.
    grep -q "xmass-standby-hold" "${_cnf}" 2>/dev/null || return 0
    if ! _standby_sql_promoted; then
      # KEEP: a marker gap on a box that is still a replica. Everything
      # stays as it is -- the runtime lock is untouched (so local writes
      # keep being refused) and the cnf block stays, which is both the
      # retry key and what re-locks the box across a mysqld restart. The
      # sync puts the marker back within seconds and the hold path above
      # resumes. Logged once per episode: this loop runs many times a
      # minute and the state lasts as long as the operator leaves it.
      if [ ! -e "/run/boa_standby_sqlkept_logged.pid" ]; then
        touch /run/boa_standby_sqlkept_logged.pid
        echo "$(date) SQL standby hold KEPT: marker gone but ${_STANDBY_ROLE_WHY} -- not a promotion (reset the replica to promote by hand; xmass sync restores the marker)" >> ${_pthOml}
      fi
      return 0
    fi
    rm -f /run/boa_standby_sqlkept_logged.pid
    _sql_call 10 mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
      -e "SET GLOBAL super_read_only=OFF; SET GLOBAL read_only=OFF;" 2>/dev/null
    _sro=""
    _sql_calls_held || _sro=$(_standby_sro)
    if [ "${_sro}" = "OFF" ]; then
      sed -i '/xmass-standby-hold/,+2d' "${_cnf}" 2>/dev/null
      echo "$(date) SQL standby hold released: super_read_only cleared (marker gone and this box reads as promoted)" >> ${_pthOml}
    else
      echo "$(date) SQL standby release: unlock readback '${_sro:-empty}' not OFF -- keeping the cnf block for retry" >> ${_pthOml}
    fi
  fi
}

_trust_creators_retrofit() {
  # Wherever xmass writes binlog_format=ROW its conf also carries
  # log_bin_trust_function_creators=1: with the binary log on, a site's own
  # login creates its triggers and functions only with it (ERROR 1419). xmass
  # init writes the line; a conf written before gets it here, never ahead of
  # a replica: a replica at 0 behind a source at 1 stops its applier on the
  # first non-deterministic function a site creates (ERROR 1418). So a
  # standby takes it at once (nothing replicates from it), the active of an
  # xmass pair leaves it to xmass's own sync pass, which sets its mirror
  # first, and any other box takes it only while no replica reads its binary
  # log. Above the hold block, which every strip removes by position. A conf
  # carrying any spelling of the line, any value, costs one grep.
  [ -n "$(find /run/boa_xmass_init.pid /root/.standby.init.pid -mmin -2890 2>/dev/null)" ] && return 0
  local _cnf="" _d _inc_dir _pl _v
  local _re='^[[:space:]]*(loose[-_])?log[-_]bin[-_]trust[-_]function[-_]creators[[:space:]]*='
  _inc_dir=$(grep -hE '^[[:space:]]*!includedir[[:space:]]' /etc/mysql/my.cnf 2>/dev/null \
    | head -1 \
    | sed -E 's/^[[:space:]]*!includedir[[:space:]]+//; s#/[[:space:]]*$##; s/[[:space:]]*$//')
  for _d in "${_inc_dir}" /etc/mysql/conf.d /etc/mysql/percona-server.conf.d \
    /etc/mysql/mysql.conf.d /etc/mysql; do
    [ -n "${_d}" ] || continue
    if [ -r "${_d}/xmass_gtid.cnf" ]; then
      _cnf="${_d}/xmass_gtid.cnf"
      break
    fi
  done
  [ -z "${_cnf}" ] && return 0
  grep -qE "${_re}" "${_cnf}" 2>/dev/null && return 0
  _sql_calls_held && return 0
  if [ ! -e "/root/.standby.cnf" ]; then
    grep -qE '^_XMASS_PHASE="?(init|syncing|cutover|rename-failed)"?[[:space:]]*$' \
      /data/conf/xmass_state.cnf 2>/dev/null && return 0
    _mysql_is_answering || return 0
    # An answer cut short is no answer: "no replica reads this" needs a whole
    # list, and the status says whether it is one.
    _pl=$(_sql_call 10 mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
      -BNe "SHOW PROCESSLIST" 2>/dev/null) || return 0
    [ -n "${_pl}" ] || return 0
    grep -q 'Binlog Dump' <<< "${_pl}" && return 0
  else
    _mysql_is_answering || return 0
  fi
  # The runtime first: the conf line is this healer's only retry key, so it
  # goes on only once the server reads 1.
  _sql_call 10 mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
    -e "SET GLOBAL log_bin_trust_function_creators=1" 2>/dev/null
  _sql_calls_held && return 0
  _v=$(_sql_call 10 mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
    -BNe "SELECT @@GLOBAL.log_bin_trust_function_creators" 2>/dev/null)
  if [ "${_v}" = "1" ] \
    && awk -v l='log_bin_trust_function_creators = 1' \
      '!d && /xmass-standby-hold/ {print l; d=1} {print} END {if (!d) print l}' \
      "${_cnf}" > "${_cnf}.trust" \
    && chmod 644 "${_cnf}.trust" && mv -f "${_cnf}.trust" "${_cnf}" \
    && grep -qE "${_re}" "${_cnf}"; then
    rm -f /run/boa_trust_creators_failed_logged.pid
    echo "$(date) trust-creators: log_bin_trust_function_creators=1 set and added to ${_cnf}" >> ${_pthOml}
  else
    rm -f "${_cnf}.trust"
    if [ ! -e "/run/boa_trust_creators_failed_logged.pid" ]; then
      touch /run/boa_trust_creators_failed_logged.pid
      echo "$(date) trust-creators: could not set log_bin_trust_function_creators=1 (runtime reads '${_v:-empty}') or add it to ${_cnf} -- retrying each pass" >> ${_pthOml}
    fi
  fi
}

_event_scheduler_state() {
  # Prints "<@@event_scheduler> <scheduler threads>"; returns 1 and prints
  # nothing when the read fails, so a refused connection never reads as a
  # missing thread. The thread is the event_scheduler Daemon row; -B escapes
  # newlines inside a query's text, so every row is one line. With
  # super_read_only on, MySQL stops the scheduler thread by design and starts
  # it again when the lock lifts, so the state reads LOCKED, never ON.
  local _out
  _out=$(_sql_call 15 mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
    -BNe "SELECT @@GLOBAL.event_scheduler; SELECT @@GLOBAL.super_read_only; SHOW PROCESSLIST" \
    2>/dev/null) || return 1
  [ -n "${_out}" ] || return 1
  awk -F'\t' 'NR == 1 {s = $1; next}
    NR == 2 {ro = $1; next}
    $2 == "event_scheduler" && $5 == "Daemon" {n++}
    END {if (ro == 1) s = "LOCKED"; print s, n + 0}' <<< "${_out}"
}

_event_scheduler_rearm() {
  # MySQL ends its event scheduler thread on an error met while scheduling
  # an event (one seen: "Unable to schedule event: Deadlock found when trying
  # to get lock", during a nightly dump) and leaves @@event_scheduler reading
  # ON, so every event on the box stops and nothing says so. ON with no
  # scheduler thread, read twice a few seconds apart, is that state; OFF then
  # ON starts the thread again. SET GLOBAL is not binlogged: a replica sees
  # nothing of it. OFF and DISABLED are how the box is meant to run and are
  # left alone, as is a box held read-only (state LOCKED). Stands down on a
  # standby, inside an init or promotion window, while a cutover holds the
  # scheduler off (its record), and while a backup dump runs: a thread
  # started under the dump's locks can meet them again, and the first pass
  # after the dump re-arms it. One probe a minute.
  [ -e "/root/.standby.cnf" ] && return 0
  [ -n "$(find /run/boa_xmass_init.pid /root/.standby.init.pid -mmin -2890 2>/dev/null)" ] && return 0
  [ -e "/run/boa_xmass_events_off.pid" ] && return 0
  [ -n "$(find /run/boa_sql_backup.pid /run/boa_sql_cluster_backup.pid -mmin -1440 2>/dev/null)" ] && return 0
  local _stm="/run/boa_event_scheduler_probed.pid"
  local _flg="/run/boa_event_scheduler_failed_logged.pid"
  local _st
  [ -n "$(find "${_stm}" -mmin -1 2>/dev/null)" ] && return 0
  _sql_calls_held && return 0
  touch "${_stm}" 2>/dev/null
  _st=$(_event_scheduler_state) || return 0
  if [ "${_st}" != "ON 0" ]; then
    # The thread is back, or the scheduler is not meant to run: an earlier
    # failed re-arm's episode is over.
    rm -f "${_flg}"
    return 0
  fi
  sleep 3
  _st=$(_event_scheduler_state) || return 0
  [ "${_st}" = "ON 0" ] || return 0
  # From here on the state is asked again whatever the calls say: an OFF that
  # landed without its ON would otherwise read as the way the box is run.
  _sql_call 30 mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
    -e "SET GLOBAL event_scheduler=OFF; SET GLOBAL event_scheduler=ON" &> /dev/null
  sleep 1
  _st=$(_event_scheduler_state)
  if [ "${_st%% *}" = "OFF" ]; then
    # The OFF landed and the ON did not: ask once more rather than leave
    # the scheduler off.
    _sql_call 30 mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
      -e "SET GLOBAL event_scheduler=ON" &> /dev/null
    sleep 1
    _st=$(_event_scheduler_state)
  fi
  if [ "${_st%% *}" = "ON" ] && [ "${_st##* }" != "0" ]; then
    rm -f "${_flg}"
    echo "$(date) event scheduler: read ON with no scheduler thread, so no event ran; re-armed (OFF, then ON), the thread is back" >> ${_pthOml}
  elif [ ! -e "${_flg}" ]; then
    touch "${_flg}"
    echo "$(date) event scheduler: read ON with no scheduler thread, so no event ran; OFF then ON did not bring it back (reads '${_st:-nothing}'; if OFF, set it ON by hand) -- retrying each minute while it reads ON" >> ${_pthOml}
    _incident_email_report "event scheduler stopped and could not be re-armed" "mysql-events"
  fi
}

### Main start here

if [ -x "/etc/init.d/mysql" ] \
  && [ -x "/usr/sbin/mysqld" ] \
  && [ ! -e "/run/boa_mysql_auto_healing.pid" ] \
  && [ ! -e "/run/max_load.pid" ] \
  && [ ! -e "/run/critical_load.pid" ] \
  && [ ! -e "/run/mysql_restart_running.pid" ]; then
  _mysql_health_check_fix
fi

if [ -x "/etc/init.d/mysql" ] \
  && pgrep -x mysqld >/dev/null 2>&1 \
  && [ ! -e "/run/boa_mysql_auto_healing.pid" ] \
  && [ ! -e "/run/mysql_restart_running.pid" ]; then
  _sql_stall_snapshot
  _standby_sql_hold
  _trust_creators_retrofit
  _event_scheduler_rearm
  _mysql_high_load
  _sql_busy_detection
  _mysql_flush_hosts
  if (( $(pgrep -u root -U root -fc '^[^ ]*mydumper( |$)') > 0 )) && (( $(pgrep -u root -U root -fc '(^|(^| )[^ ]*bash )/var/xdrago/mysql_backup\.sh( |$)') > 0 )); then
    sleep 5
    _if_mydumper_is_locked
  fi
  if ! _sql_calls_held; then
    nohup /var/xdrago/monitor/check/sqlcheck.sh > /dev/null 2>&1 &
  fi
fi

if [ -e "/run/boa_sql_backup.pid" ] \
  || [ -e "/run/boa_sql_cluster_backup.pid" ] \
  || [ -e "/run/boa_mysql_auto_healing.pid" ] \
  || [ -e "/run/mysql_restart_running.pid" ]; then
  _SQL_CTRL=NO
else
  _SQL_CTRL=YES
fi

if [ "${_SQL_CTRL}" = "YES" ] \
  && [ ! -e "/run/max_load.pid" ] \
  && [ ! -e "/run/critical_load.pid" ]; then
  for _iteration in {1..3}; do
    _mysql_proc_control "${_SQL_MAX_TTL}" || break
    sleep 15
  done
fi

echo DONE!
exit 0

