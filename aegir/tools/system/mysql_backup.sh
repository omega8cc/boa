#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

# One channel for everything this run has to say to the operator: a dated
# line in the backup incident log, and the body from stdin mailed to
# _MY_EMAIL unless _INCIDENT_REPORT is OFF. Usable before the cnf is
# sourced below (the disk check runs first), so it sources what it needs.
_backup_notice() {
  local _sub="${1}" _detail="${2}"
  mkdir -p /var/log/boa
  echo "$(date) ${_sub}${_detail:+: ${_detail}}" >> /var/log/boa/mysql.backup.incident.log
  if [ -z "${_MY_EMAIL}" ] && [ -e "/root/.barracuda.cnf" ]; then
    source /root/.barracuda.cnf
  fi
  _INCIDENT_REPORT="${_INCIDENT_REPORT^^}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT//[^A-Z]/}"
  [ "${_INCIDENT_REPORT}" = "NO" ] && _INCIDENT_REPORT="OFF"
  if [ -n "${_MY_EMAIL}" ] && [ "${_INCIDENT_REPORT}" != "OFF" ] \
    && [[ "$(s-nail -V 2>&1)" =~ "built for Linux" ]]; then
    if {
      cat
      echo "Logged to /var/log/boa/mysql.backup.incident.log"
      echo
      echo "--"
      echo "This email has been sent by your nightly database backup"
    } | s-nail -s "${_sub}" ${_MY_EMAIL}; then
      echo "INFO: Backup notice sent to ${_MY_EMAIL}: ${_sub}"
    else
      echo "ALRT: Backup notice could not be sent to ${_MY_EMAIL}: ${_sub}"
    fi
  else
    cat > /dev/null
  fi
}

_check_root() {
  if [ "$(id -u)" -eq 0 ]; then
    ionice -c2 -n7 -p $$
    renice 19 -p $$
    chmod a+w /dev/null
  else
    echo "ERROR: This script should be run as a root user"
    exit 1
  fi
}
_check_root

[ -e "/root/.proxy.cnf" ] && exit 0
[ -e "/root/.pause_heavy_tasks_maint.cnf" ] && exit 0

# A passive replication standby takes no local DB dumps or TRUNCATEs even
# before its replication is configured -- xmass writes the role marker
# ahead of the datadir swap, and this gate is what protects the copied-in
# datadir during that window.
[ -e "/root/.standby.cnf" ] && exit 0

# Never TRUNCATE/DROP/OPTIMIZE on a configured replica: under ROW binlog a
# replicated change to a locally truncated row stops the SQL thread outright
# -- the same guard mysql_cleanup.sh carries, because this script performs
# the same class of local writes nightly. The replica config itself is the
# authoritative role state; it clears at promotion (RESET REPLICA/SLAVE ALL
# empties the probe). 8.4 removed SHOW SLAVE STATUS and 5.7 lacks SHOW
# REPLICA STATUS, so the fallback rides the probe's EXIT CODE: empty output
# with rc 0 is the only clean "not a replica", and an errored probe (broken
# or under-privileged credentials) proves nothing and REFUSES -- the old
# form read both as "not a replica". With mysqld down the role cannot be
# judged yet: the head call defers, and the gate asks again right after
# _check_running has waited the daemon up -- the old form probed once,
# read the empty answer as clean, then waited for the very daemon it
# failed to reach and proceeded to DROP/TRUNCATE on it. NB: the cluster
# variant (mysql_cluster_backup.sh) carries the standby ROLE marker gate
# instead of this probe -- it targets the cluster's designated write node,
# so a local replica probe there would falsely suppress a backup whose
# writes replicate correctly by design.
_replica_role_gate() {
  local _rplState _rplRc
  if ! mysqladmin ping &> /dev/null; then
    # Unreachable (booting or down): defer -- the caller after
    # _check_running re-asks once the daemon is up.
    return 0
  fi
  _rplState=$(mysql -e "SHOW REPLICA STATUS\G" 2>/dev/null)
  _rplRc=$?
  if [ "${_rplRc}" -ne "0" ]; then
    _rplState=$(mysql -e "SHOW SLAVE STATUS\G" 2>/dev/null)
    _rplRc=$?
  fi
  if [ "${_rplRc}" -ne "0" ]; then
    # One retry before refusing: a transient server hiccup must not cost
    # a healthy box its whole nightly backup.
    sleep 3
    _rplState=$(mysql -e "SHOW REPLICA STATUS\G" 2>/dev/null)
    _rplRc=$?
    if [ "${_rplRc}" -ne "0" ]; then
      _rplState=$(mysql -e "SHOW SLAVE STATUS\G" 2>/dev/null)
      _rplRc=$?
    fi
  fi
  if [ "${_rplRc}" -eq "0" ] && [ -n "${_rplState}" ]; then
    # The run marker may already exist (the re-ask sits after the pid
    # write); five watchdog consumers read it as a live backup, so it
    # must not outlive this exit -- but ONLY when it is OURS: at the head
    # call this process has not written it yet, and a concurrent run's
    # live marker must never be deleted from here.
    if [ "$(tr -dc '0-9' 2>/dev/null < /run/boa_sql_backup.pid)" = "$$" ]; then
      rm -f /run/boa_sql_backup.pid
    fi
    echo "Ooops, this box is a configured replication replica, local TRUNCATE/OPTIMIZE would break the SQL thread"
    exit 0
  fi
  if [ "${_rplRc}" -ne "0" ]; then
    # mysqladmin ping exits 0 even on Access denied, so credential
    # failures land here, not in the ping branch. Fail closed.
    if [ "$(tr -dc '0-9' 2>/dev/null < /run/boa_sql_backup.pid)" = "$$" ]; then
      rm -f /run/boa_sql_backup.pid
    fi
    echo "Ooops, the replica role probe FAILED (credentials?) -- refusing local TRUNCATE/DROP; verify /root/.my.cnf"
    exit 0
  fi
  return 0
}
_replica_role_gate

_IS_SQLBACKUP_RUNNING=$(pgrep -u root -U root -f '(^|(^| )[^ ]*bash )/var/xdrago/mysql_cluster_backup\.sh( |$)')
if [ ! -z "${_IS_SQLBACKUP_RUNNING}" ]; then
  exit 0
fi

# Nor on top of another run of this script. The nightly cron cannot overlap
# itself, but `backchain` runs the basic mode on demand and can land inside the
# full nightly run, putting two dump chains on the same server. The marker is
# only believed while the process that wrote it is alive, so a killed backup
# cannot lock the next one out; and, as only root writes it, while that pid is
# a root process (the real uid in /proc/<pid>/status), so a pid another user's
# process takes after a kill cannot either.
if [ -s "/run/boa_sql_backup.pid" ]; then
  _RUNNING_PID="$(tr -dc '0-9' 2>/dev/null < /run/boa_sql_backup.pid)"
  if [ -n "${_RUNNING_PID}" ] && kill -0 "${_RUNNING_PID}" 2>/dev/null \
    && [ "$(awk '/^Uid:/ { print $2; exit }' "/proc/${_RUNNING_PID}/status" 2>/dev/null)" = "0" ]; then
    echo "Another SQL backup (pid ${_RUNNING_PID}) is already running"
    exit 0
  fi
fi

# The pid in the wait marker, printed while it is another live root
# process that runs an SQL backup script, matched as executed: a run
# killed in its wait leaves the marker behind until clear.sh removes it,
# and a pid reused meanwhile, by another user's process or another
# command, never counts. Root is read as the real uid in
# /proc/<pid>/status: /proc/<pid> itself shows root as the owner of any
# process that is not dumpable.
_sql_wait_pid() {
  local _p
  _p=$( { tr -dc '0-9' < /run/boa_sql_backup_wait.pid; } 2> /dev/null )
  [ -n "${_p}" ] && [ "${_p}" != "$$" ] && kill -0 "${_p}" 2> /dev/null \
    && [ "$(awk '/^Uid:/ { print $2; exit }' "/proc/${_p}/status" 2> /dev/null)" = "0" ] \
    && { tr '\0' ' ' < "/proc/${_p}/cmdline"; } 2> /dev/null \
    | grep -qE '^([^ ]*/)?bash (-[^ ]+ )*([^ ]*/)?mysql_(cluster_)?backup\.sh( |$)' \
    && echo "${_p}"
}
# Nor on top of a run that waits for migratefs to release the archive
# (below): it holds only its wait marker, and would dump alongside this
# run once its wait ends.
_RUNNING_PID="$(_sql_wait_pid)"
if [ -n "${_RUNNING_PID}" ]; then
  echo "Another SQL backup (pid ${_RUNNING_PID}) is waiting to start"
  exit 0
fi

if [ "${1}" = "full" ] || [ -z "${1}" ]; then
  _THIS_MODE="full"
elif [ "${1}" = "basic" ]; then
  _THIS_MODE="basic"
fi

if [ "${_THIS_MODE}" = "full" ]; then
  echo "INFO: Starting silent usage report on $(date)"
  bash /var/xdrago/usage.sh silent
  wait
  echo "INFO: Completing silent usage report on $(date)"
fi

_VM_TEST="$(uname -a)"
if [[ "${_VM_TEST}" =~ "-beng" ]]; then
  _VMFAMILY="VS"
else
  _VMFAMILY="XEN"
fi

if [ "${_VMFAMILY}" = "VS" ] && [ "${_THIS_MODE}" = "full" ]; then
  _n=$((RANDOM%600+8))
  echo "INFO: Waiting ${_n} seconds 1/2 on $(date) before running backup..."
  sleep ${_n}
  _n=$((RANDOM%300+8))
  echo "INFO: Waiting ${_n} seconds 2/2 on $(date) before running backup..."
  sleep ${_n}
fi

echo "INFO: Starting dbs backup on $(date)"

# Defaults before the cnf source below so the cnf value wins; the
# variable is the supported switch, the marker stays honoured for
# one release while fleets converge.
_MY_RESTART_AFTER_OPTIMIZE=NO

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

_SQL_CACHE_EXC_DEF="cache_bootstrap cache_discovery cache_config cache_form"

if [ -e "/root/.my.cache.exceptions.cnf" ]; then
  _SQL_CACHE_EXC_ADD=$(cat /root/.my.cache.exceptions.cnf 2>&1)
  _SQL_CACHE_EXC="${_SQL_CACHE_EXC_DEF} ${_SQL_CACHE_EXC_ADD}"
else
  _SQL_CACHE_EXC="${_SQL_CACHE_EXC_DEF}"
fi

