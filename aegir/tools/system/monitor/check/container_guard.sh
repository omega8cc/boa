#!/bin/bash
#
# BOA service container watchdog — container_guard v1.6.
#
# Drupal 8+ compiles its service container once and keeps it in a cache; on
# BOA that cache is Valkey (db 8, or the account's own database where each
# account has its own login), one hash per site and container under
# <prefix>:container:service_container:..., whose "created" field is the time
# it was written. When a site's code calls the kernel's invalidateContainer()
# while it serves requests, the Redis module's deleteAll() writes the bin's
# stamp, <prefix>:container:_redis_last_delete_all, which marks every entry
# written before it as stale, and the next request compiles the container
# again. A site whose code does that on every request pays a full container
# build on each one: an observed store lost about 0.9 s a request this way
# for days, and nothing on the box said so.
#
# This watchdog reads every site's newest container time and stamp about
# every ten minutes and reports a site in one of two ways:
#
#   - thrown away: at three checks, each within an hour of the one before,
#     both had been written again since the previous check and the stamp was
#     the newer of the two (its code invalidates the container while it
#     serves requests, and the next request compiles it again);
#   - rebuilt: at six checks, with no quiet check between them (one where
#     the container and the stamp were not both written again), both had
#     been written again and the container was the newer (its code throws
#     the container away and compiles it again inside its requests:
#     drupal_flush_all_caches(), or invalidateContainer() then
#     rebuildContainer()). Someone clearing all caches from the admin pages
#     again and again for an hour looks the same, and the report says so.
#     A busy site of either kind can show the other
#     kind at some checks (a check lands inside one request); the advice for
#     both is the same.
#
# A cache rebuild (drush cr, the panel's Flush all caches), a Verify and a
# module install from the command line write the container and no stamp; a
# Migrate and the admin page's Clear all caches write the stamp and then the
# container; a Valkey restart empties both. So none of them, done once, is
# ever reported, and a stamp newer than a container that nothing has
# rewritten since (a site nobody visited after such an action) counts
# nothing. Code that rebuilds the container without throwing it away first
# (rebuildContainer() alone, a module install in every request) writes no
# stamp and is not seen. This report changes nothing on any site, cache or
# panel.
#
# It also heals one fault. A request whose kernel read its module list while
# the database did not answer (a database restart, the first seconds after a
# boot) compiles a container with no modules, and when the database answers
# again before the compile ends the container is saved: every later request
# of the site loads it and fails, and what those requests cache under it
# (entity types, routes) keeps the site failing after a full container
# replaces it. BOA's settings no longer save such a container
# (global-container-d8.php); one saved anyway is healed here. Each container
# is read once, by its key and its time, and one with no modules gets its
# site's own outage window opened in the site's flag folder, as a request
# opens one (global-if-valkey.inc): the site's next request clears the site's
# keys and compiles a full container. After a database start (its pid file
# newer than at the last check) the check runs within the minute, once the
# server answers and ten seconds have passed since it was ready, and also
# heals, once, every site whose container or entity types were written in
# those ten seconds, whatever its module count (a healthy site only rebuilds
# its caches). A site found with an empty container again within an hour of
# its heal is reported, not healed again. Once every request that was
# running at that start has ended (the start plus the longest request the
# site's pools allow plus ten seconds), each site whose window was opened
# since the start is cleared once more, once: requests that read its bad
# entries before that window was recovered may have written entries built
# from them after it, and a request that ran across the start opens its
# site's window as it ends (global-container-d8.php). The checks between the
# ten-minute ones run that sweep alone while a start has one due. Such a
# request knows the start from /var/tmp/fpm/mysql.ready, which BOA's mysql
# init script writes when the server answers; a start the script did not
# make is stamped here, at its first check. Each heal gets an incident line,
# and the alert mail goes out at the MINI and ALL levels, held back as the
# other alerts are. Nothing is restarted, and no other site's keys are
# touched.
#
# A site is named, with its account, by its own sites/<name>/services.yml or
# the sites/<name> deployment identifier its container's cache key carries,
# else by the vhost name whose md5 starts the prefix (a sites/default or
# sites/all yaml names no site). Each site gets one line a day in the
# incident log, at most fifty a run, the rest counted and named by a later
# check. The host's alert mail goes out at most once a day, from the first
# check that has a site to list: every site found that day so far, among
# them each site still counted as thrown away, and every site found since
# the last mail that went out (a failed mail leaves its sites listed).
# Valkey is read over its socket, or 127.0.0.1:6379 where there is none; a
# box that cannot be read gets one incident line a day saying so.
#
# Opt-outs (in /root/.barracuda.cnf):
#   _USE_CONTAINER_GUARD=NO      fully off (unset means ON)
#
# Operator validation (--force skips the ten-minute self-throttle):
#
#   bash container_guard.sh --force --stdout
#
# Conventions: BOA monitor sibling (cf. cron_guard.sh). No systemd.

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

_pthDat="/var/log/boa/container_guard"
_STAMP="${_pthDat}/.last_run"
_STATE="${_pthDat}/state"
_SEEN="${_pthDat}/reported"
_FOUND="${_pthDat}/found"
_MAILED="${_pthDat}/.mailed"
_UNREAD="${_pthDat}/.unread"
_CONT_STATE="${_pthDat}/containers"
_HEALED="${_pthDat}/healed"
_HEAL_PEND="${_pthDat}/heal.pending"
_MY_SEEN="${_pthDat}/.mysql_start"
_MY_PID="/run/mysqld/mysqld.pid"
_SWEEP="${_pthDat}/sweep"
_SWEPT="${_pthDat}/swept"
_READY_STAMP="/var/tmp/fpm/mysql.ready"
_pthOml="/var/log/boa/container_guard.incident.log"
_VK_CLI="/usr/bin/valkey-cli"
_VK_SOCK="/run/valkey/valkey.sock"
_VK_PASS="/root/.valkey.pass.txt"
# checks that make a report of each kind, and the longest gap in seconds
# between two checks that grow the same thrown-away row
_ROW=3
_ROW_REBUILT=6
_ROW_GAP=3600
# sites a run writes to the log and the mail lists, the rest counted
_MAX_SITES=50

_FORCE=NO
_STDOUT=NO
for _arg in "$@"; do
  case "${_arg}" in
    --force)  _FORCE=YES ;;
    --stdout) _STDOUT=YES ;;
    -h|--help) echo "Usage: container_guard.sh [--force] [--stdout]"; exit 0 ;;
    *) echo "Unknown argument: ${_arg}" >&2; exit 2 ;;
  esac
done

_say() { [[ "${_STDOUT}" = "YES" ]] && echo "$@"; }

_check_root() {
  if [[ "$(id -u)" -eq 0 ]]; then
    # shellcheck disable=SC1091
    [[ -e "/root/.barracuda.cnf" ]] && source /root/.barracuda.cnf
    chmod a+w /dev/null
  else
    echo "ERROR: This script should be run as a root user"
    exit 1
  fi
}
_check_root

# Run only on a fully installed system (same guard the sibling monitors use).
_rnp_installed() {
  local _n="/etc/boa/control/reset_no_new_password.pid"
  local _o="/var/log/boa/reset_no_new_password.pid"
  [[ -e "${_n}" ]] && return 0
  [[ -e "${_o}" ]] || return 1
  mkdir -p /etc/boa/control 2> /dev/null
  chmod 0755 /etc/boa /etc/boa/control 2> /dev/null
  { cp "${_o}" "${_n}.$$" && chmod 0644 "${_n}.$$" \
    && mv -f "${_n}.$$" "${_n}"; } 2> /dev/null || rm -f "${_n}.$$" 2> /dev/null
  return 0
}
_rnp_installed || exit 0

# Opt-out: fully off when the operator says so (unset means ON).
[[ "${_USE_CONTAINER_GUARD}" = "NO" ]] && exit 0

# A replication standby and a finalized PX0 proxy serve no site.
[[ -e "/root/.standby.cnf" ]] && exit 0
[[ -e "/root/.proxy.cnf" ]] && exit 0

