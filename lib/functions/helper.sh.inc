
export _tRee=pro

_if_hosted_sys() {
  if [ -e "/root/.host8.cnf" ] \
    || [[ "${_hName}" =~ ".aegir.cc"($) ]]; then
    _hostedSys=YES
  else
    _hostedSys=NO
  fi
}

#
# Client mail on a test box. While /data/conf/client_mail_hold.txt exists,
# mail BOA would send an account's client goes to the one address it holds
# instead, its subject noting who would have been mailed; a file that anyone
# but root can write, or that does not hold exactly one plain address, stops
# that mail (fail closed) with one line saying why. Read through one handle
# opened without following a link or blocking on a FIFO, and only while it
# is a regular file of root's, not writable by group or others, with a
# single link, 1 KiB at most (_MAIL_HOLD_PL: status 2 gone, 3 not root's or
# writable by others, 4 any other shape, 5 not one plain address). $1 = the
# client recipients (words). Sets _MAIL_HOLD_RCPT, the recipients to use, and
# _MAIL_HOLD_SFX, the note for the subject; status 1: send none. Without the
# file they are $1 and empty. One copy in each tool that mails a client.
# shellcheck disable=SC2016
_MAIL_HOLD_PL='use Fcntl; sysopen(my $h, $ARGV[0], O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or exit($!{ENOENT} ? 2 : 4); my @s = stat($h); exit 4 unless @s; exit 3 unless $s[4] == 0 && !($s[2] & 022); exit 4 unless -f _ && $s[3] == 1 && $s[7] <= 1024; my ($d, $r) = (""); while ($r = sysread($h, my $c, 1025)) { $d .= $c; exit 4 if length($d) > 1024; } exit 4 unless defined $r; $d =~ /\A\s*([A-Za-z0-9_][A-Za-z0-9._%+=\x27-]*\@[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?)\s*\z/ or exit 5; print $1; exit 0'
_client_mail_hold() {
  local _f="/data/conf/client_mail_hold.txt" _a _rc _to _q="'"
  _MAIL_HOLD_RCPT="${1}"
  _MAIL_HOLD_SFX=""
  [ -e "${_f}" ] || [ -L "${_f}" ] || return 0
  [ -n "${1//[[:space:]]/}" ] || return 0
  _to="$(printf '%s' "${1//\\\@/@}" | tr -s '[:space:]' ' ' \
    | LC_ALL=C tr -cd "A-Za-z0-9._%+=@${_q} -" | cut -c1-200)"
  _to="${_to# }"
  _to="${_to% }"
  _to="${_to:-?}"
  _a="$(perl -e "${_MAIL_HOLD_PL}" "${_f}" 2> /dev/null)"
  _rc=$?
  case "${_rc}" in
    0)
      _MAIL_HOLD_RCPT="${_a}"
      _MAIL_HOLD_SFX=" [held for ${_to}]"
      return 0
      ;;
    2)
      return 0
      ;;
    3)
      echo "ALRT: ${_f} is not root's, or group or others can write it, and cannot be trusted: client mail for ${_to} not sent"
      ;;
    5)
      echo "ALRT: ${_f} does not hold exactly one plain address: client mail for ${_to} not sent"
      ;;
    *)
      echo "ALRT: ${_f} is not a regular file of one link, 1 KiB at most, that this run can read: client mail for ${_to} not sent"
      ;;
  esac
  _MAIL_HOLD_RCPT=""
  return 1
}
#
# The operator copy (Bcc) of a client mail _client_mail_hold let through.
# $1 = the copy address, $2 = the client recipients given to the hold. Sets
# _MAIL_HOLD_COPY to $1, or to nothing while the hold is on and a word of $1
# names one of those client addresses: an instance's admin address travels
# with the account and can be its client's own. Words split at blanks and
# commas, compared without backslashes and case.
_client_mail_copy() {
  local _c _w IFS=$' \t\n'
  local -a _ws
  _MAIL_HOLD_COPY="${1}"
  [ -n "${_MAIL_HOLD_SFX}" ] || return 0
  _c=" $(printf '%s' "${2//\\/}" | tr -s ',[:space:]' ' ' \
    | LC_ALL=C tr 'A-Z' 'a-z') "
  read -r -a _ws <<< "$(printf '%s' "${1//\\/}" | tr -s ',[:space:]' ' ' \
    | LC_ALL=C tr 'A-Z' 'a-z')"
  for _w in "${_ws[@]}"; do
    if [[ "${_c}" == *" ${_w} "* ]]; then
      _MAIL_HOLD_COPY=""
      return 0
    fi
  done
  return 0
}

###
### Noticeable messages
###
_msg() {
  echo "BOA [$(date +%T)] ==> $*"
}

###
### Simple prompt
###
_prompt_yes_no() {
if [ "${_AUTOPILOT}" = "YES" ]; then
  return 0
else
  while true; do
    printf "$* [Y/n] "
    read _answer
    if [ -z "${_answer}" ]; then
      return 0
    fi
    case ${_answer} in
      [Yy]|[Yy][Ee][Ss])
        return 0
        ;;
      [Nn]|[Nn][Oo])
        return 1
        ;;
      *)
        echo "Please answer yes or no"
        ;;
    esac
  done
fi
}

#
# Prompt to confirm choice.
_prompt_confirm_choice() {
  read -p "$1 [$2]:" _CONFIRMED_ANSWER
  if [ -z "${_CONFIRMED_ANSWER}" ]; then
    _CONFIRMED_ANSWER=$2
  fi
}

#
# Not supported virtualization system.
_not_supported_virt() {
  echo
  echo "=== OOPS! ==="
  echo
  echo "You are running not supported virtualization system:"
  echo "  $1"
  echo
  echo "If you wish to try BOA on this system anyway,"
  echo "please create an empty control file:"
  echo "  /root/.allow.any.virt.cnf"
  echo
  echo "Please be aware that it may not work at all,"
  echo "or you can experience errors breaking BOA."
  echo
  echo "WARNING! BOA IS NOT DESIGNED TO RUN DIRECTLY ON A BARE METAL."
  echo "WARNING! IT IS VERY DANGEROUS AND THUS EXTREMELY BAD IDEA!"
  echo "WARNING! You are free to experiment but don't expect *ANY* support."
  echo
  echo "BOA is known to work well on:"
  echo
  echo " * Linux Containers (LXC)"
  echo " * Linux KVM guest"
  echo " * Microsoft Hyper-V"
  echo " * OpenVZ Containers"
  echo " * Parallels guest"
  echo " * Red Hat KVM guest"
  echo " * VirtualBox guest"
  echo " * VMware ESXi guest (but excluding vCloud Air)"
  echo " * VServer guest"
  echo " * Xen guest fully virtualized (HVM)"
  echo " * Xen guest"
  echo " * Xen paravirtualized guest domain"
  echo
  echo "Bye"
  echo
  _clean_pid_exit _not_supported_virt_a
}

#
# Not supported OS.
_not_supported_os() {
  echo
  echo "=== OOPS! ==="
  echo
  echo "It is not any supported Devuan or Debian version."
  echo
  echo "You need Devuan Daedalus (recommended) or Debian Bookworm first."
  echo
  echo "Bye"
  echo
  _clean_pid_exit _not_supported_os_a
}

#
# Show only clean _msg and write details and errors to separate logs.
# Wait (up to twenty minutes) for the dpkg/apt locks to be free. A converted
# box keeps its image's unattended-upgrades and apt daily cron, and any of
# them holding the lock made an install below fail with "Could not get
# lock", an error _mrun keeps off the console -- packages then went silently
# missing on chimaera and the source builds died later without them.
# 0 when some process holds one of the dpkg/apt lock files. fuser (psmisc)
# is not on every fresh image, so fall back to a /proc scan of open files.
_apt_lock_held() {
  local _l _fd
  if command -v fuser > /dev/null 2>&1; then
    fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock > /dev/null 2>&1
    return $?
  fi
  for _fd in /proc/[0-9]*/fd/*; do
    _l="$(readlink "${_fd}" 2> /dev/null)" || continue
    case "${_l}" in
      /var/lib/dpkg/lock-frontend|/var/lib/dpkg/lock|/var/lib/apt/lists/lock) return 0 ;;
    esac
  done
  return 1
}

_apt_lock_wait() {
  local _i=0
  while _apt_lock_held; do
    _i=$((_i + 1))
    if [ "${_i}" -eq 1 ] && [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "WAIT: another package manager holds the dpkg/apt lock, waiting for it..."
    fi
    if [ "${_i}" -ge "${_APT_LOCK_WAIT_MAX:-240}" ]; then
      _msg "WARN: the dpkg/apt lock is still held after $((_i * 5)) seconds; continuing without it"
      break
    fi
    sleep 5
  done
  return 0
}

_mrun() {
  # Accept everything as one shell command string:
  #      _mrun "${_INSTAPP} xfonts-75dpi xfonts-base"
  #   or _mrun 'apt-get update -qq && dpkg --configure -a || true'
  local _cmd="$*"
  if [ -z "${_cmd}" ]; then
    return 0
  fi
  case "${_cmd}" in
    *apt-get*|*aptitude*|*aptfast*|*"dpkg "*)
      _apt_lock_wait
      ;;
  esac
  # stdout -> info log (silent on console)
  # stderr -> error log (silent on console)
  if [ -n "${_LOG_INFO}" ] && [ -n "${_LOG_ERRR}" ]; then
    bash -c -- "${_cmd}" \
      > >(tee -a "${_LOG_INFO}" >/dev/null) \
      2> >(tee -a "${_LOG_ERRR}" >/dev/null)
  else
    # silent output + no logging
    bash -c -- "${_cmd}" &> /dev/null
  fi
  return 0
}

#
# Reload PHP-FPM version $1 (its digits), and say so in one line when its init
# script refuses: it sends no reload on a config that would end the master, nor
# while another version still serves a socket of its pools once its wait is
# over, and the master keeps serving on what it read. _mrun keeps a command's
# output off the console and always returns 0, so a pass would end without a
# word about it. A reload that waited for a socket and then went through says
# nothing. The output goes to the info log as _mrun's does. A pass reloads every
# version in its PHP step and again in its init step, so a version is said once
# a pass (_PHP_FPM_REFUSED_SAID); each refusal is still in the info log.
_php_fpm_reload_say() {
  local _out _l _r
  _out=$(service "php${1}-fpm" reload 2>&1)
  [ -n "${_LOG_INFO}" ] && printf '%s\n' "${_out}" >> "${_LOG_INFO}"
  case "${_out}" in
    *" refused: "*) ;;
    *) return 0 ;;
  esac
  case " ${_PHP_FPM_REFUSED_SAID} " in
    *" ${1} "*) return 1 ;;
  esac
  _PHP_FPM_REFUSED_SAID="${_PHP_FPM_REFUSED_SAID} ${1}"
  _r="${_out#* refused: }"
  _r="${_r%%, the running master*}"
  _l=$(printf '%s\n' "${_out}" | grep -m1 'ERROR:' | sed -E 's/^\[[^]]*\][[:space:]]*//' | cut -c1-300)
  _msg "ALRT: PHP ${1:0:1}.${1:1:1} FPM was not reloaded, its running master keeps the config it read: ${_l:-${_r}}"
  return 1
}

# Devuan's merged <suite>-security hands the Debian-built packages to
# deb.debian.org, which stops serving a pool once the matching Debian LTS ends
# while the index still lists the files; apt then aborts the whole upgrade on
# the 404s and a codename hop upgrades nothing. Run the apt-get verb once with
# its output kept; when it died on such a pool, drop that stanza from
# sources.list, refresh and say so. The callers' usual _mrun passes follow.
_apt_run_heal_dead_security_pool() {
  local _verb_args="$*" _outf="/var/opt/apt-hop-run.out" _dead
  _apt_lock_wait
  if bash -c -- "apt-get ${_verb_args}" > "${_outf}" 2>&1; then
    rm -f "${_outf}"
    return 0
  fi
  [ -n "${_LOG_INFO}" ] && cat "${_outf}" >> "${_LOG_INFO}"
  _dead=""
  if grep -q '404' "${_outf}"; then
    _dead=$(grep -oE '^Err:[0-9]+ [^ ]+ [a-z]+-security' "${_outf}" | awk '{print $3}' | sort -u | head -1)
  fi
  rm -f "${_outf}"
  [ -n "${_dead}" ] || return 0
  _msg "NOTE: the ${_dead} pool is not served any more; the upgrade continues without it"
  sed -i "/ ${_dead} /d" /etc/apt/sources.list
  _mrun "apt-get update --allow-insecure-repositories"
  return 0
}

#
# Timestamped snapshot of a key config file into the dragon config store
# BEFORE any in-place rewrite. Only ever copies -- never alters the original.
# No-op on missing/empty source. Every file snapshotted during a single
# Barracuda/Octopus run shares one human-readable subdir, so a rollback set
# stays grouped: ${_vBs}/dragon/config/YYYY-MM-DD_HH-MM-SS/<file>. The store is
# a low-volume, high-value permanent archive -- excluded from all retention
# (see tools/system/night/90-global-post.sh). Any legacy flat *-pre-* files
# left loose at the top level are swept once into config/archive/. Kept in the
# shared helper because Octopus does not source sql. The standalone auto* bin
# tools inline the same subdir scheme (no shared include).
_backup_to_dragon() {
  local _src="${1}"
  [ -s "${_src}" ] || return 0
  local _cfg="${_vBs:-/var/backups}/dragon/config"
  local _bn="${_src##*/}"
  # First call this run: pick one subdir, sweep legacy loose files aside, lock down.
  if [ -z "${_DRAGON_RUN_DIR:-}" ]; then
    local _stamp
    _stamp=$(date +%Y-%m-%d_%H-%M-%S 2>/dev/null)
    [ -n "${_stamp}" ] || _stamp="snapshot-${_xSrl:-0}"
    _DRAGON_RUN_DIR="${_cfg}/${_stamp}"
    mkdir -p "${_cfg}/archive" "${_DRAGON_RUN_DIR}" 2>/dev/null
    find "${_cfg}" -maxdepth 1 -type f -exec mv -f {} "${_cfg}/archive/" \; 2>/dev/null
    chmod 0700 "${_cfg}" "${_cfg}/archive" "${_DRAGON_RUN_DIR}" 2>/dev/null
  fi
  # Preserve the earliest (pristine) copy; never overwrite it later in the run.
  [ -e "${_DRAGON_RUN_DIR}/${_bn}" ] \
    || cp -a "${_src}" "${_DRAGON_RUN_DIR}/${_bn}" 2>/dev/null
  return 0
}

#
# Remove dangerous stuff from the string.
_acct_group() {
  # Group that owns an account's tree. Derived, never a literal: an account
  # converted to a private primary group named after itself gets that group,
  # everything else (an unconverted box, root, www-data, an adopted odd
  # group) falls back to 'users' -- so a tool landing on an unconverted or
  # half-converted box leaves it exactly as it is today. Box-wide paths
  # (/data/conf, /data/u, the shared cores) keep _USRG and never use this.
  # $1 = account name (oN, oN.ftp, oN.<sub>) or a path under /data/disk/<oN>
  # or /var/aegir (the master keeps 'users' in this phase).
  local _a="${1}" _g
  case "${_a}" in
    /var/aegir|/var/aegir/*|aegir|root|www-data) echo "users"; return 0 ;;
    /data/disk/*) _a="${_a#/data/disk/}"; _a="${_a%%/*}" ;;
    */*) echo "users"; return 0 ;;
  esac
  _a="${_a%%.*}"
  [ -n "${_a}" ] || { echo "users"; return 0; }
  _g=$(id -gn "${_a}" 2> /dev/null)
  [ "${_g}" = "${_a}" ] || _g="users"
  echo "${_g}"
}

_web_group_state() {
  # The account's own web group, wg-<account>, derived on the box and never
  # taken from argv or a cnf: the group its pools, backend user and shell
  # users share for its web paths once the account is converted to it.
  # Prints "<state> <gid> <group>", "none - -" when there is no such group
  # (the record is root's: run as another user, converted reads as held):
  #   none       no group of that name
  #   foreign    the group exists, but an identity outside the account holds
  #              it too: never joined nor written to unless root's record
  #              names its gid at phase A or B (_web_group, _web_group_conv);
  #              claim passes still leave its paths alone (taking them would
  #              cut the pools off)
  #   held       the group exists and only this account's identities hold it:
  #              claim passes leave its paths alone, new identities join it
  #   converted  and root's record names that gid: writers use the group
  #   phaseb     and the record says the identities have left www-data
  # The record is /root/.<account>.web-group.txt, "wg-<account> gid=<n>
  # phase=<A|B> ...", root's own file outside the account tree, so neither
  # the account nor a copy or restore of its tree can make or move it.
  # $1 = account name, one of its identities (oN.ftp, oN.<sub>, oN.web,
  # oN.NN.web), or a path under /data/disk/<oN>, /home/<oN>.*, the account's
  # gems or npm tree, or its store on attached storage
  # (/mnt/<m>/files/<oN>/static/files).
  local _a="${1}" _e _gid _u _r _rg="" _rgid="" _rph="" IFS=$' \t\n'
  # a path is read as written (an alias the account wrote can carry "..",
  # "." or "//"): normalised by text alone, never through a link, first
  case "${_a}" in
    */*) _a=$(realpath -m -s -- "${_a}" 2> /dev/null) || { echo "none - -"; return 0; } ;;
  esac
  case "${_a}" in
    /data/disk/*) _a="${_a#/data/disk/}"; _a="${_a%%/*}" ;;
    /home/*) _a="${_a#/home/}"; _a="${_a%%/*}" ;;
    /opt/user/gems/*|/opt/user/npm/*) _a="${_a#/opt/user/*/}"; _a="${_a%%/*}" ;;
    /mnt/*/files/*/static/files|/mnt/*/files/*/static/files/*)
      _a="${_a#/mnt/}"; _a="${_a#*/files/}"; _a="${_a%%/*}" ;;
    */*) echo "none - -"; return 0 ;;
  esac
  _a="${_a%%.*}"
  case "${_a}" in
    ""|all|aegir|root|www-data|wg-*|*[!a-z0-9-]*) echo "none - -"; return 0 ;;
  esac
  _e=$(getent group "wg-${_a}" 2> /dev/null) || { echo "none - -"; return 0; }
  _gid=$(printf '%s' "${_e}" | cut -d: -f3)
  case "${_gid}" in
    ""|*[!0-9]*) echo "none - -"; return 0 ;;
  esac
  # every holder of the gid: members of each group entry carrying it (a
  # second entry can share the number) and every user with it as primary
  for _u in $(getent group | awk -F: -v g="${_gid}" '$3 == g { print $4 }' | tr ',' ' ') \
    $(getent passwd | awk -F: -v g="${_gid}" '$4 == g { print $1 }'); do
    [[ "${_u}" =~ ^${_a}(\.[a-z0-9]+(-dev)?|\.[0-9]+\.web)?$ ]] \
      || { echo "foreign ${_gid} wg-${_a}"; return 0; }
  done
  _r="/root/.${_a}.web-group.txt"
  if [ -f "${_r}" ] && [ ! -L "${_r}" ] \
    && [ "$(stat -c %u -- "${_r}" 2> /dev/null)" = "0" ]; then
    read -r _rg _rgid _rph _ < "${_r}" || :
  fi
  if [ "${_rg}" != "wg-${_a}" ] || [ "${_rgid}" != "gid=${_gid}" ]; then
    echo "held ${_gid} wg-${_a}"
  elif [ "${_rph}" = "phase=B" ]; then
    echo "phaseb ${_gid} wg-${_a}"
  elif [ "${_rph}" = "phase=A" ]; then
    echo "converted ${_gid} wg-${_a}"
  else
    echo "held ${_gid} wg-${_a}"
  fi
}

_web_group() {
  # The group a root writer gives an account's web paths (files/, private/,
  # settings.php and the like): wg-<account> once the account is converted,
  # www-data otherwise, as always. Until the record says converted every
  # identity of the account still holds www-data (a conversion grants the web
  # group first and a revert gives www-data back before it moves any path),
  # so www-data is the old state, never an outage. Callers write
  # "${_owner}${_wg:+:${_wg}}": a missing helper, an empty answer, changes no
  # group and never hands a path to a login group. Run as any user but root,
  # which cannot read root's record, a held group answers empty: the group
  # each path has is kept. A converted account's group that an identity
  # outside the account has come to hold too (foreign) still answers
  # wg-<account> to root while root's record names that gid at phase A or
  # B: the account's pools read its paths through that group, at phase B
  # through it alone, so www-data there would take them away. $1 as
  # _web_group_state.
  local _s _r _rg="" _rgid="" _rph="" IFS=$' \t\n'
  _s=$(_web_group_state "${1}")
  case "${_s%% *}" in
    converted|phaseb) echo "${_s##* }" ;;
    held) [ "$(id -u)" = "0" ] && echo "www-data" || echo "" ;;
    foreign)
      _r="/root/.${_s##* wg-}.web-group.txt"
      if [ "$(id -u)" = "0" ] && [ -f "${_r}" ] && [ ! -L "${_r}" ] \
        && [ "$(stat -c %u -- "${_r}" 2> /dev/null)" = "0" ]; then
        read -r _rg _rgid _rph _ < "${_r}" || :
      fi
      if [ "${_rg}" = "${_s##* }" ] && [ "${_rgid}" = "gid=$(printf '%s' "${_s}" | cut -d' ' -f2)" ] \
        && { [ "${_rph}" = "phase=A" ] || [ "${_rph}" = "phase=B" ]; }; then
        echo "${_rg}"
      else
        echo "www-data"
      fi
      ;;
    *) echo "www-data" ;;
  esac
}

