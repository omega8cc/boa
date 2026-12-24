#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

_pthOml="/var/log/boa/system.incident.log"
# BOA's log folder, as BOA.sh.txt names it: _csf_faststart_off writes there
_pthLog="/var/log/boa"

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

: "${_CRON_COOLDOWN_SECS:=30}"
: "${_POSTFIX_COOLDOWN_SECS:=30}"
: "${_LFD_COOLDOWN_SECS:=30}"
# A csf disabled by csf -x is re-enabled once its disable marker is older
# than this and no BOA pass is in flight (see _lfd_health_check_fix).
: "${_CSF_DISABLE_GRACE_SECS:=600}"

###
### Pacing for the OOM response. Sanitised where used; the flap knobs are only
### consumed when the shared lock.inc breaker primitives are present.
###
export _OOM_COOLDOWN_SECS=${_OOM_COOLDOWN_SECS//[^0-9]/}
: "${_OOM_COOLDOWN_SECS:=60}"      # Minimum gap between two OOM kills
: "${_OOM_FLAP_MAX:=3}"            # Kills tolerated inside the window
: "${_OOM_FLAP_WINDOW_SECS:=3600}" # Window those kills are counted in
: "${_OOM_FLAP_LATCH_MINS:=60}"    # Cool-off before an open circuit re-arms
# Never the victim of an automatic kill: the database (killing it IS the outage
# this machinery exists to prevent, and on a database box it is always the
# largest resident set), the ssh lifeline, and the provision/backup chain,
# where a kill means a broken task or a corrupt dump rather than freed memory.
# Matching too much here is the SAFE direction -- an over-broad exemption skips
# a candidate, never kills an extra one.
_OOM_EXEMPT='mysqld|sshd|provision|drush|mydumper|duplicity|aegir.sh|backboa|multiback'
# Killed before anything larger: a nightly report holds nothing a kill can
# corrupt and is built again the next night, while the largest resident set on
# a busy box is usually a service every site shares. One hosted box lost its
# cache server, and every site its cache, on eleven nights in two months while
# a GoAccess report over every rotated access log grew past 13 GB beside it.
# Matched on the exact process name, and only while it holds 5% of the RAM or
# more, so a small one never takes the kill a pass needs.
_OOM_EXPENDABLE='goaccess'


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
# The operator's own setting: a failed grace check exports
# _INCIDENT_REPORT=OFF for the rest of this run, and the disk alerts do not
# wait for the grace
_INCIDENT_REPORT_CNF="${_INCIDENT_REPORT}"

# Standard input with every valid UTF-8 letter, tab and line end as it is and
# each other byte written as \xNN: s-nail takes no mail with a byte that is
# not UTF-8, whatever the locale, and one such byte in the log would keep every
# mail of its last lines from going out. A process's name and arguments are its
# owner's own text.
_MAIL_SHOWN_PL='binmode(STDIN); binmode(STDOUT); while (defined(my $l = <STDIN>)) { $l =~ s/((?:[\t\n\x20-\x7e]++|\xc2[\xa0-\xbf]|[\xc3-\xdf][\x80-\xbf]|\xe0[\xa0-\xbf][\x80-\xbf]|[\xe1-\xec\xee\xef][\x80-\xbf]{2}|\xed[\x80-\x9f][\x80-\xbf]|\xf0[\x90-\xbf][\x80-\xbf]{2}|[\xf1-\xf3][\x80-\xbf]{3}|\xf4[\x80-\x8f][\x80-\xbf]{2})++)|(.)/defined($1) ? $1 : sprintf("\\x%02x", ord($2))/ges; print $l or exit 1 } close(STDOUT) or exit 1; exit 0'
_mail_shown() {
  if command -v perl > /dev/null 2>&1; then
    perl -e "${_MAIL_SHOWN_PL}"
  else
    cat
  fi
}

###
### Function to send incident email report
###
_incident_email_report() {
  # $4 nograce: the disk alerts, paced by their own six-hour stamps. A boot,
  # a BOA pass or a box without csf makes them no noisier, and a filesystem
  # fills while an upgrade writes
  local _mode="${_INCIDENT_REPORT}"
  if [[ "${4:-}" = "nograce" ]]; then
    _mode="${_INCIDENT_REPORT_CNF:-${_INCIDENT_REPORT}}"
  else
    _check_uptime_grace_period >/dev/null || return 1
  fi
  local _subject="${1:-(no subject)}"
  local _lvl="${2:-INFO}"
  _lvl="${_lvl^^}"
  [ -n "${_MY_EMAIL}" ] || return 1
  # Decide if we should send
  case "${_mode}" in
    OFF)  return 1 ;;                            # always veto
    CRIT) [ "${_lvl}" = "ALERT" ] || return 1 ;; # veto unless ALERT
    ALL) : ;;                                    # allow
  esac
  # One alert per cooldown, not one per pass. This watchdog reports sixteen
  # different conditions, so a single service failing repeatedly used to bury
  # the rest. Nothing is lost: every incident is still written to the log, and
  # the mail body is the tail of that log, so the next alert that goes out
  # carries the ones held back. $3 overrides the key for a class of alert that
  # should keep its own cooldown. An older lock.inc simply sends as before.
  local _sfx=""
  # Keep the severity ladder meaningful through the throttle. This watchdog
  # reports sixteen conditions and exactly one of them is ALERT: the whole-stack
  # OOM teardown. On a shared key a routine notice about vnstat or cron could
  # hold that page back, which inverts the ranking the ladder just applied. So
  # an ALERT keeps its own cooldown by construction, not by remembering to pass
  # a key at the call site. $3 still overrides for a finer split.
  local _key="${3:-}"
  if [ -z "${_key}" ]; then
    if [ "${_lvl}" = "ALERT" ]; then
      _key="system-alert"
    else
      _key="system"
    fi
  fi
  if command -v _incident_email_ratelimit >/dev/null 2>&1; then
    if ! _incident_email_ratelimit "${_key}"; then
      echo "$(date) INFO: alert for '${_subject}' held back, one was already sent this cooldown" >> ${_pthOml}
      return 1
    fi
    if [ "${_INCIDENT_SUPPRESSED:-0}" -gt 0 ]; then
      _sfx=" (+${_INCIDENT_SUPPRESSED} more since the last alert)"
    fi
  fi
  _hName="$(cat /etc/hostname 2>/dev/null | tr -d '\n' || hostname -f 2>/dev/null)"
  echo "Sending Incident Report Email on $(date)" >> ${_pthOml}
  s-nail -s "Incident Report on ${_hName}: ${_subject}${_sfx}" "${_MY_EMAIL}" < <(tail -n 200 "${_pthOml}" | _mail_shown)
}

_wkhtmltopdf_php_cli_oom_kill() {
  echo "$(date) OOM $1 wkhtmltopdf detected" >> ${_pthOml}
  pkill -9 -x wkhtmltopdf
  echo "$(date) OOM wkhtmltopdf killed" >> ${_pthOml}
  # No killall sleep here: a sleeping process holds almost no memory, and the
  # sleeps on a BOA box belong to the monitors themselves -- killing them just
  # makes every watchdog loop lurch forward at once.
  echo "$(date) OOM wkhtmltopdf incident response completed" >> ${_pthOml}
  _incident_email_report "OOM $1 wkhtmltopdf"
  echo >> ${_pthOml}
  exit 0
}

