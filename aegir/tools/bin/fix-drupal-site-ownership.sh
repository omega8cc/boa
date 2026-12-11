#!/bin/bash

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

# Help menu
print_help() {
cat <<-HELP
This script is used to fix the file ownership of a Drupal site. You need to
provide the following arguments:

  --site-path: Path to the Drupal site directory.
  --script-user: Username of the user to whom you want to give file ownership
                 (defaults to 'aegir').
  --web-group: accepted and ignored; the web group is derived from the
               site's account, or the master for a site under /var/aegir
               (www-data until it has its own).

Usage: (sudo) ${0##*/} --site-path=PATH --script-user=USER
Example: (sudo) ${0##*/} --site-path=/var/aegir/platforms/drupal-7.50/sites/example.com --script-user=aegir
HELP
exit 0
}

if [ "$(id -u)" != 0 ]; then
  printf "Error: You must run this with sudo or root.\n"
  exit 1
fi

# The notes on what a walk left as it was (_links_left_note) go to fd 3, a
# copy of stderr taken here: several legs below discard their own output.
# Every line prints a name with control characters as '?', so a name an
# account chose keeps each line whole: provision quotes these lines.
exec 3>&2

# Reject any caller-supplied path that resolves outside the BOA-managed roots.
# The script is invoked via NOPASSWD sudo by aegir and per-Octopus admin users,
# and the account owns the names under ${site_path}, so any of them can be a
# link. Defence:
#  1. _validate_path_prefix on the caller-supplied root.
#  2. Every hand-over below goes through _reown_own_here (replaces the prior
#     chown -L -R which explicitly dereferenced symlinks during traversal):
#     each directory and single-link regular file is changed through a handle
#     opened without following a link, so no link target is ever reached,
#     and a hard link planted in the tree is left alone instead of handing
#     over the file it shares. Links, root-managed ones included, keep their
#     owner.
#  3. Every hand-over runs inside a directory entered for real (_in_pinned_dir),
#     on ./names there, so a name on the way swapped for a link after the
#     path was resolved is never followed.
#  4. Only what root or the site's own users own (_site_walk_uids) is
#     handed over, and nothing below a directory another user owns: the
#     account's users can rename into their own tree what another account
#     left group-writable, a whole directory with everything in it; that
#     stays its owner's, and one Notice counts it (_owners_left_note).
#     Under /var/aegir every user but an account's counts as the site's
#     own: a plain Aegir server's tree is handed to aegir whoever owns it.
_validate_path_prefix() {
  # Scope the resolved path to the SUDO caller's OWN home tree (aegir ->
  # /var/aegir, Octopus oN -> /data/disk/oN), not merely "some BOA tree": a
  # tenant must not drive this root-run chown against another tenant's
  # /data/disk/oM/ files. Validating the realpath (not the raw arg) also defeats
  # a symlink planted inside the caller's own tree that points out to another
  # tenant. A direct root run (no SUDO_USER) is trusted and keeps the historical
  # BOA-tree allowlist.
  local _resolved _caller _home
  _resolved=$(_path_real "$1" 2>/dev/null) || {
    printf "Error: path does not resolve: %s\n" "${1//[[:cntrl:]]/?}" >&2
    exit 1
  }
  _caller="${SUDO_USER:-}"
  if [ -z "${_caller}" ]; then
    case "${_resolved}/" in
      /var/aegir/*|/data/disk/*|/home/*) return 0 ;;
      *)
        printf "Error: path outside allowed roots (/var/aegir, /data/disk, /home): %s\n" "${_resolved//[[:cntrl:]]/?}" >&2
        exit 1
        ;;
    esac
  fi
  _home=$(getent passwd "${_caller}" 2>/dev/null | cut -d: -f6)
  _home="${_home%/}"
  case "${_home}" in
    /var/aegir|/data/disk/*) ;;
    *)
      printf "Error: unexpected sudo caller '%s' (home '%s'); refusing.\n" "${_caller//[[:cntrl:]]/?}" "${_home//[[:cntrl:]]/?}" >&2
      exit 1
      ;;
  esac
  case "${_resolved}/" in
    "${_home}"/*) ;;
    *)
      printf "Error: path '%s' is outside the caller's own tree (%s).\n" "${_resolved//[[:cntrl:]]/?}" "${_home//[[:cntrl:]]/?}" >&2
      exit 1
      ;;
  esac
}

_store_dir() {
  # Echo the directory to walk for a per-site files/ or private/ store, or
  # nothing (the caller then skips it). These are LEGITIMATELY symlinks --
  # autosymlink points them at <account>/static/files/<site>/<type>, and
  # static/files may itself be a symlink to a dedicated disk -- so they cannot
  # be refused outright. But the tenant owns ~/static and can own the site dir
  # itself (sites/ is 02771 on tenant codebases), so both the link and its
  # target are plantable, static/files included: its resolved path is never
  # the anchor. Accept a real directory, or a link that resolves strictly
  # below THIS account's own real static/files, or below migratefs' layout
  # for this account on attached storage (/mnt/<mount>/files/<acct>/static/files,
  # where no directory of the mount part is itself named files or static).
  # A dot-name right below either store root is BOA's own (.backups,
  # .backup-exports, .archived), never a site's store, so it is left alone.
  local _p _acct="" _res _own _m _top
  _p="$1"
  [ -d "${_p}" ] || return 1
  if [ ! -L "${_p}" ]; then
    printf '%s' "${_p}"
    return 0
  fi
  case "${site_path}/" in
    /var/aegir/*)
      _own="/var/aegir/static/files/"
      ;;
    /data/disk/*/*)
      _acct="${site_path#/data/disk/}"
      _acct="${_acct%%/*}"
      case "${_acct}" in
        ""|*[!a-z0-9-]*) return 1 ;;
      esac
      _own="/data/disk/${_acct}/static/files/"
      ;;
    *)
      return 1
      ;;
  esac
  _res=$(_path_real "${_p}" 2>/dev/null) || return 1
  case "${_res}" in
    *[!A-Za-z0-9._/-]*) return 1 ;;
    "${_own}"?*)
      _top="${_res#"${_own}"}"
      ;;
    /mnt/?*/files/"${_acct}"/static/files/?*)
      [ -n "${_acct}" ] || return 1
      _m="${_res%%/files/"${_acct}"/static/files/*}"
      case "${_m}" in
        */files/*|*/static/*) return 1 ;;
      esac
      _top="${_res#"${_m}"/files/"${_acct}"/static/files/}"
      ;;
    *) return 1 ;;
  esac
  case "${_top}" in
    .*) return 1 ;;
  esac
  printf '%s' "${_res}"
}


# Group that owns the code tree at a validated path. Derived here, never
# taken from argv: this script is reachable through NOPASSWD sudo from every
# account, so a caller-supplied group would let one tenant chgrp its tree to
# another tenant's group. 'users' until the account has been converted to a
# private primary group named after itself, so a tool landing on an
# unconverted or half-converted box leaves it exactly as it is today.
_acct_group() {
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

_master_web_group_conv() {
  # The master's web group and its phase, "wg-aegir A" or "wg-aegir B", once
  # the master is converted onto it; nothing otherwise: converted and phaseb
  # as _master_web_group reads them, and a wg-aegir an identity outside the
  # master has come to hold too (foreign) while root's record names its
  # current gid at phase A or B, read as root (_web_group_conv's rule for an
  # account). Every root writer of the master's group follows it, so a
  # converted master's paths keep wg-aegir until its free gives the name
  # back. $1, when given, the line _master_web_group printed (no second read).
  local _s="${1:-}" _r="/root/.aegir.web-group.txt" _rg="" _rgid="" _rph="" IFS=$' \t\n'
  [ -n "${_s}" ] || _s=$(_master_web_group)
  case "${_s%% *}" in
    converted) echo "wg-aegir A" ;;
    phaseb) echo "wg-aegir B" ;;
    foreign)
      if [ "$(id -u)" = "0" ] && [ -f "${_r}" ] && [ ! -L "${_r}" ] \
        && [ "$(stat -c %u -- "${_r}" 2> /dev/null)" = "0" ]; then
        read -r _rg _rgid _rph _ < "${_r}" || :
      fi
      if [ "${_rg}" = "wg-aegir" ] && [ "${_rgid}" = "gid=$(printf '%s' "${_s}" | cut -d' ' -f2)" ]; then
        case "${_rph}" in
          phase=A) echo "wg-aegir A" ;;
          phase=B) echo "wg-aegir B" ;;
        esac
      fi
      ;;
  esac
  return 0
}
_site_web_group() {
  # The web group a root writer gives the site at $1 (resolved): the
  # account's own, as _web_group derives it, or, for a site of the master
  # (/var/aegir), the master's own web group, wg-aegir, once the master is
  # converted to it (_master_web_group_conv); www-data otherwise, as always.
  case "${1}/" in
    /var/aegir/*)
      case "$(_master_web_group_conv)" in
        wg-aegir\ *) echo "wg-aegir" ;;
        *) echo "www-data" ;;
      esac
      ;;
    *) _web_group "${1}" ;;
  esac
}

# The site path and each store are resolved once below, but the account owns
# every name on the way (the platform tree, sites/, static/files), so any of
# them can be swapped for a link at any time. Every act runs inside a
# directory entered for real: cd -P, then "$@" only while pwd -P there is
# still the resolved path, so a link put on the way since is never followed,
# and ./name then stays in that directory whatever is swapped. $1 = a path
# resolved once above.
_in_pinned_dir() {
  local _d="${1}"
  shift
  ( cd -P -- "${_d}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_d}" ] && "$@" )
}

# Each named directory or single-link regular file handed to uid $1 and gid
# $2 through a handle opened without following a link or blocking on a FIFO.
# A file with more than one link, a link, a FIFO or a socket is left alone:
# a hard link planted in a tree the account can write shares its file with a
# name elsewhere, which a chown by name would hand over too; only the link
# check reads a link's owner. The names are ./names in the current directory.
_ACCT_REOWN_PL='use Fcntl; my ($u, $g, @f) = @ARGV; for my $f (@f) { sysopen(my $h, $f, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or next; my @s = stat($h); chown($u, $g, $h) if @s && (-d _ || (-f _ && $s[3] == 1)); close($h); } exit 0'

# A walk leaves a regular file with more than one link as it was (a hard
# link planted in a tree the account can write would carry the change to the
# file it shares), so that file keeps its old owner and mode. Say so once
# per walk: how many the walk's selection holds and the first, found by the
# same start points and tests ("$@", run from the directory the walk ran
# in). Printed on fd 3, which the legs that discard their output leave open;
# no count is taken when the whole run's output goes to /dev/null (the
# nightly's foreign-CMS leg), which would only add a traversal nobody reads.
_links_left_note() {
  local _f _n=0 _first="" _here
  [ /dev/fd/3 -ef /dev/null ] && return 0
  while LC_ALL=C IFS= read -r -d '' _f; do
    [ -n "${_first}" ] || _first="${_f}"
    _n=$(( _n + 1 ))
  done < <(find "$@" -type f -links +1 -print0 2> /dev/null)
  [ "${_n}" -gt 0 ] || return 0
  _here="$(/bin/pwd -P)"
  _first="${_here}/${_first#./}"
  printf "Notice: %s file(s) with more than one link left unchanged under %s, first: %s\n" \
    "${_n}" "${_here//[[:cntrl:]]/?}" "${_first//[[:cntrl:]]/?}" >&3
  return 0
}

# The uids root's walks over the account $1's trees act on, comma-separated:
# root's own (0, what root wrote there for the account) and those of every
# identity of the account as passwd names them: oN and oN.<name>, that is
# its .ftp login, its client sub-accounts oN.<client> and oN.<client>-dev
# and its PHP-FPM users oN.web and oN.<ver>.web. An account name holds no
# dot, so the match is exact: o1 never takes o10's. Status 1, and nothing,
# unless the account itself is in passwd.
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
# The uids the walks below act for, from the site path as resolved, never
# from argv: under /data/disk/<account>/ that account's, comma-separated
# (_acct_walk_uids); under /var/aegir/ every uid but those an account's
# identities hold (a name _acct_walk_uids would give for an account with
# a /data/disk/<account>), as a deny list: '-' and those uids,
# comma-separated, or '-' alone. A plain Aegir server's tree, a deploy
# login's files included, is handed to aegir as it always was, a login
# passwd does not list (a directory service with enumeration off) too,
# and what an account's users moved into the master's group-writable
# stores stays theirs. Status 1, and nothing, for any other path, or when
# the account or aegir is not in passwd. Under an account's tree a uid no
# passwd entry names counts as the site's own too
# (_SAT_REOWN_OWN_PL, _SAT_CHMOD_OWN_PL): a login removed before its files
# were handed to its account left those.
_site_walk_uids() {
  local _a _n _p _u _r _x="" _self=NO
  case "${1}/" in
    /data/disk/*/*)
      _a="${1#/data/disk/}"
      _acct_walk_uids "${_a%%/*}"
      return "$?"
      ;;
    /var/aegir/*)
      while IFS=: read -r _n _p _u _r; do
        [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
        [ "${_n}" = "aegir" ] && _self=YES
        _a="${_n%%.*}"
        if [[ "${_a}" =~ ^[a-z0-9-]+$ && -d "/data/disk/${_a}" ]] \
          && [[ "${_n}" =~ ^${_a}(\.[a-z0-9]+(-dev)?|\.[0-9]+\.web)?$ ]]; then
          [[ ",${_x}," == *",${_u},"* ]] || _x="${_x},${_u}"
        fi
      done < <(getent passwd 2> /dev/null)
      [ "${_self}" = "YES" ] || return 1
      printf '%s\n' "-${_x#,}"
      return 0
      ;;
  esac
  return 1
}
# Status 0 when $1 is a list of uids the walkers take (_site_walk_uids):
# 0 and other uids, comma-separated, or a deny list.
_own_uids_ok() {
  [[ "${1}" =~ ^(0(,[1-9][0-9]*)*|-([1-9][0-9]*(,[1-9][0-9]*)*)?)$ ]]
}
# The uids the walks act for in _OWN_UIDS (_site_walk_uids); a site path in
# neither an account's tree nor the master's is left as it is, with one
# Notice and nothing changed.
_own_uids_or_leave() {
  _OWN_UIDS=$(_site_walk_uids "${site_path}") || _OWN_UIDS=""
  _own_uids_ok "${_OWN_UIDS}" && return 0
  printf "Notice: %s is in neither an account's tree nor the master's; nothing changed.\n" \
    "${site_path//[[:cntrl:]]/?}" >&2
  exit 0
}
# One line for what the walks left as another user's, each entry once by
# the dev:ino the walkers print ($1, all they printed), on fd 3 beside the
# other notes.
_owners_left_note() {
  local _n
  _n=$(printf '%s\n' "${1}" | grep -E '^[0-9]+:[0-9]+$' | sort -u | grep -c .)
  [[ "${_n}" =~ ^[1-9][0-9]*$ ]] || return 0
  printf "Notice: %s entries owned by another user left as they were in the site %s and its stores\n" \
    "${_n}" "${site_path//[[:cntrl:]]/?}" >&3
  return 0
}

# As _ACCT_REOWN_PL, given first the uids it acts for (_site_walk_uids),
# then the uid and gid to hand each name to: a name another named uid owns
# keeps its owner and is printed (dev:ino), and nothing is changed unless
# the current directory and every directory above it, up to /, are owned
# by those uids (read through '..' from where find stands), so nothing
# below a directory another named uid owns is handed over. Given . as a
# name, a directory another uid owns above the place is printed when it
# is refused; status 1 when it is.
# Given a deny list ('-' first, _site_walk_uids), it acts for every uid
# but the list's. A list with '=' first takes a uid no passwd entry names
# only when it is listed (the control folder's hand-overs); no caller here
# gives one.
# Given the gid with a + first (_reown_own_here -W), each directory and
# single-link regular file handed over whose owner can write it and whose
# group cannot then gets group write (a file with a set-ID bit excepted):
# a writer that wrote there as its owner goes on writing through the group.
# The write is given only once the entry is in its new group, never to the
# group it leaves.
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

# chown -h [-R] <owner[:group]> <names> as _ACCT_REOWN_PL hands them over,
# in the current (pinned) directory: the owner and group resolved to numbers
# first (a name that does not resolve is refused; no group named is -1, each
# entry keeps its own, as chown <owner> keeps it), then each ./name, or with
# -R every entry at or below each name, walked by find (any find tests after
# the names apply first) and handed over from -execdir, one ./name in the
# directory find holds; a walk ends with _links_left_note. Kept as the
# platform script's copy; both hand over with _reown_own_here.
_reown_here() {
  local _r="" _uid _gid=-1 _rc
  if [ "${1}" = "-R" ]; then
    _r="-R"
    shift
  fi
  _uid=$(id -u -- "${1%%:*}" 2> /dev/null)
  [[ "${1}" != *:* ]] \
    || _gid=$(getent group "${1#*:}" 2> /dev/null | cut -d: -f3)
  if [[ ! "${_uid}" =~ ^[0-9]+$ || ! "${_gid}" =~ ^(-1|[0-9]+)$ ]]; then
    printf "Error: invalid owner %s\n" "${1//[[:cntrl:]]/?}" >&2
    return 1
  fi
  shift
  if [ -n "${_r}" ]; then
    env PATH=/usr/local/bin:/usr/bin:/bin find "$@" \( -type d -o -type f \) \
      -execdir perl -e "${_ACCT_REOWN_PL}" "${_uid}" "${_gid}" {} +
    _rc=$?
    _links_left_note "$@"
    return "${_rc}"
  else
    perl -e "${_ACCT_REOWN_PL}" "${_uid}" "${_gid}" "$@"
  fi
}

# find's tests, in _NOT_OWN, for an entry another user owns as the walkers
# read it: its uid is none of _OWN_UIDS and a passwd entry names it
# (-nouser is true for a uid no entry names), or, given a deny list, its
# uid is one of the list's. A walk hands such an entry to its walker
# whatever state it is in, so it is left and counted as before.
_not_own_tests() {
  local _u
  local -a _ids=()
  _NOT_OWN=()
  if [ "${_OWN_UIDS:0:1}" = "-" ]; then
    IFS=, read -r -a _ids <<< "${_OWN_UIDS#-}"
    _NOT_OWN=( \( -false )
    for _u in "${_ids[@]}"; do
      _NOT_OWN+=( -o -uid "${_u}" )
    done
    _NOT_OWN+=( \) )
    return 0
  fi
  IFS=, read -r -a _ids <<< "${_OWN_UIDS}"
  for _u in "${_ids[@]}"; do
    _NOT_OWN+=( ! -uid "${_u}" )
  done
  _NOT_OWN+=( ! -nouser )
}
# As _reown_here, through _SAT_REOWN_OWN_PL with the site's own uids
# (_OWN_UIDS): only what root or the site's own users own is handed over,
# and nothing below a directory another user owns. Prints dev:ino of each
# entry left for another owner; status 1 when the current directory is
# below a directory another user owns (given . as a name, that directory
# is printed too), or the owner does not resolve. A walk (-R) starts perl
# only in a directory that holds an entry not yet the owner's and the
# group's, a regular file with a set-ID bit (a change of owner clears
# those, even one that changes nothing), or another user's entry
# (_not_own_tests): a tree already handed over costs the walk alone.
# With -W (after -R when both are given) what is handed over keeps its
# group write as _SAT_REOWN_OWN_PL gives it with a + before the gid.
_reown_own_here() {
  local _r="" _w="" _uid _gid=-1 _rc
  local -a _need=()
  if [ "${1}" = "-R" ]; then
    _r="-R"
    shift
  fi
  if [ "${1}" = "-W" ]; then
    _w="+"
    shift
  fi
  _uid=$(id -u -- "${1%%:*}" 2> /dev/null)
  [[ "${1}" != *:* ]] \
    || _gid=$(getent group "${1#*:}" 2> /dev/null | cut -d: -f3)
  if [[ ! "${_uid}" =~ ^[0-9]+$ || ! "${_gid}" =~ ^(-1|[0-9]+)$ ]] \
    || ! _own_uids_ok "${_OWN_UIDS}"; then
    printf "Error: invalid owner %s\n" "${1//[[:cntrl:]]/?}" >&2
    return 1
  fi
  shift
  if [ -n "${_r}" ]; then
    _need=( ! -uid "${_uid}" )
    [ "${_gid}" = "-1" ] || _need+=( -o ! -gid "${_gid}" )
    _not_own_tests
    env PATH=/usr/local/bin:/usr/bin:/bin find "$@" \( -type d -o -type f \) \
      \( "${_need[@]}" -o -type f \( -perm -4000 -o -perm -2000 \) \
      -o "${_NOT_OWN[@]}" \) \
      -execdir perl -e "${_SAT_REOWN_OWN_PL}" -- "${_OWN_UIDS}" "${_uid}" "${_w}${_gid}" {} +
    _rc=$?
    _links_left_note "$@"
    return "${_rc}"
  else
    perl -e "${_SAT_REOWN_OWN_PL}" -- "${_OWN_UIDS}" "${_uid}" "${_w}${_gid}" "$@"
  fi
}
# Status 0 while the current (pinned) directory and every directory above
# it are root's or the site's own users' (_SAT_REOWN_OWN_PL given . to hand
# to nobody: -1 keeps the owner and the group); otherwise the directory
# another user owns is printed (dev:ino) and the status is 1.
_place_ours_here() {
  _own_uids_ok "${_OWN_UIDS}" || return 1
  perl -e "${_SAT_REOWN_OWN_PL}" -- "${_OWN_UIDS}" -1 -1 .
}
# "$@" in the current (pinned) directory only while that place is root's
# or the site's own users' (_place_ours_here): nothing is made, renamed or
# removed in a directory another user owns, or below one.
_in_ours_here() {
  _place_ours_here > /dev/null || return 0
  "$@"
}

# Each name in the current (pinned) directory that matches a pattern after
# $2 (expanded here, nowhere else) handed to $2 by _reown_own_here (with -R
# when $1 is -R), as ./name so no name is read as an option; a pattern that
# matches nothing is skipped.
_chown_here() {
  local _r="${1}" _o="${2}" _pat _p
  local -a _list=()
  shift 2
  for _pat in "$@"; do
    for _p in ${_pat}; do
      _p="./${_p#./}"
      [ -e "${_p}" ] || [ -L "${_p}" ] || continue
      _list+=("${_p}")
    done
  done
  [ "${#_list[@]}" -gt 0 ] || return 0
  _reown_own_here ${_r:+"${_r}"} "${_o}" "${_list[@]}"
}

# ./$1 in the current (pinned) directory as a fresh empty file, created
# exclusively and renamed over the name (root's, as touch made it): a link or
# a FIFO put at the name is replaced, never followed or opened.
_mark_here() {
  local _t="./.${1}.mark.$$.${RANDOM}"
  rm -f -- "${_t}"
  dd if=/dev/null of="${_t}" conv=excl status=none 2> /dev/null \
    && mv -f -T -- "${_t}" "./${1}" && return 0
  rm -f -- "${_t}"
  return 1
}

# ./$2 of the directory $1 (resolved once above) copied into the current
# (pinned) directory under the same name while that name is still free, as
# cp -a copied it: the same bytes, owner, group, read/write bits and mtime.
# The source is read bounded, never through a link or from a FIFO; the copy
# lands as a fresh file created exclusively, then renamed over the name, so
# nothing put at the name is written through. The temp is written, owned,
# moded (the read/write bits, as dd under a umask gave them) and dated
# through the one handle that created it (_COPY_PUT_PL), never by name: the
# directory is the account's, and a hard link renamed over the temp before a
# chown by name would hand the file it shares over. The write is flushed
# before the date is set, or the write at close would move it again.
_COPY_PUT_PL='use Fcntl; use IO::Handle; my ($n, $u, $g, $m, $t) = @ARGV; local $/; my $d = <STDIN>; sysopen(my $h, $n, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600) or exit 1; (print {$h} $d) or exit 1; $h->flush or exit 1; chown($u, $g, $h) or exit 1; chmod(oct($m) & 0666, $h) or exit 1; utime($t, $t, $h); close($h) or exit 1; exit 0'
_copy_new_here() {
  local _n="${2}" _t="./.${2}.put.$$.${RANDOM}" _st _typ _uid _gid _mod _sz _mt _c
  if [ -e "./${_n}" ] || [ -L "./${_n}" ]; then
    return 0
  fi
  _st=$(_in_pinned_dir "${1}" stat -c '%F|%u|%g|%a|%s|%Y' -- "./${_n}") \
    || return 1
  IFS='|' read -r _typ _uid _gid _mod _sz _mt <<< "${_st}"
  case "${_typ}" in
    "regular file"|"regular empty file") ;;
    *) return 1 ;;
  esac
  [[ "${_uid}" =~ ^[0-9]+$ && "${_gid}" =~ ^[0-9]+$ ]] || return 1
  [[ "${_mod}" =~ ^[0-7]+$ && "${_sz}" =~ ^[0-9]+$ && "${_mt}" =~ ^[0-9]+$ ]] \
    || return 1
  [ "${_sz}" -le 1048576 ] || return 1
  # the x keeps the trailing newlines a command substitution would drop
  _c=$(_in_pinned_dir "${1}" timeout 10 dd if="./${_n}" \
    iflag=nofollow,nonblock,fullblock bs=1048576 count=1 status=none \
    2> /dev/null && echo x) || return 1
  rm -f -- "${_t}"
  if printf '%s' "${_c%x}" \
    | perl -e "${_COPY_PUT_PL}" "${_t}" "${_uid}" "${_gid}" "${_mod}" "${_mt}" \
    && mv -f -T -- "${_t}" "./${_n}"; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}

# The Grav capsule model, run inside the real site directory: code
# <user>:<account group>, the writable set and the .env <user>:<web group>.
# The code pass leaves the writable set and the .env out, so each entry is
# re-owned once, to its own group: handed to the account group first, the
# secrets in user/ and the .env were unreadable to the site's PHP pool until
# the writable pass reached them, seconds later on a capsule with vendor/.
# The writable set keeps the group write of what that pool made in it
# (_reown_own_here -W): handed over at its umask (2755, 0644), a cache
# folder or a log was the pool's no more until the permissions pass.
# Every leg below starts with the directory it runs in, handed over as its
# walk hands it: nothing is done there when it is below a directory
# another user owns.
_grav_site_own_here() {
  local _wd
  _reown_own_here "${script_user}:${_code_group}" . || return 0
  _reown_own_here -R "${script_user}:${_code_group}" . \
    \( -path ./user -o -path ./cache -o -path ./logs -o -path ./tmp \
    -o -path ./backup -o -path ./images -o -path ./assets \) -type d -prune \
    -o -path ./.env -type f -prune \
    -o
  for _wd in user cache logs tmp backup images assets; do
    [ -d "./${_wd}" ] || continue
    _reown_own_here -R -W "${script_user}${_wg:+:${_wg}}" "./${_wd}"
  done
  # The secret root .env drops its world bit, so FPM's read comes via
  # the web group.
  if [ -f ./.env ]; then
    _reown_own_here "${script_user}${_wg:+:${_wg}}" ./.env
  fi
}

# The Textpattern model, run inside the real site directory; the two-level
# writable dirs are handed over from inside their real parent. The code pass
# leaves the writable dirs and private/ out, so each entry is re-owned once,
# to its own group: handed to the account group first, private/config.php
# was unreadable to the site's PHP pool until the private/ pass reached it.
# The writable dirs keep the group write of what that pool made in them
# (_reown_own_here -W); private/ is not given it (0750, 0440).
_txp_site_own_here() {
  local _wd _here
  _here="$(/bin/pwd -P)"
  _reown_own_here "${script_user}:${_code_group}" . || return 0
  _reown_own_here -R "${script_user}:${_code_group}" . \
    \( -path ./private -o -path ./tmp -o -path ./admin/plugins \
    -o -path ./public/files -o -path ./public/images -o -path ./public/themes \) \
    -type d -prune -o
  for _wd in tmp admin/plugins public/files public/images public/themes; do
    [ -d "./${_wd}" ] || continue
    case "${_wd}" in
      */*)
        _in_pinned_dir "${_here}/${_wd%/*}" \
          _reown_own_here -R -W "${script_user}${_wg:+:${_wg}}" "./${_wd##*/}"
        ;;
      *)
        _reown_own_here -R -W "${script_user}${_wg:+:${_wg}}" "./${_wd}"
        ;;
    esac
  done
  if [ -d ./private ]; then
    _reown_own_here -R "${script_user}${_wg:+:${_wg}}" ./private
  fi
}

