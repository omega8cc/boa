#!/bin/bash

###
### 20-sites.sh -- per-site (per-vhost) maintenance procedures for one Octopus
### account, plus the per-site loop driver _daily_process. Part of the owl.sh/night
### split; SOURCED by the per-account worker 10-account.sh, which drives the
### _daily_process loop for its account.
###
### Reads the per-run / per-account / per-site context (_NOW, _DOW, _O_CONTRIB*,
### _MODULES_*, the _usEr/_HM_U/_Dom/_Dir/_Plr loop vars, etc.) and the shared
### helpers in night.inc.sh (drush8 wrappers, chattr, load, pure helpers,
### _apt_clean_update, _if_gen_goaccess).
###
# shellcheck disable=SC1091
[ -r "/var/xdrago/night/night.inc.sh" ] && . /var/xdrago/night/night.inc.sh

### Same fNN skew: a night.inc.sh older than this file has no _path_real;
### an undefined function returns 127, read below as a path that is not
### there, so every site would be skipped. Carry the library body.
if ! declare -F _path_real > /dev/null 2>&1; then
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
fi

### Same fNN skew as the fallbacks below: this file can land ahead of a
### night.inc.sh that has no _acct_group; an undefined function returns 127
### with empty output, and `chown user:` then resets the group to the user's
### login group instead of the derived one. Carry the library body as the
### fallback.
if ! declare -F _acct_group > /dev/null 2>&1; then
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
fi
### The web-group helpers, for the same skew: every web-path writer below
### derives the group through them.
if ! declare -F _web_group_state > /dev/null 2>&1; then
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
fi

### night.inc.sh carries its own fNN serial and is fetched separately, so a box
### can briefly hold this file alongside an older library that predates the
### symlink guards. An undefined function returns 127 and, with no set -e here,
### execution simply continues -- which would let every _desymlink_planted call
### below silently no-op and reopen the vector it exists to close. Define a
### fallback only when the library did not supply one; the body mirrors
### night.inc.sh deliberately (see the master/satellite mirror rule). The
### seeding helpers need no such fallback: absent, _reseed_ctrl_ini simply does
### not seed, which degrades maintenance without writing anything unsafe.
if ! declare -F _desymlink_planted > /dev/null 2>&1; then
  _desymlink_planted() {
    local _p
    for _p in "$@"; do
      [ -L "${_p}" ] && rm -f "${_p}" &> /dev/null
    done
  }
fi

### The path a group derives from: where $1 physically resolves -- the path
### the checks validated -- never its text. The text comes from an alias the
### account writes, and ".." after a link in the account's own tree resolves
### inside the account while the text names another one. Printed as given
### when it does not resolve (the checks refuse it anyway).
_night_phys() {
  _path_real "${1}" 2> /dev/null || printf '%s\n' "${1}"
}

### Gate for the alias-derived per-site paths (_Dir, _Plr and their ghost-loop
### twins) before any root op walks them: never a symlink, and resolving
### under this account root -- or under the shared /data/all|/data/disk/all
### platform store a legacy instance may still host sites on, which the
### account anchor alone would silently drop from the whole nightly pass.
### An absent path passes, like _validate_ctrl_dir (the ghost legs need it).
_validate_loop_dir() {
  local _resolved _anchor
  [ -L "$1" ] && return 1
  [ -e "$1" ] || return 0
  [ -d "$1" ] || return 1
  _resolved=$(_path_real "$1" 2>/dev/null) || return 1
  _anchor=$(_path_real "${_usEr}" 2>/dev/null) || return 1
  case "${_resolved}/" in
    "${_anchor}"/*|/data/all/*|/data/disk/all/*) return 0 ;;
  esac
  return 1
}

### The walks of the permissions pass over a platform and a site (the
### platform tree, the site's directory, its files and private stores) hand
### over and set modes only on what root or the site's account's own
### identities own, and on nothing below a directory another user owns: the
### account's identities can rename into their trees what another account
### left group-writable, a whole directory with everything in it, and that
### keeps its owner and modes. Another account's store reached through a
### share is that account's own pass's to set. The identity set as
### satellite.sh.inc and night/10-account.sh read it (one text in each):
### root's own (0) and the uid of every passwd name oN and oN.<name> (its
### .ftp login, its client sub-accounts and their -dev logins, its PHP-FPM
### users oN.web and oN.<ver>.web); status 1, and nothing, unless the
### account itself is in passwd. A uid no passwd entry names counts as the
### account's own in the walkers below, whether root recorded it as one of
### the account's removed identities (/data/conf/acct-uids/<oN>.gone) or not:
### they hand over and set site files, not the control files root reads as
### the account's settings, whose hand-overs (the ltd worker, the Octopus
### upgrade) take only recorded ones.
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
### _validate_ctrl_dir is used below as a "continue" gate, so an undefined
### function -- 127, i.e. false -- would skip EVERY site on a box whose
### library is briefly behind this file. Fail-open is not an option either
### (that reopens the vector), so carry the real body as the fallback; it
### needs nothing but _path_real and _usEr. Mirrors night.inc.sh deliberately.
if ! declare -F _validate_ctrl_dir > /dev/null 2>&1; then
  _validate_ctrl_dir() {
    local _resolved _anchor
    [ -L "$1" ] && return 1
    [ -e "$1" ] || return 0
    [ -d "$1" ] || return 1
    _resolved=$(_path_real "$1" 2>/dev/null) || return 1
    _anchor=$(_path_real "${_usEr}" 2>/dev/null) || return 1
    case "${_resolved}/" in
      "${_anchor}"/*)
        return 0
        ;;
      *)
        return 1
        ;;
    esac
  }
fi

### The test for the platform of static copies: without it the ghost sweep below
### would take that platform for a broken one. Mirrors night.inc.sh deliberately.
if ! declare -F _is_static_copies_root > /dev/null 2>&1; then
  _is_static_copies_root() {
    local _r="${1%/}" _u
    [ "${_r##*/}" = "static-copies" ] && [ -n "${_usEr}" ] || return 1
    [ -d "${_r}" ] && [ ! -L "${_r}" ] || return 1
    _u=$(_path_real "${_usEr}" 2>/dev/null) || return 1
    [ -n "${_u}" ] \
      && [ "$(_path_real "${_r}" 2>/dev/null)" = "${_u}/static-copies" ] || return 1
    [ -f "${_r}/boa-static-copies.info" ] \
      && [ ! -L "${_r}/boa-static-copies.info" ] || return 1
    [ ! -e "${_r}/index.php" ] && [ ! -e "${_r}/core" ]
  }
fi
### The Grav/Textpattern root test and its heal ride the same skew: with an
### older library the test would read false everywhere (127) and every INI leg
### below would keep seeding foreign trees, while a missing heal would leave
### what earlier releases seeded. Carry both library bodies; they mirror
### night.inc.sh deliberately.
if ! declare -F _is_foreign_cms_root > /dev/null 2>&1; then
  _is_foreign_cms_root() {
    local _r="${1%/}"
    [ -n "${_r}" ] && [ -d "${_r}" ] && [ ! -L "${_r}" ] || return 1
    _is_static_copies_root "${_r}" && return 0
    [ -f "${_r}/index.php" ] || return 1
    [ -e "${_r}/core" ] && return 1
    [ -e "${_r}/modules/system/system.module" ] && return 1
    [ -e "${_r}/includes/bootstrap.inc" ] && return 1
    if [ -f "${_r}/bin/grav" ] && [ -f "${_r}/system/defines.php" ]; then
      return 0
    fi
    if [ -f "${_r}/css.php" ] \
      && [ -f "${_r}/textpattern/index.php" ] \
      && [ -f "${_r}/textpattern/lib/constants.php" ] \
      && [ ! -e "${_r}/autoload.php" ]; then
      return 0
    fi
    return 1
  }
fi
if ! declare -F _heal_foreign_cms_ctrl_ini > /dev/null 2>&1; then
  _heal_foreign_cms_ctrl_ini() {
    local _md="$1" _n="$2" _rmd _rus
    [ -n "${_md}" ] || return 0
    [ -L "${_md}" ] && return 0
    [ -d "${_md}" ] || return 0
    _rmd=$(_path_real "${_md}" 2>/dev/null) || return 0
    _rus=$(_path_real "${_usEr}" 2>/dev/null) || return 0
    case "${_rmd}/" in
      "${_rus}"/*) : ;;
      *) return 0 ;;
    esac
    (
      cd -P -- "${_rmd}" 2>/dev/null || exit 0
      [ "$(/bin/pwd -P)" = "${_rmd}" ] || exit 0
      if [ -n "${_n}" ]; then
        for _f in "default.${_n}" "${_n}"; do
          if [ -L "./${_f}" ] || [ -f "./${_f}" ]; then
            rm -f -- "./${_f}" \
              && echo "Foreign-CMS control INI removed: ${_rmd}/${_f}"
          fi
        done
      fi
      cd -P .. 2>/dev/null || exit 0
      [ "$(/bin/pwd -P)" = "${_rmd%/*}" ] || exit 0
      rmdir -- "${_rmd##*/}" 2>/dev/null \
        && echo "Foreign-CMS empty dir removed: ${_rmd}"
    )
    return 0
  }
fi

### Same delivery hazard, opposite failure direction: every "_provision_running
### && return" below BAILS OUT when a Provision task is running, so a missing
### function -- 127, i.e. false -- reads as "nothing running" and the cleanup
### walks straight through a live task. Deliberately the BROAD substring form,
### not a copy of the anchored library body: this runs only on a box whose
### library is briefly behind, where over-matching merely skips a cleanup (the
### safe direction) and where mirroring a two-pattern regex would be the drift
### risk the anchored version exists to avoid. A stub claiming a task is always
### running would disable every nightly cleanup on such a box instead.
if ! declare -F _provision_running > /dev/null 2>&1; then
  _provision_running() {
    pgrep -f provision > /dev/null 2>&1
  }
fi

### The control/ gate, the night.inc.sh bodies carried for the same skew,
### defined only when the library lacks them.
if [ -z "${_ACCT_CTRL_OWN_PL:-}" ]; then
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
fi
# 0 when the account $1's control/ is its own as _ACCT_CTRL_OWN_PL judges it
# (or it has none); otherwise why not on stdout, status 1. A run that acts
# on what control/ says leaves the account as it is when it is not.
if ! declare -F _acct_ctrl_own > /dev/null 2>&1; then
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
fi
# The account's control/ judged once a run and account (_acct_ctrl_own):
# _ctrl_has is 0 when the name $1 is in it and it is the account's own,
# _ctrl_foreign is 0 when it is not the account's own. A marker in a
# control/ another account put there reads as not there.
if ! declare -F _ctrl_judge > /dev/null 2>&1; then
  _ctrl_judge() {
    [ "${_CTRL_JUDGED_FOR:-}" = "${_usEr}" ] && return 0
    _CTRL_JUDGED_FOR="${_usEr}"
    _CTRL_OWN=YES
    _CTRL_WHY=$(_acct_ctrl_own "${_usEr##*/}") || _CTRL_OWN=NO
    return 0
  }
fi
if ! declare -F _ctrl_has > /dev/null 2>&1; then
  _ctrl_has() {
    _ctrl_judge
    [ "${_CTRL_OWN}" = "YES" ] && [ -e "${_usEr}/static/control/${1}" ]
  }
fi
if ! declare -F _ctrl_foreign > /dev/null 2>&1; then
  _ctrl_foreign() {
    _ctrl_judge
    [ "${_CTRL_OWN}" = "NO" ]
  }
fi

### An account owns its static/control, and oN owns the rest of its
### /data/disk/oN (log/, .drush/, config/, tools/, .tmp/, undo/), so any name
### there can be a link or a FIFO, and any directory on the way can itself be
### a link. Root reads and writes those names only through the helpers below.
### The first four are the helper.sh.inc bodies (the night family never
### sources that file), carried unless the library already supplies them.
if ! declare -F _acct_in_real_dir > /dev/null 2>&1; then
  # Run "$@" inside the real directory $1, never one reached through a link
  # an account planted on the way. Below /home and /data/disk (root's) every
  # name on the path must be a real directory; elsewhere the last name is
  # checked against its resolved parent. Once entered, ./name stays in that
  # directory whatever is swapped.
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
fi
if ! declare -F _acct_read_here > /dev/null 2>&1; then
  # ./$1 in the current (pinned) directory: never through a link, never
  # blocked on a FIFO, at most 1 MiB. Empty for anything else.
  _acct_read_here() {
    timeout 10 dd if="./${1}" iflag=nofollow,nonblock,fullblock \
      bs=1048576 count=1 status=none 2> /dev/null
  }
fi
if ! declare -F _acct_read_in > /dev/null 2>&1; then
  # $2 in the real directory $1, read as _acct_read_here reads it.
  _acct_read_in() {
    _acct_in_real_dir "${1}" _acct_read_here "${2}"
  }
fi
if ! declare -F _acct_put_here > /dev/null 2>&1; then
  # ./$1 in the current (pinned) directory with the content $2 (0644): a
  # fresh file created exclusively, then renamed over the name, so a link or
  # a FIFO put at the name is replaced, never followed or opened, and a
  # reader never finds the name missing.
  _acct_put_here() {
    local _t="./.${1}.put.$$.${RANDOM}"
    rm -f -- "${_t}"
    ( umask 022
      printf '%s\n' "${2}" | dd of="${_t}" conv=excl status=none 2> /dev/null ) \
      && mv -f -T -- "${_t}" "./${1}" && return 0
    rm -f -- "${_t}"
    return 1
  }
fi
### The root-only staging dir under the account root, entered for real and
### checked root:root 0700 there before "$@" runs inside it (night.inc.sh
### carries the same bodies; an older library has none).
if ! declare -F _ctrl_in_stage_dir > /dev/null 2>&1; then
  _ctrl_stage_here() {
    local _h _st
    _h="$(/bin/pwd -P)/.boa-ctrl"
    [ -L ./.boa-ctrl ] && rm -f -- ./.boa-ctrl
    [ -d ./.boa-ctrl ] || mkdir ./.boa-ctrl 2> /dev/null
    cd -P -- ./.boa-ctrl 2> /dev/null && [ "$(/bin/pwd -P)" = "${_h}" ] || return 1
    chown root:root . 2> /dev/null && chmod 0700 . 2> /dev/null || return 1
    # root's, and nobody else's to enter or write
    _st=$(stat -c '%u %a' . 2> /dev/null)
    [ "${_st%% *}" = "0" ] && [[ "${_st##* }" =~ ^[0-7]+$ ]] \
      && (( (8#${_st##* } & 8#077) == 0 )) || return 1
    "$@"
  }
  _ctrl_in_stage_dir() {
    [ -n "${_usEr}" ] || return 1
    _acct_in_real_dir "${_usEr}" _ctrl_stage_here "$@"
  }
fi

### ./$1 of the current (pinned) directory as text: status 1, and nothing,
### unless it is a regular file; read as _acct_read_here reads it.
_acct_read_plain_here() {
  [ -f "./${1}" ] && [ ! -L "./${1}" ] || return 1
  _acct_read_here "${1}"
}
### The consecutive-ghost counters (night.inc.sh documents them), kept by
### NAME inside the real log/ctrl. Defined here whatever the library holds:
### an older library's _ghost_seen_enough takes a path and acts on it.
_ghost_seen_enough_acct() {
  local _n
  _acct_in_real_dir "${_usEr}/log" mkdir -p ./ctrl 2> /dev/null
  _n=$(_acct_in_real_dir "${_usEr}/log/ctrl" _acct_read_plain_here "${1}" \
    | head -c 32)
  _n="${_n//[^0-9]/}"
  _n="${_n:0:9}"
  _n=$(( 10#${_n:-0} + 1 ))
  _acct_in_real_dir "${_usEr}/log/ctrl" _acct_put_here "${1}" "${_n}" \
    || return 1
  [ "${_n}" -ge "${2:-2}" ]
}
_ghost_seen_reset_acct() {
  _acct_in_real_dir "${_usEr}/log/ctrl" rm -f -- "./${1}" 2> /dev/null
  return 0
}

### A build of the control panel's Add platform form writes
### .<folder>.unfinished-build beside the folder it builds into and removes
### it once the build ends. While that marker stands beside the folder an
### alias builds into, and the alias root lies in that folder, the folder is
### the platform's leftover: the platform's Delete removes the two only
### through its alias, so the alias stays. $1 is the alias text, $2 its root;
### prints the folder. One text wherever it is defined.
_ghost_unfinished_build() {
  local _gk _gp _gm
  for _gk in composer_project_path composer_git_path git_repository_path; do
    _gp=$(printf '%s\n' "$1" \
      | sed -n "s/^[[:space:]]*'${_gk}' => '\([^']*\)',[[:space:]]*\$/\1/p" \
      | head -n 1)
    _gp="${_gp%/}"
    case "${_gp}" in
      /*/*) ;;
      *) continue ;;
    esac
    case "${_gp}/" in
      */../*|*/./*) continue ;;
    esac
    case "${2%/}/" in
      "${_gp}"/*) ;;
      *) continue ;;
    esac
    _gm="${_gp%/*}/.${_gp##*/}.unfinished-build"
    if [ -d "${_gp}" ] && [ ! -L "${_gp}" ] \
      && [ -f "${_gm}" ] && [ ! -L "${_gm}" ]; then
      printf '%s\n' "${_gp}"
      return 0
    fi
  done
  return 1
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

### A mode set on names in a directory the account can write, never through
### a link: each name is opened without following one and without blocking
### on a FIFO, checked to be the expected type and changed through the open
### handle (fchmod). Run it inside the pinned directory: O_NOFOLLOW covers
### the last name only. Args: f|d (regular file or directory), the mode
### (octal), the names.
# A directory keeps its set-user-ID and set-group-ID bits unless the mode has
# five digits (02775, 00755), as chmod(1) does with a numeric mode.
# A regular file is changed only while it has a single link: a hard link put
# at a name (or anywhere in a walked tree) is left alone, so the mode never
# reaches the file it names.
### The subtrees of a files store nginx never serves (a case-insensitive
### prefix after any files/), as find -iregex patterns relative to the walk's
### start, POSIX extended: every find that reads them sets -regextype
### posix-extended first (GNU find's default syntax reads the parentheses
### and bars as plain characters, and would match nothing).
_NIGHT_DENIED_RE='\./(civicrm/(configandlog|custom|upload|templates_c)|backup_migrate|config_)[^/]*|.*/files/(civicrm/(configandlog|custom|upload|templates_c)|backup_migrate|config_)[^/]*'
### The same subtrees for a walk that starts above the stores (a platform
### root): only below a files/ there, never a ./config_* or ./backup_migrate
### of the platform itself. The second alternative of the pattern above.
_NIGHT_DENIED_SUB_RE='.*/files/(civicrm/(configandlog|custom|upload|templates_c)|backup_migrate|config_)[^/]*'
_NIGHT_FCHMOD_PL='use Fcntl;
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
_chmod_nofollow_here() {
  # $1 = f|d, $2 = mode, the rest = names in the current (pinned) directory
  local _t="${1}" _m="${2}"
  shift 2
  [ "$#" -gt 0 ] || return 0
  perl -e "${_NIGHT_FCHMOD_PL}" "${_t}" "${_m}" "$@" 2> /dev/null
}

### An owner set on names in a directory the account can write, never by
### name: each name is opened without following a link and without blocking
### on a FIFO, and a directory, or a regular file with a single link, is
### changed through the open handle (fchown). A hard-linked file, a link, a
### FIFO or a socket is left alone, so a hard link put at a name (or anywhere
### in a walked tree) never hands over the file it names; only the link check
### reads a link's owner. Args: uid, gid (numbers; -1 keeps that id), names.
_ACCT_REOWN_PL='use Fcntl; my ($u, $g, @f) = @ARGV; for my $f (@f) { sysopen(my $h, $f, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or next; my @s = stat($h); chown($u, $g, $h) if @s && (-d _ || (-f _ && $s[3] == 1)); close($h); } exit 0'
### $1 (owner or owner:group, as chown takes it) as the numbers "uid gid",
### -1 for a group not named; status 1, and nothing, when a name does not
### resolve to a number.
_night_ids() {
  local _u _g=-1
  _u=$(id -u -- "${1%%:*}" 2> /dev/null)
  [[ "${_u}" =~ ^[0-9]+$ ]] || return 1
  if [[ "${1}" == *:* ]]; then
    _g=$(getent group "${1#*:}" 2> /dev/null | cut -d: -f3)
    [[ "${_g}" =~ ^[0-9]+$ ]] || return 1
  fi
  printf '%s %s\n' "${_u}" "${_g}"
}
### The names after $1 in the current (pinned) directory handed to $1
### (owner or owner:group) through _ACCT_REOWN_PL.
_reown_here() {
  local _ids _u _g
  _ids=$(_night_ids "${1}") || return 0
  read -r _u _g <<< "${_ids}"
  shift
  [ "$#" -gt 0 ] || return 0
  perl -e "${_ACCT_REOWN_PL}" "${_u}" "${_g}" "$@" 2> /dev/null
  return 0
}
### The trees after $1 (start points in the current, pinned directory)
### handed to $1 the same way, as chown -R handed them: find walks without
### following a link, at the top or below, and each entry is changed from
### inside the directory walked.
_reown_tree_here() {
  local _ids _u _g
  _ids=$(_night_ids "${1}") || return 0
  read -r _u _g <<< "${_ids}"
  shift
  [ "$#" -gt 0 ] || return 0
  env PATH=/usr/local/bin:/usr/bin:/bin find "$@" \( -type d -o -type f \) \
    -execdir perl -e "${_ACCT_REOWN_PL}" "${_u}" "${_g}" {} + &> /dev/null
  return 0
}

### As _NIGHT_FCHMOD_PL, given first the uids it acts for (_acct_walk_uids):
### a name another named uid owns keeps its mode and is printed (dev:ino),
### and nothing is changed unless the current directory and every directory
### above it, up to /, are owned by those uids, read through '..' from where
### find stands. Given . as a name, a directory another uid owns above the
### place is printed when it is refused; status 1 when it is. A list with
### '-' first (the Verify fixers' deny list) names the uids it never acts
### for.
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
### As _SAT_CHMOD_OWN_PL, given after the mode a gid and a comma list of
### gids: a name one of the listed uids but root's owns in one of those gids
### is handed to that gid through its handle before its mode is set (a files
### store's walk: what the account's identities made there in the account's
### own group, or users, goes to the store's web group).
_NIGHT_CHMOD_GRP_PL='use Fcntl;
my ($o, $t, $ms, $to, $fl) = splice(@ARGV, 0, 5);
my %own = map { $_ => 1 } grep { /^[0-9]+$/ } split(/,/, $o);
my %ids = map { $_ => 1 } grep { /^[1-9][0-9]*$/ } split(/,/, $o);
my %from = map { $_ => 1 } grep { /^[1-9][0-9]*$/ } split(/,/, $fl);
%from = () unless $to =~ /^[1-9][0-9]*$/;
sub own { my $u = shift; unless (exists $own{$u}) { local $! = 0; $own{$u} = defined(getpwuid($u)) ? 0 : ($! == 0 || $!{ENOENT} || $!{ESRCH} || $!{EBADF} || $!{EPERM}) ? 1 : 0; } return $own{$u}; }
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
  } elsif (@s && (($t eq "f" && -f _ && $s[3] == 1) || ($t eq "d" && -d _))) {
    chown(-1, $to, $h) if $ids{$s[4]} && $from{$s[5]};
    chmod($t eq "d" ? $m | ($s[2] & $k) : $m, $h);
  }
  close($h);
}
exit 0;'
### As _ACCT_REOWN_PL, the same way: the uids, then the uid and gid to hand
### each name to. A gid given with a + first keeps the group write of what
### is handed over, as the ownership fixers' -W does; no caller here gives one.
### A list with '=' first takes a uid no passwd entry names only when it is
### listed (the control folder's hand-overs); no caller here gives one.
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
### Root's removals in the account's trees, run inside the directory they act
### in (op h: each name given removed unless it is a directory; r: removed, a
### directory depth first): only what the uids given second own, or a uid no
### passwd entry names, and nothing below a directory another named uid owns,
### nor anything unless the current directory and every one above it, up to
### /, are owned by those uids. Prints dev:ino of each entry left; one text
### with night/10-account.sh's.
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
### What the walks below leave for another owner, by dev:ino, kept in root's
### /run while the pass is on a site (its platform's legs, when they run for
### it, included) and said on one NOTE line for it, each entry counted once
### (_perm_left_note).
_perm_left_open() {
  _PERM_LEFT_F="/run/night-perm-left-${_usEr##*/}"
  : > "${_PERM_LEFT_F}" 2> /dev/null || _PERM_LEFT_F=""
}
_perm_left_add() {
  [ -n "${_PERM_LEFT_F:-}" ] && [ -n "${1}" ] || return 0
  printf '%s\n' "${1}" >> "${_PERM_LEFT_F}" 2> /dev/null
  return 0
}
_perm_left_note() {
  local _n
  [ -n "${_PERM_LEFT_F:-}" ] || return 0
  _n=$(grep -E '^[0-9]+:[0-9]+$' "${_PERM_LEFT_F}" 2> /dev/null | sort -u | grep -c .)
  rm -f -- "${_PERM_LEFT_F}"
  _PERM_LEFT_F=""
  [[ "${_n}" =~ ^[1-9][0-9]*$ ]] || return 0
  echo "NOTE: ${1}: ${2:-the permissions pass} left ${_n} entries owned by another user as they were"
}
### The names after $2 in the current (pinned) directory handed to $2 (owner
### or owner:group) through _SAT_REOWN_OWN_PL with the uids $1; status 1 when
### the directory is below one another user owns (given ., that one noted).
_night_reown_own_here() {
  local _o="${1}" _ids _u _g _x _rc
  _ids=$(_night_ids "${2}") || return 0
  read -r _u _g <<< "${_ids}"
  shift 2
  [ -n "${_o}" ] && [ "$#" -gt 0 ] || return 0
  _x=$(perl -e "${_SAT_REOWN_OWN_PL}" -- "${_o}" "${_u}" "${_g}" "$@" 2> /dev/null)
  _rc=$?
  _perm_left_add "${_x}"
  return "${_rc}"
}
### The trees after $2 (start points in the current, pinned directory) handed
### to $2 the same way, as _reown_tree_here walks them, each entry from
### inside the directory walked. find hands the walker only what it has
### something to do with, so a tree already handed over starts no perl: an
### entry not at that owner (and group, when one is named), which covers
### every entry another user owns, still left and counted by the walker;
### and a regular file with a set-ID bit, which a chown takes off even
### when the file is at that owner already.
_night_reown_own_tree_here() {
  local _o="${1}" _ids _u _g _x _off
  _ids=$(_night_ids "${2}") || return 0
  read -r _u _g <<< "${_ids}"
  shift 2
  [ -n "${_o}" ] && [ "$#" -gt 0 ] || return 0
  _off=(! -uid "${_u}")
  if [[ "${_g}" != "-1" ]]; then
    _off=(\( ! -uid "${_u}" -o ! -gid "${_g}" \))
  fi
  _x=$(env PATH=/usr/local/bin:/usr/bin:/bin find "$@" \( -type d -o -type f \) \
    \( "${_off[@]}" -o -type f \( -perm -4000 -o -perm -2000 \) \) \
    -execdir perl -e "${_SAT_REOWN_OWN_PL}" -- "${_o}" "${_u}" "${_g}" {} + 2> /dev/null)
  _perm_left_add "${_x}"
  return 0
}
### The hand-over walks (the lock and unlock.info legs): the trees after $2
### handed to $2 as _night_reown_own_tree_here walks them, logging one line
### per walked root when a regular file with more than one link kept its old
### owner (_SAT_REOWN_OWN_PL leaves it alone): the count and the first. The
### walk's own find writes those names to a temp file in root's /run
### (-fprint0), so the report adds no second pass over the tree; without that
### file the walk runs unreported. Only a file not already at the target
### owner (and group, when one is named) is written: one already there lost
### nothing to being left alone. The walker gets the entries that test
### passes and the set-ID regular files, as in _night_reown_own_tree_here.
_night_handover_own_here() {
  local _o="${1}" _w="${2}" _ids _u _g _tmp _n _x _first _here _off
  _ids=$(_night_ids "${_w}") || return 0
  read -r _u _g <<< "${_ids}"
  shift 2
  [ -n "${_o}" ] && [ "$#" -gt 0 ] || return 0
  _tmp=$(mktemp /run/.night-links.XXXXXX 2> /dev/null) || _tmp=""
  if [ -z "${_tmp}" ]; then
    _night_reown_own_tree_here "${_o}" "${_w}" "$@"
    return 0
  fi
  _off=(! -uid "${_u}")
  if [[ "${_g}" != "-1" ]]; then
    _off=(\( ! -uid "${_u}" -o ! -gid "${_g}" \))
  fi
  _x=$(env PATH=/usr/local/bin:/usr/bin:/bin find "$@" \( -type d -o -type f \) \
    \( "${_off[@]}" \( -type f -links +1 -fprint0 "${_tmp}" -o -true \) \
    -o -type f \( -perm -4000 -o -perm -2000 \) \) \
    -execdir perl -e "${_SAT_REOWN_OWN_PL}" -- "${_o}" "${_u}" "${_g}" {} + 2> /dev/null)
  _perm_left_add "${_x}"
  _n=$(tr -cd '\0' < "${_tmp}" | wc -c)
  if [[ "${_n}" =~ ^[0-9]+$ ]] && [ "${_n}" -gt 0 ]; then
    _here="$(/bin/pwd -P)"
    _first=$(head -z -n 1 -- "${_tmp}" | tr -d '\0')
    _first="${_here}/${_first#./}"
    echo "SKIP: ${_n} file(s) with more than one link not handed to ${_w} in ${_here}, first: ${_first//[[:cntrl:]]/?}"
  fi
  rm -f -- "${_tmp}"
  return 0
}
### Every entry of the current (pinned) directory handed to $2 with the uids
### $1, recursively, as chown -h -R handed it: find follows no link, at the
### top or below, and each directory and single-link regular file is changed
### through its own handle; a hard-linked file is left alone and logged
### (_night_handover_own_here). The glob expands here.
_night_chown_own_all_here() {
  _night_handover_own_here "${1}" "${2}" ./*
  return 0
}
### $2 (f or d) and the mode $3 on the names after them in the current
### (pinned) directory through _SAT_CHMOD_OWN_PL with the uids $1; status 1
### when the directory is below one another user owns (given ., that one
### noted).
_night_chmod_own_here() {
  local _o="${1}" _x _rc
  shift
  [ -n "${_o}" ] && [ "$#" -gt 2 ] || return 0
  _x=$(perl -e "${_SAT_CHMOD_OWN_PL}" -- "${_o}" "$@" 2> /dev/null)
  _rc=$?
  _perm_left_add "${_x}"
  return "${_rc}"
}
### $2 (f or d) and the mode $3 on every regular file or directory the find
### start points and tests after them select (tests first), each set from
### inside the directory walked (-execdir) through _SAT_CHMOD_OWN_PL with the
### uids $1. find hands the walker only what it has something to do with,
### so a tree already at its modes starts no perl: an entry not at the mode
### (a directory under a mode of fewer than five digits is at it with any
### set-ID bits, which that mode keeps), or one whose owner is neither one of
### the uids nor a uid no passwd entry names, which the walker leaves and
### counts whatever its mode. A mode or a uid list in any other form than
### the plain one is not tested: every entry then goes to the walker.
_night_mode_own_here() {
  local _o="${1}" _t="${2}" _m="${3}" _x _i _l _at=() _in=() _off=()
  shift 3
  [ -n "${_o}" ] && [ "$#" -gt 0 ] || return 0
  if [[ "${_t}" == [df] ]] && [[ "${_m}" =~ ^([0-7]{3,4}|0[0-7]{4})$ ]] \
    && [[ "${_o}" =~ ^(0|[1-9][0-9]*)(,(0|[1-9][0-9]*))*$ ]]; then
    _at=(-perm "${_m}")
    if [[ "${_t}" == "d" ]] && [ "${#_m}" -lt 5 ]; then
      for _i in 2000 4000 6000; do
        _at+=(-o -perm "$(printf '%o' "$(( 8#${_m} | 8#${_i} ))")")
      done
    fi
    IFS=, read -r -a _l <<< "${_o}"
    for _i in "${_l[@]}"; do
      _in+=(-uid "${_i}" -o)
    done
    _off=(\( ! \( "${_at[@]}" \) -o ! \( "${_in[@]}" -nouser \) \))
  fi
  _x=$(find "$@" -type "${_t}" "${_off[@]}" \
    -execdir perl -e "${_SAT_CHMOD_OWN_PL}" -- "${_o}" "${_t}" "${_m}" {} + 2> /dev/null)
  _perm_left_add "${_x}"
  return 0
}
### As _night_mode_own_here, given after the uids ($1) the web group's gid
### ($2) and the gids it takes over ($3, a comma list): the same walk also
### hands to that gid each entry one of the uids but root's owns in one of
### those gids (_NIGHT_CHMOD_GRP_PL), so find hands the walker such an entry
### too. Without a plain gid in $2 and $3, the modes alone.
_night_mode_grp_own_here() {
  local _o="${1}" _to="${2}" _from="${3}" _t="${4}" _m="${5}" _x _i _l
  local _at=() _in=() _ui=() _gi=() _off=()
  shift 5
  [ -n "${_o}" ] && [ "$#" -gt 0 ] || return 0
  if ! [[ "${_to}" =~ ^[1-9][0-9]*$ ]] \
    || ! [[ "${_from}" =~ ^[1-9][0-9]*(,[1-9][0-9]*)*$ ]]; then
    _night_mode_own_here "${_o}" "${_t}" "${_m}" "$@"
    return 0
  fi
  if [[ "${_t}" == [df] ]] && [[ "${_m}" =~ ^([0-7]{3,4}|0[0-7]{4})$ ]] \
    && [[ "${_o}" =~ ^(0|[1-9][0-9]*)(,(0|[1-9][0-9]*))*$ ]]; then
    _at=(-perm "${_m}")
    if [[ "${_t}" == "d" ]] && [ "${#_m}" -lt 5 ]; then
      for _i in 2000 4000 6000; do
        _at+=(-o -perm "$(printf '%o' "$(( 8#${_m} | 8#${_i} ))")")
      done
    fi
    IFS=, read -r -a _l <<< "${_o}"
    for _i in "${_l[@]}"; do
      _in+=(-uid "${_i}" -o)
      [ "${_i}" = "0" ] || _ui+=(-uid "${_i}" -o)
    done
    IFS=, read -r -a _l <<< "${_from}"
    for _i in "${_l[@]}"; do
      _gi+=(-gid "${_i}" -o)
    done
    _off=(\( ! \( "${_at[@]}" \) -o ! \( "${_in[@]}" -nouser \) \
      -o \( \( "${_gi[@]}" -false \) \( "${_ui[@]}" -false \) \) \))
  fi
  _x=$(find "$@" -type "${_t}" "${_off[@]}" \
    -execdir perl -e "${_NIGHT_CHMOD_GRP_PL}" -- "${_o}" "${_t}" "${_m}" \
    "${_to}" "${_from}" {} + 2> /dev/null)
  _perm_left_add "${_x}"
  return 0
}
### Status 1 when the current (pinned) directory is another user's or below
### one (that one noted), and with no uids ($1 empty): the climb of
### _SAT_CHMOD_OWN_PL alone, which given . as a regular file sets nothing
### on a directory.
_night_place_own_here() {
  [ -n "${1}" ] || return 1
  _night_chmod_own_here "${1}" f 0644 .
}
### Every entry of the current (pinned) directory itself handed to $2 with
### the uids $1 (_night_reown_own_here), the glob expanded here.
_night_reown_own_each_here() {
  _night_reown_own_here "${1}" "${2}" ./*
  return 0
}
### The names after $1 made as directories in the current (pinned) directory
### (mkdir -p), unless it is another user's or below one: root makes nothing
### in a tree it then leaves as it is.
_night_mkdir_own_here() {
  _night_place_own_here "${1}" || return 0
  shift
  mkdir -p "$@" 2> /dev/null
  return 0
}

### Only the directories above $1 are resolved: $1 itself is taken as a name
### in its resolved parent, so a link swapped in at $1 after the test above
### fails the check once entered instead of being resolved to where it
### leads (a root chown, chmod or rm there).
_in_resolved_dir() {
  local _k="${1}" _d="${2%/}" _rd _rus
  shift 2
  [ -n "${_d}" ] && [ ! -L "${_d}" ] && [ -d "${_d}" ] || return 1
  case "${_d}" in
    /?*/?*) ;;
    *) return 1 ;;
  esac
  _rd=$(_path_real "${_d%/*}" 2> /dev/null) || return 1
  _rd="${_rd%/}/${_d##*/}"
  _rus=$(_path_real "${_usEr}" 2> /dev/null) || return 1
  case "${_rd}/" in
    "${_rus}"/?*) ;;
    /data/all/?*|/data/disk/all/?*) [ "${_k}" = "site" ] || return 1 ;;
    *) return 1 ;;
  esac
  ( cd -P -- "${_rd}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_rd}" ] && "$@" )
}