_BACKUPDIR=/data/disk/arch/sql
_DATE=$(date +%y%m%d-%H%M%S)
_DOW=$(date +%u)
# A test, not ||: tr exits 0 on an empty /etc/hostname
_hName="$(cat /etc/hostname 2>/dev/null | tr -d '\n')"
[ -n "${_hName}" ] || _hName="$(hostname -f 2>/dev/null)"
_DOW=${_DOW//[^1-7]/}
_DOM=$(date +%e)
_DOM=${_DOM//[^0-9]/}
_SAVELOCATION=${_BACKUPDIR}/${_hName}-${_DATE}
if [ -e "/root/.my.optimize.cnf" ]; then
  _OPTIM=YES
else
  _OPTIM=NO
fi
# Record the owning pid so a later run can tell a live backup from a leaked
# marker; clear.sh still age-reaps it as a backstop.
# Run only after the by-design stand-down gates above (proxy, maintenance
# pause, standby, replica, concurrent run): a box that takes no dumps by
# design must never be mailed about the disk it would not have used.
_check_disk_space() {
  _DF_TEST="$(LC_ALL=C command df -P -l / 2>/dev/null | awk '
    NR==1 { for (i=1; i<=NF; i++) if ($i=="Use%" || $i=="Capacity") u=i }
    NR==2 && u { gsub(/%/,"",$u); print $u }')"
  [[ "${_DF_TEST}" =~ ^[0-9]+$ ]] || _DF_TEST=""
  if [ ! -z "${_DF_TEST}" ] && [ "${_DF_TEST}" -gt 90 ]; then
    echo "ERROR: Your disk space is almost full !!! ${_DF_TEST}/100"
    echo "ERROR: We can not proceed until it is below 90/100"
    ### No backup at all tonight is an incident, not a quiet exit.
    {
      echo "The database backup run on ${_hName} did not start: the root"
      echo "filesystem is ${_DF_TEST}% full and the run refuses to add to it"
      echo "above 90%. No database was dumped. Free space, then run:"
      echo
      echo "  bash /var/xdrago/mysql_backup.sh"
      echo
    } | _backup_notice "Backup ABORTED on [${_hName}]: disk ${_DF_TEST}% full" "root filesystem ${_DF_TEST}% full"
    exit 1
  fi
  # A dump writes a file per table and more per chunk, and the nightly sets
  # pile up until purged: a filesystem out of inodes fails every write as
  # "No space left on device" while df -h still shows room, so inode use
  # gets the same line as space.
  _DI_TEST="$(LC_ALL=C command df -P -i -l / 2>/dev/null | awk '
    NR==1 { for (i=1; i<=NF; i++) if ($i=="IUse%") u=i }
    NR==2 && u { gsub(/%/,"",$u); print $u }')"
  [[ "${_DI_TEST}" =~ ^[0-9]+$ ]] || _DI_TEST=""
  if [ ! -z "${_DI_TEST}" ] && [ "${_DI_TEST}" -gt 90 ]; then
    echo "ERROR: Your disk is almost out of inodes !!! ${_DI_TEST}/100"
    echo "ERROR: We can not proceed until inode use is below 90/100"
    echo "ERROR: Every file takes an inode, free space alone is not enough: df -i /"
    ### No backup at all tonight is an incident, not a quiet exit.
    {
      echo "The database backup run on ${_hName} did not start: the root"
      echo "filesystem has ${_DI_TEST}% of its inodes in use and the run refuses"
      echo "to add files to it above 90%. Every file takes an inode, so a disk"
      echo "can be full this way while df -h still shows free space; df -i /"
      echo "shows the inodes. No database was dumped. Free inodes, then run:"
      echo
      echo "  bash /var/xdrago/mysql_backup.sh"
      echo
    } | _backup_notice "Backup ABORTED on [${_hName}]: disk inodes ${_DI_TEST}% used" "root filesystem inodes ${_DI_TEST}% used"
    exit 1
  fi
}
_check_disk_space

# The dumps go to ${_BACKUPDIR}, which need not be on /: migratefs makes
# /data/disk/arch a link onto attached storage, and /data can be its own
# filesystem. That filesystem gets the 90% line / has, read after any
# migratefs wait (a relocation moves it) and only when it is not / (judged
# above). Status 1, noticed, when it refuses; the caller exits 0, as after a
# failed dump, so backchain's multiback legs still carry the archives that
# exist off the box (they keep their temp and cache on /, not here).
_check_dump_fs() {
  local _dir="${_BACKUPDIR}" _mnt _dfArch _diArch
  while [[ ! -d "${_dir}" && "${_dir}" == /?* ]]; do
    _dir="${_dir%/*}"
  done
  [[ -n "${_dir}" ]] || _dir="/"
  read -r _mnt _dfArch <<< "$(LC_ALL=C timeout 60 df -P -- "${_dir}" 2>/dev/null | awk '
    NR==1 { for (i=1; i<=NF; i++) if ($i=="Use%" || $i=="Capacity") u=i }
    NR==2 && u { m=$NF; gsub(/%/,"",$u); print m, $u }')"
  [[ -n "${_mnt}" && "${_mnt}" != "/" ]] || return 0
  [[ "${_dfArch}" =~ ^[0-9]+$ ]] || _dfArch=""
  _diArch="$(LC_ALL=C timeout 60 df -P -i -- "${_dir}" 2>/dev/null | awk '
    NR==1 { for (i=1; i<=NF; i++) if ($i=="IUse%") u=i }
    NR==2 && u { gsub(/%/,"",$u); print $u }')"
  [[ "${_diArch}" =~ ^[0-9]+$ ]] || _diArch=""
  if [ -n "${_dfArch}" ] && [ "${_dfArch}" -gt 90 ]; then
    echo "ERROR: The filesystem holding ${_dir} is almost full !!! ${_dfArch}/100"
    {
      echo "The database backup run on ${_hName} did not start: the filesystem"
      echo "holding ${_dir} (mounted at ${_mnt}), where the dumps go, is ${_dfArch}%"
      echo "full and the run refuses to add to it above 90%. No database was"
      echo "dumped; the dumps already there are kept. Free space there, then run:"
      echo
      echo "  bash /var/xdrago/mysql_backup.sh"
      echo
    } | _backup_notice "Backup ABORTED on [${_hName}]: dump filesystem ${_dfArch}% full" "${_mnt} ${_dfArch}% full"
    return 1
  fi
  if [ -n "${_diArch}" ] && [ "${_diArch}" -gt 90 ]; then
    echo "ERROR: The filesystem holding ${_dir} is almost out of inodes !!! ${_diArch}/100"
    {
      echo "The database backup run on ${_hName} did not start: the filesystem"
      echo "holding ${_dir} (mounted at ${_mnt}), where the dumps go, has ${_diArch}%"
      echo "of its inodes in use and the run refuses to add files to it above"
      echo "90%. Every file takes an inode; df -i ${_mnt} shows them. No database"
      echo "was dumped; the dumps already there are kept. Free inodes there, then"
      echo "run:"
      echo
      echo "  bash /var/xdrago/mysql_backup.sh"
      echo
    } | _backup_notice "Backup ABORTED on [${_hName}]: dump filesystem inodes ${_diArch}% used" "${_mnt} inodes ${_diArch}% used"
    return 1
  fi
  return 0
}

# The night's dumps stay uncompressed side by side until the run compresses
# them all at its end, so its peak on the filesystem it writes to is about
# their sum: with a large database that can fill it, and a full root stops
# MySQL's own writes (its binary log, its temporary files) for every site
# until space is freed. Each run records that peak in _DUMP_PEAK_FILE, with
# its largest database, which xmass's binary log guard reads as well. When the largest of the last eight
# nights would take the filesystem past 95%, this run compresses each
# database right after its dump instead, so its peak is about the largest
# one alone, and says so where its other notices go.
_DUMP_PEAK_FILE="/etc/boa/control/mysql-backup-peak.cnf"
_DUMP_PEAK_KB=0
_DUMP_PEAK_MAX_KB=0
_COMPRESS_EACH=NO
_dump_peak_plan() {
  local _dir="${_BACKUPDIR}" _p _mnt _sz _us _pct
  _p="$(awk -v c="$(( $(date +%s) - 691200 ))" '$1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && $1 >= c && $2 + 0 > m + 0 { m = $2 } END { printf "%.0f\n", m }' "${_DUMP_PEAK_FILE}" 2> /dev/null)"
  [[ "${_p}" =~ ^[1-9][0-9]*$ ]] || return 0
  while [[ ! -d "${_dir}" && "${_dir}" == /?* ]]; do
    _dir="${_dir%/*}"
  done
  [[ -n "${_dir}" ]] || _dir="/"
  read -r _mnt _sz _us <<< "$(LC_ALL=C timeout 60 df -Pk -- "${_dir}" 2>/dev/null | awk 'NR==2 { printf "%s %.0f %.0f\n", $NF, $3 + $4, $3 }')"
  [[ "${_sz}" =~ ^[1-9][0-9]*$ && "${_us}" =~ ^[0-9]+$ ]] || return 0
  _pct=$(( (_us + _p) * 100 / _sz ))
  [ "${_pct}" -gt 95 ] || return 0
  _COMPRESS_EACH=YES
  echo "INFO: the largest dump of the last eight nights would take ${_mnt} to ${_pct}%: each database is compressed right after its dump"
  {
    echo "The database backup run on ${_hName} compresses each database right"
    echo "after its dump tonight: the largest uncompressed set of the last eight"
    echo "nights, $(( _p / 1048576 )).$(( _p % 1048576 * 10 / 1048576 )) G, would take ${_mnt} from $(( _us * 100 / _sz ))% to ${_pct}% before"
    echo "the compress step at the end of the run. The backup is taken all the"
    echo "same; its peak is now about the largest database alone. Free space on"
    echo "${_mnt} or grow it to return to the usual order."
    echo
  } | _backup_notice "Backup compresses as it goes on [${_hName}]: ${_mnt} would reach ${_pct}%" "dump peak ${_p} K on ${_mnt}"
}

# The night's uncompressed peak, read before the compress step, as
# "<epoch> <K> <largest K>": the whole set as it stands and its largest
# entry, or with _COMPRESS_EACH the dumps compressed on the way plus what is
# still uncompressed. The last 30 nights are kept.
_dump_peak_note() {
  local _k=0 _m="${_DUMP_PEAK_MAX_KB}" _e _s
  for _e in "${_SAVELOCATION}"/*; do
    [ -e "${_e}" ] || continue
    if [ "${_COMPRESS_EACH}" = "YES" ]; then
      case "${_e}" in *.tar.zst|*.sql.gz) continue ;; esac
    fi
    _s="$(du -sk "${_e}" 2>/dev/null | awk '{ print $1 }')"
    [[ "${_s}" =~ ^[0-9]+$ ]] || continue
    _k=$(( _k + _s ))
    [ "${_s}" -le "${_m}" ] || _m="${_s}"
  done
  [ "${_COMPRESS_EACH}" != "YES" ] || _k=$(( _k + _DUMP_PEAK_KB ))
  [ "${_k}" -gt 0 ] || return 0
  mkdir -p "${_DUMP_PEAK_FILE%/*}"
  { tail -n 29 "${_DUMP_PEAK_FILE}" 2>/dev/null; echo "$(date +%s) ${_k} ${_m}"; } > "${_DUMP_PEAK_FILE}.tmp" \
    && mv -f "${_DUMP_PEAK_FILE}.tmp" "${_DUMP_PEAK_FILE}"
}

# migratefs relocating /data/disk/arch holds it: /run/migratefs-arch.pid
# names a live root process that runs migratefs, matched as executed,
# never as a word anywhere on a command line (a pid reused after a kill -9,
# by another user's process or another command, never holds). Prints that
# pid while the hold stands.
_arch_mfs_held() {
  local _p
  _p=$( { tr -dc '0-9' < /run/migratefs-arch.pid; } 2> /dev/null )
  [ -n "${_p}" ] && kill -0 "${_p}" 2> /dev/null \
    && [ "$(awk '/^Uid:/ { print $2; exit }' "/proc/${_p}/status" 2> /dev/null)" = "0" ] \
    && { tr '\0' ' ' < "/proc/${_p}/cmdline"; } 2> /dev/null \
    | grep -qE '^([^ ]*/)?bash (-[^ ]+ )*([^ ]*/)?migratefs( |$)' \
    && echo "${_p}"
}
# The wait for that relocation, on the console and in migratefs's own log,
# next to the relocation it waits for: cron discards this output, and a
# wait that ends in a normal run is no incident for the incident log.
_arch_wait_log() {
  echo "INFO: $*"
  mkdir -p /var/log/boa
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] INFO: $*" >> /var/log/boa/migratefs.log
}
# Drops the wait marker while it still names this run.
_sql_wait_drop() {
  if [ "$( { tr -dc '0-9' < /run/boa_sql_backup_wait.pid; } 2> /dev/null )" = "$$" ]; then
    rm -f /run/boa_sql_backup_wait.pid
  fi
}
### One mydumper directory into its archive. $1 = the directory.
_compress_dump_dir() {
  local DbPath="$1" DbName
  [ -e "${DbPath}/metadata" ] || return 0
  DbName=$(echo ${DbPath} | cut -d'/' -f7 | awk '{ print $1}' 2>&1)
  cd ${_SAVELOCATION}
  ### NEVER delete the dump until the archive that replaces it is
  ### proven readable: an unchecked tar (disk full, zstd missing)
  ### left a 0-byte .tar.zst and the rm then destroyed the only
  ### copy of the night's backup.
  if tar -c -p -I zstd -f ${DbName}-${_DATE}.tar.zst ${DbName} &> /dev/null \
    && [ -s "${DbName}-${_DATE}.tar.zst" ] \
    && tar -p -I zstd -tf ${DbName}-${_DATE}.tar.zst &> /dev/null; then
    rm -f -r ${DbName}
  else
    echo "ALRT: compressing ${DbName} FAILED -- keeping the uncompressed dump directory"
    rm -f ${DbName}-${_DATE}.tar.zst
    _COMPRESS_FAILED_N=$(( ${_COMPRESS_FAILED_N:-0} + 1 ))
    _COMPRESS_FAILED_DBS="${_COMPRESS_FAILED_DBS} ${DbName}"
  fi
}

### One mysqldump file into its archive; gzip leaves a failed input
### untouched. $1 = the .sql file.
_compress_dump_sql() {
  local DbSql="$1"
  [ -e "${DbSql}" ] || return 0
  if ! gzip "${DbSql}"; then
    echo "ALRT: compressing $(basename "${DbSql}") FAILED -- keeping the uncompressed dump"
    _COMPRESS_FAILED_N=$(( ${_COMPRESS_FAILED_N:-0} + 1 ))
    _COMPRESS_FAILED_DBS="${_COMPRESS_FAILED_DBS} $(basename "${DbSql}" .sql)"
  fi
}

