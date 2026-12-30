#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

_pthOml="/var/log/boa/php.incident.log"

# Default before the cnf source below so the cnf value wins; the
# variable is the supported switch, the /etc/boa flag stays honoured
# for one release while fleets converge.
_ALLOW_PHP_FPM_RELOAD=NO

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

# A pool's worker output reaches these master logs as
#   WARNING: [pool NAME] child PID said into stderr: "..."
# (catch_workers_output). That text is the site's own, so no check below may
# act on it: each one drops worker lines before matching the master's messages.
_FPM_WORKER_LINE=' child [0-9]+ said into std(err|out): '

# Seconds a process has run, from the kernel's start ticks: the process's
# against those of a subshell made now (field 22 of each stat line, read
# after the name, which may hold spaces or parentheses). Never ps's figure:
# procps 4.0.0 to 4.0.4 give a process that starts while ps reads the table
# an age of 4123168608 seconds, and in a container that shows its own
# uptime (lxcfs) every ps age is short by the time the host ran first, or
# wraps the same way. Prints nothing when the process is gone.
_proc_age() {
  local _s="" _p="" _n="" _hz="" _f=()
  [[ "${1}" =~ ^[0-9]+$ ]] || return 1
  read -r _s 2> /dev/null < "/proc/${1}/stat" || return 1
  read -r -a _f 2> /dev/null <<< "${_s##*) }"
  _p="${_f[19]}"
  _n=$(read -r _s 2> /dev/null < /proc/self/stat || exit 1
    read -r -a _f 2> /dev/null <<< "${_s##*) }"
    echo "${_f[19]}")
  [[ "${_p}" =~ ^[0-9]+$ ]] && [[ "${_n}" =~ ^[0-9]+$ ]] || return 1
  _hz=$(getconf CLK_TCK 2> /dev/null)
  [[ "${_hz}" =~ ^[1-9][0-9]*$ ]] || _hz=100
  [ "${_n}" -ge "${_p}" ] || _n="${_p}"
  echo $(( (_n - _p) / _hz ))
}

# The last 500 lines each master wrote itself. Read from a wider tail, so a
# burst of worker output cannot push a master message out of the window.
_fpm_master_tail() {
  local _f _rc=0
  for _f in /var/log/php/php*-fpm-error.log; do
    [ -f "${_f}" ] || continue
    # 1 when the last tail could not write its lines (a full /run for the
    # kept copy below): every log's, not only the last one's
    tail --lines=20000 "${_f}" 2>/dev/null \
      | grep -v -E "${_FPM_WORKER_LINE}" | tail --lines=500 || _rc=1
  done
  return "${_rc}"
}

# _fpm_master_tail's output as a file, _FPM_TAIL_F, read again only when a
# log changed. Two checks read it on every pass, several passes a minute,
# three programs per version's log each time, nearly always to find what the
# read before found. One stat of the logs (name, inode, size, change time)
# keys the copy kept in /run: a log that moved, grew, shrank or was written
# reads them all again. The checks grep the very bytes they grepped before.
_fpm_master_tail_file() {
  local _ck="/run/boa-php-fpm-tail.key" _key="" _old=""
  local -a _fl=( /var/log/php/php*-fpm-error.log )
  _FPM_TAIL_F="/run/boa-php-fpm-tail.txt"
  _key="$(stat -c '%n %i %s %z' -- "${_fl[@]}" 2> /dev/null)"
  if [ -n "${_key}" ] && [ -f "${_ck}" ] && [ ! -L "${_ck}" ] \
    && [ -f "${_FPM_TAIL_F}" ] && [ ! -L "${_FPM_TAIL_F}" ]; then
    LC_ALL=C IFS= read -r -d '' _old < "${_ck}"
    [ "${_old}" = "${_key}" ] && return 0
  fi
  rm -f "${_ck}"
  if ! { ( umask 077; _fpm_master_tail > "${_FPM_TAIL_F}.$$" ) \
    && mv -f "${_FPM_TAIL_F}.$$" "${_FPM_TAIL_F}"; }; then
    rm -f "${_FPM_TAIL_F}.$$" "${_FPM_TAIL_F}"
    return 1
  fi
  if [ -n "${_key}" ]; then
    ( umask 077; printf '%s' "${_key}" > "${_ck}.$$" ) \
      && mv -f "${_ck}.$$" "${_ck}"
    rm -f "${_ck}.$$"
  fi
  return 0
}

# The count of the master's lines holding $1, from the kept copy, or from a
# fresh read when the copy could not be written.
_fpm_master_hits() {
  if _fpm_master_tail_file; then
    grep -c "$1" "${_FPM_TAIL_F}"
  else
    _fpm_master_tail | grep -c "$1"
  fi
}

: "${_FPM_COOLDOWN_SECS:=30}"

_NOW=$(date +%y%m%d-%H%M%S)
_NOW=${_NOW//[^0-9-]/}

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
  if [ -n "${_MY_EMAIL}" ] && [ "${_INCIDENT_REPORT}" = "ALL" ]; then
    # One alert per cooldown, not one per pass. A service that keeps failing
    # used to send a mail every time a watchdog acted, which buries the signal
    # exactly when it matters most. Nothing is lost: every incident is still
    # written to the log below, and the mail body is the tail of that log, so
    # the next alert that does go out carries the ones that did not. An older
    # lock.inc without the helper simply sends as before.
    local _sfx=""
    if command -v _incident_email_ratelimit >/dev/null 2>&1; then
      if ! _incident_email_ratelimit "${2:-php}"; then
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

# A reload of PHP version $1 refused, logged by the first error line of $2
# (what the config test or the init script printed).
_fpm_refused_log() {
  local _o _w="its config test fails"
  _o=$(printf '%s\n' "${2}" | grep -m1 'ERROR:' | sed -E 's/^\[[^]]*\][[:space:]]*//')
  case "${_o}" in
    *" still serves "*) _w="another PHP version still serves a pool's socket" ;;
  esac
  echo "$(date) php${1}-fpm reload refused: ${_w} (${_o:-the test printed nothing}); the running master keeps the config it read" >> ${_pthOml}
}

# PHP version $1's FPM reloaded unless its config fails the test, run with the
# options its init script starts the master with. A reload makes the master
# read every file again and a config that fails ends it, so none is sent: the
# master keeps serving on what it read. The init script runs the test again,
# with the users and groups the pools name, which PHP-FPM's own test resolves
# only from PHP 8.3 on; its refusal is logged the same way.
_fpm_reload_one() {
  local _o
  if [ -x "/opt/php${1}/sbin/php-fpm" ] \
    && ! _o=$("/opt/php${1}/sbin/php-fpm" -t --fpm-config "/opt/php${1}/etc/php${1}-fpm.conf" \
      -c "/opt/php${1}/etc/php${1}.ini" 2>&1); then
    _fpm_refused_log "${1}" "${_o}"
    return 1
  fi
  _o=$(service "php${1}-fpm" reload 2>&1) && return 0
  case "${_o}" in
    *" refused: "*) _fpm_refused_log "${1}" "${_o}"; return 1 ;;
  esac
  return 0
}

_fpm_logs_reopen() {
  # The running master of version ${1} reopens its logs and reads nothing
  # else. Only that version's own binary gets the signal: a stale pid file
  # can name any process, which SIGUSR1 would end.
  local _p _x
  _p=$(tr -dc '0-9' 2> /dev/null < "/run/php${1}-fpm.pid")
  [ -n "${_p}" ] || return 0
  _x=$(readlink "/proc/${_p}/exe" 2> /dev/null)
  [ "${_x% (deleted)}" = "/opt/php${1}/sbin/php-fpm" ] || return 0
  kill -USR1 "${_p}" 2> /dev/null \
    && echo "$(date) php${1}-fpm not reloaded; its running master reopened its logs" >> "${_pthOml}"
  return 0
}

_fpm_reload() {
  : > /run/fmp_wait.pid
  : > /run/restarting_fmp_wait.pid
  sleep 3
  renice ${_B_NICE} -p $$ &> /dev/null
  _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  for e in ${_PHP_V}; do
    if [ -e "/etc/init.d/php${e}-fpm" ] && [ -e "/opt/php${e}/bin/php" ]; then
      _fpm_reload_one "${e}"
    fi
  done
  echo "$(date) $1 incident PHP-FPM reloaded" >> ${_pthOml}
  sleep 1
  rm -f /run/fmp_wait.pid /run/restarting_fmp_wait.pid
}

_fpm_master_pids() {
  # ${1} = the master title pattern; ${2}, when given, = the "pid title" lines
  # of one pgrep -a of every master title, read instead of a pgrep of its own.
  # A master's just-forked child carries the master's title until it names
  # its pool, a window a stalled box stretches to seconds: only a match whose
  # parent is not itself a match is a master. The masters are left in
  # _FPM_MPIDS, each parent read from /proc: no process started per match.
  local _ls _l _pid _s _ppid _all=" "
  local -a _pids=()
  _FPM_MPIDS=()
  if [ "$#" -gt 1 ]; then
    _ls="${2}"
  else
    _ls="$(pgrep -u root -U root -af "${1}" 2> /dev/null)"
  fi
  while IFS= read -r _l; do
    _pid="${_l%% *}"
    [[ "${_pid}" =~ ^[0-9]+$ ]] && [[ "${_l#* }" =~ ${1} ]] || continue
    _pids+=("${_pid}")
    _all+="${_pid} "
  done <<< "${_ls}"
  for _pid in "${_pids[@]}"; do
    _s=""
    { read -r _s < "/proc/${_pid}/stat"; } 2> /dev/null
    _s="${_s##*) }"
    _ppid="${_s#* }"
    _ppid="${_ppid%% *}"
    [[ "${_ppid}" =~ ^[0-9]+$ ]] || continue
    [[ "${_all}" == *" ${_ppid} "* ]] && continue
    _FPM_MPIDS+=("${_pid}")
  done
}

_fpm_giant_log_detection() {
  _PHPLOG_SIZE_TEST=$(du -s -h /var/log/php 2>/dev/null)
  if echo "${_PHPLOG_SIZE_TEST}" | grep -q "G"; then
    _thisErrLog="$(date) Too big PHP error logs detected: ${_PHPLOG_SIZE_TEST}"
    echo ${_thisErrLog} >> ${_pthOml}
    # No restart here; health checks will react if needed.
  fi
}