### Run "$@" inside the directory $1 as it resolves now, entered for real: $1
### is never a link itself and resolves strictly below this account root, and
### the resolved path is checked again once entered, so a name on the way
### swapped for a link afterwards is no longer on the path. For the
### alias-derived platform and site trees, which the per-site gates already
### accept through a link on the way; the account's own log/, .drush/ and
### config/ go through _acct_in_real_dir. Reads _usEr.
_acct_in_resolved_dir() {
  _in_resolved_dir acct "$@"
}
### The same for a site dir, which may also sit on the shared /data/all or
### /data/disk/all store a legacy instance still hosts sites on (the stores
### _validate_loop_dir accepts).
_site_in_resolved_dir() {
  _in_resolved_dir site "$@"
}
# ./$1 in the current (pinned) directory replaced by the exact bytes $2, only
# while ./$1 is a regular file below 1 MiB (so a bounded read saw all of it):
# a fresh file with the owner, group and read/write bits of the file it
# replaces, then renamed over the name. The temp is created, written, owned
# and moded through one handle opened O_EXCL|O_NOFOLLOW, so nothing root owns
# is ever chowned by name in a directory the account can write (a hard link
# renamed over the temp name before a chown by name would have handed
# another file to the owner of the file it replaces); a swap before the
# rename only lands a file the account could have put there itself. The mode
# keeps only the read/write bits of the file it replaces, as before.
_ACCT_PUT_PL='use Fcntl; my ($n, $u, $g, $m) = @ARGV; local $/; my $d = <STDIN>; sysopen(my $h, $n, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600) or exit 1; (print {$h} $d) or exit 1; chown($u, $g, $h) or exit 1; chmod(oct($m) & 0666, $h) or exit 1; close($h) or exit 1; exit 0'
_acct_put_same_here() {
  local _t="./.${1}.put.$$.${RANDOM}" _st _typ _uid _gid _mod _sz
  _st=$(stat -c '%F|%u|%g|%a|%s' -- "./${1}" 2> /dev/null) || return 1
  IFS='|' read -r _typ _uid _gid _mod _sz <<< "${_st}"
  case "${_typ}" in
    "regular file"|"regular empty file") ;;
    *) return 1 ;;
  esac
  [[ "${_mod}" =~ ^[0-7]+$ && "${_sz}" =~ ^[0-9]+$ ]] || return 1
  [ "${_sz}" -lt 1048576 ] || return 1
  rm -f -- "${_t}"
  if printf '%s' "${2}" \
    | perl -e "${_ACCT_PUT_PL}" "${_t}" "${_uid}" "${_gid}" "${_mod}" \
    && mv -f -T -- "${_t}" "./${1}"; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
### ./$1 edited by the sed arguments after it, as sed -i edited it (the same
### bytes: the trailing "x" keeps every newline through the substitutions),
### and put back as _acct_put_same_here puts it.
_acct_sed_same_here() {
  local _n="${1}" _c
  shift
  _c=$(_acct_read_plain_here "${_n}" && echo x) || return 1
  _c=$(printf '%s' "${_c%x}" | sed "$@"; echo x)
  _acct_put_same_here "${_n}" "${_c%x}"
}
### The lines $2 appended to ./$1 as ">>" appended them (one newline after
### the last), and put back as _acct_put_same_here puts it.
_acct_add_same_here() {
  local _c
  _c=$(_acct_read_plain_here "${1}" && echo x) || return 1
  _acct_put_same_here "${1}" "${_c%x}${2}"$'\n'
}

### The control INIs sit in tenant-writable setgid modules dirs, so an INI can
### be swapped for a link or a FIFO between any test and its use, and the dir
### itself for a link. Each is read and edited only inside its modules dir,
### entered for real (_acct_in_resolved_dir): a read is bounded and never
### follows a link or blocks on a FIFO; an edit is made in memory and lands
### as a fresh file with the INI's own owner and mode. $1 = the INI path.
_ctrl_ini_read() {
  _acct_in_resolved_dir "${1%/*}" _acct_read_plain_here "${1##*/}"
}
_ctrl_ini_sed() {
  local _f="${1}"
  shift
  _acct_in_resolved_dir "${_f%/*}" _acct_sed_same_here "${_f##*/}" "$@"
}
_ctrl_ini_add() {
  _acct_in_resolved_dir "${1%/*}" _acct_add_same_here "${1##*/}" "${2}"
}
### For the "add if missing" legs: the INI text is read once into
### _CTRL_INI_TXT, and the line $2 is added unless grep finds $1 there (ERE
### with $3 = -E). The text grows with each added line, so a later test sees
### it as it saw the appended file; the additions collect in _CTRL_INI_ADD
### for a single _ctrl_ini_add.
_ctrl_ini_want() {
  if ! grep -q ${3:+"${3}"} -- "${1}" <<< "${_CTRL_INI_TXT}" 2> /dev/null; then
    _CTRL_INI_TXT="${_CTRL_INI_TXT}"$'\n'"${2}"
    _CTRL_INI_ADD="${_CTRL_INI_ADD}${_CTRL_INI_ADD:+$'\n'}${2}"
  fi
}

### ./$1 in the current (pinned) directory as a fresh empty file, put as
### _acct_put_here puts one.
_acct_mark_here() {
  local _t="./.${1}.mark.$$.${RANDOM}"
  rm -f -- "${_t}"
  dd if=/dev/null of="${_t}" conv=excl status=none 2> /dev/null \
    && mv -f -T -- "${_t}" "./${1}" && return 0
  rm -f -- "${_t}"
  return 1
}

### A root marker in the account's log/ctrl (made first if missing): a fresh
### empty file created exclusively inside the real directory and renamed over
### the name, so a link or a FIFO put at the name is replaced, never followed
### or opened, and nothing is created through a link at log/ or log/ctrl.
### $1 = marker name.
_log_ctrl_mark() {
  _acct_in_real_dir "${_usEr}/log" mkdir -p ./ctrl 2> /dev/null
  _acct_in_real_dir "${_usEr}/log/ctrl" _acct_mark_here "${1}"
}
### Move ./$1 of the current directory, entered for real by the caller, into
### this account's real undo/ as $2 (default: the same name); undo/ is made
### first if missing. undo/ is opened and checked to be the account's own
### real directory, and the rename goes through that open directory
### (/proc/self/fd), so neither end can land anywhere else whatever name on
### either path is swapped for a link meanwhile; -T never moves into a
### directory or through a link found at the new name. Reads _usEr.
_acct_undo_here() {
  local _u
  _u="$(cd -P /data/disk 2> /dev/null && /bin/pwd -P)${_usEr#/data/disk}/undo"
  _acct_in_real_dir "${_usEr}" mkdir -p ./undo 2> /dev/null
  exec 9< "${_u}/." || return 1
  [ "$(readlink /proc/self/fd/9)" = "${_u}" ] || return 1
  mv -f -T -- "./${1}" "/proc/self/fd/9/${2:-${1}}"
}
### Move the alias-derived platform or site tree $1 into undo/ as
### _acct_undo_here does, as $2 (default: its own name), from inside its real
### parent directory (_acct_in_resolved_dir).
_acct_undo_tree() {
  local _p="${1%/}"
  _acct_in_resolved_dir "${_p%/*}" _acct_undo_here "${_p##*/}" "${2:-${_p##*/}}"
}
### How a ghost leg reports a move either helper above refused: it moves
### nothing when a name on either path is a link or lies outside this
### account (a tree on the shared /data/all store included), or when the
### rename fails, and the leg keeps its counters for the next run.
_GH_REFUSED="the move into undo/ was refused (a link or a path outside this account on the way, or the rename failed)"

# Default only: every worker sources /root/.barracuda.cnf after this file
# (night_load_run_env), so the cnf value wins; the literal keeps the read
# well-defined and fail-closed if a worker is ever driven outside that chain.
_ALLOW_CODEBASECHECK=NO
_SKIP_PERMISSIONS_PASS=NO

_check_if_required_with_drush8() {
  _REQ=YES
  _REI_TEST=$(_run_drush8_nosilent_cmd "pmi $1 --fields=required_by" 2>&1)
  _REL_TEST=$(echo "${_REI_TEST}" | grep "Required by" 2>&1)
  if [[ "${_REL_TEST}" =~ "was not found" ]]; then
    _REQ=NULL
    echo "_REQ for $1 is ${_REQ} in ${_Dom} == null == via ${_REL_TEST}"
  else
    echo "CTRL _REL_TEST _REQ for $1 is ${_REQ} in ${_Dom} == init == via ${_REL_TEST}"
    _REN_TEST=$(echo "${_REI_TEST}" | grep "Required by.*:.*none" 2>&1)
    if [[ "${_REN_TEST}" =~ "Required by" ]]; then
      _REQ=NO
      echo "_REQ for $1 is ${_REQ} in ${_Dom} == 0 == via ${_REN_TEST}"
    else
      echo "CTRL _REN_TEST _REQ for $1 is ${_REQ} in ${_Dom} == 1 == via ${_REN_TEST}"
      _REM_TEST=$(echo "${_REI_TEST}" | grep "Required by.*minimal" 2>&1)
      if [[ "${_REM_TEST}" =~ "Required by" ]]; then
        _REQ=NO
        echo "_REQ for $1 is ${_REQ} in ${_Dom} == 2 == via ${_REM_TEST}"
      fi
      _RES_TEST=$(echo "${_REI_TEST}" | grep "Required by.*standard" 2>&1)
      if [[ "${_RES_TEST}" =~ "Required by" ]]; then
        _REQ=NO
        echo "_REQ for $1 is ${_REQ} in ${_Dom} == 3 == via ${_RES_TEST}"
      fi
      _RET_TEST=$(echo "${_REI_TEST}" | grep "Required by.*testing" 2>&1)
      if [[ "${_RET_TEST}" =~ "Required by" ]]; then
        _REQ=NO
        echo "_REQ for $1 is ${_REQ} in ${_Dom} == 4 == via ${_RET_TEST}"
      fi
      _REH_TEST=$(echo "${_REI_TEST}" | grep "Required by.*hacked" 2>&1)
      if [[ "${_REH_TEST}" =~ "Required by" ]]; then
        _REQ=NO
        echo "_REQ for $1 is ${_REQ} in ${_Dom} == 5 == via ${_REH_TEST}"
      fi
      _RED_TEST=$(echo "${_REI_TEST}" | grep "Required by.*devel" 2>&1)
      if [[ "${_RED_TEST}" =~ "Required by" ]]; then
        _REQ=NO
        echo "_REQ for $1 is ${_REQ} in ${_Dom} == 6 == via ${_RED_TEST}"
      fi
      _REW_TEST=$(echo "${_REI_TEST}" | grep "Required by.*watchdog_live" 2>&1)
      if [[ "${_REW_TEST}" =~ "Required by" ]]; then
        _REQ=NO
        echo "_REQ for $1 is ${_REQ} in ${_Dom} == 7 == via ${_REW_TEST}"
      fi
    fi
    _Profile=$(_run_drush8_nosilent_cmd "${_vGet} ^install_profile$" \
      | grep "^install_profile:" \
      | cut -d: -f2 \
      | awk '{ print $1}' \
      | sed "s/['\"]//g" \
      | tr -d "\n" 2>&1)
    _Profile=${_Profile//[^a-z_]/}
    echo "_Profile is == ${_Profile} =="
    if [ ! -z "${_Profile}" ]; then
      _REP_TEST=$(echo "${_REI_TEST}" | grep "Required by.*:.*${_Profile}" 2>&1)
      if [[ "${_REP_TEST}" =~ "Required by" ]]; then
        _REQ=NO
        echo "_REQ for $1 is ${_REQ} in ${_Dom} == 8 == via ${_REP_TEST}"
      else
        echo "CTRL _REP_TEST _REQ for $1 is ${_REQ} in ${_Dom} == 9 == via ${_REP_TEST}"
      fi
    fi
    _REA_TEST=$(echo "${_REI_TEST}" | grep "Required by.*apps" 2>&1)
    if [[ "${_REA_TEST}" =~ "Required by" ]]; then
      _REQ=YES
      echo "_REQ for $1 is ${_REQ} in ${_Dom} == 10 == via ${_REA_TEST}"
    fi
    _REF_TEST=$(echo "${_REI_TEST}" | grep "Required by.*features" 2>&1)
    if [[ "${_REF_TEST}" =~ "Required by" ]]; then
      _REQ=YES
      echo "_REQ for $1 is ${_REQ} in ${_Dom} == 11 == via ${_REF_TEST}"
    fi
  fi
}

_check_if_skip() {
  for s in ${_MODULES_SKIP}; do
    if [ ! -z "$1" ] && [ "$s" = "$1" ]; then
      _SKIP=YES
      #echo $1 is whitelisted and will not be disabled in ${_Dom}
    fi
  done
}

_check_if_force() {
  for s in ${_MODULES_FORCE}; do
    if [ ! -z "$1" ] && [ "$s" = "$1" ]; then
      _FORCE=YES
      echo $1 is blacklisted and will be forcefully disabled in ${_Dom}
    fi
  done
}

_d8plus_module_sentinel_table() {
  # Maps a banned module to the database table whose existence proves it
  # is installed on a D8+ site. D8+ has no disabled-but-installed state
  # (uninstall drops the schema), so table presence is an exact signal.
  # Echoes nothing for a module without a wired sentinel -- the caller
  # reports that loudly instead of silently skipping.
  case "$1" in
    linkchecker) echo "linkchecker_link" ;;
  esac
}

_check_modules_d8plus_policy() {
  # D8+ arm of the module policy: DETECT + ALERT ONLY. Ruling 2026-08-05:
  # a Drush8 full bootstrap against Drupal 8+ can corrupt the site's
  # internals (cached container/router state), so outside Aegir's own
  # controlled backend path nothing may bootstrap a D8+ site -- this
  # probe therefore never runs Drush at all: it reads the site database
  # directly (root mysql; db name parsed from the site drushrc exactly
  # like sqlclean does) and mails the operator on a hit. Remediation
  # stays with the operator via the site's own admin UI (Extend ->
  # Uninstall runs in web context and its uninstall page offers the
  # content-entity removal linkchecker needs) -- never via Drush8.
  # Honours the same _MODULES_SKIP valve as the D6/D7 helpers. Exact
  # table-name match: BOA provisions one unprefixed DB per site, so a
  # prefixed edge case is simply not detected rather than false-alerted.
  local _m _tbl _dbName _hit _hstN
  # The site drushrc is read inside the resolved site dir, bounded and never
  # through a link or a FIFO, and the name reaches root's SQL only when it is
  # a plain identifier, as mysql_backup.sh requires of every database it
  # touches.
  _dbName=$(_site_in_resolved_dir "${_Dir}" _acct_read_plain_here drushrc.php \
    | sed -n "s/^\$options\['db_name'\][[:space:]]*=[[:space:]]*'\([^']*\)'.*/\1/p" \
    2>/dev/null | head -n 1)
  if [ -z "${_dbName}" ]; then
    echo "D8PLUS-POLICY: no db_name in ${_Dir}/drushrc.php for ${_Dom} -- probe skipped"
    return
  fi
  if [[ ! "${_dbName}" =~ ^[A-Za-z0-9_]+$ ]]; then
    echo "D8PLUS-POLICY: db_name in ${_Dir}/drushrc.php for ${_Dom} is not a plain identifier -- probe skipped"
    return
  fi
  _hstN="$(cat /etc/hostname 2>/dev/null | tr -d '\n' || hostname -f 2>/dev/null)"
  for _m in $1; do
    _SKIP=NO
    if [ ! -z "${_MODULES_SKIP}" ]; then
      _check_if_skip "${_m}"
    fi
    if [ "${_SKIP}" = "YES" ]; then
      continue
    fi
    _tbl=$(_d8plus_module_sentinel_table "${_m}")
    if [ -z "${_tbl}" ]; then
      echo "D8PLUS-POLICY: no sentinel table wired for ${_m} -- cannot probe ${_Dom}"
      continue
    fi
    _hit=$(mysql -N -B -e "SELECT COUNT(*) FROM information_schema.tables \
      WHERE table_schema = '${_dbName}' AND table_name = '${_tbl}'" 2>/dev/null)
    if [ "${_hit}" = "1" ]; then
      echo "D8PLUS-POLICY: banned module ${_m} is installed on ${_Dom} (db ${_dbName})"
      {
        echo "The weekly module-policy check found the banned module '${_m}'"
        echo "installed on the Drupal 8+ site ${_Dom} (account ${_HM_U},"
        echo "database ${_dbName}) on ${_hstN}."
        echo ""
        echo "Why it is banned: ${_m} holds PHP-FPM workers on synchronous"
        echo "external requests inside web cron, which starves the account's"
        echo "shared FPM pool (self-inflicted denial of service)."
        echo ""
        echo "This check never modifies the site and will repeat every Tuesday"
        echo "until the module is removed. To remove it, use the site's own"
        echo "admin UI: Extend -> Uninstall -> ${_m} (for linkchecker the"
        echo "uninstall page offers the required 'Remove ... entities' step"
        echo "first). Do NOT use Drush8 against a Drupal 8+ site."
        echo ""
        echo "Reference: docs/MODULES.md in the BOA repository."
      } | s-nail -s "Banned module ${_m} on ${_Dom} (${_HM_U} on ${_hstN})" "${_ADMIN_EMAIL}"
    elif [ "${_hit}" != "0" ]; then
      echo "D8PLUS-POLICY: probe FAILED for ${_Dom} (db ${_dbName}, module ${_m}) -- mysql returned '${_hit}'"
    fi
  done
}

_disable_modules_with_drush8() {
  for m in $1; do
    _SKIP=NO
    _FORCE=NO
    if [ ! -z "${_MODULES_SKIP}" ]; then
      _check_if_skip "$m"
    fi
    if [ ! -z "${_MODULES_FORCE}" ]; then
      _check_if_force "$m"
    fi
    if [ "${_SKIP}" = "NO" ]; then
      _MODULE_T=$(_run_drush8_nosilent_cmd "pml --status=enabled \
        --type=module | grep \($m\)" 2>&1)
      if [[ "${_MODULE_T}" =~ "($m)" ]]; then
        if [ "${_FORCE}" = "NO" ]; then
          _check_if_required_with_drush8 "$m"
        else
          echo "$m dependencies not checked in ${_Dom} action forced"
          _REQ=FCE
        fi
        if [ "${_REQ}" = "FCE" ]; then
          _run_drush8_cmd "dis $m -y"
          echo "$m FCE disabled in ${_Dom}"
        elif [ "${_REQ}" = "NO" ]; then
          _run_drush8_cmd "dis $m -y"
          echo "$m disabled in ${_Dom}"
        elif [ "${_REQ}" = "NULL" ]; then
          echo "$m is not used in ${_Dom}"
        else
          echo "$m is required and can not be disabled in ${_Dom}"
        fi
      fi
    fi
  done
}

_enable_modules_with_drush8() {
  for m in $1; do
    _MODULE_T=$(_run_drush8_nosilent_cmd "pml --status=enabled \
      --type=module | grep \($m\)" 2>&1)
    if [[ "${_MODULE_T}" =~ "($m)" ]]; then
      _DO_NOTHING=YES
    else
      _run_drush8_cmd "en $m -y"
      echo "$m enabled in ${_Dom}"
    fi
  done
}

_sync_user_register_protection_ini_vars() {
  local _iniTxt
  _IGNORE_USER_REGISTER_PROTECTION=NO
  _ENABLE_STRICT_USER_REGISTER_PROTECTION=NO
  ### Both INI names live in tenant-writable setgid modules dirs, and either
  ### can be swapped for a link or a FIFO after any test. Each is read once,
  ### bounded and never through a link (_ctrl_ini_read), and edited only in
  ### memory, landing as a fresh file with its own owner and mode
  ### (_ctrl_ini_sed). The strip lets the seed leg recreate a planted name.
  _desymlink_planted "${_PLR_CTRL_F}" "${_DIR_CTRL_F}"
  if [ -e "/data/conf/default.boa_platform_control.ini" ] \
    && [ ! -e "${_PLR_CTRL_F}" ]; then
    _reseed_ctrl_ini /data/conf/default.boa_platform_control.ini "${_PLR_CTRL_F}"
  fi
  if _iniTxt=$(_ctrl_ini_read "${_PLR_CTRL_F}"); then
    _EN_URP_T_S=$(grep "^enable_strict_user_register_protection = TRUE" \
      <<< "${_iniTxt}" 2>&1)
    _EN_URP_T=$(grep "^enable_user_register_protection = TRUE" \
      <<< "${_iniTxt}" 2>&1)
    if [[ "${_EN_URP_T_S}" =~ "enable_strict_user_register_protection = TRUE" ]] \
      || [[ "${_EN_URP_T}" =~ "enable_user_register_protection = TRUE" ]]; then
      _ENABLE_STRICT_USER_REGISTER_PROTECTION=YES
    fi
    _DIS_URP_T=$(grep "^disable_user_register_protection = TRUE" \
      <<< "${_iniTxt}" 2>&1)
    _DIS_URP_T_I=$(grep "^ignore_user_register_protection = TRUE" \
      <<< "${_iniTxt}" 2>&1)
    if [[ "${_DIS_URP_T}" =~ "disable_user_register_protection = TRUE" ]] \
      || [[ "${_DIS_URP_T_I}" =~ "ignore_user_register_protection = TRUE" ]]; then
      _IGNORE_USER_REGISTER_PROTECTION=YES
    fi
  fi
  ### The old names renamed to the new ones inside the real static/control
  ### (the tenant's): mv -T never moves a file into a directory or through a
  ### link put at either name.
  ( _ctl="$(cd -P /data/disk 2> /dev/null && /bin/pwd -P)${_usEr#/data/disk}/static/control"
    _ctrl_foreign && exit 0
    cd -P -- "${_usEr}/static/control" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_ctl}" ] || exit 0
    if [ -f ./enable_user_register_protection.info ] \
      && [ ! -L ./enable_user_register_protection.info ]; then
      mv -f -T ./enable_user_register_protection.info \
        ./enable_strict_user_register_protection.info
    fi
    if [ -f ./disable_user_register_protection.info ] \
      && [ ! -L ./disable_user_register_protection.info ]; then
      mv -f -T ./disable_user_register_protection.info \
        ./ignore_user_register_protection.info
    fi )
  if [ "${_ENABLE_STRICT_USER_REGISTER_PROTECTION}" = "NO" ] \
    && _ctrl_has enable_strict_user_register_protection.info; then
    _desymlink_planted "${_PLR_CTRL_F}"
    _ctrl_ini_sed "${_PLR_CTRL_F}" \
      "s/.*enable.*user_register_protection.*/enable_strict_user_register_protection = TRUE/g" \
      &> /dev/null
    _ENABLE_STRICT_USER_REGISTER_PROTECTION=YES
  fi
  if [ "${_ENABLE_STRICT_USER_REGISTER_PROTECTION}" = "YES" ] \
    && _ctrl_has ignore_user_register_protection.info; then
    _desymlink_planted "${_PLR_CTRL_F}"
    _ctrl_ini_sed "${_PLR_CTRL_F}" \
      "s/.*enable.*user_register_protection.*/enable_strict_user_register_protection = FALSE/g" \
      &> /dev/null
    _IGNORE_USER_REGISTER_PROTECTION=YES
  fi
  if [ -e "/data/conf/default.boa_site_control.ini" ] \
    && [ ! -e "${_DIR_CTRL_F}" ]; then
    _reseed_ctrl_ini /data/conf/default.boa_site_control.ini "${_DIR_CTRL_F}"
  fi
  if _iniTxt=$(_ctrl_ini_read "${_DIR_CTRL_F}"); then
    _DIS_URP_T=$(grep "^disable_user_register_protection = TRUE" \
      <<< "${_iniTxt}" 2>&1)
    _DIS_URP_T_I=$(grep "^ignore_user_register_protection = TRUE" \
      <<< "${_iniTxt}" 2>&1)
    if [[ "${_DIS_URP_T}" =~ "disable_user_register_protection = TRUE" ]] \
      || [[ "${_DIS_URP_T_I}" =~ "ignore_user_register_protection = TRUE" ]]; then
      _IGNORE_USER_REGISTER_PROTECTION=YES
    fi
  fi
  # a control/ that is not the account's own: nothing enforced from it
  if _ctrl_has ignore_user_register_protection.info || _ctrl_foreign; then
    _IGNORE_USER_REGISTER_PROTECTION=YES
  fi
}