# One database's dump compressed right after it (_COMPRESS_EACH), its
# uncompressed size added to the night's peak once its archive is in place.
# A dump whose archive fails stays as it is: the compress step at the end
# tries it again and counts it then, once. $1 = the database.
_compress_as_we_go() {
  local _p _k _n="${_COMPRESS_FAILED_N:-0}" _d="${_COMPRESS_FAILED_DBS}"
  if [ "${_MYQUICK_USE}" = "YES" ]; then
    _p="${_SAVELOCATION}/$1"
  else
    _p="${_SAVELOCATION}/$1.sql"
  fi
  [ -e "${_p}" ] || return 0
  _k="$(du -sk "${_p}" 2>/dev/null | awk '{ print $1 }')"
  if [ "${_MYQUICK_USE}" = "YES" ]; then
    _compress_dump_dir "${_p}"
  else
    _compress_dump_sql "${_p}"
  fi
  _COMPRESS_FAILED_N="${_n}"
  _COMPRESS_FAILED_DBS="${_d}"
  if [ ! -e "${_p}" ] && [[ "${_k}" =~ ^[0-9]+$ ]]; then
    _DUMP_PEAK_KB=$(( _DUMP_PEAK_KB + _k ))
    [ "${_k}" -le "${_DUMP_PEAK_MAX_KB}" ] || _DUMP_PEAK_MAX_KB="${_k}"
  fi
}

# A dump into a held archive would make /data/disk/arch again at the name
# the relocation's final pass set aside, or fail to write. Checked with the
# wait marker in place: migratefs writes its hold before it looks for this
# run, and defers, dropping the hold, when it sees it; so one of the two
# always goes ahead, and a hold found here is a relocation already under
# way or one about to defer. Waited for up to 3 hours, checked every 60 s;
# a hold that outlives the bound skips this run, with a notice. The run
# marker, which the watchdogs read as a backup in progress, is written only
# once no hold is left, and before the wait marker goes, so one of the two
# is always in place: a run that only waits stands none of them down.
echo $$ > /run/boa_sql_backup_wait.pid
_mfsPid=$(_arch_mfs_held)
if [[ -n "${_mfsPid}" ]]; then
  _mfsWait=0
  _arch_wait_log "mysql_backup.sh (pid $$) waits for migratefs (pid ${_mfsPid}) to finish relocating /data/disk/arch, up to 3 hours"
  while [[ -n "${_mfsPid}" ]] && [[ "${_mfsWait}" -lt 10800 ]]; do
    sleep 60
    _mfsWait=$(( _mfsWait + 60 ))
    _mfsPid=$(_arch_mfs_held)
  done
  if [[ -n "${_mfsPid}" ]]; then
    _arch_wait_log "mysql_backup.sh (pid $$) waited ${_mfsWait} s and /data/disk/arch is still held by migratefs (pid ${_mfsPid}); this run is skipped"
    {
      echo "The database backup run on ${_hName} did not start: migratefs"
      echo "(pid ${_mfsPid}) was still relocating /data/disk/arch after this run"
      echo "had waited 3 hours for it. No database was dumped. Once the"
      echo "relocation has ended, run:"
      echo
      echo "  bash /var/xdrago/mysql_backup.sh"
      echo
    } | _backup_notice "Backup SKIPPED on [${_hName}]: /data/disk/arch is being relocated" "migratefs pid ${_mfsPid} still held it after ${_mfsWait} s"
    _sql_wait_drop
    exit 0
  fi
  _arch_wait_log "mysql_backup.sh (pid $$) waited ${_mfsWait} s; /data/disk/arch is no longer held, the database backup starts"
fi
# A migration's database snapshot holds this box: /run/boa_xmass_snapshot.pid
# names a live root process that runs xmass init, matched as executed (a
# pid reused after a kill -9, by another user's process, another command or
# another verb of the tool, never holds; root is read as the real uid in
# /proc/<pid>/status). Prints that pid while the hold stands.
_xmass_snap_held() {
  local _p
  _p=$( { tr -dc '0-9' < /run/boa_xmass_snapshot.pid; } 2> /dev/null )
  [ -n "${_p}" ] && kill -0 "${_p}" 2> /dev/null \
    && [ "$(awk '/^Uid:/ { print $2; exit }' "/proc/${_p}/status" 2> /dev/null)" = "0" ] \
    && { tr '\0' ' ' < "/proc/${_p}/cmdline"; } 2> /dev/null \
    | grep -qE '^([^ ]*/)?bash (-[^ ]+ )*([^ ]*/)?xmass init( |$)' \
    && echo "${_p}"
}
# The wait for that snapshot, on the console and in a log of its own: cron
# discards this output, and a wait that ends in a normal run is no incident
# for the incident log.
_snap_wait_log() {
  echo "INFO: $*"
  mkdir -p /var/log/boa
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] INFO: $*" >> /var/log/boa/mysql.backup.wait.log
}
# This run empties cache tables and, on the nights set for it, rebuilds
# tables. Under a snapshot xtrabackup copies from the live datadir that
# ends the snapshot on Percona 5.7 (a table rebuilt without redo logging),
# and on 8.x each such statement waits on the snapshot's backup lock, this
# run hanging with its run marker up for as long as the copy lasts. Checked
# with the wait marker still in place: xmass writes its hold before it looks
# for this run, and gives way, dropping the hold, when it sees it; so one of
# the two always goes ahead, and a hold found here is a snapshot under way
# or one about to give way. The hold is up from before the migration
# restarts MySQL here (where GTID or the binary log is still off), so a
# dump meets neither that restart nor the copy. The same wait as for the
# relocation above: up to 3 hours, checked every 60 s, then this run is
# skipped with a notice.
_snapPid=$(_xmass_snap_held)
if [[ -n "${_snapPid}" ]]; then
  _snapWait=0
  _snap_wait_log "mysql_backup.sh (pid $$) waits for a migration (xmass pid ${_snapPid}) to finish its database snapshot, up to 3 hours"
  while [[ -n "${_snapPid}" ]] && [[ "${_snapWait}" -lt 10800 ]]; do
    sleep 60
    _snapWait=$(( _snapWait + 60 ))
    _snapPid=$(_xmass_snap_held)
  done
  if [[ -n "${_snapPid}" ]]; then
    _snap_wait_log "mysql_backup.sh (pid $$) waited ${_snapWait} s and the migration (xmass pid ${_snapPid}) has not finished its database snapshot; this run is skipped"
    {
      echo "The database backup run on ${_hName} did not start: a migration"
      echo "(xmass pid ${_snapPid}) had not finished its database snapshot after"
      echo "this run had waited 3 hours for it. No database was dumped. Once the"
      echo "snapshot has ended, run:"
      echo
      echo "  bash /var/xdrago/mysql_backup.sh"
      echo
    } | _backup_notice "Backup SKIPPED on [${_hName}]: a migration's database snapshot is running" "xmass pid ${_snapPid} still held it after ${_snapWait} s"
    _sql_wait_drop
    exit 0
  fi
  _snap_wait_log "mysql_backup.sh (pid $$) waited ${_snapWait} s; the migration's snapshot has ended, the database backup starts"
fi
if ! _check_dump_fs; then
  _sql_wait_drop
  # The usage report the full run ends with writes nothing where the dumps
  # go, and its over-limit notices to the accounts matter most on a full box
  if [ "${_THIS_MODE}" = "full" ]; then
    echo "INFO: Starting verbose usage report on $(date)"
    bash /var/xdrago/usage.sh verbose
    wait
    echo "INFO: Completing verbose usage report on $(date)"
  fi
  exit 0
fi
_dump_peak_plan
echo $$ > /run/boa_sql_backup.pid
_sql_wait_drop
### A run that ends early (a Ctrl-C, INT, TERM or HUP during a dump ends it
### with 130) takes its run marker with it, while the marker is its own:
### the watchdogs read it as a backup in progress, the MySQL one for a day.
trap '[ "$(tr -dc "0-9" 2> /dev/null < /run/boa_sql_backup.pid)" = "$$" ] && rm -f /run/boa_sql_backup.pid' EXIT

# (Previously: _SQL_PSWD=$(cat /root/.my.pass.txt ...). Removed in the
#  security-audit credential-exposure pass — mydumper now reads creds
#  from /root/.my.cnf via --defaults-file, keeping the password out of
#  /proc/PID/cmdline.)

# NB: no cache drop around a dump. The kernel frees clean pages on demand and
# MemAvailable already counts them, so a drop gives a dump nothing it could not
# have; it sends every site and each dump tool back to the disk for their files.
_create_locks() {
  echo "INFO: Creating locks for $1"
  touch /run/mysql_backup_running.pid
}

_remove_locks() {
  echo "INFO: Removing locks for $1"
  rm -f /run/mysql_backup_running.pid
}

# A dump that failed must never disappear quietly: cron discards this
# script's output, so the ALRT lines above reach nobody. Every failure is
# counted in the loop and the compress phase, then reported ONCE per run --
# a dated line in /var/log/boa/mysql.backup.incident.log (harvested with the
# other incident logs) and an e-mail to _MY_EMAIL unless _INCIDENT_REPORT is
# OFF. The debris of a failed dump is kept beside the archives as
# <name>.FAILED with the tool's own output as <name>.mydumper.log, so the
# operator reads what the tool said instead of guessing.
_notify_dump_failures() {
  [ "${_DUMP_FAILED_N:-0}" = "0" ] && [ "${_COMPRESS_FAILED_N:-0}" = "0" ] && return 0
  local _sub _d
  if [ "${_DUMP_FAILED_N:-0}" != "0" ]; then
    _sub="Backup FAILED for ${_DUMP_FAILED_N} database(s) on [${_hName}]"
  else
    _sub="Backup archive INCOMPLETE for ${_COMPRESS_FAILED_N} database(s) on [${_hName}]"
  fi
  {
    if [ "${_DUMP_FAILED_N:-0}" != "0" ]; then
      echo "The database backup run on ${_hName} could not dump ${_DUMP_FAILED_N} database(s):"
      echo
      for _d in ${_DUMP_FAILED_DBS}; do
        echo "  ${_d}"
      done
      echo
      echo "Their dumps are missing from ${_SAVELOCATION}. What the dump tool"
      echo "left behind is kept there in <name>.FAILED/ together with the tool's"
      echo "own output (mydumper.log or mysqldump.log, and mydumper-run1.log"
      echo "for a dump run again under table locks); every other database"
      echo "was archived as usual."
      echo
    fi
    if [ "${_COMPRESS_FAILED_N:-0}" != "0" ]; then
      echo "The archive step failed for ${_COMPRESS_FAILED_N} database(s), whose dump"
      echo "directories are kept uncompressed in ${_SAVELOCATION}:"
      echo
      for _d in ${_COMPRESS_FAILED_DBS}; do
        echo "  ${_d}"
      done
      echo
      echo "A full disk or a missing zstd is the usual cause."
      echo
    fi
    echo "To repeat the run once the cause is fixed:"
    echo
    echo "  bash /var/xdrago/mysql_backup.sh"
    echo
  } | _backup_notice "${_sub}" "in ${_SAVELOCATION}:${_DUMP_FAILED_DBS}${_COMPRESS_FAILED_DBS:+ uncompressed:${_COMPRESS_FAILED_DBS}}"
}

# A dump the probe had to take without the stored routines or events is
# archived, but must not pass for a complete one: reported once per run on
# the same channel.
_notify_objects_left_out() {
  [ -z "${_OBJECTS_LEFT_DBS}" ] && return 0
  local _d
  {
    echo "The database backup run on ${_hName} dumped these database(s) without"
    echo "their stored routines or events (database:left out):"
    echo
    for _d in ${_OBJECTS_LEFT_DBS}; do
      echo "  ${_d}"
    done
    echo
    echo "The dumping login could not read them, and mysqldump would have"
    echo "stopped the whole dump, so the tables were dumped without them."
    echo "Check the rights of the login in the option file the run uses."
    echo
  } | _backup_notice "Backup without stored routines or events on [${_hName}]" "in ${_SAVELOCATION}:${_OBJECTS_LEFT_DBS}"
}

# A dump whose stored objects could not each be given the sql_mode they
# were made under (_mydumper_object_modes) is archived as mydumper wrote
# it; cron discards the run's WARN line, so it is reported once per run on
# the same channel.
_notify_modes_left() {
  [ -z "${_MODES_LEFT_DBS}" ] && return 0
  local _d
  {
    echo "The database backup run on ${_hName} archived the triggers, routines"
    echo "or events of these database(s) under the dump's own sql_mode:"
    echo
    for _d in ${_MODES_LEFT_DBS}; do
      echo "  ${_d}"
    done
    echo
    echo "Their own modes could not each be written into the dump, so a load"
    echo "of one made under another mode (a Drupal site's own, for one) can"
    echo "fail or work otherwise. The next run writes them again."
    echo
  } | _backup_notice "Backup with stored objects under the dump's sql_mode on [${_hName}]" "in ${_SAVELOCATION}:${_MODES_LEFT_DBS}"
}