# Major system transition in flight: stand down.
for _rt in excalibur daedalus chimaera beowulf; do
  [[ -e "/root/.run-to-${_rt}.cnf" ]] && exit 0
done

[[ -x "${_VK_CLI}" ]] || exit 0

###
### Atomic lock/unlock to prevent TOCTOU race
###
_manage_single_lock() {
  _SELF_NAME="${_SELF_NAME:-$(basename "$0")}"
  for _L in "/opt/local/bin/lock.inc" "/opt/local/lib/lock.inc"; do
    # shellcheck disable=SC1090 # one of the two fixed lock.inc paths
    [[ -r "${_L}" ]] && . "${_L}" && break
  done
  if [[ -n "${_SINGLE_INSTANCE_LIB_VER:-}" ]] && command -v _single_instance_lock >/dev/null 2>&1; then
    _single_instance_lock
  else
    _SCRIPT=$(basename "$0")
    _CNT=$(pgrep -u root -U root -fc "(^|(^| )[^ ]*bash )[^ ]*/${_SCRIPT//./\\.}( |$)")
    if (( _CNT > 2 )); then
      echo "Too many ${_SCRIPT} running $(date) (count=${_CNT})" >> /var/log/boa/too.many.log
      exit 0
    fi
  fi
}
_manage_single_lock

mkdir -p "${_pthDat}"
chmod 0700 "${_pthDat}"

# The database answers: any reply counts, a refusal included, as BOA's
# database watchdog reads it.
_mysql_answers() {
  case "$(timeout 5 mysqladmin -u root --connect-timeout=2 ping 2>&1)" in
    *"is alive"*|*"denied"*|*"Too many connections"*|*"max_user_connections"*) return 0 ;;
  esac
  return 1
}

