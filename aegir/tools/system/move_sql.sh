#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

[ -e "/root/.proxy.cnf" ] && exit 0

# shellcheck disable=SC1091
[ -e "/root/.barracuda.cnf" ] && source /root/.barracuda.cnf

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

_NOW=$(date +%y%m%d-%H%M%S)
_NOW=${_NOW//[^0-9-]/}

_create_locks() {
  # NB: do NOT drop the page/dentry/inode cache here. A restart must not evict the
  # box-wide cache -- on a busy box that forces cold re-reads and a stampede, which
  # is one of the amplifiers behind the observed restart storm. Genuine memory pressure
  # is handled by the OOM path, not by every MySQL restart.
  echo "Creating locks..."
  : > /run/boa_wait.pid
  : > /run/fmp_wait.pid
  : > /run/restarting_fmp_wait.pid
  : > /run/mysql_restart_running.pid
}

_remove_locks() {
  echo "Removing locks..."
  [ -e "/run/boa_wait.pid" ] && rm -f /run/boa_wait.pid
  rm -f /run/fmp_wait.pid
  rm -f /run/restarting_fmp_wait.pid
  rm -f /run/mysql_restart_running.pid
}

_check_running() {
  if [ -e "/run/mysql_restart_running.pid" ]; then
    echo "MySQLD restart procedure in progress?"
    echo "Nothing to do, let's quit now. Bye!"
    exit 1
  fi
}

# AppArmor judges the path a link resolves to: with /var/lib/mysql a link onto
# a folder of the attached mount, the MySQL profiles allow that folder through
# their local include. Each local file is always there (a profile names it):
# BOA's lines sit between its markers, anything else in it is left as it is,
# and a real folder at the path leaves no BOA lines. Prints CHANGED when a
# file changed.
_apparmor_mysql_local() {
  local _r="" _p _f _old _new _blk=""
  [ -d /etc/apparmor.d ] || return 0
  mkdir -p /etc/apparmor.d/local 2> /dev/null || return 0
  if [ -L /var/lib/mysql ]; then
    _r="$(readlink -f /var/lib/mysql 2> /dev/null)"
    { [[ "${_r}" =~ ^(/[A-Za-z0-9._-]+)+$ ]] && [ "${_r}" != "/var/lib/mysql" ] && [ -d "${_r}" ]; } || _r=""
  fi
  [ -z "${_r}" ] || _blk="# BOA: the database folder BEGIN"$'\n'"  ${_r}/ rwk,"$'\n'"  ${_r}/** rwk,"$'\n'"# BOA: the database folder END"
  for _p in usr.sbin.mysqld usr.bin.mysqld_safe usr.bin.mysql; do
    _f="/etc/apparmor.d/local/${_p}"
    _old=""
    [ ! -f "${_f}" ] || _old="$(cat "${_f}" 2> /dev/null)"
    _new="$(printf '%s\n' "${_old}" | sed '/^# BOA: the database folder BEGIN$/,/^# BOA: the database folder END$/d')"
    if [ -n "${_blk}" ]; then
      [ -z "${_new}" ] && _new="${_blk}" || _new="${_new}"$'\n'"${_blk}"
    fi
    if [ ! -f "${_f}" ] || [ "${_new}" != "${_old}" ]; then
      printf '%s\n' "${_new}" > "${_f}.boa.$$" && mv -f "${_f}.boa.$$" "${_f}" && echo CHANGED
    fi
  done
  return 0
}

_start_sql() {
  # In a chain the stop phase already checked and still HOLDS the locks --
  # re-checking here would read our own lock as a foreign run and abort;
  # re-creating merely refreshes the marker mtimes the stand-down consumers
  # age-bound against.
  [ "$1" != "chain" ] && _check_running
  _create_locks

  _IS_MYSQLD_RUNNING=$(pgrep -x mysqld)
  if [ ! -z "${_IS_MYSQLD_RUNNING}" ]; then
    echo "MySQLD already running?"
    echo "Nothing to do. Bye!"
    _remove_locks
    # A running mysqld is the desired end state -- return/exit success. NEVER fall
    # through to rm the LIVE socket/pid below and 'service mysql start' a second
    # mysqld_safe: when mysqld_safe has already respawned mysqld between the stop
    # and start phases of a restart, that duplicate-supervisor race is what drove
    # the every-minute "mysqld_safe: 0 processes / mysqld restarted" flap observed
    # on a busy hosted box.
    [ "$1" = "chain" ] && return 0
    exit 0
  fi

  echo "Starting MySQLD again..."

  if [ -e "/run/mysqld/mysqld.pid" ] \
    || [ -e "/run/mysqld/mysqld.sock" ] \
    || [ -e "/run/mysqld/mysqlx.sock" ]; then
    rm -f /run/mysqld/mysql*
  fi
  # a folder linked since the profiles were last loaded is allowed before the
  # start: each profile the kernel holds now is loaded again, and none other
  # (a box BOA keeps AppArmor off on, or one a pass took the profiles off for
  # its run, stays as BOA left it)
  if [ -n "$(_apparmor_mysql_local)" ] && [ -r /sys/kernel/security/apparmor/profiles ] \
    && command -v apparmor_parser > /dev/null 2>&1; then
    for _aap in usr.sbin.mysqld usr.bin.mysqld_safe usr.bin.mysql; do
      [ -f "/etc/apparmor.d/${_aap}" ] || continue
      grep -q "^/${_aap//.//} (" /sys/kernel/security/apparmor/profiles 2> /dev/null || continue
      apparmor_parser -r "/etc/apparmor.d/${_aap}" &> /dev/null
    done
  fi
  service mysql start &> /dev/null
  _mysqld_wait=0
  while [ -z "${_IS_MYSQLD_RUNNING}" ] \
    || [ ! -e "/run/mysqld/mysqld.sock" ]; do
    _IS_MYSQLD_RUNNING=$(pgrep -x mysqld)
    echo "Waiting for MySQLD graceful start..."
    sleep 3
    _mysqld_wait=$(( _mysqld_wait + 1 ))
    if [ "${_mysqld_wait}" -ge 20 ]; then
      # Bounded: a start that cannot succeed (corrupt data, disk full, bad config)
      # must not spin forever holding the restart locks, which would block every
      # future auto-heal. Give up this attempt, clear the locks and let the caller
      # report it; the next monitor tick can retry.
      echo "MySQLD did not come up within ~60s -- giving up this attempt"
      _remove_locks
      [ "$1" != "chain" ] && exit 1
      return 1
    fi
  done
  echo "MySQLD started"

  _remove_locks
  echo "MySQLD start procedure completed"
  [ "$1" != "chain" ] && exit 0
  return 0
}

# An nginx kept for a configuration nginx -t rejects takes no new one and
# could not start again, so it is mailed at every report level but OFF, with
# the nginx monitor's own throttle and grace period where lock.inc has them.
_ngx_kept_mail() {
  local _L _lvl _sfx="" _hName
  _lvl="${_INCIDENT_REPORT:-MINI}"
  _lvl="${_lvl^^}"
  case "${_lvl}" in
    NO|OFF) return 0 ;;
  esac
  [ -n "${_MY_EMAIL}" ] || return 0
  command -v s-nail > /dev/null 2>&1 || return 0
  for _L in "/opt/local/bin/lock.inc" "/opt/local/lib/lock.inc"; do
    [ -r "${_L}" ] && . "${_L}" && break
  done
  if command -v _check_uptime_grace_period > /dev/null 2>&1; then
    _check_uptime_grace_period > /dev/null || return 0
  fi
  if command -v _incident_email_ratelimit > /dev/null 2>&1; then
    _incident_email_ratelimit "nginx-conf" || return 0
    if [ "${_INCIDENT_SUPPRESSED:-0}" -gt 0 ]; then
      _sfx=" (+${_INCIDENT_SUPPRESSED} more since the last alert)"
    fi
  fi
  _hName="$(cat /etc/hostname 2> /dev/null | tr -d '\n')"
  s-nail -s "Incident Report: NGX move_sql.sh: nginx -t fails, Nginx kept running${_sfx} on ${_hName} at $(date)" "${_MY_EMAIL}" < <(tail -n 200 /var/log/boa/nginx.incident.log)
}