# A dump whose global read lock waited behind a long query past mydumper's
# 60 s and that was whole only on its run under locks on its own tables
# (LOCK_ALL) is archived; cron discards the run's INFO line, so it is
# reported once per run on the same channel.
_notify_lock_retried() {
  [ -z "${_LOCK_RETRIED_DBS}" ] && return 0
  local _d
  {
    echo "The database backup run on ${_hName} could not take mydumper's global"
    echo "read lock for these database(s) behind a long query, and dumped each"
    echo "once more under read locks on its own tables (LOCK_ALL):"
    echo
    for _d in ${_LOCK_RETRIED_DBS}; do
      echo "  ${_d}"
    done
    echo
    echo "Each second run finished whole. Its archive step, and any failure of"
    echo "it, is reported as for every other database. Writes to each database"
    echo "waited while its second run took the table locks, and where it holds"
    echo "tables that are not transactional (MyISAM), until those were dumped."
    echo "A query that runs for minutes at backup time meets the next run too."
    echo
  } | _backup_notice "Backup run again under table locks on [${_hName}]" "in ${_SAVELOCATION}:${_LOCK_RETRIED_DBS}"
}

_check_running() {
  # Bounded two ways, the shape the launcher and lib mirrors already use:
  # ~60s of CONSECUTIVE dead samples catches a database that is not coming
  # back, while the total ceiling still ends the run against a flapping
  # server. A live process with no socket yet is a recovery or
  # data-dictionary upgrade in progress and RESETS the dead counter --
  # counting those ticks made the bound a total-time bound and aborted the
  # nightly run against a healthy, starting server. A cron job waiting
  # forever helps nobody and holds its lock pid meanwhile; on give-up the
  # next scheduled run retries. No start attempt here on purpose: bringing
  # the server up is not a backup job's business.
  local _dead=0
  local _tot=0
  while : ; do
    _IS_MYSQLD_RUNNING=$(pgrep -x mysqld)
    if [ ! -z "${_IS_MYSQLD_RUNNING}" ] && [ -e "/run/mysqld/mysqld.sock" ]; then
      return 0
    fi
    if [ ! -z "${_IS_MYSQLD_RUNNING}" ]; then
      _dead=0
    else
      _dead=$(( _dead + 1 ))
    fi
    _tot=$(( _tot + 1 ))
    if [ "${_dead}" -gt 20 ] || [ "${_tot}" -gt 400 ]; then
      echo "ALERT: MySQLD did not become available (down $(( _dead > 0 ? (_dead - 1) * 3 : 0 ))s, total wait $(( (_tot - 1) * 3 ))s), giving up."
      ### Called from inside the dump loop as well: the databases already
      ### counted as failed must not vanish with the run.
      {
        echo "The database backup run on ${_hName} gave up waiting for MySQLD"
        echo "(down $(( _dead > 0 ? (_dead - 1) * 3 : 0 ))s, total wait $(( (_tot - 1) * 3 ))s). The run was aborted;"
        echo "databases not yet dumped are missing from ${_SAVELOCATION}."
        if [ "${_DUMP_FAILED_N:-0}" != "0" ]; then
          echo "Before that, ${_DUMP_FAILED_N} database(s) had already failed:${_DUMP_FAILED_DBS}"
        fi
        echo
        echo "Once MySQLD is back, run:"
        echo
        echo "  bash /var/xdrago/mysql_backup.sh"
        echo
      } | _backup_notice "Backup ABORTED on [${_hName}]: MySQLD did not become available" "down $(( _dead > 0 ? (_dead - 1) * 3 : 0 ))s, total wait $(( (_tot - 1) * 3 ))s; failed before that: ${_DUMP_FAILED_N:-0}${_DUMP_FAILED_DBS}"
      ### The databases already archived without their routines or events,
      ### under the dump's own sql_mode or only on a run again under table
      ### locks are reported as a finished run reports them (each notice is
      ### silent on an empty list).
      declare -F _notify_objects_left_out > /dev/null && _notify_objects_left_out
      declare -F _notify_modes_left > /dev/null && _notify_modes_left
      declare -F _notify_lock_retried > /dev/null && _notify_lock_retried
      _remove_locks _check_running_timeout
      ### The run marker is read by the watchdogs as a live backup, so it
      ### must not outlive this exit -- but only when it is ours.
      if [ "$(tr -dc '0-9' 2>/dev/null < /run/boa_sql_backup.pid)" = "$$" ]; then
        rm -f /run/boa_sql_backup.pid
      fi
      exit 1
    fi
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      echo "INFO: Waiting for MySQLD availability..."
    fi
    sleep 3
  done
}

# Mirrors the mysql_cleanup.sh allowlist landed in category 5 of the
# security audit. Reject any DB or table identifier that contains
# characters outside [A-Za-z0-9_] before interpolating into SQL — a
# tenant-created table named like `cache_x\`; DROP DATABASE other; -- `
# would otherwise let the TRUNCATE heredoc cross-tenant-drop in root
# mysql context.
_is_safe_ident() {
  [[ "${1}" =~ ^[A-Za-z0-9_]+$ ]]
}