# The largest _OOM_EXPENDABLE process holding 5% of the RAM or more, as
# "pid rss args"; nothing when there is none or MemTotal cannot be read.
_oom_expendable_victim() {
  local _memKb
  _memKb=$(awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo 2>/dev/null)
  case "${_memKb}" in ''|*[!0-9]*) return 0 ;; esac
  ps -eo pid=,rss=,comm=,args= --sort=-rss 2>/dev/null \
    | awk -v re="^(${_OOM_EXPENDABLE})\$" -v floor="$(( _memKb / 20 ))" \
      '$3 ~ re && $2 + 0 >= floor + 0 { $3 = ""; print; exit }'
}

# The largest resident set that is safe to kill, as "pid rss args". A
# process is spared for its name (_OOM_EXEMPT) only when it runs as root,
# mysql, aegir or an account's backend user (home /data/disk/<name>): an
# account's web, FTP or shell login can name its own process "drush" or
# "mysqld", and sparing that killed the next largest, often a shared service.
# When the users cannot be read (no root among them) the name alone spares a
# process: over-sparing only leaves the box to the kernel.
_oom_largest_victim() {
  local _tu=""
  _tu=$(getent passwd 2> /dev/null \
    | awk -F: '$3 == 0 || $1 == "aegir" || $1 == "mysql" || $6 ~ /^\/data\/disk\/[^\/]+\/?$/ { printf " %s", $3 } END { printf " " }')
  case "${_tu}" in *" 0 "*) ;; *) _tu="" ;; esac
  ps -eo pid=,rss=,ruid=,euid=,args= --sort=-rss 2>/dev/null \
    | awk -v ex="${_OOM_EXEMPT}" -v tu="${_tu}" '{
        a = $0
        sub(/^ *[0-9]+ +[0-9]+ +[0-9]+ +[0-9]+ /, "", a)
        if (a ~ ex && (tu == "" || (index(tu, " " $3 " ") && index(tu, " " $4 " ")))) next
        print $1, $2, a
        exit
      }'
}

_oom_kill_top_offender() {
  # A memory emergency is healed by freeing memory, not by taking the site
  # down. The previous response here killed seven services within one second
  # of a single low sample -- nginx, every php-fpm pool, java, the cache
  # server (with its data files wiped) -- then restarted the database through
  # the whole-stack path, and never restarted the web tier it had killed. On
  # the box where that was measured, the kernel recorded zero OOM kills during
  # the entire event: the kernel was coping, and only this response was not.
  #
  # Now: confirm the pressure is sustained (the caller), then kill one process,
  # a large expendable one when it runs, else the single largest resident
  # process that is safe to kill, once per cooldown, with a
  # circuit breaker capping the run of them. If nothing is safe to kill, say
  # so loudly and leave the rest to the kernel OOM killer, which picks its
  # victims with far better information than a shell script can.
  local _now _ts _gap _victim _vpid _vrss _vcmd
  touch /run/boa_system_auto_healing.pid
  echo "$(date) OOM $1 detected" >> ${_pthOml}
  # Record kernel corroboration when present. Not required: the point of
  # acting at all is to act before the kernel has to.
  if [ -e "/var/log/kern.log" ]; then
    tail -n 200 /var/log/kern.log 2>/dev/null | grep -i "out of memory\|oom-kill" \
      | tail -n 3 >> ${_pthOml}
  fi
  _now=$(date +%s)
  if command -v _flap_breaker_is_open >/dev/null 2>&1; then
    _OOM_FLAP_MAX=$(_flap_num "${_OOM_FLAP_MAX}" 3)
    [ "${_OOM_FLAP_MAX}" -lt 1 ] && _OOM_FLAP_MAX=1
    _OOM_FLAP_WINDOW_SECS=$(_flap_num "${_OOM_FLAP_WINDOW_SECS}" 3600)
    _OOM_FLAP_LATCH_MINS=$(_flap_num "${_OOM_FLAP_LATCH_MINS}" 60)
    # The window must still hold _OOM_FLAP_MAX kills at the pace this path
    # enforces on itself, or the oldest entry ages out before the breaker can
    # count it and the circuit never opens -- silently, while the box keeps
    # SIGKILLing something every cooldown. Reachable both ways: narrowing the
    # window (120s reads as "three kills in two minutes is flapping") and
    # raising only the cooldown (1800s reads as "at most one kill per half
    # hour") each remove the cap with the other knobs left at their defaults.
    # The +30 covers the confirmation samples plus the rest of a pass.
    _OOM_FLAP_FLOOR=$(( _OOM_FLAP_MAX * (_OOM_COOLDOWN_SECS + 30) ))
    if [ "${_OOM_FLAP_WINDOW_SECS}" -lt "${_OOM_FLAP_FLOOR}" ]; then
      _OOM_FLAP_WINDOW_SECS="${_OOM_FLAP_FLOOR}"
    fi
    if _flap_breaker_is_open "/run/boa_oom_latched.pid" "${_OOM_FLAP_LATCH_MINS}" \
      "/var/log/boa/oom.kill.ledger" "${_pthOml}"; then
      echo "$(date) OOM $1: CIRCUIT OPEN, response refused -- see /run/boa_oom_latched.pid" >> ${_pthOml}
      echo >> ${_pthOml}
      rm -f /run/boa_system_auto_healing.pid
      exit 0
    fi
  fi
  if [ -s "/run/oom-monitor.cooldown" ]; then
    _ts=$(tr -dc '0-9' 2>/dev/null < /run/oom-monitor.cooldown)
    if [ -n "${_ts}" ]; then
      _gap=$(( _now - _ts ))
      # A negative gap means the clock stepped backwards: treat the stamp as
      # unusable and act, rather than going quiet until the clock catches up.
      if [ "${_gap}" -ge 0 ] && [ "${_gap}" -lt "${_OOM_COOLDOWN_SECS}" ]; then
        echo "$(date) INFO: OOM response in cooldown (${_gap}s < ${_OOM_COOLDOWN_SECS}s); skipping" >> ${_pthOml}
        rm -f /run/boa_system_auto_healing.pid
        exit 0
      fi
    fi
  fi
  if command -v _flap_prune_ledger >/dev/null 2>&1; then
    _flap_prune_ledger "/var/log/boa/oom.kill.ledger" "${_now}" "${_OOM_FLAP_WINDOW_SECS}"
    if [ "${_FLAP_COUNT}" -ge "${_OOM_FLAP_MAX}" ]; then
      # The latch carries the whole state of the breaker; the history that
      # opened it goes with it, so any re-arm starts counting at zero.
      echo "$(date) CIRCUIT OPEN: ${_FLAP_COUNT} OOM kills in the last ${_OOM_FLAP_WINDOW_SECS} seconds, so the automatic OOM response is now disabled. Fix the memory consumer, then delete this file to re-arm it; it also re-arms on its own ${_OOM_FLAP_LATCH_MINS} minutes after this stamp." > /run/boa_oom_latched.pid
      rm -f /var/log/boa/oom.kill.ledger
      echo "$(date) OOM $1: CIRCUIT OPEN after ${_FLAP_COUNT} kills within ${_OOM_FLAP_WINDOW_SECS}s -- refusing further automatic kills" >> ${_pthOml}
      _incident_email_report "OOM circuit open: automatic response disabled after ${_FLAP_COUNT} kills" "ALERT" "system-oom-circuit"
      echo >> ${_pthOml}
      rm -f /run/boa_system_auto_healing.pid
      exit 0
    fi
    # Record the attempt BEFORE acting, so a kill that takes this script (or
    # the box) with it still leaves evidence for the breaker.
    echo "${_now}" >> /var/log/boa/oom.kill.ledger
  fi
  # A large expendable process first, else the single largest resident set
  # that is safe to kill. The match runs on a ps snapshot, so an over-match
  # only ever EXCLUDES a candidate; kernel threads carry no RSS and sort last
  # on their own.
  _victim=$(_oom_expendable_victim)
  if [ -z "${_victim}" ]; then
    _victim=$(_oom_largest_victim)
  fi
  _vpid=$(echo "${_victim}" | awk '{print $1}')
  _vpid=${_vpid//[^0-9]/}
  _vrss=$(echo "${_victim}" | awk '{print $2}')
  _vcmd=$(echo "${_victim}" | awk '{$1=""; $2=""; print}' | cut -c1-160)
  if [ -z "${_vpid}" ] || [ "${_vpid}" -le 1 ]; then
    echo "$(date) OOM $1: no eligible offender (everything large is exempt) -- leaving it to the kernel" >> ${_pthOml}
    _incident_email_report "OOM $1: no safe process to kill" "ALERT"
    echo >> ${_pthOml}
    rm -f /run/boa_system_auto_healing.pid
    exit 0
  fi
  kill -9 "${_vpid}" 2>/dev/null
  echo "$(date) OOM $1: killed pid ${_vpid} rss ${_vrss}kB cmd${_vcmd}" >> ${_pthOml}
  date +%s > /run/oom-monitor.cooldown
  echo "$(date) OOM incident response completed" >> ${_pthOml}
  _incident_email_report "OOM $1: top offender killed" "ALERT"
  echo >> ${_pthOml}
  rm -f /run/boa_system_auto_healing.pid
  exit 0
}

# Function to calculate RAM usage percentage as an integer
_calculate_ram_usage_percent() {
  _total_ram_kb=$1
  _available_ram_kb=$2
  used_ram_kb=$((_total_ram_kb - _available_ram_kb))

  # Using integer division to get a whole number percentage
  echo $(( (used_ram_kb * 100) / _total_ram_kb ))
}

# Function to check and display system info
_check_system_ram() {
  # Get the total and available RAM in KB
  _total_ram_kb=$(grep MemTotal /proc/meminfo | awk '{print $2}')
  _available_ram_kb=$(grep MemAvailable /proc/meminfo | awk '{print $2}')

  # Fail towards "no reading" rather than a shell arithmetic error: a caller
  # that cannot read the pressure must do nothing destructive.
  if [ -z "${_total_ram_kb}" ] || [ -z "${_available_ram_kb}" ] \
    || [ "${_total_ram_kb}" -eq 0 ] 2>/dev/null; then
    _ram_usage_percent=""
    return 0
  fi

  # Calculate RAM usage percentage
  _ram_usage_percent=$(_calculate_ram_usage_percent ${_total_ram_kb} ${_available_ram_kb})
}

_system_oom_detection() {
  # Pressure is judged from MemAvailable, which already counts reclaimable
  # cache, and it must be SUSTAINED: one low sample is how a brief allocation
  # burst that the kernel absorbs on its own used to trigger a whole-stack
  # teardown. Stand down the moment any sample recovers.
  local _pct_free _try
  _check_system_ram
  case "${_ram_usage_percent}" in ''|*[!0-9]*) return 0 ;; esac
  _pct_free=$(( 100 - _ram_usage_percent ))
  if [ "${_pct_free}" -le 5 ]; then
    for _try in 1 2; do
      sleep 5
      _check_system_ram
      case "${_ram_usage_percent}" in ''|*[!0-9]*) return 0 ;; esac
      _pct_free=$(( 100 - _ram_usage_percent ))
      [ "${_pct_free}" -gt 5 ] && return 0
    done
    _oom_kill_top_offender "RAM ${_pct_free}pct-free sustained"
  elif [ "${_pct_free}" -le 10 ]; then
    _CNT=$(pgrep -xc wkhtmltopdf)
    if (( _CNT > 2 )); then
      _wkhtmltopdf_php_cli_oom_kill "RAM ${_pct_free}pct-free"
    fi
  fi
}