_web_group_conv() {
  # The account's web group and its phase, "wg-<account> A" or "wg-<account>
  # B", once the account is converted onto that group; nothing otherwise:
  # converted and phaseb as _web_group_state reads them, and a group an
  # identity outside the account has come to hold too (foreign) while
  # root's record names its current gid at phase A or B, read as root (the
  # rule _web_group follows). The listings in the group and the pool line
  # follow it, so an identity made while the name is held joins the group
  # its paths are in. $1 as _web_group_state; $2, when given, the line that
  # read printed for $1 (no second read).
  local _s="${2:-}" _r _rg="" _rgid="" _rph="" IFS=$' \t\n'
  [ -n "${_s}" ] || _s=$(_web_group_state "${1}")
  case "${_s%% *}" in
    converted) echo "${_s##* } A" ;;
    phaseb) echo "${_s##* } B" ;;
    foreign)
      _r="/root/.${_s##* wg-}.web-group.txt"
      if [ "$(id -u)" = "0" ] && [ -f "${_r}" ] && [ ! -L "${_r}" ] \
        && [ "$(stat -c %u -- "${_r}" 2> /dev/null)" = "0" ]; then
        read -r _rg _rgid _rph _ < "${_r}" || :
      fi
      if [ "${_rg}" = "${_s##* }" ] && [ "${_rgid}" = "gid=$(printf '%s' "${_s}" | cut -d' ' -f2)" ]; then
        case "${_rph}" in
          phase=A) echo "${_rg} A" ;;
          phase=B) echo "${_rg} B" ;;
        esac
      fi
      ;;
  esac
  return 0
}

_web_group_rb() {
  # "rb" when the account's record says phase B (_web_group_state phaseb,
  # or foreign while the record names the group's current gid: the
  # _web_group_conv rule) and carries the fourth field rb=1: a rollback of
  # phase B was cut short, so the record says B only because the pools may
  # still lack www-data, and no share check has passed since. Empty
  # otherwise. The pool line is left out while it stands and the account's
  # shell user is still listed in www-data. $1 as _web_group_state.
  local _s _a _r _rg="" _rgid="" _rph="" _rtk="" IFS=$' \t\n'
  _s=$(_web_group_state "${1}")
  case "${_s%% *}" in
    phaseb|foreign) ;;
    *) return 0 ;;
  esac
  _a="${_s##* }"
  _a="${_a#wg-}"
  _r="/root/.${_a}.web-group.txt"
  if [ -f "${_r}" ] && [ ! -L "${_r}" ] \
    && [ "$(stat -c %u -- "${_r}" 2> /dev/null)" = "0" ]; then
    read -r _rg _rgid _rph _rtk _ < "${_r}" || :
  fi
  if [ "${_rg}" = "${_s##* }" ] && [ "${_rgid}" = "gid=$(printf '%s' "${_s}" | cut -d' ' -f2)" ] \
    && [ "${_rph}" = "phase=B" ] && [ "${_rtk}" = "rb=1" ]; then
    echo "rb"
  fi
  return 0
}
_master_web_group() {
  # The master's own web group, wg-aegir, the way _web_group_state reads an
  # account's: "<state> <gid> wg-aegir", "none - -" when there is none. Its
  # holders are aegir and the master pool users wwwNN; anyone else holding
  # it makes it foreign. The record is /root/.aegir.web-group.txt, root's
  # own file, "wg-aegir gid=<n> phase=<A|B> ...".
  local _e _gid _u _r _rg="" _rgid="" _rph="" IFS=$' \t\n'
  _e=$(getent group wg-aegir 2> /dev/null) || { echo "none - -"; return 0; }
  _gid=$(printf '%s' "${_e}" | cut -d: -f3)
  case "${_gid}" in
    ""|*[!0-9]*) echo "none - -"; return 0 ;;
  esac
  for _u in $(getent group | awk -F: -v g="${_gid}" '$3 == g { print $4 }' | tr ',' ' ') \
    $(getent passwd | awk -F: -v g="${_gid}" '$4 == g { print $1 }'); do
    [[ "${_u}" =~ ^(aegir|www[0-9][0-9])$ ]] \
      || { echo "foreign ${_gid} wg-aegir"; return 0; }
  done
  _r="/root/.aegir.web-group.txt"
  if [ -f "${_r}" ] && [ ! -L "${_r}" ] \
    && [ "$(stat -c %u -- "${_r}" 2> /dev/null)" = "0" ]; then
    read -r _rg _rgid _rph _ < "${_r}" || :
  fi
  if [ "${_rg}" != "wg-aegir" ] || [ "${_rgid}" != "gid=${_gid}" ]; then
    echo "held ${_gid} wg-aegir"
  elif [ "${_rph}" = "phase=B" ]; then
    echo "phaseb ${_gid} wg-aegir"
  elif [ "${_rph}" = "phase=A" ]; then
    echo "converted ${_gid} wg-aegir"
  else
    echo "held ${_gid} wg-aegir"
  fi
}
_master_web_group_rb() {
  # "rb" when the master's record says phase B (_master_web_group phaseb,
  # or foreign while the record names wg-aegir's current gid: the
  # _master_web_group_conv rule) and carries the fourth field rb=1 (a
  # rollback of its phase B cut short), empty otherwise: the master pool
  # line group = wwwNN is then left out, whatever W says.
  local _s _rg="" _rgid="" _rph="" _rtk="" IFS=$' \t\n'
  _s=$(_master_web_group)
  case "${_s%% *}" in
    phaseb|foreign) ;;
    *) return 0 ;;
  esac
  if [ -f /root/.aegir.web-group.txt ] && [ ! -L /root/.aegir.web-group.txt ] \
    && [ "$(stat -c %u -- /root/.aegir.web-group.txt 2> /dev/null)" = "0" ]; then
    read -r _rg _rgid _rph _rtk _ < /root/.aegir.web-group.txt || :
  fi
  if [ "${_rg}" = "wg-aegir" ] && [ "${_rgid}" = "gid=$(printf '%s' "${_s}" | cut -d' ' -f2)" ] \
    && [ "${_rph}" = "phase=B" ] && [ "${_rtk}" = "rb=1" ]; then
    echo "rb"
  fi
  return 0
}

#
# An account owns its static/control (and oN owns the rest of /data/disk/oN),
# so it can put a link or a FIFO at any name there, or turn static/control
# itself into a link. Root touches those names only through these: the ltd
# worker's rule, one copy here for the barracuda and octopus runs.
#
# Run "$@" inside the real directory $1, never one reached through a link an
# account planted on the way. Below /home and /data/disk (root's) every name
# on the path must be a real directory; elsewhere the last name is checked
# against its resolved parent. Once entered, ./name stays in that directory
# whatever is swapped.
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
# Dev-server tracing used by both the master and the satellite paths; it lived
# in the satellite include only, which the master never sources.
_debug_proc() {
  if [ -e "/root/.dev.server.cnf" ]; then
    _msg "DBLS: `ls -la /usr/bin/sh`"
    _msg "DBLS: `ls -la /bin/sh`"
    _msg "DBLS: `ls -la /run/octopus_install_run.pid`"
    # the account's own .tmp/cache: listed only inside the real directory
    [ -e "/data/disk/${_USER}/.tmp/cache" ] \
      && _msg "DBLS: $(_acct_in_real_dir "/data/disk/${_USER}/.tmp/cache" ls -la .)"
  fi
}

# ./$1 in the current (pinned) directory: never through a link, never blocked
# on a FIFO, at most 1 MiB. Empty for anything else.
_acct_read_here() {
  timeout 10 dd if="./${1}" iflag=nofollow,nonblock,fullblock \
    bs=1048576 count=1 status=none 2> /dev/null
}
# $2 in the real directory $1, read as _acct_read_here reads it.
_acct_read_in() {
  _acct_in_real_dir "${1}" _acct_read_here "${2}"
}
#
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
# An account's static/control is taken only as its own. Every other
# account's .ftp login is in the box-wide group, which an account not yet on
# its own group still has on static/ and on what its login makes there, so
# such a login could put a directory of its own at control/, or a file of
# its own in a group-writable directory below it, for root to act on as the
# account's. A name is taken only when it, the directory it is in and every
# directory above that up to / are root's or one of the account's
# identities' (the uids given second, _acct_walk_uids, with the account's
# recorded removed identities); otherwise it reads as not there. Status 0 taken, 2 no
# such name in a place of the account's, 1 refused.
#   e  the name exists (lstat; a link of the account's only when it leads
#      somewhere) and is the account's
#   r  the name's bytes through one handle opened without following a
#      link or blocking on a FIFO, only when it is a regular file of the
#      account's no longer than the count given third
_ACCT_OWN_READ_PL='use Fcntl;
my ($op, $o, $c, $n) = @ARGV;
exit 1 unless defined $n && $n =~ m{^[^/\0]+$};
my %own = map { $_ => 1 } grep { /^[0-9]+$/ } split(/,/, $o);
sub own { my $u = shift; return exists $own{$u} ? 1 : 0; }
my ($p, $ok, @d, @x) = (".", 0);
for (1 .. 256) {
  @x = stat($p) or last;
  last unless own($x[4]);
  if (@d && $x[0] == $d[0] && $x[1] == $d[1]) { $ok = 1; last; }
  @d = @x;
  $p .= "/..";
}
exit 1 unless $ok;
if ($op eq "e") { my @s = lstat("./$n") or exit($!{ENOENT} ? 2 : 1); exit 1 unless own($s[4]); exit(-e "./$n" ? 0 : 2); }
exit 1 unless $op eq "r" && $c =~ /^[0-9]+$/;
sysopen(my $h, "./$n", O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or exit($!{ENOENT} ? 2 : 1);
my @s = stat($h);
exit 1 unless @s && -f _ && own($s[4]);
my ($d, $r) = ("");
while ($r = sysread($h, my $b, 65536)) { $d .= $b; last if length($d) > $c; }
exit 1 unless defined $r && length($d) <= $c;
binmode(STDOUT);
print $d;
exit 0;'
# The whole of an account's control/, judged once before a run acts on it:
# run inside the account's real static/, it prints OK when control/ and
# everything in it, never followed through a link, and static/ and every
# directory above it up to /, are root's or one of the account's identities'
# (the uids given first, _acct_walk_uids, with the account's recorded
# removed identities), ABSENT when there is no control/, and otherwise why
# not, on one line.
# Every other account's .ftp login is in the box-wide group, which an account
# not yet on its own group still has on static/: such a login could put a
# control/ of its own there, or a file of its own in a group-writable
# directory below it, for root to act on as the account's.
_ACCT_CTRL_OWN_PL='use Fcntl;
my %own = map { $_ => 1 } grep { /^[0-9]+$/ } split(/,/, shift @ARGV // "");
sub own { my $u = shift; return exists $own{$u} ? 1 : 0; }
sub isd { ($_[0] & 0170000) == 0040000 }
sub nm { (my $v = shift) =~ s/[^\x20-\x7e]/?/g; return substr($v, 0, 200); }
sub refuse { print "$_[0]\n"; exit 0; }
my ($p, $top, @d, @x) = (".", 0);
for (1 .. 256) {
  @x = stat($p) or refuse("static/ cannot be read");
  own($x[4]) or refuse("a directory above control/ is owned by uid $x[4]");
  if (@d && $x[0] == $d[0] && $x[1] == $d[1]) { $top = 1; last; }
  @d = @x;
  $p .= "/..";
}
$top or refuse("static/ is too deep");
my @s = lstat("./control");
unless (@s) { print(($!{ENOENT} ? "ABSENT" : "control/ cannot be read") . "\n"); exit 0; }
isd($s[2]) or refuse("control is not a directory");
my ($n, @q) = (0, ["control", @s]);
while (my $e = shift @q) {
  my ($f, @t) = @$e;
  own($t[4]) or refuse(nm($f) . " is owned by uid $t[4]" . (defined(getpwuid($t[4])) ? "" : ", which no user has and root never recorded for this account: if the file is its own, give it to its .ftp login"));
  next unless isd($t[2]);
  opendir(my $h, "./$f") or refuse(nm($f) . " cannot be read");
  for my $b (readdir($h)) {
    next if $b eq "." || $b eq "..";
    ++$n > 100000 and refuse("control/ holds more than 100000 entries");
    my @u = lstat("./$f/$b") or next;
    push @q, ["$f/$b", @u];
  }
  closedir($h);
}
print "OK\n";
exit 0;'
# 0 when the account $1's control/ is its own as _ACCT_CTRL_OWN_PL judges it
# (or it has none); otherwise why not on stdout, status 1. A run that acts
# on what control/ says leaves the account as it is when it is not.
_acct_ctrl_own() {
  local _a="${1}" _o _r _want
  # an account not in passwd (not made yet, or removed) has nothing to
  # judge it by: read as before
  _o=$(_acct_walk_uids "${_a}" 2> /dev/null) || return 0
  [ -e "/data/disk/${_a}/static" ] || [ -L "/data/disk/${_a}/static" ] || return 0
  _want="$(cd -P -- /data/disk 2> /dev/null && /bin/pwd -P)/${_a}/static"
  _r=$(cd -P -- "/data/disk/${_a}/static" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_want}" ] \
    && perl -e "${_ACCT_CTRL_OWN_PL}" -- "${_o}" 2> /dev/null)
  case "${_r}" in
    OK|ABSENT) return 0 ;;
  esac
  echo "${_r:-static/ is not a real directory}"
  return 1
}
# The account $1's control/ as _acct_ctrl_own judges it: 0 when it is the
# account's own (or it has none). A run that judged every account first
# (_acct_ctrl_judge_all) keeps the verdicts in variables a command
# substitution inherits, so a box-wide read walks each folder once; an
# account it did not judge is judged here, without a word.
_acct_ctrl_own_seen() {
  case " ${_ACCT_CTRL_JUDGED:-} " in
    *" ${1} "*)
      case " ${_ACCT_CTRL_NOT_OWN:-} " in
        *" ${1} "*) return 1 ;;
      esac
      return 0
      ;;
  esac
  _acct_ctrl_own "${1}" > /dev/null
}
# Every account's control/ judged once a run, in the run's own shell, before
# the box-wide reads of the accounts' PHP choices: one that is not the
# account's own is named once (ALRT), and those reads leave it out.
_acct_ctrl_judge_all() {
  local _u _a _why
  [ "${_ACCT_CTRL_JUDGED_ALL:-}" = "YES" ] && return 0
  _ACCT_CTRL_JUDGED=""
  _ACCT_CTRL_NOT_OWN=""
  for _u in /data/disk/*; do
    _a="${_u##*/}"
    case "${_a}" in
      ""|*[!a-z0-9-]*) continue ;;
    esac
    [ -e "${_u}/static/control" ] || [ -L "${_u}/static/control" ] || continue
    _ACCT_CTRL_JUDGED="${_ACCT_CTRL_JUDGED} ${_a}"
    if ! _why=$(_acct_ctrl_own "${_a}"); then
      _ACCT_CTRL_NOT_OWN="${_ACCT_CTRL_NOT_OWN} ${_a}"
      _msg "ALRT: ${_u}/static/control is not ${_a}'s own (${_why}); the box's PHP choices leave its control files out"
    fi
  done
  _ACCT_CTRL_JUDGED_ALL=YES
}
# ./$1 of the current (pinned) directory, read as _acct_read_here reads it
# (at most 1 MiB), only as the account $2's own; empty otherwise. An account
# no passwd entry names (not made yet, or removed) has nothing to judge it
# by: read as before.
_acct_own_read_here() {
  local _o
  _o=$(_acct_walk_uids "${2}" 2> /dev/null) || { _acct_read_here "${1}"; return; }
  perl -e "${_ACCT_OWN_READ_PL}" r "${_o}" 1048576 "${1}" 2> /dev/null
}
# 0 when ./$1 of the current (pinned) directory is there as the account $2's
# own (an account no passwd entry names: when it is there).
_acct_own_has_here() {
  local _o
  _o=$(_acct_walk_uids "${2}" 2> /dev/null) || { [ -e "./${1}" ]; return; }
  perl -e "${_ACCT_OWN_READ_PL}" e "${_o}" 0 "${1}" 2> /dev/null
}
# $2 in the real directory $1 of the account $3, as the two above take it.
_acct_own_read_in() {
  _acct_in_real_dir "${1}" _acct_own_read_here "${2}" "${3}"
}
_acct_own_has_in() {
  _acct_in_real_dir "${1}" _acct_own_has_here "${2}" "${3}"
}
# ./$1 in the current (pinned) directory with the content $2 (0644): a
# fresh file created exclusively, then renamed over the name, so a link or a
# FIFO put at the name is replaced, never followed or opened, and a reader
# never finds the name missing.
_acct_put_here() {
  local _t="./.${1}.put.$$.${RANDOM}"
  rm -f -- "${_t}"
  ( umask 022
    printf '%s\n' "${2}" | dd of="${_t}" conv=excl status=none 2> /dev/null ) \
    && mv -f -T -- "${_t}" "./${1}" && return 0
  rm -f -- "${_t}"
  return 1
}
# $2 with the content $3 in the real directory $1, as _acct_put_here puts it.
_acct_put_in() {
  _acct_in_real_dir "${1}" _acct_put_here "${2}" "${3}"
}
# The ltd worker's own in-place edit of a file an account owns, one copy
# here for the barracuda and octopus runs (the text is the worker's):
# stdin as ./$1 in the current (pinned) directory, handed to uid $2 and
# gid $3 with the mode $4 (octal) under a fresh temp name, then renamed
# over the name; $5 = x keeps the execute bits of the mode.
_ltd_put_ids_here() {
  local _t="./.${1}.put.$$.${RANDOM}" _pl="${_ACCT_PUT_PL}"
  [ "${5}" = "x" ] && _pl="${_ACCT_PUT_MODE_PL}"
  [[ "${2}" =~ ^[0-9]+$ && "${3}" =~ ^[0-9]+$ && "${4}" =~ ^[0-7]+$ ]] \
    || return 1
  rm -f -- "${_t}"
  if perl -e "${_pl}" "${_t}" "${2}" "${3}" "${4}" \
    && mv -f -T -- "${_t}" "./${1}"; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# A single-link regular file under 1 MiB of the current (pinned) directory
# edited by the sed script $2, read once, never through a link or from a
# FIFO, and put back only when it changed, with the owner, group and mode
# it had (_ltd_put_ids_here). $1 = name.
_ltd_sed_here() {
  local LC_ALL=C
  local _st _typ _uid _gid _mod _sz _nl _w _rc=1
  [ -f "./${1}" ] && [ ! -L "./${1}" ] || return 0
  _st=$(stat -c '%F|%u|%g|%a|%s|%h' -- "./${1}" 2> /dev/null) || return 1
  IFS='|' read -r _typ _uid _gid _mod _sz _nl <<< "${_st}"
  case "${_typ}" in
    "regular file"|"regular empty file") ;;
    *) return 1 ;;
  esac
  [[ "${_sz}" =~ ^[0-9]+$ ]] && [ "${_sz}" -lt 1048576 ] \
    && [ "${_nl}" = "1" ] || return 1
  _w=$(mktemp -d /run/.ltd-edit.XXXXXX 2> /dev/null) || return 1
  if timeout 10 dd if="./${1}" iflag=nofollow,nonblock,fullblock \
    bs=1048576 count=1 status=none > "${_w}/o" 2> /dev/null \
    && [ "$(stat -c %s -- "${_w}/o" 2> /dev/null)" = "${_sz}" ]; then
    if sed "${2}" "${_w}/o" > "${_w}/n" 2> /dev/null; then
      if cmp -s "${_w}/o" "${_w}/n"; then
        _rc=0
      else
        _ltd_put_ids_here "${1}" "${_uid}" "${_gid}" "${_mod}" x \
          < "${_w}/n" && _rc=0
      fi
    fi
  fi
  rm -rf -- "${_w}"
  return "${_rc}"
}
# stdin as the fresh file $1 in the current (pinned) directory, handed to uid
# $2 and gid $3 (numbers) with the mode $4, all through the one handle that
# created it (O_EXCL|O_NOFOLLOW, 0600 until it is complete); the caller then
# renames it over the name. Nothing is chowned or chmoded by name in a
# directory an account can write: a hard link renamed over a name between
# its creation and a chown by name would hand the linked file over.
# _ACCT_PUT_PL keeps the read/write bits of the mode (what dd under a umask
# gave), _ACCT_PUT_MODE_PL every permission bit.
_ACCT_PUT_PL='use Fcntl; my ($n, $u, $g, $m) = @ARGV; local $/; my $d = <STDIN>; sysopen(my $h, $n, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600) or exit 1; (print {$h} $d) or exit 1; chown($u, $g, $h) or exit 1; chmod(oct($m) & 0666, $h) or exit 1; close($h) or exit 1; exit 0'
_ACCT_PUT_MODE_PL='use Fcntl; my ($n, $u, $g, $m) = @ARGV; local $/; my $d = <STDIN>; sysopen(my $h, $n, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600) or exit 1; (print {$h} $d) or exit 1; chown($u, $g, $h) or exit 1; chmod(oct($m) & 0777, $h) or exit 1; close($h) or exit 1; exit 0'
# Each name given (from find -execdir, or in a pinned directory) handed to
# uid $1 and gid $2 (numbers, -1 keeps that id) through a handle opened
# without following a link or blocking on a FIFO: a directory, or a regular
# file with a single link. A hard-linked file, a link, a FIFO or a socket is
# left alone, so a hard link planted in a tree root hands over (what
# chown -R did) never hands another file over.
_ACCT_REOWN_PL='use Fcntl; my ($u, $g, @f) = @ARGV; for my $f (@f) { sysopen(my $h, $f, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or next; my @s = stat($h); chown($u, $g, $h) if @s && (-d _ || (-f _ && $s[3] == 1)); close($h); } exit 0'
# The immutable flag set ($1 = +) or cleared (-) on each directory, or
# regular file with a single link, named, through a handle opened without
# following a link or blocking on a FIFO; non-zero when a name was neither
# or its flag could not be changed. A directory may also be locked or
# unlocked with chattr on '.' inside it (it cannot be a hard link).
_ACCT_CHATTR_PL='use Fcntl; my ($op, @f) = @ARGV; my $rc = 0; for my $f (@f) { sysopen(my $h, $f, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or do { $rc = 1; next }; my @s = stat($h); if (@s && (-d _ || (-f _ && $s[3] == 1))) { my $b = pack("L", 0); if (ioctl($h, 0x80086601, $b)) { my $fl = unpack("L", $b); $fl = $op eq "+" ? ($fl | 0x10) : ($fl & ~0x10); ioctl($h, 0x40086602, pack("L", $fl)) or $rc = 1; } else { $rc = 1 } } else { $rc = 1 } close($h); } exit $rc'
# A PHP pin (fpm.info, cli.info) root writes in the current (pinned) control
# directory, handed to the main login: the content _acct_put_here puts
# (0644), created, handed over and moded through one handle (_ACCT_PUT_PL),
# then renamed over the name, so no file is handed over by name. An owner
# that does not resolve leaves the pin root's, as a failed chown left it.
# $1 = name, $2 = version, $3 = owner:group.
_acct_pin_here() {
  local _t="./.${1}.put.$$.${RANDOM}" _uid _gid
  _uid=$(id -u -- "${3%%:*}" 2> /dev/null)
  _gid=$(getent group "${3#*:}" 2> /dev/null | cut -d: -f3)
  if [[ ! "${_uid}" =~ ^[0-9]+$ || ! "${_gid}" =~ ^[0-9]+$ ]]; then
    _acct_put_here "${1}" "${2}"
    return 1
  fi
  rm -f -- "${_t}"
  if printf '%s\n' "${2}" \
    | perl -e "${_ACCT_PUT_PL}" "${_t}" "${_uid}" "${_gid}" 644 \
    && mv -f -T -- "${_t}" "./${1}"; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# The file $2 of every account (/data/disk/*/$1/$2, $1 = static/control or
# log), each read as _acct_read_in reads it, one after another: what a grep
# over /data/disk/*/$1/$2 used to read, without following a link or blocking
# on a FIFO any account put there.
_acct_read_all() {
  local _u
  for _u in /data/disk/*; do
    [ -d "${_u}/${1}" ] || continue
    # a control/ another account made says nothing of this one's choices
    if [ "${1}" = "static/control" ] && ! _acct_ctrl_own_seen "${_u##*/}"; then
      continue
    fi
    _acct_read_in "${_u}/${1}" "${2}"
    echo
  done
}
# $2 in the real directory $1, read as _acct_read_in reads it, whole: every
# byte kept (a NUL as a space). Non-zero when nothing was read or the read
# stopped at its 1 MiB bound, so a file cut short never passes for whole.
_acct_read_whole_in() {
  local _s _n
  _s=$(_acct_read_in "${1}" "${2}" | tr '\000' ' '; echo .)
  _s="${_s%.}"
  _n=$(printf '%s' "${_s}" | wc -c)
  [ "${_n}" -gt 0 ] && [ "${_n}" -lt 1048576 ] || return 1
  printf '%s\n' "${_s}"
}