_truncate_cache_tables() {
  _check_running
  _TABLES=$(mysql ${_DB} -u root -e "show tables" -s | grep ^cache | uniq | sort 2>&1)
  for C in ${_TABLES}; do
    if ! _is_safe_ident "${C}"; then
      echo "WARN: skipping unsafe table identifier in ${_DB}: ${C}"
      continue
    fi
    _IF_SKIP_C=
    for X in ${_SQL_CACHE_EXC}; do
      if [ "${C}" = "${X}" ]; then
        _IF_SKIP_C=SKIP
      fi
    done
    if [ -z "${_IF_SKIP_C}" ]; then
      mysql ${_DB}<<EOFMYSQL
TRUNCATE \`${C}\`;
EOFMYSQL
    fi
  done
  # cache_form holds the state of forms still open in a browser on Drupal 6
  # and 7, so it is excepted above: emptying it breaks a file field's upload
  # and every multi-step form opened before the run. Only its expired rows go,
  # the rows Drupal's own cron removes, so the table stays bounded on a copy
  # whose cron is switched off.
  if grep -qx "cache_form" <<< "${_TABLES}"; then
    mysql ${_DB}<<EOFMYSQL
DELETE FROM \`cache_form\` WHERE \`expire\` <> 0 AND \`expire\` < UNIX_TIMESTAMP();
EOFMYSQL
  fi
}

_truncate_watchdog_tables() {
  _check_running
  _TABLES=$(mysql ${_DB} -u root -e "show tables" -s | grep ^watchdog$ 2>&1)
  for W in ${_TABLES}; do
    if ! _is_safe_ident "${W}"; then
      echo "WARN: skipping unsafe table identifier in ${_DB}: ${W}"
      continue
    fi
mysql ${_DB}<<EOFMYSQL
TRUNCATE \`${W}\`;
EOFMYSQL
  done
}

_truncate_accesslog_tables() {
  _check_running
  _TABLES=$(mysql ${_DB} -u root -e "show tables" -s | grep ^accesslog$ 2>&1)
  for A in ${_TABLES}; do
    if ! _is_safe_ident "${A}"; then
      echo "WARN: skipping unsafe table identifier in ${_DB}: ${A}"
      continue
    fi
mysql ${_DB}<<EOFMYSQL
TRUNCATE \`${A}\`;
EOFMYSQL
  done
}

# queue and batch hold work a site has not finished: a job waiting for its
# worker, a batch a browser is still running. InnoDB never hands a file's
# freed pages back, so these files grow far past their rows and the 1 GB file
# test fires on bloat alone; emptying them threw away every waiting job. The
# table is rebuilt in place instead, online, which gives the free space back
# and keeps every row, a row written during the rebuild included. A table
# still over 1 GB after a rebuild holds that much real work: it is left for a
# week before the next try (the hourly mysql_cleanup.sh shares the stamp).
_rebuild_giant_table() {
  local _t="${1}"
  local _ibd="/var/lib/mysql/${_DB}/${1}.ibd"
  local _stamp="/var/log/boa/.giant-table-rebuilt.${_DB}.${1}"
  local _before _after
  _check_running
  _is_safe_ident "${_t}" || return 1
  mysql ${_DB} -u root -e "show tables" -s | grep -qx "${_t}" || return 0
  if [ -n "$(find "${_stamp}" -mtime -7 2>/dev/null)" ]; then
    echo "INFO: Giant ${_t} in ${_DB} was rebuilt within a week, its rows kept as they are"
    return 0
  fi
  _before=$(stat -c %s "${_ibd}" 2>/dev/null)
  if mysql ${_DB} -e "SET SESSION lock_wait_timeout = 5; ALTER TABLE \`${_t}\` ENGINE=InnoDB, ALGORITHM=INPLACE, LOCK=NONE;"; then
    mkdir -p /var/log/boa
    touch "${_stamp}"
    _after=$(stat -c %s "${_ibd}" 2>/dev/null)
    echo "INFO: Rebuilt giant ${_t} in ${_DB}, every row kept (file ${_before:-?} to ${_after:-?} bytes)"
  else
    echo "WARN: Giant ${_t} in ${_DB} not rebuilt (a lock held or a long transaction open), every row kept"
  fi
}

_truncate_views_data_export() {
  _check_running
  _TABLES=$(mysql ${_DB} -u root -e "show tables" -s | grep ^views_data_export_index_ 2>&1)
  for V in ${_TABLES}; do
    if ! _is_safe_ident "${V}"; then
      echo "WARN: skipping unsafe table identifier in ${_DB}: ${V}"
      continue
    fi
mysql ${_DB}<<EOFMYSQL
DROP TABLE \`${V}\`;
EOFMYSQL
  done
mysql ${_DB}<<EOFMYSQL
TRUNCATE \`views_data_export_object_cache\`;
EOFMYSQL
}

_repair_this_database() {
  _check_running
  mysqlcheck -u root --auto-repair --silent ${_DB}
}

_optimize_this_database() {
  _check_running
  _TABLES=$(mysql ${_DB} -u root -e "show tables" -s | uniq | sort 2>&1)
  for T in ${_TABLES}; do
    if ! _is_safe_ident "${T}"; then
      echo "WARN: skipping unsafe table identifier in ${_DB}: ${T}"
      continue
    fi
mysql ${_DB}<<EOFMYSQL
OPTIMIZE TABLE \`${T}\`;
EOFMYSQL
  done
}

_convert_to_innodb() {
  _check_running
  _TABLES=$(mysql ${_DB} -u root -e "show tables" -s | uniq | sort 2>&1)
  for T in ${_TABLES}; do
    if ! _is_safe_ident "${T}"; then
      echo "WARN: skipping unsafe table identifier in ${_DB}: ${T}"
      continue
    fi
mysql ${_DB}<<EOFMYSQL
ALTER TABLE \`${T}\` ENGINE=INNODB;
EOFMYSQL
  done
}

### mydumper 1.x counts every failed query it logs into its exit status,
### its own retried table flush included. Before the global read lock it
### sends FLUSH NO_WRITE_TO_BINLOG TABLES, which waits behind any long
### query on the server; after --ftwrl-max-wait-time (60 s) it kills that
### flush, logs "Flush tables failed, we are continuing anyways - ERROR
### 1317" and sends it again, then takes the read lock and dumps as usual,
### so the run exits 1 with a whole dump (0.x exits 0). Waiting longer is
### no fix: a pending flush stalls every new query on the tables it waits
### for. A run stopped by SIGTERM skips what is left yet still writes its
### metadata and exits 0 (1 after such a retry); it says so only at Message
### level, so callers run mydumper at --verbose=3. Returns 0 when exit
### status $1, with the run's output in file $2 (no file, no pass), is a
### whole run: nothing says it was cancelled (0.19.3 spells it "cacelled"),
### and the status is 0, or 1 with at least one such retry, every counted
### error a retry (a failed query is logged as a WARNING with " - ERROR
### <n>: ", any other error as CRITICAL) and nothing CRITICAL or ERROR. The
### caller still requires metadata.
_mydumper_run_ok() {
  local _rc="${1}" _log="${2}"
  [[ -n "${_log}" && -f "${_log}" && ! -L "${_log}" ]] || return 1
  grep -q -E '^\*\* Message: ([0-9:.]+: )?(Shutting down gracefully|Thread [0-9]+: Process has been can?celled)$' \
    "${_log}" && return 1
  [[ "${_rc}" == "0" ]] && return 0
  [[ "${_rc}" == "1" ]] || return 1
  awk '
    /\): (CRITICAL|ERROR) [*][*]/ { _bad = 1 }
    /\): WARNING [*][*]: .* - ERROR [0-9]+: / {
      if ($0 ~ /\): WARNING [*][*]: ([0-9:.]+: )?Flush tables failed, we are continuing anyways - ERROR 1317: /) _ok = 1
      else _bad = 1
    }
    END { exit (_bad || !_ok) }
  ' "${_log}"
}
### Runs a mydumper command line ($3 on) in a session of its own and waits
### for it. mydumper 1.x takes SIGINT as a question: it pauses every worker
### and asks on its output whether to cancel, which nobody sees with that
### output in a log, and a pause that comes as it takes the global read
### lock keeps every write on the server waiting until someone answers. In
### its own session a Ctrl-C at the terminal never reaches it; this
### script's own INT, TERM or HUP ends it at once by SIGKILL (a SIGTERM can
### hang it the same way) and the script exits 130. It runs in directory
### $1, which must resolve to exactly $2 unless $2 is "-"; stdin is
### /dev/null, its output goes where the caller sends this function's.
### A signal that lands between the fork and the pid's assignment finds
### $! moved past its value before the fork and ends that child.
### Returns mydumper's status, or 1 when the directory check fails.
_mydumper_session() {
  local _d="${1}" _want="${2}" _old _rc
  shift 2
  _old="$(trap -p INT TERM HUP)"
  _MYDUMPER_PID=""
  _MYDUMPER_PREV="$!"
  trap '_p="${_MYDUMPER_PID}"; [ -z "${_p}" ] && [ "$!" != "${_MYDUMPER_PREV}" ] && _p="$!"; [ -n "${_p}" ] && kill -9 "${_p}" 2> /dev/null; exit 130' INT TERM HUP
  ( cd -P -- "${_d}" 2> /dev/null \
    && { [ "${_want}" = "-" ] || [ "$(/bin/pwd -P)" = "${_want}" ]; } \
    && exec setsid -w "$@" ) < /dev/null &
  _MYDUMPER_PID=$!
  wait "${_MYDUMPER_PID}"
  _rc=$?
  _MYDUMPER_PID=""
  trap - INT TERM HUP
  [ -n "${_old}" ] && eval "${_old}"
  return "${_rc}"
}

### Percona 5.7 dumps sync their threads with FLUSH TABLES WITH READ LOCK
### (FTWRL), and mydumper also takes Percona's backup lock there (LOCK TABLES
### FOR BACKUP), keeping it until the dump ends, past the FTWRL release. A
### write to a MyISAM table waits for that lock with its table open, and the
### event scheduler writes one at every event run (mysql.event is MyISAM on
### 5.7): the flush ahead of FTWRL then waits for that table, or FTWRL for
### the writer, and neither side gives way. The server sees no deadlock, so
### the dump stalls there and every write on the box queues behind it. FTWRL
### alone still gives the dump its consistent point. Sets _MYDUMPER_BACKUP_LOCKS to
### --no-backup-locks when the local mydumper lists it, so a build without
### it gets its arguments as before.
_mydumper_backup_locks_opts() {
  local _h
  _MYDUMPER_BACKUP_LOCKS=()
  _h=$(mydumper --help 2>&1)
  if printf '%s\n' "${_h}" | grep -qE -- "^[[:space:]]+(-[[:alpha:]],[[:space:]]+)?--no-backup-locks([[:space:]]|=|$)"; then
    _MYDUMPER_BACKUP_LOCKS=(--no-backup-locks)
  fi
  return 0
}

### A database's triggers, stored routines and events are dumped with its
### tables. mydumper writes none of them unless asked, so a site that kept
### them (a logging trigger, a function its queries call, a scheduled event)
### found its nightly dumps without them. Each keeps its DEFINER, the site's
### own database user: a restore as root brings them back as that user, and
### the user restoring into its own database needs no extra privilege for
### objects it defines itself. Sets _MYDUMPER_OBJECTS to those of the three
### options the local mydumper lists, so a build without one gets its
### arguments as before.
_mydumper_objects_opts() {
  local _h _o
  _MYDUMPER_OBJECTS=()
  _h=$(mydumper --help 2>&1)
  for _o in --triggers --routines --events; do
    if printf '%s\n' "${_h}" | grep -qE -- "^[[:space:]]+(-[[:alpha:]],[[:space:]]+)?${_o}([[:space:]]|=|$)"; then
      _MYDUMPER_OBJECTS+=("${_o}")
    fi
  done
  return 0
}
### mydumper's own sessions give up a lock wait after 90 s, through an option
### file merged into its options with --defaults-extra-file (the connection
### keeps the credentials --defaults-file gave it). A FLUSH TABLES WITH READ
### LOCK whose mydumper is killed while it waits behind a long query stays on
### the server and holds the global read lock, every write on the server
### waiting, until that query ends; bounded, it ends 90 s after it began. A
### live run never meets the bound at its flushes: its own monitor ends a
### flush that waits 60 s (--ftwrl-max-wait-time), so the option goes only to
### a mydumper that has that monitor. A table read that waits 90 s for a lock
### fails the dump instead of holding it, and every query queued behind it,
### open. Writes the file when it is missing or differs; sets
### _MYDUMPER_LOCKWAIT to the option, or to nothing.
_mydumper_lockwait_opts() {
  local _f=/etc/boa/mydumper-extra.cnf _want _tmp _h _o
  _MYDUMPER_LOCKWAIT=()
  _h=$(mydumper --help 2>&1)
  for _o in --defaults-extra-file --ftwrl-max-wait-time; do
    printf '%s\n' "${_h}" | grep -qE -- "^[[:space:]]+${_o}([[:space:]]|=|$)" || return 0
  done
  [[ -d "${_f}" ]] && return 0
  _want=$'[mydumper_session_variables]\nLOCK_WAIT_TIMEOUT = 90'
  if [[ ! -f "${_f}" || -L "${_f}" || "$(cat "${_f}" 2> /dev/null)" != "${_want}" ]]; then
    mkdir -p "${_f%/*}" 2> /dev/null
    _tmp=$(mktemp "${_f}.XXXXXX" 2> /dev/null) || return 0
    if ! { printf '%s\n' "${_want}" > "${_tmp}" && chmod 644 "${_tmp}" && mv -f "${_tmp}" "${_f}"; }; then
      rm -f "${_tmp}"
      return 0
    fi
  fi
  _MYDUMPER_LOCKWAIT=(--defaults-extra-file="${_f}")
  return 0
}
### mydumper's monitor kills a FLUSH TABLES WITH READ LOCK that still waits
### 60 s (--ftwrl-max-wait-time) after it first saw a flush, and the run
### stops with "Couldn't acquire global lock": a query running long anywhere
### on a busy box holds the flush that long. Waiting longer is no fix (a
### pending flush stalls every new query on the tables it waits for). One run
### again with LOCK_ALL syncs the threads with LOCK TABLES ... READ on the
### dumped database's own tables instead, which a query elsewhere does not
### hold up. The 1.x line releases those locks once every thread holds its
### snapshot (with only transactional tables); 0.19.3 keeps them to the end
### of the dump, every write to the site waiting, so it gets nothing. Returns
### 0 when the run's output in file $1 says the global read lock failed and
### mydumper major version $2 (1 and later) lists the option; sets
### _MYDUMPER_LOCK_ALL to it.
_mydumper_lock_all_opts() {
  local _log="${1}" _mj="${2}"
  _MYDUMPER_LOCK_ALL=()
  [[ -n "${_log}" && -f "${_log}" && ! -L "${_log}" ]] || return 1
  [[ "${_mj}" =~ ^[0-9]+$ ]] && (( 10#${_mj} >= 1 )) || return 1
  grep -q -E "^[[:space:]]*[*][*] [(]mydumper:[0-9]+[)]: CRITICAL [*][*]: ([0-9:.]+: )?Couldn't acquire global lock" "${_log}" || return 1
  mydumper --help 2>&1 | grep -qE -- '^[[:space:]]+--sync-thread-lock-mode([[:space:]]|=|$)' || return 1
  _MYDUMPER_LOCK_ALL=(--sync-thread-lock-mode=LOCK_ALL)
  return 0
}

### mydumper writes every trigger, routine and event of a database under one
### file-wide sql_mode, so an object made under another one (Drupal's own
### connections use ANSI_QUOTES and PIPES_AS_CONCAT) fails its load, or
### loads and then behaves otherwise. This gives each object back the mode
### the server stored for it: a plain SET before its CREATE and the file's
### mode after it (myloader stops on a versioned-comment SET in the middle
### of a file). Mode words 8.x refuses are left out, so a 5.7 dump loads
### there. A routine's utf8mb4 parameters and return value take the loading
### session's default_collation_for_utf8mb4, which no dump names: a routine
### whose parameters (and return value) share one of the two defaults that
### setting takes gets it the same way, the session's own value back after
### it, read on any server (a 5.x or MariaDB one names utf8mb4_general_ci
### there, which a load on MySQL 8 then keeps; a server that refuses that
### read gives the modes alone); each is a statement prepared from one that
### names MySQL 8, so a 5.x or MariaDB server, which has no such setting,
### runs DO 0 in its place. It reads the file whole, never through a link, and replaces it
### through a new one in the same directory. Exits 1, the file as it was,
### when a line cannot be placed; 2 when an object had no mode to give.
_MYDUMPER_MODES_PL='use strict; use Fcntl;
my ($f) = @ARGV; my (%m, %c, @o, $p, $q, $miss);
my $gone = qr/^(?:NO_AUTO_CREATE_USER|NO_FIELD_OPTIONS|NO_KEY_OPTIONS|NO_TABLE_OPTIONS|DB2|MAXDB|MSSQL|MYSQL323|MYSQL40|ORACLE|POSTGRESQL)$/;
for (split /\n/, (defined $ENV{_MYDUMPER_MODES} ? $ENV{_MYDUMPER_MODES} : "")) {
  my ($t, $h, $s, $k) = split /\t/, $_, 4;
  next unless defined $s && $t =~ /^(?:TRIGGER|FUNCTION|PROCEDURE|EVENT)$/
    && $h =~ /^[0-9A-Fa-f]+$/ && $s =~ /^[A-Z0-9_,]*$/;
  $m{$t . " " . lc($h)} = join(",", grep { $_ !~ $gone } split(/,/, $s));
  $c{$t . " " . lc($h)} = $k if defined $k && $t =~ /^(?:FUNCTION|PROCEDURE)$/
    && $k =~ /^utf8mb4_(?:general_ci|0900_ai_ci)$/;
}
sysopen(my $in, $f, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or exit 1;
my @st = stat($in); exit 1 unless @st && -f _;
my @l = <$in>; close($in);
my $fm;
for my $x (@l[0 .. ($#l < 9 ? $#l : 9)]) {
  $fm = $1 if !defined $fm && $x =~ /^\/\*!40101 SET SQL_MODE=\x27([A-Z0-9_,]*)\x27\*\/;$/;
}
exit 1 unless defined $fm;
for my $i (0 .. $#l) {
  my $x = $l[$i];
  if (($p || $q) && $x =~ /^SET character_set_client = \@PREV_CHARACTER_SET_CLIENT;$/) {
    push @o, "SET SQL_MODE=\x27$fm\x27;\n" if $p;
    push @o, "SET \@BOA_UTF8MB4_SQL = IF(VERSION() LIKE \x278.%\x27, \x27SET SESSION default_collation_for_utf8mb4 = \@BOA_PREV_UTF8MB4\x27, \x27DO 0\x27);\n",
      "PREPARE boa_utf8mb4 FROM \@BOA_UTF8MB4_SQL;\n", "EXECUTE boa_utf8mb4;\n", "DEALLOCATE PREPARE boa_utf8mb4;\n" if $q;
    $p = 0; $q = 0;
  }
  push @o, $x;
  next unless $x =~ /^DROP (TRIGGER|FUNCTION|PROCEDURE|EVENT) IF EXISTS `((?:[^`]|``)+)`;$/;
  my ($t, $n) = ($1, $2); $n =~ s/``/`/g;
  exit 0 if $i < $#l && $l[$i + 1] =~ /^SET (?:SQL_MODE=|\@BOA_UTF8MB4_SQL )/;
  my $key = $t . " " . unpack("H*", $n);
  my $s = $m{$key};
  if (defined $s) { push @o, "SET SQL_MODE=\x27$s\x27;\n"; $p = 1; } else { $miss = 1; }
  if (defined $c{$key}) {
    push @o, "SET \@BOA_UTF8MB4_SQL = IF(VERSION() LIKE \x278.%\x27, \x27SET \@BOA_PREV_UTF8MB4 = \@\@SESSION.default_collation_for_utf8mb4,"
      . " SESSION default_collation_for_utf8mb4 = \x27\x27$c{$key}\x27\x27\x27, \x27DO 0\x27);\n",
      "PREPARE boa_utf8mb4 FROM \@BOA_UTF8MB4_SQL;\n", "EXECUTE boa_utf8mb4;\n";
    $q = 1;
  }
}
exit 1 if $p || $q;
my $w = $f . ".modes";
sysopen(my $out, $w, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600) or exit 1;
if (!(print {$out} @o) || !close($out) || !chmod($st[2] & 07777, $w)
  || ($> == 0 && !chown($st[4], $st[5], $w)) || !rename($w, $f)) { unlink($w); exit 1; }
exit($miss ? 2 : 0);'

### Gives every stored object of database $1, dumped by mydumper into the
### directory $2, its own sql_mode back (see _MYDUMPER_MODES_PL), read with
### the client command that follows. Returns 0 when done or when there is
### nothing to do, 1 when the modes could not be read (the files as
### mydumper wrote them), 2 when an object or a file kept the dump's mode.
### It never fails a dump: the caller says what was left.
_mydumper_object_modes() {
  local _db="${1}" _dir="${2}" _q _c _modes _f _rc=0
  shift 2
  [[ "${_db}" =~ ^[A-Za-z0-9_]+$ ]] || return 2
  _c="IFNULL((SELECT IF(COUNT(DISTINCT p.COLLATION_NAME) = 1, MIN(p.COLLATION_NAME), '') FROM information_schema.PARAMETERS p"
  _c="${_c} WHERE p.SPECIFIC_SCHEMA = r.ROUTINE_SCHEMA AND p.SPECIFIC_NAME = r.ROUTINE_NAME AND p.ROUTINE_TYPE = r.ROUTINE_TYPE"
  _c="${_c} AND p.COLLATION_NAME IN ('utf8mb4_general_ci', 'utf8mb4_0900_ai_ci')), '')"
  while :; do
    _q="SELECT 'TRIGGER', HEX(TRIGGER_NAME), SQL_MODE, '' FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = '${_db}'"
    _q="${_q} UNION ALL SELECT r.ROUTINE_TYPE, HEX(r.ROUTINE_NAME), r.SQL_MODE, ${_c} FROM information_schema.ROUTINES r WHERE r.ROUTINE_SCHEMA = '${_db}'"
    _q="${_q} UNION ALL SELECT 'EVENT', HEX(EVENT_NAME), SQL_MODE, '' FROM information_schema.EVENTS WHERE EVENT_SCHEMA = '${_db}'"
    _modes=$("$@" -N -B -e "${_q}" 2> /dev/null) && break
    [[ "${_c}" != "''" ]] || return 1
    echo "WARN: the stored routines' utf8mb4 defaults of ${_db} could not be read: its routines load with the loading server's default" >&2
    _c="''"
  done
  [[ -n "${_modes}" ]] || return 0
  for _f in "${_dir}"/*-schema-post.sql "${_dir}"/*-schema-triggers.sql; do
    if [[ -L "${_f}" ]]; then
      _rc=2
      continue
    fi
    [[ -f "${_f}" ]] || continue
    _MYDUMPER_MODES="${_modes}" perl -e "${_MYDUMPER_MODES_PL}" -- "${_f}" || _rc=2
  done
  return "${_rc}"
}

_backup_this_database_with_mydumper() {
  _check_running
  if [ ! -d "${_SAVELOCATION}/${_DB}" ]; then
    mkdir -p ${_SAVELOCATION}/${_DB}
  fi
  _MYDUMPER_LOCK_MODE="AUTO"
  _MYDUMPER_BACKUP_LOCKS=()
  if [[ "${_DB_V}" == "5.7" ]]; then
    _MYDUMPER_LOCK_MODE="FTWRL"
    _mydumper_backup_locks_opts
  fi
  ### Any non-transactional table makes mydumper abort the whole database
  ### unless --trx-tables=0 is passed; InnoDB-only keeps the fast path.
  _NON_TRX_COUNT=$(mysql -u root -s -N -e "SELECT COUNT(*) FROM \
information_schema.TABLES WHERE TABLE_SCHEMA='${_DB}' AND \
TABLE_TYPE='BASE TABLE' AND ENGINE IS NOT NULL AND \
ENGINE NOT IN ('InnoDB')" 2> /dev/null)
  _MYDUMPER_TRX_OPT=""
  if [[ "${_NON_TRX_COUNT}" =~ ^[0-9]+$ ]] && [[ "${_NON_TRX_COUNT}" -gt "0" ]]; then
    _MYDUMPER_TRX_OPT="--trx-tables=0"
  fi
  ### mydumper 1.x fixed the adaptive chunker: 0.21.x truncated a chunk's file
  ### to 0 bytes when another thread's split landed past the last existing key,
  ### exiting clean with metadata written. On 1.x the tables are chunked and
  ### dumped in parallel again; older builds keep chunking off (--rows=-1). A
  ### fixed --rows=N never comes back: it walks a sparse key span in N-key steps
  ### until the box runs out of inodes. Probed here, per database, and anchored
  ### on the banner line: a stray line ahead of it cannot pass as a version,
  ### and a binary replaced during the run (the agent pass installs the pin)
  ### meets the flags it takes from the next database on.
  _MYDUMPER_ROWS_OPT="--rows=-1"
  _MYDUMPER_MAJOR=$(mydumper -V 2>&1 | grep -m1 "^mydumper v" | cut -d" " -f2 | tr -d "v" | cut -d"." -f1)
  case "${_MYDUMPER_MAJOR}" in
    [1-9]*) _MYDUMPER_ROWS_OPT="" ;;
  esac
  _mydumper_objects_opts
  _mydumper_lockwait_opts
  ### A first run stopped at the global read lock runs once more under
  ### LOCK_ALL (_mydumper_lock_all_opts), --clear emptying what it left. The
  ### loop discards this helper's output, so the first run's log is kept as
  ### <db>.mydumper.run1.log and _MYDUMPER_LOCK_RETRIED tells the loop.
  _MYDUMPER_CLEAR=()
  _MYDUMPER_RUNS=0
  while :; do
    _MYDUMPER_RUNS=$(( _MYDUMPER_RUNS + 1 ))
    ### _MYDUMPER_TRX_OPT and _MYDUMPER_ROWS_OPT unquoted by design: empty must expand to no argument.
    _mydumper_session . - mydumper \
      --defaults-file=/root/.my.cnf \
      "${_MYDUMPER_LOCKWAIT[@]}" \
      --database=${_DB} \
      --host=localhost \
      --port=3306 \
      --outputdir=${_SAVELOCATION}/${_DB}/ \
      ${_MYDUMPER_ROWS_OPT} \
      "${_MYDUMPER_OBJECTS[@]}" \
      --build-empty-files \
      --threads=4 \
      --long-query-guard=900 \
      --sync-thread-lock-mode=${_MYDUMPER_LOCK_MODE} \
      "${_MYDUMPER_BACKUP_LOCKS[@]}" \
      "${_MYDUMPER_CLEAR[@]}" \
      ${_MYDUMPER_TRX_OPT} \
      --verbose=3 &> "${_SAVELOCATION}/${_DB}.mydumper.log"
    _MYDUMPER_RC=$?
    if [[ "${_MYDUMPER_RUNS}" == "1" && "${_MYDUMPER_RC}" != "0" ]] \
      && _mydumper_lock_all_opts "${_SAVELOCATION}/${_DB}.mydumper.log" "${_MYDUMPER_MAJOR}"; then
      mv -f "${_SAVELOCATION}/${_DB}.mydumper.log" "${_SAVELOCATION}/${_DB}.mydumper.run1.log"
      _MYDUMPER_LOCK_RETRIED="YES"
      _MYDUMPER_LOCK_MODE="LOCK_ALL"
      _MYDUMPER_CLEAR=(--clear)
      continue
    fi
    break
  done
  ### mydumper renames metadata into place at the end of its run, so a
  ### missing marker means the run never got there (a crash, a kill, a
  ### failed lock) and a non-zero exit means it logged an error on the way,
  ### unless its only counted error is its own retried table flush, read
  ### from its output at --verbose=3, which also says when a SIGTERM cut the
  ### run short (_mydumper_run_ok). Neither is a dump
  ### to archive: keep the debris and the tool's own output out of the
  ### compressor's way and in the operator's sight. The loop redirects this
  ### helper, so its output is the only trace kept.
  if ! _mydumper_run_ok "${_MYDUMPER_RC}" "${_SAVELOCATION}/${_DB}.mydumper.log" \
    || [ ! -e "${_SAVELOCATION}/${_DB}/metadata" ]; then
    echo "ALRT: mydumper FAILED or left no metadata for ${_DB} -- keeping the debris and the tool's output in ${_DB}.FAILED/"
    mv -f ${_SAVELOCATION}/${_DB} ${_SAVELOCATION}/${_DB}.FAILED 2>/dev/null
    mkdir -p "${_SAVELOCATION}/${_DB}.FAILED"
    mv -f "${_SAVELOCATION}/${_DB}.mydumper.log" "${_SAVELOCATION}/${_DB}.FAILED/mydumper.log" 2>/dev/null
    mv -f "${_SAVELOCATION}/${_DB}.mydumper.run1.log" "${_SAVELOCATION}/${_DB}.FAILED/mydumper-run1.log" 2>/dev/null
    return 1
  fi
  if [ "${_MYDUMPER_RC}" -ne "0" ]; then
    _MYDUMPER_FLUSH_RETRIED="YES"
  fi
  rm -f "${_SAVELOCATION}/${_DB}.mydumper.log" "${_SAVELOCATION}/${_DB}.mydumper.run1.log"
  _mydumper_object_modes "${_DB}" "${_SAVELOCATION}/${_DB}" mysql -u root || _MYDUMPER_MODES_LEFT="YES"
  return 0
}

### The dumps never carry the server's GTID state. By default
### (--set-gtid-purged=AUTO) a dump taken while GTID is on (every box an
### xmass run touched: BOA's my.cnf leaves it off, xmass_gtid.cnf turns it
### on) opens with SET @@SESSION.SQL_LOG_BIN=0 and sets
### @@GLOBAL.GTID_PURGED. The account's own database user cannot load such a
### dump at all (ERROR 1227), root cannot load it back on this box (ERROR
### 3546 on 8.x, 1840 on 5.7), and on another 8.x box the first load passes
### unbinlogged and takes this box's GTID history there, so every later one
### fails. OFF writes neither. Sets _MYSQLDUMP_GTID to the option when the
### local mysqldump takes it: one that does not (MariaDB's) would refuse it
### and writes neither anyway, so it is asked, never assumed.
_mysqldump_gtid_opts() {
  _MYSQLDUMP_GTID=()
  if mysqldump --help 2> /dev/null | grep -q -- '--set-gtid-purged'; then
    _MYSQLDUMP_GTID=(--set-gtid-purged=OFF)
  fi
  return 0
}

### A database's stored routines and events are dumped with its tables,
### views and triggers. mysqldump writes neither unless asked, so a site
### that kept them (a function its queries call, a scheduled event) found
### its nightly dumps without them. Each keeps its DEFINER, as the views and
### triggers always have: a restore as root brings them back as they were.
### mysqldump stops the whole dump on a routine whose body the dumping login
### may not read and on events it may not list, so each option is asked
### first, as that login (the client command given after the database
### name), and left out when refused or when the question fails: the
### tables are then dumped as before, and _MYSQLDUMP_LEFT_OUT names what
### the dump lacks for the run's notice. Sets _MYSQLDUMP_OBJECTS.
_mysqldump_objects_opts() {
  local _db="$1" _n
  shift
  _MYSQLDUMP_OBJECTS=()
  _MYSQLDUMP_LEFT_OUT=""
  _n=$("$@" -B -N -e "SELECT COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = DATABASE() AND ROUTINE_DEFINITION IS NULL" "${_db}" 2> /dev/null)
  if [ "${_n}" = "0" ]; then
    _MYSQLDUMP_OBJECTS+=(--routines)
  else
    _MYSQLDUMP_LEFT_OUT="routines"
  fi
  if "$@" -B -N -e "SHOW EVENTS" "${_db}" > /dev/null 2>&1; then
    _MYSQLDUMP_OBJECTS+=(--events)
  else
    _MYSQLDUMP_LEFT_OUT="${_MYSQLDUMP_LEFT_OUT:+${_MYSQLDUMP_LEFT_OUT} and }events"
  fi
  return 0
}

### A routine's utf8mb4 parameters and return value take the loading
### session's default_collation_for_utf8mb4, which no dump names, so a load
### on MySQL 8 gave a routine made under utf8mb4_general_ci the server's
### default. mysqldump writes each routine after its DROP line, between a
### line setting the routine's sql_mode and one putting the saved sql_mode
### back: a routine whose parameters (and return value) share one of the two
### defaults that setting takes gets it after the first and the session's
### own value back after the second, as the MyQuick dumps and the panel's
### classic dump write them, each a statement prepared from one naming
### MySQL 8 (a 5.x or MariaDB server, which has no such setting, runs DO 0
### in its place). Reads the dump on stdin and writes it on stdout, one line
### at a time; _MYSQLDUMP_ROUTINES holds each routine's type, hex name and
### default, tab-separated, one per line. Exits 1 when a write fails.
_MYSQLDUMP_ROUTINES_PL='use strict;
binmode(STDIN); binmode(STDOUT);
my (%c, $p, $r);
for (split /\n/, (defined $ENV{_MYSQLDUMP_ROUTINES} ? $ENV{_MYSQLDUMP_ROUTINES} : "")) {
  my ($t, $h, $k) = split /\t/, $_, 3;
  next unless defined $k && $t =~ /^(?:FUNCTION|PROCEDURE)$/ && $h =~ /^[0-9A-Fa-f]+$/
    && $k =~ /^utf8mb4_(?:general_ci|0900_ai_ci)$/;
  $c{$t . " " . lc($h)} = $k;
}
while (defined(my $x = <STDIN>)) {
  print $x or exit 1;
  next unless %c && substr($x, 0, 9) eq "/*!50003 ";
  if ($x =~ /^\/\*!50003 DROP (FUNCTION|PROCEDURE) IF EXISTS `((?:[^`]|``)+)` \*\/;\n\z/) {
    my ($t, $n) = ($1, $2); $n =~ s/``/`/g;
    $p = $c{$t . " " . unpack("H*", $n)};
  }
  elsif (defined $p && $x =~ /^\/\*!50003 SET sql_mode +=[ ]+\x27[A-Z0-9_,]*\x27 \*\/ ;\n\z/) {
    print "SET \@BOA_UTF8MB4_SQL = IF(VERSION() LIKE \x278.%\x27, \x27SET \@BOA_PREV_UTF8MB4 = \@\@SESSION.default_collation_for_utf8mb4,"
      . " SESSION default_collation_for_utf8mb4 = \x27\x27$p\x27\x27\x27, \x27DO 0\x27);\n",
      "PREPARE boa_utf8mb4 FROM \@BOA_UTF8MB4_SQL;\n", "EXECUTE boa_utf8mb4;\n" or exit 1;
    undef $p; $r = 1;
  }
  elsif ($r && $x =~ /^\/\*!50003 SET sql_mode +=[ ]+\@saved_sql_mode \*\/ ;\n\z/) {
    print "SET \@BOA_UTF8MB4_SQL = IF(VERSION() LIKE \x278.%\x27, \x27SET SESSION default_collation_for_utf8mb4 = \@BOA_PREV_UTF8MB4\x27, \x27DO 0\x27);\n",
      "PREPARE boa_utf8mb4 FROM \@BOA_UTF8MB4_SQL;\n", "EXECUTE boa_utf8mb4;\n", "DEALLOCATE PREPARE boa_utf8mb4;\n" or exit 1;
    $r = 0;
  }
}
close(STDOUT) or exit 1;
exit 0;'

### Sets _MYSQLDUMP_ROUTINES for _MYSQLDUMP_ROUTINES_PL: each stored routine
### of database $1 with the utf8mb4 default its parameters and return value
### share (empty when they share none), read with the client command that
### follows on any server (a 5.x or MariaDB one names utf8mb4_general_ci,
### which a load on MySQL 8 then keeps). A refused read is said on stderr
### and leaves it empty, so the dump is written as it always was.
_mysqldump_routine_colls() {
  local _db="$1" _q _r
  shift
  _MYSQLDUMP_ROUTINES=""
  [[ "${_db}" =~ ^[A-Za-z0-9_]+$ ]] || return 1
  _q="SELECT r.ROUTINE_TYPE, HEX(r.ROUTINE_NAME), IFNULL((SELECT IF(COUNT(DISTINCT p.COLLATION_NAME) = 1, MIN(p.COLLATION_NAME), '') FROM information_schema.PARAMETERS p"
  _q="${_q} WHERE p.SPECIFIC_SCHEMA = r.ROUTINE_SCHEMA AND p.SPECIFIC_NAME = r.ROUTINE_NAME AND p.ROUTINE_TYPE = r.ROUTINE_TYPE"
  _q="${_q} AND p.COLLATION_NAME IN ('utf8mb4_general_ci', 'utf8mb4_0900_ai_ci')), '') FROM information_schema.ROUTINES r WHERE r.ROUTINE_SCHEMA = '${_db}'"
  if ! _r=$("$@" -N -B -e "${_q}" 2> /dev/null); then
    echo "WARN: the stored routines' utf8mb4 defaults of ${_db} could not be read: its routines load with the loading server's default" >&2
    return 1
  fi
  _MYSQLDUMP_ROUTINES="${_r}"
  return 0
}

### A dump's routines take their own utf8mb4 default along, written as the
### dump goes (_MYSQLDUMP_ROUTINES_PL), so no second copy of it is made; a
### database with none passes as it is.
_mysqldump_routine_lines() {
  if [[ "${_MYSQLDUMP_ROUTINES}" == *$'\t'utf8mb4_* ]]; then
    _MYSQLDUMP_ROUTINES="${_MYSQLDUMP_ROUTINES}" perl -e "${_MYSQLDUMP_ROUTINES_PL}"
  else
    cat
  fi
}

_backup_this_database_with_mysqldump() {
  local -a _ps
  _check_running
  _mysqldump_objects_opts "${_DB}" mysql
  _MYSQLDUMP_ROUTINES=""
  case " ${_MYSQLDUMP_OBJECTS[*]} " in
    *" --routines "*) _mysqldump_routine_colls "${_DB}" mysql ;;
  esac
  mysqldump \
    "${_MYSQLDUMP_GTID[@]}" \
    --single-transaction \
    --quick \
    --no-autocommit \
    --skip-add-locks \
    --no-tablespaces \
    "${_MYSQLDUMP_OBJECTS[@]}" \
    --hex-blob ${_DB} \
    2> "${_SAVELOCATION}/${_DB}.mysqldump.log" \
    | _mysqldump_routine_lines > ${_SAVELOCATION}/${_DB}.sql
  ### Either side failing fails the dump: the filter writes the file.
  _ps=("${PIPESTATUS[@]}")
  _MYSQLDUMP_RC="${_ps[0]}"
  [ "${_MYSQLDUMP_RC}" -ne "0" ] || _MYSQLDUMP_RC="${_ps[1]}"
  ### A failed or truncated dump used to be compressed and kept as THE
  ### backup for the night: the rc was never read, and gzip turns any
  ### partial file into a valid archive. Demand rc=0 and mysqldump's own
  ### trailer, and get the debris out of the way so the compressor cannot
  ### promote it to a backup. The debris goes into a directory: a bare
  ### <db>.sql.FAILED file reads as <db>'s backup to the tenant copier,
  ### which strips two extensions to find the database name.
  if [ "${_MYSQLDUMP_RC}" -ne "0" ] || ! tail -5 ${_SAVELOCATION}/${_DB}.sql 2>/dev/null | grep -q "Dump completed"; then
    echo "ALRT: mysqldump FAILED or produced a truncated dump for ${_DB} -- keeping the debris and the tool's output in ${_DB}.FAILED/"
    mkdir -p "${_SAVELOCATION}/${_DB}.FAILED"
    mv -f ${_SAVELOCATION}/${_DB}.sql "${_SAVELOCATION}/${_DB}.FAILED/${_DB}.sql" 2>/dev/null
    mv -f "${_SAVELOCATION}/${_DB}.mysqldump.log" "${_SAVELOCATION}/${_DB}.FAILED/mysqldump.log" 2>/dev/null
    return 1
  fi
  rm -f "${_SAVELOCATION}/${_DB}.mysqldump.log"
}

_backup_mysql_schema() {
  _check_running
  # The mysql system schema uses MyISAM on Percona 5.7 and a mix on 8.x,
  # so mydumper is never appropriate here. mysqldump handles mixed-engine
  # system schemas correctly. --routines and --events dump the schema with
  # its stored routines and scheduled events.
  # --single-transaction is a no-op for MyISAM tables but harmless and
  # ensures InnoDB system tables (8.x) are captured consistently.
  mysqldump \
    "${_MYSQLDUMP_GTID[@]}" \
    --single-transaction \
    --quick \
    --no-autocommit \
    --skip-add-locks \
    --no-tablespaces \
    --hex-blob \
    --routines \
    --events \
    mysql \
    > ${_SAVELOCATION}/mysql.sql 2> "${_SAVELOCATION}/mysql.mysqldump.log"
  _MYSQLDUMP_RC=$?
  if [ "${_MYSQLDUMP_RC}" -ne "0" ] || ! tail -5 ${_SAVELOCATION}/mysql.sql 2>/dev/null | grep -q "Dump completed"; then
    echo "ALRT: mysqldump FAILED or produced a truncated dump for the mysql system schema -- keeping the debris and the tool's output in mysql.FAILED/"
    mkdir -p "${_SAVELOCATION}/mysql.FAILED"
    mv -f ${_SAVELOCATION}/mysql.sql "${_SAVELOCATION}/mysql.FAILED/mysql.sql" 2>/dev/null
    mv -f "${_SAVELOCATION}/mysql.mysqldump.log" "${_SAVELOCATION}/mysql.FAILED/mysqldump.log" 2>/dev/null
    return 1
  fi
  rm -f "${_SAVELOCATION}/mysql.mysqldump.log"
}

_compress_backup() {
  if [ "${_MYQUICK_USE}" = "YES" ]; then
    for DbPath in `find ${_SAVELOCATION}/ -maxdepth 1 -mindepth 1 | sort`; do
      _compress_dump_dir "${DbPath}"
    done
    # mysql schema is always backed up with mysqldump regardless of _MYQUICK_USE,
    # so compress it separately alongside the mydumper zst archives
    if [ -e "${_SAVELOCATION}/mysql.sql" ]; then
      if ! gzip ${_SAVELOCATION}/mysql.sql; then
        echo "ALRT: compressing mysql.sql FAILED -- keeping the uncompressed dump"
        _COMPRESS_FAILED_N=$(( ${_COMPRESS_FAILED_N:-0} + 1 ))
        _COMPRESS_FAILED_DBS="${_COMPRESS_FAILED_DBS} mysql"
      fi
    fi
    chmod 600 ${_SAVELOCATION}/*
    chmod 700 ${_SAVELOCATION}
    chmod 700 /data/disk/arch
    echo "INFO: Permissions fixed"
  else
    ### Per file, so one failure is counted and reported and the others
    ### still get their archive.
    for DbSql in ${_SAVELOCATION}/*.sql; do
      _compress_dump_sql "${DbSql}"
    done
    chmod 600 ${_SAVELOCATION}/*.sql.gz
    chmod 700 ${_SAVELOCATION}
    chmod 700 /data/disk/arch
    echo "INFO: Permissions fixed"
  fi
}

[ ! -e ${_SAVELOCATION} ] && mkdir -p ${_SAVELOCATION};

_check_mysql_version() {
  _DB_V=$(mysql -V 2>&1 \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
    | head -1 \
    | cut -d"." -f1,2)
  if [ ! -z "${_DB_V}" ]; then
    mysql -u root -e "SET GLOBAL innodb_max_dirty_pages_pct = 0;" &> /dev/null
    mysql -u root -e "SET GLOBAL innodb_change_buffering = 'none';" &> /dev/null
    mysql -u root -e "SET GLOBAL innodb_buffer_pool_dump_at_shutdown = 1;" &> /dev/null
    mysql -u root -e "SET GLOBAL innodb_io_capacity=3000;" &> /dev/null
    mysql -u root -e "SET GLOBAL innodb_io_capacity_max=6000;" &> /dev/null
    if [ "${_DB_V}" = "5.7" ]; then
      mysql -u root -e "SET GLOBAL innodb_buffer_pool_dump_pct = 100;" &> /dev/null
      mysql -u root -e "SET GLOBAL innodb_buffer_pool_dump_now = ON;" &> /dev/null
    fi
    mysql -u root -e "SET GLOBAL innodb_fast_shutdown = 1;" &> /dev/null
  fi
}

_check_running
# Re-ask now that _check_running has waited mysqld up: the head call
# cannot judge the role while the daemon is unreachable.
_replica_role_gate
_check_mysql_version

_MYQUICK_USE=NO
if [ -x "/usr/local/bin/mydumper" ]; then
  _MYQUICK_ITD=$(mydumper -V 2>&1 \
    | tr -d "\n" \
    | tr -d "," \
    | tr -d "v" \
    | cut -d" " -f2 \
    | awk '{ print $1}' 2>&1)
  _DB_V=$(mysql -V 2>&1 \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
    | head -1 \
    | cut -d"." -f1,2)
  _MD_V=$(mydumper --version 2>&1 \
    | tr -d "\n" \
    | cut -d" " -f6 \
    | awk '{ print $1}' \
    | cut -d"-" -f1 \
    | awk '{ print $1}' \
    | sed "s/[\,']//g" 2>&1)
  if [ ! -e "/root/.mysql.force.legacy.backup.cnf" ]; then
    _MYQUICK_USE=YES
    echo "INFO: Installed MyQuick ${_MYQUICK_ITD} for ${_MD_V} (${_DB_V})"
  fi
fi
### Once per run: the mysql schema always goes through mysqldump.
_mysqldump_gtid_opts
[ "${#_MYSQLDUMP_GTID[@]}" -eq 0 ] \
  && echo "INFO: this mysqldump takes no --set-gtid-purged: its dumps carry no GTID state"


_DUMP_FAILED_N=0
_DUMP_FAILED_DBS=""
_OBJECTS_LEFT_DBS=""
_MODES_LEFT_DBS=""
_LOCK_RETRIED_DBS=""
for _DB in `mysql -e "show databases" -s | uniq | sort`; do
  if [ "${_DB}" != "Database" ] \
    && [ "${_DB}" != "information_schema" ] \
    && [ "${_DB}" != "performance_schema" ]; then
    if ! _is_safe_ident "${_DB}"; then
      echo "WARN: skipping unsafe database identifier: ${_DB}"
      continue
    fi
    _check_running
    _create_locks ${_DB}
    if [ "${_DB}" != "mysql" ]; then
      if [ -e "/var/lib/mysql/${_DB}/queue.ibd" ] \
        && [ ! -e "/etc/boa/.disable_mysql_cleanup.cnf" ] \
        && ! grep -qiE "^[[:space:]]*(export[[:space:]]+)?_DISABLE_MYSQL_CLEANUP=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null; then
        _IS_GB=$(du -s -h /var/lib/mysql/${_DB}/queue.ibd | grep "G" 2>/dev/null)
        if [[ "${_IS_GB}" =~ "queue" ]]; then
          _rebuild_giant_table queue
        fi
      fi
      if [ -e "/var/lib/mysql/${_DB}/batch.ibd" ] \
        && [ ! -e "/etc/boa/.disable_mysql_cleanup.cnf" ] \
        && ! grep -qiE "^[[:space:]]*(export[[:space:]]+)?_DISABLE_MYSQL_CLEANUP=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null; then
        _IS_GB=$(du -s -h /var/lib/mysql/${_DB}/batch.ibd | grep "G" 2>/dev/null)
        if [[ "${_IS_GB}" =~ "batch" ]]; then
          _rebuild_giant_table batch
        fi
      fi
      if [ -e "/var/lib/mysql/${_DB}/watchdog.ibd" ] \
        && [ ! -e "/etc/boa/.disable_mysql_cleanup.cnf" ] \
        && ! grep -qiE "^[[:space:]]*(export[[:space:]]+)?_DISABLE_MYSQL_CLEANUP=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null; then
        _IS_GB=$(du -s -h /var/lib/mysql/${_DB}/watchdog.ibd | grep "G" 2>/dev/null)
        if [[ "${_IS_GB}" =~ "watchdog" ]]; then
          _truncate_watchdog_tables &> /dev/null
          echo "INFO: Truncated giant watchdog in ${_DB}"
        fi
      fi
      if [ -e "/var/lib/mysql/${_DB}/accesslog.ibd" ] \
        && [ ! -e "/etc/boa/.disable_mysql_cleanup.cnf" ] \
        && ! grep -qiE "^[[:space:]]*(export[[:space:]]+)?_DISABLE_MYSQL_CLEANUP=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null; then
        _IS_GB=$(du -s -h /var/lib/mysql/${_DB}/accesslog.ibd | grep "G" 2>/dev/null)
        if [[ "${_IS_GB}" =~ "accesslog" ]]; then
          _truncate_accesslog_tables &> /dev/null
          echo "INFO: Truncated giant accesslog in ${_DB}"
        fi
      fi
      _truncate_views_data_export &> /dev/null
      echo "INFO: Truncated not used views_data_export in ${_DB}"
      _CACHE_CLEANUP=NONE
      if [ "${_DOW}" = "6" ] && [ -e "/root/.my.batch_innodb.cnf" ]; then
        _repair_this_database &> /dev/null
        echo "INFO: Repair task for ${_DB} completed"
        _truncate_cache_tables &> /dev/null
        echo "INFO: All cache tables in ${_DB} truncated"
        _convert_to_innodb &> /dev/null
        echo "INFO: InnoDB conversion task for ${_DB} completed"
        _CACHE_CLEANUP=DONE
      fi
      if [ "${_OPTIM}" = "YES" ] \
        && [ "${_DOW}" = "7" ] \
        && [ "${_THIS_MODE}" = "full" ] \
        && [ "${_DOM}" -ge 24 ] \
        && [ "${_DOM}" -lt 31 ]; then
        _repair_this_database &> /dev/null
        echo "INFO: Repair task for ${_DB} completed"
        _truncate_cache_tables &> /dev/null
        echo "INFO: All cache tables in ${_DB} truncated"
        _optimize_this_database &> /dev/null
        echo "INFO: Optimize task for ${_DB} completed"
        _CACHE_CLEANUP=DONE
      fi
      if [ "${_CACHE_CLEANUP}" != "DONE" ]; then
        _truncate_cache_tables &> /dev/null
        echo "INFO: All cache tables in ${_DB} truncated"
      fi
    fi
    _DUMP_RC=0
    _MYSQLDUMP_LEFT_OUT=""
    _MYDUMPER_MODES_LEFT=""
    _MYDUMPER_FLUSH_RETRIED=""
    _MYDUMPER_LOCK_RETRIED=""
    if [ "${_DB}" = "mysql" ]; then
      _backup_mysql_schema &> /dev/null || _DUMP_RC=1
    elif [ "${_MYQUICK_USE}" = "YES" ]; then
      _backup_this_database_with_mydumper &> /dev/null || _DUMP_RC=1
    else
      _backup_this_database_with_mysqldump &> /dev/null || _DUMP_RC=1
    fi
    _remove_locks ${_DB}
    if [ "${_DUMP_RC}" = "0" ]; then
      echo "INFO: Backup completed for ${_DB}"
      if [ -n "${_MYDUMPER_FLUSH_RETRIED}" ]; then
        echo "INFO: mydumper retried its table flush for ${_DB} behind a long query and exited 1; the dump is whole"
      fi
      if [ -n "${_MYDUMPER_LOCK_RETRIED}" ]; then
        echo "INFO: mydumper could not take the global read lock for ${_DB} behind a long query; the dump ran again under locks on its own tables and is whole"
        _LOCK_RETRIED_DBS="${_LOCK_RETRIED_DBS} ${_DB}"
      fi
      if [ -n "${_MYSQLDUMP_LEFT_OUT}" ]; then
        echo "WARN: ${_DB} was dumped without its ${_MYSQLDUMP_LEFT_OUT}: the dumping login could not read them"
        _OBJECTS_LEFT_DBS="${_OBJECTS_LEFT_DBS} ${_DB}:${_MYSQLDUMP_LEFT_OUT// and /+}"
      fi
      if [ -n "${_MYDUMPER_MODES_LEFT}" ]; then
        echo "WARN: ${_DB}'s stored objects kept the dump's own sql_mode: a load of one made under another mode can fail or work otherwise"
        _MODES_LEFT_DBS="${_MODES_LEFT_DBS} ${_DB}"
      fi
    else
      _DUMP_FAILED_N=$(( ${_DUMP_FAILED_N:-0} + 1 ))
      _DUMP_FAILED_DBS="${_DUMP_FAILED_DBS} ${_DB}"
      echo "ALRT: Backup FAILED for ${_DB} -- this run's archive will not carry it"
      if [ -n "${_MYDUMPER_LOCK_RETRIED}" ]; then
        echo "ALRT: mydumper could not take the global read lock for ${_DB} behind a long query and its run under locks on its own tables failed too; both runs' output is in ${_DB}.FAILED/"
      fi
    fi
    if [ "${_COMPRESS_EACH}" = "YES" ] && [ "${_DUMP_RC}" = "0" ] && [ "${_DB}" != "mysql" ]; then
      _compress_as_we_go "${_DB}" &> /dev/null
    fi
    echo
  fi
done

if [ "${_THIS_MODE}" = "full" ]; then
  echo "INFO: Running all dbs usage report on $(date)"
  mkdir -p /var/log/boa 2>/dev/null
  du -s /var/lib/mysql/* > /var/log/boa/.du.local.sql
  echo "INFO: Completing all dbs usage report on $(date)"
fi

if [ "${_OPTIM}" = "YES" ] \
  && [ "${_DOW}" = "7" ] \
  && [ "${_THIS_MODE}" = "full" ] \
  && [ "${_DOM}" -ge 24 ] \
  && [ "${_DOM}" -lt 31 ] \
  && { [ "${_MY_RESTART_AFTER_OPTIMIZE}" = "YES" ] \
    || [ -e "/root/.my.restart_after_optimize.cnf" ]; } \
  && [ -z "$(find /run/boa_sql_maintenance.pid -mmin -240 2>/dev/null)" ] \
  && [ ! -e "/run/boa_run.pid" ] \
  && [ ! -e "/run/boa_wait.pid" ] \
  && [ ! -e "/run/octopus_install_run.pid" ] \
  && ! pgrep -u root -U root -f "^(/[^ ]*/)?bash (-c )?/(var/backups|var/opt/boa-dist)/(BARRACUDA|OCTOPUS)\.sh\.txt" > /dev/null 2>&1 \
  && ! pgrep -u root -U root -f "^(/[^ ]*/)?bash (-c )?/(opt|usr)/local/bin/(barracuda|octopus)( |$)" > /dev/null 2>&1 \
  && ! pgrep -u root -U root -f "^(/[^ ]*/)?bash (-c )?/(opt|usr)/local/bin/boa in-" > /dev/null 2>&1; then
  _check_running
  _check_mysql_version
  echo "INFO: Running db server restart on $(date)"
  bash /var/xdrago/move_sql.sh
  wait
  echo "INFO: Completing db server restart on $(date)"
elif [ "${_OPTIM}" = "YES" ] \
  && [ "${_DOW}" = "7" ] \
  && [ "${_THIS_MODE}" = "full" ] \
  && [ "${_DOM}" -ge 24 ] \
  && [ "${_DOM}" -lt 31 ] \
  && { [ "${_MY_RESTART_AFTER_OPTIMIZE}" = "YES" ] \
    || [ -e "/root/.my.restart_after_optimize.cnf" ]; }; then
  # This window recurs once a month: say WHY the restart was skipped, or
  # a deferral is indistinguishable from the feature silently breaking.
  # Cron discards this run's output, so the line also goes to a file.
  mkdir -p /var/log/boa
  echo "INFO: db server restart after optimize SKIPPED on $(date) -- an install/upgrade pass or SQL maintenance is in flight; next window next month" \
    | tee -a /var/log/boa/mysql.backup.restart.log
fi

echo "INFO: Completing all dbs backups on $(date)"
_dump_peak_note
rm -f /run/boa_sql_backup.pid
touch /var/log/boa/last-run-backup

if [ "${_VMFAMILY}" = "VS" ] && [ "${_THIS_MODE}" = "full" ]; then
  _n=$((RANDOM%300+8))
  echo "INFO: Waiting ${_n} seconds on $(date) before running compress..."
  sleep ${_n}
fi
echo "INFO: Starting dbs backup compress on $(date)"
_compress_backup &> /dev/null
echo "INFO: Completing dbs backup compress on $(date)"
_notify_dump_failures
_notify_objects_left_out
_notify_modes_left
_notify_lock_retried

echo "INFO: Starting dbs backup cleanup on $(date)"
_DB_BACKUPS_TTL=${_DB_BACKUPS_TTL//[^0-9]/}
if [ -z "${_DB_BACKUPS_TTL}" ]; then
  _DB_BACKUPS_TTL="14"
fi
if [ "${_THIS_MODE}" = "basic" ]; then
  _DB_BACKUPS_TTL="3"
fi
find ${_BACKUPDIR}/* -mtime +${_DB_BACKUPS_TTL} -type d -exec rm -rf {} \;
echo "INFO: Backups older than ${_DB_BACKUPS_TTL} days deleted"

if [ "${_THIS_MODE}" = "full" ]; then
  if [ -x "/opt/local/bin/copydbackup" ]; then
    echo "INFO: Copying backups to users space"
    bash /opt/local/bin/copydbackup &> /dev/null
    wait
  fi
fi

if [ "${_THIS_MODE}" = "full" ]; then
  echo "INFO: Starting verbose usage report on $(date)"
  bash /var/xdrago/usage.sh verbose
  wait
  echo "INFO: Completing verbose usage report on $(date)"
fi

echo "INFO: ALL TASKS COMPLETED, BYE!"
### exit 0 by design even after failed dumps: they are reported above, and a
### non-zero exit here would make backchain abort the multiback legs that
### carry the night's archives off the box, which is worse than one missing
### dump.
exit 0