_fix_user_register_protection_with_vSet() {
  _sync_user_register_protection_ini_vars
  if [ "${_IGNORE_USER_REGISTER_PROTECTION}" = "NO" ] \
    && [ ! -e "${_Plr}/core" ]; then
    # Keep only the variable's own line before the field split: the stream can
    # carry other text (a wrapper diagnostic, a shell notice), and the filters
    # below would fold it into the value instead of rejecting it.
    _Prm=$(_run_drush8_nosilent_cmd "${_vGet} ^user_register$" \
      | grep "^user_register:" \
      | cut -d: -f2 \
      | awk '{ print $1}' \
      | sed "s/['\"]//g" \
      | tr -d "\n" 2>&1)
    _Prm=${_Prm//[^0-2]/}
    echo "_Prm user_register for ${_Dom} is ${_Prm}"
    if [ "${_ENABLE_STRICT_USER_REGISTER_PROTECTION}" = "YES" ]; then
      _run_drush8_cmd "${_vSet} user_register 0"
      echo "_Prm user_register for ${_Dom} set to 0"
    else
      if [ "${_Prm}" = "1" ] || [ -z "${_Prm}" ]; then
        _run_drush8_cmd "${_vSet} user_register 2"
        echo "_Prm user_register for ${_Dom} set to 2"
      fi
      _run_drush8_cmd "${_vSet} user_email_verification 1"
      echo "_Prm user_email_verification for ${_Dom} set to 1"
    fi
  fi
}

### 0 when the resolved store $1 of the resolved site dir $2 is a place the
### store legs act in: inside the site dir, or strictly below an account's
### store root, /data/disk/<account>/static/files/ or its copy on attached
### storage, /mnt/<mount>/files/<account>/static/files/ at its first match,
### as migratefs builds it: the mount may be nested and may itself be named
### files or static, but no directory between /mnt and the mount is. The
### account is the site's own or another one on an intentional share. Never
### the master's store under /var/aegir, never a static/files/ elsewhere in a
### tree, never the store root itself, nor a dot-name right below it: BOA
### keeps its own folders there (.backups, .backup-exports, .archived), never
### a site's store.
_night_store_place() {
  local _t _a _m
  if [ -n "${2}" ]; then
    case "${1}/" in
      "${2}"/*) return 0 ;;
    esac
  fi
  case "${1}/" in
    /data/disk/*)
      _t="${1#/data/disk/}/"
      ;;
    /mnt/?*/files/*)
      # the mount part ends where files/<account>/static/files/ first follows
      _m=
      _t="${1#/mnt/}/"
      while :; do
        _m="${_m}/${_t%%/*}"
        _t="${_t#*/}"
        _a="${_t#files/}"
        _a="${_a%%/*}"
        case "${_t}" in
          "") return 1 ;;
          files/"${_a}"/static/files/*) break ;;
        esac
      done
      case "${_m}" in
        */files/*|*/static/*) return 1 ;;
      esac
      _t="${_t#files/}"
      ;;
    *)
      return 1
      ;;
  esac
  _a="${_t%%/*}"
  [ -n "${_a}" ] || return 1
  case "${_t}" in
    "${_a}"/static/files/?*) ;;
    *) return 1 ;;
  esac
  _t="${_t#"${_a}"/static/files/}"
  case "${_t}" in
    .*) return 1 ;;
  esac
  return 0
}
### The site's files store as it resolves now, in _R_FLS (status 0): files/ is
### legitimately a link into a static store (the account's own, its copy on
### attached storage, or another account's on an intentional share), and the
### tenant can repoint it. Only a static store or a real child of the site
### dir counts (_night_store_place), the rule the permissions pass applies;
### status 1 otherwise.
_site_files_store() {
  local _rD _rF
  _R_FLS=
  _rD=$(_path_real "${_Dir}" 2> /dev/null) || return 1
  _rF=$(_path_real "${_Dir}/files" 2> /dev/null) || return 1
  [ -d "${_rF}" ] || return 1
  _night_store_place "${_rF}" "${_rD}" || return 1
  _R_FLS="${_rF}"
  return 0
}
### The web group a site's resolved files or private store takes: the site
### account's own for a store that is the account's (in its tree, on its
### attached-storage store, or a real child of the site dir); for another
### account's store (a share), www-data while neither account has converted,
### as always, and SKIP otherwise -- the store is then left as it is, owner,
### group and modes, since handing it to either account's group would take it
### from the other's pools (the conversion decides such shares). $1 = the
### resolved store, $2 = the resolved site dir. Reads _HM_U, _Dir.
_store_web_group() {
  local _wgS _wgO _m
  _wgS=$(_web_group "$(_night_phys "${_Dir}")")
  # a real child of the site dir (only when the site dir resolved)
  if [ -n "${2}" ]; then
    case "${1}/" in
      "${2}"/*) echo "${_wgS}"; return 0 ;;
    esac
  fi
  case "${1}/" in
    /data/disk/"${_HM_U}"/*)
      echo "${_wgS}"
      return 0
      ;;
    /mnt/?*/files/"${_HM_U}"/static/files/*)
      # its store on attached storage: no files/ or static/ in the mount
      # part (the store rule), so a path in another account's store is not
      _m="${1%%/files/"${_HM_U}"/static/files*}"
      case "${_m}" in
        */files/*|*/static/*) ;;
        *) echo "${_wgS}"; return 0 ;;
      esac
      ;;
  esac
  _wgO=$(_web_group "${1}")
  if [ "${_wgS}" = "www-data" ] && [ "${_wgO}" = "www-data" ]; then
    echo "www-data"
  else
    echo "SKIP"
  fi
}
### Run "$@" inside the directory $1, a path resolved just before: entered
### with cd -P and checked there, so ./name stays in it whatever is swapped.
_in_pinned_dir() {
  local _d="${1}"
  shift
  ( cd -P -- "${_d}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_d}" ] && "$@" )
}
### Run "$@" inside ./$1 of the current (pinned) directory, entered for
### real: no name on the way may be a link.
_in_real_sub() {
  local _h _s="${1}"
  shift
  _h="$(/bin/pwd -P)"
  ( cd -P -- "./${_s}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_h}/${_s}" ] && "$@" )
}
### The names after the uids $1 removed in the current (pinned) directory
### through _ACCT_RM_OWN_PL (op r), a directory with everything below it:
### only what root or those uids own, nothing below a directory another
### user owns, and only when this directory and every one above it
### are; what is left is counted (_perm_left_add).
_rm_tree_here() {
  local _o="${1}" _x
  shift
  [ -n "${_o}" ] && [ "$#" -gt 0 ] || return 0
  _x=$(perl -e "${_ACCT_RM_OWN_PL}" -- r "${_o}" - "$@" 2> /dev/null)
  _perm_left_add "${_x}"
  return 0
}
### The names after the uids $1 removed in the current (pinned) directory
### through _ACCT_RM_OWN_PL (op h): each unless it is a directory, only while
### it is root's or one of those uids', and only when this directory and
### every one above it are; another user's is left and counted
### (_perm_left_add).
_rm_own_here() {
  local _o="${1}" _x
  shift
  [ "$#" -gt 0 ] || return 0
  _x=$(perl -e "${_ACCT_RM_OWN_PL}" -- h "${_o}" - "$@" 2> /dev/null)
  _perm_left_add "${_x}"
  return 0
}
### ./$1 removed unless it is a link; a link at the name is left alone.
_rm_nolink_here() {
  [ -L "./${2}" ] || _rm_own_here "${1}" "./${2}"
}
### The names matching the globs after the uids $1 removed in the current
### (pinned) directory as _rm_own_here removes them; each glob expands here,
### never in the caller's directory.
_rm_glob_here() {
  local _o="${1}" _g _f
  local -a _l=()
  shift
  for _g in "$@"; do
    # unquoted on purpose: the glob is the point
    for _f in ./${_g}; do
      [ -e "${_f}" ] || [ -L "${_f}" ] || continue
      _l+=("${_f}")
    done
  done
  _rm_own_here "${_o}" "${_l[@]}"
}
### The regular files matching the glob $4 in the current (pinned)
### directory handed to $2 and given the mode $3 with the uids $1, never
### through a link and never by name: each through its own handle, only
### while it has a single link and is root's or one of those uids'
### (_night_reown_own_here, _night_chmod_own_here), so a hard link put or
### renamed at a matching name, and another user's file, are left alone.
_own_glob_here() {
  local _o="${1}" _f _l=()
  # unquoted on purpose: the glob is the point
  for _f in ./${4}; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] && _l+=("${_f}")
  done
  [ "${#_l[@]}" -gt 0 ] || return 0
  _night_reown_own_here "${_o}" "${2}" "${_l[@]}"
  _night_chmod_own_here "${_o}" f "${3}" "${_l[@]}"
}
### The archives a tenant left in the current (pinned) code dir: every
### regular file of *.tar, *.tar.gz and *.zip find meets there, removed from
### the directory it stands in through _ACCT_RM_OWN_PL with the uids $1, so
### another user's archive, or anything below a directory another user owns,
### is left and counted.
_archive_sweep_here() {
  local _x
  [ -n "${1}" ] || return 0
  _x=$(env PATH=/usr/local/bin:/usr/bin:/bin find ./*.tar ./*.tar.gz ./*.zip -type f \
    -execdir perl -e "${_ACCT_RM_OWN_PL}" -- h "${1}" - {} + 2> /dev/null)
  _perm_left_add "${_x}"
  return 0
}
### ./$1 handed to $2 and, only if it is a regular file, given the mode $3,
### each through a no-follow handle and only while it has a single link, so
### neither a link nor a hard link swapped in at the name meanwhile (or put
### there by the account) is ever followed or handed over; and only while it
### is root's or one of the uids $4' (_night_reown_own_here,
### _night_chmod_own_here), so another user's file there keeps its owner and
### mode.
_own_nolink_here() {
  _night_reown_own_here "${4}" "${2}" "./${1}" || return 0
  _night_chmod_own_here "${4}" f "${3}" "./${1}"
  return 0
}

### The md5 of the whole regular file ./$1 of the current (pinned)
### directory, read without following a link or blocking on a FIFO; status
### 1, and nothing, when it cannot be read.
_md5_plain_here() {
  local _s
  [ -f "./${1}" ] && [ ! -L "./${1}" ] || return 1
  _s=$(set -o pipefail
    timeout 10 dd if="./${1}" iflag=nofollow,nonblock bs=1048576 \
      status=none 2> /dev/null | md5sum 2> /dev/null) || return 1
  printf '%s\n' "${_s%% *}"
}
### The page $1 as the site answers it now, fetched into a fresh file in the
### current directory (the pinned staging dir) with a newline appended; its
### ./name printed. The site answering may be one of our own 503 stubs
### (suspended, off-line, mid-migration), which send Retry-After: 3600, and
### curl sleeps that between retries; --max-time bounds a single transfer
### only, so --retry-max-time is what keeps one such site from parking this
### account's whole nightly -- and with it the drift probe that runs after
### this loop.
_stage_fetch_here() {
  local _t
  _t=$(mktemp ./fetch.XXXXXX 2> /dev/null) || return 1
  curl -L --max-redirs 10 -k -s --connect-timeout 10 --max-time 20 \
    --retry 2 --retry-delay 5 --retry-max-time 30 \
    -A iCab "${1}" -o "${_t}"
  echo >> "${_t}"
  printf '%s\n' "${_t}"
}
### In the staging dir: status 0 when the page $1, as fetched now, has the
### md5 $2.
_stage_fetch_sum_here() {
  local _t _s
  _t=$(_stage_fetch_here "${1}") || return 1
  _s=$(_md5_plain_here "${_t#./}")
  rm -f -- "${_t}"
  [ -n "${_s}" ] && [ "${_s}" = "${2}" ]
}
### ./$1 of the current (pinned) directory replaced by a copy of the file
### $2: a fresh name created exclusively, then renamed over the name.
_store_put_copy_here() {
  local _p="./.${1}.put.$$.${RANDOM}"
  rm -f -- "${_p}"
  ( umask 022
    dd if="${2}" of="${_p}" conv=excl status=none 2> /dev/null ) \
    && mv -f -T -- "${_p}" "./${1}" && return 0
  rm -f -- "${_p}"
  return 1
}

_store_fetch_here() {
  local _t _rc=1
  _t=$(_stage_fetch_here "${3}") || return 1
  ( exec 8< . || exit 1
    cd -P -- "${2}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${2}" ] || exit 1
    _store_put_copy_here "${1}" "/proc/self/fd/8/${_t#./}" ) && _rc=0
  rm -f -- "${_t}"
  return "${_rc}"
}
### ./$1 of the store $2 (a path resolved just before) replaced by the page
### $3 as fetched now. curl writes by name, so it writes only into the
### root-only staging dir (_ctrl_in_stage_dir); the store is then entered
### for real, the fetched copy read through the staging dir held open
### (/proc/self/fd), put there as a fresh file and renamed over the name, so
### no name on either path can redirect a root write, the rename is atomic
### in the store's own directory whatever filesystem it is on, and a link
### re-planted at the name is replaced, never followed.
_store_fetch() {
  _ctrl_in_stage_dir _store_fetch_here "${1}" "${2}" "${3}"
}
_llms_txt_legs() {
  # The site files/ dir is tenant-writable (oN:www-data 02775; the shell user is
  # in www-data), so a tenant can plant files/llms.txt as a symlink, and
  # files/ itself is a link the tenant can repoint. curl -o follows a link and
  # creates the target of a dangling one, and the chown/chmod below would then
  # retarget it -- a root write to a tenant-chosen path. So every leg acts only
  # inside the store as it resolves once here (_site_files_store), entered for
  # real, on ./llms.txt: strip any planted link first, fetch only into the
  # root-only staging dir and put the copy over the leaf (_store_fetch), so
  # rename() replaces a re-planted link instead of following it; the content
  # is read and hashed bounded and never through a link, and the owner and
  # mode legs never follow one nor act by name (_own_nolink_here): every
  # member of the store's web group can write it, so a hard link put at the
  # name is left alone, never handed over.
  local _fls _url _wg _o
  # root, the account's own identities: every removal and hand-over below
  # leaves another user's file at these names as it is
  _o=$(_acct_walk_uids "${_HM_U}") || return 0
  if ! _site_files_store; then
    [ -e "${_Dir}/files" ] \
      && echo "SKIP: ${_Dir}/files resolves outside any static store, or into BOA's own folders there (llms.txt)"
    return 0
  fi
  _fls="${_R_FLS}"
  _wg=$(_store_web_group "${_fls}" "$(_path_real "${_Dir}" 2> /dev/null)")
  # another account's store that one of the two has converted: nothing is
  # written there (the store legs name it in a NOTE); a copy fetched in would
  # be the reading account's file in the other account's served files
  [ "${_wg}" = "SKIP" ] && return 0
  # nothing is stripped, fetched or written into a store that is not root's
  # or the account's own up to /: another account's store reached through a
  # share is that account's own pass's (the refusing directory is counted)
  _in_pinned_dir "${_fls}" _night_place_own_here "${_o}" || return 0
  _url="http://${_Dom}/llms.txt?nocache=1&noredis=1"
  _in_pinned_dir "${_fls}" _desymlink_planted ./llms.txt
  # A tenant-uploaded policy is durable content, served as-is for as long as
  # the tenant keeps it -- the docs promise exactly that. Only a copy this
  # refresher itself fetched may be expired, re-fetched or content-gated;
  # provenance is the md5 of the whole fetched copy, recorded in a marker the
  # tenant cannot reach (the site dir is not group-writable). No marker, or
  # an md5 mismatch (the tenant replaced or edited the copy): hands off
  # beyond ownership/mode normalisation. The markers are read, put and
  # removed only inside the resolved site dir (_site_in_resolved_dir).
  _LLMS_MARK="${_Dir}/.llms-fetched.md5"
  _LLMS_SUM=
  if _in_pinned_dir "${_fls}" test -f ./llms.txt -a ! -L ./llms.txt; then
    _LLMS_SUM=$(_in_pinned_dir "${_fls}" _md5_plain_here llms.txt)
    # One-time transition for the copies this refresher fetched before the
    # marker existed: they carry none, so they read as tenant content and
    # were never refreshed again anywhere. A marker-less copy is seeded once
    # when the site serves the same bytes now, or when it predates the
    # marker (the pre-marker refresher expired every copy after six days,
    # so a tenant upload that old cannot exist). One check per site,
    # whatever its outcome; a tenant upload since then stays durable.
    _LLMS_SEEDCHK="${_Dir}/.llms-seed.checked"
    if [ ! -f "${_LLMS_MARK}" ] && [ ! -e "${_LLMS_SEEDCHK}" ] \
      && [ ! -e "${_Plr}/profiles/hostmaster" ] && [ -n "${_LLMS_SUM}" ]; then
      _LLMS_SEED=NO
      if [ -n "$(_in_pinned_dir "${_fls}" find ./llms.txt -maxdepth 0 \
        ! -newermt '2026-09-01' 2>/dev/null)" ]; then
        _LLMS_SEED=YES
      elif _ctrl_in_stage_dir _stage_fetch_sum_here "${_url}" "${_LLMS_SUM}"; then
        _LLMS_SEED=YES
      fi
      if [ "${_LLMS_SEED}" = "YES" ]; then
        _site_in_resolved_dir "${_Dir}" \
          _acct_put_here .llms-fetched.md5 "${_LLMS_SUM}"
      fi
      _site_in_resolved_dir "${_Dir}" _acct_mark_here .llms-seed.checked
    fi
    if [ ! -f "${_LLMS_MARK}" ] \
      || [ -z "${_LLMS_SUM}" ] \
      || ! _site_in_resolved_dir "${_Dir}" _acct_read_plain_here .llms-fetched.md5 \
        | grep -q "^${_LLMS_SUM}$" 2>/dev/null; then
      _site_in_resolved_dir "${_Dir}" _rm_own_here "${_o}" ./.llms-fetched.md5
      # The test above is a read and a grep away, and files/ is
      # tenant-writable: owner and mode set through a no-follow handle, only
      # on a single-link regular file, so neither a link replanted in that
      # window nor a hard link put there is followed or handed over.
      _in_pinned_dir "${_fls}" _own_nolink_here llms.txt "${_HM_U}${_wg:+:${_wg}}" 0664 "${_o}"
      if [ -f "${_Plr}/llms.txt" ] || [ -L "${_Plr}/llms.txt" ]; then
        _site_in_resolved_dir "${_Plr}" _rm_own_here "${_o}" ./llms.txt
      fi
      return 0
    fi
    _perm_left_add "$(_in_pinned_dir "${_fls}" find ./llms.txt -maxdepth 0 -mtime +6 \
      -exec perl -e "${_ACCT_RM_OWN_PL}" -- h "${_o}" - {} + 2> /dev/null)"
  fi
  if ! _in_pinned_dir "${_fls}" test -e ./llms.txt \
    && [ ! -e "${_Plr}/profiles/hostmaster" ]; then
    # curl -o re-opens its output BY NAME after the fetch, so it never writes
    # in the store: the fetch lands in the root-only staging dir and a copy
    # is put over the leaf from there (_store_fetch).
    _store_fetch llms.txt "${_fls}" "${_url}"
  fi
  _VAR_IF_PRESENT=$(_in_pinned_dir "${_fls}" _acct_read_plain_here llms.txt \
    | grep "##" 2>&1)
  if [[ ! "${_VAR_IF_PRESENT}" =~ "##" ]]; then
    _in_pinned_dir "${_fls}" _rm_nolink_here "${_o}" llms.txt
    _site_in_resolved_dir "${_Dir}" _rm_own_here "${_o}" ./.llms-fetched.md5
  else
    if _in_pinned_dir "${_fls}" test ! -L ./llms.txt; then
      _in_pinned_dir "${_fls}" _own_nolink_here llms.txt "${_HM_U}${_wg:+:${_wg}}" 0664 "${_o}"
      # The site dir is not group-writable in the steady state, but
      # _fix_static_permissions walks every dir of a ~/static platform through
      # a 0775 window each night, so the marker IS plantable: it is put as a
      # fresh file inside the resolved site dir, never through a link there.
      _LLMS_SUM=$(_in_pinned_dir "${_fls}" _md5_plain_here llms.txt)
      if [ -n "${_LLMS_SUM}" ]; then
        _site_in_resolved_dir "${_Dir}" \
          _acct_put_here .llms-fetched.md5 "${_LLMS_SUM}"
      fi
    fi
    if [ -f "${_Plr}/llms.txt" ] || [ -L "${_Plr}/llms.txt" ]; then
      _site_in_resolved_dir "${_Plr}" _rm_own_here "${_o}" ./llms.txt
    fi
  fi
}

### The llms.txt, robots.txt and Boost cache legs run outside the permissions
### pass, so each counts what it leaves for another owner on a NOTE line of
### its own.
_fix_llms_txt() {
  _perm_left_open
  _llms_txt_legs
  _perm_left_note "${_Dir}" "the llms.txt leg"
}
_robots_txt_legs() {
  # See _llms_txt_legs: files/ is tenant-writable and a link the tenant can
  # repoint, so every leg acts only inside the store as it resolves once here
  # (_site_files_store), entered for real, on ./robots.txt -- strip the leaf,
  # fetch only into the root-only staging dir and put the copy over the leaf
  # (_store_fetch), read it bounded and never through a link, and never
  # follow one nor act by name in the owner and mode legs.
  local _fls _wg _o
  # as in _llms_txt_legs: another user's file at these names is left as it is
  _o=$(_acct_walk_uids "${_HM_U}") || return 0
  if ! _site_files_store; then
    [ -e "${_Dir}/files" ] \
      && echo "SKIP: ${_Dir}/files resolves outside any static store, or into BOA's own folders there (robots.txt)"
    return 0
  fi
  _wg=$(_store_web_group "${_R_FLS}" "$(_path_real "${_Dir}" 2> /dev/null)")
  # as in _llms_txt_legs: nothing is written into a converted share
  [ "${_wg}" = "SKIP" ] && return 0
  _fls="${_R_FLS}"
  # as in _llms_txt_legs: nothing is done in a store that is not the account's
  _in_pinned_dir "${_fls}" _night_place_own_here "${_o}" || return 0
  _in_pinned_dir "${_fls}" _desymlink_planted ./robots.txt
  _perm_left_add "$(_in_pinned_dir "${_fls}" find ./robots.txt -maxdepth 0 -mtime +6 \
    -exec perl -e "${_ACCT_RM_OWN_PL}" -- h "${_o}" - {} + 2> /dev/null)"
  if ! _in_pinned_dir "${_fls}" test -e ./robots.txt \
    && [ ! -e "${_Plr}/profiles/hostmaster" ]; then
    _store_fetch robots.txt "${_fls}" \
      "http://${_Dom}/robots.txt?nocache=1&noredis=1"
  fi
  _VAR_IF_PRESENT=$(_in_pinned_dir "${_fls}" _acct_read_plain_here robots.txt \
    | grep "Disallow:" 2>&1)
  if [[ ! "${_VAR_IF_PRESENT}" =~ "Disallow:" ]]; then
    _in_pinned_dir "${_fls}" _rm_nolink_here "${_o}" robots.txt
  else
    # files/ is tenant-writable, so the leaf can be replanted between the
    # read above and this call: owner and mode set through a no-follow
    # handle, only on a single-link regular file (_own_nolink_here).
    _in_pinned_dir "${_fls}" _own_nolink_here robots.txt "${_HM_U}${_wg:+:${_wg}}" 0664 "${_o}"
    if [ -f "${_Plr}/robots.txt" ] || [ -L "${_Plr}/robots.txt" ]; then
      _site_in_resolved_dir "${_Plr}" _rm_own_here "${_o}" ./robots.txt
    fi
  fi
}

_fix_robots_txt() {
  _perm_left_open
  _robots_txt_legs
  _perm_left_note "${_Dir}" "the robots.txt leg"
}
### The docroot's cache link stripped, only in a docroot that is root's or
### the uids $1' and every directory above it (one pin for test and act).
_boost_cache_strip_here() {
  _night_place_own_here "${1}" || return 1
  _desymlink_planted ./cache
  return 0
}
### Everything in the cache but its dot names, and .boost and .htaccess,
### removed with the uids $1 (_ACCT_RM_OWN_PL): another user's entry, and
### everything below its directory, is left and counted.
_boost_cache_clear_here() {
  local _x
  _x=$(perl -e "${_ACCT_RM_OWN_PL}" -- r "${1}" - ./* 2> /dev/null)
  _x="${_x}"$'\n'"$(perl -e "${_ACCT_RM_OWN_PL}" -- h "${1}" - ./.boost ./.htaccess 2> /dev/null)"
  _perm_left_add "${_x}"
  return 0
}
### The cache itself handed to the account (group $2) and set 02775, only
### while it and every directory above it are root's or the uids $1'.
_boost_cache_own_here() {
  _night_reown_own_here "${1}" "${_HM_U}${2:+:${2}}" . || return 0
  _night_chmod_own_here "${1}" d 02775 .
}

_boost_cache_legs() {
  # ${_Plr} is the docroot, 02775 and group-writable (by the account's shell
  # identities; by ANY tenant while the instance still carries the box-wide
  # 'users' group), so cache is a name a tenant can plant as a symlink, or
  # swap for one at any moment, and rm -rf, chown and chmod would all walk
  # through it. The boost cache is created and maintained here, so it is
  # never legitimately a link: a planted one is stripped, and the cache is
  # made, emptied, handed over and given its mode only inside the real
  # directory (_site_in_resolved_dir), where the glob expands and rm -rf
  # removes a link itself, never what it points at. cache itself is entered
  # as a name in the resolved docroot, never resolved again: a link swapped
  # in after the strip is refused, not followed to a directory that would be
  # emptied and handed over. Every act goes through the owner-checked
  # handles with the account's own uids: nothing in a docroot that is
  # another user's or below one, and another user's directory renamed in at
  # cache, or into it, is left whole, not emptied or handed over.
  local _o
  _o=$(_acct_walk_uids "${_HM_U}") || return 0
  _site_in_resolved_dir "${_Plr}" _boost_cache_strip_here "${_o}" || return 0
  if [ -e "${_Plr}/cache" ] && [ ! -L "${_Plr}/cache" ]; then
    _site_in_resolved_dir "${_Plr}/cache" _boost_cache_clear_here "${_o}"
  elif [ -e "${_Plr}/sites/all/drush/drushrc.php" ]; then
    _site_in_resolved_dir "${_Plr}" _night_mkdir_own_here "${_o}" ./cache
  fi
  _site_in_resolved_dir "${_Plr}/cache" _boost_cache_own_here "${_o}" \
    "$(_web_group "$(_night_phys "${_Plr}")")"
}
_fix_boost_cache() {
  _perm_left_open
  _boost_cache_legs
  _perm_left_note "${_Plr}/cache" "the Boost cache leg"
}
### The shared-module links in the platform's own modules dir, removed and
### made only inside the real directory (_site_in_resolved_dir): a name on
### the way swapped for a link never takes a root rm or ln elsewhere.
_plr_mod_rm() {
  local _n _o _a=()
  for _n in "$@"; do
    _a+=("./${_n}")
  done
  # only root's or the account's own entries at these names (_rm_own_here):
  # modules/ of a ~/static platform is group-writable
  _o=$(_acct_walk_uids "${_HM_U}") || return 0
  _perm_left_open
  _site_in_resolved_dir "${_Plr}/modules" _rm_own_here "${_o}" "${_a[@]}"
  _perm_left_note "${_Plr}/modules" "the o_contrib link leg"
}
_plr_mod_ln() {
  _site_in_resolved_dir "${_Plr}/modules" ln -sfn -- "${1}" "./${2}" &> /dev/null
}

### The major version in core/lib/Drupal.php of the platform, read as
### _acct_read_in reads it (never through a link, never blocking on a
### FIFO); empty when there is none.
_plr_core_major() {
  _acct_read_in "${_Plr}/core/lib" Drupal.php 2> /dev/null | head -c 8192 \
    | grep -m1 -oE "const VERSION = '[0-9]+" | grep -oE "[0-9]+$"
}

_fix_o_contrib_symlink() {
  if [ "${_O_CONTRIB_SEVEN}" != "NO" ]; then
    _site_in_resolved_dir "${_Plr}/modules" symlinks -d . &> /dev/null
    if [ -e "${_Plr}/core/misc/backdrop.js" ]; then
      # Backdrop platform: attach the shared Backdrop bundle. Wrong-core Drupal
      # bundles are purged first (the Drupal module sets are not
      # Backdrop-compatible). Placed before the D8 arm, which its core/
      # (+ absent olivero/stable9/workspaces_ui) would otherwise match and
      # wire o_contrib_eight into a Backdrop tree.
      if [ -e "${_Plr}/modules/o_contrib_eight" ] \
        || [ -e "${_Plr}/modules/.o_contrib_eight_dont_use" ]; then
        _plr_mod_rm o_contrib_eight
        _plr_mod_rm .o_contrib_eight_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_nine" ] \
        || [ -e "${_Plr}/modules/.o_contrib_nine_dont_use" ]; then
        _plr_mod_rm o_contrib_nine
        _plr_mod_rm .o_contrib_nine_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_ten" ] \
        || [ -e "${_Plr}/modules/.o_contrib_ten_dont_use" ]; then
        _plr_mod_rm o_contrib_ten
        _plr_mod_rm .o_contrib_ten_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_eleven" ] \
        || [ -e "${_Plr}/modules/.o_contrib_eleven_dont_use" ]; then
        _plr_mod_rm o_contrib_eleven
        _plr_mod_rm .o_contrib_eleven_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_twelve" ] \
        || [ -e "${_Plr}/modules/.o_contrib_twelve_dont_use" ]; then
        _plr_mod_rm o_contrib_twelve
        _plr_mod_rm .o_contrib_twelve_dont_use
      fi
      # Attach only when the platform has no modules/redis copy: two copies of
      # the module in one scan dir make the winner readdir-order dependent.
      # The verify task owns demoting a baked copy (BOA-built platforms only);
      # after that demotion this repair arm takes over.
      if [ ! -e "${_Plr}/modules/o_contrib_backdrop" ] \
        && [ ! -e "${_Plr}/modules/redis" ] \
        && [ ! -z "${_O_CONTRIB_BACKDROP}" ] \
        && [ "${_O_CONTRIB_BACKDROP}" != "NO" ] \
        && [ -e "${_O_CONTRIB_BACKDROP}" ]; then
        _plr_mod_ln "${_O_CONTRIB_BACKDROP}" o_contrib_backdrop
      fi
    elif [ -e "${_Plr}/web.config" ] \
      && [ -e "${_O_CONTRIB_SEVEN}" ] \
      && [ ! -e "${_Plr}/core" ]; then
      if [ ! -e "${_Plr}/modules/o_contrib_seven" ]; then
        _plr_mod_ln "${_O_CONTRIB_SEVEN}" o_contrib_seven
      fi
    elif [ -e "${_Plr}/core" ] \
      && [ "$(_plr_core_major)" = "12" ]; then
      # Drupal 12 dropped Olivero, Claro and Stable 9, so every theme marker
      # below misses it: core's version constant claims the tree, and the
      # shelf is attached only when it exists. No other shelf belongs here,
      # o_contrib (Drupal 6) included, which the last arm once linked.
      if [ -e "${_Plr}/modules/o_contrib_eight" ] \
        || [ -e "${_Plr}/modules/.o_contrib_eight_dont_use" ]; then
        _plr_mod_rm o_contrib_eight
        _plr_mod_rm .o_contrib_eight_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_nine" ] \
        || [ -e "${_Plr}/modules/.o_contrib_nine_dont_use" ]; then
        _plr_mod_rm o_contrib_nine
        _plr_mod_rm .o_contrib_nine_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_ten" ] \
        || [ -e "${_Plr}/modules/.o_contrib_ten_dont_use" ]; then
        _plr_mod_rm o_contrib_ten
        _plr_mod_rm .o_contrib_ten_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_eleven" ] \
        || [ -e "${_Plr}/modules/.o_contrib_eleven_dont_use" ]; then
        _plr_mod_rm o_contrib_eleven
        _plr_mod_rm .o_contrib_eleven_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib" ]; then
        _plr_mod_rm o_contrib
      fi
      if [ ! -e "${_Plr}/modules/o_contrib_twelve" ] \
        && [ ! -z "${_O_CONTRIB_TWELVE}" ] \
        && [ "${_O_CONTRIB_TWELVE}" != "NO" ] \
        && [ -e "${_O_CONTRIB_TWELVE}" ]; then
        _plr_mod_ln "${_O_CONTRIB_TWELVE}" o_contrib_twelve
      fi
    elif [ -e "${_Plr}/core" ] \
      && [ ! -e "${_Plr}/core/themes/olivero" ] \
      && [ ! -e "${_Plr}/core/themes/stable9" ] \
      && [ ! -e "${_Plr}/core/modules/workspaces_ui" ] \
      && [ -e "${_O_CONTRIB_EIGHT}" ]; then
      if [ -e "${_Plr}/modules/o_contrib_nine" ] \
        || [ -e "${_Plr}/modules/.o_contrib_nine_dont_use" ]; then
        _plr_mod_rm o_contrib_nine
        _plr_mod_rm .o_contrib_nine_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_ten" ] \
        || [ -e "${_Plr}/modules/.o_contrib_ten_dont_use" ]; then
        _plr_mod_rm o_contrib_ten
        _plr_mod_rm .o_contrib_ten_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_eleven" ] \
        || [ -e "${_Plr}/modules/.o_contrib_eleven_dont_use" ]; then
        _plr_mod_rm o_contrib_eleven
        _plr_mod_rm .o_contrib_eleven_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_twelve" ] \
        || [ -e "${_Plr}/modules/.o_contrib_twelve_dont_use" ]; then
        _plr_mod_rm o_contrib_twelve
        _plr_mod_rm .o_contrib_twelve_dont_use
      fi
      if [ ! -e "${_Plr}/modules/o_contrib_eight" ]; then
        _plr_mod_ln "${_O_CONTRIB_EIGHT}" o_contrib_eight
      fi
    elif [ -e "${_Plr}/core/themes/olivero" ] \
      && [ -e "${_Plr}/core/themes/classy" ] \
      && [ ! -e "${_Plr}/core/modules/workspaces_ui" ] \
      && [ -e "${_O_CONTRIB_NINE}" ]; then
      if [ -e "${_Plr}/modules/o_contrib_eight" ] \
        || [ -e "${_Plr}/modules/.o_contrib_eight_dont_use" ]; then
        _plr_mod_rm o_contrib_eight
        _plr_mod_rm .o_contrib_eight_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_ten" ] \
        || [ -e "${_Plr}/modules/.o_contrib_ten_dont_use" ]; then
        _plr_mod_rm o_contrib_ten
        _plr_mod_rm .o_contrib_ten_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_eleven" ] \
        || [ -e "${_Plr}/modules/.o_contrib_eleven_dont_use" ]; then
        _plr_mod_rm o_contrib_eleven
        _plr_mod_rm .o_contrib_eleven_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_twelve" ] \
        || [ -e "${_Plr}/modules/.o_contrib_twelve_dont_use" ]; then
        _plr_mod_rm o_contrib_twelve
        _plr_mod_rm .o_contrib_twelve_dont_use
      fi
      if [ ! -e "${_Plr}/modules/o_contrib_nine" ]; then
        _plr_mod_ln "${_O_CONTRIB_NINE}" o_contrib_nine
      fi
    elif [ -e "${_Plr}/core/themes/olivero" ] \
      && [ ! -e "${_Plr}/core/themes/classy" ] \
      && [ ! -e "${_Plr}/core/modules/workspaces_ui" ] \
      && [ -e "${_O_CONTRIB_TEN}" ]; then
      if [ -e "${_Plr}/modules/o_contrib_eight" ] \
        || [ -e "${_Plr}/modules/.o_contrib_eight_dont_use" ]; then
        _plr_mod_rm o_contrib_eight
        _plr_mod_rm .o_contrib_eight_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_nine" ] \
        || [ -e "${_Plr}/modules/.o_contrib_nine_dont_use" ]; then
        _plr_mod_rm o_contrib_nine
        _plr_mod_rm .o_contrib_nine_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_eleven" ] \
        || [ -e "${_Plr}/modules/.o_contrib_eleven_dont_use" ]; then
        _plr_mod_rm o_contrib_eleven
        _plr_mod_rm .o_contrib_eleven_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_twelve" ] \
        || [ -e "${_Plr}/modules/.o_contrib_twelve_dont_use" ]; then
        _plr_mod_rm o_contrib_twelve
        _plr_mod_rm .o_contrib_twelve_dont_use
      fi
      if [ ! -e "${_Plr}/modules/o_contrib_ten" ]; then
        _plr_mod_ln "${_O_CONTRIB_TEN}" o_contrib_ten
      fi
    elif [ -e "${_Plr}/core/themes/olivero" ] \
      && [ ! -e "${_Plr}/core/themes/classy" ] \
      && [ -e "${_Plr}/core/modules/workspaces_ui" ] \
      && [ -e "${_O_CONTRIB_ELEVEN}" ]; then
      if [ -e "${_Plr}/modules/o_contrib_eight" ] \
        || [ -e "${_Plr}/modules/.o_contrib_eight_dont_use" ]; then
        _plr_mod_rm o_contrib_eight
        _plr_mod_rm .o_contrib_eight_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_nine" ] \
        || [ -e "${_Plr}/modules/.o_contrib_nine_dont_use" ]; then
        _plr_mod_rm o_contrib_nine
        _plr_mod_rm .o_contrib_nine_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_ten" ] \
        || [ -e "${_Plr}/modules/.o_contrib_ten_dont_use" ]; then
        _plr_mod_rm o_contrib_ten
        _plr_mod_rm .o_contrib_ten_dont_use
      fi
      if [ -e "${_Plr}/modules/o_contrib_twelve" ] \
        || [ -e "${_Plr}/modules/.o_contrib_twelve_dont_use" ]; then
        _plr_mod_rm o_contrib_twelve
        _plr_mod_rm .o_contrib_twelve_dont_use
      fi
      if [ ! -e "${_Plr}/modules/o_contrib_eleven" ]; then
        _plr_mod_ln "${_O_CONTRIB_ELEVEN}" o_contrib_eleven
      fi
    else
      if [ -e "${_Plr}/modules/watchdog" ]; then
        if [ -e "${_Plr}/modules/o_contrib" ]; then
          _plr_mod_rm o_contrib
        fi
      else
        # Drupal 6 only: a tree with a core/ folder (Drupal 8 and newer, a
        # major no arm above knows yet) never takes this shelf.
        if [ ! -e "${_Plr}/modules/o_contrib" ] \
          && [ ! -e "${_Plr}/core" ] \
          && [ -e "${_O_CONTRIB}" ]; then
          _plr_mod_ln "${_O_CONTRIB}" o_contrib
        fi
      fi
    fi
  fi
}

_sql_convert() {
  sudo -u ${_HM_U}.ftp -H /opt/local/bin/sqlmagic convert @${_Dom} to-${_SQL_CONVERT}
}

_fix_modules() {
  local _iniTxt
  # The per-iteration strip in _daily_process is many drush runs and two curl
  # fetches old by the time we get here, and both modules dirs stay
  # tenant-writable throughout. Every INI leg below reads through
  # _ctrl_ini_read and edits through _ctrl_ini_sed / _ctrl_ini_add, so a
  # name swapped for a link or a FIFO since is never followed or opened; the
  # re-strip lets the seed legs recreate a planted name.
  _desymlink_planted "${_PLR_CTRL_F}" "${_DIR_CTRL_F}"
  _AUTO_CONFIG_ADVAGG=NO
  if [ -e "${_Plr}/modules/o_contrib/advagg" ] \
    || [ -e "${_Plr}/modules/o_contrib_seven/advagg" ]; then
    _MODULE_T=$(_run_drush8_nosilent_cmd "pml --status=enabled \
      --type=module | grep \(advagg\)" 2>&1)
    if [[ "${_MODULE_T}" =~ "(advagg)" ]]; then
      _AUTO_CONFIG_ADVAGG=YES
    fi
  fi
  if [ "${_AUTO_CONFIG_ADVAGG}" = "YES" ]; then
    if [ -e "/data/conf/default.boa_site_control.ini" ] \
      && [ ! -e "${_DIR_CTRL_F}" ]; then
      _reseed_ctrl_ini /data/conf/default.boa_site_control.ini "${_DIR_CTRL_F}"
    fi
    if _iniTxt=$(_ctrl_ini_read "${_DIR_CTRL_F}"); then
      _AGG_P=$(grep "advagg_auto_configuration" <<< "${_iniTxt}" 2>&1)
      _AGG_T=$(grep "^advagg_auto_configuration = TRUE" <<< "${_iniTxt}" 2>&1)
      if [[ "${_AGG_T}" =~ "advagg_auto_configuration = TRUE" ]]; then
        _DO_NOTHING=YES
      else
        ###
        ### Do this only for the site level ini file.
        ###
        if [[ "${_AGG_P}" =~ "advagg_auto_configuration" ]]; then
          _ctrl_ini_sed "${_DIR_CTRL_F}" \
            "s/.*advagg_auto_c.*/advagg_auto_configuration = TRUE/g" &> /dev/null
        else
          _ctrl_ini_add "${_DIR_CTRL_F}" "advagg_auto_configuration = TRUE"
        fi
      fi
    fi
  else
    if [ -e "/data/conf/default.boa_site_control.ini" ] \
      && [ ! -e "${_DIR_CTRL_F}" ]; then
      _reseed_ctrl_ini /data/conf/default.boa_site_control.ini "${_DIR_CTRL_F}"
    fi
    if _iniTxt=$(_ctrl_ini_read "${_DIR_CTRL_F}"); then
      _AGG_P=$(grep "advagg_auto_configuration" <<< "${_iniTxt}" 2>&1)
      _AGG_T=$(grep "^advagg_auto_configuration = FALSE" \
        <<< "${_iniTxt}" 2>&1)
      if [[ "${_AGG_T}" =~ "advagg_auto_configuration = FALSE" ]]; then
        _DO_NOTHING=YES
      else
        if [[ "${_AGG_P}" =~ "advagg_auto_configuration" ]]; then
          _ctrl_ini_sed "${_DIR_CTRL_F}" \
            "s/.*advagg_auto_c.*/advagg_auto_configuration = FALSE/g" &> /dev/null
        else
          _ctrl_ini_add "${_DIR_CTRL_F}" ";advagg_auto_configuration = FALSE"
        fi
      fi
    fi
  fi

  if [ -e "${_Plr}/modules/o_contrib_seven" ] \
    && [ ! -e "${_Plr}/core" ]; then
    # The scheme the site stored, read from its database: the global settings
    # force file_default_scheme to public until this INI switch is on, so a
    # variable-get reports the force, never the site's own choice. The row:
    # prefix tells a site with no stored scheme (public) from a failed read,
    # which leaves the INI as it is.
    _Pri=
    _PriRaw=$(_run_drush8_nosilent_cmd "sqlq --db-prefix \"SELECT CONCAT('row:', IFNULL((SELECT value FROM {variable} WHERE name = 'file_default_scheme'), 'none'))\"" 2>/dev/null)
    _PriRx='row:s:[0-9]+:"(private|public)"'
    if [[ "${_PriRaw}" =~ ${_PriRx} ]]; then
      _Pri="${BASH_REMATCH[1]}"
    elif [[ "${_PriRaw}" =~ row:none ]]; then
      _Pri=public
    fi
    _AUTO_CNF_PF_DL=
    if [ "${_Pri}" = "private" ] || [ "${_Pri}" = "public" ]; then
      echo _Pri file_default_scheme for ${_Dom} is ${_Pri}
    fi
    if [ "${_Pri}" = "private" ]; then
      _AUTO_CNF_PF_DL=YES
    elif [ "${_Pri}" = "public" ]; then
      _AUTO_CNF_PF_DL=NO
    fi
    if [ "${_AUTO_CNF_PF_DL}" = "YES" ]; then
      if [ -e "/data/conf/default.boa_site_control.ini" ] \
        && [ ! -e "${_DIR_CTRL_F}" ]; then
        _reseed_ctrl_ini /data/conf/default.boa_site_control.ini "${_DIR_CTRL_F}"
      fi
      if _iniTxt=$(_ctrl_ini_read "${_DIR_CTRL_F}"); then
        _AC_PFD_T=$(grep "^allow_private_file_downloads = TRUE" \
          <<< "${_iniTxt}" 2>&1)
        if [[ "${_AC_PFD_T}" =~ "allow_private_file_downloads = TRUE" ]]; then
          _DO_NOTHING=YES
        else
          ###
          ### Do this only for the site level ini file.
          ###
          _ctrl_ini_sed "${_DIR_CTRL_F}" \
            "s/.*allow_private_f.*/allow_private_file_downloads = TRUE/g" &> /dev/null
        fi
      fi
    elif [ "${_AUTO_CNF_PF_DL}" = "NO" ]; then
      if [ -e "/data/conf/default.boa_site_control.ini" ] \
        && [ ! -e "${_DIR_CTRL_F}" ]; then
        _reseed_ctrl_ini /data/conf/default.boa_site_control.ini "${_DIR_CTRL_F}"
      fi
      if _iniTxt=$(_ctrl_ini_read "${_DIR_CTRL_F}"); then
        _AC_PFD_T=$(grep "^allow_private_file_downloads = FALSE" \
          <<< "${_iniTxt}" 2>&1)
        if [[ "${_AC_PFD_T}" =~ "allow_private_file_downloads = FALSE" ]]; then
          _DO_NOTHING=YES
        else
          _ctrl_ini_sed "${_DIR_CTRL_F}" \
            "s/.*allow_private_f.*/allow_private_file_downloads = FALSE/g" &> /dev/null
        fi
      fi
    fi
  fi

  _AUTO_DT_FB_INT=NO
  if [ -e "${_Plr}/sites/all/modules/fb/fb_settings.inc" ] \
    || [ -e "${_Plr}/sites/all/modules/contrib/fb/fb_settings.inc" ]; then
    _AUTO_DT_FB_INT=YES
  else
    _check_file_with_wildcard_path "${_Plr}/profiles/*/modules/fb/fb_settings.inc"
    if [ "${_FILE_EXISTS}" = "YES" ]; then
      _AUTO_DT_FB_INT=YES
    else
      _check_file_with_wildcard_path "${_Plr}/profiles/*/modules/contrib/fb/fb_settings.inc"
      if [ "${_FILE_EXISTS}" = "YES" ]; then
        _AUTO_DT_FB_INT=YES
      fi
    fi
  fi
  if [ "${_AUTO_DT_FB_INT}" = "YES" ]; then
    if [ -e "/data/conf/default.boa_platform_control.ini" ] \
      && [ ! -e "${_PLR_CTRL_F}" ]; then
      _reseed_ctrl_ini /data/conf/default.boa_platform_control.ini "${_PLR_CTRL_F}"
    fi
    if _iniTxt=$(_ctrl_ini_read "${_PLR_CTRL_F}"); then
      _AD_FB_T=$(grep "^auto_detect_facebook_integration = TRUE" \
        <<< "${_iniTxt}" 2>&1)
      if [[ "${_AD_FB_T}" =~ "auto_detect_facebook_integration = TRUE" ]]; then
        _DO_NOTHING=YES
      else
        ###
        ### Do this only for the platform level ini file, so the site
        ### level ini file can disable this check by setting it
        ### explicitly to auto_detect_facebook_integration = FALSE
        ###
        _ctrl_ini_sed "${_PLR_CTRL_F}" \
          "s/.*auto_detect_face.*/auto_detect_facebook_integration = TRUE/g" &> /dev/null
      fi
    fi
  else
    if [ -e "/data/conf/default.boa_platform_control.ini" ] \
      && [ ! -e "${_PLR_CTRL_F}" ]; then
      _reseed_ctrl_ini /data/conf/default.boa_platform_control.ini "${_PLR_CTRL_F}"
    fi
    if _iniTxt=$(_ctrl_ini_read "${_PLR_CTRL_F}"); then
      _AD_FB_T=$(grep "^auto_detect_facebook_integration = FALSE" \
        <<< "${_iniTxt}" 2>&1)
      if [[ "${_AD_FB_T}" =~ "auto_detect_facebook_integration = FALSE" ]]; then
        _DO_NOTHING=YES
      else
        _ctrl_ini_sed "${_PLR_CTRL_F}" \
          "s/.*auto_detect_face.*/auto_detect_facebook_integration = FALSE/g" &> /dev/null
      fi
    fi
  fi

  _AUTO_DETECT_DOMAIN_ACCESS_INTEGRATION=NO
  if [ -e "${_Plr}/sites/all/modules/domain/settings.inc" ] \
    || [ -e "${_Plr}/sites/all/modules/contrib/domain/settings.inc" ]; then
    _AUTO_DETECT_DOMAIN_ACCESS_INTEGRATION=YES
  else
    _check_file_with_wildcard_path "${_Plr}/profiles/*/modules/domain/settings.inc"
    if [ "${_FILE_EXISTS}" = "YES" ]; then
      _AUTO_DETECT_DOMAIN_ACCESS_INTEGRATION=YES
    else
      _check_file_with_wildcard_path "${_Plr}/profiles/*/modules/contrib/domain/settings.inc"
      if [ "${_FILE_EXISTS}" = "YES" ]; then
        _AUTO_DETECT_DOMAIN_ACCESS_INTEGRATION=YES
      fi
    fi
  fi
  if [ "${_AUTO_DETECT_DOMAIN_ACCESS_INTEGRATION}" = "YES" ]; then
    if [ -e "/data/conf/default.boa_platform_control.ini" ] \
      && [ ! -e "${_PLR_CTRL_F}" ]; then
      _reseed_ctrl_ini /data/conf/default.boa_platform_control.ini "${_PLR_CTRL_F}"
    fi
    if _iniTxt=$(_ctrl_ini_read "${_PLR_CTRL_F}"); then
      _AD_DA_T=$(grep "^auto_detect_domain_access_integration = TRUE" \
        <<< "${_iniTxt}" 2>&1)
      if [[ "${_AD_DA_T}" =~ "auto_detect_domain_access_integration = TRUE" ]]; then
        _DO_NOTHING=YES
      else
        ###
        ### Do this only for the platform level ini file, so the site
        ### level ini file can disable this check by setting it
        ### explicitly to auto_detect_domain_access_integration = FALSE
        ###
        _ctrl_ini_sed "${_PLR_CTRL_F}" \
          "s/.*auto_detect_domain.*/auto_detect_domain_access_integration = TRUE/g" &> /dev/null
      fi
    fi
  else
    if [ -e "/data/conf/default.boa_platform_control.ini" ] \
      && [ ! -e "${_PLR_CTRL_F}" ]; then
      _reseed_ctrl_ini /data/conf/default.boa_platform_control.ini "${_PLR_CTRL_F}"
    fi
    if _iniTxt=$(_ctrl_ini_read "${_PLR_CTRL_F}"); then
      _AD_DA_T=$(grep "^auto_detect_domain_access_integration = FALSE" \
        <<< "${_iniTxt}" 2>&1)
      if [[ "${_AD_DA_T}" =~ "auto_detect_domain_access_integration = FALSE" ]]; then
        _DO_NOTHING=YES
      else
        _ctrl_ini_sed "${_PLR_CTRL_F}" \
          "s/.*auto_detect_domain.*/auto_detect_domain_access_integration = FALSE/g" &> /dev/null
      fi
    fi
  fi

  ###
  ### Add new INI variables if missing
  ###
  ### Each INI is read once (_ctrl_ini_read) and whatever is missing is
  ### appended in one _ctrl_ini_add, never by ">>" on a name the tenant can
  ### swap. The re-strip lets a later seed leg recreate a planted name.
  _desymlink_planted "${_PLR_CTRL_F}" "${_DIR_CTRL_F}"
  if _CTRL_INI_TXT=$(_ctrl_ini_read "${_PLR_CTRL_F}"); then
    _CTRL_INI_ADD=
    _ctrl_ini_want "session_cookie_ttl" ";session_cookie_ttl = 86400"
    _ctrl_ini_want "session_gc_eol" ";session_gc_eol = 86400"
    _ctrl_ini_want "enable_newrelic_integration" ";enable_newrelic_integration = FALSE"
    _ctrl_ini_want "redis_old_nine_mode" ";redis_old_nine_mode = FALSE"
    _ctrl_ini_want "redis_old_eight_mode" ";redis_old_eight_mode = FALSE"
    _ctrl_ini_want "redis_flush_forced_mode" ";redis_flush_forced_mode = TRUE"
    _ctrl_ini_want "redis_lock_enable" ";redis_lock_enable = TRUE"
    _ctrl_ini_want "redis_path_enable" ";redis_path_enable = TRUE"
    _ctrl_ini_want "redis_scan_enable" ";redis_scan_enable = FALSE"
    _ctrl_ini_want "redis_exclude_bins" ";redis_exclude_bins = FALSE"
    _ctrl_ini_want "speed_booster_anon_cache_ttl" ";speed_booster_anon_cache_ttl = 10"
    _ctrl_ini_want "disable_drupal_page_cache" ";disable_drupal_page_cache = FALSE"
    _ctrl_ini_want "allow_private_file_downloads" ";allow_private_file_downloads = FALSE"
    _ctrl_ini_want "entitycache_dont_enable" ";entitycache_dont_enable = FALSE"
    _ctrl_ini_want "views_cache_bully_dont_enable" ";views_cache_bully_dont_enable = FALSE"
    _ctrl_ini_want "views_content_cache_dont_enable" ";views_content_cache_dont_enable = FALSE"
    _ctrl_ini_want "set_composer_manager_vendor_dir" ";set_composer_manager_vendor_dir = FALSE"
    _ctrl_ini_want "redis_connect_timeout" ";redis_connect_timeout = 0.7"
    _ctrl_ini_want "redis_read_timeout" ";redis_read_timeout = 0.7"
    _ctrl_ini_want "redis_backoff_ttl" ";redis_backoff_ttl = 15"
    _ctrl_ini_want "redis_probe_retry" ";redis_probe_retry = TRUE"
    _ctrl_ini_want "redis_flush_apcu_on_recovery" ";redis_flush_apcu_on_recovery = TRUE"
    _ctrl_ini_want "redis_debug_header" ";redis_debug_header = FALSE"
    _ctrl_ini_want "^;?redis_debug[ =]" ";redis_debug = FALSE" -E
    if [ -n "${_CTRL_INI_ADD}" ]; then
      _ctrl_ini_add "${_PLR_CTRL_F}" "${_CTRL_INI_ADD}"
    fi
  fi
  if _CTRL_INI_TXT=$(_ctrl_ini_read "${_DIR_CTRL_F}"); then
    _CTRL_INI_ADD=
    _ctrl_ini_want "session_cookie_ttl" ";session_cookie_ttl = 86400"
    _ctrl_ini_want "session_gc_eol" ";session_gc_eol = 86400"
    _ctrl_ini_want "enable_newrelic_integration" ";enable_newrelic_integration = FALSE"
    _ctrl_ini_want "redis_old_nine_mode" ";redis_old_nine_mode = FALSE"
    _ctrl_ini_want "redis_old_eight_mode" ";redis_old_eight_mode = FALSE"
    _ctrl_ini_want "redis_flush_forced_mode" ";redis_flush_forced_mode = TRUE"
    _ctrl_ini_want "redis_lock_enable" ";redis_lock_enable = TRUE"
    _ctrl_ini_want "redis_path_enable" ";redis_path_enable = TRUE"
    _ctrl_ini_want "redis_scan_enable" ";redis_scan_enable = FALSE"
    _ctrl_ini_want "redis_exclude_bins" ";redis_exclude_bins = FALSE"
    _ctrl_ini_want "speed_booster_anon_cache_ttl" ";speed_booster_anon_cache_ttl = 10"
    _ctrl_ini_want "disable_drupal_page_cache" ";disable_drupal_page_cache = FALSE"
    _ctrl_ini_want "allow_private_file_downloads" ";allow_private_file_downloads = FALSE"
    _ctrl_ini_want "set_composer_manager_vendor_dir" ";set_composer_manager_vendor_dir = FALSE"
    _ctrl_ini_want "redis_connect_timeout" ";redis_connect_timeout = 0.7"
    _ctrl_ini_want "redis_read_timeout" ";redis_read_timeout = 0.7"
    _ctrl_ini_want "redis_backoff_ttl" ";redis_backoff_ttl = 15"
    _ctrl_ini_want "redis_probe_retry" ";redis_probe_retry = TRUE"
    _ctrl_ini_want "redis_flush_apcu_on_recovery" ";redis_flush_apcu_on_recovery = TRUE"
    _ctrl_ini_want "redis_debug_header" ";redis_debug_header = FALSE"
    _ctrl_ini_want "^;?redis_debug[ =]" ";redis_debug = FALSE" -E
    if [ -n "${_CTRL_INI_ADD}" ]; then
      _ctrl_ini_add "${_DIR_CTRL_F}" "${_CTRL_INI_ADD}"
    fi
  fi

  if _iniTxt=$(_ctrl_ini_read "${_PLR_CTRL_F}"); then
    _EC_DE_T=$(grep "^entitycache_dont_enable = TRUE" \
      <<< "${_iniTxt}" 2>&1)
    if [[ "${_EC_DE_T}" =~ "entitycache_dont_enable = TRUE" ]] \
      || [ -e "${_Plr}/profiles/commons" ]; then
      _ENTITYCACHE_DONT_ENABLE=YES
    else
      _ENTITYCACHE_DONT_ENABLE=NO
    fi
  else
    _ENTITYCACHE_DONT_ENABLE=NO
  fi

  if _iniTxt=$(_ctrl_ini_read "${_PLR_CTRL_F}"); then
    _VCB_DE_T=$(grep "^views_cache_bully_dont_enable = TRUE" \
      <<< "${_iniTxt}" 2>&1)
    if [[ "${_VCB_DE_T}" =~ "views_cache_bully_dont_enable = TRUE" ]]; then
      _VIEWS_CACHE_BULLY_DONT_ENABLE=YES
    else
      _VIEWS_CACHE_BULLY_DONT_ENABLE=NO
    fi
  else
    _VIEWS_CACHE_BULLY_DONT_ENABLE=NO
  fi

  if _iniTxt=$(_ctrl_ini_read "${_PLR_CTRL_F}"); then
    _VCC_DE_T=$(grep "^views_content_cache_dont_enable = TRUE" \
      <<< "${_iniTxt}" 2>&1)
    if [[ "${_VCC_DE_T}" =~ "views_content_cache_dont_enable = TRUE" ]]; then
      _VIEWS_CONTENT_CACHE_DONT_ENABLE=YES
    else
      _VIEWS_CONTENT_CACHE_DONT_ENABLE=NO
    fi
  else
    _VIEWS_CONTENT_CACHE_DONT_ENABLE=NO
  fi

  if [ -e "${_Plr}/modules/o_contrib" ]; then
    if [ ! -e "${_Plr}/modules/user" ] \
      || [ ! -e "${_Plr}/sites/all/modules" ] \
      || [ ! -e "${_Plr}/profiles" ]; then
      echo "WARNING: THIS PLATFORM IS BROKEN! ${_Plr}"
    elif [ ! -e "${_Plr}/modules/path_alias_cache" ]; then
      echo "WARNING: THIS PLATFORM IS NOT A VALID PRESSFLOW PLATFORM! ${_Plr}"
    elif [ -e "${_Plr}/modules/path_alias_cache" ] \
      && [ -e "${_Plr}/modules/user" ]; then
      _MODX=ON
      if [ ! -z "${_MODULES_OFF_SIX}" ]; then
        _disable_modules_with_drush8 "${_MODULES_OFF_SIX}"
      fi
      if [ ! -z "${_MODULES_ON_SIX}" ]; then
        _enable_modules_with_drush8 "${_MODULES_ON_SIX}"
      fi
      _run_drush8_cmd "sqlq \"UPDATE system SET weight = '-1' \
        WHERE type = 'module' AND name = 'path_alias_cache'\""
    fi
  elif [ -e "${_Plr}/modules/o_contrib_seven" ]; then
    if [ ! -e "${_Plr}/modules/user" ] \
      || [ ! -e "${_Plr}/sites/all/modules" ] \
      || [ ! -e "${_Plr}/profiles" ]; then
      echo "WARNING: THIS PLATFORM IS BROKEN! ${_Plr}"
    else
      _MODX=ON
      if [ ! -z "${_MODULES_OFF_SEVEN}" ]; then
        _disable_modules_with_drush8 "${_MODULES_OFF_SEVEN}"
      fi
      if [ "${_ENTITYCACHE_DONT_ENABLE}" = "NO" ]; then
        _enable_modules_with_drush8 "entitycache"
      fi
      if [ ! -z "${_MODULES_ON_SEVEN}" ]; then
        _enable_modules_with_drush8 "${_MODULES_ON_SEVEN}"
      fi
    fi
  elif [ -e "${_Plr}/core/lib/Drupal.php" ]; then
    ###
    ### D8+ platform (the alias root is the docroot; core/lib/Drupal.php
    ### is the D8-11 marker and does not exist in Backdrop). Detection
    ### and operator alert ONLY -- no Drush contact with the site in
    ### either direction (see _check_modules_d8plus_policy), and no ON
    ### twin: enabling modules on config-managed D8+ sites from the
    ### outside would create config drift.
    ###
    _MODX=ON
    if [ ! -z "${_MODULES_OFF_EIGHT_PLUS}" ]; then
      _check_modules_d8plus_policy "${_MODULES_OFF_EIGHT_PLUS}"
    fi
  fi
}