# The Drupal site directory's own names, run inside it (entered for real).
_site_own_here() {
  local _d _here
  _here="$(/bin/pwd -P)"
  ### directory and settings files - site level
  _reown_own_here "${script_user}:${_code_group}" . || return 0
  _reown_own_here "${script_user}${_wg:+:${_wg}}" \
    ./local.settings.php ./settings.php ./civicrm.settings.php
  # solr.php holds the site's Solr core details for its owner; no web reader
  # opens it, so it stays in the code group its writer gives it.
  _reown_own_here "${script_user}:${_code_group}" ./solr.php
  ### modules,themes,libraries - site level
  for _d in modules themes libraries; do
    _in_pinned_dir "${_here}/${_d}" \
      _chown_here -R "${script_user}:${_code_group}" '*'
  done
  _reown_own_here "${script_user}:${_code_group}" ./drushrc.php
  _in_pinned_dir "${_here}/modules" \
    _chown_here "" "${script_user}:${_code_group}" '*.yml'
  _reown_own_here "${script_user}:${_code_group}" ./modules ./themes ./libraries
}

# The files store, run inside it (entered for real): the store itself, then
# the day marker, the whole store and its known children handed to
# <user>:<web group>; nothing is done in a store below a directory another
# user owns.
_files_own_here() {
  local _o="${script_user}${_wg:+:${_wg}}" _here
  _here="$(/bin/pwd -P)"
  _reown_own_here "${_o}" . || return 0
  ### ctrl pid
  rm -f -- ./ownership-fixed*.pid
  _mark_here "ownership-fixed-${_TODAY}.pid"
  ### files - site level
  ### The walk (_reown_own_here) never dereferences a symlink in the store
  ### and leaves a hard link alone.
  _reown_own_here -R "${_o}" .
  _reown_own_here "${_o}" ./tmp ./images ./pictures ./css ./js
  _reown_own_here "${_o}" ./advagg_css ./advagg_js ./ctools
  _reown_own_here "${_o}" ./imagecache ./locations
  _reown_own_here "${_o}" ./xmlsitemap ./deployment ./styles ./private
  _reown_own_here "${_o}" ./civicrm
  _in_pinned_dir "${_here}/ctools" _reown_own_here "${_o}" ./css
  _in_pinned_dir "${_here}/civicrm" _reown_own_here "${_o}" \
    ./templates_c ./upload ./persist ./custom ./dynamic
}

