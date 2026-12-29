#!/bin/bash

# Environment setup
export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

_monPath="/var/xdrago/monitor/check"

# PHP-idle surgery quiesce: barracuda holds this while swapping PHP
# versions; a marker whose owner PID is gone is stale (crashed run) and
# is cleared, never obeyed -- and /run clears itself on reboot.
if [ -e "/run/boa_php_idle_quiesce.pid" ]; then
  _qsPid=$( { tr -dc '0-9' < /run/boa_php_idle_quiesce.pid; } 2>/dev/null )
  if [ -n "${_qsPid}" ] && kill -0 "${_qsPid}" 2>/dev/null; then
    exit 0
  fi
  rm -f /run/boa_php_idle_quiesce.pid
fi

# The calls of the role watchdog below. It runs before this script takes its
# lock and reaches the load control, so a server that does not answer must
# cost seconds here. -k, because mysqladmin catches the TERM and waits on.
_role_ping() {
  timeout -k 2 5 mysqladmin --connect-timeout=2 ping &> /dev/null
}

_role_replica() {
  # The replica status in _rplState and the client's own status in _rplRc, in
  # the dialect the server knows. An answer that ran out of time is a failed
  # probe, never an empty one, and the other dialect is not asked then.
  _rplState=$(timeout -k 2 10 mysql --connect-timeout=3 -e "SHOW REPLICA STATUS\G" 2>/dev/null)
  _rplRc=$?
  if [ "${_rplRc}" -ne "0" ] && [ "${_rplRc}" -ne "124" ] && [ "${_rplRc}" -ne "137" ]; then
    _rplState=$(timeout -k 2 10 mysql --connect-timeout=3 -e "SHOW SLAVE STATUS\G" 2>/dev/null)
    _rplRc=$?
  fi
}

_role_sro() {
  # Prints super_read_only as 0 or 1; nothing when it could not be read.
  timeout -k 2 10 mysql --connect-timeout=3 -N -e 'SELECT @@super_read_only' 2>/dev/null | tr -dc '0-9'
}

# Standby role watchdog: a passive replication target stays a WORKING BOA
# box -- cron armed, duplicity, IDS and every watchdog live -- and its
# passivity comes from per-job gates on /root/.standby.cnf in every local
# writer, never from stopping cron. This block only keeps the MARKER
# honest, and it must never exit: everything below it (the monitor
# fan-out, hackcheck and friends) runs on a standby box like on any other.
# Everything ambiguous is log-only: a probe that ERRORS (mysqladmin ping
# returns 0 even on Access denied, so broken /root/.my.cnf credentials
# land here, not in the ping branch) proves nothing about the role, and
# acting blind on a box that might be hand-promoted production must never
# happen. A probe that runs clean and returns EMPTY is definitive the
# other way -- no replica config -- so the marker is stale (an abandoned
# init, or a hand promotion after source loss, which can never run the
# cutover-side removal) and is self-removed here: that is what revives
# runner.sh's marker-alone gates on a hand-promoted box. EXCEPT while an
# xmass init is in flight: init writes the marker BEFORE replication
# exists (the copied-in datadir needs the write gates from its first
# minute), so a clean-and-empty probe is EXPECTED then and the marker must
# survive it. The in-flight signal is touched by xmass at every init phase
# boundary and carries a generous age ceiling so self-removal resumes if
# an init dies without cleanup -- but it lives in /run, which is tmpfs, so
# it is mirrored below to a reboot-proof twin beside the marker.
if [ -e "/root/.standby.cnf" ]; then
  # Mirror the in-flight signal to /root, where a reboot cannot wipe it.
  # A target reboot inside the seed window (host maintenance, panic, a
  # hand reboot) empties /run while the box sits on a copied-in production
  # datadir with no replication yet: the probe below would then run
  # clean-and-empty with no signal left, self-remove the marker within a
  # minute, and un-gate every local writer. The twin carries the same age
  # ceiling as the /run file, so a dead init still ages out, and it is
  # reaped the moment the window is definitively over (replication
  # confirmed, marker gone, or marker self-removed).
  # The twin carries the SIGNAL's own mtime, not "now": re-stamping it every
  # minute restarted its ceiling at the moment the mirroring stopped, so a
  # dead init read as in flight for up to twice the 2880 minutes.
  if [ -n "$(find /run/boa_xmass_init.pid -mmin -2880 2>/dev/null)" ]; then
    touch -r /run/boa_xmass_init.pid /root/.standby.init.pid
  fi
  if _role_ping; then
    _role_replica
    if [ "${_rplRc}" -eq "0" ] && [ -n "${_rplState}" ]; then
      # Confirmed replica: marker and role agree; the per-job gates carry
      # the passivity, so there is nothing to enforce here. The init
      # window is definitively over once replication runs, so the
      # reboot-proof twin goes: a leftover would hold the marker through a
      # LATER hand promotion, which is exactly what this block is for.
      # A lost-replica episode, if any, is over too.
      rm -f /root/.standby.init.pid /run/boa_standby_lost_logged.pid \
        /run/boa_standby_stall_logged.pid
    elif [ "${_rplRc}" -eq "0" ]; then
      if [ -n "$(find /run/boa_xmass_init.pid /root/.standby.init.pid \
        -mmin -2880 2>/dev/null)" ]; then
        # A window is open: hold the marker. Silently while a live xmass
        # owns it -- the in-flight files are the record, and a log line
        # per minute would flood the log for the whole seed leg. But
        # "held" must not mean "silent for 48 hours": xmass re-touches its
        # /run signal at every init phase boundary and every 1200 s from
        # its keepalive, so on a box whose DB is still locked a signal
        # untouched for 90 minutes means no live run owns this window --
        # a replica lost before
        # this watchdog confirmed it, or a re-init that died between its
        # reset and its re-point. Log-only, once per episode, and only
        # while the DB is locked: a cutover's tail past step 11.5 is
        # unlocked and may run longer than that. Both carriers are read:
        # the twin holds the signal's own timestamp, so a target reboot
        # inside a live window (which empties /run) is not an abandoned
        # init, while a dead one still ages past the bound. A cutover
        # writes the pair once at its step 8 and never refreshes it, so a
        # cutover parked before its step 11.5 trips the same line -- the
        # recovery there is to resume it. The twin is KEPT: it still gates
        # restore-target, autosync and the unattended reboot. The web
        # tier does not depend on any of this -- the nginx watchdog holds
        # it on the database's own answer.
        if [ -n "$(find /run/boa_xmass_init.pid /root/.standby.init.pid \
          -mmin -90 2>/dev/null)" ]; then
          rm -f /run/boa_standby_stall_logged.pid
        elif [ ! -e "/run/boa_standby_stall_logged.pid" ] \
          && [ "$(_role_sro)" = "1" ]; then
          touch /run/boa_standby_stall_logged.pid
          echo "Standby marker present, NO replica config, the DB still read-only and the xmass in-flight signal untouched for over 90 minutes: no live xmass run owns this box (a dead init, or a cutover parked before its step 11.5 -- resume it) -- marker KEPT, web tier held, VERIFY THIS BOX ('xmass status' on the active names the recovery) on $(date)" \
            >> /var/log/boa/standby.quiesce.log
        fi
      elif _rplSro=$(_role_sro); [ "${_rplSro}" = "0" ]; then
        # No replica config AND the DB unlocked: only a cutover does that
        # (its step 11.5 clears super_read_only on the promoted box before
        # step 15 removes the marker), so a marker still here is the
        # leftover of a step 15 that could not confirm its removal. Drop it,
        # with the standby preparation mark that goes with it.
        rm -f /root/.standby.cnf /root/.standby.prep.cnf /root/.standby.init.pid /run/boa_standby_lost_logged.pid \
          /run/boa_standby_stall_logged.pid
        echo "Removed STALE /root/.standby.cnf: probe ran clean, box has NO replica config and its DB is unlocked (promoted) on $(date)" \
          >> /var/log/boa/standby.quiesce.log
      elif [ "${_rplSro}" != "1" ]; then
        # Not read, so neither promoted nor lost: nothing is decided on it.
        echo "Standby marker present, NO replica config, but super_read_only could not be read (credentials, or no answer in time?) -- no action taken, VERIFY THIS BOX on $(date)" \
          >> /var/log/boa/standby.quiesce.log
      else
        # No replica config but the DB still read-only: a LOST replica
        # (RESET REPLICA ALL by hand, a failed re-init), not a promotion.
        # Dropping the marker here would un-gate every local writer and
        # start the web tier on a box that still carries the source's
        # identity -- a second active. Hold it; the operator decides
        # ('xmass status' on the active names both recoveries). Logged
        # once per episode, not per minute.
        if [ ! -e "/run/boa_standby_lost_logged.pid" ]; then
          touch /run/boa_standby_lost_logged.pid
          echo "Standby marker present, NO replica config but the DB is still read-only: a LOST replica, not a promotion -- marker KEPT, VERIFY THIS BOX ('xmass status' on the active names the recovery) on $(date)" \
            >> /var/log/boa/standby.quiesce.log
        fi
      fi
    else
      echo "Standby marker present but the role probe FAILED (credentials?) -- no action taken, VERIFY THIS BOX on $(date)" \
        >> /var/log/boa/standby.quiesce.log
    fi
  else
    # mysqld down (still booting, or crashed -- or deliberately stopped
    # for the whole xtrabackup copy-back): the role cannot be judged yet,
    # defer. Logged ONCE per outage, not per minute: a multi-hour restore
    # would otherwise flood the log.
    if [ ! -e "/run/boa_standby_defer_logged.pid" ]; then
      touch /run/boa_standby_defer_logged.pid
      echo "Standby marker present, mysqld unreachable, deferring on $(date)" \
        >> /var/log/boa/standby.quiesce.log
    fi
  fi