# The time (epoch, milliseconds) the server started at pid file time $1 was
# ready: its "ready for connections" line in the error log, written then or
# later, or else the pid file's own time, which comes tens of ms before it.
_mysql_ready() {
  local _pid="$1" _log _ts _t=""
  _log="$(timeout 5 mysql -NBe 'SELECT @@GLOBAL.log_error' 2> /dev/null)"
  [[ "${_log}" = /* ]] || _log="/var/log/mysql/error.log"
  if [[ -r "${_log}" ]] && [[ ! -L "${_log}" ]]; then
    while read -r _ts _; do
      _ts="$(date -d "${_ts}" +%s.%3N 2> /dev/null)"
      [[ "${_ts}" =~ ^[0-9]+\.[0-9]+$ ]] || continue
      if awk -v a="${_ts}" -v b="${_pid}" 'BEGIN { exit !(a + 0 >= b - 1) }'; then
        _t="${_ts}"
      fi
    done < <(tail -n 20000 "${_log}" 2> /dev/null | grep -F 'ready for connections' | tail -n 3)
  fi
  echo "${_t:-${_pid}}"
}

# Stamps the ready moment $1 (epoch) for the sites' PHP
# (global-container-d8.php), unless the stamp already says this start or a
# later one: BOA's mysql init script writes it when the server answers, and a
# start it did not make (a package's own script, a server started by hand)
# is stamped here, later, with the time the server was ready, so a request
# still running then that began before it opens its site's window as it
# ends. Root's own file in root's sticky /var/tmp/fpm, its time the moment,
# made under a new name and renamed over the old one.
_stamp_ready() {
  local _at="$1" _m _t
  [[ "${_at}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 1
  [[ -d /var/tmp/fpm ]] && [[ ! -L /var/tmp/fpm ]] \
    && [[ "$(stat -c %u /var/tmp/fpm 2> /dev/null)" = "0" ]] || return 1
  _m="$(stat -c '%u %Y' "${_READY_STAMP}" 2> /dev/null)"
  if [[ -f "${_READY_STAMP}" ]] && [[ ! -L "${_READY_STAMP}" ]] && [[ "${_m%% *}" = "0" ]] \
    && [[ "${_m##* }" =~ ^[0-9]+$ ]] && (( ${_m##* } >= ${_at%%.*} )); then
    return 0
  fi
  _t="$(mktemp /var/tmp/fpm/.mysql.ready.XXXXXXXXXX 2> /dev/null)" || return 1
  if echo "${_at}" > "${_t}" && chmod 0644 "${_t}" && touch -d "@${_at}" "${_t}" \
    && mv -f "${_t}" "${_READY_STAMP}"; then
    _say "STAMP ready=${_at}"
    return 0
  fi
  rm -f "${_t}"
  return 1
}

# A database start the checks have not yet seen: its pid file's time, kept
# once the check after it has run. The first check of all only records it.
_myStart=""
_myPid="$(stat -c %Y "${_MY_PID}" 2> /dev/null)"
if [[ "${_myPid}" =~ ^[0-9]+$ ]]; then
  if [[ ! -s "${_MY_SEEN}" ]]; then
    echo "${_myPid}" > "${_MY_SEEN}"
  elif [[ "$(cat "${_MY_SEEN}" 2> /dev/null)" != "${_myPid}" ]]; then
    _myStart="${_myPid}"
  fi
fi
# Its check runs once the server answers and ten seconds have passed since it
# was ready, so every entry those seconds wrote is there to read: a check
# started sooner waits for them, so the heal does not slip to the next minute.
_myReady=""
if [[ -n "${_myStart}" ]] && _mysql_answers; then
  _myReady="$(_mysql_ready "${_myStart}")"
  _myWait="$(awk -v r="${_myReady}" -v n="$(date +%s.%N)" 'BEGIN {
    w = r + 11 - n; if (w <= 0) print 0; else if (w <= 12) printf "%d", w + 1; else print "x" }')"
  if [[ "${_myWait}" =~ ^[0-9]+$ ]]; then
    (( _myWait > 0 )) && sleep "${_myWait}"
  else
    _myReady=""
  fi
fi

# A start is stamped for the sites' PHP when BOA's mysql init script did
# not stamp it, and kept for its sweep (below).
if [[ -n "${_myReady}" ]]; then
  _stamp_ready "${_myReady}"
  touch "${_SWEEP}"
  chmod 0600 "${_SWEEP}" 2> /dev/null
  grep -qxF "${_myReady}" "${_SWEEP}" || echo "${_myReady}" >> "${_SWEEP}"
fi

# Every ten minutes, unless --force or a database start is due: the reads
# must be minutes apart, and each one scans the whole cache. minute.sh starts
# us on the first pass of each minute, and the half minute keeps a start a
# second early or late from moving the run by a minute. While a start's
# sweep is kept, the checks between run the sweep alone.
_LIGHT=NO
if [[ "${_FORCE}" != "YES" ]] && [[ -z "${_myReady}" ]] && [[ -e "${_STAMP}" ]] \
  && [[ -z "$(find "${_STAMP}" -mmin +9.5 2> /dev/null)" ]]; then
  [[ -s "${_SWEEP}" ]] || exit 0
  _LIGHT=YES
fi
[[ "${_LIGHT}" = "YES" ]] || touch "${_STAMP}"

renice 19 -p $$ &> /dev/null
command -v ionice > /dev/null 2>&1 && ionice -c3 -p $$ &> /dev/null

###
### Load + normalize _INCIDENT_REPORT
###
###   OFF  == Total silence, no email alerts
###   ALL  == Very noisy, good for debugging
###   MINI == Only the most important alerts (default)
###   CRIT == Only critical if _lvl=ALERT
###
_normalize_incident_report() {
  : "${_INCIDENT_REPORT:=MINI}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT^^}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT//[^A-Z]/}"
  case "${_INCIDENT_REPORT}" in
    NO)   _INCIDENT_REPORT="OFF"  ;;
    YES)  _INCIDENT_REPORT="MINI" ;;
    OFF|ALL|MINI|CRIT) : ;;
    *)    _INCIDENT_REPORT="MINI" ;;
  esac
}
_normalize_incident_report
_IR0="${_INCIDENT_REPORT}"

# How the alert goes out now: "off" (no address, the level keeps it out, or
# a box lock.inc never mails from), "held" (a fresh boot, a BOA pass or the
# ratelimit holds it back) or "send". Asked only when there is something to
# send, since a "send" answer takes the ratelimit slot. The mail goes once a
# day, so a held try and the mail that follows it are the same alert: the
# subject carries no count of held tries.
_mail_way() {
  local _rlKey="${1:-container-guard}"
  _MAIL_WAY=send
  if [[ -z "${_MY_EMAIL}" ]]; then
    _MAIL_WAY=off
    return
  fi
  # A site paying a container build on every request is heard at the
  # default level (MINI); this watchdog has no ALERT tier of its own.
  case "${_INCIDENT_REPORT}" in
    OFF|CRIT) _MAIL_WAY=off; return ;;
  esac
  # The grace check also fails for good on a box without csf or without the
  # Master's alias: no alert ever goes out there.
  if command -v _check_uptime_grace_period >/dev/null 2>&1 \
    && ! _check_uptime_grace_period >/dev/null; then
    if [[ ! -x "/usr/sbin/csf" ]] \
      || [[ ! -e "/var/aegir/.drush/hm.alias.drushrc.php" ]]; then
      _MAIL_WAY=off
    else
      _MAIL_WAY=held
    fi
    return
  fi
  if command -v _incident_email_ratelimit >/dev/null 2>&1; then
    if ! _incident_email_ratelimit "${_rlKey}"; then
      _MAIL_WAY=held
      return
    fi
  fi
}

# Valkey over its socket, or the default port when the box has no socket
# (a box whose Valkey listens on another address is not read); the password
# through the environment, never on the command line.
_VK=("${_VK_CLI}")
if [[ -S "${_VK_SOCK}" ]]; then
  _VK=("${_VK_CLI}" -s "${_VK_SOCK}")
fi
# The sites' databases: 8, and where each account has a Valkey login of its
# own (valkeyacct), each account's database.
_VK_DBS="8"
if [[ -e "/data/conf/valkey/acct/armed" ]] && [[ -r "/root/.valkey.acct/logins" ]]; then
  _VK_DBS="8 $(awk '$2 ~ /^[1-9][0-9]*$/ { print $2 }' /root/.valkey.acct/logins | sort -nu | tr '\n' ' ')"
fi
if [[ -r "${_VK_PASS}" ]]; then
  REDISCLI_AUTH="$(head -n 1 "${_VK_PASS}" 2> /dev/null | tr -d '\r\n')"
  export REDISCLI_AUTH
fi

_KEYS="${_pthDat}/.keys"
_CMDS="${_pthDat}/.cmds"
_REPL="${_pthDat}/.replies"
_NAMES="${_pthDat}/.names"
_CONT="${_pthDat}/.cont"
_ENT="${_pthDat}/.ent"
_READER="${_pthDat}/.read.php"
_cleanup() {
  rm -f "${_KEYS}" "${_CMDS}" "${_REPL}" "${_NAMES}" "${_STATE}.new" "${_SEEN}.new" "${_FOUND}.new" \
    "${_KEYS}.db" "${_REPL}.db" "${_CONT}" "${_CONT}.new" "${_CONT}.read" "${_ENT}" "${_ENT}.k" \
    "${_ENT}.r" "${_READER}" "${_CONT_STATE}.new" "${_HEALED}.new" "${_pthDat}/.cand" \
    "${_SWEEP}.new" "${_SWEPT}.new"
}
trap _cleanup EXIT

###
### The heal: containers with no modules, and the sites a database start caught
###

# The flag folder of a cache database's sites, as their requests choose it
# (global-if-valkey.inc): the account's own where each account has a login,
# the shared one where none has. Database 8 on a box with logins, and an
# account's database on one without, are read by no site's request. The
# folder must be root's own directory inside root's sticky /var/tmp/fpm, or
# requests use the fallback folder, and so does the heal.
_flag_dir() {
  local _db="$1" _sub="valkey" _a
  if [[ -e "/data/conf/valkey/acct/armed" ]]; then
    [[ "${_db}" != "8" ]] || return 1
    _a="$(awk -v d="${_db}" '$2 == d && $1 ~ /^[A-Za-z0-9._-]+$/ { print $1; exit }' \
      /root/.valkey.acct/logins 2> /dev/null)"
    [[ -n "${_a}" ]] || return 1
    _sub="valkey.${_a}"
  elif [[ "${_db}" != "8" ]]; then
    return 1
  fi
  if [[ -d /var/tmp/fpm ]] && [[ ! -L /var/tmp/fpm ]] \
    && [[ "$(stat -c '%u %A' /var/tmp/fpm 2> /dev/null)" =~ ^0\ d........[tT]$ ]] \
    && [[ -d "/var/tmp/fpm/${_sub}" ]] && [[ ! -L "/var/tmp/fpm/${_sub}" ]] \
    && [[ "$(stat -c %u "/var/tmp/fpm/${_sub}" 2> /dev/null)" = "0" ]]; then
    echo "/var/tmp/fpm/${_sub}"
  else
    echo "/data/conf/arch"
  fi
}

# Opens a window of the site's scope in the folder, the way a request opens
# one (global-if-valkey.inc): one new id in win.<scope>.open and in
# .selective, each written to a new file of a random name (never one that
# exists) and renamed over the old one.
_open_window() {
  local _scope="$1" _dir="$2" _id _k _t
  [[ "${_scope}" =~ ^[0-9a-f]{32}$ ]] || return 1
  [[ -d "${_dir}" ]] && [[ ! -L "${_dir}" ]] || return 1
  _id="$(date +%s.%6N)-$(head -c 32 /dev/urandom | md5sum | cut -c1-32)"
  [[ "${_id}" =~ ^[0-9]{9,11}\.[0-9]{6}-[0-9a-f]{32}$ ]] || return 1
  for _k in open selective; do
    _t="${_dir}/win.${_scope}.${_k}.$(head -c 32 /dev/urandom | md5sum | cut -c1-32)"
    if ! ( umask 022; set -o noclobber; printf '%s\n' "${_id}" > "${_t}" ) 2> /dev/null \
      || ! mv -f "${_t}" "${_dir}/win.${_scope}.${_k}" 2> /dev/null; then
      rm -f "${_t}" 2> /dev/null
      return 1
    fi
  done
  return 0
}

# Whether a window file of uid $2 in flag folder $1 speaks for it, as the
# sites' requests judge one (global-if-valkey.inc): in an account's own
# folder (valkey.<account>) only root's, or one of the account's own users',
# as root lists them in the folder's owners file (the account's name, then
# the uids); in the shared folder any.
_win_owner_ok() {
  local _dir="$1" _uid="$2" _o
  [[ "${_dir##*/}" == valkey.* ]] || return 0
  [[ "${_uid}" = "0" ]] && return 0
  _o="${_dir}/owners"
  [[ -f "${_o}" ]] && [[ ! -L "${_o}" ]] && [[ "$(stat -c %u "${_o}" 2> /dev/null)" = "0" ]] || return 1
  LC_ALL=C awk -v a="${_dir##*/valkey.}" -v u="${_uid}" '
    NR == 1 && $1 != a { bad = 1; exit }
    { for (i = (NR == 1 ? 2 : 1); i <= NF; i++) if ($i == u) f = 1 }
    END { exit (bad || !f) }' "${_o}" 2> /dev/null
}

# The vhost names of every account, for a key that names no site: the
# prefix starts with md5 of the name without www.
_names_build() {
  local _v _n _a
  for _v in /data/disk/*/config/server_master/nginx/vhost.d/*; do
    [[ -f "${_v}" ]] || continue
    _n="${_v##*/}"
    [[ "${_n}" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || continue
    _a="${_v#/data/disk/}"
    printf '%s %s %s\n' "$(printf '%s' "${_n#www.}" | md5sum | cut -c1-32)" "${_n}" "${_a%%/*}"
  done > "${_NAMES}" 2> /dev/null
}

# The longest request the pools of account $1 allow, in seconds, or of every
# pool when $1 is empty: the largest request_terminate_timeout (else
# max_execution_time) its pools of any PHP version set, at most an hour; 0
# when none says one.
_pool_limit() {
  local _f _v _max=0
  for _f in /opt/php*/etc/pool.d/*.conf; do
    [[ -f "${_f}" ]] || continue
    [[ -z "$1" ]] || [[ "${_f##*/}" == "$1".* ]] || continue
    _v="$(LC_ALL=C awk '
      function secs(v,   n, u) {
        gsub(/[ \t";]/, "", v)
        if (v !~ /^[0-9]+[smhd]?$/) return 0
        n = v + 0
        u = substr(v, length(v))
        if (u == "m") n *= 60
        else if (u == "h") n *= 3600
        else if (u == "d") n *= 86400
        return n
      }
      /^[ \t]*request_terminate_timeout[ \t]*=/ { sub(/^[^=]*=/, ""); r = secs($0) }
      /^[ \t]*php_(admin_)?value\[max_execution_time\][ \t]*=/ { sub(/^[^=]*=/, ""); m = secs($0) }
      END { if (r > 0) print r; else print m + 0 }' "${_f}" 2> /dev/null)"
    [[ "${_v}" =~ ^[0-9]+$ ]] && (( _v > _max )) && _max="${_v}"
  done
  (( _max <= 3600 )) || _max=3600
  echo "${_max}"
}

# The sweep. After a database start, once every request that was running
# when it began has ended, each site whose window was opened since the start
# is cleared once more: such a window was opened by a request that ran across
# the start, as it ended (global-container-d8.php), by a request that
# refused a container with no modules, or by a heal of this check, and
# requests that read the site's bad entries before that window was recovered
# may have written entries built from them after it. A site's time is the
# start plus the longest request its account's pools allow (all pools' for a
# site of no known account) plus ten seconds; each site is cleared once per
# start, and a start is kept until the time of its slowest pools has passed.
# With "wait", a site time due within the next 55 seconds is waited for.
_sweep_run() {
  local _r _rs _due _tmax _now2 _d _f _scope _id _ws _a _s _t _next _lim _uid _seen
  local -A _lims=()
  [[ -s "${_SWEEP}" ]] || return 0
  touch "${_SWEPT}"
  chmod 0600 "${_SWEPT}" 2> /dev/null
  _tmax="$(_pool_limit "")"
  (( _tmax > 0 )) || _tmax=180
  _now2="$(date +%s)"
  if [[ "$1" = "wait" ]]; then
    _next=""
    _seen=" "
    for _f in /opt/php*/etc/pool.d/*.conf; do
      [[ -f "${_f}" ]] || continue
      _a="${_f##*/}"
      _a="${_a%%.*}"
      [[ "${_seen}" == *" ${_a} "* ]] && continue
      _seen="${_seen}${_a} "
      _lim="$(_pool_limit "${_a}")"
      (( _lim > 0 && _lim <= _tmax )) || _lim="${_tmax}"
      _lims[${_a}]="${_lim}"
    done
    while read -r _r; do
      [[ "${_r}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || continue
      for _lim in "${_lims[@]}" "${_tmax}"; do
        _due=$(( ${_r%%.*} + _lim + 10 ))
        if (( _due > _now2 )) && { [[ -z "${_next}" ]] || (( _due < _next )); }; then
          _next="${_due}"
        fi
      done
    done < "${_SWEEP}"
    if [[ -n "${_next}" ]] && (( _next - _now2 <= 55 )); then
      _say "SWEEP waits $(( _next - _now2 ))s"
      sleep "$(( _next - _now2 ))"
      _now2="$(date +%s)"
    fi
  fi
  [[ -s "${_NAMES}" ]] || _names_build
  : > "${_SWEEP}.new"
  while read -r _r; do
    [[ "${_r}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || continue
    _rs="${_r%%.*}"
    for _d in /var/tmp/fpm/valkey /var/tmp/fpm/valkey.*; do
      [[ -d "${_d}" ]] && [[ ! -L "${_d}" ]] && [[ "$(stat -c %u "${_d}" 2> /dev/null)" = "0" ]] || continue
      for _f in "${_d}"/win.*.open; do
        _scope="${_f##*/win.}"
        _scope="${_scope%.open}"
        [[ "${_scope}" =~ ^[0-9a-f]{32}$ ]] || continue
        [[ -f "${_f}" ]] && [[ ! -L "${_f}" ]] || continue
        _uid="$(stat -c %u "${_f}" 2> /dev/null)"
        _win_owner_ok "${_d}" "${_uid}" || continue
        _id="$(head -c 64 "${_f}" 2> /dev/null | head -n 1)"
        [[ "${_id}" =~ ^([0-9]{9,11})\.[0-9]{6}-[0-9a-f]{32}$ ]] || continue
        _ws="${BASH_REMATCH[1]}"
        (( _ws >= _rs - 1 )) || continue
        LC_ALL=C awk -v r="${_r}" -v d="${_d}" -v s="${_scope}" \
          '$1 == r && $2 == d && $3 == s { f = 1 } END { exit !f }' "${_SWEPT}" && continue
        _s="$(awk -v h="${_scope}" '$1 == h { print $2; exit }' "${_NAMES}" 2> /dev/null)"
        _a="$(awk -v h="${_scope}" '$1 == h { print $3; exit }' "${_NAMES}" 2> /dev/null)"
        [[ "${_d##*/}" == valkey.* ]] && _a="${_d##*/valkey.}"
        _s="${_s:-unknown}"
        _a="${_a:-unknown}"
        if [[ -z "${_lims[${_a}]}" ]]; then
          _lim="$(_pool_limit "${_a}")"
          (( _lim > 0 && _lim <= _tmax )) || _lim="${_tmax}"
          [[ "${_a}" != "unknown" ]] || _lim="${_tmax}"
          _lims[${_a}]="${_lim}"
        fi
        _t="${_lims[${_a}]}"
        _due=$(( _rs + _t + 10 ))
        (( _now2 >= _due )) || continue
        printf '%s %s %s %s\n' "${_r}" "${_d}" "${_scope}" "${_now2}" >> "${_SWEPT}"
        if _open_window "${_scope}" "${_d}"; then
          _say "SWEEP prefix=${_scope}_ site=${_s} account=${_a} window=${_id} folder=${_d}"
          _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_scope}_) had its outage window opened at $(date -d "@${_ws}" '+%F %T' 2> /dev/null), after the database start at $(date -d "@${_rs}" '+%F %T' 2> /dev/null): cleared once more, now that every request running at that start has ended (its pools allow ${_t} s)")
          _healItems+=("  ${_s} (account ${_a}): cleared once more after the database start at $(date -d "@${_rs}" '+%F %T' 2> /dev/null)")
        else
          _say "SWEEP failed prefix=${_scope}_ site=${_s} folder=${_d}"
          _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_scope}_) was due to be cleared once more after the database start at $(date -d "@${_rs}" '+%F %T' 2> /dev/null), but its outage window could not be opened in ${_d}")
          _healItems+=("  ${_s} (account ${_a}): due to be cleared once more after the database start, but its outage window could not be opened")
        fi
      done
    done
    if (( _now2 < _rs + _tmax + 10 )) && (( _now2 - _rs < 86400 )); then
      echo "${_r}" >> "${_SWEEP}.new"
    fi
  done < "${_SWEEP}"
  mv -f "${_SWEEP}.new" "${_SWEEP}"
  chmod 0600 "${_SWEEP}" 2> /dev/null
  awk -v k="$(( _now2 - 86400 ))" '$4 >= k' "${_SWEPT}" > "${_SWEPT}.new" \
    && mv -f "${_SWEPT}.new" "${_SWEPT}"
}

_heal_mail_body() {
  echo "BOA cleared the Drupal cache of these sites of ${_hName} in Valkey, so"
  echo "each one's next request compiles its service container again:"
  echo
  cat "${_HEAL_PEND}"
  echo
  echo "Why: a Drupal 8+ request whose kernel read its module list while the"
  echo "database did not answer (a database restart, the first seconds after a"
  echo "boot) compiles a service container with no modules, and when the"
  echo "database answers again before that compile ends, the container is saved."
  echo "Every later request of the site loads it and fails (500, or 404 on every"
  echo "page), and what those requests cache under it keeps the site failing even"
  echo "after a full container replaces it. BOA's settings no longer save such a"
  echo "container; this check heals one saved anyway, and after each database"
  echo "start it also clears the sites whose container or entity types were"
  echo "written within ten seconds of the database being ready (a healthy site"
  echo "only rebuilds its caches). Once every request that was running at that"
  echo "start has ended, each site whose cache window was opened since the start"
  echo "is cleared once more: a request that read what was cached before that"
  echo "window was recovered may have written what it built from it after."
  echo
  echo "Nothing else was changed: no service was restarted and no other site's"
  echo "cache was touched. A site listed as found again within an hour of its"
  echo "heal was not healed again: look at its database and its own code. Each"
  echo "site's line is also in ${_pthOml}."
}

# The heal's lines and its mail: every heal not mailed yet, at the MINI and
# ALL levels, held back by a fresh boot, a BOA pass or the cooldown, and
# tried again at the next check. The level is the one this run started with:
# the grace check turns it off for the rest of a run it holds.
_heal_finish() {
  local _l _nHeal
  touch "${_HEALED}" "${_HEAL_PEND}"
  chmod 0600 "${_HEALED}" "${_HEAL_PEND}" 2> /dev/null
  for _l in "${_healLines[@]}"; do
    echo "${_l}" >> "${_pthOml}"
  done
  if [[ "${#_healItems[@]}" -gt 0 ]]; then
    printf '%s\n' "${_healItems[@]}" >> "${_HEAL_PEND}"
    tail -n 200 "${_HEAL_PEND}" > "${_HEAL_PEND}.new" && mv -f "${_HEAL_PEND}.new" "${_HEAL_PEND}"
  fi
  awk -v k="$(( $(date +%s) - 86400 ))" '$3 >= k' "${_HEALED}" > "${_HEALED}.new" \
    && mv -f "${_HEALED}.new" "${_HEALED}"
  _healMailed="NO"
  if [[ -s "${_HEAL_PEND}" ]]; then
    _INCIDENT_REPORT="${_IR0}"
    _mail_way container-heal
    case "${_MAIL_WAY}" in
      held)
        _healMailed="HELD"
        ;;
      off)
        : > "${_HEAL_PEND}"
        ;;
      send)
        _hName="$(tr -d '\n' 2> /dev/null < /etc/hostname)"
        [[ -n "${_hName}" ]] || _hName="$(hostname -f 2> /dev/null)"
        _nHeal="$(wc -l < "${_HEAL_PEND}")"
        echo "Sending Incident Report Email on $(date)" >> "${_pthOml}"
        if _heal_mail_body | s-nail -s "Incident Report: Drupal site cache healed on ${_nHeal} site(s) on ${_hName} at $(date)" ${_MY_EMAIL}; then
          _healMailed="YES"
          : > "${_HEAL_PEND}"
        else
          _healMailed="FAILED"
          echo "$(date) INFO: the heal alert mail failed; the next check tries again" >> "${_pthOml}"
        fi
        ;;
    esac
  fi
}