# The private store, run inside it (entered for real), the same way.
_priv_own_here() {
  local _o="${script_user}${_wg:+:${_wg}}" _here
  _here="$(/bin/pwd -P)"
  _reown_own_here "${_o}" . || return 0
  _reown_own_here -R "${_o}" .
  _reown_own_here "${_o}" ./files ./temp
  _in_pinned_dir "${_here}/files" _reown_own_here "${_o}" ./backup_migrate
  _in_pinned_dir "${_here}/files/backup_migrate" _reown_own_here "${_o}" \
    ./manual ./scheduled
  _reown_own_here -R "${_o}" ./config
}

### While the box is armed for the nginx link check (linkguard), a link
### inside the account is made its target owner's wherever this run handed
### something over, so the check does not refuse it until the night: the
### site's own tree on every run, a store right after its daily hand-over.
### Not a store while the nightly runs, whose own pass covers every store
### when it ends.
_link_guard_tree() {
  if [ -n "${1}" ] && [ -e "/etc/boa/control/linkguard-arm.ready.txt" ] \
    && [ -e "/opt/local/bin/linkguard" ]; then
    bash /opt/local/bin/linkguard fix --tree="${1}" >&3 2>&1
  fi
  return 0
}

### The nightly runs while its marker names a live owl.sh, as owl.sh itself
### tests it: a marker a killed nightly left names none, and its stores are
### no longer covered by the night's own pass. A marker with no pid is the
### account loop's touch after clear.sh swept an idle one: still running.
_night_running() {
  local _p
  [ -e /run/daily-fix.pid ] || return 1
  _p=$( { tr -dc '0-9' < /run/daily-fix.pid; } 2> /dev/null )
  [ -n "${_p}" ] || return 0
  kill -0 "${_p}" 2> /dev/null \
    && grep -q "owl.sh" "/proc/${_p}/cmdline" 2> /dev/null
}