_if_site_db_conversion() {
  local _iniTxt
  ###
  ### Detect db conversion mode, if set per platform or per site.
  ###
  ### Every site starts from the instance value. _SQL_CONVERT is a shell
  ### global this function assigns from the INI files, so without the reset
  ### one site's sql_conversion_mode carried over to every later site of the
  ### same account. The instance value is captured on the account's first
  ### site, before anything here has touched it.
  if [ "${_sqlCnvFor:-}" != "${_HM_U}" ]; then
    _sqlCnvFor="${_HM_U}"
    _sqlCnvAcct="${_SQL_CONVERT:-}"
  fi
  _SQL_CONVERT="${_sqlCnvAcct}"
  ### An instance-wide force ignores the INI files, as octopus.cnf promises.
  _sqlCnvForced=NO
  case "${_sqlCnvAcct}" in
    YES|innodb) _sqlCnvForced=YES ;;
  esac
  if _iniTxt=$(_ctrl_ini_read "${_PLR_CTRL_F}"); then
    _SQL_INDB_P=$(grep "sql_conversion_mode" \
      <<< "${_iniTxt}" 2>&1)
    if [[ "${_SQL_INDB_P}" =~ "sql_conversion_mode" ]]; then
      _DO_NOTHING=YES
    else
      _ctrl_ini_add "${_PLR_CTRL_F}" ";sql_conversion_mode = NO"
    fi
    _SQL_INDB_T=$(grep "^sql_conversion_mode = innodb" \
      <<< "${_iniTxt}" 2>&1)
    if [[ "${_SQL_INDB_T}" =~ "sql_conversion_mode = innodb" ]] \
      && [ "${_sqlCnvForced}" != "YES" ]; then
      _SQL_CONVERT=innodb
    fi
    _SQL_MYSM_T=$(grep "^sql_conversion_mode = myisam" \
      <<< "${_iniTxt}" 2>&1)
    if [[ "${_SQL_MYSM_T}" =~ "sql_conversion_mode = myisam" ]] \
      && [ "${_sqlCnvForced}" != "YES" ]; then
      _SQL_CONVERT=myisam
    fi
  fi
  if _iniTxt=$(_ctrl_ini_read "${_DIR_CTRL_F}"); then
    _SQL_INDB_P=$(grep "sql_conversion_mode" \
      <<< "${_iniTxt}" 2>&1)
    if [[ "${_SQL_INDB_P}" =~ "sql_conversion_mode" ]]; then
      _DO_NOTHING=YES
    else
      _ctrl_ini_add "${_DIR_CTRL_F}" ";sql_conversion_mode = NO"
    fi
    _SQL_INDB_T=$(grep "^sql_conversion_mode = innodb" \
      <<< "${_iniTxt}" 2>&1)
    if [[ "${_SQL_INDB_T}" =~ "sql_conversion_mode = innodb" ]] \
      && [ "${_sqlCnvForced}" != "YES" ]; then
      _SQL_CONVERT=innodb
    fi
    _SQL_MYSM_T=$(grep "^sql_conversion_mode = myisam" \
      <<< "${_iniTxt}" 2>&1)
    if [[ "${_SQL_MYSM_T}" =~ "sql_conversion_mode = myisam" ]] \
      && [ "${_sqlCnvForced}" != "YES" ]; then
      _SQL_CONVERT=myisam
    fi
  fi
  if [ "${_hostedSys}" = "YES" ]; then
    _DENY_SQL_CONVERT=YES
    _SQL_CONVERT=
  fi
  if [ -z "${_DENY_SQL_CONVERT}" ] \
    && [ ! -z "${_SQL_CONVERT}" ] \
    && [ "${_DOW}" = "2" ]; then
    if [ "${_SQL_CONVERT}" = "YES" ]; then
      _SQL_CONVERT=innodb
    elif [ "${_SQL_CONVERT}" = "NO" ]; then
      _SQL_CONVERT=
    fi
    if [ "${_SQL_CONVERT}" = "myisam" ] \
      || [ "${_SQL_CONVERT}" = "innodb" ]; then
      _TIMP=$(date +%y%m%d-%H%M%S)
      if [ -e "${_Plr}/core/lib/Drupal.php" ]; then
        ### sqlmagic writes to the site's database through Drush 8
        ### (sql-query, sqlc), which BOA allows on Drupal 8+ only from
        ### Aegir's own backend; those sites run on InnoDB already
        echo "${_TIMP} sql conversion to-${_SQL_CONVERT} \
          for ${_Dom} skipped: Drupal 8+ site, no Drush 8 here"
      else
        echo "${_TIMP} sql conversion to-${_SQL_CONVERT} \
          for ${_Dom} started"
        _sql_convert
        _TIMP=$(date +%y%m%d-%H%M%S)
        echo "${_TIMP} sql conversion to-${_SQL_CONVERT} \
          for ${_Dom} completed"
      fi
    fi
  fi
}

_cleanup_ghost_platforms() {
  _provision_running && return
  [ -e "${_Plr}" ] || return
  local _gh_mark="ghost-platform-$(basename "${_Plr}" 2>/dev/null).seen"
  # Version-agnostic validity: a real docroot (index.php at root or under
  # web/docroot/html on the Provision-docroot-corrected _Plr) or a vendor/ tree
  # means a live platform -- never a ghost. Do NOT key on root index.php+profiles
  # (a Composer D8+ docroot without a top-level profiles/ would be mis-flagged).
  if [ -n "$(_detect_real_docroot "${_Plr}")" ] || [ -e "${_Plr}/vendor" ]; then
    _ghost_seen_reset_acct "${_gh_mark}"
    return
  fi
  # A control panel an aegir2boa db-import left half made, on a box armed
  # for the web group: a platform of it with no docroot may be one the
  # import placed and has not verified yet, so none is counted towards a
  # move or moved aside as a ghost until the import is finished or undone.
  if _a2b_import_unfinished "${_HM_U}" \
    && [ -s /etc/boa/control/instgrp-web-arm.ready.txt ]; then
    echo "NOTE: ${_HM_U}: an aegir2boa db-import is unfinished; no ghost platform moved on its half-made panel (${_Plr})"
    return
  fi
  # Ghost candidate: require it across consecutive nights before acting, then the
  # opt-in flag (per-account octopus.cnf, else system barracuda.cnf).
  if ! _ghost_seen_enough_acct "${_gh_mark}"; then
    echo "GHOST platform ${_Plr} detected (grace run, not moved)"
    return
  fi
  if _cnf_flag_yes /root/.${_HM_U}.octopus.cnf _GHOST_PLATFORMS_CLEANUP \
    || _cnf_flag_yes /root/.barracuda.cnf _GHOST_PLATFORMS_CLEANUP; then
    if _acct_undo_tree "${_Plr}" &> /dev/null; then
      echo "GHOST platform ${_Plr} detected and moved to ${_usEr}/undo/"
    else
      echo "GHOST platform ${_Plr} detected and not moved: ${_GH_REFUSED}"
    fi
  else
    echo "GHOST platform ${_Plr} detected (dry-run; set _GHOST_PLATFORMS_CLEANUP=YES to move)"
  fi
}

### In the real profiles/: a link at the patch marker's name stripped, only
### when the directory and every one above it are root's or the uids $1'.
_seven_strip_here() {
  [ -L ./SA-CORE-2014-005-D7-fix.info ] || return 0
  _night_place_own_here "${1}" || return 1
  _desymlink_planted ./SA-CORE-2014-005-D7-fix.info
  return 0
}
### In the real profiles/: the patch marker put (_acct_put_here), only in a
### directory that is root's or the uids $1' with every one above it.
_seven_put_here() {
  _night_place_own_here "${1}" || return 1
  _acct_put_here SA-CORE-2014-005-D7-fix.info fixed
}
### In the real includes/database: the core patch applied to database.inc,
### only when the directory and every one above it are root's or the uids
### $1', and database.inc is too (a hand-over to -1 -1 changes nothing and
### prints the dev:ino of another user's file); status 1 only when refused,
### a patch that does not apply going on to the hand-over as before.
_seven_patch_here() {
  local _x
  _night_place_own_here "${1}" || return 1
  _x=$(perl -e "${_SAT_REOWN_OWN_PL}" -- "${1}" -1 -1 ./database.inc 2> /dev/null)
  if [ -n "${_x}" ]; then
    _perm_left_add "${_x}"
    return 1
  fi
  patch -p3 < /var/xdrago/conf/SA-CORE-2014-005-D7.patch
  return 0
}