fi
# Reap the reboot-proof in-flight twin whenever the marker itself is gone
# (cutover promotion, an init unwind, a hand removal): it only ever
# qualifies a marker, and a leftover would hold the marker written by the
# NEXT seed run long past that run's own window.
# The promoted latch and the nginx watchdog's probe stamp go with it: they
# only ever qualify a marker too, and a latch that outlived one would read
# the NEXT seed of this box as promoted until its first definitive probe.
[ -e "/root/.standby.cnf" ] || rm -f /root/.standby.init.pid \
  /var/log/boa/.standby_promoted.pid /run/boa_standby_role_probed.pid \
  /run/boa_standby_stall_logged.pid /run/boa_standby_noretrofit_logged.pid
# The standby preparation mark that xmass init marked committed goes once
# the box reads as promoted, as a leftover standby marker does above: no
# marker, NO replica config, the DB unlocked. A promotion by hand without
# post-mig, or a mirror retired by removing its marker, would otherwise
# keep every account here from converting to its own web group for good.
# A mark not yet committed is a box still being prepared, which reads the
# same: it is kept.
if [ -e "/root/.standby.prep.cnf" ] && [ ! -e "/root/.standby.cnf" ] \
  && grep -q '^committed' /root/.standby.prep.cnf 2>/dev/null \
  && _role_ping; then
  _role_replica
  if [ "${_rplRc}" -eq "0" ] && [ -z "${_rplState}" ] \
    && [ "$(_role_sro)" = "0" ]; then
    rm -f /root/.standby.prep.cnf
    echo "Removed the committed /root/.standby.prep.cnf: no standby marker, NO replica config and the DB unlocked (promoted or retired) on $(date)" \
      >> /var/log/boa/standby.quiesce.log
  fi
fi
# Reap the defer-log stamp whenever the deferral condition no longer
# holds (mysqld back, or the marker itself gone) -- a leaked stamp would
# silently swallow the log line for the NEXT genuine outage.
if [ -e "/run/boa_standby_defer_logged.pid" ]; then
  if [ ! -e "/root/.standby.cnf" ] || _role_ping; then
    rm -f /run/boa_standby_defer_logged.pid
  fi
fi

# shellcheck disable=SC1091
[ -e "/root/.barracuda.cnf" ] && source /root/.barracuda.cnf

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

# Duplicity runs in flight, counted from root's processes alone: root's own
# duplicity, and root's mybackup pass, which runs an account's queued restore
# as the account through su. An account's own process is never counted: the
# account's site code runs as its backend user in tasks and can give a
# process any command line.
_dcy_live_count() {
  local _a _b _c
  _a=$(pgrep -u root -U root -fc '^([^ ]*/)?((ba|da)?sh|python[0-9.]*) (-[^ ]+ )*[^ ]*duplicity( |$)' 2> /dev/null)
  _b=$(pgrep -u root -U root -fc '^[^ ]*duplicity( |$)' 2> /dev/null)
  _c=$(pgrep -u root -U root -fc '^([^ ]*/)?((ba|da)?sh|python[0-9.]*) (-[^ ]+ )*[^ ]*mybackup( |$)' 2> /dev/null)
  echo $(( ${_a:-0} + ${_b:-0} + ${_c:-0} ))
}

