#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

_monPath="/var/xdrago/monitor/check"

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

# A replication standby holds its web tier down; the access log is then
# permanently empty, so the reload below would fire every single pass (it is a
# no-op on a stopped nginx, but it drags a full nginx -t with it each time).
if [ -e "/root/.standby.cnf" ] && [ ! -e "/root/.standby.serve.cnf" ] \
  && [ ! -e "/var/log/boa/.standby_promoted.pid" ]; then
  exit 0
fi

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
### Fire-and-forget launcher, cron-safe and interactive-safe
###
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

# Whether nginx writes to the access log scan_nginx.sh reads. Not when the log
# is missing, or when its master holds no descriptor of the current file: a
# rotation nginx did not follow leaves it writing to the renamed copy. An
# empty log alone is a quiet server: the reload it caused ran every minute on
# a server with no traffic, each a config test and, with the account nginx
# store on, a full store sync. With no master to read, the old test stands.
_ngx_log_held() {
  local _log="/var/log/nginx/access.log" _pid
  [ -e "${_log}" ] || return 1
  _pid=$(cat /run/nginx.pid 2> /dev/null)
  if [[ "${_pid}" =~ ^[0-9]+$ ]] && [ -d "/proc/${_pid}/fd" ]; then
    [ -n "$(find -L "/proc/${_pid}/fd" -mindepth 1 -maxdepth 1 \
      -samefile "${_log}" -print -quit 2> /dev/null)" ]
    return $?
  fi
  [ -s "${_log}" ]
}

if [ ! -e "/run/max_load.pid" ] && [ ! -e "/run/critical_load.pid" ]; then

  # Reload nginx if it lost its access log
  _ngx_log_held || service nginx reload

  # Main execution. The gap between passes averages 5 s, the window the
  # scorer's thresholds are calibrated for, but varies between 4.5 and 5.5 s:
  # on a fixed 5-second grid the passes drift into step with the kernel's load
  # average count (every 5*HZ+1 ticks) for half an hour at a time, and the load
  # average then reports the scorer's bursts instead of the box's load.
  if [ -f "${_monPath}/scan_nginx.sh" ]; then
    for _iteration in {1..10}; do
      nohup ${_monPath}/scan_nginx.sh > /dev/null 2>&1 &
      _gap=$(( 45 + RANDOM % 11 ))
      sleep "$(( _gap / 10 )).$(( _gap % 10 ))"
    done
  fi

else

  # Under a load-pause the watchdog stops nginx to shed load, but the flood that
  # tripped the pause is often still arriving, and suppressing the IDS here too
  # left its offenders unbanned -- so on resume the same flood re-saturated the
  # box.  Run ONE bounded scan_nginx pass so the worst aggressors are CSF-banned
  # before nginx restarts.  Single pass, no 10x fan-out and no sleep loop:
  # _block_ip bans via csf/iptables and appends to web.log without reloading
  # nginx, so it cannot lift the pause or add the normal path's load.  minute.sh
  # re-invokes this guard each minute, giving one more ban pass per paused minute.
  if [ -f "${_monPath}/scan_nginx.sh" ]; then
    nohup ${_monPath}/scan_nginx.sh > /dev/null 2>&1 &
  fi
fi

echo "Done!"
exit 0