_fix_seven_core_patch() {
  ### $1 = the account's own uids (_acct_walk_uids).
  ### Derive the owning group from the PLATFORM PATH, never a literal and never
  ### the account: _Plr may resolve under the shared /data/all or /data/disk/all
  ### store a legacy instance still hosts sites on, and the helper answers
  ### 'users' for those (and on an unconverted box), the account's own group
  ### only for a tree under /data/disk/<account>.
  local _grp _o="${1}"
  _grp=$(_acct_group "$(_night_phys "${_Plr}")")
  ### profiles/ is 0775 and group-writable on a static platform, so this marker path
  ### is tenant-plantable, and -f is FALSE for a dangling link. The marker is
  ### put as a fresh file inside the real profiles/ (_acct_put_here), so a link
  ### replanted after the strip is replaced, never written through; the strip
  ### still lets a planted link read as "no marker yet".
  ### Every leg that writes, patches or hands over runs inside the platform
  ### root _fix_static_permissions resolved and checked (_rPlr), and enters
  ### profiles/ and includes/database there for real (_in_real_sub): a name
  ### on the way swapped for a link since is refused, never resolved again
  ### to another tree of the account.
  ### A link at the marker's name is stripped only in a profiles/ that is
  ### root's or the account's and every directory above it, in one pin.
  _in_pinned_dir "${_rPlr}" _in_real_sub profiles _seven_strip_here "${_o}"
  if [ ! -f "${_Plr}/profiles/SA-CORE-2014-005-D7-fix.info" ]; then
    ### Nothing is patched, put or handed over in a platform root that is
    ### another user's or below a directory of one (noted once), nor when
    ### profiles/ is.
    _in_pinned_dir "${_rPlr}" _night_place_own_here "${_o}" || return 0
    _in_pinned_dir "${_rPlr}" _in_real_sub profiles _night_place_own_here "${_o}" || return 0
    ### database.inc is the tenant's: read bounded, never through a link at
    ### its name and never blocked on a FIFO, so a link to a huge or endless
    ### file cannot hold the pass.
    _PATCH_TEST=$(_site_in_resolved_dir "${_Plr}/includes/database" \
      _acct_read_plain_here database.inc \
      | grep "foreach (array_values(\$data)" 2>&1)
    if [[ "${_PATCH_TEST}" =~ "array_values" ]]; then
      _in_pinned_dir "${_rPlr}" _in_real_sub profiles _seven_put_here "${_o}"
    else
      ### patched from inside the real includes/database, only when it and
      ### every directory above it, and database.inc, are root's or the
      ### account's (_seven_patch_here)
      _in_pinned_dir "${_rPlr}" _in_real_sub includes/database \
        _seven_patch_here "${_o}" || return 0
      ### Every dir in a static platform is 0775 and group-writable, so these
      ### names, and includes/ and database/ on the way, can be swapped for a
      ### link at any moment: the *.inc files are handed over and given their
      ### mode only inside the real includes/database, only as regular files
      ### with a single link, never through a link or by name, and never
      ### another user's.
      _in_pinned_dir "${_rPlr}" _in_real_sub includes/database \
        _own_glob_here "${_o}" "${_HM_U}:${_grp}" 0664 '*.inc'
      _in_pinned_dir "${_rPlr}" _in_real_sub profiles _seven_put_here "${_o}"
    fi
    ### profiles/ is 0775 and group-writable, so *-fix.info matches
    ### tenant-created names: handed over and given their mode only inside
    ### the real profiles/, only as regular files with a single link, never
    ### through a link or by name, and never another user's.
    _in_pinned_dir "${_rPlr}" _in_real_sub profiles \
      _own_glob_here "${_o}" "${_HM_U}:${_grp}" 0664 '*-fix.info'
  fi
}
### The walk of a static platform tree, inside its real top directory (the
### current one): every directory 0775 but the three Drush-lock dirs (their
### contents are still walked), every regular file 0664 but the credential
### files of each site dir, which _sites_cred_modes_here keeps 0440: widened
### here and narrowed there, they were readable by every account in between.
### The top directory is the docroot, or the composer app root one level
### above it. find walks without following a link, and each mode is set from
### inside the directory walked through a no-follow handle, so a name swapped
### for a link at any moment is never followed; only what root or the
### account's own uids own is changed, and nothing in a tree that is another
### user's or below a directory of one (_night_mode_own_here).
_static_perm_here() {
  ### $1 = the platform's web group, $2 = the account's own uids. Once the
  ### account has its own web group, a site's private files keep no world
  ### bits (its private store takes them in the site leg), so a real
  ### sites/<uri>/private or files/private is left out, and so are the
  ### subtrees nginx denies in a real files/ (only there: a config_*
  ### directory of the platform itself is walked).
  local _o="${2}" _pr=()
  [[ "${1}" == wg-* ]] && _pr=( -regextype posix-extended \
    \( -regex '\./([^/]+/)?sites/[^/]+/(files/)?private' -o -iregex "${_NIGHT_DENIED_SUB_RE}" \) \
    -prune -o )
  _night_chmod_own_here "${_o}" d 0775 . || return 0
  _night_mode_own_here "${_o}" d 0775 . -mindepth 1 "${_pr[@]}" \
    ! \( -path "*/vendor/drush" -o -path "*/vendor/symfony/console/Input" \
    -o -path "*/vendor/symfony/console/Style" \)
  _night_mode_own_here "${_o}" f 0664 . "${_pr[@]}" -regextype posix-extended \
    ! -regex '\./([^/]+/)?sites/[^/]+/(settings|local\.settings|civicrm\.settings|solr|drushrc)\.php' \
    ! -regex '\./([^/]+/)?vendor/(bin/dr|drush/drush/drush\.php)'
  ### The shell runs core's dr and the site-local drush.php by their paths, and
  ### only a file that may be executed: both keep the 0775 the platform fixer
  ### and Unlock Local Drush give them in a tenant codebase.
  _night_mode_own_here "${_o}" f 0775 . -mindepth 3 -maxdepth 5 \
    -regextype posix-extended -regex '\./([^/]+/)?vendor/(bin/dr|drush/drush/drush\.php)'
  return 0
}
### The credential files of every site dir of the platform (the current,
### real platform root) narrowed back to 0440, the same way, with the
### account's own uids $1.
_sites_cred_modes_here() {
  _night_mode_own_here "${1}" f 0440 ./sites -mindepth 2 -maxdepth 2 \
    \( -name settings.php -o -name local.settings.php \
    -o -name civicrm.settings.php -o -name solr.php -o -name drushrc.php \) \
    ! -path "./sites/all/*"
  return 0
}

### The codebase top above a docroot below the account's static/ (docroot/,
### web/ or html/) takes the group write the platform script gives it at a
### platform Verify (fix-drupal-platform-permissions.sh, _TOP_GW_PL, which says
### why), under the same rules: the top and each directory directly in it,
### the docroot and vendor/ aside, when the backend user owns them, their
### group is the account's own and that group may already read and enter
### them. Only the group write bit is added; a link, another owner's entry
### and other users' bits stay, and only those two levels are healed. The top
### must hold .git or composer.json and must not be a Drupal root itself
### (sites/ and index.php); the files store and control/ are never one. The
### group must hold only the account's own identities (_night_top_group_ours):
### the box-wide users group, or a group another user joined, is skipped.
### Called only where the static pass did not walk a Composer project's root.
_NIGHT_TOP_GW_PL='use Fcntl;
my ($u, $g, $skip) = @ARGV;
$u =~ /^[1-9][0-9]*$/ && $g =~ /^[1-9][0-9]*$/ && length($skip) or exit 1;
opendir(my $dh, ".") or exit 1;
my @n = (".", map { "./$_" }
  grep { $_ ne "." && $_ ne ".." && $_ ne $skip && $_ ne "vendor" } readdir($dh));
closedir($dh);
my $c = 0;
for my $f (@n) {
  sysopen(my $h, $f, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  if (@s && -d _ && $s[4] == $u && $s[5] == $g
    && ($s[2] & 050) == 050 && !($s[2] & 020)) {
    chmod(($s[2] & 07777) | 020, $h) and $c++;
  }
  close($h);
}
print "$c\n";
exit 0;'
### Inside the codebase top (pinned), unless it is another user's or below
### one: $1 = the account's own uids, then the backend user's uid, the
### account group's gid and the docroot's name.
_night_top_gw_here() {
  _night_place_own_here "${1}" || return 0
  shift
  perl -e "${_NIGHT_TOP_GW_PL}" -- "$@"
}
### Status 0 when the group of gid $2, named after the account $1, holds only
### the account's own identities: every member any group entry of that gid
### lists (a second entry can share the number) and every passwd entry whose
### primary group it is reads <acct>, <acct>.<name> or <acct>.<name>-dev, and
### none is a PHP-FPM pool user (<acct>.web), which never joins the account.
_night_top_group_ours() {
  local _ta="${1}" _tg="${2}" _l _n _p _u _pg _r
  local -a _ms=()
  while IFS= read -r _l; do
    IFS=, read -r -a _ms <<< "${_l}"
    for _n in "${_ms[@]}"; do
      [[ "${_n}" =~ ^${_ta}(\.[a-z0-9]+(-dev)?)?$ ]] && [[ "${_n}" != *.web ]] \
        || return 1
    done
  done < <(getent group 2> /dev/null | awk -F: -v g="${_tg}" '$3 == g { print $4 }')
  while IFS=: read -r _n _p _u _pg _r; do
    [ "${_pg}" = "${_tg}" ] || continue
    [[ "${_n}" =~ ^${_ta}(\.[a-z0-9]+(-dev)?)?$ ]] && [[ "${_n}" != *.web ]] \
      || return 1
  done < <(getent passwd 2> /dev/null)
  return 0
}
### $1 = the resolved docroot, $2 = the resolved account home, $3 = the
### account's own uids.
_night_top_gw() {
  local _top="${1%/*}" _dn="${1##*/}" _acct="${2##*/}" _u _pg _g _ug _n _s=directories
  [[ "${2}" = "/data/disk/${_acct}" ]] && [[ "${_acct}" =~ ^[a-z0-9-]+$ ]] \
    || return 0
  [[ "${_dn}" =~ ^(docroot|web|html)$ ]] || return 0
  [[ "${_top}" = "${2}/static/"?* ]] \
    && [[ "${_top}/" != "${2}/static/files/"* ]] \
    && [[ "${_top}/" != "${2}/static/control/"* ]] || return 0
  { [ -e "${_top}/.git" ] || [ -f "${_top}/composer.json" ]; } || return 0
  [ -e "${_top}/sites" ] && [ -e "${_top}/index.php" ] && return 0
  _u=$(getent passwd "${_acct}" 2> /dev/null | cut -d: -f3)
  _pg=$(getent passwd "${_acct}" 2> /dev/null | cut -d: -f4)
  _g=$(getent group "${_acct}" 2> /dev/null | cut -d: -f3)
  _ug=$(getent group users 2> /dev/null | cut -d: -f3)
  [[ "${_u}" =~ ^[1-9][0-9]*$ ]] && [[ "${_g}" =~ ^[1-9][0-9]*$ ]] \
    && [[ "${_pg}" = "${_g}" ]] && [[ "${_g}" != "${_ug}" ]] || return 0
  _night_top_group_ours "${_acct}" "${_g}" || return 0
  _n=$(_in_pinned_dir "${_top}" _night_top_gw_here "${3}" "${_u}" "${_g}" "${_dn}")
  if [[ "${_n}" =~ ^[1-9][0-9]*$ ]]; then
    [[ "${_n}" = "1" ]] && _s=directory
    echo "Group write set on ${_n} ${_s} of the codebase top ${_top//[[:cntrl:]]/?}"
  fi
  return 0
}

_fix_static_permissions() {
  ### $1 = the platform's web group, $2 = the account's own uids
  ### (_acct_walk_uids): every hand-over and mode below goes through the
  ### owner-checked walkers with them.
  local _o="${2}"
  _cleanup_ghost_platforms
  ### ~/static is 02775 and every platform dir under it 0775 (the find below),
  ### both group-writable by the account's shell identities, so the platform
  ### name -- and the docroot name under it -- are tenant-plantable, and can
  ### be swapped for a link at any moment. A platform root is never
  ### legitimately a symlink and a static platform always resolves inside the
  ### account, so anchor the resolved root once, here, and act only inside
  ### it, entered for real (_in_pinned_dir): no name above it is on the path
  ### of any leg below.
  _rPlr=$(_path_real "${_Plr}" 2>/dev/null)
  _rUsr=$(_path_real "${_usEr}" 2>/dev/null)
  case "${_rPlr}/" in
    "${_rUsr}"/static/*)
      :
      ;;
    *)
      echo "SKIP: platform root resolves outside ${_usEr}/static: ${_Plr}"
      return
      ;;
  esac
  if [ -e "${_Plr}/profiles" ]; then
    if [ -e "${_Plr}/web.config" ] && [ ! -e "${_Plr}/core" ]; then
      _fix_seven_core_patch "${_o}"
    fi
    _use_Plr="${_rPlr}"
    ### composer.json is the tenant's: read bounded inside the real parent
    ### of the resolved docroot, never through a link or blocked on a FIFO.
    if [ -e "${_Plr}/core/lib/Drupal.php" ] \
      && [ -e "${_Plr}/../vendor/autoload.php" ] \
      && _in_pinned_dir "${_rPlr%/*}" _acct_read_plain_here composer.json \
        | grep -qE '"drupal/core(-recommended)?"' 2>/dev/null; then
      _use_Plr="$(cd -P -- "${_rPlr}/.." 2> /dev/null && /bin/pwd -P)"
      ### One level UP: a tenant who seeds ~/static/composer.json and
      ### ~/static/vendor/autoload.php beside a docroot placed directly
      ### under ~/static would aim the whole-tree chown at ~/static itself
      ### (control/, the files store). An account-level dir is never a
      ### composer app root: fall back to the docroot, as the probe does.
      case "${_use_Plr}/" in
        "${_rUsr}"/static/?*/) ;;
        *) _use_Plr="${_rPlr}" ;;
      esac
    fi
    ### The whole tree is the tenant's to write, so any name in it can be a
    ### hard link to a file of another owner, or what another account left
    ### group-writable, renamed in: the owner is set through each entry's
    ### own handle, never on a hard-linked file (one left alone is logged)
    ### and never on what another user owns, with everything below it
    ### (_night_handover_own_here).
    if ! _ctrl_foreign && ! _ctrl_has unlock.info \
      && [ ! -e "${_use_Plr}/skip.info" ]; then
      if [ ! -e "${_usEr}/log/ctrl/plr.${_PlrID}.ctm-lock-${_NOW}.info" ]; then
        _in_pinned_dir "${_use_Plr}" _night_handover_own_here "${_o}" "${_HM_U}" .
        _log_ctrl_mark "plr.${_PlrID}.ctm-lock-${_NOW}.info"
      fi
    elif _ctrl_has unlock.info \
      && [ ! -e "${_use_Plr}/skip.info" ]; then
      if [ ! -e "${_usEr}/log/ctrl/plr.${_PlrID}.ctm-unlock-${_NOW}.info" ]; then
        _in_pinned_dir "${_use_Plr}" \
          _night_handover_own_here "${_o}" "${_HM_U}.ftp" .
        _log_ctrl_mark "plr.${_PlrID}.ctm-unlock-${_NOW}.info"
      fi
    fi
    if [ ! -f "${_usEr}/log/ctrl/plr.${_PlrID}.perm-fix-${_NOW}.info" ]; then
      ### The three Drush-lock dirs keep whatever mode the lock state gave
      ### them (0400 locked, 0775 after Unlock Local Drush), as on a built-in
      ### platform below: only a provision lock or unlock changes that state.
      ### Setting them to 0400 here, after the widening, closed an owner's
      ### unlock as a half-lock: no Aegir patches, and no rebuild of the sites
      ### whose container the site-local Drush compiled in the window, which
      ### then fail every request that logs; the next lock, finding 0400,
      ### skipped that rebuild too. Only the three directories themselves are
      ### skipped (their contents are still walked), and nothing here names
      ### them on a command line, so a link planted at one is never followed.
      _in_pinned_dir "${_use_Plr}" _static_perm_here "${1}" "${_o}"
      ### A Composer project's root was walked whole above; elsewhere the
      ### codebase top above the docroot takes its group write here.
      if [ "${_use_Plr}" = "${_rPlr}" ]; then
        _night_top_gw "${_rPlr}" "${_rUsr}" "${_o}"
      fi
      ### The pass above widened every sites/<uri>/*.php to 0664, and only an
      ### ACCEPTED site's arm narrows its own back (the 0440 pass at site
      ### level). A site the per-site loop refuses -- a symlinked modules at
      ### the control-dir gate, a path failing _validate_loop_dir, a tree
      ### without private/ -- would keep a world-readable, group-writable
      ### settings.php until the plant is gone. Narrow the credential files
      ### here, where the widening happens, for every site dir on the
      ### platform: a refused site must end no wider than an accepted one.
      ### find -P never descends a symlinked sites/ or sites/<uri>, -type f
      ### skips a planted link, so nothing here follows a tenant-plantable
      ### name; the scaffold's default.* copies and sites/all are not named.
      _in_pinned_dir "${_rPlr}" _sites_cred_modes_here "${_o}"
    fi
  fi
}

_fix_expected_symlinks() {
  ### The docroot is group-writable: the link is made only inside the real
  ### platform root, never through a name swapped on the way.
  if [ ! -e "${_Plr}/js.php" ] && [ -e "${_Plr}" ]; then
    if [ -e "${_Plr}/modules/o_contrib_seven" ] \
      && [ -e "${_O_CONTRIB_SEVEN}/js/js.php" ]; then
      _site_in_resolved_dir "${_Plr}" \
        ln -sfn -- "${_O_CONTRIB_SEVEN}/js/js.php" ./js.php &> /dev/null
    elif [ -e "${_Plr}/modules/o_contrib" ] \
      && [ -e "${_O_CONTRIB}/js/js.php" ]; then
      _site_in_resolved_dir "${_Plr}" \
        ln -sfn -- "${_O_CONTRIB}/js/js.php" ./js.php &> /dev/null
    fi
  fi
}

### $1 = the account's web group, $2 = its own uids.
_tcpdf_cache_here() {
  local _o="${2}"
  _night_chmod_own_here "${_o}" d 0775 . || return 0
  _night_mode_own_here "${_o}" d 0775 . -mindepth 1
  _night_mode_own_here "${_o}" f 0775 . -mindepth 1
  _night_reown_own_tree_here "${_o}" "${_HM_U}${1:+:${1}}" .
  return 0
}

### The platform level of the permissions pass, inside the real platform
### root (the current directory; _site_in_resolved_dir): every leg acts on
### ./names, enters a directory below only for real (_in_real_sub), walks
### with find from inside it and sets each mode through a no-follow handle
### from the directory walked, so no name the tenant can swap -- sites,
### sites/all, a code dir under it, anything a walk meets -- ever takes a
### root chown or chmod elsewhere. $1 = the group, $2 = the account's web
### group (empty: none; the tcpdf cache takes it), $3 = the account's own
### uids (_acct_walk_uids). Reads _plrCodeLink.
### Every owner and mode below goes through the owner-checked walkers with
### those uids: nothing is done in a platform root that is another user's or
### below a directory of one, what another user owns in the tree keeps its
### owner and mode with everything below it, and no directory is made in one
### of those (_night_mkdir_own_here).
_plr_perm_here() {
  local _grp="${1}" _o="${3}" _d
  _night_place_own_here "${_o}" || return 0
  if [ -n "${_plrCodeLink}" ]; then
    echo "SKIP: symlinked sites/all code dir on ${_Plr}:${_plrCodeLink}"
  else
    mkdir -p ./sites 2> /dev/null
    _in_real_sub sites _night_mkdir_own_here "${_o}" ./all
    if [ "${_FOREIGN_CMS}" = "YES" ]; then
      ### A Grav or Textpattern platform has no Drupal sites/all/{modules,
      ### themes,libraries}; sites/all/drush is where its drushrc renders.
      _in_real_sub sites/all _night_mkdir_own_here "${_o}" ./drush
    else
      _in_real_sub sites/all \
        _night_mkdir_own_here "${_o}" ./modules ./themes ./libraries ./drush
    fi
  fi
  ### Drupal's sites/all/{modules,themes,libraries} carry nothing on a Grav or
  ### Textpattern platform, and the recursive chowns below would walk a link
  ### planted at one of those names: skip the whole leg there.
  if [ "${_FOREIGN_CMS}" != "YES" ] && [ -z "${_plrCodeLink}" ]; then
    for _d in modules themes libraries drush; do
      _in_real_sub "sites/all/${_d}" _archive_sweep_here "${_o}"
    done
    ### The walk inside each real code dir (_night_chown_own_all_here):
    ### every entry there is a tenant-plantable name, the walk never follows
    ### a link into the shared distro tree, and neither a hard-linked file
    ### nor what another user owns is ever handed over.
    if ! _ctrl_foreign && ! _ctrl_has unlock.info \
      && [ ! -e ./skip.info ]; then
      if [ ! -e "${_usEr}/log/ctrl/plr.${_PlrID}.lock-${_NOW}.info" ]; then
        for _d in modules themes libraries; do
          _in_real_sub "sites/all/${_d}" \
            _night_chown_own_all_here "${_o}" "${_HM_U}:${_grp}"
        done
        _log_ctrl_mark "plr.${_PlrID}.lock-${_NOW}.info"
      fi
    elif _ctrl_has unlock.info \
      && [ ! -e ./skip.info ]; then
      if [ ! -e "${_usEr}/log/ctrl/plr.${_PlrID}.unlock-${_NOW}.info" ]; then
        ### here the planted target would be handed straight to the
        ### tenant's shell user
        for _d in modules themes libraries; do
          _in_real_sub "sites/all/${_d}" \
            _night_chown_own_all_here "${_o}" "${_HM_U}.ftp:${_grp}"
        done
        _log_ctrl_mark "plr.${_PlrID}.unlock-${_NOW}.info"
      fi
    fi
  fi
  ### A no-follow handle on every chown and chmod: the sites/* entries are
  ### tenant-creatable names once sites/ takes group write below, so none of
  ### them may be followed, and none is changed by name (a hard link put or
  ### renamed at one, sites and the sites/all dirs just made included, is
  ### left alone, as is one another user owns: _night_reown_own_here).
  ### drushrc.php sits BELOW drush, so it is withheld with the code-dir legs
  ### above.
  if [ -z "${_plrCodeLink}" ]; then
    _in_real_sub sites/all/drush \
      _night_reown_own_here "${_o}" "${_HM_U}:${_grp}" ./drushrc.php
  fi
  _night_reown_own_here "${_o}" "${_HM_U}:${_grp}" ./sites
  _in_real_sub sites _night_reown_own_each_here "${_o}" "${_HM_U}:${_grp}"
  _in_real_sub sites/all _night_reown_own_here "${_o}" "${_HM_U}:${_grp}" \
    ./modules ./themes ./libraries ./drush
  _night_chmod_own_here "${_o}" d 0751 ./sites
  _in_real_sub sites _night_mode_own_here "${_o}" d 0755 . \
    -mindepth 1 -maxdepth 1
  _in_real_sub sites _night_mode_own_here "${_o}" f 0644 . \
    -mindepth 1 -maxdepth 1 \( -name "*.php" -o -name "*.txt" -o -name "*.yml" \)
  ### Core's composer scaffold rewrites both in place, never through an
  ### unlink (the second from Drupal 11.4 on), so each keeps the tree's file
  ### mode, as the platform script gives it: group write in a tenant codebase
  ### (~/static) alone. Every request loads them, and a built-in platform's
  ### group holds the account's SFTP and client logins.
  if [[ "${_Plr}" =~ /static/ ]] && [[ ! "${_Plr}" =~ /aegir/distro/ ]]; then
    _night_chmod_own_here "${_o}" f 0664 ./autoload.php ./autoload_runtime.php
  else
    _night_chmod_own_here "${_o}" f 0644 ./autoload.php ./autoload_runtime.php
  fi
  _in_real_sub sites/all _night_chmod_own_here "${_o}" d 0755 ./drush
  ### Tenant composer codebases: the two directories core's composer
  ### scaffold writes into stay group-writable for the shell user
  ### (omega8cc/boa#1936); mirrors fix-drupal-platform-permissions.sh.
  if [[ "${_Plr}" =~ "/static/" ]] \
    && [ -e ./core/lib/Drupal.php ]; then
    _night_chmod_own_here "${_o}" d 02771 ./sites
    _in_real_sub sites _night_chmod_own_here "${_o}" d 02775 ./default
  fi
  ### Group write is the shell pair's free-ride territory under ~/static
  ### only. A hostmaster tree (aegir/distro) takes none at all; a built-in
  ### platform keeps its documented tenant-writable sites/all/* but its
  ### core, profiles, includes, vendor and root take none -- heal the
  ### code dirs the platform script used to widen (find -P never follows
  ### the o_contrib* links under sites/all, and vendor/drush keeps its
  ### own lock from the platform script).
  if [[ "${_Plr}" =~ /aegir/distro/ ]]; then
    _pDm=0755
    _pFm=0644
  else
    _pDm=02775
    _pFm=0664
  fi
  ### A Grav or Textpattern root keeps the modes its own platform script
  ### sets: this Drupal code-dir pass stripped Grav's vendor/bin exec bits.
  if [[ ! "${_Plr}" =~ /static/ ]] && [ "${_FOREIGN_CMS}" != "YES" ]; then
    _night_chmod_own_here "${_o}" d 0755 .
    ### The three Drush-lock dirs keep whatever mode the lock state gave
    ### them (0400 locked, 0755 after Unlock Local Drush on a built-in
    ### platform): prune, never widen or narrow them here.
    _night_mode_own_here "${_o}" d 0755 \
      ./modules ./themes ./libraries ./includes ./misc ./profiles ./core \
      ./vendor ../vendor \
      \( -path "*/vendor/drush" -o -path "*/vendor/symfony/console/Input" \
      -o -path "*/vendor/symfony/console/Style" \) -prune -o
    _night_mode_own_here "${_o}" f 0644 \
      ./modules ./themes ./libraries ./includes ./misc ./profiles ./core \
      ./vendor ../vendor \
      \( -path "*/vendor/drush" -o -path "*/vendor/symfony/console/Input" \
      -o -path "*/vendor/symfony/console/Style" \) -prune -o ! -path "*/vendor/bin/dr"
    ### Composer's proxy for core's dr keeps the 0755 the platform fixer gives
    ### it, in the vendor/ the fixer takes (the docroot's own, else the one
    ### above it): the shell runs it by its path, and only a file that may be
    ### executed.
    if [ -e ./vendor ]; then
      _night_mode_own_here "${_o}" f 0755 ./vendor -mindepth 2 -maxdepth 2 -path ./vendor/bin/dr
    else
      _night_mode_own_here "${_o}" f 0755 ../vendor -mindepth 2 -maxdepth 2 -path ../vendor/bin/dr
    fi
  fi
  _in_real_sub sites/all _night_mode_own_here "${_o}" d "${_pDm}" \
    ./modules ./themes ./libraries
  _in_real_sub sites/all _night_mode_own_here "${_o}" f "${_pFm}" \
    ./modules ./themes ./libraries
  ### expected symlinks
  _fix_expected_symlinks
  ### known exceptions: the tcpdf cache, entered for real (tcpdf and its
  ### cache child are names the tenant can plant in sites/all/libraries);
  ### every mode and owner below it set through a no-follow handle from the
  ### directory walked, never on a hard-linked file and never on what
  ### another user owns.
  if [ "${_FOREIGN_CMS}" != "YES" ] && [ -z "${_plrCodeLink}" ]; then
    _in_real_sub sites/all/libraries/tcpdf/cache _tcpdf_cache_here "${2}" "${_o}"
  fi
  return 0
}
### The site level of the permissions pass, inside the real site dir (the
### current directory; _site_in_resolved_dir), the same way as
### _plr_perm_here. $1 = the group, $2 = the web group. Reads _siteCodeLink.
### Every owner and mode below goes through the owner-checked walkers with
### the account's own uids: nothing is done in a site dir below a directory
### another user owns, and what another user owns keeps its owner and mode.
_site_perm_here() {
  local _grp="${1}" _wg="${2}" _d _o
  _o=$(_acct_walk_uids "${_HM_U}") || return 0
  ### The site dir is owned by the tenant's shell user in unlock.info mode,
  ### so each of these names can be a link or a hard link, and a bare chown
  ### follows a link at the name: each is changed through a no-follow handle,
  ### never on a hard-linked file (_night_reown_own_here). No-op on the
  ### regular files they normally are.
  _night_reown_own_here "${_o}" "${_HM_U}:${_grp}" . || return 0
  ### Cleanup
  _rm_glob_here "${_o}" '*.codebasecheck*.info' '*.hm-fix-*.info' \
    '*.ctm-lock-*.info' '*.lock-*.info' '*.perm-fix-*.info'
  ### directory and settings files - site level
  [ -e ./modules ] || mkdir ./modules &> /dev/null
  [ -e ./aegir.services.yml ] && _rm_own_here "${_o}" ./aegir.services.yml
  _night_reown_own_here "${_o}" "${_HM_U}${_wg:+:${_wg}}" ./local.settings.php \
    ./settings.php ./civicrm.settings.php
  ### solr.php holds the site's Solr core details for its owner; no web
  ### reader opens it, so it stays in the code group its writer gives it.
  _night_reown_own_here "${_o}" "${_HM_U}:${_grp}" ./solr.php
  _night_chmod_own_here "${_o}" f 0440 ./*.php
  ### The hostmaster site's drushrc.php carries the instance DB user (ALL
  ### PRIVILEGES) and only the backend user, its owner, ever reads it:
  ### no group read at all, box-wide 'users' or the account's own group alike.
  if [[ "${_Dir}" =~ /aegir/(distro|host_master)/ ]]; then
    _night_chmod_own_here "${_o}" f 0400 ./drushrc.php
  fi
  _night_chmod_own_here "${_o}" f 0640 ./civicrm.settings.php
  ### modules,themes,libraries - site level
  ### A symlink at any of the three would redirect the legs below into
  ### whatever was planted: withhold exactly these four and nothing else in
  ### the arm, and enter each dir for real, so one swapped since the check
  ### is refused as well.
  if [ -z "${_siteCodeLink}" ]; then
    for _d in modules themes libraries; do
      _in_real_sub "${_d}" _archive_sweep_here "${_o}"
    done
    _in_real_sub modules _rm_own_here "${_o}" ./local-allow.info
    if ! _ctrl_foreign && ! _ctrl_has unlock.info \
      && [ ! -e "${_Plr}/skip.info" ]; then
      for _d in modules themes libraries; do
        _in_real_sub "${_d}" _night_chown_own_all_here "${_o}" "${_HM_U}:${_grp}"
      done
    elif _ctrl_has unlock.info \
      && [ ! -e "${_Plr}/skip.info" ]; then
      for _d in modules themes libraries; do
        _in_real_sub "${_d}" _night_chown_own_all_here "${_o}" "${_HM_U}.ftp:${_grp}"
      done
    fi
  fi
  ### All four are names in a site dir the tenant owns under unlock.info
  ### (modules maybe just made above); none is ever legitimately a symlink,
  ### each is changed through a no-follow handle and never as a hard-linked
  ### file (_night_reown_own_here), and find takes the three as starting
  ### points without following one.
  _night_reown_own_here "${_o}" "${_HM_U}:${_grp}" ./drushrc.php \
    ./modules ./themes ./libraries
  _night_mode_own_here "${_o}" d 02775 ./modules ./themes ./libraries
  _night_mode_own_here "${_o}" f 0664 ./modules ./themes ./libraries
  ### files and private - site level. Each is legitimately a link into the
  ### account's static store, handled by its resolved leg below; the walk
  ### here leaves a link alone and walks only a real child dir, without
  ### following a link planted inside it (a tar archive a tenant unpacked can
  ### carry one), and never hands over a hard-linked file.
  _night_reown_own_tree_here "${_o}" "${_HM_U}${_wg:+:${_wg}}" ./files ./private
  return 0
}
### The web group's gid ($1, its name), then the gids a files store's walk
### hands over to it: the account's own group and users, a comma list; empty
### when a group does not resolve, and the walk then sets modes alone.
_store_regroup_gids() {
  local _w _a _u
  [ -n "${1}" ] || return 0
  _w=$(getent group "${1}" 2> /dev/null | cut -d: -f3)
  _u=$(getent group users 2> /dev/null | cut -d: -f3)
  _a=$(getent group "$(_acct_group "${_HM_U}")" 2> /dev/null | cut -d: -f3)
  [[ "${_w}" =~ ^[1-9][0-9]*$ ]] && [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || return 0
  [ "${_w}" != "${_u}" ] || return 0
  if [[ "${_a}" =~ ^[1-9][0-9]*$ ]] && [ "${_a}" != "${_u}" ] \
    && [ "${_a}" != "${_w}" ]; then
    printf '%s %s,%s\n' "${_w}" "${_a}" "${_u}"
  else
    printf '%s %s\n' "${_w}" "${_u}"
  fi
}
### Private files' modes in the current (real) directory: every directory
### 02770 and regular file 0660 once the account has its own web group
### ($1 wg-*), 02775 and 0664 otherwise, as always; only on what root or the
### account's own identities own, nothing below another user's directory.
### With $2 ("<web gid> <gids>", _store_regroup_gids), a files store's
### private subtree: the same walks hand those gids' entries of the
### account's identities to the web group (_night_mode_grp_own_here).
_private_modes_here() {
  local _d=02775 _f=0664 _o _rg=()
  if [[ "${1}" == wg-* ]]; then
    _d=02770
    _f=0660
  fi
  read -r -a _rg <<< "${2:-}"
  _o=$(_acct_walk_uids "${_HM_U}") || return 0
  _night_chmod_own_here "${_o}" d "${_d}" . || return 0
  _night_mode_grp_own_here "${_o}" "${_rg[0]:-}" "${_rg[1]:-}" d "${_d}" . -mindepth 1
  _night_mode_grp_own_here "${_o}" "${_rg[0]:-}" "${_rg[1]:-}" f "${_f}" . -mindepth 1
  return 0
}
### The site's private store, the same way; config/ is walked as chown -h -R
### walked it, never handing over a hard-linked file
### (_night_reown_own_tree_here).
_private_store_perm_here() {
  ### $1 = the web group.
  local _wg="${1}" _o
  _o=$(_acct_walk_uids "${_HM_U}") || return 0
  _private_modes_here "${_wg}"
  _night_reown_own_here "${_o}" "${_HM_U}${_wg:+:${_wg}}" . || return 0
  _night_reown_own_here "${_o}" "${_HM_U}${_wg:+:${_wg}}" ./files ./temp
  _in_real_sub files _night_reown_own_here "${_o}" "${_HM_U}${_wg:+:${_wg}}" \
    ./backup_migrate
  _in_real_sub files/backup_migrate _night_reown_own_here "${_o}" \
    "${_HM_U}${_wg:+:${_wg}}" ./manual ./scheduled
  _night_reown_own_tree_here "${_o}" "${_HM_U}${_wg:+:${_wg}}" ./config
  return 0
}

### The site's files store, inside the real directory it resolves to (the
### current one): every directory 02775 and regular file 0664, set from
### inside the directory walked through a no-follow handle, the store handed
### to the account and the web group, and its known children through their
### own handles (each is a name in a dir every web-group member can write, so
### a hard link put there is left alone: _night_reown_own_here), the nested
### ones only inside their real parent; only what root or the account's own
### identities own, and nothing in a store below a directory another user
### owns (another account's store on a share is that account's pass's).
### The same walks hand to the web group what the account's identities made
### in the store under the account's own group or users (a nested tree a
### task, Drush or a shell login made, which the web server cannot write),
### as the Verify fixer's walk of the store does.
_files_store_perm_here() {
  ### $1 = the web group; once the account has its own, a Drupal 7
  ### files/private takes the private store's modes (no world bits), and so
  ### does each subtree nginx denies (_NIGHT_DENIED_RE), inside its own real
  ### directory.
  local _wg="${1}" _pr=() _dn _o _rgs _rg=()
  _o=$(_acct_walk_uids "${_HM_U}") || return 0
  _night_chmod_own_here "${_o}" d 02775 . || return 0
  _rgs=$(_store_regroup_gids "${_wg}")
  read -r -a _rg <<< "${_rgs}"
  [[ "${_wg}" == wg-* ]] && _pr=( -regextype posix-extended \
    \( -path ./private -o -iregex "${_NIGHT_DENIED_RE}" \) -prune -o )
  _night_mode_grp_own_here "${_o}" "${_rg[0]:-}" "${_rg[1]:-}" d 02775 . \
    -mindepth 1 "${_pr[@]}"
  _night_mode_grp_own_here "${_o}" "${_rg[0]:-}" "${_rg[1]:-}" f 0664 . \
    -mindepth 1 "${_pr[@]}"
  if [[ "${_wg}" == wg-* ]]; then
    _in_real_sub private _private_modes_here "${_wg}" "${_rgs}"
    while LC_ALL=C IFS= read -r -d '' _dn; do
      _in_real_sub "${_dn#./}" _private_modes_here "${_wg}" "${_rgs}"
    done < <(find . -mindepth 1 -regextype posix-extended -path ./private -prune \
      -o -type d -iregex "${_NIGHT_DENIED_RE}" -prune -print0 2> /dev/null)
  fi
  _night_reown_own_here "${_o}" "${_HM_U}${_wg:+:${_wg}}" . ./tmp ./images \
    ./pictures ./css ./js ./advagg_css ./advagg_js ./ctools ./imagecache \
    ./locations ./xmlsitemap ./deployment ./styles ./private ./civicrm
  _in_real_sub ctools _night_reown_own_here "${_o}" "${_HM_U}${_wg:+:${_wg}}" ./css
  _in_real_sub civicrm _night_reown_own_here "${_o}" "${_HM_U}${_wg:+:${_wg}}" \
    ./templates_c ./upload ./persist ./custom ./dynamic
  return 0
}
_fix_permissions() {
  ### Derive the owning group from the PLATFORM PATH (re-derived from the site
  ### path below), never a literal and never the account: _Plr and _Dir may
  ### resolve under the shared /data/all or /data/disk/all store a legacy
  ### instance still hosts sites on, and the helper answers 'users' there (and
  ### on an unconverted box), the account's own group only for a tree under
  ### /data/disk/<account>. Local, so nothing leaks across the per-site loop.
  local _grp _drTxt _wgP _wgS _wgF _own
  ### Static copies keep the owners and modes provision gave them.
  _is_static_copies_root "${_Plr}" && return 0
  _grp=$(_acct_group "$(_night_phys "${_Plr}")")
  ### The web group the same way: www-data on the shared stores and until
  ### the account is converted to its own.
  _wgP=$(_web_group "$(_night_phys "${_Plr}")")
  ### The account's own uids, read once for the platform legs: they hand
  ### over and set modes only on what root or those uids own (with none
  ### read, on nothing). What every leg below leaves as another user's is
  ### said on one NOTE line at the end.
  _own=$(_acct_walk_uids "${_HM_U}") || _own=""
  _perm_left_open
  ### modules,themes,libraries - profile level in ~/static
  searchStringT="/static/"
  case ${_Plr} in
  *"$searchStringT"*)
  _fix_static_permissions "${_wgP}" "${_own}"
  ;;
  esac
  ### modules,themes,libraries - platform level
  if [ -f "${_Plr}/profiles/core-permissions-update-fix.info" ]; then
    _site_in_resolved_dir "${_Plr}/profiles" _rm_glob_here "${_own}" '*permissions*.info'
    _site_in_resolved_dir "${_Plr}/sites/all" _rm_glob_here "${_own}" 'permissions-fix*'
  fi
  ### sites and sites/all are names a tenant can plant as symlinks (the
  ### docroot is group-writable), and every root op below would walk THROUGH
  ### them. A symlinked skeleton is never legitimate, so leave such a
  ### platform alone. The four names under sites/all -- modules, themes,
  ### libraries and drush -- are plantable as well: a codebase the tenant
  ### built under ~/static carries whatever it was unpacked with, and
  ### sites/all is group-writable for the shell pair between
  ### _fix_static_permissions widening every dir and the sites/* narrowing
  ### below. None is ever legitimately a symlink (the o_contrib* links live
  ### under the platform root's own modules/, never under sites/all) -- the
  ### shape fix-drupal-site-ownership.sh refuses outright at site level -- so
  ### withhold every leg that walks through them here, but still re-assert
  ### the skeleton modes and stamp the per-pass marker: a withheld platform
  ### must end no wider than an accepted one, and the whole-tree chmod pass
  ### in _fix_static_permissions keys on that marker. A foreign-CMS platform
  ### is different: its sites/all/drush IS created below (its drushrc renders
  ### there) and no SKIP line is printed; only the legs for the three Drupal
  ### directories it does not carry are withheld. The checks here decide;
  ### the legs themselves run only inside real directories (_plr_perm_here),
  ### so a name swapped after a check is refused, never followed.
  local _plrCodeLink=""
  local _cd
  for _cd in modules themes libraries drush; do
    if [ -n "${_Plr}" ] && [ -L "${_Plr}/sites/all/${_cd}" ]; then
      _plrCodeLink="${_plrCodeLink} ${_cd}"
    fi
  done
  if [ ! -f "${_usEr}/log/ctrl/plr.${_PlrID}.perm-fix-${_NOW}.info" ] \
    && [ -e "${_Plr}" ] \
    && [ ! -L "${_Plr}/sites" ] \
    && [ ! -L "${_Plr}/sites/all" ]; then
    _site_in_resolved_dir "${_Plr}" _plr_perm_here "${_grp}" "${_wgP}" "${_own}"
    _log_ctrl_mark "plr.${_PlrID}.perm-fix-${_NOW}.info"
  fi
  ### sites/ is 02771 and group-writable on tenant composer codebases (the
  ### account's shell identities; any tenant while the instance still carries
  ### the box-wide 'users' group), so sites/<uri> is a name a tenant can unlink
  ### and re-create: a symlink there would redirect every rm/mkdir/chown/find
  ### in this block through it. A site_path is never legitimately a symlink
  ### (alias links point AT it), so refuse one and leave the site alone, and
  ### run the legs only inside the real site dir (_site_perm_here).
  ### Same shape one level down: the site's modules, themes and libraries
  ### are 02775 group-writable and the site dir is the tenant's under
  ### unlock.info; the archive sweep, both chown -R legs and the
  ### local-allow.info rm act inside them, and only modules is refused by
  ### the _validate_ctrl_dir gate at the head of the loop. Withhold exactly
  ### those four legs and let the rest of the arm run: unlike
  ### fix-drupal-site-ownership.sh, which refuses the whole site and widens
  ### nothing first, this pass has just run _fix_static_permissions over a
  ### ~/static platform (every file 0664), and the *.php 0440 pass in the
  ### arm is the only thing that narrows settings.php back -- a refused site
  ### must end no wider than an accepted one, the platform leg's rule. The
  ### foreign-CMS arm further down expands no glob through those names, so
  ### it is neither withheld nor reported.
  local _siteCodeLink=""
  for _cd in modules themes libraries; do
    if [ -n "${_Dir}" ] && [ -L "${_Dir}/${_cd}" ]; then
      _siteCodeLink="${_siteCodeLink} ${_cd}"
    fi
  done
  if [ -n "${_siteCodeLink}" ] && [ "${_FOREIGN_CMS}" != "YES" ]; then
    echo "SKIP: symlinked site code dir in ${_Dir}:${_siteCodeLink}"
  fi
  if [ -e "${_Dir}" ] \
    && [ ! -L "${_Dir}" ] \
    && [ -e "${_Dir}/drushrc.php" ] \
    && [ -e "${_Dir}/files" ] \
    && [ -e "${_Dir}/private" ] \
    && [ "${_FOREIGN_CMS}" != "YES" ]; then
    ### Site-level writes: re-derive from the SITE path (see the top of this
    ### function) -- a site can sit on the shared store even when its platform
    ### variable does not.
    _grp=$(_acct_group "$(_night_phys "${_Dir}")")
    _wgS=$(_web_group "$(_night_phys "${_Dir}")")
    _site_in_resolved_dir "${_Dir}" _site_perm_here "${_grp}" "${_wgS}"
    ### files/ and private/ are legitimately symlinks into a per-account
    ### static store (a shared store may sit under another account), so each
    ### is resolved -- but sites/ is 02771 and the store 02775, both
    ### tenant-writable, so the link and every name above it can be
    ### repointed, and a walk along the raw path would follow a link at files
    ### or private: only the resolved store is walked. Resolve once, act only
    ### while it is still a store or a real child of the site dir, and only
    ### inside that resolved directory, entered for real (_in_pinned_dir).
    _rDir=$(_path_real "${_Dir}" 2>/dev/null)
    _rFls=$(_path_real "${_Dir}/files" 2>/dev/null)
    if [ -n "${_rDir}" ] && [ -n "${_rFls}" ]; then
      if _night_store_place "${_rFls}" "${_rDir}"; then
        _wgF=$(_store_web_group "${_rFls}" "${_rDir}")
        if [ "${_wgF}" = "SKIP" ]; then
          echo "NOTE: ${_Dir}/files is another account's store (${_rFls}) and one of the two has its own web group: left as it is"
        else
          _in_pinned_dir "${_rFls}" _files_store_perm_here "${_wgF}"
        fi
      else
        echo "SKIP: ${_Dir}/files resolves outside any static store, or into BOA's own folders there: ${_rFls}"
      fi
    fi
    _rPrv=$(_path_real "${_Dir}/private" 2>/dev/null)
    if [ -n "${_rDir}" ] && [ -n "${_rPrv}" ]; then
      if _night_store_place "${_rPrv}" "${_rDir}"; then
        _wgF=$(_store_web_group "${_rPrv}" "${_rDir}")
        if [ "${_wgF}" = "SKIP" ]; then
          echo "NOTE: ${_Dir}/private is another account's store (${_rPrv}) and one of the two has its own web group: left as it is"
        else
          _in_pinned_dir "${_rPrv}" _private_store_perm_here "${_wgF}"
        fi
      else
        echo "SKIP: ${_Dir}/private resolves outside any static store, or into BOA's own folders there: ${_rPrv}"
      fi
    fi
    ### drushrc.php is never legitimately a symlink, and the site dir is the
    ### tenant's under unlock.info: it is read once inside the resolved site
    ### dir, bounded and never through a link or a FIFO, and the missing line
    ### is added as a fresh file with its own owner and mode
    ### (_acct_add_same_here), never by ">>" on a name that can be swapped.
    ### Anything but a regular file is left alone, as the link refusal was.
    if _drTxt=$(_site_in_resolved_dir "${_Dir}" _acct_read_plain_here drushrc.php); then
      _DB_HOST_PRESENT=$(grep "^\$_SERVER\['db_host'\] = \$options\['db_host'\];" \
        <<< "${_drTxt}" 2>&1)
      if [[ "${_DB_HOST_PRESENT}" =~ "db_host" ]]; then
        if [ "${_FORCE_SITES_VERIFY}" = "YES" ]; then
          _run_drush8_hmr_cmd "hosting-task @${_Dom} verify --force"
        fi
      else
        _site_in_resolved_dir "${_Dir}" _acct_add_same_here drushrc.php \
          "\$_SERVER['db_host'] = \$options['db_host'];"
        _run_drush8_hmr_cmd "hosting-task @${_Dom} verify --force"
      fi
    fi
  ### Neither a Grav capsule nor a Textpattern site has a site-level files/
  ### store (a TXP site does have private/, its credential store), so the
  ### Drupal-shaped test above skips them and they get no nightly hygiene
  ### at all -- while FPM keeps writing into them as the per-version web user.
  ### Detect both positively (same predicates the two helpers use) and hand the
  ### site to the helpers: they own the per-CMS model, this leg only re-homes
  ### the tree to the account and its groups. Same symlink refusal as above.
  elif [ -e "${_Dir}" ] \
    && [ ! -L "${_Dir}" ] \
    && [ -e "${_Dir}/drushrc.php" ] \
    && [ ! -f "${_Dir}/settings.php" ] \
    && { { [ -f "${_Dir}/bin/grav" ] \
        && [ -f "${_Dir}/system/defines.php" ]; } \
      || { [ -f "${_Dir}/public/index.php" ] \
        && [ -f "${_Dir}/public/css.php" ] \
        && [ -d "${_Dir}/admin" ]; }; }; then
    ### No control-INI dir here: a Grav or Textpattern site carries no BOA
    ### control INI, and the per-site loop
    ### clears what an earlier release seeded.
    if [ -x "/usr/local/bin/fix-drupal-site-ownership.sh" ]; then
      /usr/local/bin/fix-drupal-site-ownership.sh \
        --site-path="${_Dir}" \
        --script-user="${_HM_U}" \
        --web-group="$(_web_group "$(_night_phys "${_Dir}")")" &> /dev/null
    fi
    if [ -x "/usr/local/bin/fix-drupal-site-permissions.sh" ]; then
      /usr/local/bin/fix-drupal-site-permissions.sh \
        --site-path="${_Dir}" &> /dev/null
    fi
    echo "Foreign-CMS site hygiene applied for ${_Dom}"
  fi
  _perm_left_note "${_Dir:-${_Plr}}"
}

_convert_controls_orig() {
  if [ -e "${_CTRL_DIR}/$1.info" ] \
    || _ctrl_has "$1.info"; then
    if [ ! -e "${_CTRL_F}" ] && [ -e "${_CTRL_F_TPL}" ]; then
      _reseed_ctrl_ini "${_CTRL_F_TPL}" "${_CTRL_F}"
    fi
    _ctrl_ini_sed "${_CTRL_F}" "s/.*$1.*/$1 = TRUE/g" &> /dev/null
    _acct_in_resolved_dir "${_CTRL_DIR}" _rm_own_here "$(_acct_walk_uids "${_HM_U}")" "./$1.info"
  fi
}