_fpm_proc_max_detection() {
  # Per-pool saturation is what FPM actually logs when a pool cannot spawn a
  # worker:
  #   WARNING: [pool NAME] server reached max_children setting (N), consider raising it
  # The GLOBAL "process.max" ceiling BOA sets to 0 (disabled) is never logged,
  # so the old grep for it never matched. Match the per-pool string instead.
  #
  # Because that warning line persists in the log until rotation, a flat
  # "tail | grep -c" would re-emit the NOTE on every run (this script runs each
  # minute) for as long as the line stays in the tail window. Track a per-file
  # byte offset so only NEW hits since the last run are reported — same approach
  # scan_nginx.sh uses for its Tier-B FPM-saturation trigger.
  local _posfile="/var/log/boa/fpm_maxchildren.pos"
  local _tmp _f _sz _off _new _hits _hitf
  declare -A _POS
  if [ -f "${_posfile}" ]; then
    while IFS='|' read -r _f _off; do
      [ -n "${_f}" ] && [[ "${_off}" =~ ^[0-9]+$ ]] && _POS["${_f}"]="${_off}"
    done < "${_posfile}"
  fi
  _tmp="${_posfile}.$$"
  : > "${_tmp}" 2>/dev/null || return 0
  _hits=0
  _hitf=""
  # One stat for every log: a log still at its recorded offset (nearly every
  # run) needs nothing more; one that changed is stat'ed alone right before
  # it is read, as each log was on every run.
  local -A _SZ=()
  local _l
  while IFS= read -r _l; do
    _SZ["${_l#* }"]="${_l%% *}"
  done < <(stat -c '%s %n' -- /var/log/php/php*-fpm-error.log 2>/dev/null)
  for _f in /var/log/php/php*-fpm-error.log; do
    [ -f "${_f}" ] || continue
    _sz="${_SZ["${_f}"]:-}"
    _off="${_POS["${_f}"]:-0}"
    if [[ ! "${_sz}" =~ ^[0-9]+$ ]] || (( _sz != _off )); then
      _sz=$(stat -c %s "${_f}" 2>/dev/null)
    fi
    [[ "${_sz}" =~ ^[0-9]+$ ]] || _sz=0
    # Log rotated/truncated since last run: re-baseline from the start.
    (( _sz < _off )) && _off=0
    if (( _sz > _off )); then
      # as bytes and text: a NUL a worker writes through its stderr made
      # grep read the rest as binary and miss every later hit
      # a cron-only pool (<account>.c<ver>) has two workers by design and
      # serves BOA's own scheduled cron calls alone, and the new panel's pool
      # (<account>.u<ver>) two to four, which serve no site: no capacity signal
      _new=$(tail -c +"$(( _off + 1 ))" "${_f}" 2>/dev/null \
        | LC_ALL=C grep -a -v -E "${_FPM_WORKER_LINE}" \
        | LC_ALL=C grep -a -v -E '\[pool [a-z0-9][a-z0-9_-]*\.[cu][0-9]+\] ' \
        | LC_ALL=C grep -a -c -- "reached max_children setting")
      [[ "${_new}" =~ ^[0-9]+$ ]] || _new=0
      if (( _new > 0 )); then
        _hits=$(( _hits + _new ))
        _hitf="${_hitf} ${_f##*/}(${_new})"
      fi
    fi
    printf '%s|%s\n' "${_f}" "${_sz}" >> "${_tmp}"
  done
  mv -f "${_tmp}" "${_posfile}" 2>/dev/null
  if (( _hits > 0 )); then
    _thisErrLog="$(date) NOTE: PHP-FPM reached max_children setting (${_hits} new hit(s) in${_hitf}). Consider raising pm.max_children for the affected pool(s)"
    echo "${_thisErrLog}" >> "${_pthOml}"
    # No restart; capacity signal only.
  fi
}