# Between the full checks a kept sweep runs alone.
_healLines=()
_healItems=()
if [[ "${_LIGHT}" = "YES" ]]; then
  _sweep_run wait
  _heal_finish
  [[ "${#_healLines[@]}" -eq 0 ]] || echo >> "${_pthOml}"
  _say "DONE sweep healed=${#_healLines[@]} healmail=${_healMailed}"
  exit 0
fi

# A scan or read Valkey did not answer leaves the state as it was: a missing
# answer is no evidence. It is said once a day in the incident log, so a box
# the check cannot read never looks like a box with nothing to report.
_unread() {
  local _today
  _say "NOREAD $1"
  _today="$(date +%F)"
  if [[ "$(cat "${_UNREAD}" 2> /dev/null)" != "${_today}" ]]; then
    echo "${_today}" > "${_UNREAD}"
    echo "$(date) INFO: container_guard could not read Valkey ($1); no site was judged" >> "${_pthOml}"
  fi
  exit 0
}

# The keys read, in one order for the reads and the judgement: a container
# (C) or a bin's stamp (S), each under a prefix of letters, digits and
# underscores only, as the Redis module writes them (the pattern also meets
# other bins' entries whose id holds ":container:"). A key holding a single
# quote or a backslash is left out: it is sent single-quoted, which escapes
# nothing (container keys carry PHP-serialized paths, so double quotes are
# common and need no escape). Octal escapes only: the box's awk is mawk.
_KEYS_AWK='
function kind(k,   i) {
  i = index(k, ":container:")
  if (i < 2 || substr(k, 1, i - 1) !~ /^[A-Za-z0-9_]+$/) return ""
  if (index(k, "\047") || index(k, "\\")) return ""
  if (substr(k, i) == ":container:_redis_last_delete_all") return "S"
  if (substr(k, i, 29) == ":container:service_container:") return "C"
  return ""
}'