site_path=${1%/}
script_user=${2:-aegir}

# Parse Command Line Arguments
while [ "$#" -gt 0 ]; do
  case "$1" in
    --site-path=*)
        site_path="${1#*=}"
        ;;
    --script-user=*)
        script_user="${1#*=}"
        ;;
    --web-group=*)
        # Accepted for the callers that pass it, never used: the web group
        # is derived from the site's account below.
        ;;
    --help) print_help;;
    *)
      printf "Error: Invalid argument, run --help for valid arguments.\n"
      exit 1
  esac
  shift
done

### Resolve the caller-supplied path ONCE, before any check or operation reads
### it: every branch below re-walks the raw argument, and sites/ is 02771 on
### tenant codebases, so the tenant owns the name it was handed and could
### re-point it between _validate_path_prefix and the chowns.
if [ -n "${site_path}" ] && [ -e "${site_path}" ]; then
  site_path=$(_path_real "${site_path}" 2>/dev/null) || site_path=""
fi

# --- Grav 2 site capsule -----------------------------------------------------
# A capsule is a full Grav install at sites/<uri>/ with no settings.php;
# detect it positively and run the capsule ownership model instead of
# refusing (union seam: further foreign-CMS branches join here the same way).
if [ -n "${site_path}" ] \
  && [ -f "${site_path}/bin/grav" ] \
  && [ -f "${site_path}/system/defines.php" ] \
  && [ ! -f "${site_path}/settings.php" ]; then
  if [ -z "${script_user}" ] \
    || [[ $(id -un "${script_user}" 2> /dev/null) != "${script_user}" ]]; then
    printf "Error: Please provide a valid user.\n"
    exit 1
  fi
  _validate_path_prefix "${site_path}"
  _own_uids_or_leave
  _code_group=$(_acct_group "${site_path}")
  _wg=$(_site_web_group "${site_path}")
  # Capsule ownership model (spike-proven): code <user>:<account group>; the
  # writable set <user>:<web group> so FPM writes via GROUP (version-flip-immune).
  # Runs inside the real site directory (_in_pinned_dir), and the owner and
  # group stay one quoted argument.
  printf "Setting Grav ownership of %s to: user => %s group => %s\n" "${site_path//[[:cntrl:]]/?}" "${script_user}" "${_code_group}"
  _owners_left_note "$(_in_pinned_dir "${site_path}" _grav_site_own_here)"
  _link_guard_tree "${site_path}"
  echo "Done setting proper ownership of files and directories (Grav site)."
  exit 0