# (The per-minute drop_caches that lived here is gone. Evicting the box-wide
# page cache while memory is tight forces cold re-reads across every site at
# once -- the same stampede amplifier removed from the database heal path --
# and MemAvailable already counts reclaimable cache, so the kernel frees it on
# demand without the stampede.)

# The DHCP servers the root dhclient processes hold leases from, one per line:
# each server's "option dhcp-server-identifier" in the lease file named on the
# process's -lf argument (dhclient's default file without one), written by
# dhclient itself as root.
_dhcp_lease_servers() {
  local _p _lf
  local _oct="(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])"
  for _p in $(pgrep -u root -x dhclient 2> /dev/null); do
    _lf=$(tr '\0' '\n' 2> /dev/null < "/proc/${_p}/cmdline" \
      | sed -n '/^-lf$/{n;p;q;}')
    [ -n "${_lf}" ] || _lf="/var/lib/dhcp/dhclient.leases"
    [ -f "${_lf}" ] && [ ! -L "${_lf}" ] || continue
    [ "$(stat -c %u "${_lf}" 2> /dev/null)" = "0" ] || continue
    sed -n -E 's/^[[:space:]]*option dhcp-server-identifier[[:space:]]+([0-9.]+);.*$/\1/p' "${_lf}"
  done | grep -E "^(${_oct}\.){3}${_oct}$" | sort -u
}

# dhclient renews its lease by unicast to the server that granted it, and
# csf's egress filter drops that unless csf.allow lets udp/67 out to it: the
# renewals fail and the lease lives on broadcast rebinds alone. Each server a
# lease names gets its allow line and the firewall is reloaded, at most once in
# 5 minutes. Judged from the lease files, never from log text: any local
# program can write a "dhclient ... Failed" line, and such a line rewrote
# csf.allow and reloaded the whole firewall every 5 minutes.
_if_fix_dhcp() {
  local _srv _missing="" _cdDhcp _nowDhcp _tsDhcp
  [ -e "/etc/csf/csf.allow" ] || return 0
  for _srv in $(_dhcp_lease_servers); do
    grep -qE "^udp\|out\|d=67\|d=${_srv//./\\.}([[:space:]#]|$)" /etc/csf/csf.allow \
      || _missing="${_missing} ${_srv}"
  done
  [ -n "${_missing}" ] || return 0
  _cdDhcp="/run/dhcp-monitor.cooldown"
  _nowDhcp=$(date +%s)
  if [ -s "${_cdDhcp}" ]; then
    _tsDhcp=$(tr -dc '0-9' 2>/dev/null < "${_cdDhcp}")
    if [ -n "${_tsDhcp}" ] && [ $((_nowDhcp - _tsDhcp)) -ge 0 ] && [ $((_nowDhcp - _tsDhcp)) -lt 300 ]; then
      return 0
    fi
  fi
  date +%s > "${_cdDhcp}"
  for _srv in ${_missing}; do
    echo "udp|out|d=67|d=${_srv} # Local DHCP out" >> /etc/csf/csf.allow
  done

  # Reload the firewall
  if [ -e "/etc/csf/csfpost.d/synproxy.sh" ]; then
    csf -ra &> /dev/null
    synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
  else
    csf -r &> /dev/null
  fi

  _thisErrLog="$(date) DHCP server${_missing} allowed out, firewall updated"
  echo "${_thisErrLog}" >> ${_pthOml}
  _incident_email_report "DHCP server allow rule was missing, firewall updated"
  echo >> ${_pthOml}
}