# One read per key, sent down one connection: HGET created for a container,
# GET for a stamp. In CSV each reply is one line whatever it holds (a value
# with a newline is escaped, a missing key is NULL, an error reads ERROR,...),
# cut to 80 characters, since no timestamp is longer, so the reply file and
# the judgement stay small whatever a key holds. Reads that fail come back as
# fewer lines (a lost connection writes to stderr and still exits 0) or as
# errors from the server itself (no password, loading, no free client):
# either way nothing is judged. A WRONGTYPE error belongs to one key and only
# that key is left out. Each database's keys and replies are added to the
# run's, in one order, and each container's database, key and time to the
# list the heal below reads.
: > "${_KEYS}"
: > "${_REPL}"
: > "${_CONT}"
for _vkDb in ${_VK_DBS}; do
  if ! timeout 300 "${_VK[@]}" -n "${_vkDb}" --scan --pattern '*:container:*' --count 1000 > "${_KEYS}.db" 2> /dev/null; then
    _unread "the scan failed"
  fi
  LC_ALL=C awk "${_KEYS_AWK}"'
    { t = kind($0) }
    t == "C" { print "HGET \047" $0 "\047 created" }
    t == "S" { print "GET \047" $0 "\047" }' "${_KEYS}.db" > "${_CMDS}"
  if [[ -s "${_CMDS}" ]]; then
    timeout 300 "${_VK[@]}" -n "${_vkDb}" --csv 2> /dev/null < "${_CMDS}" | cut -c1-80 > "${_REPL}.db"
    _rd=("${PIPESTATUS[@]}")
    if [[ "${_rd[0]}" -ne 0 ]] || [[ "${_rd[1]}" -ne 0 ]]; then
      _unread "the reads ended with status ${_rd[0]}"
    fi
    _nRepl=$(( $(wc -l < "${_REPL}.db") ))
    _nCmds=$(( $(wc -l < "${_CMDS}") ))
    if [[ "${_nRepl}" -ne "${_nCmds}" ]]; then
      _unread "${_nRepl} replies to ${_nCmds} reads"
    fi
    if grep '^ERROR,' "${_REPL}.db" | grep -qv '^ERROR,"WRONGTYPE '; then
      _unread "the server answered $(grep '^ERROR,' "${_REPL}.db" | grep -v '^ERROR,"WRONGTYPE ' | head -n 1 | tr -cd '[:print:]' | cut -c1-60)"
    fi
    cat "${_REPL}.db" >> "${_REPL}"
    LC_ALL=C awk -v db="${_vkDb}" -v rf="${_REPL}.db" "${_KEYS_AWK}"'
      { t = kind($0) }
      t == "" { next }
      { if ((getline v < rf) <= 0) v = "" }
      t == "C" && index($0, "\t") == 0 && v ~ /^"[0-9]+(\.[0-9]+)?"$/ { print db "\t" $0 "\t" substr(v, 2, length(v) - 2) }' \
      "${_KEYS}.db" >> "${_CONT}"
  fi
  cat "${_KEYS}.db" >> "${_KEYS}"
done

_names_build

_NOW="$(date +%s)"
touch "${_STATE}" "${_SEEN}" "${_FOUND}"
chmod 0600 "${_STATE}" "${_SEEN}" "${_FOUND}" 2> /dev/null