fi

# --- Textpattern multisite site -----------------------------------------------
# A TXP site is sites/<uri>/{admin,private,public} with no settings.php; detect
# it positively and run the TXP ownership model instead of refusing (union seam
# shared with the Grav branch above; further foreign CMSes join the same way).
if [ -n "${site_path}" ] \
  && [ -f "${site_path}/public/index.php" ] \
  && [ -f "${site_path}/public/css.php" ] \
  && [ -d "${site_path}/admin" ] \
  && [ ! -f "${site_path}/settings.php" ]; then
  if [ -z "${script_user}" ] \
    || [[ $(id -un "${script_user}" 2> /dev/null) != "${script_user}" ]]; then
    printf "Error: Please provide a valid user.\n"
    exit 1
  fi
  _validate_path_prefix "${site_path}"
  _own_uids_or_leave
  _code_group=$(_acct_group "${site_path}")
  _wg=$(_site_web_group "${site_path}")
  # Code <user>:<account group>; the writable set and the credential store
  # <user>:<web group> so FPM reaches them via GROUP (version-flip-immune: a
  # box-default PHP bump changes the pool USER, never its group).
  # The walk (_reown_own_here) leaves the four load-bearing admin symlinks as
  # they are and never follows them into the shared core.
  # Runs inside the real site directory (_in_pinned_dir), and the owner and
  # group stay one quoted argument.
  printf "Setting Textpattern ownership of %s to: user => %s group => %s\n" "${site_path//[[:cntrl:]]/?}" "${script_user}" "${_code_group}"
  _owners_left_note "$(_in_pinned_dir "${site_path}" _txp_site_own_here)"
  _link_guard_tree "${site_path}"
  echo "Done setting proper ownership of files and directories (Textpattern site)."
  exit 0