#
# barracuda loads no satellite.sh.inc: its own copy of the picker, one text
# with the Octopus one, for BOA's own service users (_sys_user_add).
#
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
#
# Make one of BOA's own service users (a PHP version's pool user, Valkey,
# Solr, MySQL, Aegir, sshd, ftp) under the number _acct_pick_uid gives for
# no account, so it never takes a number a removed account identity freed:
# what that number still owns would be the service's. $1 is high for a
# useradd -r command (the tool takes the highest free system uid) or low
# for an adduser --system one (the lowest), the rest the command with the
# name last. adduser --system --group --uid N gives the group the number N
# too and fails when another group holds it, so the group is made first as
# adduser makes it (addgroup --system, the lowest free system gid) and the
# user joins it (--ingroup); useradd's own user group takes N only when no
# group holds it. With no number held the numbers are the tools' own. A
# name that exists runs the command as it is. No number to pick, or three
# picked numbers that made no user, leave the number to the tool, as
# before, and the incident log says which; a group of the name, made here
# or there before, is joined, never made again (a plain --group would give
# the home the next free gid), and one made here goes when the user is not
# made. A gone account's number given as the last resort is said in the
# incident log too.
_sys_user_add() {
  local _w="${1}" _i _n _p _t _r _m="" _x _mg=""
  local -a _c
  shift
  [ "$#" -ge 2 ] || return 1
  _i="${*: -1}"
  case "${_w}" in
    low|high) ;;
    *) "$@"; return ;;
  esac
  if getent passwd "${_i}" > /dev/null 2>&1; then
    "$@"
    return
  fi
  for _t in 1 2 3; do
    _n=$(_acct_pick_uid "${_w}" "")
    _p=$?
    if [ "${_p}" -ne 0 ] && [ "${_p}" -ne 2 ]; then
      _m="no uid free of removed account identities"
      break
    fi
    _c=()
    for _x in "${@:1:$#-1}"; do
      if [ "${_w}" = "low" ] && [ "${_x}" = "--group" ]; then
        if ! getent group "${_i}" > /dev/null 2>&1; then
          addgroup --system "${_i}" > /dev/null 2>&1 && _mg="${_i}"
        fi
        _c+=(--ingroup "${_i}")
      else
        _c+=("${_x}")
      fi
    done
    if [ "${_w}" = "low" ]; then
      _c+=(--uid "${_n}")
    else
      _c+=(-u "${_n}")
    fi
    "${_c[@]}" "${_i}"
    _r=$?
    # made (a failure after that is the tool's own); not made, the number
    # was taken meanwhile or the tool refused: pick again
    if getent passwd "${_i}" > /dev/null 2>&1; then
      if [ "${_p}" -eq 2 ]; then
        _m="${_i}: made under ${_n}, a number of an account that is gone: no other was free"
        mkdir -p /var/log/boa
        echo "$(date) ${_m}" >> /var/log/boa/manage_ltd.incident.log
      fi
      return "${_r}"
    fi
  done
  _m="${_i}: ${_m:-not made under three picked numbers}, the number left to ${1}"
  mkdir -p /var/log/boa
  echo "$(date) ${_m}" >> /var/log/boa/manage_ltd.incident.log
  if [ "${_w}" = "low" ] && getent group "${_i}" > /dev/null 2>&1; then
    _c=()
    for _x in "${@:1:$#-1}"; do
      if [ "${_x}" = "--group" ]; then
        _c+=(--ingroup "${_i}")
      else
        _c+=("${_x}")
      fi
    done
    "${_c[@]}" "${_i}"
  else
    "$@"
  fi
  _r=$?
  if [ -n "${_mg}" ] && ! getent passwd "${_i}" > /dev/null 2>&1; then
    groupdel "${_mg}" > /dev/null 2>&1
  fi
  return "${_r}"
}
# Run "$@" in this shell with its output where _mrun puts a command's (the
# run's info and error logs, or nowhere): a function such as _sys_user_add
# exists here, not in _mrun's own bash -c. Status 0, as _mrun's.
_mrun_here() {
  [ "$#" -ge 1 ] || return 0
  if [ -n "${_LOG_INFO}" ] && [ -n "${_LOG_ERRR}" ]; then
    "$@" \
      > >(tee -a "${_LOG_INFO}" > /dev/null) \
      2> >(tee -a "${_LOG_ERRR}" > /dev/null)
  else
    "$@" &> /dev/null
  fi
  return 0
}

_sanitize_string() {
  echo "$1" | sed 's/[\\\/\^\?\>\`\#\"\{\(\&\|\*]//g; s/\(['"'"'\]\)//g'
}

#
# Echo a platform's real Drupal docroot on stdout, or nothing if none found.
# The docroot is the platform root for Drupal 7-era codebases, but a subdir for
# Composer D8+ codebases whose web root differs from the app root: docroot/,
# html/, web/, in that order. Keyed on index.php, the front controller present
# in every Drupal docroot (D6..D11) regardless of build recipe. -f follows the
# symlink and is false for a dangling link, so a decoy like web -> /etc cannot
# register as a docroot. Returns 0 with the path, 1 if no docroot is found.
# Provision's provision_auto_fix_platform_root() is the reference only; this is
# the self-contained on-disk equivalent for the install/upgrade includes.
_detect_real_docroot() {
  local _plat="${1%/}"
  local _sub
  [ -n "${_plat}" ] && [ -d "${_plat}" ] || return 1
  if [ -f "${_plat}/index.php" ]; then
    printf '%s\n' "${_plat}"
    return 0
  fi
  for _sub in docroot html web; do
    if [ -f "${_plat}/${_sub}/index.php" ]; then
      printf '%s\n' "${_plat}/${_sub}"
      return 0
    fi
  done
  return 1
}

#
# Extract archive.
_extract_archive() {
  # The extractor's own status (0 when it extracted), the archive removed
  # either way unless $2 is given. unzip's 1 and gunzip's 2 are warnings
  # after a complete extract, so they read 0. tar never keeps the owners
  # the archive recorded: run by root it would give each file that owner,
  # by name or number, which can be one of this box's accounts.
  local _xRc=0
  if [ ! -z "${1}" ]; then
    case $1 in
      *.tar.bz2)   tar --no-same-owner -xjf ${1} ;;
      *.tar.gz)    tar --no-same-owner -xzf ${1} ;;
      *.tar.xz)    tar --no-same-owner -xvf ${1} ;;
      *.bz2)       bunzip2 ${1}    ;;
      *.rar)       unrar x ${1}    ;;
      *.gz)        gunzip -q ${1} || [ "$?" = "2" ] ;;
      *.tar)       tar --no-same-owner -xf ${1} ;;
      *.tbz2)      tar --no-same-owner -xjf ${1} ;;
      *.tgz)       tar --no-same-owner -xzf ${1} ;;
      *.zip)       unzip -qq ${1} || [ "$?" = "1" ] ;;
      *.Z)         uncompress ${1} ;;
      *.7z)        7z x ${1}       ;;
      *)           echo "'${1}' cannot be extracted via >extract<"; false ;;
    esac
    _xRc=$?
    [ -z "${2}" ] && rm -f "${1}"
  fi
  return "${_xRc}"
}