# A dump or load in flight: root's own mydumper or myloader, or one an
# account's backend user runs (provision dumps and loads a site's database as
# the account) when the file it runs is one root installed under the name:
# the one on the PATH, the build beside the installed mydumper (the myloader
# wrapper on the PATH is a script that execs it) or the wrapper's fallbacks.
# Compared by device and inode: a path read through /proc can name a file of
# another mount namespace, and a copy or a link only carries the name.
_dump_tool_live() {
  local _p="" _x="" _e="" _md="" _ok=" " _bU=""
  pgrep -u root -U root -x "${1}" > /dev/null 2>&1 && return 0
  _md=$(readlink -f /usr/local/bin/mydumper 2> /dev/null)
  [ -n "${_md}" ] && [ -x "${_md}" ] \
    || _md=$(readlink -f "$(command -v mydumper 2> /dev/null)" 2> /dev/null)
  for _x in "$(command -v "${1}" 2> /dev/null)" "${_md:+${_md%/*}/${1}}" \
    "/usr/local/bin/${1}.bin" "/usr/bin/${1}"; do
    case "${_x}" in /*) ;; *) continue ;; esac
    [ -x "${_x}" ] || continue
    _e=$(stat -L -c '%d:%i' "${_x}" 2> /dev/null)
    [ -n "${_e}" ] && _ok="${_ok}${_e} "
  done
  [ "${_ok}" != " " ] || return 1
  _bU="$(_boa_run_uids)"
  for _p in $(pgrep -u "${_bU}" -U "${_bU}" -x "${1}" 2> /dev/null); do
    _e=$(stat -L -c '%d:%i' "/proc/${_p}/exe" 2> /dev/null)
    [ -n "${_e}" ] || continue
    case "${_ok}" in *" ${_e} "*) return 0 ;; esac
  done
  return 1
}

# Sanitize numeric variables (allow digits and decimal point)
_sanitize_number() {
  echo "$1" | sed 's/[^0-9.]//g'
}

# Paths
_pthOml="/var/log/boa/high.load.incident.log"

# Load _RATIO defaults + sanitize
_CPU_CRIT_RATIO="$(_sanitize_number "${_CPU_CRIT_RATIO}")"
_CPU_MAX_RATIO="$(_sanitize_number "${_CPU_MAX_RATIO}")"
_CPU_SPIDER_RATIO="$(_sanitize_number "${_CPU_SPIDER_RATIO}")"
_LOAD_IOWAIT_MIN="$(_sanitize_number "${_LOAD_IOWAIT_MIN}")"
_RESUME_FRACTION="$(_sanitize_number "${_RESUME_FRACTION}")"

# ===== Config (ratios per CPU) =====
: "${_CPU_CRIT_RATIO:=8.1}"    # CRIT: pause web + kill long procs + block spiders
: "${_CPU_MAX_RATIO:=6.1}"     # MAX:  pause web + block spiders
: "${_CPU_SPIDER_RATIO:=2.1}"  # SPIDER: allow web; block spiders only
: "${_LOAD_IOWAIT_MIN:=10}"    # min system iowait% to treat high load as disk-bound (gates the backup pause-skip)
# Digits-and-dots sanitising can leave a bare dot behind, and a non-numeric
# threshold turns the awk comparison in _load_is_iowait_bound into a string
# compare that inverts the guard. Reset anything non-numeric to the default.
[[ "${_LOAD_IOWAIT_MIN}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || _LOAD_IOWAIT_MIN=10
: "${_RESUME_FRACTION:=0.8}"   # resume web only after load falls below MAX * this (hysteresis vs flap)
# Clamp to the open interval (0,1). A 0 (or a typo that sanitizes to a bare '.') would make the
# resume threshold 0 — load is always >= 0, so the latch would never clear and web would stay
# stuck paused; a value >= 1 would disable the hysteresis. Reset anything outside (0,1) to default.
awk "BEGIN{exit !(${_RESUME_FRACTION}>0 && ${_RESUME_FRACTION}<1)}" 2>/dev/null || _RESUME_FRACTION=0.8
# NB: no TASK tier here. Backend-task load-shedding at _CPU_TASK_RATIO is enforced
# by the queue scripts themselves (runner.sh/owl.sh/usage.sh/manage_solr_config.sh/
# purge_binlogs.sh), not by _load_control.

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

renice "${_B_NICE}" -p $$ &> /dev/null

# Get CPU count
_CPU_COUNT=$(nproc)
[ -z "${_CPU_COUNT}" ] && _CPU_COUNT=1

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
    # Exit if more than 2 instances of this script are running.
    # The 2-instance slack is deliberate here: the count matches root's cron
    # sh -c wrapper as well as this shell, so a cap of 1 could refuse every
    # launch on exactly the lock.inc-less boxes this fallback exists for.
    # True single-instance comes from the shared flock above.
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
  : "${_INCIDENT_REPORT:=CRIT}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT^^}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT//[^A-Z]/}"
  ###
  ### Map legacy + validate
  ###
  case "${_INCIDENT_REPORT}" in
    NO)   _INCIDENT_REPORT="OFF"  ;;
    YES)  _INCIDENT_REPORT="CRIT" ;;
    MINI) _INCIDENT_REPORT="CRIT" ;;
    OFF|ALL|CRIT) : ;;
    *)    _INCIDENT_REPORT="CRIT" ;;
  esac
}
_normalize_incident_report

###
### Function to send incident email report
###
_incident_email_report() {
  _check_uptime_grace_period >/dev/null || return 1
  local _subject="${1:-(no subject)}"
  local _lvl="${2:-INFO}"
  _lvl="${_lvl^^}"
  [ -n "${_MY_EMAIL}" ] || return 1
  # Decide if we should send
  case "${_INCIDENT_REPORT}" in
    OFF)  return 1 ;;                            # always veto
    CRIT) [ "${_lvl}" = "ALERT" ] || return 1 ;; # veto unless ALERT
    ALL) : ;;                                    # allow
  esac
  # One alert per cooldown, not one per pass. This was the one mail-sending
  # script the shared throttle never reached, and it is the one that mails on
  # every pause: a pause/resume flap used to page once or twice per cycle,
  # unbounded. A terminate-and-pause pair is one incident, so both classes
  # share the key and the second mail is held with the first carrying it.
  # Nothing is lost: every incident still lands in the log below, the mail
  # body is the tail of that log, and an older lock.inc sends as before.
  local _sfx=""
  if command -v _incident_email_ratelimit >/dev/null 2>&1; then
    if ! _incident_email_ratelimit "second"; then
      echo "$(date) INFO: alert for '${_subject}' held back, one was already sent this cooldown" >> ${_pthOml}
      return 1
    fi
    if [ "${_INCIDENT_SUPPRESSED:-0}" -gt 0 ]; then
      _sfx=" (+${_INCIDENT_SUPPRESSED} more since the last alert)"
    fi
  fi
  _hName="$(cat /etc/hostname 2>/dev/null | tr -d '\n' || hostname -f 2>/dev/null)"
  echo "Sending Incident Report Email on $(date)" >> ${_pthOml}
  s-nail -s "Incident Report on ${_hName}: ${_subject}${_sfx}" "${_MY_EMAIL}" < <(tail -n 200 "${_pthOml}")
}

# Function to pause web services
_hold_services() {
  local _current_load="$1"
  local _threshold="$2"
  local _load_period="$3"
  # On a finalized proxy (xtrim's /root/.proxy.cnf) the load is the box's own
  # work, never the relayed traffic or the one PHP-FPM its control panels
  # keep. Stopping nginx takes every name still pointing at the box down,
  # stopping PHP-FPM takes the panels down, which outside monitoring reports
  # as downtime, and neither relieves the load. Nothing is paused there: the
  # latch set before this call still stands the heavy jobs and the heals
  # down, and no alert is sent for an action not taken (it would spend the
  # cooldown a real alert needs).
  if [ -e "/root/.proxy.cnf" ]; then
    echo "$(date) System Load ${_current_load}% (${_load_period}) - Nothing paused: finalized proxy" >> ${_pthOml}
    echo "Action Taken: nothing paused on a finalized proxy."
    return 0
  fi
  touch /run/boa_second_auto_healing.pid
  sleep 3
  # The pause ends when the nginx watchdog starts nginx again. With a
  # configuration nginx -t rejects that start fails and every site would stay
  # down after the pause, so the running nginx keeps serving and only PHP-FPM
  # is paused. Tested the way a start loads it: configtest syncs the store's
  # copies first.
  local _ngx_keep="" _ngx_subj="" _ngx_out
  if [ -n "$(pgrep -x nginx)" ] && ! _ngx_out=$(service nginx configtest 2>&1); then
    _ngx_out=$(printf '%s\n' "${_ngx_out}" | grep -m1 -E '\[(emerg|alert|crit)\]' | cut -c1-300)
    _ngx_keep="nginx -t fails (${_ngx_out:-no reason given})"
    _ngx_subj="Nginx kept as nginx -t fails"
  fi
  [ -z "${_ngx_keep}" ] && service nginx stop
  _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  for e in ${_PHP_V}; do
    if [ -e "/etc/init.d/php${e}-fpm" ] && [ -e "/opt/php${e}/bin/php" ]; then
      service php${e}-fpm force-quit
    fi
  done
  killall php-fpm
  [ -z "${_ngx_keep}" ] && killall nginx
  local _log_message
  _log_message="$(date) System Load ${_current_load}% (${_load_period}) - Web Server Paused"
  [ -n "${_ngx_keep}" ] && _log_message="$(date) System Load ${_current_load}% (${_load_period}) - PHP-FPM Paused, Nginx kept: ${_ngx_keep}"
  echo "${_log_message}" >> ${_pthOml}
  local _subject="Web Services Paused - ${_load_period} Load ${_current_load}% exceeded Max Load Threshold ${_threshold}%"
  [ -n "${_ngx_keep}" ] && _subject="PHP-FPM Paused, ${_ngx_subj} - ${_load_period} Load ${_current_load}% exceeded Max Load Threshold ${_threshold}%"
  _incident_email_report "${_subject}" "ALERT"
  echo >> ${_pthOml}
  if [ -n "${_ngx_keep}" ]; then
    echo "Action Taken: PHP-FPM paused due to high load, Nginx kept: ${_ngx_keep}."
  else
    echo "Action Taken: Web services paused due to high load."
  fi
  sleep 5
  [ -e "/run/boa_second_auto_healing.pid" ] && rm -f /run/boa_second_auto_healing.pid
}

# Function to terminate long-running processes
_terminate_processes() {
  local _current_load="$1"
  local _threshold="$2"
  local _load_period="$3"
  # Never during a BOA pass: its own php builders and mirror fetches are the
  # busiest processes on the box, and killing them is what loadguard's
  # _install_pass_active exists to prevent (minute.sh's flood guards hold on
  # the same markers).
  for _m in boa_run.pid boa_wait.pid octopus_install_run.pid; do
    [ -e "/run/${_m}" ] && return 0
  done
  # TERM first so shutdown handlers run -- a drush job SIGKILLed mid-write
  # leaves half-applied state on disk that no rollback repairs. The -9
  # follows only for what ignored the polite request. (killall matches the
  # process name: a drush job IS php here, never drush.php.)
  killall php wget curl &> /dev/null
  sleep 2
  killall -9 php wget curl &> /dev/null
  local _log_message
  _log_message="$(date) System Load ${_current_load}% (${_load_period}) - PHP/Wget/cURL terminated"
  echo "${_log_message}" >> ${_pthOml}
  local _subject="Processes Terminated - ${_load_period} Load ${_current_load}% exceeded Critical Load Threshold ${_threshold}%"
  _incident_email_report "${_subject}" "ALERT"
  echo >> ${_pthOml}
  echo "Action Taken: Long-running processes terminated due to critical load."
}

# /data/conf is root's, but an Octopus upgrade of an earlier release handed it
# to the account it upgraded, so a name there can still be a link that account
# left: the switch below renames only inside the real directory.
#
# Run "$@" inside the real directory $1, never one reached through a link an
# account planted on the way (helper.sh.inc).
_acct_in_real_dir() {
  local _d="${1}" _a="" _want
  shift
  case "${_d}" in
    /home/?*) _a=/home ;;
    /data/disk/?*) _a=/data/disk ;;
  esac
  if [ -n "${_a}" ]; then
    _want="$(cd -P -- "${_a}" 2> /dev/null && /bin/pwd -P)${_d#"${_a}"}"
  else
    _want="$(cd -P -- "${_d%/*}" 2> /dev/null && /bin/pwd -P)/${_d##*/}"
  fi
  ( cd -P -- "${_d}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_want}" ] && "$@" )
}
# ./$1 renamed to ./$2 in the current (pinned) directory, only while ./$1 is a
# regular file: mv -T renames over a link left at ./$2, never into what it
# names, and a link at ./$1 is never made the live name.
_conf_rename_here() {
  [ -f "./${1}" ] && [ ! -L "./${1}" ] || return 1
  mv -f -T -- "./${1}" "./${2}"
}