fi

if [ -z "${site_path}" ] || [ ! -f "${site_path}/settings.php" ]; then
  printf "Error: Please provide a valid Drupal site directory.\n"
  exit 1
fi

if [ -z "${script_user}" ] \
  || [[ $(id -un "${script_user}" 2> /dev/null) != "${script_user}" ]]; then
  printf "Error: Please provide a valid user.\n"
  exit 1
fi

_validate_path_prefix "${site_path}"
_own_uids_or_leave
_code_group=$(_acct_group "${site_path}")
_wg=$(_site_web_group "${site_path}")

### modules, themes and libraries are names the tenant can plant: it can create
### the site dir itself under the group-writable sites/ (02771), and the
### site-level code dirs are 02775 group users. The rm below, the cp -a
### destination and the globs walk THROUGH them, while chown -h protects only
### the final component. None is ever legitimately a symlink at site level.
for _d in modules themes libraries; do
  if [ -L "${site_path}/${_d}" ]; then
    printf "Error: %s is a symlink in %s; refusing.\n" "${_d//[[:cntrl:]]/?}" "${site_path//[[:cntrl:]]/?}" >&2
    exit 1
  fi
done

### Every act below runs inside a directory entered for real
### (_in_pinned_dir) and names only ./entries there; refuse now when the
### site directory itself cannot be entered as resolved.
if ! _in_pinned_dir "${site_path}" true; then
  printf "Error: %s is not a real directory; refusing.\n" "${site_path//[[:cntrl:]]/?}" >&2
  exit 1