#
# Signed downloads: is a file fetched from a mirror the signed copy? $1 its
# URL, $2 the file. A file under dev/, core/ or distro/ is checked against the
# artifact manifest, one in versions/<tree>/boa against that tree's; anything
# else is not covered. The check is the lib BOA.sh.txt keeps at /root/.boa-sign
# (_BOA_SIGN_CHECK in /root/.barracuda.cnf, REPORT by default: check and log
# only). 1: refused, the file removed. Kept in step with the barracuda.sh.cnf
# and octopus.sh.cnf copies, which run as root only: run as another user, only
# a phase root hands over checks (AegirSetupM, AegirUpgrade, AegirSetupB and
# AegirSetupC set _BSIG_ACCT_REPORT), a file under dev/, core/ or distro/
# against what root handed over for that phase alone (_boa_sign_hand), and
# how each fared is written to ${_BSIG_ACCT_REPORT} for root to read.
_boa_sign_dl() {
  local _u="${1%\?*}" _b _p _k _t
  [ -s "$2" ] || return 0
  if [ "$(id -u)" != "0" ]; then
    [ -n "${_BSIG_ACCT_REPORT:-}" ] || return 0
    [[ "${_u}" =~ ^https?://[^/]+/((dev|core|distro)/.+)$ ]] || return 0
    _p="${BASH_REMATCH[1]}"
    [ -s "/var/lib/boasign/account/boasig.inc" ] || return 0
    # shellcheck disable=SC1091
    if ( source /var/lib/boasign/account/boasig.inc 2> /dev/null || exit 0
      declare -F _bsig_held > /dev/null || exit 0
      _bsig_held /var/lib/boasign/account "${_p}" "$2" "${_BSIG_ACCT_REPORT:-}" ); then
      return 0
    fi
    rm -f "$2"
    _msg "OOPS: ${_p} is not the signed copy; not used"
    return 1
  fi
  [ -s "/root/.boa-sign/boasig.inc" ] || return 0
  [[ "${_u}" =~ ^(https?://[^/]+)/(.+)$ ]] || return 0
  _b="${BASH_REMATCH[1]}"
  _p="${BASH_REMATCH[2]}"
  if [[ "${_p}" =~ ^versions/([^/]+)/boa/(.+)$ ]]; then
    _k=tree
    _t="${BASH_REMATCH[1]}"
    _p="${BASH_REMATCH[2]}"
  elif [[ "${_p}" =~ ^(dev|core|distro)/ ]]; then
    _k=artifacts
    _t=all
  else
    return 0
  fi
  # shellcheck disable=SC1091
  if ( source /root/.boa-sign/boasig.inc || exit 0
    _bsig_gate "${_k}" "${_t}" "${_p}" "$2" "${_b}" ); then
    return 0
  fi
  rm -f "$2"
  _msg "OOPS: ${_p} is not the signed copy; not used (/var/log/boa/boasign.log)"
  return 1
}

#
# Signed downloads in a phase run as another user, which cannot read
# /root/.boa-sign (a platform build's account phase, the account's Drush and
# backend step, the master panel's install and upgrade as aegir): before it,
# the artifact list this server accepts, with the check and its mode, goes
# where that user can read it and not change it, /var/lib/boasign/account
# (boasig.inc's _bsig_hand); after it, what the phase found is logged as
# root's own checks are (_bsig_hand_back). A hand-over serves that one phase:
# it goes when the phase ends, and one an interrupted build left goes before
# the next build, whatever else that build lacks. $1 the account.
_boa_sign_unhand() {
  if [ ! -L "/var/lib/boasign" ] && [ ! -L "/var/lib/boasign/account" ]; then
    rm -f /var/lib/boasign/account/state /var/lib/boasign/account/artifacts.manifest \
      /var/lib/boasign/account/boasig.inc
  fi
  return 0
}

_boa_sign_hand() {
  [ -n "${1}" ] || return 0
  rm -f "/opt/tmp/state/${1}/boasign.report"
  _boa_sign_unhand
  [ -s "/root/.boa-sign/boasig.inc" ] || return 0
  # no mirror named, or no folder of root's own to hand it over in: the phase
  # then checks nothing, and root's log says so (_bsig_hand_none)
  if [ -z "${_USE_MIR}" ] || [ -L "/var/lib/boasign" ] \
    || { [ ! -d "/var/lib/boasign" ] && ! mkdir -m 0755 /var/lib/boasign 2> /dev/null; }; then
    # shellcheck disable=SC1091
    ( source /root/.boa-sign/boasig.inc || exit 0
      declare -F _bsig_hand_none > /dev/null || exit 0
      _bsig_hand_none /var/lib/boasign/account ) > /dev/null 2>&1
    return 0
  fi
  # shellcheck disable=SC1091
  ( source /root/.boa-sign/boasig.inc || exit 0
    declare -F _bsig_hand > /dev/null || exit 0
    _bsig_hand /var/lib/boasign/account "https://${_USE_MIR}" ) > /dev/null 2>&1
  return 0
}

_boa_sign_hand_back() {
  [ -n "${1}" ] || return 0
  if [ -s "/root/.boa-sign/boasig.inc" ]; then
    # shellcheck disable=SC1091
    ( source /root/.boa-sign/boasig.inc || exit 0
      declare -F _bsig_hand_back > /dev/null || exit 0
      _bsig_hand_back /var/lib/boasign/account "/opt/tmp/state/${1}/boasign.report" "${1}" ) > /dev/null 2>&1
  fi
  rm -f "/opt/tmp/state/${1}/boasign.report"
  _boa_sign_unhand
  return 0
}

#
# An apt key fetched from its vendor's own address, which no signed list of
# ours can vouch for: $2 (armoured or binary) becomes the keyring $3 only when
# it holds the key whose full fingerprint is $4, and then with that key
# alone, so a key added beside it is never trusted. $1 the gpg to use. 1: not
# the known key, $3 left as it was.
_apt_key_pinned() {
  local _gpg="${1}" _src="${2}" _dst="${3}" _fpr="${4}" _gh _got _rc=1
  [ -s "${_src}" ] && [ -n "${_fpr}" ] || return 1
  _gh="$(mktemp -d /tmp/boa-aptkey-XXXXXX 2> /dev/null)" || return 1
  if ${_gpg} --homedir "${_gh}" --batch --quiet --no-autostart \
      --import "${_src}" > /dev/null 2>&1 \
    && ${_gpg} --homedir "${_gh}" --batch --quiet --no-autostart \
      --export "${_fpr}" > "${_gh}/key.gpg" 2> /dev/null \
    && [ -s "${_gh}/key.gpg" ]; then
    _got="$(${_gpg} --homedir "${_gh}" --batch --no-autostart --with-colons \
      --import-options show-only --import "${_gh}/key.gpg" 2> /dev/null \
      | awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; p = 0 }')"
    if [ "${_got}" = "${_fpr}" ] \
      && cp -f "${_gh}/key.gpg" "${_dst}.boa-new" 2> /dev/null \
      && chmod 0644 "${_dst}.boa-new" \
      && mv -f "${_dst}.boa-new" "${_dst}"; then
      _rc=0
    fi
  fi
  rm -f "${_dst}.boa-new"
  gpgconf --homedir "${_gh}" --kill all > /dev/null 2>&1
  rm -rf "${_gh}"
  return "${_rc}"
}

#
# Download and extract archive from dev mirror.
_get_dev_arch() {
  if [ ! -z "${1}" ]; then
    _max_attempts=10
    _attempt_num=1
    _success=0
    while [ ${_attempt_num} -le ${_max_attempts} ]; do
      [ "${_DEBUG_MODE}" = "YES" ] && _msg "DNLD: Attempt ${_attempt_num} of ${_max_attempts}: Downloading $1..."
      if curl ${_crlGet} "${_urlDev}/$1" -o "$1"; then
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
      _boa_sign_dl "${_urlDev}/$1" "$1" || return 1
      if [ ! -z "${2}" ]; then
        _extract_archive "${1}" "${2}"
      else
        _extract_archive "${1}"
      fi
    else
      _msg "OOPS: Failed to download ${_urlDev}/$1 after ${_max_attempts} attempts"
      return 1  # Exit the function but continue the script
    fi
  fi
}

_apt_clean_update() {
  _mrun "${_APT_UPDATE} -qq"
}

#
# Drop an installed boa-* package record without touching a file it lists.
# Called when the prebuilt path falls back to sources: the source build then
# overwrites those files, and a record left behind names a version the system
# no longer runs. boa-* packages carry no conffiles and no maintainer scripts
# (DEBIAN/control only), so a purge after emptying the record's file list
# removes the record alone; a package with either keeps its record. So does
# one with Replaces: (boa-nginx, boa-unbound): its record is what makes an
# update of the distro package skip the overlaid binaries, and dpkg never
# hands those paths back, so without it a distro update of unbound, which is
# not held, would put the distro build over the one BOA installed.
_boa_deb_forget() {
  local _pkgName="${1}"
  local _dpkgInfo="/var/lib/dpkg/info"
  local _pkgOld=""
  local _pkgKey=""
  local _pkgSfx=""
  case "${_pkgName}" in
    boa-*) ;;
    *) return 0 ;;
  esac
  if ! dpkg-query -W -f='${Status}' "${_pkgName}" 2>/dev/null \
    | grep -q "^install ok installed$"; then
    return 0
  fi
  _pkgOld=$(dpkg-query -W -f='${Version}' "${_pkgName}" 2>/dev/null)
  if [ -n "$(dpkg-query -W -f='${Replaces}' "${_pkgName}" 2>/dev/null)" ]; then
    return 1
  fi
  for _pkgKey in "${_pkgName}" "${_pkgName}:amd64"; do
    for _pkgSfx in conffiles preinst postinst prerm postrm; do
      if [ -e "${_dpkgInfo}/${_pkgKey}.${_pkgSfx}" ]; then
        return 1
      fi
    done
  done
  for _pkgKey in "${_pkgName}" "${_pkgName}:amd64"; do
    if [ -e "${_dpkgInfo}/${_pkgKey}.list" ]; then
      : > "${_dpkgInfo}/${_pkgKey}.list"
    fi
    rm -f "${_dpkgInfo}/${_pkgKey}.md5sums"
  done
  dpkg --purge "${_pkgName}" &> /dev/null
  if dpkg-query -W -f='${Status}' "${_pkgName}" 2>/dev/null \
    | grep -q " installed$"; then
    _msg "NOTE: The ${_pkgName} ${_pkgOld} package record could not be dropped"
    return 1
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Dropped the ${_pkgName} ${_pkgOld} package record, its files stay"
  fi
  return 0
}

#
# Fetch a prebuilt boa-* .deb with its sha256 sidecar from the dev mirror and
# install it with dpkg. Generalizes the mydumper prebuilt-deb precedent for the
# heavy stack components behind _USE_PREBUILT_PKGS. The sidecar hashes the
# COMPRESSED file, so verification happens before gunzip. Any failure cleans up
# and returns 1 so the caller falls through to its untouched source-build
# branch; a failed dpkg -i is purged first so no half-installed record lingers
# under files the source build then overwrites, and a fallback taken before
# dpkg -i drops the record an earlier package version left (_boa_deb_forget),
# so the package list names no version the system no longer runs. Callers own
# the inter-package ordering and the component health check -- control files
# carry distro-lib Depends only, because a companion installed via source
# fallback has the correct tree but no dpkg record.
_install_boa_deb() {
  local _pkgName="${1}"
  local _pkgVrn="${2}"
  local _debFile="${_pkgName}_${_pkgVrn}.${_OS_CODE}_amd64.deb"
  local _debSum=""
  local _debOk=YES
  local _debDeps=""
  local _debDep=""
  local _debDepName=""
  local _debDepStatus=""
  local _debDepConstraint=""
  local _debDepOp=""
  local _debDepReq=""
  local _debDepHas=""
  local _debDepsMissing=""
  if [ -z "${_pkgName}" ] || [ -z "${_pkgVrn}" ] || [ -z "${_OS_CODE}" ]; then
    return 1
  fi
  # The packages are built on a merged-/usr system and may name /usr paths
  # a split one lacks (phpize calls /usr/bin/sed); a split system builds from
  # sources until _usrmerge_enforce has converted it.
  if _usrmerge_is_split; then
    _msg "NOTE: Split /usr on this system, ${_pkgName} is built from sources"
    _boa_deb_forget "${_pkgName}"
    return 1
  fi
  mkdir -p /var/opt
  cd /var/opt
  rm -f "${_pkgName}"_*.deb "${_pkgName}"_*.deb.gz "${_pkgName}"_*.deb.gz.sha256
  # Sidecar first: a cheap probe -- 404 means this (component, version,
  # codename) is not published, which is the normal per-component opt-out.
  # So does a sidecar that is no checksum line: a mirror answers a missing
  # .sha256 with a page and status 200.
  if ! curl ${_crlGet} "${_urlDev}/${_debFile}.gz.sha256" -o "${_debFile}.gz.sha256" \
    || ! grep -qE '^[0-9a-f]{64}([[:space:]]|$)' "${_debFile}.gz.sha256"; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: No prebuilt ${_debFile}.gz published for ${_OS_CODE}"
    fi
    rm -f "${_debFile}.gz.sha256"
    _boa_deb_forget "${_pkgName}"
    return 1
  fi
  if ! curl ${_crlGet} "${_urlDev}/${_debFile}.gz" -o "${_debFile}.gz"; then
    _msg "NOTE: Fetch of prebuilt ${_debFile}.gz failed; falling back to sources"
    rm -f "${_debFile}.gz" "${_debFile}.gz.sha256"
    _boa_deb_forget "${_pkgName}"
    return 1
  fi
  _debSum=$(awk '{print $1}' "${_debFile}.gz.sha256" 2>/dev/null)
  if [ -z "${_debSum}" ] \
    || ! echo "${_debSum}  ${_debFile}.gz" | sha256sum -c - &> /dev/null; then
    _msg "NOTE: Checksum mismatch on ${_debFile}.gz; falling back to sources"
    rm -f "${_debFile}.gz" "${_debFile}.gz.sha256"
    _boa_deb_forget "${_pkgName}"
    return 1
  fi
  if ! _boa_sign_dl "${_urlDev}/${_debFile}.gz" "${_debFile}.gz"; then
    _msg "NOTE: ${_debFile}.gz is not the signed copy; falling back to sources"
    rm -f "${_debFile}.gz" "${_debFile}.gz.sha256"
    _boa_deb_forget "${_pkgName}"
    return 1
  fi
  gunzip -q "${_debFile}.gz"
  # Pre-satisfy the deb's distro-lib Depends so dpkg -i configures cleanly.
  # On a fresh box the first boa-php deb's distro libs (libgeos-c1v5,
  # libc-client2007e) are not yet present, and dpkg -i then prints a
  # "dependency problems" scroll before the apt-get -f heal below completes
  # the install -- correct, but it reads as a broken install in debug mode.
  # Clauses come from the package's own control field (first alternative
  # only); a present dep still counts as missing when it fails its version
  # constraint, because dpkg -i prints the same scroll for a too-old lib.
  # A dpkg-HELD dep is deliberate (see _ssl_apt_locks_update) and always
  # counts as satisfied: naming a held package here could abort the whole
  # apt transaction or cancel the hold. Strictly best-effort: _mrun never
  # fails the run, so any apt hiccup here just falls through to the
  # dpkg -i + apt-get -f idiom below, which remains the actual guarantee.
  _debDeps=$(dpkg-deb -f "${_debFile}" Depends 2>/dev/null \
    | tr ',' '\n' \
    | sed -e 's/|.*//' -e 's/[[:space:]]//g')
  for _debDep in ${_debDeps}; do
    _debDepName="${_debDep%%(*}"
    if [ -z "${_debDepName}" ]; then
      continue
    fi
    _debDepStatus=$(dpkg-query -W -f='${Status}' "${_debDepName}" 2>/dev/null)
    if [ "${_debDepStatus}" = "hold ok installed" ]; then
      continue
    fi
    if [ "${_debDepStatus}" != "install ok installed" ]; then
      _debDepsMissing="${_debDepsMissing} ${_debDepName}"
      continue
    fi
    if [[ "${_debDep}" == *"("* ]]; then
      _debDepConstraint="${_debDep#*(}"
      _debDepConstraint="${_debDepConstraint%)}"
      _debDepOp="${_debDepConstraint//[^<>=]/}"
      _debDepReq="${_debDepConstraint#"${_debDepOp}"}"
      _debDepHas=$(dpkg-query -W -f='${Version}' "${_debDepName}" 2>/dev/null)
      if [ -n "${_debDepOp}" ] && [ -n "${_debDepReq}" ] && [ -n "${_debDepHas}" ]; then
        if ! dpkg --compare-versions "${_debDepHas}" "${_debDepOp}" "${_debDepReq}" 2>/dev/null; then
          _debDepsMissing="${_debDepsMissing} ${_debDepName}"
        fi
      fi
    fi
  done
  if [ -n "${_debDepsMissing}" ]; then
    _apt_clean_update
    _mrun "${_INSTAPP}${_debDepsMissing}"
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    dpkg -i "${_debFile}" || _debOk=NO
  else
    dpkg -i "${_debFile}" &> /dev/null || _debOk=NO
  fi
  # apt-get -f install always runs next: on the success path it settles any
  # distro-lib Depends the pre-satisfy step above could not provide; on a
  # dpkg -i FAILURE it completes a package left unpacked-but-unconfigured by
  # a still-missing distro Depends (dpkg then exits non-zero), pulling the
  # missing libs from the OS repos -- the standard `dpkg -i` +
  # `apt-get -f install` idiom, and the same deps the source path installs
  # anyway. Inter-boa ordering stays installer-enforced (boa-* Depends are
  # deliberately omitted, so apt-get -f never drags a companion back to
  # source). apt-get -f may instead REMOVE the package to reach a consistent
  # state (a genuinely unsatisfiable Depends), so the failure path re-checks
  # the dpkg status and only falls back to sources when the package is still
  # not properly installed.
  _mrun "apt-get install -f ${_aptYesUnth}"
  if [ "${_debOk}" = "NO" ]; then
    if dpkg-query -W -f='${Status}' "${_pkgName}" 2>/dev/null \
      | grep -q "install ok installed"; then
      _debOk=YES
    else
      dpkg --purge "${_pkgName}" &> /dev/null
      rm -f "${_debFile}" "${_debFile}.gz.sha256"
      _msg "NOTE: dpkg -i ${_debFile} failed; falling back to sources"
      return 1
    fi
  fi
  rm -f "${_debFile}" "${_debFile}.gz.sha256"
  ldconfig 2> /dev/null
  return 0
}

#
# Download and extract from dev/version mirror.
_get_dev_ext() {
  if [ ! -z "${1}" ]; then
    _max_attempts=10
    _attempt_num=1
    _success=0
    while [ ${_attempt_num} -le ${_max_attempts} ]; do
      [ "${_DEBUG_MODE}" = "YES" ] && _msg "DNLD: Attempt ${_attempt_num} of ${_max_attempts}: Downloading $1..."
      # A per-call query string on every archive fetch, so an edge cache can
      # never hand an upgrade a stale archive (the mirror ignores the query;
      # the cache keys on it). Measured 2026-09-08: a CDN colo kept serving
      # the previous backend.tar.gz for some forty minutes after the purge,
      # and a forced instance upgrade installed it. Same contract as the
      # settings includes' copies, which this one replaces once the libs
      # are sourced; _DL_NOCACHE=NO is the only way to fetch the cached
      # object (never set by BOA itself).
      _dlQry="?r=$(date +%s)"
      [ "${_DL_NOCACHE}" = "NO" ] && _dlQry=""
      if curl ${_crlGet} "${_urlDev}/${_tRee}/$1${_dlQry}" -o "$1"; then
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
      # the boa archive is checked as a tree once unpacked
      [ "$1" = "boa.tar.gz" ] || _boa_sign_dl "${_urlDev}/${_tRee}/$1${_dlQry}" "$1" || return 1
      if [ ! -z "${2}" ]; then
        _extract_archive "${1}" "${2}"
      else
        _extract_archive "${1}"
      fi
    else
      _msg "OOPS: Failed to download ${_urlDev}/${_tRee}/$1 after ${_max_attempts} attempts"
      return 1  # Exit the function but continue the script
    fi
  fi
}

#
# The backend a phase installs, fetched, checked and unpacked before the
# phase moves the working one aside (AegirUpgrade, AegirSetupB): a download
# that fails, or that the signed list refuses, then stops the phase with the
# working backend in place. $1 is the phase user's home, which only that user
# can write; the stage is a folder of its own there, outside .drush, so no
# Drush run meanwhile finds its command files. 0 with _BE_STAGE naming the
# stage when it holds a backend; 1 with the stage gone.
_backend_stage() {
  local _s
  _BE_STAGE=""
  [ -n "${1}" ] && [ -d "${1}" ] || return 1
  # a stage a stopped phase left; a live phase's is never this old
  find "${1}" -mindepth 1 -maxdepth 1 -name ".backend.new.*" -mmin +60 \
    -exec rm -rf -- {} + &> /dev/null
  _s="${1}/.backend.new.$$"
  rm -rf -- "${_s}"
  mkdir -m 0700 -- "${_s}" || return 1
  if ( cd -- "${_s}" && _get_dev_ext "backend.tar.gz" ) \
    && [ -e "${_s}/backend/sys/provision/provision.inc" ] \
    && [ -d "${_s}/backend/xts" ] && [ -d "${_s}/backend/usr" ]; then
    _BE_STAGE="${_s}"
    return 0
  fi
  rm -rf -- "${_s}"
  return 1
}

#
# Download and extract from dev/static.
_get_dev_stc() {
  if [ ! -z "${1}" ]; then
    _max_attempts=10
    _attempt_num=1
    _success=0
    while [ ${_attempt_num} -le ${_max_attempts} ]; do
      [ "${_DEBUG_MODE}" = "YES" ] && _msg "DNLD: Attempt ${_attempt_num} of ${_max_attempts}: Downloading $1..."
      if curl ${_crlGet} "${_urlDev}/${_tRee}/static/$1" -o "$1"; then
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
      _boa_sign_dl "${_urlDev}/${_tRee}/static/$1" "$1" || return 1
      if [ ! -z "${2}" ]; then
        _extract_archive "${1}" "${2}"
      else
        _extract_archive "${1}"
      fi
    else
      _msg "OOPS: Failed to download ${_urlDev}/${_tRee}/static/$1 after ${_max_attempts} attempts"
      return 1  # Exit the function but continue the script
    fi
  fi
}

#
# Download and extract from dev/contrib mirror. A fetch that fails is
# counted in _GET_FAILS, so a caller filling a stage can refuse to use it
# (the shared trees and the forced bundle refresh in satellite.sh.inc).
_get_dev_contrib() {
  if [ ! -z "${1}" ]; then
    _max_attempts=10
    _attempt_num=1
    _success=0
    while [ ${_attempt_num} -le ${_max_attempts} ]; do
      [ "${_DEBUG_MODE}" = "YES" ] && _msg "DNLD: Attempt ${_attempt_num} of ${_max_attempts}: Downloading $1..."
      if curl ${_crlGet} "${_urlDev}/${_tRee}/contrib/$1" -o "$1"; then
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
      _boa_sign_dl "${_urlDev}/${_tRee}/contrib/$1" "$1" || return 1
      # A module that did not unpack whole counts as a failed fetch, as in
      # the core and distro fetchers: the stages built from these (a shared
      # tree, a refreshed bundle) are never placed with it
      if ! _extract_archive "${1}" ${2:+"${2}"}; then
        _msg "OOPS: $1 could not be extracted"
        _GET_FAILS=$(( ${_GET_FAILS:-0} + 1 ))
        return 1
      fi
    else
      _msg "OOPS: Failed to download ${_urlDev}/${_tRee}/contrib/$1 after ${_max_attempts} attempts"
      _GET_FAILS=$(( ${_GET_FAILS:-0} + 1 ))
      return 1  # Exit the function but continue the script
    fi
  fi
}

#
# TRUE when the downloaded file $1 is a web page, not the archive asked for:
# a mirror answers some missing files (.tar.bz2 among them) with a page and
# status 200, which curl --fail takes for success. No archive starts with "<".
_dl_is_page() {
  [ "$(head -c 1 "$1" 2> /dev/null)" = "<" ]
}

#
# Download and extract archive from dev/src mirror. A page in place of the
# archive is a failed attempt, as a 404 is.
_get_dev_src() {
  if [ ! -z "${1}" ]; then
    _max_attempts=10
    _attempt_num=1
    _success=0
    while [ ${_attempt_num} -le ${_max_attempts} ]; do
      [ "${_DEBUG_MODE}" = "YES" ] && _msg "DNLD: Attempt ${_attempt_num} of ${_max_attempts}: Downloading $1..."
      if curl ${_crlGet} "${_urlDev}/src/$1" -o "$1" && ! _dl_is_page "$1"; then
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
      _boa_sign_dl "${_urlDev}/src/$1" "$1" || return 1
      if [ ! -z "${2}" ]; then
        _extract_archive "${1}" "${2}"
      else
        _extract_archive "${1}"
      fi
    else
      _msg "OOPS: Failed to download ${_urlDev}/src/$1 after ${_max_attempts} attempts"
      return 1  # Exit the function but continue the script
    fi
  fi
}

#
# Download with wget and extract archive from dev/src mirror (a page in place
# of the archive is a failed attempt, as in _get_dev_src).
_get_dev_src_wget() {
  if [ ! -z "${1}" ]; then
    _max_attempts=10
    _attempt_num=1
    _success=0
    while [ ${_attempt_num} -le ${_max_attempts} ]; do
      [ "${_DEBUG_MODE}" = "YES" ] && _msg "DNLD: Attempt ${_attempt_num} of ${_max_attempts}: Downloading $1..."
      if wget ${_wgetGet} "${_urlDev}/src/$1" -O "$1" && ! _dl_is_page "$1"; then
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
      _boa_sign_dl "${_urlDev}/src/$1" "$1" || return 1
      if [ ! -z "${2}" ]; then
        _extract_archive "${1}" "${2}"
      else
        _extract_archive "${1}"
      fi
    else
      _msg "OOPS: Failed to download ${_urlDev}/src/$1 after ${_max_attempts} attempts"
      return 1  # Exit the function but continue the script
    fi
  fi
}

_normalize_ip_name_variables() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _normalize_ip_name_variables"
  fi
  if [ ! -z "${_LOCAL_NETWORK_IP}" ]; then
    _LOCAL_NETWORK_IP=${_LOCAL_NETWORK_IP//[^0-9.]/}
  fi
  if [ ! -z "${_LOCAL_NETWORK_HN}" ]; then
    _LOCAL_NETWORK_HN=${_LOCAL_NETWORK_HN//[^a-zA-Z0-9-.]/}
    _LOCAL_NETWORK_HN=$(echo -n ${_LOCAL_NETWORK_HN} | tr A-Z a-z 2>&1)
  fi
  if [ ! -z "${_MY_OWNIP}" ]; then
    _MY_OWNIP=${_MY_OWNIP//[^0-9.]/}
  fi
  if [ ! -z "${_MY_HOSTN}" ]; then
    _MY_HOSTN=${_MY_HOSTN//[^a-zA-Z0-9-.]/}
    _MY_HOSTN=$(echo -n ${_MY_HOSTN} | tr A-Z a-z 2>&1)
  fi
  if [ ! -z "${_MY_FRONT}" ]; then
    _MY_FRONT=${_MY_FRONT//[^a-zA-Z0-9-.]/}
    _MY_FRONT=$(echo -n ${_MY_FRONT} | tr A-Z a-z 2>&1)
  fi
  if [ ! -z "${_SMTP_RELAY_HOST}" ]; then
    # [host] and :port stay: Postfix's form for a relay on another port
    # with no MX lookup, e.g. [email-smtp.eu-west-1.amazonaws.com]:587
    _SMTP_RELAY_HOST=${_SMTP_RELAY_HOST//[^a-zA-Z0-9.:\[\]-]/}
    # quoted: a bare [host] is a glob pattern
    _SMTP_RELAY_HOST=$(echo -n "${_SMTP_RELAY_HOST}" | tr A-Z a-z 2>&1)
  fi
}

_dedup_xtras_list() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _dedup_xtras_list"
  fi
  if [ -n "${_XTRAS_LIST}" ]; then
    local _w _u
    _w="$(printf '%s\n' "${_XTRAS_LIST}" | xargs -n1 | wc -l)"
    _u="$(printf '%s\n' "${_XTRAS_LIST}" | xargs -n1 | sort -u | wc -l)"
    if [ "${_w}" -ne "${_u}" ]; then
      _XTRAS_LIST="$(printf '%s\n' "${_XTRAS_LIST}" | xargs -n1 | sort -u | xargs)"
      if [ -n "${_XTRAS_LIST}" ] && [ -e "${_barCnf}" ]; then
        sed -i "s/^_XTRAS_LIST=.*/_XTRAS_LIST=\"${_XTRAS_LIST}\"/g" ${_barCnf}
      fi
    fi
  fi
}

# Validate a candidate sudoers file with visudo(8) and, only if it passes,
# install it over the live target as mode 0440 root:root using an atomic
# rename. On failure the live target is left untouched and the candidate is
# discarded, so a malformed rule can never lock sudo out of the machine.
# The candidate must live in the same directory as the target (same
# filesystem) so the rename is atomic; the ".sudoers.boa." prefix and the
# embedded dot make sudo's #includedir skip it should a crash leave one
# behind. Used by _sudoers_safe_append and by the in-place removal paths.
#
# Usage: _sudoers_commit <target> <candidate>
# Returns 0 if committed, 1 if rejected or on error.
_sudoers_commit() {
  local _target="${1}"
  local _cand="${2}"
  if [ -z "${_target}" ] || [ ! -e "${_cand}" ]; then
    [ -n "${_cand}" ] && rm -f "${_cand}" 2>/dev/null
    return 1
  fi
  if visudo -cf "${_cand}" >/dev/null 2>&1; then
    chown root:root "${_cand}" 2>/dev/null
    chmod 0440 "${_cand}" 2>/dev/null
    mv -f "${_cand}" "${_target}" 2>/dev/null
    return 0
  fi
  _msg "OOPS: Refusing to write invalid sudoers content to ${_target}"
  rm -f "${_cand}" 2>/dev/null
  return 1
}

_mode_detection() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _mode_detection"
  fi
  [ -e "/root/.use.curl.from.packages.cnf" ] && chattr -i /root/.use.curl.from.packages.cnf
  [ -e "/root/.use.curl.from.packages.cnf" ] && rm -f /root/.use.curl.from.packages.cnf
  if [ -e "/var/aegir/.drush/hm.alias.drushrc.php" ] \
    && [ ! -e "/lib/systemd/systemd" ]; then
    _STATUS=UPGRADE
    _msg "MODE: UPGRADE"
    _dedup_xtras_list
    _barracuda_cnf
    if [[ ! " ${_XTRAS_LIST} " =~ (^|[[:space:]])CSF([[:space:]]|$) ]]; then
      if [ -n "${_XTRAS_LIST}" ]; then
        _XTRAS_LIST="${_XTRAS_LIST} CSF"
      else
        _XTRAS_LIST="CSF"
      fi
    fi
    ### Hosted systems (the .host8.cnf / .aegir.cc rule) include FTPS and
    ### the image optimize toolchain as part of the service, so upgrades
    ### must converge the existing fleet, not only fresh installs. IMG's
    ### package set is already forced on hosted systems package-side;
    ### listing it makes the policy visible in the cnf-driven list.
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ]; then
      if [[ ! " ${_XTRAS_LIST} " =~ (^|[[:space:]])FTP([[:space:]]|$) ]]; then
        if [ -n "${_XTRAS_LIST}" ]; then
          _XTRAS_LIST="${_XTRAS_LIST} FTP"
        else
          _XTRAS_LIST="FTP"
        fi
      fi
      if [[ ! " ${_XTRAS_LIST} " =~ (^|[[:space:]])IMG([[:space:]]|$) ]]; then
        if [ -n "${_XTRAS_LIST}" ]; then
          _XTRAS_LIST="${_XTRAS_LIST} IMG"
        else
          _XTRAS_LIST="IMG"
        fi
      fi
    fi
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "XTRA: ${_XTRAS_LIST}"
    fi
  elif [ -e "/lib/systemd/systemd" ]; then
    _msg "FATAL ERROR: Something went wrong because /lib/systemd/systemd still exists, exit"
    _clean_pid_exit _mode_detection_a
  else
    _STATUS=INIT
    if [ -d "/var/aegir" ]; then
      if [ -e "/root/.force.reinstall.cnf" ]; then
        ###--------------------###
        _msg "MODE: FORCED INIT"
        _FULL_FORCE_REINSTALL=YES
        _ZOMBIE_HOME="${_vBs}/zombie/${_X_VERSION}-${_NOW}"
        mkdir -p ${_ZOMBIE_HOME}
        # root's alone, as every other park: what keeps an old number below
        # (see the hand-over after deluser) is reachable by nobody else
        chmod 0700 "${_ZOMBIE_HOME}" &> /dev/null
        mv -f /etc/nginx/conf.d/* ${_ZOMBIE_HOME}/ &> /dev/null
        mv -f /var/aegir ${_ZOMBIE_HOME}/ &> /dev/null
        mv -f /var/xdrago ${_ZOMBIE_HOME}/ &> /dev/null
        ### mv -f /root/.my.cnf ${_ZOMBIE_HOME}/ &> /dev/null
        ### mv -f /root/.my.pass.txt ${_ZOMBIE_HOME}/ &> /dev/null
        cp -af /etc/sudoers ${_ZOMBIE_HOME}/ &> /dev/null
        _sd_tmp=$(mktemp /etc/.sudoers.boa.XXXXXX 2>/dev/null)
        if [ -n "${_sd_tmp}" ]; then
          cat /etc/sudoers > "${_sd_tmp}" 2>/dev/null
          sed -i "s/^aegir.*//g" "${_sd_tmp}" &> /dev/null
          _sudoers_commit /etc/sudoers "${_sd_tmp}"
        fi
        # only this user's agent: -f matched every gpg-agent on the box
        id -u aegir &> /dev/null && pkill -9 -u aegir gpg-agent &> /dev/null
        deluser aegir &> /dev/null
        # The number deluser just freed could be given to the next account
        # created, so the moved tree goes to root. It holds directories every
        # account can write -- sites/all/{modules,libraries,themes} (group
        # users) and the site's files/ (group www-data) -- so a name there can
        # be a file an account hard-linked in before the move. Hand it over
        # through a handle that never follows a link and never hands over a
        # hard-linked file (a directory, or a regular file with a single link
        # only), the way _master_reown_in walks the live master, so no
        # account's file is handed to root. A hard-linked file, a link or a
        # FIFO keeps its old owner, freed number included, inside the
        # root-only park.
        _master_reown_in "${_ZOMBIE_HOME}" root:root &> /dev/null
        rm -f /usr/bin/drush
      else
        ###--------------------###
        _msg "FATAL ERROR: Something went wrong, Ægir Master exists but looks broken!"
        _msg "HINT: Please check /var/log/boa/aegir_install.log for details, and then"
        _msg "HINT: run the same install command again to complete installation."
        _msg "HINT: You can also enforce installation with empty control file:"
        _msg "      touch /root/.force.reinstall.cnf -- and then try again."
        _clean_pid_exit _mode_detection_b
      fi
    else
      _msg "MODE: NORMAL INIT"
    fi
    if [ ! -z "${_EASY_SETUP}" ] && [[ ! "${_EASY_SETUP}" =~ "NO" ]]; then
      if [ "${_EASY_SETUP}" != "LOCAL" ]; then
        if [ -z "${_EASY_HOSTNAME}" ] \
          || [ "${_EASY_HOSTNAME}" = "wildcard-enabled-hostname" ]; then
          _msg "FATAL ERROR: You must define also _EASY_HOSTNAME"
          _clean_pid_exit _mode_detection_c
        fi
      fi
    fi
    if [ "${_EASY_SETUP}" = "LOCAL" ]; then
      _msg "INFO: Localhost Setup Mode Active"
      if [[ ! " ${_XTRAS_LIST} " =~ (^|[[:space:]])ADM([[:space:]]|$) ]]; then
        if [ -n "${_XTRAS_LIST}" ]; then
          _XTRAS_LIST="${_XTRAS_LIST} ADM"
        else
          _XTRAS_LIST="ADM"
        fi
      fi
      _AUTOPILOT=YES
      _SSH_PORT=22
      _DNS_SETUP_TEST=NO
      _SMTP_RELAY_TEST=NO
      _LOCAL_NETWORK_IP="127.0.1.1"
      _LOCAL_NETWORK_HN="aegir.local"
    elif [ "${_EASY_SETUP}" = "PUBLIC" ]; then
      _msg "INFO: Public Setup Mode Active"
      if [[ ! " ${_XTRAS_LIST} " =~ (^|[[:space:]])CSF([[:space:]]|$) ]]; then
        if [ -n "${_XTRAS_LIST}" ]; then
          _XTRAS_LIST="${_XTRAS_LIST} CSF"
        else
          _XTRAS_LIST="CSF"
        fi
      fi
      _if_hosted_sys
      if [ "${_hostedSys}" = "YES" ]; then
        if [[ ! " ${_XTRAS_LIST} " =~ (^|[[:space:]])FOO([[:space:]]|$) ]]; then
          if [ -n "${_XTRAS_LIST}" ]; then
            _XTRAS_LIST="${_XTRAS_LIST} FOO"
          else
            _XTRAS_LIST="FOO"
          fi
        fi
        ### The hosted welcome email documents /sqladmin, so hosted boxes
        ### must actually get Adminer -- same auto-add LOCAL mode does.
        if [[ ! " ${_XTRAS_LIST} " =~ (^|[[:space:]])ADM([[:space:]]|$) ]]; then
          if [ -n "${_XTRAS_LIST}" ]; then
            _XTRAS_LIST="${_XTRAS_LIST} ADM"
          else
            _XTRAS_LIST="ADM"
          fi
        fi
        ### FTPS and the image optimize toolchain are part of the hosted
        ### service; seeded here so the generated cnf records the policy.
        if [[ ! " ${_XTRAS_LIST} " =~ (^|[[:space:]])FTP([[:space:]]|$) ]]; then
          if [ -n "${_XTRAS_LIST}" ]; then
            _XTRAS_LIST="${_XTRAS_LIST} FTP"
          else
            _XTRAS_LIST="FTP"
          fi
        fi
        if [[ ! " ${_XTRAS_LIST} " =~ (^|[[:space:]])IMG([[:space:]]|$) ]]; then
          if [ -n "${_XTRAS_LIST}" ]; then
            _XTRAS_LIST="${_XTRAS_LIST} IMG"
          else
            _XTRAS_LIST="IMG"
          fi
        fi
      fi
      _AUTOPILOT=YES
      _SSH_PORT=22
      _MY_HOSTN="${_EASY_HOSTNAME}"
      _MY_FRONT="master.${_EASY_HOSTNAME}"
      _validate_public_ip &> /dev/null
      _MY_OWNIP="${_THISHTIP}"
    fi
    _barracuda_cnf
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "XTRA: ${_XTRAS_LIST}"
    fi
  fi
  # The cnf and its hop flags are read now: refuse a hop the installed
  # Percona cannot make before the apt preamble, the AppArmor switch-off
  # and the hop itself.
  _major_os_upgrade_percona_check
  [ -e "/root/.use.curl.from.packages.cnf" ] && chattr -i /root/.use.curl.from.packages.cnf
  [ -e "/root/.use.curl.from.packages.cnf" ] && rm -f /root/.use.curl.from.packages.cnf
  pkill -9 -f '^[^ ]*systemd-udevd( |$)'

  if [ -e "/var/aegir/.drush/hm.alias.drushrc.php" ]; then
    _DPKG_CNF="confold"
  else
    _DPKG_CNF="confnew"
  fi

  # Recommends stay off here as in the apt-get forms: a box whose image
  # leaves them on would otherwise pull in whole service stacks.
  if [ -x "/opt/local/bin/aptfast" ]; then
    _INSTAPP="/opt/local/bin/aptfast -f -y -q \
      --allow-untrusted \
      -o APT::Install-Recommends=false \
      -o Dpkg::Options::=--force-confmiss \
      -o Dpkg::Options::=--force-confdef \
      -o Dpkg::Options::=--force-${_DPKG_CNF} install"
  else
    _INSTAPP="/usr/bin/aptitude -f -y -q \
      --allow-untrusted \
      -o APT::Install-Recommends=false \
      -o Dpkg::Options::=--force-confmiss \
      -o Dpkg::Options::=--force-confdef \
      -o Dpkg::Options::=--force-${_DPKG_CNF} install"
  fi

  _RMAPP="/usr/bin/aptitude -f -y -q \
    --allow-untrusted \
    -o Dpkg::Options::=--force-confmiss \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-${_DPKG_CNF} remove"

  if [ ! -e "/var/aegir/.drush/hm.alias.drushrc.php" ]; then
    _INSTAPP="${_INSTALL_DIST}"
    _RMAPP="apt-get -y -qq remove"
  fi

  _SRCDIR="/opt/tmp/files"
  rm -rf /var/opt/*
  mkdir -p ${_SRCDIR}
  # Root-owned 0755, not sticky 1777. Nothing unprivileged writes at the top
  # of the scratch root any more -- the children signal inside their own
  # /opt/tmp/state/<user> directories -- so the world-writable grant that made
  # a planted or inherited inode able to block a root writer is simply gone.
  # Sticky never restricted creation anyway, and directories are outside
  # fs.protected_regular entirely, so 1777 could not have been made safe.
  chown root:root /opt/tmp &> /dev/null
  chmod 0755 /opt/tmp &> /dev/null
  find /opt/tmp/boa -type d -exec chmod 0755 {} \; &> /dev/null
  find /opt/tmp/boa -type f -exec chmod 0644 {} \; &> /dev/null
  if [ "${_STATUS}" != "UPGRADE" ]; then
    _STRICT_BIN_PERMISSIONS=NO
  fi
  if [ "${_STRICT_BIN_PERMISSIONS}" = "YES" ]; then
    if [ -x "/bin/dash" ] || [ -x "/usr/bin/dash" ]; then
      _symlink_to_dash
      _switch_to_dash
    elif [ -x "/bin/bash" ] || [ -x "/usr/bin/bash" ]; then
      _symlink_to_bash
      _switch_to_bash
    fi
  fi
  _PHP_SV=${_PHP_FPM_VERSION//[^0-9]/}
  if [ -z "${_PHP_SV}" ] \
    || [ "${_PHP_SV}" = "55" ] \
    || [ "${_PHP_SV}" = "54" ] \
    || [ "${_PHP_SV}" = "53" ] \
    || [ "${_PHP_SV}" = "52" ]; then
    _PHP_SV=84
  fi
  _PHP_CN="www${_PHP_SV}"
}

_check_exception_mycnf() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_exception_mycnf"
  fi
  if [ "${_STATUS}" = "UPGRADE" ]; then
    if [ ! -e "/root/.my.cnf" ]; then
    _msg "EXIT on error due to not found file with your ${_DB_SERVER} root password"
    cat <<EOF

    It appears you don't have required file with your root sql password.
    Create this file first and run this script again:

    echo "[client]" > /root/.my.cnf
    echo "user=root" >> /root/.my.cnf
    echo "password=your_SQL_ROOT_password" >> /root/.my.cnf
    chmod 0600 /root/.my.cnf

EOF
    _msg "EXIT on error due to not found file with your ${_DB_SERVER} root password"
    _clean_pid_exit _check_exception_mycnf_a
    fi
  fi
}

# Diagnostics from the three discovery functions go to stderr: the caller
# captures their stdout as the helper path, so a message printed there became
# the path (a dangling symlink to the message text) and, being non-empty, also
# made the dpkg and find fallbacks unreachable.
# --- internal: run virt-what under strace and parse the helper's exec path
_discover_with_strace() {
  local _path_found=""
  if ! command -v strace >/dev/null 2>&1; then
    _msg "strace not available, skipping strace-based discovery" >&2
    echo ""
    return 0
  fi
  # Temporarily extend PATH so virt-what can exec the helper for strace to see.
  PATH="${PATH}:${_CANDIDATE_PATHS}" strace -f -qq -e trace=execve -o "${_TRACE}" virt-what >/dev/null 2>&1

  # mawk-safe parsing: pull the first quoted arg from execve("…") and check suffix
  if [ -s "${_TRACE}" ]; then
    _path_found=$(
      awk -v n="${_HELPER_NAME}" '
        /execve\("/ {
          # Find start of execve(" then extract up to next quote
          i = index($0, "execve(\"")
          if (i) {
            s = substr($0, i + 8)         # after execve("
            j = index(s, "\"")
            if (j) {
              p = substr(s, 1, j - 1)     # the path inside quotes
              if (p ~ ("/" n "$")) { print p; exit }
            }
          }
        }
      ' "${_TRACE}"
    )
  fi
  rm -f "${_TRACE}"

  if [ -n "${_path_found}" ] && [ -x "${_path_found}" ]; then
    _msg "strace discovered helper at: ${_path_found}" >&2
    echo "${_path_found}"
    return 0
  fi
  _msg "strace discovery failed" >&2
  echo ""
  return 0
}

# --- internal: dpkg-based discovery (Debian/Devuan)
_discover_with_dpkg() {
  local _p=""
  if command -v dpkg >/dev/null 2>&1; then
    _p=$(dpkg -L virt-what 2>/dev/null | grep -E "/${_HELPER_NAME}$" | head -n1)
    if [ -n "${_p}" ] && [ -x "${_p}" ]; then
      _msg "dpkg discovered helper at: ${_p}" >&2
      echo "${_p}"
      return 0
    fi
  fi
  echo ""
  return 0
}

# --- internal: filesystem search fallback (bounded)
_discover_with_find() {
  local _p=""
  # Keep it bounded to /usr to stay fast/noisy-free.
  _p=$(find /usr -maxdepth 4 -type f -name "${_HELPER_NAME}" 2>/dev/null | head -n1)
  if [ -n "${_p}" ] && [ -x "${_p}" ]; then
    _msg "find discovered helper at: ${_p}" >&2
    echo "${_p}"
    return 0
  fi
  echo ""
  return 0
}

# --- main: ensure symlink
_ensure_virt_what_helper_symlink() {
  # If the symlink already exists and is working, nothing to do.
  if [ -L "${_SYMLINK}" ] && [ -x "${_SYMLINK}" ] && [ -e "$(readlink -f "${_SYMLINK}")" ]; then
    _msg "Symlink already present and valid: ${_SYMLINK} -> $(readlink -f "${_SYMLINK}")"
    return 0
  fi

  local _helper_path=""
  _helper_path="$(_discover_with_strace)"
  if [ -z "${_helper_path}" ]; then
    _helper_path="$(_discover_with_dpkg)"
  fi
  if [ -z "${_helper_path}" ]; then
    _helper_path="$(_discover_with_find)"
  fi

  if [ -z "${_helper_path}" ]; then
    echo "ERROR: Could not locate ${_HELPER_NAME} anywhere under /usr." 1>&2
    return 1
  fi

  # Safety: if a non-symlink file already exists at the target, back it up once.
  if [ -e "${_SYMLINK}" ] && [ ! -L "${_SYMLINK}" ]; then
    _msg "Backing up existing non-symlink at ${_SYMLINK} to ${_SYMLINK}.orig"
    mv -f "${_SYMLINK}" "${_SYMLINK}.orig"
  fi

  ln -sfn "${_helper_path}" "${_SYMLINK}"
  if [ -x "${_SYMLINK}" ]; then
    _msg "Symlink created: ${_SYMLINK} -> ${_helper_path}"
    return 0
  else
    echo "ERROR: Failed to create working symlink ${_SYMLINK} -> ${_helper_path}" 1>&2
    return 2
  fi
}

###
### Fix VM system detection
###
_fix_virt_what() {
  _VIRT_TEST="$(which virt-what)"
  if [ -n "${_VIRT_TEST}" ] && [ -x "${_VIRT_TEST}" ]; then
    _SHELL_TEST_A=$(grep -I -o "\#\!.*/usr/bin/sh" ${_VIRT_TEST} 2>&1)
    _SHELL_TEST_B=$(grep -I -o "\#\!.*/bin/sh" ${_VIRT_TEST} 2>&1)
    if [[ "${_SHELL_TEST_A}" =~ "/usr/bin/sh" ]]; then
      sed -i "s/\/usr\/bin\/sh/\/bin\/dash/g" ${_VIRT_TEST}
    fi
    if [[ "${_SHELL_TEST_B}" =~ "/bin/sh" ]]; then
      sed -i "s/\/bin\/sh/\/bin\/dash/g" ${_VIRT_TEST}
    fi
    _HELPER_NAME="virt-what-cpuid-helper"
    _SYMLINK="/usr/sbin/${_HELPER_NAME}"
    _TRACE="/tmp/virtwhat.$$.strace"
    # Extra dirs we temporarily expose to PATH so virt-what can exec the helper for strace discovery
    _CANDIDATE_PATHS="/usr/libexec:/usr/lib/x86_64-linux-gnu:/usr/lib64/virt-what:/usr/lib/virt-what"
    if [ ! -e "${_SYMLINK}" ]; then
      echo "INFO: virt-what tool requires small update, fixing..."
      if ! command -v strace &> /dev/null; then
        _apt_clean_update
        apt-get install strace ${_aptYesUnth}
      fi
      _ensure_virt_what_helper_symlink
    fi
  fi
}

###
### Fix or install VM system detection
###
_fix_or_install_virt_what() {
  _VIRT_TEST="$(which virt-what)"
  if [ -n "${_VIRT_TEST}" ] && [ -x "${_VIRT_TEST}" ]; then
    _fix_virt_what
  else
    echo "INFO: installing required virt-what tool ..."
    if [ ! -e "/etc/apt/apt.conf.d/00sandboxoff" ] \
      && [ -e "/etc/apt/apt.conf.d" ]; then
      echo "APT::Sandbox::User \"root\";" > /etc/apt/apt.conf.d/00sandboxoff
    fi
    _apt_clean_update
    apt-get install virt-what ${_aptYesUnth}
    wait
    _fix_virt_what
  fi
}

_virt_detection() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _virt_detection"
  fi
  _fix_or_install_virt_what
  _VIRT_TOOL="$(which virt-what)"
  if [ -x "${_VIRT_TOOL}" ]; then
    _VIRT_TEST=$(virt-what 2>&1)
    _VIRT_TEST=$(echo -n ${_VIRT_TEST} | fmt -su -w 2500 2>&1)
    if [[ "${_VIRT_TEST}" =~ "program not found" ]]; then
      _msg "ERROR: virt-what says: ${_VIRT_TEST}"
      _msg "ERROR: virt-what detection fails for unknown reason, exit"
      _clean_pid_exit _virt_detection
    fi
    if [ ! -e "/root/.allow.any.virt.cnf" ]; then
      if [ -e "/proc/self/status" ]; then
        _VS_GUEST_TEST=$(grep -E "VxID:[[:space:]]*[0-9]{2,}$" /proc/self/status 2> /dev/null)
        _VS_HOST_TEST=$(grep -E "VxID:[[:space:]]*0$" /proc/self/status 2> /dev/null)
      fi
      if [ ! -z "${_VS_HOST_TEST}" ] || [ ! -z "${_VS_GUEST_TEST}" ]; then
        if [ -z "${_VS_HOST_TEST}" ] && [ ! -z "${_VS_GUEST_TEST}" ]; then
          _VIRT_IS="Linux VServer guest"
        else
          if [ ! -z "${_VS_HOST_TEST}" ]; then
            _not_supported_virt "Linux VServer host"
          else
            _not_supported_virt "unknown / not a virtual machine"
          fi
        fi
      else
        if [ -z "${_VIRT_TEST}" ] || [ "${_VIRT_TEST}" = "0" ]; then
          _not_supported_virt "unknown / not a virtual machine"
        elif [[ "${_VIRT_TEST}" =~ "xen-dom0" ]]; then
          _not_supported_virt "Xen privileged domain"
        elif [[ "${_VIRT_TEST}" =~ "linux_vserver-host" ]]; then
          _not_supported_virt "Linux VServer host"
        else
          if [[ "${_VIRT_TEST}" =~ "xen xen-hvm" ]]; then
            _VIRT_TEST="xen-hvm"
          elif [[ "${_VIRT_TEST}" =~ "xen xen-domU" ]]; then
            _VIRT_TEST="xen-domU"
          elif [[ "${_VIRT_TEST}" =~ "virtualbox kvm" ]]; then
            _VIRT_TEST="virtualbox"
          elif [[ "${_VIRT_TEST}" =~ "hyperv qemu" ]]; then
            _VIRT_TEST="hyperv"
          elif [[ "${_VIRT_TEST}" =~ "kvm aws" ]]; then
            _VIRT_TEST="kvm"
          elif [[ "${_VIRT_TEST}" =~ "redhat kvm" ]]; then
            _VIRT_TEST="redhat-kvm"
          elif [[ "${_VIRT_TEST}" =~ "openvz lxc" ]]; then
            _VIRT_TEST="openvz"
          fi
          case "${_VIRT_TEST}" in
            hyperv)      _VIRT_IS="Microsoft Hyper-V" ;;
            kvm)         _VIRT_IS="Linux KVM guest" ;;
            lxc)         _VIRT_IS="Linux Containers (LXC)" ;;
            openvz)      _VIRT_IS="OpenVZ Containers" ;;
            parallels)   _VIRT_IS="Parallels guest" ;;
            redhat-kvm)  _VIRT_IS="Red Hat KVM guest" ;;
            virtualbox)  _VIRT_IS="VirtualBox guest" ;;
            vmware)      _VIRT_IS="VMware ESXi guest" ;;
            xen-domU)    _VIRT_IS="Xen paravirtualized guest domain" ;;
            xen-hvm)     _VIRT_IS="Xen guest fully virtualized (HVM)" ;;
            xen)         _VIRT_IS="Xen guest" ;;
            *)  _not_supported_virt "${_VIRT_TEST}"
            ;;
          esac
        fi
      fi
      if [ "${_AUTOPILOT}" = "NO" ]; then
        echo
      fi
      _msg "VIRT: This system is supported: ${_VIRT_IS}"
      echo
      if [ -n "${_LOG_INFO}" ] && [ -n "${_LOG_ERRR}" ]; then
        _msg "HINT: Commands to run in another terminal window to watch details"
        _msg "INFO: tail -f ${_LOG_INFO}"
        _msg "ERRR: tail -f ${_LOG_ERRR}"
      fi
    else
      if [ -z "${_VIRT_TEST}" ] || [ "${_VIRT_TEST}" = "0" ]; then
        _VIRT_TEST="unknown / not a virtual machine"
      fi
      if [ "${_AUTOPILOT}" = "NO" ]; then
        echo
      fi
      _msg "WARN: This system is not supported: ${_VIRT_TEST}"
    fi
  fi
}