# The judgement, per prefix with a stamp: the newest container time (C), the
# stamp (S), and from the last check its C and S, the thrown-away row (n),
# the rebuilt row (m), when the watch began (f, 0 for none) and when n last
# grew (lg). A check where both moved grows n when S is the newer and m when
# C is, and keeps the other row: a check can land inside one request, between
# its wipe and its rebuild or between a rebuild and the next wipe, and a
# site fixed since shows C the newer once. S the newer with nothing moved
# keeps n (nobody visited) and ends m; C the newer with nothing moved ends
# both. n ends when it has not grown for _ROW_GAP seconds. A prefix is
# thrown away while n is at _ROW and S the newer, and rebuilt at a check
# that grows m to _ROW_REBUILT or past it. State lines: S prefix C S n first
# last site account m. Report lines: R (thrown away), B (rebuilt) or W
# (watched) prefix rows first site account.
_out="$(LC_ALL=C awk -v now="${_NOW}" -v row="${_ROW}" -v rowb="${_ROW_REBUILT}" \
  -v gap="${_ROW_GAP}" -v nf="${_NAMES}" -v sf="${_STATE}" -v rf="${_REPL}" "${_KEYS_AWK}"'
function num(v) {
  if (v !~ /^"[0-9]+(\.[0-9]+)?"$/) return ""
  return substr(v, 2, length(v) - 2)
}
BEGIN {
  while ((getline l < nf) > 0) {
    split(l, w, " ")
    if (w[1] != "" && !(w[1] in nm)) { nm[w[1]] = w[2]; na[w[1]] = w[3] }
  }
  close(nf)
  while ((getline l < sf) > 0) {
    split(l, w, " ")
    if (w[1] == "") continue
    pc[w[1]] = w[2]; ps[w[1]] = w[3]; pn[w[1]] = w[4]; pf[w[1]] = w[5]; pl[w[1]] = w[6]; pm[w[1]] = w[9]
  }
  close(sf)
}
{
  t = kind($0)
  if (t == "") next
  if ((getline v < rf) <= 0) v = ""
  v = num(v)
  k = $0
  p = substr(k, 1, index(k, ":container:") - 1)
  if (t == "S") { if (v != "") st[p] = v; next }
  if (v == "") next
  if (!(p in cc) || v + 0 > cc[p] + 0) {
    cc[p] = v
    s = ""; a = ""
    if (match(k, /\/sites\/[A-Za-z0-9][A-Za-z0-9._-]*\/services\.yml/)) s = substr(k, RSTART + 7, RLENGTH - 20)
    if (s == "default" || s == "all") s = ""
    if (s == "" && match(k, /[:.]sites\/[A-Za-z0-9][A-Za-z0-9._-]*:/)) s = substr(k, RSTART + 7, RLENGTH - 8)
    if (s == "default" || s == "all") s = ""
    if (match(k, /\/data\/disk\/[A-Za-z0-9._-]+\//)) a = substr(k, RSTART + 11, RLENGTH - 12)
    site[p] = s; acct[p] = a
  }
}
END {
  for (p in cc) {
    if (!(p in st)) continue
    s = site[p]; a = acct[p]
    h = substr(p, 1, 32)
    if (s == "" && (h in nm)) s = nm[h]
    if (a == "" && (h in na)) a = na[h]
    if (s == "") s = "-"
    if (a == "") a = "-"
    c = cc[p]; d = st[p]
    x = (d + 0 > c + 0)
    had = (p in pc)
    moved = (had && pc[p] != c && ps[p] != d)
    if (had) { n = pn[p] + 0; m = pm[p] + 0; f = pf[p] + 0; lg = pl[p] + 0 }
    else { n = 0; m = 0; f = 0; lg = 0 }
    if (n > 0 && now - lg > gap) { n = 0; if (m == 0) f = 0 }
    if (moved) {
      if (x) { n++; lg = now }
      else m++
    }
    else if (x) m = 0
    else { n = 0; m = 0 }
    if (n == 0 && m == 0 && !x) f = 0
    else if (f == 0) f = now
    printf "S %s %s %s %d %.0f %.0f %s %s %d\n", p, c, d, n, f, lg, s, a, m
    if (x && n >= row) printf "R %s %d %.0f %s %s\n", p, n, f, s, a
    else if (moved && !x && m >= rowb) printf "B %s %d %.0f %s %s\n", p, m, f, s, a
    else if (f > 0) printf "W %s %d/%d %.0f %s %s\n", p, n, m, f, s, a
  }
}' "${_KEYS}")"
_awkRc=$?
if [[ "${_awkRc}" -ne 0 ]]; then
  _say "READERFAIL rc=${_awkRc}"
  exit 0
fi

grep '^S ' <<< "${_out}" | cut -d' ' -f2- > "${_STATE}.new"
mv -f "${_STATE}.new" "${_STATE}"
chmod 0600 "${_STATE}" 2> /dev/null

_today="$(date +%F)"
_nNow=0
_newLines=()
_more=0
while read -r _t _p _n _f _s _a; do
  [[ -n "${_p}" ]] || continue
  _since="$(date -d "@${_f}" '+%F %H:%M' 2> /dev/null)"
  case "${_t}" in
    W)
      _say "WATCH prefix=${_p} site=${_s} account=${_a} rows=${_n}"
      continue
      ;;
    R)
      _say "FAULTY prefix=${_p} site=${_s} account=${_a} kind=thrown-away row=${_n} since=${_since}"
      _what="wrote Drupal's service container and threw it away again at ${_n} checks since ${_since:-unknown}: its own code invalidates the container while it serves requests, so each request pays for a full container build"
      _item="  ${_s} (account ${_a}): since ${_since:-unknown}, thrown away after it was written at ${_n} checks"
      ;;
    B)
      _say "FAULTY prefix=${_p} site=${_s} account=${_a} kind=rebuilt row=${_n} since=${_since}"
      _what="threw Drupal's service container away and compiled it again at ${_n} checks since ${_since:-unknown}, with no quiet check between them: something rebuilds the container while the site serves requests (its own code on every request, or all caches cleared again and again from its admin pages), so requests pay for full container builds"
      _item="  ${_s} (account ${_a}): since ${_since:-unknown}, rebuilt at ${_n} checks with no quiet check between them"
      ;;
    *) continue ;;
  esac
  _nNow=$(( _nNow + 1 ))
  # the day's list for the mail: each site once, as first found that day
  if ! grep -q "^${_today}"$'\t'"${_p}"$'\t' "${_FOUND}"; then
    printf '%s\t%s\t%s\n' "${_today}" "${_p}" "${_item}" >> "${_FOUND}"
  fi
  # one log line a day per site; a site past the cap is named by a later check
  grep -qxF "${_today} ${_p}" "${_SEEN}" && continue
  if [[ "${#_newLines[@]}" -lt "${_MAX_SITES}" ]]; then
    echo "${_today} ${_p}" >> "${_SEEN}"
    _newLines+=("$(date) CONTAINER: ${_s} (account ${_a}, cache prefix ${_p}) ${_what}")
  else
    _more=$(( _more + 1 ))
  fi
done <<< "$(grep '^[RBW] ' <<< "${_out}" | sort -k5,5 -k2,2)"

for _l in "${_newLines[@]}"; do
  echo "${_l}" >> "${_pthOml}"
done
if [[ "${_more}" -gt 0 ]]; then
  echo "$(date) CONTAINER: and ${_more} more sites found by this check, not listed one by one (at most ${_MAX_SITES} a check)" >> "${_pthOml}"
fi

# keep a week of daily records
_keep="$(date -d '7 days ago' +%F 2> /dev/null)"
if [[ -n "${_keep}" ]] && [[ -s "${_SEEN}" ]]; then
  awk -v k="${_keep}" '$1 >= k' "${_SEEN}" > "${_SEEN}.new" \
    && mv -f "${_SEEN}.new" "${_SEEN}"
fi
if [[ -n "${_keep}" ]] && [[ -s "${_FOUND}" ]]; then
  awk -F'\t' -v k="${_keep}" '$1 >= k' "${_FOUND}" > "${_FOUND}.new" \
    && mv -f "${_FOUND}.new" "${_FOUND}"
fi