_cron_duplicate_instances_detection() {
  # Daemons only: a command line that IS /usr/sbin/cron (with or without
  # arguments), never one that mentions the path further along and never
  # cron's own job children, which carry the mixed-case /usr/sbin/CRON.
  _CNT=$(pgrep -u root -U root -fc '^/usr/sbin/cron( |$)')
  if (( _CNT > 1 )); then
    # Double-check after a short grace to avoid flapping
    sleep 3
    _CNT2=$(pgrep -u root -U root -fc '^/usr/sbin/cron( |$)')
    if (( _CNT2 > 1 )); then
      _cd="/run/cron-monitor.cooldown"
      _now=$(date +%s)
      if [ -s "${_cd}" ]; then
        _ts=$(cat "${_cd}" 2>/dev/null | tr -d '\n')
        if [ -n "${_ts}" ] && [ $((_now - _ts)) -lt "${_CRON_COOLDOWN_SECS}" ]; then
          echo "$(date) INFO: Cron duplicates detected but in cooldown; skipping restart" >> ${_pthOml}
          return 0
        fi
      fi
      # TERM first so the masters exit cleanly; -9 only what survives. The
      # kill uses the pattern the count used, so a command line that merely
      # names the path is never collateral, and what was counted is logged
      # first so a trip is diagnosable.
      echo "$(date) INFO: Cron masters counted: $(pgrep -u root -U root -a -f '^/usr/sbin/cron( |$)' 2> /dev/null | tr '\n' ';')" >> ${_pthOml}
      pkill -TERM -u root -U root -f '^/usr/sbin/cron( |$)' &> /dev/null
      sleep 1
      pkill -KILL -u root -U root -f '^/usr/sbin/cron( |$)' &> /dev/null
      service cron start &> /dev/null
      # Cooldown stamp
      date +%s > "${_cd}"
      _thisErrLog="$(date) Too many Cron instances, service restarted (count=${_CNT2})"
      echo ${_thisErrLog} >> ${_pthOml}
      _incident_email_report "Too many Cron instances, service restarted (count=${_CNT2})"
      echo >> ${_pthOml}
    fi
  fi
}

_syslog_giant_log_detection() {
  if [ -e "/etc/cron.daily/logrotate" ]; then
    _SYSLOG_SIZE_TEST=$(du -s -h /var/log/syslog 2>/dev/null)
    if [[ "${_SYSLOG_SIZE_TEST}" =~ "G" ]]; then
      echo ${_SYSLOG_SIZE_TEST} too big
      bash /etc/cron.daily/logrotate &> /dev/null
      wait
      _thisErrLog="$(date) Syslog ${_SYSLOG_SIZE_TEST} too big, logrotate forced"
      echo ${_thisErrLog} >> ${_pthOml}
      _incident_email_report "Syslog ${_SYSLOG_SIZE_TEST} too big, logrotate forced"
      echo >> ${_pthOml}
    fi
  fi
}

# The filesystems the disk alerts read. root: /. fixed: the ones BOA keeps
# its shared code, sites, dumps, panel, databases, logs and scratch on, read
# whatever their type, each once however many of these paths it holds. mnt:
# every filesystem mounted under /mnt, at any depth, where migratefs puts an
# account's store and its backups; there a read-only mount, an image
# (squashfs, iso9660 and udf read 100% by nature), RAM, an overlay or an
# automount trigger is left out. Fixed paths and /proc/mounts only: never a
# path an account can point elsewhere.
_disk_alert_paths() {
  local _p
  case "${1}" in
    root)
      echo "/"
      ;;
    mnt)
      awk '$2 ~ "^/mnt/" && $4 !~ /^ro(,|$)/ &&
        $3 !~ /^(tmpfs|devtmpfs|ramfs|squashfs|iso9660|udf|overlay|autofs)$/ {
        print $2 }' /proc/mounts 2>/dev/null
      ;;
    *)
      for _p in /data/all /data/disk /data/disk/arch /var/aegir /var/lib/mysql \
        /var/log /var/backups /opt/tmp /tmp /home; do
        echo "${_p}"
      done
      ;;
  esac
  return 0
}

# Every file takes an inode: a filesystem out of them fails every write as
# "No space left on device" while df -h still shows free space, and above
# 90% of either BOA's upgrades, backups and copying tasks refuse, silently
# when cron runs them. Above 85% of its inodes in use (the archived-store
# heal's line, before the refusals) or above 90% of its space (where they
# begin) a filesystem BOA writes to is logged and mailed as an ALERT, at most
# once in six hours for each kind. A filesystem without an inode count
# (btrfs prints - for IUse%) is judged on space only. Unlike the heal
# alerts, these do not wait for the install or csf grace: a filesystem fills
# while an upgrade writes. Only the first 15 minutes after a boot are held,
# as the six-hour stamps live in /run.
_disk_pressure_detection() {
  local _kind="${1}" _opt _line _mark _what _g _p _rows="" _hit _up
  local -a _paths
  case "${_kind}" in
    inodes)
      _opt="-i"; _line=85
      _mark="/run/boa_inode_pressure.stamp"
      ;;
    space)
      _opt="-k"; _line=90
      _mark="/run/boa_space_pressure.stamp"
      ;;
    *) return 0 ;;
  esac
  [ -z "$(find "${_mark}" -mmin -360 2>/dev/null)" ] || return 0
  _up="$(awk '{print int($1/60)}' /proc/uptime 2>/dev/null)"
  [[ "${_up}" =~ ^[0-9]+$ ]] && [ "${_up}" -ge 15 ] || return 0
  # one df per group, bounded: a network filesystem whose server is gone
  # hangs anything that looks at it, a stat as much as df, and only KILL
  # ends that wait. So no path is probed here (df skips a missing one), and
  # / has a df of its own: a killed df prints nothing, and / must still be
  # read when a fixed path sits on network storage.
  for _g in root fixed mnt; do
    _paths=()
    while IFS= read -r _p; do
      _paths+=("${_p}")
    done < <(_disk_alert_paths "${_g}")
    [ "${#_paths[@]}" -gt 0 ] || continue
    _rows="${_rows}$(LC_ALL=C timeout -s KILL 10 df -P "${_opt}" -- "${_paths[@]}" 2>/dev/null)"$'\n'
  done
  # The share sits just before the mount point: a source name with a space
  # (a network share's) moves every column after it, never these two
  _hit="$(printf '%s' "${_rows}" | awk -v l="${_line}" '
    $1 == "Filesystem" { h = 1; next }
    h && NF >= 6 && !seen[$NF]++ { p = $(NF - 1); gsub(/%/, "", p)
      if (p ~ /^[0-9]+$/ && p + 0 > l) printf "%s%s %s%%", (n++ ? ", " : ""), $NF, p }')"
  [ -n "${_hit}" ] || return 0
  touch "${_mark}"
  if [[ "${_kind}" = "inodes" ]]; then
    _what="Inodes almost exhausted"
    _thisErrLog="$(date) ${_what} (${_hit} of inodes in use): every file takes one, free space alone is not enough; above 90% BOA refuses upgrades, backups and copying tasks; see df -i"
  else
    _what="Disk almost full"
    _thisErrLog="$(date) ${_what} (${_hit} of space in use): writes there fail once it is full; with / above 90% BOA refuses upgrades, backups and copying tasks and the task queue stops; see df -h"
  fi
  echo "${_thisErrLog}" >> ${_pthOml}
  if ! _incident_email_report "${_what}: ${_hit} in use" ALERT "system-${_kind}" nograce; then
    # wanted but not sent (s-nail failing while an upgrade replaces the
    # mail system, say): look again in an hour, not in six
    if [[ "${_INCIDENT_REPORT_CNF}" != "OFF" ]] && [[ -n "${_MY_EMAIL}" ]]; then
      touch -d "300 minutes ago" "${_mark}" 2>/dev/null
    fi
  fi
  echo >> ${_pthOml}
}

