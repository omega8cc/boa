
export _tRee=pro
export _rLsn="BOA-5.88.922"
export _rlsE="${_rLsn}-${_tRee}"
export _bRnh="5.x-${_tRee}"
# A test, not ||: tr exits 0 on an empty /etc/hostname
_hName="$(cat /etc/hostname 2>/dev/null | tr -d '\n')"
[ -n "${_hName}" ] || _hName="$(hostname -f 2>/dev/null)"

#
# Download and extract from core archive.
_get_core_ext() {
  if [ ! -z "${1}" ]; then
    _max_attempts=10
    _attempt_num=1
    _success=0
    while [ ${_attempt_num} -le ${_max_attempts} ]; do
      [ "${_DEBUG_MODE}" = "YES" ] && _msg "DNLD: Attempt ${_attempt_num} of ${_max_attempts}: Downloading $1..."
      if curl ${_crlGet} "https://${_USE_MIR}/core/$1" -o "$1"; then
        _success=1
        break
      else
        [ "${_DEBUG_MODE}" = "YES" ] && _msg "DNLD: Attempt ${_attempt_num} failed."
        _attempt_num=$((_attempt_num+1))
        if [ "${_attempt_num}" -le "${_max_attempts}" ]; then
          [ "${_DEBUG_MODE}" = "YES" ] && _msg "DNLD: Retrying in 9 seconds..."
          sleep 9
        fi
      fi
    done
    if [ "${_success}" -eq 1 ]; then
      if declare -F _boa_sign_dl > /dev/null; then
        _boa_sign_dl "https://${_USE_MIR}/core/$1" "$1" || return 1
      fi
      if [ ! -z "${2}" ]; then
        _extract_archive "${1}" "${2}"
      else
        _extract_archive "${1}"
      fi
    else
      _msg "OOPS: Failed to download https://${_USE_MIR}/core/$1 after ${_max_attempts} attempts"
      return 1  # Exit the function but continue the script
    fi
  fi
}

# The first line of a version stamp on the mirror ($1, its path under the
# webroot: core/backdrop.txt), once the stamp is the signed copy: it names
# the release a platform build fetches, so a stamp a mirror changed could
# hold a server on an older one. Nothing when it is not there or refused
# (the caller then takes its fallback).
_satellite_stamp() {
  local _sT
  _sT="$(mktemp /opt/tmp/.boa-stamp.XXXXXX 2> /dev/null)" || return 0
  if curl ${_crlGet} "https://${_USE_MIR}/${1}" -o "${_sT}" 2> /dev/null \
    && { ! declare -F _boa_sign_dl > /dev/null \
      || _boa_sign_dl "https://${_USE_MIR}/${1}" "${_sT}" >&2; }; then
    head -n 1 "${_sT}" 2> /dev/null
  fi
  rm -f "${_sT}"
  return 0
}

# The SHA-256 the signed artifact list gives for $1 (a path under dev/, core/
# or distro/) when the file $2 is another copy of it: an upstream can replace
# a release's file under the same name, and the list names the one published
# now. Asked wherever a key list is pinned, whatever the check's mode, and it
# only asks: no file is refused, removed or reported. Nothing is printed when
# $2 is that copy, or when no accepted list can say: none here, no way to
# check one, a path it lacks, or a list older than the newest accepted (a
# mirror behind the others).
_satellite_published_other() {
  [ -s "/root/.boa-sign/boasig.inc" ] && [ -f "${2}" ] || return 0
  # shellcheck disable=SC1091
  ( source /root/.boa-sign/boasig.inc > /dev/null 2>&1 || exit 0
    declare -F _bsig_check > /dev/null || exit 0
    _bsig_check artifacts all "${1}" "${2}" "https://${_USE_MIR}" > /dev/null 2>&1
    [ "$?" = "1" ] && _bsig_lookup "${_BSIG_MF}" "${1}" | cut -c1-64 )
  return 0
}

# The first entry of the tree $1, $1 itself included, that is a link, is
# not root's or is writable by its group or others, found without following
# a link; nothing when every entry is root's alone or $1 is not there. The
# kit and the shared modules root stages hold no link, and only root can
# write any entry in them.
_satellite_not_root_alone() {
  find -P "${1}" \( -type l -o \! -user 0 -o -perm /022 \) -print -quit \
    2> /dev/null
}

#
# Stage the pinned D6->D7 contrib kit from the mirror (Backdrop support).
# The provision-backdrop-d6-upgrade task copies module directories from this
# on-box cache and never downloads anything itself; without the staged kit
# the task fails closed in validate. One pinned tarball on the /core/ shelf
# (the pressflow-6.60.6 pattern), stamp-gated for idempotency, re-checked on
# every up-* run. A kit version bump means editing _D6D7_KIT_V here. It
# works by path in /data/all/000: this pass's AegirSetupA checked the store
# and 000 before (_satellite_store_dirs_back, run whatever _HM_ONLY says):
# the store is root's real directory or a link of root's to one through
# root's own directories only, and 000 is a real directory of root's in it,
# so no account can change a name in 000 while this runs. What an earlier
# release let an account leave inside 000 is not covered by that check: the
# kit counts as current only when its stamp is a regular file of root's and
# no entry of the kit, the kit itself included, is a link, is not root's or
# is writable by others (_satellite_not_root_alone). Otherwise what failed
# is removed before the fetch, never followed (rm removes a link, never
# what it points to), so a failed fetch never leaves such a kit behind: the
# task fails closed, or uses a kit of root's alone that was kept.
_stage_d6d7_kit() {
  local _D6D7_KIT_V="1.0.0"
  local _kitTar="d6-d7-contrib-kit-${_D6D7_KIT_V}.tar.gz"
  local _kitDir="/data/all/000/d6d7kit"
  local _kitStamp="/data/all/000/kit-v-${_D6D7_KIT_V}.txt"
  local _kitProbe="/data/all/000/d6d7kit/cck/modules/content_migrate/content_migrate.module"
  if [ "${_BACKDROP_SUPPORT}" != "YES" ] || [ ! -d "/data/all/000" ]; then
    return 0
  fi
  if [ -f "${_kitStamp}" ] && [ ! -L "${_kitStamp}" ] \
    && [ "$(stat -c %u -- "${_kitStamp}" 2> /dev/null)" = "0" ] \
    && [ -z "$(_satellite_not_root_alone "${_kitDir}")" ] \
    && [ -e "${_kitProbe}" ]; then
    return 0
  fi
  _msg "INFO: Staging the pinned D6->D7 contrib kit ${_D6D7_KIT_V}"
  if [ -n "$(_satellite_not_root_alone "${_kitDir}")" ]; then
    rm -rf -- "${_kitDir}"
  fi
  if [ -L "${_kitStamp}" ] || { [ -e "${_kitStamp}" ] \
    && [ "$(stat -c %u -- "${_kitStamp}" 2> /dev/null)" != "0" ]; }; then
    rm -f -- "${_kitStamp}"
  fi
  rm -rf /opt/tmp/d6d7kit-stage
  mkdir -p /opt/tmp/d6d7kit-stage
  ### Subshell keeps the caller's working directory untouched.
  ( cd /opt/tmp/d6d7kit-stage && _get_core_ext "${_kitTar}" )
  if [ -e "/opt/tmp/d6d7kit-stage/d6-d7-contrib-kit-${_D6D7_KIT_V}/cck/modules/content_migrate/content_migrate.module" ]; then
    rm -rf /data/all/000/d6d7kit
    ### The stamp is written only after a fully successful move: a partial
    ### cross-filesystem mv must not latch an incomplete kit forever.
    if mv -f "/opt/tmp/d6d7kit-stage/d6-d7-contrib-kit-${_D6D7_KIT_V}" /data/all/000/d6d7kit; then
      chown -R root:root /data/all/000/d6d7kit
      find /data/all/000/d6d7kit -type d -exec chmod 0755 {} \; 2> /dev/null
      find /data/all/000/d6d7kit -type f -exec chmod 0644 {} \; 2> /dev/null
      rm -f /data/all/000/kit-v-*.txt
      echo "${_D6D7_KIT_V}" > "${_kitStamp}"
      _msg "INFO: D6->D7 contrib kit ${_D6D7_KIT_V} staged in /data/all/000/d6d7kit"
    else
      _msg "OOPS: D6->D7 contrib kit ${_D6D7_KIT_V} move into /data/all/000 failed; will retry on the next run"
    fi
  elif [ -d "${_kitDir}" ] && [ ! -L "${_kitDir}" ]; then
    _msg "OOPS: D6->D7 contrib kit ${_D6D7_KIT_V} download or extract failed; the kit in place, root's alone, is kept until it is staged"
  else
    _msg "OOPS: D6->D7 contrib kit ${_D6D7_KIT_V} download or extract failed; D6 upgrade tasks fail closed until it is staged"
  fi
  rm -rf /opt/tmp/d6d7kit-stage
}

#
# Keep the three newest staged official Grav admin-bundle zips; remove the
# rest. Version order, never mtime (a re-fetched old zip must not displace
# a newer one); only complete zips are considered (the .tmp of a fetch in
# flight is left alone).
_prune_grav_releases() {
  local _pDir="$1" _pZip _pKeep=3 _pN
  [ -d "${_pDir}" ] || return 0
  _pN=$(ls "${_pDir}"/grav-admin-v*.zip 2> /dev/null | wc -l)
  [ "${_pN}" -le "${_pKeep}" ] && return 0
  for _pZip in $(ls "${_pDir}"/grav-admin-v*.zip 2> /dev/null \
    | sed 's#.*/grav-admin-v##; s#\.zip$##' | sort -V | head -n -"${_pKeep}"); do
    rm -f "${_pDir}/grav-admin-v${_pZip}.zip"
    _msg "INFO: Pruned the staged Grav admin bundle ${_pZip} (three newest kept)"
  done
}

#
# Stage the newest official Grav admin-bundle release zip for the upgrade
# channel: provision-grav-upgrade resolves the newest grav-admin-v*.zip
# under /data/all/000/grav-releases/ (mirror-fed; this box never talks to
# getgrav.org). One shelf of root's for the whole box, as the D6->D7 kit
# above: this pass's AegirSetupA checked the store and 000 before
# (_satellite_store_dirs_back), so no account can change a name in 000
# while this runs, and the shelf counts as in place only when no entry of
# it, the shelf itself included, is a link, is not root's or is writable
# by others (_satellite_not_root_alone); otherwise it is removed before
# the fetch, never followed. Version from the same mirror stamp the
# platform build resolves; re-checked on every up-* run. A bundle in place
# is left alone unless the signed list names another copy under its name
# (_satellite_published_other): upstream can replace a release's files, and
# dates cannot tell, since a shelf file is dated by its own fetch. It is then
# replaced by exactly the copy the list names, never by what an edge or a
# mirror behind the others still serves. The fetch lands under a temp name in
# the shelf and is renamed over its name once the unzip -l probe accepts it,
# so a truncated fetch is never resolvable as the newest artefact and a bundle
# in place stays until its successor is whole. The resolver always
# picks the newest by version sort; the three newest staged zips are kept
# (a rollback restores the registered safety copy, never an old zip),
# older ones are pruned so the shelf does not grow by one release archive
# per Grav release forever.
_stage_grav_releases() {
  local _gVrn _gZip _gDir="/data/all/000/grav-releases" _gTmp _gUrl _gSum=""
  if [ "${_GRAV_SUPPORT}" != "YES" ] || [ ! -d "/data/all/000" ]; then
    return 0
  fi
  # A missing or malformed stamp (a mirror can answer a missing path with a
  # page) takes the fallback.
  _gVrn=$(_satellite_stamp core/grav.txt \
    | head -n 1 | tr -cd '0-9.')
  [[ "${_gVrn}" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || _gVrn="${_GRAV_V_FALLBACK}"
  _gZip="grav-admin-v${_gVrn}.zip"
  if [ -n "$(_satellite_not_root_alone "${_gDir}")" ]; then
    _msg "ALRT: ${_gDir} was not root's alone: removed before the Grav admin bundle is staged"
    rm -rf -- "${_gDir}"
  fi
  _gUrl="https://${_USE_MIR}/core/${_gZip}"
  if [ -f "${_gDir}/${_gZip}" ]; then
    _gSum="$(_satellite_published_other "core/${_gZip}" "${_gDir}/${_gZip}")"
    [[ "${_gSum}" =~ ^[0-9a-f]{64}$ ]] || return 0
    _msg "INFO: The Grav admin bundle ${_gVrn} was published again under the same name: fetching the new copy"
    # a new address each time: an edge keeps what it answered once, and can
    # have asked while the mirror had the new list and not yet the new bundle
    _gUrl="${_gUrl}?r=$(date +%s)"
  else
    _msg "INFO: Staging the official Grav admin bundle ${_gVrn} for the upgrade channel"
  fi
  [ -d "${_gDir}" ] || mkdir -m 0755 -- "${_gDir}"
  _gTmp="${_gDir}/.${_gZip}.tmp"
  rm -f -- "${_gTmp}"
  curl ${_crlGet} --max-time 600 -o "${_gTmp}" "${_gUrl}" 2> /dev/null
  # A bundle in place gives way to the listed copy alone. Anything else goes
  # before the signed check sees it, which would report it as a file used.
  if [ -n "${_gSum}" ] && [ -s "${_gTmp}" ] \
    && [ "$(sha256sum < "${_gTmp}" | cut -c1-64)" != "${_gSum}" ]; then
    rm -f -- "${_gTmp}"
  fi
  if declare -F _boa_sign_dl > /dev/null; then
    _boa_sign_dl "${_gUrl}" "${_gTmp}"
  fi
  if [ -s "${_gTmp}" ] && unzip -l "${_gTmp}" > /dev/null 2>&1 \
    && chmod 0644 "${_gTmp}" && mv -f -T -- "${_gTmp}" "${_gDir}/${_gZip}"; then
    _msg "INFO: Grav admin bundle staged: ${_gDir}/${_gZip}"
    _prune_grav_releases "${_gDir}"
    # The list this bundle came with goes on record, which the signed check
    # leaves out where it is off: an older list is then known for one.
    _satellite_published_other "core/${_gZip}" "${_gDir}/${_gZip}" > /dev/null
  elif [ -n "${_gSum}" ]; then
    rm -f -- "${_gTmp}"
    _msg "OOPS: The new copy of the Grav admin bundle ${_gVrn} did not come; the one in place is kept and the next run tries again"
  else
    rm -f -- "${_gTmp}"
    _msg "OOPS: Grav admin bundle ${_gVrn} download failed; the upgrade task installs from what is staged, if anything"
  fi
}

#
# The newest version on the shelf of root's, from the names of its regular
# files; nothing when the shelf is not there, holds no bundle, or has an
# entry that is not root's alone (then it is not trusted either).
_satellite_grav_shelf_newest() {
  local _gDir="/data/all/000/grav-releases"
  [ -d "${_gDir}" ] && [ ! -L "${_gDir}" ] || return 0
  [ -z "$(_satellite_not_root_alone "${_gDir}")" ] || return 0
  find -P "${_gDir}" -mindepth 1 -maxdepth 1 -type f -name 'grav-admin-v*.zip' \
    2> /dev/null | sed 's#.*/grav-admin-v##; s#\.zip$##' | grep '^[0-9]' \
    | sort -V | tail -n 1
}

#
# ./grav-releases in the current (pinned) static/ removed whole: a real
# directory with everything in it (an entry that is a link is removed as a
# name, never followed), or a link at the name, removed as a name. Returns
# 0 when the name is gone.
_satellite_grav_retire_here() {
  { [ -e ./grav-releases ] || [ -L ./grav-releases ]; } || return 1
  rm -rf -- ./grav-releases
  [ ! -e ./grav-releases ] && [ ! -L ./grav-releases ]
}

#
# The shelf an earlier release staged in each account's static/ is removed
# whole on every pass once the account's own backend reads the shelf of
# root's (its provision names it) and that shelf, root's alone, holds a
# bundle: static/grav-releases is BOA's own directory in the account's
# space, and nothing of it is left behind. Nothing goes while the shelf of
# root's has nothing to offer in its place (a fetch that failed, an
# instance switched to NO): the Upgrade task never loses the one bundle it
# had. Root removes only inside the real static/, never through a link put
# at that name; a link put at grav-releases itself is removed as a name,
# never followed.
_retire_static_grav_releases() {
  local _gOld
  [ -n "${_ROOT}" ] || return 0
  _gOld="${_ROOT}/static/grav-releases"
  [ -e "${_gOld}" ] || [ -L "${_gOld}" ] || return 0
  _acct_read_in "${_ROOT}/.drush/sys/provision/grav" provision_grav.drush.inc \
    | grep -q "PROVISION_GRAV_RELEASES_DIR" || return 0
  [ -n "$(_satellite_grav_shelf_newest)" ] || return 0
  if _acct_in_real_dir "${_ROOT}/static" _satellite_grav_retire_here; then
    _msg "INFO: Removed ${_gOld}, the shelf an earlier release staged there; the shelf is /data/all/000/grav-releases now"
  fi
}

#
# Stage the native Backdrop CLI (bee) when the barracuda layer has not put
# it in place yet: bee is normally installed by _get_bee on barracuda runs,
# but the Backdrop platform build, hosting_backdrop and the drush extension
# are all octopus-gated, so an octopus-only box (or one whose barracuda cnf
# still carries a pre-migration NO) ends up with a working frontend and no
# backend CLI. Fetch-when-missing only; serial-driven refresh stays with
# the barracuda side, so the two never race over /opt/tools/bee.
_stage_bee() {
  if [ "${_BACKDROP_SUPPORT}" != "YES" ] || [ -e "/opt/tools/bee/bee.php" ]; then
    return 0
  fi
  _msg "INFO: Staging bee, the native Backdrop CLI"
  mkdir -p /opt/tools/bee
  rm -rf /opt/tools/bee/*
  ### Subshell keeps the caller's working directory untouched.
  ( cd /opt/tools/bee && _get_dev_ext "bee.tar.gz" )
  ### Root extraction preserves the build-box owner from the tarball, the
  ### directory itself included: root's whatever landed, like drush.
  chown -R root:root /opt/tools/bee
  if [ -e "/opt/tools/bee/bee.php" ]; then
    find /opt/tools/bee -type d -exec chmod 0755 {} \; &> /dev/null
    find /opt/tools/bee -type f -exec chmod 0644 {} \; &> /dev/null
    chmod 755 /opt/tools/bee/bee.php
  else
    _msg "OOPS: bee download failed; Backdrop site installs will not work yet"
  fi
}

#
# Count system CPUs.
_count_cpu() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _count_cpu"
    _debug_proc
  fi
  _CPU_INFO="$(grep -c processor /proc/cpuinfo)"
  _CPU_INFO=${_CPU_INFO//[^0-9]/}
  _NPROC_TEST="$(which nproc)"
  if [ -z "${_NPROC_TEST}" ]; then
    _CPU_NR="${_CPU_INFO}"
  else
    _CPU_NR=$(nproc 2>&1)
  fi
  _CPU_NR=${_CPU_NR//[^0-9]/}
  if [ ! -z "${_CPU_NR}" ] \
    && [ ! -z "${_CPU_INFO}" ] \
    && [ "${_CPU_NR}" -gt "${_CPU_INFO}" ] \
    && [ "${_CPU_INFO}" -gt 0 ]; then
    _CPU_NR="${_CPU_INFO}"
  fi
  if [ -z "${_CPU_NR}" ] || [ "${_CPU_NR}" -lt 1 ]; then
    _CPU_NR=1
  fi
}

#
# The /etc/hosts line numbers (as sed deletes, "Nd;Md;") naming this box at
# a private address none of its interfaces holds; empty on a box with no
# public IPv4 of its own. A Windows line end does not hide the name.
_own_name_hosts_lines() {
  local _hn="${1}" _held _ip _pub=NO
  _held=$(ip -4 addr show 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2); print $2}')
  for _ip in ${_held}; do
    case "${_ip}" in
      10.*|127.*|169.254.*|192.168.*) ;;
      172.1[6-9].*|172.2[0-9].*|172.3[01].*) ;;
      100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) ;;
      *) _pub=YES ;;
    esac
  done
  [ "${_pub}" = "YES" ] || return 0
  awk -v hn="${_hn}" -v held=" $(tr '\n' ' ' <<< "${_held}")" '
    { sub(/\r$/, "") }
    $1 !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { next }
    $1 !~ /^(10|192\.168|172\.(1[6-9]|2[0-9]|3[01])|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7]))\./ { next }
    index(held, " " $1 " ") { next }
    {
      for (i = 2; i <= NF; i++) {
        if ($i ~ /^#/) break
        if (tolower($i) == tolower(hn)) { printf "%sd;", NR; next }
      }
    }' /etc/hosts 2>/dev/null
}

#
# Drop an /etc/hosts line naming this box at a private address none of its
# interfaces holds (an installer line kept after a re-addressing): it wins
# over DNS for every libc lookup of the box's own name (hostname -i, getent,
# PHP, a database client by name), which then reaches another machine.
# Skipped on a box with no public address of its own and in local network
# mode, where such a line can be the only way the name resolves; and in the
# first ten minutes after a boot, with a second read 5 s later, so an
# address the box takes late (a DHCP lease, an interface restart) is never
# read as foreign. The file before goes to /etc/.was.hosts, and the own
# address strip in the same call keeps that copy (_ownHostsSaved).
_fix_own_name_hosts() {
  local _hn _lines _up
  _ownHostsSaved=NO
  [ -e "/etc/hosts" ] || return 0
  _hn=$(uname -n 2>/dev/null)
  [[ "${_hn}" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || return 0
  if [ -e "/root/.barracuda.cnf" ] \
    && grep -qE '^_LOCAL_NETWORK_(IP|HN)="?[^"[:space:]]' /root/.barracuda.cnf; then
    return 0
  fi
  _up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
  [[ "${_up}" =~ ^[0-9]+$ ]] && [ "${_up}" -ge 600 ] || return 0
  _lines=$(_own_name_hosts_lines "${_hn}")
  [ -n "${_lines}" ] || return 0
  sleep 5
  [ "$(_own_name_hosts_lines "${_hn}")" = "${_lines}" ] || return 0
  cp -af /etc/hosts /etc/.was.hosts
  _ownHostsSaved=YES
  sed -i "${_lines%;}" /etc/hosts
}

#
# Find correct IP.
_find_correct_ip() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _find_correct_ip"
    _debug_proc
  fi
  local _ipv4Re='^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$'
  ### Use or save only a dotted quad: a value saved from an unchecked
  ### answer is dropped and asked again, over HTTPS only.
  if [ -e "/root/.found_correct_ipv4.cnf" ] \
    && [[ ! "$(cat /root/.found_correct_ipv4.cnf 2>/dev/null | tr -d '[:space:]')" =~ ${_ipv4Re} ]]; then
    rm -f /root/.found_correct_ipv4.cnf
  fi
  _fix_own_name_hosts
  if [ -e "/root/.found_correct_ipv4.cnf" ]; then
    _LOC_IP=$(cat /root/.found_correct_ipv4.cnf 2>/dev/null | tr -d '[:space:]')
    ### Self-heal a cache orphaned by a server migration: when the cached
    ### value is no longer any local address AND the box carries a real
    ### public IPv4 (so never on 1:1-NAT topologies, where the egress IP
    ### is legitimately not local -- incl. CGNAT 100.64/10), re-probe at
    ### most ONCE per process with hard timeouts and replace the cache
    ### only on a validated, different dotted quad. A failed probe never
    ### invalidates a working cache. The city memo is dropped on replace,
    ### else it stays pinned to the old address forever.
    if [ -z "${_ipHealDone}" ] && [ -n "${_LOC_IP}" ]; then
      _ipHealDone=YES
      _locV4s=$(ip -4 addr show scope global 2>/dev/null \
        | awk '/inet /{sub(/\/.*/,"",$2); print $2}')
      if [ -n "${_locV4s}" ] && ! echo "${_locV4s}" | grep -qx "${_LOC_IP}"; then
        _hasPubV4=NO
        for _v4 in ${_locV4s}; do
          case "${_v4}" in
            10.*|127.*|169.254.*|192.168.*) ;;
            172.1[6-9].*|172.2[0-9].*|172.3[01].*) ;;
            100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) ;;
            *) _hasPubV4=YES ;;
          esac
        done
        if [ "${_hasPubV4}" = "YES" ]; then
          _freshV4=$(curl -4 -s --connect-timeout 5 --max-time 15 \
            https://api.ipify.org 2>/dev/null | tr -d '[:space:]')
          if [[ ! "${_freshV4}" =~ ${_ipv4Re} ]]; then
            _freshV4=$(curl -4 -s --connect-timeout 5 --max-time 15 \
              https://ipv4.icanhazip.com 2>/dev/null | tr -d '[:space:]')
          fi
          if [[ "${_freshV4}" =~ ${_ipv4Re} ]] \
            && [ "${_freshV4}" != "${_LOC_IP}" ]; then
            _LOC_IP="${_freshV4}"
            echo ${_LOC_IP} > /root/.found_correct_ipv4.cnf
            rm -f /root/.found_correct_city.cnf
          fi
        fi
      fi
    fi
  else
    _LOC_IP=$(curl ${_crlGet} https://api.ipify.org | tr -d '[:space:]')
    if [[ ! "${_LOC_IP}" =~ ${_ipv4Re} ]]; then
      _LOC_IP=$(curl ${_crlGet} https://ipv4.icanhazip.com | tr -d '[:space:]')
    fi
    [[ "${_LOC_IP}" =~ ${_ipv4Re} ]] || _LOC_IP=""
    ### Last-resort fallback removed in 2020 in favour of the remote
    ### probes, restored as a TAIL: when BOTH probes fail (mirror or
    ### network outage), resolve the box's own name locally -- callers
    ### assign it via _LOC_DOM right before calling. Single validated
    ### dotted quad only; anything else stays empty (fail-safe).
    if [ -z "${_LOC_IP}" ] && [ -n "${_LOC_DOM}" ]; then
      _LOC_IP=$(getent ahostsv4 "${_LOC_DOM}" 2>/dev/null | awk '{print $1; exit}')
      [[ "${_LOC_IP}" =~ ${_ipv4Re} ]] || _LOC_IP=""
      ### Stock images map the FQDN to 127.0.1.1 in /etc/hosts; a loopback
      ### is never the box's public address, so leave empty instead.
      case "${_LOC_IP}" in 127.*) _LOC_IP="" ;; esac
      ### A private address no interface holds belongs to another machine
      ### (an installer /etc/hosts line kept after a re-addressing).
      if [[ "${_LOC_IP}" =~ ^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.) ]] \
        && ! ip -4 addr show 2>/dev/null | grep -q "inet ${_LOC_IP//./\\.}/"; then
        _LOC_IP=""
      fi
    fi
    if [ ! -z "${_LOC_IP}" ]; then
      echo ${_LOC_IP} > /root/.found_correct_ipv4.cnf
    fi
  fi
  if [[ "${_LOC_IP}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] \
    && grep -qE "^${_LOC_IP//./\\.}[[:space:]]" /etc/hosts; then
    [ "${_ownHostsSaved}" = "YES" ] || cp -af /etc/hosts /etc/.was.hosts
    sed -i -E "/^${_LOC_IP//./\\.}[[:space:]]/d" /etc/hosts
    [ -x "/etc/init.d/unbound" ] && [ ! -e "/usr/etc/unbound/unbound.conf.d" ] && mkdir -p /usr/etc/unbound/unbound.conf.d
    [ -x "/etc/init.d/unbound" ] && service unbound restart &> /dev/null
  fi
}

#
# Tune FPM workers.
_satellite_tune_fpm_workers() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_tune_fpm_workers"
    _debug_proc
  fi
  _count_cpu
  # Set _PHP_FPM_WORKERS to AUTO if it is empty
  [ -z "${_PHP_FPM_WORKERS}" ] && _PHP_FPM_WORKERS=AUTO
  # If _PHP_FPM_WORKERS is not AUTO and not empty, then check if it is less than 1
  if [ "${_PHP_FPM_WORKERS}" != "AUTO" ] && [ -n "${_PHP_FPM_WORKERS}" ]; then
    if [ "${_PHP_FPM_WORKERS}" -lt 1 ] 2>/dev/null; then
      _PHP_FPM_WORKERS=AUTO
    fi
  fi
  # If _PHP_FPM_WORKERS is not AUTO, remove non-numeric characters
  [ "${_PHP_FPM_WORKERS}" != "AUTO" ] && _PHP_FPM_WORKERS=${_PHP_FPM_WORKERS//[^0-9]/}
  if [ "${_PHP_FPM_WORKERS}" = "AUTO" ]; then
    _L_PHP_FPM_WORKERS=$(( _CPU_NR * 4 ))
  else
    _L_PHP_FPM_WORKERS=${_PHP_FPM_WORKERS}
  fi
  # Set _PHP_FPM_TIMEOUT to AUTO if it is empty
  [ -z "${_PHP_FPM_TIMEOUT}" ] && _PHP_FPM_TIMEOUT=AUTO
  # If _PHP_FPM_TIMEOUT is not AUTO and not empty, then check if it is between 60 and 180
  if [ "${_PHP_FPM_TIMEOUT}" != "AUTO" ] && [ -n "${_PHP_FPM_TIMEOUT}" ]; then
    # If _PHP_FPM_TIMEOUT is not AUTO and not empty, remove non-numeric characters
    [ "${_PHP_FPM_TIMEOUT}" != "AUTO" ] && _PHP_FPM_TIMEOUT=${_PHP_FPM_TIMEOUT//[^0-9]/}
    # If _PHP_FPM_TIMEOUT is outside of the allowed range, use either min or max allowed
    if [ "${_PHP_FPM_TIMEOUT}" -lt 60 ]; then
      _PHP_FPM_TIMEOUT=60
    elif [ "${_PHP_FPM_TIMEOUT}" -gt 180 ]; then
      _PHP_FPM_TIMEOUT=180
    fi
  else
    _PHP_FPM_TIMEOUT=180
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "DEBUG: _L_PHP_FPM_WORKERS is ${_L_PHP_FPM_WORKERS}"
    _msg "DEBUG: _PHP_FPM_TIMEOUT is ${_PHP_FPM_TIMEOUT}"
  fi
}

#
# The account's static/control is the main login's, so it can put a link or
# a FIFO at any name there, or at control itself: these run inside the real
# directory (_acct_in_real_dir) and never follow or open either.
#
# ./control made a real directory, run inside the real static/: a link put
# at the name is removed, a missing directory created 0755.
_satellite_ctrl_dir_here() {
  [ -L ./control ] && rm -f ./control
  [ -d ./control ] || ( umask 022; mkdir -p ./control )
}
# The uids root's walks over the account $1's trees act on, comma-separated:
# root's own (0, what root wrote there for the account) and those of every
# identity of the account as passwd names them: oN and oN.<name>, that is its
# .ftp login, its client sub-accounts oN.<client> and oN.<client>-dev and its
# PHP-FPM users oN.web and oN.<ver>.web. An account name holds no dot, so the
# match is exact: o1 never takes o10's. Status 1, and nothing, unless the
# account itself is in passwd. The numbers of the account's removed
# identities that root recorded in /data/conf/acct-uids/<oN>.gone (the ltd
# worker, before deluser frees one) are listed too while no user has them.
# Root's check of the control folder, its reads of the control files and its
# hand-overs into that folder take a uid no passwd entry names only when it
# is listed: another account's removed login leaves files under such a number
# too. Its other hand-overs, mode walks and removal walks still take any.
_acct_walk_uids() {
  local _a="${1}" _n _p _u _r _x="0" _self=NO
  case "${_a}" in
    ""|*[!a-z0-9-]*) return 1 ;;
  esac
  while IFS=: read -r _n _p _u _r; do
    [[ "${_n}" =~ ^${_a}(\.[a-z0-9]+(-dev)?|\.[0-9]+\.web)?$ ]] || continue
    [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
    _x="${_x},${_u}"
    [ "${_n}" = "${_a}" ] && _self=YES
  done < <(getent passwd 2> /dev/null)
  [ "${_self}" = "YES" ] || return 1
  # the account's removed identities, their numbers recorded by root before
  # deluser freed them; a number a user has again is not taken
  while IFS= read -r _u; do
    [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
    getent passwd "${_u}" > /dev/null 2>&1 && continue
    _x="${_x},${_u}"
  done 2> /dev/null < "/data/conf/acct-uids/${_a}.gone"
  echo "${_x}"
}
# As _ACCT_REOWN_PL, the same way: given first the uids it acts for, then
# the uid and gid to hand each name to; a name another named uid owns, and
# anything below a directory another named uid owns, keeps its owner. A gid
# given with a + first keeps the group write of what is handed over, as the
# ownership fixers' -W does; no caller here gives one. A list with '=' first
# takes a uid no passwd entry names only when it is listed: the control
# folder's hand-over gives one (_satellite_ctrl_make_here).
_SAT_REOWN_OWN_PL='use Fcntl;
my ($o, $u, $g) = (shift @ARGV, shift @ARGV, shift @ARGV);
my $deny = $o =~ s/^-// ? 1 : 0;
my $strict = $o =~ s/^=// ? 1 : 0;
my $gw = $g =~ s/^\+// ? 1 : 0;
my %own = map { $_ => 1 } grep { /^[0-9]+$/ } split(/,/, $o);
sub own { my $u = shift; return (exists $own{$u} ? 0 : 1) if $deny; return (exists $own{$u} ? 1 : 0) if $strict; unless (exists $own{$u}) { local $! = 0; $own{$u} = defined(getpwuid($u)) ? 0 : ($! == 0 || $!{ENOENT} || $!{ESRCH} || $!{EBADF} || $!{EPERM}) ? 1 : 0; } return $own{$u}; }
my ($p, $ok, @d, @x) = (".", 0);
for (1 .. 256) {
  @x = stat($p) or last;
  last unless own($x[4]);
  if (@d && $x[0] == $d[0] && $x[1] == $d[1]) { $ok = 1; last; }
  @d = @x;
  $p .= "/..";
}
unless ($ok) {
  print "$x[0]:$x[1]\n" if @x && !own($x[4]) && grep { $_ eq "." } @ARGV;
  exit 1;
}
for my $f (@ARGV) {
  sysopen(my $h, $f, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  if (@s && !own($s[4])) {
    print "$s[0]:$s[1]\n";
  } elsif (@s && (-d _ || (-f _ && $s[3] == 1))) {
    if (chown($u, $g, $h) && $gw && ($s[2] & 0200) && !($s[2] & 020) && !(-f _ && ($s[2] & 06000))) {
      chmod(($s[2] & 07777) | 020, $h);
    }
  }
  close($h);
}
exit 0;'
# owner[:group] as chown takes it (names; an empty owner or no group keeps
# that id) printed as the "uid gid" _ACCT_REOWN_PL takes (-1 kept); nothing
# when a name does not resolve.
_satellite_ids() {
  local _u=-1 _g=-1
  [ -z "${1%%:*}" ] || _u=$(id -u -- "${1%%:*}" 2> /dev/null)
  if [[ "${1}" == *:* ]]; then
    _g=$(getent group "${1#*:}" 2> /dev/null | cut -d: -f3)
  fi
  [[ "${_u}" =~ ^(-1|[0-9]+)$ && "${_g}" =~ ^(-1|[0-9]+)$ ]] || return 1
  echo "${_u} ${_g}"
}
# As _satellite_reown_here, through _SAT_REOWN_OWN_PL: only what root or
# one of the instance's own identities owns (_acct_walk_uids) is handed
# over, and nothing below a directory another user owns. Prints dev:ino of
# each entry left for another owner.
_satellite_reown_own_here() {
  local _u _g _o _s=""
  # = first: only the account's identities and its recorded removed ones
  # (_acct_walk_uids), never another number no user has (the control folder)
  [ "${1}" = "=" ] && { _s="="; shift; }
  read -r _u _g <<< "$(_satellite_ids "${1}")"
  [ -n "${_g}" ] || return 1
  _o=$(_acct_walk_uids "${_USER}") || return 1
  shift
  perl -e "${_SAT_REOWN_OWN_PL}" -- "${_s}${_o}" "${_u}" "${_g}" . \
    && env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 "$@" \
      \( -type d -o -type f \) \
      -execdir perl -e "${_SAT_REOWN_OWN_PL}" -- "${_s}${_o}" "${_u}" "${_g}" {} +
}
# The control directory on install and upgrade (run inside it): fpm.info
# and cli.info where missing (cli.info from a regular fpm.info), the README
# and this serial's stamp on its first pass, at install the release pass's
# defaults where the owner has none, the tree handed to the main
# login as _satellite_reown_own_here hands it (never a link, nor a file the
# login hard-linked there, nor what another user owns: the login can rename
# into it what another account left group-writable).
_satellite_ctrl_make_here() {
  local _v
  [ -e ./fpm.info ] || _acct_put_here fpm.info "${_PHP_FPM_VERSION}"
  if [ ! -e ./cli.info ]; then
    _v=""
    [ -e ./fpm.info ] && _v="$(_acct_read_here fpm.info)"
    _acct_put_here cli.info "${_v:-${_PHP_CLI_VERSION}}"
  fi
  if [ ! -e "./.ctrl.${_tRee}.${_xSrl}.pid" ] \
    && [ -e "/home/${_USER}.ftp/clients" ]; then
    if [ -e "/var/xdrago/conf/control-readme.txt" ]; then
      ( umask 022
        cp -T --no-preserve=mode --remove-destination \
          /var/xdrago/conf/control-readme.txt ./README.txt ) &> /dev/null
    fi
    rm -f -- ./.ctrl.*
    _acct_put_here ".ctrl.${_tRee}.${_xSrl}.pid" OK
  fi
  # An account made by this pass never held the FastTrack.info that BOA
  # wrote by default before 2024: the release pass removes that one once,
  # where this marker is missing, and must never take a FastTrack.info
  # the account's owner puts here.
  if [ "${_STATUS}" = "INIT" ] && [ ! -e ./.disFastTrack.pid ]; then
    _acct_put_here .disFastTrack.pid OK
  fi
  # The release pass's two defaults, by its rules (BOA.sh.txt _ctrl_seed_here):
  # it seeds each account once per release, so an account made after it would
  # wait for the next one, its Delete and Migrate safety copies taking the
  # classic dump meanwhile (only MyQuick.info sends them to the fast dumps).
  # At install only: what an existing account holds is the owner's choice.
  if [ "${_STATUS}" = "INIT" ]; then
    if [ ! -e ./MyQuick.info ] && [ ! -e ./MyClassic.info ]; then
      _acct_put_here MyQuick.info ON
    fi
    if [ ! -e ./FastTrack.info ] && [ ! -e ./ClassicTrack.info ]; then
      _acct_put_here ClassicTrack.info ON
    fi
  fi
  # an account still on the box-wide group gets group root here, as the ltd
  # worker gives it (_ltd_ctrl_shut): what the login makes in this
  # set-group-ID tree is then never writable by another account's login
  if [ "${_ACCG:-users}" = "${_USER}" ]; then
    _satellite_reown_own_here = "${_USER}.ftp:${_ACCG}" > /dev/null
  else
    _satellite_reown_own_here = "${_USER}.ftp:root" > /dev/null
  fi
}

#
# The instance user owns the rest of the account (log/, .drush/, tools/,
# .ssh/, the hostmaster tree), so any name there can be a link or a FIFO too.
# Root reads, writes, copies, edits and sets modes there only through these,
# run inside the real directory (_acct_in_real_dir), beside the shared
# _acct_* helpers.
#
# A mode set on names in the current (pinned) directory, never through a
# link: each name is opened without following one and without blocking on a
# FIFO, checked to be the expected type and changed through the open handle.
# Run it inside a pinned directory or from find -execdir: O_NOFOLLOW covers
# the last name only. Args: f|d (regular file or directory), the mode
# (octal), the names.
# A directory keeps its set-user-ID and set-group-ID bits unless the mode has
# five digits (02775, 00755), as chmod(1) does with a numeric mode. A regular
# file is changed only while it has a single link: a hard link the account
# planted or renamed over a name is never given the mode.
_SAT_NOFOLLOW_CHMOD_PL='use Fcntl;
my ($t, $ms) = (shift @ARGV, shift @ARGV);
my ($m, $k) = (oct($ms), length($ms) < 5 ? 06000 : 0);
for my $f (@ARGV) {
  sysopen(my $h, $f, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  if ($t eq "f" && -f _ && $s[3] == 1) {
    chmod($m, $h);
  } elsif ($t eq "d" && -d _) {
    chmod($m | ($s[2] & $k), $h);
  }
  close($h);
}'
_satellite_chmod_nofollow() {
  local _t="${1}" _m="${2}"
  shift 2
  [ "$#" -gt 0 ] || return 0
  perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" "${_t}" "${_m}" "$@" 2> /dev/null
}
# ./$1 in the current (pinned) directory made from stdin: a fresh file
# created exclusively (0600 until it is complete), handed to $3 (owner:group,
# names or numbers; empty leaves it root's) and given the mode $2, both
# through the handle that created it (_ACCT_PUT_MODE_PL), and renamed over
# the name, so a link or a FIFO put at the name is replaced, never followed
# or opened, and nothing is handed over or moded by name.
_satellite_put_stdin_here() {
  local _t="./.${1}.put.$$.${RANDOM}" _u=-1 _g=-1
  if [ -n "${3}" ]; then
    _u="${3%%:*}"
    _g="${3#*:}"
    [[ "${_u}" =~ ^[0-9]+$ ]] || _u=$(id -u -- "${_u}" 2> /dev/null)
    [[ "${_g}" =~ ^[0-9]+$ ]] \
      || _g=$(getent group "${_g}" 2> /dev/null | cut -d: -f3)
    [[ "${_u}" =~ ^[0-9]+$ && "${_g}" =~ ^[0-9]+$ ]] || return 1
  fi
  rm -f -- "${_t}"
  if perl -e "${_ACCT_PUT_MODE_PL}" "${_t}" "${_u}" "${_g}" "${2:-0644}" \
    2> /dev/null && mv -f -T -- "${_t}" "./${1}"; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# The current (pinned) directory and everything below it handed to $1
# (owner[:group], as chown -R took it) through _ACCT_REOWN_PL, from the
# directory find walked (-execdir): each directory and each regular file
# with a single link, never a link, a FIFO, a socket or a hard-linked file,
# so a hard link the account planted in the tree is never handed over.
# Further arguments are find tests put in front of the walk (a prune).
_satellite_reown_here() {
  local _u _g
  read -r _u _g <<< "$(_satellite_ids "${1}")"
  [ -n "${_g}" ] || return 1
  shift
  perl -e "${_ACCT_REOWN_PL}" -- "${_u}" "${_g}" . \
    && env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 "$@" \
      \( -type d -o -type f \) \
      -execdir perl -e "${_ACCT_REOWN_PL}" -- "${_u}" "${_g}" {} +
}
# The names given in the current (pinned) directory handed to $1
# (owner[:group]) through _ACCT_REOWN_PL, as chown or chgrp handed them,
# except a link, a FIFO, a socket or a hard-linked file.
_satellite_reown_names_here() {
  local _u _g
  read -r _u _g <<< "$(_satellite_ids "${1}")"
  [ -n "${_g}" ] || return 1
  shift
  perl -e "${_ACCT_REOWN_PL}" -- "${_u}" "${_g}" "$@"
}
# The current (pinned) directory and every directory below it set to $1,
# every regular file below it to $2, as find -type d|f -exec chmod set them,
# each through a handle opened without following a link, from the
# directory find walked (-execdir); a hard-linked file is left alone.
_satellite_modes_walk_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  _satellite_chmod_nofollow d "${1}" .
  find . -mindepth 1 -type d \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" d "${1}" {} +
  find . -mindepth 1 -type f \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" f "${2}" {} +
)
#
# Update web user.
_satellite_web_user_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_web_user_update"
    _debug_proc
  fi
  _isTest="${_WEB}"
  _isTest=${_isTest//[^a-z0-9]/}
  if [ ! -z "${_isTest}" ]; then
    _T_HD="/home/${_WEB}/.drush"
    _T_TP="/home/${_WEB}/.tmp"
    _T_TS="/home/${_WEB}/.aws"
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "DEBUG: ${_WEB} in _satellite_web_user_update A"
    fi
    # /home is root's, so the home itself cannot be swapped; every name in it
    # is the web user's (a compromised site in the pool can plant one at any
    # moment): past the link strip, root works on .lock, .drush and the stamp
    # only inside the real directories, creating files exclusively
    _T_HR="$(cd -P -- /home 2> /dev/null && /bin/pwd -P)/${_WEB}"
    # held off only by a lock an update wrote: a regular root file with one
    # link at .lock younger than an hour; a name the web user planted there
    # (a hard link to a file root owns included), or a lock an interrupted
    # pass left, is replaced by this update's own
    _T_LK=NO
    if [ -f "/home/${_WEB}/.lock" ] && [ ! -L "/home/${_WEB}/.lock" ] \
      && [ "$(stat -c '%u %h' -- "/home/${_WEB}/.lock" 2> /dev/null)" = "0 1" ] \
      && [ -n "$(find "/home/${_WEB}/.lock" -maxdepth 0 -mmin -60 2> /dev/null)" ]; then
      _T_LK=YES
    fi
    if [ -d "/home/${_WEB}/" ] && [ ! -L "/home/${_WEB}" ] && [ "${_T_LK}" = "NO" ]; then
      chattr -i /home/${_WEB} &> /dev/null
      for _t_n in .drush .tmp .aws .lock; do
        if [ -L "/home/${_WEB}/${_t_n}" ]; then
          rm -f "/home/${_WEB}/${_t_n}"
        fi
      done
      mkdir -p /home/${_WEB}/.{tmp,drush,aws}
      ( cd -P -- "/home/${_WEB}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_T_HR}" ] || exit 0
        rm -f -- ./.lock
        echo | dd of=./.lock conv=excl status=none 2> /dev/null )
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "DEBUG: ${_WEB} in _satellite_web_user_update B"
        _msg "DEBUG: ARG1 is $1 in _satellite_web_user_update B"
      fi
      _isTest="$1"
      _isTest=${_isTest//[^a-z0-9]/}
      if [ ! -z "${_isTest}" ]; then
        _T_PV=$1
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "DEBUG: _T_PV is ${_T_PV} in _satellite_web_user_update C"
        fi
      fi
      # the stamp records the pool version the user was set up for (FPM runs
      # on its version's ini and the pool's own temp paths); the php.ini kept
      # beside it is a placeholder naming no PHP version, which the Octopus
      # and ltd worker of earlier releases read as the web user being in
      # place (without one they make it anew, home included). Its text is the
      # ltd worker's _DRUSH_INI_PLACEHOLDER, byte for byte.
      if [ -z "${_T_PV}" ] || [ ! -e "/opt/php${_T_PV}/etc/php${_T_PV}.ini" ]; then
        _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
        for e in ${_PHP_V}; do
          if [ -e "/opt/php${e}/etc/php${e}.ini" ]; then
            _T_PV=${e}
            break
          fi
        done
      fi
      # the placeholder and the stamp are put as the web user's from the
      # start (0444 and 0644, owner and mode set through the handle that
      # created them, _satellite_put_stdin_here), and the flag on php.ini is
      # changed through a handle (_ACCT_CHATTR_PL): a hard link the web user
      # renames over either name is never handed over or locked
      ( cd -P -- "${_T_HD}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_T_HR}/.drush" ] || exit 0
        chattr -i . 2> /dev/null
        [ -f ./php.ini ] && [ ! -L ./php.ini ] \
          && perl -e "${_ACCT_CHATTR_PL}" - ./php.ini 2> /dev/null
        # a link the web user put at the name goes first (unlink never
        # follows it); a released copy of this upkeep wrote through one
        [ -L ./php.ini ] && rm -f -- ./php.ini
        if [ ! -e ./php.ini ] && [ ! -L ./php.ini ]; then
          printf '%s\n' "; no per-account php.ini: the CLI runs on the global ini (kept for older releases)" \
            | _satellite_put_stdin_here php.ini 0444 "${_WEB}:www-data"
        fi
        if [ ! -z "${_T_PV}" ]; then
          rm -f -- ./.ctrl.php*
          echo | _satellite_put_stdin_here ".ctrl.php${_T_PV}.${_xSrl}.pid" \
            0644 "${_WEB}:www-data"
        fi )
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "DEBUG: _T_PV is ${_T_PV} in _satellite_web_user_update D"
      fi
      chmod 700 /home/${_WEB}/
      # handed over as chown -R did, from inside the real home, never a
      # link or a file the web user hard-linked there (_satellite_reown_here)
      _acct_in_real_dir "/home/${_WEB}" _satellite_reown_here "${_WEB}:www-data"
      ( cd -P -- "${_T_HD}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_T_HR}/.drush" ] || exit 0
        chmod 550 .
        chattr +i . 2> /dev/null
        [ -f ./php.ini ] && [ ! -L ./php.ini ] \
          && perl -e "${_ACCT_CHATTR_PL}" + ./php.ini 2> /dev/null )
      ( cd -P -- "/home/${_WEB}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_T_HR}" ] || exit 0
        rm -f -- ./.lock )
      chattr +i /home/${_WEB}/
    fi
  fi
}

#
# The numbers of the account's removed identities, root's alone, one a line
# in /data/conf/acct-uids/<oN>.gone (0600). Root's readers take a file whose
# owner no user has as the account's own only when its number is listed here
# (_acct_walk_uids): a removed login of another account leaves files under
# such a number too. The ltd worker and the Octopus upgrade write a number
# before deluser frees it, and take it off every other account's list, since
# this account holds it now.
_acct_gone_write() {
  local _f="${1}" _t="${1}.tmp.$$" _rc
  rm -f -- "${_t}"
  # grep says 1 for no line (an empty list), 2 for a failed read or write
  ( umask 077; printf '%s\n' "${2}" | grep -E '^[1-9][0-9]*( [0-9]+)?$' > "${_t}" )
  _rc=$?
  if [ "${_rc}" -le 1 ] && [ -f "${_t}" ] && [ ! -L "${_t}" ]; then
    chown root:root "${_t}" && chmod 0600 "${_t}" && mv -f -T -- "${_t}" "${_f}" && return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# A number freed for an account identity is listed in
# /data/conf/acct-uids/.unswept (root's, 0600) until the nightly sweep has
# handed over what it still owns on the server's own filesystems (a file
# left in another account's open folder, in /tmp). The list, when first
# made, takes every recorded number no user has: those were freed before it
# existed and nothing has swept them. The sweep only tidies: a walk of
# folders other users can rename into never proves a number owns nothing,
# so no number goes to another account because the sweep found nothing
# (_acct_pick_uid).
_acct_unswept_seed() {
  local _f _u
  for _f in /data/conf/acct-uids/*.gone; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    while IFS= read -r _u; do
      [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
      getent passwd "${_u}" > /dev/null 2>&1 || echo "${_u}"
    done < "${_f}"
  done
  return 0
}
# The list is read and written under its lock. Every add also names the
# number in .unswept.again, which the nightly sweep empties as it starts: a
# number freed again while the sweep walks stays listed.
_acct_unswept_add() {
  local _u="${1}" _d=/data/conf/acct-uids _f _c
  [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || return 1
  mkdir -p "${_d}" && chown root:root "${_d}" && chmod 0711 "${_d}" || return 1
  _f="${_d}/.unswept"
  (
    flock -w 60 9 || exit 1
    _c=$(cat -- "${_d}/.unswept.again" 2> /dev/null)
    _acct_gone_write "${_d}/.unswept.again" "$(printf '%s\n%s\n' "${_c}" "${_u}" | sort -un)" || exit 1
    if [ -f "${_f}" ] && [ ! -L "${_f}" ]; then
      grep -qx -- "${_u}" "${_f}" && exit 0
      _c=$(cat -- "${_f}") || exit 1
    else
      _c=$(_acct_unswept_seed)
    fi
    _acct_gone_write "${_f}" "$(printf '%s\n%s\n' "${_c}" "${_u}" | sort -un)"
  ) 9> "${_d}/.unswept.lock"
}
_acct_gone_add() {
  local _a="${1}" _u="${2}" _d=/data/conf/acct-uids _f _r=0
  [[ "${_a}" =~ ^[a-z0-9-]+$ && "${_u}" =~ ^[1-9][0-9]*$ ]] || return 1
  mkdir -p "${_d}" && chown root:root "${_d}" && chmod 0711 "${_d}" || return 1
  for _f in "${_d}"/*.gone; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    [ "${_f}" = "${_d}/${_a}.gone" ] && continue
    grep -qx -- "${_u}" "${_f}" || continue
    _acct_gone_write "${_f}" "$(grep -vx -- "${_u}" "${_f}")"
  done
  _f="${_d}/${_a}.gone"
  if ! grep -qsx -- "${_u}" "${_f}"; then
    _acct_gone_write "${_f}" "$( { cat -- "${_f}" 2> /dev/null; echo "${_u}"; } | sort -un)" || _r=1
  fi
  # held back from every other account's next identity (_acct_pick_uid)
  _acct_unswept_add "${_u}" || _r=1
  return "${_r}"
}
# The numbers of an account that is gone (boa cleanup purge, or one removed
# some other way, which the ltd worker's prune finds by its records) are
# listed in /data/conf/acct-uids/.purged, each with the time it joined, and
# in .unswept: no account takes one, except as the last resort when no other
# number is free and the nightly sweep has walked it, the oldest first
# (_acct_pick_uid).
_acct_purged_add() {
  local _d=/data/conf/acct-uids _u _c _n="" _now _r=0
  _now=$(date +%s)
  for _u in "$@"; do
    [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
    grep -qx -- "${_u}" <<< "${_n}" || _n="${_n}${_u}"$'\n'
  done
  [ -n "${_n}" ] || return 0
  mkdir -p "${_d}" && chown root:root "${_d}" && chmod 0711 "${_d}" || return 1
  (
    flock -w 60 9 || exit 1
    _c=$(cat -- "${_d}/.purged" 2> /dev/null)
    # a number added again was freed again: it takes the current time
    _acct_gone_write "${_d}/.purged" "$(while read -r _u _t; do
        [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
        grep -qx -- "${_u}" <<< "${_n}" || echo "${_u} ${_t}"
      done <<< "${_c}"
      while IFS= read -r _u; do
        [ -n "${_u}" ] && echo "${_u} ${_now}"
      done <<< "${_n}")"
  ) 9> "${_d}/.unswept.lock" || _r=1
  while IFS= read -r _u; do
    [ -n "${_u}" ] || continue
    _acct_unswept_add "${_u}" || _r=1
  done <<< "${_n}"
  return "${_r}"
}
# The records of an earlier account of the name $1, which passwd no longer
# has (removed other than by boa cleanup purge, its name made again before
# the ltd worker's prune saw it gone): its recorded numbers and its
# identities' (the uid list) that no user has stay held for no account
# (_acct_purged_add) and both records go, so a new account of the name
# never takes what the earlier one left as its own. An account in passwd
# (an upgrade) keeps them, and nothing goes while passwd does not answer.
_acct_gone_retire() {
  local _a="${1}" _d=/data/conf/acct-uids _c="" _x _u _gone=""
  [[ "${_a}" =~ ^[a-z0-9-]+$ ]] || return 1
  getent passwd root > /dev/null 2>&1 || return 0
  id -u -- "${_a}" > /dev/null 2>&1 && return 0
  if [ -f "${_d}/${_a}.gone" ] && [ ! -L "${_d}/${_a}.gone" ]; then
    _c=$(cat -- "${_d}/${_a}.gone") || return 1
  fi
  if [ -f "${_d}/${_a}" ] && [ ! -L "${_d}/${_a}" ]; then
    _x=$(tr ',' '\n' < "${_d}/${_a}") || return 1
    _c="${_c}"$'\n'"${_x}"
  fi
  [ -n "${_c//[[:space:]]/}" ] || return 0
  while IFS= read -r _u; do
    [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
    getent passwd "${_u}" > /dev/null 2>&1 && continue
    _gone="${_gone} ${_u}"
  done <<< "${_c}"
  # shellcheck disable=SC2086
  _acct_purged_add ${_gone} && rm -f -- "${_d}/${_a}.gone" "${_d}/${_a}"
}
# The number a new identity of account $2 is made under, the highest of
# those that fit first ($1 high, as useradd -r picks one) or the lowest ($1
# low, as adduser --system does), among the system uids no user has and no
# process or thread runs as (real, effective, saved or file system uid): a
# number the account itself freed (<oN>.gone) before any other, then one no
# account holds (in no other account's record, not waiting for the sweep in
# .unswept, not a gone account's in .purged); only when none is left, the
# number of a gone account the sweep has walked and no account has recorded
# since, the oldest first, with status 2. A number freed from a live account is never given to another:
# what it left outside the account's trees would be that account's, and no
# walk proves it left nothing. Status 1, and nothing, when the range, the
# users or the processes cannot be read or no number is free. A name that
# cannot be an account's takes no number back.
_acct_pick_uid() {
  local IFS=$' \t\n'
  local _w="${1}" _a="${2}" _lo="" _hi="" _um="" _k _v _u _f _t _old="" _oldt=""
  local _d=/data/conf/acct-uids _uns=""
  local _pso=NO
  local -A _h=() _l=() _own=() _g=()
  [[ "${_a}" =~ ^[a-z0-9-]+$ ]] || _a=""
  case "${_w}" in
    high)
      while read -r _k _v _; do
        _v="${_v%%#*}"
        case "${_k}" in
          SYS_UID_MIN) _lo="${_v}" ;;
          SYS_UID_MAX) _hi="${_v}" ;;
          UID_MIN) _um="${_v}" ;;
        esac
      done < <(grep -E '^[[:space:]]*(SYS_)?UID_M(IN|AX)[[:space:]]' /etc/login.defs 2> /dev/null)
      [ -n "${_lo}" ] || _lo=101
      if [ -z "${_hi}" ]; then
        [[ "${_um}" =~ ^[1-9][0-9]*$ ]] && _hi=$(( _um - 1 )) || _hi=999
      fi
      ;;
    low)
      while IFS='=' read -r _k _v; do
        _k="${_k//[[:space:]]/}"
        _v="${_v%%#*}"
        _v="${_v//[[:space:]\"\']/}"
        case "${_k}" in
          FIRST_SYSTEM_UID) _lo="${_v}" ;;
          LAST_SYSTEM_UID) _hi="${_v}" ;;
        esac
      done < <(grep -E '^[[:space:]]*(FIRST|LAST)_SYSTEM_UID[[:space:]]*=' /etc/adduser.conf 2> /dev/null)
      [ -n "${_lo}" ] || _lo=100
      [ -n "${_hi}" ] || _hi=999
      ;;
    *) return 1 ;;
  esac
  [[ "${_lo}" =~ ^[1-9][0-9]*$ && "${_hi}" =~ ^[1-9][0-9]*$ ]] || return 1
  [ "${_lo}" -le "${_hi}" ] || return 1
  while IFS=: read -r _k _v _u _; do
    [[ "${_u}" =~ ^[0-9]+$ ]] && _h[${_u}]=1
  done < <(getent passwd 2> /dev/null)
  # no passwd read, no pick: every number would look free
  [ -n "${_h[0]:-}" ] || return 1
  for _u in $(ps -eL -o ruid= -o euid= -o suid= -o fsuid= 2> /dev/null); do
    [[ "${_u}" =~ ^[0-9]+$ ]] || continue
    _h[${_u}]=1
    [ "${_u}" = "0" ] && _pso=YES
  done
  # no process list read, no pick: a number something runs as would look free
  [ "${_pso}" = "YES" ] || return 1
  for _f in "${_d}"/*.gone; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    while IFS= read -r _u; do
      [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
      _g[${_u}]=1
      if [ -n "${_a}" ] && [ "${_f}" = "${_d}/${_a}.gone" ]; then
        _own[${_u}]=1
      else
        _l[${_u}]=1
      fi
    done < "${_f}"
  done
  # (no list yet: every number it would take is in a record above)
  if [ -f "${_d}/.unswept" ] && [ ! -L "${_d}/.unswept" ]; then
    _uns=$(cat -- "${_d}/.unswept") || return 1
  fi
  while IFS= read -r _u; do
    [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
    [ -n "${_own[${_u}]:-}" ] || _l[${_u}]=1
  done <<< "${_uns}"
  while read -r _u _t; do
    [[ "${_u}" =~ ^[1-9][0-9]*$ ]] && _l[${_u}]=1
  done 2> /dev/null < "${_d}/.purged"
  if [ "${_w}" = "high" ]; then
    for (( _u = _hi; _u >= _lo; _u-- )); do
      [ -n "${_own[${_u}]:-}" ] && [ -z "${_h[${_u}]:-}" ] && { echo "${_u}"; return 0; }
    done
    for (( _u = _hi; _u >= _lo; _u-- )); do
      [ -n "${_h[${_u}]:-}${_l[${_u}]:-}${_own[${_u}]:-}" ] || { echo "${_u}"; return 0; }
    done
  else
    for (( _u = _lo; _u <= _hi; _u++ )); do
      [ -n "${_own[${_u}]:-}" ] && [ -z "${_h[${_u}]:-}" ] && { echo "${_u}"; return 0; }
    done
    for (( _u = _lo; _u <= _hi; _u++ )); do
      [ -n "${_h[${_u}]:-}${_l[${_u}]:-}${_own[${_u}]:-}" ] || { echo "${_u}"; return 0; }
    done
  fi
  # the last resort: a gone account's number the sweep has walked, never one
  # an account has recorded since; without the list nothing counts as walked
  [ -f "${_d}/.unswept" ] && [ ! -L "${_d}/.unswept" ] || return 1
  while read -r _u _t; do
    [[ "${_u}" =~ ^[1-9][0-9]*$ && "${_t}" =~ ^[0-9]+$ ]] || continue
    [ "${_u}" -ge "${_lo}" ] && [ "${_u}" -le "${_hi}" ] || continue
    [ -z "${_h[${_u}]:-}${_g[${_u}]:-}" ] || continue
    grep -qx -- "${_u}" <<< "${_uns}" && continue
    if [ -z "${_oldt}" ] || [ "${_t}" -lt "${_oldt}" ]; then
      _old="${_u}"
      _oldt="${_t}"
    fi
  done 2> /dev/null < "${_d}/.purged"
  [ -n "${_old}" ] || return 1
  echo "${_old}"
  return 2
}
# Make an identity of account $2 under the number _acct_pick_uid gives ($1
# high, then the rest is a useradd -r command, or low, an adduser --system
# one), the name last. A number taken meanwhile is picked again. A gone
# account's number given as the last resort is said in the incident log.
# With no number to pick nothing is made, since the tool alone could take a
# number another account freed: the incident log says so (and the ltd
# worker mails it once a day), and the next pass tries again.
_acct_new_identity() {
  local _w="${1}" _a="${2}" _o _n _i _r _m _p
  shift 2
  case "${_w}" in
    high) _o="-u" ;;
    low) _o="--uid" ;;
    *) return 1 ;;
  esac
  [ "$#" -ge 2 ] || return 1
  for _i in 1 2 3; do
    _n=$(_acct_pick_uid "${_w}" "${_a}")
    _p=$?
    [ "${_p}" -eq 0 ] || [ "${_p}" -eq 2 ] || break
    "${@:1:$#-1}" "${_o}" "${_n}" "${@: -1}"
    _r=$?
    if [ "${_r}" -eq 0 ]; then
      if [ "${_p}" -eq 2 ]; then
        _m="${_a}: ${*: -1} made under ${_n}, a number of an account that is gone: no other was free"
        mkdir -p /var/log/boa
        echo "$(date) ${_m}" >> /var/log/boa/manage_ltd.incident.log
      fi
      return 0
    fi
    # failed for another reason than its number (refused, or made and then
    # failed): as the tool alone would
    _m=$(getent passwd "${_n}" 2> /dev/null) || return "${_r}"
    [ "${_m%%:*}" = "${*: -1}" ] && return "${_r}"
  done
  _m="${_a}: no uid free of other accounts' removed identities for ${*: -1}, not made"
  if declare -F _ltd_notice > /dev/null 2>&1; then
    _ltd_notice "uid-hold-${_a}" "${_m}" "" > /dev/null
  else
    mkdir -p /var/log/boa
    echo "$(date) ${_m}" >> /var/log/boa/manage_ltd.incident.log
  fi
  return 1
}
# ./$1 in the current (pinned) directory removed as rm -rf removed it,
# through _ACCT_RM_OWN_PL: only what root or the instance's own identities
# own (_acct_walk_uids), never through a link, and nothing below a directory
# another user owns. Prints dev:ino of each entry left for another owner.
_satellite_rm_own_here() {
  local _o
  [ -e "./${1}" ] || [ -L "./${1}" ] || return 0
  _o=$(_acct_walk_uids "${_USER}") || return 0
  perl -e "${_ACCT_RM_OWN_PL}" -- r "${_o}" - "./${1}" 2> /dev/null
  return 0
}
#
# The instance user's clients/ (the current, pinned directory) cleaned: the
# legacy client dirs removed, each client's backups/ removed inside that
# client's real directory, dangling links dropped by find, which walks
# without following a link; nothing is reached through a link put at
# clients or at a client name. Only what root or the instance's own
# identities own is removed (_satellite_rm_own_here): the account can rename
# into clients/ what another account left group-writable. Prints dev:ino of
# each entry left because another user owns it.
_satellite_clients_clean_here() {
  local _c
  _satellite_rm_own_here admin
  _satellite_rm_own_here omega8ccgmailcom
  _satellite_rm_own_here nocomega8cc
  for _c in ./*; do
    [ -d "${_c}" ] && [ ! -L "${_c}" ] || continue
    _acct_in_real_dir "$(/bin/pwd -P)/${_c#./}" _satellite_rm_own_here backups
  done
  find . -xdev -mindepth 1 -xtype l -delete 2> /dev/null
  return 0
}
# The names given (./name) in the current (pinned) directory removed as
# rm -f removed them (a link as a link, never a directory), through
# _ACCT_RM_OWN_PL: only what root or the instance's own identities own
# (_acct_walk_uids), and nothing in a directory another user owns. Prints
# dev:ino of each entry left for another owner, the directory itself when
# it is another user's.
_satellite_unlink_own_here() {
  local _o
  _o=$(_acct_walk_uids "${_USER}") || return 0
  perl -e "${_ACCT_RM_OWN_PL}" -- h "${_o}" - "$@" 2> /dev/null
  return 0
}
# Every entry below the current (pinned) directory older than $1 days removed
# as find -mindepth 1 -mtime +$1 -execdir rm -rf removed it, the top-level
# dot names too, through _ACCT_RM_OWN_PL: only what root or the instance's
# own identities own (_acct_walk_uids), never through a link, and nothing
# below a directory another user owns. Prints dev:ino of each entry left for
# another owner.
_satellite_aged_rm_own_here() {
  local _o
  _o=$(_acct_walk_uids "${_USER}") || return 0
  perl -e "${_ACCT_RM_OWN_PL}" -- a "${_o}" "${1}" 2> /dev/null
  return 0
}

# As _SAT_NOFOLLOW_CHMOD_PL, given first the comma-separated uids it acts
# for (_acct_walk_uids; a uid no passwd entry names counts too, sub own): a
# name another named uid owns keeps its mode, and nothing is changed unless
# the current directory and every directory above it, up to /, are owned by
# those uids, read through '..' from where find stands.
# The account's identities can rename into their trees what another account
# left group-writable, a whole directory with everything nested in it, and
# nothing below such a directory is changed. Prints dev:ino of each name
# another uid owns, and, given . as a name, of the directory another uid
# owns above the place when it is refused; status 1 when it is. A list
# with '-' first (the Verify fixers' deny list) names the uids it never
# acts for.
_SAT_CHMOD_OWN_PL='use Fcntl;
my ($o, $t, $ms) = (shift @ARGV, shift @ARGV, shift @ARGV);
my $deny = $o =~ s/^-// ? 1 : 0;
my %own = map { $_ => 1 } grep { /^[0-9]+$/ } split(/,/, $o);
sub own { my $u = shift; return (exists $own{$u} ? 0 : 1) if $deny; unless (exists $own{$u}) { local $! = 0; $own{$u} = defined(getpwuid($u)) ? 0 : ($! == 0 || $!{ENOENT} || $!{ESRCH} || $!{EBADF} || $!{EPERM}) ? 1 : 0; } return $own{$u}; }
my ($p, $ok, @d, @x) = (".", 0);
for (1 .. 256) {
  @x = stat($p) or last;
  last unless own($x[4]);
  if (@d && $x[0] == $d[0] && $x[1] == $d[1]) { $ok = 1; last; }
  @d = @x;
  $p .= "/..";
}
unless ($ok) {
  print "$x[0]:$x[1]\n" if @x && !own($x[4]) && grep { $_ eq "." } @ARGV;
  exit 1;
}
my ($m, $k) = (oct($ms), length($ms) < 5 ? 06000 : 0);
for my $f (@ARGV) {
  sysopen(my $h, $f, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  if (@s && !own($s[4])) {
    print "$s[0]:$s[1]\n";
  } elsif (@s && $t eq "f" && -f _ && $s[3] == 1) {
    chmod($m, $h);
  } elsif (@s && $t eq "d" && -d _) {
    chmod($m | ($s[2] & $k), $h);
  }
  close($h);
}
exit 0;'
# uid:gid and mode of ./$1 in the current (pinned) directory when it is a
# regular file _acct_read_here reads whole (1 MiB at most); fails otherwise.
_satellite_stat_here() {
  local _o _m _s
  [ -f "./${1}" ] && [ ! -L "./${1}" ] || return 1
  read -r _o _m _s <<< "$(stat -c '%u:%g %a %s' -- "./${1}" 2> /dev/null)"
  [ -n "${_s}" ] && [ "${_s}" -le 1048576 ] || return 1
  echo "${_o} ${_m}"
}
# ./$2 in the current (pinned) directory made from the regular file ./$1 (the
# same name edits it in place), through the sed script $3 when given, with
# $1's owner and mode: what cp -a or sed -i did there, without following a
# link or opening a FIFO at either name.
_satellite_copy_here() {
  local _st
  _st="$(_satellite_stat_here "${1}")" || return 1
  _acct_read_here "${1}" | sed -e "${3:-}" \
    | _satellite_put_stdin_here "${2}" "${_st#* }" "${_st%% *}"
}
# The sed script $1 applied as _satellite_copy_here applies it to every name
# the glob $2 matches in the current (pinned) directory, expanded there.
_satellite_edit_all_here() (
  local _f
  shopt -s nullglob
  # shellcheck disable=SC2086
  for _f in ./${2}; do
    _satellite_copy_here "${_f#./}" "${_f#./}" "${1}"
  done
)
# The current (pinned) directory handed to $1 (owner:group) with the mode
# $2 (empty: its mode kept), through _SAT_REOWN_OWN_PL: only when root or
# one of the instance's own identities (_acct_walk_uids) owns it and every
# directory above it. The account can rename to any name in its tree a
# directory another account left group-writable: such a directory keeps its
# owner and mode. Prints dev:ino of the directory left for another owner;
# status 1 when one is.
_satellite_own_dir_here() {
  local _u _g _o
  read -r _u _g <<< "$(_satellite_ids "${1}")"
  [ -n "${_g}" ] || return 1
  _o=$(_acct_walk_uids "${_USER}") || return 1
  perl -e "${_SAT_REOWN_OWN_PL}" -- "${_o}" "${_u}" "${_g}" . || return 1
  [ -z "${2}" ] || chmod "${2}" .
}
# The names after the type $1 (f or d) and the mode $2 in the current
# (pinned) directory given that mode through _SAT_CHMOD_OWN_PL: only what
# root or one of the instance's own identities owns (_acct_walk_uids), only
# while this directory and every one above it are, never through a link.
# Prints dev:ino of each entry left for another owner (given ., the
# directory above that refused the place).
_satellite_chmod_own_here() {
  local _o
  _o=$(_acct_walk_uids "${_USER}") || return 0
  perl -e "${_SAT_CHMOD_OWN_PL}" -- "${_o}" "$@" 2> /dev/null
  return 0
}
# One NOTE line for what the owner-checked helpers left to another owner:
# $1 the dev:ino lines they printed, each entry counted once though more
# than one of them met it, $2 the end of the sentence (how and where it was
# left). Nothing when none was left.
_satellite_left_note() {
  local _n
  _n=$(printf '%s\n' "${1}" | grep -E '^[0-9]+:[0-9]+$' | sort -u | grep -c .)
  [ "${_n}" -gt 0 ] || return 0
  _msg "${_STATUS} A: NOTE: ${_n} entries owned by another user left ${2}"
}
# The link ./$1 in the current (pinned) directory handed to $2 (owner[:group]
# names; an owner alone keeps the link's group), as chown -h handed it: made
# anew by that owner (setpriv) under a fresh name, to the same target, and
# renamed over the name, so nothing is chowned by name where the account
# could swap a file in for the link. Left as it is when it already has that
# owner or cannot be made so. Only the owner is compared: in a setgid
# directory a new link takes the directory's group whatever the maker's, and
# a link's group grants nothing, so comparing it would re-make the link on
# every pass.
_satellite_relink_here() {
  local _t="./.${1}.rln.$$.${RANDOM}" _l _u _g
  read -r _u _g <<< "$(_satellite_ids "${2}")"
  [ -L "./${1}" ] || return 1
  [ "${_g}" = "-1" ] && _g="$(stat -c %g -- "./${1}" 2> /dev/null)"
  [[ "${_u}" =~ ^[0-9]+$ && "${_g}" =~ ^[0-9]+$ ]] || return 1
  [ "$(stat -c '%u' -- "./${1}" 2> /dev/null)" = "${_u}" ] && return 0
  _l="$(readlink -- "./${1}")" && [ -n "${_l}" ] || return 1
  rm -f -- "${_t}"
  setpriv --reuid="${_u}" --regid="${_g}" --clear-groups \
    ln -s -- "${_l}" "${_t}" 2> /dev/null
  if [ -L "${_t}" ] && mv -f -T -- "${_t}" "./${1}"; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# One value of the account's hostmaster alias ($1 = the key and its closing
# quote, as root' or site_path'), parsed as before from a bounded read that
# never follows a link or blocks on a FIFO.
_satellite_hm_alias_get() {
  _acct_read_in "${_ROOT}/.drush" hostmaster.alias.drushrc.php \
    | grep "${1}" \
    | cut -d: -f2 \
    | awk '{ print $3}' \
    | sed "s/[\,']//g" 2>&1
}

# The control panel's own PHP switches (docs/cnf/barracuda.cnf), read from
# the box cnf as bash reads it: the last assignment wins, export, quotes
# and a trailing comment are tolerated, and a key that is not there yet
# (a box whose barracuda pass has not appended it) takes the shipped
# default, on. The children see them through the sealed include only.
_satellite_hm_switches() {
  local _k _v
  for _k in _HM_CLI_FLOOR _HM_FPM_POOL _HM_FPM_VERSION; do
    _v=$(grep -iE "^[[:space:]]*(export[[:space:]]+)?${_k}=" /root/.barracuda.cnf 2>/dev/null \
      | tail -n 1 | sed -E 's/^[^=]*=//; s/[[:space:]]+#.*$//' | tr -d "\"' " | tr -d '\n')
    printf -v "${_k}" '%s' "${_v}"
  done
  [ -z "${_HM_CLI_FLOOR}" ] && _HM_CLI_FLOOR=7.4
  [ -z "${_HM_FPM_POOL}" ] && _HM_FPM_POOL=YES
  export _HM_CLI_FLOOR _HM_FPM_POOL _HM_FPM_VERSION
}

# The PHP version (its digits) of the control panel's own pool, found by root
# for child B, which can neither list /opt nor read the box cnf: by where the
# pool's file lies, of two, while it moves, the older one. With none yet it is
# the one the limited-shell worker makes it on (_ltd_hm_pool): _HM_FPM_VERSION,
# else the box's _PHP_FPM_VERSION, a name that is the account's own version in
# an Octopus pass, each where it is installed; else the worker takes the newest
# there is, and this is empty.
_satellite_hm_pool_php() {
  local _f _e _v=""
  for _f in /opt/php*/etc/pool.d/"${_USER}".hm.conf; do
    [ -f "${_f}" ] || continue
    _e="${_f#/opt/php}"
    _e="${_e%%/*}"
    [[ "${_e}" =~ ^[0-9]+$ ]] || continue
    if [ -z "${_v}" ] || [ "${_e}" -lt "${_v}" ]; then
      _v="${_e}"
    fi
  done
  if [ -z "${_v}" ]; then
    _e=$(grep -iE "^[[:space:]]*(export[[:space:]]+)?_PHP_FPM_VERSION=" /root/.barracuda.cnf 2>/dev/null \
      | tail -n 1 | sed -E 's/^[^=]*=//; s/[[:space:]]+#.*$//' | tr -cd '0-9')
    for _v in "${_HM_FPM_VERSION//[^0-9]/}" "${_e}" ""; do
      [ -n "${_v}" ] && [ -x "/opt/php${_v}/bin/php" ] && break
    done
  fi
  _HM_POOL_PHP="${_v}"
}

# True when $1 names one of the account's own hostmaster roots
# (<root>/aegir/distro/<name>) or, with $2 = site, a site in one
# (.../<name>/sites/<site>). The alias is the account's file: a path read
# from it is used only there, and as root only through _acct_in_real_dir,
# which also refuses a link or a dot name on the way; otherwise it goes,
# quoted, to the account user's own shell, which reaches nothing more than
# the account itself can.
_satellite_hm_path_ok() {
  local _p="${1#"${_ROOT}/aegir/distro/"}"
  [ -n "${1}" ] && [ "${_p}" != "${1}" ] || return 1
  if [ "${2}" = "site" ]; then
    [[ "${_p}" =~ ^[^/]+/sites/[^/]+$ ]]
  else
    [[ "${_p}" =~ ^[^/]+$ ]]
  fi
}
_satellite_in_store() {
  local _k="${1}" _d="${2}" _r _s _m _top
  shift 2
  if [ ! -L "${_d}" ]; then
    _acct_in_real_dir "${_d}" "$@"
    return
  fi
  _r="$(CDPATH= cd -P -- "${_d}" 2> /dev/null && /bin/pwd -P)"
  _s="$(cd -P -- /data/disk 2> /dev/null && /bin/pwd -P)/${_USER}/static/files/"
  # The store on attached storage is /mnt/<mount>/files/<oN>/static/files,
  # the mount itself possibly nested, as migratefs accepts it under /mnt,
  # as the nightly decides it.
  case "${_r}" in
    ""|*[!A-Za-z0-9._/-]*) return 1 ;;
    "${_s}"?*)
      _top="${_r#"${_s}"}"
      ;;
    /mnt/?*/files/"${_USER}"/static/files/?*)
      _m="${_r%%/files/"${_USER}"/static/files/*}"
      case "${_m}" in
        */files/*|*/static/*) return 1 ;;
      esac
      _top="${_r#"${_m}"/files/"${_USER}"/static/files/}"
      ;;
    *) return 1 ;;
  esac
  case "${_k}:${_top}" in
    site:.*) return 1 ;;
  esac
  ( cd -P -- "${_r}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_r}" ] && "$@" )
}
# Run "$@" inside the real directory $1, as _acct_in_real_dir runs it, or,
# when $1 is a link into the account's files store (backups relocated onto
# the store, a site's files/ or private/ moved into it), inside the
# directory the link resolves to: only one in the account's own
# static/files, or in the store moved onto attached storage
# (/mnt/<mount>/files/<oN>/static/files). Any other link is refused. The
# backups link leads to the store's .backups by design; a site's store is
# never a dot-name right below the store root (BOA's own .backups,
# .backup-exports, .archived), so _satellite_in_site_store_dir refuses one.
_satellite_in_store_dir() {
  _satellite_in_store any "$@"
}
_satellite_in_site_store_dir() {
  _satellite_in_store site "$@"
}
# ./$1 in the current (pinned) directory made a directory where missing,
# then "${@:2}" run inside it as _acct_in_real_dir runs it: a link put at
# the name is never followed or entered.
_satellite_sub_here() {
  local _n="${1}"
  shift
  mkdir -p -- "./${_n}" 2> /dev/null
  _acct_in_real_dir "./${_n}" "$@"
}
# The command line $1 run by the instance user from its own home, with HOME
# set to it and the system PATH, whatever the calling environment holds
# (git reads its config from HOME): whatever a link in the account's tree
# leads to, it reaches only what that user may change.
_satellite_as_user() {
  su -s /bin/bash "${_USER}" \
    -c "cd ${_ROOT} && export HOME=${_ROOT} PATH=/usr/local/bin:/usr/bin:/bin && { ${1}; }"
}
# +i cleared on each regular file named, in the current (pinned) directory,
# through a handle (_ACCT_CHATTR_PL): never through a link, nor on a file
# the account hard-linked or renamed over the name.
_satellite_unlock_here() {
  local _f
  for _f in "$@"; do
    [ -f "./${_f}" ] && [ ! -L "./${_f}" ] \
      && perl -e "${_ACCT_CHATTR_PL}" - "./${_f}" &> /dev/null
  done
  return 0
}
# The current (pinned) platforms/ of a main login and each entry in it
# locked ($1 = +i) or unlocked (-i): a directory entry from inside it (on
# '.', once entered as the real directory), a regular file through a handle
# (_ACCT_CHATTR_PL, a single link only); a link is left alone.
_satellite_chattr_all_here() {
  local _e
  chattr "${1}" . &> /dev/null
  for _e in ./*; do
    if [ -d "${_e}" ] && [ ! -L "${_e}" ]; then
      _acct_in_real_dir "${_e}" chattr "${1}" . &> /dev/null
    elif [ -f "${_e}" ] && [ ! -L "${_e}" ]; then
      perl -e "${_ACCT_CHATTR_PL}" "${1%i}" "${_e}" &> /dev/null
    fi
  done
  return 0
}
# The current (pinned) ~/.drush of a main login locked ($1 = +i) or
# unlocked (-i) with its usr/ when that is a real directory (from inside
# it, on '.'); unlocking also clears a CLI php.ini an earlier release left,
# for the ltd worker to remove.
_satellite_chattr_drush_here() {
  chattr "${1}" . &> /dev/null
  [ -d ./usr ] && [ ! -L ./usr ] \
    && _acct_in_real_dir ./usr chattr "${1}" . &> /dev/null
  [ "${1}" = "-i" ] && _satellite_unlock_here php.ini
  return 0
}
# The current (pinned) directory and every directory and single-link
# regular file below it unlocked (-i), each through a handle opened without
# following a link or blocking on a FIFO (_ACCT_CHATTR_PL), from the
# directory find walked (-execdir): a link, a FIFO or a hard-linked file is
# left alone.
_satellite_unlock_tree_here() {
  perl -e "${_ACCT_CHATTR_PL}" - . &> /dev/null
  env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 \
    \( -type d -o -type f \) \
    -execdir perl -e "${_ACCT_CHATTR_PL}" - {} + &> /dev/null
  return 0
}
# Every directory set to $1 and every file to $2 below the current (pinned)
# directory, top-level dot names left out as the globs this replaces left
# them, each through a handle opened without following a link, from the
# directory find walked (-execdir).
_satellite_tree_modes_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  find . -mindepth 1 -path './.*' -prune -o -type d \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" d "${1}" {} +
  find . -mindepth 1 -path './.*' -prune -o -type f \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" f "${2}" {} +
)
# The current (pinned) directory and every directory below it set to $1,
# every regular file below it to $2, dot entries included, as the nightly
# sets a site's files store, each through a handle opened without
# following a link, from the directory find walked (-execdir): a name
# swapped for a link during the walk is refused, never followed. Only what
# root or one of the instance's own identities owns is changed, and nothing
# below a directory another user owns (_SAT_CHMOD_OWN_PL). Prints dev:ino of
# each entry left for another owner.
_satellite_tree_mode_all_here() (
  local _o
  PATH=/usr/local/bin:/usr/bin:/bin
  _o=$(_acct_walk_uids "${_USER}") || exit 0
  perl -e "${_SAT_CHMOD_OWN_PL}" -- "${_o}" d "${1}" . 2> /dev/null || exit 0
  find . -mindepth 1 -type d \
    -execdir perl -e "${_SAT_CHMOD_OWN_PL}" -- "${_o}" d "${1}" {} +
  find . -mindepth 1 -type f \
    -execdir perl -e "${_SAT_CHMOD_OWN_PL}" -- "${_o}" f "${2}" {} +
)
# The current (pinned) backups directory's system/ (and system/$1 when
# given) made where missing, handed to the instance user and set 0700,
# each inside its real directory: the instance user moves its own old
# backups there. Only where root or the instance's own identities own the
# directory (_satellite_own_dir_here): nothing is made in a backups or a
# system another user owns, which is tested before the first mkdir (the
# same walker with no owner to give changes nothing). Prints dev:ino of the
# directory left for another owner.
_satellite_sys_dir_here() {
  local _o
  _o=$(_acct_walk_uids "${_USER}") || return 1
  perl -e "${_SAT_REOWN_OWN_PL}" -- "${_o}" -1 -1 . || return 1
  _satellite_sub_here system _satellite_own_dir_here \
    "${_USER}:${_ACCG:-users}" 0700 || return 1
  [ -z "${1}" ] || _acct_in_real_dir ./system _satellite_sub_here "${1}" \
    _satellite_own_dir_here "${_USER}:${_ACCG:-users}" 0700
}
# The main login's new ~/.tmp (the current, pinned directory): anything
# older than a day removed from inside the directory find walked, the tree
# handed to the login (_satellite_reown_here), the directory 0755.
_satellite_ftp_tmp_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  _satellite_own_dir_here "${_USERFTP}:${_ACCG:-users}" 755 || exit 1
  touch .
  _satellite_aged_rm_own_here 0
  _satellite_reown_own_here "${_USERFTP}:${_ACCG:-users}"
)
# A login's ~/.bazaar (the current, pinned directory) seeded: bazaar.conf
# put as a fresh file, the tree handed to $1 (owner:group) as
# _satellite_reown_own_here hands it (what another user owns stays its),
# the directory 0700.
_satellite_bzr_seed_here() {
  _acct_put_here bazaar.conf ignore_missing_extensions=True
  _satellite_reown_own_here "${1}"
  chmod 700 .
}
# The main login's ~/.drush/usr (the current, pinned directory) handed to
# the login, its mode kept, and ./$1 linked to the instance user's own copy
# of that drush extension, all from inside the one directory: its owner
# test, the test of what holds the name and the link meet the same usr/
# whatever is renamed onto that name meanwhile, and no owner is set through
# a link or on a file put at it. The login can rename to usr, or to an
# extension's name in it, what another account left group-writable. A usr/
# another user owns keeps its owner and mode and gets no link. At the name,
# a file or a link root or one of the instance's own identities owns is
# removed (_satellite_unlink_own_here), a directory never, and the link is
# made only where the name is then free (-T: never inside a directory at
# the name, nor where a link there points), so another user's entry stays
# as it is. Prints dev:ino of the directory or entry left for another
# owner; status 1 when the link was not made.
_satellite_user_ds_usr_here() {
  local _o
  _satellite_own_dir_here "${_USERFTP}:${_ACCG:-users}" "" || return 1
  _satellite_unlink_own_here "./${1}"
  if [ -d "./${1}" ] && [ ! -L "./${1}" ]; then
    # the walker with no owner to give changes nothing: it prints a
    # directory another user owns
    _o=$(_acct_walk_uids "${_USER}") || return 1
    perl -e "${_SAT_REOWN_OWN_PL}" -- "${_o}" -1 -1 "./${1}"
    return 1
  fi
  ln -s -T -- "${_ROOT}/.drush/usr/${1}" "./${1}"
}
# The main login's ~/.drush (the current, pinned directory) and its usr/
# made real directories and handed to the login, ~/.drush 0700, and usr/$1
# linked to the instance user's own copy of that drush extension
# (_satellite_user_ds_usr_here): a link put at usr is removed first, and
# usr/ is entered once, as the real directory, for all that is done in it.
# ~/.drush is handed over only where root or one of the instance's own
# identities owns it (_satellite_own_dir_here), before anything is made in
# it: the login can rename to .drush a directory another account left
# group-writable, which keeps its owner and mode, with no usr/ made in it.
# Prints dev:ino of each directory or entry left for another owner; status
# 1 when the link was not made.
_satellite_user_ds_link_here() {
  _satellite_own_dir_here "${_USERFTP}:${_ACCG:-users}" 700 || return 1
  [ -L ./usr ] && rm -f ./usr
  mkdir -p ./usr
  _acct_in_real_dir ./usr _satellite_user_ds_usr_here "${1}"
}
# ./$2 in the current (pinned) directory made a link to $1 where no name
# there resolves.
_satellite_link_new_here() {
  [ -e "./${2}" ] || ln -sfn "${1}" "./${2}"
}

#
# Remove web user.
_satellite_remove_web_user() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_remove_web_user"
    _debug_proc
  fi
  if [ -d "/home/${_WEB}/" ] || [ "$1" = "clean" ]; then
    # every name in the home is the web user's: unlocked from inside the
    # real home as chattr -i -R unlocked it, never through a link, nor on a
    # file the web user hard-linked there (_satellite_unlock_tree_here)
    _acct_in_real_dir "/home/${_WEB}" _satellite_unlock_tree_here
    # .drush on '.' from inside it, so nothing swapped in for it is unlocked
    if [ -d "/home/${_WEB}/.drush/" ] && [ ! -L "/home/${_WEB}/.drush" ]; then
      _acct_in_real_dir "/home/${_WEB}/.drush" chattr -i .
    fi
    mkdir -p ${_vBs}/zombie/deleted
    # only this user's agent (none for a user that never existed): -f
    # matched every gpg-agent on the box
    id -u "${_WEB}" &> /dev/null && pkill -9 -u "${_WEB}" gpg-agent &> /dev/null
    # its number stays the account's once freed (_acct_gone_add); one that
    # could not be recorded is not freed
    if id -u "${_WEB}" &> /dev/null \
      && ! _acct_gone_add "${_WEB%%.*}" "$(id -u -- "${_WEB}")"; then
      mkdir -p /var/log/boa
      echo "$(date) ${_WEB}: its number could not be recorded, its removal left for the next pass" \
        >> /var/log/boa/manage_ltd.incident.log
      return 0
    fi
    deluser --remove-home --backup-to ${_vBs}/zombie/deleted ${_WEB} &> /dev/null
    if [ -d "/home/${_WEB}/" ]; then
      rm -rf /home/${_WEB}/ &> /dev/null
    fi
  fi
}

#
# An identity of an account that holds its own web group is listed in that
# group (supplementary, verified in the group database, never by id -nG),
# and so is one of an account converted onto a group an identity outside it
# holds too (_web_group_conv: its paths are in that group); nothing to do
# while the account has none. $1 = the identity.
_satellite_wg_grant() {
  local _st _g
  _st=$(_web_group_state "${1}")
  if [ "${_st%% *}" != "held" ] && [ -z "$(_web_group_conv "${1}" "${_st}")" ]; then
    return 0
  fi
  _g="${_st##* }"
  getent group "${_g}" | cut -d: -f4 | tr ',' '\n' | grep -qxF "${1}" && return 0
  usermod -aG "${_g}" "${1}" &> /dev/null
  getent group "${_g}" | cut -d: -f4 | tr ',' '\n' | grep -qxF "${1}" && return 0
  _msg "${_STATUS} A: ALRT: ${1} could not be listed in ${_g}"
  return 1
}

#
# Add web user.
_satellite_create_web_user() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_create_web_user"
    _debug_proc
  fi
  # an account with its home in place is updated; a missing account or home
  # is made anew
  _T_ID_EXISTS=$(getent passwd ${_WEB} 2>&1)
  if [ ! -z "${_T_ID_EXISTS}" ] && [ -d "/home/${_WEB}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "DEBUG: ARG1 is $1 in _satellite_create_web_user B"
    fi
    _satellite_web_user_update "$1"
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "DEBUG: ARG1 is $1 in _satellite_create_web_user C"
    fi
    _satellite_remove_web_user "clean"
    # made under a number no other account's removed identity left files
    # under (_acct_new_identity), as every identity of the account
    _acct_new_identity low "${_WEB%%.*}" \
      adduser --force-badname --system --ingroup www-data --home /home/${_WEB} ${_WEB} &> /dev/null
    _satellite_web_user_update "$1"
  fi
  # A pool user made anew drops every group listing: once the account holds
  # its own web group, the pool is listed in it before its pool file is
  # written and FPM reloaded, or its workers could not read settings.php.
  _satellite_wg_grant "${_WEB}"
}

#
# Compute a fully dynamic pm.max_children for dedicated pools (PHANTOM and
# above). Sized from total RAM (primary axis) and capped by CPU (sanity bound),
# using the measured per-child footprint. Independent of the per-plan tier. The
# knobs default to a reasonable calc and are tunable via control variables.
_php_fpm_dynamic_children() {
  local _ram_mb _ram_pct _uss_mb _cpu_factor _ram_max _cpu_max _dyn
  _count_cpu
  _ram_mb=$(free -mt 2>/dev/null | grep Mem: | awk '{ print $2 }')
  _ram_mb="${_ram_mb//[^0-9]/}"
  [ -z "${_ram_mb}" ] && _ram_mb=0
  # Percent of total RAM budgeted for FPM workers (AUTO/invalid -> 50).
  _ram_pct="${_PHP_FPM_RAM_PCT//[^0-9]/}"
  if [ -z "${_ram_pct}" ] || [ "${_ram_pct}" -lt 1 ]; then
    _ram_pct=50
  fi
  # Measured per-child private footprint (USS) in MB.
  _uss_mb="${_PHP_FPM_USS_MB//[^0-9]/}"
  if [ -z "${_uss_mb}" ] || [ "${_uss_mb}" -lt 1 ]; then
    _uss_mb=64
  fi
  # CPU sanity multiplier; workers are I/O-bound so > cores is expected (AUTO/invalid -> 8).
  _cpu_factor="${_PHP_FPM_CPU_FACTOR//[^0-9]/}"
  if [ -z "${_cpu_factor}" ] || [ "${_cpu_factor}" -lt 1 ]; then
    _cpu_factor=8
  fi
  _cpu_max=$(( _CPU_NR * _cpu_factor ))
  if [ "${_ram_mb}" -lt 1 ]; then
    # RAM unreadable: fall back to the CPU sanity bound, never to the low floor.
    _dyn="${_cpu_max}"
  else
    _ram_max=$(( _ram_mb * _ram_pct / 100 / _uss_mb ))
    if [ "${_ram_max}" -lt "${_cpu_max}" ]; then
      _dyn="${_ram_max}"
    else
      _dyn="${_cpu_max}"
    fi
  fi
  [ "${_dyn}" -lt 8 ] && _dyn=8
  echo "${_dyn}"
}

#
# Apply the dedicated/forced pm.max_children policy. A positive
# _PHP_FPM_MAX_CHILDREN_FORCE pins the value for any plan and is never clobbered.
# Otherwise dedicated plans (PHANTOM and above) under AUTO workers are sized
# fully dynamically; shared plans keep their computed per-plan tier value.
_php_fpm_apply_dynamic_children() {
  local _forced
  _forced="${_PHP_FPM_MAX_CHILDREN_FORCE//[^0-9]/}"
  if [ -n "${_forced}" ] && [ "${_forced}" -ge 2 ]; then
    # Clamp the pin to the universal floor so both pool writers honour it equally.
    [ "${_forced}" -lt 8 ] && _forced=8
    _CHILD_MAX_FPM="${_forced}"
    return 0
  fi
  if [ "${_PHP_FPM_WORKERS}" != "AUTO" ]; then
    return 0
  fi
  case "${_CLIENT_OPTION}" in
    PHANTOM|ULTRA|MONSTER|CLUSTER)
      _CHILD_MAX_FPM="$(_php_fpm_dynamic_children)"
      ;;
  esac
  return 0
}

#
# Per-pool PHP-FPM memory_limit (MB) for SHARED plans (POWER and below): a
# strictly restricted per-plan band, capped at a RAM-scaled box ceiling so a
# shared pool never exceeds box capacity on small VMs. Dedicated plans (PHANTOM
# and above) and unset return empty -> they inherit the generous box-wide
# value baked into the common include. A positive _PHP_FPM_MEMORY_LIMIT_FORCE
# (>= 64) pins the value for any plan.
_php_fpm_memory_limit() {
  local _forced _band _ram_total _cap
  _forced="${_PHP_FPM_MEMORY_LIMIT_FORCE//[^0-9]/}"
  if [ -n "${_forced}" ] && [ "${_forced}" -ge 64 ]; then
    echo "${_forced}"
    return 0
  fi
  case "${_CLIENT_OPTION}" in
    POWER|BUS)
      _band=768
      ;;
    EDGE|AGAIN|SSD|CLASSIC)
      _band=512
      ;;
    MINI|MICRO|QUIET|HEADSPACE)
      _band=256
      ;;
    *)
      return 0
      ;;
  esac
  _ram_total=$(free -mt 2>/dev/null | grep Mem: | awk '{ print $2 }')
  _ram_total="${_ram_total//[^0-9]/}"
  [ -z "${_ram_total}" ] && _ram_total=0
  if [ "${_ram_total}" -ge 1 ] && [ "${_ram_total}" -lt 2048 ]; then
    _cap=256
  elif [ "${_ram_total}" -ge 2048 ] && [ "${_ram_total}" -lt 4096 ]; then
    _cap=512
  else
    _cap=1024
  fi
  if [ "${_band}" -gt "${_cap}" ]; then
    _band="${_cap}"
  fi
  echo "${_band}"
}

#
# True when PHP $1's FPM ini loads New Relic (its extension line).
_satellite_newrelic_in_ini() {
  [ -f "/opt/php$1/etc/php$1.ini" ] \
    && grep -q "^extension=newrelic\.so[[:space:]]*$" "/opt/php$1/etc/php$1.ini"
}

# $1 without the blanks around it; nothing for text over 1024 characters,
# longer than any value read this way, so the caller keeps its own value
# (the cost of these trims grows with the square of the length).
_satellite_trim() {
  local _t="${1}"
  [ "${#_t}" -le 1024 ] || return 0
  _t="${_t#"${_t%%[![:space:]]*}"}"
  printf '%s' "${_t%"${_t##*[![:space:]]}"}"
}
# The account's password file $2 in the real directory $1, read bounded and
# joined into one line as echo joined it, never expanded as a file name
# pattern; nothing for text over 256 characters (the generators make 128 at
# most).
_satellite_pass_read() (
  local _v
  _v="$(_acct_read_in "${1}" "${2}")"
  [ "${#_v}" -le 256 ] || exit 0
  set -f
  # shellcheck disable=SC2086
  echo -n ${_v}
)
# Root's reader of an account's plan file in log/, a copy of usage.sh's: ./$1
# through one handle, only while it is root's regular file with one link that
# no one else can write, at most 64 KiB. On Linux the handle carries the
# root-only stamp trusted.boa.plan with the file's own name: a file stamped
# with another name (a file of root's the account renamed, or one copied with
# cp -a) is refused with status 6, an unstamped one is stamped. $2 "read"
# prints its mtime on a line, then its bytes; "stamp" only stamps. Status 3:
# no such name; 4: anything else there; 5: a read error.
# shellcheck disable=SC2016
_PLAN_HREAD_PL='use Fcntl; use Errno qw(ENOENT ENODATA EOPNOTSUPP); my ($n, $m) = @ARGV; exit 4 unless defined $m && ($m eq "read" || $m eq "stamp"); (my $b = $n) =~ s{^\./}{}; exit 4 unless $b =~ /^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$/; sysopen(my $h, $n, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or exit($! == ENOENT ? 3 : 4); my @t = stat($h); exit 4 unless @t && -f _ && $t[3] == 1 && $t[4] == 0 && $t[7] <= 65536 && ($t[2] & 022) == 0; if ($^O eq "linux" && eval { require "syscall.ph"; 1 }) { my ($k, $v) = ("trusted.boa.plan", "\0" x 256); my $g = syscall(&SYS_fgetxattr, fileno($h), $k, $v, 256); if ($g >= 0) { exit 6 unless substr($v, 0, $g) eq $b; } elsif ($! == ENODATA) { syscall(&SYS_fsetxattr, fileno($h), $k, $b, length($b), 0); } elsif ($! != EOPNOTSUPP) { exit 4; } } exit 0 if $m eq "stamp"; my ($d, $r) = (""); while ($r = sysread($h, my $c, 65536)) { $d .= $c; exit 4 if length($d) > 65536; } exit 5 unless defined $r; close($h); binmode(STDOUT); print "$t[9]\n", $d or exit 5; exit 0'
# The account's log/$1 as root wrote it under that name (_PLAN_HREAD_PL):
# log/ is the account's, so a file it made there, a link, a FIFO or a file of
# root's it renamed there sizes nothing. Sets _sLog to the bytes, blanks
# around them dropped. Status 0: root's file; 1: no such name; 2: something
# else is there.
_satellite_root_log() {
  local _r _s
  _sLog=
  _r="$(_acct_in_real_dir "${_ROOT}/log" perl -e "${_PLAN_HREAD_PL}" \
    -- "./${1}" read && printf x)"
  _s=$?
  if [ "${_s}" -ne 0 ]; then
    [ -e "${_ROOT}/log/${1}" ] || [ -L "${_ROOT}/log/${1}" ] || return 1
    return 2
  fi
  _r="${_r%x}"
  _sLog="$(_satellite_trim "${_r#*$'\n'}")"
  return 0
}
# The account's plan file log/$1, root's, stamped with its own name
# (_PLAN_HREAD_PL "stamp") right after root wrote it.
_satellite_plan_stamp() {
  _acct_in_real_dir "${_ROOT}/log" perl -e "${_PLAN_HREAD_PL}" \
    -- "./${1}" stamp > /dev/null 2>&1
}
# The engines count the pool sizing multiplies by: root's log/cores.txt when
# it holds a whole number (leading zeros dropped, at most nine digits, so
# the product stays a number), otherwise _CLIENT_CORES as the root cnf or
# this pass set it. Never digits picked out of other text: a file of root's
# renamed to cores.txt (fpm.txt holds 8.4) gives no count.
_satellite_cores_now() {
  local _v
  _satellite_root_log cores.txt || return 0
  _v="${_sLog}"
  [[ "${_v}" =~ ^[0-9]+$ ]] || return 0
  _v="${_v#"${_v%%[!0]*}"}"
  [ -n "${_v}" ] && [ "${#_v}" -le 9 ] || return 0
  _CLIENT_CORES="${_v}"
}
# $1 made literal for the replacement of a sed s/// command: each '\', '/'
# and '&' escaped and line breaks dropped, so no text can end the command
# or add to it.
_satellite_sed_rep() {
  local _v
  _v=${1//$'\n'/}
  # shellcheck disable=SC1003
  _v=${_v//\\/'\\'}
  _v=${_v//\//'\/'}
  _v=${_v//&/'\&'}
  printf '%s' "${_v}"
}
# export $1="the value of $1" appended to the include being written
# (_writeTo), the value quoted for the shell (printf %q), so no text can end
# its quotes.
_satellite_inc_put() {
  printf 'export %s=%q\n' "${1}" "${!1}" >> "${_writeTo}"
}

#
# One PHP version in the text of fpm.info or cli.info, dotted (8.4) or
# two-digit (84, as the ltd worker also reads it), printed dotted; nothing for
# any other text, and nothing for text over 64 characters, before any
# pattern substitution (its cost grows with the square of the length).
_satellite_php_vrn() {
  [ "${#1}" -le 64 ] || return 0
  local _t="${1//[^0-9.]/}" _d="${1//[^0-9]/}"
  case "${_t}" in
    [0-9].[0-9]|[0-9][0-9]) ;;
    *) return 0 ;;
  esac
  case "${_d}" in
    56|70|71|72|73|74|80|81|82|83|84|85|86) echo "${_d:0:1}.${_d:1:1}" ;;
  esac
}

#
# The PHP version (its digits) whose PHP-FPM master serves the unix socket $1;
# nothing when none does, or ss cannot tell (as _ltd_fpm_sock_ver in
# manage_ltd_users.sh).
_satellite_fpm_sock_ver() {
  local _pid _exe
  for _pid in $(ss -xlpn 2> /dev/null \
    | awk -v s="${1}" '{ sub(/^\/var\/run\//, "/run/", $5) } $5 == s' \
    | grep -o 'pid=[0-9]*' | cut -d= -f2 | sort -u); do
    _exe=$(readlink "/proc/${_pid}/exe" 2> /dev/null)
    _exe="${_exe% (deleted)}"
    case "${_exe}" in
      /opt/php[0-9][0-9]/sbin/php-fpm)
        _exe="${_exe#/opt/php}"
        echo "${_exe%%/*}"
        return 0
        ;;
    esac
  done
  return 0
}

# Root's record $1 of the account for the ltd worker: fpm-owed.<version>, a
# reload it makes on its next pass, or fpm-move, a move of the single pool to
# the version in use that it has to make (_ltd_fpm_let_go there).
_satellite_fpm_note() {
  mkdir -p /var/backups/ltd/fpmcore && chmod 700 /var/backups/ltd/fpmcore
  : > "/var/backups/ltd/fpmcore/${_USER}.${1}"
}

# PHP-FPM's own test of version $1's config, what it prints in the pass's log.
_satellite_fpm_test() {
  [ -x "/opt/php${1}/sbin/php-fpm" ] || return 0
  "/opt/php${1}/sbin/php-fpm" -t --fpm-config "/opt/php${1}/etc/php${1}-fpm.conf" \
    -c "/opt/php${1}/etc/php${1}.ini" >> "${_LOG_INFO:-/dev/null}" 2>&1
}

# The pools in version $1's pool.d, any account's, whose socket another version's
# master serves, a line each (as _ltd_fpm_socks_held in manage_ltd_users.sh).
_satellite_fpm_socks_held() {
  local _p _w
  for _p in "/opt/php${1}/etc/pool.d/"*.conf; do
    _p="${_p##*/}"
    _p="${_p%.conf}"
    # a pool named after its version has a socket no other version uses
    case "${_p}" in *".${1}"|*.[cu]"${1}"|"www${1}") continue ;; esac
    [ -S "/run/${_p}.fpm.socket" ] || continue
    _w=$(_satellite_fpm_sock_ver "/run/${_p}.fpm.socket")
    [ -n "${_w}" ] && [ "${_w}" != "${1}" ] \
      && echo "ERROR: [pool ${_p}] /opt/php${_w}/sbin/php-fpm still serves /run/${_p}.fpm.socket"
  done
  return 0
}

# What version $1's reload would be refused for although that test passes, once
# version $2 has let the account's single pool go, in the pass's log; true when
# there is nothing (as _ltd_fpm_init_test in manage_ltd_users.sh).
_satellite_fpm_init_test() {
  local _l _s _r=0
  while IFS= read -r _l; do
    case "${_l}" in
      *" still serves /run/${_USER}.fpm.socket") continue ;;
      "ERROR: [pool "*"/opt/php${2}/sbin/php-fpm still serves /run/"*".fpm.socket")
        _s="${_l##* /run/}"
        _s="${_s%.fpm.socket}"
        [ -e "/opt/php${1}/etc/pool.d/${_s}.conf" ] \
          && [ ! -e "/opt/php${2}/etc/pool.d/${_s}.conf" ] && continue
        ;;
      "ERROR: [pool "*" still serves "*|"ERROR: [pool "*" does not exist ("*) ;;
      *) continue ;;
    esac
    printf '%s\n' "${_l}" >> "${_LOG_INFO:-/dev/null}"
    _r=1
  done < <(_satellite_fpm_socks_held "${1}"
    [ -e "/etc/init.d/php${1}-fpm" ] && service "php${1}-fpm" configtest 2>&1)
  return "${_r}"
}

# PHP version $1 reloaded. A config that fails its test would end the running
# master, and so would a pool's socket another version serves: such a reload is
# not sent, or the init script refuses it. It is owed to the ltd worker then,
# and this returns 1. A master that is not running reads every pool file when it
# starts.
_satellite_fpm_reload() {
  local _p
  [ -e "/etc/init.d/php${1}-fpm" ] || return 0
  _p=$(_satellite_fpm_socks_held "${1}")
  if [ -n "${_p}" ]; then
    printf '%s\n' "${_p}" >> "${_LOG_INFO:-/dev/null}"
  elif _satellite_fpm_test "${1}"; then
    service "php${1}-fpm" reload >> "${_LOG_INFO:-/dev/null}" 2>&1 && return 0
    _p=$( { tr -dc '0-9' < "/run/php${1}-fpm.pid"; } 2> /dev/null )
    [ -n "${_p}" ] && kill -0 "${_p}" 2> /dev/null || return 0
  fi
  _satellite_fpm_note "fpm-owed.${1}"
  return 1
}

# True once PHP version $1 may take the account's single pool: no other
# version's master serves its socket, which is the same on every version (a
# master that finds another one answering there ends with every pool it has).
# The version that serves it is reloaded without the pool's file and lets go
# once its workers end (process_control_timeout, 5 s): waited for, 10 s at
# most. One that keeps it goes on serving the pool with its file back in place
# (another version's or the one just made, when an earlier pass left the old one
# without), and the ltd worker makes the move later; nor is it asked to let go
# when the new version's config fails its test or its reload would be refused.
_satellite_fpm_let_go() {
  local _w _d _f _n="/opt/php${1}/etc/pool.d/${_USER}.conf" _wt=0 _s="/run/${_USER}.fpm.socket"
  _w=$(_satellite_fpm_sock_ver "${_s}")
  [ -n "${_w}" ] && [ "${_w}" != "${1}" ] || return 0
  _d="/opt/php${_w}/etc/pool.d"
  _satellite_fpm_note fpm-move
  if _satellite_fpm_test "${1}" && _satellite_fpm_init_test "${1}" "${_w}"; then
    [ -e "${_d}/${_USER}.conf" ] \
      && mv -f -- "${_d}/${_USER}.conf" "${_d}/.${_USER}.conf.moving"
    if _satellite_fpm_reload "${_w}"; then
      while [ "${_wt}" -lt 20 ] && [ "$(_satellite_fpm_sock_ver "${_s}")" = "${_w}" ]; do
        sleep 0.5
        _wt=$(( _wt + 1 ))
      done
    fi
    if [ "$(_satellite_fpm_sock_ver "${_s}")" != "${_w}" ]; then
      rm -f -- "${_d}/.${_USER}.conf.moving"
      return 0
    fi
    _satellite_fpm_note "fpm-owed.${_w}"
  fi
  if [ -e "${_d}/.${_USER}.conf.moving" ]; then
    mv -f -- "${_d}/.${_USER}.conf.moving" "${_d}/${_USER}.conf"
  elif [ ! -e "${_d}/${_USER}.conf" ]; then
    # the pool's only file, in any version, or the one just made for version $1
    for _f in /opt/php*/etc/pool.d/"${_USER}".conf "${_n%/*}/.${_USER}.conf.new"; do
      [ -e "${_f}" ] || continue
      mv -f -- "${_f}" "${_d}/${_USER}.conf"
      break
    done
  fi
  rm -f -- "${_n}"
  return 1
}

#
# Tune FPM configuration.
_satellite_tune_fpm_config() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_tune_fpm_config"
    _debug_proc
  fi
  _satellite_tune_fpm_workers

  _LIM_FPM="${_L_PHP_FPM_WORKERS}"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "DEBUG: _LIM_FPM is ${_LIM_FPM}"
  fi

  if [ ! -z "${_CLIENT_OPTION}" ]; then
    if [ "${_CLIENT_OPTION}" = "MONSTER" ] || [ "${_CLIENT_OPTION}" = "CLUSTER" ]; then
      _CLIENT_OPTION=MONSTER
      if [ "${_PHP_FPM_WORKERS}" = "AUTO" ]; then
        _LIM_FPM=96
      fi
    elif [ "${_CLIENT_OPTION}" = "ULTRA" ]; then
      if [ "${_PHP_FPM_WORKERS}" = "AUTO" ]; then
        _LIM_FPM=32
      fi
    elif [ "${_CLIENT_OPTION}" = "PHANTOM" ]; then
      if [ "${_PHP_FPM_WORKERS}" = "AUTO" ]; then
        _LIM_FPM=16
      fi
    elif [ "${_CLIENT_OPTION}" = "POWER" ] \
      || [ "${_CLIENT_OPTION}" = "BUS" ]; then
      if [ "${_PHP_FPM_WORKERS}" = "AUTO" ]; then
        _LIM_FPM=8
      fi
    elif [ "${_CLIENT_OPTION}" = "EDGE" ] \
      || [ "${_CLIENT_OPTION}" = "AGAIN" ] \
      || [ "${_CLIENT_OPTION}" = "SSD" ] \
      || [ "${_CLIENT_OPTION}" = "CLASSIC" ]; then
      if [ "${_PHP_FPM_WORKERS}" = "AUTO" ]; then
        _LIM_FPM=2
      fi
    elif [ "${_CLIENT_OPTION}" = "MINI" ] \
      || [ "${_CLIENT_OPTION}" = "MICRO" ] \
      || [ "${_CLIENT_OPTION}" = "QUIET" ] \
      || [ "${_CLIENT_OPTION}" = "HEADSPACE" ]; then
      if [ "${_PHP_FPM_WORKERS}" = "AUTO" ]; then
        _LIM_FPM=1
      fi
    else
      _LIM_FPM=2
    fi
  fi

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "DEBUG: _LIM_FPM is ${_LIM_FPM}"
    _msg "DEBUG: _CLIENT_OPTION is ${_CLIENT_OPTION}"
  fi

  if [ ! -z "${_CLIENT_CORES}" ] && [ "${_CLIENT_CORES}" -ge 1 ]; then
    _satellite_cores_now
    _CLIENT_CORES=${_CLIENT_CORES//[^0-9]/}
    if [ ! -z "${_CLIENT_CORES}" ] && [ "${_CLIENT_CORES}" -ge 1 ]; then
      _LIM_FPM=$(( _LIM_FPM *= _CLIENT_CORES ))
    fi
  fi

  if [ "${_LIM_FPM}" -gt 100 ]; then
    _LIM_FPM=100
  fi

  if [ "${_CLIENT_OPTION}" != "QUIET" ]; then
    _CHILD_MAX_FPM=$(( _LIM_FPM * 2 ))
  fi

  _php_fpm_apply_dynamic_children
  _FPM_MEM_LIMIT="$(_php_fpm_memory_limit)"

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "DEBUG: _LIM_FPM is ${_LIM_FPM}"
    _msg "DEBUG: _CHILD_MAX_FPM is ${_CHILD_MAX_FPM}"
    _msg "DEBUG: _FPM_MEM_LIMIT is ${_FPM_MEM_LIMIT}"
  fi

  _PHP_SV=${_PHP_FPM_VERSION//[^0-9]/}
  if [ -z "${_PHP_SV}" ]; then
    _PHP_SV=84
  fi
  if [ ! -e "/var/xdrago/conf/fpm-pool-foo-multi.conf" ]; then
    mkdir -p /var/xdrago/conf
  fi
  cp -af ${_bldPth}/aegir/conf/php/fpm-pool-foo-multi.conf /var/xdrago/conf/
  cp -af ${_bldPth}/aegir/conf/php/fpm-pool-foo.conf /var/xdrago/conf/
  if [ ! -z "${_PHP_FPM_TIMEOUT}" ] && [ ! -z "${_PHP_SV}" ]; then
    # Guard on the INTERPRETER, not the pool.d dir: BOA creates pool.d for
    # every known PHP version regardless of what is installed, so a dir test
    # passes on essentially any box. With a pin to a version that is not
    # installed the delete sweep would succeed and the pool would be written
    # for a PHP that cannot run it, leaving the account without a working
    # pool (nginx 502). A bad pin must degrade to "unchanged", never "gone".
    # The file is made aside, outside the version's pool.d/*.conf include.
    _T_PN="/opt/php${_PHP_SV}/etc/pool.d/.${_USER}.conf.new"
    rm -f -- "${_T_PN}"
    if [ -e "/var/xdrago/conf/fpm-pool-foo.conf" ] \
      && [ -x "/opt/php${_PHP_SV}/bin/php" ] \
      && [ -d "/opt/php${_PHP_SV}/etc/pool.d" ]; then
      cp -af /var/xdrago/conf/fpm-pool-foo.conf ${_T_PN}
    fi
    if [ -e "${_T_PN}" ]; then
      ### create or update special system user if needed
      # its stamp records the pool version it was set up for, this serial
      if getent passwd "${_WEB}" &> /dev/null && [ -d "/home/${_WEB}" ]; then
        if [ ! -e "/home/${_WEB}/.drush/.ctrl.php${_PHP_SV}.${_xSrl}.pid" ]; then
          _satellite_web_user_update "${_PHP_SV}"
        fi
      else
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "DEBUG: _PHP_SV is ${_PHP_SV} in _satellite_create_web_user A"
        fi
        _satellite_create_web_user "${_PHP_SV}"
      fi
      ### create or update special system user if needed
      sed -i "s/.ftp/.web/g" ${_T_PN} &> /dev/null
      wait
      sed -i "s/\/data\/disk\/foo\/.tmp/\/home\/foo.web\/.tmp/g" ${_T_PN} &> /dev/null
      wait
      sed -i "s/foo/${_USER}/g" ${_T_PN} &> /dev/null
      wait
      sed -i "s/THISPOOL/${_USER}/g" ${_T_PN} &> /dev/null
      wait
      if [[ "${_PHP_SV}" == 8* ]] && [ -e "/opt/etc/fpm/fpm-pool-common-modern.conf" ]; then
        sed -i "s/fpm-pool-common.conf/fpm-pool-common-modern.conf/g" ${_T_PN} &> /dev/null
        wait
      elif [[ "${_PHP_SV}" == 7* ]] && [ -e "/opt/etc/fpm/fpm-pool-common-legacy.conf" ]; then
        sed -i "s/fpm-pool-common.conf/fpm-pool-common-legacy.conf/g" ${_T_PN} &> /dev/null
        wait
      fi
      # the template keeps New Relic off; a version that does not load New
      # Relic has no newrelic.* settings, and each line would fail in every
      # new worker (the ltd worker then keeps the pool in step)
      if ! _satellite_newrelic_in_ini "${_PHP_SV}"; then
        sed -i "/^php_admin_value\[newrelic\./d" ${_T_PN} &> /dev/null
        wait
      fi
    fi
    _PHP_TO="${_PHP_FPM_TIMEOUT}s"
    sed -i "s/180s/${_PHP_TO}/g" ${_T_PN} &> /dev/null
    wait
    if [ ! -z "${_CHILD_MAX_FPM}" ] && [ "${_CHILD_MAX_FPM}" -ge 8 ]; then
      sed -i "s/pm.max_children =.*/pm.max_children = ${_CHILD_MAX_FPM}/g" ${_T_PN} &> /dev/null
      wait
    else
      sed -i "s/pm.max_children =.*/pm.max_children = 8/g" ${_T_PN} &> /dev/null
      wait
    fi
    if [ -e "${_T_PN}" ] && [ -n "${_FPM_MEM_LIMIT}" ] && [ "${_FPM_MEM_LIMIT}" -ge 64 ]; then
      echo "php_admin_value[memory_limit] = ${_FPM_MEM_LIMIT}M" >> ${_T_PN}
      wait
    fi
    # Once the account's identities have left www-data, its pool runs in the
    # account's own web group (after the include, which sets www-data), also
    # while an identity outside the account holds that group too and root's
    # record names it at B (_web_group_conv). A group that does not resolve
    # would fail this whole PHP version on reload, so it is written only when
    # it does. A record of B left by a phase-B rollback that was cut short
    # (rb=1) does not count while the account's own user is still listed in
    # www-data: the pool keeps www-data until the next conversion run has
    # re-checked shares.
    _T_WGS=$(_web_group_state "${_USER}")
    if [ -e "${_T_PN}" ] \
      && [ "$(_web_group_conv "${_USER}" "${_T_WGS}")" = "wg-${_USER} B" ] \
      && getent group "${_T_WGS##* }" > /dev/null 2>&1 \
      && ! { [ "$(_web_group_rb "${_USER}")" = "rb" ] \
        && [[ ",$(getent group www-data | cut -d: -f4)," == *",${_USER},"* ]]; }; then
      echo "group = ${_T_WGS##* }" >> ${_T_PN}
    fi
    mkdir -p /var/www/phpcache/${_USER}/${_USER}.{86,85,84,83,82,81,80,74,73,72,71,70,56}
    _T_WG=$(_web_group "${_USER}")
    [ -n "${_T_WG}" ] && chgrp "${_T_WG}" /var/www/phpcache/${_USER}/${_USER}.{86,85,84,83,82,81,80,74,73,72,71,70,56}
    chmod 770 /var/www/phpcache/${_USER}/${_USER}.{86,85,84,83,82,81,80,74,73,72,71,70,56}
    if [ ! -d "${_ROOT}/tmp" ]; then
      mkdir -p ${_ROOT}/tmp
      _acct_in_real_dir "${_ROOT}/tmp" \
        chown -h "${_USER}:${_ACCG:-users}" . &> /dev/null
    fi
    # The version that serves the pool lets its socket go first; every other
    # version's file goes, and the new one is in place before its reload. One
    # that cannot let go keeps the pool, and the ltd worker moves it later.
    if [ -e "${_T_PN}" ] && _satellite_fpm_let_go "${_PHP_SV}"; then
      for e in 86 85 84 83 82 81 80 74 73 72 71 70 56; do
        [ "${e}" != "${_PHP_SV}" ] \
          && [ -e "/opt/php${e}/etc/pool.d/${_USER}.conf" ] || continue
        rm -f -- "/opt/php${e}/etc/pool.d/${_USER}.conf"
        _satellite_fpm_reload "${e}"
      done
      mv -f -- "${_T_PN}" "/opt/php${_PHP_SV}/etc/pool.d/${_USER}.conf"
      _satellite_fpm_reload "${_PHP_SV}"
      rm -f -- "/var/backups/ltd/fpmcore/${_USER}.fpm-move"
    fi
    rm -f -- "${_T_PN}"
  fi
}

#
# Make sure that username is unique and not restricted.
_satellite_check_id() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_check_id"
    _debug_proc
  fi
  _ID_EXISTS=$(getent passwd ${_USER} 2>&1)
  if [ -z "${_ID_EXISTS}" ]; then
    _DO_NOTHING=YES
  elif [[ "${_ID_EXISTS}" =~ "${_USER}" ]]; then
    _msg "ERROR: ${_USER} username is already taken"
    _msg "Please choose different _USER"
    _clean_pid_exit
  else
    _msg "ERROR: ${_USER} username check failed"
    _msg "Please try different _USER"
    _clean_pid_exit
  fi
  if [ "${_USER}" = "admin" ] \
    || [ "${_USER}" = "hostmaster" ] \
    || [ "${_USER}" = "barracuda" ] \
    || [ "${_USER}" = "octopus" ] \
    || [ "${_USER}" = "boa" ] \
    || [ "${_USER}" = "all" ] \
    || [ "${_USER}" = "global" ] \
    || [ "${_USER}" = "data" ] \
    || [ "${_USER}" = "custom" ] \
    || [ "${_USER}" = "static" ] \
    || [ "${_USER}" = "arch" ]; then
    # global, data and custom name the server's own backup targets, and
    # /data/disk/static and /data/disk/arch are folders of their own that
    # the server's backup leaves out: an account so named would be backed
    # up under root's rules or not at all.
    _msg "ERROR: ${_USER} is a restricted username"
    _msg "ERROR: Please choose a different _USER"
    _clean_pid_exit
  elif [[ "${_USER}" =~ "drupal" ]] \
    || [[ "${_USER}" =~ "drush" ]] \
    || [[ "${_USER}" =~ "sites" ]] \
    || [[ "${_USER}" =~ "default" ]]; then
    _msg "ERROR: ${_USER} includes restricted keyword"
    _msg "ERROR: Please choose a different _USER"
    _clean_pid_exit
  fi
  # unquoted: a quoted right side of =~ is a literal string, never a regex
  _REGEX="^[[:digit:]]"
  if [[ "${_USER}" =~ ${_REGEX} ]]; then
    _msg "ERROR: ${_USER} is a wrong username"
    _msg "ERROR: The correct username should start with a letter, not digit"
    _clean_pid_exit
  fi
  # wg-<account> is every account's web group: an account of that name would
  # get its per-instance group under another account's web group name. A
  # dot would make the account read as the one named before it (an
  # account's identities are <account>.<name>).
  if [[ "${_USER}" == wg-* ]] || [[ "${_USER}" == *.* ]]; then
    _msg "ERROR: ${_USER} begins with wg-, or holds a dot; both are reserved"
    _msg "ERROR: Please choose a different _USER"
    _clean_pid_exit
  fi
}

#
# Enable chattr.
_enable_chattr() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _enable_chattr"
    _debug_proc
  fi
  _isTest="$1"
  _isTest=${_isTest//[^a-z0-9]/}
  if [ ! -z "${_isTest}" ] && [ -d "/home/$1/" ]; then
    ### A *.ftp home is never immutable, so every name in it is the login's:
    ### each flag is set inside the real directory, on a name that is not a
    ### link (chattr refuses a link named by its bare path, but follows one
    ### behind a trailing slash or on the way); .bazaar on '.' from inside
    ### it, so a file swapped in for it after the test is never locked.
    _acct_in_real_dir "/home/$1/platforms" _satellite_chattr_all_here +i
    _acct_in_real_dir "/home/$1/.drush" _satellite_chattr_drush_here +i
    if [ -d "/home/$1/.bazaar/" ] && [ ! -L "/home/$1/.bazaar" ]; then
      _acct_in_real_dir "/home/$1/.bazaar" chattr +i .
    fi
  fi
}

#
# Disable chattr.
_disable_chattr() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _disable_chattr"
    _debug_proc
  fi
  _isTest="$1"
  _isTest=${_isTest//[^a-z0-9]/}
  if [ ! -z "${_isTest}" ] && [ -d "/home/$1/" ]; then
    ### The same names as _enable_chattr, cleared the same way: inside the
    ### real directory, never through a link.
    _acct_in_real_dir "/home/$1/platforms" _satellite_chattr_all_here -i
    _acct_in_real_dir "/home/$1/.drush" _satellite_chattr_drush_here -i
    if [ -d "/home/$1/.bazaar/" ] && [ ! -L "/home/$1/.bazaar" ]; then
      _acct_in_real_dir "/home/$1/.bazaar" chattr -i .
    fi
  fi
}

#
# Every NUL byte of the cnf $1 dropped, said once; nothing when it holds
# none, is a link or no file. A run of NUL bytes that cut a line short (a
# crash can zero-fill a file's tail from the middle of a line) ends that
# line, so a line written after it later starts a line of its own. The
# healed text is written beside the cnf and renamed over it (its mode
# kept), so a heal that cannot be finished leaves the cnf as it was, and a
# NOTE says so. Status 0 always.
_satellite_cnf_nul_heal() {
  local _t
  [[ -f "$1" && ! -L "$1" ]] || return 0
  [[ "$(tr -d '\000' < "$1" | wc -c)" != "$(wc -c < "$1")" ]] || return 0
  _t="$1.nulheal.$$"
  rm -f -- "${_t}"
  if { perl -0777 -pe 's/(?<=[^\n\0])\0+/\n/g; tr/\0//d' < "$1" > "${_t}" \
    && chmod --reference="$1" -- "${_t}" && mv -f -- "${_t}" "$1"; } 2> /dev/null; then
    _msg "NOTE: NUL bytes dropped from $1 (a crash can zero-fill a file's tail; bash stops reading a file at its first NUL byte)"
  else
    rm -f -- "${_t}"
    _msg "NOTE: NUL bytes could not be dropped from $1: it stays as it was, and the next pass tries again"
  fi
  return 0
}

#
# The value the last assignment of setting $2 in cnf $1 gives it, read as
# bash reads the file: export is tolerated, a quoted value ends at its
# closing quote, any other at the first blank or semicolon. Nothing when the
# file assigns it nowhere or cannot be read.
# A NUL byte in the file (a crash can zero-fill its tail) hides no line:
# grep reads it as text.
_satellite_db_broker_cnf_last() {
  local _v
  _v=$(grep -aE "^[[:space:]]*(export[[:space:]]+)?${2}=" "${1}" 2> /dev/null | tail -n 1)
  _v="${_v#*=}"
  case "${_v}" in
    \"*) _v="${_v#\"}"; _v="${_v%%\"*}" ;;
    \'*) _v="${_v#\'}"; _v="${_v%%\'*}" ;;
    *) _v="${_v%%[[:space:];]*}" ;;
  esac
  printf '%s' "${_v}"
}

#
# One call the pass makes of the database broker by itself ($@), said as one
# line of the pass: the broker's last line when that is its OK line, a NOTE
# naming the call with that line otherwise. A refusal is never an alarm and
# never the end of the pass: what the broker refuses stays as it is, nothing
# is tried again or forced, and the next pass asks anew. The line is
# repeated only as printable text of the broker's own shape, and never with
# a word the pass launchers read as an alarm in a pass's log: a row's host
# and a database's name are an account's to choose. A call that stopped
# after it changed something (scope-failed, baseline-settle-incomplete), or
# that an SQL statement failed in (sql-failed: never a policy refusal), is
# no refusal: each ALRT line of the broker's answer is relayed (printable,
# at most 20 lines of 512 characters, OOPS: said without its colon, a word
# the launchers read as an oops while the line is an alarm already) and the
# call's line is an ALRT too, so the pass is reported with errors, as a new
# account's failed switch is.
# Each login a settle revoked or dropped is named on an INFO line of its own
# (at most 20, printable, the alarm words kept out as above), so a login of
# an operator's own that loses its rights is never named in the broker's
# log alone.
_satellite_db_broker_call() {
  local _out _rc _last _kind="NOTE" _l _na=0 _ns=0
  _out=$(/usr/local/bin/boa-dbctl "$@" 2>&1 < /dev/null)
  _rc=$?
  _last=$(printf '%s' "${_out##*$'\n'}" | LC_ALL=C tr -cd ' -~' | cut -c1-300)
  case "${_last}" in
    "ERR 7 scope-failed "*|"ERR 7 baseline-settle-incomplete "*|"ERR 7 sql-failed "*) _kind="ALRT" ;;
  esac
  while IFS= read -r _l; do
    case "${_l}" in
      "ALRT: "*)
        [[ "${_kind}" == "ALRT" && "${_na}" -lt 20 ]] || continue
        _na=$(( _na + 1 ))
        _l=$(printf '%s' "${_l#ALRT: }" | LC_ALL=C tr -cd ' -~' | cut -c1-512)
        _msg "ALRT: database broker: ${_l//OOPS:/OOPS }"
        ;;
      "settled revoked "*|"settled dropped "*)
        [[ "${_ns}" -lt 20 ]] || continue
        _ns=$(( _ns + 1 ))
        _l=$(printf '%s' "${_l}" | LC_ALL=C tr -cd ' -~' | cut -c1-300)
        case "${_l}" in
          *ALRT*|*"FATAL ERROR"*|*OOPS:*|*"cannot open shared object file"*)
            _l="${_l#settled }"
            _l="settled ${_l%% *}: the login's name is in /var/log/boa/dbctl/dbctl.log"
            ;;
        esac
        _msg "INFO: database broker: ${_l}"
        ;;
    esac
  done <<< "${_out}"
  if [[ "${_rc}" == "0" && "${_last}" == "OK "* ]]; then
    _kind="INFO"
  elif [[ "${_last}" == "ERR "* ]]; then
    _last="$*: ${_last}"
  else
    _last="$*: no answer line, exit ${_rc}"
  fi
  case "${_last}" in
    *ALRT*|*"FATAL ERROR"*|*OOPS:*|*"cannot open shared object file"*)
      _last="$*: exit ${_rc}, its answer is in /var/log/boa/dbctl/dbctl.log"
      ;;
  esac
  _msg "${_kind}: database broker: ${_last}"
  return 0
}

# The account's control/ judged once a pass (_acct_ctrl_own): _sat_ctrl_has
# is 0 when the name $1 is in it and it is the account's own, and
# _sat_ctrl_foreign is 0 when it is not the account's own. The pass then
# neither reads nor writes there: the cnf's PHP versions, the platforms
# list and the pools stay as they are, and the run says why (ALRT).
_sat_ctrl_judge() {
  [ "${_SAT_CTRL_FOR:-}" = "${_USER}" ] && return 0
  _SAT_CTRL_FOR="${_USER}"
  _SAT_CTRL_OWN=YES
  if ! _SAT_CTRL_WHY=$(_acct_ctrl_own "${_USER}"); then
    _SAT_CTRL_OWN=NO
    _msg "ALRT: ${_ROOT}/static/control is not ${_USER}'s own (${_SAT_CTRL_WHY}); its control files are not read"
  fi
  return 0
}
_sat_ctrl_has() {
  _sat_ctrl_judge
  [ "${_SAT_CTRL_OWN}" = "YES" ] && [ -e "${_ROOT}/static/control/${1}" ]
}
_sat_ctrl_foreign() {
  _sat_ctrl_judge
  [ "${_SAT_CTRL_OWN}" = "NO" ]
}
#
# The new panel on by default on hosted systems (_if_hosted_sys), once for an
# account: cnf $1 without the marker _PANEL_UI_MIGRATED gets YES for _PANEL_API
# and _PANEL_UI, whether its lines say anything else or are missing, and the
# marker. A NO written after it stays, and so does one that was put there with
# the marker beforehand. An upgrade that leaves the panel alone
# (_PLATFORMS_ONLY=YES) can switch nothing on, so it changes nothing here and
# the next full one does. Asked before the cnf is sourced: it counts in the
# same pass.
_satellite_cnf_panel_ui_on() {
  local _k _v
  _if_hosted_sys
  [ "${_hostedSys}" = "YES" ] || return 0
  grep -aq "^### _PANEL_UI_MIGRATED" "${1}" 2> /dev/null && return 0
  _v=$(grep -a "^_PLATFORMS_ONLY=" "${1}" 2> /dev/null | tail -n 1 \
    | sed 's/^[^=]*=//; s/[[:space:]]#.*//' | tr -d '"'"'"' ')
  [ "${_v}" = "YES" ] && return 0
  for _k in _PANEL_API _PANEL_UI; do
    sed -i -E "s/^[[:space:]]*(export[[:space:]]+)?${_k}=.*/${_k}=YES/" "${1}"
    grep -aq "^${_k}=YES$" "${1}" 2> /dev/null || echo "${_k}=YES" >> "${1}"
  done
  echo "### _PANEL_UI_MIGRATED" >> "${1}"
  _msg "INFO: The new control panel is on by default for ${_USER} on this hosted system"
}
#
# Read or create Octopus cnf file.
_satellite_cnf() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_cnf"
    _debug_proc
  fi
  # The omega8.cc-hosted fleet (hostname ends in .aegir.cc) defaults the
  # per-account ghost-cleanup flags to YES, mirroring the barracuda.cnf seed
  # in _barracuda_cnf: only when the line is not already present in the cnf,
  # so the values are written as ordinary octopus.cnf lines and stay
  # operator-toggleable -- never forced on each run. Covers INIT (no cnf yet)
  # and upgrade (resolved before the append-missing pass below persists it),
  # so accounts created on a hosted box are born with the fleet defaults.
  if [[ "${_hName}" =~ ".aegir.cc"($) ]]; then
    grep -aq "^_GHOST_PLATFORMS_CLEANUP=" ${_octCnf} 2>/dev/null || _GHOST_PLATFORMS_CLEANUP=YES
    grep -aq "^_GHOST_VHOSTS_CLEANUP=" ${_octCnf} 2>/dev/null || _GHOST_VHOSTS_CLEANUP=YES
    grep -aq "^_GHOST_SITES_CLEANUP=" ${_octCnf} 2>/dev/null || _GHOST_SITES_CLEANUP=YES
    grep -aq "^_GHOST_SITE_FILES_CLEANUP=" ${_octCnf} 2>/dev/null || _GHOST_SITE_FILES_CLEANUP=YES
    grep -aq "^_GHOST_ALIASES_CLEANUP=" ${_octCnf} 2>/dev/null || _GHOST_ALIASES_CLEANUP=YES
  fi
  # Hosted and remotely managed systems (_if_hosted_sys: /root/.host8.cnf counts
  # too) have Grav and Textpattern on by default, as Backdrop is everywhere: a
  # new instance's cnf is born with YES, and in an existing one a NO seeded
  # before this default existed flips once (the _GRAV_TXP_SUPPORT_MIGRATED
  # marker below), so an operator's NO written after it stays. Self-hosted
  # systems keep the NO of the settings file.
  _if_hosted_sys
  if [ "${_hostedSys}" = "YES" ]; then
    grep -aq "^_GRAV_SUPPORT=" "${_octCnf}" 2>/dev/null || _GRAV_SUPPORT=YES
    grep -aq "^_TXP_SUPPORT=" "${_octCnf}" 2>/dev/null || _TXP_SUPPORT=YES
  fi
  # A hand-seeded cnf -- the documented opt-out creates /root/.oN.octopus.cnf
  # before boa in-octopus with _INSTANCE_GROUP=NO -- carries a line or two,
  # not the forty-odd the creation branch writes, and the append pass below
  # persists only a subset: the account's first upgrade then refused on the
  # email that was never written. A cnf without _MY_OCTO_EMAIL is such a
  # seed: keep its lines, write the full set, lay the seeded lines back.
  # Every read of the cnf here reads it as text (grep -a): a crash can
  # zero-fill a cnf's tail, and grep would then read the file as binary and
  # find none of its lines.
  _octSeed=""
  _octSeeded=NO
  if [ -e "${_octCnf}" ] && ! grep -aq "^_MY_OCTO_EMAIL=" ${_octCnf} 2> /dev/null; then
    _octSeeded=YES
  fi
  if [ "${_octSeeded}" = "YES" ] || [ ! -e "${_octCnf}" ]; then
    if [[ "${_MY_OCTO_EMAIL}" =~ "omega8.cc" ]] \
      || [[ "${_CLIENT_EMAIL}" =~ "omega8.cc" ]]; then
      _if_hosted_sys
      if [ "${_hostedSys}" != "YES" ]; then
        _msg "EXIT: You must enter **your** valid email address"
        _msg "EXIT: in the _MY_OCTO_EMAIL **and** _CLIENT_EMAIL variables"
        _clean_pid_exit
      fi
    fi
    ### A client control-panel account can never exist when _CLIENT_EMAIL
    ### equals _MY_OCTO_EMAIL: the uid-1 super-admin already owns that
    ### address and hosting_client refuses a duplicate, so the welcome
    ### email would ship control-panel login details for an account that
    ### does not exist. Refuse up front, before anything is created.
    ### Compared with mutt-era escaping stripped, so a\@b matches a@b.
    if [ -n "${_CLIENT_EMAIL}" ] \
      && [ "${_MY_OCTO_EMAIL//\\/}" = "${_CLIENT_EMAIL//\\/}" ]; then
      _msg "EXIT: _CLIENT_EMAIL must not be the same address as _MY_OCTO_EMAIL"
      _msg "EXIT: the control panel needs a separate client email for its account"
      _clean_pid_exit
    fi
    # The seed is read and removed only past the two gates above: an exit
    # there took the operator's file with it, and the re-run then installed
    # with the box defaults.
    if [ "${_octSeeded}" = "YES" ]; then
      _octSeed=$(grep -aE '^_[A-Z0-9_]+=' ${_octCnf} 2> /dev/null)
      rm -f ${_octCnf}
      _msg "NOTE: ${_octCnf} was hand-seeded; completing it with the install defaults, seeded lines kept"
    fi
    # Born with the new panel on a hosted system; a seeded NO is laid back below
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ]; then
      _PANEL_API=YES
      _PANEL_UI=YES
    fi
    _msg "INFO: Creating your ${_octCnf} config file"
    sleep 1
    echo "###"                                                   > ${_octCnf}
    echo "### Configuration created on ${_NOW} with"            >> ${_octCnf}
    echo "### Octopus version ${_X_VERSION}"                    >> ${_octCnf}
    echo "###"                                                  >> ${_octCnf}
    echo "_USER=\"${_USER}\""                                   >> ${_octCnf}
    echo "_MY_OCTO_EMAIL=\"${_MY_OCTO_EMAIL}\""                 >> ${_octCnf}
    echo "_PLATFORMS_LIST=\"${_PLATFORMS_LIST}\""               >> ${_octCnf}
    echo "_AUTOPILOT=${_AUTOPILOT}"                             >> ${_octCnf}
    echo "_HM_ONLY=${_HM_ONLY}"                                 >> ${_octCnf}
    echo "_PLATFORMS_ONLY=${_PLATFORMS_ONLY}"                   >> ${_octCnf}
    echo "_BACKDROP_SUPPORT=${_BACKDROP_SUPPORT}"               >> ${_octCnf}
    echo "### _BACKDROP_SUPPORT_MIGRATED"                       >> ${_octCnf}
    echo "_GRAV_SUPPORT=${_GRAV_SUPPORT}"                       >> ${_octCnf}
    echo "_TXP_SUPPORT=${_TXP_SUPPORT}"                         >> ${_octCnf}
    echo "_STATIC_COPIES=${_STATIC_COPIES}"                     >> ${_octCnf}
    echo "_PANEL_API=${_PANEL_API:-NO}"                         >> ${_octCnf}
    echo "_PANEL_UI=${_PANEL_UI:-NO}"                           >> ${_octCnf}
    # No _PANEL_TWO_FACTOR line here, not even NO: on the target of a move it
    # would switch off what the arriving panel has on
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ]; then
      echo "### _GRAV_TXP_SUPPORT_MIGRATED"                     >> "${_octCnf}"
      echo "### _PANEL_UI_MIGRATED"                             >> "${_octCnf}"
    fi
    echo "_DEBUG_MODE=${_DEBUG_MODE}"                           >> ${_octCnf}
    echo "_MY_OWNIP=${_MY_OWNIP}"                               >> ${_octCnf}
    echo "_THIS_DB_HOST=${_THIS_DB_HOST}"                       >> ${_octCnf}
    echo "_THIS_DB_PORT=${_THIS_DB_PORT}"                       >> ${_octCnf}
    echo "_DNS_SETUP_TEST=${_DNS_SETUP_TEST}"                   >> ${_octCnf}
    echo "_HOT_SAUCE=${_HOT_SAUCE}"                             >> ${_octCnf}
    echo "_USE_CURRENT=${_USE_CURRENT}"                         >> ${_octCnf}
    echo "_DEL_OLD_EMPTY_PLATFORMS=${_DEL_OLD_EMPTY_PLATFORMS}" >> ${_octCnf}
    echo "_GHOST_PLATFORMS_CLEANUP=${_GHOST_PLATFORMS_CLEANUP}" >> ${_octCnf}
    echo "_GHOST_VHOSTS_CLEANUP=${_GHOST_VHOSTS_CLEANUP}"       >> ${_octCnf}
    echo "_GHOST_SITES_CLEANUP=${_GHOST_SITES_CLEANUP}"         >> ${_octCnf}
    echo "_GHOST_SITE_FILES_CLEANUP=${_GHOST_SITE_FILES_CLEANUP}" >> ${_octCnf}
    echo "_GHOST_ALIASES_CLEANUP=${_GHOST_ALIASES_CLEANUP}"     >> ${_octCnf}
    echo "_INSTANCE_GROUP=${_INSTANCE_GROUP:-YES}"              >> ${_octCnf}
    echo "_SEND_UPGRADE_EMAIL=${_SEND_UPGRADE_EMAIL:-YES}"      >> ${_octCnf}
    echo "_DEL_OLD_BACKUPS=${_DEL_OLD_BACKUPS}"                 >> ${_octCnf}
    echo "_DEL_OLD_TMP=${_DEL_OLD_TMP}"                         >> ${_octCnf}
    echo "_LOCAL_NETWORK_IP=${_LOCAL_NETWORK_IP}"               >> ${_octCnf}
    echo "_PHP_FPM_VERSION=${_PHP_FPM_VERSION}"                 >> ${_octCnf}
    echo "_PHP_CLI_VERSION=${_PHP_CLI_VERSION}"                 >> ${_octCnf}
    echo "_PHP_FPM_WORKERS=${_PHP_FPM_WORKERS}"                 >> ${_octCnf}
    echo "_PHP_FPM_TIMEOUT=${_PHP_FPM_TIMEOUT}"                 >> ${_octCnf}
    echo "_PHP_FPM_MAX_CHILDREN_FORCE=${_PHP_FPM_MAX_CHILDREN_FORCE:-AUTO}" >> ${_octCnf}
    echo "_PHP_FPM_MEMORY_LIMIT_FORCE=${_PHP_FPM_MEMORY_LIMIT_FORCE:-AUTO}" >> ${_octCnf}
    echo "_PHP_FPM_RAM_PCT=${_PHP_FPM_RAM_PCT:-AUTO}"           >> ${_octCnf}
    echo "_PHP_FPM_CPU_FACTOR=${_PHP_FPM_CPU_FACTOR:-AUTO}"     >> ${_octCnf}
    echo "_LTD_PLATFORM_CLIENTS=\"${_LTD_PLATFORM_CLIENTS}\""   >> ${_octCnf}
    echo "_STRONG_PASSWORDS=${_STRONG_PASSWORDS}"               >> ${_octCnf}
    echo "_SQL_CONVERT=${_SQL_CONVERT}"                         >> ${_octCnf}
    echo "_RESERVED_RAM=${_RESERVED_RAM}"                       >> ${_octCnf}
    echo "###"                                                  >> ${_octCnf}
    echo "_DOMAIN=\"${_DOMAIN}\""                               >> ${_octCnf}
    echo "_CLIENT_EMAIL=\"${_CLIENT_EMAIL}\""                   >> ${_octCnf}
    echo "_CLIENT_OPTION=\"${_CLIENT_OPTION}\""                 >> ${_octCnf}
    echo "_CLIENT_SUBSCR=\"${_CLIENT_SUBSCR}\""                 >> ${_octCnf}
    echo "_CLIENT_CORES=\"${_CLIENT_CORES}\""                   >> ${_octCnf}
    echo "###"                                                  >> ${_octCnf}
    if [ -n "${_octSeed}" ]; then
      while IFS= read -r _seedLine; do
        [ -n "${_seedLine}" ] || continue
        _seedKey="${_seedLine%%=*}"
        _seedRep=$(printf '%s' "${_seedLine}" | sed 's/[&|\\]/\\&/g')
        if grep -aq "^${_seedKey}=" ${_octCnf} 2> /dev/null; then
          sed -i "s|^${_seedKey}=.*|${_seedRep}|" ${_octCnf}
        else
          echo "${_seedLine}" >> ${_octCnf}
        fi
        # this run reads these from the variables, not from the file: the
        # switch, static copies, the panel's interface and second sign-in
        # step, and the database server the install builds the account on, or
        # the INIT built it on this box and its first upgrade then synced the
        # account to the seeded server
        case "${_seedKey}" in
          _INSTANCE_GROUP|_STATIC_COPIES|_PANEL_API|_PANEL_UI|_PANEL_TWO_FACTOR|_THIS_DB_HOST|_THIS_DB_PORT|_THIS_DB_TLS)
            printf -v "${_seedKey}" '%s' "$(printf '%s' "${_seedLine#*=}" | sed 's/[[:space:]]#.*//' | tr -d '"'"'"' ')"
            ;;
        esac
      done <<< "${_octSeed}"
      # static copies need Grav support in this very run; without them a
      # seeded _GRAV_SUPPORT counts from the first upgrade on, as before
      if [ "${_STATIC_COPIES}" = "YES" ]; then
        _seedLine=$(grep '^_GRAV_SUPPORT=' <<< "${_octSeed}" | tail -n 1)
        [ -z "${_seedLine}" ] \
          || _GRAV_SUPPORT=$(printf '%s' "${_seedLine#*=}" | tr -d '"'"'"' ')
      fi
    fi
  else
    # a NUL byte (a crash can zero-fill the cnf's tail) ends bash's read of
    # the cnf there, and a key written after it is lost to this pass: every
    # NUL byte is dropped before the cnf is read
    _satellite_cnf_nul_heal "${_octCnf}"
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Reading your ${_octCnf} config file"
    fi
    # a last line without its line end would take the next setting added below
    # into its own value, and both would be lost
    [ -z "$(tail -c 1 "${_octCnf}")" ] || echo >> "${_octCnf}"
    sleep 1
    _PHP_FPM_WORKERS_TEST=$(grep -a _PHP_FPM_WORKERS ${_octCnf} 2>&1)
    if [[ "${_PHP_FPM_WORKERS_TEST}" =~ "_PHP_FPM_WORKERS" ]]; then
      _DO_NOTHING=YES
    else
      echo "_PHP_FPM_WORKERS=${_PHP_FPM_WORKERS}" >> ${_octCnf}
    fi
    _PHP_FPM_MAX_CHILDREN_FORCE_TEST=$(grep -a _PHP_FPM_MAX_CHILDREN_FORCE ${_octCnf} 2>&1)
    if [[ "${_PHP_FPM_MAX_CHILDREN_FORCE_TEST}" =~ "_PHP_FPM_MAX_CHILDREN_FORCE" ]]; then
      _DO_NOTHING=YES
    else
      echo "_PHP_FPM_MAX_CHILDREN_FORCE=${_PHP_FPM_MAX_CHILDREN_FORCE:-AUTO}" >> ${_octCnf}
    fi
    _PHP_FPM_MEMORY_LIMIT_FORCE_TEST=$(grep -a _PHP_FPM_MEMORY_LIMIT_FORCE ${_octCnf} 2>&1)
    if [[ "${_PHP_FPM_MEMORY_LIMIT_FORCE_TEST}" =~ "_PHP_FPM_MEMORY_LIMIT_FORCE" ]]; then
      _DO_NOTHING=YES
    else
      echo "_PHP_FPM_MEMORY_LIMIT_FORCE=${_PHP_FPM_MEMORY_LIMIT_FORCE:-AUTO}" >> ${_octCnf}
    fi
    _PHP_FPM_RAM_PCT_TEST=$(grep -a _PHP_FPM_RAM_PCT ${_octCnf} 2>&1)
    if [[ "${_PHP_FPM_RAM_PCT_TEST}" =~ "_PHP_FPM_RAM_PCT" ]]; then
      _DO_NOTHING=YES
    else
      echo "_PHP_FPM_RAM_PCT=${_PHP_FPM_RAM_PCT:-AUTO}" >> ${_octCnf}
    fi
    _PHP_FPM_CPU_FACTOR_TEST=$(grep -a _PHP_FPM_CPU_FACTOR ${_octCnf} 2>&1)
    if [[ "${_PHP_FPM_CPU_FACTOR_TEST}" =~ "_PHP_FPM_CPU_FACTOR" ]]; then
      _DO_NOTHING=YES
    else
      echo "_PHP_FPM_CPU_FACTOR=${_PHP_FPM_CPU_FACTOR:-AUTO}" >> ${_octCnf}
    fi
    _PHP_FPM_TIMEOUT_TEST=$(grep -a _PHP_FPM_TIMEOUT ${_octCnf} 2>&1)
    if [[ "${_PHP_FPM_TIMEOUT_TEST}" =~ "_PHP_FPM_TIMEOUT" ]]; then
      _DO_NOTHING=YES
    else
      echo "_PHP_FPM_TIMEOUT=${_PHP_FPM_TIMEOUT}" >> ${_octCnf}
    fi
    ### Retired: every PHP-FPM pool keeps one disable_functions list (since 2026-10-12)
    sed -i "/^_PHP_FPM_DENY=/d" ${_octCnf}
    wait
     _RESERVED_RAM_TEST=$(grep -a _RESERVED_RAM ${_octCnf} 2>&1)
    if [[ "${_RESERVED_RAM_TEST}" =~ "_RESERVED_RAM" ]]; then
      _DO_NOTHING=YES
    else
      echo "_RESERVED_RAM=${_RESERVED_RAM}" >> ${_octCnf}
    fi
    _PHP_FPM_VERSION_TEST=$(grep -a _PHP_FPM_VERSION ${_octCnf} 2>&1)
    if [[ "${_PHP_FPM_VERSION_TEST}" =~ "_PHP_FPM_VERSION" ]]; then
      _DO_NOTHING=YES
    else
      echo "_PHP_FPM_VERSION=${_PHP_FPM_VERSION}" >> ${_octCnf}
    fi
    _PHP_CLI_VERSION_TEST=$(grep -a _PHP_CLI_VERSION ${_octCnf} 2>&1)
    if [[ "${_PHP_CLI_VERSION_TEST}" =~ "_PHP_CLI_VERSION" ]]; then
      _DO_NOTHING=YES
    else
      echo "_PHP_CLI_VERSION=${_PHP_CLI_VERSION}" >> ${_octCnf}
    fi
    _PLATFORMS_ONLY_TEST=$(grep -a _PLATFORMS_ONLY ${_octCnf} 2>&1)
    if [[ "${_PLATFORMS_ONLY_TEST}" =~ "_PLATFORMS_ONLY" ]]; then
      _DO_NOTHING=YES
    else
      echo "_PLATFORMS_ONLY=${_PLATFORMS_ONLY}" >> ${_octCnf}
    fi
    _BACKDROP_SUPPORT_TEST=$(grep -a "^_BACKDROP_SUPPORT=" ${_octCnf} 2>&1)
    if [[ "${_BACKDROP_SUPPORT_TEST}" =~ "_BACKDROP_SUPPORT=" ]]; then
      _DO_NOTHING=YES
    else
      echo "_BACKDROP_SUPPORT=${_BACKDROP_SUPPORT}" >> ${_octCnf}
    fi
    ### Off on self-hosted systems, on by default on hosted ones (see the
    ### top of this function).
    _GRAV_SUPPORT_TEST=$(grep -a "^_GRAV_SUPPORT=" ${_octCnf} 2>&1)
    if [[ "${_GRAV_SUPPORT_TEST}" =~ "_GRAV_SUPPORT=" ]]; then
      _DO_NOTHING=YES
    else
      echo "_GRAV_SUPPORT=${_GRAV_SUPPORT}" >> ${_octCnf}
    fi
    _TXP_SUPPORT_TEST=$(grep -a "^_TXP_SUPPORT=" ${_octCnf} 2>&1)
    if [[ "${_TXP_SUPPORT_TEST}" =~ "_TXP_SUPPORT=" ]]; then
      _DO_NOTHING=YES
    else
      echo "_TXP_SUPPORT=${_TXP_SUPPORT}" >> ${_octCnf}
    fi
    ### Off everywhere: no hosted default, no flip.
    if ! grep -aq "^_STATIC_COPIES=" ${_octCnf} 2> /dev/null; then
      echo "_STATIC_COPIES=${_STATIC_COPIES}" >> ${_octCnf}
    fi
    ### One-shot opt-out migration; see the barracuda-side twin in
    ### system.sh.inc for the why. Runs before this cnf is sourced, so
    ### the flipped value takes effect in the same run.
    _BDR_MIGRATED_TEST=$(grep -a _BACKDROP_SUPPORT_MIGRATED ${_octCnf} 2>&1)
    if [[ ! "${_BDR_MIGRATED_TEST}" =~ "_BACKDROP_SUPPORT_MIGRATED" ]]; then
      sed -i "s/^_BACKDROP_SUPPORT=NO$/_BACKDROP_SUPPORT=YES/g" ${_octCnf}
      echo "### _BACKDROP_SUPPORT_MIGRATED" >> ${_octCnf}
    fi
    ### The same one-shot flip for Grav and Textpattern, on hosted systems
    ### only (see the top of this function); before the source, too.
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ] \
      && ! grep -aq "^### _GRAV_TXP_SUPPORT_MIGRATED" "${_octCnf}" 2> /dev/null; then
      sed -i "s/^_GRAV_SUPPORT=NO$/_GRAV_SUPPORT=YES/g" "${_octCnf}"
      sed -i "s/^_TXP_SUPPORT=NO$/_TXP_SUPPORT=YES/g" "${_octCnf}"
      echo "### _GRAV_TXP_SUPPORT_MIGRATED" >> "${_octCnf}"
      _msg "INFO: Grav and Textpattern support on by default on this hosted system"
    fi
    ### And for the new panel, by a marker of its own.
    _satellite_cnf_panel_ui_on "${_octCnf}"

    if ! _sat_ctrl_foreign && [ ! -e "${_ROOT}/static/control/fpm.info" ]; then
      # one version, as fpm.info is read below; any other text counts as none
      _PHP_FPM_VERSION=""
      if [ -e "${_ROOT}/log/fpm.txt" ]; then
        _PHP_FPM_VERSION=$(_satellite_php_vrn "$(_acct_read_in "${_ROOT}/log" fpm.txt)")
      fi
      if [ -z "${_PHP_FPM_VERSION}" ]; then
        _PHP_FPM_VERSION=8.4
      fi
      _acct_put_in "${_ROOT}/static/control" fpm.info "${_PHP_FPM_VERSION}"
    fi

    if _sat_ctrl_has fpm.info; then
      # one version, dotted or two-digit; other text is ignored: the cnf's
      # version stays and the file is left as it is
      _T_VRN=$(_satellite_php_vrn "$(_acct_own_read_in "${_ROOT}/static/control" fpm.info "${_USER}")")
      if [ -n "${_T_VRN}" ]; then
        _PHP_FPM_VERSION="${_T_VRN}"
        if [ "${_PHP_FPM_VERSION}" = "8.6" ] \
          && [ ! -x "/opt/php86/bin/php" ]; then
          if [ -x "/opt/php85/bin/php" ]; then
            _PHP_FPM_VERSION=8.5
          elif [ -x "/opt/php84/bin/php" ]; then
            _PHP_FPM_VERSION=8.4
          elif [ -x "/opt/php83/bin/php" ]; then
            _PHP_FPM_VERSION=8.3
          fi
        elif [ "${_PHP_FPM_VERSION}" = "8.5" ] \
          && [ ! -x "/opt/php85/bin/php" ]; then
          if [ -x "/opt/php84/bin/php" ]; then
            _PHP_FPM_VERSION=8.4
          elif [ -x "/opt/php83/bin/php" ]; then
            _PHP_FPM_VERSION=8.3
          elif [ -x "/opt/php82/bin/php" ]; then
            _PHP_FPM_VERSION=8.2
          elif [ -x "/opt/php81/bin/php" ]; then
            _PHP_FPM_VERSION=8.1
          fi
        elif [ "${_PHP_FPM_VERSION}" = "8.4" ] \
          && [ ! -x "/opt/php84/bin/php" ]; then
          if [ -x "/opt/php83/bin/php" ]; then
            _PHP_FPM_VERSION=8.3
          elif [ -x "/opt/php82/bin/php" ]; then
            _PHP_FPM_VERSION=8.2
          elif [ -x "/opt/php81/bin/php" ]; then
            _PHP_FPM_VERSION=8.1
          fi
        elif [ "${_PHP_FPM_VERSION}" = "8.3" ] \
          && [ ! -x "/opt/php83/bin/php" ]; then
          if [ -x "/opt/php82/bin/php" ]; then
            _PHP_FPM_VERSION=8.2
          elif [ -x "/opt/php81/bin/php" ]; then
            _PHP_FPM_VERSION=8.1
          fi
        elif [ "${_PHP_FPM_VERSION}" = "8.2" ] \
          && [ ! -x "/opt/php82/bin/php" ]; then
          if [ -x "/opt/php81/bin/php" ]; then
            _PHP_FPM_VERSION=8.1
          elif [ -x "/opt/php83/bin/php" ]; then
            _PHP_FPM_VERSION=8.3
          fi
        elif [ "${_PHP_FPM_VERSION}" = "8.1" ] \
          && [ ! -x "/opt/php81/bin/php" ]; then
          if [ -x "/opt/php82/bin/php" ]; then
            _PHP_FPM_VERSION=8.2
          elif [ -x "/opt/php83/bin/php" ]; then
            _PHP_FPM_VERSION=8.3
          fi
        elif [ "${_PHP_FPM_VERSION}" = "8.0" ] \
          && [ ! -x "/opt/php80/bin/php" ]; then
          if [ -x "/opt/php81/bin/php" ]; then
            _PHP_FPM_VERSION=8.1
          fi
        elif [ "${_PHP_FPM_VERSION}" = "7.4" ] \
          && [ ! -x "/opt/php74/bin/php" ]; then
          if [ -x "/opt/php81/bin/php" ]; then
            _PHP_FPM_VERSION=8.1
          fi
        elif [ "${_PHP_FPM_VERSION}" = "7.3" ] \
          && [ ! -x "/opt/php73/bin/php" ]; then
          if [ -x "/opt/php74/bin/php" ]; then
            _PHP_FPM_VERSION=7.4
          fi
        elif [ "${_PHP_FPM_VERSION}" = "7.2" ] \
          && [ ! -x "/opt/php72/bin/php" ]; then
          if [ -x "/opt/php74/bin/php" ]; then
            _PHP_FPM_VERSION=7.4
          fi
        elif [ "${_PHP_FPM_VERSION}" = "7.1" ] \
          && [ ! -x "/opt/php71/bin/php" ]; then
          if [ -x "/opt/php74/bin/php" ]; then
            _PHP_FPM_VERSION=7.4
          fi
        elif [ "${_PHP_FPM_VERSION}" = "7.0" ] \
          && [ ! -x "/opt/php70/bin/php" ]; then
          if [ -x "/opt/php74/bin/php" ]; then
            _PHP_FPM_VERSION=7.4
          fi
        elif [ "${_PHP_FPM_VERSION}" = "5.6" ] \
          && [ ! -x "/opt/php56/bin/php" ]; then
          if [ -x "/opt/php74/bin/php" ]; then
            _PHP_FPM_VERSION=7.4
          fi
        fi
        if [ -n "${_PHP_FPM_VERSION}" ]; then
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "VARS: Set _PHP_FPM_VERSION to ${_PHP_FPM_VERSION}"
          fi
          sed -i "s/^_PHP_FPM_VERSION=.*/_PHP_FPM_VERSION=${_PHP_FPM_VERSION}/g" ${_octCnf}
          _acct_put_in "${_ROOT}/log" fpm.txt "${_PHP_FPM_VERSION}"
          _acct_in_real_dir "${_ROOT}/static/control" _acct_pin_here \
            fpm.info "${_PHP_FPM_VERSION}" "${_USER}.ftp:${_ACCG:-users}"
        fi
      fi
    fi

    if ! _sat_ctrl_foreign && [ ! -e "${_ROOT}/static/control/cli.info" ]; then
      # one version, as cli.info is read below; any other text counts as none
      _PHP_CLI_VERSION=""
      if [ -e "${_ROOT}/log/cli.txt" ]; then
        _PHP_CLI_VERSION=$(_satellite_php_vrn "$(_acct_read_in "${_ROOT}/log" cli.txt)")
      fi
      if [ -z "${_PHP_CLI_VERSION}" ]; then
        _PHP_CLI_VERSION=8.4
      fi
      _acct_put_in "${_ROOT}/static/control" cli.info "${_PHP_CLI_VERSION}"
    fi

    if _sat_ctrl_has cli.info; then
      # one version, dotted or two-digit; other text is ignored: the cnf's
      # version stays and the file is left as it is
      _T_VRN=$(_satellite_php_vrn "$(_acct_own_read_in "${_ROOT}/static/control" cli.info "${_USER}")")
      if [ -n "${_T_VRN}" ]; then
        _PHP_CLI_VERSION="${_T_VRN}"
        if [ "${_PHP_CLI_VERSION}" = "8.6" ] \
          && [ ! -x "/opt/php86/bin/php" ]; then
          if [ -x "/opt/php85/bin/php" ]; then
            _PHP_CLI_VERSION=8.5
          elif [ -x "/opt/php84/bin/php" ]; then
            _PHP_CLI_VERSION=8.4
          elif [ -x "/opt/php83/bin/php" ]; then
            _PHP_CLI_VERSION=8.3
          fi
        elif [ "${_PHP_CLI_VERSION}" = "8.5" ] \
          && [ ! -x "/opt/php85/bin/php" ]; then
          if [ -x "/opt/php84/bin/php" ]; then
            _PHP_CLI_VERSION=8.4
          elif [ -x "/opt/php83/bin/php" ]; then
            _PHP_CLI_VERSION=8.3
          elif [ -x "/opt/php82/bin/php" ]; then
            _PHP_CLI_VERSION=8.2
          elif [ -x "/opt/php81/bin/php" ]; then
            _PHP_CLI_VERSION=8.1
          fi
        elif [ "${_PHP_CLI_VERSION}" = "8.4" ] \
          && [ ! -x "/opt/php84/bin/php" ]; then
          if [ -x "/opt/php83/bin/php" ]; then
            _PHP_CLI_VERSION=8.3
          elif [ -x "/opt/php82/bin/php" ]; then
            _PHP_CLI_VERSION=8.2
          elif [ -x "/opt/php81/bin/php" ]; then
            _PHP_CLI_VERSION=8.1
          fi
        elif [ "${_PHP_CLI_VERSION}" = "8.3" ] \
          && [ ! -x "/opt/php83/bin/php" ]; then
          if [ -x "/opt/php82/bin/php" ]; then
            _PHP_CLI_VERSION=8.2
          elif [ -x "/opt/php81/bin/php" ]; then
            _PHP_CLI_VERSION=8.1
          fi
        elif [ "${_PHP_CLI_VERSION}" = "8.2" ] \
          && [ ! -x "/opt/php82/bin/php" ]; then
          if [ -x "/opt/php81/bin/php" ]; then
            _PHP_CLI_VERSION=8.1
          elif [ -x "/opt/php83/bin/php" ]; then
            _PHP_CLI_VERSION=8.3
          fi
        elif [ "${_PHP_CLI_VERSION}" = "8.1" ] \
          && [ ! -x "/opt/php81/bin/php" ]; then
          if [ -x "/opt/php82/bin/php" ]; then
            _PHP_CLI_VERSION=8.2
          elif [ -x "/opt/php83/bin/php" ]; then
            _PHP_CLI_VERSION=8.3
          fi
        elif [ "${_PHP_CLI_VERSION}" = "8.0" ] \
          && [ ! -x "/opt/php80/bin/php" ]; then
          if [ -x "/opt/php81/bin/php" ]; then
            _PHP_CLI_VERSION=8.1
          fi
        elif [ "${_PHP_CLI_VERSION}" = "7.4" ] \
          && [ ! -x "/opt/php74/bin/php" ]; then
          if [ -x "/opt/php81/bin/php" ]; then
            _PHP_CLI_VERSION=8.1
          fi
        elif [ "${_PHP_CLI_VERSION}" = "7.3" ] \
          && [ ! -x "/opt/php73/bin/php" ]; then
          if [ -x "/opt/php74/bin/php" ]; then
            _PHP_CLI_VERSION=7.4
          fi
        elif [ "${_PHP_CLI_VERSION}" = "7.2" ] \
          && [ ! -x "/opt/php72/bin/php" ]; then
          if [ -x "/opt/php74/bin/php" ]; then
            _PHP_CLI_VERSION=7.4
          fi
        elif [ "${_PHP_CLI_VERSION}" = "7.1" ] \
          && [ ! -x "/opt/php71/bin/php" ]; then
          if [ -x "/opt/php74/bin/php" ]; then
            _PHP_CLI_VERSION=7.4
          fi
        elif [ "${_PHP_CLI_VERSION}" = "7.0" ] \
          && [ ! -x "/opt/php70/bin/php" ]; then
          if [ -x "/opt/php74/bin/php" ]; then
            _PHP_CLI_VERSION=7.4
          fi
        elif [ "${_PHP_CLI_VERSION}" = "5.6" ] \
          && [ ! -x "/opt/php56/bin/php" ]; then
          if [ -x "/opt/php74/bin/php" ]; then
            _PHP_CLI_VERSION=7.4
          fi
        fi
        if [ -n "${_PHP_CLI_VERSION}" ]; then
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "VARS: Set _PHP_CLI_VERSION to ${_PHP_CLI_VERSION}"
          fi
          sed -i "s/^_PHP_CLI_VERSION=.*/_PHP_CLI_VERSION=${_PHP_CLI_VERSION}/g" ${_octCnf}
          _acct_put_in "${_ROOT}/log" cli.txt "${_PHP_CLI_VERSION}"
          _acct_in_real_dir "${_ROOT}/static/control" _acct_pin_here \
            cli.info "${_PHP_CLI_VERSION}" "${_USER}.ftp:${_ACCG:-users}"
        fi
      fi
    fi

    _O_CONTRIB_UP_TEST=$(grep -a _O_CONTRIB_UP ${_octCnf} 2>&1)
    if [[ "${_O_CONTRIB_UP_TEST}" =~ "_O_CONTRIB_UP" ]]; then
      sed -i "s/^_O_CONTRIB_UP.*//g" ${_octCnf} &> /dev/null
      wait
      sed -i "/^$/d" ${_octCnf} &> /dev/null
      wait
    fi

    _ALLOW_UNSUPPORTED_TEST=$(grep -a _ALLOW_UNSUPPORTED ${_octCnf} 2>&1)
    if [[ "${_ALLOW_UNSUPPORTED_TEST}" =~ "_ALLOW_UNSUPPORTED" ]]; then
      sed -i "s/^_ALLOW_UNSUPPORTED.*//g" ${_octCnf} &> /dev/null
      wait
      sed -i "/^$/d" ${_octCnf} &> /dev/null
      wait
    fi

    _USE_STOCK_TEST=$(grep -a _USE_STOCK ${_octCnf} 2>&1)
    if [[ "${_USE_STOCK_TEST}" =~ "_USE_STOCK" ]]; then
      sed -i "s/^_USE_STOCK.*//g" ${_octCnf} &> /dev/null
      wait
      sed -i "/^$/d" ${_octCnf} &> /dev/null
      wait
    fi

    _HTTP_WILDCARD_TEST=$(grep -a _HTTP_WILDCARD ${_octCnf} 2>&1)
    if [[ "${_HTTP_WILDCARD_TEST}" =~ "_HTTP_WILDCARD" ]]; then
      sed -i "s/^_HTTP_WILDCARD.*//g" ${_octCnf} &> /dev/null
      wait
      sed -i "/^$/d" ${_octCnf} &> /dev/null
      wait
    fi

    _DEL_OLD_EMPTY_PLATFORMS_TEST=$(grep -a _DEL_OLD_EMPTY_PLATFORMS ${_octCnf} 2>&1)
    if [[ "${_DEL_OLD_EMPTY_PLATFORMS_TEST}" =~ "_DEL_OLD_EMPTY_PLATFORMS" ]]; then
      _DO_NOTHING=YES
    else
      echo "_DEL_OLD_EMPTY_PLATFORMS=${_DEL_OLD_EMPTY_PLATFORMS}" >> ${_octCnf}
    fi

    _GHOST_PLATFORMS_CLEANUP_TEST=$(grep -a _GHOST_PLATFORMS_CLEANUP ${_octCnf} 2>&1)
    if [[ "${_GHOST_PLATFORMS_CLEANUP_TEST}" =~ "_GHOST_PLATFORMS_CLEANUP" ]]; then
      _DO_NOTHING=YES
    else
      echo "_GHOST_PLATFORMS_CLEANUP=${_GHOST_PLATFORMS_CLEANUP}" >> ${_octCnf}
    fi

    _GHOST_VHOSTS_CLEANUP_TEST=$(grep -a _GHOST_VHOSTS_CLEANUP ${_octCnf} 2>&1)
    if [[ "${_GHOST_VHOSTS_CLEANUP_TEST}" =~ "_GHOST_VHOSTS_CLEANUP" ]]; then
      _DO_NOTHING=YES
    else
      echo "_GHOST_VHOSTS_CLEANUP=${_GHOST_VHOSTS_CLEANUP}" >> ${_octCnf}
    fi

    _GHOST_SITES_CLEANUP_TEST=$(grep -a _GHOST_SITES_CLEANUP ${_octCnf} 2>&1)
    if [[ "${_GHOST_SITES_CLEANUP_TEST}" =~ "_GHOST_SITES_CLEANUP" ]]; then
      _DO_NOTHING=YES
    else
      echo "_GHOST_SITES_CLEANUP=${_GHOST_SITES_CLEANUP}" >> ${_octCnf}
    fi

    _GHOST_SITE_FILES_CLEANUP_TEST=$(grep -a _GHOST_SITE_FILES_CLEANUP ${_octCnf} 2>&1)
    if [[ "${_GHOST_SITE_FILES_CLEANUP_TEST}" =~ "_GHOST_SITE_FILES_CLEANUP" ]]; then
      _DO_NOTHING=YES
    else
      echo "_GHOST_SITE_FILES_CLEANUP=${_GHOST_SITE_FILES_CLEANUP}" >> ${_octCnf}
    fi

    _GHOST_ALIASES_CLEANUP_TEST=$(grep -a _GHOST_ALIASES_CLEANUP ${_octCnf} 2>&1)
    if [[ "${_GHOST_ALIASES_CLEANUP_TEST}" =~ "_GHOST_ALIASES_CLEANUP" ]]; then
      _DO_NOTHING=YES
    else
      echo "_GHOST_ALIASES_CLEANUP=${_GHOST_ALIASES_CLEANUP}" >> ${_octCnf}
    fi

    _INSTANCE_GROUP_TEST=$(grep -a _INSTANCE_GROUP ${_octCnf} 2>&1)
    if [[ "${_INSTANCE_GROUP_TEST}" =~ "_INSTANCE_GROUP" ]]; then
      _DO_NOTHING=YES
    else
      echo "_INSTANCE_GROUP=${_INSTANCE_GROUP:-YES}" >> ${_octCnf}
    fi

    _SEND_UPGRADE_EMAIL_TEST=$(grep -a "^_SEND_UPGRADE_EMAIL=" ${_octCnf} 2>&1)
    if [[ "${_SEND_UPGRADE_EMAIL_TEST}" =~ "_SEND_UPGRADE_EMAIL=" ]]; then
      _DO_NOTHING=YES
    else
      echo "_SEND_UPGRADE_EMAIL=${_SEND_UPGRADE_EMAIL:-YES}" >> ${_octCnf}
    fi

    _DEL_OLD_BACKUPS_TEST=$(grep -a _DEL_OLD_BACKUPS ${_octCnf} 2>&1)
    if [[ "${_DEL_OLD_BACKUPS_TEST}" =~ "_DEL_OLD_BACKUPS" ]]; then
      _DO_NOTHING=YES
    else
      echo "_DEL_OLD_BACKUPS=${_DEL_OLD_BACKUPS}" >> ${_octCnf}
    fi

    _DEL_OLD_TMP_TEST=$(grep -a _DEL_OLD_TMP ${_octCnf} 2>&1)
    if [[ "${_DEL_OLD_TMP_TEST}" =~ "_DEL_OLD_TMP" ]]; then
      _DO_NOTHING=YES
    else
      echo "_DEL_OLD_TMP=${_DEL_OLD_TMP}" >> ${_octCnf}
    fi

    _STRONG_PASSWORDS_TEST=$(grep -a _STRONG_PASSWORDS ${_octCnf} 2>&1)
    if [[ "${_STRONG_PASSWORDS_TEST}" =~ "_STRONG_PASSWORDS" ]]; then
      _DO_NOTHING=YES
    else
      echo "_STRONG_PASSWORDS=${_STRONG_PASSWORDS}" >> ${_octCnf}
    fi

    _SQL_CONVERT_TEST=$(grep -a _SQL_CONVERT ${_octCnf} 2>&1)
    if [[ "${_SQL_CONVERT_TEST}" =~ "_SQL_CONVERT" ]]; then
      _DO_NOTHING=YES
    else
      echo "_SQL_CONVERT=${_SQL_CONVERT}" >> ${_octCnf}
    fi

    ### Retired: every server downloads the signed archives (since 2026-12-10)
    sed -i "/^_DL_MODE=/d;/^_FORCE_GIT_MIRROR=/d" ${_octCnf}

    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "NOTE! Please review all config options displayed below"
      sleep 3
      echo " "
      while read line; do
        echo "$line"
      done < ${_octCnf}
      echo " "
    fi

    _domDerived="${_DOMAIN}"
    if [ -e "${_octCnf}" ]; then
      source ${_octCnf}
    fi
    # A cnf copied from a sibling account (the nearest thing to a template
    # once the fetched one is gone) carries the sibling's _DOMAIN: at INIT
    # that hands the new account another account's hostmaster name. A domain
    # another account's cnf owns is never this one's; the derived name is.
    if [ "${_STATUS}" = "INIT" ] && [ -n "${_domDerived}" ] \
      && [ "${_DOMAIN}" != "${_domDerived}" ] \
      && grep -al "^_DOMAIN=\"${_DOMAIN}\"" /root/.*.octopus.cnf 2> /dev/null | grep -qv "^${_octCnf}$"; then
      _msg "NOTE: _DOMAIN ${_DOMAIN} in ${_octCnf} belongs to another account; using ${_domDerived}"
      _DOMAIN="${_domDerived}"
      sed -i "s|^_DOMAIN=.*|_DOMAIN=\"${_DOMAIN}\"|" ${_octCnf}
    fi
    _PRE_PLATFORMS_LIST="${_PLATFORMS_LIST}"
    if _sat_ctrl_has platforms.info; then
      ### the symbols of the account's file: blanks and line breaks made
      ### single spaces and every other character but 0-9 and A-Z dropped,
      ### by tr, never expanded as a file name pattern
      _PLATFORMS_LIST=$(_acct_own_read_in "${_ROOT}/static/control" platforms.info "${_USER}" \
        | tr -s '[:space:]' ' ' | tr -cd ' 0-9A-Z' | tr -s ' ')
      _PLATFORMS_LIST="${_PLATFORMS_LIST# }"
      _PLATFORMS_LIST="${_PLATFORMS_LIST% }"
      _msg "NOTE! Custom Platforms List: ${_PLATFORMS_LIST}"
      if [ -z "${_PLATFORMS_LIST}" ]; then
        _PLATFORMS_LIST="${_PRE_PLATFORMS_LIST}"
        _msg "NOTE! Default Platforms List: ${_PLATFORMS_LIST}"
      fi
    fi
    if [[ "${_MY_OCTO_EMAIL}" =~ "omega8.cc" ]]; then
      _if_hosted_sys
      if [ "${_hostedSys}" != "YES" ]; then
        _msg "EXIT: You must enter **your** valid email address in the"
        _msg "EXIT: _MY_OCTO_EMAIL variable in the ${_octCnf} file"
        _clean_pid_exit
      fi
    fi
    if [ "${_PHP_FPM_VERSION}" = "8.6" ] \
      || [ "${_PHP_CLI_VERSION}" = "8.6" ]; then
      if [ ! -x "/opt/php86/bin/php" ]; then
        if [ -x "/opt/php85/bin/php" ]; then
          _PHP_FPM_VERSION=8.5
          _PHP_CLI_VERSION=8.5
        elif [ -x "/opt/php84/bin/php" ]; then
          _PHP_FPM_VERSION=8.4
          _PHP_CLI_VERSION=8.4
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    elif [ "${_PHP_FPM_VERSION}" = "8.5" ] \
      || [ "${_PHP_CLI_VERSION}" = "8.5" ]; then
      if [ ! -x "/opt/php85/bin/php" ]; then
        if [ -x "/opt/php84/bin/php" ]; then
          _PHP_FPM_VERSION=8.4
          _PHP_CLI_VERSION=8.4
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    elif [ "${_PHP_FPM_VERSION}" = "8.4" ] \
      || [ "${_PHP_CLI_VERSION}" = "8.4" ]; then
      if [ ! -x "/opt/php84/bin/php" ]; then
        if [ -x "/opt/php83/bin/php" ]; then
          _PHP_FPM_VERSION=8.3
          _PHP_CLI_VERSION=8.3
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    elif [ "${_PHP_FPM_VERSION}" = "8.3" ] \
      || [ "${_PHP_CLI_VERSION}" = "8.3" ]; then
      if [ ! -x "/opt/php83/bin/php" ]; then
        if [ -x "/opt/php84/bin/php" ]; then
          _PHP_FPM_VERSION=8.4
          _PHP_CLI_VERSION=8.4
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    elif [ "${_PHP_FPM_VERSION}" = "8.2" ] \
      || [ "${_PHP_CLI_VERSION}" = "8.2" ]; then
      if [ ! -x "/opt/php82/bin/php" ]; then
        if [ -x "/opt/php83/bin/php" ]; then
          _PHP_FPM_VERSION=8.3
          _PHP_CLI_VERSION=8.3
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    elif [ "${_PHP_FPM_VERSION}" = "8.1" ] \
      || [ "${_PHP_CLI_VERSION}" = "8.1" ]; then
      if [ ! -x "/opt/php81/bin/php" ]; then
        if [ -x "/opt/php83/bin/php" ]; then
          _PHP_FPM_VERSION=8.3
          _PHP_CLI_VERSION=8.3
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    elif [ "${_PHP_FPM_VERSION}" = "8.0" ] \
      || [ "${_PHP_CLI_VERSION}" = "8.0" ]; then
      if [ ! -x "/opt/php80/bin/php" ]; then
        if [ -x "/opt/php83/bin/php" ]; then
          _PHP_FPM_VERSION=8.3
          _PHP_CLI_VERSION=8.3
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    elif [ "${_PHP_FPM_VERSION}" = "7.4" ] \
      || [ "${_PHP_CLI_VERSION}" = "7.4" ]; then
      if [ ! -x "/opt/php74/bin/php" ]; then
        if [ -x "/opt/php83/bin/php" ]; then
          _PHP_FPM_VERSION=8.3
          _PHP_CLI_VERSION=8.3
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    elif [ "${_PHP_FPM_VERSION}" = "7.3" ] \
      || [ "${_PHP_CLI_VERSION}" = "7.3" ]; then
      if [ ! -x "/opt/php73/bin/php" ]; then
        if [ -x "/opt/php74/bin/php" ]; then
          _PHP_FPM_VERSION=7.4
          _PHP_CLI_VERSION=7.4
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    elif [ "${_PHP_FPM_VERSION}" = "7.2" ] \
      || [ "${_PHP_CLI_VERSION}" = "7.2" ]; then
      if [ ! -x "/opt/php72/bin/php" ]; then
        if [ -x "/opt/php74/bin/php" ]; then
          _PHP_FPM_VERSION=7.4
          _PHP_CLI_VERSION=7.4
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    elif [ "${_PHP_FPM_VERSION}" = "7.1" ] \
      || [ "${_PHP_CLI_VERSION}" = "7.1" ]; then
      if [ ! -x "/opt/php71/bin/php" ]; then
        if [ -x "/opt/php74/bin/php" ]; then
          _PHP_FPM_VERSION=7.4
          _PHP_CLI_VERSION=7.4
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    elif [ "${_PHP_FPM_VERSION}" = "7.0" ] \
      || [ "${_PHP_CLI_VERSION}" = "7.0" ]; then
      if [ ! -x "/opt/php70/bin/php" ]; then
        if [ -x "/opt/php74/bin/php" ]; then
          _PHP_FPM_VERSION=7.4
          _PHP_CLI_VERSION=7.4
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    elif [ "${_PHP_FPM_VERSION}" = "5.6" ] \
      || [ "${_PHP_CLI_VERSION}" = "5.6" ]; then
      if [ ! -x "/opt/php56/bin/php" ]; then
        if [ -x "/opt/php74/bin/php" ]; then
          _PHP_FPM_VERSION=7.4
          _PHP_CLI_VERSION=7.4
        else
          _PHP_FPM_VERSION=
          _PHP_CLI_VERSION=
        fi
      fi
    else
      _PHP_FPM_VERSION=8.4
      _PHP_CLI_VERSION=8.4
    fi
    if [ -z "${_PHP_FPM_VERSION}" ] || [ -z "${_PHP_CLI_VERSION}" ]; then
      _msg "EXIT: You must specify already installed PHP version"
      _msg "EXIT: in both _PHP_FPM_VERSION and _PHP_CLI_VERSION"
      _clean_pid_exit
    fi
  fi

  if [ ! -z "${_LOCAL_NETWORK_IP}" ] \
    && [ "${_THIS_HOST}" != "aegir.local" ]; then
    _DNS_SETUP_TEST=NO
    _MY_OWNIP="${_LOCAL_NETWORK_IP}"
  fi
}

#
# Fix advanced cron IP for cURL requests.
_satellite_fix_cron_curl() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_fix_cron_curl"
    _debug_proc
  fi
  if [ -e "${_ROOT}/.drush/hostmaster.alias.drushrc.php" ]; then
    _THIS_HM_ROOT=$(_satellite_hm_alias_get "root'")
    _pthA="profiles/hostmaster/modules/aegir/hosting/cron"
    _pthB="hosting_cron.module"
    ### Edited only in the account's own real hostmaster tree, never
    ### through a link put at the module or on the way to it.
    if _satellite_hm_path_ok "${_THIS_HM_ROOT}" \
      && [ -e "${_THIS_HM_ROOT}/${_pthA}/${_pthB}" ]; then
      _acct_in_real_dir "${_THIS_HM_ROOT}/${_pthA}" _satellite_copy_here \
        "${_pthB}" "${_pthB}" "s/127.0.0.1/${_CRON_IP}/g"
    fi
  fi
}

#
# Fix multi-IP cron access.
_satellite_fix_multi_ip_cron_access() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_fix_multi_ip_cron_access"
    _debug_proc
  fi
  [ -e "/root/.local.IP.list.allow" ] && rm -f /root/.local.IP.list.allow
  for _IP in `cat /root/.local.IP.list \
    | cut -d '#' -f1 \
    | sort \
    | uniq \
    | tr -d "\s"`;do echo "  allow        ${_IP};" >> \
      /root/.local.IP.list.allow;done
  echo "  allow 127.0.0.1;" >> /root/.local.IP.list.allow
  ###
  ### Only the locations kept for the box itself (FPM status and ping, the
  ### cron entry points) take the box's other addresses: they are the ones
  ### that allow 127.0.0.1. A location that denies everyone (backup_migrate
  ### files, config sync dirs) stays closed to the box as well, or every proxy
  ### that connects from it (the wildcard SSL front, an HTTPS proxy in pre.d)
  ### would serve those files to any visitor. Each pass first drops the lines
  ### it added before, in its own padded format, and any allow line inside
  ### those two locations, so a file expanded by an older pass heals too. The
  ### rendered subdir vhosts were copied from the template, so they get the
  ### same treatment. These dirs belong to the instance user, so a symlink is
  ### skipped, the new text is staged in a root-only dir, and sed -i writes a
  ### new file and renames it over the path, never through it. mawk has no
  ### {n} repetition and before 1.3.4 no [:class:] sets: both are spelled out.
  ###
  local _f _d _t
  _d=$(mktemp -d /var/backups/.boa-multi-ip.XXXXXX 2>/dev/null) || return 0
  _t="${_d}/stage"
  for _f in ${_octTpl}/Inc/vhost_include.tpl.php \
    ${_octTpl}/subdir.tpl.php \
    ${_octInc}/nginx_vhost_common.conf \
    ${_ROOT}/config/server_master/nginx/subdir.d/*/*.conf; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    awk -v list="/root/.local.IP.list.allow" '
      BEGIN { while ((getline _l < list) > 0) _ips[++_n] = _l }
      /^[ \t]*location[ \t].*files\/(backup_migrate\/|config_)/ { _closed = 1; _depth = 0 }
      {
        _o = gsub(/\{/, "{"); _c = gsub(/\}/, "}")
        if (_closed) _depth += _o - _c
        _drop = 0
        if ($0 ~ /^[ \t]*allow        [^ ;]+;[ \t\r]*$/) _drop = 1
        else if (_closed && $0 ~ /^[ \t]*allow[ \t]/) _drop = 1
        else if ($0 ~ /^[ \t]*allow 127\.0\.0\.1;[ \t\r]*$/) {
          match($0, /^[ \t]*/); _ind = substr($0, 1, RLENGTH)
          for (_i = 1; _i <= _n; _i++) { _s = _ips[_i]; sub(/^[ \t]*/, _ind, _s); print _s }
          _drop = 1
        }
        if (!_drop) print
        if (_closed && _depth <= 0 && (_o || _c)) _closed = 0
      }' "${_f}" > "${_t}"
    if [ -s "${_t}" ] && [ -s "${_f}" ] && ! cmp -s "${_t}" "${_f}"; then
      sed -i -e "1r ${_t}" -e d "${_f}"
    fi
  done
  rm -rf "${_d}"
}

#
# Sub Force advanced Nginx configuration.
_satellite_sub_satellite_force_advanced_nginx_config() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_sub_satellite_force_advanced_nginx_config"
    _debug_proc
  fi
  if [ -d "${_octInc}" ]; then
    _PHP_SV=${_PHP_FPM_VERSION//[^0-9]/}
    if [ -z "${_PHP_SV}" ]; then
      _PHP_SV=84
    fi
    if [ -e "/opt/php${_PHP_SV}/etc/php${_PHP_SV}-fpm.conf" ]; then
      # Only the line that sets $user_socket, matched from its start: the Drupal
      # 8+ cron locations set $boa_cron_pool from it, and a rewrite of that
      # line leaves every scheduled cron call without a socket (502).
      sed -i "s/^\([[:space:]]*\)set \$user_socket .*/\1set \$user_socket \"${_USER}\";/" ${_octTpl}/Inc/vhost_include.tpl.php &> /dev/null
      sed -i "s/^\([[:space:]]*\)set \$user_socket .*/\1set \$user_socket \"${_USER}\";/" ${_octTpl}/subdir.tpl.php &> /dev/null
      sed -i "s/^\([[:space:]]*\)set \$user_socket .*/\1set \$user_socket \"${_USER}\";/" ${_octInc}/nginx_vhost_common.conf &> /dev/null
    fi
    if [ ! -z "${_CUSTOM_COLLATION_SQL}" ]; then
      _SITES_COLLATION_SQL=${_CUSTOM_COLLATION_SQL}
    fi
    if [ ! -z "${_SITES_COLLATION_SQL}" ]; then
      sed -i "s/utf8mb4_unicode_ci/${_SITES_COLLATION_SQL}/g" ${_octSetTpl}/provision_drupal_settings_10.tpl.php &> /dev/null
      sed -i "s/utf8mb4_unicode_ci/${_SITES_COLLATION_SQL}/g" ${_octSetTpl}/provision_drupal_settings_9.tpl.php &> /dev/null
      sed -i "s/utf8mb4_unicode_ci/${_SITES_COLLATION_SQL}/g" ${_octSetTpl}/provision_drupal_settings_8.tpl.php &> /dev/null
      sed -i "s/utf8mb4_unicode_ci/${_SITES_COLLATION_SQL}/g" ${_octSetTpl}/provision_drupal_settings_7.tpl.php &> /dev/null
      sed -i "s/utf8mb4_unicode_ci/${_SITES_COLLATION_SQL}/g" ${_octSetTpl}/provision_drupal_settings_6.tpl.php &> /dev/null
      sed -i "s/utf8mb4_general_ci/${_SITES_COLLATION_SQL}/g" ${_octSetTpl}/provision_drupal_settings_10.tpl.php &> /dev/null
      sed -i "s/utf8mb4_general_ci/${_SITES_COLLATION_SQL}/g" ${_octSetTpl}/provision_drupal_settings_9.tpl.php &> /dev/null
      sed -i "s/utf8mb4_general_ci/${_SITES_COLLATION_SQL}/g" ${_octSetTpl}/provision_drupal_settings_8.tpl.php &> /dev/null
      sed -i "s/utf8mb4_general_ci/${_SITES_COLLATION_SQL}/g" ${_octSetTpl}/provision_drupal_settings_7.tpl.php &> /dev/null
      sed -i "s/utf8mb4_general_ci/${_SITES_COLLATION_SQL}/g" ${_octSetTpl}/provision_drupal_settings_6.tpl.php &> /dev/null
    fi
    _CRON_IP=${_THISHTIP//[^0-9.]/}
    if [ ! -e "/root/.local.IP.list" ]; then
      rm -f /root/.tmp.IP.list*
      rm -f /root/.local.IP.list*
    fi
    ### The list is made once, and only the daily firewall run added an
    ### address to it later, so a pass on a cloned or re-addressed box found
    ### its own address missing and skipped the two calls below. Every
    ### address the box holds now is added here, as that run writes it, and
    ### an address counts as listed only as a whole entry.
    for _IP in $(hostname -I 2> /dev/null); do
      [[ "${_IP}" =~ ^[0-9A-Fa-f.:]+$ ]] || continue
      if ! sed -e 's/#.*//' -e 's/[[:space:]]//g' /root/.local.IP.list 2> /dev/null \
        | grep -qxF -- "${_IP}"; then
        echo "${_IP} # local IP address" >> /root/.local.IP.list
      fi
    done
    _IP_PRESENT=NO
    if [ ! -z "${_CRON_IP}" ] \
      && sed -e 's/#.*//' -e 's/[[:space:]]//g' /root/.local.IP.list 2> /dev/null \
        | grep -qxF -- "${_CRON_IP}"; then
      _IP_PRESENT=YES
    fi
    if [ "${_IP_PRESENT}" = "YES" ]; then
      _satellite_fix_multi_ip_cron_access
      _satellite_fix_cron_curl
    elif [ -z "${_CRON_IP}" ]; then
      _msg "NOTE: cron routes stay open to 127.0.0.1 only: no address is known for this box"
    else
      _msg "NOTE: cron routes stay open to 127.0.0.1 only: ${_CRON_IP} is not an address of this box"
    fi
  fi
}

#
# Force advanced Nginx configuration.
_satellite_force_advanced_nginx_config() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_force_advanced_nginx_config"
    _debug_proc
  fi
  _satellite_sub_satellite_force_advanced_nginx_config
  if [ -e "${_ROOT}/config/includes/nginx_vhost_common.conf" ]; then
    # removed inside the instance user's real config/includes only
    _acct_in_real_dir "${_ROOT}/config/includes" rm -f -- \
      ./nginx_advanced_include.conf ./nginx_legacy_include.conf \
      ./nginx_modern_include.conf ./nginx_octopus_include.conf \
      ./nginx_simple_include.conf
  fi
}

#
# The instance's own .tmp and .drush on an upgrade: the CLI keeps no php.ini
# there (its version's global ini applies, the temp paths come from TMPDIR),
# only the directories and the release serial's stamp.
_satellite_update_local_dirs_cli() {
  local _T_N
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_update_local_dirs_cli"
    _debug_proc
  fi
  _U_HD="${_ROOT}/.drush"
  _U_TP="${_ROOT}/.tmp"
  if [ ! -e "${_DRUSH_FILE}" ]; then
    return 1  # Exit the function but continue the script
  fi
  if [ ! -d "${_U_TP}" ] \
    || [ ! -e "${_U_HD}/.ctrl.${_tRee}.${_xSrl}.pid" ]; then
    # The instance user owns ${_ROOT} and can swap .tmp or .drush for a link
    # (its own Drush runs just before this): a link there is removed, the age
    # sweep never resolves a path through a name (bare path, -execdir), and
    # every remove and write happens inside the real directory
    [ -L "${_U_TP}" ] && rm -f "${_U_TP}"
    [ -L "${_U_HD}" ] && rm -f "${_U_HD}"
    mkdir -p ${_U_TP}
    mkdir -p ${_U_HD}
    _U_REAL="$(cd -P -- "${_ROOT}" 2> /dev/null && /bin/pwd -P)"
    # aged out only when .tmp is the instance user's own (or the empty one just made):
    # a root-owned directory of the tree renamed onto the name is left alone.
    # Only what root or the account's own identities own is removed
    # (_satellite_aged_rm_own_here): the account can rename into .tmp what
    # another account left group-writable, which stays whole and is counted
    # on one NOTE line
    _T_N=$( cd -P -- "${_U_TP}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_U_REAL}/.tmp" ] || exit 0
      [ "$(stat -c %U .)" = "${_USER}" ] \
        || { [ "$(stat -c %u .)" = "0" ] && [ -z "$(ls -A . 2> /dev/null)" ]; } || exit 0
      touch . && chmod 02755 .
      _satellite_aged_rm_own_here 0 )
    _satellite_left_note "${_T_N}" "in place in ${_U_TP}"
    # the stamp is created exclusively, never through a link at the name
    ( cd -P -- "${_U_HD}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_U_REAL}/.drush" ] || exit 0
      mkdir -p ./sys ./xts ./usr
      rm -f -- ./.ctrl.php* "./.ctrl.${_tRee}.${_xSrl}.pid"
      echo | dd of="./.ctrl.${_tRee}.${_xSrl}.pid" conv=excl status=none 2> /dev/null
    )
  fi
}

#
# drush.php or drush.launcher of the account's own Drush (tools/drush, the
# instance user's) edited with the sed script $2 inside the real directory,
# as _satellite_copy_here edits: never through a link put at the file or at
# tools/ or drush/ on the way.
_satellite_tools_drush_edit() {
  _acct_in_real_dir "${_ROOT}/tools/drush" _satellite_copy_here \
    "${1}" "${1}" "${2}"
}

#
# The PHP the account's Drush launcher defaults to: the CLI binary of
# _PHP_CLI_VERSION, printed only when it is installed.
_satellite_drush_lnch_php() {
  local _p="/opt/php${_PHP_CLI_VERSION//./}/bin/php"
  [ -x "${_p}" ] || return 1
  printf '%s\n' "${_p}"
}
#
# The launcher's edit as one sed script, the DRUSH_PHP default $1: made on a
# fresh copy before it goes in (_satellite_child_b_install_drush) and on the
# tree in place after AegirSetupB (_satellite_update_drush_php_cli).
_satellite_drush_lnch_sed() {
  printf '%s\n%s\n%s' "1s/^#\!.*/#\!\/bin\/bash/" "/^export DRUSH_PHP=/d" \
    "1a export DRUSH_PHP=\"\${DRUSH_PHP:-${1}}\""
}

#
# Update php-cli for Drush.
_satellite_update_drush_php_cli() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_update_drush_php_cli"
    _debug_proc
  fi
  _DRUSH_FILE="${_ROOT}/tools/drush/drush.php"
  if [ "${_PHP_CLI_VERSION}" = "8.6" ] && [ -x "/opt/php86/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php86\/bin\/php/g" &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "8.5" ] && [ -x "/opt/php85/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php85\/bin\/php/g" &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "8.4" ] && [ -x "/opt/php84/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php84\/bin\/php/g" &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "8.3" ] && [ -x "/opt/php83/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php83\/bin\/php/g" &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "8.2" ] && [ -x "/opt/php82/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php82\/bin\/php/g" &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "8.1" ] && [ -x "/opt/php81/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php81\/bin\/php/g" &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "8.0" ] && [ -x "/opt/php80/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php80\/bin\/php/g" &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "7.4" ] && [ -x "/opt/php74/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php74\/bin\/php/g" &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "7.3" ] && [ -x "/opt/php73/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php73\/bin\/php/g" &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "7.2" ] && [ -x "/opt/php72/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php72\/bin\/php/g" &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "7.1" ] && [ -x "/opt/php71/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php71\/bin\/php/g" &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "7.0" ] && [ -x "/opt/php70/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php70\/bin\/php/g" &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "5.6" ] && [ -x "/opt/php56/bin/php" ]; then
    _satellite_tools_drush_edit drush.php "s/^#\!\/.*/#\!\/opt\/php56\/bin\/php/g" &> /dev/null
  else
    _msg "${_STATUS} B: FATAL ERROR: _PHP_CLI_VERSION is not set correctly"
    _msg "${_STATUS} B: FATAL ERROR: Aborting AegirSetupB installer NOW!"
    # Root-side pass (called from _satellite_run_child_b after the B child
    # exited): signal root's own outcome in the root-owned tree like the abort
    # right after the B check does -- never a root touch inside the
    # instance-owned dir (1145fc647's invariant).
    touch "/opt/tmp/state/.root/${_USER}/status-AegirSetupA-FAIL"
    exit 1
  fi
  # The shebang pin on drush.php is bypassed whenever the drush 8 finder
  # runs: it execs drush.launcher, which re-selects PHP via `which php`.
  # The launcher also cannot run at all via its stock `env sh` shebang,
  # because /bin/sh is websh, which refuses user-area scripts. Run it
  # under bash and default its native DRUSH_PHP to the pin -- default,
  # not override: websh exports DRUSH_PHP per invocation from the
  # static/control files (cli.info + instant phpNN.info switches), and
  # that runtime choice must always win over the baked pin.
  _DRUSH_LNCH="${_ROOT}/tools/drush/drush.launcher"
  _LNCH_PHP="$(_satellite_drush_lnch_php)"
  if [ -e "${_DRUSH_LNCH}" ] && [ -n "${_LNCH_PHP}" ]; then
    # One edit, put back as one file: a Drush started meanwhile finds the old
    # default or the new one, never a launcher without it. A copy AegirSetupB
    # put in already carries it, so there the same lines are written again.
    _satellite_tools_drush_edit drush.launcher \
      "$(_satellite_drush_lnch_sed "${_LNCH_PHP}")" &> /dev/null
  fi
}

# What $1 is, for an alert: a link with its owner and where it points, or
# the file type and owner.
_satellite_what_is() {
  if [ -L "${1}" ]; then
    echo "a link of uid $(stat -c %u -- "${1}" 2> /dev/null) to $(readlink -- "${1}")"
  else
    echo "a $(stat -c '%F of uid %u' -- "${1}" 2> /dev/null)"
  fi
}
# The pass stopped at the store, each argument said first as a line of its
# own: a name of root's there that this store does not use is left for the
# admin as it is, never removed, followed or built around.
_satellite_store_stop() {
  local _l
  for _l in "$@"; do
    _msg "${_STATUS} A: FATAL ERROR: ${_l}"
  done
  _msg "${_STATUS} A: FATAL ERROR: Aborting AegirSetupA installer NOW!"
  touch "/opt/tmp/state/.root/${_USER}/status-AegirSetupA-FAIL"
  exit 1
}
# Why a name of root's in the store can be one this store does not use,
# and how to repair it, by who put it there: the second line of the FATAL
# that names it. Root's passes re-own what is in the store, so no owner
# there or behind a link tells who made it; only the admin's own records
# do. The platforms built on shared code link into the store by these
# names, so a directory an admin moved elsewhere behind the link is moved
# back into place, never left behind; anything else is never moved into
# the store, which is restored from a backup.
_satellite_store_name_why() {
  echo "an earlier release's recursive chown to root also re-owned what an account had left in the store, and root's passes re-own what is in the store, so a link or file of root's at this name can be the account's work, and neither its owner nor the owner of what it leads to tells who made them. To repair, check what it is (a link: where it leads). A link to a directory an admin moved elsewhere (known from your own records, never from an owner): remove the link (rm removes a link itself, never what it leads to), move that directory to this name (or mount it here) and run the upgrade again; never just remove the link: the platforms built on shared code link into the store by this name, and an empty directory here gets back only what this release builds (${_DRUPAL6}, ${_DRUPAL7} and its own shared code), so every site on an older shared core or an older release's shared code stays down until its trees are back. Anything else (a file, or a link not known to be an admin's, whoever owns it or what it leads to): what it holds or leads to can be an account's work, so never move it into the store; remove it, restore this directory from a backup (or let the pass make it an empty directory of root's and the next upgrade that builds platforms make what this release builds, with every site on an older shared core or an older release's shared code down until its trees are back) and run the upgrade again"
}
# The pass stopped at a link of root's at the store that is not used ($1:
# why), with the rule the link is used by, what can leave such a link
# there, and how to repair it by who put the store where it leads, or
# with $2 as that second line when there is one; the link and where it
# leads are left as they are. Earlier releases' chowns by path went
# through the link, so no owner tells who made the link or the directory
# it leads to; only the admin's own records do. The platforms built on
# shared code link into the store, so a store an admin moved elsewhere is
# moved to /data/disk/all before the link is pointed there: an empty store
# gets back only what the current release builds. Anything else is never
# moved into the store, which is restored from a backup instead. The
# store is kept behind a link only in the real directory /data/disk/all,
# so when that name holds a link or anything but a directory, the first
# line says so and to remove it first: no repair can put the store there
# while it does.
_satellite_store_link_stop() {
  local _w=""
  if [ -z "${2:-}" ] && { [ -L /data/disk/all ] \
    || { [ -e /data/disk/all ] && [ ! -d /data/disk/all ]; }; }; then
    _w="; /data/disk/all is $(_satellite_what_is /data/disk/all), not the real directory the store has to be: remove it first (rm removes a link itself, never what it leads to), make /data/disk/all a directory of root's and repair as below"
  fi
  _msg "${_STATUS} A: FATAL ERROR: ${_D} is $(_satellite_what_is "${_D}"), not used, left in place: ${1}${_w}"
  if [ -n "${2:-}" ]; then
    _msg "${_STATUS} A: FATAL ERROR: ${2}"
  else
    _msg "${_STATUS} A: FATAL ERROR: a link of root's at ${_D} is used only when it leads to /data/disk/all, the directory named all directly in the real /data/disk, and every link on the way and every directory above it is root's and closed to others. An earlier release's recursive chown to root also re-owned a link an account had left at ${_D}, and earlier releases' chowns to root by path went through such a link into the directory it led to, so this link can be the account's work, and neither its owner nor the owner of what it leads to tells who made them. To repair, check where it points (readlink ${_D}). A store an admin moved there (known from your own records, never from an owner): move its content to /data/disk/all (or mount it there), point ${_D} at /data/disk/all and run the upgrade again; never just re-point or remove the link: the platforms built on shared code link into the store, and an empty store gets back only what this release builds (${_DRUPAL6}, ${_DRUPAL7} and its own shared code), so every site on an older shared core or an older release's shared code stays down until its trees are back. Anything else, whoever owns it: its content can be an account's work, so never move it into the store; restore the store into /data/disk/all from a backup (or make /data/disk/all an empty directory of root's and let the next upgrade that builds platforms make what this release builds, with every site on an older shared core or an older release's shared code down until its trees are back), then point ${_D} at /data/disk/all and run the upgrade again"
  fi
  _satellite_store_stop
}
#
# The shared trees this pass needs, built by root before the platform build
# runs as the account: AegirSetupC's shared phase (the same catalogue,
# platform list and download mode the account's phase reads) makes the
# D6/D7 cores in 000/core and the shared platforms in ${_CORE}, each in a
# stage directory beside its name, moved into place when it is complete
# (every fetch for it succeeded and what the build makes is in it).
# The account's phase only reads the store: nothing in it is handed over.
# Archives are unpacked as the account's build unpacked them (owned by the
# one who unpacks, modes under the umask), and the modes the build sets (a
# cache or files directory open to all, a settings.php writable by all) are
# closed to others in the stage before it is placed, and again over what
# the phase made (_satellite_lent_back_here).
#
# The store's one-time pass (_SAT_REBUILD, decided in
# _satellite_create_shared_dirs while 000 holds no ${_SAT_REBUILT}): earlier
# releases let the account build these trees and own the store while it
# did, so what an account wrote there then is root's now and cannot be told
# apart by owner or mode. On the first pass that builds platforms
# (_SAT_REBUILD=YES), the bundles already in ${_CORE} are fetched again (the
# forced check_fix path), so is the bundle a current core links from an
# earlier serial (_satellite_core_bundles_redo), every tree the shared phase
# makes that is already there is built again and swapped in, and every
# POSIX ACL in the store is removed (_satellite_store_no_acl_here; the daily
# sweep then puts back the owners and modes the store keeps). Nothing is
# replaced by what a failed fetch left: what could not be fetched or built
# again stays as it was and is named in 000 (${_SAT_REBUILD_LEFT}), and the
# next pass (_SAT_REBUILD=LEFT) does only that, so an archive the mirror
# keeps failing costs that one item on each pass, never the whole pass
# again. The record in 000 is written only when nothing is left, and keeps
# the pass from running again (_satellite_rebuild_record).
_SAT_REBUILT="rebuilt-by-root.info"
_SAT_REBUILD_LEFT="rebuilt-by-root.left"
# fremovexattr's system call number, read once per walk from perl's own
# syscall.ph (every Debian and Devuan perl carries it) and handed to
# _SAT_ROOT_NO_ACL_PL, so the perl find starts in each directory does not
# load it again; nothing when it cannot be read.
_satellite_xattr_nr() {
  perl -e 'my $n = eval { require "syscall.ph"; &SYS_fremovexattr }; print $n if defined $n && $n =~ /^[0-9]+$/' 2> /dev/null
}

#
# Every directory and single-link regular file in the current (pinned)
# store, '.' included, handed to root:root with its POSIX ACLs removed
# through its own handle (_SAT_ROOT_NO_ACL_PL), never through a link: the
# store's one-time pass. The daily sweep run right after it puts back the
# owners and modes the store keeps (_satellite_shared_fix_here).
_satellite_store_no_acl_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  local _x
  _x="$(_satellite_xattr_nr)"
  perl -e "${_SAT_ROOT_NO_ACL_PL}" -- "${_x}" .
  find . -mindepth 1 \( -type d -o -type f \) \
    -execdir perl -e "${_SAT_ROOT_NO_ACL_PL}" -- "${_x}" {} +
)
# The current (pinned) directory and everything below it handed back to
# root:root as chown -R root:root handed it (_satellite_reown_here), the
# walk calling perl only where a name is not root's already.
_satellite_root_back_here() {
  _satellite_reown_here root:root \! \( -uid 0 -gid 0 \)
}
# The daily sweep of the current (pinned) shared store, as the path globs it
# replaces set it: the store handed to root, 000/ 0755 directories and 0644
# files, */*/profiles 0755, the sites/all/{modules,libraries,themes} of
# */* and 000/core/* 02775, then every */*/sites and
# */*/{web,docroot,html}/sites tree handed to root:users, and the day's
# stamp put. find never follows a link, each name is changed from the
# directory find walked, through a handle, and dot names at the first two
# levels are left out as the globs left them.
_satellite_shared_fix_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  local _users
  _satellite_root_back_here
  _acct_in_real_dir ./000 _satellite_modes_walk_here 0755 0644
  find . -mindepth 3 -maxdepth 3 -regextype posix-extended \
    -regex '\./[^/.][^/]*/[^/.][^/]*/profiles' \( -type d -o -type f \) \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" d 755 {} + \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" f 755 {} +
  find . -mindepth 5 -maxdepth 5 -regextype posix-extended \
    -regex '\./[^/.][^/]*/[^/.][^/]*/sites/all/(modules|libraries|themes)' \
    \( -type d -o -type f \) \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" d 02775 {} + \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" f 02775 {} +
  find . -mindepth 6 -maxdepth 6 -regextype posix-extended \
    -regex '\./000/core/[^/.][^/]*/sites/all/(modules|libraries|themes)' \
    \( -type d -o -type f \) \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" d 02775 {} + \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" f 02775 {} +
  _users=$(getent group users 2> /dev/null | cut -d: -f3)
  if [[ "${_users}" =~ ^[0-9]+$ ]]; then
    find . -mindepth 1 -regextype posix-extended \
      \( -regex '\./[^/]+(/[^/]+)?' \) \
      -o \( -regex '\./[^/.][^/]*/[^/.][^/]*/sites(/.*)?' \( -type d -o -type f \) \
        -execdir perl -e "${_ACCT_REOWN_PL}" -- 0 "${_users}" {} + \) \
      -o -prune
    find . -mindepth 1 -regextype posix-extended \
      \( -regex '\./[^/]+(/[^/]+)?' \
        -o -regex '\./[^/.][^/]*/[^/.][^/]*/(web|docroot|html)' \) \
      -o \( -regex '\./[^/.][^/]*/[^/.][^/]*/(web|docroot|html)/sites(/.*)?' \
        \( -type d -o -type f \) \
        -execdir perl -e "${_ACCT_REOWN_PL}" -- 0 "${_users}" {} + \) \
      -o -prune
  fi
  _acct_put_here "permissions-fix-${_xSrl}-${_X_VERSION}-${_TODAY}.info" fixed
)
#
# The store's one-time pass, closed: $1 the shared phase's signal prefix
# (its -DONE and -MISSED lists), $2 YES when the ACLs are to be removed in
# this pass, $3 the trees and cores this pass was asked to build again (a
# LEFT pass), $4 what was left that is no longer there to do. A tree asked
# for that the shared phase neither built again nor missed is not one it
# makes any more (another catalogue, or gone): dropped with an alert, as an
# older serial's trees are left. What is still left (the trees and cores
# missed, the bundles not fetched again, the ACLs when neither perl's
# syscall.ph nor setfacl is there) is named in 000 for the next pass, and
# the record is written only when nothing is; the last line says which.
_satellite_rebuild_record() {
  local _st="${1}" _acl="${2}" _asked="${3}" _gone="${4}" _p _done _missed
  local _left="" _what _nt=0 _nb=0
  _done="$(cat -- "${_st}-DONE" 2> /dev/null)"
  _missed="$(cat -- "${_st}-MISSED" 2> /dev/null)"
  for _p in ${_asked}; do
    printf '%s\n%s\n' "${_done}" "${_missed}" | grep -qxF -- "${_p}" \
      || _gone="${_gone} ${_p}"
  done
  [ -n "${_done}" ] && _nt="$(printf '%s\n' "${_done}" | grep -c .)"
  for _p in ${_SAT_REDO_DONE}; do
    _nb=$((_nb + 1))
  done
  while IFS= read -r _p; do
    [ -n "${_p}" ] && _left="${_left}tree ${_p}"$'\n'
  done <<< "${_missed}"
  for _p in ${_SAT_REDO_LEFT}; do
    _left="${_left}bundle ${_p}"$'\n'
  done
  _what="${_nb} bundle(s) fetched again, ${_nt} shared core(s) and tree(s) built again"
  if [ "${_acl}" = "YES" ]; then
    # ACLs go only through perl's syscall.ph or setfacl (_SAT_ROOT_NO_ACL_PL)
    if [ -z "$(_satellite_xattr_nr)" ] && [ ! -x /usr/bin/setfacl ] \
      && [ ! -x /bin/setfacl ]; then
      _msg "${_STATUS} A: ALRT POSIX ACLs cannot be removed here (no syscall.ph for perl, no setfacl): the store keeps any it has"
      _left="${_left}acl"$'\n'
    else
      _acct_in_real_dir "${_D_REAL:-${_D}}" _satellite_store_no_acl_here &> /dev/null
      _acct_in_real_dir "${_D_REAL:-${_D}}" _satellite_shared_fix_here &> /dev/null
      _what="${_what}, ACLs removed"
    fi
  fi
  if [ -n "${_gone// /}" ]; then
    _msg "${_STATUS} A: ALRT left out of the shared store's one-time pass, no longer built here:${_gone}"
  fi
  if [ -z "${_left}" ]; then
    _acct_in_real_dir "${_D_REAL:-${_D}}" _acct_in_real_dir ./000 \
      _acct_put_here "${_SAT_REBUILT}" "${_xSrl}-${_X_VERSION} $(date +%F)"
    _acct_in_real_dir "${_D_REAL:-${_D}}" _acct_in_real_dir ./000 \
      rm -f -- "./${_SAT_REBUILD_LEFT}"
    _msg "${_STATUS} A: Shared store rebuilt by root once: ${_what}"
  else
    _acct_in_real_dir "${_D_REAL:-${_D}}" _acct_in_real_dir ./000 \
      _acct_put_here "${_SAT_REBUILD_LEFT}" "${_left%$'\n'}"
    _msg "${_STATUS} A: ALRT shared store's one-time pass not complete (${_what}), left for the next pass: $(printf '%s' "${_left}" | tr '\n' ';' | sed 's/;$//; s/;/; /g')"
  fi
}
# $1, a download function, run in the current directory: status 0 only when
# every fetch it made succeeded (_GET_FAILS, counted by _get_dev_contrib and
# by the Backdrop webform fetch).
_satellite_all_fetched_here() {
  _GET_FAILS=0
  "${1}"
  [ "${_GET_FAILS}" -eq 0 ]
}
#
# The bundle ./$1 in the current (pinned) serial directory fetched again by
# $2 (a download function that fills the directory it runs in, the bundle's
# links into ${_D}/000/modules included): $2 fills a fresh stage beside the
# bundle (stages a stopped pass left are removed first), and the stage,
# once every fetch $2 made succeeded
# (_satellite_all_fetched_here) and it holds a module (a directory, or a link
# to one: Drupal 12's shelf holds only its link into the store), is swapped
# in for the bundle in one rename (_SAT_SWAP_PL), so a site loading the bundle never
# finds it emptied or part-fetched while it is fetched; where one rename
# cannot do it, the bundle is moved aside first and the stage moved in. The
# old bundle is removed with the stage. A stage a fetch failed for is
# dropped and the bundle kept whole (status 1). Archives unpack owned by
# root, whatever owner they recorded.
_satellite_bundle_redo_in() {
  local _s="./.${1}.redo.$$"
  find . -mindepth 1 -maxdepth 1 -name ".${1}.redo.*" \
    -exec rm -rf -- {} + &> /dev/null
  mkdir -m 0755 -- "${_s}" || return 1
  if ! TAR_OPTIONS="--no-same-owner" \
    _acct_in_real_dir "${_s}" _satellite_all_fetched_here "${2}" \
    || [ -z "$(find "${_s}" -mindepth 1 -maxdepth 1 -xtype d -print -quit)" ]; then
    _msg "${_STATUS} A: ALRT ${PWD}/${1} not fetched again (a fetch failed), kept as it was"
    rm -rf -- "${_s}"
    return 1
  fi
  if ! perl -e "${_SAT_SWAP_PL}" -- "${_s}" "./${1}" 2> /dev/null; then
    mv -T -- "./${1}" "${_s}.old" || { rm -rf -- "${_s}"; return 1; }
    if ! mv -T -- "${_s}" "./${1}"; then
      mv -T -- "${_s}.old" "./${1}"
      rm -rf -- "${_s}"
      return 1
    fi
  fi
  rm -rf -- "${_s}" "${_s}.old"
}
#
# The bundle $2 of the serial directory $1 fetched again on the forced path
# by its own download function (_satellite_bundle_redo_in), the outcome kept
# for the store's one-time pass (_satellite_rebuild_record): _SAT_REDO_DONE,
# or _SAT_REDO_LEFT when it was not fetched again.
_satellite_bundle_redo_at() {
  local _fn="_satellite_download_${2}"
  [ "${2}" = "o_contrib" ] && _fn=_satellite_download_o_contrib_six
  if _acct_in_real_dir "${1}" _satellite_bundle_redo_in "${2}" "${_fn}"; then
    _SAT_REDO_DONE="${_SAT_REDO_DONE} ${1}/${2}"
    return 0
  fi
  _SAT_REDO_LEFT="${_SAT_REDO_LEFT} ${1}/${2}"
  return 1
}

#
# The bundle a current shared core links from a serial other than ${_CORE}
# fetched again on the forced path (_satellite_bundle_redo_at), on the
# store's first one-time pass: a core built under an earlier serial keeps
# linking that serial's bundle when it is built again (_shared_core in
# AegirSetupC), and copies files from it, and its sites load it.
_satellite_core_bundles_redo() {
  local _c _b _l
  for _c in "${_DRUPAL6}:o_contrib" "${_DRUPAL7}:o_contrib_seven"; do
    _b="${_c#*:}"
    _l="$(readlink "${_D}/000/core/${_c%%:*}/modules/${_b}" 2> /dev/null)"
    [[ "${_l}" =~ ^/data/all/[0-9]+/${_b}$ ]] || continue
    [ "${_l%/*}" != "${_CORE}" ] && [ -d "${_l}" ] && [ ! -L "${_l%/*}" ] \
      || continue
    [[ " ${_SAT_REDO_DONE} ${_SAT_REDO_LEFT} " == *" ${_l} "* ]] && continue
    _msg "${_STATUS} A: Running ${_l} forced upgrade..."
    _satellite_bundle_redo_at "${_l%/*}" "${_b}"
  done
}
# A link at a current shared core's name in the current (pinned) 000/core
# (an earlier release lent 000/core to the account) is removed, never taken
# for the core, so root's build makes that core again.
_satellite_core_links_here() {
  local _c
  for _c in "$@"; do
    if [ -L "./${_c}" ]; then
      _msg "${_STATUS} A: ALRT ${PWD}/${_c} was $(_satellite_what_is "./${_c}"): removed, the build makes this core again"
      rm -f -- "./${_c}"
    fi
  done
  return 0
}

#
# '.' of the current (pinned) directory handed back to root:root and
# cleared of POSIX ACLs (_SAT_ROOT_NO_ACL_PL), then given the mode $1 (five
# digits, so set-ID bits the account set go too). An ACL the account set
# while it owned the directory outlasts the new owner and mode: a named
# entry keeps its grant, and a default ACL is copied onto every entry made
# in it later, root's too.
_satellite_dot_back_here() {
  chown -h root:root . || return 1
  perl -e "${_SAT_ROOT_NO_ACL_PL}" -- "$(_satellite_xattr_nr)" .
  chmod "${1}" .
}
#
# ./$1 in the current (pinned) directory of the store used only as a real
# directory of root's. A link, or anything but a directory, at the name:
# not root's, it is removed with an alert, never followed (return 2);
# root's, it is left as it is and reported with why and how to repair it
# (return 3: the caller stops the pass). The directory is then made when
# missing and handed back to root on
# '.' from inside it, as a take-back closes a lent one
# (_satellite_dot_back_here: owner, no ACLs, 00755), since the account an
# earlier release handed it to could have widened its mode or set an ACL.
_satellite_store_sub_here() {
  local _rc=0
  if [ -L "./${1}" ] || { [ -e "./${1}" ] && [ ! -d "./${1}" ]; }; then
    if [ "$(stat -c %u -- "./${1}" 2> /dev/null)" = "0" ]; then
      _msg "${_STATUS} A: FATAL ERROR: ${PWD}/${1} is $(_satellite_what_is "./${1}"), not a directory this store uses: left in place"
      _msg "${_STATUS} A: FATAL ERROR: $(_satellite_store_name_why)"
      return 3
    fi
    _msg "${_STATUS} A: ALRT ${PWD}/${1} was $(_satellite_what_is "./${1}"), not root's: removed"
    rm -f -- "./${1}"
    _rc=2
  fi
  [ -d "./${1}" ] || mkdir -m 0755 -- "./${1}" &> /dev/null
  _acct_in_real_dir "./${1}" _satellite_dot_back_here 00755 &> /dev/null
  return "${_rc}"
}
#
# The missing bundle $1 made in ${_CORE} as a fresh directory (never through a
# link put at the name) and filled by $2 from inside it, only when this mkdir
# made it: a name that is taken by then is not root's to fill. Archives
# unpack owned by root, whatever owner they recorded.
_satellite_bundle_new() {
  if ! _acct_in_real_dir "${_CORE}" mkdir -m 0755 -- "./${1}" &> /dev/null; then
    _msg "${_STATUS} A: ALRT ${_CORE}/${1} not made (the name is taken), not fetched"
    return 1
  fi
  TAR_OPTIONS="--no-same-owner" _acct_in_real_dir "${_CORE}/${1}" "${2}"
}

# The top of the current (pinned) shared store at the end of the run: each
# name directly in it 0711 (a directory keeping its set-ID bits), the
# cpuinfo file 0644, the store and its 000/ 0755, as chmod set them by path,
# never through a link. A cpuinfo that is not a single-link regular file,
# empty or not (a link or a hard link an account put there under an earlier
# release), is removed, so the next writer puts a fresh one instead of
# writing through it; one a writer holds truncated for a moment is kept.
_satellite_shared_top_here() {
  if [ -L ./cpuinfo ]; then
    rm -f -- ./cpuinfo
  elif [ -e ./cpuinfo ]; then
    case "$(stat -c '%F:%h' -- ./cpuinfo 2> /dev/null)" in
      "regular file:1"|"regular empty file:1") ;;
      *) rm -f -- ./cpuinfo ;;
    esac
  fi
  _satellite_chmod_nofollow d 0711 ./*
  _satellite_chmod_nofollow f 0711 ./*
  _satellite_chmod_nofollow f 644 ./cpuinfo
  chmod 0755 .
  _acct_in_real_dir ./000 chmod 0755 .
}
# /data/disk/all where the link of root's at the store leads (_D_REAL,
# _SAT_STORE_TARGET_PL; every link and directory above it checked)
# handed back to root when it is not root's alone, from inside it as a
# real store is (_satellite_dot_back_here: owner, ACLs, 0755), with an
# alert naming the owner and mode it had; one still not root's 0755 after
# that stops the pass, which then names what can refuse the take-back,
# since the link already leads where it should.
_satellite_store_link_back() {
  local _was _u _m
  _was="$(stat -c '%u %a' -- "${_D_REAL}" 2> /dev/null)"
  _u="${_was%% *}"
  _m="${_was##* }"
  if [ "${_u}" = "0" ] && [[ "${_m}" =~ ^[0-7]+$ ]] \
    && [ "$(( 8#${_m} & 8#022 ))" = "0" ]; then
    return 0
  fi
  _acct_in_real_dir "${_D_REAL}" _satellite_dot_back_here 00755 &> /dev/null
  if [ "$(stat -c '%u %a' -- "${_D_REAL}" 2> /dev/null)" != "0 755" ]; then
    _satellite_store_link_stop "it leads to ${_D_REAL}, uid ${_u} mode ${_m}, which could not be taken back" \
      "the link leads where it should, to ${_D_REAL}, but that directory could not be handed back to root 0755 (an immutable attribute, or a read-only or root-squashed mount, refuses it). To repair, fix that (lsattr -d ${_D_REAL}, the mount's options) and run the upgrade again; the link and the store's content stay as they are"
  fi
  _msg "${_STATUS} A: ALRT ${_D_REAL}, where the link of root's at ${_D} leads, was uid ${_u} mode ${_m} (an earlier release's chown or chmod of the store through the link): taken back, root's 0755"
}
# $1 as the directory root works in: itself when it is a real directory;
# when it is a link, the real directory it leads to, only when every link
# on the way is root's and every directory on the way, the last one
# included, is root's and writable by no one else, so no one but root can
# change where it leads or what is in it; nothing otherwise (exit 1). With
# a second argument "last", the last directory may be anyone's and open to
# others; every link and every directory above it is checked as before
# (the store check uses no other directory than /data/disk/all, which it
# takes back). One text wherever it is defined.
_ROOT_REAL_PATH_PL='my ($p, $k) = @ARGV; if (!-l $p) { print $p if -d _; exit(-d _ ? 0 : 1); } my ($c, $n, @s) = ("", 0, stat("/")); exit 1 unless $p =~ m{^/} && @s && $s[4] == 0 && !($s[2] & 022); my @w = grep { length && $_ ne "." } split(m{/}, $p); while (@w) { my $e = shift(@w); if ($e eq "..") { $c =~ s{/[^/]*$}{}; next; } my @l = lstat("$c/$e") or exit 1; if (-l _) { exit 1 if $l[4] != 0 || ++$n > 40; my $t = readlink("$c/$e"); exit 1 unless defined $t; $c = "" if $t =~ m{^/}; unshift(@w, grep { length && $_ ne "." } split(m{/}, $t)); next; } exit 1 unless -d _ && (($l[4] == 0 && !($l[2] & 022)) || (defined $k && $k eq "last" && !@w)); $c .= "/$e"; } print($c eq "" ? "/" : $c); exit 0'
# $1, the real directory a link of root's at /data/all leads to
# (_ROOT_REAL_PATH_PL's answer), is the one the store may be kept in
# behind that link (exit 0) only when it is /data/disk/all, the directory
# named all directly in the real /data/disk, compared by device and inode
# with that name not followed, so a link put at it does not count; any
# other directory, or none, exit 1. Besides a real /data/all it is the
# one layout of the store BOA knows, and the one other store directory
# every PHP-FPM pool's open_basedir names. One text wherever it is defined
# (satellite.sh.inc, BOA.sh.txt, xoct, xcopy, xmass, manage_solr_config.sh,
# night.inc.sh, codebasecheck).
_SAT_STORE_TARGET_PL='my @t = lstat(defined $ARGV[0] ? $ARGV[0] : ""); my @a = lstat("/data/disk/all"); exit((@t && @a && -d _ && $t[0] == $a[0] && $t[1] == $a[1]) ? 0 : 1)'
# After a store, 000 or 000/core that was not root's was replaced by an
# empty one: the shared cores the account platforms link to (each
# platform's index.php link, read by find without following it) that
# 000/core no longer holds are named, since their sites stay down until
# they are back; a pass that builds platforms makes only ${_DRUPAL6} and
# ${_DRUPAL7} again.
_satellite_cores_gone_alert() {
  local _c _gone=""
  for _c in $(env PATH=/usr/local/bin:/usr/bin:/bin find /data/disk/*/distro \
    -mindepth 3 -maxdepth 3 -name index.php -type l \
    -lname "${_D}/000/core/*/index.php" -printf '%l\n' 2> /dev/null \
    | sed -n "s|^${_D}/000/core/\([A-Za-z0-9._-]*\)/index.php$|\1|p" \
    | sort -u); do
    [ -d "${_D_REAL}/000/core/${_c}" ] || _gone="${_gone:+${_gone} }${_c}"
  done
  if [ -n "${_gone}" ]; then
    _msg "${_STATUS} A: ALRT shared cores the platforms link to are gone from ${_D}/000/core: ${_gone}; sites on them stay down until the admin puts them back (a pass that builds platforms makes ${_DRUPAL6} and ${_DRUPAL7} again, not older ones)"
  fi
}

#
# The store, 000/, 000/core and 000/modules made root's real directories.
# An earlier release handed the store, 000/, 000/core and ${_CORE} to the
# account until its cleanup, for good when the pass stopped before it, so a
# link or anything but a directory can sit at any of these names. Each is
# checked from inside its real parent, top down, the store itself first
# (_satellite_store_sub_here): one that is not root's is removed with an
# alert, never followed (no account can make a name root owns); one that is
# missing is made; '.' of each is taken back from inside it (owner, ACLs,
# mode: _satellite_dot_back_here) before the one below it is looked at.
# What root owns there is never removed. A name of root's there is not
# always root's work: an earlier release's recursive chown to root also
# re-owned a link an account had left in the store, which is why a link of
# root's at 000, 000/core, 000/modules or ${_CORE} stops the pass instead of
# being used. A link of root's at the store is used only when it leads to
# /data/disk/all, the directory named all directly in the real /data/disk
# (_SAT_STORE_TARGET_PL), and every link on the way and every directory
# above it is root's and writable by no one else (_ROOT_REAL_PATH_PL with
# "last"): an earlier release's chown and chmod of the store by path went
# through that link, so /data/disk/all is taken back when it is not root's
# alone (_satellite_store_link_back), and every pin on the store then
# enters it (_D_REAL). A link of root's that leads anywhere else can be
# what an earlier release's recursive chown to root made of a link an
# account had left at the store: the pass stops, says why and how to
# repair it, and leaves the link and where it leads as they are, as it does
# for anything else of root's that is not a directory at these names.
# /data, and /data/disk when it is root's real directory, are closed to
# others first (0711), as the end of a pass leaves them. Run on every pass
# (_satellite_add_user_dirs), not only when platforms are built: an 'aegir'
# mode pass (_HM_ONLY=YES) never reaches _satellite_create_shared_dirs, and
# the parent then stages the D6->D7 kit and the version stamps in 000 by
# path.
_satellite_store_dirs_back() {
  local _n _rc _gone=NO
  chmod 0711 /data &> /dev/null
  if [ -d /data/disk ] && [ ! -L /data/disk ] \
    && [ "$(stat -c %u -- /data/disk 2> /dev/null)" = "0" ]; then
    chmod 0711 /data/disk &> /dev/null
  fi
  _D_REAL=""
  if [ -L "${_D}" ] || { [ -e "${_D}" ] && [ ! -d "${_D}" ]; }; then
    if [ "$(stat -c %u -- "${_D}" 2> /dev/null)" != "0" ]; then
      _msg "${_STATUS} A: ALRT ${_D} was $(_satellite_what_is "${_D}"), not root's: removed"
      rm -f -- "${_D}"
      _gone=YES
    elif [ -L "${_D}" ]; then
      _D_REAL="$(perl -e "${_ROOT_REAL_PATH_PL}" -- "${_D}" last 2> /dev/null)"
      if [ -z "${_D_REAL}" ]; then
        _satellite_store_link_stop "a link on the way to where it leads, or a directory above that, is not there, not root's or open to others, or it leads to no directory"
      fi
      if ! perl -e "${_SAT_STORE_TARGET_PL}" -- "${_D_REAL}" &> /dev/null; then
        _satellite_store_link_stop "it leads to ${_D_REAL}, $(stat -c 'uid %u mode %a' -- "${_D_REAL}" 2> /dev/null), which is not /data/disk/all"
      fi
      _satellite_store_link_back
    else
      _satellite_store_stop "${_D} is $(_satellite_what_is "${_D}"), not a directory: left in place" \
        "$(_satellite_store_name_why)"
    fi
  fi
  if [ -z "${_D_REAL}" ]; then
    mkdir -p "${_D}"
    _D_REAL="${_D}"
  fi
  _acct_in_real_dir "${_D_REAL}" _satellite_dot_back_here 00755 &> /dev/null
  for _n in 000 core modules; do
    if [ "${_n}" = "000" ]; then
      _acct_in_real_dir "${_D_REAL}" _satellite_store_sub_here 000
    else
      _acct_in_real_dir "${_D_REAL}" _acct_in_real_dir ./000 \
        _satellite_store_sub_here "${_n}"
    fi
    _rc=$?
    if [ "${_rc}" -eq 3 ]; then
      _satellite_store_stop
    elif [ "${_rc}" -eq 2 ] && [ "${_n}" != "modules" ]; then
      _gone=YES
    fi
  done
  if [ "${_gone}" = "YES" ]; then
    _satellite_cores_gone_alert
  fi
}

#
# Create shared dirs.
_satellite_create_shared_dirs() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_create_shared_dirs"
    _debug_proc
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Creating shared directories..."
  fi
  rm -rf /data/src
  ### The store, 000/, 000/core, 000/modules and ${_CORE} stay root's for
  ### the whole run and nothing in them is handed over: root builds the
  ### shared trees (_satellite_build_shared). The first four were checked
  ### at the start of this pass (_satellite_store_dirs_back) and are checked
  ### again here, then ${_CORE} the same way. /data/conf is never handed
  ### over: it stays root's for the whole run (_satellite_add_user_dirs).
  _satellite_store_dirs_back
  _acct_in_real_dir "${_D_REAL}" _satellite_store_sub_here "${_CORE##*/}"
  if [ "$?" -eq 3 ]; then
    _satellite_store_stop
  fi
  ### 777 here made /data, /data/disk, /data/conf and the shared /data/all
  ### store writable by every local user for the whole platform build below
  ### (reverted only in _satellite_batch_cleanup) -- long enough to drop code
  ### into a codebase every legacy site loads, or into the global config tree.
  ### Root builds the shared trees and the account's build only reads them;
  ### nothing writes in /data/conf, which stays root's. These are the same
  ### modes _satellite_batch_cleanup asserts at the end of the run.
  chmod 0755 ${_D} &> /dev/null
  chmod 0711 /data /data/disk /data/conf &> /dev/null
  _acct_in_real_dir "${_CORE}" chmod 0711 . &> /dev/null
  ### The store's one-time pass (_satellite_build_shared) is due while 000
  ### holds no record of it. The first such pass does all of it: the
  ### bundles already in ${_CORE} are then fetched again on the forced
  ### check_fix path. A pass that could not do all of it named what is
  ### left in 000 (${_SAT_REBUILD_LEFT}), and the next pass does only that.
  _SAT_REBUILD=NO
  _SAT_LEFT_ITEMS=""
  _SAT_REDO_DONE=""
  _SAT_REDO_LEFT=""
  if [ ! -e "${_D_REAL}/000/${_SAT_REBUILT}" ]; then
    _SAT_LEFT_ITEMS="$(_acct_read_in "${_D_REAL}/000" "${_SAT_REBUILD_LEFT}")"
    if [ -n "${_SAT_LEFT_ITEMS}" ]; then
      _SAT_REBUILD=LEFT
    else
      _SAT_REBUILD=YES
      if [ -e "${_CORE}/o_contrib_seven" ] || [ -e "${_CORE}/o_contrib" ]; then
        _O_CONTRIB_FORCED_UP=YES
      fi
    fi
  fi
}

#
# "$@" run inside the real ${_D}/000/modules (_satellite_in_modules) or
# ${_D}/000/core (_satellite_in_dcore), the store as this pass checked it
# (_D_REAL) and every directory below it entered as the real one: outside
# /home and /data/disk _acct_in_real_dir checks only the last name, so a
# link an earlier release let an account leave at 000 would be followed by
# a pin on the whole path.
_satellite_in_modules() {
  _acct_in_real_dir "${_D_REAL:-${_D}}" _acct_in_real_dir ./000 \
    _acct_in_real_dir ./modules "$@"
}
_satellite_in_dcore() {
  _acct_in_real_dir "${_D_REAL:-${_D}}" _acct_in_real_dir ./000 \
    _acct_in_real_dir ./core "$@"
}
# ${_D}/000/modules made where missing, each name from inside its real
# parent (the store as this pass checked it), so a link at 000 or modules
# is never followed to make a directory where it points;
# _satellite_in_modules then refuses the link.
_satellite_mk_modules() {
  mkdir -p "${_D}" &> /dev/null
  _acct_in_real_dir "${_D_REAL:-${_D}}" mkdir -p -m 0755 -- ./000 &> /dev/null
  _acct_in_real_dir "${_D_REAL:-${_D}}" _acct_in_real_dir ./000 \
    mkdir -p -m 0755 -- ./modules &> /dev/null
}
# cache_backport, Drupal 6's cache layer that every D6 bundle links to in
# 000/modules, fetched and swapped in the same way as the redis modules.
_CACHE_BACKPORT_VERSION="6.x-1.0-rc4"
# A fetch of the shared module ${_D}/000/modules/$1 is due: its stamp $2 is
# not there, or an entry of the module, the name itself included, is a
# link, is not root's or is writable by others (_satellite_not_root_alone:
# an earlier release let an account own 000/modules, and its recursive
# chown made what the account left there root's). Nothing is trusted
# through a link. The fetch swaps the module out without following a link;
# when the fetch fails, a module flagged so is replaced by an empty
# directory (_satellite_module_seal_here), and one that is root's alone
# stays until a fetch succeeds.
_satellite_module_stale() {
  [ -n "$(_satellite_not_root_alone "${_D}/000/modules/${1}")" ] \
    || [ ! -e "${_D}/000/modules/${1}/${2}" ]
}
#
# The top of the current (pinned) directory put back as root had it: each
# o_contrib* bundle name (root makes every bundle before the build) that is
# not a real directory of root's is renamed aside and removed, or removed
# where it is when it cannot be renamed, and printed to be fetched again.
# Last, any other name that is neither a directory nor a regular file and is
# not root's (a link, a FIFO) is removed, never followed. Output:
# "A <alert>" and "B <bundle>" lines.
_satellite_lent_top_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  local _b _t
  for _b in o_contrib o_contrib_seven o_contrib_eight o_contrib_nine \
    o_contrib_ten o_contrib_eleven o_contrib_twelve o_contrib_backdrop; do
    if [ ! -e "./${_b}" ] && [ ! -L "./${_b}" ]; then
      continue
    fi
    if [ -d "./${_b}" ] && [ ! -L "./${_b}" ] \
      && [ "$(stat -c %u -- "./${_b}" 2> /dev/null)" = "0" ]; then
      continue
    fi
    _t="./.${_b}.gone.$$.${RANDOM}"
    mv -f -T -- "./${_b}" "${_t}" 2> /dev/null || _t="./${_b}"
    rm -rf -- "${_t}"
    if [ -e "./${_b}" ] || [ -L "./${_b}" ]; then
      echo "A ${PWD}/${_b} is not the bundle root had there and could not be removed"
    fi
    echo "B ${_b}"
  done
  find . -mindepth 1 -maxdepth 1 \
    \! -type d \! -type f \! -uid 0 -exec rm -f -- {} +
)

#
# Everything below the current (pinned) directory the account left there
# handed to root:root and cleared of POSIX ACLs (directories and
# single-link regular files, through their handles: _SAT_ROOT_NO_ACL_PL;
# only an entry's owner can set its ACLs, so every ACL the account set is
# on an entry it still owns here); then no directory or single-link
# regular file below it is left writable by others
# (_SAT_NO_OTHER_WRITE_PL: a re-owned entry keeps the mode it had, and a
# build that left one 0777 would have left the shared code writable by
# every local user), and what was made in such a directory while the
# walks ran is handed over and cleared too; then what could still reach
# outside the tree is removed from the directory find walked: a regular
# file with more than one link (no build makes one: the account linked in a
# file it can write), a FIFO or a socket, when not root's, and a name that
# removal left with one link is handed over and closed too. Links stay (the
# build makes them and root's walks never follow one) and are handed to
# root last, without being followed (chown -h), once only root can rename a
# name in the directory that holds them: a directory another group may
# write (the shared sites/all trees are root:users) is left out, as the
# account could swap a name there between the walk and the chown.
_satellite_lent_back_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  local _x
  _x="$(_satellite_xattr_nr)"
  find . -mindepth 1 \! -uid 0 \
    -execdir perl -e "${_SAT_ROOT_NO_ACL_PL}" -- "${_x}" {} +
  find . -mindepth 1 \( -type d -o -type f \) -perm -0002 \
    -execdir perl -e "${_SAT_NO_OTHER_WRITE_PL}" {} +
  # what was made in a directory still open to it while the walks ran
  find . -mindepth 1 \! -uid 0 \
    -execdir perl -e "${_SAT_ROOT_NO_ACL_PL}" -- "${_x}" {} +
  find . -mindepth 1 \! -uid 0 \
    \( -type p -o -type s -o \( -type f -links +1 \) \) \
    -execdir rm -f -- {} +
  # the last name of a file linked into two directories has one link once
  # the others went (find runs each directory's batch as it leaves it), so
  # the owner and mode walks above skipped it: handed over and closed now,
  # the owner first, when no directory below is the account's any more
  find . -mindepth 1 \! -uid 0 -type f \
    -execdir perl -e "${_SAT_ROOT_NO_ACL_PL}" -- "${_x}" {} +
  find . -mindepth 1 -type f -perm -0002 \
    -execdir perl -e "${_SAT_NO_OTHER_WRITE_PL}" {} +
  find . -mindepth 1 -type d -perm -g+w \! -gid 0 -prune \
    -o -type l \! -uid 0 -execdir chown -h root:root -- {} +
)
# Each directory, or regular file with a single link, named (find -execdir)
# made not writable by others through a handle opened without following a
# link or blocking on a FIFO; every other mode bit kept.
_SAT_NO_OTHER_WRITE_PL='use Fcntl; for my $f (@ARGV) { sysopen(my $h, $f, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or next; my @s = stat($h); chmod($s[2] & 07775, $h) if @s && (-d _ || (-f _ && $s[3] == 1)); close($h); } exit 0'
# Each directory, or regular file with a single link, named after the first
# argument (find -execdir, or '.') handed to root:root and its POSIX ACLs
# removed (the access one, and the default one of a directory), all through
# a handle opened without following a link or blocking on a FIFO; the mode
# is left as it is. The first argument is fremovexattr's system call number
# (_satellite_xattr_nr): the ACLs go with that call on the handle (the
# attribute names held in variables: perl's syscall refuses a string
# literal), or, when it is empty, with setfacl on the handle's
# /proc/self/fd name, never by path, and the mode read after the chown put
# back (setfacl -b sets the group bits from the ACL's group entry, where
# the call leaves the mode as it was).
_SAT_ROOT_NO_ACL_PL='use Fcntl; my $x = shift(@ARGV); my ($c) = grep { -x } "/usr/bin/setfacl", "/bin/setfacl"; my ($pa, $pd) = ("system.posix_acl_access", "system.posix_acl_default"); for my $f (@ARGV) { sysopen(my $h, $f, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or next; my @s = stat($h); my $d = -d _; if (@s && ($d || (-f _ && $s[3] == 1)) && chown(0, 0, $h)) { my @t = stat($h); if ($x =~ /^[0-9]+$/) { syscall($x + 0, fileno($h), $pa); syscall($x + 0, fileno($h), $pd) if $d; } elsif (@t && $c && fcntl($h, F_SETFD, 0)) { system($c, "-b", ($d ? "-k" : ()), "/proc/self/fd/" . fileno($h)); chmod($t[2] & 07777, $h); } } close($h); } exit 0'

#
# $2 (a bundle in the store directory $1) is a real directory of root's and
# so are $1 and the store above it: the update passes below act on names in
# a bundle by path, so they go on only while no directory on the way can be
# an account's or a link. A bundle name that is there but is not, or sits
# in such a directory, is reported and left alone; $1 that is not a
# numbered serial directory (the only place root puts bundles) or a missing
# bundle is skipped quietly.
_satellite_store_dir_ok() {
  local _d
  [[ "${1##*/}" =~ ^[0-9]+$ ]] && [ -d "${1}" ] || return 1
  [ -e "${2}" ] || [ -L "${2}" ] || return 1
  for _d in "${1%/*}" "${1}" "${2}"; do
    # the store as this pass checked it: a link of root's there stands for
    # the real directory it leads to (_satellite_store_dirs_back)
    if [ "${_d}" = "${_D}" ]; then
      _d="${_D_REAL:-${_D}}"
    fi
    if [ ! -d "${_d}" ] || [ -L "${_d}" ] \
      || [ "$(stat -c %u -- "${_d}" 2> /dev/null)" != "0" ]; then
      _msg "${_STATUS} A: ALRT ${2} left alone: ${_d} is not a real directory of root's"
      return 1
    fi
  done
  return 0
}

#
# Update o_contrib.
_satellite_o_contrib_update_global() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_o_contrib_update_global"
    _debug_proc
  fi

  _RMMODULES="drupal-nginx-fast-x-accel-redirect varnish bakery session443 \
    cookie_cache_bypass_adv module_supports imageinfo_cache redis"

  for i in "${_D}"/*; do
    _satellite_store_dir_ok "${i}" "${i}/o_contrib" || continue
    if [ -e "${i}/o_contrib" ] \
      && [ ! -e "${i}/o_contrib/update-${_xSrl}-${_X_VERSION}.info" ]; then
      _FORCE_UP_SIX=YES
    elif [ -e "${i}/o_contrib" ] \
      && [ ! -e "${_D}/000/modules/redis_edge" ]; then
      _FORCE_UP_SIX=YES
    elif [ -e "${i}/o_contrib" ] \
      && [ ! -L "${i}/o_contrib/redis_edge" ]; then
      _FORCE_UP_SIX=YES
    else
      _FORCE_UP_SIX=NO
    fi
    if [ "${_FORCE_UP_SIX}" = "YES" ] && [ -e "${i}/o_contrib" ]; then
      for m in ${_RMMODULES}; do
        if [ -d "${i}/o_contrib/$m" ]; then
          rm -rf ${i}/o_contrib/$m
        fi
      done
      cd ${i}/o_contrib
      if [ ! -d "${i}/o_contrib/advagg" ]; then
        _get_dev_contrib "advagg-6.x-1.11.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib/boost" ]; then
        _get_dev_contrib "boost-6.x-1.22.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib/cdn" ]; then
        _get_dev_contrib "cdn-6.x-2.7.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib/force_password_change" ]; then
        _get_dev_contrib "force_password_change-6.x-3.4.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib/fpa" ]; then
        _get_dev_contrib "fpa-6.x-2.5.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib/httprl" ]; then
        _get_dev_contrib "httprl-6.x-1.14.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib/js" ]; then
        _get_dev_contrib "js-6.x-1.3.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib/panels_content_cache" ]; then
        _get_dev_contrib "panels_content_cache-6.x-1.0.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib/phpass" ]; then
        _get_dev_contrib "phpass-6.x-2.1.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib/session_expire" ]; then
        _get_dev_contrib "session_expire-6.x-1.x-dev.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib/taxonomy_edge" ]; then
        _get_dev_contrib "taxonomy_edge-6.x-1.7.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib/views_cache_bully" ]; then
        _get_dev_contrib "views_cache_bully-6.x-3.1.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib/views_content_cache" ]; then
        _get_dev_contrib "views_content_cache-6.x-2.x-dev.tar.gz"
      fi
      if [ -d "${i}/o_contrib/expire" ]; then
        rm -rf ${i}/o_contrib/expire
      fi
      if [ -d "${i}/o_contrib/purge" ]; then
        rm -rf ${i}/o_contrib/purge
      fi
      if [ -d "${i}/o_contrib/cache_backport" ]; then
        rm -rf ${i}/o_contrib/cache_backport
      fi
      if [ -d "${i}/o_contrib/redis" ]; then
        rm -rf ${i}/o_contrib/redis
      fi
      if [ -d "${i}/o_contrib/redis_edge" ]; then
        rm -rf ${i}/o_contrib/redis_edge
      fi
      if [ -e "${_D}/000/modules/cache_backport" ] \
        && [ ! -L "${i}/o_contrib/cache_backport" ]; then
        ln -sfn ${_D}/000/modules/cache_backport ${i}/o_contrib/cache_backport
      fi
      if [ -L "${i}/o_contrib/redis" ]; then
        rm -f ${i}/o_contrib/redis
      fi
      if [ -e "${_D}/000/modules/redis_edge" ] \
        && [ ! -L "${i}/o_contrib/redis_edge" ]; then
        ln -sfn ${_D}/000/modules/redis_edge ${i}/o_contrib/redis_edge
      fi
      _acct_in_real_dir "${i}/o_contrib" _satellite_put_stdin_here \
        "update-${_xSrl}-${_X_VERSION}.info" 0644 "" < /dev/null
      _acct_in_real_dir "${i}/o_contrib" \
        _satellite_modes_walk_here 0755 0644 &> /dev/null
    fi
    if [ -d "${_D}/$i" ]; then
      for p in `find ${i}/ -maxdepth 1 -mindepth 1 -type d | sort`; do
        if [ -d "$p/modules/cookie_cache_bypass" ]; then
          rm -rf $p/modules/cookie_cache_bypass
        fi
      done
    fi
  done
  cd
}

#
# Update o_contrib_seven.
_satellite_o_contrib_seven_update_global() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_o_contrib_seven_update_global"
    _debug_proc
  fi

  _RMMODULES="session443 cookie_cache_bypass_adv agrcache speedy redis"

  for i in "${_D}"/*; do
    _satellite_store_dir_ok "${i}" "${i}/o_contrib_seven" || continue
    # No longer shipped; removed whether or not the folder is due, as the
    # refresh fetches other modules again.
    if [ -d "${i}/o_contrib_seven/adminer" ]; then
      rm -rf -- "${i}/o_contrib_seven/adminer"
    fi
    if [ -e "${i}/o_contrib_seven" ] \
      && [ ! -e "${i}/o_contrib_seven/update-${_xSrl}-${_X_VERSION}.info" ]; then
      _FORCE_UP_SEVEN=YES
    elif [ -e "${i}/o_contrib_seven" ] \
      && [ ! -e "${i}/o_contrib_seven/views_accelerator" ]; then
      _FORCE_UP_SEVEN=YES
    elif [ -e "${i}/o_contrib_seven" ] \
      && [ ! -e "${_D}/000/modules/redis_edge" ]; then
      _FORCE_UP_SEVEN=YES
    elif [ -e "${i}/o_contrib_seven" ] \
      && [ ! -L "${i}/o_contrib_seven/redis_edge" ]; then
      _FORCE_UP_SEVEN=YES
    else
      _FORCE_UP_SEVEN=NO
    fi
    if [ "${_FORCE_UP_SEVEN}" = "YES" ] \
      && [ -e "${i}/o_contrib_seven" ]; then
      for m in ${_RMMODULES}; do
        if [ -d "${i}/o_contrib_seven/$m" ]; then
          rm -rf ${i}/o_contrib_seven/$m
        fi
      done
      cd ${i}/o_contrib_seven
      if [ ! -d "${i}/o_contrib_seven/advagg" ]; then
        _get_dev_contrib "advagg-7.x-2.36.tar.gz"
      fi
      if [ ! -e "${i}/o_contrib_seven/autoslave/patches/update-pdo-7.22.patch" ]; then
        rm -rf ${i}/o_contrib_seven/autoslave
        _get_dev_contrib "autoslave-7.x-1.x-dev.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/boost" ]; then
        _get_dev_contrib "boost-7.x-1.2.tar.gz"
      fi
      if [ ! -e "${i}/o_contrib_seven/cache_consistent/3010585-cache-consistent-php72-2.patch" ]; then
        rm -rf ${i}/o_contrib_seven/cache_consistent
        _get_dev_contrib "cache_consistent-7.x-2.x-dev.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/cdn" ]; then
        _get_dev_contrib "cdn-7.x-2.10.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/display_cache" ]; then
        _get_dev_contrib "display_cache-7.x-1.3.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/entity_print" ]; then
        _get_dev_contrib "entity_print-7.x-1.5.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/entitycache" ]; then
        _get_dev_contrib "entitycache-7.x-1.7.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/file_resup" ]; then
        _get_dev_contrib "file_resup-7.x-1.5.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/force_password_change" ]; then
        _get_dev_contrib "force_password_change-7.x-2.2.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/fpa" ]; then
        _get_dev_contrib "fpa-7.x-2.6.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/httprl" ]; then
        _get_dev_contrib "httprl-7.x-1.14.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/js" ]; then
        _get_dev_contrib "js-7.x-2.5.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/panels_content_cache" ]; then
        _get_dev_contrib "panels_content_cache-7.x-1.4.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/session_expire" ]; then
        _get_dev_contrib "session_expire-7.x-1.x-dev.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/speedy" ]; then
        _get_dev_contrib "speedy-7.x-1.34.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/taxonomy_edge" ]; then
        _get_dev_contrib "taxonomy_edge-7.x-1.9.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/views_accelerator" ]; then
        _get_dev_contrib "views_accelerator-7.x-1.0-beta1.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/views_cache_bully" ]; then
        _get_dev_contrib "views_cache_bully-7.x-3.1.tar.gz"
      fi
      if [ ! -d "${i}/o_contrib_seven/views_content_cache" ]; then
        _get_dev_contrib "views_content_cache-7.x-3.0-alpha3.tar.gz"
      fi
      if [ ! -e "${i}/o_contrib_seven/entitycache/includes/entitycache.node.inc" ]; then
        rm -rf ${i}/o_contrib_seven/entitycache
        _get_dev_contrib "entitycache-7.x-1.7.tar.gz"
      fi
      if [ -d "${i}/o_contrib_seven/expire" ] \
        || [ -d "${i}/o_contrib_seven/purge" ]; then
        rm -rf ${i}/o_contrib_seven/expire
        rm -rf ${i}/o_contrib_seven/purge
      fi
      if [ -d "${i}/o_contrib_seven/redis" ]; then
        rm -rf ${i}/o_contrib_seven/redis
      fi
      if [ -d "${i}/o_contrib_seven/redis_edge" ]; then
        rm -rf ${i}/o_contrib_seven/redis_edge
      fi
      if [ -L "${i}/o_contrib_seven/redis" ]; then
        rm -f ${i}/o_contrib_seven/redis
      fi
      if [ -e "${_D}/000/modules/redis_edge" ] \
        && [ ! -L "${i}/o_contrib_seven/redis_edge" ]; then
        ln -sfn ${_D}/000/modules/redis_edge ${i}/o_contrib_seven/redis_edge
      fi
      _acct_in_real_dir "${i}/o_contrib_seven" \
        _satellite_modes_walk_here 0755 0644 &> /dev/null
      _acct_in_real_dir "${i}/o_contrib_seven" _satellite_put_stdin_here \
        "update-${_xSrl}-${_X_VERSION}.info" 0644 "" < /dev/null
    fi
  done
  cd
}

#
# Update o_contrib_eight.
_satellite_o_contrib_eight_update_global() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_o_contrib_eight_update_global"
    _debug_proc
  fi

  _RMMODULES="some_foo_bar"

  for i in "${_D}"/*; do
    _satellite_store_dir_ok "${i}" "${i}/o_contrib_eight" || continue
    if [ -e "${i}/o_contrib_eight" ] \
      && [ ! -e "${i}/o_contrib_eight/update-${_xSrl}-${_X_VERSION}.info" ]; then
      _FORCE_UP_EIGHT=YES
    elif [ -e "${i}/o_contrib_eight" ] \
      && [ ! -e "${_D}/000/modules/redis_eight" ]; then
      _FORCE_UP_EIGHT=YES
    elif [ -e "${i}/o_contrib_eight" ] \
      && [ ! -L "${i}/o_contrib_eight/redis_eight" ]; then
      _FORCE_UP_EIGHT=YES
    elif [ -e "${i}/o_contrib_eight" ] \
      && [ ! -L "${i}/o_contrib_eight/redis_compr" ]; then
      _FORCE_UP_EIGHT=YES
    else
      _FORCE_UP_EIGHT=NO
    fi
    if [ "${_FORCE_UP_EIGHT}" = "YES" ] \
      && [ -e "${i}/o_contrib_eight" ]; then
      for m in ${_RMMODULES}; do
        if [ -d "${i}/o_contrib_eight/$m" ]; then
          rm -rf ${i}/o_contrib_eight/$m
        fi
      done
      cd ${i}/o_contrib_eight
      if [ -d "${i}/o_contrib_eight/redis_eight" ]; then
        rm -rf ${i}/o_contrib_eight/redis_eight
      fi
      if [ -e "${_D}/000/modules/redis_eight" ] \
        && [ ! -L "${i}/o_contrib_eight/redis_eight" ]; then
        ln -sfn ${_D}/000/modules/redis_eight ${i}/o_contrib_eight/redis_eight
      fi
      if [ -e "${_D}/000/modules/redis_compr" ] \
        && [ ! -L "${i}/o_contrib_eight/redis_compr" ]; then
        ln -sfn ${_D}/000/modules/redis_compr ${i}/o_contrib_eight/redis_compr
      fi
      _acct_in_real_dir "${i}/o_contrib_eight" \
        _satellite_modes_walk_here 0755 0644 &> /dev/null
      _acct_in_real_dir "${i}/o_contrib_eight" _satellite_put_stdin_here \
        "update-${_xSrl}-${_X_VERSION}.info" 0644 "" < /dev/null
    fi
  done
  cd
}


#
# Update o_contrib_nine.
_satellite_o_contrib_nine_update_global() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_o_contrib_nine_update_global"
    _debug_proc
  fi

  _RMMODULES="some_foo_bar"

  for i in "${_D}"/*; do
    _satellite_store_dir_ok "${i}" "${i}/o_contrib_nine" || continue
    if [ -e "${i}/o_contrib_nine" ] \
      && [ ! -e "${i}/o_contrib_nine/update-${_xSrl}-${_X_VERSION}.info" ]; then
      _FORCE_UP_NINE=YES
    elif [ -e "${i}/o_contrib_nine" ] \
      && [ ! -L "${i}/o_contrib_nine/redis_nine_ten" ]; then
      _FORCE_UP_NINE=YES
    else
      _FORCE_UP_NINE=NO
    fi
    if [ "${_FORCE_UP_NINE}" = "YES" ] \
      && [ -e "${i}/o_contrib_nine" ]; then
      for m in ${_RMMODULES}; do
        if [ -d "${i}/o_contrib_nine/$m" ]; then
          rm -rf ${i}/o_contrib_nine/$m
        fi
      done
      cd ${i}/o_contrib_nine
      if [ -d "${i}/o_contrib_nine/redis_eight" ]; then
        rm -rf ${i}/o_contrib_nine/redis_eight
      fi
      if [ -e "${_D}/000/modules/redis_nine_ten" ] \
        && [ ! -L "${i}/o_contrib_nine/redis_nine_ten" ]; then
        ln -sfn ${_D}/000/modules/redis_nine_ten ${i}/o_contrib_nine/redis_nine_ten
      fi
      if [ -e "${_D}/000/modules/redis_compr" ] \
        && [ ! -L "${i}/o_contrib_nine/redis_compr" ]; then
        ln -sfn ${_D}/000/modules/redis_compr ${i}/o_contrib_nine/redis_compr
      fi
      _acct_in_real_dir "${i}/o_contrib_nine" \
        _satellite_modes_walk_here 0755 0644 &> /dev/null
      _acct_in_real_dir "${i}/o_contrib_nine" _satellite_put_stdin_here \
        "update-${_xSrl}-${_X_VERSION}.info" 0644 "" < /dev/null
    fi
  done
  cd
}


#
# Update o_contrib_ten.
_satellite_o_contrib_ten_update_global() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_o_contrib_ten_update_global"
    _debug_proc
  fi

  _RMMODULES="some_foo_bar"

  for i in "${_D}"/*; do
    _satellite_store_dir_ok "${i}" "${i}/o_contrib_ten" || continue
    if [ -e "${i}/o_contrib_ten" ] \
      && [ ! -e "${i}/o_contrib_ten/update-${_xSrl}-${_X_VERSION}.info" ]; then
      _FORCE_UP_TEN=YES
    elif [ -e "${i}/o_contrib_ten" ] \
      && [ ! -L "${i}/o_contrib_ten/redis_ten_eleven" ]; then
      _FORCE_UP_TEN=YES
    else
      _FORCE_UP_TEN=NO
    fi
    if [ "${_FORCE_UP_TEN}" = "YES" ] \
      && [ -e "${i}/o_contrib_ten" ]; then
      for m in ${_RMMODULES}; do
        if [ -d "${i}/o_contrib_ten/$m" ]; then
          rm -rf ${i}/o_contrib_ten/$m
        fi
      done
      cd ${i}/o_contrib_ten
      if [ -d "${i}/o_contrib_ten/redis_compr" ]; then
        rm -rf ${i}/o_contrib_ten/redis_compr
      fi
      if [ -d "${i}/o_contrib_ten/redis_eight" ]; then
        rm -rf ${i}/o_contrib_ten/redis_eight
      fi
      if [ -d "${i}/o_contrib_ten/redis_nine_ten" ]; then
        rm -rf ${i}/o_contrib_ten/redis_nine_ten
      fi
      if [ -e "${_D}/000/modules/redis_ten_eleven" ] \
        && [ ! -L "${i}/o_contrib_ten/redis_ten_eleven" ]; then
        ln -sfn ${_D}/000/modules/redis_ten_eleven ${i}/o_contrib_ten/redis_ten_eleven
      fi
      _acct_in_real_dir "${i}/o_contrib_ten" \
        _satellite_modes_walk_here 0755 0644 &> /dev/null
      _acct_in_real_dir "${i}/o_contrib_ten" _satellite_put_stdin_here \
        "update-${_xSrl}-${_X_VERSION}.info" 0644 "" < /dev/null
    fi
  done
  cd
}


#
# Update o_contrib_eleven.
_satellite_o_contrib_eleven_update_global() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_o_contrib_eleven_update_global"
    _debug_proc
  fi

  _RMMODULES="some_foo_bar"

  for i in "${_D}"/*; do
    _satellite_store_dir_ok "${i}" "${i}/o_contrib_eleven" || continue
    if [ -e "${i}/o_contrib_eleven" ] \
      && [ ! -e "${i}/o_contrib_eleven/update-${_xSrl}-${_X_VERSION}.info" ]; then
      _FORCE_UP_TEN=YES
    elif [ -e "${i}/o_contrib_eleven" ] \
      && [ ! -L "${i}/o_contrib_eleven/redis_ten_eleven" ]; then
      _FORCE_UP_TEN=YES
    else
      _FORCE_UP_TEN=NO
    fi
    if [ "${_FORCE_UP_TEN}" = "YES" ] \
      && [ -e "${i}/o_contrib_eleven" ]; then
      for m in ${_RMMODULES}; do
        if [ -d "${i}/o_contrib_eleven/$m" ]; then
          rm -rf ${i}/o_contrib_eleven/$m
        fi
      done
      cd ${i}/o_contrib_eleven
      if [ -d "${i}/o_contrib_eleven/redis_compr" ]; then
        rm -rf ${i}/o_contrib_eleven/redis_compr
      fi
      if [ -d "${i}/o_contrib_eleven/redis_eight" ]; then
        rm -rf ${i}/o_contrib_eleven/redis_eight
      fi
      if [ -d "${i}/o_contrib_eleven/redis_nine_ten" ]; then
        rm -rf ${i}/o_contrib_eleven/redis_nine_ten
      fi
      if [ -e "${_D}/000/modules/redis_ten_eleven" ] \
        && [ ! -L "${i}/o_contrib_eleven/redis_ten_eleven" ]; then
        ln -sfn ${_D}/000/modules/redis_ten_eleven ${i}/o_contrib_eleven/redis_ten_eleven
      fi
      _acct_in_real_dir "${i}/o_contrib_eleven" \
        _satellite_modes_walk_here 0755 0644 &> /dev/null
      _acct_in_real_dir "${i}/o_contrib_eleven" _satellite_put_stdin_here \
        "update-${_xSrl}-${_X_VERSION}.info" 0644 "" < /dev/null
    fi
  done
  cd
}


#
# Update o_contrib_twelve: only where the shelf exists (it is made once
# _REDIS_W_VERSION names a published copy), its one member the shared
# redis_twelve.
_satellite_o_contrib_twelve_update_global() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_o_contrib_twelve_update_global"
    _debug_proc
  fi

  local _up
  for i in "${_D}"/*; do
    _satellite_store_dir_ok "${i}" "${i}/o_contrib_twelve" || continue
    [ -e "${i}/o_contrib_twelve" ] || continue
    if [ ! -e "${i}/o_contrib_twelve/update-${_xSrl}-${_X_VERSION}.info" ] \
      || [ ! -L "${i}/o_contrib_twelve/redis_twelve" ]; then
      _up=YES
    else
      _up=NO
    fi
    if [ "${_up}" = "YES" ]; then
      if [ -e "${_D}/000/modules/redis_twelve" ] \
        && [ ! -L "${i}/o_contrib_twelve/redis_twelve" ]; then
        ln -sfn ${_D}/000/modules/redis_twelve ${i}/o_contrib_twelve/redis_twelve
      fi
      _acct_in_real_dir "${i}/o_contrib_twelve" \
        _satellite_modes_walk_here 0755 0644 &> /dev/null
      _acct_in_real_dir "${i}/o_contrib_twelve" _satellite_put_stdin_here \
        "update-${_xSrl}-${_X_VERSION}.info" 0644 "" < /dev/null
    fi
  done
  cd
}


#
# The Backdrop webform release every o_contrib_backdrop bundle carries: bumped
# when a new tag is published to the contrib shelves. A bundle records the tag
# it holds (webform/ver-<tag>.info); a bundle holding another one is refreshed
# on the next upgrade pass (_satellite_refresh_o_contrib_backdrop_webform).
_WEBFORM_B_TAG="1.x-4.26.8"

# What a failed fetch leaves of the module ./$1 in the current (pinned)
# 000/modules, for its OOPS line.
_satellite_module_kept_here() {
  if [ ! -e "./${1}" ] && [ ! -L "./${1}" ]; then
    echo "nothing is in place"
  elif [ -d "./${1}" ] && [ ! -L "./${1}" ] \
    && [ -z "$(find -P "./${1}" -mindepth 1 -print -quit 2> /dev/null)" ] \
    && [ -z "$(_satellite_not_root_alone "./${1}")" ]; then
    echo "the module stays out of use until a fetch succeeds"
  else
    echo "the copy in place is kept"
  fi
}
# The archive $2 unpacked whole under $1: tar's compare finds every member
# there with its size and contents. A difference in owner or mode alone is
# not a cut archive: the unpack never keeps the owners the archive recorded
# (cache_backport's records another user's), and the modes walk sets the
# store's modes after it.
_satellite_tar_whole() {
  local _d _rc
  _d="$(LC_ALL=C tar -C "${1}" -dzf "${2}" 2>&1)"
  _rc=$?
  [ "${_rc}" = "0" ] && return 0
  [ "${_rc}" = "1" ] || return 1
  ! grep -v -E ': (Uid|Gid|Mode) differs$' <<< "${_d}" | grep -q .
}
# The alarm for the flagged module $1 (its first flagged entry $2) on an
# ALRT line, which the Octopus report mails: $3 YES when it was taken out of
# use, NO when it could not be set aside. Said once in a pass for each
# module, entry and outcome, however many of the pass's gates fetch the
# module (the pass's shell, $$, with that shell's start time, since a pid is
# used again, keys the record in /run, which a reboot empties; the record
# goes when nothing was added to it for a day). The entry is keyed with its
# unprintable characters replaced, so a name holding a newline stays one
# line of the record.
_satellite_module_alarm() {
  local _k _r=/run/octopus-module-alarm.log
  _k="${$}.$(cut -d' ' -f22 "/proc/${$}/stat" 2> /dev/null) ${1} ${3}"
  _k="${_k} $(printf '%s' "${2}" | tr -c '[:print:]' '?')"
  find /run -maxdepth 1 -name octopus-module-alarm.log -mmin +1440 -delete 2> /dev/null
  grep -qxF -- "${_k}" "${_r}" 2> /dev/null && return 0
  echo "${_k}" >> "${_r}" 2> /dev/null
  if [ "${3}" = "YES" ]; then
    _msg "${_STATUS} A: ALRT ${1} in ${_D}/000/modules held ${2#./} (a link, or not root's alone) and could not be fetched again: taken out of use, sites use their database cache until the next fetch"
  else
    _msg "${_STATUS} A: ALRT ${1} in ${_D}/000/modules held ${2#./} (a link, or not root's alone), could not be fetched again and could not be set aside: sites still load it"
  fi
  return 0
}
# A module that could not be fetched again while what is at its name in the
# current (pinned) 000/modules is a link, or holds an entry not root's or
# writable by others (_satellite_not_root_alone), is taken out of every
# site's load path: an empty directory of root's takes the name, swapped in
# without following a link, and the alarm says so (_satellite_module_alarm).
# BOA's settings includes reach a module only through is_readable(), so the
# sites fall back to their database cache until a fetch puts it back; the
# empty directory has no stamp, so the next pass fetches again, and being
# root's alone it is never sealed twice. What came out is put back when it
# is root's alone after all (a concurrent pass swapped a good copy in since
# the test). Status: 0 nothing flagged (or put back), 4 taken out of use,
# 5 flagged and not set aside.
_satellite_module_seal_here() {
  local _nm="$1" _e _f _tmp="" _swp=NO
  _e="$(_satellite_not_root_alone "./${_nm}")"
  [ -n "${_e}" ] || return 0
  if _tmp="$(mktemp -d "./.${_nm}.XXXXXX")" \
    && mkdir -m 0755 -- "${_tmp}/${_nm}"; then
    if perl -e "${_SAT_SWAP_PL}" -- "${_tmp}/${_nm}" "./${_nm}" 2> /dev/null; then
      _swp=YES
      if [ -z "$(_satellite_not_root_alone "${_tmp}/${_nm}")" ] \
        && perl -e "${_SAT_SWAP_PL}" -- "${_tmp}/${_nm}" "./${_nm}" 2> /dev/null; then
        _swp=BACK
      fi
    elif mv -T -- "./${_nm}" "${_tmp}/.old" &> /dev/null; then
      if [ -z "$(_satellite_not_root_alone "${_tmp}/.old")" ] \
        && mv -T -- "${_tmp}/.old" "./${_nm}" &> /dev/null; then
        _swp=BACK
      elif mv -T -- "${_tmp}/${_nm}" "./${_nm}" &> /dev/null; then
        _swp=YES
      elif [ -e "./${_nm}" ] || [ -L "./${_nm}" ]; then
        # another pass put a copy at the name meanwhile: that copy's own test
        _f="$(_satellite_not_root_alone "./${_nm}")"
        if [ -z "${_f}" ]; then
          _swp=BACK
        else
          _e="${_f}"
        fi
      else
        # nothing at the name: out of use all the same
        _swp=YES
      fi
    else
      # nothing moved: what is at the name now has its own test (another
      # pass may have swapped a copy in since this one's)
      _f="$(_satellite_not_root_alone "./${_nm}")"
      if [ -z "${_f}" ]; then
        _swp=BACK
      else
        _e="${_f}"
      fi
    fi
  fi
  [ -n "${_tmp}" ] && rm -rf -- "${_tmp}"
  case "${_swp}" in
    BACK) return 0 ;;
    YES) _satellite_module_alarm "${_nm}" "${_e}" YES; return 4 ;;
  esac
  _satellite_module_alarm "${_nm}" "${_e}" NO
  return 5
}

_satellite_shared_module_here() {
  local _nm="$1" _ver="$2" _own="$3" _tmp _arc _ok=NO _swp=NO _in=NO _why
  _arc="${_nm}-${_ver}.tar.gz"
  # a directory a killed pass left behind; a live pass's is never this old
  find . -maxdepth 1 -type d -name ".${_nm}.*" -mmin +60 \
    -exec rm -rf -- {} + &> /dev/null
  _tmp="$(mktemp -d "./.${_nm}.XXXXXX")" || _tmp=""
  if [ -n "${_tmp}" ]; then
    ( cd -P -- "${_tmp}" && _get_dev_contrib "${_arc}" keep )
    # every member present and whole: tar compares the kept archive with
    # what it unpacked, and fails on a cut archive and on a missing or short
    # file
    if [ -e "${_tmp}/${_arc}" ] && [ -d "${_tmp}/${_nm}" ] \
      && [ ! -L "${_tmp}/${_nm}" ] \
      && _satellite_tar_whole "${_tmp}" "${_tmp}/${_arc}"; then
      _ok=YES
    fi
  fi
  if [ "${_ok}" = "YES" ]; then
    [ "${_own}" = "root" ] && chown -R root:root "${_tmp}/${_nm}" &> /dev/null
    rm -f -- "${_tmp}/${_nm}/ver-${_ver}.${_xSrl}.info" \
      "${_tmp}/${_nm}/ver-${_ver}.${_xSrl}.full.info"
    echo update > "${_tmp}/${_nm}/ver-${_ver}.${_xSrl}.info"
    echo update > "${_tmp}/${_nm}/ver-${_ver}.${_xSrl}.full.info"
    # the store's modes before the copy goes in, its stamps included (some
    # archives record modes writable by the group, which root's tar keeps):
    # a copy is never flagged as it enters the store
    _acct_in_real_dir "${_tmp}/${_nm}" _satellite_modes_walk_here 0755 0644 &> /dev/null
  fi
  if [ -z "${_tmp}" ]; then
    _why="was not updated (no unpack directory in the real ${_D}/000/modules)"
  elif [ "${_ok}" != "YES" ]; then
    _why="was not updated (download or unpack failed)"
  elif [ -n "$(_satellite_not_root_alone "${_tmp}/${_nm}")" ]; then
    # a link in it, or an entry the walk could not make root's alone
    _why="was not updated (the unpacked copy holds a link or an entry not root's alone)"
  else
    # swapped, the copy that was in place is left at ${_tmp}/${_nm}
    if [ -e "./${_nm}" ] || [ -L "./${_nm}" ]; then
      if perl -e "${_SAT_SWAP_PL}" -- "${_tmp}/${_nm}" "./${_nm}" 2> /dev/null; then
        _swp=YES
      else
        mv -T -- "./${_nm}" "${_tmp}/.old" &> /dev/null
      fi
    fi
    if [ "${_swp}" = "YES" ] \
      || mv -T -- "${_tmp}/${_nm}" "./${_nm}" &> /dev/null; then
      _in=YES
    else
      [ -e "${_tmp}/.old" ] && [ ! -e "./${_nm}" ] \
        && mv -T -- "${_tmp}/.old" "./${_nm}" &> /dev/null
      _why="could not be swapped in"
    fi
  fi
  [ -n "${_tmp}" ] && rm -rf -- "${_tmp}"
  if [ "${_in}" != "YES" ]; then
    _satellite_module_seal_here "${_nm}"
    case $? in
      4) _msg "${_STATUS} A: OOPS ${_nm}-${_ver} ${_why}; the copy in place, flagged, was taken out of use" ;;
      5) _msg "${_STATUS} A: OOPS ${_nm}-${_ver} ${_why}; the copy in place, flagged, could not be set aside" ;;
      *) _msg "${_STATUS} A: OOPS ${_nm}-${_ver} ${_why}; $(_satellite_module_kept_here "${_nm}")" ;;
    esac
  fi
  return 0
}
#
# Replace one shared module under ${_D}/000/modules from the dev/contrib
# mirror. It is fetched and unpacked in a directory of this pass's own,
# compared with its archive, stamped there and swapped in only when every
# member is in place and whole: a copy cut short never replaces the one
# in place and is fetched again on the next pass, where the old code stamped
# it as deployed. The new copy and the one in place swap names in one rename
# (_SAT_SWAP_PL), so a site loading the module through a bundle's link finds
# the old copy or the new one, never none; where one rename cannot do it
# (nothing in place yet, or no renameat2 on the box), the copy in place is
# moved aside first and put back when the new one cannot go in. The gates
# read the ".full" stamp, the pair BOA.sh.txt writes for the same modules;
# owner "root" re-owns the copy.
# Every step runs from inside the real 000/modules (each directory on the
# way entered as the real one, _satellite_in_modules) and names the unpack
# directory relative to it, never by the store's path; that directory is
# this pass's own (mktemp, root's, 0700), so nothing else can put a name in
# it and chown -R there hands over only what the archive holds. No real
# 000/modules to work in (a link on the way) or no unpack directory is
# reported, and the copy in place is kept.
_satellite_shared_module_update() {
  local _e
  _satellite_mk_modules
  if ! _satellite_in_modules _satellite_shared_module_here "$@"; then
    _msg "${_STATUS} A: OOPS ${1}-${2} was not updated (no unpack directory in the real ${_D}/000/modules); the copy in place is kept"
    # nothing can be set aside where 000/modules is not the real one; a
    # flagged module there is said all the same
    _e="$(_satellite_not_root_alone "${_D}/000/modules/${1}")"
    [ -n "${_e}" ] && _satellite_module_alarm "${1}" "${_e}" NO
  fi
  return 0
}
#
# Fetch the _WEBFORM_B_TAG release into directory $1 and unpack it there as
# webform/. Returns 0 only when the archive tests whole, unpacks cleanly and
# holds the module's .info and .module files; the tree is root's whatever owner
# the archive recorded, since every instance's Backdrop sites run it, handed
# over and moded from inside the real webform/ (never a link, nor a
# hard-linked file). A failed attempt leaves no webform/ behind.
_o_contrib_backdrop_webform_get() {
  local _dst="$1" _tgz="webform-${_WEBFORM_B_TAG}.tar.gz" _try
  for _try in 1 2 3; do
    rm -rf "${_dst}/webform" "${_dst}/${_tgz}"
    if curl ${_crlGet} "${_urlDev}/${_tRee}/contrib/${_tgz}" -o "${_dst}/${_tgz}" \
      && { ! declare -F _boa_sign_dl > /dev/null \
        || _boa_sign_dl "${_urlDev}/${_tRee}/contrib/${_tgz}" "${_dst}/${_tgz}"; } \
      && gzip -t "${_dst}/${_tgz}" &> /dev/null \
      && tar -xzf "${_dst}/${_tgz}" -C "${_dst}" --no-same-owner \
      && [ -e "${_dst}/webform/webform.info" ] \
      && [ -e "${_dst}/webform/webform.module" ]; then
      rm -f "${_dst}/${_tgz}"
      _acct_in_real_dir "${_dst}/webform" \
        _satellite_reown_here root:root &> /dev/null
      _acct_in_real_dir "${_dst}/webform" \
        _satellite_modes_walk_here 0755 0644 &> /dev/null
      return 0
    fi
    [ "${_try}" -lt 3 ] && sleep 9
  done
  rm -rf "${_dst}/webform" "${_dst}/${_tgz}"
  return 1
}

#
# Replace the webform member of one o_contrib_backdrop bundle ($1, platform
# generation $2) with the _WEBFORM_B_TAG release. The new tree is fetched into
# a stage dir under ${_D} named for the generation (a hidden dir inside the
# bundle would be scanned as a second module by the sites) and renamed in only
# once complete; a failed fetch leaves the member the sites run as it was. A
# stage still holding the old tree while the bundle has none is kept for
# _satellite_restore_o_contrib_backdrop_webform.
_satellite_refresh_o_contrib_backdrop_webform() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_refresh_o_contrib_backdrop_webform $1"
    _debug_proc
  fi
  local _bnd="$1" _gen="$2" _stg
  [ -d "${_bnd}/webform" ] && [ ! -L "${_bnd}/webform" ] || return 0
  _stg=$(mktemp -d "${_D}/.webform-stage.${_gen}.XXXXXX") || return 1
  if _o_contrib_backdrop_webform_get "${_stg}"; then
    echo update > ${_stg}/webform/ver-${_WEBFORM_B_TAG}.info
    if mv "${_bnd}/webform" "${_stg}/prev"; then
      if mv "${_stg}/webform" "${_bnd}/webform"; then
        _msg "${_STATUS} A: o_contrib_backdrop webform ${_WEBFORM_B_TAG} in ${_bnd}"
      else
        mv "${_stg}/prev" "${_bnd}/webform"
        _msg "${_STATUS} A: o_contrib_backdrop webform swap failed in ${_bnd}, kept"
      fi
    fi
  else
    _msg "${_STATUS} A: webform-${_WEBFORM_B_TAG} not fetched, ${_bnd} keeps its webform"
  fi
  if [ -e "${_bnd}/webform" ] || [ ! -d "${_stg}/prev" ]; then
    rm -rf "${_stg}"
  fi
}

#
# A pass stopped between the two renames of a refresh leaves the bundle ($1,
# generation $2) without webform/ and the old tree in the generation's stage:
# put it back. Stages of a bundle that has its webform/ are leftovers. Only a
# stage root made (a real directory of root's) is used: a name an account
# put in the store under an earlier release is never moved into a bundle.
_satellite_restore_o_contrib_backdrop_webform() {
  local _bnd="$1" _gen="$2" _s
  for _s in ${_D}/.webform-stage.${_gen}.*; do
    [ -d "${_s}" ] && [ ! -L "${_s}" ] \
      && [ "$(stat -c %u -- "${_s}" 2> /dev/null)" = "0" ] || continue
    if [ ! -e "${_bnd}/webform" ] && [ -e "${_s}/prev/webform.info" ] \
      && mv "${_s}/prev" "${_bnd}/webform"; then
      _msg "${_STATUS} A: o_contrib_backdrop webform put back in ${_bnd}"
    fi
    [ -e "${_bnd}/webform" ] && rm -rf "${_s}"
  done
}

_satellite_o_contrib_backdrop_update_global() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_o_contrib_backdrop_update_global"
    _debug_proc
  fi

  _RMMODULES="some_foo_bar"

  for i in "${_D}"/*; do
    _satellite_store_dir_ok "${i}" "${i}/o_contrib_backdrop" || continue
    if [ -e "${i}/o_contrib_backdrop" ]; then
      _satellite_restore_o_contrib_backdrop_webform "${i}/o_contrib_backdrop" "${i##*/}"
    fi
    if [ -d "${i}/o_contrib_backdrop/webform" ] \
      && [ ! -e "${i}/o_contrib_backdrop/webform/ver-${_WEBFORM_B_TAG}.info" ]; then
      _satellite_refresh_o_contrib_backdrop_webform "${i}/o_contrib_backdrop" "${i##*/}"
    fi
    if [ -e "${i}/o_contrib_backdrop" ] \
      && [ ! -e "${i}/o_contrib_backdrop/update-${_xSrl}-${_X_VERSION}.info" ]; then
      _FORCE_UP_BACKDROP=YES
    elif [ -e "${i}/o_contrib_backdrop" ] \
      && [ ! -L "${i}/o_contrib_backdrop/redis_backdrop" ]; then
      _FORCE_UP_BACKDROP=YES
    else
      _FORCE_UP_BACKDROP=NO
    fi
    if [ "${_FORCE_UP_BACKDROP}" = "YES" ] \
      && [ -e "${i}/o_contrib_backdrop" ]; then
      for m in ${_RMMODULES}; do
        if [ -d "${i}/o_contrib_backdrop/$m" ]; then
          rm -rf ${i}/o_contrib_backdrop/$m
        fi
      done
      cd ${i}/o_contrib_backdrop
      if [ -e "${_D}/000/modules/redis_backdrop" ] \
        && [ ! -L "${i}/o_contrib_backdrop/redis_backdrop" ]; then
        ln -sfn ${_D}/000/modules/redis_backdrop ${i}/o_contrib_backdrop/redis_backdrop
      fi
      _acct_in_real_dir "${i}/o_contrib_backdrop" \
        _satellite_modes_walk_here 0755 0644 &> /dev/null
      _acct_in_real_dir "${i}/o_contrib_backdrop" _satellite_put_stdin_here \
        "update-${_xSrl}-${_X_VERSION}.info" 0644 "" < /dev/null
    fi
  done
  cd
}

#
# Download o_contrib_backdrop. The bundle carries the Backdrop-native contrib
# BOA maintains for every Backdrop platform; like the D6/D7 bundles the redis
# integration is a symlink into the single shared /data/all/000/modules copy,
# created here at download time so a fresh space is never redis-less. Plain
# curated members (webform since 2026-09) extract into the bundle dir.
_satellite_download_o_contrib_backdrop() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_download_o_contrib_backdrop"
    _debug_proc
  fi
  touch update-${_xSrl}-${_X_VERSION}.info
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Downloading o_contrib_backdrop modules..."
  fi
  ### Plain bundle members extract into the bundle dir itself (the current,
  ### pinned directory, named '.', never by its path), before the redis
  ### block below (same ordering as o_contrib_eleven).
  if _o_contrib_backdrop_webform_get .; then
    echo update > ./webform/ver-${_WEBFORM_B_TAG}.info
  else
    _msg "${_STATUS} A: webform-${_WEBFORM_B_TAG} not fetched into o_contrib_backdrop"
    _GET_FAILS=$(( ${_GET_FAILS:-0} + 1 ))
  fi
  if [ ! -L "./redis_backdrop" ]; then
    ln -sfn ${_D}/000/modules/redis_backdrop redis_backdrop
  fi
  if _satellite_module_stale redis_backdrop "ver-${_REDIS_B_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_backdrop "${_REDIS_B_VERSION}" root
  fi
  _satellite_in_modules _satellite_modes_walk_here 0755 0644 &> /dev/null
}


#
# The links into ${_D}/000/modules a D8 to D12 bundle carries (the redis_*
# names its _update_global loop links), made in the directory the download
# function fills, as the D6, D7 and Backdrop functions make theirs: a bundle
# fetched again into a stage carries them when it is swapped in, so its
# sites never find the bundle without its Valkey integration.
_satellite_bundle_links_here() {
  local _m
  for _m in "$@"; do
    if [ -e "${_D}/000/modules/${_m}" ] && [ ! -L "./${_m}" ]; then
      ln -sfn "${_D}/000/modules/${_m}" "./${_m}"
    fi
  done
}

#
# Download o_contrib_twelve: Drupal 12's shelf holds only the shared copy of
# BOA's redis 2.x line, fetched once _REDIS_W_VERSION names it.
_satellite_download_o_contrib_twelve() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_download_o_contrib_twelve"
    _debug_proc
  fi
  touch update-${_xSrl}-${_X_VERSION}.info
  if [ -n "${_REDIS_W_VERSION}" ] \
    && _satellite_module_stale redis_twelve "ver-${_REDIS_W_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_twelve "${_REDIS_W_VERSION}"
  fi
  _satellite_bundle_links_here redis_twelve
  _satellite_in_modules _satellite_modes_walk_here 0755 0644 &> /dev/null
}


#
# Download o_contrib_eleven.
_satellite_download_o_contrib_eleven() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_download_o_contrib_eleven"
    _debug_proc
  fi
  touch update-${_xSrl}-${_X_VERSION}.info
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Downloading o_contrib_eleven modules..."
  fi
  _get_dev_contrib "robotstxt-8.x-1.6.tar.gz"
  _get_dev_contrib "readonlymode-8.x-1.4.tar.gz"
  if _satellite_module_stale redis_ten_eleven "ver-${_REDIS_E_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_ten_eleven "${_REDIS_E_VERSION}"
  fi
  _satellite_bundle_links_here redis_ten_eleven
  _satellite_in_modules _satellite_modes_walk_here 0755 0644 &> /dev/null
}


#
# Download o_contrib_ten.
_satellite_download_o_contrib_ten() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_download_o_contrib_ten"
    _debug_proc
  fi
  touch update-${_xSrl}-${_X_VERSION}.info
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Downloading o_contrib_ten modules..."
  fi
  _get_dev_contrib "robotstxt-8.x-1.6.tar.gz"
  _get_dev_contrib "readonlymode-8.x-1.4.tar.gz"
  if _satellite_module_stale redis_ten_eleven "ver-${_REDIS_E_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_ten_eleven "${_REDIS_E_VERSION}"
  fi
  _satellite_bundle_links_here redis_ten_eleven
  _satellite_in_modules _satellite_modes_walk_here 0755 0644 &> /dev/null
}


#
# Download o_contrib_nine.
_satellite_download_o_contrib_nine() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_download_o_contrib_nine"
    _debug_proc
  fi
  touch update-${_xSrl}-${_X_VERSION}.info
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Downloading o_contrib_nine modules..."
  fi
  _get_dev_contrib "robotstxt-8.x-1.5.tar.gz"
  _get_dev_contrib "readonlymode-8.x-1.2.tar.gz"
  if _satellite_module_stale redis_nine_ten "ver-${_REDIS_T_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_nine_ten "${_REDIS_T_VERSION}"
  fi
  if _satellite_module_stale redis_compr "ver-${_REDIS_C_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_compr "${_REDIS_C_VERSION}"
  fi
  _satellite_bundle_links_here redis_nine_ten redis_compr
  _satellite_in_modules _satellite_modes_walk_here 0755 0644 &> /dev/null
}


#
# Download o_contrib_eight.
_satellite_download_o_contrib_eight() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_download_o_contrib_eight"
    _debug_proc
  fi
  touch update-${_xSrl}-${_X_VERSION}.info
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Downloading o_contrib_eight modules..."
  fi
  _get_dev_contrib "robotstxt-8.x-1.4.tar.gz"
  _get_dev_contrib "readonlymode-8.x-1.2.tar.gz"
  if _satellite_module_stale redis_eight "ver-${_REDIS_N_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_eight "${_REDIS_N_VERSION}"
  fi
  if _satellite_module_stale redis_compr "ver-${_REDIS_C_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_compr "${_REDIS_C_VERSION}"
  fi
  _satellite_bundle_links_here redis_eight redis_compr
  _satellite_in_modules _satellite_modes_walk_here 0755 0644 &> /dev/null
}


#
# Download o_contrib_seven.
_satellite_download_o_contrib_seven() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_download_o_contrib_seven"
    _debug_proc
  fi
  touch update-${_xSrl}-${_X_VERSION}.info
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Downloading o_contrib_seven modules..."
  fi
  _get_dev_contrib "admin-7.x-2.0-beta3.tar.gz"
  _get_dev_contrib "advagg-7.x-2.36.tar.gz"
  _get_dev_contrib "autoslave-7.x-1.x-dev.tar.gz"
  _get_dev_contrib "blockcache_alter-7.x-1.1.tar.gz"
  _get_dev_contrib "boost-7.x-1.2.tar.gz"
  _get_dev_contrib "cache_consistent-7.x-2.x-dev.tar.gz"
  _get_dev_contrib "cdn-7.x-2.10.tar.gz"
  _get_dev_contrib "config_perms-7.x-2.2.tar.gz"
  _get_dev_contrib "css_emimage-7.x-1.3.tar.gz"
  _get_dev_contrib "display_cache-7.x-1.3.tar.gz"
  _get_dev_contrib "entity_print-7.x-1.5.tar.gz"
  _get_dev_contrib "entitycache-7.x-1.7.tar.gz"
  _get_dev_contrib "esi-7.x-3.x-dev.tar.gz"
  _get_dev_contrib "file_resup-7.x-1.5.tar.gz"
  _get_dev_contrib "flood_control-7.x-1.1.tar.gz"
  _get_dev_contrib "force_password_change-7.x-2.2.tar.gz"
  _get_dev_contrib "fpa-7.x-2.6.tar.gz"
  _get_dev_contrib "httprl-7.x-1.14.tar.gz"
  _get_dev_contrib "js-7.x-2.5.tar.gz"
  _get_dev_contrib "login_security-7.x-1.9.tar.gz"
  _get_dev_contrib "nocurrent_pass-7.x-1.1.tar.gz"
  _get_dev_contrib "panels_content_cache-7.x-1.4.tar.gz"
  _get_dev_contrib "readonlymode-7.x-1.2.tar.gz"
  _get_dev_contrib "reroute_email-7.x-1.4.tar.gz"
  _get_dev_contrib "robotstxt-7.x-1.4.tar.gz"
  _get_dev_contrib "securesite-7.x-2.0-beta3.tar.gz"
  _get_dev_contrib "session_expire-7.x-1.x-dev.tar.gz"
  _get_dev_contrib "site_verify-7.x-1.2.tar.gz"
  _get_dev_contrib "speedy-7.x-1.34.tar.gz"
  _get_dev_contrib "tag1_d7es-7.x-1.4.tar.gz"
  _get_dev_contrib "taxonomy_edge-7.x-1.9.tar.gz"
  _get_dev_contrib "variable_clean-7.x-1.x-dev.tar.gz"
  _get_dev_contrib "views_accelerator-7.x-1.0-beta1.tar.gz"
  _get_dev_contrib "views_cache_bully-7.x-3.1.tar.gz"
  _get_dev_contrib "views_content_cache-7.x-3.0-alpha3.tar.gz"
  _get_dev_contrib "views404-7.x-1.0-beta1.tar.gz"
  rm -rf nginx_accel_redirect*
  rm -rf purge*
  rm -rf expire*
  _satellite_modes_walk_here 0755 0644 &> /dev/null
  touch ctrl-${_xSrl}-${_X_VERSION}
  if [ -L "./redis" ]; then
    rm -f redis
  fi
  if [ ! -L "./redis_edge" ]; then
    ln -sfn ${_D}/000/modules/redis_edge redis_edge
  fi
  if [ -e "${_D}/000/modules/redis" ] || [ -L "${_D}/000/modules/redis" ]; then
    _satellite_in_modules rm -rf -- ./redis
  fi
  if _satellite_module_stale redis_edge "ver-${_REDIS_L_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_edge "${_REDIS_L_VERSION}"
  fi
  _satellite_in_modules _satellite_modes_walk_here 0755 0644 &> /dev/null
}

#
# Download o_contrib_six.
_satellite_download_o_contrib_six() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_download_o_contrib_six"
    _debug_proc
  fi
  touch update-${_xSrl}-${_X_VERSION}.info
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Downloading o_contrib modules..."
  fi
  _get_dev_contrib "admin-6.x-2.0.tar.gz"
  _get_dev_contrib "advagg-6.x-1.11.tar.gz"
  _get_dev_contrib "blockcache_alter-6.x-1.6.tar.gz"
  _get_dev_contrib "boost-6.x-1.22.tar.gz"
  _get_dev_contrib "cdn-6.x-2.7.tar.gz"
  _get_dev_contrib "config_perms-6.x-2.x-dev.tar.gz"
  _get_dev_contrib "css_emimage-6.x-2.x-dev.tar.gz"
  _get_dev_contrib "dbtuner-6.x-1.x-dev.tar.gz"
  _get_dev_contrib "esi-6.x-2.x-dev.tar.gz"
  _get_dev_contrib "force_password_change-6.x-3.4.tar.gz"
  _get_dev_contrib "fpa-6.x-2.5.tar.gz"
  _get_dev_contrib "httprl-6.x-1.14.tar.gz"
  _get_dev_contrib "image-6.x-1.2.tar.gz"
  _get_dev_contrib "js-6.x-1.3.tar.gz"
  _get_dev_contrib "login_security-6.x-1.4.tar.gz"
  _get_dev_contrib "panels_content_cache-6.x-1.0.tar.gz"
  _get_dev_contrib "phpass-6.x-2.1.tar.gz"
  _get_dev_contrib "private_upload-6.x-1.x-dev.tar.gz"
  _get_dev_contrib "readonlymode-6.x-1.2.tar.gz"
  _get_dev_contrib "reroute_email-6.x-1.3.tar.gz"
  _get_dev_contrib "robotstxt-6.x-1.4.tar.gz"
  _get_dev_contrib "securesite-6.x-2.4.tar.gz"
  _get_dev_contrib "session_expire-6.x-1.x-dev.tar.gz"
  _get_dev_contrib "site_verify-6.x-1.0.tar.gz"
  _get_dev_contrib "taxonomy_edge-6.x-1.7.tar.gz"
  _get_dev_contrib "variable_clean-6.x-1.x-dev.tar.gz"
  _get_dev_contrib "views_cache_bully-6.x-3.1.tar.gz"
  _get_dev_contrib "views_content_cache-6.x-2.x-dev.tar.gz"
  _get_dev_contrib "views404-6.x-1.x-dev.tar.gz"
  rm -rf nginx_accel_redirect*
  rm -rf purge*
  rm -rf expire*
  _satellite_modes_walk_here 0755 0644 &> /dev/null
  touch ctrl-${_xSrl}-${_X_VERSION}
  if [ -L "./redis" ]; then
    rm -f redis
  fi
  if [ ! -L "./redis_edge" ]; then
    ln -sfn ${_D}/000/modules/redis_edge redis_edge
  fi
  if [ ! -L "./cache_backport" ]; then
    ln -sfn ${_D}/000/modules/cache_backport cache_backport
  fi
  if _satellite_module_stale cache_backport "ver-${_CACHE_BACKPORT_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update cache_backport "${_CACHE_BACKPORT_VERSION}" root
  fi
  if [ -e "${_D}/000/modules/redis" ] || [ -L "${_D}/000/modules/redis" ]; then
    _satellite_in_modules rm -rf -- ./redis
  fi
  if _satellite_module_stale redis_edge "ver-${_REDIS_L_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_edge "${_REDIS_L_VERSION}"
  fi
  _satellite_in_modules _satellite_modes_walk_here 0755 0644 &> /dev/null
}

#
# Upgrade o_contrib.
_satellite_check_fix_o_contrib() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_check_fix_o_contrib"
    _debug_proc
  fi
  if [ -n "${_REDIS_W_VERSION}" ] && [ -e "${_CORE}/o_contrib_twelve" ]; then
    if [ ! -e "${_CORE}/o_contrib_twelve/redis_twelve" ] \
      || [ "${_O_CONTRIB_FORCED_UP}" = "YES" ]; then
      _msg "${_STATUS} A: Running o_contrib_twelve forced upgrade..."
      _satellite_bundle_redo_at "${_CORE}" o_contrib_twelve
    fi
  fi
  if [ -e "${_CORE}/o_contrib_eleven" ]; then
    if [ ! -e "${_CORE}/o_contrib_eleven/redis_ten_eleven" ] \
      || [ -e "${_CORE}/o_contrib_eleven/advagg" ] \
      || [ "${_O_CONTRIB_FORCED_UP}" = "YES" ]; then
      _msg "${_STATUS} A: Running o_contrib_eleven forced upgrade..."
      _satellite_bundle_redo_at "${_CORE}" o_contrib_eleven
    fi
  fi
  if [ -e "${_CORE}/o_contrib_ten" ]; then
    if [ ! -e "${_CORE}/o_contrib_ten/redis_ten_eleven" ] \
      || [ -e "${_CORE}/o_contrib_ten/advagg" ] \
      || [ "${_O_CONTRIB_FORCED_UP}" = "YES" ]; then
      _msg "${_STATUS} A: Running o_contrib_ten forced upgrade..."
      _satellite_bundle_redo_at "${_CORE}" o_contrib_ten
    fi
  fi
  if [ -e "${_CORE}/o_contrib_nine" ]; then
    if [ ! -e "${_CORE}/o_contrib_nine/redis_nine_ten" ] \
      || [ ! -e "${_CORE}/o_contrib_nine/redis_compr" ] \
      || [ -e "${_CORE}/o_contrib_nine/advagg" ] \
      || [ "${_O_CONTRIB_FORCED_UP}" = "YES" ]; then
      _msg "${_STATUS} A: Running o_contrib_nine forced upgrade..."
      _satellite_bundle_redo_at "${_CORE}" o_contrib_nine
    fi
  fi
  if [ -e "${_CORE}/o_contrib_eight" ]; then
    if [ ! -e "${_CORE}/o_contrib_eight/redis_compr" ] \
      || [ ! -e "${_CORE}/o_contrib_eight/redis_eight" ] \
      || [ "${_O_CONTRIB_FORCED_UP}" = "YES" ]; then
      _msg "${_STATUS} A: Running o_contrib_eight forced upgrade..."
      _satellite_bundle_redo_at "${_CORE}" o_contrib_eight
    fi
  fi
  if [ -e "${_CORE}/o_contrib_seven" ]; then
    if [ ! -d "${_CORE}/o_contrib_seven/tag1_d7es" ] \
      || [ ! -e "${_CORE}/o_contrib_seven/redis_edge" ] \
      || [ "${_O_CONTRIB_FORCED_UP}" = "YES" ]; then
      _msg "${_STATUS} A: Running o_contrib_seven forced upgrade..."
      _satellite_bundle_redo_at "${_CORE}" o_contrib_seven
    fi
  fi
  # image: a new D6 core copies its toolkit from the bundle (_shared_core)
  if [ -e "${_CORE}/o_contrib" ]; then
    if [ ! -d "${_CORE}/o_contrib/robotstxt" ] \
      || [ ! -d "${_CORE}/o_contrib/image" ] \
      || [ ! -e "${_CORE}/o_contrib/redis_edge" ] \
      || [ "${_O_CONTRIB_FORCED_UP}" = "YES" ]; then
      _msg "${_STATUS} A: Running o_contrib forced upgrade..."
      _satellite_bundle_redo_at "${_CORE}" o_contrib
    fi
  fi
  if [ -e "${_CORE}/o_contrib_backdrop" ]; then
    if [ ! -e "${_CORE}/o_contrib_backdrop/redis_backdrop" ] \
      || [ ! -d "${_CORE}/o_contrib_backdrop/webform" ] \
      || [ "${_O_CONTRIB_FORCED_UP}" = "YES" ]; then
      _msg "${_STATUS} A: Running o_contrib_backdrop forced upgrade..."
      _satellite_bundle_redo_at "${_CORE}" o_contrib_backdrop
    fi
  fi
  if _satellite_module_stale cache_backport "ver-${_CACHE_BACKPORT_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update cache_backport "${_CACHE_BACKPORT_VERSION}" root
  fi
  if [ -e "${_D}/000/modules/redis" ] || [ -L "${_D}/000/modules/redis" ]; then
    _satellite_in_modules rm -rf -- ./redis
  fi
  if _satellite_module_stale redis_edge "ver-${_REDIS_L_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_edge "${_REDIS_L_VERSION}"
  fi
  if _satellite_module_stale redis_eight "ver-${_REDIS_N_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_eight "${_REDIS_N_VERSION}"
  fi
  if _satellite_module_stale redis_compr "ver-${_REDIS_C_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_compr "${_REDIS_C_VERSION}"
  fi
  if _satellite_module_stale redis_nine_ten "ver-${_REDIS_T_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_nine_ten "${_REDIS_T_VERSION}"
  fi
  if _satellite_module_stale redis_ten_eleven "ver-${_REDIS_E_VERSION}.${_xSrl}.full.info"; then
    _satellite_shared_module_update redis_ten_eleven "${_REDIS_E_VERSION}"
  fi
  ### Drupal 12's store: only once the pin names a published copy, and only
  ### where the shelf exists.
  if [ -n "${_REDIS_W_VERSION}" ] \
    && [ -e "${_D}/000/modules/o_contrib_twelve" ]; then
    if _satellite_module_stale redis_twelve "ver-${_REDIS_W_VERSION}.${_xSrl}.full.info"; then
      _satellite_shared_module_update redis_twelve "${_REDIS_W_VERSION}"
    fi
  fi
  ### The Backdrop store is refreshed only where the bundle exists (or the
  ### support gate is on) so opted-out boxes never fetch it.
  if [ "${_BACKDROP_SUPPORT}" = "YES" ] \
    || [ -e "${_D}/000/modules/o_contrib_backdrop" ]; then
    if _satellite_module_stale redis_backdrop "ver-${_REDIS_B_VERSION}.${_xSrl}.full.info"; then
      _satellite_shared_module_update redis_backdrop "${_REDIS_B_VERSION}" root
    fi
  fi
  _satellite_in_modules _satellite_modes_walk_here 0755 0644 &> /dev/null
}

_satellite_build_shared() {
  local _st="/opt/tmp/state/.root/${_USER}/status-AegirSetupC-shared"
  local _dc=NO _acl=NO _k _p _trees="" _gone=""
  local -a _rb=()
  case "${_SAT_REBUILD}" in
    YES)
      _rb=(rebuild)
      _acl=YES
      if [ "${_STATUS}" = "INIT" ] && [ "${_O_CONTRIB_FORCED_UP}" = "YES" ]; then
        _satellite_check_fix_o_contrib
      fi
      _satellite_core_bundles_redo
      ;;
    LEFT)
      while read -r _k _p; do
        case "${_k}" in
          tree)
            [ -n "${_p}" ] && _trees="${_trees} ${_p}"
            ;;
          bundle)
            # Drupal 12's shelf is built only while its pin is set
            if [[ ! "${_p}" =~ ^/data/all/[0-9]+/o_contrib(_seven|_eight|_nine|_ten|_eleven|_twelve|_backdrop)?$ ]] \
              || [ ! -d "${_p}" ] \
              || { [ "${_p##*/}" = "o_contrib_twelve" ] && [ -z "${_REDIS_W_VERSION}" ]; }; then
              _gone="${_gone} ${_p}"
            elif [[ " ${_SAT_REDO_DONE} ${_SAT_REDO_LEFT} " != *" ${_p} "* ]]; then
              _msg "${_STATUS} A: Running ${_p} forced upgrade..."
              _satellite_bundle_redo_at "${_p%/*}" "${_p##*/}"
            fi
            ;;
          acl)
            _acl=YES
            ;;
        esac
      done <<< "${_SAT_LEFT_ITEMS}"
      # shellcheck disable=SC2206 # _trees: one store path per word
      [ -n "${_trees}" ] && _rb=(rebuild ${_trees})
      ;;
  esac
  [ "${#_rb[@]}" -gt 0 ] && _dc=YES
  _satellite_in_dcore _satellite_core_links_here "${_DRUPAL6}" "${_DRUPAL7}"
  if [ ! -e "${_D}/000/core/${_DRUPAL6}" ] \
    || [ ! -e "${_D}/000/core/${_DRUPAL7}" ]; then
    _dc=YES
  fi
  rm -f -- "${_st}-OK" "${_st}-FAIL" "${_st}-MISSED" "${_st}-DONE"
  # _SHRD_STALE: the bundles not fetched again, which no core copies from
  ( cd / && umask 022 \
    && TAR_OPTIONS="--no-same-owner --no-same-permissions" \
      _SHRD_STALE="${_SAT_REDO_LEFT}" \
      bash "${_AegirSetupC}" "${_USER}" shared "${_rb[@]}" )
  _acct_in_real_dir "${_CORE}" _satellite_lent_back_here &> /dev/null
  if [ "${_dc}" = "YES" ]; then
    _satellite_in_dcore _satellite_lent_back_here &> /dev/null
  fi
  if [ -e "${_st}-FAIL" ] || [ ! -e "${_st}-OK" ]; then
    _msg "${_STATUS} A: FATAL ERROR: AegirSetupC shared phase failed"
    _msg "${_STATUS} A: FATAL ERROR: Aborting AegirSetupA installer NOW!"
    touch "/opt/tmp/state/.root/${_USER}/status-AegirSetupA-FAIL"
    exit 1
  fi
  [ "${_SAT_REBUILD}" = "YES" ] || [ "${_SAT_REBUILD}" = "LEFT" ] || return 0
  _satellite_rebuild_record "${_st}" "${_acl}" "${_trees}" "${_gone}"
}
#
# Manage o_contrib.
_satellite_manage_o_contrib() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_manage_o_contrib"
    _debug_proc
  fi
  ### The bundles are root's real directories in ${_CORE}, made and filled
  ### from inside them: what an earlier release's pass let the account leave
  ### at a bundle name (a link, a directory of its own) is removed first, so
  ### the bundle is made again below.
  local _out _l _mine="" _gone=""
  _out="$(_acct_in_real_dir "${_CORE}" _satellite_lent_top_here)"
  while IFS= read -r _l; do
    case "${_l}" in
      "A "*) _msg "${_STATUS} A: ALRT ${_l#A }" ;;
      "B "*) _mine="${_mine:+${_mine} }${_l#B }" ;;
    esac
  done <<< "${_out}"
  if [ -n "${_mine}" ]; then
    _msg "${_STATUS} A: ALRT shared bundles not root's, fetched again: ${_mine}"
    _gone="${_gone:+${_gone} }${_mine}"
  fi
  ### Drupal 12's shelf is made once _REDIS_W_VERSION names a published
  ### copy of BOA's redis 2.x line; until then a Drupal 12 site keeps its
  ### cache in the database. An existing shelf is kept fresh regardless.
  if [ -n "${_REDIS_W_VERSION}" ] && [ ! -e "${_CORE}/o_contrib_twelve" ]; then
    _satellite_bundle_new o_contrib_twelve _satellite_download_o_contrib_twelve
  fi
  if [ ! -e "${_CORE}/o_contrib_eleven" ]; then
    _satellite_bundle_new o_contrib_eleven _satellite_download_o_contrib_eleven
  fi
  if [ ! -e "${_CORE}/o_contrib_ten" ]; then
    _satellite_bundle_new o_contrib_ten _satellite_download_o_contrib_ten
  fi
  if [ ! -e "${_CORE}/o_contrib_nine" ]; then
    _satellite_bundle_new o_contrib_nine _satellite_download_o_contrib_nine
  fi
  if [ ! -e "${_CORE}/o_contrib_eight" ]; then
    _satellite_bundle_new o_contrib_eight _satellite_download_o_contrib_eight
  fi
  if [ ! -e "${_CORE}/o_contrib_seven" ]; then
    _satellite_bundle_new o_contrib_seven _satellite_download_o_contrib_seven
  fi
  if [ ! -e "${_CORE}/o_contrib" ]; then
    _satellite_bundle_new o_contrib _satellite_download_o_contrib_six
  fi
  ### Backdrop bundle creation is support-gated; an already existing bundle
  ### is kept fresh below regardless (opt-out is never a teardown), so one
  ### removed above or gone after a build is made again whatever the gate
  ### says: other instances' Backdrop platforms link to it.
  if { [ "${_BACKDROP_SUPPORT}" = "YES" ] \
    || [[ " ${_gone} " == *" o_contrib_backdrop "* ]]; } \
    && [ ! -e "${_CORE}/o_contrib_backdrop" ]; then
    _satellite_bundle_new o_contrib_backdrop \
      _satellite_download_o_contrib_backdrop
  fi
  _satellite_mk_modules
  if [ -e "${_CORE}/o_contrib_twelve" ]; then
    rm -f ${_D}/000/modules/o_contrib_twelve
    ln -sfn ${_CORE}/o_contrib_twelve ${_D}/000/modules/o_contrib_twelve
  fi
  rm -f ${_D}/000/modules/o_contrib_eleven
  ln -sfn ${_CORE}/o_contrib_eleven ${_D}/000/modules/o_contrib_eleven
  rm -f ${_D}/000/modules/o_contrib_ten
  ln -sfn ${_CORE}/o_contrib_ten ${_D}/000/modules/o_contrib_ten
  rm -f ${_D}/000/modules/o_contrib_nine
  ln -sfn ${_CORE}/o_contrib_nine ${_D}/000/modules/o_contrib_nine
  rm -f ${_D}/000/modules/o_contrib_eight
  ln -sfn ${_CORE}/o_contrib_eight ${_D}/000/modules/o_contrib_eight
  rm -f ${_D}/000/modules/o_contrib_seven
  ln -sfn ${_CORE}/o_contrib_seven ${_D}/000/modules/o_contrib_seven
  rm -f ${_D}/000/modules/o_contrib
  ln -sfn ${_CORE}/o_contrib ${_D}/000/modules/o_contrib
  if [ -e "${_CORE}/o_contrib_backdrop" ]; then
    rm -f ${_D}/000/modules/o_contrib_backdrop
    ln -sfn ${_CORE}/o_contrib_backdrop ${_D}/000/modules/o_contrib_backdrop
  fi
  if [ "${_STATUS}" != "INIT" ]; then
    _satellite_check_fix_o_contrib
  fi
}

# The two names given swapped in one rename (renameat2 with
# RENAME_EXCHANGE, its number read from perl's syscall.ph): exit 0 only
# when they were. One text wherever it is defined (satellite.sh.inc, which
# AegirSetupB.sh.txt and AegirSetupC.sh.txt source, master.sh.inc and
# BOA.sh.txt).
# shellcheck disable=SC2016
_SAT_SWAP_PL='my ($a, $b) = @ARGV; my $n = eval { require "syscall.ph"; &SYS_renameat2 }; exit 1 unless defined $n && $n =~ /^[0-9]+$/; exit(syscall($n + 0, -100, $a, -100, $b, 2) == 0 ? 0 : 1)'


_satellite_hot_sauce_check() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_hot_sauce_check"
    _debug_proc
  fi
  _mNewC="Shared platforms code v.${_ALL_DISTRO} (new) will be created"
  _mLstC="Shared platforms code v.${_LAST_ALL} will be used"
  if [ "${_HOT_SAUCE}" = "NO" ]; then
    _CORE="${_D}/${_LAST_ALL}"
    _THIS_CORE="${_LAST_ALL}"
    if [ "${_USE_CURRENT}" = "YES" ] \
      && [ -e "${_D}/000/core-v-${_SMALLCORE6_V}.txt" ] \
      && [ -e "${_D}/000/core-v-${_SMALLCORE7_V}.txt" ]; then
      _msg "${_STATUS} A: ${_mLstC}"
    elif [ "${_USE_CURRENT}" = "NO" ] \
      || [ ! -e "${_D}/000/core-v-${_SMALLCORE6_V}.txt" ] \
      || [ ! -e "${_D}/000/core-v-${_SMALLCORE7_V}.txt" ]; then
      _CORE="${_D}/${_ALL_DISTRO}"
      _THIS_CORE="${_ALL_DISTRO}"
      _msg "${_STATUS} A: ${_mNewC}"
      sed -i "s/^_USE_CURRENT=.*/_USE_CURRENT=NO/g" ${_vBs}/${_filIncO}
      wait
    else
      _msg "${_STATUS} A: ${_mLstC}"
    fi
  else
    _CORE="${_D}/${_ALL_DISTRO}"
    _THIS_CORE="${_ALL_DISTRO}"
    _msg "${_STATUS} A: ${_mNewC}"
  fi
}

# A same-named group is HELD when another identity owns it: a listed member
# or a user whose primary group it is, the account's own identities excepted
# (their primary group IS the account's group once adopted or converted).
# Shared by the useradd site (AegirSetupA, a child process) and the launcher's
# post hook, which cannot pass a variable between them.
_instance_group_held() {
  local _g="$1" _gid _m
  getent group "${_g}" > /dev/null 2>&1 || return 1
  _m=$(getent group "${_g}" | cut -d: -f4 | tr ',' '\n' | grep -v -E "^${_g}(\.|$)")
  [ -n "${_m}" ] && return 0
  _gid=$(getent group "${_g}" | cut -d: -f3)
  getent passwd | awk -F: -v g="${_gid}" -v u="${_g}" \
    '$4 == g && $1 != u && index($1, u ".") != 1 { f=1 } END { exit !f }'
}

# Each directory and regular file named (find -execdir, or in a pinned
# directory) made root's, with the mode $1 for a directory (its set-ID bits
# kept, as chmod 0755 keeps them) and $2 for a file, except xmass's two
# records, which xmass writes 0600, and the account number records, which
# their writers make root's alone (_acct_gone_write): the folder acct-uids
# 0711 and every file in it 0600. An entry is checked by lstat before it is
# opened, so a FIFO or a device is never opened, and is changed through its
# own handle, never through a link. A hard-linked file is taken back too:
# /data/conf is never an account's, so a file an account linked there is
# made root's, as chown -R root:root made it.
_CONF_ROOT_PL='use Fcntl;
use Cwd;
my ($dm, $fm) = (oct(shift @ARGV), oct(shift @ARGV));
my $rec = ((getcwd() // q()) =~ m{/acct-uids\z});
for my $f (@ARGV) {
  my @l = lstat($f);
  next unless @l && (-d _ || -f _);
  sysopen(my $h, $f, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  if (@s && $s[0] == $l[0] && $s[1] == $l[1]) {
    if (-d _) {
      chown(0, 0, $h);
      chmod(($f =~ m{(^|/)acct-uids\z} ? 0711 : $dm) | ($s[2] & 06000), $h);
    } elsif (-f _) {
      chown(0, 0, $h);
      chmod($rec || $f =~ m{(^|/)xmass_(state|solr_used)\.cnf(\.tmp\.\d+)?$} ? 0600 : $fm, $h);
    }
  }
  close($h);
}'
# /data/conf (the current, pinned directory) and everything below it made
# root's (_CONF_ROOT_PL): directories 0755, files 0644 (the records it
# names kept root's alone), the top 0711. Every
# site on the box loads its global includes from here and nothing an account
# runs writes here, so it is never handed to an account.
_satellite_conf_root_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  perl -e "${_CONF_ROOT_PL}" 0755 0644 .
  find . -mindepth 1 \( -type d -o -type f \) \
    -execdir perl -e "${_CONF_ROOT_PL}" 0755 0644 {} +
  chmod 0711 .
)
_satellite_add_user_dirs() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_add_user_dirs"
    _debug_proc
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Creating directories with correct permissions"
  fi
  mkdir -p /data/u
  mkdir -p /data/disk
  mkdir -p /data/conf
  chown root:root /data &> /dev/null
  chown root:root /data/disk &> /dev/null
  if [ ! -d "${_ROOT}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} A: Adding user..."
    fi
    find /etc/[a-z]*\.lock -maxdepth 1 -type f -exec rm -f {} \; &> /dev/null
    # Born into a private primary group named after the account (the
    # per-instance group model, see instgrp): everything the account's
    # identities create from here on is group-owned by the account alone,
    # never by the box-wide 'users'. 'users' stays SUPPLEMENTARY on the
    # identity -- it is the binary execute ACL (root:users 0750), not a data
    # group. A same-named group left behind by an earlier purge is adopted
    # only while nobody holds it. _INSTANCE_GROUP=NO in the cnf keeps the
    # box-wide primary group. Born converted only when the box is ready for
    # it -- the tool present and every fetched root-run writer group-aware,
    # the gate the upgrade arm's convert enforces: a pre-compat websh would
    # lock the newborn out of its shell, an old nightly worker would
    # re-flatten its tree. Otherwise it is born on the box-wide group and
    # the next upgrade converts it.
    _ACCG="${_USRG}"
    if [ "${_INSTANCE_GROUP}" != "NO" ]; then
      if [ -x "/opt/local/bin/instgrp" ] \
        && bash /opt/local/bin/instgrp check > /dev/null 2>&1; then
        if ! getent group "${_USER}" > /dev/null 2>&1; then
          addgroup --system "${_USER}" &> /dev/null
        fi
        if getent group "${_USER}" > /dev/null 2>&1 \
          && ! _instance_group_held "${_USER}"; then
          _ACCG="${_USER}"
        else
          _msg "NOTE: group ${_USER} exists and is held by someone else; ${_USER} is born on the box-wide group"
        fi
      else
        _msg "NOTE: instgrp absent or the box not ready for the per-instance group (instgrp check); ${_USER} is born on the box-wide group, the next upgrade converts it"
      fi
    fi
    # an earlier account of this name left its records: not this one's
    _acct_gone_retire "${_USER}" \
      || _msg "${_STATUS} A: WARN: the records an earlier ${_USER} left in /data/conf/acct-uids could not be retired"
    _acct_new_identity low "${_USER}" \
      adduser --system --home ${_ROOT} --ingroup ${_ACCG} ${_USER} &> /dev/null
    if ! id -u "${_USER}" > /dev/null 2>&1; then
      _msg "${_STATUS} A: FATAL ERROR: ${_USER} was not made: no system uid free of other accounts' (see /var/log/boa/manage_ltd.incident.log)"
      _msg "${_STATUS} A: FATAL ERROR: Aborting AegirSetupA installer NOW!"
      touch "/opt/tmp/state/.root/${_USER}/status-AegirSetupA-FAIL"
      exit 1
    fi
    adduser ${_USER} ${_USRG} &> /dev/null
    adduser ${_USER} ${_WEBG} &> /dev/null
    _ACCG=$(_acct_group "${_USER}")
  fi
  # No blanket chown of the scratch root here. It used to hand the whole tree
  # to this user -- including the build tree root sources on its next pass, and
  # every scratch file the next root writer reopens -- while only the top inode
  # was ever handed back, so root was left opening files it did not own inside
  # a sticky directory. The children need nothing outside their own paths.
  # /data/conf is box-wide and stays root's for the whole run: every site on
  # the box loads its global includes from it, and nothing run as the account
  # writes there. A run of an earlier release handed it to the account, and
  # one that stopped before its cleanup left it so: it is taken back here,
  # before anything runs as the account (_satellite_conf_root_here).
  _acct_in_real_dir /data/conf _satellite_conf_root_here &> /dev/null
  # The shared store the same way, whatever _HM_ONLY says, before anything
  # in this pass uses it: a link an earlier release let the account leave at
  # the store or 000 is removed; a link of root's at the store is used only
  # when it leads to /data/disk/all through root's own links and
  # directories, and /data/disk/all is taken back when it is not root's
  # alone; any other link of root's there stops the pass
  # (_satellite_store_dirs_back).
  _satellite_store_dirs_back
  # On a fresh install the per-child includes are materialised before
  # this user exists, so ownership must be re-asserted here or the su'd
  # children cannot read their 0600 copies
  for _hndChd in AegirSetupB AegirSetupC; do
    if [ -e "${_vBs}/${_filIncO}.${_USER}.${_hndChd}" ]; then
      chown ${_USER}:${_USRG} \
        ${_vBs}/${_filIncO}.${_USER}.${_hndChd} &> /dev/null
      chmod 0600 ${_vBs}/${_filIncO}.${_USER}.${_hndChd}
    fi
  done
}

_satellite_prepare_child_scripts() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_prepare_child_scripts"
    _debug_proc
  fi
  chmod 0711 ${_ROOT}
  cd ${_ROOT}
  _AegirSetupB="${_bldPth}/aegir/scripts/AegirSetupB.sh.txt"
  _AegirSetupC="${_bldPth}/aegir/scripts/AegirSetupC.sh.txt"
  # Ownership follows the writer: root owns the state root, and each child gets
  # exactly one directory of its own to signal in, so nothing a child writes
  # lands anywhere a later root writer will reopen.
  mkdir -p /opt/tmp/state/${_USER} &> /dev/null
  chown root:root /opt/tmp/state &> /dev/null
  chmod 0755 /opt/tmp/state &> /dev/null
  chown ${_USER}:${_USRG} /opt/tmp/state/${_USER} &> /dev/null
  chmod 0700 /opt/tmp/state/${_USER} &> /dev/null
  # Root's own markers (AegirSetupA OK/FAIL) live in a root-owned tree: a
  # tenant-planted symlink in the user-owned dir above must never be followed
  # by root's touch. Same name layout, one level down under .root.
  mkdir -p /opt/tmp/state/.root/${_USER} &> /dev/null
  chown root:root /opt/tmp/state/.root /opt/tmp/state/.root/${_USER} &> /dev/null
  chmod 0755 /opt/tmp/state/.root &> /dev/null
  chmod 0700 /opt/tmp/state/.root/${_USER} &> /dev/null
  # No chown into the build tree: the children are started as
  # `su - <user> -c "/bin/bash <script>"`, so they need read and nothing more,
  # and the tree is left 0755 for exactly that. Handing these two files to the
  # satellite user was only ever a workaround for their 0700 mode, and it put
  # user-writable files on a path root sources.
}

#
# The instance user of an account switched to the database broker (root's
# control file /data/conf/<oN>_db_broker.txt): 0 when handled here, 1 when
# the account is not switched and the pass grants as before. Only an account
# on this box's own database server, not through ProxySQL, can be switched:
# a control file of any other is named and left alone. The broker makes the
# user again on the rows the control file lists, with the password in
# _ESC_PASS, and gives back its grant on each of the account's databases;
# nothing is granted on all databases. A control file the broker finds not
# valid leaves the account on the direct path, as provision reads it, so the
# pass grants as before. Any other failure grants nothing: the new password
# goes on the user's rows as they are, so the logins the aliases are about
# to name keep working, and the failure is named.
_satellite_db_broker_rekey() {
  local _f="/data/conf/${_USER}_db_broker.txt" _out _rc _l
  [ -e "${_f}" ] || [ -L "${_f}" ] || return 1
  case "${_THIS_DB_HOST}" in
    localhost|127.0.0.1|FQDN) ;;
    *)
      _msg "ALRT: ${_f} ignored: the database broker does not serve ${_USER}'s database host mode ${_THIS_DB_HOST}"
      return 1
      ;;
  esac
  if [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
    _msg "ALRT: ${_f} ignored: ${_USER} goes through ProxySQL"
    return 1
  fi
  if [ -x "/usr/local/bin/boa-dbctl" ]; then
    _out=$(printf '%s\n' "${_ESC_PASS}" \
      | /usr/local/bin/boa-dbctl rekey --account "${_USER}" 2>&1)
    _rc=$?
    # Every alert of the broker's answer, a renewal that went through
    # included (one that kept its rows because their stored objects could
    # not be read says so only here)
    while IFS= read -r _l; do
      case "${_l}" in
        "ALRT: "*) _msg "ALRT: database broker: ${_l#ALRT: }" ;;
      esac
    done <<< "${_out}"
    if [ "${_rc}" = "0" ]; then
      [ "${_DEBUG_MODE}" = "YES" ] && _msg "INFO: ${_out##*$'\n'}"
      return 0
    fi
    if [ "${_rc}" = "8" ]; then
      _msg "ALRT: ${_f} is not valid: ${_USER}'s tasks take the direct path, granted as before"
      return 1
    fi
    _msg "ALRT: the database broker did not renew ${_USER}'s instance user: ${_out##*$'\n'}"
  else
    _msg "ALRT: ${_USER} is switched to the database broker, which is not installed here"
  fi
  _msg "ALRT: ${_USER}'s instance user keeps its rights and takes the new password only"
  mysql --force --silent -u root -h"${_SQL_CONNECT}" -P"${_THIS_DB_PORT}" --protocol=tcp -u root mysql<<EOFMYSQL &> /dev/null
ALTER USER IF EXISTS '${_USE_DB_USER}'@'localhost' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER IF EXISTS '${_USE_DB_USER}'@'127.0.0.1' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER IF EXISTS '${_USE_DB_USER}'@'%' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER IF EXISTS '${_USE_DB_USER}'@'${_USE_AEGIR_HOST}' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER IF EXISTS '${_USE_DB_USER}'@'${_USE_RESOLVEIP}' IDENTIFIED BY '${_ESC_PASS}';
EOFMYSQL
  return 0
}

#
# A new account switched to the database broker at the end of its first
# pass, where the box says so: _DB_BROKER_BORN_SCOPED=YES in
# /root/.barracuda.cnf (off unless set). Never for an account whose cnf
# says _DB_BROKER_ARM=NO or _DB_BROKER_BORN=NO, read as the pass's own step
# reads them (a migration tool puts the second there before it installs a
# moved account: such an account takes its state from its source), nor on
# a replication standby or a box being prepared as one. The broker's own
# checks decide, unforced; a refusal leaves the account on the direct path,
# as every account is without the switch, and says why. A switch that
# stopped part way (scope-failed) has each ALRT line of the broker's answer
# relayed first, bounded and filtered as a pass's own call relays them
# (_satellite_db_broker_call): the broker logs none of them, and one may say
# what an operator must run. An account the broker does not serve (skipped)
# is said in one INFO line. On a box armed for the broker
# (_satellite_if_db_broker) the box settles first, so the new account's
# switch finds a settled box.
_satellite_db_broker_born() {
  local _out _k _l _na=0
  [ "${_STATUS}" = "INIT" ] || return 0
  grep -qE "^_DB_BROKER_BORN_SCOPED=[\"']?YES[\"']?[[:space:]]*$" \
    /root/.barracuda.cnf 2> /dev/null || return 0
  for _k in _DB_BROKER_ARM _DB_BROKER_BORN; do
    if [[ "$(_satellite_db_broker_cnf_last "/root/.${_USER}.octopus.cnf" "${_k}")" == "NO" ]]; then
      _msg "INFO: ${_USER} stays on the direct database path (${_k}=NO)"
      return 0
    fi
  done
  if [ -e "/root/.standby.cnf" ] || [ -e "/root/.standby.prep.cnf" ]; then
    _msg "INFO: ${_USER} is not switched to the database broker on a standby"
    return 0
  fi
  if [ ! -x "/usr/local/bin/boa-dbctl" ]; then
    _msg "ALRT: ${_USER} is not switched to the database broker: it is not installed here"
    return 0
  fi
  if [[ "$(_satellite_db_broker_cnf_last "/root/.barracuda.cnf" _DB_BROKER_ARM)" == "YES" ]]; then
    _satellite_db_broker_call baseline settle
  fi
  if _out=$(/usr/local/bin/boa-dbctl scope "${_USER}" on --born 2>&1 < /dev/null); then
    if [[ "${_out##*$'\n'}" == "OK scope on ${_USER} skipped "* ]]; then
      _msg "INFO: ${_USER} stays on the direct database path: ${_out##*$'\n'}"
    else
      _msg "INFO: ${_USER} switched to the database broker: ${_out##*$'\n'}"
    fi
  elif [[ "${_out##*$'\n'}" == "ERR 7 not-released"* ]]; then
    _msg "NOTE: ${_USER} stays on the direct database path: tenant isolation is switched on by a later release"
  else
    if [[ "${_out##*$'\n'}" == "ERR 7 scope-failed "* ]]; then
      while IFS= read -r _l; do
        case "${_l}" in
          "ALRT: "*)
            [[ "${_na}" -lt 20 ]] || continue
            _na=$(( _na + 1 ))
            _l=$(printf '%s' "${_l#ALRT: }" | LC_ALL=C tr -cd ' -~' | cut -c1-512)
            _msg "ALRT: database broker: ${_l//OOPS:/OOPS }"
            ;;
        esac
      done <<< "${_out}"
    fi
    _msg "ALRT: ${_USER} is not switched to the database broker: ${_out##*$'\n'}"
    _msg "ALRT: boa-dbctl scope ${_USER} plan says why"
  fi
  return 0
}

#
# A migration tool's _DB_BROKER_BORN=NO that a release before the seed's
# note left in a moved account's cnf: that tool never took its line back,
# so the account was kept out for good. A create of this release notes its
# line beside the cnf (/root/.<oN>.dbctl-seed.txt), and only a merge of the
# source's settings that succeeded takes it back (xoct's create and live
# transfer, each live xmass pass): a line a note names, in any word, is
# never taken back here, so a create whose merge failed keeps its account
# out until one succeeds, and an operator's line stays. A line with no note
# a day after the account's create is taken back here, the exact line only,
# on an upgrade pass (never an install's: no create marker is the new
# account's own yet), where the account carries the create marker
# (/root/.<oN>.migration-create.txt, a regular file of root's, not a link,
# older than a day, read without following a link, its first 64 KiB) and
# the marker names the account as it is now: its uid, and the inode and
# birth time of /data/disk/<oN>, both numbers, as xoct's owner gate reads
# them (a marker left from an earlier account of the name is not trusted).
# The cnf is replaced by a copy this run makes beside it, read as text (a
# crash can zero-fill a cnf's tail), renamed over it with its mode kept:
# only where that copy is a regular file holding exactly the cnf's lines
# but the ones taken, and the cnf is still the file it was read from (its
# inode and size as read); otherwise, and where the rename is refused (an
# immutable or append-only cnf), nothing changes and a NOTE says so: the
# line stays and the next pass tries again. One INFO line names the
# migration. An operator's
# _DB_BROKER_ARM=NO, which nothing takes back, keeps the account out.
_satellite_db_broker_born_leftover() {
  local _c="/root/.${_USER}.octopus.cnf" _m="/root/.${_USER}.migration-create.txt"
  local _n="/root/.${_USER}.dbctl-seed.txt" _t _mk _mu _mi _mh _mo _nu _ni _was _all _k _rc
  [[ "${_STATUS}" != "INIT" ]] || return 0
  [[ -n "$(find "${_m}" -maxdepth 0 -type f -user root -mmin +1440 2> /dev/null)" ]] || return 0
  [[ ! -e "${_n}" && ! -L "${_n}" ]] || return 0
  # a regular file, or a link to one, is read; nothing else is (a FIFO would
  # hold the pass)
  [[ -f "${_c}" ]] || return 0
  grep -aqx "_DB_BROKER_BORN=NO" "${_c}" 2> /dev/null || return 0
  _mk=$(timeout 10 dd if="${_m}" iflag=nofollow,nonblock,fullblock bs=65536 count=1 status=none 2> /dev/null)
  _mu=$(printf '%s\n' "${_mk}" | grep -a -m1 '^_MIG_CREATE_TGT_UID=' | cut -d= -f2-)
  _mi=$(printf '%s\n' "${_mk}" | grep -a -m1 '^_MIG_CREATE_TGT_INODE=' | cut -d= -f2-)
  _nu=$(id -u "${_USER}" 2> /dev/null)
  _ni=$(stat -c %i:%W "/data/disk/${_USER}" 2> /dev/null)
  [[ "${_nu}" =~ ^[0-9]+$ && "${_mu}" == "${_nu}" ]] || return 0
  [[ "${_ni}" =~ ^[0-9]+:[0-9]+$ && "${_mi}" == "${_ni}" ]] || return 0
  # never taken back through a link, as the NUL heal and instgrp take only a
  # regular file: the rename would replace the link with a file, and the
  # inode and size check would read the link itself
  if [[ -L "${_c}" ]]; then
    _msg "NOTE: database broker: _DB_BROKER_BORN=NO could not be taken back from ${_c}: it is a link, never written through; the line stays while it is one"
    return 0
  fi
  _t="${_c}.dbseed.$$"
  rm -f -- "${_t}"
  _was=$(stat -c %i:%s "${_c}" 2> /dev/null)
  _all=$(grep -ac '' "${_c}" 2> /dev/null)
  _k=$(grep -acx "_DB_BROKER_BORN=NO" "${_c}" 2> /dev/null)
  { grep -avx "_DB_BROKER_BORN=NO" "${_c}" > "${_t}"; } 2> /dev/null
  _rc=$?
  if [[ "${_rc}" -le 1 && -f "${_t}" && ! -L "${_t}" ]] \
    && [[ "${_all}" =~ ^[0-9]+$ && "${_k}" =~ ^[0-9]+$ && -n "${_was}" ]] \
    && [[ "$(grep -ac '' "${_t}" 2> /dev/null)" == "$(( _all - _k ))" ]] \
    && [[ "$(stat -c %i:%s "${_c}" 2> /dev/null)" == "${_was}" ]]; then
    if ! { chmod --reference="${_c}" -- "${_t}" && mv -f -- "${_t}" "${_c}"; } 2> /dev/null; then
      # a rename refused leaves the cnf as it was, so the line stays as when
      # the checks fail
      rm -f -- "${_t}"
      _msg "NOTE: database broker: _DB_BROKER_BORN=NO could not be taken back from ${_c}: it stays, and the next pass tries again"
      return 0
    fi
    _mh=$(printf '%s\n' "${_mk}" | grep -a -m1 '^_MIG_CREATE_SRC_HOST=' | cut -d= -f2-)
    _mo=$(printf '%s\n' "${_mk}" | grep -a -m1 '^_MIG_CREATE_SRC_OCT=' | cut -d= -f2-)
    [[ "${_mh}" =~ ^[a-z0-9.-]+$ && "${_mo}" =~ ^[a-z0-9._-]+$ ]] || { _mh="?"; _mo="?"; }
    _msg "INFO: database broker: _DB_BROKER_BORN=NO taken back from ${_c}: the line of a migration of ${_mo} from ${_mh}, left a day after the account's create"
  else
    rm -f -- "${_t}"
    _msg "NOTE: database broker: _DB_BROKER_BORN=NO could not be taken back from ${_c}: it stays, and the next pass tries again"
  fi
  return 0
}

#
# The database broker on a box armed for it, at the end of every INIT and
# UPGRADE pass: the last _DB_BROKER_ARM line of /root/.barracuda.cnf says
# YES (anything else, no line included, does not arm the box). The box
# settles what it can name by itself, then the pass's own switch is asked
# for the account, unforced: one already switched is left as it is. Never
# for an account whose cnf says _DB_BROKER_ARM=NO or _DB_BROKER_BORN=NO, the
# last assignment counting (a migration tool puts the second there before it
# installs a moved account: such an account takes its state from its
# source; one a release before the seed's note left is taken back first, a
# day after its create, and a take-back whose write failed switches
# nothing), nor on a replication standby or a box being prepared as one.
# The broker's own checks decide; a call it refuses is a NOTE and the pass
# goes on. The switch runs only under a pass launcher, which keeps
# /run/boa_wait.pid and with it every task dispatcher off.
_satellite_if_db_broker() {
  local _k
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_db_broker $1"
    _debug_proc
  fi
  [[ "$1" == "post" ]] || return 0
  case "${_STATUS}" in
    INIT|UPGRADE) ;;
    *) return 0 ;;
  esac
  [[ "$(_satellite_db_broker_cnf_last "/root/.barracuda.cnf" _DB_BROKER_ARM)" == "YES" ]] \
    || return 0
  if [[ ! -e "/root/.standby.cnf" && ! -e "/root/.standby.prep.cnf" ]]; then
    _satellite_db_broker_born_leftover || return 0
  fi
  for _k in _DB_BROKER_ARM _DB_BROKER_BORN; do
    if [[ "$(_satellite_db_broker_cnf_last "/root/.${_USER}.octopus.cnf" "${_k}")" == "NO" ]]; then
      _msg "INFO: ${_USER} is kept out of the database broker (${_k}=NO)"
      return 0
    fi
  done
  if [[ -e "/root/.standby.cnf" || -e "/root/.standby.prep.cnf" ]]; then
    _msg "INFO: ${_USER} is not switched to the database broker on a standby"
    return 0
  fi
  if [[ ! -x "/usr/local/bin/boa-dbctl" ]]; then
    _msg "NOTE: database broker: not installed here, _DB_BROKER_ARM=YES arms nothing"
    return 0
  fi
  _satellite_db_broker_call baseline settle
  _satellite_db_broker_call scope "${_USER}" on --pass
  return 0
}

#
# In the current (pinned) account home: each backup of the account's
# password file that holds exactly $1 (compared here, never printed) is
# removed with its PHP twin, and the count of them is printed. Only regular
# files of a single link, read as _acct_read_here reads: the account owns
# the home and can put any name there.
_satellite_root_pass_backups_drop_here() {
  local _f _n=0
  for _f in "./.${_USER}.pass.txt-pre-"*; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    [ "$(stat -c %h -- "${_f}" 2> /dev/null)" = "1" ] || continue
    [ "$(_acct_read_here "${_f#./}" | tr -d '\n')" = "${1}" ] || continue
    rm -f -- "${_f}" \
      "./.${_USER}.pass.php-pre-${_f#"./.${_USER}.pass.txt-pre-"}" 2> /dev/null
    _n=$(( _n + 1 ))
  done
  echo "${_n}"
}

#
# Status 0 when the account's database is on a remote server: any host but
# the four words that keep it on this box. The box's own address, or its
# name spelled out, counts as remote, as in every step below.
_satellite_db_remote() {
  case "${_THIS_DB_HOST}" in
    localhost|127.0.0.1|PROXYSQL|FQDN) return 1 ;;
  esac
  return 0
}

#
# Status 0 when the account's databases are on another server than this
# box's own: a remote host, and not the box's own address, which reaches
# this box's own server. No password step drops, makes again or renews a
# login there: the account logs in with the login its server alias names,
# the shared aegir_root its install left or, once switched (syncpass
# remote), a login of its own that syncpass renews by its record.
_satellite_db_head_remote() {
  _satellite_db_remote && [ "${_THIS_DB_HOST}" != "${_MY_OWNIP}" ]
}

#
# A switched account's own password on its remote database server: the one
# its recorded server alias holds, decoded. The record is root's
# /root/.<oN>.remote-db.txt, a regular file of a single link, 0600, naming
# the alias; the alias is read bounded in the real .drush, never through a
# link. Status 1 when the account is not switched or either cannot be read.
_satellite_remote_own_pass() {
  local _r="/root/.${_USER}.remote-db.txt" _a _e _v
  [ -f "${_r}" ] && [ ! -L "${_r}" ] || return 1
  [ "$(stat -c '%u|%h|%a' -- "${_r}" 2> /dev/null)" = "0|1|600" ] || return 1
  _a=$(grep -m 1 '^alias=' "${_r}" 2> /dev/null | cut -d= -f2-)
  [[ "${_a}" =~ ^server_[A-Za-z0-9._-]+\.alias\.drushrc\.php$ ]] || return 1
  _e=$(_acct_read_in "${_ROOT}/.drush" "${_a}" \
    | sed -n "s#.*'master_db' *=> *'mysql://${_USER}:\([^@']*\)@.*#\1#p" | head -n 1)
  [ -n "${_e}" ] || return 1
  _v="${_e//+/ }"
  printf '%b' "${_v//%/\\x}"
}

#
# The root password in an account's password file. An account in the box's
# own name mode (_THIS_DB_HOST=FQDN) once reached the password step with the
# name already resolved, taken for a remote server, and a remote account was
# given that password on purpose, though nothing reads the file once its
# panel is installed. A file that still holds exactly that password
# (compared here, never printed) is removed with its PHP twin, never kept or
# moved to a backup: the step's own random password replaces both. Upgrades
# of those years moved such a file to a backup: one that still holds it goes
# too. Status 0 when the password file was removed.
_satellite_root_pass_leftover_drop() {
  local _r _p _n _st=1
  if ! _satellite_db_remote && [ "${_THIS_DB_HOST}" != "FQDN" ]; then
    return 1
  fi
  _r=$(cat /root/.my.pass.txt 2> /dev/null | tr -d '\n')
  [ -n "${_r}" ] || return 1
  _p=$(_acct_read_in "${_ROOT}" ".${_USER}.pass.txt" | tr -d '\n')
  if [ "${_p}" = "${_r}" ]; then
    _acct_in_real_dir "${_ROOT}" rm -f -- "./.${_USER}.pass.txt" "./.${_USER}.pass.php"
    _st=0
  fi
  _n=$(_acct_in_real_dir "${_ROOT}" _satellite_root_pass_backups_drop_here "${_r}")
  [[ "${_n}" =~ ^[1-9][0-9]*$ ]] || _n=0
  if _satellite_db_remote; then
    if [ "${_st}" = "0" ] || [ "${_n}" != "0" ]; then
      _msg "NOTE: ${_USER}: its database password file held the root password, replaced by a new random one (backups removed: ${_n})"
    fi
    return "${_st}"
  fi
  if [ "${_st}" = "0" ]; then
    _msg "ALRT: ${_USER}: its database password file held the root password, replaced by a new random one"
  fi
  if [ "${_n}" != "0" ]; then
    _msg "ALRT: ${_USER}: backups of its database password file that held the root password removed: ${_n}"
  fi
  return "${_st}"
}

#
# The account's two password files, put in the account root (the instance
# user's) as fresh 0600 files handed to that user, never written, handed
# over or given a mode through a link put at the name: $1 in .oN.pass.txt.
_satellite_pass_txt_put() {
  echo "${1}" | _acct_in_real_dir "${_ROOT}" _satellite_put_stdin_here \
    ".${_USER}.pass.txt" 0600 "${_USER}:${_ACCG:-users}"
}

#
# $1 in .oN.pass.php, put as above.
# The install path resolves the mode before it writes this file (FQDN
# becomes the box's own name, PROXYSQL the local proxy address); this path
# kept the raw literal, so after the first upgrade the file named a host
# nothing can connect to. _THIS_DB_HOST itself stays as it is: the steps
# after this one still branch on the literal.
_satellite_pass_php_put() {
  _OCT_DB_HOST_W="${_THIS_DB_HOST}"
  if [ "${_THIS_DB_HOST}" = "FQDN" ]; then
    _OCT_DB_HOST_W="${_hName}"
  elif [ "${_THIS_DB_HOST}" = "PROXYSQL" ]; then
    _OCT_DB_HOST_W=127.0.0.1
  fi
  { echo "<?php"
    echo "\$oct_db_user = \"${_USER}\";"
    echo "\$oct_db_pass = \"${1}\";"
    echo "\$oct_db_host = \"${_OCT_DB_HOST_W}\";"
    echo "\$oct_db_port = \"${_THIS_DB_PORT}\";"
    echo "\$oct_db_dirs = \"/data/disk/${_USER}/backups\";"
  } | _acct_in_real_dir "${_ROOT}" _satellite_put_stdin_here \
    ".${_USER}.pass.php" 0600 "${_USER}:${_ACCG:-users}"
}

_satellite_init_pass_back() {
  [ "${_SAT_INIT_PASS_LENT}" = "YES" ] || return 0
  if [ -z "${_ESC_PASS}" ] || ! _satellite_pass_php_put "${_ESC_PASS}" \
    || ! _satellite_pass_txt_put "${_ESC_PASS}"; then
    _acct_in_real_dir "${_ROOT}" rm -f -- "./.${_USER}.pass.php" "./.${_USER}.pass.txt"
    _msg "ALRT: ${_USER}: its database password files could not be written and were removed, the next upgrade makes new ones"
  fi
  _SAT_INIT_PASS_LENT=NO
  trap - EXIT
}
_satellite_init_pass_back_on_exit() {
  trap '' HUP INT TERM PIPE
  _satellite_init_pass_back
}

#
# The install of a remote account's panel (AegirSetupB) logs in to its
# database server as aegir_root, the login all accounts there share. It runs
# as the account, which can read nothing of root's and takes its password
# from .oN.pass.txt alone, so that password is lent to the file for the one
# run and the random one the password step made is put back in both files
# (B writes the PHP one itself) right after it, whatever its end, and by the
# EXIT trap when this run is ended meanwhile by a signal it can answer. One
# killed outright leaves it there with the account half made, which no
# upgrade reaches: the octopus launcher's next pass removes both files. The
# PHP file goes first: cut off between the two, the other one still says so.
#
# What syncpass says of the account's remote database login, in the log.
_satellite_rdb_relay() {
  local _l
  while IFS= read -r _l; do
    case "${_l}" in
      INFO:*|NOTE:*|ALRT:*|ERROR:*) _msg "${_STATUS} A: ${_l}" ;;
    esac
  done <<< "${1}"
}

#
# A new account whose databases are on a remote server where root from this
# web head can manage users is born switched: syncpass, the one tool that
# changes anything there, makes and proves a login of the account's own at
# this web head's address and puts its password in the account's password
# files (syncpass remote <oN> born); the panel is then installed on it, and
# root's password never enters the account's files. _SAT_RDB_BORN=YES then.
# Where root from here cannot manage users there, the account keeps the
# shared aegir_root login (R2's lend) and the log says so; any other refusal
# is said as syncpass says it, with the same fallback. A syncpass that does
# not know the verb answers with its usage: the shared login, as before.
_satellite_init_own_login() {
  local _out _rc
  _SAT_RDB_BORN=NO
  _satellite_db_head_remote || return 0
  _out=$(syncpass remote "${_USER}" born 2>&1)
  _rc=$?
  _satellite_rdb_relay "${_out}"
  if [ "${_rc}" = "0" ]; then
    _SAT_RDB_BORN=YES
  elif [ "${_rc}" = "2" ]; then
    _msg "${_STATUS} A: ALRT: ${_THIS_DB_HOST} does not let root from this web head manage users; ${_USER} uses the shared aegir_root credential"
  fi
}

#
# After the panel's install of an account born switched: syncpass records
# the switch when the install ended, or drops the login it made when not.
_satellite_init_own_login_end() {
  local _how=fail _out
  [ "${_SAT_RDB_BORN}" = "YES" ] || return 0
  if [ -e "/opt/tmp/state/${_USER}/status-AegirSetupB-OK" ] \
    && [ ! -e "/opt/tmp/state/${_USER}/status-AegirSetupB-FAIL" ]; then
    _how=ok
  fi
  _out=$(syncpass remote "${_USER}" born-end "${_how}" 2>&1)
  _satellite_rdb_relay "${_out}"
}

_satellite_init_pass_lend() {
  local _r
  _satellite_db_remote || return 0
  _r=$(cat /root/.my.pass.txt 2> /dev/null | tr -d '\n')
  if [ -z "${_r}" ]; then
    _msg "ALRT: /root/.my.pass.txt not found or empty; remote DB mode has no database password for the install of ${_USER}"
    return 0
  fi
  _SAT_INIT_PASS_LENT=YES
  trap _satellite_init_pass_back_on_exit EXIT
  _satellite_pass_txt_put "${_r}" \
    || _msg "ALRT: the database password for the install of ${_USER} could not be written"
}
#
# Generate provision backend db_passwd.
_provision_backend_dbpass_generate() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _provision_backend_dbpass_generate"
    _debug_proc
  fi
  if [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
    _SQL_CONNECT=127.0.0.1
    _THIS_DB_PORT=6033
  else
    _THIS_DB_PORT=3306
  fi
  _ESC_PASS=""
  _LEN_PASS=0
  if [ "${_STRONG_PASSWORDS}" = "YES" ]; then
    _PWD_CHARS=64
  elif [ "${_STRONG_PASSWORDS}" = "NO" ]; then
    _PWD_CHARS=32
  else
    _STRONG_PASSWORDS=${_STRONG_PASSWORDS//[^0-9]/}
    if [ ! -z "${_STRONG_PASSWORDS}" ] \
      && [ "${_STRONG_PASSWORDS}" -gt 32 ]; then
      _PWD_CHARS="${_STRONG_PASSWORDS}"
    else
      _PWD_CHARS=32
    fi
    if [ ! -z "${_PWD_CHARS}" ] && [ "${_PWD_CHARS}" -gt 128 ]; then
      _PWD_CHARS=128
    fi
  fi
  if [ "${_STRONG_PASSWORDS}" = "YES" ] \
    || [ "${_PWD_CHARS}" -gt 32 ]; then
    if [ -e "/root/.my.cluster_root_pwd.txt" ]; then
      _ESC_PASS="$(openssl rand -base64 64 | tr -d '\n')"
    else
      _RANDPASS_TEST=$(randpass -V 2>&1)
      if [[ "${_RANDPASS_TEST}" =~ "alnum" ]]; then
        _ESC_PASS=$(randpass "${_PWD_CHARS}" alnum 2>&1)
      else
        _ESC_PASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
        _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
        _ESC_PASS=$(_sanitize_string "${_ESC_PASS}" 2>&1)
      fi
    fi
    _isPythonTwo="$(which python2)"
    _isPythonThree="$(which python3)"
    _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
    if [ -x "${_isPythonThree}" ]; then
      _ENC_PASS=$(python3 -c "import urllib.parse; print(urllib.parse.quote('''${_ESC_PASS}'''))")
    elif [ -x "${_isPythonTwo}" ]; then
      _ENC_PASS=$(python2 -c "import urllib; print urllib.quote('''${_ESC_PASS}''')")
    fi
    _LEN_PASS=$(echo ${#_ESC_PASS} 2>&1)
  fi
  if [ -z "${_ESC_PASS}" ] || [ "${_LEN_PASS}" -lt 9 ]; then
    _ESC_PASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
    _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
    _ESC_PASS=$(_sanitize_string "${_ESC_PASS}" 2>&1)
    _ENC_PASS="${_ESC_PASS}"
  fi
  ### An account switched to a login of its own on its remote database
  ### server keeps that login's password in its files.
  local _pOwn
  if _satellite_db_head_remote && _pOwn=$(_satellite_remote_own_pass); then
    _ESC_PASS="${_pOwn}"
    _ENC_PASS="${_pOwn}"
  fi
  _satellite_root_pass_leftover_drop
  _satellite_pass_txt_put "${_ESC_PASS}"
  _satellite_pass_php_put "${_ESC_PASS}"

  _ESC="*.*"

  if [ "${_THIS_DB_HOST}" = "localhost" ] \
    || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
    || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
    || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
    _USE_AEGIR_HOST="${_hName}"
    _SQL_CONNECT=localhost
    if [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
      || [ "${_THIS_DB_HOST}" = "PROXYSQL" ]; then
      _SQL_CONNECT=127.0.0.1
    fi
    _USE_DB_USER="${_USER}"
  else
    _USE_AEGIR_HOST="${_hName}"
    _SQL_CONNECT="${_THIS_DB_HOST}"
    _USE_DB_USER=aegir_root
  fi
  if [ "${_THIS_DB_HOST}" = "${_MY_OWNIP}" ]; then
    _USE_AEGIR_HOST="${_hName}"
    _SQL_CONNECT=localhost
  fi
  _find_correct_ip
  _USE_RESOLVEIP="${_LOC_IP}"

  if [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
    _SQL_CONNECT=127.0.0.1
    _THIS_DB_PORT=6033
    mysqladmin -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp flush-privileges &> /dev/null
  else
    mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG PRIVILEGES" &> /dev/null
  fi

  if [ "${_THIS_DB_HOST}" = "localhost" ] \
    || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
    || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
    || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
    if [ "${_STATUS}" = "INIT" ]; then
      [ -e "/root/.my.cluster_root_pwd.txt" ] && echo "SQL14 -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -uroot"
      if [ -e "/root/.my.proxysql_adm_pwd.txt" ]; then
        _write_proxysql_adm_cnf &> /dev/null
        mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf<<PROXYSQL
DELETE FROM mysql_users WHERE username='${_USE_DB_USER}';
DELETE FROM mysql_query_rules WHERE username='${_USE_DB_USER}';
INSERT INTO mysql_users (username,password,default_hostgroup) VALUES ('${_USE_DB_USER}','${_ESC_PASS}','10');
LOAD MYSQL USERS TO RUNTIME;
SAVE MYSQL USERS FROM RUNTIME;
SAVE MYSQL USERS TO DISK;
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_USE_DB_USER}',10,1);
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_USE_DB_USER}',11,1);
LOAD MYSQL QUERY RULES TO RUNTIME;
SAVE MYSQL QUERY RULES TO DISK;
PROXYSQL
      fi
      ###
      ###
      # if [ -e "/root/.my.cluster_root_pwd.txt" ]; then
      #   _ROOT_SQL_PASWD=$(cat /root/.my.cluster_root_pwd.txt 2>&1)
      #   _ROOT_SQL_PASWD=$(echo -n ${_ROOT_SQL_PASWD} | tr -d "\n" 2>&1)
      # elif [ -e "/root/.my.pass.txt" ]; then
      #   _ROOT_SQL_PASWD=$(cat /root/.my.pass.tx 2>&1)
      #   _ROOT_SQL_PASWD=$(echo -n ${_ROOT_SQL_PASWD} | tr -d "\n" 2>&1)
      # fi
      # if [ -e "/root/.my.cluster_write_node.txt" ]; then
      #   _CL_WR_NODE=$(cat /root/.my.cluster_write_node.txt 2>&1)
      #   _CL_WR_NODE=$(echo -n ${_CL_WR_NODE} | tr -d "\n" 2>&1)
      #   _SQL_CONNECT="${_CL_WR_NODE}"
      #   _THIS_DB_PORT="3306"
      # fi
      ### -p${_ROOT_SQL_PASWD}
      ### [ -e "/root/.my.cluster_root_pwd.txt" ] && echo "SQL14CR -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -uroot"
      ###
      ###
      if ! _satellite_db_broker_rekey; then
        mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -u root mysql<<EOFMYSQL
CREATE USER IF NOT EXISTS '${_USE_DB_USER}'@'localhost';
CREATE USER IF NOT EXISTS '${_USE_DB_USER}'@'%';
GRANT ALL ON ${_ESC} TO '${_USE_DB_USER}'@'localhost' WITH GRANT OPTION;
GRANT ALL ON ${_ESC} TO '${_USE_DB_USER}'@'%' WITH GRANT OPTION;
ALTER USER '${_USE_DB_USER}'@'localhost' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER '${_USE_DB_USER}'@'%' IDENTIFIED BY '${_ESC_PASS}';
EOFMYSQL
      fi
    else
      if [ "${_THIS_DB_HOST}" = "localhost" ] \
        || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
        || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
        || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
        [ -e "/root/.my.cluster_root_pwd.txt" ] && echo "SQL15 -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -uroot"
        if [ -e "/root/.my.proxysql_adm_pwd.txt" ]; then
          _write_proxysql_adm_cnf &> /dev/null
          mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf<<PROXYSQL
DELETE FROM mysql_users WHERE username='${_USE_DB_USER}';
DELETE FROM mysql_query_rules WHERE username='${_USE_DB_USER}';
INSERT INTO mysql_users (username,password,default_hostgroup) VALUES ('${_USE_DB_USER}','${_ESC_PASS}','10');
LOAD MYSQL USERS TO RUNTIME;
SAVE MYSQL USERS FROM RUNTIME;
SAVE MYSQL USERS TO DISK;
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_USE_DB_USER}',10,1);
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_USE_DB_USER}',11,1);
LOAD MYSQL QUERY RULES TO RUNTIME;
SAVE MYSQL QUERY RULES TO DISK;
PROXYSQL
        fi
        if ! _satellite_db_broker_rekey; then
          _C_SQL="mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp --database=mysql -e"
          ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'${_USE_AEGIR_HOST}';" &> /dev/null
          ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'${_USE_RESOLVEIP}';" &> /dev/null
          ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'localhost';" &> /dev/null
          ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'127.0.0.1';" &> /dev/null
          ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'%';" &> /dev/null
          mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -u root mysql<<EOFMYSQL
CREATE USER IF NOT EXISTS '${_USE_DB_USER}'@'localhost';
CREATE USER IF NOT EXISTS '${_USE_DB_USER}'@'%';
GRANT ALL ON ${_ESC} TO '${_USE_DB_USER}'@'localhost' WITH GRANT OPTION;
GRANT ALL ON ${_ESC} TO '${_USE_DB_USER}'@'%' WITH GRANT OPTION;
ALTER USER '${_USE_DB_USER}'@'localhost' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER '${_USE_DB_USER}'@'%' IDENTIFIED BY '${_ESC_PASS}';
EOFMYSQL
        fi
      fi
    fi
  fi
  if [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
    _SQL_CONNECT=127.0.0.1
    _THIS_DB_PORT=6033
    mysqladmin -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp flush-privileges &> /dev/null
  else
    mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG PRIVILEGES" &> /dev/null
  fi
}

#
# Re-assert hosting_dispatch_enabled before kicking the queue (satellite copy,
# kept separate from the master.sh.inc copy by design). An Octopus instance runs
# hosting-setup as its own user, and a non-zero dispatch self-test there leaves
# the dispatcher disabled, silently stopping the task queue. Detect and re-enable,
# reporting only when a correction was needed.
#   su   -> caller is root (pre-install): su to the instance user.
#   bare -> caller already runs as the instance user (SetupB child).
_ensure_hosting_dispatch_enabled() {
  local _disp_mode="${1:-bare}"
  local _disp_ev
  local _disp_fix
  _disp_ev='if (!variable_get("hosting_dispatch_enabled", FALSE)) { variable_set("hosting_dispatch_enabled", TRUE); echo "REENABLED"; }'
  if [[ "${_disp_mode}" = "su" ]]; then
    _disp_fix=$(su -s /bin/bash ${_USER} -c "${_DRUSHCMD} @hostmaster ev '${_disp_ev}'" 2>/dev/null)
  else
    _disp_fix=$(${_DRUSHCMD} @hostmaster ev "${_disp_ev}" 2>/dev/null)
  fi
  if [[ "${_disp_fix}" =~ REENABLED ]]; then
    _msg "INFO: hosting_dispatch_enabled was off for ${_USER}; task queue dispatcher re-enabled"
  fi
}

#
# The server context the account's panel site keeps its databases on, as its
# hostmaster alias names it ('db_server' => '@server_<name>'): the one panel
# record and server alias a renewal of the account's password changes. A
# database server added in the panel whose admin login has the account's
# name is another context. Status 1 when no such name can be read.
_satellite_panel_db_server() {
  local _n
  _n=$(_acct_read_in "${_ROOT}/.drush" hostmaster.alias.drushrc.php 2> /dev/null \
    | sed -n "s/^ *'db_server' *=> *'@\(server_[A-Za-z0-9._-]*\)',* *$/\1/p" | head -n 1)
  [[ "${_n}" =~ ^server_[A-Za-z0-9._-]+$ ]] || return 1
  printf '%s' "${_n}"
}

#
# Sync provision backend db_passwd.
# Write the held new database password (_SAT_PANEL_PASS_SQL) into the
# account's panel; once only, alerting when the panel did not take it.
# With "late", after AegirSetupB: hostmaster-migrate's own Verify of
# @server_master wrote the panel's old password into that alias, so the
# panel's database server (_SAT_PANEL_PASS_SRV) is verified again to write
# the new one back.
_satellite_panel_pass_store() {
  local _pUpd _pSrv _tCliPth=""
  [ -n "${_SAT_PANEL_PASS_SQL}" ] || return 0
  su -s /bin/bash - ${_USER} -c "${_DRUSHCMD} @hostmaster \
    sqlq \"${_SAT_PANEL_PASS_SQL}\"" &> /dev/null
  _pUpd=$?
  wait
  _SAT_PANEL_PASS_SQL=""
  _pSrv="${_SAT_PANEL_PASS_SRV}"
  _SAT_PANEL_PASS_SRV=""
  if [ "${_pUpd}" != "0" ]; then
    _msg "${_STATUS} A: ALRT: the panel did not store the new ${_USER} database password; run this upgrade again once @hostmaster works, before any Verify of its database server"
    return 0
  fi
  [ "$1" = "late" ] || return 0
  if [ -z "${_pSrv}" ]; then
    _pSrv=server_master
    [ -e "${_ROOT}/.drush/server_localhost.alias.drushrc.php" ] \
      && _pSrv=server_localhost
  fi
  if [ -n "${_T_CLI}" ] && [ -x "${_T_CLI}/php" ]; then
    _tCliPth="PATH=${_T_CLI}:\${PATH} "
  fi
  su -s /bin/bash - ${_USER} -c "${_tCliPth}${_DRUSHCMD:-drush8} @hostmaster \
    hosting-task @${_pSrv} verify --force" &> /dev/null
  wait
}

#
# The option $2 (db_user, db_name, db_passwd) of the drushrc.php in the real
# directory $1, parsed as before from a bounded read that never follows a
# link or blocks on a FIFO.
_satellite_drc_get() {
  _acct_read_in "${1}" drushrc.php \
    | grep "options\['${2}'\] = " \
    | cut -d: -f2 \
    | awk '{ print $3}' \
    | sed "s/[\,';]//g" 2>&1
}
# True when no other hostmaster on this box, another account's or the
# master's, has $1 as its database user. Each alias and drushrc.php is read
# as _satellite_drc_get reads it, and a site path is followed only inside
# that instance's own hostmaster tree.
_satellite_hm_dbuser_own() {
  local _a _p
  for _a in /var/aegir /data/disk/*; do
    [ "${_a}" = "${_ROOT}" ] && continue
    [ -d "${_a}/.drush" ] || continue
    _p=$(_acct_read_in "${_a}/.drush" hostmaster.alias.drushrc.php \
      | grep "site_path'" \
      | cut -d: -f2 \
      | awk '{ print $3}' \
      | sed "s/[\,']//g" 2>&1)
    case "${_p}" in
      *[!A-Za-z0-9._/-]*|*/../*) continue ;;
      "${_a}"/aegir/distro/*/sites/?*|/var/aegir/*/sites/?*) ;;
      *) continue ;;
    esac
    [ "$(_satellite_drc_get "${_p}" db_user)" = "${1}" ] && return 1
  done
  return 0
}

# Without Provision @hostmaster cannot load, and hostmaster-migrate's own
# Verify of the panel's database server reads the panel's row: root writes
# the held row (_SAT_PANEL_PASS_SQL) into the panel's own database, named
# by its site's drushrc.php and checked as the frontend's sync checks it.
_satellite_panel_pass_root() {
  local _hSp _hDb
  [ -n "${_SAT_PANEL_PASS_SQL}" ] || return 1
  _hSp=$(_satellite_hm_alias_get "site_path'")
  _satellite_hm_path_ok "${_hSp}" site || return 1
  _hDb=$(_satellite_drc_get "${_hSp}" db_name)
  if [[ ! "${_hDb}" =~ ^[A-Za-z0-9_]{1,32}$ ]] \
    || [ "${_hDb}" = "mysql" ] \
    || [ -e "/data/disk/${_hDb}" ] \
    || [ "${_hDb}" != "$(_satellite_drc_get "${_hSp}" db_user)" ] \
    || ! _satellite_hm_dbuser_own "${_hDb}"; then
    return 1
  fi
  mysql --silent -u root -h"${_SQL_CONNECT}" -P"${_THIS_DB_PORT}" \
    --protocol=tcp --database="${_hDb}" &> /dev/null <<EOFMYSQL
${_SAT_PANEL_PASS_SQL};
EOFMYSQL
}

_provision_backend_dbpass_sync() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _provision_backend_dbpass_sync"
    _debug_proc
  fi
  _SAT_PANEL_PASS_SQL=""
  _SAT_PANEL_PASS_SRV=""
  _find_correct_ip
  _USE_RESOLVEIP="${_LOC_IP}"
  _RESOLVEIP="${_LOC_IP}"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Syncing provision backend db_passwd..."
  fi
  if [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
    _SQL_CONNECT=127.0.0.1
    _THIS_DB_PORT=6033
  else
    _THIS_DB_PORT=3306
  fi
  _L_SYS="${_ROOT}/.${_USER}.pass.txt"
  _satellite_root_pass_leftover_drop
  ### Switched to a login of its own on a remote database server (root's
  ### record), or a switch to one cut off or an install's never settled
  ### (its journal), while its cnf now reads local: its panel and alias
  ### stay on that server, so the local renewal would point them at this
  ### box. Its password files and logins are left as they are.
  local _pOwn=NO _pOwnF
  if ! _satellite_db_head_remote; then
    for _pOwnF in "/root/.${_USER}.remote-db.txt" \
      "/var/backups/boa/remote-db/${_USER}.apply" \
      "/var/backups/boa/remote-db/${_USER}.born"; do
      if [ -e "${_pOwnF}" ] || [ -L "${_pOwnF}" ]; then
        _pOwn=YES
        break
      fi
    done
  fi
  if [ "${_pOwn}" != "YES" ]; then
    ### The account home allows traversal, so a lax mode on these backups is
    ### readable by local users by exact path; never trust the moved file's
    ### inherited mode -- set 0600 explicitly. Moved by name inside the real
    ### account root (-T: a link put at the backup name is replaced, never
    ### followed into the directory it leads to), and the mode is set through
    ### a handle only on a file with a single link (_SAT_NOFOLLOW_CHMOD_PL).
    _acct_in_real_dir "${_ROOT}" mv -f -T -- "./.${_USER}.pass.txt" \
      "./.${_USER}.pass.txt-pre-${_xSrl}-${_X_VERSION}-${_NOW}" &> /dev/null
    _acct_in_real_dir "${_ROOT}" _satellite_chmod_nofollow f 0600 \
      "./.${_USER}.pass.txt-pre-${_xSrl}-${_X_VERSION}-${_NOW}" &> /dev/null
    _L_SYS_PHP="${_ROOT}/.${_USER}.pass.php"
    _acct_in_real_dir "${_ROOT}" mv -f -T -- "./.${_USER}.pass.php" \
      "./.${_USER}.pass.php-pre-${_xSrl}-${_X_VERSION}-${_NOW}" &> /dev/null
    _acct_in_real_dir "${_ROOT}" _satellite_chmod_nofollow f 0600 \
      "./.${_USER}.pass.php-pre-${_xSrl}-${_X_VERSION}-${_NOW}" &> /dev/null
    _provision_backend_dbpass_generate
  else
    ### The connection the pass's later steps use (the panel's database
    ### user sync among them), as _provision_backend_dbpass_generate sets
    ### it for an account whose cnf names a local database server.
    _USE_AEGIR_HOST="${_hName}"
    _USE_DB_USER="${_USER}"
    _SQL_CONNECT=localhost
    if [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
      || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
      || [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
      _SQL_CONNECT=127.0.0.1
    fi
  fi
  if [ "${_pOwn}" = "YES" ]; then
    _msg "${_STATUS} A: ALRT: ${_USER}: logs in to a remote database server with a login of its own, or a switch to one is half made (${_pOwnF}), but its cnf names a local one; no password file, login, panel record or alias changed: set _THIS_DB_HOST back, or see syncpass remote ${_USER} status"
  elif _satellite_db_head_remote; then
    ### An account on a remote database server: no login there is dropped
    ### or made again, and nothing found by the account's name alone, a
    ### panel record or an alias, is changed (syncpass renews a switched
    ### account's own login there by its record). A database broker
    ### control file of such an account is named, as the broker serves it
    ### not, before anything is sent anywhere.
    _satellite_db_broker_rekey
    [ "${_DEBUG_MODE}" = "YES" ] && _msg "${_STATUS} A: ${_USER}: no login changed on ${_THIS_DB_HOST}"
  elif [ ! -z "${_ESC_PASS}" ] || [ ! -z "${_ENC_PASS}" ]; then
    local _pDbHost _pSrv _pWhere _pAls
    if _pSrv=$(_satellite_panel_db_server); then
      _pWhere="db_user='${_USER}' AND nid IN (SELECT nid FROM hosting_context WHERE name='${_pSrv}')"
      _pAls="${_pSrv}.alias.drushrc.php"
      _SAT_PANEL_PASS_SRV="${_pSrv}"
    else
      _msg "${_STATUS} A: ALRT: ${_USER}: its hostmaster alias names no database server; every server alias and panel record of the login ${_USER} take the new password"
      _pWhere="db_user='${_USER}'"
      _pAls='server_*.alias.drushrc.php'
    fi
    ### MySQL and the aliases take the new password below either way; a
    ### panel that kept the old one would write it back into the alias on
    ### its next Verify of the database server. With no Provision in the
    ### account yet (a pass that repairs it), @hostmaster cannot load: root
    ### writes the row into the panel's database before AegirSetupB, whose
    ### hostmaster-migrate verifies the database server from it; failing
    ### that, the panel takes it right after AegirSetupB installs Provision.
    _SAT_PANEL_PASS_SQL="UPDATE hosting_db_server SET db_passwd='${_ESC_PASS}' WHERE ${_pWhere}"
    if [ -e "${_ROOT}/.drush/sys/provision/provision.inc" ]; then
      _satellite_panel_pass_store
    elif _satellite_panel_pass_root; then
      _SAT_PANEL_PASS_SQL=""
      _SAT_PANEL_PASS_SRV=""
    fi
    _ESC="*.*"
    _USE_DB_USER="${_USER}"
    _USE_AEGIR_HOST="${_hName}"
    _find_correct_ip
    _USE_RESOLVEIP="${_LOC_IP}"
    [ -e "/root/.my.cluster_root_pwd.txt" ] && echo "SQL16 -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -uroot"
    if [ -e "/root/.my.proxysql_adm_pwd.txt" ]; then
      _write_proxysql_adm_cnf &> /dev/null
      mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf<<PROXYSQL
DELETE FROM mysql_users WHERE username='${_USE_DB_USER}';
DELETE FROM mysql_query_rules WHERE username='${_USE_DB_USER}';
INSERT INTO mysql_users (username,password,default_hostgroup) VALUES ('${_USE_DB_USER}','${_ESC_PASS}','10');
LOAD MYSQL USERS TO RUNTIME;
SAVE MYSQL USERS FROM RUNTIME;
SAVE MYSQL USERS TO DISK;
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_USE_DB_USER}',10,1);
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_USE_DB_USER}',11,1);
LOAD MYSQL QUERY RULES TO RUNTIME;
SAVE MYSQL QUERY RULES TO DISK;
PROXYSQL
    fi
    if ! _satellite_db_broker_rekey; then
      _C_SQL="mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp --database=mysql -e"
      ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'${_USE_AEGIR_HOST}';" &> /dev/null
      ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'${_USE_RESOLVEIP}';" &> /dev/null
      ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'localhost';" &> /dev/null
      ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'127.0.0.1';" &> /dev/null
      ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'%';" &> /dev/null
      mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -u root mysql<<EOFMYSQL
CREATE USER IF NOT EXISTS '${_USE_DB_USER}'@'localhost';
CREATE USER IF NOT EXISTS '${_USE_DB_USER}'@'%';
GRANT ALL ON ${_ESC} TO '${_USE_DB_USER}'@'localhost' WITH GRANT OPTION;
GRANT ALL ON ${_ESC} TO '${_USE_DB_USER}'@'%' WITH GRANT OPTION;
ALTER USER '${_USE_DB_USER}'@'localhost' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER '${_USE_DB_USER}'@'%' IDENTIFIED BY '${_ESC_PASS}';
EOFMYSQL
    fi
    ### The aliases are the instance user's: edited inside the real .drush,
    ### never through a link put at an alias or at .drush. The box's own
    ### name mode keeps the name its install gave the database server.
    _pDbHost="${_SQL_CONNECT}"
    if [ "${_THIS_DB_HOST}" = "FQDN" ] \
      && [ ! -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
      _pDbHost="${_hName}"
    fi
    _acct_in_real_dir "${_ROOT}/.drush" _satellite_edit_all_here \
      "s/mysql:\/\/${_USER}:.*/mysql:\/\/${_USER}:${_ENC_PASS}@${_pDbHost}',/g" \
      "${_pAls}" &> /dev/null
    wait
  else
    _msg "CRIT: _ESC_PASS empty or not generated"
  fi
  if [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
    _SQL_CONNECT=127.0.0.1
    _THIS_DB_PORT=6033
    mysqladmin -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp flush-privileges &> /dev/null
  else
    mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG PRIVILEGES" &> /dev/null
  fi
  su -s /bin/bash ${_USER} -c "${_DRUSHCMD} cc drush" &> /dev/null
  wait
  _acct_in_real_dir "${_ROOT}/.tmp" rm -rf -- ./cache
  # hosting-task runs its provision command as a child started as plain
  # "php", found on PATH: the login shell's PATH would give it the box
  # default PHP instead of the instance's command-line PHP, which leads the
  # PATH of the task runner (aegir.sh) and of this script
  local _tCliPth=""
  if [ -n "${_T_CLI}" ] && [ -x "${_T_CLI}/php" ]; then
    _tCliPth="PATH=${_T_CLI}:\${PATH} "
  fi
  if [ -e "${_ROOT}/.drush/server_localhost.alias.drushrc.php" ]; then
    su -s /bin/bash - ${_USER} -c "${_tCliPth}${_DRUSHCMD:-drush8} @hostmaster \
      hosting-task @server_localhost verify --force" &> /dev/null
  else
    su -s /bin/bash - ${_USER} -c "${_tCliPth}${_DRUSHCMD:-drush8} @hostmaster \
      hosting-task @server_master verify --force" &> /dev/null
  fi
  wait
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Running hosting-dispatch/hosting-tasks..."
  fi
  _ensure_hosting_dispatch_enabled su
  su -s /bin/bash ${_USER} -c "${_DRUSHCMD} @hostmaster hosting-dispatch" &> /dev/null
  wait
  sleep 5
  su -s /bin/bash ${_USER} -c "${_DRUSHCMD} @hostmaster hosting-tasks --force --fork=0 --strict=0" &> /dev/null
  wait
  sleep 5
  su -s /bin/bash ${_USER} -c "${_DRUSHCMD} @hostmaster hosting-tasks --force --fork=0 --strict=0" &> /dev/null
  wait
  sleep 5
  su -s /bin/bash ${_USER} -c "${_DRUSHCMD} @hostmaster hosting-tasks --force --fork=0 --strict=0" &> /dev/null
  wait
  # The sweeps above run their tasks synchronously (--fork=0), but a runner
  # forked by the regular dispatch can still be in flight. AegirSetupB is
  # about to swap the live drush/provision trees (.drush/sys, .drush/usr,
  # tools/drush); a task runner still executing from them dies on its next
  # lazy include without ever writing its final status - that write only
  # happens in the runner's own shutdown handler - leaving the task parked
  # at PROCESSING and the queue wedged behind it for the whole running-items
  # window. Give in-flight runners a bounded window to finish instead of
  # racing them; the dispatcher-side reaper heals whatever this misses.
  _QUIESCE_WAIT=0
  while pgrep -u "${_USER}" -f "drush.php.*hosting-task" > /dev/null 2>&1; do
    _QUIESCE_WAIT=$(( _QUIESCE_WAIT + 1 ))
    if [[ "${_QUIESCE_WAIT}" -ge 60 ]]; then
      break
    fi
    sleep 5
  done
}

#
# Where the files of this box name each of the database users given, one
# line per mention:
#   db <user> <alias>         the master_db of a server alias: an instance's
#                             own backend user
#   panel <user> <site path>  the drushrc.php of a control panel: the site of
#                             a hostmaster or hm alias, in its root's
#                             hostmaster tree
#   site <user> <site path>   the drushrc.php of any other site
# Every alias in /var/aegir/.drush and each /data/disk/*/.drush is read, and
# each site path an alias names inside its own root has its drushrc.php
# read, both as _acct_read_whole_in reads them; a site path outside that
# root is no site of that root. Non-zero, the last line "unread <path>",
# when a file cannot be read whole, or an alias name or a site path inside
# the root is not a plain one: an unread file never counts as naming
# nothing. One link is passed over, since it names nothing of its own: an
# alias name, no server alias's, that is a link whose text is exactly
# hostmaster.alias.drushrc.php or that file's full path in the same .drush,
# while that file is there as a regular file. Every other link is unread.
# One text in master.sh.inc and satellite.sh.inc.
_hostmaster_db_users_named() {
  local _a _f _h _t _p _s _k _u _e=()
  for _u in "$@"; do
    _e+=( -e "${_u}" )
  done
  for _a in /var/aegir /data/disk/*; do
    [ -d "${_a}/.drush" ] || continue
    for _f in "${_a}"/.drush/*.alias.drushrc.php; do
      [ -e "${_f}" ] || [ -L "${_f}" ] || continue
      case "${_f##*/}" in
        *[!A-Za-z0-9._-]*)
          echo "unread ${_f}"
          return 1
          ;;
      esac
      # the link earlier releases left under the panel's name: what it
      # leads to is read in this loop under its own name, as a panel's
      _h="${_a}/.drush/hostmaster.alias.drushrc.php"
      if [ -L "${_f}" ] && [[ "${_f##*/}" != server_* ]] \
        && [ -f "${_h}" ] && [ ! -L "${_h}" ]; then
        _t=$(readlink -n "${_f}" 2> /dev/null; echo .)
        case "${_t%.}" in
          hostmaster.alias.drushrc.php|"${_h}") continue ;;
        esac
      fi
      if ! _t=$(_acct_read_whole_in "${_a}/.drush" "${_f##*/}"); then
        echo "unread ${_f}"
        return 1
      fi
      case "${_f##*/}" in
        server_*)
          while IFS= read -r _u; do
            echo "db ${_u} ${_f}"
          done < <(printf '%s\n' "${_t}" \
            | sed -n "s#^ *'master_db' => '[a-z]*://\([^:@']*\):.*#\1#p" \
            | grep -xF "${_e[@]}")
          ;;
      esac
      while IFS= read -r _p; do
        case "${_p}" in
          "${_a}"/*) ;;
          *) continue ;;
        esac
        case "${_p}" in
          *[!A-Za-z0-9._/-]*|*//*|*/|*/./*|*/../*|*/.|*/..)
            echo "unread ${_p}"
            return 1
            ;;
        esac
        [ -e "${_p}/drushrc.php" ] || [ -L "${_p}/drushrc.php" ] || continue
        if ! _s=$(_acct_read_whole_in "${_p}" drushrc.php); then
          echo "unread ${_p}/drushrc.php"
          return 1
        fi
        _k=site
        case "${_f##*/}" in
          hostmaster.alias.drushrc.php|hm.alias.drushrc.php)
            case "${_p}" in
              "${_a}"/aegir/distro/*/sites/?*|/var/aegir/*/sites/?*) _k=panel ;;
            esac
            ;;
        esac
        while IFS= read -r _u; do
          echo "${_k} ${_u} ${_p}"
        done < <(printf '%s\n' "${_s}" | grep -owF "${_e[@]}" | sort -u)
      done < <(printf '%s\n' "${_t}" \
        | sed -n "s/^ *'site_path' => '\([^']*\)',.*/\1/p")
    done
  done
  return 0
}
# Whose the database user $1 is: the longest of this box's account names
# (an account with .drush), or the first label of the master's uri, that it
# begins with and then a non-digit, else $2 (an account's name, or master).
# master stands for the master. One text in master.sh.inc and
# satellite.sh.inc.
_hostmaster_db_user_owner() {
  local _a _n _uri _o="${2}" _l=0
  for _a in /data/disk/*; do
    [ -d "${_a}/.drush" ] || continue
    _n="${_a##*/}"
    [[ "${1}" == "${_n}"[!0-9]* ]] && [ "${#_n}" -gt "${_l}" ] || continue
    _o="${_n}"
    _l="${#_n}"
  done
  _uri=$(sed -n "s/^ *'uri' => '\([^']*\)',.*/\1/p" \
    /var/aegir/.drush/hm.alias.drushrc.php 2> /dev/null | head -n 1)
  _n="${_uri%%.*}"
  if [ "${_n}" != "${_uri}" ] && [[ "${1}" == "${_n}"[!0-9]* ]] \
    && [ "${#_n}" -gt "${_l}" ]; then
    _o=master
  fi
  echo "${_o}"
}
# How the log names the database user $1: after its owner
# (_hostmaster_db_user_owner, $2 the default). One text in master.sh.inc
# and satellite.sh.inc.
_hostmaster_db_user_label() {
  local _o
  _o=$(_hostmaster_db_user_owner "${1}" "${2}")
  if [ "${_o}" = "master" ]; then
    echo "earlier master panel database user"
  else
    echo "${_o} earlier panel database user"
  fi
}
# Takes from the user $1, on each host row given in $2 (one per line), the
# global privileges SHOW GRANTS lists for that row, each by name, and its
# global grant option: a REVOKE ALL on *.* takes the database grants too
# (measured on Percona 8.4), and Percona 5.7 lists every global right as
# ALL PRIVILEGES, so those are named too. A database grant that goes all the
# same is granted back as it read before. Zero when no row keeps a global
# right and every row has the database grants it had. One text in
# master.sh.inc and satellite.sh.inc.
_hostmaster_db_user_global_revoke() {
  local _u="${1}" _h _g _d _p _n=0 _b=0 _a=0
  local _C=(mysql --silent --skip-column-names --raw -u root -h"${_SQL_CONNECT}"
    -P"${_THIS_DB_PORT}" --protocol=tcp --database=mysql -e)
  local _ALL57="SELECT, INSERT, UPDATE, DELETE, CREATE, DROP, RELOAD, SHUTDOWN, PROCESS, FILE, REFERENCES, INDEX, ALTER, SHOW DATABASES, SUPER, CREATE TEMPORARY TABLES, LOCK TABLES, EXECUTE, REPLICATION SLAVE, REPLICATION CLIENT, CREATE VIEW, SHOW VIEW, CREATE ROUTINE, ALTER ROUTINE, CREATE USER, EVENT, TRIGGER, CREATE TABLESPACE"
  while IFS= read -r _h; do
    case "${_h}" in
      ""|*[!A-Za-z0-9._%:-]*) return 1 ;;
    esac
    _g=$("${_C[@]}" "SHOW GRANTS FOR '${_u}'@'${_h}'" 2> /dev/null) || return 1
    _d=$(printf '%s\n' "${_g}" | grep '^GRANT .* ON .* TO ' | grep -v ' ON \*\.\* TO ')
    _b=$((_b + $(printf '%s\n' "${_d}" | grep -c .)))
    while IFS= read -r _p; do
      _p="${_p#GRANT }"
      _p="${_p%% ON \*.\* TO *}"
      [ "${_p}" = "ALL PRIVILEGES" ] && _p="${_ALL57}"
      [[ "${_p}" =~ ^[A-Z_][A-Z_\ ,]*$ ]] && [ "${_p}" != "USAGE" ] || continue
      "${_C[@]}" "REVOKE ${_p} ON *.* FROM '${_u}'@'${_h}'" &> /dev/null
    done < <(printf '%s\n' "${_g}" | grep '^GRANT .* ON \*\.\* TO ')
    "${_C[@]}" "REVOKE GRANT OPTION ON *.* FROM '${_u}'@'${_h}'" &> /dev/null
    _g=$("${_C[@]}" "SHOW GRANTS FOR '${_u}'@'${_h}'" 2> /dev/null) || return 1
    while IFS= read -r _p; do
      [ -n "${_p}" ] || continue
      printf '%s\n' "${_g}" | grep -qxF -- "${_p}" && continue
      case "${_p}" in
        *";"*) continue ;;
      esac
      "${_C[@]}" "${_p}" &> /dev/null
    done <<< "${_d}"
    _g=$("${_C[@]}" "SHOW GRANTS FOR '${_u}'@'${_h}'" 2> /dev/null) || return 1
    _a=$((_a + $(printf '%s\n' "${_g}" | grep '^GRANT .* ON .* TO ' | grep -vc ' ON \*\.\* TO ')))
    _n=$((_n + $(printf '%s\n' "${_g}" | grep ' ON \*\.\* TO ' | grep -vc '^GRANT USAGE ON ')))
  done <<< "${2}"
  [ "${_n}" = "0" ] && [ "${_a}" = "${_b}" ]
}

#
# Revoke from the panel's database user $1, at localhost and at %, every right
# but those on its own database $2 (the name as a grant writes it, _ escaped):
# the rights on all databases and the grant option an earlier release gave,
# and the rights on any other database. The own grant itself is never taken
# away, so the panel keeps its database while this runs. The global rights
# go through _hostmaster_db_user_global_revoke: each by name, never REVOKE
# ALL on *.*, which on Percona 8.4 takes every database grant with it.
_hostmaster_frontend_dbuser_trim() {
  local _h _d
  local _C=(mysql --silent --skip-column-names --raw -u root -h"${_SQL_CONNECT}"
    -P"${_THIS_DB_PORT}" --protocol=tcp --database=mysql -e)
  # held in a variable: on the right of =~ a bare $- would expand
  local _dbre='^[-A-Za-z0-9_%$\\]{1,64}$'
  [[ "${1}" =~ ^[A-Za-z0-9_]{1,32}$ ]] || return 0
  _hostmaster_db_user_global_revoke "${1}" "localhost"$'\n'"%" \
    || _msg "ALRT: panel database user ${1} keeps a global right or lost a database grant"
  for _h in localhost %; do
    while IFS= read -r _d; do
      [[ "${_d}" =~ ${_dbre} ]] || continue
      if [ "${_d}" != "${2}" ]; then
        "${_C[@]}" "REVOKE ALL ON \`${_d}\`.* FROM '${1}'@'${_h}'" &> /dev/null
      fi
      "${_C[@]}" "REVOKE GRANT OPTION ON \`${_d}\`.* FROM '${1}'@'${_h}'" &> /dev/null
    done < <("${_C[@]}" "SELECT Db FROM mysql.db WHERE User='${1}' AND Host='${_h}'" 2> /dev/null)
  done
}

# The candidates given after $1 (the pass's own: an account's name, or
# master) are users of this box's own plain server with the shape and
# prefix of an earlier panel's, none the live panel's user or an account's
# name, each with SUPER on a host row. One whose host names are not all
# plain ones is left alone. Then one that the master_db of a server alias
# or a panel's drushrc.php names stays as it is (an instance's own user, or
# a panel's that its own pass converges); one that another site's
# drushrc.php names keeps its database grants and loses its global rights
# on every row (a site that took over a leftover's name gets a row of its
# own without them); one with a database of its name, or without SUPER on
# every row, stays as it is (the files read are this box's only, and a
# server other boxes keep their databases on holds their panels' users);
# any other is dropped, the rows a read right before the drop finds, and
# only while that read still finds SUPER on every row and no database of
# its name. A read that fails leaves that user alone, and a file that
# cannot be read leaves every one. One text in master.sh.inc and
# satellite.sh.inc.
_hostmaster_db_users_settle() {
  local _own="${1}" _u _h _s _c _rows _named _ok _all _w _l _list=() _schema=" " _part=" "
  local _C=(mysql --silent --skip-column-names -u root -h"${_SQL_CONNECT}"
    -P"${_THIS_DB_PORT}" --protocol=tcp --database=mysql -e)
  shift
  for _u in "$@"; do
    _rows=$("${_C[@]}" "SELECT Host, Super_priv FROM mysql.user WHERE User='${_u}'" \
      2> /dev/null) || continue
    _c=$("${_C[@]}" "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='${_u}'" \
      2> /dev/null) || continue
    [[ "${_c}" =~ ^[0-9]+$ ]] && [ -n "${_rows}" ] || continue
    _ok=YES
    _all=YES
    while IFS=$'\t' read -r _h _s; do
      [ "${_s}" = "Y" ] || _all=NO
      case "${_h}" in
        ""|*[!A-Za-z0-9._%:-]*) _ok=NO ;;
      esac
    done <<< "${_rows}"
    [ "${_ok}" = "YES" ] || continue
    _list+=( "${_u}" )
    [ "${_c}" = "0" ] || _schema+="${_u} "
    [ "${_all}" = "YES" ] || _part+="${_u} "
  done
  [ "${#_list[@]}" -gt 0 ] || return 0
  if ! _named=$(_hostmaster_db_users_named "${_list[@]}"); then
    _w=$(printf '%s\n' "${_named}" | sed -n 's/^unread //p' | tail -n 1 \
      | tr -d '\n' | tr -c 'A-Za-z0-9._/-' '?' | cut -c1-200)
    case "${_w}" in
      /data/disk/?*) _l="${_w#/data/disk/}"; _l="account ${_l%%/*}" ;;
      *) _l="master" ;;
    esac
    if [ "${_own}" = "master" ]; then
      _msg "ALRT: earlier master panel database users kept: ${_w} (${_l}) could not be read"
    else
      _msg "ALRT: ${_own} earlier panel database users kept: ${_w} (${_l}) could not be read"
    fi
    return 0
  fi
  for _u in "${_list[@]}"; do
    printf '%s\n' "${_named}" | grep -qE "^(db|panel) ${_u} " && continue
    _l=$(_hostmaster_db_user_label "${_u}" "${_own}")
    _w=$(printf '%s\n' "${_named}" | sed -n "s#^site ${_u} ##p" | head -n 1)
    if [ -n "${_w}" ]; then
      _rows=$("${_C[@]}" "SELECT Host FROM mysql.user WHERE User='${_u}'" \
        2> /dev/null) || continue
      [ -n "${_rows}" ] || continue
      if _hostmaster_db_user_global_revoke "${_u}" "${_rows}"; then
        _msg "INFO: ${_l} ${_u} kept with its database grants only, global rights revoked (site ${_w} names it)"
      else
        _msg "ALRT: ${_l} ${_u} global rights not revoked, or a database grant lost (site ${_w} names it)"
      fi
      continue
    fi
    [[ "${_schema}${_part}" == *" ${_u} "* ]] && continue
    # the walk takes seconds, and a site created meanwhile brings a
    # database of this name and a row without SUPER: read both again
    _rows=$("${_C[@]}" "SELECT Host, Super_priv FROM mysql.user WHERE User='${_u}'" \
      2> /dev/null) || continue
    _c=$("${_C[@]}" "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='${_u}'" \
      2> /dev/null) || continue
    [ "${_c}" = "0" ] && [ -n "${_rows}" ] || continue
    _all=YES
    while IFS=$'\t' read -r _h _s; do
      [ "${_s}" = "Y" ] || _all=NO
      case "${_h}" in
        ""|*[!A-Za-z0-9._%:-]*) _all=NO ;;
      esac
    done <<< "${_rows}"
    [ "${_all}" = "YES" ] || continue
    while IFS=$'\t' read -r _h _s; do
      "${_C[@]}" "DROP USER '${_u}'@'${_h}'" &> /dev/null
    done <<< "${_rows}"
    _c=$("${_C[@]}" "SELECT COUNT(*) FROM mysql.user WHERE User='${_u}'" 2> /dev/null)
    if [ "${_c}" = "0" ]; then
      _msg "INFO: ${_l} ${_u} dropped (every global right, no database, no drushrc.php names it)"
    else
      _msg "ALRT: ${_l} ${_u} could not be dropped"
    fi
  done
}
#  A panel database user an earlier release left with every global right
# under a name no upgrade reuses: named from the hostmaster uri before the
# host was renamed, provisioning never re-grants, re-creates or drops it,
# and it still answers to the password its old drushrc.php held. A
# candidate has the shape provisioning gives a panel database (16
# characters of the uri without dots and dashes, or 14 of them and _0 to
# _9, or 13 and _10 to _99), begins with this account's name and then a
# non-digit, so o1 never takes o10's, is this account's by
# _hostmaster_db_user_owner, so o1 never takes o1a's or the master's
# either, and has SUPER on a host row; this panel's own user and an
# account's own user (named as the account) never are.
# _hostmaster_db_users_settle leaves alone one that a server alias
# names as its master_db or a panel's drushrc.php names; takes every
# global right, and nothing else, from one that another site's drushrc.php
# names, whether or not a database of its name exists; leaves alone any
# other with a database of its name or without SUPER on every host row;
# and drops the rest. No box keeps a record of a former panel name for
# good, so an operator's own user of exactly that shape under that prefix
# is treated the same: dropped when it holds SUPER on every host row,
# nothing names it and no database of its name exists, stripped of its
# global rights when a site names it. Only on the box's own plain server.
# The files read are this box's only, so a database of its name keeps a
# user: a server other boxes keep their databases on also holds their
# panels' users, which no file here names.
_hostmaster_oldhost_dbuser_drop() {
  local _u _rows _cand=()
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _hostmaster_oldhost_dbuser_drop"
    _debug_proc
  fi
  case "${_SQL_CONNECT}" in
    localhost|127.0.0.1) ;;
    *) return 0 ;;
  esac
  [ "${_THIS_DB_PORT}" = "3306" ] || return 0
  [ -e "/root/.my.cluster_root_pwd.txt" ] && return 0
  [[ "${_USER}" =~ ^[a-z][a-z0-9]{0,14}$ ]] || return 0
  _rows=$(mysql --silent --skip-column-names -u root -h"${_SQL_CONNECT}" \
    -P"${_THIS_DB_PORT}" --protocol=tcp --database=mysql \
    -e "SELECT DISTINCT User FROM mysql.user WHERE Super_priv='Y'" 2> /dev/null) \
    || return 0
  while IFS= read -r _u; do
    [[ "${_u}" =~ ^([a-z0-9]{16}|[a-z0-9]{14}_[0-9]|[a-z0-9]{13}_[1-9][0-9])$ ]] \
      || continue
    [[ "${_u}" == "${_USER}"[!0-9]* ]] || continue
    [ "$(_hostmaster_db_user_owner "${_u}" "${_USER}")" = "${_USER}" ] || continue
    [ "${_u}" = "${_THIS_HM_DBUR}" ] && continue
    [ -e "/data/disk/${_u}" ] && continue
    _cand+=( "${_u}" )
  done <<< "${_rows}"
  [ "${#_cand[@]}" -gt 0 ] || return 0
  _hostmaster_db_users_settle "${_USER}" "${_cand[@]}"
}

#
# Root's login here on the database server in _SQL_CONNECT may create users
# and grant rights: the rows the panel's database user sync below changes,
# as syncpass remote tests it (_rdb_root_manages). Status 1 otherwise, a
# refused login included.
_satellite_root_manages_head() {
  [ "$(mysql --silent --skip-column-names -u root -h"${_SQL_CONNECT}" -P"${_THIS_DB_PORT}" \
    --protocol=tcp -e "SELECT 1 FROM mysql.user WHERE CONCAT(User,'@',Host)=CURRENT_USER() AND Create_user_priv='Y' AND Grant_priv='Y'" \
    2> /dev/null < /dev/null)" = "1" ]
}

#
# Sync hostmaster frontend db_passwd.
_hostmaster_frontend_dbpass_sync() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _hostmaster_frontend_dbpass_sync"
    _debug_proc
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Syncing hostmaster frontend db_passwd..."
  fi
  if [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
    _SQL_CONNECT=127.0.0.1
    _THIS_DB_PORT=6033
  else
    _THIS_DB_PORT=3306
  fi
  ### The alias and the site's drushrc.php are the instance user's: read
  ### bounded, never through a link or from a FIFO, and only from a site in
  ### the account's own hostmaster tree.
  _THIS_HM_SPTH=$(_satellite_hm_alias_get "site_path'")
  _satellite_hm_path_ok "${_THIS_HM_SPTH}" site || _THIS_HM_SPTH=""
  _THIS_HM_DBUR=""
  _THIS_HM_DBPD=""
  if [ -n "${_THIS_HM_SPTH}" ]; then
    _THIS_HM_DBUR=$(_satellite_drc_get "${_THIS_HM_SPTH}" db_user)
    _THIS_HM_DBPD=$(_satellite_drc_get "${_THIS_HM_SPTH}" db_passwd)
    ### Both go into SQL root runs: the user only as a plain database user
    ### name that is not one of the server's own, the password only in the
    ### alphabets the provisioning and BOA generators use. The user is also
    ### the site's database name, as provisioning and transfers set it, and
    ### no other hostmaster on this box names it as its own.
    if [[ ! "${_THIS_HM_DBUR}" =~ ^[A-Za-z0-9_]{1,32}$ ]] \
      || [ "${_THIS_HM_DBUR}" = "root" ] \
      || [ "${_THIS_HM_DBUR}" = "aegir_root" ] \
      || [ -e "/data/disk/${_THIS_HM_DBUR}" ] \
      || [[ ! "${_THIS_HM_DBPD}" =~ ^[A-Za-z0-9%@._+=/-]+$ ]] \
      || [ "${_THIS_HM_DBUR}" != "$(_satellite_drc_get "${_THIS_HM_SPTH}" db_name)" ] \
      || ! _satellite_hm_dbuser_own "${_THIS_HM_DBUR}"; then
      if [ -n "${_THIS_HM_DBUR}" ] || [ -n "${_THIS_HM_DBPD}" ]; then
        _msg "ALRT: ${_USER} hostmaster db_user or db_passwd is not in the expected form, or db_user is not this instance's own; frontend db sync skipped"
      fi
      _THIS_HM_DBUR=""
      _THIS_HM_DBPD=""
    fi
  fi
  ### On a remote database server where root from this web head may not
  ### create users and grant them, none of the statements below can run: the
  ### panel's database user keeps its password and rights there, said once.
  if [ -n "${_THIS_HM_DBUR}" ] && _satellite_db_head_remote \
    && ! _satellite_root_manages_head; then
    if [ "${_SAT_HM_DBUSER_NOTED:-}" != "YES" ]; then
      _msg "${_STATUS} A: NOTE: ${_USER}: root from this web head cannot manage users on ${_THIS_DB_HOST}, so the panel's database user there is left as it is; allow root from this web head there, with CREATE USER and GRANT OPTION, to keep it to its own database"
      _SAT_HM_DBUSER_NOTED=YES
    fi
    _THIS_HM_DBUR=""
    _THIS_HM_DBPD=""
  fi
  if [ -e "${_THIS_HM_SPTH}" ] \
    && [ ! -z "${_THIS_HM_DBUR}" ] \
    && [ ! -z "${_THIS_HM_DBPD}" ]; then
    ### The panel works in its own database only: grant just that one,
    ### escaped as provisioning writes it (a bare _ matches any character).
    _ESC="\`${_THIS_HM_DBUR//_/\\_}\`.*"
    _USE_DB_USER="${_THIS_HM_DBUR}"
    _USE_AEGIR_HOST="${_hName}"
    _find_correct_ip
    _USE_RESOLVEIP="${_LOC_IP}"
    [ -e "/root/.my.cluster_root_pwd.txt" ] && echo "SQL17 -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -uroot"
    if [ -e "/root/.my.proxysql_adm_pwd.txt" ]; then
      _write_proxysql_adm_cnf &> /dev/null
      mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf<<PROXYSQL
DELETE FROM mysql_users WHERE username='${_USE_DB_USER}';
DELETE FROM mysql_query_rules WHERE username='${_USE_DB_USER}';
INSERT INTO mysql_users (username,password,default_hostgroup) VALUES ('${_USE_DB_USER}','${_THIS_HM_DBPD}','10');
LOAD MYSQL USERS TO RUNTIME;
SAVE MYSQL USERS FROM RUNTIME;
SAVE MYSQL USERS TO DISK;
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_USE_DB_USER}',10,1);
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_USE_DB_USER}',11,1);
LOAD MYSQL QUERY RULES TO RUNTIME;
SAVE MYSQL QUERY RULES TO DISK;
PROXYSQL
    fi
    ### The two accounts the panel logs in with are set in place, never
    ### dropped and made again: the panel serves requests all through the
    ### pass, and between a DROP and the ALTER that gave the password back
    ### none of them could log in. Rights beyond the own database, as an
    ### earlier release gave, are revoked once the own grant is in place,
    ### and the accounts named after the host go last.
    _C_SQL="mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp --database=mysql -e"
    mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -u root mysql<<EOFMYSQL
CREATE USER IF NOT EXISTS '${_USE_DB_USER}'@'localhost' IDENTIFIED BY '${_THIS_HM_DBPD}';
CREATE USER IF NOT EXISTS '${_USE_DB_USER}'@'%' IDENTIFIED BY '${_THIS_HM_DBPD}';
ALTER USER '${_USE_DB_USER}'@'localhost' IDENTIFIED BY '${_THIS_HM_DBPD}';
ALTER USER '${_USE_DB_USER}'@'%' IDENTIFIED BY '${_THIS_HM_DBPD}';
GRANT ALL ON ${_ESC} TO '${_USE_DB_USER}'@'localhost';
GRANT ALL ON ${_ESC} TO '${_USE_DB_USER}'@'%';
EOFMYSQL
    _hostmaster_frontend_dbuser_trim "${_USE_DB_USER}" "${_THIS_HM_DBUR//_/\\_}"
    ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'${_USE_AEGIR_HOST}';" &> /dev/null
    ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'${_USE_RESOLVEIP}';" &> /dev/null
    ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'127.0.0.1';" &> /dev/null
    _hostmaster_oldhost_dbuser_drop
  fi
  if [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
    _SQL_CONNECT=127.0.0.1
    _THIS_DB_PORT=6033
    mysqladmin -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp flush-privileges &> /dev/null
  else
    mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG PRIVILEGES" &> /dev/null
  fi
}

#
# A Drupal 7 core from before 7.93.1 declares _drupal_error_handler() with a
# required fifth argument that PHP 8 no longer passes: on PHP 8 the first
# warning throws an ArgumentCountError before includes/cache.inc is loaded,
# and Drupal's exception handler then dies on cache_get(), hiding the cause.
# The upgrade runs the old control panel on PHP 8 before it moves it, so that
# argument is made optional ($context = NULL). Only that exact line changes;
# a missing file or a symlink is left alone. Returns 0 when it healed the
# file, 1 when there was nothing to heal, 2 when the old line is still there.
_satellite_heal_d7_error_handler() {
  local _bInc="${1}/includes/bootstrap.inc"
  local _oLd='function _drupal_error_handler($error_level, $message, $filename, $line, $context) {'
  if [ -z "${1}" ] || [ ! -f "${_bInc}" ] || [ -L "${_bInc}" ]; then
    return 1
  fi
  grep -qxF "${_oLd}" "${_bInc}" 2> /dev/null || return 1
  sed -i 's/^function _drupal_error_handler(\$error_level, \$message, \$filename, \$line, \$context) {$/function _drupal_error_handler($error_level, $message, $filename, $line, $context = NULL) {/' "${_bInc}" &> /dev/null
  if grep -qxF "${_oLd}" "${_bInc}" 2> /dev/null; then
    return 2
  fi
  return 0
}
# The same heal for the root-side steps that run the current panel before
# AegirSetupB does (syncpass, the backend password sync): on the root the
# account's alias names, run as the account user in its own tree.
_satellite_pre_heal_d7_panel() {
  local _hmR
  _hmR=$(_satellite_hm_alias_get "root'")
  _hmR="${_hmR%/}"
  _satellite_hm_path_ok "${_hmR}" || return 1
  _satellite_as_user "$(declare -f _satellite_heal_d7_error_handler); _satellite_heal_d7_error_handler $(printf '%q' "${_hmR}")"
}

# A panel alias whose root holds no copy of the panel (a migrate that failed
# and whose rollback could not save it back) is put back on the root the
# panel's vhost serves, through the platform alias of that root. Every
# @hostmaster command fails while the alias names a root with no site. The
# alias and the vhost are the account's files: read without following a
# link, a root taken from them only inside its own hostmaster tree, and the
# platform alias found and the save run as the account user.
# Returns 0 when the alias is good or was healed, 1 when it stays broken.
_satellite_hm_alias_heal() {
  local _hmR _hmU _hmV _hmP _tCliPth=""
  [ -e "${_ROOT}/.drush/hostmaster.alias.drushrc.php" ] || return 0
  _hmR=$(_satellite_hm_alias_get "'root'")
  _hmR="${_hmR%/}"
  _hmU=$(_satellite_hm_alias_get "'uri'")
  [[ "${_hmU}" =~ ^[A-Za-z0-9.-]+$ ]] || return 0
  if _satellite_hm_path_ok "${_hmR}" \
    && [ -e "${_hmR}/sites/${_hmU}/settings.php" ]; then
    return 0
  fi
  _hmV=$(_acct_read_in "${_ROOT}/config/server_master/nginx/vhost.d" "${_hmU}" \
    | awk '$1 == "root" { sub(/;$/, "", $2); print $2; exit }')
  _hmV="${_hmV%/}"
  if ! _satellite_hm_path_ok "${_hmV}" \
    || [ ! -e "${_hmV}/sites/${_hmU}/settings.php" ]; then
    _msg "${_STATUS} A: ALRT: the panel alias names ${_hmR:-no root}, which holds no copy of the panel, and its vhost names no root that does"
    return 1
  fi
  _hmP=$(_satellite_as_user "grep -l -F -- $(printf '%q' "'root' => '${_hmV}',") .drush/platform_*.alias.drushrc.php 2> /dev/null | head -n 1")
  _hmP="${_hmP##*/}"
  _hmP="${_hmP%.alias.drushrc.php}"
  if [[ ! "${_hmP}" =~ ^platform_[A-Za-z0-9_]+$ ]]; then
    _msg "${_STATUS} A: ALRT: the panel alias names ${_hmR:-no root}, which holds no copy of the panel, and no platform alias names ${_hmV}"
    return 1
  fi
  if [ -n "${_T_CLI}" ] && [ -x "${_T_CLI}/php" ]; then
    _tCliPth="PATH=${_T_CLI}:\${PATH} "
  fi
  _satellite_as_user "${_tCliPth}drush8 --root= --uri= provision-save @hostmaster --platform=@${_hmP}" &> /dev/null
  _hmR=$(_satellite_hm_alias_get "'root'")
  _hmR="${_hmR%/}"
  if [ "${_hmR}" = "${_hmV}" ]; then
    _msg "${_STATUS} A: Panel alias put back on ${_hmV}, the root its vhost serves"
    return 0
  fi
  _msg "${_STATUS} A: ALRT: the panel alias could not be put back on ${_hmV}; it names ${_hmR:-no root}"
  return 1
}

_satellite_run_pre_install() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_run_pre_install"
    _debug_proc
  fi
  _find_correct_ip
  _USE_RESOLVEIP="${_LOC_IP}"
  _RESOLVEIP="${_LOC_IP}"
  if [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
    _SQL_CONNECT=127.0.0.1
    _THIS_DB_PORT=6033
  else
    _THIS_DB_PORT=3306
  fi
  if [ "${_STATUS}" = "INIT" ]; then
    if [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
      _SQL_CONNECT=127.0.0.1
      _THIS_DB_PORT=6033
      mysqladmin -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp flush-hosts &> /dev/null
    else
      mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG HOSTS" &> /dev/null
    fi
    _provision_backend_dbpass_generate
    _sudoers_safe_append /etc/sudoers \
      "${_USER} ALL=NOPASSWD: /etc/init.d/nginx reload" "${_USER} ALL=NOPASSWD"
    _sudoers_nginx_reload_only
    _SCRIPTS=(fix-drupal-platform-permissions fix-drupal-site-permissions fix-drupal-platform-ownership fix-drupal-site-ownership fix-drupal-site-symlinks lock-local-drush-permissions)
    for _SCRIPT in ${_SCRIPTS[@]}; do
      _sudoers_safe_append /etc/sudoers.d/${_SCRIPT} \
        "${_USER} ALL=NOPASSWD: /usr/local/bin/${_SCRIPT}.sh"
    done
    # The database broker: it serves an account only while the account's
    # root-owned /data/conf/<oN>_db_broker.txt exists.
    _dbctl_sudo_line "${_USER}"
    _ngxname_sudo_line "${_USER}"
    _ftpbuild_sudo_line "${_USER}"
  else
    _sudoers_safe_append /etc/sudoers \
      "${_USER} ALL=NOPASSWD: /etc/init.d/nginx reload" "${_USER} ALL=NOPASSWD"
    _sudoers_nginx_reload_only
    _SCRIPTS=(fix-drupal-platform-permissions fix-drupal-site-permissions fix-drupal-platform-ownership fix-drupal-site-ownership fix-drupal-site-symlinks lock-local-drush-permissions)
    for _SCRIPT in ${_SCRIPTS[@]}; do
      _sudoers_safe_append /etc/sudoers.d/${_SCRIPT} \
        "${_USER} ALL=NOPASSWD: /usr/local/bin/${_SCRIPT}.sh"
    done
    _dbctl_sudo_line "${_USER}"
    _ngxname_sudo_line "${_USER}"
    _ftpbuild_sudo_line "${_USER}"
    if [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
      _SQL_CONNECT=127.0.0.1
      _THIS_DB_PORT=6033
      mysqladmin -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp flush-hosts &> /dev/null
    else
      mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG HOSTS" &> /dev/null
    fi
    ### Before the first command run on the panel: an alias left on a root
    ### that holds no copy of it fails every one of them.
    _satellite_hm_alias_heal
    ### syncpass and the password sync store the new password in the panel
    ### through Drush on PHP 8: an old panel core is healed first.
    _satellite_pre_heal_d7_panel
    case $? in
      0) _msg "${_STATUS} A: Old panel core: error handler made safe for PHP 8" ;;
      2) _msg "${_STATUS} A: ALRT: Old panel core keeps an error handler PHP 8 cannot call" ;;
    esac
    ### syncpass replaces the password file without reading it: check it first
    _satellite_root_pass_leftover_drop
    _RST=$(syncpass fix ${_USER} 2>&1)
    ### what syncpass says of an account on a remote database server
    local _rstL
    while IFS= read -r _rstL; do
      case "${_rstL}" in
        "ALRT: remote database ${_USER}: "*) _msg "${_STATUS} A: ${_rstL}" ;;
      esac
    done <<< "${_RST}"
    _provision_backend_dbpass_sync
  fi
  cd ${_ROOT}
}

#
# Keep the panel core on the pinned Drupal 7 release. In BATCH mode the panel
# core comes only from make_local.tar.gz, whose drupal directory can lag the
# _SMALLCORE7_V pin: once every published tarball still carried the previous
# core after the pin had moved to the next release, so panels were rebuilt on
# the old core while the shared platform core and the box markers had moved.
# The tree's core is compared with the pinned core tarball file by file and
# replaced from it when they differ: the core's VERSION string cannot tell,
# because D7ES keeps it at the major and minor release (7.106 for 7.106.1 and
# 7.106.3 alike). A tree found equal, or replaced, is stamped with the pin, so
# the other accounts of the same run do not fetch the core again; a tree
# fetched again loses the stamp with the rest of make_local.
_satellite_pin_panel_core() {
  local _hv _stamp
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_pin_panel_core"
  fi
  _mL="/opt/tmp/make_local"
  [ -e "${_mL}/drupal/includes/bootstrap.inc" ] || return 0
  [ -z "${_SMALLCORE7_V}" ] && return 0
  _stamp="${_mL}/.core-pin-checked"
  [ "$(cat "${_stamp}" 2> /dev/null)" = "${_SMALLCORE7_V}" ] && return 0
  _hv=$(grep "define('VERSION'" "${_mL}/drupal/includes/bootstrap.inc" 2>/dev/null \
    | cut -d"'" -f4)
  cd ${_mL}
  rm -rf "${_mL}/${_DRUPAL7}" "${_mL}/${_DRUPAL7}.tar.gz"
  _get_core_ext "${_DRUPAL7}.tar.gz"
  if [ ! -e "${_mL}/${_DRUPAL7}/includes/bootstrap.inc" ]; then
    rm -rf "${_mL}/${_DRUPAL7}" "${_mL}/${_DRUPAL7}.tar.gz"
    _msg "ALRT: ${_DRUPAL7}.tar.gz did not unpack, the panel keeps core ${_hv} unchecked"
    cd /opt/tmp
    return 0
  fi
  # The tarball's build-date file is the one file allowed to differ.
  if diff -rq -x .update.txt "${_mL}/drupal" "${_mL}/${_DRUPAL7}" > /dev/null 2>&1; then
    rm -rf "${_mL}/${_DRUPAL7}" "${_mL}/${_DRUPAL7}.tar.gz"
  else
    _msg "INFO: Panel core ${_hv} in make_local differs from ${_DRUPAL7}, replacing it"
    rm -rf "${_mL}/drupal"
    mv -f "${_mL}/${_DRUPAL7}" "${_mL}/drupal"
    rm -f "${_mL}/${_DRUPAL7}.tar.gz"
    find ${_mL}/drupal -type d -exec chmod 0755 {} \; &> /dev/null
    find ${_mL}/drupal -type f -exec chmod 0644 {} \; &> /dev/null
    chown -R root:root ${_mL}/drupal
    _msg "INFO: Panel core replaced with ${_DRUPAL7}"
  fi
  echo "${_SMALLCORE7_V}" > "${_stamp}"
  cd /opt/tmp
}

#
# Download for Drush Make Local build.
_satellite_download_for_local_build() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_download_for_local_build"
    _debug_proc
  fi
  _mL="/opt/tmp/make_local"
  mkdir -p ${_mL}
  if [ ! -e "${_mL}/hostmaster/hostmaster.make" ] \
    || [ ! -e "${_mL}/hosting/hosting.module" ] \
    || [ ! -e "${_mL}/drupal/modules/system/system.module" ]; then
    rm -rf ${_mL}
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Downloading hostmaster modules..."
    fi
    rm -rf /opt/tmp/make_local
    cd /opt/tmp
    _get_dev_ext "make_local.tar.gz"
    if [ -e "${_mL}/hostmaster/hostmaster.make" ] \
      && [ -e "${_mL}/hosting/hosting.module" ] \
      && [ -e "${_mL}/drupal/modules/system/system.module" ]; then
      [ -e "make_local.tar.gz" ] && rm -f make_local.tar.gz
    fi
    find ${_mL} -type d -exec chmod 0755 {} \; &> /dev/null
    find ${_mL} -type f -exec chmod 0644 {} \; &> /dev/null
    chown -R root:root ${_mL}
  fi
  _satellite_pin_panel_core
}

#
# A mode set on names in a directory an account owns, never through a link
# (the ltd worker's setter): each name is opened without following one and
# without blocking on a FIFO, checked to be the expected type and changed
# through the open handle. Run it inside a directory pinned with cd -P and
# checked with pwd -P, or from find -execdir there. Args: d|f|p|q|w, the mode
# (octal), the account user, the web group, the names. p, q and w are the
# HTTP basic auth password directory and files as the Aegir task expects
# them: in the web server's group, the directory setgid and closed to other
# accounts, changed only when the account owns them (q: root, only for one
# just made) and a file has a single link. A regular file (f) too is changed
# only while it has a single link.
_SAT_FCHMOD_PL='use Fcntl;
my ($t, $m) = (shift @ARGV, oct(shift @ARGV));
my $uid = (getpwnam(shift @ARGV))[2];
my $gid = (getgrnam(shift @ARGV))[2];
defined $uid && defined $gid or exit 1;
for my $f (@ARGV) {
  sysopen(my $h, $f, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  if (($t eq "d" && -d _) || ($t eq "f" && -f _ && $s[3] == 1)) {
    chmod($m, $h);
  }
  elsif (-d _ && (($t eq "p" && $s[4] == $uid) || ($t eq "q" && $s[4] == 0))) {
    chown($uid, $gid, $h);
    chmod($m, $h);
  }
  elsif ($t eq "w" && -f _ && $s[4] == $uid && $s[3] == 1) {
    chown(-1, $gid, $h);
    chmod($m, $h);
  }
  close($h);
}'
#
# config/server_master is the account's: 0700 directories and 0600 files, set
# from inside the real directory through the setter above. nginx (www-data)
# opens each site's HTTP basic auth password file on every request, and the
# ltd worker, which keeps the modes it needs, is held off until this run
# ends, so the path to those files and the files themselves get the worker's
# final modes in one step: server_master and nginx 0755, passwords.d 02710
# (made when missing), each file 0640 (p and w above). $1 = all: the whole
# tree; anything else: the password files and the path to them only.
_satellite_server_master_modes() {
  local _sm
  _sm="$(cd -P -- /data/disk 2> /dev/null && /bin/pwd -P)/${_USER}/config/server_master"
  ( PATH=/usr/local/bin:/usr/bin:/bin
    cd -P -- "${_ROOT}/config/server_master" 2> /dev/null \
      && [ "$(/bin/pwd -P)" = "${_sm}" ] || exit 1
    if [ "${1}" = "all" ]; then
      find . -type d ! -path . ! -path ./nginx ! -path ./nginx/passwords.d \
        -execdir perl -e "${_SAT_FCHMOD_PL}" d 0700 "${_USER}" "${_WEBG}" {} +
      find . -type f ! \( -path './nginx/passwords.d/*' ! -path './nginx/passwords.d/*/*' \) \
        -execdir perl -e "${_SAT_FCHMOD_PL}" f 0600 "${_USER}" "${_WEBG}" {} +
    fi
    perl -e "${_SAT_FCHMOD_PL}" d 0755 "${_USER}" "${_WEBG}" . ./nginx )
  ( PATH=/usr/local/bin:/usr/bin:/bin
    cd -P -- "${_ROOT}/config/server_master/nginx" 2> /dev/null \
      && [ "$(/bin/pwd -P)" = "${_sm}/nginx" ] || exit 1
    _t=p
    if [ ! -e ./passwords.d ] && [ ! -L ./passwords.d ]; then
      mkdir -m 02710 ./passwords.d && _t=q
    fi
    perl -e "${_SAT_FCHMOD_PL}" "${_t}" 02710 "${_USER}" "${_WEBG}" ./passwords.d )
  ( PATH=/usr/local/bin:/usr/bin:/bin
    cd -P -- "${_ROOT}/config/server_master/nginx/passwords.d" 2> /dev/null \
      && [ "$(/bin/pwd -P)" = "${_sm}/nginx/passwords.d" ] || exit 1
    shopt -s dotglob nullglob
    set -- ./*
    [ "$#" -gt 0 ] || exit 0
    perl -e "${_SAT_FCHMOD_PL}" w 0640 "${_USER}" "${_WEBG}" "$@" )
}

#
# Whether the panel's interface is on: YES, NO, or nothing where the panel
# does not answer.
_satellite_panel_api_on() {
  local _tCliPth="" _c
  if [ -n "${_T_CLI}" ] && [ -x "${_T_CLI}/php" ]; then
    _tCliPth="PATH=${_T_CLI}:\${PATH} "
  fi
  # quoted for MySQL 8, where the table's name is a reserved word
  _c="$(su -s /bin/bash - ${_USER} -c "${_tCliPth}${_DRUSHCMD:-drush8} @hostmaster \
    sqlq \"SELECT COUNT(*) FROM \\\`system\\\` WHERE name='hosting_api' AND status=1\"" 2> /dev/null \
    | grep -E '^[0-9]+$' | tail -n 1)"
  case "${_c}" in
    1) echo YES ;;
    0) echo NO ;;
  esac
}

#
# Take the key of the panel's interface away. Its folder stays: the pool file
# includes the key by a pattern until the limited-shell worker writes it again,
# and PHP-FPM refuses its whole configuration, every site's pools with it, over
# a pattern in a folder that is not there.
_satellite_panel_api_drop() {
  local _kf="/opt/etc/fpm/panel-api/${_USER}.conf"
  [ -e "${_kf}" ] || [ -L "${_kf}" ] || return 0
  rm -f -- "${_kf}"
  if [ -e "${_kf}" ] || [ -L "${_kf}" ]; then
    _msg "${_STATUS} A: ALRT: the key of the panel interface of ${_USER} could not be removed: delete ${_kf}, then upgrade again"
    return 0
  fi
  _SAT_PANEL_API_OFF=YES
  _msg "${_STATUS} A: INFO: the key of the panel interface of ${_USER} is removed"
}

#
# With the switch off the key goes before the panel is touched, so an upgrade
# that stops in child B, or leaves the panel alone (_PLATFORMS_ONLY), still
# ends the interface. Child B then puts the module off.
_satellite_panel_api_off() {
  _SAT_PANEL_API_OFF=""
  [ "${_PANEL_API}" = "YES" ] || _satellite_panel_api_drop
}

#
# What the panel has of the new one, as one number asked in one go; nothing from
# a panel that does not answer. 1: this step's record is there (the variable
# boa_panel_ui); 2 and 4: by it the step gave the link and the permission; 8:
# there is a link (the variable hosting_api_interface), 16: to /app/; 32:
# whoever can sign in has the permission (role 2, "authenticated user").
_satellite_panel_ui_has() {
  local _r="SELECT COUNT(*) FROM variable WHERE name='boa_panel_ui'"
  local _l="SELECT COUNT(*) FROM variable WHERE name='hosting_api_interface'"
  ${_DRUSHCMD} @hostmaster sqlq "SELECT (${_r}) + 2 * (${_r} AND value LIKE '%link%') \
    + 4 * (${_r} AND value LIKE '%permission%') \
    + 8 * (${_l}) + 16 * (${_l} AND value='s:5:\"/app/\";') \
    + 32 * (SELECT COUNT(*) FROM role_permission WHERE rid=2 AND permission='use the panel interface')" \
    2> /dev/null | grep -E '^[0-9]+$' | tail -n 1
}

#
# Taken back what the step gave by its record, and nothing else: a link or a
# permission an administrator made by hand is in no record, and a link they
# led somewhere else since is theirs. The permission goes through the panel's
# own function, as Drush's command refuses one of a module that is off. The
# record goes last. Status 1: something would not go, and the next pass tries
# again; 2: the panel does not answer. Asked by its account (child B) and by
# root.
_satellite_panel_ui_back() {
  local _h
  _h="$(_satellite_panel_ui_has)"
  [ -n "${_h}" ] || return 2
  [ "$(( _h & 1 ))" = "1" ] || return 0
  if [ "$(( _h & 36 ))" = "36" ]; then
    ${_DRUSHCMD} @hostmaster php-eval \
      "user_role_revoke_permissions(DRUPAL_AUTHENTICATED_RID, array('use the panel interface'));" &> /dev/null
  fi
  if [ "$(( _h & 18 ))" = "18" ]; then
    ${_DRUSHCMD} @hostmaster vdel hosting_api_interface -y --exact &> /dev/null
  fi
  _h="$(_satellite_panel_ui_has)"
  if [ -n "${_h}" ] && [ "$(( _h & 36 ))" != "36" ] && [ "$(( _h & 18 ))" != "18" ]; then
    ${_DRUSHCMD} @hostmaster vdel boa_panel_ui -y --exact &> /dev/null
    _h="$(_satellite_panel_ui_has)"
  fi
  [ -n "${_h}" ] && [ "$(( _h & 1 ))" = "0" ]
}

#
# The mark by which root's own tools know that the new panel at /app/
# (_PANEL_UI) is on for the account: the limited-shell worker makes its PHP
# pool and its addresses while it is there and takes both away when it is
# not, and BOA.sh.txt keeps the program on the server while any account has
# one. It never travels: a server the account moves to makes its own.
_satellite_panel_ui_drop() {
  local _mk="/etc/boa/control/panel-ui.${_USER}.txt"
  [ -e "${_mk}" ] || [ -L "${_mk}" ] || return 0
  rm -f -- "${_mk}"
  if [ -e "${_mk}" ] || [ -L "${_mk}" ]; then
    _msg "${_STATUS} A: ALRT: the new panel of ${_USER} could not be switched off: delete ${_mk}, then upgrade again"
    return 0
  fi
  _SAT_PANEL_UI_OFF=YES
  _msg "${_STATUS} A: INFO: the new panel at /app/ is off for ${_USER}: its address is gone within a few minutes"
}

#
# As the key above, the mark goes first, also when the panel is left alone. It
# means nothing without the interface the new panel asks for everything.
_satellite_panel_ui_off() {
  _SAT_PANEL_UI_OFF=""
  [ "${_PANEL_UI}" = "YES" ] && [ "${_PANEL_API}" = "YES" ] || _satellite_panel_ui_drop
}

#
# The command $@, one of the two above, run by root: its Drush runs as the
# account.
_satellite_panel_ui_ask() {
  local _tCliPth="" _hmDrush="${_DRUSHCMD:-drush8}" _DRUSHCMD="_satellite_panel_ui_drush"
  if [ -n "${_T_CLI}" ] && [ -x "${_T_CLI}/php" ]; then
    _tCliPth="PATH=${_T_CLI}:\${PATH} "
  fi
  "$@"
}
_satellite_panel_ui_drush() {
  su -s /bin/bash - ${_USER} -c "${_tCliPth}${_hmDrush}$(printf ' %q' "$@")"
}

#
# With the switch off the link and the permission go as the mark did: asked by
# root in an upgrade that leaves the panel alone (_PLATFORMS_ONLY=YES), which
# runs no child B, and after child B in the pass that took the mark, as child B
# says nothing of a panel that did not answer it.
_satellite_panel_ui_gone() {
  [ "${_PANEL_UI}" = "YES" ] && [ "${_PANEL_API}" = "YES" ] && return 0
  _satellite_panel_ui_ask _satellite_panel_ui_back
  case "$?" in
    1) _msg "${_STATUS} A: ALRT: what the new panel was given in the panel of ${_USER} could not be taken back. Upgrade again" ;;
    2) [ "${_SAT_PANEL_UI_OFF}" != "YES" ] \
      || _msg "${_STATUS} A: ALRT: the panel of ${_USER} did not say whether it still links to the new panel, which is off. Upgrade again" ;;
  esac
  return 0
}

#
# The mark made, once child B has given what the new panel needs in the control
# panel and noted it there (_satellite_child_b_panel_ui), and the key is there.
# A panel that does not answer changes nothing. What is missing on the server
# is said here, what is missing in the panel child B has said. Without the mark
# what child B gave goes in the same pass, or everybody would find a link in
# the panel to an address that is not there.
_satellite_panel_ui_mark() {
  local _mk="/etc/boa/control/panel-ui.${_USER}.txt" _h _w="" _l="NOTE"
  if [ "${_PANEL_UI}" != "YES" ] || [ "${_PANEL_API}" != "YES" ]; then
    [ "${_SAT_PANEL_UI_OFF}" != "YES" ] || _satellite_panel_ui_gone
    return 0
  fi
  _h="$(_satellite_panel_ui_ask _satellite_panel_ui_has)"
  if [ -z "${_h}" ]; then
    _msg "${_STATUS} A: ALRT: the panel of ${_USER} did not say whether the new panel is on: nothing is changed about it. Upgrade again"
    return 0
  elif [ "$(( _h & 1 ))" = "0" ]; then
    _satellite_panel_ui_drop
    return 0
  fi
  if [ "$(( _h & 41 ))" != "41" ]; then
    _l="ALRT"
    _w="its link or its permission could not be given in the panel. Upgrade again"
  elif [ ! -f "/opt/etc/fpm/panel-api/${_USER}.conf" ]; then
    _w="the panel's interface has no key"
  elif ! grep -q "_ltd_panel_ui" /var/xdrago/manage_ltd_users.sh 2> /dev/null; then
    _w="this server's own tools are older than its Octopus: run barracuda up, then upgrade again"
  elif [ -f "${_mk}" ] && [ ! -L "${_mk}" ]; then
    return 0
  elif ! { mkdir -p /etc/boa/control && rm -f -- "${_mk}" \
    && echo "The new panel at /app/ is on for ${_USER} since ${_TODAY:-$(date +%y%m%d)} (_PANEL_UI)" > "${_mk}"; } 2> /dev/null \
    || [ ! -s "${_mk}" ]; then
    _l="ALRT"
    _w="${_mk} could not be written"
  fi
  if [ -z "${_w}" ]; then
    _msg "${_STATUS} A: INFO: the new panel is on for ${_USER}: it answers at /app/ on the panel's address within about ten minutes"
    return 0
  fi
  _satellite_panel_ui_drop
  if _satellite_panel_ui_ask _satellite_panel_ui_back; then
    _w="${_w}. What it was given in the control panel is taken back"
  else
    _l="ALRT"
    _w="${_w}. What it was given in the control panel could not be taken back"
  fi
  _msg "${_STATUS} A: ${_l}: the new panel stays off for ${_USER}: ${_w}"
}

#
# The key of the panel's interface (_PANEL_API): 256 random bits, another for
# every account on every server, in a file of root's that the limited-shell
# worker includes in the panel's own PHP pool alone (_ltd_panel_api_inc). It
# stands beside the pools' other includes because FPM's AppArmor profile keeps
# FPM out of /root. Made here once child B has the module on, and kept from
# then on; with the switch off (_satellite_panel_api_off), or a panel whose
# module is not on, it goes, while a panel that does not answer keeps it. It is
# never in the database, the account's files, a command line or a message, and
# no tool that copies or moves an account takes it along: the panel there gets
# its own from the next pass.
_satellite_panel_api_key() {
  local _kd="/opt/etc/fpm/panel-api" _kf _new _on="" _made=""
  local _re='^env\[AEGIR_PANEL_API_KEY\] = [0-9a-f]{64}$'
  _kf="${_kd}/${_USER}.conf"
  _new="${_kd}/.${_USER}.new"
  if [ "${_PANEL_API}" != "YES" ]; then
    # child B says what became of the module where the panel answered it
    [ "${_SAT_PANEL_API_OFF}" = "YES" ] && [ -z "$(_satellite_panel_api_on)" ] \
      && _msg "${_STATUS} A: ALRT: the panel of ${_USER} did not say whether its interface is off; without its key it refuses every call. Upgrade again"
    return 0
  fi
  _satellite_hm_switches
  if [[ "${_HM_FPM_POOL}" =~ ^[Nn][Oo]$ ]]; then
    _on=NO
  else
    _on="$(_satellite_panel_api_on)"
  fi
  if [ "${_on}" = "NO" ]; then
    # child B has said why
    _satellite_panel_api_drop
    return 0
  elif [ "${_on}" != "YES" ]; then
    _msg "${_STATUS} A: ALRT: the panel of ${_USER} did not say whether its interface is on: nothing is changed about its key. Upgrade again"
    return 0
  fi
  if [ -L "${_kf}" ] || ! grep -qE "${_re}" "${_kf}" 2> /dev/null; then
    if ! ( umask 077
      mkdir -p "${_kd}" && chmod 0700 "${_kd}" && rm -f -- "${_new}" \
        && { printf 'env[AEGIR_PANEL_API_KEY] = '
          od -An -v -tx1 -N32 /dev/urandom | tr -d ' \n'
          echo; } > "${_new}" \
        && grep -qE "${_re}" "${_new}" \
        && mv -f -T "${_new}" "${_kf}" ) 2> /dev/null; then
      rm -f -- "${_new}"
      _msg "${_STATUS} A: ALRT: the panel interface stays off for ${_USER}: its key could not be written to ${_kd}"
      return 0
    fi
    _made=YES
  fi
  if ! grep -q "_ltd_panel_api_inc" /var/xdrago/manage_ltd_users.sh 2> /dev/null; then
    _msg "${_STATUS} A: NOTE: the panel interface is on for ${_USER}, but refuses every call until this server's own tools are as new as its Octopus: run barracuda up"
  elif [ "${_made}" = "YES" ]; then
    _msg "${_STATUS} A: INFO: the panel interface is on for ${_USER}: it answers within a few minutes, to accounts whose role has the permission for it"
  fi
  return 0
}

#
# Run child B.
_satellite_run_child_b() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_run_child_b"
    _debug_proc
  fi
  _satellite_panel_ui_off
  _satellite_panel_api_off
  _find_correct_ip
  _USE_RESOLVEIP="${_LOC_IP}"
  if [ "${_LOCAL_STATUS}" = "INIT" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} A: Switching user and running AegirSetupB..."
    fi
    rm -f /opt/tmp/testecho*
    chown root:${_USRG} /data/u &> /dev/null
    chmod 0771 /data/u &> /dev/null
    _satellite_init_own_login
    _boa_sign_hand "${_USER}"
    if [ "${_SAT_RDB_BORN}" = "YES" ]; then
      su -s /bin/bash - ${_USER} -c "/bin/bash ${_AegirSetupB} ${_USER} own-login"
    else
      _satellite_init_pass_lend
      su -s /bin/bash - ${_USER} -c "/bin/bash ${_AegirSetupB} ${_USER}"
    fi
    wait
    _boa_sign_hand_back "${_USER}"
    if [ "${_SAT_RDB_BORN}" = "YES" ]; then
      _satellite_init_own_login_end
    else
      _satellite_init_pass_back
    fi
    if [ -e "/opt/tmp/state/${_USER}/status-AegirSetupB-FAIL" ] \
      || [ ! -e "/opt/tmp/state/${_USER}/status-AegirSetupB-OK" ]; then
      _msg "${_STATUS} A: FATAL ERROR: AegirSetupB installer failed"
      _msg "${_STATUS} A: FATAL ERROR: Aborting AegirSetupA installer NOW!"
      touch "/opt/tmp/state/.root/${_USER}/status-AegirSetupA-FAIL"
      exit 1
    fi
    chmod 0700 /data/u &> /dev/null
    chown root:root /data/u &> /dev/null
    _msg "${_STATUS} A: Ægir Satellite Instance installed"
    _satellite_panel_api_key
    _satellite_panel_ui_mark
  else
    if [ "${_PLATFORMS_ONLY}" = "YES" ]; then
      _msg "${_STATUS} A: Satellite Instance Hostmaster upgrade skipped"
      _satellite_panel_ui_gone
      _satellite_panel_pass_store late
    else
      ### .drush is the instance user's: root removes names there only
      ### inside the real directories. A missing Provision is not fetched
      ### here: AegirSetupB installs the signed backend.tar.gz, and a fetch
      ### it cannot check leaves the account the backend it has.
      ### drush_make, long out of the layout, is removed only where root or
      ### the account's own identities own it (_satellite_rm_own_here): the
      ### account can rename into .drush what another account left
      ### group-writable. What stays joins the NOTE line after AegirSetupB.
      _T_ACC=""
      _T_N=$(
        _acct_in_real_dir "${_ROOT}/.drush" _satellite_rm_own_here drush_make
      )
      _T_ACC="${_T_ACC}${_T_N}"$'\n'
      _T_N=$(
        _acct_in_real_dir "${_ROOT}/.drush/sys" \
          _satellite_rm_own_here drush_make
      )
      _T_ACC="${_T_ACC}${_T_N}"$'\n'
      _hostmaster_frontend_dbpass_sync
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "${_STATUS} A: Switching user and running AegirSetupB..."
      fi
      rm -f /opt/tmp/testecho*
      _THIS_HM_ROOT=$(_satellite_hm_alias_get "root'")
      _THIS_HM_SITE=$(_satellite_hm_alias_get "site_path'")
      # a CLI php.ini an earlier release left (+i) would refuse the chown;
      # the ltd worker removes it. Cleared inside the real .drush only.
      _U_HD="${_ROOT}/.drush"
      _acct_in_real_dir "${_U_HD}" _satellite_unlock_here php.ini
      ### handed over inside each real directory, so the walk never follows
      ### a link the account put at .drush, backups, clients, config or
      ### tools, and never hands over a link, a FIFO or a hard-linked file
      ### the account left in the tree; only what root or the account's own
      ### identities own (_satellite_reown_own_here): the account can rename
      ### into these trees what another account left group-writable. What
      ### stays another user's is counted on one NOTE line after AegirSetupB,
      ### each entry once though tools and tools/drush both meet it.
      _T_N=$(
        _acct_in_real_dir "${_ROOT}/.drush" \
          _satellite_reown_own_here "${_USER}:${_ACCG:-users}"
      )
      _T_ACC="${_T_ACC}${_T_N}"$'\n'
      _T_N=$(
        _acct_in_real_dir "${_ROOT}/backups" \
          _satellite_reown_own_here "${_USER}:${_ACCG:-users}"
      )
      _T_ACC="${_T_ACC}${_T_N}"$'\n'
      _T_N=$(
        _acct_in_real_dir "${_ROOT}/clients" \
          _satellite_reown_own_here "${_USER}:${_ACCG:-users}"
      )
      _T_ACC="${_T_ACC}${_T_N}"$'\n'
      # nginx reads the basic auth password files on every request: their
      # group is the web server's, so the hand-over leaves that subtree to
      # the setter below and never takes them out of it for a moment.
      # -execdir, never -exec: each name is changed inside the directory
      # find entered without following a link, through a handle, so no
      # directory between is looked up again by path (the account could
      # have swapped it for a link by then). -execdir wants an absolute PATH.
      _T_N=$(
        _acct_in_real_dir "${_ROOT}/config" \
          _satellite_reown_own_here "${_USER}:${_ACCG:-users}" \
          -path ./server_master/nginx/passwords.d -prune -o
      )
      _T_ACC="${_T_ACC}${_T_N}"$'\n'
      _satellite_server_master_modes basic_auth &> /dev/null
      _T_N=$(
        _acct_in_real_dir "${_ROOT}/tools" \
          _satellite_reown_own_here "${_USER}:${_ACCG:-users}"
      )
      _T_ACC="${_T_ACC}${_T_N}"$'\n'
      ### The hostmaster root and site come from the account's own alias:
      ### handed over only inside its own real hostmaster tree, and only
      ### what root or the account's own identities own: the account can
      ### rename into its files what another account left group-writable
      ### (_satellite_reown_own_here, _satellite_tree_mode_all_here), and
      ### what stays another user's is counted on one NOTE line, each entry
      ### once though more than one walk meets it.
      _T_LEFT=""
      if _satellite_hm_path_ok "${_THIS_HM_ROOT}"; then
        _T_N=$(
          _acct_in_real_dir "${_THIS_HM_ROOT}" \
            _satellite_reown_own_here "${_USER}"
        )
        _T_LEFT="${_T_LEFT}${_T_N}"$'\n'
      else
        _msg "${_STATUS} A: NOTE: hostmaster root outside ${_ROOT}/aegir/distro left as it is"
      fi
      if _satellite_hm_path_ok "${_THIS_HM_SITE}" site; then
        ### files/ moved into the account's store (autosymlink) is a link:
        ### the link is made anew as the account's own under a fresh name
        ### and renamed over it (never chowned by name, where a file could
        ### be swapped in), and the modes are set in the store it leads to
        ### when that is the account's own.
        _T_WG=$(_web_group "${_USER}")
        if [ -L "${_THIS_HM_SITE}/files" ]; then
          _acct_in_real_dir "${_THIS_HM_SITE}" \
            _satellite_relink_here files "${_USER}${_T_WG:+:${_T_WG}}"
        else
          _T_N=$(
            _acct_in_real_dir "${_THIS_HM_SITE}/files" \
              _satellite_reown_own_here "${_USER}${_T_WG:+:${_T_WG}}"
          )
          _T_LEFT="${_T_LEFT}${_T_N}"$'\n'
        fi
        _T_N=$(
          _satellite_in_site_store_dir "${_THIS_HM_SITE}/files" \
            _satellite_tree_mode_all_here 02775 0664
        )
        _T_LEFT="${_T_LEFT}${_T_N}"$'\n'
      else
        _msg "${_STATUS} A: NOTE: hostmaster site outside ${_ROOT}/aegir/distro left as it is"
      fi
      _T_LEFT=$(printf '%s' "${_T_LEFT}" | grep -E '^[0-9]+:[0-9]+$' | sort -u | grep -c .)
      if [ "${_T_LEFT}" -gt 0 ]; then
        _msg "${_STATUS} A: NOTE: ${_T_LEFT} entries owned by another user left as they were in the hostmaster tree and its files"
      fi
      chown root:${_USRG} /data/u &> /dev/null
      chmod 0771 /data/u &> /dev/null
      _boa_sign_hand "${_USER}"
      su -s /bin/bash - ${_USER} -c "/bin/bash ${_AegirSetupB} ${_USER}"
      wait
      _boa_sign_hand_back "${_USER}"
      _T_N=$(
        _acct_in_real_dir "${_ROOT}/tools/drush" \
          _satellite_reown_own_here "${_USER}:${_ACCG:-users}"
      )
      _T_ACC="${_T_ACC}${_T_N}"$'\n'
      _T_IN="as they were in .drush, backups, clients, config and tools"
      _satellite_update_drush_php_cli
      _satellite_update_local_dirs_cli
      if [ -e "/opt/tmp/state/${_USER}/status-AegirSetupB-FAIL" ] \
        || [ ! -e "/opt/tmp/state/${_USER}/status-AegirSetupB-OK" ]; then
        _satellite_left_note "${_T_ACC}" "${_T_IN}"
        [ -n "${_SAT_PANEL_PASS_SQL}" ] \
          && _msg "${_STATUS} A: ALRT: the panel did not store the new ${_USER} database password; run this upgrade again once @hostmaster works, before any Verify of its database server"
        _msg "${_STATUS} A: FATAL ERROR: AegirSetupB installer failed"
        _msg "${_STATUS} A: FATAL ERROR: Aborting AegirSetupA installer NOW!"
        touch "/opt/tmp/state/.root/${_USER}/status-AegirSetupA-FAIL"
        exit 1
      else
        ### Old hostmaster backups go to backups/system/old_hostmaster: both
        ### directories are made and handed over by root inside their real
        ### directories (backups may be a link into the account's store),
        ### and the instance user moves its own files there. A backups,
        ### system or old_hostmaster another user owns keeps its owner and
        ### mode and nothing is made in it (_satellite_sys_dir_here): the
        ### files the instance user cannot move then stay in backups, and
        ### the directory left joins the NOTE line.
        _T_N=$(
          _satellite_in_store_dir "${_ROOT}/backups" \
            _satellite_sys_dir_here old_hostmaster 2> /dev/null
        )
        _satellite_left_note "${_T_ACC}${_T_N}" "${_T_IN}"
        _satellite_as_user "_d=${_ROOT}/backups/system/old_hostmaster; \
          mv -f ${_ROOT}/backups/*host8* \${_d}/; \
          mv -f ${_ROOT}/backups/*o8.io* \${_d}/; \
          mv -f ${_ROOT}/backups/*boa.io* \${_d}/; \
          mv -f ${_ROOT}/backups/*aegir.cc* \${_d}/; \
          chmod 600 \${_d}/*" &> /dev/null
        _satellite_panel_pass_store late
        _hostmaster_frontend_dbpass_sync
      fi
      su -s /bin/bash - ${_USER} -c "drush8 @hm rr" &> /dev/null
      wait
      chmod 0700 /data/u &> /dev/null
      chown root:root /data/u &> /dev/null
      _msg "${_STATUS} A: Ægir Satellite Instance upgrade completed"
      _satellite_panel_api_key
      _satellite_panel_ui_mark
    fi
  fi
}

_satellite_if_create_local_bin() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_create_local_bin"
    _debug_proc
  fi
  ### bin/ is the instance user's: handed over and linked inside the real
  ### directory only, never through a link put at bin.
  _L_BIN="${_ROOT}/bin"
  if [ ! -d "${_L_BIN}" ]; then
    mkdir -p ${_L_BIN}
    _acct_in_real_dir "${_L_BIN}" _satellite_own_dir_here \
      "${_USER}:${_ACCG:-users}" 700 > /dev/null
  fi
  if [ ! -L "${_L_BIN}/drush" ]; then
    _acct_in_real_dir "${_L_BIN}" \
      ln -sfn "${_ROOT}/tools/drush/drush" ./drush
  fi
}

#
# Run standard post-install.
_satellite_run_post_install() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_run_post_install"
    _debug_proc
  fi
  _LOCAL_STATUS="${_STATUS}"
  if [ "${_LOCAL_STATUS}" = "INIT" ]; then
    if [ ! -e "${_ROOT}/config/${_USER}.nginx.conf" ]; then
      rm -f /var/aegir/config/server_master/nginx/platform.d/${_USER}.conf
      ### config/ is the instance user's: the include file is put there as a
      ### fresh file inside the real directory, never through a link put at
      ### the name.
      echo "include ${_ROOT}/config/server_master/nginx/vhost.d/*;" \
        | _acct_in_real_dir "${_ROOT}/config" _satellite_put_stdin_here \
          "${_USER}.nginx.conf" 0644 ""
      ln -sfn ${_ROOT}/config/${_USER}.nginx.conf \
        /var/aegir/config/server_master/nginx/platform.d/${_USER}.conf
      _nginx_acct_store_sync
    fi
    ### the site tree is the instance user's: the group is changed from
    ### inside the real directories, through a handle, never on a link or a
    ### file hard-linked there
    _T_WG=$(_web_group "${_USER}")
    if [ -n "${_T_WG}" ]; then
      _acct_in_real_dir "${_HM_ROOT}/sites/${_DOMAIN}/files" \
        _satellite_reown_here ":${_T_WG}"
      _acct_in_real_dir "${_HM_ROOT}/sites/${_DOMAIN}" \
        _satellite_reown_names_here ":${_T_WG}" ./settings.php
    fi
    rm -rf ${_HM_ROOT}/profiles/default
    rm -rf ${_HM_ROOT}/themes/bluemarine
    rm -rf ${_HM_ROOT}/themes/chameleon
    rm -rf ${_HM_ROOT}/themes/pushbutton
    rm -rf ${_HM_ROOT}/scripts
    rm -f ${_HM_ROOT}/themes/README.txt
    rm -f ${_HM_ROOT}/*.txt
    _mrun "service nginx reload"
    cd ${_HM_ROOT}
    # a fresh file inside the real directory, never written through a link
    # put at the name (cp -a sets owner and mode on the file it created)
    _acct_in_real_dir "${_HM_ROOT}" cp -afT --remove-destination \
      /opt/tmp/boa/aegir/conf/tpl/robots.txt ./robots.txt
    cd ${_ROOT}
  fi
}

#
# The instance user's .drush, run inside the real directory: directories
# 0710 (usr and below 0750), files 0640, the top-level PHP files 0440 and the
# aliases 0400, hm.alias made from the hostmaster alias where missing. Every
# mode is set through a handle opened without following a link, in the
# directory find walked (-execdir), so a name swapped for a link is refused,
# and a file with more than one link (planted or renamed over a name) is
# left alone (_SAT_NOFOLLOW_CHMOD_PL).
_satellite_drush_modes_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  shopt -s nullglob
  find . -mindepth 1 -type d \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" d 0710 {} +
  find ./usr -type d \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" d 0750 {} +
  find . -type f \
    -execdir perl -e "${_SAT_NOFOLLOW_CHMOD_PL}" f 0640 {} +
  _satellite_chmod_nofollow f 0440 ./*.php
  if [ ! -e ./hm.alias.drushrc.php ]; then
    _satellite_copy_here hostmaster.alias.drushrc.php hm.alias.drushrc.php \
      "s/\['hostmaster'\]/['hm']/g"
  fi
  _satellite_chmod_nofollow f 0400 ./server_*.php ./platform_*.php \
    ./hostmaster*.php ./hm.alias.drushrc.php
  _satellite_chmod_nofollow d 0710 .
)

#
# Set permissions for all.
_satellite_set_permissions_for_all() {
  local _hmP
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_set_permissions_for_all"
    _debug_proc
  fi
  _acct_in_real_dir "${_HM_ROOT}" chmod 0755 . &> /dev/null
  _satellite_server_master_modes all &> /dev/null
  _acct_in_real_dir "${_ROOT}/config" chmod 0711 . &> /dev/null
  _acct_in_real_dir "${_ROOT}/config/includes" chmod 0711 . &> /dev/null
  ### backups may be a link into the account's store (relocated backups):
  ### the mode is set in the store it leads to when that is the account's
  _satellite_in_store_dir "${_ROOT}/backups" chmod 0750 . &> /dev/null
  _acct_in_real_dir "${_ROOT}/clients" chmod 0750 . &> /dev/null
  ### Each hostmaster platform's profiles/ and sites/all/ walked from inside
  ### its real directory, every mode set without following a link.
  for _hmP in "${_ROOT}"/aegir/distro/*; do
    _acct_in_real_dir "${_hmP}/profiles" \
      _satellite_tree_modes_here 0755 0644 &> /dev/null
    _acct_in_real_dir "${_hmP}/sites/all" \
      _satellite_tree_modes_here 0755 0644 &> /dev/null
  done
  ### only what root or the account's own identities own is handed over
  ### (the upgrade arm counts what it leaves on its NOTE line)
  _acct_in_real_dir "${_ROOT}/.drush" \
    _satellite_reown_own_here "${_USER}:${_ACCG:-users}" &> /dev/null
  _acct_in_real_dir "${_ROOT}/.drush" _satellite_drush_modes_here &> /dev/null
}

#
# VCS metadata and macOS litter removed below the current (pinned) core, each
# name from the directory find walked (-execdir), never through a path it
# could be led along.
_satellite_dot_files_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  find . -mindepth 1 \( -name .svn -o -name .bzr -o -name .git \) -prune \
    -execdir rm -rf -- {} +
  find . -mindepth 1 -type f \( -name .DS_Store -o -name '._*' \) \
    -execdir rm -f -- {} +
)

#
# Run child C.
_satellite_run_child_c() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_run_child_c"
    _debug_proc
  fi
  _LOCAL_STATUS="${_STATUS}"
  if [ "${_LOCAL_STATUS}" = "INIT" ]; then
    _DIST_INSTALL=YES
    rm -f /opt/tmp/testecho*
    _satellite_create_shared_dirs
    _satellite_manage_o_contrib
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} A: Switching user and running Platforms build"
    fi
    cd ${_ROOT}
    _AegirSetupC="${_bldPth}/aegir/scripts/AegirSetupC.sh.txt"
    _satellite_build_shared
    _boa_sign_hand "${_USER}"
    su -s /bin/bash - ${_USER} -c "/bin/bash ${_AegirSetupC} ${_USER}"
    wait
    _boa_sign_hand_back "${_USER}"
    if [ -e "/opt/tmp/state/${_USER}/status-AegirSetupC-FAIL" ] \
      || [ ! -e "/opt/tmp/state/${_USER}/status-AegirSetupC-OK" ]; then
      _msg "${_STATUS} A: FATAL ERROR: AegirSetupC installer failed"
      _msg "${_STATUS} A: FATAL ERROR: Aborting AegirSetupA installer NOW!"
      touch "/opt/tmp/state/.root/${_USER}/status-AegirSetupA-FAIL"
      exit 1
    fi
  else
    if [ "${_HM_ONLY}" = "YES" ]; then
      _DIST_INSTALL=NO
    else
      echo " "
      if _prompt_yes_no "Do you want to install some ready to use platforms?"; then
        true
        _DIST_INSTALL=YES
        rm -f /opt/tmp/testecho*
        _satellite_create_shared_dirs
        _satellite_manage_o_contrib
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "${_STATUS} A: Switching user and running Platforms build"
        fi
        cd ${_ROOT}
        _AegirSetupC="${_bldPth}/aegir/scripts/AegirSetupC.sh.txt"
        _satellite_build_shared
        _boa_sign_hand "${_USER}"
        su -s /bin/bash - ${_USER} -c "/bin/bash ${_AegirSetupC} ${_USER}"
        wait
        _boa_sign_hand_back "${_USER}"
        if [ -e "/opt/tmp/state/${_USER}/status-AegirSetupC-FAIL" ] \
          || [ ! -e "/opt/tmp/state/${_USER}/status-AegirSetupC-OK" ]; then
          _msg "${_STATUS} A: FATAL ERROR: AegirSetupC installer failed"
          _msg "${_STATUS} A: FATAL ERROR: Aborting AegirSetupA installer NOW!"
          touch "/opt/tmp/state/.root/${_USER}/status-AegirSetupA-FAIL"
          exit 1
        fi
      else
        _msg "${_STATUS} A: No new Platforms added this time"
      fi
    fi
  fi
  if [ ! -e "${_CORE}/dot-files-ctrl-${_xSrl}-${_X_VERSION}" ] \
    && [ -e "${_CORE}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} A: Cleaning up various dot files, please wait..."
    fi
    _acct_in_real_dir "${_CORE}" _satellite_dot_files_here &> /dev/null
    # the stamp is put as a fresh empty file (as touch made it) inside the
    # real directory, never created through a link put at the name
    _acct_in_real_dir "${_CORE}" _satellite_put_stdin_here \
      "dot-files-ctrl-${_xSrl}-${_X_VERSION}" 0644 "" < /dev/null
  fi
}

_satellite_child_scripts_cleanup() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_scripts_cleanup"
    _debug_proc
  fi
  rm -f ${_ROOT}/AegirSetupC.sh.txt*
  rm -f ${_ROOT}/AegirSetupB.sh.txt*
  rm -f ${_ROOT}/*.sh.txt
  rm -f /var/spool/cron/crontabs/${_USER}
}

#
# Add allow-snail group if not exists.
_add_allow_snail_if_not_exists() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _add_allow_snail_if_not_exists"
  fi
  _SNAIL_EXISTS=$(getent group allow-snail 2>&1)
  if [[ ! "${_SNAIL_EXISTS}" =~ "allow-snail" ]]; then
    addgroup --system allow-snail &> /dev/null
  fi
}

#
# Unlock sendmail for allow-snail group
_unlock_sendmail_for_snail() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _unlock_sendmail_for_snail"
  fi
  _add_allow_snail_if_not_exists
  chown root /usr/sbin/sendmail &> /dev/null
  chgrp allow-snail /usr/sbin/sendmail &> /dev/null
  chmod 755 /usr/sbin/sendmail &> /dev/null
}

_satellite_if_add_snail_access() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_add_snail_access"
  fi
  _unlock_sendmail_for_snail
  if getent group allow-snail >/dev/null 2>&1 && \
    ! id -nG "${_USER}" 2>/dev/null | tr ' ' '\n' | grep -qxF "allow-snail"; then
    usermod -aG allow-snail "${_USER}"
  fi
}

#
# Per-instance group: hand the account's identities and files to a private
# group named after the account (tool: instgrp, delivered by BOA.sh.txt). On
# an upgrade this runs before _satellite_make so the rest of the run already
# writes with the new group; on a fresh install the identities exist only
# after AegirSetupA, so it runs after _satellite_make. instgrp refuses while
# any fetched root-run writer on the box still carries the box-wide form and
# skips (never half-converts) a busy account. Per-account opt-out:
# _INSTANCE_GROUP=NO in the octopus cnf.
_satellite_if_instance_group() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_instance_group $1"
    _debug_proc
  fi
  case "$1" in
    pre)  [ "${_STATUS}" = "UPGRADE" ] || return 0 ;;
    post) [ "${_STATUS}" = "INIT" ] || return 0 ;;
    *) return 0 ;;
  esac
  if [ "${_INSTANCE_GROUP}" = "NO" ] \
    || grep -aq "^_INSTANCE_GROUP=NO" ${_octCnf} 2> /dev/null; then
    _msg "NOTE: per-instance group disabled for ${_USER} (_INSTANCE_GROUP=NO)"
    return 0
  fi
  if [ ! -e "/opt/local/bin/instgrp" ]; then
    _msg "NOTE: instgrp not installed yet, ${_USER} keeps the box-wide group this pass"
    return 0
  fi
  # INIT already found the group name held by another identity and said so
  # when it created the account (in AegirSetupA, a child process, so the
  # verdict is read again here from the group database); a convert now can
  # only fail on the same name and would end the same run with an alarm on
  # top of that note. The verdict of an INIT on a held name is the note; the
  # upgrade arm alarms on every later pass until the name is freed.
  if [ "$1" = "post" ] && _instance_group_held "${_USER}"; then
    _msg "NOTE: ${_USER} stays on the box-wide group while the group name is held; free it, then the next upgrade converts (or run instgrp convert ${_USER})"
    return 0
  fi
  bash /opt/local/bin/instgrp convert ${_USER} --from-octopus
  _iGrc=$?
  # ALRT: is the token the octopus report classifier greps for; anything
  # else leaves the run reported as a successful upgrade. A skipped account
  # (busy, frozen) is unconverted after a fleet pass and nothing retries it
  # before the next one, so it is reported too. Drift (paths written during
  # the walk) is converted, finished by the next pass: a note.
  case "${_iGrc}" in
    0) ;;
    2) _msg "NOTE: instgrp convert ${_USER} left paths to re-group (written during the walk); the next pass finishes them, see /var/log/boa/instgrp.log" ;;
    5) _msg "NOTE: instgrp convert ${_USER} deferred: a fetched root-run writer on this box still carries the box-wide form, or the release that carries this arm has not stamped the box yet (instgrp check); the next pass converts once the tools refresh or the BOA upgrade lands" ;;
    *)
      # name the exit class; the old text listed the code legend in a
      # shape that read as a tally of accounts
      case "${_iGrc}" in
        1) _iGwhy="failed" ;;
        3) _iGwhy="inconsistent: marker or files say converted while an identity is on the box-wide group" ;;
        4) _iGwhy="skipped: busy, frozen, an identity in use such as a logged-in session, or a web group free journal that cannot be read" ;;
        *) _iGwhy="unexpected exit code" ;;
      esac
      _msg "ALRT: instgrp convert ${_USER} returned ${_iGrc} (${_iGwhy}), see /var/log/boa/instgrp.log" ;;
  esac
  # The rest of this run writes with whatever group the account carries now.
  _ACCG=$(_acct_group "${_USER}")
}

# The account's own web group, wg-<account> (instgrp webconvert, delivered by
# BOA.sh.txt), right after the per-instance group on every INIT and UPGRADE
# pass. The tool decides what this pass does: a first conversion only past
# the opt-out (_WEB_GROUP=NO in the octopus cnf), the per-instance group and
# the box's readiness stamp (written while _WEB_GROUP_ARM=YES); phase B only
# on a box with _WEB_GROUP_PHASE_B=YES, held while an outbound share, or a
# site or store outside the account, stands (phase A goes on); nothing on a
# standby. It resumes or verifies what the account already carries.
_satellite_if_web_group() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_web_group $1"
    _debug_proc
  fi
  [ "$1" = "post" ] || return 0
  case "${_STATUS}" in
    INIT|UPGRADE) ;;
    *) return 0 ;;
  esac
  if [ ! -e "/opt/local/bin/instgrp" ] \
    || ! grep -q "^_wg_table() {" /opt/local/bin/instgrp 2> /dev/null; then
    return 0
  fi
  bash /opt/local/bin/instgrp webconvert "${_USER}" --from-octopus
  _wGrc=$?
  # ALRT: is what the octopus report classifier reads; a deferral or a
  # refusal the tool explains is a note
  case "${_wGrc}" in
    0) ;;
    2) _msg "NOTE: instgrp webconvert ${_USER} left web paths in www-data (see /var/log/boa/instgrp.log)" ;;
    5) _msg "NOTE: instgrp webconvert ${_USER} deferred (see /var/log/boa/instgrp.log)" ;;
    6) _msg "NOTE: instgrp webconvert ${_USER} refused or deferred (opted out, a share, a standby, a revert in progress, or the task queue busy), see /var/log/boa/instgrp.log" ;;
    *)
      case "${_wGrc}" in
        1) _wGwhy="failed" ;;
        3) _wGwhy="inconsistent" ;;
        4) _wGwhy="skipped: busy, frozen, or a web group free journal that cannot be read" ;;
        *) _wGwhy="unexpected exit code" ;;
      esac
      _msg "ALRT: instgrp webconvert ${_USER} returned ${_wGrc} (${_wGwhy}), see /var/log/boa/instgrp.log" ;;
  esac
}

_satellite_if_add_ftps_lshell_access() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_add_ftps_lshell_access"
    _debug_proc
  fi
  _USERFTP="${_USER}.ftp"
  _USERFTP_ROOT="/home/${_USERFTP}"
  if [ -e "/usr/bin/mysecureshell" ] && [ -e "/etc/ssh/sftp_config" ]; then
    _PATH_LSHELL="/usr/bin/mysecureshell"
  else
    _PATH_LSHELL="/usr/bin/lshell"
  fi
  # Existence test, not a group-list shape: the old `id -nG =~ users` form
  # would re-enter this branch -- and mint a NEW password for an existing
  # account -- on any box where the identity's group list stops carrying
  # the word 'users' first, which is exactly what a per-instance primary
  # group does. Group grants are re-asserted below, outside this branch.
  if ! getent passwd "${_USERFTP}" > /dev/null 2>&1 \
    || [ ! -d "${_USERFTP_ROOT}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} A: Adding ftps/lshell user"
    fi
    # add user
    find /etc/[a-z]*\.lock -maxdepth 1 -type f -exec rm -f {} \; &> /dev/null
    # -N leaves the primary group to /etc/default/useradd (users); name it
    # explicitly so an account carrying its per-instance group gets that one.
    _acct_new_identity high "${_USER}" \
      useradd -d /home/${_USERFTP} -s ${_PATH_LSHELL} -m -N -r \
      -g ${_ACCG:-users} ${_USERFTP} &> /dev/null
    if ! id -u "${_USERFTP}" > /dev/null 2>&1; then
      _msg "${_STATUS} A: FATAL ERROR: ${_USERFTP} was not made: no system uid free of other accounts' (see /var/log/boa/manage_ltd.incident.log)"
      _msg "${_STATUS} A: FATAL ERROR: Aborting AegirSetupA installer NOW!"
      touch "/opt/tmp/state/.root/${_USER}/status-AegirSetupA-FAIL"
      exit 1
    fi
    # The file which contains the password is private from the start: made
    # 0600 below as a fresh file inside the real log/ (the instance user's),
    # never through a link or a FIFO put at the name
    cd ${_ROOT}/log
    # generate a nice secure password and put it in a file
    _ESC_LUPASS=""
    _LEN_LUPASS=0
    if [ "${_STRONG_PASSWORDS}" = "YES" ]; then
      _PWD_CHARS=64
    elif [ "${_STRONG_PASSWORDS}" = "NO" ]; then
      _PWD_CHARS=32
    else
      _STRONG_PASSWORDS=${_STRONG_PASSWORDS//[^0-9]/}
      if [ ! -z "${_STRONG_PASSWORDS}" ] \
        && [ "${_STRONG_PASSWORDS}" -gt 32 ]; then
        _PWD_CHARS="${_STRONG_PASSWORDS}"
      else
        _PWD_CHARS=32
      fi
      if [ ! -z "${_PWD_CHARS}" ] && [ "${_PWD_CHARS}" -gt 128 ]; then
        _PWD_CHARS=128
      fi
    fi
    if [ "${_STRONG_PASSWORDS}" = "YES" ] || [ "${_PWD_CHARS}" -gt 32 ]; then
      _RANDPASS_TEST=$(randpass -V 2>&1)
      if [[ "${_RANDPASS_TEST}" =~ "alnum" ]]; then
        _ESC_LUPASS=$(randpass "${_PWD_CHARS}" alnum 2>&1)
      else
        _ESC_LUPASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
        _ESC_LUPASS=$(echo -n "${_ESC_LUPASS}" | tr -d "\n" 2>&1)
        _ESC_LUPASS=$(_sanitize_string "${_ESC_LUPASS}" 2>&1)
      fi
      _ESC_LUPASS=$(echo -n "${_ESC_LUPASS}" | tr -d "\n" 2>&1)
      _LEN_LUPASS=$(echo ${#_ESC_LUPASS} 2>&1)
    fi
    if [ -z "${_ESC_LUPASS}" ] || [ "${_LEN_LUPASS}" -lt 9 ]; then
      _ESC_LUPASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
      _ESC_LUPASS=$(echo -n "${_ESC_LUPASS}" | tr -d "\n" 2>&1)
      _ESC_LUPASS=$(_sanitize_string "${_ESC_LUPASS}" 2>&1)
    fi
    echo "${_ESC_LUPASS}" \
      | _acct_in_real_dir "${_ROOT}/log" _satellite_put_stdin_here pass.txt 0600 ""
    # get the password hash via stdin so the plaintext never reaches
    # /proc/<pid>/cmdline; set the hash via chpasswd -e via stdin so the
    # hash never reaches /proc either.
    _salt=$(openssl rand -base64 16 | tr -d '+=' | head -c 16)
    ph=$(printf '%s' "${_ESC_LUPASS}" | mkpasswd -m sha-512 -s -S "${_salt}")
    printf '%s:%s\n' "${_USERFTP}" "${ph}" | chpasswd -e &> /dev/null
    passwd -w 7 -x 90 ${_USERFTP} &> /dev/null
  fi
  # 'users' explicitly supplementary: the binary execute ACL (root:users
  # 0750, lshell included) must survive the move of the primary group to the
  # per-instance group. Lists the identity in the group database whatever its
  # primary group is; a primary 'users' alone is not a listed membership.
  usermod -aG ${_USRG} ${_USERFTP} &> /dev/null
  # www-data (files/ write, settings.php read) until the account's identities
  # have left it for the account's own web group (phase B, _web_group_conv),
  # listed once it holds one.
  _T_WGS=$(_web_group_state "${_USERFTP}")
  [ "$(_web_group_conv "${_USERFTP}" "${_T_WGS}")" = "${_T_WGS##* } B" ] \
    || adduser ${_USERFTP} ${_WEBG} &> /dev/null
  _satellite_wg_grant "${_USERFTP}"
  usermod -aG lshellg ${_USERFTP}
  chsh -s ${_PATH_LSHELL} ${_USERFTP} &> /dev/null
  # Attached files mount = the SINGLE real mountpoint under /mnt (naming-agnostic).
  # Fail-closed: empty when NONE or when MORE THAN ONE is mounted -- multi-mount is
  # unsupported fleet-wide and cannot be disambiguated, so refuse to guess.
  _mntPoint=$(_pd=$(stat -c '%d' /mnt 2>/dev/null); _n=0; _hit=; for _m in /mnt/*; do
    [ -d "${_m}" ] || continue
    if mountpoint -q "${_m}" 2>/dev/null \
      || { [ -n "${_pd}" ] && [ "$(stat -c '%d' "${_m}" 2>/dev/null)" != "${_pd}" ]; }; then
      _hit="${_m}"; _n=$((_n + 1))
    fi
  done; [ "${_n}" -eq 1 ] && printf '%s' "${_hit}"; :) &&
  _MNT_STATIC_FILES="${_mntPoint}/files/${_USER}/static/files"
  # This runs on every pass, not only when the identity was just made, so the
  # section is replaced, never stacked: lshell's parser is strict and refuses
  # the whole file for a user with two [name] sections until the 3-minute
  # worker rewrites it. Written back in place so the file keeps its inode.
  if grep -q "^\[${_USERFTP}\]" /etc/lshell.conf 2> /dev/null; then
    awk -v s="[${_USERFTP}]" '/^\[/ { skip = ($0 == s) } !skip { print }' \
      /etc/lshell.conf > /etc/lshell.conf.tmp \
      && cat /etc/lshell.conf.tmp > /etc/lshell.conf
    rm -f /etc/lshell.conf.tmp
  fi
  echo >> /etc/lshell.conf
  echo "[${_USERFTP}]" >> /etc/lshell.conf
  # The attached-files store is listed only when one is mounted; with none,
  # _mntPoint is empty and the entry would name a path that does not exist.
  _lshPaths="'/opt/user/gems/${_USERFTP}', '/opt/user/npm/${_USERFTP}'"
  [ -n "${_mntPoint}" ] && _lshPaths="${_lshPaths}, '${_MNT_STATIC_FILES}'"
  echo "path : [${_lshPaths}, '${_ROOT}/distro', '${_ROOT}/static', '${_ROOT}/backups', '${_ROOT}/clients']" \
    | fmt -su -w 2500 >> /etc/lshell.conf
  # The login's env_path, the line the ltd worker writes for the main login
  # (_ltd_env_path_line in manage_ltd_users.sh: its copy of the file replaces
  # this one within minutes); nothing on lshell 0.10, which glues the value
  # onto PATH and never checks that a command exists
  if ! lshell --version 2>&1 | grep -q "lshell-0\.10"; then
    echo "env_path : '/opt/local/bin:/usr/local/bin:/usr/bin:/bin:/opt/user/gems/${_USERFTP}/bin:/opt/user/npm/${_USERFTP}/.npm-packages/bin'" \
      >> /etc/lshell.conf
  fi
  # The login's build program's sudo line: a new account's login is made
  # here, after the account's other sudo lines were written.
  _ftpbuild_sudo_line "${_USER}"
}

_satellite_if_add_update_user_symlinks() {
  local _T_N _T_DS
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_add_update_user_symlinks"
    _debug_proc
  fi
  ###---### Add symlink to the sites backups.
  #
  _USERFTP="${_USER}.ftp"
  _USER_HD="/home/${_USERFTP}"
  _USER_DS="${_USER_HD}/.drush"
  _disable_chattr ${_USERFTP}
  if [ ! -L "${_USER_HD}/backups" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} A: Adding symlink to the sites backups"
    fi
    ln -sfn ${_ROOT}/backups ${_USER_HD}/backups
  fi

  ###---### Remove legacy symlinks.
  #
  ### ~/.drush is the main login's (never immutable while this runs): the
  ### names are removed inside the real directory, only where root or the
  ### account's own identities own them (_satellite_unlink_own_here): the
  ### login can rename to .drush, or into it, what another account left
  ### group-writable. What stays joins the NOTE line below.
  _T_DS=$(_acct_in_real_dir "${_USER_DS}" _satellite_unlink_own_here \
    ./drush_make ./registry_rebuild ./clean_missing_modules ./drush_ecl \
    ./make_local ./safe_cache_form_clear ./mydropwizard ./utf8mb4_convert \
    2> /dev/null)$'\n'

  ###---### Add symlinks to the system drush extensions.
  #
  ### ~/.drush and ~/.drush/usr are made real directories (a link put at
  ### either name is removed first) and handed to the main login, and each
  ### link is made, inside the real directory. A ~/.drush or a usr/ another
  ### user owns keeps its owner and mode, and nothing is made or linked in
  ### it; a file or a directory another user owns at a link's name in usr/
  ### stays as it is too, and no link is made inside a directory there
  ### (_satellite_user_ds_link_here). The login then has no link to that
  ### extension until the entry is moved away, and the run goes on; what
  ### stays joins the NOTE line below.
  for _dsX in registry_rebuild clean_missing_modules drupalgeddon \
    drush_ecl safe_cache_form_clear utf8mb4_convert; do
    if [ ! -L "${_USER_DS}/usr/${_dsX}" ] \
      && [ -e "${_ROOT}/.drush/usr/${_dsX}" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "${_STATUS} A: Adding symlink to the system ${_dsX}"
      fi
      [ -L "${_USER_DS}" ] && rm -f "${_USER_DS}"
      mkdir -p "${_USER_DS}"
      _T_N=$(_acct_in_real_dir "${_USER_DS}" \
        _satellite_user_ds_link_here "${_dsX}" 2> /dev/null)
      _T_DS="${_T_DS}${_T_N}"$'\n'
    fi
  done
  _satellite_left_note "${_T_DS}" "in place in ${_USER_DS}"

  ###---### Add symlink to the clients directory.
  #
  if [ ! -L "${_USER_HD}/clients" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} A: Adding symlink to the clients directory"
    fi
    ln -sfn ${_ROOT}/clients ${_USER_HD}/clients
  fi
  _T_N=$(_acct_in_real_dir "${_ROOT}/clients" _satellite_clients_clean_here 2> /dev/null)
  _T_N=$(printf '%s\n' "${_T_N}" | grep -E '^[0-9]+:[0-9]+$' | sort -u | grep -c .)
  if [ "${_T_N}" -gt 0 ]; then
    _msg "${_STATUS} A: NOTE: ${_T_N} entries owned by another user left in place in ${_ROOT}/clients"
  fi
}

_satellite_if_add_update_user_dot_dirs() {
  local _T_N
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_add_update_user_dot_dirs"
    _debug_proc
  fi
  ### The main login's home is never immutable, so every name in it is the
  ### login's: where a directory is missing, a link at the name is removed
  ### first, and the new directory is set up inside the real directory.

  ###---### Create .tmp dir if not exists.
  #
  _USER_TMP="${_USER_HD}/.tmp"
  if [ ! -d "${_USER_TMP}" ]; then
    [ -L "${_USER_TMP}" ] && rm -f "${_USER_TMP}"
    mkdir -p "${_USER_TMP}"
    # what it leaves for another owner is named on a NOTE line
    _T_N=$(_acct_in_real_dir "${_USER_TMP}" _satellite_ftp_tmp_here 2> /dev/null)
    _satellite_left_note "${_T_N}" "in place in ${_USER_TMP}"
  fi

  ###---### Create .ssh dir if not exists.
  #
  _USER_SSH="${_USER_HD}/.ssh"
  if [ ! -d "${_USER_SSH}" ]; then
    [ -L "${_USER_SSH}" ] && rm -f "${_USER_SSH}"
    mkdir -p "${_USER_SSH}"
    # handed over and given its mode only when it is root's or the
    # account's own: another account's directory renamed onto the name
    # between the test above and here keeps its owner and mode
    _T_N=$(_acct_in_real_dir "${_USER_SSH}" \
      _satellite_own_dir_here "${_USERFTP}:${_ACCG:-users}" 700 2> /dev/null)
    _satellite_left_note "${_T_N}" "in place at ${_USER_SSH}"
  fi
  # the main login's own keys: set through a handle inside the real .ssh,
  # never through a link put at a key name or at .ssh; authorized_keys too,
  # which sshd's StrictModes refuses once it is group-writable. Only what
  # root or the account's own identities own: another account's file renamed
  # to a key name, or a .ssh another user owns, keeps its mode and is named
  # on a NOTE line.
  _T_N=$(_acct_in_real_dir "${_USER_SSH}" _satellite_chmod_own_here f 0600 \
    . ./id_rsa ./id_dsa ./authorized_keys ./authorized_keys2)
  _satellite_left_note "${_T_N}" "as they were in ${_USER_SSH}"

  ###---### Create .bazaar dir and conf file if not exist.
  #
  _USER_BZR="${_USER_HD}/.bazaar"
  if [ -x "/usr/local/bin/bzr" ]; then
    if [ ! -e "${_USER_BZR}/bazaar.conf" ]; then
      [ -L "${_USER_BZR}" ] && rm -f "${_USER_BZR}"
      mkdir -p "${_USER_BZR}"
      _acct_in_real_dir "${_USER_BZR}" _satellite_bzr_seed_here \
        "${_USERFTP}:${_ACCG:-users}" &> /dev/null
    fi
  else
    ### removed only where root or the account's own identities own it
    ### (_satellite_rm_own_here): the login can rename to .bazaar a
    ### directory another account left group-writable
    if [ -d "${_USER_BZR}" ]; then
      _T_N=$(_acct_in_real_dir "${_USER_HD}" _satellite_rm_own_here .bazaar)
      _satellite_left_note "${_T_N}" "in place in ${_USER_BZR}"
    fi
  fi

  ###---### Remove not used dot files.
  #
  rm -f ${_USER_HD}/{.profile,.bash_logout,.bash_profile,.bashrc}
}

###---### Reading or creating pass.txt.
#
_satellite_if_read_create_pass_txt() {
  local _pSt
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_read_create_pass_txt"
    _debug_proc
  fi
  if [ "${_HM_ONLY}" = "YES" ]; then
    _DO_NOTHING=YES
  else
    ### The account root and log/ are the instance user's: pass.txt is read
    ### bounded, never through a link or from a FIFO, and written as a fresh
    ### 0600 file (moved: with the old file's owner and mode) inside the
    ### real log/, never through a link put at either name.
    if [ -e "${_ROOT}/pass.txt" ]; then
      _PASWD=$(_satellite_pass_read "${_ROOT}" pass.txt)
      _pSt="$(_acct_in_real_dir "${_ROOT}" _satellite_stat_here pass.txt)" \
        && _acct_read_in "${_ROOT}" pass.txt \
        | _acct_in_real_dir "${_ROOT}/log" _satellite_put_stdin_here \
          pass.txt "${_pSt#* }" "${_pSt%% *}" \
        && rm -f "${_ROOT}/pass.txt"
    elif [ -e "${_ROOT}/log/pass.txt" ]; then
      _PASWD=$(_satellite_pass_read "${_ROOT}/log" pass.txt)
      rm -f ${_ROOT}/pass.txt
    else
      cd ${_ROOT}/log
      _ESC_LUPASS=""
      _LEN_LUPASS=0
      if [ "${_STRONG_PASSWORDS}" = "YES" ]; then
        _PWD_CHARS=64
      elif [ "${_STRONG_PASSWORDS}" = "NO" ]; then
        _PWD_CHARS=32
      else
        _STRONG_PASSWORDS=${_STRONG_PASSWORDS//[^0-9]/}
        if [ ! -z "${_STRONG_PASSWORDS}" ] \
          && [ "${_STRONG_PASSWORDS}" -gt 32 ]; then
          _PWD_CHARS="${_STRONG_PASSWORDS}"
        else
          _PWD_CHARS=32
        fi
        if [ ! -z "${_PWD_CHARS}" ] && [ "${_PWD_CHARS}" -gt 128 ]; then
          _PWD_CHARS=128
        fi
      fi
      if [ "${_STRONG_PASSWORDS}" = "YES" ] || [ "${_PWD_CHARS}" -gt 32 ]; then
        _RANDPASS_TEST=$(randpass -V 2>&1)
        if [[ "${_RANDPASS_TEST}" =~ "alnum" ]]; then
          _ESC_LUPASS=$(randpass "${_PWD_CHARS}" alnum 2>&1)
        else
          _ESC_LUPASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
          _ESC_LUPASS=$(echo -n "${_ESC_LUPASS}" | tr -d "\n" 2>&1)
          _ESC_LUPASS=$(_sanitize_string "${_ESC_LUPASS}" 2>&1)
        fi
        _ESC_LUPASS=$(echo -n "${_ESC_LUPASS}" | tr -d "\n" 2>&1)
        _LEN_LUPASS=$(echo ${#_ESC_LUPASS} 2>&1)
      fi
      if [ -z "${_ESC_LUPASS}" ] || [ "${_LEN_LUPASS}" -lt 9 ]; then
        _ESC_LUPASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
        _ESC_LUPASS=$(echo -n "${_ESC_LUPASS}" | tr -d "\n" 2>&1)
        _ESC_LUPASS=$(_sanitize_string "${_ESC_LUPASS}" 2>&1)
      fi
      echo "${_ESC_LUPASS}" \
        | _acct_in_real_dir "${_ROOT}/log" _satellite_put_stdin_here pass.txt 0600 ""
      # See sibling site above — stdin-based mkpasswd + chpasswd -e keep
      # the plaintext password and the resulting hash out of /proc/PID/cmdline.
      _salt=$(openssl rand -base64 16 | tr -d '+=' | head -c 16)
      ph=$(printf '%s' "${_ESC_LUPASS}" | mkpasswd -m sha-512 -s -S "${_salt}")
      printf '%s:%s\n' "${_USERFTP}" "${ph}" | chpasswd -e &> /dev/null
      _PASWD=$(_satellite_pass_read "${_ROOT}/log" pass.txt)
    fi
  fi
}

#
# Run inside the real platforms/ of the main login: an entry holding fewer
# than two names is moved to /var/backups/ghost by its own name (a link is
# moved as the link).
_satellite_pl_ghosts_here() {
  local _p _n _g
  for _p in ./*; do
    [ -e "${_p}" ] || continue
    _n=$(ls -- "${_p}" 2> /dev/null | wc -l | tr -d "\n")
    [ -n "${_n}" ] && [ "${_n}" -lt "${_LOW_NR}" ] || continue
    _satellite_chattr_all_here -i
    _g="/var/backups/ghost/${_HM_U}/$(date +%y%m%d-%H%M%S)"
    [ -d "${_g}" ] || mkdir -p "${_g}"
    [ "${_DEBUG_MODE}" = "YES" ] && echo "Moving ${_PL_HOME}/${_p#./} to ${_g}"
    mv -f -- "${_p}" "${_g}/"
  done
  return 0
}

#
# Run inside the real distro/ of the instance user: each real revision
# directory gets its keys/ where missing, and one holding fewer than two
# names and untouched for an hour is moved to undo/dist/<stamp>: root makes
# that directory inside the real undo/dist and hands it over, the instance
# user moves its own revision into it. A revision that is a link is left
# alone.
_satellite_distro_ghosts_here() {
  local i _n _s
  for i in ./*; do
    [ -d "${i}" ] && [ ! -L "${i}" ] || continue
    # The account owns distro/ and its entries: never through a planted
    # link (a revision or keys itself), and root's own directory stays
    # root's (the owner and mode it has always had).
    if [ ! -L "${i}" ] && [ ! -e "${i}/keys" ] && [ ! -L "${i}/keys" ]; then
      _acct_in_real_dir "${i}" mkdir -m 0755 ./keys &> /dev/null
    fi
    _n=$(ls -- "${i}" 2> /dev/null | wc -l | tr -d "\n")
    # Age gate, mirroring the nightly copy in night/10-account.sh: an
    # under-populated revision is not a ghost by itself, because an
    # installer creates the new distro/NNN empty and the keys/ mkdir above
    # scores it 1 on its own. This copy runs inside AegirSetupA, i.e. inside
    # the install, so it deliberately carries NO in-flight test -- that
    # would disable it permanently here; the mtime brake is what makes it
    # safe, and a real ghost is stale for hours
    if [ -n "${_n}" ] && [ "${_n}" -lt 2 ] \
      && [ -z "$(find "${i}" -maxdepth 0 -mmin -60 2> /dev/null)" ]; then
      [ "${_DEBUG_MODE}" = "YES" ] && echo "_RevisionTest is ${_n}"
      _s="$(date +%y%m%d-%H%M%S)"
      # the stamp directory handed to the account only when it and every
      # directory above it are root's or the account's own
      _satellite_left_note "$(_acct_in_real_dir "${_usEr}" _satellite_sub_here undo \
        _satellite_sub_here dist _satellite_sub_here "${_s}" \
        _satellite_own_dir_here "${_USER}:${_ACCG:-users}" "" 2> /dev/null)" \
        "in place in ${_usEr}/undo/dist"
      _satellite_as_user "mv -f -- \
        ${_usEr}/distro/$(printf '%q' "${i#./}") \
        ${_usEr}/undo/dist/${_s}/" &> /dev/null
      [ "${_DEBUG_MODE}" = "YES" ] && echo "GHOST revision ${_usEr}/distro/${i#./} detected and moved to ${_usEr}/undo/dist/${_s}/"
    fi
  done
  return 0
}

#
# ./data in the current (pinned) platforms/ moved to /var/backups/ghost.
_satellite_pl_data_here() {
  local _g
  [ -e ./data ] || return 0
  _g="/var/backups/ghost/${_HM_U}/$(date +%y%m%d-%H%M%S)"
  [ -d "${_g}" ] || mkdir -p "${_g}"
  mv -f -- ./data "${_g}/platforms_data"
}

#
# Run inside the real distro/ of the instance user: for each real revision
# directory, the main login's platforms/<revision> (and platforms/ itself,
# a link put at that name removed first) made where missing, and in it the
# link to the revision's keys/ when that is a real directory and one link
# per platform to that platform's sites/, each made inside the real
# directory.
_satellite_distro_links_here() {
  local i _n _p _c
  for i in ./*; do
    [ -d "${i}" ] && [ ! -L "${i}" ] || continue
    _n="${i#./}"
    if [ ! -d "${_PL_HOME}" ]; then
      [ -L "${_PL_HOME}" ] && rm -f "${_PL_HOME}"
      mkdir -p "${_PL_HOME}"
    fi
    _acct_in_real_dir "${_PL_HOME}" _satellite_chattr_all_here -i
    _acct_in_real_dir "${_PL_HOME}" mkdir -p -- "./${_n}"
    if [ -d "${i}/keys" ] && [ ! -L "${i}/keys" ]; then
      _acct_in_real_dir "${_PL_HOME}/${_n}" _satellite_link_new_here \
        "${_usEr}/distro/${_n}/keys" keys
    fi
    _acct_in_real_dir "${_PL_HOME}" _satellite_pl_data_here
    for _p in "${i}"/*; do
      [ -d "${_p}" ] && [ ! -L "${_p}" ] || continue
      [ "${_p##*/}" = "keys" ] && continue
      _c=$(_detect_real_docroot "${_usEr}/distro/${_n}/${_p##*/}")
      [ -n "${_c}" ] && [ -d "${_c}/sites" ] || continue
      _acct_in_real_dir "${_PL_HOME}/${_n}" \
        ln -sfn "${_c}/sites" "./${_p##*/}"
      [ "${_DEBUG_MODE}" = "YES" ] && echo "Fixed ${_p##*/} in ${_n} symlink to ${_c}/sites for ${_HM_U}.ftp"
    done
  done
  return 0
}

###---### Add/Update platforms ftp symlinks.
#
_satellite_if_add_update_user_platforms_symlinks() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_add_update_user_platforms_symlinks"
    _debug_proc
  fi

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Add/Update platforms ftp symlinks"
  fi

  _HM_U="${_USER}"
  _LOW_NR="2"
  _usEr="${_ROOT}"
  _PL_HOME="/home/${_HM_U}.ftp/platforms"

  ### platforms/ in the main login's home and distro/ of the instance user,
  ### and every name in either, can be swapped for a link: each is acted on
  ### inside its real directory, an entry is moved by its own name there,
  ### and a revision is moved into undo/ by the instance user itself.
  _acct_in_real_dir "${_PL_HOME}" _satellite_pl_ghosts_here
  _acct_in_real_dir "${_usEr}/distro" _satellite_distro_ghosts_here
  _acct_in_real_dir "${_usEr}/distro" _satellite_distro_links_here
}

# The host key fingerprints each git service publishes for its SSH server,
# by service and key type. A scanned key is trusted only when its
# fingerprint is the published one. Codebase publishes its RSA key's MD5
# fingerprint only, so its ed25519 key is not taken. Services that publish
# none, or whose bare name serves no SSH (accounts there clone from a
# per-account name), get no line. Change _GIT_HK_SET with this table, so
# every account takes the new set once on its next pass.
_GIT_HK_SET="2026-12-07"
_satellite_git_hk_fp() {
  case "${1} ${2}" in
    "bitbucket.org ssh-ed25519") echo "SHA256:ybgmFkzwOSotHTHLJgHO0QN8L0xErw6vd0VhFA9m3SM" ;;
    "bitbucket.org ssh-rsa") echo "SHA256:46OSHA1Rmj8E8ERTC6xkNcmGOw9oFxYr0WF6zWW8l1E" ;;
    "codebasehq.com ssh-rsa") echo "MD5:2e:db:b6:22:f7:bd:48:f6:da:72:bf:59:d7:75:d7:4e" ;;
    "git.drupal.org ssh-ed25519") echo "SHA256:dPC6RYiFfvVB/epk5s/lisF4jCbOFJnitbYPy6Dsog8" ;;
    "git.drupal.org ssh-rsa") echo "SHA256:Uk7aogRsvRphJsBjM6Q1IQINpOmMyXytdgs9QGqdrCA" ;;
    "github.com ssh-ed25519") echo "SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU" ;;
    "github.com ssh-rsa") echo "SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s" ;;
    "gitlab.com ssh-ed25519") echo "SHA256:eUXGGm1YGsMAS7vkcx6JOJdOGHPem5gQp4taiCfCLB8" ;;
    "gitlab.com ssh-rsa") echo "SHA256:ROQFvPThGrW4RuWLoL9tq9I9zJ42fK4XywyRtbOz/EQ" ;;
  esac
}

# Adds to the account's known_hosts each service's ed25519 and rsa host key
# whose fingerprint is the published one, hashed and appended by the account
# itself; a key already there is not added again and no other line is
# touched. A key that does not match is refused and named. Runs for a new
# key ($1 = new) and once for an existing account. Root's record holds the
# set, the time of the scan and the services that did not answer: only
# those are asked again, and not before _GIT_HK_WAIT seconds have passed,
# so a server that cannot reach them does not wait for them on every pass.
# A new key's scan that left a service silent keeps no time: the next pass
# asks that service once more and the wait starts there, so one short
# network fault does not leave a new account without the keys for a week.
# Removing the record asks all of them on the next pass.
_GIT_HK_WAIT=604800
_satellite_git_hostkeys_seed() {
  local _hkS="/root/.${_USER}.git-hostkeys.txt" _hkD _hkH _hkN _hkT _hkB
  local _hkW _hkE _hkF _hkRs _hkRe _hkRl _hkNow _hkAsk="" _hkOut=""
  _hkNow="$(date +%s)"
  # the record's fields are split on blanks: a time is always written
  [[ "${_hkNow}" =~ ^[1-9][0-9]*$ ]] || _hkNow=0
  if [ "${1}" != "new" ] && [ -f "${_hkS}" ]; then
    read -r _hkRs _hkRe _hkRl < "${_hkS}"
    if [ "${_hkRs}" = "${_GIT_HK_SET}" ]; then
      [ -n "${_hkRl}" ] || return 0
      # a time that cannot be read, or one ahead of the clock, does not wait
      [[ "${_hkRe}" =~ ^[1-9][0-9]{0,11}$ ]] || _hkRe=0
      if [ "${_hkRe}" -le "${_hkNow}" ] \
        && [ "$(( _hkNow - _hkRe ))" -lt "${_GIT_HK_WAIT}" ]; then
        return 0
      fi
      _hkAsk=" ${_hkRl} "
    fi
  fi
  _hkD="$(mktemp -d /tmp/.git-hk.XXXXXX)" || return 0
  for _hkH in bitbucket.org codebasehq.com git.drupal.org github.com gitlab.com; do
    if [ -n "${_hkAsk}" ]; then
      case "${_hkAsk}" in *" ${_hkH} "*) ;; *) continue ;; esac
    fi
    ssh-keyscan -T 10 -H -t ed25519,rsa "${_hkH}" > "${_hkD}/scan" 2> /dev/null
    if [ ! -s "${_hkD}/scan" ]; then
      _hkOut="${_hkOut} ${_hkH}"
      continue
    fi
    while read -r _hkN _hkT _hkB <&3; do
      _hkW="$(_satellite_git_hk_fp "${_hkH}" "${_hkT}")"
      [ -n "${_hkW}" ] && [ -n "${_hkB}" ] || continue
      case "${_hkW}" in
        MD5:*) _hkE=md5 ;;
        *) _hkE=sha256 ;;
      esac
      printf '%s %s %s\n' "${_hkN}" "${_hkT}" "${_hkB}" > "${_hkD}/line"
      _hkF="$(ssh-keygen -l -E "${_hkE}" -f "${_hkD}/line" 2> /dev/null \
        | awk '{print $2}')"
      if [ "${_hkF}" != "${_hkW}" ]; then
        _msg "${_STATUS} A: NOTE: ${_hkH} ${_hkT} host key ${_hkF:-unreadable} is not the published one, not added"
        continue
      fi
      su -s /bin/bash - ${_USER} -c "ssh-keygen -F ${_hkH}" < /dev/null 2> /dev/null \
        | grep -qF " ${_hkB}" && continue
      su -s /bin/bash - ${_USER} -c "cat >> ~/.ssh/known_hosts" \
        &> /dev/null < "${_hkD}/line"
    done 3< "${_hkD}/scan"
  done
  rm -rf "${_hkD}"
  if [ -n "${_hkOut}" ]; then
    if [ "${1}" = "new" ]; then
      _hkNow=0
      _msg "${_STATUS} A: NOTE: no host key answer from${_hkOut}, asked again on the next pass"
    else
      _msg "${_STATUS} A: NOTE: no host key answer from${_hkOut}, asked again after $(( _GIT_HK_WAIT / 86400 )) days"
    fi
  fi
  echo "${_GIT_HK_SET} ${_hkNow}${_hkOut}" > "${_hkS}"
  return 0
}

_satellite_if_add_update_backend_user_dirs_files_clean() {
  local _T_N
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_add_update_backend_user_dirs_files_clean"
    _debug_proc
  fi
  ###---### Create ~/static dir if not exists.
  #
  if [ ! -d "${_ROOT}/static" ]; then
    mkdir -p ${_ROOT}/static
    ln -sfn ${_ROOT}/static /home/${_USERFTP}/static
  fi
  ### static/ is the account's and group-writable: its owner and mode are set
  ### and EMPTY.txt is put inside the real directory, never through a link
  ### put at static or at EMPTY.txt. A directory another user owns, renamed
  ### to static, keeps its owner and mode (_satellite_own_dir_here) and is
  ### named on a NOTE line. On an account still on the box-wide group every
  ### other account's .ftp login is in that group too: the sticky bit keeps
  ### them from renaming or removing what the account's identities and root
  ### put there, control/ first among them.
  _T_SM=02775
  [ "${_ACCG:-users}" = "${_USER}" ] || _T_SM=03775
  _T_N=$(
    _acct_in_real_dir "${_ROOT}/static" _satellite_own_dir_here \
      "${_USER}:${_ACCG:-users}" "${_T_SM}" 2> /dev/null
  )
  _satellite_left_note "${_T_N}" "in place at ${_ROOT}/static"
  # nothing is put into a static that was left as another user's
  [ -n "${_T_N}" ] || _acct_put_in "${_ROOT}/static" EMPTY.txt empty

  ###---### Create ~/.tmp dir if not exists.
  #
  if [ ! -d "${_ROOT}/.tmp" ]; then
    rm -rf ${_ROOT}/.tmp
    mkdir -p ${_ROOT}/.tmp
    _satellite_left_note "$(_acct_in_real_dir "${_ROOT}/.tmp" _satellite_own_dir_here \
      "${_USER}:${_ACCG:-users}" 02775 2> /dev/null)" "in place at ${_ROOT}/.tmp"
  fi

  ###---### Create .ssh dir and keys if not exist, plus the checked
  ###---### known_hosts of the git services for system user.
  #
  local _hkNew=
  if [ ! -e "${_ROOT}/.ssh/id_ed25519.pub" ]; then
    su -s /bin/bash - ${_USER} -c "ssh-keygen -t ed25519 -N '' -f ~/.ssh/id_ed25519" &> /dev/null
    wait
    _hkNew=new
    ### The public key is copied as the instance user's 0644 file: read
    ### bounded from the real .ssh, created exclusively in the real static/,
    ### never through a link put at either name.
    local _pubK
    _pubK="$(_acct_read_in "${_ROOT}/.ssh" id_ed25519.pub)"
    if [ -n "${_pubK}" ]; then
      _acct_in_real_dir "${_ROOT}/static" _acct_pin_here \
        "${_USER}.id_ed25519.pub" "${_pubK}" "${_USER}:${_ACCG:-users}"
    fi
  fi
  if [ -e "${_ROOT}/.ssh/id_ed25519.pub" ]; then
    _satellite_git_hostkeys_seed "${_hkNew}"
  fi

  ###---### Create .bazaar dir and conf file if not exist for system user.
  #
  _SYSTEM_USER_BZR="${_ROOT}/.bazaar"
  if [ -x "/usr/local/bin/bzr" ]; then
    if [ ! -e "${_SYSTEM_USER_BZR}/bazaar.conf" ]; then
      ### a link at .bazaar is removed first, then the directory is seeded
      ### and handed over inside the real directory
      [ -L "${_SYSTEM_USER_BZR}" ] && rm -f "${_SYSTEM_USER_BZR}"
      mkdir -p "${_SYSTEM_USER_BZR}"
      _acct_in_real_dir "${_SYSTEM_USER_BZR}" _satellite_bzr_seed_here \
        "${_USER}:${_ACCG:-users}" &> /dev/null
    fi
  else
    ### removed only where root or the account's own identities own it
    ### (_satellite_rm_own_here), as in the main login's home
    if [ -d "${_SYSTEM_USER_BZR}" ]; then
      _T_N=$(_acct_in_real_dir "${_ROOT}" _satellite_rm_own_here .bazaar)
      _satellite_left_note "${_T_N}" "in place in ${_SYSTEM_USER_BZR}"
    fi
  fi

  ###---### Create other dirs and symlinks if not exist.
  #
  # For two years _QR and _QH were unset here, so this block made /keys (with
  # a /keys/keys self-link) at the root of the filesystem, in group www-data:
  # take it away when it holds nothing but that link.
  if [ -d "/keys" ] && [ ! -L "/keys" ] && [ "$(ls -A /keys 2> /dev/null)" = "keys" ] \
    && [ -L "/keys/keys" ] && [ "$(readlink /keys/keys)" = "/keys" ]; then
    rm -f /keys/keys && rmdir /keys
  fi
  # One that holds more is left in place, but handed back to root and closed
  # (0700), which cuts every login off from all below it: whether its owner
  # is still a *.ftp login, one since removed (no name), or it is still in
  # the web group it was made in. Nothing in BOA reads /keys.
  if [ -d "/keys" ] && [ ! -L "/keys" ]; then
    case "$(stat -c '%U:%G' /keys 2> /dev/null)" in
      root:*|"") ;;
      *.ftp:*|UNKNOWN:*|*:"${_WEBG:-www-data}")
        chown -h root:root /keys
        chmod 0700 /keys
        _msg "NOTE: /keys at the filesystem root is not empty; handed back to root (0700) and left in place"
        ;;
    esac
  fi
  if [ "${_HM_ONLY}" = "YES" ]; then
    _DO_NOTHING=YES
  else
    # The new shared-code platforms lose their robots.txt: inside the real
    # distro/<core>, never through a platform entry the account planted as a
    # link.
    local _qW
    _qW="$(cd -P -- /data/disk 2> /dev/null && /bin/pwd -P)/${_USER}/distro/${_THIS_CORE}"
    if [ -n "${_THIS_CORE}" ]; then
      ( PATH=/usr/local/bin:/usr/bin:/bin
        cd -P -- "${_ROOT}/distro/${_THIS_CORE}" 2> /dev/null \
          && [ "$(/bin/pwd -P)" = "${_qW}" ] || exit 0
        find . -mindepth 2 -maxdepth 2 -name robots.txt ! -type d -delete ) &> /dev/null
    fi
    ### The core and the shared store are the account's during the build:
    ### the profiles are found from inside the real directory (find never
    ### follows a link, the globs did) and edited from the directory find
    ### walked, and each stamp is put as a fresh empty file (as touch made
    ### it), never created through a link put at the name.
    if [ ! -e "${_CORE}/javascript_aggregator.out.txt" ] \
      && [ -e "${_CORE}" ]; then
      _acct_in_real_dir "${_CORE}" env PATH=/usr/local/bin:/usr/bin:/bin \
        find . -mindepth 4 -maxdepth 4 -regextype posix-extended \
        -regex '\./[^/.][^/]*/profiles/[^/.][^/]*/[^/.][^/]*\.profile' \
        -type f -execdir timeout 60 sed -i \
        "s/, 'javascript_aggregator'//g" {} + &> /dev/null
      wait
      _acct_in_real_dir "${_CORE}" _satellite_put_stdin_here \
        javascript_aggregator.out.txt 0644 "" < /dev/null
    fi
  fi

  ###---### Remove not used cache module.
  #
  if [ ! -e "${_D}/000/old_cache.out2.txt" ] && [ -e "${_D}/000" ]; then
    _acct_in_real_dir "${_D_REAL:-${_D}}" \
      env PATH=/usr/local/bin:/usr/bin:/bin \
      find . -mindepth 5 -maxdepth 5 -regextype posix-extended \
      -regex '\./[^/.][^/]*/[^/.][^/]*/profiles/[^/.][^/]*/[^/.][^/]*\.profile' \
      -type f -execdir timeout 60 sed -i \
      -e "s/, 'cache'//g" -e "s/'cache', //g" {} + &> /dev/null
    wait
    _acct_in_real_dir "${_D_REAL:-${_D}}" \
      env PATH=/usr/local/bin:/usr/bin:/bin \
      find . -mindepth 3 -maxdepth 3 -regextype posix-extended \
      -regex '\./[^/.][^/]*/o_contrib/cache' -execdir rm -rf {} + &> /dev/null
    _acct_in_real_dir "${_D}/000" _satellite_put_stdin_here \
      old_cache.out2.txt 0644 "" < /dev/null
  fi
}

#
# The account's new panel answers at /app/ now: status 0. The limited-shell
# worker keeps still for the whole Octopus run, every account of a server in
# one, and its next pass would make the new panel's addresses only after the
# last of them, long after this account's mail. So it is asked here, at the end
# of the account's own pass, for its part for this one account alone
# (_ltd_panel_ui_one). Status 1: no new panel, or no answer yet, and the worker
# goes on with it after the run.
_satellite_panel_ui_now() {
  local _wk="/var/xdrago/manage_ltd_users.sh" _f _o=""
  [ -s "/etc/boa/control/panel-ui.${_USER}.txt" ] || return 1
  if grep -q "^_ltd_panel_ui_one() {" "${_wk}" 2> /dev/null \
    && _f="$(mktemp /run/.panel-ui-now.XXXXXX 2> /dev/null)"; then
    # cron's own environment, none of this pass's settings; the answer comes in
    # a file, as a pipe would wait for whatever a service reload leaves running
    env -i PATH="/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin" HOME=/root \
      timeout 600 bash "${_wk}" panel-ui "${_USER}" < /dev/null > "${_f}" 2>&1
    _o="$(tail -n 1 "${_f}" 2> /dev/null)"
    rm -f -- "${_f}"
  fi
  if [ "${_o}" = "panel-ui ${_USER}: answers" ]; then
    _msg "${_STATUS} A: INFO: the new panel of ${_USER} answers at /app/"
    return 0
  fi
  _msg "${_STATUS} A: NOTE: the new panel of ${_USER} does not answer at /app/ yet, and the email does not say that it is there"
  return 1
}

#
# Mail template $1 as an account reads it that has the new panel ($2 YES) or
# has not (NO). What differs stands in the template in both forms, between
# three lines: @@PANEL-UI-ON@@, the text for an account that has it,
# @@PANEL-UI-OFF@@, the text for one that has not, @@PANEL-UI-END@@. Either
# form can be empty, and there can be any number of such places. No such mark
# is ever printed. Where one of them is not whole or not in its place, everybody
# gets the text for an account that has it not, a mark that cannot be read
# counting as the one due there, and the pass's log says so. A template without
# marks is printed as it is. This is for the upgrade email alone: the welcome
# email is made before the account has a PHP pool, so nothing answers at /app/
# yet, and its one text has to be true with the new panel and without it.
_satellite_mail_panel_ui() {
  if ! grep -q 'PANEL-UI' "${1}" 2> /dev/null; then
    cat "${1}"
    return
  fi
  # read twice: the marks first, then the text
  awk -v on="${2}" '
    BEGIN { due = "ON"; after["ON"] = "OFF"; after["OFF"] = "END"; after["END"] = "ON" }
    NR == FNR {
      if (index($0, "PANEL-UI")) {
        l = $0
        gsub(/^[ \t]+|[ \t\r]+$/, "", l)
        if (l != "@@PANEL-UI-" due "@@") bad = 1
        due = after[due]
      }
      next
    }
    FNR == 1 {
      if (bad || due != "ON") {
        on = "NO"
        print "NOTE: the marks of the new panel in the email template are not whole" > "/dev/stderr"
      }
      due = "ON"
    }
    /^[@ \t]*PANEL-UI[A-Za-z-]*[@ \t\r]*$/ {
      if (index($0, "UI-ON")) due = "ON"
      else if (index($0, "UI-OF")) due = "OFF"
      else if (index($0, "UI-EN")) due = "END"
      s = (due == "ON") ? "YES" : (due == "OFF") ? "NO" : ""
      due = after[due]
      next
    }
    { gsub(/@*PANEL-UI[A-Za-z-]*@*/, "") }
    s == "" || s == on' "${1}" "${1}"
}

###---### Preparing setupmail.txt.
#
_satellite_prepare_setup_email_tpl() {
  local _mW _mT _mU=NO
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_prepare_setup_email_tpl"
    _debug_proc
  fi
  if [ "${_HM_ONLY}" = "YES" ]; then
    _DO_NOTHING=YES
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} A: Preparing setupmail.txt"
    fi
    [ -n "${_MY_OCTO_EMAIL}" ] && _MY_OCTO_EMAIL=${_MY_OCTO_EMAIL//\\\@/\@}
    [ -n "${_CLIENT_EMAIL}" ] && _CLIENT_EMAIL=${_CLIENT_EMAIL//\\\@/\@}
    if [ -e "${_ROOT}/log/setupmail.txt" ] \
      || [ -e "${_ROOT}/log/legacy_setupmail.txt" ] \
      || [ -e "${_ROOT}/log/latest_setupmail.txt" ]; then
      if [ "${_DIST_INSTALL}" = "YES" ]; then
        cd ${_ROOT}/log
        if [ -e "${_ROOT}/log/upgrademail.txt" ]; then
          _acct_in_real_dir "${_ROOT}/log" mv -f -T -- ./upgrademail.txt \
            "./upgrademail-pre-${_THIS_CORE}.txt"
        fi
        ### log/ is the instance user's: the email is rendered in root's own
        ### temp directory and put there once, as a fresh file, never written
        ### through a link or a FIFO put at the name.
        _mW="$(mktemp -d /opt/tmp/.mail-render.XXXXXX 2> /dev/null)"
        _mT="${_mW}/upgrademail.txt"
        _satellite_panel_ui_now && _mU=YES
        if [ -d "${_mW}" ] \
          && cp -af /opt/tmp/boa/aegir/conf/tpl/upgrademail.txt "${_mT}" \
          && _satellite_mail_panel_ui /opt/tmp/boa/aegir/conf/tpl/upgrademail.txt "${_mU}" > "${_mT}"; then
          ### Anchored patterns: an unescaped dot or bare 'dragon' would also
          ### match inside a real instance domain injected by an earlier sed.
          ### The password (the account's log/pass.txt) and the other values
          ### are put in as literal text (_satellite_sed_rep).
          sed -i "s/aegir\.url\.name/$(_satellite_sed_rep "${_DOMAIN}")/g" "${_mT}"
          wait
          sed -i "s/dragon\.ftp/${_USER}.ftp/g" "${_mT}"
          wait
          sed -i "s/FN8rXcQn/$(_satellite_sed_rep "${_PASWD}")/g" "${_mT}"
          wait
          sed -i "s/166\.84\.6\.231/$(_satellite_sed_rep "${_THISHTIP}")/g" "${_mT}"
          wait
          sed -i "s/boa\.version/${_X_VERSION}/g" "${_mT}"
          wait
          _acct_in_real_dir "${_ROOT}/log" _satellite_put_stdin_here \
            upgrademail.txt "$(stat -c %a "${_mT}")" "" < "${_mT}"
        fi
        [ -n "${_mW}" ] && rm -rf -- "${_mW}"
      else
        _SEND_UPGRADE_EMAIL=NO
      fi
    elif [ "${_STATUS}" = "INIT" ]; then
     cd ${_ROOT}/log
     ### Rendered in root's own temp directory and put in log/ once, as the
     ### upgrade email above is.
     _mW="$(mktemp -d /opt/tmp/.mail-render.XXXXXX 2> /dev/null)"
     _mT="${_mW}/setupmail.txt"
     if [ -d "${_mW}" ] \
       && cp -af /opt/tmp/boa/aegir/conf/tpl/setupmail.txt "${_mT}"; then
       ### Anchored patterns: an unescaped dot or bare 'dragon' would also
       ### match inside a real instance domain injected by an earlier sed.
       sed -i "s/aegir\.url\.name/$(_satellite_sed_rep "${_DOMAIN}")/g" "${_mT}"
       wait
       sed -i "s/dragon\.ftp/${_USER}.ftp/g" "${_mT}"
       wait
       sed -i "s/FN8rXcQn/$(_satellite_sed_rep "${_PASWD}")/g" "${_mT}"
       wait
       ### The template placeholder is a real foreign address, so only a
       ### validated IPv4 may replace it; anything else keeps _ipOk=NO and
       ### the GOING LIVE strip below removes the whole section instead.
       _ipOk=NO
       if [ -n "${_THISHTIP}" ]; then
         if [ -e "/usr/bin/sipcalc" ]; then
           _IP_TEST=$(sipcalc ${_THISHTIP} 2>&1)
           [[ ! "${_IP_TEST}" =~ "ERR" ]] && _ipOk=YES
         elif [[ "${_THISHTIP}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
           _ipOk=YES
         fi
       fi
       if [ "${_ipOk}" = "YES" ]; then
         sed -i "s/166\.84\.6\.231/$(_satellite_sed_rep "${_THISHTIP}")/g" "${_mT}"
         wait
       else
         _msg "ALRT: _THISHTIP is empty or invalid; dropping the GOING LIVE section from the welcome email"
       fi
       sed -i "s/boa\.version/${_X_VERSION}/g" "${_mT}"
       wait
       ### FTPS is an opt-in xtra; drop its port line when Pure-FTPd is absent
       ### so the email never advertises a port nothing is listening on.
       if [ ! -e "/usr/local/sbin/pure-ftpd" ]; then
         sed -i "/21 (FTPS/d" "${_mT}"
         wait
       fi
       ### Adminer is guaranteed only where the hosted-aware gate installs it
       ### (hosted systems, or ADM/ALL in _XTRAS_LIST); a self-hosted box
       ### without it would email a database-browser URL that never opens.
       ### Strip the MANAGING YOUR DATABASES section (rule line above the
       ### heading through the line before the next section's rule) when the
       ### app is absent. Bounds are computed from the rendered file, so a
       ### template reflow cannot misdelete; no end rule found = keep.
       if [ ! -e "/var/www/adminer/index.php" ]; then
         _dbHead=$(grep -n '^MANAGING YOUR DATABASES$' "${_mT}" \
           | head -n 1 | cut -d: -f1)
         if [ -n "${_dbHead}" ] && [ "${_dbHead}" -gt 1 ]; then
           _dbTop=$(( _dbHead - 1 ))
           ### Literal 40-dash rule line: mawk has no {n} interval support.
           _dbNext=$(awk -v s="${_dbHead}" 'NR > (s + 1) && /^----------------------------------------$/ { print NR; exit }' \
             "${_mT}")
           if [ -n "${_dbNext}" ] && [ "${_dbNext}" -gt "$(( _dbTop + 2 ))" ]; then
             _dbEnd=$(( _dbNext - 1 ))
             sed -i "${_dbTop},${_dbEnd}d" "${_mT}"
             wait
           fi
         fi
       fi
       ### The template hardcodes the default SSH port; a self-hosted box may
       ### run sshd on a custom _SSH_PORT (hosted boxes are forced to 22).
       ### Substitute both the credentials line (anchored, so the FTPS line
       ### stays untouched) and the /sqladmin unlock wording. Guarded: only a
       ### validated numeric port is written, else the template's 22 stays.
       if [[ "${_SSH_PORT}" =~ ^[0-9]+$ ]] && [ "${_SSH_PORT}" != "22" ]; then
         sed -i "s/^port: 22 /port: ${_SSH_PORT} /" "${_mT}"
         wait
         sed -i "s/(port 22)/(port ${_SSH_PORT})/" "${_mT}"
         wait
       fi
       ### GOING LIVE tells the client to publish this box's address as an
       ### A record; strip the whole section (rule line above the heading
       ### through the section's closing rule line) when there is nothing
       ### publishable: LOCAL-network topologies (RFC1918 never belongs in
       ### client DNS) or an empty/invalid _THISHTIP (the placeholder would
       ### otherwise ship as a real foreign address). Bounds are computed
       ### from the rendered file, so a template reflow cannot misdelete.
       if [ -n "${_LOCAL_NETWORK_IP}" ] || [ "${_ipOk}" != "YES" ]; then
         _glHead=$(grep -n '^GOING LIVE$' "${_mT}" \
           | head -n 1 | cut -d: -f1)
         if [ -n "${_glHead}" ] && [ "${_glHead}" -gt 1 ]; then
           _glTop=$(( _glHead - 1 ))
           ### Literal 40-dash rule line: mawk has no {n} interval support.
           ### Stop BEFORE the next rule line: deleting through it removed
           ### the separator between the preceding section and the sign-off.
           _glNext=$(awk -v s="${_glHead}" 'NR > (s + 1) && /^----------------------------------------$/ { print NR; exit }' \
             "${_mT}")
           if [ -n "${_glNext}" ] && [ "${_glNext}" -gt "$(( _glTop + 2 ))" ]; then
             _glEnd=$(( _glNext - 1 ))
             sed -i "${_glTop},${_glEnd}d" "${_mT}"
             wait
           fi
         fi
       fi
       _acct_in_real_dir "${_ROOT}/log" _satellite_put_stdin_here \
         setupmail.txt "$(stat -c %a "${_mT}")" "" < "${_mT}"
     fi
     [ -n "${_mW}" ] && rm -rf -- "${_mW}"
    fi
  fi
}

###---### Set the client control-panel login (reuse the SSH/FTP identity).
#
_satellite_set_client_login() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_set_client_login"
    _debug_proc
  fi
  if [ "${_STATUS}" != "INIT" ]; then
    return 0
  fi
  if [ -z "${_CLIENT_EMAIL}" ] || [ -z "${_PASWD}" ]; then
    return 0
  fi
  # hosting_client gives the auto-created control-panel account an unusable
  # random password, so first login is impossible without a one-time link.
  # Reuse the shell identity instead: rename the account to ${_USER}.ftp and
  # set its password to the shell password. Matched by _CLIENT_EMAIL; the
  # uid>1 guard keeps the super-admin (uid 1) untouched. Runs as the octopus
  # user via the same drush pattern used above; _PASWD exists by this point.
  # Never fire-and-forget: the welcome email already states this login, so
  # any silent failure (bootstrap, DB, missing user) must become a loud
  # ALRT -- same sentinel pattern as _ensure_hosting_dispatch_enabled.
  local _login_ev _login_fix
  _login_ev="\$u = user_load_by_mail(\"${_CLIENT_EMAIL}\"); if (\$u && \$u->uid > 1 && user_save(\$u, array(\"name\" => \"${_USER}.ftp\", \"pass\" => \"${_PASWD}\"))) { echo \"RENAMED\"; }"
  _login_fix=$(su -s /bin/bash - ${_USER} -c "${_DRUSHCMD} @hostmaster ev '${_login_ev}'" 2>/dev/null)
  if [[ "${_login_fix}" =~ RENAMED ]]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: control-panel login for ${_USER} set to ${_USER}.ftp"
    fi
  else
    _msg "ALRT: control-panel login for ${_USER} was not set"
    _msg "ALRT: welcome email login details for the control panel will be wrong"
  fi
}

###---### Sending setup email.
#
_satellite_send_welcome_email() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_send_welcome_email"
    _debug_proc
  fi
  _MAILX_TEST=$(s-nail -V 2>&1)
  if [ "${_STATUS}" = "INIT" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} A: Sending setup email on init..."
    fi
    _TIME=$(date)
    _Q="Your Ægir Install on ${_TIME} [${_USER}]"
    # one space between words, as the unquoted echo wrote the date
    _acct_put_in "${_ROOT}/log" date-init.txt "${_TIME//  / }"
    ### Historic renders can exist under legacy names; resolve the body
    ### once and use the SAME file for the guard and the send, so the
    ### guard can never pass on a name the send does not read (that
    ### combination mailed an empty credentials email). log/ is the
    ### instance user's: the body is read bounded from the real directory,
    ### never through a link or from a FIFO put at the name.
    _mailSrc=""
    for _mailCand in setupmail.txt legacy_setupmail.txt latest_setupmail.txt; do
      if [ -e "${_ROOT}/log/${_mailCand}" ]; then
        _mailSrc="${_ROOT}/log/${_mailCand}"
        break
      fi
    done
    if [ -n "${_mailSrc}" ]; then
      ### No send-time filter: the mailed body must stay byte-identical to
      ### the on-disk copy the operator is told to fall back to.
      _MAIL_SENT=NO
      if [[ "${_MAILX_TEST}" =~ "built for Linux" ]] \
        && [ -n "${_CLIENT_EMAIL}" ] \
        && _client_mail_hold "${_CLIENT_EMAIL}"; then
        _client_mail_copy "${_MY_OCTO_EMAIL}" "${_CLIENT_EMAIL}"
        if [ -n "${_MAIL_HOLD_COPY}" ]; then
          _acct_read_in "${_ROOT}/log" "${_mailSrc##*/}" \
            | s-nail -S ttycharset=utf-8 -S sendcharsets=utf-8 \
            -b "${_MAIL_HOLD_COPY}" -s "${_Q}${_MAIL_HOLD_SFX}" "${_MAIL_HOLD_RCPT}" \
            && _MAIL_SENT=YES
        else
          _acct_read_in "${_ROOT}/log" "${_mailSrc##*/}" \
            | s-nail -S ttycharset=utf-8 -S sendcharsets=utf-8 \
            -s "${_Q}${_MAIL_HOLD_SFX}" "${_MAIL_HOLD_RCPT}" \
            && _MAIL_SENT=YES
        fi
      fi
      if [ "${_MAIL_SENT}" = "NO" ]; then
        _msg "ALRT: Welcome email for ${_USER} was NOT sent"
        _msg "ALRT: Credentials are in ${_mailSrc}"
      fi
    fi
  else
    ### _SEND_UPGRADE_EMAIL=NO is an operator off-switch for the upgrade
    ### notice only; the INIT welcome email always sends.
    if [ "${_DIST_INSTALL}" = "YES" ] && [ "${_PLATFORMS_ONLY}" = "NO" ] \
      && [ "${_SEND_UPGRADE_EMAIL}" != "NO" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "${_STATUS} A: Resending setup email on upgrade..."
      fi
      _TIME=$(date)
      _Q="[${_X_VERSION}] Ægir Upgrade [${_USER}]"
      _acct_put_in "${_ROOT}/log" "date-upgrade-${_THIS_CORE}.txt" "${_TIME//  / }"
      ### Never fall back to the INIT-time setupmail render: it carries the
      ### original password under a Welcome body, so resending it under an
      ### Upgrade subject would mail stale credentials. No upgrademail.txt
      ### means no send; the trail below says which kind of miss it was.
      _mailBody="${_ROOT}/log/upgrademail.txt"
      _MAIL_SENT=NO
      if [[ "${_MAILX_TEST}" =~ "built for Linux" ]] \
        && [ -e "${_mailBody}" ] \
        && [ -n "${_CLIENT_EMAIL}" ] \
        && _client_mail_hold "${_CLIENT_EMAIL}"; then
        _client_mail_copy "${_MY_OCTO_EMAIL}" "${_CLIENT_EMAIL}"
        if [ -n "${_MAIL_HOLD_COPY}" ]; then
          _acct_read_in "${_ROOT}/log" upgrademail.txt \
            | s-nail -S ttycharset=utf-8 -S sendcharsets=utf-8 \
            -b "${_MAIL_HOLD_COPY}" -s "${_Q}${_MAIL_HOLD_SFX}" "${_MAIL_HOLD_RCPT}" \
            && _MAIL_SENT=YES
        else
          _acct_read_in "${_ROOT}/log" upgrademail.txt \
            | s-nail -S ttycharset=utf-8 -S sendcharsets=utf-8 \
            -s "${_Q}${_MAIL_HOLD_SFX}" "${_MAIL_HOLD_RCPT}" \
            && _MAIL_SENT=YES
        fi
      fi
      if [ "${_MAIL_SENT}" = "NO" ]; then
        ### The upgrade body is rendered only beside an INIT-time setupmail
        ### render (_satellite_prepare_setup_email_tpl), and an account
        ### installed under /root/.silent.update.cnf has none until its
        ### files arrive. With neither file present there was nothing to
        ### send and nothing failed, while an ALRT reports the whole pass
        ### as failed. A missing body beside a setupmail render is a failed
        ### render and a body that did not go out is a failed send: both
        ### stay loud.
        local _mailInit _mailCand
        _mailInit=NO
        for _mailCand in setupmail.txt legacy_setupmail.txt latest_setupmail.txt; do
          [ -e "${_ROOT}/log/${_mailCand}" ] && _mailInit=YES
        done
        if [ ! -e "${_mailBody}" ] && [ "${_mailInit}" = "NO" ]; then
          _msg "NOTE: No upgrade email for ${_USER}: no setup email render exists in ${_ROOT}/log"
        else
          _msg "ALRT: Upgrade email for ${_USER} was NOT sent"
          _msg "ALRT: The intended message body is in ${_mailBody}"
        fi
      fi
    else
      _SEND_UPGRADE_EMAIL=NO
    fi
  fi
}

# aegir2boa's own root state for the account $1 says its db-import, or the
# revert of one, is unfinished: the dispatcher it held aside is still there,
# a hold xmass carried here with a failover from the box the import ran on
# stands (failover-hold) on a box that is no standby, or on any box with $2
# promoted (a standby's own passes never act on it; a promotion's own steps,
# which run before its marker goes, do), a revert marked itself started
# (revert-db.started, cleared only once the revert's dispatcher is back), or
# a step marker of the import stands with neither its done marker nor the
# marker of its hand-back (written right before the import returns the
# dispatcher).
# Root's /var/backups/a2b only: a link on the way reads as no state, and so
# does a state recorded for another account of the name (its uid, or its
# home's inode or birth time, not the account's now; a birth time either
# side does not know is not compared). The record's first line is read
# whether or not a newline ends it; an empty record, or none, is the
# account's own. One text wherever it is defined.
_a2b_import_unfinished() {
  local _b="/var/backups/a2b/${1}" _m _iu="" _ii _ib _n
  case "${1}" in
    ""|*[!a-z0-9-]*) return 1 ;;
  esac
  [ -d "${_b}" ] && [ ! -L "${_b}" ] && [ ! -L /var/backups/a2b ] || return 1
  if [ -f "${_b}/identity" ] && [ ! -L "${_b}/identity" ]; then
    read -r _iu _ii _ib _ < "${_b}/identity"
  fi
  if [ -n "${_iu}" ]; then
    _n=$(stat -c '%i %W' "/data/disk/${1}" 2> /dev/null)
    [ "${_iu}" = "$(id -u "${1}" 2> /dev/null)" ] && [ "${_ii}" = "${_n% *}" ] || return 1
    [ "${_ib}" = "0" ] || [ "${_n#* }" = "0" ] || [ "${_ib}" = "${_n#* }" ] || return 1
  fi
  [ -e "${_b}/held-run-${1}" ] && return 0
  [ -e "${_b}/failover-hold" ] && { [ "${2:-}" = "promoted" ] \
    || { [ ! -e /root/.standby.cnf ] && [ ! -e /root/.standby.prep.cnf ]; }; } \
    && return 0
  [ -d "${_b}/markers" ] && [ ! -L "${_b}/markers" ] || return 1
  [ -e "${_b}/markers/revert-db.started" ] && return 0
  [ -e "${_b}/markers/import.db-import.done" ] && return 1
  [ -e "${_b}/markers/dbimport.12.done" ] && return 1
  for _m in "${_b}"/markers/dbimport.*.done; do
    [ -e "${_m}" ] && return 0
  done
  return 1
}

# Multi-FPM mode by the account's files: tools/le and multi-fpm.info. A
# multi-fpm.info the login deleted from an account whose pools are multi-FPM
# ones (root's /opt/php*/etc/pool.d/<acct>.<NN>.conf) is written back by the
# ltd worker while PHP 7.4 or newer is installed, so it does not take the
# account out of the mode: one pass left it and the next entered it again,
# every pool and nginx reloaded twice, for a file the login cannot keep away.
# $1 = the account's home, $2 = its name.
_fpm_multi_files() {
  local _e _p
  [ -d "${1}/tools/le" ] || return 1
  [ -f "${1}/static/control/multi-fpm.info" ] && return 0
  [ -d "${1}/static/control" ] || return 1
  for _p in /opt/php*/etc/pool.d/"${2}".[0-9]*.conf; do
    [ -f "${_p}" ] || continue
    for _e in 86 85 84 83 82 81 74; do
      [ -x "/opt/php${_e}/bin/php" ] && return 0
    done
    return 1
  done
  return 1
}
# The PHP-FPM mode (multi or single) the ltd worker last made for account $1,
# root's record; nothing without one, and nothing when root's pool files of
# the account do not bear it out (a record an earlier account of the name
# left, or one its removal outlived): multi needs a per-version pool of the
# account, single the account's own pool file.
_fpm_mode_rec() {
  local _f="/var/backups/ltd/fpmcore/${1}.mode.applied" _r="" _p
  [ -f "${_f}" ] && [ ! -L "${_f}" ] || return 0
  { IFS= read -r _r < "${_f}"; } 2> /dev/null
  case "${_r}" in
    multi)
      for _p in /opt/php*/etc/pool.d/"${1}".[0-9]*.conf; do
        [ -f "${_p}" ] && { echo multi; return 0; }
      done
      ;;
    single)
      for _p in /opt/php*/etc/pool.d/"${1}".conf; do
        [ -f "${_p}" ] && { echo single; return 0; }
      done
      ;;
  esac
  return 0
}
# The account's PHP-FPM mode as the ltd worker runs it: the mode it last made,
# else the one its files give. The worker keeps an account in multi-FPM mode
# with multi-fpm.info gone and holds a switch of the account's own for up to
# 15 minutes, and a single pool set up here for such an account would run
# beside its per-version ones.
_sat_fpm_multi() {
  local _r
  _r="$(_fpm_mode_rec "${_USER}")"
  [ "${_r}" = "multi" ] && return 0
  [ "${_r}" = "single" ] && return 1
  _fpm_multi_files "${_ROOT}" "${_USER}"
}
#
# Satellite start.
_satellite_make() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_make"
    _debug_proc
  fi
  export _OS_DIST=$(lsb_release -ar 2>/dev/null | grep -i distributor | cut -s -f2)
  export _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
  if [ -d "/data/all/000" ]; then
    if [ ! -e "/data/all/000/core-v-${_SMALLCORE6_V}.txt" ] \
      || [ ! -e "/data/all/000/core-v-${_SMALLCORE7_V}.txt" ]; then
      export _USE_CURRENT=NO
      export _HOT_SAUCE=YES
      export _HM_ONLY=NO
    fi
  fi

  _tocIncO="${_filIncO}.${_USER}"

  # Refuse to hand off provably broken values: each of these breaks the
  # children unconditionally (paths, mirror fetches, the shared-core prep)
  # and none is a legitimate empty state in any octopus mode
  for _hndVar in _USER _USE_MIR _DOMAIN _HM_DISTRO _ALL_DISTRO \
    _DRUPAL6 _DRUPAL7 _SMALLCORE6_V _SMALLCORE7_V; do
    if [ -z "${!_hndVar}" ]; then
      _msg "FATAL ERROR: ${_hndVar} is empty, child hand-off aborted"
      _msg "FATAL ERROR: Aborting Octopus installer NOW!"
      rm -f /opt/tmp/status-Octopus-FAIL
      touch /opt/tmp/status-Octopus-FAIL
      _clean_pid_exit _satellite_make_env
    fi
  done

  # Each child sources only its own sealed per-spawn include; build the
  # common payload on a private same-dir temp copy of this pass's base
  # (the wrapper's per-user clone on upgrades, the freshly fetched shared
  # include on installs), so the values are never half-written nor
  # readable by other local users
  if [ -e "${_vBs}/${_tocIncO}" ]; then
    _incBase="${_vBs}/${_tocIncO}"
  elif [ -e "${_vBs}/${_filIncO}" ]; then
    _incBase="${_vBs}/${_filIncO}"
  else
    _msg "FATAL ERROR: ${_vBs}/${_filIncO} is missing"
    _msg "FATAL ERROR: Aborting Octopus installer NOW!"
    rm -f /opt/tmp/status-Octopus-FAIL
    touch /opt/tmp/status-Octopus-FAIL
    _clean_pid_exit _satellite_make_inc
  fi
  _tmpIncO="${_vBs}/.${_tocIncO}.tmp"
  rm -f ${_tmpIncO}
  cp -af ${_incBase} ${_tmpIncO}
  chmod 0600 ${_tmpIncO}
  _writeTo="${_tmpIncO}"

  # Never serialize an empty PHP version: these appends shadow the
  # template's shipped default, so an empty value here would reach the
  # su'd child as-is and break its version branch table
  if [ -z "${_PHP_CLI_VERSION}" ]; then
    _cliPhpBin=$(readlink -f /usr/bin/php 2>/dev/null)
    _cliPhpNum="${_cliPhpBin%/bin/php}"
    _cliPhpNum="${_cliPhpNum##*php}"
    if [ -n "${_cliPhpNum}" ] && [ -x "/opt/php${_cliPhpNum}/bin/php" ]; then
      _PHP_CLI_VERSION="${_cliPhpNum:0:1}.${_cliPhpNum:1}"
    else
      for _fbV in 84 85 86 83 82 81 80 74; do
        if [ -x "/opt/php${_fbV}/bin/php" ]; then
          _PHP_CLI_VERSION="${_fbV:0:1}.${_fbV:1}"
          break
        fi
      done
    fi
    if [ -z "${_PHP_CLI_VERSION}" ]; then
      _PHP_CLI_VERSION=8.4
    fi
  fi
  if [ -z "${_PHP_FPM_VERSION}" ]; then
    _PHP_FPM_VERSION="${_PHP_CLI_VERSION}"
  fi

  export _xSrl=588922proT01
  export _X_VERSION="${_X_VERSION}"

  echo "export _AEGIR_VERSION=\"${_AEGIR_VERSION}\""         >> ${_writeTo}
  echo "export _AEGIR_XTS_VRN=\"${_tRee}\""                  >> ${_writeTo}
  echo "export _ALL_DISTRO=\"${_ALL_DISTRO}\""               >> ${_writeTo}
  echo "export _AUTOPILOT=\"${_AUTOPILOT}\""                 >> ${_writeTo}
  echo "export _BRANCH_BOA=\"${_BRANCH_BOA}\""               >> ${_writeTo}
  echo "export _BRANCH_PRN=\"${_BRANCH_PRN}\""               >> ${_writeTo}
  # Values the account's own files or directory names can carry (log/*.txt,
  # distro/ names) are written quoted for the shell, never inside bare
  # double quotes: the children source this include, AegirSetupA as root.
  _satellite_inc_put _CLIENT_CORES
  _satellite_inc_put _CLIENT_EMAIL
  _satellite_inc_put _CLIENT_OPTION
  echo "export _DEBUG_MODE=\"${_DEBUG_MODE}\""               >> ${_writeTo}
  echo "export _DISTRO=\"${_DISTRO}\""                       >> ${_writeTo}
  _satellite_inc_put _DOMAIN

  echo "export _DRUPAL6=\"${_DRUPAL6}\""                     >> ${_writeTo}
  echo "export _DRUPAL6_D=\"${_DRUPAL6}-dev\""               >> ${_writeTo}
  echo "export _DRUPAL6_P=\"${_DRUPAL6}-prod\""              >> ${_writeTo}
  echo "export _DRUPAL6_S=\"${_DRUPAL6}-stage\""             >> ${_writeTo}

  echo "export _DRUPAL7=\"${_DRUPAL7}\""                     >> ${_writeTo}
  echo "export _DRUPAL7_D=\"${_DRUPAL7}-dev\""               >> ${_writeTo}
  echo "export _DRUPAL7_P=\"${_DRUPAL7}-prod\""              >> ${_writeTo}
  echo "export _DRUPAL7_S=\"${_DRUPAL7}-stage\""             >> ${_writeTo}

  echo "export _DRUPAL9=\"${_DRUPAL9}\""                     >> ${_writeTo}
  echo "export _DRUPAL9_D=\"${_DRUPAL9}-dev\""               >> ${_writeTo}
  echo "export _DRUPAL9_P=\"${_DRUPAL9}-prod\""              >> ${_writeTo}
  echo "export _DRUPAL9_S=\"${_DRUPAL9}-stage\""             >> ${_writeTo}

  echo "export _DRUPAL10_0=\"${_DRUPAL10_0}\""               >> ${_writeTo}
  echo "export _DRUPAL10_0_D=\"${_DRUPAL10_0}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL10_0_P=\"${_DRUPAL10_0}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL10_0_S=\"${_DRUPAL10_0}-stage\""       >> ${_writeTo}

  echo "export _DRUPAL10_1=\"${_DRUPAL10_1}\""               >> ${_writeTo}
  echo "export _DRUPAL10_1_D=\"${_DRUPAL10_1}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL10_1_P=\"${_DRUPAL10_1}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL10_1_S=\"${_DRUPAL10_1}-stage\""       >> ${_writeTo}

  echo "export _DRUPAL10_2=\"${_DRUPAL10_2}\""               >> ${_writeTo}
  echo "export _DRUPAL10_2_D=\"${_DRUPAL10_2}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL10_2_P=\"${_DRUPAL10_2}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL10_2_S=\"${_DRUPAL10_2}-stage\""       >> ${_writeTo}

  echo "export _DRUPAL10_3=\"${_DRUPAL10_3}\""               >> ${_writeTo}
  echo "export _DRUPAL10_3_D=\"${_DRUPAL10_3}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL10_3_P=\"${_DRUPAL10_3}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL10_3_S=\"${_DRUPAL10_3}-stage\""       >> ${_writeTo}

  echo "export _DRUPAL10_4=\"${_DRUPAL10_4}\""               >> ${_writeTo}
  echo "export _DRUPAL10_4_D=\"${_DRUPAL10_4}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL10_4_P=\"${_DRUPAL10_4}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL10_4_S=\"${_DRUPAL10_4}-stage\""       >> ${_writeTo}

  echo "export _DRUPAL10_5=\"${_DRUPAL10_5}\""               >> ${_writeTo}
  echo "export _DRUPAL10_5_D=\"${_DRUPAL10_5}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL10_5_P=\"${_DRUPAL10_5}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL10_5_S=\"${_DRUPAL10_5}-stage\""       >> ${_writeTo}

  echo "export _DRUPAL10_6=\"${_DRUPAL10_6}\""               >> ${_writeTo}
  echo "export _DRUPAL10_6_D=\"${_DRUPAL10_6}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL10_6_P=\"${_DRUPAL10_6}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL10_6_S=\"${_DRUPAL10_6}-stage\""       >> ${_writeTo}

  echo "export _DRUPAL11_1=\"${_DRUPAL11_1}\""               >> ${_writeTo}
  echo "export _DRUPAL11_1_D=\"${_DRUPAL11_1}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL11_1_P=\"${_DRUPAL11_1}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL11_1_S=\"${_DRUPAL11_1}-stage\""       >> ${_writeTo}

  echo "export _DRUPAL11_2=\"${_DRUPAL11_2}\""               >> ${_writeTo}
  echo "export _DRUPAL11_2_D=\"${_DRUPAL11_2}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL11_2_P=\"${_DRUPAL11_2}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL11_2_S=\"${_DRUPAL11_2}-stage\""       >> ${_writeTo}

  echo "export _DRUPAL11_3=\"${_DRUPAL11_3}\""               >> ${_writeTo}
  echo "export _DRUPAL11_3_D=\"${_DRUPAL11_3}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL11_3_P=\"${_DRUPAL11_3}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL11_3_S=\"${_DRUPAL11_3}-stage\""       >> ${_writeTo}

  echo "export _DRUPAL11_4=\"${_DRUPAL11_4}\""               >> ${_writeTo}
  echo "export _DRUPAL11_4_D=\"${_DRUPAL11_4}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL11_4_P=\"${_DRUPAL11_4}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL11_4_S=\"${_DRUPAL11_4}-stage\""       >> ${_writeTo}

  echo "export _DRUPAL11_5=\"${_DRUPAL11_5}\""               >> ${_writeTo}
  echo "export _DRUPAL11_5_D=\"${_DRUPAL11_5}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL11_5_P=\"${_DRUPAL11_5}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL11_5_S=\"${_DRUPAL11_5}-stage\""       >> ${_writeTo}

  echo "export _DRUPAL12_0=\"${_DRUPAL12_0}\""               >> ${_writeTo}
  echo "export _DRUPAL12_0_D=\"${_DRUPAL12_0}-dev\""         >> ${_writeTo}
  echo "export _DRUPAL12_0_P=\"${_DRUPAL12_0}-prod\""        >> ${_writeTo}
  echo "export _DRUPAL12_0_S=\"${_DRUPAL12_0}-stage\""       >> ${_writeTo}

  # Resolve the newest Backdrop version from the mirror stamp so platforms track
  # the latest release without a hardcoded pin (fallback: _BACKDROP_V_FALLBACK);
  # the platform build fetches the matching versioned backdrop-<ver>.tar.gz.
  # A missing or malformed stamp (a mirror can answer a missing path with a
  # page, which tr would turn into a long run of digits) takes the fallback.
  _bdrVrn=$(_satellite_stamp core/backdrop.txt \
    | head -n 1 | tr -cd '0-9.')
  [[ "${_bdrVrn}" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || _bdrVrn="${_BACKDROP_V_FALLBACK}"
  echo "export _BACKDROP_V=\"${_bdrVrn}\""                   >> ${_writeTo}
  echo "export _BACKDROP=\"backdrop-${_bdrVrn}\""            >> ${_writeTo}
  echo "export _BACKDROP_D=\"backdrop-${_bdrVrn}-dev\""      >> ${_writeTo}
  echo "export _BACKDROP_P=\"backdrop-${_bdrVrn}-prod\""     >> ${_writeTo}
  echo "export _BACKDROP_S=\"backdrop-${_bdrVrn}-stage\""    >> ${_writeTo}
  # The su'd child installers (AegirSetupC.sh.txt) source ONLY this env include,
  # not the root .octopus.cnf where the operator sets _BACKDROP_SUPPORT, so the
  # gate must be carried here too -- else the child BDR build arm
  # ([ "${_BACKDROP_SUPPORT}" = "YES" ]) is permanently dead and Backdrop
  # platforms never auto-build. Fail-closed: NO/empty keeps the gate shut.
  echo "export _BACKDROP_SUPPORT=\"${_BACKDROP_SUPPORT}\""   >> ${_writeTo}

  # Backdrop with CiviCRM (BDC): both versions in its platform name come from the
  # one stamp staticbuild publishes after the tarball, distro/civicrm_backdrop.txt
  # (a <civicrm>-<backdrop> pair), never one from it and one from backdrop.txt,
  # which moves on its own. A missing or malformed stamp (a mirror can answer a
  # missing path with a page) takes the fallback pair whole.
  _bdcVrn=$(_satellite_stamp distro/civicrm_backdrop.txt \
    | head -n 1 | tr -cd '0-9.-')
  [[ "${_bdcVrn}" =~ ^[0-9]+(\.[0-9]+)+-[0-9]+(\.[0-9]+)+$ ]] || _bdcVrn="${_BDC_V_FALLBACK}"
  echo "export _BDC_V=\"${_bdcVrn%-*}\""                     >> ${_writeTo}
  echo "export _BDC_CORE_V=\"${_bdcVrn#*-}\""                >> ${_writeTo}

  # Resolve the newest Grav version from the mirror stamp so platforms track
  # the latest official admin-bundle release without a hardcoded pin
  # (fallback: _GRAV_V_FALLBACK); the platform build fetches the matching
  # versioned grav-<ver>.tar.gz.
  # A missing or malformed stamp takes the fallback, as for Backdrop above.
  _gravVrn=$(_satellite_stamp core/grav.txt \
    | head -n 1 | tr -cd '0-9.')
  [[ "${_gravVrn}" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || _gravVrn="${_GRAV_V_FALLBACK}"
  echo "export _GRAV_V=\"${_gravVrn}\""                      >> ${_writeTo}
  echo "export _GRAV=\"grav-${_gravVrn}\""                   >> ${_writeTo}
  echo "export _GRAV_D=\"grav-${_gravVrn}-dev\""             >> ${_writeTo}
  echo "export _GRAV_P=\"grav-${_gravVrn}-prod\""            >> ${_writeTo}
  echo "export _GRAV_S=\"grav-${_gravVrn}-stage\""           >> ${_writeTo}
  # Same sealed-include contract as _BACKDROP_SUPPORT above: the su'd child
  # installers source ONLY this env include, so the child GRV build arm reads
  # the gate from here. Fail-closed: NO/empty keeps the gate shut.
  echo "export _GRAV_SUPPORT=\"${_GRAV_SUPPORT}\""           >> ${_writeTo}

  # Resolve the newest Textpattern version from the mirror stamp so platforms
  # track the latest stable release without a hardcoded pin (fallback:
  # _TXP_V_FALLBACK); the platform build fetches the matching versioned
  # textpattern-<ver>.tar.gz. Stable releases are tags on main; the mirror's
  # textpattern.txt is published LAST by staticbuild, so a version resolved
  # here always has its artefacts already on the mirror.
  # A missing or malformed stamp takes the fallback, as for Backdrop above.
  _txpVrn=$(_satellite_stamp core/textpattern.txt \
    | head -n 1 | tr -cd '0-9.')
  [[ "${_txpVrn}" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || _txpVrn="${_TXP_V_FALLBACK}"
  echo "export _TXP_V=\"${_txpVrn}\""                        >> ${_writeTo}
  echo "export _TXP=\"textpattern-${_txpVrn}\""              >> ${_writeTo}
  echo "export _TXP_D=\"textpattern-${_txpVrn}-dev\""        >> ${_writeTo}
  echo "export _TXP_P=\"textpattern-${_txpVrn}-prod\""       >> ${_writeTo}
  echo "export _TXP_S=\"textpattern-${_txpVrn}-stage\""      >> ${_writeTo}
  # Same reason as the two gates above: the su'd child installers source ONLY
  # this env include, never the root .octopus.cnf where the operator sets the
  # gate, so an unpropagated _TXP_SUPPORT is permanently dead in the child.
  # Fail-closed: NO/empty keeps the gate shut.
  echo "export _TXP_SUPPORT=\"${_TXP_SUPPORT}\""             >> ${_writeTo}
  # The same for the static copies of retired sites: child B reads it here.
  echo "export _STATIC_COPIES=\"${_STATIC_COPIES}\""         >> ${_writeTo}
  # And for the panel's interface; the key it needs is root's and never here.
  echo "export _PANEL_API=\"${_PANEL_API:-NO}\""             >> ${_writeTo}
  # The new panel beside it, whose permission and link child B gives and takes.
  echo "export _PANEL_UI=\"${_PANEL_UI:-NO}\""               >> ${_writeTo}
  # Whether this is a hosted system, where both are on by default: child B runs
  # as the account, which cannot read every sign of one.
  _if_hosted_sys
  echo "export _PANEL_UI_HOSTED=\"${_hostedSys}\""           >> ${_writeTo}
  # The second step of the panel's sign-in. A file that lost the line must not
  # take it away from the accounts, so no line is passed on as no word, never
  # as the NO of the settings file.
  if ! grep -aqE '^[[:space:]]*(export[[:space:]]+)?_PANEL_TWO_FACTOR=' "${_octCnf}" 2> /dev/null; then
    _PANEL_TWO_FACTOR=""
  fi
  echo "export _PANEL_TWO_FACTOR=\"$(printf '%s' "${_PANEL_TWO_FACTOR}" | tr -cd 'A-Za-z0-9_-' | cut -c1-32)\"" >> ${_writeTo}

  echo "export _DRUSH_VERSION=\"${_DRUSH_VERSION}\""         >> ${_writeTo}
  echo "export _F_TIME=\"${_F_TIME}\""                       >> ${_writeTo}
  echo "export _HM_DISTRO=\"${_HM_DISTRO}\""                 >> ${_writeTo}
  echo "export _HM_ONLY=\"${_HM_ONLY}\""                     >> ${_writeTo}
  echo "export _HOT_SAUCE=\"${_HOT_SAUCE}\""                 >> ${_writeTo}
  echo "export _LAST_ALL=\"${_LAST_ALL}\""                   >> ${_writeTo}
  _satellite_inc_put _LAST_HMR
  _satellite_inc_put _LASTNUM
  # The children must know a LOCAL-network topology to keep RFC1918
  # addresses out of the rendered welcome email's DNS guidance.
  echo "export _LOCAL_NETWORK_IP=\"${_LOCAL_NETWORK_IP}\""   >> ${_writeTo}
  echo "export _MY_OCTO_EMAIL=\"${_MY_OCTO_EMAIL}\""         >> ${_writeTo}
  echo "export _MY_OWNIP=\"${_MY_OWNIP}\""                   >> ${_writeTo}
  echo "export _NOW=\"${_NOW}\""                             >> ${_writeTo}
  echo "export _OS_DIST=\"${_OS_DIST}\""                     >> ${_writeTo}
  echo "export _OS_CODE=\"${_OS_CODE}\""                     >> ${_writeTo}
  _satellite_inc_put _PHP_CLI_VERSION
  _satellite_inc_put _PHP_FPM_VERSION
  # the control panel's own PHP switches, read from the box cnf the children
  # cannot read (/root is theirs to see only through this sealed include)
  _satellite_hm_switches
  _satellite_inc_put _HM_CLI_FLOOR
  _satellite_inc_put _HM_FPM_POOL
  _satellite_inc_put _HM_FPM_VERSION
  _satellite_hm_pool_php
  _satellite_inc_put _HM_POOL_PHP
  echo "export _PLATFORMS_LIST=\"${_PLATFORMS_LIST}\""       >> ${_writeTo}
  echo "export _PLATFORMS_ONLY=\"${_PLATFORMS_ONLY}\""       >> ${_writeTo}
  echo "export _PURGE_MODE=\"${_PURGE_MODE}\""               >> ${_writeTo}
  echo "export _REDIS_C_VERSION=\"${_REDIS_C_VERSION}\""     >> ${_writeTo}
  echo "export _REDIS_L_VERSION=\"${_REDIS_L_VERSION}\""     >> ${_writeTo}
  echo "export _REDIS_N_VERSION=\"${_REDIS_N_VERSION}\""     >> ${_writeTo}
  echo "export _REDIS_T_VERSION=\"${_REDIS_T_VERSION}\""     >> ${_writeTo}
  echo "export _REDIS_E_VERSION=\"${_REDIS_E_VERSION}\""     >> ${_writeTo}
  echo "export _REDIS_B_VERSION=\"${_REDIS_B_VERSION}\""     >> ${_writeTo}
  echo "export _REDIS_W_VERSION=\"${_REDIS_W_VERSION}\""     >> ${_writeTo}
  echo "export _SERIES_RESULT=\"${_SERIES_RESULT}\""         >> ${_writeTo}

  echo "export _SMALLCORE10_0_V=\"${_SMALLCORE10_0_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE10_1_V=\"${_SMALLCORE10_1_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE10_2_V=\"${_SMALLCORE10_2_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE10_3_V=\"${_SMALLCORE10_3_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE10_4_V=\"${_SMALLCORE10_4_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE10_5_V=\"${_SMALLCORE10_5_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE10_6_V=\"${_SMALLCORE10_6_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE11_1_V=\"${_SMALLCORE11_1_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE11_2_V=\"${_SMALLCORE11_2_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE11_3_V=\"${_SMALLCORE11_3_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE11_4_V=\"${_SMALLCORE11_4_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE11_5_V=\"${_SMALLCORE11_5_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE12_0_V=\"${_SMALLCORE12_0_V}\""     >> ${_writeTo}
  echo "export _SMALLCORE6_V=\"${_SMALLCORE6_V}\""           >> ${_writeTo}
  echo "export _SMALLCORE7_V=\"${_SMALLCORE7_V}\""           >> ${_writeTo}
  echo "export _SMALLCORE9_V=\"${_SMALLCORE9_V}\""           >> ${_writeTo}

  echo "export _SPINNER=\"${_SPINNER}\""                     >> ${_writeTo}
  # The emailed SSH port must be what sshd actually serves, never only a
  # declared value: hosted boxes and a failed sshd -t validation force 22
  # while the barracuda cnf may still say otherwise. Prefer the live sshd
  # config, fall back to the cnf (inline comments stripped, never sourced
  # -- sourcing a cnf slice resets config vars), then 22. Only a validated
  # numeric value is handed off, so the email fails safe to the template's
  # default.
  # The keyword's case varies by build (OpenSSH 10.5 prints "Port 22").
  _sshPrt=$(/usr/sbin/sshd -T 2>/dev/null | awk 'tolower($1) == "port" {print $2; exit}')
  if [[ ! "${_sshPrt}" =~ ^[0-9]+$ ]]; then
    _sshPrt=$(sed -n 's/^_SSH_PORT=//p' /root/.barracuda.cnf 2>/dev/null \
      | tail -n 1 | sed 's/[[:space:]]*#.*$//' | tr -d '" ')
  fi
  [[ "${_sshPrt}" =~ ^[0-9]+$ ]] || _sshPrt=22
  echo "export _SSH_PORT=\"${_sshPrt}\""                     >> ${_writeTo}
  echo "export _STRONG_PASSWORDS=\"${_STRONG_PASSWORDS}\""   >> ${_writeTo}
  echo "export _T_BUILD=\"${_T_BUILD}\""                     >> ${_writeTo}
  echo "export _THIS_DB_HOST=\"${_THIS_DB_HOST}\""           >> ${_writeTo}
  echo "export _THIS_DB_PORT=\"${_THIS_DB_PORT}\""           >> ${_writeTo}
  echo "export _OS_DIST=\"${_OS_DIST}\""                     >> ${_writeTo}
  echo "export _OS_CODE=\"${_OS_CODE}\""                     >> ${_writeTo}
  echo "export _THISHTIP=\"${_THISHTIP}\""                   >> ${_writeTo}
  echo "export _TODAY=\"${_TODAY}\""                         >> ${_writeTo}
  echo "export _USE_CURRENT=\"${_USE_CURRENT}\""             >> ${_writeTo}
  echo "export _USE_MIR=\"${_USE_MIR}\""                     >> ${_writeTo}
  echo "export _USER=\"${_USER}\""                           >> ${_writeTo}
  echo "export _USRG=\"${_USRG}\""                           >> ${_writeTo}
  echo "export _ACCG=\"${_ACCG}\""                           >> ${_writeTo}
  echo "export _INSTANCE_GROUP=\"${_INSTANCE_GROUP:-YES}\""    >> ${_writeTo}
  # The upgrade notice is sent by the stage A child, which sees only this
  # include: without the line the instance's NO never reached the send and
  # the switch did nothing. Only an exact NO is handed on, so a mistyped
  # value can never silence the notice.
  if [ "${_SEND_UPGRADE_EMAIL}" = "NO" ]; then
    echo "export _SEND_UPGRADE_EMAIL=\"NO\""                    >> ${_writeTo}
  else
    echo "export _SEND_UPGRADE_EMAIL=\"YES\""                   >> ${_writeTo}
  fi
  echo "export _WEBG=\"${_WEBG}\""                           >> ${_writeTo}
  echo "export _xSrl=\"${_xSrl}\""                           >> ${_writeTo}
  echo "export _X_VERSION=\"${_X_VERSION}\""                 >> ${_writeTo}

  # The phpNN.info instant markers steer every websh-dispatched CLI run,
  # but the platforms build child never passes through websh: it is
  # spawned as an explicit /bin/bash and takes its PHP purely from the
  # _PHP_CLI_VERSION serialized above, so only cli.info used to reach a
  # build. Resolve the markers here, at the producer, with websh's exact
  # rule -- highest marked-and-installed version wins, overriding the
  # cli.info-derived value while the marker exists -- and hand the
  # result to AegirSetupC alone via its sealed copy below. A/B keep the
  # cli.info value: the hostmaster leg must never follow client markers,
  # and the durable pins (drush shebang, launcher, octopus cnf) stay
  # cli.info-based so removing the marker leaves no trace. A and B then
  # raise their own _T_CLI to the panel floor (_HM_CLI_FLOOR, through
  # _satellite_hm_cli_bin), which touches the hostmaster leg alone. The forced
  # path_alias_cache 5.6 pin also outranks markers -- that pin exists
  # because a newer CLI breaks such platforms.
  _MRK_CLI_VERSION=
  _MRK_HM_PLR=
  if [ -e "${_ROOT}/.drush/hostmaster.alias.drushrc.php" ]; then
    _MRK_HM_PLR=$(_satellite_hm_alias_get "root'")
  fi
  if [ -z "${_MRK_HM_PLR}" ] \
    || [ ! -e "${_MRK_HM_PLR}/modules/path_alias_cache" ] \
    || [ ! -x "/opt/tools/drush/8/drush/drush.php" ] \
    || [ ! -x "/opt/php56/bin/php" ]; then
    for _mrkV in 56 70 71 72 73 74 80 81 82 83 84 85 86; do
      if _sat_ctrl_has "php${_mrkV}.info" \
        && [ -x "/opt/php${_mrkV}/bin/php" ]; then
        _MRK_CLI_VERSION="${_mrkV:0:1}.${_mrkV:1}"
      fi
    done
  fi
  if [ "${_MRK_CLI_VERSION}" = "${_PHP_CLI_VERSION}" ]; then
    _MRK_CLI_VERSION=
  fi
  if [ -n "${_MRK_CLI_VERSION}" ]; then
    _msg "VARS: Platforms build php-cli follows marker ${_MRK_CLI_VERSION} (cli.info ${_PHP_CLI_VERSION})"
  fi

  # Fan the common payload out to one sealed single-consumer include per
  # child, atomically, 0600, owned by the identity that sources it
  # (AegirSetupA runs as root; B/C run su'd as the instance user). The
  # per-user octopus.sh.cnf.<user> stays the wrapper-managed root channel
  # and no longer carries these appends. The seal must stay the LAST
  # line: each child asserts it after sourcing, so a truncated append
  # sequence or a foreign include is detected, not used.
  for _hndChd in AegirSetupA AegirSetupB AegirSetupC; do
    _hndTmp="${_vBs}/.${_tocIncO}.${_hndChd}.tmp"
    rm -f ${_hndTmp}
    cp -af ${_tmpIncO} ${_hndTmp}
    if [ "${_hndChd}" = "AegirSetupC" ] && [ -n "${_MRK_CLI_VERSION}" ]; then
      echo "export _PHP_CLI_VERSION=\"${_MRK_CLI_VERSION}\"" >> ${_hndTmp}
    fi
    echo "export _HANDOFF_SEAL=\"${_hndChd}\"" >> ${_hndTmp}
    if [ "${_hndChd}" = "AegirSetupA" ]; then
      chown root:root ${_hndTmp} &> /dev/null
    else
      chown ${_USER}:${_USRG} ${_hndTmp} &> /dev/null
    fi
    chmod 0600 ${_hndTmp}
    mv -f ${_hndTmp} ${_vBs}/${_tocIncO}.${_hndChd}
  done
  rm -f ${_tmpIncO}

  _THISHOST="${_hName}"
  if [ -e "/usr/bin/sipcalc" ]; then
    if [ -z "${_THISHTIP}" ]; then
      _LOC_DOM="${_THISHOST}"
      _find_correct_ip
      _THISHTIP="${_LOC_IP}"
    fi
    _IP_TEST=$(sipcalc ${_THISHTIP} 2>&1)
    if [[ "${_IP_TEST}" =~ "ERR" ]]; then
      _IP_TEST_RESULT=FAIL
      _LOCAL_THISHTIP=all
    else
      _IP_TEST_RESULT=OK
      _LOCAL_THISHTIP="${_THISHTIP}"
    fi
  else
    _LOCAL_THISHTIP="${_THISHTIP}"
  fi
  if [ -z "${_LOCAL_THISHTIP}" ]; then
    _LOC_DOM="${_THISHOST}"
    _find_correct_ip
    _LOCAL_THISHTIP="${_LOC_IP}"
  fi
  if [ -z "${_LOCAL_THISHTIP}" ]; then
    _LOCAL_THISHTIP=all
  fi

  # aegir2boa holds the account's dispatcher aside for its db-import and
  # keeps it held when the import fails or is killed: a half-imported panel
  # must not dispatch. On a box armed for the web group this pass writes no
  # new one while that state stands (the rest of the pass, the web group's
  # conversion included, goes on); the import's success or revert hands the
  # held one back.
  if [ -s /etc/boa/control/instgrp-web-arm.ready.txt ] \
    && _a2b_import_unfinished "${_USER}"; then
    _msg "NOTE: ${_USER}: an aegir2boa db-import is unfinished; its task dispatcher stays held until the import is re-run or reverted"
  else
    # A new file of root's, renamed over the old one: runner.sh runs only a
    # dispatcher that is root's alone, and a copy written into the old file
    # would keep any second link or open handle another user held on it.
    # mktemp's names hold no "run-", which runner.sh would dispatch.
    local _rxN=""
    if _rxN=$(mktemp /var/xdrago/.xdnew.XXXXXX) \
      && cp -f ${_bldPth}/aegir/scripts/run-xdrago "${_rxN}" \
      && sed -i "s/EDIT_USER/${_USER}/g" "${_rxN}" \
      && chown root:root "${_rxN}" && chmod 700 "${_rxN}"; then
      mv -f "${_rxN}" /var/xdrago/run-${_USER}
    else
      rm -f ${_rxN:+"${_rxN}"}
      _msg "WARN: ${_USER}: its task dispatcher could not be written; the previous one stays"
    fi
    wait
  fi
  # 0755 in the build tree, not 0700: the setup children are read by a su'd
  # satellite user, and read is all they need. The deployed copy above keeps
  # 0700 -- it is a different file on a different path.
  chmod 0755 ${_bldPth}/aegir/scripts/* &> /dev/null

  ### Make sure that required web services are up and running
  _mrun "webserver up"

  ###
  _AegirSetupA="${_bldPth}/aegir/scripts/AegirSetupA.sh.txt"
  bash ${_AegirSetupA} ${_USER}
  wait
  ###

  if [ -e "/opt/tmp/state/.root/${_USER}/status-AegirSetupA-FAIL" ] \
    || [ ! -e "/opt/tmp/state/.root/${_USER}/status-AegirSetupA-OK" ]; then
    _msg "FATAL ERROR: AegirSetupA installer failed"
    _msg "FATAL ERROR: Aborting Octopus installer NOW!"
    rm -f /opt/tmp/status-Octopus-FAIL
    touch /opt/tmp/status-Octopus-FAIL
    _clean_pid_exit _satellite_make_a
  fi
  # On a fresh install the identities were created inside AegirSetupA, so the
  # group derived before they existed is stale here; the parent's remaining
  # writes must use the account's real group.
  _ACCG=$(_acct_group "${_USER}")

  ### log/ is the instance user's: a missing name is put there as a fresh
  ### file inside the real directory, never created through a dangling link.
  if [ ! -e "${_ROOT}/log/email.txt" ]; then
    _acct_put_in "${_ROOT}/log" email.txt "${_CLIENT_EMAIL}"
  fi
  if [ ! -e "${_ROOT}/log/option.txt" ]; then
    _acct_put_in "${_ROOT}/log" option.txt "${_CLIENT_OPTION}" \
      && _satellite_plan_stamp option.txt
  fi
  if [ ! -e "${_ROOT}/log/cores.txt" ]; then
    _acct_put_in "${_ROOT}/log" cores.txt "${_CLIENT_CORES}" \
      && _satellite_plan_stamp cores.txt
  fi
  if [ ! -e "${_ROOT}/log/subscr.txt" ]; then
    _acct_put_in "${_ROOT}/log" subscr.txt "${_CLIENT_SUBSCR}" \
      && _satellite_plan_stamp subscr.txt
  fi
  if [ ! -e "${_ROOT}/log/fpm.txt" ]; then
    _acct_put_in "${_ROOT}/log" fpm.txt "${_PHP_FPM_VERSION}"
  fi
  if [ ! -e "${_ROOT}/log/cli.txt" ]; then
    _acct_put_in "${_ROOT}/log" cli.txt "${_PHP_CLI_VERSION}"
  fi
  _acct_in_real_dir "${_ROOT}/static" _satellite_ctrl_dir_here
  # judged again here: at INIT static/ is made after the first judgement
  _SAT_CTRL_FOR=""
  _sat_ctrl_foreign || _acct_in_real_dir "${_ROOT}/static/control" _satellite_ctrl_make_here

  ### Each stamp is put as a fresh file inside the real 000/, so a link
  ### left at either name is replaced, never written through.
  if [ -d "/data/all/000" ]; then
    if [ ! -e "/data/all/000/core-v-${_SMALLCORE6_V}.txt" ] \
      || [ ! -e "/data/all/000/core-v-${_SMALLCORE7_V}.txt" ]; then
      _acct_put_in /data/all/000 "core-v-${_SMALLCORE6_V}.txt" "${_SMALLCORE6_V}"
      _acct_put_in /data/all/000 "core-v-${_SMALLCORE7_V}.txt" "${_SMALLCORE7_V}"
    fi
  fi

  ### Stage the pinned D6->D7 contrib kit for provision-backdrop-d6-upgrade,
  ### behind _BACKDROP_SUPPORT. Stamp-gated no-op when current.
  _stage_d6d7_kit
  _stage_grav_releases
  _retire_static_grav_releases
  ### Backstop bee for octopus-only boxes; no-op when already installed.
  _stage_bee

  if [ -e "${_ROOT}/log/email.txt" ]; then
    _PHP_FPM_MULTI=NO
    # a control/ that is not the account's own tells nothing: its pools
    # stay as they are
    if _sat_ctrl_foreign || _sat_fpm_multi; then
      _PHP_FPM_MULTI=YES
    fi
    if [ "${_PHP_FPM_MULTI}" = "NO" ]; then
      _satellite_tune_fpm_config
    fi
    _satellite_force_advanced_nginx_config
    _mrun "service nginx reload"
  fi
}

_satellite_if_sql_exception_test() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_sql_exception_test"
    _debug_proc
  fi
  ###--------------------###
  if [ ! -e "/run/mysqld/mysqld.pid" ] \
    || [ ! -e "/run/mysqld/mysqld.sock" ]; then
    _msg "ALRT! ${_DB_SERVER} server not running properly!"
    _msg "EXIT: We can't proceed and will exit now"
    _msg "HINT: (re)start ${_DB_SERVER} server, then run the installer again"
    _msg "Bye"
    _clean_pid_exit _satellite_if_sql_exception_test_a
  fi
}

_check_system_manufacturer() {
  # Extract manufacturer string
  _SYS_MANUFACTURER_RAW=$(dmidecode -s system-manufacturer 2>/dev/null)

  # Trim leading/trailing whitespace, convert spaces to underscores
  _SYS_MANUFACTURER_CLEAN=$(printf "%s" "${_SYS_MANUFACTURER_RAW}" \
    | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/[[:space:]]\+/_/g')

  # Normalise: keep only A-Za-z0-9_
  _SYS_MANUFACTURER=$(printf "%s" "${_SYS_MANUFACTURER_CLEAN}" | tr -cd 'A-Za-z0-9_')

  # Enforce max length with safe underscore-aware truncation
  _MAX_LEN=32
  if [ "${#_SYS_MANUFACTURER}" -gt "${_MAX_LEN}" ]; then
    _CUT=$(printf "%s" "${_SYS_MANUFACTURER}" | cut -c1-"${_MAX_LEN}")
    _SAFE_CUT=$(printf "%s" "${_CUT}" | sed 's/_[^_]*$//')
    if [ -n "${_SAFE_CUT}" ]; then
      _SYS_MANUFACTURER="${_SAFE_CUT}"
    else
      _SYS_MANUFACTURER="${_CUT}"
    fi
  fi

  # Secondary variable: lowercase
  _SYS_MANUFACTURER_LC=$(printf "%s" "${_SYS_MANUFACTURER}" | tr 'A-Z' 'a-z')

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "_SYS_MANUFACTURER_RAW: ${_SYS_MANUFACTURER_RAW}"
    _msg "_SYS_MANUFACTURER_CLEAN: ${_SYS_MANUFACTURER_CLEAN}"
    _msg "_SYS_MANUFACTURER: ${_SYS_MANUFACTURER}"
    _msg "_SYS_MANUFACTURER_LC: ${_SYS_MANUFACTURER_LC}"
  fi
}

_satellite_if_running_as_root_octopus() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_running_as_root_octopus"
    _debug_proc
  fi
  if [ "$(id -u)" -eq 0 ]; then
    chmod a+w /dev/null
    _check_system_manufacturer
    if [ -n "${_SYS_MANUFACTURER_LC}" ]; then
      if  [ ! -e "/var/aegir/.drush/hm.alias.drushrc.php" ] \
        || [ ! -e "/data/u" ] \
        || [ ! -e "/var/xdrago" ]; then
        if [ ! -e "/var/log/boa/${_SYS_MANUFACTURER_LC}_vm_postinstall.pid" ]; then
          touch /var/log/boa/${_SYS_MANUFACTURER_LC}_vm.pid
        fi
      fi
    fi
  else
    _msg "ERROR: This script should be run as a root user"
    _msg "Bye"
    _clean_pid_exit
  fi
}

_satellite_check_sanitize_user_name() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_check_sanitize_user_name"
    _debug_proc
  fi
  _USER=${_USER//[^a-zA-Z0-9-.]/}
  _USER=$(echo -n ${_USER} | tr A-Z a-z 2>&1)
  _WEB="${_USER}.web"
  _ROOT="/data/disk/${_USER}"
  # Group owning this account's tree, derived per run: 'users' until the
  # account carries a private primary group named after itself (see
  # _acct_group in helper.sh.inc). _USRG stays the box-wide group for the
  # shared paths (/data/u, the cores) and must not be repointed.
  _ACCG=$(_acct_group "${_USER}")
  if [ -d "${_ROOT}" ]; then
    _STATUS=UPGRADE
  fi
  if [ "${_STATUS}" = "INIT" ]; then
    _satellite_check_id
  fi
}

_satellite_if_localhost_mode_magic() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_localhost_mode_magic"
    _debug_proc
  fi
  _THIS_HOST="${_hName}"
  if [ "${_THIS_HOST}" = "aegir.local" ] && [ ! -d "${_ROOT}" ]; then
    _DEBUG_MODE=NO
    _DNS_SETUP_TEST=NO
    _DOMAIN="${_USER}.sub.aegir.local"
    _LOCAL_NETWORK_IP="127.0.1.1"
    _MY_OWNIP="${_LOCAL_NETWORK_IP}"
    _msg "_LOCAL_NETWORK_IP is ${_LOCAL_NETWORK_IP}"
  fi
}

_satellite_check_sanitize_domain_name() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_check_sanitize_domain_name"
    _debug_proc
  fi
  _DOMAIN=${_DOMAIN//[^a-zA-Z0-9-.]/}
  _DOMAIN=$(echo -n ${_DOMAIN} | tr A-Z a-z 2>&1)
  if [ ! -f "/var/aegir/config/server_master/nginx/vhost.d/${_DOMAIN}" ]; then
    _DO_NOTHING=YES
  else
    _msg "ERROR: ${_DOMAIN} is already used on the Ægir Master Instance"
    _msg "Please change the value for _DOMAIN to make it unique"
    _msg "Bye"
    _clean_pid_exit
  fi
}

_satellite_detect_vm_family() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_detect_vm_family"
    _debug_proc
  fi
  _VM_TEST="$(uname -a)"
  if [[ "${_VM_TEST}" =~ "-beng" ]]; then
    _VMFAMILY="VS"
  else
    _VMFAMILY="XEN"
  fi
  # Check for Amazon EC2 in the system manufacturer field
  if dmidecode -s system-manufacturer 2> /dev/null | grep -qi 'Amazon EC2'; then
    _VMFAMILY="AWS"
  fi
  if [ "${_VMFAMILY}" = "AWS" ]; then
    if [ "${_STATUS}" = "INIT" ]; then
      _THIS_DB_HOST=localhost
    fi
    _LOC_DOM="${_DOMAIN}"
    if [ -z "${_MY_OWNIP}" ]; then
      _find_correct_ip
      _MY_OWNIP="${_LOC_IP}"
    else
      _LOC_IP="${_MY_OWNIP}"
    fi
  fi
}

# Root's removals in an account's trees, run inside the directory they act
# in: only what the uids given second own (_acct_walk_uids), or a uid no
# passwd entry names (sub own), is removed or unlocked, and nothing below a
# directory another named uid owns. The account's identities can rename into
# their own trees what another account left group-writable, a whole
# directory with everything nested in it, so such a directory stays whole.
# Nothing is done unless the current directory and every directory above it,
# up to /, are owned by those uids or by one no passwd entry names, read
# through '..' from where the walk stands. A directory is entered through a
# handle opened without following a link, only as the directory lstat saw,
# and its entries are acted on by name from inside it. The first argument is
# the act, on the names after the third:
#   r  each removed, a directory depth first, then itself once empty
#   u  each unlocked (+i cleared through a handle), a directory with
#      everything below it the walk reaches
#   h  each removed unless it is a directory (find's hits)
# or, the third argument a number of days, on the current directory:
#   d  every entry below it older than that (find -mtime +N) removed as r
#      removes it, younger directories searched alike, top-level dot
#      names kept
#   a  as d, the top-level dot names included
#   f  as d, regular files only, every directory searched
# Prints dev:ino of each entry left because another uid owns it, and of
# the directory another uid owns above the place when the walk refuses
# it; status 3 when one was, 1 when a removal failed.
_ACCT_RM_OWN_PL='use Fcntl;
my ($op, $ul, $days, @f) = @ARGV;
my %own = map { $_ => 1 } grep { /^[0-9]+$/ } split(/,/, defined($ul) ? $ul : "");
sub own { my $u = shift; unless (exists $own{$u}) { local $! = 0; $own{$u} = defined(getpwuid($u)) ? 0 : ($! == 0 || $!{ENOENT} || $!{ESRCH} || $!{EBADF} || $!{EPERM}) ? 1 : 0; } return $own{$u}; }
my ($left, $bad, $now) = (0, 0, time);
sub left { my ($l) = @_; print "$l->[0]:$l->[1]\n"; $left++; }
sub done { exit($bad ? 1 : $left ? 3 : 0); }
my ($p, $ok, @d, @x) = (".", 0);
for (1 .. 256) {
  @x = stat($p) or last;
  last unless own($x[4]);
  if (@d && $x[0] == $d[0] && $x[1] == $d[1]) { $ok = 1; last; }
  @d = @x;
  $p .= "/..";
}
unless ($ok) { left(\@x) if @x && !own($x[4]); $left = 1; done(); }
sub kids {
  opendir(my $h, ".") or do { $bad = 1; return (); };
  my @n = grep { $_ ne "." && $_ ne ".." } readdir($h);
  closedir($h);
  return @n;
}
sub into {
  my ($n, $l, $cb) = @_;
  sysopen(my $up, ".", O_RDONLY | O_DIRECTORY) or do { $bad = 1; return 0; };
  sysopen(my $dn, $n, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK)
    or do { $bad = 1; return 0; };
  my @s = stat($dn);
  unless (@s && $s[0] == $l->[0] && $s[1] == $l->[1] && chdir($dn)) {
    $bad = 1;
    return 0;
  }
  close($dn);
  $cb->();
  chdir($up) or die "no way back\n";
  return 1;
}
sub rmown {
  my ($n) = @_;
  my @l = lstat($n) or return;
  unless (own($l[4])) { left(\@l); return; }
  if (-d _) {
    into($n, \@l, sub { rmown($_) for kids(); }) or return;
    rmdir($n) or $!{ENOTEMPTY} or $!{EEXIST} or $bad = 1;
  } else {
    unlink($n) or $bad = 1;
  }
}
sub noimm {
  my ($n, $l) = @_;
  sysopen(my $h, $n, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or return;
  my @s = stat($h);
  if (@s && $s[0] == $l->[0] && $s[1] == $l->[1] && own($s[4])) {
    my $b = pack("L", 0);
    if (ioctl($h, 0x80086601, $b)) {
      my $fl = unpack("L", $b);
      ioctl($h, 0x40086602, pack("L", $fl & ~0x10)) if $fl & 0x10;
    }
  }
  close($h);
}
sub unown {
  my ($n) = @_;
  my @l = lstat($n) or return;
  return unless own($l[4]);
  if (-d _) {
    noimm($n, \@l);
    into($n, \@l, sub { unown($_) for kids(); });
  } elsif (-f _ && $l[3] == 1) {
    noimm($n, \@l);
  }
}
sub aged { return int(($now - $_[0]->[9]) / 86400) > $days; }
sub sel {
  my ($n, $top) = @_;
  return if $top && $op ne "a" && substr($n, 0, 1) eq ".";
  my @l = lstat($n) or return;
  unless (own($l[4])) { left(\@l); return; }
  if ($op eq "f") {
    if (-d _) {
      into($n, \@l, sub { sel($_, 0) for kids(); });
    } elsif (-f _ && aged(\@l)) {
      unlink($n) or $bad = 1;
    }
  } elsif (aged(\@l)) {
    rmown($n);
  } elsif (-d _) {
    into($n, \@l, sub { sel($_, 0) for kids(); });
  }
}
if ($op eq "r") {
  rmown($_) for @f;
} elsif ($op eq "u") {
  unown($_) for @f;
} elsif ($op eq "h") {
  for my $n (@f) {
    my @l = lstat($n) or next;
    next if -d _;
    if (own($l[4])) { unlink($n) or $bad = 1; } else { left(\@l); }
  }
} elsif ($op =~ /^[adf]$/ && defined($days) && $days =~ /^[0-9]+$/) {
  sel($_, 1) for kids();
} else {
  exit 2;
}
done();'
# The first pass after a move to this box that would mail the account's
# upgrade notice sends none: the move carries the account's setup mail
# along, and the client has everything the notice says from the move
# itself. The migration tools put the account's one-pass marker, root's
# /data/conf/<account>_skip_upgrade_email.txt, where they install or import
# it; the pass that would send the notice takes it away, and every later
# pass mails as the account's switch says. Run in stage A, before the send.
_satellite_upgrade_email_skip_once() {
  local _f="/data/conf/${_USER}_skip_upgrade_email.txt"
  [ -e "${_f}" ] || return 0
  [ "${_STATUS}" != "INIT" ] || return 0
  [ "${_DIST_INSTALL}" = "YES" ] && [ "${_PLATFORMS_ONLY}" = "NO" ] || return 0
  [ "${_SEND_UPGRADE_EMAIL}" != "NO" ] || return 0
  [ -e "${_ROOT}/log/upgrademail.txt" ] || return 0
  rm -f "${_f}"
  _SEND_UPGRADE_EMAIL=NO
  _msg "NOTE: No upgrade email for ${_USER}: its first pass since the move to this box"
}
# stdin appended to ./$1 in the current (pinned) directory, as >> appends
# (a missing file created 0644), but only to a regular file: a link or a FIFO
# put at the name is refused, never followed or opened.
_SAT_APPEND_PL='use Fcntl;
sysopen(my $h, $ARGV[0], O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0644)
  or exit 1;
-f $h or exit 1;
local $/;
my $d = <STDIN>;
print {$h} $d if defined $d;
close($h) or exit 1;'
_satellite_append_here() {
  perl -e "${_SAT_APPEND_PL}" "./${1}" 2> /dev/null
}
# The last MiB of ./$1 in the current (pinned) directory (all of it when
# smaller), read as _acct_read_here reads: for a log whose newest lines are
# at its end.
_satellite_read_tail_here() {
  local _s
  _s="$(stat -c %s -- "./${1}" 2> /dev/null)"
  _s="$(( ${_s:-0} > 1048576 ? ${_s:-0} - 1048576 : 0 ))"
  timeout 10 dd if="./${1}" iflag=nofollow,nonblock,fullblock,skip_bytes \
    skip="${_s}" bs=1048576 count=1 status=none 2> /dev/null
}
# $1 = the CLI directory (/opt/phpNN/bin) the account's version resolved
# to; prints the directory the control panel's own command line runs on:
# $1 itself when the floor is off, when the version is not below it, or
# when the account's panel still carries path_alias_cache (a newer CLI
# breaks such platforms, the worker pins them to 5.6 for that reason);
# otherwise the lowest installed version at or above the floor. The
# account's own value is never written anywhere by this: tenant sites keep
# cli.info, phpNN.info and cli-per-platform.info as they are.
_satellite_hm_cli_bin() {
  local _d="${1}" _v _f _c
  _f="${_HM_CLI_FLOOR:-7.4}"
  case "${_f}" in
    NO|no|No) echo "${_d}"; return 0 ;;
  esac
  _f="${_f//[^0-9]/}"
  case "${_f}" in
    [0-9][0-9]) ;;
    *) echo "${_d}"; return 0 ;;
  esac
  _v=$(readlink -f "${_d}/php" 2>/dev/null)
  _v="${_v#/opt/php}"
  _v="${_v%%/*}"
  case "${_v}" in
    [0-9][0-9]) ;;
    *) echo "${_d}"; return 0 ;;
  esac
  if [ "${_v}" -ge "${_f}" ]; then
    echo "${_d}"
    return 0
  fi
  if [ -n "${_ROOT}" ] && [ -e "${_ROOT}/.drush/hostmaster.alias.drushrc.php" ]; then
    _c=$(_satellite_hm_alias_get "root'")
    if [ -n "${_c}" ] && [ -e "${_c}/modules/path_alias_cache" ]; then
      echo "${_d}"
      return 0
    fi
  fi
  for _c in 74 80 81 82 83 84 85 86; do
    if [ "${_c}" -ge "${_f}" ] && [ -x "/opt/php${_c}/bin/php" ]; then
      echo "/opt/php${_c}/bin"
      return 0
    fi
  done
  echo "${_d}"
}
#
# Text the account controls (log/*.txt, the names in its tree) reaches the
# root cnf, the per-child include root sources and sed scripts root runs
# only in the form these accept, or quoted by them.
#
# True when $1 is a host name in the form the install takes one: lower-case
# letters, digits, dots and hyphens, starting and ending with a letter or a
# digit.
_satellite_host_ok() {
  [[ "${1}" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]]
}
# True when $1 names none of the box's own certificates in /etc/ssl/private
# (a name without a dot, such as nginx-wild-ssl or ssl-cert-snakeoil; every
# account front is a full domain name), not the master's front and not the
# front (_DOMAIN) of another account on this box: an account's front names
# root's /etc/ssl/private/<front>.crt and .key and its proxy vhost.
_satellite_front_free() {
  local _c _u _d
  case "${1}" in
    *.*) ;;
    *) return 1 ;;
  esac
  _d=$(sed -n 's/^_MY_FRONT=//p' /root/.barracuda.cnf 2> /dev/null \
    | tail -n 1 | tr -d "\"' ")
  [ "${_d}" = "${1}" ] && return 1
  _d=$(grep -E "^[[:space:]]*'uri'[[:space:]]*=>" \
    /var/aegir/.drush/hostmaster.alias.drushrc.php 2> /dev/null \
    | head -n 1 | cut -d"'" -f4)
  [ "${_d}" = "${1}" ] && return 1
  for _c in /root/.*.octopus.cnf; do
    [ -f "${_c}" ] || continue
    _u="${_c#/root/.}"
    _u="${_u%.octopus.cnf}"
    [ "${_u}" = "${_USER}" ] && continue
    [ -d "/data/disk/${_u}" ] || continue
    _d=$(sed -n 's/^_DOMAIN=//p' "${_c}" 2> /dev/null \
      | tail -n 1 | tr -d "\"' ")
    [ "${_d}" = "${1}" ] && return 1
  done
  return 0
}
# True when $1 is one e-mail address, or several separated by single
# spaces, each in a plain form: a local part of letters, digits and
# . _ % + = ' - (a letter, a digit or _ first), '@' and a host name. The
# form holds no double quote, $, backquote, backslash, '/', '&' or line
# break.
_satellite_email_ok() {
  local _q="'" _w _re
  _w="[A-Za-z0-9_][A-Za-z0-9._%+=${_q}-]*@[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?"
  _re="^${_w}( ${_w})*$"
  [[ "${1}" =~ ${_re} ]]
}
# The plan names the sizing knows. A plan value is one of these: a file of
# root's renamed by the account to option.txt (its subscr.txt, a marker
# saying "completed") names no plan and sizes nothing.
_SAT_PLAN_RE='^(AERO|AGAIN|BUS|CLASSIC|CLUSTER|EDGE|HEADSPACE|MICRO|MINI|MONSTER|PHANTOM|POWER|QUIET|SSD|ULTRA)$'
# The amazing upgrade's copy of the plan file log/$1 to log/$2: only from a
# file of root's under its own name (_satellite_root_log), into a new file of
# root's stamped with the name $2, so no copy takes another file's value or
# leaves its stamp behind. Status 1 when $1 is no such file.
_satellite_plan_copy() {
  _satellite_root_log "${1}" || return 1
  _acct_put_in "${_ROOT}/log" "${2}" "${_sLog}" || return 1
  _satellite_plan_stamp "${2}"
}
# The account's log/$1 as root wrote it (_satellite_root_log) put in the
# variable $2 when the whole of it matches the extended regular expression
# $3; anything else leaves $2 as the root cnf set it.
_satellite_log_value() {
  local _s
  _satellite_root_log "${1}"
  _s=$?
  [ "${_s}" -eq 1 ] && return 0
  if [ "${_s}" -eq 0 ] && [[ "${_sLog}" =~ ${3} ]]; then
    printf -v "${2}" '%s' "${_sLog}"
  elif [ "${_s}" -eq 0 ]; then
    _msg "NOTE: ${_ROOT}/log/${1} ignored, ${2} kept as set in ${_octCnf}"
  else
    _msg "NOTE: ${_ROOT}/log/${1} is not as root wrote it, ${2} kept as set in ${_octCnf}"
  fi
}
_satellite_check_php_compatibility() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_check_php_compatibility"
    _debug_proc
  fi
  # Only a pin to PHP older than 5.6 stops the upgrade. Any other text, a
  # two-digit version or a file that holds no version, is not a reason to
  # refuse: the reads below ignore what is not one version (text over 64
  # characters included, before any pattern substitution).
  _PHP_FPM_LEGACY_FREE=YES
  if _sat_ctrl_has fpm.info; then
    _T_FPM_VRN=$(_acct_own_read_in "${_ROOT}/static/control" fpm.info "${_USER}")
    [ "${#_T_FPM_VRN}" -le 64 ] || _T_FPM_VRN=""
    _T_FPM_VRN=${_T_FPM_VRN//[^0-9.]/}
    case "${_T_FPM_VRN}" in
      5.2|5.3|5.4|5.5|52|53|54|55) _PHP_FPM_LEGACY_FREE=NO ;;
    esac
  fi
  _PHP_CLI_LEGACY_FREE=YES
  if _sat_ctrl_has cli.info; then
    _T_CLI_VRN=$(_acct_own_read_in "${_ROOT}/static/control" cli.info "${_USER}")
    [ "${#_T_CLI_VRN}" -le 64 ] || _T_CLI_VRN=""
    _T_CLI_VRN=${_T_CLI_VRN//[^0-9.]/}
    case "${_T_CLI_VRN}" in
      5.2|5.3|5.4|5.5|52|53|54|55) _PHP_CLI_LEGACY_FREE=NO ;;
    esac
  fi
  if [ "${_PHP_CLI_LEGACY_FREE}" = "YES" ] \
    && [ "${_PHP_FPM_LEGACY_FREE}" = "YES" ]; then
    _PHP_LEGACY_FREE=YES
  else
    _PHP_LEGACY_FREE=NO
  fi
  if [ "${_PHP_LEGACY_FREE}" = "NO" ]; then
    _msg "ERROR: This instance ${_USER} still depends on the old PHP version"
    _msg "FPM.${_T_FPM_VRN} CLI.${_T_CLI_VRN}"
    _msg "It is not possible to upgrade it to ${_X_VERSION}"
    _msg "Please switch FPM and CLI on ${_USER} to PHP 5.6 or newer"
    _msg "Then please run the octopus upgrade again"
    _msg "Bye"
    _clean_pid_exit
  fi
}

_satellite_check_octopus_vs_barracuda_ver() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_check_octopus_vs_barracuda_ver"
    _debug_proc
  fi
  if [ ! -f "/var/log/barracuda_log.txt" ]; then
    _msg "ERROR: This octopus installer can be used only when the same version"
    _msg "of boa or barracuda installer was used before. Your system must be"
    _msg "upgraded with barracuda installer version ${_rLsn} first!"
    _msg "Bye"
    _clean_pid_exit _satellite_check_octopus_vs_barracuda_ver_a
  else
    _VERSIONS_TEST=$(cat /var/log/barracuda_log.txt 2>&1)
    if [[ "${_VERSIONS_TEST}" =~ "Barracuda ${_rLsn}-" ]]; then
      _VERSIONS_TEST_RESULT=OK
    else
      _msg "ERROR: This octopus installer can be used only when the same version"
      _msg "of boa or barracuda installer was used before. Your system must be"
      _msg "upgraded with barracuda installer version ${_rLsn} first!"
      _msg "Bye"
      _clean_pid_exit _satellite_check_octopus_vs_barracuda_ver_b
    fi
  fi
  if [ -e "${_ROOT}/log/octopus_log.txt" ]; then
    ### tools/ and log/ are the instance user's: the key is put as a fresh
    ### file and the log read bounded (its newest lines), both inside the
    ### real directories, never through a link or a FIFO put there.
    if [ -e "/var/aegir/key/barracuda_key.txt" ] \
      && [ ! -e "${_ROOT}/tools/key/octopus_key.txt" ]; then
      _acct_in_real_dir "${_ROOT}/tools" mkdir -p ./key
      _acct_in_real_dir "${_ROOT}/tools/key" _satellite_put_stdin_here \
        octopus_key.txt 0644 "" < /var/aegir/key/barracuda_key.txt
    fi
    _SERIES_TEST=$(_acct_in_real_dir "${_ROOT}/log" \
      _satellite_read_tail_here octopus_log.txt)
    if [[ "${_SERIES_TEST}" =~ "BOA-5." ]] \
      || [[ "${_SERIES_TEST}" =~ "BOA-4." ]]; then
      _VERSIONS_TEST_RESULT=OK
    else
      _msg "ERROR: This octopus installer can be used only when the instance"
      _msg "has been already upgraded to BOA-4.x or BOA-5.x release"
      _msg "Please run 'octopus up-lts/pro/dev ${_USER} force' upgrade first!"
      _msg "Display all supported commands with: octopus help"
      _msg "Bye"
      _clean_pid_exit _satellite_check_octopus_vs_barracuda_ver_c
    fi
    if [[ "${_SERIES_TEST}" =~ "BOA-5." ]] \
      || [[ "${_SERIES_TEST}" =~ "BOA-4." ]]; then
      _SERIES_RESULT=OK
    fi
  fi
  if [ -e "${_ROOT}/log/octopus_log.txt" ] \
    && [ "${_tRee}" = "lts" ]; then
    _SERIES_TEST=$(_acct_in_real_dir "${_ROOT}/log" \
      _satellite_read_tail_here octopus_log.txt)
    if [[ "${_SERIES_TEST}" =~ "Octopus ${_rLsn}-pro" ]]; then
      _msg "ERROR: Your Octopus has been already upgraded to ${_rLsn}-pro"
      _msg "You can not downgrade back to previous/older/lts BOA version"
      _msg "Please use 'octopus up-pro ${_USER} force' to upgrade"
      _msg "Display all supported commands with: octopus help"
      _msg "Bye"
      _clean_pid_exit _satellite_check_octopus_vs_barracuda_ver_d
    fi
  fi
  rm -f /opt/tmp/testecho*
}

# The stamp read from log/domain.txt (the account's file) kept only as a
# host name naming nothing the box or another account uses
# (_satellite_front_free), surrounding blanks dropped; any other text counts
# as no stamp, which the guard below heals from the root cnf or refuses.
_satellite_domain_stamp_form() {
  local _t
  _t="$(_satellite_trim "${_DOMAIN}")"
  if _satellite_host_ok "${_t}" && _satellite_front_free "${_t}"; then
    _DOMAIN="${_t}"
  elif [ -n "${_DOMAIN}" ]; then
    _msg "NOTE: ${_ROOT}/log/domain.txt is not a host name this account may use; ignored"
    _DOMAIN=""
  fi
}

_satellite_domain_stamp_guard() {
  ### The upgrade re-reads _DOMAIN from <root>/log/domain.txt, and a stale
  ### stamp silently mis-targets destructive steps: the previous-install
  ### test then declares the healthy platform a zombie and moves it to
  ### backups/system before a rebuild that cannot bootstrap. Never trust
  ### the single file — same doctrine as the /root/.my.cnf vs
  ### /root/.my.pass.txt root-SQL cross-check: converge the witnesses to
  ### one enforced truth before any upgrade step runs. The on-disk
  ### hostmaster site (distro/NNN/sites/<domain>/settings.php) is the
  ### primary arbiter when unambiguous: BOTH the stamp and the octopus cnf
  ### _DOMAIN converge to it. Without an on-disk arbiter the two files
  ### must agree; a disagreement aborts while nothing has been modified.
  ### The cnf is parsed last-assignment-wins (source semantics) and healed
  ### by replace-then-append so re-runs stay single-line idempotent.
  ### Hostname-derived values are NOT a witness: custom satellite fronts
  ### are legitimate and live only in these files.
  local _cnfDom=""
  local _realDom=""
  local _realNr=0
  local _octCnfG="/root/.${_USER}.octopus.cnf"
  local _p _d
  if [ -e "${_octCnfG}" ]; then
    _cnfDom=$(grep -a "^_DOMAIN=" ${_octCnfG} 2>/dev/null \
      | tail -1 | cut -d= -f2- | tr -d '"' | tr -d "\n")
  fi
  for _p in "${_ROOT}"/aegir/distro/[0-9]*/sites/*/settings.php; do
    [ -e "${_p}" ] || continue
    _d="${_p%/settings.php}"
    _d="${_d##*/}"
    case "${_d}" in
      all|default) continue ;;
    esac
    ### a directory name in the account's own tree, written to the root
    ### cnf: an arbiter only in the form of a host name that names nothing
    ### the box or another account uses
    _satellite_host_ok "${_d}" && _satellite_front_free "${_d}" || continue
    if [ -z "${_realDom}" ]; then
      _realDom="${_d}"
      _realNr=1
    elif [ "${_d}" != "${_realDom}" ]; then
      _realNr=2
    fi
  done
  if [ "${_realNr}" = "1" ] && [ -n "${_realDom}" ]; then
    if [ "${_DOMAIN}" != "${_realDom}" ]; then
      if [ -n "${_DOMAIN}" ]; then
        _msg "NOTE: log/domain.txt (${_DOMAIN}) does not match the on-disk"
        _msg "NOTE: hostmaster site (${_realDom}) — converging the stamp"
      fi
      _DOMAIN="${_realDom}"
      ### a fresh file in the real log/ handed to the instance user, never
      ### written or handed over through a link put at the name
      _acct_in_real_dir "${_ROOT}/log" _acct_pin_here domain.txt \
        "${_DOMAIN}" "${_USER}:${_ACCG:-users}" &> /dev/null
    fi
    if [ -e "${_octCnfG}" ] && [ "${_cnfDom}" != "${_realDom}" ]; then
      if [ -n "${_cnfDom}" ]; then
        _msg "NOTE: ${_octCnfG} _DOMAIN (${_cnfDom}) does not match the"
        _msg "NOTE: on-disk hostmaster site (${_realDom}) — converging"
      fi
      sed -i "/^_DOMAIN=/d" ${_octCnfG}
      echo "_DOMAIN=\"${_realDom}\"" >> ${_octCnfG}
    fi
  else
    if [ -n "${_cnfDom}" ] && [ -n "${_DOMAIN}" ]; then
      if [ "${_cnfDom}" != "${_DOMAIN}" ]; then
        _msg "FATAL ERROR: Octopus identity mismatch for ${_USER}"
        _msg "FATAL ERROR: ${_ROOT}/log/domain.txt says: ${_DOMAIN}"
        _msg "FATAL ERROR: ${_octCnfG} _DOMAIN says: ${_cnfDom}"
        _msg "FATAL ERROR: and the on-disk platform cannot arbitrate"
        _msg "FATAL ERROR: (settings.php for neither or several). Fix the"
        _msg "FATAL ERROR: stale side before re-running the upgrade; a"
        _msg "FATAL ERROR: hostname rename must update both (current"
        _msg "FATAL ERROR: renameaegirhost does). Nothing was modified."
        _clean_pid_exit _satellite_domain_stamp_guard
      fi
    elif [ -n "${_cnfDom}" ] && [ -z "${_DOMAIN}" ]; then
      _DOMAIN="${_cnfDom}"
      _acct_in_real_dir "${_ROOT}/log" _acct_pin_here domain.txt \
        "${_DOMAIN}" "${_USER}:${_ACCG:-users}" &> /dev/null
      _msg "NOTE: empty log/domain.txt healed from ${_octCnfG}: ${_DOMAIN}"
    elif [ -z "${_cnfDom}" ] && [ -n "${_DOMAIN}" ] && [ -e "${_octCnfG}" ]; then
      ### No arbiter and no cnf witness: proceed on the stamp but never
      ### launder the unverified value into the cnf.
      _msg "NOTE: ${_octCnfG} carries no _DOMAIN line; proceeding on the"
      _msg "NOTE: stamp ${_DOMAIN} (no on-disk hostmaster site to verify)"
    fi
  fi
}

_satellite_if_init_or_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_init_or_upgrade"
    _debug_proc
  fi
  if [ -d "${_ROOT}" ]; then
    _msg "Octopus Satellite Instance Upgrade in progress..."
    if [ -d "${_ROOT}/distro" ]; then
      ### log/ is the instance user's: its files are read bounded, never
      ### through a link or from a FIFO, and written as fresh files inside
      ### the real directory.
      if [ -e "${_ROOT}/log/domain.txt" ]; then
        _DOMAIN=$(_acct_read_in "${_ROOT}/log" domain.txt | tr -d '\n')
        _satellite_domain_stamp_form
      fi
      _satellite_domain_stamp_guard
      if [ -z "${_DOMAIN}" ]; then
        _msg "ALERT! _DOMAIN is e-m-p-t-y, exit now"
        _clean_pid_exit _satellite_if_init_or_upgrade_a
      fi
      if [ -z "${_USER}" ]; then
        _msg "ALERT! _USER is e-m-p-t-y, exit now"
        _clean_pid_exit _satellite_if_init_or_upgrade_b
      fi
      _if_hosted_sys
      if [ "${_hostedSys}" = "YES" ]; then
        ### the operator's amazing_upgrade.txt and original_*.txt count only
        ### as root wrote them: the account could make the first and rename a
        ### file of root's to an original_*.txt name
        if _acct_in_real_dir "${_ROOT}/log" perl -e "${_PLAN_HREAD_PL}" \
          -- ./amazing_upgrade.txt stamp 2> /dev/null \
          && [ ! -e "${_ROOT}/log/amazing_upgrade_complete.txt" ]; then
          if [ -e "${_ROOT}/log/original_option.txt" ]; then
            _satellite_plan_copy option.txt prev_option.txt
            _satellite_plan_copy original_option.txt option.txt
          fi
          if [ -e "${_ROOT}/log/original_cores.txt" ]; then
            _satellite_plan_copy cores.txt prev_cores.txt
            _satellite_plan_copy original_cores.txt cores.txt
          fi
          _acct_put_in "${_ROOT}/log" amazing_upgrade_complete.txt completed
        fi
      fi
      ### Each value is taken in its own form only (the option a plan name
      ### the sizing knows, the plan one word, the cores digits, the e-mail
      ### plain addresses, one or several, as the nightly takes them), and
      ### the plan values only from files as root wrote them: they size the
      ### pools and go into root's cnf. Anything else leaves the value the
      ### root cnf gives.
      _satellite_log_value option.txt _CLIENT_OPTION "${_SAT_PLAN_RE}"
      _satellite_log_value cores.txt _CLIENT_CORES '^[0-9]+$'
      _satellite_log_value subscr.txt _CLIENT_SUBSCR '^[A-Za-z0-9_]+$'
      if [ -e "${_ROOT}/log/email.txt" ]; then
        _T_EML="$(_satellite_trim "$(_acct_read_in "${_ROOT}/log" email.txt \
          | tr -s '[:space:]' ' ')")"
        _T_EML=${_T_EML//\\\@/\@}
        if _satellite_email_ok "${_T_EML}"; then
          _CLIENT_EMAIL="${_T_EML}"
        else
          _msg "NOTE: ${_ROOT}/log/email.txt ignored, _CLIENT_EMAIL kept as set in ${_octCnf}"
        fi
        if [[ "${_CLIENT_EMAIL}" =~ "@" ]]; then
          _DO_NOTHING=YES
        else
          _msg "EXIT: You must enter your valid email address in the"
          _msg "EXIT: _CLIENT_EMAIL variable written both in the"
          _msg "EXIT: ${_octCnf} file and in the"
          _msg "EXIT: ${_ROOT}/log/email.txt file"
          _msg "EXIT: Bye (1)"
          _clean_pid_exit _satellite_if_init_or_upgrade_c
        fi
        _CLIENT_EMAIL=${_CLIENT_EMAIL//\\\@/\@}
      fi
      if [[ "${_CLIENT_EMAIL}" =~ "omega8.cc" ]]; then
        _if_hosted_sys
        if [ "${_hostedSys}" != "YES" ]; then
          _msg "EXIT: You must enter your valid email address in the"
          _msg "EXIT: _CLIENT_EMAIL variable written both in the"
          _msg "EXIT: ${_octCnf} file and in the"
          _msg "EXIT: ${_ROOT}/log/email.txt file"
          _msg "EXIT: Bye (2)"
          _clean_pid_exit _satellite_if_init_or_upgrade_d
        fi
      fi
      #
      # Check for _last distro nr
      if [ -d "${_ROOT}/distro" ]; then
        cd ${_ROOT}/distro
        _list=([0-9]*)
        _last=${_list[@]: -1}
        _LASTNUM=$_last
        _BASH_TEST=$(bash --version 2>&1)
        if [[ "${_BASH_TEST}" =~ "version 5.1" ]] || [[ "${_BASH_TEST}" =~ "version 5.2" ]]; then
          _nextnum=00$((10#0${_last%%[^0-9]*} + 1))
        else
          _nextnum=00$((10#${_last%%[^0-9]*} + 1))
        fi
        _nextnum=${_nextnum: -3}
        _DISTRO=${_nextnum}
      fi
      #
      # Check for _last hm nr
      if [ -d "${_ROOT}/aegir/distro" ]; then
        cd ${_ROOT}/aegir/distro
        _listx=([0-9]*)
        _lastx=${_listx[@]: -1}
        _LAST_HMR=$_lastx
        _BASH_TEST=$(bash --version 2>&1)
        if [[ "${_BASH_TEST}" =~ "version 5.1" ]] || [[ "${_BASH_TEST}" =~ "version 5.2" ]]; then
          _nextnumx=00$((10#0${_lastx%%[^0-9]*} + 1))
        else
          _nextnumx=00$((10#${_lastx%%[^0-9]*} + 1))
        fi
        _nextnumx=${_nextnumx: -3}
        _HM_DISTRO=${_nextnumx}
      fi
      #
      # Check for _last all nr
      if [ -d "/data/all" ]; then
        cd /data/all
        _listl=([0-9]*)
        _lastl=${_listl[@]: -1}
        export _LAST_ALL=${_lastl}
        _BASH_TEST=$(bash --version 2>&1)
        if [[ "${_BASH_TEST}" =~ "version 5.1" ]] || [[ "${_BASH_TEST}" =~ "version 5.2" ]]; then
          _nextnuml=00$((10#0${_lastl%%[^0-9]*} + 1))
        else
          _nextnuml=00$((10#${_lastl%%[^0-9]*} + 1))
        fi
        _nextnuml=${_nextnuml: -3}
        export _ALL_DISTRO=${_nextnuml}
      fi
    #
    #
    elif [ ! -d "${_ROOT}/distro" ]; then
      if [ -e "${_ROOT}/log/domain.txt" ]; then
        _DOMAIN=$(_acct_read_in "${_ROOT}/log" domain.txt | tr -d '\n')
        _satellite_domain_stamp_form
      fi
      _satellite_domain_stamp_guard
    fi
  else
    _msg "New Octopus Setup on ${_hName} in progress..."
    #
    # Check for last all nr
    if [ -d "/data/all" ]; then
      cd /data/all
      _listl=([0-9]*)
      _lastl=${_listl[@]: -1}
      export _LAST_ALL=${_lastl}
      _BASH_TEST=$(bash --version 2>&1)
      if [[ "${_BASH_TEST}" =~ "version 5.1" ]] || [[ "${_BASH_TEST}" =~ "version 5.2" ]]; then
        _nextnuml=00$((10#0${_lastl%%[^0-9]*} + 1))
      else
        _nextnuml=00$((10#${_lastl%%[^0-9]*} + 1))
      fi
      _nextnuml=${_nextnuml: -3}
      export _ALL_DISTRO=${_nextnuml}
    fi
  fi
}

_satellite_if_major_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_major_upgrade"
    _debug_proc
  fi
  if [ "${_CLIENT_OPTION}" = "POWER" ] \
    && [ -e "${_ROOT}/log/octopus_log.txt" ]; then
    _SERIES_TEST=$(_acct_in_real_dir "${_ROOT}/log" \
      _satellite_read_tail_here octopus_log.txt)
    if [[ "${_SERIES_TEST}" =~ "BOA-5." ]] \
      || [[ "${_SERIES_TEST}" =~ "BOA-4." ]]; then
      _IT_IS_OK=YES
    else
      if [ ! -e "${_ROOT}/log/_satellite_major_upgrade_ok.txt" ]; then
        _msg "ERROR: Major version upgrade requires control file:"
        _msg "${_ROOT}/log/_satellite_major_upgrade_ok.txt"
        _msg "Bye"
        _clean_pid_exit _satellite_if_major_upgrade_a
      fi
    fi
  fi
  if [ "${_CLIENT_OPTION}" = "CLUSTER" ] \
    && [ -e "${_ROOT}/log/octopus_log.txt" ]; then
    _SERIES_TEST=$(_acct_in_real_dir "${_ROOT}/log" \
      _satellite_read_tail_here octopus_log.txt)
    if [[ "${_SERIES_TEST}" =~ "BOA-5." ]] \
      || [[ "${_SERIES_TEST}" =~ "BOA-4." ]]; then
      _IT_IS_OK=YES
    else
      if [ ! -e "${_ROOT}/log/_satellite_major_upgrade_ok.txt" ]; then
        _msg "ERROR: Major version upgrade requires control file:"
        _msg "${_ROOT}/log/_satellite_major_upgrade_ok.txt"
        _msg "Bye"
        _clean_pid_exit _satellite_if_major_upgrade_b
      fi
    fi
  fi
}

_satellite_if_check_dns() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_if_check_dns"
    _debug_proc
  fi
  if [ "${_DNS_SETUP_TEST}" = "YES" ]; then
    if [ "${_VMFAMILY}" = "AWS" ]; then
      _LOC_DOM="${_DOMAIN}"
      if [ -z "${_MY_OWNIP}" ]; then
        _find_correct_ip
        _MY_OWNIP="${_LOC_IP}"
      else
        _LOC_IP="${_MY_OWNIP}"
      fi
    fi
    if [ -z "${_MY_OWNIP}" ]; then
      _find_correct_ip
      _THISHTIP="${_LOC_IP}"
    else
      _THISHTIP="${_MY_OWNIP}"
    fi
    _LOC_DOM="${_DOMAIN}"
    _find_correct_ip
    _THISRDIP="${_LOC_IP}"
    if [ "${_THISRDIP}" = "${_THISHTIP}" ]; then
      _DO_NOTHING=YES
    else
      _msg "ERROR: ${_DOMAIN} doesn't point to your IP: ${_THISHTIP}"
      _msg "Please make sure you have a valid A record in your DNS"
      _msg "It is also possible that DNS change didn't propagate yet"
      _msg "Bye"
      _clean_pid_exit _satellite_if_check_dns_a
    fi
  else
    if [ -z "${_MY_OWNIP}" ]; then
      _LOC_DOM="${_DOMAIN}"
      _find_correct_ip
      _THISHTIP="${_LOC_IP}"
      _THISRDIP="${_LOC_IP}"
    else
      _THISHTIP="${_MY_OWNIP}"
      _THISRDIP="${_MY_OWNIP}"
    fi
  fi
}

_satellite_checkpoint() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_checkpoint"
    _debug_proc
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    echo " "
    _msg "START -> checkpoint: "
  fi

  export _OS_DIST=$(lsb_release -ar 2>/dev/null | grep -i distributor | cut -s -f2)
  export _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)

  if [ "${_STATUS}" = "INIT" ]; then
    _modeDetect="installation"
    _optInf="${_CLIENT_OPTION} / ${_CLIENT_SUBSCR} / ${_CLIENT_CORES} C"
    cat <<EOF

    * Your email address is ${_MY_OCTO_EMAIL}
    * Your client email address is ${_CLIENT_EMAIL}
    * Your Ægir control panel for this instance will be available at:
        https://${_DOMAIN}
    * Your Ægir system user for this instance will be ${_USER}
    * This Octopus will use PHP-CLI ${_PHP_CLI_VERSION} for all sites
    * This Octopus will use PHP-FPM ${_PHP_FPM_VERSION} for all sites
    * This Octopus includes platforms: ${_PLATFORMS_LIST}
    * This Octopus options are listed as ${_optInf}

EOF
  else
    _modeDetect="upgrade"
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _optInf="${_CLIENT_OPTION} / ${_CLIENT_SUBSCR} / ${_CLIENT_CORES} C"
      cat <<EOF

    * Your Ægir control panel for this instance is available at:
        https://${_DOMAIN}
    * Your Ægir system user for this instance is ${_USER}
    * This Octopus will use PHP-CLI ${_PHP_CLI_VERSION} for all sites
    * This Octopus will use PHP-FPM ${_PHP_FPM_VERSION} for all sites
    * This Octopus includes platforms: ${_PLATFORMS_LIST}
    * This Octopus options are listed as ${_optInf}

EOF
    else
      echo " "
      _thiSys="${_OS_DIST}/${_OS_CODE}"
      _msg "This Octopus System is ${_thiSys}"
      _msg "This Octopus PHP FPM/CLI version is ${_PHP_FPM_VERSION}/${_PHP_CLI_VERSION}"
      _msg "This Octopus URL address is ${_DOMAIN}"
      echo " "
    fi
  fi

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "8s before we will continue..."
    export _DEBUG_MODE="${_DEBUG_MODE}"
    if [ ! -z "${_USE_MIR}" ]; then
      export _USE_MIR="${_USE_MIR}"
    fi
  fi
  sleep 8
}

_satellite_pre_cleanup() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_pre_cleanup"
    _debug_proc
  fi
  rm -f /tmp/cache.inc*
  rm -f /opt/tmp/status-*
  # Only this instance's own signal dir. /opt/tmp/state/<user> is per-instance
  # (0700, instance-owned) and the master keeps its own state/aegir, so purging
  # the whole state root here destroys the markers of any other run in flight:
  # that run finishes its work but cannot stamp status-AegirSetupA-OK and dies
  # with a phantom FATAL. An empty _USER would resolve to the state root itself,
  # so skip rather than widen.
  if [ -n "${_USER}" ]; then
    rm -rf "/opt/tmp/state/${_USER}"
    # Root's own marker dir for this instance (AegirSetupA OK/FAIL) -- same
    # per-run purge, same scoping.
    rm -rf "/opt/tmp/state/.root/${_USER}"
  fi
  rm -rf /tmp/drush_make_tmp*
  rm -rf /tmp/make_tmp*
  rm -f /tmp/pm-updatecode*
  if [ -d "/home/${_USER}.ftp/" ]; then
    _disable_chattr ${_USER}.ftp
  fi
}

### Run inside the real vhost.d: true when ./$1 is a regular file whose name
### is a host name other than $2 (the hostmaster's), read as _acct_read_here
### reads it, that declares the db_* set without the nginx db variables. A
### vhost file is named by the site's URI, so anything outside the hostname
### alphabet is not a site of ours.
_satellite_dbvars_old_here() {
  local _t
  [ -f "./${1}" ] && [ ! -L "./${1}" ] || return 1
  case "${1}" in .*|https.*) return 1 ;; esac
  [ "${1}" = "${2}" ] && return 1
  case "${1}" in *[!A-Za-z0-9.-]*) return 1 ;; esac
  _t="$(_acct_read_here "${1}")"
  case "${_t}" in *'set $boa_db_type'*) return 1 ;; esac
  case "${_t}" in *'fastcgi_param db_type'*) ;; *) return 1 ;; esac
  return 0
}

### Each such vhost printed as "<name>", for the PHP array below; the name
### becomes a PHP string literal.
_satellite_dbvars_list_here() {
  local _v _d
  for _v in ./*; do
    _d="${_v#./}"
    _satellite_dbvars_old_here "${_d}" "${1}" || continue
    printf '"%s",' "${_d}"
  done
}

### The set lines a site's Verify would print after the include line, made
### from what the same server block already passes the main PHP location:
### each server-level fastcgi_param db_* token, copied as written, so nginx
### hands the include's own locations the very values it hands the pages.
### The vhost templates have urlencoded those values since they first passed
### them, so a block without the db_creds_urlencoded marker gets it too, as
### a fresh render has it; a cloaked settings.php then decodes a password
### holding characters urlencode changes. A block without the include line
### or without all six params is left as it is, and so is a value that is
### not one plain or double-quoted token (fastcgi_param takes a third
### argument that set refuses).
_SATELLITE_DBVARS_AWK='
{ L[NR] = $0 }
/^[ \t]*server[ \t]*[{]/ { b++ }
{ B[NR] = b }
/^[ \t]*fastcgi_param[ \t]+db_(type|name|user|passwd|host|port|creds_urlencoded)[ \t]/ {
  s = $0
  sub(/^[ \t]*fastcgi_param[ \t]+db_/, "", s)
  k = s; sub(/[ \t].*$/, "", k)
  t = s; sub(/^[^ \t]+[ \t]+/, "", t)
  if (t ~ /;[ \t]*$/) {
    sub(/;[ \t]*$/, "", t)
    if (t ~ /^[^ \t;"\047\\]+$/ || t ~ /^"[^";\\]*"$/) V[b, k] = t
  }
}
/^[ \t]*set[ \t]+[$]boa_db_type[ \t]/ { S[b] = 1 }
END {
  n = split("type name user passwd host port", K, " ")
  for (i = 1; i <= NR; i++) {
    print L[i]
    c = B[i]
    if (L[i] !~ /^[ \t]*include[ \t]+[^;]*\/nginx_vhost_common[.]conf;[ \t]*$/ || (c in S)) continue
    ok = 1
    for (j = 1; j <= n; j++) if (!((c, K[j]) in V)) ok = 0
    if (!ok) continue
    for (j = 1; j <= n; j++) printf "  set $boa_db_%s %s;\n", K[j], V[c, K[j]]
    if ((c, "creds_urlencoded") in V) printf "  set $boa_db_creds_urlencoded %s;\n", V[c, "creds_urlencoded"]
    else {
      print "  fastcgi_param db_creds_urlencoded 1;"
      print "  set $boa_db_creds_urlencoded \"1\";"
    }
  }
}'

### Run inside the real vhost.d: ./$1 given the set lines, read once and put
### back as _ltd_sed_here does (never through a link or from a FIFO, with
### the owner, group and mode it had), and its name printed, only when the
### lines went in. $2 keeps, per name, the original (orig/), what was
### written (new/) and the ids (ids/) for a restore. A file that changed
### between the read and the write (a task rendering it) is left to its
### Verify.
_satellite_dbvars_set_here() {
  local LC_ALL=C
  local _fmt='%F|%u|%g|%a|%s|%h|%d:%i|%y'
  local _st _st2 _typ _uid _gid _mod _sz _nl _n0 _n1
  _st=$(stat -c "${_fmt}" -- "./${1}" 2> /dev/null) || return 1
  IFS='|' read -r _typ _uid _gid _mod _sz _nl _ <<< "${_st}"
  case "${_typ}" in
    "regular file") ;;
    *) return 1 ;;
  esac
  [[ "${_sz}" =~ ^[0-9]+$ ]] && [ "${_sz}" -lt 1048576 ] \
    && [ "${_nl}" = "1" ] || return 1
  if ! timeout 10 dd if="./${1}" iflag=nofollow,nonblock,fullblock \
    bs=1048576 count=1 status=none > "${2}/orig/${1}" 2> /dev/null \
    || [ "$(stat -c %s -- "${2}/orig/${1}" 2> /dev/null)" != "${_sz}" ] \
    || ! awk "${_SATELLITE_DBVARS_AWK}" "${2}/orig/${1}" > "${2}/new/${1}" 2> /dev/null; then
    rm -f -- "${2}/orig/${1}" "${2}/new/${1}"
    return 1
  fi
  # changed means the set lines went in, never a byte the copy added
  _n0=$(grep -c '^[[:space:]]*set \$boa_db_type ' "${2}/orig/${1}")
  _n1=$(grep -c '^[[:space:]]*set \$boa_db_type ' "${2}/new/${1}")
  _st2=$(stat -c "${_fmt}" -- "./${1}" 2> /dev/null)
  if [ "${_n1}" -le "${_n0}" ] || [ "${_st2}" != "${_st}" ] \
    || ! printf '%s %s %s\n' "${_uid}" "${_gid}" "${_mod}" > "${2}/ids/${1}" \
    || ! _ltd_put_ids_here "${1}" "${_uid}" "${_gid}" "${_mod}" x \
      < "${2}/new/${1}"; then
    rm -f -- "${2}/orig/${1}" "${2}/new/${1}" "${2}/ids/${1}"
    return 1
  fi
  printf '%s\n' "${1}"
}

### Run inside the real vhost.d: every vhost _satellite_dbvars_old_here
### selects given its set lines ($1 = the hostmaster's name, $2 = the
### backup directory); the changed names printed.
_satellite_dbvars_set_all_here() {
  local _v _d
  for _v in ./*; do
    _d="${_v#./}"
    _satellite_dbvars_old_here "${_d}" "${1}" || continue
    _satellite_dbvars_set_here "${_d}" "${2}"
  done
}

### Run inside the real vhost.d: each name on stdin put back from the
### original and ids kept in $1, only while it still holds what was written
### (a task may have rendered it since); the names not put back printed.
_satellite_dbvars_restore_here() {
  local _d _uid _gid _mod
  while read -r _d; do
    [ -n "${_d}" ] || continue
    if [ -f "${1}/orig/${_d}" ] \
      && read -r _uid _gid _mod < "${1}/ids/${_d}" \
      && _acct_read_here "${_d}" | cmp -s - "${1}/new/${_d}" \
      && _ltd_put_ids_here "${_d}" "${_uid}" "${_gid}" "${_mod}" x \
        < "${1}/orig/${_d}"; then
      continue
    fi
    printf '%s\n' "${_d}"
  done
}

### A site Verify can fail for reasons of its own (a PHP its codebase cannot
### run, a broken platform), and its vhost then keeps passing the include's
### own locations empty credentials, so the site's scheduled cron answers
### 500 until some later Verify succeeds. The pass therefore writes the set
### lines itself, from the vhost's own params, for every vhost the include
### would leave without them, when nginx accepts the result; the Verify
### queued below stays the way for a vhost this cannot change.
_satellite_dbvars_write_set_lines() {
  local _vhd="${_ROOT}/config/server_master/nginx/vhost.d"
  local _bak _done _n _left
  [ -n "$(_acct_in_real_dir "${_vhd}" _satellite_dbvars_list_here "${_DOMAIN}")" ] \
    || return 0
  command -v nginx > /dev/null 2>&1 || return 0
  # a task still running (the pass's own dispatch waits for them only so
  # long) may render a vhost while this writes it
  if pgrep -u "${_USER}" -f "drush.php.*hosting-task" > /dev/null 2>&1; then
    _msg "NOTE: a ${_USER} task is still running; the db-variables set lines are left to the site Verifies"
    return 0
  fi
  if ! nginx -t > /dev/null 2>&1; then
    _msg "NOTE: nginx -t fails before the db-variables set lines; left to the site Verifies"
    return 0
  fi
  _bak="/var/backups/boa-dbvars/${_USER}/$(date +%y%m%d-%H%M%S)"
  mkdir -p "${_bak}/orig" "${_bak}/new" "${_bak}/ids" \
    && chmod 700 /var/backups/boa-dbvars "${_bak}" || return 0
  _done="$(_acct_in_real_dir "${_vhd}" _satellite_dbvars_set_all_here "${_DOMAIN}" "${_bak}")"
  if [ -z "${_done}" ]; then
    rmdir "${_bak}/orig" "${_bak}/new" "${_bak}/ids" "${_bak}" 2> /dev/null
    return 0
  fi
  _n=$(printf '%s\n' "${_done}" | wc -l)
  if ! nginx -t > /dev/null 2>&1; then
    _left="$(printf '%s\n' "${_done}" \
      | _acct_in_real_dir "${_vhd}" _satellite_dbvars_restore_here "${_bak}")"
    if [ -n "${_left}" ] || ! nginx -t > /dev/null 2>&1; then
      _msg "ALERT: nginx -t rejected the db-variables set lines in ${_n} vhost(s) and the restore did not end it; see ${_bak}"
    else
      _msg "ALERT: nginx -t rejected the db-variables set lines in ${_n} vhost(s); restored, left to the site Verifies"
    fi
    return 0
  fi
  _mrun "service nginx reload"
  _msg "INFO: wrote the nginx db variables into ${_n} site vhost(s); originals in ${_bak}"
}

### The shared nginx include now takes the site's database credentials
### through variables the site vhost sets after the include line; a vhost
### rendered before that keeps passing EMPTY credentials to the locations
### that declare their own fastcgi_param set (/cron/<key>, update.php,
### authorize.php), and on a cloaked site those requests reach PHP with no
### database at all. The pass writes those lines itself first
### (_satellite_dbvars_write_set_lines); a site vhost is otherwise
### re-rendered only by the site's own Verify, so queue one for every such
### site that is still left once this pass has rendered the include.
### Self-limiting: a vhost carrying the lines is never queued again; Grav
### and TXP vhosts carry no credentials and are skipped; the queue runs them
### one at a time under the runner lock.
### The test for "carries credentials" is the server-level fastcgi_param
### db_* set every Drupal vhost declares (placeholders when the site has no
### database) -- NOT the urlencoded marker, which only a recent render
### carries: a vhost from an older provision holds the credentials without
### it, and that is every site not re-verified since the marker arrived.
_satellite_queue_dbvars_site_verifies() {
  local _inc="${_ROOT}/config/includes/nginx_vhost_common.conf"
  local _vhd="${_ROOT}/config/server_master/nginx/vhost.d"
  local _list="" _n
  ### _DRUSHCMD exists only in the AegirSetup child scripts; this runs in
  ### the launcher's own process, where the instance user's drush8 is on
  ### the login PATH.
  local _hmDrush="${_DRUSHCMD:-drush8}"
  ### config/ is the instance user's: the include and each vhost are read
  ### bounded inside the real directory, never through a link or from a
  ### FIFO put at the name; vhost.d is entered once for all its files.
  [ -f "${_inc}" ] && _acct_read_in "${_inc%/*}" "${_inc##*/}" \
    | grep -q '^set \$boa_db_type' || return 0
  [ -d "${_vhd}" ] || return 0
  _satellite_dbvars_write_set_lines
  _list="$(_acct_in_real_dir "${_vhd}" _satellite_dbvars_list_here "${_DOMAIN}")"
  [ -n "${_list}" ] || return 0
  ### One hostmaster bootstrap for the whole list: a per-site drush call
  ### costs seconds each and a box with hundreds of sites would spend that
  ### inside the upgrade pass. hosting_add_task QUEUES the task (folded per
  ### node); the hosting-task command would run the verify here and now.
  ### Counted only when the frontend returned the task.
  _n=$(su -s /bin/bash - ${_USER} -c "${_hmDrush} @hostmaster php-eval '\$n = 0; foreach (array(${_list}) as \$u) { \$s = hosting_get_site_by_url(\$u); if (\$s && !empty(\$s->nid)) { \$t = hosting_add_task(\$s->nid, \"verify\"); if (is_object(\$t) && !empty(\$t->nid)) { \$n++; } } } print \"queued=\" . \$n;'" 2>/dev/null)
  case "${_n}" in
    *queued=*) ;;
    *) _msg "INFO: the frontend did not answer the db-variables Verify queueing; the next pass retries"
       return 0 ;;
  esac
  _n="${_n##*queued=}"
  _n="${_n%%[^0-9]*}"
  if [ -n "${_n}" ] && [ "${_n}" -gt 0 ]; then
    _msg "INFO: queued a Verify for ${_n} site(s) whose vhost predates the nginx db variables"
  fi
}

### Run inside the real vhost.d: the site names ./$1 passes as MAIN_SITE_NAME
### that none of its server_name lines answers, one per line ($2 = the
### hostmaster's name, never judged). A site whose aliases redirected to a
### name it was renamed away from got such a vhost from provision: the main
### block served the old name and nothing answered the site's own, its
### scheduled cron included. The file is read as _satellite_dbvars_old_here
### reads it.
_satellite_unanswered_here() {
  [ -f "./${1}" ] && [ ! -L "./${1}" ] || return 0
  case "${1}" in .*|https.*) return 0 ;; esac
  [ "${1}" = "${2}" ] && return 0
  case "${1}" in *[!A-Za-z0-9.-]*) return 0 ;; esac
  _acct_read_here "${1}" | awk '
    $1 == "server_name" { for (i = 2; i <= NF; i++) { t = $i; sub(/;$/, "", t); S[t] = 1 } }
    $1 == "fastcgi_param" && $2 == "MAIN_SITE_NAME" {
      t = $3; sub(/;$/, "", t); if (t ~ /^[A-Za-z0-9.-]+$/) M[t] = 1
    }
    END { for (m in M) if (!(m in S)) print m }'
}

### Each such site printed as "<name>", for the PHP array below.
_satellite_unanswered_list_here() {
  local _v _d _m
  for _v in ./*; do
    _d="${_v#./}"
    while read -r _m; do
      [ -n "${_m}" ] && printf '"%s",' "${_m}"
    done < <(_satellite_unanswered_here "${_d}" "${1}")
  done
}

### Provision now always answers a site's own name (served, or redirected to
### the chosen domain), but only a Verify renders the vhost again: queue one
### for every site whose vhost still leaves its own name to nginx's default
### server. Self-limiting: a vhost answering the name is never queued again.
_satellite_queue_unanswered_site_verifies() {
  local _vhd="${_ROOT}/config/server_master/nginx/vhost.d"
  local _list="" _n
  local _hmDrush="${_DRUSHCMD:-drush8}"
  [ -d "${_vhd}" ] || return 0
  _list="$(_acct_in_real_dir "${_vhd}" _satellite_unanswered_list_here "${_DOMAIN}")"
  [ -n "${_list}" ] || return 0
  _n=$(su -s /bin/bash - ${_USER} -c "${_hmDrush} @hostmaster php-eval '\$n = 0; foreach (array(${_list}) as \$u) { \$s = hosting_get_site_by_url(\$u); if (\$s && !empty(\$s->nid)) { \$t = hosting_add_task(\$s->nid, \"verify\"); if (is_object(\$t) && !empty(\$t->nid)) { \$n++; } } } print \"queued=\" . \$n;'" 2>/dev/null)
  case "${_n}" in
    *queued=*) ;;
    *) _msg "INFO: the frontend did not answer the site-name Verify queueing; the next pass retries"
       return 0 ;;
  esac
  _n="${_n##*queued=}"
  _n="${_n%%[^0-9]*}"
  if [ -n "${_n}" ] && [ "${_n}" -gt 0 ]; then
    _msg "INFO: queued a Verify for ${_n} site(s) whose vhost did not answer the site's own name"
  fi
}

### Run inside the real vhost.d: ./$1 when it is a site vhost that still tests
### the account's http-off.pid in nginx by its path ($2 = the account's root,
### $3 = the hostmaster's name, never judged). Only Grav and Textpattern
### vhosts carry that test; one rendered with the gate left to PHP names no
### such path. The file is read as _satellite_unanswered_here reads it.
_satellite_http_off_path_here() {
  [ -f "./${1}" ] && [ ! -L "./${1}" ] || return 1
  case "${1}" in .*|https.*) return 1 ;; esac
  [ "${1}" = "${3}" ] && return 1
  case "${1}" in *[!A-Za-z0-9.-]*) return 1 ;; esac
  _acct_read_here "${1}" | grep -qF "if (-f ${2}/static/control/http-off.pid)"
}

### Each such site printed as "<name>", for the PHP array below.
_satellite_http_off_path_list_here() {
  local _v _d
  for _v in ./*; do
    _d="${_v#./}"
    if _satellite_http_off_path_here "${_d}" "${1}" "${2}"; then
      printf '"%s",' "${_d}"
    fi
  done
}

### Grav and Textpattern sites test the migration's 503 gate in nginx by
### path, which a control folder another account's login made holds as well
### as the account's own. A vhost a Verify renders once BOA's gate file
### (global-http-off.php) is there and the setup file Grav vhosts then name
### (global-grav-gate.php) includes it leaves the gate to PHP, by the
### own-folder rule Drupal and Backdrop sites follow;
### nothing re-verifies such a site by itself, so queue one Verify for every
### vhost still testing the path, once the account's provision renders the
### PHP form. Self-limiting: a vhost rendered so is never queued again.
_satellite_queue_http_off_site_verifies() {
  local _vhd="${_ROOT}/config/server_master/nginx/vhost.d"
  local _prv="${_ROOT}/.drush/sys/provision"
  local _gl=/data/conf/global
  local _list="" _n
  local _hmDrush="${_DRUSHCMD:-drush8}"
  [ -d "${_vhd}" ] || return 0
  { [ -f "${_gl}/global-http-off.php" ] && [ ! -L "${_gl}/global-http-off.php" ]; } \
    || return 0
  _acct_read_in "${_gl}" global-grav-gate.php | grep -qF "${_gl}/global-http-off.php" \
    || return 0
  _acct_read_in "${_prv}/grav/templates" grav_locations.tpl.php \
    | grep -qF "provision_http_off_in_php" || return 0
  _acct_read_in "${_prv}/txp/templates" vhost_txp.tpl.php \
    | grep -qF "provision_http_off_in_php" || return 0
  _list="$(_acct_in_real_dir "${_vhd}" _satellite_http_off_path_list_here "${_ROOT}" "${_DOMAIN}")"
  [ -n "${_list}" ] || return 0
  _n=$(su -s /bin/bash - ${_USER} -c "${_hmDrush} @hostmaster php-eval '\$n = 0; foreach (array(${_list}) as \$u) { \$s = hosting_get_site_by_url(\$u); if (\$s && !empty(\$s->nid)) { \$t = hosting_add_task(\$s->nid, \"verify\"); if (is_object(\$t) && !empty(\$t->nid)) { \$n++; } } } print \"queued=\" . \$n;'" 2>/dev/null)
  case "${_n}" in
    *queued=*) ;;
    *) _msg "INFO: the frontend did not answer the migration-gate Verify queueing; the next pass retries"
       return 0 ;;
  esac
  _n="${_n##*queued=}"
  _n="${_n%%[^0-9]*}"
  if [ -n "${_n}" ] && [ "${_n}" -gt 0 ]; then
    _msg "INFO: queued a Verify for ${_n} Grav or Textpattern site(s) whose vhost tests the migration gate by path"
  fi
}

_satellite_post_cleanup() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_post_cleanup"
    _debug_proc
  fi
  if [ -d "/home/${_USER}.ftp/" ]; then
    _enable_chattr ${_USER}.ftp
  fi
  rm -f /tmp/cache.inc*
  rm -rf /var/opt/*
  rm -rf /tmp/drush_make_tmp*
  rm -rf /tmp/make_tmp*
  rm -f /tmp/pm-updatecode*
  [ -e "/run/boa_run.pid" ] && rm -f /run/boa_run.pid
  _acct_in_real_dir "${_ROOT}/.tmp" rm -rf -- ./cache
  # only a stale one: a worker pass started since the lock went is still
  # running, and the next account's instgrp arm waits on its pid
  local _ltdPid
  _ltdPid=$(tr -cd '0-9' 2> /dev/null < /run/manage_ltd_users.pid)
  if [ -e "/run/manage_ltd_users.pid" ] \
    && { [ -z "${_ltdPid}" ] || ! kill -0 "${_ltdPid}" 2> /dev/null; }; then
    rm -f /run/manage_ltd_users.pid
  fi
  [ -e "/run/manage_ruby_users.pid" ] && rm -f /run/manage_ruby_users.pid
}

#
# ./$1 in the current (pinned) certs/<domain>/, or the file beside it its
# link names, read as _acct_read_here reads; nothing for a link that leads
# anywhere else.
_satellite_le_file_here() {
  local _f="${1}" _t
  if [ -L "./${_f}" ]; then
    _t="$(readlink -- "./${_f}")"
    case "${_t}" in
      ""|.|..|*/*) return 1 ;;
    esac
    _f="${_t}"
  fi
  _acct_read_here "${_f}"
}
# The file $1 of the account's certs/<domain>/ (_leCrtPath), read as
# _satellite_le_file_here reads it, put at root's own $2 (0600) as a fresh
# file renamed over the name; $2 stays as it is when nothing is read.
_satellite_le_copy() {
  local _c _t="${2}.put.$$.${RANDOM}"
  _c="$(_acct_in_real_dir "${_leCrtPath}" _satellite_le_file_here "${1}")"
  [ -n "${_c}" ] || return 1
  rm -f -- "${_t}"
  ( umask 077
    printf '%s\n' "${_c}" | dd of="${_t}" conv=excl status=none 2> /dev/null ) \
    && mv -f -T -- "${_t}" "${2}" && return 0
  rm -f -- "${_t}"
  return 1
}

_satellite_letsencrypt_crt_key_copy() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_letsencrypt_crt_key_copy"
    _debug_proc
  fi
  if [ -e "${_leCrtPath}/fullchain.pem" ]; then
    _crtPath="${_leCrtPath}/fullchain.pem"
  elif [ -e "${_leCrtPath}/cert.pem" ]; then
    _crtPath="${_leCrtPath}/cert.pem"
  fi
  _keyPath="${_leCrtPath}/privkey.pem"
  ### tools/le is the instance user's: the certificate and the key are read
  ### bounded inside the real certs/<domain>/, through a link only to a file
  ### beside it (as the client links each name to a versioned file), and
  ### written as root's own 0600 files, only under the account's own front.
  if [[ ! "${_DOMAIN}" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] \
    || ! _satellite_front_free "${_DOMAIN}"; then
    _msg "NOTE: the ${_USER} front is not a host name this account may use; certificate not copied"
    return 0
  fi
  if [ -e "${_crtPath}" ]; then
    _satellite_le_copy "${_crtPath##*/}" "/etc/ssl/private/${_DOMAIN}.crt"
  fi
  if [ -e "${_keyPath}" ]; then
    _satellite_le_copy privkey.pem "/etc/ssl/private/${_DOMAIN}.key"
  fi
}

_satellite_letsencrypt_vhost_sync() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_letsencrypt_vhost_sync"
    _debug_proc
  fi
  [ -e "/root/.ssl.proxy.cnf" ] && rm -f /root/.ssl.proxy.cnf
  _PHP_SV=${_PHP_FPM_VERSION//[^0-9]/}
  _PHP_CN="www${_PHP_SV}"
  sed -i "s/127.0.0.1:9000;/unix:\/var\/run\/${_PHP_CN}.fpm.socket;/g" ${_Ssl}
  wait
  if [ -e "${_crtPath}" ]; then
    _crtPath=${_crtPath//\//\\\/}
    sed -i "s/ssl_certificate .*/ssl_certificate              ${_crtPath};/g" ${_Ssl}
    wait
  fi
  if [ -e "${_keyPath}" ]; then
    _keyPath=${_keyPath//\//\\\/}
    sed -i "s/ssl_certificate_key .*/ssl_certificate_key          ${_keyPath};/g" ${_Ssl}
    wait
  fi
  ### No DH parameters: no DHE suite is left in the TLS 1.2 list.
  sed -i "/^[[:space:]]*ssl_dhparam[[:space:]]/d" ${_Ssl}
  ### Mirror xoct's KTLS opt-out strip here, at the tar-delivered layer:
  ### the fetched xoct can lag this lib, and a stale copy would regenerate
  ### the front with KTLS against the opt-out, re-triggering the update
  ### check on every upgrade while nginx keeps serving KTLS.
  [ -e "/etc/nginx/no_ktls.conf" ] \
    && sed -i "/ssl_conf_command Options.*KTLS/d" ${_Ssl}
  ### The control panel front does not offer HTTP/3. A reload hands the
  ### shared UDP sockets to the new workers, so a QUIC transfer in flight
  ### is cut within seconds of every reload, while a TCP one drains on the
  ### old worker. Reloads follow tasks and ban-list updates every few
  ### minutes, so a multi-gigabyte backup download never completed over
  ### HTTP/3. Alt-Svc clear makes a browser drop the alternative it cached
  ### from earlier visits. Same two-layer shape as the KTLS strip above:
  ### the fetched generator can lag this lib.
  sed -i "/^[[:space:]]*listen .*:443 quic;/d; /^[[:space:]]*http3\(_hq\)\?[[:space:]].*on;/d" ${_Ssl}
  if ! grep -q "Alt-Svc" ${_Ssl}; then
    sed -i "s/^\([[:space:]]*\)proxy_buffering[[:space:]].*off;/&\n\1proxy_hide_header          Alt-Svc;\n\1add_header                 Alt-Svc clear always;/" ${_Ssl}
  fi
  ### The template's crawler guard check stays only while the installed zones
  ### file declares the variable it reads; the generator takes it out by the
  ### same test, and an older fetched copy of it does not.
  if ! grep -qF 'map $boa_fleet_uaid $boa_fleet_block {' /etc/nginx/conf.d/limit-req-zones-boa.conf 2> /dev/null; then
    sed -i '/^  ### BOA-FLEET-GUARD-BEGIN$/,/^  ### BOA-FLEET-GUARD-END$/d' ${_Ssl}
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: Reloading Nginx..."
    _mrun "service nginx reload"
  else
    _mrun "service nginx reload"
  fi
}

_satellite_ssl_proxy_template_refresh() {
  ### xoct ssl-gen renders the panel proxy from /var/xdrago/conf/ssl_proxy.conf,
  ### which only a barracuda pass refreshes. An octopus pass that runs first
  ### would regenerate from the stale template on every pass until then, so take
  ### the template from this pass's own build tree when it carries a marker the
  ### deployed one lacks. The newest marker is enough: each template carries
  ### every older one.
  local _tpl="/var/xdrago/conf/ssl_proxy.conf"
  local _src="${_bldPth}/aegir/tools/system/conf/ssl_proxy.conf"
  grep -q BOA-FLEET-GUARD-BEGIN "${_tpl}" 2>/dev/null && return 0
  grep -q BOA-FLEET-GUARD-BEGIN "${_src}" 2>/dev/null || return 0
  mkdir -p /var/xdrago/conf
  cp -af "${_src}" "${_tpl}"
}

# A server_name line of a file in the current (pinned) vhost.d names $1 as one
# of its names (links inside are not followed, FIFOs and devices skipped).
_satellite_vhd_names_here() {
  local _re="${1//./\\.}"
  grep -rqsE -D skip \
    "^[[:space:]]*server_name([[:space:]][^;]*)?[[:space:]]${_re}([[:space:];]|$)" . 2> /dev/null
}

#
# A panel front of this account under a name it no longer has: the include
# a host rename left when its renameaegirhost had no park of the old name's
# (before 2026-09-06, or the copy of a restored box not fetched yet). It
# keeps answering that name's HTTPS and names that name's certificate, so
# nginx -t fails box-wide the day that certificate goes. Parked as the rename
# parks it, and only such a file: the header names this account and the
# first server_name is the file's own name, as xoct ssl-gen writes a panel
# front (a relay answers "_"), and it is not the current panel name (_DOMAIN,
# log/domain.txt) or a name a vhost of this account carries, as its file name
# or in a server_name line (a site's alias lives in the site's own vhost). The
# files go to root's own dated dir. When nginx -t passed before the move and
# fails after it they are put back; when it failed already (another account's
# stale include, any other file) they stay parked, or no pass could ever
# clear a box where two accounts each keep one.
_satellite_park_stale_panel_proxies() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_park_stale_panel_proxies"
    _debug_proc
  fi
  local _preD="/var/aegir/config/server_master/nginx/pre.d"
  local _vhd="${_ROOT}/config/server_master/nginx/vhost.d"
  local _p _n _x _t _stamp _bak="" _moved="" _pre=""
  [ -d "${_preD}" ] && [ ! -L "${_preD}" ] || return 0
  # an unreadable vhost.d would read as "no vhost of that name" for all
  _acct_in_real_dir "${_vhd}" true || return 0
  _stamp="$(_acct_read_in "${_ROOT}/log" domain.txt | head -n1 | tr -d ' \r\n')"
  for _p in "${_preD}/z_${_USER}."*_ssl_proxy.conf; do
    [ -f "${_p}" ] && [ ! -L "${_p}" ] || continue
    _n="${_p##*/}"
    _x="${_n#z_${_USER}.}"
    _x="${_x%_ssl_proxy.conf}"
    [[ "${_x}" =~ ^[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)+$ ]] || continue
    [ "${_USER}.${_x}" != "${_DOMAIN}" ] || continue
    [ "${_USER}.${_x}" != "${_stamp}" ] || continue
    _t="$(_acct_read_in "${_preD}" "${_n}")"
    [ "$(awk '/^### Secure HTTPS proxy \(START\) / { print $6; exit }' <<< "${_t}")" = "${_USER}" ] \
      || continue
    [ "$(awk '$1 == "server_name" { sub(/;$/, "", $2); print $2; exit }' <<< "${_t}")" = "${_USER}.${_x}" ] \
      || continue
    if _acct_in_real_dir "${_vhd}" test -e "./${_USER}.${_x}" \
      || _acct_in_real_dir "${_vhd}" test -L "./${_USER}.${_x}" \
      || _acct_in_real_dir "${_vhd}" _satellite_vhd_names_here "${_USER}.${_x}"; then
      continue
    fi
    if [ -z "${_bak}" ]; then
      if nginx -t > /dev/null 2>&1; then
        _pre=ok
      else
        _pre=failed
      fi
      _bak="/var/backups/panel-proxy/${_USER}/$(date +%y%m%d-%H%M%S)"
      mkdir -p "${_bak}" && chmod 700 /var/backups/panel-proxy "${_bak}" || return 0
    fi
    if _acct_in_real_dir "${_preD}" mv -f -T -- "./${_n}" "${_bak}/${_n}"; then
      _moved="${_moved} ${_n}"
      _msg "${_STATUS} A: stale panel SSL proxy include ${_n} parked in ${_bak}"
    else
      _msg "${_STATUS} A: NOTE: stale panel SSL proxy include ${_n} not parked"
    fi
  done
  if [ -z "${_moved}" ]; then
    [ -n "${_bak}" ] && rmdir "${_bak}" 2> /dev/null
    return 0
  fi
  if nginx -t > /dev/null 2>&1; then
    _mrun "service nginx reload"
  elif [ "${_pre}" = "ok" ]; then
    for _n in ${_moved}; do
      mv -f -T -- "${_bak}/${_n}" "${_preD}/${_n}"
    done
    rmdir "${_bak}" 2> /dev/null
    _msg "${_STATUS} A: NOTE: nginx -t fails without${_moved}; put back"
  else
    _msg "${_STATUS} A: NOTE: nginx -t failed before the park and still fails;${_moved} stay in ${_bak}"
  fi
}

_satellite_letsencrypt_vhost_setup() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_letsencrypt_vhost_setup"
    _debug_proc
  fi
  _ifvHst="YES"
  _leRoot="${_ROOT}/tools/le"
  _leKeyJ="${_leRoot}/tools/le/private_key.json"
  _leKeyP="${_leRoot}/tools/le/private_key.pem"
  _leCrtPath="${_leRoot}/certs/${_DOMAIN}"
  _exeLe="${_leRoot}/dehydrated"
  _Ssl="/var/aegir/config/server_master/nginx/pre.d/z_${_DOMAIN}_ssl_proxy.conf"
  ### /root/.ssl.proxy.cnf is one line of five blank-separated fields, the
  ### fourth one address: the first of the client addresses goes there.
  if [ -e "${_leRoot}/.ctrl/ssl-demo-mode.pid" ] \
    && [ -e "${_leRoot}/config.sh" ]; then
    if [ -e "${_Ssl}" ]; then
      rm -f ${_Ssl}
      _ifvHst="NO"
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "${_STATUS} A: Reloading Nginx..."
        _mrun "service nginx reload"
      else
        _mrun "service nginx reload"
      fi
    fi
  fi
  if [ "${_ifvHst}" = "YES" ]; then
    if [ -e "${_leCrtPath}/fullchain.pem" ] \
      || [ -e "${_leCrtPath}/cert.pem" ]; then
      if [ -e "${_Ssl}" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "${_STATUS} A: pre.d/z_${_DOMAIN}_ssl_proxy.conf exists, OK!"
        fi
        _satellite_letsencrypt_crt_key_copy
        ### The panel front carries no QUIC listener and clears Alt-Svc
        ### (see _satellite_letsencrypt_vhost_sync); either one missing
        ### marks a front written before that and needing one regen.
        _HTTP3_TEST=$(grep -E "^[[:space:]]*(listen .* quic;|http3)" ${_Ssl} 2>&1)
        _ALTSVC_TEST=$(grep "Alt-Svc clear" ${_Ssl} 2>&1)
        _KTLS_TEST=$(grep KTLS ${_Ssl} 2>&1)
        _RPRT_TEST=$(grep reuseport ${_Ssl} 2>&1)
        _SQLADMIN_TEST=$(grep sqladmin ${_Ssl} 2>&1)
        ### The /sqladmin crawler drop and css allow-list arrived together,
        ### so their absence marks a pre-hardening vhost needing one regen.
        _SQLADMCRWL_TEST=$(grep is_crawler ${_Ssl} 2>&1)
        _HTTPVER_TEST=$(grep proxy_http_version ${_Ssl} 2>&1)
        ### The loopback-only path refusal (FPM status and ping, cron, stub
        ### status) arrived later; a front without it proxies those paths to
        ### the panel vhost from the box's own address, which admits them.
        _PANELLOCAL_TEST=$(grep boa_panel_local ${_Ssl} 2>&1)
        ### The IDS ban and the panel's own IP lists came after that; without
        ### them the panel vhost judges this proxy's address, which the lists
        ### always admit, so a locked panel answered anyone over HTTPS.
        _PANELLOCK_TEST=$(grep boa_panel_lock ${_Ssl} 2>&1)
        ### The backend drop came after that (its gate's variable marks it);
        ### without it this front answers 502 where the panel vhost closed
        ### the connection on purpose.
        _BOADROP_TEST=$(grep upstream_bytes_sent ${_Ssl} 2>&1)
        ### The header buffer came with it; without it a panel answer whose
        ### headers pass nginx's 4k default is a 502 over HTTPS.
        _HDRBUF_TEST=$(grep proxy_buffer_size ${_Ssl} 2>&1)
        _PHP_SV=${_PHP_FPM_VERSION//[^0-9]/}
        _PHP_CN="www${_PHP_SV}"
        _FPM_SOCKET_VAR=$(grep "unix:/var/run/${_PHP_CN}.fpm.socket" ${_Ssl} 2>&1)
        _FPM_SOCKET_RUN=$(grep "unix:/run/${_PHP_CN}.fpm.socket" ${_Ssl} 2>&1)
        if [[ "${_FPM_SOCKET_VAR}" =~ "fpm.socket" ]] \
          || [[ "${_FPM_SOCKET_RUN}" =~ "fpm.socket" ]]; then
          _FPM_SOCKET_TEST="fpm.socket"
        fi
        ### KTLS opt-out aware: demand KTLS present only when the control file
        ### is absent; when _NGINX_KTLS=NO set it, demand KTLS absent instead,
        ### so the per-domain front is not regenerated in an endless loop.
        _KTLS_NEEDS_UPDATE=NO
        if [ -e "/etc/nginx/no_ktls.conf" ]; then
          [[ "${_KTLS_TEST}" =~ "KTLS" ]] && _KTLS_NEEDS_UPDATE=YES
        else
          [[ ! "${_KTLS_TEST}" =~ "KTLS" ]] && _KTLS_NEEDS_UPDATE=YES
        fi
        if [[ ! "${_FPM_SOCKET_TEST}" =~ "fpm.socket" ]] \
          || [[ "${_HTTP3_TEST}" =~ (quic|http3) ]] \
          || [[ ! "${_ALTSVC_TEST}" =~ "Alt-Svc" ]] \
          || [ "${_KTLS_NEEDS_UPDATE}" = "YES" ] \
          || [[ "${_RPRT_TEST}" =~ "reuseport" ]] \
          || [[ ! "${_SQLADMIN_TEST}" =~ "sqladmin" ]] \
          || [[ ! "${_SQLADMCRWL_TEST}" =~ "is_crawler" ]] \
          || [[ ! "${_HTTPVER_TEST}" =~ "proxy_http_version" ]] \
          || [[ ! "${_PANELLOCAL_TEST}" =~ "boa_panel_local" ]] \
          || [[ ! "${_PANELLOCK_TEST}" =~ "boa_panel_lock" ]] \
          || [[ ! "${_BOADROP_TEST}" =~ "upstream_bytes_sent" ]] \
          || [[ ! "${_HDRBUF_TEST}" =~ "proxy_buffer_size" ]]; then
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "${_STATUS} A: pre.d/z_${_DOMAIN}_ssl_proxy.conf needs update..."
          fi
          _satellite_ssl_proxy_template_refresh
          echo "${_DOMAIN} ${_THISHTIP} ${_USER} ${_CLIENT_EMAIL%% *} ${_THISHTIP}" > /root/.ssl.proxy.cnf
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            bash /opt/local/bin/xoct ssl-gen
            wait
          else
            _mrun "bash /opt/local/bin/xoct ssl-gen"
            wait
          fi
          if [ -e "${_Ssl}" ]; then
            _satellite_letsencrypt_vhost_sync
          else
            _msg "${_STATUS} A: pre.d/z_${_DOMAIN}_ssl_proxy.conf doesn't exist!"
          fi
        fi
      else
        _msg "${_STATUS} A: Creating LE vhost for Hostmaster, please wait..."
        _satellite_letsencrypt_crt_key_copy
        _satellite_ssl_proxy_template_refresh
        echo "${_DOMAIN} ${_THISHTIP} ${_USER} ${_CLIENT_EMAIL%% *} ${_THISHTIP}" > /root/.ssl.proxy.cnf
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          bash /opt/local/bin/xoct ssl-gen
          wait
        else
          _mrun "bash /opt/local/bin/xoct ssl-gen"
          wait
        fi
        if [ -e "${_Ssl}" ]; then
          _satellite_letsencrypt_vhost_sync
        else
          _msg "${_STATUS} A: pre.d/z_${_DOMAIN}_ssl_proxy.conf doesn't exist!"
        fi
      fi
    else
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "${_STATUS} A: le/certs/${_DOMAIN}/fullchain.pem doesn't exist!"
      fi
    fi
  fi
  _satellite_park_stale_panel_proxies
}

_satellite_log_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_log_update"
    _debug_proc
  fi
  ### log/ is the instance user's: the stamps are put as fresh files and
  ### the entry appended only to a regular octopus_log.txt, inside the real
  ### directory, never through a link or a FIFO put at a name (one space
  ### between words, as the unquoted echo wrote the date).
  if [ "${_STATUS}" = "INIT" ]; then
    _acct_put_in "${_ROOT}/log" date-init.txt "${_F_TIME//  / }"
  else
    _acct_put_in "${_ROOT}/log" "date-upgrade-${_THIS_CORE}.txt" "${_F_TIME//  / }"
  fi
  _OCTOPUS_VERSION_INFO="${_F_TIME} / \
    ${_OS_DIST}.${_OS_CODE} / \
    Octopus ${_X_VERSION}-${_xSrl} / \
    FPM ${_PHP_FPM_VERSION} / \
    CLI ${_PHP_CLI_VERSION}"
  echo "${_OCTOPUS_VERSION_INFO}" | fmt -su -w 2500 \
    | _acct_in_real_dir "${_ROOT}/log" _satellite_append_here octopus_log.txt
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: New entry added to ${_ROOT}/log/octopus_log.txt"
  fi
}

#
# Put the scratch root and the build tree back under root ownership.
#
# The old compensator re-owned only the /opt/tmp inode itself, so every file
# inside stayed owned by whichever satellite user ran last -- and since the
# mode normalizer leaves them 0644, that user kept write access to the shell
# libraries root sources on its next pass. Recursive on the build tree, which
# root executes and sources; the scratch root's own inode is reset too. Only
# the paths root consumes are touched, so a satellite's own scratch is left
# alone.
_satellite_normalize_scratch_owner() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_normalize_scratch_owner"
  fi
  chown root:root /opt/tmp &> /dev/null
  if [[ -d "${_bldPth}" ]]; then
    chown -R root:root "${_bldPth}" &> /dev/null
  fi
}

#
# The shared store $1 (/data/all, or /data/disk/all on an older layout) and
# ${_CORE} asserted root's at the end of the run, with the modes the
# platform build leaves them in. Root builds the shared trees and nothing
# is handed over (_satellite_build_shared); an earlier release handed the
# whole store to the account until this point,
# and it could have put a link or a hard link at any name there: every
# directory is entered as the real directory before anything is done in it,
# every walk
# goes through _satellite_reown_here or a handle-based mode setter (never a
# link, nor a hard-linked file), and the daily sweep hands the whole store
# back to root first, before any mode is set in it. /data/conf, never handed
# over, is asserted root's again the same way (_satellite_conf_root_here).
_satellite_shared_back() {
  local _b
  _b="$(cd -P -- "${1}" 2> /dev/null && /bin/pwd -P)"
  [ -n "${_b}" ] || return 0
  if [ ! -f "${1}/permissions-fix-${_xSrl}-${_X_VERSION}-${_TODAY}.info" ]; then
    _acct_in_real_dir "${_b}" _satellite_shared_fix_here &> /dev/null
  fi
  chown root:root "${1}" &> /dev/null
  _acct_in_real_dir "${_CORE}" chown -h root:root . &> /dev/null
  _acct_in_real_dir "${_CORE}" _acct_in_real_dir ./o_contrib \
    _satellite_root_back_here &> /dev/null
  _acct_in_real_dir "${_CORE}" _acct_in_real_dir ./o_contrib_seven \
    _satellite_root_back_here &> /dev/null
  _acct_in_real_dir "${_b}/000" _satellite_root_back_here &> /dev/null
  _acct_in_real_dir /data/conf _satellite_conf_root_here &> /dev/null
  _satellite_normalize_scratch_owner
  chmod 0711 /data /data/disk /data/conf &> /dev/null
  _acct_in_real_dir "${_b}" _satellite_shared_top_here &> /dev/null
}
# The old include copies of the current (pinned) global/ moved into the
# arch/ beside it (the glob expands here).
_satellite_conf_pre_here() {
  mv -f ./*inc-pre* ../arch/ &> /dev/null
  return 0
}

# /data/conf (the current, pinned directory) at the end of the run: arch/log
# made where missing and set 0755, and the old global include copies moved
# into arch/, each directory used only as the real one (a link an account
# put at arch, log or global while a run of an earlier release had handed it
# /data/conf is never followed).
_satellite_conf_arch_here() {
  mkdir -p ./arch
  _acct_in_real_dir ./arch _satellite_sub_here log chmod 0755 . || return 0
  mv -f ./global.inc-pre* ./arch/ &> /dev/null
  [ -d ./global ] && [ ! -L ./global ] \
    && _acct_in_real_dir ./global _satellite_conf_pre_here
  mv -f ./global.inc-before* ./arch/ &> /dev/null
  mv -f ./global.inc-missing* ./arch/ &> /dev/null
  return 0
}
#
# module* directories two to five levels below the current (pinned) static/,
# each set 0775 from inside it once cd -P lands on the real directory at the
# path find reported.
_satellite_static_modules_here() {
  local _s _m
  _s="$(/bin/pwd -P)"
  find . -maxdepth 5 \( -name '.?*' -prune \) \
    -o \( -path './*/*' -type d -name 'module*' -print0 \) \
    | while LC_ALL=C IFS= read -r -d '' _m; do
      ( cd -P -- "${_m}" 2> /dev/null \
        && [ "$(/bin/pwd -P)" = "${_s}/${_m#./}" ] && chmod 775 . )
    done
}

_satellite_batch_cleanup() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_batch_cleanup"
    _debug_proc
  fi
  if [ "${_STATUS}" = "INIT" ]; then
    _L_ST="install"
  else
    _L_ST="upgrade"
  fi
  _msg "Final post-${_L_ST} cleaning, one moment..."
  cd /
  chmod 711 bin boot data dev emul etc home lib lib64 lib32 media mnt &> /dev/null
  chmod 711 opt sbin selinux srv sys usr var share run &> /dev/null
  chmod 700 root &> /dev/null
  if [ -e "${_D}" ]; then
    _satellite_shared_back "${_D}"
  elif [ -e "/data/disk/all" ]; then
    _satellite_shared_back /data/disk/all
  fi
  chmod 0700 /data/u &> /dev/null
  chown root:root /data/u &> /dev/null
  rm -f /data/u/*host8* &> /dev/null
  rm -f /data/u/*o8.io* &> /dev/null
  rm -f /data/u/*boa.io* &> /dev/null
  rm -f /data/u/*aegir.cc* &> /dev/null
  ### backups/ is the instance user's (or a link into its store): its own
  ### old copies are moved into backups/system by that user.
  _satellite_as_user "_b=${_ROOT}/backups; \
    mv -f \${_b}/drupalgeddon-pre* \${_b}/system/; \
    mv -f \${_b}/drush_make-pre* \${_b}/system/; \
    mv -f \${_b}/drush-pre* \${_b}/system/; \
    mv -f \${_b}/make_local-pre* \${_b}/system/; \
    mv -f \${_b}/provision_boost-pre* \${_b}/system/; \
    mv -f \${_b}/provision_cdn-pre* \${_b}/system/; \
    mv -f \${_b}/provision_civicrm-pre* \${_b}/system/; \
    mv -f \${_b}/provision_platform_git-pre* \${_b}/system/; \
    mv -f \${_b}/provision_site_backup-pre* \${_b}/system/; \
    mv -f \${_b}/provision_tasks_extra-pre* \${_b}/system/; \
    mv -f \${_b}/provision-pre* \${_b}/system/; \
    mv -f \${_b}/registry_rebuild-pre* \${_b}/system/; \
    mv -f \${_b}/safe_cache_form_clear-pre* \${_b}/system/; \
    mv -f \${_b}/mydropwizard-pre* \${_b}/system/" &> /dev/null
  # 0755 (not 0777): the surrounding mv operations target /data/conf/arch/,
  # not /data/conf/arch/log — the log subdirectory is vestigial and has no
  # current writer. Matches the parallel fix in system.sh.inc. arch, log and
  # global are used only as the real directories (_satellite_conf_arch_here).
  _acct_in_real_dir /data/conf _satellite_conf_arch_here
  ### module* directories two to five levels below static/ made 0775. static/
  ### is group-writable: walked from the real directory (find does not
  ### follow a link), and each match is entered and checked to be the real
  ### directory at that path before its mode is set on '.', so a name
  ### swapped for a link after the walk is never followed; dot names are
  ### skipped, as the per-depth globs this replaces skipped them.
  _acct_in_real_dir "${_ROOT}/static" _satellite_static_modules_here &> /dev/null
  if [ -d "${_CORE}/${_DRUPAL7}" ]; then
    [ -d "/var/backups/trash" ] || mkdir -p /var/backups/trash
    rm -rf /var/backups/trash/*
    mv -f ${_CORE}/${_DRUPAL7} /var/backups/trash/ &> /dev/null
  fi
}

_satellite_display_url_finalize() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_display_url_finalize"
    _debug_proc
  fi
  if [ "${_STATUS}" = "INIT" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _DO_NOTHING=YES
    else
      _AEGIR_LOGIN_URL=$(_acct_in_real_dir "${_ROOT}/log" \
        _satellite_read_tail_here install.log \
        | tail --lines=11 | grep --text "^http:" 2>&1)
      if [ ! -z "${_AEGIR_LOGIN_URL}" ]; then
        echo " "
        _msg "INFO: Congratulations, Ægir Satellite have been installed successfully!"
#         _msg "NOTE! Please wait 2 min before visiting Ægir at:"
#         echo " "
#         _msg "LINK: ${_AEGIR_LOGIN_URL}"
#         echo " "
#         _msg "NOTE! The initial one-time login link will no longer work."
#         sleep 3
#         _msg "To access your Octopus Ægir control panel after the procedure is finished..."
#         _msg "...please generate a new link by running the following command:"
#         sleep 3
#         echo " "
#         echo "  su -s /bin/bash ${_USER} -c \"drush @hm uli\""
#         echo " "
#         sleep 3
      else
        _msg "ALRT! Something went wrong"
        _msg "ALRT! Please check the install log for details:"
        _msg "ALRT! ${_ROOT}/log/install.log"
      fi
    fi
  else
    _satellite_o_contrib_update_global
    _satellite_o_contrib_seven_update_global
    _satellite_o_contrib_eight_update_global
    _satellite_o_contrib_nine_update_global
    _satellite_o_contrib_ten_update_global
    _satellite_o_contrib_eleven_update_global
    _satellite_o_contrib_twelve_update_global
    _satellite_o_contrib_backdrop_update_global
  fi
  if [ ! -e "/root/.upstart.cnf" ] \
    && ! grep -qiE "^[[:space:]]*(export[[:space:]]+)?_NO_CRON_AUTOSTART=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} A: Starting the cron now"
    fi
    _mrun "service cron start"
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} A: All done!"
  fi
  _msg "BYE!"

}


_satellite_child_b_prepare_dirs_permissions() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_prepare_dirs_permissions"
    _debug_proc
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} B: Creating directories with correct permissions"
  fi
  if [ -e "${_ROOT}/aegir.sh" ]; then
    rm -f ${_ROOT}/aegir.sh
  fi
  #_DRUSH_HOSTING_TASKS_CMD="/usr/bin/drush @hostmaster hosting-tasks --force"
  _DRUSH_HOSTING_DISPATCH_CMD="${_T_CLI}/php ${_ROOT}/tools/drush/drush.php @hostmaster hosting-dispatch"
  touch ${_ROOT}/aegir.sh
  chmod 0700 ${_ROOT}/aegir.sh &> /dev/null
  echo -e \
    "#!/bin/bash\n\nPATH=.:${_T_CLI}:/usr/sbin:/usr/bin:/sbin:/bin\n \
     \n${_DRUSH_HOSTING_DISPATCH_CMD} \
     \ntouch ${_ROOT}/${_USER}-task.done" \
     | fmt -su -w 2500 | tee -a ${_ROOT}/aegir.sh >/dev/null 2>&1

  mkdir -p ${_ROOT}/aegir/distro
  # Only the parent: the platforms of a pass go into distro/<core
  # generation>, made by stage C when it builds there. A distro/<this pass>
  # made here stayed empty whenever the generation was reused (every re-run)
  # and was swept away as a ghost an hour later, and its src/<this pass>
  # twin, which nothing reads, stayed for good.
  mkdir -p ${_ROOT}/distro
  mkdir -p ${_ROOT}/src/{modules,themes}
  mkdir -p ${_ROOT}/{tools,log,u,backups,platforms,clients}
  chmod 0700 ${_ROOT}/{log,src,u} &> /dev/null
  chmod 0700 ${_ROOT}/src/{modules,themes} &> /dev/null
  chmod 0711 ${_ROOT}/{aegir,aegir/distro,distro,platforms,tools} &> /dev/null
  chmod 0750 ${_ROOT}/{backups,clients} &> /dev/null

  if [ "${_STATUS}" = "UPGRADE" ]; then
    #_msg "${_STATUS} B: UPGRADE in progress..."
    if [ -d "${_ROOT}/distro" ]; then
     #_msg "${_STATUS} B: UPGRADE v.2 in progress..."
     if [ -e "${_ROOT}/log/domain.txt" ]; then
      _DOMAIN=$(cat ${_ROOT}/log/domain.txt 2>&1)
      _DOMAIN=$(echo -n ${_DOMAIN} | tr -d "\n" 2>&1)
     fi
     #_msg "${_STATUS} B: _DOMAIN is ${_DOMAIN}"
    elif [ ! -d "${_ROOT}/distro" ]; then
     #_msg "${_STATUS} B: UPGRADE v.1 in progress..."
     #_msg "${_STATUS} B: _DISTRO is ${_DISTRO}"
     if [ -e "${_ROOT}/log/domain.txt" ]; then
      _DOMAIN=$(cat ${_ROOT}/log/domain.txt 2>&1)
      _DOMAIN=$(echo -n ${_DOMAIN} | tr -d "\n" 2>&1)
     fi
     #_msg "${_STATUS} B: _DOMAIN is ${_DOMAIN}"
    fi
  else
    true
    #_msg "${_STATUS} B: NEW AEGIR setup in progress..."
    #_msg "${_STATUS} B: _DISTRO is ${_DISTRO}"
    #_msg "${_STATUS} B: _DOMAIN is ${_DOMAIN}"
  fi
  echo ${_DOMAIN} > ${_ROOT}/log/domain.txt
}

_satellite_child_b_install_drush() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_install_drush"
    _debug_proc
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} B: Running standard installer"
  fi
  if [ "${_STATUS}" = "UPGRADE" ]; then
    mkdir -p ${_ROOT}/backups/system
    chmod 700 ${_ROOT}/backups/system
    if [ -d "${_ROOT}/aegir/config" ]; then
      if [ ! -d "${_ROOT}/config" ]; then
        cd ${_ROOT}/aegir
        mv -f config ${_ROOT}/config &> /dev/null
        ln -sfn ${_ROOT}/config ${_ROOT}/aegir/config
      fi
    fi
  fi
  ### The fresh Drush is made in a stage beside tools/drush and swapped in
  ### whole, so a Drush started meanwhile finds the old tree or the new one,
  ### never no tree, and never the stock launcher, which has no DRUSH_PHP
  ### default and runs on the first PHP on the path: the stage takes the
  ### launcher edit the pass repeats after this child, and its modes. The
  ### two names swap in one rename (_SAT_SWAP_PL); where one rename cannot
  ### do it (no tree in place, or no renameat2 on the box), the tree is moved
  ### aside first and put back when the stage cannot go in. A copy or
  ### download that fails leaves the tree in place (a copy cut short can
  ### still hold a drush.php, so its own status counts too). The tree
  ### replaced goes to backups/system.
  local _drS="./drush.new.$$" _drOk=YES _drPhp _drOld="" _drKeep=""
  # Checked cd: every name below is relative to the real tools/.
  cd -P "${_ROOT}/tools" || return 1
  # a stage a stopped pass left; a live pass's is never this old
  find . -mindepth 1 -maxdepth 1 -name "drush.new.*" -mmin +60 \
    -exec rm -rf -- {} + &> /dev/null
  rm -rf -- "${_drS}"
  mkdir -m 0700 -- "${_drS}" || return 1
  if [ -f "/opt/tools/drush/8/drush/drush.php" ]; then
    cp -af /opt/tools/drush/8/drush "${_drS}/" || _drOk=NO
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} B: Downloading drush ${_DRUSH_VERSION}..."
    fi
    # the archive unpacks drush/ in the directory it is fetched to
    ( cd -- "${_drS}" && _get_dev_ext "drush-${_DRUSH_VERSION}.tar.gz" ) || _drOk=NO
  fi
  if [ "${_drOk}" = "YES" ] && [ -f "${_drS}/drush/drush.php" ]; then
    if _drPhp="$(_satellite_drush_lnch_php)" \
      && [ -f "${_drS}/drush/drush.launcher" ]; then
      sed -i "$(_satellite_drush_lnch_sed "${_drPhp}")" \
        "${_drS}/drush/drush.launcher" &> /dev/null
    fi
    find "${_drS}/drush" -type d -exec chmod 0755 {} \; &> /dev/null
    find "${_drS}/drush" -type f -exec chmod 0644 {} \; &> /dev/null
    chmod 755 "${_drS}/drush/drush"
    chmod 755 "${_drS}/drush/drush.complete.sh"
    chmod 755 "${_drS}/drush/drush.launcher"
    chmod 755 "${_drS}/drush/drush.php"
    chmod 755 "${_drS}/drush/unish.sh"
    chmod 755 "${_drS}/drush/examples/drush.wrapper"
    chmod 755 "${_drS}/drush/examples/git-bisect.example.sh"
    chmod 755 "${_drS}/drush/examples/helloworld.script"
    if [ ! -e "./drush" ] && [ ! -L "./drush" ]; then
      mv -T -- "${_drS}/drush" ./drush &> /dev/null
    elif [ -n "${_SAT_SWAP_PL}" ] \
      && perl -e "${_SAT_SWAP_PL}" -- "${_drS}/drush" ./drush 2> /dev/null; then
      _drOld="${_drS}/drush"
    elif mv -T -- ./drush "${_drS}/old" &> /dev/null; then
      _drOld="${_drS}/old"
      if ! mv -T -- "${_drS}/drush" ./drush &> /dev/null; then
        # put back; a tree that cannot go back goes to backups/system below
        mv -T -- "${_drS}/old" ./drush &> /dev/null && _drOld=""
      fi
    fi
    if [ -n "${_drOld}" ] \
      && ! mv -f -- "${_drOld}" "${_ROOT}/backups/system/drush-pre-${_DISTRO}-${_NOW}" &> /dev/null; then
      _drKeep=YES
    fi
  fi
  # The stage goes only when it holds no tree kept nowhere else.
  if [ -n "${_drKeep}" ]; then
    _msg "NOTE: Drush tree left in ${_ROOT}/tools/${_drS#./}, backups/system took no copy"
  else
    rm -rf -- "${_drS}"
  fi
  cd "${_ROOT}/tools/drush/" || return 1
}

# The new backend, fetched and checked before the Drush step and the
# extension cleanup touch the working one: a download that fails, or that the
# signed list refuses, stops the phase here with the account's backend as it
# was.
_satellite_child_b_backend_fetch() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_backend_fetch"
    _debug_proc
  fi
  if ! _backend_stage "${_ROOT}"; then
    _msg "${_STATUS} B: FATAL ERROR: The Ægir Provision backend could not be fetched or checked"
    _msg "${_STATUS} B: FATAL ERROR: The account keeps the backend it has"
    _msg "${_STATUS} B: FATAL ERROR: Aborting AegirSetupB installer NOW!"
    touch "/opt/tmp/state/${_USER}/status-AegirSetupB-FAIL"
    exit 1
  fi
}

_satellite_child_b_drush_xts_cleanup() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_drush_xts_cleanup"
    _debug_proc
  fi
  if [ "${_STATUS}" = "UPGRADE" ]; then
    mkdir -p ${_ROOT}/backups/system
    chmod 700 ${_ROOT}/backups/system
    mv -f ${_ROOT}/backups/drush-pre* ${_ROOT}/backups/system/ &> /dev/null
    _B_EXT="provision clean_missing_modules drupalgeddon drush_ecl make_local \
      provision_boost provision_cdn provision_civicrm provision_platform_git \
      provision_site_backup provision_tasks_extra remote_import mydropwizard \
      registry_rebuild safe_cache_form_clear security_check security_review \
      utf8mb4_convert"
    for e in ${_B_EXT}; do
      if [ -e "${_ROOT}/.drush/$e" ]; then
        mv -f ${_ROOT}/.drush/$e \
          ${_ROOT}/backups/system/$e-pre-${_DISTRO}-${_NOW} &> /dev/null
        mv -f ${_ROOT}/backups/$e-pre* ${_ROOT}/backups/system/ &> /dev/null
      fi
      if [ -e "${_ROOT}/.drush/xts/$e" ]; then
        mv -f ${_ROOT}/.drush/xts/$e \
          ${_ROOT}/backups/system/$e-pre-${_DISTRO}-${_NOW} &> /dev/null
        mv -f ${_ROOT}/backups/$e-pre* ${_ROOT}/backups/system/ &> /dev/null
      fi
      if [ -e "${_ROOT}/.drush/usr/$e" ]; then
        mv -f ${_ROOT}/.drush/usr/$e \
          ${_ROOT}/backups/system/$e-pre-${_DISTRO}-${_NOW} &> /dev/null
        mv -f ${_ROOT}/backups/$e-pre* ${_ROOT}/backups/system/ &> /dev/null
      fi
      if [ -e "${_ROOT}/.drush/sys/$e" ]; then
        mv -f ${_ROOT}/.drush/sys/$e \
          ${_ROOT}/backups/system/$e-pre-${_DISTRO}-${_NOW} &> /dev/null
        mv -f ${_ROOT}/backups/$e-pre* ${_ROOT}/backups/system/ &> /dev/null
      fi
    done
  fi
}

_satellite_child_b_drush_xts_install() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_drush_xts_install"
    _debug_proc
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} B: Installing Ægir Provision backend..."
  fi
  mkdir -p ${_ROOT}/.drush/{sys,xts,usr}
  rm -rf ${_ROOT}/.drush/drush_make
  rm -rf ${_ROOT}/.drush/sys/drush_make
  cd ${_ROOT}/.drush
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} B: Downloading Drush and Provision extensions for ${_AEGIR_VERSION}..."
  fi
  # the stage _satellite_child_b_backend_fetch made, or a new one should it
  # be gone: nothing is removed before a checked backend is at hand
  if [ -z "${_BE_STAGE}" ] \
    || [ ! -e "${_BE_STAGE}/backend/sys/provision/provision.inc" ]; then
    if ! _backend_stage "${_ROOT}"; then
      _msg "${_STATUS} B: FATAL ERROR: The Ægir Provision backend could not be fetched or checked"
      _msg "${_STATUS} B: FATAL ERROR: Aborting AegirSetupB installer NOW!"
      touch "/opt/tmp/state/${_USER}/status-AegirSetupB-FAIL"
      exit 1
    fi
  fi
  rm -rf ${_ROOT}/.drush/{sys,xts,usr}
  rm -rf ${_ROOT}/.drush/{provision,drush_make}
  rm -rf ${_ROOT}/.drush/backend
  mv -f "${_BE_STAGE}/backend" ${_ROOT}/.drush/backend
  rm -rf -- "${_BE_STAGE}"
  _BE_STAGE=""
  mv -f ${_ROOT}/.drush/backend/sys ${_ROOT}/.drush/
  mv -f ${_ROOT}/.drush/backend/xts ${_ROOT}/.drush/
  mv -f ${_ROOT}/.drush/backend/usr ${_ROOT}/.drush/
  if [ -e "${_ROOT}/.drush/sys/provision/provision.inc" ] \
    && [ -d "${_ROOT}/.drush/xts/security_review" ] \
    && [ -d "${_ROOT}/.drush/usr/registry_rebuild" ]; then
    [ -e "${_ROOT}/.drush/backend" ] && rm -rf ${_ROOT}/.drush/backend*
  fi
  sed -i "s/files.boa.io/${_USE_MIR}/g" ${_ROOT}/.drush/sys/provision/aegir.make &> /dev/null
  wait
  ###
  ### Backdrop Drush extension: a global usr/ contrib command extension (inside
  ### the backend commandfile-filter carve-out). Gated dark; the client symlink
  ### machinery keys on this dir's existence.
  ###
  if [ "${_BACKDROP_SUPPORT}" = "YES" ]; then
    cd ${_ROOT}/.drush/usr
    rm -rf ${_ROOT}/.drush/usr/backdrop
    rm -rf ${_ROOT}/.drush/usr/backdrop-drush-extension
    _get_dev_ext "backdrop-drush-extension.tar.gz"
    if [ -d "${_ROOT}/.drush/usr/backdrop-drush-extension" ]; then
      mv -f ${_ROOT}/.drush/usr/backdrop-drush-extension \
        ${_ROOT}/.drush/usr/backdrop
    fi
    ### De-hint the sole PHP 5.6 parse-fatal (scalar type hints on drush_chalk);
    ### the extension is parsed on every backend drush call, so it must never
    ### fatal on a legacy php56 box. Idempotent: only the still-hinted form matches.
    if [ -e "${_ROOT}/.drush/usr/backdrop/includes/output.inc" ]; then
      sed -i \
        "s/function drush_chalk(string \$output, string \$color)/function drush_chalk(\$output, \$color)/" \
        ${_ROOT}/.drush/usr/backdrop/includes/output.inc &> /dev/null
    fi
    ### Fix the relative require in BackdropBoot::get_version(): the bare
    ### 'includes/output.inc' resolves against Drush core's include_path (whose
    ### output.inc lacks drush_chalk), so the extension's own drush_chalk -- used
    ### by backdrop-pm-enable/subtheme -- is never defined and those commands
    ### fatal. Anchor it to the extension dir. Idempotent: only the bare form
    ### matches. (VM-confirmed 2026-07-11.)
    if [ -e "${_ROOT}/.drush/usr/backdrop/BackdropBoot.php" ]; then
      sed -i \
        "s#require_once 'includes/output.inc';#require_once __DIR__ . '/includes/output.inc';#" \
        ${_ROOT}/.drush/usr/backdrop/BackdropBoot.php &> /dev/null
    fi
    ### Make BackdropBoot::conf_path() pass its arguments through: the stock
    ### wrapper re-hardcodes TRUE/FALSE inside the call, so no caller can ever
    ### force reset=TRUE and a '.' cached by an early empty-sites.php probe
    ### stays poisoned for the whole process (RCA 2026-07-19: B->B migrate
    ### fatal right after backdrop-updatedb). Idempotent: only the stock
    ### hardcoded form matches; the method-to-global call is not recursive.
    if [ -e "${_ROOT}/.drush/usr/backdrop/BackdropBoot.php" ]; then
      sed -i \
        "s/return conf_path(\$require_settings = TRUE, \$reset = FALSE);/return conf_path(\$require_settings, \$reset);/" \
        ${_ROOT}/.drush/usr/backdrop/BackdropBoot.php &> /dev/null
    fi
    ### Stop the extension's command_alter from hijacking Aegir/Provision.
    ### When BackdropBoot is the active bootstrap it replaces any command it
    ### does not recognise with a "not supported by Backdrop" fallback -- which
    ### swallows every provision-* / hosting-* command run against a Backdrop
    ### platform, breaking the whole Provision backend. Provision drives
    ### Backdrop here, so let its commands through untouched. Idempotent: the
    ### guard is inserted once, before the first $backdrop_command assignment.
    ### (VM-confirmed 2026-07-11.)
    if [ -e "${_ROOT}/.drush/usr/backdrop/backdrop.drush.inc" ] \
      && ! grep -q "'provision') === 0" \
        ${_ROOT}/.drush/usr/backdrop/backdrop.drush.inc; then
      sed -i \
        "/^  \$backdrop_command = NULL;/i\\
  if (strpos(\$command['command'], 'provision') === 0 || strpos(\$command['command'], 'hosting') === 0) {\n    return;\n  }\n" \
        ${_ROOT}/.drush/usr/backdrop/backdrop.drush.inc &> /dev/null
    fi
    ### Stop update_check_requirements() logging informational requirements as
    ### warnings: it emits every severity != REQUIREMENT_OK as 'warning', which
    ### also catches REQUIREMENT_INFO -- so core's PHP-version info row lands
    ### in every clone/deploy task log as a "(Currently using PHP Version: ...)"
    ### warning, confusing users. Demote INFO-severity entries to 'info'; real
    ### warnings/errors are unchanged. Idempotent: only the stock two-argument
    ### form matches.
    if [ -e "${_ROOT}/.drush/usr/backdrop/includes/update.inc" ]; then
      sed -i \
        "s/backdrop_set_message(\$message, 'warning');/backdrop_set_message(\$message, (\$requirement['severity'] == REQUIREMENT_INFO) ? 'info' : 'warning');/" \
        ${_ROOT}/.drush/usr/backdrop/includes/update.inc &> /dev/null
    fi
    cd ${_ROOT}/.drush
    wait
  fi
}

_satellite_child_b_drush_test() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_drush_test"
    _debug_proc
  fi
  drush8 cc drush &> /dev/null
  rm -rf ${_ROOT}/.tmp/cache
  if ${_DRUSHCMD} help | grep "^ provision-install" > /dev/null ; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} B: Drush test result OK"
    fi
  else
    _msg "${_STATUS} B: FATAL ERROR: Drush is broken (${_DRUSHCMD} help failed)"
    _msg "${_STATUS} B: FATAL ERROR: Aborting AegirSetupB installer NOW!"
    touch "/opt/tmp/state/${_USER}/status-AegirSetupB-FAIL"
    exit 1
  fi
  ### Non-fatal Backdrop extension smoke check (gated); the extension is optional,
  ### so a missing detection must not abort AegirSetupB.
  if [ "${_BACKDROP_SUPPORT}" = "YES" ] \
    && [ -e "${_ROOT}/.drush/usr/backdrop/backdrop.drush.inc" ]; then
    drush8 cc drush &> /dev/null
    # Ask for the command itself: help's command table wraps a name this long
    # across two lines, so the full name never appears on one line there.
    if ${_DRUSHCMD} help backdrop-site-install 2>/dev/null \
      | grep -q "Install Backdrop"; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "${_STATUS} B: Backdrop Drush extension test result OK"
      fi
    else
      _msg "${_STATUS} B: NOTE: Backdrop Drush extension not detected by Drush"
    fi
  fi
}

# One Drush call of the function below, with its output in debug mode.
_satellite_child_b_panel_mod() {
  # unquoted on purpose: "tfa_basic tfa" is two modules
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    ${_DRUSHCMD} @hostmaster "${1}" ${2} -y
  else
    ${_DRUSHCMD} @hostmaster "${1}" ${2} -y &> /dev/null
  fi
}

#
# Which of the modules $1 are on in the panel, "<name>=1" or "<name>=0" a line,
# nothing for one the panel does not carry. Its own system module is always on:
# without that line there was no answer, and it is asked once more.
_satellite_child_b_panel_said() {
  local _said _try
  for _try in 1 2; do
    # quoted: the table's name is a reserved word in MySQL 8
    _said="$(${_DRUSHCMD} @hostmaster sqlq "SELECT CONCAT(name, '=', status) FROM \`system\` \
      WHERE type='module' AND (name='system' OR name IN ('$(echo "${1}" | sed "s/  */','/g")'))" 2> /dev/null)"
    grep -qx "system=1" <<< "${_said}" && break
  done
  printf '%s\n' "${_said}"
}

#
# Switches modules of the panel on or off, "on" or "off" and then the modules,
# each word a Drush call of its own in the order given ("tfa_basic tfa" is one
# call). The panel is asked once for all of them. What is not as wanted is
# tried once more: the queue can run the panel's own Verify at the same moment,
# both write what is new in the code into the panel's list of modules, and the
# one that comes second with a row fails. What is still not as wanted then is
# one line in the pass's log. An ALRT makes the upgrade end WITH ERRORS, so a
# module this panel does not carry and a panel that gives no answer are a NOTE.
# First word "note": always a NOTE, for the panel an upgrade is about to
# replace. First word "quiet": no line, for a caller that says it itself.
_satellite_child_b_panel_mods() {
  local _tell=ALRT _want _do _m _w _said _wrong _lacks _try
  case "${1}" in
    quiet|note) _tell="${1}"; shift ;;
  esac
  _want="${1}"; shift
  _do=en; [ "${_want}" = "on" ] || _do=dis
  for _m in "$@"; do
    _satellite_child_b_panel_mod "${_do}" "${_m}"
  done
  for _try in 1 2; do
    _said="$(_satellite_child_b_panel_said "$*")"
    if ! grep -qx "system=1" <<< "${_said}"; then
      [ "${_tell}" = "quiet" ] \
        || _msg "NOTE: the panel of ${_USER} does not say whether these modules are ${_want}: $*"
      return 1
    fi
    _wrong=""
    _lacks=""
    for _w in $*; do
      if [ "${_want}" = "on" ]; then
        if grep -qx "${_w}=0" <<< "${_said}"; then
          _wrong="${_wrong} ${_w}"
        elif ! grep -qx "${_w}=1" <<< "${_said}"; then
          _lacks="${_lacks} ${_w}"
        fi
      elif grep -qx "${_w}=1" <<< "${_said}"; then
        _wrong="${_wrong} ${_w}"
      fi
    done
    [ -n "${_wrong}${_lacks}" ] && [ "${_try}" = "1" ] || break
    for _m in "$@"; do
      for _w in ${_m}; do
        [[ " ${_wrong}${_lacks} " == *" ${_w} "* ]] || continue
        _satellite_child_b_panel_mod "${_do}" "${_m}"
        break
      done
    done
  done
  [ -n "${_wrong}${_lacks}" ] || return 0
  if [ "${_tell}" = "quiet" ]; then
    return 1
  fi
  [ -z "${_lacks}" ] \
    || _msg "NOTE: the panel of ${_USER} does not list these modules, so they are not on:${_lacks}"
  if [ -n "${_wrong}" ] && [ "${_tell}" = "note" ]; then
    _msg "NOTE: modules of the panel of ${_USER} could not be switched ${_want} before its upgrade:${_wrong}"
  elif [ -n "${_wrong}" ]; then
    _msg "ALRT: modules of the panel of ${_USER} could not be switched ${_want}:${_wrong}. Upgrade again"
  fi
  return 1
}

_satellite_child_b_aegir_build() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_aegir_build"
    _debug_proc
  fi
  _LOCAL_STATUS="${_STATUS}"
  if [ "${_LOCAL_STATUS}" = "INIT" ]; then
    cd ${_ROOT}
    _AGR_PXSWD=$(cat ${_ROOT}/.${_USER}.pass.txt 2>&1)
    _AGRPASWD=$(echo -n ${_AGR_PXSWD} | tr -d "\n" 2>&1)
    if [ "${_THIS_DB_HOST}" = "localhost" ] \
      || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
      || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
      || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
      if [ "${_THIS_DB_HOST}" = "FQDN" ]; then
        _THIS_DB_HOST="${_hName}"
      elif [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
        || [ "${_THIS_DB_HOST}" = "PROXYSQL" ]; then
        _SQL_CONNECT=127.0.0.1
        _THIS_DB_HOST=127.0.0.1
      else
        _THIS_DB_HOST=localhost
      fi
      _USE_AEGIR_HOST="${_hName}"
      _USE_DB_USER="${_USER}"
    else
      _USE_AEGIR_HOST="${_hName}"
      _USE_DB_USER=aegir_root
      # born switched: the parent made a login of the account's own there
      # and put its password in .oN.pass.txt (AegirSetupB's own-login)
      if [ "${_SAT_RDB_OWN_LOGIN}" = "YES" ]; then
        _USE_DB_USER="${_USER}"
      fi
    fi
    if [ "${_THIS_DB_HOST}" = "${_MY_OWNIP}" ]; then
      _USE_AEGIR_HOST="${_hName}"
      _THIS_DB_HOST="${_hName}"
    fi
    _L_SYS_PHP="${_ROOT}/.${_USER}.pass.php"
    echo "<?php" > ${_L_SYS_PHP}
    echo "\$oct_db_user = \"${_USER}\";" >> ${_L_SYS_PHP}
    echo "\$oct_db_pass = \"${_AGRPASWD}\";" >> ${_L_SYS_PHP}
    echo "\$oct_db_port = \"${_THIS_DB_PORT}\";" >> ${_L_SYS_PHP}
    echo "\$oct_db_host = \"${_THIS_DB_HOST}\";" >> ${_L_SYS_PHP}
    echo "\$oct_db_dirs = \"/data/disk/${_USER}/backups\";" >> ${_L_SYS_PHP}
    chown ${_USER}:${_ACCG:-users} ${_L_SYS_PHP}
    chmod 0600 ${_L_SYS_PHP}

    _msg "${_STATUS} B: Running hostmaster-install, please wait..."
    # The debug run's log is the account's own file: the database password
    # never reaches it in the forms Drush's debug output gives it.
    local _dbMask="s#(--aegir_db_pass=)[^ ]*#\\1***#g; s#(mysql://[^:/@ ]*:)[^@ ]*@#\\1***@#g"
    ${_DRUSHCMD} cc drush >${_ROOT}/log/install.log 2>&1
    rm -rf ${_ROOT}/.tmp/cache
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      ${_DRUSHCMD} hostmaster-install ${_DOMAIN} \
        --aegir_db_host=${_THIS_DB_HOST} \
        --aegir_db_port=${_THIS_DB_PORT} \
        --aegir_db_pass=${_AGRPASWD} \
        --aegir_db_user=${_USE_DB_USER} \
        --aegir_host=${_USE_AEGIR_HOST} \
        --aegir_root=${_ROOT} \
        --client_email=${_MY_OCTO_EMAIL} \
        --http_service_type=nginx \
        --root=${_HM_ROOT} \
        --script_user=${_USER} \
        --web_group=${_WEBG} \
        --version=${_AEGIR_VERSION} -y -d \
      2>&1 | sed -u -E "${_dbMask}" | tee ${_ROOT}/log/install.log
      _HM_INSTALL_RC="${PIPESTATUS[0]}"
    else
      ${_DRUSHCMD} hostmaster-install ${_DOMAIN} \
        --aegir_db_host=${_THIS_DB_HOST} \
        --aegir_db_port=${_THIS_DB_PORT} \
        --aegir_db_pass=${_AGRPASWD} \
        --aegir_db_user=${_USE_DB_USER} \
        --aegir_host=${_USE_AEGIR_HOST} \
        --aegir_root=${_ROOT} \
        --client_email=${_MY_OCTO_EMAIL} \
        --http_service_type=nginx \
        --root=${_HM_ROOT} \
        --script_user=${_USER} \
        --web_group=${_WEBG} \
        --version=${_AEGIR_VERSION} -y \
      >${_ROOT}/log/install.log 2>&1
      _HM_INSTALL_RC="$?"
    fi
    rm -rf ${_HM_ROOT}/profiles/{default,standard,minimal,testing}
    cd ${_HM_ROOT}
    ### Absolute paths on purpose: when hostmaster-install failed, the cd
    ### above fails too and relative writes pollute the previous cwd.
    mkdir -p ${_HM_ROOT}/sites/all/{modules,themes,libraries}
    mkdir -p ${_HM_ROOT}/sites/${_DOMAIN}/files/{tmp,js,css}
    chmod 02775 -R ${_HM_ROOT}/sites/${_DOMAIN}/files &> /dev/null
    _T_WG=$(_web_group "${_USER}")
    [ -n "${_T_WG}" ] && chgrp -R "${_T_WG}" ${_HM_ROOT}/sites/${_DOMAIN}/files &> /dev/null
    rm -f ${_ROOT}/u/${_DOMAIN}
    ln -sfn ${_HM_ROOT} ${_ROOT}/u/${_DOMAIN}
    rm -f /data/u/${_DOMAIN} &> /dev/null
    ln -sfn ${_HM_ROOT} /data/u/${_DOMAIN}
    ${_DRUSHCMD} cc drush &> /dev/null
    rm -rf ${_ROOT}/.tmp/cache
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} B: Running hosting-dispatch/hosting-tasks..."
    fi
    _ensure_hosting_dispatch_enabled bare
    ${_DRUSHCMD} @hostmaster hosting-dispatch &> /dev/null
    wait
    sleep 5
    ${_DRUSHCMD} @hostmaster hosting-tasks --force --fork=0 --strict=0 &> /dev/null
    wait
    sleep 5
    ${_DRUSHCMD} @hostmaster hosting-tasks --force --fork=0 --strict=0 &> /dev/null
    wait
    sleep 5
    ${_DRUSHCMD} @hostmaster hosting-tasks --force --fork=0 --strict=0 &> /dev/null
    wait
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} B: Testing previous install..."
    fi
    ${_DRUSHCMD} cc drush &> /dev/null
    rm -rf ${_ROOT}/.tmp/cache

    if [ -d "${_HM_ROOT}/modules/o_contrib" ] \
      && [ ! -L "${_HM_ROOT}/modules/o_contrib" ]; then
      rm -f ${_HM_ROOT}/modules/o_contrib/{cache_backport,redis_edge,redis}
    fi
    if [ -d "${_PREV_HM_ROOT}/modules/o_contrib" ] \
      && [ ! -L "${_PREV_HM_ROOT}/modules/o_contrib" ]; then
      rm -f ${_PREV_HM_ROOT}/modules/o_contrib/{cache_backport,redis_edge,redis}
    fi
    if [ -d "${_HM_ROOT}/modules/o_contrib_seven" ] \
      && [ ! -L "${_HM_ROOT}/modules/o_contrib_seven" ]; then
      rm -f ${_HM_ROOT}/modules/o_contrib_seven/{cache_backport,redis_edge,redis}
    fi
    if [ -d "${_PREV_HM_ROOT}/modules/o_contrib_seven" ] \
      && [ ! -L "${_PREV_HM_ROOT}/modules/o_contrib_seven" ]; then
      rm -f ${_PREV_HM_ROOT}/modules/o_contrib_seven/{cache_backport,redis_edge,redis}
    fi
    if [ -e "${_PREV_HM_ROOT}/modules/path_alias_cache" ]; then
      _DEBUG_MODE=YES
    fi
    if [ ! -e "${_PREV_HM_ROOT}/sites/${_DOMAIN}/settings.php" ]; then
      _DEBUG_MODE=YES
      _msg "${_STATUS} B: Testing previous install..."
      _msg "${_STATUS} B: OPS, zombie found, moving it to backups..."
      mv -f ${_PREV_HM_ROOT} \
        ${_ROOT}/backups/system/empty-host-master-${_LAST_HMR}-${_NOW}
      cd ${_ROOT}/aegir/distro
      _list=([0-9]*)
      _last=${_list[@]: -1}
      _L_LAST_HMR=$_last
      _BASH_TEST=$(bash --version 2>&1)
      if [[ "${_BASH_TEST}" =~ "version 5.1" ]] || [[ "${_BASH_TEST}" =~ "version 5.2" ]]; then
        _nextnum=00$((10#0${_last%%[^0-9]*} + 1))
      else
        _nextnum=00$((10#${_last%%[^0-9]*} + 1))
      fi
      _nextnum=${_nextnum: -3}
      _L_HM_DISTRO=${_nextnum}
      _HM_ROOT="${_ROOT}/aegir/distro/${_L_HM_DISTRO}"
      _PREV_HM_ROOT="${_ROOT}/aegir/distro/${_L_LAST_HMR}"
      _msg "${_STATUS} B: Testing previous install again after removing zombie..."
      if [ ! -e "${_PREV_HM_ROOT}/sites/${_DOMAIN}/settings.php" ]; then
        _DEBUG_MODE=YES
        _msg "${_STATUS} B: Testing previous install again..."
        _msg "${_STATUS} B: OPS, another zombie found, moving it to backups..."
        mv -f ${_PREV_HM_ROOT} \
          ${_ROOT}/backups/system/empty-host-master-${_L_HM_DISTRO}-${_NOW}-sec
        cd ${_ROOT}/aegir/distro
        _list=([0-9]*)
        _last=${_list[@]: -1}
        _L_LAST_HMR=$_last
        _BASH_TEST=$(bash --version 2>&1)
        if [[ "${_BASH_TEST}" =~ "version 5.1" ]] || [[ "${_BASH_TEST}" =~ "version 5.2" ]]; then
          _nextnum=00$((10#0${_last%%[^0-9]*} + 1))
        else
          _nextnum=00$((10#${_last%%[^0-9]*} + 1))
        fi
        _nextnum=${_nextnum: -3}
        _L_HM_DISTRO=${_nextnum}
        _HM_ROOT="${_ROOT}/aegir/distro/${_L_HM_DISTRO}"
        _PREV_HM_ROOT="${_ROOT}/aegir/distro/${_L_LAST_HMR}"
        _msg "${_STATUS} B: Let's hope there are no more zombies left..."
      fi
    fi
    if [ -d "${_HM_ROOT}" ]; then
      _msg "${_STATUS} B: FATAL ERROR: ${_HM_ROOT} already exists"
      _msg "${_STATUS} B: FATAL ERROR: Too many zombies to delete! Try again..."
      _msg "${_STATUS} B: FATAL ERROR: Aborting AegirSetupB installer NOW!"
      touch "/opt/tmp/state/${_USER}/status-AegirSetupB-FAIL"
      exit 1
    fi
    _msg "${_STATUS} B: Hostmaster STATUS: Upgrade in progress..."
    ### Every @hostmaster call below runs the old panel, on PHP 8.
    _satellite_heal_d7_error_handler "${_PREV_HM_ROOT}"
    case $? in
      0) _msg "${_STATUS} B: Old panel core: error handler made safe for PHP 8" ;;
      2) _msg "${_STATUS} B: ALRT: Old panel core keeps an error handler PHP 8 cannot call" ;;
    esac
    ### security_review breaks the upgrade if active
    mv -f ${_ROOT}/.drush/xts/security_review/security_review.drush.inc \
      ${_ROOT}/.drush/xts/security_review/foo.txt  &> /dev/null
    export DEBIAN_FRONTEND=noninteractive
    export APT_LISTCHANGES_FRONTEND=none
    if [ -z "${TERM+x}" ]; then
      export TERM=vt100
    fi

    #
    # Fix broken Entity module if needed.
    #
    _pthA="profiles/hostmaster/modules/contrib/entity"
    _pthB="module_filter.module"
    #
    if [ -e "${_PREV_HM_ROOT}/${_pthA}/${_pthB}" ]; then
      _msg "${_STATUS} B: Fixing broken Entity module..."
      rm -rf ${_PREV_HM_ROOT}/${_pthA}
      cd ${_PREV_HM_ROOT}/profiles/hostmaster/modules/contrib
      _get_dev_stc "entity-7.x-1.12.tar.gz"
      _satellite_child_b_panel_mods note on entity
      ${_DRUSHCMD} @hostmaster sqlq "DELETE FROM hosting_service WHERE service LIKE 'http'" &> /dev/null
      ${_DRUSHCMD} @hostmaster sqlq "INSERT INTO hosting_service (nid, vid, service, type, restart_cmd, port, available) VALUES ('2', '2', 'http', 'nginx_ssl', 'sudo /etc/init.d/nginx reload', '80', '1')" &> /dev/null
      ${_DRUSHCMD} @hostmaster hosting-task @server_master verify --force
      _ensure_hosting_dispatch_enabled bare
      ${_DRUSHCMD} @hostmaster hosting-dispatch
      wait
      sleep 5
      ${_DRUSHCMD} @hostmaster hosting-tasks --force --fork=0 --strict=0
      wait
      sleep 5
      ${_DRUSHCMD} @hostmaster hosting-tasks --force --fork=0 --strict=0
      wait
      sleep 5
      ${_DRUSHCMD} @hostmaster hosting-tasks --force --fork=0 --strict=0
      wait
      _msg "${_STATUS} B: Waiting 15 seconds..."
      sleep 15
    fi

    if [ -e "${_PREV_HM_ROOT}/modules/path_alias_cache" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _satellite_child_b_panel_mods note off aegir_custom_settings
        ${_DRUSHCMD} @hostmaster pm-uninstall aegir_custom_settings -y
        _satellite_child_b_panel_mods note off hosting_advanced_cron
        _satellite_child_b_panel_mods note on ctools
        ${_DRUSHCMD} @hostmaster registry-rebuild
      else
        _satellite_child_b_panel_mods note off aegir_custom_settings
        ${_DRUSHCMD} @hostmaster pm-uninstall aegir_custom_settings -y &> /dev/null
        _satellite_child_b_panel_mods note off hosting_advanced_cron
        _satellite_child_b_panel_mods note on ctools
        ${_DRUSHCMD} @hostmaster registry-rebuild &> /dev/null
      fi
    else
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _satellite_child_b_panel_mods note off hosting_custom_settings
        ${_DRUSHCMD} @hostmaster pm-uninstall hosting_custom_settings -y
        ${_DRUSHCMD} @hostmaster registry-rebuild
      else
        _satellite_child_b_panel_mods note off hosting_custom_settings
        ${_DRUSHCMD} @hostmaster pm-uninstall hosting_custom_settings -y &> /dev/null
        ${_DRUSHCMD} @hostmaster registry-rebuild &> /dev/null
      fi
    fi

    cd ${_PREV_HM_ROOT}
    ${_DRUSHCMD} cc drush &> /dev/null
    rm -rf ${_ROOT}/.tmp/cache

    ${_DRUSHCMD} @hostmaster sqlc &> /dev/null < ${_bldPth}/aegir/helpers/hosting_cron.sql
    ${_DRUSHCMD} @hostmaster sqlq "DELETE FROM hosting_task_log \
      WHERE timestamp < UNIX_TIMESTAMP(DATE_SUB(NOW(), INTERVAL 3 MONTH))" &> /dev/null
    ${_DRUSHCMD} @hostmaster sqlq "OPTIMIZE TABLE hosting_task_log" &> /dev/null

    ${_DRUSHCMD} cc drush &> /dev/null
    rm -rf ${_ROOT}/.tmp/cache
    ### The migrate's own output is kept either way: the lines below point
    ### at it when the exit status is not zero.
    _hmLog="${_ROOT}/log/hostmaster-migrate-${_NOW}.log"
    mkdir -p ${_ROOT}/log
    ### A task or change saved in the panel between the migrate's dump and
    ### its switch to the new database goes into the database the migrate
    ### drops. While this marker is in the root the panel runs on, the panel
    ### refuses tasks and its web front answers 503 (hosting.module and the
    ### global include). It names the old database: the migrate copies it
    ### into the new root once that is built (provision's
    ### _provision_hostmaster_copy_move_marker), so a copy there that still
    ### reads the old database is held too. Both are removed after it.
    _hmFrom=$(cat ${_ROOT}/.drush/hostmaster.alias.drushrc.php 2> /dev/null \
        | grep "root'" \
        | cut -d: -f2 \
        | awk '{ print $3}' \
        | sed "s/[\,']//g" 2>&1)
    _hmFrom="${_hmFrom%/}"
    _hmMove=
    _hmMoveTo="${_HM_ROOT}/sites/.panel-move.info"
    if [ -n "${_hmFrom}" ] && [ "${_hmFrom}" != "${_HM_ROOT}" ] \
      && [ -d "${_hmFrom}/sites" ]; then
      _hmOldDb=$(grep -m1 "\['db_name'\]" "${_hmFrom}/sites/${_DOMAIN}/drushrc.php" 2> /dev/null \
        | sed "s/.*= *'//; s/'.*//")
      [[ "${_hmOldDb}" =~ ^[A-Za-z0-9_]+$ ]] || _hmOldDb=
      _hmMove="${_hmFrom}/sites/.panel-move.info"
      { printf '%s %s\n' "$(date +%s)" "${_hmOldDb}" > "${_hmMove}"; } 2> /dev/null \
        && chmod 644 "${_hmMove}"
    fi
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      ${_DRUSHCMD} hostmaster-migrate ${_DOMAIN} ${_HM_ROOT} -y -d 2>&1 | tee ${_hmLog}
      _hmRc=${PIPESTATUS[0]}
    else
      ${_DRUSHCMD} hostmaster-migrate ${_DOMAIN} ${_HM_ROOT} -y > ${_hmLog} 2>&1
      _hmRc=$?
    fi
    [ -n "${_hmMove}" ] && rm -f "${_hmMove}"
    rm -f "${_hmMoveTo}"
    if [ "${_hmRc}" != "0" ]; then
      ### A non-zero exit means an error was logged, not that nothing moved:
      ### a post hook (the resume's name report) can fail after the panel is
      ### on the new root. The alias says where the panel is. Moved: the pass
      ### goes on and ends WITH ERRORS. Not moved: nothing below may point the
      ### account at the new root, so the setup aborts the way a missing
      ### settings.php does, and the next run is not skipped as upgraded.
      _hmNow=$(cat ${_ROOT}/.drush/hostmaster.alias.drushrc.php 2> /dev/null \
          | grep "root'" \
          | cut -d: -f2 \
          | awk '{ print $3}' \
          | sed "s/[\,']//g" 2>&1)
      _hmNow="${_hmNow%/}"
      ### The alias is saved before the deploy, so it alone does not say the
      ### site is there: the deploy's settings.php in the new root does.
      if [ "${_hmNow}" = "${_HM_ROOT}" ] \
        && [ -e "${_HM_ROOT}/sites/${_DOMAIN}/settings.php" ]; then
        _msg "${_STATUS} B: ALRT: hostmaster-migrate exited ${_hmRc} with the panel moved to ${_HM_ROOT}; review ${_hmLog}"
      else
        _msg "${_STATUS} B: FATAL ERROR: hostmaster-migrate exited ${_hmRc}; the panel stays on ${_PREV_HM_ROOT}; review ${_hmLog}"
        _msg "${_STATUS} B: FATAL ERROR: Aborting AegirSetupB installer NOW!"
        touch "/opt/tmp/state/${_USER}/status-AegirSetupB-FAIL"
        exit 1
      fi
    fi
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      ${_DRUSHCMD} @hostmaster registry-rebuild
    else
      ${_DRUSHCMD} @hostmaster registry-rebuild &> /dev/null
    fi
    cd ${_HM_ROOT}
    ### Absolute path on purpose: when hostmaster-migrate failed, the cd
    ### above fails too and a relative mkdir pollutes the previous cwd
    ### (stray aegir/distro/sites/all skeleton).
    mkdir -p ${_HM_ROOT}/sites/all/{modules,themes,libraries}
    export DEBIAN_FRONTEND=text
    mv -f ${_ROOT}/.drush/xts/security_review/foo.txt \
      ${_ROOT}/.drush/xts/security_review/security_review.drush.inc  &> /dev/null
    rm -f ${_ROOT}/u/${_DOMAIN}
    ln -sfn ${_HM_ROOT} ${_ROOT}/u/${_DOMAIN}
    rm -f /data/u/${_DOMAIN} &> /dev/null
    ln -sfn ${_HM_ROOT} /data/u/${_DOMAIN}
    rm -rf ${_HM_ROOT}/profiles/{default,standard,minimal,testing}

    _msg "${_STATUS} B: Hostmaster STATUS: Upgrade completed"
  fi
}

_satellite_child_b_aegir_health_check() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_aegir_health_check"
    _debug_proc
  fi
  ###--------------------###
  if [ "${_LOCAL_STATUS}" = "INIT" ]; then
    _MSG_STATUS="install"
  else
    _MSG_STATUS="upgrade"
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "${_STATUS} B: Simple check if Ægir ${_MSG_STATUS} is successful"
  fi
  ### settings.php is written seconds into a panel install, so on its own it
  ### passes one cut off there. An install that ran to its end exits 0 or
  ### prints hostmaster-install's closing line; one that did neither failed.
  local _hmDone=NO
  if [ "${_LOCAL_STATUS}" = "INIT" ]; then
    if grep -qsF "Congratulations, Aegir has now been installed." \
      "${_ROOT}/log/install.log"; then
      _hmDone=YES
    fi
    if [ "${_hmDone}" = "NO" ] && [ "${_HM_INSTALL_RC:-x}" != "0" ]; then
      _msg "${_STATUS} B: FATAL ERROR: hostmaster-install did not finish (exit status ${_HM_INSTALL_RC:-unknown})"
      _msg "${_STATUS} B: FATAL ERROR: See ${_ROOT}/log/install.log"
      _msg "${_STATUS} B: FATAL ERROR: Aborting AegirSetupB installer NOW!"
      touch "/opt/tmp/state/${_USER}/status-AegirSetupB-FAIL"
      exit 1
    fi
    if [ "${_HM_INSTALL_RC:-x}" != "0" ]; then
      _msg "${_STATUS} B: ALRT: hostmaster-install ended with exit status ${_HM_INSTALL_RC:-unknown}; see ${_ROOT}/log/install.log"
    elif [ "${_hmDone}" = "NO" ]; then
      _msg "${_STATUS} B: ALRT: hostmaster-install exited 0 without its closing line; see ${_ROOT}/log/install.log"
    fi
  fi
  if [ -e "${_HM_ROOT}/sites/${_DOMAIN}/settings.php" ]; then
    _msg "${_STATUS} B: Ægir ${_MSG_STATUS} test result: OK"
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "${_STATUS} B: Reloading Nginx..."
      sudo /etc/init.d/nginx reload
    else
      sudo /etc/init.d/nginx reload &> /dev/null
    fi
  else
    _msg "${_STATUS} B: FATAL ERROR: Required file does not exist:"
    _msg "${_STATUS} B: FATAL ERROR: ${_HM_ROOT}/sites/${_DOMAIN}/settings.php"
    _msg "${_STATUS} B: FATAL ERROR: Aborting AegirSetupB installer NOW!"
    touch "/opt/tmp/state/${_USER}/status-AegirSetupB-FAIL"
    exit 1
  fi
}

_le_order() {
  # The dehydrated order for the hostmaster (extra arguments passed through),
  # retried up to three times 15 s apart while the CA answers
  # accountDoesNotExist for the account registered a moment ago (seen on a
  # fresh install 2026-09-10: "Account .../acct/N not found" seconds after
  # --register created N; the pass-level retry then re-ran a whole octopus
  # pass for it). Any other outcome is final on the first attempt.
  local _out="${_ROOT}/log/letsencrypt-${_NOW}.attempt"
  local _try=0
  mkdir -p ${_ROOT}/log
  while : ; do
    _try=$(( _try + 1 ))
    bash ${_exeLe} ${_leParams} --domain ${_DOMAIN} "$@" > ${_out} 2>&1
    wait
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      cat ${_out}
    else
      cat ${_out} >> ${_ROOT}/log/letsencrypt-${_NOW}.log
    fi
    if [ "${_try}" -lt 3 ] && grep -q "accountDoesNotExist" ${_out}; then
      _msg "${_STATUS} B: LE -- the CA does not know the account registered a moment ago, retrying the order in 15s (attempt ${_try} of 3)"
      sleep 15
      continue
    fi
    break
  done
  rm -f ${_out}
}

_satellite_child_b_letsencrypt() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_letsencrypt"
    _debug_proc
  fi
  _leParams="--cron --ipv4"
  _leRoot="${_ROOT}/tools/le"
  _leKeyJ="${_leRoot}/tools/le/private_key.json"
  _leKeyP="${_leRoot}/tools/le/private_key.pem"
  _leCrtPath="${_leRoot}/certs/${_DOMAIN}"
  _exeLe="${_leRoot}/dehydrated"
  _pthLe="${_ROOT}/backups/system/dehydrated"
  mkdir -p ${_ROOT}/backups/system
  chmod 700 ${_ROOT}/backups/system
  rm -f ${_ROOT}/backups/system/letsencrypt*
  rm -f ${_ROOT}/backups/system/dehydrated*
  # Prefer the copy already shipped in the extracted batch tree;
  # the mirror fetch is the fallback when the tree is not available
  if [ -e "${_bldPth}/aegir/helpers/dehydrated" ] \
    && grep -q "OSTYPE" "${_bldPth}/aegir/helpers/dehydrated"; then
    cp -af ${_bldPth}/aegir/helpers/dehydrated ${_pthLe}
  else
    curl ${_crlGet} "${_urlHmr}/helpers/dehydrated" -o ${_pthLe}
    if declare -F _boa_sign_dl > /dev/null; then
      _boa_sign_dl "${_urlHmr}/helpers/dehydrated" "${_pthLe}"
    fi
  fi
  if [ ! -e "${_leRoot}" ]; then
    _leSetup="YES"
  fi
  if [ -e "${_pthLe}" ] && grep -q "OSTYPE" "${_pthLe}"; then
    mkdir -p ${_leRoot}/.ctrl
    chmod 0711 ${_leRoot}/.ctrl
    mkdir -p ${_leRoot}/.acme-challenges
    chmod 0711 ${_leRoot}/.acme-challenges
    mkdir -p ${_leRoot}/certs
    chmod 0700 ${_leRoot}/certs
    chmod 0711 ${_leRoot}
    cp -af ${_pthLe} ${_exeLe}
    if [ -e "${_exeLe}" ]; then
      chmod 0700 ${_exeLe}
      if [ "${_STATUS}" = "INIT" ] \
        || [ "${_leSetup}" = "YES" ] \
        || [ -e "${_leRoot}/.ctrl/ssl-demo-mode.pid" ]; then
        touch ${_leRoot}/.ctrl/ssl-demo-mode.pid
        ### The staging authority in config.sh alone, read through dehydrated
        ### --config by Verify and the night workers in demo mode; the
        ### account's own tools/le/config (a wildcard's DNS settings) is read
        ### first and never written or copied over. The same text, byte for
        ### byte, as the hosting_le patch writes, so Verify leaves it as it is.
        printf '%s\n' \
          '# Written by BOA for the LE demo mode (tools/le/.ctrl/ssl-demo-mode.pid)' \
          "# and read through dehydrated --config: the account's own tools/le/config" \
          '# first, then the staging authority. Removed when the account leaves demo mode.' \
          "if [ -r \"${_leRoot}/config\" ]; then . \"${_leRoot}/config\"; fi" \
          'CA="https://acme-staging-v02.api.letsencrypt.org/directory"' > ${_leRoot}/config.sh
        if [ -e "${_leKeyJ}" ]; then
          mv -f ${_leKeyJ} "${_leKeyJ}-prev"
        fi
        if [ -e "${_leKeyP}" ]; then
          mv -f ${_leKeyP} "${_leKeyP}-prev"
        fi
        echo ""
        _msg "${_STATUS} B: Letsencrypt SSL mode: LIVE after auto-upgrade"
        echo ""
        _msg "${_STATUS} B: LE -- !!! ATTENTION"
        _msg "${_STATUS} B: LE -- Never enable SSL for the Hostmaster site in Ægir"
        _msg "${_STATUS} B: LE -- The Hostmaster site SSL is auto-managed separately"
        _msg "${_STATUS} B: LE -- !!! ATTENTION"
        echo ""
      fi
    else
      _msg "${_STATUS} B: LE -- Missing ${_exeLe} file?"
    fi
  fi
  if [ ! -e "${_leRoot}/.ctrl/ssl-demo-mode.pid" ] \
    && [ -e "${_leRoot}/config.sh" ]; then
    rm -f ${_leRoot}/config.sh
    ### tools/le/config is the account's own and stays; the one-line copy of
    ### the staging authority an earlier demo mode left there goes, bit and all.
    if [ -f "${_leRoot}/config" ] \
      && [ "$(head -c 200 "${_leRoot}/config" | tr -d '\n')" = 'CA="https://acme-staging-v02.api.letsencrypt.org/directory"' ]; then
      chattr -i ${_leRoot}/config 2> /dev/null
      rm -f ${_leRoot}/config
    fi
    if [ -e "${_leKeyJ}" ]; then
      mv -f ${_leKeyJ} "${_leKeyJ}-prev"
    fi
    if [ -e "${_leKeyP}" ]; then
      mv -f ${_leKeyP} "${_leKeyP}-prev"
    fi
  fi
  # Marker branch must come first: the closing else removes ${_leCrtPath},
  # which must never hit a manually installed (immutable) cert.
  if [ -e "${_leRoot}/.ctrl/dont-overwrite-${_DOMAIN}.pid" ]; then
    _msg "${_STATUS} B: LE renewal skipped for hostmaster ${_DOMAIN} -- immutable dont-overwrite marker present"
  elif [ -x "${_exeLe}" ] \
    && [ ! -e "${_leRoot}/.ctrl/ssl-demo-mode.pid" ] \
    && [ ! -e "${_leRoot}/config.sh" ]; then
    if [ -e "${_leCrtPath}/fullchain.pem" ]; then
      _msg "${_STATUS} B: Updating Letsencrypt cert for Hostmaster..."
    else
      _msg "${_STATUS} B: Creating Letsencrypt cert for Hostmaster..."
    fi
    _onDemandRegPid="${_leRoot}/.ctrl/onDemand-register.pid"
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      if [ -e "${_onDemandRegPid}" ]; then
        rm -rf ${_leRoot}/accounts*
        bash ${_exeLe} --register --accept-terms
        wait
        bash ${_exeLe} --register --accept-terms
        wait
        _le_order --force
        touch ${_leRoot}/.ctrl/forced-${_DOMAIN}-mode.pid
      else
        bash ${_exeLe} --register --accept-terms
        wait
        _le_order
      fi
    else
      mkdir -p ${_ROOT}/log
      if [ -e "${_onDemandRegPid}" ]; then
        rm -rf ${_leRoot}/accounts*
        bash ${_exeLe} --register --accept-terms >${_ROOT}/log/letsencrypt-${_NOW}.log 2>&1
        wait
        bash ${_exeLe} --register --accept-terms >>${_ROOT}/log/letsencrypt-${_NOW}.log 2>&1
        wait
        _le_order --force
        touch ${_leRoot}/.ctrl/forced-${_DOMAIN}-mode.pid
      else
        bash ${_exeLe} --register --accept-terms >>${_ROOT}/log/letsencrypt-${_NOW}.log 2>&1
        wait
        _le_order
      fi
    fi
  else
    if [ -e "${_leCrtPath}/fullchain.pem" ]; then
      rm -rf ${_leCrtPath}
    fi
  fi
}

# Where the panel keeps backup exports: a folder of a random name in backup-exports,
# which no other account can list, named by aegir_backup_export_path. An export is the
# backup itself under a second name, readable by everyone, and any account's web user
# can enter backup-exports, so a name that can be guessed is enough to read one.
# hosting_tasks_extra hands the path to the backend's tasks. Runs as the account, like
# the nightly's _night_export_path; without a folder, the panel keeps one it has, or
# else takes the plain path as before.
_satellite_export_path() {
  local _d="${_ROOT}/backup-exports" _c _t="" _t0="" _f _p _ok=YES
  _c=$(${_DRUSHCMD} @hostmaster vget aegir_backup_export_path --format=string 2> /dev/null | tail -n 1)
  [[ "${_c}" =~ /backup-exports/([0-9a-f]{32})$ ]] && _t0="${BASH_REMATCH[1]}"
  grep -sq 'provision_backup_export_path' \
    "${_HM_ROOT}/profiles/hostmaster/modules/aegir/hosting_tasks_extra/hosting_tasks_extra.drush.inc" || _ok=NO
  for _f in /etc/apparmor.d/opt.php*.sbin.php-fpm; do
    [ -e "${_f}" ] || break
    grep -q 'backup-exports/\*/\*' "${_f}" || _ok=NO
    break
  done
  if [ "${_ok}" = "YES" ]; then
    [ -e "${_d}" ] || [ -L "${_d}" ] || mkdir -m 0751 -- "${_d}" 2> /dev/null
    _t=$(
      cd -P -- "${_d}" 2> /dev/null || exit 1
      chmod 0751 . 2> /dev/null || exit 1
      _t="${_t0}"
      [ -n "${_t}" ] || _t=$(find . -mindepth 1 -maxdepth 1 -type d -regextype posix-extended \
        -regex '\./[0-9a-f]{32}' -printf '%f\n' 2> /dev/null | sort | head -n 1)
      [ -n "${_t}" ] || _t=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
      [[ "${_t}" =~ ^[0-9a-f]{32}$ ]] || exit 1
      if [ -L "./${_t}" ] || [ ! -d "./${_t}" ]; then
        mkdir -m 0711 -- "./${_t}" 2> /dev/null || exit 1
      fi
      chmod 0711 -- "./${_t}" 2> /dev/null
      printf '%s\n' "${_t}"
    )
  fi
  if [[ ! "${_t}" =~ ^[0-9a-f]{32}$ ]]; then
    [ -n "${_t0}" ] || ${_DRUSHCMD} @hostmaster ${_vSet} aegir_backup_export_path "${_d}" &> /dev/null
    return 0
  fi
  _p="${_d}/${_t}"
  ${_DRUSHCMD} @hostmaster ${_vSet} aegir_backup_export_path "${_p}" &> /dev/null
  [ "$(${_DRUSHCMD} @hostmaster vget aegir_backup_export_path --format=string 2> /dev/null | tail -n 1)" = "${_p}" ] || return 0
  # Once the panel looks there: what sits at the top, or in another such folder
  (
    cd -P -- "${_d}" 2> /dev/null || exit 0
    while LC_ALL=C IFS= read -r -d '' _f; do
      mv -n -- "${_f}" "./${_t}/" 2> /dev/null
    done < <(find . -mindepth 1 -maxdepth 1 -type f -print0 2> /dev/null)
    while IFS= read -r _f; do
      [ "${_f}" != "${_t}" ] || continue
      mv -n -- "./${_f}"/* "./${_f}"/.[!.]* "./${_t}/" 2> /dev/null
      rmdir -- "./${_f}" 2> /dev/null
    done < <(find . -mindepth 1 -maxdepth 1 -type d -regextype posix-extended \
      -regex '\./[0-9a-f]{32}' -printf '%f\n' 2> /dev/null)
  )
  return 0
}

#
# The number a COUNT query $1 gives in the panel's database, nothing when the
# panel does not answer.
_satellite_child_b_panel_count() {
  ${_DRUSHCMD} @hostmaster sqlq "${1}" 2> /dev/null | grep -E '^[0-9]+$' | tail -n 1
}

#
# _STATIC_COPIES=YES: the account gets the panel's hosting_static module, its
# static-copies directory with the marker provision knows it by, and the
# platform "Static copies" on it. The directory comes before the platform and
# the module does too: the platform's Verify tells the panel what it is, and
# only the enabled module writes that down. Run by the account's own user, who
# must own the directory. The panel is asked whether the platform is there,
# never the directory or an alias: the import of a moved account replaces the
# panel's database, so a directory can be there without its record. Nothing
# is undone when the setting goes back to NO, and a directory of that name
# that is not the platform's is left alone.
_satellite_child_b_static_copies() {
  local _d="${_ROOT}/static-copies" _n="${_ROOT}/.static-copies.new"
  local _mk="boa-static-copies.info" _hm="${_HM_ROOT}/sites/${_DOMAIN}" _q _c _w=""
  [ "${_STATIC_COPIES}" = "YES" ] || return 0
  if [ "${_GRAV_SUPPORT}" != "YES" ]; then
    _msg "NOTE: static copies need Grav support: set _GRAV_SUPPORT=YES beside _STATIC_COPIES=YES in /root/.${_USER}.octopus.cnf, then upgrade again"
    return 0
  fi
  if [ -e "${_d}" ] || [ -L "${_d}" ]; then
    if [ -L "${_d}" ] || [ ! -f "${_d}/${_mk}" ] || [ -L "${_d}/${_mk}" ] \
      || [ -e "${_d}/index.php" ] || [ -e "${_d}/core" ]; then
      _msg "ALRT: static copies stay off for ${_USER}: ${_d} is there already and is not their platform; it is left as it is. Move it away, then upgrade again"
      return 0
    fi
  else
    # whole at once, the marker in it: a pass stopped here leaves no
    # directory that would be taken for someone else's
    [ -L "${_n}" ] || rm -f "${_n}/${_mk}"
    rmdir "${_n}" 2> /dev/null
    if ! ( umask 022
      mkdir -m 0755 "${_n}" \
        && printf '%s\n' "; The platform of this account's static copies of retired sites." \
          "name = Static copies" > "${_n}/${_mk}" \
        && mv -n -T "${_n}" "${_d}" ) 2> /dev/null || [ ! -f "${_d}/${_mk}" ]; then
      [ -e "${_n}" ] || [ -L "${_n}" ] && _w="; ${_n} is in the way, move it away, then upgrade again"
      _msg "ALRT: static copies stay off for ${_USER}: ${_d} could not be made${_w}"
      return 0
    fi
  fi
  _satellite_child_b_panel_mods quiet on hosting_static
  # quoted: the table's name is a reserved word in MySQL 8
  _q="SELECT COUNT(*) FROM \`system\` WHERE name='hosting_static' AND status=1"
  if [ "$(_satellite_child_b_panel_count "${_q}")" != "1" ]; then
    _msg "ALRT: static copies stay off for ${_USER}: the panel's hosting_static module could not be enabled"
    return 0
  fi
  _q="SELECT COUNT(*) FROM hosting_platform p INNER JOIN node n ON n.vid=p.vid \
    WHERE p.publish_path='${_d}' AND p.status > -2"
  _c="$(_satellite_child_b_panel_count "${_q}")"
  if [ "${_c}" = "0" ]; then
    if ! cp -af /opt/tmp/boa/aegir/helpers/make_platform.php.txt "${_hm}/make_platform.php" 2> /dev/null; then
      _msg "ALRT: static copies are not ready for ${_USER}: the script that registers their platform could not be copied from the build tree into ${_hm}. Upgrade again"
      return 0
    fi
    ( cd "${_hm}" && ${_DRUSHCMD} php-script make_platform "Static copies" static "${_d}" ) &> /dev/null
    rm -f "${_hm}/make_platform.php"
    _c="$(_satellite_child_b_panel_count "${_q}")"
    [ "${_c}" = "1" ] && _msg "INFO: static copies are on for ${_USER}: the platform Static copies is registered at ${_d}"
  fi
  if [[ ! "${_c}" =~ ^[1-9][0-9]*$ ]]; then
    _msg "ALRT: static copies are not ready for ${_USER}: the panel has no platform at ${_d} and could not register it (another platform may hold the name Static copies)"
  fi
  return 0
}

#
# Status 0 when child B says now why the panel's interface ($1 api) or the new
# panel ($1 ui) stays off ($2, said as $3). On a hosted system both are on
# without anybody's asking, so what is missing is said in the first pass that
# meets it and not again until it is something else; elsewhere it is said in
# every pass, and so is what failed (ALRT) everywhere. With no reason the note
# of the last one goes. The note is in the account's own log folder, as the
# account writes it: whatever else stands at the name is removed, never read.
_satellite_child_b_panel_once() {
  local _f="${_ROOT}/log/panel-${1}-off.txt"
  [ "${_PANEL_UI_HOSTED}" = "YES" ] && [ "${3:-}" != "ALRT" ] || return 0
  if [ -f "${_f}" ] && [ ! -L "${_f}" ] && [ -n "${2}" ]; then
    [ "$(head -c 1024 "${_f}" 2> /dev/null)" = "${2}" ] && return 1
  fi
  if [ -e "${_f}" ] || [ -L "${_f}" ]; then
    rm -rf -- "${_f}"
  fi
  [ -z "${2}" ] || printf '%s\n' "${2}" 2> /dev/null > "${_f}"
  return 0
}

#
# _PANEL_API=YES: the panel's hosting_api module, by which one program on this
# server can show the panel to a person who signs in, is on; with anything else
# it is off, and everybody who signed in through it is signed out with it.
# Nothing runs but one question to the panel where it is as it should be. The
# key without which the module refuses every call is root's to make and remove
# (_satellite_panel_api_key), after this script.
_satellite_child_b_panel_api() {
  # an ALRT makes the upgrade end WITH ERRORS: for what failed, not for what
  # is not there yet
  local _q _c _w="" _l="NOTE"
  local _m="${_HM_ROOT}/profiles/hostmaster/modules/aegir/hosting/api/hosting_api.info"
  # quoted: the table's name is a reserved word in MySQL 8
  _q="SELECT COUNT(*) FROM \`system\` WHERE name='hosting_api' AND status=1"
  _c="$(_satellite_child_b_panel_count "${_q}")"
  if [ "${_PANEL_API}" != "YES" ]; then
    _satellite_child_b_panel_once api ""
    [ "${_c}" = "1" ] || return 0
    _satellite_child_b_panel_mods quiet off hosting_api
    if [ "$(_satellite_child_b_panel_count "${_q}")" = "0" ]; then
      _msg "INFO: the panel interface is off for ${_USER}: everybody is signed out of it"
    else
      _msg "ALRT: the panel's hosting_api module could not be disabled for ${_USER}; without its key it refuses every call. Upgrade again"
    fi
    return 0
  fi
  if [[ "${_HM_FPM_POOL}" =~ ^[Nn][Oo]$ ]]; then
    _w="it needs the panel's own PHP pool: set _HM_FPM_POOL=YES in /root/.barracuda.cnf, then upgrade again"
  elif [ ! -f "${_m}" ]; then
    _w="this version of the control panel does not have it yet"
  elif [ "${_c}" != "1" ]; then
    _satellite_child_b_panel_mods quiet on hosting_api
    # of a panel that does not answer root's step speaks
    if [ "$(_satellite_child_b_panel_count "${_q}")" = "0" ]; then
      _l="ALRT"
      _w="the panel's hosting_api module could not be enabled. Upgrade again"
    fi
  fi
  if _satellite_child_b_panel_once api "${_w}" "${_l}"; then
    [ -z "${_w}" ] || _msg "${_l}: the panel interface stays off for ${_USER}: ${_w}"
  fi
  return 0
}
_satellite_child_b_aegir_ui_enhance() {
  local _mods
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_aegir_ui_enhance"
    _debug_proc
  fi
  _msg "${_STATUS} B: Enhancing Ægir UI, please wait..."
  mkdir -p ${_HM_ROOT}/sites/all/{modules,themes,libraries}
  mkdir -p ${_HM_ROOT}/profiles/hostmaster/modules/{aegir,contrib}
  cd ${_HM_ROOT}/sites/${_DOMAIN}
  if [ -e "${_HM_ROOT}/sites/${_DOMAIN}/settings.php" ]; then
    _VM_TEST="$(uname -a)"
    if [[ "${_VM_TEST}" =~ "-beng" ]]; then
      _VMFAMILY="VS"
    else
      _VMFAMILY="XEN"
    fi
    cd ${_HM_ROOT}/sites/${_DOMAIN}
    ${_DRUSHCMD} cc drush &> /dev/null
    rm -rf ${_ROOT}/.tmp/cache
    ### One list in this order, so the panel is asked about them once.
    _mods=(aegir_objects fix_ownership fix_permissions hosting_civicrm
      hosting_civicrm_cron hosting_client hosting_cron hosting_deploy
      hosting_platform_composer hosting_platform_composer_git
      hosting_platform_git hosting_tasks_extra hosting_site_backup_manager
      hosting_http_basic_auth)
    ### Backdrop platform awareness in the hostmaster frontend; gated dark
    ### behind _BACKDROP_SUPPORT. Enabling the module also enables
    ### its 'backdropcms' hosting feature via hosting_modules_enabled().
    if [ "${_BACKDROP_SUPPORT}" = "YES" ]; then
      _mods+=(hosting_backdrop)
    fi
    ### Grav platform awareness in the hostmaster frontend; gated dark
    ### behind _GRAV_SUPPORT. Enabling the module also
    ### enables its 'gravcms' hosting feature via hosting_modules_enabled().
    if [ "${_GRAV_SUPPORT}" = "YES" ]; then
      _mods+=(hosting_grav)
    fi
    ### Textpattern platform awareness in the hostmaster frontend; gated dark
    ### behind _TXP_SUPPORT. Enabling the module also enables
    ### its 'txpcms' hosting feature via hosting_modules_enabled().
    if [ "${_TXP_SUPPORT}" = "YES" ]; then
      _mods+=(hosting_txp)
    fi
    _satellite_child_b_panel_mods on "${_mods[@]}"
    ### Static copies of retired sites, behind _STATIC_COPIES; after Grav,
    ### whose module the static copies' own module needs.
    _satellite_child_b_static_copies
    _satellite_child_b_panel_api
    _satellite_child_b_panel_mods on libraries revision_deletion timeago userprotect \
      environment_indicator
    ${_DRUSHCMD} @hostmaster ${_vSet} client 1 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} clone 1 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} hosting_admin_client 1 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} hosting_client_register_user 1 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} hosting_client_send_welcome 0 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} hosting_feature_client 1 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_cron_default_interval 3600 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_queue_cron_frequency 1 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_civicrm_cron_queue_frequency 60 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_queue_task_gc_frequency 300 &> /dev/null
    if [ -e "${_ROOT}/log/hosting_cron_use_backend.txt" ]; then
      ${_DRUSHCMD} @hostmaster ${_vSet} \
        hosting_cron_use_backend 1 &> /dev/null
    else
      ${_DRUSHCMD} @hostmaster ${_vSet} \
        hosting_cron_use_backend 0 &> /dev/null
    fi
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_ignore_default_profiles 0 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_queue_tasks_frequency 1 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_queue_tasks_items 1 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_delete_force 0 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_alias_automatic_no_www 1 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_alias_automatic_www 1 &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_upload_platform_path "${_ROOT}/static" &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_upload_upload_path "sites/${_DOMAIN}/files/deployment" &> /dev/null
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_platform_base_path "${_ROOT}/static/" &> /dev/null
    _satellite_export_path
    ${_DRUSHCMD} @hostmaster ${_vSet} \
      hosting_default_profile "standard" &> /dev/null
    ${_DRUSHCMD} @hostmaster sqlq "DELETE FROM menu_links \
      WHERE link_path='hosting/platforms'" &> /dev/null
    ${_DRUSHCMD} @hostmaster sqlq "DELETE FROM menu_links \
      WHERE link_path='hosting/sites'" &> /dev/null

    ${_DRUSHCMD} @hostmaster vdel -y --exact hosting_task_logs_types_display &> /dev/null

    ${_DRUSHCMD} @hostmaster ev 'variable_set("hosting_task_logs_types_display", array(
      "error" => "error",
      "info" => "info",
      "message" => "message",
      "notice" => "notice",
      "ok" => "ok",
      "status" => "status",
      "success" => "success",
      "warning" => "warning",
      "advisory" => "advisory",
      "backup" => "backup",
      "bootstrap" => "bootstrap",
      "command" => "command",
      "debug" => "none",
      "debugnotify" => "none",
      "queue" => "queue"))' &> /dev/null

    if [ "${_LOCAL_STATUS}" = "INIT" ]; then
      pBy="Octopus System powered by Barracuda"
      ${_DRUSHCMD} @hostmaster ${_vSet} site_name "${pBy}" &> /dev/null
      ${_DRUSHCMD} @hostmaster ${_vSet} site_mail "${_MY_OCTO_EMAIL}" &> /dev/null
      cp -af /opt/tmp/boa/aegir/helpers/make_home.php.txt ./
      mv -f make_home.php.txt make_home.php &> /dev/null
      ${_DRUSHCMD} php-script make_home &> /dev/null
      rm -f make_home.php
      ${_DRUSHCMD} @hostmaster sqlq "UPDATE field_data_body \
        SET body_format='full_html' WHERE bundle='book' AND entity_type='node'" &> /dev/null
      if [ "${_THIS_DB_HOST}" = "localhost" ] \
        || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
        || [ "${_THIS_DB_HOST}" = "PROXYSQL" ]; then
        ${_DRUSHCMD} @hostmaster sqlq "UPDATE hosting_platform \
          SET status=-1 WHERE nid=7" &> /dev/null
      else
        ${_DRUSHCMD} @hostmaster sqlq "UPDATE hosting_platform \
          SET status=-1 WHERE nid=5" &> /dev/null
      fi
      ### The client node is what hosting_client turns into the client
      ### control-panel account; without it the welcome email's panel
      ### login does not exist. The helper used to be copied only from
      ### the transient /opt/tmp build tree, which a concurrent barracuda
      ### or autoupboa pass purges mid-install (observed live on a fresh
      ### install: the copy hit the purge window, every failure below was
      ### silent, and the account never existed). Write the helper in
      ### place when the tree copy is gone, verify the account by mail,
      ### retry once (a stack restart under the chain also breaks the
      ### first attempt), and alert loudly instead of failing silently --
      ### same sentinel pattern as _satellite_set_client_login.
      local _client_chk _client_ev _client_mk_ev _client_try
      _client_ev="\$u = user_load_by_mail(\"${_CLIENT_EMAIL}\"); if (\$u && \$u->uid > 1) { echo \"CLIENTOK\"; }"
      _client_mk_ev="\$number = rand(100000, 999999); \$types = node_types_rebuild(); \$node = new stdClass(); \$node->uid = 1; \$node->type = \"client\"; \$node->email = \"${_CLIENT_EMAIL}\"; \$node->title = \"Octopus\" . \$number; \$node->language = LANGUAGE_NONE; \$node->status = 1; node_object_prepare(\$node); \$node = node_submit(\$node); node_save(\$node); variable_set(\"hosting_default_client\", \$node->nid);"
      for _client_try in 1 2; do
        ### Check first so a retry can never double-create the client
        ### when only the previous verification read failed.
        _client_chk=$(${_DRUSHCMD} @hostmaster ev "${_client_ev}" 2>/dev/null)
        if [[ "${_client_chk}" =~ CLIENTOK ]]; then
          break
        fi
        if [ "${_client_try}" = "2" ]; then
          ### The php-script channel executes at whatever bootstrap
          ### phase drush reached and can silently no-op below a full
          ### bootstrap (observed live: the script ran with node
          ### functions undefined). The retry therefore goes through
          ### drush ev against @hostmaster -- the same channel the
          ### login-set step relies on -- which is full-bootstrap or a
          ### visible error.
          sleep 10
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            ${_DRUSHCMD} @hostmaster ev "${_client_mk_ev}"
          else
            ${_DRUSHCMD} @hostmaster ev "${_client_mk_ev}" &> /dev/null
          fi
          continue
        fi
        if [ -e "/opt/tmp/boa/aegir/helpers/make_client.php.txt" ]; then
          cp -af /opt/tmp/boa/aegir/helpers/make_client.php.txt ./make_client.php
        else
          cat > ./make_client.php <<'MKCLIENTEOF'
<?php

  // Create the client node
  global $argv;
  var_dump($argv);
  $number = rand(100000, 999999);
  $types = node_types_rebuild();
  $node = new stdClass();
  $node->uid = 1;
  $node->type = 'client';
  $node->email = $_SERVER['argv'][3];
  $node->title = 'Octopus' . $number;
  $node->language = LANGUAGE_NONE;
  $node->status = 1;
  node_object_prepare($node);
  $node = node_submit($node);
  node_save($node);
  $this_client_id = $node->nid;
  variable_set('hosting_default_client', $node->nid);

?>
MKCLIENTEOF
        fi
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          ${_DRUSHCMD} php-script make_client ${_CLIENT_EMAIL}
        else
          ${_DRUSHCMD} php-script make_client ${_CLIENT_EMAIL} &> /dev/null
        fi
      done
      _client_chk=$(${_DRUSHCMD} @hostmaster ev "${_client_ev}" 2>/dev/null)
      if [[ ! "${_client_chk}" =~ CLIENTOK ]]; then
        _msg "ALRT: client control-panel account for ${_CLIENT_EMAIL} was not created"
        _msg "ALRT: the welcome email's control-panel login will not exist on this instance"
      fi
      rm -f make_client.php
    else
      ### The live panel platform is read first and left out of the parking
      ### write: parking every distro platform and setting the live one back a
      ### moment later left it recorded as deleted in between, and for good
      ### when the read failed. Without a readable root nothing is parked.
      _THIS_HM_PLR=$(cat ${_ROOT}/.drush/hostmaster.alias.drushrc.php \
          | grep "root'" \
          | cut -d: -f2 \
          | awk '{ print $3}' \
          | sed "s/[\,']//g" 2>&1)
      ### hosting stores the path without a trailing slash: compare that form
      _THIS_HM_PLR="${_THIS_HM_PLR%/}"
      if [[ "${_THIS_HM_PLR}" =~ ^/[A-Za-z0-9._/-]+$ ]]; then
        ${_DRUSHCMD} @hostmaster sqlq "UPDATE hosting_platform \
          SET status=-2 WHERE publish_path LIKE '%/aegir/distro/%' \
          AND publish_path <> '${_THIS_HM_PLR}'" &> /dev/null
        ${_DRUSHCMD} @hostmaster sqlq "UPDATE hosting_platform \
        SET status=1 WHERE publish_path LIKE '${_THIS_HM_PLR}'" &> /dev/null
      else
        _msg "ALRT: the panel's root could not be read from hostmaster.alias.drushrc.php; the old panel platforms stay as they are"
      fi
      pBy="Octopus System powered by Barracuda"
      ${_DRUSHCMD} @hostmaster ${_vSet} site_name "${pBy}" &> /dev/null
      cp -af /opt/tmp/boa/aegir/helpers/make_home.php.txt ./
      mv -f make_home.php.txt make_home.php &> /dev/null
      ${_DRUSHCMD} php-script make_home &> /dev/null
      rm -f make_home.php
      ${_DRUSHCMD} @hostmaster sqlq "DELETE FROM field_data_body \
        WHERE body_format IS NULL" &> /dev/null
      ${_DRUSHCMD} @hostmaster sqlq "UPDATE field_data_body \
        SET body_format='full_html' WHERE bundle='book' AND entity_type='node'" &> /dev/null
    fi

    ${_DRUSHCMD} @hostmaster sqlq "UPDATE menu_links \
      SET hidden=1 WHERE plid=0 AND menu_name LIKE 'user-menu'" &> /dev/null

    if [ "${_DEBUG_MODE}" = "YES" ]; then
      ${_DRUSHCMD} @hostmaster sqlq "TRUNCATE filter_format"  &> /dev/null
      ${_DRUSHCMD} @hostmaster sqlq "TRUNCATE filter_formats" &> /dev/null
      ${_DRUSHCMD} @hostmaster sqlq "TRUNCATE filter"         &> /dev/null
      _satellite_child_b_panel_mods on hosting_le hosting_le_vhost \
        hosting_migrate_source hosting_custom_settings
      ${_DRUSHCMD} @hostmaster fr hosting_custom_settings -y
      ${_DRUSHCMD} @hostmaster cache-clear all
      ${_DRUSHCMD} @hostmaster updb -y
    else
      ${_DRUSHCMD} @hostmaster sqlq "TRUNCATE filter_format"  &> /dev/null
      ${_DRUSHCMD} @hostmaster sqlq "TRUNCATE filter_formats" &> /dev/null
      ${_DRUSHCMD} @hostmaster sqlq "TRUNCATE filter"         &> /dev/null
      _satellite_child_b_panel_mods on hosting_le hosting_le_vhost \
        hosting_migrate_source hosting_custom_settings
      ${_DRUSHCMD} @hostmaster fr hosting_custom_settings -y  &> /dev/null
      ${_DRUSHCMD} @hostmaster cache-clear all                &> /dev/null
      ${_DRUSHCMD} @hostmaster updb -y                        &> /dev/null
    fi

    ### The migrate_source backend half loads only once its drush/ dir is
    ### listed in $options['include'] in the instance drushrc, and only a
    ### verify of the hostmaster SITE regenerates that list. The builds
    ### and migrations above run before the module is enabled, so on the
    ### pass that first enables it the task would report success while
    ### granting and emitting nothing; regenerate once, only when the
    ### module is enabled but its include entry is still missing.
    local _MIGSRC_TEST
    if ! grep -q "migrate_source/drush" \
      ${_ROOT}/.drush/drushrc.php 2> /dev/null; then
      _MIGSRC_TEST=$(${_DRUSHCMD} @hostmaster ev \
        'if (module_exists("hosting_migrate_source")) { echo "MIGSRCON"; }' 2> /dev/null)
      if [[ "${_MIGSRC_TEST}" =~ MIGSRCON ]]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          ${_DRUSHCMD} @hostmaster provision-verify
        else
          ${_DRUSHCMD} @hostmaster provision-verify &> /dev/null
        fi
      fi
    fi

    if [ "${_LOCAL_STATUS}" = "INIT" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        ${_DRUSHCMD} @hostmaster \
          urol "admin" --mail=${_CLIENT_EMAIL}
        ${_DRUSHCMD} @hostmaster \
          urol "aegir account manager" --mail=${_CLIENT_EMAIL}
        ${_DRUSHCMD} @hostmaster \
          urol "aegir client" --mail=${_CLIENT_EMAIL}
        ${_DRUSHCMD} @hostmaster sqlq "REPLACE INTO userprotect \
          (uid, up_name, up_mail, up_pass, up_status, up_roles, up_cancel, up_edit, up_type, up_openid) VALUES \
          ('0', '0', '0', '0', '0', '0', '1', '1', 'user', '1'),\
          ('1', '0', '0', '0', '0', '0', '0', '0', 'admin', '0'),\
          ('1', '1', '1', '1', '1', '1', '1', '1', 'user', '1'),\
          ('2', '0', '0', '0', '1', '1', '1', '0', 'user', '1');"
      else
        ${_DRUSHCMD} @hostmaster \
          urol "admin" --mail=${_CLIENT_EMAIL} &> /dev/null
        ${_DRUSHCMD} @hostmaster \
          urol "aegir account manager" --mail=${_CLIENT_EMAIL} &> /dev/null
        ${_DRUSHCMD} @hostmaster \
          urol "aegir client" --mail=${_CLIENT_EMAIL} &> /dev/null
        ${_DRUSHCMD} @hostmaster sqlq "REPLACE INTO userprotect \
          (uid, up_name, up_mail, up_pass, up_status, up_roles, up_cancel, up_edit, up_type, up_openid) VALUES \
          ('0', '0', '0', '0', '0', '0', '1', '1', 'user', '1'),\
          ('1', '0', '0', '0', '0', '0', '0', '0', 'admin', '0'),\
          ('1', '1', '1', '1', '1', '1', '1', '1', 'user', '1'),\
          ('2', '0', '0', '0', '1', '1', '1', '0', 'user', '1');" &> /dev/null
      fi
    fi

    if [ ! -e "${_ROOT}/log/hosting_le_enable.txt" ]; then
      ${_DRUSHCMD} @hostmaster sqlq "UPDATE hosting_service SET type='nginx_ssl' WHERE service='http'" &> /dev/null
      wait
      ${_DRUSHCMD} @hostmaster hosting-task @server_master verify --force &> /dev/null
      wait
      mkdir -p ${_ROOT}/log
      touch ${_ROOT}/log/hosting_le_enable.txt
    fi
  fi
}

_satellite_child_b_vhosts_hotfix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_vhosts_hotfix"
    _debug_proc
  fi
  ###---### Make sure there are no ghost or disabled vhost which still listen on IP.
  #
  rPth="${_ROOT}/config/server"
  sed -i "s/.*listen .*127.0.0.1:80;.*//g"             ${rPth}_*/nginx.conf
  wait
  sed -i "s/listen .*\*:80;/listen  \*:80;/g"          ${rPth}_*/nginx.conf
  wait
  ### The port lives twice in a vhost: the server-level fastcgi_param the main
  ### PHP location inherits, and the set line the shared include reads for
  ### the locations that declare their own params. Move both, or the two
  ### copies disagree until the site's next Verify.
  if [ -e "/data/conf/${_USER}_use_proxysql.txt" ]; then
    sed -i "s/param db_port.*/param db_port   6033;/g" ${rPth}_*/nginx/vhost.d/*
    sed -i "s/set \$boa_db_port .*/set \$boa_db_port \"6033\";/g" ${rPth}_*/nginx/vhost.d/*
  else
    sed -i "s/param db_port.*/param db_port   3306;/g" ${rPth}_*/nginx/vhost.d/*
    sed -i "s/set \$boa_db_port .*/set \$boa_db_port \"3306\";/g" ${rPth}_*/nginx/vhost.d/*
  fi
  wait
  sed -i "s/listen .*\*:80;/listen  \*:80;/g"          ${rPth}_*/nginx/vhost.d/*
  wait
}

_satellite_child_b_symlink_global_inc() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_symlink_global_inc"
    _debug_proc
  fi
  cd ${_ROOT}
  if [ -e "/data/conf/global.inc" ]; then
    ln -sfn /data/conf/global.inc ${_ROOT}/config/includes/global.inc
  fi
}

#
# The panel opens its confirm forms and task logs as full pages, so Drupal's
# Overlay goes off. The panel's own code does it, once the settings feature is
# enabled for good, and leaves Overlay on while an enabled module still needs
# it: an older settings feature would be switched off with it. A panel older
# than that code keeps Overlay. Either is said, and the next pass tries again.
_satellite_child_b_overlay_off() {
  local _ev _o
  _ev='module_load_install("hostmaster");
    $n = function_exists("hostmaster_overlay_off") ? hostmaster_overlay_off() : array("older panel");
    $on = module_exists("overlay") || module_exists("overlay_paths");
    echo "OVERLAY=" . ($on ? "on:" . implode(" ", $n) : "off") . "\n";'
  _o=$(${_DRUSHCMD} @hostmaster ev "${_ev}" 2> /dev/null \
    | grep -E '^OVERLAY=(off|on:[a-z0-9_ ]*)$' | tail -n 1)
  case "${_o#OVERLAY=}" in
    off)
      ;;
    "on:older panel")
      _msg "INFO: ${_USER}: the panel is older than its full page forms, Overlay stays on until the next upgrade"
      ;;
    on:?*)
      _msg "INFO: ${_USER}: Overlay stays on until the next upgrade, still needed by: ${_o#OVERLAY=on:}"
      ;;
    *)
      _msg "NOTE: ${_USER}: Overlay could not be switched off in the panel, the next upgrade tries again"
      ;;
  esac
}

#
# _PANEL_TWO_FACTOR, the second step of the panel's sign-in: a code from an app
# (the tfa and tfa_basic modules, which the panel's profile carries). YES lets
# every account set it up for itself, ADMIN requires it of the administrator
# role as well, NO switches it off and keeps what the accounts set up. No line
# in root's file, or a word that is none of these, changes nothing. It runs
# after the settings feature, which holds the panel's roles. Who signed in
# through the panel's interface signs in again once it is required.
_satellite_child_b_two_factor() {
  local _q _e _c _mode="" _said
  local _want="${_PANEL_TWO_FACTOR^^}"
  # quoted: the table's name is a reserved word in MySQL 8
  _q="SELECT COUNT(*) FROM \`system\` WHERE name IN ('tfa','tfa_basic') AND status=1"
  # the modules alone ask nobody for a code: this says whether the sign-in does
  _e="SELECT COUNT(*) FROM variable WHERE name='tfa_enabled' AND value LIKE '%1%' AND value NOT LIKE '%0%'"
  _c="$(_satellite_child_b_panel_count "${_q}")"
  case "${_want}" in
    NO)
      [[ "${_c}" =~ ^[12]$ ]] || return 0
      _satellite_child_b_panel_mods quiet off "tfa_basic tfa"
      if [ "$(_satellite_child_b_panel_count "${_q}")" = "0" ]; then
        _msg "INFO: two-factor sign-in is off in the panel of ${_USER}: everybody signs in with the password. What the accounts set up is kept"
      else
        _msg "ALRT: two-factor sign-in could not be switched off in the panel of ${_USER}. Upgrade again"
      fi
      return 0
      ;;
    YES)
      _mode=choose
      ;;
    ADMIN)
      _mode=administrators
      ;;
    "")
      [[ "${_c}" =~ ^[12]$ ]] && [ "$(_satellite_child_b_panel_count "${_e}")" = "1" ] \
        && _msg "NOTE: two-factor sign-in stays on in the panel of ${_USER}: /root/.${_USER}.octopus.cnf has no _PANEL_TWO_FACTOR line. NO there switches it off"
      return 0
      ;;
    *)
      _msg "NOTE: _PANEL_TWO_FACTOR=${_PANEL_TWO_FACTOR} is not NO, YES or ADMIN: nothing is changed about two-factor sign-in in the panel of ${_USER}"
      return 0
      ;;
  esac
  if [ ! -f "${_HM_ROOT}/profiles/hostmaster/modules/boa/tfa_basic/tfa_basic.info" ]; then
    _msg "NOTE: two-factor sign-in is not there yet for ${_USER}: this version of the control panel does not have it"
    return 0
  fi
  [ "${_c}" = "2" ] || _satellite_child_b_panel_mods quiet on tfa_basic
  _said="$(${_DRUSHCMD} @hostmaster two-factor-mode "${_mode}" 2> /dev/null \
    | grep -E "^two-factor-mode: ${_mode} (new|as before)$" | tail -n 1)"
  if [ -z "${_said}" ] || [ "$(_satellite_child_b_panel_count "${_q}")" != "2" ]; then
    _msg "ALRT: two-factor sign-in could not be switched on in the panel of ${_USER}. Upgrade again"
    return 0
  fi
  if [ "${_c}" = "2" ] && [ "${_said##* }" = "before" ]; then
    return 0
  fi
  if [ "${_mode}" = "administrators" ]; then
    # nobody is signed in there on a panel without the interface
    ${_DRUSHCMD} @hostmaster hosting-api-end-all &> /dev/null
    _msg "INFO: two-factor sign-in is on in the panel of ${_USER}, and required of the administrator role, which is led to the set-up page. Everybody else may set it up"
  else
    _msg "INFO: two-factor sign-in is on in the panel of ${_USER}: each account may set it up on its own page"
  fi
  return 0
}

#
# The PHP version of the panel's own pool, as root found it
# (_satellite_hm_pool_php), where that is below 7.4 and so too old for the new
# panel; status 1: it is not.
_satellite_panel_ui_low() {
  [[ "${_HM_POOL_PHP}" =~ ^[0-9]{2}$ ]] && [ "${_HM_POOL_PHP}" -lt 74 ] || return 1
  printf '%s' "${_HM_POOL_PHP%?}.${_HM_POOL_PHP#?}"
}

#
# _PANEL_UI=YES: the new panel at /app/, a program on this server that shows
# the panel through its interface. Here the permission to sign in through that
# interface goes to whoever can sign in to the panel at all, as the new panel
# shows each login what the classic one does; and the panel's variable
# hosting_api_interface says where the new panel is, to which the classic one
# links. Each is given only where it is not there, and noted in the panel's
# variable boa_panel_ui, by which root's step after this script goes as well.
# Anything but YES, or something missing, takes back what is noted there. A
# panel whose own pool runs on a PHP that is too old gets neither, and keeps
# both where it has them: the worker then says at /app/ that the new panel is
# not available, and brings it back by itself. It runs after the settings
# feature, which does not name the permission, so the nightly's revert of that
# feature leaves it where it is.
_satellite_child_b_panel_ui() {
  local _h _v _g="" _w="" _l="NOTE"
  local _m="${_HM_ROOT}/profiles/hostmaster/modules/aegir/hosting/api/hosting_api.module"
  _h="$(_satellite_panel_ui_has)"
  # of a panel that does not answer root's step speaks
  [ -n "${_h}" ] || return 0
  if [ "${_PANEL_UI}" = "YES" ]; then
    _v="$(sed -n "s/^define('HOSTING_API_VERSION', '\([0-9][0-9.]*\)');.*/\1/p" "${_m}" 2> /dev/null | head -n 1)"
    if [ "${_PANEL_API}" != "YES" ]; then
      _w="it needs the panel's interface: set _PANEL_API=YES beside _PANEL_UI=YES in /root/.${_USER}.octopus.cnf, then upgrade again"
    elif [[ "${_HM_FPM_POOL}" =~ ^[Nn][Oo]$ ]]; then
      _w="it needs the panel's own PHP pool: set _HM_FPM_POOL=YES in /root/.barracuda.cnf, then upgrade again"
    elif ! { [ -x "/opt/php85/bin/php" ] && [ -e "/etc/init.d/php85-fpm" ]; } \
      && ! { [ -x "/opt/php86/bin/php" ] && [ -e "/etc/init.d/php86-fpm" ]; }; then
      _w="it needs PHP 8.5 or 8.6, which this server does not have: add 8.5 to _PHP_MULTI_INSTALL in /root/.barracuda.cnf, run barracuda up, then upgrade again"
    elif [[ ! "${_v}" =~ ^([0-9]+)\.([0-9]+) ]] \
      || [ "$(( 10#${BASH_REMATCH[1]} * 1000 + 10#${BASH_REMATCH[2]} ))" -lt 1001 ]; then
      _w="this version of the control panel does not have what it needs yet"
    elif [ "$(_satellite_child_b_panel_count \
      "SELECT COUNT(*) FROM \`system\` WHERE name='hosting_api' AND status=1")" = "0" ]; then
      _w="the panel's interface is not on"
    elif [ "$(( _h & 41 ))" != "41" ] && _v="$(_satellite_panel_ui_low)"; then
      _w="the control panel's own PHP pool runs on PHP ${_v}, and 7.4 is the oldest the new panel works with: set _HM_FPM_VERSION in /root/.barracuda.cnf to a later one this server has, wait five minutes, then upgrade again"
    fi
    if [ -z "${_w}" ]; then
      _satellite_child_b_panel_once ui ""
      [ "$(( _h & 41 ))" = "41" ] && return 0
      if [ "$(( _h & 2 ))" != "0" ] || [ "$(( _h & 8 ))" = "0" ]; then
        _g="link"
      fi
      if [ "$(( _h & 4 ))" != "0" ] || [ "$(( _h & 32 ))" = "0" ]; then
        _g="${_g} permission"
      fi
      # noted first: nothing is given that no later pass would take back
      ${_DRUSHCMD} @hostmaster ${_vSet} boa_panel_ui "on ${_g}" &> /dev/null
      _v="$(_satellite_panel_ui_has)"
      # what is noted and not given root's step takes back
      if [ -z "${_v}" ]; then
        _msg "ALRT: the panel of ${_USER} stopped answering while the new panel was switched on in it. Upgrade again"
        return 0
      fi
      if [ "$(( _v & 1 ))" = "1" ]; then
        [ "$(( _h & 8 ))" != "0" ] \
          || ${_DRUSHCMD} @hostmaster ${_vSet} hosting_api_interface "/app/" &> /dev/null
        [ "$(( _h & 32 ))" != "0" ] \
          || ${_DRUSHCMD} @hostmaster role-add-perm "authenticated user" "use the panel interface" -y &> /dev/null
      fi
      _h="$(_satellite_panel_ui_has)"
      if [ -z "${_h}" ] || [ "$(( _h & 41 ))" = "41" ]; then
        return 0
      fi
      _l="ALRT"
      _w="the permission \"use the panel interface\" could not be given in the panel. Upgrade again"
    fi
  fi
  if [ "$(( _h & 1 ))" = "1" ]; then
    if ! _satellite_panel_ui_back; then
      _msg "ALRT: what the new panel was given in the panel of ${_USER} could not be taken back. Upgrade again"
    elif [ -z "${_w}" ]; then
      _msg "INFO: the new panel is off for ${_USER}: what it was given in the control panel is taken back"
    fi
  fi
  if _satellite_child_b_panel_once ui "${_w}" "${_l}"; then
    [ -z "${_w}" ] || _msg "${_l}: the new panel stays off for ${_USER}: ${_w}"
  fi
  return 0
}

_satellite_child_b_redis_enable_finalize() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _satellite_child_b_redis_enable_finalize"
    _debug_proc
  fi
  if [ -e "${_HM_ROOT}/modules/o_contrib" ]; then
    rm -rf ${_HM_ROOT}/modules/o_contrib
  fi
  if [ ! -e "${_HM_ROOT}/modules/o_contrib_seven/redis_edge" ]; then
    if [ -e "/data/all/000/modules/redis_edge" ]; then
      mkdir -p ${_HM_ROOT}/modules/o_contrib_seven
      rm -f ${_HM_ROOT}/modules/o_contrib_seven/{redis_edge,redis}
      ln -sfn /data/all/000/modules/redis_edge \
        ${_HM_ROOT}/modules/o_contrib_seven/redis_edge
    fi
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _satellite_child_b_panel_mods on hosting_custom_settings
    ${_DRUSHCMD} @hostmaster fr hosting_custom_settings -y
    _satellite_child_b_overlay_off
    _satellite_child_b_two_factor
    _satellite_child_b_panel_ui
    ${_DRUSHCMD} @hostmaster cache-clear all
  else
    _satellite_child_b_panel_mods on hosting_custom_settings
    ${_DRUSHCMD} @hostmaster fr hosting_custom_settings -y &> /dev/null
    _satellite_child_b_overlay_off
    _satellite_child_b_two_factor
    _satellite_child_b_panel_ui
    ${_DRUSHCMD} @hostmaster cache-clear all &> /dev/null
  fi
}

#
# The account's sites served by PHP-FPM below 7.2, "<site> <N.N>" a line:
# that PHP cannot open TLS to a server that allows only TLS 1.2 and later, so
# their settings.php leaves the link plain. The version is the one nginx
# gives the site, as the ltd worker judges it: its own include, else the last
# platform rule holding its root, else the account's default include. The
# root is the vhost's, or the alias's for a disabled site, whose vhost has
# none of its own. The control panel has a pool of its own. A static copy of a
# retired site runs no PHP and has no database: it is not one of them.
_satellite_db_tls_old_php() {
  local _inc="${_ROOT}/config/server_master/nginx/post.d"
  local _vh="${_ROOT}/config/server_master/nginx/vhost.d"
  local _al="${_ROOT}/.drush"
  local _sed='s/.*user_socket "[^"]*\.\([0-9][0-9]\)".*/\1/p'
  local _dv _rules _f _s _r _v _rr _rv _sc="${_ROOT}/static-copies"
  if [ -L "${_sc}" ] || [ ! -f "${_sc}/boa-static-copies.info" ] \
    || [ -L "${_sc}/boa-static-copies.info" ] \
    || [ -e "${_sc}/index.php" ] || [ -e "${_sc}/core" ]; then
    _sc=""
  fi
  _dv=$(_acct_read_in "${_inc}" fpm_include_default.inc | sed -n "${_sed}" | head -n 1)
  [ -n "${_dv}" ] || _dv="${_PHP_FPM_VERSION//[^0-9]/}"
  _rules=$(_acct_read_in "${_inc}" fpm_include_platform.inc \
    | sed -n 's/^# rule \(\/[A-Za-z0-9._\/-]*\) \([5-9][0-9]\)$/\1 \2/p' | head -n 1500)
  while IFS= read -r _f; do
    _s="${_f#./}"
    [[ "${_s}" =~ ^[a-z0-9.-]+$ ]] && [ "${_s}" != "${_DOMAIN}" ] || continue
    [ -n "${_sc}" ] && [ -d "${_sc}/sites/${_s}/html" ] && continue
    _v=$(_acct_read_in "${_inc}" "fpm_include_site_${_s}.inc" | sed -n "${_sed}" | head -n 1)
    if [ -z "${_v}" ] && [ -n "${_rules}" ]; then
      _r=$(_acct_read_in "${_vh}" "${_s}" \
        | sed -n 's/^[[:space:]]*root[[:space:]]\{1,\}\([^;[:space:]]\{1,\}\);.*/\1/p' | head -n 1)
      if [ -z "${_r}" ] || [ "${_r}" = "/var/www/nginx-default" ]; then
        _r=$(_acct_read_in "${_al}" "${_s}.alias.drushrc.php" \
          | sed -n "s/.*'root' => '\([^']*\)'.*/\1/p" | head -n 1)
      fi
      while read -r _rr _rv; do
        [ -n "${_r}" ] && [ -n "${_rr}" ] || continue
        if [ "${_r}" = "${_rr}" ] || [[ "${_r}" == "${_rr}/"* ]]; then
          _v="${_rv}"
        fi
      done <<< "${_rules}"
    fi
    [ -n "${_v}" ] || _v="${_dv}"
    if [[ "${_v}" =~ ^[5-9][0-9]$ ]] && [ "${_v}" -lt 72 ]; then
      printf '%s %s.%s\n' "${_s}" "${_v:0:1}" "${_v:1}"
    fi
  done < <(_acct_in_real_dir "${_vh}" find . -maxdepth 1 -type f 2> /dev/null | sort | head -n 5000)
}

#
# _THIS_DB_TLS=YES: the account's links to its remote database server run
# over TLS with the server's certificate checked. provision reads the two
# files this writes (provision_db_tls_ca()); both are public, root's and 0644
# in /data/conf, which every pool's open_basedir holds. The operator puts the
# CA that signed the server's certificate at /root/.<user>.db-tls-ca.pem, and
# that certificate must name the host in _THIS_DB_HOST. Armed only once a
# probe proves it: the client checks the certificate before it logs in, so a
# login that does not exist is answered 1045 (access denied) only over a
# checked TLS link. A probe that fails, or a missing CA, leaves the account as
# it was, armed or not, and says so. Any other value, or a database on this
# box, takes both files away; a settings.php that still names the CA reads it
# only while it is there. A change queues a Verify of every enabled site, so
# their settings.php follow, and the queueing is tried again on each pass
# until the frontend takes it. A disabled site takes no Verify; its Enable
# writes its settings.php again when it names another CA. While armed, each
# pass names the sites whose PHP leaves them on the plain link.
_satellite_db_tls() {
  local _hf="/data/conf/${_USER}_db_tls_host.txt"
  local _cf="/data/conf/${_USER}_db_tls_ca.pem"
  local _src="/root/.${_USER}.db-tls-ca.pem"
  local _pend="/etc/boa/control/${_USER}.db-tls-verify.pending"
  local _before _after _out _n _old _mode=keep
  local _hmDrush="${_DRUSHCMD:-drush8}"
  _before="$(cat "${_hf}" 2> /dev/null)|$(md5sum 2> /dev/null < "${_cf}")"
  if [ "${_THIS_DB_TLS}" = "YES" ] && _satellite_db_head_remote; then
    if [ ! -f "${_src}" ] || [ -L "${_src}" ]; then
      _msg "ALRT: ${_USER}: _THIS_DB_TLS=YES but ${_src} is missing; its database link is left as it was"
    else
      _out=$(timeout 30 mysql --no-defaults --protocol=tcp \
        --connect-timeout=10 --ssl-mode=VERIFY_IDENTITY --ssl-ca="${_src}" \
        -h"${_THIS_DB_HOST}" -P"${_THIS_DB_PORT:-3306}" \
        -u boa_tls_probe --password=boa_tls_probe -e "SELECT 1" 2>&1)
      if [[ "${_out}" =~ "ERROR 1045" ]]; then
        _mode=arm
      else
        _out=$(echo "${_out}" | grep -v "\[Warning\]" | head -n 1)
        _msg "ALRT: ${_USER}: the certificate of ${_THIS_DB_HOST} does not check against ${_src}; its database link is left as it was: ${_out}"
      fi
    fi
  else
    _mode=off
  fi
  if [ "${_mode}" = "arm" ]; then
    mkdir -p /data/conf
    if cp -f "${_src}" "${_cf}.new" \
      && chown root:root "${_cf}.new" && chmod 0644 "${_cf}.new" \
      && printf '%s\n' "${_THIS_DB_HOST}" > "${_hf}.new" \
      && chown root:root "${_hf}.new" && chmod 0644 "${_hf}.new" \
      && mv -f "${_cf}.new" "${_cf}" \
      && mv -f "${_hf}.new" "${_hf}"; then
      :
    else
      _msg "ALRT: ${_USER}: could not write ${_cf} and ${_hf}; its database link is left as it was"
      rm -f "${_cf}.new" "${_hf}.new"
    fi
  elif [ "${_mode}" = "off" ]; then
    rm -f "${_cf}" "${_hf}"
  fi
  _after="$(cat "${_hf}" 2> /dev/null)|$(md5sum 2> /dev/null < "${_cf}")"
  if [ -s "${_hf}" ]; then
    _old=$(_satellite_db_tls_old_php)
    if [ -n "${_old}" ]; then
      _n=$(printf '%s\n' "${_old}" | wc -l)
      _old=$(printf '%s\n' "${_old}" | head -n 20 | sed 's/^\([^ ]*\) \(.*\)$/\1 (\2)/' | paste -sd ' ' -)
      [ "${_n}" -gt 20 ] && _old="${_old} and $(( _n - 20 )) more"
      _msg "INFO: ${_USER}: ${_n} site(s) stay on a plain link to ${_THIS_DB_HOST}, their PHP is below 7.2: ${_old}"
    fi
  fi
  if [ "${_before}" != "${_after}" ]; then
    if [ -s "${_hf}" ]; then
      _msg "INFO: ${_USER}: links to ${_THIS_DB_HOST} now run over TLS with its certificate checked"
    else
      _msg "INFO: ${_USER}: links to its database server no longer use the checked TLS"
    fi
    if ! { mkdir -p /etc/boa/control && date +%s > "${_pend}"; } 2> /dev/null; then
      _msg "ALRT: ${_USER}: could not write ${_pend}; if the Verify below is not queued, Verify each site"
    fi
  elif [ ! -e "${_pend}" ]; then
    return 0
  fi
  ### Queued, never run here; the queue runs them one at a time.
  _n=$(su -s /bin/bash - ${_USER} -c "${_hmDrush} @hostmaster php-eval '\$n = 0; foreach (db_query(\"SELECT nid FROM {hosting_site} WHERE status = 1\") as \$o) { \$t = hosting_add_task(\$o->nid, \"verify\"); if (is_object(\$t) && !empty(\$t->nid)) { \$n++; } } print \"queued=\" . \$n;'" 2> /dev/null)
  case "${_n}" in
    *queued=*)
      rm -f "${_pend}"
      _n="${_n##*queued=}"
      _msg "INFO: ${_USER}: queued a Verify for ${_n%%[^0-9]*} site(s) so their settings.php follow"
      ;;
    *)
      _msg "ALRT: ${_USER}: the frontend did not answer; the next pass queues a Verify of each site again"
      ;;
  esac
}