_spawn_detached() {
  _cmd="exec $1"
  if (( _SPAWN_STEP > 0 )); then
    _cmd="sleep $(( _SPAWN_STEP / 10 )).$(( _SPAWN_STEP % 10 )); ${_cmd}"
  fi
  # The child gets no copy of this run's lock: a daemon a watchdog restarts
  # would keep it, and after a kill -9 of this run the lock would stay held
  # until that daemon restarts, so no later run could start.
  [[ "${_LOCK_FD:-}" =~ ^[0-9]+$ ]] && _cmd="exec ${_LOCK_FD}>&-; ${_cmd}"
  _SPAWN_STEP=$(( _SPAWN_STEP + 1 ))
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

# Save MySQL and process state as an incident starts, before this script stops
# anything: a stall that held the database leaves no record of its own, and
# the queries waiting on it are gone once PHP is killed. Detached, so no tier
# waits on it; sqlsnap.sh keeps one set per cooldown.
_incident_snapshot() {
  [ -e "${_monPath}/sqlsnap.sh" ] || return 0
  [ "${_INCIDENT_SNAPSHOT^^}" = "NO" ] && return 0
  _spawn_detached "bash ${_monPath}/sqlsnap.sh $1 ${_pthOml}"
}

# Function to enable nginx high load configuration
_nginx_high_load_on() {
  local _current_load="$1"
  local _threshold="$2"
  local _load_period="$3"
  # A directory at the live name would refuse the rename below; like a link
  # or a FIFO there, it is never the switch's own and goes first.
  if [ -L /data/conf/nginx_high_load.conf ] \
    || { [ -e /data/conf/nginx_high_load.conf ] \
      && [ ! -f /data/conf/nginx_high_load.conf ]; }; then
    _acct_in_real_dir /data/conf rm -rf -- ./nginx_high_load.conf
  fi
  if ! _acct_in_real_dir /data/conf \
    _conf_rename_here nginx_high_load_off.conf nginx_high_load.conf; then
    # Not a regular file (a link, a FIFO or a directory left at the off name)
    # is never the switch's own: it goes, so the next barracuda pass puts a
    # fresh one.
    if [ -L /data/conf/nginx_high_load_off.conf ] \
      || { [ -e /data/conf/nginx_high_load_off.conf ] \
        && [ ! -f /data/conf/nginx_high_load_off.conf ]; }; then
      _acct_in_real_dir /data/conf rm -rf -- ./nginx_high_load_off.conf
    fi
    return 0
  fi
  service nginx reload &> /dev/null
  local _log_message
  _log_message="$(date) Enabled Spider Protection ${_load_period} Load: ${_current_load}%"
  echo "${_log_message}" >> ${_pthOml}
  _incident_snapshot "spider-load"
# local _subject="Enabled Spider Protection - ${_load_period} Load ${_current_load}% exceeded Spider Protection Threshold ${_threshold}%"
# _incident_email_report "${_subject}" "INFO"
# echo >> ${_pthOml}
  echo "Action Taken: Enabled protection from spiders (nginx high load configuration applied)."
}

# Function to disable nginx high load configuration
_nginx_high_load_off() {
  # A directory at the off name would refuse the rename below; like a link or
  # a FIFO there, it is never the switch's own and goes first.
  if [ -L /data/conf/nginx_high_load_off.conf ] \
    || { [ -e /data/conf/nginx_high_load_off.conf ] \
      && [ ! -f /data/conf/nginx_high_load_off.conf ]; }; then
    _acct_in_real_dir /data/conf rm -rf -- ./nginx_high_load_off.conf
  fi
  if ! _acct_in_real_dir /data/conf \
    _conf_rename_here nginx_high_load.conf nginx_high_load_off.conf; then
    # Not a regular file (a link, a FIFO or a directory left at the live name)
    # is never the switch's own: it goes, so protection is really off and the
    # check stops firing.
    _acct_in_real_dir /data/conf rm -rf -- ./nginx_high_load.conf || return 0
  fi
  service nginx reload &> /dev/null
  local _log_message
  _log_message="$(date) Disabled Spider Protection Load: ${_O_LOAD}%"
  echo "${_log_message}" >> ${_pthOml}
# local _subject="Disabled Spider Protection - Load decreased below Spider Protection Threshold ${_CPU_SPIDER_THRESHOLD}%"
# _incident_email_report "${_subject}" "INFO"
# echo >> ${_pthOml}
  echo "Action Taken: Disabled protection from spiders (nginx high load configuration removed)."
}

# Fire-and-forget launcher, cron-safe and interactive-safe. Each launch in a
# pass starts 0.1 s after the one before: started in the same instant, a pass's
# watchdogs and scanners put up to ~30 processes on the run queue at once,
# which delays any web request arriving then and inflates the kernel's load
# average whenever its 5-second count lands in that instant.
_SPAWN_STEP=0
# Function to control processes
_proc_control() {
  echo "Running process control..."
  renice "${_B_NICE}" -p $$ &> /dev/null
  # Service watchdogs + guards split out of the legacy proc_num_ctrl.pl. Each is
  # a single-shot, self-guarded monitor in monitor/check/; absent ones (e.g. not
  # yet fetched, or deliberately removed) are simply skipped.
  # A finalized proxy runs no site and no task, the only starters of convert.
  # A service watchdog acts only where its service's init script is, as the
  # Perl monitor tested before anything else: started on a server without the
  # service, each read the settings and took its lock to do nothing, eight
  # processes on every heavy pass of most servers.
  local _svc
  for _w in sendmail_guard convert_guard hostname_sync \
            bind9 proxysql droplet newrelic_daemon newrelic_sysmond \
            collectd xinetd lsyncd; do
    [ "${_w}" = "convert_guard" ] && [ "${_FIN_PROXY}" = "YES" ] && continue
    case "${_w}" in
      sendmail_guard|convert_guard|hostname_sync) _svc="" ;;
      droplet) _svc="droplet-agent" ;;
      newrelic_daemon) _svc="newrelic-daemon" ;;
      newrelic_sysmond) _svc="newrelic-sysmond" ;;
      *) _svc="${_w}" ;;
    esac
    [ -z "${_svc}" ] || [ -f "/etc/init.d/${_svc}" ] || continue
    [ -e "${_monPath}/${_w}.sh" ] && _spawn_detached "bash ${_monPath}/${_w}.sh"
  done
  touch /var/log/boa/proc_num_ctrl.done.pid
  echo "Process control done."
}