# elogind's PAM module makes a cgroup for every login session (every su, cron
# job and ssh login) and never removes it, and each holds kernel memory: about
# 7 KB of slab plus per-CPU memory for every possible CPU, until the OOM killer
# takes mysqld. Barracuda removes the module and the empty cgroups, graceful.sh
# the cgroups every night; where the module had to stay, or something brings a
# logind back, they pile up again. A box without one runs a handful, so above
# 10,000 this is logged and mailed as an ALERT, at most once a day. A systemd
# host keeps a tree of its own and is not judged. The count is the box's own
# cgroup2 tree, live and dying, which inside a container is the container's:
# /proc/cgroups counts the host's. Without a cgroup2 tree there is nothing to
# count.
_session_cgroup_pile_detection() {
  local _mark="/run/boa_session_cgroups.stamp" _cnt _mem _cpu _pam="no"
  [ -d "/run/systemd/system" ] && return 0
  [ -z "$(find "${_mark}" -mmin -1440 2>/dev/null)" ] || return 0
  _cnt="$(awk '$1 == "nr_descendants" || $1 == "nr_dying_descendants" { n += $2 }
    END { if (NR) print n + 0 }' /sys/fs/cgroup/cgroup.stat 2>/dev/null)"
  [[ "${_cnt}" =~ ^[0-9]+$ ]] && [ "${_cnt}" -gt 10000 ] || return 0
  touch "${_mark}"
  _mem="$(awk '$1 == "Percpu:" || $1 == "SUnreclaim:" {
    printf "%s%s %d MB", (n++ ? ", " : ""), $1, $2 / 1024 }' /proc/meminfo 2>/dev/null)"
  _cpu="$(cat /sys/devices/system/cpu/possible 2>/dev/null)"
  dpkg-query -W -f='${Status}' libpam-elogind 2>/dev/null | grep -qx 'install ok installed' && _pam="yes"
  _thisErrLog="$(date) Login-session cgroups piling up (${_cnt} cgroups; ${_mem}; possible CPUs ${_cpu}; libpam-elogind installed: ${_pam}): each holds kernel memory until the OOM killer takes mysqld; barracuda removes elogind's PAM module and the empty cgroups, or says in a WARN or ALRT line why the module stays; see /sys/fs/cgroup/cgroup.stat"
  echo "${_thisErrLog}" >> ${_pthOml}
  if ! _incident_email_report "Login-session cgroups piling up: ${_cnt}" ALERT "system-cgroups" nograce; then
    # wanted but not sent: look again in an hour, not in a day
    if [[ "${_INCIDENT_REPORT_CNF}" != "OFF" ]] && [[ -n "${_MY_EMAIL}" ]]; then
      touch -d "1380 minutes ago" "${_mark}" 2>/dev/null
    fi
  fi
  echo >> ${_pthOml}
}

_gpg_too_many_instances_detection() {
  _CNT=$(pgrep -xc gpg-agent)
  if (( _CNT > 5 )); then
    pkill -9 -x gpg-agent
    _thisErrLog="$(date) Too many gpg-agent processes killed (count=${_CNT})"
    echo ${_thisErrLog} >> ${_pthOml}
    _incident_email_report "Too many gpg-agent processes killed (count=${_CNT})"
    echo >> ${_pthOml}
  fi
}

_dirmngr_too_many_instances_detection() {
  _CNT=$(pgrep -xc dirmngr)
  if (( _CNT > 5 )); then
    pkill -9 -x dirmngr
    _thisErrLog="$(date) Too many dirmngr processes killed (count=${_CNT})"
    echo ${_thisErrLog} >> ${_pthOml}
    _incident_email_report "Too many dirmngr processes killed (count=${_CNT})"
    echo >> ${_pthOml}
  fi
}

# Every other daemon here the same way: alive when the pid its pidfile names
# is running AND carries the daemon's process name (the kernel's comm). The
# former process-name test read any command line mentioning the path -- an
# editor, a grep, an ssh -c -- as the live daemon and skipped the start for
# as long as the mention lived; a stale pidfile after a kill made that
# permanent. The pidfile and the name are what each init script maintains.
# The daemon runs as root or as its own service user: a recycled pid held by
# an account's process named like the daemon is not the daemon.
#   $1 = pidfile, $2 = process name, $3 = its service user (optional)
_daemon_alive() {
  local _p _u _s
  [ -s "${1}" ] || return 1
  _p=$(tr -dc '0-9' < "${1}")
  [ -n "${_p}" ] || return 1
  kill -0 "${_p}" 2>/dev/null || return 1
  [ "$(cat "/proc/${_p}/comm" 2>/dev/null)" = "${2}" ] || return 1
  _u=$(awk '/^Uid:/ { print $2 " " $3; exit }' "/proc/${_p}/status" 2> /dev/null)
  [ "${_u}" = "0 0" ] && return 0
  [ -n "${3}" ] || return 1
  _s=$(id -u "${3}" 2> /dev/null) || return 1
  [ "${_u}" = "${_s} ${_s}" ]
}