_os_detection_minimal() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _os_detection_minimal"
  fi
  _APT_UPDATE="apt-get update"
  _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
  _OS_LIST="excalibur daedalus chimaera beowulf buster bullseye bookworm trixie"
  for e in ${_OS_LIST}; do
    if [ "${e}" = "${_OS_CODE}" ]; then
      _APT_UPDATE="apt-get update --allow-releaseinfo-change"
    fi
  done
}

_apt_clean_update_no_releaseinfo_change() {
  _mrun "apt-get update -qq"
}

#
# Return 0 only if a sources.list file is present, non-empty and carries at
# least one usable 'deb'/'deb-src' line (scheme://host suite ...). Guards
# against an empty file or hostless 'deb http://  suite' lines that break apt.
_apt_sources_list_is_valid() {
  local _f="${1}"
  [ -s "${_f}" ] || return 1
  grep -Eq \
    '^[[:space:]]*deb(-src)?[[:space:]]+(\[[^]]*\][[:space:]]+)?[a-z][a-z0-9+.-]*://[^[:space:]/][^[:space:]]*[[:space:]]+[^[:space:]]+' \
    "${_f}" 2> /dev/null || return 1
  return 0
}

#
# Snapshot the current sources.list to a timestamped forensic copy, but ONLY
# when it validates. A plain copy (never a move), so the live file survives if
# the rewrite that follows fails. These copies are for the operator/history;
# they are deliberately NOT used to auto-restore (see the canonical fallback).
_apt_sources_list_backup() {
  if _apt_sources_list_is_valid "${_aptLiSys}"; then
    cp -af "${_aptLiSys}" \
      "${_vBs}/sources.list-pre-${_xSrl}-${_X_VERSION}-${_NOW}" 2> /dev/null
  fi
}