# Function to get system load averages
# (Read by the shell itself, and both values from one awk with the same
# formula and format: this runs ten times a minute.)
_get_load() {
  read -r _one _five _rest < /proc/loadavg
  read -r _O_LOAD _F_LOAD < <(awk -v _l1="${_one}" -v _l5="${_five}" -v _cpus="${_CPU_COUNT}" \
    'BEGIN { printf "%.1f %.1f\n", (_l1 / _cpus) * 100, (_l5 / _cpus) * 100 }')
}

# Average count of runnable plus I/O-blocked tasks over ~9 s, read from
# /proc/stat every 100 ms without forking, as a per-CPU % in _D_LOAD. The
# kernel's load average counts the run queue only once every ~5 s (5*HZ+1
# ticks), and any job started on a fixed 5-second grid drifts into step with
# those counts for half an hour at a time: the 1-minute figure then reports
# the job's bursts while the CPUs idle. Sampling uniformly measures the same
# quantity without that bias. _D_LOAD stays empty when /proc/stat cannot be
# read; the wait still lasts about 9 s either way.
_get_dealiased_load() {
  local _fd _i _k _v _rest _run _blk _f _l _d _rsum=0 _bsum=0 _n=0 _dsum=0 _dn=0 _until
  _D_LOAD=""
  # A pipe nothing writes to: read -t on it is a sleep without a fork.
  if ! exec {_fd}<> <(:); then
    sleep 9
    return 1
  fi
  # 9 s at most, however long each sample takes on a busy box with many
  # threads: the pass still has to end inside its minute.
  _until=$(( SECONDS + 9 ))
  for (( _i = 0; _i < 90 && SECONDS < _until; _i++ )); do
    _run=""
    _blk=""
    while read -r _k _v _rest; do
      case "${_k}" in
        procs_running) _run="${_v}" ;;
        procs_blocked) _blk="${_v}"; break ;;
      esac
    done < /proc/stat
    if [[ "${_run}" =~ ^[0-9]+$ ]] && [[ "${_blk}" =~ ^[0-9]+$ ]]; then
      # procs_running includes this reader
      _rsum=$(( _rsum + _run - 1 ))
      _bsum=$(( _bsum + _blk ))
      _n=$(( _n + 1 ))
    fi
    # procs_blocked counts only tasks waiting on I/O; the load average counts
    # every uninterruptible task (lock and NFS waits too), so those threads are
    # also counted directly, three times over the window.
    if (( _i % 30 == 0 )); then
      _d=0
      for _f in /proc/[0-9]*/task/[0-9]*/stat; do
        read -r _l 2>/dev/null < "${_f}" || continue
        # The state follows the comm field, which ends within the first 80
        # characters; the longest-match strip costs far less on that part.
        _l="${_l:0:80}"
        _l="${_l##*) }"
        [[ "${_l:0:1}" == "D" ]] && _d=$(( _d + 1 ))
      done
      _dsum=$(( _dsum + _d ))
      _dn=$(( _dn + 1 ))
    fi
    read -rt 0.1 -u "${_fd}"
  done
  exec {_fd}>&-
  (( _n >= 45 )) || return 1
  _D_LOAD=$(awk -v _r="${_rsum}" -v _b="${_bsum}" -v _c="${_n}" -v _d="${_dsum}" -v _dc="${_dn}" -v _cpus="${_CPU_COUNT}" \
    'BEGIN { _u = _b / _c; if (_dc > 0 && _d / _dc > _u) _u = _d / _dc; printf "%.1f", (_r / _c + _u) / _cpus * 100 }')
}

# A crawler block the measured average declined: say so, and keep the latest
# such case on record (overwritten, so it never grows) for whoever asks why
# protection did not arm.
_spider_stand_down() {
  echo "$1 load $2% but measured ${_D_LOAD}% over 9s: spider protection not needed."
  echo "$(date) $1 load $2% measured ${_D_LOAD}% threshold ${_CPU_SPIDER_THRESHOLD}%" \
    > /var/log/boa/spider_standdown.last 2>/dev/null
}

# True while a scheduled/manual backup is running. A backup's high load is
# expected, largely I/O-wait (D-state from dump/duplicity disk churn) and
# self-limiting, so the load tiers must NOT pause web or kill tasks while one is
# active: pausing nginx/php-fpm does nothing for a disk-bound backup, it only
# cuts service for no benefit. Matched tightly (BOA backup orchestrator scripts
# by path + the dump engines by exact name) so a genuine non-backup overload is
# never mistaken for a backup.
_backup_in_progress() {
  [ -e "/run/boa_sql_cluster_backup.pid" ] && return 0
  pgrep -u root -U root -f '(^|(^| )[^ ]*bash )/(opt|usr)/local/bin/(backboa|duobackboa|multiback)( |$)' >/dev/null 2>&1 && return 0
  pgrep -u root -U root -f '(^|(^| )[^ ]*bash )/var/xdrago/(mysql_backup|mysql_cluster_backup)\.sh( |$)' >/dev/null 2>&1 && return 0
  # mydumper and myloader also run as an account's backend user: provision
  # takes a site's dump and load with them in its backup, clone and migrate
  _dump_tool_live mydumper && return 0
  # xtrabackup/myloader: an xmass seed or a restore is disk-bound work on
  # a box whose cron now stays armed -- its load must not trip the
  # drastic tiers any more than a duplicity run's. The packaged myloader
  # is a wrapper exec'ing myloader.bin, so match both comm names.
  pgrep -u root -U root -x xtrabackup >/dev/null 2>&1 && return 0
  pgrep -u root -U root -x xbstream >/dev/null 2>&1 && return 0      # the xmass seed's receiving end
  _dump_tool_live myloader && return 0
  _dump_tool_live myloader.bin && return 0
  # duplicity runs as its pipx venv python with the console script as the
  # argument, never as a process named duplicity: the anchored pair the other
  # gates use, not a comm test that can never match.
  [ "$(_dcy_live_count)" -gt 0 ]
}

# Measured system iowait% over a short sample. Used to CONFIRM a backup's high
# load is genuinely disk-bound before we decline to act. Fails CLOSED: any read
# error or degenerate delta yields 0%, which is below the threshold, so the
# drastic tiers still fire — we never skip a pause on a failed measurement.
_IOWAIT_PCT=0
_get_iowait_pct() {
  local _u1 _n1 _s1 _i1 _w1 _q1 _sq1 _st1 _u2 _n2 _s2 _i2 _w2 _q2 _sq2 _st2 _tot
  _IOWAIT_PCT=0
  head -n1 /proc/stat >/dev/null 2>&1 || return
  read -r _ _u1 _n1 _s1 _i1 _w1 _q1 _sq1 _st1 _rest 2>/dev/null < /proc/stat
  # A full second: a 0.2s slice could land inside a burst of compression
  # CPU and misread a disk-bound backup as CPU-bound.
  sleep 1
  read -r _ _u2 _n2 _s2 _i2 _w2 _q2 _sq2 _st2 _rest 2>/dev/null < /proc/stat
  _tot=$(( (_u2-_u1)+(_n2-_n1)+(_s2-_s1)+(_i2-_i1)+(_w2-_w1)+(_q2-_q1)+(_sq2-_sq1)+(_st2-_st1) ))
  [ "${_tot}" -le 0 ] && return
  _IOWAIT_PCT="$(awk -v w="$(( _w2 - _w1 ))" -v t="${_tot}" 'BEGIN{printf "%.1f",(w/t)*100}')"
}

# True only when load is I/O-wait-dominated (iowait% >= _LOAD_IOWAIT_MIN). Paired
# with _backup_in_progress so the drastic tiers are skipped ONLY when a backup is
# running AND the load really is disk-bound; a CPU-bound runaway coincident with
# the backup window has low iowait, so pause/kill still fire. Fails closed.
_load_is_iowait_bound() {
  _get_iowait_pct
  awk -v i="${_IOWAIT_PCT}" -v th="${_LOAD_IOWAIT_MIN}" 'BEGIN{exit (i>=th)?0:1}'
}