_mysqld_answering() {
  # Local liveness probe (mirrors mysql.sh _mysql_is_answering): any reply --
  # including an auth error or a refusal for too many connections -- proves the
  # server is up. -k, because mysqladmin catches the TERM and waits on.
  case "$(timeout -k 2 5 mysqladmin -u root --connect-timeout=2 ping 2>&1)" in
    *"is alive"*|*"denied"*|*"Too many connections"*|*"max_user_connections"*) return 0 ;;
    *) return 1 ;;
  esac
}

_mysqld_no_pid_file() {
  # A server without its pid file is still starting, as a rule: crash recovery,
  # or the conversion of an older datadir, minutes to hours. The init script,
  # BOA's or the package's, signals only what that file names, so no stop
  # reaches such a server.
  pgrep -x mysqld > /dev/null 2>&1 && [ ! -e "/run/mysqld/mysqld.pid" ]
}

_mysqld_left() {
  # Those of the given pids that are still a mysqld.
  local _p _left=""
  for _p in $1; do
    pgrep -x mysqld | grep -qx "${_p}" && _left="${_left} ${_p}"
  done
  echo "${_left}"
}

_mysqld_work() {
  # The oldest mysqld as "<pid> <CPU ticks used> <bytes written>" (mirrors
  # mysql.sh); nothing when there is none.
  local _p _l="" _w
  local -a _f
  _p=$(pgrep -o -x mysqld 2> /dev/null) || return 1
  { read -r _l < "/proc/${_p}/stat"; } 2> /dev/null || return 1
  read -r -a _f <<< "${_l##*) }"
  _w=$(awk '/^write_bytes:/ {print $2}' "/proc/${_p}/io" 2> /dev/null)
  echo "${_p} $(( _f[11] + _f[12] )) ${_w:-0}"
}

