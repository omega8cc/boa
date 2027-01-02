#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec
export _tRee=lts
export _xSrl=588922ltsT01

# $1 a root folder, empty for /. A finalized proxy, told as minute.sh tells
# it: /root/.proxy.cnf naming the PHP xtrim finalize kept, and no standby
# marker or standby preparation.
_fin_proxy_box() {
  [ -f "${1}/root/.proxy.cnf" ] && [ ! -e "${1}/root/.standby.cnf" ] \
    && [ ! -e "${1}/root/.standby.prep.cnf" ] \
    && grep -q '^_XTRIM_FPM_KEEP=' "${1}/root/.proxy.cnf" 2> /dev/null
}

# cron's pass on a finalized proxy, every fifteenth minute on the clock: its
# panels are held in maintenance and its accounts' sites are served on their
# new server, so the shell users and pools this worker keeps hardly change,
# and a pass every three minutes took about 3% of a one-CPU proxy. A pass a
# move or a system pass asks for (_ACCT_RELOAD_HOLD set) runs now.
if [ -z "${_ACCT_RELOAD_HOLD+x}" ] && _fin_proxy_box "" \
  && [ "$(( 10#$(date +%M) % 15 ))" -ge 3 ]; then
  exit 0
fi

_OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
# The || binds to tr (rc 0 on empty input), so the fallback never fired.
_hName="$(cat /etc/hostname 2>/dev/null | tr -d '\n')"
[ -n "${_hName}" ] || _hName="$(hostname -f 2>/dev/null)"
# Script-scope default: the main-body cleanup uses _TMP, but until now the
# only assignment lived inside _ok_create_user, so every ordinary pass ran
# `rm -f /*.txt` against the filesystem root (reproduced live 2026-08-24).
_TMP="/var/tmp"

_usrGroup=users
# the group the account's static/control files are handed to, set per
# account below with _usrGroup: root for an account with no group of its own
_ctlGroup=root
_WEBG=www-data

# Where $1 leads now, printed as realpath -e prints it, walked by the kernel:
# GNU realpath walks links in user space, never ends on a link cycle an
# account can make in its own tree (coreutils before gnulib's 2026-09 fix,
# its memory growing all the while) and takes seconds on a deep path of
# links. A directory is opened once and named through /proc (40 links at
# most, a cycle refused; /. opens nothing but a directory, so a FIFO swapped
# in is never opened; a user other than root that may enter a folder it may
# not read has the kernel name it by cd -P and /bin/pwd -P); for any other name its directory is, and a link at the
# name is followed one hop at a time, 40 hops at most, so a chain of more
# than 40 links is refused as a loop, as the kernel refuses it. A name that
# holds a line end is refused, never shortened by the capture. Status 1,
# nothing printed, when the path or a link on it is missing or loops.
_path_real() {
  local _p="${1}" _d _b _r _n=0
  while :; do
    case "${_p}" in
      ""|*$'\n'*) return 1 ;;
    esac
    if [ -d "${_p}" ]; then
      _r="$(readlink /proc/self/fd/3 2> /dev/null 3< "${_p}/." && echo .)" \
        || { [ "${EUID}" -ne 0 ] \
          && _r="$(CDPATH= cd -P -- "${_p}" 2> /dev/null && /bin/pwd -P && echo .)"; } \
        || return 1
      _r="${_r%.}"
      _r="${_r%$'\n'}"
      case "${_r}" in
        *$'\n'*) return 1 ;;
        /*" (deleted)") [ -d "${_r}" ] && [ "${_r}" -ef "${_p}" ] || return 1 ;;
        /*) ;;
        *) return 1 ;;
      esac
      printf '%s\n' "${_r}"
      return 0
    fi
    [ -e "${_p}" ] || return 1
    case "${_p}" in
      */*) _d="${_p%/*}"; _b="${_p##*/}"; [ -n "${_d}" ] || _d="/" ;;
      *) _d="."; _b="${_p}" ;;
    esac
    _d="$(_path_real "${_d}")" || return 1
    _d="${_d%/}"
    if [ -L "${_d}/${_b}" ]; then
      _n=$(( _n + 1 ))
      [ "${_n}" -le 40 ] || return 1
      _r="$(readlink -- "${_d}/${_b}" 2> /dev/null && echo .)" || return 1
      _r="${_r%.}"
      _r="${_r%$'\n'}"
      case "${_r}" in
        /*) _p="${_r}" ;;
        *) _p="${_d}/${_r}" ;;
      esac
      continue
    fi
    printf '%s\n' "${_d}/${_b}"
    return 0
  done
}

# Where $1 would lead, printed as realpath -m prints it: a path that is
# there resolved by _path_real; otherwise one walk from the left in this
# shell, a name that is there resolved by _path_real, a missing one added by
# name ('..' taking off the last name, '.' none) and a dangling link followed
# one hop at a time, 40 hops at most for the whole call. A link cycle is
# refused even where GNU keeps the looping name. Status 1, nothing printed,
# on a loop, a path past 4096 bytes or a name holding a line end. With f as
# the second word it answers as readlink -f: a missing name may be followed
# by nothing but slashes, and a name that is not a folder by nothing at all.
_path_real_m() {
  local _p="${1}" _f="${2:-}" _q _d _b _r _s _n=0
  case "${_p}" in
    ""|*$'\n'*) return 1 ;;
  esac
  [ "${#_p}" -le 4096 ] || return 1
  if [ -e "${_p}" ]; then
    _path_real "${_p}"
    return
  fi
  case "${_p}" in
    /*) _d=""; _q="${_p#/}" ;;
    *) _d="$(_path_real .)" || return 1; _d="${_d%/}"; _q="${_p}" ;;
  esac
  while [ -n "${_q}" ]; do
    _b="${_q%%/*}"
    _s=""
    if [ "${_b}" = "${_q}" ]; then
      _q=""
    else
      _q="${_q#*/}"
      _s=/
    fi
    case "${_b}" in
      ""|.) continue ;;
      ..) _d="${_d%/*}"; continue ;;
    esac
    if [ -e "${_d}/${_b}" ]; then
      _d="$(_path_real "${_d}/${_b}")" || return 1
      _d="${_d%/}"
      [ -z "${_f}" ] || [ -z "${_s}" ] || [ -d "${_d:-/}" ] || return 1
      continue
    fi
    if [ -L "${_d}/${_b}" ]; then
      _n=$(( _n + 1 ))
      [ "${_n}" -le 40 ] || return 1
      _r="$(readlink -- "${_d}/${_b}" 2> /dev/null && echo .)" || return 1
      _r="${_r%.}"
      _r="${_r%$'\n'}"
      case "${_r}" in
        ""|*$'\n'*) return 1 ;;
        /*) _d=""; _r="${_r#/}" ;;
      esac
      _q="${_r}${_q:+/${_q}}"
      continue
    fi
    if [ -n "${_f}" ]; then
      case "${_q}" in
        *[!/]*) return 1 ;;
      esac
    fi
    _d="${_d}/${_b}"
  done
  printf '%s\n' "${_d:-/}"
}

_acct_group() {
  # Group that owns an account's tree. Derived, never a literal: an account
  # converted to a private primary group named after itself gets that group,
  # everything else (an unconverted box, root, www-data, an adopted odd
  # group) falls back to 'users' -- so a tool landing on an unconverted or
  # half-converted box leaves it exactly as it is today. Box-wide paths
  # (/data/conf, /data/u, the shared cores) keep 'users' and never use this.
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

# D9: o+r on the public files of an account that holds its own web group
# (nginx is in none of them and reads public files through the other bits),
# limited to what changed since this account's last pass here: a root stamp
# per account, read with -cnewer (a ctime no tenant can set). No stamp yet:
# one full walk. The stamp moves only when every walk finished in time;
# three passes in a row that did not are an alarm. The public set only: the
# account's own resolved files stores, never ./private or the nginx-denied
# subtrees (the private set); a Textpattern site's public/{files,images,
# themes}, a Grav capsule's images, assets and user/pages (never a Grav
# secret), the Boost cache of a site's platform. Only bits added, only on a
# directory or a single-link regular file one of the account's identities
# owns. Not on a standby, nor on a box being prepared as one.
# shellcheck disable=SC2016
_LTD_D9_PL='use Fcntl; my ($t, $b, $ok, @f) = @ARGV; my %o = map { $_ => 1 } grep { length } split(/,/, $ok); my $m = oct($b); for my $f (@f) { sysopen(my $h, $f, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or next; my @s = stat($h); if (@s && $o{$s[4]} && (($t eq "d" && -d _) || ($t eq "f" && -f _ && $s[3] == 1))) { chmod(($s[2] & 07777) | $m, $h); } close($h); }'
# POSIX extended: read after -regextype posix-extended (GNU find's default
# syntax takes the parentheses and bars as plain characters)
_LTD_D9_DENIED='\./(civicrm/(configandlog|custom|upload|templates_c)|backup_migrate|config_)[^/]*|.*/files/(civicrm/(configandlog|custom|upload|templates_c)|backup_migrate|config_)[^/]*'
# The current (real) directory walked; $1 = the stamp (empty: every
# entry), $2 = the owners' uids, $3 = store (a files store: ./private and
# the nginx-denied subtrees pruned) or public (the rest of the public set:
# a Grav secret pruned). 124 when the walk ran out of time.
_ltd_d9_walk_here() {
  local _c=() _pr=( -path ./private -o -iregex "${_LTD_D9_DENIED}" )
  [ -n "${1}" ] && _c=( -cnewer "${1}" )
  [ "${3}" = "public" ] && _pr=( -name '*-private.php' -o -name .env )
  timeout "${_LTD_D9_MAX:-120}" find . -mindepth 1 -xdev -regextype posix-extended \
    \( "${_pr[@]}" \) -prune -o \
    \( -type d ! -perm -0005 "${_c[@]}" -execdir perl -e "${_LTD_D9_PL}" d 0005 "${2}" {} + \) -o \
    \( -type f ! -perm -0004 "${_c[@]}" -execdir perl -e "${_LTD_D9_PL}" f 0004 "${2}" {} + \) 2> /dev/null
}
# The rest of the public set of the site dir $1 (resolved, inside account
# $2's tree), one resolved directory per line: a Textpattern site's
# public/{files,images,themes}, a Grav capsule's images, assets and
# user/pages (real children of the site dir), and the Boost cache of its
# platform, cache/normal (inside the account's tree). The site classes are
# told apart as the site ownership scripts tell them.
_ltd_d9_public() {
  local _s="${1}" _a="${2}" _p _r _l=""
  if [ -f "${_s}/public/index.php" ] && [ -f "${_s}/public/css.php" ] \
    && [ -d "${_s}/admin" ] && [ ! -f "${_s}/settings.php" ]; then
    _l="public/files public/images public/themes"
  elif [ -f "${_s}/bin/grav" ] && [ -f "${_s}/system/defines.php" ] \
    && [ ! -f "${_s}/settings.php" ]; then
    _l="images assets user/pages"
  fi
  for _p in ${_l}; do
    [ -d "${_s}/${_p}" ] && [ ! -L "${_s}/${_p}" ] || continue
    _r=$(_path_real "${_s}/${_p}" 2> /dev/null) || continue
    case "${_r}/" in
      *[[:cntrl:]]*) ;;
      "${_s}"/?*) printf '%s\n' "${_r}" ;;
    esac
  done
  case "${_s}" in
    */sites/?*) _p="${_s%/sites/*}/cache/normal" ;;
    *) return 0 ;;
  esac
  [ -d "${_p}" ] && [ ! -L "${_p}" ] || return 0
  _r=$(_path_real "${_p}" 2> /dev/null) || return 0
  case "${_r}/" in
    *[[:cntrl:]]*) ;;
    /data/disk/"${_a}"/?*) printf '%s\n' "${_r}" ;;
  esac
  return 0
}
# An identity of an account that holds its own web group is listed in that
# group (supplementary, verified in the group database, never by id -nG);
# nothing to do while the account has none. $1 = the identity, $2 = the
# group (wg-<account>).
_ltd_wg_grant() {
  getent group "${2}" | cut -d: -f4 | tr ',' '\n' | grep -qxF "${1}" && return 0
  usermod -aG "${2}" "${1}" &> /dev/null
  getent group "${2}" | cut -d: -f4 | tr ',' '\n' | grep -qxF "${1}"
}

# One channel for anything this pass has to say to the operator: a dated line
# in the durable incident log, the pass log, and the same text mailed once a
# day per condition unless _INCIDENT_REPORT is OFF. The box config is read
# with grep, never sourced: this pass carries live loop state (_USER, _usrLtd,
# _ALLD_DIR, _ESC_LUPASS) that sourcing the config would silently overwrite
# mid-iteration. Each value is taken as sourcing sets it: the last
# definition, without the trailing " #..." comment the documented template
# puts after each setting.
# $1 = rate-limit key ("" mails every pass), $2 = subject, $3 = detail
_ltd_notice() {
  local _key="${1}"
  local _sub="${2}"
  local _dtl="${3}"
  local _stamp=""
  local _mail=""
  local _rprt=""
  local _seen=0
  mkdir -p /var/log/boa 2>/dev/null
  echo "ALRT: ${_sub}${_dtl:+: ${_dtl}}"
  echo "$(date) ${_sub}${_dtl:+: ${_dtl}}" \
    >> /var/log/boa/manage_ltd.incident.log
  if [ -n "${_key}" ]; then
    _key="${_key//[^a-zA-Z0-9._-]/}"
    _stamp="/var/log/boa/manage-ltd-${_key}.alerted"
    _seen=$(stat -c %Y "${_stamp}" 2>/dev/null)
    _seen=${_seen:-0}
    if [ "$(( $(date +%s) - _seen ))" -lt 86400 ]; then
      return 0
    fi
    touch "${_stamp}"
  fi
  _rprt=$(grep -iE "^[[:space:]]*(export[[:space:]]+)?_INCIDENT_REPORT=" \
    /root/.barracuda.cnf 2>/dev/null | tail -n 1 \
    | sed -E 's/^[^=]*=//; s/[[:space:]]+#.*$//' | tr -cd 'A-Za-z')
  _rprt="${_rprt^^}"
  [ "${_rprt}" = "NO" ] && _rprt="OFF"
  [ "${_rprt}" = "OFF" ] && return 0
  _mail=$(grep -iE "^[[:space:]]*(export[[:space:]]+)?_MY_EMAIL=" \
    /root/.barracuda.cnf 2>/dev/null | tail -n 1 \
    | sed -E 's/^[^=]*=//; s/[[:space:]]+#.*$//' | tr -d "\"' \\\\" | tr -d '\n')
  [ -n "${_mail}" ] || return 0
  [[ "$(s-nail -V 2>&1)" =~ "built for Linux" ]] || return 0
  {
    echo "${_sub} on ${_hName}"
    echo
    [ -n "${_dtl}" ] && echo "${_dtl}"
    echo
    echo "Logged to /var/log/boa/manage_ltd.incident.log"
    echo
    echo "--"
    echo "This email has been sent by the BOA limited shell users worker"
  } | s-nail -s "ALERT [${_hName}]: ${_sub}" ${_mail}
}

# The web group's drift witnesses of account $1, or of the master (aegir),
# or of the box (--box), as instgrp webdrift reads them: an alarm goes to the
# incident log and the operator once a day per profile, a note to this
# pass's log only. An instgrp without the web group reads nothing.
_ltd_wg_witness() {
  local _l _alarm=""
  [ -e "/opt/local/bin/instgrp" ] || return 0
  grep -q "^_wg_drift() {" /opt/local/bin/instgrp 2> /dev/null || return 0
  while IFS= read -r _l; do
    case "${_l}" in
      "ALRT "*) _alarm="${_alarm:+${_alarm}; }${_l#ALRT }" ;;
      "NOTE "*) echo "NOTE: ${1}: web group: ${_l#NOTE }" ;;
    esac
  done < <(bash /opt/local/bin/instgrp webdrift "${1}" 2> /dev/null)
  [ -n "${_alarm}" ] && _ltd_notice "wg-drift-${1#--}" "web group drift (${1#--})" "${_alarm}"
  return 0
}

# 0 when the files store $3 (resolved) of the site dir $2 (resolved) is
# account $1's own, as the site scripts take a store: a real child of the
# site dir, or a link resolving strictly below the account's own real
# static/files/ or its store on attached storage (/mnt/<m>/files/<a>/
# static/files/, no files/ or static/ in the mount part). The account can
# own a site dir and plant the link, so a link anywhere else in its tree is
# not a store, nor is a dot-name right below either store root, BOA's own
# (.backups, .backup-exports, .archived); that and a share are left alone:
# with a notice at phase B ($4 = phaseb), where the account's pools reach
# it without www-data; at phase A it only holds phase B back, which the
# nightly notes in the account's log (instgrp webdrift --own night), so
# nothing is raised here.
_ltd_d9_own_store() {
  local _a="${1}" _m _top=""
  [ "${3}" = "${2}/files" ] && [ ! -L "${2}/files" ] && return 0
  case "${3}" in
    *[!A-Za-z0-9._/-]*) ;;
    /data/disk/"${_a}"/static/files/?*)
      _top="${3#/data/disk/"${_a}"/static/files/}"
      ;;
    /mnt/?*/files/"${_a}"/static/files/?*)
      _m="${3%%/files/"${_a}"/static/files/*}"
      case "${_m}" in
        */files/*|*/static/*) ;;
        *) _top="${3#"${_m}"/files/"${_a}"/static/files/}" ;;
      esac
      ;;
  esac
  case "${_top}" in
    ""|.*) ;;
    *) return 0 ;;
  esac
  [ "${4:-}" = "phaseb" ] || return 1
  _ltd_notice "d9-share-${_a}" "D9 on ${_a}" "a site's files store is neither a real dir of the site nor a link into the account's own static/files (outside BOA's dot-named folders there); left alone"
  return 1
}
# Section headers that appear more than once in a generated lshell config.
# lshell builds a strict ConfigParser and does not catch the duplicate-section
# error its read() raises, so ONE repeated header refuses the WHOLE file and
# every account on the box loses its shell -- not just the account named twice.
# Headers are compared with trailing blanks trimmed, as the parser reads them.
_ltd_conf_dup_sections() {
  local _cnf="${1}"
  [ -f "${_cnf}" ] || return 0
  sed -e 's/[[:space:]]*$//' -e '/^\[/!d' "${_cnf}" | sort | uniq -d
}

# The env_path of a login's own lshell section. lshell resolves every allowed
# command on its own PATH before it runs it, and a section's string key
# replaces the default's, so the line repeats the template's /opt/local/bin
# and the system paths, then names the login's gem bin and, for the main
# login, its npm bin: where gem install and npm install -g put a tool, and
# where websh looks for it. Nothing on lshell 0.10, which glues the value
# onto PATH and never checks that a command exists. $1 = login, $2 = YES
# for the main login.
_ltd_env_path_line() {
  local _p="/opt/local/bin:/usr/local/bin:/usr/bin:/bin:/opt/user/gems/${1}/bin"
  [ "${_LSHELL_010}" = "YES" ] && return 0
  [ "${2}" = "YES" ] && _p="${_p}:/opt/user/npm/${1}/.npm-packages/bin"
  echo "env_path : '${_p}'"
}

# Keep only the LAST stanza of every repeated section, in place. That is the
# precedence the satellite writer already uses when it re-emits an account (it
# strips the existing section, then appends the fresh one), and the one the
# account's own home follows: every client directory the pass visits re-points
# ~/sites with ln -sfn, so the surviving stanza is the one whose client
# directory the account is actually bound to when the pass ends.
_dedup_ltd_conf_sections() {
  local _cnf="${1}"
  local _dup=""
  [ -f "${_cnf}" ] || return 0
  _dup=$(_ltd_conf_dup_sections "${_cnf}")
  [ -n "${_dup}" ] || return 0
  awk 'BEGIN { _keep = 1 }
    { _hdr = $0; sub(/[[:space:]]*$/, "", _hdr) }
    FNR == NR { if (_hdr ~ /^\[/) { _cnt[_hdr] += 1 } ; next }
    _hdr ~ /^\[/ { _num[_hdr] += 1; _keep = (_num[_hdr] == _cnt[_hdr]) }
    _keep' "${_cnf}" "${_cnf}" > "${_cnf}.dedup" \
    && cat "${_cnf}.dedup" > "${_cnf}"
  rm -f "${_cnf}.dedup"
  _ltd_notice "dup-section" \
    "repeated lshell sections collapsed to the last stanza in the generated config" \
    "$(echo ${_dup} | tr '\n' ' ')"
}

# Passive-mirror tenant hold (2026-08-25 ruling: deny fully on standby).
# A tenant login on a mirror is a WRITE channel into the synced trees --
# credentials converge with the active BY DESIGN (.ssh synced, user store
# force-pushed), so only the shell can refuse them. serve.cnf does NOT
# exempt (web-only preview), and neither does the xmass in-flight signal:
# that signal opens at INIT, the window in which the copied-in production
# datadir and the freshly seeded trees are most exposed, and a tenant file
# modified on the mirror then permanently shadows the active's copy under
# the -u sync legs.
#
# A bare marker GAP is not a promotion. 'xmass sync --live' treats a
# missing marker on its target as an accident and rewrites it on every
# run, so a gap of seconds is an ordinary event on a healthy mirror, and
# a hold that follows the marker alone hands tenant logins back inside it
# -- on a box whose database is still applying the source's binlog, where
# every tenant write diverges the mirror and permanently shadows the
# active's copy. Measured: a 24 s gap released all four tenants.
#
# So the role, not the marker, decides -- the same predicate the nginx
# watchdog and the DB hold use: PROMOTED = the marker gone AND (the
# cutover's latch, or a role probe that RAN CLEAN, found no replica config
# and read super_read_only as 0). A promotion by hand is "remove the
# marker AND reset the replica", which the operator must do anyway.
# Cutover step 15 removes the marker on a box that is genuinely promoted,
# so the release there is unchanged and still lands within one pass.
#
# The three answers are kept DISTINCT on purpose, because the two
# directions are not symmetrical: flipping live shells to nologin and
# restoring them are both actions, and an unreadable probe justifies
# neither. REPLICA holds, PROMOTED releases, UNKNOWN restores nothing and
# says so once -- but it does NOT hand out a live shell either, which is
# the one direction that is free to be conservative (see the CREATE flag
# below).
_standby_ltd_role() {
  # Publishes _LTD_STANDBY_ROLE (REPLICA|PROMOTED|UNKNOWN), and with it
  # _LTD_STANDBY_WHY -- the whole reason phrase for a caller's one line,
  # empty on PROMOTED.
  # The return code decides, never emptiness alone: 8.4 removed the SLAVE
  # dialect and 5.7 lacks the REPLICA one, so the first call legitimately
  # fails on 5.7, and a refused connection would otherwise read as "no
  # replica config" on a running replica.
  local _rpl _rc _sro
  _LTD_STANDBY_WHY=""
  if [ -e "/root/.standby.cnf" ]; then
    _LTD_STANDBY_ROLE=REPLICA
    _LTD_STANDBY_WHY="the marker is back (the sync restores a missing one)"
    return 0
  fi
  # The latch is the answer the cutover PROVED at its step 11.5; it is not
  # the durable half (second.sh reaps it once the marker is gone), so on a
  # box promoted by hand the probe below is what answers.
  if [ -e "/var/log/boa/.standby_promoted.pid" ]; then
    _LTD_STANDBY_ROLE=PROMOTED
    return 0
  fi
  if ! command -v mysql > /dev/null 2>&1; then
    _LTD_STANDBY_ROLE=UNKNOWN
    _LTD_STANDBY_WHY="marker gone but the role probe could not run (no mysql client)"
    return 0
  fi
  _rpl=$(mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
    -e "SHOW REPLICA STATUS\G" 2>/dev/null)
  _rc=$?
  if [ "${_rc}" -ne "0" ]; then
    _rpl=$(mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
      -e "SHOW SLAVE STATUS\G" 2>/dev/null)
    _rc=$?
  fi
  if [ "${_rc}" -ne "0" ]; then
    _LTD_STANDBY_ROLE=UNKNOWN
    _LTD_STANDBY_WHY="marker gone but the role probe did not run clean (credentials? mysqld down?)"
    return 0
  fi
  if [ -n "${_rpl}" ]; then
    _LTD_STANDBY_ROLE=REPLICA
    _LTD_STANDBY_WHY="marker gone but a replica config is still present"
    return 0
  fi
  # No replica config is not yet a promotion: second.sh classifies "no
  # config but the DB still read-only" as a LOST replica (a RESET REPLICA
  # ALL by hand, a failed re-init) and deliberately KEEPS the marker there,
  # and the nginx watchdog reads the same variable before it opens the web
  # tier. Without this leg a lost replica released every tenant shell
  # inside an ordinary sync gap -- the incident this hold exists to
  # prevent, narrowed to lost boxes. It answers REPLICA because the only
  # thing that matters here is that it HOLDS; the reason says which it is.
  _sro=$(mysql --defaults-file=/root/.my.cnf --connect-timeout=5 \
    -N -e "SELECT @@super_read_only" 2>/dev/null | tr -dc '0-9')
  if [ "${_sro}" = "1" ]; then
    _LTD_STANDBY_ROLE=REPLICA
    _LTD_STANDBY_WHY="marker gone, no replica config, but the database is still read-only -- a LOST replica, never promoted"
    return 0
  fi
  if [ "${_sro}" != "0" ]; then
    _LTD_STANDBY_ROLE=UNKNOWN
    _LTD_STANDBY_WHY="marker gone but super_read_only was unreadable (credentials?)"
    return 0
  fi
  _LTD_STANDBY_ROLE=PROMOTED
  return 0
}

_standby_ltd_promoted() {
  # Re-probes on every call, deliberately: this script runs for minutes
  # and the role can change under it.
  _standby_ltd_role
  [ "${_LTD_STANDBY_ROLE}" = "PROMOTED" ]
}

_standby_ltd_hold_kept_log() {
  # One line per episode, shared by both readers below: this script runs
  # every 3 minutes and a half-promoted box can sit there for days.
  # Cleared when the marker returns or the tenants are released.
  #
  # Nothing to report once the marker is back: that is the ordinary held
  # state of a mirror, not a gap-hold, and the remedy this line prescribes
  # (reset the replica by hand) would be wrong advice on a healthy box.
  # The sweep's hold branch reaps the stamp, so the next genuine gap still
  # gets its line.
  [ -e "/root/.standby.cnf" ] && return 0
  [ -e "/run/boa_standby_ltdkept_logged.pid" ] && return 0
  mkdir -p /var/log/boa 2>/dev/null
  touch /run/boa_standby_ltdkept_logged.pid
  echo "$(date) LTD standby hold KEPT: ${_LTD_STANDBY_WHY} -- not a promotion (reset the replica to promote by hand; xmass sync restores the marker)" \
    >> /var/log/boa/manage_ltd.incident.log
  return 0
}

# The HOLD side, read once at the top: it decides the per-user branches
# further down (a tenant created mid-pass is created at nologin, and the
# per-user shell heal stands down) as well as the end-of-pass sweep, and
# they must all agree for the whole pass. The record file is the
# breadcrumb that keeps every box that never held to a single file test:
# only a box whose tenants this hold flipped pays a role probe, and only
# while its marker is missing.
#
# TWO flags, because the two directions are not the same question:
#   _LTD_STANDBY_HOLD        flips live shells to nologin and BLOCKS the
#                            restore -- only a POSITIVE "still a replica"
#                            earns that, and UNKNOWN must not restore a
#                            tenant on a box that may still be a replica.
#   _LTD_STANDBY_CREATE_HELD creates a NEW tenant at nologin plus a record
#                            line, and suppresses the per-user shell heal.
# The create direction is set on every answer that is not PROMOTED,
# UNKNOWN included: handing a live shell to a tenant born inside a gap is
# the only irreversible half (its writes shadow the active's copy for
# good), while creating at nologin + recording is fully reversible -- the
# sweep restores exactly the recorded users once the box reads PROMOTED.
_LTD_STANDBY_HOLD=NO
_LTD_STANDBY_CREATE_HELD=NO
# Run "$@" inside the real directory $1, never one reached through a link an
# account planted on the way. Below /home and /data/disk (root's) every name
# on the path must be a real directory: an instance user owns everything under
# its /data/disk/<oN> and can swap static/, log/ or config/ as easily as the
# last name (BOA's own links there -- static/files, backups, arch -- are never
# on a path given here). Elsewhere the last name is checked against its
# resolved parent. Once entered, ./name stays in that directory whatever is
# swapped.
_ltd_in_real_dir() {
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
_ltd_read_in() {
  _ltd_in_real_dir "${1}" timeout 10 dd if="./${2}" iflag=nofollow,nonblock,fullblock \
    bs=1048576 count=1 status=none 2> /dev/null
}
_ltd_d9_files_here() {
  local _a="${1}" _s _st="/var/log/boa/manage-ltd-d9.${1}.txt" _f _t _sp _rs _rf _rp
  local _uids="" _u _uid _ok=YES _ref="" _n _pp _done="|"
  [ -e "/root/.standby.cnf" ] && return 0
  [ -e "/root/.standby.prep.cnf" ] && return 0
  _s=$(_web_group_state "${_a}")
  case "${_s%% *}" in
    converted|phaseb) ;;
    *) return 0 ;;
  esac
  [ "${_s##* }" = "wg-${_a}" ] || return 0
  for _u in $(getent passwd | cut -d: -f1 | grep -E "^${_a}(\.[a-z0-9]+(-dev)?|\.[0-9]+\.web|\.web)?$"); do
    _uid=$(id -u "${_u}" 2> /dev/null) || continue
    [[ "${_uid}" =~ ^[1-9][0-9]*$ ]] && _uids="${_uids:+${_uids},}${_uid}"
  done
  [ -n "${_uids}" ] || return 0
  [ -e "${_st}" ] && _ref="${_st}"
  ( umask 077; : > "${_st}.next" ) 2> /dev/null || return 0
  for _f in "/data/disk/${_a}"/.drush/*.alias.drushrc.php; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    case "${_f##*/}" in
      server_*|platform_*) continue ;;
    esac
    _t=$(_ltd_read_in "/data/disk/${_a}/.drush" "${_f##*/}")
    _sp=$(printf '%s\n' "${_t}" | sed -n "s/^[[:space:]]*'site_path' => '\([^']*\)',.*/\1/p" | head -n 1)
    [ -n "${_sp}" ] || continue
    _rs=$(_path_real "${_sp}" 2> /dev/null) || continue
    case "${_rs}/" in
      *[[:cntrl:]]*) continue ;;
      /data/disk/"${_a}"/*) ;;
      *) continue ;;
    esac
    [ -e "${_rs}/drushrc.php" ] || continue
    _rf=$(_path_real "${_rs}/files" 2> /dev/null)
    _rp=$(_path_real "${_rs}/private" 2> /dev/null)
    if [ -n "${_rf}" ] && [ -d "${_rf}" ] && [ "${_rf##*/}" = "files" ] \
      && [ "${_rf}" != "${_rp}" ] && _ltd_d9_own_store "${_a}" "${_rs}" "${_rf}" "${_s%% *}"; then
      ( cd -P -- "${_rf}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_rf}" ] \
        && _ltd_d9_walk_here "${_ref}" "${_uids}" store )
      [ "$?" = "124" ] && _ok=NO
    fi
    # the rest of the public set, each directory once a pass (a platform's
    # Boost cache is every site's there)
    while IFS= read -r _pp; do
      [ -n "${_pp}" ] || continue
      case "${_done}" in
        *"|${_pp}|"*) continue ;;
      esac
      _done="${_done}${_pp}|"
      ( cd -P -- "${_pp}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_pp}" ] \
        && _ltd_d9_walk_here "${_ref}" "${_uids}" public )
      [ "$?" = "124" ] && _ok=NO
    done < <(_ltd_d9_public "${_rs}" "${_a}")
  done
  if [ "${_ok}" = "YES" ]; then
    mv -f -- "${_st}.next" "${_st}" 2> /dev/null
    rm -f -- "${_st}.slow"
    return 0
  fi
  rm -f -- "${_st}.next"
  _n=$(( $(head -c 8 "${_st}.slow" 2> /dev/null | tr -cd '0-9') + 1 ))
  echo "${_n}" > "${_st}.slow"
  [ "${_n}" -ge 3 ] && _ltd_notice "d9-slow-${_a}" "D9 on ${_a}" "the public files walk ran out of time ${_n} passes in a row; the nightly walks the public set whole and moves its stamp after its site loop, once a week while that lets no walk here finish (instgrp reclaim ${_a} does the same now)"
  return 0
}

if [ -e "/root/.standby.cnf" ]; then
  _LTD_STANDBY_HOLD=YES
  _LTD_STANDBY_CREATE_HELD=YES
elif [ -s "/var/log/boa/standby-held-shells.txt" ]; then
  _standby_ltd_role
  if [ "${_LTD_STANDBY_ROLE}" != "PROMOTED" ]; then
    _standby_ltd_hold_kept_log
    _LTD_STANDBY_CREATE_HELD=YES
    # Only a POSITIVE "still a replica" re-holds. UNKNOWN restores nobody
    # and flips nobody: the box may be promoted with a database that
    # cannot answer, and the sweep keeps the record file either way, so
    # the next pass retries.
    if [ "${_LTD_STANDBY_ROLE}" = "REPLICA" ]; then
      _LTD_STANDBY_HOLD=YES
    fi
  fi
fi

_standby_tenant_sweep() {
  # Enforce or release the tenant-shell hold; runs at the end of every
  # pass. Membership in lshellg is the record of "was a tenant shell", so
  # the flip is self-inverse: hold = tenant shells -> nologin (live
  # sessions killed), release = nologin members -> the shell the box-level
  # heal would give them (the exact conditional the per-user heal uses).
  local _lsh_usr _lsh_cur _lsh_restore _lsh_nologin
  _lsh_nologin="/usr/sbin/nologin"
  [ -x "${_lsh_nologin}" ] || _lsh_nologin="/bin/false"
  if [ -e "/usr/bin/mysecureshell" ] \
    && [ -e "/etc/ssh/sftp_config" ]; then
    _lsh_restore="/usr/bin/mysecureshell"
  else
    _lsh_restore="/usr/bin/lshell"
  fi
  # The record of WHO this hold flipped: release must restore exactly these
  # users and no one else -- a tenant an admin deliberately suspended (also
  # nologin) is not ours to re-enable.
  # /var/log/boa, NOT /var/backups/ltd/log: BOA.sh.txt rm -rf's the latter
  # on every release (its manage_ltd refresh block), and this file is the
  # SOLE input of the release below -- losing it strands every tenant at
  # nologin after promotion. /var/log/boa survives releases; its sweeps
  # match *.pid and *.log, neither of which this .txt name matches.
  local _lsh_rec="/var/log/boa/standby-held-shells.txt"
  if [ "${_LTD_STANDBY_HOLD}" = "YES" ]; then
    # Re-read the MARKER, not the flag: a hold kept across a marker gap is
    # also YES here, and its episode is not over until the marker itself is
    # back. A stamp left behind then would swallow the next episode's line.
    if [ -e "/root/.standby.cnf" ] \
      && [ -e "/run/boa_standby_ltdkept_logged.pid" ]; then
      rm -f /run/boa_standby_ltdkept_logged.pid
    fi
    for _lsh_usr in $(getent group lshellg 2>/dev/null | cut -d: -f4 | tr ',' ' '); do
      _lsh_cur=$(getent passwd "${_lsh_usr}" 2>/dev/null | cut -d: -f7)
      if [ "${_lsh_cur}" = "/usr/bin/lshell" ] \
        || [ "${_lsh_cur}" = "/usr/bin/mysecureshell" ]; then
        # Record FIRST, flip second: a flip that outruns a failed record
        # write is a user the release can never restore.
        mkdir -p /var/log/boa 2>/dev/null
        grep -qxF "${_lsh_usr}" "${_lsh_rec}" 2>/dev/null \
          || echo "${_lsh_usr}" >> "${_lsh_rec}"
        grep -qxF "${_lsh_usr}" "${_lsh_rec}" 2>/dev/null || continue
        usermod -s "${_lsh_nologin}" "${_lsh_usr}" &> /dev/null
        pkill -KILL -u "${_lsh_usr}" &> /dev/null
        echo "$(date) LTD replication standby: tenant login held (${_lsh_usr})" \
          >> /var/log/boa/manage_ltd.incident.log
      fi
    done
  elif [ -s "${_lsh_rec}" ]; then
    # RELEASE only on a box that reads as PROMOTED, and re-probe HERE: the
    # flag above is the answer from the top of a pass that runs for
    # minutes, and the sync can have restored the marker since.
    if ! _standby_ltd_promoted; then
      # KEEP: the record file is left exactly as it is (it is the sole
      # input of the release, and the only thing that can restore these
      # tenants later), the shells stay at nologin, and the next pass
      # retries. Logged once per episode.
      _standby_ltd_hold_kept_log
      return 0
    fi
    rm -f /run/boa_standby_ltdkept_logged.pid
    # Restore ONLY recorded users, verify each restore actually landed, and
    # keep any failure in the record so the next pass retries it -- one
    # transient usermod failure must never become a permanent lockout.
    local _lsh_left=""
    while read -r _lsh_usr; do
      [ -n "${_lsh_usr}" ] || continue
      _lsh_cur=$(getent passwd "${_lsh_usr}" 2>/dev/null | cut -d: -f7)
      if [ -z "${_lsh_cur}" ]; then
        continue
      fi
      if [ "${_lsh_cur}" = "/usr/sbin/nologin" ] \
        || [ "${_lsh_cur}" = "/bin/false" ]; then
        usermod -s "${_lsh_restore}" "${_lsh_usr}" &> /dev/null
        _lsh_cur=$(getent passwd "${_lsh_usr}" 2>/dev/null | cut -d: -f7)
        if [ "${_lsh_cur}" = "${_lsh_restore}" ]; then
          echo "$(date) LTD standby hold released: tenant login restored (${_lsh_usr})" \
            >> /var/log/boa/manage_ltd.incident.log
        else
          _lsh_left="${_lsh_left}${_lsh_usr}\n"
          echo "$(date) LTD standby release: restore FAILED for ${_lsh_usr}, kept for retry" \
            >> /var/log/boa/manage_ltd.incident.log
        fi
      fi
    done < "${_lsh_rec}"
    if [ -n "${_lsh_left}" ]; then
      printf '%b' "${_lsh_left}" > "${_lsh_rec}"
    else
      rm -f "${_lsh_rec}"
    fi
  fi
}

_provision_running() {
  # Genuine task EXECUTIONS only. BOA spawns them as
  #   su -s /bin/bash - <user> -c "<php> /usr/bin/drush @<site> provision-<task>"
  # so a real task always carries the drush command token somewhere in its
  # process tree, and the php/su process running it always has provision on its
  # command line. The bare substring match this replaces reported "running" for
  # any command line that merely MENTIONED a provision path -- a checksum, an
  # editor, an operator's ssh probe, a monitoring loop. Mirrored from
  # night/night.inc.sh on purpose: this tool has no library to source.
  pgrep -f '(^| )provision-[a-z0-9-]+( |$)' > /dev/null 2>&1 && return 0
  # The front-end dispatch phase of a task carries no provision-* token: the
  # backend child is spawned only after bootstrap, and the post-hooks run after
  # it exits, so those windows were invisible. ( |$) is LOAD-BEARING -- without
  # it this also matches hosting-tasks and hosting-dispatch, the per-minute
  # pollers, which would pin the gate ON and disable every nightly cleanup.
  pgrep -f "hosting-task( |$)" > /dev/null 2>&1 && return 0
  pgrep -f "^([^ ]*/)?(php[0-9.]*|su|env|drush[0-9]*)( |$).*provision" > /dev/null 2>&1 && return 0
  return 1
}

_desymlink_planted() {
  # Strip a tenant-planted symlink at a root-maintained path before this pass
  # creates, chowns, chmods or writes it. The tenant owns its own home and the
  # static/control tree, so it controls these names; rm -f on a symlink removes
  # only the link (its target survives) and is a no-op on a regular file, so a
  # legitimate file and the tenant's own content are untouched. Args = paths.
  local _p
  for _p in "$@"; do
    [ -L "${_p}" ] && rm -f "${_p}" &> /dev/null
  done
  return 0
}
# An alias copy in a home its account owns: every step is on a name the
# account can swap while this runs. Only a regular file is compared, and the
# compare is bounded (a FIFO swapped in after the test would block root's
# read); anything but a clean "same" copies again. The copy never follows a
# link at its own name nor lands in a directory (-T), the old name is removed
# first, and the mode is set when the file is created, never by name afterwards
# (umask, no preserved mode). The directory holding the copy is the account's
# too: callers run both inside _ltd_in_real_dir. The main alias is copied from
# inside its own real directory (oN owns ~/.drush and can swap it for a link
# to another account's aliases), and the copy lands in the caller's through
# this shell's /proc cwd, which stays on that directory whatever is renamed
# meanwhile. $1 = main, $2 = copy.
_ltd_alias_same() {
  [ -f "${2}" ] && [ ! -L "${2}" ] \
    && timeout -k 5 10 diff -w -B "${2}" "${1}" > /dev/null 2>&1
}
_ltd_alias_put_from() {
  ( umask 0337
    cp -aT --no-preserve=mode --remove-destination "./${1}" "${2}" ) 2> /dev/null
}
_ltd_alias_put() {
  local _to="/proc/${BASHPID}/cwd"
  [ -d "${_to}/" ] || return 1
  _ltd_in_real_dir "${1%/*}" _ltd_alias_put_from "${1##*/}" "${_to}/${2#./}"
}
# A root stamp in the current (pinned) directory: the name is removed and
# created exclusively, so a link put there in between is never followed.
# $1 = name, $2 = content.
_ltd_stamp_put() {
  rm -f -- "./${1}"
  printf '%s\n' "${2}" | dd of="./${1}" conv=excl status=none 2> /dev/null
}
# The same for an nginx include, put whole by rename: nginx reads post.d on any
# reload (every provision task sends one), and in the gap of a removed name it
# sent the sites of the account to another pool, or to none. The temp name is
# outside the fpm_include* glob and the *.inc fingerprint, short whatever the
# site's name, and a link at the name is replaced, never followed. $1 = name,
# $2 = content.
_ltd_stamp_swap() {
  local _t="./.fpm-swap.$$"
  rm -f -- "${_t}"
  if printf '%s\n' "${2}" | dd of="${_t}" conv=excl status=none 2> /dev/null \
    && mv -f -T -- "${_t}" "./${1}" 2> /dev/null; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# A file root puts for an account in a directory the account can write,
# created, written, owned and moded through one handle opened
# O_EXCL|O_NOFOLLOW (a link put at the name is never followed), so nothing
# is chowned or chmoded by a name the account can swap: a hard link renamed
# over the name between a create and a chown by name would hand the file it
# names to the account. _ACCT_PUT_PL keeps the read/write bits only, as dd
# under a umask gave them; _ACCT_PUT_MODE_PL keeps the execute bits too.
_ACCT_PUT_PL='use Fcntl; my ($n, $u, $g, $m) = @ARGV; local $/; my $d = <STDIN>; sysopen(my $h, $n, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600) or exit 1; (print {$h} $d) or exit 1; chown($u, $g, $h) or exit 1; chmod(oct($m) & 0666, $h) or exit 1; close($h) or exit 1; exit 0'
_ACCT_PUT_MODE_PL='use Fcntl; my ($n, $u, $g, $m) = @ARGV; local $/; my $d = <STDIN>; sysopen(my $h, $n, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600) or exit 1; (print {$h} $d) or exit 1; chown($u, $g, $h) or exit 1; chmod(oct($m) & 0777, $h) or exit 1; close($h) or exit 1; exit 0'
# stdin as ./$1 in the current (pinned) directory, handed to uid $2 and gid
# $3 with the mode $4 (octal) under a fresh temp name, then renamed over the
# name: a link or a FIFO put at the name is replaced, never followed or
# opened. $5 = x keeps the execute bits of the mode.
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
# The same, handed to $2 = owner:group, both resolved to numbers first. $3 =
# mode, $4 = x as above. Where either name does not resolve the file stays
# root's, as a failed chown by name left it (status 1).
_ltd_put_own_here() {
  local _uid _gid
  _uid=$(id -u -- "${2%%:*}" 2> /dev/null)
  _gid=$(getent group "${2#*:}" 2> /dev/null | cut -d: -f3)
  if [[ "${_uid}" =~ ^[0-9]+$ && "${_gid}" =~ ^[0-9]+$ ]]; then
    _ltd_put_ids_here "${1}" "${_uid}" "${_gid}" "${3}" "${4}"
    return
  fi
  _ltd_put_ids_here "${1}" 0 0 "${3}" "${4}"
  return 1
}
# True in a pinned root-owned directory that holds nothing but alias copies,
# as an earlier release left a sub-user's ~/.drush (made by root, copied into
# with cp -a, which keeps the owner of the instance's alias: root or the
# instance user): every entry a regular file with one link, named
# *.alias.drushrc.php and owned by either. A subdirectory, a link, a hard
# link, any other name or owner, or a failed walk refuses it. For the
# ~/.drush reset only. $1 = the instance user.
_ltd_drush_copies_here() {
  local _uid="" _bad
  [[ "$(stat -c %u .)" = "0" ]] || return 1
  [[ -n "${1}" ]] && _uid=$(id -u -- "${1}" 2> /dev/null)
  [[ "${_uid}" =~ ^[0-9]+$ ]] || _uid=0
  _bad=$(find . -mindepth 1 -maxdepth 1 \( ! -type f -o -links +1 \
    -o ! -name '*.alias.drushrc.php' -o \( ! -uid 0 ! -uid "${_uid}" \) \) \
    -print -quit 2> /dev/null) || return 1
  [[ -z "${_bad}" ]]
}
# The legacy extension names in the real ~/.drush/usr (the current, pinned
# directory) removed through _ACCT_RM_OWN_PL, only what the uids $1 own.
_ltd_drush_strip_usr() {
  perl -e "${_ACCT_RM_OWN_PL}" -- h "${1}" - ./drush_make ./registry_rebuild \
    ./clean_missing_modules ./drupalgeddon ./drush_ecl ./make_local \
    ./safe_cache_form* ./mydropwizard ./utf8mb4_convert ./backdrop 2> /dev/null
  return 0
}
# Every entry of the current (pinned) directory, its dot names too, removed
# as rm -rf removed it, through _ACCT_RM_OWN_PL: only what the uids $1 own,
# never anything below a directory another user owns. find hands the names
# over in batches, so a directory of any size fits. Prints dev:ino of each
# entry left.
_ltd_rm_own_all_here() {
  find . -mindepth 1 -maxdepth 1 \
    -exec perl -e "${_ACCT_RM_OWN_PL}" -- r "${1}" - {} + 2> /dev/null
  return 0
}
# A mode set on names in a directory an account owns, never through a link:
# each name is opened without following one and without blocking on a FIFO,
# checked to be the expected type and changed through the open handle, so a
# name swapped for a link at any moment is refused, not followed. A regular
# file is changed only while it has a single link: a hard link the account
# put there shares its file with a name elsewhere, which would get the mode
# too. Run it inside _ltd_in_real_dir or from find -execdir: O_NOFOLLOW
# covers the last name only. Args: f|d (regular file or directory), the mode
# (octal, or +octal to add bits), the names.
_LTD_FCHMOD_PL='use Fcntl;
my ($t, $m) = (shift @ARGV, shift @ARGV);
for my $f (@ARGV) {
  sysopen(my $h, $f, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  if (($t eq "f" && -f _ && $s[3] == 1) || ($t eq "d" && -d _)) {
    chmod($m =~ /^\+/ ? (($s[2] & 07777) | oct(substr($m, 1))) : oct($m), $h);
  }
  close($h);
}'
_ltd_chmod_nofollow() {
  # $1 = mode, the rest = regular files
  local _m="${1}"
  shift
  [ "$#" -gt 0 ] || return 0
  perl -e "${_LTD_FCHMOD_PL}" f "${_m}" "$@" 2> /dev/null
}
# The same for every regular file directly in the current (pinned) directory:
# the glob expands here, never in the caller's directory. $1 = mode.
_ltd_chmod_nofollow_here() (
  shopt -s dotglob nullglob
  _ltd_chmod_nofollow "${1}" ./*
)
# A tree walk that hands names over (find -execdir, inside a pinned
# directory): each name is opened without following a link or blocking on a
# FIFO, and only a directory or a single-link regular file is changed,
# through its handle. A hard link planted in the tree is never handed over,
# and a link, a FIFO or a socket is left alone (nothing checks who owns a
# link).
_ACCT_REOWN_PL='use Fcntl; my ($u, $g, @f) = @ARGV; for my $f (@f) { sysopen(my $h, $f, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or next; my @s = stat($h); chown($u, $g, $h) if @s && (-d _ || (-f _ && $s[3] == 1)); close($h); } exit 0'
# The owner-checked twins, one text with night/20-sites.sh's: given first
# the uids they act for (_acct_walk_uids), a name another named uid owns is
# left and printed (dev:ino), and nothing is changed unless the current
# directory and every directory above it, up to /, are owned by those uids.
# A gid given with a + first keeps the group write of what is handed over,
# as the ownership fixers' -W does; no caller here gives one. A list with '='
# first takes a uid no passwd entry names only when it is listed: the
# control folder's hand-overs give one (_ltd_ctrl_init, _ltd_ctrl_info_owner).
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
# chown -h [-R] <owner:group> <names> the way _ACCT_REOWN_PL hands names
# over, in the current (pinned) directory: the owner and group taken as
# numbers or resolved to numbers first (one that does not resolve is
# refused), then each ./name, or with -R every entry at and below each name,
# walked by find (any find tests after the names apply first) and handed over
# from -execdir, one ./name in the directory find holds.
_ltd_reown_here() {
  local _r="" _uid _gid
  if [ "${1}" = "-R" ]; then
    _r="-R"
    shift
  fi
  _uid="${1%%:*}"
  _gid="${1#*:}"
  [[ "${_uid}" =~ ^[0-9]+$ ]] || _uid=$(id -u -- "${_uid}" 2> /dev/null)
  [[ "${_gid}" =~ ^[0-9]+$ ]] \
    || _gid=$(getent group "${_gid}" 2> /dev/null | cut -d: -f3)
  [[ "${_uid}" =~ ^[0-9]+$ && "${_gid}" =~ ^[0-9]+$ ]] || return 1
  shift
  if [ -n "${_r}" ]; then
    env PATH=/usr/local/bin:/usr/bin:/bin find "$@" \( -type d -o -type f \) \
      -execdir perl -e "${_ACCT_REOWN_PL}" "${_uid}" "${_gid}" {} +
  else
    perl -e "${_ACCT_REOWN_PL}" "${_uid}" "${_gid}" "$@"
  fi
}
# "$@" run in the current (pinned) directory as $1 (owner:group, resolved to
# numbers first) with the login's own supplementary groups and nothing of
# root's: what it writes is the account's own from the start, so root never
# writes through a path the account can change under it. Its own groups,
# not none: the system binaries are root:users 0750, and a login whose
# primary group is its instance's reaches them through its 'users'
# membership only.
_ltd_as_owner_here() {
  local _uid _gid
  _uid=$(id -u -- "${1%%:*}" 2> /dev/null)
  _gid=$(getent group "${1#*:}" 2> /dev/null | cut -d: -f3)
  [[ "${_uid}" =~ ^[0-9]+$ && "${_gid}" =~ ^[0-9]+$ ]] || return 1
  shift
  setpriv --reuid="${_uid}" --regid="${_gid}" --init-groups "$@"
}
# The HTTP basic auth password files and their directory, as the Aegir task
# expects them: passwords.d the account's, in the web server's group, setgid
# and 02710 (nginx traverses, no other account does), each file 0640 in that
# group. Opened like _LTD_FCHMOD_PL and changed through the handle: the
# directory only when the account owns it (n: root, only for one this pass
# has just made), a file only when it is regular, the account's, with a
# single link. Args: d|n|f, the mode (octal), the account user, the web
# group, the names.
_LTD_WEBREAD_PL='use Fcntl;
my ($t, $m) = (shift @ARGV, oct(shift @ARGV));
my $uid = (getpwnam(shift @ARGV))[2];
my $gid = (getgrnam(shift @ARGV))[2];
defined $uid && defined $gid or exit 1;
for my $f (@ARGV) {
  sysopen(my $h, $f, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  if (-d _ && (($t eq "d" && $s[4] == $uid) || ($t eq "n" && $s[4] == 0))) {
    chown($uid, $gid, $h);
    chmod($m, $h);
  }
  elsif ($t eq "f" && -f _ && $s[4] == $uid && $s[3] == 1) {
    chown(-1, $gid, $h);
    chmod($m, $h);
  }
  close($h);
}'
# passwords.d in the current (pinned) nginx dir, made when missing.
# $1 = the account user.
_ltd_basic_auth_dir_here() {
  local _t=d
  if [ ! -e ./passwords.d ] && [ ! -L ./passwords.d ]; then
    mkdir -m 02710 ./passwords.d 2> /dev/null && _t=n
  fi
  perl -e "${_LTD_WEBREAD_PL}" "${_t}" 02710 "${1}" "${_WEBG}" ./passwords.d 2> /dev/null
}
# Every password file directly in the current (pinned) passwords.d.
# $1 = the account user.
_ltd_basic_auth_modes_here() (
  shopt -s dotglob nullglob
  set -- "${1}" ./*
  [ "$#" -gt 1 ] || return 0
  perl -e "${_LTD_WEBREAD_PL}" f 0640 "${1}" "${_WEBG}" "${@:2}" 2> /dev/null
)
# rm -f of a glob in the current (pinned) directory; $1 = the pattern,
# quoted by the caller so it expands here.
_ltd_rm_here() {
  # shellcheck disable=SC2086
  rm -f -- ./${1}
}
# True in a pinned directory that is the account's own, or the empty
# root-owned one root has just made at the name: a root-owned directory of
# the account's own tree renamed onto the name (/data/disk/<oN>/.boa-ctrl or
# undo/, a developer home's platforms/) is never swept, handed over or
# written. $1 = the account.
_ltd_mine_here() {
  [ "$(stat -c %U .)" = "${1}" ] && return 0
  [ "$(stat -c %u .)" = "0" ] && [ -z "$(ls -A . 2> /dev/null)" ]
}
# The current (pinned) directory and everything below it handed to $2
# (uid:gid numbers) through _SAT_REOWN_OWN_PL with the uids $1: only what root
# or those uids own, nothing below a directory another named uid owns, never
# through a link nor on a hard-linked file; perl starts only where an entry
# is not yet that owner's and group's, or is a set-ID file, or another
# user's. Prints dev:ino of each entry left for another owner.
_ltd_reown_own_here() {
  local _o="${1}" _u="${2%%:*}" _g="${2#*:}"
  [[ "${_u}" =~ ^[0-9]+$ && "${_g}" =~ ^[0-9]+$ ]] || return 1
  perl -e "${_SAT_REOWN_OWN_PL}" -- "${_o}" "${_u}" "${_g}" . || return 1
  env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 \( -type d -o -type f \) \
    \( ! -uid "${_u}" -o ! -gid "${_g}" -o -type f \( -perm -4000 -o -perm -2000 \) \) \
    -execdir perl -e "${_SAT_REOWN_OWN_PL}" -- "${_o}" "${_u}" "${_g}" {} +
}
# One NOTE line, for the run's report, when the dev:ino lines $1 name any
# entry (each counted once): "$2 left N entries owned by another user $3 in
# <the current directory>".
_ltd_left_note() {
  local _n
  _n=$(printf '%s\n' "${1}" | grep -E '^[0-9]+:[0-9]+$' | sort -u | grep -c .)
  [ "${_n}" -gt 0 ] 2> /dev/null || return 0
  echo "NOTE: ${2} left ${_n} entries owned by another user ${3} in $(/bin/pwd -P)"
}
# The names after the uids $1 and the mode $2 in the current (pinned)
# directory given that mode (regular files only) through _SAT_CHMOD_OWN_PL:
# another user's file at the name keeps its mode. Nothing printed.
_ltd_chmod_own_here() {
  local _o="${1}" _m="${2}" _l
  shift 2
  _l=$(perl -e "${_SAT_CHMOD_OWN_PL}" -- "${_o}" f "${_m}" "$@" 2> /dev/null)
  _ltd_left_note "${_l}" "the key file modes" "as they were"
  return 0
}
# owner:group names as uid:gid numbers, or status 1
_ltd_num_ids() {
  local _u _g
  _u=$(id -u -- "${1%%:*}" 2> /dev/null)
  _g=$(getent group "${1#*:}" 2> /dev/null | cut -d: -f3)
  [[ "${_u}" =~ ^[0-9]+$ && "${_g}" =~ ^[0-9]+$ ]] || return 1
  echo "${_u}:${_g}"
}
# The names matching the globs after the uids $1 removed in the current
# (pinned) directory, a directory with everything below it, through
# _ACCT_RM_OWN_PL (op r): only what root or those uids own, nothing below a
# directory another user owns; what is left is said on one NOTE line. Each
# glob expands here, never in the caller's directory.
_ltd_rm_glob_own_here() {
  local _o="${1}" _g _f _l
  local -a _n=()
  shift
  for _g in "$@"; do
    # unquoted on purpose: the glob is the point
    for _f in ./${_g}; do
      [ -e "${_f}" ] || [ -L "${_f}" ] || continue
      _n+=("${_f}")
    done
  done
  [ "${#_n[@]}" -gt 0 ] || return 0
  _l=$(perl -e "${_ACCT_RM_OWN_PL}" -- r "${_o}" - "${_n[@]}" 2> /dev/null)
  _ltd_left_note "${_l}" "the removal of retired names" "in place"
  return 0
}
# The current (pinned) directory and everything below it handed to $2
# (owner:group names) with the uids $1 (_ltd_reown_own_here), what is left
# said on one NOTE line naming $3; status 1 only when the directory itself,
# or one above it, is another user's (an entry left inside it is not a
# refusal of the place: the walk's own status says so too, so it is not
# read).
_ltd_tree_own_here() {
  local _ids _l
  _ids=$(_ltd_num_ids "${2}") || return 1
  if ! _l=$(perl -e "${_SAT_REOWN_OWN_PL}" -- "${1}" "${_ids%%:*}" "${_ids#*:}" . 2> /dev/null); then
    _ltd_left_note "${_l}" "${3}" "in place"
    return 1
  fi
  _l="${_l}"$'\n'"$(_ltd_reown_own_here "${1}" "${_ids}" 2> /dev/null)"
  _ltd_left_note "${_l}" "${3}" "in place"
  return 0
}
# The main login's users/ store (the current, pinned directory) handed to $2
# (owner:group) with the uids $1, made 0700, and every regular file directly
# in it set 0600, only what root or those uids own (_ltd_tree_own_here,
# _ltd_chmod_own_here); nothing changes in a users/ another user owns.
_ltd_users_store_here() (
  shopt -s dotglob nullglob
  _ltd_tree_own_here "${1}" "${2}" "the users/ store hand-over" || exit 0
  chmod 700 .
  _ltd_left_note "$(perl -e "${_SAT_CHMOD_OWN_PL}" -- "${1}" f 0600 ./* 2> /dev/null)" \
    "the users/ store's file modes" "as they were"
)
# ~/.lhistory, inside the real home: created exclusively at its own name
# (never replacing one there, a link included), empty and 0644, and handed
# over through the handle that created it, never by the name afterwards.
# Where the owner does not resolve it stays root's. $1 = owner:group.
_ltd_lhistory_put() {
  local _uid _gid
  _uid=$(id -u -- "${1%%:*}" 2> /dev/null)
  _gid=$(getent group "${1#*:}" 2> /dev/null | cut -d: -f3)
  if [[ ! "${_uid}" =~ ^[0-9]+$ || ! "${_gid}" =~ ^[0-9]+$ ]]; then
    _uid=0
    _gid=0
  fi
  perl -e "${_ACCT_PUT_PL}" ./.lhistory "${_uid}" "${_gid}" 0644 \
    < /dev/null 2> /dev/null
  return 0
}
# ~/.bazaar's config, inside the real directory, put as the account's own
# (_ltd_put_own_here, 0644). $1 = owner:group.
_ltd_bzr_conf() {
  printf '%s\n' "ignore_missing_extensions=True" \
    | _ltd_put_own_here bazaar.conf "${1}" 0644
  chmod 700 .
}
# An Aegir identity's Drush 8 files inside its real ~/.drush: 0440, the
# control ones 0400, the directory 0710. oN (or aegir) owns the directory,
# the identity every Aegir task and site-local Drush run as, so a hostile
# drush include or a compromised task can swap any of these names (or
# ~/.drush itself) for a link; 0400 on a shared system path would take the
# box down.
_ltd_drush_alias_modes() {
  find . -maxdepth 1 -name '*.php' -type f \
    -exec perl -e "${_LTD_FCHMOD_PL}" f 0440 {} + 2> /dev/null
  _ltd_chmod_nofollow 0400 ./drushrc.php ./hm.alias.drushrc.php \
    ./hostmaster*.php ./platform_*.php ./server_*.php
  # only when it differs: a chmod moves the folder's change time even to
  # the same mode, and the account's runner clears its Drush cache on that
  [[ "$(stat -c %a . 2> /dev/null)" == "710" ]] || chmod 0710 .
}
# The same identity's Drush 9+ store inside its real ~/.drush/sites: the yml
# twins of those files, a server alias's with its database DSN and the
# hostmaster's with its keys, in a directory the shell login could enter
# through the group. Only the owner reads its own store (websh reads the
# caller's own HOME), so the directory is 0700 and each twin 0600, as the
# converters now write them; owner-writable, since a converter rewrites a
# twin in place when its alias changes.
_ltd_drush_yml_modes() {
  find . -maxdepth 1 -name '*.yml' -type f \
    -exec perl -e "${_LTD_FCHMOD_PL}" f 0600 {} + 2> /dev/null
  [[ "$(stat -c %a . 2> /dev/null)" == "700" ]] || chmod 0700 .
}
# A file root keeps in a directory an account owns (static/control, oN's
# log/ and nginx post.d/): put as a fresh file inside the real directory,
# read without following a link or blocking on a FIFO (bounded), removed and
# unlocked only there. The account can put a link in any of these
# directories with no race to win. $1 = the directory, then the name (and
# content).
_ltd_put_in() {
  local _d="${1}"
  shift
  _ltd_in_real_dir "${_d}" _ltd_stamp_put "$@"
}
_ltd_swap_in() {
  local _d="${1}"
  shift
  _ltd_in_real_dir "${_d}" _ltd_stamp_swap "$@"
}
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
# The engines count the pool sizing multiplies by, for the account at $1:
# its log/cores.txt only as root wrote it under that name (_PLAN_HREAD_PL) and
# only a whole number (blanks around it dropped, leading zeros too, at most
# nine digits); otherwise _CLIENT_CORES stays as root's cnf set it. log/ is
# the account's: a file it made there, or a file of root's it renamed to
# cores.txt, raises no pool.
_ltd_cores_now() {
  local _v
  _v="$(_ltd_in_real_dir "${1}/log" perl -e "${_PLAN_HREAD_PL}" \
    -- ./cores.txt read && printf x)" || return 0
  _v="${_v%x}"
  _v="${_v#*$'\n'}"
  _v="${_v#"${_v%%[![:space:]]*}"}"
  _v="${_v%"${_v##*[![:space:]]}"}"
  [[ "${_v}" =~ ^[0-9]+$ ]] || return 0
  _v="${_v#"${_v%%[!0]*}"}"
  [ -n "${_v}" ] && [ "${#_v}" -le 9 ] || return 0
  _CLIENT_CORES="${_v}"
}
# Every plan file of root's in the account's log/ ($1 the account's root)
# stamped with its own name each pass (_PLAN_HREAD_PL "stamp"), so a file root
# or the operator has just written carries its name within minutes and a
# rename by the account no longer passes it off under another plan name.
_ltd_plan_stamp() {
  local _n
  for _n in option cores subscr diskspace extra extra_edge extra_aero \
    extra_power prev_option prev_cores original_option original_cores; do
    [ -f "${1}/log/${_n}.txt" ] || continue
    _ltd_in_real_dir "${1}/log" perl -e "${_PLAN_HREAD_PL}" \
      -- "./${_n}.txt" stamp > /dev/null 2>&1
  done
}
# Whether the site dir $1 is there and holds anything but directories: a
# settings file, a store link, any file at all. Listed from inside the dir,
# never through a link at its name; a dir that is not a plain directory, or
# cannot be listed, counts as holding something, so it is never taken for a
# gone site's leftover. Status 1 only for an absent dir or one of empty
# folders.
_ltd_site_dir_holds() {
  local _f
  [ -e "${1}" ] || [ -L "${1}" ] || return 1
  [ -d "${1}" ] && [ ! -L "${1}" ] || return 0
  _f=$(cd -P -- "${1}" 2> /dev/null \
    && find . -mindepth 1 ! -type d -print -quit 2> /dev/null) || return 0
  [ -n "${_f}" ]
}
# The drushrc aliases a yml store is converted from, as one sum: every name,
# and each file's content read as _ltd_read_in reads it. C collation keeps the
# order the same whatever locale runs the pass. Run inside _ltd_in_real_dir.
_ltd_alias_set_sum() {
  local LC_ALL=C
  local _a=""
  for _a in ./*.alias.drushrc.php; do
    [ -e "${_a}" ] || [ -L "${_a}" ] || continue
    printf '%s\n' "${_a#./}"
    timeout 10 dd if="${_a}" iflag=nofollow,nonblock,fullblock \
      bs=1048576 count=1 status=none 2> /dev/null
  done | md5sum | cut -d' ' -f1
}
# True when the directory $1 holds a name matching the glob $2: listed inside
# the real directory (_ltd_in_real_dir), never through a link an account
# planted at any name on the way.
_ltd_holds() {
  _ltd_in_real_dir "${1}" compgen -G "./${2}" > /dev/null
}
# What a _ltd_alias_store_rebuild return code means, for the pass report and
# the notice, read with the step that failed (_ltdStoreStep): a failed
# conversion leaves the store as it was, a failed swap may leave it partly
# replaced.
_ltd_alias_store_why() {
  if [ "${_ltdStoreStep}" = "convert" ]; then
    case "${1}" in
      124) printf '%s' "drush10 site:alias-convert timed out; the last store is kept" ;;
      137) printf '%s' "drush10 site:alias-convert timed out or was killed; the last store is kept" ;;
      *) printf '%s' "drush10 site:alias-convert exited ${1}; the last store is kept" ;;
    esac
    return 0
  fi
  case "${1}" in
    3) printf '%s' "the conversion wrote no yml alias; the last store is kept" ;;
    4) printf '%s' "the store or its staging directory is not a directory; the last store is kept" ;;
    5) printf '%s' "not every converted file could be moved in; the store is partly replaced" ;;
    124|137) printf '%s' "moving the converted store in timed out; it may be partly replaced" ;;
    *) printf '%s' "moving the converted store in failed (${1}); it may be partly replaced" ;;
  esac
}
# The limited-shell key line a site's copy last landed with (recorded after a
# pass in which every live copy landed), empty when it never landed. $1 = site
# name; reads the caller's _ftpPrev.
_ltd_ftp_line_last() {
  printf '%s\n' "${_ftpPrev}" \
    | awk -v n="${1}" '$1 == n && $2 == "live" { print; exit }'
}
# A site's alias copy put in the limited-shell ~/.drush and its key line
# added: root's view of the alias, its name and a digest of root's bytes taken
# before the copy is compared or put, never what the tenant's directory holds.
# A copy that does not land adds no line and makes the pass leave that store
# alone (_ftpMiss). $1 = site name; sets the mirror loop's _ftpKey, _ftpMiss
# and _isAliasUpdate.
_ltd_ftp_copy_keyed() {
  local _n="${1}"
  local _main="${_pthParentUsr}/.drush/${_n}.alias.drushrc.php"
  local _copy="./${_n}.alias.drushrc.php"
  local _dig=""
  # Root-written file in the tenant's own home: strip a plant at its name,
  # then compare and copy inside the pinned ~/.drush (see _ltd_alias_put).
  # Only the copy -- the main alias may be a link.
  _ltd_in_real_dir "${_ftpD}" _desymlink_planted "${_copy}"
  _dig=$(_ltd_read_in "${_pthParentUsr}/.drush" "${_n}.alias.drushrc.php" \
    | md5sum | cut -d' ' -f1)
  if _ltd_in_real_dir "${_ftpD}" _ltd_alias_same "${_main}" "${_copy}"; then
    _ftpKey="${_ftpKey}${_n} live ${_dig}"$'\n'
  elif _ltd_in_real_dir "${_ftpD}" _ltd_alias_put "${_main}" "${_copy}"; then
    _isAliasUpdate=YES
    _ftpKey="${_ftpKey}${_n} live ${_dig}"$'\n'
  else
    # A copy that cannot land in an existing ~/.drush (a directory swapped
    # in after the sweep) is reported. A first pass may run before ~/.drush
    # exists.
    _ftpMiss=YES
    if [ -d "${_ftpD}" ] && [ ! -L "${_ftpD}" ]; then
      _ltd_notice "alias-copy-${_USER}-${_n}" \
        "alias copy for ${_USER}.ftp not written" "${_n}"
    fi
  fi
}
# True when ./$1 is a regular file, not a link (run inside _ltd_in_real_dir).
_ltd_is_file_here() {
  [ -f "./${1}" ] && [ ! -L "./${1}" ]
}
# True when a rebuild of the same aliases was tried less than an hour ago
# ($1 = its try record, $2 = the current sum).
_ltd_alias_store_held() {
  [ "$(cat "${1}" 2>/dev/null)" = "${2}" ] \
    && [ -n "$(find "${1}" -mmin -60 2>/dev/null)" ]
}
# One Drush 9+ yml store rebuilt as its own login: converted into
# ~/.drush/sites/.stage (a dot directory, which alias discovery skips) and put
# in place only when the conversion finished and wrote a store, so a failed
# conversion keeps the last one instead of leaving it empty. The new files
# are moved in first and only then the names this conversion did not write
# are removed, so a swap cut short leaves every name in place, old or new.
# Every step runs as the login inside its own tree and root never lists it;
# only the Drush runs start a login shell (their PHP settings), and every
# step is timed. $1 = login; $2 = "own" for a platform developer account,
# whose drush.yml names the store alone (written here, never core:init's)
# and whose store is made again when it is not a real directory. Returns 0,
# the conversion's rc, 3 when it wrote no yml for existing aliases, 4 when
# the store or its staging directory is not a directory, 5 when not every
# file could be moved in (a directory at a name included);
# _ltd_alias_store_why says each in words.
_ltd_alias_store_rebuild() {
  local _u="${1}"
  local _own="${2}"
  local _rc=0
  # the non-login steps start from nothing of root's environment
  local _ltdPlainPath="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  env -i PATH="${_ltdPlainPath}" timeout -k 10 60 su -s /bin/bash "${_u}" \
    -c 'rm -rf -- "${HOME}/.drush/sites/.stage"' &> /dev/null
  _ltdStoreStep=convert
  if [ "${_own}" = "own" ]; then
    env -i PATH="${_ltdPlainPath}" timeout -k 10 60 su -s /bin/bash "${_u}" <<'EOF' &> /dev/null
cd "${HOME}/.drush" 2> /dev/null || exit 0
if [ -L sites ] || { [ -e sites ] && [ ! -d sites ]; }; then
  rm -f -- sites
fi
mkdir -p sites
rm -rf -- drush.yml
printf '%s\n' 'drush:' '  paths:' '    alias-path:' "      - '\${env.HOME}/.drush/sites'" > drush.yml
EOF
  else
    timeout -k 10 120 su -s /bin/bash - "${_u}" -c "drush10 core:init --yes" &> /dev/null
  fi
  # umask 077: the yml twins carry what their 0400 aliases keep from the
  # group (_ltd_drush_yml_modes)
  timeout -k 10 120 su -s /bin/bash - "${_u}" -c "umask 077; drush10 site:alias-convert ~/.drush/sites/.stage --yes" &> /dev/null
  _rc=$?
  if [ "${_rc}" -eq 0 ]; then
    _ltdStoreStep=swap
    env -i PATH="${_ltdPlainPath}" timeout -k 10 120 su -s /bin/bash "${_u}" <<'EOF' &> /dev/null
cd "${HOME}/.drush/sites" 2> /dev/null || exit 4
[ -d .stage ] && [ ! -L .stage ] || exit 4
if ! compgen -G '.stage/*.site.yml' > /dev/null \
  && compgen -G '../*.alias.drushrc.php' > /dev/null; then
  exit 3
fi
_bad=0
_new=$'\n'
_newm=$'\n'
for _f in .stage/*.yml; do
  [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
  mv -fT -- "${_f}" "./${_f#.stage/}" || _bad=1
  _new="${_new}${_f#.stage/}"$'\n'
done
if compgen -G '.stage/.checksums/*.md5' > /dev/null; then
  if [ -L .checksums ] || { [ -e .checksums ] && [ ! -d .checksums ]; }; then
    rm -f -- .checksums
  fi
  mkdir -p .checksums || _bad=1
  for _f in .stage/.checksums/*.md5; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    mv -fT -- "${_f}" ".checksums/${_f#.stage/.checksums/}" || _bad=1
    _newm="${_newm}${_f#.stage/.checksums/}"$'\n'
  done
fi
[ "${_bad}" = 0 ] || exit 5
for _f in ./*.yml; do
  [ -e "${_f}" ] || [ -L "${_f}" ] || continue
  [ -d "${_f}" ] && [ ! -L "${_f}" ] && continue
  case "${_new}" in *$'\n'"${_f#./}"$'\n'*) continue ;; esac
  rm -f -- "${_f}"
done
if [ -d .checksums ] && [ ! -L .checksums ]; then
  for _f in .checksums/*.md5; do
    [ -e "${_f}" ] || [ -L "${_f}" ] || continue
    case "${_newm}" in *$'\n'"${_f#.checksums/}"$'\n'*) continue ;; esac
    rm -f -- "${_f}"
  done
fi
rm -rf -- .stage
exit 0
EOF
    _rc=$?
  fi
  if [ "${_rc}" -ne 0 ]; then
    env -i PATH="${_ltdPlainPath}" timeout -k 10 60 su -s /bin/bash "${_u}" \
      -c 'rm -rf -- "${HOME}/.drush/sites/.stage"' &> /dev/null
  fi
  return "${_rc}"
}
_ltd_rm_in() {
  local _d="${1}"
  shift
  _ltd_in_real_dir "${_d}" _ltd_rm_here "$@"
}
_ltd_unlock_here() {
  # +i cleared on single-link regular files only, through a handle
  # (_ACCT_CHATTR_PL): never through a link, and never on the file a hard
  # link put at the name shares; names = the args
  local _f
  for _f in "$@"; do
    [ -f "./${_f}" ] && [ ! -L "./${_f}" ] \
      && perl -e "${_ACCT_CHATTR_PL}" - "./${_f}" &> /dev/null
  done
  return 0
}
# The tenant's static/control: the main login owns it (and any co-tenant can
# replace the name in 02775 static/). A file root writes for the main login
# is put as the main login's own through its handle (_ltd_put_own_here),
# never chowned by name; root's stamps stay root's.
_ltd_ctrl_read() {
  # $1 = name; prints its content, empty for a link, a FIFO or nothing
  _ltd_read_in "${_dscUsr}/static/control" "${1}"
}
_ltd_ctrl_put_here() {
  printf '%s\n' "${2}" \
    | _ltd_put_own_here "${1}" "${_USER}.ftp:${_ctlGroup}" 0644
}
_ltd_ctrl_put() {
  # $1 = name, $2 = content: a file of the main login's
  _ltd_in_real_dir "${_dscUsr}/static/control" _ltd_ctrl_put_here "$@"
}
_ltd_ctrl_stamp() {
  # $1 = name, $2 = content: a stamp of root's
  _ltd_put_in "${_dscUsr}/static/control" "$@"
}
_ltd_ctrl_rm() {
  # $1 = name or pattern (quoted), removed inside the real directory
  _ltd_rm_in "${_dscUsr}/static/control" "$@"
}
# The gid of the account $1's own group, or -1 when it is still on the
# box-wide group (whose members are every other account's .ftp login too).
_ltd_own_gid() {
  local _g
  # Only when the account and its main login both have it as their primary
  # group, and no revert of it is waiting on a busy identity: the login is
  # what makes files in control/, and a revert re-groups its set-group-ID
  # folders to the box-wide group, which new files there then take.
  [ -s "/var/log/boa/instgrp.revert-pending.${1}" ] && { echo -1; return 0; }
  if [ "$(id -gn -- "${1}" 2> /dev/null)" = "${1}" ] \
    && [ "$(id -gn -- "${1}.ftp" 2> /dev/null)" = "${1}" ]; then
    _g=$(getent group "${1}" 2> /dev/null | cut -d: -f3)
    [[ "${_g}" =~ ^[0-9]+$ ]] && { echo "${_g}"; return 0; }
  fi
  echo -1
}
# The group the account $1's static/control files are handed to: root while
# it has no group of its own (_ltd_own_gid), so a file the login made there
# during a pass is never handed to the shared group with its group write
# still on; else the pass's group $2. The Octopus pass and BOA.sh hand an
# unconverted account's control tree to root too; they judge by the main
# user's group alone, so while a revert waits or the login is back on users
# they give it the account's group, and the next pass here takes it back.
_ltd_ctl_group() {
  if [ "$(_ltd_own_gid "${1}")" = "-1" ]; then
    echo root
  else
    echo "${2}"
  fi
}
# What root or the account's identities own (the uids given second, with the
# account's recorded removed identities) in the current (pinned) directory, never through
# a link nor on a hard-linked file, and nothing unless this directory and
# every one above it up to / are theirs: with t, a directory writable by
# others or by a group that is not the account's own (the gid given third,
# -1 for none) gets the sticky bit, so no one outside the account can rename
# or remove what is not theirs in it; with w, such write is taken off (a
# directory group root holds is not another account's; a file keeps group
# write only for the account's own group), a file losing it loses any
# set-ID bit too, and, for an account with no group of its own, a directory
# is handed to group root and made set-group-ID, so what the account makes
# in it later takes group root, never the shared group (a folder can come
# without that bit, as one did on an account moved back to the shared
# group).
_LTD_SHUT_OWN_PL='use Fcntl;
my ($op, $o, $g) = (shift @ARGV, shift @ARGV, shift @ARGV);
$g = -1 unless defined $g && $g =~ /^[0-9]+$/;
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
for my $f (@ARGV) {
  sysopen(my $h, $f, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  if (@s && own($s[4]) && (-d _ || (-f _ && $s[3] == 1))) {
    my ($m, $x) = ($s[2] & 07777, 02 | (($s[5] == $g || (-d _ && $s[5] == 0)) ? 0 : 020));
    if ($op eq "t") {
      chmod($m | 01000, $h) if -d _ && ($m & $x) && !($m & 01000);
    } elsif ($op eq "w" && -d _) {
      my $n = ($m & ~$x) | ($g < 0 ? 02000 : 0);
      chown(-1, 0, $h) if $g < 0 && $s[5] != 0;
      chmod($n, $h) if $n != $m || ($g < 0 && $s[5] != 0);
    } elsif ($op eq "w") {
      chmod($m & ~$x & ~06000, $h) if $m & $x;
    }
  }
  close($h);
}
exit 0;'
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
# Every number a user has again leaves the lists (its files are that user's
# now), and so does the list of an account no longer in passwd.
_ltd_acct_gone_prune_all() {
  local _f _a _u _keep _gone _c _x _d=/data/conf/acct-uids
  local -A _seen=()
  # an account counts as gone only while passwd answers for root
  getent passwd root > /dev/null 2>&1 || return 0
  for _f in "${_d}"/*; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    _a="${_f##*/}"
    _a="${_a%.gone}"
    [[ "${_a}" =~ ^[a-z0-9-]+$ ]] || continue
    [ -n "${_seen[${_a}]:-}" ] && continue
    _seen[${_a}]=1
    if ! id -u -- "${_a}" > /dev/null 2>&1; then
      # the account is gone (removed other than by boa cleanup purge): the
      # numbers it recorded and those its identities held (its uid list) no
      # user has stay held, for no account; nothing goes unless both read
      _c=""
      if [ -f "${_d}/${_a}.gone" ] && [ ! -L "${_d}/${_a}.gone" ]; then
        _c=$(cat -- "${_d}/${_a}.gone") || continue
      fi
      if [ -f "${_d}/${_a}" ] && [ ! -L "${_d}/${_a}" ]; then
        _x=$(tr ',' '\n' < "${_d}/${_a}") || continue
        _c="${_c}"$'\n'"${_x}"
      fi
      _gone=""
      while IFS= read -r _u; do
        [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
        getent passwd "${_u}" > /dev/null 2>&1 && continue
        _gone="${_gone} ${_u}"
      done <<< "${_c}"
      # shellcheck disable=SC2086
      _acct_purged_add ${_gone} && rm -f -- "${_d}/${_a}.gone" "${_d}/${_a}"
      continue
    fi
    _f="${_d}/${_a}.gone"
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    _keep=""
    while IFS= read -r _u; do
      [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
      getent passwd "${_u}" > /dev/null 2>&1 && continue
      _keep="${_keep}${_u}"$'\n'
    done < "${_f}"
    [ "$(grep -E '^[1-9][0-9]*$' "${_f}")" = "${_keep%$'\n'}" ] && continue
    _acct_gone_write "${_f}" "${_keep%$'\n'}"
  done
  return 0
}
# Run inside the real static/: when control/ is a folder whose own owner no
# passwd entry names, the gate files in it go and each name removed is
# printed, the folder first closed to group and other writers (another
# login of the account that made it could put a gate back before root hands
# it over). A removed login's folder is under such a number; root's walks
# take it as the account's own, and hand the folder over, only when the
# number was one of the account's identities (_acct_walk_uids), and a gate
# left in it would then hold the account's sites. The worker is parked
# through a move, so no gate of a move is lost here.
_ACCT_GONE_GATE_PL='my @s = lstat("./control") or exit 0;
exit 0 unless ($s[2] & 0170000) == 0040000;
{
  local $! = 0;
  exit 0 if defined(getpwuid($s[4]));
  exit 0 unless $! == 0 || $!{ENOENT} || $!{ESRCH} || $!{EBADF} || $!{EPERM};
}
chdir("./control") or exit 0;
my @d = stat(".");
exit 0 unless @d && $d[0] == $s[0] && $d[1] == $s[1];
chmod(($d[2] & 07777) & ~022, ".") if $d[2] & 022;
for my $n ("http-off.pid", "http-off-host.pid") {
  print "$n\n" if lstat($n) && unlink($n);
}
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
# The uids root's walks over the account $1's trees act on, comma-separated:
# root's own (0, what root wrote there for the account) and those of every
# identity of the account as passwd names them: oN and oN.<name>, that is
# its .ftp login, its client sub-accounts oN.<client> and oN.<client>-dev
# and its PHP-FPM users oN.web and oN.<ver>.web. An account name holds no
# dot, so the match is exact: o1 never takes o10's. Status 1, and nothing,
# unless the account itself is in passwd. The numbers of the account's
# removed identities that root recorded in /data/conf/acct-uids/<oN>.gone
# (the ltd worker, before deluser frees one) are listed too while no user
# has them. Root's check of the control folder, its reads of the control
# files and its hand-overs into that folder take a uid no passwd entry names
# only when it is listed: another account's removed login leaves files under
# such a number too. Its other hand-overs, mode walks and removal walks
# still take any.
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
# The reset of an account's ~/.drush, run inside the real directory: its
# globs expand there, and usr/ is entered the same way. The directory is
# handed to the account and made 02755 first, from inside itself, and only
# when it is the account's own, the empty one root has just made
# (_ltd_mine_here) or an earlier release's root-made one of alias copies
# (_ltd_drush_copies_here): any other root-owned directory of the home
# renamed onto the name is neither emptied nor handed over. Done before usr/
# is made, which would leave a new directory no longer empty. The login can
# rename into ~/.drush, or into its usr/, what another account left
# group-writable: every removal goes through _ACCT_RM_OWN_PL, so only what
# root or the account's own identities own (_acct_walk_uids) is removed,
# never anything below a directory another user owns, and one NOTE line
# counts what was left. $1 = hosted YES|NO, $2 = owner:group, $3 = the
# instance user.
_ltd_drush_strip() {
  local _o _l
  _ltd_mine_here "${2%%:*}" || _ltd_drush_copies_here "${3}" || return 1
  chown -h "${2}" . || return 1
  chmod 02755 . || return 1
  _o=$(_acct_walk_uids "${3}") || _o="0"
  if [ "${1}" = "YES" ]; then
    _l=$(_ltd_rm_own_all_here "${_o}")
  else
    _l=$(
      perl -e "${_ACCT_RM_OWN_PL}" -- h "${_o}" - ./drush_make ./registry_rebuild \
        ./clean_missing_modules ./drupalgeddon ./drush_ecl ./make_local \
        ./safe_cache_form* 2> /dev/null
      _ltd_in_real_dir ./usr _ltd_drush_strip_usr "${_o}"
      perl -e "${_ACCT_RM_OWN_PL}" -- h "${_o}" - ./.ctrl* 2> /dev/null
      perl -e "${_ACCT_RM_OWN_PL}" -- r "${_o}" - ./cache ./drush.ini \
        ./*drushrc* ./*.inc 2> /dev/null
    )
  fi
  _l=$(printf '%s\n' "${_l}" | grep -E '^[0-9]+:[0-9]+$' | sort -u | grep -c .)
  if [ "${_l}" -gt 0 ]; then
    echo "NOTE: ${3}: the ~/.drush reset left ${_l} entries owned by another user in place in $(/bin/pwd -P)"
  fi
  mkdir -p ./usr
}
# The instance's Drush 8 extensions linked into the real ~/.drush/usr (the
# current, pinned directory), all from inside it. The login can rename to
# usr, or to an extension's name in it, what another account left
# group-writable: nothing is done unless usr/ and every directory above it
# are root's or the account's own identities' (_acct_walk_uids); a link at
# the name is kept as before; a file there that root or the account's own
# identities own is removed (_ACCT_RM_OWN_PL), another user's left; a
# directory there is never removed nor written into; and the link is made
# only where the name is then free (-T). Prints dev:ino of each entry left
# for another owner. $1 = the instance's .drush/usr, $2 = the account.
_ltd_drush_usr_links() {
  local _t _o _u
  _o=$(_acct_walk_uids "${2}") || return 0
  perl -e "${_ACCT_RM_OWN_PL}" -- h "${_o}" - 2> /dev/null || return 0
  for _t in registry_rebuild clean_missing_modules drupalgeddon drush_ecl \
    safe_cache_form_clear utf8mb4_convert backdrop; do
    [ ! -L "./${_t}" ] && [ -e "${1}/${_t}" ] || continue
    if [ -d "./${_t}" ]; then
      _u=$(stat -c %u -- "./${_t}" 2> /dev/null) || continue
      if [[ ",${_o}," != *",${_u},"* ]] && getent passwd "${_u}" > /dev/null 2>&1; then
        stat -c '%d:%i' -- "./${_t}"
      fi
      continue
    fi
    if [ -e "./${_t}" ]; then
      perl -e "${_ACCT_RM_OWN_PL}" -- h "${_o}" - "./${_t}" 2> /dev/null
    fi
    ln -s -T -- "${1}/${_t}" "./${_t}" 2> /dev/null
  done
}
# The release serial's stamp of an account's ~/.drush, written inside the
# real directory: the reset above and the alias re-copy are keyed on it. No
# CLI php.ini is kept there any more (PHP runs on its version's global ini
# and takes its temp paths from TMPDIR), so neither are the per-version
# stamps one was keyed on. The old stamps go through _ACCT_RM_OWN_PL: one
# another user owns stays. $1 = the instance user.
_ltd_drush_stamp_put() {
  local _o
  _o=$(_acct_walk_uids "${1}") || _o="0"
  perl -e "${_ACCT_RM_OWN_PL}" -- h "${_o}" - ./.ctrl.php* > /dev/null 2>&1
  _ltd_stamp_put ".ctrl.${_tRee}.${_xSrl}.pid" ""
  return 0
}
# Every entry below the current (pinned) directory older than a day removed
# as find -mindepth 1 -mtime +0 -execdir rm -rf removed it, through
# _ACCT_RM_OWN_PL (op a): only what root, the owner $1 (a login name) or the
# identities of its account own, never through a link, and nothing below a
# directory another user owns, which the login can rename in from what
# another account left group-writable.
_ltd_age_rm_here() {
  local _o _u
  _u=$(id -u -- "${1}" 2> /dev/null) || return 0
  _o=$(_acct_walk_uids "${1%%.*}") || _o=0
  _ltd_left_note "$(perl -e "${_ACCT_RM_OWN_PL}" -- a "${_o},${_u}" 0 2> /dev/null)" \
    "the age-out of ${1}'s temp files" "in place"
  return 0
}
# An account's own temp or dot directory, inside the real directory: handed
# to the account, aged out when asked (entries older than a day) and given
# its mode, only when _ltd_mine_here holds. $1 = owner:group, $2 = mode,
# $3 = YES to age it out.
_ltd_own_dir_here() {
  _ltd_mine_here "${1%%:*}" || return 1
  chown -h "${1}" . || return 1
  if [ "${3}" = "YES" ]; then
    touch .
    _ltd_age_rm_here "${1%%:*}"
  fi
  chmod "${2}" .
}
# Entries older than a day aged out of an account's own temp directory, from
# inside the real directory, and only when _ltd_mine_here holds. $1 = the
# account.
_ltd_age_out_here() {
  _ltd_mine_here "${1}" || return 1
  _ltd_age_rm_here "${1}"
}
# A dot directory root seeds in a home its account owns and can change while
# this runs: created, then handed over and given its mode only inside the
# real directory (never by a name the account can swap meanwhile).
# $1 = path, $2 = mode, $3 = owner:group.
_ltd_dot_dir() {
  [ -d "${1}" ] && return 0
  mkdir -p "${1}"
  _ltd_in_real_dir "${1}" _ltd_own_dir_here "${3}" "${2}" NO
}
_ltd_ctrl_info_owner() {
  # a regular file with one link only: a hard link the tenant made to a file
  # of someone else's is never handed over; find's test is only a first cut,
  # the handle is checked again when it is handed over, and only what root
  # or the account's identities own is (_SAT_REOWN_OWN_PL): another
  # account's file the login renamed in keeps its owner, counted
  local _o _ids
  _o=$(_acct_walk_uids "${_USER}") || return 0
  _ids=$(_ltd_num_ids "${_USER}.ftp:${_ctlGroup}") || return 0
  _ltd_left_note "$(env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 \
    -maxdepth 1 -name '*.info' -type f -links 1 -execdir perl \
    -e "${_SAT_REOWN_OWN_PL}" -- "=${_o}" "${_ids%%:*}" "${_ids#*:}" {} + \
    2> /dev/null)" "the control files hand-over" "in place"
}
# The control directory on the first pass of a serial, inside the real
# directory: the README put in place as a fresh 0644 file, the tree handed to
# the main login by a walk that changes a directory or a single-link regular
# file through its handle (_ltd_reown_here), never a hard link the main login
# put in the tree, old stamps swept and this serial's written exclusively.
_ltd_ctrl_init() (
  local _o _x _rc
  shopt -s dotglob nullglob
  _o=$(_acct_walk_uids "${_USER}") || exit 0
  # nothing is done in a control/ that is not root's or the account's own
  # up to /: the 0755 goes through the owner-checked handle, which refuses
  # (and names) such a place
  _x=$(perl -e "${_SAT_CHMOD_OWN_PL}" -- "${_o}" d 0755 . 2> /dev/null)
  _rc=$?
  _ltd_left_note "${_x}" "the control directory set-up" "in place"
  [ "${_rc}" = "0" ] || exit 0
  if [ -e "/var/xdrago/conf/control-readme.txt" ]; then
    ( umask 022
      cp -T --no-preserve=mode --remove-destination \
        /var/xdrago/conf/control-readme.txt ./README.txt ) &> /dev/null
  fi
  _ltd_tree_own_here "=${_o}" "${_USER}.ftp:${_ctlGroup}" \
    "the control directory hand-over" || exit 0
  _ltd_left_note "$(perl -e "${_ACCT_RM_OWN_PL}" -- h "${_o}" - ./.ctrl.* 2> /dev/null)" \
    "the removal of old control stamps" "in place"
  _ltd_stamp_put ".ctrl.${_tRee}.${_xSrl}.pid" "OK"
)
# An account still on the box-wide group shares it with every other
# account's .ftp login, and what its own login makes in control/ is group
# writable (sessions and uploads run with umask 002): its real static/ gets
# the sticky bit, so no other account can rename or replace control/ or
# anything else the account's identities and root put there, nothing in its
# real control/ stays writable by others or by a group that is not the
# account's own, and control/ with every folder in it is handed to group
# root: a file or folder the login makes there later takes that group from
# its set-group-ID parent, so no other account can write it in the minutes
# before the next pass. On an account with a group of its own (_ltd_own_gid)
# only write for others, or for a group that is not the account's, goes.
# $1 = the account.
_ltd_ctrl_shut() {
  local _o _g
  _o=$(_acct_walk_uids "${1}") || return 0
  _g=$(_ltd_own_gid "${1}")
  _ltd_in_real_dir "/data/disk/${1}/static" \
    perl -e "${_LTD_SHUT_OWN_PL}" -- t "${_o}" "${_g}" . 2> /dev/null
  _ltd_in_real_dir "/data/disk/${1}/static/control" \
    perl -e "${_LTD_SHUT_OWN_PL}" -- w "${_o}" "${_g}" . 2> /dev/null
  if [ "${_g}" = "-1" ]; then
    _ltd_in_real_dir "/data/disk/${1}/static/control" \
      env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 \
      \( \( -type d \( -perm -0002 -o -perm -0020 -o ! -gid 0 -o ! -perm -2000 \) \) \
      -o \( -type f \( -perm -0002 -o -perm -0020 \) \) \) \
      -execdir perl -e "${_LTD_SHUT_OWN_PL}" -- w "${_o}" "${_g}" {} + 2> /dev/null
  else
    _ltd_in_real_dir "/data/disk/${1}/static/control" \
      env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 \
      \( -type d -o -type f \) \( -perm -0002 -o -perm -0020 \) \
      -execdir perl -e "${_LTD_SHUT_OWN_PL}" -- w "${_o}" "${_g}" {} + 2> /dev/null
  fi
  return 0
}
# The uids of the account $1's identities (_acct_walk_uids) for its sites'
# PHP, which cannot read passwd: global-mode.inc honours a 503 gate in
# static/control only in a folder root or one of them owns and no one else
# can write, so a control/ another account's login made or moved into
# static/ holds none of the account's sites. Root's alone, in
# /data/conf/acct-uids/<oN> (the folder 0711, the file 0644), rewritten
# only when it differs; nothing for an account not in passwd.
_ltd_acct_uids_put() {
  local _o _d=/data/conf/acct-uids _f
  _o=$(_acct_walk_uids "${1}") || return 0
  _f="${_d}/${1}"
  [ "$(cat -- "${_f}" 2> /dev/null)" = "${_o}" ] && return 0
  mkdir -p "${_d}" && chown root:root "${_d}" && chmod 0711 "${_d}" || return 1
  rm -f -- "${_f}.tmp"
  if ( umask 022; printf '%s\n' "${_o}" > "${_f}.tmp" ) \
    && chown root:root "${_f}.tmp" && chmod 0644 "${_f}.tmp" \
    && mv -f -T -- "${_f}.tmp" "${_f}"; then
    return 0
  fi
  rm -f -- "${_f}.tmp"
  return 1
}
# The account $1's uid list for its sites (_ltd_acct_uids_put) and the gate
# files out of a control/ a gone login left (_ACCT_GONE_GATE_PL), before any
# walk of this pass hands that folder to the account.
_ltd_ctrl_gate_guard() {
  local _r
  id -u -- "${1}" > /dev/null 2>&1 || return 0
  [ -d "/data/disk/${1}/static" ] || return 0
  _ltd_acct_uids_put "${1}" \
    || echo "ALERT: could not write /data/conf/acct-uids/${1}"
  _r=$(_ltd_in_real_dir "/data/disk/${1}/static" perl -e "${_ACCT_GONE_GATE_PL}" 2> /dev/null)
  if [ -n "${_r}" ]; then
    echo "ALERT: /data/disk/${1}/static/control is owned by a number no user has: its 503 gate files are removed ($(printf '%s' "${_r}" | tr '\n' ' '))"
  fi
  return 0
}
_ltd_ctrl_gate_guard_all() {
  local _p
  for _p in /data/disk/*; do
    [ -d "${_p}" ] && [ ! -L "${_p}" ] || continue
    _ltd_ctrl_gate_guard "${_p##*/}"
  done
  return 0
}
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
# ./$1 in the current (pinned) directory removed as rm -rf removed it,
# through _ACCT_RM_OWN_PL: only what root or the account's own identities
# own, never through a link, and nothing below a directory another user
# owns. Prints dev:ino of each entry left because another user owns it.
_ltd_rm_own_here() {
  local _o
  [ -e "./${1}" ] || [ -L "./${1}" ] || return 0
  _o=$(_acct_walk_uids "${_USER}") || return 0
  perl -e "${_ACCT_RM_OWN_PL}" -- r "${_o}" - "./${1}" 2> /dev/null
  return 0
}
# Inside the real clients/: the retired client directories go, and each
# real client directory's backups/ (never through a client name that is a
# link), only what root or the account's own identities own: the account
# can rename into clients/ what another account left group-writable.
# Prints dev:ino of each entry left because another user owns it.
_ltd_clients_sweep() {
  local _c
  _ltd_rm_own_here admin
  _ltd_rm_own_here omega8ccgmailcom
  _ltd_rm_own_here nocomega8cc
  for _c in ./*; do
    [ -d "${_c}" ] && [ ! -L "${_c}" ] || continue
    _ltd_in_real_dir "${_c}" _ltd_rm_own_here backups
  done
  return 0
}
# The immutable flag set (+) or cleared (-) on a directory, or on a regular
# file with a single link, through a handle opened without following a link
# or blocking on a FIFO: a hard link, a link, a FIFO or anything else is
# refused (status 1). Args: + or -, then the names.
_ACCT_CHATTR_PL='use Fcntl; my ($op, @f) = @ARGV; my $rc = 0; for my $f (@f) { sysopen(my $h, $f, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or do { $rc = 1; next }; my @s = stat($h); if (@s && (-d _ || (-f _ && $s[3] == 1))) { my $b = pack("L", 0); if (ioctl($h, 0x80086601, $b)) { my $fl = unpack("L", $b); $fl = $op eq "+" ? ($fl | 0x10) : ($fl & ~0x10); ioctl($h, 0x40086602, pack("L", $fl)) or $rc = 1; } else { $rc = 1 } } else { $rc = 1 } close($h); } exit $rc'
# The real directory ./$2 of the current (pinned) one given (+) or cleared
# of (-) the immutable flag from inside itself ($1): a directory is never a
# hard link, and a name swapped for anything else is never entered.
_ltd_chattr_sub_here() {
  local _h
  _h="$(/bin/pwd -P)"
  ( cd -P -- "./${2}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_h}/${2}" ] \
    && chattr "${1}i" . ) &> /dev/null
  return 0
}
# Every entry of the current (pinned) directory given (+) or cleared of (-)
# the immutable flag ($1), as chattr ${1}i ./* gave it: each real directory
# from inside itself, the regular files through _ACCT_CHATTR_PL; a link or
# anything else is left alone.
_ltd_chattr_entries_here() {
  local _e _files=()
  for _e in ./*; do
    if [ -d "${_e}" ] && [ ! -L "${_e}" ]; then
      _ltd_chattr_sub_here "${1}" "${_e#./}"
    elif [ -f "${_e}" ] && [ ! -L "${_e}" ]; then
      _files+=( "${_e}" )
    fi
  done
  [ "${#_files[@]}" -eq 0 ] \
    || perl -e "${_ACCT_CHATTR_PL}" "${1}" "${_files[@]}" &> /dev/null
  return 0
}
# ~/.drush locked and unlocked inside the real directory. Locking takes the
# directory first, after which no name in it can change; unlocking clears
# the names while it still holds. No entry is locked or unlocked by its
# name: usr/ from inside itself, an ini through a handle (_ACCT_CHATTR_PL),
# so a link is never followed and a hard link put there never passes the
# flag to the file it names.
_ltd_drush_lock_here() {
  chattr +i . &> /dev/null
  [ -d ./usr ] && [ ! -L ./usr ] && _ltd_chattr_sub_here + usr
  return 0
}
_ltd_drush_unlock_here() {
  [ -d ./usr ] && [ ! -L ./usr ] && _ltd_chattr_sub_here - usr
  perl -e "${_ACCT_CHATTR_PL}" - ./*.ini &> /dev/null
  chattr -i . &> /dev/null
  return 0
}
# The same for a main login's platforms/ and its entries.
_ltd_lock_all_here() {
  chattr +i . &> /dev/null
  _ltd_chattr_entries_here +
  return 0
}
_ltd_unlock_all_here() {
  _ltd_chattr_entries_here -
  chattr -i . &> /dev/null
  return 0
}
# ~/.drush/cache of an instance dropped inside the real directory, only when
# it is the instance user's own. $1 = the instance user.
_ltd_drush_cache_drop() {
  _ltd_mine_here "${1}" && rm -rf -- ./cache
  return 0
}
# A migration marker moved from oN's log/ into its src/ (the current, pinned
# directory): read without following a link or blocking, written as a fresh
# file, removed from log/ only inside the real one. $1 = name.
_ltd_log_marker_to_src() {
  local _c
  [ -e "${_dscUsr}/log/${1}" ] || return 0
  _c="$(_ltd_read_in "${_dscUsr}/log" "${1}")"
  _ltd_stamp_put "${1}" "${_c}" && _ltd_rm_in "${_dscUsr}/log" "${1}"
}
# A name moved as it is (the same file, owner and mode) from the real
# directory $1 into the current (pinned) one: taken from inside $1 and put
# here through this shell's /proc cwd, which stays on this directory whatever
# is renamed meanwhile, so neither end is reached through a link an account
# put at a directory name. $2 = the name.
_ltd_take_here() {
  local _to="/proc/${BASHPID}/cwd"
  [ -d "${_to}/" ] || return 1
  _ltd_in_real_dir "${1}" mv -f -T -- "./${2}" "${_to}/${2}"
}
# A file of the current (pinned) directory edited by the sed script $2 as
# sed -i edited it, only when it is a regular file (through a link sed -i
# puts a copy of the target at the name, and it opens a FIFO put there and
# blocks): only a single-link regular file under 1 MiB is read, once,
# bounded and never through a link or from a FIFO, into a root-only copy; a
# changed result is put back as a fresh file with the owner, group and mode
# the file had (_ltd_put_ids_here), renamed over the name. $1 = name.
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
# The instance's aegir.sh, inside the real /data/disk/oN: a fresh file put as
# oN's own, 0700, through the handle that created it (_ltd_put_own_here),
# never chowned or chmoded by the name afterwards. $1 = content.
_ltd_aegir_sh_put() {
  printf '%s\n' "${1}" \
    | _ltd_put_own_here aegir.sh "${_USER}:${_usrGroup}" 0700 x
}
_crlGet="-L --max-redirs 3 -s --fail --retry 9 --retry-delay 9 -A iCab"
_wgetGet="--max-redirect=3 -q --tries=9 --wait=9 --user-agent='iCab'"
_aptAllow="--allow-unauthenticated"
_aptYesUnth="-y ${_aptAllow}"
_pthLog="/var/log/boa"

[ -e "/etc/boa/.pause_tasks_maint.cnf" ] && exit 0

# NB: no whole-script standby gate here, on purpose. The local-only
# reconciliation this script owns -- system users from clients/, per-user
# homes, FPM $user_socket includes, lshell membership -- must run on a
# replication standby exactly as anywhere (xmass relies on sub-users
# appearing on the target within minutes of clients/ landing, and a
# barracuda system pass on a standby needs its post-step). Only the two
# writers into replicated/rsynced state carry scoped standby gates below:
# the ghost-alias reaper and the drush alias-store rebuild.

if [ -x "/usr/bin/gpg2" ]; then
  _GPG=gpg2
else
  _GPG=gpg
fi

###-------------SYSTEM-----------------###

_os_detection_minimal() {
  _APT_UPDATE="apt-get update"
  # read at the top of the script already; again only when that read failed
  [ -n "${_OS_CODE}" ] \
    || _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
  _OS_LIST="excalibur daedalus chimaera beowulf buster bullseye bookworm trixie"
  for e in ${_OS_LIST}; do
    if [ "${e}" = "${_OS_CODE}" ]; then
      _APT_UPDATE="apt-get update --allow-releaseinfo-change"
    fi
  done
}
_os_detection_minimal

_apt_clean_update() {
  ${_APT_UPDATE} -qq 2>/dev/null
  _CALLER_SCRIPT="$(basename "${BASH_SOURCE[-1]}")"
  _CALLER_SCRIPT="${_CALLER_SCRIPT//[^a-zA-Z0-9._-]/_}"
  date +%s > "/run/_latest_apt_clean_update.${_CALLER_SCRIPT}.pid"
}

_if_hosted_sys() {
  if [ -e "/root/.host8.cnf" ] \
    || [[ "${_hName}" =~ ".aegir.cc"($) ]]; then
    _hostedSys=YES
  else
    _hostedSys=NO
  fi
}

_count_cpu() {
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

_netcat_check() {
  _isNetc="$(which netcat)"
  if [ ! -x "${_isNetc}" ] || [ -z "${_isNetc}" ]; then
    if [ ! -e "/etc/apt/apt.conf.d/00sandboxoff" ] \
      && [ -e "/etc/apt/apt.conf.d" ]; then
      echo "APT::Sandbox::User \"root\";" > /etc/apt/apt.conf.d/00sandboxoff
    fi
    _apt_clean_update
    apt-get install netcat-traditional ${_aptYesUnth} 2> /dev/null
    wait
  fi
}

# The mirror the websh fetch takes its file from, picked there and nowhere
# else: ffmirror asks every mirror name twice, seconds of a pass that is
# otherwise local work, and no other step of a pass reads the pick.
_find_fast_mirror_early() {
  _ffMirr=/opt/local/bin/ffmirror
  if [ -x "${_ffMirr}" ]; then
    _ffList="/var/backups/boa-mirrors-2026-07.txt"
    [ -d "/var/backups" ] || mkdir -p /var/backups
    if [ ! -e "${_ffList}" ]; then
      echo "files.boa.io"  > ${_ffList}
      echo "files.o8.io" >> ${_ffList}
      echo "files.host8.biz" >> ${_ffList}
      echo "files.aegir.biz" >> ${_ffList}
      echo "files.aoboshi.com" >> ${_ffList}
    fi
    if [ -e "${_ffList}" ]; then
      _BROKEN_FFMIRR_TEST=$(grep -E "ffmirror-ready|stuff" ${_ffMirr} 2>&1)
      if [[ "${_BROKEN_FFMIRR_TEST}" =~ "ffmirror-ready" ]] \
        || [[ "${_BROKEN_FFMIRR_TEST}" =~ "stuff" ]]; then
        _CHECK_MIRROR=$(bash ${_ffMirr} < ${_ffList} 2>&1)
        _CHECK_MIRROR=$(bash ${_ffMirr} < ${_ffList} 2>&1)
        _USE_MIR="${_CHECK_MIRROR}"
        ### Anything but a mirror name (an empty answer from an older probe,
        ### an error page) falls back as a broken probe does.
        [[ "${_USE_MIR}" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]+$ ]] || _USE_MIR="files.boa.io"
      else
        _USE_MIR="files.boa.io"
      fi
    else
      _USE_MIR="files.boa.io"
    fi
  else
    _USE_MIR="files.boa.io"
  fi
  # A mirror box (it holds a published tree's stamp) takes its files from
  # files.aegir.cc, the one mirror name with no cache in front of it, when
  # that name is not this box itself and serves that stamp; any other box,
  # or a mirror box where it does not, keeps the pick above.
  _mirStp=""
  for _mirStp in /var/www/static/versions/*/boa/.update.txt; do
    [[ -s "${_mirStp}" ]] && break
    _mirStp=""
  done
  if [[ -n "${_mirStp}" ]]; then
    _mirIp="$(getent ahostsv4 files.aegir.cc 2> /dev/null | awk '{ print $1; exit }')"
    if [[ -n "${_mirIp}" ]] \
      && ! ip -o addr show 2> /dev/null | grep -qF " ${_mirIp}/" \
      && curl -s --fail --max-time 10 -A iCab \
        "https://files.aegir.cc/${_mirStp#/var/www/static/}" 2> /dev/null \
        | head -c 64 | grep -q '^[^<]'; then
      _USE_MIR="files.aegir.cc"
    fi
  fi
  _urlDev="https://${_USE_MIR}/dev"
  _urlHmr="https://${_USE_MIR}/versions/${_tRee}/boa/aegir"
}

#
# Signed downloads: is $2, fetched from the URL $1, the signed copy? The
# check is the one BOA.sh.txt keeps at /root/.boa-sign (_bsig_url in
# boasig.inc; _BOA_SIGN_CHECK in /root/.barracuda.cnf, REPORT by default:
# check and log only). 1: refused, and the file is removed.
_boa_sign_dl() {
  [ -s "${2}" ] && [ -s "/root/.boa-sign/boasig.inc" ] || return 0
  # shellcheck disable=SC1091
  ( source /root/.boa-sign/boasig.inc || exit 0
    declare -F _bsig_url > /dev/null || exit 0
    _bsig_url "${1}" "${2}" ) && return 0
  rm -f "${2}"
  echo "OOPS: ${1%%\?*} is not the signed copy; not used (/var/log/boa/boasign.log)"
  return 1
}

###----------------------------###
##    Manage ltd shell users    ##
###----------------------------###
#
# Remove dangerous stuff from the string.
_sanitize_string() {
  echo "$1" | sed 's/[\\\/\^\?\>\`\#\"\{\(\&\|\*]//g; s/\(['"'"'\]\)//g'
}
#
# Add allow-snail group if not exists.
_add_allow_snail_if_not_exists() {
  _SNAIL_EXISTS=$(getent group allow-snail 2>&1)
  if [[ ! "${_SNAIL_EXISTS}" =~ "allow-snail" ]]; then
    addgroup --system allow-snail &> /dev/null
  fi
}
#
# Add ltd-shell group if not exists.
_add_ltd_group_if_not_exists() {
  _LTD_EXISTS=$(getent group ltd-shell 2>&1)
  if [[ ! "${_LTD_EXISTS}" =~ "ltd-shell" ]]; then
    addgroup --system ltd-shell &> /dev/null
  fi
}
#
# No identity keeps a CLI php.ini in its .drush any more -- not a shell
# account, an instance or the master: every php runs on its version's global
# ini, which sets no temp path, and follows the ~/.tmp in the TMPDIR websh
# sets. A copy an earlier release left is removed once, inside the real
# directory (never through a link at either name), the directory's +i put
# back as it was, and the removal logged. A web user keeps a placeholder
# instead: the Octopus and ltd worker of earlier releases read a web user
# without a php.ini as broken and make it anew, home included, while a file
# that names no PHP version is nothing for them to act on. Its full copy is
# replaced by the placeholder, a missing one created, and so is a link the
# web user put there (their Octopus copies the FPM ini through that name as
# root), each change logged.
_DRUSH_INI_PLACEHOLDER="; no per-account php.ini: the CLI runs on the global ini (kept for older releases)"
_drush_ini_retire_here() {
  # $1 = the directory as named, for the log; $2 = web for a web user's
  local _imm=NO _what="" _cur=""
  if [ "${2}" = "web" ]; then
    if [ -L ./php.ini ]; then
      :
    elif [ -f ./php.ini ]; then
      _cur=$(timeout 10 dd if=./php.ini iflag=nofollow,nonblock,fullblock bs=4096 count=1 status=none 2> /dev/null)
      [ "${_cur}" = "${_DRUSH_INI_PLACEHOLDER}" ] && return 0
    elif [ -e ./php.ini ]; then
      return 0
    fi
  else
    [ -f ./php.ini ] && [ ! -L ./php.ini ] || return 0
  fi
  if lsattr -d . 2> /dev/null | cut -d' ' -f1 | grep -q "i"; then
    _imm=YES
    chattr -i . 2> /dev/null
  fi
  # through a handle, never on the file a hard link at the name shares
  [ -f ./php.ini ] && [ ! -L ./php.ini ] \
    && perl -e "${_ACCT_CHATTR_PL}" - ./php.ini 2> /dev/null
  rm -f -- ./php.ini 2> /dev/null
  if [ -e ./php.ini ] || [ -L ./php.ini ]; then
    :
  elif [ "${2}" = "web" ]; then
    # created exclusively and read-only: a name put there since is never
    # followed, and nothing after this touches it by name
    if ( umask 0333
      printf '%s\n' "${_DRUSH_INI_PLACEHOLDER}" | dd of=./php.ini conv=excl status=none ) 2> /dev/null; then
      _what="set to the web user placeholder"
    fi
  else
    _what="removed (the CLI runs on the global ini)"
  fi
  if [ -n "${_what}" ]; then
    mkdir -p /var/log/boa 2> /dev/null
    echo "$(date 2>&1) NOTE: ${1}/php.ini ${_what}" >> /var/log/boa/drush-ini.incident.log
  fi
  [ "${_imm}" = "YES" ] && chattr +i . 2> /dev/null
  return 0
}
# The command-line php.ini of every installed version pins no temp path, so
# PHP follows the TMPDIR websh sets, the calling identity's own ~/.tmp. The
# phpNN-cli.ini templates carry that; this makes the live copies follow as
# soon as this worker runs, ahead of the barracuda pass that rewrites them
# from those templates. Root's own files, edited in place, silent once done,
# each change logged; never while a barracuda run is rewriting them (one
# started after this pass did): the next pass unpins what it left.
_cli_ini_temp_unpin() {
  local _g
  [ -e /run/boa_run.pid ] && return 0
  for _g in /opt/php[0-9][0-9]/lib/php.ini; do
    [ -f "${_g}" ] && [ ! -L "${_g}" ] || continue
    grep -qE '^(sys_temp_dir|upload_tmp_dir|session\.save_path)[[:space:]]*=' "${_g}" 2> /dev/null || continue
    if sed -i -e 's/^sys_temp_dir[[:space:]]*=/;&/' -e 's/^upload_tmp_dir[[:space:]]*=/;&/' \
      -e 's/^session\.save_path[[:space:]]*=/;&/' "${_g}" 2> /dev/null; then
      mkdir -p /var/log/boa 2> /dev/null
      echo "$(date 2>&1) NOTE: ${_g}: temp paths no longer pinned (PHP follows TMPDIR)" \
        >> /var/log/boa/drush-ini.incident.log
    fi
  done
}
# every identity's .drush on the box, once per pass; silent once done. An
# instance's is one in a /data/disk/<name> its own user owns, whatever the
# name.
_drush_ini_retire_sweep() {
  local _d _p _u
  for _d in /home/*/.drush /data/disk/*/.drush /var/aegir/.drush; do
    [ -d "${_d}" ] && [ ! -L "${_d}" ] || continue
    _p="${_d%/.drush}"
    _u="${_p##*/}"
    case "${_d}" in
      /home/*.web/.drush)
        _ltd_in_real_dir "${_d}" _drush_ini_retire_here "${_d}" web
        continue
        ;;
      /data/disk/*)
        getent passwd "${_u}" > /dev/null 2>&1 \
          && [ "$(stat -c %U "${_p}" 2> /dev/null)" = "${_u}" ] || continue
        ;;
    esac
    [ -f "${_d}/php.ini" ] || continue
    _ltd_in_real_dir "${_d}" _drush_ini_retire_here "${_d}"
  done
}

# Enable chattr.
_enable_chattr() {
  _isTest="$1"
  _isTest=${_isTest//[^a-z0-9]/}
  if [ ! -z "${_isTest}" ] && [ -d "/home/$1/" ]; then
    # Group owning this account's tree, derived from the user this call
    # handles -- never the script-scope default, which is box-wide.
    local _accGrp _hdRefused=NO _ltdLeft
    _accGrp=$(_acct_group "$1")
    _U_HD="/home/$1/.drush"
    _U_TP="/home/$1/.tmp"
    # A link at ~/.drush always takes the strip branch: the marker test would
    # otherwise read through it into whatever directory it points at.
    if [ -L "${_U_HD}" ] || [ ! -e "${_U_HD}/.ctrl.${_tRee}.${_xSrl}.pid" ]; then
      # Strip planted links BEFORE the deletes below act on these paths: a
      # tenant who swapped ~/.drush for a symlink would otherwise have root
      # rm -rf through it.
      _desymlink_planted "${_U_TP}" "${_U_HD}"
      _if_hosted_sys
      # The account owns both names and can swap them while this runs: every
      # remove and write inside them happens in the real directory
      # (_ltd_in_real_dir), never by a path through a link put there since.
      mkdir -p ${_U_HD}
      # a refused reset writes no stamp, so the next pass tries it again
      _ltd_in_real_dir "${_U_HD}" _ltd_drush_strip "${_hostedSys}" \
        "$1:${_accGrp}" "${_USER}" || _hdRefused=YES
      # the main login's ~/.drush held its Drush 9+ yml store: the record of
      # its last finished rebuild goes with it, and once per release serial
      # its try record too, so the release's reset is repaired on the next
      # pass while a reset the tenant forces later (a stamp it removed) stays
      # held to one rebuild an hour
      case "$1" in
        *.ftp)
          [ -d /var/backups/ltd/.stores ] || mkdir -p /var/backups/ltd/.stores
          chmod 0700 /var/backups/ltd/.stores
          rm -f "/var/backups/ltd/.stores/${1%.ftp}.ftp.md5"
          if [ "$(cat "/var/backups/ltd/.stores/${1%.ftp}.ftp.srl" 2>/dev/null)" != "${_xSrl}" ]; then
            rm -f "/var/backups/ltd/.stores/${1%.ftp}.ftp.try"
            echo "${_xSrl}" > "/var/backups/ltd/.stores/${1%.ftp}.ftp.srl"
          fi
          ;;
      esac
      mkdir -p ${_U_TP}
      # aged out (-execdir: rm never resolves a path through a name),
      # handed over and given its mode inside the real directory, and only
      # when it is the account's own: a root-owned directory of the home
      # renamed onto the name is left alone
      _ltd_in_real_dir "${_U_TP}" _ltd_own_dir_here "$1:${_accGrp}" 02755 YES
      # ~/.drush was handed over and given its mode by the reset above
      if [ "${_hdRefused}" = "NO" ]; then
        _ltdLeft=$(_ltd_in_real_dir "${_U_HD}" _ltd_in_real_dir ./usr \
          _ltd_drush_usr_links "${_dscUsr}/.drush/usr" "${_USER}")
        _ltdLeft=$(printf '%s\n' "${_ltdLeft}" | grep -E '^[0-9]+:[0-9]+$' | sort -u | grep -c .)
        if [ "${_ltdLeft}" -gt 0 ]; then
          echo "NOTE: ${_USER}: the Drush extension links left ${_ltdLeft} entries owned by another user in place in ${_U_HD}/usr"
        fi
      fi
    fi

    # the stamp the reset above is keyed on, once per release serial
    if [ "${_hdRefused}" = "NO" ] \
      && [ ! -e "${_U_HD}/.ctrl.${_tRee}.${_xSrl}.pid" ]; then
      mkdir -p ${_U_HD}
      _ltd_in_real_dir "${_U_HD}" _ltd_drush_stamp_put "${_USER}"
    fi

    _UQ="$1"
    chage -M 99999 ${_UQ} &> /dev/null
    _UPDATE_GEMS=NO
    ###
    ### Cleanup of no longer used/allowed Ruby Gems and NPM access leftovers
    ###
    # inside the real home and /opt/user dirs, and only what root, the login
    # or its account's identities own, nothing below a directory another
    # user owns (_ltd_rm_own_here): the login can rename another account's
    # tree to any of these names, and any account can make the login's name
    # in the sticky /opt/user/gems and /opt/user/npm first
    _ltdRmOwn=$(_acct_walk_uids "${_UQ%%.*}") || _ltdRmOwn=0
    _ltdRmOwn="${_ltdRmOwn},$(id -u -- "${_UQ}" 2> /dev/null || echo 0)"
    _ltdRmG=()
    [ -e "/home/${_UQ}/.rvm" ] && _ltdRmG+=('.rvm*')
    [ -e "/home/${_UQ}/.gem" ] && _ltdRmG+=('.gem*')
    [ -e "/home/${_UQ}/.npm" ] && _ltdRmG+=('.npm*')
    [ -e "/home/${_UQ}/.mkshrc" ] && _ltdRmG+=('.mkshrc')
    [ "${#_ltdRmG[@]}" -gt 0 ] && _ltd_in_real_dir "/home/${_UQ}" \
      _ltd_rm_glob_own_here "${_ltdRmOwn}" "${_ltdRmG[@]}"
    if [ "${_UQ}" = "${_USER}.ftp" ]; then
      [ ! -d "/home/${_UQ}/.composer" ] && su -s /bin/bash - ${_UQ} -c "mkdir ~/.composer"
    elif [[ "${_UQ}" == "${_USER}".*"${_LTD_PLATFORM_SUFFIX}" ]]; then
      # The platform developer login runs Composer too, and its home is
      # immutable between passes: its Composer home and cache are made here,
      # as the login, while the pass holds the home open.
      if [ ! -d "/home/${_UQ}/.composer" ] || [ ! -d "/home/${_UQ}/.cache/composer" ]; then
        su -s /bin/bash - ${_UQ} -c "mkdir -p ~/.composer ~/.cache/composer" &> /dev/null
      fi
    else
      [ -d "/home/${_UQ}/.composer" ] && _ltd_in_real_dir "/home/${_UQ}" \
        _ltd_rm_glob_own_here "${_ltdRmOwn}" .composer
    fi
    ###
    ### Check if Ruby Gems and NPM access should be added or removed
    ###
    if [ "${_ltdCtrlOwn}" = "NO" ]; then
      # the logins' gems and npm stay as they are (_acct_ctrl_own)
      :
    elif [ -f "${_dscUsr}/static/control/compass.info" ]; then
      ###
      ### Check if Ruby Gems access needs an update
      ###
      if [ ! -e "/opt/user/gems/${_UQ}/gems/oily_png-1.1.1" ] \
        || [ ! -e "${_dscUsr}/log/.gems.build.rb.${_UQ}.${_xSrl}.txt" ]; then
        _UPDATE_GEMS=YES
      fi
      if [ "${_UQ}" = "${_USER}.ftp" ] \
        && [ ! -e "/opt/user/npm/${_UQ}/.npm-packages/bin" ] \
        && [ -e "/root/.allow.node.lshell.cnf" ]; then
        _UPDATE_GEMS=YES
      fi
    else
      ###
      ### Remove no longer used Ruby Gems and NPM access
      ###
      [ -e "/home/${_UQ}/.npm" ] && _ltd_in_real_dir "/home/${_UQ}" \
        _ltd_rm_glob_own_here "${_ltdRmOwn}" '.npm*'
      [ -e "/opt/user/gems/${_UQ}" ] && _ltd_in_real_dir /opt/user/gems \
        _ltd_rm_glob_own_here "${_ltdRmOwn}" "${_UQ}"
      [ -e "/opt/user/npm/${_UQ}" ] && _ltd_in_real_dir /opt/user/npm \
        _ltd_rm_glob_own_here "${_ltdRmOwn}" "${_UQ}"
      _ltd_rm_in "${_dscUsr}/log" '.gems.build*'
      _ltd_rm_in "${_dscUsr}/log" '.npm.build*'
    fi
    if [ "${_UPDATE_GEMS}" = "YES" ]; then
      ###
      ### Ruby Gems are allowed for both main and client SSH accounts
      ###
      [ ! -d "/opt/user/gems/${_UQ}" ] && mkdir -p /opt/user/gems/${_UQ}
      chmod 1777 /opt/user/gems
      # any account can make a name in the sticky gems/ first, and the login
      # owns its entry and every name in it: the tree is handed over from
      # inside the real directory, never a hard link planted in it
      _ltd_in_real_dir "/opt/user/gems/${_UQ}" _ltd_tree_own_here \
        "${_ltdRmOwn}" "${_UQ}:${_accGrp}" "the gems tree hand-over"
      chown root:root /opt/user/gems
      if [ -d "/opt/user/gems/${_UQ}" ] \
        && [ -e "/usr/local/lib/ruby/gems/3.3.0/gems/oily_png-1.1.1" ] \
        && [ ! -e "/opt/user/gems/${_UQ}/gems/oily_png-1.1.1" ]; then
        # the account can rename its own entry in the sticky gems/, and any
        # directory in it while the copy runs: the trees are copied into the
        # real directory only, by the login itself, so the copy never writes
        # as root through a name the login swapped for a link
        _ltd_in_real_dir "/opt/user/gems/${_UQ}" \
          _ltd_as_owner_here "${_UQ}:${_accGrp}" cp -a \
          /usr/local/lib/ruby/gems/3.3.0/gems \
          /usr/local/lib/ruby/gems/3.3.0/specifications \
          /usr/local/lib/ruby/gems/3.3.0/extensions \
          /usr/local/lib/ruby/gems/3.3.0/doc ./
        _ltd_in_real_dir "/opt/user/gems/${_UQ}" _ltd_tree_own_here \
          "${_ltdRmOwn}" "${_UQ}:${_accGrp}" "the gems tree hand-over"
        _ltd_rm_in "${_dscUsr}/log" '.gems.build*'
        _ltd_put_in "${_dscUsr}/log" ".gems.build.rb.${_UQ}.${_xSrl}.txt" ""
      fi
      ###
      ### Check if NPM support is allowed and if needs an update
      ### NOTE: It will be restricted to the main SSH account only
      ###
      if [ -e "/root/.allow.node.lshell.cnf" ] \
        && [ "${_UQ}" = "${_USER}.ftp" ] \
        && [ -x "/usr/bin/node" ] \
        && [ -e "/home/${_UQ}/static/control" ]; then
        if [ ! -e "/opt/user/npm/${_UQ}/.npm-packages/bin" ] \
          || [ ! -e "${_dscUsr}/log/.npm.build.${_UQ}.${_xSrl}.txt" ]; then
          [ ! -d "/opt/user/npm" ] && mkdir -p /opt/user/npm
          chown root:root /opt/user/npm
          chmod 1777 /opt/user/npm
          [ ! -d "/opt/user/npm/${_UQ}" ] && mkdir -p /opt/user/npm/${_UQ}
          [ ! -e "/home/${_UQ}/.npmrc" ] && su -s /bin/bash - ${_UQ} -c "echo 'prefix = /opt/user/npm/${_UQ}/.npm-packages' > ~/.npmrc"
          # chattr opens the referent: refuse a link the tenant planted at this
          # name, or root sets +i on whatever it points at. Set through a
          # handle inside the real home, and only on a single-link regular
          # file: a hard link put at the name would freeze the file it names.
          [ -e "/home/${_UQ}/.npmrc" ] && [ ! -L "/home/${_UQ}/.npmrc" ] \
            && _ltd_in_real_dir "/home/${_UQ}" \
              perl -e "${_ACCT_CHATTR_PL}" + ./.npmrc
          # the login owns its npm tree and every name in it: each level is
          # made inside the real directory above it, never through a link
          _ltd_in_real_dir "/opt/user/npm/${_UQ}" mkdir -p ./.bundle \
            ./.composer ./.config ./.npm ./.npm-packages ./.sass-cache
          _ltd_in_real_dir "/opt/user/npm/${_UQ}" \
            _ltd_in_real_dir ./.npm-packages mkdir -p ./bin ./lib
          _ltd_in_real_dir "/opt/user/npm/${_UQ}" \
            _ltd_in_real_dir ./.npm-packages \
            _ltd_in_real_dir ./lib mkdir -p ./node_modules
          # handed over from inside the real directory, never a hard link
          # planted in the tree
          _ltd_in_real_dir "/opt/user/npm/${_UQ}" _ltd_tree_own_here \
            "${_ltdRmOwn}" "${_UQ}:${_accGrp}" "the npm tree hand-over"
          _ltd_rm_in "${_dscUsr}/log" '.npm.build*'
          _ltd_put_in "${_dscUsr}/log" ".npm.build.${_UQ}.${_xSrl}.txt" ""
        fi
      else
        [ -e "/home/${_UQ}/.npm" ] && _ltd_in_real_dir "/home/${_UQ}" \
          _ltd_rm_glob_own_here "${_ltdRmOwn}" '.npm*'
        [ -e "/opt/user/npm/${_UQ}" ] && _ltd_in_real_dir /opt/user/npm \
          _ltd_rm_glob_own_here "${_ltdRmOwn}" "${_UQ}"
        _ltd_rm_in "${_dscUsr}/log" '.npm.build*'
      fi
    fi
    rm -f /home/${_UQ}/{.profile,.bash_logout,.bash_profile,.bashrc,.z_login,.zshrc}
    chage -M 90 ${_UQ} &> /dev/null

    if [ "$1" != "${_USER}.ftp" ]; then
      if [ -d "/home/$1/" ]; then
        chattr +i /home/$1/
      fi
    else
      # A *.ftp home is never made immutable, so every name below is tenant
      # replaceable. chattr refuses a link named by its bare path but follows
      # one behind a trailing slash, so no target here carries one; the tests
      # take the bare path too -- [ -L "x/" ] resolves the link, always false.
      _ltd_in_real_dir "/home/$1/platforms" _ltd_lock_all_here
    fi
    _ltd_in_real_dir "/home/$1/.drush" _ltd_drush_lock_here
    # from inside the real directory, never by the name: in a home that is
    # not immutable the name can be swapped after the test, and a hard link
    # put there would pass the flag to the file it names
    if [ -d "/home/$1/.bee/" ] && [ ! -L "/home/$1/.bee" ]; then
      _ltd_in_real_dir "/home/$1/.bee" chattr +i .
    fi
    if [ -d "/home/$1/.bazaar/" ] && [ ! -L "/home/$1/.bazaar" ]; then
      _ltd_in_real_dir "/home/$1/.bazaar" chattr +i .
    fi
  fi
}
#
# Park a home with no identity.
# A home parked under /var/backups/zombie/deleted has no identity any more:
# its numbers are free for (or already given to) another account, so the
# parked copy keeps none of them: shut to everyone else, and each directory
# and single-link entry handed to root. An entry with more links may share
# its inode with a living name outside; it goes too once its numbers name
# nothing. -execdir: each name is changed inside the directory find entered
# without following a link, so a process still inside cannot swap a
# directory between for a link; it wants an absolute PATH.
_ltd_park_to_root() {
  [ -d "${1}" ] && [ ! -L "${1}" ] || return 0
  chattr -i "${1}" &> /dev/null
  chown -h root:root "${1}" &> /dev/null
  chmod 0700 "${1}" &> /dev/null
  env PATH=/usr/local/bin:/usr/bin:/bin find -P "${1}" -xdev \( -type d -o -links 1 \) -execdir chown -h root:root {} + &> /dev/null
  env PATH=/usr/local/bin:/usr/bin:/bin find -P "${1}" -xdev -nouser -execdir chown -h root {} + &> /dev/null
  env PATH=/usr/local/bin:/usr/bin:/bin find -P "${1}" -xdev -nogroup -execdir chgrp -h root {} + &> /dev/null
}
#
# Disable chattr.
_disable_chattr() {
  _isTest="$1"
  _isTest=${_isTest//[^a-z0-9]/}
  if [ ! -z "${_isTest}" ] && [ -d "/home/$1/" ]; then
    if [ "$1" != "${_USER}.ftp" ]; then
      if [ -d "/home/$1/" ]; then
        chattr -i /home/$1/
      fi
    else
      # Mirrors the guards in _enable_chattr: same plantable names, same
      # dereference, inverse primitive (clearing +i on a root-protected path).
      _ltd_in_real_dir "/home/$1/platforms" _ltd_unlock_all_here
    fi
    _ltd_in_real_dir "/home/$1/.drush" _ltd_drush_unlock_here
    if [ -d "/home/$1/.bee/" ] && [ ! -L "/home/$1/.bee" ]; then
      _ltd_in_real_dir "/home/$1/.bee" chattr -i .
    fi
    if [ -d "/home/$1/.bazaar/" ] && [ ! -L "/home/$1/.bazaar" ]; then
      _ltd_in_real_dir "/home/$1/.bazaar" chattr -i .
    fi
  fi
}
#
# Platform-level developer account (2026-09-07 ruling). One extra account per
# client named in _LTD_PLATFORM_CLIENTS (root-owned /root/.<oN>.octopus.cnf,
# never a tenant file), granted only the platforms where EVERY site is that
# client's. It is an ordinary sub-account in every other respect (creation,
# password store, groups, reaper tokens) whose lshell path also carries the
# qualifying app roots, with the drush and composer commands re-added in its
# own section (lshell applies [<user>] last, after the group's minus-lists),
# and a root-placed ~/platforms farm so SFTP sees the same tree. The site-local
# Drush of a locked Drupal 8+ platform runs in a timed window that is a real
# unlock (provision-dunlock on every granted composer platform, provision-dlock
# at expiry on those that were locked; see _ltd_platform_window below), opened
# when the account touches ~/.tmp/drush-window.request and closed by this
# worker once root's own clock says the minutes are up. Every pass also writes
# what the account reaches and why each refused platform is refused, which
# checkmyperms prints: to the account without another client's site names,
# to the main login with them.
_LTD_PLATFORM_SUFFIX="-dev"
_LTD_PLATFORM_WINDOW_MIN=60
_LTD_PLATFORM_TOOLS="'composer', 'dr', 'drush', 'drush10', 'drush11', 'drush8', 'vdrush', 'vendor/bin/dr', 'vendor/drush/drush/drush.php'"
# The self-check the account keeps with or without a granted platform: a
# developer whose every platform was refused is the one who needs it most.
# On `allowed` only: it runs builtins alone, so lshell's noexec layer stays on.
_LTD_PLATFORM_SELF="'checkmyperms'"
# What checkmyperms prints: one root-written file per login, owned by that
# login and readable by it alone, replaced by rename inside this root-only
# directory, so no tenant ever controls a path root writes to.
_LTD_STATUS_DIR="/var/backups/ltd/status"
_LTD_PLATFORM_ACCT=NO
_LTD_REFUSED_FILE=""
#
# The docroot of a platform dir: index.php at the root or one level down.
_ltd_platform_docroot() {
  local _plat="${1%/}"
  local _sub=""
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
# The app root for a site dir (<docroot>/sites/<uri>): the docroot's parent
# when the docroot is the web/docroot/html child of a composer root, where
# vendor/ lives; the docroot itself otherwise.
_ltd_platform_approot() {
  local _site="${1%/}"
  local _doc=""
  local _up=""
  _doc=$(dirname "$(dirname "${_site}")")
  _up=$(dirname "${_doc}")
  case "$(basename "${_doc}")" in
    web|docroot|html)
      if [ -f "${_up}/composer.json" ] || [ -d "${_up}/vendor" ]; then
        _doc="${_up}"
      fi ;;
  esac
  printf '%s\n' "${_doc}"
}
#
# Fail-closed single-client test. Every site directory ON THE PLATFORM must
# resolve into the granted client's own farm: admin-owned sites appear in no
# farm at all, so "absent from the farm" means "someone I cannot see", never
# "not there". Prints the refusing directory (or reason) and fails; prints
# nothing and succeeds when the platform qualifies. Drupal and Backdrop only.
_ltd_platform_refuser() {
  local _root="${1}"
  local _client="${2}"
  local _doc=""
  local _site=""
  local _real=""
  local _lnk=""
  local _hit=""
  _doc=$(_ltd_platform_docroot "${_root}") || { printf '%s\n' "no docroot"; return 1; }
  if [ ! -d "${_doc}/sites" ]; then
    printf '%s\n' "no sites directory"
    return 1
  fi
  if [ ! -d "${_doc}/core" ] && [ ! -f "${_doc}/includes/bootstrap.inc" ]; then
    printf '%s\n' "not a Drupal or Backdrop platform"
    return 1
  fi
  for _site in "${_doc}"/sites/*/; do
    _site="${_site%/}"
    [ -f "${_site}/settings.php" ] || continue
    case "$(basename "${_site}")" in
      all|default) continue ;;
    esac
    _real=$(_path_real "${_site}" 2> /dev/null) || { printf '%s\n' "${_site}"; return 1; }
    _hit=""
    for _lnk in "${_client}"/*; do
      [ -L "${_lnk}" ] || continue
      if [ "$(_path_real "${_lnk}" 2> /dev/null)" = "${_real}" ]; then
        _hit="yes"
        break
      fi
    done
    if [ -z "${_hit}" ]; then
      printf '%s\n' "${_site}"
      return 1
    fi
  done
  return 0
}
#
# One refusal for the status writer: kind|root|detail, appended to the file
# the caller named (the roots above run in a command substitution, so a
# variable could not carry them back).
_ltd_refused_note() {
  [ -n "${_LTD_REFUSED_FILE}" ] || return 0
  printf '%s|%s|%s\n' "${1}" "${2}" "${3}" >> "${_LTD_REFUSED_FILE}"
}
_ltd_bytes_printable() {
  local LC_ALL=C
  printf '%s' "${1//[^[:print:]]/?}"
}
#
# The qualifying app roots of a client, one per line: every platform that
# carries one of the client's sites, kept only when the whole platform is the
# client's. A refused platform is reported once a day, with the directory
# that refused it, and simply not granted.
_ltd_platform_roots() {
  local _client="${1}"
  local _acct="${2}"
  local _lnk=""
  local _tgt=""
  local _root=""
  local _seen=""
  local _why=""
  for _lnk in "${_client}"/*; do
    [ -L "${_lnk}" ] || continue
    _tgt=$(_path_real "${_lnk}" 2> /dev/null)
    [ -n "${_tgt}" ] && [ -d "${_tgt}" ] || continue
    _root=$(_ltd_platform_approot "${_tgt}")
    # lands inside single quotes in the root-written config: same class as
    # _PATH_DOM, and a path the class mutates is not granted at all -- but
    # never silently: the operator page promises every platform missing from
    # ~/platforms a named reason
    if [ "${_root}" != "${_root//[^a-zA-Z0-9._\/-]/}" ]; then
      _root=$(_ltd_bytes_printable "${_root}")
      case " ${_seen} " in
        *" ${_root} "*) continue ;;
      esac
      _seen="${_seen} ${_root}"
      _ltd_notice "platform-badpath-${_acct}-$(basename "${_root}")" \
        "platform ${_root} refused for ${_acct}" \
        "its path has characters outside a-z A-Z 0-9 . _ / -" >&2
      _ltd_refused_note charset "${_root}" ""
      continue
    fi
    [ -n "${_root}" ] && [ -d "${_root}" ] || continue
    case " ${_seen} " in
      *" ${_root} "*) continue ;;
    esac
    _seen="${_seen} ${_root}"
    _why=$(_ltd_platform_refuser "${_root}" "${_client}")
    if [ -n "${_why}" ]; then
      # stdout of this function IS the grant list (command substitution in
      # the caller); the notice echoes, so it goes to stderr or the refused
      # root's own words would land in the path. The refuser names either the
      # site directory that is not the client's or one of its fixed reasons;
      # only the first is a single-client refusal.
      case "${_why}" in
        /*)
          _ltd_notice "platform-refused-${_acct}-$(basename "${_root}")" \
            "platform ${_root} refused for ${_acct}" \
            "not single-client: ${_why}" >&2
          _ltd_refused_note site "${_root}" "${_why}"
          ;;
        *)
          _ltd_notice "platform-refused-${_acct}-$(basename "${_root}")" \
            "platform ${_root} refused for ${_acct}" \
            "${_why}" >&2
          _ltd_refused_note structure "${_root}" "${_why}"
          ;;
      esac
      continue
    fi
    printf '%s\n' "${_root}"
  done
}
#
# The Drush window. A locked platform and a running site-local Drush exclude
# each other by construction (the lock's psr/log v1 overlay and console
# de-typing exist for Aegir's Drush 8; every modern Drush is typed against
# psr/log v3 and fatals at class load under PHP 8), so the window is a real
# unlock: provision's own provision-dunlock on each granted composer platform,
# run as the instance user, and provision-dlock at expiry. The request is a
# marker the account touches inside its own ~/.tmp (the home is immutable);
# root consumes it and keeps the clock in its own state file, because a
# tenant-owned mtime is not a clock. A platform an operator had already
# unlocked is recorded as such and left unlocked at expiry. Caveats, all
# documented: Aegir's Drush 8 cannot drive that platform's sites while it is
# unlocked, a site Verify re-locks it (the next pass unlocks again while the
# window is open), and provision's comments warn that a container compiled in
# the unlocked state may carry Drush's logger into what the web serves locked.
_ltd_platform_alias() {
  local _root="${1}"
  local _doc=""
  local _f=""
  local _a=""
  _doc=$(_ltd_platform_docroot "${_root}") || return 1
  # The alias keeps the path the platform was registered with: the docroot,
  # or for a Composer build possibly its app root. Either names this tree.
  # oN owns its ~/.drush: each alias is read as _ltd_read_in reads it (never
  # through a link, never blocking on a FIFO put at the name), the first
  # match in the glob's order winning as before.
  for _a in "/data/disk/${_USER}/.drush/"platform_*.alias.drushrc.php; do
    [ -f "${_a}" ] && [ ! -L "${_a}" ] || continue
    if _ltd_read_in "/data/disk/${_USER}/.drush" "${_a##*/}" \
      | grep -qF -e "'root' => '${_doc}'" -e "'root' => '${_root}'"; then
      _f="${_a}"
      break
    fi
  done
  [ -n "${_f}" ] || return 1
  _f=$(basename "${_f}")
  _f=${_f#platform_}
  _f=${_f%.alias.drushrc.php}
  [ -n "${_f}" ] || return 1
  printf '%s\n' "${_f}"
}
# locked = the console de-typing is in place (the same test provision's
# provision_check_codebase_status() makes on Output.php). The platform is
# oN's code: the file is read as _ltd_read_in reads it, and one that cannot
# be read that way (a link, a FIFO) is not taken for locked.
_ltd_platform_locked() {
  local _out="${1}/vendor/symfony/console/Output/Output.php"
  local _c=""
  [ -f "${_out}" ] || return 1
  _c=$(_ltd_read_in "${_out%/*}" Output.php) || return 1
  if grep -qF "doWrite(string" <<< "${_c}" || grep -qF ": void;" <<< "${_c}"; then
    return 1
  fi
  return 0
}
# Drush 15 ships no drush.php: core's dr, through Composer's vendor/bin/dr
# proxy, runs a site's commands, the site named by --url. $1 = app root.
_ltd_platform_dr() {
  [ ! -e "${1}/vendor/drush/drush/drush.php" ] && [ -f "${1}/vendor/bin/dr" ]
}
_ltd_platform_task() {
  local _verb="${1}"
  local _alias="${2}"
  local _log="/var/backups/ltd/log/window-${_NOW}.log"
  # The alias is a file name in the account's ~/.drush and goes into a shell
  # line: only the characters a context name is made of
  if [[ ! "${_alias}" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "$(date) ${_USER}: refused platform alias '${_alias}': not a context name" >> "${_log}"
    return 1
  fi
  echo "$(date) ${_USER}: drush8 @platform_${_alias} ${_verb}" >> "${_log}"
  # Through /bin/sh (websh), as the panel's own tasks run: websh gives the
  # line the PHP those tasks get for this platform (its cli-per-platform.info
  # line, the phpNN.info markers, cli.info). A bare drush8 in the bash login
  # ran on the server's default PHP, which a Drupal 12 platform refuses
  # (vendor/composer/platform_check.php), so its window never opened.
  su -s /bin/bash - ${_USER} -c "/bin/sh -c 'drush8 @platform_${_alias} ${_verb} -y'" >> "${_log}" 2>&1
}
_ltd_platform_window_close() {
  local _acct="${1}"
  local _prev="/var/backups/ltd/window/${_acct}.prev"
  local _was=""
  local _root=""
  local _alias=""
  if [ -s "${_prev}" ]; then
    while read -r _was _root; do
      [ "${_was}" = "locked" ] && [ -n "${_root}" ] && [ -d "${_root}" ] || continue
      _alias=$(_ltd_platform_alias "${_root}") || continue
      _ltd_platform_task provision-dlock "${_alias}"
    done < "${_prev}"
  fi
  rm -f "/var/backups/ltd/window/${_acct}" "${_prev}"
}
_ltd_platform_window() {
  local _acct="${1}"
  local _roots="${2}"
  local _req="/home/${_acct}/.tmp/drush-window.request"
  local _state="/var/backups/ltd/window/${_acct}"
  local _prev="/var/backups/ltd/window/${_acct}.prev"
  local _root=""
  local _alias=""
  local _was=""
  [ -d /var/backups/ltd/window ] || mkdir -p /var/backups/ltd/window
  if [ -f "${_req}" ] && [ ! -L "${_req}" ]; then
    rm -f "${_req}"
    if [ ! -s "${_state}" ]; then
      echo "$(date) LTD platform account ${_acct}: drush window opened for ${_LTD_PLATFORM_WINDOW_MIN} min" \
        >> /var/log/boa/manage_ltd.incident.log
    fi
    # a renewal restarts the clock; the recorded prior states stay
    date +%s > "${_state}"
  fi
  if [ -s "${_state}" ] \
    && [ -n "$(find "${_state}" -maxdepth 0 -mmin -${_LTD_PLATFORM_WINDOW_MIN} 2>/dev/null)" ]; then
    for _root in ${_roots}; do
      [ -d "${_root}/vendor/drush" ] || continue
      _alias=$(_ltd_platform_alias "${_root}") || {
        _ltd_notice "platform-noalias-${_acct}-$(basename "${_root}")" \
          "platform ${_root}: no platform alias found for ${_USER}" \
          "the drush window for ${_acct} cannot unlock it"
        continue
      }
      if ! grep -qF " ${_root}" "${_prev}" 2>/dev/null; then
        _was="unlocked"
        _ltd_platform_locked "${_root}" && _was="locked"
        echo "${_was} ${_root}" >> "${_prev}"
      fi
      # idempotent on an unlocked platform, and what re-opens a platform a
      # site Verify re-locked mid-window
      _ltd_platform_locked "${_root}" && _ltd_platform_task provision-dunlock "${_alias}"
    done
  elif [ -e "${_state}" ] || [ -e "${_prev}" ]; then
    _ltd_platform_window_close "${_acct}"
    echo "$(date) LTD platform account ${_acct}: drush window closed" \
      >> /var/log/boa/manage_ltd.incident.log
  fi
}
# The farm's links and README, inside the real ~/platforms. $1 = the roots.
_ltd_platform_farm_fill() {
  local _root=""
  local _name=""
  local _lnk=""
  local _keep=""
  chown -h root:root . && chmod 0755 . || return 1
  for _root in ${1}; do
    _name="$(basename "$(dirname "${_root}")")-$(basename "${_root}")"
    _keep="${_keep} ${_name}"
    ln -sfn "${_root}" "./${_name}"
  done
  for _lnk in ./*; do
    [ -L "${_lnk}" ] || continue
    case " ${_keep} " in
      *" ${_lnk#./} "*) ;;
      *) rm -f -- "${_lnk}" ;;
    esac
  done
  if [ -n "${_keep}" ]; then
    ( umask 022; _ltd_stamp_put README.txt "$(cat <<EOF
Platforms granted to this account are linked here, one per codebase, and are
also on your shell path. Run checkmyperms to see what this login reaches, the
state of each platform, and why a platform carrying one of your sites is not
linked here.

Drupal 7 and Backdrop: drush8 works at any time.

Drupal 8+: the platform is locked for Aegir's own Drush between uses. While
it is locked, Drush 8 answers read-only commands only (drush @site uli,
drush @site status). Anything that changes a site runs through the
platform's own Drush, which needs the platform unlocked; to unlock your
platforms for ${_LTD_PLATFORM_WINDOW_MIN} minutes run:

  touch ~/.tmp/drush-window.request

then, within three minutes:

  cd ~/platforms/<name>
  vdrush @<alias> <command>

(drush11 aliases lists the alias names). Drush 15 has no vdrush: on such a
platform, in the same window, name the site by its address:

  cd ~/platforms/<name>
  dr --url=https://<site> <command>

Touch the request file again to extend. While a platform is unlocked Drush 8
cannot run on it, control-panel tasks on its sites can fail, and a site
Verify re-locks it (reopened within three minutes); at expiry every platform
is locked again.
https://docs.boa.io/using/connecting/extra-accounts
EOF
)" )
  else
    rm -f -- ./README.txt
  fi
  return 0
}
#
# The SFTP side. MySecureShell sees the home plus root-placed links only, so
# each qualifying app root is linked under ~/platforms/<rev>-<codebase>; a
# link whose platform stopped qualifying goes the same pass. The home is
# immutable between passes, so it is opened and closed around the edit.
# While it is open the account can rename ~/platforms and put a link there,
# so everything after the mkdir runs inside the real directory: once it is
# root:root 0755 nothing in it is the account's.
_ltd_platform_farm() {
  local _acct="${1}"
  local _roots="${2}"
  local _home="/home/${_acct}"
  local _farm="/home/${_acct}/platforms"
  [ -d "${_home}" ] && [ ! -L "${_home}" ] || return 0
  chattr -i "${_home}" 2>/dev/null
  if [ -L "${_farm}" ] || { [ -e "${_farm}" ] && [ ! -d "${_farm}" ]; }; then
    rm -f "${_farm}"
  fi
  [ -d "${_farm}" ] || mkdir -p "${_farm}"
  _ltd_in_real_dir "${_farm}" _ltd_platform_farm_fill "${_roots}" \
    || echo "ALERT: ${_farm} not refreshed: not the real directory, or root could not take it over"
  chattr +i "${_home}" 2>/dev/null
}
#
# One removal for every account this worker takes away: the reaper's zombies
# and a retired platform account alike. The home goes to the zombie backup,
# never to /dev/null.
#
# A login's files in its account's trees go to the account before deluser
# frees its number, which the account's own next identity may take back at
# once (_acct_pick_uid), and no other account's ever: that identity would
# own them. Each directory and
# file the login owns there is handed over through a handle that re-checks
# the owner and never follows a link; the group stays. A hard-linked file
# goes to the account too: another name of it may sit outside these trees,
# where the account is another account's user (and the login could write
# that file already), while root is trusted everywhere. $1 = the login,
# $2 = the account.
_LTD_REOWN_FROM_PL='use Fcntl; my ($f, $u, @n) = @ARGV; for my $n (@n) { sysopen(my $h, $n, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or next; my @s = stat($h); chown($u, -1, $h) if @s && $s[4] == $f && (-d _ || -f _); close($h); } exit 0'
#
# What a login made in another account's control/ goes before deluser frees
# its number. Every login keeps the box-wide group, so it can make control/
# in the static/ of an account still on that group, or put files in a folder
# of it left open to that group. Run inside that account's real static/ with
# the uids given, comma-separated: what they own anywhere in control/ is
# removed by name from inside each directory, entered only as lstat saw it,
# on control/'s own filesystem, and left through a handle; a directory of
# theirs is first closed to group and other writers, so no other login can
# swap what is in it meanwhile. What another user owns stays, and control/
# stays while it holds any. Prints what was removed, nothing when nothing
# was. Root's readers never take a file whose owner no user has as the
# account's own unless that number was one of the account's identities
# (_acct_walk_uids), so this is the clean-up, not the guard.
_ACCT_FOREIGN_CTRL_PL='use Fcntl;
my %g = map { $_ => 1 } grep { /^[1-9][0-9]*$/ } split(/,/, shift @ARGV // "");
exit 0 unless %g;
my @s = lstat("./control") or exit 0;
exit 0 unless ($s[2] & 0170000) == 0040000;
my ($mine, $rm, $left_n) = ($g{$s[4]}, 0, 0);
sub isd { ($_[0] & 0170000) == 0040000 }
sub sweep {
  opendir(my $h, ".") or return 1;
  my @e = grep { $_ ne "." && $_ ne ".." } readdir($h);
  my $left = 0;
  for my $b (@e) {
    my @t = lstat($b) or next;
    my $ours = $g{$t[4]};
    if (isd($t[2])) {
      my $l = 1;
      if ($t[0] == $s[0] && chdir($b)) {
        my @c = stat(".");
        if (@c && $c[0] == $t[0] && $c[1] == $t[1]) {
          chmod(($c[2] & 07777) & ~022, ".") if $ours && ($c[2] & 022);
          $l = sweep();
        }
        chdir($h) or exit 1;
      }
      if ($ours && !$l && rmdir($b)) { $rm++; } else { $left++; $left_n++; }
    } elsif ($ours && unlink($b)) {
      $rm++;
    } else {
      $left++;
      $left_n++;
    }
  }
  closedir($h);
  return $left;
}
opendir(my $top, ".") or exit 1;
chdir("./control") or exit 1;
my @d = stat(".");
exit 1 unless @d && $d[0] == $s[0] && $d[1] == $s[1];
chmod(($d[2] & 07777) & ~022, ".") if $mine && ($d[2] & 022);
my $left = sweep();
chdir($top) or exit 1;
if ($mine && !$left && rmdir("./control")) {
  print "removed control/, which they made, with the $rm entries in it\n";
} elsif ($mine) {
  print "removed $rm entries of theirs from control/, which they made; $left_n entries left in it\n";
} elsif ($rm) {
  print "removed $rm entries of theirs from control/\n";
}
exit 0;'
# The login $1's entries in the control/ of every account but its own, $2,
# while its number still names it (its processes ended, its shell locked).
_ltd_reap_foreign_ctrl() {
  local _gu _p _r
  _gu=$(id -u -- "${1}" 2> /dev/null)
  [[ "${_gu}" =~ ^[1-9][0-9]*$ ]] || return 0
  for _p in /data/disk/*; do
    [ -d "${_p}/static" ] && [ ! -L "${_p}" ] || continue
    [ "${_p##*/}" = "${2}" ] && continue
    _r=$(_ltd_in_real_dir "${_p}/static" perl -e "${_ACCT_FOREIGN_CTRL_PL}" -- "${_gu}" 2> /dev/null)
    [ -n "${_r}" ] || continue
    echo "${1}: ${_r} (${_p}/static)"
    echo "$(date) LTD account ${1}: ${_r} (${_p}/static)" >> /var/log/boa/manage_ltd.incident.log
  done
  return 0
}
#
# The account's trees a login's files can sit in: static and distro, and the
# files store on attached storage (static/files is then a link to
# /mnt/<m>/files/<oN>/static/files, which a walk of static never follows).
_ltd_account_trees() {
  local _d _s _m
  for _d in "/data/disk/${1}/static" "/data/disk/${1}/distro"; do
    [ -d "${_d}" ] && [ ! -L "${_d}" ] && echo "${_d}"
  done
  _s=$(_path_real "/data/disk/${1}/static/files" 2> /dev/null) || return 0
  case "${_s}" in
    /mnt/?*/files/"${1}"/static/files)
      _m="${_s%/files/"${1}"/static/files}"
      case "${_m}" in
        */files/*|*/static/*|*[!A-Za-z0-9._/-]*) return 0 ;;
      esac
      echo "${_s}"
      ;;
  esac
  return 0
}
_ltd_reap_hand_over() {
  local _gu _ou _d
  _gu=$(id -u -- "${1}" 2> /dev/null)
  _ou=$(id -u -- "${2}" 2> /dev/null)
  [[ "${_gu}" =~ ^[1-9][0-9]*$ && "${_ou}" =~ ^[1-9][0-9]*$ ]] || return 0
  [ "${_gu}" != "${_ou}" ] || return 0
  while IFS= read -r _d; do
    _ltd_in_real_dir "${_d}" env PATH=/usr/local/bin:/usr/bin:/bin \
      find -P . -xdev -uid "${_gu}" \( -type d -o -type f \) \
      -execdir perl -e "${_LTD_REOWN_FROM_PL}" "${_gu}" "${_ou}" {} + &> /dev/null
  done < <(_ltd_account_trees "${2}")
  return 0
}
#
# A login of the account removed before the worker handed its files over at
# removal left them under a number no passwd entry names, and useradd -r gives
# that number to the next login made on the server unless it is held back
# (_acct_pick_uid): the files would then be that login's, and the nightly
# purge and boa's archived prune would keep them as another user's. Once per
# account and release, before the pass makes any login, each directory and
# single-link file there whose owner
# is one of the account's removed identities root recorded
# (/data/conf/acct-uids/<oN>.gone) and still names nobody goes to the account,
# a hard-linked one too (as at the reap), the group kept; a link keeps its
# number. Any other number no user has stays as it is: another account's
# removed login leaves files under such a number too, and handing them over
# would make them the account's. The owner is read through the handle and looked up as the walks'
# own() does: a lookup that fails for another reason hands nothing over.
_LTD_REOWN_GONE_PL='use Fcntl; my ($t, $ok, @n) = @ARGV; my %ok = map { $_ => 1 } grep { /^[1-9][0-9]*$/ } split(/,/, $ok); my %g; for my $n (@n) { sysopen(my $h, $n, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or next; my @s = stat($h); if (@s && (-d _ || -f _)) { my $d = -d _; my $u = $s[4]; unless (exists $g{$u}) { local $! = 0; $g{$u} = !$ok{$u} ? 0 : defined(getpwuid($u)) ? 0 : ($! == 0 || $!{ENOENT} || $!{ESRCH} || $!{EBADF} || $!{EPERM}) ? 1 : 0; } chown($t, -1, $h) if $g{$u}; } close($h); } exit 0'
_ltd_gone_hand_over() {
  local _ou _d _u _ok=""
  local -a _k=()
  local _mk="/var/backups/ltd/.gone-handed.${1}.${_xSrl}"
  [ -e "${_mk}" ] && return 0
  _ou=$(id -u -- "${1}" 2> /dev/null)
  [[ "${_ou}" =~ ^[1-9][0-9]*$ ]] || return 0
  # the account's recorded numbers that no user has now: find takes only
  # entries they own, and the program checks each again through its handle
  while IFS= read -r _u; do
    [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
    getent passwd "${_u}" > /dev/null 2>&1 && continue
    _ok="${_ok},${_u}"
    _k+=( -o -uid "${_u}" )
  done 2> /dev/null < "/data/conf/acct-uids/${1}.gone"
  if [ "${#_k[@]}" -gt 0 ]; then
    while IFS= read -r _d; do
      _ltd_in_real_dir "${_d}" env PATH=/usr/local/bin:/usr/bin:/bin \
        find -P . -xdev \( -false "${_k[@]}" \) \( -type d -o -type f \) \
        -execdir perl -e "${_LTD_REOWN_GONE_PL}" "${_ou}" "${_ok#,}" {} + &> /dev/null
    done < <(_ltd_account_trees "${1}")
  fi
  touch "${_mk}"
  return 0
}
# Every account, the nightly's per-account pass holding it or not, before
# _manage_user makes any login: a held account left for a later pass let
# another account's new login take its freed numbers first. The walk hands
# over only entries of the account's recorded removed identities, which the
# nightly's walks take as the account's own already, so the two passes do
# not contend.
_ltd_gone_hand_over_all() {
  local _p
  for _p in /data/disk/*; do
    [ -d "${_p}" ] && [ ! -L "${_p}" ] || continue
    _ltd_gone_hand_over "${_p##*/}"
  done
  return 0
}
#
# The status files checkmyperms prints. The directory is root's (0711: a
# login reaches its own file by name, lists nothing); each file is owned by
# the one login that reads it, mode 0400, and replaced by rename.
_ltd_status_dir() {
  if [ -L "${_LTD_STATUS_DIR}" ] \
    || { [ -e "${_LTD_STATUS_DIR}" ] && [ ! -d "${_LTD_STATUS_DIR}" ]; }; then
    rm -f "${_LTD_STATUS_DIR}"
  fi
  [ -d "${_LTD_STATUS_DIR}" ] || mkdir -p "${_LTD_STATUS_DIR}"
  chown root:root "${_LTD_STATUS_DIR}"
  chmod 0711 "${_LTD_STATUS_DIR}"
}
_ltd_status_tmp() {
  mktemp "${_LTD_STATUS_DIR}/.tmp.XXXXXXXX"
}
_ltd_status_put() {
  local _login="${1}"
  local _tmp="${2}"
  [ -f "${_tmp}" ] || return 0
  if ! getent passwd "${_login}" > /dev/null 2>&1; then
    rm -f "${_tmp}"
    return 0
  fi
  chown "${_login}" "${_tmp}" && chmod 0400 "${_tmp}" \
    && mv -f "${_tmp}" "${_LTD_STATUS_DIR}/${_login}"
  rm -f "${_tmp}"
}
# printable, and nothing a reader could take for markup or a control code;
# byte by byte whatever locale cron or an upgrade runs this under, the way
# checkmyperms spells the directory it compares with a refused root
_ltd_status_safe() {
  local LC_ALL=C
  local _s="${1}"
  printf '%s' "${_s//[^a-zA-Z0-9._\/@:, ()+-]/?}"
}
# "Drupal 10.1.8", "Drupal 7.105", "Backdrop 1.34.3" from the codebase itself,
# oN's code: each file read as _ltd_read_in reads it (never through a link,
# never blocking on a FIFO put at the name)
_ltd_platform_label() {
  local _doc=""
  local _v=""
  _doc=$(_ltd_platform_docroot "${1}") || { printf '%s\n' "unknown codebase"; return 0; }
  if [ -f "${_doc}/core/lib/Drupal.php" ]; then
    _v=$(_ltd_read_in "${_doc}/core/lib" Drupal.php \
      | grep -m1 -oE "const VERSION = '[^']+'" 2>/dev/null | cut -d"'" -f2)
    printf 'Drupal %s\n' "$(_ltd_status_safe "${_v:-8+}")"
  elif [ -f "${_doc}/core/includes/bootstrap.inc" ]; then
    _v=$(_ltd_read_in "${_doc}/core/includes" bootstrap.inc \
      | grep -m1 -oE "define\('BACKDROP_VERSION', '[^']+'" 2>/dev/null | cut -d"'" -f4)
    printf 'Backdrop %s\n' "$(_ltd_status_safe "${_v:-1}")"
  elif [ -f "${_doc}/includes/bootstrap.inc" ]; then
    _v=$(_ltd_read_in "${_doc}/includes" bootstrap.inc \
      | grep -m1 -oE "define\('VERSION', '[^']+'" 2>/dev/null | cut -d"'" -f4)
    printf 'Drupal %s\n' "$(_ltd_status_safe "${_v:-7}")"
  else
    printf '%s\n' "unknown codebase"
  fi
}
# The alias a Drush 9+ store names a site by: every dot but the last becomes
# a hyphen (site:alias-convert's own rule; a bare domain keeps its name).
_ltd_modern_alias() {
  local _n="${1}"
  local _h="${1%.*}"
  [ "${_h}" = "${_n}" ] && { printf '%s' "${_n}"; return 0; }
  printf '%s.%s' "${_h//./-}" "${_n##*.}"
}
# The client's own sites on one app root, space-separated, by link name.
_ltd_platform_sites() {
  local _root="${1}"
  local _cdir="${2}"
  local _lnk=""
  local _out=""
  local _t=""
  for _lnk in "${_cdir}"/*; do
    [ -L "${_lnk}" ] || continue
    _t=$(_path_real_m "${_lnk}" f 2> /dev/null) || _t=""
    [ "$(_ltd_platform_approot "${_t}")" = "${_root}" ] || continue
    _out="${_out} $(basename "${_lnk}")"
  done
  printf '%s' "${_out# }"
}
# Why a site directory keeps a platform from this client, in the words one
# reader may see. $1 = the refusing site dir, $2 = the client dir, $3 = full
# (the main login, which owns every site of the instance) or dev (the platform
# account, which never learns another client's site). Prints two lines:
# the reason, then the fix.
_ltd_refused_site_why() {
  local _site="${1}"
  local _cdir="${2}"
  local _view="${3}"
  local _real=""
  local _name=""
  local _own=""
  local _lnk=""
  local _al=""
  local _sp=""
  local _live=""
  local _rsp=""
  local _mine=NO
  _real=$(_path_real "${_site}" 2> /dev/null)
  _name=$(basename "${_site}")
  for _lnk in "${_pthParentUsr}"/clients/*/*; do
    [ -L "${_lnk}" ] || continue
    if [ -n "${_real}" ] && [ "$(_path_real "${_lnk}" 2> /dev/null)" = "${_real}" ]; then
      _own=$(basename "$(dirname "${_lnk}")")
      break
    fi
  done
  [ -L "${_cdir}/${_name}" ] && _mine=YES
  _al="${_pthParentUsr}/.drush/${_name}.alias.drushrc.php"
  if [ -f "${_al}" ]; then
    # oN's alias, read as _ltd_read_in reads it
    _sp=$(_ltd_read_in "${_pthParentUsr}/.drush" "${_al##*/}" \
      | grep -m1 -oE "'site_path' => '[^']+'" 2>/dev/null | cut -d"'" -f4)
    _rsp=$(_path_real_m "${_sp}" f 2> /dev/null) || _rsp=""
    if [ -n "${_sp}" ] && [ "${_rsp}" != "${_real}" ]; then
      _live=$(basename "$(_ltd_platform_approot "${_rsp}")")
    fi
  fi
  _name=$(_ltd_status_safe "${_name}")
  _own=$(_ltd_status_safe "${_own}")
  _live=$(_ltd_status_safe "${_live}")
  if [ -n "${_own}" ]; then
    if [ "${_view}" = "full" ]; then
      printf '%s\n' "it also carries ${_name}, a site of client ${_own}"
      printf '%s\n' "assign ${_name} to this client in the control panel, or migrate it to another platform"
    else
      printf '%s\n' "it also carries a site of another client"
      printf '%s\n' "ask the account owner: checkmyperms on the main login names the site"
    fi
  elif [ -n "${_live}" ]; then
    if [ "${_view}" = "full" ] || [ "${_mine}" = "YES" ]; then
      printf '%s\n' "it also carries a leftover copy of ${_name}; the live site runs on ${_live}"
    else
      printf '%s\n' "it also carries a leftover site directory of another site"
    fi
    if [ "${_view}" = "full" ]; then
      printf '%s\n' "ask your host to remove the leftover directory (it is read-only for every login)"
    else
      printf '%s\n' "ask the account owner to have the leftover directory removed"
    fi
  elif [ -n "${_sp}" ]; then
    if [ "${_view}" = "full" ]; then
      printf '%s\n' "it also carries ${_name}, a site assigned to no client with a developer login"
      printf '%s\n' "assign ${_name} to this client in the control panel, or migrate it to another platform"
    else
      printf '%s\n' "it also carries a site that is not one of this client's sites"
      printf '%s\n' "ask the account owner: checkmyperms on the main login names the site"
    fi
  else
    if [ "${_view}" = "full" ] || [ "${_mine}" = "YES" ]; then
      printf '%s\n' "it also carries ${_name}, a site directory with no live site behind it"
    else
      printf '%s\n' "it also carries a site directory with no live site behind it"
    fi
    if [ "${_view}" = "full" ]; then
      printf '%s\n' "ask your host to remove the leftover directory (it is read-only for every login)"
    else
      printf '%s\n' "ask the account owner to have the leftover directory removed"
    fi
  fi
}
# One account's report. $1 = account, $2 = client name, $3 = client dir,
# $4 = granted roots, $5 = refusals file, $6 = full or dev. Machine lines
# (#grant, #refuse) close it for checkmyperms' own look at the cwd.
_ltd_platform_report() {
  local _acct="${1}"
  local _client="${2}"
  local _cdir="${3}"
  local _granted="${4}"
  local _refused="${5}"
  local _view="${6}"
  local _state="/var/backups/ltd/window/${1}"
  local _root=""
  local _doc=""
  local _lbl=""
  local _lock=""
  local _sites=""
  local _s=""
  local _line=""
  local _kind=""
  local _det=""
  local _why=""
  local _n=0
  echo "Developer login $(_ltd_status_safe "${_acct}") (client $(_ltd_status_safe "${_client}")), $(date '+%Y-%m-%d %H:%M %Z')"
  echo
  if [ -s "${_state}" ] \
    && [ -n "$(find "${_state}" -maxdepth 0 -mmin -${_LTD_PLATFORM_WINDOW_MIN} 2>/dev/null)" ]; then
    echo "Drush window: OPEN until $(date -d "@$(( $(stat -c %Y "${_state}") + _LTD_PLATFORM_WINDOW_MIN * 60 ))" '+%H:%M %Z')."
    echo "  Drupal 8+ platforms are unlocked: vdrush (dr on Drush 15) works, Drush 8 does not."
  else
    echo "Drush window: closed. Drupal 8+ platforms are locked: Drush 8 answers"
    echo "  read-only commands (uli, status). To unlock them for vdrush or dr for"
    echo "  ${_LTD_PLATFORM_WINDOW_MIN} minutes: touch ~/.tmp/drush-window.request (applied within three minutes)."
  fi
  echo
  echo "Platforms this login reaches (linked in ~/platforms):"
  for _root in ${_granted}; do
    _n=$(( _n + 1 ))
    _lbl=$(_ltd_platform_label "${_root}")
    _doc=$(_ltd_platform_docroot "${_root}")
    _lock=""
    if [ -f "${_doc}/core/lib/Drupal.php" ]; then
      if [ ! -d "${_root}/vendor/drush" ]; then
        _lock=", no site-local Drush (no vdrush here)"
      elif _ltd_platform_locked "${_root}"; then
        _lock=", locked"
      else
        _lock=", unlocked"
      fi
    fi
    echo "  $(_ltd_status_safe "$(basename "$(dirname "${_root}")")-$(basename "${_root}")"): ${_lbl}${_lock}"
    _sites=$(_ltd_platform_sites "${_root}" "${_cdir}")
    for _s in ${_sites}; do
      if [ -f "${_doc}/core/lib/Drupal.php" ] && [ -d "${_root}/vendor/drush" ] \
        && _ltd_platform_dr "${_root}"; then
        echo "    $(_ltd_status_safe "${_s}")  (dr --url=https://$(_ltd_status_safe "${_s}"))"
      elif [ -f "${_doc}/core/lib/Drupal.php" ] && [ -d "${_root}/vendor/drush" ]; then
        echo "    $(_ltd_status_safe "${_s}")  (vdrush @$(_ltd_status_safe "$(_ltd_modern_alias "${_s}")"))"
      else
        echo "    $(_ltd_status_safe "${_s}")"
      fi
    done
  done
  [ "${_n}" -gt 0 ] || echo "  none"
  echo
  echo "Platforms carrying this client's sites that this login does NOT reach:"
  _n=0
  if [ -s "${_refused}" ]; then
    while IFS= read -r _line; do
      _kind="${_line%%|*}"
      _line="${_line#*|}"
      _root="${_line%%|*}"
      _det="${_line#*|}"
      _n=$(( _n + 1 ))
      echo "  $(_ltd_status_safe "${_root}"): $(_ltd_platform_label "${_root}")"
      _sites=$(_ltd_platform_sites "${_root}" "${_cdir}")
      [ -n "${_sites}" ] && echo "    sites: $(_ltd_status_safe "${_sites}")"
      case "${_kind}" in
        site)
          _why=$(_ltd_refused_site_why "${_det}" "${_cdir}" "${_view}")
          echo "    why: ${_why%%$'\n'*}"
          echo "    fix: ${_why#*$'\n'}"
          ;;
        structure)
          echo "    why: $(_ltd_status_safe "${_det}")"
          echo "    fix: only Drupal and Backdrop platforms are granted"
          ;;
        charset)
          echo "    why: its path has characters outside a-z A-Z 0-9 . _ / -"
          echo "    fix: deploy the platform under a plain directory name"
          ;;
      esac
    done < "${_refused}"
  fi
  [ "${_n}" -gt 0 ] || echo "  none"
  echo
  echo "Every site of this client stays reachable under ~/sites (files, themes,"
  echo "modules, libraries). Drush and the platform code are reachable only on the"
  echo "platforms listed as reached above; on any other, Drush fails with"
  echo "'Failed opening required .../autoload.php'."
  echo
  echo "Drush on a reached platform:"
  echo "  Drupal 7, Backdrop:    drush8 @<site> <command>, at any time"
  echo "  Drupal 8+, locked:     drush @<site> uli, drush @<site> status (Drush 8,"
  echo "                         read-only commands only)"
  echo "  Drupal 8+, any change: open the window, then"
  echo "                         cd ~/platforms/<name> && vdrush @<alias> <command>"
  echo "  Drupal 8+ on Drush 15: open the window, then"
  echo "                         cd ~/platforms/<name> && dr --url=https://<site> <command>"
  for _root in ${_granted}; do
    echo "#grant ${_root}"
  done
  if [ -s "${_refused}" ]; then
    while IFS= read -r _line; do
      _line="${_line#*|}"
      echo "#refuse $(_ltd_status_safe "${_line%%|*}")"
    done < "${_refused}"
  fi
}
#
# Platform accounts of this instance, after the ordinary sub-accounts.
#
# The account's PHP control files for a developer login. Its lshell sandbox
# holds its own client's trees only, so websh, running inside it, cannot open
# ~/static/control, where the account keeps cli.info, cli-per-platform.info,
# fpm-per-platform.info, fpm.info and multi-fpm.info (the phpNN.info markers
# are only tested for existence, which the sandbox does not stop). Every pass
# keeps a copy of each for the login, cut to what is its own: the version
# digits of cli.info and fpm.info, the lines of cli-per-platform.info and
# fpm-per-platform.info about its granted platforms or its client's sites
# (every other line left blank, so websh names the same line numbers as for
# the account's file), the multi-fpm.info and .fpm-core.info
# lines of its client's sites. A copy exists exactly while the main login's websh can read the
# account's file (read by the main login, never by root; a pass that cannot
# tell leaves the copy as it was), one file per
# login in a root-only directory per name (0711: a login reaches its own file
# by name, lists nothing), owned by that login, mode 0400, written anew by
# rename every pass and never read back. The directory is a dot directory, so
# the nightly age prune of /var/backups/ltd/*/* leaves it alone and the reaper
# removes what a gone login left. websh reads a copy only when the account's
# own file exists and cannot be opened.
_LTD_CLI_DIR="/var/backups/ltd/.cli"
_LTD_CLI_FILES="cli.info cli-per-platform.info fpm-per-platform.info fpm.info multi-fpm.info .fpm-core.info"
_ltd_cli_dirs() {
  local _d=""
  for _d in "" ${_LTD_CLI_FILES}; do
    _d="${_LTD_CLI_DIR}${_d:+/${_d}}"
    if [ -L "${_d}" ] || { [ -e "${_d}" ] && [ ! -d "${_d}" ]; }; then
      rm -f "${_d}"
    fi
    [ -d "${_d}" ] || mkdir -p "${_d}"
    chown root:root "${_d}"
    chmod 0711 "${_d}"
  done
}
_ltd_cli_put() {
  # $1 = the login, $2 = the file name, $3 = YES while the account has the
  # file, $4 = the copy. Written without a final newline, so websh reads
  # exactly the lines given; a failed write keeps the previous copy.
  local _f="${_LTD_CLI_DIR}/${2}/${1}"
  local _tmp=""
  if [ "${3}" != "YES" ]; then
    rm -f "${_f}"
    return 0
  fi
  _tmp=$(mktemp "${_LTD_CLI_DIR}/${2}/.tmp.XXXXXXXX") || return 0
  if printf '%s' "${4}" > "${_tmp}" \
    && chown "${1}" "${_tmp}" && chmod 0400 "${_tmp}"; then
    mv -f "${_tmp}" "${_f}"
  fi
  rm -f "${_tmp}"
}
_ltd_cli_drop() {
  # $1 = the login: every copy it had
  local _n=""
  for _n in ${_LTD_CLI_FILES}; do
    rm -f "${_LTD_CLI_DIR}/${_n}/${1}"
  done
}
# A control file as the main login's websh reads it, decided and read by the
# main login itself, never with root's rights: the name must be a regular file
# once opened, links followed as websh follows them, and the file actually
# opened must lie in the account's static tree, as far as its limited shell
# reaches. $1 = the name, $2 = a root-only file for what websh would read,
# $3 = head8 for cli.info (its first 8 bytes, as websh's head -c 8 takes
# them), else the text with NUL bytes gone (websh's read and $(<) drop them),
# up to a MiB. Root writes $2, so a full disk never looks like an empty file.
# Returns 0 when read, 3 when the main login's websh reads nothing there (no
# copy then), anything else when this pass cannot tell (the copy stays).
_ltd_cli_src() {
  local _sp=""
  local -a _rc=()
  # a control/ that is not the account's own tells nothing (_acct_ctrl_own)
  [ "${_ltdCtrlOwn}" = "NO" ] && return 1
  _sp=$(cd -P -- "${_dscUsr}/static" 2> /dev/null && /bin/pwd -P)
  [ -n "${_sp}" ] || return 3
  timeout 10 setpriv --reuid="${_USER}.ftp" --regid="$(id -g "${_USER}.ftp")" \
    --init-groups /bin/bash -c '
      [ -f "$1" ] || exit 3
      exec 3< "$1" || exit 3
      [ -f "/proc/$$/fd/3" ] || exit 3
      case "$(readlink "/proc/$$/fd/3")" in "$2"/?*) ;; *) exit 3 ;; esac
      if [ "$3" = "head8" ]; then
        exec head -c 8 <&3
      fi
      tr -d "\000" <&3 | head -c 1048576' \
    _ "${_dscUsr}/static/control/${1}" "${_sp}" "${3}" 2> /dev/null | cat > "${2}"
  _rc=("${PIPESTATUS[@]}")
  [ "${_rc[1]}" = "0" ] || return 1
  return "${_rc[0]}"
}
# A cli-per-platform.info folder spelt the way websh's _cpp_norm spells it
# before any test: every trailing slash, a static prefix and a final web,
# docroot or html dropped, ~/distro made absolute. Sets _LTD_CPP_KN.
_ltd_cpp_key_norm() {
  local _k="${1}"
  local _st="${_dscUsr}/static"
  local _di="${_dscUsr}/distro"
  local _h="/home/${_USER}.ftp"
  # every trailing slash in one match: a loop is quadratic on a long key
  [[ "${_k}" =~ ^(.*[^/])?/*$ ]] && _k="${BASH_REMATCH[1]}"
  case "${_k}" in
    "~/static/"*) _k="${_k#"~/static/"}" ;;
    "${_st}/"*) _k="${_k#"${_st}/"}" ;;
    "${_h}/static/"*) _k="${_k#"${_h}/static/"}" ;;
    static/*) _k="${_k#static/}" ;;
    "~/distro/"*) _k="${_di}/${_k#"~/distro/"}" ;;
    "${_h}/distro/"*) _k="${_di}/${_k#"${_h}/distro/"}" ;;
  esac
  case "${_k}" in
    */web|*/docroot|*/html) _k="${_k%/*}" ;;
  esac
  _LTD_CPP_KN="${_k}"
}
# A key as _ltd_cpp_key_norm spells it, the way websh then reads it (links
# followed): prints the physical path, and for a folder that does not exist
# the physical path of its deepest existing parent with the rest as written,
# so the line still belongs to the platform it names (websh then says there is
# no such folder). Nothing when the line cannot apply anywhere. Kept in step
# with websh by hand: the two are separate tools.
_ltd_cpp_key_path() {
  local _k="${1}"
  local _di="${_dscUsr}/distro"
  local _p=""
  local _full=""
  if [[ ! "${_k}" =~ ^[A-Za-z0-9._/-]+$ ]] || [[ "/${_k}/" == */../* ]] \
    || [[ "/${_k}/" == */./* ]] || [[ "${_k}" == *//* ]]; then
    return 1
  fi
  case "${_k}" in
    /data/all/?*|"${_di}"/?*) _p="${_k}" ;;
    /*) return 1 ;;
    *) _p="${_dscUsr}/static/${_k}" ;;
  esac
  _full="${_p}"
  # nothing longer than PATH_MAX is a directory: the walk starts below it
  if [ "${#_p}" -gt 4096 ]; then
    _p="${_p:0:4096}"
    _p="${_p%/*}"
  fi
  while [ ! -d "${_p}" ]; do
    _p="${_p%/*}"
    [ -n "${_p}" ] || return 1
  done
  _full="${_full:${#_p}}"
  _p=$(cd -P -- "${_p}" 2> /dev/null && printf '%s\n' "${PWD}") || return 1
  printf '%s\n' "${_p}${_full}"
}
_ltd_platform_cli_copies() {
  # $1 = the login, $2 = its client directory, $3 = its granted app roots.
  # Each copy is parsed the way websh parses the file, so the login gets the
  # answer the account's own file would give it on its own platforms. Bytes,
  # not characters, as websh counts them; a whole file is only ever run
  # through head, tr and awk, never through a bash pattern.
  local LC_ALL=C
  local _acct="${1}"
  local _cdir="${2}"
  local _granted="${3}"
  local _src=""
  local _has=""
  local _txt=""
  local _out=""
  local _line=""
  local _k=""
  local _rest=""
  local _p=""
  local _r=""
  local _keep=""
  local _ln=0
  local _sites=" "
  local _l=""
  local _pf=""
  _ltd_cli_dirs
  _src=$(mktemp "${_LTD_CLI_DIR}/.tmp.src.XXXXXXXX") || return 0
  # the client's own sites: the links in its client directory, named as the
  # site aliases are
  for _l in "${_cdir}"/*; do
    [ -L "${_l}" ] || continue
    _sites="${_sites}${_l##*/} "
  done
  # websh keeps the digits of the first 8 bytes. A source this pass cannot
  # read (status other than 0 or 3) leaves the copy it had.
  _ltd_cli_src cli.info "${_src}" head8
  case "$?" in
    0) _ltd_cli_put "${_acct}" cli.info YES "$(LC_ALL=C tr -cd '0-9.' < "${_src}")" ;;
    3) _ltd_cli_put "${_acct}" cli.info NO "" ;;
  esac
  # and the digits of the first line
  _ltd_cli_src fpm.info "${_src}"
  case "$?" in
    0) _ltd_cli_put "${_acct}" fpm.info YES "$(head -n 1 "${_src}" | LC_ALL=C tr -cd '0-9.')" ;;
    3) _ltd_cli_put "${_acct}" fpm.info NO "" ;;
  esac
  # the first 64 KiB, of which 200 lines, each with a # comment stripped: a
  # line about the login's platforms or its client's sites is kept as it
  # stands, so websh reads it exactly as it reads the account's file, and
  # every other line is left blank; a 201st line is kept as a blank one, so
  # websh also says the lines after 200 are not read.
  for _pf in cli-per-platform.info fpm-per-platform.info; do
    _ln=0
    _out=""
    _ltd_cli_src "${_pf}" "${_src}"
    _has="$?"
    _txt=""
    [ "${_has}" = "0" ] && IFS= read -r -N 65536 _txt < "${_src}"
    while IFS= read -r _line; do
      _ln=$(( _ln + 1 ))
      if [ "${_ln}" -gt 200 ]; then
        _out+=$'\n'
        break
      fi
      _line="${_line%%#*}"
      _k=""
      read -r _k _rest <<< "${_line}"
      _keep=NO
      if [ -n "${_k}" ]; then
        _ltd_cpp_key_norm "${_k%%$'\r'*}"
        case "${_sites}" in
          *" ${_LTD_CPP_KN} "*) _keep=YES ;;
        esac
        _p=$(_ltd_cpp_key_path "${_LTD_CPP_KN}")
        if [ -n "${_p}" ]; then
          for _r in ${_granted}; do
            case "${_p}/" in "${_r}/"*) _keep=YES ;; esac
            case "${_r}/" in "${_p}/"*) _keep=YES ;; esac
          done
        fi
      fi
      [ "${_keep}" = "YES" ] && _out+="${_line}"
      _out+=$'\n'
    done <<< "${_txt}"
    [ "${_ln}" -gt 200 ] || _out="${_out%$'\n'}"
    case "${_has}" in
      0) _ltd_cli_put "${_acct}" "${_pf}" YES "${_out}" ;;
      3) _ltd_cli_put "${_acct}" "${_pf}" NO "" ;;
    esac
  done
  # "<site> <version digits>" for the client's own sites, the last line of a
  # site winning. Split as websh's read -r splits it (spaces and tabs; the
  # NUL bytes are gone already), never on awk's own idea of white space.
  _ltd_cli_src multi-fpm.info "${_src}"
  _has="$?"
  if [ "${_has}" = "0" ]; then
    _out=$(LC_ALL=C awk -v s="${_sites}" '
      {
        sub(/^[ \t]+/, "")
        k = $0
        sub(/[ \t].*$/, "", k)
        if (k != "" && index(s, " " k " ")) {
          v = substr($0, length(k) + 1)
          gsub(/[^0-9.]/, "", v)
          print k " " v
        }
      }' "${_src}")
    _ltd_cli_put "${_acct}" multi-fpm.info YES "${_out}"
  elif [ "${_has}" = "3" ]; then
    _ltd_cli_put "${_acct}" multi-fpm.info NO ""
  fi
  # the page check's lines about the client's own sites, as written
  _ltd_cli_src .fpm-core.info "${_src}"
  _has="$?"
  if [ "${_has}" = "0" ]; then
    _out=$(LC_ALL=C awk -v s="${_sites}" '{ if ($1 != "" && index(s, " " $1 " ")) print }' "${_src}")
    _ltd_cli_put "${_acct}" .fpm-core.info YES "${_out}"
  elif [ "${_has}" = "3" ]; then
    _ltd_cli_put "${_acct}" .fpm-core.info NO ""
  fi
  rm -f "${_src}"
}
# Change a sub-user's primary group without usermod's own recursive lchown of
# the home tree (shadow chown_tree: full pathnames, stops at the first
# immutable inode -- and these homes carry chattr +i -- with the passwd entry
# already rewritten). The home field points at an empty root-owned staging
# dir for that one call and is put back at once; the group on the files is
# the alias-copy leg's business.
# 0 while a live process (not a zombie) runs as the login $1, by its real,
# effective or saved uid, in any root: _user_in_use counts this root's only.
_ltd_login_procs() {
  local _uid _p _pids=""
  _uid=$(id -u -- "${1}" 2> /dev/null) || return 1
  for _p in /proc/[0-9]*; do
    _pids="${_pids} ${_p#/proc/}"
  done
  awk -v uid="${_uid}" -v pids="${_pids}" 'BEGIN {
    m = split(pids, p, " ")
    for (i = 1; i <= m; i++) {
      f = "/proc/" p[i] "/status"
      st = ""
      while ((getline l < f) > 0) {
        if (l ~ /^State:/) { split(l, s, /[ \t]+/); st = s[2] }
        if (l ~ /^Uid:/) {
          split(l, u, /[ \t]+/)
          if (st != "Z" && (u[2] == uid || u[3] == uid || u[4] == uid)) { close(f); exit 0 }
          break
        }
      }
      close(f)
    }
    exit 1
  }'
}
_user_in_use() {
  # shadow's user_busy, the check usermod -d runs: a process in this root (a
  # chrooted pure-ftpd session is not) whose real, effective or saved uid is
  # the user's.
  local _uid _p _pids=""
  _uid=$(id -u "$1" 2>/dev/null) || return 1
  for _p in /proc/[0-9]*; do
    [ "${_p}/root" -ef / ] && _pids="${_pids} ${_p#/proc/}"
  done
  awk -v uid="${_uid}" -v pids="${_pids}" 'BEGIN {
    m = split(pids, p, " ")
    for (i = 1; i <= m; i++) {
      f = "/proc/" p[i] "/status"
      while ((getline l < f) > 0) {
        if (l ~ /^Uid:/) {
          split(l, u, /[ \t]+/)
          if (u[2] == uid || u[3] == uid || u[4] == uid) { close(f); exit 0 }
          break
        }
      }
      close(f)
    }
    exit 1
  }'
}
_ltd_reap_account() {
  local _acct="${1}"
  local _parent="${2}"
  local _why="${3}"
  local _w=0
  [ -d "/var/backups/zombie/deleted/${_NOW}" ] || mkdir -p /var/backups/zombie/deleted/${_NOW}
  [ -d /var/log/boa ] || mkdir -p /var/log/boa
  # The login's sessions end first, the login locked so no new one starts:
  # userdel refuses a login a process still runs as, and the walk below
  # would then run again on every pass while the login stayed.
  if id -u "${_acct}" &> /dev/null; then
    usermod -L "${_acct}" &> /dev/null
    usermod -s /usr/sbin/nologin "${_acct}" &> /dev/null
    # every process of the login goes, whatever root it runs under: userdel
    # does not count one in another root (a chroot, a user namespace), which
    # would go on writing as the freed number
    pkill -KILL -u "${_acct}" &> /dev/null
    pkill -KILL -U "${_acct}" &> /dev/null
    while { _user_in_use "${_acct}" || _ltd_login_procs "${_acct}"; } && [ "${_w}" -lt 10 ]; do
      pkill -KILL -u "${_acct}" &> /dev/null
      pkill -KILL -U "${_acct}" &> /dev/null
      sleep 1
      _w=$(( _w + 1 ))
    done
    if _user_in_use "${_acct}" || _ltd_login_procs "${_acct}"; then
      echo "$(date) LTD account ${_acct}: still in use, its removal left for the next pass" >> /var/log/boa/manage_ltd.incident.log
      return 0
    fi
  fi
  _disable_chattr ${_acct}
  # only what root, the login or its account's identities own (a login
  # this pass removes has its own number still)
  _ltd_in_real_dir "/home/${_acct}" _ltd_rm_glob_own_here \
    "$(_acct_walk_uids "${_acct%%.*}" || echo 0),$(id -u -- "${_acct}" 2> /dev/null || echo 0)" .gnupg
  # its names in other accounts' control folders go first: the hand-over
  # below changes the owner of a file it linked there from its own tree
  _ltd_reap_foreign_ctrl "${_acct}" "${_parent}"
  _ltd_reap_hand_over "${_acct}" "${_parent}"
  # its number stays the account's once freed (_acct_gone_add); one that
  # could not be recorded and held back is not freed
  if ! _acct_gone_add "${_parent}" "$(id -u -- "${_acct}" 2> /dev/null)"; then
    _ltd_notice "reap-record-${_acct}" \
      "LTD account ${_acct}: its number could not be recorded for ${_parent}, its removal left for the next pass" "" > /dev/null
    return 0
  fi
  # its gem and npm trees carry its number too; a login made again gets
  # fresh copies of its own
  # only what root, the login or its account's identities own: any account
  # can make a name in the sticky /opt/user/gems and /opt/user/npm first
  _ltd_in_real_dir /opt/user/gems _ltd_rm_glob_own_here \
    "$(_acct_walk_uids "${_acct%%.*}" || echo 0),$(id -u -- "${_acct}" 2> /dev/null || echo 0)" "${_acct}"
  _ltd_in_real_dir /opt/user/npm _ltd_rm_glob_own_here \
    "$(_acct_walk_uids "${_acct%%.*}" || echo 0),$(id -u -- "${_acct}" 2> /dev/null || echo 0)" "${_acct}"
  deluser \
    --remove-home \
    --backup-to /var/backups/zombie/deleted/${_NOW} ${_acct} &> /dev/null
  if getent passwd "${_acct}" > /dev/null 2>&1; then
    echo "$(date) LTD account ${_acct}: deluser refused it, its removal left for the next pass" >> /var/log/boa/manage_ltd.incident.log
    return 0
  fi
  # its freed number leaves the account's list before a later identity of
  # this pass can be given it (one of the account's own may be at once)
  _ltd_acct_uids_put "${_parent}" > /dev/null 2>&1
  # users/ is the main login's and can be a link by now: the store goes only
  # from the real directory
  _ltd_in_real_dir "/home/${_parent}.ftp/users" rm -f -- "./${_acct}"
  rm -f "/var/backups/ltd/window/${_acct}" "/var/backups/ltd/window/${_acct}.prev"
  rm -f "${_LTD_STATUS_DIR}/${_acct}" "/var/backups/ltd/.aliases/${_acct}.md5"
  _ltd_cli_drop "${_acct}"
  echo Zombie from etc.passwd ${_acct} killed
  if [ -n "${_why}" ]; then
    echo "$(date) LTD account ${_acct} removed: ${_why}" >> /var/log/boa/manage_ltd.incident.log
  fi
  echo
}
#
# A platform account that left _LTD_PLATFORM_CLIENTS (or whose client
# directory is gone) is removed on the spot: its own section would vanish
# from the published config while the login stayed, which drops it to the
# group policy and the default path, i.e. wider than it ever was.
_ltd_platform_retire() {
  local _acct="${1}"
  local _why="${2:-not in _LTD_PLATFORM_CLIENTS of ${_USER}}"
  _ltd_platform_window_close "${_acct}"
  _ltd_reap_account "${_acct}" "${_USER}" "platform account retired (${_why})"
}
# the Octopus account an identity belongs to (oN, oN.ftp, oN.<sub> -> oN)
_acct_of_identity() {
  printf '%s\n' "${1%%.*}"
}
#
# Kill zombies.
_kill_zombies() {
  for _Existing in `cat /etc/passwd | cut -d ':' -f1 | sort`; do
    _SEC_IDY=$(id -nG ${_Existing} 2>&1)
    # Whole-word membership: a substring test also matches ltd-shell-more, the
    # operator-only tier nothing automatic joins today.
    if [[ " ${_SEC_IDY} " == *" ltd-shell "* ]] \
      && [ ! -z "${_Existing}" ] \
      && [[ ! "${_Existing}" =~ ".ftp"($) ]] \
      && [[ ! "${_Existing}" =~ ".web"($) ]]; then
      _usrParent=$(echo ${_Existing} | cut -d. -f1 | awk '{ print $1}' 2>&1)
      _usrParentTest=${_usrParent//[^a-z0-9]/}
      if [ ! -z "${_usrParentTest}" ]; then
        _PAR_DIR="/data/disk/${_usrParent}/clients"
        _SEC_SYM="/home/${_Existing}/sites"
        _SEC_DIR="$(readlink -n "${_SEC_SYM}")"
        if [ ! -L "${_SEC_SYM}" ] || [ ! -e "${_SEC_DIR}" ] \
          || [ ! -e "/home/${_usrParent}.ftp/users/${_Existing}" ]; then
          _ltd_reap_account "${_Existing}" "${_usrParent}" ""
        fi
      fi
    fi
  done
  for _Existing in `ls /home | cut -d '/' -f1 | sort`; do
    _isTest=${_Existing//[^a-z0-9]/}
    if [ ! -z "${_isTest}" ]; then
      # An orphan home is one with no passwd entry at all. The old test read
      # id(1)'s error text for "No such user", but id reports it lowercase
      # ("no such user") and =~ is case sensitive, so this arm never ran on any
      # box. getent's EXIT STATUS is the test: no message to parse, no locale
      # to depend on.
      if ! getent passwd "${_Existing}" > /dev/null 2>&1; then
        _usrParent=$(echo "${_Existing}" | cut -d. -f1 | awk '{ print $1}' 2>&1)
        # Scoped hard, because repairing the test wakes this arm on every box
        # at once: move only a real directory whose name carries the
        # <instance>.<client> shape, whose instance user exists and owns a disk
        # root. The old guard asked only that the name reduce to a non-empty
        # [a-z0-9] string, which lost+found also satisfies. The client half
        # allows a hyphen so a reserved-token account name stays sweepable.
        # The mtime brake is the last of it, against a transient this arm cannot
        # otherwise tell apart: a home staged by a migration before its account
        # exists looks exactly like an orphan. xmass does not create one -- it
        # stages sub-account .ssh under /var/backups/migrate-subuser-ssh
        # precisely because the home is not there yet (xmass, the branch taken
        # when the target has no such account) -- but this arm is newly
        # destructive and must not race a path a later tool adds. An hour is
        # nothing against an arm that has never run, and it is the same brake
        # the ghost-revision reaper uses for the same reason.
        if [ -d "/home/${_Existing}" ] \
          && [ ! -L "/home/${_Existing}" ] \
          && [[ "${_Existing}" =~ ^[a-z0-9]+\.[a-z0-9-]+$ ]] \
          && [[ ! "${_Existing}" =~ \.ftp$ ]] \
          && [[ ! "${_Existing}" =~ \.web$ ]] \
          && [ ! -z "${_usrParent}" ] \
          && getent passwd "${_usrParent}" > /dev/null 2>&1 \
          && [ -d "/data/disk/${_usrParent}" ]; then
          # The mtime brake alone does not hold: mv, cp -a, rsync -a and tar -xp
          # all carry the source's mtime, so a home staged by any of them looks
          # hours old the moment it lands (measured 2026-09-07). The clock that
          # matters is how long THIS arm has seen the home without an account,
          # so the first sighting only records a root-owned marker and the home
          # moves on a later pass, once the marker is an hour old as well.
          _ltd_orphan_seen="/var/backups/zombie/seen/${_Existing}"
          if [ ! -e "${_ltd_orphan_seen}" ]; then
            [ -d /var/backups/zombie/seen ] || mkdir -p /var/backups/zombie/seen
            touch "${_ltd_orphan_seen}"
          elif [ -z "$(find "/home/${_Existing}" -maxdepth 0 -mmin -60 2> /dev/null)" ] \
            && [ -z "$(find "${_ltd_orphan_seen}" -maxdepth 0 -mmin -60 2> /dev/null)" ]; then
            _disable_chattr "${_Existing}"
            [ -d "/var/backups/zombie/deleted/${_NOW}" ] || mkdir -p /var/backups/zombie/deleted/${_NOW}
            # The per-pass log under /var/backups/ltd is erased on every release,
            # and this arm moves a tenant's home aside on an arm that has never
            # run before: record it where it survives, and record a failed move
            # as what it is rather than as a move.
            [ -d /var/log/boa ] || mkdir -p /var/log/boa
            if mv "/home/${_Existing}" "/var/backups/zombie/deleted/${_NOW}/.leftover-${_Existing}"; then
              _ltd_park_to_root "/var/backups/zombie/deleted/${_NOW}/.leftover-${_Existing}"
              _ltd_in_real_dir "/home/${_usrParent}.ftp/users" \
                rm -f -- "./${_Existing}"
              rm -f "${_ltd_orphan_seen}"
              echo "Zombie from home.dir ${_Existing} killed"
              echo "$(date) LTD zombie sweep: orphan home /home/${_Existing} had no passwd entry; moved to /var/backups/zombie/deleted/${_NOW}/.leftover-${_Existing}" \
                >> /var/log/boa/manage_ltd.incident.log
            else
              echo "$(date) LTD zombie sweep: orphan home /home/${_Existing} had no passwd entry; mv to /var/backups/zombie/deleted/${_NOW}/.leftover-${_Existing} FAILED, left in place" \
                >> /var/log/boa/manage_ltd.incident.log
            fi
            echo
          fi
        fi
      fi
    fi
  done
  # A first-sighting marker outlives its reason once the account appears or the
  # home goes away; drop it so a later home of the same name starts a new clock.
  if [ -d "/var/backups/zombie/seen" ]; then
    for _ltd_orphan_seen in /var/backups/zombie/seen/*; do
      [ -e "${_ltd_orphan_seen}" ] || continue
      _Existing=$(basename "${_ltd_orphan_seen}")
      if getent passwd "${_Existing}" > /dev/null 2>&1 \
        || [ ! -d "/home/${_Existing}" ]; then
        rm -f "${_ltd_orphan_seen}"
      fi
    done
  fi
  # The PHP control-file copies of a login removed without this worker (an
  # account purge, a hand deluser): the nightly age prune never reaches their
  # dot directory. No pass is writing one now, so a temp name is a leftover.
  if [ -d "${_LTD_CLI_DIR}" ] && [ ! -L "${_LTD_CLI_DIR}" ]; then
    for _Existing in "${_LTD_CLI_DIR}"/*/*; do
      [ -f "${_Existing}" ] || continue
      getent passwd "${_Existing##*/}" > /dev/null 2>&1 || rm -f "${_Existing}"
    done
    rm -f "${_LTD_CLI_DIR}"/.tmp.* "${_LTD_CLI_DIR}"/*/.tmp.*
  fi
}
#
# Fix dot dirs.
_fix_dot_dirs() {
  _usrLtdTest=${_usrLtd//[^a-z0-9]/}
  if [ ! -z "${_usrLtdTest}" ]; then
    # Group owning this sub-user's tree, derived from the sub-user this call
    # handles -- never the script-scope default, which is box-wide.
    local _accGrp
    _accGrp=$(_acct_group "${_usrLtd}")
    _usrTmp="/home/${_usrLtd}/.tmp"
    # Every dot name this function seeds is root-created in a home the
    # sub-user owns and can change while this runs (the home is mutable
    # here), and none is ever legitimately a symlink: a planted link is
    # stripped first, and because one can be planted again in between, owners
    # and modes are set only inside the real directory (a directory from
    # inside itself, only when it is the sub-user's own), and a file is
    # created exclusively and handed over through the handle that created it,
    # never through a link at its name nor by its name afterwards.
    _desymlink_planted "${_usrTmp}" "/home/${_usrLtd}/.lftp" \
      "/home/${_usrLtd}/.lhistory" "/home/${_usrLtd}/.drush" \
      "/home/${_usrLtd}/.bee" "/home/${_usrLtd}/.ssh" \
      "/home/${_usrLtd}/.bazaar"
    _ltd_dot_dir "${_usrTmp}" 02755 "${_usrLtd}:${_accGrp}"
    _ltd_dot_dir "/home/${_usrLtd}/.lftp" 02755 "${_usrLtd}:${_accGrp}"
    _usrLhist="/home/${_usrLtd}/.lhistory"
    if [ ! -e "${_usrLhist}" ]; then
      _ltd_in_real_dir "/home/${_usrLtd}" _ltd_lhistory_put "${_usrLtd}:${_accGrp}"
    fi
    _ltd_dot_dir "/home/${_usrLtd}/.drush" 700 "${_usrLtd}:${_accGrp}"
    _ltd_dot_dir "/home/${_usrLtd}/.bee" 700 "${_usrLtd}:${_accGrp}"
    _usrSsh="/home/${_usrLtd}/.ssh"
    _ltd_dot_dir "${_usrSsh}" 700 "${_usrLtd}:${_accGrp}"
    # authorized_keys too: one written over SFTP (umask 0002) or in the shell
    # is group-writable, and sshd's StrictModes refuses every key in it; only
    # the account's own: another account's file renamed to a key name keeps
    # its mode
    _ltdKeyOwn=$(_acct_walk_uids "${_usrLtd%%.*}") || _ltdKeyOwn=0
    _ltd_in_real_dir "${_usrSsh}" \
      _ltd_chmod_own_here "${_ltdKeyOwn},$(id -u -- "${_usrLtd}" 2> /dev/null)" 600 \
      ./id_rsa ./id_dsa ./known_hosts ./authorized_keys ./authorized_keys2
    _usrBzr="/home/${_usrLtd}/.bazaar"
    if [ -x "/usr/local/bin/bzr" ]; then
      if [ ! -z "${_usrLtd}" ] && [ ! -e "${_usrBzr}/bazaar.conf" ]; then
        mkdir -p ${_usrBzr}
        _ltd_in_real_dir "${_usrBzr}" \
          _ltd_own_dir_here "${_usrLtd}:${_accGrp}" 700 NO \
          && _ltd_in_real_dir "${_usrBzr}" _ltd_bzr_conf "${_usrLtd}:${_accGrp}"
      fi
    else
      if [ ! -z "${_usrLtd}" ] && [ -d "${_usrBzr}" ]; then
        rm -rf ${_usrBzr}
      fi
    fi
  fi
}
#
# Manage Drush _Aliases.
_manage_sec_user_drush_aliases() {
  if [ -e "${_Client}" ]; then
    if [ -L "${_usrLtdRoot}/sites" ]; then
      _symTgt="$(readlink -n "${_usrLtdRoot}/sites")"
    else
      rm -f ${_usrLtdRoot}/sites
    fi
    if [ "${_symTgt}" != "${_Client}" ] \
      || [ ! -e "${_usrLtdRoot}/sites" ]; then
      rm -f ${_usrLtdRoot}/sites
      ln -sfn ${_Client} ${_usrLtdRoot}/sites
    fi
  fi
  # The account owns ~/.drush and can put a link at its name: every remove and
  # copy below runs inside the real directory (_ltd_in_real_dir), never through
  # a link into another instance's alias store.
  _desymlink_planted "${_usrLtdRoot}/.drush"
  # A missing one is made as _fix_dot_dirs makes it, the account's own from
  # the start: the reset of a new serial hands over a root-made ~/.drush only
  # while it is empty or holds nothing but alias copies.
  if [ ! -e "${_usrLtdRoot}/.drush" ]; then
    _ltd_dot_dir "${_usrLtdRoot}/.drush" 700 \
      "${_usrLtd}:$(_acct_group "${_usrLtd}")"
  fi

  _ALS_TEST=$(ls -la ${_usrLtdRoot}/.drush/*.alias.drushrc.php 2>&1)
  if [[ ! "${_ALS_TEST}" =~ "No such file" ]]; then
    for _Alias in `find ${_usrLtdRoot}/.drush/*.alias.drushrc.php \
      -maxdepth 1 -type f | sort`; do
      _AliasName=$(echo "${_Alias}" | cut -d'/' -f5 | awk '{ print $1}' 2>&1)
      _AliasName=$(echo "${_AliasName}" \
        | sed "s/.alias.drushrc.php//g" \
        | awk '{ print $1}' 2>&1)
      if [ ! -z "${_AliasName}" ] \
        && [ ! -e "${_usrLtdRoot}/sites/${_AliasName}" ]; then
        _ltd_in_real_dir "${_usrLtdRoot}/.drush" \
          rm -f -- "./${_AliasName}.alias.drushrc.php"
      fi
    done
  fi

  # an alias name that is not a regular file (a FIFO, a device link, a
  # directory) is never root's to open: the diff below reads every copy.
  # Removed through _ACCT_RM_OWN_PL: what another user owns stays.
  _ltd_in_real_dir "${_usrLtdRoot}/.drush" find . -maxdepth 1 \
    -name '*.alias.drushrc.php' ! -type f -exec perl -e "${_ACCT_RM_OWN_PL}" -- \
    r "$(_acct_walk_uids "${_USER}" || echo 0)" - {} + > /dev/null 2>&1
  for _Symlink in `find ${_usrLtdRoot}/sites/ \
    -maxdepth 1 -mindepth 1 | sort`; do
    _SiteName=$(echo ${_Symlink}  \
      | cut -d'/' -f5 \
      | awk '{ print $1}' 2>&1)
    _pthAliasMain="${_pthParentUsr}/.drush/${_SiteName}.alias.drushrc.php"
    _pthAliasCopy="./${_SiteName}.alias.drushrc.php"
    # The copy is a root-written control file in a home the sub-user owns, and
    # is never legitimately a link: strip a plant at its name, then compare and
    # copy inside the pinned ~/.drush (see _ltd_alias_put). Only the copy -- the
    # main alias may legitimately be the front-end link seeded at ~/.drush.
    [ -z "${_SiteName}" ] && continue
    _ltd_in_real_dir "${_usrLtdRoot}/.drush" _desymlink_planted "${_pthAliasCopy}"
    if ! _ltd_in_real_dir "${_usrLtdRoot}/.drush" \
      _ltd_alias_same "${_pthAliasMain}" "${_pthAliasCopy}"; then
      _ltd_in_real_dir "${_usrLtdRoot}/.drush" \
        _ltd_alias_put "${_pthAliasMain}" "${_pthAliasCopy}"
    fi
  done
}
#
# Migrated SSH keys adopted into the current (pinned) ~/.ssh, run inside the
# real directory: it is handed over and made 0700 only when it is the
# account's own (_ltd_own_dir_here). Each regular file of the staged copy
# $2 (root's tree, but the carried names keep the source box's owner
# numbers) is read bounded, never through a link or from a FIFO, and put as
# a fresh 0600 file of the account's through its handle; then everything in
# ~/.ssh is handed over and its files set 0600 as before, through handles,
# never a hard link put there. A carried link or subdirectory is not
# adopted, and a key keeps no carried timestamp. $1 = owner:group.
_ltd_ssh_adopt_here() (
  local LC_ALL=C
  local _f _n _st _typ _sz _c _o _bad=0
  shopt -s dotglob nullglob
  _ltd_own_dir_here "${1}" 700 NO &> /dev/null || return 1
  for _f in "${2}"/*; do
    _n="${_f##*/}"
    _st=$(stat -c '%F|%s' -- "${_f}" 2> /dev/null) || continue
    IFS='|' read -r _typ _sz <<< "${_st}"
    case "${_typ}" in
      "regular file"|"regular empty file") ;;
      *) continue ;;
    esac
    # a key read short (a name swapped for a FIFO) is never put
    if [[ ! "${_sz}" =~ ^[0-9]+$ ]] || [ "${_sz}" -ge 1048576 ]; then
      _bad=1
      continue
    fi
    _c=$(_ltd_read_in "${2}" "${_n}" && echo x) || { _bad=1; continue; }
    _c="${_c%x}"
    if [ "${#_c}" != "${_sz}" ]; then
      _bad=1
      continue
    fi
    printf '%s' "${_c}" | _ltd_put_own_here "${_n}" "${1}" 0600 || _bad=1
  done
  # handed over and set 0600 only where root, the login or its account's
  # identities own the entry: anything else is left and counted
  _o=$(_acct_walk_uids "${1%%.*}") || _o=0
  _o="${_o},$(id -u -- "${1%%:*}" 2> /dev/null || echo 0)"
  _ltd_tree_own_here "${_o}" "${1}" "the adopted keys' hand-over"
  _ltd_chmod_own_here "${_o}" 600 ./*
  return "${_bad}"
)
#
# OK, create user.
_ok_create_user() {
  # Reset the minted-password carriers on EVERY entry, not only on the branch
  # that mints one. _manage_sec resets _usrLtd and _ALLD_DIR between accounts
  # but never these, and _manage_user does not reset them between instances
  # either, so a run that skips useradd because the home already exists would
  # otherwise still hold the PREVIOUS account's password -- emit a stanza for
  # an account that has no passwd entry and write that password into this
  # account's store, across instances. Proven on a rig 2026-09-07.
  _ESC_LUPASS=""
  _LEN_LUPASS=0
  _usrLtdTest=${_usrLtd//[^a-z0-9]/}
  if [ ! -z "${_usrLtdTest}" ]; then
    _ADMIN="${_USER}.ftp"
    echo "_ADMIN is == ${_ADMIN} == at _ok_create_user"
    _usrLtdRoot="/home/${_usrLtd}"
    _SEC_SYM="${_usrLtdRoot}/sites"
    _TMP="/var/tmp"
    if [ ! -L "${_SEC_SYM}" ]; then
      [ -d "/var/backups/zombie/deleted/${_NOW}" ] || mkdir -p /var/backups/zombie/deleted/${_NOW}
      # a home with no identity yet (see _ltd_park_to_root)
      mv -f ${_usrLtdRoot} /var/backups/zombie/deleted/${_NOW}/ &> /dev/null \
        && _ltd_park_to_root "/var/backups/zombie/deleted/${_NOW}/${_usrLtdRoot##*/}"
    fi
    if [ ! -d "${_usrLtdRoot}" ]; then
      if [ "${_LTD_STANDBY_CREATE_HELD}" = "YES" ]; then
        # A user born on a held standby (users.txt arrives from the active
        # by sync) never gets a live shell, not even for one pass; record
        # it so promotion restores it like every other held tenant. The
        # CREATE flag, not the sweep's: an unreadable role is not a reason
        # to hand out a shell, and this branch is the reversible one.
        # Each login is made under a number no other account's removed
        # identity left files under (_acct_new_identity).
        _acct_new_identity high "${_usrLtd%%.*}" \
          useradd -d ${_usrLtdRoot} -s /usr/sbin/nologin -m -N -r \
          -g ${_usrGroup:-users} ${_usrLtd}
        mkdir -p /var/log/boa 2>/dev/null
        grep -qxF "${_usrLtd}" /var/log/boa/standby-held-shells.txt 2>/dev/null \
          || echo "${_usrLtd}" >> /var/log/boa/standby-held-shells.txt
      elif [ -e "/usr/bin/mysecureshell" ] && [ -e "/etc/ssh/sftp_config" ]; then
        _acct_new_identity high "${_usrLtd%%.*}" \
          useradd -d ${_usrLtdRoot} -s /usr/bin/mysecureshell -m -N -r \
          -g ${_usrGroup:-users} ${_usrLtd}
        echo "_usrLtdRoot is == ${_usrLtdRoot} == at _ok_create_user"
      else
        _acct_new_identity high "${_usrLtd%%.*}" \
          useradd -d ${_usrLtdRoot} -s /usr/bin/lshell -m -N -r \
          -g ${_usrGroup:-users} ${_usrLtd}
      fi
      # The primary group is the account's own (-g above, users until the
      # account carries its per-instance group); 'users' stays supplementary
      # in every case -- it is the binary execute ACL, lshell included.
      usermod -aG users ${_usrLtd}
      # www-data (files/ write, settings.php read) until the account's
      # identities have left it for the account's own web group (phase B),
      # which is listed as soon as the account holds one or is converted onto
      # a group an identity outside it holds too (_web_group_conv).
      _T_WGS=$(_web_group_state "${_usrLtd}")
      _T_WGC=$(_web_group_conv "${_usrLtd}" "${_T_WGS}")
      [ "${_T_WGC}" = "${_T_WGS##* } B" ] || adduser ${_usrLtd} ${_WEBG}
      if [ "${_T_WGS%% *}" = "held" ] || [ -n "${_T_WGC}" ]; then
        _ltd_wg_grant "${_usrLtd}" "${_T_WGS##* }" \
          || echo "ALERT: ${_usrLtd} could not be listed in ${_T_WGS##* }"
      fi
      # A migration carries /home/<admin>/users/<name> from the source box
      # before this user exists here; honour that stored password so the
      # client's sub-account credential survives the move, instead of
      # minting a new one the carried store would then contradict. Normal
      # operation is unchanged: the store exists before user creation only
      # when something deliberately placed it there.
      # The store's directory and name are the tenant's: read inside users/
      # pinned by its real path (a users/ swapped for a link elsewhere is
      # refused), with one open that never follows a link, never blocks on a
      # FIFO and reads no more than a password's length.
      _lupHome=$(cd -P -- "/home/${_ADMIN}" 2> /dev/null && /bin/pwd -P)
      if [ -n "${_lupHome}" ]; then
        _ESC_LUPASS=$(cd -P -- "${_lupHome}/users" 2> /dev/null \
          && [ "$(/bin/pwd -P)" = "${_lupHome}/users" ] \
          && [ -f "./${_usrLtd}" ] && [ ! -L "./${_usrLtd}" ] \
          && timeout 10 dd if="./${_usrLtd}" iflag=nofollow,nonblock bs=256 count=1 \
            status=none 2> /dev/null | tr -d "\n")
        _LEN_LUPASS=$(echo ${#_ESC_LUPASS} 2>&1)
      fi
      if [ "${_STRONG_PASSWORDS}" = "YES" ]  ; then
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
      if [ -z "${_ESC_LUPASS}" ] \
        && { [ "${_STRONG_PASSWORDS}" = "YES" ] || [ "${_PWD_CHARS}" -gt 32 ]; }; then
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
      # Compute the sha-512 hash via stdin and set it via chpasswd -e via
      # stdin too — neither the plaintext password nor the resulting hash
      # ever appears on the cmdline (where /proc/<pid>/cmdline would expose
      # it to local users during the brief usermod -p / mkpasswd window).
      _salt=$(openssl rand -base64 16 | tr -d '+=' | head -c 16)
      ph=$(printf '%s' "${_ESC_LUPASS}" | mkpasswd -m sha-512 -s -S "${_salt}" 2>&1)
      printf '%s:%s\n' "${_usrLtd}" "${ph}" | chpasswd -e &> /dev/null
      passwd -w 7 -x 90 ${_usrLtd}
      usermod -aG lshellg ${_usrLtd}
      usermod -aG ltd-shell ${_usrLtd}
    fi
    if [ ! -z "${_ESC_LUPASS}" ]; then
      if [ "${_LTD_STANDBY_CREATE_HELD}" = "YES" ]; then
        : # tenant shells stay nologin while the standby hold is on --
        # healing them back here would reopen the login for the minutes
        # between this heal and the end-of-pass sweep, and an unreadable
        # role is no warrant for that either
      elif [ -e "/usr/bin/mysecureshell" ] \
        && [ -e "/etc/ssh/sftp_config" ]; then
        chsh -s /usr/bin/mysecureshell ${_usrLtd}
      else
        chsh -s /usr/bin/lshell ${_usrLtd}
      fi
      echo >> ${_THIS_LTD_CONF}
      echo "[${_usrLtd}]" >> ${_THIS_LTD_CONF}
      echo "path : [${_ALLD_DIR}]" >> ${_THIS_LTD_CONF}
      _ltd_env_path_line "${_usrLtd}" NO >> ${_THIS_LTD_CONF}
      [ -n "${_LTD_EXTRA_STANZA}" ] && printf '%s\n' "${_LTD_EXTRA_STANZA}" >> ${_THIS_LTD_CONF}
      chmod 700 ${_usrLtdRoot}
      # The store sits in the tenant's own home, and this runs only when the
      # account is created, with the password just set: whatever stands at the
      # name goes, and the file is created with O_CREAT|O_EXCL (dd conv=excl),
      # so a name that reappears in between -- a link to a device or a FIFO
      # included, which bash's noclobber would still open -- fails the write
      # instead of taking it or blocking it. The store must always match the
      # shadow hash that was just set.
      _desymlink_planted "/home/${_ADMIN}/users"
      mkdir -p /home/${_ADMIN}/users
      _lupStore="/home/${_ADMIN}/users/${_usrLtd}"
      # /home is root's, so /home/<admin> cannot be swapped: resolve it, and
      # write only inside a users/ whose real path is exactly that one
      _lupHome=$(cd -P -- "/home/${_ADMIN}" 2> /dev/null && /bin/pwd -P)
      ( umask 077
        [ -n "${_lupHome}" ] \
          && cd -P -- "${_lupHome}/users" 2> /dev/null \
          && [ "$(/bin/pwd -P)" = "${_lupHome}/users" ] \
          && rm -f -- "./${_usrLtd}" \
          && printf '%s\n' "${_ESC_LUPASS}" \
            | dd of="./${_usrLtd}" conv=excl status=none 2> /dev/null ) \
        || echo "ALERT: password store ${_lupStore} not written: users/ is not the real directory, or the name reappeared"
    fi
    # A migration stages a sub-account's SSH keys here because the home did
    # not exist on this box yet; adopt them now that it does, once. Only for an
    # account that exists: a home with no passwd entry (the create path with an
    # existing home) must not consume the staged copy -- the hand-over below
    # could not resolve the owner and the rm -rf would destroy the only copy.
    if [ -d "/var/backups/migrate-subuser-ssh/${_usrLtd}/.ssh" ] \
      && [ -d "${_usrLtdRoot}" ] \
      && getent passwd "${_usrLtd}" > /dev/null 2>&1; then
      # a home that was already there may carry a link at .ssh; the keys go
      # into the real ~/.ssh only, each put there as a fresh file of the
      # account's (_ltd_ssh_adopt_here): a link at .ssh, or at a key name
      # inside it, is replaced, never written through. The staged copy goes
      # only once every key is in place, so a refusal never loses it.
      # Group half derived, not the user name: no group named after a
      # sub-user is ever created, so that chgrp half always failed.
      _desymlink_planted "${_usrLtdRoot}/.ssh"
      _ltd_in_real_dir "${_usrLtdRoot}" mkdir -p ./.ssh
      if _ltd_in_real_dir "${_usrLtdRoot}/.ssh" _ltd_ssh_adopt_here \
        "${_usrLtd}:$(_acct_group "${_usrLtd}")" \
        "/var/backups/migrate-subuser-ssh/${_usrLtd}/.ssh"; then
        rm -rf "/var/backups/migrate-subuser-ssh/${_usrLtd}"
        echo "Adopted migrated SSH keys for ${_usrLtd}"
      else
        _ltd_notice "ssh-adopt-${_usrLtd}" \
          "migrated SSH keys for ${_usrLtd} not adopted" \
          "${_usrLtdRoot}/.ssh is not the account's own real directory, or a key could not be put; the staged copy is kept in /var/backups/migrate-subuser-ssh/${_usrLtd}"
      fi
    fi
    _fix_dot_dirs
    rm -f ${_usrLtdRoot}/{.profile,.bash_logout,.bash_profile,.bashrc}
  fi
}
#
# Put an identity's passwd home back, retrying for up to 10 seconds: usermod
# -d is refused (exit 8, nothing changed) while any process of the identity
# runs in this root, and a process that began between the two usermod calls
# of a move is usually gone within seconds. True once the field reads right.
_restore_home() {
  local _u="$1" _want="$2" _t=0
  usermod -d "${_want}" "${_u}" > /dev/null 2>&1
  while [ "$(getent passwd "${_u}" 2>/dev/null | cut -d: -f6)" != "${_want}" ] \
    && [ "${_t}" -lt 10 ]; do
    sleep 1
    _t=$((_t + 1))
    usermod -d "${_want}" "${_u}" > /dev/null 2>&1
  done
  [ "$(getent passwd "${_u}" 2>/dev/null | cut -d: -f6)" = "${_want}" ]
}
#
# A primary-group move deferred because the identity is in use. The per-pass
# line alone reached nobody (this log is erased on every release), so the
# deferral is stamped, and once it has lasted a day it goes through
# _ltd_notice (incident log + one mail a day per identity). A completed move
# clears the stamp (_ig_defer_clear). $1 = identity, $2 = the group it waits
# to move to, $3 = one line saying what is waiting
_ig_defer_note() {
  local _u="$1" _g="$2" _what="$3" _stamp _since _seen _now _key
  echo "${_what}"
  mkdir -p /var/log/boa 2>/dev/null
  _stamp="/var/log/boa/instgrp.defer.${_u}"
  _now=$(date +%s)
  # The stamp's content is the start of this deferral episode, its mtime the
  # last pass that saw it. A stamp RUNNING passes stopped touching for an
  # hour is an old episode (the identity was moved out of band, by instgrp or
  # by a pass that found it already in place): the count starts again, so a
  # new deferral never alarms on a stale start. Silence while no pass ran at
  # all is not that -- a BOA run holds this worker off for the whole of its
  # pass -- so the gap is measured against the previous pass that did run.
  _seen=$(stat -c %Y "${_stamp}" 2>/dev/null); _seen=${_seen:-0}
  _since=$(head -1 "${_stamp}" 2>/dev/null); _since=${_since//[^0-9]/}
  if [ -z "${_since}" ] \
    || { [ "$(( _now - _seen ))" -gt 3600 ] \
      && [ "$(( _seen + 3600 ))" -lt "$(( ${_LTD_PREV_PASS:-0} + 0 ))" ]; }; then
    _since="${_now}"
    printf '%s\n' "${_since}" > "${_stamp}"
  fi
  touch "${_stamp}"
  [ "$(( _now - _since ))" -ge 86400 ] || return 0
  _key="instgrp-defer-${_u}"
  _since=$(stat -c %Y "/var/log/boa/manage-ltd-${_key//[^a-zA-Z0-9._-]/}.alerted" 2>/dev/null)
  _since=${_since:-0}
  [ "$(( $(date +%s) - _since ))" -ge 86400 ] || return 0
  _ltd_notice "${_key}" \
    "Identity ${_u} has kept a process running for over a day; its move to primary group ${_g} is still deferred" \
    "usermod refuses to change the primary group of a user in use. End the session or process (see instgrp status $(_acct_of_identity "${_u}")), or run instgrp convert/revert once it is idle; the worker retries every pass."
}
_ig_defer_clear() {
  rm -f "/var/log/boa/instgrp.defer.${1}"
}
_set_primary_group() {
  local _u="$1" _g="$2" _h _pgUrc _stage=/var/backups/ltd/.pg-stage
  _h=$(getent passwd "${_u}" 2>/dev/null | cut -d: -f6)
  [ -n "${_h}" ] || return 1
  # usermod refuses -d for a user in use (exit 8, nothing changed): a
  # logged-in session keeps the identity where it is until an idle pass.
  # 2 = in use, not a failed move.
  _user_in_use "${_u}" && return 2
  mkdir -p "${_stage}" && chown root:root "${_stage}" && chmod 0700 "${_stage}"
  # Recorded first (the same record instgrp keeps): a kill between the two
  # usermod calls leaves the passwd home at the staging dir, and
  # _repair_staged_homes puts it back on the next pass.
  [ -d /var/log/boa ] || mkdir -p /var/log/boa
  printf '%s\n' "${_h}" > "/var/log/boa/instgrp.home.${_u}"
  usermod -d "${_stage}" -g "${_g}" "${_u}" > /dev/null 2>&1
  _pgUrc=$?
  # The restore is a -d too, so usermod busy-gates it as well: a process of
  # the identity that began between the two calls refuses it while it lives.
  # Retry for a few seconds (most such processes are short); the record
  # stays until the home field reads right, for _repair_staged_homes.
  if _restore_home "${_u}" "${_h}"; then
    rm -f "/var/log/boa/instgrp.home.${_u}"
  else
    echo "ALERT: ${_u} home field left at ${_stage} (in use during the restore); repaired on a later pass"
  fi
  [ "$(id -gn "${_u}" 2>/dev/null)" = "${_g}" ] && return 0
  [ "${_pgUrc}" = "8" ] && return 2
  return 1
}
#
# Any identity whose passwd home is a primary-group staging directory (this
# worker's or instgrp's) was caught between the two usermod calls: put the
# recorded home back, or the one the name implies. Every pass, first thing.
_repair_staged_homes() {
  local _s _u _want _rec
  for _s in /var/backups/ltd/.pg-stage /root/.instgrp.home; do
    for _u in $(getent passwd | awk -F: -v s="${_s}" '$6 == s { print $1 }'); do
      _rec="/var/log/boa/instgrp.home.${_u}"
      _want=""
      [ -s "${_rec}" ] && _want=$(head -1 "${_rec}")
      if [ -z "${_want}" ]; then
        case "${_u}" in
          *.*) _want="/home/${_u}" ;;
          *)   _want="/data/disk/${_u}" ;;
        esac
      fi
      [ -d "${_want}" ] || continue
      if _restore_home "${_u}" "${_want}"; then
        echo "ALERT: ${_u} home field was left at ${_s} by an interrupted group move; restored to ${_want}"
        # the per-pass log under /var/backups/ltd is erased on every release;
        # an identity incident belongs in the durable incident log too
        mkdir -p /var/log/boa 2>/dev/null
        echo "$(date) LTD home repair: ${_u} home field was left at ${_s} by an interrupted group move; restored to ${_want}" \
          >> /var/log/boa/manage_ltd.incident.log
        rm -f "${_rec}"
      fi
    done
  done
}
#
# OK, update user.
_ok_update_user() {
  _usrLtdTest=${_usrLtd//[^a-z0-9]/}
  if [ ! -z "${_usrLtdTest}" ]; then
    _ADMIN="${_USER}.ftp"
    _usrLtdRoot="/home/${_usrLtd}"
    if [ -e "/home/${_ADMIN}/users/${_usrLtd}" ]; then
      echo >> ${_THIS_LTD_CONF}
      echo "[${_usrLtd}]" >> ${_THIS_LTD_CONF}
      echo "path : [${_ALLD_DIR}]" >> ${_THIS_LTD_CONF}
      _ltd_env_path_line "${_usrLtd}" NO >> ${_THIS_LTD_CONF}
      [ -n "${_LTD_EXTRA_STANZA}" ] && printf '%s\n' "${_LTD_EXTRA_STANZA}" >> ${_THIS_LTD_CONF}
      _manage_sec_user_drush_aliases
      chmod 700 ${_usrLtdRoot}
      # 'users' is the binary execute ACL (root:users 0750, lshell included):
      # every sub-user must be LISTED in it, independently of its primary
      # group. The test reads the group database -- id -nG would answer yes
      # through the primary gid alone, and a later primary move would then
      # drop the group. Repairs an already-stripped identity on every pass.
      if ! getent group users | cut -d: -f4 | tr ',' '\n' | grep -qxF "${_usrLtd}"; then
        usermod -aG users ${_usrLtd}
      fi
      # The account's own web group, once it holds one or is converted onto
      # it (_web_group_conv): listed the same way.
      _T_WGS=$(_web_group_state "${_usrLtd}")
      if [ "${_T_WGS%% *}" = "held" ] || [ -n "$(_web_group_conv "${_usrLtd}" "${_T_WGS}")" ]; then
        _ltd_wg_grant "${_usrLtd}" "${_T_WGS##* }" \
          || echo "ALERT: ${_usrLtd} could not be listed in ${_T_WGS##* }"
      fi
      # A sub-user still on the box-wide primary group while its account
      # carries the per-instance group (born under an older worker, or the
      # account converted since) cannot read its 0440 alias copies: align it,
      # only once the explicit 'users' membership above is in place, and
      # verified after the move.
      # Already on the group it belongs to: no deferral is open for it.
      [ "$(id -gn ${_usrLtd} 2>/dev/null)" = "${_usrGroup}" ] && _ig_defer_clear "${_usrLtd}"
      if [ "${_usrGroup}" != "users" ] \
        && [ "$(id -gn ${_usrLtd} 2>/dev/null)" != "${_usrGroup}" ] \
        && getent group users | cut -d: -f4 | tr ',' '\n' | grep -qxF "${_usrLtd}"; then
        _set_primary_group ${_usrLtd} ${_usrGroup}
        _pgRc=$?
        if [ "${_pgRc}" = "2" ]; then
          _ig_defer_note "${_usrLtd}" "${_usrGroup}" "Sub-user ${_usrLtd} has processes running; its move to primary group ${_usrGroup} waits for an idle pass"
        elif ! id -nG ${_usrLtd} 2>/dev/null | tr ' ' '\n' | grep -qxF users; then
          if _set_primary_group ${_usrLtd} users; then
            echo "ALERT: ${_usrLtd} lost group users on the primary move, reverted to users"
          else
            echo "ALERT: ${_usrLtd} lost group users on the primary move and could not be reverted yet; retried next pass"
          fi
          mkdir -p /var/log/boa 2>/dev/null
          echo "$(date) LTD primary move: ${_usrLtd} lost group users on the primary move" \
            >> /var/log/boa/manage_ltd.incident.log
        elif [ "$(id -gn ${_usrLtd} 2>/dev/null)" = "${_usrGroup}" ]; then
          _ig_defer_clear "${_usrLtd}"
          echo "Sub-user ${_usrLtd} moved to primary group ${_usrGroup}"
        else
          echo "ALERT: ${_usrLtd} could not be moved to primary group ${_usrGroup}; left on $(id -gn ${_usrLtd} 2>/dev/null)"
        fi
      fi
    fi
    _fix_dot_dirs
    rm -f ${_usrLtdRoot}/{.profile,.bash_logout,.bash_profile,.bashrc}
  fi
}
#
# Drush 9+ (vdrush, drush10/11) reads site aliases only from a yml store. The
# main login's store is converted from every alias of the instance; a platform
# account gets its own, converted from its own alias copies -- exactly its
# client's sites -- by the account itself, the same tested route the main
# login's store takes. drush.yml is written with the alias path alone. The
# store is rebuilt when the client's aliases change (summed from the
# instance's own alias files, never from anything in the account's home), when
# ~/.drush was reset, or when it is gone; it is converted aside and put in
# place like the other two stores (_ltd_alias_store_rebuild), so a failed
# conversion keeps the last store, and the sum is recorded only for a
# conversion that finished and produced a store, so a failed one is retried.
# The sums sit in a dot directory, which the nightly age prune of
# /var/backups/ltd/*/* never reaches (it made every store rebuild daily).
_ltd_platform_alias_store() {
  local _acct="${1}"
  local _rst="${2}"
  local _hd="/home/${_acct}/.drush"
  local _mark="/var/backups/ltd/.aliases/${_acct}.md5"
  local _sum=""
  local _lnk=""
  local _src=""
  local _rc=0
  local _need=NO
  [ -x "/usr/bin/drush10" ] || return 0
  [ ! -e "/root/.standby.cnf" ] || return 0
  [ -d "${_hd}" ] && [ ! -L "${_hd}" ] || return 0
  # oN's aliases, each read as _ltd_read_in reads it (a FIFO put at the name
  # after the test would block cat)
  _sum=$(for _lnk in "${_Client}"/*; do
      [ -L "${_lnk}" ] || continue
      _src="${_pthParentUsr}/.drush/$(basename "${_lnk}").alias.drushrc.php"
      [ -f "${_src}" ] && [ ! -L "${_src}" ] \
        && { echo "${_src}"; _ltd_read_in "${_pthParentUsr}/.drush" "${_src##*/}"; }
    done | md5sum | cut -d' ' -f1)
  if [ "${_rst}" = "YES" ] \
    || [ ! -d "${_hd}/sites" ] || [ -L "${_hd}/sites" ] \
    || [ ! -f "${_hd}/drush.yml" ] || [ -L "${_hd}/drush.yml" ] \
    || [ "$(cat "${_mark}" 2>/dev/null)" != "${_sum}" ]; then
    _need=YES
  fi
  [ "${_need}" = "YES" ] || return 0
  [ -d /var/backups/ltd/.aliases ] || mkdir -p /var/backups/ltd/.aliases
  chmod 0700 /var/backups/ltd/.aliases
  rm -f "${_mark}"
  _ltd_in_real_dir "${_hd}" chattr -i . 2>/dev/null
  chage -M 99999 "${_acct}" &> /dev/null
  _ltd_alias_store_rebuild "${_acct}" own
  _rc=$?
  chage -M 90 "${_acct}" &> /dev/null
  _ltd_in_real_dir "${_hd}" chattr +i . 2>/dev/null
  if [ "${_rc}" -eq 0 ]; then
    echo "${_sum}" > "${_mark}"
    echo "Drush 9+ alias store rebuilt for ${_acct}"
  else
    _ltd_notice "platform-aliasstore-${_acct}" \
      "Drush 9+ alias store for ${_acct} not rebuilt" \
      "$(_ltd_alias_store_why "${_rc}"); retried on the next pass"
  fi
}
#
# The alias copies above are made before _enable_chattr, and on the first pass
# of every release serial _enable_chattr resets ~/.drush (the whole directory
# on a hosted system) -- so a new account, and every account after an update,
# had no @alias for Drush until the next pass. $1 = YES when this pass's
# _enable_chattr ran that reset (its own test: no stamp for this serial): the
# copies are redone onto the reset tree, with ~/.drush opened only around the
# write. A platform account's Drush 9+ store is checked every pass, and
# ~/.drush is opened only when it has to be rebuilt.
_ltd_drush_store_after_reset() {
  local _rst="${1}"
  local _hd="/home/${_usrLtd}/.drush"
  [ -e "/home/${_USER}.ftp/users/${_usrLtd}" ] || return 0
  getent passwd "${_usrLtd}" > /dev/null 2>&1 || return 0
  [ -d "${_hd}" ] && [ ! -L "${_hd}" ] || return 0
  # the flag from inside the real directory, never by its name (a name the
  # login can swap for a hard link while its home is open)
  if [ "${_rst}" = "YES" ]; then
    _ltd_in_real_dir "${_hd}" chattr -i . 2>/dev/null
    _manage_sec_user_drush_aliases
    _ltd_in_real_dir "${_hd}" chattr +i . 2>/dev/null
  fi
  if [ "${_LTD_PLATFORM_ACCT}" = "YES" ]; then
    _ltd_platform_alias_store "${_usrLtd}" "${_rst}"
  fi
}
#
# Add user if not exists.
_add_user_if_not_exists() {
  _usrLtdTest=${_usrLtd//[^a-z0-9]/}
  if [ ! -z "${_usrLtdTest}" ]; then
    _ID_EXISTS=$(getent passwd ${_usrLtd} 2>&1)
    _ID_SHELLS=$(id -nG ${_usrLtd} 2>&1)
    echo "_ID_EXISTS is == ${_ID_EXISTS} == at _add_user_if_not_exists"
    echo "_ID_SHELLS is == ${_ID_SHELLS} == at _add_user_if_not_exists"
    if [ -z "${_ID_EXISTS}" ]; then
      echo "We will create user == ${_usrLtd} =="
      _ok_create_user
      _manage_sec_user_drush_aliases
      _enable_chattr ${_usrLtd}
      _ltd_drush_store_after_reset YES
    elif [[ "${_ID_EXISTS}" =~ "${_usrLtd}" ]] \
      && [[ " ${_ID_SHELLS} " == *" ltd-shell "* ]]; then
      echo "We will update user == ${_usrLtd} =="
      _disable_chattr ${_usrLtd}
      _ltd_in_real_dir "/home/${_usrLtd}" _ltd_rm_glob_own_here \
        "$(_acct_walk_uids "${_usrLtd%%.*}" || echo 0),$(id -u -- "${_usrLtd}" 2> /dev/null || echo 0)" \
        drush-backups
      _usrTmp="/home/${_usrLtd}/.tmp"
      _desymlink_planted "${_usrTmp}"
      _ltd_dot_dir "${_usrTmp}" 02755 "${_usrLtd}:$(_acct_group "${_usrLtd}")"
      _ltd_in_real_dir "${_usrTmp}" _ltd_age_out_here "${_usrLtd}"
      _ok_update_user
      _ltdRst=NO
      [ ! -L "/home/${_usrLtd}/.drush" ] \
        && [ -e "/home/${_usrLtd}/.drush/.ctrl.${_tRee}.${_xSrl}.pid" ] || _ltdRst=YES
      _enable_chattr ${_usrLtd}
      _ltd_drush_store_after_reset "${_ltdRst}"
    fi
  fi
}
#
# Manage Access Paths.
_manage_sec_access_paths() {
#for _Domain in `find ${_Client}/ -maxdepth 1 -mindepth 1 -type l -printf %P\\n | sort`
for _Domain in `find ${_Client}/ -maxdepth 1 -mindepth 1 -type l | sort`; do
  _rawDom=$(echo ${_Domain} | cut -d'/' -f7 | awk '{ print $1}' 2>&1)
  # Both values land inside single quotes in the root-written /etc/lshell.conf:
  # a quote or backslash would close the string and inject shell-confinement
  # policy. _sanitize_string is wrong here -- its class strips '/' too.
  _rawDom=${_rawDom//[^a-zA-Z0-9.-]/}
  _STATIC_FILES="${_pthParentUsr}/static/files/${_rawDom}.files/"
  _STATIC_PRIVATE="${_pthParentUsr}/static/files/${_rawDom}.private/"
  _NEW_STATIC_FILES="${_pthParentUsr}/static/files/${_rawDom}/"
  _PATH_DOM="$(readlink -n "${_Domain}")"
  _PATH_DOM=${_PATH_DOM//[^a-zA-Z0-9._\/-]/}
  # Drupal (and Backdrop) sites only. A Grav capsule or a Textpattern site
  # directory is the whole codebase, so a per-client sub-account reaching it
  # would hold full code and database access there, against the files-only
  # policy these accounts have. Skip such a link and drop it, so neither the
  # lshell path nor the SFTP tree can traverse it (provision no longer
  # creates them; this converges boxes that still carry one).
  if [ -n "${_PATH_DOM}" ] && [ -d "${_PATH_DOM}" ] \
    && [ ! -f "${_PATH_DOM}/settings.php" ] \
    && { { [ -f "${_PATH_DOM}/bin/grav" ] && [ -f "${_PATH_DOM}/system/defines.php" ]; } \
      || { [ -f "${_PATH_DOM}/public/index.php" ] && [ -d "${_PATH_DOM}/admin" ]; }; }; then
    echo "Skipping non-Drupal site ${_Domain} at ${_Client}"
    # the client dir is oN's: the link goes only from inside the real
    # directory, never through a client dir swapped for a link meanwhile
    _ltd_in_real_dir "${_Client}" _desymlink_planted "./${_Domain##*/}"
    continue
  fi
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
  _MNT_STATIC_FILES="${_mntPoint}/files/${_USER}/static/files/${_rawDom}/"
#   echo "_ALLD_DIR is == ${_ALLD_DIR} == at _manage_sec_access_paths"
#   echo "_rawDom is == ${_rawDom} == at _manage_sec_access_paths"
#   echo "_STATIC_FILES is == ${_STATIC_FILES} == at _manage_sec_access_paths"
#   echo "_STATIC_PRIVATE is == ${_STATIC_PRIVATE} == at _manage_sec_access_paths"
#   echo "_NEW_STATIC_FILES is == ${_NEW_STATIC_FILES} == at _manage_sec_access_paths"
#   echo "_PATH_DOM is == ${_PATH_DOM} == at _manage_sec_access_paths"
#   [ -n "${_mntPoint}" ] && echo "_mntPoint is == ${_mntPoint} == at _manage_sec_access_paths"
#   [ -n "${_mntPoint}" ] && echo "_MNT_STATIC_FILES is == ${_MNT_STATIC_FILES} == at _manage_sec_access_paths"
  [ -n "${_mntPoint}" ] && _ALLD_DIR="${_ALLD_DIR}, '${_PATH_DOM}', '${_STATIC_FILES}', '${_STATIC_PRIVATE}', '${_NEW_STATIC_FILES}', '${_MNT_STATIC_FILES}'"
  [ -z "${_mntPoint}" ] && _ALLD_DIR="${_ALLD_DIR}, '${_PATH_DOM}', '${_STATIC_FILES}', '${_STATIC_PRIVATE}', '${_NEW_STATIC_FILES}'"
  if [ -e "${_PATH_DOM}" ]; then
    _ALLD_NUM=$(( _ALLD_NUM += 1 ))
  fi
  echo Done for ${_Domain} at ${_Client}
done
}
#
# Sub-account name for one client directory. The pass that creates the accounts
# and the collision scan below must read a client directory identically, or the
# scan would clear a name the pass then collides on -- so both go through here.
_ltd_name_from_client_dir() {
  local _dir="${1}"
  local _nam=""
  _nam=$(echo "${_dir}" | cut -d'/' -f6 | awk '{ print $1}' 2>&1)
  _nam=${_nam//[^a-zA-Z0-9]/}
  _nam=$(echo -n "${_nam}" | tr A-Z a-z 2>&1)
  printf '%s\n' "${_nam}"
}
_manage_sec_platform() {
  local _client=""
  local _cdir=""
  local _nam=""
  local _acct=""
  local _roots=""
  local _r=""
  local _granted=""
  local _on=""
  local _ex=""
  local _listed=0
  local _nosite=""
  local _nodir=""
  local _ftpv=""
  local _devv=""
  _ltd_status_dir
  # the main login's view: every platform account of the instance, with the
  # names only the owner of every site may see
  _ftpv=$(_ltd_status_tmp)
  {
    echo "Platform developer logins of ${_USER}, $(date '+%Y-%m-%d %H:%M %Z')"
    echo "(the worker refreshes this every three minutes)"
  } > "${_ftpv}"
  for _client in ${_LTD_PLATFORM_CLIENTS}; do
    _client=${_client//[^a-zA-Z0-9._-]/}
    [ -n "${_client}" ] || continue
    _listed=$(( _listed + 1 ))
    _cdir="${_pthParentUsr}/clients/${_client}"
    if [ ! -d "${_cdir}" ] || [ -L "${_cdir}" ]; then
      _ltd_notice "platform-noclient-${_USER}-${_client}" \
        "platform account for ${_USER}: no client directory ${_cdir}" \
        "listed in _LTD_PLATFORM_CLIENTS; nothing granted"
      {
        echo
        echo "Client ${_client}: enabled by your host, but no developer login exists:"
        echo "  the client owns no Drupal or Backdrop site (or no such client)."
      } >> "${_ftpv}"
      _nam=$(_ltd_name_from_client_dir "${_cdir}")
      [ -n "${_nam}" ] && _nodir="${_nodir} ${_USER}.${_nam}${_LTD_PLATFORM_SUFFIX}"
      continue
    fi
    _nam=$(_ltd_name_from_client_dir "${_cdir}")
    [ -n "${_nam}" ] || continue
    # the reserved token: a hyphen no client directory can produce
    # (_ltd_name_from_client_dir keeps [a-zA-Z0-9] only), inside the oN.
    # namespace the standby hold and the reaper's shape both recognise. The
    # duplicate-section collapse is a safety net, never a naming scheme.
    _acct="${_USER}.${_nam}${_LTD_PLATFORM_SUFFIX}"
    if [ "${#_acct}" -gt 32 ]; then
      _ltd_notice "platform-toolong-${_acct}" \
        "platform account name ${_acct} is longer than 32 characters" \
        "shorten the client directory name; nothing granted"
      {
        echo
        echo "Client ${_client}: enabled by your host, but the login name ${_acct}"
        echo "  would be longer than 32 characters; a shorter client name is needed."
      } >> "${_ftpv}"
      continue
    fi
    _LTD_REFUSED_FILE=$(_ltd_status_tmp)
    _roots=$(_ltd_platform_roots "${_cdir}" "${_acct}")
    _usrLtd="${_acct}"
    _Client="${_cdir}"
    echo "_usrLtd is == ${_usrLtd} == at _manage_sec_platform"
    _ALLD_NUM="0"
    _ALLD_CTL="1"
    _ALLD_DIR="'${_cdir}', '/opt/user/gems/${_acct}'"
    cd ${_cdir}
    _manage_sec_access_paths
    _granted=""
    for _r in ${_roots}; do
      _ALLD_DIR="${_ALLD_DIR}, '${_r}'"
      _granted="${_granted} ${_r}"
    done
    if [ -n "${_granted}" ]; then
      _LTD_EXTRA_STANZA="allowed : + [${_LTD_PLATFORM_TOOLS}, ${_LTD_PLATFORM_SELF}]
allowed_shell_escape : + [${_LTD_PLATFORM_TOOLS}]"
    else
      _LTD_EXTRA_STANZA="allowed : + [${_LTD_PLATFORM_SELF}]"
    fi
    if [ "${_ALLD_NUM}" -ge "${_ALLD_CTL}" ]; then
      # kept only while the client has a site to reach: an account left in
      # place without its section would fall to the group policy
      _on="${_on} ${_acct}"
      _LTD_PLATFORM_ACCT=YES
      _add_user_if_not_exists
      _LTD_PLATFORM_ACCT=NO
      if getent passwd "${_acct}" > /dev/null 2>&1; then
        _ltd_platform_farm "${_acct}" "${_granted}"
        _ltd_platform_window "${_acct}" "${_granted}"
        _ltd_platform_cli_copies "${_acct}" "${_cdir}" "${_granted}"
        _devv=$(_ltd_status_tmp)
        _ltd_platform_report "${_acct}" "${_client}" "${_cdir}" "${_granted}" \
          "${_LTD_REFUSED_FILE}" dev > "${_devv}"
        _ltd_status_put "${_acct}" "${_devv}"
        {
          echo
          _ltd_platform_report "${_acct}" "${_client}" "${_cdir}" "${_granted}" \
            "${_LTD_REFUSED_FILE}" full | grep -v '^#'
        } >> "${_ftpv}"
      fi
      echo "Done platform account ${_acct} for ${_cdir}: ${_granted:-no qualifying platform}"
    else
      _nosite="${_nosite} ${_acct}"
      {
        echo
        echo "Client ${_client}: enabled by your host, but no developer login is kept:"
        echo "  none of the client's sites is a Drupal or Backdrop site this pass can"
        echo "  reach (a login that existed is retired until one is)."
      } >> "${_ftpv}"
    fi
    rm -f "${_LTD_REFUSED_FILE}"
    _LTD_REFUSED_FILE=""
    _usrLtd=
    _ALLD_DIR=
    _LTD_EXTRA_STANZA=
  done
  for _ex in $(getent passwd | cut -d: -f1 | grep "^${_USER}\..*${_LTD_PLATFORM_SUFFIX}$"); do
    case " ${_on} " in
      *" ${_ex} "*) continue ;;
    esac
    case " ${_nosite} " in
      *" ${_ex} "*) _ltd_platform_retire "${_ex}" "its client has no Drupal or Backdrop site this pass can reach" ;;
      *)
        case " ${_nodir} " in
          *" ${_ex} "*) _ltd_platform_retire "${_ex}" "its client directory is gone or is a link" ;;
          *) _ltd_platform_retire "${_ex}" ;;
        esac
        ;;
    esac
  done
  if [ "${_listed}" -gt 0 ]; then
    _ltd_status_put "${_USER}.ftp" "${_ftpv}"
  else
    rm -f "${_ftpv}" "${_LTD_STATUS_DIR}/${_USER}.ftp"
  fi
}
#
# Two client directories that differ only in punctuation, case or a trailing
# word collapse to ONE sub-account name, and both halves of the pass then emit
# a stanza for it -- which the strict parser refuses, taking every shell on the
# box down with it. The render side now collapses the repeat and the publish
# side fails closed, so the box stays up; what remains is one account serving
# two clients, and only renaming a client directory undoes that.
#
# Report it, never repair it here. Renaming the account would invalidate a login
# the client already holds, dropping one would be an outage of its own, and
# which of the two directories is the newcomer is not knowable from the listing
# -- so the repair is the operator's, and this makes it visible and durable.
_ltd_collision_scan() {
  local _dir=""
  local _nam=""
  local _dup=""
  local _hits=""
  _dup=$(find ${_pthParentUsr}/clients/ -maxdepth 1 -mindepth 1 -type d 2>/dev/null \
    | sort | while read -r _dir; do
        _nam=$(_ltd_name_from_client_dir "${_dir}")
        [ -n "${_nam}" ] && echo "${_nam}"
      done | sort | uniq -d)
  [ -n "${_dup}" ] || return 0
  while read -r _nam; do
    [ -n "${_nam}" ] || continue
    _hits=$(find ${_pthParentUsr}/clients/ -maxdepth 1 -mindepth 1 -type d 2>/dev/null \
      | sort | while read -r _dir; do
          [ "$(_ltd_name_from_client_dir "${_dir}")" = "${_nam}" ] && echo "${_dir}"
        done | tr '\n' ' ')
    _ltd_notice "collide-${_USER}.${_nam}" \
      "client directories collapse to one sub-account ${_USER}.${_nam}" \
      "shared by: ${_hits}-- rename one client so the names differ by more than punctuation or case; until then the LAST directory listed owns both the shell paths and ~/sites, and the others are unreachable through that account"
  done <<< "${_dup}"
}
#
# Manage Secondary Users.
_manage_sec() {
_ltd_collision_scan
for _Client in `find ${_pthParentUsr}/clients/ -maxdepth 1 -mindepth 1 -type d | sort`; do
  _usrLtd=$(_ltd_name_from_client_dir "${_Client}")
  if [ ! -z "${_usrLtd}" ]; then
    _usrLtd="${_USER}.${_usrLtd}"
    echo "_usrLtd is == ${_usrLtd} == at _manage_sec"
    _ALLD_NUM="0"
    _ALLD_CTL="1"
    _ALLD_DIR="'${_Client}', '/opt/user/gems/${_usrLtd}'"
    cd ${_Client}
    _manage_sec_access_paths
    # _ALLD_DIR="${_ALLD_DIR}, '/home/${_usrLtd}'"
    if [ "${_ALLD_NUM}" -ge "${_ALLD_CTL}" ]; then
      _add_user_if_not_exists
      echo Done for ${_Client} at ${_pthParentUsr}
    else
      echo Empty ${_Client} at ${_pthParentUsr} - deleting now
      if [ -e "${_Client}" ]; then
        rmdir ${_Client}
      fi
    fi
  fi
  _usrLtd=
  _ALLD_DIR=
done
}
#
# The instance's own .tmp and .drush on a PHP-CLI change: the CLI keeps no
# php.ini there (its version's global ini applies, the temp paths come from
# TMPDIR), only the directories and the release serial's stamp.
_php_cli_local_dirs_update() {
  if [ ! -z "${1}" ]; then
    _DRUSH_FILE="${_dscUsr}/tools/drush/${1}"
  else
    _DRUSH_FILE="${_dscUsr}/tools/drush/drush.php"
  fi
  _U_HD="${_dscUsr}/.drush"
  _U_TP="${_dscUsr}/.tmp"
  if [ ! -e "${_DRUSH_FILE}" ]; then
    return 1  # Exit the function but continue the script
  fi
  # oN owns /data/disk/oN, so .tmp and .drush (never a link in BOA's own
  # layout) can be swapped for a link at any time: a link takes the rebuild,
  # which strips it; the age sweep never resolves a path through a name
  # (bare path, -execdir); owners change by name only with chown -h; every
  # other remove and write, the stamp included, happens inside the real
  # directory
  if [ -L "${_U_HD}" ] || [ -L "${_U_TP}" ] \
    || [ ! -d "${_U_TP}" ] \
    || [ ! -e "${_U_HD}/.ctrl.${_tRee}.${_xSrl}.pid" ]; then
    _desymlink_planted "${_U_TP}" "${_U_HD}"
    mkdir -p ${_U_TP} ${_U_HD}
    if _ltd_in_real_dir "${_U_TP}" _ltd_own_dir_here "${_USER}:${_usrGroup}" 755 YES \
      && _ltd_in_real_dir "${_U_HD}" _ltd_own_dir_here "${_USER}:${_usrGroup}" 755 NO; then
      _ltd_in_real_dir "${_U_HD}" _ltd_drush_stamp_put "${_USER}"
    else
      echo "ALERT: ${_U_TP} or ${_U_HD} is not ${_USER}'s own directory; left as it was"
    fi
  fi
}
# $1 = the CLI directory (/opt/phpNN/bin) the account's cli.info resolved
# to; prints the directory the control panel's own command line (aegir.sh,
# the dispatcher) runs on: $1 when the floor is off, when the version is
# not below it, or when the panel still carries path_alias_cache (pinned
# to 5.6 below, a newer CLI breaks such platforms); otherwise the lowest
# installed version at or above the floor. The account's own pins (the
# drush shebangs, the launcher default, cli.info) are never raised.
_ltd_hm_cli_bin() {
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
  _c=$(_ltd_read_in "${_dscUsr}/.drush" hostmaster.alias.drushrc.php 2>/dev/null \
    | grep "'root'" | head -n 1 | cut -d"'" -f4)
  if [ -n "${_c}" ] && [ -e "${_c}/modules/path_alias_cache" ]; then
    echo "${_d}"
    return 0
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
# Update PHP-CLI for Drush.
_php_cli_drush_update() {
  if [ ! -z "${1}" ]; then
    _DRUSH_FILE="${_dscUsr}/tools/drush/${1}"
  else
    _DRUSH_FILE="${_dscUsr}/tools/drush/drush.php"
  fi
  if [ ! -e "${_DRUSH_FILE}" ]; then
    return 1  # Exit the function but continue the script
  fi
  _T_CLI=/foo/bar
  case "${_T_CLI_VRN}" in
    8.6|8.5|8.4|8.3|8.2|8.1|8.0|7.4|7.3|7.2|7.1|7.0|5.6)
      if [ -x "/opt/php${_T_CLI_VRN/./}/bin/php" ]; then
        _T_CLI="/opt/php${_T_CLI_VRN/./}/bin"
        # tools/drush is oN's: the shebang is edited inside the real
        # directory, and only on a regular file (sed -i through a link
        # would put a copy of its target in its place)
        _ltd_in_real_dir "${_dscUsr}/tools/drush" _ltd_sed_here \
          "${_DRUSH_FILE##*/}" "s/^#\!\/.*/#\!\/opt\/php${_T_CLI_VRN/./}\/bin\/php/g"
      fi
      ;;
  esac
  if [ -x "${_T_CLI}/php" ]; then
    # The dispatcher alone runs on the account's version raised to the
    # control panel floor (_ltd_hm_cli_bin): the shebangs above and the
    # launcher default below stay on the account's own value, so a tenant's
    # drush keeps its PHP. log/hm.cli.txt names what the panel runs on.
    _T_HM_CLI=$(_ltd_hm_cli_bin "${_T_CLI}")
    _T_HM_VRN="${_T_HM_CLI#/opt/php}"
    _T_HM_VRN="${_T_HM_VRN%%/*}"
    [ -n "${_T_HM_VRN}" ] && _T_HM_VRN="${_T_HM_VRN:0:1}.${_T_HM_VRN:1:1}"
    _ltd_put_in "${_dscUsr}/log" hm.cli.txt "${_T_HM_VRN:-${_T_CLI_VRN}}"
    #_DRUSH_HOSTING_TASKS_CMD="/usr/bin/drush @hostmaster hosting-tasks --force"
    _DRUSH_HOSTING_DISPATCH_CMD="${_T_HM_CLI}/php ${_dscUsr}/tools/drush/drush.php @hostmaster hosting-dispatch"
    # aegir.sh sits in oN's own home: put in place as a fresh file inside the
    # real directory, never through a link at the name
    _ltd_in_real_dir "${_dscUsr}" _ltd_aegir_sh_put "$(echo -e "#!/bin/bash\n\nPATH=.:${_T_HM_CLI}:/usr/sbin:/usr/bin:/sbin:/bin\n \
      \n${_DRUSH_HOSTING_DISPATCH_CMD} \
      \ntouch ${_dscUsr}/${_USER}-task.done" | fmt -su -w 2500)"
    # The shebang pin on drush.php is bypassed whenever the drush 8 finder
    # runs: it execs drush.launcher, which re-selects PHP via `which php`.
    # The launcher also cannot run at all via its stock `env sh` shebang,
    # because /bin/sh is websh, which refuses user-area scripts. Run it
    # under bash and default its native DRUSH_PHP to the pin -- default,
    # not override: websh exports DRUSH_PHP per invocation from the
    # static/control files (cli.info + instant phpNN.info switches), and
    # that runtime choice must always win over the baked pin.
    _DRUSH_LNCH="${_dscUsr}/tools/drush/drush.launcher"
    if [ -e "${_DRUSH_LNCH}" ]; then
      # One edit, put back as one file: a Drush started meanwhile finds the
      # old default or the new one, never a launcher without it.
      _ltd_in_real_dir "${_dscUsr}/tools/drush" _ltd_sed_here drush.launcher \
        "1s/^#\!.*/#\!\/bin\/bash/"$'\n'"/^export DRUSH_PHP=/d"$'\n'"1a export DRUSH_PHP=\"\${DRUSH_PHP:-${_T_CLI}/php}\""
    fi
  fi
  _ltd_ctrl_rm '.ctrl.cli.*.pid'
  _ltd_ctrl_stamp ".ctrl.cli.${_T_CLI_VRN}.${_xSrl}.pid" "${_T_CLI_VRN}"
  # the floor's own stamp: a changed floor rewrites aegir.sh on the next
  # pass, with cli.info unchanged
  _ltd_ctrl_rm '.ctrl.hmcli.*.pid'
  _ltd_ctrl_stamp ".ctrl.hmcli.${_T_HM_VRN:-${_T_CLI_VRN}}.${_xSrl}.pid" "${_T_HM_VRN:-${_T_CLI_VRN}}"
}

#
# Set default FPM workers.
_satellite_default_fpm_workers() {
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
  if [ -e "/root/.dev.server.cnf" ]; then
    echo "DEBUG: _L_PHP_FPM_WORKERS is ${_L_PHP_FPM_WORKERS}" >>/var/backups/ltd/log/users-${_NOW}.log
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

  if [ -e "/root/.dev.server.cnf" ]; then
    echo "DEBUG: _PHP_FPM_TIMEOUT is ${_PHP_FPM_TIMEOUT}" >>/var/backups/ltd/log/users-${_NOW}.log
  fi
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
# The per-vhost cap on in-flight anonymous page renders (the nginx zone
# boa_perhost_anon) follows the account's PHP pool: 1.5 x the largest
# pm.max_children its pool files carry, kept between 64 and 300. The vhost
# render reads it from this file unless the instance sets the provision option
# nginx_perhost_anon_conn; with no file it keeps the fixed 100. Written only
# when the value changes, atomically, readable by the account's render.
_perhost_anon_cap_write() {
  local _u="$1" _pf _n _max _cap _file
  _max=0
  for _pf in /opt/php*/etc/pool.d/"${_u}".conf /opt/php*/etc/pool.d/"${_u}".[0-9]*.conf; do
    [ -f "${_pf}" ] || continue
    _n=$(sed -n 's/^pm\.max_children[[:space:]]*=[[:space:]]*\([0-9][0-9]*\).*/\1/p' "${_pf}" | head -n 1)
    if [ -n "${_n}" ] && [ "${_n}" -gt "${_max}" ]; then
      _max="${_n}"
    fi
  done
  [ "${_max}" -ge 1 ] || return 0
  _cap=$(( (_max * 3 + 1) / 2 ))
  [ "${_cap}" -lt 64 ] && _cap=64
  [ "${_cap}" -gt 300 ] && _cap=300
  _file="/data/conf/${_u}_perhost_anon_conn.txt"
  if [ -f "${_file}" ] && [ "$(cat "${_file}" 2> /dev/null)" = "${_cap}" ]; then
    return 0
  fi
  [ -d /data/conf ] || return 0
  echo "${_cap}" > "${_file}.new" \
    && chmod 644 "${_file}.new" \
    && mv -f "${_file}.new" "${_file}"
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
# Tune FPM workers.
_satellite_tune_fpm_workers() {
  _satellite_default_fpm_workers

  _LIM_FPM="${_L_PHP_FPM_WORKERS}"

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

  if [ ! -z "${_CLIENT_CORES}" ] && [ "${_CLIENT_CORES}" -ge 1 ]; then
    _ltd_cores_now "${_dscUsr}"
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

  if [ -e "/root/.dev.server.cnf" ]; then
    echo "DEBUG: _LIM_FPM is ${_LIM_FPM}" >>/var/backups/ltd/log/users-${_NOW}.log
    echo "DEBUG: _PHP_FPM_WORKERS is ${_PHP_FPM_WORKERS}" >>/var/backups/ltd/log/users-${_NOW}.log
    echo "DEBUG: _CHILD_MAX_FPM is ${_CHILD_MAX_FPM}" >>/var/backups/ltd/log/users-${_NOW}.log
    echo "DEBUG: _FPM_MEM_LIMIT is ${_FPM_MEM_LIMIT}" >>/var/backups/ltd/log/users-${_NOW}.log
  fi
}

#
# True when PHP $1's FPM ini loads New Relic (its extension line). Without it
# PHP has no newrelic.* settings, so a pool line naming one fails in every new
# worker, and the master logs each failure. The line alone decides, the module
# file not: the ini enables New Relic for every pool, and the pass that adds
# the line links the module later, so the pools keep New Relic off from then.
_newrelic_in_ini() {
  [ -f "/opt/php$1/etc/php$1.ini" ] \
    && grep -q "^extension=newrelic\.so[[:space:]]*$" "/opt/php$1/etc/php$1.ini"
}
#
# A reload of PHP version $1 (its digits) the account's pool files are owed,
# recorded before a pool file is put in place or removed: a pass cut off
# between that and its reload leaves a file the running master never read,
# and the next pass, which finds the file as it would write it, has nothing
# else to tell it by while the pool's socket is up. Cleared by the reload
# (_ltd_fpm_reload); one a cut-off pass left is made by the next
# (_ltd_fpm_owed_reload).
_ltd_fpm_owe() {
  mkdir -p /var/backups/ltd/fpmcore && chmod 700 /var/backups/ltd/fpmcore
  : > "/var/backups/ltd/fpmcore/${_USER}.fpm-owed.${1}"
}
# A reload of PHP version $1 not made: its FPM config fails the test, or another
# version still serves a socket of its pools ($2 = what the test printed). The
# reload stays owed, so the next pass tries it again, and each version is
# reported once a pass, by its first error line.
_ltd_fpm_refused() {
  local _l _w="its config test fails"
  _ltd_fpm_owe "${1}"
  case " ${_ltdFpmRefused:-} " in
    *" ${1} "*) return 0 ;;
  esac
  _ltdFpmRefused="${_ltdFpmRefused:-}${1} "
  _l=$(printf '%s\n' "${2}" | grep -m1 'ERROR:' | sed -E 's/^\[[^]]*\][[:space:]]*//')
  [ -n "${_l}" ] || _l=$(printf '%s\n' "${2}" | grep -m1 '[^[:space:]]')
  case "${_l}" in
    *" still serves "*) _w="another PHP version still serves a pool's socket" ;;
  esac
  _ltd_notice "fpm-reload-refused-${1}" \
    "PHP ${1:0:1}.${1:1:1} FPM was not reloaded: ${_w}" \
    "${_l:-the test printed nothing}; its running master keeps the config it read, the reload is owed to the next pass"
}
# The PHP version (its digits) whose PHP-FPM master serves the unix socket
# $1, read from the listening process's binary, also one a rebuild replaced
# ("(deleted)"); nothing when none does. /var/run is /run; $2 = what ss printed,
# when the caller has it.
_ltd_fpm_sock_ver() {
  local _pid _exe
  for _pid in $(printf '%s\n' "${2:-$(ss -xlpn 2> /dev/null)}" \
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
# PHP-FPM's own test of version $1's config; what it prints is the output.
_ltd_fpm_test() {
  [ -x "/opt/php${1}/sbin/php-fpm" ] || return 0
  "/opt/php${1}/sbin/php-fpm" -t --fpm-config "/opt/php${1}/etc/php${1}-fpm.conf" \
    -c "/opt/php${1}/etc/php${1}.ini" 2>&1 9>&-
}
# The pools in PHP version $1's pool.d, any account's, whose socket another
# version's master serves, a line each as the init script's configtest prints
# them (an older script does not look): version $1's master would end on a
# reload.
_ltd_fpm_socks_held() {
  local _p _w _ss
  _ss=$(ss -xlpn 2> /dev/null)
  [ -n "${_ss}" ] || return 0
  for _p in "/opt/php${1}/etc/pool.d/"*.conf; do
    _p="${_p##*/}"
    _p="${_p%.conf}"
    # a pool named after its version has a socket no other version uses
    case "${_p}" in *".${1}"|*.[cu]"${1}"|"www${1}") continue ;; esac
    [ -S "/run/${_p}.fpm.socket" ] || continue
    _w=$(_ltd_fpm_sock_ver "/run/${_p}.fpm.socket" "${_ss}")
    [ -n "${_w}" ] && [ "${_w}" != "${1}" ] \
      && echo "ERROR: [pool ${_p}] /opt/php${_w}/sbin/php-fpm still serves /run/${_p}.fpm.socket"
  done
  return 0
}
# What PHP version $1's reload would be refused for although PHP-FPM's own test
# passes, once version $3 has let pool $2 go, a line each; true when there is
# nothing: a pool's socket another version serves, and a user or group a pool
# names that does not exist, which that test sees only from PHP 8.3 on (the init
# script's configtest; only such lines of it count, as an older script's fails
# for reasons of its own). The socket of pool $2 does not count, whatever
# program holds it too (one a site started can), nor that of a pool whose file
# went from version $3 to version $1 before: the same reload of version $3 lets
# it go.
_ltd_fpm_init_test() {
  local _l _s _r=0
  while IFS= read -r _l; do
    case "${_l}" in
      *" still serves /run/${2}.fpm.socket") continue ;;
      "ERROR: [pool "*"/opt/php${3}/sbin/php-fpm still serves /run/"*".fpm.socket")
        _s="${_l##* /run/}"
        _s="${_s%.fpm.socket}"
        [ -e "/opt/php${1}/etc/pool.d/${_s}.conf" ] \
          && [ ! -e "/opt/php${3}/etc/pool.d/${_s}.conf" ] && continue
        ;;
      "ERROR: [pool "*" still serves "*|"ERROR: [pool "*" does not exist ("*) ;;
      *) continue ;;
    esac
    printf '%s\n' "${_l}"
    _r=1
  done < <(_ltd_fpm_socks_held "${1}"
    [ -e "/etc/init.d/php${1}-fpm" ] && service "php${1}-fpm" configtest 2>&1 9>&-)
  return "${_r}"
}
# PHP version $1 reloaded for the account's pool files: the init script sends
# the reload whenever the master's pid file is there, and a master that is not
# running reads every pool file when it starts, so the owed record goes. A
# reload makes the master read every pool file again, and a config that fails
# its test ends it: such a reload is never sent, or is refused by the init
# script, and the running master keeps serving on what it read
# (_ltd_fpm_refused). Nor is it sent while another version serves the socket of
# a pool in this one's pool.d, any account's: it would end the master. A move
# sees to that first (_ltd_fpm_let_go); a pass cut off in one can leave such a
# file. A lock the caller holds on fd 9 is never handed to the master.
_ltd_fpm_reload() {
  local _out _p
  if [ -e "/etc/init.d/php${1}-fpm" ]; then
    _out=$(_ltd_fpm_socks_held "${1}")
    if [ -n "${_out}" ] || ! _out=$(_ltd_fpm_test "${1}"); then
      _ltd_fpm_refused "${1}" "${_out}"
      return 0
    fi
    if ! service "php${1}-fpm" reload &> /dev/null 9>&-; then
      # the init script refuses a reload on a config that fails its own test,
      # which also resolves the users and groups the pools name (PHP-FPM's
      # test above does that only from PHP 8.3 on), or on one changed since
      # the test above; it fails too with no master running. Its configtest
      # runs the same test, for the line to report.
      _p=$( { tr -dc '0-9' < "/run/php${1}-fpm.pid"; } 2> /dev/null )
      if [ -n "${_p}" ] && kill -0 "${_p}" 2> /dev/null; then
        _out=$(service "php${1}-fpm" configtest 2>&1 9>&-)
        _ltd_fpm_refused "${1}" "${_out}"
        return 0
      fi
    fi
  fi
  rm -f -- "/var/backups/ltd/fpmcore/${_USER}.fpm-owed.${1}"
}
# True once PHP version $2 may take the account's pool $1 (its single pool or
# its panel pool): no other version's master serves the pool's socket. Both keep
# one socket on every version, and a master that finds another one answering on
# a socket of its pools ends with all of them, so the pool's file goes into the
# new version's pool.d only after this. The version that serves the socket is
# reloaded without the pool's file and lets go once its workers end
# (process_control_timeout, 5 s): waited for, 10 s at most. One whose reload is
# refused even without that file goes on serving the pool, and the move is taken
# back: the file leaves the new version, the single pool's returns to the old
# one (the new one's or the one just made, when an earlier pass left the old
# one without: its next reload would drop the pool), and a later pass makes the
# move (the .fpm-move record, as the version asked for is already written down
# as the one in use; the panel pool is set up on every pass). A new version that
# would not take the pool up, as its config fails PHP-FPM's test or its reload
# would be refused (_ltd_fpm_init_test), does not get it: the old one is not
# asked to let go.
_ltd_fpm_let_go() {
  local _w _d _n _o _f _out _mv=NO _wt=0 _rec="/var/backups/ltd/fpmcore/${_USER}.fpm-move"
  _w=$(_ltd_fpm_sock_ver "/run/${1}.fpm.socket")
  [ -n "${_w}" ] && [ "${_w}" != "${2}" ] || return 0
  _d="/opt/php${_w}/etc/pool.d"
  _n="/opt/php${2}/etc/pool.d/${1}.conf"
  _o="/var/backups/ltd/fpmcore/${_USER}.fpm-owed.${_w}"
  if [ "${1}" = "${_USER}" ]; then
    mkdir -p "${_rec%/*}" && chmod 700 "${_rec%/*}"
    : > "${_rec}"
  fi
  if ! _out=$(_ltd_fpm_test "${2}") || ! _out=$(_ltd_fpm_init_test "${2}" "${1}" "${_w}"); then
    _ltd_fpm_refused "${2}" "${_out}"
  else
    if [ -e "${_d}/${1}.conf" ] || [ -L "${_d}/${1}.conf" ]; then
      _ltd_fpm_owe "${_w}"
      mv -f -- "${_d}/${1}.conf" "${_d}/.${1}.conf.moving"
      _mv=YES
    fi
    if [ -e "${_o}" ]; then
      # refused in this pass, with nothing changed since: not asked again
      case "${_mv} ${_ltdFpmRefused:-} " in
        "NO "*" ${_w} "*|"NO ${_w} "*) ;;
        *) _ltd_fpm_reload "${_w}" ;;
      esac
    fi
    while [ ! -e "${_o}" ] && [ "${_wt}" -lt 20 ] \
      && [ "$(_ltd_fpm_sock_ver "/run/${1}.fpm.socket")" = "${_w}" ]; do
      sleep 0.5
      _wt=$(( _wt + 1 ))
    done
    if [ "$(_ltd_fpm_sock_ver "/run/${1}.fpm.socket")" != "${_w}" ]; then
      rm -f -- "${_d}/.${1}.conf.moving"
      return 0
    fi
    # reloaded again with the files its folder holds from here on
    _ltd_fpm_owe "${_w}"
  fi
  if [ "${1}" = "${_USER}" ]; then
    if [ -e "${_d}/.${1}.conf.moving" ]; then
      mv -f -- "${_d}/.${1}.conf.moving" "${_d}/${1}.conf"
    elif [ ! -e "${_d}/${1}.conf" ]; then
      # the pool's only file, or the one just made for version $2
      for _f in "${_n}" "${_n%/*}/.${1}.conf.new"; do
        [ -e "${_f}" ] || continue
        mv -f -- "${_f}" "${_d}/${1}.conf"
        break
      done
    fi
  fi
  rm -f -- "${_d}/.${1}.conf.moving" "${_n}"
  echo "NOTE: ${_USER}: the pool ${1} stays on PHP ${_w}, which serves /run/${1}.fpm.socket; a later pass moves it to PHP ${2}"
  return 1
}
#
# PHP $1 does not load New Relic: the pool's newrelic.* lines go (arguments as
# for _disable_newrelic), which writes them back once it does.
_newrelic_pool_off() {
  _THIS_POOL_TPL="${4:-/opt/php$1/etc/pool.d/$2.conf}"
  if [ -e "${_THIS_POOL_TPL}" ] \
    && grep -q "^php_admin_value\[newrelic\." ${_THIS_POOL_TPL}; then
    echo "New Relic lines removed for $2: php$1 does not load New Relic"
    # a live pool file: its master owes a reload until one has read it
    [ "$3" = "1" ] && _ltd_fpm_owe "$1"
    sed -i "/^php_admin_value\[newrelic\./d" ${_THIS_POOL_TPL}
    wait
    [ "$3" = "1" ] && _ltd_fpm_reload "$1"
  fi
}
#
# Disable New Relic per Octopus instance. $1 = the version digits, $2 = the
# pool, $3 = 1 to reload its FPM after a change, $4 = the pool file to edit
# when it is not the live one (a pool being made aside).
_disable_newrelic() {
  _THIS_POOL_TPL="${4:-/opt/php$1/etc/pool.d/$2.conf}"
  if [ -e "${_THIS_POOL_TPL}" ]; then
    _CHECK_NEW_RELIC_KEY=$(grep "newrelic.enabled.*true" ${_THIS_POOL_TPL} 2>&1)
    if [[ "${_CHECK_NEW_RELIC_KEY}" =~ "newrelic.enabled" ]]; then
      echo "New Relic for $2 will be disabled because newrelic.info does not exist"
      [ "$3" = "1" ] && _ltd_fpm_owe "$1"
      sed -i "s/^php_admin_value\[newrelic.license\].*/php_admin_value\[newrelic.license\] = \"\"/g" ${_THIS_POOL_TPL}
      wait
      sed -i "s/^php_admin_value\[newrelic.enabled\].*/php_admin_value\[newrelic.enabled\] = \"false\"/g" ${_THIS_POOL_TPL}
      wait
      if [ "$3" = "1" ]; then
        [ -e "/etc/init.d/php$1-fpm" ] && [ "${_ltdNrOwn:-}" = "YES" ] && _ltdOwnFpm=YES
        _ltd_fpm_reload "$1"
      fi
    elif ! grep -q "^php_admin_value\[newrelic.enabled\]" ${_THIS_POOL_TPL}; then
      # a pool left without the lines while its PHP did not load New Relic
      # keeps it off now that it does: the ini enables it for every pool
      echo "New Relic for $2 disabled in php$1"
      [ "$3" = "1" ] && _ltd_fpm_owe "$1"
      sed -i "/^php_admin_value\[newrelic\./d" ${_THIS_POOL_TPL}
      wait
      echo "php_admin_value[newrelic.license] = \"\"" >> ${_THIS_POOL_TPL}
      echo "php_admin_value[newrelic.enabled] = \"false\"" >> ${_THIS_POOL_TPL}
      if [ "$3" = "1" ]; then
        [ -e "/etc/init.d/php$1-fpm" ] && [ "${_ltdNrOwn:-}" = "YES" ] && _ltdOwnFpm=YES
        _ltd_fpm_reload "$1"
      fi
    fi
  fi
}
#
# Enable New Relic per Octopus instance.
_enable_newrelic() {
  if [ "${_ltdNrSet:-}" = "YES" ]; then
    _LOC_NEW_RELIC_KEY="${_ltdNrUse}"
  else
    _LOC_NEW_RELIC_KEY=$(_ltd_ctrl_read newrelic.info)
    _LOC_NEW_RELIC_KEY=${_LOC_NEW_RELIC_KEY//[^0-9a-zA-Z]/}
    # a key is 40 characters: anything far longer is no key (one over 128 KiB
    # fails grep and sed as an argument, and the pool was reloaded every pass)
    [[ "${_LOC_NEW_RELIC_KEY}" =~ ^[0-9a-zA-Z]{1,64}$ ]] || _LOC_NEW_RELIC_KEY=""
    _LOC_NEW_RELIC_KEY=$(echo -n ${_LOC_NEW_RELIC_KEY} | tr -d "\n" 2>&1)
  fi
  if [ -z "${_LOC_NEW_RELIC_KEY}" ]; then
    _disable_newrelic $1 $2 $3 "$4"
  else
    _THIS_POOL_TPL="${4:-/opt/php$1/etc/pool.d/$2.conf}"
    if [ -e "${_THIS_POOL_TPL}" ]; then
      _CHECK_NEW_RELIC_TPL=$(grep "newrelic.license" ${_THIS_POOL_TPL} 2>&1)
      _CHECK_NEW_RELIC_KEY=$(grep "${_LOC_NEW_RELIC_KEY}" ${_THIS_POOL_TPL} 2>&1)
      if [[ "${_CHECK_NEW_RELIC_KEY}" =~ "${_LOC_NEW_RELIC_KEY}" ]]; then
        echo "New Relic integration is already active for $2"
      else
        [ "$3" = "1" ] && _ltd_fpm_owe "$1"
        if [[ "${_CHECK_NEW_RELIC_TPL}" =~ "newrelic.license" ]]; then
          echo "New Relic for $2 update with key ${_LOC_NEW_RELIC_KEY} in php$1"
          sed -i "s/^php_admin_value\[newrelic.license\].*/php_admin_value\[newrelic.license\] = \"${_LOC_NEW_RELIC_KEY}\"/g" ${_THIS_POOL_TPL}
          wait
          sed -i "s/^php_admin_value\[newrelic.enabled\].*/php_admin_value\[newrelic.enabled\] = \"true\"/g" ${_THIS_POOL_TPL}
          wait
        else
          echo "New Relic for $2 setup with key ${_LOC_NEW_RELIC_KEY} in php$1"
          echo "php_admin_value[newrelic.license] = \"${_LOC_NEW_RELIC_KEY}\"" >> ${_THIS_POOL_TPL}
          echo "php_admin_value[newrelic.enabled] = \"true\"" >> ${_THIS_POOL_TPL}
        fi
        if [ "$3" = "1" ]; then
          [ -e "/etc/init.d/php$1-fpm" ] && [ "${_ltdNrOwn:-}" = "YES" ] && _ltdOwnFpm=YES
          _ltd_fpm_reload "$1"
        fi
      fi
    fi
  fi
}
#
# Switch New Relic on or off per Octopus instance (arguments as for
# _disable_newrelic).
_switch_newrelic() {
  _isPhp="$1"
  _isPhp=${_isPhp//[^0-9]/}
  _isUsr="$2"
  _isUsr=${_isUsr//[^a-z0-9]/}
  _isRld="$3"
  _isRld=${_isRld//[^0-1]/}
  if [ ! -z "${_isPhp}" ] && [ ! -z "${_isUsr}" ] && [ ! -z "${_isRld}" ]; then
    if ! _newrelic_in_ini "${_isPhp}"; then
      _newrelic_pool_off $1 $2 $3 "$4"
    elif { [ "${_ltdNrSet:-}" = "YES" ] && [ -n "${_ltdNrUse}" ]; } \
      || { [ "${_ltdNrSet:-}" != "YES" ] && [ -e "${_dscUsr}/static/control/newrelic.info" ]; }; then
      _enable_newrelic $1 $2 $3 "$4"
    else
      _disable_newrelic $1 $2 $3 "$4"
    fi
  fi
}
#
# The web user's version stamp, inside the real ~/.drush: the record of the
# pool version the user was last set up for (FPM runs on its version's ini
# and the pool's own temp paths; the php.ini kept there is the placeholder
# above). While the directory is still immutable no name in it can change,
# so it is unlocked first. $1 = the pool's version digits (empty: none).
_ltd_web_stamp_put() {
  chattr -i . 2> /dev/null
  # unlocked for the owner change after this; _ltd_web_drush_lock relocks it.
  # Through a handle, never on the file a hard link at the name shares.
  [ -f ./php.ini ] && [ ! -L ./php.ini ] \
    && perl -e "${_ACCT_CHATTR_PL}" - ./php.ini 2> /dev/null
  # the placeholder older releases read as the web user being in place; a
  # link at the name goes first (unlink never follows it)
  [ -L ./php.ini ] && rm -f -- ./php.ini
  if [ ! -e ./php.ini ] && [ ! -L ./php.ini ]; then
    ( umask 0333
      printf '%s\n' "${_DRUSH_INI_PLACEHOLDER}" | dd of=./php.ini conv=excl status=none ) 2> /dev/null
  fi
  [ -n "${1}" ] || return 0
  rm -f -- ./.ctrl.php*
  _ltd_stamp_put ".ctrl.php${1}.${_xSrl}.pid" ""
  return 0
}
# The web user's ~/.drush locked again inside the real directory: the
# directory first, after which no name in it can change, then a regular
# placeholder php.ini, through a handle and only while it has a single link
# (the web user could put a hard link at the name before the lock).
_ltd_web_drush_lock() {
  chmod 550 .
  chattr +i . 2> /dev/null
  [ -f ./php.ini ] && [ ! -L ./php.ini ] \
    && perl -e "${_ACCT_CHATTR_PL}" + ./php.ini 2> /dev/null
  return 0
}
#
# A web user's update is held off only by a lock an update wrote: a regular
# root file with one link at .lock younger than an hour. Anything else at
# the name -- one the web user planted (the home is its own), a hard link
# to a file root owns included, or a lock an interrupted pass left -- is
# replaced by the update's own, so no planted name stops the upkeep for
# good. $1 = the web user's home.
_ltd_web_lock_held() {
  local _l="${1}/.lock"
  [ -f "${_l}" ] && [ ! -L "${_l}" ] \
    && [ "$(stat -c '%u %h' -- "${_l}" 2> /dev/null)" = "0 1" ] \
    && [ -n "$(find "${_l}" -maxdepth 0 -mmin -60 2> /dev/null)" ]
}
#
# Update web user.
_satellite_web_user_update() {
  _isTest="${_WEB}"
  _isTest=${_isTest//[^a-z0-9]/}
  if [ ! -z "${_isTest}" ] && [[ ! "${_WEB}" =~ ".ftp"($) ]]; then
    _T_HD="/home/${_WEB}/.drush"
    _T_TP="/home/${_WEB}/.tmp"
    _T_TS="/home/${_WEB}/.aws"
    if [ -d "/home/${_WEB}" ] && ! _ltd_web_lock_held "/home/${_WEB}"; then
      chattr -i /home/${_WEB}
      # /home/<user>.web is owned by the FPM user, so a compromised hosted site
      # can plant these names, and plant them again once they are stripped:
      # after the strip every write, mode and chattr inside ~/.drush happens
      # in the real directory, and the lock and the stamp are created
      # exclusively, never through a link at the name.
      _desymlink_planted "/home/${_WEB}/.drush" "/home/${_WEB}/.tmp" \
        "/home/${_WEB}/.aws" "/home/${_WEB}/.drush/php.ini"
      mkdir -p /home/${_WEB}/.{tmp,drush,aws}
      _ltd_in_real_dir "/home/${_WEB}" _ltd_stamp_put .lock ""
      _isTest="$1"
      _isTest=${_isTest//[^a-z0-9]/}
      if [ ! -z "${_isTest}" ]; then
        _T_PV=$1
      fi
      if [ -z "${_T_PV}" ] || [ ! -e "/opt/php${_T_PV}/etc/php${_T_PV}.ini" ]; then
        for e in 86 85 84 83 82 81 80 74 73 72 71 70 56; do
          if [ -e "/opt/php${e}/etc/php${e}.ini" ]; then
            _T_PV=${e}
            break
          fi
        done
      fi
      _ltd_in_real_dir "${_T_HD}" _ltd_web_stamp_put "${_T_PV}"
      chmod 700 /home/${_WEB}
      # handed over from inside the real home by a walk that changes a
      # directory or a single-link regular file through its handle: a hard
      # link the web user left in ~/.tmp or ~/.aws (never immutable) or put
      # at a name root just made is never handed over
      # and only what root or the account's identities own: what the web
      # user moved in from another account's tree keeps its owner, counted
      _ltd_in_real_dir "/home/${_WEB}" _ltd_tree_own_here \
        "$(_acct_walk_uids "${_WEB%%.*}" || echo 0)" "${_WEB}:${_WEBG}" \
        "the web user's home hand-over"
      _ltd_in_real_dir "${_T_HD}" _ltd_web_drush_lock
      rm -f /home/${_WEB}/.lock
      if [ -d "/home/${_WEB}" ]; then
        chattr +i /home/${_WEB}
      fi
    fi
  fi
}
#
# Remove web user.
_satellite_remove_web_user() {
  _isTest="${_WEB}"
  _isTest=${_isTest//[^a-z0-9]/}
  if [ ! -z "${_isTest}" ] && [[ ! "${_WEB}" =~ ".ftp"($) ]]; then
    if [ -d "/home/${_WEB}/" ] || [ "$1" = "clean" ]; then
      # "clean" also runs for a web user that never existed (every new
      # per-version pool): nothing to unlock there, and chattr says so on
      # stderr once per installed PHP into this worker's log
      [ -d "/home/${_WEB}/" ] && chattr -i /home/${_WEB}/
      # the home is open now: from inside the real directory, never by a
      # name the web user can swap for a hard link after the test
      if [ -d "/home/${_WEB}/.drush/" ]; then
        _ltd_in_real_dir "/home/${_WEB}/.drush" chattr -i .
      fi
      # only this user's agent (none for a user that never existed): -f
      # matched every gpg-agent on the box
      id -u "${_WEB}" &> /dev/null && pkill -9 -u "${_WEB}" gpg-agent &> /dev/null
      # its number stays the account's once freed (_acct_gone_add); one that
      # could not be recorded is not freed
      if id -u "${_WEB}" &> /dev/null \
        && ! _acct_gone_add "${_WEB%%.*}" "$(id -u -- "${_WEB}")"; then
        _ltd_notice "web-record-${_WEB}" \
          "${_WEB}: its number could not be recorded, its removal left for the next pass" "" > /dev/null
        return 0
      fi
      deluser \
        --remove-home \
        --backup-to /var/backups/zombie/deleted ${_WEB} &> /dev/null
      # its freed number leaves the account's list before a later identity of
      # this pass can be given it (one of the account's own may be at once)
      getent passwd "${_WEB}" > /dev/null 2>&1 \
        || _ltd_acct_uids_put "${_WEB%%.*}" > /dev/null 2>&1
      # what deluser left: a removed user's own entries (its number no
      # longer resolves) and the account's go, another account's stays
      if [ -d "/home/${_WEB}/" ]; then
        ( cd -P -- /home && [ "$(/bin/pwd -P)" = "/home" ] && _ltd_rm_glob_own_here \
          "$(_acct_walk_uids "${_WEB%%.*}" || echo 0)" "${_WEB}" )
      fi
    fi
  fi
}
#
# Add web user.
_satellite_create_web_user() {
  _isTest="${_WEB}"
  _isTest=${_isTest//[^a-z0-9]/}
  if [ ! -z "${_isTest}" ] && [[ ! "${_WEB}" =~ ".ftp"($) ]]; then
    # an account with its home in place is updated; a missing account or
    # home is made anew
    _T_ID_EXISTS=$(getent passwd ${_WEB} 2>&1)
    if [ ! -z "${_T_ID_EXISTS}" ] && [ -d "/home/${_WEB}" ]; then
      _satellite_web_user_update "$1"
    else
      _satellite_remove_web_user "clean"
      _acct_new_identity low "${_WEB%%.*}" \
        adduser --force-badname --system --ingroup www-data --home /home/${_WEB} ${_WEB} &> /dev/null
      _satellite_web_user_update "$1"
    fi
    # A pool user made anew drops every group listing: once the account holds
    # its own web group, or is converted onto one an identity outside it holds
    # too (_web_group_conv), the pool is listed in it before its pool file is
    # written and FPM reloaded, or its workers could not read settings.php.
    _T_WGS=$(_web_group_state "${_WEB}")
    if [ "${_T_WGS%% *}" = "held" ] || [ -n "$(_web_group_conv "${_WEB}" "${_T_WGS}")" ]; then
      _ltd_wg_grant "${_WEB}" "${_T_WGS##* }" \
        || echo "ALERT: ${_WEB} could not be listed in ${_T_WGS##* }"
    fi
  fi
}
#
# Fingerprint of the account's nginx FPM includes: names, sizes and mtimes,
# listed inside the real directory (never through a planted link). A pass
# that leaves it unchanged has given nginx nothing to reload for.
_ltd_ngx_fpm_fp() {
  local _d="${_dscUsr}/config/server_master/nginx/post.d"
  [ -d "${_d}" ] || { echo none; return 0; }
  _ltd_in_real_dir "${_d}" find . -maxdepth 1 -type f -name '*.inc' \
    -printf '%f %s %T@\n' 2> /dev/null | sort | md5sum | cut -d' ' -f1
}
#
# Whether a PHP version is installed that the account has no pool for (no
# web user, no pool file, or a pool file its running master never took up),
# i.e. one installed after its pools were set up: the pass then sets the
# pools up again, which makes that user and its pool. Multi-FPM mode only.
_ltd_fpm_new_version() {
  local _v _p
  for _v in 86 85 84 83 82 81 80 74 73 72 71 70 56; do
    [ -x "/opt/php${_v}/bin/php" ] || continue
    [ -e "/home/${_USER}.${_v}.web" ] || return 0
    # the web user outlives its pool: a version removed and installed again
    # (barracuda installs one a multi-fpm.info row names) has the user and
    # no pool, and a row for it would wait for that pool forever
    [ -f "/opt/php${_v}/etc/pool.d/${_USER}.${_v}.conf" ] || return 0
    [ -S "/run/${_USER}.${_v}.fpm.socket" ] && continue
    # a pool file a running master never took up (a pass cut off before its
    # reload); a master that is down is left to its own monitor
    _p=$( { tr -dc '0-9' < "/run/php${_v}-fpm.pid"; } 2> /dev/null )
    [ -n "${_p}" ] && kill -0 "${_p}" 2> /dev/null && return 0
  done
  return 1
}
#
# The FPM config of PHP version $1 (its digits) passes the master's own test,
# with the options its init script starts it with.
_ltd_fpm_conftest() {
  [ -x "/opt/php${1}/sbin/php-fpm" ] || return 1
  "/opt/php${1}/sbin/php-fpm" -t --fpm-config "/opt/php${1}/etc/php${1}-fpm.conf" \
    -c "/opt/php${1}/etc/php${1}.ini" &> /dev/null
}
#
# The account's pools disable exactly the functions their template does. A
# pool written with the retired per-account deny option, or edited by hand,
# gets the template's disable_functions line back in place of every line FPM
# reads as one (php_admin_value or php_value, indented or not), the rest of
# the file kept. Every pool of a PHP master shares its opcache, and PHP 8.4
# and newer compile a call to a built-in function as its position in the
# function table, which a different list shifts: code compiled in one pool
# then calls the wrong function in another. A version whose config already
# fails its test is left alone; the files are made aside and put in place
# by rename, the config is tested again before the reload and put back when
# it fails. With "hm" the panel pool is included (an account the pass skips,
# whose panel _ltd_hm_pool does not rewrite). Runs whatever the account's
# control files say, so a pool the setup would not rewrite is put right too.
_ltd_pool_deny_heal() {
  local _hm="${1:-}" _re _pf _v _tpl _ref _n _cur _new _old _t _vers=" " _todo="" _done
  _re=$'^[ \t]*php_(admin_)?value\\[[ \t]*disable_functions[ \t]*\\]'
  for _pf in /opt/php*/etc/pool.d/"${_USER}".conf /opt/php*/etc/pool.d/"${_USER}".*.conf; do
    [ -f "${_pf}" ] && [ ! -L "${_pf}" ] || continue
    if [ "${_pf##*/}" = "${_USER}.hm.conf" ] && [ "${_hm}" != "hm" ]; then
      continue
    fi
    _v="${_pf#/opt/php}"
    _v="${_v%%/*}"
    [ -x "/opt/php${_v}/bin/php" ] || continue
    _tpl=/var/xdrago/conf/fpm-pool-foo.conf
    [ "${_pf##*/}" = "${_USER}.conf" ] || _tpl=/var/xdrago/conf/fpm-pool-foo-multi.conf
    _ref=$(grep -m 1 '^php_admin_value\[disable_functions\]' "${_tpl}" 2> /dev/null)
    [ -n "${_ref}" ] || continue
    _n=$(grep -cE "${_re}" "${_pf}" 2> /dev/null)
    _cur=$(grep -m 1 -E "${_re}" "${_pf}" 2> /dev/null)
    [ "${_n}" = "1" ] && [ "${_cur}" = "${_ref}" ] && continue
    _todo="${_todo}${_v}|${_tpl}|${_pf} "
    case "${_vers}" in
      *" ${_v} "*) ;;
      *) _vers="${_vers}${_v} " ;;
    esac
  done
  for _v in ${_vers}; do
    if ! _ltd_fpm_conftest "${_v}"; then
      echo "The PHP ${_v} FPM config fails its own test, the pools of ${_USER} on it are left as they are"
      continue
    fi
    _done=""
    for _t in ${_todo}; do
      [ "${_t%%|*}" = "${_v}" ] || continue
      _pf="${_t##*|}"
      _tpl="${_t#*|}"
      _tpl="${_tpl%%|*}"
      _ref=$(grep -m 1 '^php_admin_value\[disable_functions\]' "${_tpl}" 2> /dev/null)
      [ -n "${_ref}" ] || continue
      _new="${_pf%/*}/.${_pf##*/}.deny.new"
      _old="${_pf%/*}/.${_pf##*/}.deny.old"
      rm -f -- "${_new}" "${_old}"
      # the line goes only into a pool section: a file whose first such line,
      # or whose end, comes before any [section] header is not rewritten
      if ! _LTD_DENY_RE="${_re}" _LTD_DENY_REF="${_ref}" awk '
        /^[ \t]*\[/ { hdr = 1 }
        $0 ~ ENVIRON["_LTD_DENY_RE"] {
          if (!hdr) { bad = 1; exit 3 }
          if (!done) { print ENVIRON["_LTD_DENY_REF"]; done = 1 }
          next
        }
        { print }
        END {
          if (bad) exit 3
          if (!done) { if (!hdr) exit 3; print ENVIRON["_LTD_DENY_REF"] }
        }
      ' "${_pf}" > "${_new}" 2> /dev/null; then
        rm -f -- "${_new}"
        _ltd_notice "pool-deny-${_USER}-${_v}" \
          "Pool ${_pf} of ${_USER} disables other functions than its template and was not rewritten" \
          "no pool section before its disable_functions line"
        continue
      fi
      chown --reference="${_pf}" "${_new}" 2> /dev/null
      chmod --reference="${_pf}" "${_new}" 2> /dev/null
      # the master owes a reload until one has read the new file
      if [ -f "${_pf}" ] && [ ! -L "${_pf}" ] && cp -a -- "${_pf}" "${_old}" \
        && _ltd_fpm_owe "${_v}" && mv -f -- "${_new}" "${_pf}"; then
        _done="${_done}${_pf} "
      else
        rm -f -- "${_new}" "${_old}"
      fi
    done
    [ -n "${_done}" ] || continue
    if _ltd_fpm_conftest "${_v}"; then
      for _pf in ${_done}; do
        rm -f -- "${_pf%/*}/.${_pf##*/}.deny.old"
        echo "Pool ${_pf} of ${_USER} disabled other functions than its template, set back"
      done
      _ltd_fpm_reload "${_v}"
    else
      for _pf in ${_done}; do
        mv -f -- "${_pf%/*}/.${_pf##*/}.deny.old" "${_pf}"
      done
      _ltd_notice "pool-deny-${_USER}-${_v}" \
        "The pools of ${_USER} on PHP ${_v} were not set back to the template's disable_functions list" \
        "the FPM config test failed with the new files, the old ones are back"
    fi
  done
  return 0
}
#
# The same for an account the pass skips (proxied after a migration, or
# cancelled): its panel stays local and still runs PHP. Only while no xtrim
# or sqlclean runs, as xtrim moves such an account's pool files.
_ltd_pool_deny_heal_skipped() {
  exec 9> /run/sqlclean.lock || return 0
  if flock -n 9; then
    _ltd_pool_deny_heal hm
    flock -u 9
  fi
  exec 9>&-
  return 0
}
# The reloads a cut-off pass owed the account's pool files, made now. A pool
# whose file such a pass left in a version that does not serve its socket yet
# goes through the move's own order first (_ltd_fpm_let_go). An Octopus pass
# from before that order left the single pool's file so with no record, and
# that version could not start again: looked for with nothing owed too.
_ltd_fpm_owed_reload() {
  local _f _v _p _w _owed=""
  for _f in /var/backups/ltd/fpmcore/"${_USER}".fpm-owed.*; do
    [ -f "${_f}" ] || continue
    _v="${_f##*.}"
    if [[ "${_v}" =~ ^[0-9]{2}$ ]]; then
      _owed="${_owed}${_v} "
    else
      rm -f -- "${_f}"
    fi
  done
  for _p in "${_USER}" "${_USER}.hm"; do
    # with nothing owed, the single pool alone: the panel pool's own setup
    # looks at every pass
    [ -n "${_owed}" ] || [ "${_p}" = "${_USER}" ] || continue
    for _f in /opt/php*/etc/pool.d/"${_p}".conf; do
      [ -e "${_f}" ] || continue
      _w=$(_ltd_fpm_sock_ver "/run/${_p}.fpm.socket")
      _v="${_f#/opt/php}"
      _v="${_v%%/*}"
      if [ -n "${_w}" ]; then
        [ -e "/opt/php${_w}/etc/pool.d/${_p}.conf" ] && continue
        _ltd_fpm_let_go "${_p}" "${_v}" || continue
        _ltd_fpm_owe "${_v}"
        case " ${_owed}" in *" ${_v} "*) ;; *) _owed="${_owed}${_v} " ;; esac
      elif [ -e "/var/backups/ltd/fpmcore/${_USER}.fpm-owed.${_v}" ] \
        && command -v ss > /dev/null 2>&1; then
        # a socket file nothing serves is removed, as the panel pool's move does
        rm -f -- "/run/${_p}.fpm.socket"
      fi
    done
  done
  for _v in ${_owed}; do
    [ -e "/var/backups/ltd/fpmcore/${_USER}.fpm-owed.${_v}" ] || continue
    _ltd_fpm_reload "${_v}"
  done
}
#
# A PHP version (its digits) whose FPM _switch_php reloads once, after every
# pool file of the account is final; the reload is owed from now on.
_ltd_fpm_reload_mark() {
  _ltd_fpm_owe "${1}"
  case "${_FPM_RLD}" in
    *" ${1} "*) ;;
    *) _FPM_RLD="${_FPM_RLD}${1} " ;;
  esac
}
#
# One of the account's pool files (/opt/phpNN/etc/pool.d/...) removed, its
# version marked for the reload first; $2 = a version whose file is left, as
# it is replaced in place.
_ltd_pool_drop() {
  local _v="${1#/opt/php}"
  _v="${_v%%/*}"
  [ -e "${1}" ] || [ -L "${1}" ] || return 0
  [ -n "${2}" ] && [ "${_v}" = "${2}" ] && return 0
  _ltd_fpm_reload_mark "${_v}"
  rm -f -- "${1}"
}
#
# Every per-site include whose name is not in $1 (each between spaces) removed
# from the current (pinned) directory.
_ltd_fpm_site_prune_here() {
  local _f
  for _f in ./fpm_include_site_*; do
    [ -e "${_f}" ] || [ -L "${_f}" ] || continue
    [[ "${1}" == *" ${_f#./} "* ]] && continue
    rm -f -- "${_f}"
  done
}
#
# The PHP-FPM version of a platform's sites: ~/static/control/
# fpm-per-platform.info, one "<folder> <version>" per line, the folder spelt
# as in cli-per-platform.info and taken the same way (its first 64 KiB and 200
# lines, # opening a comment; the longest folder physically holding a codebase
# wins, the last of equal folders). The web only: nothing on the command line
# reads it. It is built into one include, post.d/fpm_include_platform.inc.
# nginx reads the fpm_include* glob in byte order (default, panel, platform,
# site_*) and the last set wins, so a site's multi-fpm.info line outranks its
# platform's line, and that outranks fpm.info. The rules key on the vhost's own
# root, so a Migrate, a Clone or a rollback moves the root and the pool in one
# reload. The whole include is built on every pass and compared, so nothing
# needs arming, and one a migration carried here is put right on the next pass.
# It is only ever made in multi-FPM mode; otherwise this removes it. BOA never
# writes the file. A line that cannot apply is left out and named, with why, in
# .fpm-per-platform-skipped.info (_ltd_fpm_plat_skip_put).
# nginx matches text, in order: a folder's rule runs after the rule of every
# listed folder holding it, and a platform registered through a link gets a rule
# of its own on the root it was registered with, when the folder holding it
# physically gives it another version than the rules on text would. Roots at one
# depth of that nesting never hold each other, so they run grouped by version and
# share an if: nginx keeps every if of the include once per vhost, and the order
# of the lines must not decide how many there are. A shared regex is cut below the
# length of one nginx token (4096 bytes). The "# rule" lines are what
# _ltd_fpm_served reads back, in the order nginx runs them.
# The key alphabet (_ltd_cpp_key_path) has no character an nginx string treats as
# special, a dot apart, which is escaped.
# One file must not cost the box: a root gets one rule whatever the lines
# repeat, a root takes at most 1000 bytes and the rules 256 KiB, which keeps the
# include under what _ltd_read_in reads back, so the compare below holds.
# A folder is resolved as root here, so the reasons never tell a tenant what
# exists outside its own trees: a folder that is not there and one leading out of
# the account's home and the shared trees (where provision takes a platform,
# _provision_drupal_platform_root_ok) get one answer, and nothing is tested
# through a link beyond that.
_LTD_FPM_PLAT_SKIP=""
_LTD_FPM_PLAT_HOLD=NO
# One if of the include from the regex parts gathered (_g) for one version
# (_gv), both _ltd_fpm_plat_gen's, added to its _body.
_ltd_fpm_plat_flush() {
  [ -n "${_g}" ] || return 0
  _body+="if (\$document_root ~ \"^(?:${_g})(?:/|\$)\") {"$'\n'
  _body+="  set \$user_socket \"${_USER}.${_gv}\";"$'\n'"}"$'\n'
  _g=""
}
# An account's own control files (written by its logins) move its nginx
# includes, and its PHP-FPM pools, at most once in _LTD_RELOAD_SECS each: a
# change of that kind inside the window is not applied at all -- nothing
# written, its markers untouched -- and the first pass after the window judges
# it afresh and applies it whole. A change the box made (a PHP version
# installed or removed, a pool socket up, a release, root's settings, the page
# check's moves) is never held, and carries a waiting change of the account's
# with it. The window starts when a pass applied a change of the account's own
# of that kind; the stamp is root's, on tmpfs, beside its restart requests'.
# Root's own run that must apply at once (xoct, xcopy, xmass, barracuda) sets
# _ACCT_RELOAD_HOLD=NO in its environment.
_LTD_RELOAD_SECS=900
_LTD_REQ_DIR="/run/boa_acct_requests"
declare -A _LTD_SITE_WANT=()
# Status 0 while the account's change of kind $1 (nginx or fpm) waits.
_ltd_rld_held() {
  local _st="${_LTD_REQ_DIR}/ltd_${1}.${_USER}" _ts _now
  [[ "${_ACCT_RELOAD_HOLD:-}" == "NO" ]] && return 1
  _now=$(date +%s)
  _ts=$(tr -dc '0-9' 2> /dev/null < "${_st}")
  [[ "${_ts}" =~ ^[1-9][0-9]{0,11}$ ]] || return 1
  (( _now - _ts >= 0 && _now - _ts < _LTD_RELOAD_SECS ))
}
# A held change of kind $1, said once per window; $2 = what waits.
_ltd_rld_note() {
  local _st="${_LTD_REQ_DIR}/ltd_${1}.${_USER}"
  [ -e "${_st}.noted" ] && return 0
  : > "${_st}.noted" 2> /dev/null
  echo "NOTE: ${_USER}: ${2} waits: a change of its own reloaded ${1} under $(( _LTD_RELOAD_SECS / 60 )) minutes ago"
}
# The kinds ($@) of the account's own changes this pass applied.
_ltd_rld_stamp() {
  local _k
  mkdir -p -m 0700 "${_LTD_REQ_DIR}" 2> /dev/null
  for _k in "$@"; do
    date +%s > "${_LTD_REQ_DIR}/ltd_${_k}.${_USER}"
    rm -f "${_LTD_REQ_DIR}/ltd_${_k}.${_USER}.noted"
  done
}
# Root's record of what the account's control file $1 (mfpm, fpp, nr) said
# when its state in force was last made from it: the account's own change is
# one the recorded text does not explain. No record, no hold.
_ltd_applied_get() {
  local _f="/var/backups/ltd/fpmcore/${_USER}.${1}.applied"
  [ -f "${_f}" ] && [ ! -L "${_f}" ] || return 1
  cat -- "${_f}" 2> /dev/null
}
_ltd_applied_put() {
  local _f="/var/backups/ltd/fpmcore/${_USER}.${1}.applied"
  mkdir -p /var/backups/ltd/fpmcore && chmod 700 /var/backups/ltd/fpmcore
  [ -f "${_f}" ] && [ "$(cat -- "${_f}" 2> /dev/null)" = "${2}" ] && return 0
  printf '%s\n' "${2}" > "${_f}.$$" && mv -f -- "${_f}.$$" "${_f}"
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
# The account's FPM mode this pass (_ltdFpmMulti), by its files. A switch of
# the mode reloads every PHP-FPM master of the box and nginx, and both files
# are the account's (its backend user can remove tools/le and make it again,
# its login writes multi-fpm.info), so a switch is the account's own change
# of PHP-FPM kind: inside the account's window it is not made at all, the
# pass runs whole in the mode root last made, and the first pass after the
# window makes it. No record (an account that never had tools/le, such as a
# young one), no hold: its first entry into multi-FPM mode is at once, and so
# is a switch in root's own run (_ACCT_RELOAD_HOLD=NO). _ltdModeRec = the mode
# to record once _switch_php makes it; _ltdModeOwn = the switch is the
# account's own.
_ltd_fpm_multi_mode() {
  local _now=single _rec
  _ltdFpmMulti=NO
  _ltdModeRec=""
  _ltdModeOwn=""
  if _fpm_multi_files "${_dscUsr}" "${_USER}"; then
    _ltdFpmMulti=YES
    _now=multi
  fi
  _rec="$(_fpm_mode_rec "${_USER}")"
  if [ -z "${_rec}" ]; then
    # a first record once the account has tools/le and a multi-fpm.info,
    # which BOA writes on every account after the account's first pass, or
    # per-version pools: a young account's first entry into multi-FPM mode
    # is that write of root's, never a switch of the account's own
    if [ -d "${_dscUsr}/tools/le" ] && { [ -e "${_dscUsr}/static/control/multi-fpm.info" ] \
      || ls /opt/php*/etc/pool.d/"${_USER}".[0-9]*.conf > /dev/null 2>&1; }; then
      _ltdModeRec="${_now}"
    fi
    return 0
  fi
  [ "${_rec}" = "${_now}" ] && return 0
  if _ltd_rld_held fpm; then
    _ltd_rld_note fpm "the switch to ${_now}-FPM mode"
    _ltdFpmMulti=NO
    [ "${_rec}" = "multi" ] && _ltdFpmMulti=YES
    return 0
  fi
  _ltdModeRec="${_now}"
  _ltdModeOwn=YES
}
# The mode _ltd_fpm_multi_mode chose, recorded once _switch_php makes it; an
# account's own switch opens its PHP-FPM window.
_ltd_fpm_mode_made() {
  [ -n "${_ltdModeRec:-}" ] || return 0
  _ltd_applied_put mode "${_ltdModeRec}" 2> /dev/null
  [ "${_ltdModeOwn:-}" = "YES" ] && _ltdOwnFpm=YES
  _ltdModeRec=""
}
# The per-site includes the rows of multi-fpm.info text $1 give, as the
# rebuild writes them: _LTD_SITE_WANT[<include>] = its body; the rows that do
# not apply yet in _LTD_SITE_SKIP. Writes nothing.
_ltd_fpm_site_want() {
  local IFS=$'\12' p _SITE_NAME _SITE_SOCKET _sR _SOCKET_L_NAME
  declare -gA _LTD_SITE_WANT
  _LTD_SITE_WANT=()
  _LTD_SITE_SKIP=""
  for p in ${1}; do
    IFS=$' \t' read -r _SITE_NAME _SITE_SOCKET _sR <<< "${p}"
    [[ "${_SITE_NAME}" == \#* ]] && continue
    _SITE_NAME=${_SITE_NAME//[^a-zA-Z0-9-.]/}
    _SITE_NAME=$(echo -n ${_SITE_NAME} | tr A-Z a-z 2>&1)
    _SITE_NAME=$(echo -n ${_SITE_NAME} | tr -d "\n" 2>&1)
    _SITE_SOCKET=${_SITE_SOCKET//[^0-9]/}
    _SITE_SOCKET=$(echo -n ${_SITE_SOCKET} | tr -d "\n" 2>&1)
    _SOCKET_L_NAME="${_USER}.${_SITE_SOCKET}"
    if [ ! -z "${_SITE_NAME}" ] \
      && [ ! -z "${_SITE_SOCKET}" ] \
      && [ "$(( ${#_SITE_NAME} + 21 ))" -le 255 ] \
      && [ -x "/opt/php${_SITE_SOCKET}/bin/php" ] \
      && [ -e "${_dscUsr}/.drush/${_SITE_NAME}.alias.drushrc.php" ] \
      && [ -e "/run/${_SOCKET_L_NAME}.fpm.socket" ]; then
      _LTD_SITE_WANT["fpm_include_site_${_SITE_NAME}.inc"]="if ( \$main_site_name = ${_SITE_NAME} ) {"$'\n'"  set \$user_socket \"${_SOCKET_L_NAME}\";"$'\n'"}"
    elif [ -n "${_SITE_NAME}" ] && [ -n "${_SITE_SOCKET}" ] \
      && [ "${_SITE_NAME}" != "place.holder.dont.remove" ]; then
      _LTD_SITE_SKIP="${_LTD_SITE_SKIP}${_SITE_NAME} ${_SITE_SOCKET}"$'\n'
    fi
  done
}
# The per-site include names in the current (pinned) directory, as the
# prune below sees them.
_ltd_fpm_site_names_here() {
  local _f
  for _f in ./fpm_include_site_*; do
    [ -e "${_f}" ] || [ -L "${_f}" ] || continue
    printf '%s\n' "${_f#./}"
  done
}
# Status 0 when post.d holds exactly the per-site includes _LTD_SITE_WANT
# names, each with its body (read as the account's: never through a link or
# from a FIFO).
_ltd_fpm_site_same() {
  local _d="${_dscUsr}/config/server_master/nginx/post.d" _n
  [ "$(_ltd_in_real_dir "${_d}" _ltd_fpm_site_names_here 2> /dev/null | LC_ALL=C sort)" \
    = "$(printf '%s\n' "${!_LTD_SITE_WANT[@]}" | grep . | LC_ALL=C sort)" ] || return 1
  for _n in "${!_LTD_SITE_WANT[@]}"; do
    [ "$(_ltd_read_in "${_d}" "${_n}")" = "${_LTD_SITE_WANT[${_n}]}" ] || return 1
  done
  return 0
}
# The New Relic key the account's pools get this pass (_ltdNrUse), every pool
# write included -- the live pools and the ones a setup makes aside: the
# key newrelic.info names, or, while a change of it waits inside the
# account's PHP-FPM window, the key root last applied. A setup forced by a
# stamp the login deleted then writes the key in force, never the waiting
# one. No record, no hold.
_ltd_nr_decide() {
  local _k="" _app
  _ltdNrSet=YES
  _ltdNrHeld=NO
  if [ -e "${_dscUsr}/static/control/newrelic.info" ]; then
    _k=$(_ltd_ctrl_read newrelic.info)
    _k=${_k//[^0-9a-zA-Z]/}
    [[ "${_k}" =~ ^[0-9a-zA-Z]{1,64}$ ]] || _k=""
  fi
  _ltdNrUse="${_k}"
  _app=$(_ltd_applied_get nr) || return 0
  [ "${_app}" = "${_k}" ] && return 0
  if _ltd_rld_held fpm; then
    _ltdNrUse="${_app}"
    _ltdNrHeld=YES
    _ltd_rld_note fpm "the newrelic.info change"
    return 0
  fi
  # the account's own change: it opens the PHP-FPM window once a pool takes it
  # (a reload sent), not on a box whose PHP loads no New Relic
  _ltdNrOwn=YES
}
# One rule in _ltd_fpm_plat_gen's _rows, by its root: a later one takes its
# place. $1 = the line number, $2 = NN, $3 = the root.
_ltd_fpm_plat_row() {
  if [ -z "${_rows[${3}]:-}" ]; then
    if [ "${_rb}" -ge 262144 ]; then
      _rfull=YES
      return 0
    fi
    _rb=$(( _rb + ${#3} + 16 ))
  fi
  _rows["${3}"]="${1} ${2}"
}
# The box's state the account's platform include is built against, root's
# only: the pass's FPM mode and, per PHP version, its binary, the account's
# pool file and its socket. A change of the include while this stays as
# recorded is the account's own (its file, its folders, its markers).
_ltd_fpm_sys_key() {
  local _e _k="m:${_ltdFpmMulti:-?}"
  for _e in 86 85 84 83 82 81 80 74 73 72 71 70 56; do
    _k+=" ${_e}:"
    [ -x "/opt/php${_e}/bin/php" ] && _k+=x
    [ -f "/opt/php${_e}/etc/pool.d/${_USER}.${_e}.conf" ] && _k+=p
    [ -S "/run/${_USER}.${_e}.fpm.socket" ] && _k+=s
  done
  # the generator itself (an upgrade changing what it builds) and BOA's shared
  # trees a line can name: the box's too
  _k+=" g:$(declare -f _ltd_fpm_plat_gen _ltd_fpm_plat_row _ltd_fpm_plat_flush 2> /dev/null \
    | md5sum | cut -c1-12)"
  _k+=" a:$(find /data/all -mindepth 1 -maxdepth 1 -type d 2> /dev/null | LC_ALL=C sort \
    | md5sum | cut -c1-12)"
  printf '%s' "${_k}"
}
# Status 0 when the platform include's change is the account's own and
# waits (the box's state is as recorded and its nginx window is open).
_ltd_fpm_plat_held() {
  if _ltd_rld_held nginx; then
    _LTD_FPM_PLAT_SKIP+="the whole file: waits, a change of this account reloaded nginx under $(( _LTD_RELOAD_SECS / 60 )) minutes ago; the first pass after that applies it"$'\n'
    _ltd_rld_note nginx "the fpm-per-platform.info change"
    return 0
  fi
  return 1
}
# An FPM include nginx has not read yet outlives the pass that wrote it: a pass
# killed before its reload, or nginx refusing the box at that moment, leaves the
# next pass nothing to compare. The stamp stands until a reload has read it.
_ltd_ngx_owe() {
  mkdir -p /var/backups/ltd/fpmcore && chmod 700 /var/backups/ltd/fpmcore
  : > "/var/backups/ltd/fpmcore/${_USER}.reload-owed"
}
#
# Add site specific socket config include.
_site_socket_inc_gen() {
  _unlAeg="${_dscUsr}/static/control/unlock-aegir-php.info"
  _mltFpm="${_dscUsr}/static/control/multi-fpm.info"
  _preFpm="${_dscUsr}/static/control/.prev-multi-fpm.info"
  _mltNgx="${_dscUsr}/static/control/.multi-nginx-fpm.pid"
  _fpmPth="${_dscUsr}/config/server_master/nginx/post.d"
  # per account: an earlier account's forced regeneration must not carry
  # over to every account after it in the same pass
  _mltFpmUpdateForce=NO

  # log/ is oN's: read without following a link or blocking on a FIFO, and
  # the panel name reaches the sed below as host name characters only (a
  # slash there would end the s/// and let the rest run as sed commands)
  _hmFront=$(_ltd_read_in "${_dscUsr}/log" domain.txt | tr -d "\n")
  _hmFront=${_hmFront//[^a-zA-Z0-9.-]/}
  _hmstAls="${_dscUsr}/.drush/${_hmFront}.alias.drushrc.php"

  _hmstCli=$(_ltd_read_in "${_dscUsr}/log" cli.txt | tr -d "\n")
  _hmstCli=${_hmstCli//[^0-9.]/}

  # The <panel-fqdn> symlink to hostmaster.alias.drushrc.php was a crutch for
  # accounts whose hostmaster internals an old migration had left half
  # replaced; it also made the panel look like a site to anything that keys
  # on <fqdn>.alias files. Purge it here, in the regular pass, so an account
  # that still depends on it breaks visibly and is repaired BEFORE its next
  # migration instead of carrying the defect to a new box. Matched by shape,
  # not by the current panel name: a renamed box keeps the old-name symlink
  # too, and it is the same crutch. A real alias file is left alone.
  for _hmstLnk in ${_dscUsr}/.drush/*.alias.drushrc.php; do
    [ -L "${_hmstLnk}" ] || continue
    [ "$(readlink "${_hmstLnk}" 2>/dev/null)" = "${_dscUsr}/.drush/hostmaster.alias.drushrc.php" ] || continue
    rm -f ${_hmstLnk}
  done

  _ltd_in_real_dir "${_dscUsr}/static/control" _desymlink_planted ./multi-fpm.info
  # a folder at the name (never a link: rm does not follow one) goes, so the
  # file is written back below and its pins drop like a deleted file's; left,
  # it froze the account's includes with no file to read
  if [ -d "${_mltFpm}" ] && [ ! -L "${_mltFpm}" ]; then
    _ltd_in_real_dir "${_dscUsr}/static/control" rm -rf -- ./multi-fpm.info
  fi
  # multi-fpm.info is the main login's: read without following a link or
  # blocking on a FIFO, edited here and put back as a fresh file (sed -i and
  # >> would write through a link put at the name, and sed -i would put a
  # copy of its target there, which the chown below hands to the tenant)
  _mltFpmBody="$(_ltd_ctrl_read multi-fpm.info)"
  _PLACEHOLDER_TEST=$(grep "place.holder.dont.remove" <<< "${_mltFpmBody}" 2>&1)

  if [ ! -e "${_dscUsr}/log/no-lock-aegir-fpm.txt" ] \
    || [[ ! "${_PLACEHOLDER_TEST}" =~ "place.holder.dont.remove" ]]; then
    _PHP_V="86 85 84 83 82 81 74"
    _phpFnd=NO
    _mltFpmAdd=""
    for e in ${_PHP_V}; do
      if [ -x "/opt/php${e}/bin/php" ] && [ "${_phpFnd}" = "NO" ]; then
        if [ "${e}" = 86 ]; then
          _phpDot=8.6
        elif [ "${e}" = 85 ]; then
          _phpDot=8.5
        elif [ "${e}" = 84 ]; then
          _phpDot=8.4
        elif [ "${e}" = 83 ]; then
          _phpDot=8.3
        elif [ "${e}" = 82 ]; then
          _phpDot=8.2
        elif [ "${e}" = 81 ]; then
          _phpDot=8.1
        elif [ "${e}" = 74 ]; then
          _phpDot=7.4
        fi
        # static/control itself is created later in this pass (behind the
        # ftp home's clients link); until then there is nowhere to write
        [ -d "${_dscUsr}/static/control" ] && _mltFpmAdd="place.holder.dont.remove ${_phpDot}"
        _phpFnd=YES
      fi
    done
    # a young account has no multi-fpm.info yet (the agents pass writes it
    # later): it stays absent when no PHP binary was found above
    if [ -f "${_mltFpm}" ] || [ -n "${_mltFpmAdd}" ]; then
      _mltFpmBody="$( { sed -e "s/^${_hmFront} .*//g" \
          -e "s/^place.holder.dont.remove .*//g" <<< "${_mltFpmBody}"
        [ -n "${_mltFpmAdd}" ] && echo "${_mltFpmAdd}"; } \
        | sed -e "s/ *$//g" -e "/^$/d")"
      _ltd_ctrl_put multi-fpm.info "${_mltFpmBody}"
    fi
    _ltd_put_in "${_dscUsr}/log" no-lock-aegir-fpm.txt ""
    _ltd_rm_in "${_dscUsr}/log" locked-aegir-fpm.txt
    _ltd_put_in "${_dscUsr}/log" unlocked-aegir-fpm.txt ""
    _mltFpmUpdateForce=YES
  fi

  # A PHP version installed after the account's pools were set up is picked
  # up by _switch_php (_ltd_fpm_new_version). The default include is never
  # removed for it: until the next pass rewrote it, nginx sent every site not
  # listed in multi-fpm.info to the single-mode socket, which does not exist
  # in this mode. A pin to the new version gets its include from the check
  # below once the version's pool is up.

  if [ -f "${_mltFpm}" ]; then
    # static/control is tenant-owned, so a symlink named <x>.info is matched by
    # this glob; -h keeps the chown on the link instead of its target.
    _ltd_in_real_dir "${_dscUsr}/static/control" _ltd_ctrl_info_owner
    _mltFpmBody="$(_ltd_ctrl_read multi-fpm.info)"
    _mltFpmUpdate=NO
    if [ ! -f "${_preFpm}" ]; then
      _ltd_in_real_dir "${_dscUsr}/static/control" rm -rf -- ./.prev-multi-fpm.info
      _ltd_ctrl_put .prev-multi-fpm.info "${_mltFpmBody}"
    fi
    _diffFpmTest=$(diff -w -B <(printf '%s\n' "${_mltFpmBody}") \
      <(_ltd_ctrl_read .prev-multi-fpm.info) 2>&1)
    if [ ! -z "${_diffFpmTest}" ]; then
      _mltFpmUpdate=YES
    fi
    # A pin with no include yet (its site, its PHP version or its pool socket
    # did not exist when the includes were last built) forces one rebuild in
    # the pass it becomes applicable: the baseline alone kept it inert until
    # the file changed, pins from before this check included. A line that
    # never applies (a typo) costs a few stats, no rebuild.
    local _sN _sV _sR
    while read -r _sN _sV _sR; do
      # a row whose first field starts with # is a comment, as for every
      # other reader of this file: the strip below would turn #<site> into
      # <site> and keep the pin a tenant commented out to drop it
      [[ "${_sN}" == \#* ]] && continue
      _sN=${_sN//[^a-zA-Z0-9-.]/}
      _sN=${_sN,,}
      _sV=${_sV//[^0-9]/}
      [ -n "${_sN}" ] && [ -n "${_sV}" ] || continue
      [ "${_sN}" = "place.holder.dont.remove" ] && continue
      # no include name over 255 bytes can exist (fpm_include_site_ + .inc)
      [ "$(( ${#_sN} + 21 ))" -gt 255 ] && continue
      [ -e "${_fpmPth}/fpm_include_site_${_sN}.inc" ] && continue
      if [ -x "/opt/php${_sV}/bin/php" ] \
        && [ -e "${_dscUsr}/.drush/${_sN}.alias.drushrc.php" ] \
        && [ -e "/run/${_USER}.${_sV}.fpm.socket" ]; then
        _mltFpmUpdateForce=YES
      fi
    done <<< "${_mltFpmBody}"
    # A worker that read past the # built includes and waiting entries from
    # comment rows (a pin dropped, or a commented line after a site's own
    # row taking its place), and the unchanged baseline kept them until the
    # file changed. A file that holds a comment row has its includes rebuilt
    # once by a worker that skips them: the rebuild marks its stamp.
    if [ "${_mltFpmUpdate}" = "NO" ] && [ "${_mltFpmUpdateForce}" = "NO" ] \
      && [ -f "${_mltNgx}" ] \
      && grep -q '^[[:space:]]*#' <<< "${_mltFpmBody}" \
      && [ "$(_ltd_ctrl_read .multi-nginx-fpm.pid)" != "comments-skipped" ]; then
      _mltFpmUpdateForce=YES
    fi
    # While a whole-server move's promotion window is open on this box (the
    # standby marker plus the fresh in-flight signal), the per-site includes
    # are left exactly as found. The rename running in that window rewrites
    # the pin names and deliberately keeps a stale baseline, so this pass
    # would wipe and rebuild every include of the account -- and the box may
    # already be serving relayed visitors, for whom a pinned site dropping to
    # the account's default PHP version for even one pass is an outage. The
    # move runs this pass itself, once, as soon as its renames are done.
    # Scoped to this block on purpose: the rest of the script must keep
    # running on a standby, and a steady mirror (no fresh signal) still
    # builds its includes as pins arrive.
    if [ -e "/root/.standby.cnf" ] \
      && [ -n "$(find /run/boa_xmass_init.pid /root/.standby.init.pid -mmin -2880 2>/dev/null)" ]; then
      _mltFpmUpdate=HOLD
    elif [ ! -f "${_mltNgx}" ] \
      || [ "${_mltFpmUpdate}" = "YES" ] \
      || [ "${_mltFpmUpdateForce}" = "YES" ] \
      || [ "${1:-}" = "sys" ]; then
      # local: a bare IFS= here stayed a newline for the rest of the pass,
      # and every later "for x in ${list}" saw one word
      local IFS=$'\12'
      local _mltAct=APPLY _mltApp _n
      # The includes the file gives, compared with post.d before anything is
      # written: a rebuild that changes nothing nginx reads (a row that does
      # not apply yet, a marker of root's the login removed or edited) sends
      # no reload. A change the text root last applied does not explain is
      # the login's own and waits whole inside its window; one it does (a
      # pool socket up, a site gone, a PHP version installed) is the box's.
      _ltd_fpm_site_want "${_mltFpmBody}"
      if _ltd_fpm_site_same; then
        _mltAct=SAME
      elif [ "${1:-}" != "sys" ] && _mltApp=$(_ltd_applied_get mfpm); then
        _ltd_fpm_site_want "${_mltApp}"
        if _ltd_fpm_site_same; then
          if _ltd_rld_held nginx; then
            _mltAct=HOLD
          else
            _ltdOwnNgx=YES
          fi
        fi
        _ltd_fpm_site_want "${_mltFpmBody}"
      fi
      if [ "${_mltAct}" = "HOLD" ]; then
        _ltd_rld_note nginx "the multi-fpm.info change"
      else
        _mltFpmKeep=" "
        if [ "${_mltAct}" = "APPLY" ]; then
          # an include written and not read yet is owed a reload until one
          # has read it (a pass cut off before the one below)
          _ltd_ngx_owe
          for _n in "${!_LTD_SITE_WANT[@]}"; do
            _ltd_swap_in "${_fpmPth}" "${_n}" "${_LTD_SITE_WANT[${_n}]}"
            _mltFpmKeep="${_mltFpmKeep}${_n} "
          done
          # only now the includes no row names: removed first, a reload in
          # between ran every pinned site on the default pool
          _ltd_in_real_dir "${_fpmPth}" _ltd_fpm_site_prune_here "${_mltFpmKeep}"
        fi
        # the skipped lines, for the tenant to see; the check above retries them
        if [ -n "${_LTD_SITE_SKIP}" ]; then
          _ltd_ctrl_put .multi-fpm-skipped.info "${_LTD_SITE_SKIP}"
        else
          _ltd_ctrl_rm .multi-fpm-skipped.info
        fi
        _ltd_ctrl_stamp .multi-nginx-fpm.pid "comments-skipped"
        _ltd_in_real_dir "${_dscUsr}/static/control" rm -rf -- ./.prev-multi-fpm.info
        _ltd_ctrl_put .prev-multi-fpm.info "${_mltFpmBody}"
        _ltd_applied_put mfpm "${_mltFpmBody}"
        # nginx reads them with the pass's one reload (_ltd_ngx_pass_reload),
        # which tests the config first; the stamp above owes it
        [ "${_mltAct}" = "APPLY" ] && _ltdNgxReloaded=
      fi
    elif ! _ltd_applied_get mfpm > /dev/null 2>&1; then
      # No record yet (the file unchanged since this release, so no rebuild
      # wrote one): the text is recorded when it gives exactly the includes
      # in force, so the account's first change of its own opens its window
      # like any later one. A text they do not come from is never recorded.
      _ltd_fpm_site_want "${_mltFpmBody}"
      _ltd_fpm_site_same && _ltd_applied_put mfpm "${_mltFpmBody}"
    fi
  else
    if [ -f "${_mltNgx}" ]; then
      _ltd_ctrl_rm .multi-nginx-fpm.pid
    fi
    if [ -f "${_preFpm}" ]; then
      _ltd_ctrl_rm .prev-multi-fpm.info
    fi
  fi
}

# nginx has just reloaded on a config its test passed, so it read every
# include of the account: a later reload in the same pass is owed only for
# what changes after this.
_ltd_ngx_read() {
  # a reload of this pass: _ltd_fpm_record waits for nginx to have used it
  _ltdNgxRead=YES
  rm -f "/var/backups/ltd/fpmcore/${_USER}.reload-owed"
  _ltdNgxFpBefore="$(_ltd_ngx_fpm_fp)"
}
# Reload nginx once per pass, and only when the account's FPM includes changed
# or a reload is owed: nginx reads them on reload alone, and a reload on every
# pass reset every HTTP/3 transfer in flight.
_ltd_ngx_pass_reload() {
  local _own="/var/backups/ltd/fpmcore/${_USER}.reload-owed"
  if [ "${_ltdNgxReloaded}" = "YES" ]; then
    rm -f "${_own}"
    return 0
  fi
  [ -e "${_own}" ] || [ "$(_ltd_ngx_fpm_fp)" != "${_ltdNgxFpBefore}" ] || return 0
  # nginx refused these includes once this pass: asked again only when they
  # changed since
  [ -n "${_ltdNgxTestFail:-}" ] && [ "$(_ltd_ngx_fpm_fp)" = "${_ltdNgxTestFail}" ] && return 0
  if nginx -t &> /dev/null; then
    service nginx reload &> /dev/null
    # a later call in the same pass reloads only for what changed since
    _ltd_ngx_read
  else
    _ltd_ngx_owe
    _ltdNgxTestFail="$(_ltd_ngx_fpm_fp)"
    _ltd_notice "nginx-configtest-${_USER}" \
      "nginx -t FAILED after the FPM includes of ${_USER} changed -- NOT reloaded" \
      "$(nginx -t 2>&1 | tail -3 | tr '\n' ' ')"
  fi
}
_ltd_fpm_plat_gen() {
  local LC_ALL=C
  local IFS=$' \t\n'
  local _inc="${_dscUsr}/config/server_master/nginx/post.d" _nm=fpm_include_platform.inc
  local _txt _ln=0 _line _k _kv _rest _ks _vd _why _p _t _r _rp _f _c _hmp _hop _alp _stp _multi=NO
  local _list="" _body="" _rules="" _old _dp _lnr _v _re _g="" _gv=""
  local _sk="" _i _a _in _r0 _rb=0 _rfull="" _sum _fp0 _err _best _pv _pl _tv
  local _rf="/var/backups/ltd/fpmcore/${_USER}.refused"
  local -a _ar=() _ap=() _kp=() _kt=() _kl=() _kvs=()
  local -A _rows=()
  _LTD_FPM_PLAT_SKIP=""
  _LTD_FPM_PLAT_HOLD=NO
  [ -d "${_inc}" ] || return 0
  # a whole-server move's promotion window: as found (_site_socket_inc_gen)
  if [ -e "/root/.standby.cnf" ] \
    && [ -n "$(find /run/boa_xmass_init.pid /root/.standby.init.pid -mmin -2880 2>/dev/null)" ]; then
    _LTD_FPM_PLAT_HOLD=YES
    return 0
  fi
  _ltd_in_real_dir "${_dscUsr}/static/control" _desymlink_planted ./fpm-per-platform.info
  if [ "${_ltdFpmMulti:-}" = "YES" ] || { [ -z "${_ltdFpmMulti:-}" ] \
    && [ -f "${_dscUsr}/static/control/multi-fpm.info" ] && [ -d "${_dscUsr}/tools/le" ]; }; then
    _multi=YES
  fi
  # the box's state the include was last judged against: unchanged, a
  # change of the include is the account's own (no record: the box's)
  local _pKey _pSys=YES
  _pKey="$(_ltd_fpm_sys_key 2> /dev/null)"
  [ -n "${_pKey}" ] && [ "$(_ltd_applied_get fppkey 2> /dev/null)" = "${_pKey}" ] && _pSys=NO
  # the window websh reads (_cpp_fpm_plat_load): NUL bytes do not count
  _txt=$(_ltd_ctrl_read fpm-per-platform.info | tr -d '\000' | head -c 65537)
  if [ "${#_txt}" -gt 65536 ]; then
    _txt="${_txt:0:65536}"
    _sk+="past 64 KiB: not read, this file takes 64 KiB"$'\n'
  fi
  _hop=$(cd -P -- "${_dscUsr}" 2> /dev/null && /bin/pwd -P)
  _hmp=$(cd -P -- "${_dscUsr}/aegir" 2> /dev/null && /bin/pwd -P)
  _alp=$(cd -P -- /data/all 2> /dev/null && /bin/pwd -P)
  # a static tree the box mounts elsewhere is still the account's
  _stp=$(cd -P -- "${_dscUsr}/static" 2> /dev/null && /bin/pwd -P)
  [[ "${_stp}" == /mnt/?* ]] || _stp=""
  # every platform registered, for a folder that holds one through a link:
  # $document_root is the text the platform was registered with
  if [ -n "${_txt}" ] && [ "${_multi}" = "YES" ]; then
    while IFS= read -r _f; do
      _c=$(_ltd_read_in "${_dscUsr}/.drush" "${_f#./}")
      [[ "${_c}" =~ \'root\'[[:space:]]*=\>[[:space:]]*\'([^\']+)\' ]] || continue
      _r="${BASH_REMATCH[1]%/}"
      [ "${#_r}" -le 1000 ] && [[ "${_r}" =~ ^/[A-Za-z0-9._/-]+$ ]] && [[ "/${_r}/" != */../* ]] \
        && [[ "/${_r}/" != */./* ]] && [[ "${_r}" != *//* ]] || continue
      _rp=$(cd -P -- "${_r}" 2> /dev/null && /bin/pwd -P) || continue
      [ -n "${_hmp}" ] && case "${_rp}/" in "${_hmp}/"*) continue ;; esac
      _ar+=("${_r}")
      _ap+=("${_rp}")
    done < <(_ltd_in_real_dir "${_dscUsr}/.drush" find . -maxdepth 1 -type f \
      -name 'platform_*.alias.drushrc.php' 2> /dev/null | head -n 1000)
  fi
  while IFS= read -r _line; do
    _ln=$(( _ln + 1 ))
    if [ "${_ln}" -gt 200 ]; then
      _sk+="line 201 and on: not read, this file takes 200 lines"$'\n'
      break
    fi
    _line="${_line%%#*}"
    _k=""
    _kv=""
    _rest=""
    read -r _k _kv _rest <<< "${_line}"
    [ -n "${_k}" ] || continue
    _ks="${_k//[^A-Za-z0-9._\/~@+-]/?}"
    _ks="${_ks:0:120}"
    _vd="${_kv//[^0-9]/}"
    _why=""
    _p=""
    if [ -z "${_kv}" ] || [ -n "${_rest}" ]; then
      _why="write one \"<folder> <version>\" per line"
    elif [[ ! "${_vd}" =~ ^(56|7[0-4]|8[0-6])$ ]]; then
      _why="its version is not one of 5.6 to 8.6"
    elif [ "${_multi}" != "YES" ]; then
      _why="one PHP-FPM pool serves every site of this account"
    elif [ ! -x "/opt/php${_vd}/bin/php" ]; then
      _why="PHP ${_vd:0:1}.${_vd:1:1} is not installed on this server"
    # a pool that has its file and is only restarting keeps its line: dropped,
    # the page check would judge its sites on another version and pin them
    elif [ ! -S "/run/${_USER}.${_vd}.fpm.socket" ] \
      && [ ! -f "/opt/php${_vd}/etc/pool.d/${_USER}.${_vd}.conf" ]; then
      _why="this account has no PHP ${_vd:0:1}.${_vd:1:1} pool yet; tried again on every pass"
    elif [ "${#_k}" -gt 1000 ]; then
      _why="the folder name is too long"
    else
      _ltd_cpp_key_norm "${_k}"
      _in=NO
      if _p=$(_ltd_cpp_key_path "${_LTD_CPP_KN}"); then
        for _r0 in "${_dscUsr}" "${_hop}" /data/all /data/disk/all "${_alp}" "${_stp}"; do
          [ -n "${_r0}" ] || continue
          case "${_p}/" in "${_r0}/"*) _in=YES ;; esac
        done
      fi
      if [ -n "${_hmp}" ] && [ -n "${_p}" ] && case "${_p}/" in "${_hmp}/"*) true ;; *) false ;; esac; then
        _why="it reaches the control panel, which has a pool of its own"
      elif [ "${_in}" != "YES" ] || [ ! -d "${_p}" ]; then
        if [[ "${_LTD_CPP_KN}" =~ ^[A-Za-z0-9.-]+$ ]] \
          && [ -f "${_dscUsr}/.drush/${_LTD_CPP_KN}.alias.drushrc.php" ] \
          && [ ! -L "${_dscUsr}/.drush/${_LTD_CPP_KN}.alias.drushrc.php" ]; then
          _why="it names a site, not a folder; a site's line goes in multi-fpm.info"
        else
          _why="it is not a folder in ~/static, ~/distro or /data/all"
        fi
      elif { [ -f "${_p}/bin/grav" ] && [ ! -L "${_p}/bin" ] && [ ! -L "${_p}/bin/grav" ]; } \
        || { [ -d "${_p}/textpattern" ] && [ ! -L "${_p}/textpattern" ]; }; then
        _why="Grav and Textpattern sites choose their PHP-FPM socket themselves"
      fi
    fi
    if [ -n "${_why}" ]; then
      _sk+="${_ks} ${_kv//[^0-9.]/}: ${_why}"$'\n'
      continue
    fi
    case "${_LTD_CPP_KN}" in
      /*) _t="${_LTD_CPP_KN}" ;;
      *) _t="${_dscUsr}/static/${_LTD_CPP_KN}" ;;
    esac
    _kp+=("${_p}")
    _kt+=("${_t}")
    _kl+=("${_ln}")
    _kvs+=("${_vd}")
    _ltd_fpm_plat_row "${_ln}" "${_vd}" "${_t}"
  done <<< "${_txt}"
  # a platform whose folder, read physically, gives it another version than the
  # rules on text would: a rule on the root it was registered with
  for (( _a = 0; _a < ${#_ar[@]}; _a++ )); do
    _best=-1
    _pv=""
    _pl=0
    for (( _i = 0; _i < ${#_kp[@]}; _i++ )); do
      case "${_ap[_a]}/" in
        "${_kp[_i]}/"*)
          if [ "${#_kp[_i]}" -ge "${_best}" ]; then
            _best="${#_kp[_i]}"
            _pv="${_kvs[_i]}"
            _pl="${_kl[_i]}"
          fi
          ;;
      esac
    done
    [ -n "${_pv}" ] || continue
    _best=-1
    _tv=""
    for (( _i = 0; _i < ${#_kt[@]}; _i++ )); do
      case "${_ar[_a]}/" in
        "${_kt[_i]}/"*)
          if [ "${#_kt[_i]}" -ge "${_best}" ]; then
            _best="${#_kt[_i]}"
            _tv="${_kvs[_i]}"
          fi
          ;;
      esac
    done
    [ "${_tv}" = "${_pv}" ] || _ltd_fpm_plat_row "${_pl}" "${_pv}" "${_ar[_a]}"
  done
  [ "${_rfull}" = "YES" ] \
    && _sk+="the whole file: it reaches too many platforms, those past 256 KiB of rules are left out"$'\n'
  _LTD_FPM_PLAT_SKIP="${_sk}"
  for _r in "${!_rows[@]}"; do
    # how many listed folders hold this one
    _dp=0
    _p="${_r%/*}"
    while [ -n "${_p}" ]; do
      [ -z "${_rows[${_p}]:-}" ] || _dp=$(( _dp + 1 ))
      _p="${_p%/*}"
    done
    _list+="${_dp} ${_rows[${_r}]} ${_r}"$'\n'
  done
  if [ -z "${_list}" ]; then
    rm -f "${_rf}"
    if [ -e "${_inc}/${_nm}" ] || [ -L "${_inc}/${_nm}" ]; then
      [ "${_pSys}" = "NO" ] && _ltd_fpm_plat_held && return 0
      _ltd_rm_in "${_inc}" "${_nm}"
      _ltd_ngx_owe
      _ltdNgxReloaded=
      [ "${_pSys}" = "NO" ] && _ltdOwnNgx=YES
    fi
    [ -n "${_pKey}" ] && _ltd_applied_put fppkey "${_pKey}"
    return 0
  fi
  while read -r _dp _lnr _v _t; do
    [ -n "${_t}" ] || continue
    _rules+="# rule ${_t} ${_v}"$'\n'
    _re="${_t//./\\.}"
    if [ "${_v}" != "${_gv}" ] || [ "$(( ${#_g} + ${#_re} ))" -gt 3000 ]; then
      _ltd_fpm_plat_flush
      _gv="${_v}"
    fi
    _g+="${_g:+|}${_re}"
  done < <(printf '%s' "${_list}" | LC_ALL=C sort -k1,1n -k3,3n -k4,4)
  _ltd_fpm_plat_flush
  _body="# Built by BOA from ~/static/control/fpm-per-platform.info; edits here are lost."$'\n'"${_rules}${_body}"
  _body="${_body%$'\n'}"
  _old=$(_ltd_read_in "${_inc}" "${_nm}")
  if [ "${_old}" = "${_body}" ]; then
    rm -f "${_rf}"
    [ -n "${_pKey}" ] && _ltd_applied_put fppkey "${_pKey}"
    return 0
  fi
  # a body nginx refused waits an hour: tried on every pass it would go live for
  # the length of a test each time
  _sum=$(printf '%s' "${_body}" | md5sum | cut -d' ' -f1)
  if [ -n "$(find "${_rf}" -mmin -60 2> /dev/null)" ] && [ "$(head -c 64 "${_rf}" 2> /dev/null)" = "${_sum}" ]; then
    _LTD_FPM_PLAT_SKIP+="the whole file: nginx refused the rules built from it, so they are not in force"$'\n'
    return 0
  fi
  [ -n "${_pKey}" ] && _ltd_applied_put fppkey "${_pKey}"
  [ "${_pSys}" = "NO" ] && _ltd_fpm_plat_held && return 0
  _fp0="$(_ltd_ngx_fpm_fp)"
  if ! _ltd_swap_in "${_inc}" "${_nm}" "${_body}"; then
    _LTD_FPM_PLAT_SKIP+="the whole file: not applied yet, tried again on every pass"$'\n'
    return 0
  fi
  # asked twice: nginx reads every vhost and certificate of the box, and one being
  # written at that moment is no fault of this body
  if nginx -t &> /dev/null || _err="$(nginx -t 2>&1)"; then
    rm -f "${_rf}"
    # a reload the per-site rebuild sent earlier in this pass did not read this:
    # the pass's own reload must still run
    _ltd_ngx_owe
    _ltdNgxReloaded=
    # the account's own change opens its window once nginx can take it
    [ "${_pSys}" = "NO" ] && _ltdOwnNgx=YES
    return 0
  fi
  _err="$(printf '%s\n' "${_err}" | tail -3 | tr '\n' ' ')"
  # one tenant's file must never leave the box a config nginx refuses: the next
  # restart, of anything, would then be an outage for every account
  if [ -n "${_old}" ] && [ "${#_old}" -lt 1048576 ]; then
    _ltd_swap_in "${_inc}" "${_nm}" "${_old}"
  else
    _ltd_rm_in "${_inc}" "${_nm}"
  fi
  # the same content again gives nginx nothing to reload for
  [ "${_fp0}" = "${_ltdNgxFpBefore:-}" ] && _ltdNgxFpBefore="$(_ltd_ngx_fpm_fp)"
  # still refused without this body, the fault is not its own
  if ! nginx -t &> /dev/null; then
    _LTD_FPM_PLAT_SKIP+="the whole file: not applied yet, tried again on every pass"$'\n'
    return 0
  fi
  mkdir -p "${_rf%/*}" && chmod 700 "${_rf%/*}"
  printf '%s\n' "${_sum}" > "${_rf}"
  _LTD_FPM_PLAT_SKIP+="the whole file: nginx refused the rules built from it, so they are not in force"$'\n'
  _ltd_notice "nginx-configtest-${_USER}" \
    "nginx -t FAILED with the platform FPM include of ${_USER} -- put back, NOT reloaded" \
    "${_err}"
}
# What the page check found about the platform file (the judge's "%" and "^"
# lines in $1, the account's, so taken only in the alphabet each field has), as
# the lines of the skipped file.
_ltd_fpm_plat_notes() {
  local IFS=$' \t\n'
  local _m _s _a _b _k
  while read -r _m _s _a _b _k; do
    [[ "${_s}" =~ ^[a-z0-9.-]+$ ]] || continue
    case "${_m}" in
      %)
        [[ "${_a}" =~ ^[5-9][0-9]$ && "${_b}" =~ ^[5-9][0-9]$ && "${_k}" =~ ^/[A-Za-z0-9._/-]+$ ]] || continue
        echo "${_s}: its line in multi-fpm.info (${_a:0:1}.${_a:1:1}) wins over ${_k#"${_dscUsr}/static/"} ${_b:0:1}.${_b:1:1}"
        ;;
      ^)
        echo "${_s}: a subdirectory site is served under its parent's address by the PHP-FPM of the parent's platform, not its own; a line in multi-fpm.info pins it"
        ;;
    esac
  done <<< "${1}"
}
# ~/static/control/.fpm-per-platform-skipped.info, for the tenant to see: the
# lines this pass could not apply (_ltd_fpm_plat_gen) and what the last page
# check found. Gone when there is nothing to say.
_ltd_fpm_plat_skip_put() {
  local _txt
  [ "${_LTD_FPM_PLAT_HOLD}" = "YES" ] && return 0
  _txt="${_LTD_FPM_PLAT_SKIP}$(head -c 65536 "/var/backups/ltd/fpmcore/${_USER}.plat" 2> /dev/null)"
  _txt="${_txt%$'\n'}"
  if [ -z "${_txt}" ]; then
    if [ -e "${_dscUsr}/static/control/.fpm-per-platform-skipped.info" ] \
      || [ -L "${_dscUsr}/static/control/.fpm-per-platform-skipped.info" ]; then
      _ltd_ctrl_rm .fpm-per-platform-skipped.info
    fi
    return 0
  fi
  [ "$(_ltd_ctrl_read .fpm-per-platform-skipped.info)" = "${_txt}" ] \
    || _ltd_ctrl_put .fpm-per-platform-skipped.info "${_txt}"
}
#
# The control panel's own PHP switches and the cron-only pools' switch
# (docs/cnf/barracuda.cnf), read from the box cnf as bash reads it (the last
# assignment wins; export, quotes and a trailing comment tolerated); a key
# not there yet means the shipped default, on. The floor is published to /data/conf/hm-cli-floor.txt for
# websh, which runs as the account user and cannot read /root.
_ltd_hm_switches() {
  local _k _v
  for _k in _HM_CLI_FLOOR _HM_FPM_POOL _HM_FPM_VERSION _PHP_CRON_POOL; do
    _v=$(grep -iE "^[[:space:]]*(export[[:space:]]+)?${_k}=" /root/.barracuda.cnf 2>/dev/null \
      | tail -n 1 | sed -E 's/^[^=]*=//; s/[[:space:]]+#.*$//' | tr -d "\"' " | tr -d '\n')
    printf -v "${_k}" '%s' "${_v}"
  done
  [ -z "${_HM_CLI_FLOOR}" ] && _HM_CLI_FLOOR=7.4
  _HM_FPM_POOL=$(printf '%s' "${_HM_FPM_POOL}" | tr '[:lower:]' '[:upper:]')
  [ -z "${_HM_FPM_POOL}" ] && _HM_FPM_POOL=YES
  _PHP_CRON_POOL=$(printf '%s' "${_PHP_CRON_POOL}" | tr '[:lower:]' '[:upper:]')
  [ -z "${_PHP_CRON_POOL}" ] && _PHP_CRON_POOL=YES
  if [ -d /data/conf ] \
    && [ "$(head -c 8 /data/conf/hm-cli-floor.txt 2>/dev/null | tr -d '\n')" != "${_HM_CLI_FLOOR}" ]; then
    printf '%s\n' "${_HM_CLI_FLOOR}" > /data/conf/.hm-cli-floor.txt.new 2>/dev/null \
      && chmod 0644 /data/conf/.hm-cli-floor.txt.new \
      && mv -f /data/conf/.hm-cli-floor.txt.new /data/conf/hm-cli-floor.txt
  fi
}

# nginx sent to the panel pool, or away from it: only a config that passes
# its own test is reloaded (an invalid one on disk would turn the next
# unrelated restart into a box-wide outage).
_ltd_hm_pool_apply() {
  local _ngx _ngxW _w _live _wt=0
  if nginx -t &> /dev/null; then
    # with "wait": nginx reloads in the background and its old workers keep
    # sending the panel where the old config said until they exit, so they
    # are waited for (15 s at most) before the caller drops a pool
    _ngx=$( { tr -dc '0-9' < /run/nginx.pid; } 2> /dev/null )
    _ngxW=""
    [ "$1" = "wait" ] && [ -n "${_ngx}" ] && _ngxW=$(pgrep -P "${_ngx}" 2> /dev/null | tr '\n' ' ')
    service nginx reload &> /dev/null
    # the panel include is one of the account's includes nginx has now read:
    # the pass's own reload is not owed for it again
    _ltd_ngx_read
    while [ -n "${_ngxW}" ] && [ "${_wt}" -lt 30 ]; do
      _live=""
      for _w in ${_ngxW}; do
        kill -0 "${_w}" 2> /dev/null && _live=YES && break
      done
      [ -z "${_live}" ] && break
      sleep 0.5
      _wt=$(( _wt + 1 ))
    done
    return 0
  fi
  _ltd_notice "nginx-configtest-${_USER}" \
    "nginx -t FAILED after the control panel pool include of ${_USER} changed -- NOT reloaded" \
    "$(nginx -t 2>&1 | tail -3 | tr '\n' ' ')"
  return 1
}

#
# The panel pool's socket answers: a master accepts a connection on it. A
# socket file alone also stays behind a master that died unclean.
_ltd_hm_sock_ok() {
  [ -S "/run/$1.fpm.socket" ] || return 1
  [ -x "/opt/php$2/bin/php" ] || return 1
  "/opt/php$2/bin/php" -n -r \
    '$c = @stream_socket_client("unix://" . $argv[1], $n, $s, 2); exit($c ? 0 : 1);' \
    "/run/$1.fpm.socket" 2> /dev/null
}

#
# Pool file $1 (a new one, before it is compared with the live one) ends
# with the include of the account's own Valkey login, as valkeyacct writes it,
# while the box gives each account one and this account has it: the file it
# leaves in place then matches, and no pass reloads the pool for nothing.
_ltd_valkey_login_inc() {
  [ -e "/data/conf/valkey/acct/armed" ] || return 0
  [ -f "/data/conf/valkey/fpm/${_USER}.conf" ] || return 0
  sed -i "\|^include = /data/conf/valkey/fpm/|d" "${1}" &> /dev/null
  echo "include = /data/conf/valkey/fpm/${_USER}.con[f]" >> "${1}"
}

#
# Panel pool file $1 (a new one, before it is compared with the live one) ends
# with the include of the key by which the panel's interface knows the one
# program on this server that may call it, while root keeps such a key for
# this account (_PANEL_API, _satellite_panel_api_key). The panel's own pool
# alone gets it, never a pool of the account's sites. FPM reads the key when it
# reloads, so the key's age stands beside the include: a new key makes the
# file differ, and the pool reloads.
_ltd_panel_api_inc() {
  local _kf="/opt/etc/fpm/panel-api/${_USER}.conf"
  [ -f "${_kf}" ] && [ ! -L "${_kf}" ] || return 0
  echo "; panel interface key of $(stat -c %Y "${_kf}")" >> "${1}"
  echo "include = /opt/etc/fpm/panel-api/${_USER}.con[f]" >> "${1}"
}

#
# The control panel's own pool (_HM_FPM_POOL): oN.hm on the version
# _HM_FPM_VERSION names (empty: the box's _PHP_FPM_VERSION; one not
# installed falls back to the box default, then to the newest installed),
# running as the identity of that version's existing pool (oN.web in
# single-FPM mode, oN.<ver>.web in multi-FPM mode), so no new identity
# appears and instgrp lists it like any other pool. nginx sends the panel
# domain to it through post.d/fpm_include_panel.inc, which is written only
# while the pool's socket answers and removed when it does not: the panel
# then falls back to the account's own pool, never to nothing. NO removes
# the pool and the include. Runs after the account's own pools are set up,
# on every pass, standbys included.
_ltd_hm_pool() {
  local _hv _web _pool _pTpl _pNew _pFile _dom _inc _incTxt _old _e _chg=NO _rld=" " _rldOld=" " _pWt
  local _put=NO _fp0=""
  _pool="${_USER}.hm"
  _inc="${_dscUsr}/config/server_master/nginx/post.d"
  _dom=$(_ltd_read_in "${_dscUsr}/.drush" hostmaster.alias.drushrc.php 2>/dev/null \
    | grep "'uri'" | head -n 1 | cut -d"'" -f4 | tr -cd 'a-zA-Z0-9.-')
  if [ "${_HM_FPM_POOL}" = "NO" ] || [ -z "${_dom}" ]; then
    # the include goes first, and the pool only once nginx has reloaded
    # without it and its old workers are gone, so the panel never waits on
    # a dead socket; a config nginx refuses keeps the pool, as nginx keeps
    # its running config, which may still name it
    _old=""
    for _pFile in /opt/php*/etc/pool.d/"${_pool}".conf; do
      [ -e "${_pFile}" ] || [ -L "${_pFile}" ] || continue
      _old="${_old}${_pFile} "
    done
    if [ -e "${_inc}/fpm_include_panel.inc" ]; then
      _ltd_rm_in "${_inc}" fpm_include_panel.inc
      _chg=YES
    fi
    if [ "${_chg}" = "YES" ] || [ -n "${_old}" ]; then
      _ltd_hm_pool_apply wait || return 0
    fi
    for _pFile in ${_old}; do
      _e="${_pFile#/opt/php}"
      _e="${_e%%/*}"
      _ltd_fpm_owe "${_e}"
      rm -f -- "${_pFile}"
      _ltd_fpm_reload "${_e}"
    done
    [ -d "/var/www/phpcache/${_USER}/${_pool}" ] && rm -rf "/var/www/phpcache/${_USER}/${_pool}"
    return 0
  fi
  _hv="${_HM_FPM_VERSION//[^0-9]/}"
  [ -n "${_hv}" ] && [ -x "/opt/php${_hv}/bin/php" ] || _hv=""
  if [ -z "${_hv}" ]; then
    _hv=$(grep -iE "^[[:space:]]*(export[[:space:]]+)?_PHP_FPM_VERSION=" /root/.barracuda.cnf 2>/dev/null \
      | tail -n 1 | sed -E 's/^[^=]*=//; s/[[:space:]]+#.*$//' | tr -cd '0-9')
    [ -n "${_hv}" ] && [ -x "/opt/php${_hv}/bin/php" ] || _hv=""
  fi
  if [ -z "${_hv}" ]; then
    for _e in 86 85 84 83 82 81 80 74; do
      if [ -x "/opt/php${_e}/bin/php" ]; then
        _hv="${_e}"
        break
      fi
    done
  fi
  [ -n "${_hv}" ] || return 0
  if [ "${_ltdFpmMulti:-}" = "YES" ] || { [ -z "${_ltdFpmMulti:-}" ] \
    && [ -f "${_dscUsr}/static/control/multi-fpm.info" ] && [ -d "${_dscUsr}/tools/le" ]; }; then
    _web="${_USER}.${_hv}.web"
    _pTpl=/var/xdrago/conf/fpm-pool-foo-multi.conf
  else
    _web="${_USER}.web"
    _pTpl=/var/xdrago/conf/fpm-pool-foo.conf
  fi
  getent passwd "${_web}" > /dev/null 2>&1 || return 0
  [ -e "${_pTpl}" ] || return 0
  _pFile="/opt/php${_hv}/etc/pool.d/${_pool}.conf"
  _pNew="/opt/php${_hv}/etc/pool.d/.${_pool}.conf.new"
  rm -f -- "${_pNew}"
  cp -af "${_pTpl}" "${_pNew}"
  sed -i "s/.ftp/.web/g" "${_pNew}" &> /dev/null
  wait
  sed -i "s/\/data\/disk\/foo\/.tmp/\/home\/foo.web\/.tmp/g" "${_pNew}" &> /dev/null
  wait
  sed -i "s/foo.web/${_web}/g" "${_pNew}" &> /dev/null
  wait
  sed -i "s/THISPOOL/${_pool}/g" "${_pNew}" &> /dev/null
  wait
  sed -i "s/foo/${_USER}/g" "${_pNew}" &> /dev/null
  wait
  # the single template's header is the account's own pool name, which the
  # line above has just written: this pool keeps its own name, or it would
  # redefine the account pool on the account socket
  sed -i "s/^\[${_USER}\]$/[${_pool}]/" "${_pNew}" &> /dev/null
  wait
  # the template names its user after the pool (\$pool.web): this pool runs
  # as the identity of the version's existing pool, named outright
  sed -i "s/^user = .*/user = ${_web}/" "${_pNew}" &> /dev/null
  wait
  if [[ "${_hv}" == 8* ]] && [ -e "/opt/etc/fpm/fpm-pool-common-modern.conf" ]; then
    sed -i "s/fpm-pool-common.conf/fpm-pool-common-modern.conf/g" "${_pNew}" &> /dev/null
    wait
  elif [[ "${_hv}" == 7* ]] && [ -e "/opt/etc/fpm/fpm-pool-common-legacy.conf" ]; then
    sed -i "s/fpm-pool-common.conf/fpm-pool-common-legacy.conf/g" "${_pNew}" &> /dev/null
    wait
  fi
  # the pool runs in the account's web group once its identities have left
  # www-data, on the same terms as its other pools (see the pool loop)
  _T_WGS=$(_web_group_state "${_USER}")
  if [ "$(_web_group_conv "${_USER}" "${_T_WGS}")" = "wg-${_USER} B" ] \
    && getent group "${_T_WGS##* }" > /dev/null 2>&1 \
    && ! { [ "$(_web_group_rb "${_USER}")" = "rb" ] \
      && [[ ",$(getent group www-data | cut -d: -f4)," == *",${_USER},"* ]]; }; then
    echo "group = ${_T_WGS##* }" >> "${_pNew}"
  fi
  # the template keeps New Relic off for the panel; a version that does not
  # load New Relic gets no newrelic.* line at all (see _newrelic_in_ini)
  if ! _newrelic_in_ini "${_hv}"; then
    sed -i "/^php_admin_value\[newrelic\./d" "${_pNew}" &> /dev/null
    wait
  fi
  _ltd_valkey_login_inc "${_pNew}"
  _ltd_panel_api_inc "${_pNew}"
  # the panel pool of another version goes: the version moved. Both
  # versions' pools listen on the same socket path, and a master refuses
  # one another master still answers on, so the move runs in order: the
  # include goes and nginx reloads without it (the panel is served by the
  # account's own pool meanwhile), the old version reloads without the pool
  # and stops answering on the socket, then the new version gets the pool's
  # file and reloads onto it; a socket file nothing answers on is removed. An
  # old version that keeps the socket ends the move there (_ltd_fpm_let_go):
  # the panel stays with the account's own pool until a later pass makes it
  for _old in /opt/php*/etc/pool.d/"${_pool}".conf; do
    [ -e "${_old}" ] || [ -L "${_old}" ] || continue
    _e="${_old#/opt/php}"
    _e="${_e%%/*}"
    [ "${_e}" = "${_hv}" ] && continue
    _rldOld="${_rldOld}${_e} "
  done
  if [ "${_rldOld}" != " " ]; then
    [ -e "${_inc}/fpm_include_panel.inc" ] && _ltd_rm_in "${_inc}" fpm_include_panel.inc
    # a config nginx refuses keeps both pools until a reload goes through
    _ltd_hm_pool_apply wait || { rm -f -- "${_pNew}"; return 0; }
  fi
  for _e in ${_rldOld}; do
    _ltd_fpm_owe "${_e}"
    rm -f -- "/opt/php${_e}/etc/pool.d/${_pool}.conf"
    _chg=YES
  done
  for _e in $(printf '%s\n' ${_rldOld} | sort -u); do
    _ltd_fpm_reload "${_e}"
  done
  if ! _ltd_fpm_let_go "${_pool}" "${_hv}"; then
    rm -f -- "${_pNew}"
    if [ -e "${_inc}/fpm_include_panel.inc" ]; then
      _ltd_rm_in "${_inc}" fpm_include_panel.inc
      _chg=YES
    fi
    [ "${_chg}" = "YES" ] && _ltd_hm_pool_apply
    return 0
  fi
  if [ -f "${_pFile}" ] && [ ! -L "${_pFile}" ] && cmp -s -- "${_pNew}" "${_pFile}"; then
    rm -f -- "${_pNew}"
  else
    _ltd_fpm_owe "${_hv}"
    mv -f -- "${_pNew}" "${_pFile}"
    _rld="${_rld}${_hv} "
    _chg=YES
  fi
  if [ "${_rldOld}" != " " ]; then
    _pWt=0
    while _ltd_hm_sock_ok "${_pool}" "${_hv}" && [ "${_pWt}" -lt 20 ]; do
      sleep 0.5
      _pWt=$(( _pWt + 1 ))
    done
    _ltd_hm_sock_ok "${_pool}" "${_hv}" || rm -f -- "/run/${_pool}.fpm.socket"
    _rld="${_rld}${_hv} "
  fi
  _ltd_hm_sock_ok "${_pool}" "${_hv}" || _rld="${_rld}${_hv} "
  mkdir -p "/var/www/phpcache/${_USER}/${_pool}"
  _T_WG=$(_web_group "${_USER}")
  [ -n "${_T_WG}" ] && chgrp "${_T_WG}" "/var/www/phpcache/${_USER}/${_pool}"
  chmod 770 "/var/www/phpcache/${_USER}/${_pool}"
  for _e in $(printf '%s\n' ${_rld} | sort -u); do
    _ltd_fpm_reload "${_e}"
  done
  _pWt=0
  while ! _ltd_hm_sock_ok "${_pool}" "${_hv}" && [ "${_pWt}" -lt 30 ]; do
    sleep 0.5
    _pWt=$(( _pWt + 1 ))
  done
  _incTxt="if ( \$main_site_name = ${_dom} ) {"$'\n'"  set \$user_socket \"${_pool}\";"$'\n'"}"
  if _ltd_hm_sock_ok "${_pool}" "${_hv}"; then
    _old=$(_ltd_read_in "${_inc}" fpm_include_panel.inc 2>/dev/null)
    if [ "${_old}" != "${_incTxt}" ]; then
      _fp0="$(_ltd_ngx_fpm_fp)"
      _ltd_swap_in "${_inc}" fpm_include_panel.inc "${_incTxt}"
      _chg=YES
      _put=YES
    fi
  elif [ -e "${_inc}/fpm_include_panel.inc" ]; then
    _ltd_rm_in "${_inc}" fpm_include_panel.inc
    _chg=YES
  fi
  [ "${_chg}" = "YES" ] || return 0
  _ltd_hm_pool_apply && return 0
  [ "${_put}" = "YES" ] || return 0
  # an include written here with which nginx refuses its config does not stay:
  # every later test of the whole server's config would fail with it, whoever
  # asks. The one before comes back, and the next pass tries again
  if [ -n "${_old}" ]; then
    _ltd_swap_in "${_inc}" fpm_include_panel.inc "${_old}"
  else
    _ltd_rm_in "${_inc}" fpm_include_panel.inc
  fi
  # the same content again gives nginx nothing to reload for
  [ "${_fp0}" = "${_ltdNgxFpBefore:-}" ] && _ltdNgxFpBefore="$(_ltd_ngx_fpm_fp)"
  return 0
}

#
# nginx sent to the account's cron pools, or away from them. $1 is the new
# text of the account's fragment of the http-level map $boa_cron_socket
# (/data/conf/nginx_cron_pool.d/<account>.map; empty: no file). It stays only
# with a config that passes its own test: otherwise the previous text is put
# back and nginx keeps running what it read (status 1). With "wait" ($2),
# nginx's old workers, which still send cron calls where the old text said,
# are waited for (15 s at most) before the caller drops a cron pool.
_ltd_cron_frag_apply() {
  local _dir=/data/conf/nginx_cron_pool.d _frag _old="" _had=NO _ngx _ngxW="" _w _live _wt=0
  _frag="${_dir}/${_USER}.map"
  if [ -f "${_frag}" ]; then
    _had=YES
    _old=$(cat "${_frag}" 2> /dev/null)
  fi
  [ "${_had}" = "NO" ] && [ -z "${1}" ] && return 0
  [ "${_had}" = "YES" ] && [ -n "${1}" ] && [ "${_old}" = "${1}" ] && return 0
  [ -d /data/conf ] || return 1
  if [ -n "${1}" ]; then
    mkdir -p "${_dir}" && chmod 755 "${_dir}" || return 1
    if ! { printf '%s\n' "${1}" > "${_frag}.new" && chmod 644 "${_frag}.new" \
      && mv -f -- "${_frag}.new" "${_frag}"; }; then
      rm -f -- "${_frag}.new"
      return 1
    fi
  else
    rm -f -- "${_frag}"
  fi
  if ! nginx -t &> /dev/null; then
    _ltd_notice "nginx-configtest-${_USER}" \
      "nginx -t FAILED after the cron pool map of ${_USER} changed -- NOT reloaded, the previous map kept" \
      "$(nginx -t 2>&1 | tail -3 | tr '\n' ' ')"
    if [ "${_had}" = "YES" ]; then
      printf '%s\n' "${_old}" > "${_frag}.new" && chmod 644 "${_frag}.new" \
        && mv -f -- "${_frag}.new" "${_frag}"
    else
      rm -f -- "${_frag}"
    fi
    return 1
  fi
  _ngx=$( { tr -dc '0-9' < /run/nginx.pid; } 2> /dev/null )
  [ "${2:-}" = "wait" ] && [ -n "${_ngx}" ] && _ngxW=$(pgrep -P "${_ngx}" 2> /dev/null | tr '\n' ' ')
  service nginx reload &> /dev/null
  _ltd_ngx_read
  while [ -n "${_ngxW}" ] && [ "${_wt}" -lt 30 ]; do
    _live=""
    for _w in ${_ngxW}; do
      kill -0 "${_w}" 2> /dev/null && _live=YES && break
    done
    [ -z "${_live}" ] && break
    sleep 0.5
    _wt=$(( _wt + 1 ))
  done
  return 0
}

#
# The account's lines of the map $boa_cron_socket: one for each pool in $1
# ("<ver>|<pool> ...") whose cron pool file is there, is not in $2 (cron pool
# files going) and answers, from "<header>|<cron route>|<pool>" to the cron
# pool. The single pool is named once, on the version that serves its socket
# (during a move two versions have its file).
_ltd_cron_frag_text() {
  local _e _v _p _t _srv="" _out="" _nl=$'\n'
  for _e in ${1}; do
    _v="${_e%%|*}"
    _p="${_e#*|}"
    _t="${_USER}.c${_v}"
    case " ${2} " in *" /opt/php${_v}/etc/pool.d/${_t}.conf "*) continue ;; esac
    [ -f "/opt/php${_v}/etc/pool.d/${_t}.conf" ] || continue
    if [ "${_p}" = "${_USER}" ]; then
      [ -n "${_srv}" ] || _srv=$(_ltd_fpm_sock_ver "/run/${_USER}.fpm.socket")
      [ "${_srv:-x}" = "${_v}" ] || continue
    fi
    _ltd_hm_sock_ok "${_t}" "${_v}" || continue
    _out="${_out}${_out:+${_nl}}\"1|1|${_p}\" ${_t};"
  done
  printf '%s' "${_out}"
}

#
# The cron pool of pool $2 on version $1, made aside at $3 from that pool's
# final file: its own name and socket, the identity named outright (the file
# names it after the pool, as $pool.web), two workers, 540 s, and
# max_execution_time 540 right above the common include, which sets 180: FPM
# applies a pool's php_admin_value lines last first, so the first of a name
# is the one that stands. The rest is the pool's own, line for line and in
# its order, its Valkey login line included, so a line another writer puts in
# both files (instgrp's web group, valkeyacct's include) leaves the pair alike
# and the next pass changes nothing. Status 1, and nothing made, for a file
# that does not read as expected.
_ltd_cron_pool_make() {
  local _v="${1}" _p="${2}" _new="${3}" _t="${_USER}.c${1}"
  rm -f -- "${_new}"
  cp -af -- "/opt/php${_v}/etc/pool.d/${_p}.conf" "${_new}" || return 1
  if ! sed -i -e "s/^\[${_p//./\\.}\]\$/[${_t}]/" \
    -e "s|^listen = .*|listen = /run/${_t}.fpm.socket|" \
    -e "s/^user = .*/user = ${_p}.web/" \
    -e "s/^pm\.max_children = .*/pm.max_children = 2/" \
    -e "s/^request_terminate_timeout = .*/request_terminate_timeout = 540s/" \
    -e '/^php_admin_value\[max_execution_time\]/d' "${_new}" &> /dev/null; then
    rm -f -- "${_new}"
    return 1
  fi
  if ! awk '!_d && /^include = \/opt\/etc\/fpm\/fpm-pool-common/ {
      print "php_admin_value[max_execution_time] = 540"; _d = 1 }
    { print }
    END { exit (_d ? 0 : 1) }' "${_new}" > "${_new}.met" 2> /dev/null; then
    rm -f -- "${_new}" "${_new}.met"
    return 1
  fi
  cat "${_new}.met" > "${_new}"
  rm -f -- "${_new}.met"
  if ! grep -qxF "[${_t}]" "${_new}" || ! grep -qxF "user = ${_p}.web" "${_new}" \
    || ! grep -qxF "listen = /run/${_t}.fpm.socket" "${_new}" \
    || ! grep -qxF "pm.max_children = 2" "${_new}" \
    || ! grep -qxF "php_admin_value[max_execution_time] = 540" "${_new}" \
    || ! grep -qxF "request_terminate_timeout = 540s" "${_new}"; then
    rm -f -- "${_new}"
    return 1
  fi
  return 0
}

#
# The cron-only pool of each of the account's pools (_PHP_CRON_POOL, on by
# default): <account>.c<ver> (o1.c84) on the version of the pool it twins,
# the single pool oN or a multi-FPM pool oN.<ver>, PHP 7.3 and newer (no
# Drupal 9.5 runs below). It is a copy of that pool (_ltd_cron_pool_make), so
# a scheduled cron run is the same web request in the same sandbox, only
# allowed 540 s instead of 180 s; the pool's own settings (_CHILD_MAX_FPM,
# _PHP_FPM_TIMEOUT) never reach it. nginx picks it only in the Drupal 8+ cron
# locations, only for a call carrying the header BOA's panel adds to its own
# cron call to a Drupal 9.5+ site, whose queues run inside the core cron lock
# (900 s), through the http-level map $boa_cron_socket and the account's
# root-only fragment, which names the account's own pools only and only cron
# pools that answer: with no line, the call goes to the account's pool and
# its 180 s, as before. ngxstore refuses the cron pool's name and the map's
# variables in every file the account writes, so no visitor location reaches
# it. Never reloaded on its own: one master per version loads every pool, and
# a reload cuts every request older than 5 s in all of them; a version is
# reloaded here only when a cron pool file of it changed or one is not up.
# NO, or a pool gone, removes the fragment's line first, then the file.
_ltd_cron_pool() {
  local _multi=NO _pf _v _p _t _e _tFile _tNew _want=" " _gone="" _rld=" " _pWt _up
  if [ "${_ltdFpmMulti:-}" = "YES" ] || { [ -z "${_ltdFpmMulti:-}" ] \
    && [ -f "${_dscUsr}/static/control/multi-fpm.info" ] && [ -d "${_dscUsr}/tools/le" ]; }; then
    _multi=YES
  fi
  if [ "${_PHP_CRON_POOL}" != "NO" ]; then
    for _pf in /opt/php*/etc/pool.d/"${_USER}".conf /opt/php*/etc/pool.d/"${_USER}".[0-9]*.conf; do
      [ -f "${_pf}" ] && [ ! -L "${_pf}" ] || continue
      _v="${_pf#/opt/php}"
      _v="${_v%%/*}"
      [[ "${_v}" =~ ^[0-9][0-9]$ ]] && [ "${_v}" -ge 73 ] || continue
      [ -x "/opt/php${_v}/bin/php" ] || continue
      _p="${_pf##*/}"
      _p="${_p%.conf}"
      # the pools of the mode in force: the other mode's go with the switch
      if [ "${_multi}" = "YES" ]; then
        [ "${_p}" = "${_USER}.${_v}" ] || continue
      else
        [ "${_p}" = "${_USER}" ] || continue
      fi
      grep -qxF "[${_p}]" "${_pf}" || continue
      _want="${_want}${_v}|${_p} "
    done
  fi
  for _tFile in /opt/php*/etc/pool.d/"${_USER}".c[0-9]*.conf; do
    [ -e "${_tFile}" ] || [ -L "${_tFile}" ] || continue
    _v="${_tFile#/opt/php}"
    _v="${_v%%/*}"
    if [ "${_tFile##*/}" = "${_USER}.c${_v}.conf" ] && [ -f "${_tFile}" ] \
      && [ ! -L "${_tFile}" ]; then
      case "${_want}" in *" ${_v}|"*) continue ;; esac
    fi
    _gone="${_gone}${_tFile} "
  done
  if [ -n "${_gone}" ]; then
    # nginx stops sending calls to them first; a config nginx refuses keeps
    # them, as nginx keeps its running config, which may still name them
    _ltd_cron_frag_apply "$(_ltd_cron_frag_text "${_want}" "${_gone}")" wait || return 0
    for _tFile in ${_gone}; do
      _e="${_tFile#/opt/php}"
      _e="${_e%%/*}"
      _ltd_fpm_owe "${_e}"
      rm -f -- "${_tFile}"
      case "${_rld}" in *" ${_e} "*) ;; *) _rld="${_rld}${_e} " ;; esac
    done
    for _e in ${_rld}; do
      _ltd_fpm_reload "${_e}"
    done
    _rld=" "
  fi
  for _e in ${_want}; do
    _v="${_e%%|*}"
    _p="${_e#*|}"
    _t="${_USER}.c${_v}"
    _tFile="/opt/php${_v}/etc/pool.d/${_t}.conf"
    _tNew="/opt/php${_v}/etc/pool.d/.${_t}.conf.new"
    _ltd_cron_pool_make "${_v}" "${_p}" "${_tNew}" || continue
    if [ -f "${_tFile}" ] && [ ! -L "${_tFile}" ] && cmp -s -- "${_tNew}" "${_tFile}"; then
      rm -f -- "${_tNew}"
      _ltd_hm_sock_ok "${_t}" "${_v}" && continue
    else
      _ltd_fpm_owe "${_v}"
      mv -f -- "${_tNew}" "${_tFile}"
    fi
    case "${_rld}" in *" ${_v} "*) ;; *) _rld="${_rld}${_v} " ;; esac
  done
  for _e in ${_rld}; do
    _ltd_fpm_reload "${_e}"
  done
  if [ "${_rld}" != " " ]; then
    _pWt=0
    while [ "${_pWt}" -lt 30 ]; do
      _up=YES
      for _e in ${_want}; do
        _v="${_e%%|*}"
        case "${_rld}" in *" ${_v} "*) ;; *) continue ;; esac
        _ltd_hm_sock_ok "${_USER}.c${_v}" "${_v}" || { _up=NO; break; }
      done
      [ "${_up}" = "YES" ] && break
      sleep 0.5
      _pWt=$(( _pWt + 1 ))
    done
  fi
  _ltd_cron_frag_apply "$(_ltd_cron_frag_text "${_want}" "")"
  return 0
}

#
# The new panel (_PANEL_UI): a program of its own at /app/ on the control
# panel's name, beside that panel, which it asks for everything (_PANEL_API).
# Its code is root's, a folder for each version below /data/all/panel-ui, and
# BOA.sh.txt alone brings and removes it and names the version in force in
# current.txt there. The account's Octopus pass, once it has found all
# that needs, leaves /etc/boa/control/panel-ui.<account>.txt, and takes
# it away with the switch. This worker makes and heals the rest: the PHP pool
# <account>.u<ver>, and one file with the addresses, which the panel's vhost
# alone includes (config/includes/ai_policy/<panel>.conf.ui; the panel's own
# HTTPS proxy does not read that folder, and its generator leaves a name that
# does not end in .conf alone). Without that mark it only takes away what it
# made. A pool is named after its version, so another PHP gets a pool beside
# the old one and two masters never want one socket.
_LTD_UI_PHP=""
_LTD_UI_CODE=/data/all/panel-ui
_LTD_UI_REC=/data/conf/nginx_panel_ui.d
_LTD_UI_STATE=/var/backups/ltd/panelui

#
# PHP version $1 (its digits) is installed here, with its FPM.
_ltd_ui_php_here() {
  [ -x "/opt/php${1}/bin/php" ] && [ -e "/etc/init.d/php${1}-fpm" ]
}

#
# The PHP version the new panel runs on (_LTD_UI_PHP): 8.5, and 8.6 on a server
# that has that one alone; but for an hour after another did not come up
# (_uiPhAt) or was refused (_uiNoAt) the one whose pool the addresses name ($1).
# Status 1: there is neither.
_ltd_ui_php() {
  local _first=""
  if [ "$(( _now - _uiPhAt ))" -lt 3600 ] || [ "$(( _now - _uiNoAt ))" -lt 3600 ]; then
    _first="${1}"
  fi
  for _LTD_UI_PHP in ${_first} 85 86; do
    _ltd_ui_php_here "${_LTD_UI_PHP}" && return 0
  done
  return 1
}

#
# The PHP version (its digits) the panel's own pool runs on, by where its file
# lies. Of two, as while it moves to another version, the one whose master has
# the socket, as nginx sends the panel there; with nobody at it, the oldest.
_ltd_ui_hm_php() {
  local _f _e _v="" _two=NO
  for _f in /opt/php*/etc/pool.d/"${_USER}".hm.conf; do
    [ -f "${_f}" ] || continue
    _e="${_f#/opt/php}"
    _e="${_e%%/*}"
    [[ "${_e}" =~ ^[0-9]+$ ]] || continue
    [ -z "${_v}" ] || _two=YES
    if [ -z "${_v}" ] || [ "${_e}" -lt "${_v}" ]; then
      _v="${_e}"
    fi
  done
  if [ "${_two}" = "YES" ]; then
    _e=$(_ltd_fpm_sock_ver "/run/${_USER}.hm.fpm.socket")
    _v="${_e:-${_v}}"
  fi
  printf '%s' "${_v}"
}

#
# Version $1 of the program is on this server, whole enough to be named: its
# folder gets its name only once everything is in it.
_ltd_ui_ver_ok() {
  [[ "${1:-}" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || return 1
  [ -f "${_LTD_UI_CODE}/${1}/index.php" ] && [ ! -L "${_LTD_UI_CODE}/${1}" ] \
    && [ -d "${_LTD_UI_CODE}/${1}/public" ]
}

#
# The account's own panel has an answer for who comes to its front page with a
# session of it. That answer came to the panel's code later than the new panel
# itself, and comes to an account with its Octopus pass, while this worker comes
# with BOA's scripts: an older panel would say "not found", or ask who is signed
# in for the password. Only one of the account's own panel platforms is looked
# at, whatever its alias says. Version $1 of the program, too, has to know what
# the panel gives along: the one before may be back in its place.
_ltd_ui_front() {
  local _r
  [ -f "${_LTD_UI_CODE}/${1}/src/PassCookie.php" ] || return 1
  _r=$(_ltd_read_in "${_dscUsr}/.drush" hostmaster.alias.drushrc.php 2> /dev/null \
    | grep "'root'" | head -n 1 | cut -d"'" -f4)
  case "${_r}" in
    "${_dscUsr}/aegir/distro/"*) ;;
    *) return 1 ;;
  esac
  _r=$(_ltd_read_in "${_r}/profiles/hostmaster/modules/aegir/hosting/api" hosting_api.pass.inc 2> /dev/null \
    | grep -c "^define('HOSTING_API_PASS_STAYS', ")
  [ "${_r}" = "1" ]
}

#
# The new panel's addresses for nginx: panel $1, version $2 ("-": none on this
# server), and with $3 YES the way in from the panel's front page. Its first
# line says what the text was made for, and is read back from root's record.
#
# The locations stand in a file read before BOA's own rules, yet every rule of
# the vhost's server level (a banned address, a crawler, a secret path) runs
# first: nginx picks a location only after those. Two rules here are such rules
# themselves: the one for a suspended account gives nothing but the notice its
# sites give, and the way in nothing but the address of the new panel. The
# panel's database login is a FastCGI parameter of the server level, which a
# location inherits only while it has none of its own: here each one is written
# out. The program's own errors are its own pages, and a pool that does not
# answer is a page of nginx's, as is a program that dies once it is known not
# to answer ($3 NO); without an error_page here the server level's would hand
# the request to the panel. The two rules at the top of /app/ are not asked for
# the static files below it, which are the same for everybody.
_ltd_ui_text() {
  local _dom="${1}" _ver="${2}" _in="${3}" _t="" _p
  _t="# panel-ui ${_USER} ${_dom} ${_ver} ${_in}"$'\n'
  _t="${_t}# Written by BOA's worker, which puts it back when it is changed."$'\n'
  IFS= read -r -d '' _p <<'LTDUISUSP'
### While the account is suspended the panel's front page and every address of
### the new panel answer as the account's sites do (global-mode.inc), before
### the way in and before the program. nginx looks for root's flag itself, so
### it holds from the moment "boa suspend" returns until "boa unsuspend" takes
### the flag away, with no reload. Its file cache would go on with the answer
### it has for a minute and a half, so this vhost does without it.
open_file_cache off;
if ( -f /data/conf/suspended/@ACCT@.pid ) {
  rewrite "^/(?:app(?:/.*)?)?$" /app/_suspended last;
}
location = /app/_suspended {
  internal;
  default_type text/html;
  charset utf-8;
  add_header Retry-After "3600" always;
  add_header Cache-Control "no-store, must-revalidate" always;
  add_header X-Accel-Expires "0" always;
  add_header X-Content-Type-Options "nosniff" always;
  add_header X-Frame-Options "SAMEORIGIN" always;
  return 503 '<!doctype html><title>Site temporarily unavailable</title><h1>Site temporarily unavailable</h1><p>Please check back later or contact the site owner.</p>';
}
LTDUISUSP
  _t="${_t}${_p/@ACCT@/${_USER}}"
  if [ "${_in}" = "YES" ]; then
    if _ltd_ui_front "${_ver}"; then
      IFS= read -r -d '' _p <<'LTDUIFRONT'
### The panel's front page opens the new panel. Not a location: one of the
### account's own for the same address would stand against it. Any other
### request for that page goes on as it did.
###
### A browser sends its session of the panel over HTTPS alone, so whoever
### comes over plain HTTP is led there first. Without a session the way is
### to the new panel itself. With one it is to the panel's own address that
### signs the person in there.
###
### But not from a page of this host: the panel's logo, its own sign-in and
### "Legacy panel" in the new one lead to the front page as well, and mean the
### panel itself. The browser says so, or the address of the page before does:
### one sign is enough, as a page loaded again can lose either. Nor where the
### owner's list of addresses closes the panel ($boa_ua_lk_self, not set
### without such a list).
set $boa_ui_in "$request_method:$uri:$arg_q";
set $boa_ui_by "";
if ( $boa_ui_in ~ "^(?:GET|HEAD):/:$" ) {
  set $boa_ui_in "front|$scheme:$http_x_forwarded_proto|$cache_uid";
  set $boa_ui_by "$boa_ua_lk_self|$host|$http_sec_fetch_site|$http_referer";
}
if ( $boa_ui_in ~ "^front\|http:(?!https\|)" ) {
  return 302 https://$host/;
}
if ( $boa_ui_in ~ "^front\|[^|]*\|$" ) {
  return 302 https://$host/app/;
}
if ( $boa_ui_by ~* "^(?!1\|)[^|]*\|([^|]+)\|(?!same-origin\|)[^|]*\|(?!https?://\1(?::[0-9]+)?(?:/|$))" ) {
  return 302 https://$host/new-panel;
}
LTDUIFRONT
    else
      IFS= read -r -d '' _p <<'LTDUIIN'
### The panel's front page leads whoever is not signed in to the panel itself
### to the new one. Not a location: one of the account's own for the same
### address would stand against it. Any other request for that page goes on as
### it did.
set $boa_ui_in "$request_method:$uri:$cache_uid:$arg_q";
if ( $boa_ui_in ~ "^(?:GET|HEAD):/::$" ) {
  return 302 https://$host/app/;
}
LTDUIIN
    fi
    _t="${_t}${_p}"
  fi
  IFS= read -r -d '' _p <<'LTDUITOP'
### $boa_ua_lk_self is set at the server level where the owner's list of
### addresses for /user and /admin names the panel; the line here lets nginx
### know the name where there is no such list.
location = /app {
  set $boa_ua_lk_self "";
  return 301 https://$host/app/;
}
location @boa_panel_ui_off {
  default_type text/html;
  charset utf-8;
  add_header X-Content-Type-Options "nosniff" always;
  add_header X-Frame-Options "SAMEORIGIN" always;
  add_header Cache-Control "no-store" always;
  return 503 '<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Not available</title></head><body><p>The new control panel is not available at the moment. Please try again in a few minutes.</p><p><a href="/user">Open the legacy panel</a></p></body></html>';
}
location ^~ /app/ {
  uninitialized_variable_warn off;
  if ( $boa_ua_lk_self = "1" ) {
    return 403;
  }
  if ( $boa_visitor_scheme != "https" ) {
    return 301 https://$host$request_uri;
  }
LTDUITOP
  _t="${_t}${_p}"
  if [ "${_ver}" = "-" ]; then
    IFS= read -r -d '' _p <<'LTDUINONE'
  error_page 503 = @boa_panel_ui_off;
  return 503;
}
LTDUINONE
    _t="${_t}${_p}"
    printf '%s' "${_t%$'\n'}"
    return 0
  fi
  IFS= read -r -d '' _p <<'LTDUIAPP'
  client_max_body_size 1m;
  error_page @E500@502 504 = @boa_panel_ui_off;
  fastcgi_intercept_errors @ERRS@;
  fastcgi_cache off;
  fastcgi_read_timeout 95s;
  ### The last one is sent by nginx here as well; a location with a line of
  ### its own inherits none, so the server's three stand here too.
  fastcgi_hide_header Link;
  fastcgi_hide_header X-Generator;
  fastcgi_hide_header X-Powered-By;
  fastcgi_hide_header X-Content-Type-Options;
  fastcgi_param QUERY_STRING $query_string;
  fastcgi_param REQUEST_METHOD $request_method;
  fastcgi_param CONTENT_TYPE $content_type;
  fastcgi_param CONTENT_LENGTH $content_length;
  fastcgi_param REQUEST_URI $request_uri;
  fastcgi_param SERVER_PROTOCOL $server_protocol;
  fastcgi_param GATEWAY_INTERFACE CGI/1.1;
  fastcgi_param REDIRECT_STATUS 200;
  fastcgi_param SCRIPT_FILENAME @CODE@/@VER@/index.php;
  fastcgi_param SCRIPT_NAME /app/index.php;
  fastcgi_param SERVER_NAME $host;
  fastcgi_param SERVER_PORT 443;
  fastcgi_param REQUEST_SCHEME https;
  fastcgi_param HTTPS on;
  fastcgi_param HTTP_HOST $host;
  fastcgi_param HTTP_PROXY "";
  ### Who asks, as BOA's own settings read it: the client nginx resolved when
  ### it differs from the peer, else what a proxy on this server says.
  fastcgi_param BOA_NGINX_CLIENT $remote_addr;
  fastcgi_param REMOTE_ADDR $realip_remote_addr;
  fastcgi_param SERVER_ADDR $server_addr;
  fastcgi_param HTTP_X_REAL_IP $http_x_real_ip;
  fastcgi_param PANEL_UI_HOST @DOM@;
  fastcgi_param PANEL_UI_API http://127.0.0.1/aegir-api/v1/;
  fastcgi_param PANEL_UI_VERSION @VER@;
  fastcgi_param PANEL_UI_STATIC /app/static/@VER@/;
  fastcgi_param PANEL_UI_FILES /app/_files/;
  fastcgi_pass unix:/run/@POOL@.fpm.socket;
  ### The version is in the address: a page the version before drew goes on
  ### getting its own files, and a browser may keep each for good.
  location ~ "^/app/static/(?<boa_ui_ver>[0-9]+(?:\.[0-9]+)+)(?<boa_ui_file>(?:/[A-Za-z0-9_][A-Za-z0-9._-]*)+)$" {
    access_log off;
    log_not_found off;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header Cache-Control "public, max-age=31536000, immutable";
    alias @CODE@/$boa_ui_ver/public$boa_ui_file;
  }
}
### A backup file the program names in X-Accel-Redirect; the folder of a
### random name it lies in stands in no file nginx reads.
location ^~ /app/_files/ {
  internal;
  log_not_found off;
  add_header X-Content-Type-Options "nosniff" always;
  add_header X-Frame-Options "SAMEORIGIN" always;
  alias /data/disk/@ACCT@/backup-exports/;
}
LTDUIAPP
  _t="${_t}${_p}"
  if [ "${_in}" = "YES" ]; then
    _t="${_t/@E500@/}"
    _t="${_t/@ERRS@/off}"
  else
    _t="${_t/@E500@/500 }"
    _t="${_t/@ERRS@/on}"
  fi
  _t="${_t//@CODE@/${_LTD_UI_CODE}}"
  _t="${_t//@VER@/${_ver}}"
  _t="${_t//@DOM@/${_dom}}"
  _t="${_t//@POOL@/${_USER}.u${_LTD_UI_PHP}}"
  _t="${_t//@ACCT@/${_USER}}"
  printf '%s' "${_t%$'\n'}"
}

#
# nginx reloaded, and waited for until every worker of before is gone or has
# stopped taking new connections (60 s at most: on a server with many vhosts
# the master reads for seconds), so that what is asked next is answered by the
# config just read. Status 1: the init script, which tests the config itself,
# did not reload the nginx that runs.
_ltd_ui_ngx_reload() {
  local IFS=$' \t\n' _ngx _ngxW="" _w _live _wt=0
  _ngx=$( { tr -dc '0-9' < /run/nginx.pid; } 2> /dev/null )
  [ -n "${_ngx}" ] && _ngxW=$(pgrep -P "${_ngx}" 2> /dev/null | tr '\n' ' ')
  if ! service nginx reload &> /dev/null \
    && [ -n "${_ngx}" ] && kill -0 "${_ngx}" 2> /dev/null; then
    return 1
  fi
  while [ -n "${_ngxW}" ] && [ "${_wt}" -lt 120 ]; do
    _live=""
    for _w in ${_ngxW}; do
      [ -d "/proc/${_w}" ] || continue
      grep -qa 'worker process is shutting down' "/proc/${_w}/cmdline" 2> /dev/null && continue
      _live=YES
      break
    done
    [ -z "${_live}" ] && break
    sleep 0.5
    _wt=$(( _wt + 1 ))
  done
  return 0
}

#
# What nginx reads of the addresses of panel $1 is what the account's file
# says. With the account store armed (_NGINX_ACCT_STORE) that is a copy root's
# ngxstore makes at each reload, and it keeps the one before where nginx
# refuses the new one: a test asked before the reload does not see that.
_ltd_ui_stored() {
  local _s="/etc/nginx/boa-acct.d/${_USER}" _c="config/includes/ai_policy/${1}.conf.ui" _f
  [ -d "${_s}" ] && [ -x "/opt/local/bin/ngxstore" ] \
    && grep -qE "^[[:space:]]*(export[[:space:]]+)?_NGINX_ACCT_STORE=[\"']?YES" /root/.barracuda.cnf 2> /dev/null \
    || return 0
  _f=$(/opt/local/bin/ngxstore canon "${_dscUsr}/${_c}" 2> /dev/null)
  [ "${_f}" = "$(sed 1d "${_s}/${_c}" 2> /dev/null)" ]
}

#
# Every addresses file in the current (pinned) folder removed but that of panel
# $1. The ending is this worker's own, so one that a killed run left there
# under another name goes too. Status 1: something with it is still there.
_ltd_ui_rm_here() {
  local _f _rc=0
  for _f in ./*.conf.ui; do
    [ -e "${_f}" ] || [ -L "${_f}" ] || continue
    [ "${_f}" = "./${1}.conf.ui" ] && continue
    rm -rf -- "${_f}"
    if [ -e "${_f}" ] || [ -L "${_f}" ]; then
      _rc=1
    fi
  done
  return "${_rc}"
}

#
# The same in the account's folder. Status 1 too where that, or one above it,
# is no real folder: it is not entered, and nginx may read a file through it.
# With no such folder there is nothing to remove.
_ltd_ui_rm() {
  local _d
  for _d in "${_dscUsr}/config" "${_dscUsr}/config/includes" "${_dscUsr}/config/includes/ai_policy"; do
    [ -L "${_d}" ] && return 1
    [ -e "${_d}" ] || return 0
  done
  _ltd_in_real_dir "${_d}" _ltd_ui_rm_here "${1}"
}

#
# The addresses nginx was last seen to take: root's record, but what
# <account>.owed says while there is one (see _ltd_ui_put).
_ltd_ui_taken() {
  local _f="${_LTD_UI_REC}/${_USER}.conf"
  [ -f "${_LTD_UI_STATE}/${_USER}.owed" ] && _f="${_LTD_UI_STATE}/${_USER}.owed"
  [ -f "${_f}" ] && [ ! -L "${_f}" ] && cat "${_f}" 2> /dev/null
}

#
# Text $1 put as the addresses of panel $2, or with no text taken away: first
# as root's own record, by which ngxstore knows the account's file as this
# worker's, then as that file, the only one of its ending there. It stays only
# with a config that passes its own test, else both are put back as they were
# (status 1), which is said. Under the lock of BOA's other nginx writers.
# Status 2: nothing changed, the lock was busy or the account's folder is not a
# real one. From before the first change until a reload has gone through,
# <account>.owed in the state folder holds the text nginx was last seen to
# take, an empty line for none: this worker can be killed at any line, so what
# is on disk then is not what nginx has, nor what to go back to. The next run
# puts it again, and no pool goes while it is there, but for an old PHP
# (_ltd_panel_ui).
_ltd_ui_put() (
  IFS=$' \t\n'
  _txt="${1}"
  _dom="${2}"
  _rec="${_LTD_UI_REC}/${_USER}.conf"
  _inc="${_dscUsr}/config/includes"
  _dir="${_inc}/ai_policy"
  _owed="${_LTD_UI_STATE}/${_USER}.owed"
  _was=""
  _rc=0
  { exec 8> /run/boa_nginx_config.lock; } 2> /dev/null
  flock -w 30 8 2> /dev/null || exit 2
  _old=$(_ltd_ui_taken)
  read -r _ _ _ _was _ <<< "${_old%%$'\n'*}"
  [[ "${_was}" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || _was=""
  if [ -z "${_txt}" ]; then
    if ! _ltd_ui_rm ""; then
      _ltd_notice "panel-ui-off-${_USER}" \
        "The addresses of the new panel of ${_USER} could not be taken away" \
        "config/includes/ai_policy in the account, or a folder above it, is not a folder of its own: they stay until it is"
      exit 1
    fi
    _ltd_in_real_dir "${_inc}" rmdir ./ai_policy 2> /dev/null
    # a config nginx refuses now is refused for something else, and it goes
    # on with the one it has until a reload goes through: the record stays
    # until then, so the next run asks again
    nginx -t &> /dev/null && _ltd_ui_ngx_reload 8>&- || exit 1
    [ -z "${_was}" ] || _ltd_ui_stored "${_was}" || exit 1
    rm -f -- "${_rec}" "${_owed}"
    rmdir "${_LTD_UI_REC}" 2> /dev/null
    exit 0
  fi
  _ltd_in_real_dir "${_inc}" mkdir -p ./ai_policy 2> /dev/null
  _ltd_in_real_dir "${_dir}" true || exit 2
  if ! { mkdir -p "${_LTD_UI_STATE}" && chmod 700 "${_LTD_UI_STATE}" \
    && printf '%s\n' "${_old}" > "${_owed}.new" && mv -f -T -- "${_owed}.new" "${_owed}" \
    && mkdir -p "${_LTD_UI_REC}" && chmod 700 "${_LTD_UI_REC}" \
    && ( umask 077; printf '%s\n' "${_txt}" > "${_rec}.new" ) \
    && mv -f -T -- "${_rec}.new" "${_rec}"; }; then
    rm -f -- "${_rec}.new" "${_owed}.new"
    exit 2
  fi
  _ltd_swap_in "${_dir}" "${_dom}.conf.ui" "${_txt}" || _rc=1
  _ltd_ui_rm "${_dom}"
  if [ "${_rc}" = "0" ] && nginx -t &> /dev/null; then
    if ! _ltd_ui_ngx_reload 8>&-; then
      _why="its own test passed, but the init script's, right before the reload, did not"
    elif _ltd_ui_stored "${_dom}"; then
      rm -f -- "${_owed}"
      exit 0
    else
      _why="with the account store: see /var/log/boa/ngxstore.incident.log"
    fi
  else
    _why=$(nginx -t 2>&1 | tail -3 | tr '\n' ' ')
  fi
  # the record last: once it says the same as <account>.owed again, so does the
  # account's file
  [ -z "${_was}" ] || _ltd_swap_in "${_dir}" "${_was}.conf.ui" "${_old}"
  _ltd_ui_rm "${_was}"
  if [ -n "${_was}" ]; then
    ( umask 077; printf '%s\n' "${_old}" > "${_rec}.new" ) && mv -f -T -- "${_rec}.new" "${_rec}"
  else
    rm -f -- "${_rec}"
    rmdir "${_LTD_UI_REC}" 2> /dev/null
  fi
  _ltd_notice "nginx-configtest-${_USER}" \
    "nginx -t FAILED after the addresses of the new panel of ${_USER} changed -- NOT reloaded, put back, tried again in an hour" \
    "${_why}"
  exit 1
)

#
# The new panel beside panel $1 answers through nginx on this server, as a visitor
# behind one of its HTTPS proxies reaches it: the program runs, and the panel
# behind it answered. Asked again for $2 seconds.
_ltd_ui_alive() {
  local _a _end=$(( SECONDS + ${2:-0} ))
  while :; do
    _a=$(curl -s -m 10 -A iCab -H "Host: ${1}" -H "X-Forwarded-Proto: https" \
      -w '|%{http_code}' "http://127.0.0.1/app/health" 2> /dev/null | tr -d '\r\n')
    [ "${_a}" = "ok|200" ] && return 0
    [ "${SECONDS}" -lt "${_end}" ] || return 1
    sleep 1
  done
}

#
# The new panel's pool, made aside at $1 for the system user $2, whose
# temporary folder it has. The lines above the common include win over it (FPM
# applies a pool's php_admin_value lines last first, so the first of a name
# stands), and below it a plain setting wins. Two to four workers, one less
# than the server has cores, and a short queue, so a full pool answers at once
# instead of holding everybody. A request is 1 MB at most and nothing is
# uploaded. The code is read at its parent folder, never at a version: a new
# version then changes no pool and reloads no PHP. What PHP logs goes to a
# file of its own (_ltd_ui_log) without the arguments of a call, which can be
# what a person typed. The list of functions switched off is the template's
# own (see _ltd_pool_deny_heal).
_ltd_ui_pool_make() {
  local _new="${1}" _web="${2}" _ref _n
  _ref=$(grep -m 1 '^php_admin_value\[disable_functions\]' /var/xdrago/conf/fpm-pool-foo-multi.conf 2> /dev/null)
  [ -n "${_ref}" ] && [ -e "/opt/etc/fpm/fpm-pool-common-modern.conf" ] || return 1
  _n=$(( ${_CPU_NR:-2} - 1 ))
  [ "${_n}" -ge 2 ] || _n=2
  [ "${_n}" -le 4 ] || _n=4
  rm -f -- "${_new}"
  {
    echo "[${_USER}.u${_LTD_UI_PHP}]"
    echo
    echo "user = ${_web}"
    echo "listen = /run/${_USER}.u${_LTD_UI_PHP}.fpm.socket"
    echo
    echo "php_admin_value[memory_limit] = 128M"
    echo "php_admin_value[post_max_size] = 1M"
    echo "php_admin_value[upload_max_filesize] = 1M"
    echo "php_admin_flag[file_uploads] = off"
    echo "php_admin_value[max_execution_time] = 60"
    echo "php_admin_value[max_input_time] = 30"
    echo "php_admin_value[default_socket_timeout] = 35"
    echo
    echo "include = /opt/etc/fpm/fpm-pool-common-modern.conf"
    echo
    echo "listen.backlog = 16"
    echo "pm.max_children = ${_n}"
    echo "request_terminate_timeout = 90s"
    echo
    echo "php_admin_flag[log_errors] = on"
    echo "php_admin_flag[display_errors] = off"
    echo "php_admin_value[error_log] = /var/log/php/panel-ui-${_USER}.log"
    echo "php_admin_flag[zend.exception_ignore_args] = on"
    echo
    echo "php_admin_value[sys_temp_dir] = \"/home/${_web}/.tmp\""
    echo "php_admin_value[upload_tmp_dir] = \"/home/${_web}/.tmp\""
    echo "php_admin_value[session.save_path] = \"/home/${_web}/.tmp\""
    echo "php_admin_value[soap.wsdl_cache_dir] = \"/home/${_web}/.tmp\""
    echo "php_admin_value[open_basedir] = \"${_LTD_UI_CODE}:/home/${_web}/.tmp\""
    echo
    echo "${_ref}"
  } > "${_new}" || return 1
  # off where this PHP loads New Relic, and no line of it where it does not
  if _newrelic_in_ini "${_LTD_UI_PHP}"; then
    {
      echo "php_admin_value[newrelic.license] = \"\""
      echo "php_admin_value[newrelic.enabled] = \"false\""
    } >> "${_new}"
  fi
  # the account's own web group, once its pools run in it: as the panel's pool
  grep -h '^group = ' /opt/php*/etc/pool.d/"${_USER}".hm.conf 2> /dev/null | tail -n 1 >> "${_new}"
  _ltd_panel_api_inc "${_new}"
  return 0
}

#
# The file the pool's PHP logs to, for its user $1. FPM drops what a worker
# writes, no worker can make a file in this folder, and the system log's
# socket is closed to every account (RESTRICT_SYSLOG in csf.conf), so root
# makes the file and keeps it at 10 MB, with the one before beside it.
_ltd_ui_log() {
  local _f="/var/log/php/panel-ui-${_USER}.log" _s
  _s=$(stat -c '%F|%U|%s' -- "${_f}" 2> /dev/null)
  if [ "${_s%%|*}" = "regular file" ] && [ "${_s##*|}" -gt 10485760 ]; then
    mv -f -T -- "${_f}" "${_f}.1"
    _s=""
  fi
  case "${_s}" in "regular file|${1}|"*|"regular empty file|${1}|"*) return 0 ;; esac
  [ -d "${_f%/*}" ] || return 0
  if [ -e "${_f}" ] || [ -L "${_f}" ]; then
    rm -rf -- "${_f}"
  fi
  install -m 0600 -o "${1}" -g root /dev/null "${_f}"
}

#
# Whether somebody is at the socket of the new panel's pool: 0 it takes a
# connection, 2 its queue is full (Linux says so at once, with errno 11), 1
# nobody is there.
_ltd_ui_sock() {
  local _s="/run/${_USER}.u${_LTD_UI_PHP}.fpm.socket"
  [ -S "${_s}" ] || return 1
  "/opt/php${_LTD_UI_PHP}/bin/php" -n -r \
    '$c = @stream_socket_client("unix://" . $argv[1], $n, $s, 2); exit($c ? 0 : ($n == 11 ? 2 : 1));' \
    "${_s}" 2> /dev/null
}

#
# The config of the pool's PHP fails its test because of the new panel's own
# file $1: it goes (status 0), or it would keep that PHP down for every account
# at its next start. Status 1: the config passes; 2: it fails for something
# else, and the file stays.
_ltd_ui_pool_bad() {
  local _o="${1%/*}/.${1##*/}.off"
  _ltd_fpm_conftest "${_LTD_UI_PHP}" && return 1
  [ -f "${1}" ] && mv -f -T -- "${1}" "${_o}" || return 2
  if _ltd_fpm_conftest "${_LTD_UI_PHP}"; then
    rm -f -- "${_o}"
    return 0
  fi
  mv -f -T -- "${_o}" "${1}"
  return 2
}

#
# The new panel's pool put in place and answering, for the user of the panel's
# own pool ($1); status 2 for one whose queue is full. PHP is reloaded, for every
# account on that version, only when the file changed, or for a pool nobody is
# at: at the first run that finds it so and then once in twenty ($2: how many
# did before this one); never for one that is only busy, which any visitor can
# bring about. A file with which the version's config fails its test goes, or
# the one before comes back; while it fails for something else, what PHP read
# before goes on. While a reload is owed (_ltd_fpm_owe) the file can be one put
# there by a run that was killed before its test: the master that answers never
# read it.
_ltd_ui_pool() {
  local _web="${1}" _d="/opt/php${_LTD_UI_PHP}/etc/pool.d" _p="${_USER}.u${_LTD_UI_PHP}" _wt=0 _had=NO
  local _ow="/var/backups/ltd/fpmcore/${_USER}.fpm-owed.${_LTD_UI_PHP}"
  _ltd_ui_log "${_web}"
  _ltd_ui_pool_make "${_d}/.${_p}.conf.new" "${_web}" || { rm -f -- "${_d}/.${_p}.conf.new"; return 1; }
  [ -e "${_ow}" ] && _had=YES
  if [ -f "${_d}/${_p}.conf" ] && [ ! -L "${_d}/${_p}.conf" ] \
    && cmp -s -- "${_d}/.${_p}.conf.new" "${_d}/${_p}.conf"; then
    rm -f -- "${_d}/.${_p}.conf.new"
    if [ "${_had}" = "NO" ]; then
      _ltd_ui_sock
      case "$?" in 0) return 0 ;; 2) return 2 ;; esac
      [ "$(( ${2} % 20 ))" = "0" ] || return 1
    fi
    _ltd_ui_pool_bad "${_d}/${_p}.conf"
    case "$?" in 0) return 1 ;; 2) _ltd_ui_sock; return ;; esac
  else
    _ltd_ui_pool_bad "${_d}/${_p}.conf"
    if [ "$?" = "2" ]; then
      rm -f -- "${_d}/.${_p}.conf.new"
      echo "The PHP ${_LTD_UI_PHP} FPM config fails its own test: the pool of the new panel of ${_USER} waits"
      _ltd_ui_sock
      return
    fi
    rm -f -- "${_d}/.${_p}.conf.old"
    [ -f "${_d}/${_p}.conf" ] && [ ! -L "${_d}/${_p}.conf" ] \
      && cp -a -- "${_d}/${_p}.conf" "${_d}/.${_p}.conf.old"
    _ltd_fpm_owe "${_LTD_UI_PHP}"
    mv -f -T -- "${_d}/.${_p}.conf.new" "${_d}/${_p}.conf"
    if ! _ltd_fpm_conftest "${_LTD_UI_PHP}"; then
      if [ -f "${_d}/.${_p}.conf.old" ]; then
        mv -f -T -- "${_d}/.${_p}.conf.old" "${_d}/${_p}.conf"
      else
        rm -f -- "${_d}/${_p}.conf"
      fi
      # all is as PHP read it: no reload of every account's PHP for this one
      [ "${_had}" = "YES" ] || rm -f -- "${_ow}"
      _ltd_notice "panel-ui-pool-${_USER}" \
        "The PHP pool of the new panel of ${_USER} was not made" \
        "the PHP ${_LTD_UI_PHP} FPM config test failed with its file, which is taken back"
      _ltd_ui_sock
      return
    fi
    rm -f -- "${_d}/.${_p}.conf.old"
  fi
  # a socket PHP holds open but whose file is gone is handed on nameless by a
  # reload: the pool goes out first, and comes back with a new one
  if [ ! -S "/run/${_p}.fpm.socket" ] \
    && [ -n "$(_ltd_fpm_sock_ver "/run/${_p}.fpm.socket")" ]; then
    _ltd_fpm_owe "${_LTD_UI_PHP}"
    mv -f -T -- "${_d}/${_p}.conf" "${_d}/.${_p}.conf.old"
    _ltd_fpm_reload "${_LTD_UI_PHP}"
    # PHP reads its config again only when the requests it has are done, 5 s at
    # most, and lets the socket go then
    while [ -n "$(_ltd_fpm_sock_ver "/run/${_p}.fpm.socket")" ] && [ "${_wt}" -lt 20 ]; do
      sleep 0.5
      _wt=$(( _wt + 1 ))
    done
    _wt=0
    mv -f -T -- "${_d}/.${_p}.conf.old" "${_d}/${_p}.conf"
  fi
  _ltd_fpm_owe "${_LTD_UI_PHP}"
  _ltd_fpm_reload "${_LTD_UI_PHP}"
  while ! _ltd_ui_sock && [ "${_wt}" -lt 30 ]; do
    sleep 0.5
    _wt=$(( _wt + 1 ))
  done
  _ltd_ui_sock
}

#
# The new panel's pools of the account but those of the versions $1 (empty: all
# of them) taken away, each version reloaded once; only when nginx names none
# of them any more, or where the program must not run at all: at the addresses
# of a pool that is gone nginx says that the new panel is not available.
_ltd_ui_pool_drop() {
  local _f _v
  for _f in /opt/php*/etc/pool.d/"${_USER}".u[0-9]*.conf; do
    [ -e "${_f}" ] || [ -L "${_f}" ] || continue
    _v="${_f#/opt/php}"
    _v="${_v%%/*}"
    [[ " ${1:-} " = *" ${_v} "* ]] && [ "${_f##*/}" = "${_USER}.u${_v}.conf" ] && continue
    _ltd_fpm_owe "${_v}"
    rm -f -- "${_f}" "${_f%/*}/.${_f##*/}".{new,old,off}
    _ltd_fpm_reload "${_v}"
    rm -f -- "/run/${_USER}.u${_v}.fpm.socket"
  done
  return 0
}

#
# Everything of the new panel taken away, the addresses first, so nobody waits
# on a pool that is gone. Asked on every run of every account that has no
# new panel: a few names looked up and no command run where there is nothing.
_ltd_ui_off() {
  if [ -e "${_LTD_UI_REC}/${_USER}.conf" ] || [ -e "${_LTD_UI_STATE}/${_USER}.owed" ]; then
    # not seen through to nginx: the pool stays for this run, as nginx goes on
    # with a config that can name it
    _ltd_ui_put "" "" || return 0
  fi
  _ltd_ui_pool_drop ""
  if [ -e "${_LTD_UI_STATE}/${_USER}.state" ] || [ -e "${_LTD_UI_STATE}/${_USER}.owed" ]; then
    rm -f -- "${_LTD_UI_STATE}/${_USER}.state" "${_LTD_UI_STATE}/${_USER}.owed"
    rmdir "${_LTD_UI_STATE}" 2> /dev/null
  fi
  if [ -e "/var/log/php/panel-ui-${_USER}.log" ]; then
    rm -f -- "/var/log/php/panel-ui-${_USER}.log" "/var/log/php/panel-ui-${_USER}.log.1"
  fi
  return 0
}

#
# The new panel's state between runs, in root's own folder: how many runs in a
# row it did not answer (_uiFail), whether that was said (_uiSaid; OLD: for
# another reason than the one it has now), the version
# that did not answer when it came, with the time (_uiBad, _uiBadAt; a "+"
# behind it: not said yet), the last one that did (_uiGood), when nginx last
# refused the addresses (_uiNoAt), when the pool of another PHP last did not
# come up (_uiPhAt), how many runs in a row nobody was at the pool's socket
# (_uiPool), with the PHP version of that pool (_uiPoolOf), and the PHP version
# of the panel's own pool while that is too old (_uiLow). Each is a word, "-"
# for no version, as they are told apart by their places.
_ltd_ui_state_read() {
  local IFS=$' \t\n'
  _uiFail=0
  _uiSaid=NO
  _uiBad="-"
  _uiBadAt=0
  _uiGood="-"
  _uiNoAt=0
  _uiPhAt=0
  _uiPool=0
  _uiPoolOf="-"
  _uiLow="-"
  [ -f "${_LTD_UI_STATE}/${_USER}.state" ] \
    && read -r _uiFail _uiSaid _uiBad _uiBadAt _uiGood _uiNoAt _uiPhAt _uiPool _uiPoolOf _uiLow \
      < "${_LTD_UI_STATE}/${_USER}.state"
  [[ "${_uiFail}" =~ ^[0-9]{1,6}$ ]] || _uiFail=0
  [[ "${_uiBadAt}" =~ ^[0-9]{1,12}$ ]] || _uiBadAt=0
  [[ "${_uiNoAt}" =~ ^[0-9]{1,12}$ ]] || _uiNoAt=0
  [[ "${_uiPhAt}" =~ ^[0-9]{1,12}$ ]] || _uiPhAt=0
  [[ "${_uiPool}" =~ ^[0-9]{1,6}$ ]] || _uiPool=0
  [ -n "${_uiGood}" ] || _uiGood="-"
  [ -n "${_uiBad}" ] || _uiBad="-"
  case "${_uiSaid}" in YES|OLD) ;; *) _uiSaid=NO ;; esac
}
_ltd_ui_state_put() {
  local _l="${_uiFail} ${_uiSaid} ${_uiBad:--} ${_uiBadAt} ${_uiGood:--} ${_uiNoAt} ${_uiPhAt} ${_uiPool} ${_uiPoolOf:--} ${_uiLow:--}"
  [ "$(cat "${_LTD_UI_STATE}/${_USER}.state" 2> /dev/null)" = "${_l}" ] && return 0
  mkdir -p "${_LTD_UI_STATE}" && chmod 700 "${_LTD_UI_STATE}"
  printf '%s\n' "${_l}" > "${_LTD_UI_STATE}/${_USER}.state"
}

#
# The account is suspended ("boa suspend"): nginx answers for the new panel and
# PHP for the panel behind it, both with a 503, so neither can be judged.
_ltd_ui_susp() {
  [ -f "/data/conf/suspended/${_USER}.pid" ]
}

#
# One more run without an answer, for the reason $1. The fifth in a row says
# so, once until it answers again.
_ltd_ui_failed() {
  _uiFail=$(( _uiFail + 1 ))
  if [ "${_uiFail}" -ge 5 ] && [ "${_uiSaid}" != "YES" ]; then
    _uiSaid=YES
    _ltd_notice "" "The new panel of ${_USER} (/app/) does not answer" "${1}"
  fi
}

#
# An answer, which is said where the opposite was, for whatever reason.
_ltd_ui_answers() {
  [ "${_uiSaid}" = "NO" ] || echo "INFO: the new panel of ${_USER} answers again"
  _uiFail=0
  _uiSaid=NO
}

#
# Text $1 is what nginx has for panel $2: root's record ($3) and the account's
# file both say it, and it was seen through to nginx.
_ltd_ui_same() {
  [ "${1}" = "${3}" ] && [ ! -e "${_LTD_UI_STATE}/${_USER}.owed" ] \
    && [ "${1}" = "$(_ltd_read_in "${_dscUsr}/config/includes/ai_policy" "${2}.conf.ui")" ]
}

#
# Text $1 given to nginx for panel $2 (_ltd_ui_put), but not within an hour
# after it refused one: whatever stands against it would do so on every run.
_ltd_ui_give() {
  [ "$(( _now - _uiNoAt ))" -ge 3600 ] || return 1
  _ltd_ui_put "${1}" "${2}"
  case "$?" in
    0) _uiNoAt=0; return 0 ;;
    1) _uiNoAt="${_now}" ;;
  esac
  return 1
}

#
# The new panel of the account, on every pass (see the top of this part). A
# version is tried only with a pool that answers, and kept only when it answers
# itself: one that does not gives way for an hour to the last that did. While
# the new panel does not answer, whoever opens it is told that it is not
# available, and from the third run in a row on the panel's front page leads
# nobody there. The same page stands, with no way in, for as long as the
# panel's own pool runs on a PHP below 7.4: on 5.6 a write through the panel's
# interface can end PHP itself. Where nginx does not take that page, the new
# panel's own pool goes instead, and what nginx has says the same. A suspended
# account keeps its pool and its addresses, or gets them, with the version it
# has; nothing is asked of it, counted or said until it is unsuspended.
_ltd_panel_ui() {
  local IFS=$' \t\n'
  local _dom _web _t _ver="-" _in _old="" _oDom="" _oVer="" _oIn="" _why="" _new=NO _now
  local _back _bIn=YES _try=NO _held=NO _named="" _also="" _told
  local _uiFail _uiSaid _uiBad _uiBadAt _uiGood _uiNoAt _uiPhAt _uiPool _uiPoolOf _uiLow _low
  local _wasBad _wasBadAt
  local _mark="/etc/boa/control/panel-ui.${_USER}.txt"
  # a standby serves nothing: what the account has stays as it is
  [ -e "/root/.standby.cnf" ] && return 0
  if [ ! -f "${_mark}" ] || [ -L "${_mark}" ]; then
    _ltd_ui_off
    return 0
  fi
  # with nginx down nothing can be asked, so nothing is judged; addresses it
  # was never seen to take go, or they could be what keeps it down, but not
  # those it had, put back after it refused others
  _t=$( { tr -dc '0-9' < /run/nginx.pid; } 2> /dev/null )
  if [ -z "${_t}" ] || ! kill -0 "${_t}" 2> /dev/null; then
    [ -e "${_LTD_UI_STATE}/${_USER}.owed" ] \
      && ! cmp -s "${_LTD_UI_STATE}/${_USER}.owed" "${_LTD_UI_REC}/${_USER}.conf" \
      && _ltd_ui_put "" ""
    return 0
  fi
  # a panel whose name cannot be read keeps what it has
  _dom=$(_ltd_read_in "${_dscUsr}/.drush" hostmaster.alias.drushrc.php 2>/dev/null \
    | grep "'uri'" | head -n 1 | cut -d"'" -f4 | tr -cd 'a-zA-Z0-9.-' | tr '[:upper:]' '[:lower:]')
  [[ "${_dom}" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || return 0
  _ltd_ui_state_read
  _now=$(date +%s)
  _old=$(_ltd_ui_taken)
  read -r _ _ _ _oDom _oVer _oIn <<< "${_old%%$'\n'*}"
  _web=$(cat /opt/php*/etc/pool.d/"${_USER}".hm.conf 2> /dev/null | sed -n 's/^user = //p' | tail -n 1)
  [[ "${_old}" =~ \.u(8[56])\.fpm\.socket ]] && _named="${BASH_REMATCH[1]}"
  # "not available" names no pool: it goes on with the one it had before
  [ "${_oVer}" = "-" ] && [[ "${_uiPoolOf}" =~ ^8[56]$ ]] && _named="${_uiPoolOf}"
  _low=$(_ltd_ui_hm_php)
  [ -n "${_low}" ] && [ "${_low}" -lt 74 ] || _low="-"
  if [ "${_low}" != "${_uiLow:--}" ]; then
    # another reason than until now, or none: it is said anew, and nginx is
    # asked in this run, whatever it refused within the hour
    _uiLow="${_low}"
    _uiFail=0
    [ "${_uiSaid}" = "NO" ] || _uiSaid=OLD
    _uiNoAt=0
    _uiPool=0
  fi
  if [ "${_low}" != "-" ]; then
    _why="the control panel's own PHP pool runs on PHP ${_low%?}.${_low#?}, and 7.4 is the oldest the new panel works with (_HM_FPM_VERSION in /root/.barracuda.cnf)"
  elif ! _ltd_ui_php "${_named}"; then
    _why="neither PHP 8.5 nor 8.6 is installed"
  elif ! [[ "${_web}" =~ ^"${_USER}"(\.[0-9][0-9])?\.web$ ]] \
    || ! getent passwd "${_web}" > /dev/null 2>&1; then
    _why="the panel has no PHP pool of its own"
  else
    # another PHP than the one whose pool the addresses name is only tried, once
    # an hour, while that one is installed. Where its pool does not answer, the
    # named one is looked at as on any other run, and the new one goes again
    # below. Where the named one is not installed any more, the other one's is
    # the pool to look at on every run, and it stays though the named one's
    # master, which nobody stopped, still answers
    _t=1
    if [ -n "${_named}" ] && [ "${_named}" != "${_LTD_UI_PHP}" ]; then
      if ! _ltd_ui_php_here "${_named}"; then
        _also="${_LTD_UI_PHP}"
      else
        if [ "$(( _now - _uiPhAt ))" -ge 3600 ]; then
          _uiPhAt="${_now}"
          _ltd_ui_pool "${_web}" 0 && _t=0
        fi
        [ "${_t}" = "0" ] || _LTD_UI_PHP="${_named}"
      fi
    fi
    if [ "${_t}" = "0" ]; then
      _uiPool=0
      _uiPhAt=0
    else
      # the count of another PHP's pool says nothing of this one
      [ "${_uiPoolOf}" = "${_LTD_UI_PHP}" ] || _uiPool=0
      _uiPoolOf="${_LTD_UI_PHP}"
      _ltd_ui_pool "${_web}" "${_uiPool}"
      _t=$?
      case "${_t}" in 0|2) _uiPool=0 ;; *) _uiPool=$(( _uiPool + 1 )) ;; esac
    fi
    [ "${_t}" = "0" ] || _why="its PHP pool ${_USER}.u${_LTD_UI_PHP} does not answer"
  fi
  # the addresses go to another pool only when it answered in this run
  [ -z "${_why}" ] || _LTD_UI_PHP="${_named:-${_LTD_UI_PHP}}"
  # the version in force, but the last that answered here stays while that one
  # is not whole, or cannot be judged, or did not answer within the last hour
  _back="${_uiGood}"
  _ltd_ui_ver_ok "${_back}" || _back="${_oVer}"
  _ltd_ui_ver_ok "${_back}" || _back=""
  _t=$(head -c 32 "${_LTD_UI_CODE}/current.txt" 2> /dev/null | tr -d '\r\n')
  _ltd_ui_ver_ok "${_t}" && _ver="${_t}"
  if [ -n "${_back}" ] && [ "${_ver}" != "${_back}" ]; then
    if [ "${_ver}" = "-" ] || [ -n "${_why}" ] || _ltd_ui_susp \
      || { [ "${_ver}" = "${_uiBad%+}" ] && [ "$(( _now - _uiBadAt ))" -lt 3600 ]; }; then
      _ver="${_back}"
    else
      _try=YES
      [ "${_oVer}" = "${_back}" ] && _bIn="${_oIn}"
    fi
  fi
  [ "${_low}" = "-" ] || _ver="-"
  if [ "${_ver}" = "-" ]; then
    _told="Whoever opens it is told that it is not available"
    _t=$(_ltd_ui_text "${_dom}" "-" NO)
    if ! _ltd_ui_same "${_t}" "${_dom}" "${_old}" && ! _ltd_ui_give "${_t}" "${_dom}"; then
      # nginx goes on with what it had: that page, the program, or nothing. The
      # program is kept off an old PHP all the same: its pool goes, and no PHP
      # is reloaded but the one it had
      if [ "${_low}" != "-" ] && [ "${_oVer:--}" != "-" ]; then
        _ltd_ui_pool_drop ""
        _oVer="-"
      fi
      [ "${_oVer}" = "-" ] && [ "${_oDom}" = "${_dom}" ] \
        || _told="The page that says so is not in nginx yet, see /var/log/boa/manage_ltd.incident.log"
    fi
    _ltd_ui_susp || _ltd_ui_failed "${_why:-its program is not on this server yet}. ${_told}"
    _ltd_ui_state_put
    return 0
  fi
  _in="${_oIn:-YES}"
  if [ "${_ver}" != "${_oVer}" ] || [ "${_dom}" != "${_oDom}" ]; then
    _new=YES
    _in=YES
    [ -z "${_why}" ] || _in=NO
  fi
  _t=$(_ltd_ui_text "${_dom}" "${_ver}" "${_in}")
  if ! _ltd_ui_same "${_t}" "${_dom}" "${_old}" && ! _ltd_ui_give "${_t}" "${_dom}"; then
    # nginx goes on with what it had, and that is what is judged
    _why="${_why:-nginx does not take its addresses, see /var/log/boa/manage_ltd.incident.log}"
    _ver="${_oVer:--}"
    _in="${_oIn:-NO}"
    _new=NO
    _try=NO
    _held=YES
  fi
  if _ltd_ui_susp; then
    _ltd_ui_state_put
    return 0
  fi
  _wasBad="${_uiBad}"
  _wasBadAt="${_uiBadAt}"
  if _ltd_ui_alive "${_dom}" "$([ "${_new}${_try}" = "NONO" ] || echo 8)"; then
    _ltd_ui_answers
    [ "${_ver}" = "-" ] || _uiGood="${_ver}"
    if [ "${_ver}" = "${_uiBad%+}" ]; then
      _uiBad="-"
      _uiBadAt=0
    fi
    [ "${_in}" = "YES" ] || [ "${_held}" = "YES" ] \
      || _ltd_ui_give "$(_ltd_ui_text "${_dom}" "${_ver}" YES)" "${_dom}"
    # a pool on another PHP: nginx names it no more, unless it did not get the
    # addresses with the new one
    [ "${_held}" = "YES" ] || _ltd_ui_pool_drop "${_LTD_UI_PHP} ${_also}"
    _ltd_ui_state_put
    return 0
  fi
  if [ "${_try}" = "YES" ] \
    && _ltd_ui_give "$(_ltd_ui_text "${_dom}" "${_back}" "${_bIn}")" "${_dom}"; then
    _t="${_uiBad}"
    _uiBad="${_ver}+"
    _uiBadAt="${_now}"
    if ! _ltd_ui_susp && _ltd_ui_alive "${_dom}" 8; then
      _uiBad="${_ver}"
      _ltd_ui_answers
      [ "${_t}" = "${_ver}" ] || _ltd_notice "" \
        "Version ${_ver} of the new panel does not answer for ${_USER}" \
        "version ${_back} is back in its place, and the new one is tried again every hour"
      _ltd_ui_state_put
      return 0
    fi
    # neither answers: it is not the version
    _ver="${_back}"
    _in="${_bIn}"
    _new=NO
  fi
  # suspended while it was asked: no answer says nothing of it, nor of a version
  if _ltd_ui_susp; then
    _uiBad="${_wasBad}"
    _uiBadAt="${_wasBadAt}"
    _ltd_ui_state_put
    return 0
  fi
  _ltd_ui_failed "${_why:-/app/health on ${_dom} does not say that the program and the panel behind it answer}. The control panel itself is as it was; what PHP says is in /var/log/php/panel-ui-${_USER}.log"
  if [ "${_in}" = "YES" ] && { [ "${_new}" = "YES" ] || [ "${_uiFail}" -ge 3 ]; }; then
    _ltd_ui_give "$(_ltd_ui_text "${_dom}" "${_ver}" NO)" "${_dom}"
  fi
  _ltd_ui_state_put
  return 0
}

#
# The sed script that puts the cron location's own line back in the nginx
# file on stdin, empty when there is nothing to put back. An earlier Octopus
# pass wrote the account's pool over "set $boa_cron_pool $user_socket;", and
# nginx then sent every scheduled cron call of a Drupal 8+ site to a socket
# with no name (502). Matched as the four lines of that location, so the
# server level's own set of $user_socket is never taken for it.
_ltd_cron_route_ed() {
  awk -v w="  set \$user_socket \"${_USER}\";" '
    a == w && b == "  fastcgi_read_timeout 550s;" \
      && c == "  fastcgi_send_timeout 550s;" \
      && $0 == "  fastcgi_pass unix:/run/$boa_cron_socket.fpm.socket;" {
      printf "%ds/.*/  set $boa_cron_pool $user_socket;/\n", NR - 3
    }
    { a = b; b = c; c = $0 }'
}
#
# The files $@ of the account put back with that line, under the lock BOA's
# other nginx writers take: each read and written inside its real directory,
# with the owner, group and mode it had. They stay only with a config that
# passes its own test, and nginx is reloaded once. Status 0: put back and
# reloaded; 3: only templates, which nginx does not read; 2: left to the next
# pass (the lock is busy, nginx refuses its config already, or no file could
# be written); 1: nginx refused the result and every file is as it was.
_ltd_cron_route_put() (
  _put=()
  _live=NO
  _i=0
  _d=$(mktemp -d /run/.cron-route.XXXXXX 2> /dev/null) || exit 2
  trap 'rm -rf -- "${_d}"' EXIT
  { exec 9> /run/boa_nginx_config.lock; } 2> /dev/null
  if command -v flock > /dev/null 2>&1 && ! flock -w 30 9; then
    echo "NOTE: ${_USER}: the cron route in its nginx files waits for the next pass: the nginx config lock is busy"
    exit 2
  fi
  if ! nginx -t &> /dev/null; then
    echo "NOTE: ${_USER}: the cron route in its nginx files waits: nginx refuses its config already"
    exit 2
  fi
  for _f in "$@"; do
    _i=$(( _i + 1 ))
    IFS='|' read -r _ft _u _g _m _s <<< "$(_ltd_in_real_dir "${_f%/*}" \
      stat -c '%F|%u|%g|%a|%s' -- "./${_f##*/}" 2> /dev/null)"
    [ "${_ft}" = "regular file" ] || continue
    _ltd_read_in "${_f%/*}" "${_f##*/}" > "${_d}/${_i}.old"
    # one read short, or written since, is left alone
    [ "$(stat -c %s -- "${_d}/${_i}.old" 2> /dev/null)" = "${_s}" ] || continue
    _ed=$(_ltd_cron_route_ed < "${_d}/${_i}.old")
    [ -n "${_ed}" ] || continue
    sed -e "${_ed}" "${_d}/${_i}.old" > "${_d}/new" && [ -s "${_d}/new" ] || continue
    _ltd_in_real_dir "${_f%/*}" _ltd_put_ids_here "${_f##*/}" \
      "${_u}" "${_g}" "${_m}" x < "${_d}/new" || continue
    _put+=("${_i}|${_u}|${_g}|${_m}|${_f}")
    [[ "${_f}" == *.tpl.php ]] || _live=YES
  done
  if [ "${#_put[@]}" -eq 0 ]; then
    echo "NOTE: ${_USER}: the cron route could not be put back in any of its ${#} nginx files that lost it"
    exit 2
  fi
  if [ "${_live}" = "YES" ]; then
    if ! _out="$(nginx -t 2>&1)"; then
      for _e in "${_put[@]}"; do
        IFS='|' read -r _i _u _g _m _f <<< "${_e}"
        _ltd_in_real_dir "${_f%/*}" _ltd_put_ids_here "${_f##*/}" \
          "${_u}" "${_g}" "${_m}" x < "${_d}/${_i}.old"
      done
      exec 9>&-
      _ltd_notice "cron-route-${_USER}" \
        "nginx -t FAILED after the cron route of ${_USER} was put back -- NOT reloaded, its files as they were" \
        "$(tail -3 <<< "${_out}" | tr '\n' ' ')"
      exit 1
    fi
    service nginx reload 9>&- &> /dev/null
  fi
  _nte="${_USER}: the cron route an earlier upgrade had overwritten is back in ${#_put[@]} of its ${#} nginx files that lost it"
  echo "NOTE: ${_nte}"
  echo "$(date) NOTE: ${_nte}" >> /var/log/boa/manage_ltd.incident.log
  [ "${_live}" = "YES" ] || exit 3
  exit 0
)
#
# The account's nginx files that hold a cron location: the two Provision
# templates every later Verify renders from, the include rendered from the
# first, and the confs of its subdirectory sites, rendered from the second.
# Read on every pass; nothing to put back means no write, log line or reload.
_ltd_cron_route_heal() {
  local _sub="${_dscUsr}/config/server_master/nginx/subdir.d" _f
  local -a _all=() _hit=()
  _all=("${_octTpl}/Inc/vhost_include.tpl.php" "${_octTpl}/subdir.tpl.php" \
    "${_octInc}/nginx_vhost_common.conf")
  while IFS= read -r _f; do
    [[ "${_f}" =~ ^\./[A-Za-z0-9._-]+/[A-Za-z0-9._-]+\.conf$ ]] \
      && _all+=("${_sub}/${_f#./}")
  done < <(_ltd_in_real_dir "${_sub}" timeout 20 grep -rlF --include='*.conf' \
    -e "set \$user_socket \"${_USER}\";" . 2> /dev/null)
  for _f in "${_all[@]}"; do
    [ -n "$(_ltd_read_in "${_f%/*}" "${_f##*/}" | _ltd_cron_route_ed)" ] \
      && _hit+=("${_f}")
  done
  [ "${#_hit[@]}" -gt 0 ] || return 0
  # a reload has read every include of the account
  _ltd_cron_route_put "${_hit[@]}" && _ltd_ngx_read
  return 0
}

#
# The account's pools are written from the two pool templates, so a changed
# template is a setup of its own, as a new release is: a stamp in the
# account's control folder carries the templates' checksum. Status 0 when
# no stamp named today's templates (it is written now), so the pass sets
# the pools up once; 1 when it is there or a template cannot be read.
_ltd_pool_tpl_new() {
  local _one=/var/xdrago/conf/fpm-pool-foo.conf
  local _mul=/var/xdrago/conf/fpm-pool-foo-multi.conf
  local _sum
  [ -r "${_one}" ] && [ -r "${_mul}" ] || return 1
  _sum=$(cat "${_one}" "${_mul}" 2> /dev/null | md5sum 2> /dev/null | cut -c 1-12)
  [ "${#_sum}" = 12 ] || return 1
  [ -e "${_dscUsr}/static/control/.pool-tpl.${_sum}.pid" ] && return 1
  _ltd_ctrl_rm '.pool-tpl.*.pid'
  _ltd_ctrl_stamp ".pool-tpl.${_sum}.pid" "OK"
  return 0
}

#
# Switch PHP Version.
_switch_php() {
  _FORCE_FPM_SETUP=NO
  _NEW_FPM_SETUP=NO
  _T_CLI_VRN=""
  _T_CLI_ASKED=""
  _T_FPM_VRN=""
  _T_FPM_ASKED=""
  _ltd_hm_switches
  _ltd_pool_deny_heal

  if [ -e "${_dscUsr}/static/control/fpm.info" ] || [ -e "${_dscUsr}/static/control/cli.info" ]; then
    echo "Custom FPM and CLI settings for ${_USER} exist, running _switch_php checks"
    if [ ! -e "${_dscUsr}/log/un-chattr-ctrl.info" ]; then
      # static/control is tenant-owned, log/ and config/ are oN's: +i is
      # cleared only on regular files inside the real directories, never on
      # whatever a planted link points at.
      _ltd_in_real_dir "${_dscUsr}/static/control" _ltd_unlock_here fpm.info cli.info
      _ltd_in_real_dir "${_dscUsr}/log" _ltd_unlock_here fpm.txt cli.txt
      _ltd_in_real_dir "${_dscUsr}/config/server_master/nginx/post.d" \
        _ltd_unlock_here fpm_include_default.inc
      _ltd_put_in "${_dscUsr}/log" un-chattr-ctrl.info ""
    fi

    if [ ! -e "${_dscUsr}/static/control/.single-fpm.${_xSrl}.pid" ]; then
      _ltd_ctrl_rm '.single-fpm*.pid'
      _ltd_ctrl_stamp ".single-fpm.${_xSrl}.pid" "OK"
      _FORCE_FPM_SETUP=YES
    fi
    # a changed pool template between two releases sets the pools up too
    _ltd_pool_tpl_new && _FORCE_FPM_SETUP=YES
    # so does a move of the single pool an earlier pass could not finish
    # (_ltd_fpm_let_go)
    [ -e "/var/backups/ltd/fpmcore/${_USER}.fpm-move" ] && _FORCE_FPM_SETUP=YES

    # Convert shorthand versions (e.g. "83" to "8.3")
    fix_version_format() {
      case "$1" in
        86) echo "8.6";;
        85) echo "8.5";;
        84) echo "8.4";;
        83) echo "8.3";;
        82) echo "8.2";;
        81) echo "8.1";;
        80) echo "8.0";;
        74) echo "7.4";;
        73) echo "7.3";;
        72) echo "7.2";;
        71) echo "7.1";;
        70) echo "7.0";;
        56) echo "5.6";;
        *) echo "$1";;
      esac
    }

    # Helper function to check if a given PHP version is available
    check_version() {
      [ -x "/opt/php${1//./}/bin/php" ]
    }

    # One known version per control file (8.3 or 83), as the docs promise;
    # anything else -- a second line, a patch level, a word -- is ignored.
    # The reads below join the lines of a file, so without this gate
    # '8.3' + '8.4' became '8.38.4': a pool name that deleted the account's
    # pools in single-FPM mode and a dead default socket in multi-FPM mode.
    _ltd_php_vrn_ok() {
      case "${1}" in
        8.6|8.5|8.4|8.3|8.2|8.1|8.0|7.4|7.3|7.2|7.1|7.0|5.6) return 0 ;;
      esac
      return 1
    }

    # --- CLI portion ---
    if [ -e "${_dscUsr}/static/control/cli.info" ]; then
      # Extract numeric version from file
      _T_CLI_VRN="$(_ltd_ctrl_read cli.info | tr -d '\n' | tr -cd '0-9.')"

      # Convert shorthand versions (e.g. "83" to "8.3")
      _T_CLI_VRN="$(fix_version_format "${_T_CLI_VRN}")"
      if [ -n "${_T_CLI_VRN}" ] && ! _ltd_php_vrn_ok "${_T_CLI_VRN}"; then
        echo "ALRT: cli.info of ${_USER} is not one PHP version, ignored"
        _T_CLI_VRN=""
      fi
      # the version the file asks for, before any fallback
      _T_CLI_ASKED="${_T_CLI_VRN}"

      # Define fallback chains for PHP versions
      declare -A fallback=(
        ["8.6"]="8.5 8.4 8.3 8.2 8.1"
        ["8.5"]="8.4 8.3 8.2 8.1"
        ["8.4"]="8.3 8.2 8.1"
        ["8.3"]="8.2 8.1"
        ["8.2"]="8.1 8.3"
        ["8.1"]="8.2 8.3"
        ["8.0"]="8.1"
        ["7.4"]="8.1"
        ["7.3"]="7.4"
        ["7.2"]="7.4"
        ["7.1"]="7.4"
        ["7.0"]="7.4"
        ["5.6"]="7.4"
      )

      # Attempt fallback if the chosen version doesn't exist
      if [ -n "${_T_CLI_VRN}" ] && ! check_version "${_T_CLI_VRN}"; then
        for fbv in ${fallback["$_T_CLI_VRN"]}; do
          if check_version "${fbv}"; then
            _T_CLI_VRN="${fbv}"
            break
          fi
        done
      fi

      if [ -z "${_T_CLI_VRN}" ]; then
        echo "_T_CLI_VRN ELSE is EMPTY"
      else
        echo "_T_CLI_VRN is ${_T_CLI_VRN}"
        # the version the panel's dispatcher runs on (the floor applied), so
        # a changed floor alone rewrites aegir.sh
        _T_HM_VRN=$(_ltd_hm_cli_bin "/opt/php${_T_CLI_VRN//./}/bin")
        _T_HM_VRN="${_T_HM_VRN#/opt/php}"
        _T_HM_VRN="${_T_HM_VRN%%/*}"
        [ -n "${_T_HM_VRN}" ] && _T_HM_VRN="${_T_HM_VRN:0:1}.${_T_HM_VRN:1:1}"
        if [ "${_T_CLI_VRN}" != "${_PHP_CLI_VERSION}" ] || [ ! -e "${_dscUsr}/static/control/.ctrl.cli.${_T_CLI_VRN}.${_xSrl}.pid" ] \
          || [ ! -e "${_dscUsr}/static/control/.ctrl.hmcli.${_T_HM_VRN:-${_T_CLI_VRN}}.${_xSrl}.pid" ]; then
          _DRUSH_FILES="drush.php drush"
          for _df in ${_DRUSH_FILES}; do
            _php_cli_drush_update "${_df}"
          done
          if [ -x "${_T_CLI}/php" ]; then
            _php_cli_local_dirs_update
            sed -i "s/^_PHP_CLI_VERSION=.*/_PHP_CLI_VERSION=${_T_CLI_VRN}/g" /root/.${_USER}.octopus.cnf &> /dev/null
            _ltd_put_in "${_dscUsr}/log" cli.txt "${_T_CLI_VRN}"
            _ltd_ctrl_put cli.info "${_T_CLI_VRN}"
          fi
        elif [ "${_T_CLI_ASKED}" != "${_T_CLI_VRN}" ] \
          && [ -x "/opt/php${_T_CLI_VRN//./}/bin/php" ]; then
          # The file names a version the server does not have and its
          # fallback is the version already in use, so nothing above ran;
          # websh reads cli.info itself and would run drush and composer on
          # the server default. The file takes the version the tools run on.
          _ltd_put_in "${_dscUsr}/log" cli.txt "${_T_CLI_VRN}"
          _ltd_ctrl_put cli.info "${_T_CLI_VRN}"
        fi
      fi
    fi

    # --- FPM portion ---
    if [ -e "${_dscUsr}/static/control/fpm.info" ] && [ -e "/var/xdrago/conf/fpm-pool-foo-multi.conf" ]; then
      _PHP_FPM_MULTI=NO
      if [ "${_ltdFpmMulti:-}" = "YES" ] || { [ -z "${_ltdFpmMulti:-}" ] \
        && [ -f "${_dscUsr}/static/control/multi-fpm.info" ] && [ -d "${_dscUsr}/tools/le" ]; }; then
        _PHP_FPM_MULTI=YES
        if [ ! -e "${_dscUsr}/static/control/.multi-fpm.${_xSrl}.pid" ]; then
          _ltd_ctrl_rm '.multi-fpm*.pid'
          _ltd_ctrl_stamp ".multi-fpm.${_xSrl}.pid" "OK"
          _FORCE_FPM_SETUP=YES
        fi
      else
        # Leaving multi-FPM mode: the account's single pool is set up in this
        # pass, and nginx is sent to it only once it is up (see the pool loop
        # below). A reload here, with no setup until the next worker release,
        # sent every site of the account to a socket that did not exist.
        if [ -e "${_dscUsr}/config/server_master/nginx/post.d/fpm_include_default.inc" ]; then
          _ltd_rm_in "${_dscUsr}/config/server_master/nginx/post.d" 'fpm_include_*'
          _ltd_ctrl_rm '.multi-fpm*.pid'
          _FORCE_FPM_SETUP=YES
        fi
      fi
      # the rest of the pass runs in this mode alone (the tests below do not
      # read tools/le again, which can go mid-pass)
      _ltd_fpm_mode_made

      # Read and sanitize the FPM version
      _T_FPM_VRN=$(_ltd_ctrl_read fpm.info | tr -d '\n' | tr -cd '0-9.')

      # Convert shorthand versions (e.g. "83" to "8.3")
      _T_FPM_VRN="$(fix_version_format "${_T_FPM_VRN}")"
      if [ -n "${_T_FPM_VRN}" ] && ! _ltd_php_vrn_ok "${_T_FPM_VRN}"; then
        echo "ALRT: fpm.info of ${_USER} is not one PHP version, ignored"
        _T_FPM_VRN=""
      fi
      # the version the file asks for, before any fallback
      _T_FPM_ASKED="${_T_FPM_VRN}"
      # An instance an earlier pass already poisoned (a joined version in its
      # octopus.cnf) is set up again on the default version below.
      if [ -z "${_T_FPM_VRN}" ] && [ -n "${_PHP_FPM_VERSION}" ] \
        && ! _ltd_php_vrn_ok "${_PHP_FPM_VERSION}"; then
        echo "ALRT: _PHP_FPM_VERSION of ${_USER} is not one PHP version, set up again on 8.4"
        _T_FPM_VRN=8.4
      fi
      # A move of the single pool that waits (.fpm-move) goes to the version in
      # use when the file names none; the file stays as the login wrote it.
      _ltdFpmKeep=NO
      if [ -z "${_T_FPM_VRN}" ] \
        && [ -e "/var/backups/ltd/fpmcore/${_USER}.fpm-move" ] \
        && _ltd_php_vrn_ok "${_PHP_FPM_VERSION}"; then
        _T_FPM_VRN="${_PHP_FPM_VERSION}"
        _ltdFpmKeep=YES
      fi

      # Define fallback chains for PHP-FPM versions (same as CLI)
      declare -A fpm_fallback=(
        ["8.6"]="8.5 8.4 8.3 8.2 8.1"
        ["8.5"]="8.4 8.3 8.2 8.1"
        ["8.4"]="8.3 8.2 8.1"
        ["8.3"]="8.2 8.1"
        ["8.2"]="8.1 8.3"
        ["8.1"]="8.2 8.3"
        ["8.0"]="8.3"
        ["7.4"]="8.3"
        ["7.3"]="7.4"
        ["7.2"]="7.4"
        ["7.1"]="7.4"
        ["7.0"]="7.4"
        ["5.6"]="7.4"
      )

      # Attempt fallback if the chosen version doesn't exist
      if [ -n "${_T_FPM_VRN}" ] && ! check_version "${_T_FPM_VRN}"; then
        for fbv in ${fpm_fallback["$_T_FPM_VRN"]}; do
          if check_version "${fbv}"; then
            _T_FPM_VRN="${fbv}"
            break
          else
            # If fallback not found, reset _T_FPM_VRN
            _T_FPM_VRN=""
          fi
        done
      fi

      # A version move the account's own file asks for waits whole inside its
      # window -- nginx's in multi-FPM mode, where only the default include
      # moves; PHP-FPM's in single-FPM mode, where the pool moves: the pass
      # runs on the version root set up last and the file is left as the
      # login wrote it. A version the box lost (the file asks for the one in
      # use, and it resolves elsewhere now) is never held.
      _ltdVrnHeld=NO
      # the account's own move is a change of the file's text since root last
      # judged it: in multi-FPM mode the file keeps a version the box has not
      # installed, and its install moves the account with no change of the
      # account's (no record: no hold)
      _fpvApp=""
      _fpvApp=$(_ltd_applied_get fpv 2> /dev/null) || _fpvApp="${_T_FPM_ASKED}"
      if [ -n "${_T_FPM_VRN}" ] && [ "${_T_FPM_VRN}" != "${_PHP_FPM_VERSION}" ] \
        && [ "${_T_FPM_ASKED}" != "${_PHP_FPM_VERSION}" ] \
        && [ "${_fpvApp}" != "${_T_FPM_ASKED}" ] \
        && _ltd_php_vrn_ok "${_PHP_FPM_VERSION}" \
        && [ -x "/opt/php${_PHP_FPM_VERSION//./}/bin/php" ]; then
        _ltdVrnKind=fpm
        [ "${_PHP_FPM_MULTI}" = "YES" ] && _ltdVrnKind=nginx
        if _ltd_rld_held "${_ltdVrnKind}"; then
          _ltd_rld_note "${_ltdVrnKind}" "the fpm.info move to ${_T_FPM_VRN}"
          _T_FPM_VRN="${_PHP_FPM_VERSION}"
          _ltdVrnHeld=YES
        elif [ "${_ltdVrnKind}" = "fpm" ]; then
          _ltdOwnFpm=YES
        else
          _ltdOwnNgx=YES
        fi
      fi
      [ "${_ltdVrnHeld}" = "YES" ] || _ltd_applied_put fpv "${_T_FPM_ASKED}" 2> /dev/null

      if [ "${_T_FPM_VRN}" != "${_PHP_FPM_VERSION}" ] || [ "${_FORCE_FPM_SETUP}" = "YES" ]; then
        if [ -n "${_T_FPM_VRN}" ]; then
          _NEW_FPM_SETUP=YES
        fi
      fi

      # The file names a version the server does not have and its fallback
      # is the version already in use, so no setup runs below and the file
      # kept the absent version. The file takes the version the pool runs
      # on, as cli.info does; in multi-FPM mode it is the main login's own
      # file and is left to it.
      if [ -n "${_T_FPM_ASKED}" ] && [ -n "${_T_FPM_VRN}" ] \
        && [ "${_T_FPM_ASKED}" != "${_T_FPM_VRN}" ] \
        && [ "${_NEW_FPM_SETUP}" != "YES" ] \
        && [ "${_ltdVrnHeld}" != "YES" ] \
        && [ "${_PHP_FPM_MULTI}" = "NO" ] \
        && [ -x "/opt/php${_T_FPM_VRN//./}/bin/php" ]; then
        # websh reads it as the account (_cpp_fpm_guard)
        ( umask 022; _ltd_put_in "${_dscUsr}/log" fpm.txt "${_T_FPM_VRN}" )
        _ltd_ctrl_put fpm.info "${_T_FPM_VRN}"
      fi

      ### Update fpm_include_default.inc if needed
      _PHP_SV=${_T_FPM_VRN//[^0-9]/}
      if [ -z "${_PHP_SV}" ]; then
        # An ignored or unresolvable fpm.info keeps the version the instance
        # already runs, rather than moving its default pool to 8.4.
        if _ltd_php_vrn_ok "${_PHP_FPM_VERSION}" \
          && [ -x "/opt/php${_PHP_FPM_VERSION//./}/bin/php" ]; then
          _PHP_SV=${_PHP_FPM_VERSION//./}
        else
          _PHP_SV=84
        fi
      fi
      _FMP_D_INC="${_dscUsr}/config/server_master/nginx/post.d/fpm_include_default.inc"

      if [ "${_PHP_FPM_MULTI}" = "YES" ]; then
        _PHP_M_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
        _D_POOL="${_USER}.${_PHP_SV}"
        if [ ! -e "${_FMP_D_INC}" ]; then
          _ltd_swap_in "${_FMP_D_INC%/*}" "${_FMP_D_INC##*/}" "set \$user_socket \"${_D_POOL}\";"
          _ltd_ctrl_stamp ".multi-fpm.${_xSrl}.pid" ""
          _NEW_FPM_SETUP=YES
        else
          _CHECK_FMP_D=$(_ltd_read_in "${_FMP_D_INC%/*}" "${_FMP_D_INC##*/}" | grep "${_D_POOL}" 2>&1)
          if [[ ! "${_CHECK_FMP_D}" =~ "${_D_POOL}" ]]; then
            echo "${_D_POOL} must be updated in ${_FMP_D_INC}"
            _ltd_swap_in "${_FMP_D_INC%/*}" "${_FMP_D_INC##*/}" "set \$user_socket \"${_D_POOL}\";"
            _ltd_ctrl_stamp ".multi-fpm.${_xSrl}.pid" ""
            _NEW_FPM_SETUP=YES
          fi
        fi
        _ltd_fpm_new_version && _NEW_FPM_SETUP=YES
      else
        _PHP_M_V="${_PHP_SV}"
        _ltd_ctrl_rm '.multi-fpm*.pid'
        _ltd_rm_in "${_FMP_D_INC%/*}" "${_FMP_D_INC##*/}"
      fi

      if [ -n "${_T_FPM_VRN}" ] && [ "${_NEW_FPM_SETUP}" = "YES" ]; then
        _satellite_tune_fpm_workers
        sed -i "s/^_PHP_FPM_VERSION=.*/_PHP_FPM_VERSION=${_T_FPM_VRN}/g" /root/.${_USER}.octopus.cnf &> /dev/null
        ( umask 022; _ltd_put_in "${_dscUsr}/log" fpm.txt "${_T_FPM_VRN}" )
        if [ "${_PHP_FPM_MULTI}" = "NO" ]; then
          # a held move keeps the file as the login wrote it
          [ "${_ltdVrnHeld}" = "YES" ] || [ "${_ltdFpmKeep}" = "YES" ] \
            || _ltd_ctrl_put fpm.info "${_T_FPM_VRN}"
        else
          # the main login's own file, handed over through a handle: never
          # a hard link it put at the name
          _ltd_in_real_dir "${_dscUsr}/static/control" \
            _ltd_reown_here "${_USER}.ftp:${_ctlGroup}" ./fpm.info
        fi

        _PHP_SV=${_T_FPM_VRN//[^0-9]/}
        [ -z "${_PHP_SV}" ] && _PHP_SV=84

        # Update or create special system user if needed
        if [ "${_PHP_FPM_MULTI}" = "YES" ]; then
          _PHP_M_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
          _D_POOL="${_USER}.${_PHP_SV}"
          if [ ! -e "${_FMP_D_INC}" ] && [ -e "/run/${_D_POOL}.fpm.socket" ] && [ -x "/opt/php${_PHP_SV}/bin/php" ]; then
            _ltd_swap_in "${_FMP_D_INC%/*}" "${_FMP_D_INC##*/}" "set \$user_socket \"${_D_POOL}\";"
            _ltd_ctrl_stamp ".multi-fpm.${_xSrl}.pid" ""
          else
            _CHECK_FMP_D=$(_ltd_read_in "${_FMP_D_INC%/*}" "${_FMP_D_INC##*/}" | grep "${_D_POOL}" 2>&1)
            if [[ ! "${_CHECK_FMP_D}" =~ "${_D_POOL}" ]] && [ -e "/run/${_D_POOL}.fpm.socket" ] && [ -x "/opt/php${_PHP_SV}/bin/php" ]; then
              echo "${_D_POOL} must be updated in ${_FMP_D_INC}"
              _ltd_swap_in "${_FMP_D_INC%/*}" "${_FMP_D_INC##*/}" "set \$user_socket \"${_D_POOL}\";"
              _ltd_ctrl_stamp ".multi-fpm.${_xSrl}.pid" ""
            fi
          fi
        else
          _PHP_M_V="${_PHP_SV}"
          _ltd_ctrl_rm '.multi-fpm*.pid'
          _ltd_rm_in "${_FMP_D_INC%/*}" "${_FMP_D_INC##*/}"
        fi

        # The PHP versions to reload once every pool file of the account is
        # final (see the pool loop below)
        _FPM_RLD=" "

        # Update/create web users
        for m in ${_PHP_M_V}; do
          if [ -x "/opt/php${m}/bin/php" ]; then
            if [ "${_PHP_FPM_MULTI}" = "YES" ]; then
              _WEB="${_USER}.${m}.web"
              _POOL="${_USER}.${m}"
            else
              _WEB="${_USER}.web"
              _POOL="${_USER}"
            fi
            # the stamp records the pool version the user was set up for,
            # this release serial
            if getent passwd "${_WEB}" &> /dev/null && [ -d "/home/${_WEB}" ]; then
              if [ ! -e "/home/${_WEB}/.drush/.ctrl.php${m}.${_xSrl}.pid" ]; then
                echo "${_WEB} is updated to ${m}"
                _satellite_web_user_update "${m}"
              fi
            else
              echo "_NEW_PHP_TO_USE is ${m} for ${_WEB}, creating"
              _satellite_create_web_user "${m}"
              # a user made anew (its uid and groups) reaches the pool's
              # workers only through a reload, whether or not its file changes
              _ltd_fpm_reload_mark "${m}"
            fi
          fi
        done

        # Cleanup old pool files and set up new pools. Each pool file is made
        # aside, outside its version's pool.d/*.conf include, and put in place
        # by rename only when it differs; a PHP version is reloaded once, after
        # every pool file of the account is final, and only when one of its
        # pools was added, changed or removed, is not up, or has a user made
        # anew. A reload sent while a pool file was still being edited could
        # read a half-made pool (a master whose config fails stops every pool
        # it serves), and a reload of every version on every setup cut requests
        # in flight on versions nothing had changed for.
        # The other mode's pools (_pOld) are dropped after the loop, once
        # nginx is sent to the pools set up here (_pUp: the default one).
        _pOld=""
        if [ "${_PHP_FPM_MULTI}" = "YES" ]; then
          _PHP_M_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
          _pUp="/run/${_USER}.${_PHP_SV}.fpm.socket"
          for _pf in /opt/php*/etc/pool.d/"${_USER}".conf; do
            if [ -e "${_pf}" ] || [ -L "${_pf}" ]; then
              _pOld="${_pOld}${_pf} "
            fi
          done
        else
          _PHP_M_V="${_PHP_SV}"
          _pUp="/run/${_USER}.fpm.socket"
          for _pf in /opt/php*/etc/pool.d/"${_USER}".*.conf; do
            # the control panel's own pool, the cron-only pools
            # (_ltd_cron_pool) and the new panel's (_ltd_panel_ui) are not the
            # other mode's
            case "${_pf}" in */"${_USER}".hm.conf|*/"${_USER}".[cu][0-9]*.conf) continue ;; esac
            if [ -e "${_pf}" ] || [ -L "${_pf}" ]; then
              _pOld="${_pOld}${_pf} "
            fi
          done
          # the single pool of the version in use is replaced in place below;
          # one of another version listens on the same socket, so it goes: the
          # one whose master serves the socket in the loop below, when the new
          # file is made (_ltd_fpm_let_go), any other now
          _pkeep=""
          _pSrv=""
          if [ -x "/opt/php${_PHP_SV}/bin/php" ]; then
            _pkeep="${_PHP_SV}"
            _pSrv=$(_ltd_fpm_sock_ver "/run/${_USER}.fpm.socket")
          fi
          for _pf in /opt/php*/etc/pool.d/"${_USER}".conf; do
            [ -n "${_pSrv}" ] && [ "${_pf}" = "/opt/php${_pSrv}/etc/pool.d/${_USER}.conf" ] && continue
            _ltd_pool_drop "${_pf}" "${_pkeep}"
          done
        fi

        _ltdNrIn=" "
        _pHeld=NO
        for m in ${_PHP_M_V}; do
          if [ -x "/opt/php${m}/bin/php" ]; then
            if [ "${_PHP_FPM_MULTI}" = "YES" ]; then
              _WEB="${_USER}.${m}.web"
              _POOL="${_USER}.${m}"
              _pTpl=/var/xdrago/conf/fpm-pool-foo-multi.conf
            else
              _WEB="${_USER}.web"
              _POOL="${_USER}"
              _pTpl=/var/xdrago/conf/fpm-pool-foo.conf
            fi
            _pFile="/opt/php${m}/etc/pool.d/${_POOL}.conf"
            _pNew="/opt/php${m}/etc/pool.d/.${_POOL}.conf.new"
            rm -f -- "${_pNew}"
            cp -af "${_pTpl}" "${_pNew}"
            sed -i "s/.ftp/.web/g" "${_pNew}" &> /dev/null
            wait
            sed -i "s/\/data\/disk\/foo\/.tmp/\/home\/foo.web\/.tmp/g" "${_pNew}" &> /dev/null
            wait
            sed -i "s/foo.web/${_WEB}/g" "${_pNew}" &> /dev/null
            wait
            sed -i "s/THISPOOL/${_POOL}/g" "${_pNew}" &> /dev/null
            wait
            sed -i "s/foo/${_USER}/g" "${_pNew}" &> /dev/null
            wait

            if [[ "${m}" == 8* ]] && [ -e "/opt/etc/fpm/fpm-pool-common-modern.conf" ]; then
              sed -i "s/fpm-pool-common.conf/fpm-pool-common-modern.conf/g" "${_pNew}" &> /dev/null
              wait
            elif [[ "${m}" == 7* ]] && [ -e "/opt/etc/fpm/fpm-pool-common-legacy.conf" ]; then
              sed -i "s/fpm-pool-common.conf/fpm-pool-common-legacy.conf/g" "${_pNew}" &> /dev/null
              wait
            fi

            if [ -n "${_PHP_FPM_TIMEOUT}" ] && [ "${_PHP_FPM_TIMEOUT}" -ge 60 ]; then
              _PHP_TO="${_PHP_FPM_TIMEOUT}s"
              sed -i "s/180s/${_PHP_TO}/g" "${_pNew}" &> /dev/null
              wait
            fi

            if [ -n "${_CHILD_MAX_FPM}" ] && [ "${_CHILD_MAX_FPM}" -ge 2 ]; then
              sed -i "s/pm.max_children =.*/pm.max_children = ${_CHILD_MAX_FPM}/g" "${_pNew}" &> /dev/null
              wait
            fi

            if [ -n "${_FPM_MEM_LIMIT}" ] && [ "${_FPM_MEM_LIMIT}" -ge 64 ]; then
              echo "php_admin_value[memory_limit] = ${_FPM_MEM_LIMIT}M" >> "${_pNew}"
              wait
            fi

            # Once the account's identities have left www-data, its pools run
            # in the account's own web group (after the include, which sets
            # www-data), also while an identity outside the account holds that
            # group too and root's record names it at B (_web_group_conv). A
            # group that does not resolve would fail this whole PHP version
            # on reload, so it is written only when it does.
            # A record of B left by a phase-B rollback that was cut short
            # (rb=1) does not count while the account's own user is still
            # listed in www-data: the pools keep www-data until the next
            # conversion run has re-checked shares.
            _T_WGS=$(_web_group_state "${_USER}")
            if [ "$(_web_group_conv "${_USER}" "${_T_WGS}")" = "wg-${_USER} B" ] \
              && getent group "${_T_WGS##* }" > /dev/null 2>&1 \
              && ! { [ "$(_web_group_rb "${_USER}")" = "rb" ] \
                && [[ ",$(getent group www-data | cut -d: -f4)," == *",${_USER},"* ]]; }; then
              echo "group = ${_T_WGS##* }" >> "${_pNew}"
            fi

            _switch_newrelic ${m} ${_POOL} 0 "${_pNew}"
            _ltd_valkey_login_inc "${_pNew}"

            # the version that serves the single pool's socket lets it go
            # first; one that cannot keeps the pool, and a later pass tries again
            if [ "${_PHP_FPM_MULTI}" != "YES" ]; then
              if ! _ltd_fpm_let_go "${_POOL}" "${m}"; then
                rm -f -- "${_pNew}"
                _pHeld=YES
                continue
              fi
              # the file of a version that served the socket in the loop above
              # and ended since: two versions with the pool keep each other down
              for _pf in /opt/php*/etc/pool.d/"${_USER}".conf; do
                _ltd_pool_drop "${_pf}" "${m}"
              done
            fi

            if [ -f "${_pFile}" ] && [ ! -L "${_pFile}" ] \
              && cmp -s -- "${_pNew}" "${_pFile}"; then
              rm -f -- "${_pNew}"
            else
              _ltd_fpm_reload_mark "${m}"
              mv -f -- "${_pNew}" "${_pFile}"
              # a pool file put in place takes the key when its PHP loads New Relic
              _newrelic_in_ini "${m}" && _ltdNrIn="${_ltdNrIn}${m} "
            fi
            # a pool file in place that its master never took up (a pass cut
            # off before its reload)
            if [ ! -S "/run/${_POOL}.fpm.socket" ]; then
              _ltd_fpm_reload_mark "${m}"
              # its master takes the pool, and the key in it, on this reload
              _newrelic_in_ini "${m}" && _ltdNrIn="${_ltdNrIn}${m} "
            fi

            mkdir -p /var/www/phpcache/${_USER}/${_POOL}
            _T_WG=$(_web_group "${_USER}")
            [ -n "${_T_WG}" ] && chgrp "${_T_WG}" /var/www/phpcache/${_USER}/${_POOL}
            chmod 770 /var/www/phpcache/${_USER}/${_POOL}
          fi
        done
        _perhost_anon_cap_write "${_USER}"
        # a version that loses the single pool goes before the one that takes it
        if [ "${_PHP_FPM_MULTI}" != "YES" ]; then
          case "${_FPM_RLD}" in
            *" ${_PHP_SV} "*) _FPM_RLD="${_FPM_RLD/ ${_PHP_SV} / }${_PHP_SV} " ;;
          esac
        fi
        for m in ${_FPM_RLD}; do
          _ltd_fpm_reload "${m}"
          # a pool built with the account's own new New Relic key went in (a
          # version reloaded only for a pool dropped from it took no key)
          [ "${_ltdNrOwn:-}" = "YES" ] && [[ "${_ltdNrIn:-}" == *" ${m} "* ]] && _ltdOwnFpm=YES
        done
        if [ "${_pHeld}" = "NO" ]; then
          rm -f -- "/var/backups/ltd/fpmcore/${_USER}.fpm-move" /opt/php*/etc/pool.d/".${_USER}.conf.moving"
        fi
        # After a switch between single- and multi-FPM mode: nginx sends the
        # account's sites to the other mode's pools until it reloads, so they
        # go only after a reload that sends it to the pools set up above
        # (dropped with the rest, every site got a 502 in between). A config
        # nginx refuses keeps them, as nginx keeps its running one.
        if [ -n "${_pOld}" ]; then
          _FPM_RLD=" "
          _pWt=0
          while [ ! -S "${_pUp}" ] && [ "${_pWt}" -lt 30 ]; do
            sleep 0.5
            _pWt=$(( _pWt + 1 ))
          done
          if nginx -t &> /dev/null; then
            # nginx reloads in the background: its old workers, which still
            # send the sites to the old pools, are waited for (15 s at most)
            _pNgx=$( { tr -dc '0-9' < /run/nginx.pid; } 2> /dev/null )
            _pNgxW=""
            [ -n "${_pNgx}" ] && _pNgxW=$(pgrep -P "${_pNgx}" 2> /dev/null | tr '\n' ' ')
            service nginx reload &> /dev/null
            _ltd_ngx_read
            _pWt=0
            while [ "${_pWt}" -lt 30 ]; do
              _pLive=""
              for _pw in ${_pNgxW}; do
                kill -0 "${_pw}" 2> /dev/null && _pLive=YES && break
              done
              [ -z "${_pLive}" ] && break
              sleep 0.5
              _pWt=$(( _pWt + 1 ))
            done
            for _pf in ${_pOld}; do
              _ltd_pool_drop "${_pf}"
            done
            for m in ${_FPM_RLD}; do
              _ltd_fpm_reload "${m}"
            done
          else
            _ltd_notice "nginx-configtest-${_USER}" \
              "nginx -t FAILED after the FPM mode of ${_USER} changed -- NOT reloaded, its old pools kept" \
              "$(nginx -t 2>&1 | tail -3 | tr '\n' ' ')"
          fi
        fi
      fi
    fi
  fi
  # a reload a cut-off pass owed the account's pool files
  _ltd_fpm_owed_reload
  # the control panel's own pool, after the account's pools are final
  _ltd_hm_pool
  # the cron-only pools of the account's pools, after those are final
  _ltd_cron_pool
}

#
# Manage mirroring of drush aliases.
_manage_site_drush_alias_mirror() {

  # The main login owns ~/.drush (its home is never immutable): every remove
  # and copy into it below runs inside the real directory (_ltd_in_real_dir),
  # never through a link at its name into another alias store.
  local _ftpD="/home/${_USER}.ftp/.drush"
  _desymlink_planted "${_ftpD}"
  _ALS_TEST=$(ls -la /home/${_USER}.ftp/.drush/*.alias.drushrc.php 2>&1)
  if [[ ! "${_ALS_TEST}" =~ "No such file" ]]; then
    for _Alias in `find /home/${_USER}.ftp/.drush/*.alias.drushrc.php \
      -maxdepth 1 -type f | sort`; do
      _AliasFile=$(echo "${_Alias}" | cut -d'/' -f5 | awk '{ print $1}' 2>&1)
      if [ ! -e "${_pthParentUsr}/.drush/${_AliasFile}" ] \
        && [ ! -z "${_AliasFile}" ]; then
        _ltd_in_real_dir "${_ftpD}" rm -f -- "./${_AliasFile}"
     fi
    done
  fi

  _ltd_in_real_dir "${_ftpD}" rm -f -- ./hm.alias.drushrc.php \
    ./self.alias.drushrc.php
  # an alias name that is not a regular file (a FIFO, a device link, a
  # directory) is never root's to open: the diff below reads every copy.
  # Removed through _ACCT_RM_OWN_PL: what another user owns stays.
  _ltd_in_real_dir "${_ftpD}" find . -maxdepth 1 \
    -name '*.alias.drushrc.php' ! -type f -exec perl -e "${_ACCT_RM_OWN_PL}" -- \
    r "$(_acct_walk_uids "${_USER}" || echo 0)" - {} + > /dev/null 2>&1
  # oN's own ~/.drush, its ghost markers in log/ctrl and its undo/ are oN's
  # to swap too: every remove, marker and move below acts inside the real
  # directories only
  if [ -e "${_dscUsr}/.drush/.alias.drushrc.php" ]; then
    _ltd_in_real_dir "${_dscUsr}/.drush" rm -f -- ./.alias.drushrc.php
  fi

  _isAliasUpdate=NO
  _GHOST_REAPED=NO
  local _ftpKey=""
  local _ftpLast=""
  local _ftpMiss=NO
  local _ftpLines="/var/backups/ltd/.stores/${_USER}.ftp.lines"
  local _ftpPrev=""
  _ftpPrev=$(cat "${_ftpLines}" 2>/dev/null)
  for _Alias in `find ${_pthParentUsr}/.drush/*.alias.drushrc.php \
    -maxdepth 1 -type f | sort`; do
    ### echo Last_AliasName is ${_AliasName}
    _SiteDir=
    _SiteName=
    _AliasName=
    _AliasName=$(echo "${_Alias}" | cut -d'/' -f6 | awk '{ print $1}' 2>&1)
    _AliasName=$(echo "${_AliasName}" \
      | sed "s/.alias.drushrc.php//g" \
      | awk '{ print $1}' 2>&1)
    if [ "${_AliasName}" = "hm" ] \
      || [ "${_AliasName}" = "none" ] \
      || [[ "${_AliasName}" =~ (^)"platform_" ]] \
      || [[ "${_AliasName}" =~ (^)"server_" ]] \
      || [[ "${_AliasName}" =~ (^)"self" ]] \
      || [[ "${_AliasName}" =~ (^)"hostmaster" ]] \
      || [ -z "${_AliasName}" ]; then
      _IS_SITE=NO
      _AliasName=
      _SiteName=
      _SiteDir=
    else
      _SiteName="${_AliasName}"
      ### echo _SiteName is "${_SiteName}"
      _SiteDir=
      if [[ "${_SiteName}" =~ ".restore"($) ]]; then
        _IS_SITE=NO
        # A .restore alias is Aegir's own transient artifact for a restore task,
        # and this loop runs every 3 minutes against the AUTHORITATIVE alias dir
        # -- so deleting one mid-restore pulls the alias out from under the task.
        # The ghost branch below already refuses to reap while a task is in
        # flight or while the alias is fresh; this leg had no guard at all.
        if _provision_running; then
          : # Ægir task in flight -- the restore may still need this alias
        elif [ -n "$(find ${_Alias} -mmin -60 2>/dev/null)" ]; then
          : # written in the last hour -- likely the task that owns it
        else
          _ltd_in_real_dir "${_pthParentUsr}/.drush" \
            rm -f -- "./${_SiteName}.alias.drushrc.php"
        fi
      else
        # Read whole by its key: a platform path may hold a blank or a colon.
        _SiteDir=$(_ltd_read_in "${_pthParentUsr}/.drush" "${_Alias##*/}" \
          | sed -n "s/^[[:space:]]*'site_path'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" \
          | head -n 1 2>&1)
        # Fail closed: a degraded/mid-rewrite alias parses to an empty or
        # non-/data/disk site_path -> KEEP, never reap on a bad parse.
        if [ -z "${_SiteDir}" ] \
          || [ "${_SiteDir}" = "${_SiteDir#/data/disk/}" ]; then
          _IS_SITE=YES
          _ltd_in_real_dir "${_pthParentUsr}/log/ctrl" \
            rm -f -- "./ghost-ltd-${_SiteName}.seen" 2>/dev/null
          # An alias root cannot parse is never copied: a copy of it still in
          # place keeps the line it last landed with, none keys "<name> none".
          _ftpLast=$(_ltd_ftp_line_last "${_SiteName}")
          if [ -n "${_ftpLast}" ] && _ltd_in_real_dir "${_ftpD}" \
            _ltd_is_file_here "${_SiteName}.alias.drushrc.php"; then
            _ftpKey="${_ftpKey}${_ftpLast}"$'\n'
          else
            _ftpKey="${_ftpKey}${_SiteName} none"$'\n'
          fi
        elif [ -e "${_SiteDir}/drushrc.php" ] \
          || [ -L "${_SiteDir}/drushrc.php" ]; then
          # drushrc.php present = a registered, live site. Mirror its alias to
          # the limited-shell user. Do NOT also require files/private: those are
          # native-symlinked store targets that can be transiently absent.
          # A valid sighting always clears the ghost hold marker, so a site
          # that recovered mid-hold never carries a stale count into a reap.
          _ltd_in_real_dir "${_pthParentUsr}/log/ctrl" \
            rm -f -- "./ghost-ltd-${_SiteName}.seen" 2>/dev/null
          _ltd_ftp_copy_keyed "${_SiteName}"
        else
          # A site whose copy landed before keeps it while its directory is
          # away: put again as for a live site (a reset of ~/.drush removes
          # every copy), so the key names the copy in place and a site the
          # tenant takes out of view and back (a platform under ~/static
          # renamed and back) keys the same both ways. One never landed gets
          # no copy and keys "<name> none".
          if [ -n "$(_ltd_ftp_line_last "${_SiteName}")" ]; then
            _ltd_ftp_copy_keyed "${_SiteName}"
          else
            _ftpKey="${_ftpKey}${_SiteName} none"$'\n'
          fi
          # drushrc.php absent = ghost candidate. This runs every 3 minutes, so a
          # mid-install/clone site (alias written before its dir is populated)
          # MUST NOT be reaped: skip while an Ægir task is in flight, and while
          # the alias is recently written (< 60 min). Then gate on the opt-in
          # _GHOST_ALIASES_CLEANUP flag (no night.inc.sh here, so check inline).
          if _provision_running; then
            : # Ægir task in flight -- the site may be mid-build
          elif [ -n "$(find ${_Alias} -mmin -60 2>/dev/null)" ]; then
            : # alias freshly written (< 60 min) -- likely mid-install/clone
          elif [[ "${_SiteDir}" =~ "aegir/distro" ]]; then
            : # front-end companion (control panel machinery, stale after a
            : # hostname rename or distro bump) -- never reaped here; the
            : # nightly classifier owns these as operator-review items
          elif [ -e "/root/.standby.cnf" ]; then
            : # replication standby: aliases and site dirs arrive by
            : # replication and rsync on their own clocks, so a mid-sync
            : # mismatch is normal -- never reap here
          elif _ltd_site_dir_holds "${_SiteDir}"; then
            # The site dir is there and holds files: a site that lost only
            # drushrc.php while its vhost still serves it, never a ghost. Its
            # alias stays and its hold marker goes; the nightly rebuilds the
            # file or names the site for review.
            _ltd_in_real_dir "${_pthParentUsr}/log/ctrl" \
              rm -f -- "./ghost-ltd-${_SiteName}.seen" 2>/dev/null
            echo "LOST drushrc.php in ${_SiteDir} for ${_SiteName}: its site dir is there, its alias stays"
          else
            _GA_OCT="/root/.$(basename ${_pthParentUsr} 2>/dev/null).octopus.cnf"
            _GA_ON=NO
            grep -qiE "^[[:space:]]*_GHOST_ALIASES_CLEANUP=[\"' ]*YES" "${_GA_OCT}" 2>/dev/null && _GA_ON=YES
            grep -qiE "^[[:space:]]*_GHOST_ALIASES_CLEANUP=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null && _GA_ON=YES
            echo "ZOMBIE ${_SiteDir} detected for ${_SiteName}"
            if [ "${_GA_ON}" = "YES" ]; then
              # The alias mtime is no protection during an inbound xoct/xcopy
              # transfer (rsync -a preserves source mtimes; rsync is not a
              # provision process), and /etc/boa/.pause_tasks_maint.cnf is
              # auto-removed on hosted systems within minutes. So persist the
              # first sighting in a marker this script owns and act only once
              # the marker is 48h old: any transfer or rename-rewrite window
              # is far shorter, and on an armed system the classified nightly
              # reaper (client notice, operator-review skips) acts first.
              # Markers start only while the flag is YES, so a flip never
              # mass-reaps accumulated ghosts on its first pass.
              # The marker is made exclusively inside the real log/ctrl (empty,
              # as touch made it), never through a link at its name, and the
              # alias moves only from the real ~/.drush into the real undo/
              # (a link at undo/ would take it anywhere).
              _ltd_in_real_dir "${_pthParentUsr}/log" mkdir -p ./ctrl
              _GA_MARK="${_pthParentUsr}/log/ctrl/ghost-ltd-${_SiteName}.seen"
              if [ ! -e "${_GA_MARK}" ]; then
                _ltd_in_real_dir "${_pthParentUsr}/log/ctrl" \
                  dd of="./${_GA_MARK##*/}" conv=excl status=none < /dev/null 2> /dev/null
                echo "GHOST ${_SiteName}.alias sighted, held for 48h before any move"
              elif [ -n "$(find ${_GA_MARK} -mmin +2880 2>/dev/null)" ]; then
                mkdir -p ${_pthParentUsr}/undo
                _GHOST_REAPED=YES
                _ltd_in_real_dir "${_pthParentUsr}/log/ctrl" rm -f -- "./${_GA_MARK##*/}"
                _ltd_in_real_dir "${_ftpD}" rm -f -- "./${_SiteName}.alias.drushrc.php"
                if _ltd_in_real_dir "${_pthParentUsr}/undo" _ltd_take_here \
                  "${_pthParentUsr}/.drush" "${_SiteName}.alias.drushrc.php" &> /dev/null; then
                  echo "GHOST ${_SiteName}.alias.drushrc.php moved to ${_pthParentUsr}/undo/"
                else
                  echo "GHOST ${_SiteName}.alias.drushrc.php not moved: ~/.drush or undo/ is not the real directory, or the move failed"
                fi
              else
                echo "GHOST ${_SiteName}.alias sighted, still inside the 48h hold"
              fi
            else
              echo "GHOST ${_SiteName}.alias detected (dry-run; set _GHOST_ALIASES_CLEANUP=YES to move)"
            fi
          fi
        fi
      fi
    fi
  done
  # The two Drush 9+ yml stores are rebuilt each on its own: the instance's
  # (the Aegir user's), converted from its drushrc aliases, and the
  # limited-shell copy, converted from the site alias copies above. Each is
  # rebuilt when no finished rebuild of it is on record for the aliases it is
  # converted from, or when it holds aliases but no yml alias (emptied by
  # hand, or never built). The instance's sum covers its drushrc aliases,
  # names and content; the limited-shell copy's covers root's view of every
  # site alias: its name and root's bytes of the copy in place (a site whose
  # directory is away keeps its copy, put again; one never copied keys
  # "<name> none"), so a copy that lands and a site that goes change it, and
  # nothing the tenant does can; a pass in which a copy did not land decides
  # nothing for that store. The
  # records are root's own, never taken from a store listing, and each
  # store's triggers stay quiet for an hour once a rebuild of the same
  # aliases was tried, so a store that keeps failing costs one rebuild an
  # hour; a failed rebuild keeps the store it had. The records sit in a dot
  # directory: the nightly age prune of /var/backups/ltd/*/* never reaches it.
  local _aliasSetDir="/var/backups/ltd/.stores"
  local _aliasSetMark="${_aliasSetDir}/${_USER}.md5"
  local _aliasSetTry="${_aliasSetDir}/${_USER}.try"
  local _aliasSetFtpMark="${_aliasSetDir}/${_USER}.ftp.md5"
  local _aliasSetFtpTry="${_aliasSetDir}/${_USER}.ftp.try"
  local _aliasSetSum=""
  local _aliasSetFtpSum=""
  local _aliasSetWhy=""
  local _aliasSetFtpWhy=""
  local _aliasSetErr=""
  local _aliasSetRc=0
  _aliasSetSum=$(_ltd_in_real_dir "${_pthParentUsr}/.drush" _ltd_alias_set_sum)
  if [ -n "${_aliasSetSum}" ]; then
    if [ "$(cat "${_aliasSetMark}" 2>/dev/null)" != "${_aliasSetSum}" ]; then
      _aliasSetWhy="no finished rebuild on record for the current drushrc aliases"
    elif _ltd_holds "${_pthParentUsr}/.drush" '*.alias.drushrc.php' \
      && ! _ltd_holds "${_pthParentUsr}/.drush/sites" '*.site.yml'; then
      _aliasSetWhy="the store holds no yml alias"
    fi
    _ltd_alias_store_held "${_aliasSetTry}" "${_aliasSetSum}" && _aliasSetWhy=""
  fi
  if getent passwd "${_USER}.ftp" > /dev/null 2>&1 \
    && [ "${_ftpMiss}" != "YES" ] && _ltd_in_real_dir "${_ftpD}" true; then
    _aliasSetFtpSum=$(printf '%s' "${_ftpKey}" | LC_ALL=C sort | md5sum | cut -d' ' -f1)
    # every site's line as it stands after a pass in which every copy
    # landed: which sites have a copy to keep (_ltd_ftp_line_last)
    [ -d "${_aliasSetDir}" ] || mkdir -p "${_aliasSetDir}"
    chmod 0700 "${_aliasSetDir}"
    printf '%s' "${_ftpKey}" > "${_ftpLines}"
  fi
  if [ -n "${_aliasSetFtpSum}" ]; then
    if [ "$(cat "${_aliasSetFtpMark}" 2>/dev/null)" != "${_aliasSetFtpSum}" ]; then
      if [ "${_isAliasUpdate}" = "YES" ]; then
        _aliasSetFtpWhy="a site alias copy changed"
      else
        _aliasSetFtpWhy="no finished rebuild on record for the current alias copies"
      fi
    elif _ltd_holds "${_ftpD}" '*.alias.drushrc.php' \
      && ! _ltd_holds "${_ftpD}/sites" '*.site.yml'; then
      _aliasSetFtpWhy="the store holds no yml alias"
    fi
    _ltd_alias_store_held "${_aliasSetFtpTry}" "${_aliasSetFtpSum}" && _aliasSetFtpWhy=""
  fi
  # The alias-store rebuild regenerates ~/.drush/sites from the
  # drushrc aliases -- on a standby those arrive by rsync mid-window, and
  # a rebuild against a half-landed set bakes the gaps in. Scoped gate:
  # everything above (users, inis, pools) already ran.
  if [ -x "/usr/bin/drush10" ] && [ "${_GHOST_REAPED}" != "YES" ] \
    && [ ! -e "/root/.standby.cnf" ]; then
    if [ -n "${_aliasSetWhy}${_aliasSetFtpWhy}" ]; then
      [ -d "${_aliasSetDir}" ] || mkdir -p "${_aliasSetDir}"
      chmod 0700 "${_aliasSetDir}"
    fi
    # Each store's record is dropped and its try written before the store is
    # touched, so a pass killed mid-rebuild leaves no record of a finished one.
    if [ -n "${_aliasSetFtpWhy}" ]; then
      echo "Alias stores of ${_USER}: ${_aliasSetFtpWhy}; rebuilding the limited-shell store"
      rm -f "${_aliasSetFtpMark}"
      echo "${_aliasSetFtpSum}" > "${_aliasSetFtpTry}"
      chage -M 99999 ${_USER}.ftp &> /dev/null
      _ltd_alias_store_rebuild "${_USER}.ftp"
      _aliasSetRc=$?
      chage -M 90 ${_USER}.ftp &> /dev/null
      if [ "${_aliasSetRc}" -eq 0 ]; then
        echo "${_aliasSetFtpSum}" > "${_aliasSetFtpMark}"
      else
        # the tenant's own settings can fail it: reported here, not mailed
        echo "Alias stores of ${_USER}: the limited-shell store was not rebuilt ($(_ltd_alias_store_why "${_aliasSetRc}")); retried after an hour"
      fi
    fi
    ### Update Drush yml sites aliases also for Ægir system user
    if [ -n "${_aliasSetWhy}" ]; then
      echo "Alias stores of ${_USER}: ${_aliasSetWhy}; rebuilding the instance store"
      rm -f "${_aliasSetMark}"
      if ! echo "${_aliasSetSum}" > "${_aliasSetTry}"; then
        _aliasSetErr="${_aliasSetTry} could not be written"
      fi
      _ltd_alias_store_rebuild "${_USER}"
      _aliasSetRc=$?
      if [ -n "${_aliasSetErr}" ]; then
        :
      elif [ "${_aliasSetRc}" -ne 0 ]; then
        _aliasSetErr="$(_ltd_alias_store_why "${_aliasSetRc}")"
      elif ! echo "${_aliasSetSum}" > "${_aliasSetMark}"; then
        _aliasSetErr="${_aliasSetMark} could not be written"
      fi
      if [ "${_aliasSetErr}" = "${_aliasSetTry} could not be written" ]; then
        _ltd_notice "aliasstores-${_USER}" \
          "Drush 9+ alias store of ${_USER}: ${_aliasSetErr}" \
          "rebuilt on every pass until it can be"
      elif [ -n "${_aliasSetErr}" ]; then
        _ltd_notice "aliasstores-${_USER}" \
          "Drush 9+ alias store of ${_USER} not rebuilt" \
          "${_aliasSetErr}; retried after an hour, or on the next pass when an alias changes"
      fi
    fi
  fi
}
#
# Manage Primary Users.
# provision parks the de-typed psr/log overlay of every Drupal 10+ unlock
# (a clone, migrate or restore deploy, provision-dunlock) under the account's
# ~/.tmp/psr-log-<date>-<rand> and touches the dir, since mv keeps the
# overlay's old mtime. Nothing reads a stash back (the re-lock re-applies the
# overlay from the account's Drush), so it goes after a week -- on EVERY run,
# unlike the release-gated ~/.tmp sweep above it, which fires once per serial.
# Older releases stashed the same dirs beside the site archives under
# backups/; those are pruned by the same age so the pile ends everywhere.
# Bare paths, -maxdepth 1 and -type d: a planted link is neither followed nor
# matched (as at the sweep above), and -execdir removes each hit from inside
# the directory find walked, never by a path through a name swapped since.
_prune_psr_log_stash() {
  local _h="${1}"
  [ -n "${_h}" ] && [ -d "${_h}" ] || return 0
  find ${_h}/.tmp -mindepth 1 -maxdepth 1 -type d -name 'psr-log-*' \
    -mtime +6 -execdir rm -rf {} + &> /dev/null
  find ${_h}/backups -mindepth 1 -maxdepth 1 -type d -name 'psr-log-*' \
    -mtime +6 -execdir rm -rf {} + &> /dev/null
}

# Where root keeps a moved account's relay records (as xoct and xmass write
# them), and where this worker keeps the confirmed names of the servers such
# accounts moved to. Plain assignments, never taken from the environment.
_LTD_MIG_REC_DIR="/root"
_LTD_MOVED_DIR="/var/log/boa"

# A host name in lowercase DNS form, at least two labels.
_ltd_valid_fqdn() {
  [ "${#1}" -le 253 ] \
    && [[ "${1}" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]]
}

# The address and the name of the last new server looked up this pass: a
# box's moved accounts mostly share one, which DNS is then asked about once.
_LTD_MOVED_MEMO_IP=""
_LTD_MOVED_MEMO_NAME=""

# One DNS question: the reply's status on the first line ("status NOERROR",
# "status NXDOMAIN", "status SERVFAIL", ...; "status none" when no reply came),
# then the data of each answer record of the type asked, so a classless
# delegation's CNAME in front of a PTR is never taken for it. dig's own exit
# status is 0 for any reply, a server failure included, so the status line is
# what tells an answer. $1 = PTR (of the address $2) or A (of the name $2).
_ltd_dig() {
  local _o _st
  if [ "${1}" = "PTR" ]; then
    _o="$(dig +time=2 +tries=1 +noall +comments +answer -x "${2}" 2> /dev/null)"
  else
    _o="$(dig +time=2 +tries=1 +noall +comments +answer A "${2}" 2> /dev/null)"
  fi
  _st="$(printf '%s\n' "${_o}" | sed -n 's/.*->>HEADER<<-.* status: \([A-Z]*\),.*/\1/p' | head -n 1)"
  echo "status ${_st:-none}"
  printf '%s\n' "${_o}" | awk -v t="${1}" '$0 !~ /^;/ && $4 == t { print $5 }'
}

# The name of the server at the IPv4 address $1: a name its reverse record
# gives, printed only when that name's own address record is the same address,
# so a login by the name shown reaches that server (where the reverse record
# is still the provider's own, its name is the one shown). A confirmed name is
# kept a day per address in /var/log/boa, which releases leave in place. Past
# that day the kept name is used again unless DNS answers (NOERROR or
# NXDOMAIN, never a server failure or no reply) and names no server at the
# address: only then does it go, so the welcome built from it does not flap.
# Nothing when no name is confirmed.
_ltd_moved_host() {
  local _ip="${1}" _c _n _ptr _fwd _ans _old=""
  _c="${_LTD_MOVED_DIR}/ltd-moved-host.${_ip}"
  if [ -f "${_c}" ] && [ ! -L "${_c}" ]; then
    _old="$(head -n 1 "${_c}" 2> /dev/null)"
    _ltd_valid_fqdn "${_old}" || _old=""
    if [ -n "${_old}" ] && [ -n "$(find "${_c}" -mmin -1440 2> /dev/null)" ]; then
      echo "${_old}"
      return 0
    fi
  fi
  _ptr="$(_ltd_dig PTR "${_ip}")"
  case "$(printf '%s\n' "${_ptr}" | head -n 1)" in
    "status NOERROR"|"status NXDOMAIN") _ans=YES ;;
    *) _ans=NO ;;
  esac
  if [ "${_ans}" = "YES" ]; then
    # read as lines, never word-split and globbed: a name is DNS's text
    while IFS= read -r _n; do
      _n="${_n%.}"
      _n="${_n,,}"
      _ltd_valid_fqdn "${_n}" || continue
      _fwd="$(_ltd_dig A "${_n}")"
      if printf '%s\n' "${_fwd}" | sed 1d | grep -qxF "${_ip}"; then
        mkdir -p "${_LTD_MOVED_DIR}"
        printf '%s\n' "${_n}" > "${_c}.new.$$" && mv -f -- "${_c}.new.$$" "${_c}"
        echo "${_n}"
        return 0
      fi
      # a name its own lookup got no real answer for confirms nothing either
      # way: noted, so the kept name stays, and the next name is asked
      case "$(printf '%s\n' "${_fwd}" | head -n 1)" in
        "status NOERROR"|"status NXDOMAIN") ;;
        *) _ans=NO ;;
      esac
    done < <(printf '%s\n' "${_ptr}" | sed 1d | head -n 3)
    # DNS answered and named no server at this address: the kept name goes
    if [ "${_ans}" = "YES" ]; then
      rm -f -- "${_c}"
      return 0
    fi
  fi
  [ -n "${_old}" ] && echo "${_old}"
  return 0
}

# The welcome of a moved account's login, as an lshell intro line. Every value
# in it is checked by the caller to hold no quote or backslash. $1 = the new
# server (a name or an address), $2 = this server's name (may be empty), $3 =
# the day of the move (may be empty), $4 = the login's name there (empty when
# the account's name there is not known for sure), $5 = dev for a platform
# developer login, which a move does not set up there by itself, $6 = the
# login's own ending after the account's name (.ftp, .<client>), for a login
# whose name there is not known.
_ltd_moved_intro() {
  local _s="Its" _here="This server" _who="${4}" _where=""
  [ -n "${3}" ] && _s="Since ${3} its"
  [ -n "${2}" ] && _here="This server, ${2},"
  if [ -z "${_who}" ]; then
    _who="<account>${6}"
    _where='\n   where <account> is the name this account has there'
  fi
  printf '%s' 'intro : "\n      ======== This account has moved to another server ========\n'
  printf '%s' "\n   ${_s} sites are served by the new server ${1}."
  printf '%s' "\n   ${_here} only forwards their traffic: the account's"
  printf '%s' '\n   files here are an old copy, and nothing changed here reaches'
  printf '%s' '\n   the live sites.\n'
  if [ "${5}" = "dev" ]; then
    printf '%s' '\n   Log in to the new server instead, once your host has set this'
    printf '%s' "\n   developer login up there${_where:+,}${_where}:\n"
  else
    printf '%s' "\n   Log in to the new server instead, with the same password and keys${_where:+,}${_where}:\n"
  fi
  printf '%s' "\n      ssh ${_who}@${1}\n"
  printf '%s' '\n   The same goes for SFTP. Here this login reaches only its own home'
  printf '%s' '\n   directory, whose files were not moved: download from it anything'
  printf '%s' '\n   you still need. Drush, Composer and the database tools no longer'
  printf '%s\n' '\n   run here: run them on the new server.\n"'
}

# What a moved account's logins may no longer run on the server it moved from:
# every tool that acts on a site or its database, the lists the client
# sub-accounts' "files, not code" policy takes out ([grp:ltd-shell] in the
# lshell template), from all three lists, overssh being the one-shot SSH
# command's. The sites and databases left here are the copy frozen at the
# move, and a scripted call never sees the welcome: a nightly drush sql-dump
# over SSH kept dumping that copy, without an error, after its account moved.
# Refused now, it fails at once. The home and its file tools stay.
_ltd_moved_tools() {
  echo "allowed : - ['bee', 'bower', 'bzr', 'checkmyperms', 'composer', 'cvs', 'dr', 'drush', 'drush8', 'drush10', 'drush11', 'grav', 'grunt', 'guard', 'gulp', 'mybackup', 'mydumper', 'myloader', 'mysql', 'mysqldump', 'node', 'npm', 'npx', 'openssl', 's4cmd', 'sqlmagic', 'ssh', 'svn', 'vdrush', 'vendor/bin/dr', 'vendor/drush/drush/drush.php']"
  echo "allowed_shell_escape : - ['bee', 'bower', 'composer', 'dr', 'drush', 'drush8', 'drush10', 'drush11', 'grav', 'grunt', 'guard', 'gulp', 'mybackup', 'mysql', 'mysqldump', 'node', 'npm', 'npx', 'scp', 'sqlmagic', 'ssh', 'vdrush', 'vendor/bin/dr', 'vendor/drush/drush/drush.php']"
  echo "overssh : - ['bee', 'composer', 'dr', 'drush', 'drush8', 'drush10', 'drush11', 'grav', 'mydumper', 'myloader', 'mysql', 'mysqldump', 'vdrush', 'vendor/bin/dr', 'vendor/drush/drush/drush.php']"
}

# A moved account's logins on the server it moved from. Once a migration has
# made the account a relay here (root's proxied marker, COMPLETE, beside its
# source-role record naming the new server), the pass skips the account and
# writes no section for its logins, so lshell holds each to its own home: the
# part the completion notice asks the client to download from. Without a word
# of the move such a login reads as broken. Each of the account's shell logins
# gets a section whose welcome says where the account lives now and how to log
# in there, and which takes out every tool that acts on a site or its database
# (_ltd_moved_tools); its path stays the home alone. The account's name there is taken
# from the record only when a migration tool wrote it: a record adopted from an
# older tool's copy carries a name the account could have left (xoct asks the
# new server before it acts on one), so the welcome then names no login.
# Called only for an account whose own sections are not written this pass.
# $1 = the account.
_ltd_moved_stanzas() {
  local _a="${1}" _m _r _f _at _ip _po _new _old _day="" _l _shl _there _kind
  _m="${_LTD_MIG_REC_DIR}/.${_a}.migproxy.proxied"
  _r="${_LTD_MIG_REC_DIR}/.${_a}.migproxy.cnf"
  for _f in "${_m}" "${_r}"; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] \
      && [ "$(stat -c '%u' "${_f}" 2> /dev/null)" = "0" ] || return 0
  done
  grep -qx '_MIG_PROXIED=COMPLETE' "${_m}" 2> /dev/null || return 0
  grep -qx '_MIG_ROLE=source' "${_r}" 2> /dev/null || return 0
  _ip="$(sed -n 's/^_MIG_PEER_IP=//p' "${_r}" 2> /dev/null | head -n 1)"
  [[ "${_ip}" =~ ^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$ ]] \
    || return 0
  _po="$(sed -n 's/^_MIG_PEER_OCT=//p' "${_r}" 2> /dev/null | head -n 1)"
  [[ "${_po}" =~ ^[a-z0-9-]+$ ]] || _po="${_a}"
  grep -q '^_MIG_ADOPTED=' "${_r}" 2> /dev/null && _po=""
  _at="$(sed -n 's/^_MIG_PROXIED_AT=//p' "${_m}" 2> /dev/null | head -n 1)"
  [[ "${_at}" =~ ^[0-9]{9,11}$ ]] && _day="$(date -d "@${_at}" '+%Y-%m-%d' 2> /dev/null)"
  [[ "${_day}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || _day=""
  if [ "${_LTD_MOVED_MEMO_IP}" = "${_ip}" ]; then
    _new="${_LTD_MOVED_MEMO_NAME}"
  else
    _new="$(_ltd_moved_host "${_ip}")"
    _LTD_MOVED_MEMO_IP="${_ip}"
    _LTD_MOVED_MEMO_NAME="${_new}"
  fi
  _ltd_valid_fqdn "${_new}" || _new="${_ip}"
  _old="$(hostname -f 2> /dev/null)"
  _old="${_old,,}"
  _ltd_valid_fqdn "${_old}" || _old=""
  for _l in $(getent group lshellg 2> /dev/null | cut -d: -f4 | tr ',' '\n' \
    | grep -E "^${_a}\.[a-z0-9][a-z0-9._-]*$" | sort -u); do
    _shl="$(getent passwd "${_l}" 2> /dev/null | cut -d: -f7)"
    case "${_shl}" in
      /usr/bin/mysecureshell|/usr/bin/lshell) ;;
      *) continue ;;
    esac
    _there=""
    [ -n "${_po}" ] && _there="${_po}${_l#"${_a}"}"
    _kind=""
    [[ "${_l}" == *"${_LTD_PLATFORM_SUFFIX}" ]] && _kind=dev
    echo >> ${_THIS_LTD_CONF}
    echo "[${_l}]" >> ${_THIS_LTD_CONF}
    _ltd_moved_intro "${_new}" "${_old}" "${_day}" "${_there}" "${_kind}" "${_l#"${_a}"}" >> ${_THIS_LTD_CONF}
    _ltd_moved_tools >> ${_THIS_LTD_CONF}
  done
  return 0
}

#
# Find correct IP.
_find_correct_ip() {
  local _ipv4Re='^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$'
  ### Use or save only a dotted quad: a value saved from an unchecked
  ### answer is dropped and asked again, over HTTPS only.
  if [ -e "/root/.found_correct_ipv4.cnf" ] \
    && [[ ! "$(cat /root/.found_correct_ipv4.cnf 2>/dev/null | tr -d '[:space:]')" =~ ${_ipv4Re} ]]; then
    rm -f /root/.found_correct_ipv4.cnf
  fi
  if [ -e "/root/.found_correct_ipv4.cnf" ]; then
    _LOC_IP=$(cat /root/.found_correct_ipv4.cnf 2>/dev/null | tr -d '[:space:]')
  else
    _LOC_IP=$(curl ${_crlGet} https://api.ipify.org | tr -d '[:space:]')
    if [[ ! "${_LOC_IP}" =~ ${_ipv4Re} ]]; then
      _LOC_IP=$(curl ${_crlGet} https://ipv4.icanhazip.com | tr -d '[:space:]')
    fi
    [[ "${_LOC_IP}" =~ ${_ipv4Re} ]] || _LOC_IP=""
    if [ ! -z "${_LOC_IP}" ]; then
      echo ${_LOC_IP} > /root/.found_correct_ipv4.cnf
    fi
  fi
}

#
# Restrict node if needed.
_fix_node_in_lshell_access() {
  if [ -e "/etc/lshell.conf" ]; then
    _PrTestPhantom=$(grep "PHANTOM" /root/.*.octopus.cnf 2>&1)
    _PrTestCluster=$(grep "CLUSTER" /root/.*.octopus.cnf 2>&1)
    _PrTestUltra=$(grep "ULTRA" /root/.*.octopus.cnf 2>&1)
    _PrTestMonster=$(grep "MONSTER" /root/.*.octopus.cnf 2>&1)
    if [[ "${_PrTestPhantom}" =~ "PHANTOM" ]] \
      || [[ "${_PrTestUltra}" =~ "ULTRA" ]] \
      || [[ "${_PrTestMonster}" =~ "MONSTER" ]] \
      || [[ "${_PrTestCluster}" =~ "CLUSTER" ]] \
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

#
# Restrict php if needed.
_fix_php_in_lshell_access() {
  if [ -e "/etc/lshell.conf" ]; then
    _PrTestPhantom=$(grep "PHANTOM" /root/.*.octopus.cnf 2>&1)
    _PrTestCluster=$(grep "CLUSTER" /root/.*.octopus.cnf 2>&1)
    _PrTestUltra=$(grep "ULTRA" /root/.*.octopus.cnf 2>&1)
    _PrTestMonster=$(grep "MONSTER" /root/.*.octopus.cnf 2>&1)
    if [[ "${_PrTestPhantom}" =~ "PHANTOM" ]] \
      || [[ "${_PrTestUltra}" =~ "ULTRA" ]] \
      || [[ "${_PrTestMonster}" =~ "MONSTER" ]] \
      || [[ "${_PrTestCluster}" =~ "CLUSTER" ]] \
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

# _ltd_notice for a standing condition: its incident line, pass log line
# and mail all once a day under the key $1 (_ltd_notice alone mails once a
# day but logs every call).
_ltd_notice_daily() {
  local _t
  _t=$(stat -c %Y "/var/log/boa/manage-ltd-${1//[^a-zA-Z0-9._-]/}.alerted" 2> /dev/null)
  if [[ "${_t}" =~ ^[0-9]+$ ]] && [ "$(( $(date +%s) - _t ))" -lt 86400 ]; then
    return 0
  fi
  _ltd_notice "$@"
}
# The same line in an account's control panel core (a panel last upgraded on
# an older release): its pool and its dispatcher run on the box's PHP 8 from
# this pass on, and only the Octopus upgrade heals it there, so an account the
# upgrade has not reached yet, or skips, kept a panel that answered 500. Made
# optional as the account, inside the panel's real includes/ directory, on the
# root its hostmaster alias names ($1, already held to one of the account's
# own aegir/distro/<n> trees). The panel's files are the account's, and a
# name the account can change is read without following a link or blocking.
_ltd_hm_core_heal() {
  local _r="${1}" _o
  _o='function _drupal_error_handler($error_level, $message, $filename, $line, $context) {'
  [ -n "${_r}" ] && [ -d "${_r}/includes" ] && [ ! -L "${_r}/includes" ] || return 0
  _ltd_read_in "${_r}/includes" bootstrap.inc | grep -qxF "${_o}" || return 0
  _ltd_in_real_dir "${_r}/includes" _ltd_as_owner_here "${_USER}:${_usrGroup}" \
    timeout -k 2 20 sed -i 's/^function _drupal_error_handler(\$error_level, \$message, \$filename, \$line, \$context) {$/function _drupal_error_handler($error_level, $message, $filename, $line, $context = NULL) {/' ./bootstrap.inc &> /dev/null
  if _ltd_read_in "${_r}/includes" bootstrap.inc | grep -qxF "${_o}"; then
    _ltd_notice_daily "hm-core-heal-${_USER}" \
      "the control panel core of ${_USER} keeps an error handler PHP 8 cannot call" \
      "${_r}/includes/bootstrap.inc: the panel fails on PHP 8 until its Octopus upgrade"
  else
    echo "INFO: control panel core ${_r} of ${_USER}: error handler made safe for PHP 8"
  fi
}
# A bounded read of a regular file for the page check, as the account: a FIFO,
# a device or a file swapped underneath holds the judge ten seconds at most.
# $1 = the file, $2 = the most bytes read (16384).
_ltd_fpm_head() {
  [ -f "${1}" ] || return 1
  timeout -k 2 10 dd if="${1}" iflag=nonblock,fullblock bs="${2:-16384}" count=1 \
    status=none 2> /dev/null
}
# Why a codebase cannot run on a PHP-FPM version, the pairs websh refuses on
# the command line (one line, empty when it can): a Composer floor in
# vendor/composer/platform_check.php above it, a Drupal 8+ core's own minimum
# above it, any Drupal 8, Drupal 7 below 7.79 or Drupal 6 below 6.58 on PHP
# 8.0+, and a Drupal 7 (7.79-7.92) or Pressflow 6 (6.58-6.60) core that still
# declares the error handler PHP 8 cannot call. $1 = the site's root, $2 = the
# version (NN). Runs as the account, inside _ltd_fpm_judge.
_ltd_fpm_why() {
  local _r="${1}" _v="${2}" _app="" _c="" _fl="" _mj _mn _o
  _o='function _drupal_error_handler($error_level, $message, $filename, $line, $context) {'
  if [ -f "${_r}/vendor/composer/platform_check.php" ]; then
    _app="${_r}"
  else
    case "${_r##*/}" in
      web|docroot|html) [ -f "${_r%/*}/vendor/composer/platform_check.php" ] && _app="${_r%/*}" ;;
    esac
  fi
  if [ -n "${_app}" ]; then
    _c=$(_ltd_fpm_head "${_app}/vendor/composer/platform_check.php")
    if [[ "${_c}" =~ PHP_VERSION_ID[[:space:]]*\>=[[:space:]]*([0-9]{5}) ]]; then
      _fl=$(( 10#${BASH_REMATCH[1]} / 100 ))
      _fl="${_fl:0:1}${_fl:2:1}"
      if [ "${_v}" -lt "${_fl}" ]; then
        echo "its vendor/composer/platform_check.php needs PHP ${_fl:0:1}.${_fl:1:1} or newer"
        return 0
      fi
    fi
  fi
  if [ -f "${_r}/core/lib/Drupal.php" ]; then
    _c=$(_ltd_fpm_head "${_r}/core/lib/Drupal.php")
    [[ "${_c}" =~ const[[:space:]]+VERSION[[:space:]]*=[[:space:]]*\'([0-9]+)\.([0-9]+) ]] || return 0
    _mj="${BASH_REMATCH[1]}"
    _mn="${BASH_REMATCH[2]}"
    if [ -z "${_app}" ]; then
      _fl=""
      if [[ "${_c}" =~ const[[:space:]]+MINIMUM_PHP[[:space:]]*=[[:space:]]*\'([0-9])\.([0-9])[^0-9] ]]; then
        _fl="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
      else
        _c=$(_ltd_fpm_head "${_r}/core/includes/bootstrap.inc")
        [[ "${_c}" =~ DRUPAL_MINIMUM_PHP\'?[[:space:]]*[=,][[:space:]]*\'([0-9])\.([0-9])[^0-9] ]] \
          && _fl="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
      fi
      if [[ "${_fl}" =~ ^[5-9][0-9]$ ]] && [ "${_v}" -lt "${_fl}" ]; then
        echo "Drupal ${_mj}.${_mn} needs PHP ${_fl:0:1}.${_fl:1:1} or newer"
        return 0
      fi
    fi
    [ "${_mj}" = "8" ] && [ "${_v}" -ge 80 ] && echo "Drupal ${_mj}.${_mn} cannot run on PHP 8.0 or newer"
    return 0
  fi
  [ "${_v}" -ge 80 ] || return 0
  _c=$(_ltd_fpm_head "${_r}/includes/bootstrap.inc")
  if [[ "${_c}" =~ define\([[:space:]]*\'VERSION\'[[:space:]]*,[[:space:]]*\'7\.([0-9]+) ]]; then
    _mn="${BASH_REMATCH[1]}"
    if [ "$(( 10#${_mn} ))" -lt 79 ]; then
      echo "Drupal 7.${_mn} cannot run on PHP 8.0 or newer"
    elif [ "$(( 10#${_mn} ))" -le 92 ] \
      && _ltd_fpm_head "${_r}/includes/bootstrap.inc" 1048576 | grep -qxF "${_o}"; then
      echo "Drupal 7.${_mn}: its includes/bootstrap.inc declares an error handler PHP 8.0 or newer cannot call"
    fi
    return 0
  fi
  _c=$(_ltd_fpm_head "${_r}/modules/system/system.module")
  [[ "${_c}" =~ define\([[:space:]]*\'VERSION\'[[:space:]]*,[[:space:]]*\'6\.([0-9]+) ]] || return 0
  _mn="$(( 10#${BASH_REMATCH[1]} ))"
  if [ "${_mn}" -lt 58 ]; then
    echo "Drupal 6.${_mn} cannot run on PHP 8.0 or newer"
  elif [ "${_mn}" -le 60 ] \
    && _ltd_fpm_head "${_r}/includes/common.inc" 1048576 | grep -qxF "${_o}"; then
    echo "Drupal 6.${_mn}: its includes/common.inc declares an error handler PHP 8.0 or newer cannot call"
  fi
}
# The PHP-FPM version each site's own include names, and the default
# include's, read as root: the worker writes a site's include as root in the
# account's post.d, 0600 under root's usual umask, which the account itself
# cannot read. One line
# each, "<site> <NN>", and "- <NN>" for the default include; every name is
# read inside the real directory, never through a link, and bounded.
_ltd_fpm_served() {
  local _inc="${_dscUsr}/config/server_master/nginx/post.d" _f _s _v
  [ -d "${_inc}" ] || return 0
  while IFS= read -r _f; do
    _f="${_f#./}"
    case "${_f}" in
      fpm_include_default.inc) _s="-" ;;
      fpm_include_site_*.inc) _s="${_f#fpm_include_site_}"; _s="${_s%.inc}" ;;
      # its rules, "= <root> <NN>", in the order nginx runs them
      fpm_include_platform.inc)
        _ltd_read_in "${_inc}" "${_f}" \
          | sed -n 's/^# rule \(\/[A-Za-z0-9._\/-]*\) \([5-9][0-9]\)$/= \1 \2/p' | head -n 1500
        continue
        ;;
      *) continue ;;
    esac
    [[ "${_s}" == "-" || "${_s}" =~ ^[a-z0-9.-]+$ ]] || continue
    _v=$(_ltd_read_in "${_inc}" "${_f}" \
      | sed -n 's/.*user_socket "[^"]*\.\([0-9][0-9]\)".*/\1/p' | head -n 1)
    [[ "${_v}" =~ ^[5-9][0-9]$ ]] && printf '%s\n' "${_s} ${_v}"
  done < <(_ltd_in_real_dir "${_inc}" find . -maxdepth 1 -type f -name 'fpm_include_*.inc' \
    2> /dev/null | head -n 5000)
}
# ~/static/control/.fpm-in-force.info: what the web server has loaded of the
# account's PHP-FPM choices, for websh's check before a Migrate, a Clone or an
# Upgrade (_cpp_fpm_guard), which otherwise knows only what the control files
# ask for. Those reach nginx up to 18 minutes later: a pass every 3 minutes,
# and one change of the account's own in _LTD_RELOAD_SECS. The lines are
# _ltd_fpm_served's ("<site> <NN>", "= <root> <NN>" in the order nginx runs
# them, "- <NN>" for the account's default, its one version in single-FPM
# mode), then "# end": a record without it is no record. Root reads it only to
# compare.
# It says what nginx has, never what is on disk for it: it is written only when
# no reload is owed, nginx was given these includes (_ltd_fpm_stored) and has
# read them (_ltd_ngx_took). A reload that failed, a pass cut off before its
# reload or a file the account store refused leaves it as it was, which is then
# still what nginx has. Where nginx reads for longer than a pass waits it stays
# behind until the next pass. Two cases are not seen, both for moments: the
# workers of another reload, whose master read the includes before this change
# and started them after it; and workers that crashed between the store's copy
# and the reload's effect, started again with the config the master still holds.
#
# The folder nginx reads the account's FPM includes from: root's store where it
# is armed (as _ltd_ui_stored tells it), else the account's own.
_ltd_ngx_inc_dir() {
  local _s="/etc/nginx/boa-acct.d/${_USER}"
  if [ -d "${_s}" ] && [ -x "/opt/local/bin/ngxstore" ] \
    && grep -qE "^[[:space:]]*(export[[:space:]]+)?_NGINX_ACCT_STORE=[\"']?YES" /root/.barracuda.cnf 2> /dev/null; then
    echo "${_s}/config/server_master/nginx/post.d"
  else
    echo "${_dscUsr}/config/server_master/nginx/post.d"
  fi
}
# An include's words with its comments, blanks, quotes and backslashes gone.
_ltd_fpm_words() {
  sed '/^[[:space:]]*#/d' | tr -d ' \t\n"\\'
}
# Status 0 when what nginx is given of the account's FPM includes says what the
# account's own say ($1, _ltd_fpm_served's text). With the account store armed
# nginx reads root's copies, which ngxstore makes at a reload in a form of its
# own (every word quoted, no comments), and a copy it refused stays as it was.
_ltd_fpm_stored() {
  local _s _got _p
  _s=$(_ltd_ngx_inc_dir)
  [ "${_s}" = "${_dscUsr}/config/server_master/nginx/post.d" ] && return 0
  _got=$(grep -Hm1 -F user_socket "${_s}"/fpm_include_default.inc "${_s}"/fpm_include_site_*.inc 2> /dev/null \
    | sed -n -e 's#^.*/fpm_include_default\.inc:.*user_socket"\{0,1\} *"[^"]*\.\([0-9][0-9]\)".*#- \1#p' \
      -e 's#^.*/fpm_include_site_\([a-z0-9.-]*\)\.inc:.*user_socket"\{0,1\} *"[^"]*\.\([0-9][0-9]\)".*#\1 \2#p' \
    | sort)
  [ "${_got}" = "$(grep -v '^= ' <<< "${1}" | sed '/^$/d' | sort)" ] || return 1
  # the platform rules, by the words nginx runs: the "# rule" lines are not in
  # the copy
  _p=$(_ltd_read_in "${_dscUsr}/config/server_master/nginx/post.d" fpm_include_platform.inc | _ltd_fpm_words)
  [ "$(_ltd_fpm_words 2> /dev/null < "${_s}/fpm_include_platform.inc")" = "${_p}" ]
}
# Status 0 when every nginx worker that takes connections was started after the
# newest change in the folder of _ltd_ngx_inc_dir (its FPM includes, and the
# folder itself for one that went), so each has read them as they are. A
# reload is only asked for: the master reads for seconds on a server with many
# vhosts, and goes on with its old config when it cannot use the new one.
# Ages in hundredths of a second, both counted back from now: a worker's against
# the start of a process begun just now, which the kernel counts on the same
# clock (a container's /proc/uptime is not on it). Status 2 when there is no
# nginx to ask, or no such folder: nothing to wait for, and nothing to record.
_ltd_ngx_took() {
  local IFS=$' \t\n' _d _m _now _chg _ngx _w _st _zero _n=0
  local -a _f=()
  _d=$(_ltd_ngx_inc_dir)
  _m=$(_ltd_in_real_dir "${_d}" find . -maxdepth 1 \( -name . -o -name 'fpm_include_*.inc' \) \
    -printf '%T@\n' 2> /dev/null | sort -n | tail -n 1)
  [[ "${_m}" =~ ^([0-9]+)\.([0-9]{2}) ]] || return 2
  _m=$(( BASH_REMATCH[1] * 100 + 10#${BASH_REMATCH[2]} ))
  _ngx=$( { tr -dc '0-9' < /run/nginx.pid; } 2> /dev/null )
  [ -n "${_ngx}" ] && [ -d "/proc/${_ngx}" ] || return 2
  _now=$(date +%s%N)
  _chg=$(( _now / 10000000 - _m ))
  # the 22nd field of a stat line, counted after the name, which may hold anything
  _st=$(cat /proc/self/stat 2> /dev/null)
  read -r -a _f <<< "${_st##*) }"
  _zero="${_f[19]:-}"
  [[ "${_zero}" =~ ^[0-9]+$ ]] || return 1
  for _w in $(pgrep -P "${_ngx}" 2> /dev/null); do
    _st=$(tr '\0' ' ' 2> /dev/null < "/proc/${_w}/cmdline")
    [[ "${_st}" == *"worker process"* && "${_st}" != *"shutting down"* ]] || continue
    { IFS= read -r _st < "/proc/${_w}/stat"; } 2> /dev/null || continue
    read -r -a _f <<< "${_st##*) }"
    [[ "${_f[19]:-}" =~ ^[0-9]+$ ]] || return 1
    [ "$(( _zero - _f[19] ))" -lt "${_chg}" ] || return 1
    _n=$(( _n + 1 ))
  done
  [ "${_n}" -gt 0 ]
}
# The record written, or left as it is. Once per pass, after the pass's last
# reload; waits 15 s at most, and only for a reload this pass asked for, and no
# longer than 45 s over all the accounts of a pass: a change of the box (a PHP
# version installed or removed) reloads for every one of them. An account past
# that is left to the next pass, which finds nginx's new workers there.
_ltdFifSpent=0
_ltd_fpm_record() {
  local _rec=.fpm-in-force.info _st="/var/backups/ltd/fpmcore/${_USER}.inforce" _key _v="" _txt _old="" _wt=0 _rc _t0
  [ -e "/var/backups/ltd/fpmcore/${_USER}.reload-owed" ] && return 0
  # the single pool's version is the one that serves its socket; no include
  # names it. A reload of PHP-FPM still owed stops nothing here: it changes
  # neither that nor what nginx has, and a refused one can stay owed for days.
  [ "${_ltdFpmMulti:-}" = "YES" ] || _v=$(_ltd_fpm_sock_ver "/run/${_USER}.fpm.socket")
  _key="# ${_ltdFpmMulti:-} ${_v} $(_ltd_ngx_fpm_fp)"
  [ -f "${_st}" ] && [ ! -L "${_st}" ] && _old=$(cat -- "${_st}" 2> /dev/null)
  if [ "${_old%%$'\n'*}" = "${_key}" ]; then
    # nothing changed since it was written: only an edit of it is put right
    _txt="${_old#*$'\n'}"
    [ "$(_ltd_ctrl_read "${_rec}")" = "${_txt}" ] || _ltd_ctrl_put "${_rec}" "${_txt}"
    return 0
  fi
  _txt=""
  _t0=${SECONDS}
  while :; do
    _ltd_ngx_took
    _rc=$?
    if [ "${_rc}" = 2 ]; then
      rm -f -- "${_st}"
      _ltd_ctrl_rm "${_rec}"
      return 0
    fi
    if [ "${_rc}" = 0 ]; then
      # read once: several processes a pinned site. nginx is asked again after
      # it, since the store's copies can be renewed meanwhile
      [ -n "${_txt}" ] || _txt=$(_ltd_fpm_served)
      _ltd_fpm_stored "${_txt}" && _ltd_ngx_took && break
    fi
    [ "${_ltdNgxRead:-}" = "YES" ] && [ "${_wt}" -lt 30 ] && [ "${_ltdFifSpent}" -lt 45 ] || return 0
    sleep 0.5
    _wt=$(( _wt + 1 ))
    _ltdFifSpent=$(( _ltdFifSpent + SECONDS - _t0 ))
    _t0=${SECONDS}
  done
  if [ "${_ltdFpmMulti:-}" != "YES" ]; then
    _txt="- ${_v}"
  fi
  # a default that cannot be told, or a list cut at _ltd_fpm_served's bounds:
  # nothing websh could judge by, so no record
  if ! grep -qE '^- [5-9][0-9]$' <<< "${_txt}" \
    || [ "$(grep -c '^= ' <<< "${_txt}")" -ge 1500 ] || [ "$(grep -c . <<< "${_txt}")" -ge 5000 ]; then
    rm -f -- "${_st}"
    _ltd_ctrl_rm "${_rec}"
    return 0
  fi
  # an include written while this looked: the next pass reads it
  [ "# ${_ltdFpmMulti:-} ${_v} $(_ltd_ngx_fpm_fp)" = "${_key}" ] || return 0
  _txt="# What the web server has loaded for this account. BOA writes this file and puts an edit right."$'\n'"${_txt}"$'\n'"# end"
  [ "$(_ltd_ctrl_read "${_rec}")" = "${_txt}" ] || _ltd_ctrl_put "${_rec}" "${_txt}"
  mkdir -p /var/backups/ltd/fpmcore && chmod 700 /var/backups/ltd/fpmcore
  printf '%s\n' "${_key}"$'\n'"${_txt}" > "${_st}.$$" && mv -f -- "${_st}.$$" "${_st}"
}
# The version of $3 (versions as NN, in BOA's order) nearest to $2, $2
# itself first, on which every codebase in $1 (roots, one a line) can run,
# by _ltd_fpm_why; the higher one of two at the same distance. Nothing when
# none can. Run as the account.
_ltd_fpm_nearest() {
  local _v="${2}" _t=" ${3} " _i _j _d _e _r _ok
  local -a _l=(56 70 71 72 73 74 80 81 82 83 84 85 86) _js=()
  for (( _i = 0; _i < ${#_l[@]}; _i++ )); do
    [ "${_l[_i]}" = "${_v}" ] && break
  done
  [ "${_i}" -lt "${#_l[@]}" ] || return 0
  for (( _d = 0; _d < ${#_l[@]}; _d++ )); do
    _js=("$(( _i + _d ))")
    [ "${_d}" -gt 0 ] && _js+=("$(( _i - _d ))")
    for _j in "${_js[@]}"; do
      [ "${_j}" -ge 0 ] && [ "${_j}" -lt "${#_l[@]}" ] || continue
      _e="${_l[_j]}"
      [[ "${_t}" == *" ${_e} "* ]] || continue
      _ok=YES
      while IFS= read -r _r; do
        [ -n "${_r}" ] || continue
        if [ -n "$(_ltd_fpm_why "${_r}" "${_e}")" ]; then
          _ok=NO
          break
        fi
      done <<< "${1}"
      if [ "${_ok}" = "YES" ]; then
        echo "${_e}"
        return 0
      fi
    done
  done
}
# The cli-per-platform.info folder of the codebase at $2 as a tenant writes
# it: relative to ~/static (~/static/... where the relative form would read
# as another), ~/distro/... or a /data/all/... root, a final web, docroot or
# html dropped. Nothing for a codebase elsewhere, which no line can name.
# $1 = the account's home.
# shellcheck disable=SC2088 # keys as the tenant spells them, ~ literal
_ltd_fpm_cli_key() {
  local _h="${1}" _r="${2%/}" _p=""
  case "${_r}" in
    "${_h}/static/"?*) _r="${_r#"${_h}/static/"}" ;;
    "${_h}/distro/"?*) _r="${_r#"${_h}/distro/"}"; _p="~/distro/" ;;
    /data/all/?*) ;;
    *) return 1 ;;
  esac
  # websh drops a final web, docroot or html below the folder it names
  case "${_r}" in
    */web|*/docroot|*/html) _r="${_r%/*}" ;;
  esac
  [ -z "${_p}" ] && [[ "${_r}" == static/* ]] && _p="~/static/"
  _r="${_p}${_r}"
  [[ "${_r}" =~ ^(~/(static|distro)/)?[A-Za-z0-9._/-]+$ ]] && [[ "/${_r}/" != */../* ]] \
    && [[ "/${_r}/" != */./* ]] && [[ "${_r}" != *//* ]] || return 1
  printf '%s\n' "${_r}"
}
# Run as the account: every site of it whose codebase cannot run on the
# PHP-FPM version that serves it, one line each, "<site> <x.y> <why>", and
# "# <the site's root>" for every site judged, whose files decide it, then
# "> <site> <NN>" when a version of $3 can run it (_ltd_fpm_nearest). $1 =
# the account's home, $2 = the version its sites get when no include names
# one (NN), $3 = the versions a site can be moved to (installed, with the
# account's pool up; empty in single-FPM mode), $4 = the versions installed;
# on stdin the versions the includes name, from _ltd_fpm_served.
# The version that serves a site is the one its own include names, else the
# platform rule that holds its root (fpm_include_platform.inc), else the
# default include's (multi-FPM mode), else $2; the control panel is served
# from a pool of its own and is not judged here. A site whose own include
# overrides another version a platform rule gives it also gets "% <site> <NN>
# <rule's NN> <rule's root>", and an unpinned subdirectory site of an account
# with rules "^ <site>" (_ltd_fpm_plat_notes).
# Then the command line, once per codebase, the account's own platforms in
# ~/static that no site is on yet included ("# <root>" for each; a Migrate
# or a Clone onto one is judged by websh as a site task). Its Aegir tasks
# and drush run on the PHP websh picks for it, and websh refuses them before
# PHP starts when the codebase cannot run on it. Judged here is the account's
# lasting choice: the longest cli-per-platform.info folder holding the
# codebase, else cli.info, a version only when installed; a phpNN.info marker
# is a temporary choice and never moves a codebase. Such a codebase gets "~
# <NN|-> <CC> <folder> <why>": the version of $4 on which it can run nearest
# to its own folder's line, else to cli.info (- for none), the PHP it gets
# now, and its folder as _ltd_fpm_cli_key writes it. A codebase no folder can
# name, or one on the server's default PHP, which websh never judges, gets
# none. Codebases under one folder (web/ and html/ below it) share one line,
# judged together. The file's lines are taken as websh takes them
# (_ltd_cpp_key_norm and _ltd_cpp_key_path, kept in step with it) and
# matched by their real paths, as websh matches them.
_ltd_fpm_judge() {
  local _h="${1}" _d="${2}" _ft="${3:-}" _ci="${4:-}" _a _c _s _r _v _w _df="" _x _fv _fk
  local _dscUsr="${1}" _USER="${1##*/}" _ac="" _ln=0 _line _k _kv _rest _p _rp _cv _cb _bp _best _i _t _ko=""
  local -A _sv=() _cd=() _kr=() _kc=() _kb=() _kw=() _wc=() _nc=()
  local -a _lp=() _lv=() _fpr=() _fpv=()
  local _stp _kp
  _stp=$(cd -P -- "${_h}/static" 2> /dev/null && printf '%s' "${PWD}")
  _c=$(_ltd_fpm_head "${_h}/static/control/cli.info" 8 | tr -cd '0-9')
  [ -n "${_c}" ] && [[ " ${_ci} " == *" ${_c} "* ]] && _ac="${_c}"
  _c=""
  [ -f "${_h}/static/control/cli-per-platform.info" ] \
    && _c=$(_ltd_fpm_head "${_h}/static/control/cli-per-platform.info" 65536)
  while IFS= read -r _line; do
    _ln=$(( _ln + 1 ))
    [ "${_ln}" -le 200 ] || break
    _line="${_line%%#*}"
    _k=""
    read -r _k _kv _rest <<< "${_line}"
    [ -n "${_k}" ] && [ -n "${_kv}" ] && [ -z "${_rest}" ] || continue
    _kv="${_kv//[!0-9]/}"
    [ -n "${_kv}" ] && [[ " ${_ci} " == *" ${_kv} "* ]] || continue
    _ltd_cpp_key_norm "${_k}"
    _p=$(_ltd_cpp_key_path "${_LTD_CPP_KN}") && [ -d "${_p}" ] || continue
    _lp+=("${_p}")
    _lv+=("${_kv}")
  done <<< "${_c}"
  while read -r _s _v _x; do
    if [ "${_s}" = "=" ]; then
      [[ "${_v}" == /* ]] && [[ "${_x}" =~ ^[5-9][0-9]$ ]] || continue
      _fpr+=("${_v}")
      _fpv+=("${_x}")
      continue
    fi
    [[ "${_v}" =~ ^[5-9][0-9]$ ]] || continue
    if [ "${_s}" = "-" ]; then
      _df="${_v}"
    elif [[ "${_s}" =~ ^[a-z0-9.-]+$ ]]; then
      _sv["${_s}"]="${_v}"
    fi
  done
  for _a in "${_h}"/.drush/*.alias.drushrc.php; do
    [ -f "${_a}" ] && [ ! -L "${_a}" ] || continue
    _c=$(_ltd_fpm_head "${_a}")
    [[ "${_c}" =~ \'context_type\'[[:space:]]*=\>[[:space:]]*\'(site|platform)\' ]] || continue
    _x="${BASH_REMATCH[1]}"
    [[ "${_c}" =~ \'root\'[[:space:]]*=\>[[:space:]]*\'([^\']+)\' ]] || continue
    _r="${BASH_REMATCH[1]}"
    _r="${_r%/}"
    [[ "${_r}" == /* && "${_r}" != *$'\n'* ]] || continue
    if [ "${_x}" = "site" ]; then
      _s="${_a##*/}"
      _s="${_s%.alias.drushrc.php}"
      [[ "${_s}" =~ ^[a-z0-9.-]+$ ]] || continue
      case "${_s}" in
        hostmaster|hm) continue ;;
      esac
      case "${_r}" in
        "${_h}"/aegir/*) continue ;;
      esac
      # the platform rules as nginx runs them: the last one that holds the
      # root wins, a site's own include over any of them
      _fv=""
      _fk=""
      for (( _i = 0; _i < ${#_fpr[@]}; _i++ )); do
        case "${_r}/" in
          "${_fpr[_i]}/"*)
            _fv="${_fpv[_i]}"
            _fk="${_fpr[_i]}"
            ;;
        esac
      done
      if [ -n "${_sv[${_s}]:-}" ]; then
        [ -n "${_fv}" ] && [ "${_fv}" != "${_sv[${_s}]}" ] \
          && printf '%% %s %s %s %s\n' "${_s}" "${_sv[${_s}]}" "${_fv}" "${_fk}"
      elif [ "${#_fpr[@]}" -gt 0 ] \
        && [[ "${_c}" =~ \'aliases\'[[:space:]]*=\>[[:space:]]*array[[:space:]]*\(([^\)]*)\) ]] \
        && [[ "${BASH_REMATCH[1]}" =~ \'[^\'/]+/[^\']+\' ]]; then
        printf '^ %s\n' "${_s}"
      fi
      _v="${_sv[${_s}]:-${_fv:-${_df:-${_d}}}}"
      [[ "${_v}" =~ ^[5-9][0-9]$ ]] || continue
      [ -n "${_wc[${_v}|${_r}]+x}" ] || _wc["${_v}|${_r}"]=$(_ltd_fpm_why "${_r}" "${_v}")
      _w="${_wc[${_v}|${_r}]}"
      [ -n "${_w}" ] && printf '%s\n' "${_s} ${_v:0:1}.${_v:1:1} ${_w}"
      printf '%s\n' "# ${_r}"
      if [ -n "${_w}" ] && [ -n "${_ft}" ]; then
        [ -n "${_nc[${_v}|${_r}]+x}" ] || _nc["${_v}|${_r}"]=$(_ltd_fpm_nearest "${_r}" "${_v}" "${_ft}")
        [ -n "${_nc[${_v}|${_r}]}" ] && printf '%s\n' "> ${_s} ${_nc[${_v}|${_r}]}"
      fi
    else
      case "${_r}" in
        "${_h}/static/"?*) ;;
        *) continue ;;
      esac
      [ -n "${_cd[${_r}]+x}" ] || printf '%s\n' "# ${_r}"
    fi
    [ -z "${_cd[${_r}]+x}" ] || continue
    _cd["${_r}"]=1
    _rp=$(cd -P -- "${_r}" 2> /dev/null && printf '%s' "${PWD}") || _rp="${_r}"
    _cv=""
    _bp=""
    _best=0
    for (( _i = 0; _i < ${#_lp[@]}; _i++ )); do
      case "${_rp}/" in
        "${_lp[_i]}/"*)
          if [ "${#_lp[_i]}" -ge "${_best}" ]; then
            _best="${#_lp[_i]}"
            _cv="${_lv[_i]}"
            _bp="${_lp[_i]}"
          fi
          ;;
      esac
    done
    # the folder from the real path, as websh matches it (the account's
    # static tree spelt as such when the box mounts it elsewhere)
    _kp="${_rp}"
    if [ -n "${_stp}" ] && [ "${_stp}" != "${_h}/static" ]; then
      case "${_kp}/" in
        "${_stp}/"*) _kp="${_h}/static${_kp#"${_stp}"}" ;;
      esac
    fi
    _k=$(_ltd_fpm_cli_key "${_h}" "${_kp}") || continue
    # a move starts from the codebase's own folder's line, else from
    # cli.info: a line of a folder above it is no choice made for it
    _cb="${_ac}"
    if [ -n "${_cv}" ]; then
      _ltd_cpp_key_norm "${_k}"
      _p=$(_ltd_cpp_key_path "${_LTD_CPP_KN}") && [ "${_p}" = "${_bp}" ] && _cb="${_cv}"
    else
      _cv="${_ac}"
    fi
    [ -n "${_cv}" ] || continue
    [ -n "${_cb}" ] || _cb="${_cv}"
    # codebases websh takes for one folder (web/ and html/ below it) share
    # its line: one version must run them all
    if [ -z "${_kc[${_k}]+x}" ]; then
      _ko+="${_k}"$'\n'
      _kc["${_k}"]="${_cv}"
      _kb["${_k}"]="${_cb}"
      _kw["${_k}"]=""
    fi
    _kr["${_k}"]+="${_r}"$'\n'
    if [ -z "${_kw[${_k}]}" ]; then
      _kw["${_k}"]=$(_ltd_fpm_why "${_r}" "${_kc[${_k}]}")
    fi
  done
  while IFS= read -r _k; do
    [ -n "${_k}" ] && [ -n "${_kw[${_k}]}" ] || continue
    _t=$(_ltd_fpm_nearest "${_kr[${_k}]}" "${_kb[${_k}]}" "${_ci}")
    printf '%s\n' "~ ${_t:--} ${_kc[${_k}]} ${_k} ${_kw[${_k}]}"
  done <<< "${_ko}"
}
# The judge, run as the account and cut off after two minutes, given the
# versions the includes name on stdin. setpriv, not su: su starts its shell
# in a session of its own, where the timeout cannot reach what the shell
# started, and a child left behind holds the output open. $1 = the default
# version (NN), $2 = the versions a site can be moved to, $3 = the versions
# installed (_ltd_fpm_usable).
_ltd_fpm_judge_as() {
  local _uid _gid _sv
  _uid=$(id -u -- "${_USER}" 2> /dev/null)
  _gid=$(id -g -- "${_USER}" 2> /dev/null)
  [[ "${_uid}" =~ ^[0-9]+$ && "${_gid}" =~ ^[0-9]+$ ]] || return 125
  _sv=$(_ltd_fpm_served)
  timeout -k 10 120 setpriv --reuid="${_uid}" --regid="${_gid}" --init-groups \
    env -i PATH="/usr/local/bin:/usr/bin:/bin" /bin/bash \
    -c "$(declare -f _ltd_fpm_head _ltd_fpm_why _ltd_fpm_nearest _ltd_fpm_cli_key \
      _ltd_cpp_key_norm _ltd_cpp_key_path _ltd_fpm_judge); _ltd_fpm_judge $(printf '%q' "${_dscUsr}") ${1} $(printf '%q' "${2}") $(printf '%q' "${3}")" \
    2> /dev/null <<< "${_sv}"
}
# The PHP versions installed, as NN in BOA's order; with $1 = fpm only those
# a site of the account can be moved to: the account's pool for it up, and
# only in multi-FPM mode, where a site can have a version of its own (the
# mode this pass runs in, _ltd_fpm_multi_mode).
_ltd_fpm_usable() {
  local _e _out=""
  if [ "${1}" = "fpm" ]; then
    if [ -n "${_ltdFpmMulti:-}" ]; then
      [ "${_ltdFpmMulti}" = "YES" ] || return 0
    else
      [ -f "${_dscUsr}/static/control/multi-fpm.info" ] && [ -d "${_dscUsr}/tools/le" ] || return 0
    fi
  fi
  for _e in 56 70 71 72 73 74 80 81 82 83 84 85 86; do
    [ -x "/opt/php${_e}/bin/php" ] || continue
    [ "${1}" = "fpm" ] && [ ! -e "/run/${_USER}.${_e}.fpm.socket" ] && continue
    _out="${_out} ${_e}"
  done
  echo "${_out# }"
}
# The page check's own rows whose site or folder is gone: a comment row it
# wrote ("# <date> BOA moved <name> from PHP ...") and the row right after
# it, when that row names the same site or folder (in force or commented
# out), go together once the site's alias or the folder is gone. A deleted
# platform's line would otherwise be named in a warning on every drush and
# composer command and in every task log, and every row counts towards the
# 200 lines websh reads. A row the tenant wrote is never removed, and a
# cli-per-platform.info left with blank lines alone is removed. $1 = fpm
# (multi-fpm.info) or cli (cli-per-platform.info). Prints the names whose
# rows went.
_ltd_fpm_prune() {
  local LC_ALL=C
  local IFS=$' \t\n'
  local _f _body _i _n _k _rk _p _new="" _out="" _gone
  local -a _ls=()
  case "${1}" in
    fpm) _f=multi-fpm.info ;;
    cli) _f=cli-per-platform.info ;;
    *) return 0 ;;
  esac
  [ -f "${_dscUsr}/static/control/${_f}" ] && [ ! -L "${_dscUsr}/static/control/${_f}" ] || return 0
  _body=$(_ltd_ctrl_read "${_f}")
  grep -q '^# [0-9-]* BOA moved ' <<< "${_body}" || return 0
  mapfile -t _ls <<< "${_body}"
  _n="${#_ls[@]}"
  for (( _i = 0; _i < _n; _i++ )); do
    _gone=NO
    if [[ "${_ls[_i]}" =~ ^#\ [0-9]{4}-[0-9]{2}-[0-9]{2}\ BOA\ moved\ ([^ ]+)\ from\ PHP\  ]] \
      && [ "$(( _i + 1 ))" -lt "${_n}" ]; then
      _k="${BASH_REMATCH[1]}"
      _rk=""
      if [ "${1}" = "fpm" ]; then
        read -r _rk _ <<< "${_ls[_i+1]#\#}"
        _rk=${_rk//[^a-zA-Z0-9-.]/}
        _rk=${_rk,,}
        [[ "${_k}" =~ ^[a-z0-9.-]+$ ]] && [ "${_rk}" = "${_k}" ] \
          && [ ! -e "${_dscUsr}/.drush/${_k}.alias.drushrc.php" ] && _gone=YES
      else
        _rk="${_ls[_i+1]#\#}"
        read -r _rk _ <<< "${_rk%%#*}"
        if [ "${_rk}" = "${_k}" ] \
          && [[ "${_k}" =~ ^(~/(static|distro)/|/data/all/)?[A-Za-z0-9._-][A-Za-z0-9._/-]*$ ]] \
          && [[ "/${_k}/" != */../* ]] && [[ "/${_k}/" != */./* ]] && [[ "${_k}" != *//* ]]; then
          _ltd_cpp_key_norm "${_k}"
          _p=$(_ltd_cpp_key_path "${_LTD_CPP_KN}") && [ -d "${_p}" ] || _gone=YES
        fi
      fi
    fi
    if [ "${_gone}" = "YES" ]; then
      _out+="${_k}"$'\n'
      _i=$(( _i + 1 ))
      continue
    fi
    _new+="${_ls[_i]}"$'\n'
  done
  [ -n "${_out}" ] || return 0
  # a cli-per-platform.info left with nothing but blank lines goes
  if [ "${1}" = "cli" ] && [[ "${_new}" != *[![:space:]]* ]]; then
    _ltd_ctrl_rm "${_f}"
  else
    _ltd_ctrl_put "${_f}" "${_new%$'\n'}" || return 0
  fi
  printf '%s' "${_out}"
}
# A multi-fpm.info row read as the include builder reads it
# (_site_socket_inc_gen): the site name its first word, the version the
# digits of its second (words split on spaces and tabs); a name starting
# with # is a comment. Sets _LTD_MR_S (lower case, empty for a comment or
# no name) and _LTD_MR_V. $1 = the row.
_ltd_fpm_mrow() {
  local _s="" _v="" _r=""
  IFS=$' \t' read -r _s _v _r <<< "${1}"
  _LTD_MR_S=""
  _LTD_MR_V="${_v//[^0-9]/}"
  [[ "${_s}" == \#* ]] && return 0
  _s=${_s//[^a-zA-Z0-9-.]/}
  _LTD_MR_S="${_s,,}"
}
# The page check's moves into the main login's multi-fpm.info: each site the
# judge found a version for ("> <site> <NN>" lines in $1, its "<site> <x.y>
# <why>" line in $2) gets the line "<site> <n.n>" at the end, below a comment
# row that says when and why, and its own rows are commented out, never
# removed. A site is moved only when its last row names the version that
# serves it, or names none BOA runs: a row naming another version has not
# taken effect yet (its pool, that version's install, the next pass) and
# waits, so it is left as it is, and so is the site. The file is read and
# put back once, as the main login's; the judge's lines are the account's
# and are taken only in the alphabet a site name and a version have. Prints
# "<site> <x.y> <n.n> <why>" for each site moved.
_ltd_fpm_move_fpm() {
  local IFS=$' \t\n'
  local _body _line _s _v _t _w _new="" _done="" _day
  local -A _to=() _was=() _why=() _cur=()
  while read -r _ _s _t; do
    [[ "${_s}" =~ ^[a-z0-9.-]+$ ]] && [[ "${_t}" =~ ^(56|7[0-4]|8[0-6])$ ]] || continue
    _to["${_s}"]="${_t}"
  done <<< "${1}"
  [ "${#_to[@]}" -gt 0 ] || return 0
  while read -r _s _v _w; do
    [[ "${_s}" =~ ^[a-z0-9.-]+$ ]] && [ -n "${_to[${_s}]+x}" ] || continue
    _was["${_s}"]="${_v//[^0-9.]/}"
    _w="${_w//[^A-Za-z0-9 ._\/:,()+-]/}"
    _why["${_s}"]="${_w:0:200}"
  done <<< "${2}"
  _body=$(_ltd_ctrl_read multi-fpm.info)
  # each site's last row
  while LC_ALL=C IFS= read -r _line; do
    _ltd_fpm_mrow "${_line}"
    [ -n "${_LTD_MR_S}" ] && [ -n "${_to[${_LTD_MR_S}]+x}" ] || continue
    _cur["${_LTD_MR_S}"]="${_LTD_MR_V}"
  done <<< "${_body}"
  local _named=""
  for _s in "${!_to[@]}"; do
    # no include name over 255 bytes can exist (fpm_include_site_ + .inc): a
    # row for the site would never take effect
    [ "$(( ${#_s} + 21 ))" -le 255 ] || continue
    _v="${_cur[${_s}]:-}"
    case "${_v}" in
      56|70|71|72|73|74|80|81|82|83|84|85|86)
        if [ "${_v}" != "${_was[${_s}]//./}" ]; then
          # its last row already names the version the judge moves it to
          # (an account's row that waits out its window): the move is that
          # row, put in force by this pass with nothing written, when it
          # can give an include as the rebuild builds them
          [ "${_v}" = "${_to[${_s}]}" ] \
            && [ -x "/opt/php${_v}/bin/php" ] \
            && [ -e "${_dscUsr}/.drush/${_s}.alias.drushrc.php" ] \
            && [ -e "/run/${_USER}.${_v}.fpm.socket" ] \
            && _named+="${_s}"$'\n'
          continue
        fi
        ;;
    esac
    _done+="${_s}"$'\n'
  done
  _done=$(printf '%s' "${_done}" | LC_ALL=C sort)
  while read -r _s; do
    [ -n "${_s}" ] || continue
    printf '%s\n' "${_s} ${_was[${_s}]:-?} ${_to[${_s}]:0:1}.${_to[${_s}]:1:1} ${_why[${_s}]:-}"
  done <<< "${_named}"
  [ -n "${_done}" ] || return 0
  if [ -n "${_body}" ]; then
    while LC_ALL=C IFS= read -r _line; do
      _ltd_fpm_mrow "${_line}"
      [ -n "${_LTD_MR_S}" ] && [[ $'\n'"${_done}"$'\n' == *$'\n'"${_LTD_MR_S}"$'\n'* ]] && _line="#${_line}"
      _new+="${_line}"$'\n'
    done <<< "${_body}"
  fi
  _day=$(date +%F)
  while read -r _s; do
    _t="${_to[${_s}]:0:1}.${_to[${_s}]:1:1}"
    _new+="# ${_day} BOA moved ${_s} from PHP ${_was[${_s}]:-?} to ${_t}: ${_why[${_s}]:-}"$'\n'
    _new+="${_s} ${_t}"$'\n'
  done <<< "${_done}"
  _ltd_ctrl_put multi-fpm.info "${_new%$'\n'}" || return 0
  while read -r _s; do
    printf '%s\n' "${_s} ${_was[${_s}]:-?} ${_to[${_s}]:0:1}.${_to[${_s}]:1:1} ${_why[${_s}]:-}"
  done <<< "${_done}"
}
# The same into the main login's cli-per-platform.info: each folder the judge
# found a version for ("~ <NN> <CC> <folder> <why>" lines in $1) gets the
# line "<folder> <n.n>" at the end, below a comment row, and the rows of the
# same folder, as websh spells it (_ltd_cpp_key_norm), are commented out. A
# folder whose row in force already names that version is not written again
# and is named: that row does not reach the codebase.
# websh reads only the first 200 lines and 64 KiB, so a move that would put
# the file past them is not made, nor one into a file that is not a plain
# one (a link the tenant keeps there stays). Prints "<folder> <c.c> <n.n>
# <why>" for each folder moved and "! <folder> <c.c> <why> (<what stopped
# it>)" for each one not moved.
_ltd_fpm_move_cli() {
  local LC_ALL=C
  local IFS=$' \t\n'
  local _f="${_dscUsr}/static/control/cli-per-platform.info"
  local _body="" _line _k _v _t _c _w _rest _new="" _out="" _day _n=0 _done="" _no=""
  local -A _to=() _key=() _was=() _why=() _cur=()
  while read -r _ _t _c _k _w; do
    [[ "${_c}" =~ ^(56|7[0-4]|8[0-6])$ ]] || continue
    [[ "${_t}" == "-" || "${_t}" =~ ^(56|7[0-4]|8[0-6])$ ]] || continue
    # a folder in the forms _ltd_fpm_cli_key writes: relative to ~/static,
    # ~/static/..., ~/distro/... or /data/all/...
    [[ "${_k}" =~ ^(~/(static|distro)/|/data/all/)?[A-Za-z0-9._-][A-Za-z0-9._/-]*$ ]] \
      && [[ "/${_k}/" != */../* ]] && [[ "/${_k}/" != */./* ]] && [[ "${_k}" != *//* ]] || continue
    _w="${_w//[^A-Za-z0-9 ._\/:,()+-]/}"
    if [ "${_t}" = "-" ]; then
      _out+="! ${_k} ${_c:0:1}.${_c:1:1} ${_w:0:200} (no PHP installed can run it)"$'\n'
      continue
    fi
    _ltd_cpp_key_norm "${_k}"
    [[ "${_LTD_CPP_KN}" =~ ^[A-Za-z0-9._/-]+$ ]] || continue
    _to["${_LTD_CPP_KN}"]="${_t}"
    _key["${_LTD_CPP_KN}"]="${_k}"
    _was["${_LTD_CPP_KN}"]="${_c:0:1}.${_c:1:1}"
    _why["${_LTD_CPP_KN}"]="${_w:0:200}"
  done <<< "${1}"
  if [ "${#_to[@]}" -gt 0 ]; then
    if [ -e "${_f}" ] || [ -L "${_f}" ]; then
      [ -f "${_f}" ] && [ ! -L "${_f}" ] && _body=$(_ltd_ctrl_read cli-per-platform.info) \
        || _no="cli-per-platform.info is not a plain file"
    fi
  fi
  if [ "${#_to[@]}" -gt 0 ] && [ -z "${_no}" ]; then
    # the row in force of each folder: the last of the first 200 rows
    while IFS= read -r _line; do
      _n=$(( _n + 1 ))
      [ "${_n}" -le 200 ] || break
      _line="${_line%%#*}"
      _k=""
      read -r _k _v _rest <<< "${_line}"
      [ -n "${_k}" ] && [ -n "${_v}" ] && [ -z "${_rest}" ] || continue
      _ltd_cpp_key_norm "${_k}"
      [[ "${_LTD_CPP_KN}" =~ ^[A-Za-z0-9._/-]+$ ]] && [ -n "${_to[${_LTD_CPP_KN}]+x}" ] || continue
      _cur["${_LTD_CPP_KN}"]="${_v//[^0-9]/}"
    done <<< "${_body}"
    for _k in "${!_to[@]}"; do
      if [ "${_cur[${_k}]:-}" = "${_to[${_k}]}" ]; then
        # the line is there, yet the codebase gets another PHP: it does not
        # reach the codebase
        _out+="! ${_key[${_k}]} ${_was[${_k}]} ${_why[${_k}]} (its line does not reach the codebase)"$'\n'
      else
        _done+="${_k}"$'\n'
      fi
    done
    _done=$(printf '%s' "${_done}" | sort)
  fi
  if [ -n "${_done}" ]; then
    if [ -n "${_body}" ]; then
      while IFS= read -r _line; do
        _c="${_line%%#*}"
        _k=""
        read -r _k _v _rest <<< "${_c}"
        if [ -n "${_k}" ] && [ -n "${_v}" ] && [ -z "${_rest}" ]; then
          _ltd_cpp_key_norm "${_k}"
          [[ "${_LTD_CPP_KN}" =~ ^[A-Za-z0-9._/-]+$ ]] \
            && [[ $'\n'"${_done}"$'\n' == *$'\n'"${_LTD_CPP_KN}"$'\n'* ]] && _line="#${_line}"
        fi
        _new+="${_line}"$'\n'
      done <<< "${_body}"
    fi
    _day=$(date +%F)
    while IFS= read -r _k; do
      _t="${_to[${_k}]:0:1}.${_to[${_k}]:1:1}"
      _new+="# ${_day} BOA moved ${_key[${_k}]} from PHP ${_was[${_k}]} to ${_t}: ${_why[${_k}]}"$'\n'
      _new+="${_key[${_k}]} ${_t}"$'\n'
    done <<< "${_done}"
    if [ "$(printf '%s' "${_new}" | wc -l)" -gt 200 ] || [ "${#_new}" -gt 65536 ]; then
      _no="cli-per-platform.info would pass the 200 lines websh reads"
    elif ! _ltd_ctrl_put cli-per-platform.info "${_new%$'\n'}"; then
      _no="cli-per-platform.info could not be written"
    fi
    while IFS= read -r _k; do
      if [ -n "${_no}" ]; then
        _out+="! ${_key[${_k}]} ${_was[${_k}]} ${_why[${_k}]} (${_no})"$'\n'
      else
        _out+="${_key[${_k}]} ${_was[${_k}]} ${_to[${_k}]:0:1}.${_to[${_k}]:1:1} ${_why[${_k}]}"$'\n'
      fi
    done <<< "${_done}"
  elif [ -n "${_no}" ]; then
    for _k in "${!_to[@]}"; do
      _out+="! ${_key[${_k}]} ${_was[${_k}]} ${_why[${_k}]} (${_no})"$'\n'
    done
  fi
  printf '%s' "${_out}"
}
# The page check: nothing stops a PHP-FPM version from serving a site whose
# code cannot run on it (fpm.info, a multi-fpm.info line, or the fallback
# when the version asked for is not installed), and such a site then answers
# 500 on every page with nothing logged; nor a command-line PHP from running
# the tasks of a codebase that cannot run on it, which websh then refuses.
# The account's sites are judged as the account (it reads its own aliases,
# platforms and control files, every read bounded) whenever the inputs may
# have changed -- its site aliases, the FPM includes, its default version,
# the versions installed, its command-line choices, the files that decide
# each site -- and once a day. The sum kept is the one taken before the
# judge ran, so a change made while it ran is judged on the next pass; when
# the sites' roots were not the ones summed, there is no sum and the next
# pass judges again with them.
# A run cut off after two minutes is not repeated before a change or a day:
# a name the account planted must not hold up every pass of the box.
# Such a site is moved to the installed version nearest to the one serving
# it that can run its code, by a multi-fpm.info line, and such a codebase to
# the one nearest to its own folder's line, else to cli.info, by a
# cli-per-platform.info line
# (_ltd_fpm_move_fpm, _ltd_fpm_move_cli): the tenant's own files, so the
# move is in view and stays theirs to change, and websh, Composer and every
# Aegir task follow it as they follow a line the tenant wrote. The includes
# of a site moved are built in this pass; the operator gets a notice of each
# move, and the next pass judges again. Nothing is moved on a standby box,
# whose control files come from its primary, nor a site in single-FPM mode,
# where one pool serves every site of the account. A site left on a PHP its
# code cannot run is listed, with the version and the reason, in
# ~/static/control/.fpm-core.info for the account (websh shows a site's line
# in its drush output and task logs), and in a daily notice for the
# operator; the file goes when none is left. A codebase left so goes into a
# daily notice too. The check's own rows for a site or folder that is gone go
# first (_ltd_fpm_prune).
_ltd_fpm_core_check() {
  local IFS=$' \t\n'
  local _st="/var/backups/ltd/fpmcore" _sig _old _age _out _rc _d _n _ro _rn
  local _ft _ci _fl _mv="" _mc="" _ok="" _nok="" _dt="" _s _v _t _w _sub _pf=""
  local _mk _mvOwn=NO _mvHeld=NO
  mkdir -p "${_st}" && chmod 700 "${_st}"
  _d=$(_ltd_read_in "${_dscUsr}/log" fpm.txt | tr -cd '0-9')
  [[ "${_d}" =~ ^[5-9][0-9]$ ]] || _d=84
  _ft=$(_ltd_fpm_usable fpm)
  _ci=$(_ltd_fpm_usable cli)
  _sig=$(_ltd_fpm_sig "${_d}" "${_st}/${_USER}.roots" "${_ft}" "${_ci}")
  _old=$(head -c 64 "${_st}/${_USER}.sig" 2> /dev/null)
  _age=$(stat -c %Y "${_st}/${_USER}.sig" 2> /dev/null)
  if [ "${_sig}" = "${_old}" ] && [[ "${_age}" =~ ^[0-9]+$ ]] \
    && [ "$(( $(date +%s) - _age ))" -lt 86400 ]; then
    # a move that waited out the account's window is judged once after it
    if [ ! -e "${_st}/${_USER}.mvheld" ] || _ltd_rld_held nginx; then
      return 0
    fi
  fi
  # the box's state as the judge starts: its PHP versions, the account's
  # pools and sockets, the mode, and the judge and the moves themselves
  _mk="$(_ltd_fpm_sys_key 2> /dev/null) j:$(declare -f _ltd_fpm_head _ltd_fpm_why \
    _ltd_fpm_nearest _ltd_fpm_judge _ltd_fpm_judge_as _ltd_fpm_served _ltd_fpm_usable \
    _ltd_fpm_move_fpm 2> /dev/null | md5sum | cut -c1-12)"
  _out=$(_ltd_fpm_judge_as "${_d}" "${_ft}" "${_ci}")
  _rc="$?"
  if [ "${_rc}" -ge 124 ]; then
    echo "${_sig}" > "${_st}/${_USER}.sig"
    # a held move's run cut off after the window waits for a change or a day,
    # like any other; one cut off inside it is due on the first pass after it
    _ltd_rld_held nginx || rm -f "${_st}/${_USER}.mvheld"
    echo "ALRT: the page check of ${_USER} did not finish; ${_dscUsr}/static/control/.fpm-core.info is left as it was"
    _ltd_notice_daily "fpm-core-timeout-${_USER}" \
      "the page check of ${_USER} did not finish" \
      "it ran out of time or could not run as the account; it is judged again when its sites change, or in a day"
    return 0
  fi
  _ltd_fpm_plat_notes "$(printf '%s\n' "${_out}" | grep -E '^[%^] ' | head -n 500)" \
    > "${_st}/${_USER}.plat"
  _ro=$(head -n 1000 "${_st}/${_USER}.roots" 2> /dev/null)
  _rn=$(printf '%s\n' "${_out}" | sed -n 's/^# \(\/.*\)$/\1/p' | LC_ALL=C sort -u | head -n 1000)
  if [ "${_rn}" = "${_ro}" ]; then
    echo "${_sig}" > "${_st}/${_USER}.sig"
  else
    printf '%s\n' "${_rn}" > "${_st}/${_USER}.roots"
    rm -f "${_st}/${_USER}.sig"
  fi
  _fl=$(printf '%s\n' "${_out}" | grep -E '^[a-z0-9.-]+ [5-9]\.[0-9] .' | head -n 500)
  if [ ! -e "/root/.standby.cnf" ]; then
    _pf=$(_ltd_fpm_prune fpm)
    while read -r _s; do
      [ -n "${_s}" ] && echo "INFO: multi-fpm.info row of ${_USER} for ${_s}, a site that is gone, removed"
    done <<< "${_pf}"
    while read -r _s; do
      [ -n "${_s}" ] && echo "INFO: cli-per-platform.info line of ${_USER} for ${_s}, a folder that is gone, removed"
    done <<< "$(_ltd_fpm_prune cli)"
    # A move the box's state did not drive (its PHP versions, the account's
    # pools and sockets, the mode and the judge itself as when the check last
    # ran) comes from the account's own code: it counts as the account's
    # change in its nginx window, waiting inside it and opening it otherwise,
    # or a login switching its own core files would move a site, and reload
    # nginx, on every pass. A move the box's state drove is made at once.
    [ "$(_ltd_applied_get mvkey 2> /dev/null)" = "${_mk}" ] && _mvOwn=YES
    if [ "${_mvOwn}" = "YES" ] && grep -q '^> ' <<< "${_out}" && _ltd_rld_held nginx; then
      _mvHeld=YES
      _ltd_rld_note nginx "the page check's move of a site its own code changed"
    else
      _mv=$(_ltd_fpm_move_fpm "$(printf '%s\n' "${_out}" | grep -E '^> ' | head -n 500)" "${_fl}")
    fi
    _ltd_applied_put mvkey "${_mk}" 2> /dev/null
    _mc=$(_ltd_fpm_move_cli "$(printf '%s\n' "${_out}" | grep -E '^~ ' | head -n 200)")
  fi
  if [ -n "${_mv}" ]; then
    # the sites moved leave the list
    _fl=$(printf '%s\n' "${_fl}" | awk 'NR == FNR { if ($1 != "") m[$1] = 1; next } $1 != "" && !($1 in m)' \
      <(printf '%s\n' "${_mv}") -)
  fi
  # the includes, and the list of rows that wait, follow multi-fpm.info now
  # a move is the box's correction and is never held; a prune alone changes
  # no include (its site is gone) and is judged as the account's file
  if [ -n "${_mv}" ]; then
    _site_socket_inc_gen sys
    [ "${_mvOwn}" = "YES" ] && _ltdOwnNgx=YES
  elif [ -n "${_pf}" ]; then
    _site_socket_inc_gen
  fi
  # a held move is judged again on the first pass after the window, not on
  # every pass inside it (the judge runs as the account, up to two minutes)
  if [ "${_mvHeld}" = "YES" ]; then
    : > "${_st}/${_USER}.mvheld"
  else
    rm -f "${_st}/${_USER}.mvheld"
  fi
  _ok=$(printf '%s\n' "${_mc}" | grep -v -e '^! ' -e '^$')
  _nok=$(printf '%s\n' "${_mc}" | grep '^! ')
  if [ -n "${_mv}${_ok}" ]; then
    rm -f "${_st}/${_USER}.sig"
    while read -r _s _v _t _w; do
      [ -n "${_s}" ] || continue
      echo "INFO: site ${_s} of ${_USER} moved from PHP-FPM ${_v} to ${_t}: ${_w}"
      _dt+="site ${_s}: PHP-FPM ${_v} -> ${_t} (${_w}); "
    done <<< "${_mv}"
    while read -r _s _v _t _w; do
      [ -n "${_s}" ] || continue
      echo "INFO: platform ${_s} of ${_USER} moved from command-line PHP ${_v} to ${_t}: ${_w}"
      _dt+="platform ${_s}: command-line PHP ${_v} -> ${_t} (${_w}); "
    done <<< "${_ok}"
    _n=$(printf '%s\n' "${_mv}" "${_ok}" | grep -c .)
    _ltd_notice "fpm-moved-${_USER}-$(printf '%s\n' "${_mv}" "${_ok}" | md5sum | cut -c1-12)" \
      "${_n} site(s) or platform(s) of ${_USER} moved to a PHP their code can run" \
      "${_dt:0:2000}"
  fi
  if [ -n "${_fl}" ]; then
    _n=$(printf '%s\n' "${_fl}" | wc -l)
    if [ -e "/root/.standby.cnf" ]; then
      _sub="not moved on a standby box"
    elif [ -z "${_ft}" ]; then
      _sub="not moved: one PHP-FPM pool serves every site of the account"
    elif [ "${_mvHeld}" = "YES" ]; then
      _sub="not moved yet: a change of the account's own reloaded nginx under $(( _LTD_RELOAD_SECS / 60 )) minutes ago, and the first pass after that moves them"
    else
      _sub="not moved: no PHP installed with a pool of the account can run them, or the line moving them waits in .multi-fpm-skipped.info"
    fi
    echo "ALRT: ${_n} site(s) of ${_USER} are served by a PHP their code cannot run, see ${_dscUsr}/static/control/.fpm-core.info"
    _ltd_ctrl_put .fpm-core.info "${_fl}"
    _ltd_notice_daily "fpm-core-${_USER}" \
      "${_n} site(s) of ${_USER} are served by a PHP their code cannot run" \
      "$(printf '%s\n' "${_fl}" | head -n 5 | tr '\n' ';') ${_sub}"
  else
    _ltd_ctrl_rm .fpm-core.info
  fi
  if [ -n "${_nok}" ]; then
    _n=$(printf '%s\n' "${_nok}" | wc -l)
    _ltd_notice_daily "cli-core-${_USER}" \
      "${_n} platform(s) of ${_USER} run their tasks on a PHP their code cannot run" \
      "$(printf '%s\n' "${_nok}" | head -n 5 | sed 's/^! //' | tr '\n' ';')"
  fi
}
# Requests PHP-FPM cut at its time limit (request_terminate_timeout), one
# record a cut in /var/backups/ltd/fpmcut/<account>.<day>, root's, written by
# the php monitor. A script of the account cut _LTD_FPM_CUT_MIN times or more
# in the last 24 hours is listed in ~/static/control/.fpm-timeout.info, with
# the count, how long it ran (when PHP-FPM did not cut its own line short
# and the run time with it), the first and last cut and the last request
# as PHP-FPM logged it (its method and first path segment only), and in a
# daily notice for the operator; the file goes when none is left. No site
# is named: the master's line has none, and a guess could hand another
# tenant's name or request to the account; the script's path names the
# platform. A single cut can be a slow page on a busy minute; three in a day
# are the same work never finishing. Nothing is stopped or changed: the fix
# is the script's, or a long job run from the shell.
_LTD_FPM_CUT_MIN=3
_ltd_fpm_cut_notice() {
  local _st="/var/backups/ltd/fpmcut" _now _rows _txt _hdr _body _n
  local _c _sc _s _t1 _t2 _rq _d _ln
  local -a _fs=()
  _now=$(date +%s)
  _rows=""
  for _ln in "${_st}/${_USER}".*; do
    [ -f "${_ln}" ] && [ ! -L "${_ln}" ] && _fs+=("${_ln}")
  done
  if [ "${#_fs[@]}" -gt 0 ]; then
    _rows=$(LC_ALL=C awk -F'|' -v now="${_now}" -v min="${_LTD_FPM_CUT_MIN}" \
      -v acct="${_USER}" '
      # a request as the method and its path to the first segment
      function segr(q,   sp, p, i) {
        sp = index(q, " ")
        p = substr(q, sp + 1)
        i = index(substr(p, 2), "/")
        if (i > 0 && length(p) > i + 1) p = substr(p, 1, i + 1) "\342\200\246"
        return substr(q, 1, sp) p
      }
      # "-" for the seconds: PHP-FPM cut its own line short, run time and all
      NF == 5 && $1 ~ /^[0-9]+$/ && $1 > now - 86400 && $1 <= now + 300 \
        && $2 == acct && $3 ~ /^([0-9]+|-)$/ && index($5, " ") > 1 {
        k = $4
        q = segr($5)
        if (!(k in c)) { c[k] = 0; f[k] = $1; l[k] = $1; s[k] = ""; nk++; K[nk] = k }
        c[k]++
        if ($1 < f[k]) f[k] = $1
        if ($1 >= l[k]) { l[k] = $1; r[k] = q }
        if ($3 != "-" && (s[k] == "" || $3 + 0 < s[k] + 0)) s[k] = $3
        if (!((k SUBSEP q) in u)) { u[k SUBSEP q] = 1; d[k]++ }
      }
      END {
        for (i = 1; i <= nk; i++) {
          k = K[i]
          if (c[k] >= min) print c[k] "|" k "|" s[k] "|" f[k] "|" l[k] "|" r[k] "|" d[k]
        }
      }' "${_fs[@]}" 2> /dev/null | sort -t'|' -k1,1nr | head -n 50)
  fi
  if [ -z "${_rows}" ]; then
    if [ -e "${_dscUsr}/static/control/.fpm-timeout.info" ] \
      || [ -L "${_dscUsr}/static/control/.fpm-timeout.info" ]; then
      _ltd_ctrl_rm .fpm-timeout.info
    fi
    return 0
  fi
  _txt=""
  while IFS='|' read -r _c _sc _s _t1 _t2 _rq _d; do
    if [ -n "${_s}" ]; then
      _ln="${_sc}: cut ${_c} times after ${_s} s,"
    else
      _ln="${_sc}: cut ${_c} times at the time limit,"
    fi
    _ln+=" first $(date -d "@${_t1}" '+%F %H:%M'),"
    _ln+=" last $(date -d "@${_t2}" '+%F %H:%M %Z'); last request ${_rq}"
    [ "${_d}" -gt 1 ] 2> /dev/null && _ln+=" (of ${_d} different requests)"
    _txt+="${_ln}"$'\n'
  done <<< "${_rows}"
  _txt="${_txt%$'\n'}"
  _n=$(printf '%s\n' "${_txt}" | wc -l)
  _hdr="# Scripts PHP-FPM stopped at its time limit ${_LTD_FPM_CUT_MIN} or more times in the last"
  _hdr+=$'\n'"# 24 hours, with the last request as PHP-FPM logged it (its method and first"
  _hdr+=$'\n'"# path segment). No site is named: PHP-FPM logs none, and the script's path"
  _hdr+=$'\n'"# names the platform. A request stopped there never finishes: a cron.php cut"
  _hdr+=$'\n'"# at every run leaves its work undone each time. Find what the script waits"
  _hdr+=$'\n'"# on and fix it, or run the long job from the shell with Drush, where PHP has"
  _hdr+=$'\n'"# no time limit."
  _body="${_hdr}"$'\n'"${_txt}"
  if [ "$(_ltd_ctrl_read .fpm-timeout.info)" != "${_body}" ] \
    && _ltd_ctrl_put .fpm-timeout.info "${_body}"; then
    echo "ALRT: ${_n} script(s) of ${_USER} cut at the PHP-FPM time limit repeatedly, see ${_dscUsr}/static/control/.fpm-timeout.info"
  fi
  _ltd_notice_daily "fpm-timeout-${_USER}" \
    "${_n} script(s) of ${_USER} cut at the PHP-FPM time limit repeatedly" \
    "$(printf '%s\n' "${_txt}" | head -n 5 | tr '\n' ';')"
}
_manage_user() {
  _repair_staged_homes
  for _pthParentUsr in `find /data/disk/ -maxdepth 1 -mindepth 1 | sort`; do
    # a proxied or cancelled account is left alone below, but its pools
    # still run PHP (its panel stays local), so their deny list is checked
    if [ -e "${_pthParentUsr}/config/server_master/nginx/vhost.d" ] \
      && [ -e "${_pthParentUsr}/log/fpm.txt" ] \
      && { [ -e "${_pthParentUsr}/log/proxied.pid" ] \
        || [ -e "${_pthParentUsr}/log/CANCELLED" ]; }; then
      _USER="${_pthParentUsr##*/}"
      [[ "${_USER}" =~ ^[a-z0-9-]+$ ]] && _ltd_pool_deny_heal_skipped
      _USER=""
    fi
    # Decided once: the body below writes the account's own sections, and a
    # moved account's welcome sections are written only when it does not, so
    # no login can get two.
    _ltdBody=NO
    if [ -e "${_pthParentUsr}/config/server_master/nginx/vhost.d" ] \
      && [ -e "${_pthParentUsr}/log/fpm.txt" ] \
      && [ ! -e "${_pthParentUsr}/log/proxied.pid" ] \
      && [ ! -e "${_pthParentUsr}/log/CANCELLED" ]; then
      _ltdBody=YES
    elif [[ "${_pthParentUsr##*/}" =~ ^[a-z0-9-]+$ ]]; then
      _ltd_moved_stanzas "${_pthParentUsr##*/}"
    fi
    if [ "${_ltdBody}" = "YES" ]; then
      _MNT_STATIC_FILES=""
      _mntPoint=""
      _USER=""
      _USER=$(echo ${_pthParentUsr} | cut -d'/' -f4 | awk '{ print $1}' 2>&1)
      # The nightly's per-account pass holds this account's home unlocked for
      # minutes and relocks it at its end; a rebuild in flight here would meet
      # that relock half way (EPERM on every write). Leave the account to the
      # next pass while the marker names a live pass (a dead pid is a killed
      # pass and its marker goes) -- but its lshell stanzas are emitted from
      # the body skipped here, and the conf built this pass replaces the live
      # one on any difference, so carry them over from the live file as they
      # stand or its users would drop to [default] until the hold clears.
      if [ -e "/run/night-account-${_USER}.pid" ]; then
        if kill -0 "$(cat /run/night-account-${_USER}.pid 2>/dev/null)" 2>/dev/null; then
          echo "skipping ${_USER}: the nightly per-account pass holds it"
          echo >> ${_THIS_LTD_CONF}
          awk -v u="${_USER}" '/^\[/ { p = ($0 ~ "^\\[" u "\\.") } p' /etc/lshell.conf >> ${_THIS_LTD_CONF}
          continue
        fi
        rm -f /run/night-account-${_USER}.pid
      fi
      # Identity heal: an account whose marker records THIS box's group but
      # whose backend or shell identity fell back to the box-wide primary
      # group (a hand usermod, a restored passwd) makes _acct_group fail open
      # to 'users' and every root writer re-flatten the tree while the marker
      # still reads converted. Move it back, 'users' listed first, as for the
      # sub-users below.
      # Converted = the group exists and the marker records it, or the backend
      # or shell identity already carries it as primary (a born-converted
      # account has no marker until its first upgrade).
      _igMark="${_pthParentUsr}/log/instance-group.txt"
      _igGid=$(getent group "${_USER}" 2>/dev/null | cut -d: -f3)
      _igConv=NO
      # A revert instgrp could not finish (an identity in use when its
      # primary group had to move back) names the identities in this record;
      # finish it here, one idle pass at a time, and never read such an
      # account as converted meanwhile -- the heal below would otherwise move
      # its other identities back ONTO the group the operator is reverting.
      _igPend="/var/log/boa/instgrp.revert-pending.${_USER}"
      if [ -s "${_igPend}" ]; then
        _igLeft=""
        for _igU in $(cat "${_igPend}" 2>/dev/null); do
          case "${_igU}" in "${_USER}"|"${_USER}".*) ;; *) continue ;; esac
          getent passwd "${_igU}" >/dev/null 2>&1 || continue
          if [ "$(id -gn ${_igU} 2>/dev/null)" = "users" ]; then
            _ig_defer_clear "${_igU}"
            continue
          fi
          getent group users | cut -d: -f4 | tr ',' '\n' | grep -qxF "${_igU}" || usermod -aG users ${_igU}
          _set_primary_group ${_igU} users
          _pgRc=$?
          if [ "${_pgRc}" = "2" ]; then
            _ig_defer_note "${_igU}" users "Identity ${_igU} has processes running; its move back to primary group users (a revert instgrp could not finish) waits for an idle pass"
            _igLeft="${_igLeft} ${_igU}"
          elif [ "$(id -gn ${_igU} 2>/dev/null)" = "users" ]; then
            _ig_defer_clear "${_igU}"
            gpasswd -d ${_igU} ${_USER} >/dev/null 2>&1
            echo "Identity ${_igU} moved back to primary group users; the revert of ${_USER} instgrp left unfinished is completed for it"
            echo "$(date '+%Y-%m-%d %H:%M:%S') ${_USER}: ${_igU} primary group -> users (revert finished by the limited-shell worker)" >> /var/log/boa/instgrp.log
          else
            echo "ALERT: ${_igU} could not be moved back to primary group users; left on $(id -gn ${_igU} 2>/dev/null), retried next pass"
            _igLeft="${_igLeft} ${_igU}"
          fi
        done
        if [ -z "${_igLeft}" ]; then
          rm -f "${_igPend}"
          echo "$(date '+%Y-%m-%d %H:%M:%S') ${_USER}: PENDING MOVE BACK COMPLETED by the limited-shell worker (a revert, or the rollback of a failed convert); instgrp revert ${_USER} removes the group, instgrp convert ${_USER} converts again" >> /var/log/boa/instgrp.log
          mkdir -p /var/log/boa 2>/dev/null
          echo "$(date) LTD instgrp: every identity of ${_USER} is back on users (a revert, or the rollback of a failed convert, found it in use); instgrp revert ${_USER} removes the group, instgrp convert ${_USER} converts again" \
            >> /var/log/boa/manage_ltd.incident.log
        fi
      elif [ -n "${_igGid}" ]; then
        # log/ is oN's: the record is read without following a link or
        # blocking on a FIFO (bounded), inside the real directory
        if _ltd_read_in "${_igMark%/*}" "${_igMark##*/}" | grep -q " gid=${_igGid}$"; then
          _igConv=YES
        elif [ "$(id -gn ${_USER} 2>/dev/null)" = "${_USER}" ] || [ "$(id -gn ${_USER}.ftp 2>/dev/null)" = "${_USER}" ]; then
          _igConv=YES
        fi
      fi
      if [ "${_igConv}" = "YES" ]; then
        for _igU in ${_USER} ${_USER}.ftp; do
          getent passwd "${_igU}" >/dev/null 2>&1 || continue
          if [ "$(id -gn ${_igU} 2>/dev/null)" = "${_USER}" ]; then
            # Already there (a move instgrp or an earlier pass finished): no
            # deferral is open for it any more.
            _ig_defer_clear "${_igU}"
            continue
          fi
          if ! getent group users | cut -d: -f4 | tr ',' '\n' | grep -qxF "${_igU}"; then
            usermod -aG users ${_igU}
          fi
          if getent group users | cut -d: -f4 | tr ',' '\n' | grep -qxF "${_igU}"; then
            _set_primary_group ${_igU} ${_USER}
            _pgRc=$?
            if [ "${_pgRc}" = "2" ]; then
              _ig_defer_note "${_igU}" "${_USER}" "Identity ${_igU} has processes running; its move back to primary group ${_USER} waits for an idle pass"
            elif [ "$(id -gn ${_igU} 2>/dev/null)" = "${_USER}" ] \
              && id -nG ${_igU} 2>/dev/null | tr ' ' '\n' | grep -qxF users; then
              # Listed as a member too: provision's membership test reads
              # the group database, where a primary group never shows.
              getent group ${_USER} | cut -d: -f4 | tr ',' '\n' | grep -qxF "${_igU}" || gpasswd -a ${_igU} ${_USER} >/dev/null 2>&1
              _ig_defer_clear "${_igU}"
              echo "Identity ${_igU} moved back to primary group ${_USER}"
            elif [ "$(id -gn ${_igU} 2>/dev/null)" = "${_USER}" ]; then
              if _set_primary_group ${_igU} users; then
                echo "ALERT: ${_igU} lost group users on the primary move, reverted to users"
              else
                echo "ALERT: ${_igU} lost group users on the primary move and could not be reverted yet; retried next pass"
              fi
            else
              echo "ALERT: ${_igU} could not be moved to primary group ${_USER}; left on $(id -gn ${_igU} 2>/dev/null)"
            fi
          fi
        done
      fi
      # Group owning this account's tree, re-derived every iteration so no
      # value carries over to the next account. Falls back to the box-wide
      # default on an account that has no private group.
      # While a revert is unfinished the account identity itself is usually
      # the one still on the account's group, which _acct_group would read as
      # converted: this pass then writes and moves with the box-wide group,
      # as the revert intends, instead of pushing the sub-users back onto it.
      if [ -s "${_igPend}" ]; then
        _usrGroup=users
      else
        _usrGroup=$(_acct_group "${_USER}")
      fi
      _ctlGroup=$(_ltd_ctl_group "${_USER}" "${_usrGroup}")
      # An account that holds its own web group, or is converted onto one an
      # identity outside it holds too (_web_group_conv): its backend user
      # (provision's membership test reads the group database), its SFTP user
      # and every pool user are listed in it, healed every pass.
      _T_WGS=$(_web_group_state "${_USER}")
      if [ "${_T_WGS##* }" = "wg-${_USER}" ] \
        && { [ "${_T_WGS%% *}" = "held" ] || [ -n "$(_web_group_conv "${_USER}" "${_T_WGS}")" ]; }; then
        for _igU in ${_USER} ${_USER}.ftp $(getent passwd | cut -d: -f1 \
          | grep -E "^${_USER}(\.[0-9]+)?\.web$"); do
          getent passwd "${_igU}" > /dev/null 2>&1 || continue
          _ltd_wg_grant "${_igU}" "${_T_WGS##* }" \
            || echo "ALERT: ${_igU} could not be listed in ${_T_WGS##* }"
        done
      fi
      _ltd_wg_witness "${_USER}"
      echo "_USER is == ${_USER} == at _manage_user"
      if getent group allow-snail >/dev/null 2>&1 && \
        ! id -nG "${_USER}" 2>/dev/null | tr ' ' '\n' | grep -qxF "allow-snail"; then
        usermod -aG allow-snail "${_USER}"
      fi
      _WEB="${_USER}.web"
      _dscUsr="/data/disk/${_USER}"
      _ltd_plan_stamp "${_dscUsr}"
      _octInc="${_dscUsr}/config/includes"
      _octTpl="${_dscUsr}/.drush/sys/provision/http/Provision/Config/Nginx"
      if [ -e "${_dscUsr}/log/imported.pid" ] \
        && [ -e "${_dscUsr}/log/post-merge-fix.pid" ]; then
        # src/ and log/ are oN's: each marker is read and removed inside the
        # real log/ and written fresh inside the real src/
        for _mvPid in imported exported hmpathfix post-merge-fix; do
          _ltd_in_real_dir "${_dscUsr}/src" _ltd_log_marker_to_src "${_mvPid}.pid"
        done
      fi
      # Composer project leftovers at the account root, and a vendor/ directly
      # in ~/static, can break Aegir backend tasks and the D8+ sites below
      # them: removed unless rector.php marks a Rector workspace. Composer's
      # own home and cache stay: Aegir tasks and builds run Composer as this
      # user, and a pass that removed them under a running Composer failed its
      # install.
      if [ ! -e "${_dscUsr}/rector.php" ]; then
        rm -f ${_dscUsr}/*.php* &> /dev/null
        rm -f ${_dscUsr}/composer.lock &> /dev/null
        rm -f ${_dscUsr}/composer.json &> /dev/null
        rm -f -r ${_dscUsr}/vendor &> /dev/null
        # oN can swap static/ itself: vendor/ goes only from the real one
        _ltd_in_real_dir "${_dscUsr}/static" rm -f -r -- ./vendor &> /dev/null
      fi
      # every root write under /data/disk/<oN> refuses a path with a link on
      # it (BOA makes none at these names): say so once a day, not silently
      for _pinChk in static log config tools clients src; do
        if [ -L "${_dscUsr}/${_pinChk}" ] \
          && [ -z "$(find "/var/log/boa/manage-ltd-pinlink-${_USER}-${_pinChk}.alerted" -mmin -1440 2> /dev/null)" ]; then
          _ltd_notice "pinlink-${_USER}-${_pinChk}" \
            "${_dscUsr}/${_pinChk} is a link: the ltd worker writes nothing there" \
            "BOA makes no link at this name; put the real directory back"
        fi
      done
      _ltd_in_real_dir "${_dscUsr}/.drush" _ltd_drush_alias_modes &> /dev/null
      _ltd_in_real_dir "${_dscUsr}/.drush/sites" _ltd_drush_yml_modes &> /dev/null
      # config/ is oN's: the tree is walked from inside the real directory
      # and every mode goes through a handle that never follows a link (a
      # link at passwords.d/<x> would have made its target world-readable).
      # nginx (www-data) opens the basic auth password files on every
      # request, so the path to them and the files themselves get their
      # final modes in one step, never 0700/0600 first.
      _ltd_in_real_dir "${_dscUsr}/config/server_master" \
        find . -type d ! -path . ! -path ./nginx ! -path ./nginx/passwords.d \
        -execdir perl -e "${_LTD_FCHMOD_PL}" d 0700 {} + &> /dev/null
      _ltd_in_real_dir "${_dscUsr}/config/server_master" \
        find . -type f ! \( -path './nginx/passwords.d/*' ! -path './nginx/passwords.d/*/*' \) \
        -execdir perl -e "${_LTD_FCHMOD_PL}" f 0600 {} + &> /dev/null
      _ltd_in_real_dir "${_dscUsr}/config" \
        perl -e "${_LTD_FCHMOD_PL}" d +0555 . &> /dev/null
      _ltd_in_real_dir "${_dscUsr}/config/server_master" \
        perl -e "${_LTD_FCHMOD_PL}" d 0755 . ./nginx &> /dev/null
      _ltd_in_real_dir "${_dscUsr}/config/server_master/nginx" \
        _ltd_basic_auth_dir_here "${_USER}"
      _ltd_in_real_dir "${_dscUsr}/config/server_master/nginx/passwords.d" \
        _ltd_basic_auth_modes_here "${_USER}"
      # .tmp is oN's to swap too: a link there always takes this block, which
      # strips it (a stamp read through the link could skip it), and every
      # remove, mode and stamp happens inside the real directory
      # Only root's own stamp counts: a fresh .tmp is group-writable.
      if [ -L "${_dscUsr}/.tmp" ] \
        || [ "$(stat -c %u -- "${_dscUsr}/.tmp/.ctrl.${_tRee}.${_xSrl}.pid" 2> /dev/null)" != "0" ]; then
        _ltd_in_real_dir "${_dscUsr}/.drush" _ltd_drush_cache_drop "${_USER}"
        _desymlink_planted "${_dscUsr}/.tmp"
        mkdir -p ${_dscUsr}/.tmp
        if _ltd_in_real_dir "${_dscUsr}/.tmp" \
          _ltd_own_dir_here "${_USER}:${_usrGroup}" 02755 YES; then
          _ltd_in_real_dir "${_dscUsr}/.tmp" \
            _ltd_stamp_put ".ctrl.${_tRee}.${_xSrl}.pid" "OK"
        else
          echo "ALERT: ${_dscUsr}/.tmp is not ${_USER}'s own directory; left as it was"
        fi
      fi
      _prune_psr_log_stash "${_dscUsr}"
      # On an account still on the box-wide group ~/static is group `users`,
      # which every co-tenant's .ftp login is in: it gets the sticky bit and
      # control/ loses any write but the account's own (_ltd_ctrl_shut),
      # before anything below reads it. Strip a plant unconditionally:
      # gating this on a stamp INSIDE the link lets a target that already
      # carries a matching stamp skip the guard for the whole pass. oN can
      # swap static/ itself, so the strip and the mkdir act only inside the
      # real static/.
      _ltd_ctrl_gate_guard "${_USER}"
      _ltd_ctrl_shut "${_USER}"
      _ltd_in_real_dir "${_dscUsr}/static" _desymlink_planted ./control
      if [ ! -e "${_dscUsr}/static/control/.ctrl.${_tRee}.${_xSrl}.pid" ] \
        && [ -e "/home/${_USER}.ftp/clients" ]; then
        _ltd_in_real_dir "${_dscUsr}/static" mkdir -p ./control
        _ltd_in_real_dir "${_dscUsr}/static/control" _ltd_ctrl_init
        # the hand-over gives the tree the control group: closed again
        _ltd_ctrl_shut "${_USER}"
      fi
      # Nothing below acts on a control/ that is not the account's own
      # (_acct_ctrl_own): the account's PHP, pools, per-site and per-platform
      # pins, New Relic and its logins' tools stay as they are, never set as
      # if its files were gone.
      _ltdCtrlOwn=YES
      if ! _ltdCtrlWhy=$(_acct_ctrl_own "${_USER}"); then
        _ltdCtrlOwn=NO
        echo "ALERT: ${_dscUsr}/static/control is not ${_USER}'s own (${_ltdCtrlWhy}); its control files are not read this pass"
      fi
      if [ "${_ltdCtrlOwn}" = "YES" ] \
        && [ -e "${_dscUsr}/static/control/ssl-live-mode.info" ]; then
        if [ -e "${_dscUsr}/tools/le/.ctrl/ssl-demo-mode.pid" ]; then
          # tools/ is oN's: removed only inside the real directory
          _ltd_rm_in "${_dscUsr}/tools/le/.ctrl" ssl-demo-mode.pid
        fi
      fi

      # Blank the cnf-supplied values before the conditional source below:
      # when an account has no cnf (a half-finished migration is exactly that
      # state), the previous loop iteration's values would otherwise leak in
      # and this account's pools would be sized and switched from a foreign
      # account's config. The sibling night/10-account.sh blanks its trio for
      # the same reason.
      _PHP_FPM_VERSION=""
      _PHP_CLI_VERSION=""
      _PHP_FPM_WORKERS=""
      _PHP_FPM_TIMEOUT=""
      _PHP_FPM_MAX_CHILDREN_FORCE=""
      _PHP_FPM_MEMORY_LIMIT_FORCE=""
      _PHP_FPM_RAM_PCT=""
      _PHP_FPM_CPU_FACTOR=""
      _RESERVED_RAM=""
      _CLIENT_EMAIL=""
      _CLIENT_OPTION=""
      _CLIENT_SUBSCR=""
      _CLIENT_CORES=""
      _STRONG_PASSWORDS=""
      _PHP_FPM_USS_MB=""
      _CHILD_MAX_FPM=""
      _LTD_PLATFORM_CLIENTS=""
      if [ ! -e "/root/.${_USER}.octopus.cnf" ]; then
        echo "ALRT: no /root/.${_USER}.octopus.cnf for /data/disk/${_USER}"
      fi
      # shellcheck disable=SC1091
      [ -e "/root/.${_USER}.octopus.cnf" ] && source /root/.${_USER}.octopus.cnf

      _THIS_HM_PLR=$(_ltd_read_in "${_dscUsr}/.drush" hostmaster.alias.drushrc.php \
        | grep "root'" \
        | cut -d: -f2 \
        | awk '{ print $3}' \
        | sed "s/[\,']//g" 2>&1)
      # oN owns its alias and could point it anywhere: only one of the
      # account's own hostmaster platforms is looked at
      if [[ "${_THIS_HM_PLR}" != "${_dscUsr}/aegir/distro/"* ]] \
        || [[ ! "${_THIS_HM_PLR#"${_dscUsr}/aegir/distro/"}" =~ ^[0-9]+$ ]]; then
        _THIS_HM_PLR=""
      fi
      if [ -e "${_THIS_HM_PLR}/modules/path_alias_cache" ] \
        && [ -x "/opt/tools/drush/8/drush/drush.php" ]; then
        if [ -x "/opt/php56/bin/php" ] && [ "${_ltdCtrlOwn}" = "YES" ]; then
        _ltd_ctrl_put cli.info 5.6
        fi
      fi
      # before the panel's pool and dispatcher move to this pass's PHP
      _ltd_hm_core_heal "${_THIS_HM_PLR}"
      _nrCheck=
      _ltdNgxReloaded=
      # per account: what the pass decided and applied for the previous
      # account never carries over
      _PHP_SV=
      _ltdVrnHeld=NO
      _ltdNrHeld=NO
      _ltdOwnNgx=
      _ltdOwnFpm=
      _ltd_fpm_multi_mode
      _ltdNrSet=
      _ltdNrOwn=
      _ltdNgxTestFail=
      _ltdNgxRead=
      [ "${_ltdCtrlOwn}" = "YES" ] && _ltd_nr_decide
      _ltd_cron_route_heal
      _ltdNgxFpBefore="$(_ltd_ngx_fpm_fp)"
      [ "${_ltdCtrlOwn}" = "YES" ] && _switch_php
      # the new panel, whose pool runs as the user of the control panel's own;
      # nothing of it is read from static/control
      _ltd_panel_ui
      if [ "${_ltdCtrlOwn}" = "YES" ] && [ -z ${_nrCheck} ]; then
        if [ -z ${_PHP_SV} ]; then
          _PHP_SV=${_PHP_FPM_VERSION//[^0-9]/}
          if [ -z "${_PHP_SV}" ]; then
            _PHP_SV=84
          fi
        fi
        # the pools' own mode test: without tools/le the account runs its
        # single pool, multi-fpm.info or not
        if [ "${_ltdFpmMulti:-}" = "YES" ] || { [ -z "${_ltdFpmMulti:-}" ] \
          && [ -f "${_dscUsr}/static/control/multi-fpm.info" ] && [ -d "${_dscUsr}/tools/le" ]; }; then
          _PHP_M_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
          for m in ${_PHP_M_V}; do
            if [ -x "/opt/php${m}/bin/php" ] \
              && [ -e "/opt/php${m}/etc/pool.d/${_USER}.${m}.conf" ]; then
              _switch_newrelic ${m} ${_USER}.${m} 1
            fi
          done
        else
          if [ -x "/opt/php${_PHP_SV}/bin/php" ] \
            && [ -e "/opt/php${_PHP_SV}/etc/pool.d/${_USER}.conf" ]; then
            _switch_newrelic ${_PHP_SV} ${_USER} 1
          fi
        fi
        # the key in force now, unless a change of it waits
        [ "${_ltdNrHeld}" = "YES" ] || _ltd_applied_put nr "${_ltdNrUse}"
      fi
      if [ "${_ltdCtrlOwn}" = "YES" ]; then
        _site_socket_inc_gen
        _ltd_fpm_plat_gen
        # one reload for this pass's include changes, before the page check
        _ltd_ngx_pass_reload
        _ltd_fpm_core_check
        _ltd_fpm_plat_skip_put
        _ltd_fpm_cut_notice
      fi
      # what the login made in control/ during this pass, and anything the
      # hand-overs above left writable by others or by a group that is not
      # the account's own, is closed again
      _ltd_ctrl_shut "${_USER}"
      _ltd_ngx_pass_reload
      # what nginx has now, for websh's check before a move
      [ "${_ltdCtrlOwn}" = "YES" ] && _ltd_fpm_record
      # the window of each kind starts with a change of the account's own
      [ "${_ltdOwnNgx}" = "YES" ] && _ltd_rld_stamp nginx
      [ "${_ltdOwnFpm}" = "YES" ] && _ltd_rld_stamp fpm
      if [ -e "${_pthParentUsr}/clients" ] && [ ! -z ${_USER} ]; then
        echo Managing Users for ${_pthParentUsr} Instance
        # clients/ is oN's: a client name there can be a link to anywhere,
        # so the removals run inside the real directories only; what stays
        # because another user owns it is said once per pass, each entry once
        _ltdLeft=$(_ltd_in_real_dir "${_pthParentUsr}/clients" _ltd_clients_sweep 2> /dev/null)
        _ltdLeft=$(printf '%s\n' "${_ltdLeft}" | grep -E '^[0-9]+:[0-9]+$' | sort -u | grep -c .)
        if [ "${_ltdLeft}" -gt 0 ]; then
          echo "NOTE: ${_USER}: the clients sweep left ${_ltdLeft} entries owned by another user in place below ${_pthParentUsr}/clients"
        fi
        # dangling links go by a walk from inside the real directory (symlinks
        # -r rebuilds absolute paths as it walks, so a name swapped
        # meanwhile would redirect it)
        _ltd_in_real_dir "${_pthParentUsr}/clients" find . -xtype l -delete &> /dev/null
        if [ -d "/home/${_USER}.ftp" ]; then
          _disable_chattr ${_USER}.ftp
          _ltd_in_real_dir "/home/${_USER}.ftp" find . -xtype l -delete &> /dev/null
          # Attached files mount = the SINGLE real mountpoint under /mnt (naming-agnostic).
          # Fail-closed: empty when NONE or when MORE THAN ONE is mounted -- multi-mount
          # is unsupported fleet-wide and cannot be disambiguated, so refuse to guess.
          _mntPoint=$(_pd=$(stat -c '%d' /mnt 2>/dev/null); _n=0; _hit=; for _m in /mnt/*; do
            [ -d "${_m}" ] || continue
            if mountpoint -q "${_m}" 2>/dev/null \
              || { [ -n "${_pd}" ] && [ "$(stat -c '%d' "${_m}" 2>/dev/null)" != "${_pd}" ]; }; then
              _hit="${_m}"; _n=$((_n + 1))
            fi
          done; [ "${_n}" -eq 1 ] && printf '%s' "${_hit}"; :) &&
          _MNT_STATIC_FILES="${_mntPoint}/files/${_USER}/static/files"
          [ -n "${_mntPoint}" ] && echo "_mntPoint is == ${_mntPoint} == at _manage_user"
          [ -n "${_mntPoint}" ] && echo "_MNT_STATIC_FILES is == ${_MNT_STATIC_FILES} == at _manage_user"
          echo >> ${_THIS_LTD_CONF}
          echo "[${_USER}.ftp]" >> ${_THIS_LTD_CONF}
          [ -n "${_mntPoint}" ] && echo "path : ['/opt/user/gems/${_USER}.ftp', \
                        '/opt/user/npm/${_USER}.ftp', \
                        '${_MNT_STATIC_FILES}', \
                        '${_dscUsr}/distro', \
                        '${_dscUsr}/static', \
                        '${_dscUsr}/backups', \
                        '${_dscUsr}/clients']" \
                        | fmt -su -w 2500 >> ${_THIS_LTD_CONF}
          [ -z "${_mntPoint}" ] && echo "path : ['/opt/user/gems/${_USER}.ftp', \
                        '/opt/user/npm/${_USER}.ftp', \
                        '${_dscUsr}/distro', \
                        '${_dscUsr}/static', \
                        '${_dscUsr}/backups', \
                        '${_dscUsr}/clients']" \
                        | fmt -su -w 2500 >> ${_THIS_LTD_CONF}
          _ltd_env_path_line "${_USER}.ftp" YES >> ${_THIS_LTD_CONF}
          _manage_site_drush_alias_mirror
          _manage_sec
          _manage_sec_platform
          if [ -d "/home/${_USER}.ftp/users" ]; then
            # the main login owns users/ and every name in it: the owner and
            # the modes are set inside the real directory, each store through
            # a handle that never follows a link put at its name, and a hard
            # link the main login put there is never handed over or chmoded
            # and only what root or the account's identities own: another
            # account's entry the login renamed in keeps its owner and mode,
            # with everything below it, and is counted
            _ltdKeyOwn=$(_acct_walk_uids "${_USER}") || _ltdKeyOwn=0
            _ltd_in_real_dir "/home/${_USER}.ftp/users" \
              _ltd_users_store_here "${_ltdKeyOwn}" "${_USER}.ftp:${_usrGroup}"
          fi
          if [ -d "/home/${_USER}.ftp/.ssh" ]; then
            # an authorized_keys uploaded over SFTP (umask 0002) or written in
            # a shell session arrives group-writable, and sshd's StrictModes
            # then refuses every key in it: the key files stay owner-only, set
            # through handles inside the real directory, like the private keys
            _ltdKeyOwn=$(_acct_walk_uids "${_USER}") || _ltdKeyOwn=0
            _ltd_in_real_dir "/home/${_USER}.ftp/.ssh" \
              _ltd_chmod_own_here "${_ltdKeyOwn}" 600 ./authorized_keys ./authorized_keys2
          fi
          if [ ! -L "/home/${_USER}.ftp/static" ]; then
            rm -f /home/${_USER}.ftp/{backups,clients,static}
            ln -sfn ${_dscUsr}/backups /home/${_USER}.ftp/backups
            ln -sfn ${_dscUsr}/clients /home/${_USER}.ftp/clients
            ln -sfn ${_dscUsr}/static  /home/${_USER}.ftp/static
          fi
          if [ ! -e "/home/${_USER}.ftp/.tmp/.ctrl.${_tRee}.${_xSrl}.pid" ]; then
            # the main login's home is never immutable: inside ~/.drush and
            # ~/.tmp root works only in the real directories, and removes
            # only what root or the account's own users own
            # (_ACCT_RM_OWN_PL): what another user put there stays
            _ltdOwn=$(_acct_walk_uids "${_USER}") || _ltdOwn="0"
            _ltdLeft=$(_ltd_in_real_dir "/home/${_USER}.ftp/.drush" \
              perl -e "${_ACCT_RM_OWN_PL}" -- r "${_ltdOwn}" - ./cache 2> /dev/null)
            if [ -L "/home/${_USER}.ftp/.tmp" ]; then
              rm -f "/home/${_USER}.ftp/.tmp"
            elif [ -d "/home/${_USER}.ftp/.tmp" ]; then
              _ltdLeft="${_ltdLeft}"$'\n'"$(_ltd_in_real_dir "/home/${_USER}.ftp/.tmp" \
                _ltd_rm_own_all_here "${_ltdOwn}")"
            elif [ -e "/home/${_USER}.ftp/.tmp" ]; then
              _ltdLeft="${_ltdLeft}"$'\n'"$(_ltd_in_real_dir "/home/${_USER}.ftp" \
                perl -e "${_ACCT_RM_OWN_PL}" -- h "${_ltdOwn}" - ./.tmp 2> /dev/null)"
            fi
            _ltdLeft=$(printf '%s\n' "${_ltdLeft}" | grep -E '^[0-9]+:[0-9]+$' | sort -u | grep -c .)
            if [ "${_ltdLeft}" -gt 0 ]; then
              echo "NOTE: ${_USER}: the main login's ~/.drush/cache and ~/.tmp clean-up left ${_ltdLeft} entries owned by another user in place"
            fi
            mkdir -p /home/${_USER}.ftp/.tmp
            # handed over and given its mode only when it is the main login's
            # own or the empty one just made: a root-owned directory of the
            # home renamed onto the name is left alone
            if _ltd_in_real_dir "/home/${_USER}.ftp/.tmp" \
              _ltd_own_dir_here "${_USER}.ftp:${_usrGroup}" 700 NO &> /dev/null; then
              _ltd_in_real_dir "/home/${_USER}.ftp/.tmp" \
                _ltd_stamp_put ".ctrl.${_tRee}.${_xSrl}.pid" "OK"
            else
              echo "ALERT: /home/${_USER}.ftp/.tmp is not ${_USER}.ftp's own directory; left as it was"
            fi
          fi
          _enable_chattr ${_USER}.ftp
          echo Done for ${_pthParentUsr}
        else
          echo Directory /home/${_USER}.ftp not available
        fi
        echo
      else
        echo Directory ${_pthParentUsr}/clients not available
      fi
      echo
      _ltd_d9_files_here "${_USER}"
    fi
  done
}

#
# The new panel of account $1 made and asked for an answer, and nothing else:
# "manage_ltd_users.sh panel-ui <account>", which the account's own Octopus
# pass runs at its end, so that its mail says what is there
# (_satellite_panel_ui_now). This worker otherwise keeps still while an Octopus
# run lasts: a whole pass would rewrite the files, the pools, the logins'
# settings and /bin/sh of every account under a pass that builds one of them.
# None of that is touched here: the control panel's own pool gets the key of
# the panel's interface, the new panel its pool and its addresses, by the same
# functions as on every pass, while the pass that asked waits. The worker's
# own lock is held meanwhile, as everybody who waits for this worker looks at
# it; with a live worker, or instgrp at work, it gives up after two minutes.
# The last line printed is the answer.
_ltd_panel_ui_one() {
  local _n=0 _dom _rc=1
  _USER="${1}"
  _dscUsr="/data/disk/${_USER}"
  [[ "${_USER}" =~ ^[a-z0-9-]+$ ]] && [ ! -e "/root/.standby.cnf" ] \
    && [ -s "/etc/boa/control/panel-ui.${_USER}.txt" ] \
    && [ -e "${_dscUsr}/config/server_master/nginx/vhost.d" ] \
    && [ -e "${_dscUsr}/log/fpm.txt" ] \
    && [ ! -e "${_dscUsr}/log/proxied.pid" ] \
    && [ ! -e "${_dscUsr}/log/CANCELLED" ] || return 1
  _dom=$(_ltd_read_in "${_dscUsr}/.drush" hostmaster.alias.drushrc.php 2> /dev/null \
    | grep "'uri'" | head -n 1 | cut -d"'" -f4 | tr -cd 'a-zA-Z0-9.-' | tr '[:upper:]' '[:lower:]')
  [[ "${_dom}" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || return 1
  # it answers as it is: nothing to make, and nothing is touched
  if [ -e "${_LTD_UI_REC}/${_USER}.conf" ] && [ ! -e "${_LTD_UI_STATE}/${_USER}.owed" ] \
    && _ltd_ui_alive "${_dom}"; then
    echo "panel-ui ${_USER}: answers"
    return 0
  fi
  while :; do
    if [ ! -s "/run/boa_run.pid" ] && ( flock -w 5 9 || exit 1
      # the lock of a worker that was killed, as _ltd_reap_stale_own_lock has it
      _h=$( { tr -cd '0-9' < /run/manage_ltd_users.pid; } 2> /dev/null )
      [ -n "${_h}" ] && ! kill -0 "${_h}" 2> /dev/null && rm -f /run/manage_ltd_users.pid
      set -C
      echo $$ > /run/manage_ltd_users.pid ) 9> /run/manage_ltd_users.reap 2> /dev/null; then
      break
    fi
    _n=$(( _n + 1 ))
    [ "${_n}" -lt 24 ] || { echo "panel-ui ${_USER}: this worker is busy"; return 1; }
    sleep 5
  done
  _count_cpu
  _ltd_hm_switches
  # the mode the account's pools are in, never a switch of it
  _ltdFpmMulti=NO
  case "$(_fpm_mode_rec "${_USER}")" in
    multi) _ltdFpmMulti=YES ;;
    single) ;;
    *) _fpm_multi_files "${_dscUsr}" "${_USER}" && _ltdFpmMulti=YES ;;
  esac
  _ltdNgxFpBefore="$(_ltd_ngx_fpm_fp)"
  _ltd_hm_pool
  # without a pool of the panel's own there is nothing to ask yet
  if compgen -G "/opt/php*/etc/pool.d/${_USER}.hm.conf" > /dev/null; then
    _ltd_panel_ui
    ! _ltd_ui_susp && _ltd_ui_alive "${_dom}" 8 && _rc=0
  fi
  [ "$(tr -cd '0-9' 2> /dev/null < /run/manage_ltd_users.pid)" = "$$" ] \
    && rm -f /run/manage_ltd_users.pid
  if [ "${_rc}" = "0" ]; then
    echo "panel-ui ${_USER}: answers"
  else
    echo "panel-ui ${_USER}: does not answer yet"
  fi
  return "${_rc}"
}

if [ "${1:-}" = "panel-ui" ]; then
  _ltd_panel_ui_one "${2:-}"
  exit "$?"
fi

###-------------SYSTEM-----------------###

if [ ! -e "/home/.ctrl.${_tRee}.${_xSrl}.pid" ]; then
  chattr -i /home
  chmod 0711 /home
  chown root:root /home
  rm -f /home/.ctrl.*
  while IFS=':' read -r _login _pass _uid _gid _uname _homedir _shell; do
    if [[ "${_homedir}" = **/home/** ]]; then
      if [ -d "${_homedir}" ]; then
        chattr -i ${_homedir}
        chown ${_uid}:${_gid} ${_homedir} &> /dev/null
        # ~/.ssh and ~/.tmp are the login's (web users' included) and it can
        # swap either name or leave a hard link in either tree: each is
        # unlocked from inside the real directory and handed over by a walk
        # that changes a directory or a single-link regular file through its
        # handle, never a hard link and never through a link, and only what
        # root, the login or its account's identities own: what the login
        # renamed in from another account's group-writable trees, or another
        # account's directory at either name, keeps its owner, and is counted
        _hOwn=$(_acct_walk_uids "${_login%%.*}") || _hOwn=0
        _hOwn="${_hOwn},${_uid}"
        _hLeft=""
        if [ -d "${_homedir}/.ssh" ]; then
          _ltd_in_real_dir "${_homedir}/.ssh" chattr -i .
          _hLeft=$(_ltd_in_real_dir "${_homedir}/.ssh" \
            _ltd_reown_own_here "${_hOwn}" "${_uid}:${_gid}" 2> /dev/null)
        fi
        if [ -d "${_homedir}/.tmp" ]; then
          _ltd_in_real_dir "${_homedir}/.tmp" chattr -i .
          _hLeft="${_hLeft}"$'\n'"$(_ltd_in_real_dir "${_homedir}/.tmp" \
            _ltd_reown_own_here "${_hOwn}" "${_uid}:${_gid}" 2> /dev/null)"
        fi
        _hLeft=$(printf '%s\n' "${_hLeft}" | grep -E '^[0-9]+:[0-9]+$' | sort -u | grep -c .)
        # this pass runs before the run's report is opened, once per
        # release: its line goes to the incident log under /var/log/boa,
        # which survives the nightly sweep of /var/backups/ltd and a
        # release's refresh of the worker
        if [ "${_hLeft}" -gt 0 ]; then
          mkdir -p /var/log/boa
          echo "$(date) NOTE: ${_login}: the release's ~/.ssh and ~/.tmp hand-over left ${_hLeft} entries owned by another user in place" \
            >> /var/log/boa/manage_ltd.incident.log
        fi
        if [ -d "${_homedir}/.drush" ]; then
          # a link at ~/.drush (a main login's home is never immutable) must
          # not aim chattr at <target>/usr: locked inside the real directory
          _ltd_in_real_dir "${_homedir}/.drush" _ltd_drush_lock_here
        fi
        if [[ ! "${_login}" =~ ".ftp"($) ]] \
          && [[ ! "${_login}" =~ ".web"($) ]]; then
          chattr +i ${_homedir}
        fi
      fi
    fi
  done < /etc/passwd
  touch /home/.ctrl.${_tRee}.${_xSrl}.pid
fi

if [ ! -L "/usr/bin/MySecureShell" ] && [ -x "/usr/bin/mysecureshell" ]; then
  mv -f /usr/bin/MySecureShell /var/backups/legacy-MySecureShell-bin
  ln -sfn /usr/bin/mysecureshell /usr/bin/MySecureShell
fi

_NOW=$(date +%y%m%d-%H%M%S)
_NOW=${_NOW//[^0-9-]/}
[ -d "/var/backups/ltd/conf" ] || mkdir -p /var/backups/ltd/{conf,log,old}
[ -d "/var/backups/ltd/log" ] || mkdir -p /var/backups/ltd/{conf,log,old}
[ -d "/var/backups/ltd/old" ] || mkdir -p /var/backups/ltd/{conf,log,old}
[ -d "/var/backups/zombie/deleted" ] || mkdir -p /var/backups/zombie/deleted
_THIS_LTD_CONF="/var/backups/ltd/conf/lshell.conf.${_NOW}"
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
# What to do about the unfinished aegir2boa import of the account $1 (one
# _a2b_import_unfinished holds for), by what its root state says was cut
# off: the one way out that state allows, or either. A revert cut off part
# way (revert-db.started) is ended by the revert alone: a re-run of the
# import would find its step markers and report a finished import on the
# panel the revert restored. A hold xmass carried here with a failover
# (failover-hold), with no dump transferred here, is ended by the route run
# again toward this box, once the site databases the replication brought
# from the cut-off import are dropped: the dumps and the pre-import
# snapshot stayed on the box the import ran on. An import cut off before its pre-import
# snapshot was complete (no dbimport.1.done) is ended by its re-run alone:
# there is nothing to revert to. Anything else by either. One sentence, its
# commands spelled out. One text wherever it is defined.
_a2b_import_advice() {
  local _b="/var/backups/a2b/${1}" _c="aegir2boa-stage2 import --account ${1}"
  if [ -e "${_b}/markers/revert-db.started" ]; then
    echo "A revert of it was cut off part way: finish the revert with ${_c} --revert-db-import (dry first, then with --live); a re-run of the import would report it finished on the panel the revert restored"
  elif [ -e "${_b}/failover-hold" ] && [ ! -e "${_b}/src/hostmaster.sql" ]; then
    echo "It came here with a failover from the box it ran on, where its dumps and pre-import snapshot stayed, so neither its re-run nor its revert can run here: run the route again toward this box, a fresh aegir2boa-stage2 export and transfer on its source; once that transfer has put its manifests here (${_b}/src/manifest/*.info), drop each database they name (A2BM_DBN) that already exists here, as the replication brought them from the cut-off import (boa-dbctl drop <database> --account ${1} where the account is switched to the database broker, DROP DATABASE as root otherwise: the import refuses a database that exists, and no reset reaches them), then ${_c} --route db-import here, dry first, then with --live"
  elif [ ! -e "${_b}/markers/dbimport.1.done" ]; then
    echo "It was cut off before its pre-import snapshot was complete, so there is nothing to revert to: finish it with ${_c} --route db-import (dry first, then with --live)"
  else
    echo "Finish it with ${_c} --route db-import, or undo it with ${_c} --revert-db-import (each dry first, then with --live)"
  fi
}
# The freeze route. A db-import killed in its freeze window (SIGKILL, a
# crash, a reboot) runs no EXIT trap and leaves aegir2boa's freeze marker,
# log/proxied.pid, which keeps the account out of every Octopus, nightly
# and limited-shell pass and its web group from converting. On a box armed
# for the web group that is no standby, the marker goes a day after this
# worker first sees it with no migration running. The half-imported panel
# stays switched off while aegir2boa's state shows the import unfinished
# (the Octopus pass skips the account, BOA.sh.txt keeps its dispatcher held
# and the nightly runs nothing on the panel) until the import is re-run or
# reverted, and while that state stands with none of it running the
# operator is told once a day, with the one way out that state allows
# (_a2b_import_advice). Any other marker (one the account made, a relay
# record, an earlier release's freeze, one put by hand) is left as it is
# and named once a day after its first day, with what to do about its
# kind; a relay record beside relay evidence is a live relay and is not
# named.
#
# ./proxied.pid in the current (real) log/, read through one handle that
# never follows a link or blocks on a FIFO, the handle proven to be the
# entry lstat saw: "a2b <dev>:<ino>:<mtime> <lines> <verb>" for aegir2boa's
# own freeze (root's single-link regular file reading A2B-IMPORT-FREEZE, a
# second line verb=<db-import|revert-db> pid=<n> pgid=<g> allowed; <verb>
# is the one it names, "-" for a one-line freeze), "relay" for a relay
# record (COMPLETE) that is root's single-link regular file, as xmass reads
# one (a COMPLETE the account could have written is a file), else the
# entry's kind: link, dir, special or file. Nothing when there is none.
# $1 = root's uid.
_LTD_FREEZE_CLASS_PL='use Fcntl;
my ($ru) = @ARGV;
my $n = "./proxied.pid";
my @l = lstat($n);
exit 0 unless @l;
if (-l _) { print "link\n"; exit 0 }
if (-d _) { print "dir\n"; exit 0 }
if (! -f _) { print "special\n"; exit 0 }
sysopen(my $h, $n, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or do { print "file\n"; exit 0 };
my @s = stat($h);
unless (@s && -f _ && $s[0] == $l[0] && $s[1] == $l[1]) { print "file\n"; exit 0 }
my $d = "";
sysread($h, $d, 4097);
close($h);
my @ln = split(/\n/, $d, -1);
pop @ln if @ln && $ln[-1] eq "";
if (@ln && $ln[0] eq "COMPLETE" && $s[4] == $ru && $s[3] == 1) { print "relay\n"; exit 0 }
if (length($d) <= 4096 && $s[4] == $ru && $s[3] == 1 && (@ln == 1 || @ln == 2)
  && $ln[0] eq "A2B-IMPORT-FREEZE"
  && (@ln == 1 || $ln[1] =~ /^verb=(db-import|revert-db) pid=[1-9][0-9]* pgid=[1-9][0-9]*$/)) {
  print "a2b $s[0]:$s[1]:$s[9] " . scalar(@ln) . " " . (@ln == 2 ? $1 : "-") . "\n";
  exit 0;
}
print "file\n";
exit 0'
# Unlink ./proxied.pid only while it is still the freeze classified: root's
# single-link regular file of that dev:ino:mtime. $1 = root's uid, $2 = the
# dev:ino:mtime.
_LTD_FREEZE_RM_PL='my ($ru, $id) = @ARGV;
my @l = lstat("./proxied.pid");
exit 1 unless @l && -f _ && $l[4] == $ru && $l[3] == 1 && "$l[0]:$l[1]:$l[9]" eq $id;
unlink("./proxied.pid") or exit 1;
exit 0'
# A relay record's other half in the current (real) log/: root's
# single-link migproxy.cnf of the source role, read without following a
# link or blocking on a FIFO. $1 = root's uid.
_LTD_FREEZE_REC_PL='use Fcntl;
my ($ru) = @ARGV;
sysopen(my $h, "./migproxy.cnf", O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or exit 1;
my @s = stat($h);
exit 1 unless @s && -f _ && $s[3] == 1 && $s[4] == $ru;
my $d = "";
sysread($h, $d, 1048576);
exit(($d =~ /^_MIG_ROLE=source$/m) ? 0 : 1)'
# A proxy vhost in the current (real) vhost.d, by the marks xoct's proxy
# templates carry: every regular file but a dot file (a saved original),
# read through one handle, 1 MiB at most each, never through a link.
_LTD_FREEZE_PROXY_PL='use Fcntl;
opendir(my $d, ".") or exit 2;
for my $n (readdir($d)) {
  next if $n =~ /^\./;
  my @l = lstat("./$n");
  next unless @l && -f _;
  sysopen(my $h, "./$n", O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  next unless @s && -f _ && $s[0] == $l[0] && $s[1] == $l[1];
  my $c = "";
  sysread($h, $c, 1048576);
  close($h);
  exit 0 if index($c, "Plain HTTP proxy (START)") >= 0 || index($c, "Secure HTTPS proxy") >= 0;
}
exit 1'
# The process table, read once a pass, of the processes whose real and
# effective uid are root's only (a tenant sets its own argv), 64 KiB of each
# file at most: "tool <name>" for each of aegir2boa-stage2, xoct, xcopy,
# xmass and xtrim a process runs (the name in any word of its argv, so
# bash -x or sh -c counts), "stage2 <account>" for each account a stage 2
# run names (--account and the next argv element, read whole and cut down
# as stage 2 cuts down its own --account), "held <account>" for each
# account a process holds a file or its working directory under $2
# (/var/backups/a2b: a dump load the killed import orphaned counts). $1 =
# the proc root.
_LTD_FREEZE_PS_PL='my ($p, $base) = @ARGV;
opendir(my $d, $p) or exit 2;
my (%t, %s, %a);
for my $n (readdir($d)) {
  next unless $n =~ /^[0-9]+$/ && $n != $$;
  my $st = "";
  if (open(my $sh, "<", "$p/$n/status")) {
    sysread($sh, $st, 65536);
    close($sh);
  }
  next unless $st =~ /^Uid:\s+0\s+0\s/m;
  if (open(my $h, "<", "$p/$n/cmdline")) {
    my $c = "";
    sysread($h, $c, 65536);
    close($h);
    my @w = grep { length } split(/[\0\s]+/, $c);
    my $s2 = 0;
    for my $w (@w) {
      (my $x = $w) =~ s{.*/}{};
      next unless $x =~ /^(aegir2boa-stage2|xoct|xcopy|xmass|xtrim)$/;
      $t{$x} = 1;
      $s2 = 1 if $x eq "aegir2boa-stage2";
    }
    my @e = split(/\0/, $c);
    for my $i (0 .. $#e - 1) {
      next unless $s2 && $e[$i] eq "--account";
      (my $z = $e[$i + 1]) =~ tr/a-z0-9//cd;
      $s{$z} = 1 if $z =~ /^[a-z]/;
    }
  }
  my @f = ("$p/$n/cwd");
  if (opendir(my $fd, "$p/$n/fd")) {
    push @f, map { "$p/$n/fd/$_" } grep { /^[0-9]+$/ } readdir($fd);
    closedir($fd);
  }
  for my $f (@f) {
    my $r = readlink($f);
    next unless defined $r && index($r, "$base/") == 0;
    $a{$1} = 1 if substr($r, length($base) + 1) =~ m{^([^/]+)};
  }
}
print "tool $_\n" for sort keys %t;
print "stage2 $_\n" for sort keys %s;
print "held $_\n" for sort keys %a;
exit 0'
# BOA's own copy of Drupal 7 from 7.79.1 to 7.92.1 (its VERSION reads 7.79 to
# 7.92) and of Pressflow 6 at 6.59.1 and 6.60.1 declare _drupal_error_handler()
# with a required fifth argument that PHP 8 no longer passes: on PHP 8 the first
# warning or deprecation (on 8.4, one while a Drupal 7 core loads its phar
# wrapper, on every request) throws an ArgumentCountError and the request
# dies before Drupal can log it. For these cores that line is all that stands
# between them and PHP 8. BOA's own platforms share their core from the store,
# /data/all/000/core, so every such core there gets that argument made
# optional ($context = NULL), as the later releases did, before any pool of
# this pass switches PHP: a box upgraded from an older release, a core a
# migration brought along, a site moved to PHP 8. Only that exact line
# changes, only in a store core whose directories and file are root's, none
# of them a link; one that is not wholly root's is left alone and reported. A
# core older than these (Drupal 7 below 7.79, Drupal 6 below 6.58) needs more
# than one line on PHP 8 and is not touched: the page check below names its
# sites. A core in an account's own platform is never touched either: websh
# refuses its drush lines on PHP 8 and says what to change. A store that is
# not wholly root's may hold any name, so the files are read only when they
# are regular and no link, never past the first megabyte, and time-bound.
_ltd_store_core_head() {
  timeout -k 2 10 dd if="${1}" iflag=nofollow,nonblock,fullblock bs="${2}" count=1 \
    status=none 2> /dev/null
}
_ltd_store_core_heal() {
  local _c _b _m _v _o _ok _why
  _o='function _drupal_error_handler($error_level, $message, $filename, $line, $context) {'
  for _c in /data/all/000/core/drupal-7.* /data/all/000/core/pressflow-6.*; do
    case "${_c##*/}" in
      drupal-7.*) _b="${_c}/includes/bootstrap.inc"; _m="${_b}" ;;
      *)
        _b="${_c}/includes/common.inc"; _m="${_c}/modules/system/system.module"
        [ -f "${_m}" ] && [ ! -L "${_m}" ] && [ ! -L "${_c}/modules" ] \
          && [ ! -L "${_c}/modules/system" ] || continue
        ;;
    esac
    [ -f "${_b}" ] && [ ! -L "${_b}" ] && [ ! -L "${_c}" ] && [ ! -L "${_c}/includes" ] || continue
    _ltd_store_core_head "${_b}" 1048576 | grep -qxF "${_o}" || continue
    _v=$(_ltd_store_core_head "${_m}" 16384 \
      | sed -n "s/^define('VERSION', '\([67]\.[0-9]*\)');.*/\1/p" | head -n 1)
    case "${_c##*/}" in
      drupal-7.*) [[ "${_v}" =~ ^7\.([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" -ge 79 ] && [ "${BASH_REMATCH[1]}" -le 92 ] || continue ;;
      *) [[ "${_v}" =~ ^6\.(58|59|60)$ ]] || continue ;;
    esac
    _ok=NO
    _why="is left alone: a directory on its path, or the file, is not root's"
    [ "$(stat -L -c %u "${_c%/*/*}" "${_c%/*}" "${_c}" "${_c}/includes" "${_b}" 2> /dev/null | sort -u)" = "0" ] && _ok=YES
    if [ "${_ok}" = "YES" ]; then
      sed -i 's/^function _drupal_error_handler(\$error_level, \$message, \$filename, \$line, \$context) {$/function _drupal_error_handler($error_level, $message, $filename, $line, $context = NULL) {/' "${_b}" &> /dev/null
      _ltd_store_core_head "${_b}" 1048576 | grep -qxF "${_o}" || {
        echo "INFO: shared core ${_c}: error handler made safe for PHP 8"
        continue
      }
      _why="cannot be rewritten (immutable or read-only?)"
    fi
    _ltd_notice_daily "store-core-heal-${_c##*/}" \
      "the shared core ${_c} keeps an error handler PHP 8 cannot call" \
      "its sites fail on PHP 8: ${_b} ${_why}"
  done
}
# The page check's inputs, as one sum: the account's site aliases, its FPM
# includes, its default version ($1), the versions its sites can be moved to
# ($3) and those installed ($4), its lasting command-line choices (what
# cli.info and cli-per-platform.info hold: the worker writes cli.info again
# on some accounts every pass, the same value; a link at either name, which
# websh follows, by its target's stat), the files that decide each
# site it judged last time ($2 = their roots, one a line), taken through a
# link as the judge reads them, so that a change to a site's code is seen on
# the next pass, and the check's own code (without its comments), so that a
# new worker judges every account again on its first pass instead of a day
# later.
_ltd_fpm_sig() {
  local _f _fs=()
  while IFS= read -r _f; do
    [[ "${_f}" == /* ]] || continue
    _fs+=("${_f}/includes/bootstrap.inc" "${_f}/includes/common.inc" \
      "${_f}/modules/system/system.module" "${_f}/core/lib/Drupal.php" \
      "${_f}/core/includes/bootstrap.inc" "${_f}/vendor/composer/platform_check.php" \
      "${_f%/*}/vendor/composer/platform_check.php")
  done < <(head -n 1000 "${2}" 2> /dev/null)
  {
    stat -c '%n %i %Y %s' -- "${_dscUsr}"/.drush/*.alias.drushrc.php 2> /dev/null
    for _f in cli.info cli-per-platform.info; do
      if [ -L "${_dscUsr}/static/control/${_f}" ]; then
        timeout -k 2 10 stat -L -c '%n %i %Y %s' -- "${_dscUsr}/static/control/${_f}" 2> /dev/null
      else
        _ltd_ctrl_read "${_f}" | head -c 65536 | md5sum
      fi
    done
    _ltd_ngx_fpm_fp
    echo "${1} ${3} ${4}"
    [ "${#_fs[@]}" -gt 0 ] && timeout -k 2 20 stat -L -c '%n %i %Y %s' -- "${_fs[@]}" 2> /dev/null
    declare -f _ltd_fpm_head _ltd_fpm_why _ltd_fpm_served _ltd_fpm_judge _ltd_fpm_judge_as \
      _ltd_fpm_nearest _ltd_fpm_cli_key _ltd_cpp_key_norm _ltd_cpp_key_path _ltd_fpm_usable \
      _ltd_fpm_prune _ltd_fpm_mrow _ltd_fpm_move_fpm _ltd_fpm_move_cli _ltd_fpm_plat_notes \
      _ltd_fpm_core_check
  } | md5sum | cut -d' ' -f1
}
# The process table of this pass, read once and within a minute: a read
# that fails or runs out of time counts as an import of every account
# running ("tool ?") for the reaper, the safe side there.
_ltd_freeze_ps() {
  [ -n "${_LTD_FREEZE_PS}" ] && return 0
  _LTD_FREEZE_PS=$(timeout -k 5 60 perl -e "${_LTD_FREEZE_PS_PL}" /proc /var/backups/a2b 2> /dev/null) \
    || _LTD_FREEZE_PS="tool ?"
  _LTD_FREEZE_PS="read"$'\n'"${_LTD_FREEZE_PS}"
}
# An import of the account $1 is seen running: a root stage 2 names it, or a
# root process holds a file of its state.
_ltd_freeze_seen() {
  _ltd_freeze_ps
  case $'\n'"${_LTD_FREEZE_PS}"$'\n' in
    *$'\n'"stage2 ${1}"$'\n'*|*$'\n'"held ${1}"$'\n'*) return 0 ;;
  esac
  return 1
}
# The process table of this pass could not be read.
_ltd_freeze_blind() {
  _ltd_freeze_ps
  case $'\n'"${_LTD_FREEZE_PS}"$'\n' in
    *$'\n'"tool ?"$'\n'*) return 0 ;;
  esac
  return 1
}
# For the reaper, an import of the account $1 runs: one is seen, or the
# process table could not be read.
_ltd_freeze_own() {
  _ltd_freeze_seen "${1}" || _ltd_freeze_blind
}
# A migration runs on this box: the migration park, or any root migration
# tool (an import of another account, an xmass autosync).
_ltd_freeze_any() {
  [ -e /run/boa_migration_park.pid ] && return 0
  _ltd_freeze_ps
  case $'\n'"${_LTD_FREEZE_PS}"$'\n' in
    *$'\n'"tool "*) return 0 ;;
  esac
  return 1
}
# The seconds since this worker first saw $2 at the account whose
# first-sighting stamp is $1 ("epoch what"), or "new" when the stamp names
# anything else and is written now.
_ltd_freeze_age() {
  local _se="" _sid=""
  if [ -f "${1}" ] && [ ! -L "${1}" ]; then
    read -r _se _sid _ < "${1}"
  fi
  if [ "${_sid}" != "${2}" ] || [[ ! "${_se}" =~ ^[0-9]+$ ]]; then
    printf '%s %s\n' "${_now}" "${2}" > "${1}"
    echo new
    return 0
  fi
  echo $(( _now - _se ))
}
# A one-line freeze is this release's (its state kept in root's
# /var/backups/a2b/<a>/markers) only when nothing of an earlier release's
# target state stands in the account's tree (log/a2b, src/a2b,
# undo/a2b-pre-import.sql: tested by name, never read). $1 = the account.
_ltd_freeze_a2b_here() {
  local _d="/data/disk/${1}" _o
  [ ! -L /var/backups/a2b ] && [ ! -L "/var/backups/a2b/${1}" ] \
    && [ -d "/var/backups/a2b/${1}/markers" ] && [ ! -L "/var/backups/a2b/${1}/markers" ] || return 1
  for _o in log/a2b src/a2b undo/a2b-pre-import.sql; do
    { [ -e "${_d}/${_o}" ] || [ -L "${_d}/${_o}" ]; } && return 1
  done
  return 0
}
# A marker kept at the account $1 that is no killed import's freeze of this
# release ($3: what it is) is named once a day, once this worker has seen
# it for over a day ($2: the age _ltd_freeze_age gave), with what to do
# about its kind. A relay record is named only with no relay evidence
# beside it (the route leaves a live relay alone).
_ltd_freeze_kept() {
  local _why _do="Remove it by hand once nothing migrates the account"
  [ "${2}" != "new" ] && [ "${2}" -gt 86400 ] || return 0
  case "${3}" in
    relay-a2b) _why="aegir2boa's freeze beside a relay record or a proxy vhost (the account looks served from another box)" ;;
    relay)
      _why="a relay record (COMPLETE) a migration left, with neither root's source-role record (log/migproxy.cnf) nor a proxy vhost beside it"
      _do="Check whether this box serves ${1}: after a promotion by hand, xmass post-mig run here clears what the demotion left, this record with it. Removing the record by hand re-arms migration and certificate renewal for ${1} on this box"
      ;;
    a2b-old)
      _why="the freeze of an aegir2boa import of an earlier release (its state in the account's tree: log/a2b, src/a2b or undo/), or one with no state of this release beside it"
      _do="Finish or revert that import by the earlier release's procedure before the marker goes: this release never reads the state kept in the account's tree, so nothing would hold its half-imported control panel once the marker is removed"
      ;;
    log) _why="in a log/ that is no real directory" ;;
    file) _why="no aegir2boa freeze (the account's own file, another release's or one put by hand)" ;;
    *) _why="a ${3}, not a file" ;;
  esac
  _ltd_notice_daily "freeze-kept-${1}" "freeze marker kept on ${1}" \
    "log/proxied.pid has stood for over a day since this worker first saw it and is ${_why}: BOA leaves it, and while it stands ${1} gets no Octopus, nightly or limited-shell pass and its web group does not convert. ${_do}"
}
# Relay evidence beside a freeze of the account $1: root's source-role
# record, or a proxy vhost (a vhost.d that is no real directory, or one not
# read in time, counts as one).
_ltd_freeze_relay() {
  local _d="/data/disk/${1}"
  _ltd_in_real_dir "${_d}/log" perl -e "${_LTD_FREEZE_REC_PL}" 0 2> /dev/null && return 0
  [ -e "${_d}/config/server_master/nginx/vhost.d" ] || return 1
  _ltd_in_real_dir "${_d}/config/server_master/nginx/vhost.d" true || return 0
  _ltd_in_real_dir "${_d}/config/server_master/nginx/vhost.d" \
    timeout 60 perl -e "${_LTD_FREEZE_PROXY_PL}" 2> /dev/null
  [ "$?" != "1" ]
}
# One pass of the route. First the lasting alarm, over aegir2boa's own
# state (root's, whatever the account's tree holds): an unfinished import of
# an account that stands is named once a day while none of it is seen
# running (a process table that could not be read raises it all the same,
# saying so). Then the freezes, over every account served from this box: a
# relay record beside relay evidence is a live relay, left with no stamp,
# so a record whose evidence goes (a promotion by hand) is aged from then.
# The age is this
# worker's own first sighting, /var/log/boa/manage-ltd-freeze.<a>.seen (the
# epoch and what it saw: the marker's dev:ino:mtime, "relay:" before it with
# relay evidence beside it, "other" for any other marker), never the
# marker's mtime: a new marker, or a change of what it is, starts it again,
# and so does a pass that finds an import of the account running; a pass
# that finds another migration or the park only skips its removal. A line
# per account it looks at goes to the pass log.
_ltd_freeze_route() {
  local _d _a _b _c _k _id _nl _vb _vt _seen _age _u _now _x
  [ -s /etc/boa/control/instgrp-web-arm.ready.txt ] || return 0
  [ -e /root/.standby.cnf ] && return 0
  [ -e /root/.standby.prep.cnf ] && return 0
  _now=$(date +%s)
  _LTD_FREEZE_PS=""
  for _b in /var/backups/a2b/*; do
    _a="${_b##*/}"
    case "${_a}" in
      ""|*[!a-z0-9-]*) continue ;;
    esac
    [ -d "/data/disk/${_a}" ] && [ ! -L "/data/disk/${_a}" ] || continue
    _a2b_import_unfinished "${_a}" || continue
    _ltd_freeze_seen "${_a}" && continue
    _x=""
    _ltd_freeze_blind \
      && _x=". This pass could not read the process table, so an import of ${_a} may still be running"
    _ltd_notice_daily "a2b-unfinished-${_a}" "aegir2boa import unfinished on ${_a}" \
      "aegir2boa's state in /var/backups/a2b/${_a} shows its db-import, or the revert of one, unfinished with none running: the account's control panel stays switched off (its task dispatcher held, no Octopus pass, no panel task run by the nightly) until the import is finished or undone. $(_a2b_import_advice "${_a}"). A freeze (log/proxied.pid) the killed run left is cleared by BOA a day after it is first seen; until then only a re-run of the same operation by this release takes it over${_x}"
  done
  for _d in /data/disk/*; do
    [ -d "${_d}" ] && [ ! -L "${_d}" ] || continue
    _a="${_d##*/}"
    case "${_a}" in
      ""|*[!a-z0-9-]*) continue ;;
    esac
    [ -e "${_d}/config/server_master/nginx/vhost.d" ] \
      && [ -e "${_d}/log/fpm.txt" ] || continue
    _seen="/var/log/boa/manage-ltd-freeze.${_a}.seen"
    _c=""
    if _ltd_in_real_dir "${_d}/log" true; then
      _c=$(_ltd_in_real_dir "${_d}/log" perl -e "${_LTD_FREEZE_CLASS_PL}" 0 2> /dev/null)
    elif [ -e "${_d}/log/proxied.pid" ] || [ -L "${_d}/log/proxied.pid" ]; then
      _c="log"
    fi
    if [ -z "${_c}" ]; then
      rm -f -- "${_seen}"
      continue
    fi
    read -r _k _id _nl _vb _ <<< "${_c}"
    if [ "${_k}" = "a2b" ] && [ "${_nl}" = "1" ] && ! _ltd_freeze_a2b_here "${_a}"; then
      _k="a2b-old"
    fi
    if [ "${_k}" = "relay" ] && _ltd_freeze_relay "${_a}"; then
      rm -f -- "${_seen}"
      echo "freeze route: ${_a} KEEP-RELAY relay"
      continue
    fi
    if [ "${_k}" != "a2b" ]; then
      _age=$(_ltd_freeze_age "${_seen}" other)
      if [ "${_k}" = "log" ]; then
        echo "freeze route: ${_a} KEEP-LOG log-not-real"
      else
        echo "freeze route: ${_a} KEEP-OTHER ${_k}"
      fi
      _ltd_freeze_kept "${_a}" "${_age}" "${_k}"
      continue
    fi
    if _ltd_freeze_own "${_a}"; then
      rm -f -- "${_seen}"
      echo "freeze route: ${_a} KEEP-LIVE a2b"
      continue
    fi
    if _ltd_freeze_relay "${_a}"; then
      _age=$(_ltd_freeze_age "${_seen}" "relay:${_id}")
      echo "freeze route: ${_a} KEEP-RELAY a2b"
      _ltd_freeze_kept "${_a}" "${_age}" relay-a2b
      continue
    fi
    _age=$(_ltd_freeze_age "${_seen}" "${_id}")
    if _ltd_freeze_any; then
      echo "freeze route: ${_a} KEEP-LIVE a2b"
      continue
    fi
    if [ "${_age}" = "new" ]; then
      echo "freeze route: ${_a} KEEP-YOUNG a2b (first seen now)"
      continue
    fi
    if [ "${_age}" -le 86400 ]; then
      echo "freeze route: ${_a} KEEP-YOUNG a2b (first seen $(( _age / 3600 )) h ago)"
      continue
    fi
    _u=NO
    _a2b_import_unfinished "${_a}" && _u=YES
    # the notice names the operation the removed marker recorded: once the
    # marker is gone, aegir2boa's state is what tells the two apart
    case "${_vb}" in
      db-import|revert-db) _vt="put by a killed ${_vb} run" ;;
      *) _vt="a one-line marker, its operation not recorded" ;;
    esac
    if _ltd_in_real_dir "${_d}/log" perl -e "${_LTD_FREEZE_RM_PL}" 0 "${_id}" 2> /dev/null; then
      rm -f -- "${_seen}"
      echo "freeze route: ${_a} REAP a2b"
      if [ "${_u}" = "YES" ]; then
        _ltd_notice "a2b-freeze-${_a}" "freeze of a killed aegir2boa import removed on ${_a}" \
          "log/proxied.pid (A2B-IMPORT-FREEZE, ${_vt}) stood for over a day since this worker first saw it, with no migration running and no relay record or proxy vhost beside it: ${_a} rejoins the nightly and limited-shell passes, while its control panel stays switched off (its task dispatcher held, no Octopus pass, no panel task run by the nightly) until the import is finished or undone. $(_a2b_import_advice "${_a}")"
      else
        _ltd_notice "a2b-freeze-${_a}" "freeze of a killed aegir2boa import removed on ${_a}" \
          "log/proxied.pid (A2B-IMPORT-FREEZE, ${_vt}) stood for over a day since this worker first saw it, with no migration running and no relay record or proxy vhost beside it, and aegir2boa's state shows no unfinished import: ${_a} rejoins every pass, nothing of it held"
      fi
    else
      echo "freeze route: ${_a} KEEP-RACE a2b"
    fi
  done
  return 0
}

# Only instgrp writes its pid into /run/boa_run.pid; the barracuda, octopus
# and boa wrappers create it empty and refuse to start while it exists. A
# pid-carrying lock whose process is gone (or is not root's) is therefore a
# killed instgrp's leftover (its EXIT trap never ran), and it would keep this
# worker, and with it the web-group witnesses, off until clear.sh's next
# tick. Removed only while it still names the pid read, so a lock taken
# meanwhile stays.
_ltd_reap_stale_run_lock() {
  local _held
  [ -s "/run/boa_run.pid" ] || return 0
  _held=$( { tr -cd '0-9' < /run/boa_run.pid; } 2> /dev/null )
  [ -n "${_held}" ] || return 0
  if kill -0 "${_held}" 2> /dev/null \
    && [ "$(awk '/^Uid:/ { print $2; exit }' "/proc/${_held}/status" 2> /dev/null)" = "0" ]; then
    return 0
  fi
  [ "$( { tr -cd '0-9' < /run/boa_run.pid; } 2> /dev/null )" = "${_held}" ] || return 0
  rm -f /run/boa_run.pid
  echo "$(date) reaped /run/boa_run.pid left by a killed run (pid ${_held})" >> /var/log/boa/manage_ltd.incident.log
}
_ltd_reap_stale_run_lock
# This worker's own lock names the pass that wrote it and goes at that pass's
# end. A pass killed outright (a migration's park, the OOM killer) leaves it,
# and every later run, the ones an import makes of the parked copy included,
# would wait for it until clear.sh's one-hour sweep. The same test as above,
# but read, judged and removed under a lock of its own, which a start holds
# too while it creates the file: otherwise two starts at once both read the
# dead pid, and the slower one removes the lock the faster one has taken
# since. A start that finds another at it goes on to the test below. An empty
# file names no pass and is left to that sweep.
_ltd_reap_stale_own_lock() {
  [ -s "/run/manage_ltd_users.pid" ] || return 0
  (
    flock -n 9 || exit 0
    _held=$( { tr -cd '0-9' < /run/manage_ltd_users.pid; } 2> /dev/null )
    [ -n "${_held}" ] || exit 0
    if kill -0 "${_held}" 2> /dev/null \
      && [ "$(awk '/^Uid:/ { print $2; exit }' "/proc/${_held}/status" 2> /dev/null)" = "0" ]; then
      exit 0
    fi
    # gone by itself since the read: that pass ended as it should
    [ -e "/run/manage_ltd_users.pid" ] || exit 0
    rm -f /run/manage_ltd_users.pid
    [ -d /var/log/boa ] \
      && echo "$(date) reaped /run/manage_ltd_users.pid left by a killed pass (pid ${_held})" >> /var/log/boa/manage_ltd.incident.log
  ) 9> /run/manage_ltd_users.reap
  return 0
}
_ltd_reap_stale_own_lock
if [ -e "/run/manage_ruby_users.pid" ] \
  || [ -e "/run/manage_ltd_users.pid" ] \
  || [ -e "/run/boa_run.pid" ] \
  || [ -e "/run/octopus_install_run.pid" ]; then
  touch /var/log/boa/wait-manage-ltd-users.pid
  echo "Another BOA task is running, we have to wait"
  sleep 3
  exit 0
elif [ ! -e "/var/xdrago/conf/lshell.conf" ]; then
  echo "Missing /var/xdrago/conf/lshell.conf template"
  exit 0
else
  # the pid, not a bare touch: the nightly's per-account pass and instgrp wait
  # only on a LIVE worker (every other reader tests existence and removes it).
  # Created exclusively: two workers can both pass the test above, and the
  # second must not write over the first's pid, it defers as above. Under
  # the lock of those who remove a dead one, so none takes this one for it.
  if ! ( flock -w 5 9 && set -C && echo $$ > /run/manage_ltd_users.pid ) \
    9> /run/manage_ltd_users.reap 2> /dev/null; then
    touch /var/log/boa/wait-manage-ltd-users.pid
    echo "Another BOA task is running, we have to wait"
    sleep 3
    exit 0
  fi
  # instgrp takes /run/boa_run.pid first and then waits for a live pid here;
  # testing the lock again with the pid in place is the other half, so a lock
  # taken since the test above never has a whole pass running under it
  if [ -e "/run/boa_run.pid" ]; then
    # only while it is still this pass's own: a sweep may have removed it,
    # and another worker created its own since
    [ "$(tr -cd '0-9' 2> /dev/null < /run/manage_ltd_users.pid)" = "$$" ] \
      && rm -f /run/manage_ltd_users.pid
    touch /var/log/boa/wait-manage-ltd-users.pid
    echo "Another BOA task is running, we have to wait"
    sleep 3
    exit 0
  fi
  rm -f /var/log/boa/wait-manage-ltd-users.pid
  # When the PREVIOUS pass ran, read before this one stamps it: a deferral
  # stamp stops advancing either because its episode ended, or because no
  # pass ran at all -- a BOA run holds this worker off for the whole of its
  # pass, an hour and more. Missing (the first pass after an upgrade): take
  # now, so the wall-clock rule alone applies. .txt, not .pid or .log: those
  # two are what the /var/log/boa sweeps match.
  _LTD_PREV_PASS=$(stat -c %Y /var/log/boa/manage-ltd-pass.txt 2>/dev/null)
  _LTD_PREV_PASS=${_LTD_PREV_PASS:-$(date +%s)}
  touch /var/log/boa/manage-ltd-pass.txt
  _prune_psr_log_stash "/var/aegir"
  _count_cpu
  _netcat_check
  find /etc/[a-z]*\.lock -maxdepth 1 -type f -exec rm -f {} \; &> /dev/null
  # Unconditional, not once per release serial: this pass rebuilds
  # /etc/lshell.conf from the template, and the template is replaced with the
  # shipped one whenever the upgrade arm runs or the re-fetch trigger fires.
  # A serial-gated check left the shipped list in place after such a replace,
  # and the next pass then granted node, npm, npx and scp to every tenant.
  # The check is two substitutions and a plan read, and it is idempotent.
  _fix_node_in_lshell_access
  touch ${_pthLog}/node.manage.lshell.ctrl.${_tRee}.${_xSrl}.pid
#   if [ ! -e "${_pthLog}/php.manage.lshell.ctrl.${_tRee}.${_xSrl}.pid" ]; then
#     _fix_php_in_lshell_access
#     touch ${_pthLog}/php.manage.lshell.ctrl.${_tRee}.${_xSrl}.pid
#   fi
  cat /var/xdrago/conf/lshell.conf > ${_THIS_LTD_CONF}
  _find_correct_ip
  sed -i "s/1.1.1.1/${_LOC_IP}/g" ${_THIS_LTD_CONF}
  wait
  # lshell 0.10 (kept where python3 is older than 3.10) appends env_path to
  # PATH raw, no separator, gluing it onto the last entry; it also never
  # checks that a command exists, which is all the line is for on 0.11; the
  # logins' own lines (_ltd_env_path_line) are not written there either
  _LSHELL_010=NO
  if lshell --version 2>&1 | grep -q "lshell-0\.10"; then
    _LSHELL_010=YES
    sed -i "/^env_path[[:space:]]*:/d" ${_THIS_LTD_CONF}
    wait
  fi
  if [ ! -e "/root/.allow.mc.cnf" ]; then
    sed -i "s/'mc', //g" ${_THIS_LTD_CONF}
    wait
    sed -i "s/, 'mc':'mc -u'//g" ${_THIS_LTD_CONF}
    wait
  fi
  if [ ! -e "/etc/boa/.allow.du.cnf" ] \
    && ! grep -qiE "^[[:space:]]*(export[[:space:]]+)?_ALLOW_DU=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null; then
    sed -i "s/'du', //g" ${_THIS_LTD_CONF}
    wait
    sed -i "s/, 'du':'du -s -h'//g" ${_THIS_LTD_CONF}
    wait
  fi
  _add_ltd_group_if_not_exists
  _add_allow_snail_if_not_exists
  _kill_zombies >/var/backups/ltd/log/zombies-${_NOW}.log 2>&1
  _ltd_acct_gone_prune_all >>/var/backups/ltd/log/zombies-${_NOW}.log 2>&1
  # after the reaps and before any walk hands a gone login's files over or
  # a new login takes a freed number
  _ltd_ctrl_gate_guard_all >>/var/backups/ltd/log/zombies-${_NOW}.log 2>&1
  _ltd_gone_hand_over_all >>/var/backups/ltd/log/zombies-${_NOW}.log 2>&1
  # before the account loop, which skips a frozen account: one the route
  # clears rejoins this very pass
  _ltd_freeze_route >>/var/backups/ltd/log/zombies-${_NOW}.log 2>&1
  # before the account loop, which switches the pools' PHP
  _ltd_store_core_heal >>/var/backups/ltd/log/zombies-${_NOW}.log 2>&1
  _manage_user >/var/backups/ltd/log/users-${_NOW}.log 2>&1
  # a login the account loop retired (a platform's or a web user's) after an
  # earlier account's turn: before another run can hand its folders over
  _ltd_ctrl_gate_guard_all >>/var/backups/ltd/log/zombies-${_NOW}.log 2>&1
  if [ -e "${_THIS_LTD_CONF}" ]; then
    _dedup_ltd_conf_sections "${_THIS_LTD_CONF}"
    _DUP_SEC=$(_ltd_conf_dup_sections "${_THIS_LTD_CONF}")
    if [ ! -z "${_DUP_SEC}" ]; then
      # Fail closed. lshell refuses a config carrying a repeated section
      # outright, so installing this one would take the shell away from EVERY
      # account on the box; the config already in place is, at worst, stale by
      # one pass. Keep the rejected file for forensics and publish nothing.
      cp -af ${_THIS_LTD_CONF} /var/backups/ltd/old/lshell.conf-rejected-${_NOW}
      _ltd_notice "dup-publish" \
        "generated lshell config REJECTED, /etc/lshell.conf left as it was" \
        "still repeated after the collapse: $(echo ${_DUP_SEC} | tr '\n' ' ')-- kept at /var/backups/ltd/old/lshell.conf-rejected-${_NOW}"
    else
      _DIFF_T=$(diff -w -B ${_THIS_LTD_CONF} /etc/lshell.conf 2>&1)
      if [ ! -z "${_DIFF_T}" ]; then
        cp -af /etc/lshell.conf /var/backups/ltd/old/lshell.conf-before-${_NOW}
        cp -af ${_THIS_LTD_CONF} /etc/lshell.conf
      else
        rm -f ${_THIS_LTD_CONF}
      fi
    fi
  fi
  if [ -L "/bin/sh" ] && [ ! -e "/run/octopus_install_run.pid" ]; then
    _WEB_SH="$(readlink -n /bin/sh)"
    if [ -x "/opt/local/bin/websh" ] \
      && grep -i '_forward_to_dash' /opt/local/bin/websh &> /dev/null; then
      if [ "${_WEB_SH}" != "/opt/local/bin/websh" ]; then
        ln -sfn /opt/local/bin/websh /bin/sh
        if [ -e "/usr/bin/sh" ]; then
          ln -sfn /opt/local/bin/websh /usr/bin/sh
        fi
        [ -x "/bin/websh" ] && [ ! -L "/bin/websh" ] && ln -sfn /opt/local/bin/websh /bin/websh
      fi
    else
      if [ -x "/bin/dash" ]; then
        if [ "${_WEB_SH}" != "/bin/dash" ]; then
          ln -sfn /bin/dash /bin/sh
          if [ -e "/usr/bin/sh" ]; then
            ln -sfn /bin/dash /usr/bin/sh
          fi
        fi
      elif [ -x "/usr/bin/dash" ]; then
        if [ "${_WEB_SH}" != "/usr/bin/dash" ]; then
          ln -sfn /usr/bin/dash /bin/sh
          if [ -e "/usr/bin/sh" ]; then
            ln -sfn /usr/bin/dash /usr/bin/sh
          fi
        fi
      elif [ -x "/bin/bash" ]; then
        if [ "${_WEB_SH}" != "/bin/bash" ]; then
          ln -sfn /bin/bash /bin/sh
          if [ -e "/usr/bin/sh" ]; then
            ln -sfn /bin/bash /usr/bin/sh
          fi
        fi
      elif [ -x "/usr/bin/bash" ]; then
        if [ "${_WEB_SH}" != "/usr/bin/bash" ]; then
          ln -sfn /usr/bin/bash /bin/sh
          if [ -e "/usr/bin/sh" ]; then
            ln -sfn /usr/bin/bash /usr/bin/sh
          fi
        fi
      fi
      # Only websh itself (a mirror without the file answers with a page),
      # and only the signed copy, replaces the one in place.
      _find_fast_mirror_early
      rm -f /opt/local/bin/websh.new
      curl -s -A iCab "${_urlHmr}/tools/bin/websh" -o /opt/local/bin/websh.new
      if grep -qi '_forward_to_dash' /opt/local/bin/websh.new 2> /dev/null \
        && _boa_sign_dl "${_urlHmr}/tools/bin/websh" /opt/local/bin/websh.new; then
        chmod 755 /opt/local/bin/websh.new
        mv -f /opt/local/bin/websh.new /opt/local/bin/websh
      else
        rm -f /opt/local/bin/websh.new
      fi
    fi
  fi
  rm -f ${_TMP}/*.txt
  if [ ! -e "/etc/boa/.home.no.wildcard.chmod.cnf" ] \
    && ! grep -qiE "^[[:space:]]*(export[[:space:]]+)?_HOME_NO_WILDCARD_CHMOD=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null; then
    chmod 700 /home/* &> /dev/null
  fi
  # /var/log/lsh is written by the tenants themselves (group lshellg), so a
  # tenant can plant any not-yet-used name there. The sticky bit (healed here:
  # the dir predates it on old boxes) keeps one tenant from unlinking another's
  # log and, with fs.protected_regular=2, from feeding a victim a foreign
  # regular file. Root ignores the sticky bit, so only this pass can remove
  # what a tenant left at someone else's name: anything that is not a regular
  # *.log, and a *.log owned by a user other than the one its name claims (a
  # recycled uid makes a dead tenant's log readable by the wrong tenant). An
  # all-numeric owner is a dead uid: its log stays as history unless a live
  # tenant of that name now needs the file it cannot open (0600, foreign).
  # NUL-delimited records, owner first: a tenant-chosen name may carry a tab or
  # a newline, and a record that fails to parse must never reach the rm. rm
  # does not follow. The owner rule assumes lshell's default <user>.log naming
  # (the shipped conf keeps logfilename unset); an admin who sets it, with
  # either delimiter lshell's parser accepts and in any case, turns the rule
  # off rather than losing every log on the next pass.
  chmod 1770 /var/log/lsh &> /dev/null
  find /var/log/lsh -mindepth 1 -maxdepth 1 \( ! -type f -o ! -name '*.log' \) \
    -exec rm -rf {} + 2>/dev/null
  if ! grep -qiE '^[[:space:]]*logfilename[[:space:]]*[:=]' /etc/lshell.conf 2>/dev/null; then
    find /var/log/lsh -mindepth 1 -maxdepth 1 -type f -name '*.log' -printf '%u\0%f\0' 2>/dev/null \
      | while LC_ALL=C IFS= read -r -d '' _lshOwner && LC_ALL=C IFS= read -r -d '' _lshName; do
        [ -n "${_lshOwner}" ] && [ -n "${_lshName}" ] || continue
        case "${_lshOwner}" in
          *[!0-9]*) [ "${_lshName%.log}" = "${_lshOwner}" ] || rm -f "/var/log/lsh/${_lshName}" ;;
          *) id -u "${_lshName%.log}" &> /dev/null && rm -f "/var/log/lsh/${_lshName}" ;;
        esac
      done
  fi
  # -type f refuses a planted link, and the mode goes through a handle that
  # never follows one, so a tenant swapping its own name after find's lstat
  # gains nothing. A young box has no log yet, hence no bare glob (it printed
  # "cannot access").
  find /var/log/lsh -maxdepth 1 -type f \
    -execdir perl -e "${_LTD_FCHMOD_PL}" f 0600 {} + 2>/dev/null
  _ltd_wg_witness aegir
  _ltd_wg_witness --box
  _ltd_in_real_dir /var/aegir/.drush _ltd_drush_alias_modes &> /dev/null
  _ltd_in_real_dir /var/aegir/.drush/sites _ltd_drush_yml_modes &> /dev/null
  _ltd_in_real_dir /var/aegir/config/server_master \
    find . -type d -execdir perl -e "${_LTD_FCHMOD_PL}" d 0700 {} + &> /dev/null
  _ltd_in_real_dir /var/aegir/config/server_master \
    find . -type f -execdir perl -e "${_LTD_FCHMOD_PL}" f 0600 {} + &> /dev/null
  sleep 5
  _cli_ini_temp_unpin
  _drush_ini_retire_sweep
  _standby_tenant_sweep
  # only this pass's own: a sweep may have removed a stale-looking one and
  # another worker created its own since
  [ "$(tr -cd '0-9' 2> /dev/null < /run/manage_ltd_users.pid)" = "$$" ] \
    && rm -f /run/manage_ltd_users.pid
  exit 0
fi