_convert_controls_orig_no_global() {
  if [ -e "${_CTRL_DIR}/$1.info" ]; then
    if [ ! -e "${_CTRL_F}" ] && [ -e "${_CTRL_F_TPL}" ]; then
      _reseed_ctrl_ini "${_CTRL_F_TPL}" "${_CTRL_F}"
    fi
    _ctrl_ini_sed "${_CTRL_F}" "s/.*$1.*/$1 = TRUE/g" &> /dev/null
    _acct_in_resolved_dir "${_CTRL_DIR}" _rm_own_here "$(_acct_walk_uids "${_HM_U}")" "./$1.info"
  fi
}

_convert_controls_value() {
  if [ -e "${_CTRL_DIR}/$1.info" ] \
    || _ctrl_has "$1.info"; then
    if [ ! -e "${_CTRL_F}" ] && [ -e "${_CTRL_F_TPL}" ]; then
      _reseed_ctrl_ini "${_CTRL_F_TPL}" "${_CTRL_F}"
    fi
    if [ "$1" = "nginx_cache_day" ]; then
      _TTL=86400
    elif [ "$1" = "nginx_cache_hour" ]; then
      _TTL=3600
    elif [ "$1" = "nginx_cache_quarter" ]; then
      _TTL=900
    fi
    _ctrl_ini_sed "${_CTRL_F}" \
      "s/.*speed_booster_anon.*/speed_booster_anon_cache_ttl = ${_TTL}/g" &> /dev/null
    _acct_in_resolved_dir "${_CTRL_DIR}" _rm_own_here "$(_acct_walk_uids "${_HM_U}")" "./$1.info"
  fi
}

_convert_controls_renamed() {
  if [ -e "${_CTRL_DIR}/$1.info" ]; then
    if [ ! -e "${_CTRL_F}" ] && [ -e "${_CTRL_F_TPL}" ]; then
      _reseed_ctrl_ini "${_CTRL_F_TPL}" "${_CTRL_F}"
    fi
    if [ "$1" = "cookie_domain" ]; then
      _ctrl_ini_sed "${_CTRL_F}" \
        "s/.*server_name_cookie.*/server_name_cookie_domain = TRUE/g" &> /dev/null
    fi
    _acct_in_resolved_dir "${_CTRL_DIR}" _rm_own_here "$(_acct_walk_uids "${_HM_U}")" "./$1.info"
  fi
}

_fix_control_settings() {
  _CTRL_NAME_ORIG="redis_lock_enable \
    redis_cache_disable \
    disable_admin_dos_protection \
    allow_anon_node_add \
    allow_private_file_downloads"
  _CTRL_NAME_VALUE="nginx_cache_day \
    nginx_cache_hour \
    nginx_cache_quarter"
  _CTRL_NAME_RENAMED="cookie_domain"
  for ctrl in ${_CTRL_NAME_ORIG}; do
    _convert_controls_orig "$ctrl"
  done
  for ctrl in ${_CTRL_NAME_VALUE}; do
    _convert_controls_value "$ctrl"
  done
  for ctrl in ${_CTRL_NAME_RENAMED}; do
    _convert_controls_renamed "$ctrl"
  done
}

_fix_platform_system_control_settings() {
  _CTRL_NAME_ORIG="enable_user_register_protection \
     entitycache_dont_enable \
     views_cache_bully_dont_enable \
     views_content_cache_dont_enable"
  for ctrl in ${_CTRL_NAME_ORIG}; do
    _convert_controls_orig "$ctrl"
  done
}

_fix_site_system_control_settings() {
  _CTRL_NAME_ORIG="disable_user_register_protection"
  for ctrl in ${_CTRL_NAME_ORIG}; do
    _convert_controls_orig_no_global "$ctrl"
  done
}

### The five passes sed -i made, in order, as one in-memory edit of the INI
### (_ctrl_ini_sed): -e expressions run in sequence on every line, and a line
### the fourth deletes never reaches the fifth, as with separate passes.
_cleanup_ini() {
  ### A line that starts with a blank is dropped, except one whose key is
  ### drupal_upgrade_modes: the panel reads such a line as a list it cannot
  ### trust and refuses every upgrade of the site or platform, and with the
  ### line gone the next day it would accept them all.
  if [ -e "${_CTRL_F}" ]; then
    _ctrl_ini_sed "${_CTRL_F}" \
      -e "s/^;;.*//g" \
      -e '/^[[:space:]]*drupal_upgrade_modes[[:space:]]*\(=\|$\)/I!s/^ .*//g' \
      -e "s/^#.*//g" \
      -e "/^$/d" \
      -e "s/^\[/\n\[/g" &> /dev/null
  fi
}

_add_note_platform_ini() {
  if [ -e "${_CTRL_F}" ]; then
    ### One in-memory append (_ctrl_ini_add), never ">>" on the INI name.
    _ctrl_ini_add "${_CTRL_F}" "$(printf '%s\n' \
      "" \
      ";;" \
      ";;  This is a platform level ACTIVE INI file which can be used to modify" \
      ";;  default BOA system behaviour for all sites hosted on this platform." \
      ";;" \
      ";;  Please review complete documentation included in this file TEMPLATE:" \
      ";;  default.boa_platform_control.ini, since this ACTIVE INI file" \
      ";;  may not include all options available after upgrade to BOA-${_xSrl}" \
      ";;" \
      ";;  Note that BOA reads this file on every request, so a change applies on" \
      ";;  the next one; a page the front cache holds for anonymous visitors can" \
      ";;  hide it for a few seconds. A .dev. alias cuts that cache to 1 second." \
      ";;")"
  fi
}

_add_note_site_ini() {
  if [ -e "${_CTRL_F}" ]; then
    ### One in-memory append (_ctrl_ini_add), never ">>" on the INI name.
    _ctrl_ini_add "${_CTRL_F}" "$(printf '%s\n' \
      "" \
      ";;" \
      ";;  This is a site level ACTIVE INI file which can be used to modify" \
      ";;  default BOA system behaviour for this site only." \
      ";;" \
      ";;  Please review complete documentation included in this file TEMPLATE:" \
      ";;  default.boa_site_control.ini, since this ACTIVE INI file" \
      ";;  may not include all options available after upgrade to BOA-${_xSrl}" \
      ";;" \
      ";;  Note that BOA reads this file on every request, so a change applies on" \
      ";;  the next one; a page the front cache holds for anonymous visitors can" \
      ";;  hide it for a few seconds. A .dev. alias cuts that cache to 1 second." \
      ";;")"
  fi
}

_fix_platform_control_files() {
  if [ -e "/data/conf/default.boa_platform_control.ini" ]; then
    ### Both names live in the tenant-writable setgid sites/all/modules dir.
    ### The legs below edit the INI only through _ctrl_ini_sed/_ctrl_ini_add
    ### (never through a link or a FIFO at the name); the re-strip lets the
    ### seed legs recreate a planted name.
    _desymlink_planted \
      "${_Plr}/sites/all/modules/default.boa_platform_control.ini" \
      "${_Plr}/sites/all/modules/boa_platform_control.ini"
    if [ ! -e "${_Plr}/sites/all/modules/default.boa_platform_control.ini" ] \
      || [ "${_CTRL_TPL_FORCE_UPDATE}" = "YES" ]; then
      _reseed_ctrl_ini /data/conf/default.boa_platform_control.ini \
        "${_Plr}/sites/all/modules/default.boa_platform_control.ini"
    fi
    _CTRL_F_TPL="${_Plr}/sites/all/modules/default.boa_platform_control.ini"
    _CTRL_F="${_Plr}/sites/all/modules/boa_platform_control.ini"
    _CTRL_DIR="${_Plr}/sites/all/modules"
    _fix_control_settings
    _fix_platform_system_control_settings
    _cleanup_ini
    _add_note_platform_ini
  fi
}

_fix_site_control_files() {
  if [ -e "/data/conf/default.boa_site_control.ini" ]; then
    ### The strip at the head of the iteration is a full _fix_modules pass, an
    ### LE renewal (sleep 30) and a goaccess run old by the time this is
    ### called, and both names live in the tenant-writable setgid modules dir.
    ### The legs below edit the INI only through _ctrl_ini_sed/_ctrl_ini_add;
    ### the re-strip lets the seed legs recreate a planted name.
    _desymlink_planted \
      "${_Dir}/modules/default.boa_site_control.ini" \
      "${_Dir}/modules/boa_site_control.ini"
    if [ ! -e "${_Dir}/modules/default.boa_site_control.ini" ] \
      || [ "${_CTRL_TPL_FORCE_UPDATE}" = "YES" ]; then
      _reseed_ctrl_ini /data/conf/default.boa_site_control.ini \
        "${_Dir}/modules/default.boa_site_control.ini"
    fi
    _CTRL_F_TPL="${_Dir}/modules/default.boa_site_control.ini"
    _CTRL_F="${_Dir}/modules/boa_site_control.ini"
    _CTRL_DIR="${_Dir}/modules"
    _fix_control_settings
    _fix_site_system_control_settings
    _cleanup_ini
    _add_note_site_ini
  fi
}

### The nightly http2/quic fix-up of the vhost ./$1 in the current (pinned)
### vhost.d: the same tests and the same sed programs sed -i ran, one after
### another, on a bounded no-follow read of the file, put back as
### _acct_put_same_here puts it (its owner and mode kept). A link or a FIFO
### at the name is left alone.
_vhost_http_fix_here() {
  local _v _fixHttpReqired=NO
  _v=$(_acct_read_plain_here "${1}" && echo x) || return 0
  _v="${_v%x}"
  if grep -q -e "ssl http2" <<< "${_v}"; then
    _fixHttpReqired=YES
  elif grep -q -E '^\s*listen[^;]*443[^;]*ssl' <<< "${_v}" \
    && ! grep -q -E '^\s*http2\s+on;$' <<< "${_v}"; then
    # Only a TLS-terminating vhost needs 'http2 on;'. Without this test a
    # plain :80 vhost never satisfied the check, so it was rewritten (and
    # its mtime refreshed) every single night for no change at all.
    _fixHttpReqired=YES
  elif grep -q -E '^\s+listen.*443\s+quic;$' <<< "${_v}"; then
    _fixHttpReqired=YES
  fi
  [ "${_fixHttpReqired}" = "YES" ] || return 0
  echo "FIXING vhost for ${_Dom}"
  # Remove 'http2' from 'listen' directives, existing 'http2 on;' lines,
  # 'quic' lines and unwanted directives (all with varying spaces), then
  # update 'ssl_prefer_server_ciphers' and 'http3_hq'
  _v=$(printf '%s' "${_v}" \
    | sed -E 's/(listen\s+[^;]*\s+ssl)\s+http2;$/\1;/' \
    | sed -E '/^\s*http2\s+on;/d' \
    | sed -E '/^\s+listen.*443\s+quic;/d' \
    | sed -E \
      -e '/^\s*ssl_stapling\b/d' \
      -e '/^\s*ssl_stapling_verify\b/d' \
      -e '/^\s*resolver\b/d' \
      -e '/^\s*resolver_timeout\b/d' \
    | sed -E 's/^\s*ssl_prefer_server_ciphers\s+.*$/ssl_prefer_server_ciphers on;/' \
    | sed -E 's/http3_hq\s+on;$/http3_hq on;/'; echo x)
  _v="${_v%x}"
  if grep -q 'ssl_prefer_server_ciphers' <<< "${_v}"; then
    # Add 'http2 on;' after 'ssl_prefer_server_ciphers on;', only if not already present
    if ! grep -q -E '^\s*http2\s+on;$' <<< "${_v}"; then
      _v=$(printf '%s' "${_v}" | sed '/ssl_prefer_server_ciphers on;/ a\  http2 on;'; echo x)
      _v="${_v%x}"
    fi
  elif grep -q -E '^\s*#?http3_hq\s+on;$' <<< "${_v}"; then
    # Add 'http2 on;' after 'http3_hq on;', only if not already present
    if ! grep -q -E '^\s*http2\s+on;$' <<< "${_v}"; then
      _v=$(printf '%s' "${_v}" | sed '/http3_hq on;/ a\  http2 on;'; echo x)
      _v="${_v%x}"
    fi
  fi
  _acct_put_same_here "${1}" "${_v}"
}

_cleanup_ghost_vhosts() {
  _provision_running && return
  ### config/ and .drush/ are oN's: the vhost list is taken, each vhost read
  ### and fixed, and every move into undo/ made only inside the real
  ### directories (_acct_in_real_dir, _acct_undo_here).
  local _vhD="${_usEr}/config/server_master/nginx/vhost.d"
  for _Site in `_acct_in_real_dir "${_vhD}" find . -maxdepth 1 \
    -mindepth 1 -type f | sort`; do
    _Site="${_vhD}/${_Site#./}"
    _Dom="${_Site##*/}"
    # Skip leading-dot companion vhosts (.example.com): intentional staged /
    # preserved rollback originals from proxy-conversion (xoct) and export/import
    # (xcopy) that never have a matching .example.com alias -- reaping them would
    # destroy the rollback or kill an about-to-activate import.
    case "${_Dom}" in .*) continue ;; esac
    # Never reap while a migrate/export of this account is in flight.
    [ -e "${_usEr}/log/exported.pid" ] && continue
    _gh_vmark="ghost-vhost-${_Dom}.seen"
    _gh_amark="ghost-vhost-noalias-${_Dom}.seen"
    # Freshness is sampled ONCE, here, before this run's own vhost rewrites
    # further down touch the file. BOA rewrites vhosts every night (the http2 /
    # quic fixes below, and the forward-secrecy TLS pass in 90-global-post.sh),
    # so a mtime read after that point always looks fresh, which reset the
    # consecutive-run counters on every run and left the reap permanently
    # unarmed -- while the log blamed the opt-in flag instead.
    _gh_vfresh=NO
    [ -n "$(_acct_in_real_dir "${_vhD}" find "./${_Dom}" -maxdepth 0 \
      -mmin -1440 2>/dev/null)" ] && _gh_vfresh=YES
    # Resolved once per vhost so the reason reported below is the real one.
    _gh_vflag=NO
    if _cnf_flag_yes /root/.${_HM_U}.octopus.cnf _GHOST_VHOSTS_CLEANUP \
      || _cnf_flag_yes /root/.barracuda.cnf _GHOST_VHOSTS_CLEANUP; then
      _gh_vflag=YES
    fi
    if [[ "${_Dom}" =~ ".restore"($) ]]; then
      if [ "${_gh_vfresh}" = "YES" ]; then
        # Freshly written = a restore still in flight; give it a grace run.
        _ghost_seen_reset_acct "${_gh_vmark}"
      else
        _gh_vseen=NO
        _ghost_seen_enough_acct "${_gh_vmark}" && _gh_vseen=YES
        if [ "${_gh_vseen}" = "YES" ] && [ "${_gh_vflag}" = "YES" ]; then
          # The alias may be gone already; the vhost move decides the outcome,
          # and a refused move keeps its counters for the next run.
          _acct_in_real_dir "${_usEr}/.drush" \
            _acct_undo_here "${_Dom}.alias.drushrc.php" &> /dev/null
          if _acct_in_real_dir "${_vhD}" _acct_undo_here "${_Dom}" &> /dev/null; then
            _ghost_seen_reset_acct "${_gh_vmark}"
            _ghost_seen_reset_acct "${_gh_amark}"
            echo "GHOST vhost for ${_Dom} detected and moved to ${_usEr}/undo/"
          else
            echo "GHOST vhost for ${_Dom} detected and not moved: ${_GH_REFUSED}"
          fi
        elif [ "${_gh_vflag}" = "YES" ]; then
          echo "GHOST vhost for ${_Dom} detected (grace; moves on the next consecutive run)"
        else
          echo "GHOST vhost for ${_Dom} detected (dry-run; set _GHOST_VHOSTS_CLEANUP=YES to move)"
        fi
      fi
    fi
    if [ -e "${_vhD}/${_Dom}" ]; then
      _acct_in_real_dir "${_vhD}" _vhost_http_fix_here "${_Dom}"
      _Plx=$(_acct_read_in "${_vhD}" "${_Dom}" \
        | grep "root " \
        | cut -d: -f2 \
        | awk '{ print $2}' \
        | sed "s/[\;]//g" 2>&1)
      if [[ "${_Plx}" =~ "aegir/distro" ]] \
        || [[ "${_Dom}" =~ (^)"https." ]] \
        || [[ "${_Dom}" =~ "--CDN"($) ]] \
        || [ -z "${_Plx}" ]; then
        _SKIP_VHOST=YES
      else
        if [ ! -e "${_usEr}/.drush/${_Dom}.alias.drushrc.php" ]; then
          # No matching site alias. Skip a freshly written/staged vhost (mtime
          # < 24h = mid-import/activation, sampled at the top of this iteration
          # before our own fixes rewrote it), require the no-alias state across
          # consecutive nights, then gate on the opt-in flag. Own counter, so
          # this test and the .restore test above never reset or double-count
          # each other through a shared marker.
          if [ "${_gh_vfresh}" = "YES" ]; then
            _ghost_seen_reset_acct "${_gh_amark}"
          else
            _gh_aseen=NO
            _ghost_seen_enough_acct "${_gh_amark}" && _gh_aseen=YES
            if [ "${_gh_aseen}" = "YES" ] && [ "${_gh_vflag}" = "YES" ]; then
              if _acct_in_real_dir "${_vhD}" _acct_undo_here "${_Dom}" &> /dev/null; then
                _ghost_seen_reset_acct "${_gh_amark}"
                echo "GHOST vhost for ${_Dom} with no drushrc detected and moved to ${_usEr}/undo/"
              else
                echo "GHOST vhost for ${_Dom} with no drushrc detected and not moved: ${_GH_REFUSED}"
              fi
            elif [ "${_gh_vflag}" = "YES" ]; then
              echo "GHOST vhost for ${_Dom} with no drushrc detected (grace; moves on the next consecutive run)"
            else
              echo "GHOST vhost for ${_Dom} with no drushrc detected (dry-run; set _GHOST_VHOSTS_CLEANUP=YES to move)"
            fi
          fi
        else
          _ghost_seen_reset_acct "${_gh_amark}"
        fi
      fi
    fi
  done
}