#
# Last resort when the preferred/fastest-mirror generation produced no usable
# file: write a minimal sources.list at the OFFICIAL upstream mirror. That
# mirror is a redirector that is effectively always reachable -- it is NOT
# speed/quality-filtered like our own mirror check, but a working official
# mirror beats restoring a stored copy that may pin a dead mirror. A later
# successful run overwrites this with the preferred mirror.
_apt_sources_list_write_canonical() {
  local _c="${_OS_CODE}"
  local _hdr _m _sm _sec _updates
  if [ -z "${_c}" ]; then
    _msg "ERROR: no OS codename; cannot build a canonical ${_aptLiSys}"
    return 1
  fi
  ### Mirror the primary generator's host/suite mapping so the fallback is a
  ### genuinely working file: archived releases live on the archive mirror and
  ### have no live -updates suite.
  _updates=YES
  if [ "${_OS_DIST}" = "Devuan" ]; then
    _hdr="## DEVUAN MAIN REPOSITORIES (canonical fallback)"
    _m="http://deb.devuan.org/merged"
    _sec="${_c}-security"
    # From the list only, never a probe: this fallback exists for the moment
    # the network or the stored file cannot be trusted.
    case " ${_ARCHIVED_DEVUAN_SUITES:-beowulf} " in
      *" ${_c} "*)
        _m="${_ARCHIVE_DEVUAN_MIRROR:-http://archive.devuan.org/merged}"
        _updates=NO
        ;;
    esac
    _sm="${_m}"
  elif [ "${_OS_DIST}" = "Debian" ]; then
    _hdr="## DEBIAN MAIN REPOSITORIES (canonical fallback)"
    _m="http://${_DEBIAN_LIVE_MIRROR:-deb.debian.org}/debian"
    _sm="http://${_DEBIAN_SECURITY_MIRROR:-security.debian.org}/debian-security"
    _sec="${_c}-security"
    # From the list only, never a probe (same reason as the Devuan arm): an
    # archived release lives on the archive, whose security pool keeps the
    # old <suite>/updates naming for the releases archived under it.
    case " ${_ARCHIVED_DEBIAN_SUITES:-jessie stretch buster} " in
      *" ${_c} "*)
        _m="http://${_ARCHIVE_DEBIAN_MIRROR:-archive.debian.org}/debian"
        _sm="http://${_ARCHIVE_DEBIAN_MIRROR:-archive.debian.org}/debian-security"
        _updates=NO
        ;;
    esac
    case "${_c}" in
      jessie|stretch|buster)
        _sec="${_c}/updates"
        ;;
    esac
  else
    _msg "ERROR: cannot build a canonical ${_aptLiSys} for OS '${_OS_DIST}'"
    return 1
  fi
  { echo "${_hdr}"
    echo "deb ${_m} ${_c} main contrib non-free"
    [ "${_updates}" = "YES" ] && echo "deb ${_m} ${_c}-updates main contrib non-free"
    echo "deb ${_sm} ${_sec} main contrib non-free"
  } > "${_aptLiSys}" 2> /dev/null
  if _apt_sources_list_is_valid "${_aptLiSys}"; then
    _msg "NOTE: Wrote canonical ${_aptLiSys} at official mirror"
    return 0
  fi
  _msg "ERROR: Failed to write canonical ${_aptLiSys}"
  return 1
}

#
# Called AFTER a (re)generation: if the preferred-mirror file is missing or has
# no usable deb line, enforce the canonical official-mirror version rather than
# restoring a backup (a backup may pin a mirror that is no longer reliable). The
# next successful preferred-mirror run overwrites it.
_apt_sources_list_verify_or_canonical() {
  if _apt_sources_list_is_valid "${_aptLiSys}"; then
    return 0
  fi
  _msg "NOTE: Generated ${_aptLiSys} is missing or invalid; enforcing canonical mirror"
  _apt_sources_list_write_canonical
}

_turn_on_password_update() {
  if [ -e "/root/.mysql.no.new.password.cnf" ]; then
    chattr -i /root/.mysql.no.new.password.cnf
    rm -f /root/.mysql.no.new.password.cnf
  fi
  if [ ! -e "/root/.mysql.yes.new.password.cnf" ]; then
    touch /root/.mysql.yes.new.password.cnf
    chattr +i /root/.mysql.yes.new.password.cnf
  fi
}

_os_detection() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _os_detection"
  fi

  _OS_DIST=$(lsb_release -ar 2>/dev/null | grep -i distributor | cut -s -f2)
  _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)

  if [ "${_OS_DIST}" = "Debian" ]; then
    if [ "${_OS_CODE}" = "trixie" ] \
      || [ "${_OS_CODE}" = "bookworm" ] \
      || [ "${_OS_CODE}" = "bullseye" ] \
      || [ "${_OS_CODE}" = "buster" ] \
      || [ "${_OS_CODE}" = "stretch" ] \
      || [ "${_OS_CODE}" = "jessie" ]; then
      _isSupportedOS=YES
    else
      _not_supported_os
    fi
  elif [ "${_OS_DIST}" = "Devuan" ]; then
    if [ "${_OS_CODE}" = "excalibur" ] \
      || [ "${_OS_CODE}" = "daedalus" ] \
      || [ "${_OS_CODE}" = "chimaera" ] \
      || [ "${_OS_CODE}" = "beowulf" ]; then
      _isSupportedOS=YES
    else
      _not_supported_os
    fi
  else
    _not_supported_os
  fi

  _DB_SERVER=Percona
  ### A step to 8.4 that a gate holds in this run stays held.
  if [ "${_OS_CODE}" = "excalibur" ] && [ "${_SQL_STEP_HELD}" != "YES" ]; then
    _DB_SERIES=8.4
    _DBS_VRN=8.4
  fi

  _NGINX_FORWARD_SECRECY=YES
  _NGINX_SPDY=YES
  ### Fallback only -- the cnf is already sourced by now, so an
  ### unconditional YES here would clobber an operator _NGINX_KTLS=NO
  ### and kill the KTLS opt-out lever.
  if [ -z "${_NGINX_KTLS}" ]; then
    _NGINX_KTLS=YES
  fi
  ### Same fallback shape: never clobber an operator _NGINX_QUIC_BPF=NO.
  if [ -z "${_NGINX_QUIC_BPF}" ]; then
    _NGINX_QUIC_BPF=YES
  fi
  if [ "${_DB_SERIES}" = "8.4" ]; then
    _DBS_VRN="${_PERCONA_8_4_VRN}"
    ### Not on a replication standby: this arms the rotation by DESTROYING the
    ### opt-out marker, so leaving it out is what lets the opt-out survive on a
    ### replica whose root credentials the active owns.
    [ -e "/root/.standby.cnf" ] || _turn_on_password_update
  elif [ "${_DB_SERIES}" = "8.0" ]; then
    _DBS_VRN="${_PERCONA_8_0_VRN}"
  elif [ "${_DB_SERIES}" = "5.7" ]; then
    _DBS_VRN="${_PERCONA_5_7_VRN}"
  else
    _DB_SERIES=5.7
    _DBS_VRN="${_PERCONA_5_7_VRN}"
  fi
  _SPINNER=NO
  _SKIP_LEGACY_PHP=YES

  echo " "
  _thiSys="${_OS_DIST}/${_OS_CODE}"
  _thiSys="$(cat /etc/hostname 2>/dev/null | tr -d '\n' || hostname -f 2>/dev/null) ${_thiSys}"
  _msg "Ægir on ${_thiSys}"
  echo " "
}

_check_boa_php_compatibility() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_boa_php_compatibility"
  fi
  if [[ "${_PHP_MULTI_INSTALL}" =~ "8.6" ]] \
    || [[ "${_PHP_MULTI_INSTALL}" =~ "8.5" ]] \
    || [[ "${_PHP_MULTI_INSTALL}" =~ "8.4" ]] \
    || [[ "${_PHP_MULTI_INSTALL}" =~ "8.3" ]]; then
    _DO_NOTHING=YES
  else
    _msg "ERROR: This BOA version depends on PHP 8.3 or newer"
    _msg "Please add at least 8.3 to _PHP_MULTI_INSTALL"
    _msg "in /root/.barracuda.cnf before trying again"
    _msg "NOTE: You can still install also legacy PHP 7.x, 8.x and 5.6 versions"
    _msg "NOTE: but you must also include at least 8.3 to support Drupal 10"
    _msg "Bye"
    _clean_pid_exit _check_boa_php_compatibility_a
  fi

  if [ "${_PHP_FPM_VERSION}" = "8.3" ] \
    || [ "${_PHP_FPM_VERSION}" = "8.4" ] \
    || [ "${_PHP_FPM_VERSION}" = "8.5" ] \
    || [ "${_PHP_FPM_VERSION}" = "8.6" ]; then
    _SUPPORTED_FPM=YES
  else
    _SUPPORTED_FPM=NO
  fi

  if [ "${_PHP_CLI_VERSION}" = "8.3" ] \
    || [ "${_PHP_CLI_VERSION}" = "8.4" ] \
    || [ "${_PHP_CLI_VERSION}" = "8.5" ] \
    || [ "${_PHP_CLI_VERSION}" = "8.6" ]; then
    _SUPPORTED_CLI=YES
  else
    _SUPPORTED_CLI=NO
  fi

  if [ "${_SUPPORTED_FPM}" = "NO" ] \
    || [ "${_SUPPORTED_CLI}" = "NO" ]; then
    _msg "ERROR: This BOA version depends on PHP 8.3 or newer"
    _msg "Please change _PHP_FPM_VERSION and _PHP_CLI_VERSION to 8.3 or newer"
    _msg "in /root/.barracuda.cnf before trying again"
    _msg "NOTE: You can still install also legacy PHP 7.x, 8.x and 5.6 versions"
    _msg "NOTE: but you must use as default version 8.3 to support Drupal 10"
    _msg "Bye"
    _clean_pid_exit _check_boa_php_compatibility_b
  fi
}

_check_boa_version() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_boa_version"
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Checking BARRACUDA version..."
  fi
  if [ -e "/var/log/barracuda_log.txt" ]; then
    _SERIES_TEST=$(cat /var/log/barracuda_log.txt 2>&1)
    if [ "${_tRee}" = "lts" ] \
      && [[ "${_SERIES_TEST}" =~ "Barracuda ${_rLsn}-pro" ]]; then
      _msg "ERROR: Your system has been already upgraded to ${_rLsn}-pro"
      _msg "You can not downgrade back to previous/older/lts BOA version"
      _msg "Please use 'barracuda up-pro system' to upgrade this server"
      _msg "Bye"
      _clean_pid_exit _check_boa_version_a
    fi
    if [[ "${_SERIES_TEST}" =~ "BOA-5." ]] \
      || [[ "${_SERIES_TEST}" =~ "BOA-4." ]]; then
      _VERSIONS_TEST_RESULT=OK
    else
      _msg "ERROR: This barracuda installer can be used only when the system"
      _msg "has been already upgraded to BOA-4.x or BOA-5.x release"
      _msg "Please run 'barracuda up-${_tRee}' full upgrade first!"
      _msg "Bye"
      _clean_pid_exit _check_boa_version_b
    fi
    if [[ "${_SERIES_TEST}" =~ "BOA-4." ]] \
      || [[ "${_SERIES_TEST}" =~ "BOA-5." ]]; then
      if [[ "${_X_VERSION}" =~ "BOA-4." ]] \
        || [[ "${_X_VERSION}" =~ "BOA-5." ]]; then
        _VERSIONS_TEST_RESULT=OK
      else
        _msg "ERROR: Your system has been already upgraded to modern BOA"
        _msg "You can not downgrade back to legacy or previous stable version"
        _msg "Please use 'barracuda up-${_tRee}' to upgrade this system"
        _msg "Bye"
        _clean_pid_exit _check_boa_version_c
      fi
    fi
  fi
}

# Enable hidepid=2 on /proc, with the adm group as the visibility-exempt
# gid. Closes the cross-tenant /proc/<pid>/cmdline disclosure class that
# the security audit found in many sites (mysql -p<pwd>, mydumper
# --password=, duplicity s3://KEY:SECRET@..., etc.):
#
#   hidepid=2 makes non-root users see only their own processes in /proc.
#   gid=<adm> exempts members of the adm group from that restriction.
#
# aegir is added to adm here so hostmaster operations can still pgrep
# system services (mysql, nginx, php-fpm) it cares about. Per-Octopus
# system users (o1, o2, …) and lshell-restricted .ftp accounts are
# deliberately NOT in adm — they retain only own-process visibility,
# which is the cross-tenant boundary the audit is enforcing.
#
# Idempotent: the existing /proc fstab line is rewritten (if any) and
# the running /proc mount is remounted with the new options. Re-running
# the function keeps the same state.
_check_proc_hidepid() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_proc_hidepid"
  fi
  if [ -n "$(getent passwd aegir 2>/dev/null)" ] \
    && ! id -nG aegir 2>/dev/null | tr ' ' '\n' | grep -qx adm; then
    usermod -aG adm aegir &> /dev/null
  fi
  if [ ! -d "/proc/1" ]; then
    return 0
  fi
  local _admGid
  _admGid=$(getent group adm | cut -d: -f3 2>/dev/null)
  if [ -z "${_admGid}" ]; then
    return 0
  fi
  if ! grep -qE '^proc[[:space:]]+/proc[[:space:]].*hidepid' /etc/fstab 2>/dev/null; then
    sed -i '/^proc[[:space:]]\+\/proc[[:space:]]/d' /etc/fstab
    echo "proc            /proc           proc    defaults,hidepid=2,gid=${_admGid}  0  0" >> /etc/fstab
  fi
  mount -o remount,hidepid=2,gid=${_admGid} /proc &> /dev/null
}

# Generate /root/.my.proxysql_adm.cnf (mode 0600) from the proxysql
# admin password file. Callers then connect via:
#   mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf
# which keeps the password out of /proc/<mysql-pid>/cmdline. This
# replaces the older pattern `mysql -uadmin -p${_PROXYSQL_PASSWORD}
# -h127.0.0.1 -P6032 --protocol=tcp` that exposed the cleartext
# password to any local user reading /proc during the mysql process's
# lifetime. Returns 0 on success, 1 if the source password file is
# missing or empty.
_write_proxysql_adm_cnf() {
  local _src="/root/.my.proxysql_adm_pwd.txt"
  local _dst="/root/.my.proxysql_adm.cnf"
  local _pwd
  if [ ! -s "${_src}" ]; then
    return 1
  fi
  _pwd=$(tr -d '\n' < "${_src}")
  # Create with 0600 root:root before any content is written.
  install -m 0600 -o root -g root /dev/null "${_dst}"
  cat > "${_dst}" <<PROXYSQL_CNF
[client]
user=admin
password="${_pwd}"
host=127.0.0.1
port=6032
protocol=tcp
PROXYSQL_CNF
  return 0
}

# Generate /root/.my.cluster_root.cnf (mode 0600) from the cluster
# root password file plus a caller-provided host/port. Callers connect
# via mysql --defaults-extra-file=/root/.my.cluster_root.cnf, keeping
# the cluster root password out of /proc/<mysql-pid>/cmdline.
#
# Usage: _write_cluster_root_cnf <host> <port>
# Returns 0 on success, 1 if the source password file is missing.
_write_cluster_root_cnf() {
  local _host="${1:-127.0.0.1}"
  local _port="${2:-3306}"
  local _src="/root/.my.cluster_root_pwd.txt"
  local _dst="/root/.my.cluster_root.cnf"
  local _pwd
  if [ ! -s "${_src}" ]; then
    return 1
  fi
  _pwd=$(tr -d '\n' < "${_src}")
  install -m 0600 -o root -g root /dev/null "${_dst}"
  cat > "${_dst}" <<CLUSTER_CNF
[client]
user=root
password="${_pwd}"
host=${_host}
port=${_port}
protocol=tcp
CLUSTER_CNF
  return 0
}

# Idempotently append a line to a sudoers file, validating the resulting
# file with visudo(8) before it goes live (via _sudoers_commit). The
# presence check makes a repeated call a no-op, which also prevents the
# duplicate INIT-branch appends that the unconditional fresh-install paths
# in master.sh.inc / satellite.sh.inc produced on every re-run. When visudo
# is not yet available the historical guarded append is used so a first
# install is never blocked on a missing validator.
#
# Usage: _sudoers_safe_append <file> <line> [match]
#   match defaults to <line>; pass a shorter prefix (e.g. "<user> ALL=NOPASSWD")
#   to treat any existing line starting with it as already present, which
#   preserves the prior per-user grep semantics for /etc/sudoers.
# A line counts only as a whole line, or with a match as a line starting
# with it: a substring test took another account's line ("xo1 ALL=...") for
# this one's ("o1 ALL=..."), so the shorter name never got its lines; the
# next pass adds them.
# Returns 0 on append or no-op, 1 on error.
_sudoers_safe_append() {
  local _file="${1}"
  local _line="${2}"
  local _match="${3:-${2}}"
  local _tmp _have
  if [ -z "${_file}" ] || [ -z "${_line}" ]; then
    return 1
  fi
  if [ -e "${_file}" ]; then
    if [ "${_match}" = "${_line}" ]; then
      grep -qxF -- "${_line}" "${_file}" 2>/dev/null && return 0
    else
      while IFS= read -r _have || [ -n "${_have}" ]; do
        [[ "${_have}" == "${_match}"* ]] && return 0
      done 2>/dev/null < "${_file}"
    fi
  fi
  if ! command -v visudo >/dev/null 2>&1; then
    echo "${_line}" >> "${_file}"
    chmod 0440 "${_file}" 2>/dev/null
    return 0
  fi
  _tmp=$(mktemp "$(dirname "${_file}")/.sudoers.boa.XXXXXX" 2>/dev/null)
  if [ -z "${_tmp}" ] || [ ! -e "${_tmp}" ]; then
    return 1
  fi
  [ -e "${_file}" ] && cat "${_file}" > "${_tmp}" 2>/dev/null
  echo "${_line}" >> "${_tmp}"
  _sudoers_commit "${_file}" "${_tmp}"
}

# Each user's nginx line in /etc/sudoers names the one verb provision and the
# panel call, reload: the bare init script let the user run any verb of it as
# root (stop, destroy). Validated by visudo before it goes live; a no-op once
# no bare line is left.
_sudoers_nginx_reload_only() {
  local _file="/etc/sudoers"
  local _re='^([a-z0-9][a-z0-9_.-]*) ALL=NOPASSWD: /etc/init\.d/nginx[[:space:]]*$'
  local _tmp
  grep -qE "${_re}" "${_file}" 2>/dev/null || return 0
  _tmp=$(mktemp "$(dirname "${_file}")/.sudoers.boa.XXXXXX" 2>/dev/null)
  if [ -z "${_tmp}" ] || [ ! -e "${_tmp}" ]; then
    return 1
  fi
  sed -E "s#${_re}#\\1 ALL=NOPASSWD: /etc/init.d/nginx reload#" "${_file}" > "${_tmp}" \
    || { rm -f "${_tmp}"; return 1; }
  _sudoers_commit "${_file}" "${_tmp}"
}

# A file BOA just wrote that names a hosted account's own nginx files is
# pointed at root's judged copies before any configtest reads it, when the
# store is armed; not armed, ngxstore only puts account paths back that it
# finds switched.
_nginx_acct_store_sync() {
  [ -x /opt/local/bin/ngxstore ] || return 0
  env -i PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin \
    timeout 300 /opt/local/bin/ngxstore sync --quiet > /dev/null 2>&1
  return 0
}

# The database broker's (boa-dbctl) sudo line for account $1 in
# /etc/sudoers.d/boa-dbctl, validated and matched as a whole line as
# _sudoers_safe_append does. The line alone changes nothing: the broker
# serves an account only while its root-owned /data/conf/<oN>_db_broker.txt
# exists.
_dbctl_sudo_line() {
  local _u="${1}"
  local _file="/etc/sudoers.d/boa-dbctl"
  local _line _tmp
  [[ "${_u}" =~ ^[a-z][a-z0-9_]{0,31}$ ]] || return 1
  _line="${_u} ALL=NOPASSWD: /usr/local/bin/boa-dbctl"
  if [[ -e "${_file}" ]] && grep -qxF -- "${_line}" "${_file}" 2> /dev/null; then
    return 0
  fi
  if ! command -v visudo > /dev/null 2>&1; then
    echo "${_line}" >> "${_file}"
    chmod 0440 "${_file}" 2> /dev/null
    return 0
  fi
  _tmp=$(mktemp "/etc/sudoers.d/.sudoers.boa.XXXXXX" 2> /dev/null)
  if [[ -z "${_tmp}" || ! -e "${_tmp}" ]]; then
    return 1
  fi
  [[ -e "${_file}" ]] && cat "${_file}" > "${_tmp}" 2> /dev/null
  echo "${_line}" >> "${_tmp}"
  _sudoers_commit "${_file}" "${_tmp}"
}

