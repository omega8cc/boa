
export _tRee=dev
# A test, not ||: tr exits 0 on an empty /etc/hostname
export _hName="$(cat /etc/hostname 2>/dev/null | tr -d '\n')"
[ -n "${_hName}" ] || _hName="$(hostname -f 2>/dev/null)"

_pkg_installed() {
  # Return 0 if package is installed, 1 otherwise.
  dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -qx 'install ok installed'
}

###
### Find the best Devuan APT sources mirror
###
_find_fast_devuan_mirror() {
  _ffDevuan="$(which ffdevuan)"
  if [ -x "${_ffDevuan}" ]; then
    bash ${_ffDevuan} &> /dev/null
    wait
  fi
  _ffMirr=/opt/local/bin/ffmirror
  if [ -x "${_ffMirr}" ]; then
    _ffList="/var/log/boa/devaun-fast-mirrors-list.txt"
    if [ -e "${_ffList}" ]; then
      _BROKEN_FFLIST=$(grep "merged" ${_ffList} 2>&1)
    fi
    if [ ! -e "${_ffList}" ] || [[ ! "${_BROKEN_FFLIST}" =~ "merged" ]]; then
      echo "https://mirrors.dotsrc.org/devuan/merged"  > ${_ffList}
      echo "https://mirror.akardam.net/devuan/merged" >> ${_ffList}
      echo "https://mirror.hootsoftware.com/devuan/merged" >> ${_ffList}
    fi
    if [ -e "${_ffList}" ]; then
      _BROKEN_FFMIRR_TEST=$(grep -E "ffmirror-ready|stuff" ${_ffMirr} 2>&1)
      if [[ "${_BROKEN_FFMIRR_TEST}" =~ "ffmirror-ready" ]] \
        || [[ "${_BROKEN_FFMIRR_TEST}" =~ "stuff" ]] \
        || [[ ! "${_BROKEN_FFLIST}" =~ "merged" ]]; then
        _CHECK_MIRROR=$(bash ${_ffMirr} < ${_ffList} 2>&1)
        _CHECK_MIRROR=$(bash ${_ffMirr} < ${_ffList} 2>&1)
        export _USE_MIR="${_CHECK_MIRROR}"
        ### Anything but a mirror URL (an empty answer from an older probe,
        ### an error page) falls back as a broken probe does.
        [[ "${_USE_MIR}" =~ ^https?://[A-Za-z0-9.-]+(/[A-Za-z0-9._~/-]*)?$ ]] || export _USE_MIR="https://mirrors.dotsrc.org/devuan/merged"
      else
        export _USE_MIR="https://mirrors.dotsrc.org/devuan/merged"
      fi
    else
      export _USE_MIR="https://mirrors.dotsrc.org/devuan/merged"
    fi
  else
    export _USE_MIR="https://mirrors.dotsrc.org/devuan/merged"
  fi
  echo "${_USE_MIR}"
}

# Devuan moves a release to archive.devuan.org once it is out of support, and
# the live mirrors then answer 404 for its Release file. Every hop below the
# current release transits such a suite sooner or later: beowulf is archived
# today, and chimaera, the hop both bullseye and beowulf take, will follow.
# Writing an unserved suite into sources.list is not a stalled hop but a box
# left on systemd with unusable APT and a minutely cron that keeps rebooting
# it, so the mirror is chosen before sources.list is touched (see
# _pick_devuan_suite_mirror) and the repick below can reach the archive.
# The archive publishes no -updates suite for any release, so that stanza is
# written only when the chosen mirror is not the archive.
_ARCHIVED_DEVUAN_SUITES="beowulf"
_ARCHIVE_DEVUAN_MIRROR="http://archive.devuan.org/merged"
_DEVUAN_LIVE_MIRRORS="https://mirrors.dotsrc.org/devuan/merged http://deb.devuan.org/merged https://mirror.akardam.net/devuan/merged https://mirror.hootsoftware.com/devuan/merged"

# _apt_suite_served <base-url> <suite>: 0 the mirror serves the suite, 1 it
# verifiably does not (404/410), 2 it could not be probed: no tool, a
# transport failure (DNS, TLS, a timeout, a broken local curl) or an answer
# that is neither. One probe for both distributions. Only 1 may drop a
# stanza: a probe that failed for a reason of this box used to read as "not
# served", and the writer then left the security suite out of sources.list
# until a later pass happened to probe successfully.
_apt_suite_served() {
  local _rel="${1}/dists/${2}/Release" _code=""
  if command -v curl > /dev/null 2>&1; then
    _code=$(curl -sIL --max-redirs 3 --max-time 20 -A iCab -o /dev/null -w '%{http_code}' "${_rel}" 2> /dev/null)
  elif command -v wget > /dev/null 2>&1; then
    _code=$(wget -q --spider --server-response --max-redirect=3 --timeout=20 --tries=2 --user-agent='iCab' "${_rel}" 2>&1       | grep -oE 'HTTP/[0-9.]+ [0-9]{3}' | tail -1 | awk '{print $2}')
  else
    return 2
  fi
  case "${_code}" in
    2[0-9][0-9]) return 0 ;;
    404|410) return 1 ;;
  esac
  return 2
}

_devuan_suite_served() {
  _apt_suite_served "$1" "$2"
}

###
### Pick the mirror that actually serves a suite
###
# _pick_devuan_suite_mirror <suite> [preferred-mirror]. The known-archived
# list short-circuits. Otherwise the preferred mirror (the fast one when none
# is given) is probed; if it has dropped the suite the other live mirrors are
# walked, one host lagging being the common case, then the archive. A box
# that cannot probe keeps the preferred mirror, as it did before. Nothing
# serving the suite at all is logged and answered with the deb.devuan.org
# redirector, the one host most likely to gain it.
_pick_devuan_suite_mirror() {
  local _suite="$1"
  local _pref="$2"
  local _mrr=""
  local _try=""
  local _srv=0
  case " ${_ARCHIVED_DEVUAN_SUITES} " in
    *" ${_suite} "*)
      echo "${_ARCHIVE_DEVUAN_MIRROR}"
      return 0
      ;;
  esac
  if [ -n "${_pref}" ]; then
    _mrr="${_pref}"
  else
    _mrr=$(_find_fast_devuan_mirror)
  fi
  : "${_mrr:=https://mirrors.dotsrc.org/devuan/merged}"
  _devuan_suite_served "${_mrr}" "${_suite}"
  _srv=$?
  if [ "${_srv}" -ne 1 ]; then
    echo "${_mrr}"
    return 0
  fi
  for _try in ${_DEVUAN_LIVE_MIRRORS} "${_ARCHIVE_DEVUAN_MIRROR}"; do
    [ "${_try}" != "${_mrr}" ] || continue
    if _devuan_suite_served "${_try}" "${_suite}"; then
      _msg "NOTE: ${_suite} is no longer on ${_mrr}; using ${_try}" >&2
      echo "${_try}"
      return 0
    fi
  done
  _msg "ERROR: ${_suite} is served by no known Devuan mirror nor the archive; using the deb.devuan.org redirector" >&2
  echo "http://deb.devuan.org/merged"
}

# Debian moves a release to archive.debian.org once its LTS ends (bullseye's
# ended 2026-08-31), and deb.debian.org then answers 404 for its Release file
# while security.debian.org keeps or drops <suite>-security on its own
# schedule. The two pools are therefore resolved separately, per suite, right
# before sources.list is written; a security suite no host serves is left
# out rather than written dead, because apt update fails on a 404 Release and
# every install step behind it stalls. jessie, stretch and buster keep their
# long-archived shape (the archive's security pool still uses the old
# <suite>/updates naming for them). Adding a release to the list only saves
# the probe; nothing needs editing when Debian archives the next one.
_ARCHIVED_DEBIAN_SUITES="jessie stretch buster"
_ARCHIVE_DEBIAN_MIRROR="archive.debian.org"
_DEBIAN_LIVE_MIRROR="deb.debian.org"
_DEBIAN_SECURITY_MIRROR="security.debian.org"

# _pick_debian_suite_mirror <suite> [preferred-host]: the host to compose
# "http://<host>/debian" from. The known-archived list short-circuits; the
# preferred host (a configured local mirror, else deb.debian.org) is probed,
# then deb.debian.org, then the archive. A box that cannot probe keeps the
# preferred host, as it did before.
_pick_debian_suite_mirror() {
  local _suite="$1"
  local _pref="$2"
  local _try=""
  local _srv=0
  case " ${_ARCHIVED_DEBIAN_SUITES} " in
    *" ${_suite} "*)
      echo "${_ARCHIVE_DEBIAN_MIRROR}"
      return 0
      ;;
  esac
  : "${_pref:=${_DEBIAN_LIVE_MIRROR}}"
  _apt_suite_served "http://${_pref}/debian" "${_suite}"
  _srv=$?
  if [ "${_srv}" -ne 1 ]; then
    echo "${_pref}"
    return 0
  fi
  for _try in "${_DEBIAN_LIVE_MIRROR}" "${_ARCHIVE_DEBIAN_MIRROR}"; do
    [ "${_try}" != "${_pref}" ] || continue
    if _apt_suite_served "http://${_try}/debian" "${_suite}"; then
      _msg "NOTE: ${_suite} is no longer on ${_pref}; using ${_try}" >&2
      echo "${_try}"
      return 0
    fi
  done
  _msg "ERROR: ${_suite} is served by no known Debian mirror nor the archive; using ${_DEBIAN_LIVE_MIRROR}" >&2
  echo "${_DEBIAN_LIVE_MIRROR}"
}

# _debian_apt_sources_resolve <suite> [preferred-host] sets, for the
# sources.list writers: _DEB_APT_MIRROR (host/debian), _DEB_APT_REPSRC (the
# -updates suite on a live host, -backports on the archive for the
# long-archived releases, empty when none is served), _DEB_SEC_MIRROR
# (host/debian-security, empty when no host serves the security suite),
# _DEB_SEC_REPSRC, and _DEB_BPO_SUITE (the -backports suite when it is
# served from the chosen host, else empty).
_debian_apt_sources_resolve() {
  local _suite="$1"
  local _pref="$2"
  local _host=""
  _DEB_APT_MIRROR=""
  _DEB_APT_REPSRC=""
  _DEB_SEC_MIRROR=""
  _DEB_SEC_REPSRC=""
  _DEB_BPO_SUITE=""
  case "${_suite}" in
    jessie|stretch|buster)
      _DEB_APT_MIRROR="${_ARCHIVE_DEBIAN_MIRROR}/debian"
      _DEB_APT_REPSRC="${_suite}-backports"
      _DEB_SEC_MIRROR="${_ARCHIVE_DEBIAN_MIRROR}/debian-security"
      _DEB_SEC_REPSRC="${_suite}/updates"
      return 0
      ;;
  esac
  _host="$(_pick_debian_suite_mirror "${_suite}" "${_pref}")"
  _DEB_APT_MIRROR="${_host}/debian"
  _DEB_APT_REPSRC="${_suite}-updates"
  if [ "${_host}" = "${_ARCHIVE_DEBIAN_MIRROR}" ]; then
    # The archive carries -updates for the releases archived so far, but
    # nothing promises it; a verified miss drops the stanza.
    _apt_suite_served "http://${_host}/debian" "${_DEB_APT_REPSRC}"
    [ $? -ne 1 ] || _DEB_APT_REPSRC=""
  fi
  _DEB_SEC_REPSRC="${_suite}-security"
  _apt_suite_served "http://${_DEBIAN_SECURITY_MIRROR}/debian-security" "${_DEB_SEC_REPSRC}"
  case $? in
    1)
      _apt_suite_served "http://${_ARCHIVE_DEBIAN_MIRROR}/debian-security" "${_DEB_SEC_REPSRC}"
      case $? in
        1)
          _msg "NOTE: ${_DEB_SEC_REPSRC} is served by no known host; the security stanza is left out" >&2
          ;;
        *)
          # served, or not probeable right now: the archive is the only
          # candidate left once the live host verifiably dropped the suite
          _msg "NOTE: ${_DEB_SEC_REPSRC} is no longer on ${_DEBIAN_SECURITY_MIRROR}; using ${_ARCHIVE_DEBIAN_MIRROR}" >&2
          _DEB_SEC_MIRROR="${_ARCHIVE_DEBIAN_MIRROR}/debian-security"
          ;;
      esac
      ;;
    *)
      _DEB_SEC_MIRROR="${_DEBIAN_SECURITY_MIRROR}/debian-security"
      ;;
  esac
  if [ "${_USE_BACKPORTS}" = "YES" ]; then
    _apt_suite_served "http://${_host}/debian" "${_suite}-backports"
    [ $? -eq 1 ] || _DEB_BPO_SUITE="${_suite}-backports"
  fi
  return 0
}

_if_fix_iptables_symlinks() {
  ###
  ### Fix for iptables paths backward compatibility
  ###
  if [ -x "/sbin/iptables" ] && [ ! -e "/usr/sbin/iptables" ]; then
    ln -sfn /sbin/iptables /usr/sbin/iptables
  fi
  if [ -x "/usr/sbin/iptables" ] && [ ! -e "/sbin/iptables" ]; then
    ln -sfn /usr/sbin/iptables /sbin/iptables
  fi
  if [ -x "/sbin/iptables-save" ] && [ ! -e "/usr/sbin/iptables-save" ]; then
    ln -sfn /sbin/iptables-save /usr/sbin/iptables-save
  fi
  if [ -x "/usr/sbin/iptables-save" ] && [ ! -e "/sbin/iptables-save" ]; then
    ln -sfn /usr/sbin/iptables-save /sbin/iptables-save
  fi
  if [ -x "/sbin/iptables-restore" ] && [ ! -e "/usr/sbin/iptables-restore" ]; then
    ln -sfn /sbin/iptables-restore /usr/sbin/iptables-restore
  fi
  if [ -x "/usr/sbin/iptables-restore" ] && [ ! -e "/sbin/iptables-restore" ]; then
    ln -sfn /usr/sbin/iptables-restore /sbin/iptables-restore
  fi
  if [ -x "/sbin/ip6tables" ] && [ ! -e "/usr/sbin/ip6tables" ]; then
    ln -sfn /sbin/ip6tables /usr/sbin/ip6tables
  fi
  if [ -x "/usr/sbin/ip6tables" ] && [ ! -e "/sbin/ip6tables" ]; then
    ln -sfn /usr/sbin/ip6tables /sbin/ip6tables
  fi
  if [ -x "/sbin/ip6tables-save" ] && [ ! -e "/usr/sbin/ip6tables-save" ]; then
    ln -sfn /sbin/ip6tables-save /usr/sbin/ip6tables-save
  fi
  if [ -x "/usr/sbin/ip6tables-save" ] && [ ! -e "/sbin/ip6tables-save" ]; then
    ln -sfn /usr/sbin/ip6tables-save /sbin/ip6tables-save
  fi
  if [ -x "/sbin/ip6tables-restore" ] && [ ! -e "/usr/sbin/ip6tables-restore" ]; then
    ln -sfn /sbin/ip6tables-restore /usr/sbin/ip6tables-restore
  fi
  if [ -x "/usr/sbin/ip6tables-restore" ] && [ ! -e "/sbin/ip6tables-restore" ]; then
    ln -sfn /usr/sbin/ip6tables-restore /sbin/ip6tables-restore
  fi
  ###
  ### Fix for iptables paths backward compatibility
  ###
}

#
# Re-install curl if broken.
_if_reinstall_curl_src() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_reinstall_curl_src"
  fi
  _CURL_VRN=8.24.0
  if ! command -v lsb_release &> /dev/null; then
    _mrun "apt-get update -qq"
    _mrun "apt-get install lsb-release ${_aptYesUnth} -qq"
  fi
  _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
  [ "${_OS_CODE}" = "wheezy" ] && _CURL_VRN=7.50.1
  [ "${_OS_CODE}" = "jessie" ] && _CURL_VRN=7.71.1
  [ "${_OS_CODE}" = "stretch" ] && _CURL_VRN=8.2.1
  _isCurl=$(curl --version 2>&1)
  if [[ ! "${_isCurl}" =~ "OpenSSL" ]] || [ -z "${_isCurl}" ]; then
    # Healed right here; the rebuild's own OOPS lines report a failure.
    _msg "NOTE: cURL is broken, re-installing it"
    if [ ! -e "/etc/apt/apt.conf.d/00sandboxoff" ] \
      && [ -e "/etc/apt/apt.conf.d" ]; then
      echo "APT::Sandbox::User \"root\";" > /etc/apt/apt.conf.d/00sandboxoff
    fi
    echo "curl install" | dpkg --set-selections 2> /dev/null
    _apt_clean_update
    # Check for libssl1.0-dev and remove conditionally
    if dpkg-query -W -f='${Status}' libssl1.0-dev 2>/dev/null | grep -q "install ok installed"; then
      _mrun "apt-get remove libssl1.0-dev -y --purge --auto-remove -qq"
    fi
    _mrun "apt-get autoremove -y"
    _mrun "apt-get install libssl-dev ${_aptYesUnth} -qq"
    _mrun "apt-get build-dep curl ${_aptYesUnth}"
    if [ ! -e "/var/aegir/.drush/hm.alias.drushrc.php" ]; then
      _mrun "apt-get install curl --reinstall ${_aptYesUnth} -qq"
    fi
    if [ -e "/var/aegir/.drush/hm.alias.drushrc.php" ]; then
      _msg "INFO: Installing curl from sources..."
      mkdir -p /var/opt
      rm -rf /var/opt/curl*
      cd /var/opt
      _get_dev_src_wget "curl-${_CURL_VRN}.tar.gz"
      if [ -e "/root/.install.modern.openssl.cnf" ] \
        && [ -x "/usr/local/ssl3/bin/openssl" ]; then
        _SSL_BINARY=/usr/local/ssl3/bin/openssl
      else
        _SSL_BINARY=/usr/local/ssl/bin/openssl
      fi
      if [ -e "/usr/local/ssl3/lib64/libssl.so.3" ]; then
        _SSL_PATH="/usr/local/ssl3"
        _SSL_LIB_PATH="${_SSL_PATH}/lib64"
      else
        _SSL_PATH="/usr/local/ssl"
        _SSL_LIB_PATH="${_SSL_PATH}/lib"
      fi
      _PKG_CONFIG_PATH="${_SSL_LIB_PATH}/pkgconfig"

      if [ -e "${_PKG_CONFIG_PATH}" ] \
        && [ -e "/var/opt/curl-${_CURL_VRN}" ]; then
        cd /var/opt/curl-${_CURL_VRN}
        _mrun "LIBS=\"-ldl -lpthread\" PKG_CONFIG_PATH=\"${_PKG_CONFIG_PATH}\" ./configure \
          --with-openssl \
          --with-zlib=/usr \
          --prefix=/usr/local"
        _mrun "make -j $(nproc) --quiet"
        _mrun "make --quiet install"
        ldconfig 2> /dev/null
      fi
    fi
    if [ -f "/usr/local/bin/curl" ]; then
      _isCurl=$(/usr/local/bin/curl --version 2>&1)
      if [[ ! "${_isCurl}" =~ "OpenSSL" ]] || [ -z "${_isCurl}" ]; then
        _msg "ERRR: /usr/local/bin/curl is broken"
      else
        _msg "GOOD: /usr/local/bin/curl works"
      fi
    fi
  fi
}

#
# Install sysvinit with apt.
_sysvinit_install() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sysvinit_install"
  fi
  _apt_clean_update
  echo "sysvinit-core install" | dpkg --set-selections &> /dev/null
  echo "sysvinit-utils install" | dpkg --set-selections &> /dev/null
  _mrun "${_INITINS} sysvinit-core"
  _mrun "${_INITINS} sysvinit-utils"
  echo "sysvinit-core hold" | dpkg --set-selections &> /dev/null
  echo "sysvinit-utils hold" | dpkg --set-selections &> /dev/null
}

#
# Remove systemd with apt.
_systemd_remove_apt_cmd() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _systemd_remove_apt_cmd"
  fi
  _apt_clean_update
  # openssh-server needs systemd-sysusers on excalibur: where nothing else
  # provides it, removing systemd would take the SSH server with it.
  if apt-get -s purge systemd libnss-systemd 2> /dev/null \
    | grep -qE '^(Remv|Purg) (openssh-server|ssh) '; then
    _msg "ALRT: systemd left in place: removing it would also remove the SSH server; install opensysusers, then run barracuda again"
  else
    _mrun "apt-get purge systemd libnss-systemd -y -qq"
  fi
  _mrun "apt-get autoremove --purge -y --purge --auto-remove -qq"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Running apt-get autoclean..."
  fi
  _mrun "apt-get autoclean -y -qq"
  _mrun "apt-get autoremove -y --purge --auto-remove -qq"
  _apt_clean_update
}

#
# Detect and prepare for major OS upgrade.
_define_loc_osr() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _define_loc_osr"
  fi
  _apt_clean_update_no_releaseinfo_change
  _mrun "apt-get upgrade ${_nrmUpArg}"
  _mrun "apt-get install lsb-release ${_nrmUpArg}"
  _OS_DIST=$(lsb_release -ar 2>/dev/null | grep -i distributor | cut -s -f2)
  _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
  _LOC_OS_CODE=
  _NEW_OS_CODE=
  _TGT_OSN=
  _MSG_LOC=

  ###
  ### Debian to Devuan
  ###
  if [ "${_JESSIE_TO_BEOWULF}" = "YES" ] \
    && [ "${_OS_CODE}" = "jessie" ]; then
    _LOC_OS_CODE=jessie
    _NEW_OS_CODE=beowulf
    _TGT_OSN=Devuan
    _MSG_LOC="Debian Jessie to Devuan Beowulf"
  fi
  if [ "${_STRETCH_TO_BEOWULF}" = "YES" ] \
    && [ "${_OS_CODE}" = "stretch" ]; then
    _LOC_OS_CODE=stretch
    _NEW_OS_CODE=beowulf
    _TGT_OSN=Devuan
    _MSG_LOC="Debian Stretch to Devuan Beowulf"
  fi
  if [ "${_BUSTER_TO_BEOWULF}" = "YES" ] \
    && [ "${_OS_CODE}" = "buster" ]; then
    _LOC_OS_CODE=buster
    _NEW_OS_CODE=beowulf
    _TGT_OSN=Devuan
    _MSG_LOC="Debian Buster to Devuan Beowulf"
  fi
  if [ "${_BULLSEYE_TO_CHIMAERA}" = "YES" ] \
    && [ "${_OS_CODE}" = "bullseye" ]; then
    _LOC_OS_CODE=bullseye
    _NEW_OS_CODE=chimaera
    _TGT_OSN=Devuan
    _MSG_LOC="Debian Bullseye to Devuan Chimaera"
  fi
  if [ "${_BOOKWORM_TO_DAEDALUS}" = "YES" ] \
    && [ "${_OS_CODE}" = "bookworm" ]; then
    _LOC_OS_CODE=bookworm
    _NEW_OS_CODE=daedalus
    _TGT_OSN=Devuan
    _MSG_LOC="Debian Bookworm to Devuan Daedalus"
    [ ! -e "/root/.top-daedalus.cnf" ] && touch /root/.top-daedalus.cnf
  fi
  if [ "${_TRIXIE_TO_EXCALIBUR}" = "YES" ] \
    && [ "${_OS_CODE}" = "trixie" ]; then
    _LOC_OS_CODE=trixie
    _NEW_OS_CODE=excalibur
    _TGT_OSN=Devuan
    _MSG_LOC="Debian Trixie to Devuan Excalibur"
    [ ! -e "/root/.top-excalibur.cnf" ] && touch /root/.top-excalibur.cnf
    [ -e "/root/.top-daedalus.cnf" ] && mv -f /root/.top-daedalus.cnf /root/.old-top-daedalus.cnf
  fi

  ###
  ### Devuan to Devuan
  ###
  if [ "${_BEOWULF_TO_CHIMAERA}" = "YES" ] \
    && [ "${_OS_CODE}" = "beowulf" ]; then
    _LOC_OS_CODE=beowulf
    _NEW_OS_CODE=chimaera
    _TGT_OSN=Devuan
    _MSG_LOC="Devuan Beowulf to Devuan Chimaera"
  fi
  if [ "${_CHIMAERA_TO_DAEDALUS}" = "YES" ] \
    && [ "${_OS_CODE}" = "chimaera" ]; then
    _LOC_OS_CODE=chimaera
    _NEW_OS_CODE=daedalus
    _TGT_OSN=Devuan
    _MSG_LOC="Devuan Chimaera to Devuan Daedalus"
    [ ! -e "/root/.top-daedalus.cnf" ] && touch /root/.top-daedalus.cnf
  fi
  if [ "${_DAEDALUS_TO_EXCALIBUR}" = "YES" ] \
    && [ "${_OS_CODE}" = "daedalus" ]; then
    _LOC_OS_CODE=daedalus
    _NEW_OS_CODE=excalibur
    _TGT_OSN=Devuan
    _MSG_LOC="Devuan Daedalus to Devuan Excalibur"
    [ ! -e "/root/.top-excalibur.cnf" ] && touch /root/.top-excalibur.cnf
    [ -e "/root/.top-daedalus.cnf" ] && mv -f /root/.top-daedalus.cnf /root/.old-top-daedalus.cnf
  fi

  ###
  ### Debian to Debian
  ###
  if [ "${_BOOKWORM_TO_TRIXIE}" = "YES" ] \
    && [ "${_OS_CODE}" = "bookworm" ]; then
    _LOC_OS_CODE=bookworm
    _NEW_OS_CODE=trixie
    _TGT_OSN=Debian
    _MSG_LOC="Debian Bookworm to Debian Trixie"
  fi
  if [ "${_BULLSEYE_TO_BOOKWORM}" = "YES" ] \
    && [ "${_OS_CODE}" = "bullseye" ]; then
    _LOC_OS_CODE=bullseye
    _NEW_OS_CODE=bookworm
    _TGT_OSN=Debian
    _MSG_LOC="Debian Bullseye to Debian Bookworm"
  fi
  if [ "${_BUSTER_TO_BULLSEYE}" = "YES" ] \
    && [ "${_OS_CODE}" = "buster" ]; then
    _LOC_OS_CODE=buster
    _NEW_OS_CODE=bullseye
    _TGT_OSN=Debian
    _MSG_LOC="Debian Buster to Debian Bullseye"
  fi
  if [ "${_STRETCH_TO_BUSTER}" = "YES" ] \
    && [ "${_OS_CODE}" = "stretch" ]; then
    _LOC_OS_CODE=stretch
    _NEW_OS_CODE=buster
    _TGT_OSN=Debian
    _MSG_LOC="Debian Stretch to Debian Buster"
  fi
  if [ "${_JESSIE_TO_STRETCH}" = "YES" ] \
    && [ "${_OS_CODE}" = "jessie" ]; then
    _LOC_OS_CODE=jessie
    _NEW_OS_CODE=stretch
    _TGT_OSN=Debian
    _MSG_LOC="Debian Jessie to Debian Stretch"
  fi
}

#
# Detect and prepare for major OS upgrade.
_if_to_do_fix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_to_do_fix"
  fi
  _DO_FIX=

  ###
  ### Debian to Devuan
  ###
  if [ "${_JESSIE_TO_BEOWULF}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "jessie" ]; then
    _DO_FIX=YES
  fi
  if [ "${_STRETCH_TO_BEOWULF}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "stretch" ]; then
    _DO_FIX=YES
  fi
  if [ "${_BUSTER_TO_BEOWULF}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "buster" ]; then
    _DO_FIX=YES
  fi
  if [ "${_BULLSEYE_TO_CHIMAERA}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "bullseye" ]; then
    _DO_FIX=YES
  fi
  if [ "${_BOOKWORM_TO_DAEDALUS}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "bookworm" ]; then
    _DO_FIX=YES
  fi
  if [ "${_TRIXIE_TO_EXCALIBUR}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "trixie" ]; then
    _DO_FIX=YES
  fi

  ###
  ### Devuan to Devuan
  ###
  if [ "${_BEOWULF_TO_CHIMAERA}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "beowulf" ]; then
    _DO_FIX=YES
  fi
  if [ "${_CHIMAERA_TO_DAEDALUS}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "chimaera" ]; then
    _DO_FIX=YES
  fi
  if [ "${_DAEDALUS_TO_EXCALIBUR}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "daedalus" ]; then
    _DO_FIX=YES
  fi

  ###
  ### Debian to Debian
  ###
  if [ "${_BOOKWORM_TO_TRIXIE}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "bookworm" ]; then
    _DO_FIX=YES
  fi
  if [ "${_BULLSEYE_TO_BOOKWORM}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "bullseye" ]; then
    _DO_FIX=YES
  fi
  if [ "${_BUSTER_TO_BULLSEYE}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "buster" ]; then
    _DO_FIX=YES
  fi
  if [ "${_STRETCH_TO_BUSTER}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "stretch" ]; then
    _DO_FIX=YES
  fi
  if [ "${_JESSIE_TO_STRETCH}" = "YES" ] \
    && [ "${_LOC_OS_CODE}" = "jessie" ]; then
    _DO_FIX=YES
  fi
}

#
# Check system CPU power.
_count_cpu() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _count_cpu"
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
# Discover system-manufacturer.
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

#
# Put back /var/xdrago that _if_major_os_upgrade parked as /var/xdrago_wait.
# When /var/xdrago was rebuilt meanwhile (a tools refresh run by hand, an
# install), it keeps every name it holds, the parked tree fills in only what
# it lacks (cron/custom.txt and the other per-box files) and goes to the
# dragon store with the list of what it filled in: a mv onto the existing
# name would move it inside instead.
_xdrago_wait_restore() {
  local _xdrArc _xdrAdd _xdrF
  if [ ! -e "/var/xdrago_wait" ] && [ ! -L "/var/xdrago_wait" ]; then
    return 0
  fi
  if [ ! -e "/var/xdrago" ] && [ ! -L "/var/xdrago" ]; then
    mv -f /var/xdrago_wait /var/xdrago &> /dev/null
  elif [ -d "/var/xdrago" ] && [ -d "/var/xdrago_wait" ]; then
    _xdrArc="${_vBs}/dragon/x/xdrago_wait-$(date +%y%m%d-%H%M%S)"
    # the names only the parked tree holds, read before the copy: cp -v
    # lists skipped names too on some systems
    _xdrAdd="$(cd /var/xdrago_wait 2> /dev/null && find . ! -type d 2> /dev/null \
      | while IFS= read -r _xdrF; do
          [ -e "/var/xdrago/${_xdrF}" ] || [ -L "/var/xdrago/${_xdrF}" ] || echo "${_xdrF#./}"
        done)"
    cp -an /var/xdrago_wait/. /var/xdrago/ &> /dev/null
    mkdir -p "${_vBs}/dragon/x"
    mv -f /var/xdrago_wait "${_xdrArc}" &> /dev/null
    [ -d "${_xdrArc}" ] && printf '%s\n' "${_xdrAdd}" > "${_xdrArc}.added.txt"
    _msg "INFO: /var/xdrago_wait merged into /var/xdrago ($(printf '%s' "${_xdrAdd}" | grep -c .) names it alone held added), kept as ${_xdrArc}"
  fi
  return 0
}

#
# Make sure that we are root.
_if_running_as_root_barracuda() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_running_as_root_barracuda"
  fi
  if [ "$(id -u)" -eq 0 ]; then
    chmod a+w /dev/null
    rm -rf /tmp/drush_make_tmp*
    rm -rf /tmp/make_tmp*
    rm -f /tmp/pm-updatecode*
    rm -f /tmp/cache.inc*
    mkdir -p ${_pthLog}
    # A major OS upgrade pass killed or crashed while /var/xdrago was parked
    # left it at /var/xdrago_wait, and no later pass redeploys a missing
    # /var/xdrago: put it back before the post-install probe below reads it.
    _xdrago_wait_restore
    find /etc/[a-z]*\.lock -maxdepth 1 -type f -exec rm -f {} \; &> /dev/null
    # Check if dmidecode is available
    if ! command -v dmidecode &> /dev/null; then
      _apt_clean_update
      _mrun "${_INITINS} dmidecode"
    fi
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
    # Check for Amazon EC2 in the system manufacturer field
    if dmidecode -s system-manufacturer 2> /dev/null | grep -qi 'Amazon EC2'; then
      _VMFAMILY="AWS"
    fi
    _VM_TEST="$(uname -a)"
    if [[ "${_VM_TEST}" =~ "-beng" ]]; then
      _VMFAMILY="VS"
      touch /var/log/boa/cloud_vhost.pid
      if [ ! -e "/etc/apt/preferences.d/fuse" ]; then
        mkdir -p /etc/apt/preferences.d/
        echo -e 'Package: fuse\nPin: release *\nPin-Priority: -1' > /etc/apt/preferences.d/fuse
        _apt_clean_update
      fi
      if [ ! -e "/etc/apt/preferences.d/udev" ]; then
        mkdir -p /etc/apt/preferences.d/
        echo -e 'Package: udev\nPin: release *\nPin-Priority: -1' > /etc/apt/preferences.d/udev
        _apt_clean_update
      fi
      if [ ! -e "/etc/apt/preferences.d/makedev" ]; then
        mkdir -p /etc/apt/preferences.d/
        echo -e 'Package: makedev\nPin: release *\nPin-Priority: -1' > /etc/apt/preferences.d/makedev
        _apt_clean_update
      fi
      _mrun "apt-get remove fuse -y --purge --auto-remove -qq"
      _mrun "apt-get remove udev -y --purge --auto-remove -qq"
      _mrun "apt-get remove makedev -y --purge --auto-remove -qq"
      if [ -e "/sbin/hdparm" ]; then
        _mrun "apt-get remove hdparm -y --purge --auto-remove -qq"
      fi
      rm -f /etc/apt/sources.list.d/ksplice.list
      rm -f /etc/apt/sources.list.d/longview.list
    fi
    sleep 1
  else
    _msg "ERROR: This script should be run as a root user"
    _clean_pid_exit
  fi
}

#
# Set xterm.
_set_xterm() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _set_xterm"
  fi
  if [ -e "/root/.bashrc" ]; then
    _XTERM_TEST=$(grep "export TERM" /root/.bashrc 2>&1)
    if [[ "${_XTERM_TEST}" =~ "export TERM" ]]; then
      sed -i "s/.*export TERM=.*//g" /root/.bashrc
      wait
    fi
  fi
}

#
# Kill nash-hotplug.
_kill_nash() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _kill_nash"
  fi
  _VM_TEST="$(uname -a)"
  if [[ "${_VM_TEST}" =~ "-beng" ]]; then
    _DO_NOTHING=YES
  else
    _NASH_TEST=$(grep nash-hotplug /etc/rc.local 2>&1)
    if [[ ! "${_NASH_TEST}" =~ "nash-hotplug" ]]; then
      cp -af /etc/rc.local /etc/rc.local.bak.${_NOW}
      sed -i "s/exit 0//g" /etc/rc.local &> /dev/null
      wait
      echo "killall -9 nash-hotplug" >> /etc/rc.local
      echo "exit 0" >> /etc/rc.local
      killall -9 nash-hotplug &> /dev/null
    fi
  fi
}

#
# Cleanup for Postfix.
_fix_postfix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_postfix"
  fi
  if [ "${_STATUS}" = "INIT" ]; then
    _mrun "apt-get remove exim4 -y --purge --auto-remove -qq"
    _mrun "apt-get remove exim4-base -y --purge --auto-remove -qq"
    _mrun "apt-get remove exim4-config -y --purge --auto-remove -qq"
    _mrun "apt-get remove sendmail -y --purge --auto-remove -qq"
    _mrun "apt-get remove sendmail-base -y --purge --auto-remove -qq"
    _mrun "apt-get remove sendmail-bin -y --purge --auto-remove -qq"
    _mrun "apt-get remove sendmail-cf -y --purge --auto-remove -qq"
    rm -f /etc/aliases
    rm -rf /etc/mail
    killall -9 sendmail &> /dev/null
  else
    _POSTFIX_TEST=$(grep "fatal: open lock file" /var/log/mail.log 2>&1)
    if [[ "${_POSTFIX_TEST}" =~ "fatal: open lock file" ]]; then
      _mrun "dpkg --configure --force-all -a"
      _apt_clean_update
      _mrun "apt-get remove postfix -y -qq"
      echo > /var/log/mail.log
    fi
  fi
  if [ ! -e "/etc/aliases" ]; then
    echo "postmaster:    root" > /etc/aliases
    newaliases &> /dev/null
  fi
}

#
# Fix FTPS PAM where required.
_fix_ftps_pam() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_ftps_pam"
  fi
  if [ ! -e "/etc/ftpusers" ]; then
    cp -af ${_locCnf}/ftpd/ftpusers /etc/ftpusers
  fi
  sed -i "s/pam_stack.so/pam_unix.so/g" /etc/pam.d/pure-ftpd &> /dev/null
  wait
  sed -i "s/ service=system-auth//g"    /etc/pam.d/pure-ftpd &> /dev/null
  wait
  # The deny-list/shell/nologin rules verify no credential, so a policy
  # whose auth stack lost its pam_unix rule would accept any password
  # once PAM auth is selected. Heal it here, because the seds can only
  # rename. Appending is enough: PAM keeps per-type order. Only a file
  # carrying our own deny-list rule is touched, so a site policy built
  # around a different auth module is left alone.
  local _PAM_FTP_LIST_TEST=
  local _PAM_FTP_AUTH_TEST=
  if [ -e "/etc/pam.d/pure-ftpd" ]; then
    _PAM_FTP_LIST_TEST=$(grep "pam_listfile" /etc/pam.d/pure-ftpd 2>&1)
    _PAM_FTP_AUTH_TEST=$(grep -E "^[[:space:]]*auth[[:space:]]+.*pam_unix" \
      /etc/pam.d/pure-ftpd 2>&1)
    if [[ "${_PAM_FTP_LIST_TEST}" =~ "/etc/ftpusers" ]] \
      && [[ ! "${_PAM_FTP_AUTH_TEST}" =~ "pam_unix" ]]; then
      echo "auth       required     pam_unix.so" >> /etc/pam.d/pure-ftpd
      _msg "NOTE: Missing auth rule restored in the FTPS PAM policy"
    fi
  fi
}

#
# Fix FTPS and SFTP access on modern systems.
_sftp_ftps_modern_fix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sftp_ftps_modern_fix"
  fi
  _LSHELL_PATH_TEST=$(grep "/usr/bin/lshell" /etc/shells 2>&1)
  if [[ ! "${_LSHELL_PATH_TEST}" =~ "/usr/bin/lshell" ]]; then
    echo "/usr/bin/lshell" >> /etc/shells
  fi
  # The -ok- marker stands for a build found in /usr/bin; the markers
  # without it were written whether the build got there or not.
  if [ ! -e "${_pthLog}/mss-build-ok-${_MSS_VRN}-${_xSrl}-${_X_VERSION}.log" ] \
    || [ ! -e "/etc/ssh/sftp_config" ] \
    || [ ! -e "/usr/bin/mysecureshell" ]; then
    if [ "${_MSS_BUILD}" != "YES" ]; then
      local _mss_bin
      _msg "INFO: Installing MySecureShell ${_MSS_VRN}..."
      cd /var/opt
      rm -rf mysecureshell*
      _get_dev_src "mysecureshell-${_MSS_VRN}.tar.gz"
      cd /var/opt/mysecureshell
      # The paths are named because newer sources default to /usr/local
      # (and older ones, given a prefix, move /etc under it), while the
      # accounts' login shell and every binary path used here is under
      # /usr/bin. The dialect is named because a configure that picks C23
      # where the compiler offers it gets a build that stops on the
      # sources' old-style declarations.
      _mrun "bash ./configure --prefix=/usr --sysconfdir=/etc CFLAGS='-g -O2 -std=gnu11'"
      _mrun "make -j $(nproc) --quiet"
      # install.sh clears the screen, which complains when TERM is unset
      _mrun "TERM=dumb sh ./install.sh yesall"
      if cmp -s /var/opt/mysecureshell/mysecureshell /usr/bin/mysecureshell; then
        # install.sh leaves the shell 755, and a session without the setuid
        # bit cannot join the root-owned session table: set it now, as the
        # end of the pass does.
        chown root:root /usr/bin/mysecureshell
        chmod 4755 /usr/bin/mysecureshell
        # A build made without the prefix left its copies in /usr/local,
        # ahead of /usr in PATH, and its own line in /etc/shells.
        if [ -e "/usr/local/bin/mysecureshell" ]; then
          for _mss_bin in mysecureshell sftp-admin sftp-kill sftp-state \
            sftp-user sftp-verif sftp-who; do
            # never the file a /usr/bin name resolves to
            if [ ! "/usr/bin/${_mss_bin}" -ef "/usr/local/bin/${_mss_bin}" ]; then
              rm -f "/usr/local/bin/${_mss_bin}"
            fi
            rm -f "/usr/local/share/man/man8/${_mss_bin}.8"
          done
          rm -f /usr/local/share/man/man8/MySecureShell.8
          sed -i "\|^/usr/local/bin/mysecureshell$|d" /etc/shells
        fi
        # Older sources, configured without a prefix, put their pages in
        # /share/man; this build puts them in /usr/share/man.
        if [ -d "/share/man/man8" ]; then
          for _mss_bin in sftp-admin sftp-kill sftp-state sftp-user \
            sftp-verif sftp-who; do
            rm -f "/share/man/man8/${_mss_bin}.8"
          done
          rmdir /share/man/man8 /share/man /share &> /dev/null
        fi
        touch ${_pthLog}/mss-build-ok-${_MSS_VRN}-${_xSrl}-${_X_VERSION}.log
      else
        _msg "OOPS: MySecureShell ${_MSS_VRN} build did not reach /usr/bin/mysecureshell"
      fi
      cp -af ${_locCnf}/var/sftp_config /etc/ssh/sftp_config
      _mrun "service ssh restart"
      _MSS_BUILD=YES
    fi
  fi
  if [ -e "/usr/bin/mysecureshell" ] && [ -e "/etc/ssh/sftp_config" ]; then
    _MSS_TEST=$(grep "lshell" /etc/passwd 2>&1)
    if [[ "${_MSS_TEST}" =~ "lshell" ]]; then
      sed -i "s/usr\/.*\/lshell/usr\/bin\/mysecureshell/g" /etc/passwd &> /dev/null
      wait
    fi
    _MSS_TEST=$(grep "MySecureShell" /etc/passwd 2>&1)
    if [[ "${_MSS_TEST}" =~ "MySecureShell" ]]; then
      sed -i "s/usr\/.*\/MySecureShell/usr\/bin\/mysecureshell/g" /etc/passwd &> /dev/null
      wait
    fi
  fi
  _MSS_PATH_TEST=$(grep "/usr/bin/mysecureshell" /etc/shells 2>&1)
  if [[ "${_MSS_PATH_TEST}" =~ "/usr/bin/mysecureshell" ]]; then
    _DO_NOTHING=YES
  else
    echo "/usr/bin/mysecureshell" >> /etc/shells
  fi
  if [ ! -e "${_pthLog}/fixed-sftp-idle.log" ]; then
    sed -i "s/IdleTimeOut.*/IdleTimeOut            15m/g" /etc/ssh/sftp_config &> /dev/null
    _mrun "service ssh restart"
    touch ${_pthLog}/fixed-sftp-idle.log
  fi
}

#
# Disable Old Purge Cruft Machine.
_disable_old_purge_cruft_machine() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _disable_old_purge_cruft_machine"
  fi
  _if_hosted_sys
  if [ "${_hostedSys}" = "YES" ]; then
    sed -i "s/.*purge_cruft.*//g" /etc/crontab &> /dev/null
    wait
    sed -i "/^$/d" /etc/crontab &> /dev/null
    wait
  fi
}

#
# /data/conf is root's, but a run of an earlier release handed it to the
# account an Octopus run upgraded (and one that stopped early left it so), so
# any name in it (or in its global/, arch/ and patches/) can still be a link
# or a FIFO that account put there. Files are put there only inside the real
# directory, through these.
#
# The file $1 put as ./$2 in the current (pinned) directory as cp -a put
# it (the same bytes, owner, mode and times): copied to a fresh name after
# removing whatever is there (cp -a sets the attributes on the file it
# created), then renamed over the name, never written through a link.
_sys_conf_cp_here() {
  local _t="./.${2}.put.$$.${RANDOM}"
  if cp -afT --remove-destination -- "${1}" "${_t}" \
    && mv -f -T -- "${_t}" "./${2}"; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# ./$1 in the current (pinned) directory edited by the sed script $2 as sed
# -i edited it (the owner and mode it has), only while it is a regular file
# under 1 MiB: read never through a link or into a FIFO (_acct_read_here),
# put under a fresh name through one handle (_ACCT_PUT_MODE_PL,
# helper.sh.inc) and renamed over the name.
_sys_conf_sed_here() {
  local _t="./.${1}.put.$$.${RANDOM}" _st _o _m _sz
  _st="$(stat -c '%u:%g %a %s %F' -- "./${1}" 2> /dev/null)" || return 1
  case "${_st}" in
    *" regular file"|*" regular empty file") ;;
    *) return 1 ;;
  esac
  read -r _o _m _sz _ <<< "${_st}"
  [[ "${_o}" =~ ^[0-9]+:[0-9]+$ && "${_m}" =~ ^[0-7]+$ ]] || return 1
  [ "${_sz}" -lt 1048576 ] || return 1
  rm -f -- "${_t}"
  if ( set -o pipefail
    _acct_read_here "${1}" | sed "${2}" \
      | perl -e "${_ACCT_PUT_MODE_PL}" "${_t}" "${_o%%:*}" "${_o#*:}" \
        "${_m}" ) && mv -f -T -- "${_t}" "./${1}"; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# ./$1 in the current (pinned) directory made an empty file, as touch made
# a missing one (root's, 0644): put under a fresh name through one handle
# (_ACCT_PUT_PL, helper.sh.inc) and renamed over the name.
_sys_conf_touch_here() {
  local _t="./.${1}.put.$$.${RANDOM}"
  rm -f -- "${_t}"
  if perl -e "${_ACCT_PUT_PL}" "${_t}" -1 -1 644 < /dev/null \
    && mv -f -T -- "${_t}" "./${1}"; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# The old include copies of the current (pinned) global/ moved into the
# arch/ beside it (the glob expands here).
_sys_conf_pre_here() {
  mv -f ./*inc-pre* ../arch/ &> /dev/null
  return 0
}
# /data/conf (the current, pinned directory): arch/log made where missing
# and set 0755, and the old global include copies moved into arch/, each
# directory used only as the real one (a link at arch, log or global is
# never followed).
_sys_conf_arch_here() {
  mkdir -p ./arch
  _acct_in_real_dir ./arch mkdir -p ./log
  _acct_in_real_dir ./arch _acct_in_real_dir ./log chmod 0755 . || return 0
  mv -f ./global.inc-pre* ./arch/ &> /dev/null
  [ -d ./global ] && [ ! -L ./global ] \
    && _acct_in_real_dir ./global _sys_conf_pre_here
  mv -f ./global.inc-before* ./arch/ &> /dev/null
  mv -f ./global.inc-missing* ./arch/ &> /dev/null
  return 0
}
# Every name directly in the current (pinned) directory removed, as rm -f
# dir/* removed them (the glob expands here).
_sys_conf_rm_all_here() {
  rm -f -- ./*
}

#
# Update BOA INI templates.
_boa_ini_tpl_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _boa_ini_tpl_update"
  fi
  mkdir -p /data/conf
  if [ -e "${_locCnf}/ini/default.boa_platform_control.ini" ]; then
    _acct_in_real_dir /data/conf _sys_conf_cp_here \
      "${_locCnf}/ini/default.boa_platform_control.ini" default.boa_platform_control.ini
    rm -f /var/xdrago/conf/default.boa_platform_control.ini
  fi
  if [ -e "${_locCnf}/ini/default.boa_site_control.ini" ]; then
    _acct_in_real_dir /data/conf _sys_conf_cp_here \
      "${_locCnf}/ini/default.boa_site_control.ini" default.boa_site_control.ini
    rm -f /var/xdrago/conf/default.boa_site_control.ini
  fi
}

#
# Update MC Panels INI.
_mc_panels_ini_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _mc_panels_ini_update"
  fi
  if [ -d "/root/.config/mc" ]; then
    _SORT_ORDER_TEST=EMPTY
    if [ -f "/root/.config/mc/panels.ini" ]; then
      _SORT_ORDER_TEST="$(grep sort_order /root/.config/mc/panels.ini)"
    fi
    if [ ! -f "/root/.config/mc/panels.ini" ] \
      || [[ ! "${_SORT_ORDER_TEST}" =~ "sort_order" ]]; then
      if [ -e "${_locCnf}/ini/panels.ini" ]; then
        cat ${_locCnf}/ini/panels.ini >> /root/.config/mc/panels.ini
      fi
    fi
  fi
}

#
# Update global.inc Config.
_global_inc_conf_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _global_inc_conf_update"
  fi
  _GL_D=/data/conf/global
  [ ! -d "${_GL_D}" ] && mkdir -p ${_GL_D}
  ### Every include is put inside the real global/ (_sys_conf_cp_here), so
  ### none when global/ is not a real directory: the dispatcher below never
  ### lands without the chain.
  if ! _acct_in_real_dir "${_GL_D}" true; then
    _msg "OOPS: ${_GL_D} is not a real directory, the global include set was not deployed"
    return 1
  fi
  # 12 first: provision's Drupal 12 settings template includes global-12.inc
  # directly, and a site whose partial is missing would run with no BOA
  # globals at all, which a plain page load does not show
  _DR_V="12 11 10 9 8 7 6"
  for e in ${_DR_V}; do
    if [ -e "${_GL_D}/global-${e}.inc" ]; then
      _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here "./global-${e}.inc" \
        "global-${e}.inc-pre-${_xSrl}-${_X_VERSION}-${_NOW}" &> /dev/null
    fi
    _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
      "${_locCnf}/global/global-${e}.inc" "global-${e}.inc"
  done
  ### The shared INI parse lands BEFORE global-main.inc, which includes it:
  ### a main without the parse would run every site on the INI defaults.
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-ini-parse.inc" global-ini-parse.inc
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-main.inc" global-main.inc
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-ini.inc" global-ini.inc
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-mode.inc" global-mode.inc
  ### The Drush lock stand-in: the Drupal 8+ chain heads include it after
  ### global-mode.
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-drush-lock.inc" global-drush-lock.inc
  ### The login/admin lock query-string gate: the per-core and Backdrop chain
  ### heads include it after global-mode, so it ships with the chain.
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-ua-qlock.inc" global-ua-qlock.inc
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-settings.inc" global-settings.inc
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-front-end.inc" global-front-end.inc
  if [ ! -z "${_SPEED_VALID_MAX}" ]; then
    _acct_in_real_dir "${_GL_D}" _sys_conf_sed_here global-front-end.inc \
      "s/3600/${_SPEED_VALID_MAX}/g" &> /dev/null
  fi
  ### The outage-window cache classes land before the Valkey includes that
  ### name them (those check each file is readable before using it).
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-window-d8.php" global-window-d8.php
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-window-d8.services.yml" global-window-d8.services.yml
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-window-d7.inc" global-window-d7.inc
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-window-bd.inc" global-window-bd.inc
  ### The container cache guard lands before the Valkey include that names
  ### it (which checks the file is readable first).
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-container-d8.php" global-container-d8.php
  ### PHP 5.6's client for an account's own Valkey login, which the Valkey
  ### includes load only when they find it readable.
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-valkey-client.inc" global-valkey-client.inc
  ### The chained backend for a process without APCu lands before the Valkey
  ### include that lists it (which checks the file is readable first).
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-chained-d8.services.yml" global-chained-d8.services.yml
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-if-valkey.inc" global-if-valkey.inc
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-valkey.inc" global-valkey.inc
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-newrelic.inc" global-newrelic.inc
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-extra.inc" global-extra.inc
  ### The Backdrop chain: its Valkey wiring partial first, then the chain
  ### head that includes it together with the shared partials above. The
  ### Backdrop settings tpl includes the head only when present, so it ships
  ### inert; it blocks requests, so keep the previous copy like the per-core
  ### chain does.
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-bd-valkey.inc" global-bd-valkey.inc
  if [ -e "${_GL_D}/global-bd.inc" ]; then
    _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here ./global-bd.inc \
      "global-bd.inc-pre-${_xSrl}-${_X_VERSION}-${_NOW}" &> /dev/null
  fi
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-bd.inc" global-bd.inc
  ### The migration gate for Grav and Textpattern sites lands first.
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-http-off.php" global-http-off.php
  ### Grav's setup file: a Grav vhost names it in GRAV_SETUP_PATH while nginx
  ### finds it, so web requests create group-writable folders.
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-grav-setup.php" global-grav-setup.php
  ### The setup file a Grav vhost names once it leaves the gate to PHP: the
  ### gate, then the setup file above, so it lands after both.
  _acct_in_real_dir "${_GL_D}" _sys_conf_cp_here \
    "${_locCnf}/global/global-grav-gate.php" global-grav-gate.php
  ### The legacy-path dispatcher is deployed LAST: it only hands off to the
  ### per-core chain above, so it must never land without the chain present.
  _acct_in_real_dir /data/conf _sys_conf_cp_here ./global.inc \
    "global.inc-pre-${_xSrl}-${_X_VERSION}-${_NOW}" &> /dev/null
  _acct_in_real_dir /data/conf _sys_conf_cp_here \
    "${_locCnf}/global/global.inc" global.inc
  ### The Redis server is retired and no chain head above names its includes:
  ### the copies an earlier release left in the real global/ go (a link or a
  ### directory at either name too, never followed).
  _acct_in_real_dir "${_GL_D}" rm -rf -- ./global-redis.inc ./global-if-redis.inc
}

#
# Fix this on upgrade.
_fix_on_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_on_upgrade"
  fi
  sed -i "s/^TLS.*/TLS 2/g" /usr/local/etc/pure-ftpd.conf &> /dev/null
  cp -af ${_locCnf}/var/clean-boa-env /etc/init.d/clean-boa-env
  chmod 755 /etc/init.d/clean-boa-env &> /dev/null
  _mrun "update-rc.d clean-boa-env defaults"
  _kill_nash
  _sftp_ftps_modern_fix
  _fix_ftps_pam
  _disable_old_purge_cruft_machine
  _php_config_check_update
  _nginx_conf_update
  _global_inc_conf_update
  if [ -e "/etc/init.d/valkey-server" ]; then
    _valkey_password_update
  fi
}

#
# Map usable RAM to the PHP and SQL-buffer memory budget.
# Pure function of ${_USE} (usable RAM in MB, already reduced by _RESERVED_RAM
# and quartered in _tune_memory_limits), platform-independent: the same RAM
# yields the same budget on every host family, and each tier roughly doubles.
# The 16384 tier corresponds to roughly 85 GB of installed RAM. Sets the PHP
# limits (_USE_PHP/_USE_OPC/_USE_CLI) and the matching Percona buffer sizes
# (_QCE_SQL/_RND_SQL/_JBF_SQL, and _LBF_SQL for innodb_log_buffer_size, 256M
# only from the 8192 tier up: it is allocated in full at start on every box);
# platform-specific caps are applied by the caller. Below the 512 tier each
# PHP budget is _USE itself, never less than 256.
# NB _QCE_SQL is a dead output: every tier still computes it, nothing consumes
# it since the query-cache era ended. Kept inert on purpose.
_php_budget_for_ram() {
  local _use_low
  if [ "${_USE}" -ge 16384 ]; then
    _USE_PHP=8192
    _USE_OPC=8192
    _USE_CLI=16384
    _QCE_SQL=256M
    _RND_SQL=32M
    _JBF_SQL=16M
    _LBF_SQL=256M
  elif [ "${_USE}" -ge 8192 ]; then
    _USE_PHP=4096
    _USE_OPC=4096
    _USE_CLI=8192
    _QCE_SQL=128M
    _RND_SQL=16M
    _JBF_SQL=8M
    _LBF_SQL=256M
  elif [ "${_USE}" -ge 2048 ]; then
    _USE_PHP=2048
    _USE_OPC=2048
    _USE_CLI=4096
    _QCE_SQL=64M
    _RND_SQL=8M
    _JBF_SQL=4M
    _LBF_SQL=64M
  elif [ "${_USE}" -ge 512 ]; then
    _USE_PHP=1024
    _USE_OPC=1024
    _USE_CLI=2048
    _QCE_SQL=64M
    _RND_SQL=8M
    _JBF_SQL=4M
    _LBF_SQL=64M
  else
    # Never below 256: the opcache share holds the interned strings buffer
    # (128 MB from PHP 8.1, see _fix_php_ini_opcache) with room for the
    # scripts; a negative or too small size stops PHP-FPM at its start.
    _use_low="${_USE}"
    if [ "${_use_low}" -lt 256 ]; then
      _use_low=256
    fi
    _USE_PHP="${_use_low}"
    _USE_OPC="${_use_low}"
    _USE_CLI="${_use_low}"
    _QCE_SQL=32M
    _RND_SQL=1M
    _JBF_SQL=1M
    _LBF_SQL=64M
  fi
}

#
# Validate a single pin override: a plain integer within [min, max].
# Anything else -- empty, unit suffixes like 32G, negatives, out of
# range -- is rejected fail-closed so the derived value stays. Never
# strip characters: 32G silently becoming 32 would be a 1024x error.
_sql_pin_valid() {
  local _pin_value="${1}"
  local _pin_min="${2}"
  local _pin_max="${3}"
  if [[ ! "${_pin_value}" =~ ^[0-9]+$ ]]; then
    return 1
  fi
  if [ "${_pin_value}" -lt "${_pin_min}" ] \
    || [ "${_pin_value}" -gt "${_pin_max}" ]; then
    return 1
  fi
  return 0
}

#
# Derive the SQL budget from what the box actually hosts, not from RAM
# alone. Three corrections over the historical fractions, each bounded:
# - The InnoDB buffer pool grows toward the measured datadir size (the
#   upper bound of the working set) under a tiered ceiling: never below
#   the historical _RAM/8 floor, never above 2/5 (>=32G), 1/3 (>=8G) or
#   1/4 (smaller) of usable RAM, and never on the memory-fragile VZ/VS
#   families, which keep the historical behaviour. Snapped to 512M
#   steps so run-to-run datadir drift does not churn my.cnf.
# - tmp_table_size / max_heap_table_size stop granting the whole SQL
#   budget PER SESSION: clamp(_RAM/64, 32..256) MB.
# - key_buffer_size drops to 64M when no user-schema MyISAM table
#   exists (the 1024M template constant predates the all-InnoDB
#   fleet); any detection failure keeps the historical value.
# All three targets are in the my.cnf restart-suppressor ignore list,
# so corrected values are written at upgrade time and take effect at
# each box's next natural database restart -- no fleet restart wave.
_sql_budget_derive() {
  local _DATADIR_MB _POOL_CEILING _POOL_FROM_DATA _MYI_TEST _MYI_RC _MYI_DIRS
  _USE_POOL_SQL="${_USE_SQL}"
  _KEY_BUFFER_DEFAULT=""
  if [ "${_VMFAMILY}" != "VZ" ] && [ "${_VMFAMILY}" != "VS" ]; then
    # Measure table data only: redo/undo/ibtmp1/binlogs are not working
    # set (ibtmp1 is unbounded autoextend and only shrinks on restart,
    # so counting it would let one heavy query inflate the pool, and the
    # tmp_table cut below would feed that loop). The trailing slash
    # follows a symlinked datadir. A successful measurement is cached so
    # a later timed-out run can never shrink a pool already derived.
    _DATADIR_MB=$(timeout 30 nice -n19 du -sm \
      --exclude='ibdata*' --exclude='ib_logfile*' --exclude='ibtmp*' \
      --exclude='#innodb_redo' --exclude='#innodb_temp' --exclude='undo_*' \
      --exclude='binlog.*' --exclude='mysql-bin.*' --exclude='*.log' \
      /var/lib/mysql/ 2>/dev/null | cut -f1)
    _DATADIR_MB="${_DATADIR_MB//[^0-9]/}"
    if [ -n "${_DATADIR_MB}" ] && [ "${_DATADIR_MB}" -gt 0 ]; then
      echo "${_DATADIR_MB}" 2>/dev/null > /var/log/boa/.my.datadir_mb.txt || true
    elif [ -e "/var/log/boa/.my.datadir_mb.txt" ]; then
      _DATADIR_MB=$(cat /var/log/boa/.my.datadir_mb.txt 2>/dev/null)
      _DATADIR_MB="${_DATADIR_MB//[^0-9]/}"
    fi
    if [ -n "${_DATADIR_MB}" ] && [ "${_DATADIR_MB}" -gt 0 ]; then
      # Tiered ceilings leave the co-resident grants this same function
      # hands out (valkey _RAM/3, solr _RAM/6, web/PHP headroom) intact:
      # 3/8 on big boxes, 3/10 mid, 1/4 small.
      if [ "${_RAM}" -ge 32768 ]; then
        _POOL_CEILING=$(( _RAM * 3 / 8 ))
      elif [ "${_RAM}" -ge 8192 ]; then
        _POOL_CEILING=$(( _RAM * 3 / 10 ))
      else
        _POOL_CEILING=$(( _RAM / 4 ))
      fi
      _POOL_FROM_DATA=$(( _DATADIR_MB * 11 / 10 ))
      if [ "${_POOL_FROM_DATA}" -gt "${_POOL_CEILING}" ]; then
        _POOL_FROM_DATA="${_POOL_CEILING}"
      fi
      # Snap to 1024M: the template pins innodb_buffer_pool_instances=8
      # with the default 128M chunk, so the server rounds anything finer
      # UP past the ceiling on its own.
      _POOL_FROM_DATA=$(( _POOL_FROM_DATA / 1024 * 1024 ))
      if [ "${_POOL_FROM_DATA}" -gt "${_USE_SQL}" ]; then
        _USE_POOL_SQL="${_POOL_FROM_DATA}"
      fi
    fi
  fi
  _TMP_MB_SQL=$(( _RAM / 64 ))
  if [ "${_TMP_MB_SQL}" -lt 32 ]; then
    _TMP_MB_SQL=32
  elif [ "${_TMP_MB_SQL}" -gt 256 ]; then
    _TMP_MB_SQL=256
  fi
  _TMP_SQL="${_TMP_MB_SQL}M"
  # -H follows a symlinked datadir; the depth-1 probe demands positive
  # evidence the tree was actually walked, so "scanned nothing at all"
  # can never read as "proved no user MyISAM".
  _MYI_DIRS=$(timeout 5 find -H /var/lib/mysql -mindepth 1 -maxdepth 1 -type d -print -quit 2>/dev/null)
  _MYI_RC=$?
  if [ "${_MYI_RC}" -eq 0 ] && [ -n "${_MYI_DIRS}" ]; then
    _MYI_TEST=$(timeout 15 find -H /var/lib/mysql -mindepth 2 -maxdepth 2 -name "*.MYI" \
      -not -path "*/mysql/*" -print -quit 2>/dev/null)
    _MYI_RC=$?
    if [ "${_MYI_RC}" -eq 0 ] && [ -z "${_MYI_TEST}" ]; then
      _KEY_BUFFER_DEFAULT=64
    fi
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _DATADIR_MB is ${_DATADIR_MB}"
    _msg "TUNE: _USE_POOL_SQL is ${_USE_POOL_SQL}"
    _msg "TUNE: _TMP_SQL is ${_TMP_SQL}"
    _msg "TUNE: _KEY_BUFFER_DEFAULT is ${_KEY_BUFFER_DEFAULT}"
  fi
}

#
# Apply operator per-knob pins on top of the derived model. All pins
# default to unset: with none set every downstream value is identical
# to the derived output. Values are absolute megabytes, except
# _SQL_MAX_CONNECTIONS_FORCE which is a plain count. Memory pins are
# clamped against installed RAM so a stale pin on a resized guest
# fails closed to the derived value instead of over-committing.
#
# Derive the Valkey maxmemory ceiling. Factored out of
# _tune_memory_limits so the Tier-2 harness can drive it directly, the
# same way sql-budget-harness drives _sql_budget_derive. Outputs are
# global by contract: _MAX_MEM_VALKEY (the decided ceiling in MB),
# _VK_MEASURED (YES when a measured/demand rung decided), _VK_PSW and
# _VK_LIVE_USED_MB (consumed by the conf-write/live-apply site).
_valkey_ceiling_derive() {
  _MAX_MEM_VALKEY=$(( _RAM / 3 ))
  # The Valkey ceiling, in preference order: a pin wins outright;
  # else the HIT-RATE policy below sizes from sqlprobe's demand window
  # (/var/log/boa/.valkey.demand.txt) — occupancy of a long-TTL cache is
  # "space granted so far", not need, so peak-based sizing ratchets to
  # _RAM/3 on every busy box while hit/miss/eviction behaviour does not;
  # else the legacy measured guard (peak x4, floored _RAM/16 and 512M,
  # only ever below _RAM/3); else the historical _RAM/3. Any read or
  # parse failure falls through to the next rung, and a box with no
  # valkey.conf yet keeps _RAM/3 unconditionally.
  _VK_PSW=""
  _VK_MEASURED=""
  _VK_LIVE_USED_MB=""
  _VK_RUN_MB=""
  if [ -e "/etc/valkey/valkey.conf" ] && [ -z "${_VALKEY_MAXMEM_PIN}" ]; then
    _VK_PSW=$(grep -m1 "^user default on >" /etc/valkey/valkey.conf 2>/dev/null \
      | sed "s/.*>//; s/ .*//")
    _VK_USED=""
    _VK_PEAK=""
    _VK_UPTM=""
    _VK_BASE_MB=""
    if [ -n "${_VK_PSW}" ]; then
      _VK_INFO=$(REDISCLI_AUTH="${_VK_PSW}" timeout 5 valkey-cli --no-auth-warning INFO 2>/dev/null)
      if [ -z "${_VK_INFO}" ] && [ -S "/run/valkey/valkey.sock" ]; then
        _VK_INFO=$(REDISCLI_AUTH="${_VK_PSW}" timeout 5 valkey-cli -s /run/valkey/valkey.sock --no-auth-warning INFO 2>/dev/null)
      fi
      _VK_USED=$(echo "${_VK_INFO}" | grep "^used_memory:" | cut -d: -f2 | tr -d "[:space:]\r")
      _VK_USED="${_VK_USED//[^0-9]/}"
      _VK_PEAK=$(echo "${_VK_INFO}" | grep "^used_memory_peak:" | cut -d: -f2 | tr -d "[:space:]\r")
      _VK_PEAK="${_VK_PEAK//[^0-9]/}"
      _VK_UPTM=$(echo "${_VK_INFO}" | grep "^uptime_in_seconds:" | cut -d: -f2 | tr -d "[:space:]\r")
      _VK_UPTM="${_VK_UPTM//[^0-9]/}"
      # Raw live occupancy and the RUNNING ceiling, captured BEFORE the
      # peak substitution below repurposes _VK_USED for the legacy rung.
      # Empty means UNKNOWN — the live-apply gate must then skip, never
      # treat unknown as zero.
      if [ -n "${_VK_USED}" ]; then
        _VK_LIVE_USED_MB=$(( _VK_USED / 1048576 ))
      fi
      _VK_RUN_MB=$(echo "${_VK_INFO}" | grep -m1 "^maxmemory:" | cut -d: -f2 | tr -d "[:space:]\r")
      _VK_RUN_MB="${_VK_RUN_MB//[^0-9]/}"
      if [ -n "${_VK_RUN_MB}" ]; then
        _VK_RUN_MB=$(( _VK_RUN_MB / 1048576 ))
      fi
      if [ -n "${_VK_PEAK}" ] && [ -n "${_VK_USED}" ] \
        && [ "${_VK_PEAK}" -gt "${_VK_USED}" ]; then
        _VK_USED="${_VK_PEAK}"
      fi
    fi
    # Hit-rate policy: a control loop that converges on the
    # smallest ceiling the workload's hit rate tolerates, instead of
    # tracking occupancy (which a long-TTL cache inflates to whatever it
    # is granted). Its integrator state lives in ITS OWN store,
    # /var/log/boa/.valkey.ceiling.txt ("v1 <ceiling_mb> <action_epoch>")
    # — never in valkey.conf, which BOA re-templates (maxmemory 88MB) on
    # reinstall paths earlier in the same run. Evidence comes from
    # sqlprobe's demand window; the loop moves ONE bounded step per
    # decision and RESETS the window whenever it acts, so the next step
    # is judged on post-action evidence only. volatile-lfu makes the
    # shrink direction safe (cold volatile keys evict first); the widen
    # direction reacts to real pain (evictions a material share of the
    # lookups, never a low hit rate alone). An immature-but-present
    # window HOLDS the converged ceiling rather than falling through to
    # the legacy peak-x4 rung —
    # falling through would re-widen and restart the ratchet this loop
    # exists to remove. Only a missing/garbled window or no usable state
    # reaches the legacy rungs below.
    _VK_DEMAND_OK=0
    if [ -r "/var/log/boa/.valkey.demand.txt" ] \
      && [ -z "$(find /var/log/boa/.valkey.demand.txt -mmin +11520 2>/dev/null)" ]; then
      read -r _dV _dTS _dN _dH _dM _dE _dP < /var/log/boa/.valkey.demand.txt
      if [ "${_dV}" = "v1" ]; then
        _dTS="${_dTS//[^0-9]/}"
        _dN="${_dN//[^0-9]/}"
        _dH="${_dH//[^0-9]/}"
        _dM="${_dM//[^0-9]/}"
        _dE="${_dE//[^0-9]/}"
        _dP="${_dP//[^0-9]/}"
        _VK_FLOOR=$(( _RAM / 16 ))
        if [ "${_VK_FLOOR}" -lt 512 ]; then
          _VK_FLOOR=512
        fi
        # Loop state: the ceiling store wins; first run seeds it from
        # valkey.conf, accepted only in the exact NNNMB form BOA itself
        # writes AND inside [floor..cap] — the template's 88MB and any
        # hand-set odd-unit value are rejected here, falling through to
        # the legacy rungs instead of being "stepped" from.
        _VK_CUR=""
        _VK_LAST_TS=0
        if [ -r "/var/log/boa/.valkey.ceiling.txt" ]; then
          read -r _cV _cMB _cTS < /var/log/boa/.valkey.ceiling.txt
          if [ "${_cV}" = "v1" ]; then
            _cMB="${_cMB//[^0-9]/}"
            _cTS="${_cTS//[^0-9]/}"
            if [ -n "${_cMB}" ] && [ "${_cMB}" -ge "${_VK_FLOOR}" ] \
              && [ "${_cMB}" -le "${_MAX_MEM_VALKEY}" ]; then
              _VK_CUR="${_cMB}"
              _VK_LAST_TS="${_cTS:-0}"
            fi
          fi
        fi
        if [ -z "${_VK_CUR}" ]; then
          _VK_CONF_MB=$(grep -m1 -E "^maxmemory [0-9]+MB$" /etc/valkey/valkey.conf 2>/dev/null \
            | cut -d" " -f2)
          _VK_CONF_MB="${_VK_CONF_MB//[^0-9]/}"
          if [ -n "${_VK_CONF_MB}" ] && [ "${_VK_CONF_MB}" -ge "${_VK_FLOOR}" ] \
            && [ "${_VK_CONF_MB}" -le "${_MAX_MEM_VALKEY}" ]; then
            _VK_CUR="${_VK_CONF_MB}"
          fi
        fi
        if [ -n "${_VK_CUR}" ] \
          && [ -n "${_dN}" ] && [ -n "${_dH}" ] && [ -n "${_dM}" ] \
          && [ -n "${_dE}" ] && [ -n "${_dP}" ]; then
          _VK_NOW=$(date +%s)
          _VK_NEW="${_VK_CUR}"
          _VK_ACT=""
          # Maturity: >=96 accumulated deltas over a >=24h span (96
          # samples alone is only ~8h at the 5-min cadence), or >=288
          # deltas, a full day at that cadence, whatever the span:
          # sqlprobe's 7-day decay halves the counters and re-anchors the
          # epoch to the decay sample, so a decayed window spans minutes
          # yet holds days of evidence, and a weekly pass due within a
          # day of the decay would otherwise hold every week. Immature or
          # freshly reset -> HOLD. A step is also HELD when the previous
          # one is younger than an hour (_tune_memory_limits runs twice
          # on SQL-upgrade runs and the window cannot change between the
          # two calls), and when the RUNNING instance still enforces a
          # visibly higher ceiling than the store (a prior shrink that
          # never applied live — stepping again would compound into one
          # large drop at the next restart).
          if [ "${_dN}" -ge 96 ] && [ "${_dP}" -gt 0 ] \
            && [ -n "${_dTS}" ] && [ "${_dTS}" -gt 0 ] \
            && { [ $(( _VK_NOW - _dTS )) -ge 86400 ] \
              || [ "${_dN}" -ge 288 ]; } \
            && [ $(( _VK_NOW - _VK_LAST_TS )) -ge 3600 ] \
            && { [ -z "${_VK_RUN_MB}" ] \
              || [ "${_VK_RUN_MB}" -le $(( _VK_CUR + 128 )) ]; }; then
            _VK_TRAFFIC=$(( _dH + _dM ))
            if [ "${_VK_TRAFFIC}" -lt 10000 ] \
              || { [ "${_dE}" -eq 0 ] && [ $(( _dP * 2 )) -lt "${_VK_CUR}" ]; }; then
              # Idle or over-granted: converge DOWN toward x1.5 of the
              # window's high-water OCCUPANCY in bounded steps; this
              # branch never widens (an idle cache is never granted more
              # than it already has).
              _VK_STEP=$(( _VK_CUR / 4 ))
              if [ "${_VK_STEP}" -lt 512 ]; then
                _VK_STEP=512
              fi
              _VK_NEW=$(( _VK_CUR - _VK_STEP ))
              if [ "${_VK_NEW}" -lt $(( _dP * 3 / 2 )) ]; then
                _VK_NEW=$(( _dP * 3 / 2 ))
              fi
              if [ "${_VK_NEW}" -gt "${_VK_CUR}" ]; then
                _VK_NEW="${_VK_CUR}"
              fi
            elif [ $(( _dH * 100 )) -ge $(( _VK_TRAFFIC * 90 )) ] \
              || [ $(( _dE * 100 )) -lt "${_VK_TRAFFIC}" ]; then
              # Healthy hit rate (>=90%), or evictions under 1% of the
              # window's lookups, on post-action evidence: one bounded
              # step down. A miss more room could have saved needs an
              # earlier eviction of that key, so evictions bound what any
              # larger ceiling can add to the hit rate; the rest of the
              # misses belong to the workload (on Drupal 8+ they include
              # every lookup of a cache tag never invalidated). LFU
              # shedding cold keys while that bound stays small is the
              # squeeze working, not pain.
              _VK_STEP=$(( _VK_CUR / 8 ))
              if [ "${_VK_STEP}" -lt 256 ]; then
                _VK_STEP=256
              fi
              _VK_NEW=$(( _VK_CUR - _VK_STEP ))
            elif [ $(( _dE * 50 )) -ge "${_VK_TRAFFIC}" ]; then
              # Evictions at 2% of the lookups or more: capacity pain,
              # one bounded step up (never past _RAM/3).
              _VK_STEP=$(( _VK_CUR / 4 ))
              if [ "${_VK_STEP}" -lt 512 ]; then
                _VK_STEP=512
              fi
              _VK_NEW=$(( _VK_CUR + _VK_STEP ))
            fi
            # Evictions between 1% and 2% of the lookups: the band the
            # loop settles in — _VK_NEW stays at _VK_CUR.
            if [ "${_VK_NEW}" -lt "${_VK_FLOOR}" ]; then
              _VK_NEW="${_VK_FLOOR}"
            fi
            if [ "${_VK_NEW}" -gt "${_MAX_MEM_VALKEY}" ]; then
              _VK_NEW="${_MAX_MEM_VALKEY}"
            fi
            # 128M hysteresis: noise-sized moves are not actions.
            _VK_DIFF=$(( _VK_NEW - _VK_CUR ))
            if [ "${_VK_DIFF}" -lt 0 ]; then
              _VK_DIFF=$(( 0 - _VK_DIFF ))
            fi
            if [ "${_VK_DIFF}" -lt 128 ]; then
              _VK_NEW="${_VK_CUR}"
            else
              _VK_ACT=YES
            fi
          fi
          if [ "${_VK_ACT}" = "YES" ]; then
            # Record the action and reset the evidence window so the
            # next decision is made on data gathered under THIS ceiling.
            echo "v1 ${_VK_NEW} ${_VK_NOW}" 2>/dev/null \
              > /var/log/boa/.valkey.ceiling.txt || true
            echo "v1 ${_VK_NOW} 0 0 0 0 0" 2>/dev/null \
              > /var/log/boa/.valkey.demand.txt || true
          elif [ ! -e "/var/log/boa/.valkey.ceiling.txt" ]; then
            echo "v1 ${_VK_NEW} 0" 2>/dev/null \
              > /var/log/boa/.valkey.ceiling.txt || true
          fi
          _MAX_MEM_VALKEY="${_VK_NEW}"
          _VK_MEASURED=YES
          _VK_DEMAND_OK=1
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _VK_HITPCT=0
            if [ $(( _dH + _dM )) -gt 0 ]; then
              _VK_HITPCT=$(( _dH * 100 / ( _dH + _dM ) ))
            fi
            _msg "TUNE: valkey demand n=${_dN} hit=${_VK_HITPCT}% evicted=${_dE} peak=${_dP}M cur=${_VK_CUR}M new=${_MAX_MEM_VALKEY}M act=${_VK_ACT:-NO}"
          fi
        fi
      fi
    fi
    # A cache the upgrade itself just restarted (the per-run password
    # rotation bounces it before this runs) measures near-zero, so a
    # live sample is trusted only after an hour of uptime -- and then
    # cached, so runs that catch the cache freshly restarted reuse the
    # last trustworthy peak instead of re-widening to _RAM/3.
    if [ -n "${_VK_USED}" ] && [ "${_VK_USED}" -gt 0 ] \
      && [ -n "${_VK_UPTM}" ] && [ "${_VK_UPTM}" -ge 3600 ]; then
      _VK_BASE_MB=$(( _VK_USED / 1048576 ))
      if [ "${_VK_BASE_MB}" -lt 1 ]; then
        _VK_BASE_MB=1
      fi
      echo "${_VK_BASE_MB}" 2>/dev/null > /var/log/boa/.valkey.used_mb.txt || true
    elif [ -e "/var/log/boa/.valkey.used_mb.txt" ]; then
      _VK_BASE_MB=$(cat /var/log/boa/.valkey.used_mb.txt 2>/dev/null)
      _VK_BASE_MB="${_VK_BASE_MB//[^0-9]/}"
    fi
    if [ "${_VK_DEMAND_OK}" -eq 0 ] \
      && [ -n "${_VK_BASE_MB}" ] && [ "${_VK_BASE_MB}" -gt 0 ]; then
      _VK_CEIL=$(( _VK_BASE_MB * 4 ))
      if [ "${_VK_CEIL}" -lt $(( _RAM / 16 )) ]; then
        _VK_CEIL=$(( _RAM / 16 ))
      fi
      if [ "${_VK_CEIL}" -lt 512 ]; then
        _VK_CEIL=512
      fi
      if [ "${_VK_CEIL}" -lt "${_MAX_MEM_VALKEY}" ]; then
        _MAX_MEM_VALKEY="${_VK_CEIL}"
        _VK_MEASURED=YES
      fi
    fi
  fi
}

# A finalized proxy (/root/.proxy.cnf) keeps MySQL for its local control
# panels alone, and the plan under it is cut to a small one afterwards.
# mysqld touches about a tenth of its configured buffer pool as it starts,
# whatever data it holds, so a pool written from this box's RAM for the
# hosting it used to do, or pinned for it, gets mysqld killed for memory
# on the small plan before it answers. The pool stays at the floor on such
# a box, a pin included; xtrim finalize writes the same figure into my.cnf.
_SQL_POOL_PROXY_FLOOR=256
_sql_pool_proxy_floor() {
  if [ -e "/root/.proxy.cnf" ] \
    && [ -n "${_USE_POOL_SQL}" ] \
    && [ "${_USE_POOL_SQL}" -gt "${_SQL_POOL_PROXY_FLOOR}" ]; then
    if [ -n "${_SQL_BUFFER_POOL_FORCE}" ]; then
      _msg "NOTE: _SQL_BUFFER_POOL_FORCE=${_SQL_BUFFER_POOL_FORCE} is not used on a finalized proxy"
    fi
    _USE_POOL_SQL="${_SQL_POOL_PROXY_FLOOR}"
  fi
}

# _USE_POOL_SQL carries the buffer pool budget separately from
# _USE_SQL so a pool pin can never inflate the per-session
# tmp_table/max_heap budget, and the log file size keeps deriving
# from the unpinned base -- a pool pin alone stays restart-free.
_sql_pin_overrides() {
  local _RAW_RAM=$(( _RAM + _RESERVED_RAM ))
  # _USE_POOL_SQL arrives from _sql_budget_derive; fall back to the
  # plain derived value if this runs on any other path.
  if [ -z "${_USE_POOL_SQL:-}" ]; then
    _USE_POOL_SQL="${_USE_SQL}"
  fi
  _KEY_BUFFER_PIN=""
  _LOG_FILE_SIZE_PIN=""
  _VALKEY_MAXMEM_PIN=""
  _SOLR_HEAP_PIN=""
  if [ -n "${_SQL_BUFFER_POOL_FORCE}" ]; then
    if _sql_pin_valid "${_SQL_BUFFER_POOL_FORCE}" "64" "${_RAW_RAM}"; then
      _USE_POOL_SQL="${_SQL_BUFFER_POOL_FORCE}"
    else
      _msg "NOTE: Ignoring invalid _SQL_BUFFER_POOL_FORCE=${_SQL_BUFFER_POOL_FORCE}"
    fi
  fi
  _sql_pool_proxy_floor
  if [ -n "${_SQL_TMP_TABLE_FORCE}" ]; then
    if _sql_pin_valid "${_SQL_TMP_TABLE_FORCE}" "16" "${_RAW_RAM}"; then
      _TMP_SQL="${_SQL_TMP_TABLE_FORCE}M"
    else
      _msg "NOTE: Ignoring invalid _SQL_TMP_TABLE_FORCE=${_SQL_TMP_TABLE_FORCE}"
    fi
  fi
  if [ -n "${_SQL_KEY_BUFFER_FORCE}" ]; then
    if _sql_pin_valid "${_SQL_KEY_BUFFER_FORCE}" "8" "${_RAW_RAM}"; then
      _KEY_BUFFER_PIN="${_SQL_KEY_BUFFER_FORCE}"
    else
      _msg "NOTE: Ignoring invalid _SQL_KEY_BUFFER_FORCE=${_SQL_KEY_BUFFER_FORCE}"
    fi
  fi
  if [ -n "${_SQL_LOG_FILE_SIZE_FORCE}" ]; then
    if _sql_pin_valid "${_SQL_LOG_FILE_SIZE_FORCE}" "64" "8192"; then
      _LOG_FILE_SIZE_PIN="${_SQL_LOG_FILE_SIZE_FORCE}"
    else
      _msg "NOTE: Ignoring invalid _SQL_LOG_FILE_SIZE_FORCE=${_SQL_LOG_FILE_SIZE_FORCE}"
    fi
  fi
  if [ -n "${_SQL_MAX_CONNECTIONS_FORCE}" ]; then
    if _sql_pin_valid "${_SQL_MAX_CONNECTIONS_FORCE}" "10" "10000"; then
      _MXC_SQL="${_SQL_MAX_CONNECTIONS_FORCE}"
    else
      _msg "NOTE: Ignoring invalid _SQL_MAX_CONNECTIONS_FORCE=${_SQL_MAX_CONNECTIONS_FORCE}"
    fi
  fi
  if [ -n "${_VALKEY_MAXMEM_FORCE}" ]; then
    if _sql_pin_valid "${_VALKEY_MAXMEM_FORCE}" "64" "${_RAW_RAM}"; then
      _VALKEY_MAXMEM_PIN="${_VALKEY_MAXMEM_FORCE}"
    else
      _msg "NOTE: Ignoring invalid _VALKEY_MAXMEM_FORCE=${_VALKEY_MAXMEM_FORCE}"
    fi
  fi
  if [ -n "${_SOLR_HEAP_FORCE}" ]; then
    if _sql_pin_valid "${_SOLR_HEAP_FORCE}" "64" "${_RAW_RAM}"; then
      _SOLR_HEAP_PIN="${_SOLR_HEAP_FORCE}"
    else
      _msg "NOTE: Ignoring invalid _SOLR_HEAP_FORCE=${_SOLR_HEAP_FORCE}"
    fi
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _USE_POOL_SQL is ${_USE_POOL_SQL}"
    _msg "TUNE: _TMP_SQL is ${_TMP_SQL}"
    _msg "TUNE: _MXC_SQL is ${_MXC_SQL}"
  fi
}

#
# Tune memory limits for PHP, Nginx and Percona.
#
# Floor the PHP CLI memory budget. Pure function of _USE_CLI (the tier
# output), _RAM_TOTAL (installed RAM in MB) and _VMFAMILY; rewrites _USE_CLI
# in place, so the Tier-2 harness can drive it directly. The CLI budget
# (drush, Ægir backend tasks, cron) is one process per job, not a pool of
# workers, so the tier fall-through below _USE=512 starves it: a 4 GB guest
# with the default 2 GB reserve derived 466M, which no Drupal 11 distro
# install survives (a Varbase install peaks near 600 MB and dies after its
# last "module installed" line). Floor it at a quarter of the installed RAM,
# never above the 1024 the next tier hands out; the OpenVZ pin stays
# untouched and a failed RAM read leaves the derived value alone.
_php_cli_floor_derive() {
  local _cli_min
  [ "${_VMFAMILY}" = "VZ" ] && return 0
  [ "${_RAM_TOTAL:-0}" -ge 1 ] 2>/dev/null || return 0
  _cli_min=$(( _RAM_TOTAL / 4 ))
  if [ "${_cli_min}" -gt 1024 ]; then
    _cli_min=1024
  fi
  if [ "${_USE_CLI:-0}" -lt "${_cli_min}" ]; then
    _USE_CLI=${_cli_min}
  fi
}

#
# Decide the RAM the tuning sizes from. Pure function of _RAM_TOTAL (installed
# RAM in MB, as free reports it) and _RESERVED_RAM (the cnf value); sets _RAM
# (what BOA sizes from), _RESERVED_RAM (what it keeps back) and, when the set
# value is not used, _RESERVED_RAM_SET and _RESERVED_RAM_WHY, so the Tier-2
# harness can drive it directly. A set reserve is used while it leaves BOA a
# quarter of the RAM or 4096 MB (BOA's smallest supported server), whichever
# is less. One that leaves less, or is not a number of MB, is not used and the
# quarter rule of 0 applies: a reserve kept from a bigger plan drove every
# budget negative after a resize, the opcache size in every php.ini included,
# and no PHP-FPM version started.
_ram_reserve_derive() {
  local _ram_min
  _RESERVED_RAM_SET=
  _RESERVED_RAM_WHY=
  _RAM_TOTAL="${_RAM_TOTAL//[^0-9]/}"
  [ -z "${_RAM_TOTAL}" ] && _RAM_TOTAL=0
  _RAM_TOTAL=$(( 10#${_RAM_TOTAL} ))
  _RESERVED_RAM="${_RESERVED_RAM//[[:space:]]/}"
  if [[ "${_RESERVED_RAM}" =~ ^0*([0-9]{1,9})$ ]]; then
    _RESERVED_RAM=$(( 10#${BASH_REMATCH[1]} ))
  else
    if [ -n "${_RESERVED_RAM}" ]; then
      _RESERVED_RAM_SET="${_RESERVED_RAM}"
      _RESERVED_RAM_WHY="is not a number of MB"
    fi
    _RESERVED_RAM=0
  fi
  _ram_min=$(( _RAM_TOTAL / 4 ))
  if [ "${_ram_min}" -gt 4096 ]; then
    _ram_min=4096
  fi
  if [ "${_RESERVED_RAM}" -gt 0 ] \
    && [ "${_RAM_TOTAL}" -gt 0 ] \
    && [ $(( _RAM_TOTAL - _RESERVED_RAM )) -lt "${_ram_min}" ]; then
    _RESERVED_RAM_SET="${_RESERVED_RAM}"
    _RESERVED_RAM_WHY="leaves less than ${_ram_min} MB of this server's ${_RAM_TOTAL} MB"
    _RESERVED_RAM=0
  fi
  if [ "${_RESERVED_RAM}" -eq 0 ]; then
    _RESERVED_RAM=$(( _RAM_TOTAL / 4 ))
  fi
  _RAM=$(( _RAM_TOTAL - _RESERVED_RAM ))
  if [ "${_RAM}" -lt 0 ]; then
    _RAM=0
  fi
}

# What any valkey.conf needs for BOA, a custom one or one an older template
# wrote: room for database 8, the sites' shared one (the 7 and 8 templates,
# and the 9 one until 29 May 2026, had 8 databases, 0 to 7, so the sites'
# caches fell into database 0), and, on Valkey 8 and 9, a maxmemory-samples
# they accept (7 took any value; 8 and 9 refuse to start on any line above
# 64). Names in any case and values with or without quotes, as Valkey reads
# them. The new file is written beside the old one at mktemp's 0600 (it holds
# the default user's password), checked whole, given the old one's owner and
# mode and renamed over it, so a write that fails or is cut short leaves the
# old file as it was. Status 0 when it changed the file.
_valkey_conf_floor() {
  local _vCnf="/etc/valkey/valkey.conf"
  local _tmp _rc _cap=64
  [ -e "${_vCnf}" ] || return 1
  if [ "${_VALKEY_MAJOR_RELEASE}" = "7" ]; then
    _cap=0
  fi
  # one pass runs at a time: a copy left beside the conf is a killed pass's
  # (it holds the default user's password)
  rm -f -- "${_vCnf%/*}"/.floor.*
  _tmp="$(mktemp "${_vCnf%/*}/.floor.XXXXXX")" || return 1
  awk -v cap="${_cap}" '
    {
      _n = tolower($1)
      _v = $2
      gsub(/"/, "", _v)
      gsub("\047", "", _v)
      if (NF == 2 && _n == "databases" && _v ~ /^[0-9]+$/ && _v + 0 < 16) {
        print "databases 16"
        _chg = 1
        next
      }
      if (cap > 0 && NF == 2 && _n == "maxmemory-samples" &&
        _v ~ /^[0-9]+$/ && _v + 0 > cap) {
        print "maxmemory-samples " cap
        _chg = 1
        next
      }
      print
    }
    END { exit (_chg ? 0 : 1) }' "${_vCnf}" > "${_tmp}" 2> /dev/null
  _rc=$?
  if [ "${_rc}" = "1" ]; then
    rm -f -- "${_tmp}"
    return 1
  fi
  # one ended line out for each line in: a write cut short has fewer
  if [ "${_rc}" = "0" ] \
    && [ "$(( $(wc -l < "${_tmp}") ))" = "$(awk 'END { print NR }' "${_vCnf}")" ] \
    && chown --reference="${_vCnf}" -- "${_tmp}" \
    && chmod --reference="${_vCnf}" -- "${_tmp}" \
    && mv -f -- "${_tmp}" "${_vCnf}"; then
    return 0
  fi
  rm -f -- "${_tmp}"
  if [ "${_rc}" = "0" ]; then
    _msg "ALRT: ${_vCnf} needs databases 16 or maxmemory-samples 64 but could not be rewritten; it is left as it was"
  else
    # awk itself failed (a read or write error): what the file needs is unknown
    _msg "ALRT: ${_vCnf} could not be checked for databases 16 and maxmemory-samples 64 (awk status ${_rc}); it is left as it was"
  fi
  return 1
}

# maxmemory-policy volatile-lfu and save "" (no RDB snapshots) in
# /etc/valkey/valkey.conf, each line added when the file has none; status 0
# only when the file changed, so an edit that changes nothing never restarts
# Valkey. sed -i writes a new file and renames it over the old one.
_valkey_policy_nosave() {
  local _vCnf="/etc/valkey/valkey.conf"
  local _vSum
  [ -e "${_vCnf}" ] || return 1
  _vSum="$(md5sum < "${_vCnf}")"
  if ! grep -qE '^maxmemory-policy[[:space:]]*volatile-lfu' "${_vCnf}"; then
    sed -i -E "s/^maxmemory-policy([[:space:]].*)?$/maxmemory-policy volatile-lfu/" "${_vCnf}" &> /dev/null
    grep -qE '^maxmemory-policy[[:space:]]*volatile-lfu' "${_vCnf}" \
      || sed -i '$a maxmemory-policy volatile-lfu' "${_vCnf}" &> /dev/null
  fi
  if ! grep -qE '^[[:space:]]*save\b' "${_vCnf}"; then
    sed -i 's/^# save ""/save ""/' "${_vCnf}" &> /dev/null
  fi
  if ! grep -qE '^[[:space:]]*save\b' "${_vCnf}"; then
    sed -i -e '$a # Cache-only instance: disable persistence (no RDB snapshots)' \
      -e '$a save ""' "${_vCnf}" &> /dev/null
  fi
  [ "$(md5sum < "${_vCnf}")" != "${_vSum}" ]
}

_tune_memory_limits() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _tune_memory_limits"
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
  _MXC_SQL=$(( _L_PHP_FPM_WORKERS * 4 ))
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _L_PHP_FPM_WORKERS is ${_L_PHP_FPM_WORKERS}"
    _msg "TUNE: _PHP_FPM_TIMEOUT is ${_PHP_FPM_TIMEOUT}"
    _msg "TUNE: _MXC_SQL is ${_MXC_SQL}"
  fi

  _VM_TEST="$(uname -a)"
  if [ -e "/proc/bean_counters" ]; then
    _VMFAMILY="VZ"
  elif [ -e "/root/.tg.cnf" ]; then
    _VMFAMILY="TG"
  else
    _VMFAMILY="XEN"
  fi
  if [[ "${_VM_TEST}" =~ "-beng" ]]; then
    _VMFAMILY="VS"
  fi
  # Check if dmidecode is available
  if ! command -v dmidecode &> /dev/null; then
    _apt_clean_update
    _mrun "${_INITINS} dmidecode"
  fi
  # Check for Amazon EC2 in the system manufacturer field
  if dmidecode -s system-manufacturer 2> /dev/null | grep -qi 'Amazon EC2'; then
    _VMFAMILY="AWS"
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _VMFAMILY is ${_VMFAMILY}"
  fi
  _CPU_MX=$(( _CPU_NR * 2 ))
  if [ "${_CPU_MX}" -lt 4 ]; then
    _CPU_MX=4
  fi
  _CPU_TG=$(( _CPU_NR / 2 ))
  if [ "${_CPU_TG}" -lt 4 ]; then
    _CPU_TG=4
  fi
  _CPU_VS=$(( _CPU_NR / 12 ))
  if [ "${_CPU_VS}" -lt 2 ]; then
    _CPU_VS=2
  fi
  _PrTestPower=$(grep "POWER" /root/.*.octopus.cnf 2>&1)
  _PrTestPhantom=$(grep "PHANTOM" /root/.*.octopus.cnf 2>&1)
  _PrTestCluster=$(grep "CLUSTER" /root/.*.octopus.cnf 2>&1)
  _PrTestUltra=$(grep "ULTRA" /root/.*.octopus.cnf 2>&1)
  _PrTestMonster=$(grep "MONSTER" /root/.*.octopus.cnf 2>&1)
  if [[ "${_PrTestPower}" =~ "POWER" ]] \
    || [[ "${_PrTestPhantom}" =~ "PHANTOM" ]] \
    || [[ "${_PrTestCluster}" =~ "CLUSTER" ]] \
    || [[ "${_PrTestUltra}" =~ "ULTRA" ]] \
    || [[ "${_PrTestMonster}" =~ "MONSTER" ]]; then
    if [ "${_CPU_VS}" -lt 8 ]; then
      _CPU_VS=8
    fi
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _PrTestPower is ${_PrTestPower}"
    _msg "TUNE: _PrTestPhantom is ${_PrTestPhantom}"
    _msg "TUNE: _PrTestCluster is ${_PrTestCluster}"
    _msg "TUNE: _PrTestUltra is ${_PrTestUltra}"
    _msg "TUNE: _PrTestMonster is ${_PrTestMonster}"
  fi
  _RAM_TOTAL=$(free -mt 2>/dev/null | grep Mem: | awk '{ print $2 }')
  _ram_reserve_derive
  if [ -n "${_RESERVED_RAM_SET}" ]; then
    _msg "ALRT: _RESERVED_RAM=${_RESERVED_RAM_SET} in /root/.barracuda.cnf ${_RESERVED_RAM_WHY}, so this pass reserved ${_RESERVED_RAM} MB as with 0: lower it or set it to 0"
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _CPU_NR is ${_CPU_NR}"
    _msg "TUNE: _CPU_MX is ${_CPU_MX}"
    _msg "TUNE: _CPU_TG is ${_CPU_TG}"
    _msg "TUNE: _CPU_VS is ${_CPU_VS}"
    _msg "TUNE: _RAM is ${_RAM}"
    _msg "TUNE: _RESERVED_RAM is ${_RESERVED_RAM}"
  fi
  _USE=$(( _RAM / 4 ))
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _USE is ${_USE}"
  fi
  _if_hosted_sys
  if [ "${_VMFAMILY}" = "VS" ] \
    || [ "${_hostedSys}" = "YES" ]; then
    if [ "${_VMFAMILY}" = "VS" ]; then
      if [ -e "/root/.tg.cnf" ]; then
        _USE_SQL=$(( _RAM / 12 ))
      else
        _USE_SQL=$(( _RAM / 24 ))
      fi
    else
      _USE_SQL=$(( _RAM / 8 ))
    fi
  else
    _USE_SQL=$(( _RAM / 8 ))
  fi
  if [ "${_USE_SQL}" -lt 64 ]; then
    _USE_SQL=64
  fi
  _TMP_SQL="${_USE_SQL}M"
  _SRT_SQL=$(( _USE_SQL * 2 ))
  _SRT_SQL="${_SRT_SQL}K"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _USE_SQL is ${_USE_SQL}"
    _msg "TUNE: _TMP_SQL is ${_TMP_SQL}"
    _msg "TUNE: _SRT_SQL is ${_SRT_SQL}"
  fi
  _sql_budget_derive
  _sql_pin_overrides
  _php_budget_for_ram
  #
  # Platform adjustments. _VMFAMILY governs nginx worker count, the legacy
  # OpenVZ memory cap, the cluster max-connections floor, and the TG/bare-metal
  # PCRE JIT stack widening -- it must NOT change the PHP memory budget, which
  # scales purely with usable RAM in _php_budget_for_ram above. Decoupling the
  # two is what lets high-RAM VS/TG nodes scale past _USE_PHP=2048; XEN, AWS and
  # VZ outputs are unchanged from the pre-refactor formula.
  # NB _L_NGX_WRKS is a dead output: the ladder below still derives it, nothing
  # consumes it (the vhost writer reads the _CPU_* values directly). Kept inert
  # on purpose.
  if [ "${_NGINX_WORKERS}" = "AUTO" ]; then
    _L_NGX_WRKS=${_CPU_MX}
  else
    _L_NGX_WRKS=${_NGINX_WORKERS}
  fi
  if [ "${_USE}" -ge 2048 ]; then
    if [ "${_VMFAMILY}" = "VS" ] || [ "${_VMFAMILY}" = "TG" ]; then
      if [ -e "/boot/grub/grub.cfg" ] \
        || [ -e "/boot/grub/menu.lst" ] \
        || [ -e "/root/.tg.cnf" ]; then
        if [ "${_NGINX_WORKERS}" = "AUTO" ]; then
          _L_NGX_WRKS=${_CPU_TG}
        fi
        if [ "${_MXC_SQL}" -lt 10 ]; then
          _MXC_SQL=10
        fi
        sed -i "s/64000/128000/g"  /opt/php86/etc/php86.ini &> /dev/null
        sed -i "s/64000/128000/g"  /opt/php85/etc/php85.ini &> /dev/null
        sed -i "s/64000/128000/g"  /opt/php84/etc/php84.ini &> /dev/null
        sed -i "s/64000/128000/g"  /opt/php83/etc/php83.ini &> /dev/null
        sed -i "s/64000/128000/g"  /opt/php82/etc/php82.ini &> /dev/null
        sed -i "s/64000/128000/g"  /opt/php81/etc/php81.ini &> /dev/null
        sed -i "s/64000/128000/g"  /opt/php80/etc/php80.ini &> /dev/null
        sed -i "s/64000/128000/g"  /opt/php74/etc/php74.ini &> /dev/null
        sed -i "s/64000/128000/g"  /opt/php73/etc/php73.ini &> /dev/null
        sed -i "s/64000/128000/g"  /opt/php72/etc/php72.ini &> /dev/null
        sed -i "s/64000/128000/g"  /opt/php71/etc/php71.ini &> /dev/null
        sed -i "s/64000/128000/g"  /opt/php70/etc/php70.ini &> /dev/null
        sed -i "s/64000/128000/g"  /opt/php56/etc/php56.ini &> /dev/null
      else
        if [ "${_NGINX_WORKERS}" = "AUTO" ]; then
          _L_NGX_WRKS=${_CPU_VS}
        fi
      fi
    elif [ "${_VMFAMILY}" != "XEN" ] && [ "${_VMFAMILY}" != "AWS" ]; then
      # Legacy OpenVZ (VZ; an unknown virtualisation counts as XEN above): keep
      # the PHP budget pinned low regardless of installed RAM. OpenVZ OOM
      # killing is aggressive and this path is untested here, so the low
      # ceiling is deliberate, not just preserved legacy behaviour. Do not
      # raise it without OpenVZ testing.
      _USE_PHP=512
      _USE_OPC=512
      _USE_CLI=512
      _QCE_SQL=32M
      _RND_SQL=2M
      _JBF_SQL=2M
      _LBF_SQL=64M
    fi
  fi
  # Never below 256 MB: from PHP 8.1 on the interned strings buffer alone takes
  # 128 MB of it (_fix_php_ini_opcache)
  if [ "${_VMFAMILY}" = "VZ" ]; then
    _USE_OPC=256
  fi
  # read_buffer_size follows read_rnd_buffer_size's tier (caps included) but
  # never above 8M: it is allocated per session for sequential scans, so a
  # larger box gains nothing from more, and only the smallest tier goes lower.
  _RBF_SQL="${_RND_SQL}"
  if [ "${_RND_SQL%M}" -gt 8 ] 2>/dev/null; then
    _RBF_SQL=8M
  fi
  # RAM-scaled PHP memory floors. Tiny VMs were previously pinned to a 1 GB
  # per-pool memory_limit (and matching APCu), which triggers OOM under even
  # light concurrency; scale the floor down on small boxes while boxes with
  # 4 GB or more keep the historical 1024 floor unchanged. A failed RAM read
  # keeps the safe 1024.
  _RAM_TOTAL=$(free -mt 2>/dev/null | grep Mem: | awk '{ print $2 }')
  _RAM_TOTAL="${_RAM_TOTAL//[^0-9]/}"
  [ -z "${_RAM_TOTAL}" ] && _RAM_TOTAL=0
  if [ "${_RAM_TOTAL}" -ge 1 ] && [ "${_RAM_TOTAL}" -lt 2048 ]; then
    _USE_PHP_MIN=512
    _USE_FPM_MIN=256
  elif [ "${_RAM_TOTAL}" -ge 2048 ] && [ "${_RAM_TOTAL}" -lt 4096 ]; then
    _USE_PHP_MIN=1024
    _USE_FPM_MIN=512
  else
    _USE_PHP_MIN=1024
    _USE_FPM_MIN=1024
  fi
  if [ "${_USE_PHP}" -lt "${_USE_PHP_MIN}" ]; then
    _USE_PHP=${_USE_PHP_MIN}
  fi
  _php_cli_floor_derive
  _USE_FPM=$(( _USE_PHP / 2 ))
  if [ "${_USE_FPM}" -lt "${_USE_FPM_MIN}" ]; then
    _USE_FPM=${_USE_FPM_MIN}
  fi
  _USE_APC=${_USE_FPM}
  # APCu is a single shared memory segment for the entire FPM pool, not
  # per-worker. Setting it equal to _USE_FPM ensures the shared pool is
  # sized to hold cached data for all workers simultaneously. The previous
  # formula (_USE_FPM / 2) incorrectly treated APCu as a per-worker budget,
  # which caused saturation (>90%) on large servers with complex codebases.
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _CPU_NR is ${_CPU_NR}"
    _msg "TUNE: _L_NGX_WRKS is ${_L_NGX_WRKS}"
    _msg "TUNE: _PHP_FPM_WORKERS is ${_PHP_FPM_WORKERS}"
    _msg "TUNE: _L_PHP_FPM_WORKERS is ${_L_PHP_FPM_WORKERS}"
    _msg "TUNE: _USE_PHP is ${_USE_PHP}"
    _msg "TUNE: _USE_OPC is ${_USE_OPC}"
    _msg "TUNE: _USE_CLI is ${_USE_CLI}"
    _msg "TUNE: _USE_APC is ${_USE_APC}"
    _msg "TUNE: _QCE_SQL is ${_QCE_SQL}"
    _msg "TUNE: _RND_SQL is ${_RND_SQL}"
    _msg "TUNE: _JBF_SQL is ${_JBF_SQL}"
    _msg "TUNE: _RBF_SQL is ${_RBF_SQL}"
    _msg "TUNE: _LBF_SQL is ${_LBF_SQL}"
    _msg "TUNE: _MXC_SQL is ${_MXC_SQL}"
  fi
  if [ ! -e "/var/xdrago/conf/fpm-pool-foo-multi.conf" ]; then
    mkdir -p /var/xdrago/conf
  fi
  if [ ! -e "/data/conf" ]; then
    mkdir -p /data/conf
  fi
  cp -af ${_locCnf}/php/fpm-pool-foo-multi.conf     /var/xdrago/conf/
  cp -af ${_locCnf}/php/fpm-pool-foo.conf           /var/xdrago/conf/
  cp -af ${_locCnf}/php/fpm-pool-common.conf        /var/xdrago/conf/
  cp -af ${_locCnf}/php/fpm-pool-common-legacy.conf /var/xdrago/conf/
  cp -af ${_locCnf}/php/fpm-pool-common-modern.conf /var/xdrago/conf/
  sed -i "s/127.0.0.1/127.0.0.1,${_THISHTIP}/g" /var/xdrago/conf/fpm-pool-commo*.conf
  _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  # Only positive numbers of MB replace the seeds (395, 256M, 181), which
  # PHP starts with: the inis are copied anew on every pass.
  if [[ "${_USE_FPM}" =~ ^[1-9][0-9]*$ ]] \
    && [[ "${_USE_APC}" =~ ^[1-9][0-9]*$ ]] \
    && [[ "${_USE_OPC}" =~ ^[1-9][0-9]*$ ]] \
    && [[ "${_USE_CLI}" =~ ^[1-9][0-9]*$ ]]; then
    if [ -e "/opt/etc/fpm/fpm-pool-common.conf" ]; then
      sed -i "s/395/${_USE_FPM}/g" /opt/etc/fpm/fpm-pool-commo*.conf &> /dev/null
    fi
    for e in ${_PHP_V}; do
      if [ -e "/opt/php${e}/etc/php${e}.ini" ]; then
        sed -i "s/395/${_USE_FPM}/g"   /opt/php${e}/etc/php${e}.ini &> /dev/null
        sed -i "s/256M/${_USE_APC}M/g" /opt/php${e}/etc/php${e}.ini &> /dev/null
        sed -i "s/181/${_USE_OPC}/g"   /opt/php${e}/etc/php${e}.ini &> /dev/null
        sed -i "s/395/${_USE_CLI}/g"   /opt/php${e}/lib/php.ini &> /dev/null
        sed -i "s/256M/${_USE_APC}M/g" /opt/php${e}/lib/php.ini &> /dev/null
      fi
    done
  else
    _msg "ALRT: PHP memory budget not written (fpm ${_USE_FPM}, apcu ${_USE_APC}, opcache ${_USE_OPC}, cli ${_USE_CLI}): the php.ini files keep their defaults"
  fi
  if [ "${_CUSTOM_CONFIG_SQL}" = "NO" ]; then
    _sql_conf_update
    _tune_sql_memory_limits
    _sql_conf_update
    if [[ "${_PrTestPower}" =~ "POWER" ]] \
      || [[ "${_PrTestPhantom}" =~ "PHANTOM" ]] \
      || [[ "${_PrTestCluster}" =~ "CLUSTER" ]] \
      || [[ "${_PrTestUltra}" =~ "ULTRA" ]] \
      || [[ "${_PrTestMonster}" =~ "MONSTER" ]] \
      || [ -e "/root/.my.cluster_root_pwd.txt" ]; then
      _UXC_SQL="${_MXC_SQL}"
    else
      _UXC_SQL=$(echo "scale=0; ${_MXC_SQL}/2" | bc 2>&1)
    fi
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "TUNE: _UXC_SQL is ${_UXC_SQL}"
    fi
    sed -i "s/^max_user_connections.*/max_user_connections    = ${_UXC_SQL}/g"    /etc/mysql/my.cnf &> /dev/null
    wait
    sed -i "s/^max_connections.*/max_connections         = ${_MXC_SQL}/g"         /etc/mysql/my.cnf &> /dev/null
    wait
    sed -i "s/^tmp_table_size.*/tmp_table_size          = ${_TMP_SQL}/g"          /etc/mysql/my.cnf &> /dev/null
    wait
    sed -i "s/^max_heap_table_size.*/max_heap_table_size     = ${_TMP_SQL}/g"     /etc/mysql/my.cnf &> /dev/null
    wait
    sed -i "s/^myisam_sort_buffer_size.*/myisam_sort_buffer_size = ${_SRT_SQL}/g" /etc/mysql/my.cnf &> /dev/null
    wait
    sed -i "s/^read_rnd_buffer_size.*/read_rnd_buffer_size    = ${_RND_SQL}/g"    /etc/mysql/my.cnf &> /dev/null
    wait
    sed -i "s/^join_buffer_size.*/join_buffer_size        = ${_JBF_SQL}/g"        /etc/mysql/my.cnf &> /dev/null
    wait
    sed -i "s/^read_buffer_size.*/read_buffer_size        = ${_RBF_SQL}/g"        /etc/mysql/my.cnf &> /dev/null
    wait
    sed -i "s/^innodb_log_buffer_size.*/innodb_log_buffer_size  = ${_LBF_SQL}/g"  /etc/mysql/my.cnf &> /dev/null
    wait
    if [ -n "${_KEY_BUFFER_PIN}" ]; then
      sed -i "s/^key_buffer_size.*/key_buffer_size         = ${_KEY_BUFFER_PIN}M/g" /etc/mysql/my.cnf &> /dev/null
      wait
    elif [ -n "${_KEY_BUFFER_DEFAULT}" ]; then
      sed -i "s/^key_buffer_size.*/key_buffer_size         = ${_KEY_BUFFER_DEFAULT}M/g" /etc/mysql/my.cnf &> /dev/null
      wait
    fi
    if [ ! -z "${_CUSTOM_COLLATION_SQL}" ]; then
      _SYS_COLLATION_SQL=${_CUSTOM_COLLATION_SQL}
    fi
    if [ ! -z "${_SYS_COLLATION_SQL}" ]; then
      sed -i "s/utf8mb4_unicode_ci/${_SYS_COLLATION_SQL}/g"                       /etc/mysql/my.cnf &> /dev/null
      wait
      sed -i "s/utf8mb4_general_ci/${_SYS_COLLATION_SQL}/g"                       /etc/mysql/my.cnf &> /dev/null
    fi
  fi
  _percona_telemetry_off

  _valkey_ceiling_derive
  if [ -n "${_VALKEY_MAXMEM_PIN}" ]; then
    _MAX_MEM_VALKEY="${_VALKEY_MAXMEM_PIN}"
  fi
  _MAX_VALKEY="${_MAX_MEM_VALKEY}MB"

  if [ -e "/etc/valkey/valkey.conf" ]; then
    sed -i "s/^maxmemory .*/maxmemory ${_MAX_VALKEY}/g" /etc/valkey/valkey.conf &> /dev/null
    if [ -n "${_VK_PSW}" ] && [ "${_VK_MEASURED}" = "YES" ] \
      && [ -n "${_VK_LIVE_USED_MB}" ] \
      && [ "${_VK_LIVE_USED_MB}" -le "${_MAX_MEM_VALKEY}" ]; then
      # Best-effort live apply, ONLY for a measured ceiling that sits at
      # or above the cache's live occupancy (no forced mid-run eviction
      # wave — a demand-policy shrink below current usage lands via the
      # conf at the next natural restart instead); the _RAM/3 fallback
      # path never touches the running server. Same socket fallback as
      # the measurement read.
      if ! REDISCLI_AUTH="${_VK_PSW}" timeout 5 valkey-cli --no-auth-warning CONFIG SET maxmemory $(( _MAX_MEM_VALKEY * 1024 * 1024 )) &> /dev/null; then
        if [ -S "/run/valkey/valkey.sock" ]; then
          REDISCLI_AUTH="${_VK_PSW}" timeout 5 valkey-cli -s /run/valkey/valkey.sock --no-auth-warning CONFIG SET maxmemory $(( _MAX_MEM_VALKEY * 1024 * 1024 )) &> /dev/null
        fi
      fi
    fi
    _NEEDS_VALKEY_RESTART=
    if _valkey_policy_nosave; then
      _NEEDS_VALKEY_RESTART=YES
    fi
    if _valkey_conf_floor; then
      _NEEDS_VALKEY_RESTART=YES
    fi
    if [ -n "${_NEEDS_VALKEY_RESTART}" ]; then
      service valkey-server restart &> /dev/null
    fi
  fi

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _MAX_MEM_VALKEY is ${_MAX_MEM_VALKEY}"
    _msg "TUNE: _MAX_VALKEY is ${_MAX_VALKEY}"
  fi

  _USE_JETTY_MEM=$(( _RAM / 8 ))
  _USE_JETTY="-Xmx${_USE_JETTY_MEM}m"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _USE_JETTY_MEM is ${_USE_JETTY_MEM}"
    _msg "TUNE: _USE_JETTY is ${_USE_JETTY}"
  fi
  if [ -e "/etc/default/jetty9" ] && [ -e "/opt/solr4" ]; then
    sed -i "s/^JAVA_OPTIONS.*/JAVA_OPTIONS=\"-Xms64m ${_USE_JETTY} -Djava.awt.headless=true -Dsolr.solr.home=\/opt\/solr4 \$JAVA_OPTIONS\" # Options/g" /etc/default/jetty9
  fi

  _USE_SOLR_MEM=$(( _RAM / 6 ))
  if [ -n "${_SOLR_HEAP_PIN}" ]; then
    _USE_SOLR_MEM="${_SOLR_HEAP_PIN}"
  fi
  _USE_SOLR="-Xmx${_USE_SOLR_MEM}m"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _USE_SOLR_MEM is ${_USE_SOLR_MEM}"
    _msg "TUNE: _USE_SOLR is ${_USE_SOLR}"
  fi

  if [ -x "/etc/init.d/solr9" ] && [ -e "/etc/default/solr9.in.sh" ]; then
    _SOLR9_STOP_TEST=$(grep "STOP\.PORT=19099.* -XX:-UseBASE64Intrinsics\"$" /etc/default/solr9.in.sh 2>&1)
    if [[ ! "${_SOLR9_STOP_TEST}" =~ "19099" ]]; then
      sed -i "s/^SOLR_STOP_PORT.*//g" /etc/default/solr9.in.sh
      wait
      sed -i "s/^SOLR_STOP_KEY.*//g" /etc/default/solr9.in.sh
      wait
      sed -i "s/.*mycustomkey9.*//g" /etc/default/solr9.in.sh
      wait
      ### The same line BOA.sh.txt's _fix_start_stop_ports_solr keeps: a core
      ### on Solr's stock configset guesses no field types, so a site cannot
      ### index before its own configuration is uploaded; and Java 17 or 21
      ### stays off its x86 Base64 decode intrinsic (CVE-2026-114938).
      echo "SOLR_OPTS=\"\$SOLR_OPTS -DSTOP.PORT=19099 -DSTOP.KEY=mycustomkey9 -Dupdate.autoCreateFields=false -XX:-UseBASE64Intrinsics\"" >> /etc/default/solr9.in.sh
    fi
    sed -i "s/^SOLR_HEAP/#SOLR_HEAP/g" /etc/default/solr9.in.sh &> /dev/null
    wait
    sed -i "s/^#SOLR_JAVA_MEM/SOLR_JAVA_MEM/g" /etc/default/solr9.in.sh &> /dev/null
    wait
    sed -i "s/^SOLR_JAVA_MEM=.*/SOLR_JAVA_MEM=\"-Xms64m ${_USE_SOLR}\"/g" /etc/default/solr9.in.sh
    wait
    sed -i "s/.*_WAIT.*//g" /etc/default/solr9.in.sh &> /dev/null
    wait
    echo "SOLR_START_WAIT=\"10\"" >> /etc/default/solr9.in.sh
    echo "SOLR_STOP_WAIT=\"10\"" >> /etc/default/solr9.in.sh
    echo "SOLR_WAIT_FOR_ZK=\"10\"" >> /etc/default/solr9.in.sh
    ### bin/solr stop reads the stop port and key under these names only.
    sed -i "s/^STOP_PORT=.*//g; s/^STOP_KEY=.*//g" /etc/default/solr9.in.sh
    echo "STOP_PORT=19099" >> /etc/default/solr9.in.sh
    echo "STOP_KEY=mycustomkey9" >> /etc/default/solr9.in.sh
    sed -i "/^$/d" /etc/default/solr9.in.sh
  fi

  if [ -x "/etc/init.d/solr7" ] && [ -e "/etc/default/solr7.in.sh" ]; then
    _SOLR7_STOP_TEST=$(grep "STOP\.PORT=19077" /etc/default/solr7.in.sh 2>&1)
    if [[ ! "${_SOLR7_STOP_TEST}" =~ "19077" ]]; then
      sed -i "s/^SOLR_STOP_PORT.*//g" /etc/default/solr7.in.sh
      wait
      sed -i "s/^SOLR_STOP_KEY.*//g" /etc/default/solr7.in.sh
      wait
      echo "SOLR_OPTS=\"\$SOLR_OPTS -DSTOP.PORT=19077 -DSTOP.KEY=mycustomkey7 -Dupdate.autoCreateFields=false\"" >> /etc/default/solr7.in.sh
    fi
    sed -i "s/^SOLR_HEAP/#SOLR_HEAP/g" /etc/default/solr7.in.sh &> /dev/null
    wait
    sed -i "s/^#SOLR_JAVA_MEM/SOLR_JAVA_MEM/g" /etc/default/solr7.in.sh &> /dev/null
    wait
    sed -i "s/^SOLR_JAVA_MEM=.*/SOLR_JAVA_MEM=\"-Xms64m ${_USE_SOLR}\"/g" /etc/default/solr7.in.sh
    wait
    sed -i "s/.*_WAIT.*//g" /etc/default/solr7.in.sh &> /dev/null
    wait
    echo "SOLR_START_WAIT=\"10\"" >> /etc/default/solr7.in.sh
    echo "SOLR_STOP_WAIT=\"10\"" >> /etc/default/solr7.in.sh
    echo "SOLR_WAIT_FOR_ZK=\"10\"" >> /etc/default/solr7.in.sh
    ### bin/solr stop reads the stop port and key under these names only.
    sed -i "s/^STOP_PORT=.*//g; s/^STOP_KEY=.*//g" /etc/default/solr7.in.sh
    echo "STOP_PORT=19077" >> /etc/default/solr7.in.sh
    echo "STOP_KEY=mycustomkey7" >> /etc/default/solr7.in.sh
    sed -i "/^$/d" /etc/default/solr7.in.sh
  fi

  _tune_web_server_config
}

#
# Find server city.
_find_server_city() {
  local _ipv4Re='^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$'
  local _cityRe=$'^([A-Za-z .\x27-]|[\xc3-\xdf][\x80-\xbf]){1,64}$'
  local _city _ip
  ### Use or save only a plain city name: letters, spaces, dots, apostrophes
  ### and hyphens, up to 64 characters, asked over HTTPS only. The name ends
  ### up on root's screen and in a URL, so anything else is dropped.
  _LOC_CITY=""
  if [ -e "/root/.found_correct_city.cnf" ]; then
    _city="$(cat /root/.found_correct_city.cnf 2>/dev/null | tr -d '\r\n' | tr '+' ' ')"
    if printf '%s\n' "${_city}" | LC_ALL=C grep -qxE "${_cityRe}"; then
      _LOC_CITY="$(printf '%s' "${_city}" | tr ' ' '+')"
    else
      rm -f /root/.found_correct_city.cnf
    fi
  fi
  if [ -z "${_LOC_CITY}" ] && [ -e "/root/.found_correct_ipv4.cnf" ]; then
    _ip="$(cat /root/.found_correct_ipv4.cnf 2>/dev/null | tr -d '[:space:]')"
    if [[ "${_ip}" =~ ${_ipv4Re} ]]; then
      _city="$(curl ${_crlGet} https://ipinfo.io/${_ip}/city 2>/dev/null | tr -d '\r\n')"
      if printf '%s\n' "${_city}" | LC_ALL=C grep -qxE "${_cityRe}"; then
        _LOC_CITY="$(printf '%s' "${_city}" | tr ' ' '+')"
        echo "${_LOC_CITY}" > /root/.found_correct_city.cnf
      fi
    fi
  fi
}

###
### Print an sshd_config read on stdin with the global lines matching the awk
### regex _SSHD_DROP removed (the lines above the first Match line; empty
### drops nothing) and the lines of _SSHD_PUT written just above that first
### Match line, or at the end when the file has none. sshd reads every line
### below a Match line as part of that block, so a global setting appended
### behind an operator's trailing Match block either fails sshd -t or only
### applies to the matched users. The Match blocks are copied as they are,
### except that with _SSHD_ROOT_FLOOR=YES a "PermitRootLogin yes" line of a
### block becomes "PermitRootLogin prohibit-password", its indent kept. Each
### line, the Match lines too, is read as sshd reads it, quoted or not
### (sshd_kv below).
###
_sshd_global_lines() {
  awk '
    # The line s up to its first NUL byte. NUL is that byte, or empty in an
    # awk that cuts a line at it itself (no NUL then reaches the program).
    function nulcut(s,    i) {
      if (NUL != "" && (i = index(s, NUL)) > 0) s = substr(s, 1, i - 1)
      return s
    }
    # One word of the keyword part as sshd splits it (strdelim): it ends at a
    # blank, a carriage return, an "=" or a double quote; a double quote
    # deletes itself and the word runs to the next one; the blanks after the
    # word are skipped, and one "=" more after a word ended by a blank. W is
    # the word, R the rest; false when a quote is never closed.
    function sshd_word(s,    i, c, q) {
      i = match(s, /[ \t\r="]/)
      if (i == 0) {
        W = s
        R = ""
        return 1
      }
      c = substr(s, i, 1)
      if (c == "\"") {
        s = substr(s, 1, i - 1) substr(s, i + 1)
        q = index(substr(s, i), "\"")
        if (q == 0) return 0
        W = substr(s, 1, i + q - 2)
        R = substr(s, i + q)
        sub(/^[ \t\r]+/, "", R)
        return 1
      }
      W = substr(s, 1, i - 1)
      R = substr(s, i + 1)
      sub(/^[ \t\r]+/, "", R)
      if (c != "=" && substr(R, 1, 1) == "=") {
        R = substr(R, 2)
        sub(/^[ \t\r]+/, "", R)
      }
      return 1
    }
    # The keyword (K) and first value (V) of a line, lower case, as sshd reads
    # them: a NUL byte left at the end of the file ends the line, the blanks
    # and carriage returns that start the line go as sshd loads the file, then
    # the blanks and form feeds that end it; the keyword
    # is the first word, or the second when the first is empty (a line that
    # starts with one "=" or a pair of double quotes); in the value only
    # spaces and tabs end a word, and double and single quotes group. A
    # backslash never makes a yes that sshd reads, so it is taken as it stands.
    function sshd_kv(s,    i, c, q) {
      K = ""
      V = ""
      s = nulcut(s)
      sub(/^[ \t\r]+/, "", s)
      sub(/[ \t\r\f]+$/, "", s)
      if (!sshd_word(s)) return
      if (W == "" && !sshd_word(R)) return
      K = tolower(W)
      s = R
      q = ""
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (q == "" && (c == " " || c == "\t")) break
        if (q == "" && (c == "\"" || c == "\047")) q = c
        else if (q != "" && c == q) q = ""
        else V = V c
      }
      if (q != "") V = ""
      V = tolower(V)
    }
    BEGIN {
      drop = ENVIRON["_SSHD_DROP"]
      put = ENVIRON["_SSHD_PUT"]
      floor = ENVIRON["_SSHD_ROOT_FLOOR"]
      NUL = sprintf("%c", 0)
      inmatch = 0
    }
    {
      # sshd ends a line at a NUL byte and joins the next line to it, the
      # blanks and carriage returns that start that line gone: the Match test,
      # the drop and the floor read the joined line, and the lines it took are
      # printed, dropped or raised together.
      raw = $0
      line = $0
      while (NUL != "" && index(line, NUL) > 0 && (getline nxt) > 0) {
        raw = raw "\n" nxt
        line = nulcut(line)
        sub(/^[ \t\r]+/, "", nxt)
        line = line nxt
      }
      sshd_kv(line)
      if (!inmatch && K == "match") {
        if (put != "") print put
        inmatch = 1
      }
      if (!inmatch && drop != "" && nulcut(line) ~ drop) next
      if (inmatch && floor == "YES" && K == "permitrootlogin" && V == "yes") {
        match(raw, /^[ \t]*/)
        print substr(raw, 1, RLENGTH) "PermitRootLogin prohibit-password"
        next
      }
      print raw
    }
    END {
      if (!inmatch && put != "") print put
    }'
}

###
### Check the sshd_config copy $1 with every sshd on the system (sshd -t -f).
### While one refuses a line of that copy below its first Match line as not
### allowed within a Match block, and the line's keyword is one BOA writes, or
### once wrote, as a global setting, the line is dropped and the copy checked
### again: older passes appended BOA's lines at the end of the file, where an
### operator's trailing Match block took them in. Only that refusal counts,
### never a warning sshd prints first about an old option. A line sshd
### accepts is never dropped, nor one of another keyword, so every Match line
### sshd takes stays as it is, whoever wrote it. Sets
### _SSHD_MENDED (lines dropped), _SSHD_CHECKED (sshd binaries run) and
### _SSHD_SAYS (the last rejection). Returns 0 when every sshd accepts the
### copy, 1 otherwise.
###
_sshd_cand_mend() {
  local _CAND="$1"
  local _KEYS="acceptenv allowagentforwarding allowtcpforwarding ciphers"
  local _BIN _REAL _SEEN _OUT _RC _N _M _K _TRY=0
  _KEYS+=" clientalivecountmax clientaliveinterval hostkey ignoreuserknownhosts"
  _KEYS+=" kbdinteractiveauthentication kexalgorithms logingracetime macs"
  _KEYS+=" maxauthtries maxstartups passwordauthentication permitemptypasswords"
  _KEYS+=" printmotd protocol subsystem tcpkeepalive usedns usepam x11forwarding"
  _SSHD_MENDED=0
  _SSHD_CHECKED=0
  _SSHD_SAYS=""
  ### The distribution's sshd -t refuses every file while this folder is
  ### missing (ssh stopped since the last boot); the ssh init script makes it
  ### the same way. BOA's own build keeps its folder in /var/lib/sshd.
  [ -d /run/sshd ] || mkdir -m 0755 /run/sshd 2> /dev/null
  while [ "${_TRY}" -lt 64 ]; do
    _TRY=$(( _TRY + 1 ))
    _RC=0
    _SEEN=""
    _SSHD_CHECKED=0
    for _BIN in /usr/sbin/sshd /usr/local/sbin/sshd; do
      [ -x "${_BIN}" ] || continue
      _REAL="$(readlink -f "${_BIN}")"
      case " ${_SEEN} " in
        *" ${_REAL} "*) continue ;;
      esac
      _SEEN="${_SEEN} ${_REAL}"
      _SSHD_CHECKED=$(( _SSHD_CHECKED + 1 ))
      _OUT="$("${_BIN}" -t -f "${_CAND}" 2>&1)"
      _RC=$?
      if [ "${_RC}" -ne 0 ]; then
        ### Warnings on old options come first; name the error itself.
        _SSHD_SAYS="$(echo "${_OUT}" \
          | grep -v -e 'Deprecated option' -e 'Unsupported option' | head -n 1)"
        [ -n "${_SSHD_SAYS}" ] || _SSHD_SAYS="$(echo "${_OUT}" | head -n 1)"
        _SSHD_SAYS="${_BIN} says: ${_SSHD_SAYS}"
        break
      fi
    done
    [ "${_RC}" -eq 0 ] && return 0
    ### Only the Match block refusal, for a line of this copy itself.
    _N="$(echo "${_OUT}" | sed -n "s|^${_CAND} line \([0-9][0-9]*\): Directive '[^']*' is not allowed within a Match block.*|\1|p" \
      | head -n 1)"
    [ -n "${_N}" ] || return 1
    _M="$(awk '{ s = tolower($0); sub(/^[ \t]+/, "", s) }
      s ~ /^match([ \t=]|$)/ { print NR; exit }' "${_CAND}")"
    if [ -z "${_M}" ] || [ "${_N}" -le "${_M}" ]; then
      return 1
    fi
    _K="$(awk -v n="${_N}" 'NR == n {
      s = $0; sub(/^[ \t]+/, "", s); split(s, w, /[ \t=]+/); print tolower(w[1]); exit
    }' "${_CAND}")"
    case " ${_KEYS} " in
      *" ${_K} "*) ;;
      *) return 1 ;;
    esac
    if ! awk -v n="${_N}" 'NR != n' "${_CAND}" > "${_CAND}.mend" \
      || ! mv -f "${_CAND}.mend" "${_CAND}"; then
      rm -f "${_CAND}.mend"
      return 1
    fi
    _SSHD_MENDED=$(( _SSHD_MENDED + 1 ))
  done
  return 1
}

###
### Bring /etc/ssh/sshd_config to the global lines $2 (one per line), with
### the global lines matching the awk regex $1 (may be empty) removed first;
### see _sshd_global_lines. The copy is moved in only when every sshd on the
### system accepts it, after _sshd_cand_mend dropped BOA's own lines that sshd
### rejects inside a Match block. A copy equal to the file changes nothing.
### With $3 YES, a "PermitRootLogin yes" line of a Match block becomes
### prohibit-password; every other Match line stays. Returns 0 when the file
### is current or was replaced, 1 when it was kept.
###
_sshd_cnf_global() {
  local _DROP="$1" _PUT="$2" _FLOOR="${3:-NO}"
  local _CNF="/etc/ssh/sshd_config"
  local _CAND
  [ -e "${_CNF}" ] || return 0
  _CAND="$(mktemp /etc/ssh/.sshd_config.global.XXXXXX 2> /dev/null)"
  if [ -z "${_CAND}" ]; then
    _msg "ALRT: No temporary file next to ${_CNF}, it stays as it was"
    return 1
  fi
  if ! _SSHD_DROP="${_DROP}" _SSHD_PUT="${_PUT}" _SSHD_ROOT_FLOOR="${_FLOOR}" \
    _sshd_global_lines < "${_CNF}" > "${_CAND}"; then
    rm -f "${_CAND}"
    _msg "ALRT: A new copy of ${_CNF} could not be written, it stays as it was"
    return 1
  fi
  if ! _sshd_cand_mend "${_CAND}"; then
    rm -f "${_CAND}"
    _msg "ALRT: sshd rejects the new ${_CNF}, it stays as it was"
    _msg "ALRT: ${_SSHD_SAYS}"
    return 1
  fi
  if cmp -s "${_CAND}" "${_CNF}"; then
    rm -f "${_CAND}"
    return 0
  fi
  if chmod --reference="${_CNF}" "${_CAND}" \
    && chown --reference="${_CNF}" "${_CAND}" \
    && mv -f "${_CAND}" "${_CNF}"; then
    if [ "${_SSHD_MENDED}" -gt 0 ]; then
      _msg "INFO: ${_SSHD_MENDED} BOA lines sshd rejects in a Match block left ${_CNF}"
    fi
    return 0
  fi
  rm -f "${_CAND}"
  _msg "ALRT: A new copy of ${_CNF} could not be moved in, it stays as it was"
  return 1
}

###
### True when the sshd the init script starts takes /etc/ssh/sshd_config as
### it stands (with /etc/default/ssh's options, read as that script reads
### them), or when there is no such sshd to ask. A listener killed while
### sshd refuses the file never comes back: the start after it exits on the
### same file and only the sessions already open stay, while the listener
### left running still serves the settings it read last.
###
_sshd_live_cnf_ok() {
  [ -x "/usr/sbin/sshd" ] || return 0
  [ -d /run/sshd ] || mkdir -m 0755 /run/sshd 2> /dev/null
  # shellcheck disable=SC1091,SC2086 # SSHD_OPTS splits as the init script splits it
  ( SSHD_OPTS=""
    [ -r /etc/default/ssh ] && . /etc/default/ssh
    /usr/sbin/sshd -t -f /etc/ssh/sshd_config ${SSHD_OPTS} ) > /dev/null 2>&1
}

###
### The OpenSSH release of the sshd binary $1 as major * 100 + minor (9.2 is
### 902), read from the first line of its -V answer that names it (an sshd
### that predates -V names it in its usage, after an error line); nothing
### when it cannot be read.
###
_sshd_release_num() {
  "$1" -V 2>&1 | awk 'match($0, /^OpenSSH_[0-9]+\.[0-9]+/) {
      split(substr($0, 9, RLENGTH - 8), v, ".")
      printf "%d", v[1] * 100 + v[2]
      exit
    }'
}

###
### True when the sshd process $1 was started with -r, alone or after other
### options that take no value in the same word (-Dr, -rf <file>): it then
### serves each connection itself and never starts /usr/sbin/sshd again.
###
_sshd_listener_norexec() {
  tr '\0' ' ' 2> /dev/null < "/proc/$1/cmdline" | awk '{
      for (i = 1; i <= NF; i++) if ($i ~ /^-[46DdeiqRrTtV]*r/) f = 1
    } END { exit !f }'
}

###
### True when a running sshd listener is no longer the binary /usr/sbin/sshd
### leads to: a rebuild, or the first move to BOA's build, put another in its
### place. While sshd refuses the file nothing can replace it, so the ALRT
### names it.
###
_sshd_listener_stale() {
  local _NOW _PID _EXE
  _NOW="$(readlink -f /usr/sbin/sshd 2> /dev/null)"
  [ -n "${_NOW}" ] || return 1
  for _PID in $(pgrep -u root -U root -f '^(sshd: )?/usr/sbin/sshd( |$)' 2> /dev/null); do
    _EXE="$(readlink "/proc/${_PID}/exe" 2> /dev/null)"
    [ -n "${_EXE}" ] || continue
    [ "${_EXE}" = "${_NOW}" ] || return 0
  done
  return 1
}

###
### True when such a listener (above) serves no new connection at all: a
### release before 9.8 starts /usr/sbin/sshd again with -R for each one
### (unless it runs with -r), and a build of 9.8 or later there refuses -R.
### On the first move to BOA's build from an older distro sshd that listener
### also outlives every later "service ssh restart" of the pass, as the init
### script finds it by the binary it no longer is. A release from 9.8 starts
### the sshd-session found where it was built to look, which a rebuild of
### BOA's own replaces with its new one; it is kept as any replaced build.
###
_sshd_listener_dead() {
  local _NOW _NEW _PID _EXE _OLD
  _NOW="$(readlink -f /usr/sbin/sshd 2> /dev/null)"
  [ -n "${_NOW}" ] || return 1
  _NEW="$(_sshd_release_num /usr/sbin/sshd)"
  [ -n "${_NEW}" ] && [ "${_NEW}" -ge 908 ] || return 1
  for _PID in $(pgrep -u root -U root -f '^(sshd: )?/usr/sbin/sshd( |$)' 2> /dev/null); do
    _EXE="$(readlink "/proc/${_PID}/exe" 2> /dev/null)"
    [ -n "${_EXE}" ] && [ "${_EXE}" != "${_NOW}" ] || continue
    _sshd_listener_norexec "${_PID}" && continue
    _OLD="$(_sshd_release_num "/proc/${_PID}/exe")"
    [ -n "${_OLD}" ] && [ "${_OLD}" -lt 908 ] && return 0
  done
  return 1
}

###
### Restart the sshd listener on /etc/ssh/sshd_config after the OpenSSH step
### or the csf step. The file is mended first (_sshd_cnf_global with nothing
### to drop or write drops only BOA's lines sshd refuses in a Match block).
### The running listener is stopped when sshd takes the file it would start
### on. On a file sshd refuses it is kept, as a listener stopped then never
### comes back (the start after it exits on the same file), unless it is one
### that serves no new connection (above): stopping that one lets a later
### restart of the pass, or the next pass, start sshd once the file is fixed.
###
_sshd_listener_restart() {
  _sshd_cnf_global "" ""
  if _sshd_live_cnf_ok; then
    pkill -9 -u root -U root -f '^(sshd: )?/usr/sbin/sshd( |$)' || true
  elif _sshd_listener_dead; then
    _msg "ALRT: sshd refuses /etc/ssh/sshd_config; the running sshd, an older build that cannot serve the one now in place, is stopped"
    pkill -9 -u root -U root -f '^(sshd: )?/usr/sbin/sshd( |$)' || true
  elif _sshd_listener_stale; then
    _msg "ALRT: sshd refuses /etc/ssh/sshd_config; the running sshd, a replaced build, is not stopped"
  else
    _msg "ALRT: sshd refuses /etc/ssh/sshd_config, the running sshd is not stopped"
  fi
  _mrun "service ssh start"
}

###
### Armour off puts back the sshd_config kept when it was switched on. That
### copy can be older than the Port line the firewall pass wrote (an install
### with armour on takes it before csf comes in), and csf lets only that port
### in: the global Port lines in force go into the copy, so sshd stays on the
### port it listens on. The copy is moved in only when every sshd takes it
### (see _sshd_cand_mend); otherwise both files stay as they are and an ALRT:
### line says why. Returns 0 when it was put back or there is none, 1 when
### the armoured file stays.
###
_sshd_vanilla_restore() {
  local _CNF="/etc/ssh/sshd_config"
  local _VAN="/etc/ssh/.vanilla.sshd_config"
  local _PORTS _CAND _RC=0
  [ -e "${_VAN}" ] || return 0
  _PORTS="$(awk '{ s = $0; sub(/^[ \t]+/, "", s) }
    tolower(s) ~ /^match([ \t=]|$)/ { exit }
    tolower(s) ~ /^port([ \t=]|$)/ { print s }' "${_CNF}" 2> /dev/null)"
  _CAND="$(mktemp /etc/ssh/.sshd_config.vanilla.XXXXXX 2> /dev/null)"
  if [ -z "${_CAND}" ]; then
    _msg "ALRT: No temporary file next to ${_CNF}, the armoured one stays"
    return 1
  fi
  if [ -n "${_PORTS}" ]; then
    _SSHD_DROP="^[ \t]*[Pp][Oo][Rr][Tt]([ \t=]|$)" _SSHD_PUT="${_PORTS}" \
      _sshd_global_lines < "${_VAN}" > "${_CAND}" || _RC=1
  else
    cat "${_VAN}" > "${_CAND}" || _RC=1
  fi
  if [ "${_RC}" -ne 0 ]; then
    rm -f "${_CAND}"
    _msg "ALRT: A copy of ${_VAN} could not be written, the armoured ${_CNF} stays"
    return 1
  fi
  if ! _sshd_cand_mend "${_CAND}"; then
    rm -f "${_CAND}"
    _msg "ALRT: sshd rejects ${_VAN}, the armoured ${_CNF} stays"
    _msg "ALRT: ${_SSHD_SAYS}"
    return 1
  fi
  if chmod --reference="${_CNF}" "${_CAND}" \
    && chown --reference="${_CNF}" "${_CAND}" \
    && mv -f "${_CAND}" "${_CNF}"; then
    rm -f "${_VAN}"
    return 0
  fi
  rm -f "${_CAND}"
  _msg "ALRT: ${_VAN} could not be moved in, the armoured ${_CNF} stays"
  return 1
}

###
### sshd keeps the first value it reads, and the Include line of the
### distribution's sshd_config reads /etc/ssh/sshd_config.d/*.conf before
### any line BOA writes there, so a drop-in a provider or cloud-init left
### (PasswordAuthentication yes) beats BOA's own setting. BOA's drop-in,
### 10-boa.conf, carries only what an operator switch or the hosted policy
### makes stricter, and goes when none applies; a file named to sort before
### it stays the operator's own. It is written only where the folder is
### included in the global part. The previous copy is kept as a dotfile,
### which the Include glob skips, and put back when sshd rejects the result.
### Returns 0 when the drop-in is current or gone, 1 when sshd rejects the
### new one or it cannot be written; the folder then stays as it was.
###
_sshd_dropin_enforce() {
  local _CNF="/etc/ssh/sshd_config"
  local _DIR="/etc/ssh/sshd_config.d"
  local _OWN="/etc/ssh/sshd_config.d/10-boa.conf"
  local _PREV="/etc/ssh/sshd_config.d/.10-boa.conf.prev"
  local _NEW="/etc/ssh/sshd_config.d/.10-boa.conf.new"
  local _WANT="" _BIN _REAL _SEEN="" _OUT _BAD=""
  [ -e "${_CNF}" ] || return 0
  _if_hosted_sys
  if [ -e "/root/.ssh.auth.keys.only.cnf" ]; then
    _WANT+="PasswordAuthentication no"$'\n'
  fi
  if [ "${_hostedSys}" = "YES" ] \
    || [ -e "/root/.ssh.root.auth.keys.only.cnf" ]; then
    _WANT+="PermitRootLogin prohibit-password"$'\n'
  fi
  if [ -n "${_WANT}" ] && ! awk '
    { s = tolower($0); sub(/^[ \t]+/, "", s) }
    s ~ /^match([ \t=]|$)/ { exit }
    s ~ /^include[ \t=]/ && s ~ /sshd_config\.d\// { f = 1 }
    END { exit !f }' "${_CNF}"; then
    _WANT=""
  fi
  if [ -z "${_WANT}" ]; then
    rm -f "${_OWN}" "${_PREV}" "${_NEW}"
    return 0
  fi
  _WANT="# Written by BOA on every system pass: the settings an operator switch"$'\n'"# or the hosted policy makes stricter. Edits here do not last."$'\n'"${_WANT}"
  if [ -e "${_OWN}" ] && [ "$(cat "${_OWN}")"$'\n' = "${_WANT}" ]; then
    return 0
  fi
  [ -d "${_DIR}" ] || mkdir -m 0755 "${_DIR}" 2> /dev/null
  rm -f "${_PREV}"
  [ -e "${_OWN}" ] && cp -pf "${_OWN}" "${_PREV}"
  if ! printf '%s' "${_WANT}" > "${_NEW}" \
    || ! chmod 0644 "${_NEW}" \
    || ! mv -f "${_NEW}" "${_OWN}"; then
    rm -f "${_NEW}"
    _msg "ALRT: ${_OWN} could not be written, it stays as it was"
    return 1
  fi
  [ -d /run/sshd ] || mkdir -m 0755 /run/sshd 2> /dev/null
  for _BIN in /usr/sbin/sshd /usr/local/sbin/sshd; do
    [ -x "${_BIN}" ] || continue
    _REAL="$(readlink -f "${_BIN}")"
    case " ${_SEEN} " in
      *" ${_REAL} "*) continue ;;
    esac
    _SEEN="${_SEEN} ${_REAL}"
    if ! _OUT="$("${_BIN}" -t -f "${_CNF}" 2>&1)"; then
      _BAD="${_BIN} says: $(echo "${_OUT}" \
        | grep -v -e 'Deprecated option' -e 'Unsupported option' | head -n 1)"
      break
    fi
  done
  if [ -n "${_BAD}" ]; then
    if [ -e "${_PREV}" ]; then
      mv -f "${_PREV}" "${_OWN}"
    else
      rm -f "${_OWN}"
    fi
    _msg "ALRT: sshd rejects ${_OWN}, it stays as it was"
    _msg "ALRT: ${_BAD}"
    return 1
  fi
  rm -f "${_PREV}"
  _msg "INFO: ${_OWN} holds the stricter sshd settings"
  return 0
}

#
# Fix locales.
_locales_check_fix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _locales_check_fix"
  fi
  for _PKG in locales; do
    if ! _pkg_installed "${_PKG}"; then
      _mrun "${_INSTAPP} ${_PKG}"
    fi
  done
  if [ -e "/etc/ssh/sshd_config" ]; then
    _SSH_LC_TEST=$(grep "^AcceptEnv LANG LC_" /etc/ssh/sshd_config 2>&1)
    if [[ "${_SSH_LC_TEST}" =~ "AcceptEnv LANG LC_" ]]; then
      _DO_NOTHING=YES
    else
      _sshd_cnf_global "AcceptEnv" "AcceptEnv LANG LC_*"
    fi
  fi
  _LOC_TEST=$(locale 2>&1)
  if [[ "${_LOC_TEST}" =~ LANG=.*UTF-8 ]]; then
    _LOCALE_TEST=OK
  fi
  if [ -n "${STY+x}" ]; then
    _LOCALE_TEST=OK
  fi
  if [[ "${_LOC_TEST}" =~ "Cannot" ]]; then
    _LOCALE_TEST=BROKEN
  fi
  if [ "${_LOCALE_TEST}" = "BROKEN" ]; then
    _msg "NOTE!"
    cat <<EOF

  Locales on this system are broken or not installed
  and/or not configured correctly yet. This is a known
  issue on some systems/hosts which either don't configure
  locales at all or don't use UTF-8 compatible locales
  during initial OS setup.

  We will fix this problem for you now by enforcing en_US.UTF-8
  locale settings on the fly during install, and as system
  defaults in /etc/default/locale for future sessions. This
  overrides any locale settings passed by your SSH client.

  You should log out when this installer will finish all its tasks
  and display last line with "BYE!" and then log in again
  to see the result.

  We will continue in 5 seconds...

EOF
    sleep 5
    if [ "${_OS_DIST}" = "Debian" ] || [ "${_OS_DIST}" = "Devuan" ]; then
      _LOCALE_GEN_TEST=$(grep -v "^#" /etc/locale.gen 2>&1)
      if [[ ! "${_LOCALE_GEN_TEST}" =~ "en_US.UTF-8 UTF-8" ]]; then
        echo "en_US.UTF-8 UTF-8" >> /etc/locale.gen
      fi
      sed -i "/^$/d" /etc/locale.gen
      locale-gen &> /dev/null
    fi
    locale-gen en_US.UTF-8 &> /dev/null
    # Explicitly enforce all locale settings
    update-locale \
      LANG=en_US.UTF-8 \
      LC_CTYPE=en_US.UTF-8 \
      LC_COLLATE=POSIX \
      LC_NUMERIC=POSIX \
      LC_TIME=en_US.UTF-8 \
      LC_MONETARY=en_US.UTF-8 \
      LC_MESSAGES=en_US.UTF-8 \
      LC_PAPER=en_US.UTF-8 \
      LC_NAME=en_US.UTF-8 \
      LC_ADDRESS=en_US.UTF-8 \
      LC_TELEPHONE=en_US.UTF-8 \
      LC_MEASUREMENT=en_US.UTF-8 \
      LC_IDENTIFICATION=en_US.UTF-8 \
      LC_ALL= &> /dev/null
    if [ -e "${_locCnf}/var/boa.bashrc.txt" ]; then
      cp -af /root/.bashrc /root/.bashrc.bak.${_NOW}
      cp -af ${_locCnf}/var/boa.bashrc.txt /root/.bashrc
      _set_xterm
    fi
    # Define all locale settings on the fly to prevent unnecessary
    # warnings during installation of packages.
    export LANG=en_US.UTF-8 &> /dev/null
    export LC_CTYPE=en_US.UTF-8 &> /dev/null
    export LC_COLLATE=POSIX &> /dev/null
    export LC_NUMERIC=POSIX &> /dev/null
    export LC_TIME=en_US.UTF-8 &> /dev/null
    export LC_MONETARY=en_US.UTF-8 &> /dev/null
    export LC_MESSAGES=en_US.UTF-8 &> /dev/null
    export LC_PAPER=en_US.UTF-8 &> /dev/null
    export LC_NAME=en_US.UTF-8 &> /dev/null
    export LC_ADDRESS=en_US.UTF-8 &> /dev/null
    export LC_TELEPHONE=en_US.UTF-8 &> /dev/null
    export LC_MEASUREMENT=en_US.UTF-8 &> /dev/null
    export LC_IDENTIFICATION=en_US.UTF-8 &> /dev/null
    export LC_ALL= &> /dev/null
    _PIPX_TEST=$(grep "PIPX" /root/.bashrc 2>&1)
    if [[ ! "${_PIPX_TEST}" =~ "PIPX" ]]; then
      echo "export PIPX_BIN_DIR=/usr/local/bin" >> /root/.bashrc
      echo "export PIPX_HOME=/opt/pipx/venvs" >> /root/.bashrc
      printf "\n" >> /root/.bashrc
    fi
  else
    if [ -e "${_locCnf}/var/boa.bashrc.txt" ]; then
      cp -af /root/.bashrc /root/.bashrc.bak.${_NOW}
      cp -af ${_locCnf}/var/boa.bashrc.txt /root/.bashrc
      _set_xterm
    fi
    if [ "${_OS_DIST}" = "Debian" ] || [ "${_OS_DIST}" = "Devuan" ]; then
      _LOCALE_GEN_TEST=$(grep -v "^#" /etc/locale.gen 2>&1)
      if [[ ! "${_LOCALE_GEN_TEST}" =~ "en_US.UTF-8 UTF-8" ]]; then
        echo "en_US.UTF-8 UTF-8" >> /etc/locale.gen
      fi
      sed -i "/^$/d" /etc/locale.gen
      locale-gen &> /dev/null
    fi
    locale-gen en_US.UTF-8 &> /dev/null
    # Explicitly enforce locale settings required for consistency
    update-locale \
      LANG=en_US.UTF-8 \
      LC_CTYPE=en_US.UTF-8 \
      LC_COLLATE=POSIX \
      LC_NUMERIC=POSIX \
      LC_ALL= &> /dev/null
    # Define locale settings required for consistency also on the fly
    if [ "${_STATUS}" != "INIT" ]; then
      # On initial install it usually causes a warning:
      # setlocale: LC_CTYPE: cannot change locale (en_US.UTF-8):
      # No such file or directory
      export LC_CTYPE=en_US.UTF-8 &> /dev/null
    fi
    export LC_COLLATE=POSIX &> /dev/null
    export LC_NUMERIC=POSIX &> /dev/null
    export LC_ALL= &> /dev/null
  fi
  _LOCALES_BASHRC_TEST=$(grep LC_COLLATE /root/.bashrc 2>&1)
  if [[ ! "${_LOCALES_BASHRC_TEST}" =~ "LC_COLLATE" ]]; then
    printf "\n" >> /root/.bashrc
    echo "export LANG=en_US.UTF-8" >> /root/.bashrc
    echo "export LC_CTYPE=en_US.UTF-8" >> /root/.bashrc
    echo "export LC_COLLATE=POSIX" >> /root/.bashrc
    echo "export LC_NUMERIC=POSIX" >> /root/.bashrc
    echo "export LC_TIME=en_US.UTF-8" >> /root/.bashrc
    echo "export LC_MONETARY=en_US.UTF-8" >> /root/.bashrc
    echo "export LC_MESSAGES=en_US.UTF-8" >> /root/.bashrc
    echo "export LC_PAPER=en_US.UTF-8" >> /root/.bashrc
    echo "export LC_NAME=en_US.UTF-8" >> /root/.bashrc
    echo "export LC_ADDRESS=en_US.UTF-8" >> /root/.bashrc
    echo "export LC_TELEPHONE=en_US.UTF-8" >> /root/.bashrc
    echo "export LC_MEASUREMENT=en_US.UTF-8" >> /root/.bashrc
    echo "export LC_IDENTIFICATION=en_US.UTF-8" >> /root/.bashrc
    echo "export LC_ALL=" >> /root/.bashrc
    printf "\n" >> /root/.bashrc
  fi
  _PIPX_TEST=$(grep "PIPX" /root/.bashrc 2>&1)
  if [[ ! "${_PIPX_TEST}" =~ "PIPX" ]]; then
    echo "export PIPX_BIN_DIR=/usr/local/bin" >> /root/.bashrc
    echo "export PIPX_HOME=/opt/pipx/venvs" >> /root/.bashrc
    printf "\n" >> /root/.bashrc
  fi
  if [ "${_DONT_USE_FANCY_BASH_LOGIN}" = "YES" ] \
    || [ -e "/root/.dont.use.fancy.bash.login.cnf" ]; then
    _FANCY_TEST=$(grep "fancynow" /root/.bashrc 2>&1)
    if [[ "${_FANCY_TEST}" =~ "fancynow" ]]; then
      sed -i "s/.*fancynow.*/  \/bin\/true/g" /root/.bashrc &> /dev/null
      wait
      sed -i "s/.*screenfetch.*/  \/bin\/true/g" /root/.bashrc &> /dev/null
      wait
    fi
  else
    if [ -f "/usr/bin/screenfetch" ]; then
      _mrun "apt-get remove screenfetch -y --purge --auto-remove -qq"
    fi
    if [ -e "/opt/local/bin/screenfetch" ]; then
      if [ ! -L "/usr/bin/screenfetch" ]; then
        ln -sf /opt/local/bin/screenfetch /usr/bin/screenfetch
      fi
      _FANCY_TEST=$(grep "fancynow" /root/.bashrc 2>&1)
      if [[ ! "${_FANCY_TEST}" =~ "fancynow" ]]; then
        echo "if [ ! -z "\$PS1" ]; then" >> /root/.bashrc
        echo "  /opt/local/bin/fancynow" >> /root/.bashrc
        echo "  /opt/local/bin/screenfetch" >> /root/.bashrc
        echo "fi" >> /root/.bashrc
        printf "\n" >> /root/.bashrc
      fi
    fi
  fi
}

#
# Set each named one-shot OS hop flag to NO in the cnf, wherever its line
# starts with it (indented or exported too), keeping the rest of the line,
# which may close a block. An unquoted value that could hide a command is
# left alone; a quoted one is replaced whole.
_hop_flag_set_no() {
  local _hopFlag
  for _hopFlag in "$@"; do
    sed -i -E "s/^([[:space:]]*(export[[:space:]]+)?${_hopFlag}=)(\"[^\"\\\\]*\"|'[^']*'|[^[:space:];&|\$\`\\\\()\"']*)([[:space:];&|#]|\$)/\1NO\4/" "${_barCnf}"
  done
  wait
}

#
# Cleanup for Barracuda cnf file.
_barracuda_cnf_cleanup() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _barracuda_cnf_cleanup"
  fi
  local _hopFlags
  ###
  ### legacy config cleanup start
  ###
  _LOCAL_UBUNTU_MIRROR_TEST=$(grep _LOCAL_UBUNTU_MIRROR ${_barCnf} 2>&1)
  if [[ "${_LOCAL_UBUNTU_MIRROR_TEST}" =~ "_LOCAL_UBUNTU_MIRROR" ]]; then
    sed -i "s/^_LOCAL_UBUNTU_MIRROR.*//g" ${_barCnf}
    wait
  fi
  _DB_ENGINE_TEST=$(grep _DB_ENGINE ${_barCnf} 2>&1)
  if [[ "${_DB_ENGINE_TEST}" =~ "_DB_ENGINE" ]]; then
    sed -i "s/^_DB_ENGINE.*//g" ${_barCnf}
    wait
  fi
  _INNODB_LOG_FILE_SIZE_TEST=$(grep _INNODB_LOG_FILE_SIZE ${_barCnf} 2>&1)
  if [[ "${_INNODB_LOG_FILE_SIZE_TEST}" =~ "_INNODB_LOG_FILE_SIZE" ]]; then
    sed -i "s/^_INNODB_LOG_FILE_SIZE.*//g" ${_barCnf}
    wait
  fi
  _USE_MYSQLTUNER_TEST=$(grep _USE_MYSQLTUNER ${_barCnf} 2>&1)
  if [[ "${_USE_MYSQLTUNER_TEST}" =~ "_USE_MYSQLTUNER" ]]; then
    sed -i "s/^_USE_MYSQLTUNER.*//g" ${_barCnf}
    wait
  fi
  _USE_STOCK_TEST=$(grep _USE_STOCK ${_barCnf} 2>&1)
  if [[ "${_USE_STOCK_TEST}" =~ "_USE_STOCK" ]]; then
    sed -i "s/^_USE_STOCK.*//g" ${_barCnf}
    wait
  fi
  _HTTP_WILDCARD_TEST=$(grep _HTTP_WILDCARD ${_barCnf} 2>&1)
  if [[ "${_HTTP_WILDCARD_TEST}" =~ "_HTTP_WILDCARD" ]]; then
    sed -i "s/^_HTTP_WILDCARD.*//g" ${_barCnf}
    wait
  fi
  _PHP_MODERN_ONLY_TEST=$(grep _PHP_MODERN_ONLY ${_barCnf} 2>&1)
  if [[ "${_PHP_MODERN_ONLY_TEST}" =~ "_PHP_MODERN_ONLY" ]]; then
    sed -i "s/^_PHP_MODERN_ONLY.*//g" ${_barCnf}
    wait
  fi
  _USE_SPEED_BOOSTER_TEST=$(grep _USE_SPEED_BOOSTER ${_barCnf} 2>&1)
  if [[ "${_USE_SPEED_BOOSTER_TEST}" =~ "_USE_SPEED_BOOSTER" ]]; then
    sed -i "s/^_USE_SPEED_BOOSTER.*//g" ${_barCnf}
    wait
  fi
  _PHP_INSTALL_NEW_TEST=$(grep _PHP_INSTALL_NEW ${_barCnf} 2>&1)
  if [[ "${_PHP_INSTALL_NEW_TEST}" =~ "_PHP_INSTALL_NEW" ]]; then
    sed -i "s/^_PHP_INSTALL_NEW.*//g" ${_barCnf}
    wait
  fi
  _CUSTOM_CONFIG_PHP_TEST=$(grep _CUSTOM_CONFIG_PHP ${_barCnf} 2>&1)
  if [[ "${_CUSTOM_CONFIG_PHP_TEST}" =~ "_CUSTOM_CONFIG_PHP" ]]; then
    sed -i "s/^_CUSTOM_CONFIG_PHP.*//g" ${_barCnf}
    wait
  fi
  _LOAD_LIMIT_ONE_TEST=$(grep _LOAD_LIMIT_ONE ${_barCnf} 2>&1)
  if [[ "${_LOAD_LIMIT_ONE_TEST}" =~ "_LOAD_LIMIT_ONE" ]]; then
    sed -i "s/^_LOAD_LIMIT_ONE.*//g" ${_barCnf}
    wait
  fi
  _LOAD_LIMIT_TWO_TEST=$(grep _LOAD_LIMIT_TWO ${_barCnf} 2>&1)
  if [[ "${_LOAD_LIMIT_TWO_TEST}" =~ "_LOAD_LIMIT_TWO" ]]; then
    sed -i "s/^_LOAD_LIMIT_TWO.*//g" ${_barCnf}
    wait
  fi
  _USE_MEMCACHED_TEST=$(grep _USE_MEMCACHED ${_barCnf} 2>&1)
  if [[ "${_USE_MEMCACHED_TEST}" =~ "_USE_MEMCACHED" ]]; then
    sed -i "s/^_USE_MEMCACHED.*//g" ${_barCnf}
    wait
  fi
  _PHP_ZEND_OPCACHE_TEST=$(grep _PHP_ZEND_OPCACHE ${_barCnf} 2>&1)
  if [[ "${_PHP_ZEND_OPCACHE_TEST}" =~ "_PHP_ZEND_OPCACHE" ]]; then
    sed -i "s/^_PHP_ZEND_OPCACHE.*//g" ${_barCnf}
    wait
  fi
  _BUILD_FROM_SRC_TEST=$(grep _BUILD_FROM_SRC ${_barCnf} 2>&1)
  if [[ "${_BUILD_FROM_SRC_TEST}" =~ "_BUILD_FROM_SRC" ]]; then
    sed -i "s/^_BUILD_FROM_SRC.*//g" ${_barCnf}
    wait
  fi
  _SSL_FROM_SOURCES_TEST=$(grep _SSL_FROM_SOURCES ${_barCnf} 2>&1)
  if [[ "${_SSL_FROM_SOURCES_TEST}" =~ "_SSL_FROM_SOURCES" ]]; then
    sed -i "s/^_SSL_FROM_SOURCES.*//g" ${_barCnf}
    wait
  fi
  # MyQuick source builds are an internal fallback now, never an operator
  # switch, so the key must not survive as something to flip back to YES.
  # The second sed drops the marker converter's provenance stamp, which an
  # anchored key delete would leave behind as a comment for a key that no
  # longer exists.
  _INSTALL_MYQUICK_SRC_TEST=$(grep _INSTALL_MYQUICK_SRC ${_barCnf} 2>&1)
  if [[ "${_INSTALL_MYQUICK_SRC_TEST}" =~ "_INSTALL_MYQUICK_SRC" ]]; then
    sed -i "/^_INSTALL_MYQUICK_SRC/d" ${_barCnf}
    wait
    sed -i "/^### _INSTALL_MYQUICK_SRC/d" ${_barCnf}
    wait
  fi
  # rsyslog has been the only supported syslogd since the sysklogd arms
  # were retired, but that retirement removed only the readers, so every
  # converted box still carries the dead key and its provenance stamp.
  _USE_SYSKLOGD_TEST=$(grep _USE_SYSKLOGD ${_barCnf} 2>&1)
  if [[ "${_USE_SYSKLOGD_TEST}" =~ "_USE_SYSKLOGD" ]]; then
    sed -i "/^_USE_SYSKLOGD/d" ${_barCnf}
    wait
    sed -i "/^### _USE_SYSKLOGD/d" ${_barCnf}
    wait
  fi
  ###
  ### legacy config cleanup end
  ###

  ###
  ### config cleanup start
  ###
  _NGX_FORCE_REINSTALL_TEST=$(grep _NGX_FORCE_REINSTALL ${_barCnf} 2>&1)
  if [[ "${_NGX_FORCE_REINSTALL_TEST}" =~ "_NGX_FORCE_REINSTALL" ]]; then
    sed -i "s/^_NGX_FORCE_REINSTALL.*//g" ${_barCnf}
    wait
  fi
  _PHP_FORCE_REINSTALL_TEST=$(grep _PHP_FORCE_REINSTALL ${_barCnf} 2>&1)
  if [[ "${_PHP_FORCE_REINSTALL_TEST}" =~ "_PHP_FORCE_REINSTALL" ]]; then
    sed -i "s/^_PHP_FORCE_REINSTALL.*//g" ${_barCnf}
    wait
  fi
  _SQL_FORCE_REINSTALL_TEST=$(grep _SQL_FORCE_REINSTALL ${_barCnf} 2>&1)
  if [[ "${_SQL_FORCE_REINSTALL_TEST}" =~ "_SQL_FORCE_REINSTALL" ]]; then
    sed -i "s/^_SQL_FORCE_REINSTALL.*//g" ${_barCnf}
    wait
  fi
  _SSL_FORCE_REINSTALL_TEST=$(grep _SSL_FORCE_REINSTALL ${_barCnf} 2>&1)
  if [[ "${_SSL_FORCE_REINSTALL_TEST}" =~ "_SSL_FORCE_REINSTALL" ]]; then
    sed -i "s/^_SSL_FORCE_REINSTALL.*//g" ${_barCnf}
    wait
  fi
  _SSH_FORCE_REINSTALL_TEST=$(grep _SSH_FORCE_REINSTALL ${_barCnf} 2>&1)
  if [[ "${_SSH_FORCE_REINSTALL_TEST}" =~ "_SSH_FORCE_REINSTALL" ]]; then
    sed -i "s/^_SSH_FORCE_REINSTALL.*//g" ${_barCnf}
    wait
  fi
  _GIT_FORCE_REINSTALL_TEST=$(grep _GIT_FORCE_REINSTALL ${_barCnf} 2>&1)
  if [[ "${_GIT_FORCE_REINSTALL_TEST}" =~ "_GIT_FORCE_REINSTALL" ]]; then
    sed -i "s/^_GIT_FORCE_REINSTALL.*//g" ${_barCnf}
    wait
  fi
  _FULL_FORCE_REINSTALL_TEST=$(grep _FULL_FORCE_REINSTALL ${_barCnf} 2>&1)
  if [[ "${_FULL_FORCE_REINSTALL_TEST}" =~ "_FULL_FORCE_REINSTALL" ]]; then
    sed -i "s/^_FULL_FORCE_REINSTALL.*//g" ${_barCnf}
    wait
  fi
  _DAEDALUS_TO_EXCALIBUR_TEST=$(grep _DAEDALUS_TO_EXCALIBUR ${_barCnf} 2>&1)
  if [[ "${_DAEDALUS_TO_EXCALIBUR_TEST}" =~ "_DAEDALUS_TO_EXCALIBUR" ]]; then
    sed -i "s/^_DAEDALUS_TO_EXCALIBUR=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _TRIXIE_TO_EXCALIBUR_TEST=$(grep _TRIXIE_TO_EXCALIBUR ${_barCnf} 2>&1)
  if [[ "${_TRIXIE_TO_EXCALIBUR_TEST}" =~ "_TRIXIE_TO_EXCALIBUR" ]]; then
    sed -i "s/^_TRIXIE_TO_EXCALIBUR=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _BOOKWORM_TO_DAEDALUS_TEST=$(grep _BOOKWORM_TO_DAEDALUS ${_barCnf} 2>&1)
  if [[ "${_BOOKWORM_TO_DAEDALUS_TEST}" =~ "_BOOKWORM_TO_DAEDALUS" ]]; then
    sed -i "s/^_BOOKWORM_TO_DAEDALUS=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _CHIMAERA_TO_DAEDALUS_TEST=$(grep _CHIMAERA_TO_DAEDALUS ${_barCnf} 2>&1)
  if [[ "${_CHIMAERA_TO_DAEDALUS_TEST}" =~ "_CHIMAERA_TO_DAEDALUS" ]]; then
    sed -i "s/^_CHIMAERA_TO_DAEDALUS=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _BULLSEYE_TO_CHIMAERA_TEST=$(grep _BULLSEYE_TO_CHIMAERA ${_barCnf} 2>&1)
  if [[ "${_BULLSEYE_TO_CHIMAERA_TEST}" =~ "_BULLSEYE_TO_CHIMAERA" ]]; then
    sed -i "s/^_BULLSEYE_TO_CHIMAERA=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _BOOKWORM_TO_TRIXIE_TEST=$(grep _BOOKWORM_TO_TRIXIE "${_barCnf}" 2>&1)
  if [[ "${_BOOKWORM_TO_TRIXIE_TEST}" =~ "_BOOKWORM_TO_TRIXIE" ]]; then
    sed -i "s/^_BOOKWORM_TO_TRIXIE=[^;&|]*$//g" "${_barCnf}"
    wait
  fi
  _BULLSEYE_TO_BOOKWORM_TEST=$(grep _BULLSEYE_TO_BOOKWORM ${_barCnf} 2>&1)
  if [[ "${_BULLSEYE_TO_BOOKWORM_TEST}" =~ "_BULLSEYE_TO_BOOKWORM" ]]; then
    sed -i "s/^_BULLSEYE_TO_BOOKWORM=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _BEOWULF_TO_CHIMAERA_TEST=$(grep _BEOWULF_TO_CHIMAERA ${_barCnf} 2>&1)
  if [[ "${_BEOWULF_TO_CHIMAERA_TEST}" =~ "_BEOWULF_TO_CHIMAERA" ]]; then
    sed -i "s/^_BEOWULF_TO_CHIMAERA=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _BUSTER_TO_BEOWULF_TEST=$(grep _BUSTER_TO_BEOWULF ${_barCnf} 2>&1)
  if [[ "${_BUSTER_TO_BEOWULF_TEST}" =~ "_BUSTER_TO_BEOWULF" ]]; then
    sed -i "s/^_BUSTER_TO_BEOWULF=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _STRETCH_TO_BEOWULF_TEST=$(grep _STRETCH_TO_BEOWULF ${_barCnf} 2>&1)
  if [[ "${_STRETCH_TO_BEOWULF_TEST}" =~ "_STRETCH_TO_BEOWULF" ]]; then
    sed -i "s/^_STRETCH_TO_BEOWULF=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _JESSIE_TO_BEOWULF_TEST=$(grep _JESSIE_TO_BEOWULF ${_barCnf} 2>&1)
  if [[ "${_JESSIE_TO_BEOWULF_TEST}" =~ "_JESSIE_TO_BEOWULF" ]]; then
    sed -i "s/^_JESSIE_TO_BEOWULF=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _BUSTER_TO_BULLSEYE_TEST=$(grep _BUSTER_TO_BULLSEYE ${_barCnf} 2>&1)
  if [[ "${_BUSTER_TO_BULLSEYE_TEST}" =~ "_BUSTER_TO_BULLSEYE" ]]; then
    sed -i "s/^_BUSTER_TO_BULLSEYE=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _STRETCH_TO_BUSTER_TEST=$(grep _STRETCH_TO_BUSTER ${_barCnf} 2>&1)
  if [[ "${_STRETCH_TO_BUSTER_TEST}" =~ "_STRETCH_TO_BUSTER" ]]; then
    sed -i "s/^_STRETCH_TO_BUSTER=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _JESSIE_TO_STRETCH_TEST=$(grep _JESSIE_TO_STRETCH ${_barCnf} 2>&1)
  if [[ "${_JESSIE_TO_STRETCH_TEST}" =~ "_JESSIE_TO_STRETCH" ]]; then
    sed -i "s/^_JESSIE_TO_STRETCH=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _WHEEZY_TO_JESSIE_TEST=$(grep _WHEEZY_TO_JESSIE ${_barCnf} 2>&1)
  if [[ "${_WHEEZY_TO_JESSIE_TEST}" =~ "_WHEEZY_TO_JESSIE" ]]; then
    sed -i "s/^_WHEEZY_TO_JESSIE=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _SQUEEZE_TO_WHEEZY_TEST=$(grep _SQUEEZE_TO_WHEEZY ${_barCnf} 2>&1)
  if [[ "${_SQUEEZE_TO_WHEEZY_TEST}" =~ "_SQUEEZE_TO_WHEEZY" ]]; then
    sed -i "s/^_SQUEEZE_TO_WHEEZY=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  _LENNY_TO_SQUEEZE_TEST=$(grep _LENNY_TO_SQUEEZE ${_barCnf} 2>&1)
  if [[ "${_LENNY_TO_SQUEEZE_TEST}" =~ "_LENNY_TO_SQUEEZE" ]]; then
    sed -i "s/^_LENNY_TO_SQUEEZE=[^;&|]*$//g" ${_barCnf}
    wait
  fi
  # The strips above drop a hop flag that is alone on its line at the line
  # start. The cnf is sourced, so an exported or indented one, or one with
  # more after it on its line, counts too.
  _hopFlags="_DAEDALUS_TO_EXCALIBUR _TRIXIE_TO_EXCALIBUR _BOOKWORM_TO_DAEDALUS"
  _hopFlags="${_hopFlags} _CHIMAERA_TO_DAEDALUS _BULLSEYE_TO_CHIMAERA"
  _hopFlags="${_hopFlags} _BOOKWORM_TO_TRIXIE _BULLSEYE_TO_BOOKWORM"
  _hopFlags="${_hopFlags} _BEOWULF_TO_CHIMAERA _BUSTER_TO_BEOWULF"
  _hopFlags="${_hopFlags} _STRETCH_TO_BEOWULF _JESSIE_TO_BEOWULF"
  _hopFlags="${_hopFlags} _BUSTER_TO_BULLSEYE _STRETCH_TO_BUSTER"
  _hopFlags="${_hopFlags} _JESSIE_TO_STRETCH _WHEEZY_TO_JESSIE"
  _hopFlags="${_hopFlags} _SQUEEZE_TO_WHEEZY _LENNY_TO_SQUEEZE"
  _hop_flag_set_no ${_hopFlags}
  sed -i "/^$/d" ${_barCnf}
  wait
  ###
  ### config cleanup end
  ###
}

#
# Sort and de-duplicate versions in _PHP_MULTI_INSTALL.
_php_multi_uniq() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_multi_uniq"
  fi
  _uniqPHPv=
  rm -f /var/backups/_vPHP.txt
  for _vPHP in `echo ${_PHP_MULTI_INSTALL} \
    | sort \
    | uniq`; do
    echo "${_vPHP}" >> /var/backups/_vPHP.txt
  done
  for _vPHP in `cat /var/backups/_vPHP.txt \
    | sort \
    | uniq`; do
    if [ -z "${_uniqPHPv}" ]; then
      _uniqPHPv="${_vPHP}"
    else
      _uniqPHPv="${_uniqPHPv} ${_vPHP}"
    fi
  done
  _PHP_MULTI_INSTALL="${_uniqPHPv}"
}

#
# A two-digit PHP version (74) in the dotted form (7.4); nothing for anything
# else.
_php_vrn_dotted() {
  case "$1" in
    56|70|71|72|73|74|80|81|82|83|84|85|86) echo "${1:0:1}.${1:1:1}" ;;
  esac
}

#
# Whether an account asks for PHP 8.6, the newest version, which a box gets
# only on request: fpm.info or cli.info whose whole value is 8.6 (86 too, as
# the ltd worker reads them), or a multi-fpm.info row that pins a site to it
# (its second field; a '#' row is a comment), the worker's own
# place.holder.dont.remove row included, as for the other versions. 8.6
# inside a comment, a domain or a longer value does not count;
# _php_if_versions_cleanup_cnf skips comment rows and domains too.
_php_eight_six_asked() {
  local _c _f _v _a
  for _c in /data/disk/*/static/control; do
    # the account's own directory: never a link, never a FIFO opened, and
    # never one another account made
    _acct_in_real_dir "${_c}" true || continue
    _a="${_c#/data/disk/}"
    _acct_ctrl_own_seen "${_a%%/*}" || continue
    for _f in fpm.info cli.info; do
      _v="$(_acct_read_in "${_c}" "${_f}" | tr -cd '0-9.')"
      case "${_v}" in
        8.6|86) return 0 ;;
      esac
    done
    [ -e "${_c}/multi-fpm.info" ] || continue
    _v="$(_acct_read_in "${_c}" multi-fpm.info \
      | awk '$1 !~ /^#/ && NF >= 2 {
          v = $2; gsub(/[^0-9]/, "", v); if (v == "86") n++ } END { print n + 0 }')"
    [ "${_v}" -gt 0 ] && return 0
  done
  return 1
}

#
# Whether PHP 8.6 belongs to this box's PHP set by default: on a hosted or
# remotely managed system (_if_hosted_sys) it does, under the gates of the 8.4
# _php_if_versions_cleanup_cnf adds there: no single-PHP mode, no major OS
# upgrade under way (a run-to-* marker), a modern OpenSSL, and a release that
# ships an 8.6. A self-hosted system gets 8.6 only when its cnf lists it or an
# account asks for it (_php_eight_six_asked).
_php_eight_six_hosted() {
  _if_hosted_sys
  [ "${_hostedSys}" = "YES" ] || return 1
  case "${_PHP_SINGLE_INSTALL}" in
    8.3|8.4|8.5|8.6) return 1 ;;
  esac
  [ -n "${_PHP86_VRN}" ] || return 1
  if [ -e "/root/.run-to-excalibur.cnf" ] \
    || [ -e "/root/.run-to-daedalus.cnf" ] \
    || [ -e "/root/.run-to-chimaera.cnf" ] \
    || [ -e "/root/.run-to-beowulf.cnf" ]; then
    return 1
  fi
  [ "${_OPENSSL_NEW_VRN}" != "${_OPENSSL_LEGACY_VRN}" ] \
    && [ "${_OPENSSL_NEW_VRN}" != "${_OPENSSL_EOL_VRN}" ]
}

#
# The default path of _php_if_versions_cleanup_cnf keeps the cnf's
# _PHP_MULTI_INSTALL as it is: where _php_eight_six_hosted says so, 8.6 joins
# that list, in this pass and in /root/.barracuda.cnf, so every reader of the
# cnf sees the set the pass builds. Once listed, nothing is changed again.
_php_eight_six_hosted_cnf() {
  local _cur
  case " ${_PHP_MULTI_INSTALL} " in
    *" 8.6 "*) ;;
    *)
      _PHP_MULTI_INSTALL="${_PHP_MULTI_INSTALL:+${_PHP_MULTI_INSTALL} }8.6"
      export _PHP_MULTI_INSTALL
      _msg "INFO: PHP 8.6 added to _PHP_MULTI_INSTALL (hosted system default)"
      ;;
  esac
  [ -e "${_barCnf}" ] || return 0
  case "${_PHP_MULTI_INSTALL}" in
    *[!0-9.\ ]*) return 1 ;;
  esac
  _cur="$(grep "^_PHP_MULTI_INSTALL=" "${_barCnf}" 2> /dev/null | tail -n 1)"
  _cur="${_cur#_PHP_MULTI_INSTALL=}"
  _cur="${_cur//[\"\']/}"
  case " ${_cur} " in
    *" 8.6 "*) return 0 ;;
  esac
  if grep -q "^_PHP_MULTI_INSTALL=" "${_barCnf}" 2> /dev/null; then
    sed -i "s/^_PHP_MULTI_INSTALL=.*/_PHP_MULTI_INSTALL=\"${_PHP_MULTI_INSTALL}\"/" "${_barCnf}"
  else
    echo "_PHP_MULTI_INSTALL=\"${_PHP_MULTI_INSTALL}\"" >> "${_barCnf}"
  fi
}

#
# The PHP versions the accounts pin that the dotted greps of
# _php_if_versions_cleanup_cnf miss, so the cleanup does not disable them:
# - a two-digit version in fpm.info, cli.info or a multi-fpm.info row (the ltd
#   worker reads 74 as 7.4); 8.6 in these files is read by
#   _php_eight_six_asked only;
# - of the versions installed now, every one a cli-per-platform.info or
#   fpm-per-platform.info line names (read as websh and the ltd worker read
#   them: the first 64 KiB and 200 lines, '#' opening a comment, a line counting
#   only as "<folder> <version>"), and the one the phpNN.info switches steer the
#   command line to (the highest switch whose PHP is installed). A line or
#   switch naming a PHP that is not installed is ignored by both, so it adds
#   nothing here either.
_php_versions_pinned_more() {
  local _c _f _v _k _rest _line _e _mk _txt _n _out="" _a
  for _c in /data/disk/*/static/control; do
    # the account's own directory: never a link, never a FIFO opened, and
    # never one another account made
    _acct_in_real_dir "${_c}" true || continue
    _a="${_c#/data/disk/}"
    _acct_ctrl_own_seen "${_a%%/*}" || continue
    for _f in fpm.info cli.info; do
      _v="$(_php_vrn_dotted "$(_acct_read_in "${_c}" "${_f}" | tr -cd '0-9')")"
      [ -n "${_v}" ] && [ "${_v}" != "8.6" ] && _out="${_out} ${_v}"
    done
    if [ -e "${_c}/multi-fpm.info" ]; then
      # one row per site: "<site> <version>", '#' opening a comment row, the
      # version the digits of its field. Taken for the whole file by one
      # pipeline, each version once: no process per row, and no shell
      # pattern substitution, whose cost grows with the square of a field's
      # length.
      _v="$(_acct_read_in "${_c}" multi-fpm.info \
        | awk '$1 !~ /^#/ && NF >= 2 { print $2 }' \
        | tr -cd '0-9\n' \
        | grep -xE '56|7[0-4]|8[0-5]' \
        | sort -u \
        | sed 's/^\(.\)\(.\)$/ \1.\2/' \
        | tr -d '\n')"
      _out="${_out}${_v}"
    fi
    for _f in cli-per-platform.info fpm-per-platform.info; do
      [ -e "${_c}/${_f}" ] || continue
      _txt=""; _n=0
      _txt="$(_acct_read_in "${_c}" "${_f}" | head -c 65536)"
      while IFS= read -r _line; do
        _n=$(( _n + 1 ))
        [ "${_n}" -gt 200 ] && break
        _line="${_line%%#*}"
        read -r _k _v _rest <<< "${_line}"
        [ -n "${_k}" ] && [ -n "${_v}" ] && [ -z "${_rest}" ] || continue
        _v="${_v//[^0-9]/}"
        [ -x "/opt/php${_v}/bin/php" ] || continue
        _v="$(_php_vrn_dotted "${_v}")"
        [ -n "${_v}" ] && _out="${_out} ${_v}"
      done <<< "${_txt}"
    done
    _mk=""
    for _e in 56 70 71 72 73 74 80 81 82 83 84 85 86; do
      [ -e "${_c}/php${_e}.info" ] && [ -x "/opt/php${_e}/bin/php" ] && _mk="${_e}"
    done
    [ -n "${_mk}" ] && _out="${_out} $(_php_vrn_dotted "${_mk}")"
  done
  echo "${_out}"
}

#
# Cleanup for legacy PHP versions.
_php_legacy_versions_cleanup_cnf() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_legacy_versions_cleanup_cnf"
  fi
  # the PHP choices below are read only from control folders the accounts own
  _acct_ctrl_judge_all
  _PHP_CLI_LEGACY_IF_USED_A=$(_acct_read_all log cli.txt | grep "5\.2" 2>&1)
  _PHP_CLI_LEGACY_IF_USED_B=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "5\.2" 2>&1)
  _PHP_CLI_LEGACY_IF_USED_C=$(grep "CLI.*5\.2" /root/.*.octopus.cnf 2>&1)
  if [[ "${_PHP_CLI_LEGACY_IF_USED_A}" =~ "5.2" ]] \
    || [[ "${_PHP_CLI_LEGACY_IF_USED_B}" =~ "5.2" ]] \
    || [[ "${_PHP_CLI_LEGACY_IF_USED_C}" =~ "5.2" ]]; then
    if [ -e "/opt/php52/bin/php" ] || [ -e "/etc/init.d/php52-fpm" ]; then
      echo " "
      _msg "Legacy PHP-CLI 5.2 is used on this system but will be removed"
    fi
  fi

  _PHP_FPM_LEGACY_IF_USED_A=$(_acct_read_all log fpm.txt | grep "5\.2" 2>&1)
  _PHP_FPM_LEGACY_IF_USED_B=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "5\.2" 2>&1)
  _PHP_FPM_LEGACY_IF_USED_C=$(grep "FPM.*5\.2" /root/.*.octopus.cnf 2>&1)
  if [[ "${_PHP_FPM_LEGACY_IF_USED_A}" =~ "5.2" ]] \
    || [[ "${_PHP_FPM_LEGACY_IF_USED_B}" =~ "5.2" ]] \
    || [[ "${_PHP_FPM_LEGACY_IF_USED_C}" =~ "5.2" ]]; then
    if [ -e "/opt/php52/bin/php" ] || [ -e "/etc/init.d/php52-fpm" ]; then
      _msg "Legacy PHP-FPM 5.2 is used on this system but will be removed"
      echo " "
    fi
  fi

  _PHP_CLI_LEGACY_IF_USED_A=$(_acct_read_all log cli.txt | grep "5\.3" 2>&1)
  _PHP_CLI_LEGACY_IF_USED_B=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "5\.3" 2>&1)
  _PHP_CLI_LEGACY_IF_USED_C=$(grep "CLI.*5\.3" /root/.*.octopus.cnf 2>&1)
  if [[ "${_PHP_CLI_LEGACY_IF_USED_A}" =~ "5.3" ]] \
    || [[ "${_PHP_CLI_LEGACY_IF_USED_B}" =~ "5.3" ]] \
    || [[ "${_PHP_CLI_LEGACY_IF_USED_C}" =~ "5.3" ]]; then
    if [ -e "/opt/php53/bin/php" ] || [ -e "/etc/init.d/php53-fpm" ]; then
      echo " "
      _msg "Legacy PHP-CLI 5.3 is used on this system but will be removed"
    fi
  fi

  _PHP_FPM_LEGACY_IF_USED_A=$(_acct_read_all log fpm.txt | grep "5\.3" 2>&1)
  _PHP_FPM_LEGACY_IF_USED_B=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "5\.3" 2>&1)
  _PHP_FPM_LEGACY_IF_USED_C=$(grep "FPM.*5\.3" /root/.*.octopus.cnf 2>&1)
  if [[ "${_PHP_FPM_LEGACY_IF_USED_A}" =~ "5.3" ]] \
    || [[ "${_PHP_FPM_LEGACY_IF_USED_B}" =~ "5.3" ]] \
    || [[ "${_PHP_FPM_LEGACY_IF_USED_C}" =~ "5.3" ]]; then
    if [ -e "/opt/php53/bin/php" ] || [ -e "/etc/init.d/php53-fpm" ]; then
      _msg "Legacy PHP-FPM 5.3 is used on this system but will be removed"
      echo " "
    fi
  fi

  _PHP_CLI_LEGACY_IF_USED_A=$(_acct_read_all log cli.txt | grep "5\.4" 2>&1)
  _PHP_CLI_LEGACY_IF_USED_B=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "5\.4" 2>&1)
  _PHP_CLI_LEGACY_IF_USED_C=$(grep "CLI.*5\.4" /root/.*.octopus.cnf 2>&1)
  if [[ "${_PHP_CLI_LEGACY_IF_USED_A}" =~ "5.4" ]] \
    || [[ "${_PHP_CLI_LEGACY_IF_USED_B}" =~ "5.4" ]] \
    || [[ "${_PHP_CLI_LEGACY_IF_USED_C}" =~ "5.4" ]]; then
    if [ -e "/opt/php54/bin/php" ] || [ -e "/etc/init.d/php54-fpm" ]; then
      echo " "
      _msg "Legacy PHP-CLI 5.4 is used on this system but will be removed"
    fi
  fi

  _PHP_FPM_LEGACY_IF_USED_A=$(_acct_read_all log fpm.txt | grep "5\.4" 2>&1)
  _PHP_FPM_LEGACY_IF_USED_B=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "5\.4" 2>&1)
  _PHP_FPM_LEGACY_IF_USED_C=$(grep "FPM.*5\.4" /root/.*.octopus.cnf 2>&1)
  if [[ "${_PHP_FPM_LEGACY_IF_USED_A}" =~ "5.4" ]] \
    || [[ "${_PHP_FPM_LEGACY_IF_USED_B}" =~ "5.4" ]] \
    || [[ "${_PHP_FPM_LEGACY_IF_USED_C}" =~ "5.4" ]]; then
    if [ -e "/opt/php54/bin/php" ] || [ -e "/etc/init.d/php54-fpm" ]; then
      _msg "Legacy PHP-FPM 5.4 is used on this system but will be removed"
      echo " "
    fi
  fi

  _PHP_CLI_LEGACY_IF_USED_A=$(_acct_read_all log cli.txt | grep "5\.5" 2>&1)
  _PHP_CLI_LEGACY_IF_USED_B=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "5\.5" 2>&1)
  _PHP_CLI_LEGACY_IF_USED_C=$(grep "CLI.*5\.5" /root/.*.octopus.cnf 2>&1)
  if [[ "${_PHP_CLI_LEGACY_IF_USED_A}" =~ "5.5" ]] \
    || [[ "${_PHP_CLI_LEGACY_IF_USED_B}" =~ "5.5" ]] \
    || [[ "${_PHP_CLI_LEGACY_IF_USED_C}" =~ "5.5" ]]; then
    if [ -e "/opt/php55/bin/php" ] || [ -e "/etc/init.d/php55-fpm" ]; then
      echo " "
      _msg "Legacy PHP-CLI 5.5 is used on this system but will be removed"
    fi
  fi

  _PHP_FPM_LEGACY_IF_USED_A=$(_acct_read_all log fpm.txt | grep "5\.5" 2>&1)
  _PHP_FPM_LEGACY_IF_USED_B=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "5\.5" 2>&1)
  _PHP_FPM_LEGACY_IF_USED_C=$(grep "FPM.*5\.5" /root/.*.octopus.cnf 2>&1)
  if [[ "${_PHP_FPM_LEGACY_IF_USED_A}" =~ "5.5" ]] \
    || [[ "${_PHP_FPM_LEGACY_IF_USED_B}" =~ "5.5" ]] \
    || [[ "${_PHP_FPM_LEGACY_IF_USED_C}" =~ "5.5" ]]; then
    if [ -e "/opt/php55/bin/php" ] || [ -e "/etc/init.d/php55-fpm" ]; then
      _msg "Legacy PHP-FPM 5.5 is used on this system but will be removed"
      echo " "
    fi
  fi

  _PHP_MULTI_INSTALL_TEST=$(grep _PHP_MULTI_INSTALL ${_barCnf} 2>&1)

  if [[ "${_PHP_MULTI_INSTALL_TEST}" =~ "5.2" ]]; then
    _R_M=5.2
    _PHP_MULTI_INSTALL=${_PHP_MULTI_INSTALL%%${_R_M}}
    sed -i "s/^_PHP_MULTI_INSTALL.*/_PHP_MULTI_INSTALL=\"${_PHP_MULTI_INSTALL}\"/g" ${_barCnf}
    wait
    sed -i "/^$/d" ${_barCnf}
    wait
  fi

  if [[ "${_PHP_MULTI_INSTALL_TEST}" =~ "5.3" ]]; then
    _R_M=5.3
    _PHP_MULTI_INSTALL=${_PHP_MULTI_INSTALL%%${_R_M}}
    sed -i "s/^_PHP_MULTI_INSTALL.*/_PHP_MULTI_INSTALL=\"${_PHP_MULTI_INSTALL}\"/g" ${_barCnf}
    wait
    sed -i "/^$/d" ${_barCnf}
    wait
  fi

  if [[ "${_PHP_MULTI_INSTALL_TEST}" =~ "5.4" ]]; then
    _R_M=5.4
    _PHP_MULTI_INSTALL=${_PHP_MULTI_INSTALL%%${_R_M}}
    sed -i "s/^_PHP_MULTI_INSTALL.*/_PHP_MULTI_INSTALL=\"${_PHP_MULTI_INSTALL}\"/g" ${_barCnf}
    wait
    sed -i "/^$/d" ${_barCnf}
    wait
  fi

  if [[ "${_PHP_MULTI_INSTALL_TEST}" =~ "5.5" ]]; then
    _R_M=5.5
    _PHP_MULTI_INSTALL=${_PHP_MULTI_INSTALL%%${_R_M}}
    sed -i "s/^_PHP_MULTI_INSTALL.*/_PHP_MULTI_INSTALL=\"${_PHP_MULTI_INSTALL}\"/g" ${_barCnf}
    wait
    sed -i "/^$/d" ${_barCnf}
    wait
  fi

  if [ -e "/etc/init.d/php-fpm" ]; then
    _mrun "service php-fpm stop"
    _mrun "update-rc.d -f php-fpm remove"
    rm -f /etc/init.d/php-fpm
  fi
  if [ -e "/etc/init.d/php52-fpm" ]; then
    _mrun "service php52-fpm stop"
    _mrun "update-rc.d -f php52-fpm remove"
    rm -f /etc/init.d/php52-fpm
  fi
  if [ -e "/etc/init.d/php53-fpm" ]; then
    _mrun "service php53-fpm stop"
    _mrun "update-rc.d -f php53-fpm remove"
    rm -f /etc/init.d/php53-fpm
  fi
  if [ -e "/etc/init.d/php54-fpm" ]; then
    _mrun "service php54-fpm stop"
    _mrun "update-rc.d -f php54-fpm remove"
    rm -f /etc/init.d/php54-fpm
  fi
  if [ -e "/etc/init.d/php55-fpm" ]; then
    _mrun "service php55-fpm stop"
    _mrun "update-rc.d -f php55-fpm remove"
    rm -f /etc/init.d/php55-fpm
  fi

  _VMFAMILY=XEN
  _VM_TEST="$(uname -a)"
  if [[ "${_VM_TEST}" =~ "-beng" ]]; then
    _VMFAMILY="VS"
  fi
}

#
# A finalized relay runs only the PHP its local control panels answer
# through: xtrim finalize names those versions in /root/.proxy.cnf
# (_XTRIM_FPM_KEEP) and parks every other one. True, with the set in
# _PROXY_PHP_KEEP (dotted, as _PHP_MULTI_INSTALL holds it), when the marker
# names it and the box is no standby and no box a move prepares as one,
# which serve again. The box's own FPM and CLI versions are in the set
# whatever the marker says (the master panel and its cron need both, and a
# php key or a single-PHP switch may have moved them since the finalize),
# and in single-PHP mode the set is that version alone once it is installed
# (until a pass has built it, the set keeps it beside the others, so nothing
# running is parked before its successor exists).
_php_proxy_relay_keep() {
  local _l _v _out="" _add=""
  _PROXY_PHP_KEEP=""
  [ -f "/root/.proxy.cnf" ] && [ ! -L "/root/.proxy.cnf" ] || return 1
  [ ! -e "/root/.standby.cnf" ] && [ ! -e "/root/.standby.prep.cnf" ] || return 1
  _l=$(grep -m1 '^_XTRIM_FPM_KEEP=' /root/.proxy.cnf 2> /dev/null | cut -d= -f2- | tr -c '0-9' ' ')
  for _v in ${_l}; do
    [[ "${_v}" =~ ^[5-8][0-9]$ ]] || continue
    _out="${_out} ${_v:0:1}.${_v:1:1}"
  done
  [ -n "${_out}" ] || return 1
  case "${_PHP_SINGLE_INSTALL}" in
    8.3|8.4|8.5|8.6)
      if [ -x "/opt/php${_PHP_SINGLE_INSTALL//./}/bin/php" ]; then
        _PROXY_PHP_KEEP="${_PHP_SINGLE_INSTALL}"
      else
        [[ " ${_out} " == *" ${_PHP_SINGLE_INSTALL} "* ]] || _out="${_out} ${_PHP_SINGLE_INSTALL}"
        _PROXY_PHP_KEEP="${_out# }"
      fi
      return 0
      ;;
  esac
  for _v in "${_PHP_FPM_VERSION}" "${_PHP_CLI_VERSION}"; do
    [[ "${_v}" =~ ^[5-8]\.[0-9]$ ]] || continue
    [[ " ${_out} ${_add} " == *" ${_v} "* ]] || _add="${_add} ${_v}"
  done
  if [ -n "${_add}" ]; then
    _msg "NOTE: /root/.proxy.cnf keeps PHP${_out}; _PHP_FPM_VERSION=${_PHP_FPM_VERSION} and _PHP_CLI_VERSION=${_PHP_CLI_VERSION} add${_add}: give both the same version, then run xtrim finalize again to keep one"
  fi
  _PROXY_PHP_KEEP="${_out# }${_add}"
  return 0
}

#
# Cleanup for PHP versions list.
_php_if_versions_cleanup_cnf() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_if_versions_cleanup_cnf"
  fi
  # A finalized relay: the list is the PHP its local panels answer through
  # and the box's own FPM and CLI versions, whatever the accounts' control
  # files, a php-min, php-all or php-max list or the hosted defaults would
  # name, and every other version is parked on every pass, the cleanup mark
  # or none.
  if [ "${_STATUS}" = "UPGRADE" ] && _php_proxy_relay_keep; then
    _msg "INFO: finalized proxy: PHP ${_PROXY_PHP_KEEP} alone, every other version parked"
    _PHP_MULTI_INSTALL="${_PROXY_PHP_KEEP}"
    _php_multi_uniq
    export _PHP_MULTI_INSTALL="${_PHP_MULTI_INSTALL}"
    sed -i "s/^_PHP_MULTI_INSTALL.*//g" ${_barCnf}
    wait
    sed -i "s/^_PHP_ORIG_MULTI.*//g" ${_barCnf}
    wait
    sed -i "/^$/d" ${_barCnf}
    wait
    echo "_PHP_MULTI_INSTALL=\"${_PHP_MULTI_INSTALL}\"" >> ${_barCnf}
    _PHP_MULTI_OPTIM="${_PHP_MULTI_INSTALL}"
    export _PHP_MULTI_OPTIM="${_PHP_MULTI_OPTIM}"
    _php_not_used_disable
    return 0
  fi
  # the PHP choices below are read only from control folders the accounts own
  _acct_ctrl_judge_all
  if [ -e "/root/.allow-php-multi-install-cleanup.cnf" ] \
    || [ -e "/root/.run-to-excalibur.cnf" ] \
    || [ -e "/root/.run-to-daedalus.cnf" ] \
    || [ -e "/root/.run-to-chimaera.cnf" ] \
    || [ -e "/root/.run-to-beowulf.cnf" ]; then
    _AUTO_PHP_CLEANUP=YES
  else
    _AUTO_PHP_CLEANUP=NO
  fi
  if [ "${_STATUS}" != "UPGRADE" ]; then
    _AUTO_PHP_CLEANUP=NO
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: _AUTO_PHP_CLEANUP is disabled during ${_STATUS}"
    fi
  else
    if [ ! -e "/data/u" ]; then
      _AUTO_PHP_CLEANUP=NO
      _msg "INFO: Since no /data/u thus _AUTO_PHP_CLEANUP=NO during ${_STATUS}"
      sleep 3
      _msg "HINT: the cleanup will not work until you install Octopus instance"
    fi
    if [ ! -e "/var/aegir/.drush/hm.alias.drushrc.php" ]; then
      _AUTO_PHP_CLEANUP=NO
      _msg "ALRT: Your Ægir Master Instance looks broken!"
      sleep 8
      _msg "HINT: Please run full upgrade with 'barracuda up-lts' command"
      sleep 3
      _msg "ALSO: Since no /var/aegir/drush/vendor thus _AUTO_PHP_CLEANUP=NO"
    fi
  fi
  if [ "${_AUTO_PHP_CLEANUP}" = "YES" ]; then
    ### Make sure that _PHP_SINGLE_INSTALL takes precedence
    if [ ! -z "${_PHP_SINGLE_INSTALL}" ]; then
      if [ "${_PHP_SINGLE_INSTALL}" = "8.6" ] \
        || [ "${_PHP_SINGLE_INSTALL}" = "8.5" ] \
        || [ "${_PHP_SINGLE_INSTALL}" = "8.4" ] \
        || [ "${_PHP_SINGLE_INSTALL}" = "8.3" ]; then
        _PHP_MULTI_INSTALL=${_PHP_SINGLE_INSTALL}
        _PHP_CLI_VERSION=${_PHP_SINGLE_INSTALL}
        _PHP_FPM_VERSION=${_PHP_SINGLE_INSTALL}
      fi
    else
      ### Make sure that _PHP_MULTI_INSTALL includes _PHP_FPM_VERSION, and
      ### _PHP_CLI_VERSION: the Ægir Master upgrade refuses to run without
      ### that one, and no account need use it
      if [ "${_OPENSSL_NEW_VRN}" = "${_OPENSSL_LEGACY_VRN}" ]; then
        _PHP_CLI_VERSION=7.4
        _PHP_FPM_VERSION=7.4
      fi
      _local_PHP_MULTI_INSTALL="${_PHP_FPM_VERSION} ${_PHP_CLI_VERSION}"

      ### The control panels' own pools run on the version _HM_FPM_VERSION
      ### names while it is installed: that version stays
      _hmFpmV="${_HM_FPM_VERSION//[^0-9]/}"
      if [ -n "${_hmFpmV}" ] && [ -x "/opt/php${_hmFpmV}/bin/php" ] \
        && [ "$(echo "${_HM_FPM_POOL}" | tr '[:lower:]' '[:upper:]')" != "NO" ]; then
        _hmFpmV="$(_php_vrn_dotted "${_hmFpmV}")"
        [ -n "${_hmFpmV}" ] && _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_hmFpmV}"
      fi
      ### So does the version of each new panel's pool (_PANEL_UI)
      for _uiFpmV in /opt/php[0-9][0-9]/etc/pool.d/*.u[0-9][0-9].conf; do
        [ -e "${_uiFpmV}" ] || continue
        _uiFpmV="${_uiFpmV#/opt/php}"
        _uiFpmV="$(_php_vrn_dotted "${_uiFpmV%%/*}")"
        [ -n "${_uiFpmV}" ] && _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_uiFpmV}"
      done

      ### Include only used PHP versions on major automated OS upgrades
      _STRICT_LIMIT_PHP=NO
      if [ -e "/root/.run-to-excalibur.cnf" ] \
        || [ -e "/root/.run-to-daedalus.cnf" ] \
        || [ -e "/root/.run-to-chimaera.cnf" ] \
        || [ -e "/root/.run-to-beowulf.cnf" ]; then
        _STRICT_LIMIT_PHP=YES
      fi

      ### Include PHP 8.4 if conditions are met
      _if_hosted_sys
      if [ "${_STRICT_LIMIT_PHP}" = "NO" ]; then
        if [ "${_INCLUDE_PHP_LATEST}" = "YES" ] \
          || [ -e "/root/.include-php-latest.cnf" ] \
          || [ "${_hostedSys}" = "YES" ]; then
          if [ "${_OPENSSL_NEW_VRN}" != "${_OPENSSL_LEGACY_VRN}" ] \
            && [ "${_OPENSSL_NEW_VRN}" != "${_OPENSSL_EOL_VRN}" ]; then
            _local_PHP_MULTI_INSTALL="8.4 ${_local_PHP_MULTI_INSTALL}"
          fi
        fi
      fi
      ### Hosted and managed systems: PHP 8.6 too, under the same gates
      if _php_eight_six_hosted; then
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} 8.6"
      fi
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: _OPENSSL_NEW_VRN is ${_OPENSSL_NEW_VRN}"
        _msg "INFO: _local_PHP_MULTI_INSTALL is ${_local_PHP_MULTI_INSTALL}"
      fi

      ### multi-fpm.info read as the ltd worker reads it: a '#' row is a
      ### comment, and only a row's second field names a version (a comment
      ### row the worker writes when it moves a site names others)
      _mltPinVrns=$(_acct_read_all static/control multi-fpm.info \
        | awk '$1 !~ /^#/ && NF >= 2 { print $2 }')

      ### Add PHP 5.6 if used
      _is_PHP_multi_five_six=$(grep "5\.6" <<< "${_mltPinVrns}" 2>&1)
      _is_PHP_FPM_five_six=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "5\.6" 2>&1)
      _is_PHP_CLI_five_six=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "5\.6" 2>&1)
      _is_PHP_five_six=
      if [[ "${_is_PHP_multi_five_six}" =~ "5.6" ]] \
        || [[ "${_is_PHP_FPM_five_six}" =~ "5.6" ]] \
        || [[ "${_is_PHP_CLI_five_six}" =~ "5.6" ]]; then
        _is_PHP_five_six=5.6
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_five_six}"
      fi

      ### Add PHP 7.0 if used
      _is_PHP_multi_seven_zero=$(grep "7\.0" <<< "${_mltPinVrns}" 2>&1)
      _is_PHP_FPM_seven_zero=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "7\.0" 2>&1)
      _is_PHP_CLI_seven_zero=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "7\.0" 2>&1)
      _is_PHP_seven_zero=
      if [[ "${_is_PHP_multi_seven_zero}" =~ "7.0" ]] \
        || [[ "${_is_PHP_FPM_seven_zero}" =~ "7.0" ]] \
        || [[ "${_is_PHP_CLI_seven_zero}" =~ "7.0" ]]; then
        _is_PHP_seven_zero=7.0
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_seven_zero}"
      fi

      ### Add PHP 7.1 if used
      _is_PHP_multi_seven_one=$(grep "7\.1" <<< "${_mltPinVrns}" 2>&1)
      _is_PHP_FPM_seven_one=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "7\.1" 2>&1)
      _is_PHP_CLI_seven_one=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "7\.1" 2>&1)
      _is_PHP_seven_one=
      if [[ "${_is_PHP_multi_seven_one}" =~ "7.1" ]] \
        || [[ "${_is_PHP_FPM_seven_one}" =~ "7.1" ]] \
        || [[ "${_is_PHP_CLI_seven_one}" =~ "7.1" ]]; then
        _is_PHP_seven_one=7.1
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_seven_one}"
      fi

      ### Add PHP 7.2 if used
      _is_PHP_multi_seven_two=$(grep "7\.2" <<< "${_mltPinVrns}" 2>&1)
      _is_PHP_FPM_seven_two=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "7\.2" 2>&1)
      _is_PHP_CLI_seven_two=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "7\.2" 2>&1)
      _is_PHP_seven_two=
      if [[ "${_is_PHP_multi_seven_two}" =~ "7.2" ]] \
        || [[ "${_is_PHP_FPM_seven_two}" =~ "7.2" ]] \
        || [[ "${_is_PHP_CLI_seven_two}" =~ "7.2" ]]; then
        _is_PHP_seven_two=7.2
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_seven_two}"
      fi

      ### Add PHP 7.3 if used
      _is_PHP_multi_seven_three=$(grep "7\.3" <<< "${_mltPinVrns}" 2>&1)
      _is_PHP_FPM_seven_three=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "7\.3" 2>&1)
      _is_PHP_CLI_seven_three=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "7\.3" 2>&1)
      _is_PHP_seven_three=
      if [[ "${_is_PHP_multi_seven_three}" =~ "7.3" ]] \
        || [[ "${_is_PHP_FPM_seven_three}" =~ "7.3" ]] \
        || [[ "${_is_PHP_CLI_seven_three}" =~ "7.3" ]]; then
        _is_PHP_seven_three=7.3
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_seven_three}"
      fi

      ### Add PHP 7.4 if used
      _is_PHP_multi_seven_four=$(grep "7\.4" <<< "${_mltPinVrns}" 2>&1)
      _is_PHP_FPM_seven_four=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "7\.4" 2>&1)
      _is_PHP_CLI_seven_four=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "7\.4" 2>&1)
      _is_PHP_seven_four=
      if [[ "${_is_PHP_multi_seven_four}" =~ "7.4" ]] \
        || [[ "${_is_PHP_FPM_seven_four}" =~ "7.4" ]] \
        || [[ "${_is_PHP_CLI_seven_four}" =~ "7.4" ]]; then
        _is_PHP_seven_four=7.4
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_seven_four}"
      fi

      ### Add PHP 8.0 if used
      _is_PHP_multi_eight_zero=$(grep "8\.0" <<< "${_mltPinVrns}" 2>&1)
      _is_PHP_FPM_eight_zero=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "8\.0" 2>&1)
      _is_PHP_CLI_eight_zero=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "8\.0" 2>&1)
      _is_PHP_eight_zero=
      if [[ "${_is_PHP_multi_eight_zero}" =~ "8.0" ]] \
        || [[ "${_is_PHP_FPM_eight_zero}" =~ "8.0" ]] \
        || [[ "${_is_PHP_CLI_eight_zero}" =~ "8.0" ]]; then
        _is_PHP_eight_zero=8.0
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_eight_zero}"
      fi

      ### Add PHP 8.1 if used
      _is_PHP_multi_eight_one=$(grep "8\.1" <<< "${_mltPinVrns}" 2>&1)
      _is_PHP_FPM_eight_one=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "8\.1" 2>&1)
      _is_PHP_CLI_eight_one=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "8\.1" 2>&1)
      _is_PHP_eight_one=
      if [[ "${_is_PHP_multi_eight_one}" =~ "8.1" ]] \
        || [[ "${_is_PHP_FPM_eight_one}" =~ "8.1" ]] \
        || [[ "${_is_PHP_CLI_eight_one}" =~ "8.1" ]]; then
        _is_PHP_eight_one=8.1
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_eight_one}"
      fi

      ### Add PHP 8.2 if used
      _is_PHP_multi_eight_two=$(grep "8\.2" <<< "${_mltPinVrns}" 2>&1)
      _is_PHP_FPM_eight_two=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "8\.2" 2>&1)
      _is_PHP_CLI_eight_two=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "8\.2" 2>&1)
      _is_PHP_eight_two=
      if [[ "${_is_PHP_multi_eight_two}" =~ "8.2" ]] \
        || [[ "${_is_PHP_FPM_eight_two}" =~ "8.2" ]] \
        || [[ "${_is_PHP_CLI_eight_two}" =~ "8.2" ]]; then
        _is_PHP_eight_two=8.2
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_eight_two}"
      fi

      ### Add PHP 8.3 if used
      _is_PHP_multi_eight_three=$(grep "8\.3" <<< "${_mltPinVrns}" 2>&1)
      _is_PHP_FPM_eight_three=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "8\.3" 2>&1)
      _is_PHP_CLI_eight_three=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "8\.3" 2>&1)
      _is_PHP_eight_three=
      if [[ "${_is_PHP_multi_eight_three}" =~ "8.3" ]] \
        || [[ "${_is_PHP_FPM_eight_three}" =~ "8.3" ]] \
        || [[ "${_is_PHP_CLI_eight_three}" =~ "8.3" ]]; then
        _is_PHP_eight_three=8.3
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_eight_three}"
      fi

      ### Add PHP 8.4 if used
      _is_PHP_multi_eight_four=$(grep "8\.4" <<< "${_mltPinVrns}" 2>&1)
      _is_PHP_FPM_eight_four=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "8\.4" 2>&1)
      _is_PHP_CLI_eight_four=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "8\.4" 2>&1)
      _is_PHP_eight_four=
      if [[ "${_is_PHP_multi_eight_four}" =~ "8.4" ]] \
        || [[ "${_is_PHP_FPM_eight_four}" =~ "8.4" ]] \
        || [[ "${_is_PHP_CLI_eight_four}" =~ "8.4" ]]; then
        _is_PHP_eight_four=8.4
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_eight_four}"
      fi

      ### Add PHP 8.5 if used
      _is_PHP_multi_eight_five=$(grep "8\.5" <<< "${_mltPinVrns}" 2>&1)
      _is_PHP_FPM_eight_five=$(_acct_read_all static/control fpm.info | LC_ALL=C grep -a "8\.5" 2>&1)
      _is_PHP_CLI_eight_five=$(_acct_read_all static/control cli.info | LC_ALL=C grep -a "8\.5" 2>&1)
      _is_PHP_eight_five=
      if [[ "${_is_PHP_multi_eight_five}" =~ "8.5" ]] \
        || [[ "${_is_PHP_FPM_eight_five}" =~ "8.5" ]] \
        || [[ "${_is_PHP_CLI_eight_five}" =~ "8.5" ]]; then
        _is_PHP_eight_five=8.5
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_eight_five}"
      fi

      ### Add PHP 8.6 only if an account asks for it: the newest version is
      ### never added for 8.6 inside a comment, a domain or a longer value
      _is_PHP_eight_six=
      if _php_eight_six_asked; then
        _is_PHP_eight_six=8.6
        _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} ${_is_PHP_eight_six}"
      fi

      ### Add the versions the checks above cannot see: a two-digit pin, the
      ### per-platform lines (cli-per-platform.info, fpm-per-platform.info) and
      ### the phpNN.info switches
      _local_PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL} $(_php_versions_pinned_more)"

      ### Overwrite _PHP_MULTI_INSTALL with the list of used PHP versions
      _PHP_MULTI_INSTALL="${_local_PHP_MULTI_INSTALL}"

      if [ -z "${_PHP_MULTI_INSTALL}" ]; then
        ### Use default mini-legacy list if empty
        _PHP_MULTI_INSTALL="8.3 7.4 5.6"
      else
        ### Sort and remove duplicates from _PHP_MULTI_INSTALL
        _php_multi_uniq
      fi
      export _PHP_MULTI_INSTALL="${_PHP_MULTI_INSTALL}"

      ### Remove previous _PHP_MULTI_INSTALL in /root/.barracuda.cnf
      _PHP_MULTI_TEST=$(grep _PHP_MULTI_INSTALL ${_barCnf} 2>&1)
      if [[ "${_PHP_MULTI_TEST}" =~ "_PHP_MULTI_INSTALL" ]]; then
        sed -i "s/^_PHP_MULTI_INSTALL.*//g" ${_barCnf}
        wait
        sed -i "s/^_PHP_ORIG_MULTI.*//g" ${_barCnf}
        wait
        sed -i "/^$/d" ${_barCnf}
        wait
      fi

      ### Add optimized _PHP_MULTI_INSTALL in /root/.barracuda.cnf
      echo "_PHP_MULTI_INSTALL=\"${_PHP_MULTI_INSTALL}\"" >> ${_barCnf}

      ### Export optimized list as a new var
      _PHP_MULTI_OPTIM="${_PHP_MULTI_INSTALL}"
      export _PHP_MULTI_OPTIM="${_PHP_MULTI_OPTIM}"

      ### Disable not used PHP versions
      _php_not_used_disable

      ### Ctrl files cleanup
      touch /root/.sorted.multi.php.cnf
      [ -e "/root/.updated.multi.php.cnf" ] && rm -f /root/.updated.multi.php.cnf
      [ -e "/root/.fixed.multi.php.cnf" ] && rm -f /root/.fixed.multi.php.cnf
    fi
  elif _php_eight_six_hosted; then
    ### Hosted and managed systems: PHP 8.6 joins the cnf's list
    _php_eight_six_hosted_cnf
  fi
}

#
# One-shot converter for control-file markers: a marker present sets
# the matching /root/.barracuda.cnf variable to YES. The table field is
# a full path -- some markers live in /etc/boa (the marker copy relocated them
# there) and some are /root-native and never moved. WRITE-ONLY by design: markers are never deleted here, so the
# file arms still honoured at every read site keep old and new readers
# in agreement on every path, including runs that abort before any
# tool delivery. While a marker exists the flip re-asserts on every
# pass (the marker wins, as it always has); the provenance stamp makes
# the record-keeping one-shot so neither the cnf nor the log gains
# duplicates. A /root-only twin is never consumed: after the marker
# copy it is either a deliberate opt-out or an inert leftover, and
# both mean off today. That advisory applies only to /etc/boa entries;
# a /root-native entry is read from /root because that IS its live path.
_convert_etcboa_markers_to_cnf() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _convert_etcboa_markers_to_cnf"
  fi
  local _pair _mrk _var _mrkPth _mrkSpc _cand _ifsOrg
  local _cntA _cntB _mrkMtm _mnfDir _mnf
  _mnfDir="${_vBs:-/var/backups}/dragon/config/markers"
  _mnf="${_mnfDir}/converted-markers.txt"
  # The first field is a full PATH, not a bare filename: half these
  # markers are /root-native and were never part of the marker copy, so
  # a bare name would send them to the /root-only advisory arm forever.
  # A '|'-separated first field means either marker sets the key; the
  # first one that exists wins and is recorded as the provenance path.
  for _pair in \
    "/etc/boa/.enable.newrelic.sysmond.cnf:_ENABLE_NEWRELIC_SYSMOND" \
    "/etc/boa/.allow.php.fpm.reload.cnf:_ALLOW_PHP_FPM_RELOAD" \
    "/etc/boa/.allow-codebasecheck.cnf:_ALLOW_CODEBASECHECK" \
    "/etc/boa/.instant.csf.block.cnf:_INSTANT_CSF_BLOCK" \
    "/etc/boa/.deny.jetty9.cnf:_DENY_JETTY9" \
    "/etc/boa/.deny.solr7.cnf:_DENY_SOLR7" \
    "/etc/boa/.deny.solr9.cnf:_DENY_SOLR9" \
    "/etc/boa/.allow.nginx.restart.cnf:_ALLOW_NGINX_RESTART" \
    "/etc/boa/.allow.valkey.restart.cnf|/etc/boa/.allow.redis.restart.cnf:_ALLOW_VALKEY_RESTART" \
    "/etc/boa/.debug.email.txt:_DEBUG_EMAIL" \
    "/etc/boa/.goaccess.all.cnf:_GOACCESS_ALL" \
    "/etc/boa/.silent-octopus-upgrade.cnf:_OCTOPUS_UPGRADE_RERUN_SILENT" \
    "/etc/boa/.instant.busy.mysql.action.cnf:_INSTANT_BUSY_MYSQL_ACTION" \
    "/etc/boa/.mysqladmin.monitor.cnf:_MYSQLADMIN_MONITOR" \
    "/etc/boa/.allow.sendmail.cnf:_ALLOW_SENDMAIL" \
    "/root/.no.sysctl.update.cnf:_NO_SYSCTL_UPDATE" \
    "/root/.debug-purge-build-tree.cnf:_DEBUG_PURGE_BUILD_TREE" \
    "/root/.debug_daily.info:_DEBUG_DAILY" \
    "/root/.disable.auditd.logs.cnf:_DISABLE_AUDITD_LOGS" \
    "/root/.dont.use.fancy.bash.login.cnf:_DONT_USE_FANCY_BASH_LOGIN" \
    "/root/.include-php-latest.cnf:_INCLUDE_PHP_LATEST" \
    "/root/.my.restart_after_optimize.cnf:_MY_RESTART_AFTER_OPTIMIZE" \
    "/root/.deny.java.cnf:_DENY_JAVA" \
    "/etc/boa/.dont.touch.permissions.cnf:_SKIP_PERMISSIONS_PASS" \
    "/etc/boa/.allow.aegir.queue.cnf:_ALLOW_AEGIR_QUEUE" \
    "/etc/boa/.disable_mysql_cleanup.cnf:_DISABLE_MYSQL_CLEANUP" \
    "/etc/boa/.debug.monitor.cnf:_DEBUG_MONITOR" \
    "/etc/boa/.allow.du.cnf:_ALLOW_DU" \
    "/etc/boa/.home.no.wildcard.chmod.cnf:_HOME_NO_WILDCARD_CHMOD" \
    "/root/.allow.clamav.cnf:_ALLOW_CLAMAV" \
    "/root/.deny.clamav.cnf:_DENY_CLAMAV" \
    "/etc/boa/.look.like.jenkins.cnf:_FORCE_CI_BOX" \
    "/root/.upstart.cnf:_NO_CRON_AUTOSTART" ; do
    _mrkSpc="${_pair%%:*}"
    _var="${_pair##*:}"
    _mrkPth=
    _ifsOrg="${IFS}"
    IFS='|'
    for _cand in ${_mrkSpc}; do
      if [ -e "${_cand}" ]; then
        _mrkPth="${_cand}"
        break
      fi
    done
    IFS="${_ifsOrg}"
    [ -z "${_mrkPth}" ] && _mrkPth="${_mrkSpc%%|*}"
    _mrk="${_mrkPth##*/}"
    if [ -e "${_mrkPth}" ]; then
      # Newline-terminate before any append; an unterminated last line
      # would swallow the previous key.
      [ -n "$(tail -c1 "${_barCnf}" 2>/dev/null)" ] && echo >> "${_barCnf}"
      if grep -q "^${_var}=" "${_barCnf}" 2>/dev/null; then
        sed -i "s/^${_var}=.*/${_var}=YES/" "${_barCnf}"
        wait
      else
        echo "${_var}=YES" >> "${_barCnf}"
      fi
      # Verify with source semantics, not grep -- a shadowing later
      # assignment (export/indented) wins on source; the broad pattern
      # needs ERE, a BRE grep here matches nothing and refuses all.
      _cntA=$(grep -c "^${_var}=" "${_barCnf}" 2>/dev/null)
      _cntB=$(grep -cE "^[[:space:]]*(export[[:space:]]+)?${_var}=" "${_barCnf}" 2>/dev/null)
      # shellcheck disable=SC1090
      if [ "${_cntA}" = "${_cntB}" ] \
        && ( . "${_barCnf}" > /dev/null 2>&1; [ "${!_var}" = "YES" ] ); then
        # Same-run visibility for installer-side reads. printf -v is not
        # eval; the name guard keeps a malformed table entry from being
        # used as a variable name.
        case "${_var}" in
          _[A-Z0-9_]*) printf -v "${_var}" '%s' YES ;;
          *) _msg "NOTE: refusing malformed key name -- not set in-process" ;;
        esac
        if ! grep -q "^### ${_var} converted" "${_barCnf}" 2>/dev/null; then
          echo "### ${_var} converted from ${_mrkPth}" >> "${_barCnf}"
          # The marker mtime is the only record of when the operator
          # opted in; it vanishes with the file once markers retire.
          _mrkMtm=$(stat -c %y "${_mrkPth}" 2>/dev/null)
          mkdir -p "${_mnfDir}" 2>/dev/null
          chmod 0700 "${_mnfDir}" 2>/dev/null
          echo "$(date +%Y-%m-%d_%H-%M-%S) ${_mrkPth} (mtime ${_mrkMtm}) -> ${_var}=YES" >> "${_mnf}"
          chmod 0600 "${_mnf}" 2>/dev/null
          _msg "INFO: converted ${_mrkPth} -> ${_var}=YES"
        fi
      else
        _msg "NOTE: ${_var}=YES not verified in ${_barCnf} -- conversion not recorded"
      fi
    elif [ "${_mrkPth%/*}" = "/etc/boa" ] && [ -e "/root/${_mrk}" ]; then
      # One-shot advisory, /etc/boa entries only: the /root twin is
      # permanent by the copy's design, so an unguarded note would repeat on
      # every pass forever. A /root-native entry has no twin to report.
      if ! grep -q "${_mrk} root-only" "${_mnf}" 2>/dev/null; then
        mkdir -p "${_mnfDir}" 2>/dev/null
        chmod 0700 "${_mnfDir}" 2>/dev/null
        echo "$(date +%Y-%m-%d_%H-%M-%S) /root/${_mrk} root-only noted" >> "${_mnf}"
        chmod 0600 "${_mnf}" 2>/dev/null
        _msg "NOTE: ${_mrk} present in /root only -- not converted; set ${_var}=YES in ${_barCnf} if intended"
      fi
    fi
  done
  # .debug.monitor.log.cnf folds into the EXISTING _NGINX_DOS_LOG -- no new
  # key. Ensure NORMAL only when the effective value is neither NORMAL nor
  # VERBOSE (SILENT, empty, garbage and absent all qualify; garbage behaves
  # as SILENT at both read sites). /etc/boa ONLY -- a /root-only twin is
  # never consumed; it routes to the same advisory as the main loop. The
  # write repeats while the marker exists (the file wins while it exists);
  # only the manifest line is one-shot. The probe UNSETS first: this process
  # sourced the settings template, so without the unset an absent cnf key
  # would inherit the template value instead of reading as empty.
  if [ -e "/etc/boa/.debug.monitor.log.cnf" ]; then
    local _dosLogCur
    _dosLogCur=$( unset _NGINX_DOS_LOG
      # shellcheck disable=SC1090
      . "${_barCnf}" > /dev/null 2>&1
      printf '%s' "${_NGINX_DOS_LOG}" )
    if ! [[ "${_dosLogCur}" =~ ^(NORMAL|VERBOSE)$ ]]; then
      [ -n "$(tail -c1 "${_barCnf}" 2>/dev/null)" ] && echo >> "${_barCnf}"
      if grep -q "^_NGINX_DOS_LOG=" "${_barCnf}" 2>/dev/null; then
        sed -i "s/^_NGINX_DOS_LOG=.*/_NGINX_DOS_LOG=NORMAL/" "${_barCnf}"
        wait
      else
        echo "_NGINX_DOS_LOG=NORMAL" >> "${_barCnf}"
      fi
      _dosLogCur=$( unset _NGINX_DOS_LOG
        # shellcheck disable=SC1090
        . "${_barCnf}" > /dev/null 2>&1
        printf '%s' "${_NGINX_DOS_LOG}" )
      if [ "${_dosLogCur}" = "NORMAL" ]; then
        if ! grep -q "debug.monitor.log.cnf folded" "${_mnf}" 2>/dev/null; then
          _mrkMtm=$(stat -c %y "/etc/boa/.debug.monitor.log.cnf" 2>/dev/null)
          mkdir -p "${_mnfDir}" 2>/dev/null
          chmod 0700 "${_mnfDir}" 2>/dev/null
          echo "$(date +%Y-%m-%d_%H-%M-%S) /etc/boa/.debug.monitor.log.cnf (mtime ${_mrkMtm}) folded -> _NGINX_DOS_LOG=NORMAL" >> "${_mnf}"
          chmod 0600 "${_mnf}" 2>/dev/null
        fi
        _msg "INFO: folded /etc/boa/.debug.monitor.log.cnf -> _NGINX_DOS_LOG=NORMAL"
      else
        _msg "NOTE: _NGINX_DOS_LOG=NORMAL not verified in ${_barCnf} -- fold not recorded"
      fi
    fi
  elif [ -e "/root/.debug.monitor.log.cnf" ]; then
    if ! grep -q "debug.monitor.log.cnf root-only" "${_mnf}" 2>/dev/null; then
      mkdir -p "${_mnfDir}" 2>/dev/null
      chmod 0700 "${_mnfDir}" 2>/dev/null
      echo "$(date +%Y-%m-%d_%H-%M-%S) /root/.debug.monitor.log.cnf root-only noted" >> "${_mnf}"
      chmod 0600 "${_mnf}" 2>/dev/null
      _msg "NOTE: .debug.monitor.log.cnf present in /root only -- not folded; set _NGINX_DOS_LOG=NORMAL in ${_barCnf} if intended"
    fi
  fi
  # .big_db.cnf / .high_load.cnf are inert: every box's cnf carries the SQL
  # TTL key, which the monitor sources before its fallback can fire, so the
  # marker-gated installer seds never had an observable effect. Advisory
  # only -- NEVER write a value (a stale marker must not overwrite a
  # deliberate operator pin), and never append anything to the cnf here.
  local _ttlMrk
  for _ttlMrk in /root/.big_db.cnf /root/.high_load.cnf; do
    if [ -e "${_ttlMrk}" ]; then
      if ! grep -q "${_ttlMrk##*/} advisory" "${_mnf}" 2>/dev/null; then
        mkdir -p "${_mnfDir}" 2>/dev/null
        chmod 0700 "${_mnfDir}" 2>/dev/null
        echo "$(date +%Y-%m-%d_%H-%M-%S) ${_ttlMrk} advisory: inert marker; set the SQL TTL key in ${_barCnf} explicitly if a custom ceiling is intended" >> "${_mnf}"
        chmod 0600 "${_mnf}" 2>/dev/null
        _msg "NOTE: ${_ttlMrk} is inert -- the cnf SQL TTL value is authoritative"
      fi
    fi
  done
}

#
# The PHP CLI stamps in the current (pinned) ~/.drush of an account, removed
# there: the glob expands in that directory, never in the caller's.
_php_ctrl_stamps_rm_here() {
  rm -f -- ./.ctrl.php*
}

#
# Read or create Barracuda cnf file.
# The control panel's command-line floor (_HM_CLI_FLOOR, docs/cnf) published
# where the account users can read it: websh raises a drush line aimed at
# the panel from this file, since /root is closed to it. Written by the
# barracuda pass after the cnf is sourced, and by the ltd worker on every
# run, so a cnf edit reaches the panels within minutes. The file holds the
# floor (7.4) or NO; an unset key means the shipped default.
_hm_cli_floor_publish() {
  local _f="${_HM_CLI_FLOOR:-7.4}"
  [ -d /data/conf ] || return 0
  printf '%s\n' "${_f}" > /data/conf/.hm-cli-floor.txt.new 2> /dev/null || return 0
  chmod 0644 /data/conf/.hm-cli-floor.txt.new
  mv -f /data/conf/.hm-cli-floor.txt.new /data/conf/hm-cli-floor.txt
}

#
# A cnf made before the install: at INIT every setting the install writes into
# a cnf of its own making, and the append pass of _barracuda_cnf does not add,
# is added with the install's own value. What the file itself sets, in any
# form the shell reads, stays as it is; a commented line sets nothing. Must
# run before the append pass, where a commented line counts as held.
_barracuda_cnf_init_complete() {
  local _k _set
  local _quoted="_LOCAL_NETWORK_HN _LOCAL_NETWORK_IP _MY_FRONT _MY_HOSTN _MY_OWNIP \
    _SMTP_RELAY_HOST _XTRAS_LIST _MY_EMAIL _NGINX_DOS_STOP \
    _NGINX_EXTRA_CONF _PHP_MULTI_INSTALL"
  local _plain="_SMTP_RELAY_TEST _THIS_DB_HOST _AUTOPILOT _DEBUG_MODE _DB_SERIES \
    _DB_SERVER _DNS_SETUP_TEST _LOCAL_DEBIAN_MIRROR _NEWRELIC_KEY _NGINX_DOS_LINES \
    _NGINX_DOS_LOG _NGINX_DOS_MODE _PHP_CLI_VERSION _PHP_FPM_VERSION \
    _PHP_SINGLE_INSTALL _SSH_PORT"
  # shellcheck disable=SC2086,SC1090
  _set=" $( unset ${_quoted} ${_plain}
    . "${_barCnf}" > /dev/null 2>&1
    for _k in ${_quoted} ${_plain}; do
      [ -n "${!_k+x}" ] && echo "${_k}"
    done | tr '\n' ' ' ) "
  # A run refused below for its reserved address leaves no settings behind.
  if [[ "${_MY_EMAIL}" =~ "omega8.cc" ]] && [[ ! "${_set}" =~ " _MY_EMAIL " ]]; then
    _if_hosted_sys
    [ "${_hostedSys}" = "YES" ] || return 0
  fi
  [[ "${_set}" =~ " _PHP_MULTI_INSTALL " ]] || _php_multi_uniq
  # The first line added must not join an unterminated last line.
  [ -n "$(tail -c1 "${_barCnf}" 2> /dev/null)" ] && echo >> "${_barCnf}"
  for _k in ${_quoted}; do
    [[ "${_set}" =~ " ${_k} " ]] || echo "${_k}=\"${!_k}\"" >> "${_barCnf}"
  done
  for _k in ${_plain}; do
    [[ "${_set}" =~ " ${_k} " ]] || echo "${_k}=${!_k}" >> "${_barCnf}"
  done
}

# $1 the setting, $2 its stage: YES is appended to the cnf when the stage
# reaches this box (HOSTED: the hostname ends in .aegir.cc, the key the
# nightly symlink seed uses; ALL: every box) and the cnf assigns the setting
# nowhere. Returns 0 only when it wrote the line; a cnf that cannot be read
# is left alone.
_instgrp_web_seed_line() {
  local _key="$1"
  local _stage="$2"
  local _rc
  case "${_stage}" in
    ALL) ;;
    HOSTED) [[ "${_hName}" =~ ".aegir.cc"($) ]] || return 1 ;;
    *) return 1 ;;
  esac
  [ -f "${_barCnf}" ] || return 1
  grep -q -E "^[[:space:]]*(export[[:space:]]+)?${_key}=" "${_barCnf}" 2> /dev/null
  _rc=$?
  [ "${_rc}" = "1" ] || return 1
  [ -n "$(tail -c1 "${_barCnf}" 2> /dev/null)" ] && echo >> "${_barCnf}"
  echo "${_key}=YES" >> "${_barCnf}"
}

# The web group's defaults. A pass writes _WEB_GROUP_ARM=YES into a cnf that
# carries no _WEB_GROUP_ARM line, and _WEB_GROUP_PHASE_B=YES and
# _WEB_GROUP_MASTER=YES likewise on a box that is armed, each at its own
# stage. Only a missing line is written and only as YES, so an
# operator's own line, NO included, always stays, and a box no stage has
# reached yet gets no line at all. Staged by release: NO writes nothing,
# HOSTED writes on the omega8.cc-hosted fleet, ALL on every box. Nothing is
# written in this release. Kept local so no cnf line can set them; the arm's
# stage stays NO wherever _instgrp_web_arm_stamp's _tiReleased is NO, and
# phase B's and the master's never run ahead of the arm's.
_instgrp_web_arm_seed() {
  local _tiSeedArm=NO
  local _tiSeedPhaseB=NO
  local _tiSeedMaster=NO
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _instgrp_web_arm_seed"
  fi
  if _instgrp_web_seed_line _WEB_GROUP_ARM "${_tiSeedArm}"; then
    _WEB_GROUP_ARM=YES
    _msg "INFO: The account web group is armed by default: _WEB_GROUP_ARM=YES written to ${_barCnf} (NO there opts this box out)"
  fi
  if [ "${_WEB_GROUP_ARM}" = "YES" ] \
    && _instgrp_web_seed_line _WEB_GROUP_PHASE_B "${_tiSeedPhaseB}"; then
    _WEB_GROUP_PHASE_B=YES
    _msg "INFO: The account web group goes on to phase B by default: _WEB_GROUP_PHASE_B=YES written to ${_barCnf} (NO there stops at phase A)"
  fi
  if [ "${_WEB_GROUP_ARM}" = "YES" ] \
    && _instgrp_web_seed_line _WEB_GROUP_MASTER "${_tiSeedMaster}"; then
    _WEB_GROUP_MASTER=YES
    _msg "INFO: The master's web group is converted by default: _WEB_GROUP_MASTER=YES written to ${_barCnf} (NO there keeps the master out)"
  fi
}

# The database broker's default, written the way the account web group's is
# (_instgrp_web_seed_line): a pass writes _DB_BROKER_ARM=YES into a cnf that
# carries no such line, so an operator's own line, NO included, always stays,
# and a box no stage has reached yet gets no line at all. Staged by release:
# NO writes nothing, HOSTED writes on the omega8.cc-hosted fleet, ALL on
# every box. Nothing is written in this release. Kept local so no cnf line
# can set it; it stays NO wherever the broker's own release switch
# (_TI_RELEASED in boa-dbctl) is NO.
_db_broker_arm_seed() {
  local _dbSeedArm=NO
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _db_broker_arm_seed"
  fi
  if _instgrp_web_seed_line _DB_BROKER_ARM "${_dbSeedArm}"; then
    _DB_BROKER_ARM=YES
    _msg "INFO: The database broker is armed by default: _DB_BROKER_ARM=YES written to ${_barCnf} (NO there opts this box out)"
  fi
}

# The signed-download mode the checked install line recorded before this
# install (boasig.inc's _bsig_seed, ${_BSIG_DIR}/mode) goes into the cnf when
# the cnf sets none, the way the seeds above write a missing line, an
# operator's own line, NO included, always kept. The file then goes, so from
# here on the cnf alone sets the mode. A cnf that cannot be read is left
# alone, and so is the file.
_boa_sign_mode_seed() {
  local _bsigMode="${_BSIG_DIR:-/root/.boa-sign}/mode"
  local _m
  local _rc
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _boa_sign_mode_seed"
  fi
  [ -e "${_bsigMode}" ] || return 0
  [ -f "${_barCnf}" ] || return 0
  _m="$(sed -n -E "s/^_BOA_SIGN_CHECK=([A-Z]+)$/\1/p" "${_bsigMode}" 2> /dev/null | tail -n 1)"
  case "${_m}" in
    NO|REPORT|YES)
      grep -q -E "^[[:space:]]*(export[[:space:]]+)?_BOA_SIGN_CHECK=" "${_barCnf}" 2> /dev/null
      _rc=$?
      [ "${_rc}" = "2" ] && return 0
      if [ "${_rc}" = "1" ]; then
        [ -n "$(tail -c1 "${_barCnf}" 2> /dev/null)" ] && echo >> "${_barCnf}"
        echo "_BOA_SIGN_CHECK=${_m}" >> "${_barCnf}" || return 0
        _BOA_SIGN_CHECK="${_m}"
        _msg "INFO: _BOA_SIGN_CHECK=${_m}, recorded by the checked install line, written to ${_barCnf}"
      fi
      ;;
  esac
  rm -f "${_bsigMode}"
}

# The database server's allocator (_SQL_MALLOC). A cnf without the line gets
# the default. That was glibc before it became jemalloc, and every pass wrote
# it into a cnf without the line, so a line reading just _SQL_MALLOC=glibc is
# the former default, not an operator's choice, and an upgrade changes it
# once. The marker goes in only when a source of the cnf gives jemalloc; a
# glibc written after it stays, as does any other value or form of the line.
# At INIT the cnf holds only what an operator wrote: it stays, marked.
# Nothing here restarts mysqld, _sql_initd_check says what is pending.
_sql_malloc_seed() {
  local _old="^_SQL_MALLOC=(glibc|\"glibc\"|'glibc')[[:space:]]*$"
  local _was _now
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sql_malloc_seed"
  fi
  [ -f "${_barCnf}" ] || return 0
  # shellcheck disable=SC1090
  _was=$(unset _SQL_MALLOC; . "${_barCnf}" > /dev/null 2>&1; echo "${_SQL_MALLOC}")
  # The first line added must not join an unterminated last line.
  [ -n "$(tail -c1 "${_barCnf}" 2> /dev/null)" ] && echo >> "${_barCnf}"
  if ! grep -qE "^[[:space:]]*(export[[:space:]]+)?_SQL_MALLOC=" "${_barCnf}" 2> /dev/null; then
    echo "_SQL_MALLOC=${_SQL_MALLOC}" >> "${_barCnf}"
  fi
  grep -q "^### _SQL_MALLOC_MIGRATED" "${_barCnf}" 2> /dev/null && return 0
  if [ "${_STATUS}" = "INIT" ]; then
    echo "### _SQL_MALLOC_MIGRATED" >> "${_barCnf}"
    return 0
  fi
  if grep -qE "${_old}" "${_barCnf}" 2> /dev/null; then
    sed -i -E "s/${_old}/_SQL_MALLOC=jemalloc/" "${_barCnf}" 2> /dev/null
    if grep -qE "${_old}" "${_barCnf}" 2> /dev/null; then
      _msg "NOTE: ${_barCnf} could not be changed, _SQL_MALLOC=glibc stays for now"
      return 0
    fi
  fi
  # shellcheck disable=SC1090
  _now=$(unset _SQL_MALLOC; . "${_barCnf}" > /dev/null 2>&1; echo "${_SQL_MALLOC}")
  [ "${_now}" = "jemalloc" ] || return 0
  echo "### _SQL_MALLOC_MIGRATED" >> "${_barCnf}"
  if [ "${_was}" != "jemalloc" ]; then
    _msg "INFO: MySQL starts on jemalloc by default now: _SQL_MALLOC=jemalloc written to ${_barCnf} (set it back to glibc there to stay on glibc)"
  fi
}

_barracuda_cnf() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _barracuda_cnf"
  fi
  # The omega8.cc-hosted fleet (hostname ends in .aegir.cc) defaults the nightly
  # symlink toggles and the whole ghost-cleanup family to YES, but ONLY when
  # they are not already present in the cnf, so they are written as ordinary
  # .barracuda.cnf lines and stay operator-toggleable (turn off/on in the cnf
  # anytime) -- never forced on each run. Every mover is a reversible move
  # (account undo/, /var/aegir/undo/, /var/backups/ghost-codebases-cleanup/),
  # never a delete. _GHOST_ALIASES_CLEANUP joined the seed once its 3-minute
  # manage_ltd_users reaper gained the 48h first-sighting hold marker and the
  # aegir/distro front-end skip: the hold outlives any xoct/xcopy transfer or
  # rename-rewrite window (rsync-preserved old alias mtimes defeat the 60-min
  # guard, and the /etc/boa/.pause_tasks_maint.cnf interlock is auto-removed
  # on hosted systems within minutes), so freshly-arrived aliases can no
  # longer be reaped before their site dirs land. Keyed on the hostname only,
  # never _if_hosted_sys / .host8.cnf, so remotely-managed boxes that carry
  # .host8.cnf are not opted in (same split as _MTD_VR below).
  if [[ "${_hName}" =~ ".aegir.cc"($) ]]; then
    grep -q "^_AUTOSYMLINK_NIGHTLY=" ${_barCnf} 2>/dev/null || _AUTOSYMLINK_NIGHTLY=YES
    grep -q "^_ORPHAN_FILES_REPORT=" ${_barCnf} 2>/dev/null || _ORPHAN_FILES_REPORT=YES
    grep -q "^_GHOST_SITES_CLEANUP=" ${_barCnf} 2>/dev/null || _GHOST_SITES_CLEANUP=YES
    grep -q "^_GHOST_VHOSTS_CLEANUP=" ${_barCnf} 2>/dev/null || _GHOST_VHOSTS_CLEANUP=YES
    grep -q "^_GHOST_PLATFORMS_CLEANUP=" ${_barCnf} 2>/dev/null || _GHOST_PLATFORMS_CLEANUP=YES
    grep -q "^_GHOST_CODEBASES_CLEANUP=" ${_barCnf} 2>/dev/null || _GHOST_CODEBASES_CLEANUP=YES
    grep -q "^_GHOST_SITE_FILES_CLEANUP=" ${_barCnf} 2>/dev/null || _GHOST_SITE_FILES_CLEANUP=YES
    grep -q "^_GHOST_ALIASES_CLEANUP=" ${_barCnf} 2>/dev/null || _GHOST_ALIASES_CLEANUP=YES
  fi
  # Hosted and remotely managed systems (_if_hosted_sys: /root/.host8.cnf counts
  # too) have Grav and Textpattern on by default, as Backdrop is everywhere.
  # The switches are per Octopus instance (_satellite_cnf); the values here are
  # recorded for reference and follow the same rule: YES when the line is not in
  # the cnf yet, and a NO seeded before this default existed flips once (the
  # _GRAV_TXP_SUPPORT_MIGRATED marker below), so a NO written after it stays.
  _if_hosted_sys
  if [ "${_hostedSys}" = "YES" ]; then
    grep -q "^_GRAV_SUPPORT=" "${_barCnf}" 2>/dev/null || _GRAV_SUPPORT=YES
    grep -q "^_TXP_SUPPORT=" "${_barCnf}" 2>/dev/null || _TXP_SUPPORT=YES
  fi
  # Prebuilt heavy-stack packages default to YES on Devuan Daedalus and
  # Excalibur, where the mirrors publish the complete boa-* set, but ONLY
  # when the toggle is not already present in the cnf, so an explicit
  # operator YES/NO always wins (builder boxes keep NO).
  # Covers install (no cnf yet -- the generated cnf then records YES) and
  # upgrade (resolved before the append-missing-vars pass below persists it).
  # Probed locally: _os_detection runs later than this function, and on a
  # minimal fresh box lsb-release may not be installed yet, hence the
  # os-release fallback.
  if ! grep -q "^_USE_PREBUILT_PKGS=" ${_barCnf} 2>/dev/null; then
    local _osCodeNow
    _osCodeNow=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
    if [ -z "${_osCodeNow}" ]; then
      _osCodeNow=$(grep "^VERSION_CODENAME=" /etc/os-release 2>/dev/null | cut -d= -f2 | tr -d '"')
    fi
    if [ "${_osCodeNow}" = "daedalus" ]; then
      _USE_PREBUILT_PKGS=YES
      _msg "INFO: Prebuilt stack packages enabled by default on Devuan Daedalus"
    elif [ "${_osCodeNow}" = "excalibur" ]; then
      _USE_PREBUILT_PKGS=YES
      _msg "INFO: Prebuilt stack packages enabled by default on Devuan Excalibur"
    fi
  fi
  _VMFAMILY=XEN
  _VM_TEST="$(uname -a)"
  if [[ "${_VM_TEST}" =~ "-beng" ]]; then
    _VMFAMILY="VS"
  fi
  if [ ! -e "${_barCnf}" ]; then
    if [[ "${_MY_EMAIL}" =~ "omega8.cc" ]]; then
      _if_hosted_sys
      if [ "${_hostedSys}" != "YES" ]; then
        _msg "EXIT: The omega8.cc email domain in _MY_EMAIL is reserved for"
        _msg "EXIT: systems hosted by Omega8.cc -- please use your own address"
        _msg "EXIT: Bye (1)"
        _clean_pid_exit _barracuda_cnf_a
      fi
    fi

    _php_multi_uniq

    _ffList="/var/log/boa/devaun-fast-mirrors-list.txt"
    _BROKEN_FF=$(grep "devuan/merged" ${_ffList} 2>&1)
    if [ ! -e "${_ffList}" ] || [[ ! "${_BROKEN_FF}" =~ "devuan/merged" ]]; then
      _ffDevuan="$(which ffdevuan)"
      if [ -x "${_ffDevuan}" ]; then
        bash ${_ffDevuan} &> /dev/null
        wait
      fi
    fi

    if [ -z "${_LOCAL_DEVUAN_MIRROR}" ] \
      || [ "${_LOCAL_DEVUAN_MIRROR}" = "deb.devuan.org" ] \
      || [ "${_LOCAL_DEVUAN_MIRROR}" = "https://mirrors.dotsrc.org/devuan" ] \
      || [[ ! "${_LOCAL_DEVUAN_MIRROR}" =~ "http" ]]; then
      _DVN_MRR="$(_find_fast_devuan_mirror)"
	  if [ -n "${_DVN_MRR}" ]; then
	    _devM="${_DVN_MRR}"
	  else
	    _devM="http://deb.devuan.org/merged"
	  fi
	  _LOCAL_DEVUAN_MIRROR="${_devM}"
    fi

    if [ -z "${_LOCAL_DEBIAN_MIRROR}" ]; then
      _debM="deb.debian.org"
      _LOCAL_DEBIAN_MIRROR="${_debM}"
    fi

    _msg "INFO: Creating your ${_barCnf} config file"
    sleep 1
    echo "###"                                                 > ${_barCnf}
    echo "### Configuration created on ${_NOW}"               >> ${_barCnf}
    echo "###"                                                >> ${_barCnf}

    echo "### NOTE: the group of settings displayed below will *not* be overridden" >> ${_barCnf}
    echo "### on upgrade by the Barracuda script nor by this configuration file." >> ${_barCnf}
    echo "### They can be defined only on initial Barracuda install." >> ${_barCnf}
    echo "###" >> ${_barCnf}

    echo "_LOCAL_NETWORK_HN=\"${_LOCAL_NETWORK_HN}\""         >> ${_barCnf}
    echo "_LOCAL_NETWORK_IP=\"${_LOCAL_NETWORK_IP}\""         >> ${_barCnf}
    echo "_MY_FRONT=\"${_MY_FRONT}\""                         >> ${_barCnf}
    echo "_MY_HOSTN=\"${_MY_HOSTN}\""                         >> ${_barCnf}
    echo "_MY_OWNIP=\"${_MY_OWNIP}\""                         >> ${_barCnf}
    echo "_SMTP_RELAY_HOST=\"${_SMTP_RELAY_HOST}\""           >> ${_barCnf}
    echo "_SMTP_RELAY_TEST=${_SMTP_RELAY_TEST}"               >> ${_barCnf}
    echo "_THIS_DB_HOST=${_THIS_DB_HOST}"                     >> ${_barCnf}

    echo "###" >> ${_barCnf}
    echo "### NOTE: the group of settings displayed below" >> ${_barCnf}
    echo "### will *override* all listed settings in the Barracuda script," >> ${_barCnf}
    echo "### both on initial install and upgrade." >> ${_barCnf}
    echo "###" >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "_XTRAS_LIST=\"${_XTRAS_LIST}\""                     >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "_AUTOPILOT=${_AUTOPILOT}"                           >> ${_barCnf}
    echo "_DEBUG_MODE=${_DEBUG_MODE}"                         >> ${_barCnf}
    echo "_INCIDENT_REPORT=\"${_INCIDENT_REPORT}\""           >> ${_barCnf}
    echo "_MY_EMAIL=\"${_MY_EMAIL}\""                         >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "_CPU_CRIT_RATIO=${_CPU_CRIT_RATIO}"                 >> ${_barCnf}
    echo "_CPU_MAX_RATIO=${_CPU_MAX_RATIO}"                   >> ${_barCnf}
    echo "_CPU_TASK_RATIO=${_CPU_TASK_RATIO}"                 >> ${_barCnf}
    echo "_CPU_SPIDER_RATIO=${_CPU_SPIDER_RATIO}"             >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "_CUSTOM_COLLATION_SQL=${_CUSTOM_COLLATION_SQL}"     >> ${_barCnf}
    echo "_DB_BINARY_LOG=${_DB_BINARY_LOG}"                   >> ${_barCnf}
    echo "_DB_SERIES=${_DB_SERIES}"                           >> ${_barCnf}
    echo "_DB_SERVER=${_DB_SERVER}"                           >> ${_barCnf}
    echo "_SQL_LOW_MAX_TTL=${_SQL_LOW_MAX_TTL}"               >> ${_barCnf}
    echo "_SQL_MAX_TTL=${_SQL_MAX_TTL}"                       >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "_SQL_BUFFER_POOL_FORCE=\"${_SQL_BUFFER_POOL_FORCE}\""         >> ${_barCnf}
    echo "_SQL_TMP_TABLE_FORCE=\"${_SQL_TMP_TABLE_FORCE}\""             >> ${_barCnf}
    echo "_SQL_KEY_BUFFER_FORCE=\"${_SQL_KEY_BUFFER_FORCE}\""           >> ${_barCnf}
    echo "_SQL_LOG_FILE_SIZE_FORCE=\"${_SQL_LOG_FILE_SIZE_FORCE}\""     >> ${_barCnf}
    echo "_SQL_MAX_CONNECTIONS_FORCE=\"${_SQL_MAX_CONNECTIONS_FORCE}\"" >> ${_barCnf}
    echo "_VALKEY_MAXMEM_FORCE=\"${_VALKEY_MAXMEM_FORCE}\""             >> ${_barCnf}
    echo "_SOLR_HEAP_FORCE=\"${_SOLR_HEAP_FORCE}\""                     >> ${_barCnf}
    echo "_SQL_MALLOC=${_SQL_MALLOC}"                         >> ${_barCnf}
    echo "### _SQL_MALLOC_MIGRATED"                           >> ${_barCnf}
    echo "_USE_SQLPROBE=${_USE_SQLPROBE}"                     >> ${_barCnf}
    echo "_USE_BATCH_GUARD=${_USE_BATCH_GUARD}"               >> ${_barCnf}
    echo "_USE_TASK_GUARD=${_USE_TASK_GUARD}"                 >> ${_barCnf}
    echo "_USE_CRON_GUARD=${_USE_CRON_GUARD}"                 >> ${_barCnf}
    echo "_USE_CONTAINER_GUARD=${_USE_CONTAINER_GUARD}"       >> ${_barCnf}
    echo "_USE_APPARMOR_GUARD=${_USE_APPARMOR_GUARD:-YES}"    >> ${_barCnf}
    echo "_APPARMOR_MODE="                                    >> ${_barCnf}
    echo "_XDR9000=${_XDR9000}"                               >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "_DNS_SETUP_TEST=${_DNS_SETUP_TEST}"                 >> ${_barCnf}
    echo "_EXTRA_PACKAGES=${_EXTRA_PACKAGES}"                 >> ${_barCnf}
    echo "_LOCAL_DEVUAN_MIRROR=${_LOCAL_DEVUAN_MIRROR}"       >> ${_barCnf}
    echo "_LOCAL_DEBIAN_MIRROR=${_LOCAL_DEBIAN_MIRROR}"       >> ${_barCnf}
    echo "_NEWRELIC_KEY=${_NEWRELIC_KEY}"                     >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "_ENABLE_GOACCESS=${_ENABLE_GOACCESS}"               >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "_NGINX_DOS_DIV_INC_NR=\"${_NGINX_DOS_DIV_INC_NR}\"" >> ${_barCnf}
    echo "_NGINX_DOS_IGNORE=\"${_NGINX_DOS_IGNORE}\""         >> ${_barCnf}
    echo "_NGINX_DOS_INC_MIN=\"${_NGINX_DOS_INC_MIN}\""       >> ${_barCnf}
    echo "_NGINX_DOS_LIMIT=${_NGINX_DOS_LIMIT}"               >> ${_barCnf}
    echo "_NGINX_DOS_LINES=${_NGINX_DOS_LINES}"               >> ${_barCnf}
    echo "_NGINX_DOS_LOG=${_NGINX_DOS_LOG}"                   >> ${_barCnf}
    echo "_NGINX_DOS_MODE=${_NGINX_DOS_MODE}"                 >> ${_barCnf}
    echo "_NGINX_DOS_STOP=\"${_NGINX_DOS_STOP}\""             >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "_NGINX_EXTRA_CONF=\"${_NGINX_EXTRA_CONF}\""         >> ${_barCnf}
    echo "_NGINX_FORWARD_SECRECY=${_NGINX_FORWARD_SECRECY}"   >> ${_barCnf}
    echo "_NGINX_HEADERS=${_NGINX_HEADERS}"                   >> ${_barCnf}
    echo "_NGINX_LDAP=${_NGINX_LDAP}"                         >> ${_barCnf}
    echo "_NGINX_NAXSI=${_NGINX_NAXSI}"                       >> ${_barCnf}
    echo "_NGINX_SPDY=${_NGINX_SPDY}"                         >> ${_barCnf}
    echo "_NGINX_KTLS=${_NGINX_KTLS}"                         >> ${_barCnf}
    echo "_NGINX_QUIC_BPF=${_NGINX_QUIC_BPF}"                 >> ${_barCnf}
    echo "_NGINX_WORKERS=${_NGINX_WORKERS}"                   >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "_HM_CLI_FLOOR=${_HM_CLI_FLOOR:-7.4}"                >> ${_barCnf}
    echo "_HM_FPM_POOL=${_HM_FPM_POOL:-YES}"                  >> ${_barCnf}
    echo "_HM_FPM_VERSION=${_HM_FPM_VERSION}"                 >> ${_barCnf}
    echo "_PHP_CRON_POOL=${_PHP_CRON_POOL:-YES}"              >> ${_barCnf}
    echo "_PHP_CLI_VERSION=${_PHP_CLI_VERSION}"               >> ${_barCnf}
    echo "_PHP_EXTRA_CONF=\"${_PHP_EXTRA_CONF}\""             >> ${_barCnf}
    echo "_PHP_FPM_VERSION=${_PHP_FPM_VERSION}"               >> ${_barCnf}
    echo "_PHP_FPM_WORKERS=${_PHP_FPM_WORKERS}"               >> ${_barCnf}
    echo "_PHP_IONCUBE=${_PHP_IONCUBE}"                       >> ${_barCnf}
    echo "_PHP_MONGODB=${_PHP_MONGODB}"                       >> ${_barCnf}
    echo "_PHP_MULTI_INSTALL=\"${_PHP_MULTI_INSTALL}\""       >> ${_barCnf}
    echo "_PHP_SINGLE_INSTALL=${_PHP_SINGLE_INSTALL}"         >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "_VALKEY_LISTEN_MODE=${_VALKEY_LISTEN_MODE}"         >> ${_barCnf}
    echo "_VALKEY_MAJOR_RELEASE=${_VALKEY_MAJOR_RELEASE}"     >> ${_barCnf}
    echo "_REDIS_LISTEN_MODE=${_REDIS_LISTEN_MODE}"           >> ${_barCnf}
    echo "_REDIS_MAJOR_RELEASE=${_REDIS_MAJOR_RELEASE}"       >> ${_barCnf}
    echo "_RESERVED_RAM=${_RESERVED_RAM}"                     >> ${_barCnf}
    echo "_SPEED_VALID_MAX=${_SPEED_VALID_MAX}"               >> ${_barCnf}
    echo "_SSH_ARMOUR=${_SSH_ARMOUR}"                         >> ${_barCnf}
    echo "_SSH_PORT=${_SSH_PORT}"                             >> ${_barCnf}
    echo "_STRICT_BIN_PERMISSIONS=${_STRICT_BIN_PERMISSIONS}" >> ${_barCnf}
    echo "_STRONG_PASSWORDS=${_STRONG_PASSWORDS}"             >> ${_barCnf}
    # Written only when it resolved YES (the Daedalus default): freezing the
    # NO baseline into a pre-Daedalus box's cnf would read as operator opt-out
    # after a later major OS upgrade to Daedalus (same rule as the append pass
    # for upgrades below).
    if [ "${_USE_PREBUILT_PKGS}" = "YES" ]; then
      echo "_USE_PREBUILT_PKGS=${_USE_PREBUILT_PKGS}"         >> ${_barCnf}
    fi

    echo "###"                                                >> ${_barCnf}
    echo "_CUSTOM_CONFIG_CSF=${_CUSTOM_CONFIG_CSF}"           >> ${_barCnf}
    echo "_CUSTOM_CONFIG_LSHELL=${_CUSTOM_CONFIG_LSHELL}"     >> ${_barCnf}
    echo "_CUSTOM_CONFIG_VALKEY=${_CUSTOM_CONFIG_VALKEY}"     >> ${_barCnf}
    echo "_CUSTOM_CONFIG_REDIS=${_CUSTOM_CONFIG_REDIS}"       >> ${_barCnf}
    echo "_CUSTOM_CONFIG_SQL=${_CUSTOM_CONFIG_SQL}"           >> ${_barCnf}
    echo "_BACKDROP_SUPPORT=${_BACKDROP_SUPPORT}"             >> ${_barCnf}
    echo "### _BACKDROP_SUPPORT_MIGRATED"                     >> ${_barCnf}
    echo "_GRAV_SUPPORT=${_GRAV_SUPPORT}"                     >> ${_barCnf}
    echo "_TXP_SUPPORT=${_TXP_SUPPORT}"                       >> ${_barCnf}
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ]; then
      echo "### _GRAV_TXP_SUPPORT_MIGRATED"                   >> "${_barCnf}"
    fi

    echo "###"                                                >> ${_barCnf}
    echo "_AEGIR_UPGRADE_ONLY=${_AEGIR_UPGRADE_ONLY}"         >> ${_barCnf}
    echo "_SYSTEM_UP_ONLY=${_SYSTEM_UP_ONLY}"                 >> ${_barCnf}
    echo "###"                                                >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "_MODULES_FIX=${_MODULES_FIX}"                       >> ${_barCnf}
    echo "_MODULES_SKIP=\"${_MODULES_SKIP}\""                 >> ${_barCnf}
    echo "_PERMISSIONS_FIX=${_PERMISSIONS_FIX}"               >> ${_barCnf}

    echo "###"                                                    >> ${_barCnf}
    echo "_AUTOSYMLINK_NIGHTLY=${_AUTOSYMLINK_NIGHTLY}"           >> ${_barCnf}
    echo "_ORPHAN_FILES_REPORT=${_ORPHAN_FILES_REPORT}"           >> ${_barCnf}
    echo "_NIGHT_PARALLEL=${_NIGHT_PARALLEL}"                     >> ${_barCnf}
    echo "_NIGHT_MAX_PARALLEL=${_NIGHT_MAX_PARALLEL}"             >> ${_barCnf}
    echo "_NIGHT_ACCOUNT_MAX=${_NIGHT_ACCOUNT_MAX}"               >> ${_barCnf}
    echo "_CLEAR_BOOST=${_CLEAR_BOOST}"                           >> ${_barCnf}
    echo "_LE_CLIENT_NOTIFY=${_LE_CLIENT_NOTIFY}"                 >> ${_barCnf}
    echo "_GHOST_CLIENT_NOTIFY=${_GHOST_CLIENT_NOTIFY}"           >> ${_barCnf}
    echo "_UPGRADE_DIGEST=${_UPGRADE_DIGEST}"                     >> ${_barCnf}
    echo "_UPGRADE_CLIENT_NOTIFY=${_UPGRADE_CLIENT_NOTIFY}"       >> ${_barCnf}
    echo "_SHARED_CODEBASES_CLEANUP=${_SHARED_CODEBASES_CLEANUP}" >> ${_barCnf}
    echo "_GHOST_CODEBASES_CLEANUP=${_GHOST_CODEBASES_CLEANUP}"   >> ${_barCnf}
    echo "_GHOST_PLATFORMS_CLEANUP=${_GHOST_PLATFORMS_CLEANUP}"   >> ${_barCnf}
    echo "_GHOST_VHOSTS_CLEANUP=${_GHOST_VHOSTS_CLEANUP}"         >> ${_barCnf}
    echo "_GHOST_SITES_CLEANUP=${_GHOST_SITES_CLEANUP}"           >> ${_barCnf}
    echo "_GHOST_SITE_FILES_CLEANUP=${_GHOST_SITE_FILES_CLEANUP}" >> ${_barCnf}
    echo "_GHOST_ALIASES_CLEANUP=${_GHOST_ALIASES_CLEANUP}"       >> ${_barCnf}
    echo "_XTRIM_MIN_DAYS=${_XTRIM_MIN_DAYS}"                     >> ${_barCnf}
    echo "_MIGRATION_PROXY_CERT_WARN_DAYS=${_MIGRATION_PROXY_CERT_WARN_DAYS}" >> ${_barCnf}

    echo "###"                                                      >> ${_barCnf}
    echo "_ENABLE_NEWRELIC_SYSMOND=${_ENABLE_NEWRELIC_SYSMOND:-NO}" >> ${_barCnf}
    echo "_ALLOW_PHP_FPM_RELOAD=${_ALLOW_PHP_FPM_RELOAD:-NO}"       >> ${_barCnf}
    echo "_ALLOW_CODEBASECHECK=${_ALLOW_CODEBASECHECK:-NO}"         >> ${_barCnf}
    echo "_INSTANT_CSF_BLOCK=${_INSTANT_CSF_BLOCK:-NO}"             >> ${_barCnf}
    echo "_DENY_JETTY9=${_DENY_JETTY9:-NO}"               >> ${_barCnf}
    echo "_DENY_SOLR7=${_DENY_SOLR7:-NO}"                 >> ${_barCnf}
    echo "_DENY_SOLR9=${_DENY_SOLR9:-NO}"                 >> ${_barCnf}
    echo "_ALLOW_NGINX_RESTART=${_ALLOW_NGINX_RESTART:-NO}"  >> ${_barCnf}
    echo "_ALLOW_VALKEY_RESTART=${_ALLOW_VALKEY_RESTART:-NO}"  >> ${_barCnf}
    echo "_DEBUG_EMAIL=${_DEBUG_EMAIL:-NO}"               >> ${_barCnf}
    echo "_GOACCESS_AI_REPORT=${_GOACCESS_AI_REPORT:-NO}" >> ${_barCnf}
    echo "_GOACCESS_ALL=${_GOACCESS_ALL:-NO}"             >> ${_barCnf}
    echo "_GOACCESS_VHOSTS=${_GOACCESS_VHOSTS:-NO}"       >> ${_barCnf}
    echo "_GOACCESS_EXCLUDE_IPS=\"${_GOACCESS_EXCLUDE_IPS}\""  >> ${_barCnf}
    echo "_GOACCESS_DAYS=${_GOACCESS_DAYS:-90}"           >> ${_barCnf}
    echo "_OCTOPUS_UPGRADE_RERUN_SILENT=${_OCTOPUS_UPGRADE_RERUN_SILENT:-NO}"  >> ${_barCnf}
    echo "_INSTANT_BUSY_MYSQL_ACTION=${_INSTANT_BUSY_MYSQL_ACTION:-NO}"  >> ${_barCnf}
    echo "_MYSQLADMIN_MONITOR=${_MYSQLADMIN_MONITOR:-NO}"  >> ${_barCnf}
    echo "_ALLOW_SENDMAIL=${_ALLOW_SENDMAIL:-NO}"         >> ${_barCnf}
    echo "_NO_SYSCTL_UPDATE=${_NO_SYSCTL_UPDATE:-NO}"     >> ${_barCnf}
    echo "_DEBUG_PURGE_BUILD_TREE=${_DEBUG_PURGE_BUILD_TREE:-NO}"  >> ${_barCnf}
    echo "_DEBUG_DAILY=${_DEBUG_DAILY:-NO}"               >> ${_barCnf}
    echo "_DISABLE_AUDITD_LOGS=${_DISABLE_AUDITD_LOGS:-NO}"  >> ${_barCnf}
    echo "_DONT_USE_FANCY_BASH_LOGIN=${_DONT_USE_FANCY_BASH_LOGIN:-NO}"  >> ${_barCnf}
    echo "_INCLUDE_PHP_LATEST=${_INCLUDE_PHP_LATEST:-NO}"  >> ${_barCnf}
    echo "_MY_RESTART_AFTER_OPTIMIZE=${_MY_RESTART_AFTER_OPTIMIZE:-NO}"  >> ${_barCnf}
    echo "_DENY_JAVA=${_DENY_JAVA:-NO}"                   >> ${_barCnf}
    echo "_SKIP_PERMISSIONS_PASS=${_SKIP_PERMISSIONS_PASS:-NO}"  >> ${_barCnf}
    echo "_ALLOW_AEGIR_QUEUE=${_ALLOW_AEGIR_QUEUE:-NO}"   >> ${_barCnf}
    echo "_DISABLE_MYSQL_CLEANUP=${_DISABLE_MYSQL_CLEANUP:-NO}"  >> ${_barCnf}
    echo "_DEBUG_MONITOR=${_DEBUG_MONITOR:-NO}"           >> ${_barCnf}
    echo "_ALLOW_DU=${_ALLOW_DU:-NO}"                     >> ${_barCnf}
    echo "_HOME_NO_WILDCARD_CHMOD=${_HOME_NO_WILDCARD_CHMOD:-NO}"  >> ${_barCnf}
    echo "_ALLOW_CLAMAV=${_ALLOW_CLAMAV:-NO}"             >> ${_barCnf}
    echo "_DENY_CLAMAV=${_DENY_CLAMAV:-NO}"               >> ${_barCnf}
    echo "_FORCE_CI_BOX=${_FORCE_CI_BOX:-NO}"             >> ${_barCnf}
    echo "_NO_CRON_AUTOSTART=${_NO_CRON_AUTOSTART:-NO}"   >> ${_barCnf}
    echo "_SWAP_AUTOSIZE=${_SWAP_AUTOSIZE:-YES}"         >> ${_barCnf}
    echo "_SYSSTAT_HISTORY=${_SYSSTAT_HISTORY:-YES}"     >> ${_barCnf}
    echo "_DISK_WAIT_ALERT=${_DISK_WAIT_ALERT:-YES}"     >> ${_barCnf}
    echo "_DISK_WAIT_MS=${_DISK_WAIT_MS:-10}"            >> ${_barCnf}

    echo "###"                                                >> ${_barCnf}
    echo "### Barracuda"                                      >> ${_barCnf}
    echo "###"                                                >> ${_barCnf}

    ### Force HTTP/2 or SPDY plus PFS on supported systems
    sed -i "s/^_NGINX_SPDY=.*/_NGINX_SPDY=YES/g"                 ${_barCnf}
    wait
    sed -i "s/^_NGINX_FORWARD.*/_NGINX_FORWARD_SECRECY=YES/g"    ${_barCnf}
    wait
    ### Retired: ImageMagick is distro-packages-only now (since 2026-07-15)
    sed -i "/^_MAGICK_FROM_SOURCES=/d"                           ${_barCnf}
    wait
    sed -i "s/^_AUTOPILOT=.*/_AUTOPILOT=YES/g"                   ${_barCnf}
    wait
    ### Retired: every server downloads the signed archives (since 2026-12-10)
    sed -i "/^_DL_MODE=/d;/^_FORCE_GIT_MIRROR=/d"              ${_barCnf}
    wait
    ### Retired: OpenSSH is an always-on component now (since 2026-07-14)
    sed -i "/^_SSH_FROM_SOURCES=/d"                              ${_barCnf}
    wait
    ### Retired: every PHP-FPM pool keeps one disable_functions list (since 2026-10-12)
    sed -i "/^_PHP_FPM_DENY=/d"                                  ${_barCnf}
    wait
    sed -i "s/^_STRICT_BIN_.*/_STRICT_BIN_PERMISSIONS=YES/g"     ${_barCnf}
    wait
    sed -i "s/^_STRONG_PASS.*/_STRONG_PASSWORDS=YES/g"           ${_barCnf}
    wait
    sed -i "s/^_PERMISSIONS_FIX=.*/_PERMISSIONS_FIX=YES/g"       ${_barCnf}
    wait
    sed -i "/^_DL_MODE=/d;/^_FORCE_GIT_MIRROR=/d" /root/.*.octopus.cnf &> /dev/null
    wait
    sed -i "s/^_STRONG_PASS.*/_STRONG_PASSWORDS=YES/g" /root/.*.octopus.cnf &> /dev/null
    wait
    sed -i "s/^_VALKEY_LISTEN.*/_VALKEY_LISTEN_MODE=SOCKET/g"    ${_barCnf}
    wait
    sed -i "s/^_REDIS_LISTEN.*/_REDIS_LISTEN_MODE=SOCKET/g"      ${_barCnf}
    wait
    if [ "${_OS_CODE}" = "stretch" ] || [ "${_OS_CODE}" = "jessie" ]; then
      if [ -x "/opt/php74/bin/php" ]; then
        _fCli=7.4
      elif [ -x "/opt/php73/bin/php" ]; then
        _fCli=7.3
      elif [ -x "/opt/php72/bin/php" ]; then
        _fCli=7.2
      elif [ -x "/opt/php71/bin/php" ]; then
        _fCli=7.1
      elif [ -x "/opt/php70/bin/php" ]; then
        _fCli=7.0
      elif [ -x "/opt/php56/bin/php" ]; then
        _fCli=5.6
      fi
    else
      _fCli=8.4
    fi
    if [ -z "${_PHP_SINGLE_INSTALL}" ]; then
      sed -i "s/^_PHP_CLI_VERSION=5.6/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=5.6/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_CLI_VERSION=7.0/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=7.0/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_CLI_VERSION=7.1/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=7.1/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_CLI_VERSION=7.2/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=7.2/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_CLI_VERSION=7.3/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=7.3/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_CLI_VERSION=8.0/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=8.0/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
    fi
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ]; then
      sed -i 's~^_MY_EMAIL=.*~_MY_EMAIL="notify@omega8.cc"~'          ${_barCnf}
      wait
    fi
    _convert_etcboa_markers_to_cnf
    _sql_series_never_downgrade
    _sql_xmass_binlog_expiry_rename
    _sql_removed_setting_holds_series
    _sql_short_room_holds_series
    _sql_mirror_rebuild_holds_series
    _instgrp_web_arm_seed
    _nginx_link_guard_seed
    _db_broker_arm_seed
    _boa_sign_mode_seed
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Reading your ${_barCnf} config file"
      sleep 1
      _msg "NOTE! Please review all config options displayed below"
      _msg "NOTE! It will *override* all settings in the Barracuda script"
    fi
    sed -i "s/_SPEED_VALID_MAX=300/_SPEED_VALID_MAX=3600/g" ${_barCnf}
    wait

    if [ "${_STATUS}" = "INIT" ]; then
      _barracuda_cnf_init_complete
    fi

    _CUSTOM_COLLATION_SQL_TEST=$(grep _CUSTOM_COLLATION_SQL ${_barCnf} 2>&1)
    if [[ "${_CUSTOM_COLLATION_SQL_TEST}" =~ "_CUSTOM_COLLATION_SQL" ]]; then
      _DO_NOTHING=YES
    else
      echo "_CUSTOM_COLLATION_SQL=${_CUSTOM_COLLATION_SQL}" >> ${_barCnf}
    fi

    _SQL_LOW_MAX_TTL_TEST=$(grep _SQL_LOW_MAX_TTL ${_barCnf} 2>&1)
    if [[ "${_SQL_LOW_MAX_TTL_TEST}" =~ "_SQL_LOW_MAX_TTL" ]]; then
      _DO_NOTHING=YES
    else
      echo "_SQL_LOW_MAX_TTL=${_SQL_LOW_MAX_TTL}" >> ${_barCnf}
    fi

    _SQL_MAX_TTL_TEST=$(grep _SQL_MAX_TTL ${_barCnf} 2>&1)
    if [[ "${_SQL_MAX_TTL_TEST}" =~ "_SQL_MAX_TTL" ]]; then
      _DO_NOTHING=YES
    else
      echo "_SQL_MAX_TTL=${_SQL_MAX_TTL}" >> ${_barCnf}
    fi

    _CPU_TASK_RATIO_TEST=$(grep _CPU_TASK_RATIO ${_barCnf} 2>&1)
    if [[ "${_CPU_TASK_RATIO_TEST}" =~ "_CPU_TASK_RATIO" ]]; then
      _DO_NOTHING=YES
    else
      echo "_CPU_TASK_RATIO=${_CPU_TASK_RATIO}" >> ${_barCnf}
    fi

    _INCIDENT_REPORT_TEST=$(grep _INCIDENT_REPORT ${_barCnf} 2>&1)
    if [[ "${_INCIDENT_REPORT_TEST}" =~ "_INCIDENT_REPORT" ]]; then
      _DO_NOTHING=YES
    else
      echo "_INCIDENT_REPORT=${_INCIDENT_REPORT}" >> ${_barCnf}
    fi

    _ENABLE_GOACCESS_TEST=$(grep _ENABLE_GOACCESS ${_barCnf} 2>&1)
    if [[ "${_ENABLE_GOACCESS_TEST}" =~ "_ENABLE_GOACCESS" ]]; then
      _DO_NOTHING=YES
    else
      echo "_ENABLE_GOACCESS=${_ENABLE_GOACCESS}" >> ${_barCnf}
    fi

    _NGINX_DOS_DIV_INC_NR_TEST=$(grep _NGINX_DOS_DIV_INC_NR ${_barCnf} 2>&1)
    if [[ "${_NGINX_DOS_DIV_INC_NR_TEST}" =~ "_NGINX_DOS_DIV_INC_NR" ]]; then
      _DO_NOTHING=YES
    else
      echo "_NGINX_DOS_DIV_INC_NR=\"${_NGINX_DOS_DIV_INC_NR}\"" >> ${_barCnf}
    fi

    _NGINX_DOS_IGNORE_TEST=$(grep _NGINX_DOS_IGNORE ${_barCnf} 2>&1)
    if [[ "${_NGINX_DOS_IGNORE_TEST}" =~ "_NGINX_DOS_IGNORE" ]]; then
      _DO_NOTHING=YES
    else
      echo "_NGINX_DOS_IGNORE=${_NGINX_DOS_IGNORE}" >> ${_barCnf}
    fi

    _NGINX_DOS_INC_MIN_TEST=$(grep _NGINX_DOS_INC_MIN ${_barCnf} 2>&1)
    if [[ "${_NGINX_DOS_INC_MIN_TEST}" =~ "_NGINX_DOS_INC_MIN" ]]; then
      _DO_NOTHING=YES
    else
      echo "_NGINX_DOS_INC_MIN=\"${_NGINX_DOS_INC_MIN}\"" >> ${_barCnf}
    fi

    _NGINX_WORKERS_TEST=$(grep _NGINX_WORKERS ${_barCnf} 2>&1)
    if [[ "${_NGINX_WORKERS_TEST}" =~ "_NGINX_WORKERS" ]]; then
      _DO_NOTHING=YES
    else
      echo "_NGINX_WORKERS=${_NGINX_WORKERS}" >> ${_barCnf}
    fi

    _PHP_FPM_WORKERS_TEST=$(grep _PHP_FPM_WORKERS ${_barCnf} 2>&1)
    if [[ "${_PHP_FPM_WORKERS_TEST}" =~ "_PHP_FPM_WORKERS" ]]; then
      _DO_NOTHING=YES
    else
      echo "_PHP_FPM_WORKERS=${_PHP_FPM_WORKERS}" >> ${_barCnf}
    fi

    if [ -d "/data/u" ]; then
      _php_legacy_versions_cleanup_cnf
    fi

    _PHP_FPM_VERSION_TEST=$(grep _PHP_FPM_VERSION ${_barCnf} 2>&1)
    if [[ ! "${_PHP_FPM_VERSION_TEST}" =~ "_PHP_FPM_VERSION" ]]; then
      echo "_PHP_FPM_VERSION=${_PHP_FPM_VERSION}" >> ${_barCnf}
    fi

    _PHP_CLI_VERSION_TEST=$(grep _PHP_CLI_VERSION ${_barCnf} 2>&1)
    if [[ ! "${_PHP_CLI_VERSION_TEST}" =~ "_PHP_CLI_VERSION" ]]; then
      echo "_PHP_CLI_VERSION=${_PHP_CLI_VERSION}" >> ${_barCnf}
    fi

    _PHP_SINGLE_INSTALL_TEST=$(grep _PHP_SINGLE_INSTALL ${_barCnf} 2>&1)
    if [[ ! "${_PHP_SINGLE_INSTALL_TEST}" =~ "_PHP_SINGLE_INSTALL" ]]; then
      echo "_PHP_SINGLE_INSTALL=${_PHP_SINGLE_INSTALL}" >> ${_barCnf}
    fi

    _CUSTOM_CONFIG_LSHELL_TEST=$(grep _CUSTOM_CONFIG_LSHELL ${_barCnf} 2>&1)
    if [[ ! "${_CUSTOM_CONFIG_LSHELL_TEST}" =~ "_CUSTOM_CONFIG_LSHELL" ]]; then
      echo "_CUSTOM_CONFIG_LSHELL=${_CUSTOM_CONFIG_LSHELL}" >> ${_barCnf}
    fi

    _BACKDROP_SUPPORT_TEST=$(grep "^_BACKDROP_SUPPORT=" ${_barCnf} 2>&1)
    if [[ ! "${_BACKDROP_SUPPORT_TEST}" =~ "_BACKDROP_SUPPORT=" ]]; then
      echo "_BACKDROP_SUPPORT=${_BACKDROP_SUPPORT}" >> ${_barCnf}
    fi
    ### Off on self-hosted systems, on by default on hosted ones (see the
    ### top of this function); anchored like _BACKDROP_SUPPORT above.
    _GRAV_SUPPORT_TEST=$(grep "^_GRAV_SUPPORT=" ${_barCnf} 2>&1)
    if [[ ! "${_GRAV_SUPPORT_TEST}" =~ "_GRAV_SUPPORT=" ]]; then
      echo "_GRAV_SUPPORT=${_GRAV_SUPPORT}" >> ${_barCnf}
    fi
    _TXP_SUPPORT_TEST=$(grep "^_TXP_SUPPORT=" ${_barCnf} 2>&1)
    if [[ ! "${_TXP_SUPPORT_TEST}" =~ "_TXP_SUPPORT=" ]]; then
      echo "_TXP_SUPPORT=${_TXP_SUPPORT}" >> ${_barCnf}
    fi
    ### One-shot flip on hosted systems: a NO seeded while both shipped dark
    ### everywhere predates any operator choice; a NO written after the
    ### marker lands stays.
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ] \
      && ! grep -q "^### _GRAV_TXP_SUPPORT_MIGRATED" "${_barCnf}" 2> /dev/null; then
      sed -i "s/^_GRAV_SUPPORT=NO$/_GRAV_SUPPORT=YES/g" "${_barCnf}"
      sed -i "s/^_TXP_SUPPORT=NO$/_TXP_SUPPORT=YES/g" "${_barCnf}"
      echo "### _GRAV_TXP_SUPPORT_MIGRATED" >> "${_barCnf}"
    fi
    ### One-shot opt-out migration: a NO seeded while the gate briefly
    ### defaulted to NO (2026-07-11..13) predates any operator choice, so
    ### flip it once; a NO written after the marker lands stays sticky.
    _BDR_MIGRATED_TEST=$(grep _BACKDROP_SUPPORT_MIGRATED ${_barCnf} 2>&1)
    if [[ ! "${_BDR_MIGRATED_TEST}" =~ "_BACKDROP_SUPPORT_MIGRATED" ]]; then
      sed -i "s/^_BACKDROP_SUPPORT=NO$/_BACKDROP_SUPPORT=YES/g" ${_barCnf}
      echo "### _BACKDROP_SUPPORT_MIGRATED" >> ${_barCnf}
    fi

    ### Converted control-file toggles: anchored on the full key with
    ### '=' (like _BACKDROP_SUPPORT above, unlike the legacy stanzas)
    ### -- an unanchored test would match the provenance comments the
    ### converter writes and suppress the append forever.
    [ -n "$(tail -c1 "${_barCnf}" 2>/dev/null)" ] && echo >> "${_barCnf}"
    _ENABLE_NEWRELIC_SYSMOND_TEST=$(grep "^_ENABLE_NEWRELIC_SYSMOND=" ${_barCnf} 2>&1)
    if [[ ! "${_ENABLE_NEWRELIC_SYSMOND_TEST}" =~ "_ENABLE_NEWRELIC_SYSMOND=" ]]; then
      echo "_ENABLE_NEWRELIC_SYSMOND=${_ENABLE_NEWRELIC_SYSMOND:-NO}" >> ${_barCnf}
    fi
    _ALLOW_PHP_FPM_RELOAD_TEST=$(grep "^_ALLOW_PHP_FPM_RELOAD=" ${_barCnf} 2>&1)
    if [[ ! "${_ALLOW_PHP_FPM_RELOAD_TEST}" =~ "_ALLOW_PHP_FPM_RELOAD=" ]]; then
      echo "_ALLOW_PHP_FPM_RELOAD=${_ALLOW_PHP_FPM_RELOAD:-NO}" >> ${_barCnf}
    fi
    _ALLOW_CODEBASECHECK_TEST=$(grep "^_ALLOW_CODEBASECHECK=" ${_barCnf} 2>&1)
    if [[ ! "${_ALLOW_CODEBASECHECK_TEST}" =~ "_ALLOW_CODEBASECHECK=" ]]; then
      echo "_ALLOW_CODEBASECHECK=${_ALLOW_CODEBASECHECK:-NO}" >> ${_barCnf}
    fi
    _INSTANT_CSF_BLOCK_TEST=$(grep "^_INSTANT_CSF_BLOCK=" ${_barCnf} 2>&1)
    if [[ ! "${_INSTANT_CSF_BLOCK_TEST}" =~ "_INSTANT_CSF_BLOCK=" ]]; then
      echo "_INSTANT_CSF_BLOCK=${_INSTANT_CSF_BLOCK:-NO}" >> ${_barCnf}
    fi
    _DENY_JETTY9_TEST=$(grep "^_DENY_JETTY9=" ${_barCnf} 2>&1)
    if [[ ! "${_DENY_JETTY9_TEST}" =~ "_DENY_JETTY9=" ]]; then
      echo "_DENY_JETTY9=${_DENY_JETTY9:-NO}" >> ${_barCnf}
    fi
    _DENY_SOLR7_TEST=$(grep "^_DENY_SOLR7=" ${_barCnf} 2>&1)
    if [[ ! "${_DENY_SOLR7_TEST}" =~ "_DENY_SOLR7=" ]]; then
      echo "_DENY_SOLR7=${_DENY_SOLR7:-NO}" >> ${_barCnf}
    fi
    ### The control panel's own PHP (on by default; an explicit NO stays)
    _HM_CLI_FLOOR_TEST=$(grep "^_HM_CLI_FLOOR=" ${_barCnf} 2>&1)
    if [[ ! "${_HM_CLI_FLOOR_TEST}" =~ "_HM_CLI_FLOOR=" ]]; then
      echo "_HM_CLI_FLOOR=${_HM_CLI_FLOOR:-7.4}" >> ${_barCnf}
    fi
    _HM_FPM_POOL_TEST=$(grep "^_HM_FPM_POOL=" ${_barCnf} 2>&1)
    if [[ ! "${_HM_FPM_POOL_TEST}" =~ "_HM_FPM_POOL=" ]]; then
      echo "_HM_FPM_POOL=${_HM_FPM_POOL:-YES}" >> ${_barCnf}
    fi
    _HM_FPM_VERSION_TEST=$(grep "^_HM_FPM_VERSION=" ${_barCnf} 2>&1)
    if [[ ! "${_HM_FPM_VERSION_TEST}" =~ "_HM_FPM_VERSION=" ]]; then
      echo "_HM_FPM_VERSION=${_HM_FPM_VERSION}" >> ${_barCnf}
    fi
    ### The cron-only pools of Drupal 9.5+ scheduled cron (on by default)
    _PHP_CRON_POOL_TEST=$(grep "^_PHP_CRON_POOL=" ${_barCnf} 2>&1)
    if [[ ! "${_PHP_CRON_POOL_TEST}" =~ "_PHP_CRON_POOL=" ]]; then
      echo "_PHP_CRON_POOL=${_PHP_CRON_POOL:-YES}" >> ${_barCnf}
    fi
    _DENY_SOLR9_TEST=$(grep "^_DENY_SOLR9=" ${_barCnf} 2>&1)
    if [[ ! "${_DENY_SOLR9_TEST}" =~ "_DENY_SOLR9=" ]]; then
      echo "_DENY_SOLR9=${_DENY_SOLR9:-NO}" >> ${_barCnf}
    fi
    _ALLOW_NGINX_RESTART_TEST=$(grep "^_ALLOW_NGINX_RESTART=" ${_barCnf} 2>&1)
    if [[ ! "${_ALLOW_NGINX_RESTART_TEST}" =~ "_ALLOW_NGINX_RESTART=" ]]; then
      echo "_ALLOW_NGINX_RESTART=${_ALLOW_NGINX_RESTART:-NO}" >> ${_barCnf}
    fi
    _ALLOW_VALKEY_RESTART_TEST=$(grep "^_ALLOW_VALKEY_RESTART=" ${_barCnf} 2>&1)
    if [[ ! "${_ALLOW_VALKEY_RESTART_TEST}" =~ "_ALLOW_VALKEY_RESTART=" ]]; then
      echo "_ALLOW_VALKEY_RESTART=${_ALLOW_VALKEY_RESTART:-NO}" >> ${_barCnf}
    fi
    _DEBUG_EMAIL_TEST=$(grep "^_DEBUG_EMAIL=" ${_barCnf} 2>&1)
    if [[ ! "${_DEBUG_EMAIL_TEST}" =~ "_DEBUG_EMAIL=" ]]; then
      echo "_DEBUG_EMAIL=${_DEBUG_EMAIL:-NO}" >> ${_barCnf}
    fi
    _GOACCESS_AI_REPORT_TEST=$(grep "^_GOACCESS_AI_REPORT=" ${_barCnf} 2>&1)
    if [[ ! "${_GOACCESS_AI_REPORT_TEST}" =~ "_GOACCESS_AI_REPORT=" ]]; then
      echo "_GOACCESS_AI_REPORT=${_GOACCESS_AI_REPORT:-NO}" >> ${_barCnf}
    fi
    _GOACCESS_ALL_TEST=$(grep "^_GOACCESS_ALL=" ${_barCnf} 2>&1)
    if [[ ! "${_GOACCESS_ALL_TEST}" =~ "_GOACCESS_ALL=" ]]; then
      echo "_GOACCESS_ALL=${_GOACCESS_ALL:-NO}" >> ${_barCnf}
    fi
    _GOACCESS_VHOSTS_TEST=$(grep "^_GOACCESS_VHOSTS=" ${_barCnf} 2>&1)
    if [[ ! "${_GOACCESS_VHOSTS_TEST}" =~ "_GOACCESS_VHOSTS=" ]]; then
      echo "_GOACCESS_VHOSTS=${_GOACCESS_VHOSTS:-NO}" >> ${_barCnf}
    fi
    _GOACCESS_EXCLUDE_IPS_TEST=$(grep "^_GOACCESS_EXCLUDE_IPS=" ${_barCnf} 2>&1)
    if [[ ! "${_GOACCESS_EXCLUDE_IPS_TEST}" =~ "_GOACCESS_EXCLUDE_IPS=" ]]; then
      echo "_GOACCESS_EXCLUDE_IPS=\"${_GOACCESS_EXCLUDE_IPS}\"" >> ${_barCnf}
    fi
    _GOACCESS_DAYS_TEST=$(grep "^_GOACCESS_DAYS=" ${_barCnf} 2>&1)
    if [[ ! "${_GOACCESS_DAYS_TEST}" =~ "_GOACCESS_DAYS=" ]]; then
      echo "_GOACCESS_DAYS=${_GOACCESS_DAYS:-90}" >> ${_barCnf}
    fi
    _OCTOPUS_UPGRADE_RERUN_SILENT_TEST=$(grep "^_OCTOPUS_UPGRADE_RERUN_SILENT=" ${_barCnf} 2>&1)
    if [[ ! "${_OCTOPUS_UPGRADE_RERUN_SILENT_TEST}" =~ "_OCTOPUS_UPGRADE_RERUN_SILENT=" ]]; then
      echo "_OCTOPUS_UPGRADE_RERUN_SILENT=${_OCTOPUS_UPGRADE_RERUN_SILENT:-NO}" >> ${_barCnf}
    fi
    _INSTANT_BUSY_MYSQL_ACTION_TEST=$(grep "^_INSTANT_BUSY_MYSQL_ACTION=" ${_barCnf} 2>&1)
    if [[ ! "${_INSTANT_BUSY_MYSQL_ACTION_TEST}" =~ "_INSTANT_BUSY_MYSQL_ACTION=" ]]; then
      echo "_INSTANT_BUSY_MYSQL_ACTION=${_INSTANT_BUSY_MYSQL_ACTION:-NO}" >> ${_barCnf}
    fi
    _MYSQLADMIN_MONITOR_TEST=$(grep "^_MYSQLADMIN_MONITOR=" ${_barCnf} 2>&1)
    if [[ ! "${_MYSQLADMIN_MONITOR_TEST}" =~ "_MYSQLADMIN_MONITOR=" ]]; then
      echo "_MYSQLADMIN_MONITOR=${_MYSQLADMIN_MONITOR:-NO}" >> ${_barCnf}
    fi
    _ALLOW_SENDMAIL_TEST=$(grep "^_ALLOW_SENDMAIL=" ${_barCnf} 2>&1)
    if [[ ! "${_ALLOW_SENDMAIL_TEST}" =~ "_ALLOW_SENDMAIL=" ]]; then
      echo "_ALLOW_SENDMAIL=${_ALLOW_SENDMAIL:-NO}" >> ${_barCnf}
    fi
    _NO_SYSCTL_UPDATE_TEST=$(grep "^_NO_SYSCTL_UPDATE=" ${_barCnf} 2>&1)
    if [[ ! "${_NO_SYSCTL_UPDATE_TEST}" =~ "_NO_SYSCTL_UPDATE=" ]]; then
      echo "_NO_SYSCTL_UPDATE=${_NO_SYSCTL_UPDATE:-NO}" >> ${_barCnf}
    fi
    _DEBUG_PURGE_BUILD_TREE_TEST=$(grep "^_DEBUG_PURGE_BUILD_TREE=" ${_barCnf} 2>&1)
    if [[ ! "${_DEBUG_PURGE_BUILD_TREE_TEST}" =~ "_DEBUG_PURGE_BUILD_TREE=" ]]; then
      echo "_DEBUG_PURGE_BUILD_TREE=${_DEBUG_PURGE_BUILD_TREE:-NO}" >> ${_barCnf}
    fi
    _DEBUG_DAILY_TEST=$(grep "^_DEBUG_DAILY=" ${_barCnf} 2>&1)
    if [[ ! "${_DEBUG_DAILY_TEST}" =~ "_DEBUG_DAILY=" ]]; then
      echo "_DEBUG_DAILY=${_DEBUG_DAILY:-NO}" >> ${_barCnf}
    fi
    _DISABLE_AUDITD_LOGS_TEST=$(grep "^_DISABLE_AUDITD_LOGS=" ${_barCnf} 2>&1)
    if [[ ! "${_DISABLE_AUDITD_LOGS_TEST}" =~ "_DISABLE_AUDITD_LOGS=" ]]; then
      echo "_DISABLE_AUDITD_LOGS=${_DISABLE_AUDITD_LOGS:-NO}" >> ${_barCnf}
    fi
    _DONT_USE_FANCY_BASH_LOGIN_TEST=$(grep "^_DONT_USE_FANCY_BASH_LOGIN=" ${_barCnf} 2>&1)
    if [[ ! "${_DONT_USE_FANCY_BASH_LOGIN_TEST}" =~ "_DONT_USE_FANCY_BASH_LOGIN=" ]]; then
      echo "_DONT_USE_FANCY_BASH_LOGIN=${_DONT_USE_FANCY_BASH_LOGIN:-NO}" >> ${_barCnf}
    fi
    _INCLUDE_PHP_LATEST_TEST=$(grep "^_INCLUDE_PHP_LATEST=" ${_barCnf} 2>&1)
    if [[ ! "${_INCLUDE_PHP_LATEST_TEST}" =~ "_INCLUDE_PHP_LATEST=" ]]; then
      echo "_INCLUDE_PHP_LATEST=${_INCLUDE_PHP_LATEST:-NO}" >> ${_barCnf}
    fi
    _MY_RESTART_AFTER_OPTIMIZE_TEST=$(grep "^_MY_RESTART_AFTER_OPTIMIZE=" ${_barCnf} 2>&1)
    if [[ ! "${_MY_RESTART_AFTER_OPTIMIZE_TEST}" =~ "_MY_RESTART_AFTER_OPTIMIZE=" ]]; then
      echo "_MY_RESTART_AFTER_OPTIMIZE=${_MY_RESTART_AFTER_OPTIMIZE:-NO}" >> ${_barCnf}
    fi
    _DENY_JAVA_TEST=$(grep "^_DENY_JAVA=" ${_barCnf} 2>&1)
    if [[ ! "${_DENY_JAVA_TEST}" =~ "_DENY_JAVA=" ]]; then
      echo "_DENY_JAVA=${_DENY_JAVA:-NO}" >> ${_barCnf}
    fi
    _SKIP_PERMISSIONS_PASS_TEST=$(grep "^_SKIP_PERMISSIONS_PASS=" ${_barCnf} 2>&1)
    if [[ ! "${_SKIP_PERMISSIONS_PASS_TEST}" =~ "_SKIP_PERMISSIONS_PASS=" ]]; then
      echo "_SKIP_PERMISSIONS_PASS=${_SKIP_PERMISSIONS_PASS:-NO}" >> ${_barCnf}
    fi
    _ALLOW_AEGIR_QUEUE_TEST=$(grep "^_ALLOW_AEGIR_QUEUE=" ${_barCnf} 2>&1)
    if [[ ! "${_ALLOW_AEGIR_QUEUE_TEST}" =~ "_ALLOW_AEGIR_QUEUE=" ]]; then
      echo "_ALLOW_AEGIR_QUEUE=${_ALLOW_AEGIR_QUEUE:-NO}" >> ${_barCnf}
    fi
    _DISABLE_MYSQL_CLEANUP_TEST=$(grep "^_DISABLE_MYSQL_CLEANUP=" ${_barCnf} 2>&1)
    if [[ ! "${_DISABLE_MYSQL_CLEANUP_TEST}" =~ "_DISABLE_MYSQL_CLEANUP=" ]]; then
      echo "_DISABLE_MYSQL_CLEANUP=${_DISABLE_MYSQL_CLEANUP:-NO}" >> ${_barCnf}
    fi
    _DEBUG_MONITOR_TEST=$(grep "^_DEBUG_MONITOR=" ${_barCnf} 2>&1)
    if [[ ! "${_DEBUG_MONITOR_TEST}" =~ "_DEBUG_MONITOR=" ]]; then
      echo "_DEBUG_MONITOR=${_DEBUG_MONITOR:-NO}" >> ${_barCnf}
    fi
    _ALLOW_DU_TEST=$(grep "^_ALLOW_DU=" ${_barCnf} 2>&1)
    if [[ ! "${_ALLOW_DU_TEST}" =~ "_ALLOW_DU=" ]]; then
      echo "_ALLOW_DU=${_ALLOW_DU:-NO}" >> ${_barCnf}
    fi
    _HOME_NO_WILDCARD_CHMOD_TEST=$(grep "^_HOME_NO_WILDCARD_CHMOD=" ${_barCnf} 2>&1)
    if [[ ! "${_HOME_NO_WILDCARD_CHMOD_TEST}" =~ "_HOME_NO_WILDCARD_CHMOD=" ]]; then
      echo "_HOME_NO_WILDCARD_CHMOD=${_HOME_NO_WILDCARD_CHMOD:-NO}" >> ${_barCnf}
    fi
    _ALLOW_CLAMAV_TEST=$(grep "^_ALLOW_CLAMAV=" ${_barCnf} 2>&1)
    if [[ ! "${_ALLOW_CLAMAV_TEST}" =~ "_ALLOW_CLAMAV=" ]]; then
      echo "_ALLOW_CLAMAV=${_ALLOW_CLAMAV:-NO}" >> ${_barCnf}
    fi
    _DENY_CLAMAV_TEST=$(grep "^_DENY_CLAMAV=" ${_barCnf} 2>&1)
    if [[ ! "${_DENY_CLAMAV_TEST}" =~ "_DENY_CLAMAV=" ]]; then
      echo "_DENY_CLAMAV=${_DENY_CLAMAV:-NO}" >> ${_barCnf}
    fi
    _FORCE_CI_BOX_TEST=$(grep "^_FORCE_CI_BOX=" ${_barCnf} 2>&1)
    if [[ ! "${_FORCE_CI_BOX_TEST}" =~ "_FORCE_CI_BOX=" ]]; then
      echo "_FORCE_CI_BOX=${_FORCE_CI_BOX:-NO}" >> ${_barCnf}
    fi
    _NO_CRON_AUTOSTART_TEST=$(grep "^_NO_CRON_AUTOSTART=" ${_barCnf} 2>&1)
    if [[ ! "${_NO_CRON_AUTOSTART_TEST}" =~ "_NO_CRON_AUTOSTART=" ]]; then
      echo "_NO_CRON_AUTOSTART=${_NO_CRON_AUTOSTART:-NO}" >> ${_barCnf}
    fi
    _SWAP_AUTOSIZE_TEST=$(grep "^_SWAP_AUTOSIZE=" ${_barCnf} 2>&1)
    if [[ ! "${_SWAP_AUTOSIZE_TEST}" =~ "_SWAP_AUTOSIZE=" ]]; then
      echo "_SWAP_AUTOSIZE=${_SWAP_AUTOSIZE:-YES}" >> ${_barCnf}
    fi
    _SYSSTAT_HISTORY_TEST=$(grep "^_SYSSTAT_HISTORY=" ${_barCnf} 2>&1)
    if [[ ! "${_SYSSTAT_HISTORY_TEST}" =~ "_SYSSTAT_HISTORY=" ]]; then
      echo "_SYSSTAT_HISTORY=${_SYSSTAT_HISTORY:-YES}" >> ${_barCnf}
    fi
    _DISK_WAIT_ALERT_TEST=$(grep "^_DISK_WAIT_ALERT=" ${_barCnf} 2>&1)
    if [[ ! "${_DISK_WAIT_ALERT_TEST}" =~ "_DISK_WAIT_ALERT=" ]]; then
      echo "_DISK_WAIT_ALERT=${_DISK_WAIT_ALERT:-YES}" >> ${_barCnf}
    fi
    _DISK_WAIT_MS_TEST=$(grep "^_DISK_WAIT_MS=" ${_barCnf} 2>&1)
    if [[ ! "${_DISK_WAIT_MS_TEST}" =~ "_DISK_WAIT_MS=" ]]; then
      echo "_DISK_WAIT_MS=${_DISK_WAIT_MS:-10}" >> ${_barCnf}
    fi
    _convert_etcboa_markers_to_cnf

    _CUSTOM_CONFIG_CSF_TEST=$(grep _CUSTOM_CONFIG_CSF ${_barCnf} 2>&1)
    if [[ ! "${_CUSTOM_CONFIG_CSF_TEST}" =~ "_CUSTOM_CONFIG_CSF" ]]; then
      echo "_CUSTOM_CONFIG_CSF=${_CUSTOM_CONFIG_CSF}" >> ${_barCnf}
    fi

    _CUSTOM_CONFIG_SQL_TEST=$(grep _CUSTOM_CONFIG_SQL ${_barCnf} 2>&1)
    if [[ ! "${_CUSTOM_CONFIG_SQL_TEST}" =~ "_CUSTOM_CONFIG_SQL" ]]; then
      echo "_CUSTOM_CONFIG_SQL=${_CUSTOM_CONFIG_SQL}" >> ${_barCnf}
    fi

    _SPEED_VALID_MAX_TEST=$(grep _SPEED_VALID_MAX ${_barCnf} 2>&1)
    if [[ ! "${_SPEED_VALID_MAX_TEST}" =~ "_SPEED_VALID_MAX" ]]; then
      echo "_SPEED_VALID_MAX=${_SPEED_VALID_MAX}" >> ${_barCnf}
    fi

    _NGINX_DOS_LIMIT_TEST=$(grep _NGINX_DOS_LIMIT ${_barCnf} 2>&1)
    if [[ ! "${_NGINX_DOS_LIMIT_TEST}" =~ "_NGINX_DOS_LIMIT" ]]; then
      echo "_NGINX_DOS_LIMIT=${_NGINX_DOS_LIMIT}" >> ${_barCnf}
    fi

    _CPU_SPIDER_RATIO_TEST=$(grep _CPU_SPIDER_RATIO ${_barCnf} 2>&1)
    if [[ ! "${_CPU_SPIDER_RATIO_TEST}" =~ "_CPU_SPIDER_RATIO" ]]; then
      echo "_CPU_SPIDER_RATIO=${_CPU_SPIDER_RATIO}" >> ${_barCnf}
    fi

    _CPU_MAX_RATIO_TEST=$(grep _CPU_MAX_RATIO ${_barCnf} 2>&1)
    if [[ ! "${_CPU_MAX_RATIO_TEST}" =~ "_CPU_MAX_RATIO" ]]; then
      echo "_CPU_MAX_RATIO=${_CPU_MAX_RATIO}" >> ${_barCnf}
    fi

    _CPU_CRIT_RATIO_TEST=$(grep _CPU_CRIT_RATIO ${_barCnf} 2>&1)
    if [[ ! "${_CPU_CRIT_RATIO_TEST}" =~ "_CPU_CRIT_RATIO" ]]; then
      echo "_CPU_CRIT_RATIO=${_CPU_CRIT_RATIO}" >> ${_barCnf}
    fi

    _SYSTEM_UP_ONLY_TEST=$(grep _SYSTEM_UP_ONLY ${_barCnf} 2>&1)
    if [[ ! "${_SYSTEM_UP_ONLY_TEST}" =~ "_SYSTEM_UP_ONLY" ]]; then
      echo "_SYSTEM_UP_ONLY=${_SYSTEM_UP_ONLY}" >> ${_barCnf}
    fi

    _AEGIR_UPGRADE_ONLY_TEST=$(grep _AEGIR_UPGRADE_ONLY ${_barCnf} 2>&1)
    if [[ ! "${_AEGIR_UPGRADE_ONLY_TEST}" =~ "_AEGIR_UPGRADE_ONLY" ]]; then
      echo "_AEGIR_UPGRADE_ONLY=${_AEGIR_UPGRADE_ONLY}" >> ${_barCnf}
    fi

    _CUSTOM_CONFIG_VALKEY_TEST=$(grep _CUSTOM_CONFIG_VALKEY ${_barCnf} 2>&1)
    if [[ ! "${_CUSTOM_CONFIG_VALKEY_TEST}" =~ "_CUSTOM_CONFIG_VALKEY" ]]; then
      echo "_CUSTOM_CONFIG_VALKEY=${_CUSTOM_CONFIG_VALKEY}" >> ${_barCnf}
    fi

    _CUSTOM_CONFIG_REDIS_TEST=$(grep _CUSTOM_CONFIG_REDIS ${_barCnf} 2>&1)
    if [[ ! "${_CUSTOM_CONFIG_REDIS_TEST}" =~ "_CUSTOM_CONFIG_REDIS" ]]; then
      echo "_CUSTOM_CONFIG_REDIS=${_CUSTOM_CONFIG_REDIS}" >> ${_barCnf}
    fi

    _NEWRELIC_KEY_TEST=$(grep _NEWRELIC_KEY ${_barCnf} 2>&1)
    if [[ ! "${_NEWRELIC_KEY_TEST}" =~ "_NEWRELIC_KEY" ]]; then
      if [ ! -z "${_NEWRELIC_KEY}" ]; then
        echo "_NEWRELIC_KEY=${_NEWRELIC_KEY}" >> ${_barCnf}
      else
        if [ -e "/etc/newrelic/newrelic.cfg" ]; then
          _NEWRELIC_KEY=$(grep license_key /etc/newrelic/newrelic.cfg 2>/dev/null | tr -d '\n')
          echo "_NEWRELIC_KEY=${_NEWRELIC_KEY}" >> ${_barCnf}
          sed -i "s/license_key=//g" ${_barCnf}
          wait
        fi
      fi
    fi

    _EXTRA_PACKAGES_TEST=$(grep _EXTRA_PACKAGES ${_barCnf} 2>&1)
    if [[ ! "${_EXTRA_PACKAGES_TEST}" =~ "_EXTRA_PACKAGES" ]]; then
      echo "_EXTRA_PACKAGES=${_EXTRA_PACKAGES}" >> ${_barCnf}
    fi

    _PHP_EXTRA_CONF_TEST=$(grep _PHP_EXTRA_CONF ${_barCnf} 2>&1)
    if [[ ! "${_PHP_EXTRA_CONF_TEST}" =~ "_PHP_EXTRA_CONF" ]]; then
      echo "_PHP_EXTRA_CONF=\"${_PHP_EXTRA_CONF}\"" >> ${_barCnf}
    fi

    _STRONG_PASSWORDS_TEST=$(grep _STRONG_PASSWORDS ${_barCnf} 2>&1)
    if [[ ! "${_STRONG_PASSWORDS_TEST}" =~ "_STRONG_PASSWORDS" ]]; then
      echo "_STRONG_PASSWORDS=${_STRONG_PASSWORDS}" >> ${_barCnf}
    fi

    _DB_BINARY_LOG_TEST=$(grep _DB_BINARY_LOG ${_barCnf} 2>&1)
    if [[ ! "${_DB_BINARY_LOG_TEST}" =~ "_DB_BINARY_LOG" ]]; then
      echo "_DB_BINARY_LOG=${_DB_BINARY_LOG}" >> ${_barCnf}
    fi

    _SQL_BUFFER_POOL_FORCE_TEST=$(grep _SQL_BUFFER_POOL_FORCE ${_barCnf} 2>&1)
    if [[ ! "${_SQL_BUFFER_POOL_FORCE_TEST}" =~ "_SQL_BUFFER_POOL_FORCE" ]]; then
      echo "_SQL_BUFFER_POOL_FORCE=\"${_SQL_BUFFER_POOL_FORCE}\"" >> ${_barCnf}
    fi

    _SQL_TMP_TABLE_FORCE_TEST=$(grep _SQL_TMP_TABLE_FORCE ${_barCnf} 2>&1)
    if [[ ! "${_SQL_TMP_TABLE_FORCE_TEST}" =~ "_SQL_TMP_TABLE_FORCE" ]]; then
      echo "_SQL_TMP_TABLE_FORCE=\"${_SQL_TMP_TABLE_FORCE}\"" >> ${_barCnf}
    fi

    _SQL_KEY_BUFFER_FORCE_TEST=$(grep _SQL_KEY_BUFFER_FORCE ${_barCnf} 2>&1)
    if [[ ! "${_SQL_KEY_BUFFER_FORCE_TEST}" =~ "_SQL_KEY_BUFFER_FORCE" ]]; then
      echo "_SQL_KEY_BUFFER_FORCE=\"${_SQL_KEY_BUFFER_FORCE}\"" >> ${_barCnf}
    fi

    _SQL_LOG_FILE_SIZE_FORCE_TEST=$(grep _SQL_LOG_FILE_SIZE_FORCE ${_barCnf} 2>&1)
    if [[ ! "${_SQL_LOG_FILE_SIZE_FORCE_TEST}" =~ "_SQL_LOG_FILE_SIZE_FORCE" ]]; then
      echo "_SQL_LOG_FILE_SIZE_FORCE=\"${_SQL_LOG_FILE_SIZE_FORCE}\"" >> ${_barCnf}
    fi

    _SQL_MAX_CONNECTIONS_FORCE_TEST=$(grep _SQL_MAX_CONNECTIONS_FORCE ${_barCnf} 2>&1)
    if [[ ! "${_SQL_MAX_CONNECTIONS_FORCE_TEST}" =~ "_SQL_MAX_CONNECTIONS_FORCE" ]]; then
      echo "_SQL_MAX_CONNECTIONS_FORCE=\"${_SQL_MAX_CONNECTIONS_FORCE}\"" >> ${_barCnf}
    fi

    _VALKEY_MAXMEM_FORCE_TEST=$(grep _VALKEY_MAXMEM_FORCE ${_barCnf} 2>&1)
    if [[ ! "${_VALKEY_MAXMEM_FORCE_TEST}" =~ "_VALKEY_MAXMEM_FORCE" ]]; then
      echo "_VALKEY_MAXMEM_FORCE=\"${_VALKEY_MAXMEM_FORCE}\"" >> ${_barCnf}
    fi

    _SOLR_HEAP_FORCE_TEST=$(grep _SOLR_HEAP_FORCE ${_barCnf} 2>&1)
    if [[ ! "${_SOLR_HEAP_FORCE_TEST}" =~ "_SOLR_HEAP_FORCE" ]]; then
      echo "_SOLR_HEAP_FORCE=\"${_SOLR_HEAP_FORCE}\"" >> ${_barCnf}
    fi

    _sql_malloc_seed

    _USE_SQLPROBE_TEST=$(grep _USE_SQLPROBE ${_barCnf} 2>&1)
    if [[ ! "${_USE_SQLPROBE_TEST}" =~ "_USE_SQLPROBE" ]]; then
      echo "_USE_SQLPROBE=${_USE_SQLPROBE}" >> ${_barCnf}
    fi

    _USE_BATCH_GUARD_TEST=$(grep _USE_BATCH_GUARD ${_barCnf} 2>&1)
    if [[ ! "${_USE_BATCH_GUARD_TEST}" =~ "_USE_BATCH_GUARD" ]]; then
      echo "_USE_BATCH_GUARD=${_USE_BATCH_GUARD}" >> ${_barCnf}
    fi

    _USE_TASK_GUARD_TEST=$(grep _USE_TASK_GUARD ${_barCnf} 2>&1)
    if [[ ! "${_USE_TASK_GUARD_TEST}" =~ "_USE_TASK_GUARD" ]]; then
      echo "_USE_TASK_GUARD=${_USE_TASK_GUARD}" >> ${_barCnf}
    fi

    _USE_CRON_GUARD_TEST=$(grep _USE_CRON_GUARD ${_barCnf} 2>&1)
    if [[ ! "${_USE_CRON_GUARD_TEST}" =~ "_USE_CRON_GUARD" ]]; then
      echo "_USE_CRON_GUARD=${_USE_CRON_GUARD}" >> ${_barCnf}
    fi

    _USE_CONTAINER_GUARD_TEST=$(grep _USE_CONTAINER_GUARD ${_barCnf} 2>&1)
    if [[ ! "${_USE_CONTAINER_GUARD_TEST}" =~ "_USE_CONTAINER_GUARD" ]]; then
      echo "_USE_CONTAINER_GUARD=${_USE_CONTAINER_GUARD}" >> ${_barCnf}
    fi

    _USE_APPARMOR_GUARD_TEST=$(grep _USE_APPARMOR_GUARD ${_barCnf} 2>&1)
    if [[ ! "${_USE_APPARMOR_GUARD_TEST}" =~ "_USE_APPARMOR_GUARD" ]]; then
      echo "_USE_APPARMOR_GUARD=${_USE_APPARMOR_GUARD:-YES}" >> ${_barCnf}
    fi

    # Whatever _apparmor_resolve reads as the setting counts as its line, an
    # exported or indented one too: a second line, empty, would win over it.
    # Always the empty value: only an operator writes another one here. The file
    # is read again for this, since a line written after this run began counts.
    if ! ( _aaResolved=""
      _apparmor_resolve
      [ "${_aaLine}" = "YES" ] || [ "${_aaAsked}" = "undecided" ] ); then
      echo "_APPARMOR_MODE=" >> ${_barCnf}
    fi

    _XDR9000_TEST=$(grep _XDR9000 ${_barCnf} 2>&1)
    if [[ ! "${_XDR9000_TEST}" =~ "_XDR9000" ]]; then
      echo "_XDR9000=${_XDR9000}" >> ${_barCnf}
    fi

    _VALKEY_LISTEN_MODE_TEST=$(grep _VALKEY_LISTEN_MODE ${_barCnf} 2>&1)
    if [[ ! "${_VALKEY_LISTEN_MODE_TEST}" =~ "_VALKEY_LISTEN_MODE" ]]; then
      echo "_VALKEY_LISTEN_MODE=${_VALKEY_LISTEN_MODE}" >> ${_barCnf}
    fi

    _VALKEY_MAJOR_RELEASE_TEST=$(grep _VALKEY_MAJOR_RELEASE ${_barCnf} 2>&1)
    if [[ ! "${_VALKEY_MAJOR_RELEASE_TEST}" =~ "_VALKEY_MAJOR_RELEASE" ]]; then
      echo "_VALKEY_MAJOR_RELEASE=${_VALKEY_MAJOR_RELEASE}" >> ${_barCnf}
    fi

    _REDIS_LISTEN_MODE_TEST=$(grep _REDIS_LISTEN_MODE ${_barCnf} 2>&1)
    if [[ ! "${_REDIS_LISTEN_MODE_TEST}" =~ "_REDIS_LISTEN_MODE" ]]; then
      echo "_REDIS_LISTEN_MODE=${_REDIS_LISTEN_MODE}" >> ${_barCnf}
    fi

    _REDIS_MAJOR_RELEASE_TEST=$(grep _REDIS_MAJOR_RELEASE ${_barCnf} 2>&1)
    if [[ ! "${_REDIS_MAJOR_RELEASE_TEST}" =~ "_REDIS_MAJOR_RELEASE" ]]; then
      echo "_REDIS_MAJOR_RELEASE=${_REDIS_MAJOR_RELEASE}" >> ${_barCnf}
    fi

    _NGINX_HEADERS_TEST=$(grep _NGINX_HEADERS ${_barCnf} 2>&1)
    if [[ ! "${_NGINX_HEADERS_TEST}" =~ "_NGINX_HEADERS" ]]; then
      echo "_NGINX_HEADERS=${_NGINX_HEADERS}" >> ${_barCnf}
    fi

    _NGINX_LDAP_TEST=$(grep _NGINX_LDAP ${_barCnf} 2>&1)
    if [[ ! "${_NGINX_LDAP_TEST}" =~ "_NGINX_LDAP" ]]; then
      echo "_NGINX_LDAP=${_NGINX_LDAP}" >> ${_barCnf}
    fi

    _NGINX_NAXSI_TEST=$(grep _NGINX_NAXSI ${_barCnf} 2>&1)
    if [[ ! "${_NGINX_NAXSI_TEST}" =~ "_NGINX_NAXSI" ]]; then
      echo "_NGINX_NAXSI=${_NGINX_NAXSI}" >> ${_barCnf}
    fi

    _NGINX_SPDY_TEST=$(grep _NGINX_SPDY ${_barCnf} 2>&1)
    if [[ ! "${_NGINX_SPDY_TEST}" =~ "_NGINX_SPDY" ]]; then
      echo "_NGINX_SPDY=${_NGINX_SPDY}" >> ${_barCnf}
    fi

    _NGINX_KTLS_TEST=$(grep _NGINX_KTLS ${_barCnf} 2>&1)
    if [[ ! "${_NGINX_KTLS_TEST}" =~ "_NGINX_KTLS" ]]; then
      echo "_NGINX_KTLS=${_NGINX_KTLS}" >> ${_barCnf}
    fi

    _NGINX_QUIC_BPF_TEST=$(grep _NGINX_QUIC_BPF ${_barCnf} 2>&1)
    if [[ ! "${_NGINX_QUIC_BPF_TEST}" =~ "_NGINX_QUIC_BPF" ]]; then
      echo "_NGINX_QUIC_BPF=${_NGINX_QUIC_BPF}" >> ${_barCnf}
    fi

    _NGINX_FORWARD_SECRECY_TEST=$(grep _NGINX_FORWARD_SECRECY ${_barCnf} 2>&1)
    if [[ ! "${_NGINX_FORWARD_SECRECY_TEST}" =~ "_NGINX_FORWARD_SECRECY" ]]; then
      echo "_NGINX_FORWARD_SECRECY=${_NGINX_FORWARD_SECRECY}" >> ${_barCnf}
    fi

    _PHP_IONCUBE_TEST=$(grep _PHP_IONCUBE ${_barCnf} 2>&1)
    if [[ ! "${_PHP_IONCUBE_TEST}" =~ "_PHP_IONCUBE" ]]; then
      echo "_PHP_IONCUBE=${_PHP_IONCUBE}" >> ${_barCnf}
    fi

    _PHP_MONGODB_TEST=$(grep _PHP_MONGODB ${_barCnf} 2>&1)
    if [[ ! "${_PHP_MONGODB_TEST}" =~ "_PHP_MONGODB" ]]; then
      echo "_PHP_MONGODB=${_PHP_MONGODB}" >> ${_barCnf}
    fi

    _PERMISSIONS_FIX_TEST=$(grep _PERMISSIONS_FIX ${_barCnf} 2>&1)
    if [[ ! "${_PERMISSIONS_FIX_TEST}" =~ "_PERMISSIONS_FIX" ]]; then
      echo "_PERMISSIONS_FIX=${_PERMISSIONS_FIX}" >> ${_barCnf}
    fi

    _MODULES_FIX_TEST=$(grep _MODULES_FIX ${_barCnf} 2>&1)
    if [[ ! "${_MODULES_FIX_TEST}" =~ "_MODULES_FIX" ]]; then
      echo "_MODULES_FIX=${_MODULES_FIX}" >> ${_barCnf}
    fi

    _MODULES_SKIP_TEST=$(grep _MODULES_SKIP ${_barCnf} 2>&1)
    if [[ ! "${_MODULES_SKIP_TEST}" =~ "_MODULES_SKIP" ]]; then
      echo "_MODULES_SKIP=\"${_MODULES_SKIP}\"" >> ${_barCnf}
    fi

    # Persisted only when it resolved YES (the Daedalus default at the top of
    # this function): appending the NO default here would freeze it into the
    # cnf of every pre-Daedalus box, where it would read as an operator
    # opt-out after a later major OS upgrade to Daedalus.
    _USE_PREBUILT_PKGS_TEST=$(grep _USE_PREBUILT_PKGS ${_barCnf} 2>&1)
    if [[ ! "${_USE_PREBUILT_PKGS_TEST}" =~ "_USE_PREBUILT_PKGS" ]] \
      && [ "${_USE_PREBUILT_PKGS}" = "YES" ]; then
      echo "_USE_PREBUILT_PKGS=${_USE_PREBUILT_PKGS}" >> ${_barCnf}
    fi

    _SSH_ARMOUR_TEST=$(grep _SSH_ARMOUR ${_barCnf} 2>&1)
    if [[ ! "${_SSH_ARMOUR_TEST}" =~ "_SSH_ARMOUR" ]]; then
      echo "_SSH_ARMOUR=${_SSH_ARMOUR}" >> ${_barCnf}
    fi

    _RESERVED_RAM_TEST=$(grep _RESERVED_RAM ${_barCnf} 2>&1)
    if [[ ! "${_RESERVED_RAM_TEST}" =~ "_RESERVED_RAM" ]]; then
      echo "_RESERVED_RAM=${_RESERVED_RAM}" >> ${_barCnf}
    fi

    _STRICT_BIN_PERMISSIONS_TEST=$(grep _STRICT_BIN_PERMISSIONS ${_barCnf} 2>&1)
    if [[ ! "${_STRICT_BIN_PERMISSIONS_TEST}" =~ "_STRICT_BIN_PERMISSIONS" ]]; then
      echo "_STRICT_BIN_PERMISSIONS=${_STRICT_BIN_PERMISSIONS}" >> ${_barCnf}
    fi

    _DB_SERIES_TEST=$(grep _DB_SERIES ${_barCnf} 2>&1)
    if [[ ! "${_DB_SERIES_TEST}" =~ "_DB_SERIES" ]]; then
      echo "_DB_SERIES=${_DB_SERIES}" >> ${_barCnf}
    fi

    _LOCAL_DEVUAN_MIRROR_TEST=$(grep _LOCAL_DEVUAN_MIRROR ${_barCnf} 2>&1)
    if [[ ! "${_LOCAL_DEVUAN_MIRROR_TEST}" =~ "_LOCAL_DEVUAN_MIRROR" ]]; then
      echo "_LOCAL_DEVUAN_MIRROR=${_LOCAL_DEVUAN_MIRROR}" >> ${_barCnf}
    fi

    _AUTOSYMLINK_NIGHTLY_TEST=$(grep _AUTOSYMLINK_NIGHTLY ${_barCnf} 2>&1)
    if [[ ! "${_AUTOSYMLINK_NIGHTLY_TEST}" =~ "_AUTOSYMLINK_NIGHTLY" ]]; then
      echo "_AUTOSYMLINK_NIGHTLY=${_AUTOSYMLINK_NIGHTLY}" >> ${_barCnf}
    fi

    _ORPHAN_FILES_REPORT_TEST=$(grep _ORPHAN_FILES_REPORT ${_barCnf} 2>&1)
    if [[ ! "${_ORPHAN_FILES_REPORT_TEST}" =~ "_ORPHAN_FILES_REPORT" ]]; then
      echo "_ORPHAN_FILES_REPORT=${_ORPHAN_FILES_REPORT}" >> ${_barCnf}
    fi

    _NIGHT_PARALLEL_TEST=$(grep _NIGHT_PARALLEL ${_barCnf} 2>&1)
    if [[ ! "${_NIGHT_PARALLEL_TEST}" =~ "_NIGHT_PARALLEL" ]]; then
      echo "_NIGHT_PARALLEL=${_NIGHT_PARALLEL}" >> ${_barCnf}
    fi

    _NIGHT_MAX_PARALLEL_TEST=$(grep _NIGHT_MAX_PARALLEL ${_barCnf} 2>&1)
    if [[ ! "${_NIGHT_MAX_PARALLEL_TEST}" =~ "_NIGHT_MAX_PARALLEL" ]]; then
      echo "_NIGHT_MAX_PARALLEL=${_NIGHT_MAX_PARALLEL}" >> ${_barCnf}
    fi

    _NIGHT_ACCOUNT_MAX_TEST=$(grep _NIGHT_ACCOUNT_MAX ${_barCnf} 2>&1)
    if [[ ! "${_NIGHT_ACCOUNT_MAX_TEST}" =~ "_NIGHT_ACCOUNT_MAX" ]]; then
      echo "_NIGHT_ACCOUNT_MAX=${_NIGHT_ACCOUNT_MAX}" >> ${_barCnf}
    fi

    _CLEAR_BOOST_TEST=$(grep _CLEAR_BOOST ${_barCnf} 2>&1)
    if [[ ! "${_CLEAR_BOOST_TEST}" =~ "_CLEAR_BOOST" ]]; then
      echo "_CLEAR_BOOST=${_CLEAR_BOOST}" >> ${_barCnf}
    fi

    _LE_CLIENT_NOTIFY_TEST=$(grep _LE_CLIENT_NOTIFY ${_barCnf} 2>&1)
    if [[ ! "${_LE_CLIENT_NOTIFY_TEST}" =~ "_LE_CLIENT_NOTIFY" ]]; then
      echo "_LE_CLIENT_NOTIFY=${_LE_CLIENT_NOTIFY}" >> ${_barCnf}
    fi

    _GHOST_CLIENT_NOTIFY_TEST=$(grep _GHOST_CLIENT_NOTIFY ${_barCnf} 2>&1)
    if [[ ! "${_GHOST_CLIENT_NOTIFY_TEST}" =~ "_GHOST_CLIENT_NOTIFY" ]]; then
      echo "_GHOST_CLIENT_NOTIFY=${_GHOST_CLIENT_NOTIFY}" >> ${_barCnf}
    fi

    _UPGRADE_DIGEST_TEST=$(grep _UPGRADE_DIGEST ${_barCnf} 2>&1)
    if [[ ! "${_UPGRADE_DIGEST_TEST}" =~ "_UPGRADE_DIGEST" ]]; then
      echo "_UPGRADE_DIGEST=${_UPGRADE_DIGEST}" >> ${_barCnf}
    fi

    _UPGRADE_CLIENT_NOTIFY_TEST=$(grep _UPGRADE_CLIENT_NOTIFY ${_barCnf} 2>&1)
    if [[ ! "${_UPGRADE_CLIENT_NOTIFY_TEST}" =~ "_UPGRADE_CLIENT_NOTIFY" ]]; then
      echo "_UPGRADE_CLIENT_NOTIFY=${_UPGRADE_CLIENT_NOTIFY}" >> ${_barCnf}
    fi

    _SHARED_CODEBASES_CLEANUP_TEST=$(grep _SHARED_CODEBASES_CLEANUP ${_barCnf} 2>&1)
    if [[ ! "${_SHARED_CODEBASES_CLEANUP_TEST}" =~ "_SHARED_CODEBASES_CLEANUP" ]]; then
      echo "_SHARED_CODEBASES_CLEANUP=${_SHARED_CODEBASES_CLEANUP}" >> ${_barCnf}
    fi

    _GHOST_CODEBASES_CLEANUP_TEST=$(grep _GHOST_CODEBASES_CLEANUP ${_barCnf} 2>&1)
    if [[ ! "${_GHOST_CODEBASES_CLEANUP_TEST}" =~ "_GHOST_CODEBASES_CLEANUP" ]]; then
      echo "_GHOST_CODEBASES_CLEANUP=${_GHOST_CODEBASES_CLEANUP}" >> ${_barCnf}
    fi

    _GHOST_PLATFORMS_CLEANUP_TEST=$(grep _GHOST_PLATFORMS_CLEANUP ${_barCnf} 2>&1)
    if [[ ! "${_GHOST_PLATFORMS_CLEANUP_TEST}" =~ "_GHOST_PLATFORMS_CLEANUP" ]]; then
      echo "_GHOST_PLATFORMS_CLEANUP=${_GHOST_PLATFORMS_CLEANUP}" >> ${_barCnf}
    fi

    _GHOST_VHOSTS_CLEANUP_TEST=$(grep _GHOST_VHOSTS_CLEANUP ${_barCnf} 2>&1)
    if [[ ! "${_GHOST_VHOSTS_CLEANUP_TEST}" =~ "_GHOST_VHOSTS_CLEANUP" ]]; then
      echo "_GHOST_VHOSTS_CLEANUP=${_GHOST_VHOSTS_CLEANUP}" >> ${_barCnf}
    fi

    _GHOST_SITES_CLEANUP_TEST=$(grep _GHOST_SITES_CLEANUP ${_barCnf} 2>&1)
    if [[ ! "${_GHOST_SITES_CLEANUP_TEST}" =~ "_GHOST_SITES_CLEANUP" ]]; then
      echo "_GHOST_SITES_CLEANUP=${_GHOST_SITES_CLEANUP}" >> ${_barCnf}
    fi

    _XTRIM_MIN_DAYS_TEST=$(grep _XTRIM_MIN_DAYS ${_barCnf} 2>&1)
    if [[ ! "${_XTRIM_MIN_DAYS_TEST}" =~ "_XTRIM_MIN_DAYS" ]]; then
      echo "_XTRIM_MIN_DAYS=${_XTRIM_MIN_DAYS}" >> ${_barCnf}
    fi

    _MIGRATION_PROXY_CERT_WARN_DAYS_TEST=$(grep _MIGRATION_PROXY_CERT_WARN_DAYS ${_barCnf} 2>&1)
    if [[ ! "${_MIGRATION_PROXY_CERT_WARN_DAYS_TEST}" =~ "_MIGRATION_PROXY_CERT_WARN_DAYS" ]]; then
      echo "_MIGRATION_PROXY_CERT_WARN_DAYS=${_MIGRATION_PROXY_CERT_WARN_DAYS}" >> ${_barCnf}
    fi

    _GHOST_SITE_FILES_CLEANUP_TEST=$(grep _GHOST_SITE_FILES_CLEANUP ${_barCnf} 2>&1)
    if [[ ! "${_GHOST_SITE_FILES_CLEANUP_TEST}" =~ "_GHOST_SITE_FILES_CLEANUP" ]]; then
      echo "_GHOST_SITE_FILES_CLEANUP=${_GHOST_SITE_FILES_CLEANUP}" >> ${_barCnf}
    fi

    _GHOST_ALIASES_CLEANUP_TEST=$(grep _GHOST_ALIASES_CLEANUP ${_barCnf} 2>&1)
    if [[ ! "${_GHOST_ALIASES_CLEANUP_TEST}" =~ "_GHOST_ALIASES_CLEANUP" ]]; then
      echo "_GHOST_ALIASES_CLEANUP=${_GHOST_ALIASES_CLEANUP}" >> ${_barCnf}
    fi

    sleep 1
    ### Force HTTP/2 or SPDY plus PFS on supported systems
    sed -i "s/^_NGINX_SPDY=.*/_NGINX_SPDY=YES/g"                 ${_barCnf}
    wait
    sed -i "s/^_NGINX_FORWARD.*/_NGINX_FORWARD_SECRECY=YES/g"    ${_barCnf}
    wait
    ### Retired: ImageMagick is distro-packages-only now (since 2026-07-15)
    sed -i "/^_MAGICK_FROM_SOURCES=/d"                           ${_barCnf}
    wait
    ### Retired: OpenSSH is an always-on component now (since 2026-07-14)
    sed -i "/^_SSH_FROM_SOURCES=/d"                              ${_barCnf}
    wait
    ### Retired: every PHP-FPM pool keeps one disable_functions list (since 2026-10-12)
    sed -i "/^_PHP_FPM_DENY=/d"                                  ${_barCnf}
    wait
    sed -i "s/^_AUTOPILOT=.*/_AUTOPILOT=YES/g"                   ${_barCnf}
    wait
    ### Retired: every server downloads the signed archives (since 2026-12-10)
    sed -i "/^_DL_MODE=/d;/^_FORCE_GIT_MIRROR=/d"              ${_barCnf}
    wait
    sed -i "s/^_STRICT_BIN_.*/_STRICT_BIN_PERMISSIONS=YES/g"     ${_barCnf}
    wait
    sed -i "s/^_STRONG_PASS.*/_STRONG_PASSWORDS=YES/g"           ${_barCnf}
    wait
    sed -i "s/^_PERMISSIONS_.*/_PERMISSIONS_FIX=YES/g"           ${_barCnf}
    wait
    ### Heal value-less lines appended before these options had settings
    ### defaults; YES/NO/number options must display their effective value.
    ### Exact-empty match only, so operator-set values are never touched.
    sed -i "s/^_NGINX_KTLS=$/_NGINX_KTLS=YES/g"                  ${_barCnf}
    wait
    sed -i "s/^_NGINX_QUIC_BPF=$/_NGINX_QUIC_BPF=YES/g"          ${_barCnf}
    wait
    sed -i "s/^_NIGHT_MAX_PARALLEL=$/_NIGHT_MAX_PARALLEL=AUTO/g" ${_barCnf}
    wait
    sed -i "s/^_NGINX_DOS_DIV_INC_NR=\"\"$/_NGINX_DOS_DIV_INC_NR=\"40\"/g" ${_barCnf}
    wait
    sed -i "s/^_NGINX_DOS_DIV_INC_NR=$/_NGINX_DOS_DIV_INC_NR=\"40\"/g"     ${_barCnf}
    wait
    sed -i "s/^_NGINX_DOS_INC_MIN=\"\"$/_NGINX_DOS_INC_MIN=\"3\"/g" ${_barCnf}
    wait
    sed -i "s/^_NGINX_DOS_INC_MIN=$/_NGINX_DOS_INC_MIN=\"3\"/g"     ${_barCnf}
    wait
    sed -i "/^_DL_MODE=/d;/^_FORCE_GIT_MIRROR=/d" /root/.*.octopus.cnf &> /dev/null
    wait
    sed -i "s/^_STRONG_PASS.*/_STRONG_PASSWORDS=YES/g" /root/.*.octopus.cnf &> /dev/null
    wait
    sed -i "s/^_VALKEY_LISTEN_.*/_VALKEY_LISTEN_MODE=SOCKET/g"   ${_barCnf}
    wait
    sed -i "s/^_REDIS_LISTEN_.*/_REDIS_LISTEN_MODE=SOCKET/g"     ${_barCnf}
    wait
    if [ "${_OS_CODE}" = "stretch" ] || [ "${_OS_CODE}" = "jessie" ]; then
      if [ -x "/opt/php74/bin/php" ]; then
        _fCli=7.4
      elif [ -x "/opt/php73/bin/php" ]; then
        _fCli=7.3
      elif [ -x "/opt/php72/bin/php" ]; then
        _fCli=7.2
      elif [ -x "/opt/php71/bin/php" ]; then
        _fCli=7.1
      elif [ -x "/opt/php70/bin/php" ]; then
        _fCli=7.0
      elif [ -x "/opt/php56/bin/php" ]; then
        _fCli=5.6
      fi
    else
      _fCli=8.4
    fi
    if [ -z "${_PHP_SINGLE_INSTALL}" ]; then
      sed -i "s/^_PHP_CLI_VERSION=5.6/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=5.6/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_CLI_VERSION=7.0/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=7.0/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_CLI_VERSION=7.1/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=7.1/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_CLI_VERSION=7.2/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=7.2/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_CLI_VERSION=7.3/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=7.3/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_CLI_VERSION=7.4/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=7.4/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_CLI_VERSION=8.0/_PHP_CLI_VERSION=${_fCli}/g"    ${_barCnf}
      wait
      sed -i "s/^_PHP_FPM_VERSION=8.0/_PHP_FPM_VERSION=${_fCli}/g"    ${_barCnf}
      wait
    fi

    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ]; then
      sed -i 's~^_MY_EMAIL=.*~_MY_EMAIL="notify@omega8.cc"~'          ${_barCnf}
      wait
    fi

    sed -i "/^$/d" ${_barCnf}
    wait
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      echo " "
      # this listing goes into the pass report, which is mailed
      while read line; do
        case "${line}" in
          _SMTP_RELAY_PASS=|_SMTP_RELAY_PASS=\"\"|_SMTP_RELAY_PASS=\'\') echo "$line" ;;
          *_SMTP_RELAY_PASS*) echo "_SMTP_RELAY_PASS=***" ;;
          *) echo "$line" ;;
        esac
      done < ${_barCnf}
      echo " "
    fi
    if [ -e "${_barCnf}" ]; then
      source ${_barCnf}
    fi
    _instgrp_web_arm_seed
    _nginx_link_guard_seed
    _db_broker_arm_seed
    _boa_sign_mode_seed
    _hm_cli_floor_publish

    _ffList="/var/log/boa/devaun-fast-mirrors-list.txt"
    _BROKEN_FF=$(grep "devuan/merged" ${_ffList} 2>&1)
    if [ ! -e "${_ffList}" ] || [[ ! "${_BROKEN_FF}" =~ "devuan/merged" ]]; then
      _ffDevuan="$(which ffdevuan)"
      if [ -x "${_ffDevuan}" ]; then
        bash ${_ffDevuan} &> /dev/null
        wait
      fi
    fi

    if [ -z "${_LOCAL_DEVUAN_MIRROR}" ] \
      || [ "${_LOCAL_DEVUAN_MIRROR}" = "deb.devuan.org" ] \
      || [ "${_LOCAL_DEVUAN_MIRROR}" = "https://mirrors.dotsrc.org/devuan" ] \
      || [[ ! "${_LOCAL_DEVUAN_MIRROR}" =~ "http" ]]; then
      _DVN_MRR="$(_find_fast_devuan_mirror)"
	  if [ -n "${_DVN_MRR}" ]; then
	    _devM="${_DVN_MRR}"
	  else
	    _devM="http://deb.devuan.org/merged"
	  fi
	  _LOCAL_DEVUAN_MIRROR="${_devM}"
      sed -i "s|^_LOCAL_DEV.*|_LOCAL_DEVUAN_MIRROR=${_devM}|"    ${_barCnf}
      wait
    fi

    if [ -z "${_LOCAL_DEBIAN_MIRROR}" ]; then
      _debM="deb.debian.org"
      _LOCAL_DEBIAN_MIRROR="${_debM}"
      sed -i "s|^_LOCAL_DEB.*|_LOCAL_DEBIAN_MIRROR=${_debM}|"    ${_barCnf}
      wait
    fi

    if [ "${_DB_SERVER}" = "Percona" ]; then
      if [ "${_DB_SERIES}" = "5.7" ]; then
        _DBS_VRN="${_PERCONA_5_7_VRN}"
      elif [ "${_DB_SERIES}" = "8.0" ]; then
        _DBS_VRN="${_PERCONA_8_0_VRN}"
      elif [ "${_DB_SERIES}" = "8.4" ]; then
        _DBS_VRN="${_PERCONA_8_4_VRN}"
      else
        _DB_SERIES=5.7
        _DBS_VRN="${_PERCONA_5_7_VRN}"
      fi
    else
      _DB_SERVER=Percona
      _DB_SERIES=5.7
      _DBS_VRN="${_PERCONA_5_7_VRN}"
      if [ -e "${_barCnf}" ]; then
        sed -i "s/^_DB_SERIES=.*/_DB_SERIES=5.7/g" ${_barCnf}
        wait
        sed -i "s/^_DB_SERVER=.*/_DB_SERVER=Percona/g" ${_barCnf}
        wait
      fi
    fi

    if [ "${_OS_CODE}" = "excalibur" ]; then
      _DB_SERVER=Percona
      _DB_SERIES=8.4
      _DBS_VRN="${_PERCONA_8_4_VRN}"
      if [ -e "${_barCnf}" ]; then
        sed -i "s/^_DB_SERIES=.*/_DB_SERIES=8.4/g" ${_barCnf}
        wait
        sed -i "s/^_DB_SERVER=.*/_DB_SERVER=Percona/g" ${_barCnf}
        wait
      fi
    fi

    _sql_series_never_downgrade
    _sql_xmass_binlog_expiry_rename
    _sql_removed_setting_holds_series
    _sql_short_room_holds_series
    _sql_mirror_rebuild_holds_series

    if [[ "${_MY_EMAIL}" =~ "omega8.cc" ]]; then
      _if_hosted_sys
      if [ "${_hostedSys}" != "YES" ]; then
        _msg "EXIT: The omega8.cc email domain in _MY_EMAIL is reserved for"
        _msg "EXIT: systems hosted by Omega8.cc -- please use your own address"
        _msg "EXIT: Bye (2)"
        _clean_pid_exit _barracuda_cnf_b
      fi
    fi

    ### Make sure that _PHP_SINGLE_INSTALL takes precedence
    if [ ! -z "${_PHP_SINGLE_INSTALL}" ]; then
      if [ "${_PHP_SINGLE_INSTALL}" = "8.6" ] \
        || [ "${_PHP_SINGLE_INSTALL}" = "8.5" ] \
        || [ "${_PHP_SINGLE_INSTALL}" = "8.4" ] \
        || [ "${_PHP_SINGLE_INSTALL}" = "8.3" ]; then
        _PHP_MULTI_INSTALL=${_PHP_SINGLE_INSTALL}
        _PHP_CLI_VERSION=${_PHP_SINGLE_INSTALL}
        _PHP_FPM_VERSION=${_PHP_SINGLE_INSTALL}
        sed -i "s/^_PHP_MULTI_INSTALL=.*/_PHP_MULTI_INSTALL=${_PHP_SINGLE_INSTALL}/g" ${_barCnf}
        wait
        sed -i "s/^_PHP_CLI_VERSION=.*/_PHP_CLI_VERSION=${_PHP_SINGLE_INSTALL}/g"     ${_barCnf}
        wait
        sed -i "s/^_PHP_FPM_VERSION=.*/_PHP_FPM_VERSION=${_PHP_SINGLE_INSTALL}/g"     ${_barCnf}
        wait
        sed -i "s/^_PHP_CLI_VERSION=.*/_PHP_CLI_VERSION=${_PHP_SINGLE_INSTALL}/g" /root/.*.octopus.cnf &> /dev/null
        wait
        sed -i "s/^_PHP_FPM_VERSION=.*/_PHP_FPM_VERSION=${_PHP_SINGLE_INSTALL}/g" /root/.*.octopus.cnf &> /dev/null
        wait
        if [ -d "/data/u" ] && [ -e "/data/conf/global.inc" ]; then
          ### each account's own directories: written inside the real
          ### directory, never through a link or into a FIFO put there
          for _Ctrl in /data/disk/*/log; do
            _acct_put_in "${_Ctrl}" fpm.txt "${_PHP_SINGLE_INSTALL}"
            _acct_put_in "${_Ctrl}" cli.txt "${_PHP_SINGLE_INSTALL}"
            ### _msg "INFO: Forced PHP ${_PHP_SINGLE_INSTALL} in ${_Ctrl}"
          done
          ### never into a control folder another account made
          _acct_ctrl_judge_all
          for _Ctrl in /data/disk/*/static/control; do
            _ctrlUsr="${_Ctrl#/data/disk/}"
            _ctrlUsr="${_ctrlUsr%%/*}"
            _acct_ctrl_own_seen "${_ctrlUsr}" || continue
            _ctrlOwn="${_ctrlUsr}.ftp:$(_acct_group "${_ctrlUsr}")"
            _acct_in_real_dir "${_Ctrl}" _acct_pin_here fpm.info \
              "${_PHP_SINGLE_INSTALL}" "${_ctrlOwn}"
            _acct_in_real_dir "${_Ctrl}" _acct_pin_here cli.info \
              "${_PHP_SINGLE_INSTALL}" "${_ctrlOwn}"
            ### _msg "INFO: Forced PHP ${_PHP_SINGLE_INSTALL} in ${_Ctrl}"
          done
          ### oN owns its ~/.drush: the stamps go inside the real
          ### directory, never in one a link put there leads to
          for _Ctrl in /data/disk/*/.drush; do
            _acct_in_real_dir "${_Ctrl}" _php_ctrl_stamps_rm_here
            ### _msg "INFO: Forced PHP ${_PHP_SINGLE_INSTALL} in ${_Ctrl}"
          done
        fi
      fi
    fi

    if [ "${_STATUS}" = "INIT" ]; then
      if _prompt_yes_no "Do you want to proceed with the install?" ; then
        true
      else
        echo "Installation aborted by you"
        _clean_pid_exit _barracuda_cnf_c
      fi
    else
      echo " "
      if _prompt_yes_no "Do you want to proceed with the upgrade?" ; then
        true
      else
        echo "Upgrade aborted by you"
        _clean_pid_exit _barracuda_cnf_d
      fi
    fi
  fi
}

#
# Install MyTop.
_mytop_install() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _mytop_install"
  fi

  if [ -e "/usr/bin/mytop" ]; then
    if dpkg-query -W -f='${Status}' mytop 2>/dev/null | grep -q "install ok installed"; then
      _mrun "apt-get remove mytop -y --purge --auto-remove -qq"
    fi
    rm -f /usr/bin/mytop
  fi

  if [ "${_DB_SERVER}" = "Percona" ]; then
    if [ "${_DB_SERIES}" = "5.7" ]; then
      for _PKG in libperconaserverclient20 libperconaserverclient20-dev; do
        if ! _pkg_installed "${_PKG}"; then
          _mrun "${_INSTAPP} ${_PKG}"
          _myTopReinstall=YES
        fi
      done
    elif [ "${_DB_SERIES}" = "8.0" ]; then
      for _PKG in libperconaserverclient21 libperconaserverclient21-dev; do
        if ! _pkg_installed "${_PKG}"; then
          _mrun "${_INSTAPP} ${_PKG}"
          _myTopReinstall=YES
        fi
      done
    else
      for _PKG in libperconaserverclient24 libperconaserverclient24-dev percona-telemetry-agent; do
        if ! _pkg_installed "${_PKG}"; then
          _mrun "${_INSTAPP} ${_PKG}"
          _myTopReinstall=YES
        fi
      done
    fi
  fi
  ldconfig 2> /dev/null

  _myTopRebuild=NO
  if [ "${_myTopReinstall}" = "YES" ]; then
    _myTopRebuild=YES
  fi

  if [ -e "/usr/bin/mysql" ]; then
    if [ ! -e "/usr/local/bin/mytop" ] || [ "${_myTopRebuild}" = "YES" ]; then
      _msg "INFO: Building MyTop from sources..."
      _check_mysql_version
      _apt_clean_update
      for _PKG in libperl-dev cpanminus; do
        if ! _pkg_installed "${_PKG}"; then
          _mrun "${_INSTAPP} ${_PKG}"
        fi
      done
      if [ "${_DB_V}" != "5.7" ] || [ "${_SQL_UPGRADE}" = "YES" ]; then
        _mrun "cpanm DBD::mysql --force"
        _mrun "cpanm DBI --force"
        _mrun "cpanm Term::ReadKey --force"
      else
        _mrun "cpanm DBD::mysql@4.050 --force"
        _mrun "cpanm Term::ReadKey --force"
      fi
      cd /var/opt
      rm -rf mytop*
      _get_dev_src "mytop-1.6.tar.gz"
      cd /var/opt/mytop-1.6
      _mrun "perl Makefile.PL"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
    fi
  fi
}

#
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

#
# Fix grub in needed.
_fix_grub_pc_install_devices() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_grub_pc_install_devices"
  fi

  local _GRUB_PKG _CURRENT_DEV _BOOT_SOURCE _DISK_DEV
  _GRUB_PKG="grub-pc"

  if ! dpkg -l "${_GRUB_PKG}" 2>/dev/null | grep -qE '^(ii|iF|iU)'; then
    _msg "INFO: ${_GRUB_PKG} not installed, skipping grub fix"
    return 0
  fi

  _CURRENT_DEV=$(echo "get grub-pc/install_devices" \
    | debconf-communicate 2>/dev/null \
    | awk '{print $2}')

  if [ -z "${_CURRENT_DEV}" ]; then
    _msg "WARN: grub-pc/install_devices is empty, remediating"
  elif [ "${_CURRENT_DEV}" = "/multiselect" ]; then
    _msg "WARN: grub-pc/install_devices='/multiselect' debconf artifact, remediating"
  elif [ ! -b "${_CURRENT_DEV}" ]; then
    _msg "WARN: grub-pc/install_devices='${_CURRENT_DEV}' not a block device, remediating"
  else
    _msg "INFO: grub-pc/install_devices='${_CURRENT_DEV}' looks valid, skipping"
    return 0
  fi

  _BOOT_SOURCE=$(findmnt -n -o SOURCE /boot 2>/dev/null)
  if [ -z "${_BOOT_SOURCE}" ]; then
    _BOOT_SOURCE=$(findmnt -n -o SOURCE / 2>/dev/null)
  fi
  if [ -z "${_BOOT_SOURCE}" ]; then
    _msg "ALRT! grub-pc fix failed: cannot determine boot source device"
    return 1
  fi

  if echo "${_BOOT_SOURCE}" | grep -qE '(nvme|mmcblk)'; then
    _DISK_DEV=$(echo "${_BOOT_SOURCE}" | sed 's/p[0-9]\+$//')
  else
    _DISK_DEV=$(echo "${_BOOT_SOURCE}" | sed 's/[0-9]\+$//')
  fi

  if [ ! -b "${_DISK_DEV}" ]; then
    _msg "ALRT! grub-pc fix failed: '${_DISK_DEV}' not a block device (source: '${_BOOT_SOURCE}')"
    return 1
  fi

  _msg "INFO: fixing grub-pc install_devices to ${_DISK_DEV}"

  echo "grub-pc grub-pc/install_devices                string ${_DISK_DEV}" \
    | debconf-set-selections
  echo "grub-pc grub-pc/install_devices_disks_changed  string ${_DISK_DEV}" \
    | debconf-set-selections

  if ! _mrun "dpkg --configure ${_GRUB_PKG}" &> /dev/null; then
    _msg "ALRT! grub-pc fix failed: dpkg --configure ${_GRUB_PKG} on ${_DISK_DEV}"
    return 1
  fi

  _msg "INFO: ${_GRUB_PKG} reconfigured successfully on ${_DISK_DEV}"
}

#
# Run aptitude full-upgrade.
_run_aptitude_full_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _run_aptitude_full_upgrade"
  fi
  _msg "INFO: Running aptitude full-upgrade..."
  for _PKG in libperconaserverclient22 libperconaserverclient22-dev; do
    if _pkg_installed "${_PKG}"; then
      _mrun "apt-get remove ${_PKG} -y --purge -qq"
      [ -e "/usr/local/bin/mytop" ] && rm -f /usr/local/bin/mytop
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "PCKG: ${_PKG} removed as requested."
      fi
    fi
  done
  ###
  ### Make sure that percona-release package is locked in apt early.
  if [ ! -e "/etc/apt/preferences.d/percona-release" ]; then
    echo -e 'Package: percona-release\nPin: release *\nPin-Priority: -1' > /etc/apt/preferences.d/percona-release
    _apt_clean_update
  fi
  ###
  _PERC_GET_DPKG=$(dpkg --get-selections | grep percona-release | grep 'hold$' 2>&1)
  if [[ ! "${_PERC_GET_DPKG}" =~ "hold" ]]; then
    aptitude hold percona-release &> /dev/null
    echo "percona-release hold" | dpkg --set-selections &> /dev/null
    _apt_clean_update
  fi
  # Check for percona-release and remove conditionally
  if dpkg-query -W -f='${Status}' percona-release 2>/dev/null | grep -q "install ok installed"; then
    _mrun "apt-get remove percona-release -y -qq"
  fi
  _apt_clean_update
  if [ -e "/var/aegir/.drush/hm.alias.drushrc.php" ]; then
    _DPKG_CNF="confold"
  else
    _DPKG_CNF="confnew"
  fi
  _UPGRADE_HELD="${_INSTALL_NRML} --only-upgrade --allow-change-held-packages"
  _IF_KEY_HOLD="$(apt-mark showhold | xargs -r apt list --upgradable -a 2>&1)"
  if [[ "${_IF_KEY_HOLD}" =~ "openssl/" ]] \
    || [[ "${_IF_KEY_HOLD}" =~ "curl/" ]]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Upgrade normally held openssl and curl packages"
    fi
    _mrun "${_UPGRADE_HELD} openssl libcurl4 curl"
  fi
  if [[ "${_IF_KEY_HOLD}" =~ "openssh" ]]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Upgrade normally held openssh packages"
    fi
    _mrun "${_UPGRADE_HELD} ssh openssh-client openssh-server openssh-sftp-server"
  fi
  _mrun "apt-get --fix-broken install -y"
  _fix_grub_pc_install_devices
  _mrun "dpkg --configure --force-all -a"
  _mrun "aptitude -f -y -q \
    --allow-untrusted \
    -o Dpkg::Options::=--force-confmiss \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-${_DPKG_CNF} full-upgrade"
}

#
# Install latest Git.
_do_install_latest_git() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _do_install_latest_git"
  fi
  if [ "${_GIT_INSTALL}" = "YES" ]; then
    _msg "INFO: Building Git ${_GIT_VRN} from sources..."
    _msg "WAIT: This may take a while, please wait..."
    if [ ! -x "/usr/local/bin/git" ]; then
      _apt_clean_update
      _mrun "apt-get install libcurl4 -y ${_aptAllow}"
      _mrun "apt-get install libcurl4-openssl-dev -y ${_aptAllow}"
      _mrun "apt-get install libcurl4-gnutls-dev -y ${_aptAllow}"
      if dpkg-query -W -f='${Status}' git-core 2>/dev/null | grep -q "install ok installed"; then
        _mrun "apt-get remove git-core -y --purge --auto-remove"
      fi
      if dpkg-query -W -f='${Status}' git 2>/dev/null | grep -q "install ok installed"; then
        _mrun "apt-get remove git -y --purge --auto-remove"
      fi
    fi
    mkdir -p /var/opt
    rm -rf /var/opt/git*
    cd /var/opt
    _get_dev_src "git-${_GIT_VRN}.tar.gz"
    cd /var/opt/git-${_GIT_VRN}
    _mrun "make clean"
    _mrun "make configure"
    _mrun "bash ./configure --without-tcltk"
    if [ "${_OS_CODE}" = "excalibur" ]; then
      # Neutralize any injected value, then set a valid compat that matches 3.4.x
      _mrun "make CFLAGS+=' -UOPENSSL_API_COMPAT -DOPENSSL_API_COMPAT=0x30400000L' daemon.o V=1"
      _mrun "make CFLAGS+=' -UOPENSSL_API_COMPAT -DOPENSSL_API_COMPAT=0x30400000L' all -j $(nproc)"
      _mrun "make CFLAGS+=' -UOPENSSL_API_COMPAT -DOPENSSL_API_COMPAT=0x30400000L' install"
    else
      _mrun "make all -j $(nproc)"
      _mrun "make install"
    fi
    ldconfig 2> /dev/null
    if [ -x "/usr/local/bin/git" ]; then
      if [ -e "/usr/bin/git" ] && [ ! -L "/usr/bin/git" ]; then
        mv -f /usr/bin/git /usr/bin/git-old
      fi
      ln -sfn /usr/local/bin/git /usr/bin/git
    fi
    cd /var/opt
    touch ${_pthLog}/git-${_GIT_VRN}-${_xSrl}-${_X_VERSION}-${_NOW}.log
    echo "git hold" | dpkg --set-selections &> /dev/null
    echo "git-core hold" | dpkg --set-selections &> /dev/null
    echo "git-man hold" | dpkg --set-selections &> /dev/null
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Git ${_GIT_V} already installed from sources ${_GIT_VRN}, OK"
    fi
  fi
}

#
# Check if latest Git should be installed.
_if_install_git_src() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_git_src"
  fi
  _GIT_INSTALL=NO
  _GIT_V=$(git --version 2>&1 \
    | cut -d" " -f3 \
    | awk '{ print $1}' 2>&1)
  if [ ! -z "${_GIT_V}" ]; then
    if [ "${_GIT_V}" != "${_GIT_VRN}" ]; then
      _GIT_INSTALL=YES
    fi
  fi
  if [ "${_OS_CODE}" = "excalibur" ]; then
    _DB_SERVER=Percona
  else
    _DB_SERVER=Percona
  fi
  if [ "$(boa info | grep -c ${_DB_SERVER})" -lt 3 ] || [ ! -e "/usr/sbin/csf" ]; then
    _GIT_INSTALL=NO
  fi
  if [ "${_GIT_INSTALL}" = "YES" ] \
    || [ "${_GIT_FORCE_REINSTALL}" = "YES" ]; then
    _do_install_latest_git
  fi
}

#
# Check apt-get updates.
_check_apt_updates() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_apt_updates"
  fi
  for _Update in `/usr/bin/apt-get -q -y \
    -s dist-upgrade | grep ^Inst | cut -d\  -f2 | sort`; do
    case "${_Update}" in
      *libcurl*)    _UP_PHP=YES ;;
      *libmysql*)   _UP_SQL=YES ;;
      *libssl*)     _UP_PHP=YES ;;
      *linux-*)     _UP_LNX=YES ;;
      *newrelic*)   _UP_NRC=YES ;;
      *openjdk*)    _UP_JDK=YES ;;
      *openssl*)    _UP_PHP=YES ;;
      *proxysql*)   _UP_PXC=YES ;;
      *)  ;;
    esac
  done
}

#
# Install newer ICU from sources.
#
# Resolve the ICU version to build/expect. _ICU_FORCE_VRN (from .barracuda.cnf)
# overrides the per-OS default. Result is left in _ICU_TARGET_VRN (dashed form).
# The case below must stay byte-identical to the installer dispatcher and to
# _check_php_icu_version so "installed", "expected" and "what intl builds
# against" can never disagree.
_resolve_icu_target() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _resolve_icu_target"
  fi
  if [ -n "${_ICU_FORCE_VRN}" ]; then
    _ICU_TARGET_VRN="${_ICU_FORCE_VRN}"
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: ICU pinned to ${_ICU_TARGET_VRN} via .barracuda.cnf"
    fi
    return 0
  fi
  case "${_OS_CODE}" in
    excalibur|daedalus|trixie|bookworm)
      _ICU_TARGET_VRN="${_ICU_NEWER_VRN}"
      ;;
    chimaera|beowulf|bullseye|buster|stretch)
      _ICU_TARGET_VRN="${_ICU_MODERN_VRN}"
      ;;
    *)
      _ICU_TARGET_VRN="${_ICU_LEGACY_VRN}"
      ;;
  esac
}

#
# The ICU version PHP builds compile against: configure finds it through the
# icu-uc.pc the last ICU install left in /usr/local, which ICU writes after
# every library, and the headers it points at must carry the same version.
# Empty when they disagree (an install that stopped part way) or are missing.
# A version dir under /usr/local/lib/icu, and so 'current', proves nothing on
# its own: an earlier install leaves its dir behind.
_installed_icu_vrn() {
  local _hdr
  local _pc
  _hdr=$(sed -n 's/^#define U_ICU_VERSION "\([0-9.]*\)".*/\1/p' \
    /usr/local/include/unicode/uvernum.h 2> /dev/null | head -n 1)
  _pc=$(sed -n 's/^Version: *\([0-9.]*\).*/\1/p' \
    /usr/local/lib/pkgconfig/icu-uc.pc 2> /dev/null | head -n 1)
  if [ -n "${_hdr}" ] && [ "${_hdr}" = "${_pc}" ]; then
    echo "${_hdr}"
  fi
}

#
# Install ICU (modern/newer tiers) from sources. Version comes from
# _resolve_icu_target via _ICU_TARGET_VRN, so _ICU_FORCE_VRN can pin it. Jessie
# keeps its own installer (different tarball/source layout).
_install_icu() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _install_icu"
  fi
  ###--------------------###
  if [ -e "/usr/lib/x86_64-linux-gnu/.old_icu" ]; then
    rm -rf /var/backups/.old_icu
    mv -f /usr/lib/x86_64-linux-gnu/.old_icu /var/backups/.old_icu
  fi
  if [ -e "/usr/lib/x86_64-linux-gnu/.legacy_icu" ]; then
    rm -rf /var/backups/.legacy_icu
    mv -f /usr/lib/x86_64-linux-gnu/.legacy_icu /var/backups/.legacy_icu
  fi
  _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
  _resolve_icu_target
  if [ -e "${_pthLog}" ]; then
    _pthIcuLog="${_pthLog}/icu-update-${_ICU_TARGET_VRN}-for-${_OS_CODE}.log"
    _pthIcuLcy="${_pthLog}/icu-update-${_ICU_TARGET_VRN}.log"
  else
    _pthIcuLog="/root/.icu-update-${_ICU_TARGET_VRN}-for-${_OS_CODE}.log"
    _pthIcuLcy="/root/.icu-update-${_ICU_TARGET_VRN}.log"
  fi
  if [ "${_OS_CODE}" = "excalibur" ] \
    && [ -e "${_pthIcuLcy}" ] \
    && [ ! -e "${_pthIcuLog}" ]; then
    touch ${_pthIcuLog}
  fi
  if [ "${_OS_CODE}" = "daedalus" ] \
    && [ -e "${_pthIcuLcy}" ] \
    && [ ! -e "${_pthIcuLog}" ]; then
    touch ${_pthIcuLog}
  fi
  if [ -e "${_pthIcuLog}" ]; then
    chattr -i ${_pthIcuLog}
  fi
  if [ -e "${_pthIcuLcy}" ]; then
    chattr -i ${_pthIcuLcy}
  fi
  # _ICU_DOT is the dotted dir form of the resolved target. The guard (re)builds
  # ICU when 'current' is missing, the per-version marker is missing, or 'current'
  # does not resolve to the target. The last check makes the box self-correct in
  # BOTH directions: applying a pin (76 -> 73) and retiring it (73 -> OS default
  # 76). Old per-version markers are never removed, so without this check an
  # unpinned box whose 'current' still points at the dropped pin would loop on
  # expected-vs-installed. Intentionally NOT gated on _ICU_FORCE_VRN: within
  # _install_icu the target is always the modern/newer tier a correctly built box
  # already resolves to, so a never-pinned box never sees a spurious rebuild
  # (a relative 'current' symlink canonicalises via readlink -f to the same path).
  # The installed headers carrying another version also (re)builds it: that is
  # what PHP compiles against, and only a real install changes them.
  _ICU_DOT="${_ICU_TARGET_VRN/[_-]/.}"
  if [ ! -e "/usr/local/lib/icu/current" ] \
    || [ ! -e "${_pthIcuLog}" ] \
    || [ "$(readlink -f /usr/local/lib/icu/current 2>/dev/null)" \
      != "/usr/local/lib/icu/${_ICU_DOT}" ] \
    || [ "$(_installed_icu_vrn)" != "${_ICU_DOT}" ]; then
    _msg "INFO: Installing ICU libs version ${_ICU_TARGET_VRN}..."
    _msg "WAIT: This may take a while, please wait..."
    # Prebuilt package path (_USE_PREBUILT_PKGS): replaces only the compile;
    # the per-version marker and 'current' symlink logic below run unchanged.
    # A pinned _ICU_FORCE_VRN self-corrects by construction: only the default
    # target versions are ever published, so an exotic pin 404s and falls
    # through to the source build.
    _ICU_DEB_INSTALLED=NO
    if [ "${_USE_PREBUILT_PKGS}" = "YES" ]; then
      if _install_boa_deb "boa-icu" "${_ICU_TARGET_VRN}"; then
        if [ -d "/usr/local/lib/icu/${_ICU_DOT}" ] \
          && [ "$(_installed_icu_vrn)" = "${_ICU_DOT}" ]; then
          _ICU_DEB_INSTALLED=YES
          _msg "INFO: ICU ${_ICU_TARGET_VRN} installed from prebuilt package"
        else
          dpkg --purge boa-icu &> /dev/null
          _msg "NOTE: Prebuilt boa-icu failed health check; building from sources"
        fi
      fi
    fi
    if [ "${_ICU_DEB_INSTALLED}" = "NO" ]; then
      if [ ! -e "/var/opt/icu-release-${_ICU_TARGET_VRN}/icu4c/source" ]; then
        cd /var/opt
        rm -rf icu*
        _get_dev_src "icu-release-${_ICU_TARGET_VRN}.tar.gz"
      fi
      cd /var/opt/icu-release-${_ICU_TARGET_VRN}/icu4c/source
      _mrun "bash ./configure --prefix=/usr/local"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
    fi
    ldconfig 2> /dev/null
    # Only a real install moves the marker and the 'current' symlink (existence-
    # checked to gate installs/rebuilds) to the target, so installed == resolved
    # target even when pinned to a version other than the OS default. A failed
    # download or build leaves both as they were, so the next pass tries again
    # and no PHP is rebuilt for an ICU that is not there (_check_php_rebuild);
    # the target's dir alone can be a leftover of an earlier install.
    _ICU_HDR_VRN="$(_installed_icu_vrn)"
    if [ "${_ICU_HDR_VRN}" = "${_ICU_DOT}" ]; then
      touch ${_pthIcuLog}
      if [ -d "/usr/local/lib/icu/${_ICU_DOT}" ]; then
        ln -sfn "/usr/local/lib/icu/${_ICU_DOT}" /usr/local/lib/icu/current
      fi
    else
      _msg "ALRT: ICU ${_ICU_TARGET_VRN} did not install (installed: ${_ICU_HDR_VRN:-none or partial}); PHP keeps its builds, the next pass tries again"
    fi
    _X86_64_TEST=$(uname -m)
    if [ "${_X86_64_TEST}" = "x86_64" ]; then
      if [ -e "/usr/local/lib/icu" ]; then
        if [ -d "/usr/lib/x86_64-linux-gnu/icu" ]; then
          rm -rf /var/backups/pre_icu
          mv -f /usr/lib/x86_64-linux-gnu/icu /var/backups/pre_icu
        fi
        if [ ! -L "/usr/lib/x86_64-linux-gnu/icu" ]; then
          ln -sfn /usr/local/lib/icu /usr/lib/x86_64-linux-gnu/icu
        fi
      fi
    fi
  fi
}

#
# Install ICU from sources for Jessie.
_install_icu_jessie() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _install_icu_jessie"
  fi
  ###--------------------###
  _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
  if [ -e "${_pthLog}" ]; then
    _pthIcuLog="${_pthLog}/icu-update-${_ICU_LEGACY_VRN}-for-${_OS_CODE}.log"
    _pthIcuLcy="${_pthLog}/icu-update-${_ICU_LEGACY_VRN}.log"
  else
    _pthIcuLog="/root/.icu-update-${_ICU_LEGACY_VRN}-for-${_OS_CODE}.log"
    _pthIcuLcy="/root/.icu-update-${_ICU_LEGACY_VRN}.log"
  fi
  if [ "${_OS_CODE}" = "excalibur" ] \
    && [ -e "${_pthIcuLcy}" ] \
    && [ ! -e "${_pthIcuLog}" ]; then
    touch ${_pthIcuLog}
  fi
  if [ "${_OS_CODE}" = "daedalus" ] \
    && [ -e "${_pthIcuLcy}" ] \
    && [ ! -e "${_pthIcuLog}" ]; then
    touch ${_pthIcuLog}
  fi
  if [ -e "${_pthIcuLog}" ]; then
    chattr -i ${_pthIcuLog}
  fi
  if [ -e "${_pthIcuLcy}" ]; then
    chattr -i ${_pthIcuLcy}
  fi
  if [ ! -e "/usr/local/lib/icu/current" ] \
    || [ ! -e "${_pthIcuLog}" ]; then
    _msg "INFO: Installing ICU libs version ${_ICU_LEGACY_VRN}..."
    _msg "WAIT: This may take a while, please wait..."
    if [ ! -e "/var/opt/icu/source" ]; then
      cd /var/opt
      rm -rf icu*
      _get_dev_src "icu4c-${_ICU_LEGACY_VRN}-src.tgz"
    fi
    cd /var/opt/icu/source/
    _mrun "bash ./configure --prefix=/usr/local"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ -e "/usr/local/lib/icu" ]; then
      touch ${_pthIcuLog}
    fi
    _X86_64_TEST=$(uname -m)
    if [ "${_X86_64_TEST}" = "x86_64" ]; then
      if [ -e "/usr/local/lib/icu" ]; then
        if [ -d "/usr/lib/x86_64-linux-gnu/icu" ]; then
          rm -rf /var/backups/pre_icu
          mv -f /usr/lib/x86_64-linux-gnu/icu /var/backups/pre_icu
        fi
        if [ ! -L "/usr/lib/x86_64-linux-gnu/icu" ]; then
          ln -sfn /usr/local/lib/icu /usr/lib/x86_64-linux-gnu/icu
        fi
      fi
    fi
  fi
}

#
# Install PHP deps.
_php_install_deps() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_install_deps"
  fi
  ###--------------------###
  _apt_clean_update

  for _PKG in cmake lbzip2 zstd libavif-dev libgd-dev libgd3 libjpeg-dev libjpeg62 libkrb5-dev libacl1-dev; do
    if ! _pkg_installed "${_PKG}"; then
      _mrun "${_INSTAPP} ${_PKG}"
    fi
  done

  if [ ! -e "/usr/local/include/curl/curl.h" ] \
    && [ ! -e "/usr/local/include/curl/easy.h" ]; then
    if ! _pkg_installed "libcurl4-openssl-dev"; then
      for _PKG in libcurl4-openssl-dev; do
        if ! _pkg_installed "${_PKG}"; then
          _mrun "${_INSTAPP} ${_PKG}"
        fi
      done
    fi
  fi

  # libbz2-dev is asked for by every PHP configure (--with-bz2) and was only
  # ever present by way of another package's dependencies; a box without it
  # builds PHP a second time, without bz2.
  for _PKG in libbz2-dev liblzf-dev libmagickwand-dev libonig-dev libsodium-dev libwebp-dev libxpm-dev libzip-dev; do
    if ! _pkg_installed "${_PKG}"; then
      _mrun "${_INSTAPP} ${_PKG}"
    fi
  done

  # From libheif 1.17 (trixie/excalibur) the AV1 encoder is a separate plugin
  # that libheif only recommends, and recommends are never installed here:
  # without it ImageMagick, and so Imagick, reads AVIF but cannot write it.
  # Keyed to the installed libheif1 (pulled in by libmagickwand-dev above), so
  # a build with the encoder built in, or a newer one merely offered by an
  # enabled backports suite, is never touched.
  if ! _pkg_installed "libheif-plugin-aomenc" \
    && dpkg-query -W -f='${Recommends}' libheif1 2>/dev/null \
      | grep -q 'libheif-plugin-aomenc'; then
    _mrun "${_INSTAPP} libheif-plugin-aomenc"
  fi

  if [ "${_OS_CODE}" = "excalibur" ] \
    || [ "${_OS_CODE}" = "daedalus" ] \
    || [ "${_OS_CODE}" = "trixie" ] \
    || [ "${_OS_CODE}" = "bookworm" ]; then
    if [ ! -e "/root/.rebuild_src_on_auto_before_reboot.info" ]; then
      for _PKG in libldap-common libldap-dev libldap2-dev; do
        if ! _pkg_installed "${_PKG}"; then
          _mrun "${_INSTAPP} ${_PKG}"
        fi
      done
    fi
  else
    for _PKG in libldap-common libldap2-dev; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
  fi

  # Set ICU version install based on the OS version. Modern/newer tiers share
  # one installer driven by _resolve_icu_target (honours _ICU_FORCE_VRN); jessie
  # keeps its own path. The version distinction within the merged tiers is made
  # by the resolver, not here.
  case "${_OS_CODE}" in
    excalibur|daedalus|trixie|bookworm|chimaera|beowulf|bullseye|buster|stretch)
      _install_icu
      ;;
    *)
      _install_icu_jessie
      ;;
  esac
}

#
# Fix wkhtmltopdf and wkhtmltoimage symlinks.
_fix_wkhtml() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_wkhtml"
  fi
  if [ -x "/usr/local/bin/wkhtmltopdf" ] \
    && [ -L "/usr/bin/wkhtmltopdf" ]; then
    rm -f /usr/bin/wkhtmltopdf
    cp -af /usr/local/bin/wkhtmltopdf /usr/bin/wkhtmltopdf
    chgrp root /usr/bin/wkhtmltopdf &> /dev/null
    chmod 755 /usr/bin/wkhtmltopdf &> /dev/null
  fi
  if [ -x "/usr/local/bin/wkhtmltoimage" ] \
    && [ -L "/usr/bin/wkhtmltoimage" ]; then
    rm -f /usr/bin/wkhtmltoimage
    cp -af /usr/local/bin/wkhtmltoimage /usr/bin/wkhtmltoimage
    chgrp root /usr/bin/wkhtmltoimage &> /dev/null
    chmod 755 /usr/bin/wkhtmltoimage &> /dev/null
  fi
  if [ -x "/usr/local/bin/wkhtmltopdf" ] \
    && [ ! -e "/usr/bin/wkhtmltopdf" ]; then
    cp -af /usr/local/bin/wkhtmltopdf /usr/bin/wkhtmltopdf
    chgrp root /usr/bin/wkhtmltopdf &> /dev/null
    chmod 755 /usr/bin/wkhtmltopdf &> /dev/null
  fi
  if [ -x "/usr/local/bin/wkhtmltoimage" ] \
    && [ ! -e "/usr/bin/wkhtmltoimage" ]; then
    cp -af /usr/local/bin/wkhtmltoimage /usr/bin/wkhtmltoimage
    chgrp root /usr/bin/wkhtmltoimage &> /dev/null
    chmod 755 /usr/bin/wkhtmltoimage &> /dev/null
  fi
  if [ ! -x "/usr/local/bin/wkhtmltopdf" ] \
    && [ -x "/usr/bin/wkhtmltopdf" ]; then
    rm -f /usr/local/bin/wkhtmltopdf
    cp -af /usr/bin/wkhtmltopdf /usr/local/bin/wkhtmltopdf
    chgrp root /usr/local/bin/wkhtmltopdf &> /dev/null
    chmod 755 /usr/local/bin/wkhtmltopdf &> /dev/null
  fi
  if [ ! -x "/usr/local/bin/wkhtmltoimage" ] \
    && [ -x "/usr/bin/wkhtmltoimage" ]; then
    rm -f /usr/local/bin/wkhtmltoimage
    cp -af /usr/bin/wkhtmltoimage /usr/local/bin/wkhtmltoimage
    chgrp root /usr/local/bin/wkhtmltoimage &> /dev/null
    chmod 755 /usr/local/bin/wkhtmltoimage &> /dev/null
  fi
}

#
# Install wkhtmltopdf and wkhtmltoimage.
_if_install_wkhtmltox() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_wkhtmltox"
  fi
  ###--------------------###
  _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
  _isWkhtmltox="$(which wkhtmltopdf)"
  if [ -z "${_isWkhtmltox}" ] \
    || [ ! -e "${_isWkhtmltox}" ] \
    || [ ! -x "/usr/local/bin/wkhtmltopdf" ] \
    || [ ! -x "/usr/local/bin/wkhtmltoimage" ] \
    || [ ! -f "/usr/bin/wkhtmltopdf" ] \
    || [ ! -f "/usr/bin/wkhtmltoimage" ] \
    || [ -L "/usr/bin/wkhtmltopdf" ] \
    || [ -L "/usr/bin/wkhtmltoimage" ] \
    || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Installing the packages wkhtmltopdf needs from ${_OS_CODE}..."
    fi
    _apt_clean_update
    # The bundled build below is the only source on every system. The distro
    # wkhtmltopdf package is not installed: the bundled package conflicts
    # with it and replaces it, so it only ever left its dependency chain
    # behind, and with recommends on that chain brought polkitd, elogind
    # and its PAM module (see _if_heal_logind_leak). trixie and excalibur
    # no longer ship it at all.
    for _PKG in gdebi-core xfonts-75dpi xfonts-base fonts-thai-tlwg; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
  fi
  _WOX_ITD=$(wkhtmltopdf --version 2>&1 \
    | tr -d "\n" \
    | cut -d" " -f2 \
    | awk '{ print $1}')
  if [ "${_OS_CODE}" = "jessie" ]; then
    _WOX_ITD=$(wkhtmltopdf --version 2>&1)
  fi
  if [ "${_DEBUG_MODE}" = "YES" ] && [ -n "${_WOX_ITD}" ] && command -v wkhtmltopdf > /dev/null 2>&1; then
    _msg "INFO: Installed wkhtmltopdf version ${_WOX_ITD}"
  fi

  if [ "${_OS_CODE}" = "excalibur" ] \
    || [ "${_OS_CODE}" = "trixie" ] \
    || [ "${_OS_CODE}" = "daedalus" ] \
    || [ "${_OS_CODE}" = "chimaera" ] \
    || [ "${_OS_CODE}" = "bookworm" ] \
    || [ "${_OS_CODE}" = "bullseye" ]; then
    _WKHTMLTOX_VRN="0.12.6.1-3"
    _WKHTMLTOPDF_VRN="0.12.6.1"
  elif [ "${_OS_CODE}" = "jessie" ]; then
    _WKHTMLTOX_VRN="0.12.5-1"
    _WKHTMLTOPDF_VRN="0.12.5"
  else
    _WKHTMLTOX_VRN="0.12.6-1"
    _WKHTMLTOPDF_VRN="0.12.6"
  fi

  if [ "${_OS_CODE}" = "beowulf" ]; then
    _WKHTML_SYS_RV="buster"
  elif [ "${_OS_CODE}" = "chimaera" ]; then
    _WKHTML_SYS_RV="bullseye"
  elif [ "${_OS_CODE}" = "daedalus" ]; then
    _WKHTML_SYS_RV="bookworm"
  elif [ "${_OS_CODE}" = "excalibur" ] || [ "${_OS_CODE}" = "trixie" ]; then
    ### No trixie build exists upstream; like its Devuan twin it takes bookworm's.
    _WKHTML_SYS_RV="bookworm"
  else
    _WKHTML_SYS_RV="${_OS_CODE}"
  fi

  if [ "${_WOX_ITD}" != "${_WKHTMLTOPDF_VRN}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Installing wkhtmltox tools v.${_WKHTMLTOX_VRN}.${_WKHTML_SYS_RV}..."
    fi
    mkdir -p /var/opt/
    cd /var/opt/
    rm -rf /var/opt/wkhtmltox*
    for _PKG in xfonts-75dpi xfonts-base; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
    _get_dev_src "wkhtmltox_${_WKHTMLTOX_VRN}.${_WKHTML_SYS_RV}_amd64.deb.gz" 2> /dev/null
    _mrun "gdebi -n /var/opt/wkhtmltox_${_WKHTMLTOX_VRN}.${_WKHTML_SYS_RV}_amd64.deb"
    _mrun "apt-get install -f -y"
    if [ -x "/usr/local/bin/wkhtmltoimage" ] \
      && [ -x "/usr/local/bin/wkhtmltopdf" ]; then
      touch ${_pthLog}/wkhtmltox-${_WKHTMLTOX_VRN}-fix.log
      _msg "INFO: The wkhtmltox tools v.${_WKHTMLTOX_VRN} installation complete"
    fi
    cd /var/opt
  fi
  # Also when the bundled build is current: a missing /usr/bin copy, which
  # sites point at, is what sends a pass here, and with no distro package
  # reinstalled the copy has to come from /usr/local/bin.
  _fix_wkhtml
  # No distro package stands in when the bundled one could not be fetched or
  # installed, so say it; the next pass tries again.
  if [ ! -x "/usr/local/bin/wkhtmltopdf" ] && [ ! -x "/usr/bin/wkhtmltopdf" ]; then
    _msg "ALRT: wkhtmltopdf is missing: the bundled wkhtmltox ${_WKHTMLTOX_VRN} package could not be installed"
  fi
}

#
# Install chromium.
_if_install_chromium() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_chromium"
  fi
  ###--------------------###
  _isChromium="$(which chromium)"
  if [ -z "${_isChromium}" ] \
    || [ ! -e "${_isChromium}" ] \
    || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Installing chromium from ${_OS_CODE} packages..."
    fi
    _apt_clean_update
    for _PKG in chromium fontconfig fonts-dejavu fonts-liberation fonts-noto-core fonts-noto-extra xfonts-75dpi xfonts-base; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
  fi
  # The wrapper sources /etc/chromium.d: a web request has no writable home, and
  # the sandbox needs the user namespaces sysctl.conf refuses to accounts
  for _chrD in boa-web-tmp boa-sandbox; do
    if [ -d "/etc/chromium.d" ] && [ -e "${_bldPth}/aegir/conf/var/chromium.d.${_chrD}" ]; then
      install -o root -g root -m 644 "${_bldPth}/aegir/conf/var/chromium.d.${_chrD}" "/etc/chromium.d/${_chrD}"
    fi
  done
  _CHR_ITD=$(chromium --version 2>&1 \
    | tr -d "\n" \
    | cut -d" " -f2 \
    | awk '{ print $1}')
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Installed chromium ${_CHR_ITD}"
  fi
}

#
# Clean Drush 11.
_clean_drush_eleven() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _clean_drush_eleven"
  fi
  rm -f /usr/bin/drush11*
  ln -sfn /opt/tools/drush/11/drush/vendor/bin/drush /usr/bin/drush11
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Drush ${_DRUSH_ELEVEN_VRN} setup complete"
  fi
}

#
# Clean Drush 10.
_clean_drush_ten() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _clean_drush_ten"
  fi
  rm -f /usr/bin/drush10*
  rm -f /usr/local/bin/dcg
  rm -f /usr/local/bin/drush
  rm -f /usr/local/bin/php-parse
  rm -f /usr/local/bin/psysh
  rm -f /usr/local/bin/release
  rm -f /usr/local/bin/robo
  rm -f /usr/local/bin/var-dump-server
  ln -sfn /opt/tools/drush/10/drush/vendor/bin/drush /usr/bin/drush10
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Drush ${_DRUSH_TEN_VRN} setup complete"
  fi
}

#
# Set Drush permissions.
_set_drush_perm() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _set_drush_perm"
  fi
  find /opt/tools -type d -exec chmod 0755 {} \; &> /dev/null
  find /opt/tools -type f -exec chmod 0644 {} \; &> /dev/null
  chmod 755 /opt/tools/drush/*/drush/drush
  chmod 755 /opt/tools/drush/*/drush/drush.complete.sh
  chmod 755 /opt/tools/drush/*/drush/drush.launcher
  chmod 755 /opt/tools/drush/*/drush/drush.php
  chmod 755 /opt/tools/drush/*/drush/unish.sh
  chmod 755 /opt/tools/drush/*/drush/examples/drush.wrapper
  chmod 755 /opt/tools/drush/*/drush/examples/git-bisect.example.sh
  chmod 755 /opt/tools/drush/*/drush/examples/helloworld.script
  if [ -e "/opt/tools/drush/10/drush/vendor/drush/drush/drush" ]; then
    chmod 755 /opt/tools/drush/10/drush/vendor/drush/drush/drush
    chmod 755 /opt/tools/drush/10/drush/vendor/drush/drush/drush.php
  fi
  if [ -e "/opt/tools/drush/10/drush/vendor/bin/drush" ]; then
    chmod 755 /opt/tools/drush/10/drush/vendor/bin/*
  fi
  if [ -e "/opt/tools/drush/11/drush/vendor/drush/drush/drush" ]; then
    chmod 755 /opt/tools/drush/11/drush/vendor/drush/drush/drush
    chmod 755 /opt/tools/drush/11/drush/vendor/drush/drush/drush.php
  fi
  if [ -e "/opt/tools/drush/11/drush/vendor/bin/drush" ]; then
    chmod 755 /opt/tools/drush/11/drush/vendor/bin/*
  fi
  if [ -e "/opt/tools/bee/bee.php" ]; then
    chmod 755 /opt/tools/bee/bee.php
  fi
}

#
# A tool's install marker for this tree and release: rm -rf DIR/* before the
# fetch skips dotfiles, so the markers of every earlier release stayed in the
# directory. Keep only the one just written; the checks below read that one.
_tool_marker() {
  local _m
  touch "${1}/.ctrl.${_tRee}.${_xSrl}.pid"
  for _m in "${1}"/.ctrl.*.pid; do
    [ -e "${_m}" ] || continue
    [ "${_m}" = "${1}/.ctrl.${_tRee}.${_xSrl}.pid" ] || rm -f "${_m}"
  done
}

#
# Fetch a Drush tarball into a fresh folder beside the installed copy and swap
# it in only when it holds the file that runs it. Emptying the installed copy
# before the fetch left a server without that Drush, and every backend task
# failing, whenever the mirror did not have the tarball yet or the download
# failed. $1 = install dir, $2 = tarball, $3 = the file it must unpack there,
# $4 = the name for the messages. The working directory ends in the install
# dir, as the extraction into it used to leave it.
_drush_fetch_swap() {
  local _dir="${1}" _tgz="${2}" _chk="${3}" _nme="${4}"
  local _new="${1}.new" _old="${1}.old"
  # A run killed between the two renames below leaves the working copy in .old
  # and no install dir (or the empty one the caller's mkdir -p makes): put it
  # back before the leftovers go, or a failed fetch now would leave no Drush.
  if [ -f "${_old}/${_chk}" ] && [ ! -f "${_dir}/${_chk}" ]; then
    rmdir -- "${_dir}" 2> /dev/null
    if [ ! -e "${_dir}" ] && mv -- "${_old}" "${_dir}"; then
      _msg "INFO: ${_nme} put back from ${_old}, which an interrupted swap left"
    fi
  fi
  # the leftovers of a killed run; nothing else uses the names
  rm -rf -- "${_new}" "${_old}"
  if ! mkdir -m 0755 -- "${_new}" || ! cd -- "${_new}"; then
    rm -rf -- "${_new}"
    _msg "OOPS: ${_new} is not usable; ${_nme} left as it was"
    return 1
  fi
  if ! _get_dev_ext "${_tgz}" || [ ! -f "${_new}/${_chk}" ]; then
    cd -- "${_dir}" 2> /dev/null || cd /
    rm -rf -- "${_new}"
    _msg "OOPS: ${_tgz} did not install; ${_nme} left as it was"
    return 1
  fi
  cd /
  if [ -e "${_dir}" ] && ! mv -- "${_dir}" "${_old}"; then
    rm -rf -- "${_new}"
    cd -- "${_dir}" 2> /dev/null
    _msg "OOPS: ${_dir} could not be set aside; ${_nme} left as it was"
    return 1
  fi
  if ! mv -- "${_new}" "${_dir}"; then
    [ -e "${_old}" ] && mv -- "${_old}" "${_dir}"
    rm -rf -- "${_new}"
    cd -- "${_dir}" 2> /dev/null
    _msg "OOPS: ${_new} could not be moved in; ${_nme} left as it was"
    return 1
  fi
  rm -rf -- "${_old}"
  cd -- "${_dir}" || return 1
  return 0
}

#
# A tarball once unpacked at the filesystem root as /drush, when its target
# folder did not exist (found 2026-09-02), where Drush 10/11 then picked it up
# as a command-file path. Heal that leftover, only when it has the extracted
# shape and is not the install itself. $1 = install dir.
_drush_root_leftover_heal() {
  if [ -d "/drush" ] && [ ! -L "/drush" ] && [ -f "/drush/drush.php" ] && [ -f "/drush/drush.info" ] && [ -f "/drush/includes/boa_extension_filter.inc" ] \
    && [ "$(readlink -f "${1}/drush" 2> /dev/null)" != "/drush" ]; then
    rm -rf /drush
  fi
}

#
# Install or update Drush 11.
_get_drush_eleven() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _get_drush_eleven"
  fi
  mkdir -p /opt/tools/drush
  _drush_root_leftover_heal /opt/tools/drush/11
  if _drush_fetch_swap /opt/tools/drush/11 "drush-${_DRUSH_ELEVEN_VRN}.tar.gz" \
    drush/vendor/drush/drush/drush "Drush 11"; then
    _tool_marker /opt/tools/drush/11
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Drush ${_DRUSH_ELEVEN_VRN} installation complete"
    fi
  fi
}

#
# Install or update Drush 10.
_get_drush_ten() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _get_drush_ten"
  fi
  mkdir -p /opt/tools/drush
  _drush_root_leftover_heal /opt/tools/drush/10
  if _drush_fetch_swap /opt/tools/drush/10 "drush-${_DRUSH_TEN_VRN}.tar.gz" \
    drush/vendor/drush/drush/drush "Drush 10"; then
    _tool_marker /opt/tools/drush/10
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Drush ${_DRUSH_TEN_VRN} installation complete"
    fi
  fi
}

#
# Install or update Drush 8.
_get_drush_eight() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _get_drush_eight"
  fi
  mkdir -p /opt/tools/drush
  _drush_root_leftover_heal /opt/tools/drush/8
  if _drush_fetch_swap /opt/tools/drush/8 "drush-${_DRUSH_EIGHT_VRN}.tar.gz" \
    drush/drush.php "Drush 8"; then
    _tool_marker /opt/tools/drush/8
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Drush ${_DRUSH_EIGHT_VRN} installation complete"
    fi
  fi
}

#
# Install or update the native Backdrop CLI (bee), mirroring _get_drush_eight.
# Global /opt/tools/bee from the version-less mirror tarball (always the newest
# bee); gated on _BACKDROP_SUPPORT. Re-fetched when the serial bumps.
_get_bee() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _get_bee"
  fi
  [ "${_BACKDROP_SUPPORT}" = "YES" ] || return 0
  mkdir -p /opt/tools/bee
  rm -rf /opt/tools/bee/*
  if ! cd /opt/tools/bee/; then
    _msg "OOPS: /opt/tools/bee is not enterable; bee not installed"
    return 1
  fi
  _get_dev_ext "bee.tar.gz"
  ### Root extraction preserves the build-box owner from the tarball, the
  ### directory itself included: root's whatever landed, like drush (the
  ### _set_drush_perm sweep ran pre-fetch).
  chown -R root:root /opt/tools/bee
  ### The stamp must certify a landed bee only; a stamp over an empty dir
  ### hides a failed fetch from operators reading the ctrl state.
  if [ -e "/opt/tools/bee/bee.php" ]; then
    find /opt/tools/bee -type d -exec chmod 0755 {} \; &> /dev/null
    find /opt/tools/bee -type f -exec chmod 0644 {} \; &> /dev/null
    chmod 755 /opt/tools/bee/bee.php
    _tool_marker /opt/tools/bee
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: bee installation complete"
    fi
  else
    _msg "OOPS: bee download failed; Backdrop site installs will not work yet"
  fi
}

#
# Install or update CiviCRM CLI Tool phar.
_get_civicrm_cli() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _get_civicrm_cli"
  fi
  rm -rf /opt/tmp/cv.phar*
  cd /opt/tmp/
  _get_dev_ext "cv.phar.gz"
  if [ -e "/opt/tmp/cv.phar" ]; then
    cp -af cv.phar /usr/local/bin/cv.phar
    chmod 755 /usr/local/bin/cv.phar
    ln -sf /usr/local/bin/cv.phar /usr/bin/cv
    touch /opt/tools/drush/.ci.ctrl.${_tRee}.${_xSrl}.pid
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: CiviCRM CLI Tool phar installation complete"
    fi
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: CiviCRM CLI Tool phar installation failed!"
    fi
  fi
}

#
# Install or update Drush versions.
_drush_system_install_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _drush_system_install_update"
  fi
  if [ ! -e "/root/.debug-barracuda-installer.cnf" ] \
    && [ ! -e "/root/.skip-aegir-master-upgrade.cnf" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Installing supported Drush versions..."
    fi
    ###--------------------###
    if [ -e "/opt/tools/drush/launcher" ]; then
      rm -rf /opt/tools/drush/launcher
      rm -f /usr/bin/drushlr
    fi
    if [ -e "/opt/tools/drush/12" ]; then
      rm -rf /opt/tools/drush/12
      rm -f /usr/bin/drush12
    fi
    if [ -e "/opt/tools/drush/9" ]; then
      rm -rf /opt/tools/drush/9
      rm -f /usr/bin/drush9
    fi
    if [ -e "/opt/tools/drush/7" ]; then
      rm -rf /opt/tools/drush/7
      rm -f /usr/bin/drush7
    fi
    if [ -e "/opt/tools/drush/6" ]; then
      rm -rf /opt/tools/drush/6
      rm -f /usr/bin/drush6
    fi
    if [ -e "/opt/tools/drush/5" ]; then
      rm -rf /opt/tools/drush/5
      rm -f /usr/bin/drush5
    fi
    if [ -e "/opt/tools/drush/4" ]; then
      rm -rf /opt/tools/drush/4
      rm -f /usr/bin/drush4
    fi
    mkdir -p /opt/tools/drush/{8,10,11}
    chown -R root:root /opt/tools
    if [ -e "/opt/tools/drush/8" ]; then
      _DRUSH_ITD=$(drush8 --version 2>&1 \
        | tr -d "\n" \
        | cut -d" " -f8 \
        | awk '{ print $1}' 2>&1)
      if [ "${_DRUSH_ITD}" != "${_DRUSH_EIGHT_TEST_VRN}" ] \
        || [ ! -x "/opt/tools/drush/8/drush/drush.php" ] \
        || [ ! -e "/opt/tools/drush/8/.ctrl.${_tRee}.${_xSrl}.pid" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Drush ${_DRUSH_EIGHT_VRN} re-installation required"
        fi
        _get_drush_eight
      else
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Drush ${_DRUSH_EIGHT_VRN} already installed"
        fi
      fi
    fi
    if [ -e "/opt/tools/drush/10" ]; then
      _DRUSH_ITD=$(drush10 --version 2>&1 \
        | tr -d "\n" \
        | cut -d" " -f4 \
        | awk '{ print $1}' 2>&1)
      if [ "${_DRUSH_ITD}" != "${_DRUSH_TEN_VRN}" ] \
        || [ ! -x "/opt/tools/drush/10/drush/vendor/drush/drush/drush" ] \
        || [ ! -e "/opt/tools/drush/10/.ctrl.${_tRee}.${_xSrl}.pid" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Drush ${_DRUSH_TEN_VRN} re-installation required"
        fi
        _get_drush_ten
      else
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Drush ${_DRUSH_TEN_VRN} already installed"
        fi
      fi
    fi
    if [ -e "/opt/tools/drush/11" ]; then
      _DRUSH_ITD=$(drush11 --version 2>&1 \
        | tr -d "\n" \
        | cut -d" " -f4 \
        | awk '{ print $1}' 2>&1)
      if [ "${_DRUSH_ITD}" != "${_DRUSH_ELEVEN_VRN}" ] \
        || [ ! -x "/opt/tools/drush/11/drush/vendor/drush/drush/drush" ] \
        || [ ! -e "/opt/tools/drush/11/.ctrl.${_tRee}.${_xSrl}.pid" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Drush ${_DRUSH_ELEVEN_VRN} re-installation required"
        fi
        _get_drush_eleven
      else
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Drush ${_DRUSH_ELEVEN_VRN} already installed"
        fi
      fi
    fi
    _set_drush_perm
    if [ -x "/opt/tools/drush/8/drush/drush.php" ]; then
      rm -f /usr/bin/drush8
      rm -f /usr/bin/drush
      ln -sfn /opt/tools/drush/8/drush/drush.php /usr/bin/drush8
      ln -sfn /opt/tools/drush/8/drush/drush.php /usr/bin/drush
    else
      _msg "FAIL: Drush ${_DRUSH_EIGHT_VRN} installation failed!"
    fi
    if [ -x "/opt/tools/drush/10/drush/vendor/drush/drush/drush" ]; then
      _clean_drush_ten
    else
      _msg "FAIL: Drush ${_DRUSH_TEN_VRN} installation failed!"
    fi
    if [ -x "/opt/tools/drush/11/drush/vendor/drush/drush/drush" ]; then
      _clean_drush_eleven
    else
      _msg "FAIL: Drush ${_DRUSH_ELEVEN_VRN} installation failed!"
    fi
    chown -R root:root /opt/tools/drush
    if [ ! -x "/usr/local/bin/cv.phar" ] \
      || [ ! -e "/opt/tools/drush/.ci.ctrl.${_tRee}.${_xSrl}.pid" ]; then
      _get_civicrm_cli
    fi
    ###
    ### Native Backdrop CLI (bee); gated dark. The PHP-selecting wrapper is
    ### /opt/local/bin/bee (aegir/tools/bin/bee) -- canonical path like websh,
    ### no /usr/bin symlink; websh's PATH resolves bare bee to /opt/local/bin.
    ###
    if [ "${_BACKDROP_SUPPORT}" = "YES" ]; then
      mkdir -p /opt/tools/bee
      chown -R root:root /opt/tools/bee
      # Re-fetch the newest bee when it is missing or the serial has bumped
      # (bee is version-less on the mirror, so there is no version to compare).
      if [ ! -e "/opt/tools/bee/bee.php" ] \
        || [ ! -e "/opt/tools/bee/.ctrl.${_tRee}.${_xSrl}.pid" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: bee (re)installation required"
        fi
        _get_bee
      else
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: bee already installed"
        fi
      fi
      # Clean up the /usr/bin/bee symlink earlier revisions created.
      [ -L "/usr/bin/bee" ] && rm -f /usr/bin/bee
    fi
    cd /opt/tmp
  fi
}

#
# Update packages sources list.
_sources_list_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sources_list_update"
  fi
  ###--------------------###
  apt-get clean -qq 2> /dev/null
  #rm -rf /var/lib/apt/lists/*
  ###--------------------###
  ### Always (re)generate for a known OS -- do NOT gate on the file already
  ### existing. The old '[ -e "${_aptLiSys}" ]' gate turned a one-time loss
  ### into a permanent one: once the file was gone, this whole block was
  ### skipped forever, so apt stayed broken and the host could never upgrade.
  if [ "${_OS_DIST}" = "Devuan" ] || [ "${_OS_DIST}" = "Debian" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Updating packages sources list..."
    fi
    if [ ! -e "${_aptLiSys}" ]; then
      _msg "NOTE: ${_aptLiSys} is missing; generating a fresh one"
    fi
    ### Keep a validated forensic copy, but never remove the live file before
    ### the rewrite below succeeds -- a failed rewrite must not lose sources.list.
    _apt_sources_list_backup
    if [ "${_OS_DIST}" = "Devuan" ]; then
      _TEST_MIRROR="$(_find_fast_devuan_mirror)"
      if [ -n "${_FORCE_DEVUAN_MIRROR}" ]; then
        # Set by the package stage when the chosen mirror proved unusable
        # (its index lists pool files it no longer serves). Runtime only and
        # never persisted, so the next run may pick a healthy fast mirror.
        export _MIRROR="${_FORCE_DEVUAN_MIRROR}"
      elif [ -n "${_LOCAL_DEVUAN_MIRROR}" ] && [ -n "${_TEST_MIRROR}" ]; then
        if [ "${_LOCAL_DEVUAN_MIRROR}" = "${_TEST_MIRROR}" ]; then
          export _MIRROR="${_LOCAL_DEVUAN_MIRROR}"
          export _LOCAL_DEVUAN_MIRROR="${_LOCAL_DEVUAN_MIRROR}"
        else
          export _MIRROR="${_TEST_MIRROR}"
          export _LOCAL_DEVUAN_MIRROR="${_TEST_MIRROR}"
          sed -i "s|^_LOCAL_DEV.*|_LOCAL_DEVUAN_MIRROR=${_TEST_MIRROR}|" ${_barCnf}
        fi
      else
        _DVN_MRR="$(_find_fast_devuan_mirror)"
        if [ -n "${_DVN_MRR}" ]; then
          export _MIRROR="${_DVN_MRR}"
          export _LOCAL_DEVUAN_MIRROR="${_DVN_MRR}"
          sed -i "s|^_LOCAL_DEV.*|_LOCAL_DEVUAN_MIRROR=${_MIRROR}|" ${_barCnf}
        else
          export _MIRROR="http://deb.devuan.org/merged"
        fi
      fi
      # After the cnf writes above, so the archive is never persisted as the
      # preferred mirror; it is chosen per suite, and only while needed.
      _MIRROR="$(_pick_devuan_suite_mirror "${_OS_CODE}" "${_MIRROR}")"
      export _MIRROR
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: We will use ${_OS_DIST} mirror ${_MIRROR}"
      fi
      cd /var/opt
      echo "## DEVUAN MAIN REPOSITORIES" > ${_aptLiSys}
      echo "deb ${_MIRROR} ${_OS_CODE} main contrib non-free" >> ${_aptLiSys}
      echo "deb-src ${_MIRROR} ${_OS_CODE} main contrib non-free" >> ${_aptLiSys}
      echo "" >> ${_aptLiSys}
      # Decided by the mirror chosen, not the suite name: the archive serves
      # <suite>-security but no -updates for any release.
      if [ "${_MIRROR}" != "${_ARCHIVE_DEVUAN_MIRROR}" ]; then
        echo "## DEVUAN MAJOR BUG FIX UPDATES produced after the final release" >> ${_aptLiSys}
        echo "deb ${_MIRROR} ${_OS_CODE}-updates main contrib non-free" >> ${_aptLiSys}
        echo "deb-src ${_MIRROR} ${_OS_CODE}-updates main contrib non-free" >> ${_aptLiSys}
        echo "" >> ${_aptLiSys}
        if [ "${_USE_BACKPORTS}" = "YES" ]; then
          echo "## DEVUAN BACKPORTS REPOSITORY" >> ${_aptLiSys}
          echo "deb ${_MIRROR} ${_OS_CODE}-backports main contrib non-free" >> ${_aptLiSys}
          echo "deb-src ${_MIRROR} ${_OS_CODE}-backports main contrib non-free" >> ${_aptLiSys}
          echo "" >> ${_aptLiSys}
        fi
      fi
      echo "## DEVUAN SECURITY UPDATES" >> ${_aptLiSys}
      echo "deb ${_MIRROR} ${_OS_CODE}-security main contrib non-free" >> ${_aptLiSys}
      echo "deb-src ${_MIRROR} ${_OS_CODE}-security main contrib non-free" >> ${_aptLiSys}
    elif [ "${_OS_DIST}" = "Debian" ]; then
      _MIRROR_CHECK=NO
      if [ "${_OS_CODE}" = "deprecated" ]; then
        _MIRROR=archive.debian.org
      else
        if [ "${_AUTOPILOT}" = "YES" ]; then
          if [ -z "${_LOCAL_DEBIAN_MIRROR}" ]; then
            _MIRROR=deb.debian.org
          else
            _MIRROR=${_LOCAL_DEBIAN_MIRROR}
          fi
        else
          _MIRROR_CHECK=YES
        fi
      fi
      if [ "${_MIRROR_CHECK}" = "YES" ]; then
        if [ -z "${_LOCAL_DEBIAN_MIRROR}" ]; then
          _msg "INFO: Now looking for the best/fastest ${_OS_DIST} mirror"
          _msg "INFO: This may take a while, please wait..."
          _hlpPth="/opt/tmp/boa/aegir/helpers"
          _ffMirr=/opt/local/bin/ffmirror
          _ffList="${_hlpPth}/apt-list-debian.txt"
          if [ -e "${_ffMirr}" ] && [ -e "${_ffList}" ]; then
            _MIRROR=$(bash ${_ffMirr} < ${_ffList} 2>&1)
            _MIRROR=$(bash ${_ffMirr} < ${_ffList} 2>&1)
            echo " "
            _askThis="Enter your own mirror to use or press enter"
            _askThis="${_askThis} to use the fastest found mirror"
            _prompt_confirm_choice "${_askThis}" ${_MIRROR}
            echo " "
            _MIRROR=${_CONFIRMED_ANSWER}
          else
            _MIRROR=${_LOCAL_DEBIAN_MIRROR}
          fi
        else
          _MIRROR=${_LOCAL_DEBIAN_MIRROR}
        fi
        if ! command nc -w 10 -z ${_MIRROR} 80 >/dev/null 2>&1 ; then
          _msg "INFO: The mirror ${_MIRROR} doesn't respond, let's try default"
          _MIRROR=deb.debian.org
        fi
      fi
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: We will use ${_OS_DIST} mirror ${_MIRROR}"
      fi
      cd /var/opt
      ### Belt-and-suspenders with the mirror resolution above: never compose
      ### an empty Debian mirror host into the deb lines below.
      [ -n "${_MIRROR}" ] || _MIRROR=deb.debian.org
      # Resolved per suite against what the hosts serve today, so a release
      # Debian has just archived (bullseye, 2026-08-31) is written from the
      # archive instead of a dead deb.debian.org line.
      _debian_apt_sources_resolve "${_OS_CODE}" "${_MIRROR}"
      _APT_MIRROR="${_DEB_APT_MIRROR}"
      _APT_REPSRC="${_DEB_APT_REPSRC}"
      _SEC_MIRROR="${_DEB_SEC_MIRROR}"
      _SEC_REPSRC="${_DEB_SEC_REPSRC}"
      echo "## DEBIAN MAIN REPOSITORIES" > ${_aptLiSys}
      echo "deb http://${_APT_MIRROR} ${_OS_CODE} main contrib non-free" >> ${_aptLiSys}
      echo "deb-src http://${_APT_MIRROR} ${_OS_CODE} main contrib non-free" >> ${_aptLiSys}
      echo "" >> ${_aptLiSys}
      if [ -n "${_APT_REPSRC}" ]; then
        echo "## DEBIAN MAJOR BUG FIX UPDATES produced after the final release" >> ${_aptLiSys}
        echo "deb http://${_APT_MIRROR} ${_APT_REPSRC} main contrib non-free" >> ${_aptLiSys}
        echo "deb-src http://${_APT_MIRROR} ${_APT_REPSRC} main contrib non-free" >> ${_aptLiSys}
        echo "" >> ${_aptLiSys}
      fi
      if [ -n "${_SEC_MIRROR}" ]; then
        echo "## DEBIAN SECURITY UPDATES" >> ${_aptLiSys}
        echo "deb http://${_SEC_MIRROR} ${_SEC_REPSRC} main contrib non-free" | fmt -su -w 2500 >> ${_aptLiSys}
        echo "deb-src http://${_SEC_MIRROR} ${_SEC_REPSRC} main contrib non-free" | fmt -su -w 2500 >> ${_aptLiSys}
      else
        echo "## DEBIAN SECURITY UPDATES are no longer served for ${_OS_CODE}" >> ${_aptLiSys}
      fi
      if [ -n "${_DEB_BPO_SUITE}" ]; then
        echo "" >> ${_aptLiSys}
        echo "## DEBIAN BACKPORTS REPOSITORY" >> ${_aptLiSys}
        echo "deb http://${_APT_MIRROR} ${_DEB_BPO_SUITE} main contrib non-free" | fmt -su -w 2500 >> ${_aptLiSys}
        echo "deb-src http://${_APT_MIRROR} ${_DEB_BPO_SUITE} main contrib non-free" | fmt -su -w 2500 >> ${_aptLiSys}
      fi
    fi
    ### Verify the freshly written file; if generation produced a missing or
    ### unusable sources.list, enforce the canonical official-mirror version
    ### (never restore a backup, which may pin a mirror that is now dead).
    _apt_sources_list_verify_or_canonical
    mkdir -p ${_pthLog}
    touch ${_pthLog}/apt-deb-src-updates-${_xSrl}.txt
    cd /var/opt
  fi
  ###--------------------###
  _apt_clean_update
  ###--------------------###
}

#
# Install OpenSSH from sources.
_sshd_install_src() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sshd_install_src"
  fi
  if [ "${_OS_CODE}" = "jessie" ]; then
    _OPENSSH_VRN=8.3p1
  fi
  if [ "${_OS_CODE}" = "stretch" ]; then
    _OPENSSH_VRN=9.3p1
  fi
  if [ -x "/usr/local/sbin/sshd" ] \
    && [ -x "/usr/local/bin/ssh" ]; then
    if [ ! -L "/usr/sbin/sshd" ] && [ -x "/usr/sbin/sshd" ]; then
      mv -f /usr/sbin/sshd /usr/sbin/.sshd_bak
      ln -sfn /usr/local/sbin/sshd /usr/sbin/sshd
    fi
    if [ ! -L "/usr/sbin/ssh" ] && [ -x "/usr/sbin/ssh" ]; then
      mv -f /usr/sbin/ssh /usr/sbin/.ssh_bak
      ln -sfn /usr/local/sbin/ssh /usr/sbin/ssh
    fi
  fi
  _SSH_GET_DPKG=$(dpkg --get-selections | grep openssh-server | grep 'hold$' 2>&1)
  _SSH_INSTALL_REQUIRED=NO
  _SSH_ITD=$(ssh -V 2>&1 \
    | tr -d "\n" \
    | tr -d "," \
    | cut -d"_" -f2 \
    | awk '{ print $1}' 2>&1)
  if [ -e "/root/.install.modern.openssl.cnf" ] \
    && [ -x "/usr/local/ssl3/bin/openssl" ]; then
    _SSL_BINARY=/usr/local/ssl3/bin/openssl
  else
    _SSL_BINARY=/usr/local/ssl/bin/openssl
  fi
  _SSL_ITD=$(${_SSL_BINARY} version 2>&1 \
    | tr -d "\n" \
    | cut -d" " -f2 \
    | awk '{ print $1}' 2>&1)
  _SSH_SSL_ITD=$(ssh -V 2>&1 \
    | tr -d "\n" \
    | cut -d" " -f3 \
    | awk '{ print $1}' 2>&1)
  if [ -e "/usr/local/sbin/sshd" ]; then
    _SSH_IF_SELINUX=$(ldd /usr/local/sbin/sshd | grep selinux 2>&1)
  fi
  if [ -e "/usr/etc/sshd_config" ]; then
    _SSH_FORCE_REINSTALL=YES
    _OLD_SYSCONFDIR="/usr/etc"
    _SYSCONFDIR="/etc/ssh"
    _PREFIX_SSH="/usr/local"
    if [ -e "${_SYSCONFDIR}" ]; then
      cp -af ${_OLD_SYSCONFDIR}/* ${_SYSCONFDIR}/
    fi
  else
    _SYSCONFDIR="/etc/ssh"
    _PREFIX_SSH="/usr/local"
  fi
  if [[ "${_SSL_ITD}" =~ "${_OPENSSL_MODERN_VRN}" ]] \
    || [ -e "/usr/local/ssl3/lib64/libssl.so.3" ]; then
    _SSL_PATH="/usr/local/ssl3"
    _SSL_LIB_PATH="${_SSL_PATH}/lib64"
  else
    _SSL_PATH="/usr/local/ssl"
    _SSL_LIB_PATH="${_SSL_PATH}/lib"
  fi
  if [ "${_SSH_SSL_ITD}" != "${_SSL_ITD}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: OpenSSL in SSH is ${_SSH_SSL_ITD}, rebuild to ${_SSL_ITD} required"
    fi
    _SSH_INSTALL_REQUIRED=YES
  fi
  if [[ "${_SSH_IF_SELINUX}" =~ "libselinux" ]]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: SSH was built --with-selinux, rebuild required"
    fi
    _SSH_INSTALL_REQUIRED=YES
  fi
  if [ "${_SSH_FORCE_REINSTALL}" = "YES" ]; then
    _SSH_INSTALL_REQUIRED=YES
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: OpenSSH ${_SSH_ITD}, rebuild forced"
    fi
  elif [ "${_SSH_ITD}" != "${_OPENSSH_VRN}" ]; then
    _SSH_INSTALL_REQUIRED=YES
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Installed OpenSSH version ${_SSH_ITD}, upgrade required"
    fi
  fi
  if [ "${_SSH_INSTALL_REQUIRED}" = "YES" ]; then
    _msg "INFO: Building OpenSSH ${_OPENSSH_VRN} from sources..."
    _msg "WAIT: This may take a while, please wait..."
    _mrun "${_INITINS} libpam0g-dev"
    if [ ! -e "/var/lib/sshd" ]; then
      mkdir -p /var/lib/sshd
      chmod -R 700 /var/lib/sshd/
      chown -R root:sys /var/lib/sshd/
      _sys_user_add high useradd -r -U -d /var/lib/sshd/ -c "sshd privsep" -s /bin/false sshd &> /dev/null
    fi
    _PKG_CONFIG_PATH="${_SSL_LIB_PATH}/pkgconfig"
    cd /var/opt
    rm -rf openssh*
    _get_dev_src "openssh-${_OPENSSH_VRN}.tar.gz"
    cd /var/opt/openssh-${_OPENSSH_VRN}
    # Upstream's 10.7p1 archive names itself 10.7p2. The check above compares
    # what ssh -V reports with the pinned release, so such a build would be
    # made again, and sshd restarted, on every pass, and a later 10.7p2 would
    # count as installed. The build reports the release it is pinned as.
    if [ -e "version.h" ]; then
      sed -i "s/^\(#define[[:space:]]*SSH_PORTABLE[[:space:]]*\)\"p[0-9]*\"/\1\"p${_OPENSSH_VRN##*p}\"/" version.h
    fi
    _mrun "LIBS=\"-ldl -lpthread\" PKG_CONFIG_PATH=\"${_PKG_CONFIG_PATH}\" ./configure \
      --with-ssl-dir=${_SSL_PATH} \
      --with-privsep-path=/var/lib/sshd/ \
      --sysconfdir=${_SYSCONFDIR} \
      --prefix=${_PREFIX_SSH} \
      --without-openssl-header-check \
      --with-md5-passwords \
      --with-pam"
    _mrun "make -j $(nproc)"
    _mrun "make install"
    ldconfig 2> /dev/null
    _mrun "service ssh restart"
    if [[ ! "${_SSH_GET_DPKG}" =~ "hold" ]]; then
      aptitude hold openssh-server &> /dev/null
      aptitude hold openssh-client &> /dev/null
      aptitude hold ssh &> /dev/null
      aptitude hold openssh-sftp-server &> /dev/null
      echo "openssh-client hold" | dpkg --set-selections &> /dev/null
      echo "openssh-server hold" | dpkg --set-selections &> /dev/null
      echo "ssh hold" | dpkg --set-selections &> /dev/null
      echo "openssh-sftp-server hold" | dpkg --set-selections &> /dev/null
    fi
  else
    if [[ ! "${_SSH_GET_DPKG}" =~ "hold" ]]; then
      aptitude hold openssh-server &> /dev/null
      aptitude hold openssh-client &> /dev/null
      aptitude hold ssh &> /dev/null
      echo "openssh-client hold" | dpkg --set-selections &> /dev/null
      echo "openssh-server hold" | dpkg --set-selections &> /dev/null
      echo "ssh hold" | dpkg --set-selections &> /dev/null
      echo "openssh-sftp-server hold" | dpkg --set-selections &> /dev/null
    fi
  fi
  if [ -x "/usr/local/sbin/sshd" ] \
    && [ -x "/usr/local/bin/ssh" ]; then
    if [ ! -L "/usr/sbin/sshd" ] && [ -x "/usr/sbin/sshd" ]; then
      mv -f /usr/sbin/sshd /usr/sbin/.sshd_bak
      ln -sfn /usr/local/sbin/sshd /usr/sbin/sshd
    fi
    if [ ! -L "/usr/sbin/ssh" ] && [ -x "/usr/sbin/ssh" ]; then
      mv -f /usr/sbin/ssh /usr/sbin/.ssh_bak
      ln -sfn /usr/local/sbin/ssh /usr/sbin/ssh
    fi
    if [ -e "${_OLD_SYSCONFDIR}" ]; then
      cp -a ${_OLD_SYSCONFDIR} /var/backups/old_ssh_usr_etc
      rm -f ${_OLD_SYSCONFDIR}/ssh*
      rm -f ${_OLD_SYSCONFDIR}/moduli*
    fi
    _sshd_listener_restart
  fi
  _SSH_FORCE_REINSTALL=NO
}

#
# Fix symlinks for libs.
_ssl_crypto_lib_fix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _ssl_crypto_lib_fix"
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Fix for SSL libssl/libcrypto in ${_OS_DIST}/${_OS_CODE}"
  fi
  if [ -e "/root/.install.modern.openssl.cnf" ] \
    && [ -x "/usr/local/ssl3/bin/openssl" ]; then
    _SSL_BINARY=/usr/local/ssl3/bin/openssl
  else
    _SSL_BINARY=/usr/local/ssl/bin/openssl
  fi
  [ -x "${_SSL_BINARY}" ] && _SSL_ITD=$(${_SSL_BINARY} version 2>&1 | awk '{print $2}')
  if [[ "${_SSL_ITD}" =~ "${_OPENSSL_MODERN_VRN}" ]] \
    || [ -e "/usr/local/ssl3/lib64/libssl.so.3" ]; then
    _SSL_INSTALLED=MODERN
  elif [[ "${_SSL_ITD}" =~ "1.1.1" ]]; then
    _SSL_INSTALLED=EOL
  elif [[ "${_SSL_ITD}" =~ "1.0.2" ]]; then
    _SSL_INSTALLED=LEGACY
  fi
  if [ "${_SSL_INSTALLED}" = "LEGACY" ]; then
    ###
    _LIB_NOW=$(date +%y%m%d-%H%M)
    _LIB_NOW=${_LIB_NOW//[^0-9-]/}
    ###
    if [ -f "/usr/local/ssl/lib/libssl.so.1.0.0" ] \
      && [ -f "/usr/local/ssl/lib/libcrypto.so.1.0.0" ] \
      && [ -f "/usr/local/ssl/lib/libssl.a" ] \
      && [ -f "/usr/local/ssl/lib/libcrypto.a" ]; then
      ###
      _SSL_LIB_PATH="/usr/local/ssl/lib"
      _SSL_CNF_PATH="/usr/local/ssl/include/openssl"
      _GNU_LIB_PATH="/usr/lib/x86_64-linux-gnu"
      _GNU_CNF_PATH="/usr/include/x86_64-linux-gnu/openssl"
      ###
      rm -f /usr/lib/libcrypto.a
      rm -f /usr/lib/libcrypto.so
      rm -f /usr/lib/libcrypto.so.1.0.0
      rm -f /usr/lib/libssl.a
      rm -f /usr/lib/libssl.so
      rm -f /usr/lib/libssl.so.1.0.0
      rm -f ${_GNU_LIB_PATH}/libcrypto.a
      rm -f ${_GNU_LIB_PATH}/libcrypto.so
      rm -f ${_GNU_LIB_PATH}/libcrypto.so.1.0.0
      rm -f ${_GNU_LIB_PATH}/libssl.a
      rm -f ${_GNU_LIB_PATH}/libssl.so
      rm -f ${_GNU_LIB_PATH}/libssl.so.1.0.0
      ###
      #rm -f ${_GNU_LIB_PATH}/libssl3.so
      rm -f ${_SSL_LIB_PATH}/libcrypto.so.1.1*
      rm -f ${_SSL_LIB_PATH}/libssl.so.1.1*
      ###
      ln -sfn ${_SSL_LIB_PATH}/libssl.a /usr/lib/libssl.a
      ln -sfn ${_SSL_LIB_PATH}/libssl.a ${_GNU_LIB_PATH}/libssl.a
      ln -sfn ${_SSL_LIB_PATH}/libssl.so.1.0.0 /usr/lib/libssl.so
      ln -sfn ${_SSL_LIB_PATH}/libssl.so.1.0.0 /usr/lib/libssl.so.1.0.0
      ln -sfn ${_SSL_LIB_PATH}/libssl.so.1.0.0 ${_GNU_LIB_PATH}/libssl.so
      ln -sfn ${_SSL_LIB_PATH}/libssl.so.1.0.0 ${_GNU_LIB_PATH}/libssl.so.1.0.0
      ###
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.a /usr/lib/libcrypto.a
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.a ${_GNU_LIB_PATH}/libcrypto.a
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.so.1.0.0 /usr/lib/libcrypto.so
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.so.1.0.0 /usr/lib/libcrypto.so.1.0.0
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.so.1.0.0 ${_GNU_LIB_PATH}/libcrypto.so
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.so.1.0.0 ${_GNU_LIB_PATH}/libcrypto.so.1.0.0
      ###
      if [ -e "${_SSL_CNF_PATH}/opensslconf.h" ]; then
        if [ -e "${_GNU_CNF_PATH}/opensslconf.h" ]; then
          rm -f /var/backups/old-opensslconf-h*
          mv -f ${_GNU_CNF_PATH}/opensslconf.h /var/backups/old-opensslconf-h-${_LIB_NOW}
        fi
        ln -sfn ${_SSL_CNF_PATH}/opensslconf.h ${_GNU_CNF_PATH}/opensslconf.h
      fi
      ###
      if [ -e "/usr/include/openssl" ] \
        && [ -d "/usr/local/ssl/include/openssl" ]; then
        rm -rf /var/backups/old-usr-include-openssl*
        mv -f /usr/include/openssl /var/backups/old-usr-include-openssl-${_LIB_NOW}
        ln -sfn /usr/local/ssl/include/openssl /usr/include/openssl
      fi
    fi
  elif [ "${_SSL_INSTALLED}" = "EOL" ]; then
    ###
    _LIB_NOW=$(date +%y%m%d-%H%M)
    _LIB_NOW=${_LIB_NOW//[^0-9-]/}
    ###
    if [ -f "/usr/local/ssl/lib/libssl.so.1.1" ] \
      && [ -f "/usr/local/ssl/lib/libcrypto.so.1.1" ] \
      && [ -f "/usr/local/ssl/lib/libssl.a" ] \
      && [ -f "/usr/local/ssl/lib/libcrypto.a" ]; then
      ###
      _SSL_LIB_PATH="/usr/local/ssl/lib"
      _SSL_CNF_PATH="/usr/local/ssl/include/openssl"
      _GNU_LIB_PATH="/usr/lib/x86_64-linux-gnu"
      _GNU_CNF_PATH="/usr/include/x86_64-linux-gnu/openssl"
      ###
      rm -f /usr/lib/libcrypto.a
      rm -f /usr/lib/libcrypto.so
      rm -f /usr/lib/libcrypto.so.1.1
      rm -f /usr/lib/libssl.a
      rm -f /usr/lib/libssl.so
      rm -f /usr/lib/libssl.so.1.1
      rm -f ${_GNU_LIB_PATH}/libcrypto.a
      rm -f ${_GNU_LIB_PATH}/libcrypto.so
      rm -f ${_GNU_LIB_PATH}/libcrypto.so.1.1
      rm -f ${_GNU_LIB_PATH}/libssl.a
      rm -f ${_GNU_LIB_PATH}/libssl.so
      rm -f ${_GNU_LIB_PATH}/libssl.so.1.1
      ###
      #rm -f ${_GNU_LIB_PATH}/libssl3.so
      rm -f ${_SSL_LIB_PATH}/libcrypto.so.1.0.0*
      rm -f ${_SSL_LIB_PATH}/libssl.so.1.0.0*
      ###
      ln -sfn ${_SSL_LIB_PATH}/libssl.a /usr/lib/libssl.a
      ln -sfn ${_SSL_LIB_PATH}/libssl.a ${_GNU_LIB_PATH}/libssl.a
      ln -sfn ${_SSL_LIB_PATH}/libssl.so.1.1 /usr/lib/libssl.so
      ln -sfn ${_SSL_LIB_PATH}/libssl.so.1.1 /usr/lib/libssl.so.1.1
      ln -sfn ${_SSL_LIB_PATH}/libssl.so.1.1 ${_GNU_LIB_PATH}/libssl.so
      ln -sfn ${_SSL_LIB_PATH}/libssl.so.1.1 ${_GNU_LIB_PATH}/libssl.so.1.1
      ###
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.a /usr/lib/libcrypto.a
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.a ${_GNU_LIB_PATH}/libcrypto.a
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.so.1.1 /usr/lib/libcrypto.so
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.so.1.1 /usr/lib/libcrypto.so.1.1
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.so.1.1 ${_GNU_LIB_PATH}/libcrypto.so
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.so.1.1 ${_GNU_LIB_PATH}/libcrypto.so.1.1
      ###
      if [ -e "${_SSL_CNF_PATH}/opensslconf.h" ]; then
        if [ -e "${_GNU_CNF_PATH}/opensslconf.h" ]; then
          rm -f /var/backups/old-opensslconf-h*
          mv -f ${_GNU_CNF_PATH}/opensslconf.h /var/backups/old-opensslconf-h-${_LIB_NOW}
        fi
        ln -sfn ${_SSL_CNF_PATH}/opensslconf.h ${_GNU_CNF_PATH}/opensslconf.h
      fi
      ###
      if [ -e "/usr/include/openssl" ] \
        && [ -d "/usr/local/ssl/include/openssl" ]; then
        rm -rf /var/backups/old-usr-include-openssl*
        mv -f /usr/include/openssl /var/backups/old-usr-include-openssl-${_LIB_NOW}
        ln -sfn /usr/local/ssl/include/openssl /usr/include/openssl
      fi
    fi
  elif [ "${_SSL_INSTALLED}" = "MODERN" ]; then
    ###
    _LIB_NOW=$(date +%y%m%d-%H%M)
    _LIB_NOW=${_LIB_NOW//[^0-9-]/}
    ###
    if [ -f "/usr/local/ssl/lib/libssl.so.1.1" ] \
      && [ -f "/usr/local/ssl/lib/libcrypto.so.1.1" ] \
      && [ -f "/usr/local/ssl/lib/libssl.a" ] \
      && [ -f "/usr/local/ssl/lib/libcrypto.a" ]; then
      ###
      _SSL_LIB_PATH="/usr/local/ssl3/lib64"
      _SSL_CNF_PATH="/usr/local/ssl3/include/openssl"
      _GNU_LIB_PATH="/usr/lib/x86_64-linux-gnu"
      _GNU_CNF_PATH="/usr/include/x86_64-linux-gnu/openssl"
      ###
      rm -f /usr/lib/libcrypto.a
      rm -f /usr/lib/libcrypto.so
      rm -f /usr/lib/libcrypto.so.3
      rm -f /usr/lib/libssl.a
      rm -f /usr/lib/libssl.so
      rm -f /usr/lib/libssl.so.3
      rm -f ${_GNU_LIB_PATH}/libcrypto.a
      rm -f ${_GNU_LIB_PATH}/libcrypto.so
      rm -f ${_GNU_LIB_PATH}/libcrypto.so.3
      rm -f ${_GNU_LIB_PATH}/libssl.a
      rm -f ${_GNU_LIB_PATH}/libssl.so
      rm -f ${_GNU_LIB_PATH}/libssl.so.3
      ###
      ln -sfn ${_SSL_LIB_PATH}/libssl.a /usr/lib/libssl.a
      ln -sfn ${_SSL_LIB_PATH}/libssl.a ${_GNU_LIB_PATH}/libssl.a
      ln -sfn ${_SSL_LIB_PATH}/libssl.so.3 /usr/lib/libssl.so
      ln -sfn ${_SSL_LIB_PATH}/libssl.so.3 /usr/lib/libssl.so.3
      ln -sfn ${_SSL_LIB_PATH}/libssl.so.3 ${_GNU_LIB_PATH}/libssl.so
      ln -sfn ${_SSL_LIB_PATH}/libssl.so.3 ${_GNU_LIB_PATH}/libssl.so.3
      ###
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.a /usr/lib/libcrypto.a
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.a ${_GNU_LIB_PATH}/libcrypto.a
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.so.3 /usr/lib/libcrypto.so
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.so.3 /usr/lib/libcrypto.so.3
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.so.3 ${_GNU_LIB_PATH}/libcrypto.so
      ln -sfn ${_SSL_LIB_PATH}/libcrypto.so.3 ${_GNU_LIB_PATH}/libcrypto.so.3
      ###
      if [ -e "${_SSL_CNF_PATH}/opensslconf.h" ]; then
        if [ -e "${_GNU_CNF_PATH}/opensslconf.h" ]; then
          rm -f /var/backups/old-opensslconf-h*
          mv -f ${_GNU_CNF_PATH}/opensslconf.h /var/backups/old-opensslconf-h-${_LIB_NOW}
        fi
        ln -sfn ${_SSL_CNF_PATH}/opensslconf.h ${_GNU_CNF_PATH}/opensslconf.h
      fi
      ###
      if [ -e "/usr/include/openssl" ] \
        && [ -d "/usr/local/ssl3/include/openssl" ]; then
        rm -rf /var/backups/old-usr-include-openssl*
        mv -f /usr/include/openssl /var/backups/old-usr-include-openssl-${_LIB_NOW}
        ln -sfn /usr/local/ssl3/include/openssl /usr/include/openssl
      fi
    fi
  fi
  ldconfig 2> /dev/null
}

#
# Update OpenSSL apt locks.
_ssl_apt_locks_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _ssl_apt_locks_update"
  fi

  _SSL_GET_DPKG=$(dpkg --get-selections \
    | grep openssl \
    | grep 'hold$' 2>&1)

  _ZLB_GET_DPKG=$(dpkg --get-selections \
    | grep zlib \
    | grep 'hold$' 2>&1)

  if [[ ! "${_SSL_GET_DPKG}" =~ "hold" ]]; then
    echo "openssl hold" | dpkg --set-selections &> /dev/null
  fi

  if [[ ! "${_ZLB_GET_DPKG}" =~ "hold" ]]; then
    echo "zlib1g hold" | dpkg --set-selections &> /dev/null
    echo "zlib1g-dev hold" | dpkg --set-selections &> /dev/null
  fi
}

#
# Sync OpenSSL paths.
_ssl_paths_sync() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _ssl_paths_sync"
  fi

  _SSL_MODERN_BINARY="/usr/local/ssl3/bin/openssl"
  _SSL_MODERN_PATH="/usr/local/ssl3"
  _SSL_MODERN_LIB_PATH="${_SSL_MODERN_PATH}/lib64"

  _SSL_LEGACY_BINARY="/usr/local/ssl/bin/openssl"
  _SSL_LEGACYL_PATH="/usr/local/ssl"
  _SSL_LEGACY_LIB_PATH="${_SSL_LEGACYL_PATH}/lib"

  sed -i "s/.*ssl.*//g" /etc/ld.so.conf.d/libc.conf

  if [ -e "${_SSL_MODERN_LIB_PATH}" ]; then
    echo "${_SSL_MODERN_LIB_PATH}" >> /etc/ld.so.conf.d/libc.conf
  fi

  if [ -e "${_SSL_LEGACY_LIB_PATH}" ]; then
    echo "${_SSL_LEGACY_LIB_PATH}" >> /etc/ld.so.conf.d/libc.conf
  fi

  sed -i "/^$/d" /etc/ld.so.conf.d/libc.conf &> /dev/null
  ldconfig 2> /dev/null
}

#
# Update OpenSSL paths.
_ssl_paths_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _ssl_paths_update"
  fi

  _LINK_TO="${1}"

  if [ -x "${_LINK_TO}" ]; then
    if [ -f "/usr/bin/openssl" ]; then
      cp -af /usr/bin/openssl /usr/bin/old-openssl-$(date +%y%m%d-%H%M%S)
    fi
    ln -sfn ${_LINK_TO} /usr/bin/openssl
    if [ -e "/bin/openssl" ] && [ ! -L "/bin" ]; then
      cp -af /bin/openssl /bin/old-openssl-$(date +%y%m%d-%H%M%S)
      ln -sfn ${_LINK_TO} /bin/openssl
    fi
  fi

  [ -x "${1}" ] && _THIS_SSL_ITD=$(${1} version 2>&1 | awk '{print $2}')

  if [[ "${_THIS_SSL_ITD}" =~ "${_OPENSSL_NEW_VRN}" ]]; then
    _SSL_PATH="/usr/local/ssl3"
    _SSL_LIB_PATH="${_SSL_PATH}/lib64"
  else
    _SSL_PATH="/usr/local/ssl"
    _SSL_LIB_PATH="${_SSL_PATH}/lib"
  fi

  sed -i "s/.*ssl.*//g" /etc/ld.so.conf.d/libc.conf
  echo "${_SSL_LIB_PATH}" >> /etc/ld.so.conf.d/libc.conf
  _LEGACY_SSL_LIB_PATH="/usr/local/ssl/lib"
  if [ -e "${_LEGACY_SSL_LIB_PATH}" ] \
    && [ "${_LEGACY_SSL_LIB_PATH}" != "${_SSL_LIB_PATH}" ]; then
    echo "${_LEGACY_SSL_LIB_PATH}" >> /etc/ld.so.conf.d/libc.conf
  fi
  sed -i "/^$/d" /etc/ld.so.conf.d/libc.conf &> /dev/null
  ldconfig 2> /dev/null
}

#
# Fix OpenSSL symlinks.
_ssl_fix_symlinks() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _ssl_fix_symlinks"
  fi
  # Determine which OpenSSL version to use based on _OS_CODE
  if [ "${_OS_CODE}" != "stretch" ] && [ "${_OS_CODE}" != "jessie" ]; then
    _sslSymlink="/usr/bin/openssl"
    _sslBinary="/usr/local/ssl3/bin/openssl"
    [ ! -L "${_sslSymlink}" ] && [ -x "${_sslBinary}" ] && _ssl_paths_update "${_sslBinary}"
  fi
}

#
# Install OpenSSL from sources.
_ssl_install_src() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _ssl_install_src"
  fi

  if [ "${1}" = "Modern" ]; then
    _OPENSSL_BUILD_VRN="${_OPENSSL_NEW_VRN}"
    _THIS_SSL_BINARY="${_SSL_MODERN_BINARY}"
  elif [ "${1}" = "Legacy" ]; then
    _OPENSSL_BUILD_VRN="${_OPENSSL_OLD_VRN}"
    _THIS_SSL_BINARY="${_SSL_LEGACY_BINARY}"
  fi

  ###--------------------###
  # A codename hop's dist-upgrade installs the distro's libc.conf over ours
  # (--force-confnew), so the BOA-built curl resolves libssl.so.3 to the distro
  # copy and every download here fails until the paths are back. Restore them
  # before the first fetch.
  _ssl_paths_sync
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Building zlib ${_ZLIB_VRN} from sources first..."
  fi
  cd /var/opt
  rm -rf zlib*
  _get_dev_src "zlib-${_ZLIB_VRN}.tar.gz"
  cd /var/opt/zlib-${_ZLIB_VRN}
  _mrun "bash ./configure --prefix=/usr"
  _mrun "make -j $(nproc) --quiet"
  _mrun "make --quiet install"
  ldconfig 2> /dev/null

  ###--------------------###
  # Prebuilt package path (_USE_PREBUILT_PKGS): replaces only the OpenSSL
  # compile below. The zlib build above stays on the fly, and every
  # post-install step (_ssl_paths_update, apt locks) runs unchanged. Any
  # failure falls through to the untouched source build.
  _SSL_DEB_INSTALLED=NO
  if [ "${_USE_PREBUILT_PKGS}" = "YES" ]; then
    if [ "${1}" = "Modern" ]; then
      _SSL_DEB_PKG="boa-ssl3"
    else
      _SSL_DEB_PKG="boa-ssl-legacy"
    fi
    if _install_boa_deb "${_SSL_DEB_PKG}" "${_OPENSSL_BUILD_VRN}"; then
      # On a fresh box the loader config has no /usr/local/ssl* entries yet
      # and the deb payload carries no RPATH, so the version probe below
      # would resolve the distro libssl (or nothing) and fail even though
      # the installed tree is complete. Sync the loader paths first --
      # existence-based and idempotent; the same call runs again right
      # after _if_ssl_install_src returns.
      _ssl_paths_sync
      _SSL_DEB_ITD=$(${_THIS_SSL_BINARY} version 2>&1 | awk '{print $2}')
      if [ -x "${_THIS_SSL_BINARY}" ] \
        && [ "${_SSL_DEB_ITD}" = "${_OPENSSL_BUILD_VRN}" ]; then
        _SSL_DEB_INSTALLED=YES
        _msg "INFO: ${1} OpenSSL ${_OPENSSL_BUILD_VRN} installed from prebuilt package"
      else
        dpkg --purge "${_SSL_DEB_PKG}" &> /dev/null
        # The sync above cached the now-purged libs; refresh so the source
        # build window never serves cached paths to deleted files
        ldconfig 2> /dev/null
        _msg "NOTE: Prebuilt ${_SSL_DEB_PKG} failed health check; building from sources"
      fi
    fi
  fi

  if [ "${_SSL_DEB_INSTALLED}" = "NO" ]; then
    _msg "INFO: Building ${1} OpenSSL from sources..."
    _msg "WAIT: This may take a while, please wait..."

    if [ ! -e "/var/opt/openssl-${_OPENSSL_BUILD_VRN}" ]; then
      cd /var/opt
      rm -rf openssl*
      _get_dev_src_wget "openssl-${_OPENSSL_BUILD_VRN}.tar.gz"
    fi
    if [ -e "/var/opt/openssl-${_OPENSSL_BUILD_VRN}" ]; then
      cd /var/opt/openssl-${_OPENSSL_BUILD_VRN}
      if [ "${1}" = "Modern" ]; then
        _SSL_BUILD_ARGS="--prefix=/usr/local/ssl3 \
          --openssldir=/usr/local/ssl3 enable-ktls"
        _patchMakefile=YES
      else
        _SSL_BUILD_ARGS="--prefix=/usr/local/ssl \
          --openssldir=/usr/local/ssl"
        _patchMakefile=YES
      fi
      _mrun "sh ./config \
        shared \
        no-tests \
        no-ssl3 \
        zlib-dynamic \
        enable-ec_nistp_64_gcc_128 \
        ${_SSL_BUILD_ARGS}"
      if [ "${_patchMakefile}" = "YES" ]; then
        sed -i "s/install_docs:.*/install_docs:/g" /var/opt/openssl-${_OPENSSL_BUILD_VRN}/Makefile
      fi
      if [ "${1}" = "Modern" ]; then
        _mrun "make dclean" || true
      fi
      _mrun "make depend" || true
      _mrun "make -j $(nproc)"
      _mrun "make install"
    fi
  fi

  if [ -x "${_THIS_SSL_BINARY}" ]; then
    if [ "${1}" = "Legacy" ] \
      && [ "${_OS_CODE}" != "stretch" ] && [ "${_OS_CODE}" != "jessie" ]; then
      # Here the legacy build is a library for older PHP only: the openssl
      # command stays the one that can check signed downloads (the distro's
      # until the modern build takes it over), so the modern build's own
      # downloads are still checked. Its library path is synced as it is.
      _ssl_paths_sync
    else
      _ssl_paths_update "${_THIS_SSL_BINARY}"
    fi
    _ssl_apt_locks_update
  else
    _msg "OOPS: OpenSSL version ${_OPENSSL_BUILD_VRN} was not installed!"
    _SSH_FORCE_REINSTALL=
    _NGX_FORCE_REINSTALL=
    _PHP_FORCE_REINSTALL=
    _GIT_FORCE_REINSTALL=
  fi

  if [ ! -e "/opt/php73/bin/php" ] \
    && [ ! -e "/opt/php72/bin/php" ] \
    && [ ! -e "/opt/php71/bin/php" ] \
    && [ ! -e "/opt/php70/bin/php" ] \
    && [ ! -e "/opt/php56/bin/php" ] \
    && [ -x "/usr/local/ssl3/bin/openssl" ] \
    && [ -x "/usr/local/ssl/bin/openssl" ]; then
    ldconfig 2> /dev/null
  fi
}

#
# If Install OpenSSL from sources.
_if_ssl_install_src() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_ssl_install_src"
  fi

  _SSL_LEGACY_INSTALL_REQUIRED=NO
  _SSL_MODERN_INSTALL_REQUIRED=NO
  _SSL_LEGACY_BINARY="/usr/local/ssl/bin/openssl"
  _SSL_MODERN_BINARY="/usr/local/ssl3/bin/openssl"

  [ ! -x "${_SSL_LEGACY_BINARY}" ] && _SSL_LEGACY_INSTALL_REQUIRED=YES

  # Determine which OpenSSL version to use based on _OS_CODE
  if [ "${_OS_CODE}" = "stretch" ] || [ "${_OS_CODE}" = "jessie" ]; then
    if [ -e "/root/.install.modern.openssl.cnf" ]; then
      chattr -i /root/.install.modern.openssl.cnf
      rm -f /root/.install.modern.openssl.cnf
    fi
    if [ -x "/usr/local/ssl3/bin/openssl" ]; then
      mv -f /usr/local/ssl3 /usr/local/ssl3-off
    fi
  else
    [ ! -x "${_SSL_MODERN_BINARY}" ] && _SSL_MODERN_INSTALL_REQUIRED=YES
    _OPENSSL_NEW_VRN="${_OPENSSL_MODERN_VRN}"
  fi

  if [ "${_OS_CODE}" = "jessie" ]; then
    _OPENSSL_OLD_VRN="${_OPENSSL_LEGACY_VRN}"
  else
    _OPENSSL_OLD_VRN="${_OPENSSL_EOL_VRN}"
  fi

  # Get installed versions
  [ -x "${_SSL_MODERN_BINARY}" ] && _SSL_MODERN_ITD=$(${_SSL_MODERN_BINARY} version 2>&1 | awk '{print $2}')
  [ -x "${_SSL_LEGACY_BINARY}" ] && _SSL_LEGACY_ITD=$(${_SSL_LEGACY_BINARY} version 2>&1 | awk '{print $2}')

  # Determine _SSL_LIB_ITD
  [ -x "${_SSL_MODERN_BINARY}" ] && _SSL_LIB_ITD=$(${_SSL_MODERN_BINARY} version 2>&1 | awk '{print $8}')

  # Check if legacy version needs upgrading
  if [ ! -x "${_SSL_LEGACY_BINARY}" ] || [ "${_SSL_LEGACY_ITD}" != "${_OPENSSL_OLD_VRN}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Legacy OpenSSL (${_SSL_LEGACY_ITD}), upgrade to (${_OPENSSL_OLD_VRN}) required"
    fi
    _SSL_LEGACY_INSTALL_REQUIRED=YES
  fi

  # Check if modern version needs upgrading
  if [ "${_OS_CODE}" != "stretch" ] && [ "${_OS_CODE}" != "jessie" ]; then
    _sslSymlink="/usr/bin/openssl"
    _sslMacros="/usr/local/ssl3/include/openssl/macros.h"
    _sslIncludesA=NO
    _sslIncludesB=NO
    _sslIncludes=YES
    if [ -e "/usr/local/ssl3/lib64/libssl.so.3" ]; then
      _sslComp=$(nm -D /usr/local/ssl3/lib64/libssl.so.3 | grep -q COMP_get_type && echo "YES" || echo "NO")
    else
      _sslComp=NO
    fi
    if grep -i 'OPENSSL_NO_DEPRECATED_3_4' ${_sslMacros} &> /dev/null; then
      _sslIncludesA=YES
    fi
    # The installed headers must be the pinned release's own: opensslv.h
    # names its version, so this follows the pin with nothing to edit.
    if grep -qF "OPENSSL_FULL_VERSION_STR \"${_OPENSSL_NEW_VRN}\"" \
      /usr/local/ssl3/include/openssl/opensslv.h &> /dev/null; then
      _sslIncludesB=YES
    fi
    if [ "${_sslIncludesA}" = "NO" ] || [ "${_sslIncludesB}" = "NO" ]; then
      _sslIncludes=NO
    fi
    if [ ! -x "${_SSL_MODERN_BINARY}" ] \
      || [ "${_sslComp}" != "YES" ] \
      || [ "${_sslIncludes}" != "YES" ] \
      || [ "${_SSL_MODERN_ITD}" != "${_OPENSSL_NEW_VRN}" ] \
      || [ ! -L "${_sslSymlink}" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Modern OpenSSL (${_SSL_MODERN_ITD}), upgrade to (${_OPENSSL_NEW_VRN}) required"
        _msg "INFO: _SSL_MODERN_BINARY is ${_SSL_MODERN_BINARY}"
        _msg "INFO: _sslIncludesA is ${_sslIncludesA}"
        _msg "INFO: _sslIncludesB is ${_sslIncludesB}"
        _msg "INFO: _sslIncludes is ${_sslIncludes}"
        _msg "INFO: _SSL_MODERN_ITD is ${_SSL_MODERN_ITD}"
        _msg "INFO: _OPENSSL_NEW_VRN is ${_OPENSSL_NEW_VRN}"
        _msg "INFO: _sslSymlink is ${_sslSymlink}"
        _msg "INFO: _sslComp is ${_sslComp}"
      fi
      _SSL_MODERN_INSTALL_REQUIRED=YES
    fi
  fi

  # Check if OpenSSL 3.x libraries/headers match the binary version
  if [ -x "${_SSL_MODERN_BINARY}" ] && [ "${_SSL_LIB_ITD}" != "${_SSL_MODERN_ITD}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: OpenSSL Lib is (${_SSL_LIB_ITD}) sync with (${_SSL_MODERN_ITD}) required"
    fi
    _SSL_MODERN_INSTALL_REQUIRED=YES
  fi

  if [ "${_FULL_FORCE_REINSTALL}" = "YES" ] \
    || [ "${_SSL_FORCE_REINSTALL}" = "YES" ]; then
    _SSL_LEGACY_INSTALL_REQUIRED=YES
    _SSL_MODERN_INSTALL_REQUIRED=YES
    _SSH_FORCE_REINSTALL=YES
    _NGX_FORCE_REINSTALL=YES
    _PHP_FORCE_REINSTALL=YES
    rm -f ${_pthLog}/pure-ftpd-build-${_PURE_FTPD_VRN}-${_xSrl}-${_X_VERSION}.log
    rm -f ${_pthLog}/mss-build-ok-${_MSS_VRN}-${_xSrl}-${_X_VERSION}.log
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: OpenSSL rebuild forced"
    fi
  fi

  # Perform the legacy OpenSSL installation or upgrade if required
  if [ "${_SSL_LEGACY_INSTALL_REQUIRED}" = "YES" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Upgrading Legacy OpenSSL to ${_OPENSSL_OLD_VRN}"
    fi
    _ssl_install_src "Legacy"
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Legacy OpenSSL ${_OPENSSL_OLD_VRN} is up-to-date."
    fi
  fi

  # Perform the modern OpenSSL installation or upgrade if required
  if [ "${_OS_CODE}" != "stretch" ] && [ "${_OS_CODE}" != "jessie" ]; then
    if [ "${_SSL_MODERN_INSTALL_REQUIRED}" = "YES" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Upgrading Modern OpenSSL to ${_OPENSSL_NEW_VRN}"
      fi
      _ssl_install_src "Modern"
    else
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Modern OpenSSL ${_OPENSSL_NEW_VRN} is up-to-date."
      fi
    fi
  fi
}

#
# Detect, remove, and report broken symlinks
_check_and_remove_broken_symlinks() {
  local _dir=$1

  # Find broken symlinks in the directory
  _broken_symlinks=$(find "${_dir}" -maxdepth 1 -type l ! -exec test -e {} \; -print)

  if [ -n "${_broken_symlinks}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "CLNP: Removing the following broken symlinks from ${_dir}:"
      _msg "CLNP: ${_broken_symlinks}"
    fi

    for _symlink in ${_broken_symlinks}; do
      rm "${_symlink}"
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "CLNP: Removed broken symlink: ${_symlink}"
      fi
    done

    # Set the _ifAnySymlinksCleaned variable to true since we removed broken symlinks
    _ifAnySymlinksCleaned=YES
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "CLNP: No broken symlinks found in ${_dir}"
    fi
  fi
}

#
# Check and move disallowed versions
_check_and_move() {
  local _dir=$1

  # Determine the name of the backup subdirectory based on the source directory
  local _backup_dir="${_backLegBase}$(echo "${_dir}" | tr '/' '_')"

  # Find any libcurl.so files in the directory, excluding the allowed version and those without a complete version number
  _found_versions=$(find "${_dir}" -maxdepth 1 -type f -name "libcurl.so.*" ! -name "${_allowedFile}" | grep -E "libcurl\.so\.[0-9]+\.[0-9]+\.[0-9]+$")

  if [ -n "${_found_versions}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "CLNP: Moving the following disallowed versions from ${_dir} to ${_backup_dir}:"
      _msg "CLNP: ${_found_versions}"
    fi

    # Create the backup directory if it doesn't exist
    mkdir -p "${_backup_dir}"

    # Move each found version to the backup directory
    for _file in ${_found_versions}; do
      mv -f "${_file}" "${_backup_dir}/"
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "CLNP: Moved ${_file} to ${_backup_dir}/"
      fi
    done

    # Set the _ifAnyFilesCleaned variable to true since we moved files
    _ifAnyFilesCleaned=YES
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "CLNP: Only the allowed version (${_allowedFile}) is present in ${_dir}"
    fi
  fi
}

#
# Make local OpenSSL new/legacy ssl/certs symlinked to system ssl/certs
_sync_system_ssl_certs() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sync_system_ssl_certs"
  fi
  if [ -e "/etc/ssl/certs/ca-certificates.crt" ] \
    && [ ! -e "/usr/local/ssl3/.old-certs" ] \
    && [ -d "/usr/local/ssl3/certs" ] \
    && [ ! -L "/usr/local/ssl3/certs" ]; then
    mv -f /usr/local/ssl3/certs /usr/local/ssl3/.old-certs
    ln -sfn /etc/ssl/certs /usr/local/ssl3/certs
  fi
  if [ -e "/etc/ssl/certs/ca-certificates.crt" ] \
    && [ ! -e "/usr/local/ssl/.old-certs" ] \
    && [ -d "/usr/local/ssl/certs" ] \
    && [ ! -L "/usr/local/ssl/certs" ]; then
    mv -f /usr/local/ssl/certs /usr/local/ssl/.old-certs
    ln -sfn /etc/ssl/certs /usr/local/ssl/certs
  fi
}

#
# Install cURL from sources.
_curl_install_src() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _curl_install_src"
  fi
  if ! command -v lsb_release &> /dev/null; then
    apt-get update -qq &> /dev/null
    apt-get install lsb-release ${_aptYesUnth} -qq &> /dev/null
  fi
  _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
  [ "${_OS_CODE}" = "wheezy" ] && _CURL_VRN=7.50.1
  [ "${_OS_CODE}" = "jessie" ] && _CURL_VRN=7.71.1
  [ "${_OS_CODE}" = "stretch" ] && _CURL_VRN=8.2.1

  if [ "${_OS_CODE}" = "excalibur" ] \
    || [ "${_OS_CODE}" = "daedalus" ] \
    || [ "${_OS_CODE}" = "chimaera" ] \
    || [ "${_OS_CODE}" = "beowulf" ] \
    || [ "${_OS_CODE}" = "bookworm" ] \
    || [ "${_OS_CODE}" = "bullseye" ] \
    || [ "${_OS_CODE}" = "buster" ]; then
    _OPENSSL_NEW_VRN="${_OPENSSL_EOL_VRN}"
    if [ -e "/root/.install.modern.openssl.cnf" ]; then
      _OPENSSL_NEW_VRN="${_OPENSSL_MODERN_VRN}"
    fi
  elif [ "${_OS_CODE}" = "stretch" ]; then
    if [ -e "/root/.install.modern.openssl.cnf" ]; then
      chattr -i /root/.install.modern.openssl.cnf
      rm -f /root/.install.modern.openssl.cnf
    fi
    _OPENSSL_NEW_VRN="${_OPENSSL_EOL_VRN}"
  else
    if [ -e "/root/.install.modern.openssl.cnf" ]; then
      chattr -i /root/.install.modern.openssl.cnf
      rm -f /root/.install.modern.openssl.cnf
    fi
    _OPENSSL_NEW_VRN="${_OPENSSL_LEGACY_VRN}"
  fi

  _CURL_INSTALL_REQUIRED=NO

  _CURL_GET_DPKG=$(dpkg --get-selections | grep curl | grep 'hold$' 2>&1)
  _CURL_ITD=$(curl --version 2>&1 \
    | tr -d "\n" \
    | cut -d" " -f2 \
    | awk '{ print $1}' 2>&1)
  _CURL_SSL_ITD=$(curl --version 2>&1 \
    | tr -d "\n" \
    | cut -d" " -f5 \
    | awk '{ print $1}' \
    | cut -d"/" -f2 \
    | awk '{ print $1}' 2>&1)
  _CURL_LIB_ITD=$(curl --version 2>&1 \
    | tr -d "\n" \
    | cut -d" " -f4 \
    | awk '{ print $1}' \
    | cut -d"/" -f2 \
    | awk '{ print $1}' 2>&1)

  if [ "${_CURL_ITD}" != "${_CURL_VRN}" ]; then
    _CURL_INSTALL_REQUIRED=YES
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Installed cURL/lib ${_CURL_ITD}/${_CURL_LIB_ITD}, upgrade required"
    fi
  fi

  if [ "${_CURL_LIB_ITD}" != "${_CURL_VRN}" ]; then
    _CURL_INSTALL_REQUIRED=YES
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Installed cURL/lib ${_CURL_ITD}/${_CURL_LIB_ITD}, rebuild required"
    fi
  fi

  if [ "${_CURL_SSL_ITD}" != "${_OPENSSL_NEW_VRN}" ]; then
    _CURL_INSTALL_REQUIRED=YES
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: cURL ${_CURL_ITD} with OpenSSL ${_CURL_SSL_ITD}, rebuild forced"
    fi
  fi

  _BROKEN_CURL_TEST=$(curl --version 2>&1)
  if [[ "${_BROKEN_CURL_TEST}" =~ "libcurl.so.4" ]]; then
    _CURL_INSTALL_REQUIRED=YES
  fi

  if [ "${_PHP_BIN_BROKEN}" = "YES" ] && [ -z "${_CURL_ALREADY_REBUILT}" ]; then
    _CURL_INSTALL_REQUIRED=YES
  fi

  if [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
    _CURL_INSTALL_REQUIRED=YES
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Installed cURL version ${_CURL_ITD} but re-install forced"
    fi
  fi

  if [ "${_OS_CODE}" != "jessie" ] && [ "${_OS_CODE}" != "stretch" ]; then

    # Target version
    _allowedFile="libcurl.so.4.8.0"

    # Directories to check
    _dirsToClean=("/usr/lib" "/usr/local/lib" "/usr/lib/x86_64-linux-gnu")

    # Backup base directory
    _backLegBase="/var/backups/legacy-libcurl-${_X_VERSION}-${_NOW}"

    # Variable to track if any files were moved
    _ifAnyFilesCleaned=NO

    # Variable to track if any broken symlinks were found and removed
    _ifAnySymlinksCleaned=NO

    # Iterate over the directories and apply the _check_and_move function.
    # The multiarch directory is skipped until a BOA-built libcurl exists:
    # on a box whose only curl is the distro one (bullseye/chimaera ship
    # 4.7.0, buster/beowulf 4.5.0) that file IS the running curl's runtime,
    # and retiring it here breaks every fetch that follows -- the prebuilt
    # deb fetch, the openssh sources, the Percona key -- before any
    # replacement has been built. The install arms below retire it at the
    # right moment and restore it if the build fails.
    for _dir in "${_dirsToClean[@]}"; do
      if [ "${_dir}" = "/usr/lib/x86_64-linux-gnu" ] \
        && ! { [ -x "/usr/local/bin/curl" ] \
          && /usr/local/bin/curl --version > /dev/null 2>&1; }; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "CLNP: Keeping the distro libcurl in ${_dir} until a BOA-built one exists"
        fi
        continue
      fi
      _check_and_move "${_dir}"
    done

    # Iterate over the directories and apply the _check_and_remove_broken_symlinks function
    for _dir in "${_dirsToClean[@]}"; do
      _check_and_remove_broken_symlinks "${_dir}"
    done

    # Export the _ifAnyFilesCleaned variable for later use
    export _ifAnyFilesCleaned

    # Export the _ifAnySymlinksCleaned variable for later use
    export _ifAnySymlinksCleaned

  fi

  # The multiarch libcurl backup-move happens INSIDE the install arms below,
  # never before them: on a fresh box the only working curl is the distro one,
  # and moving its runtime lib here would break the very curl the prebuilt
  # boa-curl fetch runs a moment later (fetch exits 127 on the loader error,
  # which reads as not-published and silently forces the source build).
  if [ "${_ifAnySymlinksCleaned}" = "YES" ] \
    || [ "${_ifAnyFilesCleaned}" = "YES" ]; then
    _CURL_INSTALL_REQUIRED=YES
  fi

  if [ "${_CURL_INSTALL_REQUIRED}" = "YES" ]; then
    ###--------------------###
    if [ -e "/root/.use.curl.from.packages.cnf" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: cURL from packages is forced with /root/.use.curl.from.packages.cnf"
      fi
      [ -e "/root/.sorted.multi.php.cnf" ] && rm -f /root/.sorted.multi.php.cnf
      _bkLibcurlPre="/var/backups/legacy-libcurl-pre-${_CURL_VRN}-${_NOW}"
      mkdir -p ${_bkLibcurlPre}
      mv -f /usr/lib/x86_64-linux-gnu/libcurl.so* ${_bkLibcurlPre}/ &> /dev/null
      mv -f /usr/lib/x86_64-linux-gnu/libcurl.la ${_bkLibcurlPre}/ &> /dev/null
      mv -f /usr/lib/x86_64-linux-gnu/libcurl.a ${_bkLibcurlPre}/ &> /dev/null
      if [ -e "/usr/local/bin/curl" ]; then
        mv -f /usr/local/bin/curl /usr/local/bin/curl-src-off-$(date +%y%m%d-%H%M%S)
      fi
      if [[ "${_CURL_GET_DPKG}" =~ "hold" ]]; then
        echo "curl install" | dpkg --set-selections &> /dev/null
        if [ -z "${_CURL_ALREADY_REBUILT}" ]; then
          _apt_clean_update
          # Check for libssl1.0-dev and remove conditionally
          if dpkg-query -W -f='${Status}' libssl1.0-dev 2>/dev/null | grep -q "install ok installed"; then
            _mrun "apt-get remove libssl1.0-dev -y --purge --auto-remove -qq"
          fi
          _mrun "apt-get autoremove -y"
          for _PKG in libssl-dev; do
            if ! _pkg_installed "${_PKG}"; then
              _mrun "${_INSTAPP} ${_PKG}"
            fi
          done
          _mrun "apt-get build-dep curl -y"
          _mrun "${_INSTAPP} curl"
        fi
      fi
    else
      # Prebuilt package path (_USE_PREBUILT_PKGS): replaces the apt build
      # prep and the compile; the shared libs-symlink tail below runs for
      # both paths. Any failure falls through to the untouched source build.
      _CURL_DEB_INSTALLED=NO
      if [ "${_USE_PREBUILT_PKGS}" = "YES" ]; then
        if _install_boa_deb "boa-curl" "${_CURL_VRN}"; then
          _CURL_DEB_ITD=$(/usr/local/bin/curl --version 2>&1 \
            | tr -d "\n" \
            | cut -d" " -f2 \
            | awk '{ print $1}' 2>&1)
          if [ -x "/usr/local/bin/curl" ] \
            && [ "${_CURL_DEB_ITD}" = "${_CURL_VRN}" ]; then
            _CURL_DEB_INSTALLED=YES
            _msg "INFO: cURL ${_CURL_VRN} installed from prebuilt package"
            mv -f /usr/bin/curl /usr/bin/old-curl-$(date +%y%m%d-%H%M%S) &> /dev/null
            ln -sfn /usr/local/bin/curl /usr/bin/curl
            echo "curl hold" | dpkg --set-selections &> /dev/null
          else
            dpkg --purge boa-curl &> /dev/null
            _msg "NOTE: Prebuilt boa-curl failed health check; building from sources"
          fi
        fi
      fi
      # Only NOW retire the distro/legacy multiarch libcurl: the deb fetch
      # above ran through whatever curl the box had -- on a fresh box that
      # is the distro one, alive only as long as its runtime lib stays put
      _bkLibcurlPre="/var/backups/legacy-libcurl-pre-${_CURL_VRN}-${_NOW}"
      mkdir -p ${_bkLibcurlPre}
      mv -f /usr/lib/x86_64-linux-gnu/libcurl.so* ${_bkLibcurlPre}/ &> /dev/null
      mv -f /usr/lib/x86_64-linux-gnu/libcurl.la ${_bkLibcurlPre}/ &> /dev/null
      mv -f /usr/lib/x86_64-linux-gnu/libcurl.a ${_bkLibcurlPre}/ &> /dev/null
      if [ "${_CURL_DEB_INSTALLED}" = "NO" ]; then
        _apt_clean_update
        # Check for libssl1.0-dev and remove conditionally
        if dpkg-query -W -f='${Status}' libssl1.0-dev 2>/dev/null | grep -q "install ok installed"; then
          _mrun "apt-get remove libssl1.0-dev -y --purge --auto-remove -qq"
        fi
        _mrun "apt-get autoremove -y"
        for _PKG in libssl-dev; do
          if ! _pkg_installed "${_PKG}"; then
            _mrun "${_INSTAPP} ${_PKG}"
          fi
        done
        _mrun "apt-get build-dep curl -y"
        cd /var/opt
        rm -rf curl*
        _get_dev_src_wget "curl-${_CURL_VRN}.tar.gz"
        if [ -e "/var/opt/curl-${_CURL_VRN}" ]; then
          _msg "INFO: Building cURL ${_CURL_VRN} from sources..."
          _msg "WAIT: This may take a while, please wait..."
          if [ -e "/root/.install.modern.openssl.cnf" ] \
            && [ -x "/usr/local/ssl3/bin/openssl" ]; then
            _SSL_BINARY=/usr/local/ssl3/bin/openssl
          else
            _SSL_BINARY=/usr/local/ssl/bin/openssl
          fi
          _SSL_ITD=$(${_SSL_BINARY} version 2>&1 \
            | tr -d "\n" \
            | cut -d" " -f2 \
            | awk '{ print $1}')
          if [[ "${_SSL_ITD}" =~ "${_OPENSSL_MODERN_VRN}" ]] \
            || [ -e "/usr/local/ssl3/lib64/libssl.so.3" ]; then
            _SSL_PATH="/usr/local/ssl3"
            _SSL_LIB_PATH="${_SSL_PATH}/lib64"
          else
            _SSL_PATH="/usr/local/ssl"
            _SSL_LIB_PATH="${_SSL_PATH}/lib"
          fi
          _PKG_CONFIG_PATH="${_SSL_LIB_PATH}/pkgconfig"
          if [ -e "${_PKG_CONFIG_PATH}" ]; then
            # configure honours PKG_CONFIG_PATH only through pkg-config itself,
            # and refuses to build without libpsl since curl 8.6
            for _PKG in pkg-config libpsl-dev; do
              if ! _pkg_installed "${_PKG}"; then
                _mrun "${_INSTAPP} ${_PKG}"
              fi
            done
            cd /var/opt/curl-${_CURL_VRN}
            _mrun "LIBS=\"-ldl -lpthread\" PKG_CONFIG_PATH=\"${_PKG_CONFIG_PATH}\" ./configure \
              --with-openssl \
              --with-zlib=/usr \
              --prefix=/usr/local"
            _mrun "make -j $(nproc)"
            _mrun "make install"
            ldconfig 2> /dev/null
            if [ -x "/usr/local/bin/curl" ]; then
              mv -f /usr/bin/curl /usr/bin/old-curl-$(date +%y%m%d-%H%M%S)
              ln -sfn /usr/local/bin/curl /usr/bin/curl
            fi
            if [ ! -e "${_SSL_PATH}/certs/ca-certificates.crt" ]; then
              cp -af /etc/ssl/certs/* ${_SSL_PATH}/certs/ &> /dev/null
            fi
            echo "curl hold" | dpkg --set-selections &> /dev/null
          else
            _msg "OOPS: Building OpenSSL ${_OPENSSL_NEW_VRN} from sources failed!"
          fi
        else
          _msg "OOPS: cURL ${_CURL_VRN} could not be extracted..."
        fi
      fi
      # A failed build must not leave the box without any curl: put the
      # retired distro runtime back so the next fetch, and the next run,
      # still work. The install itself is reported as failed by the OOPS
      # lines above and by the version check on the next pass.
      if [ ! -x "/usr/local/bin/curl" ] \
        && ! ls /usr/lib/x86_64-linux-gnu/libcurl.so.4.* > /dev/null 2>&1; then
        for _bkDir in "${_bkLibcurlPre}" "${_backLegBase}_usr_lib_x86_64-linux-gnu"; do
          [ -n "${_bkDir}" ] && [ -d "${_bkDir}" ] || continue
          ls "${_bkDir}"/libcurl.so* > /dev/null 2>&1 || continue
          mv -f "${_bkDir}"/libcurl.so* /usr/lib/x86_64-linux-gnu/ 2> /dev/null
          mv -f "${_bkDir}"/libcurl.la /usr/lib/x86_64-linux-gnu/ 2> /dev/null
          mv -f "${_bkDir}"/libcurl.a /usr/lib/x86_64-linux-gnu/ 2> /dev/null
          ldconfig 2> /dev/null
          _msg "OOPS: cURL ${_CURL_VRN} was not installed; the distro libcurl was restored from ${_bkDir} so downloads keep working"
          break
        done
      fi
      if [ -x "/usr/local/bin/curl" ] \
        && [ ! -e "/var/log/boa/.curl_libs_fix_${_CURL_VRN}-${_X_VERSION}-${_NOW}.pid" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Updating cURL ${_CURL_VRN} libs symlinks..."
        fi
        if [ -e "/usr/local/lib/libcurl.so.4.8.0" ]; then
          ln -sfn /usr/local/lib/libcurl.so.4.8.0 /usr/lib/libcurl.so
          ln -sfn /usr/local/lib/libcurl.so.4.8.0 /usr/lib/libcurl.so.4
          ln -sfn /usr/local/lib/libcurl.so.4.8.0 /usr/lib/libcurl.so.4.8.0
          ln -sfn /usr/local/lib/libcurl.so.4.8.0 /usr/lib/x86_64-linux-gnu/libcurl.so
          ln -sfn /usr/local/lib/libcurl.so.4.8.0 /usr/lib/x86_64-linux-gnu/libcurl.so.4
          ln -sfn /usr/local/lib/libcurl.so.4.8.0 /usr/lib/x86_64-linux-gnu/libcurl.so.4.8.0
        fi
        if [ -e "/usr/local/lib/libcurl.a" ]; then
          ln -sfn /usr/local/lib/libcurl.a /usr/lib/x86_64-linux-gnu/libcurl.a
          ln -sfn /usr/local/lib/libcurl.a /usr/lib/libcurl.a
        fi
        if [ -e "/usr/local/lib/libcurl.la" ]; then
          ln -sfn /usr/local/lib/libcurl.la /usr/lib/x86_64-linux-gnu/libcurl.la
          ln -sfn /usr/local/lib/libcurl.la /usr/lib/libcurl.la
        fi
      fi
      ldconfig 2> /dev/null
      touch /var/log/boa/.curl_libs_fix_${_CURL_VRN}-${_X_VERSION}-${_NOW}.pid &> /dev/null
      _CURL_ALREADY_REBUILT=YES
      if [ -e "/usr/local/include/curl/curl.h" ] \
        && [ -e "/usr/local/include/curl/easy.h" ] \
        && [ -d "/usr/include/x86_64-linux-gnu/curl" ] \
        && [ ! -L "/usr/include/x86_64-linux-gnu/curl" ]; then
        if dpkg-query -W -f='${Status}' libcurl4-openssl-dev 2>/dev/null | grep -q "install ok installed"; then
          _mrun "apt-get remove libcurl4-openssl-dev -y --purge --auto-remove -qq"
        fi
        ln -sfn /usr/local/include/curl /usr/include/x86_64-linux-gnu/curl
        ldconfig 2> /dev/null
      fi
    fi
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: cURL version detected ${_CURL_ITD}, OK"
    fi
  fi
}

#
# Symlink to dash.
_symlink_to_dash() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _symlink_to_dash"
  fi
  if [ -x "/usr/bin/dash" ] && [ ! -L "/usr/bin/dash" ]; then
    if [ -L "/usr/bin/sh" ]; then
      ln -sfn /usr/bin/dash /usr/bin/sh
    fi
    if [ -L "/bin/sh" ]; then
      ln -sfn /usr/bin/dash /bin/sh
    fi
  fi
  if [ -x "/bin/dash" ] && [ ! -L "/bin/dash" ]; then
    if [ -L "/usr/bin/sh" ]; then
      ln -sfn /bin/dash /usr/bin/sh
    fi
    if [ -L "/bin/sh" ]; then
      ln -sfn /bin/dash /bin/sh
    fi
  fi
}

#
# Symlink to bash.
_symlink_to_bash() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _symlink_to_bash"
  fi
  if [ -x "/usr/bin/bash" ] && [ ! -L "/usr/bin/bash" ]; then
    if [ -L "/usr/bin/sh" ]; then
      ln -sfn /usr/bin/bash /usr/bin/sh
    fi
    if [ -L "/bin/sh" ]; then
      ln -sfn /usr/bin/bash /bin/sh
    fi
  fi
  if [ -x "/bin/bash" ] && [ ! -L "/bin/bash" ]; then
    if [ -L "/usr/bin/sh" ]; then
      ln -sfn /bin/bash /usr/bin/sh
    fi
    if [ -L "/bin/sh" ]; then
      ln -sfn /bin/bash /bin/sh
    fi
  fi
}

#
# Get all bin paths to modify.
_get_bin_paths() {
  _X_BIN_PATHS="/bin \
                /etc \
                /etc/alternatives \
                /etc/ca-certificates/update.d \
                /etc/console-setup \
                /etc/cron.d \
                /etc/cron.daily \
                /etc/cron.hourly \
                /etc/cron.monthly \
                /etc/cron.weekly \
                /etc/cron.yearly \
                /etc/csf \
                /etc/dhcp/dhclient-exit-hooks.d \
                /etc/grub.d \
                /etc/init.d \
                /etc/kernel/postinst.d \
                /etc/kernel/postrm.d \
                /etc/mc \
                /etc/network/if-down.d \
                /etc/network/if-pre-up.d \
                /etc/network/if-up.d \
                /etc/NetworkManager/dispatcher.d \
                /etc/pm/sleep.d \
                /etc/postfix \
                /etc/ppp/ip-down.d \
                /etc/ppp/ip-up.d \
                /etc/profile.d \
                /etc/qemu \
                /etc/runit/runsvdir/default/acpid/log \
                /etc/runit/runsvdir/default/ssh \
                /etc/runit/runsvdir/default/ssh/log \
                /etc/security \
                /etc/sv/acpid/log \
                /etc/sv/ssh \
                /etc/sv/ssh/log \
                /etc/update-motd.d \
                /etc/X11 \
                /lib/apparmor \
                /lib/init \
                /opt/php56/bin \
                /opt/php70/bin \
                /opt/php71/bin \
                /opt/php72/bin \
                /opt/php73/bin \
                /opt/php74/bin \
                /opt/php80/bin \
                /opt/php81/bin \
                /opt/php82/bin \
                /opt/php83/bin \
                /opt/php84/bin \
                /opt/php85/bin \
                /opt/php86/bin \
                /sbin \
                /usr/bin \
                /usr/lib/ConsoleKit/run-session.d \
                /usr/lib/git-core \
                /usr/lib/postfix \
                /usr/lib/sysstat \
                /usr/local/bin \
                /usr/local/libexec/git-core \
                /usr/local/sbin \
                /usr/sbin"
}

#
# Switch to dash.
_switch_to_dash() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _switch_to_dash"
  fi
  # /bin/sh only as a whole name: a longer one that starts with it
  # (/usr/bin/sha256sum, /bin/sh5, /bin/sh.distrib) is left as it is
  local _SH_END='\([^A-Za-z0-9_.-]\|$\)'
  # a link, not a copy: a second regular file beside /usr/bin/dash drifts on
  # the next dash upgrade and stops the merged /usr conversion
  if [ -x "/usr/bin/dash" ] && [ ! -e "/bin/dash" ]; then
    ln -sfn /usr/bin/dash /bin/dash
  fi
  if [ -x "/bin/dash" ]; then
    _get_bin_paths
    sed -i "s/:\/bin\/sh${_SH_END}/:\/bin\/dash\1/g" /etc/passwd &> /dev/null
    sed -i "s/\/bin\/sh${_SH_END}/\/bin\/dash\1/g"   /etc/crontab &> /dev/null
    sed -i "s/\/bin\/sh${_SH_END}/\/bin\/dash\1/g"   /etc/init.d/ssh &> /dev/null
    sed -i "s/\/bin\/sh${_SH_END}/\/bin\/dash\1/g"   /etc/csf/uninstall.sh &> /dev/null
    sed -i "s/\/bin\/sh${_SH_END}/\/bin\/dash\1/g"   /etc/csf/remove_apf_bfd.sh &> /dev/null
    for p in ${_X_BIN_PATHS}; do
      if [ -e "$p" ]; then
        for f in `find $p ! -perm -4000 ! -perm -2000 -type f`; do
          if [[ "$f" =~ "drush"($) ]] \
            || [[ "$f" =~ "clean-boa-env"($) ]] \
            || [[ "$f" =~ "dash"($) ]] \
            || [[ "$f" =~ "bash"($) ]] \
            || [[ "$f" =~ "ssh"($) ]] \
            || [[ "$f" =~ "sshd"($) ]] \
            || [[ "$f" =~ "websh"($) ]]; then
            _SKIP_THIS=YES
          else
            _SHELL_TEST=
            _SHELL_TEST=$(grep -I -o "\#\!.*/bin/sh" $f 2>&1)
            if [[ "${_SHELL_TEST}" =~ "/bin/sh" ]] \
              && [ "$f" != "/etc/init.d/clean-boa-env" ] \
              && [ "$f" != "/bin/websh" ] \
              && [ "$f" != "/usr/bin/websh" ] \
              && [ "$f" != "/opt/local/bin/websh" ]; then
              sed -i "s/\/bin\/sh${_SH_END}/\/bin\/dash\1/g" $f &> /dev/null
              wait
            fi
            _SHELL_TEST=
            _SHELL_TEST=$(grep -I -o "\#\!.*/usr/bin/sh" $f 2>&1)
            if [[ "${_SHELL_TEST}" =~ "/bin/sh" ]] \
              && [ "$f" != "/etc/init.d/clean-boa-env" ] \
              && [ "$f" != "/bin/websh" ] \
              && [ "$f" != "/usr/bin/websh" ] \
              && [ "$f" != "/opt/local/bin/websh" ]; then
              sed -i "s/\/usr\/bin\/sh${_SH_END}/\/bin\/dash\1/g" $f &> /dev/null
              wait
            fi
            _SHELL_TEST=
            _SHELL_TEST=$(grep -I -o "SHELL=/bin/sh" $f 2>&1)
            if [[ "${_SHELL_TEST}" =~ "/bin/sh" ]] \
              && [ "$f" != "/etc/init.d/clean-boa-env" ] \
              && [ "$f" != "/bin/websh" ] \
              && [ "$f" != "/usr/bin/websh" ] \
              && [ "$f" != "/opt/local/bin/websh" ]; then
              sed -i "s/\/bin\/sh${_SH_END}/\/bin\/dash\1/g" $f &> /dev/null
              wait
            fi
          fi
        done
      fi
    done
  fi
}

#
# Switch to bash.
_switch_to_bash() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _switch_to_bash"
  fi
  # /bin/sh only as a whole name (see _switch_to_dash)
  local _SH_END='\([^A-Za-z0-9_.-]\|$\)'
  # a link, not a copy (see _switch_to_dash)
  if [ -x "/usr/bin/bash" ] && [ ! -e "/bin/bash" ]; then
    ln -sfn /usr/bin/bash /bin/bash
  fi
  if [ -x "/bin/bash" ]; then
    _get_bin_paths
    sed -i "s/:\/bin\/sh${_SH_END}/:\/bin\/bash\1/g" /etc/passwd &> /dev/null
    sed -i "s/\/bin\/sh${_SH_END}/\/bin\/bash\1/g"   /etc/crontab &> /dev/null
    sed -i "s/\/bin\/sh${_SH_END}/\/bin\/bash\1/g"   /etc/init.d/ssh &> /dev/null
    sed -i "s/\/bin\/sh${_SH_END}/\/bin\/bash\1/g"   /etc/csf/uninstall.sh &> /dev/null
    sed -i "s/\/bin\/sh${_SH_END}/\/bin\/bash\1/g"   /etc/csf/remove_apf_bfd.sh &> /dev/null
    for p in ${_X_BIN_PATHS}; do
      if [ -e "$p" ]; then
        for f in `find $p ! -perm -4000 ! -perm -2000 -type f`; do
          if [[ "$f" =~ "drush"($) ]] \
            || [[ "$f" =~ "clean-boa-env"($) ]] \
            || [[ "$f" =~ "dash"($) ]] \
            || [[ "$f" =~ "bash"($) ]] \
            || [[ "$f" =~ "ssh"($) ]] \
            || [[ "$f" =~ "sshd"($) ]] \
            || [[ "$f" =~ "websh"($) ]]; then
            _SKIP_THIS=YES
          else
            _SHELL_TEST=
            _SHELL_TEST=$(grep -I -o "\#\!.*/bin/sh" $f 2>&1)
            if [[ "${_SHELL_TEST}" =~ "/bin/sh" ]] \
              && [ "$f" != "/etc/init.d/clean-boa-env" ] \
              && [ "$f" != "/bin/websh" ] \
              && [ "$f" != "/usr/bin/websh" ] \
              && [ "$f" != "/opt/local/bin/websh" ]; then
              sed -i "s/\/bin\/sh${_SH_END}/\/bin\/bash\1/g" $f &> /dev/null
              wait
            fi
            _SHELL_TEST=
            _SHELL_TEST=$(grep -I -o "\#\!.*/usr/bin/sh" $f 2>&1)
            if [[ "${_SHELL_TEST}" =~ "/bin/sh" ]] \
              && [ "$f" != "/etc/init.d/clean-boa-env" ] \
              && [ "$f" != "/bin/websh" ] \
              && [ "$f" != "/usr/bin/websh" ] \
              && [ "$f" != "/opt/local/bin/websh" ]; then
              sed -i "s/\/usr\/bin\/sh${_SH_END}/\/bin\/bash\1/g" $f &> /dev/null
              wait
            fi
            _SHELL_TEST=
            _SHELL_TEST=$(grep -I -o "SHELL=/bin/sh" $f 2>&1)
            if [[ "${_SHELL_TEST}" =~ "/bin/sh" ]] \
              && [ "$f" != "/etc/init.d/clean-boa-env" ] \
              && [ "$f" != "/bin/websh" ] \
              && [ "$f" != "/usr/bin/websh" ] \
              && [ "$f" != "/opt/local/bin/websh" ]; then
              sed -i "s/\/bin\/sh${_SH_END}/\/bin\/bash\1/g" $f &> /dev/null
              wait
            fi
          fi
        done
      fi
    done
  fi
}

#
# The files type -ap finds for a name, resolved as readlink -f does. The pass
# used to look its backend and protected items up after its group loops had
# given every file of theirs an execute bit, so a file already bound for a
# final state in _sbpFinal (the caller's) counts as found before it has one.
_sbp_find_item() {
  local _sbpD=""
  local _sbpC=""
  local _sbpR=""
  local IFS=:
  for _sbpD in ${PATH}; do
    _sbpC="${_sbpD:-.}/${1}"
    [ -f "${_sbpC}" ] || continue
    _sbpR=$(readlink -f -- "${_sbpC}" 2> /dev/null) || _sbpR="${_sbpC}"
    if [ -x "${_sbpC}" ] || [ -n "${_sbpFinal["${_sbpR}"]+x}" ]; then
      echo "${_sbpR}"
    fi
  done
}
_sbp_regroup() {
  if [ -n "${3}" ]; then
    chown "${3}:${2}" "${1}" &> /dev/null
  else
    chgrp "${2}" "${1}" &> /dev/null
  fi
}
#
# One file to its final group, owner (when $4 names one) and mode. Of the two
# moves, the one after which a member of only one of the two groups still has
# what both states give it goes first; where neither order keeps that, the
# mode first gains the bits of both. No file is ever less usable than both
# where it starts and where it ends. A file another of its names (a hard
# link) has settled in this pass is left: the caller's _sbpDone holds them.
_sbp_settle() {
  local _sbpF="${1}"
  local _sbpG="${2}"
  local _sbpM="${3}"
  local _sbpO="${4}"
  local _sbpCu=""
  local _sbpCg=""
  local _sbpCm=""
  local _sbpGs=0
  local _sbpOs=0
  local _sbpGe=0
  local _sbpOe=0
  local _sbpId=""
  read -r _sbpId _sbpCu _sbpCg _sbpCm < <(stat -c '%d:%i %U %G %a' -- "${_sbpF}" 2> /dev/null)
  [[ "${_sbpCm}" =~ ^[0-7]+$ ]] || return 0
  if [ -n "${_sbpId}" ] && declare -p _sbpDone &> /dev/null; then
    [ -z "${_sbpDone["${_sbpId}"]+x}" ] || return 0
    _sbpDone["${_sbpId}"]=1
  fi
  if [ "${_sbpCg}" = "${_sbpG}" ] \
    && { [ -z "${_sbpO}" ] || [ "${_sbpCu}" = "${_sbpO}" ]; }; then
    [ "${_sbpCm}" = "${_sbpM}" ] || chmod "${_sbpM}" "${_sbpF}" &> /dev/null
    return 0
  fi
  _sbpGs=$(( (8#${_sbpCm} >> 3) & 7 ))
  _sbpOs=$(( 8#${_sbpCm} & 7 ))
  _sbpGe=$(( (8#${_sbpM} >> 3) & 7 ))
  _sbpOe=$(( 8#${_sbpM} & 7 ))
  if (( ((_sbpOs & _sbpGe) & ~_sbpGs) == 0 && ((_sbpGs & _sbpOe) & ~_sbpOs) == 0 )); then
    _sbp_regroup "${_sbpF}" "${_sbpG}" "${_sbpO}"
    [ "${_sbpCm}" = "${_sbpM}" ] || chmod "${_sbpM}" "${_sbpF}" &> /dev/null
  elif (( ((_sbpOs & _sbpGe) & ~_sbpOe) == 0 && ((_sbpGs & _sbpOe) & ~_sbpGe) == 0 )); then
    chmod "${_sbpM}" "${_sbpF}" &> /dev/null
    _sbp_regroup "${_sbpF}" "${_sbpG}" "${_sbpO}"
  else
    chmod "$(printf '%o' $(( (8#${_sbpCm} | 8#${_sbpM}) & 8#777 )))" "${_sbpF}" &> /dev/null
    _sbp_regroup "${_sbpF}" "${_sbpG}" "${_sbpO}"
    chmod "${_sbpM}" "${_sbpF}" &> /dev/null
  fi
}
#
# Strict Permissions on All Binaries.
_strict_bin_permissions() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _strict_bin_permissions"
  fi

  _BIN_PATHS="/bin \
              /etc/alternatives \
              /opt/php56/bin \
              /opt/php70/bin \
              /opt/php71/bin \
              /opt/php72/bin \
              /opt/php73/bin \
              /opt/php74/bin \
              /opt/php80/bin \
              /opt/php81/bin \
              /opt/php82/bin \
              /opt/php83/bin \
              /opt/php84/bin \
              /opt/php85/bin \
              /opt/php86/bin \
              /sbin \
              /usr/bin \
              /usr/local/bin \
              /usr/local/sbin \
              /usr/sbin"

  for p in ${_BIN_PATHS}; do
    if [ -e "$p" ]; then
      chown root:root $p &> /dev/null
      chmod 711 $p &> /dev/null
    fi
  done
  # Each file's final group, owner and mode is worked out first and reached in
  # one move. The loops this replaces moved group users to root, and only a
  # later loop gave the group back, then took the backend items from users 750
  # back to root 755: for some seconds aegir and every other member of group
  # users could not run php, bash and the rest, and nobody outside it could run
  # the backend items (an upgrade's own master verifies failed with "php:
  # Permission denied"). The end state is the one those loops left: a file of
  # group users, lshellg, www-data, root or staff goes to users 750, a pdf tool
  # and a backend item to root 755, a protected item to root:root 700, the
  # later of these winning.
  local -A _sbpFinal=()
  local _sbpGroups=""
  local _sbpGrp=""
  local _sbpFile=""
  local _sbpItem=""
  for _sbpGrp in users lshellg www-data root staff; do
    if getent group "${_sbpGrp}" > /dev/null 2>&1; then
      _sbpGroups="${_sbpGroups:+${_sbpGroups} -o }-group ${_sbpGrp}"
    fi
  done
  for p in ${_BIN_PATHS}; do
    if [ -e "$p" ] && [ -n "${_sbpGroups}" ]; then
      while IFS= read -r _sbpFile; do
        _sbpFinal["${_sbpFile}"]="users 750"
      done < <(find $p \( ${_sbpGroups} \) ! -perm -4000 ! -perm -2000 -type f)
    fi
  done

  _WEBSERVER_BIN_PATHS="/bin \
                        /etc/alternatives \
                        /sbin \
                        /usr/bin \
                        /usr/local/bin \
                        /usr/local/sbin \
                        /usr/sbin"

  for p in ${_WEBSERVER_BIN_PATHS}; do
    while IFS= read -r _sbpFile; do
      if [ -e "${_sbpFile}" ]; then
        _sbpFinal["${_sbpFile}"]="root 755"
      fi
    done < <(find $p ! -perm -4000 ! -perm -2000 -type f | grep pdf)
  done

  _BACKEND_ITEMS="advdef \
                  advpng \
                  apt \
                  apt-cache \
                  apt-config \
                  apt-get \
                  apt-key \
                  apt-listchanges \
                  apt-mark \
                  aptitude \
                  avconv \
                  bash \
                  chromium \
                  clambc \
                  clamconf \
                  clamd \
                  clamdscan \
                  clamdtop \
                  clamscan \
                  clamsubmit \
                  compass \
                  composer \
                  convert \
                  curl \
                  dash \
                  env \
                  ffmpeg \
                  ffprobe \
                  flvtool2 \
                  freshclam \
                  gem \
                  git \
                  gpg \
                  gpgv \
                  gpgv1 \
                  gpgv2 \
                  gs \
                  id \
                  java \
                  java11 \
                  java17 \
                  java21 \
                  java6 \
                  java7 \
                  java8 \
                  jpegoptim \
                  jpegtran \
                  logger \
                  magick \
                  man-db \
                  mongo \
                  mongod \
                  mongodump \
                  mongoexport \
                  mongofiles \
                  mongoimport \
                  mongooplog \
                  mongoperf \
                  mongorestore \
                  mongos \
                  mongosniff \
                  mongostat \
                  mongotop \
                  newrelic-daemon \
                  node \
                  npm \
                  npx \
                  nrsysmond \
                  optipng \
                  pngcrush \
                  pngquant \
                  redis-server \
                  rrdtool \
                  ruby \
                  sass \
                  sass-convert \
                  scss \
                  valkey-server \
                  wget \
                  which \
                  wkhtmltoimage \
                  wkhtmltoimage-0.12.4 \
                  wkhtmltopdf-0.12.4 \
                  wkhtmltopdf"

  if [ ! -z "${_BACKEND_ITEMS_LIST}" ]; then
    _BACKEND_ITEMS="${_BACKEND_ITEMS} ${_BACKEND_ITEMS_LIST}"
  fi
  for i in ${_BACKEND_ITEMS}; do
    while IFS= read -r _sbpItem; do
      if [ -e "${_sbpItem}" ]; then
        _sbpFinal["${_sbpItem}"]="root 755"
      fi
    done < <(_sbp_find_item "${i}" | sort -u)
  done

  _PROTECTED_ITEMS="backboa \
                    barracuda \
                    boa \
                    clamconf \
                    fix-drupal-platform-ownership.sh \
                    fix-drupal-platform-permissions.sh \
                    fix-drupal-site-ownership.sh \
                    fix-drupal-site-permissions.sh \
                    named \
                    octopus \
                    redis-benchmark \
                    redis-check-aof \
                    redis-check-dump \
                    redis-cli \
                    rkhunter \
                    sftp-admin \
                    sftp-kill \
                    sftp-state \
                    sftp-user \
                    sftp-verif \
                    sftp-who \
                    syncpass \
                    valkey-benchmark \
                    valkey-check-aof \
                    valkey-check-dump \
                    valkey-cli"

  for i in ${_PROTECTED_ITEMS}; do
    while IFS= read -r _sbpItem; do
      if [ -e "${_sbpItem}" ]; then
        _sbpFinal["${_sbpItem}"]="root 700 root"
      fi
    done < <(_sbp_find_item "${i}" | sort -u)
  done
  # The cache's protected check tools (redis-check-aof, valkey-check-aof)
  # are links to its server, which the lines below set back to root:root
  # 755: it goes there straight.
  _sbpItem=$(readlink -f -- /usr/bin/redis-server 2> /dev/null)
  if [ -n "${_sbpItem}" ] && [ -n "${_sbpFinal["${_sbpItem}"]+x}" ]; then
    _sbpFinal["${_sbpItem}"]="root 755 root"
  fi
  # One move per file, not per name: git's builtins are hard links of
  # /usr/local/bin/git. A file takes the strongest of its names' rules, as
  # the later loop won before: those settle first, and _sbp_settle passes
  # over a file another name has settled.
  local -A _sbpDone=()
  local _sbpRule=""
  for _sbpRule in "root 755 root" "root 700 root" "root 755" "users 750"; do
    for _sbpFile in "${!_sbpFinal[@]}"; do
      [ "${_sbpFinal["${_sbpFile}"]}" = "${_sbpRule}" ] || continue
      # word split on purpose: the group, the mode and the owner, if one
      _sbp_settle "${_sbpFile}" ${_sbpRule}
    done
  done

  # chown clears the setuid bit, and no session starts without it: touch
  # the shell only when it is not already as wanted.
  if [ "$(stat -L -c '%a %U:%G' /usr/bin/mysecureshell 2> /dev/null)" != "4755 root:root" ]; then
    chown root:root /usr/bin/mysecureshell
    chmod 4755 /usr/bin/mysecureshell
  fi

  chown root:root /usr/bin/redis-server
  chmod 755 /usr/bin/redis-server

  if [ -e "/bin/ping" ]; then
    _PING_TEST=$(ls -la /bin/ping | grep rwsr-xr-x 2>&1)
    if [ -z "${_PING_TEST}" ]; then
      chown root:root /bin/ping
      chmod 4755 /bin/ping
    fi
  fi

  # websh doubles as /bin/sh: never overwrite it in place (a pass killed
  # mid-copy would leave a truncated file the sentinel test still accepts);
  # stage the copy beside it and rename, the way _fetch_versioned does.
  if cp -af ${_bldPth}/aegir/tools/bin/websh /opt/local/bin/.websh.new; then
    chmod 755 /opt/local/bin/.websh.new
    chown root:root /opt/local/bin/.websh.new
    mv -f /opt/local/bin/.websh.new /opt/local/bin/websh
  else
    rm -f /opt/local/bin/.websh.new
  fi
  # the mode and owner of the live file are re-asserted on every pass,
  # copy or no copy, as before
  chmod 755 /opt/local/bin/websh
  chown root:root /opt/local/bin/websh
  chown root:root /etc/passwd*
  chmod 644 /etc/passwd*
  chown root:shadow /etc/shadow*
  chmod 640 /etc/shadow*
}

#
# Whether this run is part of a major OS upgrade, which keeps AppArmor off
# across its passes, whether a marker file or an operator's answer started it.
_apparmor_os_upgrade_on() {
  local _hop
  [ "${_RUNNING_MAJOR_OS_UPGRADE}" = "YES" ] && return 0
  for _hop in excalibur daedalus chimaera beowulf; do
    [ -e "/root/.run-to-${_hop}.cnf" ] && return 0
  done
  return 1
}

#
# The EXIT trap of a barracuda run until its AppArmor step is done.
_apparmor_back_on_barracuda_exit() {
  trap '' HUP INT TERM PIPE
  if _apparmor_os_upgrade_on; then
    _apparmor_mysql_complain off
  else
    # Ended while it put a first mode on, or took the last one off: none is
    # applied, so none stays loaded.
    if [ "${_aaOffInThisRun}" = "YES" ] && [ -z "${_aaMode}" ] \
      && grep -q . /sys/kernel/security/apparmor/profiles 2> /dev/null; then
      _apparmor_unload
    fi
    _turn_on_apparmor_after_octopus
  fi
  # Stopped while it restarted Valkey: with none running the watchdog may start
  # it at once, not only when the marker has grown old. One that runs may still
  # write its cache on its way down and answer no probe: the marker stays, or a
  # heal would cut that short. Asked last, when most saves are over.
  if [ "${_aaValkeyHeld}" = "YES" ] && ! pgrep -x valkey-server > /dev/null 2>&1; then
    rm -f /run/valkey_restart_running.pid
  fi
}

#
# Take AppArmor out of the way of this run. Where a mode is chosen the profiles
# stay loaded, in complain mode, and every daemon stays under its own, whatever
# restarts meanwhile included. What comes before this step runs in the chosen
# mode, the full package upgrade among it, and so does a program whose package
# loads its profile again, MySQL aside, until the next _apparmor_aside. The
# profiles are unloaded where no mode is chosen, in a major OS upgrade and the
# first pass after it, which replace every package, and when complain mode could
# not be set.
_turn_off_apparmor_temporarily() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _turn_off_apparmor_temporarily"
  fi
  _apparmor_start
  _isAppArmOn=N
  _apparmor_in_kernel && _isAppArmOn=Y
  # A setting that names no mode changes nothing: with none applied and nothing
  # loaded there is nothing to take off. Profiles BOA never put there, a package's
  # own, are still unloaded for the run, as wherever no mode is applied: an
  # install by a mistyped setting would meet them in force.
  [ "${_aaAsked}" = "undecided" ] && [ -z "${_aaMode}" ] \
    && ! grep -q . /sys/kernel/security/apparmor/profiles 2> /dev/null && return 0
  if [ "${_isAppArmOn}" = "Y" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "ARMR: Turning off AppArmor temporarily..."
    fi
    # Only the AppArmor step near the end of the run restores it, so every way
    # out before that step owes the switch back.
    _aaOffInThisRun=YES
    _aaKeptInThisRun=NO
    trap _apparmor_back_on_barracuda_exit EXIT
    if _apparmor_mode_chosen && ! _apparmor_os_upgrade_on; then
      _apparmor_window begin barracuda
      if [ ! -e "/root/.run_post_major_os_upgrade.info" ] \
        || [ -e "/root/.completed_post_major_os_upgrade.info" ]; then
        _apparmor_load_complain && _aaKeptInThisRun=YES
      fi
      _apparmor_mysql_complain on
    fi
    if [ "${_aaKeptInThisRun}" != "YES" ]; then
      rm -rf /var/cache/apparmor/* &> /dev/null
      _apparmor_unload
    fi
  fi
}

#
# valkey-cli as root, over the socket when there is one.
_valkey_root_cli() {
  local _psw="${1}"
  local _args=()
  shift
  [ -S "/run/valkey/valkey.sock" ] && _args+=(-s /run/valkey/valkey.sock)
  [ -n "${_psw}" ] && _args+=(-a "${_psw}" --no-auth-warning)
  timeout 60 valkey-cli "${_args[@]}" "$@" 2> /dev/null
}

#
# One of Valkey's settings, read from the server: a reply that does not name
# the setting asked for is none, never an empty value.
_valkey_conf_get() {
  local _r
  _r=$(_valkey_root_cli "${1}" CONFIG GET "${2}")
  [ "$(sed -n 1p <<< "${_r}")" = "${2}" ] || return 1
  sed -n 2p <<< "${_r}"
}

#
# A Valkey that runs outside its profile takes it again only as a new process: a
# reload does not do it. This Valkey is a
# cache that saves nothing, so a plain restart would start every site's cache
# empty: it saves on its way down, the new process loads that, and the saved
# copy goes after the start, so no later start reads a stale one. While it
# runs, the marker below keeps the Valkey watchdog from healing: a large
# cache's save blocks every probe for as long as it takes to write, and a
# restart then would kill it mid-save. Settings it cannot read, or a save it
# refuses, leave it running as it was, unconfined until its next restart.
# $1 is the mode the kernel holds its profile in, enforce or complain.
_valkey_back_under_profile() {
  local _pid _psw _save _aof _dir _dbf _out _i _lab
  local _own="/usr/bin/valkey-server (${1:-enforce})"
  local _mark=/run/valkey_restart_running.pid
  [ -x "/etc/init.d/valkey-server" ] || return 0
  _pid=$(pgrep -xo valkey-server)
  [ -n "${_pid}" ] || return 0
  _lab=$(tr -d '\000' 2> /dev/null < "/proc/${_pid}/attr/current")
  [ "${_lab}" = "unconfined" ] || return 0
  grep -qxF "${_own}" \
    /sys/kernel/security/apparmor/profiles 2> /dev/null || return 0
  _psw=$(grep -m1 "^user default on >" /etc/valkey/valkey.conf 2> /dev/null \
    | sed "s/.*>//; s/ .*//")
  if ! _save=$(_valkey_conf_get "${_psw}" save) \
    || ! _aof=$(_valkey_conf_get "${_psw}" appendonly) \
    || ! _dir=$(_valkey_conf_get "${_psw}" dir) \
    || ! _dbf=$(_valkey_conf_get "${_psw}" dbfilename) \
    || [ -z "${_dir}" ] || [ -z "${_dbf}" ]; then
    _msg "ALRT: Valkey's settings could not be read, it runs unconfined until its next restart"
    return 1
  fi
  _aaValkeyHeld=YES
  touch "${_mark}"
  _out=$(_valkey_root_cli "${_psw}" SHUTDOWN SAVE)
  if [[ "${_out}" =~ ERR ]]; then
    rm -f "${_mark}"
    _aaValkeyHeld=NO
    _msg "ALRT: Valkey refused to save and stop, it runs unconfined until its next restart"
    return 1
  fi
  # A large cache takes its time to write: wait for the save, not a minute.
  for _i in $(seq 1 900); do
    kill -0 "${_pid}" 2> /dev/null || break
    sleep 1
  done
  if kill -0 "${_pid}" 2> /dev/null; then
    rm -f "${_mark}"
    _aaValkeyHeld=NO
    _msg "ALRT: Valkey did not stop within 15 minutes of its save, left as it is"
    return 1
  fi
  _mrun "service valkey-server start"
  for _i in $(seq 1 600); do
    [ "$(_valkey_root_cli "${_psw}" PING)" = "PONG" ] && break
    sleep 1
  done
  if [ -z "${_save}" ] && [ "${_aof}" != "yes" ]; then
    rm -f "${_dir}/${_dbf}"
  fi
  rm -f "${_mark}"
  _aaValkeyHeld=NO
  _pid=$(pgrep -xo valkey-server)
  _lab=$(tr -d '\000' 2> /dev/null < "/proc/${_pid:-0}/attr/current")
  if [ "${_lab}" = "${_own}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "ARMR: Valkey runs under its profile again, its cache kept"
    fi
  else
    _msg "ALRT: Valkey came back as ${_lab:-nothing}, not under its profile"
  fi
}

#
# Whether a running process of a program ($1, its path) is outside every profile
# while the kernel holds one of that name. With $2 only the program's main
# process counts, the one init adopted: the workers of a PHP-FPM that was
# reloaded finish their requests as they were.
_apparmor_outside() {
  local _p _x _lab
  grep -qE "^${1//./\\.} \((enforce|complain)\)$" \
    /sys/kernel/security/apparmor/profiles 2> /dev/null || return 1
  for _p in $(pgrep -x "$(basename "${1}" | cut -c1-15)"); do
    _x=$(readlink "/proc/${_p}/exe" 2> /dev/null)
    [ "${_x% (deleted)}" = "${1}" ] || continue
    if [ -n "${2}" ] \
      && [ "$(awk '/^PPid:/ { print $2 }' "/proc/${_p}/status" 2> /dev/null)" != "1" ]; then
      continue
    fi
    _lab=$(tr -d '\000' 2> /dev/null < "/proc/${_p}/attr/current")
    [ "${_lab}" = "unconfined" ] && return 0
  done
  return 1
}

#
# Bring back under its profile each daemon that runs outside it: one started
# while nothing was loaded, before a first activation or in a run that unloaded
# the profiles. Loading a profile takes in no running process, only a new one
# enters it. A daemon already under its profile is not touched, nor is one that
# does not run, so nothing a box holds stopped on purpose starts here. MySQL is
# restarted in enforce mode alone, and never on a replication standby or a
# proxy: where it is left, the report names it.
_apparmor_daemons_back() {
  local _md="${_aaMode:-enforce}" _e _i _svc _left=""
  local _ftpI=/usr/local/sbin/pure-config.pl
  local _ftpC=/usr/local/etc/pure-ftpd.conf
  local _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _apparmor_daemons_back"
  fi
  # First, since it takes the web tier down with it: Nginx and PHP-FPM then
  # come back under their profiles by themselves.
  if [ "${_md}" = "enforce" ] \
    && [ ! -e "/root/.standby.cnf" ] \
    && [ ! -e "/root/.proxy.cnf" ] \
    && _apparmor_outside /usr/sbin/mysqld; then
    _msg "ARMR: Restarting MySQL, it ran outside its AppArmor profile"
    _mrun "bash /var/xdrago/move_sql.sh"
    wait
  fi
  # A held web tier is the Nginx watchdog's to take down, never ours to restart.
  if { [ ! -e "/root/.standby.cnf" ] \
    || [ -e "/root/.standby.serve.cnf" ] \
    || [ -e "/var/log/boa/.standby_promoted.pid" ]; } \
    && _apparmor_outside /usr/sbin/nginx; then
    _msg "ARMR: Restarting Nginx, it ran outside its AppArmor profile"
    _mrun "service nginx restart"
    _nginx_restart_report
  fi
  # A reload starts the master anew and gives a request BOA's
  # process_control_timeout, five seconds, to finish.
  for _e in ${_PHP_V}; do
    if _apparmor_outside "/opt/php${_e}/sbin/php-fpm" main; then
      _msg "ARMR: Reloading PHP-FPM ${_e}, it ran outside its AppArmor profile"
      _php_fpm_reload_say "${_e}"
    fi
  done
  _valkey_back_under_profile "${_md}"
  if _apparmor_outside /usr/sbin/unbound; then
    _msg "ARMR: Restarting Unbound, it ran outside its AppArmor profile"
    _mrun "pkill -u unbound -x unbound"
    _mrun "service unbound restart"
  fi
  if [ ! -e "/root/.standby.cnf" ] \
    && [ -x "${_ftpI}" ] && [ -f "${_ftpC}" ] \
    && _apparmor_outside /usr/local/sbin/pure-ftpd; then
    _msg "ARMR: Restarting Pure-FTPd, it ran outside its AppArmor profile"
    _mrun "killall -9 pure-ftpd"
    ${_ftpI} ${_ftpC} &> /dev/null
  fi
  if _apparmor_outside /usr/sbin/rsyslogd; then
    _msg "ARMR: Restarting rsyslog, it ran outside its AppArmor profile"
    _mrun "killall rsyslogd"
    _mrun "service rsyslog restart"
  fi
  for _svc in clamav-daemon:/usr/sbin/clamd \
    clamav-freshclam:/usr/bin/freshclam \
    newrelic-daemon:/usr/bin/newrelic-daemon; do
    if [ -x "/etc/init.d/${_svc%%:*}" ] && _apparmor_outside "${_svc#*:}"; then
      _msg "ARMR: Restarting ${_svc%%:*}, it ran outside its AppArmor profile"
      _mrun "service ${_svc%%:*} restart"
    fi
  done
  # A reloaded PHP-FPM master is the same process until it starts itself anew.
  for _i in $(seq 1 15); do
    _left=""
    for _e in ${_PHP_V}; do
      _apparmor_outside "/opt/php${_e}/sbin/php-fpm" main && _left="${_left} php${_e}-fpm"
    done
    [ -z "${_left}" ] && break
    sleep 1
  done
  for _e in /usr/sbin/nginx /usr/bin/valkey-server /usr/sbin/unbound \
    /usr/local/sbin/pure-ftpd /usr/sbin/rsyslogd /usr/sbin/clamd \
    /usr/bin/freshclam /usr/bin/newrelic-daemon; do
    _apparmor_outside "${_e}" && _left="${_left} $(basename "${_e}")"
  done
  if [ -n "${_left}" ]; then
    _msg "ALRT: Outside their AppArmor profiles until their next restart:${_left}"
  fi
  if _apparmor_outside /usr/sbin/mysqld; then
    _msg "NOTE: MySQL runs outside its AppArmor profile until its next restart"
  fi
}

#
# AppArmor judges the path a link resolves to: with /var/lib/mysql a link onto
# a folder of the attached mount, the MySQL profiles allow that folder through
# their local include. Each local file is always there (a profile names it):
# BOA's lines sit between its markers, anything else in it is left as it is,
# and a real folder at the path leaves no BOA lines. Prints CHANGED when a
# file changed. Kept in step with the copy in move_sql.sh.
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

#
# Write down what this pass applied, once, as soon as it holds: a run that is ended
# later must not leave a mode nobody knows of.
_apparmor_applied() {
  [ "${_aaWritten}" = "$$" ] && return 0
  _aaWritten=$$
  # Nobody wrote OFF, and yet a mode the setting had switched on goes: a lost
  # line does the same, so it is said in the one pass that does it.
  if [ "${_aaFrom}" = "markers" ] && [ "${_aaDoneFrom}" = "setting" ] && [ "${_aaWasOn}" = "YES" ]; then
    case "${_aaDone}:${_aaAsked}" in
      enforce:off|enforce:none|complain:off|complain:none)
        _msg "ALRT: AppArmor was in ${_aaDone} mode by _APPARMOR_MODE, which ${_barCnf} has no value for now: this pass switched it off. Set the mode again, or OFF to keep it off"
        ;;
    esac
  fi
  case "${_aaDone}:${_aaDoneFrom}:${_aaAsked}:${_aaFrom}" in
    off:setting:enforce:markers|off:setting:complain:markers)
      _msg "NOTE: _APPARMOR_MODE was OFF and ${_barCnf} has no value for it now: the marker files switch AppArmor on"
      ;;
  esac
  _apparmor_record "${_aaAsked}" "${_aaFrom}"
}

#
# Sync AppArmor profiles, and put the mode asked for on. A run that is ended before
# that mode is in force comes back in the applied one, so _aaMode changes here.
_sync_apparmor_profiles() {
  local _new=""
  case "${_aaAsked}" in enforce|complain) _new="${_aaAsked}" ;; esac
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sync_apparmor_profiles"
  fi
  _apparmor_mysql_complain off
  if [ "${_isAppArmOn}" = "Y" ] || [ -d "/etc/apparmor.d" ]; then
    _msg "ARMR: All profiles will be updated now..."
    if [ -d "/etc/apparmor.d" ]; then
      _backArmr="/var/backups/apparmor/"
      [ ! -e "${_backArmr}" ] && mkdir -p ${_backArmr}
      _profArmList="avahi \
                    cacher \
                    dnsmasq \
                    dovecot \
                    dpkg \
                    haveged \
                    identd \
                    irssi \
                    klogd \
                    lsb_release \
                    mdnsd \
                    modprobe \
                    nmbd \
                    nscd \
                    php-fpm \
                    pidgin \
                    samba \
                    scanner \
                    smb \
                    syslog \
                    tcpdump \
                    totem \
                    traceroute \
                    usr.bin.redis-server \
                    usr.sbin.sshd"
      for _profArm in ${_profArmList}; do
        mv -f /etc/apparmor.d/*${_profArm}* ${_backArmr} &> /dev/null
      done
      # The profiles of the AppArmor packages themselves are for programs a BOA
      # box does not run, many written to stay unconfined: aa-enforce over the
      # whole folder would confine those programs by rules never meant to. Not
      # unix-chkpwd: the authentication abstraction sends PAM's helper to it.
      for _profArm in $(dpkg -L apparmor apparmor-profiles 2> /dev/null \
        | grep -E '^/etc/apparmor\.d/[^/]+$' | grep -v '/unix-chkpwd$'); do
        [ -f "${_profArm}" ] && mv -f "${_profArm}" ${_backArmr} &> /dev/null
      done
      cp -af ${_locCnf}/apparmor/* /etc/apparmor.d/
      # the MySQL profiles include their local file: it must be there, with
      # the folder a link at /var/lib/mysql names, before any of them is read
      _apparmor_mysql_local > /dev/null
      # BOA's dhclient profile takes the name its package uses on this system:
      # with two files for one program aa-enforce and aa-complain refuse the set.
      if [ -e "/etc/apparmor.d/usr.sbin.dhclient" ]; then
        mv -f /etc/apparmor.d/sbin.dhclient /etc/apparmor.d/usr.sbin.dhclient
      fi
      if [ -d "/etc/apparmor.d/disable" ]; then
        cp -af /etc/apparmor.d/*ssh* /etc/apparmor.d/disable/ &> /dev/null
      fi
      # The AppArmor parser of these systems does not know these two capabilities and
      # refuses the whole profile for them. Their kernels cannot use quic_bpf anyway.
      if [ "${_OS_CODE}" = "beowulf" ] || [ "${_OS_CODE}" = "buster" ]; then
        sed -i -e '/^  capability bpf,$/d' -e '/^  capability perfmon,$/d' \
          /etc/apparmor.d/usr.sbin.nginx &> /dev/null
      fi
      # Before the kernel has AppArmor no tool can set a mode, and the next boot
      # loads these files as they stand, so the chosen mode is written into them:
      # enforce takes the complain flag off, and for anything else BOA's FPM
      # profiles, the only ones that ship with no mode, get it. With the kernel on
      # it is done before they are loaded too: the daemons are under them, and a
      # mode the file does not mean would hold until the tool below has gone
      # through the whole set.
      if [ "${_isAppArmOn}" != "Y" ] || [ -n "${_new}" ]; then
        if [ "${_new}" = "enforce" ]; then
          find /etc/apparmor.d/ -maxdepth 1 -mindepth 1 -type f \
            -exec sed -i 's/ flags=(complain)//' {} + &> /dev/null
        else
          sed -i 's/flags=(attach_disconnected)/flags=(attach_disconnected, complain)/' \
            /etc/apparmor.d/opt.php*.sbin.php-fpm &> /dev/null
        fi
      fi
    fi
    if [ ! -e "/root/.run-to-excalibur.cnf" ] \
      && [ ! -e "/root/.run-to-daedalus.cnf" ] \
      && [ ! -e "/root/.run-to-chimaera.cnf" ] \
      && [ ! -e "/root/.run-to-beowulf.cnf" ]; then
      _msg "WAIT: This may take a while, please wait..."
    fi
    for _proFile in `find /etc/apparmor.d/ -maxdepth 1 -mindepth 1 -type f | sort`; do
      _profName=$(echo ${_proFile} | cut -d'/' -f4 | awk '{ print $1}' 2>&1)
      if [ ! -z "${_isAppArmorComplain}" ] \
        && [ -x "${_isAppArmorComplain}" ]; then
        if [ ! -e "/root/.run-to-excalibur.cnf" ] \
          && [ ! -e "/root/.run-to-daedalus.cnf" ] \
          && [ ! -e "/root/.run-to-chimaera.cnf" ] \
          && [ ! -e "/root/.run-to-beowulf.cnf" ]; then
          if [ "${_isAppArmOn}" = "Y" ]; then
            _mrun "apparmor_parser -Q /etc/apparmor.d/${_profName}"
          fi
        fi
      fi
      chmod 644 ${_proFile}
    done
    _auditdOld="$(cat /etc/audit/auditd.conf 2> /dev/null)"
    if [ -e "/etc/audit/auditd.conf" ]; then
      if [ "${_DISABLE_AUDITD_LOGS}" = "YES" ] \
        || [ -e "/root/.disable.auditd.logs.cnf" ]; then
        sed -i "s/^write_logs =.*/write_logs = no/g" /etc/audit/auditd.conf
      else
        sed -i "s/^write_logs =.*/write_logs = yes/g" /etc/audit/auditd.conf
      fi
      _AUDITD_CNF_LOC_TEST=$(grep "local_events" /etc/audit/auditd.conf 2>&1)
      if [[ ! "${_AUDITD_CNF_LOC_TEST}" =~ "local_events" ]]; then
        echo "local_events = yes" >> /etc/audit/auditd.conf
      fi
      _AUDITD_CNF_WRT_TEST=$(grep "write_logs" /etc/audit/auditd.conf 2>&1)
      if [[ ! "${_AUDITD_CNF_WRT_TEST}" =~ "write_logs" ]]; then
        echo "write_logs = yes" >> /etc/audit/auditd.conf
      fi
    fi
    # A pass with no mode chosen takes AppArmor and auditd out of the boot
    # order (the last arm below); a mode chosen later puts them back, or the
    # next boot loads no profile at all and nothing says so.
    if [ -n "${_new}" ]; then
      _apparmor_boot_links
    fi
    if [ "${_isAppArmOn}" = "Y" ]; then
      if [ -n "${_new}" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "ARMR: Activating AppArmor in the ${_new} mode"
        fi
        rm -rf /var/cache/apparmor/* &> /dev/null
        if [ -x "/etc/init.d/apparmor" ]; then
          service apparmor restart &> /dev/null
        fi
        # A restart loses what is logged meanwhile: only for a new setting, or
        # when it does not run.
        if [ -x "/etc/init.d/auditd" ]; then
          if ! pgrep -x auditd > /dev/null 2>&1 \
            || [ "${_auditdOld}" != "$(cat /etc/audit/auditd.conf 2> /dev/null)" ]; then
            service auditd restart &> /dev/null
          fi
        fi
        apparmor_parser -r /etc/apparmor.d/* &> /dev/null
        _apparmor_set_mode "${_new}"
        _aaMode="${_new}"
        _apparmor_applied
        # Nothing was unloaded, so what no file names any more is still loaded,
        # and so are the children the run's complain mode made.
        _apparmor_drop_unnamed
        _apparmor_drop_learning_children
        # The mode is back: what is logged from here on is not this run's.
        _apparmor_window end
      else
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "ARMR: Deactivating AppArmor using aa-teardown"
        fi
        rm -rf /var/cache/apparmor/* &> /dev/null
        apparmor_parser -r /etc/apparmor.d/* &> /dev/null
        aa-complain /etc/apparmor.d/* &> /dev/null
        if [ -x "/etc/init.d/apparmor" ]; then
          service apparmor stop &> /dev/null
          update-rc.d -f apparmor remove &> /dev/null
        fi
        if [ -x "/etc/init.d/auditd" ]; then
          service auditd stop &> /dev/null
          update-rc.d -f auditd remove &> /dev/null
        fi
        if [ -x "/usr/sbin/aa-teardown" ]; then
          aa-teardown &> /dev/null
        fi
        _aaMode=""
        _apparmor_applied
      fi
    else
      # The coming boot loads the files in the mode they carry now.
      _aaMode="${_new}"
      _apparmor_applied
    fi
  fi
}

#
# Say what failed: an ALRT the first time, and a NOTE for as long as it lasts, for
# an ALRT has every upgrade reported as failed. What was said is kept under the
# name in the first argument until _apparmor_alarm_over takes that name out.
_apparmor_alarm() {
  local _said=/etc/boa/control/apparmor.alarms
  if grep -qxF "${1}" "${_said}" 2> /dev/null; then
    _msg "NOTE: ${2}"
    return 0
  fi
  mkdir -p /etc/boa/control 2> /dev/null
  { echo "${1}" >> "${_said}"; } 2> /dev/null
  _msg "ALRT: ${2}"
}

_apparmor_alarm_over() {
  local _said=/etc/boa/control/apparmor.alarms
  [ -e "${_said}" ] || return 0
  sed -i "/^${1}$/d" "${_said}" &> /dev/null
  [ -s "${_said}" ] || rm -f "${_said}"
}

#
# The line for off that this pass wants, in _aaOffLine. With apparmor=0 alone
# Debian's kernel starts SELinux and TOMOYO in AppArmor's place. No policy comes with
# them, so they protect nothing and are asked at every look-up of a path all the same.
# security=none keeps both out and leaves landlock, yama and lockdown where they
# are. Not where an owner uses one of the two: the packages that set it up bring
# /etc/selinux/config or /etc/tomoyo, and no stock system has either. Nor where a
# file of his names the kernel's modules; _aaOffWhy says which it was. And only on
# the systems whose kernels were seen to take it.
_apparmor_off_line() {
  local _f
  _aaOffWhy=""
  _aaOffLine='GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT apparmor=0"'
  case "${_OS_CODE}" in daedalus|excalibur) ;; *) return 0 ;; esac
  for _f in /etc/selinux/config /etc/tomoyo; do
    [ -e "${_f}" ] || continue
    _aaOffWhy="${_f} is on this server"
    return 0
  done
  for _f in /etc/default/grub /etc/default/grub.d/*.cfg; do
    [ -f "${_f}" ] && [ "${_f##*/}" != "apparmor.cfg" ] || continue
    grep -v '^[[:space:]]*#' "${_f}" 2> /dev/null \
      | grep -qE "(^|[[:space:]\"'=])(security|lsm)=" || continue
    _aaOffWhy="${_f} names security= or lsm="
    return 0
  done
  _aaOffLine='GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT apparmor=0 security=none"'
}

#
# Write BOA's kernel parameter, 1 or 0, in its own file and have the boot loader
# take it over. That file says what was written last. What fails is said: without
# the parameter in the boot loader's file no boot changes anything. A guest that
# has no such file is not started by GRUB, which is a state and no failure.
_apparmor_grub_write() {
  local _cfg=/boot/grub/grub.cfg
  local _set="apparmor=${1}" _line _out _rc
  _apparmor_alarm_over "parameter$((1 - ${1}))"
  if [ "${1}" = "1" ]; then
    _set="apparmor=1 security=apparmor"
    _line="GRUB_CMDLINE_LINUX_DEFAULT=\"\$GRUB_CMDLINE_LINUX_DEFAULT ${_set}\""
  else
    _apparmor_off_line
    _line="${_aaOffLine}"
  fi
  # What the file held when this boot came up has to be known before it changes.
  _apparmor_boot_owed
  mkdir -p /etc/default/grub.d
  echo "${_line}" > /etc/default/grub.d/apparmor.cfg
  if ! command -v update-grub > /dev/null 2>&1; then
    [ -e "${_cfg}" ] || return 0
    _apparmor_alarm "parameter${1}" "update-grub is missing, ${_cfg} does not get ${_set}"
    return 1
  fi
  _out=$(update-grub 2>&1)
  _rc=$?
  [ -n "${_LOG_INFO}" ] && echo "${_out}" >> "${_LOG_INFO}"
  [ -e "${_cfg}" ] || return 0
  if [ "${_rc}" != "0" ]; then
    _apparmor_alarm "parameter${1}" "update-grub failed (exit ${_rc}), ${_cfg} does not get ${_set}: $(tail -n 1 <<< "${_out}" | cut -c1-120)"
    return 1
  fi
  _apparmor_boot_owed
  if [ "${_aaNext}" = "${1}" ]; then
    _apparmor_alarm_over "parameter${1}"
    return 0
  fi
  _apparmor_alarm "parameter${1}" "${_cfg} does not hold apparmor=${1} after update-grub, another file in /etc/default may set it"
  return 1
}

#
# Manage AppArmor.
_if_install_apparmor() {
  local _PKG _pkgs=NO _audit=NO _write=NO _miss=""
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_apparmor"
  fi
  ###--------------------###
  # An installer older than this library comes here by the marker files alone.
  _apparmor_start
  case "${_aaAsked}" in enforce|complain|none) ;; *) return 0 ;; esac
  _isAppArmorGrubFile="/etc/default/grub.d/apparmor.cfg"
  _isAppArmorComplain="$(which aa-complain)"
  _isAppArmorStatus="$(which aa-status)"
  _isAppArmOn=N
  _apparmor_in_kernel && _isAppArmOn=Y
  # Each part of the work goes by what is missing: a kernel that does not take
  # the parameter would otherwise have it all done again by every pass.
  [ -z "${_isAppArmorComplain}" ] && _pkgs=YES
  [ -z "${_isAppArmorStatus}" ] && _pkgs=YES
  grep -q "apparmor=1 security=apparmor" "${_isAppArmorGrubFile}" 2> /dev/null || _write=YES
  if [ "${_isAppArmOn}" != "Y" ]; then
    for _PKG in apparmor apparmor-utils apparmor-notify apparmor-profiles; do
      _pkg_installed "${_PKG}" || _pkgs=YES
    done
  fi
  # A kernel that has AppArmor may have it by itself, so only a file that says no
  # is written again there; the coming boot would come without it.
  _apparmor_boot_owed
  if [ -e "/boot/grub/grub.cfg" ]; then
    case "${_isAppArmOn}:${_aaNext}" in Y:0|N:|N:0) _write=YES ;; esac
  fi
  if [ "${_pkgs}" = "YES" ] || [ "${_write}" = "YES" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "ARMR: The system AppArmor and auditd will be installed now, however..."
      _msg "ARMR: ...it will become active only after you reboot this server"
      _msg "ARMR: Use 'boa reboot' command for optimized reboot"
      _msg "WAIT: This may take a while, please wait..."
    fi
  fi
  if [ "${_pkgs}" = "YES" ]; then
    for _PKG in apparmor apparmor-utils apparmor-notify apparmor-profiles; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
    for _PKG in apparmor apparmor-utils; do
      _pkg_installed "${_PKG}" || _miss="${_miss} ${_PKG}"
    done
    # Without them a boot would start AppArmor with nothing to load: no mode is
    # applied, and the run comes back in the one that was.
    if [ -n "${_miss}" ]; then
      _apparmor_alarm packages "AppArmor is not set up, these packages could not be installed:${_miss}. The next barracuda upgrade tries again"
      return 1
    fi
  fi
  _apparmor_alarm_over packages
  # auditd by itself, whatever the kernel has: AppArmor works without it, and what
  # it refuses is then hardly recorded. No other package is looked at for its sake,
  # and a server kept without a mode has no use for it once the kernel has AppArmor.
  if ! _pkg_installed auditd && { [ "${_aaAsked}" != "none" ] || [ "${_isAppArmOn}" != "Y" ]; }; then
    _mrun "${_INSTAPP} auditd"
    if _pkg_installed auditd; then
      _audit=YES
    else
      _apparmor_alarm auditd "The package auditd could not be installed, AppArmor goes without it. The next barracuda upgrade tries again"
    fi
  fi
  _pkg_installed auditd && _apparmor_alarm_over auditd
  _isAppArmOn=N
  _apparmor_in_kernel && _isAppArmOn=Y
  # Also before the kernel has AppArmor: the boot that turns it on loads what the
  # folder holds, and the packages' own profiles in enforce mode stop what BOA built
  # differently (the unbound package's refuses BOA's unbound its OpenSSL). Where a
  # boot has come and the kernel still has none, the files are left alone once
  # they carry the mode asked for.
  if [ "${_isAppArmOn}" = "Y" ] || [ "${_pkgs}" = "YES" ] || [ "${_write}" = "YES" ] \
    || [ "${_audit}" = "YES" ] || [ "${_aaDone}" != "${_aaAsked}" ] || _apparmor_boot_owed; then
    _sync_apparmor_profiles
  fi
  # Once BOA's profiles lie there in their mode and the record names it: a run ended
  # before this leaves no boot that starts AppArmor with the packages' own.
  if [ "${_write}" = "YES" ]; then
    _apparmor_grub_write 1
  fi
  # Last, for a restart can take minutes, and a run ended in one leaves all that has
  # to outlive it written.
  if [ "${_isAppArmOn}" = "Y" ] && [ -n "${_aaMode}" ]; then
    _apparmor_daemons_back
  fi
  if [ "${_isAppArmOn}" = "Y" ]; then
    [ -e "/root/.turn_off_apparmor_in_octopus.cnf" ] && rm -f /root/.turn_off_apparmor_in_octopus.cnf
    # The chosen mode is on: no later step of this run unloads it.
    _apparmor_mode_chosen && _aaKeptInThisRun=DONE
  fi
  _aaOffInThisRun=NO
  _aaStepDone=YES
}

#
# Whether the boot loader's own file holds the line for off that is wanted.
_apparmor_off_taken() {
  local _first
  _first=" $(awk '$1 ~ /^linux(16|efi)?$/ { print; exit }' /boot/grub/grub.cfg 2> /dev/null) "
  if [[ "${_aaOffLine}" == *" security=none"* ]]; then
    [[ "${_first}" == *" security=none "* ]]
  else
    [[ "${_first}" == *" apparmor=0 "* ]] && [[ "${_first}" != *" apparmor=0 security=none "* ]]
  fi
}

#
# Have BOA's file hold the line for off that is wanted now, where it holds the other
# one of BOA's two. AppArmor is off before and after and nothing that was asked for is
# missed, so whatever fails here is a NOTE. It is not tried again: every kernel
# package runs update-grub by itself. Takes what the file held before the pass.
_apparmor_off_follow() {
  local _cfg=/boot/grub/grub.cfg
  local _out _rc _wrote=NO
  _apparmor_os_upgrade_on && return 0
  case "${_OS_CODE}" in daedalus|excalibur) ;; *) return 0 ;; esac
  _apparmor_off_ours || return 0
  _apparmor_off_line
  if [ "${_aaOffNow}" != "${_aaOffLine}" ]; then
    echo "${_aaOffLine}" > /etc/default/grub.d/apparmor.cfg
    _wrote=YES
  elif [ "${1}" = "${_aaOffLine}" ] || { [ -e "${_cfg}" ] && ! _apparmor_off_taken; }; then
    # It stood there before the pass, or the pass has switched off by itself and the
    # boot loader has not taken the line over: no boot is promised for it.
    return 0
  fi
  if [[ "${_aaOffLine}" == *" security=none"* ]]; then
    _msg "NOTE: BOA's file for the boot loader now also keeps SELinux and TOMOYO out, which Debian's kernel starts without a policy where AppArmor is off. This holds from the next boot of a kernel that GRUB starts, use 'boa reboot' when it suits you"
  elif [ "${_wrote}" = "YES" ]; then
    _msg "NOTE: BOA's file for the boot loader no longer keeps SELinux and TOMOYO out, since ${_aaOffWhy}. This holds from the next boot of a kernel that GRUB starts, use 'boa reboot' when it suits you"
  fi
  [ "${_wrote}" = "YES" ] && command -v update-grub > /dev/null 2>&1 || return 0
  _out=$(update-grub 2>&1)
  _rc=$?
  [ -n "${_LOG_INFO}" ] && echo "${_out}" >> "${_LOG_INFO}"
  if [ "${_rc}" != "0" ]; then
    # Never its own words: barracuda reads some of them as a failed upgrade.
    _msg "NOTE: update-grub failed (exit ${_rc}) and has not taken that line over${_LOG_INFO:+, see ${_LOG_INFO}}"
  elif [ -e "${_cfg}" ] && ! _apparmor_off_taken; then
    _msg "NOTE: ${_cfg} does not hold that line after update-grub, another file in /etc/default may set it"
  fi
}

#
# Remove AppArmor.
_if_remove_apparmor() {
  local _was
  # Here, and nowhere before, the mode that was applied goes: nothing is kept
  # loaded for a mode to come back to. An installer older than this library comes
  # here by the marker files alone, also where the setting asks for a mode.
  _apparmor_start
  [ "${_aaAsked}" = "off" ] || return 0
  # Written down first: a run ended anywhere below unloads what is left, and
  # autoupboa or the next pass goes on from there.
  _aaMode=""
  _apparmor_applied
  _apparmor_boot_owed
  _apparmor_off_ours
  _was="${_aaOffNow}"
  _isApparmor="$(which aa-status)"
  if [ ! -z "${_isApparmor}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "ARMR: The system AppArmor and auditd will be uninstalled now, however..."
      _msg "ARMR: ...it will become fully inactive only after you reboot this server"
      _msg "ARMR: Use 'boa reboot' command for optimized reboot"
      _msg "WAIT: This may take a while, please wait..."
    fi
    _turn_off_apparmor_temporarily
    for _PKG in auditd apparmor apparmor-utils apparmor-notify apparmor-profiles apparmor-profiles-extra; do
      if _pkg_installed "${_PKG}"; then
        _mrun "apt-get remove ${_PKG} -y -qq"
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "PCKG: ${_PKG} removed as requested."
        fi
      fi
    done
    _apparmor_grub_write 0
  elif grep -q "apparmor=1" /etc/default/grub.d/apparmor.cfg 2> /dev/null \
    || { [ -e "/etc/default/grub.d/apparmor.cfg" ] && [ "${_aaNext}" = "1" ]; }; then
    # The packages went before, and the coming boot would still start AppArmor.
    _apparmor_grub_write 0
  fi
  _apparmor_off_follow "${_was}"
  _aaStepDone=YES
}

_apparmor_undecided_say() {
  if [ -n "${_aaValue}" ]; then
    _msg "ALRT: _APPARMOR_MODE=${_aaValue} in ${_barCnf} is no mode, use ENFORCE, COMPLAIN or OFF, or leave it empty: ${1}"
  else
    _msg "ALRT: ${_barCnf} cannot be read for _APPARMOR_MODE: ${1}"
  fi
}

#
# A setting that names no mode leaves AppArmor as it is, down to its packages and
# files: only what this run eased for its own length goes back to the applied
# mode, and stays there to the end of the run.
_apparmor_undecided() {
  local _stay="no mode is applied or taken off"
  [ -n "${_aaMode}" ] && ! _apparmor_os_upgrade_on && _stay="AppArmor stays in ${_aaMode} mode"
  _apparmor_undecided_say "${_stay}"
  if ! _apparmor_os_upgrade_on; then
    _turn_on_apparmor_after_octopus
    [ -n "${_aaMode}" ] && _aaKeptInThisRun=DONE
  fi
}

#
# Close the AppArmor step: write down what this pass applied, and say what is
# asked for, what is in force and what is left to do.
_apparmor_step_end() {
  local _l
  [ "${_OS_CODE}" = "stretch" ] && return 0
  [ "${_OS_CODE}" = "jessie" ] && return 0
  if [ "${_aaStepDone}" = "YES" ]; then
    _apparmor_applied
    # A step that ends without a mode has none to put back, and with it no end of
    # the time in which the profiles were eased.
    _apparmor_window end
  elif [ -n "${_aaMode}" ] && _apparmor_os_upgrade_on; then
    _msg "NOTE: AppArmor stays off through a major OS upgrade, the first barracuda upgrade after it puts it back"
  fi
  while IFS= read -r _l; do
    _msg "NOTE: ${_l}"
  done < <(_apparmor_words)
}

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


#
# Final cleanup.
_web_tier_up_while_unarmed() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _web_tier_up_while_unarmed"
  fi
  # The auto-healing watchdogs stay dormant until autoupboa stamps
  # /etc/boa/control/reset_no_new_password.pid on its first quiet tick after a
  # fresh install's chain, and the chain's last pass ends with the web tier
  # down (move_sql only stops it, by design). Until the stamp nothing brings
  # the tier back: one tick plus a minute, 3-15 min measured on fresh boxes.
  # So a pass that ends on a box not armed yet does what the watchdogs would:
  # webserver up, the sanctioned bring-up while healing is not active -- it
  # restarts only what is down and honours the nginx replication-standby hold.
  # Gated on the Aegir master AND its front vhost being in place, so nginx
  # never answers before the hostmaster vhost exists (the Let's Encrypt
  # challenge needs the vhost, not a 404).
  local _hmUri=""
  if _rnp_installed \
    || [ ! -e "/var/aegir/.drush/hm.alias.drushrc.php" ] \
    || [ ! -x "/opt/local/bin/webserver" ]; then
    return 0
  fi
  _hmUri=$(grep -m1 "'uri'" /var/aegir/.drush/hm.alias.drushrc.php 2> /dev/null \
    | cut -d"'" -f4)
  if [ -z "${_hmUri}" ] \
    || [ ! -e "/var/aegir/config/server_master/nginx/vhost.d/${_hmUri}" ]; then
    return 0
  fi
  _msg "INFO: Auto-healing is not armed on this box yet, bringing the web tier up now"
  _mrun "/opt/local/bin/webserver up"
  # _mrun keeps the tool's output in the info log and returns 0 regardless,
  # so the pass log itself names the outcome.
  if [ -e "/root/.standby.cnf" ] && [ ! -e "/root/.standby.serve.cnf" ] \
    && [ ! -e "/var/log/boa/.standby_promoted.pid" ]; then
    _msg "NOTE: Replication standby, Nginx stays held down by design"
  elif [ -e "/run/nginx.pid" ] \
    && pgrep -f '^nginx: master process' > /dev/null 2>&1; then
    _msg "INFO: Nginx is up again"
  else
    _msg "NOTE: Nginx is still down after webserver up, please check its error log"
  fi
}

# The DHCP servers named in root dhclient's lease files, one dotted quad a
# line. Never from log text: any local program can log a "DHCPREQUEST ... to
# <address>" or a "dhclient ... Failed" line.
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
# csf's egress filter drops that unless csf.allow lets udp/67 out to it. Adds
# the allow line of each lease server that has none and prints that server;
# lines already in csf.allow stay, whoever wrote them.
_dhcp_allow_lease_servers() {
  local _srv
  [ -e "/etc/csf/csf.allow" ] || return 0
  for _srv in $(_dhcp_lease_servers); do
    if ! grep -qE "^udp\|out\|d=67\|d=${_srv//./\\.}([[:space:]#]|$)" /etc/csf/csf.allow; then
      echo "udp|out|d=67|d=${_srv} # Local DHCP out" >> /etc/csf/csf.allow
      echo "${_srv}"
    fi
  done
}

_finale() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _finale"
  fi
  ###--------------------###
  if [ "${_STATUS}" = "INIT" ]; then
    _L_ST="install"
    touch ${_pthLog}/SA-CORE-2014-005-fixed-d7.log
  else
    _L_ST="upgrade"
  fi
  _msg "CARD: Now charging your credit card for this magic show..."
  sleep 2
  _msg "CARD: It will take a moment to process your payment..."
  sleep 5
  _msg "JOKE: Just kidding !!! Enjoy your Ægir Hosting System :)"
  sleep 3
  echo " "
  _KERNEL_UP=NO
  if [ -e "/run/reboot-required.pkgs" ]; then
    _T_KERNEL_TEST=$(grep linux /run/reboot-required.pkgs 2>&1)
    if [[ "${_T_KERNEL_TEST}" =~ "linux" ]]; then
      _KERNEL_UP=YES
    fi
  fi
  if [ "${_UP_LNX}" = "YES" ] || [ "${_KERNEL_UP}" = "YES" ]; then
    _msg "NOTE: Your OS kernel has been upgraded"
    _msg "NOTE: Please reboot this server to activate the new kernel"
    _msg "NOTE: Use 'boa reboot' command for optimized reboot"
    echo " "
    sleep 8
  fi
  _msg "Final post-${_L_ST} cleaning, one moment..."
  _barracuda_cnf_cleanup
  if [ -e "/var/log/barracuda_log.txt" ]; then
    _T_SERIES_TEST=$(cat /var/log/barracuda_log.txt 2>&1)
    if [[ "${_T_SERIES_TEST}" =~ "BOA-4." ]] \
      || [[ "${_T_SERIES_TEST}" =~ "BOA-3." ]] \
      || [[ "${_T_SERIES_TEST}" =~ "BOA-2.4." ]] \
      || [[ "${_T_SERIES_TEST}" =~ "BOA-2.3.8" ]]; then
      _DO_NOTHING=YES
    else
      _DO_NOTHING=YES
      # _fix_core_dgd
    fi
  fi
  if [[ "${_hName}" =~ ".aegir.cc"($) ]]; then
    _MTD_VR="BOA-5.88.922-omm"
  elif [ -e "/root/.host8.cnf" ]; then
    _MTD_VR="BOA-5.88.922-aln"
  else
    _MTD_VR="${_X_VERSION}"
  fi
  mv -f /etc/motd ${_vBs}/dragon/t/motd-pre-${_xSrl}-${_MTD_VR}-${_NOW} &> /dev/null
  mv -f /etc/motd-pre-* ${_vBs}/dragon/t/ &> /dev/null
  echo > /etc/motd
  echo " Skynet Agent v.${_MTD_VR} on $(lsb_release -ar 2>/dev/null | grep -i distributor | cut -s -f2)/$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2) \
    welcomes you aboard" | fmt -su -w 2500 >> /etc/motd
  echo >> /etc/motd
  echo > /etc/motd.tail
  echo " Skynet Agent v.${_MTD_VR} on $(lsb_release -ar 2>/dev/null | grep -i distributor | cut -s -f2)/$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2) \
    welcomes you aboard" | fmt -su -w 2500 >> /etc/motd.tail
  echo >> /etc/motd.tail
  apt-get autoclean -y &> /dev/null
  apt-get clean -qq 2> /dev/null
  #rm -rf /var/lib/apt/lists/*
  # 0755 (not 0777): the surrounding mv operations target /data/conf/arch/,
  # not /data/conf/arch/log — the log subdirectory is vestigial and has no
  # current writer. World-writable is wrong on principle, and a future
  # feature that started writing here would inherit the wide-open surface.
  # arch, log and global are used only as the real directories
  # (_sys_conf_arch_here).
  mkdir -p /data/conf
  _acct_in_real_dir /data/conf _sys_conf_arch_here
  rm -f /tmp/cache.inc*
  # A build earlier in the pass may have left the shell in its source
  # directory under /var/opt: step out before that goes, or every child
  # started afterwards complains about its missing working directory.
  cd /var/opt
  rm -f /var/opt/._zendopcache*
  rm -rf /var/opt/*
  rm -f /var/xdrago/monitor/acrashsql.sh
  rm -f /var/xdrago/acrashsql.sh
  rm -f /var/xdrago/memcache.sh*
  rm -f /var/xdrago/purge_cruft.sh
  rm -f /var/xdrago/*.old
  rm -rf /tmp/drush_make_tmp*
  rm -rf /tmp/make_tmp*
  rm -f /tmp/pm-updatecode*
  rm -rf /var/aegir/.tmp/cache
  [ -e "/run/boa_run.pid" ] && rm -f /run/boa_run.pid
  [ -e "/run/boa_wait.pid" ] && rm -f /run/boa_wait.pid
  [ -e "/run/manage_ltd_users.pid" ] && rm -f /run/manage_ltd_users.pid
  [ -e "/run/manage_ruby_users.pid" ] && rm -f /run/manage_ruby_users.pid
  [ -e "/var/aegir/.drush/.alias.drushrc.php" ] && rm -f /var/aegir/.drush/.alias.drushrc.php
  if [ -d "/data/u" ]; then
    # removed inside each account's real ~/.drush (oN owns it), never in a
    # directory a link put there leads to
    local _uHd
    for _uHd in /data/disk/*/.drush; do
      _acct_in_real_dir "${_uHd}" rm -f -- ./.alias.drushrc.php
    done
  fi
  rm -f ${_pthLog}/protected-vhosts-clean.log
  rm -f ${_vBs}/.auth.IP.list*
  sed -i "s/### access .*//g; s/allow .*;//g; s/deny .*;//g; s/ *$//g; /^$/d" \
    ${_mtrNgx}/vhost.d/adminer.* &> /dev/null
  wait
  sed -i "s/### access .*//g; s/allow .*;//g; s/deny .*;//g; s/ *$//g; /^$/d" \
    ${_mtrNgx}/vhost.d/cgp.* &> /dev/null
  wait
  sed -i "s/### access .*//g; s/allow .*;//g; s/deny .*;//g; s/ *$//g; /^$/d" \
    ${_mtrNgx}/vhost.d/chive.* &> /dev/null
  wait
  sed -i "s/### access .*//g; s/allow .*;//g; s/deny .*;//g; s/ *$//g; /^$/d" \
    ${_mtrNgx}/vhost.d/sqlbuddy.* &> /dev/null
  wait
  find /etc/[a-z]*\.lock -maxdepth 1 -type f -exec rm -f {} \; &> /dev/null
  chmod 700 /root
  if [ ! -e "/etc/init.d/buagent" ] \
    && [ -e "${_vBs}/buagent-pre-${_xSrl}-${_X_VERSION}-${_NOW}" ]; then
    mv -f ${_vBs}/buagent-pre-${_xSrl}-${_X_VERSION}-${_NOW} \
      /etc/init.d/buagent &> /dev/null
  fi
  _CSF_CRON_TEST=$(grep water /etc/crontab 2>&1)
  if [ -e "/etc/csf/csf.deny" ] \
    && [ -x "/usr/sbin/csf" ] \
    && [[ "${_CSF_CRON_TEST}" =~ "water" ]]; then
    sed -i "s/.*fire.*//g" /etc/crontab &> /dev/null
    wait
    sed -i "s/.*water.*//g" /etc/crontab &> /dev/null
    wait
    sed -i "/^$/d" /etc/crontab &> /dev/null
    wait
  fi
  killall -9 memcached &> /dev/null
  _php_deprecated_cleanup
  _php_single_initd_cleanup
  if [ -e "/root/.skip-aegir-master-upgrade.cnf" ] \
    && [ -e "/root/.completed_post_major_os_upgrade.info" ] \
    && [ ! -e "/root/.run_post_major_os_upgrade.info" ]; then
    rm -f /root/.skip-aegir-master-upgrade.cnf
  fi
  echo "FINALE" > /root/.latest-barracuda-upgrade-finale.info
  if [ ! -e "/root/.upstart.cnf" ] \
    && [ "${_NO_CRON_AUTOSTART}" != "YES" ]; then
    _mrun "service cron start"
  fi
  if [ -x "/usr/sbin/csf" ] \
    && [ -e "/etc/csf/csf.deny" ] \
    && [ ! -x "/etc/csf/csfpost.sh" ]; then
    echo "" > /etc/csf/csfpost.sh
    echo "iptables -t raw -A PREROUTING -p tcp --dport 21 -j CT --helper ftp" >> /etc/csf/csfpost.sh
    echo "iptables -t raw -A OUTPUT -p tcp --dport 21 -j CT --helper ftp" >> /etc/csf/csfpost.sh
    chmod 700 /etc/csf/csfpost.sh
    _mrun "service lfd stop"
    _csf_kill_own
    rm -f /etc/csf/csf.error
    csf -x  &> /dev/null
    _mrun "service clean-boa-env start"
    _if_fix_iptables_symlinks
    ### csf -uf &> /dev/null
    ### wait
    _NFTABLES_TEST=$(iptables -V)
    if [[ "${_NFTABLES_TEST}" =~ "nf_tables" ]]; then
      if [ -e "/usr/sbin/iptables-legacy" ]; then
        update-alternatives --set iptables /usr/sbin/iptables-legacy &> /dev/null
      fi
      if [ -e "/usr/sbin/ip6tables-legacy" ]; then
        update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy &> /dev/null
      fi
      if [ -e "/usr/sbin/arptables-legacy" ]; then
        update-alternatives --set arptables /usr/sbin/arptables-legacy &> /dev/null
      fi
      if [ -e "/usr/sbin/ebtables-legacy" ]; then
        update-alternatives --set ebtables /usr/sbin/ebtables-legacy &> /dev/null
      fi
    fi
    csf -e  &> /dev/null
    sed -i "/^$/d" /etc/csf/csf.allow
    _dhcp_allow_lease_servers > /dev/null
    if [ -e "/etc/csf/csfpost.d/synproxy.sh" ]; then
      csf -ra &> /dev/null
      synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
    else
      csf -r &> /dev/null
    fi
    ### Linux kernel TCP SACK CVEs mitigation
    ### CVE-2019-11477 SACK Panic
    ### CVE-2019-11478 SACK Slowness
    ### CVE-2019-11479 Excess Resource Consumption Due to Low MSS Values
    if [ -x "/usr/sbin/csf" ] && [ -e "/etc/csf/csf.deny" ]; then
      ### Persist the rules via csfpost.sh so csf -r cannot flush them; the
      ### appended lines use POSIX redirects only (csfpost.sh runs under sh).
      ### Gated on -x so the fresh-install csfpost.sh seeding block in
      ### BOA.sh.txt (gated on ! -x) is never preempted.
      if [ -x "/etc/csf/csfpost.sh" ] \
        && ! grep -q "BOA-SACK-MITIGATION" /etc/csf/csfpost.sh; then
        echo "### BOA-SACK-MITIGATION begin (CVE-2019-11477/78/79) do not edit" >> /etc/csf/csfpost.sh
        echo "sysctl net.ipv4.tcp_mtu_probing=0 >/dev/null 2>&1" >> /etc/csf/csfpost.sh
        echo "iptables -C INPUT -p tcp -m tcpmss --mss 1:500 -j DROP >/dev/null 2>&1 || iptables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP" >> /etc/csf/csfpost.sh
        echo "ip6tables -C INPUT -p tcp -m tcpmss --mss 1:500 -j DROP >/dev/null 2>&1 || ip6tables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP" >> /etc/csf/csfpost.sh
        echo "### BOA-SACK-MITIGATION end" >> /etc/csf/csfpost.sh
      fi
      _SACK_TEST=$(ip6tables --list | grep tcpmss)
      if [[ ! "${_SACK_TEST}" =~ "tcpmss" ]]; then
        sysctl net.ipv4.tcp_mtu_probing=0 &> /dev/null
        iptables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP &> /dev/null
        ip6tables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP &> /dev/null
        [ -e "/etc/csf/csfpost.d/synproxy.sh" ] && synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
      fi
    fi
  fi
  _web_tier_up_while_unarmed
  _CNT=$(pgrep -fc '^([^ ]*/)?tee -a /var/backups/barracuda-')
  if (( _CNT > 1 )); then
    pkill -f '^([^ ]*/)?tee -a /var/backups/barracuda-'
  fi
  cd /
  chmod 711 bin boot data dev emul etc home lib lib64 lib32 media mnt opt \
    sbin selinux srv sys usr var share run &> /dev/null
  chmod 700 root &> /dev/null
  _msg "BYE!"
}

#
# A session cgroup is idle when no process is in it or below it and it has no
# child cgroup.
_session_cgroup_idle() {
  local _cgKey _cgVal _cgSub
  local _cgPop=1
  [ -d "$1" ] && [ -r "$1/cgroup.events" ] || return 1
  while read -r _cgKey _cgVal; do
    if [ "${_cgKey}" = "populated" ]; then
      _cgPop="${_cgVal}"
    fi
  done < "$1/cgroup.events"
  [ "${_cgPop}" = "0" ] || return 1
  for _cgSub in "$1"/*/; do
    [ -d "${_cgSub}" ] && return 1
  done
  return 0
}

#
# Remove the empty per-session cgroups elogind leaves on the cgroup2
# hierarchy it mounts: top-level c<N> and <N> directories only, never on a
# systemd host, and only those idle at two reads three seconds apart (a new
# session's cgroup is filled the moment it is made). The kernel refuses
# rmdir on a populated cgroup in any case.
_trim_session_cgroups() {
  local _cgDir _cgLeft
  local -a _cgCand=()
  local -a _cgGone=()
  [ -d "/run/systemd/system" ] && return 0
  grep -qs "^[^ ]* /sys/fs/cgroup cgroup2 " /proc/mounts || return 0
  for _cgDir in /sys/fs/cgroup/c[0-9]* /sys/fs/cgroup/[0-9]*; do
    [[ "${_cgDir##*/}" =~ ^c?[0-9]+$ ]] || continue
    _session_cgroup_idle "${_cgDir}" && _cgCand+=("${_cgDir}")
  done
  (( ${#_cgCand[@]} )) || return 0
  sleep 3
  for _cgDir in "${_cgCand[@]}"; do
    _session_cgroup_idle "${_cgDir}" && _cgGone+=("${_cgDir}")
  done
  (( ${#_cgGone[@]} )) || return 0
  printf '%s\0' "${_cgGone[@]}" | xargs -0 rmdir 2> /dev/null
  _cgLeft=0
  for _cgDir in "${_cgGone[@]}"; do
    [ -d "${_cgDir}" ] && _cgLeft=$(( _cgLeft + 1 ))
  done
  _msg "INFO: Removed $(( ${#_cgGone[@]} - _cgLeft )) empty login-session cgroups"
}

#
# BOA runs no login-session manager. BOA's installs never ask for elogind's
# PAM module: it arrives as a dependency (polkitd needs a logind) or as
# elogind's own recommended package, and elogind, 246 on daedalus and 255
# on excalibur alike, never removes the cgroup it makes for each PAM session:
# every su, cron run and ssh login leaves one behind, and their kernel memory
# (slab, and per-CPU memory counted for every possible CPU) grows until the
# OOM killer takes mysqld. Remove the PAM module, the polkit stack that needs
# it and the services that came with them and need polkit (modemmanager,
# packagekit), but only when apt would remove nothing else; a module kept by
# another package is a warning, a removal apt cannot plan or carry out an
# alert. The elogind daemon is never removed here (inert without the module,
# and apt may drop it later as unused where only the module needed it). Then
# remove the empty session cgroups.
_if_heal_logind_leak() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_heal_logind_leak"
  fi
  local _lgnSim _lgnPkg _lgnExtra _lgnPam
  if _pkg_installed "libpam-elogind"; then
    _lgnSim="$(apt-get -s purge libpam-elogind 2> /dev/null \
      | awk '$1 == "Purg" || $1 == "Remv" { print $2 }')"
    _lgnExtra=
    for _lgnPkg in ${_lgnSim}; do
      case "${_lgnPkg%%:*}" in
        libpam-elogind|polkitd|polkitd-pkla|policykit-1|policykit-1-gnome) ;;
        pkexec|libpolkit-gobject-elogind-1-0) ;;
        modemmanager) ;;
        packagekit|packagekit-tools) ;;
        software-properties-common|python3-software-properties) ;;
        *) _lgnExtra="${_lgnExtra} ${_lgnPkg}" ;;
      esac
    done
    _lgnExtra="$(printf '%s\n' ${_lgnExtra} | sort -u | tr '\n' ' ')"
    _lgnExtra="${_lgnExtra% }"
    if [ -z "${_lgnSim}" ]; then
      _msg "ALRT: libpam-elogind is installed but apt cannot plan its removal; every login session still leaves a cgroup behind"
    elif [ -n "${_lgnExtra}" ]; then
      # A package the operator installed holds the module: nothing of this
      # pass failed and the nightly cleanup still runs, so it is said on
      # every pass at a level that leaves the pass's verdict alone.
      _msg "WARN: libpam-elogind left in place: removing it would also remove ${_lgnExtra}; every login session still leaves a cgroup behind, which graceful.sh removes nightly"
    else
      _mrun "apt-get purge libpam-elogind -y -qq"
      if _pkg_installed "libpam-elogind"; then
        _msg "ALRT: libpam-elogind could not be removed; every login session still leaves a cgroup behind"
      else
        _msg "INFO: elogind's PAM module and the polkit stack removed"
      fi
    fi
  fi
  # pam-auth-update keeps a common-session file edited by hand as it is, so
  # the line can outlive the module: say so on every pass until it is gone.
  if ! _pkg_installed "libpam-elogind"; then
    _lgnPam="$(grep -ls "pam_elogind" /etc/pam.d/common-session /etc/pam.d/common-session-noninteractive | tr '\n' ' ')"
    if [ -n "${_lgnPam}" ]; then
      _msg "WARN: ${_lgnPam% } still names pam_elogind, which is not installed: delete that line or run pam-auth-update --force"
    fi
  fi
  _trim_session_cgroups
}

#
# Answer the ACPI power button with an ordinary halt. A provider's console,
# a hypervisor's shutdown and a host's own reboot press that button and
# wait; since systemd is gone nothing on a Devuan box answers it, so the box
# runs on through the grace time and has its power cut, and MySQL recovers
# from a crash at the next start. acpid carries the event and the
# distribution's acpi-support-base carries the rule: its script runs
# shutdown -h -P now, which stops every service through its init script,
# clean-boa-env among them. Left alone where there is no button to press: a
# machine without ACPI tables, an OpenVZ or VServer guest, a container.
_has_acpi_power_button() {
  [ -e "/sys/firmware/acpi/tables/FACP" ] || return 1
  case "${_VMFAMILY:-}" in
    VZ|VS) return 1 ;;
  esac
  ! grep -qa 'container=' /proc/1/environ 2> /dev/null
}
_acpi_power_button_ensure() {
  local _PKG
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _acpi_power_button_ensure"
  fi
  _has_acpi_power_button || return 0
  for _PKG in acpid acpi-support-base; do
    if ! _pkg_installed "${_PKG}"; then
      _mrun "${_INSTAPP} ${_PKG}"
      if ! _pkg_installed "${_PKG}"; then
        _mrun "apt-get install ${_PKG} -y -qq"
      fi
    fi
  done
  # The rule counts only while the daemon runs.
  if _pkg_installed "acpid" && ! pgrep -x acpid > /dev/null 2>&1; then
    _mrun "service acpid start"
  fi
  if ! pgrep -x acpid > /dev/null 2>&1 \
    || ! ls /etc/acpi/events/powerbtn* > /dev/null 2>&1; then
    _msg "NOTE: no ACPI power button rule is active here, so a provider's power-off cuts this system after its grace time"
  fi
}

#
# APT checks every signature, always. 99ignorestrict used to carry the Allow
# pair (Acquire::AllowInsecureRepositories, APT::Get::AllowUnauthenticated)
# for a day whenever a strict update failed, and a failure is what anyone on
# the path to a plain HTTP source can cause: a cut connection, a 404, a
# Release signed by another key or by none. While the pair was on, apt
# stored that source's lists unverified and the --allow-unauthenticated of
# every BOA install took packages from them. So the pair is never written,
# and one left from before goes on the next run. The case it was written
# for, a box that lost its distro keyring, is healed by the keyring ensure
# in barracuda, one install at a time.
#
# The daily strict update stays: it doubles as the list refresh the run
# needs, and it is the check. A source refused on its signature raises an
# alarm and stays refused (apt keeps its last verified lists); a source it
# could not reach is said once and tried again by the next update. The
# stamp is shared by barracuda and BOA.sh.txt, so the two never probe
# twice. The file itself always stays: its Fix-Broken line is load-bearing
# for aptitude and has nothing to do with trust.
#
# Lists apt stored unverified (while the pair was on, or by a step that
# allowed it once) stay usable after a strict update refuses their source,
# so they are dropped on every run. A source line that opts in on its own
# (allow-insecure=yes or trusted=yes) is the operator's choice and kept.
_apt_untrusted_lists_drop() {
  local _e _f _src _ln _x _n=0
  while IFS="$(printf '\t')" read -r _e _f; do
    [ -n "${_f}" ] || continue
    _src="${_e%:*}"
    _ln="${_e##*:}"
    if [[ "${_src}" =~ \.sources$ ]]; then
      grep -qiE "^(Allow-Insecure|Trusted):[[:space:]]*yes" "${_src}" 2> /dev/null && continue
    elif [[ "${_ln}" =~ ^[0-9]+$ ]]; then
      sed -n "${_ln}p" "${_src}" 2> /dev/null \
        | grep -qE "(allow-insecure|trusted)=yes" && continue
    fi
    for _x in "" .gz .xz .bz2 .lzma .lz4 .zst; do
      if [ -e "${_f}${_x}" ]; then
        rm -f -- "${_f}${_x}"
        _n=$((_n + 1))
      fi
    done
  done < <(LC_ALL=C apt-get indextargets 2> /dev/null | awk -v RS= -F '\n' '{
      f = ""; t = ""; e = ""
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^Filename: /) f = substr($i, 11)
        else if ($i ~ /^Trusted: /) t = substr($i, 10)
        else if ($i ~ /^Sourcesentry: /) e = substr($i, 15)
      }
      if (t == "no" && f != "") print e "\t" f
    }')
  if [ "${_n}" -gt 0 ]; then
    _msg "INFO: Dropped ${_n} APT index file(s) stored without a verified signature"
  fi
  return 0
}

# A source refused on its signature: on the run's output every time, in
# apt-trust.incident.log and by mail once for each set of sources, so a state
# that lasts is not mailed again every day. A clean probe clears the marker.
_apt_trust_alarm() {
  local _k="${_pthLog}/apt-trust.alarm" _s="${1}" _m
  _m="ALRT: APT refused a signature and keeps these sources at their last verified lists: ${_s}"
  _msg "${_m}"
  [ -d "${_pthLog}" ] || return 0
  [ "$(cat -- "${_k}" 2> /dev/null)" = "${_s}" ] && return 0
  printf '%s\n' "${_s}" > "${_k}.$$" && mv -f -- "${_k}.$$" "${_k}"
  echo "$(date) ${_m}" >> "${_pthLog}/apt-trust.incident.log"
  if [ -n "${_MY_EMAIL}" ] && [ "${_INCIDENT_REPORT}" != "OFF" ] \
    && [ "${_INCIDENT_REPORT}" != "NO" ]; then
    printf '%s\n\n%s\n' "${_m}" "${2}" \
      | s-nail -s "APT signature refused on [${_hName:-$(hostname -f 2> /dev/null)}]" ${_MY_EMAIL} &> /dev/null
  fi
  return 0
}

_apt_trust_probe() {
  local _cnf="/etc/apt/apt.conf.d/99ignorestrict"
  local _stamp="${_pthLog}/.apt-trust-probe.stamp"
  local _want='Aptitude::CmdLine::Fix-Broken "true";'
  local _fml="/etc/apt/sources.list.d/ffmpeg.list"
  local _out _rc _sigl _sig
  [ -d "${_pthLog}" ] || mkdir -p "${_pthLog}"
  # The deb-multimedia list BOA's FFmpeg install wrote before never had its
  # keyring, so apt refuses its signature on every update. It is BOA's own
  # leftover, known by its first line: unless that keyring is installed it
  # goes here and the probe runs at once, so the alarm below is not raised
  # for it and one already raised for it is cleared.
  if [ -f "${_fml}" ] && [ ! -L "${_fml}" ] \
    && [ "$(head -n 1 "${_fml}" 2> /dev/null)" = "## deb-multimedia APT Repository for FFmpeg" ] \
    && ! dpkg-query -W -f='${Status}' deb-multimedia-keyring 2> /dev/null \
      | grep -qx 'install ok installed'; then
    rm -f -- "${_fml}" "${_stamp}"
    _msg "INFO: Unsigned deb-multimedia source removed"
  fi
  if grep -qE "AllowInsecureRepositories|AllowUnauthenticated" "${_cnf}" 2> /dev/null; then
    _msg "INFO: Retiring the APT trust bypass, APT checks every signature"
  fi
  if [ "$(tr -d '[:space:]' 2> /dev/null < "${_cnf}")" != "$(echo "${_want}" | tr -d '[:space:]')" ]; then
    echo "${_want}" > "${_cnf}"
  fi
  if [ ! -e "${_stamp}" ] \
    || [ -n "$(find "${_stamp}" -mmin +1440 2> /dev/null)" ]; then
    _out=$(LC_ALL=C apt-get update \
      -o Acquire::AllowInsecureRepositories=false \
      -o Acquire::AllowDowngradeToInsecureRepositories=false \
      -o Acquire::AllowWeakRepositories=false 2>&1)
    _rc=$?
    touch "${_stamp}"
    _apt_untrusted_lists_drop
    _sigl=$(echo "${_out}" \
      | grep -iE "NO_PUBKEY|is not signed|EXPKEYSIG|KEYEXPIRED|REVKEYSIG|BADSIG|signatures were invalid")
    if [ -n "${_sigl}" ]; then
      _sig=$(echo "${_sigl}" | grep -oE "https?://[^ ']+( [^ ':]+)?" | sort -u | tr '\n' ' ')
      _sig="${_sig% }"
      _apt_trust_alarm "${_sig:-a source apt did not name}" "$(echo "${_out}" | grep -E "^(E|W):")"
    elif [ "${_rc}" != "0" ]; then
      _msg "NOTE: APT could not refresh every source and stays strict; the next update tries again"
      _msg "NOTE: $(echo "${_out}" | grep -m1 "^E:")"
    else
      rm -f "${_pthLog}/apt-trust.alarm"
    fi
  else
    _apt_untrusted_lists_drop
  fi
  return 0
}

# Install the distro keyring package(s) $2.. when dpkg says $1 is missing.
# Lists apt fetched while the key was there stay verified and serve the
# install, even once their source fails its signature check. With no such
# lists (a mirror switch since, or a fresh lists dir) one update of the
# distro sources alone (sources.list, never sources.list.d) may store them
# unverified for this install alone, and a strict update and the drop of
# unverified lists follow at once. Reached only while dpkg says the keyring
# is missing, which nothing on the network can cause; the Allow pair that
# used to cover this case for a day is gone. 0 when $1 is installed.
_apt_distro_keyring_ensure() {
  local _chk="${1}"
  shift
  _pkg_installed "${_chk}" && return 0
  # The keyring upgrade ships a new archive keyring file under
  # /etc/apt/trusted.gpg.d and dpkg asks about the conffile; there is no
  # terminal here and the new file is the one wanted, so say so.
  _mrun "${_INITINS} -o Dpkg::Options::=--force-confnew $*"
  _pkg_installed "${_chk}" && return 0
  _mrun "${_APT_UPDATE} -qq"
  _mrun "${_INITINS} -o Dpkg::Options::=--force-confnew $*"
  _pkg_installed "${_chk}" && return 0
  _msg "NOTE: ${_chk} once more from the distro sources, their lists stored unverified for this install alone"
  _mrun "apt-get update -qq -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0 -o Acquire::AllowInsecureRepositories=true"
  _mrun "apt-get ${_aptAllow} -y -o Dir::Etc::sourceparts=- -o Dpkg::Options::=--force-confnew install $*"
  _mrun "${_APT_UPDATE} -qq"
  _apt_untrusted_lists_drop
  _pkg_installed "${_chk}"
}

_run_aptitude_deps_install() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _run_aptitude_deps_install"
  fi
  : "${_UPGRADE_MODE:=FAST}"
  if [ "${_STATUS}" = "INIT" ]; then
    _UPGRADE_MODE=FULL
  fi
  _if_to_do_fix
  # Required by the fpm_tune monitor (cgi-fcgi). Ensured outside the FULL-mode
  # gate below because monitors deploy/update via _update_agents at any time,
  # while FAST upgrades skip the big package section -- every barracuda run
  # must guarantee this dependency.
  if ! _pkg_installed "libfcgi-bin"; then
    _mrun "${_INSTAPP} libfcgi-bin"
  fi
  # e2fsprogs carries chattr and lsattr, which BOA uses throughout (the
  # resolv.conf pin, control and secret files, xmass pre-mig's pin check).
  # Devuan installs it by default but does not protect it from removal
  # (required, not essential), and FAST upgrades skip the package section
  # below, so ensure it on every run.
  if ! _pkg_installed "e2fsprogs"; then
    _mrun "${_INSTAPP} e2fsprogs"
  fi
  # rsyslog is the only supported syslogd; the retired legacy selection arms
  # could leave a box with no syslog daemon at all, and FAST upgrades skip
  # the big package section below, so ensure it on every run. On a box still
  # running a legacy daemon apt swaps it out here (mutual Conflicts on
  # system-log-daemon; swap verified live on the bookworm pool). A box left
  # logless must never stay that way silently, so on an aptitude miss fall
  # back to apt-get before giving up.
  if ! _pkg_installed "rsyslog"; then
    _mrun "${_INSTAPP} rsyslog"
    if ! _pkg_installed "rsyslog"; then
      _mrun "apt-get install rsyslog -y -qq"
    fi
  fi
  # The conflict-swap above removes a legacy syslogd but keeps its conffiles
  # (package state rc), and a surviving /etc/init.d script is what kept the
  # retired legacy restart paths firing against a daemon with no binary.
  # Purge the rc-state leftovers so nothing can act on them again.
  for _lgcySlgd in sysklogd inetutils-syslogd; do
    if dpkg -l "${_lgcySlgd}" 2>/dev/null | grep -q '^rc '; then
      _mrun "dpkg --purge ${_lgcySlgd}"
    fi
  done
  # FAST upgrades skip the package section below, so the power button's
  # rule is ensured on every run as well.
  _acpi_power_button_ensure
  # A box that already carries elogind's PAM module leaks a cgroup per login
  # session whatever brought it, and the FULL-mode removal of the polkit
  # stack below runs only on a fresh install, so heal it on every run.
  _if_heal_logind_leak
  # The distro archive keyring is the box's only trust root, and _mrun cannot
  # fail (it returns 0 unconditionally), so the old duplicated call could not
  # tell whether the package ever arrived -- it just ran the same command
  # twice. It was also gated on FULL, which happens once, at INIT: a box that
  # missed it there never retried for the rest of its life, accepted nothing
  # from the security suite, and unattended-upgrades then installed nothing at
  # all, silently. So check the state rather than the command, and do it on
  # every run, like the rsyslog ensure above.
  if [ "${_OS_DIST}" = "Devuan" ]; then
    if ! _apt_distro_keyring_ensure devuan-keyring devuan-keyring; then
      _msg "WARN: devuan-keyring is missing -- APT cannot verify the Devuan archive, so unattended security upgrades will install nothing"
    fi
  elif [ "${_OS_DIST}" = "Debian" ]; then
    if ! _apt_distro_keyring_ensure debian-archive-keyring debian-keyring debian-archive-keyring; then
      _msg "WARN: debian-archive-keyring is missing -- APT cannot verify the Debian archive, so unattended security upgrades will install nothing"
    fi
  fi
  if [ "${_STATUS}" = "INIT" ]; then
    _msg "INFO: Installing a large list of libraries and tools..."
  elif [ "${_STATUS}" = "UPGRADE" ]; then
    if [ "${_UPGRADE_MODE}" = "FULL" ]; then
      _msg "INFO: Upgrading a large list of libraries and tools..."
    fi
  fi
  if [ "${_UPGRADE_MODE}" = "FULL" ]; then
    _msg "WAIT: This may take a while, please wait..."
    _apt_clean_update
    _mrun "apt-get autoremove -y"

    for _PKG in packagekit polkitd software-properties-common python3-software-properties; do
      if _pkg_installed "${_PKG}"; then
        _mrun "apt-get remove ${_PKG} -y -qq"
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "PCKG: ${_PKG} removed as requested."
        fi
      fi
    done

    for _PKG in python3 python3-full python3-dev python3-debian python3-magic python3-pip python3-venv python3-setuptools; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done

    # pkg-config is what lets the source builds below find the OpenSSL in
    # /usr/local/ssl*: without it cURL's configure ignores PKG_CONFIG_PATH
    # and fails with "OpenSSL libs and/or directories were not found".
    # Daedalus images happen to carry it; a converted chimaera box does not.
    # libpsl-dev: mandatory for the cURL source build since curl 8.6
    # ("libpsl libs and/or directories were not found" otherwise); psmisc
    # carries fuser, which the apt lock wait relies on.
    for _PKG in build-essential pkg-config libpsl-dev psmisc libsasl2-modules time vim cvs makepasswd; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done

    for _PKG in man-db dnsutils sudo symlinks iptables autoconf automake autotools-dev m4 bc; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done

    if [ ! -x "/usr/local/bin/curl" ]; then
      _mrun "apt-get build-dep curl -y"
      _mrun "${_INSTAPP} curl"
    fi

    # Check for libssl1.0-dev and remove conditionally
    if dpkg-query -W -f='${Status}' libssl1.0-dev 2>/dev/null | grep -q "install ok installed"; then
      _mrun "apt-get remove libssl1.0-dev -y --purge --auto-remove -qq"
    fi

    # The runtime OpenSSL package is libssl3 from bookworm/daedalus on and
    # libssl1.1 before that; asking aptitude for a name the suite does not
    # carry fails the whole request ("Unable to locate package libssl3").
    case "${_OS_CODE}" in
      excalibur|daedalus|trixie|bookworm) _LIBSSL_PKG="libssl3" ;;
      jessie) _LIBSSL_PKG="libssl1.0.0" ;;
      *) _LIBSSL_PKG="libssl1.1" ;;
    esac
    for _PKG in libssl-dev ${_LIBSSL_PKG} mcrypt; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done

    if [ "${_OS_CODE}" != "excalibur" ]; then
      for _PKG in libc-client2007e libc-client2007e-dev; do
        if ! _pkg_installed "${_PKG}"; then
          _mrun "${_INSTAPP} ${_PKG}"
        fi
      done
    fi

    if [ "${_OS_DIST}" = "Devuan" ]; then
      for _PKG in apticron aptitude apt-listchanges; do
        if ! _pkg_installed "${_PKG}"; then
          _mrun "${_INSTAPP} ${_PKG}"
        fi
      done
    else
      for _PKG in apticron aptitude; do
        if ! _pkg_installed "${_PKG}"; then
          _mrun "${_INSTAPP} ${_PKG}"
        fi
      done
      _mrun "dpkg --remove --force-remove-reinstreq apt-listchanges"
    fi

    for _PKG in sysstat telnet cron gnupg2 gnupg zip unzip unrtf wdiff pwgen flex re2c lsof; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done

    _mrun "apt-get remove stunnel4 -y --purge --auto-remove -qq"

    for _PKG in rsync strace librsync-dev mc whois zlib1g zlib1g-dev sqlite3 libsqlite3-dev; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done

    for _PKG in s4cmd ssh ssl-cert libpam-umask shtool xml-core xml2 xpdf libtool rrdtool; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done

    for _PKG in ncurses-dev ncurses-term sipcalc; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done

    _OS_LIST="excalibur daedalus chimaera bullseye bookworm"
    for e in ${_OS_LIST}; do
      if [ "${e}" = "${_OS_CODE}" ]; then
        for _PKG in ncal; do
          if ! _pkg_installed "${_PKG}"; then
            _mrun "${_INSTAPP} ${_PKG}"
          fi
        done
      fi
    done

    # lspci is a binary in pciutils, never a package of its own
    for _PKG in libzip-dev libwww-perl libfontconfig1 libfreetype6 libfreetype6-dev pciutils; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done

    for _PKG in libfribidi0 libgeoip-dev libgeoip1 libgmp3-dev libonig-dev libpq5 libxml2-dev libxpm4; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done

    for _PKG in libxslt-dev libxslt1-dev libxslt1.1 subversion libaprutil1 libapr1 ldap-utils ipset; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done

    for _PKG in pdftk patchutils p7zip-full fontconfig-config bison catdoc cython3 geoip-database gettext; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done

    for _PKG in clamav clamav-base clamav-daemon clamdscan ghostscript htop lemon lftp nano; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
  fi
  if { [ "${_DONT_USE_FANCY_BASH_LOGIN}" = "YES" ] \
    || [ -e "/root/.dont.use.fancy.bash.login.cnf" ]; } \
    && [ -e "/usr/bin/screenfetch" ]; then
    ###
    for _PKG in toilet figlet screenfetch; do
      if _pkg_installed "${_PKG}"; then
        _mrun "apt-get remove ${_PKG} -y --purge --auto-remove -qq"
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "PCKG: ${_PKG} removed as requested."
        fi
      fi
    done
    ###
  else
    for _PKG in toilet figlet; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
  fi
  if [ "${_UPGRADE_MODE}" = "FULL" ]; then
    _fix_postfix
    _mrun "${_INSTAPP} ${_MAILSERV}"
    _mrun "${_INSTAPP} ${_APT_XTRA}"
    _mrun "${_INSTAPP} ${_EXTRA_LIB_APT}"
    _mrun "${_INSTAPP} ${_EXTRA_PACKAGES}"
    # One unresolvable name fails the whole group and nothing lands; pick up
    # whatever the group left behind one package at a time.
    for _PKG in ${_EXTRA_PACKAGES}; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
    _EXTRA_APT="tree"
    _mrun "apt-get install ${_EXTRA_APT} ${_nrmUpArg}"
  fi
  # A mirror whose index lists pool files it no longer serves fails every
  # install above with a 404 that _mrun keeps off the console, and the
  # source builds that follow then die without a compiler. Verify the one
  # package everything below depends on; when it is missing, switch this run
  # to the deb.devuan.org redirector, rewrite sources.list and run the stage
  # once more. Seen on chimaera while its mirrors thin out ahead of archival.
  if [ "${_UPGRADE_MODE}" = "FULL" ] \
    && [ "${_OS_DIST}" = "Devuan" ] \
    && [ -z "${_APT_MIRROR_HEALED}" ] \
    && ! _pkg_installed "build-essential"; then
    export _APT_MIRROR_HEALED=YES
    _msg "NOTE: build-essential is missing after the package pass; mirror ${_MIRROR} looks unusable, retrying via deb.devuan.org"
    export _FORCE_DEVUAN_MIRROR="http://deb.devuan.org/merged"
    _sources_list_update
    _run_aptitude_deps_install
    if _pkg_installed "build-essential"; then
      _msg "INFO: build-essential installed via deb.devuan.org"
    else
      _msg "ERROR: build-essential is still missing; the source builds below will fail"
    fi
  fi
}

_basic_packages_install_on_init() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _basic_packages_install_on_init"
  fi
  _apt_clean_update
  if [ ! -e "/var/aegir/.drush/hm.alias.drushrc.php" ] && [ ! -e "/var/xdrago/manage_solr_config.sh" ]; then
#     _mrun "apt-get remove unscd -y --purge --auto-remove -qq"
#     _mrun "apt-get remove dbus -y --purge --auto-remove -qq"
#     if [ -e "/usr/share/dbus-1" ]; then
#       rm -f /usr/share/dbus-1/*/*freedesktop*
#     fi
    userdel -r debian &> /dev/null
  fi
  usermod -aG users _apt &> /dev/null
  usermod -aG users aegir &> /dev/null
  usermod -aG users bin &> /dev/null
  usermod -aG users daemon &> /dev/null
  usermod -aG users man &> /dev/null
  usermod -aG users mysql &> /dev/null
  usermod -aG users nobody &> /dev/null
  usermod -aG users root &> /dev/null
  usermod -aG users sync &> /dev/null
  if [ ! -e "/etc/apt/apt.conf.d/00sandboxoff" ] \
    && [ -e "/etc/apt/apt.conf.d" ]; then
    echo "APT::Sandbox::User \"root\";" > /etc/apt/apt.conf.d/00sandboxoff
  fi

  _apt_trust_probe

  if [ "${_STATUS}" = "INIT" ]; then
    if [ ! -e "/root/.step.init.basic.cnf" ]; then
      _msg "INFO: Installing some basic tools..."
      _apt_clean_update
      _mrun "${_INITINS} locales"
      _locales_check_fix
      _mrun "${_INITINS} lsb-release"
      _mrun "${_INITINS} sudo"
      _mrun "${_INITINS} dnsutils"
      _mrun "${_INITINS} netcat-traditional"
      _mrun "${_INITINS} aptitude"
      _mrun "${_INITINS} curl"
      _mrun "${_INITINS} wget"
      _mrun "${_INITINS} hostname"
      _mrun "${_INITINS} net-tools"
      _mrun "${_INITINS} ntpsec-ntpdate"
      touch /root/.step.init.basic.cnf
    fi
  fi
}

_more_packages_install_on_init() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _more_packages_install_on_init"
  fi
  if [ "${_STATUS}" = "INIT" ]; then
    _msg "INFO: Installing more basic tools now..."
    if [ -e "/etc/debian_version" ]; then
      _L_DEB_TEST=$(grep "^5." /etc/debian_version 2>&1)
      if [ ! -z "${_L_DEB_TEST}" ]; then
        sed -i "s/^deb.*security.debian.org.*/## security updates no longer available/g" ${_aptLiSys} &> /dev/null
        wait
        sed -i "s/ftp.*debian.org/archive.debian.org/g" \
          ${_aptLiSys} &> /dev/null
        wait
        sed -i "s/volatile.debian.org/archive.debian.org/g" \
          ${_aptLiSys} &> /dev/null
        wait
      fi
    fi
    _apt_clean_update
    _mrun "${_INITINS} locales"
    _locales_check_fix
    _mrun "${_INITINS} git"
    _mrun "${_INITINS} git-core"
    _mrun "${_INITINS} git-man"
    _mrun "${_INITINS} axel"
    _mrun "${_INITINS} build-essential"
  fi
}

_if_proxysql_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_proxysql_update"
  fi
  if [ -e "/root/.my.proxysql_adm_pwd.txt" ]; then
    _isPxy="$(which proxysql)"
    _REINSTALL_PXC=NO
    if [ -x "${_isPxy}" ]; then
      _PXY=$(${_isPxy} --version 2>&1 \
        | tr -d "\n" \
        | cut -d"-" -f1 \
        | awk '{ print $3}' 2>&1)
      _msg "INFO: ProxySQL version detected ${_PXY}"
      _pGc="/usr/bin/proxysql_galera_checker"
      if [ ! -e "${_pGc}" ]; then
        _UP_PXC=YES
        _REINSTALL_PXC=YES
      else
        _PAV_TEST=$(grep Maestro ${_pGc} 2>&1)
        if [[ ! "${_PAV_TEST}" =~ "Maestro" ]]; then
          _UP_PXC=YES
        fi
      fi
      _pNm="/usr/bin/proxysql_node_monitor"
      if [ ! -e "${_pNm}" ]; then
        _UP_PXC=YES
        _REINSTALL_PXC=YES
      else
        _PAV_TEST=$(grep Vivaldi ${_pNm} 2>&1)
        if [[ ! "${_PAV_TEST}" =~ "Vivaldi" ]]; then
          _UP_PXC=YES
        fi
      fi
    fi
    _isPxyVer=$(proxysql --version 2>&1)
    if [[ ! "${_isPxyVer}" =~ "${_PXC_VRN}" ]]; then
      _UP_PXC=YES
    fi
    if [ "${_UP_PXC}" = "YES" ] \
      && [ "${_OS_DIST}" = "Debian" ]; then
      if [ "${_REINSTALL_PXC}" = "YES" ]; then
        _msg "INFO: Running ProxySQL upgrade to ${_PXC_VRN}..."
      else
        _msg "INFO: Running ProxySQL re-install to ${_PXC_VRN}..."
        _apt_clean_update
        for _PKG in sysbench debconf-utils; do
          if ! _pkg_installed "${_PKG}"; then
            _mrun "${_INSTAPP} ${_PKG}"
          fi
        done
        if dpkg-query -W -f='${Status}' proxysql 2>/dev/null | grep -q "install ok installed"; then
          _mrun "apt-get remove proxysql -y --purge --auto-remove -qq"
        fi
        _apt_clean_update
        _mrun "${_INSTAPP} proxysql"
      fi
      _isPxy="$(which proxysql)"
      if [ ! -x "${_isPxy}" ]; then
        _apt_clean_update
        for _PKG in sysbench debconf-utils proxysql; do
          if ! _pkg_installed "${_PKG}"; then
            _mrun "${_INSTAPP} ${_PKG}"
          fi
        done
      else
        _mrun "apt-get install --only-upgrade ${_nrmUpArg} proxysql"
      fi
      if [ ! -e "/etc/proxysql.cnf" ]; then
        _msg "OOPS: Unable to open config file /etc/proxysql.cnf"
      else
        chmod 640 /etc/proxysql.cnf
      fi
      if [ ! -e "/etc/proxysql-admin.cnf" ]; then
        _msg "OOPS: Unable to open config file /etc/proxysql-admin.cnf"
      else
        chmod 640 /etc/proxysql-admin.cnf
      fi
      if [ -x "${_isPxy}" ] \
        && [ -e "/etc/proxysql.cnf" ] \
        && [ -e "/etc/proxysql-admin.cnf" ]; then
        _PXY=$(${_isPxy} --version 2>&1 \
          | tr -d "\n" \
          | cut -d"-" -f1 \
          | awk '{ print $3}' 2>&1)
        _msg "INFO: ProxySQL version detected ${_PXY}"
        _msg "INFO: Updating ProxySQL Node Monitor..."
        if [ -e "${_pNm}" ]; then
          rm -f ${_pNm}
        fi
        _tBn="tools/bin"
        _tURL=""
        # Prefer the copy already shipped in the extracted batch tree;
        # the mirror fetch is the fallback when the tree is not available
        if [ -e "${_bldPth}/aegir/${_tBn}/proxysql_node_monitor" ] \
          && grep -q Vivaldi "${_bldPth}/aegir/${_tBn}/proxysql_node_monitor"; then
          cp -af ${_bldPth}/aegir/${_tBn}/proxysql_node_monitor ${_pNm}
        else
          _tURL="${_urlHmr}/${_tBn}/proxysql_node_monitor"
          _msg "PNM download URL is ${_tURL}"
          curl ${_crlGet} "${_tURL}" -o ${_pNm}
          if [ ! -e "${_pNm}" ]; then
            curl ${_crlGet} "${_tURL}" -o ${_pNm}
          else
            _PAV_TEST=$(grep Vivaldi ${_pNm} 2>&1)
            if [[ ! "${_PAV_TEST}" =~ "Vivaldi" ]]; then
              rm -f ${_pNm}
              curl ${_crlGet} "${_tURL}" -o ${_pNm}
            fi
          fi
        fi
        ### The mirror answers a missing file with a page: never run one
        if [ -e "${_pNm}" ] && ! grep -q Vivaldi "${_pNm}"; then
          rm -f ${_pNm}
          _msg "WARN: ProxySQL Node Monitor not fetched from ${_urlHmr}"
        fi
        ### A copy from the mirror is checked against the tree's signed list
        if [ -n "${_tURL}" ] && [ -e "${_pNm}" ] && declare -F _boa_sign_dl > /dev/null; then
          _boa_sign_dl "${_tURL}" "${_pNm}"
        fi
        ls -la ${_pNm}
        if [ -e "${_pNm}" ]; then
          chmod 755 ${_pNm}
          _msg "INFO: `${_pNm} --version`"
        fi

        _msg "INFO: Updating ProxySQL Galera Checker..."
        if [ -e "${_pGc}" ]; then
          rm -f ${_pGc}
        fi
        _tBn="tools/bin"
        _tURL=""
        # Prefer the copy already shipped in the extracted batch tree;
        # the mirror fetch is the fallback when the tree is not available
        if [ -e "${_bldPth}/aegir/${_tBn}/proxysql_galera_checker" ] \
          && grep -q Maestro "${_bldPth}/aegir/${_tBn}/proxysql_galera_checker"; then
          cp -af ${_bldPth}/aegir/${_tBn}/proxysql_galera_checker ${_pGc}
        else
          _tURL="${_urlHmr}/${_tBn}/proxysql_galera_checker"
          _msg "PGC download URL is ${_tURL}"
          curl ${_crlGet} "${_tURL}" -o ${_pGc}
          if [ ! -e "${_pGc}" ]; then
            curl ${_crlGet} "${_tURL}" -o ${_pGc}
          else
            _PAV_TEST=$(grep Maestro ${_pGc} 2>&1)
            if [[ ! "${_PAV_TEST}" =~ "Maestro" ]]; then
              rm -f ${_pGc}
              curl ${_crlGet} "${_tURL}" -o ${_pGc}
            fi
          fi
        fi
        if [ -e "${_pGc}" ] && ! grep -q Maestro "${_pGc}"; then
          rm -f ${_pGc}
          _msg "WARN: ProxySQL Galera Checker not fetched from ${_urlHmr}"
        fi
        ### A copy from the mirror is checked against the tree's signed list
        if [ -n "${_tURL}" ] && [ -e "${_pGc}" ] && declare -F _boa_sign_dl > /dev/null; then
          _boa_sign_dl "${_tURL}" "${_pGc}"
        fi
        ls -la ${_pGc}

        if [ -e "${_pGc}" ]; then
          chmod 755 ${_pGc}
          _msg "INFO: `${_pGc} --version`"
          echo loadbal > /var/lib/proxysql/mode
          echo loadbal > /var/lib/proxysql/c1r_galera_mode
          echo loadbal > /var/lib/proxysql/--mode=singlewrite_mode
          echo loadbal > /var/lib/proxysql/--mode=loadbal_mode
          chown proxysql:proxysql /var/lib/proxysql/*mode*
          echo 0 > /var/lib/proxysql/reload
          echo 0 > /var/lib/proxysql/c1r_galera_reload
          chown proxysql:proxysql /var/lib/proxysql/*reload
          rm -f /var/lib/proxysql/pxc_test_proxysql_galera_check.log
          proxysql_galera_checker --log=/var/lib/proxysql/pxc_test_proxysql_galera_check.log --debug
          cat /var/lib/proxysql/pxc_test_proxysql_galera_check.log
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: Restarting ProxySQL server..."
          fi
          _mrun "service proxysql restart"
          _write_proxysql_adm_cnf &> /dev/null
          mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf -e "SELECT * FROM scheduler\G"
          mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf -e "SELECT * FROM mysql_servers;"
        else
          _msg "OOPS: ProxySQL Galera Checker will not work!"
        fi
      else
        _msg "OOPS: ProxySQL will not work!"
      fi
    fi
  fi
}

_if_rebuild_src_on_major_os_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_rebuild_src_on_major_os_upgrade"
  fi
  _CHECKS_REMOTE_REPOS=YES
  if [ -e "/root/.run-to-excalibur.cnf" ] \
    || [ -e "/root/.run-to-daedalus.cnf" ] \
    || [ -e "/root/.run-to-chimaera.cnf" ] \
    || [ -e "/root/.run-to-beowulf.cnf" ]; then
    _CHECKS_REMOTE_REPOS=NO
    if [ -e "/root/.force.rebuild.src.on.auto.now.cnf" ]; then
      _ALLOW_HEAVY_REBUILDS=YES
    else
      _ALLOW_HEAVY_REBUILDS=NO
    fi
  else
    _ALLOW_HEAVY_REBUILDS=YES
  fi
}

_if_long_generate_on_major_os_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_long_generate_on_major_os_upgrade"
  fi
  if [ -e "/root/.run-to-excalibur.cnf" ] \
    || [ -e "/root/.run-to-daedalus.cnf" ] \
    || [ -e "/root/.run-to-chimaera.cnf" ] \
    || [ -e "/root/.run-to-beowulf.cnf" ]; then
    _ALLOW_LONG_GENERATE=NO
  else
    _ALLOW_LONG_GENERATE=YES
  fi
}

_ensure_devuan_base_files() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _ensure_devuan_base_files"
  fi
  # Ensure Devuan base-files is applied so /etc/os-release reflects Devuan
  _msg "Ensuring Devuan base-files is applied (force-confnew)"
  _BF_CANDIDATE=$(apt-cache policy base-files 2>/dev/null | awk '/Candidate: /{print $2; exit}')
  _APTOPTS="-o Dpkg::Options::=--force-confnew \
            -o Dpkg::Options::=--force-overwrite \
            -o Dpkg::Options::=--force-confdef"
  if [ ! -z "${_BF_CANDIDATE}" ]; then
    _mrun "apt-get ${_aptAllow} -y ${_APTOPTS} install base-files="${_BF_CANDIDATE}" --allow-downgrades"
  else
    _mrun "apt-get ${_aptAllow} -y ${_APTOPTS} install base-files --allow-downgrades"
  fi
  # If /etc/os-release still says Debian, try to refresh from the installed base-files
  if grep -qi 'ID=debian' /etc/os-release 2>/dev/null; then
    if [ -f /usr/lib/os-release ]; then
      cp -f /usr/lib/os-release /etc/os-release || true
    elif [ -f /usr/share/base-files/os-release ]; then
      cp -f /usr/share/base-files/os-release /etc/os-release || true
    fi
  fi
}

#
# Merged /usr on a Devuan Daedalus system upgraded in place from an older
# release. Excalibur refuses a split system (its base-files and libc6
# preinsts), and packages built on a merged system name /usr paths a split one
# does not have (the prebuilt PHP phpize and php-config call /usr/bin/sed), so
# a split system is converted here, once, with the usrmerge package. The
# conversion has no dry run and no way back, and convert-usrmerge stops at the
# first pair it cannot resolve, leaving a half-converted system that must not
# see a package operation until it runs again cleanly. So it runs only when a
# read-only forecast of that tool's own rules is clear, and a failed run stops
# this pass and every later one until it is repaired.
_usrmerge_is_split() {
  local _d
  for _d in /bin /sbin /lib; do
    if [ -d "${_d}" ] && [ ! -L "${_d}" ]; then
      return 0
    fi
  done
  return 1
}

#
# Read-only forecast of convert-usrmerge 37: its preconditions, then its
# convert_file() decision for every entry, branch for branch (symlink targets
# are compared as strings, two regular files always conflict). Prints one
# reason per line; returns 1 when the tool would stop.
_usrmerge_forecast() {
  local _rc=0 _d _imm
  if mountpoint -q /usr && [ ! -d "/run/initramfs" ]; then
    echo "/usr is a separate filesystem and there is no initramfs"
    _rc=1
  fi
  if mountpoint -q /lib/modules 2> /dev/null; then
    echo "/lib/modules is a mount point"
    _rc=1
  fi
  case "$(stat -f -c %T / 2> /dev/null)" in
    overlayfs|nfs*)
      echo "the root filesystem is $(stat -f -c %T / 2> /dev/null)"
      _rc=1
    ;;
  esac
  if awk '{ print $2 }' /proc/mounts | grep -q -E '^/(bin|sbin|lib|lib32|lib64|libx32)(/|$)'; then
    echo "a filesystem is mounted under /bin, /sbin or /lib*"
    _rc=1
  fi
  # lsattr -R also prints "<dir>:" headers; only "<flags> <path>" lines count
  _imm=$(for _d in /bin /sbin /lib /lib32 /lib64 /libx32; do
    [ -d "${_d}" ] && [ ! -L "${_d}" ] || continue
    lsattr -d "${_d}" 2> /dev/null
    lsattr -R "${_d}" 2> /dev/null
  done | awk 'NF == 2 && $1 ~ /^[-A-Za-z]+$/ && index($1, "i") { print $2 }' | head -5)
  if [ -n "${_imm}" ]; then
    echo "immutable: $(echo ${_imm})"
    _rc=1
  fi
  perl -e '
    use strict;
    use warnings;
    my %ignore = map { $_ => 1 } qw(/lib/udev/hwdb.bin);
    my $rc = 0;
    sub entries {
      my ($dir) = @_;
      opendir(my $dh, $dir) or return ();
      my @e = map { "$dir/$_" } grep { $_ ne "." && $_ ne ".." } readdir($dh);
      closedir($dh);
      return sort @e;
    }
    sub bad { print "$_[0]\n"; $rc = 1; }
    sub check {
      my ($n) = @_;
      my $u = "/usr$n";
      return if (-l $n and not -e $n and -e $u);
      return if (-d $n and not -e $u);
      return if (not -e $u);
      if (-l $n and -l $u) {
        my ($l1, $l2) = (readlink($n), readlink($u));
        my ($b) = $n =~ m#^(.+)/[^/]+$#;
        return if $l1 eq $l2 or "$b/$l1" eq $l2 or $l1 eq "/usr$b/$l2";
        return if $l1 eq $u or $l2 eq $n;
        bad("both $n and $u are links to different targets");
        return;
      }
      if (-l $n) {
        return if readlink($n) eq $u;
        bad("$n is a link and $u is not");
        return;
      }
      if (-l $u) {
        return if readlink($u) eq $n;
        bad("$u is a link and $n is not");
        return;
      }
      if (-d $n and -d $u) {
        check($_) foreach entries($n);
        return;
      }
      if (-d $n or -d $u) {
        bad("$n and $u are a directory and a file");
        return;
      }
      return if exists $ignore{$n};
      bad("both $n and $u exist");
    }
    foreach my $d (qw(/bin /sbin /lib /lib32 /lib64 /libo32 /libx32)) {
      next if -l $d or not -d $d;
      check($_) foreach entries($d);
    }
    exit $rc;
  ' || _rc=1
  if apt-get -s install usrmerge 2> /dev/null | grep -q '^Remv '; then
    echo "apt would remove packages to install usrmerge"
    _rc=1
  fi
  return ${_rc}
}

#
# Pairs BOA itself leaves on a split system that convert-usrmerge would refuse:
# /usr/bin/sh flipped to another target than /bin/sh (the two are flipped
# together, but not always in the same second), and the dated old-openssl
# copies _ssl_paths_update keeps in both /bin and /usr/bin.
_usrmerge_normalize_boa_pairs() {
  local _f
  if [ -L "/bin/sh" ] && [ -L "/usr/bin/sh" ] \
    && [ "$(readlink /bin/sh)" != "$(readlink /usr/bin/sh)" ]; then
    ln -sfn "$(readlink /bin/sh)" /usr/bin/sh
  fi
  for _f in /bin/old-openssl-*; do
    [ -e "${_f}" ] || [ -L "${_f}" ] || continue
    if [ -e "/usr${_f}" ] || [ -L "/usr${_f}" ]; then
      rm -f "${_f}"
    fi
  done
}

#
# A conversion that stopped half way must not see a package operation, so the
# pass stops before its first apt call until the system is merged.
_usrmerge_failed_guard() {
  if [ ! -e "/root/.usrmerge.failed.info" ]; then
    return 0
  fi
  if ! _usrmerge_is_split; then
    rm -f /root/.usrmerge.failed.info
    _msg "INFO: Merged /usr is complete now, the stop marker is cleared"
    return 0
  fi
  echo
  _msg "OOPS: The merged /usr conversion stopped half way on an earlier run"
  _msg "OOPS: No package can be installed or upgraded until it is finished"
  _msg "OOPS: Fix the pairs listed in /root/.usrmerge.failed.info, then run"
  _msg "OOPS: /usr/lib/usrmerge/convert-usrmerge until it reports success"
  echo
  sleep 3
  echo "Bye"
  _clean_pid_exit _usrmerge_failed_guard
}

#
# Convert a split Daedalus system to merged /usr (see _usrmerge_is_split).
# Runs after the apt full upgrade and before the major OS upgrade and the
# package installs, inside the pass, so the ltd worker and the task queues
# are held. A forecast that is not clear leaves the system split for this
# pass: the prebuilt packages are refused there (_install_boa_deb) and a hop
# to a release that requires merged /usr is refused here.
_usrmerge_enforce() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _usrmerge_enforce"
  fi
  if [ "${_OS_CODE}" != "daedalus" ] || ! _usrmerge_is_split; then
    rm -f /root/.usrmerge.refused.info
    return 0
  fi
  local _why _rc _usmLog _line _hopVar
  _msg "INFO: This system keeps /bin, /sbin and /lib apart from /usr"
  _usrmerge_normalize_boa_pairs
  _why=$(_usrmerge_forecast)
  _rc=$?
  if [ "${_rc}" -ne 0 ]; then
    _msg "ALRT: Merged /usr conversion refused, convert-usrmerge would stop at:"
    printf '%s\n' "${_why}" | head -20 | while IFS= read -r _line; do
      _msg "ALRT:   ${_line}"
    done
    printf '%s\n' "${_why}" > /root/.usrmerge.refused.info
    _msg "ALRT: Fix them and run barracuda again; prebuilt packages stay off until then"
    if [ "${_DAEDALUS_TO_EXCALIBUR}" = "YES" ]; then
      _hopVar=_DAEDALUS_TO_EXCALIBUR
      echo
      _msg "OOPS: Devuan Excalibur requires merged /usr"
      [ -e "${_barCnf}" ] && _hop_flag_set_no "${_hopVar}"
      _msg "OOPS: ${_hopVar} is now NO in ${_barCnf}"
      _msg "OOPS: Set it to YES again once this system is merged"
      echo
      sleep 3
      echo "Bye"
      _clean_pid_exit _usrmerge_enforce
    fi
    return 0
  fi
  _msg "INFO: Converting this system to merged /usr (usrmerge)..."
  _usmLog="/var/backups/usrmerge-$(date +%y%m%d-%H%M%S).log"
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold usrmerge > "${_usmLog}" 2>&1
  _rc=$?
  if [ "${_rc}" -eq 0 ] && ! _usrmerge_is_split \
    && [ -z "$(dpkg --audit 2> /dev/null)" ]; then
    rm -f /root/.usrmerge.refused.info
    _msg "INFO: This system is merged /usr now (log: ${_usmLog})"
    return 0
  fi
  {
    echo "usrmerge exit ${_rc}, log ${_usmLog}"
    grep -E "Both |is a directory|FATAL|E: |fatal" "${_usmLog}" | head -20
  } > /root/.usrmerge.failed.info
  _msg "ALRT: The merged /usr conversion failed half way (log: ${_usmLog})"
  _usrmerge_failed_guard
}

#
# Refuse a hop onto an OS where Percona serves only 8.4 (Excalibur takes its
# Percona packages from the trixie suite) unless the box already runs 8.4:
# the hop exits before the SQL phase, so 5.7 or 8.0 would cross it and find
# nothing to reinstall or upgrade from. _mode_detection calls it right after
# the cnf is read, so a refusal comes before the apt preamble, the AppArmor
# switch-off and the hop. It sets the hop flag's value to NO where a sed can
# reach it (at the line start, indented or exported), or the in-place
# Percona passes it asks for would be refused too; the rest of the line
# stays, so a block it sits in keeps its syntax. A source check catches any
# other form.
_major_os_upgrade_percona_check() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _major_os_upgrade_percona_check"
  fi
  # A php-idle pass exits before the hop (_if_php_idle_on_off), so it is
  # never refused.
  if [ "${_PHP_IDLE}" = "ON" ] || [ "${_PHP_IDLE}" = "OFF" ]; then
    return 0
  fi
  local _hopOs _hopVar _hopTgt _hopDbV _hopSrv
  # lsb-release may be missing this early, as _barracuda_cnf knows.
  _hopOs=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
  if [ -z "${_hopOs}" ]; then
    _hopOs=$(grep "^VERSION_CODENAME=" /etc/os-release 2>/dev/null | cut -d= -f2 | tr -d '"')
  fi
  [ -z "${_hopOs}" ] && _hopOs="${_OS_CODE}"
  if [ "${_TRIXIE_TO_EXCALIBUR}" = "YES" ] && [ "${_hopOs}" = "trixie" ]; then
    _hopVar=_TRIXIE_TO_EXCALIBUR
    _hopTgt="Devuan Excalibur"
  elif [ "${_DAEDALUS_TO_EXCALIBUR}" = "YES" ] && [ "${_hopOs}" = "daedalus" ]; then
    _hopVar=_DAEDALUS_TO_EXCALIBUR
    _hopTgt="Devuan Excalibur"
  elif [ "${_BOOKWORM_TO_TRIXIE}" = "YES" ] && [ "${_hopOs}" = "bookworm" ]; then
    _hopVar=_BOOKWORM_TO_TRIXIE
    _hopTgt="Debian Trixie"
  else
    return 0
  fi
  # The server binary decides wherever it exists: a partial apt transaction
  # can leave an 8.4 client next to an older server, or a server that no
  # longer runs, and it is the server that has to run after the hop. The
  # client answers only where no server binary is installed.
  if [ -x "/usr/sbin/mysqld" ]; then
    _hopSrv=$(/usr/sbin/mysqld --no-defaults -V 2>&1)
    _hopDbV=$(printf '%s\n' "${_hopSrv}" \
      | grep -oE 'Ver [0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d" " -f2 \
      | cut -d"." -f1,2)
  else
    _hopDbV=$(mysql -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d"." -f1,2)
  fi
  [ "${_hopDbV}" = "8.4" ] && return 0
  echo
  if [ -n "${_hopDbV}" ]; then
    _msg "OOPS: Not supported DB server detected ${_hopDbV}"
  else
    _msg "OOPS: The DB server version could not be read"
    if [ -n "${_hopSrv}" ]; then
      _msg "OOPS: /usr/sbin/mysqld says: $(printf '%s\n' "${_hopSrv}" | head -1)"
    fi
  fi
  _msg "OOPS: ${_hopTgt} supports only Percona 8.4"
  if [ "${_hopDbV}" = "8.0" ]; then
    _msg "OOPS: Run 'barracuda up-${_tRee} system percona-8.4' first"
  elif [ "${_hopDbV}" = "5.7" ] && [ "${_hopOs}" = "trixie" ]; then
    _msg "OOPS: Debian Trixie has no Percona 8.0 server to upgrade 5.7 through,"
    _msg "OOPS: so Percona cannot be upgraded in place on this box"
  elif [ "${_hopDbV}" = "5.7" ]; then
    _msg "OOPS: Run 'barracuda up-${_tRee} system percona-8.0' and then 'barracuda up-${_tRee} system percona-8.4' first"
  elif [ -z "${_hopDbV}" ]; then
    _msg "OOPS: The database server binary must run and report its version first"
  else
    _msg "OOPS: Upgrade Percona on this box to 8.4 in place first"
  fi
  [ -e "${_barCnf}" ] && _hop_flag_set_no "${_hopVar}"
  # Verify with source semantics, as the next run reads the cnf.
  # shellcheck disable=SC1090
  if [ -e "${_barCnf}" ] && ! bash -n "${_barCnf}" 2> /dev/null; then
    _msg "OOPS: ${_barCnf} does not parse, check ${_hopVar} in it by hand"
  elif [ -e "${_barCnf}" ] \
    && ( unset "${_hopVar}"; . "${_barCnf}" > /dev/null 2>&1; [ "${!_hopVar}" = "YES" ] ); then
    _msg "OOPS: ${_barCnf} still sets ${_hopVar}=YES, remove it by hand"
  else
    _msg "OOPS: ${_hopVar} is now NO in ${_barCnf}"
    _msg "OOPS: Set it to YES again once this box runs Percona 8.4"
  fi
  echo
  sleep 3
  echo "Bye"
  _clean_pid_exit _major_os_upgrade_percona_check
}

_php_libs_fix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_libs_fix"
  fi
  _if_to_do_fix
  _LIB_NOW=$(date +%y%m%d-%H%M)
  _LIB_NOW=${_LIB_NOW//[^0-9-]/}
  if [ ! -L "/usr/lib/librtmp.so" ] \
    || [ ! -e "/usr/lib/libwebpmux.so" ] \
    || [ ! -e "/usr/lib/libonig.so" ] \
    || [ ! -e "/usr/lib/libicuio.so" ] \
    || [ ! -e "/usr/lib/liblber.so" ] \
    || [ ! -e "/var/log/boa/._php_libs_fix_${_OS_CODE}_${_LIB_NOW}.pid" ] \
    || [ ! -e "/usr/include/gmp.h" ] \
    || [ ! -e "/usr/include/lzf.h" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Fix for PHP libs in ${_OS_DIST}/${_OS_CODE}"
    fi
    _X86_64_TEST=$(uname -m)
    if [ "${_X86_64_TEST}" = "x86_64" ]; then
      if [ -e "/usr/local/lib/icu" ]; then
        if [ -e "/usr/lib/x86_64-linux-gnu/icu" ] \
          && [ ! -L "/usr/lib/x86_64-linux-gnu/icu" ]; then
          rm -rf /var/backups/.prev_icu
          mv -f /usr/lib/x86_64-linux-gnu/icu /var/backups/.prev_icu
          ln -sfn /usr/local/lib/icu /usr/lib/x86_64-linux-gnu/icu
        else
          ln -sfn /usr/local/lib/icu /usr/lib/x86_64-linux-gnu/icu
        fi
        ln -sfn /usr/local/lib/libicudata.so /usr/lib/x86_64-linux-gnu/libicudata.so
        ln -sfn /usr/local/lib/libicui18n.so /usr/lib/x86_64-linux-gnu/libicui18n.so
        ln -sfn /usr/local/lib/libicuio.so   /usr/lib/x86_64-linux-gnu/libicuio.so
        ln -sfn /usr/local/lib/libicutest.so /usr/lib/x86_64-linux-gnu/libicutest.so
        ln -sfn /usr/local/lib/libicutu.so   /usr/lib/x86_64-linux-gnu/libicutu.so
        ln -sfn /usr/local/lib/libicuuc.so   /usr/lib/x86_64-linux-gnu/libicuuc.so
        ln -sfn /usr/local/lib/libicudata.so /usr/lib/libicudata.so
        ln -sfn /usr/local/lib/libicui18n.so /usr/lib/libicui18n.so
        ln -sfn /usr/local/lib/libicuio.so   /usr/lib/libicuio.so
        ln -sfn /usr/local/lib/libicutest.so /usr/lib/libicutest.so
        ln -sfn /usr/local/lib/libicutu.so   /usr/lib/libicutu.so
        ln -sfn /usr/local/lib/libicuuc.so   /usr/lib/libicuuc.so
      fi
      ln -sfn /usr/lib/x86_64-linux-gnu/libgmp.so  /usr/lib/libgmp.so
      ln -sfn /usr/lib/x86_64-linux-gnu/libgmp.so  /usr/lib/libgmp.so.3
      ln -sfn /usr/lib/x86_64-linux-gnu/libjpeg.so /usr/lib/libjpeg.so
      ln -sfn /usr/lib/x86_64-linux-gnu/libkrb5.so /usr/lib/libkrb5.so
      ln -sfn /usr/lib/x86_64-linux-gnu/libldap.so /usr/lib/libldap.so
      ln -sfn /usr/lib/x86_64-linux-gnu/libpng.so  /usr/lib/libpng.so
      ln -sfn /usr/lib/x86_64-linux-gnu/libXpm.so  /usr/lib/libXpm.so
      ln -sfn /usr/lib/x86_64-linux-gnu/librtmp.so /usr/lib/librtmp.so
      ln -sfn /usr/lib/x86_64-linux-gnu/libwebpmux.so /usr/lib/libwebpmux.so
      ln -sfn /usr/lib/x86_64-linux-gnu/libwebpmux.so /usr/lib/libwebpmux.so.2
      ln -sfn /usr/lib/x86_64-linux-gnu/libonig.so /usr/lib/libonig.so
      ln -sfn /usr/lib/x86_64-linux-gnu/libonig.so /usr/lib/libonig.so.4
      ln -sfn /usr/lib/x86_64-linux-gnu/libsodium.so /usr/lib/libsodium.so
      ln -sfn /usr/lib/x86_64-linux-gnu/libsodium.so /usr/lib/libsodium.so.18
      if [ -e "/usr/lib/x86_64-linux-gnu/libwebp.so.7" ] \
        && [ ! -e "/usr/lib/x86_64-linux-gnu/libwebp.so.6" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/libwebp.so.7 /usr/lib/x86_64-linux-gnu/libwebp.so.6
        ln -sfn /usr/lib/x86_64-linux-gnu/libwebp.so.7 /usr/lib/x86_64-linux-gnu/libwebp.so.6.0.2
        ln -sfn /usr/lib/x86_64-linux-gnu/libwebp.so.7 /usr/lib/libwebp.so.6
        ln -sfn /usr/lib/x86_64-linux-gnu/libwebp.so.7 /usr/lib/libwebp.so.6.0.2
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/liblber.so" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/liblber.so /usr/lib/liblber.so
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/liblber.a" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/liblber.a /usr/lib/liblber.a
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/liblber-2.5.so.0" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/liblber-2.5.so.0 /usr/lib/liblber-2.5.so.0
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/liblber-2.4.so.2" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/liblber-2.4.so.2 /usr/lib/liblber-2.4.so.2
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/libHalf.so.23" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/libHalf.so.23 /usr/lib/libHalf.so.12
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/libHalf.so" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/libHalf.so /usr/lib/libHalf.so.12
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/libIlmImf-2_2.so.23" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/libIlmImf-2_2.so.23 /usr/lib/libIlmImf-2_2.so.22
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/libIlmImf.so" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/libIlmImf.so /usr/lib/libIlmImf-2_2.so.22
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/libImath-2_2.so.23" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/libImath-2_2.so.23 /usr/lib/libImath-2_2.so.12
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/libImath.so" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/libImath.so /usr/lib/libImath-2_2.so.12
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/libIex-2_2.so.23" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/libIex-2_2.so.23 /usr/lib/libIex-2_2.so.12
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/libIex.so" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/libIex.so /usr/lib/libIex-2_2.so.12
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/libIexMath.so" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/libIexMath.so /usr/lib/libIexMath-2_2.so.12
      fi
      if [ -e "/usr/lib/x86_64-linux-gnu/libIlmThread.so" ]; then
        ln -sfn /usr/lib/x86_64-linux-gnu/libIlmThread.so /usr/lib/libIlmThread-2_2.so.12
      fi
      if [ ! -e "/usr/include/curl/curl.h" ] \
        && [ -e "/usr/include/x86_64-linux-gnu/curl/curl.h" ]; then
        ln -sfn /usr/include/x86_64-linux-gnu/curl /usr/include/curl
      fi
      if [ ! -e "/usr/include/gmp.h" ] \
        && [ -e "/usr/include/x86_64-linux-gnu/gmp.h" ]; then
        ln -sfn /usr/include/x86_64-linux-gnu/gmp.h /usr/include/gmp.h
      fi
      if [ ! -e "/usr/include/lzf.h" ] \
        && [ -e "/usr/include/liblzf/lzf.h" ]; then
        ln -sfn /usr/include/liblzf/lzf.h /usr/include/lzf.h
      fi
      if [ ! -e "/usr/lib/x86_64-linux-gnu/librtmp.so.0" ] \
        && [ -e "/usr/lib/x86_64-linux-gnu/librtmp.so.1" ]; then
        cd /usr/lib/x86_64-linux-gnu
        ln -sfn librtmp.so.1 librtmp.so.0
      fi
    fi
    touch /var/log/boa/._php_libs_fix_${_OS_CODE}_${_LIB_NOW}.pid
    touch /var/log/boa/._php_libs_fix_${_OS_CODE}_${_LIB_NOW}.pid
  fi
  ldconfig 2> /dev/null
}

_newrelic_check_fix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _newrelic_check_fix"
  fi
  _NR_FORCE_REINSTALL=NO
  _NOW_NR_V=""
  _NRS_TEST="$(which newrelic-daemon)"
  if [ ! -z "${_NRS_TEST}" ]; then
    _NOW_NR_V=$(newrelic-daemon --version 2>&1 \
      | tr -d "\n" \
      | cut -d" " -f5 \
      | awk '{ print $1}' \
      | cut -d"-" -f1 \
      | awk '{ print $1}' 2>&1)
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    if [ ! -z "${_NOW_NR_V}" ]; then
      _msg "INFO: New Relic installed: ${_NOW_NR_V} target: ${_NEW_RELIC_VRN}"
    else
      _msg "INFO: New Relic not installed, target: ${_NEW_RELIC_VRN}"
    fi
  fi
  if [ ! -z "${_NOW_NR_V}" ]; then
    if [ "${_NOW_NR_V}" != "${_NEW_RELIC_VRN}" ]; then
      _NR_FORCE_REINSTALL=YES
    fi
  else
    _NR_FORCE_REINSTALL=YES
  fi
  if [ "${_UP_NRC}" = "YES" ] \
    || [ "${_NR_FORCE_REINSTALL}" = "YES" ] \
    || [ -e /root/.force.newrelic.update.cnf ]; then
    _newrelic_update
  fi
  _NEWRELIC_APP_CFG="/etc/newrelic/newrelic.cfg"
  if [ -e "${_NEWRELIC_APP_CFG}" ]; then
    _NEWRELIC_KEY_TEST=$(grep "REPLACE_WITH_REAL_KEY" ${_NEWRELIC_APP_CFG} 2>&1)
    if [[ "${_NEWRELIC_KEY_TEST}" =~ "REPLACE_WITH_REAL_KEY" ]] \
      && [ ! -z "${_NEWRELIC_KEY}" ]; then
      sed -i "s/REPLACE_WITH_REAL_KEY/${_NEWRELIC_KEY}/g" \
        ${_NEWRELIC_APP_CFG} &> /dev/null
      wait
    fi
    sed -i "s/^loglevel=.*/loglevel=error/g" ${_NEWRELIC_APP_CFG} &> /dev/null
    wait
    _mrun "service newrelic-daemon restart"
  else
    if [ -e "/etc/init.d/newrelic-daemon" ] \
      || [ -e "/etc/init.d/newrelic-sysmond" ]; then
      _mrun "service newrelic-daemon stop"
      _mrun "update-rc.d -f newrelic-daemon remove"
      _mrun "service newrelic-sysmond stop"
      _mrun "update-rc.d -f newrelic-sysmond remove"
      _mrun "${_RMAPP} newrelic-php5 \
        newrelic-php5-common \
        newrelic-daemon \
        newrelic-sysmond"
      mv -f /etc/newrelic \
        ${_vBs}/nr/etc-newrelic-pre-${_xSrl}-${_X_VERSION}-${_NOW} &> /dev/null
      rm -f /etc/init.d/newrelic-sysmond
      rm -f /etc/init.d/newrelic-daemon
      killall -9 newrelic-daemon &> /dev/null
      killall -9 nrsysmond &> /dev/null
    fi
  fi
  _NEWRELIC_SYS_CFG="/etc/newrelic/nrsysmond.cfg"
  if [ -e "${_NEWRELIC_SYS_CFG}" ]; then
    _NEWRELIC_KEY_TEST=$(grep "REPLACE_WITH_REAL_KEY" ${_NEWRELIC_SYS_CFG} 2>&1)
    if [[ "${_NEWRELIC_KEY_TEST}" =~ "REPLACE_WITH_REAL_KEY" ]] \
      && [ ! -z "${_NEWRELIC_KEY}" ]; then
      sed -i "s/REPLACE_WITH_REAL_KEY/${_NEWRELIC_KEY}/g" \
        ${_NEWRELIC_SYS_CFG} &> /dev/null
      wait
    fi
    sed -i "s/^loglevel=.*/loglevel=error/g" \
      ${_NEWRELIC_SYS_CFG} &> /dev/null
    wait
    sed -i "s/.*pidfile=.*/pidfile=\/var\/run\/nrsysmond.pid/g" \
      ${_NEWRELIC_SYS_CFG} &> /dev/null
    wait
    if [ "${_ENABLE_NEWRELIC_SYSMOND}" = "YES" ] \
      || [ -e "/etc/boa/.enable.newrelic.sysmond.cnf" ]; then
      _mrun "service newrelic-sysmond restart"
    else
      _mrun "service newrelic-sysmond stop"
    fi
  fi
}

_rsyslog_config_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _rsyslog_config_update"
  fi
  # Never move the live config away before its replacement is known to be
  # here: a pass whose build tree lacked the template (a concurrent pass had
  # purged /opt/tmp/boa under it) moved /etc/rsyslog.conf aside, failed the
  # copy and left the box without a syslog -- and because this block only
  # acted when the live file existed, every later pass skipped it, so the
  # box stayed blind for days while the watchdog claimed a restart each
  # minute (io001, 2026-09-07). Install only from a present template, and a
  # MISSING live file is installed too, never skipped.
  if [ -x "/etc/init.d/rsyslog" ] \
    && [ -s "${_locCnf}/var/rsyslog.conf" ]; then
    if [ -e "/etc/rsyslog.conf" ]; then
      mv -f /etc/rsyslog.conf \
        /var/backups/.etc.rsyslog.conf-pre-${_xSrl}-${_X_VERSION}-${_NOW} &> /dev/null
    fi
    cp -af ${_locCnf}/var/rsyslog.conf /etc/rsyslog.conf
    # The rules keep a line tagged mysqld from any sender but root and the
    # server's own user out of the logs barracuda's SQL gate reads; with no
    # mysql user yet only root's pass, as the server writes nothing then.
    _rsyslogMyUid="$(id -u mysql 2>/dev/null)"
    [[ "${_rsyslogMyUid}" =~ ^[0-9]+$ ]] || _rsyslogMyUid=0
    sed -i "s/@MYSQL_UID@/${_rsyslogMyUid}/g" /etc/rsyslog.conf
    # postfix's package adds a second socket in its chroot with the legacy
    # $AddUnixListenSocket, which cannot carry the sender's uid; declared as
    # an input it carries it as /dev/log does, so the rules apply there too.
    if [ -e "/etc/rsyslog.d/postfix.conf" ]; then
      sed -i -E 's@^\$AddUnixListenSocket[[:space:]]+(/var/spool/postfix/dev/log)[[:space:]]*$@input(type="imuxsock" Socket="\1" Annotate="on" ParseTrusted="on")@' \
        /etc/rsyslog.d/postfix.conf
    fi
    [ -s "${_locCnf}/var/mysql-notices.conf" ] \
      && cp -af ${_locCnf}/var/mysql-notices.conf /etc/rsyslog.d/mysql-notices.conf
    [ -s "${_locCnf}/var/logrotate.d.rsyslog.conf" ] \
      && cp -af ${_locCnf}/var/logrotate.d.rsyslog.conf /etc/logrotate.d/rsyslog
    touch /var/log/mysql-notices.log
    chmod 640 /var/log/mysql-notices.log
    chown root:adm /var/log/mysql-notices.log
    _mrun "service rsyslog restart"
  elif [ -x "/etc/init.d/rsyslog" ] && [ ! -e "/etc/rsyslog.conf" ]; then
    # no template in this tree and no live config: say so, do not destroy
    echo "rsyslog: no template at ${_locCnf}/var/rsyslog.conf and no /etc/rsyslog.conf; left for the next pass"
  fi
}

#
# Running apt-get full-dist-upgrade.
_run_apt_get_dist_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _run_apt_get_dist_upgrade"
  fi
  _msg "INFO: Running apt-get upgrade..."
  _apt_clean_update_no_releaseinfo_change
  _mrun "apt-get upgrade ${_dstUpArg}"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Running apt-get dist-upgrade..."
  fi
  _mrun "apt-get dist-upgrade ${_dstUpArg}"
  _mrun "apt-get dist-upgrade ${_dstUpArg}"
  [ -e "/var/lib/man-db/auto-update" ] && rm -f /var/lib/man-db/auto-update
  _mrun "apt-get dist-upgrade ${_aptYesUnth}"
  _mrun "apt-get dist-upgrade ${_aptYesUnth}"
  [ -e "/var/lib/man-db/auto-update" ] && rm -f /var/lib/man-db/auto-update
  _mrun "apt-get install lsb-release ${_dstUpArg}"
  ### Update rsyslog configuration early
  _rsyslog_config_update
  ### Reload key services if needed early (Valkey has no reload: it is left
  ### running, as a reload never changed it)
  _mrun "service nginx reload"
  _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  for e in ${_PHP_V}; do
    if [ -e "/etc/init.d/php${e}-fpm" ] && [ -e "/opt/php${e}/bin/php" ]; then
      _php_fpm_reload_say "${e}"
    fi
  done
  nohup /var/xdrago/minute.sh > /dev/null 2>&1 &
  # Service watchdogs + guards split out of the legacy proc_num_ctrl.pl.
  for _pncw in sendmail_guard convert_guard hostname_sync \
               bind9 proxysql droplet newrelic_daemon newrelic_sysmond \
               collectd xinetd lsyncd; do
    [ -e "/var/xdrago/monitor/check/${_pncw}.sh" ] \
      && _spawn_detached "bash /var/xdrago/monitor/check/${_pncw}.sh"
  done
}

_if_post_major_os_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_post_major_os_upgrade"
  fi
  if [ -e "/root/.run_post_major_os_upgrade.info" ] \
    && [ ! -e "/root/.completed_post_major_os_upgrade.info" ]; then

    _apt_clean_update_no_releaseinfo_change
    _mrun "${_APT_UPDATE} ${_aptAllow} -qq"

    _msg "INFO: Cleaning up any systemd remnants..."
    _sysvinit_install
    _systemd_remove_apt_cmd
    _sysvinit_install

    _msg "INFO: Removing any packages orphaned by the migration process..."
    _mrun "apt-get autoremove --purge -y --purge --auto-remove -qq"
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Running apt-get autoclean..."
    fi
    _mrun "apt-get autoclean -y -qq"
    _mrun "apt-get autoremove -y --purge --auto-remove -qq"

    _msg "INFO: Running dist-upgrade to complete the system upgrade..."
    _msg "WAIT: This may take a while, please wait..."
    _apt_run_heal_dead_security_pool "dist-upgrade ${_dstUpArg}"
    _mrun "apt-get dist-upgrade ${_dstUpArg}"
    [ -e "/var/lib/man-db/auto-update" ] && rm -f /var/lib/man-db/auto-update
    if [ -e "/root/.allow.downgrades.on.same.os.dist.upgrade.cnf" ]; then
      _msg "INFO: dist-upgrade with --allow-downgrades option is used"
      _mrun "apt-get dist-upgrade ${_aptYesUnth} --allow-downgrades"
      _mrun "apt-get dist-upgrade ${_aptYesUnth} --allow-downgrades"
      [ -e "/var/lib/man-db/auto-update" ] && rm -f /var/lib/man-db/auto-update
    else
      _mrun "apt-get dist-upgrade ${_aptYesUnth}"
      _mrun "apt-get dist-upgrade ${_aptYesUnth}"
      [ -e "/var/lib/man-db/auto-update" ] && rm -f /var/lib/man-db/auto-update
    fi
    _mrun "apt-get install lsb-release ${_dstUpArg}"
    _mrun "apt-get ${_dstUpArg} install"

    ### Update base-files on daedalus if needed
    if [ -e "/root/.top-daedalus.cnf" ]; then
      # Initialize the update flag to NO
      _needsBaseFilesUpdate=NO
      # Check if /etc/os-release mentions 'daedalus'
      if grep -i 'daedalus' /etc/os-release &> /dev/null; then
        _msg "The /etc/os-release already mentions daedalus"
      else
        _msg "The /etc/os-release doesn't mention daedalus yet"
        _needsBaseFilesUpdate=YES
      fi
      # Check if apt policy for base-files mentions 'daedalus'
      if apt policy base-files | grep -i 'daedalus' &> /dev/null; then
        _msg "The apt policy base-files already mentions daedalus"
      else
        _msg "The apt policy base-files doesn't mention daedalus yet"
        _needsBaseFilesUpdate=YES
      fi
      # If any of the above checks require an update, perform the upgrade
      if [ "${_needsBaseFilesUpdate}" = "YES" ]; then
        _msg "Upgrading base-files from Devuan repository (dynamic candidate)"
        _ensure_devuan_base_files
      fi
    fi
    _ssl_paths_sync

    ### Update base-files on excalibur if needed
    if [ -e "/root/.top-excalibur.cnf" ]; then
      # Initialize the update flag to NO
      _needsBaseFilesUpdate=NO
      # Check if /etc/os-release mentions 'excalibur'
      if grep -i 'excalibur' /etc/os-release &> /dev/null; then
        _msg "The /etc/os-release already mentions excalibur"
      else
        _msg "The /etc/os-release doesn't mention excalibur yet"
        _needsBaseFilesUpdate=YES
      fi
      # Check if apt policy for base-files mentions 'excalibur'
      if apt policy base-files | grep -i 'excalibur' &> /dev/null; then
        _msg "The apt policy base-files already mentions excalibur"
      else
        _msg "The apt policy base-files doesn't mention excalibur yet"
        _needsBaseFilesUpdate=YES
      fi
      # If any of the above checks require an update, perform the upgrade
      if [ "${_needsBaseFilesUpdate}" = "YES" ]; then
        _msg "Upgrading base-files from Devuan repository (dynamic candidate)"
        _ensure_devuan_base_files
      fi
    fi

    ### Update rsyslog configuration early
    _rsyslog_config_update
    ### Reload key services if needed early (Valkey has no reload: it is left
    ### running, as a reload never changed it)
    _mrun "service nginx reload"
    _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
    for e in ${_PHP_V}; do
      if [ -e "/etc/init.d/php${e}-fpm" ] && [ -e "/opt/php${e}/bin/php" ]; then
        _php_fpm_reload_say "${e}"
      fi
    done

    _REBUILD_SRC_ON_AUTO_NOW=YES
    if [ -e "/root/.run-to-excalibur.cnf" ] \
      || [ -e "/root/.run-to-daedalus.cnf" ] \
      || [ -e "/root/.run-to-chimaera.cnf" ] \
      || [ -e "/root/.run-to-beowulf.cnf" ]; then
      _REBUILD_SRC_ON_AUTO_NOW=NO
      _php_if_versions_cleanup_cnf
    fi

    if [ "${_ALLOW_HEAVY_REBUILDS}" = "YES" ]; then
      _REBUILD_SRC_ON_AUTO_NOW=YES
    fi

    if [ -e "/root/.big_hop_on_major_os_upgrade.info" ] \
      && [ ! -e "/root/.rebuild_src_on_auto_before_reboot.info" ] \
      && [ "${_REBUILD_SRC_ON_AUTO_NOW}" = "YES" ]; then
      _msg "INFO: Time for re-installing services built from sources..."
      rm -f /var/log/boa/._php_libs_fix_*.pid
      _PURGE_MODE=OFF
      _NGX_FORCE_REINSTALL=YES
      _PHP_FORCE_REINSTALL=YES
      _SSH_FORCE_REINSTALL=YES
      _SSL_FORCE_REINSTALL=YES
      _if_reinstall_curl_src
      _if_ssl_install_src
      _sync_system_ssl_certs
      _ssl_paths_sync
      _ssl_crypto_lib_fix
      _curl_install_src
      _sshd_install_src
      _nginx_install_upgrade
      _php_install_deps
      _php_libs_fix
      _php_if_versions_cleanup_cnf
       if [ -x "/opt/php56/bin/php" ]; then
        _PHP_VERSION="${_PHP56_VRN}"
        _install_php_multi "56"
      fi
      if [ -x "/opt/php70/bin/php" ]; then
        _PHP_VERSION="${_PHP70_VRN}"
        _install_php_multi "70"
      fi
      if [ -x "/opt/php71/bin/php" ]; then
        _PHP_VERSION="${_PHP71_VRN}"
        _install_php_multi "71"
      fi
      if [ -x "/opt/php72/bin/php" ]; then
        _PHP_VERSION="${_PHP72_VRN}"
        _install_php_multi "72"
      fi
      if [ -x "/opt/php73/bin/php" ]; then
        _PHP_VERSION="${_PHP73_VRN}"
        _install_php_multi "73"
      fi
      if [ -x "/opt/php74/bin/php" ]; then
        _PHP_VERSION="${_PHP74_VRN}"
        _install_php_multi "74"
      fi
      if [ -x "/opt/php80/bin/php" ]; then
        _PHP_VERSION="${_PHP80_VRN}"
        _install_php_multi "80"
      fi
      if [ -x "/opt/php81/bin/php" ]; then
        _PHP_VERSION="${_PHP81_VRN}"
        _install_php_multi "81"
      fi
      if [ -x "/opt/php82/bin/php" ]; then
        _PHP_VERSION="${_PHP82_VRN}"
        _install_php_multi "82"
      fi
      if [ -x "/opt/php83/bin/php" ]; then
        _PHP_VERSION="${_PHP83_VRN}"
        _install_php_multi "83"
      fi
      if [ -x "/opt/php84/bin/php" ]; then
        _PHP_VERSION="${_PHP84_VRN}"
        _install_php_multi "84"
      fi
      if [ -x "/opt/php85/bin/php" ]; then
        _PHP_VERSION="${_PHP85_VRN}"
        _install_php_multi "85"
      fi
      if [ -x "/opt/php86/bin/php" ] && [ -n "${_PHP86_VRN}" ]; then
        _PHP_VERSION="${_PHP86_VRN}"
        _install_php_multi "86"
        _php_rc_cli_restore
      fi
      _PHP_VERSION=""
      _T_PHP_VRN=""
      _T_PHP_PTH=""
      _php_libs_fix
      if [ "${_STATUS}" = "UPGRADE" ]; then
        _php_ioncube_check_if_update
        _php_check_if_rebuild
      fi
      _php_install_upgrade
      _php_config_check_update
      _php_upgrade_all
      _if_install_php_newrelic
      _newrelic_check_fix
      _NGX_FORCE_REINSTALL=
      _PHP_FORCE_REINSTALL=
      _SSH_FORCE_REINSTALL=
      _SSL_FORCE_REINSTALL=
    fi
    if [ -e "/root/.run_post_major_os_upgrade.info" ]; then
      rm -f /root/.run_post_major_os_upgrade.info
    fi
    # The PHP rebuild markers mean something only while that file exists. This
    # run's record of built versions starts again here too: the steps that
    # follow can change the libraries a build links against.
    rm -f ${_pthLog}/re-installed-php*-on-post_major_os_upgrade.info
    _PHP_BUILT_IN_RUN=
    if [ -e "/root/.force.newrelic.update.cnf" ]; then
      rm -f /root/.force.newrelic.update.cnf
    fi
    if [ -e "/root/.allow.downgrades.on.same.os.dist.upgrade.cnf" ]; then
      rm -f /root/.allow.downgrades.on.same.os.dist.upgrade.cnf
    fi
    rm -f /var/log/boa/.*_crontab_*
    # The hop's package moves ignore the hold on curl and put the distro
    # binary back over the link to the BOA-built one, which then loads BOA's
    # libcurl with a version warning on every call. Relink.
    if [ -x "/usr/local/bin/curl" ] \
      && [ "$(readlink -f /usr/bin/curl 2>/dev/null)" != "/usr/local/bin/curl" ]; then
      mv -f /usr/bin/curl /usr/bin/old-curl-$(date +%y%m%d-%H%M%S)
      ln -sfn /usr/local/bin/curl /usr/bin/curl
      _msg "INFO: /usr/bin/curl linked to the BOA-built curl again"
    fi
    touch /root/.completed_post_major_os_upgrade.info
    _msg "INFO: The post_major_os_upgrade procedure is complete"
  fi
}

_complete() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _complete"
  fi
  _fix_lfd_whitelist
  _fix_lfd_uidignore
  _fix_cnf_postfix
  _re_set_default_php_cli
  if [ -d "/data/u" ]; then
    _composer_install_upgrade
  fi
  if [ "${_STATUS}" != "UPGRADE" ]; then
    _STRICT_BIN_PERMISSIONS=NO
  fi
  if [ "${_STRICT_BIN_PERMISSIONS}" = "YES" ]; then
    usermod -aG users _apt &> /dev/null
    usermod -aG users aegir &> /dev/null
    usermod -aG users bin &> /dev/null
    usermod -aG users daemon &> /dev/null
    usermod -aG users man &> /dev/null
    usermod -aG users mysql &> /dev/null
    usermod -aG users nobody &> /dev/null
    usermod -aG users root &> /dev/null
    usermod -aG users sync &> /dev/null
    usermod -aG users sys &> /dev/null
    if [ -x "/bin/dash" ] || [ -x "/usr/bin/dash" ]; then
      _symlink_to_dash
      _switch_to_dash
    elif [ -x "/bin/bash" ] || [ -x "/usr/bin/bash" ]; then
      _symlink_to_bash
      _switch_to_bash
    fi
    _strict_bin_permissions
    rm -f /etc/apt/apt.conf.d/00sandboxtmp
    rm -f /etc/apt/apt.conf.d/00temp
  fi
  _finale
}

#
# Cleanup for PHP versions list.
_if_php_idle_on_off() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_php_idle_on_off"
  fi
  # The transient stand-down uses its own /run marker holding this run's
  # PID -- never /root/.proxy.cnf, which is the permanent finalized-proxy
  # ROLE marker and must not be borrowed as a mute switch (borrowing it
  # stood down the IDS and the update channel box-wide, and a crash could
  # strand the synthetic marker forever). Consumers clear a marker whose
  # owner PID is dead, and /run clears itself on reboot, so a crash can
  # strand nothing.
  if [ "${_PHP_IDLE}" = "ON" ]; then
    [ -e "/root/.allow-php-multi-install-cleanup.cnf" ] && rm -f /root/.allow-php-multi-install-cleanup.cnf
    rm -f /var/log/boa/._php_libs_fix_*.pid
    echo $$ > /run/boa_php_idle_quiesce.pid
    pkill -9 -f '^(/bin/)?bash (-c bash )?/var/xdrago/second\.sh( |$)'
    sleep 5
    # a finalized relay keeps its panels' PHP alone: nothing parked comes
    # back there until its marker names no kept PHP
    if _php_proxy_relay_keep; then
      _msg "NOTE: this finalized proxy keeps PHP ${_PROXY_PHP_KEEP} alone, so php-idle enable brings no parked version back: remove the _XTRIM_FPM_ lines of /root/.proxy.cnf first"
      _php_if_versions_cleanup_cnf
    else
      _php_not_used_enable_again
    fi
    sed -i "s/^_PHP_IDLE.*//g" ${_barCnf}
    wait
    rm -f /run/boa_php_idle_quiesce.pid
    _php_install_deps
    _php_libs_fix
    if [ "${_STATUS}" = "UPGRADE" ]; then
      _php_ioncube_check_if_update
      _php_check_if_rebuild
    fi
    _php_install_upgrade
    _php_config_check_update
    _php_upgrade_all
    _if_install_php_newrelic
    _newrelic_check_fix
    _complete
    exit 0
  elif [ "${_PHP_IDLE}" = "OFF" ]; then
    echo $$ > /run/boa_php_idle_quiesce.pid
    pkill -9 -f '^(/bin/)?bash (-c bash )?/var/xdrago/second\.sh( |$)'
    sleep 5
    touch /root/.allow-php-multi-install-cleanup.cnf
    _php_if_versions_cleanup_cnf
    sed -i "s/^_PHP_IDLE.*//g" ${_barCnf}
    wait
    rm -f /run/boa_php_idle_quiesce.pid
    if [ -e "/root/.run-to-excalibur.cnf" ] \
      || [ -e "/root/.run-to-daedalus.cnf" ] \
      || [ -e "/root/.run-to-chimaera.cnf" ] \
      || [ -e "/root/.run-to-beowulf.cnf" ]; then
      echo " "
      _msg "Bye"
      _clean_pid_exit
    else
      _complete
      exit 0
    fi
  fi
}

#
# Whether a major OS upgrade would make the first boot with AppArmor: that boot is
# owed, or only BOA's own file holds the parameter so far, for the upgrade runs
# update-grub right before it restarts the server.
_apparmor_boot_waits() {
  _apparmor_boot_owed && return 0
  [ "$(cat /sys/module/apparmor/parameters/enabled 2> /dev/null)" = "Y" ] && return 1
  [ -e "/boot/grub/grub.cfg" ] && [ "${_aaNext}" != "1" ] && [ "${_aaRan}" != "1" ] \
    && grep -q "apparmor=1" /etc/default/grub.d/apparmor.cfg 2> /dev/null
}

#
# Do here what an earlier update-grub did not manage, for a pass that finds the
# marker file of a major OS upgrade leaves the AppArmor step out. Status 0 where
# the parameter was taken back, so that nothing waits for a boot any more. A setting
# that names no mode has nothing written for it.
_apparmor_boot_settled() {
  [ "${_aaAsked}" = "undecided" ] && return 1
  if [ "${_aaAsked}" = "off" ]; then
    _apparmor_grub_write 0 && ! _apparmor_boot_waits || return 1
    _apparmor_applied
    return 0
  fi
  [ "${_aaNext}" = "1" ] || _apparmor_grub_write 1
  return 1
}

_if_major_os_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_major_os_upgrade"
  fi
  _RUNNING_MAJOR_OS_UPGRADE=NO
  _define_loc_osr
  if [ ! -z "${_MSG_LOC}" ]; then
    # ICU precheck: the dir a normal pass leaves behind is the one the resolver
    # picks for THIS box (73.1 on chimaera and older, 76.1 from daedalus on, or
    # the _ICU_FORCE_VRN pin), so ask the resolver rather than assume 76.1: the
    # literal refused every hop off chimaera as "run a normal upgrade first".
    _resolve_icu_target
    _ICU_DOT="${_ICU_TARGET_VRN/[_-]/.}"
    [ -z "${_ICU_DOT}" ] && _ICU_DOT="76.1"
    if [ ! -e "/usr/local/lib/icu/${_ICU_DOT}" ] \
      && [ "${_LOC_OS_CODE}" != "jessie" ]; then
      echo
      _msg "OOPS: Please run normal 'barracuda up-${_tRee}' upgrade"
      _msg "OOPS: before trying to run major OS upgrade"
      echo
      sleep 3
      echo "Bye"
      _barracuda_cnf_cleanup
      _clean_pid_exit _if_major_os_upgrade_a
    fi
    # The upgrade restarts the server by itself, more than once. Where that would
    # be the first boot with AppArmor the operator's own reboot comes first.
    if _apparmor_boot_waits && ! _apparmor_boot_settled; then
      echo
      _msg "NOTE: This server has not been started with AppArmor yet, and the"
      _msg "NOTE: major OS upgrade would do that by itself in the middle of its work"
      if [ "${_aaAsked}" = "off" ]; then
        _msg "NOTE: AppArmor is off for BOA, but /boot/grub/grub.cfg still holds apparmor=1"
        _msg "NOTE: Have update-grub work first, then run the major OS upgrade again"
      elif [ "${_aaAsked}" = "undecided" ]; then
        _apparmor_undecided_say "put that right first, then run the major OS upgrade again"
      elif [ "${_aaNext}" != "1" ]; then
        _msg "NOTE: /boot/grub/grub.cfg does not hold apparmor=1 yet: have update-grub work"
        _msg "NOTE: first, or set _APPARMOR_MODE=OFF to go on without AppArmor"
      else
        _msg "NOTE: Use 'boa reboot' command first, then run the major OS upgrade again"
        if [ -e "/root/.run-to-excalibur.cnf" ] \
          || [ -e "/root/.run-to-daedalus.cnf" ] \
          || [ -e "/root/.run-to-chimaera.cnf" ] \
          || [ -e "/root/.run-to-beowulf.cnf" ]; then
          _msg "NOTE: The one asked for by its marker file goes on by itself after it"
        fi
      fi
      echo
      sleep 3
      echo "Bye"
      _barracuda_cnf_cleanup
      _clean_pid_exit _if_major_os_upgrade_f
    fi
    if [ -e "/root/.run-to-excalibur.cnf" ] \
      || [ -e "/root/.run-to-daedalus.cnf" ] \
      || [ -e "/root/.run-to-chimaera.cnf" ] \
      || [ -e "/root/.run-to-beowulf.cnf" ]; then
      _AUTOPILOT=YES
    fi
    _msg "MODE: ${_MSG_LOC} upgrade"
    echo
    _msg "RLLY: Have you created a Fresh Backup Snapshot of this VM?"
    echo
    sleep 5
    _msg "ATTN: You have to be prepared in case the upgrade will fail"
    _msg "ATTN: You have to be prepared for a crash of this system"
    _msg "ATTN: This procedure is well tested but things happen!"
    echo
    sleep 5
    _tPrmt="Are you sure you want to proceed?"
    _tPrmt=$(echo -n ${_tPrmt} | fmt -su -w 2500 2>&1)
    if _prompt_yes_no "${_tPrmt}?" ; then
      true
      echo
      _msg "FINE: But you can still hit ctrl-c to stop if you wish"
      _msg "WAIT: We need a minute to stop all running cron tasks..."
      _mrun "service cron stop"
    else
      echo
      _msg "FINE: Please try again later once you are ready"
      sleep 3
      _clean_pid_exit _if_major_os_upgrade_b
    fi
    echo
    sleep 5
    _msg "WAIT: This major system upgrade will start in 60s..."
    sleep 15
    _msg "WAIT: ...it will start in 45s..."
    sleep 15
    _msg "WAIT: ...it will start in 30s..."
    sleep 15
    _msg "WAIT: ...it will start in 15s..."
    sleep 5
    _msg "ATTN: Ten seconds left to hit ctrl-c to stop..."
    sleep 10
    # Only from here on is this an upgrade that keeps AppArmor off: a "no" and a
    # stop at the question or in the countdown leave an ordinary run, whose exit
    # puts the chosen mode back. Without a marker file the run started as one,
    # with the profiles loaded.
    _RUNNING_MAJOR_OS_UPGRADE=YES
    if [ "${_aaKeptInThisRun}" = "YES" ]; then
      _aaKeptInThisRun=NO
      _apparmor_unload
      _apparmor_window end
    fi
    _msg "INFO: ${_MSG_LOC} upgrade in progress..."
    echo
    _msg "HINT: Commands to run in another terminal window to watch details"
    _msg "INFO: tail -f ${_LOG_INFO}"
    _msg "ERRR: tail -f ${_LOG_ERRR}"
    echo
    touch /root/.skip-aegir-master-upgrade.cnf
    if [ -e "/root/.run_post_major_os_upgrade.info" ]; then
      rm -f /root/.run_post_major_os_upgrade.info
    fi
    rm -f ${_pthLog}/re-installed-php*-on-post_major_os_upgrade.info
    _PHP_BUILT_IN_RUN=
    if [ -e "/root/.completed_post_major_os_upgrade.info" ]; then
      rm -f /root/.completed_post_major_os_upgrade.info
    fi
    if [ -e "/root/.big_hop_on_major_os_upgrade.info" ]; then
      rm -f /root/.big_hop_on_major_os_upgrade.info
    fi
    _check_dns_settings
    rm -f ${_pthLog}/ruby-sys-clean-reload.log
    # Parked so no BOA cron job runs while the packages move; put back at the
    # end of this pass, or by _clean_pid_exit when it stops before. Never onto
    # an existing name, where mv would move the tree inside it.
    _xdrago_wait_restore
    if [ -d "/var/xdrago" ] && [ ! -e "/var/xdrago_wait" ]; then
      mv -f /var/xdrago /var/xdrago_wait &> /dev/null
    fi
    rm -f ${_mtrNgx}/pre.d/nginx_speed_purge.conf
    if [ -e "/etc/init.d/bind" ]; then
      rm -f /etc/init.d/bind
    fi
    _apt_clean_update_no_releaseinfo_change
    ###
    for _PKG in collectd; do
      if _pkg_installed "${_PKG}"; then
        _mrun "apt-get remove ${_PKG} -y --purge --auto-remove -qq"
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "PCKG: ${_PKG} removed as requested."
        fi
      fi
    done
    ###
    for _PKG in libmariadb3 mariadb-common mailutils; do
      if _pkg_installed "${_PKG}"; then
        _mrun "apt-get remove --purge ${_PKG} -y -qq"
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "PCKG: ${_PKG} removed as requested."
        fi
      fi
    done
    ###
#     _mrun "apt-get remove dbus -y --purge --auto-remove -qq"
#     if [ -e "/usr/share/dbus-1" ]; then
#       rm -f /usr/share/dbus-1/*/*freedesktop*
#     fi
    ###
    ### Make sure that mariadb related packages are locked in apt.
    if [ ! -e "/etc/apt/preferences.d/mariadb-common" ]; then
      echo -e 'Package: libmariadb3\nPin: release *\nPin-Priority: -1' > /etc/apt/preferences.d/mariadb-common
      echo -e '\n\nPackage: mariadb-common\nPin: release *\nPin-Priority: -1' >> /etc/apt/preferences.d/mariadb-common
      echo -e '\n\nPackage: mailutils\nPin: release *\nPin-Priority: -1' >> /etc/apt/preferences.d/mariadb-common
      _apt_clean_update_no_releaseinfo_change
    fi
    ###
    _NGINX_GET_DPKG=$(dpkg --get-selections | grep mariadb-common | grep 'hold$' 2>&1)
    if [[ ! "${_NGINX_GET_DPKG}" =~ "hold" ]]; then
      aptitude hold libmariadb3 &> /dev/null
      aptitude hold mariadb-common &> /dev/null
      aptitude hold mailutils &> /dev/null
      echo "libmariadb3 hold" | dpkg --set-selections &> /dev/null
      echo "mariadb-common hold" | dpkg --set-selections &> /dev/null
      echo "mailutils hold" | dpkg --set-selections &> /dev/null
      _apt_clean_update_no_releaseinfo_change
    fi
    ###
    for _PKG in nginx-extras nginx nginx-common nginx-full percona-release; do
      if _pkg_installed "${_PKG}"; then
        _mrun "apt-get remove ${_PKG} -y -qq"
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "PCKG: ${_PKG} removed as requested."
        fi
      fi
    done
    ###
    ### Make sure that nginx packages are locked in apt.
    if [ ! -e "/etc/apt/preferences.d/nginx-common" ]; then
      rm -f /etc/apt/preferences.d/nginx
      echo -e 'Package: nginx\nPin: release *\nPin-Priority: -1' > /etc/apt/preferences.d/nginx-common
      echo -e '\n\nPackage: nginx-common\nPin: release *\nPin-Priority: -1' >> /etc/apt/preferences.d/nginx-common
      _apt_clean_update_no_releaseinfo_change
    fi
    ###
    _NGINX_GET_DPKG=$(dpkg --get-selections | grep nginx-common | grep 'hold$' 2>&1)
    if [[ ! "${_NGINX_GET_DPKG}" =~ "hold" ]]; then
      aptitude hold nginx &> /dev/null
      aptitude hold nginx-common &> /dev/null
      echo "nginx hold" | dpkg --set-selections &> /dev/null
      echo "nginx-common hold" | dpkg --set-selections &> /dev/null
      _apt_clean_update_no_releaseinfo_change
    fi
    ###
    ### Make sure that percona-release package is locked in apt.
    if [ ! -e "/etc/apt/preferences.d/percona-release" ]; then
      echo -e 'Package: percona-release\nPin: release *\nPin-Priority: -1' > /etc/apt/preferences.d/percona-release
      _apt_clean_update
    fi
    ###
    _PERC_GET_DPKG=$(dpkg --get-selections | grep percona-release | grep 'hold$' 2>&1)
    if [[ ! "${_PERC_GET_DPKG}" =~ "hold" ]]; then
      aptitude hold percona-release &> /dev/null
      echo "percona-release hold" | dpkg --set-selections &> /dev/null
      _apt_clean_update
    fi
    ###
    if [ "${_LOC_OS_CODE}" = "jessie" ]; then
      _mrun "apt-get remove gnome-tweak-tool -y --purge --auto-remove -qq"
    fi
    if [ "${_LOC_OS_CODE}" = "stretch" ]; then
      _mrun "apt-get remove libpam-systemd -y --purge --auto-remove -qq"
    fi
    echo "curl install"                | dpkg --set-selections &> /dev/null
    echo "git install"                 | dpkg --set-selections &> /dev/null
    echo "git-core install"            | dpkg --set-selections &> /dev/null
    echo "git-man install"             | dpkg --set-selections &> /dev/null
    echo "libldap-common install"      | dpkg --set-selections &> /dev/null
    echo "libldap-dev install"         | dpkg --set-selections &> /dev/null
    echo "libldap2-dev install"        | dpkg --set-selections &> /dev/null
    echo "libssl-dev install"          | dpkg --set-selections &> /dev/null
    echo "nginx install"               | dpkg --set-selections &> /dev/null
    echo "nginx-common install"        | dpkg --set-selections &> /dev/null
    echo "openssh-client install"      | dpkg --set-selections &> /dev/null
    echo "openssh-server install"      | dpkg --set-selections &> /dev/null
    echo "openssh-sftp-server install" | dpkg --set-selections &> /dev/null
    echo "openssl install"             | dpkg --set-selections &> /dev/null
    echo "percona-release install"     | dpkg --set-selections &> /dev/null
    echo "ssh install"                 | dpkg --set-selections &> /dev/null
    echo "sysvinit-core install"       | dpkg --set-selections &> /dev/null
    echo "sysvinit-utils install"      | dpkg --set-selections &> /dev/null
    echo "zlib1g install"              | dpkg --set-selections &> /dev/null
    echo "zlib1g-dev install"          | dpkg --set-selections &> /dev/null
    echo "zlibc install"               | dpkg --set-selections &> /dev/null
    ###
    ### Run pre-migration upgrade in the current OS version.
    _mrun "apt-get upgrade ${_nrmUpArg}"
    ###
    ### Check if we can continue.
    _AUDIT_DPKG=$(dpkg --audit 2>&1)
    if [ ! -z "${_AUDIT_DPKG}" ]; then
      _msg "ALRT! I can not continue until dpkg --audit is clean"
      _msg "ALRT! ${_AUDIT_DPKG}"
      _msg "ALRT! Aborting installer NOW!"
      _clean_pid_exit _if_major_os_upgrade_c
    fi
    _HOLD_TEST_DPKG=$(dpkg --get-selections | grep 'hold$' 2>&1)
    if [ ! -z "${_HOLD_TEST_DPKG}" ]; then
      _msg "ALRT! I can not continue until these packages are un-hold"
      _msg "ALRT! ${_HOLD_TEST_DPKG}"
      _msg "ALRT! Aborting installer NOW!"
      _clean_pid_exit _if_major_os_upgrade_d
    fi
    _HOLD_TEST_ATE=$(aptitude search "~ahold" 2>&1)
    if [ ! -z "${_HOLD_TEST_ATE}" ]; then
      _msg "ALRT! I can not continue until these packages are un-hold"
      _msg "ALRT! ${_HOLD_TEST_ATE}"
      _msg "ALRT! Aborting installer NOW!"
      _clean_pid_exit _if_major_os_upgrade_e
    fi
    ###
    ### Switching db gears on the fly.
    if [ "${_TGT_OSN}" = "Debian" ] || [ "${_TGT_OSN}" = "Devuan" ]; then
      _NEW_OSN=debian
    fi
    _OS_CODE="${_NEW_OS_CODE}"
    if [ "${_OS_CODE}" = "excalibur" ]; then
      _SQL_NEW_OS_CODE=trixie
    elif [ "${_OS_CODE}" = "daedalus" ]; then
      _SQL_NEW_OS_CODE=bookworm
    elif [ "${_OS_CODE}" = "chimaera" ]; then
      _SQL_NEW_OS_CODE=bullseye
    elif [ "${_OS_CODE}" = "beowulf" ]; then
      _SQL_NEW_OS_CODE=buster
    else
      _SQL_NEW_OS_CODE="${_OS_CODE}"
    fi
    ###
    ### Switching other gears on the fly first.
    _APT_SRC_TEST=$(ls -la /etc/apt/sources.list.d/* 2>&1)
    if [[ ! "${_APT_SRC_TEST}" =~ "No such file" ]]; then
      sed -i "s/${_LOC_OS_CODE}/${_SQL_NEW_OS_CODE}/g" /etc/apt/sources.list.d/*
    fi
    ###
    ### Now overwriting db gears apt sources.
    _if_sql_keyring_apt_update
    ###
    ### Switching system gears on the fly.
    if [ "${_TGT_OSN}" = "Devuan" ]; then
      if [ -n "${_LOCAL_DEVUAN_MIRROR}" ]; then
        _TGT_MRR="${_LOCAL_DEVUAN_MIRROR}"
      else
        _DVN_MRR="$(_find_fast_devuan_mirror)"
        if [ -n "${_DVN_MRR}" ]; then
          _TGT_MRR="${_DVN_MRR}"
        else
          _TGT_MRR="http://deb.devuan.org/merged"
        fi
      fi
      # The hop's TARGET suite must be served by the mirror written; an
      # archived one moves to the archive (beowulf today, chimaera next).
      _TGT_MRR="$(_pick_devuan_suite_mirror "${_NEW_OS_CODE}" "${_TGT_MRR}")"
      echo "## DEVUAN MAIN REPOSITORIES" > ${_aptLiSys}
      echo "deb ${_TGT_MRR} ${_NEW_OS_CODE} main contrib non-free" >> ${_aptLiSys}
      echo "deb-src ${_TGT_MRR} ${_NEW_OS_CODE} main contrib non-free" >> ${_aptLiSys}
      echo "" >> ${_aptLiSys}
      # Decided by the mirror chosen, not the suite name: the archive serves
      # <suite>-security but no -updates for any release.
      if [ "${_TGT_MRR}" != "${_ARCHIVE_DEVUAN_MIRROR}" ]; then
        echo "## DEVUAN MAJOR BUG FIX UPDATES produced after the final release" >> ${_aptLiSys}
        echo "deb ${_TGT_MRR} ${_NEW_OS_CODE}-updates main contrib non-free" >> ${_aptLiSys}
        echo "deb-src ${_TGT_MRR} ${_NEW_OS_CODE}-updates main contrib non-free" >> ${_aptLiSys}
        echo "" >> ${_aptLiSys}
        if [ "${_USE_BACKPORTS}" = "YES" ]; then
          echo "## DEVUAN BACKPORTS REPOSITORY" >> ${_aptLiSys}
          echo "deb ${_TGT_MRR} ${_NEW_OS_CODE}-backports main contrib non-free" >> ${_aptLiSys}
          echo "deb-src ${_TGT_MRR} ${_NEW_OS_CODE}-backports main contrib non-free" >> ${_aptLiSys}
          echo "" >> ${_aptLiSys}
        fi
      fi
      echo "## DEVUAN SECURITY UPDATES" >> ${_aptLiSys}
      echo "deb ${_TGT_MRR} ${_NEW_OS_CODE}-security main contrib non-free" >> ${_aptLiSys}
      echo "deb-src ${_TGT_MRR} ${_NEW_OS_CODE}-security main contrib non-free" >> ${_aptLiSys}
      if [ -e "/etc/apt/apt.conf" ]; then
        rm -f /etc/apt/apt.conf
      fi
      ###
      ### Add devuan-keyring first. Verified, because _mrun cannot fail and a
      ### keyring that never arrived leaves the box unable to authenticate the
      ### suite it has just been pointed at.
      _apt_clean_update_no_releaseinfo_change
      _mrun "${_APT_UPDATE} ${_aptAllow}"
      # The keyring upgrade ships a new archive keyring file under
      # /etc/apt/trusted.gpg.d and dpkg asks about the conffile; there is no
      # terminal here and the new file is the one wanted, so say so.
      _mrun "${_INITINS} -o Dpkg::Options::=--force-confnew devuan-keyring"
      if ! _pkg_installed "devuan-keyring"; then
        _mrun "${_APT_UPDATE} ${_aptAllow}"
        _mrun "${_INITINS} -o Dpkg::Options::=--force-confnew devuan-keyring"
        if ! _pkg_installed "devuan-keyring"; then
          _msg "WARN: devuan-keyring is missing after the sources switch -- APT cannot verify the new archive"
        fi
      fi
    else
      # The hop's TARGET suite must be served by the hosts written: a release
      # Debian has archived since this chain was written (buster, and
      # bullseye as of 2026-08-31) comes from the archive, resolved per pool.
      _debian_apt_sources_resolve "${_NEW_OS_CODE}" ""
      _NEW_APT_MIRROR="${_DEB_APT_MIRROR}"
      _NEW_APT_REPSRC="${_DEB_APT_REPSRC}"
      _NEW_SEC_MIRROR="${_DEB_SEC_MIRROR}"
      _NEW_SEC_REPSRC="${_DEB_SEC_REPSRC}"
      echo "## DEBIAN MAIN REPOSITORIES" > ${_aptLiSys}
      echo "deb http://${_NEW_APT_MIRROR} ${_NEW_OS_CODE} main contrib non-free" >> ${_aptLiSys}
      echo "deb-src http://${_NEW_APT_MIRROR} ${_NEW_OS_CODE} main contrib non-free" >> ${_aptLiSys}
      echo "" >> ${_aptLiSys}
      if [ -n "${_NEW_APT_REPSRC}" ]; then
        echo "## DEBIAN MAJOR BUG FIX UPDATES produced after the final release" >> ${_aptLiSys}
        echo "deb http://${_NEW_APT_MIRROR} ${_NEW_APT_REPSRC} main contrib non-free" >> ${_aptLiSys}
        echo "deb-src http://${_NEW_APT_MIRROR} ${_NEW_APT_REPSRC} main contrib non-free" >> ${_aptLiSys}
        echo "" >> ${_aptLiSys}
      fi
      if [ -n "${_NEW_SEC_MIRROR}" ]; then
        echo "## DEBIAN SECURITY UPDATES" >> ${_aptLiSys}
        echo "deb http://${_NEW_SEC_MIRROR} ${_NEW_SEC_REPSRC} main contrib non-free" | fmt -su -w 2500 >> ${_aptLiSys}
        echo "deb-src http://${_NEW_SEC_MIRROR} ${_NEW_SEC_REPSRC} main contrib non-free" | fmt -su -w 2500 >> ${_aptLiSys}
      else
        echo "## DEBIAN SECURITY UPDATES are no longer served for ${_NEW_OS_CODE}" >> ${_aptLiSys}
      fi
      if [ -n "${_DEB_BPO_SUITE}" ]; then
        echo "" >> ${_aptLiSys}
        echo "## DEBIAN BACKPORTS REPOSITORY" >> ${_aptLiSys}
        echo "deb http://${_NEW_APT_MIRROR} ${_DEB_BPO_SUITE} main contrib non-free" | fmt -su -w 2500 >> ${_aptLiSys}
        echo "deb-src http://${_NEW_APT_MIRROR} ${_DEB_BPO_SUITE} main contrib non-free" | fmt -su -w 2500 >> ${_aptLiSys}
      fi
      if [ -e "/etc/apt/apt.conf" ]; then
        rm -f /etc/apt/apt.conf
      fi
    fi
    ###
    ### Make sure that systemd packages are locked in apt.
    if [ ! -e "/etc/apt/preferences.d/offsystemd" ]; then
      rm -f /etc/apt/preferences.d/systemd
      echo -e 'Package: systemd\nPin: release *\nPin-Priority: -1' > /etc/apt/preferences.d/offsystemd
      echo -e '\n\nPackage: *systemd*\nPin: release *\nPin-Priority: -1' >> /etc/apt/preferences.d/offsystemd
    fi
    ###
    ### Update packages registry.
    _apt_clean_update_no_releaseinfo_change
    _mrun "${_APT_UPDATE} ${_aptAllow} -qq"
    ###
    ### Two step upgrade with apt-get only.
    _mrun "apt-get install apt -t ${_NEW_OS_CODE} ${_dstUpArg}"
    _apt_clean_update_no_releaseinfo_change
    _mrun "${_APT_UPDATE} ${_aptAllow} -qq"
    ###
    ### Requirement for Debian Stretch to Devuan Beowulf migration.
    ### The libtinfo package needs to be upgraded to prevent breaks.
    if [ "${_LOC_OS_CODE}" = "stretch" ]; then
      _mrun "apt-get install libtinfo6 ${_dstUpArg}"
    fi
    ###
    ### Note that this upgrade does not complete the migration yet. The target
    ### suite's security pool can be one the mirror no longer serves (the
    ### chimaera pool since Debian 11 left LTS): drop it and go on rather
    ### than let apt abort the whole move on the 404s. Devuan's own builds
    ### rank below Debian's by version string, so allow the downgrades the
    ### dist-upgrade below already allows.
    _apt_run_heal_dead_security_pool "upgrade ${_dstUpArg} --allow-downgrades"
    _mrun "apt-get upgrade ${_dstUpArg} --allow-downgrades"
    _mrun "apt-get install apt dpkg aptitude util-linux ${_dstUpArg}"
    ###
    ### Back to BOA stuff re-install as needed.
    if [ -e "/etc/init.d/bind9" ] && [ ! -e "/etc/init.d/bind" ]; then
      ln -sfn /etc/init.d/bind9 /etc/init.d/bind
    fi
    if [ -e "${_mtrInc}/nginx_vhost_common.conf" ]; then
      if [ -e "/root/.debug.cnf" ]; then
        mv -f /etc/init.d/networking /etc/init.d/networking.bak
        cp -af /etc/init.d/networking.dpkg-dist /etc/init.d/networking
        chmod 755 /etc/init.d/networking
        ls -la /etc/init.d/networking
      fi
    fi
    if [ -d "/var/www/cgp" ]; then
      _mrun "apt-get install collectd ${_dstUpArg}"
    fi
    _mrun "apt-get install lsb-release ${_dstUpArg}"
    if [ "${_LOC_OS_CODE}" != "excalibur" ]; then
      _mrun "apt-get install libc-client2007e-dev ${_dstUpArg}"
    fi
    ###
    ### Make sure that org.freedesktop.systemd1 was not atempted by dbus.
#     _mrun "apt-get remove dbus -y --purge --auto-remove -qq"
#     if [ -e "/usr/share/dbus-1" ]; then
#       rm -f /usr/share/dbus-1/*/*freedesktop*
#     fi
    ###
    ### Fix any broken packages.
    _apt_clean_update_no_releaseinfo_change
    _mrun "apt-get --fix-broken install -y"
    ###
    ### Make sure that sysvinit-core is still installed and systemd removed.
    _sysvinit_install
    _systemd_remove_apt_cmd
    _sysvinit_install
    ###
    ### Prepare for the last step.
    if [ "${_TGT_OSN}" = "Devuan" ]; then
      ###
      ### The last step before migration to Devuan is to switch to eudev.
      ### Jessie exception needs testing, though.
      if [ "${_LOC_OS_CODE}" != "jessie" ]; then
        _mrun "apt-get install eudev ${_dstUpArg}"
      fi
    fi
    ###
    ### Upgrade all packages so that you have the latest versions.
    if [ "${_LOC_OS_CODE}" = "stretch" ]; then
      _mrun "apt-get upgrade ${_dstUpArg}"
      #_mrun "apt-get full-upgrade ${_dstUpArg}"
      _mrun "apt-get install lsb-release ${_dstUpArg}"
    else
      _mrun "apt-get upgrade ${_dstUpArg} --allow-downgrades"
      _mrun "apt-get install lsb-release ${_dstUpArg}"
    fi
    ###
    ### Force install/upgrade to give it another chance to complete.
    _mrun "apt-get ${_dstUpArg} install"
    ###
    ### Upgrade again all packages so that you have the latest versions.
    if [ "${_LOC_OS_CODE}" = "stretch" ]; then
      _mrun "apt-get upgrade ${_dstUpArg}"
      #_mrun "apt-get full-upgrade ${_dstUpArg}"
      _mrun "apt-get install lsb-release ${_dstUpArg}"
    else
      _mrun "apt-get upgrade ${_dstUpArg} --allow-downgrades"
      _mrun "apt-get install lsb-release ${_dstUpArg}"
    fi
    _mrun "apt-get upgrade -y"
    ###
    ### Make sure that sysvinit-core is still installed and systemd removed.
    _sysvinit_install
    _systemd_remove_apt_cmd
    _sysvinit_install
    ###
    ### Finally, the proper dist-upgrade time.
    ### Note that Debian to Devuan migration always requires
    ### the key dist-upgrade step to be run AFTER reboot!
    _FORCE_REBUILD_SRC_ON_AUTO_NOW=NO
    if [ "${_LOC_OS_CODE}" = "trixie" ] && [ "${_TGT_OSN}" = "Devuan" ]; then
      echo
      _msg "ATTN: NOTE! Debian Trixie to Devuan migration"
      _msg "ATTN: requires the key dist-upgrade step AFTER reboot, so"
      _msg "ATTN: you MUST RUN ANOTHER Barracuda upgrade after reboot"
    elif [ "${_LOC_OS_CODE}" = "bookworm" ] && [ "${_TGT_OSN}" = "Devuan" ]; then
      echo
      _msg "ATTN: NOTE! Debian Bookworm to Devuan migration"
      _msg "ATTN: requires the key dist-upgrade step AFTER reboot, so"
      _msg "ATTN: you MUST RUN ANOTHER Barracuda upgrade after reboot"
    elif [ "${_LOC_OS_CODE}" = "bullseye" ] && [ "${_TGT_OSN}" = "Devuan" ]; then
      echo
      _msg "ATTN: NOTE! Debian Bullseye to Devuan migration"
      _msg "ATTN: requires the key dist-upgrade step AFTER reboot, so"
      _msg "ATTN: you MUST RUN ANOTHER Barracuda upgrade after reboot"
    elif [ "${_LOC_OS_CODE}" = "buster" ] && [ "${_TGT_OSN}" = "Devuan" ]; then
      echo
      _msg "ATTN: NOTE! Debian Buster to Devuan migration"
      _msg "ATTN: requires the key dist-upgrade step AFTER reboot, so"
      _msg "ATTN: you MUST RUN ANOTHER Barracuda upgrade after reboot"
    elif [ "${_LOC_OS_CODE}" = "stretch" ] && [ "${_TGT_OSN}" = "Devuan" ]; then
      echo
      _msg "ATTN: NOTE! Debian Stretch to Devuan migration"
      _msg "ATTN: requires the key dist-upgrade step AFTER reboot, so"
      _msg "ATTN: you MUST RUN ANOTHER Barracuda upgrade after reboot"
    elif [ "${_LOC_OS_CODE}" = "jessie" ] && [ "${_TGT_OSN}" = "Devuan" ]; then
      echo
      _msg "ATTN: NOTE! Debian Jessie to Devuan migration"
      _msg "ATTN: requires the key dist-upgrade step AFTER reboot, so"
      _msg "ATTN: you MUST RUN ANOTHER Barracuda upgrade after reboot"
    else
      echo
      _apt_run_heal_dead_security_pool "dist-upgrade ${_dstUpArg} --allow-downgrades"
      _mrun "apt-get dist-upgrade ${_dstUpArg} --allow-downgrades"
      [ -e "/var/lib/man-db/auto-update" ] && rm -f /var/lib/man-db/auto-update
      _mrun "apt-get dist-upgrade ${_aptYesUnth} --allow-downgrades"
      _mrun "apt-get dist-upgrade ${_aptYesUnth} --allow-downgrades"
      [ -e "/var/lib/man-db/auto-update" ] && rm -f /var/lib/man-db/auto-update
      _mrun "apt-get install lsb-release ${_dstUpArg}"
      # libc-bin's conffile just replaced /etc/ld.so.conf.d/libc.conf: put the
      # BOA OpenSSL library paths back before anything links or downloads.
      _ssl_paths_sync
      ###
      if [ "${_LOC_OS_CODE}" = "daedalus" ] && [ "${_NEW_OS_CODE}" = "excalibur" ]; then
        _useFast=daedalus
        _nextOS=Excalibur
      elif [ "${_LOC_OS_CODE}" = "chimaera" ] && [ "${_NEW_OS_CODE}" = "daedalus" ]; then
        _useFast=chimaera
        _nextOS=Daedalus
      else
        _useFast=NO
      fi
      if [ "${_useFast}" != "NO" ]; then
        ###
        ### Fix PHP early
        ###
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "DIST: Special procedure for ${_LOC_OS_CODE} to ${_NEW_OS_CODE} upgrade"
        fi
        ###
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "TRCK: Removing libldap packages for a clean start"
        fi
        ###
        for _PKG in libldap-common libldap2-dev libldap-dev; do
          if _pkg_installed "${_PKG}"; then
            _mrun "apt-get remove ${_PKG} -y -qq"
            if [ "${_DEBUG_MODE}" = "YES" ]; then
              _msg "PCKG: ${_PKG} removed as requested."
            fi
          fi
        done
        ###
        _apt_clean_update
        ###
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "TRCK: Installing now libldap packages from ${_useFast}"
        fi
        if [ -n "${_LOCAL_DEVUAN_MIRROR}" ]; then
          _MIRROR="${_LOCAL_DEVUAN_MIRROR}"
        else
          _DVN_MRR="$(_find_fast_devuan_mirror)"
          if [ -n "${_DVN_MRR}" ]; then
            _MIRROR="${_DVN_MRR}"
          else
            _MIRROR="http://deb.devuan.org/merged"
          fi
        fi
        echo "## DEVUAN MAIN REPOSITORIES" > /etc/apt/sources.list.d/${_useFast}.list
        echo "deb ${_MIRROR} ${_useFast} main contrib non-free" >> /etc/apt/sources.list.d/${_useFast}.list
        echo "deb-src ${_MIRROR} ${_useFast} main contrib non-free" >> /etc/apt/sources.list.d/${_useFast}.list
        echo "" >> /etc/apt/sources.list.d/${_useFast}.list
        echo "## DEVUAN MAJOR BUG FIX UPDATES produced after the final release" >> /etc/apt/sources.list.d/${_useFast}.list
        echo "deb ${_MIRROR} ${_useFast}-updates main contrib non-free" >> /etc/apt/sources.list.d/${_useFast}.list
        echo "deb-src ${_MIRROR} ${_useFast}-updates main contrib non-free" >> /etc/apt/sources.list.d/${_useFast}.list
        echo "" >> /etc/apt/sources.list.d/${_useFast}.list
        echo "## DEVUAN SECURITY UPDATES" >> /etc/apt/sources.list.d/${_useFast}.list
        echo "deb ${_MIRROR} ${_useFast}-security main contrib non-free" >> /etc/apt/sources.list.d/${_useFast}.list
        echo "deb-src ${_MIRROR} ${_useFast}-security main contrib non-free" >> /etc/apt/sources.list.d/${_useFast}.list
        if [ "${_USE_BACKPORTS}" = "YES" ]; then
          echo "" >> /etc/apt/sources.list.d/${_useFast}.list
          echo "## DEVUAN BACKPORTS REPOSITORY" >> /etc/apt/sources.list.d/${_useFast}.list
          echo "deb ${_MIRROR} ${_useFast}-backports main contrib non-free" >> /etc/apt/sources.list.d/${_useFast}.list
          echo "deb-src ${_MIRROR} ${_useFast}-backports main contrib non-free" >> /etc/apt/sources.list.d/${_useFast}.list
        fi
        echo "Acquire::Check-Valid-Until \"false\";" >> /etc/apt/apt.conf
        _apt_clean_update
        for _PKG in libldap-common libldap2-dev; do
          if ! _pkg_installed "${_PKG}"; then
            _mrun "apt-get install -t ${_useFast} ${_PKG} ${_aptYesUnth}"
            _mrun "apt-get install -t ${_useFast}-security ${_PKG} ${_aptYesUnth}"
          fi
        done
        ###
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "TRCK: Locking libldap packages to prevent upgrade on ${_nextOS}"
        fi
        ### Make sure that libldap packages are locked in apt.
        echo -e 'Package: libldap-common\nPin: release *\nPin-Priority: -1' > /etc/apt/preferences.d/libldap
        echo -e '\n\nPackage: libldap2-dev\nPin: release *\nPin-Priority: -1' >> /etc/apt/preferences.d/libldap
        echo -e '\n\nPackage: libldap-dev\nPin: release *\nPin-Priority: -1' >> /etc/apt/preferences.d/libldap
        _apt_clean_update
        ###
        _LDAP_GET_DPKG=$(dpkg --get-selections | grep libldap-common | grep 'hold$' 2>&1)
        if [[ ! "${_LDAP_GET_DPKG}" =~ "hold" ]]; then
          aptitude hold libldap-common &> /dev/null
          aptitude hold libldap2-dev &> /dev/null
          aptitude hold libldap-dev &> /dev/null
          echo "libldap-common hold" | dpkg --set-selections &> /dev/null
          echo "libldap2-dev hold" | dpkg --set-selections &> /dev/null
          echo "libldap-dev hold" | dpkg --set-selections &> /dev/null
          _apt_clean_update
        fi
        rm -f /etc/apt/sources.list.d/${_useFast}.list
        rm -f /etc/apt/apt.conf
        _apt_clean_update
        ldconfig 2> /dev/null
        ###
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "DIST: Signal that --allow-downgrades can be used after reboot"
        fi
        touch /root/.allow.downgrades.on.same.os.dist.upgrade.cnf
        ###
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "DIST: Rebuidling key services from sources before reboot..."
        fi
        _FORCE_REBUILD_SRC_ON_AUTO_NOW=YES
        touch /root/.force.rebuild.src.on.auto.now.cnf
        _if_rebuild_src_on_major_os_upgrade
      else
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "DIST: No quick rebuild from src on ${_LOC_OS_CODE} to ${_NEW_OS_CODE} upgrade"
        fi
      fi
      ###
    fi
    ### Make sure that sysvinit-core is still installed and systemd removed.
    _sysvinit_install
    _systemd_remove_apt_cmd
    _sysvinit_install
    ### Update rsyslog configuration early
    _rsyslog_config_update
    ### Reload key services if needed early (Valkey has no reload: it is left
    ### running, as a reload never changed it)
    _mrun "service nginx reload"
    _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
    for e in ${_PHP_V}; do
      if [ -e "/etc/init.d/php${e}-fpm" ] && [ -e "/opt/php${e}/bin/php" ]; then
        _php_fpm_reload_say "${e}"
      fi
    done
    nohup /var/xdrago/minute.sh > /dev/null 2>&1 &
    # Service watchdogs + guards split out of the legacy proc_num_ctrl.pl.
    for _pncw in sendmail_guard convert_guard hostname_sync \
                 bind9 proxysql droplet newrelic_daemon newrelic_sysmond \
                 collectd xinetd lsyncd; do
      [ -e "/var/xdrago/monitor/check/${_pncw}.sh" ] \
        && _spawn_detached "bash /var/xdrago/monitor/check/${_pncw}.sh"
    done
    ### Add info file to keep major OS upgrades track.
    touch /root/.${_LOC_OS_CODE}_to_${_NEW_OS_CODE}_major_os_upgrade.info
    ### Force NR upgrade
    touch /root/.force.newrelic.update.cnf
    ### Re-install key services early to limit downtime and SSH keys confusion.
    if [ -e "/root/.run-to-excalibur.cnf" ] \
      || [ -e "/root/.run-to-daedalus.cnf" ] \
      || [ -e "/root/.run-to-chimaera.cnf" ] \
      || [ -e "/root/.run-to-beowulf.cnf" ]; then
      _REBUILD_SRC_ON_AUTO_NOW=NO
    else
      _REBUILD_SRC_ON_AUTO_NOW=YES
    fi
    if [ "${_FORCE_REBUILD_SRC_ON_AUTO_NOW}" = "YES" ]; then
      _REBUILD_SRC_ON_AUTO_NOW=YES
    fi
    rm -f /root/.rebuild_src_on_auto_before_reboot.info
    if [ "${_REBUILD_SRC_ON_AUTO_NOW}" = "YES" ] \
      && [ "${_ALLOW_HEAVY_REBUILDS}" = "YES" ]; then
      touch /root/.rebuild_src_on_auto_before_reboot.info
      # every build and version marker goes, so the stack is rebuilt; the
      # backup tools' archive logs are the history an operator reads, and
      # dot-named files never matched the glob this replaces
      find /var/log/boa -maxdepth 1 ! -type d -name '*.log' ! -name '.*' \
        ! -name '*.archive.log' -delete 2> /dev/null
      _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
      _PURGE_MODE=OFF
      _NGX_FORCE_REINSTALL=YES
      _PHP_FORCE_REINSTALL=YES
      _SSL_FORCE_REINSTALL=YES
      _SSH_FORCE_REINSTALL=YES
      _php_libs_fix
      _if_reinstall_curl_src
      _if_ssl_install_src
      _sync_system_ssl_certs
      _ssl_paths_sync
      _ssl_crypto_lib_fix
      _curl_install_src
      _sshd_install_src
      _nginx_install_upgrade
      _php_install_deps
      _php_libs_fix
      _php_if_versions_cleanup_cnf
      if [ "${_STATUS}" = "UPGRADE" ]; then
        _php_ioncube_check_if_update
        _php_check_if_rebuild
      fi
      _php_install_upgrade
      _php_config_check_update
      _php_upgrade_all
      _if_install_php_newrelic
      _newrelic_check_fix
    fi
    if [ "${_TGT_OSN}" = "Devuan" ]; then
      if [ "${_LOC_OS_CODE}" = "bookworm" ] \
        || [ "${_LOC_OS_CODE}" = "bullseye" ] \
        || [ "${_LOC_OS_CODE}" = "buster" ]; then
        touch /root/.small_hop_on_major_os_upgrade.info
      else
        touch /root/.big_hop_on_major_os_upgrade.info
      fi
    else
      touch /root/.big_hop_on_major_os_upgrade.info
    fi
    # if [ -e "/root/.big_hop_on_major_os_upgrade.info" ]; then
    #   _PHP_FORCE_REINSTALL=YES
    #   _SQL_FORCE_REINSTALL=YES
    #   _db_server_install
    #   _myquick_install_upgrade
    #   _php_install_deps
    #   _php_libs_fix
    #   _php_install_upgrade
    #   _php_config_check_update
    #   _php_upgrade_all
    #   _if_install_php_newrelic
    #   _newrelic_check_fix
    #   _php_ioncube_check_if_update
    #   _php_check_if_rebuild
    # fi
    ###
    ### Time for init scripts cleanup for VM running beng kernel.
    _VM_TEST="$(uname -a)"
    if [[ "${_VM_TEST}" =~ "-beng" ]]; then
      _PTMX=OK
      _REMOVE_LINKS="buagent \
                     checkroot.sh \
                     fancontrol \
                     halt \
                     hwclock.sh \
                     hwclockfirst.sh \
                     ifupdown \
                     ifupdown-clean \
                     kerneloops \
                     klogd \
                     mountall-bootclean.sh \
                     mountall.sh \
                     mountdevsubfs.sh \
                     mountkernfs.sh \
                     mountnfs-bootclean.sh \
                     mountnfs.sh \
                     mountoverflowtmp \
                     mountvirtfs \
                     mtab.sh \
                     networking \
                     procps \
                     reboot \
                     sendsigs \
                     setserial \
                     svscan \
                     sysstat \
                     umountfs \
                     umountnfs.sh \
                     umountroot \
                     urandom \
                     vnstat"
      for _link in ${_REMOVE_LINKS}; do
        if [ -e "/etc/init.d/${_link}" ]; then
          _mrun "update-rc.d -f ${_link} remove"
          mv -f /etc/init.d/${_link} /var/backups/init.d.${_link}
        fi
      done
      for s in cron dbus ssh; do
        if [ -e "/etc/init.d/${s}" ]; then
          sed -rn -e 's/^(# Default-Stop:).*$/\1 0 1 6/' -e '/^### BEGIN INIT INFO/,/^### END INIT INFO/p' /etc/init.d/${s} > /etc/insserv/overrides/${s}
        fi
      done
      /sbin/insserv -v -d &> /dev/null
    else
      _PTMX=CHECK
    fi
    ###
    ### For extra debugging only.
    if [ -e "/root/.debug.cnf" ]; then
      _PTS_TEST=$(cat /proc/mounts | grep devpts 2>&1)
      if [[ ! "${_PTS_TEST}" =~ "devpts" ]] && [ ! -e "/dev/pts/ptmx" ]; then
        _PTS=FIX
      else
        _PTS=OK
      fi
      if [ "${_PTMX}" = "CHECK" ] && [ "${_PTS}" = "FIX" ]; then
        _msg "WARN: Required /dev/pts/ptmx does not exist! We will fix this now..."
        mkdir -p /dev/pts
        rm -rf /dev/pts/*
        _apt_clean_update_no_releaseinfo_change
        _mrun "apt-get install udev ${_aptYesUnth}"
        echo "devpts          /dev/pts        devpts  rw,noexec,nosuid,gid=5,mode=620 0  0" >> /etc/fstab
        mount -t devpts devpts /dev/pts &> /dev/null
      fi
    fi
    ###
    ### Make sure that Ægir Master system user is added to sudo.
    _sudoers_safe_append /etc/sudoers \
      "aegir ALL=NOPASSWD: /etc/init.d/nginx" "aegir ALL=NOPASSWD"
    ###
    ### Make sure that Ægir special system-wide scripts are added to sudo.
    _SCRIPTS=(fix-drupal-platform-permissions fix-drupal-site-permissions fix-drupal-platform-ownership fix-drupal-site-ownership fix-drupal-site-symlinks lock-local-drush-permissions)
    for _SCRIPT in ${_SCRIPTS[@]}; do
      _sudoers_safe_append /etc/sudoers.d/${_SCRIPT} \
        "aegir ALL=NOPASSWD: /usr/local/bin/${_SCRIPT}.sh"
    done
    ###
    ### Make sure that Ægir Octopus system users are added to sudo.
    if [ -d "/data/u" ]; then
      for _usEr in `find /data/disk/ -maxdepth 1 -mindepth 1 | sort`; do
        if [ -e "${_usEr}/config/server_master/nginx/vhost.d" ] \
          && [ ! -e "${_usEr}/log/proxied.pid" ] \
          && [ ! -e "${_usEr}/log/CANCELLED" ]; then
          _HM_U=$(echo ${_usEr} | cut -d'/' -f4 | awk '{ print $1}' 2>&1)
          _sudoers_safe_append /etc/sudoers \
            "${_HM_U} ALL=NOPASSWD: /etc/init.d/nginx" "${_HM_U} ALL=NOPASSWD"
          _SCRIPTS=(fix-drupal-platform-permissions fix-drupal-site-permissions fix-drupal-platform-ownership fix-drupal-site-ownership fix-drupal-site-symlinks lock-local-drush-permissions)
          for _SCRIPT in ${_SCRIPTS[@]}; do
            _sudoers_safe_append /etc/sudoers.d/${_SCRIPT} \
              "${_HM_U} ALL=NOPASSWD: /usr/local/bin/${_SCRIPT}.sh"
          done
        fi
      done
    fi
    ###
    ### Final cleanup.
    echo rotate > /var/log/syslog
    find /var/log/boa -maxdepth 1 ! -type d -name '*.log' ! -name '.*' \
      ! -name '*.archive.log' -delete 2> /dev/null
    _xdrago_wait_restore
    ###
    ### Add ctrl file to trigger _if_post_major_os_upgrade() after reboot.
    touch /root/.run_post_major_os_upgrade.info
    echo " "
    _msg "RLLY: No errors? ${_MSG_LOC} migration worked :)"
    _msg "STEP: Please restart this server now with 'boa reboot' command"
    _msg "STEP: Once the system is up, run 'barracuda up-${_tRee}' command again"
    echo " "
    _msg "Bye"
    touch /root/.latest-barracuda-upgrade-finale.info
    _barracuda_cnf_cleanup
    _clean_pid_exit
  fi
}

#
# Webmin is retired: BOA no longer installs it, and a barracuda pass removes
# it from a server that still has it unless /root/.barracuda.cnf says
# _WEBMIN_RETIRE=NO; Webmin is removed only when every _WEBMIN_RETIRE line
# there says YES. The first pass that finds Webmin writes _WEBMIN_RETIRE=YES
# there and only warns in its mailed report, and the removal waits six days
# after that notice, so two passes in a row never remove it before the
# operator could answer. A kept Webmin gets its repository with Webmin's own
# key, pinned by fingerprint, in an apt keyring, and a pass that reaches it but
# cannot use it leaves it out: the key BOA used to import went to root's own
# keyring, which apt never reads, so apt could not verify the repository and
# the daily trust probe kept unverified repositories allowed for the whole
# server. A Webmin that a removal had to leave in place gets the same upkeep. A
# Linux-VServer guest never kept Webmin.
_webmin_paths() {
  _wmList="/etc/apt/sources.list.d/webmin.list"
  _wmHead="## Webmin APT Repository"
  _wmKey="/etc/apt/keyrings/webmin.gpg"
  _wmKeyUrl="https://download.webmin.com/developers-key.asc"
  _wmFpr="7D1AE915F3DCFADA344A4FCB2D223B918916F2A2"
  _wmRepo="http://download.webmin.com/download/newkey/repository"
  _wmNote="/etc/boa/control/webmin-retire-notice.txt"
}

# dpkg knows webmin in any state but not-installed (rc and half-configured too)
_webmin_pkg_known() {
  local _st
  _st="$(dpkg-query -W -f='${Status}' webmin 2> /dev/null)"
  [ -n "${_st}" ] && [[ ! "${_st}" =~ not-installed$ ]]
}

# installed whatever its selection: an operator may hold it
_webmin_pkg_installed() {
  [[ "$(dpkg-query -W -f='${Status}' webmin 2> /dev/null)" =~ " ok installed"$ ]]
}

_webmin_present() {
  [ -d "/etc/webmin" ] || [ -d "/usr/share/webmin" ] || [ -d "/var/webmin" ] \
    || _webmin_pkg_known
}

# BOA's webmin.list is the one with BOA's header line; any other file at that
# path is the operator's
_webmin_list_is_boas() {
  [ "$(head -n 1 "${_wmList}" 2> /dev/null)" = "${_wmHead}" ]
}

# $1 = a pattern: any apt source but BOA's own that carries it
_webmin_sources_name() {
  local _f
  for _f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list \
    /etc/apt/sources.list.d/*.sources; do
    [ -f "${_f}" ] || continue
    [ "${_f}" = "${_wmList}" ] && _webmin_list_is_boas && continue
    grep -qE "^[^#]*${1}" "${_f}" 2> /dev/null && return 0
  done
  return 1
}

# an apt source for Webmin that is not BOA's: a webmin.list without BOA's
# header line, whatever it holds (lines commented out, a mirror, nothing), or
# any other source naming Webmin's repository
_webmin_other_source() {
  if [ -e "${_wmList}" ] || [ -L "${_wmList}" ]; then
    _webmin_list_is_boas || return 0
  fi
  _webmin_sources_name 'download\.webmin\.com'
}

# an active source that may still verify with the 2002 key: a line naming
# Webmin's repository in any source but BOA's own list, or any active line in
# an operator's webmin.list (a mirror of the old repository); a file with
# every line commented out, an empty one or a dangling link uses none
_webmin_old_key_used() {
  _webmin_sources_name 'download\.webmin\.com' && return 0
  [ -f "${_wmList}" ] && ! _webmin_list_is_boas \
    && grep -qE '^[[:space:]]*deb(-src)?[[:space:]]' "${_wmList}" 2> /dev/null
}

# BOA's own source goes, and its keyring unless another source names it; the
# next BOA.sh.txt run probes apt's trust again instead of keeping the verdict
# this pass's probe gave the old source.
_webmin_source_drop() {
  local _chg=""
  if [ -e "${_wmList}" ] && _webmin_list_is_boas; then
    rm -f "${_wmList}"
    _chg=yes
  fi
  if [ -e "${_wmKey}" ] && ! _webmin_sources_name "${_wmKey//./\\.}"; then
    rm -f "${_wmKey}"
    _chg=yes
  fi
  [ -n "${_chg}" ] && rm -f ${_pthLog}/.apt-trust-probe.stamp
  return 0
}

# $1 = gpg, $2 = a binary keyring: exactly one key, and it is Webmin's
_webmin_key_is_pinned() {
  local _gh _out _pubs _pfp
  [ -s "${2}" ] || return 1
  _gh="$(mktemp -d /tmp/webmin-gpg-XXXXXX)" || return 1
  _out="$(${1} --homedir "${_gh}" --with-colons --import-options show-only \
    --import "${2}" 2> /dev/null)"
  rm -rf "${_gh}"
  _pubs="$(printf '%s\n' "${_out}" | grep -c '^pub:')"
  _pfp="$(printf '%s\n' "${_out}" | awk -F: '/^pub:/ { p = 1; next } p && /^fpr:/ { print $10; exit }')"
  [ "${_pubs}" = "1" ] && [ "${_pfp}" = "${_wmFpr}" ]
}

# The key comes from Webmin itself (BOA's mirror has no copy): five tries of
# at most 30 seconds, and only the pinned key reaches the keyring. The files
# live in a private directory, never under a name others can see in /tmp.
_webmin_key_fetch() {
  local _g="${1}" _d _try=1
  _d="$(mktemp -d /tmp/webmin-key-XXXXXX)" || return 1
  mkdir -m 0700 "${_d}/gpg"
  while [ "${_try}" -le 5 ]; do
    rm -f "${_d}/key.asc" "${_d}/key.gpg"
    curl ${_crlGet} --retry 0 --connect-timeout 30 --max-time 30 "${_wmKeyUrl}" -o "${_d}/key.asc"
    if grep -q "BEGIN PGP PUBLIC KEY BLOCK" "${_d}/key.asc" 2> /dev/null \
      && ${_g} --homedir "${_d}/gpg" --yes --dearmor -o "${_d}/key.gpg" 2> /dev/null < "${_d}/key.asc" \
      && _webmin_key_is_pinned "${_g}" "${_d}/key.gpg"; then
      mkdir -p /etc/apt/keyrings
      chmod 0755 /etc/apt/keyrings
      chmod 0644 "${_d}/key.gpg"
      mv -f "${_d}/key.gpg" "${_wmKey}"
      rm -rf "${_d}"
      return 0
    fi
    _try=$((_try + 1))
    [ "${_try}" -le 5 ] && sleep 9
  done
  rm -rf "${_d}"
  return 1
}

# A strict apt update of BOA's Webmin source alone, in its own lists dir, so
# the server's lists and lock are not touched. 0 verified: apt stored the
# signed release file and printed none of the words the server's trust probe
# refuses (a warning such as a signature policy notice does not count); 1
# refused naming a key or a signature; 2 not reached: apt reports a host it
# cannot reach only as a warning, exits 0 and stores nothing, and the trust
# probe passes such a source too; 3 refused otherwise (no release file, an
# expired one, a hash mismatch), which the trust probe refuses as well.
_webmin_repo_verifies() {
  local _d _out _rc _f _got=""
  _d="$(mktemp -d /tmp/webmin-apt-XXXXXX)" || return 2
  mkdir -p "${_d}/lists/partial" "${_d}/cache/archives/partial"
  _out="$(LC_ALL=C apt-get update -o Dir::Etc::sourcelist="${_wmList}" \
    -o Dir::Etc::sourceparts="-" -o Dir::State::Lists="${_d}/lists" \
    -o Dir::Cache="${_d}/cache" -o APT::List-Cleanup=0 \
    -o Acquire::AllowInsecureRepositories=false \
    -o Acquire::AllowDowngradeToInsecureRepositories=false \
    -o Acquire::AllowWeakRepositories=false 2>&1)"
  _rc=$?
  for _f in "${_d}"/lists/*_InRelease "${_d}"/lists/*_Release.gpg; do
    [ -s "${_f}" ] && _got=yes
  done
  rm -rf "${_d}"
  if [ "${_rc}" = "0" ]; then
    [ -n "${_got}" ] || return 2
    if echo "${_out}" | grep -qiE "NO_PUBKEY|is not signed|EXPKEYSIG|KEYEXPIRED|REVKEYSIG"; then
      return 1
    fi
    return 0
  fi
  if echo "${_out}" | grep -qiE "NO_PUBKEY|is not signed|EXPKEYSIG|KEYEXPIRED|REVKEYSIG|BADSIG|signature|missing key"; then
    return 1
  fi
  return 3
}

# Webmin stays: its repository is kept verified, or left out until it can be.
_webmin_keep() {
  local _g _want _vr
  rm -f ${_pthLog}/webmin_update_apt_src.log
  if ! _webmin_pkg_installed; then
    _webmin_source_drop
    return 0
  fi
  if _webmin_other_source; then
    # the operator's own source serves it, or a webmin.list BOA did not write
    _webmin_source_drop
    return 0
  fi
  if [ -x "/usr/bin/gpg2" ]; then
    _g="/usr/bin/gpg2"
  else
    _g="$(command -v gpg 2> /dev/null)"
  fi
  if [ -z "${_g}" ] || [ ! -x "${_g}" ]; then
    _msg "WARN: gpg is missing, so Webmin's repository is left out until it is there"
    _webmin_source_drop
    return 1
  fi
  # a key in place is fetched again once a month, for a changed expiry or
  # subkey; a failed refresh keeps it
  if ! _webmin_key_is_pinned "${_g}" "${_wmKey}" \
    || [ -n "$(find "${_wmKey}" -mtime +30 2> /dev/null)" ]; then
    if ! _webmin_key_fetch "${_g}" && ! _webmin_key_is_pinned "${_g}" "${_wmKey}"; then
      _msg "WARN: Webmin's signing key not fetched from ${_wmKeyUrl}, or not the known"
      _msg "WARN: key; its repository is left out and the next barracuda run tries again"
      _webmin_source_drop
      return 1
    fi
  fi
  _want="deb [signed-by=${_wmKey}] ${_wmRepo} stable contrib"
  if [ "$(cat "${_wmList}" 2> /dev/null)" != "$(printf '%s\n%s' "${_wmHead}" "${_want}")" ]; then
    if ! { printf '%s\n%s\n' "${_wmHead}" "${_want}" > "${_wmList}"; } 2> /dev/null \
      || ! chmod 0644 "${_wmList}"; then
      # never left cut short: without BOA's header it would pass for the
      # operator's from then on
      rm -f "${_wmList}"
      _msg "WARN: ${_wmList} could not be written, so Webmin's repository is left"
      _msg "WARN: out and the next barracuda run tries again"
      _webmin_source_drop
      return 1
    fi
    rm -f ${_pthLog}/.apt-trust-probe.stamp
  fi
  _webmin_repo_verifies
  _vr=$?
  if [ "${_vr}" = "1" ]; then
    # once more with the key fetched again, then left out: an unverified
    # source would raise the trust probe's alarm every day
    _webmin_key_fetch "${_g}" > /dev/null 2>&1
    _webmin_repo_verifies
    _vr=$?
  fi
  case "${_vr}" in
    0)
      _msg "INFO: Webmin kept, its repository verified with Webmin's own key"
      ;;
    2)
      _msg "INFO: Webmin kept, its repository not reached; the next barracuda run checks it"
      ;;
    1)
      _msg "WARN: Webmin's repository does not verify with its known key, so it is left"
      _msg "WARN: out; Webmin stays, without apt updates, until a BOA update knows the key"
      _webmin_source_drop
      return 1
      ;;
    *)
      # reached but refused: a source left in place would fail the trust
      # probe's strict update every day
      _msg "WARN: Webmin's repository refused a strict apt update, so it is left out;"
      _msg "WARN: Webmin stays, without apt updates, and the next barracuda run tries again"
      _webmin_source_drop
      return 1
      ;;
  esac
  return 0
}

# $1 = the copy: every file and directory it holds is still on disk; a copy
# tar cannot list counts as not. Names are listed as stored: tar's default
# style escapes a backslash, a tab and, in the C locale, any byte past ASCII.
_webmin_copy_intact() {
  local _lst
  _lst="$(tar --quoting-style=literal -tzf "${1}" 2> /dev/null)" || return 1
  [ -n "${_lst}" ] || return 1
  printf '%s\n' "${_lst}" | while IFS= read -r _p; do
    [ -e "/${_p}" ] || [ -L "/${_p}" ] || exit 1
  done
}

# Webmin goes, its configuration saved first: Webmin's own package scripts
# delete /etc/webmin and /var/webmin on any removal. $1 = guest on a
# Linux-VServer guest, which cannot keep it. 1 when Webmin stays.
_webmin_remove() {
  local _guest="${1:-}" _bak="" _dirs="" _trc
  if [[ "$(dpkg-query -W -f='${Status}' webmin 2> /dev/null)" =~ ^hold\  ]]; then
    if [ -n "${_guest}" ]; then
      _msg "WARN: Webmin is held (apt-mark hold), so it stays as it is; a Linux-VServer"
      _msg "WARN: guest cannot keep it: release the hold and a barracuda run removes it"
    else
      _msg "WARN: Webmin is held (apt-mark hold), so it stays as it is; set"
      _msg "WARN: _WEBMIN_RETIRE=NO in ${_barCnf} to keep it without this warning"
    fi
    return 1
  fi
  _msg "INFO: Removing the retired Webmin Control Panel..."
  [ -d "/etc/webmin" ] && _dirs="etc/webmin"
  [ -d "/var/webmin" ] && _dirs="${_dirs} var/webmin"
  if [ -n "${_dirs}" ]; then
    _bak="${_vBs:-/var/backups}/webmin-retired-$(date +%y%m%d-%H%M%S).tar.gz"
    # tar says 1 when a file changed while it was read (a running Webmin's
    # logs); the copy is whole all the same
    # shellcheck disable=SC2086  # one or two fixed relative names, split on purpose
    ( umask 077; tar -czf "${_bak}" -C / ${_dirs} ) 2> /dev/null
    _trc=$?
    if [ "${_trc}" -gt 1 ] || [ ! -s "${_bak}" ]; then
      rm -f "${_bak}"
      _msg "WARN: Webmin's configuration could not be saved in ${_vBs:-/var/backups},"
      _msg "WARN: so Webmin stays and the next barracuda run tries again"
      return 1
    fi
  fi
  if _webmin_pkg_known; then
    # its own scripts stop it; no --auto-remove: that would take any other
    # orphaned package with it
    _mrun "apt-get remove webmin -y --purge -qq"
  fi
  if _webmin_pkg_known; then
    # the copy goes only while everything it holds is still in place: the
    # package's scripts may have deleted part of the tree before dpkg failed
    if [ -n "${_bak}" ] && _webmin_copy_intact "${_bak}"; then
      rm -f "${_bak}"
      _msg "WARN: Webmin could not be removed (a dpkg problem); it stays as it was"
    else
      _msg "WARN: Webmin could not be removed (a dpkg problem); its configuration is"
      _msg "WARN: kept in ${_bak:-no copy}"
    fi
    _msg "WARN: and the next barracuda run tries again"
    return 1
  fi
  # what is left without the package: its server, if it still runs
  service webmin stop &> /dev/null
  pkill -f '^[^ ]*perl /usr/share/webmin/miniserv\.pl' &> /dev/null
  rm -rf /etc/webmin /usr/share/webmin /var/webmin
  _webmin_source_drop
  rm -f ${_pthLog}/webmin_update_apt_src.log "${_wmNote}"
  if [ -n "${_bak}" ]; then
    _msg "INFO: Webmin removed, its configuration kept in ${_bak}"
  else
    _msg "INFO: Webmin removed"
  fi
  return 0
}

# YES only when the sourced value and every _WEBMIN_RETIRE line of the cnf say
# YES: the last line wins when the cnf is sourced, and an operator's NO above
# the line BOA added must still keep Webmin
_webmin_retire_set() {
  local _v
  [ "${_WEBMIN_RETIRE}" = "YES" ] || return 1
  while read -r _v; do
    _v="${_v#\"}"
    _v="${_v#\'}"
    _v="${_v%%[!A-Za-z0-9]*}"
    [ "${_v}" = "YES" ] || return 1
  done < <(sed -n -E 's/^[[:space:]]*(export[[:space:]]+)?_WEBMIN_RETIRE=//p' "${_barCnf}" 2> /dev/null)
  return 0
}

_webmin_manage() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _webmin_manage"
  fi
  _webmin_paths
  # the 2002 key boxes set up before 2019 gave apt for every repository; kept
  # only while an active source may still verify with it
  if command -v apt-key > /dev/null 2>&1 && ! _webmin_old_key_used; then
    apt-key del D97A3AE911F63C51 &> /dev/null
  fi
  if ! _webmin_present; then
    _webmin_source_drop
    rm -f ${_pthLog}/webmin_update_apt_src.log "${_wmNote}"
    return 0
  fi
  if [[ "$(uname -a)" =~ "-beng" ]]; then
    _webmin_remove guest || _webmin_source_drop
    return
  fi
  if ! _webmin_retire_set; then
    rm -f "${_wmNote}"
    _webmin_keep
    return
  fi
  if ! grep -qE "^[[:space:]]*(export[[:space:]]+)?_WEBMIN_RETIRE=" "${_barCnf}" 2> /dev/null \
    || [ ! -e "${_wmNote}" ]; then
    # the six days start at this warning, whatever an older notice said; it
    # goes first, so a fresh one that cannot be written leaves none to count
    # from
    rm -f "${_wmNote}"
    _instgrp_web_seed_line _WEBMIN_RETIRE ALL
    if ! grep -qE "^[[:space:]]*(export[[:space:]]+)?_WEBMIN_RETIRE=" "${_barCnf}" 2> /dev/null; then
      _msg "WARN: Webmin is retired, but _WEBMIN_RETIRE=YES could not be written into"
      _msg "WARN: ${_barCnf}, so Webmin stays until it can be"
    elif ! _boa_control_put "${_wmNote##*/}" "$(date)"; then
      _msg "WARN: Webmin is retired, but ${_wmNote} could not be written,"
      _msg "WARN: so Webmin stays until it can be"
    else
      _msg "WARN: Webmin is retired: a barracuda run six or more days from now removes it,"
      _msg "WARN: keeping a copy of its configuration in ${_vBs:-/var/backups}. To keep"
      _msg "WARN: Webmin, change the _WEBMIN_RETIRE=YES line BOA added at the end of"
      _msg "WARN: ${_barCnf} to _WEBMIN_RETIRE=NO"
    fi
    _webmin_keep
    return
  fi
  if [ -z "$(find "${_wmNote}" -mmin +8640 2> /dev/null)" ]; then
    _msg "WARN: Webmin is retired and a barracuda run removes it from six days after"
    _msg "WARN: $(cat "${_wmNote}" 2> /dev/null); _WEBMIN_RETIRE=NO in ${_barCnf} keeps it"
    _webmin_keep
    return
  fi
  # a Webmin the removal has to leave (held, no room for the copy, a dpkg
  # problem) is kept as a kept one is: a verified source or none
  _webmin_remove || _webmin_keep
}

_early_sys_ctrl_mark() {
  if [ -e "/root/.run_post_major_os_upgrade.info" ]; then
    touch /root/.early-sys-ctrl-mark.cnf
  else
    [ -e "/root/.early-sys-ctrl-mark.cnf" ] && rm -f /root/.early-sys-ctrl-mark.cnf
  fi
}

_normal_sys_ctrl_mark() {
  if [ -e "/root/.latest-barracuda-upgrade-finale.info" ]; then
    rm -f /root/.latest-barracuda-upgrade-finale.info
    touch /root/.normal-sys-ctrl-mark.cnf
  else
    [ -e "/root/.normal-sys-ctrl-mark.cnf" ] && rm -f /root/.normal-sys-ctrl-mark.cnf
  fi
}

_sys_packages_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sys_packages_update"
  fi
  _msg "INFO: Running system packages update..."
  if [ -d "/data/u" ] && [ -e "/data/conf/global.inc" ]; then
    aptitude hold curl &> /dev/null
    aptitude hold libldap-common &> /dev/null
    aptitude hold libldap-dev &> /dev/null
    aptitude hold libldap2-dev &> /dev/null
    aptitude hold libmariadb3 &> /dev/null
    aptitude hold mailutils &> /dev/null
    aptitude hold mariadb-common &> /dev/null
    aptitude hold nginx &> /dev/null
    aptitude hold nginx-common &> /dev/null
    aptitude hold openssh-client &> /dev/null
    aptitude hold openssh-server &> /dev/null
    aptitude hold openssh-sftp-server &> /dev/null
    aptitude hold percona-release &> /dev/null
    aptitude hold ssh &> /dev/null
    echo "curl hold" | dpkg --set-selections &> /dev/null
    echo "libldap-common hold" | dpkg --set-selections &> /dev/null
    echo "libldap-dev hold" | dpkg --set-selections &> /dev/null
    echo "libldap2-dev hold" | dpkg --set-selections &> /dev/null
    echo "libmariadb3 hold" | dpkg --set-selections &> /dev/null
    echo "mailutils hold" | dpkg --set-selections &> /dev/null
    echo "mariadb-common hold" | dpkg --set-selections &> /dev/null
    echo "nginx hold" | dpkg --set-selections &> /dev/null
    echo "nginx-common hold" | dpkg --set-selections &> /dev/null
    echo "openssh-client hold" | dpkg --set-selections &> /dev/null
    echo "openssh-server hold" | dpkg --set-selections &> /dev/null
    echo "openssh-sftp-server hold" | dpkg --set-selections &> /dev/null
    echo "percona-release hold" | dpkg --set-selections &> /dev/null
    echo "ssh hold" | dpkg --set-selections &> /dev/null
  fi
  _webmin_manage
  _apt_clean_update
  if [ -e "/var/aegir/.drush/hm.alias.drushrc.php" ]; then
    _DPKG_CNF="confold"
  else
    _DPKG_CNF="confnew"
  fi
  _mrun "aptitude -f -y -q \
    --allow-untrusted \
    -o Dpkg::Options::=--force-confmiss \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-${_DPKG_CNF} full-upgrade"
  if [ "${_STATUS}" = "INIT" ]; then
    _apt_clean_update
    _mrun "aptitude -f -y -q \
      --allow-untrusted \
      -o Dpkg::Options::=--force-confmiss \
      -o Dpkg::Options::=--force-confdef \
      -o Dpkg::Options::=--force-${_DPKG_CNF} full-upgrade"
    _mrun "apt-get autoclean -y"
  else
    echo "gnupg-curl install" | dpkg --set-selections &> /dev/null
    rm -f /var/lib/mysql/debian-*.flag &> /dev/null
    _UP_JDK=NO
    _UP_LNX=NO
    _UP_NRC=NO
    _UP_PHP=NO
    _UP_PXC=NO
    _UP_SQL=NO
    _check_apt_updates
  fi
}

#
# The paths of BOA's Corretto ${1} (${2}: the Debian arch token). Java 21's
# link sits where its package would put it; Java 11's is BOA's own name, next
# to the tree an earlier pass installed from a package, which stays as dpkg
# left it. The java11 command follows that link. It is what opens the Solr 4
# and Solr 7 install, so it is laid on amd64 alone, where BOA lays its other
# Java commands; java21 stays _java_check_fix's.
_corretto_paths() {
  _crtMaj="${1}"
  _binLnk=""
  case "${_crtMaj}" in
    11)
      _linkJvm="/usr/lib/jvm/java-11-openjdk"
      [ "${2}" = "amd64" ] && _binLnk="/usr/bin/java11"
    ;;
    *) _linkJvm="/usr/lib/jvm/java-${_crtMaj}-openjdk-${2}" ;;
  esac
  _optDir="/opt/jdk"
  _linkOpt="${_optDir}/corretto-${_crtMaj}"
}

#
# True when ${1} resolves to the java of a Corretto ${_crtMaj} tree directly
# in BOA's /opt/jdk (a /opt/jdk that is itself a link included).
_corretto_java_is_boa() {
  local _r _o _t
  _r="$(readlink -f "${1}" 2>/dev/null)"
  _o="$(readlink -f "${_optDir}" 2>/dev/null)"
  [ -n "${_r}" ] && [ -n "${_o}" ] || return 1
  case "${_r}" in
    "${_o}/"*/bin/java) ;;
    *) return 1 ;;
  esac
  _t="${_r#"${_o}/"}"
  _t="${_t%/bin/java}"
  case "${_t}" in
    */*) return 1 ;;
    amazon-corretto-"${_crtMaj}".*) return 0 ;;
  esac
  return 1
}

_corretto_fetch_lay() {
  # Prefer JRE tarball; fall back to JDK tarball if needed.
  _kind="jre"
  _tar="${_base}-${_kind}.tar.gz"
  _url="https://corretto.aws/downloads/latest/${_tar}"
  _shaUrl="https://corretto.aws/downloads/latest_sha256/${_tar}"

  if command -v curl >/dev/null 2>&1; then
    _SHA="$(curl -fsSL "${_shaUrl}" 2>/dev/null | awk '{print $1}')"
    if [ -z "${_SHA}" ]; then
      _kind="jdk"
      _tar="${_base}-${_kind}.tar.gz"
      _url="https://corretto.aws/downloads/latest/${_tar}"
      _shaUrl="https://corretto.aws/downloads/latest_sha256/${_tar}"
      _SHA="$(curl -fsSL "${_shaUrl}" 2>/dev/null | awk '{print $1}')"
    fi
    if [ -z "${_SHA}" ]; then
      _msg "ERROR: Unable to fetch SHA256 for Corretto ${_crtMaj} (${_crtArch})"
      return 1
    fi
    _mrun "curl -fL --retry 3 --retry-delay 2 -o ${_tmpDir}/${_tar} ${_url}"
  elif command -v wget >/dev/null 2>&1; then
    _SHA="$(wget -qO- "${_shaUrl}" 2>/dev/null | awk '{print $1}')"
    if [ -z "${_SHA}" ]; then
      _kind="jdk"
      _tar="${_base}-${_kind}.tar.gz"
      _url="https://corretto.aws/downloads/latest/${_tar}"
      _shaUrl="https://corretto.aws/downloads/latest_sha256/${_tar}"
      _SHA="$(wget -qO- "${_shaUrl}" 2>/dev/null | awk '{print $1}')"
    fi
    if [ -z "${_SHA}" ]; then
      _msg "ERROR: Unable to fetch SHA256 for Corretto ${_crtMaj} (${_crtArch})"
      return 1
    fi
    _mrun "wget -qO ${_tmpDir}/${_tar} ${_url}"
  else
    # If neither exists, install wget from the current OS repos only (no extra sources).
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "TRCK: curl/wget missing; installing wget + ca-certificates from current OS repos"
    fi
    _mrun "apt-get update ${_aptYesUnth}"
    _mrun "apt-get install -y wget ca-certificates ${_aptYesUnth}"
    _SHA="$(wget -qO- "${_shaUrl}" 2>/dev/null | awk '{print $1}')"
    if [ -z "${_SHA}" ]; then
      _kind="jdk"
      _tar="${_base}-${_kind}.tar.gz"
      _url="https://corretto.aws/downloads/latest/${_tar}"
      _shaUrl="https://corretto.aws/downloads/latest_sha256/${_tar}"
      _SHA="$(wget -qO- "${_shaUrl}" 2>/dev/null | awk '{print $1}')"
    fi
    if [ -z "${_SHA}" ]; then
      _msg "ERROR: Unable to fetch SHA256 for Corretto ${_crtMaj} (${_crtArch})"
      return 1
    fi
    _mrun "wget -qO ${_tmpDir}/${_tar} ${_url}"
  fi

  # Verify integrity: _mrun always returns 0, so the check runs here, and a
  # failed or partial download is never unpacked over the working Java.
  if ! (cd "${_tmpDir}" && echo "${_SHA}  ${_tar}" | sha256sum -c - > /dev/null 2>&1); then
    _msg "ERROR: Corretto ${_crtMaj} archive ${_tar} fails its SHA256 check, not installed"
    return 1
  fi

  # Extract and point stable symlinks
  _topDir="$(tar -tzf "${_tmpDir}/${_tar}" 2>/dev/null | head -n1 | cut -d/ -f1)"
  case "${_topDir}" in
    amazon-corretto-"${_crtMaj}".*) ;;
    *)
      _msg "ERROR: Unable to read Corretto archive structure: ${_tar}"
      return 1
    ;;
  esac

  # The tree is unpacked beside the others in a stage folder and must answer
  # with its version there (a tree a full disk cut short keeps bin/java and
  # lacks its libraries) before it takes its name: a tree of the same name,
  # the one BOA's links may point at, is only moved aside then.
  _crtStage="$(mktemp -d "${_optDir}/.corretto${_crtMaj}-stage.XXXXXX" 2>/dev/null)"
  if [ -z "${_crtStage}" ] || [ ! -d "${_crtStage}" ]; then
    _crtStage=""
    _msg "ERROR: Unable to make a stage folder in ${_optDir}"
    return 1
  fi
  if ! tar --no-same-owner -xzf "${_tmpDir}/${_tar}" -C "${_crtStage}" > /dev/null 2>&1; then
    _msg "ERROR: Corretto ${_crtMaj} archive ${_tar} could not be unpacked in ${_optDir}"
    return 1
  fi
  _crtVer="$("${_crtStage}/${_topDir}/bin/java" --version 2>/dev/null | awk '/^openjdk [0-9]/{print $2; exit}')"
  case "${_crtVer}" in
    ''|*[!0-9.]*)
      _msg "ERROR: Unpacked Corretto ${_crtMaj} ${_topDir} does not run, links left as they were"
      return 1
    ;;
  esac

  _real="${_optDir}/${_topDir}"
  _prevReal="$(readlink -f "${_linkOpt}" 2>/dev/null)"
  _crtOld=""
  if [ -e "${_real}" ] || [ -L "${_real}" ]; then
    _crtOld="$(mktemp -u "${_optDir}/.corretto${_crtMaj}-old.XXXXXX")"
    if ! mv -f -- "${_real}" "${_crtOld}"; then
      _msg "ERROR: Unable to move the earlier ${_real} aside, links left as they were"
      return 1
    fi
  fi
  if ! mv -f -- "${_crtStage}/${_topDir}" "${_real}"; then
    [ -n "${_crtOld}" ] && mv -f -- "${_crtOld}" "${_real}"
    _msg "ERROR: Unable to put the new tree at ${_real}, links left as they were"
    return 1
  fi
  _mrun "ln -sfn ${_real} ${_linkOpt}"
  _mrun "ln -sfn ${_linkOpt} ${_linkJvm}"
  [ -n "${_binLnk}" ] && _mrun "ln -sfn ${_linkJvm}/bin/java ${_binLnk}"

  # Each refresh lays a new tree of about 300 MB: keep the new one and the
  # one it replaced (a running Solr still uses it until its restart at the
  # end of the pass), remove the older ones, but never a tree a running JVM
  # was started from. Every path is compared resolved, so a box whose /opt
  # is a link prunes too.
  _realR="$(readlink -f "${_real}" 2>/dev/null)"
  if [ -n "${_realR}" ] \
    && [ "$(readlink -f "${_linkJvm}/bin/java" 2>/dev/null)" = "${_realR}/bin/java" ]; then
    _liveExe="$(for _e in /proc/[0-9]*/exe; do readlink "${_e}" 2>/dev/null; done)"
    for _oldJdk in "${_optDir}/amazon-corretto-${_crtMaj}."* "${_optDir}/.corretto${_crtMaj}-old."*; do
      [ -d "${_oldJdk}" ] || continue
      _oldR="$(readlink -f "${_oldJdk}" 2>/dev/null)"
      [ -n "${_oldR}" ] || continue
      [ "${_oldR}" = "${_realR}" ] && continue
      [ "${_oldR}" = "${_prevReal}" ] && continue
      printf '%s\n' "${_liveExe}" | grep -q -F -- "${_oldR}/" && continue
      rm -rf -- "${_oldJdk}"
    done
  fi

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "DONE: Java ${_crtMaj} ${_crtVer} installed at ${_linkJvm}"
  fi
}

_other_sys_corretto_install() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _other_sys_corretto_install"
  fi

  _crtMaj="$1"
  _debArch="$2"

  # Map Debian arch -> Corretto arch tokens
  case "${_debArch}" in
    amd64)  _crtArch="x64" ;;
    arm64)  _crtArch="aarch64" ;;
    *)
      _crtArch="x64"
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "WARN: Unsupported arch '${_debArch}', falling back to x64"
      fi
    ;;
  esac

  _corretto_paths "${_crtMaj}" "${_debArch}"
  _base="amazon-corretto-${_crtMaj}-${_crtArch}-linux"

  # BOA's own Java is a link to Corretto. A real directory there (a
  # package's tree) would take the new link inside it, and every pass would
  # download again: say so and leave it.
  if [ -d "${_linkJvm}" ] && [ ! -L "${_linkJvm}" ]; then
    _msg "WARN: ${_linkJvm} is a directory, not BOA's link to Corretto ${_crtMaj}: not replaced"
    return 1
  fi

  _mrun "mkdir -p ${_optDir}"
  _mrun "mkdir -p /usr/lib/jvm"

  # The archive goes to a directory made for this run that only root can
  # enter: under a fixed name in /tmp any account could hold or swap it.
  _crtStage=""
  _tmpDir="$(mktemp -d /tmp/.corretto${_crtMaj}.XXXXXX 2>/dev/null)"
  if [ -z "${_tmpDir}" ] || [ ! -d "${_tmpDir}" ]; then
    _msg "ERROR: Unable to make a private directory for the Corretto ${_crtMaj} download"
    return 1
  fi
  _corretto_fetch_lay
  _crtRet=$?
  rm -rf -- "${_tmpDir}"
  [ -n "${_crtStage}" ] && rm -rf -- "${_crtStage}"
  return "${_crtRet}"
}

_other_sys_java_install() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _other_sys_java_install"
  fi

  _systVer="$1"
  _javaVer="$2"
  _aptList="/etc/apt/sources.list.d/${_systVer}.list"

  # Detect Debian arch token for /usr/lib/jvm paths
  _debArch="$(dpkg --print-architecture 2>/dev/null)"
  if [ -z "${_debArch}" ]; then
    case "$(uname -m 2>/dev/null)" in
      x86_64) _debArch="amd64" ;;
      aarch64|arm64) _debArch="arm64" ;;
      *) _debArch="amd64" ;;
    esac
  fi

  _javaHome="/usr/lib/jvm/java-${_javaVer}-openjdk-${_debArch}"

  _FORCE_JAVA_UPGRADE=
  _JAVA_NEW=

  ### Java 21 (Excalibur has its own package) and Java 11 come from Amazon
  ### Corretto tarballs, never from a foreign apt source: Java 11's last
  ### Debian suite, bullseye-security, ended in August 2026 and its builds
  ### left the mirror, so its install failed on every pass and left the box
  ### on the build it had.
  if [ "${_javaVer}" = "21" ] && [ "${_OS_CODE}" != "excalibur" ]; then
    # CVE-2026-114938 is fixed in 21.0.13.1
    _JAVA_NEW=21.0.13.1
  elif [ "${_javaVer}" = "11" ]; then
    _JAVA_NEW=11.0.33.1
  fi
  if [ -n "${_JAVA_NEW}" ]; then
    _corretto_paths "${_javaVer}" "${_debArch}"
    _JAVA_ITD=$("${_linkJvm}/bin/java" --version 2>/dev/null \
      | awk '/^openjdk [0-9]/{print $2; exit}')
    ### Corretto comes from a tarball, so no apt upgrade ever brings its
    ### security fixes: a build older than the pin is replaced on every
    ### box, in debug mode or not, and so is one whose version cannot be
    ### read (a broken tree) and a Java that is not BOA's Corretto at all
    ### (Java 11 from its package, before the move). A newer build than the
    ### pin is kept, so a later Corretto never makes each pass download it
    ### again.
    case "${_JAVA_ITD}" in
      ''|*[!0-9.]*) _JAVA_ITD="0" ;;
    esac
    # A run that was killed leaves its download and stage folders behind:
    # root's own, of these names only, older than two hours, on every pass
    # (the trailing slash enters a /opt/jdk that is a link).
    find /tmp/ -mindepth 1 -maxdepth 1 -type d -name ".corretto${_javaVer}.*" \
      -user root -mmin +120 -exec rm -rf -- {} + 2>/dev/null
    find "${_optDir}/" -mindepth 1 -maxdepth 1 -type d -name ".corretto${_javaVer}-stage.*" \
      -user root -mmin +120 -exec rm -rf -- {} + 2>/dev/null
    # A tree a reinstall moved aside goes once no JVM runs from it (a Solr
    # leaves it at the restart that ends the pass that moved it).
    for _crtAside in "${_optDir}/.corretto${_javaVer}-old."*; do
      [ -d "${_crtAside}" ] || continue
      _crtAsideR="$(readlink -f "${_crtAside}" 2>/dev/null)"
      [ -n "${_crtAsideR}" ] || continue
      for _e in /proc/[0-9]*/exe; do readlink "${_e}" 2>/dev/null; done \
        | grep -q -F -- "${_crtAsideR}/" && continue
      rm -rf -- "${_crtAside}"
    done
    if [ "$(printf '%s\n' "${_JAVA_ITD}" "${_JAVA_NEW}" | sort -V | head -n1)" != "${_JAVA_NEW}" ] \
      || ! _corretto_java_is_boa "${_linkJvm}/bin/java" \
      || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
      _FORCE_JAVA_UPGRADE=YES
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Installing Java ${_JAVA_NEW}..."
      fi
      _other_sys_corretto_install "${_javaVer}" "${_debArch}"
      # What the Solrs and the sites run (the java11 command where BOA lays
      # one, else BOA's link) must be BOA's Corretto at the pin or newer
      # now, said in debug mode or not.
      _corretto_paths "${_javaVer}" "${_debArch}"
      _crtRun="${_binLnk:-${_linkJvm}/bin/java}"
      _JAVA_ITD=$("${_crtRun}" --version 2>/dev/null \
        | awk '/^openjdk [0-9]/{print $2; exit}')
      case "${_JAVA_ITD}" in
        ''|*[!0-9.]*) _JAVA_ITD="" ;;
      esac
      if [ -z "${_JAVA_ITD}" ] \
        || ! _corretto_java_is_boa "${_crtRun}" \
        || [ "$(printf '%s\n' "${_JAVA_ITD}" "${_JAVA_NEW}" | sort -V | head -n1)" != "${_JAVA_NEW}" ]; then
        _msg "WARN: Java ${_javaVer} is ${_JAVA_ITD:-not answering} at ${_crtRun} ($(readlink -f "${_crtRun}" 2>/dev/null)) after the install, not Corretto ${_JAVA_NEW} or newer"
      fi
    elif [ -n "${_binLnk}" ] \
      && [ "$(readlink -f "${_binLnk}" 2>/dev/null)" != "$(readlink -f "${_linkJvm}/bin/java" 2>/dev/null)" ]; then
      ln -sfn "${_linkJvm}/bin/java" "${_binLnk}"
    fi
    return 0
  fi

  ### Java 17 (on Excalibur) comes from a suite added for its install only,
  ### so no apt upgrade of the box ever brings its fixes: a build older than
  ### the pin is installed again, in debug mode or not, and so is one whose
  ### version cannot be read.
  if [ "${_javaVer}" = "17" ]; then
    _JAVA_NEW=17.0.21.1
    _JAVA_ITD=$("${_javaHome}/bin/java" --version 2>/dev/null \
      | awk '/^openjdk [0-9]/{print $2; exit}')
    case "${_JAVA_ITD}" in
      ''|*[!0-9.]*) _JAVA_ITD="0" ;;
    esac
    if [ "$(printf '%s\n' "${_JAVA_ITD}" "${_JAVA_NEW}" | sort -V | head -n1)" != "${_JAVA_NEW}" ] \
      || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
      _FORCE_JAVA_UPGRADE=YES
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Installing Java ${_JAVA_NEW}..."
      fi
    fi
  fi

  if [ ! -x "${_javaHome}/bin/java" ] || [ -n "${_FORCE_JAVA_UPGRADE}" ]; then
    if [ -n "${_LOCAL_DEVUAN_MIRROR}" ]; then
      _MIRROR="${_LOCAL_DEVUAN_MIRROR}"
    else
      _DVN_MRR="$(_find_fast_devuan_mirror)"
      if [ -n "${_DVN_MRR}" ]; then
        _MIRROR="${_DVN_MRR}"
      else
        _MIRROR="http://deb.devuan.org/merged"
      fi
    fi

    # Safer than clobbering /etc/apt/apt.conf
    _aptNoValidUntil="/etc/apt/apt.conf.d/99-${_systVer}-no-check-valid-until.conf"

    cat > "${_aptList}" <<EOF
## DEVUAN MAIN REPOSITORIES
deb ${_MIRROR} ${_systVer} main contrib non-free
deb-src ${_MIRROR} ${_systVer} main contrib non-free

## DEVUAN MAJOR BUG FIX UPDATES produced after the final release
deb ${_MIRROR} ${_systVer}-updates main contrib non-free
deb-src ${_MIRROR} ${_systVer}-updates main contrib non-free

## DEVUAN SECURITY UPDATES
deb ${_MIRROR} ${_systVer}-security main contrib non-free
deb-src ${_MIRROR} ${_systVer}-security main contrib non-free
EOF

    if [ "${_USE_BACKPORTS}" = "YES" ]; then
      cat >> "${_aptList}" <<EOF

## DEVUAN BACKPORTS REPOSITORY
deb ${_MIRROR} ${_systVer}-backports main contrib non-free
deb-src ${_MIRROR} ${_systVer}-backports main contrib non-free
EOF
    fi

    echo "Acquire::Check-Valid-Until false;" > "${_aptNoValidUntil}"

    _apt_clean_update

    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "TRCK: Installing now openjdk-${_javaVer}-jre-headless from ${_systVer}"
    fi

    _mrun "apt-get install -t ${_systVer} openjdk-${_javaVer}-jre-headless ${_aptYesUnth}"
    _mrun "apt-get install -t ${_systVer}-security openjdk-${_javaVer}-jre-headless ${_aptYesUnth}"

    rm -f "${_aptList}"
    rm -f "${_aptNoValidUntil}"

    _apt_clean_update

    if [ -n "${_JAVA_NEW}" ]; then
      _JAVA_ITD=$("${_javaHome}/bin/java" --version 2>/dev/null \
        | awk '/^openjdk [0-9]/{print $2; exit}')
      case "${_JAVA_ITD}" in
        ''|*[!0-9.]*) _JAVA_ITD="" ;;
      esac
      if [ -z "${_JAVA_ITD}" ] \
        || [ "$(printf '%s\n' "${_JAVA_ITD}" "${_JAVA_NEW}" | sort -V | head -n1)" != "${_JAVA_NEW}" ]; then
        _msg "WARN: Java ${_javaVer} is ${_JAVA_ITD:-not answering} after the install from ${_systVer}, not ${_JAVA_NEW} or newer"
      fi
    fi
  fi
}

_sys_packages_install() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sys_packages_install"
  fi
  _if_to_do_fix
  if [ "${_STATUS}" = "INIT" ]; then
    _msg "INFO: Installing required libraries and tools..."
  else
    _msg "INFO: Upgrading required libraries and tools..."
  fi
  if [ "${_STATUS}" = "INIT" ]; then
    _if_hosted_sys
    if [[ "${_XTRAS_LIST}" =~ "SR" ]] \
      || [ "${_hostedSys}" = "YES" ]; then
      if [ "${_OS_CODE}" = "jessie" ]; then
        _APT_XTRA="openjdk-7-jre-headless nginx"
      elif [ "${_OS_CODE}" = "stretch" ]; then
        _APT_XTRA="openjdk-8-jre-headless nginx"
      elif [ "${_OS_CODE}" = "buster" ]; then
        _APT_XTRA="openjdk-11-jre-headless nginx"
      elif [ "${_OS_CODE}" = "bullseye" ]; then
        _APT_XTRA="openjdk-11-jre-headless openjdk-17-jre-headless nginx"
      elif [ "${_OS_CODE}" = "bookworm" ]; then
        _APT_XTRA="openjdk-17-jre-headless nginx"
        echo "deb http://$(_pick_debian_suite_mirror bullseye)/debian bullseye main contrib non-free" > /etc/apt/sources.list.d/bullseye.list
        echo "Acquire::Check-Valid-Until \"false\";" >> /etc/apt/apt.conf
        _apt_clean_update
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "TRCK: Installing now openjdk-11-jre-headless from Bullseye"
        fi
        _mrun "apt-get install -t bullseye openjdk-11-jre-headless ${_aptYesUnth}"
        rm -f /etc/apt/sources.list.d/bullseye.list
        rm -f /etc/apt/apt.conf
        _apt_clean_update
      elif [ "${_OS_CODE}" = "beowulf" ]; then
        _APT_XTRA="openjdk-11-jre-headless nginx"
      elif [ "${_OS_CODE}" = "chimaera" ]; then
        _APT_XTRA="openjdk-11-jre-headless openjdk-17-jre-headless nginx"
      elif [ "${_OS_CODE}" = "excalibur" ]; then
        _APT_XTRA="openjdk-21-jre-headless nginx"
        _other_sys_java_install "daedalus" "17"
        _other_sys_java_install "chimaera" "11"
      elif [ "${_OS_CODE}" = "daedalus" ]; then
        _APT_XTRA="openjdk-17-jre-headless nginx"
        _other_sys_java_install "chimaera" "11"
        _other_sys_java_install "excalibur" "21"
      fi
    else
      _APT_XTRA="nginx"
    fi
    _APT_ELSE="netcat-traditional nginx"
  else
    _APT_ITEM=$(dpkg --get-selections | grep openjdk-6-jdk | grep install 2>&1)
    if [[ "${_APT_ITEM}" =~ "install" ]]; then
      _mrun "apt-get remove openjdk-6-jdk -y --purge --auto-remove -qq"
    fi
    _APT_ITEM=$(dpkg --get-selections | grep openjdk-7-jdk | grep install 2>&1)
    if [[ "${_APT_ITEM}" =~ "install" ]]; then
      _mrun "apt-get remove openjdk-7-jdk -y --purge --auto-remove -qq"
    fi
    _if_hosted_sys
    if [[ "${_XTRAS_LIST}" =~ "SR" ]] \
      || [ "${_hostedSys}" = "YES" ]; then
      if [ "${_OS_CODE}" = "jessie" ]; then
        _APT_XTRA="openjdk-7-jre-headless"
      elif [ "${_OS_CODE}" = "stretch" ]; then
        _APT_XTRA="openjdk-8-jre-headless"
      elif [ "${_OS_CODE}" = "buster" ]; then
        _APT_XTRA="openjdk-11-jre-headless"
      elif [ "${_OS_CODE}" = "bullseye" ]; then
        _APT_XTRA="openjdk-11-jre-headless openjdk-17-jre-headless"
      elif [ "${_OS_CODE}" = "bookworm" ]; then
        _APT_XTRA="openjdk-17-jre-headless"
        echo "deb http://$(_pick_debian_suite_mirror bullseye)/debian bullseye main contrib non-free" > /etc/apt/sources.list.d/bullseye.list
        echo "Acquire::Check-Valid-Until \"false\";" >> /etc/apt/apt.conf
        _apt_clean_update
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "TRCK: Installing now openjdk-11-jre-headless from Bullseye"
        fi
        _mrun "apt-get install -t bullseye openjdk-11-jre-headless ${_aptYesUnth}"
        rm -f /etc/apt/sources.list.d/bullseye.list
        rm -f /etc/apt/apt.conf
        _apt_clean_update
      elif [ "${_OS_CODE}" = "beowulf" ]; then
        _APT_XTRA="openjdk-11-jre-headless"
      elif [ "${_OS_CODE}" = "chimaera" ]; then
        _APT_XTRA="openjdk-11-jre-headless openjdk-17-jre-headless"
      elif [ "${_OS_CODE}" = "excalibur" ]; then
        _APT_XTRA="openjdk-21-jre-headless"
        _other_sys_java_install "daedalus" "17"
        _other_sys_java_install "chimaera" "11"
      elif [ "${_OS_CODE}" = "daedalus" ]; then
        _APT_XTRA="openjdk-17-jre-headless"
        _other_sys_java_install "chimaera" "11"
        _other_sys_java_install "excalibur" "21"
      fi
    else
      _APT_XTRA=""
    fi
    _APT_ELSE="netcat-traditional"
    _apt_clean_update
    _mrun "service nginx start"
    ###
    for _PKG in nginx-extras nginx nginx-common nginx-full redis-server percona-release; do
      if _pkg_installed "${_PKG}"; then
        _mrun "apt-get remove ${_PKG} -y -qq"
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "PCKG: ${_PKG} removed as requested."
        fi
      fi
    done
    ###
    ### Make sure that nginx packages are locked in apt.
    if [ ! -e "/etc/apt/preferences.d/nginx-common" ]; then
      rm -f /etc/apt/preferences.d/nginx
      echo -e 'Package: nginx\nPin: release *\nPin-Priority: -1' > /etc/apt/preferences.d/nginx-common
      echo -e '\n\nPackage: nginx-common\nPin: release *\nPin-Priority: -1' >> /etc/apt/preferences.d/nginx-common
      _apt_clean_update
    fi
    ###
    _NGINX_GET_DPKG=$(dpkg --get-selections | grep nginx-common | grep 'hold$' 2>&1)
    if [[ ! "${_NGINX_GET_DPKG}" =~ "hold" ]]; then
      aptitude hold nginx &> /dev/null
      aptitude hold nginx-common &> /dev/null
      echo "nginx hold" | dpkg --set-selections &> /dev/null
      echo "nginx-common hold" | dpkg --set-selections &> /dev/null
      _apt_clean_update
    fi
    ###
    ### Make sure that percona-release package is locked in apt.
    if [ ! -e "/etc/apt/preferences.d/percona-release" ]; then
      echo -e 'Package: percona-release\nPin: release *\nPin-Priority: -1' > /etc/apt/preferences.d/percona-release
      _apt_clean_update
    fi
    ###
    _PERC_GET_DPKG=$(dpkg --get-selections | grep percona-release | grep 'hold$' 2>&1)
    if [[ ! "${_PERC_GET_DPKG}" =~ "hold" ]]; then
      aptitude hold percona-release &> /dev/null
      echo "percona-release hold" | dpkg --set-selections &> /dev/null
      _apt_clean_update
    fi
    ###
    for _PKG in libmariadb3 mariadb-common mailutils; do
      if _pkg_installed "${_PKG}"; then
        _mrun "apt-get remove --purge ${_PKG} -y -qq"
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "PCKG: ${_PKG} removed as requested."
        fi
      fi
    done
    ###
    ### Make sure that mariadb related packages are locked in apt.
    if [ ! -e "/etc/apt/preferences.d/mariadb-common" ]; then
      echo -e 'Package: libmariadb3\nPin: release *\nPin-Priority: -1' > /etc/apt/preferences.d/mariadb-common
      echo -e '\n\nPackage: mariadb-common\nPin: release *\nPin-Priority: -1' >> /etc/apt/preferences.d/mariadb-common
      echo -e '\n\nPackage: mailutils\nPin: release *\nPin-Priority: -1' >> /etc/apt/preferences.d/mariadb-common
      _apt_clean_update_no_releaseinfo_change
    fi
    ###
    _NGINX_GET_DPKG=$(dpkg --get-selections | grep mariadb-common | grep 'hold$' 2>&1)
    if [[ ! "${_NGINX_GET_DPKG}" =~ "hold" ]]; then
      aptitude hold libmariadb3 &> /dev/null
      aptitude hold mariadb-common &> /dev/null
      aptitude hold mailutils &> /dev/null
      echo "libmariadb3 hold" | dpkg --set-selections &> /dev/null
      echo "mariadb-common hold" | dpkg --set-selections &> /dev/null
      echo "mailutils hold" | dpkg --set-selections &> /dev/null
      _apt_clean_update_no_releaseinfo_change
    fi
  fi
  _EXTRA_LIB_APT="libmcrypt-dev"
  if [ ! -z "${_EXTRA_PACKAGES}" ]; then
    _EXTRA_PACKAGES="screen ${_EXTRA_PACKAGES}"
  else
    _EXTRA_PACKAGES="screen"
  fi
  # rsyslog is the only supported syslogd and must never be removed: the
  # legacy sysklogd/inetutils-syslogd arms purged rsyslog first, and sysklogd
  # has no install candidate on current Devuan/Debian at all, which left an
  # opted-in box with no syslog daemon. _USE_SYSKLOGD and
  # /root/.use.sysklogd.cnf are retired and ignored;
  # _run_aptitude_deps_install restores a missing rsyslog on every run.

  if [ "${_OS_CODE}" = "excalibur" ]; then
    _EXTRA_PACKAGES="autoconf2.69 \
                     automake-1.17 \
                     gnupg1-curl \
                     libpcre2-dev \
                     libpcre2-posix3 \
                     libpng-dev \
                     libpng16-16 \
                     libtinfo6 \
                     ${_EXTRA_PACKAGES}"
  elif [ "${_OS_CODE}" = "daedalus" ]; then
    _EXTRA_PACKAGES="autoconf2.69 \
                     automake1.11 \
                     automake-1.16 \
                     gnupg1-curl \
                     libpcre2-dev \
                     libpcre2-posix3 \
                     libpcre3 \
                     libpcre3-dev \
                     libpng-dev \
                     libpng16-16 \
                     libtinfo6 \
                     ${_EXTRA_PACKAGES}"
  elif [ "${_OS_CODE}" = "chimaera" ]; then
    _EXTRA_PACKAGES="autoconf2.69 \
                     automake1.11 \
                     automake-1.16 \
                     gnupg1-curl \
                     libpcre2-dev \
                     libpcre2-posix2 \
                     libpcre3 \
                     libpcre3-dev \
                     libpng-dev \
                     libpng16-16 \
                     libtinfo6 \
                     ${_EXTRA_PACKAGES}"
  elif [ "${_OS_CODE}" = "beowulf" ]; then
    _EXTRA_PACKAGES="autoconf2.64 \
                     automake1.11 \
                     automake-1.15 \
                     automake-1.16 \
                     gnupg1-curl \
                     libpcre2-dev \
                     libpcre2-posix0 \
                     libpcre3 \
                     libpcre3-dev \
                     libpng-dev \
                     libpng16-16 \
                     libtinfo6 \
                     ttf-dejavu \
                     ttf-dejavu-core \
                     ttf-dejavu-extra \
                     ${_EXTRA_PACKAGES}"
  elif [ "${_OS_CODE}" = "bookworm" ]; then
    _EXTRA_PACKAGES="autoconf2.69 \
                     automake1.11 \
                     automake-1.16 \
                     gnupg1-curl \
                     libpcre2-dev \
                     libpcre2-posix3 \
                     libpcre3 \
                     libpcre3-dev \
                     libpng-dev \
                     libpng16-16 \
                     libtinfo6 \
                     ${_EXTRA_PACKAGES}"
  elif [ "${_OS_CODE}" = "bullseye" ]; then
    _EXTRA_PACKAGES="autoconf2.69 \
                     automake1.11 \
                     automake-1.16 \
                     gnupg1-curl \
                     libpcre2-dev \
                     libpcre2-posix2 \
                     libpcre3 \
                     libpcre3-dev \
                     libpng-dev \
                     libpng16-16 \
                     libtinfo6 \
                     ${_EXTRA_PACKAGES}"
  elif [ "${_OS_CODE}" = "buster" ]; then
    _EXTRA_PACKAGES="autoconf2.64 \
                     automake1.11 \
                     automake-1.15 \
                     automake-1.16 \
                     gnupg1-curl \
                     libpcre2-dev \
                     libpcre2-posix0 \
                     libpcre3 \
                     libpcre3-dev \
                     libpng-dev \
                     libpng16-16 \
                     libtinfo6 \
                     ttf-dejavu \
                     ttf-dejavu-core \
                     ttf-dejavu-extra \
                     ${_EXTRA_PACKAGES}"
  elif [ "${_OS_CODE}" = "stretch" ]; then
    _EXTRA_PACKAGES="autoconf2.64 \
                     automake1.11 \
                     automake-1.15 \
                     gnupg1-curl \
                     libpcre2-dev \
                     libpcre2-posix0 \
                     libpcre3 \
                     libpcre3-dev \
                     libpng-dev \
                     libpng16-16 \
                     ttf-dejavu \
                     ttf-dejavu-core \
                     ttf-dejavu-extra \
                     ${_EXTRA_PACKAGES}"
  else
    _EXTRA_PACKAGES="autoconf2.64 \
                     automake1.11 \
                     automake-1.14 \
                     defoma \
                     gnupg-curl \
                     libpcre3 \
                     libpcre3-dev \
                     libpng-dev \
                     libpng12-0 \
                     libpng12-dev \
                     libpng12-0-dev \
                     libt1-5 \
                     libt1-dev \
                     t1lib-bin \
                     ttf-dejavu \
                     ttf-dejavu-core \
                     ttf-dejavu-extra \
                     ${_EXTRA_PACKAGES}"
  fi

  _EXTRA_PACKAGES="smem \
                   libgd3 \
                   libxpm-dev \
                   libwebp-dev \
                   ${_EXTRA_PACKAGES}"

  _if_hosted_sys
  if [[ "${_XTRAS_LIST}" =~ "IMG" ]] \
    || [[ "${_XTRAS_LIST}" =~ "ALL" ]] \
    || [ "${_hostedSys}" = "YES" ]; then
    _EXTRA_PACKAGES="advancecomp \
                     ca-certificates \
                     ca-certificates-java \
                     jpegoptim \
                     libjpeg-progs \
                     optipng \
                     pngcrush \
                     pngquant \
                     ${_EXTRA_PACKAGES}"
  fi

  if [ "${_VMFAMILY}" != "VS" ] && [ "${_OS_DIST}" != "Devuan" ]; then
    _EXTRA_PACKAGES="udev \
                     ${_EXTRA_PACKAGES}"
  fi

  _EXTRA_PACKAGES="imagemagick libmagickwand-dev graphviz libgraphviz-dev \
                   ${_EXTRA_PACKAGES}"

  _MAILSERV="postfix postfix-pcre s-nail"
}

###
### Sets one main.cf parameter when its value differs; true when it did.
###
_smtp_postconf_set() {
  if [ "$(postconf -h "${1}" 2>/dev/null)" != "${2}" ]; then
    postconf -e "${1} = ${2}" &> /dev/null
    return 0
  fi
  return 1
}

###
### Turns off the relay login BOA wrote (its file, or main.cf pointing at
### it); true when it changed anything. TLS goes back to opportunistic.
###
_smtp_relay_auth_off() {
  local _smtpAuthFile="/etc/postfix/boa_relay_sasl"
  local _done=1
  command -v postconf > /dev/null 2>&1 || return 1
  if [ "$(postconf -h smtp_sasl_password_maps 2>/dev/null)" = "texthash:${_smtpAuthFile}" ]; then
    postconf -e "smtp_sasl_auth_enable = no" &> /dev/null
    postconf -X smtp_sasl_password_maps smtp_sasl_security_options \
      smtp_sasl_tls_security_options smtp_tls_wrappermode &> /dev/null
    postconf -e "smtp_tls_security_level = may" &> /dev/null
    _done=0
  fi
  if [ -e "${_smtpAuthFile}" ] || [ -L "${_smtpAuthFile}" ]; then
    rm -f "${_smtpAuthFile}"
    _done=0
  fi
  return "${_done}"
}

###
### Says so when the relay's certificate does not pass the check its login
### depends on: mail for such a relay waits in the queue, and the pass is
### where an operator reads why. One test connection, made as Postfix makes
### its own (posttls-finger with the CA file, CA path and name match Postfix
### has, $2 = yes for TLS from the first byte). Says nothing when the relay
### passes, when it cannot be reached or offers no TLS, when the tool is not
### there, and when the box holds a TLS policy map or a trust anchor file,
### which the test does not follow. Changes no Postfix setting and never
### runs longer than its timeout.
###
_smtp_relay_cert_warn() {
  local _rly="${1}" _wrap="${2}" _ca _cp _out _why
  local -a _arg _mt
  command -v posttls-finger > /dev/null 2>&1 || return 0
  command -v timeout > /dev/null 2>&1 || return 0
  [ -z "$(postconf -h smtp_tls_policy_maps 2>/dev/null)" ] || return 0
  [ -z "$(postconf -h smtp_tls_trust_anchor_file 2>/dev/null)" ] || return 0
  _ca="$(postconf -h smtp_tls_CAfile 2>/dev/null)"
  [ -s "${_ca}" ] || return 0
  _cp="$(postconf -h smtp_tls_CApath 2>/dev/null)"
  _arg=(-t 10 -l secure -c -F "${_ca}")
  [ -n "${_cp}" ] && [ -d "${_cp}" ] && _arg+=(-P "${_cp}")
  [ "${_wrap}" = "yes" ] && _arg+=(-w)
  read -r -a _mt <<< "$(postconf -h smtp_tls_secure_cert_match 2>/dev/null | tr ',:' '  ')"
  _out="$(timeout -k 5 25 posttls-finger "${_arg[@]}" "${_rly}" "${_mt[@]}" 2>&1 < /dev/null)"
  # the verdict is the tool's own line, matched from its start: the names in
  # the certificate are printed too and can hold any wording
  printf '%s\n' "${_out}" \
    | grep -q "^posttls-finger: Verified TLS connection established to " && return 0
  printf '%s\n' "${_out}" \
    | grep -q "^posttls-finger: [A-Za-z]* TLS connection established to " || return 0
  # the reason as the TLS library words it, taken after the relay's own
  # "host[address]:port: "; it can name the certificate's issuer, so a later
  # ": " is the certificate's and only plain characters of it are shown
  _why="$(printf '%s\n' "${_out}" \
    | grep -E -m1 "^posttls-finger: ([A-Za-z]+ )?certificate verification failed for ")"
  _why="${_why#*certificate verification failed for }"
  case "${_why}" in
    *": "*) _why="${_why#*: }" ;;
    *) _why="" ;;
  esac
  _why="${_why#num=*:}"
  _why="${_why//[^a-zA-Z0-9 .,=_-]/}"
  _why="${_why:0:100}"
  _msg "WARN: the relay ${_rly} does not pass the certificate check${_why:+: ${_why}}"
  _msg "WARN: relay mail waits until it does; _SMTP_RELAY_VERIFY=NO sends without the check"
  return 0
}

###
### The TLS level for a relay BOA sends a login to, or speaks TLS to from the
### first byte (port 465): secure, the relay's certificate checked against
### the CA file, or encrypt with _SMTP_RELAY_VERIFY=NO; true when main.cf
### changed. The CA file is read by the SMTP client before its chroot, unlike
### a CA directory. A CA file set by hand, as for a relay signed by a private
### CA, stays, and so does this one without the check: at levels encrypt and
### may no delivery depends on it, and Debian 13's own main.cf names the file.
###
_smtp_relay_tls_level() {
  local _smtpCaFile="/etc/ssl/certs/ca-certificates.crt"
  local _chg=1
  if [ "${_SMTP_RELAY_VERIFY}" = "NO" ]; then
    _smtp_postconf_set smtp_tls_security_level encrypt && _chg=0
  else
    if [ ! -s "${_smtpCaFile}" ]; then
      _mrun "${_INSTAPP} ca-certificates"
    fi
    if [ -z "$(postconf -h smtp_tls_CAfile 2>/dev/null)" ]; then
      _smtp_postconf_set smtp_tls_CAfile "${_smtpCaFile}" && _chg=0
    fi
    if [ ! -s "$(postconf -h smtp_tls_CAfile 2>/dev/null)" ]; then
      _msg "WARN: no CA file for the relay's certificate check, relay mail waits"
    fi
    _smtp_postconf_set smtp_tls_security_level secure && _chg=0
  fi
  return "${_chg}"
}

###
### A relay on port 465 with no login speaks TLS from the first byte: BOA sets
### the wrapper mode and the TLS level for it and records the relay in its
### mark, so that it takes them back, to the mode off and level may, only
### when it set them. A wrapper mode found on with no mark was set by hand
### and is left as it is, with its level. Runs after _smtp_relay_auth_off,
### which takes back a mode BOA set with a login. True when main.cf changed;
### _SMTP_RELAY_WRAP=YES when the relay has BOA's mode.
###
_smtp_relay_tls_own() {
  local _mark="/etc/boa/control/smtp-relay-tls"
  local _chg=1
  _SMTP_RELAY_WRAP=NO
  if [[ "${1}" =~ :465$ ]]; then
    if [ ! -e "${_mark}" ] \
      && [ "$(postconf -h smtp_tls_wrappermode 2>/dev/null)" = "yes" ]; then
      return 1
    fi
    mkdir -p /etc/boa/control
    if [ "$(cat "${_mark}" 2>/dev/null)" != "${1}" ]; then
      printf '%s\n' "${1}" > "${_mark}"
    fi
    _smtp_relay_tls_level && _chg=0
    _smtp_postconf_set smtp_tls_wrappermode yes && _chg=0
    _SMTP_RELAY_WRAP=YES
  elif [ -e "${_mark}" ]; then
    postconf -X smtp_tls_wrappermode &> /dev/null
    postconf -e "smtp_tls_security_level = may" &> /dev/null
    rm -f "${_mark}"
    _chg=0
  fi
  return "${_chg}"
}

###
### The relay from _SMTP_RELAY_HOST: host, host:port, [host] or [host]:port
### (brackets skip the MX lookup, as a relay on port 587 or 465 needs). Set
### with postconf, so one relay replaces another and nothing else in main.cf
### is touched. The setting wins over a relay set by hand, and the pass
### says so when it replaces the same host's [host] or port: BOA cannot tell
### such a form from one it wrote itself from an earlier value. With
### _SMTP_RELAY_USER and _SMTP_RELAY_PASS also set, the relay gets a login
### (SASL over TLS, as Amazon SES and other authenticated relays need; port
### 465 uses TLS from the first byte). The login goes only to a relay whose
### certificate a CA in the system's bundle signed for the relay's own name
### (level secure); _SMTP_RELAY_VERIFY=NO keeps TLS required without that
### check, for a relay whose certificate cannot pass. Without a login BOA
### turns off only a login it wrote itself, never one configured by hand, and
### a relay on port 465 gets TLS from the first byte at the same level
### (_smtp_relay_tls_own).
### Settings it cannot use change nothing at all.
###
_smtp_relay_apply() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _smtp_relay_apply"
  fi
  # The login BOA writes: root-only, read by the Postfix SMTP client before
  # it drops privileges; texthash needs no postmap and no database type,
  # which differs between Postfix builds.
  local _smtpAuthFile="/etc/postfix/boa_relay_sasl"
  local _rlyRe='^(\[[a-z0-9.-]+\]|[a-z0-9.-]+)(:[0-9]{1,5})?$'
  local _reload=NO _line _wrap=no _rly _cur _login=NO
  [ -e "/etc/postfix/main.cf" ] || return 0
  command -v postconf > /dev/null 2>&1 || return 0
  # Cleaned here too: an upgrade pass reads the box's cnf after the early
  # clean-up of names ran, so the value arrives as written there.
  _rly="${_SMTP_RELAY_HOST//[^a-zA-Z0-9.:\[\]-]/}"
  _rly="$(echo -n "${_rly}" | tr 'A-Z' 'a-z')"
  if [[ ! "${_rly}" =~ ${_rlyRe} ]]; then
    _msg "WARN: _SMTP_RELAY_HOST ${_rly} is not host, host:port, [host] or [host]:port"
    _msg "WARN: Postfix relay left as it is"
    return 0
  fi
  # A login that cannot be written is refused before the relay is touched:
  # a new relay with the old relay's login would send without one.
  if [ -n "${_SMTP_RELAY_USER}" ] && [ -n "${_SMTP_RELAY_PASS}" ]; then
    if [[ "${_SMTP_RELAY_USER}${_SMTP_RELAY_PASS}" =~ [[:space:]] ]] \
      || [[ "${_SMTP_RELAY_USER}" =~ : ]]; then
      _msg "WARN: _SMTP_RELAY_USER or _SMTP_RELAY_PASS holds a blank, or the user a colon"
      _msg "WARN: Postfix relay and its login left as they are"
      return 0
    fi
    _login=YES
  fi
  # A bare host over the same host's [host], [host]:port or host:port: mail
  # then leaves for port 25, and a login set up by hand for the fuller form
  # no longer applies. Said, since the fix is one edit of the setting.
  _cur="$(postconf -h relayhost 2>/dev/null | tr 'A-Z' 'a-z')"
  if [[ "${_rly}" =~ ^[a-z0-9.-]+$ ]]; then
    case "${_cur}" in
      "[${_rly}]"|"[${_rly}]":*|"${_rly}":*)
        _msg "WARN: Postfix relayhost ${_cur} is replaced by ${_rly}, as _SMTP_RELAY_HOST has it"
        _msg "WARN: to keep the brackets or the port, write them in _SMTP_RELAY_HOST"
        ;;
    esac
  fi
  _smtp_postconf_set relayhost "${_rly}" && _reload=YES
  if [ "${_login}" = "YES" ]; then
    # PLAIN and LOGIN for the Postfix SMTP client come from this package
    if ! _pkg_installed "libsasl2-modules"; then
      _mrun "${_INSTAPP} libsasl2-modules"
    fi
    _line="${_rly} ${_SMTP_RELAY_USER}:${_SMTP_RELAY_PASS}"
    if [ "$(cat "${_smtpAuthFile}" 2>/dev/null)" != "${_line}" ] \
      || [ -L "${_smtpAuthFile}" ] \
      || [ "$(stat -c '%u:%a' "${_smtpAuthFile}" 2>/dev/null)" != "0:600" ]; then
      # written beside and moved over: Postfix never finds no file
      rm -f "${_smtpAuthFile}.tmp"
      ( umask 077; printf '%s\n' "${_line}" > "${_smtpAuthFile}.tmp" )
      chown root:root "${_smtpAuthFile}.tmp"
      chmod 600 "${_smtpAuthFile}.tmp"
      mv -f "${_smtpAuthFile}.tmp" "${_smtpAuthFile}"
      _reload=YES
    fi
    [[ "${_rly}" =~ :465$ ]] && _wrap=yes
    _smtp_postconf_set smtp_sasl_auth_enable yes && _reload=YES
    _smtp_postconf_set smtp_sasl_password_maps "texthash:${_smtpAuthFile}" && _reload=YES
    _smtp_postconf_set smtp_sasl_security_options noanonymous && _reload=YES
    _smtp_postconf_set smtp_sasl_tls_security_options noanonymous && _reload=YES
    _smtp_relay_tls_level && _reload=YES
    _smtp_postconf_set smtp_tls_wrappermode "${_wrap}" && _reload=YES
    # the mode is the login's now: a later pass without it takes it back
    rm -f /etc/boa/control/smtp-relay-tls
  else
    _smtp_relay_auth_off && _reload=YES
    _smtp_relay_tls_own "${_rly}" && _reload=YES
    [ "${_SMTP_RELAY_WRAP}" = "YES" ] && _wrap=yes
  fi
  [ "${_reload}" = "YES" ] && postfix reload &> /dev/null
  if { [ "${_login}" = "YES" ] || [ "${_wrap}" = "yes" ]; } \
    && [ "${_SMTP_RELAY_VERIFY}" != "NO" ]; then
    _smtp_relay_cert_warn "${_rly}" "${_wrap}"
  fi
  return 0
}

###
### True when the IPv4 address $1 is in the SPF ip4 value $2 (an address,
### or a network with its prefix length).
###
_smtp_spf_ip_in() {
  local _net _len _o1 _o2 _o3 _o4 _ipNr _netNr _mask
  _net="${2%%/*}"
  _len=32
  [[ "${2}" == */* ]] && _len="${2#*/}"
  [[ "${_len}" =~ ^[0-9]{1,2}$ ]] || return 1
  [ "$((10#${_len}))" -le 32 ] || return 1
  [[ "${1}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  [[ "${_net}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS=. read -r _o1 _o2 _o3 _o4 <<< "${1}"
  _ipNr=$(( (10#${_o1} << 24) | (10#${_o2} << 16) | (10#${_o3} << 8) | 10#${_o4} ))
  IFS=. read -r _o1 _o2 _o3 _o4 <<< "${_net}"
  _netNr=$(( (10#${_o1} << 24) | (10#${_o2} << 16) | (10#${_o3} << 8) | 10#${_o4} ))
  _mask=$(( (0xFFFFFFFF << (32 - 10#${_len})) & 0xFFFFFFFF ))
  [ "$(( _ipNr & _mask ))" = "$(( _netNr & _mask ))" ]
}

###
### One line when the mail this box sends may fail SPF at the receiver.
### Postfix takes the envelope sender's domain from /etc/mailname (myorigin)
### and, with no relayhost, delivers straight from this box over IPv4, so
### that name needs an SPF record naming the box's IPv4 address; through a
### relay the receiver sees the relay's address, so any record will do. The
### relayhost is read from main.cf after _smtp_check applied it: a set
### _SMTP_RELAY_HOST with local sendmail allowed for sites is direct delivery.
### Never fails or holds the pass: each DNS read is cut at 5 seconds, and a
### read with no usable answer says so instead of warning about SPF. Silent
### when the record names the box, except in debug mode.
###
_smtp_spf_check() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _smtp_spf_check"
  fi
  local _spfName _spfIp _spfRelay _spfOut _spfRc _spfState _spfRecs _spfNr
  local _spfTerm _spfHit _spfByA _spfOther _spfAddr
  local -a _spfTerms
  _spfName="$(head -n 1 /etc/mailname 2>/dev/null)"
  _spfName="${_spfName//[^a-zA-Z0-9-.]/}"
  if [ -z "${_spfName}" ]; then
    _spfName="$(hostname -f 2>/dev/null)"
    _spfName="${_spfName//[^a-zA-Z0-9-.]/}"
  fi
  _spfName="$(echo -n "${_spfName}" | tr 'A-Z' 'a-z')"
  _spfName="${_spfName%.}"
  if [[ ! "${_spfName}" =~ \. ]]; then
    _msg "INFO: SPF not checked: this box has no public name in /etc/mailname or hostname -f"
    return 0
  fi
  if ! command -v dig > /dev/null 2>&1; then
    _msg "INFO: SPF for ${_spfName} not checked: dig is not installed"
    return 0
  fi
  _spfRelay="$(sed -n 's/^relayhost[[:space:]]*=[[:space:]]*//p' \
    /etc/postfix/main.cf 2>/dev/null | tail -n 1)"
  _spfRelay="${_spfRelay//[[:space:]]/}"
  _spfIp="$(cat /root/.found_correct_ipv4.cnf 2>/dev/null | tr -d '[:space:]')"
  [ -z "${_spfIp}" ] && _spfIp="${_THISHTIP}"
  [ -z "${_spfIp}" ] && _spfIp="${_MY_OWNIP}"
  [[ "${_spfIp}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || _spfIp=""
  _spfOut="$(timeout 5 dig +time=2 +tries=1 +noall +comments +answer \
    TXT "${_spfName}" 2>/dev/null)"
  _spfRc=$?
  if [ "${_spfRc}" = "124" ] || [ "${_spfRc}" = "9" ]; then
    _msg "INFO: SPF for ${_spfName} not checked: DNS gave no answer within 5 seconds"
    return 0
  fi
  _spfState="$(echo "${_spfOut}" \
    | sed -n 's/.*->>HEADER<<-.* status: \([A-Z]*\).*/\1/p' | head -n 1)"
  if [ "${_spfState}" = "NXDOMAIN" ]; then
    _msg "INFO: SPF for ${_spfName} not checked: the name is not in public DNS yet"
    return 0
  elif [ "${_spfState}" != "NOERROR" ]; then
    _msg "INFO: SPF for ${_spfName} not checked: DNS answered ${_spfState:-nothing usable}"
    return 0
  fi
  ### TXT answer lines only; the strings of one record are joined as they
  ### are read (RFC 7208 3.3), mechanism names are case-insensitive.
  _spfRecs="$(echo "${_spfOut}" \
    | sed -n 's/^[^;][^[:space:]]*[[:space:]][[:space:]]*[0-9][0-9]*[[:space:]][[:space:]]*IN[[:space:]][[:space:]]*TXT[[:space:]][[:space:]]*//p' \
    | sed 's/" "//g; s/"//g' | tr 'A-Z' 'a-z' | grep -E '^v=spf1( |$)')"
  _spfNr=0
  [ -n "${_spfRecs}" ] && _spfNr="$(echo "${_spfRecs}" | grep -c '^')"
  if [ "${_spfNr}" -gt 1 ]; then
    _msg "WARN: ${_spfName} has ${_spfNr} SPF records: receivers treat that as an error, so keep one"
    return 0
  elif [ "${_spfNr}" = "0" ]; then
    if [ -n "${_spfRelay}" ]; then
      _msg "WARN: ${_spfName} has no SPF record: publish one naming the sending addresses of the relay ${_spfRelay}"
    elif [ -n "${_spfIp}" ]; then
      _msg "WARN: ${_spfName} has no SPF record, so receivers such as Gmail may refuse this box's mail: publish ${_spfName} TXT \"v=spf1 ip4:${_spfIp} ~all\""
    else
      _msg "WARN: ${_spfName} has no SPF record, so receivers such as Gmail may refuse this box's mail: publish one naming this box's IPv4 address"
    fi
    return 0
  fi
  if [ -n "${_spfRelay}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: SPF for ${_spfName} found; mail leaves through the relay ${_spfRelay}"
    fi
    return 0
  elif [ -z "${_spfIp}" ]; then
    _msg "INFO: SPF for ${_spfName} found, not compared: this box's IPv4 address is not known"
    return 0
  fi
  _spfHit=NO
  _spfByA=NO
  _spfOther=""
  IFS=' ' read -r -a _spfTerms <<< "${_spfRecs#v=spf1}"
  for _spfTerm in "${_spfTerms[@]}"; do
    case "${_spfTerm}" in
      ip4:*|+ip4:*)
        _smtp_spf_ip_in "${_spfIp}" "${_spfTerm#*ip4:}" && _spfHit=YES
        ;;
      a|+a|a/32|+a/32)
        _spfByA=YES
        ;;
      all|+all)
        _spfHit=YES
        ;;
      a:*|+a:*|a/*|+a/*|mx|+mx|mx:*|+mx:*|mx/*|+mx/*|include:*|+include:*|exists:*|+exists:*|ptr|+ptr|ptr:*|+ptr:*|redirect=*)
        _spfTerm="${_spfTerm#+}"
        _spfOther="${_spfOther} ${_spfTerm%%[:=/]*}"
        ;;
    esac
  done
  if [ "${_spfHit}" = "NO" ] && [ "${_spfByA}" = "YES" ]; then
    _spfAddr="$(timeout 5 dig +time=2 +tries=1 +short A "${_spfName}" 2>/dev/null)"
    _spfRc=$?
    if [ "${_spfRc}" = "124" ] || [ "${_spfRc}" = "9" ]; then
      _msg "INFO: SPF for ${_spfName} not compared: its a term needs the A record, and DNS gave no answer within 5 seconds"
      return 0
    fi
    echo "${_spfAddr}" | grep -qxF "${_spfIp}" && _spfHit=YES
  fi
  if [ "${_spfHit}" = "YES" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: SPF for ${_spfName} names ${_spfIp}"
    fi
  elif [ -n "${_spfOther}" ]; then
    _msg "INFO: SPF for ${_spfName} names ${_spfIp} in no ip4 or a term, and its${_spfOther} terms are not followed here: ${_spfRecs}"
  else
    _msg "WARN: the SPF record of ${_spfName} does not name ${_spfIp}, the address this box sends from, so receivers such as Gmail may refuse its mail: ${_spfRecs}"
  fi
  return 0
}

###
### TLS key exchange of the Postfix SMTP server and client. Empty
### tls_eecdh_auto_curves and tls_ffdhe_auto_groups leave the groups to
### OpenSSL, whose 3.5 defaults prefer the hybrid X25519MLKEM768 and send
### two key shares (the hybrid and X25519), so a classical peer costs no
### extra round trip. A Postfix list is one preference class even with the
### hybrid named in it: the peer's classical key share wins. Postfix takes
### the empty value from 3.6.17, 3.7.13, 3.8.8, 3.9.2 and 3.10 on; an older
### one stops on it (bad string length), so it keeps its own list. A value
### already in main.cf, set by hand or by an earlier pass, is never changed.
### True when it changed anything.
###
_smtp_tls_groups_apply() {
  local _ver _maj _min _pat _par _ok=NO _done=1
  [ -e "/etc/postfix/main.cf" ] || return 1
  command -v postconf > /dev/null 2>&1 || return 1
  _ver="$(postconf -h mail_version 2>/dev/null)"
  [[ "${_ver}" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+) ]] || return 1
  _maj="${BASH_REMATCH[1]}"
  _min="${BASH_REMATCH[2]}"
  _pat="${BASH_REMATCH[3]}"
  if [ "${_maj}" -gt 3 ] || { [ "${_maj}" -eq 3 ] && [ "${_min}" -ge 10 ]; }; then
    _ok=YES
  elif [ "${_maj}" -eq 3 ]; then
    case "${_min}" in
      6) [ "${_pat}" -ge 17 ] && _ok=YES ;;
      7) [ "${_pat}" -ge 13 ] && _ok=YES ;;
      8) [ "${_pat}" -ge 8 ] && _ok=YES ;;
      9) [ "${_pat}" -ge 2 ] && _ok=YES ;;
    esac
  fi
  [ "${_ok}" = "YES" ] || return 1
  for _par in tls_eecdh_auto_curves tls_ffdhe_auto_groups; do
    # Postfix 3.6 and 3.7 have no tls_ffdhe_auto_groups.
    postconf -d 2>/dev/null | grep -q "^${_par} =" || continue
    [ -n "$(postconf -n "${_par}" 2>/dev/null)" ] && continue
    postconf -e "${_par} =" &> /dev/null && _done=0
  done
  if [ "${_done}" = "0" ] && [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Postfix ${_ver} TLS groups left to OpenSSL"
  fi
  return "${_done}"
}

_smtp_check() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _smtp_check"
  fi
  _smtp_tls_groups_apply && postfix reload &> /dev/null
  ###
  ### Diagnostic only: when no relay host is configured, test whether outgoing
  ### port 25 works and warn if it doesn't. _SMTP_RELAY_TEST=NO skips it. This
  ### must NOT enclose the relayhost logic below -- it never runs when a relay
  ### is set, which would leave _SMTP_RELAY_HOST unapplied.
  ###
  if [ -z "${_SMTP_RELAY_HOST}" ] && [ "${_SMTP_RELAY_TEST}" = "YES" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Checking SMTP connections..."
    fi
    if ! command nc -w 10 -z smtp.gmail.com 25 >/dev/null 2>&1 ; then
      cat <<EOF

      Your outgoing SMTP port 25 doesn't work
      as expected, so your server can't send out
      any emails directly.

      Your SMTP relay host, if available, should be added as
        _SMTP_RELAY_HOST="smtp.your.relay.server"
      in the /root/.barracuda.cnf file.

      For now we will continue the installation anyway,
      but you will have to find the welcome email with all
      initial access credentials in the file located in:

        /data/disk/o1/log/setupmail.txt

EOF
    fi
  fi
  ###
  ### Apply the configured SMTP relay to Postfix, independent of the port-25
  ### diagnostic above and of _SMTP_RELAY_TEST. Gate: if local sendmail is
  ### enabled for hosted sites (/etc/boa/.allow.sendmail.cnf present), stay in
  ### no-relay/direct mode -- routing through the relay would re-stamp the
  ### sites' own mail to the relay's single sending domain. Self-correcting
  ### both ways: enabling the allow file reverts an already-active relayhost
  ### back to direct. _SMTP_RELAY_SITES=YES lifts the gate, for a relay that
  ### keeps each sender's own address: the sites' mail goes through it too.
  ###
  if [ ! -z "${_SMTP_RELAY_HOST}" ] \
    && [ "${_ALLOW_SENDMAIL}" != "YES" ] \
    && [ ! -e "/etc/boa/.allow.sendmail.cnf" ]; then
    _smtp_relay_apply
  elif [ ! -z "${_SMTP_RELAY_HOST}" ] \
    && [ "${_SMTP_RELAY_SITES}" = "YES" ]; then
    _smtp_relay_apply
  elif [ "${_ALLOW_SENDMAIL}" = "YES" ] \
    || [ -e "/etc/boa/.allow.sendmail.cnf" ]; then
    local _smtpReload=NO
    if grep -qE "^relayhost = ." /etc/postfix/main.cf 2>/dev/null; then
      sed -i "s/^relayhost = .*/relayhost =/g" /etc/postfix/main.cf &> /dev/null
      wait
      _smtpReload=YES
    fi
    _smtp_relay_auth_off && _smtpReload=YES
    # direct delivery to port 25 never takes the 465 relay's TLS mode
    _smtp_relay_tls_own "" && _smtpReload=YES
    [ "${_smtpReload}" = "YES" ] && postfix reload &> /dev/null
  fi
  _smtp_spf_check
}

_if_install_vnstat() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_vnstat"
  fi
  if [ ! -e "/var/log/boa/cloud_vhost.pid" ]; then
    _VNSTAT_ITD=$(vnstat --version 2>&1 \
      | tr -d "\n" \
      | cut -d" " -f2 \
      | awk '{ print $1}' 2>&1)
    if [ ! -e "${_pthLog}/vnstat-${_VNSTAT_VRN}.log" ] \
      || [ "${_VNSTAT_ITD}" != "${_VNSTAT_VRN}" ] \
      || [ ! -e "/usr/bin/vnstat" ] \
      || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Installing VnStat monitor..."
      fi
      cd /var/opt
      rm -rf vnstat*
      _get_dev_src "vnstat-${_VNSTAT_VRN}.tar.gz"
      cd vnstat-${_VNSTAT_VRN}
      _mrun "bash ./configure --prefix=/usr --sysconfdir=/etc"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      for INF in `vnstat --iflist \
        | sed "s/Available interfaces//g; s/(1000 Mbit)//g; s/(100 Mbit)//g; s/ lo//g;" \
        | cut -d: -f2` ;do vnstat -i $INF &> /dev/null;done
      cp -af /var/opt/vnstat-${_VNSTAT_VRN}/examples/init.d/debian/vnstat \
        /etc/init.d/vnstat
      chmod 755 /etc/init.d/vnstat &> /dev/null
      _mrun "update-rc.d vnstat defaults"
      if [ -e "/usr/etc/vnstat.conf" ]; then
        sed -i "s/^MaxBandwidth.*/MaxBandwidth 1000/g" /usr/etc/vnstat.conf
      fi
      if [ -e "/etc/vnstat.conf" ]; then
        sed -i "s/^MaxBandwidth.*/MaxBandwidth 1000/g" /etc/vnstat.conf
      fi
      _mrun "service vnstat start"
      _mrun "killall vnstatd"
      touch ${_pthLog}/vnstat-${_VNSTAT_VRN}.log
      _mrun "service vnstat restart"
    fi
  fi
  if [ -e "/etc/init.d/vnstat" ] \
    && [ "${_VMFAMILY}" = "VS" ] \
    && [ ! -e "/boot/grub/grub.cfg" ] \
    && [ ! -e "/boot/grub/menu.lst" ]; then
    _mrun "service vnstat stop"
    _mrun "update-rc.d -f vnstat remove"
    rm -f /etc/init.d/vnstat
    rm -f /usr/bin/vnstat
    rm -rf /var/lib/vnstat
  fi
  if [ -e "/usr/etc/vnstat.conf" ]; then
    sed -i "s/^MaxBandwidth.*/MaxBandwidth 1000/g" /usr/etc/vnstat.conf
    _mrun "service vnstat restart"
  fi
}

#
# Directory holding the mydumper every caller actually runs. Provision
# hard-codes /usr/local/bin/mydumper and the shell tools resolve the bare
# name with /usr/local/bin first in PATH, so that is the one that counts;
# follow the symlink to reach the build it really belongs to.
_myquick_real_mydumper_dir() {
  local _mdReal
  _mdReal=$(readlink -f /usr/local/bin/mydumper 2> /dev/null)
  if [ -z "${_mdReal}" ] || [ ! -x "${_mdReal}" ]; then
    _mdReal=$(readlink -f "$(command -v mydumper 2> /dev/null)" 2> /dev/null)
  fi
  if [ -z "${_mdReal}" ] || [ ! -x "${_mdReal}" ]; then
    return 1
  fi
  printf '%s' "${_mdReal%/*}"
}

_myquick_myloader_wrapper() {
  local _MYL_HELP
  local _MYL_LOCAL=/usr/local/bin/myloader
  local _MYL_MARK="BOA myloader wrapper"
  local _MYL_REAL
  local _MYL_DIR
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _myquick_myloader_wrapper"
  fi
  ### Every shipped caller resolves /usr/local/bin/myloader (or bare
  ### myloader with /usr/local/bin first in PATH), so that path must
  ### translate between the caller flag style and what the installed
  ### binary accepts: pre-0.20.1 has no --drop-table, 1.0.x removed
  ### --overwrite-tables. Idempotent; safe to run on every pass.
  ###
  ### The real binary is the myloader shipped BESIDE the mydumper the
  ### callers run, never simply whatever sits in /usr/bin: preferring
  ### /usr/bin unconditionally paired a source-built mydumper with an
  ### older packaged myloader on a reporter's box, and the resulting
  ### split pair failed every import.
  _MYL_DIR=$(_myquick_real_mydumper_dir)
  if [ -n "${_MYL_DIR}" ] \
    && [[ -x "${_MYL_DIR}/myloader" ]] \
    && ! grep -q "${_MYL_MARK}" "${_MYL_DIR}/myloader" 2> /dev/null; then
    ### The peer binary. Guarded against our own wrapper from a prior
    ### pass, which would otherwise be treated as the target and exec
    ### itself; a fresh source build installed in place lands here too,
    ### winning over a stale myloader.bin left by an earlier heal.
    _MYL_REAL="${_MYL_DIR}/myloader"
  elif [[ -x "${_MYL_LOCAL}.bin" ]]; then
    ### Source layout already healed on a prior pass.
    _MYL_REAL="${_MYL_LOCAL}.bin"
  elif [[ -x "/usr/bin/myloader" ]]; then
    ### Last resort: no resolvable mydumper to pair with.
    _MYL_REAL=/usr/bin/myloader
  else
    return 0
  fi
  _MYL_HELP=$("${_MYL_REAL}" --help 2>&1)
  ### Fail-safe: leave everything untouched if the binary cannot even
  ### print its help (missing libs mid-upgrade etc.).
  if ! echo "${_MYL_HELP}" | grep -q "Usage"; then
    return 0
  fi
  ### Line-anchored probes: 1.0.x --help still mentions overwrite-tables
  ### inside the --overwrite-unsafe description, so match the option
  ### only; the short prefix moved between versions, so allow "-o, ".
  if ! echo "${_MYL_HELP}" \
    | grep -qE "^[[:space:]]+(-o, )?--drop-table"; then
    if [[ "${_MYL_REAL}" = "${_MYL_LOCAL}" ]]; then
      mv -f "${_MYL_LOCAL}" "${_MYL_LOCAL}.bin"
      _MYL_REAL="${_MYL_LOCAL}.bin"
    fi
    rm -f "${_MYL_LOCAL}"
    cat > "${_MYL_LOCAL}" <<MYLOADERHDR
#!/bin/bash
# BOA myloader wrapper
# Pre-0.20.1 myloader has no --drop-table; translate for current
# callers. Legacy modes other than DROP were never used by BOA.
# The target is pinned to the build the installed mydumper came from,
# not re-derived at run time, so a stale packaged myloader cannot
# capture this path behind the callers' backs.
_MYL_REAL=${_MYL_REAL}
MYLOADERHDR
    cat >> "${_MYL_LOCAL}" <<'MYLOADEREOF'
[[ -x "${_MYL_REAL}" ]] || _MYL_REAL=/usr/local/bin/myloader.bin
[[ -x "${_MYL_REAL}" ]] || _MYL_REAL=/usr/bin/myloader
_MYL_ARGS=()
for _MYL_A in "$@"; do
  if [[ "${_MYL_A}" == "--drop-table" ]] \
    || [[ "${_MYL_A}" == --drop-table=* ]]; then
    _MYL_ARGS+=("--overwrite-tables")
  else
    _MYL_ARGS+=("${_MYL_A}")
  fi
done
exec "${_MYL_REAL}" "${_MYL_ARGS[@]}"
MYLOADEREOF
    chmod 755 "${_MYL_LOCAL}"
  elif ! echo "${_MYL_HELP}" \
    | grep -qE "^[[:space:]]+(-o, )?--overwrite-tables[[:space:]]"; then
    if [[ "${_MYL_REAL}" = "${_MYL_LOCAL}" ]]; then
      mv -f "${_MYL_LOCAL}" "${_MYL_LOCAL}.bin"
      _MYL_REAL="${_MYL_LOCAL}.bin"
    fi
    rm -f "${_MYL_LOCAL}"
    cat > "${_MYL_LOCAL}" <<MYLOADERHDR
#!/bin/bash
# BOA myloader wrapper
# myloader >= 1.0 removed --overwrite-tables; translate for older callers.
# The target is pinned to the build the installed mydumper came from.
_MYL_REAL=${_MYL_REAL}
MYLOADERHDR
    cat >> "${_MYL_LOCAL}" <<'MYLOADEREOF'
[[ -x "${_MYL_REAL}" ]] || _MYL_REAL=/usr/local/bin/myloader.bin
[[ -x "${_MYL_REAL}" ]] || _MYL_REAL=/usr/bin/myloader
_MYL_ARGS=()
for _MYL_A in "$@"; do
  if [[ "${_MYL_A}" == "--overwrite-tables" ]]; then
    _MYL_ARGS+=("--drop-table=DROP")
  else
    _MYL_ARGS+=("${_MYL_A}")
  fi
done
exec "${_MYL_REAL}" "${_MYL_ARGS[@]}"
MYLOADEREOF
    chmod 755 "${_MYL_LOCAL}"
  else
    ### Both styles accepted; a plain symlink is enough, but leave a
    ### source build that already owns the path untouched.
    if [[ "${_MYL_REAL}" != "${_MYL_LOCAL}" ]]; then
      rm -f "${_MYL_LOCAL}"
      ln -sfn "${_MYL_REAL}" "${_MYL_LOCAL}"
    fi
  fi
}

#
# Force one coherent MyQuick pair at /usr/local/bin -- the pair Provision
# hard-codes and the shell tools resolve first -- and reap whichever build
# lost. Two layouts drift apart on a real box and neither used to be
# cleaned: a packaged install leaves the older source binaries in place,
# and a source build leaves the older packaged ones in /usr/bin, where
# they capture every bare-name caller. A split pair is not a cosmetic
# leftover: mydumper and myloader from different releases disagree about
# the import options BOA passes, which is how imports broke on a
# reporter's box. Idempotent; runs on every pass.
_myquick_reconcile() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _myquick_reconcile"
  fi
  local _mdVrn _mlVrn
  ### A dangling symlink still answers -L but not -e, and reads as
  ### "installed" to the -x tests all over the tree. Drop both first so
  ### everything below sees the truth.
  if [ -L "/usr/local/bin/mydumper" ] && [ ! -e "/usr/local/bin/mydumper" ]; then
    rm -f /usr/local/bin/mydumper
  fi
  if [ -L "/usr/local/bin/myloader" ] && [ ! -e "/usr/local/bin/myloader" ]; then
    rm -f /usr/local/bin/myloader
  fi
  if [ "${_MYQUICK_SRC_INSTALL_REQUIRED}" = "NO" ]; then
    ### Packaged build owns the box. A real binary left at the canonical
    ### path by an earlier source build outranks the package for every
    ### caller, so put the symlink back and drop the stale companion.
    if [ -x "/usr/bin/mydumper" ]; then
      if [ ! -L "/usr/local/bin/mydumper" ]; then
        rm -f /usr/local/bin/mydumper
        ln -sfn /usr/bin/mydumper /usr/local/bin/mydumper
      fi
      rm -f /usr/local/bin/mydumper.bin
    fi
  fi
  if [ "${_MYQUICK_SRC_INSTALL_REQUIRED}" != "NO" ]; then
    ### Source build owns the box. The packaged binaries are what an
    ### earlier deb install left behind. Remove them ONLY once the source
    ### pair is proven to exist and run, so a failed build can never
    ### leave the box with no MyQuick at all.
    if [ -x "/usr/local/bin/mydumper" ] \
      && [ ! -L "/usr/local/bin/mydumper" ] \
      && [ -x "/usr/local/bin/myloader" ] \
      && /usr/local/bin/mydumper -V &> /dev/null; then
      if dpkg -l mydumper 2> /dev/null | grep -q "^ii"; then
        _msg "INFO: Removing the packaged MyQuick left beside the source build"
        _mrun "dpkg --purge mydumper"
      fi
      rm -f /usr/bin/mydumper
      rm -f /usr/bin/myloader
    fi
  fi
  _myquick_myloader_wrapper
  ### Only now is the source companion safe to reap: the wrapper falls
  ### back to it when the pinned target is gone, so it must survive
  ### until the wrapper has run and left a plain symlink behind, which
  ### it only does when no translation is needed at all.
  if [ -L "/usr/local/bin/myloader" ]; then
    rm -f /usr/local/bin/myloader.bin
  fi
  ### Post-condition on the pair the callers actually run. After the
  ### reconcile both paths derive from one build, so a surviving
  ### mismatch means something outside BOA put a binary here -- say so
  ### now rather than let a nightly dump or a migration find out.
  if [ -x "/usr/local/bin/mydumper" ] \
    && [ -x "/usr/local/bin/myloader" ]; then
    _mdVrn=$(/usr/local/bin/mydumper -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+(-[0-9]+)?' | head -1)
    _mlVrn=$(/usr/local/bin/myloader -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+(-[0-9]+)?' | head -1)
    if [ ! -z "${_mdVrn}" ] \
      && [ ! -z "${_mlVrn}" ] \
      && [ "${_mdVrn}" != "${_mlVrn}" ]; then
      _msg "NOTE: MyQuick pair mismatch: mydumper ${_mdVrn} vs myloader ${_mlVrn}"
    fi
  fi
}

_install_myquick_src() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _install_myquick_src"
  fi
  if [ "${_MYQUICK_INSTALL_REQUIRED}" = "YES" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Building MyQuick ${_MYQUICK_VRN_ONE} from sources..."
    fi
    _apt_clean_update
    for _PKG in cmake libssl-dev; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
    if [ "${_DB_SERVER}" = "Percona" ]; then
      if [ "${_DB_SERIES}" = "5.7" ]; then
        for _PKG in libperconaserverclient20 libperconaserverclient20-dev; do
          if ! _pkg_installed "${_PKG}"; then
            _mrun "${_INSTAPP} ${_PKG}"
          fi
        done
      elif [ "${_DB_SERIES}" = "8.0" ]; then
        for _PKG in libperconaserverclient21 libperconaserverclient21-dev; do
          if ! _pkg_installed "${_PKG}"; then
            _mrun "${_INSTAPP} ${_PKG}"
          fi
        done
      else
        for _PKG in libperconaserverclient24 libperconaserverclient24-dev percona-telemetry-agent; do
          if ! _pkg_installed "${_PKG}"; then
            _mrun "${_INSTAPP} ${_PKG}"
          fi
        done
      fi
    fi
    ldconfig 2> /dev/null
    ### A symlink left at either canonical path by an earlier packaged
    ### install is a live write-through into /usr/bin for `make install`.
    ### Drop them first; the build recreates real files there.
    if [ -L "/usr/local/bin/mydumper" ]; then
      rm -f /usr/local/bin/mydumper
    fi
    if [ -L "/usr/local/bin/myloader" ]; then
      rm -f /usr/local/bin/myloader
    fi
    cd /var/opt
    rm -rf mydumper*
    _get_dev_src "mydumper-${_MYQUICK_VRN_ONE}.tar.gz"
    cd /var/opt/mydumper-${_MYQUICK_VRN_ONE}
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      export LD_LIBRARY_PATH=/usr/lib/x86_64-linux-gnu:$LD_LIBRARY_PATH
      export LD_LIBRARY_PATH=/usr/local/lib:$LD_LIBRARY_PATH
      LD_LIBRARY_PATH=/usr/local/lib:/usr/lib/x86_64-linux-gnu \
        cmake \
        -DWITH_SSL=ON \
        -DBUILD_DOCS=ON \
        -DCMAKE_C_FLAGS=-Wno-error=unused-function .
      _mrun "make"
      _mrun "make install"
    else
      export LD_LIBRARY_PATH=/usr/lib/x86_64-linux-gnu:$LD_LIBRARY_PATH &> /dev/null
      export LD_LIBRARY_PATH=/usr/local/lib:$LD_LIBRARY_PATH &> /dev/null
      LD_LIBRARY_PATH=/usr/local/lib:/usr/lib/x86_64-linux-gnu \
        cmake \
        -DWITH_SSL=ON \
        -DBUILD_DOCS=ON \
        -DCMAKE_C_FLAGS=-Wno-error=unused-function . &> /dev/null
      _mrun "make --quiet"
      _mrun "make --quiet install"
    fi
    ldconfig 2> /dev/null
    _myquick_myloader_wrapper
  fi
}

_install_myquick_deb() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _install_myquick_deb"
  fi
  if [ "${_MYQUICK_SRC_INSTALL_REQUIRED}" = "NO" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Installing MyQuick ${_USE_MYQUICK} from ${_USE_CODE} packages"
    fi
    cd /var/opt
    rm -rf mydumper_*
    _get_dev_arch "mydumper_${_USE_MYQUICK}.${_USE_CODE}_amd64.deb.gz"
    if [ -e "/var/opt/mydumper_${_USE_MYQUICK}.${_USE_CODE}_amd64.deb" ]; then
      _mrun "dpkg -i mydumper_${_USE_MYQUICK}.${_USE_CODE}_amd64.deb"
    fi
    if [ -x "/usr/bin/mydumper" ]; then
      [ -e "/usr/local/bin/mydumper" ] && rm -f /usr/local/bin/mydumper
      ln -sfn /usr/bin/mydumper /usr/local/bin/mydumper
      _myquick_myloader_wrapper
    fi
  else
    _MYQUICK_INSTALL_REQUIRED=YES
    _install_myquick_src
  fi
}

_myquick_install_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _myquick_install_upgrade"
  fi
  _MYQUICK_SRC_INSTALL_REQUIRED=NO
  if [ "${_SQL_OS_CODE}" = "trixie" ]; then
    _USE_CODE=trixie
  elif [ "${_SQL_OS_CODE}" = "bookworm" ]; then
    _USE_CODE=bookworm
  elif [ "${_SQL_OS_CODE}" = "bullseye" ]; then
    _USE_CODE=bullseye
  elif [ "${_SQL_OS_CODE}" = "buster" ]; then
    _USE_CODE=buster
  else
    _MYQUICK_SRC_INSTALL_REQUIRED=YES
  fi
  if [ "${_USE_CODE}" = "buster" ]; then
    _USE_MYQUICK="${_MYQUICK_VRN_ONE}"
  else
    _USE_MYQUICK="${_MYQUICK_VRN_TWO}"
  fi
  # The source build is an internal fallback for codenames with no packaged
  # build, never an operator switch: it is pinned to _MYQUICK_VRN_ONE, so
  # forcing it on a supported codename held mydumper a version line back
  # while myloader came from elsewhere, and imports failed on the option
  # both binaries no longer agreed about. _INSTALL_MYQUICK_SRC and
  # /root/.install.myquick.src.info are retired and ignored; a stale key or
  # marker is inert, and the cnf key is dropped by _barracuda_cnf_cleanup.
  _check_mysql_version
  _isMyQuick="$(which mydumper)"
  if [ ! -x "${_isMyQuick}" ] \
    || [ -z "${_isMyQuick}" ]; then
    if [ "${_MYQUICK_SRC_INSTALL_REQUIRED}" = "NO" ]; then
      _install_myquick_deb
    else
      ### The build body is gated on _MYQUICK_INSTALL_REQUIRED, which
      ### nothing sets on an install pass, so this arm used to reach the
      ### source path and do nothing at all -- a fresh install on a
      ### codename with no packaged build ended with no MyQuick until
      ### the first upgrade pass. Ask for the build we are here to do.
      _MYQUICK_INSTALL_REQUIRED=YES
      _install_myquick_src
    fi
  fi
  if [ "${_STATUS}" = "UPGRADE" ]; then
    _MYQUICK_INSTALL_REQUIRED=NO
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
    if [ -x "${_isMyQuick}" ]; then
      if [ "${_MYQUICK_SRC_INSTALL_REQUIRED}" = "NO" ]; then
        if [ "${_MYQUICK_ITD}" != "${_USE_MYQUICK}" ]; then
          _MYQUICK_INSTALL_REQUIRED=YES
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: Installed MyQuick version ${_MYQUICK_ITD}, deb upgrade required"
          fi
          _install_myquick_deb
        fi
      else
        if [ "${_MYQUICK_ITD}" != "${_MYQUICK_VRN_ONE}" ]; then
          _MYQUICK_INSTALL_REQUIRED=YES
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: Installed MyQuick version ${_MYQUICK_ITD}, src upgrade required"
          fi
          _install_myquick_src
        fi
      fi
    fi
    _isMyQuick="$(which mydumper)"
    if [ ! -e "${_isMyQuick}" ]; then
      _MYQUICK_INSTALL_REQUIRED=YES
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: MyQuick not installed yet"
      fi
      _install_myquick_deb
    fi
  fi
  ### Heal on every pass: boxes on a still-pinned version never re-enter
  ### the install paths, yet their callers ship newer flags than the
  ### installed binary understands, and a box that switched build kinds
  ### at some point still carries the other one's leftovers. The
  ### reconcile owns the wrapper call, so it always runs against a
  ### layout that has already been made coherent.
  _myquick_reconcile
}

### Per-box root cron lines in /var/xdrago/cron/custom.txt are appended to
### the root crontab as written. A line that hands a directory of an account
### to <acct>[.ftp]:users puts it back into the box-wide group on every run
### once the account carries its per-instance group, and every other
### account's identities can then read what the line copies there.
### One narrow shape is rewritten to the account's own group, read at run
### time -- $(id -gn <acct>) is the per-instance group once the account is
### converted and 'users' before, so an unconverted box runs what it ran:
### chown (or /bin/chown, /usr/bin/chown) in command position -- right after
### a five-field schedule or an @keyword, or after ; && || | or a paren --
### options before and after the owner, <acct>[.ftp]:users for an account
### that exists on this box, one or more operands that are all
### /data/disk/<acct> or below it, then only redirections before the end of
### the command. A line with a comment, a quote, a backtick, a backslash, a
### crontab % or a '..' path segment, and every other form, is left as
### written; whatever still hands an account's tree to users afterwards is
### named in a NOTE, also when the file could not be updated. The previous
### file goes to the dragon config store first; a step that fails leaves the
### file as it was.
_custom_cron_account_group() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _custom_cron_account_group"
  fi
  local _cus="/var/xdrago/cron/custom.txt"
  local _tmp=""
  local _dir=""
  local _a=""
  local _accts=""
  local _n=0
  local _left=""
  local _upd=YES
  [ -f "${_cus}" ] && [ ! -L "${_cus}" ] || return 0
  for _dir in /data/disk/*; do
    _a="${_dir##*/}"
    [[ "${_a}" =~ ^[a-z0-9][a-z0-9-]*$ ]] || continue
    [ -d "${_dir}" ] && [ ! -L "${_dir}" ] || continue
    [ -e "/root/.${_a}.octopus.cnf" ] || continue
    getent passwd "${_a}" > /dev/null 2>&1 || continue
    _accts="${_accts} ${_a}"
  done
  [ -n "${_accts}" ] || return 0
  if ! _tmp=$(mktemp "${_cus}.XXXXXX"); then
    _msg "NOTE: ${_cus} could not be copied for the account group check; left as written"
    _upd=NO
  elif ! _ACCTS="${_accts}" perl -pe '
    BEGIN {
      our $A = join("|", map { quotemeta } grep { /^[a-z0-9][a-z0-9-]*$/ } split(" ", $ENV{_ACCTS} // ""));
    }
    our $A;
    if ($A ne "" && !/(?:^|[\s;&|()<>])#/ && !/["\x27`\\%]/ && !m{/\.\.(?:[/\s;&|<>)]|$)}) {
      s{
        ((?:^[-0-9*,/]+\s+(?:\S+\s+){4}|^\@[a-z]+\s+|(?<![<>])[;&|(]\s*))
        ((?:(?:/usr)?/s?bin/)?chown(?:\s+-[a-zA-Z]+|\s+--[a-z][-a-z]*)*\s+)
        ($A)(\.ftp)?:users
        ((?:\s+-[a-zA-Z]+|\s+--[a-z][-a-z]*)*
         (?:\s+/data/disk/\3(?:/[-\w./]*)?)+
         (?:\s+\d*>>?\s*[^\s;&|<>]+|\s+\d*>&\d+|\s+&>>?\s*[^\s;&|<>]+)*
         \s*)
        (?=;|&&|\|\|?|$)
      }{$1$2$3$4:\$(id -gn $3)$5}gx;
    }
  ' "${_cus}" > "${_tmp}"; then
    rm -f "${_tmp}"
    _msg "NOTE: ${_cus}: the account group check failed; left as written"
    _upd=NO
  elif cmp -s "${_cus}" "${_tmp}"; then
    rm -f "${_tmp}"
  else
    _n=$(diff "${_cus}" "${_tmp}" | grep -c '^>')
    _backup_to_dragon "${_cus}"
    if [ -z "${_DRAGON_RUN_DIR}" ] \
      || ! cmp -s "${_cus}" "${_DRAGON_RUN_DIR}/custom.txt" \
      || ! chmod --reference="${_cus}" "${_tmp}" \
      || ! chown --reference="${_cus}" "${_tmp}" \
      || ! mv -f "${_tmp}" "${_cus}"; then
      rm -f "${_tmp}"
      _msg "NOTE: ${_cus}: ${_n} line(s) hand an account's directory to the box-wide group users, but the file could not be updated; left as written"
    else
      _msg "NOTE: ${_cus}: ${_n} line(s) handed an account's directory to the box-wide group users; they now take the account's own group, \$(id -gn <account>) (previous copy: ${_DRAGON_RUN_DIR}/custom.txt)"
    fi
  fi
  # What still hands an account's tree to users is named, never silent: a
  # form not rewritten above, or every such line when the update failed.
  # Deliberately broad -- a harmless line named is fine, a live one missed
  # is not: any line that is not a comment, names an account as a word
  # (its path, ~acct, its shell home, a loop list), and carries a chown word
  # with a users group (or chgrp with users); quoting characters are removed
  # first and nothing is cut at a '#'. It reads the text an operator writes:
  # a name that only a variable or an escape sequence produces is not seen.
  _left=$(_ACCTS="${_accts}" perl -ne '
    BEGIN {
      our $A = join("|", map { quotemeta } grep { /^[a-z0-9][a-z0-9-]*$/ } split(" ", $ENV{_ACCTS} // ""));
    }
    our $A;
    next if $A eq "" || /^\s*#/;
    my $l = $_;
    $l =~ s/\$(?=["\x27])//g;
    $l =~ tr/"\x27`\\//d;
    next unless $l =~ /(?<![-\w.])(?:$A)(?![-\w])/;
    print "$. " if ($l =~ /\bchown\b/ && $l =~ /[.:](?:users|100)(?![-\w])/)
      || ($l =~ /\bchgrp\b/ && $l =~ /(?<![-\w.])(?:users|100)(?![-\w])/);
  ' "${_cus}" 2> /dev/null)
  if [ -n "${_left}" ]; then
    _msg "NOTE: ${_cus}: line(s) ${_left% } still hand an account's directory to the box-wide group users; write the group as \$(id -gn <account>)"
  fi
  # An account that holds its own web group (wg-<account>) has its web paths
  # there, and www-data stops reaching them once its identities leave it:
  # the same reading, for such accounts only, of a chown or chgrp to www-data.
  local _wgAccts=""
  for _a in ${_accts}; do
    case "$(_web_group_state "${_a}" | cut -d' ' -f1)" in
      converted|phaseb) _wgAccts="${_wgAccts} ${_a}" ;;
    esac
  done
  [ -n "${_wgAccts}" ] || return 0
  _left=$(_ACCTS="${_wgAccts}" perl -ne '
    BEGIN {
      our $A = join("|", map { quotemeta } grep { /^[a-z0-9][a-z0-9-]*$/ } split(" ", $ENV{_ACCTS} // ""));
    }
    our $A;
    next if $A eq "" || /^\s*#/;
    my $l = $_;
    $l =~ s/\$(?=["\x27])//g;
    $l =~ tr/"\x27`\\//d;
    next unless $l =~ /(?<![-\w.])(?:$A)(?![-\w])/;
    print "$. " if ($l =~ /\bchown\b/ && $l =~ /[.:](?:www-data|33)(?![-\w])/)
      || ($l =~ /\bchgrp\b/ && $l =~ /(?<![-\w.])(?:www-data|33)(?![-\w])/);
  ' "${_cus}" 2> /dev/null)
  if [ -n "${_left}" ]; then
    _msg "NOTE: ${_cus}: line(s) ${_left% } hand the web paths of an account that has its own web group to www-data; write the group as wg-<account>"
  fi
}

_xdrago_install_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _xdrago_install_upgrade"
  fi
  cd /var
  if [ -d "/var/xdrago/conf" ] \
    && [ -e "/var/aegir/.drush/hm.alias.drushrc.php" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Upgrading a few more tools..."
    fi
    mv -f /var/xdrago-pre* ${_vBs}/dragon/x/ &> /dev/null
    rm -rf ${_pthLog}/init.d-pre*
    rm -rf ${_vBs}/dragon/z/init.d-pre-*
    rm -f ${_pthLog}/cron-root-pre*
    cp -af /var/xdrago \
      ${_vBs}/dragon/x/xdrago-pre-${_xSrl}-${_X_VERSION}-${_NOW} &> /dev/null
    rm -f ${_pthLog}/VISITOR_ABUSE_ONE.log
    rm -f ${_pthLog}/blackIP.log
    rm -f /var/xdrago/{enableStatus,graceful,move_sql,run_all,second,Minute}
    rm -f /var/xdrago/{firewall.sh,stop-mysql-innodb.sh,firewall_restarter}
    rm -f /var/xdrago/{FireStart,memcache,redis} /var/xdrago/monitor/check/redis.sh
    cp -af /var/spool/cron/crontabs/root \
      ${_vBs}/dragon/z/cron-root-pre-${_xSrl}-${_X_VERSION}-${_NOW} &> /dev/null
    if [ "${_CUSTOM_CONFIG_LSHELL}" = "YES" ] \
      && [ -e "/var/xdrago/conf/lshell.conf" ]; then
      cp -af /var/xdrago/conf/lshell.conf ${_vBs}/custom_lshell.conf
    fi
    ### A runner a migration tool parked as /var/xdrago/.<name>.off stays
    ### parked while its park marker lives (xoct/xcopy pre-mig until
    ### post-mig, the xmass cutover until its unpark; 24 hours at most), the
    ### same rule the tools refresh follows: recreating the live name here
    ### would run the queue and create's armed upgrade in the middle of the
    ### move.
    local _sysItm _sysNme _sysPrk=""
    local -a _sysSrc=()
    for _sysItm in "${_bldPth}"/aegir/tools/system/*; do
      _sysNme="${_sysItm##*/}"
      case "${_sysNme}" in
        runner.sh|owl.sh|usage.sh|graceful.sh|manage_ltd_users.sh)
          if [ -e "/run/boa_migration_park.pid" ] \
            && [ ! -e "/var/xdrago/${_sysNme}" ] \
            && [ -e "/var/xdrago/.${_sysNme}.off" ]; then
            _sysPrk="${_sysPrk} ${_sysNme}"
            continue
          fi
          ;;
      esac
      _sysSrc+=("${_sysItm}")
    done
    if [ -n "${_sysPrk}" ]; then
      _msg "INFO: Migration park kept, not redeployed:${_sysPrk}"
    fi
    cp -af "${_sysSrc[@]}" /var/xdrago/ &> /dev/null
    ### The tree deploy above reverts fetch-delivered tools to the release
    ### tar's vintage, while their fNN ctrl markers survive and block the
    ### re-fetch -- so a box upgrading between a mid-cycle tool wave and
    ### the next release cut silently loses the wave (bitten live: an
    ### upgrade put a pre-wave second.sh back on a standby while its
    ### marker still claimed the wave's serial). Invalidate them all: the
    ### next tools refresh re-fetches every current serial within minutes.
    ### Scoped to FETCH markers, the same way the launcher's once-per-release
    ### sweep is: the one-shot fleet-switch stamp shares this name shape but
    ### is not a fetch marker, and wiping it re-runs its flag normalisation
    ### on every pass, silently reverting an operator's own toggles.
    find ${_pthLog} -maxdepth 1 -name "*.ctrl.*.pid" \
      ! -name "ghost-family-yes.ctrl.*" \
      ! -name "hostmaster-drushrc-0400.ctrl.*" \
      ! -name "hosting.cron.ctrl.*" -delete 2>/dev/null
    ### The holds a refused install leaves (<name>.mvfail.*.pid, BOA.sh.txt)
    ### go too: kept, they held the tar's copy of a tool unpinned within the
    ### hour until they lapsed.
    find ${_pthLog} -maxdepth 1 -name "*.mvfail.*.pid" -delete 2>/dev/null
    if [ "${_CUSTOM_CONFIG_LSHELL}" = "YES" ] \
      && [ -e "${_vBs}/custom_lshell.conf" ]; then
      cp -af ${_vBs}/custom_lshell.conf /var/xdrago/conf/lshell.conf
    fi
    if [ -z "${_THISHTIP}" ]; then
      _LOC_DOM="${_THISHOST}"
      _find_correct_ip
      _THISHTIP="${_LOC_IP}"
    fi
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ]; then
      if [ ! -e "/etc/init.d/ssh" ]; then
        _NGINX_DOS_LIMIT=8888
      else
        if [ -z "${_NGINX_DOS_LIMIT}" ] \
          || [ "${_NGINX_DOS_LIMIT}" = "199" ] \
          || [ "${_NGINX_DOS_LIMIT}" = "299" ]; then
          _NGINX_DOS_LIMIT=399
        fi
      fi
    fi
    sed -i "s/^_NGINX_DOS_LIMIT=.*/_NGINX_DOS_LIMIT=${_NGINX_DOS_LIMIT}/g"  ${_barCnf}
    mv -f /etc/cron.daily/mlocate ${_vBs}/ &> /dev/null
    cp -af /var/xdrago/cron/crontabs/root /var/spool/cron/crontabs/ &> /dev/null
    if [ -e "/var/xdrago/cron/custom.txt" ]; then
      _custom_cron_account_group
      cat /var/xdrago/cron/custom.txt >> /var/spool/cron/crontabs/root
    fi
    chown root:crontab /var/spool/cron/crontabs/root
    chmod 600 /var/spool/cron/crontabs/root
    ### The template's 01:15 database backup moves to this box's own minute
    ### (heavyslots), so the boxes sharing one host do not dump together; the
    ### tools pass re-applies it too, and fetches the tool on a new box.
    [ -e "/opt/local/bin/heavyslots" ] \
      && bash /opt/local/bin/heavyslots apply --quiet &> /dev/null
    ### Weekly rotation for BOA monitor incident logs so emailed reports stay
    ### recent and the files stay bounded (the monitors mail only the last 200).
    cp -af ${_bldPth}/aegir/conf/var/logrotate.d.boa.conf /etc/logrotate.d/boa &> /dev/null
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ]; then
      _ROTATE_TEST=$(grep "rotate 9999" /etc/logrotate.d/nginx 2>&1)
      if [[ ! "${_ROTATE_TEST}" =~ "rotate 9999" ]]; then
        sed -i "s/rotate 52/rotate 365/g" /etc/logrotate.d/nginx &> /dev/null
        sed -i "s/rotate 74/rotate 365/g" /etc/logrotate.d/nginx &> /dev/null
        sed -i "s/rotate 14/rotate 365/g" /etc/logrotate.d/nginx &> /dev/null
      fi
    fi
    ### The .debug/.default-guarded, marker-gated long-query TTL retune that
    ### used to sit here was retired with its guard (the guard's whole body
    ### WAS the retune on this path): the cnf SQL TTL key exists on every box
    ### by construction and the monitor sources it before the sed'd fallback
    ### could fire, so the retune never had an observable effect. The daily
    ### churn it caused is gone too: the sed'd copy always differed from the
    ### mirror, so the serial-gated fetch re-downloaded the monitor within a
    ### day of every pass.
  fi
  if [ "${_STATUS}" = "INIT" ]; then
    mkdir -p ./xdrago
    cp -af ${_bldPth}/aegir/tools/system/* ./xdrago/ &> /dev/null
    cp -af /var/xdrago/cron/crontabs/root /var/spool/cron/crontabs/ &> /dev/null
    chown root:crontab /var/spool/cron/crontabs/root
    chmod 600 /var/spool/cron/crontabs/root
    [ -e "/opt/local/bin/heavyslots" ] \
      && bash /opt/local/bin/heavyslots apply --quiet &> /dev/null
    ### Weekly rotation for BOA monitor incident logs (see the upgrade path above).
    cp -af ${_bldPth}/aegir/conf/var/logrotate.d.boa.conf /etc/logrotate.d/boa &> /dev/null
    if [ -z "${_THISHTIP}" ]; then
      _LOC_DOM="${_THISHOST}"
      _find_correct_ip
      _THISHTIP="${_LOC_IP}"
    fi
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ]; then
      if [ ! -e "/etc/init.d/ssh" ]; then
        _NGINX_DOS_LIMIT=8888
      else
        if [ -z "${_NGINX_DOS_LIMIT}" ] \
          || [ "${_NGINX_DOS_LIMIT}" = "199" ] \
          || [ "${_NGINX_DOS_LIMIT}" = "299" ]; then
          _NGINX_DOS_LIMIT=399
        fi
      fi
    fi
    sed -i "s/^_NGINX_DOS_LIMIT=.*/_NGINX_DOS_LIMIT=${_NGINX_DOS_LIMIT}/g"  ${_barCnf}
    mv -f /etc/cron.daily/mlocate ${_vBs}/ &> /dev/null
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ]; then
      if [ -e "/root/.debug.cnf" ] && [ ! -e "/root/.default.cnf" ]; then
        _DO_NOTHING=YES
      else
        ### The marker-gated long-query TTL retune that used to sit here was
        ### retired: the cnf SQL TTL key exists on every box by construction
        ### and the monitor sources it before the sed'd fallback could fire,
        ### so the retune never had an observable effect.
        _ROTATE_TEST=$(grep "rotate 9999" /etc/logrotate.d/nginx 2>&1)
        if [[ ! "${_ROTATE_TEST}" =~ "rotate 9999" ]]; then
          sed -i "s/rotate 52/rotate 365/g" /etc/logrotate.d/nginx &> /dev/null
          sed -i "s/rotate 74/rotate 365/g" /etc/logrotate.d/nginx &> /dev/null
          sed -i "s/rotate 14/rotate 365/g" /etc/logrotate.d/nginx &> /dev/null
        fi
      fi
    fi
  fi
  # The task dispatchers come back from the copy this pass set aside, each
  # only when it is root's alone: runner.sh never runs any other, and one
  # left behind is named in dispatcher.incident.log (the account's next
  # Octopus pass writes a new one).
  if [ -d "/var/xdrago-pre-${_xSrl}-${_X_VERSION}-${_NOW}" ]; then
    local _rxF
    for _rxF in /var/xdrago-pre-${_xSrl}-${_X_VERSION}-${_NOW}/run-*; do
      [ -e "${_rxF}" ] || [ -L "${_rxF}" ] || continue
      if _dispatcher_trusted "${_rxF}"; then
        cp -af "${_rxF}" /var/xdrago/ &> /dev/null
      elif [ -d "/var/log/boa" ]; then
        echo "$(date) not copied back: ${_rxF} ($(stat -c 'owner %U (uid %u), %h links, mode %a' -- "${_rxF}" 2> /dev/null)): not root's alone" \
          >> /var/log/boa/dispatcher.incident.log
      fi
    done
  fi
  chmod -R 700 /var/xdrago/monitor/check &> /dev/null
  chmod 700 /var/xdrago/* &> /dev/null
  chmod 700 /var/xdrago &> /dev/null
}

_set_drupal_patches_paths() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _pam_many_check_fix"
  fi
  #
  _tenCorePatchFname="drupal-ten-aegir-core-01.patch"
  _tenCorePatchPath="/data/conf/patches/${_tenCorePatchFname}"
  #
  _tenConsolePatchFname="drupal-ten-aegir-console-02.patch"
  _tenConsolePatchPath="/data/conf/patches/${_tenConsolePatchFname}"
  #
  _elevenCorePatchFname="drupal-eleven-aegir-core-01.patch"
  _elevenCorePatchPath="/data/conf/patches/${_elevenCorePatchFname}"
  #
  _elevenConsolePatchFname="drupal-eleven-aegir-console-02.patch"
  _elevenConsolePatchPath="/data/conf/patches/${_elevenConsolePatchFname}"
  #
  _elevenValidatorPatchFname="drupal-eleven-aegir-validator-03.patch"
  _elevenValidatorPatchPath="/data/conf/patches/${_elevenValidatorPatchFname}"
  #
}

_update_patches_drupal_ten() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _update_patches_drupal_ten"
  fi
  # put inside the real /data/conf/patches (_sys_conf_cp_here), at the names
  # ${_tenCorePatchPath} and ${_tenConsolePatchPath} give
  _acct_in_real_dir /data/conf/patches _sys_conf_cp_here \
    "${_bldPth}/aegir/patches/${_tenCorePatchFname}" "${_tenCorePatchFname}"
  _acct_in_real_dir /data/conf/patches _sys_conf_cp_here \
    "${_bldPth}/aegir/patches/${_tenConsolePatchFname}" "${_tenConsolePatchFname}"
}

_update_patches_drupal_eleven() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _update_patches_drupal_eleven"
  fi
  # put inside the real /data/conf/patches (_sys_conf_cp_here), at the names
  # the ${_eleven*PatchPath} variables give
  _acct_in_real_dir /data/conf/patches _sys_conf_cp_here \
    "${_bldPth}/aegir/patches/${_elevenCorePatchFname}" "${_elevenCorePatchFname}"
  _acct_in_real_dir /data/conf/patches _sys_conf_cp_here \
    "${_bldPth}/aegir/patches/${_elevenConsolePatchFname}" "${_elevenConsolePatchFname}"
  _acct_in_real_dir /data/conf/patches _sys_conf_cp_here \
    "${_bldPth}/aegir/patches/${_elevenValidatorPatchFname}" "${_elevenValidatorPatchFname}"
}

_if_drupal_patches_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_drupal_patches_update"
  fi
  if [ -e "/var/xdrago" ]; then
    # -D skip: a FIFO or a device put at a name is never opened (the grep
    # would wait on it); the files are written and removed only inside the
    # real patches/, never through a link put there or at patches itself
    _BROKEN_UPDATE_TEST_A=$(grep -D skip "Under Construction" /data/conf/patches/* 2>&1)
    _BROKEN_UPDATE_TEST_B=$(grep -D skip "404 Not Found" /data/conf/patches/* 2>&1)
    if [ ! -z "${_BROKEN_UPDATE_TEST_A}" ] \
      || [ ! -z "${_BROKEN_UPDATE_TEST_B}" ] \
      || [ ! -e "/data/conf/patches/ctrl.f96.${_tRee}.${_xSrl}.pid" ]; then
      mkdir -p /data/conf/patches
      _acct_in_real_dir /data/conf/patches _sys_conf_rm_all_here
      _set_drupal_patches_paths
      _update_patches_drupal_ten
      _update_patches_drupal_eleven
      _acct_in_real_dir /data/conf/patches \
        _sys_conf_touch_here "ctrl.f96.${_tRee}.${_xSrl}.pid"
    fi
  fi
}

_pam_umask_check_fix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _pam_umask_check_fix"
  fi
  _PAM_UMASK_TEST=$(grep "pam_umask.so umask=0002" /etc/pam.d/login 2>&1)
  if [[ ! "${_PAM_UMASK_TEST}" =~ "pam_umask.so umask=0002" ]]; then
    mkdir -p /var/www/nginx-default
    sed -i "s/^UMASK.*//g" /etc/default/login &> /dev/null
    wait
    echo "UMASK=002" >> /etc/default/login
    sed -i "/^$/d" /etc/default/login &> /dev/null
    wait
    sed -i "s/^UMASK.*/UMASK 002/g" /etc/login.defs &> /dev/null
    wait
    sed -i "s/^umask.*022/umask 002/g" /etc/profile &> /dev/null
    wait
    sed -i "s/.*session.*optional.*pam_umask.*//g" /etc/pam.d/login &> /dev/null
    wait
    echo "session optional pam_umask.so umask=0002" >> /etc/pam.d/login
    wait
    echo "umask 002" >> /var/www/.profile
    chown www-data:www-data /var/www/.profile &> /dev/null
    chown www-data:www-data /var/www/nginx-default &> /dev/null
  fi
  _SFTP_UMASK_TEST=$(grep "sftp-server -u 0002" /etc/ssh/sshd_config 2>&1)
  if [[ ! "${_SFTP_UMASK_TEST}" =~ "sftp-server -u 0002" ]]; then
    _sshd_cnf_global "^Subsystem" \
      "Subsystem sftp /usr/lib/openssh/sftp-server -u 0002"
    sed -i "/^$/d" /etc/ssh/sshd_config
    _mrun "service ssh restart"
  fi
  # A system whose stock common-session files carry pam_umask with no argument
  # reads UMASK from these two files for every PAM session, where a login has
  # its own argument above: 002 there gives root 0002 under cron and sudo, so
  # what root makes in an account's tree comes out writable by that account.
  # It must find 022, not nothing: with no value the module leaves the umask
  # as it came, and a cron restarted from a job at 0002 hands that to every job.
  if grep -qsE "^session.*pam_umask\.so[[:space:]]*$" \
    /etc/pam.d/common-session /etc/pam.d/common-session-noninteractive; then
    if ! grep -qsx "UMASK=022" /etc/default/login; then
      sed -i "/^UMASK/d" /etc/default/login &> /dev/null
      echo "UMASK=022" >> /etc/default/login
    fi
    sed -i "s/^UMASK.*/UMASK 022/g" /etc/login.defs &> /dev/null
  fi
}

_pam_many_check_fix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _pam_many_check_fix"
  fi
  _PAM_FIX=NO
  _PAM_MAIL_LOGIN_TEST=$(grep "pam_mail" /etc/pam.d/login 2>&1)
  _PAM_MAIL_SSHD_TEST=$(grep "pam_mail" /etc/pam.d/sshd 2>&1)
  _PAM_MOTD_LOGIN_TEST=$(grep "pam_motd" /etc/pam.d/login 2>&1)
  _PAM_MOTD_SSHD_TEST=$(grep "pam_motd" /etc/pam.d/sshd 2>&1)
  if [[ "${_PAM_MAIL_LOGIN_TEST}" =~ "pam_mail" ]] \
    || [[ "${_PAM_MAIL_LOGIN_TEST}" =~ "pam_mail" ]]; then
    _PAM_FIX=YES
  fi
  if [[ "${_PAM_MOTD_LOGIN_TEST}" =~ "pam_motd" ]] \
    || [[ "${_PAM_MOTD_SSHD_TEST}" =~ "pam_motd" ]]; then
    _PAM_FIX=YES
  fi
  if [ "${_PAM_FIX}" = "YES" ]; then
    sed -i "s/.*session.*optional.*pam_mail.*//g" /etc/pam.d/login &> /dev/null
    wait
    sed -i "s/.*session.*optional.*pam_mail.*//g" /etc/pam.d/sshd &> /dev/null
    wait
    sed -i "s/.*session.*optional.*pam_motd.*//g" /etc/pam.d/login &> /dev/null
    wait
    sed -i "s/.*session.*optional.*pam_motd.*//g" /etc/pam.d/sshd &> /dev/null
  fi
}

_fix_node_in_lshell_access() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_node_in_lshell_access"
  fi
  if [ "${_STATUS}" = "UPGRADE" ] && [ -e "/etc/lshell.conf" ]; then
    _PrTestPhantom=$(grep "PHANTOM" /root/.*.octopus.cnf 2>&1)
    _PrTestCluster=$(grep "CLUSTER" /root/.*.octopus.cnf 2>&1)
    _PrTestUltra=$(grep "ULTRA" /root/.*.octopus.cnf 2>&1)
    _PrTestMonster=$(grep "MONSTER" /root/.*.octopus.cnf 2>&1)
    if [[ "${_PrTestPhantom}" =~ "PHANTOM" ]] \
      || [[ "${_PrTestCluster}" =~ "CLUSTER" ]] \
      || [[ "${_PrTestUltra}" =~ "ULTRA" ]] \
      || [[ "${_PrTestMonster}" =~ "MONSTER" ]] \
      || [ -e "/root/.allow.node.lshell.cnf" ]; then
      _ALLOW_NODE=YES
    else
      _ALLOW_NODE=NO
      sed -i \
        -e "s/, 'node', 'npm', 'npx',/,/gi" \
        -e "s/, 'scp',/,/gi" \
        /etc/lshell.conf /var/xdrago/conf/lshell.conf
    fi
  fi
}

_fix_php_in_lshell_access() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_in_lshell_access"
  fi
  if [ "${_STATUS}" = "UPGRADE" ] && [ -e "/etc/lshell.conf" ]; then
    _PrTestPhantom=$(grep "PHANTOM" /root/.*.octopus.cnf 2>&1)
    _PrTestCluster=$(grep "CLUSTER" /root/.*.octopus.cnf 2>&1)
    _PrTestUltra=$(grep "ULTRA" /root/.*.octopus.cnf 2>&1)
    _PrTestMonster=$(grep "MONSTER" /root/.*.octopus.cnf 2>&1)
    if [[ "${_PrTestPhantom}" =~ "PHANTOM" ]] \
      || [[ "${_PrTestCluster}" =~ "CLUSTER" ]] \
      || [[ "${_PrTestUltra}" =~ "ULTRA" ]] \
      || [[ "${_PrTestMonster}" =~ "MONSTER" ]] \
      || [ -e "/root/.allow.php.lshell.cnf" ]; then
      _ALLOW_PHP=YES
    else
      _ALLOW_PHP=NO
      sed -i \
        -e "s/, 'php.*':.*php',/,/gi" \
        -e "s/, '\/opt\/php.*',/,/gi" \
        /etc/lshell.conf /var/xdrago/conf/lshell.conf
    fi
  fi
}

# The per-instance group's Octopus INIT/upgrade arm lives in this release's
# libraries; instgrp (fetched, can land weeks earlier on a staged publish)
# lets no account take its FIRST conversion until this stamp says the arm is
# on the box. Written at the tail of every barracuda pass that runs this
# release (next to the barracuda log line), never by the fetched channel,
# under /etc/boa/control. instgrp copies one an earlier release wrote in
# /var/log/boa. Written there too while an instgrp from before the move can
# still be fetched beside this library (a fresh install whose mirrors
# disagree): nothing removes this stamp, so the copy never arms a box wrongly.
_instgrp_arm_stamp() {
  local _st
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _instgrp_arm_stamp"
    _debug_proc
  fi
  _st="${_X_VERSION:-unknown} ${_xSrl:-unknown} $(date +%Y-%m-%d)"
  if ! _boa_control_put instgrp-arm.ready.txt "${_st}"; then
    _msg "ALRT: /etc/boa/control/instgrp-arm.ready.txt cannot be written; without it instgrp holds every first conversion"
  fi
  mkdir -p /var/log/boa &> /dev/null
  echo "${_st}" > /var/log/boa/instgrp-arm.ready.txt
}

# The web group's arm (instgrp webconvert) takes no account's first
# conversion without this stamp. Written at the tail of every barracuda pass
# while _WEB_GROUP_ARM=YES, removed otherwise, so the setting alone arms and
# disarms the box; a conversion already under way resumes either way. It
# lives under /etc/boa/control; the disarm also removes the one an earlier
# release wrote in /var/log/boa, which an instgrp or a migration tool not yet
# replaced still reads. Tenant isolation is not switched on in this release:
# the setting arms only a box that carries the test marker, until a later
# release sets _tiReleased to YES. Kept local so no cnf line can set it.
_instgrp_web_arm_stamp() {
  local _tiReleased=NO
  local _tiTest="/root/.tenant-isolation-test.cnf"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _instgrp_web_arm_stamp"
    _debug_proc
  fi
  if [ "${_WEB_GROUP_ARM}" = "YES" ] \
    && { [ "${_tiReleased}" = "YES" ] || [ -e "${_tiTest}" ]; }; then
    if ! _boa_control_put instgrp-web-arm.ready.txt \
      "${_X_VERSION:-unknown} ${_xSrl:-unknown} $(date +%Y-%m-%d)"; then
      _msg "ALRT: /etc/boa/control/instgrp-web-arm.ready.txt cannot be written; without it no account takes its first web group conversion"
    fi
  else
    rm -f /etc/boa/control/instgrp-web-arm.ready.txt \
      /var/log/boa/instgrp-web-arm.ready.txt
    if [ "${_WEB_GROUP_ARM}" = "YES" ]; then
      _msg "NOTE: _WEB_GROUP_ARM=YES arms nothing in this release: tenant isolation is switched on by a later release"
    fi
  fi
}

# The master's arm: with _WEB_GROUP_MASTER=YES on a box this pass has just
# stamped armed, the master is converted to its own web group (wg-aegir) as
# the Octopus arm converts an account (phase A, then B with
# _WEB_GROUP_PHASE_B=YES; a pin, a NO and every refusal of the decision
# table kept). Runs after the master's task queue is released (instgrp
# holds and drains it itself) and before the pass drops its run lock,
# which instgrp takes as its own (--from-barracuda). A tool too old for the
# flag is only named. An ALRT here is what fails the pass in its report, so
# a busy box or a refusal instgrp explains is a NOTE.
_instgrp_web_master_arm() {
  local _wGrc _wGwhy
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _instgrp_web_master_arm"
    _debug_proc
  fi
  [ "${_WEB_GROUP_MASTER}" = "YES" ] || return 0
  [ -s /etc/boa/control/instgrp-web-arm.ready.txt ] || return 0
  if [ ! -e "/opt/local/bin/instgrp" ] \
    || ! grep -q -e "--from-barracuda)" /opt/local/bin/instgrp 2> /dev/null; then
    _msg "NOTE: _WEB_GROUP_MASTER=YES: this box's instgrp cannot convert the master from a barracuda pass yet; a pass after its update does"
    return 0
  fi
  bash /opt/local/bin/instgrp webconvert aegir --from-barracuda
  _wGrc=$?
  case "${_wGrc}" in
    0) ;;
    2) _msg "NOTE: instgrp webconvert aegir left web paths in www-data (see /var/log/boa/instgrp.log)" ;;
    4) _msg "NOTE: instgrp webconvert aegir skipped: another run or the limited-shell worker was busy, or the free journal cannot be read (see /var/log/boa/instgrp.log); the next pass tries again" ;;
    5) _msg "NOTE: instgrp webconvert aegir deferred (see /var/log/boa/instgrp.log)" ;;
    6) _msg "NOTE: instgrp webconvert aegir refused or deferred (a standby, a revert in progress, or the task queue busy), see /var/log/boa/instgrp.log" ;;
    *)
      case "${_wGrc}" in
        1) _wGwhy="failed" ;;
        3) _wGwhy="inconsistent" ;;
        *) _wGwhy="unexpected exit code" ;;
      esac
      _msg "ALRT: instgrp webconvert aegir returned ${_wGrc} (${_wGwhy}), see /var/log/boa/instgrp.log" ;;
  esac
  return 0
}

_lshell_install_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _lshell_install_upgrade"
  fi
  _PATH_LSHELL="/usr/local/bin/lshell"
  # 0.11.x needs Python 3.10+; a box whose python3 is older (chimaera 3.9,
  # beowulf 3.7) keeps 0.10 instead of failing the 0.11 build on every pass
  _LSHELL_LEGACY_VRN=0.10
  _pyMinor=$(python3 -c 'import sys; print(sys.version_info[1])' 2> /dev/null)
  if [ -n "${_pyMinor}" ] && [ "${_pyMinor}" -lt 10 ] 2> /dev/null; then
    _LSHELL_VRN="${_LSHELL_LEGACY_VRN}"
  fi
  _LSHELL_CHK_VRN="${_LSHELL_VRN}"
  _LSHELL_FORCE_REINSTALL=NO
  _isLshell="$(which lshell)"
  _LSHELL_ITD=$(${_isLshell} --version 2>&1 \
    | tr -d "\n" \
    | cut -d"-" -f2 \
    | awk '{ print $1}' 2>&1)
  if [ -z "${_isLshell}" ] \
    || [ -z "${_PATH_LSHELL}" ] \
    || [ "${_LSHELL_ITD}" != "${_LSHELL_CHK_VRN}" ] \
    || [[ "${_LSHELL_ITD}" =~ "Traceback" ]] \
    || [[ "${_LSHELL_ITD}" =~ "bad interpreter" ]] \
    || [[ "${_LSHELL_ITD}" =~ "ImportError" ]]; then
    _LSHELL_FORCE_REINSTALL=YES
  fi
  if [ "${_LSHELL_FORCE_REINSTALL}" = "YES" ] \
    || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
    if [ "${_STATUS}" = "UPGRADE" ]; then
      _msg "INFO: Upgrading Limited Shell to version ${_LSHELL_VRN}..."
      [ -f "/etc/lshell.conf" ] && cp -af /etc/lshell.conf /etc/lshell.conf-bak-${_NOW} &> /dev/null
    else
      _msg "INFO: Installing Limited Shell ${_LSHELL_VRN}..."
    fi
    _apt_clean_update
    # 0.11 needs pyparsing at runtime and setuptools>=61 to build; the Debian
    # packages satisfy both without a PyPI round-trip.
    for _PKG in python3-pip python3-setuptools python3-pyparsing; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
    if [ -x "/usr/bin/pip3" ]; then
      _usePip=/usr/bin/pip3
    elif [ -x "/usr/local/bin/pip3" ]; then
      _usePip=/usr/local/bin/pip3
    fi
    _PIP_TEST=$(${_usePip} --version 2>&1)
    # The minor of the interpreter pip runs on, read from pip's own version
    # line: every 3.11+ interpreter is PEP 668 managed, not only the three
    # that were once listed here. The agent arm in BOA.sh.txt asks the same way.
    _PIP_PY_MINOR=$(echo "${_PIP_TEST}" | sed -n 's/.*(python 3\.\([0-9][0-9]*\)).*/\1/p' | head -n 1)
    if [ -n "${_PIP_PY_MINOR}" ] && [ "${_PIP_PY_MINOR}" -ge 11 ] 2> /dev/null; then
      # PEP 668 (python 3.11+) refuses a system-wide pip upgrade without it, the
      # same way the lshell install line below already asks.
      _mrun "${_usePip} install --upgrade pip --break-system-packages --root-user-action ignore"
    else
      _mrun "${_usePip} install --upgrade pip"
    fi
    cd /var/opt
    rm -rf lshell*
    _get_dev_src "lshell-${_LSHELL_VRN}.tar.gz"
    for _Files in `find /var/opt/lshell-${_LSHELL_VRN} -type f`; do
      sed -i "s/kicked/logged/g" ${_Files} &> /dev/null
      wait
      sed -i "s/Kicked/Logged/g" ${_Files} &> /dev/null
      wait
    done
    # No pre-emptive removal of the installed package: pip replaces the
    # previous dist only after the new one has BUILT, so a failed fetch or
    # build leaves the old lshell in place instead of locking every shell
    # user out. Verify the result and say so when it did not land.
    cd /var/opt/lshell-${_LSHELL_VRN}
    _PIP_TEST=$(${_usePip} --version 2>&1)
    _PIP_PY_MINOR=$(echo "${_PIP_TEST}" | sed -n 's/.*(python 3\.\([0-9][0-9]*\)).*/\1/p' | head -n 1)
    if [ -n "${_PIP_PY_MINOR}" ] && [ "${_PIP_PY_MINOR}" -ge 11 ] 2> /dev/null; then
      _mrun "${_usePip} install . --break-system-packages --root-user-action ignore"
    else
      _mrun "${_usePip} install . "
    fi
    _LSHELL_NOW=$(${_PATH_LSHELL} --version 2>&1 | tr -d "\n" | cut -d"-" -f2 | awk '{ print $1}' 2>&1)
    if [ "${_LSHELL_NOW}" != "${_LSHELL_CHK_VRN}" ]; then
      _msg "OOPS: lshell ${_LSHELL_VRN} did not install (have: ${_LSHELL_NOW}); previous version kept"
    fi
    if [ "${_STATUS}" = "UPGRADE" ]; then
      [ -f "/etc/lshell.conf-bak-${_NOW}" ] && cp -af /etc/lshell.conf-bak-${_NOW} /etc/lshell.conf &> /dev/null
    else
      cp -af ${_bldPth}/aegir/tools/system/conf/lshell.conf /etc/lshell.conf
      echo "${_PATH_LSHELL}" >> /etc/shells
    fi
    rm -f /etc/logrotate.d/lshell
    addgroup --system lshellg &> /dev/null
    addgroup --system ltd-shell-more &> /dev/null
    mkdir -p /var/log/lsh
    chown :lshellg /var/log/lsh
    # 1770: tenants write their own log here; the sticky bit keeps one off another's
    chmod 1770 /var/log/lsh &> /dev/null
    touch ${_pthLog}/lshell-build-${_LSHELL_VRN}.log
    if [ -f "/var/xdrago/manage_ltd_users.sh" ]; then
      if [ "${_STATUS}" = "UPGRADE" ] \
        && [ "${_CUSTOM_CONFIG_LSHELL}" = "NO" ]; then
        cp -af ${_bldPth}/aegir/tools/system/conf/lshell.conf \
          /var/xdrago/conf/lshell.conf
      fi
      _mrun "_ACCT_RELOAD_HOLD=NO bash /var/xdrago/manage_ltd_users.sh"
      wait
    fi
    _fix_node_in_lshell_access
    # _fix_php_in_lshell_access
  fi
  if [ -f "/usr/local/bin/lshell" ]; then
    chown root:users /usr/local/bin/lshell
    chmod 750 /usr/local/bin/lshell
    if [ ! -L "/usr/bin/lshell" ]; then
      ln -sfn /usr/local/bin/lshell /usr/bin/lshell &> /dev/null
    fi
  fi
}

#
# Install Pure-FTPd /usr/local binaries from a prebuilt boa-pure-ftpd
# package (_USE_PREBUILT_PKGS). Replaces only the source fetch + compile
# inside _if_install_ftpd; certs, config, PAM and the restart tail run
# unchanged for both paths. No snapshot/restore needed: the caller has
# already removed the daemon binary on entry, no distro package owns the
# payload paths, and a failed attempt falls through to the untouched
# source-build branch -- the recovery envelope equals the source path's.
_install_ftpd_deb() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _install_ftpd_deb"
  fi
  _FTPD_DEB_INSTALLED=NO
  if [ -z "${_PURE_FTPD_VRN}" ]; then
    return 1
  fi
  if [ ! -x "/usr/local/ssl3/bin/openssl" ]; then
    # Published binaries link the BOA modern OpenSSL tree; without it the
    # deb would install a daemon that cannot start (unbound precedent).
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: No /usr/local/ssl3 tree; skipping prebuilt boa-pure-ftpd"
    fi
    return 1
  fi
  if ! _install_boa_deb "boa-pure-ftpd" "${_PURE_FTPD_VRN}"; then
    return 1
  fi
  _FTPD_DEB_ITD=$(/usr/local/sbin/pure-ftpd --help 2>&1 \
    | head -n 1 \
    | cut -d" " -f2 \
    | tr -d "v" \
    | awk '{ print $1}' 2>&1)
  if [ -x "/usr/local/sbin/pure-ftpd" ] \
    && [ -x "/usr/local/bin/pure-pw" ] \
    && [ "${_FTPD_DEB_ITD}" = "${_PURE_FTPD_VRN}" ]; then
    _FTPD_DEB_INSTALLED=YES
    _msg "INFO: Pure-FTPd ${_PURE_FTPD_VRN} installed from prebuilt package"
    return 0
  fi
  dpkg --purge "boa-pure-ftpd" &> /dev/null
  _msg "NOTE: Prebuilt boa-pure-ftpd failed health check; building from sources"
  return 1
}

_if_install_ftpd() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_ftpd"
  fi
  if [[ "${_XTRAS_LIST}" =~ "ALL" ]] \
    || [[ "${_XTRAS_LIST}" =~ "FTP" ]]; then
    if [ ! -e "/var/ftp" ]; then
      # _mrun's own bash -c would not have the helper
      _mrun_here _sys_user_add high useradd -r -d /var/ftp -s /sbin/nologin -m ftp
    fi
    ### Pure-FTPd takes its DH parameters from OpenSSL itself and reads no
    ### file for them. Its certificate is made again on every build and when
    ### it ends within 30 days.
    if [ ! -e "/etc/ssl/private/pure-ftpd.pem" ] \
      || [ ! -e "/usr/local/sbin/pure-ftpd" ] \
      || [ ! -e "${_pthLog}/pure-ftpd-build-${_PURE_FTPD_VRN}-${_xSrl}-${_X_VERSION}.log" ] \
      || ! openssl x509 -in /etc/ssl/private/pure-ftpd.pem -noout -checkend 2592000 &> /dev/null \
      || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
      sed -i "/^$/d" /etc/ld.so.conf.d/libc.conf &> /dev/null
      if [ ! -e "/usr/local/sbin/pure-config.pl" ]; then
        echo "/bin/false" >> /etc/shells
        echo "/bin/true" >> /etc/shells
      fi
      mkdir -p /etc/ssl/private/
      rm -f /usr/local/sbin/pure-ftpd
      _ftpCertHost="${_THISHOST:-$(uname -n)}"
      _selfsigned_cert_make /etc/ssl/private/pure-ftpd.pem /etc/ssl/private/pure-ftpd.pem \
        "/CN=${_ftpCertHost}" "DNS:${_ftpCertHost}" \
        || _msg "ALRT: The Pure-FTPd certificate could not be made, the old one stays"
      chmod 600 /etc/ssl/private/pure-ftpd.pem &> /dev/null
      # Prebuilt package path (_USE_PREBUILT_PKGS): replaces only the source
      # fetch + compile; the certs above and the config/PAM/restart tail
      # below run unchanged for both paths.
      _FTPD_DEB_INSTALLED=NO
      if [ "${_USE_PREBUILT_PKGS}" = "YES" ]; then
        _install_ftpd_deb
      fi
      if [ "${_FTPD_DEB_INSTALLED}" != "YES" ]; then
        _msg "INFO: Building Pure-FTPd server from sources..."
        cd /var/opt
        rm -rf pure-ftpd*
        _get_dev_src "pure-ftpd-${_PURE_FTPD_VRN}.tar.gz"
        cd pure-ftpd-${_PURE_FTPD_VRN}
        bash autogen.sh &> /dev/null
        _mrun "LIBS=\"-ldl -lpthread\" PKG_CONFIG_PATH=\"/usr/local/ssl3/lib64/pkgconfig\" ./configure \
          --oldincludedir=/usr/local/ssl3/include \
          --includedir=/usr/local/ssl3/include \
          --with-everything --with-virtualchroot \
          --without-humor --with-tls --with-diraliases --with-pam \
          --with-certfile=/etc/ssl/private/pure-ftpd.pem"
        _mrun "make -j $(nproc) --quiet"
        _mrun "make --quiet install"
      fi
      mkdir -p /usr/local/etc
      cd /usr/local/sbin/
      cp -af ${_locCnf}/ftpd/pure-config.pl.txt ./
      mv -f pure-config.pl.txt pure-config.pl 2> /dev/null
      chmod 755 /usr/local/sbin/pure-config.pl 2> /dev/null
      # The PAM template ships in the tree so the prebuilt path has no
      # source-tree dependency; _fix_ftps_pam stays as the healer for
      # copies restored from upstream form.
      cp -af ${_locCnf}/ftpd/pure-ftpd.pam /etc/pam.d/pure-ftpd
      _fix_ftps_pam
      cd /usr/local/etc
      rm -f pure-ftpd.conf
      cp -af ${_locCnf}/ftpd/pure-ftpd.conf ./
      ln -sfn /usr/local/etc/pure-ftpd.conf /usr/local/etc/pure-ftpd.conf~
      killall -9 pure-ftpd &> /dev/null
      _ftpdInit="/usr/local/sbin/pure-config.pl"
      _ftpdConf="/usr/local/etc/pure-ftpd.conf"
      _ftpdBind="/usr/local/sbin/pure-ftpd"
      if [ -x "${_ftpdBind}" ] && [ -f "${_ftpdConf}" ]; then
        if [ -x "${_ftpdInit}" ]; then
          ${_ftpdInit} ${_ftpdConf} &> /dev/null
        else
          ${_ftpdBind} ${_ftpdConf} &> /dev/null
        fi
      fi
      cd /var/opt
      touch ${_pthLog}/pure-ftpd-build-${_PURE_FTPD_VRN}-${_xSrl}-${_X_VERSION}.log
    fi
  fi
}

_java_check_fix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _java_check_fix"
  fi

  if [ "${_OS_CODE}" = "jessie" ]; then
    if [ ! -e "/usr/lib/jvm/java-7-openjdk" ] \
      && [ -d "/usr/lib/jvm/java-7-openjdk-amd64" ]; then
      ln -sfn /usr/lib/jvm/java-7-openjdk-amd64 /usr/lib/jvm/java-7-openjdk
    fi
    if [ ! -e "/usr/bin/java7" ] \
      && [ -e "/usr/lib/jvm/java-7-openjdk-amd64/jre/bin/java" ]; then
      ln -sfn /usr/lib/jvm/java-7-openjdk-amd64/jre/bin/java /usr/bin/java7
    fi
    if [ -e "/usr/lib/jvm/java-1.7.0-openjdk-amd64" ]; then
      rm -f /usr/lib/jvm/default-java
      ln -sfn /usr/lib/jvm/java-1.7.0-openjdk-amd64 /usr/lib/jvm/default-java
    fi
    if [ -x "/usr/lib/jvm/java-7-openjdk/jre/bin/java" ]; then
      ln -sfn /usr/lib/jvm/java-7-openjdk/jre/bin/java /etc/alternatives/java
      ln -sfn /etc/alternatives/java /usr/bin/java
    fi
  fi

  if [ ! -e "/usr/lib/jvm/java-8-openjdk" ] \
    && [ -d "/usr/lib/jvm/java-8-openjdk-amd64" ]; then
    ln -sfn /usr/lib/jvm/java-8-openjdk-amd64 /usr/lib/jvm/java-8-openjdk
  fi
  if [ ! -e "/usr/bin/java8" ] \
    && [ -e "/usr/lib/jvm/java-8-openjdk-amd64/jre/bin/java" ]; then
    ln -sfn /usr/lib/jvm/java-8-openjdk-amd64/jre/bin/java /usr/bin/java8
  fi
  if [ -e "/usr/lib/jvm/java-1.8.0-openjdk-amd64" ]; then
    rm -f /usr/lib/jvm/default-java
    ln -sfn /usr/lib/jvm/java-1.8.0-openjdk-amd64 /usr/lib/jvm/default-java
  fi
  if [ -x "/usr/lib/jvm/java-8-openjdk/jre/bin/java" ]; then
    ln -sfn /usr/lib/jvm/java-8-openjdk/jre/bin/java /etc/alternatives/java
    ln -sfn /etc/alternatives/java /usr/bin/java
  fi

  if [ "${_OS_CODE}" = "excalibur" ] \
    || [ "${_OS_CODE}" = "daedalus" ] \
    || [ "${_OS_CODE}" = "chimaera" ]; then
    if [ ! -e "/usr/lib/jvm/java-21-openjdk" ] \
      && [ -d "/usr/lib/jvm/java-21-openjdk-amd64" ]; then
      ln -sfn /usr/lib/jvm/java-21-openjdk-amd64 /usr/lib/jvm/java-21-openjdk
    fi
    if [ ! -e "/usr/bin/java21" ] \
      && [ -e "/usr/lib/jvm/java-21-openjdk-amd64/bin/java" ]; then
      ln -sfn /usr/lib/jvm/java-21-openjdk-amd64/bin/java /usr/bin/java21
    fi
    if [ ! -e "/usr/lib/jvm/java-17-openjdk" ] \
      && [ -d "/usr/lib/jvm/java-17-openjdk-amd64" ]; then
      ln -sfn /usr/lib/jvm/java-17-openjdk-amd64 /usr/lib/jvm/java-17-openjdk
    fi
    if [ ! -e "/usr/bin/java17" ] \
      && [ -e "/usr/lib/jvm/java-17-openjdk-amd64/bin/java" ]; then
      ln -sfn /usr/lib/jvm/java-17-openjdk-amd64/bin/java /usr/bin/java17
    fi
    if [ ! -e "/usr/lib/jvm/java-11-openjdk" ] \
      && [ -d "/usr/lib/jvm/java-11-openjdk-amd64" ]; then
      ln -sfn /usr/lib/jvm/java-11-openjdk-amd64 /usr/lib/jvm/java-11-openjdk
    fi
    if [ ! -e "/usr/bin/java11" ] \
      && [ -e "/usr/lib/jvm/java-11-openjdk-amd64/bin/java" ]; then
      ln -sfn /usr/lib/jvm/java-11-openjdk-amd64/bin/java /usr/bin/java11
    fi
    if [ -x "/etc/init.d/jenkins" ] && [ -e "/var/lib/jenkins" ]; then
      _LOOK_LIKE_JENKINS=TRUE
    elif [ -e "/etc/boa/.look.like.jenkins.cnf" ] \
      || [ "${_FORCE_CI_BOX}" = "YES" ]; then
      _LOOK_LIKE_JENKINS=TRUE
    else
      _LOOK_LIKE_JENKINS=FALSE
    fi
    if [ "${_LOOK_LIKE_JENKINS}" = "TRUE" ] \
      || [ "${_OS_CODE}" = "daedalus" ] \
      || [ "${_OS_CODE}" = "excalibur" ]; then
      if [ -x "/usr/lib/jvm/java-17-openjdk/bin/java" ] \
        && [ ! -e "/var/log/boa/.fixed-java17-symlinks.log" ]; then
        if [ -e "/usr/lib/jvm/java-17-openjdk-amd64" ]; then
          rm -f /usr/lib/jvm/default-java
          ln -sfn /usr/lib/jvm/java-17-openjdk-amd64 /usr/lib/jvm/default-java
        fi
        ln -sfn /usr/lib/jvm/java-17-openjdk/bin/java /etc/alternatives/java
        ln -sfn /etc/alternatives/java /usr/bin/java
        touch /var/log/boa/.fixed-java17-symlinks.log
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Fixed Java 17 symlinks for ${_OS_CODE}"
        fi
      fi
      if [ -x "/usr/lib/jvm/java-21-openjdk/bin/java" ] \
        && [ ! -e "/var/log/boa/.fixed-java21-symlinks.log" ]; then
        if [ -e "/usr/lib/jvm/java-21-openjdk-amd64" ]; then
          rm -f /usr/lib/jvm/default-java
          ln -sfn /usr/lib/jvm/java-21-openjdk-amd64 /usr/lib/jvm/default-java
        fi
        ln -sfn /usr/lib/jvm/java-21-openjdk/bin/java /etc/alternatives/java
        ln -sfn /etc/alternatives/java /usr/bin/java
        touch /var/log/boa/.fixed-java21-symlinks.log
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Fixed Java 21 symlinks for ${_OS_CODE}"
        fi
      fi
    else
      if [ -x "/usr/lib/jvm/java-11-openjdk/bin/java" ]; then
        if [ -e "/usr/lib/jvm/java-11-openjdk-amd64" ]; then
          rm -f /usr/lib/jvm/default-java
          ln -sfn /usr/lib/jvm/java-11-openjdk-amd64 /usr/lib/jvm/default-java
        fi
        if [ ! -e "/usr/bin/java" ] || [ ! -e "/etc/alternatives/java" ]; then
          ln -sfn /usr/lib/jvm/java-11-openjdk/bin/java /etc/alternatives/java
          ln -sfn /etc/alternatives/java /usr/bin/java
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: Fixed Java 11 symlinks for ${_OS_CODE}"
          fi
        fi
      fi
    fi
  else
    if [ ! -e "/usr/lib/jvm/java-11-openjdk" ] \
      && [ -d "/usr/lib/jvm/java-11-openjdk-amd64" ]; then
      ln -sfn /usr/lib/jvm/java-11-openjdk-amd64 /usr/lib/jvm/java-11-openjdk
    fi
    if [ ! -e "/usr/bin/java11" ] \
      && [ -e "/usr/lib/jvm/java-11-openjdk-amd64/bin/java" ]; then
      ln -sfn /usr/lib/jvm/java-11-openjdk-amd64/bin/java /usr/bin/java11
    fi
    if [ -e "/usr/lib/jvm/java-11-openjdk-amd64" ]; then
      rm -f /usr/lib/jvm/default-java
      ln -sfn /usr/lib/jvm/java-11-openjdk-amd64 /usr/lib/jvm/default-java
    fi
    if [ -x "/usr/lib/jvm/java-11-openjdk/bin/java" ]; then
      ln -sfn /usr/lib/jvm/java-11-openjdk/bin/java /etc/alternatives/java
      ln -sfn /etc/alternatives/java /usr/bin/java
    fi
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Fixed Java 11 symlinks for ${_OS_CODE}"
    fi
  fi
}

###
### Print an OpenSSH config file read on stdin either without the lines the
### armoured profile manages (keep) or with only those lines (have). Managed
### in sshd_config: Protocol, KexAlgorithms, Ciphers, MACs, HostKey, all of
### them global-only. Managed in ssh_config, inside Host * blocks only:
### Ciphers, HostKeyAlgorithms, KexAlgorithms, MACs and the two 2016 lines
### PubkeyAuthentication yes and UseRoaming no; a Host * block left empty
### by the removal goes with them. The profile's own marker line counts as
### managed in both. $1 = server or client, $2 = keep or have, $3 = marker.
###
_ssh_armour_lines() {
  awk -v mode="$1" -v what="$2" -v mark="$3" '
    function trim(s) {
      sub(/^[ \t]+/, "", s)
      sub(/[ \t\r]+$/, "", s)
      return s
    }
    function managed(line,   s) {
      s = trim(line)
      if (s == mark) return 1
      s = tolower(s)
      if (mode == "server") {
        return (s ~ /^(protocol|kexalgorithms|ciphers|macs|hostkey)([ \t=]|$)/)
      }
      if (!star) return 0
      return (s ~ /^(ciphers|hostkeyalgorithms|kexalgorithms|macs)([ \t=]|$)/ \
        || s ~ /^pubkeyauthentication[ \t=]+yes$/ || s ~ /^useroaming[ \t=]+no$/)
    }
    function is_star(line,   s) {
      s = tolower(trim(line))
      return (s ~ /^host[ \t=]+\*$/)
    }
    BEGIN { star = 1 }
    {
      s = tolower(trim($0))
      if (s ~ /^(host|match)[ \t=]/) star = is_star($0)
      if (managed($0)) {
        if (what == "have") print
      } else if (what == "keep") {
        keep[++n] = $0
      }
    }
    END {
      for (i = 1; i <= n; i++) {
        if (mode == "client" && is_star(keep[i])) {
          empty = 1
          for (j = i + 1; j <= n; j++) {
            t = trim(keep[j])
            if (t == "" || substr(t, 1, 1) == "#") continue
            if (tolower(t) !~ /^(host|match)[ \t=]/) empty = 0
            break
          }
          if (empty) continue
        }
        print keep[i]
      }
    }'
}

###
### Bring one OpenSSH config file to the armoured profile. Nothing happens
### when its managed lines already are the wanted block. Otherwise the
### candidate is the file without its managed lines plus the wanted block
### (above the first Match line in sshd_config, at the end behind a Host *
### line in ssh_config), and it is moved in only when every
### binary that reads the file accepts it: sshd -t -f for sshd_config, after
### _sshd_cand_mend dropped an older pass's lines it rejects in a Match
### block, and ssh -G -F for ssh_config with both the BOA-built and the
### distro client. In sshd_config only the managed lines above the first
### Match line count as what the file has.
### A rejected candidate leaves the file as it was.
### $1 = server or client, $2 = the file, $3 = marker, $4 = wanted block.
### Returns 0 when the file is current or was replaced, 1 when it was kept.
###
_ssh_armour_rewrite() {
  local _MODE="$1" _CNF="$2" _MARK="$3" _WANT="$4"
  local _HAVE _CAND _BIN _REAL _SEEN="" _OUT _RC
  if [ "${_MODE}" = "server" ]; then
    ### Only the global part counts: an armour line an older pass appended
    ### below an operator's trailing Match block is not in force.
    _HAVE="$(awk '{ s = tolower($0); sub(/^[ \t]+/, "", s) }
      s ~ /^match([ \t=]|$)/ { exit } { print }' "${_CNF}" \
      | _ssh_armour_lines server have "${_MARK}")"
  else
    _HAVE="$(_ssh_armour_lines client have "${_MARK}" < "${_CNF}")"
  fi
  if [ "${_HAVE}" = "${_WANT}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: ${_CNF} already carries the armoured profile"
    fi
    return 0
  fi
  _CAND="$(mktemp "${_CNF%/*}/.${_CNF##*/}.armour.XXXXXX" 2> /dev/null)"
  if [ -z "${_CAND}" ]; then
    _msg "ALRT: No temporary file next to ${_CNF}, it stays as it was"
    return 1
  fi
  if [ "${_MODE}" = "server" ]; then
    ### Above an operator's Match block, where sshd reads them as global.
    (
      set -o pipefail
      _ssh_armour_lines server keep "${_MARK}" < "${_CNF}" \
        | _SSHD_DROP="" _SSHD_PUT="${_WANT}" _sshd_global_lines
    ) > "${_CAND}"
  else
    {
      _ssh_armour_lines client keep "${_MARK}" < "${_CNF}" \
        && echo "Host *" \
        && printf '%s\n' "${_WANT}"
    } > "${_CAND}"
  fi
  if [ $? -ne 0 ]; then
    rm -f "${_CAND}"
    _msg "ALRT: The armoured copy of ${_CNF} could not be written, it stays as it was"
    return 1
  fi
  if [ "${_MODE}" = "server" ]; then
    ### Also drops an older pass's armour lines that sshd rejects in a
    ### Match block, see _sshd_cand_mend.
    _sshd_cand_mend "${_CAND}"
    _RC=$?
    if [ "${_SSHD_CHECKED}" -eq 0 ]; then
      rm -f "${_CAND}"
      _msg "ALRT: No binary to check the armoured ${_CNF}, it stays as it was"
      return 1
    fi
    if [ "${_RC}" -ne 0 ]; then
      rm -f "${_CAND}"
      _msg "ALRT: sshd rejects the armoured ${_CNF}, it stays as it was"
      _msg "ALRT: ${_SSHD_SAYS}"
      return 1
    fi
  else
    for _BIN in /usr/local/bin/ssh /usr/bin/ssh; do
      [ -x "${_BIN}" ] || continue
      _REAL="$(readlink -f "${_BIN}")"
      case " ${_SEEN} " in
        *" ${_REAL} "*) continue ;;
      esac
      _SEEN="${_SEEN} ${_REAL}"
      _OUT="$("${_BIN}" -G -F "${_CAND}" localhost 2>&1 > /dev/null)"
      _RC=$?
      if [ "${_RC}" -ne 0 ]; then
        rm -f "${_CAND}"
        _msg "ALRT: ${_BIN} rejects the armoured ${_CNF}, it stays as it was"
        _msg "ALRT: ${_BIN} says: $(echo "${_OUT}" | head -n 1)"
        return 1
      fi
    done
    if [ -z "${_SEEN}" ]; then
      rm -f "${_CAND}"
      _msg "ALRT: No binary to check the armoured ${_CNF}, it stays as it was"
      return 1
    fi
  fi
  if chmod --reference="${_CNF}" "${_CAND}" \
    && chown --reference="${_CNF}" "${_CAND}" \
    && mv -f "${_CAND}" "${_CNF}"; then
    _msg "INFO: ${_CNF} now carries the armoured profile"
    if [ "${_MODE}" = "server" ] && [ "${_SSHD_MENDED}" -gt 0 ]; then
      _msg "INFO: ${_SSHD_MENDED} BOA lines sshd rejects in a Match block left ${_CNF}"
    fi
    return 0
  fi
  rm -f "${_CAND}"
  _msg "ALRT: The armoured copy of ${_CNF} could not be moved in, it stays as it was"
  return 1
}

###
### OpenSSH 10.4p1 and 10.5p1 made the ML-DSA host key under the vendor name
### ssh-mldsa44-ed25519@openssh.com (make install runs ssh-keygen -A). Since
### 10.6p1 the type is the IANA name ssh-mldsa44-ed25519: the old file no
### longer loads, and ssh-keygen -A skips a file that exists, so such a
### server never gets a key it can use. Replace only that exact file: one
### this ssh-keygen cannot load, whose public half names the vendor type,
### while this OpenSSH lists the IANA name. No client can have been offered
### it since the upgrade. The old pair is kept in /var/backups/sshd. Done
### with the armoured profile on or off: a new install gets a key it can
### read from ssh-keygen -A, and sshd offers it by default.
###
_sshd_mldsa_key_heal() {
  local _KEYGEN="$1"
  local _KEY="$2"
  local _BAK="/var/backups/sshd"
  if [ ! -s "${_KEY}" ] || [ ! -s "${_KEY}.pub" ]; then
    return 0
  fi
  if "${_KEYGEN}" -y -P "" -f "${_KEY}" > /dev/null 2>&1 < /dev/null; then
    return 0
  fi
  if [ "$(cut -d' ' -f1 "${_KEY}.pub")" != "ssh-mldsa44-ed25519@openssh.com" ]; then
    return 0
  fi
  rm -f "${_KEY}.new" "${_KEY}.new.pub"
  if ! "${_KEYGEN}" -t mldsa44-ed25519 -N "" -q -f "${_KEY}.new" < /dev/null \
    || ! "${_KEYGEN}" -y -P "" -f "${_KEY}.new" > /dev/null 2>&1 < /dev/null; then
    rm -f "${_KEY}.new" "${_KEY}.new.pub"
    _msg "ALRT: A new ML-DSA host key could not be made, ${_KEY} stays as it was"
    return 1
  fi
  [ -d "${_BAK}" ] || mkdir -p "${_BAK}"
  if mv -f "${_KEY}" "${_BAK}/$(basename "${_KEY}").vendor-name" \
    && mv -f "${_KEY}.pub" "${_BAK}/$(basename "${_KEY}").vendor-name.pub" \
    && mv -f "${_KEY}.new" "${_KEY}" \
    && mv -f "${_KEY}.new.pub" "${_KEY}.pub"; then
    _msg "INFO: ${_KEY} replaced, OpenSSH no longer reads its old type name"
    return 0
  fi
  _msg "ALRT: The new ML-DSA host key could not be moved in"
  return 1
}

###
### Armoured OpenSSH profile, _SSH_ARMOUR=YES. First written in 2016 from
### https://blog.stribik.technology/2015/01/04/secure-secure-shell.html
### which dropped the SHA-1 and fixed-group Diffie-Hellman exchanges and the
### NIST curves from the key exchange, SHA-1 and 64-bit tags from the MACs,
### and every host key but Ed25519 and RSA 4096. The lists now subtract that
### from the defaults of the OpenSSH that reads them, and also the one
### Diffie-Hellman exchange the guide kept, as the server default of OpenSSH
### 10 does. A client with no Curve25519 key exchange can no longer connect.
### They subtract from the defaults instead of naming what is left:
### every newer default stays on, the hybrid post-quantum key exchange
### included, and a name a newer OpenSSH drops is skipped instead of keeping
### sshd from starting. OpenSSH reads the "-" form since 7.5. The default
### ciphers are the set the guide kept, so there is no Ciphers line. The
### client block has no HostKeyAlgorithms line: an explicit list stops the
### client preferring the key type it already knows for a host. With the
### Diffie-Hellman exchanges gone, no moduli are generated any more.
###
_sshd_armour() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sshd_armour"
  fi
  if [ -e "/etc/ssh/sshd_config" ]; then
    local _SSHQ="/usr/local/bin/ssh"
    local _KEYGEN="/usr/local/bin/ssh-keygen"
    local _MLK="/etc/ssh/ssh_host_mldsa44_ed25519_key"
    local _MLT
    if [ ! -x "${_SSHQ}" ] || [ ! -x "${_KEYGEN}" ]; then
      _SSHQ="ssh"
      _KEYGEN="ssh-keygen"
    fi
    if [ -e "/etc/ssh/ssh_config" ]; then
      grep -q '^[^#]*GSSAPIAuthentication' /etc/ssh/ssh_config && sed -i '/^[^#]*GSSAPIAuthentication/s/^/#/' /etc/ssh/ssh_config
      _mrun "service ssh restart"
    fi
    _MLT="$("${_SSHQ}" -Q key 2> /dev/null | grep -E '^ssh-mldsa44-ed25519(@openssh\.com)?$' | head -n 1)"
    if [ "${_MLT}" = "ssh-mldsa44-ed25519" ]; then
      _sshd_mldsa_key_heal "${_KEYGEN}" "${_MLK}"
    fi
    if [ "${_SSH_ARMOUR}" = "NO" ] \
      || [ -z "${_SSH_ARMOUR}" ]; then
      _sshd_vanilla_restore
      if [ -e "/etc/ssh/.vanilla.ssh_config" ]; then
        mv -f /etc/ssh/.vanilla.ssh_config /etc/ssh/ssh_config
      fi
    else
      local _MARK="### BOA _SSH_ARMOUR v2: these lists subtract from OpenSSH defaults"
      local _KEX="-diffie-hellman-*,ecdh-sha2-nistp*"
      local _MACS="-hmac-sha1*,umac-64*"
      local _SRV _CLI
      if [ ! -e "/etc/ssh/.vanilla.sshd_config" ]; then
        cp -a /etc/ssh/sshd_config /etc/ssh/.vanilla.sshd_config
      fi
      if [ ! -e "/etc/ssh/.vanilla.ssh_config" ] && [ -e "/etc/ssh/ssh_config" ]; then
        cp -a /etc/ssh/ssh_config /etc/ssh/.vanilla.ssh_config
      fi
      if [ ! -e "/etc/ssh/.ssh_host_ed25519_key.pid" ]; then
        [ -d "/var/backups/sshd" ] || mkdir -p /var/backups/sshd
        mv -f /etc/ssh/ssh_host_*key* /var/backups/sshd/
        _msg "INFO: Generating new ssh_host_ed25519_key..."
        ssh-keygen -t ed25519 -N "" -q -f /etc/ssh/ssh_host_ed25519_key < /dev/null
        if [ "${_MLT}" = "ssh-mldsa44-ed25519" ]; then
          _msg "INFO: Generating new ssh_host_mldsa44_ed25519_key..."
          "${_KEYGEN}" -t mldsa44-ed25519 -N "" -q -f "${_MLK}" < /dev/null
        fi
        touch /etc/ssh/.ssh_host_ed25519_key.pid
      fi
      if [ ! -e "/etc/ssh/.ssh_host_rsa_key4096.pid" ]; then
        _msg "INFO: Generating new ssh_host_rsa_key..."
        ssh-keygen -t rsa -b 4096 -N "" -q -f /etc/ssh/ssh_host_rsa_key < /dev/null
        touch /etc/ssh/.ssh_host_rsa_key4096.pid
        _msg "NOTE: You will be asked to accept the new SSH fingerprint the next time you connect"
      fi
      _SRV="$(printf '%s\n' "${_MARK}" \
        "KexAlgorithms ${_KEX}" \
        "MACs ${_MACS}" \
        "HostKey /etc/ssh/ssh_host_ed25519_key" \
        "HostKey /etc/ssh/ssh_host_rsa_key")"
      if [ -n "${_MLT}" ] \
        && [ -s "${_MLK}" ] \
        && "${_KEYGEN}" -y -P "" -f "${_MLK}" > /dev/null 2>&1 < /dev/null; then
        _SRV="$(printf '%s\n' "${_SRV}" "HostKey ${_MLK}")"
      fi
      _ssh_armour_rewrite server /etc/ssh/sshd_config "${_MARK}" "${_SRV}"
      if [ -e "/etc/ssh/ssh_config" ]; then
        _CLI="$(printf '  %s\n' "${_MARK}" \
          "KexAlgorithms ${_KEX}" \
          "MACs ${_MACS}")"
        _ssh_armour_rewrite client /etc/ssh/ssh_config "${_MARK}" "${_CLI}"
      fi
    fi
    _mrun "service ssh restart"
  fi
}

_fix_root_locked_shadow() {
  # Keys-only cloud images (e.g. Hetzner Cloud Debian/Devuan) ship root's
  # shadow password field as '!'. Our sshd runs with UsePAM no, and OpenSSH
  # without PAM refuses '!'-locked accounts even for pubkey auth, so root
  # would be locked out completely once our sshd takes over. Normalize the
  # field to '*': password login stays impossible, SSH keys keep working.
  # The key test accepts plain, options-prefixed, sk- (FIDO) and certificate
  # entries; the pre-edit /etc/shadow is preserved once so a 'passwd -l'
  # style field ('!' + hash, a real console credential) is never silently
  # destroyed -- restore it from the backup with usermod -p if ever needed.
  _ROOT_PW_FIELD=$(grep '^root:' /etc/shadow 2>/dev/null | cut -d: -f2)
  if [[ ! "${_ROOT_PW_FIELD}" =~ ^! ]]; then
    return 0
  fi
  if ! grep -qE '(^|[[:space:]])(sk-)?(ssh-(rsa|ed25519)|ecdsa-sha2-nistp[0-9]+)(-cert-v01)?(@openssh\.com)?[[:space:]]+AAAA' \
    /root/.ssh/authorized_keys 2>/dev/null; then
    # No usable key to fall back on -- normalizing would restore nothing,
    # but the operator must know the UsePAM-no sshd will refuse root.
    _msg "OOPS: root password is locked ('!') and no usable SSH key is present"
    _msg "OOPS: sshd (UsePAM no) will refuse root login entirely until fixed"
    return 0
  fi
  if [ ! -e "/var/backups/shadow.boa-orig" ]; then
    cp -af /etc/shadow /var/backups/shadow.boa-orig
  fi
  if [[ ! "${_ROOT_PW_FIELD}" =~ ^![!*]?$ ]]; then
    _msg "NOTE: root was locked over a stored password hash (passwd -l style)"
    _msg "NOTE: the hash stays recoverable in /var/backups/shadow.boa-orig"
  fi
  # Verify it took; a silent failure here would re-create the lockout
  # once the UsePAM-no sshd restarts right after this.
  if usermod -p '*' root && ! grep -q '^root:!' /etc/shadow 2>/dev/null; then
    _msg "INFO: Normalized locked root password entry for keys-only SSH access"
  else
    _msg "OOPS: could not normalize the locked root password entry"
  fi
}

# 0 when the php-fpm master of the given version runs: its pid file names a
# live process running that version's fpm config. The shipped init script's
# status action exits 0 in every state (the upstream php-fpm template), so
# it cannot answer this question.
_php_fpm_master_up() {
  local _pid
  [ -r "/run/php${1}-fpm.pid" ] || return 1
  _pid=$(tr -d '[:space:]' 2> /dev/null < "/run/php${1}-fpm.pid")
  [ -n "${_pid}" ] || return 1
  case "$(ps -p "${_pid}" -o args= 2> /dev/null)" in
    *"php${1}-fpm.conf"*) return 0 ;;
  esac
  return 1
}

# The Ægir master's own task queue is dispatched by the aegir crontab, which
# no /run/boa_run.pid hold reaches: a Verify the master upgrade had queued
# ran inside the restarts of an upgrade pass and ended in Warning (Nginx
# stopped) or Error (its runner lost to the Percona restart). An upgrade
# pass holds the queue once across every step that restarts services (the
# limits step, the init step and the enforced AppArmor mode, consecutive in
# BARRACUDA.sh.txt): the hold takes the master's queue marker, the one a
# web group conversion of the master takes, and runner.sh keeps the parked
# crontab parked while the marker names a live root process, and once that
# process is gone it clears the marker and puts the crontab back, so a pass
# killed in between cannot leave the queue stopped. A marker another live
# run holds is left to that run. A task runner already started gets up to
# two minutes to finish first, so a Verify runs wholly before the restarts
# or after them unless one already running outlasts that window, and the
# queue comes back once the restarts are done and Nginx and every PHP-FPM
# master that ran before them run again: move_sql.sh leaves both to their
# watchdogs.
_MQ_HELD=NO
_MQ_NGX=NO
_MQ_FPM=""
_MQ_CRON="/var/spool/cron/crontabs/aegir"
_MQ_CRON_OFF="/var/spool/cron/crontabs/.aegir"
_MQ_STOP="/run/boa_master_queue_stop.pid"

# 0 when /run/nginx.pid names a live Nginx master, which the init script's
# reload needs.
_mq_nginx_up() {
  local _pid
  [ -r "/run/nginx.pid" ] || return 1
  _pid=$(tr -dc '0-9' 2> /dev/null < /run/nginx.pid)
  [ -n "${_pid}" ] || return 1
  case "$(ps -p "${_pid}" -o args= 2> /dev/null)" in
    "nginx: master process"*) return 0 ;;
  esac
  return 1
}

_mq_runner_live() {
  pgrep -u aegir -f 'drush\.php.*hosting-(dispatch|task)' > /dev/null 2>&1
}

_mq_cron_park() {
  if [ -e "${_MQ_CRON}" ]; then
    mv -f "${_MQ_CRON}" "${_MQ_CRON_OFF}" 2> /dev/null
    service cron reload > /dev/null 2>&1
  fi
}

_master_queue_hold() {
  local _p _w=0 _r
  _MQ_HELD=NO
  [ -e "${_MQ_CRON}" ] || return 0
  if [ -e "${_MQ_STOP}" ]; then
    _p=$( { tr -dc '0-9' < "${_MQ_STOP}"; } 2> /dev/null )
    [ -n "${_p}" ] || return 0
    if kill -0 "${_p}" 2> /dev/null \
      && [ "$(awk '/^Uid:/ { print $2; exit }' "/proc/${_p}/status" 2> /dev/null)" = "0" ]; then
      return 0
    fi
    [ "$( { tr -dc '0-9' < "${_MQ_STOP}"; } 2> /dev/null )" = "${_p}" ] && rm -f "${_MQ_STOP}"
  fi
  ( set -C; echo "$$" > "${_MQ_STOP}" ) 2> /dev/null || return 0
  _MQ_HELD=YES
  _MQ_NGX=NO
  _mq_nginx_up && _MQ_NGX=YES
  _MQ_FPM=""
  for _p in 86 85 84 83 82 81 80 74 73 72 71 70 56; do
    _php_fpm_master_up "${_p}" && _MQ_FPM="${_MQ_FPM} ${_p}"
  done
  # A runner.sh pass already past its marker test can put the crontab back
  # while the first drain runs: parked again, and drained once more. A job
  # the cron daemon started at the tick just before the park shows up as a
  # process a moment later: the drain looks after a short settle.
  for _r in 1 2; do
    _mq_cron_park
    sleep 2
    while _mq_runner_live && [ "${_w}" -lt 120 ]; do
      sleep 3
      _w=$(( _w + 3 ))
    done
    [ -e "${_MQ_CRON}" ] || break
  done
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Ægir Master task queue held for the restarts (drain ${_w}s)"
  fi
}

_master_queue_release() {
  local _w=0 _p _up
  [ "${_MQ_HELD}" = "YES" ] || return 0
  _MQ_HELD=NO
  while :; do
    _up=YES
    if [ "${_MQ_NGX}" = "YES" ] && ! _mq_nginx_up; then
      _up=NO
    fi
    for _p in ${_MQ_FPM}; do
      _php_fpm_master_up "${_p}" || _up=NO
    done
    [ "${_up}" = "YES" ] && break
    [ "${_w}" -ge 180 ] && break
    sleep 3
    _w=$(( _w + 3 ))
  done
  [ "$( { tr -dc '0-9' < "${_MQ_STOP}"; } 2> /dev/null )" = "$$" ] && rm -f "${_MQ_STOP}"
  if [ ! -e "/root/.standby.cnf" ] \
    && [ -e "${_MQ_CRON_OFF}" ] && [ ! -e "${_MQ_CRON}" ]; then
    mv -f "${_MQ_CRON_OFF}" "${_MQ_CRON}" 2> /dev/null
    service cron reload > /dev/null 2>&1
  fi
  if [ "${_up}" = "YES" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Ægir Master task queue released (services up after ${_w}s)"
    fi
  else
    _msg "NOTE: Ægir Master task queue released, Nginx or PHP-FPM still down after ${_w}s"
  fi
}

# The routine system tables upgrade on a live 5.7 server starts with DROP
# DATABASE IF EXISTS performance_schema, which waits for every transaction
# holding a lock on those tables: a client's mysqldump --single-transaction
# reads its server variables inside its transaction and holds them for the
# whole dump. While the DROP waits, every new reader of those tables waits
# behind it (the minute checks, other dumps), and the pass holds every task
# queue: an hour and more on a large database. So the upgrade starts only when
# no transaction has been open for over a minute (a dump's consistent snapshot
# shows in information_schema.innodb_trx even with performance_schema off),
# after waiting up to 15 minutes; then it is left to the next pass with a NOTE
# line, never an ALRT, which would make the launcher report the whole pass as
# failed. Nothing of the client's is touched. A read that fails goes on as before.
_sql_upgrade_clear_of_long_trx() {
  local _rows _n=0
  while :; do
    _rows=$(timeout 10 mysql -u root -N -B -e "SELECT IFNULL(p.USER, '-'), TIMESTAMPDIFF(SECOND, t.trx_started, NOW()) FROM information_schema.innodb_trx t LEFT JOIN information_schema.processlist p ON p.ID = t.trx_mysql_thread_id WHERE t.trx_started < NOW() - INTERVAL 60 SECOND ORDER BY t.trx_started" 2> /dev/null) || return 0
    [ -z "${_rows}" ] && return 0
    if [ "${_n}" -ge 15 ]; then
      _msg "NOTE: ${_DB_SERVER} system tables upgrade left to the next pass: $(printf '%s\n' "${_rows}" | head -n 1 | awk '{ print "a transaction of " $1 " open for " $2 " s" }') still holds"
      return 1
    fi
    _msg "WAIT: ${_DB_SERVER} system tables upgrade waits for $(printf '%s\n' "${_rows}" | head -n 1 | awk '{ print "a transaction of " $1 " open for " $2 " s" }') to end, ${_n} of 15 minutes"
    sleep 60
    _n=$(( _n + 1 ))
  done
}

_initd_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _initd_update"
  fi
  _THIS_DB_PORT=3306
  if [ "${_STATUS}" = "INIT" ]; then
    _msg "INFO: Updating init scripts"
    cp -af ${_locCnf}/var/clean-boa-env /etc/init.d/clean-boa-env
    chmod 755 /etc/init.d/clean-boa-env &> /dev/null
    _mrun "update-rc.d clean-boa-env defaults"
    ### Global lines only: a line of an operator's Match block, a comment
    ### included, stays as it is, as on an upgrade.
    _sshd_cnf_global "^.*(UseDNS|UsePAM)" "UseDNS no"$'\n'"UsePAM no"
    _sshd_dropin_enforce
    _fix_root_locked_shadow
    _mrun "service ssh restart"
    _tune_memory_limits
    _initd_solr_start
    # cron and nginx are boot-registered and started UNCONDITIONALLY: a
    # finalized proxy is still an internet-facing nginx relay whose cron
    # carries every watchdog, and skipping these left a rebooted proxy
    # dark with nothing armed to recover it. Only the site-serving stack
    # (cache backend + FPM) stays proxy-gated.
    _mrun "update-rc.d cron defaults"
    _mrun "update-rc.d nginx defaults"
    _mrun "service nginx start"
    if [ ! -e "/root/.proxy.cnf" ]; then
      if [ -e "/etc/init.d/valkey-server" ]; then
        _msg "INFO: Starting Valkey, PHP-FPM and Nginx"
        _mrun "service valkey-server start"
      fi
      _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
      for e in ${_PHP_V}; do
        if [ -e "/etc/init.d/php${e}-fpm" ]; then
          _mrun "update-rc.d php${e}-fpm defaults"
          # A master that is already up refuses a second start ("Another
          # FPM instance seems to already listen") and the old one keeps
          # serving; start only a master that is down. The init script's
          # status action cannot tell: it exits 0 whether the master runs,
          # is stopped or is dead behind its pid file.
          if ! _php_fpm_master_up "${e}"; then
            if [ "${_DEBUG_MODE}" = "YES" ]; then
              _msg "INFO: php${e}-fpm is down, starting it"
            fi
            _mrun "service php${e}-fpm start"
          fi
        fi
      done
    fi
  else
    ### Every pass writes these anew, above an operator's Match block.
    _SSHD_PWD=yes
    if [ -e "/root/.ssh.auth.keys.only.cnf" ]; then
      _SSHD_PWD=no
    fi
    _SSHD_STRIP="^(.*(UseDNS|UsePAM|PrintMotd)|ClientAliveCountMax|ClientAliveInterval"
    _SSHD_STRIP+="|IgnoreUserKnownHosts|PasswordAuthentication|TCPKeepAlive"
    _SSHD_STRIP+="|PermitEmptyPasswords|KbdInteractiveAuthentication|MaxAuthTries"
    _SSHD_STRIP+="|LoginGraceTime|MaxStartups|X11Forwarding|AllowTcpForwarding"
    _SSHD_STRIP+="|AllowAgentForwarding|Subsystem)"
    _SSHD_GLOBAL="IgnoreUserKnownHosts no"$'\n'
    _SSHD_GLOBAL+="PasswordAuthentication ${_SSHD_PWD}"$'\n'
    _SSHD_GLOBAL+="UseDNS no"$'\n'
    _SSHD_GLOBAL+="UsePAM no"$'\n'
    _SSHD_GLOBAL+="PrintMotd yes"$'\n'
    _SSHD_GLOBAL+="ClientAliveInterval 300"$'\n'
    _SSHD_GLOBAL+="ClientAliveCountMax 10000"$'\n'
    _SSHD_GLOBAL+="TCPKeepAlive yes"$'\n'
    _SSHD_GLOBAL+="PermitEmptyPasswords no"$'\n'
    _SSHD_GLOBAL+="KbdInteractiveAuthentication no"$'\n'
    _SSHD_GLOBAL+="MaxAuthTries 3"$'\n'
    _SSHD_GLOBAL+="LoginGraceTime 30"$'\n'
    _SSHD_GLOBAL+="MaxStartups 5:50:10"$'\n'
    _SSHD_GLOBAL+="X11Forwarding no"$'\n'
    _SSHD_GLOBAL+="AllowTcpForwarding local"$'\n'
    _SSHD_GLOBAL+="AllowAgentForwarding no"$'\n'
    _SSHD_GLOBAL+="Subsystem sftp /usr/lib/openssh/sftp-server -u 0002"
    ### Root by key only joins them on a hosted box or with the root switch,
    ### as a floor: a Match block's "PermitRootLogin yes" is raised to it, and
    ### a stricter line of an operator's block (root kept out of every network
    ### but one, say) stays as the operator wrote it.
    _SSHD_FLOOR=NO
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ] \
      || [ -e "/root/.ssh.root.auth.keys.only.cnf" ]; then
      _SSHD_STRIP+="|^#?PermitRootLogin"
      _SSHD_GLOBAL+=$'\n'"PermitRootLogin prohibit-password"
      _SSHD_FLOOR=YES
    fi
    _sshd_cnf_global "${_SSHD_STRIP}" "${_SSHD_GLOBAL}" "${_SSHD_FLOOR}"
    sed -i "/^$/d" /etc/ssh/sshd_config
    wait
    _sshd_dropin_enforce
    _fix_root_locked_shadow
    _mrun "service ssh restart"
    _fix_on_upgrade
    _tune_memory_limits
    _initd_solr_start
    # nginx restarts UNCONDITIONALLY on upgrade: a finalized proxy is
    # still an internet-facing relay whose upgraded config must activate.
    # The site-serving stack (cache backend, FPM) and the MySQL tuning
    # below stay proxy-gated -- those subsystems are intentionally down.
    # A replication standby holds its web tier down (the nginx watchdog is the
    # enforcer); restarting it here would only flap it for the few seconds
    # before the watchdog takes it back down. Promotion restores serving at
    # cutover step 12. Held means "not promoted": a box the cutover already
    # promoted may still carry the marker (a parked resume), serves, and must
    # get its new configuration activated like any other box.
    if [ -e "/root/.standby.cnf" ] && [ ! -e "/root/.standby.serve.cnf" ] \
      && [ ! -e "/var/log/boa/.standby_promoted.pid" ]; then
      _msg "NOTE: replication standby -- Nginx restart skipped (web tier held)"
    else
      _mrun "service nginx restart"
      _nginx_restart_report
    fi
    if [ ! -e "/root/.proxy.cnf" ]; then
      # Valkey has no reload: the signal one sends only reaches its thread
      # stack collector, which logs a warning and changes nothing.
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Reloading PHP-FPM..."
      fi
      _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
      for e in ${_PHP_V}; do
        if [ -e "/etc/init.d/php${e}-fpm" ]; then
          _mrun "update-rc.d php${e}-fpm defaults"
        fi
      done
      for e in ${_PHP_V}; do
        if [ -e "/etc/init.d/php${e}-fpm" ]; then
          _php_fpm_reload_say "${e}"
        fi
      done
      _check_mysql_version
      # Standby-gated: rewriting replicated system tables locally on a
      # replica is wrong-role work -- the active's own pass replicates
      # whatever this heal changes.
      if [ "${_DB_V}" = "5.7" ] && [ ! -e "/root/.standby.cnf" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Running ${_DB_SERVER} system tables (2) upgrade..."
        fi
        if [ -x "/usr/bin/mysql_upgrade" ] && _sql_upgrade_clear_of_long_trx; then
          rm -f /var/lib/mysql/mysql_upgrade_info &> /dev/null
          _mrun "mysql_upgrade -u root --force"
          _mrun "mysql_upgrade -u root --force"
        fi
      fi
      _myCnf="/etc/mysql/my.cnf"
      _preCnf="${_vBs}/dragon/t/my.cnf-pre-${_xSrl}-${_X_VERSION}-${_NOW}"
      if [ -f "${_myCnf}" ]; then
        _myCnfUpdate=NO
        _myTopReinstall=NO
        if [ ! -f "${_preCnf}" ]; then
          mkdir -p ${_vBs}/dragon/t/
          cp -af ${_myCnf} ${_preCnf}
        fi
        # diff shows a change only when one of its lines matches no -I
        # pattern, so tuned-knob and comment lines alone never restart:
        # mysqld never reads a comment line, so a template edit that only
        # adds, drops or rewords one must not restart every box's server,
        # and performance_schema sizing and thread_stack, like the knobs,
        # wait for the next natural restart.
        _diffMyTest=$(diff -w -B \
          -I "^[[:space:]]*[#;]" \
          -I "^[[:space:]]*performance_schema_" \
          -I "^[[:space:]]*thread_stack" \
          -I userstat \
          -I innodb_buffer_pool_size \
          -I innodb_buffer_pool_instances \
          -I innodb_page_cleaners \
          -I tmp_table_size \
          -I max_heap_table_size \
          -I myisam_sort_buffer_size \
          -I key_buffer_size \
          -I max_connect_errors ${_myCnf} ${_preCnf} 2>&1)
        if [ -z "${_diffMyTest}" ]; then
          _myCnfUpdate=NO
          _myTopReinstall=NO
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: ${_DB_SERVER} diff0 empty"
          fi
        else
          _myCnfUpdate=YES
          _myTopReinstall=YES
          # _diffMyTest=$(echo -n ${_diffMyTest} | fmt -su -w 2500)
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: ${_DB_SERVER} diff1 ${_diffMyTest}"
          fi
        fi
        if [[ "${_diffMyTest}" =~ "No such file or directory" ]]; then
          _myCnfUpdate=NO
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: ${_DB_SERVER} diff3 ${_diffMyTest}"
          fi
        fi
        # The binary-log switch, applied before the copy compared above.
        if [ "${_myCnfUpdate}" = "NO" ] && _sql_binlog_switch_pending; then
          _myCnfUpdate=YES
          _msg "INFO: ${_DB_SERVER} binary log switched in this run, restart due"
        fi
      fi
      if [ "${_UP_SQL}" = "YES" ]; then
        _myVnTest=$(mysql -V 2>&1)
        if [[ "${_myVnTest}" =~ "${_DBS_VRN}" ]]; then
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: ${_DB_SERVER} ${_DBS_VRN} already up to date"
          fi
          _myCnfUpdate=YES
          _myTopReinstall=YES
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: ${_DB_SERVER} restart after upgrade forced"
          fi
        fi
      fi
      if [ ! -e "/root/.run-to-excalibur.cnf" ] \
        && [ ! -e "/root/.run-to-daedalus.cnf" ] \
        && [ ! -e "/root/.run-to-chimaera.cnf" ] \
        && [ ! -e "/root/.run-to-beowulf.cnf" ]; then
        if [ "${_myCnfUpdate}" = "NO" ]; then
          _myUptime=$(mysqladmin -u root version | grep -i uptime 2>&1)
          _myUptime=$(echo -n ${_myUptime} | fmt -su -w 2500 2>&1)
          _msg "INFO: ${_DB_SERVER} ${_myUptime}"
        fi
        if [ "${_myRstrd}" = "YES" ]; then
          _myCnfUpdate=NO
          _msg "INFO: ${_DB_SERVER} already restarted!"
        fi
        if [ "${_myCnfUpdate}" = "YES" ]; then
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: Restarting ${_DB_SERVER} server..."
          fi
          _mrun "bash /var/xdrago/move_sql.sh"
          wait
          _msg "INFO: ${_DB_SERVER} server restart completed"
        fi
        _check_mysql_version
        if [ "${_DB_V}" = "5.7" ] || [ "${_DB_SERIES}" = "5.7" ]; then
          # Replication standby: mysql.* is replicated content, and the heal
          # below is binlogged DDL (CREATE USER / mysqlcheck / ALTER) that
          # would mint errant own-UUID GTIDs on the replica -- the flush-hosts
          # class. Empty probe = heal skipped; the active runs the same heal
          # and replication carries it. The SET GLOBAL tuning below stays.
          if [ -e "/root/.standby.cnf" ]; then
            _CHECK_EXISTS=""
          else
            _CHECK_EXISTS=$(mysql -u root -e "SELECT EXISTS(SELECT 1 FROM mysql.user WHERE user = 'drandom_2test')" | grep "0" 2>&1)
          fi
          if [[ "${_CHECK_EXISTS}" =~ "0" ]]; then
            _CHECK_REPAIR=$(mysql -u root -e "CREATE USER IF NOT EXISTS 'drandom_2test'@'localhost';" 2>&1)
            if [ "${_DEBUG_MODE}" = "YES" ]; then
              echo _CHECK_REPAIR 1 ${_CHECK_REPAIR}
            fi
            if [[ "${_CHECK_REPAIR}" =~ "corrupted" ]]; then
              mysqlcheck -u root -A --auto-repair --silent
              mysql_upgrade -u root --force
              mysql -u root -e "ALTER TABLE mysql.user DROP COLUMN default_role;"
              mysql -u root -e "ALTER TABLE mysql.user DROP COLUMN is_role;"
              mysql -u root -e "ALTER TABLE mysql.user DROP COLUMN max_statement_time;"
              mysql_upgrade -u root --force
            fi
            _CHECK_REPAIR=$(mysql -u root -e "CREATE USER IF NOT EXISTS 'drandom_2test'@'localhost';" 2>&1)
            if [ "${_DEBUG_MODE}" = "YES" ]; then
              echo _CHECK_REPAIR 2 ${_CHECK_REPAIR}
            fi
          fi
          mysql -u root -e "SET GLOBAL innodb_flush_log_at_trx_commit=2;" &> /dev/null
          mysql -u root -e "SET GLOBAL innodb_flush_log_at_timeout=1;" &> /dev/null
          mysql -u root -e "SET GLOBAL innodb_stats_on_metadata=0;" &> /dev/null
          rm -f /etc/mysql/conf.d/mysqldump.cnf
        fi
      fi
    fi
  fi
}

_sysctl_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sysctl_update"
  fi
  # Check if conntrack is available
  if ! command -v conntrack &> /dev/null; then
    _apt_clean_update
    _mrun "${_INITINS} conntrack"
  fi
  # Check if tcpdump is available
  if ! command -v tcpdump &> /dev/null; then
    _apt_clean_update
    _mrun "${_INITINS} tcpdump"
  fi
  # Check if traceroute is available
  if ! command -v traceroute &> /dev/null; then
    _apt_clean_update
    _mrun "${_INITINS} traceroute"
  fi
  if [ "${_NO_SYSCTL_UPDATE}" != "YES" ] \
    && [ ! -e "/root/.no.sysctl.update.cnf" ] \
    && [ ! -e "${_pthLog}/sysctl.conf-${_xSrl}-${_X_VERSION}-${_NOW}.log" ]; then
    cp -af /etc/sysctl.conf \
      ${_vBs}/dragon/t/sysctl.conf-pre-${_xSrl}-${_X_VERSION}-${_NOW} &> /dev/null
    # The file lets Chromium run without user namespaces, which this
    # sysctl.conf refuses: laid on every pass that applies it, since an OS
    # upgrade chain's passes skip _if_install_chromium.
    if [ -d "/etc/chromium.d" ] && [ -e "${_locCnf}/var/chromium.d.boa-sandbox" ]; then
      install -o root -g root -m 644 "${_locCnf}/var/chromium.d.boa-sandbox" /etc/chromium.d/boa-sandbox
    fi
    if [ -e "${_locCnf}/var/sysctl.conf" ]; then
      cp -af ${_locCnf}/var/sysctl.conf /etc/sysctl.conf
    fi
    if [ -e "/etc/security/limits.conf" ]; then
      _IF_NF=$(grep '2097152' /etc/security/limits.conf 2>&1)
      if [ ! -z "${_IF_NF}" ]; then
        sed -i "s/.*2097152.*//g" /etc/security/limits.conf
        wait
      fi
      _IF_NF=$(grep '524288' /etc/security/limits.conf 2>&1)
      if [ -z "${_IF_NF}" ]; then
        echo "*         hard    nofile      524288"  >> /etc/security/limits.conf
        echo "*         soft    nofile      524288"  >> /etc/security/limits.conf
        echo "root      hard    nofile      1048576" >> /etc/security/limits.conf
        echo "root      soft    nofile      1048576" >> /etc/security/limits.conf
      fi
      _IF_NF=$(grep '65556' /etc/security/limits.conf 2>&1)
      if [ -z "${_IF_NF}" ]; then
        echo "*         hard    nproc       65556"   >> /etc/security/limits.conf
        echo "*         soft    nproc       65556"   >> /etc/security/limits.conf
      fi
    fi
    if [ -e "/boot/grub/grub.cfg" ] || [ -e "/boot/grub/menu.lst" ]; then
      #echo never > /sys/kernel/mm/transparent_hugepage/enabled
      if [ -e "/etc/sysctl.conf" ]; then
        sysctl -p /etc/sysctl.conf &> /dev/null
      fi
    else
      if [ -e "/etc/sysctl.conf" ]; then
        sysctl -p /etc/sysctl.conf &> /dev/null
      fi
    fi
    if [ -e "/etc/default/nginx" ]; then
      _IF_ULNX=$(grep '524288' /etc/default/nginx 2>&1)
      if [ -z "${_IF_ULNX}" ]; then
        sed -i "s/^ULIMIT=.*//gi" /etc/default/nginx
        wait
        echo ULIMIT=\"-n 524288\" >> /etc/default/nginx
        ulimit -n 524288 &> /dev/null
        _mrun "service nginx restart"
      fi
    fi
    if [ -e "/etc/security/limits.d" ] \
      && [ ! -e "/etc/security/limits.d/valkey.conf" ]; then
      echo "sshd soft nofile 524288" > /etc/security/limits.d/sshd.conf
      echo "sshd hard nofile 999999" >> /etc/security/limits.d/sshd.conf
      echo "valkey soft nofile 65535" > /etc/security/limits.d/valkey.conf
      echo "valkey hard nofile 524288" >> /etc/security/limits.d/valkey.conf
      echo "nginx soft nofile 524288" > /etc/security/limits.d/nginx.conf
      echo "nginx hard nofile 999999" >> /etc/security/limits.d/nginx.conf
      echo "jetty9 soft nofile 65535" > /etc/security/limits.d/jetty9.conf
      echo "jetty9 hard nofile 524288" >> /etc/security/limits.d/jetty9.conf
      echo "solr7 soft nofile 65535" > /etc/security/limits.d/solr7.conf
      echo "solr7 hard nofile 524288" >> /etc/security/limits.d/solr7.conf
      echo "solr9 soft nofile 65535" > /etc/security/limits.d/solr9.conf
      echo "solr9 hard nofile 524288" >> /etc/security/limits.d/solr9.conf
      echo "@www-data soft nofile 65535" > /etc/security/limits.d/www.conf
      echo "@www-data hard nofile 524288" >> /etc/security/limits.d/www.conf
      if [ -e "/etc/init.d/valkey-server" ]; then
        _mrun "service valkey-server restart"
      fi
      _mrun "service nginx restart"
      _mrun "service ssh restart"
      _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
      for e in ${_PHP_V}; do
        if [ -e "/etc/init.d/php${e}-fpm" ]; then
          _php_fpm_reload_say "${e}"
        fi
      done
    fi
    touch ${_pthLog}/sysctl.conf-${_xSrl}-${_X_VERSION}-${_NOW}.log
  fi
}

_apticron_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _apticron_update"
  fi
  _aPc="/etc/apticron/apticron.conf"
  if [ -e "/usr/sbin/apticron" ]; then
    if [ -e "/usr/lib/apticron/apticron.conf" ] && [ ! -e "${_aPc}" ]; then
      cp -a /usr/lib/apticron/apticron.conf ${_aPc}
    fi
    if [ -e "${_aPc}" ]; then
      _APTICRON_TEST=$(grep "NOTIFY_HOLDS" ${_aPc} 2>&1)
      if [[ "${_APTICRON_TEST}" =~ "NOTIFY_HOLDS" ]]; then
        sed -i "s/^NOTIFY_HOLDS=.*/NOTIFY_HOLDS=\"0\"/g" ${_aPc}
        sed -i "s/notify@omega8.cc/${_MY_EMAIL}/g" ${_aPc}
        sed -i "s/^EMAIL=.*/EMAIL="${_MY_EMAIL}"/g" ${_aPc}
      else
        _mrun "apt-get remove apticron -y --purge --auto-remove -qq"
        _mrun "apt-get install apticron ${_aptYesUnth}"
        sed -i "s/^NOTIFY_HOLDS=.*/NOTIFY_HOLDS=\"0\"/g" ${_aPc}
        sed -i "s/notify@omega8.cc/${_MY_EMAIL}/g" ${_aPc}
        sed -i "s/^EMAIL=.*/EMAIL="${_MY_EMAIL}"/g" ${_aPc}
      fi
    fi
    _barUpv="${_tRee}"
    sed -i "s/aptitude full-upgrade/barracuda up-${_barUpv} system/g" /usr/sbin/apticron
      wait
    sed -i "s/apt-get dist-upgrade/barracuda up-${_barUpv} system/g" /usr/sbin/apticron
      wait
    sed -i "s/barracuda up-${_tRee}.*/barracuda up-${_barUpv} system/g" /usr/sbin/apticron
  fi
}