### Whether the site dir $1 holds anything but directories: settings.php, a
### files/ or private/ store link, any file at all. Listed inside the
### resolved dir, never through a link at its name; a dir that cannot be
### listed that way counts as holding something, so it is never taken for
### the empty leftover of a site that is gone.
_ghost_site_dir_holds() {
  local _f
  _f=$(_site_in_resolved_dir "${1}" find . -mindepth 1 ! -type d -print -quit 2> /dev/null) \
    || return 0
  [ -n "${_f}" ]
}

### $1, a value Provision urlencode()d into a vhost, decoded: status 1 unless
### it holds only what urlencode() leaves or makes (an @ stays raw in a
### db_user), never a NUL.
_ghost_urldecode() {
  local LC_ALL=C _v="${1}"
  [[ "${_v}" =~ ^([A-Za-z0-9._@+-]|%[0-9A-Fa-f][0-9A-Fa-f])*$ ]] || return 1
  [[ "${_v}" == *%00* ]] && return 1
  _v="${_v//+/ }"
  printf '%b' "${_v//%/\\x}"
}

### Whether the database login $2 with password $3 at $4 port $5 opens the
### database $1, as the site itself logs in. Only the option file made here is
### read, with the server's socket for a localhost login: root's own client
### defaults and its login-path file (read even with --defaults-file) would
### override the login, so HOME points at no directory and the login-path file
### at nothing. The file is root's alone and gone at once.
_ghost_db_login_ok() {
  local _c _sock _rc
  _c=$(mktemp /root/.my.ghost-drc.XXXXXXXX 2> /dev/null) || return 1
  _sock=$(my_print_defaults client mysql 2> /dev/null \
    | sed -n 's/^--socket=//p' | tail -n 1)
  {
    echo "[client]"
    echo "user=\"${2}\""
    echo "password=\"${3}\""
    echo "host=\"${4}\""
    echo "port=${5}"
    [ -n "${_sock}" ] && echo "socket=\"${_sock}\""
  } > "${_c}"
  HOME=/nonexistent MYSQL_TEST_LOGIN_FILE=/nonexistent \
    timeout 30 mysql --defaults-file="${_c}" --connect-timeout=10 -N -B \
    -e "USE \`${1}\`" > /dev/null 2>&1
  _rc=$?
  rm -f -- "${_c}"
  return "${_rc}"
}

### ./$1 of the current (pinned) directory made from the bytes on stdin,
### owned $2:$3 with mode $4, only while nothing at all holds the name: a temp
### file created, written, owned and moded through one handle opened
### O_EXCL|O_NOFOLLOW, then linked to the name, which fails on anything found
### there (a link included).
_ACCT_NEW_PL='use Fcntl; my ($t, $n, $u, $g, $m) = @ARGV; local $/; my $d = <STDIN>; sysopen(my $h, $t, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600) or exit 1; my $ok = (print {$h} $d) && chown($u, $g, $h) && chmod(oct($m), $h) && close($h); if ($ok && link($t, $n)) { unlink($t); exit 0 } unlink($t); exit 1'
_acct_new_here() {
  local _t="./.${1}.new.$$.${RANDOM}"
  [[ "${2}" =~ ^[0-9]+$ && "${3}" =~ ^[0-9]+$ && "${4}" =~ ^[0-7]+$ ]] || return 1
  rm -f -- "${_t}"
  perl -e "${_ACCT_NEW_PL}" "${_t}" "./${1}" "${2}" "${3}" "${4}"
}