# The mail's list: every site found today so far and every site found since
# the last mail that went out (a "-" line marks each one), each once by its
# name and account (a migrated site can be found under its old and new
# prefixes); a site with no name is kept apart by its prefix.
_found=()
while IFS= read -r _l; do
  _found+=("${_l}")
done < <(awk -F'\t' -v d="${_today}" '
FNR == NR { if ($2 == "-") last = FNR; next }
$2 == "-" { next }
FNR > last || $1 == d {
  k = $3; sub(/:.*/, "", k)
  if (k ~ /^  - \(/) k = k " " $2
  if (!(k in s)) { s[k] = 1; print $3 }
}' "${_FOUND}" "${_FOUND}" 2> /dev/null)
_nFound=${#_found[@]}
_moreMail=0
if [[ "${_nFound}" -gt "${_MAX_SITES}" ]]; then
  _moreMail=$(( _nFound - _MAX_SITES ))
  _found=("${_found[@]:0:${_MAX_SITES}}")
fi

_mail_body() {
  echo "Drupal's service container is compiled again and again on these sites of"
  echo "${_hName}, request after request. Each such request pays for a full"
  echo "container build: on one observed store about 0.9 seconds a request, for"
  echo "days, with nothing else showing it."
  echo
  printf '%s\n' "${_found[@]}"
  [[ "${_moreMail}" -gt 0 ]] && echo "  and ${_moreMail} more, not listed here"
  echo
  echo "How it was seen: BOA keeps each Drupal 8+ site's compiled container in"
  echo "Valkey, and the Redis module stamps the container cache each time a"
  echo "site throws its container away. At the checks counted, about ten minutes"
  echo "apart, the site's container and that stamp had both been written again"
  echo "since the check before. \"Thrown away\": the stamp was the newer, so the"
  echo "site's code calls the kernel's invalidateContainer() while it serves"
  echo "requests and the next request compiles the container again. \"Rebuilt\":"
  echo "the container was the newer at six checks with no quiet check between"
  echo "them, so the container is thrown away and compiled again inside the site's"
  echo "requests: by its code on every request, or by someone clearing all caches"
  echo "from its admin pages again and again. A cache rebuild (drush cr, Flush all"
  echo "caches), a Verify, a Migrate or a Valkey restart, done once, never looks"
  echo "like this, and none of them fixes it. A site found since the last mail is"
  echo "listed here too, with the time it was first counted."
  echo
  echo "What to look for in the site's code: calls of invalidateContainer(),"
  echo "rebuildContainer() or drupal_flush_all_caches() that ordinary requests"
  echo "reach, most often in an event subscriber (kernel.request, kernel.terminate)"
  echo "of a custom module or of a local patch to a contributed one; and code that"
  echo "runs while the container is compiled (getSubscribedEvents(), a service"
  echo "provider) and reads another service, which fails there and can send a"
  echo "module down such a path."
  echo
  echo "This is a report only: BOA changed nothing on these sites. Each site's"
  echo "line is also in ${_pthOml}."
}

# The mail: once a day at most, the list above. A held one is tried again
# at the next check; a failed one waits for the next day and leaves its
# sites listed for it.
_mailed="NO"
if [[ "${_nFound}" -gt 0 ]] && [[ "$(cat "${_MAILED}" 2> /dev/null)" != "${_today}" ]]; then
  _mail_way
  case "${_MAIL_WAY}" in
    held)
      _mailed="HELD"
      if [[ "${#_newLines[@]}" -gt 0 ]]; then
        echo "$(date) INFO: alert for ${_nFound} site(s) held back (a fresh boot, a BOA pass or the cooldown); the next check tries again" >> "${_pthOml}"
      fi
      ;;
    off)
      echo "${_today}" > "${_MAILED}"
      printf '%s\t-\tSENT\n' "${_today}" >> "${_FOUND}"
      ;;
    send)
      _hName="$(tr -d '\n' 2> /dev/null < /etc/hostname)"
      [[ -n "${_hName}" ]] || _hName="$(hostname -f 2> /dev/null)"
      echo "${_today}" > "${_MAILED}"
      echo "Sending Incident Report Email on $(date)" >> "${_pthOml}"
      if _mail_body | s-nail -s "Incident Report: Drupal container rebuilt on every request on ${_nFound} site(s) on ${_hName} at $(date)" ${_MY_EMAIL}; then
        _mailed="YES"
        printf '%s\t-\tSENT\n' "${_today}" >> "${_FOUND}"
      else
        _mailed="FAILED"
        echo "$(date) INFO: the alert mail for ${_nFound} site(s) failed; the next day's check tries again" >> "${_pthOml}"
      fi
      ;;
  esac
fi
# A PHP with phpredis, for the reader.
_reader_bin() {
  local _p
  for _p in /opt/php84/bin/php /opt/php83/bin/php /opt/php85/bin/php /opt/php86/bin/php \
    /opt/php82/bin/php /opt/php81/bin/php /opt/php74/bin/php; do
    if [[ -x "${_p}" ]] && "${_p}" -r 'exit(class_exists("Redis") ? 0 : 1);' > /dev/null 2>&1; then
      echo "${_p}"
      return 0
    fi
  done
  return 1
}

# The reader: one line in ("<db> TAB <key>"), one out ("<db> TAB <key> TAB
# <created> TAB <verdict>"): E has no modules, F has some, U was not read.
# It matches the module list's parameter in the stored definition (inflated
# when stored compressed) and never unserializes it.
_reader_php() {
  cat > "${_READER}" <<'PHPEOF'
<?php
$pass = '';
if (is_readable('/root/.valkey.pass.txt')) {
  $pass = trim((string) strtok((string) file_get_contents('/root/.valkey.pass.txt'), "\n"));
}
$r = new Redis();
try {
  $ok = file_exists('/run/valkey/valkey.sock') ? $r->connect('/run/valkey/valkey.sock') : $r->connect('127.0.0.1', 6379, 2.0);
  if (!$ok || ($pass !== '' && !$r->auth($pass))) {
    exit(2);
  }
}
catch (Exception $e) {
  exit(2);
}
$cur = -1;
while (($l = fgets(STDIN)) !== FALSE) {
  $t = explode("\t", rtrim($l, "\n"), 2);
  if (count($t) !== 2 || !ctype_digit($t[0])) {
    continue;
  }
  $db = (int) $t[0];
  $key = $t[1];
  $v = 'U';
  $c = '';
  try {
    if ($db !== $cur) {
      if (!$r->select($db)) {
        exit(2);
      }
      $cur = $db;
    }
    $len = (int) $r->hStrLen($key, 'data');
    $h = ($len > 0 && $len <= 67108864) ? $r->hMGet($key, array('created', 'data', 'gz')) : $r->hMGet($key, array('created'));
    if (is_array($h)) {
      $c = preg_replace('/[^0-9.]/', '', (string) $h['created']);
      if (isset($h['data']) && is_string($h['data'])) {
        $d = !empty($h['gz']) ? @gzuncompress($h['data'], 268435456) : $h['data'];
        if (is_string($d) && preg_match('/s:17:"container\.modules";a:([0-9]+):\{/', $d, $m)) {
          $v = ($m[1] === '0') ? 'E' : 'F';
        }
      }
    }
  }
  catch (Exception $e) {
    exit(2);
  }
  echo $db, "\t", $key, "\t", $c, "\t", $v, "\n";
}
PHPEOF
}

_now="$(date +%s)"
touch "${_CONT_STATE}" "${_HEALED}" "${_HEAL_PEND}"
chmod 0600 "${_CONT_STATE}" "${_HEALED}" "${_HEAL_PEND}" 2> /dev/null