_mysqld_works() {
  # True when mysqld did at least 0.2 seconds of CPU or wrote at least 1 MB
  # within ten seconds, the database watchdog's own floor: an idle or hung one
  # ticks less. True as well when it ended meanwhile.
  local _hz
  local -a _x _y
  read -r -a _x <<< "$(_mysqld_work)"
  sleep 10
  read -r -a _y <<< "$(_mysqld_work)"
  [ -n "${_x[0]}" ] && [ "${_x[0]}" = "${_y[0]}" ] || return 0
  _hz=$(getconf CLK_TCK 2> /dev/null)
  [[ "${_hz}" =~ ^[1-9][0-9]*$ ]] || _hz=100
  [ $(( (_y[1] - _x[1]) * 1000 / _hz )) -ge 200 ] \
    || [ $(( _y[2] - _x[2] )) -ge 1048576 ]
}

_mysqld_hung() {
  # The database watchdog's own bar: a server that wrote its pid file and
  # leaves five pings over some twelve seconds unanswered. One that an init
  # script is stopping does not answer either: it is hung only when it does no
  # work.
  local _try
  [ -e "/run/mysqld/mysqld.pid" ] || return 1
  _mysqld_answering && return 1
  for _try in 1 2 3 4; do
    sleep 3
    _mysqld_answering && return 1
  done
  [ -e "/run/mysqld/mysqld.pid" ] || return 1
  if pgrep -u root -U root -f '^([^ ]*/)?(ba|da)?sh (-[^ ]+ )*/etc/init\.d/mysql (stop|restart)$' > /dev/null 2>&1; then
    _mysqld_works && return 1
  fi
  return 0
}