# The names broker's (ngxname) sudo line for account $1, or for the master's
# backend user, in /etc/sudoers.d/boa-ngxname, as _dbctl_sudo_line writes
# its own. A task asks the broker, before it writes a vhost, whether another
# account or the server's own config serves a host name; the broker takes
# the caller from sudo and answers FREE, HELD or UNREAD only.
_ngxname_sudo_line() {
  local _u="${1}"
  local _file="/etc/sudoers.d/boa-ngxname"
  local _line _tmp
  [[ "${_u}" =~ ^[a-z][a-z0-9_]{0,31}$ ]] || return 1
  _line="${_u} ALL=NOPASSWD: /usr/local/bin/ngxname"
  if [[ -e "${_file}" ]] && grep -qxF -- "${_line}" "${_file}" 2> /dev/null; then
    return 0
  fi
  if ! command -v visudo > /dev/null 2>&1; then
    echo "${_line}" >> "${_file}"
    chmod 0440 "${_file}" 2> /dev/null
    return 0
  fi
  _tmp=$(mktemp "/etc/sudoers.d/.sudoers.boa.XXXXXX" 2> /dev/null)
  if [[ -z "${_tmp}" || ! -e "${_tmp}" ]]; then
    return 1
  fi
  [[ -e "${_file}" ]] && cat "${_file}" > "${_tmp}" 2> /dev/null
  echo "${_line}" >> "${_tmp}"
  _sudoers_commit "${_file}" "${_tmp}"
}

# The shell login's build program's sudo line for one account: written only
# while root allows the build on this server (/root/.allow.shell.build.cnf),
# and taken out again once it does not. What the build installs is what the
# project's own files name, which the account's group can write, so the line
# lets the backend user run code of its choosing as the shell login.
_ftpbuild_sudo_line() {
  local _u="${1}"
  local _file="/etc/sudoers.d/boa-ftp-build"
  local _line _tmp
  [[ "${_u}" =~ ^[a-z][a-z0-9_]{0,31}$ ]] || return 1
  _line="${_u} ALL=(${_u}.ftp) NOPASSWD: /opt/local/bin/boa-ftp-build"
  if [[ ! -e "/root/.allow.shell.build.cnf" ]] || ! getent passwd "${_u}.ftp" > /dev/null 2>&1; then
    [[ -e "${_file}" ]] || return 0
    grep -qxF -- "${_line}" "${_file}" 2> /dev/null || return 0
    _tmp=$(mktemp "/etc/sudoers.d/.sudoers.boa.XXXXXX" 2> /dev/null)
    if [[ -z "${_tmp}" || ! -e "${_tmp}" ]]; then
      return 1
    fi
    grep -vxF -- "${_line}" "${_file}" > "${_tmp}" 2> /dev/null
    if ! command -v visudo > /dev/null 2>&1; then
      chmod 0440 "${_tmp}" 2> /dev/null
      mv -f "${_tmp}" "${_file}"
      return $?
    fi
    _sudoers_commit "${_file}" "${_tmp}"
    return $?
  fi
  if [[ -e "${_file}" ]] && grep -qxF -- "${_line}" "${_file}" 2> /dev/null; then
    return 0
  fi
  if ! command -v visudo > /dev/null 2>&1; then
    echo "${_line}" >> "${_file}"
    chmod 0440 "${_file}" 2> /dev/null
    return 0
  fi
  _tmp=$(mktemp "/etc/sudoers.d/.sudoers.boa.XXXXXX" 2> /dev/null)
  if [[ -z "${_tmp}" || ! -e "${_tmp}" ]]; then
    return 1
  fi
  [[ -e "${_file}" ]] && cat "${_file}" > "${_tmp}" 2> /dev/null
  echo "${_line}" >> "${_tmp}"
  _sudoers_commit "${_file}" "${_tmp}"
}

# A root tool has just made root's, aegir_root's or the master panel's
# database login again (a password rotation, a grant an upgrade gives it):
# where the database broker keeps a baseline of the server's own logins (in
# its registry's schema), the rows are proven and recorded again as they are
# now, so the nightly check does not read the tool's own change as one made
# behind it. A box with no baseline keeps none; a standby takes the rows
# from its source.
_dbctl_rerecord() {
  local _out
  [[ -x "/usr/local/bin/boa-dbctl" && -d "/var/lib/mysql/boa_dbreg" ]] || return 0
  [[ -e "/root/.standby.cnf" ]] && return 0
  if ! _out=$(/usr/local/bin/boa-dbctl baseline rerecord "$@" 2>&1 < /dev/null); then
    _msg "ALRT: the database broker's record of $* was not renewed: ${_out##*$'\n'}"
  fi
  return 0
}

# The broker's sudo line, and the shell login's build program's, for every
# Octopus account, on every barracuda pass:
# the system-only pass a replication standby runs included. A standby never
# runs the Octopus pass that also writes it, and once promoted it serves the
# switched accounts it took over at once.
_dbctl_sudo_lines() {
  local _cnf _u _home
  for _cnf in /root/.*.octopus.cnf; do
    [[ -f "${_cnf}" && ! -L "${_cnf}" ]] || continue
    _u="${_cnf#/root/.}"
    _u="${_u%.octopus.cnf}"
    [[ "${_u}" =~ ^[a-z][a-z0-9_]{0,31}$ ]] || continue
    _home=$(getent passwd "${_u}" 2> /dev/null | cut -d: -f6)
    [[ "${_home%/}" == "/data/disk/${_u}" ]] || continue
    [[ -d "/data/disk/${_u}" && ! -L "/data/disk/${_u}" ]] || continue
    _dbctl_sudo_line "${_u}"
    _ngxname_sudo_line "${_u}"
    _ftpbuild_sudo_line "${_u}"
  done
  # the master's control panel asks the names broker too, as its backend user
  if [[ "$(getent passwd aegir 2> /dev/null | cut -d: -f6)" == "/var/aegir" ]]; then
    _ngxname_sudo_line aegir
  fi
  return 0
}

# A control file whose loss makes BOA act wrongly lives in /etc/boa/control,
# not in /var/log/boa, which is swept by name. The directory is 0755 and
# each file 0644 whatever the umask, so every reader that knows the path can
# open it. _boa_control_put <name> <line>: written through a temp file and
# renamed in place; 1 when it could not be written.
_boa_control_put() {
  local _f="/etc/boa/control/${1}"
  mkdir -p /etc/boa/control &> /dev/null
  chmod 0755 /etc/boa /etc/boa/control &> /dev/null
  if { printf '%s\n' "${2}" > "${_f}.tmp.$$"; } 2> /dev/null \
    && chmod 0644 "${_f}.tmp.$$" \
    && mv -f "${_f}.tmp.$$" "${_f}"; then
    return 0
  fi
  rm -f "${_f}.tmp.$$" 2> /dev/null
  return 1
}