fi

### Nothing is made or removed in the site directory, its modules or its
### libraries while that place is another user's (_in_ours_here): the walks
### below refuse such a place, so the old marker, the services files and
### libraries/ must not be written there first.
if [ -e "${site_path}/libraries/ownership-fixed.pid" ]; then
  _in_pinned_dir "${site_path}/libraries" \
    _in_ours_here rm -f -- ./ownership-fixed.pid
fi

_TODAY=$(date +%y%m%d)
_TODAY=${_TODAY//[^0-9]/}

### Read and written only inside the real directories (_copy_new_here).
if [ -e "${site_path}/../sites/default/default.services.yml" ]; then
  if [ ! -e "${site_path}/modules/default.services.yml" ]; then
    _in_pinned_dir "${site_path}/modules" _in_ours_here \
      _copy_new_here "${site_path%/*}/sites/default" default.services.yml
  fi
fi
if [ -e "${site_path}/modules/services.yml" ] && [ ! -e "${site_path}/services.yml" ]; then
  _in_pinned_dir "${site_path}" _in_ours_here \
    ln -sfn "${site_path}/modules/services.yml" ./services.yml
fi

printf 'Setting ownership of key files and directories inside %s to: user => %s group => %s\n' "${site_path//[[:cntrl:]]/?}" "${script_user}" "${_code_group}"
if [ ! -e "${site_path}/libraries" ]; then
  _in_pinned_dir "${site_path}" _in_ours_here mkdir ./libraries
fi
### What the walks leave as another user's, by dev:ino, for one Notice.
_LEFT=$(_in_pinned_dir "${site_path}" _site_own_here 2> /dev/null)

### files/ and private/ are LEGITIMATELY symlinks into the per-account static
### store, and chown -h protects only the final name, so a path through such
### a link goes wherever it points. Each store is resolved once, accepted
### only inside this account's own store root, and handed over from inside
### the resolved directory, entered for real.
_files_dir=$(_store_dir "${site_path}/files") || _files_dir=""
_priv_dir=$(_store_dir "${site_path}/private") || _priv_dir=""
if [ -z "${_files_dir}" ] && [ -e "${site_path}/files" ]; then
  printf "Notice: %s is not this account's own files store; skipping.\n" \
    "${site_path//[[:cntrl:]]/?}/files" >&2
fi

if [ -n "${_files_dir}" ] \
  && [ ! -e "${_files_dir}/ownership-fixed-${_TODAY}.pid" ]; then
  _LEFT="${_LEFT}"$'\n'"$(_in_pinned_dir "${_files_dir}" _files_own_here 2> /dev/null)"
  ### private - site level
  if [ -n "${_priv_dir}" ]; then
    _LEFT="${_LEFT}"$'\n'"$(_in_pinned_dir "${_priv_dir}" _priv_own_here 2> /dev/null)"
  fi
  if ! _night_running; then
    _link_guard_tree "${_files_dir}"
    _link_guard_tree "${_priv_dir}"
  fi
fi
_owners_left_note "${_LEFT}"
_link_guard_tree "${site_path}"

echo "Done setting proper ownership of site files and directories."