### Whether the vhost named $1 serves the site dir $2: its one root line
### resolves to the dir above sites/<name>, as a vhost serves its platform's
### docroot. One serving another platform (a Migrate killed mid-copy leaves
### the alias on the new platform's half copy) or a disabled site's vhost
### (rooted elsewhere) does not.
_ghost_vhost_serves() {
  local _vh _vr
  _vh=$(_acct_in_real_dir "${_usEr}/config/server_master/nginx/vhost.d" \
    _acct_read_plain_here "${1}") || return 1
  _vr=$(sed -n 's/^[[:space:]]*root[[:space:]]\{1,\}\([^;[:space:]]*\);.*/\1/p' \
    <<< "${_vh}" | sort -u)
  [ -n "${_vr}" ] && [ "${_vr}" = "${_vr%%$'\n'*}" ] || return 1
  _vr=$(_path_real "${_vr}" 2> /dev/null) || return 1
  [ "${_vr}" = "$(_path_real "${2%/sites/*}" 2> /dev/null)" ]
}

### A Drupal site whose dir still holds settings.php but lost drushrc.php,
### while its vhost still serves that dir with the site's database lines:
### drushrc.php written again from those lines, the database options and
### installed as Provision writes them, owned by the account user and its
### group, 0440, then a Verify queued the panel's way, which writes the file
### in full. Only while the vhost's root is this dir's platform, the panel
### still has the site and those credentials open its database; otherwise
### nothing is written and _GH_HEAL_WHY says why. _GH_HEAL_TASK is the
### queued task, empty when none was queued. A Verify re-saves the alias from
### the panel's record, so nothing is written unless the panel records the
### site on the alias's own platform; otherwise _GH_HEAL_PANEL names the
### panel's.
### $1 = the site's own name (its alias's uri), $2 = site dir, $3 = its
### platform root, $4 = its alias's platform context.
_ghost_drushrc_heal() {
  local LC_ALL=C _s="${1}" _d="${2}" _r="${3%/}" _pc="${4}" _vh _k _v _enc _txt _uid _gid _q
  local -A _db=()
  _GH_HEAL_WHY=""
  _GH_HEAL_TASK=""
  _GH_HEAL_PANEL=""
  # The name and the platform come from a file the account controls and
  # reach the panel's PHP below: a host name and a context name only.
  if [[ ! "${_s}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    _GH_HEAL_WHY="its name is not a plain host name"
    return 1
  fi
  if [[ ! "${_pc}" =~ ^@[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    _GH_HEAL_WHY="its alias names no plain platform context"
    return 1
  fi
  if _is_static_copies_root "${_r}"; then
    _GH_HEAL_WHY="a static copy"
    return 1
  fi
  if _is_foreign_cms_root "${_r}" \
    || { [ -f "${_r}/core/misc/backdrop.js" ] && [ ! -e "${_r}/autoload.php" ]; }; then
    _GH_HEAL_WHY="not a Drupal site"
    return 1
  fi
  if ! _site_in_resolved_dir "${_d}" test -f ./settings.php -a ! -L ./settings.php; then
    _GH_HEAL_WHY="no settings.php in its site dir"
    return 1
  fi
  if ! _vh=$(_acct_in_real_dir "${_usEr}/config/server_master/nginx/vhost.d" \
    _acct_read_plain_here "${_s}"); then
    _GH_HEAL_WHY="no vhost"
    return 1
  fi
  if ! grep -q '^[[:space:]]*set \$boa_db_' <<< "${_vh}"; then
    _GH_HEAL_WHY="its vhost carries no set \$boa_db_* lines (a disabled site's has none; a Verify writes them)"
    return 1
  fi
  if ! _ghost_vhost_serves "${_s}" "${_d}"; then
    _GH_HEAL_WHY="its vhost does not serve this site dir's platform"
    return 1
  fi
  _enc=$(sed -n 's/^[[:space:]]*set \$boa_db_creds_urlencoded "\([^"]*\)";[[:space:]]*$/\1/p' \
    <<< "${_vh}" | tail -n 1)
  for _k in type name user passwd host port; do
    _v=$(sed -n "s/^[[:space:]]*set \\\$boa_db_${_k} \"\([^\"]*\)\";[[:space:]]*\$/\1/p" \
      <<< "${_vh}" | sed '/^$/d' | sort -u)
    if [ -z "${_v}" ] || [ "${_v}" != "${_v%%$'\n'*}" ]; then
      _GH_HEAL_WHY="its vhost holds no single db_${_k} value"
      return 1
    fi
    if [ "${_enc}" = "1" ] && ! _v=$(_ghost_urldecode "${_v}"); then
      _GH_HEAL_WHY="its vhost db_${_k} value is not urlencoded"
      return 1
    fi
    _db[${_k}]="${_v}"
  done
  if [[ ! "${_db[type]}" =~ ^mysqli?$ ]] \
    || [[ ! "${_db[name]}" =~ ^[A-Za-z0-9_]+$ ]] \
    || [[ ! "${_db[user]}" =~ ^[A-Za-z0-9_.@-]+$ ]] \
    || [[ ! "${_db[host]}" =~ ^[A-Za-z0-9_.:-]+$ ]] \
    || [[ ! "${_db[port]}" =~ ^[0-9]+$ ]] \
    || [[ ! "${_db[passwd]}" =~ ^[[:graph:]]+$ ]] \
    || [[ "${_db[passwd]}" == *[\'\"\\]* ]]; then
    _GH_HEAL_WHY="a database value in its vhost is not one this rebuild writes"
    return 1
  fi
  # Asked before anything is written: a site the panel records on another
  # platform than its alias is a split an operator must settle (a Verify
  # would follow the panel), so it is left as it is and named every night.
  _q=$(su -s /bin/bash - "${_HM_U}" -c "drush8 @hostmaster php-eval '\$s = hosting_get_site_by_url(\"${_s}\"); if (\$s && !empty(\$s->nid)) { \$p = hosting_context_name(\$s->platform); print \"platform=\" . (\$p ? \$p : \"unknown\"); } else { print \"platform=none\"; }'" 2> /dev/null)
  case "${_q}" in
    *platform=*) _q="${_q##*platform=}"; _q="${_q%%[^A-Za-z0-9@._-]*}" ;;
    *) _GH_HEAL_WHY="the control panel did not answer"; return 1 ;;
  esac
  case "${_q}" in
    none) _GH_HEAL_WHY="the control panel has no such site"; return 1 ;;
    "${_pc}") ;;
    *) _GH_HEAL_PANEL="${_q:-unknown}"
      _GH_HEAL_WHY="the control panel records the site on ${_GH_HEAL_PANEL}, its alias on ${_pc}: a split for operator review"
      return 1 ;;
  esac
  if ! _ghost_db_login_ok "${_db[name]}" "${_db[user]}" "${_db[passwd]}" \
    "${_db[host]}" "${_db[port]}"; then
    _GH_HEAL_WHY="the database login in its vhost does not open its database"
    return 1
  fi
  _uid=$(id -u "${_HM_U}" 2> /dev/null)
  _gid=$(id -g "${_HM_U}" 2> /dev/null)
  _txt="<?php "$'\n\n'"\$options['db_type'] = '${_db[type]}';"$'\n'
  for _k in host port user passwd name; do
    _txt="${_txt}\$options['db_${_k}'] = '${_db[${_k}]}';"$'\n'
  done
  _txt="${_txt}\$options['installed'] = true;"$'\n\n'"# Aegir additions."$'\n'
  for _k in type port host user passwd name; do
    _txt="${_txt}\$_SERVER['db_${_k}'] = \$options['db_${_k}'];"$'\n'
  done
  if ! printf '%s' "${_txt}" | _site_in_resolved_dir "${_d}" \
    _acct_new_here drushrc.php "${_uid}" "${_gid}" 0440; then
    _GH_HEAL_WHY="the new drushrc.php could not be written"
    return 1
  fi
  _q=$(su -s /bin/bash - "${_HM_U}" -c "drush8 @hostmaster php-eval '\$s = hosting_get_site_by_url(\"${_s}\"); if (\$s && !empty(\$s->nid)) { \$p = hosting_context_name(\$s->platform); if (\$p !== \"${_pc}\") { print \"panel=\" . \$p; } else { \$t = hosting_add_task(\$s->nid, \"verify\"); if (is_object(\$t) && !empty(\$t->nid)) { print \"queued=\" . \$t->nid; } } }'" 2> /dev/null)
  case "${_q}" in
    *queued=*) _q="${_q##*queued=}"; _GH_HEAL_TASK="${_q%%[^0-9]*}" ;;
    *panel=*) _q="${_q##*panel=}"; _GH_HEAL_PANEL="${_q%%[^A-Za-z0-9@._-]*}" ;;
  esac
  return 0
}

_cleanup_ghost_drushrc() {
  _provision_running && return
  ### .drush/, config/ and log/ are oN's: the alias list is taken, each alias
  ### read, the arming marker kept, and every move into undo/ made only
  ### inside the real directories (_acct_in_real_dir, _acct_undo_here); a
  ### platform or site tree moves from inside its resolved parent.
  local _drD="${_usEr}/.drush" _alTxt _ghUb
  # Sites-reap enablement is resolved once per account, and every OFF->ON flip
  # only ARMS on its first enabled run (nothing moved): the consecutive-night
  # ghost counters keep counting during dry-run, so a flip would otherwise
  # reap every long-accumulated ghost at once with no fresh enabled-mode look.
  _GH_REAP_ON=NO
  if _cnf_flag_yes /root/.${_HM_U}.octopus.cnf _GHOST_SITES_CLEANUP \
    || _cnf_flag_yes /root/.barracuda.cnf _GHOST_SITES_CLEANUP; then
    if [ -e "${_usEr}/log/ctrl/ghost-reap-armed.info" ]; then
      _GH_REAP_ON=YES
    else
      _log_ctrl_mark ghost-reap-armed.info
      echo "GHOST sites cleanup enabled -- arming run for ${_HM_U}, nothing moved tonight"
    fi
  else
    _acct_in_real_dir "${_usEr}/log/ctrl" rm -f -- ./ghost-reap-armed.info
  fi
  for _thisAlias in `_acct_in_real_dir "${_drD}" find . -maxdepth 1 -mindepth 1 \
    -type f -name '*.alias.drushrc.php' ! -name '.*' | sort`; do
    _thisAlias="${_drD}/${_thisAlias#./}"
    _alTxt=$(_acct_read_in "${_drD}" "${_thisAlias##*/}")
    _aliasName="${_thisAlias##*/}"
    _aliasName=$(echo "${_aliasName}" \
      | sed "s/.alias.drushrc.php//g" \
      | awk '{ print $1}' 2>&1)
    if [[ "${_aliasName}" =~ (^)"server_" ]] \
      || [[ "${_aliasName}" =~ (^)"hostmaster" ]]; then
      _IS_SITE=NO
    elif [[ "${_aliasName}" =~ (^)"platform_" ]]; then
      _Plm=$(printf '%s\n' "${_alTxt}" \
        | sed -n "s/^[[:space:]]*'root'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" \
        | head -n 1 2>&1)
      _gh_pmark="ghost-drushrc-platform-${_aliasName}.seen"
      _ghUb=$(_ghost_unfinished_build "${_alTxt}" "${_Plm}")
      # _Plm is parsed from a Drush alias exactly like _Dir/_Plr in the per-site
      # loop, but reaches an unconditional root "mv -f" -- so it needs the same
      # anchor those get: a real dir, not a symlink, resolving under THIS
      # account root. Refuse the platform rather than move an unknown path.
      if [ -n "${_ghUb}" ]; then
        # the marker says a build into that folder never finished, whatever
        # the alias root holds: the platform's Delete removes the folder and
        # the marker only through this alias, so neither move below runs
        _ghost_seen_reset_acct "${_gh_pmark}"
        echo "GHOST platform alias ${_thisAlias} kept: the build into ${_ghUb} never finished; delete the platform in the control panel to remove both"
      elif [ -d "${_Plm}" ] && ! _validate_loop_dir "${_Plm}"; then
        echo "SKIP: platform root symlinked or outside ${_usEr}: ${_Plm}"
      elif [ -d "${_Plm}" ]; then
        # Version-agnostic: a real docroot or a vendor/ tree = live platform,
        # and so is the platform of static copies, which has neither.
        if [ -n "$(_detect_real_docroot "${_Plm}")" ] || [ -e "${_Plm}/vendor" ] \
          || _is_static_copies_root "${_Plm}"; then
          _ghost_seen_reset_acct "${_gh_pmark}"
        elif _ghost_seen_enough_acct "${_gh_pmark}" \
          && { _cnf_flag_yes /root/.${_HM_U}.octopus.cnf _GHOST_PLATFORMS_CLEANUP \
            || _cnf_flag_yes /root/.barracuda.cnf _GHOST_PLATFORMS_CLEANUP; }; then
          # the alias goes only with its tree: an alias moved alone would
          # leave the tree untracked and never reported again
          if ! _acct_undo_tree "${_Plm}" &> /dev/null; then
            echo "GHOST broken platform ${_Plm} detected and not moved: ${_GH_REFUSED}"
          elif _acct_in_real_dir "${_drD}" _acct_undo_here "${_thisAlias##*/}" &> /dev/null; then
            echo "GHOST broken platform ${_Plm} + alias detected and moved to ${_usEr}/undo/"
          else
            echo "GHOST broken platform ${_Plm} detected and moved to ${_usEr}/undo/, its alias not moved: ${_GH_REFUSED}"
          fi
        else
          echo "GHOST broken platform ${_Plm} detected (dry-run/grace; set _GHOST_PLATFORMS_CLEANUP=YES to move)"
        fi
      else
        if _ghost_seen_enough_acct "${_gh_pmark}" \
          && { _cnf_flag_yes /root/.${_HM_U}.octopus.cnf _GHOST_PLATFORMS_CLEANUP \
            || _cnf_flag_yes /root/.barracuda.cnf _GHOST_PLATFORMS_CLEANUP; }; then
          if _acct_in_real_dir "${_drD}" _acct_undo_here "${_thisAlias##*/}" &> /dev/null; then
            echo "GHOST nodir platform alias ${_thisAlias} detected and moved to ${_usEr}/undo/"
          else
            echo "GHOST nodir platform alias ${_thisAlias} detected and not moved: ${_GH_REFUSED}"
          fi
        else
          echo "GHOST nodir platform alias ${_thisAlias} detected (dry-run/grace; set _GHOST_PLATFORMS_CLEANUP=YES to move)"
        fi
      fi
    else
      _T_SITE_NAME="${_aliasName}"
      _gh_smark="ghost-site-${_T_SITE_NAME}.seen"
      _gh_lmark="ghost-drushrc-lost-${_T_SITE_NAME}.seen"
      _gh_rmark="ghost-review-${_T_SITE_NAME}.seen"
      if [[ "${_T_SITE_NAME}" =~ ".restore"($) ]]; then
        _IS_SITE=NO
        # .restore leftover: move only the alias (never the vhost, matching the
        # authoritative ltd-user handling), gated + persisted.
        if _ghost_seen_enough_acct "${_gh_smark}" \
          && [ "${_GH_REAP_ON}" = "YES" ]; then
          if _acct_in_real_dir "${_drD}" \
            _acct_undo_here "${_T_SITE_NAME}.alias.drushrc.php" &> /dev/null; then
            echo "GHOST .restore alias ${_T_SITE_NAME} detected and moved to ${_usEr}/undo/"
          else
            echo "GHOST .restore alias ${_T_SITE_NAME} detected and not moved: ${_GH_REFUSED}"
          fi
        else
          echo "GHOST .restore alias ${_T_SITE_NAME} detected (dry-run/grace; set _GHOST_SITES_CLEANUP=YES to move)"
        fi
      else
        _T_SITE_FDIR=$(printf '%s\n' "${_alTxt}" \
          | sed -n "s/^[[:space:]]*'site_path'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" \
          | head -n 1 2>&1)
        # Fail closed: a degraded/mid-rewrite alias parses to an empty or
        # non-/data/disk site_path -> KEEP, never reap on a bad parse. The
        # prefix test is TEXTUAL, so ".." components pass it and still reach
        # the mkdir and the "mv -f" below; anchor on the resolved path under
        # this account root too. An absent path still passes -- that is the
        # true-ghost case this branch exists to reap.
        if [ -z "${_T_SITE_FDIR}" ] \
          || [ "${_T_SITE_FDIR}" = "${_T_SITE_FDIR#/data/disk/}" ] \
          || ! _validate_loop_dir "${_T_SITE_FDIR}"; then
          _IS_SITE=YES
          _ghost_seen_reset_acct "${_gh_smark}"
          _ghost_seen_reset_acct "${_gh_lmark}"
          _ghost_seen_reset_acct "${_gh_rmark}"
        elif [ -e "${_T_SITE_FDIR}/drushrc.php" ] \
          || [ -L "${_T_SITE_FDIR}/drushrc.php" ]; then
          # drushrc.php present = a registered, live site. Do NOT also require
          # files/private: under native files-symlinking those are symlinks into
          # the static store whose target can be transiently absent (unmounted,
          # mid-repoint), so a present settings file alone keeps the site.
          if [ ! -e "${_T_SITE_FDIR}/modules" ] \
            && ! _is_static_copies_root "${_T_SITE_FDIR%/sites/*}" \
            && ! _is_foreign_cms_root "${_T_SITE_FDIR%/sites/*}"; then
            _site_in_resolved_dir "${_T_SITE_FDIR}" mkdir ./modules
          fi
          _IS_SITE=YES
          _ghost_seen_reset_acct "${_gh_smark}"
          _ghost_seen_reset_acct "${_gh_lmark}"
          _ghost_seen_reset_acct "${_gh_rmark}"
        else
          # drushrc.php absent = ghost candidate. Require persistence across
          # consecutive nights, then split flags: registration (alias + vhost)
          # under _GHOST_SITES_CLEANUP; the site dir, all empty folders by then,
          # under the stricter _GHOST_SITE_FILES_CLEANUP.
          # Classify BEFORE any move. An aegir/distro site_path (FRONT-END) is
          # the account's control panel or its hm/oN.<host> alias companions --
          # a stale one (hostname rename, distro version bump) is system
          # machinery, never a customer leftover, so it must neither be reaped
          # nor ever generate a client notice. A missing platform root
          # (PLATFORM GONE) or a site dir found on another platform of this
          # account (MIGRATE STRANDED) is a platform-level event where the
          # data may be intact elsewhere -- reaping would take every such
          # site's registration (and vhost) down at once. All three are left
          # for operator review; only a true per-site ghost (platform healthy,
          # site dir nowhere) is ever reaped. A site dir that still holds
          # anything but folders, while a vhost or the panel may still know
          # the site (drushrc-lost), is a site that lost only drushrc.php:
          # never reaped, its drushrc.php rebuilt where its vhost allows. One
          # nothing serves or lists (a Clone or a rename killed mid-copy)
          # stays a ghost. These tests go by the site's own name, its
          # alias's uri, and the stranded probe by its dir's name: an extra
          # Drush alias of a live site names that dir under another file
          # name. The root parses are anchored to the 'root' KEY so a value
          # that merely ends in root (e.g. client_name 'root') can never
          # pollute them.
          _GH_CLASS=ghost
          _GH_FE=""
          _T_SITE_ROOT=$(printf '%s\n' "${_alTxt}" \
            | sed -n "s/^[[:space:]]*'root'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" \
            | head -n 1 2>&1)
          _T_SITE_URI=$(printf '%s\n' "${_alTxt}" \
            | sed -n "s/^[[:space:]]*'uri' => '\([^']*\)'.*/\1/p" | head -n 1)
          [ -n "${_T_SITE_URI}" ] || _T_SITE_URI="${_T_SITE_NAME}"
          _T_SITE_PLATFORM=$(printf '%s\n' "${_alTxt}" \
            | sed -n "s/^[[:space:]]*'platform' => '\([^']*\)'.*/\1/p" | head -n 1)
          if [[ "${_T_SITE_FDIR}" =~ "aegir/distro" ]]; then
            _GH_CLASS=front-end
          else
            if [ -n "${_T_SITE_ROOT}" ] && [ ! -d "${_T_SITE_ROOT}" ]; then
              _GH_CLASS=platform-gone
            else
              # A platform alias keeps the path the platform was registered
              # with, which for a Composer build can be its app root; its site
              # dirs live under the docroot Provision serves. Compare and probe
              # docroots, or a site stranded on such a platform reads as a ghost.
              _GH_SDOC=$(_detect_real_docroot "${_T_SITE_ROOT}") \
                || _GH_SDOC="${_T_SITE_ROOT}"
              for _GH_PALIAS in `_acct_in_real_dir "${_drD}" \
                compgen -G './platform_*.alias.drushrc.php'`; do
                _GH_PROOT=$(_acct_read_in "${_drD}" "${_GH_PALIAS#./}" \
                  | sed -n "s/^[[:space:]]*'root'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" \
                  | head -n 1 2>&1)
                _GH_PDOC=$(_detect_real_docroot "${_GH_PROOT}") \
                  || _GH_PDOC="${_GH_PROOT}"
                if [ -n "${_GH_PDOC}" ] \
                  && [ "${_GH_PDOC}" != "${_GH_SDOC}" ] \
                  && [ -d "${_GH_PDOC}/sites/${_T_SITE_FDIR##*/}" ]; then
                  _GH_CLASS=stranded
                  break
                fi
              done
            fi
          fi
          if [ "${_GH_CLASS}" = "ghost" ] && [ -d "${_T_SITE_FDIR}" ] \
            && _ghost_site_dir_holds "${_T_SITE_FDIR}" \
            && { _acct_in_real_dir "${_usEr}/config/server_master/nginx/vhost.d" \
                test -f "./${_T_SITE_URI}" \
              || { _GH_FE=$(_hmr_context_exists "${_T_SITE_URI}"); [ "${_GH_FE}" != "NO" ]; }; }; then
            _GH_CLASS=drushrc-lost
          fi
          # Only a ghost night is a ghost night: drushrc-lost counts on a
          # counter of its own, the never-moved classes on another, and the
          # night's counter starts the other two again, so a site that turns
          # into a ghost gets its grace nights first.
          _gh_cmark="${_gh_smark}"
          if [ "${_GH_CLASS}" = "drushrc-lost" ]; then
            _gh_cmark="${_gh_lmark}"
          elif [ "${_GH_CLASS}" != "ghost" ]; then
            _gh_cmark="${_gh_rmark}"
          fi
          for _gh_omark in "${_gh_smark}" "${_gh_lmark}" "${_gh_rmark}"; do
            [ "${_gh_omark}" = "${_gh_cmark}" ] \
              || _ghost_seen_reset_acct "${_gh_omark}"
          done
          if ! _ghost_seen_enough_acct "${_gh_cmark}"; then
            if [ "${_GH_CLASS}" = "drushrc-lost" ]; then
              echo "GHOST candidate ${_T_SITE_NAME} has its site dir but no drushrc.php (grace run, nothing changed)"
            else
              echo "GHOST drushrc for ${_T_SITE_NAME} detected (grace run, not moved)"
            fi
          elif [ "${_GH_CLASS}" = "drushrc-lost" ]; then
            # Not gated by the cleanup flags: nothing is moved, and the file
            # written is the one Provision writes, from the vhost serving the
            # site. Its counter starts again once the file is back.
            if _ghost_drushrc_heal "${_T_SITE_URI}" "${_T_SITE_FDIR}" "${_T_SITE_ROOT}" \
              "${_T_SITE_PLATFORM}"; then
              _ghost_seen_reset_acct "${_gh_lmark}"
              if [ -n "${_GH_HEAL_TASK}" ]; then
                echo "GHOST candidate ${_T_SITE_NAME} HEALED (drushrc-lost: drushrc.php rebuilt from its vhost, whose database login works; Verify task ${_GH_HEAL_TASK} queued to write it in full)"
              elif [ -n "${_GH_HEAL_PANEL}" ]; then
                echo "GHOST candidate ${_T_SITE_NAME} HEALED (drushrc-lost: drushrc.php rebuilt from its vhost, whose database login works; no Verify queued: the panel records the site on ${_GH_HEAL_PANEL} now, its alias on ${_T_SITE_PLATFORM}, operator review needed)"
              else
                echo "GHOST candidate ${_T_SITE_NAME} HEALED (drushrc-lost: drushrc.php rebuilt from its vhost, whose database login works; no Verify could be queued, run one to write it in full)"
              fi
            elif [ -n "${_GH_HEAL_PANEL}" ]; then
              echo "GHOST candidate ${_T_SITE_NAME} SKIPPED (drushrc-lost: its site dir is there without drushrc.php, nothing moved; not rebuilt: ${_GH_HEAL_WHY}; a Verify would follow the panel's platform, so settle which copy is the site first)"
            elif [ "${_GH_HEAL_WHY}" = "a static copy" ]; then
              echo "GHOST candidate ${_T_SITE_NAME} SKIPPED (drushrc-lost: a static copy without drushrc.php, nothing moved; put the file back from the box's own backup as ${_HM_U}, then run a Verify. An archive of that name in ${_usEr}/backups is the former site's, not the copy's)"
            else
              echo "GHOST candidate ${_T_SITE_NAME} SKIPPED (drushrc-lost: its site dir is there without drushrc.php, nothing moved; not rebuilt: ${_GH_HEAL_WHY}; put ./drushrc.php back from the site's newest archive in ${_usEr}/backups as ${_HM_U}, then run a Verify)"
            fi
          elif [ "${_GH_CLASS}" != "ghost" ]; then
            echo "GHOST candidate ${_T_SITE_NAME} SKIPPED (${_GH_CLASS}: operator review needed, nothing moved)"
          else
            # Only a confirmed true ghost pays for the front-end lookup (one
            # with files in its dir made it above already). YES
            # keeps the customer-facing line: the record is still in their
            # panel, so the client notice is accurate and actionable. NO (the
            # customer already deleted the node -- only backend leftovers
            # remain, which they cannot see or touch) and UNKNOWN both take
            # the backend-leftover line, which the client notice never
            # matches, so that cleanup stays silent.
            [ -n "${_GH_FE}" ] || _GH_FE=$(_hmr_context_exists "${_T_SITE_NAME}")
            if [ "${_GH_FE}" = "YES" ]; then
              _GH_LINE="GHOST drushrc for ${_T_SITE_NAME}"
            elif [ "${_GH_FE}" = "NO" ]; then
              _GH_LINE="GHOST backend leftover for ${_T_SITE_NAME} (no front-end record)"
            else
              _GH_LINE="GHOST backend leftover for ${_T_SITE_NAME} (front-end check failed)"
            fi
            if [ "${_GH_REAP_ON}" = "YES" ]; then
              if _acct_in_real_dir "${_drD}" \
                _acct_undo_here "${_T_SITE_NAME}.alias.drushrc.php" &> /dev/null; then
                echo "${_GH_LINE} detected and moved to ${_usEr}/undo/"
              else
                echo "${_GH_LINE} detected and not moved: ${_GH_REFUSED}"
              fi
              if [[ ! "${_T_SITE_FDIR}" =~ "aegir/distro" ]]; then
                if _acct_in_real_dir "${_usEr}/config/server_master/nginx/vhost.d" \
                  _acct_undo_here "${_T_SITE_NAME}" "ghost-vhost-${_T_SITE_NAME}" &> /dev/null; then
                  echo "GHOST vhost for ${_T_SITE_NAME} detected and moved to ${_usEr}/undo/"
                else
                  echo "GHOST vhost for ${_T_SITE_NAME} detected and not moved: ${_GH_REFUSED}"
                fi
              fi
              if [ -d "${_T_SITE_FDIR}" ] \
                && { _cnf_flag_yes /root/.${_HM_U}.octopus.cnf _GHOST_SITE_FILES_CLEANUP \
                  || _cnf_flag_yes /root/.barracuda.cnf _GHOST_SITE_FILES_CLEANUP; }; then
                if _acct_undo_tree "${_T_SITE_FDIR}" "ghost-site-${_T_SITE_NAME}" &> /dev/null; then
                  echo "GHOST site dir ${_T_SITE_FDIR} for ${_T_SITE_NAME} detected and moved to ${_usEr}/undo/"
                else
                  echo "GHOST site dir ${_T_SITE_FDIR} for ${_T_SITE_NAME} detected and not moved: ${_GH_REFUSED}"
                fi
              fi
            else
              echo "${_GH_LINE} detected (dry-run; set _GHOST_SITES_CLEANUP=YES to move)"
            fi
          fi
        fi
      fi
    fi
  done
}

### The immutable flag set (+) or cleared (-) on a directory, or on a regular
### file with a single link, through a handle opened without following a link
### or blocking on a FIFO: a hard link, a link, a FIFO or anything else is
### refused (status 1). Args: + or -, then the names.
_ACCT_CHATTR_PL='use Fcntl; my ($op, @f) = @ARGV; my $rc = 0; for my $f (@f) { sysopen(my $h, $f, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or do { $rc = 1; next }; my @s = stat($h); if (@s && (-d _ || (-f _ && $s[3] == 1))) { my $b = pack("L", 0); if (ioctl($h, 0x80086601, $b)) { my $fl = unpack("L", $b); $fl = $op eq "+" ? ($fl | 0x10) : ($fl & ~0x10); ioctl($h, 0x40086602, pack("L", $fl)) or $rc = 1; } else { $rc = 1 } } else { $rc = 1 } close($h); } exit $rc'
### chattr +i on the regular files ./$@ of the current (pinned) directory,
### through a handle and never by name (_ACCT_CHATTR_PL); a link, a hard
### link or anything else at a name is left alone, so the flag, which only
### root can clear, never lands on a file a link was put there for.
_chattr_plain_here() {
  local _f _l=()
  for _f in "$@"; do
    [ -f "./${_f}" ] && [ ! -L "./${_f}" ] && _l+=( "./${_f}" )
  done
  [ "${#_l[@]}" -gt 0 ] || return 0
  perl -e "${_ACCT_CHATTR_PL}" + "${_l[@]}"
  return 0
}
### ./config in the current (pinned) tools/le holding only the staging
### authority line, the copy an earlier demo mode left: its immutable bit
### cleared and the file removed. Anything else at the name is the account's
### own and left alone.
_le_demo_copy_drop_here() {
  local _c
  [ -f ./config ] && [ ! -L ./config ] || return 0
  _c="$(_acct_read_here config | tr -d '\n')"
  [ "${_c}" = 'CA="https://acme-staging-v02.api.letsencrypt.org/directory"' ] || return 0
  perl -e "${_ACCT_CHATTR_PL}" - ./config
  rm -f ./config && echo "LE demo-mode copy removed from ${_usEr}/tools/le/config: the account is in live mode"
  return 0
}
_le_hook_clone_here() {
  local _st
  chown root:root . 2> /dev/null && chmod 0755 . 2> /dev/null
  # root's, and nobody else's to write
  _st=$(stat -c '%u %a' . 2> /dev/null)
  [ "${_st%% *}" = "0" ] && [[ "${_st##* }" =~ ^[0-7]+$ ]] \
    && (( (8#${_st##* } & 8#022) == 0 )) || return 1
  if [ -e "./${1}" ] || [ -L "./${1}" ]; then
    return 1
  fi
  git clone "${2}" "./${1}" 2> /dev/null
}
### A Cloudflare DNS hook for dehydrated, cloned by root as tools/le/hooks/$1
### from the repository $2: only inside the real hooks/ (made first if
### missing), which is taken back as root:root 0755 first -- the nightly
### account pass hands tools/le to the account, and the clone must land in
### a directory the account can swap nothing in -- and only while the clone
### dir is not there yet. A failed clone is tried again the next night.
_le_hook_clone() {
  _acct_in_real_dir "${_usEr}/tools/le" mkdir -p ./hooks 2> /dev/null
  _acct_in_real_dir "${_usEr}/tools/le/hooks" _le_hook_clone_here "${1}" "${2}"
}
### In a hook clone this pass just made (the current, pinned directory): true
### only while the directory and ./$1 are root's own regular file, so nothing
### there can be swapped by the account between this test and root's use.
_le_hook_root_here() {
  [ "$(stat -c '%u' . 2> /dev/null)" = "0" ] \
    && [ -f "./${1}" ] && [ ! -L "./${1}" ] \
    && [ "$(stat -c '%u' -- "./${1}" 2> /dev/null)" = "0" ]
}
_le_hook_exec_here() {
  _le_hook_root_here "${1}" && _chmod_nofollow_here f 0755 "./${1}"
}
### The current certificate of the set in the current (pinned) directory,
### which is oN's: dehydrated keeps cert.pem as a link to the cert-<time>.pem
### beside it, so a link is read by that name only, and a plain cert.pem (a
### proxy box writes one) as it is; the file itself never through a link.
_le_cert_here() {
  local _t=cert.pem
  if [ -L ./cert.pem ]; then
    _t=$(readlink -- ./cert.pem 2> /dev/null) || return 1
    [[ "${_t}" =~ ^cert-[0-9]+\.pem$ ]] || return 1
  fi
  _acct_read_here "${_t}"
}
### The Python hook made executable, and its requirements installed by root
### only from that root-owned clone. Python is externally managed (PEP 668)
### from Devuan 5 on, so pip3 refuses the system site: the requirements go
### into a venv inside the clone, and hook.py runs on that venv's python.
### dehydrated runs the hook as the instance user, never as root.
_le_hook_py_here() {
  local _here
  _le_hook_exec_here hook.py || return 1
  _le_hook_root_here requirements.txt || return 1
  _here="$(/bin/pwd -P)"
  python3 -m venv ./venv 2> /dev/null \
    && ./venv/bin/pip install -q -r ./requirements.txt 2> /dev/null \
    && sed -i "1s|^#!.*|#!${_here}/venv/bin/python3|" ./hook.py
}

_le_ssl_check_update() {
  ### Work on a local copy of the caller's per-site loop variable: nothing
  ### here may rewrite it (a www strip once did, and every later leg of the
  ### iteration then addressed an alias that does not exist).
  local _Dom="${_Dom}" _vhTxt
  ### The account's wildcard and DNS flags are read from its control/: one
  ### that is not the account's own (_ctrl_foreign) says nothing of them, so
  ### a site whose certificate covers a wildcard name keeps it as it is (no
  ### per-name order replaces it meanwhile); every other site renews per name
  ### as before.
  ### Both orders are filed under the site's own name (--alias, or the
  ### first --domain), the only set its vhost and Verify read (_le_cert_here).
  if _ctrl_foreign \
    && _acct_in_real_dir "${_usEr}/tools/le/certs/${_Dom}" _le_cert_here \
      | openssl x509 -noout -text 2> /dev/null | grep -q 'DNS:\*\.'; then
    return 0
  fi
  _exeLe="${_usEr}/tools/le/dehydrated"
  _Vht="${_usEr}/config/server_master/nginx/vhost.d/${_Dom}"
  ### Not in demo mode, tools/le/config holding only the staging authority
  ### line: the copy an earlier demo mode left, set immutable below before a
  ### wildcard order, so Verify, as oN, could not remove it. Every live
  ### order through it would go to the staging authority; root clears the
  ### bit and removes it here.
  if [ ! -e "${_usEr}/tools/le/.ctrl/ssl-demo-mode.pid" ]; then
    _acct_in_real_dir "${_usEr}/tools/le" _le_demo_copy_drop_here
  fi
  ### The immutable marker Provision honours on Verify must also stop this
  ### nightly leg: dehydrated decides on the leftover cert.pem, so when its
  ### names differ from the order's, or once a third of its lifetime is
  ### left, it re-issues LE symlinks straight over the operator's custom
  ### PEM files. Checked before any www-strip -- the marker named after the
  ### site URI, as the docs name it.
  if [ -e "${_usEr}/tools/le/.ctrl/dont-overwrite-${_Dom}.pid" ]; then
    echo "LE renewal skipped for ${_Dom} -- immutable dont-overwrite marker present"
    return 0
  fi
  ### hosting_le names the marker after the alias a site redirects to, and
  ### honours it there on Verify: either name stops this leg too.
  local _alTxt _rdr _svcRx _leMain
  if [ -e "${_usEr}/.drush/${_Dom}.alias.drushrc.php" ]; then
    _alTxt=$(_acct_read_in "${_usEr}/.drush" "${_Dom}.alias.drushrc.php")
    _rdr=$(printf '%s\n' "${_alTxt}" \
      | grep "'redirection' => '" \
      | head -1 \
      | sed "s/.*'redirection' => '//; s/'.*//" 2>&1)
    if [[ "${_rdr}" =~ ^[A-Za-z0-9.-]+$ ]] \
      && [ -e "${_usEr}/tools/le/.ctrl/dont-overwrite-${_rdr}.pid" ]; then
      echo "LE renewal skipped for ${_Dom} -- immutable dont-overwrite marker present for ${_rdr}, the alias it redirects to"
      return 0
    fi
  fi
  if [ -x "${_exeLe}" ] && [ -e "${_Vht}" ]; then
    ### The vhost is oN's: read once, bounded and never through a link.
    _vhTxt=$(_acct_read_in "${_Vht%/*}" "${_Vht##*/}")
    _SSL_ON_TEST=$(printf '%s\n' "${_vhTxt}" | grep "443 ssl" 2>&1)
    if [[ "${_SSL_ON_TEST}" =~ "443 ssl" ]]; then
      if [ -e "${_usEr}/tools/le/certs/${_Dom}/fullchain.pem" ]; then
        echo "Running LE cert check directly for ${_Dom}"
        _usEaliases=""
        ### A wildcard order needs the dns-01 challenge (dehydrated refuses a
        ### wildcard under http-01), so the wildcard flag counts only beside
        ### one of the two DNS flags, the hook it names (installed here when
        ### missing) and the account's dehydrated config; short of any of them
        ### the per-name order is placed with every name and the night log
        ### says so (the account report carries the line). Decided once, before
        ### the alias loop, under the site's own name: the www strip below
        ### renames _Dom only for a wildcard, and the flag is named after the
        ### site. Verify decides the same way (hosting_le).
        _leWild=NO
        _thisHook=""
        if _ctrl_has "wildcard-enable-${_Dom}.info"; then
          if _ctrl_has cloudflare-dns-ssl-py.info \
            || _ctrl_has cloudflare-dns-ssl-sh.info; then
            ### static/control is owned by the tenant SHELL user and sits in a
            ### group-writable static/, so both the flag file and the control
            ### dir are names a tenant can swap for a symlink. chattr has no -h
            ### and follows, which would pin the immutable bit -- root-only to
            ### clear -- on an arbitrary target: lock the flags only inside the
            ### real static/control, and only while each is a regular file.
            ### Skip, never delete: these are the tenant's own opt-in flags,
            ### not root-maintained INIs.
            _acct_in_real_dir "${_usEr}/static/control" _chattr_plain_here \
              cloudflare-dns-ssl-py.info cloudflare-dns-ssl-sh.info
            export CF_DNS_SERVERS='8.8.8.8 8.8.4.4'
            export CF_SETTLE_TIME='30'
            export CF_DEBUG='true'
            ### An exit-status gate on the clone: the old form keyed only on
            ### "hook file absent", so a FAILED clone (no network, or a hooks
            ### dir that already exists) still reached the root pip3 install.
            ### tools/le is oN's, so the clone lands only in the real,
            ### root-owned hooks/, and the chmod and the pip3 install act only
            ### inside that root-owned clone (_le_hook_root_here): pip runs
            ### packaging code as root and may only ever see a tree this clone
            ### just created, never a name the account swapped in.
            if [ ! -e "${_usEr}/tools/le/hooks/cloudflare-sh/cf-hook.sh" ]; then
              _apt_clean_update
              apt-get install gawk jq publicsuffix ldnsutils ${_aptYesUnth} 2> /dev/null
              if _le_hook_clone cloudflare-sh \
                https://github.com/omega8cc/dehydrated-hook-cloudflare; then
                _acct_in_real_dir "${_usEr}/tools/le/hooks/cloudflare-sh" \
                  _le_hook_exec_here cf-hook.sh
              fi
            fi
            if [ ! -e "${_usEr}/tools/le/hooks/cloudflare-py/hook.py" ]; then
              _apt_clean_update
              apt-get install python3-pip python3-venv python-is-python3 ${_aptYesUnth} 2> /dev/null
              if _le_hook_clone cloudflare-py \
                https://github.com/omega8cc/letsencrypt-cloudflare-hook; then
                _acct_in_real_dir "${_usEr}/tools/le/hooks/cloudflare-py" \
                  _le_hook_py_here
              fi
            elif [ ! -x "${_usEr}/tools/le/hooks/cloudflare-py/venv/bin/python3" ]; then
              ### A clone whose requirements never installed (the system pip3
              ### refused them) gets its venv now, inside the same checks.
              _apt_clean_update
              apt-get install python3-venv ${_aptYesUnth} 2> /dev/null
              _acct_in_real_dir "${_usEr}/tools/le/hooks/cloudflare-py" \
                _le_hook_py_here
            fi
            if _ctrl_has cloudflare-dns-ssl-py.info; then
              _thisHook="${_usEr}/tools/le/hooks/cloudflare-py/hook.py"
            elif _ctrl_has cloudflare-dns-ssl-sh.info; then
              _thisHook="${_usEr}/tools/le/hooks/cloudflare-sh/cf-hook.sh"
            fi
            if [ -e "${_thisHook}" ] && [ -e "${_usEr}/tools/le/config" ]; then
              _leWild=YES
            else
              echo "LE wildcard order skipped for ${_Dom}: the DNS hook or tools/le/config is not in place yet; per-name order placed"
            fi
          else
            echo "LE wildcard order skipped for ${_Dom}: wildcard-enable-${_Dom}.info without cloudflare-dns-ssl-py.info or cloudflare-dns-ssl-sh.info in static/control; per-name order placed"
          fi
        fi
        ### The wildcard covers *.<bare> and <bare>; the order is filed under
        ### the site's own name (--alias), where its vhost, Verify and this
        ### leg's marker and log look. Stripping www from _Dom itself sent a
        ### www-named site's renewals to certs/<bare>, which nothing reads.
        _wildBase="${_Dom#www.}"
        _siTealiases=`printf '%s\n' "${_vhTxt}" \
          | grep "server_name" \
          | sed "s/server_name//g; s/;//g" \
          | sort | uniq \
          | tr -d "\n" \
          | sed "s/  / /g; s/  / /g; s/  / /g" \
          | sort | uniq`
        ### A name under one of the hosting service's own domains is left
        ### out, as Verify leaves it out (hosting_le): only a site's real
        ### names are ordered. Ordered here alone it made the two name lists
        ### differ, so each order forced a renewal after the other's, and a
        ### name of that kind which no longer resolves (one under a server
        ### name the box once had) failed the whole order every night.
        _svcRx='\.(host8|boa|aegir|o8)\.(biz|io|cc)$'
        ### The no-SAN switch, read as Verify reads it: under the alias the
        ### site redirects to when it redirects to one, else under its own
        ### name. With it only the site's own name is ordered, and beside it
        ### the redirect target, the two names its certificate must cover;
        ### a wildcard order takes no other name. Not read here, the order
        ### asked for every alias again, was told the names had changed and
        ### failed each night on the alias the switch was set for.
        _leMain="${_Dom}"
        if [[ "${_rdr}" =~ ^[A-Za-z0-9.-]+$ ]] && [ "${_rdr}" != "0" ]; then
          _leMain="${_rdr}"
        fi
        if _ctrl_has "ssl-no-san-${_leMain}.info"; then
          echo "LE no-SAN order for ${_Dom}: ssl-no-san-${_leMain}.info in static/control, its other names are left out"
          ### The redirect target is one of the site's aliases: a service
          ### name or a .nodns. name is no more ordered here than below.
          if [ "${_leWild}" != "YES" ] && [ "${_leMain}" != "${_Dom}" ] \
            && [[ ! "${_leMain}" =~ ${_svcRx} ]] \
            && [[ ! "${_leMain}" =~ ".nodns." ]]; then
            _usEaliases="--domain ${_leMain}"
            echo "--domain ${_leMain}"
          fi
          _siTealiases=""
        fi
        for _aliAs in `echo "${_siTealiases}"`; do
          if [[ "${_aliAs}" =~ ${_svcRx} ]]; then
            echo "ignored alias ${_aliAs} (a hosting service name, as on Verify)"
            continue
          fi
          if [ "${_leWild}" = "YES" ]; then
            if [ -z "${_usEaliases}" ] \
              && [ ! -z "${_aliAs}" ] \
              && [[ ! "${_aliAs}" =~ ".nodns." ]] \
              && [[ ! "${_aliAs}" =~ "${_wildBase}" ]]; then
              _usEaliases="--domain ${_aliAs}"
              echo "--domain ${_aliAs}"
            else
              if [ ! -z "${_aliAs}" ] \
                && [[ ! "${_aliAs}" =~ ".nodns." ]] \
                && [[ ! "${_aliAs}" =~ "${_wildBase}" ]]; then
                _usEaliases="${_usEaliases} --domain ${_aliAs}"
                echo "--domain ${_aliAs}"
              fi
            fi
          else
            if [[ ! "${_aliAs}" =~ ".nodns." ]]; then
              echo "--domain ${_aliAs}"
              if [ -z "${_usEaliases}" ] && [ ! -z "${_aliAs}" ]; then
                _usEaliases="--domain ${_aliAs}"
              else
                if [ ! -z "${_aliAs}" ]; then
                  _usEaliases="${_usEaliases} --domain ${_aliAs}"
                fi
              fi
            else
              echo "ignored alias ${_aliAs}"
            fi
          fi
        done
        _DOM=$(date +%e)
        _DOM=${_DOM//[^0-9]/}
        _RDM=$((RANDOM%25+6))
        ### The staging authority of demo mode offers no ISRG Root X1 chain:
        ### asked for it, every order there ended on "Alternative chain ...
        ### not found" after its names were validated. Live orders keep it.
        ### The staging authority lives in tools/le/config.sh, read through
        ### --config in front of the account's own tools/le/config (a site's
        ### Verify writes it; until it is there demo mode orders nothing).
        _leChain="--preferred-chain 'ISRG Root X1'"
        _leCfg=""
        if [ -e "${_usEr}/tools/le/.ctrl/ssl-demo-mode.pid" ]; then
          _leChain=""
          if [ -e "${_usEr}/tools/le/config.sh" ]; then
            _leCfg=" --config ${_usEr}/tools/le/config.sh"
          else
            echo "LE renewal skipped for ${_Dom}: demo mode is on but tools/le/config.sh is not written yet (a site's Verify writes it)"
            return 0
          fi
        fi
        if [ "${_DOM}" = "${_RDM}" ] || _ctrl_has force-ssl-certs-rebuild.info; then
          if [ ! -e "${_usEr}/log/ctrl/site.${_Dom}.cert-x1-rebuilt.info" ]; then
            _leParams="--cron --ipv4${_leChain:+ ${_leChain}}${_leCfg} --force"
            _log_ctrl_mark "site.${_Dom}.cert-x1-rebuilt.info"
          else
            _leParams="--cron --ipv4${_leChain:+ ${_leChain}}${_leCfg}"
          fi
        else
          _leParams="--cron --ipv4${_leChain:+ ${_leChain}}${_leCfg}"
        fi
        _dhArgs="--domain ${_Dom} ${_usEaliases}"
        if [ "${_leWild}" = "YES" ]; then
          echo "--domain *.${_wildBase}"
          _acct_in_real_dir "${_usEr}/tools/le" _chattr_plain_here config
          _dhArgs="--alias ${_Dom} --domain *.${_wildBase} --domain ${_wildBase} ${_usEaliases}"
          _dhArgs=" ${_dhArgs} --challenge dns-01 --hook '${_thisHook}'"
        fi
        echo "_leParams is ${_leParams}"
        echo "_dhArgs is ${_dhArgs}"
        su -s /bin/bash - ${_HM_U} -c "${_exeLe} ${_leParams} ${_dhArgs}"
        wait
        if [ "${_leWild}" = "YES" ]; then
          sleep 30
        else
          sleep 3
        fi
        echo "${_MOMENT}" >> "/var/log/boa/le/${_Dom}"
      fi
    fi
  fi
}

_daily_process() {
  ### config/, .drush/, log/ and .tmp/ are oN's: the vhost list is taken and
  ### every vhost and alias read only inside the real directory, bounded and
  ### never through a link or a FIFO (_acct_in_real_dir, _acct_read_in); the
  ### log/ctrl markers go through _log_ctrl_mark.
  local _vhD="${_usEr}/config/server_master/nginx/vhost.d" _vhTxt _alTxt _iniTxt
  # A control panel an aegir2boa db-import left half made, on a box armed
  # for the web group: its sites, vhosts and aliases may be the import's
  # own, half placed, so none of them is moved aside as a ghost until the
  # import is finished or undone (the rest of the account's pass goes on).
  if [ -s /etc/boa/control/instgrp-web-arm.ready.txt ] \
    && _a2b_import_unfinished "${_HM_U}"; then
    echo "NOTE: ${_HM_U}: an aegir2boa db-import is unfinished; no ghost site, vhost or alias moved on its half-made panel"
  else
    _cleanup_ghost_vhosts
    _cleanup_ghost_drushrc
  fi
  for _Site in `_acct_in_real_dir "${_vhD}" find . \
    -maxdepth 1 -mindepth 1 -type f | sort`; do
    _Site="${_vhD}/${_Site#./}"
    _MOMENT=$(date +%y%m%d-%H%M%S)
    echo ${_MOMENT} Start Counting Site ${_Site}
    _Dom="${_Site##*/}"
    _Dan=
    _Plx=
    _Plr=
    _Dir=
    _codeBaseCheckDir=
    _codeBaseCheckFile=
    _codeBaseCheckCtrl=
    _FOREIGN_CMS=NO
    _vhTxt=$(_acct_read_in "${_vhD}" "${_Dom}")
    if [ -e "${_vhD}/${_Dom}" ]; then
      _Plx=$(printf '%s\n' "${_vhTxt}" \
        | grep "root " \
        | cut -d: -f2 \
        | awk '{ print $2}' \
        | sed "s/[\;]//g" 2>&1)
      if [[ "${_Plx}" =~ "aegir/distro" ]]; then
        _Dan=hostmaster
      else
        _Dan="${_Dom}"
      fi
    fi
    _STATUS_DISABLED=NO
    _STATUS_TEST=$(grep "Do not reveal Aegir front-end URL here" \
      <<< "${_vhTxt}" 2>&1)
    if [[ "${_STATUS_TEST}" =~ "Do not reveal Aegir front-end URL here" ]]; then
      _STATUS_DISABLED=YES
      echo "${_Dom} site is DISABLED"
    fi
    if [ -e "${_usEr}/.drush/${_Dan}.alias.drushrc.php" ] \
      && [ "${_STATUS_DISABLED}" = "NO" ]; then
      echo "Dom is ${_Dom}"
      _alTxt=$(_acct_read_in "${_usEr}/.drush" "${_Dan}.alias.drushrc.php")
      _Dir=$(printf '%s\n' "${_alTxt}" \
        | sed -n "s/^[[:space:]]*'site_path'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" \
        | head -n 1 2>&1)
      _DIR_CTRL_F="${_Dir}/modules/boa_site_control.ini"
      _Plr=$(printf '%s\n' "${_alTxt}" \
        | sed -n "s/^[[:space:]]*'root'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" \
        | head -n 1 2>&1)
      _PLR_CTRL_F="${_Plr}/sites/all/modules/boa_platform_control.ini"
      # Skip the iteration if the alias-derived paths do not resolve under
      # an allowed BOA root. Guards against a compromised aegir-context user
      # rewriting the alias to redirect chown/chmod onto system paths.
      # _validate_safe_dir only bounds these to /data/disk, /var/aegir or
      # /home; it does NOT tie them to this account, and it resolves a planted
      # link rather than refusing it. Both names now sit in a group-writable
      # parent -- ~/static is 02775, and sites/ is 02771 on ~/static D8+
      # codebases since omega8cc/boa#1936 -- so a tenant can aim either at
      # another account or at /var/aegir and still pass. _validate_loop_dir
      # adds exactly the missing half: refuses a symlink, requires the
      # resolved path under ${_usEr} (or the shared platform store a legacy
      # instance may still host sites on).
      if [ -n "${_Dir}" ] \
        && { ! _validate_safe_dir "${_Dir}" || ! _validate_loop_dir "${_Dir}"; }; then
        echo "SKIP: _Dir not a plain dir under ${_usEr}: ${_Dir}"
        continue
      fi
      if [ -n "${_Plr}" ] \
        && { ! _validate_safe_dir "${_Plr}" || ! _validate_loop_dir "${_Plr}"; }; then
        echo "SKIP: _Plr not a plain dir under ${_usEr}: ${_Plr}"
        continue
      fi
      # The checks above validate the alias-derived roots, not the modules
      # dir the control INIs actually live in. That component sits in the
      # tenant-writable setgid tree, and the bare ">>" appends further down
      # follow a symlink planted there just as a rename does, so gate it
      # here too. Absent is allowed; a symlink, or a dir resolving outside
      # the account root, skips the iteration.
      if [ -n "${_Dir}" ] && ! _validate_ctrl_dir "${_Dir}/modules"; then
        echo "SKIP: not a plain dir under ${_usEr}: ${_Dir}/modules"
        continue
      fi
      if [ -n "${_Plr}" ] \
        && ! _validate_ctrl_dir "${_Plr}/sites/all/modules"; then
        echo "SKIP: not a plain dir under ${_usEr}: ${_Plr}/sites/all/modules"
        continue
      fi
      _desymlink_planted \
        "${_DIR_CTRL_F}" \
        "${_Dir}/modules/default.boa_site_control.ini" \
        "${_PLR_CTRL_F}" \
        "${_Plr}/sites/all/modules/default.boa_platform_control.ini"
      # Grav and Textpattern trees and static copies carry no BOA control INI:
      # nothing reads one there. Decide once, from the platform
      # root, AFTER the gates above -- a planted modules link skips a foreign
      # site's iteration exactly as it skips a Drupal one, which keeps every
      # later leg off that path -- and clear what an earlier release seeded.
      _FOREIGN_CMS=NO
      # both are asked: an older library's second test knows no static copies
      { _is_static_copies_root "${_Plr}" || _is_foreign_cms_root "${_Plr}"; } \
        && _FOREIGN_CMS=YES
      if [ "${_FOREIGN_CMS}" = "YES" ]; then
        if [ -n "${_Dir}" ] && [ ! -f "${_Dir}/settings.php" ]; then
          _heal_foreign_cms_ctrl_ini "${_Dir}/modules" boa_site_control.ini
        fi
        if [ ! -L "${_Plr}/sites" ] && [ ! -L "${_Plr}/sites/all" ]; then
          _heal_foreign_cms_ctrl_ini "${_Plr}/sites/all/modules" boa_platform_control.ini
          _heal_foreign_cms_ctrl_ini "${_Plr}/sites/all/themes" ""
          _heal_foreign_cms_ctrl_ini "${_Plr}/sites/all/libraries" ""
        fi
      fi
      if [ -e "${_Plr}" ]; then
        _PlrID=$(echo ${_Plr} \
          | openssl md5 \
          | awk '{ print $2}' \
          | tr -d "\n" 2>&1)
        if [ "${_ALLOW_CODEBASECHECK}" = "YES" ] \
          || [ -e "/etc/boa/.allow-codebasecheck.cnf" ]; then
          _codeBaseCheckDir="${_usEr}/log/ctrl"
          _codeBaseCheckFile="plr.${_PlrID}.codebasecheck-${_NOW}.info"
          _codeBaseCheckCtrl="${_codeBaseCheckDir}/${_codeBaseCheckFile}"
          _acct_in_real_dir "${_usEr}/log" mkdir -p ./ctrl 2> /dev/null
          if [ -x "/opt/local/bin/codebasecheck" ] \
            && [ -e "${_codeBaseCheckDir}" ] \
            && [ ! -e "${_codeBaseCheckCtrl}" ]; then
            codebasecheck "${_Plr}"
            wait
            _log_ctrl_mark "${_codeBaseCheckFile}"
          fi
        fi
        if [ "${_FOREIGN_CMS}" != "YES" ]; then
          _fix_platform_control_files
          _fix_o_contrib_symlink
        fi
        if [ -e "${_Dir}/drushrc.php" ]; then
          cd ${_Dir}
          if [ "${_Dan}" = "hostmaster" ]; then
            if [ ! -f "${_usEr}/log/ctrl/plr.${_PlrID}.hm-fix-${_NOW}.info" ]; then
              su -s /bin/bash - ${_HM_U} -c "drush8 cc drush" &> /dev/null
              wait
              # the account's code runs in this .tmp: its cache is removed
              # only where root or the account's own users own it, nothing
              # below a directory another user owns (_rm_tree_here)
              _perm_left_open
              _acct_in_real_dir "${_usEr}/.tmp" _rm_tree_here \
                "$(_acct_walk_uids "${_HM_U}")" ./cache
              _perm_left_note "${_usEr}/.tmp/cache" "the Drush cache leg"
              _run_drush8_hmr_cmd "dis update syslog dblog -y"
              _run_drush8_hmr_cmd "cron"
              _run_drush8_hmr_cmd "cache-clear all"
              _run_drush8_hmr_cmd "cache-clear all"
              _run_drush8_hmr_cmd "utf8mb4-convert-databases -y"
              _log_ctrl_mark "plr.${_PlrID}.hm-fix-${_NOW}.info"
            fi
          fi
          if [ ! -z "${_Dan}" ] \
            && [ "${_Dan}" != "hostmaster" ]; then
            if [ "${_FOREIGN_CMS}" != "YES" ]; then
              _if_site_db_conversion
            fi
            # Which PHP the site Drush wrappers run a Drupal 6 or 7 site on,
            # asked once here, in this shell: most of their calls below run
            # in a command substitution, whose answer is lost with it. A
            # night.inc.sh older than this file asks in each call instead.
            if [ "${_FOREIGN_CMS}" != "YES" ] && [ ! -e "${_Plr}/core" ] \
              && { [ -e "${_Plr}/modules/o_contrib_seven" ] \
              || [ -e "${_Plr}/modules/o_contrib" ]; } \
              && declare -F _night_site_php_ask > /dev/null 2>&1; then
              _night_site_php_ask
            fi
            searchStringB=".dev."
            searchStringC=".devel."
            searchStringD=".temp."
            searchStringE=".tmp."
            searchStringF=".temporary."
            searchStringG=".test."
            searchStringH=".testing."
            case ${_Dom} in
              *"$searchStringB"*) ;;
              *"$searchStringC"*) ;;
              *"$searchStringD"*) ;;
              *"$searchStringE"*) ;;
              *"$searchStringF"*) ;;
              *"$searchStringG"*) ;;
              *"$searchStringH"*) ;;
              *)
              if [ "${_MODULES_FIX}" = "YES" ]; then
                if [ "${_FOREIGN_CMS}" != "YES" ]; then
                  _fix_modules
                fi
                _fix_robots_txt
                _fix_llms_txt
              fi
              _le_ssl_check_update
              if [ "${_ENABLE_GOACCESS}" = "YES" ] && _ctrl_has "goaccess/${_Dom}.info"; then
                _noPrefixDom="${_Dom#www.}"
                # each name only as one the site's own vhost serves
                _if_gen_goaccess "${_noPrefixDom}" "${_vhTxt}"
                # A name without www. is the same report: built twice, it
                # parsed every access log twice a night
                if [ "${_noPrefixDom}" != "${_Dom}" ]; then
                  _if_gen_goaccess "${_Dom}" "${_vhTxt}"
                fi
              fi
              ;;
            esac
            if [ "${_FOREIGN_CMS}" != "YES" ]; then
              _fix_site_control_files
            fi
            if [ "${_FOREIGN_CMS}" != "YES" ] \
              && { [ -e "${_Plr}/modules/o_contrib_seven" ] \
              || [ -e "${_Plr}/modules/o_contrib" ]; }; then
              if [ "${_CLEAR_BOOST}" = "YES" ]; then
                _fix_boost_cache
              fi
              _fix_user_register_protection_with_vSet
              if [[ "${_xSrl}" =~ "OFF" ]]; then
                _run_drush8_cmd "advagg-force-new-aggregates"
                _run_drush8_cmd "cache-clear all"
                _run_drush8_cmd "cache-clear all"
              fi
            fi
          fi
        fi
        ###
        ### Detect permissions fix overrides, if set per platform.
        ###
        _DONT_TOUCH_PERMISSIONS=NO
        ### A Grav or Textpattern platform has no control INI to read this
        ### opt-out from; the box-wide switches below still apply.
        if [ "${_FOREIGN_CMS}" != "YES" ]; then
          ### The strip at the head of this iteration is many drush runs old by
          ### now: this late leg reads the INI once (_ctrl_ini_read) and
          ### appends through _ctrl_ini_add, never through a name swapped for a
          ### link or a FIFO since. The re-strip is a no-op on a regular file.
          _desymlink_planted "${_PLR_CTRL_F}"
          if _iniTxt=$(_ctrl_ini_read "${_PLR_CTRL_F}"); then
            _FIX_PERMISSIONS_PRESENT=$(grep "fix_files_permissions_daily" \
              <<< "${_iniTxt}" 2>&1)
            if [[ "${_FIX_PERMISSIONS_PRESENT}" =~ "fix_files_permissions_daily" ]]; then
              _DO_NOTHING=YES
            else
              _ctrl_ini_add "${_PLR_CTRL_F}" ";fix_files_permissions_daily = TRUE"
            fi
            _FIX_PERMISSIONS_TEST=$(grep "^fix_files_permissions_daily = FALSE" \
              <<< "${_iniTxt}" 2>&1)
            if [[ "${_FIX_PERMISSIONS_TEST}" =~ "fix_files_permissions_daily = FALSE" ]]; then
              _DONT_TOUCH_PERMISSIONS=YES
            fi
          fi
        fi
        if [ -e "${_Plr}/profiles" ] \
          && [ -e "${_Plr}/web.config" ] \
          && [ ! -e "${_Plr}/core" ] \
          && [ ! -f "${_Plr}/profiles/SA-CORE-2014-005-D7-fix.info" ]; then
          ### read bounded, never through a link at the name or blocked on a
          ### FIFO (see _fix_seven_core_patch)
          _PATCH_TEST=$(_site_in_resolved_dir "${_Plr}/includes/database" \
            _acct_read_plain_here database.inc \
            | grep "foreach (array_values(\$data)" 2>&1)
          if [[ "${_PATCH_TEST}" =~ "array_values" ]]; then
            _DONT_TOUCH_PERMISSIONS="${_DONT_TOUCH_PERMISSIONS}"
          else
            _DONT_TOUCH_PERMISSIONS=NO
          fi
        fi
        if [ -e "/etc/boa/.dont.touch.permissions.cnf" ] \
          || [ "${_SKIP_PERMISSIONS_PASS}" = "YES" ]; then
          _DONT_TOUCH_PERMISSIONS=YES
        fi
        if [ "${_DONT_TOUCH_PERMISSIONS}" = "NO" ] \
          && [ "${_PERMISSIONS_FIX}" = "YES" ]; then
          _fix_permissions
        fi
      fi
      _MOMENT=$(date +%y%m%d-%H%M%S)
      echo ${_MOMENT} End Counting Site ${_Site}
    fi
  done
}