# After a database start: every site's entity types, by database, key and
# time.
: > "${_ENT}"
if [[ -n "${_myReady}" ]]; then
  for _vkDb in ${_VK_DBS}; do
    timeout 300 "${_VK[@]}" -n "${_vkDb}" --scan --pattern '*:discovery:entity_type' --count 1000 2> /dev/null \
      | LC_ALL=C grep -E '^[A-Za-z0-9_]+:discovery:entity_type$' > "${_ENT}.k"
    [[ -s "${_ENT}.k" ]] || continue
    sed "s/.*/HGET '&' created/" "${_ENT}.k" \
      | timeout 300 "${_VK[@]}" -n "${_vkDb}" --csv 2> /dev/null | cut -c1-80 > "${_ENT}.r"
    [[ "$(wc -l < "${_ENT}.k")" -eq "$(wc -l < "${_ENT}.r")" ]] || continue
    LC_ALL=C awk -v db="${_vkDb}" 'FNR == NR { k[FNR] = $0; next }
      $0 ~ /^"[0-9]+(\.[0-9]+)?"$/ { print db "\t" k[FNR] "\t" substr($0, 2, length($0) - 2) }' \
      "${_ENT}.k" "${_ENT}.r" >> "${_ENT}"
  done
fi

# The containers not read at their present time (new keys, keys written
# again), read now; one the reader did not reach is read at the next check.
# The last check's list is loaded first, never read as the first of two input
# files: an empty one would take this check's list for itself.
LC_ALL=C awk -F'\t' -v sf="${_CONT_STATE}" '
  BEGIN { while ((getline l < sf) > 0) { n = split(l, w, "\t"); if (n == 4) seen[w[1] "\t" w[2]] = w[3] } }
  !(($1 "\t" $2) in seen) || seen[$1 "\t" $2] != $3' "${_CONT}" > "${_CONT}.new"
: > "${_CONT}.read"
if [[ -s "${_CONT}.new" ]]; then
  _rBin="$(_reader_bin)"
  if [[ -n "${_rBin}" ]]; then
    _reader_php
    cut -f1,2 "${_CONT}.new" \
      | timeout 600 "${_rBin}" -d memory_limit=1024M -d display_errors=0 "${_READER}" > "${_CONT}.read" 2> /dev/null
    _rRc=$?
    [[ "${_rRc}" -eq 0 ]] || _say "READER rc=${_rRc} read=$(wc -l < "${_CONT}.read")"
  else
    _say "READER none (no PHP with phpredis)"
  fi
fi
# Each container of this check, with the time and verdict of its last read.
LC_ALL=C awk -F'\t' -v rf="${_CONT}.read" -v sf="${_CONT_STATE}" '
  BEGIN {
    while ((getline l < rf) > 0) { n = split(l, w, "\t"); if (n == 4) rd[w[1] "\t" w[2]] = w[3] "\t" w[4] }
    while ((getline l < sf) > 0) { n = split(l, w, "\t"); if (n == 4) old[w[1] "\t" w[2]] = w[3] "\t" w[4] }
  }
  { k = $1 "\t" $2; if (k in rd) print k "\t" rd[k]; else if (k in old) print k "\t" old[k] }' \
  "${_CONT}" > "${_CONT_STATE}.new"
mv -f "${_CONT_STATE}.new" "${_CONT_STATE}"
chmod 0600 "${_CONT_STATE}" 2> /dev/null

# The sites to heal: E, a container there now whose last read found no
# modules (1 when read at this check, 0 when it was read before); R, a
# container or entity types written from a second before the database was
# ready (its log line trails the socket by milliseconds) to ten seconds
# after. Each site once a check, E first.
{
  LC_ALL=C awk -F'\t' -v rf="${_CONT}.read" '
    BEGIN { while ((getline l < rf) > 0) { n = split(l, w, "\t"); if (n == 4) nw[w[1] "\t" w[2]] = 1 } }
    $4 == "E" { print "E\t" $1 "\t" $2 "\t" $3 "\t" ((($1 "\t" $2) in nw) ? 1 : 0) }' "${_CONT_STATE}"
  if [[ -n "${_myReady}" ]]; then
    cat "${_CONT}" "${_ENT}" | LC_ALL=C awk -F'\t' -v r="${_myReady}" \
      '$3 + 0 >= r - 1 && $3 + 0 <= r + 10 { print "R\t" $1 "\t" $2 "\t" $3 "\t1" }'
  fi
} | LC_ALL=C sort -s -t$'\t' -k1,1 > "${_pthDat}/.cand"

# An empty container found within an hour of its site's heal is reported
# once, when it is first read, and not healed; one still there an hour after
# the heal is healed again. So a site is healed once an hour at most.
_done=" "
while IFS=$'\t' read -r _kind _db _key _at _new; do
  _p="${_key%%:*}"
  [[ "${_p}" =~ ^([0-9a-f]{32})_ ]] || continue
  _scope="${BASH_REMATCH[1]}"
  [[ "${_done}" == *" ${_db}:${_scope} "* ]] && continue
  _done="${_done}${_db}:${_scope} "
  _dir="$(_flag_dir "${_db}")" || continue
  _s="$(awk -v h="${_scope}" '$1 == h { print $2; exit }' "${_NAMES}" 2> /dev/null)"
  _a="$(awk -v h="${_scope}" '$1 == h { print $3; exit }' "${_NAMES}" 2> /dev/null)"
  if [[ -z "${_s}" ]] && [[ "${_key}" =~ sites/([A-Za-z0-9][A-Za-z0-9._-]*)[:/] ]]; then
    _s="${BASH_REMATCH[1]}"
  fi
  if [[ -z "${_a}" ]] && [[ "${_key}" =~ /data/disk/([A-Za-z0-9._-]+)/ ]]; then
    _a="${BASH_REMATCH[1]}"
  fi
  _s="${_s:-unknown}"
  _a="${_a:-unknown}"
  _when="$(date -d "@${_at%%.*}" '+%F %T' 2> /dev/null)"
  _last="$(awk -v s="${_scope}" -v d="${_db}" '$1 == s && $2 == d { t = $3 } END { print t }' "${_HEALED}" 2> /dev/null)"
  if [[ "${_kind}" = "E" ]] && [[ "${_last}" =~ ^[0-9]+$ ]] && (( _now - _last < 3600 )); then
    [[ "${_new}" = "1" ]] || continue
    _say "HEAL again prefix=${_p} site=${_s} account=${_a} written=${_when}"
    _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_p}) has a service container with no modules again, written ${_when}, within an hour of its heal at $(date -d "@${_last}" '+%F %T'): not healed again; its database or its own code may be at fault")
    _healItems+=("  ${_s} (account ${_a}): a container with no modules again, written ${_when}, within an hour of its heal: not healed again")
    continue
  fi
  if [[ "${_kind}" = "E" ]]; then
    _why="had a service container with no modules, written ${_when}"
    _item="  ${_s} (account ${_a}): a container with no modules, written ${_when}: healed"
  else
    _why="wrote its container or entity types at ${_when}, within ten seconds of the database start at $(date -d "@${_myReady%%.*}" '+%F %T' 2> /dev/null)"
    _item="  ${_s} (account ${_a}): cached at ${_when}, within ten seconds of the database start: healed"
  fi
  if _open_window "${_scope}" "${_dir}"; then
    printf '%s %s %s\n' "${_scope}" "${_db}" "${_now}" >> "${_HEALED}"
    _say "HEAL ${_kind} prefix=${_p} site=${_s} account=${_a} written=${_when} folder=${_dir}"
    _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_p}) ${_why}: its outage window was opened in ${_dir}, so its next request clears its cache and compiles its container again")
    _healItems+=("${_item}")
  else
    _say "HEAL failed prefix=${_p} site=${_s} folder=${_dir}"
    _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_p}) ${_why}, but its outage window could not be opened in ${_dir}")
    _healItems+=("  ${_s} (account ${_a}): needed a heal, but its outage window could not be opened")
  fi
done < "${_pthDat}/.cand"

_sweep_run nowait
_heal_finish

# The start is seen once its check has run.
if [[ -n "${_myReady}" ]]; then
  echo "${_myStart}" > "${_MY_SEEN}"
fi

if [[ "${#_newLines[@]}" -gt 0 ]] || [[ "${_more}" -gt 0 ]] || [[ "${#_healLines[@]}" -gt 0 ]]; then
  echo >> "${_pthOml}"
fi
_say "DONE faulty=${_nNow} new=${#_newLines[@]} more=${_more} mail=${_mailed} listed=${_nFound} healed=${#_healLines[@]} healmail=${_healMailed}"

exit 0