_ftpd_health_check_fix() {
  # A passive mirror holds FTPS down (2026-08-25 ruling: tenant denial): an
  # authenticated upload lands in the synced trees and permanently shadows
  # the active's copy under the -u legs. The nginx.sh enforcer kills a
  # resurrected daemon while the marker is present, and across a marker gap
  # while its own breadcrumb is there and the box still reads as a REPLICA
  # -- no serve.cnf exemption (a web-only preview, never a write channel)
  # and no xmass-window exemption either: the window that matters is INIT,
  # and no cutover step needs FTPS.
  # This healer used to stand aside only outside a window, so for the whole
  # of every window it restarted the daemon the enforcer kept killing.
  # The enforcer's own breadcrumb counts too: it holds a box that WAS held
  # across a marker gap ('xmass sync --live' rewrites a missing marker on
  # every run), and a healer left on the bare marker would resurrect the
  # daemon once a minute for the length of the gap -- a live FTPS window
  # between each heal and each kill. The breadcrumb goes when that box
  # reads as promoted, and the cutover removes it itself.
  if [ -e "/root/.standby.cnf" ] \
    || [ -e "/var/log/boa/.standby_ftps_held.pid" ]; then
    return 0
  fi
  _ftpd_init="/usr/local/sbin/pure-config.pl"
  _ftpd_conf="/usr/local/etc/pure-ftpd.conf"
  _ftpd_bind="/usr/local/sbin/pure-ftpd"
  _ftpd_pid="/run/pure-ftpd.pid"
  _ftpd_restarted=NO
  if [ -x "/usr/local/sbin/pure-ftpd" ] \
    || [ -x "/usr/local/sbin/pure-config.pl" ]; then
    if ! _daemon_alive "${_ftpd_pid}" pure-ftpd; then
      if [ -e "${_ftpd_conf}" ]; then
        pkill -9 -x pure-ftpd || true
        if [ -x "${_ftpd_init}" ]; then
          ${_ftpd_init} ${_ftpd_conf}
          _ftpd_restarted=YES
        elif [ -x "${_ftpd_bind}" ]; then
          ${_ftpd_bind} ${_ftpd_conf}
          _ftpd_restarted=YES
        fi
        if [ "${_ftpd_restarted}" = "YES" ]; then
          _thisErrLog="$(date) FTPS Server was down, restarted"
          echo ${_thisErrLog} >> ${_pthOml}
          _incident_email_report "FTPS Server was down, restarted"
          echo >> ${_pthOml}
        fi
      fi
    fi
  fi
}

_postfix_health_check_fix() {
  if [ -x "/etc/init.d/postfix" ]; then
    if ! _daemon_alive /var/spool/postfix/pid/master.pid master; then
      # Double-check after a short grace
      sleep 2
      if ! _daemon_alive /var/spool/postfix/pid/master.pid master; then
        _cd="/run/postfix-monitor.cooldown"
        _now=$(date +%s)
        if [ -s "${_cd}" ]; then
          _ts=$(cat "${_cd}" 2>/dev/null | tr -d '\n')
          if [ -n "${_ts}" ] && [ $((_now - _ts)) -lt "${_POSTFIX_COOLDOWN_SECS}" ]; then
            echo "$(date) INFO: Postfix unhealthy but in cooldown; skipping restart" >> ${_pthOml}
            return 0
          fi
        fi
        service postfix restart
        wait
        date +%s > "${_cd}"
        _thisErrLog="$(date) Postfix Server was down, restarted"
        echo ${_thisErrLog} >> ${_pthOml}
        _incident_email_report "Postfix Server was down, restarted"
        echo >> ${_pthOml}
      fi
    fi
  fi
}

_vnstat_health_check_fix() {
  if [ -x "/etc/init.d/vnstat" ] && [ ! -e "/run/vnstat.pid" ]; then
    if ! _daemon_alive /run/vnstat/vnstat.pid vnstatd vnstat; then
      service vnstat restart
      wait
      _thisErrLog="$(date) VNStat Monitor was down, restarted"
      echo ${_thisErrLog} >> ${_pthOml}
      _incident_email_report "VNStat Monitor was down, restarted"
      echo >> ${_pthOml}
    fi
  fi
}

# lfd is up when the pid its pidfile names is alive AND is lfd -- the daemon
# titles itself "lfd - <state>". The former process-name test read any
# process with "lfd" on its command line (a `tail -f lfd.log`, an editor on
# lfd.conf, a test script named after it) as the live daemon and skipped the
# start while a stale pidfile sat there after a kill; the pidfile is what
# csf itself maintains and what the start verification below already trusted.
_lfd_alive() {
  local _p
  [ -s "/run/lfd.pid" ] || return 1
  _p=$(tr -dc '0-9' < /run/lfd.pid)
  [ -n "${_p}" ] || return 1
  kill -0 "${_p}" 2>/dev/null || return 1
  # root's: a recycled pid held by an account's process titled "lfd" is not it
  [ "$(awk '/^Uid:/ { print $2 " " $3; exit }' "/proc/${_p}/status" 2> /dev/null)" = "0 0" ] || return 1
  grep -aq "lfd" "/proc/${_p}/cmdline" 2>/dev/null
}

_lfd_health_check_fix() {
  if [ -x "/etc/init.d/lfd" ]; then
    if ! _lfd_alive; then
      _cd="/run/lfd-monitor.cooldown"
      _now=$(date +%s)
      if [ -s "${_cd}" ]; then
        _ts=$(cat "${_cd}" 2>/dev/null | tr -d '\n')
        if [ -n "${_ts}" ] && [ $((_now - _ts)) -lt "${_LFD_COOLDOWN_SECS}" ]; then
          echo "$(date) INFO: LFD unhealthy but in cooldown; skipping start" >> ${_pthOml}
          return 0
        fi
      fi
      # A csf disabled with csf -x (its /etc/csf/csf.disable marker) refuses
      # every lfd start, so the firewall must be re-enabled first or this
      # healer starts nothing for as long as the marker lives. A box is never
      # left without its firewall, whoever disabled it (ruled
      # 2026-09-09, reversing the 07-26 review that dropped the csf -e for
      # the operator's sake): a marker older than the grace is re-enabled.
      # Never while a BOA pass is in flight -- barracuda brackets its own
      # csf -x / csf -e around the iptables work and would be fought by a
      # healer -- and never inside the grace, which is what an operator gets
      # for a hands-on maintenance window before the box protects itself.
      _csfDisabledFor=""
      if [ -e "/etc/csf/csf.disable" ]; then
        if [ -e "/run/boa_run.pid" ] || [ -e "/run/boa_wait.pid" ]; then
          return 0
        fi
        _dTs=$(stat -c %Y /etc/csf/csf.disable 2>/dev/null | tr -dc '0-9')
        [ -n "${_dTs}" ] || _dTs="${_now}"
        _csfDisabledFor=$((_now - _dTs))
        if [ "${_csfDisabledFor}" -lt "${_CSF_DISABLE_GRACE_SECS}" ]; then
          return 0
        fi
        csf -e &> /dev/null
      fi
      service lfd start
      # Set cooldown timestamp after attempting recovery
      date +%s > "${_cd}"
      # Assert the outcome, not the init script's exit code: a disabled csf
      # answers "csf and lfd have been disabled" and exits 0, and this log
      # used to claim a start that never happened on every pass.
      _lfdUp=NO
      for _i in 1 2 3 4 5; do
        if _lfd_alive; then
          _lfdUp=YES
          break
        fi
        sleep 1
      done
      if [ -n "${_csfDisabledFor}" ]; then
        if [ "${_lfdUp}" = "YES" ] && [ ! -e "/etc/csf/csf.disable" ]; then
          _thisErrLog="$(date) CSF firewall was disabled for ${_csfDisabledFor}s, re-enabled; LFD started"
          echo ${_thisErrLog} >> ${_pthOml}
          _incident_email_report "CSF firewall was disabled for ${_csfDisabledFor}s, re-enabled; LFD started" ALERT csf-disabled
        else
          _thisErrLog="$(date) CSF firewall re-enable FAILED after ${_csfDisabledFor}s disabled (marker present: $([ -e /etc/csf/csf.disable ] && echo yes || echo no), lfd up: ${_lfdUp})"
          echo ${_thisErrLog} >> ${_pthOml}
          _incident_email_report "CSF firewall re-enable FAILED, box has no firewall" ALERT csf-disabled
        fi
      elif [ "${_lfdUp}" = "YES" ]; then
        _thisErrLog="$(date) LFD Monitor was down, started"
        echo ${_thisErrLog} >> ${_pthOml}
        _incident_email_report "LFD Monitor was down, started"
      else
        _thisErrLog="$(date) LFD Monitor was down, start FAILED"
        echo ${_thisErrLog} >> ${_pthOml}
        _incident_email_report "LFD Monitor was down, start FAILED" ALERT
      fi
      echo >> ${_pthOml}
    fi
  fi
}