# A request a pool cuts at its request_terminate_timeout is logged by the
# master, with no site name, as
#   WARNING: [pool NAME] child PID, script 'PATH' (request: "METHOD URI")
#   execution timed out (SECS sec), terminating
# Each pass reads only what the master logs gained since the last one (a
# byte offset and inode of its own per file; the first run starts at their
# ends, so no earlier cut is counted). One record per cut,
# "time|account|seconds|script|METHOD /segment", goes to root's
# /var/backups/ltd/fpmcut/<account>.<day> for the ltd worker, which tells
# the account; the nightly age prune of /var/backups/ltd/*/* removes a day's
# file a day after its last record. A cut counts for an account only in a
# pool of its own and a script in its own tree outside its control panel's.
# Of the request only the method and the path's first segment are kept,
# never the query string: a Drupal 8+ cron key is a path segment, a search
# its terms. No site is named and nothing else is read: the line has no
# host, and a guess from the access log or the vhosts could hand another
# tenant's name or request to the account; the script's path names the
# platform. Times are read as the box's local time, as the master writes
# them. The offsets are saved before anything is recorded, and a pass that
# cannot save them records nothing: the next one reads the same lines.
#
# PHP-FPM writes a master line of up to 2047 bytes whole and cuts a longer
# one to log_limit less a byte (2047 at most), ending it in "...": the tail
# with the run time is lost. Before PHP 7.3 the bound is a fixed 1023 bytes.
# Up to 8.4 the warning is about 1 KB at most: whole from 7.3 on, cut before
# it only with every field near full. 8.5 keeps a request's path and query
# up to 512 and 2048 bytes, so its warning can pass the bound. A cut-short
# warning counts when the master logs, within 10 seconds of it, that the
# same child exited on SIGTERM, the signal the time limit sends; its record
# has "-" for the seconds, and a request whose path was cut keeps "…" at
# its end. A warning still waiting for that line is kept for the next pass
# in /var/log/boa/fpm_timeout.pend, two minutes at most.
_FPM_CUT_AWK='
function dfc(y, m, d,   e, yoe, doy) {
  y -= (m <= 2)
  e = int((y >= 0 ? y : y - 399) / 400)
  yoe = y - e * 400
  doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1
  return e * 146097 + yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy - 719468
}
function lsec(d, mo, y, hh, mm, ss,   m) {
  m = index("JanFebMarAprMayJunJulAugSepOctNovDec", mo)
  if (m == 0 || (m - 1) % 3) return -1
  return dfc(y + 0, (m + 2) / 3, d + 0) * 86400 + hh * 3600 + mm * 60 + ss
}
function zsec(z,   s) {
  if (z !~ /^[-+][0-9][0-9][0-9][0-9]$/) return 0
  s = substr(z, 2, 2) * 3600 + substr(z, 4, 2) * 60
  return substr(z, 1, 1) == "-" ? -s : s
}
function seg(p,   i) {
  gsub(/[^A-Za-z0-9._~\/%:@+,;=-]/, "_", p)
  p = substr(p, 1, 200)
  i = index(substr(p, 2), "/")
  if (i > 0 && length(p) > i + 1) p = substr(p, 1, i + 1) "\342\200\246"
  return p
}
function ltm(l,   t) {
  t = lsec(substr(l, 2, 2), substr(l, 5, 3), substr(l, 9, 4), substr(l, 14, 2), substr(l, 17, 2), substr(l, 20, 2))
  return t < 0 ? -1 : t - off
}
function who(l,   r, p) {
  r = substr(l, index(l, "] WARNING: [pool ") + 17)
  p = substr(r, 1, index(r, "]") - 1)
  return p "|" (substr(r, length(p) + 9) + 0)
}
function rec(l, t, short,   r, pool, sc, i, rq, secs, sp, me, pa, ac, whole) {
  r = substr(l, index(l, "] WARNING: [pool ") + 17)
  pool = substr(r, 1, index(r, "]") - 1)
  r = substr(r, index(r, ", script " q) + 10)
  i = index(r, q " (request: \"")
  if (i < 2) return
  sc = substr(r, 1, i - 1)
  r = substr(r, i + 13)
  if (short) {
    secs = "-"
    rq = substr(r, 1, length(r) - 3)
  } else {
    if (!match(r, /"\) execution timed out \([0-9]+(\.[0-9]+)? sec\), terminating$/)) return
    secs = sprintf("%d", substr(r, RSTART + 24) + 0)
    rq = substr(r, 1, RSTART - 1)
  }
  sp = index(rq, " ")
  if (sp < 2) return
  me = substr(rq, 1, sp - 1)
  pa = substr(rq, sp + 1)
  whole = !short || index(pa, "?") > 0
  sub(/\?.*$/, "", pa)
  ac = pool
  sub(/\..*$/, "", ac)
  if (pool ~ /^www[0-9]+$/ || pool ~ /\.hm$/ || ac !~ /^[a-z0-9][a-z0-9_-]*$/) return
  if (index(sc, "/data/disk/" ac "/") != 1 || index(sc, "/data/disk/" ac "/aegir/") == 1) return
  if (sc ~ /\/\.\.?\// || me !~ /^[A-Z]+$/) return
  gsub(/[^A-Za-z0-9._\/+@-]/, "_", sc)
  pa = seg(pa)
  if (!whole && substr(pa, length(pa) - 2) != "\342\200\246") pa = pa "\342\200\246"
  printf "%.0f|%s|%s|%s|%s %s\n", t, ac, secs, substr(sc, 1, 300), me, pa >> (dir "/" ac "." day)
}
BEGIN {
  q = "\047"
  hd = "^\\[[0-9][0-9]-[A-Z][a-z][a-z]-[0-9][0-9][0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9](\\.[0-9]+)?\\] WARNING: \\[pool [a-z0-9._-]+\\] child [0-9]+"
  pre = hd ", script " q "/"
  term = hd " exited on signal 15 \\(SIGTERM( - core dumped)?\\) after [0-9]+(\\.[0-9]+)? seconds from start$"
  off = zsec(tz)
}
$0 ~ term {
  t = ltm($0)
  k = who($0)
  if (t >= 0 && (k in pl) && t - pt[k] <= 10 && pt[k] - t <= 10) rec(pl[k], pt[k], 1)
  delete pl[k]
  delete pt[k]
  next
}
$0 ~ pre {
  t = ltm($0)
  if (t < 0) next
  k = who($0)
  if (substr($0, length($0) - 2) == "...") {
    pl[k] = $0
    pt[k] = t
  } else if ($0 ~ /"\) execution timed out \([0-9]+(\.[0-9]+)? sec\), terminating$/) {
    rec($0, t, 0)
    delete pl[k]
    delete pt[k]
  }
}
END {
  for (k in pl) {
    if (now - pt[k] <= 120 && pt[k] - now <= 120) print pl[k] > carry
  }
}
'
# A master log a restart or logrotate moved aside keeps its inode: logrotate
# renames it to <name>.1 (left plain for a day by delaycompress), and BOA's
# other movers (the launchers, the healers here and in move_sql.sh, a PHP
# build) put it in a /var/backups/php-logs/<stamp>/ folder under its own
# name or as a pre-build copy. The file of the saved inode is looked for
# there, in the ten folders written last; its path is printed. A move to
# another filesystem gives the file a new inode: it is not found then, and
# the cuts the old file got after the last pass are not counted.
_fpm_moved_log() {
  local _f="${1}" _ino="${2}" _b _c _d _i
  local -a _cs=()
  [[ "${_ino}" =~ ^[0-9]+$ ]] || return 1
  _b="${_f##*/}"
  _cs=("${_f}.1")
  # sorted by when each folder was last written to; BOA's stamps are digits
  # and a dash, and a name ls cannot print whole is only a path not found
  # shellcheck disable=SC2012
  while IFS= read -r _d; do
    [ -n "${_d}" ] || continue
    _cs+=("${_d%/}/${_b}" "${_d%/}/${_b%.log}"-pre-build-*.log)
  done < <(ls -1dt -- /var/backups/php-logs/*/ 2> /dev/null | head -n 10)
  for _c in "${_cs[@]}"; do
    [ -f "${_c}" ] && [ ! -L "${_c}" ] || continue
    _i=$(stat -c %i -- "${_c}" 2> /dev/null)
    if [ "${_i}" = "${_ino}" ]; then
      echo "${_c}"
      return 0
    fi
  done
  return 1
}
# The lines of ${1} from byte ${2} to byte ${3} that may tell of a cut: a
# time-out warning, whole or cut short, and a child's SIGTERM exit; never a
# worker's. As bytes and text whatever they hold: a worker's stderr can put
# a NUL in the log, a request an invalid UTF-8 byte, and grep would read the
# chunk as binary and print none of its lines.
_fpm_cut_lines() {
  (( ${3} > ${2} )) || return 0
  tail -c +"$(( ${2} + 1 ))" -- "${1}" 2> /dev/null | head -c "$(( ${3} - ${2} ))" \
    | LC_ALL=C grep -a -E -e '\) execution timed out \(' -e '\.\.\.$' \
      -e ' child [0-9]+ exited on signal 15 \(SIGTERM' \
    | LC_ALL=C grep -a -v -E -- "${_FPM_WORKER_LINE}"
}
_fpm_timeout_detection() {
  local _posfile="/var/log/boa/fpm_timeout.pos"
  local _pend="/var/log/boa/fpm_timeout.pend"
  local _dir="/var/backups/ltd/fpmcut"
  local _tmp _cut _f _x _y _off _sz _ino _old _osz _new _first=YES
  declare -A _POS _INO _SEEN _ST
  if [ -f "${_posfile}" ]; then
    while IFS='|' read -r _f _x _y; do
      if [ -n "${_f}" ] && [[ "${_x}" =~ ^[0-9]+$ ]]; then
        _POS["${_f}"]="${_x}"
        _INO["${_f}"]="${_y}"
        _first=NO
      fi
    done < "${_posfile}"
  fi
  _tmp="${_posfile}.$$"
  _cut="${_posfile}.cut.$$"
  : > "${_cut}" 2> /dev/null || return 0
  _new=""
  # every log's size and inode from one stat; a name it cannot give back on
  # one line of its own is asked alone
  while read -r _sz _ino _f; do
    [ -n "${_f}" ] && _ST["${_f}"]="${_sz} ${_ino}"
  done < <(stat -c '%s %i %n' -- /var/log/php/php*-fpm-error.log 2> /dev/null)
  for _f in /var/log/php/php*-fpm-error.log; do
    [ -f "${_f}" ] || continue
    _sz=""
    _ino=""
    if [ -n "${_ST["${_f}"]:-}" ]; then
      read -r _sz _ino <<< "${_ST["${_f}"]}"
    else
      read -r _sz _ino < <(stat -c '%s %i' -- "${_f}" 2> /dev/null)
    fi
    [[ "${_sz}" =~ ^[0-9]+$ ]] || continue
    _SEEN["${_f}"]=1
    if [ "${_first}" = "YES" ]; then
      _off="${_sz}"
    else
      # a log new since the last pass, or moved away and made again, or
      # rotated, is read from its start; a moved one's rest first
      _off="${_POS["${_f}"]:-0}"
      if [ -n "${_INO["${_f}"]:-}" ] && [ "${_INO["${_f}"]}" != "${_ino}" ]; then
        if _old=$(_fpm_moved_log "${_f}" "${_INO["${_f}"]}"); then
          _osz=$(stat -c %s -- "${_old}" 2> /dev/null)
          [[ "${_osz}" =~ ^[0-9]+$ ]] \
            && _fpm_cut_lines "${_old}" "${_off}" "${_osz}" >> "${_cut}"
        fi
        _off=0
      elif [ "${_INO["${_f}"]:-}" != "${_ino}" ] || (( _sz < _off )); then
        _off=0
      fi
    fi
    _fpm_cut_lines "${_f}" "${_off}" "${_sz}" >> "${_cut}"
    _new+="${_f}|${_sz}|${_ino}"$'\n'
  done
  # a log moved aside and not made again yet keeps its entry, so its rest is
  # found once the new one is there
  for _f in "${!_POS[@]}"; do
    [ -n "${_SEEN["${_f}"]:-}" ] && continue
    [[ "${_f}" == /var/log/php/php*-fpm-error.log ]] || continue
    _new+="${_f}|${_POS["${_f}"]}|${_INO["${_f}"]}"$'\n'
  done
  if ! printf '%s' "${_new}" > "${_tmp}" 2> /dev/null \
    || ! mv -f "${_tmp}" "${_posfile}" 2> /dev/null; then
    rm -f "${_tmp}" "${_cut}"
    return 0
  fi
  if [ -s "${_cut}" ]; then
    if [ ! -d "${_dir}" ] || [ -L "${_dir}" ]; then
      rm -f "${_dir}"
      mkdir -p "${_dir}"
    fi
    chmod 700 "${_dir}"
    rm -f "${_pend}.$$"
    : > "${_pend}.$$" 2> /dev/null && chmod 600 "${_pend}.$$"
    cat -- "${_pend}" "${_cut}" 2> /dev/null \
      | LC_ALL=C awk -v tz="$(date +%z)" -v dir="${_dir}" -v day="$(date +%Y%m%d)" \
        -v now="$(date +%s)" -v carry="${_pend}.$$" "${_FPM_CUT_AWK}" 2> /dev/null
    if [ -s "${_pend}.$$" ]; then
      mv -f "${_pend}.$$" "${_pend}" 2> /dev/null
    else
      rm -f "${_pend}"
    fi
    rm -f "${_pend}.$$"
  fi
  rm -f "${_cut}"
}

_fpm_fastcgi_temp() {
  _FASTCGI_SIZE_TEST=$(du -s -h /usr/fastcgi_temp/*/*/* 2>/dev/null | grep G)
  if [ -n "${_FASTCGI_SIZE_TEST}" ]; then
    rm -f /usr/fastcgi_temp/*/*/* 2>/dev/null
    _thisErrLog="$(date) PHP fastcgi_temp too big, cleaned"
    echo ${_thisErrLog} >> ${_pthOml}
    echo "$(date) ${_FASTCGI_SIZE_TEST}" >> ${_pthOml}
    _incident_email_report "PHP fastcgi_temp too big, cleaned"
    echo >> ${_pthOml}
  fi
}

# On a finalized relay /root/.proxy.cnf names the PHP-FPM versions xtrim
# finalize stood down (_XTRIM_FPM_DOWN), and none of them is started here.
# Their pool.d may still hold a pool -- a panel-only account keeps one in
# every version, and a barracuda pass puts every www pool back -- and a
# master started on it without its www socket was restarted every round.
# Not on a standby, which a failback serves from, and never the version of
# the panel front, of the panel pool or of a new panel's pool.
_fpm_held_read() {
  local _v _p
  _FPM_HELD=""
  [ -f "/root/.proxy.cnf" ] && [ ! -e "/root/.standby.cnf" ] || return 0
  for _v in $(grep -m1 '^_XTRIM_FPM_DOWN=' /root/.proxy.cnf 2> /dev/null \
    | cut -d= -f2- | tr -c '0-9' ' '); do
    [[ "${_v}" =~ ^[0-9]{2}$ ]] || continue
    [ "${_v}" = "${_PHP_FPM_VERSION//[^0-9]/}" ] && continue
    [ "${_v}" = "${_HM_FPM_VERSION//[^0-9]/}" ] && continue
    for _p in "/opt/php${_v}/etc/pool.d/"*".u${_v}.conf"; do
      [ -e "${_p}" ] && continue 2
    done
    _FPM_HELD="${_FPM_HELD} ${_v}"
  done
}
_fpm_held() {
  [[ " ${_FPM_HELD} " == *" ${1} "* ]]
}

_fpm_health_ok() {
  # ${1} = version: its master, its www socket and its pid file are all there.
  # With _FPM_MASTERS_SET, the master is looked for, by the same pattern, in
  # _FPM_MASTERS: one pgrep -a of every master the caller took for its round
  # of versions, instead of one pgrep per version on every pass.
  local _re="^php-fpm: master process.*/opt/php${1}/etc/php${1}-fpm.conf" _l _seen=NO
  if [ "${_FPM_MASTERS_SET:-}" = "YES" ]; then
    while IFS= read -r _l; do
      [[ "${_l#* }" =~ ${_re} ]] && { _seen=YES; break; }
    done <<< "${_FPM_MASTERS}"
    [ "${_seen}" = "YES" ] || return 1
  else
    pgrep -u root -U root -f "${_re}" >/dev/null 2>&1 || return 1
  fi
  [ -S "/run/www${1}.fpm.socket" ] || return 1
  [ -s "/run/php${1}-fpm.pid" ] || return 1
  return 0
}

# Fire-and-forget launcher, cron-safe and interactive-safe
_spawn_detached() {
  _cmd="$1"
  if command -v nohup >/dev/null 2>&1; then
    nohup bash -c "${_cmd}" >/dev/null 2>&1 &
  elif command -v setsid >/dev/null 2>&1; then
    setsid bash -c "${_cmd}" >/dev/null 2>&1 &
  else
    ( bash -c "${_cmd}" >/dev/null 2>&1 ) &
  fi
  # If interactive shell, drop it from the job table to mimic cron behavior
  if [[ "$-" == *i* ]]; then disown; fi
}

_fpm_logs_empty() {
  # Decided on the logs the installed versions should actually be writing,
  # not on a bare count of directory entries: the old threshold of three
  # counted anything in the directory and reloaded EVERY pool (clearing
  # APCu box-wide) when it came up short. The remedy is scoped the same
  # way: only the version missing its log is reloaded, behind its own
  # cooldown stamp, so a log that stays absent for a reason a reload does
  # not fix cannot become an APCu-clearing storm.
  local _e _cdE _tsE _nowE
  _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  for _e in ${_PHP_V}; do
    if [ -e "/etc/init.d/php${_e}-fpm" ] && [ -x "/opt/php${_e}/bin/php" ] \
      && [ ! -e "/var/log/php/php${_e}-fpm-error.log" ]; then
      # Its OWN stamp, never the health path's: this reload cannot start a
      # dead master, and re-stamping the shared cooldown just before the
      # health check reads it would starve the one remedy that can.
      _cdE="/run/php${_e}-fpm.logfix.cooldown"
      _nowE=$(date +%s)
      if [ -s "${_cdE}" ]; then
        _tsE=$(tr -dc '0-9' 2>/dev/null < "${_cdE}")
        if [ -n "${_tsE}" ] && [ $((_nowE - _tsE)) -ge 0 ] && [ $((_nowE - _tsE)) -lt "${_FPM_COOLDOWN_SECS}" ]; then
          continue
        fi
      fi
      echo "$(date) php${_e}-fpm error log missing; reloading that version" >> ${_pthOml}
      # A refused reload leaves the log missing, for this check to find again
      _fpm_reload_one "${_e}" || _fpm_logs_reopen "${_e}"
      date +%s > "${_cdE}"
    fi
  done
}

# An account asks for a restart by leaving a file in its static/control.
# The restart is box-wide, so each account is honoured at most once in
# _ACCT_REQ_SECS for each service, and only for a regular file, not a link,
# owned by one of its identities in its own real static/control. Any other
# entry of a request's name is removed and never acted on.
_ACCT_REQ_SECS=900
_ACCT_REQ_DIR="/run/boa_acct_requests"
# each account's uids, read once a pass (_acct_req_in_ctrl)
declare -A _ACCT_REQ_U=()
# The uids of root and of every identity of the account $1 as passwd names
# them, comma-separated, as _acct_walk_uids gives them, with passwd cut to
# the account's own lines first. Status 1, and nothing, unless the account
# itself is in passwd.
_acct_req_uids() {
  local _a="${1}" _n _p _u _r _x="0" _self=NO
  case "${_a}" in
    ""|*[!a-z0-9_-]*) return 1 ;;
  esac
  while IFS=: read -r _n _p _u _r; do
    [[ "${_n}" =~ ^${_a}(\.[a-z0-9]+(-dev)?|\.[0-9]+\.web)?$ ]] || continue
    [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
    _x="${_x},${_u}"
    [ "${_n}" = "${_a}" ] && _self=YES
  done < <(getent passwd 2> /dev/null | grep -E "^${_a}[.:]")
  [ "${_self}" = "YES" ] || return 1
  echo "${_x}"
}
# Run "$@" with the account $1's uids last, inside its real static/control:
# the directory the shell is in, as the kernel names it (never bash's own
# pwd, which reads back the path cd was given), and root's or one of the
# account's.
_acct_req_in_ctrl() {
  local _a="${1}" _u _want
  shift
  if [ -z "${_ACCT_REQ_U[${_a}]+x}" ]; then
    _ACCT_REQ_U[${_a}]="$(_acct_req_uids "${_a}")"
  fi
  _u="${_ACCT_REQ_U[${_a}]}"
  [ -n "${_u}" ] || return 1
  _want="$(cd -P -- /data/disk 2> /dev/null && /bin/pwd -P)/${_a}/static/control"
  ( cd -P -- "/data/disk/${_a}/static/control" 2> /dev/null \
    && [ "$(/bin/pwd -P)" = "${_want}" ] \
    && [[ ",${_u}," == *",$(stat -c %u . 2> /dev/null),"* ]] \
    && "$@" "${_u}" )
}
# Inside the real static/control: remove ./$1, a directory only when empty.
_acct_req_drop() {
  if [ -d "./${1}" ] && [ ! -L "./${1}" ]; then
    rmdir -- "./${1}" 2> /dev/null
  else
    rm -f -- "./${1}" 2> /dev/null
  fi
  return 0
}
# Inside the real static/control: status 0 when ./$1 is a request that
# counts, a regular file and not a link, owned by one of the uids $2;
# anything else of that name is removed.
_acct_req_judge() {
  local _o
  if [ -f "./${1}" ] && [ ! -L "./${1}" ]; then
    _o=$(stat -c %u -- "./${1}" 2> /dev/null)
    [ -n "${_o}" ] && [[ ",${2}," == *",${_o},"* ]] && return 0
  fi
  _acct_req_drop "${1}"
  return 1
}
# Fills _ACCT_REQ with the accounts whose request, under any of the names
# $2..., counts for the service $1 this pass. A request made again inside
# the account's allowance is removed and noted once, not acted on.
_acct_req_scan() {
  local _svc="${1}" _p _a _n _hit _st _ts _now
  shift
  _ACCT_REQ=()
  _now=$(date +%s)
  for _p in /data/disk/*/static/control; do
    _a="${_p#/data/disk/}"
    _a="${_a%%/*}"
    [[ "${_a}" =~ ^[a-z0-9_-]+$ ]] || continue
    _hit=NO
    for _n in "$@"; do
      [ -e "${_p}/${_n}" ] || [ -L "${_p}/${_n}" ] || continue
      _acct_req_in_ctrl "${_a}" _acct_req_judge "${_n}" && _hit=YES
    done
    [ "${_hit}" = "YES" ] || continue
    _st="${_ACCT_REQ_DIR}/${_svc}.${_a}"
    _ts=$(tr -dc '0-9' 2> /dev/null < "${_st}")
    if [[ "${_ts}" =~ ^[1-9][0-9]{0,11}$ ]] && [ $(( _now - _ts )) -ge 0 ] \
      && [ $(( _now - _ts )) -lt "${_ACCT_REQ_SECS}" ]; then
      for _n in "$@"; do
        _acct_req_in_ctrl "${_a}" _acct_req_drop "${_n}"
      done
      if [ ! -e "${_st}.noted" ]; then
        mkdir -p -m 0700 "${_ACCT_REQ_DIR}" 2> /dev/null
        : > "${_st}.noted"
        echo "$(date) INFO: ${_svc} restart asked again by ${_a} within $(( _ACCT_REQ_SECS / 60 )) minutes; request removed, not acted on" >> "${_pthOml}"
      fi
      continue
    fi
    _ACCT_REQ+=("${_a}")
  done
}
# Removes the counted requests, under any of the names $2..., of every
# account in _ACCT_REQ and starts each one's allowance for the service $1.
_acct_req_take() {
  local _svc="${1}" _a _n
  shift
  mkdir -p -m 0700 "${_ACCT_REQ_DIR}" 2> /dev/null
  for _a in "${_ACCT_REQ[@]}"; do
    for _n in "$@"; do
      _acct_req_in_ctrl "${_a}" _acct_req_drop "${_n}"
    done
    date +%s > "${_ACCT_REQ_DIR}/${_svc}.${_a}"
    rm -f "${_ACCT_REQ_DIR}/${_svc}.${_a}.noted"
  done
}
# Status 0 when the static/control of any account holds an entry under any
# of the names $@, of any kind: what counts is for _acct_req_scan to judge.
# Tested before the plan greps, so a pass no account asked starts none.
_acct_req_any() {
  local _p _n
  for _p in /data/disk/*/static/control; do
    for _n in "$@"; do
      { [ -e "${_p}/${_n}" ] || [ -L "${_p}/${_n}" ]; } && return 0
    done
  done
  return 1
}

_fpm_apcu_reload_sentinel() {
  # A passive mirror (replication standby): the sentinel is the ACTIVE box's
  # self-service request, delivered here only because static/control rides the
  # sync leg. Never consume it on the standby -- acting restarts a box that
  # serves nothing, and deleting the file eats a request that was never ours.
  [ -e "/root/.standby.cnf" ] && return 0

  # Allows site owners on qualifying plans to request a graceful PHP-FPM
  # reload (which clears APCu) by creating an empty sentinel file:
  #
  #   touch ~/static/control/run-php-fpm-reload.pid
  #
  # The system detects the file within seconds, performs a graceful reload
  # of all PHP-FPM versions, and removes the file automatically.
  #
  # Plan gate: mirrors _if_valkey_restart in valkey.sh — only available on
  # POWER, PHANTOM, CLUSTER, ULTRA, MONSTER plans, or box-wide via
  # _ALLOW_PHP_FPM_RELOAD=YES in /root/.barracuda.cnf (the former
  # /etc/boa/.allow.php.fpm.reload.cnf flag stays honoured during the
  # conversion window).
  #
  # Why this is needed:
  #   APCu caches field definitions, plugin registries, and other Drupal
  #   internals in one shared memory segment per PHP-FPM version, used by
  #   all workers of that version's pools. Unlike Valkey, APCu cannot be
  #   flushed remotely: the segment belongs to the FPM master and its workers.
  #   After a config change, platform update, or Solr core rename, stale APCu
  #   entries can cause FieldException and PluginNotFoundException errors in
  #   Drupal logs. A graceful FPM reload recycles all workers and clears APCu
  #   without dropping active connections.
  #
  # Cooldown: respects _FPM_COOLDOWN_SECS (default 30s) to prevent reload
  # storms if the sentinel is created repeatedly, and each account is
  # honoured at most once in _ACCT_REQ_SECS (_acct_req_scan).

  # Nothing to do unless an account asked: the plan's greps wait for that.
  _acct_req_any run-php-fpm-reload.pid || return 0

  # Plan-level gate — same logic as _if_valkey_restart in valkey.sh
  local _PrTestPower _PrTestPhantom _PrTestCluster _PrTestUltra _PrTestMonster
  _PrTestPower=$(grep "POWER" /root/.*.octopus.cnf 2>/dev/null)
  _PrTestPhantom=$(grep "PHANTOM" /root/.*.octopus.cnf 2>/dev/null)
  _PrTestCluster=$(grep "CLUSTER" /root/.*.octopus.cnf 2>/dev/null)
  _PrTestUltra=$(grep "ULTRA" /root/.*.octopus.cnf 2>/dev/null)
  _PrTestMonster=$(grep "MONSTER" /root/.*.octopus.cnf 2>/dev/null)

  if [[ "${_PrTestPower}"   =~ "POWER"   ]] \
    || [[ "${_PrTestPhantom}" =~ "PHANTOM" ]] \
    || [[ "${_PrTestCluster}" =~ "CLUSTER" ]] \
    || [[ "${_PrTestUltra}"   =~ "ULTRA"   ]] \
    || [[ "${_PrTestMonster}" =~ "MONSTER" ]] \
    || [ -e "/etc/boa/.allow.php.fpm.reload.cnf" ] \
    || [ "${_ALLOW_PHP_FPM_RELOAD}" = "YES" ]; then
    : # plan allows self-service FPM reload — proceed
  else
    return 0  # plan does not allow self-service FPM reload
  fi

  _acct_req_scan php-fpm run-php-fpm-reload.pid
  [ "${#_ACCT_REQ[@]}" -lt 1 ] && return 0

  # Cooldown check — reuse php84-fpm cooldown as shared gate since a reload
  # affects all FPM versions simultaneously
  local _cd="/run/php84-fpm.cooldown"
  local _now
  _now=$(date +%s)
  if [ -s "${_cd}" ]; then
    local _ts _delta
    _ts=$(tr -d '\n' 2>/dev/null < "${_cd}")
    if [ -n "${_ts}" ]; then
      _delta=$(( _now - _ts ))
      if [ "${_delta}" -lt "${_FPM_COOLDOWN_SECS}" ]; then
        echo "$(date) INFO: run-php-fpm-reload.pid found but in cooldown (${_delta}s < ${_FPM_COOLDOWN_SECS}s); skipping" >> ${_pthOml}
        # removed with no reload, as before; the accounts' allowances
        # start only with a reload that runs
        local _a
        for _a in "${_ACCT_REQ[@]}"; do
          _acct_req_in_ctrl "${_a}" _acct_req_drop run-php-fpm-reload.pid
        done
        return 0
      fi
    fi
  fi

  echo "$(date) PHP-FPM reload requested via sentinel by ${_ACCT_REQ[*]} — reloading to clear APCu" >> ${_pthOml}
  _acct_req_take php-fpm run-php-fpm-reload.pid
  _fpm_reload "SENTINEL"

  # Update cooldown timestamp for all FPM versions
  local _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  for e in ${_PHP_V}; do
    [ -e "/etc/init.d/php${e}-fpm" ] && date +%s > "/run/php${e}-fpm.cooldown"
  done
  echo "$(date) PHP-FPM reload complete (APCu cleared)" >> ${_pthOml}
}


# /var/tmp/fpm is sticky (1777) and root's: every pool keeps its opcache
# lockfile there and none may remove another's. valkey/ in it holds the
# backoff flag every pool and CLI shares and is 0777 without the sticky bit
# on purpose (any pool must replace or remove a flag another armed), so the
# kernel's link protections do not cover it: PHP uses it only while it and
# its parent are real root-owned directories, and root keeps them so. A
# wrong entry is moved into a fresh root-only directory (mktemp) and removed
# there, after its replacement exists; a new one is only ever made with a
# plain mkdir, which fails on any name that exists, a link included, and is
# then left to the next pass. valkey/ is handled from inside root's own
# /var/tmp/fpm, and modes are set only on root's own entries, which no other
# user can move in these sticky root-owned parents.
_fpm_tmp_enforce() {
  local _d=/var/tmp/fpm
  local _old
  if [ -L "${_d}" ] || { [ -e "${_d}" ] && [ ! -d "${_d}" ]; } \
    || { [ -d "${_d}" ] && [ "$(stat -c '%u' "${_d}")" != "0" ]; }; then
    _old="$(mktemp -d /var/tmp/.fpm.old.XXXXXXXX)" || return 1
    if mv -T -- "${_d}" "${_old}/fpm"; then
      mkdir "${_d}" && chmod 1777 "${_d}"
    fi
    rm -rf --one-file-system -- "${_old}"
  fi
  if [ ! -e "${_d}" ] && [ ! -L "${_d}" ]; then
    mkdir "${_d}" && chmod 1777 "${_d}"
  fi
  [ -d "${_d}" ] && [ ! -L "${_d}" ] \
    && [ "$(stat -c '%u' "${_d}")" = "0" ] || return 1
  if [ "$(stat -c '%g %a' "${_d}")" != "0 1777" ]; then
    chgrp root "${_d}" && chmod 1777 "${_d}"
  fi
  (
    cd -P -- "${_d}" && [ "$(stat -c '%u' .)" = "0" ] || exit 1
    if [ -L ./valkey ] || { [ -e ./valkey ] && [ ! -d ./valkey ]; } \
      || { [ -d ./valkey ] && [ "$(stat -c '%u' ./valkey)" != "0" ]; }; then
      _old="$(mktemp -d ./.valkey.old.XXXXXXXX)" || exit 1
      if mv -T -- ./valkey "${_old}/valkey"; then
        mkdir -m 0777 ./valkey
      fi
      rm -rf --one-file-system -- "${_old}"
    fi
    if [ ! -e ./valkey ] && [ ! -L ./valkey ]; then
      mkdir -m 0777 ./valkey || exit 1
    fi
    [ -d ./valkey ] && [ ! -L ./valkey ] \
      && [ "$(stat -c '%u' ./valkey)" = "0" ] || exit 1
    if [ "$(stat -c '%g %a' ./valkey)" != "0 777" ]; then
      chgrp root ./valkey && chmod 0777 ./valkey
    fi
    # a directory at the flag name keeps every pool from arming the backoff
    if [ -d ./valkey/disabled.flag ] && [ ! -L ./valkey/disabled.flag ]; then
      rm -rf --one-file-system -- ./valkey/disabled.flag
    fi
  )
}
_sql_mutation_in_flight() {
  # move_sql.sh stops Nginx and every PHP-FPM pool to restart the database, and
  # it never brings them back: these watchdogs are the intended recovery. That
  # only works if they wait for the restart to finish. Restarting the web tier
  # mid-teardown stands it in front of a database that is still down, so workers
  # pile onto failed connections and the whole herd arrives at a cold cache the
  # moment the database returns; that cascade is what turns a brief database
  # fault into a site-wide one. runner.sh and system.sh already stand down on
  # the same two markers: mysql_restart_running.pid, written by move_sql.sh,
  # and boa_mysql_auto_healing.pid, held by the database watchdog for the
  # length of its heal.
  #
  # Honoured only while the marker is recent, deliberately. clear.sh reaps a
  # leaked mysql_restart_running.pid an hour after the writer died, and an hour
  # with no web auto-healing is a worse outcome than the cascade this avoids; a
  # marker older than the bound is treated as abandoned rather than authoritative.
  local _m
  for _m in /run/mysql_restart_running.pid /run/boa_mysql_auto_healing.pid; do
    [ -e "${_m}" ] || continue
    if [ -z "$(find "${_m}" -mmin "+${_SQL_MUTATION_MAX_MINS}" 2>/dev/null)" ]; then
      echo "$(date) INFO: MySQL restart in progress (${_m##*/}); standing down this pass" >> ${_pthOml}
      return 0
    fi
  done
  return 1
}

# Asked again after a grace and before a restart: move_sql.sh writes its
# marker and only then stops every PHP-FPM master, so a master or socket
# gone after the grace may be that stop under way, and a restart now would
# bring PHP-FPM up in the middle of the database restart. Once seen, the
# rest of the pass restarts nothing.
_FPM_SQL_MUT=NO
_sql_mutation_began() {
  [ "${_FPM_SQL_MUT}" = "YES" ] && return 0
  _sql_mutation_in_flight || return 1
  _FPM_SQL_MUT=YES
  return 0
}

_fpm_duplicate_instances_detection() {
  local _masters="" _read=NO
  _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  for e in ${_PHP_V}; do
    # Count masters for this exact conf path, every version from one list of
    # the masters, read again only after a version's grace below
    if [ "${_read}" = "NO" ]; then
      _masters="$(pgrep -u root -U root -af '^php-fpm: master process' 2> /dev/null)"
      _read=YES
    fi
    _pat="^php-fpm: master process.*/opt/php${e}/etc/php${e}-fpm.conf"
    _fpm_master_pids "${_pat}" "${_masters}"
    (( ${#_FPM_MPIDS[@]} > 1 )) || continue
    # Asked again after a grace and gated like the health check: this
    # restarts the whole version, cutting every request of every pool on it,
    # and one sample under a stall is not evidence of a second master.
    sleep 3
    _read=NO
    _fpm_master_pids "${_pat}"
    _cnt=${#_FPM_MPIDS[@]}
    (( _cnt > 1 )) || continue
    _sql_mutation_began && return 0
    _cd="/run/php${e}-fpm.cooldown"
    _now=$(date +%s)
    _ts=
    [ -s "${_cd}" ] && _ts=$(tr -dc '0-9' 2> /dev/null < "${_cd}")
    if [ -n "${_ts}" ] && [ $(( _now - _ts )) -ge 0 ] \
      && [ $(( _now - _ts )) -lt "${_FPM_COOLDOWN_SECS}" ]; then
      echo "$(date) INFO: php${e}-fpm duplicate master but in cooldown; skipping restart" >> "${_pthOml}"
      continue
    fi
    _thisErrLog="$(date) Duplicate master for php${e}-fpm (count=${_cnt})"
    echo "${_thisErrLog}" >> "${_pthOml}"
    # pid, ppid, seconds run (from start ticks, never ps's age) and title
    local _mp="" _mList=""
    _fpm_master_pids "${_pat}"
    for _mp in "${_FPM_MPIDS[@]}"; do
      _mList="${_mList} $(ps -o pid=,ppid= -p "${_mp}" 2> /dev/null | tr -s ' ' | sed 's/^ //') $(_proc_age "${_mp}") $(ps -o args= -p "${_mp}" 2> /dev/null);"
    done
    echo "$(date) INFO: php${e}-fpm masters counted:${_mList}" >> "${_pthOml}"
    [ -d "/var/backups/php-logs/${_NOW}" ] || mkdir -p "/var/backups/php-logs/${_NOW}/"
    mv -f "/var/log/php/php${e}-fpm-error.log" "/var/backups/php-logs/${_NOW}/" &> /dev/null
    service "php${e}-fpm" restart
    wait
    date +%s > "${_cd}"
  done
}

_fpm_listen_conflict_detection() {
  if [ -e "/var/log/php" ]; then
    _hit=$(_fpm_master_hits "already listen on")
    if [ "${_hit}" -gt 0 ]; then
      sleep 2
      _hit2=$(_fpm_master_hits "already listen on")
      if [ "${_hit2}" -gt 0 ]; then
        _sql_mutation_began && return 0
        [ -d "/var/backups/php-logs/${_NOW}" ] || mkdir -p /var/backups/php-logs/${_NOW}/
        mv -f /var/log/php/php*-fpm-error.log /var/backups/php-logs/${_NOW}/ &> /dev/null
        _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
        for e in ${_PHP_V}; do
          _fpm_held "${e}" && continue
          if [ ! -S "/run/www${e}.fpm.socket" ]; then
            _thisErrLog="$(date) FPM listen conflict for php${e}, restarting"
            echo ${_thisErrLog} >> ${_pthOml}
            service "php${e}-fpm" restart
            wait
          fi
        done
      fi
    fi
  fi
}

_fpm_sockets_healing() {
  _hit=$(_fpm_master_hits "Address already in use")
  if [ "${_hit}" -gt 0 ]; then
    sleep 2
    _hit2=$(_fpm_master_hits "Address already in use")
    if [ "${_hit2}" -gt 0 ]; then
      _sql_mutation_began && return 0
      [ -d "/var/backups/php-logs/${_NOW}" ] || mkdir -p /var/backups/php-logs/${_NOW}/
      mv -f /var/log/php/php*-fpm-error.log /var/backups/php-logs/${_NOW}/ &> /dev/null
      _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
      for e in ${_PHP_V}; do
        _fpm_held "${e}" && continue
        if [ ! -S "/run/www${e}.fpm.socket" ]; then
          _thisErrLog="$(date) FPM socket conflict sustained for php${e}; restarting"
          echo ${_thisErrLog} >> ${_pthOml}
          service "php${e}-fpm" restart
          wait
        fi
      done
    fi
  fi
}

# An account can update a codebase of its own in place (Composer, or a tree
# built elsewhere and copied up with its file times kept) and get files whose
# new content keeps the old file's mtime: Composer keeps the times a package
# archive carries, and two releases of one package can carry the same ones.
# OPcache reads a file again only when its mtime changed, so each PHP-FPM
# version keeps running the old compiled copy until it is reloaded, on a .dev.
# name too, and a cache the command line rebuilt from the new code then meets
# the old compiled files on the web. So when the content of the
# vendor/composer/installed.json of a platform the panel knows under an
# account's static/ changes, each running version drops the compiled files it
# holds from under that codebase whose file was written since the earlier
# installed.json, through its wwwNN pool: that pool shares its master's OPcache
# and runs from /var/www, where opcache.restrict_api lets a script call the API.
# A write sets a file's ctime, which no copy keeps. Nothing is reloaded, and
# neither the files the update left alone nor any other codebase lose their
# compiled copies. A copy can still be writing when the change is seen, so the
# codebase stays watched: each later pass drops the compiled files written
# since the one before, until none of its PHP files was written for five
# minutes. A codebase whose installed.json is gone for a while (removed with
# vendor/ before a reinstall, or its folder swapped) keeps its record and its
# watch until a reboot, so its return is judged against what it was; a tree
# moved back into place keeps file times older than the content it replaces,
# so it is dropped whole. The pass runs apart from this script's own lock,
# reads each account apart within limits of its own, and starts no new work
# after 45 seconds. The state lives in /run, which a reboot empties with
# OPcache.
_OCD_RUN="/run/boa-opcache-drop"
_OCD_LOG="/var/log/boa/php-opcache-drop.log"
_OCD_DIR="/var/www/fpm-ops"
_OCD_PHP="${_OCD_DIR}/boa-fpm-ops.php"
_OCD_VER=2

# The helper the wwwNN pools run: root's, world-readable, never written by a
# pool user; PHP 5.6 and later. BOA_FPM_OP names the operation, so other work
# that has to reach a version's shared memory can be added beside this one.
_ocd_helper_ensure() {
  if [ -L "${_OCD_DIR}" ] || { [ -e "${_OCD_DIR}" ] && [ ! -d "${_OCD_DIR}" ]; }; then
    rm -f "${_OCD_DIR}"
  fi
  if [ -f "${_OCD_PHP}" ] && [ ! -L "${_OCD_PHP}" ] \
    && grep -q "boa-fpm-ops v${_OCD_VER} (php.sh)" "${_OCD_PHP}" 2> /dev/null; then
    return 0
  fi
  mkdir -p "${_OCD_DIR}" || return 1
  chown root:root "${_OCD_DIR}" && chmod 0755 "${_OCD_DIR}" || return 1
  rm -f "${_OCD_PHP}.tmp"
  # a write cut short (a full disk) never replaces a working helper
  cat > "${_OCD_PHP}.tmp" <<'BOAFPMOPS' || { rm -f "${_OCD_PHP}.tmp"; return 1; }
<?php
/* boa-fpm-ops v2 (php.sh) - written by php.sh, do not edit */
error_reporting(0);
ini_set('display_errors', '0');
if (!headers_sent()) {
  header('Content-Type: text/plain');
}
$op = isset($_SERVER['BOA_FPM_OP']) ? (string) $_SERVER['BOA_FPM_OP'] : '';
if ($op !== 'opcache-drop') {
  echo "BOAOPS bad-op\n";
  return;
}
/* The compiled files OPcache holds from under BOA_FPM_ROOT are dropped; with
   BOA_FPM_SINCE above 0, only those whose file changed at that time or later
   (ctime). OPcache names a file by its real path and resolves the path it is
   asked to drop, so an entry whose path no longer resolves to itself (the
   file gone, or a link put in its place) is counted and left alone: dropping
   it would drop whatever the link names, another account's file included. */
$root = isset($_SERVER['BOA_FPM_ROOT']) ? (string) $_SERVER['BOA_FPM_ROOT'] : '';
$since = isset($_SERVER['BOA_FPM_SINCE']) ? (string) $_SERVER['BOA_FPM_SINCE'] : '';
if (!preg_match('#^(/[A-Za-z0-9._+@-]+){3,}$#', $root)
  || strpos($root . '/', '/../') !== FALSE || strpos($root . '/', '/./') !== FALSE
  || !preg_match('/^[0-9]{1,12}$/', $since)) {
  echo "BOAOPS bad-args\n";
  return;
}
if (!function_exists('opcache_get_status') || !function_exists('opcache_invalidate')) {
  echo "BOAOPS no-api\n";
  return;
}
$s = opcache_get_status(TRUE);
if (!is_array($s)) {
  echo "BOAOPS no-status\n";
  return;
}
$since = (int) $since;
$pfx = $root . '/';
$len = strlen($pfx);
$n = 0;
$changed = 0;
$unknown = 0;
$dropped = 0;
/* this worker's cached paths and file times may predate the update */
clearstatcache(TRUE);
if (isset($s['scripts']) && is_array($s['scripts'])) {
  foreach ($s['scripts'] as $path => $e) {
    $path = (string) $path;
    if (strncmp($path, $pfx, $len) !== 0) {
      continue;
    }
    $n++;
    if (@realpath($path) !== $path) {
      $unknown++;
      continue;
    }
    if ($since > 0) {
      $c = @filectime($path);
      if ($c === FALSE) {
        $unknown++;
        continue;
      }
      if ($c < $since) {
        continue;
      }
      $changed++;
    }
    if (opcache_invalidate($path, TRUE)) {
      $dropped++;
    }
  }
}
echo 'BOAOPS ok cached=' . $n . ' changed=' . $changed . ' unknown=' . $unknown . ' dropped=' . $dropped . "\n";
BOAFPMOPS
  if grep -q "^echo 'BOAOPS ok cached=" "${_OCD_PHP}.tmp" 2> /dev/null \
    && chown root:root "${_OCD_PHP}.tmp" && chmod 0644 "${_OCD_PHP}.tmp" \
    && mv -f "${_OCD_PHP}.tmp" "${_OCD_PHP}"; then
    return 0
  fi
  rm -f "${_OCD_PHP}.tmp"
  return 1
}

# $1 split into the caller's _l, one element a line, empty lines dropped and
# no line expanded as a pattern; the shell's own pattern setting put back.
_ocd_lines() {
  local IFS=$'\n' _g=0
  [[ "$-" == *f* ]] || _g=1
  set -f
  _l=(${1})
  [ "${_g}" = 0 ] || set +f
}

# The codebase roots to watch, one a line: the folder holding
# vendor/composer/installed.json, the docroot of a platform the panel knows
# or the folder above it, below the account's own static/. The alias files are
# in the account's own folder, so only regular files up to 1 MiB are read, a
# FIFO or a device swapped in is skipped by grep without waiting on it
# (-D skip), and each account is read apart with a time limit and a memory
# limit of its own, so one account's files cannot cut the others' read short.
# The read is taken whole, at most 1000 lines and 4 MiB of it, before any path
# is resolved, and in blocks (mapfile and read take a pipe a byte a call, which
# for 4 MiB spends seconds of the limit), so the time limit counts the read of
# the account's files alone, and the lines it
# keeps are few enough to resolve in bounded time: each path is resolved by
# the kernel alone, at most 40 links, even a path through links of the
# account's own making that costs it milliseconds to walk.
# A path already read costs nothing more. At most 500 codebases of one account
# are resolved, the same ones each pass: while an account names more, or more
# lines than are kept, the rest of its codebases are not watched. The folders
# are named a few hundred at a time (_ocd_open_names), not one process each.
# The kernel's name for each folder $@, as "D fd folder" and "L fd name"
# records each ended by a NUL: each folder opened once, a cycle refused,
# "/." refusing anything but a folder (a FIFO swapped in is never waited
# on), and all of them named by one find of /proc/self/fd, which they are
# open in. Never a walk of the path in user space: GNU realpath reads each
# link again on the whole path, and cd checks each part of it, which a path
# of the account's own holds for seconds, or for ever on a link cycle
# swapped in after the probe. Run in a subshell, which the folders stay
# open in until it ends.
_ocd_open_names() {
  local _d _fd
  for _d in "$@"; do
    { exec {_fd}< "${_d}/."; } 2> /dev/null || continue
    printf 'D %s %s\0' "${_fd}" "${_d}"
  done
  find /proc/self/fd/ -mindepth 1 -maxdepth 1 -type l -printf 'L %f %l\0' 2> /dev/null
}

_ocd_roots() {
  local _dr _o _r _d _rp _n _l _t _i _k _x _y
  local -a _ea=() _e1=() _e2=() _cd=()
  declare -A _seen=() _raw=() _try=() _nm=() _fdd=()
  for _dr in /data/disk/*/.drush; do
    [ -d "${_dr}" ] || continue
    _o="${_dr#/data/disk/}"
    _o="${_o%/.drush}"
    [[ "${_o}" =~ ^[a-z0-9_-]+$ ]] || continue
    _k=0
    _t="$(ulimit -v 262144 2> /dev/null; LC_ALL=C timeout 5 find -H "${_dr}" \
      -mindepth 1 -maxdepth 1 -type f -size -1024k -name 'platform_*.alias.drushrc.php' \
      -exec grep -D skip -h -o -s "'root' => '/data/disk/[^']*'" {} + 2> /dev/null \
      | head -c 4194304 | head -n 1000)"
    _ocd_lines "${_t}"
    _t=""
    # each codebase's docroot and the folder above it, below that static/
    # and holding installed.json, in the order tried below; each codebase
    # counts at least one of the 500 tries, so the 500 first are enough
    for _r in "${_l[@]}"; do
      [ "${_k}" -lt 500 ] || break
      # a line the read cut short has no closing quote and names no codebase
      [[ "${_r}" == *\' ]] || continue
      _r="${_r#\'root\' => \'}"
      _r="${_r%\'}"
      _r="${_r%/}"
      [[ "${_r}" =~ ^/data/disk/${_o}/static/[A-Za-z0-9._+@/-]+$ ]] || continue
      [ -z "${_raw[${_r}]:-}" ] || continue
      _raw[${_r}]=1
      [[ "/${_r}/" == */../* || "/${_r}/" == */./* ]] && continue
      _x=""
      _y=""
      for _d in "${_r}" "${_r%/*}"; do
        [[ "${_d}" == "/data/disk/${_o}/static/"?* ]] || continue
        [ -f "${_d}/vendor/composer/installed.json" ] || continue
        if [ -z "${_x}" ]; then
          _x="${_d}"
        else
          _y="${_d}"
        fi
        if [ -z "${_try[${_d}]:-}" ]; then
          _try[${_d}]=1
          _cd+=("${_d}")
        fi
      done
      [ -n "${_x}" ] || continue
      _ea+=("${_o}")
      _e1+=("${_x}")
      _e2+=("${_y}")
      _k=$(( _k + 1 ))
    done
  done
  # its name as the kernel reached it (_ocd_open_names), 200 folders a time;
  # a name holding a line break is no name below
  for (( _i = 0; _i < ${#_cd[@]}; _i += 200 )); do
    _t="$(_ocd_open_names "${_cd[@]:_i:200}" | tr '\n\0' '?\n')"
    _ocd_lines "${_t}"
    _t=""
    _fdd=()
    for _x in "${_l[@]}"; do
      [[ "${_x}" == "D "* ]] || continue
      _x="${_x#D }"
      _fdd[${_x%% *}]="${_x#* }"
    done
    for _x in "${_l[@]}"; do
      [[ "${_x}" == "L "* ]] || continue
      _x="${_x#L }"
      _y="${_fdd[${_x%% *}]:-}"
      [ -n "${_y}" ] && _nm[${_y}]="${_x#* }"
    done
  done
  _o=""
  for (( _i = 0; _i < ${#_ea[@]}; _i++ )); do
    if [ "${_ea[_i]}" != "${_o}" ]; then
      _o="${_ea[_i]}"
      _n=0
    fi
    [ "${_n}" -lt 500 ] || continue
    for _d in "${_e1[_i]}" "${_e2[_i]}"; do
      [ -n "${_d}" ] || continue
      # the codebase as OPcache names its files, still below that static/
      _n=$(( _n + 1 ))
      _rp="${_nm[${_d}]:-}"
      [[ "${_rp}" =~ ^(/[A-Za-z0-9._+@-]+){3,}$ ]] || continue
      [[ "${_rp}" == "/data/disk/${_o}/static/"?* ]] || continue
      if [ -z "${_seen[${_rp}]:-}" ]; then
        _seen[${_rp}]=1
        echo "${_rp}"
      fi
      break
    done
  done
}

# The md5 of the regular file $1, read without following a link or waiting
# on a FIFO, at most 32 MiB of it; nothing when the read failed or was empty.
_ocd_md5() {
  local _o
  _o="$(timeout 10 dd if="${1}" iflag=nofollow,nonblock bs=1M count=33 \
    status=none 2> /dev/null | md5sum; exit "${PIPESTATUS[0]}")" || return 1
  _o="${_o%% *}"
  [[ "${_o}" =~ ^[0-9a-f]{32}$ ]] || return 1
  [ "${_o}" != "d41d8cd98f00b204e9800998ecf8427e" ] || return 1
  echo "${_o}"
}

# One drop under the codebase $2 by every running version, the files changed
# at or after $3 (0: every compiled file), with cgi-fcgi at $1; $4 names it.
# It fails when the helper could not be written or a version did not answer;
# a version that did not answer is not asked again in this pass
# (_OCD_MUTE, set by _ocd_pass).
_ocd_sweep() {
  local _fcgi="${1}" _r="${2}" _s="${3}" _sock _v _out _sum="" _rc=0
  _ocd_helper_ensure || {
    echo "$(date) ${_r}: helper not written; nothing dropped" >> "${_OCD_LOG}"
    return 1
  }
  for _sock in /run/www[0-9]*.fpm.socket; do
    [ -S "${_sock}" ] || continue
    _v="${_sock#/run/www}"
    _v="${_v%.fpm.socket}"
    if [ -n "${_OCD_MUTE[${_v}]:-}" ]; then
      _sum="${_sum} ${_v}:[not asked]"
      _rc=1
      continue
    fi
    _out="$(env -i SCRIPT_FILENAME="${_OCD_PHP}" SCRIPT_NAME=/boa-fpm-ops.php \
      REQUEST_METHOD=GET BOA_FPM_OP=opcache-drop BOA_FPM_ROOT="${_r}" \
      BOA_FPM_SINCE="${_s}" /usr/bin/timeout 10 "${_fcgi}" -bind -connect "${_sock}" \
      2> /dev/null | tr -d '\r' | grep -m 1 '^BOAOPS ')"
    _out="${_out#BOAOPS }"
    if [ -z "${_out}" ]; then
      _OCD_MUTE[${_v}]=1
      _rc=1
    fi
    _sum="${_sum} ${_v}:[${_out:-no answer}]"
  done
  echo "$(date) ${_r}: ${4} drop, files changed since ${_s}:${_sum}" >> "${_OCD_LOG}"
  return "${_rc}"
}

# A drop under an armed root, and the line it leaves in armed.new: the next
# drop starts from this pass when every version answered, else from where
# this one did, at the next look, 30 seconds after this drop returned (late
# in a pass, after a long walk, that is well after the pass began). After the
# third drop in a row that a version did not answer, that version keeps what
# it holds until its next reload.
# With $8, the reason the watch ends, the watch ends once the drop is done.
_ocd_drop_step() {
  local _fcgi="${1}" _r="${2}" _s="${3}" _a="${4}" _f="${5}" _now="${6}"
  local _end="${8:-}"
  if _ocd_sweep "${_fcgi}" "${_r}" "${_s}" "${7}"; then
    :
  elif [ "${_f}" -ge 2 ]; then
    echo "$(date) ${_r}: a version did not answer three drops in a row; not asked again" >> "${_OCD_LOG}"
  else
    echo "${_s} $(date +%s) ${_a} $(( _f + 1 )) ${_r}" >> "${_OCD_RUN}/armed.new"
    return 0
  fi
  if [ -n "${_end}" ]; then
    echo "$(date) ${_r}: ${_end}; no longer watched" >> "${_OCD_LOG}"
  else
    echo "${_now} ${_now} ${_a} 0 ${_r}" >> "${_OCD_RUN}/armed.new"
  fi
}

# Each line in roots: installed.json's ctime when last read, the ctime it had
# when its content last changed (a chmod changes the first alone), the md5 of
# that content (- before it was first read) and the time the codebase was
# first missed (0 while it is there). Each line in armed: the time the files
# still to drop were written from (0: all of them), the time of the last look,
# the time the watch began or last saw new content (0: it ends at its next
# look) and the drops in a row a version did not answer.
# A line of the earlier form, without the last number, reads as 0.
_ocd_pass() {
  local _fcgi="${1}" _now _t0 _r _o _ij _st _c _z _b _m _g _oc _ob _om
  local _s _k _a _f _as _ak _aa _af _hit _rc _end _l _rl _ijl _sb
  declare -A _oldC=() _oldB=() _oldM=() _oldG=() _arm=() _live=() _reads=() _ijs=()
  declare -A _kept=() _gone=() _OCD_MUTE=()
  _now=$(date +%s)
  if [ -f "${_OCD_RUN}/roots" ]; then
    while read -r _c _b _m _g _r; do
      if [[ ! "${_g}" =~ ^[0-9]+$ ]]; then
        _r="${_g}"
        _g=0
      fi
      [[ -n "${_r}" && "${_c}" =~ ^[0-9]+$ && "${_b}" =~ ^[0-9]+$ ]] || continue
      _oldC[${_r}]="${_c}"
      _oldB[${_r}]="${_b}"
      _oldM[${_r}]="${_m}"
      _oldG[${_r}]="${_g}"
    done < "${_OCD_RUN}/roots"
  fi
  if [ -f "${_OCD_RUN}/armed" ]; then
    while read -r _s _k _a _f _r; do
      if [[ ! "${_f}" =~ ^[0-9]+$ ]]; then
        _r="${_f}"
        _f=0
      fi
      [[ -n "${_r}" && "${_s}" =~ ^[0-9]+$ && "${_k}" =~ ^[0-9]+$ \
        && "${_a}" =~ ^[0-9]+$ ]] || continue
      _arm[${_r}]="${_s} ${_k} ${_a} ${_f}"
    done < "${_OCD_RUN}/armed"
  fi
  : > "${_OCD_RUN}/roots.new" || return 1
  # each account's first codebase comes first, then each one's second, the
  # accounts' order turned by one each minute, so the read clock below is not
  # spent on the same accounts first pass after pass; it starts once the
  # alias files are read
  mapfile -t _rl < <(_ocd_roots | while IFS= read -r _r; do
      _o="${_r#/data/disk/}"
      echo "${_o%%/*} ${_r}"
    done | awk -v m="$(( _now / 60 ))" '
      !($1 in a) { a[$1] = k++ }
      { r[NR] = $2; w[NR] = $1; n[NR] = ++c[$1] }
      END { for (i = 1; i <= NR; i++) print n[i], (a[w[i]] + m) % k, r[i] }' \
    | sort -s -k1,1n -k2,2n | cut -d' ' -f3-)
  _t0=$(date +%s)
  # every installed.json's time and size from one stat a few hundred files,
  # each taken while at most two seconds old, else by a stat of its own
  _ijl=()
  for _r in "${_rl[@]}"; do
    _ij="${_r}/vendor/composer/installed.json"
    if [ -f "${_ij}" ] && [ ! -L "${_ij}" ]; then
      _ijl+=("${_ij}")
    fi
  done
  _sb="${SECONDS}"
  for (( _c = 0; _c < ${#_ijl[@]}; _c += 500 )); do
    while read -r _st _z _ij; do
      _ijs[${_ij}]="${_st} ${_z}"
    done < <(stat -c '%Z %s %n' -- "${_ijl[@]:_c:500}" 2> /dev/null)
  done
  for _r in "${_rl[@]}"; do
    _ij="${_r}/vendor/composer/installed.json"
    [ -f "${_ij}" ] && [ ! -L "${_ij}" ] || continue
    if [ -n "${_ijs[${_ij}]:-}" ] && (( SECONDS - _sb < 2 )); then
      _st="${_ijs[${_ij}]}"
    else
      _st="$(stat -c '%Z %s' -- "${_ij}" 2> /dev/null)"
    fi
    _c="${_st% *}"
    _z="${_st#* }"
    [[ "${_c}" =~ ^[0-9]+$ && "${_z}" =~ ^[0-9]+$ ]] || continue
    _live[${_r}]=1
    _oc="${_oldC[${_r}]:-}"
    _ob="${_oldB[${_r}]:-}"
    _om="${_oldM[${_r}]:-}"
    _b="${_ob}"
    _m="${_om}"
    if [ "${_c}" != "${_oc}" ]; then
      # its time changed: read the content, at most 20 files of one account
      # a pass and none once the pass has run 30 seconds; an empty file or
      # one too large for an installed.json has no content to compare, and is
      # read again only once it changes, unless it may still be being written;
      # a read that failed or was put off is tried again at the next pass
      _o="${_r#/data/disk/}"
      _o="${_o%%/*}"
      _m=""
      if [ "${_z}" -gt 0 ] && [ "${_z}" -le 33554432 ] \
        && [ "${_reads[${_o}]:-0}" -lt 20 ] \
        && [ $(( $(date +%s) - _t0 )) -lt 30 ]; then
        _reads[${_o}]=$(( ${_reads[${_o}]:-0} + 1 ))
        _m="$(_ocd_md5 "${_ij}")"
      fi
      if [ -z "${_m}" ]; then
        if { [ "${_z}" -eq 0 ] || [ "${_z}" -gt 33554432 ]; } \
          && [ "${_c}" -lt $(( _now - 1 )) ]; then
          echo "${_c} ${_ob:-0} ${_om:--} 0 ${_r}" >> "${_OCD_RUN}/roots.new"
        else
          echo "${_oc:-0} ${_ob:-0} ${_om:--} 0 ${_r}" >> "${_OCD_RUN}/roots.new"
        fi
        continue
      fi
      if [ -z "${_om}" ] || [ "${_om}" = "-" ]; then
        # the first sight of a codebase only records it
        _b="${_c}"
      elif [ "${_m}" != "${_om}" ]; then
        # a change is first dropped from the time the earlier content was
        # written; a tree moved back into place keeps file times older than
        # that, so it is dropped whole (Composer writes the file again within
        # one second, which is no move back)
        _s="${_ob}"
        [ "${_c}" -lt "${_ob}" ] && _s=0
        if [ -n "${_arm[${_r}]:-}" ]; then
          # already watched: its next look drops what was written since its
          # last drop (the whole tree when one was moved back)
          read -r _as _ak _aa _af <<< "${_arm[${_r}]}"
          [ "${_s}" = "0" ] && _as=0
          # new content starts its 6 hours again; seen while a slow walk's
          # end waits (a drop a version did not answer), the watch goes on,
          # its next drop at the next look, from where that one started
          _aa="${_now}"
          _arm[${_r}]="${_as} ${_ak} ${_aa} ${_af}"
        else
          _arm[${_r}]="${_s} 0 ${_now} 0"
          echo "$(date) ${_r}: installed.json changed; watching" >> "${_OCD_LOG}"
        fi
        _b="${_c}"
      fi
    fi
    # Composer writes installed.json again after each package: one written in
    # this second may change again in it with no new time, so it is read
    # again at the next pass
    [ "${_c}" -lt "${_now}" ] || _c=$(( _c - 1 ))
    echo "${_c} ${_b} ${_m} 0 ${_r}" >> "${_OCD_RUN}/roots.new"
  done
  # a codebase not seen in this pass (its installed.json gone for a while, as
  # when vendor/ is removed before a reinstall, or its folder swapped) keeps
  # its line, so its return is judged against what it was: a version can hold
  # its compiled files for as long as it is not reloaded. The 200 last gone of
  # one account are kept.
  while read -r _g _r; do
    _o="${_r#/data/disk/}"
    _o="${_o%%/*}"
    [ "${_gone[${_o}]:-0}" -lt 200 ] || continue
    _gone[${_o}]=$(( ${_gone[${_o}]:-0} + 1 ))
    _kept[${_r}]=1
    echo "${_oldC[${_r}]} ${_oldB[${_r}]} ${_oldM[${_r}]:--} ${_g} ${_r}" >> "${_OCD_RUN}/roots.new"
  done < <(for _r in "${!_oldC[@]}"; do
      [ -n "${_live[${_r}]:-}" ] && continue
      _g="${_oldG[${_r}]}"
      [ "${_g}" = "0" ] && _g="${_now}"
      echo "${_g} ${_r}"
    done | sort -rn)
  : > "${_OCD_RUN}/armed.new" || return 1
  # each account's watch looked at longest ago comes first, then each one's
  # next, so neither one account's many watches nor the order of the
  # accounts holds another's back pass after pass; the watch of a codebase
  # gone for now only waits, so it takes no account's turn
  mapfile -t _l < <(for _r in "${!_arm[@]}"; do
      read -r _s _k _a _f <<< "${_arm[${_r}]}"
      _o="${_r#/data/disk/}"
      _o="${_o%%/*}"
      [ -n "${_live[${_r}]:-}" ] || _o="."
      echo "${_k} ${_o} ${_r}"
    done | sort -k1,1n -k3,3 \
    | awk '$2 == "." { print 0, $1, $3; next } { print ++n[$2], $1, $3 }' \
    | sort -s -k1,1n -k2,2n | cut -d' ' -f2-)
  for _r in "${_l[@]}"; do
    _r="${_r#* }"
    read -r _s _k _a _f <<< "${_arm[${_r}]}"
    _end=""
    if [ "${_a}" = "0" ]; then
      _end="its files took over 60 seconds to walk"
    elif [ $(( _now - _a )) -gt 21600 ]; then
      _end="watched for 6 hours"
    fi
    if [ -z "${_live[${_r}]:-}" ] && [ -z "${_kept[${_r}]:-}" ]; then
      echo "$(date) ${_r}: gone, its record not kept; no longer watched" >> "${_OCD_LOG}"
    elif [ -z "${_live[${_r}]:-}" ] || [ $(( $(date +%s) - _t0 )) -ge 45 ]; then
      # a codebase gone for now keeps its watch as it is, until it is back,
      # and so does one this pass has no time left for
      echo "${_s} ${_k} ${_a} ${_f} ${_r}" >> "${_OCD_RUN}/armed.new"
    elif [ "${_k}" = "0" ]; then
      _ocd_drop_step "${_fcgi}" "${_r}" "${_s}" "${_a}" "${_f}" "${_now}" first
    elif [ $(( _now - _k )) -lt 30 ]; then
      echo "${_s} ${_k} ${_a} ${_f} ${_r}" >> "${_OCD_RUN}/armed.new"
    elif [ -n "${_end}" ]; then
      # the watch ends at a look, with a drop of what was written since the
      # last one, a change seen while watched included
      _ocd_drop_step "${_fcgi}" "${_r}" "${_s}" "${_a}" "${_f}" "${_now}" again "${_end}"
    elif [ "${_s}" = "0" ] || [ "${_f}" -gt 0 ]; then
      # a tree moved back while watched, or a drop a version did not answer
      _ocd_drop_step "${_fcgi}" "${_r}" "${_s}" "${_a}" "${_f}" "${_now}" again
    else
      # a PHP file written since the last drop began (in its second too):
      # drop again; the Drush lock's closed folders are never opened
      _hit="$(timeout 60 find "${_r}" -xdev \( -name .git -o -name node_modules \
        -o -path '*/sites/*/files' -o -path '*/sites/*/private' \
        -o -path "*/vendor/drush" -o -path "*/vendor/symfony/console/Input" \
        -o -path "*/vendor/symfony/console/Style" \) -prune -o -type f \
        \( -name '*.php' -o -name '*.inc' -o -name '*.module' -o -name '*.theme' \
        -o -name '*.install' -o -name '*.profile' -o -name '*.engine' \) \
        -newerct "@$(( _s - 1 ))" -print -quit 2> /dev/null)"
      _rc=$?
      if [ -n "${_hit}" ]; then
        _ocd_drop_step "${_fcgi}" "${_r}" "${_s}" "${_a}" "${_f}" "${_now}" again
      elif [ "${_rc}" -eq 124 ]; then
        # too large to watch: what was written since the last drop is dropped
        # all the same, and the watch ends; one a version did not answer is
        # kept with no start time, so its next look ends it the same way
        _ocd_drop_step "${_fcgi}" "${_r}" "${_s}" 0 "${_f}" "${_now}" again \
          "its files took over 60 seconds to walk"
      elif [ $(( _now - _s )) -lt 300 ]; then
        echo "${_s} ${_now} ${_a} ${_f} ${_r}" >> "${_OCD_RUN}/armed.new"
      else
        echo "$(date) ${_r}: no PHP file written for 5 minutes; no longer watched" >> "${_OCD_LOG}"
      fi
    fi
  done
  mv -f "${_OCD_RUN}/roots.new" "${_OCD_RUN}/roots"
  mv -f "${_OCD_RUN}/armed.new" "${_OCD_RUN}/armed"
}

_fpm_opcache_drop_changed() {
  # a passive mirror serves nothing; its static/ is the active box's copy
  [ -e "/root/.standby.cnf" ] && return 0
  [ -e "/run/fmp_wait.pid" ] && return 0
  local _fcgi
  _fcgi="$(command -v cgi-fcgi 2> /dev/null)"
  [ -n "${_fcgi}" ] || return 0
  if [ ! -d "${_OCD_RUN}" ] || [ -L "${_OCD_RUN}" ]; then
    rm -f "${_OCD_RUN}"
    mkdir -m 0700 "${_OCD_RUN}" 2> /dev/null || return 0
  fi
  # The pass runs apart, so a slow one never holds this script's own lock,
  # which every later run of the PHP-FPM watchdogs takes; it gets no copy of
  # that lock and holds its own.
  (
    if [[ "${_LOCK_FD:-}" =~ ^[0-9]+$ ]] && [ "${_LOCK_FD}" != "9" ]; then
      exec {_LOCK_FD}>&-
    fi
    flock -n 9 || exit 0
    _ocd_pass "${_fcgi}"
  ) 9> "${_OCD_RUN}/lock" < /dev/null > /dev/null 2>&1 &
}

_fpm_health_check_fix() {
  _thisErrLog=
  _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  # The versions the sites and the panel run come first: when a database
  # restart stops every version at once, Nginx is back within seconds and
  # sends requests to them while versions nobody uses would still be healing.
  _ORD=""
  for e in "${_PHP_FPM_VERSION//[^0-9]/}" "${_HM_FPM_VERSION//[^0-9]/}"; do
    if [ -n "${e}" ] && [[ " ${_PHP_V} " == *" ${e} "* ]] \
      && [[ " ${_ORD} " != *" ${e} "* ]]; then
      _ORD="${_ORD} ${e}"
    fi
  done
  for e in ${_PHP_V}; do
    [[ " ${_ORD} " == *" ${e} "* ]] || _ORD="${_ORD} ${e}"
  done
  _PHP_V="${_ORD}"
  # One grace for reloads, shared by every version found down: a grace per
  # version makes each one wait for every version listed before it.
  _DOWN_V=""
  # Every version is read from one list of the masters; a version that reads
  # as down is asked again by its own pgrep after the grace below.
  _FPM_MASTERS="$(pgrep -u root -U root -af '^php-fpm: master process' 2> /dev/null)"
  _FPM_MASTERS_SET=YES
  for e in ${_PHP_V}; do
    _fpm_held "${e}" && continue
    if [ -e "/etc/init.d/php${e}-fpm" ] && [ -x "/opt/php${e}/bin/php" ]; then
      _fpm_health_ok "${e}" || _DOWN_V="${_DOWN_V} ${e}"
    fi
  done
  _FPM_MASTERS_SET=""
  [ -n "${_DOWN_V}" ] || return 0
  sleep 2
  for e in ${_DOWN_V}; do
    if [ -e "/etc/init.d/php${e}-fpm" ] && [ -x "/opt/php${e}/bin/php" ]; then
      _pat="^php-fpm: master process.*/opt/php${e}/etc/php${e}-fpm.conf"

      _ok_master=false; _ok_socket=false; _ok_pid=false
      pgrep -u root -U root -f "${_pat}" >/dev/null 2>&1 && _ok_master=true
      [ -S "/run/www${e}.fpm.socket" ] && _ok_socket=true
      [ -s "/run/php${e}-fpm.pid" ] && _ok_pid=true

      if ! ${_ok_master} || ! ${_ok_socket} || ! ${_ok_pid}; then
        _sql_mutation_began && break
        # Per-version cooldown: /run/php<ver>-fpm.cooldown, gated by
        # _FPM_COOLDOWN_SECS
        _cd="/run/php${e}-fpm.cooldown"
        _now=$(date +%s)
        if [ -s "${_cd}" ]; then
          _ts=$(cat "${_cd}" 2>/dev/null | tr -d '\n')
          if [ -n "${_ts}" ]; then
            _delta=$(( _now - _ts ))
            if [ "${_delta}" -lt "${_FPM_COOLDOWN_SECS}" ]; then
              echo "$(date) INFO: php${e}-fpm unhealthy but in cooldown (${_delta}s < ${_FPM_COOLDOWN_SECS}s); skipping restart" >> ${_pthOml}
              continue
            fi
          fi
        fi

        : > /run/fmp_wait.pid
        : > /run/restarting_fmp_wait.pid

        echo "$(date) php${e}-fpm health failed (master=${_ok_master} socket=${_ok_socket} pid=${_ok_pid}) — restart" >> ${_pthOml}
        [ -d "/var/backups/php-logs/${_NOW}" ] || mkdir -p /var/backups/php-logs/${_NOW}/
        mv -f /var/log/php/php${e}-fpm-error.log /var/backups/php-logs/${_NOW}/ &> /dev/null
        service "php${e}-fpm" restart

        # Readiness poll, bounded: a master that just restarted can take a
        # few seconds to bind its socket under load, and one second of
        # patience escalated to a needless stop/start.
        _w=0
        _ok_master=false; _ok_socket=false; _ok_pid=false
        while [ "${_w}" -lt 10 ]; do
          sleep 1
          _ok_master=false; _ok_socket=false; _ok_pid=false
          pgrep -u root -U root -f "${_pat}" >/dev/null 2>&1 && _ok_master=true
          [ -S "/run/www${e}.fpm.socket" ] && _ok_socket=true
          [ -s "/run/php${e}-fpm.pid" ] && _ok_pid=true
          if ${_ok_master} && ${_ok_socket} && ${_ok_pid}; then
            break
          fi
          _w=$(( _w + 1 ))
        done

        if ${_ok_master} && ${_ok_socket} && ${_ok_pid}; then
          _thisErrLog="$(date) PHP-FPM ${e} was down, restarted"
          echo ${_thisErrLog} >> ${_pthOml}
          date +%s > "${_cd}"
        else
          # As last resort: stop/start for only this version
          echo "$(date) php${e}-fpm still unhealthy after restart; stop/start" >> ${_pthOml}
          service "php${e}-fpm" stop
          sleep 1
          [ -d "/var/backups/php-logs/${_NOW}" ] || mkdir -p /var/backups/php-logs/${_NOW}/
          mv -f /var/log/php/php${e}-fpm-error.log /var/backups/php-logs/${_NOW}/ &> /dev/null
          service "php${e}-fpm" start
          date +%s > "${_cd}"
        fi

        rm -f /run/fmp_wait.pid /run/restarting_fmp_wait.pid
      fi
    fi
  done
  if [ -n "${_thisErrLog}" ]; then
    _incident_email_report "PHP-FPM was down, restarted"
    echo >> ${_pthOml}
  fi
}

_fpm_tmp_enforce
_fpm_held_read

###
### Stand down while the database is being deliberately restarted
###
export _SQL_MUTATION_MAX_MINS=${_SQL_MUTATION_MAX_MINS//[^0-9]/}
: "${_SQL_MUTATION_MAX_MINS:=15}"

if [ ! -e "/run/max_load.pid" ] && [ ! -e "/run/critical_load.pid" ] \
  && ! _sql_mutation_in_flight; then
  _fpm_apcu_reload_sentinel
  _fpm_logs_empty
  _fpm_duplicate_instances_detection
  _fpm_listen_conflict_detection
  _fpm_proc_max_detection
  _fpm_timeout_detection
  _fpm_sockets_healing
  _fpm_fastcgi_temp
  _fpm_giant_log_detection
  _fpm_health_check_fix
  if [ ! -e "/root/.high_traffic.cnf" ] \
    && [ ! -e "/root/.giant_traffic.cnf" ]; then
    _spawn_detached 'bash /var/xdrago/monitor/check/segfault_alert.sh'
  fi
  _fpm_opcache_drop_changed
fi

echo DONE!
exit 0