###
### Stand down the latch clear while the database is being deliberately
### restarted — the same two markers, and the same recency bound, every web
### watchdog already honours. A latch cleared mid-restart only queues the
### herd against a database that is not back yet.
###
export _SQL_MUTATION_MAX_MINS=${_SQL_MUTATION_MAX_MINS//[^0-9]/}
: "${_SQL_MUTATION_MAX_MINS:=15}"

_sql_mutation_in_flight() {
  local _m
  for _m in /run/mysql_restart_running.pid /run/boa_mysql_auto_healing.pid; do
    [ -e "${_m}" ] || continue
    if [ -z "$(find "${_m}" -mmin "+${_SQL_MUTATION_MAX_MINS}" 2>/dev/null)" ]; then
      return 0
    fi
  done
  return 1
}

# Passes of confirmed calm required before the pause latch clears (below).
# Clamped BOTH ways, like _RESUME_FRACTION above and for the same reason: this
# knob gates the removal of the latch that keeps web paused, so a pasted date
# or serial that sanitises to a huge number would demand millions of calm
# passes and leave web stuck paused with nothing ever logging why. The length
# guard runs first so an oversized value never reaches a numeric test at all.
export _RESUME_HOLD_PASSES=${_RESUME_HOLD_PASSES//[^0-9]/}
# Leading zeros come off before the length test reads length as magnitude,
# or a padded 010 would clamp to the ceiling instead of meaning ten.
while [ "${#_RESUME_HOLD_PASSES}" -gt 1 ] && [ "${_RESUME_HOLD_PASSES:0:1}" = "0" ]; do
  _RESUME_HOLD_PASSES="${_RESUME_HOLD_PASSES:1}"
done
: "${_RESUME_HOLD_PASSES:=3}"
[ "${#_RESUME_HOLD_PASSES}" -gt 2 ] && _RESUME_HOLD_PASSES=60
[ "${_RESUME_HOLD_PASSES}" -lt 1 ] && _RESUME_HOLD_PASSES=1
[ "${_RESUME_HOLD_PASSES}" -gt 60 ] && _RESUME_HOLD_PASSES=60
_pthStreak="/run/second_resume_streak"

# Resume hysteresis: the watchdogs in monitor/check/{nginx,php,mysql,...}.sh restart
# web only when BOTH /run/max_load.pid and /run/critical_load.pid are absent. Hold
# that latch until load falls below _CPU_RESUME_THRESHOLD (= MAX * _RESUME_FRACTION)
# on BOTH 1m and 5m; without this the latch cleared the instant load dipped under
# MAX, so a box hovering at the threshold flapped pause/resume. Fails toward RESUME:
# a missing/unusable threshold clears the latch, after the minimum hold below,
# rather than leaving web stuck paused.
#
# The threshold alone cannot see one flap: a pause that stopped the web tier
# collapses load toward zero, and a single below-resume reading is exactly what
# that collapse produces — it proves the web is off, not that the pressure is
# gone. Clearing on it resurrected web into the same pressure and re-paused a
# minute later. So the latch clears only after _RESUME_HOLD_PASSES consecutive
# below-resume readings; the streak lives in /run so it spans this script's
# one-minute lifetimes, goes stale after a quiet gap so calm measured during
# one episode can never pre-approve the resume of another, and resets whenever
# the calm is interrupted or a database restart owns the quiet.
_clear_pause_latch() {
  local _streak=0
  if [ ! -e "/run/critical_load.pid" ] && [ ! -e "/run/max_load.pid" ]; then
    [ -e "${_pthStreak}" ] && rm -f "${_pthStreak}"
    return 0
  fi
  if [ -n "${_CPU_RESUME_THRESHOLD}" ] \
     && awk "BEGIN {exit !(${_O_LOAD} >= ${_CPU_RESUME_THRESHOLD} || ${_F_LOAD} >= ${_CPU_RESUME_THRESHOLD})}" 2>/dev/null; then
    rm -f "${_pthStreak}" 2>/dev/null
    return 0
  fi
  if _sql_mutation_in_flight; then
    if [ -z "${_SQL_HOLD_LOGGED}" ]; then
      echo "$(date) INFO: MySQL restart in progress; holding the web pause latch" >> ${_pthOml}
      _SQL_HOLD_LOGGED=1
    fi
    rm -f "${_pthStreak}" 2>/dev/null
    return 0
  fi
  if [ -s "${_pthStreak}" ] && [ -z "$(find "${_pthStreak}" -mmin +5 2>/dev/null)" ]; then
    _streak=$(tr -dc '0-9' 2>/dev/null < "${_pthStreak}")
    [ -n "${_streak}" ] || _streak=0
  fi
  _streak=$(( _streak + 1 ))
  if [ "${_streak}" -lt "${_RESUME_HOLD_PASSES}" ]; then
    echo "${_streak}" > "${_pthStreak}"
    return 0
  fi
  rm -f "${_pthStreak}" 2>/dev/null
  [ -e "/run/critical_load.pid" ] && rm -f /run/critical_load.pid
  [ -e "/run/max_load.pid" ] && rm -f /run/max_load.pid
  echo "$(date) INFO: load below the resume threshold for ${_streak} consecutive passes; web pause latch cleared" >> ${_pthOml}
  return 0
}

# The hold marker gates the drastic tiers so overlapping passes cannot stack
# teardowns. It is written for the ~10 s of _hold_services, so a marker much
# older than that is an orphan from a run that died mid-hold (the minute.sh
# flood guard's pkill -9 is one way). clear.sh already reaps boa*_auto_healing
# orphans past five minutes on its own five-minute cadence, so the pre-change
# exposure was up to ~10 minutes of silently disabled MAX/CRIT pauses, not
# forever; this bound narrows that window to the gate's own scale and keeps
# the gate honest even if clear.sh is not running.
_second_heal_hold_active() {
  [ -e "/run/boa_second_auto_healing.pid" ] || return 1
  if [ -n "$(find /run/boa_second_auto_healing.pid -mmin +2 2>/dev/null)" ]; then
    rm -f /run/boa_second_auto_healing.pid
    return 1
  fi
  return 0
}

# Function to control system load actions
_load_control() {
  _get_load

  # Initialize the flags
  _limits_exceeded=false
  _skip_proc_control=false

  # Thresholds in percentages (calculate using bc). They follow from the
  # ratios alone, so they are worked out on a run's first pass and again only
  # when a ratio differs from the one they were worked out from (seven
  # programs on each of the ten passes a minute, for the same four values).
  _thr_in="${_CPU_SPIDER_RATIO}|${_CPU_MAX_RATIO}|${_CPU_CRIT_RATIO}|${_RESUME_FRACTION}"
  if [ "${_THR_FROM-unset}" != "${_thr_in}" ]; then
    _CPU_SPIDER_THRESHOLD=$(echo "${_CPU_SPIDER_RATIO} * 100" | bc -l)
    _CPU_MAX_THRESHOLD=$(echo "${_CPU_MAX_RATIO} * 100" | bc -l)
    _CPU_CRIT_THRESHOLD=$(echo "${_CPU_CRIT_RATIO} * 100" | bc -l)
    # A ratio that sanitised to garbage (a bare dot, two dots) makes bc emit
    # nothing, and an empty threshold turns every tier comparison below false
    # -- the whole controller silently off. Fall back to the documented
    # defaults instead.
    awk "BEGIN{exit !(${_CPU_SPIDER_THRESHOLD}>0)}" 2>/dev/null || _CPU_SPIDER_THRESHOLD=$(echo "2.1 * 100" | bc -l)
    awk "BEGIN{exit !(${_CPU_MAX_THRESHOLD}>0)}" 2>/dev/null || _CPU_MAX_THRESHOLD=$(echo "6.1 * 100" | bc -l)
    awk "BEGIN{exit !(${_CPU_CRIT_THRESHOLD}>0)}" 2>/dev/null || _CPU_CRIT_THRESHOLD=$(echo "8.1 * 100" | bc -l)
    _CPU_RESUME_THRESHOLD=$(echo "${_CPU_MAX_THRESHOLD} * ${_RESUME_FRACTION}" | bc -l)
    _THR_FROM="${_thr_in}"
  fi

  echo "Current Load Averages:"
  echo " - 1-minute Load (per CPU): ${_O_LOAD}%"
  echo " - 5-minute Load (per CPU): ${_F_LOAD}%"
  echo "Thresholds:"
  echo " - Critical Load Threshold: ${_CPU_CRIT_THRESHOLD}%"
  echo " - Max Load Threshold: ${_CPU_MAX_THRESHOLD}%"
  echo " - Spider Protection Threshold: ${_CPU_SPIDER_THRESHOLD}%"
  echo " - Web Resume Threshold:        ${_CPU_RESUME_THRESHOLD}%"

  # Check for critical load to terminate processes and hold services
  if awk "BEGIN {exit !(${_O_LOAD} > ${_CPU_CRIT_THRESHOLD} || ${_F_LOAD} > ${_CPU_CRIT_THRESHOLD})}"; then
    # Started ahead of the cooldown: by its end the state is saved, and a
    # spike that subsides still leaves its record.
    _incident_snapshot "critical-load"
    sleep 9
    _get_load   # re-read AFTER the cooldown — react only if the load is STILL high
    # (the old code re-checked the stale entry value, so a transient spike — e.g. a
    # backup I/O burst — that subsided within the 9s window still paused web)
    if awk "BEGIN {exit !(${_O_LOAD} > ${_CPU_CRIT_THRESHOLD} || ${_F_LOAD} > ${_CPU_CRIT_THRESHOLD})}"; then
      touch /run/critical_load.pid
      [ -e "/run/max_load.pid" ] && rm -f /run/max_load.pid
      [ -e "/run/normal_load.pid" ] && rm -f /run/normal_load.pid
      [ -e "/run/spider_load.pid" ] && rm -f /run/spider_load.pid
      echo "Load exceeds critical threshold. Terminating processes and pausing web services."
      _limits_exceeded=true
      _skip_proc_control=true
      if awk "BEGIN {exit !(${_O_LOAD} > ${_CPU_CRIT_THRESHOLD})}"; then
        _current_load="${_O_LOAD}"
        _load_period="1-minute"
      else
        _current_load="${_F_LOAD}"
        _load_period="5-minute"
      fi
      if ! _second_heal_hold_active; then
        if _backup_in_progress && _load_is_iowait_bound; then
          echo "$(date) Critical load ${_current_load}% (${_load_period}) during a running backup, I/O-wait-bound (iowait ${_IOWAIT_PCT}% >= ${_LOAD_IOWAIT_MIN}%) - NOT terminating/pausing (expected, self-limiting backup I/O)" >> ${_pthOml}
        else
          _terminate_processes "${_current_load}" "${_CPU_CRIT_THRESHOLD}" "${_load_period}"
          _hold_services "${_current_load}" "${_CPU_MAX_THRESHOLD}" "${_load_period}"
        fi
      fi
    fi
  # Check for max load to hold services
  elif awk "BEGIN {exit !(${_O_LOAD} > ${_CPU_MAX_THRESHOLD} || ${_F_LOAD} > ${_CPU_MAX_THRESHOLD})}"; then
    _incident_snapshot "max-load"
    sleep 9
    _get_load   # re-read AFTER the cooldown — react only if the load is STILL high
    if awk "BEGIN {exit !(${_O_LOAD} > ${_CPU_MAX_THRESHOLD} || ${_F_LOAD} > ${_CPU_MAX_THRESHOLD})}"; then
      touch /run/max_load.pid
      [ -e "/run/critical_load.pid" ] && rm -f /run/critical_load.pid
      [ -e "/run/normal_load.pid" ] && rm -f /run/normal_load.pid
      [ -e "/run/spider_load.pid" ] && rm -f /run/spider_load.pid
      echo "Load exceeds max threshold. Pausing web services."
      _limits_exceeded=true
      _skip_proc_control=true
      if awk "BEGIN {exit !(${_O_LOAD} > ${_CPU_MAX_THRESHOLD})}"; then
        _current_load="${_O_LOAD}"
        _load_period="1-minute"
      else
        _current_load="${_F_LOAD}"
        _load_period="5-minute"
      fi
      if ! _second_heal_hold_active; then
        # A finalized proxy pauses nothing either way (_hold_services), so the
        # backup probe would only choose the log line.
        if [ "${_FIN_PROXY}" != "YES" ] && _backup_in_progress && _load_is_iowait_bound; then
          echo "$(date) Max load ${_current_load}% (${_load_period}) during a running backup, I/O-wait-bound (iowait ${_IOWAIT_PCT}% >= ${_LOAD_IOWAIT_MIN}%) - NOT pausing web (expected, self-limiting backup I/O)" >> ${_pthOml}
        else
          _hold_services "${_current_load}" "${_CPU_MAX_THRESHOLD}" "${_load_period}"
        fi
      fi
    fi
  # Check for spider protection threshold. Not on a finalized proxy: the switch
  # refuses crawlers only in the sites' own vhosts, the relay's carry no such
  # include, and the load there is the box's own work.
  elif [ "${_FIN_PROXY}" != "YES" ] \
    && awk "BEGIN {exit !(${_O_LOAD} > ${_CPU_SPIDER_THRESHOLD} && ${_O_LOAD} <= ${_CPU_MAX_THRESHOLD})}"; then
    # The cooldown doubles as a measurement: the 1-minute figure alone can be a
    # sampling artefact (see _get_dealiased_load), so the measured 9-second
    # average must agree before crawlers are refused. No measurement, no veto.
    _get_dealiased_load
    _get_load   # re-read AFTER the cooldown — act only if the load is STILL high
    if [ -n "${_D_LOAD}" ] && ! awk "BEGIN {exit !(${_D_LOAD} > ${_CPU_SPIDER_THRESHOLD})}"; then
      _spider_stand_down "1-minute" "${_O_LOAD}"
    elif awk "BEGIN {exit !(${_O_LOAD} > ${_CPU_SPIDER_THRESHOLD} && ${_O_LOAD} <= ${_CPU_MAX_THRESHOLD})}"; then
      touch /run/spider_load.pid
      [ -e "/run/normal_load.pid" ] && rm -f /run/normal_load.pid
      echo "Load exceeds spider protection threshold but below max threshold."
      _limits_exceeded=true
      # Do not set _skip_proc_control to true here
      _current_load="${_O_LOAD}"
      _load_period="1-minute"
      if [ -e "/data/conf/nginx_high_load_off.conf" ]; then
        _nginx_high_load_on "${_current_load}" "${_CPU_SPIDER_THRESHOLD}" "${_load_period}"
      fi
    fi
  elif [ "${_FIN_PROXY}" != "YES" ] \
    && awk "BEGIN {exit !(${_F_LOAD} > ${_CPU_SPIDER_THRESHOLD} && ${_F_LOAD} <= ${_CPU_MAX_THRESHOLD})}"; then
    # The 5-minute figure is fed by the same counts and lags behind a reading
    # inflated that way, so it gets the same measured confirmation.
    _get_dealiased_load
    _get_load   # re-read AFTER the cooldown — act only if the load is STILL high
    if [ -n "${_D_LOAD}" ] && ! awk "BEGIN {exit !(${_D_LOAD} > ${_CPU_SPIDER_THRESHOLD})}"; then
      _spider_stand_down "5-minute" "${_F_LOAD}"
    elif awk "BEGIN {exit !(${_F_LOAD} > ${_CPU_SPIDER_THRESHOLD} && ${_F_LOAD} <= ${_CPU_MAX_THRESHOLD})}"; then
      touch /run/spider_load.pid
      [ -e "/run/normal_load.pid" ] && rm -f /run/normal_load.pid
      echo "Load exceeds spider protection threshold but below max threshold."
      _limits_exceeded=true
      # Do not set _skip_proc_control to true here
      _current_load="${_F_LOAD}"
      _load_period="5-minute"
      if [ -e "/data/conf/nginx_high_load_off.conf" ]; then
        _nginx_high_load_on "${_current_load}" "${_CPU_SPIDER_THRESHOLD}" "${_load_period}"
      fi
    fi
  else
    touch /run/normal_load.pid
    [ -e "/run/spider_load.pid" ] && rm -f /run/spider_load.pid
    # If load is below spider protection threshold, disable spider protection
    # if it's enabled; on a finalized proxy, whatever the load (one left on
    # from before the box became one).
    if { [ -e "/data/conf/nginx_high_load.conf" ] || [ -L "/data/conf/nginx_high_load.conf" ]; } && \
       { [ "${_FIN_PROXY}" = "YES" ] \
         || awk "BEGIN {exit !(${_O_LOAD} <= ${_CPU_SPIDER_THRESHOLD} && ${_F_LOAD} <= ${_CPU_SPIDER_THRESHOLD})}"; }; then
      echo "Load below spider protection threshold."
      _nginx_high_load_off
    else
      echo "Load within normal parameters."
    fi
  fi

  # Resume is evaluated on the freshest sample no matter which tier ran above.
  # It used to run only in the spider/normal branches, so a MAX/CRIT pass whose
  # post-sleep re-check just-missed the tier ran nothing at all, and a latch set
  # a minute earlier survived exactly the passes that should have been counting
  # toward resume. The clear itself stays guarded by the hysteresis, the
  # database stand-down and the minimum hold above.
  _clear_pause_latch

  # _proc_control is invoked by the main loop on the heavy fan-out cadence,
  # gated by _skip_proc_control (set true above when load limits were exceeded).
}

###
### Classify the box so the heavy fan-out can be throttled on the small/idle/CI
### hosts where it dominates idle load, while normal production hosts keep the
### historical every-pass cadence. Precedence matches runner.sh: a small box
### (.slow.cron.cnf, auto-created + immutable on <=4GB, or a RAM<=4096 fallback)
### is SLOW UNLESS .force.queue.runner.cnf opts it back to full cadence.
### .fast.cron.cnf is deliberately NOT honored here — runner.sh ignores it while
### .slow.cron.cnf is set, so letting it force NORMAL would un-throttle exactly
### the tiny boxes this targets (e.g. a 4GB box carrying both markers).
###
_monitor_box_class() {
  local _ram_mb
  _ram_mb="$(free -m 2>/dev/null | awk '/^Mem:/{print $2}')"
  _ram_mb="${_ram_mb//[^0-9]/}"
  if [ -e "/etc/boa/.look.like.jenkins.cnf" ] \
    || grep -qiE "^[[:space:]]*(export[[:space:]]+)?_FORCE_CI_BOX=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null; then
    _BOX_CLASS=CI
  elif { [ -e "/root/.slow.cron.cnf" ] \
       || { [ -n "${_ram_mb}" ] && [ "${_ram_mb}" -le 4096 ]; }; } \
    && [ ! -e "/root/.force.queue.runner.cnf" ]; then
    _BOX_CLASS=SLOW
  else
    _BOX_CLASS=NORMAL
  fi
}

# Decide the heavy fan-out cadence. The 10-pass loop is kept so load sampling and
# auto-pause stay responsive (cheap), but the expensive part — the watchdog
# fan-out (_proc_control) and the hack/escape scanners — runs only every Nth
# pass: every pass on NORMAL (unchanged), every 4th on SLOW, once/minute on CI.
# Overridable from .barracuda.cnf via _MONITOR_HEAVY_EVERY.
_monitor_box_class
case "${_BOX_CLASS}" in
  CI)   _HEAVY_EVERY=10 ;;
  SLOW) _HEAVY_EVERY=4  ;;
  *)    _HEAVY_EVERY=1  ;;