# csf's FASTSTART "1" (switched on by BOA.sh.txt) loads each list in one
# batch, and a batch with a line iptables refuses makes csf drop every rule,
# set every policy to ACCEPT and stop, with /etc/csf/csf.error naming
# FASTSTART. BOA.sh.txt sets such a box back to "0" for good, but it runs every
# five minutes and not at all while clear.sh holds it (a BOA pass, an install,
# a nightly SQL backup). This check runs on every pass of the minute monitor,
# ahead of the holds below, and takes the same way back with the same text of
# _csf_faststart_off: "0" for good, csf restarted, one alert. A healthy box
# costs it one file test. A csf command still running (a start, a pass's own
# restart) is left to end and the next pass looks again: csf holds
# /var/lib/csf/csf.lock while it starts, but a probe of that lock makes a
# start that comes in the same instant give up, so the process list is read
# instead. lfd starts nothing while csf.error is there (it stops itself). The
# restart runs without this run's lock, which the lfd it starts would keep,
# and its mail follows the operator's own setting, not one a grace check of
# this run turned off. _CUSTOM_CONFIG_CSF=YES keeps csf.conf as it is, as in
# BOA.sh.txt.
_csf_faststart_off() {
  local _cCf="/etc/csf/csf.conf"
  local _cOff="/etc/boa/control/csf-faststart.off.pid"
  local _cM=""
  sed -i -E 's/^FASTSTART[[:space:]]*=.*/FASTSTART = "0"/' "${_cCf}"
  rm -f /etc/csf/csf.error
  csf -ra &> /dev/null
  [ -e "/etc/csf/csfpost.d/synproxy.sh" ] && synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
  [ -e "${_cOff}" ] && return 0
  mkdir -p /etc/boa/control
  chmod 0755 /etc/boa /etc/boa/control
  ( set -o noclobber; echo "$(date) ${1}" > "${_cOff}" ) 2> /dev/null || return 0
  chmod 0644 "${_cOff}"
  _cM="ALRT: csf FASTSTART set back to 0 for good, ${1}; fix the line, then remove ${_cOff} and set FASTSTART = \"1\" in ${_cCf} to retry"
  echo "${_cM}"
  [ -d "${_pthLog}" ] && echo "$(date) ${_cM}" >> "${_pthLog}/system.incident.log"
  if [ -n "${_MY_EMAIL}" ] && [ "${_INCIDENT_REPORT}" != "OFF" ]; then
    echo "${_cM}" | s-nail -s "csf FASTSTART set back to 0 on [${_hName:-$(hostname -f 2> /dev/null)}]" ${_MY_EMAIL} &> /dev/null
  fi
  return 0
}

_csf_faststart_tick() {
  [ -e "/etc/csf/csf.error" ] || return 0
  grep -qs "FASTSTART" /etc/csf/csf.error || return 0
  [ -x "/usr/sbin/csf" ] && [ -s "/etc/csf/csf.conf" ] || return 0
  if grep -qE "^(export[[:space:]]+)?_CUSTOM_CONFIG_CSF=[\"']?YES" /root/.barracuda.cnf 2> /dev/null; then
    return 0
  fi
  pgrep -u root -U root -f '^(/usr/bin/perl( -[^ ]+)* )?(/usr/sbin/)?csf( |$)' > /dev/null && return 0
  (
    [[ "${_LOCK_FD:-}" =~ ^[0-9]+$ ]] && exec {_LOCK_FD}>&-
    _INCIDENT_REPORT="${_INCIDENT_REPORT_CNF:-${_INCIDENT_REPORT}}"
    _csf_faststart_off "csf stopped on a batch it refused: $(tr '\n' ' ' < /etc/csf/csf.error | cut -c1-400)"
  )
}

# Root's sshd listeners: processes running as root whose title is the
# listener's, "sshd: /usr/sbin/sshd [listener] ..." (a plain "/usr/sbin/sshd"
# on older releases; sessions are "sshd: user@pts" or sshd-session), each
# holding a listening TCP socket. Prints their pids, sorted.
_sshd_listener_pids() {
  local _p _uid _cmd
  for _p in $(ss -Hltnp 2> /dev/null | grep -o '"sshd",pid=[0-9]*' \
    | grep -o '[0-9]*$' | sort -un); do
    _uid=$(awk '/^Uid:/ { print $2; exit }' "/proc/${_p}/status" 2> /dev/null)
    [ "${_uid}" = "0" ] || continue
    _cmd=$(tr '\0' ' ' 2> /dev/null < "/proc/${_p}/cmdline")
    [[ "${_cmd}" =~ ^(sshd:\ )?/usr/sbin/sshd(\ |$) ]] || continue
    echo "${_p}"
  done
}

# A start that cannot bind its port ("Bind to port 22 ... Address already in
# use") leaves the pidfile naming a dead daemon while an older listener still
# holds the port, and every later start fails the same way. That state is read
# from the pidfile and the listeners' sockets, never from auth.log, where any
# program can write the line: the daemon the init script tracks is not running
# and a root sshd listener is. Seen twice 3 s apart, as a restart writes its
# pidfile only after it binds, and acted on at most once in 5 minutes.
_if_fix_locked_sshd() {
  local _held _cd _now _ts
  [ -x "/etc/init.d/ssh" ] || return 0
  _daemon_alive /run/sshd.pid sshd && return 0
  _held="$(_sshd_listener_pids | xargs)"
  [ -n "${_held}" ] || return 0
  sleep 3
  _daemon_alive /run/sshd.pid sshd && return 0
  [ "$(_sshd_listener_pids | xargs)" = "${_held}" ] || return 0
  _cd="/run/sshd-locked.cooldown"
  _now=$(date +%s)
  if [ -s "${_cd}" ]; then
    _ts=$(tr -dc '0-9' 2> /dev/null < "${_cd}")
    if [ -n "${_ts}" ] && [ $((_now - _ts)) -ge 0 ] && [ $((_now - _ts)) -lt 300 ]; then
      return 0
    fi
  fi
  date +%s > "${_cd}"
  # A start must be able to replace what is killed: the init script refuses
  # one while sshd_not_to_be_run exists, /dev/null is not a character device
  # or sshd -t rejects the config, and the box would then be left with no
  # listener at all. sshd -t wants the privilege separation dir the init
  # script would make.
  [ -d /run/sshd ] || mkdir -p -m 0755 /run/sshd
  if [ -e /etc/ssh/sshd_not_to_be_run ] || [ ! -c /dev/null ] \
    || ! ( [ -r /etc/default/ssh ] && . /etc/default/ssh; /usr/sbin/sshd ${SSHD_OPTS} -t ) > /dev/null 2>&1; then
    _thisErrLog="$(date) SSHD listener ${_held} holds the port with the tracked daemon gone, left running: sshd could not start again (sshd -t fails, /dev/null is no device or sshd_not_to_be_run)"
    echo ${_thisErrLog} >> ${_pthOml}
    _incident_email_report "SSHD listener holds the port with the tracked daemon gone, left running: sshd could not start again" ALERT sshd-locked
    echo >> ${_pthOml}
    return 0
  fi
  kill -9 ${_held} 2> /dev/null
  service ssh start
  wait
  _thisErrLog="$(date) SSHD listener ${_held} held the port with the tracked daemon gone, killed and started"
  echo ${_thisErrLog} >> ${_pthOml}
  _incident_email_report "SSHD listener held the port with the tracked daemon gone, service restarted"
  echo >> ${_pthOml}
}