_check_prepare_dirs_permissions() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_prepare_dirs_permissions"
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Cleaning up temp files in /var/opt/"
  fi
  if [ ! -e "/root/.run_post_major_os_upgrade.info" ]; then
    rm -f ${_pthLog}/re-installed-php*-on-post_major_os_upgrade.info
  fi
  rm -rf /var/opt/*
  mkdir -p /var/log/php
  # 0755 root:adm (not 0777): PHP-FPM master runs as root and creates per-pool
  # log files at pool start, before privilege drop; workers inherit the open
  # fd and can append even as a non-root uid. Mode 0777 with no sticky bit
  # previously allowed any local user to enumerate pool/tenant names via
  # directory listing, create shadow files, and delete logs cross-tenant.
  # The glob /var/log/php* matches /var/log/php and any sibling like
  # /var/log/php85 — apply the tighter mode to all of them.
  chown root:adm /var/log/php* &> /dev/null
  chmod 0755 /var/log/php* &> /dev/null
  _dbctl_sudo_lines
  mkdir -p ${_vBs}/dragon/{x,z,t}
  if [ -e "/etc/init.d/buagent" ]; then
    mv -f /etc/init.d/buagent \
      ${_vBs}/buagent-pre-${_xSrl}-${_X_VERSION}-${_NOW} &> /dev/null
  fi
}

_avatars_check_fix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _avatars_check_fix"
  fi
  if [ ! -e "/var/www/nginx-default/profiles/commons/images/avatars" ]; then
    if [ -e "${_bldPth}/aegir/var/commons/images" ]; then
      mkdir -p /var/www/nginx-default/profiles/commons
      cp -af ${_bldPth}/aegir/var/commons/images \
        /var/www/nginx-default/profiles/commons/
      chown -R www-data:www-data /var/www/nginx-default/profiles &> /dev/null
      find /var/www/nginx-default/profiles -type d -exec chmod 0755 {} \; &> /dev/null
      find /var/www/nginx-default/profiles -type f -exec chmod 0644 {} \; &> /dev/null
    fi
  fi
}

_aegir_bin_extra_check_fix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _aegir_bin_extra_check_fix"
  fi
  SDIR="${_bldPth}/aegir/tools/bin"
  _SCRIPTS=(fix-drupal-platform-permissions fix-drupal-site-permissions fix-drupal-platform-ownership fix-drupal-site-ownership fix-drupal-site-symlinks lock-local-drush-permissions)
  if [ ! -x "/usr/local/bin/fix-drupal-site-permissions.sh" ] \
    || [ ! -e "/var/log/boa/fix-drupal-site-permissions-${_xSrl}-${_X_VERSION}.log" ]; then
    if [ -e "${SDIR}/fix-drupal-site-permissions.sh" ]; then
      for _SCRIPT in ${_SCRIPTS[@]}; do
        cp -af ${SDIR}/${_SCRIPT}.sh /usr/local/bin/
        chown root:root /usr/local/bin/${_SCRIPT}.sh
        chmod 700 /usr/local/bin/${_SCRIPT}.sh
      done
      touch /var/log/boa/fix-drupal-site-permissions-${_xSrl}-${_X_VERSION}.log
    fi
  fi
}

_barracuda_log_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _barracuda_log_update"
  fi
  if [ -L "${_mtrInc}/barracuda_log.txt" ]; then
    rm -f ${_mtrInc}/barracuda_log.txt
  fi
  if [ "${_THIS_DB_HOST}" = "localhost" ]; then
    _LOG_DB_HOST=localhost
  elif [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
    || [ "${_THIS_DB_HOST}" = "PROXYSQL" ]; then
    _LOG_DB_HOST=PROXYSQL
  elif [ "${_THIS_DB_HOST}" = "FQDN" ]; then
    _LOG_DB_HOST=FQDN
  else
    _LOG_DB_HOST=REMOTE
  fi
  _LOG_DB_V=$(mysql -V 2>&1 \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
    | head -1)
  # The stamp names what runs, not what was wanted: a build that produced
  # nothing leaves the previous binary in place.
  _LOG_NGX_V=$(/usr/sbin/nginx -v 2>&1 \
    | grep -oE '[0-9]+(\.[0-9]+)+' \
    | head -1)
  _BARRACUDA_VERSION_INFO="$(date) / \
    ${_OS_DIST}.${_OS_CODE} / \
    ${_VIRT_IS} / \
    Barracuda ${_X_VERSION}-${_xSrl} / \
    Nginx ${_LOG_NGX_V:-${_NGINX_VRN}} / \
    PHP-MI ${_PHP_MULTI_INSTALL} / \
    FPM ${_PHP_FPM_VERSION} / \
    CLI ${_PHP_CLI_VERSION} / \
    ${_DB_SERVER}-${_LOG_DB_V}"

  echo "${_BARRACUDA_VERSION_INFO}" | fmt -su -w 2500 >> /var/log/barracuda_log.txt
  echo "${_BARRACUDA_VERSION_INFO}" | fmt -su -w 2500 >> ${_vBs}/barracuda_log.txt

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: New entry added to /var/log/barracuda_log.txt"
  fi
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

#
# What this server asks of AppArmor, and what the last pass applied. The setting
# is read from the control file itself, where its last line wins: a tool may not
# have loaded that file. With no value there the marker files decide. A value that
# is no mode, or a control file that cannot be read, is "undecided": nothing of
# AppArmor is installed, removed or changed then. A run asks once and keeps the
# answer to its end. Sets:
#   _aaAsked   enforce, complain, off, none (kept, no mode chosen) or undecided
#   _aaFrom    setting or markers, empty when undecided
#   _aaValue   the value that is no mode, to be named
#   _aaLine    YES where the control file has a line for the setting
#   _aaKeep    YES where the marker that keeps AppArmor on is there
#   _aaMarks   what the marker files alone say, _aaMarksAt since when
#   _aaDone    the mode the last pass applied, with _aaDoneFrom and _aaDoneAt
# Copied whole into each tool that cannot source this library.
_apparmor_resolve() {
  local _cnf=/root/.barracuda.cnf
  local _rec=/etc/boa/control/apparmor.applied
  local _key='^[[:space:]]*(export[[:space:]]+)?_APPARMOR_MODE[[:space:]]*='
  local _val=$'^[[:space:]"\']*(.*[^[:space:]"\'])?[[:space:]"\']*$'
  local _ok='^(enforce|complain|off|none) (setting|markers) [0-9]+$'
  local _v="" _rc=1
  [ "${_aaResolved}" = "$$" ] && return 0
  _aaResolved=$$
  _aaFrom=markers
  _aaValue=""
  _aaLine=NO
  _aaKeep=NO
  _aaMarks=off
  _aaMarksAt=""
  if [ -e "/root/.keep_apparmor_on.cnf" ]; then
    _aaKeep=YES
    if [ ! -e "/root/.deny.apparmor.cnf" ]; then
      _aaMarks=none
      if [ -e "/root/.activate.apparmor.cnf" ]; then
        _aaMarks=complain
        _aaMarksAt=$(stat -c %Y /root/.activate.apparmor.cnf 2> /dev/null)
      elif [ -e "/root/.enforce.apparmor.cnf" ]; then
        _aaMarks=enforce
        _aaMarksAt=$(stat -c %Y /root/.enforce.apparmor.cnf 2> /dev/null)
      fi
    fi
  fi
  _aaAsked="${_aaMarks}"
  if [ -f "${_cnf}" ]; then
    _v=$(LC_ALL=C grep -aE "${_key}" "${_cnf}" 2> /dev/null)
    _rc=$?
  elif [ -e "${_cnf}" ] || [ -L "${_cnf}" ]; then
    _rc=2
  fi
  if [ "${_rc}" = "0" ]; then
    _aaLine=YES
    _v="${_v##*$'\n'}"
    _v="${_v#*=}"
    _v="${_v%%[[:space:]]#*}"
    [[ "${_v}" =~ ${_val} ]] && _v="${BASH_REMATCH[1]}"
    case "${_v^^}" in
      ENFORCE|COMPLAIN|OFF)
        _aaAsked="${_v,,}"
        _aaFrom=setting
        ;;
      "") ;;
      *)
        _aaAsked=undecided
        _aaFrom=""
        _v="${_v//[^[:print:]]/?}"
        _aaValue="${_v:0:40}"
        ;;
    esac
  elif [ "${_rc}" != "1" ]; then
    _aaAsked=undecided
    _aaFrom=""
  fi
  _aaDone=""
  _aaDoneFrom=""
  _aaDoneAt=""
  if [ -s "${_rec}" ]; then
    read -r _aaDone _aaDoneFrom _aaDoneAt _v < "${_rec}"
    if ! [[ "${_aaDone} ${_aaDoneFrom} ${_aaDoneAt}" =~ ${_ok} ]]; then
      _aaDone=""
      _aaDoneFrom=""
      _aaDoneAt=""
    fi
  fi
  return 0
}

#
# Write down the mode a pass applied and where it came from. The time says since
# when the mode holds, so it stays where only the source changes. The first
# record of a mode the marker files name too begins with the marker's own time.
# Copied whole into each tool that cannot source this library.
_apparmor_record() {
  local _rec=/etc/boa/control/apparmor.applied
  local _at
  _at=$(date +%s)
  if [ -n "${_aaDone}" ]; then
    [ "${1}" = "${_aaDone}" ] && _at="${_aaDoneAt}"
  elif [ "${1}" = "${_aaMarks}" ] && [ -n "${_aaMarksAt}" ]; then
    _at="${_aaMarksAt}"
  fi
  _aaDone="${1}"
  _aaDoneFrom="${2}"
  _aaDoneAt="${_at}"
  mkdir -p /etc/boa/control 2> /dev/null
  chmod 0755 /etc/boa /etc/boa/control 2> /dev/null
  { echo "${1} ${2} ${_at}" > "${_rec}.$$" && chmod 0644 "${_rec}.$$" \
    && mv -f "${_rec}.$$" "${_rec}"; } 2> /dev/null || rm -f "${_rec}.$$" 2> /dev/null
}

#
# Whether AppArmor works on the running kernel: the kernel says so, and profiles
# can be loaded, which some containers do not allow although it does.
# Copied whole into each tool that cannot source this library.
_apparmor_in_kernel() {
  [ "$(cat /sys/module/apparmor/parameters/enabled 2> /dev/null)" = "Y" ] \
    && [ -e "/sys/kernel/security/apparmor/profiles" ]
}

#
# Whether the coming boot would be the first with AppArmor: the running kernel has
# none and was started without its parameter, and the boot loader's file holds
# it, but did not when this boot came up. A guest that is not started from that
# file, as a container or one on its provider's kernel, had it there before its
# boot too: another boot changes nothing. What the file held at the first look
# since the boot is kept in /run, which the boot empties. Where that first look
# finds the parameter, a file younger than the first process was written since:
# told by the kernel's ticks, for a container may show the uptime of its host.
# Sets _aaNext, the parameter in the file, and _aaRan, the running kernel's.
# Copied whole into each tool that cannot source this library.
_apparmor_boot_owed() {
  local _cfg=/boot/grub/grub.cfg
  local _look=/run/boa_apparmor_boot.info
  local _was="" _s="" _f=() _init="" _self="" _hz=""
  _aaNext=""
  if [ -f "${_cfg}" ]; then
    _aaNext=$(awk '$1 ~ /^linux(16|efi)?$/ {
      for (i = NF; i > 1; i--) if ($i ~ /^apparmor=/) { print substr($i, 10); exit }
      exit }' "${_cfg}" 2> /dev/null)
  fi
  _aaRan=$(tr ' ' '\n' 2> /dev/null < /proc/cmdline | sed -n 's/^apparmor=//p' | tail -n 1)
  if [ -s "${_look}" ]; then
    _was=$(cat "${_look}" 2> /dev/null)
  else
    _was="${_aaNext:-none}"
    if [ "${_was}" = "1" ]; then
      read -r _s 2> /dev/null < /proc/1/stat
      read -r -a _f 2> /dev/null <<< "${_s##*) }"
      _init="${_f[19]}"
      _self=$(read -r _s 2> /dev/null < /proc/self/stat
        read -r -a _f 2> /dev/null <<< "${_s##*) }"
        echo "${_f[19]}")
      _hz=$(getconf CLK_TCK 2> /dev/null)
      [[ "${_hz}" =~ ^[1-9][0-9]*$ ]] || _hz=100
      if [[ "${_init}" =~ ^[0-9]+$ ]] && [[ "${_self}" =~ ^[0-9]+$ ]] \
        && [ "$(stat -c %Y "${_cfg}" 2> /dev/null)" -ge $(( $(date +%s) - (_self - _init) / _hz )) ]; then
        _was=none
      fi
    fi
    { echo "${_was}" > "${_look}"; } 2> /dev/null
  fi
  [ "$(cat /sys/module/apparmor/parameters/enabled 2> /dev/null)" = "Y" ] && return 1
  [ "${_aaNext}" = "1" ] && [ "${_was}" != "1" ] && [ "${_aaRan}" != "1" ]
}

#
# What is asked of AppArmor and what is in force, and where the two differ what is
# left to do, a line each, for the report of a pass and for boa info. Tools
# search both for the words of a failure and of a staged kernel: none stands here.
# Copied whole into each tool that cannot source this library.
_apparmor_words() {
  local _aaFs=/sys/kernel/security/apparmor/profiles
  local _cfg=/boot/grub/grub.cfg
  local _in=NO _late=NO _owed=NO _now _by _was _e _c
  case "${_aaAsked}:${_aaFrom}" in
    undecided:*) _by="undecided, _APPARMOR_MODE does not hold a mode" ;;
    *:setting) _by="${_aaAsked}, by _APPARMOR_MODE" ;;
    none:*) _by="kept without a mode, by the marker files" ;;
    off:*) _by="off, as nothing switches it on" ;;
    *) _by="${_aaAsked}, by the marker files" ;;
  esac
  if _apparmor_in_kernel; then
    _in=YES
    read -r _e _c <<< "$(awk '!/\/\/null-/ && !/^:/ { if (/\(enforce\)$/) e++; else if (/\(complain\)$/) c++ }
      END { print e + 0, c + 0 }' "${_aaFs}" 2> /dev/null)"
    case "${_e}:${_c}" in
      0:0) _now="nothing, no profile is loaded" ;;
      *:0) _now="${_e} profiles in enforce mode" ;;
      0:*) _now="${_c} profiles in complain mode" ;;
      *) _now="${_e} profiles in enforce mode, ${_c} in complain mode" ;;
    esac
  elif [ "$(cat /sys/module/apparmor/parameters/enabled 2> /dev/null)" = "Y" ]; then
    _now="nothing, no profile can be loaded here"
  else
    _now="nothing, the kernel runs without AppArmor"
  fi
  echo "AppArmor asked for: ${_by}; in force: ${_now}"
  # A record that came with a restored /etc or an image tells of another server:
  # it counts only while the kernel has AppArmor or the boot that starts it is owed.
  _was="${_aaDone:-${_aaMarks}}"
  if [ "${_was}" != "${_aaAsked}" ] && [ "${_in}" = "NO" ] && ! _apparmor_boot_owed; then
    _was="${_aaMarks}"
  fi
  if [ "${_aaAsked}" = "undecided" ]; then
    echo "AppArmor stays as it is until _APPARMOR_MODE is ENFORCE, COMPLAIN, OFF or empty"
  elif [ "${_aaAsked}" != "${_was}" ]; then
    _late=YES
    # What is taken off between two upgrades is what _apparmor_unwanted allows.
    if [ "${_aaAsked}" = "off" ] && { [ "${_aaFrom}" = "setting" ] \
      || { [ "${_aaKeep}" = "NO" ] && [ "${_aaDoneFrom}" != "setting" ]; }; }; then
      echo "Not applied yet: BOA switches AppArmor off within minutes, or in the coming barracuda upgrade"
    else
      echo "Not applied yet: the coming barracuda upgrade goes from ${_was} to ${_aaAsked}"
    fi
  elif [ "${_in}" = "YES" ]; then
    case "${_aaAsked}:${_e}:${_c}" in
      enforce:0:*|enforce:*:[1-9]*|complain:*:0)
        echo "Not all of it is in ${_aaAsked} mode: a BOA run at work eases it, else the coming barracuda upgrade puts it back"
        ;;
    esac
  fi
  _apparmor_boot_owed && _owed=YES
  case "${_aaAsked}" in
    enforce|complain|none) ;;
    off)
      [ "${_aaNext}" = "1" ] && echo "The coming boot starts AppArmor, ${_cfg} holds apparmor=1: BOA takes that back"
      return 0
      ;;
    *)
      [ "${_owed}" = "YES" ] && echo "The coming boot starts AppArmor: ${_cfg} holds apparmor=1"
      return 0
      ;;
  esac
  if [ "${_in}" = "YES" ]; then
    [ "${_aaNext}" = "0" ] && echo "The coming boot starts without AppArmor, ${_cfg} holds apparmor=0: the coming barracuda upgrade writes it"
    return 0
  fi
  if [ "$(cat /sys/module/apparmor/parameters/enabled 2> /dev/null)" = "Y" ]; then
    echo "The kernel has AppArmor and loads no profile, as in some containers: only the host can change that"
  elif [ "${_owed}" = "YES" ]; then
    echo "AppArmor starts with a reboot that is owed, use 'boa reboot': kernel updates and a major OS upgrade wait for it"
  elif [ "${_late}" = "YES" ]; then
    return 0
  elif [ ! -e "${_cfg}" ]; then
    echo "There is no ${_cfg} here, so BOA cannot start AppArmor: give the kernel apparmor=1 security=apparmor where it is started"
  elif [ "${_aaNext}" != "1" ]; then
    echo "A reboot does not start AppArmor yet, ${_cfg} lacks apparmor=1: the coming barracuda upgrade writes it"
  elif [ "${_aaRan}" = "1" ]; then
    echo "The kernel was started with apparmor=1 and has no AppArmor: it is built without it, or lsm= or security= keeps it out"
  else
    echo "The kernel is not started from ${_cfg}, which holds apparmor=1, as in a container or on a provider's kernel: set it where the kernel is started"
  fi
}

#
# Whether BOA's file for the boot loader holds one of BOA's two lines for off and
# nothing else: the plain one, or the one of a barracuda upgrade that keeps SELinux
# and TOMOYO out as well. Sets _aaOffNow, what the file holds.
# Copied whole into each tool that cannot source this library.
_apparmor_off_ours() {
  _aaOffNow=$(grep -v '^[[:space:]]*$' /etc/default/grub.d/apparmor.cfg 2> /dev/null)
  case "${_aaOffNow}" in
    'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT apparmor=0"') return 0 ;;
    'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT apparmor=0 security=none"') return 0 ;;
  esac
  return 1
}

#
# The mode BOA's own profiles are loaded in, or nothing where none is. Read from
# PHP-FPM's: no package has them, and they come with no mode of their own.
# Copied whole into each tool that cannot source this library.
_apparmor_loaded() {
  awk '/^\/opt\/php[0-9]+\/sbin\/php-fpm \(/ { if (/\(enforce\)$/) e = 1; else if (/\(complain\)$/) c = 1 }
    END { if (e) print "enforce"; else if (c) print "complain" }' \
    /sys/kernel/security/apparmor/profiles 2> /dev/null
}

#
# The mode a run comes back to, in _aaMode: the one the last pass applied. Whatever
# is asked for now, only the AppArmor step of a pass that gets that far applies it.
# Where no pass has written it down yet the marker files say it while they are there,
# for a run that was killed can have left complain mode loaded, or nothing. Once they
# are gone what is loaded says it, never what is asked for. The record can
# come back with a restored /etc or an image, so a mode in it counts only while the
# kernel has AppArmor or the boot that starts it is owed: _aaWasOn says YES then.
_apparmor_start() {
  [ "${_aaStarted}" = "$$" ] && return 0
  _aaStarted=$$
  _apparmor_resolve
  _aaMode=""
  _aaWasOn=NO
  case "${_aaDone}" in
    enforce|complain)
      if _apparmor_in_kernel || _apparmor_boot_owed; then
        _aaMode="${_aaDone}"
        _aaWasOn=YES
      fi
      ;;
    "")
      case "${_aaMarks}" in
        enforce|complain) _aaMode="${_aaMarks}" ;;
        off) _aaMode=$(_apparmor_loaded) ;;
      esac
      ;;
  esac
}

#
# Whether this run comes back to a mode: the profiles stay loaded through it.
_apparmor_mode_chosen() {
  _apparmor_start
  [ -n "${_aaMode}" ]
}

#
# Put AppArmor and auditd back in the boot order, only where no start link is
# left: update-rc.d then writes the init script's own links, and a boot order
# that still starts them stays as it is. A pass with no mode chosen takes them
# out, so every step that turns a chosen mode back on calls this.
_apparmor_boot_links() {
  local _svc
  for _svc in apparmor auditd; do
    [ -x "/etc/init.d/${_svc}" ] || continue
    compgen -G "/etc/rc[S2-5].d/S[0-9][0-9]${_svc}" > /dev/null && continue
    update-rc.d "${_svc}" defaults &> /dev/null
    if compgen -G "/etc/rc[S2-5].d/S[0-9][0-9]${_svc}" > /dev/null; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "ARMR: ${_svc} starts on boot again"
      fi
    else
      _msg "ALRT: ${_svc} is not in the boot order, the next boot will not start it"
    fi
  done
}

#
# Put every profile in a mode. The tools refuse the whole set on any one
# conflict and change nothing, so a refusal is said where a report reads it.
_apparmor_set_mode() {
  local _out
  _out=$("aa-${1}" /etc/apparmor.d/* 2>&1) && return 0
  _msg "ALRT: aa-${1} refused the AppArmor profile set, it stays as it was"
  _msg "ALRT: $(grep -m1 "ERROR" <<< "${_out}" | cut -c1-120)"
  return 1
}

#
# The names the files of the profile folder define, as AppArmor's own parser
# reads them (one file can hold several), a file under disable/ left out.
# Its status is not 0 when a file does not parse: the list then lacks that one.
_apparmor_named() {
  apparmor_parser -q -N /etc/apparmor.d/ 2> /dev/null
}

#
# Keep every profile loaded and in complain mode for the length of a run: the
# running daemons stay attached, where unloading detaches them and loading
# again does not take them back. The files keep the mode they carry, so a run
# that is killed leaves nothing the next boot would load in complain mode where
# enforce is chosen; the parser caches no profile it is told to load this way.
# Status 1 when a profile of the folder is still enforced after it. One whose
# file does not parse any more cannot be told so: the kernel keeps the copy it
# has, in force, which is said once.
_apparmor_load_complain() {
  local _named _left _whole=YES
  command -v apparmor_parser > /dev/null 2>&1 || return 1
  rm -rf /var/cache/apparmor/* &> /dev/null
  apparmor_parser -q -r -C /etc/apparmor.d/ &> /dev/null
  _named=$(_apparmor_named) || _whole=NO
  [ -n "${_named}" ] || return 1
  if [ "${_whole}" = "NO" ] && [ "${_aaBrokenSaid}" != "YES" ]; then
    _left=$(sed -n 's/ (enforce)$//p' /sys/kernel/security/apparmor/profiles 2> /dev/null \
      | grep -vxF -f <(printf '%s\n' "${_named}") | tr '\n' ' ')
    _msg "ALRT: a file in /etc/apparmor.d does not parse${_left:+, still enforced as loaded before: ${_left}}"
    _aaBrokenSaid=YES
  fi
  _left=$(sed -n 's/ (enforce)$//p' /sys/kernel/security/apparmor/profiles 2> /dev/null \
    | grep -m1 -xF -f <(printf '%s\n' "${_named}"))
  [ -z "${_left}" ] && return 0
  _msg "ALRT: AppArmor still enforces ${_left} after loading its profiles in complain mode"
  return 1
}

#
# Unload every profile, and stop auditd with them, for a run that must meet none.
# It leaves complain mode in the files until the run's AppArmor step or its exit
# writes the chosen one, so where enforce is chosen a run killed before that, and
# a major OS upgrade up to the first pass after it, boot in complain mode.
_apparmor_unload() {
  apparmor_parser -r /etc/apparmor.d/* &> /dev/null
  aa-complain /etc/apparmor.d/* &> /dev/null
  service apparmor stop &> /dev/null
  aa-teardown &> /dev/null
  service auditd stop &> /dev/null
}

#
# A step that must meet no enforced profile. A run that keeps the profiles
# loaded has them in complain mode, and only a package's install script loads
# one again, in the mode its file carries (MySQL's aside, see below): that one
# goes back to complain mode. Once the run has put the chosen mode on, it stays
# on. Any other run unloads them all.
_apparmor_aside() {
  [ "${_aaKeptInThisRun}" = "DONE" ] && return 0
  if [ "${_aaKeptInThisRun}" = "YES" ]; then
    if grep -q ' (enforce)$' /sys/kernel/security/apparmor/profiles 2> /dev/null; then
      _apparmor_load_complain
    fi
    return 0
  fi
  if [ -x "/usr/sbin/aa-teardown" ]; then
    aa-teardown &> /dev/null
  fi
}

#
# While a run keeps the profiles loaded ("on"), MySQL's is loaded in complain mode
# whoever loads it: Percona's installer does, in the mode the file carries, and
# starts the new server under it, whose first start may convert every table.
# AppArmor's parser forces complain mode on a name it finds in its own folder for
# that. The name here is a link to a marker in /run, so no profile file changes,
# and what a killed run leaves leads nowhere after a restart. "off" takes both
# away before the chosen mode is loaded, also what a killed barracuda run left
# when Octopus is next. A name an operator put there is not touched here;
# aa-enforce takes away one that is a link, as it always has.
_apparmor_mysql_complain() {
  local _dir=/etc/apparmor.d/force-complain
  local _link="${_dir}/usr.sbin.mysqld"
  local _mark=/run/boa_apparmor_mysql_complain.pid
  if [ "${1}" = "on" ]; then
    [ "${_aaKeptInThisRun}" = "YES" ] || return 0
    if [ -e "${_link}" ] || [ -L "${_link}" ]; then
      [ "$(readlink "${_link}" 2> /dev/null)" = "${_mark}" ] || return 0
    fi
    mkdir -p "${_dir}"
    echo "$$" > "${_mark}"
    ln -sfn "${_mark}" "${_link}"
  else
    rm -f "${_mark}"
    [ "$(readlink "${_link}" 2> /dev/null)" = "${_mark}" ] && rm -f "${_link}"
  fi
  return 0
}

#
# Take out of the kernel each profile no file of the folder names: a package's
# that BOA's replaced under another name, or one whose file is gone. Loading the
# folder again never does that. A process that ran under it runs outside any
# profile then, and is brought back like any other. A child goes with its
# parent, and a list that is not whole takes nothing out.
_apparmor_drop_unnamed() {
  local _aaFs=/sys/kernel/security/apparmor
  local _named _n
  [ -w "${_aaFs}/.remove" ] || return 0
  if ! _named=$(_apparmor_named) || [ -z "${_named}" ]; then
    _msg "ALRT: a file in /etc/apparmor.d does not parse, no loaded profile was taken out"
    return 1
  fi
  while IFS= read -r _n; do
    [ -n "${_n}" ] || continue
    grep -qxF -- "${_n%%//*}" <<< "${_named}" && continue
    printf '%s' "${_n}" > "${_aaFs}/.remove" 2> /dev/null || continue
    _msg "ARMR: ${_n} taken out of AppArmor, no profile file names it"
  done < <(sed -E 's/ \([a-z]+\)$//' "${_aaFs}/profiles" 2> /dev/null | grep -v '^:')
  return 0
}

#
# Put BOA's profile file back where a package's install laid its own, which it
# does once the package was purged, in the chosen mode: BOA's ship in complain
# mode. The two may carry different names, so the package's stays loaded beside
# BOA's until it is taken out by name.
_apparmor_boa_file_back() {
  local _boa="${_locCnf}/apparmor/${1}"
  local _now="/etc/apparmor.d/${1}"
  [ "${_aaKeptInThisRun}" = "YES" ] && [ -f "${_boa}" ] || return 0
  [ "$(head -n 1 "${_boa}")" = "$(head -n 1 "${_now}" 2> /dev/null)" ] && return 0
  cat "${_boa}" > "${_now}" || return 1
  chmod 644 "${_now}"
  if [ "${_aaMode}" = "enforce" ]; then
    sed -i 's/ flags=(complain)//' "${_now}" &> /dev/null
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "ARMR: ${1} is BOA's profile again, not the package's"
  fi
  _apparmor_load_complain
  _apparmor_drop_unnamed
}

#
# A profile in complain mode makes a learning child, parent//null-<program>, for
# a program it runs with no rule (hosting-setup runs crontab from PHP-CLI in an
# install and in every upgrade), and reloading the parent keeps that child in
# complain mode until a reboot, so aa-status counts a profile in complain mode
# on a box in enforce. Barracuda's AppArmor step drops them in either mode, any
# other end of a run only once enforce mode is on: one made in complain mode
# stays until the next pass and harms nothing there.
# Nothing enters it under an enforced parent; only the child goes.
_apparmor_drop_learning_children() {
  local _aaFs=/sys/kernel/security/apparmor
  local _aaChild
  [ -w "${_aaFs}/.remove" ] || return 0
  while IFS= read -r _aaChild; do
    [ -n "${_aaChild}" ] || continue
    printf '%s' "${_aaChild}" > "${_aaFs}/.remove" 2> /dev/null
  done < <(sed -n 's,^\(.*//null-.*\) (complain)$,\1,p' "${_aaFs}/profiles" 2> /dev/null)
  return 0
}

#
# When a run took the profiles out of the chosen mode ("begin", with the tool's
# name) and when it put them back ("end"): what AppArmor logged between the two is
# the run's own. One file a run, named by its start and its pid; one with no end
# is a run that was killed. No failure here is the run's.
_apparmor_window() {
  local _dir=/var/log/boa/apparmor/passes.d
  local _now
  _now=$(date +%s)
  if [ "${1}" = "begin" ]; then
    _aaWindow=""
    mkdir -p "${_dir}" 2> /dev/null && chmod 0700 "${_dir}" 2> /dev/null || return 0
    find "${_dir}" -mindepth 1 -maxdepth 1 -type f -mtime +30 -delete 2> /dev/null
    echo "begin ${_now} ${2}" 2> /dev/null > "${_dir}/${_now}.$$" \
      && _aaWindow="${_dir}/${_now}.$$"
  elif [ -n "${_aaWindow}" ] && [ -f "${_aaWindow}" ]; then
    echo "end ${_now}" 2> /dev/null >> "${_aaWindow}"
    _aaWindow=""
  fi
  return 0
}

#
# Turn AppArmor back on after octopus, in the mode barracuda keeps: the run
# above left every loaded profile in complain mode, so without this the box
# stayed there until the next reboot or barracuda pass. Barracuda's exit handler
# calls it too.
_turn_on_apparmor_after_octopus() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _turn_on_apparmor_after_octopus"
  fi
  _apparmor_mysql_complain off
  if [ "${_aaOffInThisRun}" = "YES" ] && _apparmor_mode_chosen; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "ARMR: Turning AppArmor back on..."
    fi
    _apparmor_boot_links
    rm -rf /var/cache/apparmor/* &> /dev/null
    if [ -x "/etc/init.d/apparmor" ]; then
      service apparmor start &> /dev/null
    fi
    if [ -x "/etc/init.d/auditd" ]; then
      service auditd start &> /dev/null
    fi
    # A run stopped inside the package step of Unbound left the package's file.
    _apparmor_boa_file_back usr.sbin.unbound
    apparmor_parser -r /etc/apparmor.d/* &> /dev/null
    if [ "${_aaMode}" = "complain" ]; then
      _apparmor_set_mode complain
    else
      _apparmor_set_mode enforce && _apparmor_drop_learning_children
    fi
    _apparmor_window end
    rm -f /root/.turn_off_apparmor_in_octopus.cnf
  fi
  # Only a pass applies another mode, so a run that comes back to the old one says
  # what is still asked for. OFF may come sooner, by autoupboa.
  if [ "${_aaOffInThisRun}" = "YES" ] && [ "${_aaAsked}" != "undecided" ]; then
    case "${_aaAsked}:${_aaMode}" in
      enforce:enforce|complain:complain|off:|none:) ;;
      off:*) _msg "NOTE: AppArmor stays ${_aaMode} after this run: off is asked for, and BOA applies it within minutes or in the coming barracuda upgrade" ;;
      *) _msg "NOTE: AppArmor stays ${_aaMode:-off} after this run: ${_aaAsked} is asked for, and a barracuda upgrade applies it" ;;
    esac
  fi
  # Called at the end of the run and again by the EXIT trap: once is enough.
  _aaOffInThisRun=NO
  _aaKeptInThisRun=NO
}

#
# The EXIT trap of a run that switched AppArmor off. Losing its output may be
# what stopped the run, and a debug line would then end this as well.
_apparmor_back_on_exit() {
  trap '' HUP INT TERM PIPE
  _turn_on_apparmor_after_octopus
}

#
# Turn Off AppArmor In Octopus.
_turn_off_apparmor_in_octopus() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _turn_off_apparmor_in_octopus"
  fi
  _aaOffInThisRun=NO
  _apparmor_start
  _isAppArmOn=N
  _apparmor_in_kernel && _isAppArmOn=Y
  # A setting that names no mode changes nothing: with none applied and nothing
  # loaded there is nothing to take off. Profiles BOA never put there, a package's
  # own, are still unloaded for the run, as wherever no mode is applied.
  [ "${_aaAsked}" = "undecided" ] && [ -z "${_aaMode}" ] \
    && ! grep -q . /sys/kernel/security/apparmor/profiles 2> /dev/null && return 0
  # The marker says an earlier run switched it off. Where a mode is chosen that
  # run owed the switch back, so a marker still here means it was killed before
  # it could: this run takes that over instead of skipping both ends. On stretch
  # and jessie barracuda sets the marker itself, to keep this code off them.
  if [ "${_isAppArmOn}" = "Y" ] \
    && { [ ! -e "/root/.turn_off_apparmor_in_octopus.cnf" ] \
      || { [ "${_OS_CODE}" != "stretch" ] \
        && [ "${_OS_CODE}" != "jessie" ] \
        && _apparmor_mode_chosen; }; }; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "ARMR: Turning off AppArmor temporarily..."
    fi
    # Every way out of the run owes the switch back, not only its last line.
    _aaOffInThisRun=YES
    _aaKeptInThisRun=NO
    trap _apparmor_back_on_exit EXIT
    # Where a mode is chosen the profiles stay loaded in complain mode. Only an
    # explicit deny rule still refuses there.
    if _apparmor_mode_chosen; then
      _apparmor_window begin octopus
      _apparmor_load_complain && _aaKeptInThisRun=YES
    fi
    if [ "${_aaKeptInThisRun}" != "YES" ]; then
      rm -rf /var/cache/apparmor/* &> /dev/null
      _apparmor_unload
    fi
    touch /root/.turn_off_apparmor_in_octopus.cnf
  fi
}

#
# Switch to dash while running octopus.
_switch_to_dash_in_octopus() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _switch_to_dash_in_octopus"
  fi
  if [ -L "/bin/sh" ]; then
    _WEB_SH="$(readlink -n /bin/sh)"
    if [ -x "/bin/dash" ] || [ -x "/usr/bin/dash" ]; then
      if [ "${_WEB_SH}" != "/bin/dash" ]; then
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
      fi
    elif [ -x "/bin/bash" ] || [ -x "/usr/bin/bash" ]; then
      if [ "${_WEB_SH}" != "/bin/bash" ]; then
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
      fi
    fi
  fi
}

# A task dispatcher (run-<account>) root may run or hand back: a regular file
# with one link, owned by root, that no group or other user can write. Any
# other copy was made or kept where another user could write it (a parked
# copy outlives its account, whose number is given out again; a second link
# stays writable through the other name), so root never runs or returns it.
_dispatcher_trusted() {
  local _s
  [ -f "${1}" ] && [ ! -L "${1}" ] || return 1
  _s=$(stat -c '%u %h %a' -- "${1}" 2> /dev/null) || return 1
  case "${_s}" in
    "0 1 "[0-7][0-7][0-7] | "0 1 "[0-7][0-7][0-7][0-7]) ;;
    *) return 1 ;;
  esac
  (( (8#${_s##* } & 8#022) == 0 ))
}