esac
[[ "${_MONITOR_HEAVY_EVERY}" =~ ^[0-9]+$ ]] && _HEAVY_EVERY="${_MONITOR_HEAVY_EVERY}"
# A finalized proxy relays the old names and keeps the accounts' panels,
# nothing else. It is told as autoupboa tells it: /root/.proxy.cnf naming
# the PHP xtrim finalize kept, and no standby marker or standby preparation.
# The marker alone is not enough: a promoted ha-switch box can keep it while
# it serves sites, and a move onto a finalized proxy sets the PHP lines
# aside until the move is undone. Its heavy pass is the first one of each
# wall-clock minute, whatever the pass rate: its passes speed up as its load
# falls, and a pass count would then multiply the fan-out on the box least
# able to carry it. A set _MONITOR_HEAVY_EVERY still wins.
_FIN_PROXY=NO
if [ -f "/root/.proxy.cnf" ] && [ ! -e "/root/.standby.cnf" ] \
  && [ ! -e "/root/.standby.prep.cnf" ] \
  && grep -q '^_XTRIM_FPM_KEEP=' /root/.proxy.cnf 2> /dev/null; then
  _FIN_PROXY=YES
fi
_HEAVY_BY_MINUTE=NO
[ "${_FIN_PROXY}" = "YES" ] && [[ ! "${_MONITOR_HEAVY_EVERY}" =~ ^[0-9]+$ ]] \
  && _HEAVY_BY_MINUTE=YES