_sql_set() {
  # One setting for a quicker shutdown. After the first one the server leaves
  # unanswered the rest are left out: they only save time, and each would wait
  # its limit with the web tier down.
  local _rc
  [ -z "${_SQL_SET_OFF}" ] || return 0
  timeout -k 2 10 mysql -u root --connect-timeout=3 -e "SET GLOBAL $1;" &> /dev/null
  _rc=$?
  if [ "${_rc}" -eq 124 ] || [ "${_rc}" -eq 137 ] \
    || { [ "${_rc}" -ne 0 ] && ! _mysqld_answering; }; then
    echo "MySQLD does not answer, the other settings are left out"
    _SQL_SET_OFF=YES
  fi
  return 0
}

_end_mysqld() {
  # Stop ONLY mysqld -- never nginx/php-fpm, never the cache. Used by the DB
  # watchdog to recover a wedged-but-present mysqld (hung/deadlocked) with minimal
  # blast radius, and by a full restart that finds one. A hung server will not
  # honour a graceful mysqladmin shutdown, so cap the graceful attempt (timeout)
  # and then force the survivor down (TERM, then KILL).
  #
  # CRITICAL: stop escalating the instant the server answers again. On a mysqld_safe
  # box the supervisor respawns a fresh mysqld within ~1-2s; hard-killing or
  # de-socketing that healthy respawn would recreate the restart flap this
  # redesign exists to prevent. So re-probe between each step and leave a live,
  # answering server alone; only clear the socket/pid when mysqld is genuinely gone.
  # A new server does not answer while it recovers, so the probe alone does not
  # spare it: the signals go only to the mysqld found here, at the beginning,
  # and not to one that is already the new one, at work on its start.
  # Returns 1 when the server answered before anything was done to it.
  local _found _left _sig
  _found=$(pgrep -x mysqld)
  if [ -z "${_found}" ]; then
    echo "MySQLD already stopped"
    return 0
  fi
  # Probe once BEFORE the stop, as this function already does after every
  # escalation step. The caller decided to restart some time ago and then spent
  # its flap-control work getting here, so the server may have recovered in
  # between -- stopping it then is a self-inflicted outage. This can only ever
  # prevent a restart, never cause one.
  if _mysqld_answering; then
    echo "MySQLD answering before stop (recovered while we waited) -- leaving it"
    return 1
  fi
  if _mysqld_no_pid_file && _mysqld_works; then
    echo "MySQLD is still starting (no pid file yet) -- leaving it"
    return 0
  fi
  echo "Stopping MySQLD (db-only) ..."
  timeout -k 5 60 service mysql stop &> /dev/null
  if _mysqld_answering; then
    echo "MySQLD answering after stop (healthy respawn) -- leaving it"
    return 0
  fi
  for _sig in TERM KILL; do
    _left=$(_mysqld_left "${_found}")
    [ -n "${_left}" ] || break
    # shellcheck disable=SC2086
    kill "-${_sig}" ${_left}
    if [ "${_sig}" = "KILL" ]; then
      sleep 2
      break
    fi
    sleep 5
    if _mysqld_answering; then
      echo "MySQLD answering after TERM (healthy respawn) -- leaving it"
      return 0
    fi
  done
  # Never de-socket a live server: only clear stale files once mysqld is truly gone.
  if [ -n "$(pgrep -x mysqld)" ]; then
    echo "MySQLD runs, a new one or one that cannot be ended -- leaving it"
    return 0
  fi
  rm -f /run/mysqld/mysql*
  echo "MySQLD stopped (db-only)"
  return 0
}