_sshd_health_check_fix() {
  if [ -x "/etc/init.d/ssh" ]; then
    if ! _daemon_alive /run/sshd.pid sshd; then
      service ssh start
      wait
      _thisErrLog="$(date) SSHD Server was down, started"
      echo ${_thisErrLog} >> ${_pthOml}
      _incident_email_report "SSHD Server was down, started"
      echo >> ${_pthOml}
    fi
  fi
}

_clamav_health_check_fix() {
  # Define file paths as variables
  _allow_conf="/root/.allow.clamav.cnf"
  _deny_conf="/root/.deny.clamav.cnf"
  _data_dir="/data/u"
  _freshclam_pid="/run/clamav/freshclam.pid"
  _clamd_pid="/run/clamav/clamd.pid"
  _clamd_service="/etc/init.d/clamav-daemon"
  _freshclam_service="/etc/init.d/clamav-freshclam"
  if [ -e "/run/max_load.pid" ] || [ -e "/run/critical_load.pid" ]; then
    return 1  # Exit the function but continue the script
  fi
  if { [ -e "${_allow_conf}" ] \
    || grep -qiE "^[[:space:]]*(export[[:space:]]+)?_ALLOW_CLAMAV=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null; } \
    && [ ! -e "${_deny_conf}" ] \
    && ! grep -qiE "^[[:space:]]*(export[[:space:]]+)?_DENY_CLAMAV=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null \
    && [ -e "${_data_dir}" ] \
    && [ -e "${_clamd_service}" ] \
    && [ -e "${_freshclam_service}" ]; then
    if [ -x "/etc/init.d/clamav-daemon" ]; then
      if ! _daemon_alive /run/clamav/clamd.pid clamd clamav; then
        pkill -9 -x clamd || true
        service clamav-daemon start
        wait
        sleep 5
        _thisErrLog="$(date) Clamav was down, started"
        echo ${_thisErrLog} >> ${_pthOml}
        _incident_email_report "Clamav was down, started"
        echo >> ${_pthOml}
      fi
    fi
    if [ -x "/etc/init.d/clamav-freshclam" ]; then
      if ! _daemon_alive /run/clamav/freshclam.pid freshclam clamav; then
        pkill -9 -x freshclam || true
        service clamav-freshclam start
        wait
        sleep 15
        _thisErrLog="$(date) Freshclam was down, started"
        echo ${_thisErrLog} >> ${_pthOml}
        _incident_email_report "Freshclam was down, started"
        echo >> ${_pthOml}
      fi
    fi
  fi
}

# Restart rsyslog and say what actually happened: the restart used to be
# logged as done whatever the init script returned, so a box whose
# /etc/rsyslog.conf had gone read "Rsyslog was down, restarted" once a
# minute for three days while it had no syslog at all. The verdict is the
# daemon's pidfile pid running under its name; a failure names rsyslogd's
# own first complaint (a missing config, a bad rule) so the log is diagnosable.
_rsyslog_restart_verified() {
  local _why="${1}" _out _reason
  _out="$(service rsyslog restart 2>&1)"
  sleep 2
  if _daemon_alive /run/rsyslogd.pid rsyslogd; then
    _thisErrLog="$(date) ${_why}, service restarted"
    echo "${_thisErrLog}" >> ${_pthOml}
    _incident_email_report "${_why}, service restarted"
  else
    _reason="$(echo "${_out}" | grep -m1 -oE 'rsyslogd: .*' | cut -c1-160)"
    _thisErrLog="$(date) ${_why}, restart FAILED: ${_reason:-no rsyslogd after the init script}"
    echo "${_thisErrLog}" >> ${_pthOml}
    _incident_email_report "${_why}, restart FAILED: ${_reason:-no rsyslogd after the init script}" ALERT rsyslog-failed
  fi
  echo >> ${_pthOml}
}

_rsyslog_health_check_fix() {
  # A missing pidfile alone is not a dead daemon, and killing a healthy
  # rsyslogd -9 for it lost whatever was in its queues. Only a process that
  # is genuinely absent across a short grace is treated as down, and the
  # remedy is the init script, not a kill; a lone stale pidfile gets the
  # same graceful restart, which rewrites it.
  if [ -x "/etc/init.d/rsyslog" ]; then
    if ! pgrep -u root -U root -x rsyslogd >/dev/null 2>&1; then
      sleep 2
      if ! pgrep -u root -U root -x rsyslogd >/dev/null 2>&1; then
        _rsyslog_restart_verified "Rsyslog was down"
      fi
    elif [ ! -e "/run/rsyslogd.pid" ]; then
      _rsyslog_restart_verified "Rsyslog pidfile was missing"
    fi
  else
    # rsyslog is the only supported syslogd; a box without even its init
    # script lost the package entirely (the retired legacy syslogd arms
    # could do that) and runs blind until the next barracuda pass restores
    # it. Say so instead of skipping silently -- the report helper carries
    # its own cooldown, so this cannot storm.
    _thisErrLog="$(date) Rsyslog is not installed, box is logless until the next barracuda pass"
    echo "${_thisErrLog}" >> ${_pthOml}
    _incident_email_report "Rsyslog is not installed, box is logless until the next barracuda pass" ALERT
    echo >> ${_pthOml}
  fi
}

_csf_faststart_tick
_sshd_health_check_fix
_if_fix_locked_sshd
_if_fix_dhcp
_rsyslog_health_check_fix
_postfix_health_check_fix
_cron_duplicate_instances_detection
_syslog_giant_log_detection
_disk_pressure_detection inodes
_disk_pressure_detection space
_session_cgroup_pile_detection

if [ -e "/run/boa_system_auto_healing.pid" ] \
  || [ -e "/run/boa_mysql_auto_healing.pid" ] \
  || [ -e "/run/boa_sql_cluster_backup.pid" ] \
  || [ -e "/run/mysql_restart_running.pid" ] \
  || [ -e "/run/boa_sql_backup.pid" ]; then
  exit 0
else
  _system_oom_detection
  _lfd_health_check_fix
  _ftpd_health_check_fix
  _vnstat_health_check_fix
  _gpg_too_many_instances_detection
  _dirmngr_too_many_instances_detection
  _clamav_health_check_fix
fi

echo DONE!
exit 0