_HEAVY_MINUTE=""
# Leading zeros off before the arithmetic below reads them as octal: 08 is
# a hard (( )) error that would silently disable the heavy fan-out forever.
while [ "${#_HEAVY_EVERY}" -gt 1 ] && [ "${_HEAVY_EVERY:0:1}" = "0" ]; do
  _HEAVY_EVERY="${_HEAVY_EVERY:1}"
done
(( _HEAVY_EVERY < 1 )) && _HEAVY_EVERY=1

# The second within the current wall-clock minute, without a fork. The run's
# own elapsed time would misjudge what is left of the minute for a run that
# started late or whose pass ran past the minute.
_minute_second() {
  local _now
  printf -v _now '%(%s)T' -1
  _MINUTE_SEC=$(( _now % 60 ))
}

# Main execution. Passes start 5.5 s apart, not 5: the kernel counts the run
# queue for its load average every ~5 s (5*HZ+1 ticks), and passes on a
# 5-second grid drift into step with those counts for half an hour of every
# ~104 minutes, so the load average reported the passes' own bursts instead of
# the box's load. A run still going at the next cron minute holds the lock, and
# that minute's run exits without a single pass. So whether to sleep for
# another pass is decided before sleeping, only while a pass starting after the
# sleep would still end inside the minute if it spends its 9-second cooldown
# measuring (the 48 s test is the backstop). A pass that ran into the next
# minute anyway (a MAX or CRIT pass takes 17 s or more) leaves that minute to
# this run, which goes on passing through it by the same rule. Only such a run
# reaches a tenth pass with time left in its minute: it then starts over in
# place, reading the configuration afresh, since stopping there would leave the
# rest of the minute without a pass.
for (( _iteration = 1; _iteration <= 10; _iteration++ )); do
  _minute_second
  (( _iteration > 1 && _MINUTE_SEC >= 48 )) && break
  echo "----------------------------"
  echo "Iteration ${_iteration}:"
  _SPAWN_STEP=0
  _load_control
  _heavy=NO
  if [ "${_HEAVY_BY_MINUTE}" = "YES" ]; then
    printf -v _minute_now '%(%Y%m%d%H%M)T' -1
    if [ "${_minute_now}" != "${_HEAVY_MINUTE}" ]; then
      _heavy=YES
      _HEAVY_MINUTE="${_minute_now}"
    fi
  elif (( (_iteration - 1) % _HEAVY_EVERY == 0 )); then
    _heavy=YES
  fi
  if [ "${_heavy}" = "YES" ]; then
    if [ "${_skip_proc_control}" = false ]; then
      _proc_control
    else
      echo "Limits exceeded; skipping process control."
    fi
    _spawn_detached "${_monPath}/hackcheck.sh"
    _spawn_detached "${_monPath}/hackftp.sh"
    _spawn_detached "${_monPath}/escapecheck.sh"
  fi
  _minute_second
  (( _MINUTE_SEC < 42 )) || break
  sleep 5.5
  if (( _iteration == 10 )); then
    declare -F _single_instance_unlock > /dev/null \
      && _single_instance_unlock "${_LOCK_FD}" "${_LOCK_PATH}"
    # The new run starts from cron's environment, not from this run's exports,
    # so a setting since removed from .barracuda.cnf is gone there as well.
    for _v in $(compgen -e); do
      [[ "${_v}" == _[A-Z]* ]] && unset "${_v}"
    done
    exec bash /var/xdrago/second.sh
  fi
done
# A short wait while the last pass's launches start, so they are still this
# run's children when loadreport first sees them.
_minute_second
(( _MINUTE_SEC < 55 )) && sleep 2

echo "Done!"
exit 0