_stop_sql() {
  _check_running

  # Said before the web tier is stopped: no stop reaches this server, so there
  # is nothing to stop the sites for.
  if _mysqld_no_pid_file; then
    echo "MySQLD has no pid file (still starting?), no stop reaches it: left alone"
    [ "$1" != "chain" ] && exit 1
    return 1
  fi

  # Nginx is stopped with the database's clients, and comes back at the next
  # `webserver up` or watchdog pass. With a configuration nginx -t rejects it
  # could not start again and every site would stay down, so the running
  # nginx is kept instead (nothing starts one early). Tested the way a start
  # loads it: configtest syncs the store's copies first. Said before the
  # locks: the alert mail is held while they exist.
  local _ngx_keep="" _ngx_out
  if [ -n "$(pgrep -x nginx)" ] && ! _ngx_out=$(service nginx configtest 2>&1); then
    _ngx_keep=$(printf '%s\n' "${_ngx_out}" | grep -m1 -E '\[(emerg|alert|crit)\]' | cut -c1-300)
    _ngx_keep="${_ngx_keep:-no reason given}"
    mkdir -p /var/log/boa
    echo "$(date) NGX move_sql.sh: Nginx not stopped for the database restart, nginx -t fails (${_ngx_keep}); it keeps serving with the configuration it loaded" >> /var/log/boa/nginx.incident.log
    _ngx_kept_mail
  fi

  _create_locks

  if [ -n "${_ngx_keep}" ]; then
    echo "Nginx kept running: nginx -t fails (${_ngx_keep})"
  else
    echo "Stopping Nginx now..."
    service nginx stop &> /dev/null
    # Seeded and bounded: the variable used to start empty, so this "wait"
    # never waited at all and the kill below landed on a tier mid-shutdown.
    _IS_NGINX_RUNNING=$(pgrep -x nginx)
    _ngx_stop_wait=0
    until [ -z "${_IS_NGINX_RUNNING}" ] || [ "${_ngx_stop_wait}" -ge 30 ]; do
      echo "Waiting for Nginx graceful shutdown..."
      sleep 1
      _ngx_stop_wait=$(( _ngx_stop_wait + 1 ))
      _IS_NGINX_RUNNING=$(pgrep -x nginx)
    done
    killall nginx &> /dev/null
    echo "Nginx stopped"
  fi

  echo "Stopping all PHP-FPM instances now..."
  _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56 55 54 53"
  for e in ${_PHP_V}; do
    if [ -e "/etc/init.d/php${e}-fpm" ] && [ -e "/opt/php${e}/bin/php" ]; then
      [ -d "/var/backups/php-logs/${_NOW}" ] || mkdir -p /var/backups/php-logs/${_NOW}/
      mv -f /var/log/php/php${e}-fpm-error.log /var/backups/php-logs/${_NOW}/ &> /dev/null
      service "php${e}-fpm" force-quit &> /dev/null
    fi
  done
  _IS_FPM_RUNNING=$(pgrep -f '^php-fpm: ')
  _fpm_stop_wait=0
  until [ -z "${_IS_FPM_RUNNING}" ] || [ "${_fpm_stop_wait}" -ge 30 ]; do
    echo "Waiting for PHP-FPM graceful shutdown..."
    sleep 1
    _fpm_stop_wait=$(( _fpm_stop_wait + 1 ))
    _IS_FPM_RUNNING=$(pgrep -f '^php-fpm: ')
  done
  pkill -9 -f '^php-fpm: '
  echo "PHP-FPM stopped"

  # A hung server is not waited for with the sites down: a restart ends it the
  # way the watchdog does. A plain stop never does that, its caller may need the
  # datadir of a clean shutdown.
  if [ "$1" = "chain" ] && _mysqld_hung; then
    echo "MySQLD does not answer: restarting it as the database watchdog does"
    # One that answers after all, relieved of its clients, is stopped the
    # ordinary way: a restart was asked for.
    _end_mysqld && return 0
  fi

  # How long the stop is waited for: ten minutes, and ten more only for a server
  # that was told to stop and is still at work on it.
  local _told="" _found="" _stop_t0 _waited
  _IS_MYSQLD_RUNNING=$(pgrep -x mysqld)
  if [ ! -z "${_IS_MYSQLD_RUNNING}" ]; then
    _DB_V=$(mysql -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d"." -f1,2)
    _SQL_SET_OFF=""
    if [ ! -z "${_DB_V}" ]; then
      echo "Preparing MySQLD for quick shutdown..."
      # (Removed dead `_SQL_PSWD=$(cat /root/.my.pass.txt)` read — never
      #  referenced; the mysql -u root calls below use /root/.my.cnf
      #  implicitly.)
      _sql_set "innodb_max_dirty_pages_pct = 0"
      _sql_set "innodb_change_buffering = 'none'"
      _sql_set "innodb_buffer_pool_dump_at_shutdown = 1"
      _sql_set "innodb_io_capacity=3000"
      _sql_set "innodb_io_capacity_max=6000"
      if [ "${_DB_V}" = "5.7" ]; then
        _sql_set "innodb_buffer_pool_dump_pct = 100"
        _sql_set "innodb_buffer_pool_dump_now = ON"
      fi
    fi
    _sql_set "innodb_fast_shutdown = 1"
    echo "Stopping MySQLD now..."
    [ -e "/run/mysqld/mysqld.pid" ] && _told=YES
    _found=$(pgrep -x mysqld)
    _stop_t0=${SECONDS}
    # The init script waits ten minutes by itself; the limit is for one that
    # asks a server which does not answer.
    timeout -k 5 660 service mysql stop &> /dev/null
  else
    echo "MySQLD already stopped?"
    echo "Nothing to do. Bye!"
    [ "$1" != "chain" ] && _remove_locks
    [ "$1" != "chain" ] && exit 1
    _stop_t0=${SECONDS}
  fi

  # Bounded: a shutdown that flushes a large buffer pool legitimately takes
  # minutes, but one that never finishes must not hold the restart lock and the
  # web tier forever.
  while pgrep -x mysqld > /dev/null 2>&1; do
    # A restart is through with the old server once another one runs in its
    # place, launched by a restart beside this one. A stop wants none at all.
    [ "$1" = "chain" ] && [ -z "$(_mysqld_left "${_found}")" ] && break
    _waited=$(( SECONDS - _stop_t0 ))
    if [ -z "${_told}" ] || [ "${_waited}" -ge 1200 ] \
      || { [ "${_waited}" -ge 600 ] && ! _mysqld_works; }; then
      echo "$(date) MySQLD did not stop within ${_waited} seconds -- giving up this attempt" >> /var/log/boa/mysql.incident.log
      [ "$1" != "chain" ] && _remove_locks
      [ "$1" != "chain" ] && exit 1
      return 1
    fi
    echo "Waiting for MySQLD graceful shutdown..."
    sleep 3
  done
  # Only with no mysqld left: without its pid file a live one reads as
  # starting, and the watchdog would never heal it.
  [ -n "$(pgrep -x mysqld)" ] || rm -f /run/mysqld/mysql*
  echo "MySQLD stopped"

  [ "$1" != "chain" ] && _remove_locks
  echo "MySQLD stop procedure completed"
  [ "$1" != "chain" ] && exit 0
  return 0
}

_re_start_sql() {
  # Status 1 when the server that ran was not ended, so nothing was restarted,
  # and when the new one did not come up in the time a start is given.
  local _rc=0
  _stop_sql "chain" || _rc=1
  _start_sql "chain" || _rc=1
  _remove_locks
  exit "${_rc}"
}

_stop_mysqld_only() {
  _check_running
  _create_locks
  _end_mysqld
  [ "$1" != "chain" ] && _remove_locks
  return 0
}

_re_start_mysqld_only() {
  _stop_mysqld_only "chain"
  _start_sql "chain"
  _remove_locks
  exit 0
}

case "$1" in
  restart)   _re_start_sql ;;
  start)     _start_sql "only" ;;
  stop)      _stop_sql "only" ;;
  dbrestart) _re_start_mysqld_only ;;
  *)         _re_start_sql
  ;;
esac


