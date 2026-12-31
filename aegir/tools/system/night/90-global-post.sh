#!/bin/bash

###
### 90-global-post.sh -- global, once-per-run maintenance that must happen after
### the per-account work (in the fan-out model, after all accounts join). Carved
### out of owl.sh (Phase 3 of the owl.sh/night split): shared-codebase + ghost
### cleanup, empty-hostmaster-platform removal, weblog teardown, incident
### detection, the Nginx forward-secrecy / DH-param refresh (+ single reload), and
### the /data tree permission sweep + backup pruning. Sourced by owl.sh today
### and called in place; becomes the post-join step run once by owl.sh later.
###
### Touches shared/global resources (the master /var/aegir tree, /data/all,
### /etc/ssl/private, a single `service nginx reload`), so it must NEVER run inside
### the per-account fan-out. The /run/daily-fix.pid lock stays owned by the
### orchestrator (owl.sh), not released here.
###
# shellcheck disable=SC1091
[ -r "/var/xdrago/night/night.inc.sh" ] && . /var/xdrago/night/night.inc.sh

# A night.inc.sh older than this worker has no _path_real or _path_real_m;
# an undefined function returns 127, which the codebase and platform checks
# below would read as a path that does not resolve, judging one in use as
# unused. Carry the library bodies.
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
if ! declare -F _path_real_m > /dev/null 2>&1; then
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
fi

# night.inc.sh is delivered by its own fNN fetch, so this worker can land ahead
# of a library that predates the in-flight gate. Every "_provision_running &&
# return" below is fail-OPEN in that state -- an undefined function returns 127,
# which reads as "no Provision task running" and lets the cleanups below delete
# through a live task. Deliberately the BROAD substring form, not a copy of the
# anchored library body: it runs only while the library is behind, and
# over-matching there merely skips a cleanup (see night.inc.sh).
if ! declare -F _provision_running > /dev/null 2>&1; then
  _provision_running() {
    pgrep -f provision > /dev/null 2>&1
  }
fi
# The same skew, failing closed: an undefined in-flight gate returns 127, which
# would read as "no BOA pass running".
declare -F _night_boa_pass_active > /dev/null 2>&1 \
  || _night_boa_pass_active() { return 0; }

# oN owns its /data/disk/oN (config/, .drush/, .tmp/, distro/ and every
# platform there), so any name below it can be a link or a FIFO, and any
# directory on the way can itself be a link. Root reads, edits and sets modes
# there only through the helpers below, inside the real directory. The
# _acct_* bodies are the helper.sh.inc and 20-sites.sh ones (the night family
# never sources helper.sh.inc), carried unless already defined.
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
if ! declare -F _acct_put_same_here > /dev/null 2>&1; then
  # ./$1 in the current (pinned) directory replaced by the exact bytes $2,
  # only while ./$1 is a regular file below 1 MiB (so a bounded read saw all
  # of it): a fresh file with the owner, group and read/write bits of the
  # file it replaces, then renamed over the name. The temp is created,
  # written, owned and moded through one handle opened O_EXCL|O_NOFOLLOW, so
  # nothing root owns is ever chowned by name in a directory the account can
  # write (a hard link renamed over the temp name before a chown by name
  # would have handed another file to the owner of the file it replaces); a
  # swap before the rename only lands a file the account could have put
  # there itself. The mode keeps only the read/write bits of the file it
  # replaces, as before.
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
fi
if ! declare -F _acct_read_plain_here > /dev/null 2>&1; then
  # ./$1 of the current (pinned) directory as text: status 1, and nothing,
  # unless it is a regular file; read as _acct_read_here reads it.
  _acct_read_plain_here() {
    [ -f "./${1}" ] && [ ! -L "./${1}" ] || return 1
    _acct_read_here "${1}"
  }
fi
if ! declare -F _acct_sed_same_here > /dev/null 2>&1; then
  # ./$1 edited by the sed arguments after it, as sed -i edited it (the same
  # bytes: the trailing "x" keeps every newline through the substitutions),
  # and put back as _acct_put_same_here puts it.
  _acct_sed_same_here() {
    local _n="${1}" _c
    shift
    _c=$(_acct_read_plain_here "${_n}" && echo x) || return 1
    _c=$(printf '%s' "${_c%x}" | sed "$@"; echo x)
    _acct_put_same_here "${_n}" "${_c%x}"
  }
fi

# A mode set on names in the current (pinned) directory, never through a
# link: each name is opened without following one and without blocking on a
# FIFO, checked to be the expected type and changed through the open handle.
# Run it inside a pinned directory or from find -execdir: O_NOFOLLOW covers
# the last name only. Args: f|d (regular file or directory), the mode
# (octal), the names.
# A directory keeps its set-user-ID and set-group-ID bits unless the mode has
# five digits (02775, 00755), as chmod(1) does with a numeric mode.
# A regular file is changed only while it has a single link: a hard link put
# at a name (or anywhere in a walked tree) is left alone, so the mode never
# reaches the file it names.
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
# The modes of /data/conf (the current, pinned directory) and everything
# below it, as the Octopus upgrade sets them: directories 0755, files 0644
# (the records _CONF_ROOT_PL names kept root's alone),
# each through the entry's own handle (_CONF_ROOT_PL), and the top 0711.
_global_conf_modes_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  perl -e "${_CONF_ROOT_PL}" 0755 0644 .
  find . -mindepth 1 \( -type d -o -type f \) \
    -execdir perl -e "${_CONF_ROOT_PL}" 0755 0644 {} +
  chmod 0711 .
)

# The uids root's walks over the account $1's trees act on, comma-separated:
# root's own (0) and those of every identity of the account as passwd names
# them (oN and oN.<name>); status 1, and nothing, unless the account itself
# is in passwd. One text with night/20-sites.sh's.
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
# As _NIGHT_FCHMOD_PL, given first the uids it acts for (_acct_walk_uids): a
# name another named uid owns keeps its mode and is printed (dev:ino), and
# nothing is changed unless the current directory and every directory above
# it, up to /, are owned by those uids. One text with night/20-sites.sh's.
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

# The modes of every account platform's sites/all/{libraries,modules,themes}
# trees: directories 02775, files 0664. The account owns distro/ and every
# platform in it, so each tree is walked from inside its real directory and
# every mode goes through a handle that never follows a link, and only on
# what root or the account's own identities own (_SAT_CHMOD_OWN_PL): its
# logins can rename into these trees what another account left
# group-writable, a whole directory with owner-only files in it, which keeps
# its modes with everything below it; nothing changes in a tree that is
# another user's. An account not in passwd is left alone.
_distro_sites_all_modes() {
  local _pDis _a _o _n _x
  local -A _left=()
  for _pDis in /data/disk/*/distro/*/*/sites/all/{libraries,modules,themes}; do
    [ -d "${_pDis}" ] || continue
    _a="${_pDis#/data/disk/}"
    _a="${_a%%/*}"
    _o=$(_acct_walk_uids "${_a}") || continue
    # a tree that is another user's is left whole and counted once: find
    # hands the walker its start as ./., and only a "." names a refused place
    _x=$(_acct_in_real_dir "${_pDis}" perl -e "${_SAT_CHMOD_OWN_PL}" -- "${_o}" d 02775 . 2> /dev/null)
    if [ -n "${_x}" ]; then
      _left["${_a}"]+="${_x}"$'\n'
      continue
    fi
    # what the walker leaves for another owner, by dev:ino, per account
    _left["${_a}"]+="$(_acct_in_real_dir "${_pDis}" find . -type d \
      -execdir perl -e "${_SAT_CHMOD_OWN_PL}" -- "${_o}" d 02775 {} + 2> /dev/null)"$'\n'
    _left["${_a}"]+="$(_acct_in_real_dir "${_pDis}" find . -type f \
      -execdir perl -e "${_SAT_CHMOD_OWN_PL}" -- "${_o}" f 0664 {} + 2> /dev/null)"$'\n'
  done
  for _a in "${!_left[@]}"; do
    _n=$(printf '%s' "${_left[${_a}]}" | grep -E '^[0-9]+:[0-9]+$' | sort -u | grep -c .)
    [[ "${_n}" =~ ^[1-9][0-9]*$ ]] || continue
    echo "NOTE: ${_a}: the release's sites/all modes left ${_n} entries owned by another user as they were"
  done
  return 0
}

# Every vhost in the current (pinned) vhost.d still carrying TLSv1.1 in its
# protocol list, edited as sed -i edited it; the others are left untouched.
# One grep lists them, reading only the regular files under 1 MiB directly
# there (the ones _acct_sed_same_here edits) for at most 60 seconds; -D skip
# never blocks on a FIFO or a device put at a name since the listing, and
# _acct_sed_same_here refuses a link or a FIFO swapped in after it. When the
# listing or grep cannot tell (an error, a timeout), each vhost is read
# bounded and edited only when it holds the line. Names in subdirectories
# and dot-names are not vhosts nginx reads. A record starting with / carries
# a status: no name listed here holds one.
_vhost_tls11_drop_here() {
  local _f _rc=""
  local -a _n=() _m=()
  while LC_ALL=C IFS= read -r -d '' _f; do
    case "${_f}" in
      /rc=*) _rc="${_f#/rc=}"; continue ;;
    esac
    _f="${_f#./}"
    case "${_f}" in
      */*|.*) continue ;;
    esac
    _n+=( "${_f}" )
  done < <(find . -mindepth 1 -maxdepth 1 -type f -size -1048576c -print0 2> /dev/null
    printf '/rc=%s\0' "$?")
  # A failed listing is never read as grep's "no match".
  [ "${_rc}" = "0" ] || _rc="list"
  if [ "${_rc}" = "0" ] && [ "${#_n[@]}" -gt 0 ]; then
    _rc=""
    while LC_ALL=C IFS= read -r -d '' _f; do
      case "${_f}" in
        /rc=*) _rc="${_f#/rc=}" ;;
        *) _m+=( "${_f}" ) ;;
      esac
    done < <(LC_ALL=C timeout 60 grep -lZ -F -d skip -D skip \
      -e "TLSv1.1 TLSv1.2 TLSv1.3;" -- "${_n[@]}" 2> /dev/null
      printf '/rc=%s\0' "$?")
  fi
  case "${_rc}" in
    0|1)
      for _f in "${_m[@]}"; do
        _acct_sed_same_here "${_f}" "s/TLSv1.1 TLSv1.2 TLSv1.3;/TLSv1.2 TLSv1.3;/g"
      done
      ;;
    *)
      for _f in ./*; do
        _f="${_f#./}"
        _acct_read_plain_here "${_f}" | grep -qF -- "TLSv1.1 TLSv1.2 TLSv1.3;" || continue
        _acct_sed_same_here "${_f}" "s/TLSv1.1 TLSv1.2 TLSv1.3;/TLSv1.2 TLSv1.3;/g"
      done
      ;;
  esac
}

_delete_this_empty_hostmaster_platform() {
  _run_drush8_hmr_master_cmd "hosting-task @platform_${_T_PFM_NAME} delete --force"
  echo "Old empty platform_${_T_PFM_NAME} will be deleted"
}

# Every platform alias of the master with the root it names, the docroot
# served from there (the root again when there is none) and where that
# docroot resolves, so two spellings of one tree through a link match.
# $1, an epoch: only the aliases written since then.
_night_master_platform_root_lines() {
  local _f _r _d
  local -a _l
  if [ -n "${1:-}" ]; then
    mapfile -d '' -t _l < <(find /var/aegir/.drush -mindepth 1 -maxdepth 1 -type f \
      -name 'platform_*.alias.drushrc.php' -newermt "@${1}" -print0 2> /dev/null)
  else
    _l=( /var/aegir/.drush/platform_*.alias.drushrc.php )
  fi
  for _f in "${_l[@]}"; do
    [ -f "${_f}" ] || continue
    _r=$(cat "${_f}" \
      | sed -n "s/^[[:space:]]*'root'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" \
      | head -n 1 2>&1)
    [ -n "${_r}" ] || continue
    _d=$(_detect_real_docroot "${_r}")
    printf '%s\t%s\t%s\t%s\n' "${_f}" "${_r}" "${_d:-${_r}}" \
      "$(_path_real "${_d:-${_r}}" 2> /dev/null)"
  done
  return 0
}

# A task of the master in flight in any phase: its front end (hosting-task,
# before the backend child exists), the backend's provision-<task> and its
# executor.
_night_master_tasks_alive() {
  pgrep -u aegir -f "hosting-task( |$)" > /dev/null 2>&1 && return 0
  pgrep -u aegir -f '(^| )provision-[a-z0-9-]+( |$)' > /dev/null 2>&1 && return 0
  pgrep -u aegir -f "^([^ ]*/)?(php[0-9.]*|su|env|drush[0-9]*)( |$).*provision" > /dev/null 2>&1 && return 0
  return 1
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

_check_old_empty_hostmaster_platforms() {
  _provision_running && { echo "INFO: provision task active -- skipping empty-platform cleanup"; return; }
  if [ -n "${_DEL_OLD_EMPTY_PLATFORMS}" ] \
	&& [ "${_DEL_OLD_EMPTY_PLATFORMS}" -gt 0 ]; then
	_DO_NOTHING=YES
  else
    if [ "${_hostedSys}" = "YES" ]; then
	  _DEL_OLD_EMPTY_PLATFORMS="3"
	else
	  _DEL_OLD_EMPTY_PLATFORMS="7"
	fi
  fi
  if [ ! -z "${_DEL_OLD_EMPTY_PLATFORMS}" ]; then
    if [ "${_DEL_OLD_EMPTY_PLATFORMS}" -gt 0 ]; then
      echo "_DEL_OLD_EMPTY_PLATFORMS is set to \
        ${_DEL_OLD_EMPTY_PLATFORMS} days on /var/aegir instance"
      _snapT=$(date +%s)
      _rootLines=$(_night_master_platform_root_lines)
      for _Platform in `find /var/aegir/.drush/platform_* -maxdepth 1 -mtime \
        +${_DEL_OLD_EMPTY_PLATFORMS} -type f | sort`; do
        # the shortest prefix: a name holding "platform_" itself must not
        # turn into another platform's name for the Delete below
        _T_PFM_NAME="${_Platform##*/}"
        _T_PFM_NAME="${_T_PFM_NAME#platform_}"
        _T_PFM_NAME="${_T_PFM_NAME%.alias.drushrc.php}"
        # the name reaches a drush command line
        [[ "${_T_PFM_NAME}" =~ ^[A-Za-z0-9._-]+$ ]] || continue
        _T_PFM_ROOT=$(cat ${_Platform} \
          | sed -n "s/^[[:space:]]*'root'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" \
          | head -n 1 2>&1)
        # The alias keeps the path the platform was registered with, which for
        # a Composer build can be its app root; site_path and sites/all live
        # under the docroot Provision serves, so both tests below read that
        # (the site test keeps the raw-root spelling too, so it only gains).
        _T_PFM_DOC=$(_detect_real_docroot "${_T_PFM_ROOT}")
        _T_PFM_SITE=$(grep -e "${_T_PFM_ROOT}/sites/" \
          -e "${_T_PFM_DOC:-${_T_PFM_ROOT}}/sites/" \
          /var/aegir/.drush/*.drushrc.php \
          | grep site_path 2>&1)
        if [ -z "${_T_PFM_DOC}" ]; then
          # Version-agnostic emptiness: no index.php at the alias root nor
          # under web/docroot/html. Do NOT key on sites/all, which D8+ dropped.
          _ubDir=$(_ghost_unfinished_build "$(cat "${_Platform}" 2> /dev/null)" "${_T_PFM_ROOT}")
          if [ -n "${_ubDir}" ]; then
            echo "GHOST platform ${_T_PFM_ROOT} kept: the build into ${_ubDir} never finished; delete the platform in the control panel to remove both"
          elif _cnf_flag_yes /root/.barracuda.cnf _GHOST_PLATFORMS_CLEANUP; then
            mkdir -p /var/aegir/undo
            mv -f /var/aegir/.drush/platform_${_T_PFM_NAME}.alias.drushrc.php /var/aegir/undo/ &> /dev/null
            echo "GHOST platform ${_T_PFM_ROOT} detected and moved to /var/aegir/undo/"
          else
            echo "GHOST platform ${_T_PFM_ROOT} detected (dry-run; set _GHOST_PLATFORMS_CLEANUP=YES in /root/.barracuda.cnf to move)"
          fi
        fi
        if [[ "${_T_PFM_SITE}" =~ ".restore" ]]; then
          echo "WARNING: ghost site leftover found: ${_T_PFM_SITE}"
        fi
        if [ -z "${_T_PFM_SITE}" ] \
          && [ -e "${_T_PFM_DOC:-${_T_PFM_ROOT}}/sites/all" ]; then
          # A tree another alias also names is never deleted here: the alias
          # of a platform the control panel already deleted can name a live
          # platform's tree, and its Delete removes that platform's code.
          # The master's own task queue keeps running while the nightly does:
          # none of its tasks may be in flight, and an alias written since the
          # list was read joins it (the list itself is kept, so an alias moved
          # to undo above still counts).
          if _night_boa_pass_active || _night_master_tasks_alive; then
            echo "INFO: a task of the master or a BOA pass is running -- stopping empty-platform cleanup"
            break
          fi
          _rootNew=$(_night_master_platform_root_lines "$(( _snapT - 1 ))")
          _twin=$(awk -F '\t' -v f="${_Platform}" -v r="${_T_PFM_ROOT}" \
            -v d="${_T_PFM_DOC:-${_T_PFM_ROOT}}" \
            -v x="$(_path_real "${_T_PFM_DOC:-${_T_PFM_ROOT}}" 2> /dev/null)" \
            '$1 != f && ($2 == r || $3 == d || (x != "" && $4 == x)) { print $1; exit }' \
            <<< "${_rootLines}"$'\n'"${_rootNew}")
          if [ -n "${_twin}" ]; then
            _twin="${_twin##*/}"
            _twinMsg=$(printf '%s' "platform_${_T_PFM_NAME} names the same tree as ${_twin%.alias.drushrc.php} (${_T_PFM_DOC:-${_T_PFM_ROOT}}): neither is deleted; remove the alias of the one the control panel no longer lists" \
              | LC_ALL=C tr -cd ' -~' | cut -c1-600)
            echo "WARNING: ${_twinMsg}"
            # a log line alone is silence: tell the operator
            if declare -F _night_notice > /dev/null 2>&1; then
              ( unset _MY_OCTO_EMAIL
                _night_notice "pfm-twin-master" \
                  "BOA nightly on $(hostname -f): two platforms name one tree in the master" \
                  "master: ${_twinMsg}" )
            fi
          else
            _delete_this_empty_hostmaster_platform
          fi
        fi
      done
    fi
  fi
}

# The shared store as root works in it at night, in _gSt: /data/all when it
# is a real directory; /data/disk/all when a link of root's at /data/all
# leads there through root's own links and directories only, each closed to
# others (_ROOT_REAL_PATH_PL, _SAT_STORE_TARGET_PL), or when there is no
# /data/all. Status 2 for any other link at /data/all, which is never
# followed (a night.inc.sh without the store rule leaves every link
# alone): the work waits for the Octopus upgrade that takes the store back,
# or stops and says how to repair it. Status 1 when there is no store. The
# rule the cron writers and the post-upgrade modes fix use.
_global_store_pick() {
  _gSt=""
  if [ -L "/data/all" ]; then
    if [ -n "${_SAT_STORE_TARGET_PL:-}" ] && [ -n "${_ROOT_REAL_PATH_PL:-}" ]; then
      _gSt="$(perl -e "${_ROOT_REAL_PATH_PL}" -- /data/all 2> /dev/null)"
      perl -e "${_SAT_STORE_TARGET_PL}" -- "${_gSt}" &> /dev/null && return 0
    fi
    _gSt=""
    return 2
  elif [ -d "/data/all" ]; then
    _gSt=/data/all
  elif [ ! -e "/data/all" ] && [ -d "/data/disk/all" ]; then
    _gSt=/data/disk/all
  else
    return 1
  fi
  return 0
}
# Why the store is left alone (status 2 above), for a caller's one line.
_global_store_why() {
  if declare -F _store_link_why > /dev/null 2>&1; then
    _store_link_why
  else
    echo "/data/all is a link, and this night.inc.sh cannot check where it leads"
  fi
}
# True when the current (pinned) directory is root's and no one else can
# write in it.
_global_root_only_here() {
  local _m
  _m=$(stat -c '%u %a' . 2> /dev/null) || return 1
  [ "${_m%% *}" = "0" ] && [[ "${_m##* }" =~ ^[0-7]+$ ]] \
    && [ "$(( 8#${_m##* } & 8#022 ))" = "0" ]
}

# Pairs on stdin, a link and its target as written. Each link is taken twice:
# by its target's name (a relative one from where the link sits) and by
# where it leads through every link on the way. A target in the store, $1
# its real path, is noted under <serial>/<codebase>, or <serial> for a link
# to a serial itself, or "/" for one to the store itself or above it, with
# the first link found: in _cbIn for a link in the store's tree $2 (unless
# it leads back into that tree), in _cbUse for any other link ($2 empty).
_shared_codebases_note() {
  local _p _l _x _t _r _k
  while LC_ALL=C IFS= read -r -d '' _p && LC_ALL=C IFS= read -r -d '' _l; do
    [[ "${_p}" == /* ]] || _p="${1}/${_p#./}"
    [[ "${_l}" == /* ]] || _l="${_p%/*}/${_l}"
    case "${_l}" in
      */|*//*|*/./*|*/../*|*/.|*/..)
        _l="$(realpath -m -s -- "${_l}" 2> /dev/null)" ;;
    esac
    _x="$(_path_real_m "${_p}" 2> /dev/null)"
    for _t in "${_l}" "${_x}"; do
      [ -n "${_t}" ] || continue
      _k=""
      case "/data/all/" in "${_t%/}/"*) _k="/" ;; esac
      case "${1}/" in "${_t%/}/"*) _k="/" ;; esac
      if [ -z "${_k}" ]; then
        case "${_t}" in
          /data/all/?*) _r="${_t#/data/all/}" ;;
          "${1}"/?*) _r="${_t#"${1}"/}" ;;
          *) continue ;;
        esac
        _k="${_r%%/*}"
        [ "${_r}" = "${_k}" ] || { _r="${_r#*/}"; _k="${_k}/${_r%%/*}"; }
      fi
      if [ -z "${2}" ]; then
        [ -n "${_cbUse[${_k}]:-}" ] || _cbUse[${_k}]="${_p}"
      elif [ "${_k}" != "${2}" ]; then
        [ -n "${_cbIn[${_k}]:-}" ] || _cbIn[${_k}]="${_p}"
      fi
    done
  done
}
# The codebase $2 of the current (pinned) serial $1, unused or dead ($3),
# moved into the cleanup directory, or only named while the flag is off.
_shared_codebase_move() {
  local _cd="/data/all/${1}/${2}" _to _what _how
  _what="Unused ${_cd}"
  _how="no longer used ${_cd}"
  if [ "${3}" = "dead" ]; then
    _what="Dead ${_cd} (its profiles link leads nowhere)"
    _how="dead ${_cd} (its profiles link leads nowhere)"
  fi
  if _cnf_flag_yes /root/.barracuda.cnf _SHARED_CODEBASES_CLEANUP; then
    _to="${_CLD}/data/all/${1}/"
    if ( umask 022; mkdir -p "${_CLD}" ) \
      && _acct_in_real_dir "${_CLD}" _global_root_only_here \
      && ( umask 022; mkdir -p "${_to}" ); then
      echo "Moving ${_how} to ${_to}"
      mv -f -- "./${2}" "${_to}"
    else
      echo "${_what} not moved: ${_CLD} is not a real directory of root's closed to others"
    fi
  else
    echo "${_what} detected (dry-run; set _SHARED_CODEBASES_CLEANUP=YES in /root/.barracuda.cnf to move)"
  fi
}

# The text of every platform alias in the current (pinned) .drush, one
# after another, each read bounded and never through a link or a FIFO.
_platform_aliases_text_here() {
  local _a _rc=0
  for _a in ./platform_*.alias.drushrc.php; do
    [ -e "${_a}" ] || [ -L "${_a}" ] || continue
    _acct_read_plain_here "${_a#./}" || _rc=1
    echo
  done
  return "${_rc}"
}

# True when a registered platform alias names the tree $1: the master's
# aliases as they always were, the accounts' ones in the text $2 holds, read
# once per run inside each real .drush.
_platform_alias_names() {
  grep -qsF -e "'${1}'" -e "'${1}/" \
    /var/aegir/.drush/platform_*.alias.drushrc.php && return 0
  grep -qsF -e "'${1}'" -e "'${1}/" -- "${2}"
}

# The codebases of the current (pinned) serial $1, when it holds o_contrib.
# A real directory holding a real profiles/ directory is unused when no
# account platform and no other tree in the store links into it; one whose
# profiles is a link leading nowhere is dead when, as well, no platform
# alias names it ($2, the aliases' text: without it none is judged dead).
# $3 is the store's real path.
_shared_codebases_serial_here() {
  local _p _CodebaseDir _kind
  [ -d "./o_contrib" ] || return 0
  for _p in ./*; do
    _p="${_p#./}"
    [ -d "./${_p}" ] && [ ! -L "./${_p}" ] || continue
    # The names platforms link to: the store by its /data/all name.
    _CodebaseDir="/data/all/${1}/${_p}"
    if [ -d "./${_p}/profiles" ] && [ ! -L "./${_p}/profiles" ]; then
      # Defensive: a tree with a detectable docroot is a real codebase of any
      # version -- never reap it. This loop targets the legacy D6/D7 shared
      # /data/all store (anchored on a root-level profiles/); D8+ codebases
      # are self-contained under distro/ and are not managed here.
      [ -n "$(_detect_real_docroot "./${_p}")" ] && continue
      _kind=unused
    elif [ -L "./${_p}/profiles" ] && [ ! -e "./${_p}/profiles" ] \
      && [ -n "${2}" ]; then
      # Its docroot can still answer through the shared core it links to,
      # so a registered platform alias, not the docroot, says it is used.
      _kind=dead
    else
      continue
    fi
    [ -n "${_cbUse[${1}/${_p}]:-}${_cbUse[${1}]:-}${_cbUse[/]:-}" ] && continue
    if [ -n "${_cbIn[${1}/${_p}]:-}${_cbIn[${1}]:-}${_cbIn[/]:-}" ]; then
      echo "Kept ${_CodebaseDir}: ${_cbIn[${1}/${_p}]:-${_cbIn[${1}]:-${_cbIn[/]}}} links into it"
      continue
    fi
    if [ "${_kind}" = "dead" ] \
      && { _platform_alias_names "${_CodebaseDir}" "${2}" \
        || _platform_alias_names "${3}/${1}/${_p}" "${2}"; }; then
      echo "Kept ${_CodebaseDir}: its profiles link leads nowhere, but a platform is registered on it"
      continue
    fi
    _shared_codebase_move "${1}" "${_p}" "${_kind}"
  done
}
# Each serial of the current (pinned) store that is a real directory, once
# every link is read that may lead into its codebases: those in the store's
# trees (_cbIn), and as use (_cbUse) those of the account platforms (each
# platform's own entry and the links at its top) and, from the platform
# aliases' text in $1, where each registered platform root leads and the
# links at its top (each real directory once, however its roots are
# spelled; read as var_export writes them, escapes included). Nothing is
# judged when a link could not be read, or a root could not (one split over
# lines): a failed find (glob unexpanded, unreadable tree) is not evidence a
# codebase is unused. Paths are bytes here, for read and for the tools it
# runs: in a UTF-8 locale read takes a byte that is not UTF-8 for the start
# of a character and swallows the delimiter after it, joining two links or
# two roots into one, and grep skips a line holding such a byte.
_shared_codebases_here() {
  local -x LC_ALL=C
  local _s _t _r _x _gReal _rc=0 _q="'" _rxT _rxU
  local -A _cbIn=() _cbUse=() _rSeen=()
  _rxT="${_q}root${_q} => ${_q}([^${_q}\\\\]|\\\\.)*${_q}"
  _rxU="${_q}root${_q} => ${_q}([^${_q}\\\\]|\\\\.)*\$"
  _gReal="$(/bin/pwd -P)"
  for _t in ./*/*; do
    _t="${_t#./}"
    [ -d "./${_t}" ] && [ ! -L "./${_t}" ] && [ ! -L "./${_t%%/*}" ] || continue
    [ -e "./${_t}/profiles" ] || [ -L "./${_t}/profiles" ] || continue
    _shared_codebases_note "${_gReal}" "${_t}" \
      < <(find "./${_t}" -type l -printf '%p\0%l\0' 2> /dev/null)
    wait "$!" || _rc=1
  done
  _shared_codebases_note "${_gReal}" "" \
    < <(find /data/disk/*/distro/*/ -maxdepth 1 -mindepth 1 \
      -type l -printf '%p\0%l\0' 2> /dev/null)
  wait "$!" || _rc=1
  _shared_codebases_note "${_gReal}" "" \
    < <(find /data/disk/*/distro/*/*/ -maxdepth 1 -mindepth 1 \
      -type l -printf '%p\0%l\0' 2> /dev/null)
  wait "$!" || _rc=1
  if [ -n "${1}" ]; then
    grep -aqE "${_rxU}" -- "${1}" && _rc=1
    while IFS= read -r _r; do
      [ -n "${_r}" ] || continue
      _x="$(_path_real "${_r}" 2> /dev/null)" || continue
      [ -z "${_rSeen[${_x}]:-}" ] || continue
      _rSeen[${_x}]=1
      _shared_codebases_note "${_gReal}" "" < <(printf '%s\0%s\0' "${_r}" "${_x}")
      [ -d "${_x}" ] || continue
      _shared_codebases_note "${_gReal}" "" \
        < <(find "${_x}" -maxdepth 1 -mindepth 1 -type l -printf '%p\0%l\0' 2> /dev/null)
      wait "$!" || _rc=1
    done < <(grep -aoE "${_rxT}" -- "${1}" \
      | sed -e "s/^${_q}root${_q} => ${_q}//" -e "s/${_q}\$//" -e 's/\\\(.\)/\1/g' | sort -u)
  fi
  if [ "${_rc}" != "0" ]; then
    echo "Skipping the shared codebases cleanup: the links in the store or in the account platforms could not all be read"
    return 0
  fi
  for _s in ./*; do
    _s="${_s#./}"
    [ -d "./${_s}" ] && [ ! -L "./${_s}" ] || continue
    _acct_in_real_dir "./${_s}" _shared_codebases_serial_here "${_s}" "${1}" "${_gReal}"
  done
}
# A shared codebase no account platform links to is moved out of the store
# (or only named, the default dry run). The store is used only as the rule
# above allows, and each serial and codebase only as the real directory
# found inside it, never through a link; a codebase is moved by its name in
# its serial, into a directory of root's that no one else can write.
# A codebase another tree in the store links into stays: a tree whose
# profiles is a link (an account platform's tree copied into the store)
# reaches another serial's codebase that way, and moving that codebase
# leaves the tree's links leading nowhere. Such a tree whose profiles link
# leads nowhere is dead, and goes the same way once no platform alias
# names it and nothing links into it.
_shared_codebases_cleanup() {
  _provision_running && { echo "INFO: provision task active -- skipping shared-codebases cleanup"; return; }
  local _gSt _sRc _aliasText _u
  [ -L "/data/all" ] || [ -d "/data/all" ] || return 0
  _global_store_pick
  _sRc=$?
  if [ "${_sRc}" = "2" ]; then
    echo "ALRT: the shared codebases cleanup waits: $(_global_store_why)"
    return 0
  fi
  [ "${_sRc}" = "0" ] || return 0
  if [ -L "/data/all" ]; then
    _CLD="/data/disk/codebases-cleanup"
  else
    _CLD="/var/backups/codebases-cleanup"
  fi
  # Every platform alias, the master's and the accounts', read once. Each
  # registered platform root counts as use, so a night without all of them
  # judges nothing.
  _aliasText=$(mktemp) \
    || { echo "INFO: no temporary file for the platform aliases -- skipping shared-codebases cleanup"; return; }
  for _u in /var/aegir /data/disk/*; do
    [ -d "${_u}/.drush" ] || continue
    if ! _acct_in_real_dir "${_u}/.drush" _platform_aliases_text_here >> "${_aliasText}"; then
      echo "INFO: the platform aliases in ${_u}/.drush could not be read -- skipping shared-codebases cleanup"
      rm -f -- "${_aliasText}"
      return
    fi
  done
  _acct_in_real_dir "${_gSt}" _shared_codebases_here "${_aliasText}"
  rm -f -- "${_aliasText}"
}
_ghost_codebases_cleanup() {
  _provision_running && { echo "INFO: provision task active -- skipping ghost-codebases cleanup"; return; }
  local _aliasText _u
  # Without the aliases nothing is known to be unused, so nothing is moved.
  _aliasText=$(mktemp) \
    || { echo "INFO: no temporary file for the platform aliases -- skipping ghost-codebases cleanup"; return; }
  for _u in /data/disk/*; do
    [ -d "${_u}/.drush" ] || continue
    _acct_in_real_dir "${_u}/.drush" _platform_aliases_text_here >> "${_aliasText}"
  done
  _CLD="/var/backups/ghost-codebases-cleanup"
  # A box with no distro/NNN/<codebase>/ tree leaves the glob unexpanded;
  # skipping it keeps the nightly log free of a false "cannot access".
  for i in /data/disk/*/distro/*/*/; do
    [[ -d "${i}" ]] || continue
    _CodebaseTest=$(find "${i}" -maxdepth 1 -mindepth 1 \
      -type d -name vendor 2> /dev/null | sort)
    for _vendor in ${_CodebaseTest}; do
      _ParentDir=`echo ${_vendor} | sed "s/\/vendor//g"`
      ### The platform root is group-writable, so what is on disk there is
      ### not evidence that a tree is unused: a tree still named by a
      ### registered platform alias is never treated as a ghost.
      if _platform_alias_names "${_ParentDir}" "${_aliasText}"; then
        continue
      fi
      if [ -n "$(_detect_real_docroot "${_ParentDir}")" ]; then
        # A detectable docroot (index.php at root or under web/docroot/html)
        # means a real codebase of ANY Drupal version -- never a ghost. Do NOT
        # key on sites/all, which D8+ dropped (web/sites/default, no sites/all).
        _CLEAN_THIS=SKIP
      else
        _CLEAN_THIS="${_ParentDir}"
        _TSTAMP=$(date +%y%m%d-%H%M%S)
        if _cnf_flag_yes /root/.barracuda.cnf _GHOST_CODEBASES_CLEANUP; then
          mkdir -p "${_CLD}${i}${_TSTAMP}"
          ### Moved from inside its real parent, so a name on the way that
          ### the account swapped for a link since the checks moves nothing.
          if _acct_in_real_dir "${_CLEAN_THIS%/*}" \
            mv -f -- "./${_CLEAN_THIS##*/}" "${_CLD}${i}${_TSTAMP}/"; then
            echo "Moved ghost ${_CLEAN_THIS} to ${_CLD}${i}${_TSTAMP}/"
          else
            rmdir "${_CLD}${i}${_TSTAMP}" 2> /dev/null
            echo "Ghost ${_CLEAN_THIS} detected and not moved: not a real directory on its path, or the move failed"
          fi
        else
          echo "Ghost ${_CLEAN_THIS} detected (dry-run; set _GHOST_CODEBASES_CLEANUP=YES in /root/.barracuda.cnf to move)"
        fi
      fi
    done
  done
  rm -f -- "${_aliasText}"
}

_goaccess_vhosts() {
  ### Standalone vhosts under /etc/nginx/sites-enabled have no Octopus account,
  ### so the per-site arm in 20-sites.sh can never reach them. Enumerate every
  ### literal server_name and build one report per name, plus the box-wide ALL
  ### aggregate. Reports land in the xdr9000 archive tree (already pulled by the
  ### operator's fleet tooling), not the tenant-facing adminer path.
  local _vhDom _vhTgt _isWblgx
  local -a _vhDoms=()
  _isWblgx="$(which weblogx)"
  [ -x "${_isWblgx}" ] || return 0
  [ -d "/etc/nginx/sites-enabled" ] || return 0
  ### Multi-line server_name directives are valid nginx config, so collect
  ### tokens from the directive up to its terminating semicolon, drop what
  ### follows the semicolon, and lowercase (nginx normalizes server names, the
  ### $host log field is lowercase, and lowercasing also keeps any name from
  ### matching weblogx's uppercase ALL trigger). The while-read keeps tokens
  ### away from pathname expansion, unlike a for-in over a substitution.
  while IFS= read -r _vhDom; do
    ### Names become filesystem paths and weblogx arguments; accept only sane
    ### hostnames (alnum edges), which also rejects wildcards, "_" catch-alls,
    ### dot-runs and anything option-shaped.
    if [[ ! "${_vhDom}" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] \
      || [[ "${_vhDom}" =~ \.\. ]] \
      || [ "${_vhDom}" = "localhost" ]; then
      continue
    fi
    _vhDoms+=("${_vhDom}")
  done < <(awk '
    /^[[:space:]]*server_name([[:space:]]|$)/ { inns=1; sub(/^[[:space:]]*server_name/, "") }
    inns {
      end = index($0, ";")
      line = (end ? substr($0, 1, end - 1) : $0)
      sub(/#.*/, "", line)
      n = split(line, tok, /[[:space:]]+/)
      for (i = 1; i <= n; i++) if (tok[i] != "") print tok[i]
      if (end) inns = 0
    }' /etc/nginx/sites-enabled/* 2>/dev/null | tr 'A-Z' 'a-z' | sort -u)
  ### No standalone vhosts -- nothing to report on, including no ALL run.
  [ "${#_vhDoms[@]}" -eq 0 ] && return 0
  _vhTgt=/var/log/boa/xdr9000/goaccess
  mkdir -p "${_vhTgt}"
  ### The engine keeps the archive root 0700; assert it in case this created it.
  chmod 700 /var/log/boa/xdr9000 "${_vhTgt}" &> /dev/null
  ### Stage the log corpus ONCE for the whole loop. weblogx's internal prepare
  ### never plants the .global.pid sentinel, so without it every call would
  ### re-prepare the corpus; in the nightly, _prepare_weblogx (owl.sh) has
  ### already staged it and planted the sentinel. Standalone, do the same:
  ### first call prepares, then the sentinel makes the rest reuse the corpus.
  if [ ! -e "/var/www/adminer/access/archive/unzip/.global.pid" ]; then
    if command -v _prepare_weblogx > /dev/null 2>&1; then
      _prepare_weblogx
    else
      ${_isWblgx} --site="${_vhDoms[0]}" --env=vhosts
      wait
      touch /var/www/adminer/access/archive/unzip/.global.pid
    fi
  fi
  ### Build in weblogx's standard working area (it stages its merged-log
  ### scratch beside the report), then publish ONLY the finished HTML into the
  ### archive tree, atomically -- the hourly fleet pull must never catch a
  ### multi-MB scratch corpus or a half-written report.
  for _vhDom in "${_vhDoms[@]}" ALL; do
    ${_isWblgx} --site="${_vhDom}" --env=vhosts
    wait
    if [ -e "/var/www/adminer/access/vhosts/${_vhDom}/index.html" ]; then
      mkdir -p "${_vhTgt}/${_vhDom}"
      cp -af "/var/www/adminer/access/vhosts/${_vhDom}/index.html" \
        "${_vhTgt}/${_vhDom}/.index.html.new"
      mv -f "${_vhTgt}/${_vhDom}/.index.html.new" \
        "${_vhTgt}/${_vhDom}/index.html"
    fi
  done
}

_cleanup_weblogx() {
  _ARCHLOGS=/var/www/adminer/access/archive
  if [ -e "${_ARCHLOGS}/unzip" ]; then
    rm -f ${_ARCHLOGS}/unzip/access*
    rm -f ${_ARCHLOGS}/unzip/.global.pid
  fi
}

_incident_email_report() {
  if [ -e "/root/.barracuda.cnf" ]; then
    _MY_EMAIL=
    # shellcheck disable=SC1091
    source /root/.barracuda.cnf
    export _INCIDENT_REPORT=${_INCIDENT_REPORT//[^A-Z]/}
    : "${_INCIDENT_REPORT:=MINI}"
  fi
  if [ -n "${_MY_EMAIL}" ] && [ "${_INCIDENT_REPORT}" != "OFF" ]; then
    echo "Sending Incident Report Email on $(date)" >> ${_thisLog}
    ###
    ### Send the matching error lines WITH context, not a blind tail: this is
    ### the global (orchestrator) log, and per-account work now lives in its own
    ### acct-*.log, so a tail here would only show late global-post output, never
    ### the incident itself. -F treats the token as a fixed string.
    ###
    {
      echo "Incident '${1}' detected during owl.sh on ${_hName} at $(date)"
      echo
      echo "Matching log lines (with context) from ${_thisLog}:"
      echo
      grep -F -n -a -A3 -B3 -- "${1}" "${_thisLog}" 2>/dev/null | head -n 120
      echo
      echo "Full log: ${_thisLog}"
    } | s-nail -s "Incident Report during owl.sh: ${1} on ${_hName} at $(date)" ${_MY_EMAIL}
  fi
}

_incident_detection() {
  # Array of errors to search for. A full filesystem (space or inodes) comes
  # first: only the first match is mailed, and it explains the rest.
  declare -a _errors=(
    "No space left on device"
    "urn:ietf:params:acme:error:unauthorized"
    "urn:ietf:params:acme:error:badNonce"
    "urn:ietf:params:acme:error:rateLimited"
    "urn:ietf:params:acme:error:dns"
    "urn:acme:error:serverInternal"
    "Remote PerformValidation RPC failed"
    "ModuleNotFoundError"
    "Traceback"
    "Drush command terminated abnormally"
    "ArgumentCountError"
    "acct-unswept: ALERT"
  )

  # Loop through errors and check if any exist in the log file
  for _error in "${_errors[@]}"; do
    if grep -q "${_error}" "${_thisLog}"; then
      _incident_email_report "${_error}"
      break  # Exit the loop after the first detected error
    fi
  done
}

# An account's vhost.d without the ssl_dhparam lines (the form of
# _vhost_tls11_drop_here: only the files that carry one are rewritten).
_vhost_dhparam_drop_here() {
  local _f _rc=""
  local -a _n=() _m=()
  while LC_ALL=C IFS= read -r -d '' _f; do
    case "${_f}" in
      /rc=*) _rc="${_f#/rc=}"; continue ;;
    esac
    _f="${_f#./}"
    case "${_f}" in
      */*|.*) continue ;;
    esac
    _n+=( "${_f}" )
  done < <(find . -mindepth 1 -maxdepth 1 -type f -size -1048576c -print0 2> /dev/null
    printf '/rc=%s\0' "$?")
  # A failed listing is never read as grep's "no match".
  [ "${_rc}" = "0" ] || _rc="list"
  if [ "${_rc}" = "0" ] && [ "${#_n[@]}" -gt 0 ]; then
    _rc=""
    while LC_ALL=C IFS= read -r -d '' _f; do
      case "${_f}" in
        /rc=*) _rc="${_f#/rc=}" ;;
        *) _m+=( "${_f}" ) ;;
      esac
    done < <(LC_ALL=C timeout 60 grep -lZ -E -d skip -D skip \
      -e "${_DHP_LINE_RE}" -- "${_n[@]}" 2> /dev/null
      printf '/rc=%s\0' "$?")
  fi
  case "${_rc}" in
    0|1)
      for _f in "${_m[@]}"; do
        _acct_sed_same_here "${_f}" "/${_DHP_LINE_RE}/d"
      done
      ;;
    *)
      for _f in ./*; do
        _f="${_f#./}"
        _acct_read_plain_here "${_f}" | grep -qE -- "${_DHP_LINE_RE}" || continue
        _acct_sed_same_here "${_f}" "/${_DHP_LINE_RE}/d"
      done
      ;;
  esac
}

# DH parameter files went with the last DHE suite of the TLS 1.2 list. The
# lines go first, from the configs BOA writes; a file goes only when nothing
# names it any more, since nginx refuses a config that names a missing one.
# Kept: a file the loaded config, a config BOA reads or writes, a proxy
# template or a provision copy on the box still names (an account whose
# provision is older writes the line until its octopus pass). The account
# store under /etc/nginx/boa-acct.d is ngxstore's copy of the accounts' own
# files: never edited here, synced after their files lose the line.
_DHP_LINE_RE='^[[:space:]]*ssl_dhparam[[:space:]]'
_dh_files_retire() {
  local _f _vhD _ngxT _base _named
  local _nameRe='[A-Za-z0-9._-]+\.dhp|pure-ftpd-dhparams\.pem'
  local -a _dhp=() _names=()
  [ -d "/etc/ssl/private" ] || return 0
  if [ -d "/data/u" ]; then
    for _vhD in /data/disk/*/config/server_*/nginx/vhost.d; do
      [ -d "${_vhD}" ] || continue
      _acct_in_real_dir "${_vhD}" _vhost_dhparam_drop_here
    done
  fi
  if [ -e "/var/aegir/config" ]; then
    grep -rZlE "${_DHP_LINE_RE}" /var/aegir/config/server_*/nginx.conf \
      /var/aegir/config/server_*/nginx 2> /dev/null \
      | xargs -0 -r sed -i -E "/${_DHP_LINE_RE}/d"
  fi
  if [ -x "/opt/local/bin/ngxstore" ] \
    && grep -qs "^_NGINX_ACCT_STORE=YES" /root/.barracuda.cnf; then
    timeout 300 /opt/local/bin/ngxstore sync --quiet > /dev/null 2>&1
  fi
  for _f in /etc/ssl/private/*.dhp; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] && _dhp+=( "${_f}" )
  done
  _f="/etc/ssl/private/pure-ftpd-dhparams.pem"
  if [ -f "${_f}" ] && [ ! -L "${_f}" ] \
    && ! grep -qaF "pure-ftpd-dhparams" /usr/local/sbin/pure-ftpd 2> /dev/null; then
    _dhp+=( "${_f}" )
  fi
  [ "${#_dhp[@]}" -gt 0 ] || return 0
  ### A config nginx cannot load is no proof that nothing names a file.
  _ngxT=$(mktemp /var/backups/.boa-dhp-retire.XXXXXX 2> /dev/null) || return 0
  if ! timeout 60 nginx -T > "${_ngxT}" 2> /dev/null; then
    rm -f "${_ngxT}"
    return 0
  fi
  _named=$( {
      cat "${_ngxT}"
      grep -rhoasE -e "${_nameRe}" -- /etc/nginx /var/aegir/config \
        /data/disk/*/config/server_*/nginx 2> /dev/null
      grep -rhoasE --include='*.conf' -e "${_nameRe}" -- /var/xdrago/conf 2> /dev/null
      grep -rhoasE --include='*.tpl.php' -e "${_nameRe}" -- \
        /var/aegir/.drush/sys/provision /data/disk/*/.drush/sys/provision 2> /dev/null
    } | grep -oaE -e "${_nameRe}" | sort -u )
  rm -f "${_ngxT}"
  for _f in "${_dhp[@]}"; do
    _base="${_f##*/}"
    printf '%s\n' "${_named}" | grep -qxF -- "${_base}" && continue
    rm -f -- "${_f}" && _names+=( "${_base}" )
  done
  [ "${#_names[@]}" -gt 0 ] && echo "INFO: DH files no config names any more removed: ${_names[*]}"
  return 0
}

### The nightly TLS and HTTP/2 lines of BOA's own HTTPS proxies in pre.d.
### nginx_fleet.sh writes these files too, every minute: one at a time, under
### the lock BOA's nginx config writers share. An edit lost between the last
### two steps would leave a second http2 line, which nginx refuses. A lock
### still busy after a minute does not hold the night, and the daily log says
### so (owl.sh calls this outside its redirect).
_nginx_https_proxies_tls_sync() (
  { exec 9> /run/boa_nginx_config.lock; } 2> /dev/null
  if command -v flock > /dev/null 2>&1 && ! flock -w 60 9 2> /dev/null; then
    echo "NOTE: no lock from BOA's other nginx config writers within a minute; the nightly lines of BOA's HTTPS proxies are written without it" >> "${_thisLog:-/dev/null}"
  fi
  sed -i "s/.*ssl_stapling .*//g" /var/aegir/config/server_*/nginx/pre.d/*ssl_proxy.conf &> /dev/null
  wait
  sed -i "s/.*ssl_stapling_verify .*//g" /var/aegir/config/server_*/nginx/pre.d/*ssl_proxy.conf &> /dev/null
  wait
  sed -i "s/.*resolver .*//g" /var/aegir/config/server_*/nginx/pre.d/*ssl_proxy.conf &> /dev/null
  wait
  sed -i "s/.*resolver_timeout .*//g" /var/aegir/config/server_*/nginx/pre.d/*ssl_proxy.conf &> /dev/null
  wait
  sed -i "s/.*http2.*on;//g" /var/aegir/config/server_*/nginx/pre.d/*ssl_proxy.conf &> /dev/null
  wait
  sed -i "s/ssl_prefer_server_ciphers .*/ssl_prefer_server_ciphers on;\n  http2 on;/g" /var/aegir/config/server_*/nginx/pre.d/*ssl_proxy.conf &> /dev/null
  wait
  sed -i "s/ *$//g; /^$/d" /var/aegir/config/server_*/nginx/pre.d/*ssl_proxy.conf &> /dev/null
  wait
  grep -Zl "TLSv1.1 TLSv1.2 TLSv1.3;" /var/aegir/config/server_*/nginx/pre.d/*.conf 2>/dev/null \
    | xargs -0 -r sed -i "s/TLSv1.1 TLSv1.2 TLSv1.3;/TLSv1.2 TLSv1.3;/g"
)

_fix_nginx_forward_secrecy() {
  _dh_files_retire
  if [ "${_NGINX_FORWARD_SECRECY}" = "YES" ]; then
    if [ -e "/var/aegir/config" ]; then
      _nginx_https_proxies_tls_sync
    fi
    ### sed -i rewrites every file it is handed, match or no match, so running
    ### it blind over the vhost tree refreshed the mtime of every vhost on the
    ### system every night. That destroyed the only freshness signal the ghost
    ### vhost reaper has (see _cleanup_ghost_vhosts), and long after the last
    ### TLSv1.1 line was gone it still rewrote thousands of files for nothing.
    ### Rewrite only the files that actually still carry the old directive.
    ### An account's vhost.d is its own: each is read and rewritten only
    ### inside its real directory, never through a link or a FIFO put there.
    if [ -d "/data/u" ]; then
      local _vhD
      for _vhD in /data/disk/*/config/server_*/nginx/vhost.d; do
        [ -d "${_vhD}" ] || continue
        _acct_in_real_dir "${_vhD}" _vhost_tls11_drop_here
      done
    fi
    if [ -e "/var/aegir/config" ]; then
      grep -Zl "TLSv1.1 TLSv1.2 TLSv1.3;" /var/aegir/config/server_*/nginx.conf 2>/dev/null \
        | xargs -0 -r sed -i "s/TLSv1.1 TLSv1.2 TLSv1.3;/TLSv1.2 TLSv1.3;/g"
      grep -Zl "TLSv1.1 TLSv1.2 TLSv1.3;" /var/aegir/config/server_*/nginx/vhost.d/* 2>/dev/null \
        | xargs -0 -r sed -i "s/TLSv1.1 TLSv1.2 TLSv1.3;/TLSv1.2 TLSv1.3;/g"
    fi
    service nginx reload
  fi
}

# The credential backups (.<name>.pass.{txt,php}-pre-*) in the current
# (pinned) account home: each made 0600 through a handle that never follows
# a link, only while it has a single link (a hard link the account names to
# match is left alone), then only the newest 3 per credential file kept, the
# older ones removed by name here. The globs expand in this directory only.
_pass_backups_heal_here() (
  local _live _old
  local -a _baks
  shopt -s nullglob
  perl -e "${_NIGHT_FCHMOD_PL}" f 0600 \
    ./.*.pass.txt-pre-* ./.*.pass.php-pre-* &> /dev/null
  for _live in ./.*.pass.txt ./.*.pass.php; do
    [ -e "${_live}" ] || continue
    _baks=( "${_live}"-pre-* )
    [ "${#_baks[@]}" -gt 3 ] || continue
    ls -t -- "${_baks[@]}" 2> /dev/null | tail -n +4 \
      | while LC_ALL=C IFS= read -r _old; do
          rm -f -- "${_old}"
        done
  done
)
# The cron and busy markers in the current (pinned) .tmp; the globs expand
# in this directory only.
_run_marks_drop_here() {
  rm -f -- ./.cron.*.pid ./.busy.*.pid
}

# An owner set through the entry's own handle: each name is opened without
# following a link and without blocking on a FIFO, and a directory, or a
# regular file with a single link, is changed through the open handle; a
# hard-linked file, a link, a FIFO or a socket is left alone. Args: uid, gid
# (numbers; -1 keeps that id), the names.
_ACCT_REOWN_PL='use Fcntl; my ($u, $g, @f) = @ARGV; for my $f (@f) { sysopen(my $h, $f, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or next; my @s = stat($h); chown($u, $g, $h) if @s && (-d _ || (-f _ && $s[3] == 1)); close($h); } exit 0'
# The modes and owners of the shared store (the current, pinned directory)
# as the path globs this replaces set them: every directory 0755 and every
# regular file 0644 except what is below a sites/all (pruned), the
# sites/all/{modules,libraries,themes} of */* and 000/core/* 02775,
# everything handed to root:root, then every */*/sites,
# */*/{web,docroot,html}/sites and 000/core/*/sites tree to root and the
# group $1 (a number; when it is not one, no tree is), as the Octopus pass
# hands them (_satellite_shared_fix_here), so the D8+ sites tree under the
# docroot stays the group's, as the plain sites tree does.
# find follows no link, at the top or below, each entry is changed from the
# directory find walked, through its own handle (_NIGHT_FCHMOD_PL,
# _ACCT_REOWN_PL), and dot names at the levels the globs matched are left
# out as the globs left them. The sites/all/{modules,libraries,themes} trees
# are group-writable by every account's identities, so a hard link one of
# them puts there to a file of another account is left alone, never handed
# to root. Exit 0 once the walk has run.
_global_store_fix_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  perl -e "${_NIGHT_FCHMOD_PL}" d 0755 .
  find . -mindepth 1 -path '*/sites/all/*' -prune -o -type d \
    -execdir perl -e "${_NIGHT_FCHMOD_PL}" d 0755 {} +
  find . -mindepth 1 -path '*/sites/all/*' -prune -o -type f \
    -execdir perl -e "${_NIGHT_FCHMOD_PL}" f 0644 {} +
  find . -mindepth 5 -maxdepth 6 -regextype posix-extended \
    \( -regex '\./[^/.][^/]*/[^/.][^/]*/sites/all/(modules|libraries|themes)' \
      -o -regex '\./000/core/[^/.][^/]*/sites/all/(modules|libraries|themes)' \) \
    \( -type d -o -type f \) \
    -execdir perl -e "${_NIGHT_FCHMOD_PL}" d 02775 {} + \
    -execdir perl -e "${_NIGHT_FCHMOD_PL}" f 02775 {} +
  perl -e "${_ACCT_REOWN_PL}" 0 0 .
  find . -mindepth 1 \( -type d -o -type f \) \
    -execdir perl -e "${_ACCT_REOWN_PL}" 0 0 {} +
  [[ "${1}" =~ ^[0-9]+$ ]] || exit 0
  find . -mindepth 1 -regextype posix-extended \
    \( \( -regex '\./[^/.][^/]*/[^/.][^/]*/sites(/.*)?' \
        -o -regex '\./[^/.][^/]*/[^/.][^/]*/(web|docroot|html)/sites(/.*)?' \
        -o -regex '\./000/core/[^/.][^/]*/sites(/.*)?' \) \
      \( -type d -o -type f \) \
      -execdir perl -e "${_ACCT_REOWN_PL}" 0 "${1}" {} + \) \
    -o -regex '\./[^/]+(/[^/]+)?' \
    -o -regex '\./[^/.][^/]*/[^/.][^/]*/(web|docroot|html)' \
    -o -regex '\./000/core/[^/]+' -o -prune
  exit 0
)
# The codebases-cleanup directory (the current, pinned one) pruned. Each
# codebase moved into data/all/<serial>/ goes a week after its move, judged
# by its ctime, which the move sets: mv keeps the mtime of what it moves, so
# an old codebase judged by its mtime went the night it was moved. It is
# never descended, and the serial folders left empty go with it. Anything
# else here (an older layout) goes once it is older than a week, at any
# depth, as before. Every entry is removed from the directory find walked,
# so a directory on the way swapped for a link is never followed.
_global_cld_prune_here() (
  PATH=/usr/local/bin:/usr/bin:/bin
  local _h
  _h="$(/bin/pwd -P)"
  # data/all is entered once by its real path and walked from there, so a
  # name on the way swapped for a link moves nothing outside it.
  if [ -d ./data/all ] && [ ! -L ./data ] && [ ! -L ./data/all ]; then
    (
      cd -P -- ./data/all 2> /dev/null && [ "$(/bin/pwd -P)" = "${_h}/data/all" ] \
        || exit 0
      find . -mindepth 2 -maxdepth 2 -ctime +7 -prune -execdir rm -rf -- {} +
      find . -mindepth 1 -maxdepth 1 -type d -empty -delete
    )
  fi
  find ./* -path ./data -prune -o -mtime +7 -prune -execdir rm -rf -- {} +
)

_global_cleanup() {
  if [ "${_PERMISSIONS_FIX}" = "YES" ] \
    && [ ! -z "${_X_VERSION}" ] \
    && [ -e "/opt/tmp/barracuda-release.txt" ] \
    && [ ! -e "/var/backups/permissions-fix-${_xSrl}-${_X_VERSION}-fixed-dz.info" ]; then
    echo "INFO: Fixing permissions in the /data/all tree..."
    ### /data/conf is root's: every site loads its global includes from it.
    ### chown -R first, which follows no link and takes a file an account
    ### hard-linked there back to root, then the modes through each entry's
    ### own handle, never through a name swapped for a link.
    _acct_in_real_dir /data/conf chown -R root:root . &> /dev/null
    _acct_in_real_dir /data/conf _global_conf_modes_here &> /dev/null
    ### sites/all/{modules,libraries,themes} stay 02775 group 'users', and
    ### every account's identities carry 'users' (primary on an unconverted
    ### instance, supplementary once it has its per-instance group), so this
    ### stays the one box-wide group-writable code path by design. Anything
    ### under them can be renamed between find's
    ### stat and the chmod it execs, and chmod follows a symlink named on its
    ### command line: that race is a root chmod on an arbitrary path. Prune
    ### those leaves; their own modes are asserted right below, where the
    ### parent (sites/all, 0755 root:users) is not tenant-writable. The
    ### owner walks do reach those leaves, so each entry is changed through
    ### its own handle and a hard-linked file never. The whole store is
    ### walked only from inside its real directory, as the store rule
    ### allows (_global_store_pick), and never through a link at a name in
    ### it (_global_store_fix_here); while /data/all is a link the rule
    ### refuses, the fix waits and the stamp below is not written, so the
    ### first night after the store passes runs it.
    local _usersGid _gSt _sRc
    _usersGid=$(getent group users 2> /dev/null | cut -d: -f3)
    _global_store_pick
    _sRc=$?
    if [ "${_sRc}" = "2" ]; then
      echo "ALRT: the /data/all permissions fix waits: $(_global_store_why)"
    elif [ "${_sRc}" = "0" ] \
      && ! _acct_in_real_dir "${_gSt}" _global_store_fix_here "${_usersGid}" &> /dev/null; then
      _sRc=2
    fi
    ### distro/NNN and every platform in it belong to the account, so any of
    ### these three names can be a link. Only a real directory is changed,
    ### as '.' once inside it, so no name on the way is followed through a
    ### link.
    local _pDis
    for _pDis in /data/disk/*/distro/*/*/sites/all/{modules,libraries,themes}; do
      [ -d "${_pDis}" ] || continue
      _acct_in_real_dir "${_pDis}" chmod 02775 . &> /dev/null
    done
    ### Stamp in /var/backups: the gate above reads it there, and /data/all
    ### does not exist on /data/disk/all boxes (the sweep re-ran every night).
    if [ "${_sRc}" != "2" ]; then
      echo fixed > /var/backups/permissions-fix-${_xSrl}-${_X_VERSION}-fixed-dz.info
    fi
  fi
  if [ ! -e "/var/backups/fix-sites-all-permsissions-${_xSrl}.txt" ]; then
    ### distro/NNN belongs to the account (every Ægir task and site-local
    ### Drush run as it), so sites/ and the names below it can be links, and
    ### a plain chmod follows a link named on its command line. Only a real
    ### directory is changed, as '.' once inside it, so no name on the way is
    ### followed through a link. None of these names is legitimately a link.
    local _pSit _pSub
    for _pSit in /data/disk/*/distro/*/*/sites; do
      [ -d "${_pSit}" ] || continue
      _acct_in_real_dir "${_pSit}" chmod 0751 . &> /dev/null || continue
      _acct_in_real_dir "${_pSit}/all" chmod 0755 . &> /dev/null || continue
      for _pSub in modules libraries themes; do
        _acct_in_real_dir "${_pSit}/all/${_pSub}" chmod 02775 . &> /dev/null
      done
    done
    echo FIXED > /var/backups/fix-sites-all-permsissions-${_xSrl}.txt
    echo "Permissions in sites/all tree just fixed"
  fi
  find /var/backups/old-sql* -mtime +1 -exec rm -rf {} \; &> /dev/null
  ### fpmcore holds root's records of what the ltd worker last applied for
  ### each account, rewritten only when they change, and its PHP-FPM and
  ### nginx holds rest on them: kept while the account's user exists, gone
  ### with it (a day's age cleared every hold of a quiet account each night)
  find /var/backups/ltd/*/* -mtime +0 -type f -not -path '/var/backups/ltd/fpmcore/*' \
    -exec rm -f {} \; &> /dev/null
  local _fcF _fcA
  for _fcF in /var/backups/ltd/fpmcore/*; do
    [ -f "${_fcF}" ] && [ ! -L "${_fcF}" ] || continue
    _fcA="${_fcF##*/}"
    _fcA="${_fcA%%.*}"
    [[ "${_fcA}" =~ ^[a-z0-9-]+$ ]] || continue
    id -u -- "${_fcA}" > /dev/null 2>&1 || rm -f -- "${_fcF}"
  done
  find /var/backups/solr/*/* -mtime +0 -type f -exec rm -f {} \; &> /dev/null
  find /var/backups/solr-archive -mindepth 1 -maxdepth 1 -type f -mtime +30 -exec rm -f {} \; &> /dev/null
  ### Old jetty leftovers go after a day; the init scripts autoupboa moves
  ### aside (jetty9.initd, like solr7.initd and solr9.initd beside it) stay:
  ### mv keeps their old mtime, so they went the night they were moved.
  find /var/backups/jetty* -maxdepth 0 ! -name '*.initd' -mtime +0 \
    -exec rm -rf {} \; &> /dev/null
  ### dragon/config is a low-volume, high-value config archive -- never
  ### auto-purged. Every other entry goes once it is a week old, judged by when
  ### it was made there (ctime): the copies keep the mtime of what they copy
  ### (cp -a, mv). Each entry inside t/, x/ and z/ is tested, never those
  ### subtrees themselves, which the daily and per-run copies keep young.
  local _dSub
  find /var/backups/dragon -mindepth 1 -maxdepth 1 ! -name config ! -type d \
    -ctime +7 -delete &> /dev/null
  for _dSub in /var/backups/dragon/*; do
    [ -d "${_dSub}" ] && [ ! -L "${_dSub}" ] || continue
    [ "${_dSub##*/}" = "config" ] && continue
    find "${_dSub}" -mindepth 1 -maxdepth 1 -ctime +7 \
      -exec rm -rf {} + &> /dev/null
  done
  ### Account password backups written by the rotation-on-update path: heal any
  ### copy left world-readable by older code (the account home allows traversal,
  ### so a lax mode is readable by local users by exact path), then keep only
  ### the newest 3 per credential file -- only the newest can hold a
  ### half-failed-rotation recovery value; older ones are dead history that
  ### only assists password guessing.
  ### The account home is 0711 but owned by oN, the identity every Ægir task
  ### and site-local Drush run as, so a backup name there can be a link, and
  ### chmod follows a link. Only real files are healed, from inside the real
  ### account home, through a handle that never follows a link, and pruned
  ### there by name.
  local _pBak _aHome
  for _aHome in /data/disk/*; do
    [ -d "${_aHome}" ] || continue
    _acct_in_real_dir "${_aHome}" _pass_backups_heal_here
  done
  for _pBak in /var/aegir/backups/system/.*.pass.txt-pre-*; do
    [ -f "${_pBak}" ] && [ ! -L "${_pBak}" ] \
      && chmod 0600 "${_pBak}" &> /dev/null
  done
  for _P_LIVE in /var/aegir/backups/system/.*.pass.txt; do
    [ -e "${_P_LIVE}" ] || continue
    ls -t ${_P_LIVE}-pre-* 2>/dev/null | tail -n +4 | xargs -r rm -f
  done
  ### The shared codebases moved out of the store keep their group-writable
  ### sites/all trees, and /data/disk was once open to every account, so
  ### each is pruned only from inside its real directory.
  ### Both places are pruned where both exist: the cleanup moves into
  ### whichever the store's form picks that night.
  if [ "${_hostedSys}" = "YES" ]; then
    local _cldDir
    for _cldDir in /var/backups/codebases-cleanup /data/disk/codebases-cleanup; do
      [ -d "${_cldDir}" ] || continue
      _acct_in_real_dir "${_cldDir}" _global_cld_prune_here &> /dev/null
    done
  fi
  rm -f /tmp/.cron.*.pid
  rm -f /tmp/.busy.*.pid
  ### An account's .tmp is its own: its markers go only from inside the real
  ### directory, never from wherever a link put there points.
  local _aTmp
  for _aTmp in /data/disk/*/.tmp; do
    [ -d "${_aTmp}" ] || continue
    _acct_in_real_dir "${_aTmp}" _run_marks_drop_here
  done

  ###
  ### Delete duplicity ghost pid file if older than 2 days
  ###
  find /run/*_backup.pid /run/*backboa.pid -mtime +1 -exec rm -f {} \; &> /dev/null
}

# Prune the SHARED master /var/aegir backup trees once per run. Hoisted out of the
# per-account _purge_cruft_machine (it touched these shared paths inside per-account
# work) so parallel account workers never race on them; run once by the orchestrator
# after the account loop. Mirrors _purge_cruft_machine's _PURGE_TMP/_PURGE_BACKUPS
# derivation (reads _DEL_OLD_TMP/_DEL_OLD_BACKUPS from .barracuda.cnf + _hostedSys).
_purge_shared_aegir_backups() {
  if [ ! -z "${_DEL_OLD_TMP}" ] && [ "${_DEL_OLD_TMP}" -gt 0 ]; then
    _PURGE_TMP="${_DEL_OLD_TMP}"
  else
    _PURGE_TMP="0"
  fi
  if [ ! -z "${_DEL_OLD_BACKUPS}" ] && [ "${_DEL_OLD_BACKUPS}" -gt 0 ]; then
    _PURGE_BACKUPS="${_DEL_OLD_BACKUPS}"
  else
    _PURGE_BACKUPS="14"
    if [ "${_hostedSys}" = "YES" ]; then
      _PURGE_BACKUPS="7"
    fi
  fi
  find /var/aegir/backups/* -mtime +${_PURGE_BACKUPS} -exec \
    rm -rf {} \; &> /dev/null
  find /var/aegir/clients/*/backups/* -mtime +${_PURGE_BACKUPS} -exec \
    rm -rf {} \; &> /dev/null
  find /var/aegir/backup-exports/* -mtime +${_PURGE_TMP} -type f -exec \
    rm -rf {} \; &> /dev/null
}

# Archive past-month night logs into MM-YYYY subdirectories so /var/log/boa/daily
# does not grow unbounded -- WITHOUT deleting anything, since the logs may be
# needed later for incident analysis. Idempotent: only top-level *.log files
# whose month (by mtime) differs from the current month are moved, so the current
# run's daily-*.log and acct-*.log stay in place and already-archived files inside
# the MM-YYYY subdirs are never re-scanned (-maxdepth 1). Safe to run every night.
_archive_old_daily_logs() {
  _logDir="/var/log/boa/daily"
  [ -d "${_logDir}" ] || return 0
  _curMY=$(date +%m-%Y)
  for _f in `find "${_logDir}" -maxdepth 1 -type f -name '*.log' 2>/dev/null`; do
    _logMY=$(date -r "${_f}" +%m-%Y 2>/dev/null)
    [ -z "${_logMY}" ] && continue
    [ "${_logMY}" = "${_curMY}" ] && continue
    mkdir -p "${_logDir}/${_logMY}"
    mv -f "${_f}" "${_logDir}/${_logMY}/" 2>/dev/null
  done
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

# Hand the migration-source sweep back to the module's own daily hosting queue
# on every hosted instance that carries it. The nightly pass below switches that
# queue off per instance because the paused nightly run is the only executor on
# a BOA box -- so when the nightly executor is itself switched off, the queue has
# to be switched back on, or nothing revokes migration-source grants here again.
# Enabling is all this does: what the queue then runs is the module's own
# documented daily cadence, the one plain Aegir installs use.
_migrate_source_queue_fallback_on() {
  local _armPth _armUsr _armHas
  for _armPth in `find /data/disk/ -maxdepth 1 -mindepth 1 | sort`; do
    # nor a panel an aegir2boa db-import left half made, on a box armed
    # for the web group: nothing runs on it until the import ends
    if [ -e "${_armPth}/config/server_master/nginx/vhost.d" ] \
      && [ ! -e "${_armPth}/log/proxied.pid" ] \
      && [ ! -e "${_armPth}/log/CANCELLED" ] \
      && { [ ! -s /etc/boa/control/instgrp-web-arm.ready.txt ] \
        || ! _a2b_import_unfinished "${_armPth##*/}"; }; then
      _armUsr=$(echo "${_armPth}" | cut -d'/' -f4 | awk '{ print $1}' 2>&1)
      _armHas=$(su -s /bin/bash - "${_armUsr}" -c "drush8 @hostmaster php-eval \"echo (int) module_exists('hosting_migrate_source');\"" 2>/dev/null | tr -dc '0-9')
      if [ "${_armHas}" = "1" ]; then
        echo "migrate-sweep: ${_armUsr} daily fallback queue re-armed"
        su -s /bin/bash - "${_armUsr}" -c "drush8 @hostmaster vset hosting_queue_migrate_source_enabled 1" &> /dev/null
      fi
    fi
  done
}

_migrate_source_sweep_all() {
  # Nightly migration-source sweep for every hosted instance, executed inside
  # a box-wide task-queue pause (/run/boa_queue_stop.pid -- the same marker
  # the backups relocation and updatesymlinks hold, honoured by runner.sh
  # before it dispatches any instance queue) so no verify can revoke the same
  # grant concurrently with a sweep pass. The sweep's own frontend hosting
  # queue stays registered as a daily fallback for plain Aegir; on BOA boxes
  # it is switched off per instance every night below, making this paused run
  # the only scheduled executor here -- so switching this run off switches the
  # fallback back on (_migrate_source_queue_fallback_on), never leaving the box
  # with no executor at all. A leaked marker self-heals: clear.sh removes one
  # whose recorded owner PID is gone.
  local _stop="/run/boa_queue_stop.pid" _madeStop=NO _drain=0
  local _swpPth _swpUsr _swpHas _lockfd _armOwned=NO
  local _armed="/var/log/boa/migrate-sweep-fallback-on.info"
  local _armSeed="/var/log/boa/.migrate-sweep-ownership-seeded.info"
  # One-time transition to the ownership stamp above. The previous serial gave
  # the same file the opposite meaning and REMOVED it on every real pass, so a
  # box that was already sweeping nightly carries none -- and the kill-switch
  # branch below would then leave it with the daily queue off and no executor
  # at all, the one state this function must never produce. Seed the stamp
  # once per box, and only where the nightly logs prove a real pass ran here,
  # so an operator's own panel-off on a box that never swept is untouched.
  # This can only ever ADD the stamp; the seed marker makes it once, so a
  # genuine re-arm's consumption of the stamp is never undone.
  if [ ! -e "${_armSeed}" ]; then
    if [ ! -e "${_armed}" ] \
      && grep -qsE 'migrate-sweep: [^ ]+ pass$' /var/log/boa/daily/*.log \
        /var/log/boa/daily/*/*.log; then
      touch "${_armed}" 2>/dev/null
    fi
    touch "${_armSeed}" 2>/dev/null
  fi
  if [ -e "/data/conf/disable_migrate_sweep_night.cnf" ]; then
    # The night run is off. Undo ONLY a queue-off this runner wrote: the stamp
    # is set by a real pass when it switches the daily queue off, so a box
    # whose queue was never disabled by us -- an operator's own panel setting,
    # a box that never swept -- is left exactly as found, and the re-arm fires
    # once, on the genuine transition (nights ran, then the kill-switch
    # appeared). Consuming the stamp is what makes it once.
    if [ -e "${_armed}" ]; then
      echo "migrate-sweep: nightly run disabled; handing the sweep back to the daily queue"
      _migrate_source_queue_fallback_on
      rm -f "${_armed}" 2>/dev/null
    fi
    return 0
  fi
  if ! command -v _provision_running > /dev/null 2>&1; then
    # Delivery-skew stub, deliberately broad -- over-matching only lengthens
    # the wait, never shortens it.
    _provision_running() { pgrep -f provision > /dev/null 2>&1; }
  fi
  exec {_lockfd}>/run/.boa_migrate_sweep.flock 2>/dev/null || return 0
  if ! flock -n "${_lockfd}"; then
    # Another nightly pass is sweeping right now -- say so, so a night with no
    # sweep output is never silent.
    echo "migrate-sweep: another pass holds the sweep lock; skipping this night"
    exec {_lockfd}>&-
    return 0
  fi
  # Created only when absent, so a pause another operation took meanwhile
  # is never overwritten.
  if ( set -C; echo "$$" > "${_stop}" ) 2> /dev/null; then
    _madeStop=YES
  fi
  if [ "${_madeStop}" != "YES" ]; then
    # Another operation already holds the pause; its window is not ours to
    # piggyback on or to extend.
    echo "migrate-sweep: queue pause held elsewhere; skipping this night"
    flock -u "${_lockfd}"
    exec {_lockfd}>&-
    return 0
  fi
  # A runner.sh pass that cleared the gate before the marker landed can still
  # fork a task within its minute; the grace outlives that window, then the
  # drain waits out anything already running.
  sleep 90
  while _provision_running && [ "${_drain}" -lt 30 ]; do
    sleep 5
    _drain=$((_drain + 1))
  done
  if _provision_running; then
    echo "migrate-sweep: provision task still active after grace and drain; skipping this night"
  else
    for _swpPth in `find /data/disk/ -maxdepth 1 -mindepth 1 | sort`; do
      # nor a panel an aegir2boa db-import left half made, on a box armed
      # for the web group: its sweep runs once the import ends
      if [ -e "${_swpPth}/config/server_master/nginx/vhost.d" ] \
        && [ ! -e "${_swpPth}/log/proxied.pid" ] \
        && [ ! -e "${_swpPth}/log/CANCELLED" ] \
        && { [ ! -s /etc/boa/control/instgrp-web-arm.ready.txt ] \
          || ! _a2b_import_unfinished "${_swpPth##*/}"; }; then
        _swpUsr=$(echo ${_swpPth} | cut -d'/' -f4 | awk '{ print $1}' 2>&1)
        _swpHas=$(su -s /bin/bash - ${_swpUsr} -c "drush8 @hostmaster php-eval \"echo (int) module_exists('hosting_migrate_source');\"" 2>/dev/null | tr -dc '0-9')
        if [ "${_swpHas}" = "1" ]; then
          # This paused nightly run is the executor on BOA boxes; keep the
          # frontend daily queue off so an unpaused pass never runs. The stamp
          # written after this loop records that THIS runner owns the
          # queue-off -- the only state the kill-switch branch above undoes.
          su -s /bin/bash - ${_swpUsr} -c "drush8 @hostmaster vset hosting_queue_migrate_source_enabled 0" &> /dev/null
          _armOwned=YES
          echo "migrate-sweep: ${_swpUsr} pass"
          timeout 300 su -s /bin/bash - ${_swpUsr} -c "drush8 @hostmaster hosting-migrate-source-sweep" 2>&1
        fi
      fi
    done
    [ "${_armOwned}" = "YES" ] && touch "${_armed}" 2>/dev/null
    wait
  fi
  if [ "${_madeStop}" = "YES" ] \
    && [ "$(tr -dc '0-9' 2>/dev/null < "${_stop}")" = "$$" ]; then
    rm -f "${_stop}"
  fi
  flock -u "${_lockfd}"
  exec {_lockfd}>&-
}

# The database broker's nightly check, on a box where an account is switched
# to it or its registry is in use: what a switched account or its panel
# users hold beyond their own databases, a database of one without the
# account's grant, a grant on the registry itself, and reservations nothing
# used (let go). Its ALRT lines name logins and hosts an account chose, so
# they go to /var/log/boa/dbctl-witness.txt (root only, rewritten each
# night), and this night's log gets only the witness's last line (its OK or
# ERR line), how many ALRT lines it said and that path: no such name reaches
# the night's incident scan. Where that file cannot be written the witness
# runs all the same, its lines discarded, and the night's log says so. A box
# with neither runs nothing here, so the broker writes no log line there.
_dbctl_witness() {
  local _f _on=NO _out _rc _l _na _keep=YES
  local _wit="/var/log/boa/dbctl-witness.txt"
  [ -x "/usr/local/bin/boa-dbctl" ] || return 0
  for _f in /data/conf/*_db_broker.txt; do
    [ -e "${_f}" ] || [ -L "${_f}" ] || continue
    _on=YES
    break
  done
  [ -d "/var/lib/mysql/boa_dbreg" ] && _on=YES
  [ "${_on}" = "YES" ] || return 0
  echo "dbctl-witness: start"
  mkdir -p /var/log/boa
  rm -f -- "${_wit}" 2> /dev/null
  ( umask 077; : > "${_wit}" ) 2> /dev/null || _keep=NO
  _out=$(/usr/local/bin/boa-dbctl witness 2>&1 < /dev/null)
  _rc=$?
  [ "${_keep}" = "YES" ] && printf '%s\n' "${_out}" > "${_wit}"
  _na=$(printf '%s\n' "${_out}" | grep -c '^ALRT')
  _l="${_out##*$'\n'}"
  case "${_l}" in
    "OK "*|"ERR "*) ;;
    *) _l="no answer line" ;;
  esac
  printf 'dbctl-witness: %s\n' "$(printf '%s' "${_l}" | LC_ALL=C tr -cd ' -~' | cut -c1-300)"
  if [ "${_keep}" = "YES" ]; then
    echo "dbctl-witness: done rc=${_rc}, alerts=${_na}, the whole witness in ${_wit}"
  else
    echo "dbctl-witness: done rc=${_rc}, alerts=${_na}, ${_wit} not writable, the witness not kept"
  fi
}

# The value the last assignment of setting $2 in cnf $1 gives it, read as
# bash reads the file: export is tolerated, a quoted value ends at its
# closing quote, any other at the first blank or semicolon. Nothing when the
# file assigns it nowhere or cannot be read. The passes read the box's line
# with this same text.
# A NUL byte in the file (a crash can zero-fill its tail) hides no line:
# grep reads it as text.
_dbctl_cnf_last() {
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

# The database broker's daily report, on a box armed for it: the last
# _DB_BROKER_ARM line of /root/.barracuda.cnf says YES (anything else, no
# line included, runs nothing here). One line per account, switched or why
# not, and what stops the box, into /var/log/boa/dbctl-report.txt (root
# only, rewritten each night, with whatever else the broker said); into
# this night's log only the report's last line, its counts and words, and
# that path: a login or a host an account chose never reaches the night's
# incident scan. The file is tested before the broker is asked: where it
# cannot be written (a full disk, a directory at its path) the report runs
# all the same, whatever the broker says beside it discarded, the night's
# log says so, and the mail below goes as it would. While the box could
# switch an account and has not, or something stops a box that has an
# account switched or one it could switch, the lines that say so
# (not-switched, box) and the report's counts go to the box operator once
# a day, as the web group's notices do. An account its own cnf keeps out
# and one the broker does not serve are neither counted as unswitched nor
# mailed, and a box with nothing else has no stop worth a mail: nothing the
# box or its operator does there changes them. Never from a replication
# standby or a box being prepared as one, where no pass switches an
# account, nor from a box the report skips (ProxySQL, a cluster), nor while
# the release switches none: the report's last line says released=no, or,
# from a broker without that field, an account's own line not-released.
# The counts are read from a broker that does not tell the two classes
# apart yet as well: the two files arrive on their own.
_dbctl_report() {
  local _out _err="" _rc _l _last="" _sw _un _st _nr=NO _body="" _keep=YES
  local _rep="/var/log/boa/dbctl-report.txt"
  [[ -x "/usr/local/bin/boa-dbctl" ]] || return 0
  [[ "$(_dbctl_cnf_last "/root/.barracuda.cnf" _DB_BROKER_ARM)" == "YES" ]] || return 0
  if [[ -e "/root/.standby.cnf" || -e "/root/.standby.prep.cnf" ]]; then
    return 0
  fi
  echo "dbctl-report: start"
  mkdir -p /var/log/boa
  rm -f -- "${_rep}" 2> /dev/null
  ( umask 077; : > "${_rep}" ) 2> /dev/null || _keep=NO
  if [[ "${_keep}" == "YES" ]]; then
    _out=$(umask 077; /usr/local/bin/boa-dbctl report 2> "${_rep}" < /dev/null)
    _rc=$?
    _err=$(cat -- "${_rep}" 2> /dev/null)
    { [[ -z "${_out}" ]] || printf '%s\n' "${_out}"
      [[ -z "${_err}" ]] || printf '%s\n' "${_err}"; } > "${_rep}"
  else
    # no file to keep what the broker says beside the report: it stays in
    # the answer, so a report that fails still gives the night's log its
    # ERR line; the mail reads only the report's own lines from it
    _out=$(/usr/local/bin/boa-dbctl report 2>&1 < /dev/null)
    _rc=$?
    _err="${_out}"
  fi
  # the last line: the counts, or the ERR line of a report that failed
  if [[ "${_rc}" == "0" ]]; then
    _l="${_out##*$'\n'}"
  else
    _l="${_err##*$'\n'}"
  fi
  printf 'dbctl-report: %s\n' "$(printf '%s' "${_l}" | LC_ALL=C tr -cd ' -~' | cut -c1-300)"
  if [[ "${_keep}" == "YES" ]]; then
    echo "dbctl-report: done rc=${_rc}, the whole report in ${_rep}"
  else
    echo "dbctl-report: done rc=${_rc}, ${_rep} not writable, the report not kept"
  fi
  [[ "${_rc}" == "0" ]] || return 0
  while IFS= read -r _l; do
    _last="${_l}"
    # a broker without the release field says it on an account's own line,
    # right after control-file-invalid where that is there
    if [[ "${_l}" =~ ^[a-z][a-z0-9_]*\ not-switched\ (control-file-invalid,\ )?not-released(,|$) ]]; then
      _nr=YES
    fi
    # what an operator can act on: an account the box could switch and has
    # not, and what stops the box
    [[ "${_l}" =~ ^[a-z][a-z0-9_]*\ not-switched\  || "${_l}" == "box "* ]] || continue
    _body="${_body}${_l}"$'\n'" "
  done <<< "${_out}"
  [[ "${_last}" =~ ^OK\ report\ accounts=[0-9]+\ switched=([0-9]+)\ unswitched=([0-9]+)\ (kept-out=[0-9]+\ not-served=[0-9]+\ )?stops=([0-9]+)\  ]] \
    || return 0
  _sw="${BASH_REMATCH[1]}"
  _un="${BASH_REMATCH[2]}"
  _st="${BASH_REMATCH[4]}"
  case "${_last} " in
    *" released=no "*) return 0 ;;
    *" released=yes "*) ;;
    *) [[ "${_nr}" == "NO" ]] || return 0 ;;
  esac
  [[ "${_un}" -gt 0 || ( "${_st}" -gt 0 && "$(( _sw + _un ))" -gt 0 ) ]] || return 0
  _body="${_body}${_last}"
  declare -F _night_notice > /dev/null 2>&1 || return 0
  ( unset _MY_OCTO_EMAIL
    _night_notice "dbctl-report" \
      "BOA nightly on $(hostname -f): database broker report" "${_body}" )
  return 0
}

# The numbers BOA freed for account identities wait in
# /data/conf/acct-uids/.unswept (the ltd worker, the Octopus upgrade and boa
# cleanup purge write them before deluser) until this sweep has handed over
# what each still owns on the server's own filesystems: every mount of a
# disk filesystem and every tmpfs, each walked on its own. First the home
# (/data/disk/<oN>) and files store of the account that recorded a number as
# one of its removed identities (<oN>.gone) give what it owns there to that
# account, modes kept; then everywhere else an entry goes to that account,
# or to nobody when no account recorded the number (a gone account's),
# closed to group and other writers and without set-ID bits: another
# account's login could otherwise still write it, or move it into a control
# folder. Every check of a control folder trusts root, none trusts nobody. A
# number a user has, or a process or thread runs as (real, effective, saved
# or file system uid), waits for a later night, and the program checks
# again that it still names nobody. A number an account's identity has
# again (the account took its own back) leaves the list first, and one any
# other user has is said, in an ALERT the first night (_acct_unswept_held).
# Directories and regular files are handed over through a handle opened
# without following a link, any other entry (a link, a FIFO, a socket)
# through a path-only one, each only while
# the handle shows what lstat saw. A number leaves the list only when every
# place was walked whole within two hours, nothing it owned was found gone
# or left unchanged, no process runs as it, and it was not freed again
# meanwhile; a number whose own entries could not all be handed over (one
# gone since find listed it, one left unchanged) stays for another night,
# and the others go. Leaving the list gives it to no other account: a live
# account's freed numbers stay its own (<oN>.gone), and a gone account's
# (.purged) are given again only when no other number is free
# (_acct_pick_uid in the ltd worker), since no walk of folders other users
# can rename into proves a number owns nothing. With fewer than 50 numbers
# left that no one holds, the run says so in an ALERT.
_NIGHT_UNSWEPT_PL='use Fcntl; use POSIX ();
my %m;
for (split(/,/, $ENV{_UNSWEPT_MAP} // "")) {
  my ($u, $t, $g, $c) = split(/:/);
  next unless defined($c) && $u =~ /^[1-9][0-9]*$/ && $t =~ /^[0-9]+$/ && $g =~ /^-?[0-9]+$/;
  $m{$u} = [$t, $g, $c];
}
my $w = shift(@ARGV) // "";
$w = 0 unless $w =~ /^[1-9][0-9]*$/;
exit 0 unless %m;
my $p = (POSIX::uname())[4] =~ /^(x86_64|aarch64)$/ ? 010000000 : 0;
my (%gone, %f, $n);
$n = 0;
sub gone {
  my $u = shift;
  unless (exists $gone{$u}) {
    local $! = 0;
    $gone{$u} = defined(getpwuid($u)) ? 0 : ($! == 0 || $!{ENOENT} || $!{ESRCH} || $!{EBADF} || $!{EPERM}) ? 1 : 0;
  }
  return $gone{$u};
}
for my $e (@ARGV) {
  # find listed it as one of these numbers: gone since, it was moved or removed
  my @l = lstat($e);
  unless (@l) {
    $f{$w}++;
    next;
  }
  # another owner since find listed it for this number: swapped, or a
  # second name of an inode handed over already
  if ($w && $l[4] != $w) {
    $f{$w}++;
    next;
  }
  my $r = $m{$l[4]} or next;
  next unless gone($l[4]);
  my ($t, $g, $c) = @$r;
  my ($h, $x);
  if (-d _ || -f _) {
    unless (sysopen($h, $e, O_RDONLY|O_NOFOLLOW|O_NONBLOCK)) {
      $f{$l[4]}++;
      next;
    }
    $x = $h;
  } elsif ($p) {
    unless (sysopen($h, $e, $p|O_NOFOLLOW)) {
      $f{$l[4]}++;
      next;
    }
    $x = "/proc/self/fd/" . fileno($h);
  } else {
    $f{$l[4]}++;
    next;
  }
  my @s = stat($h);
  if (@s && $s[0] == $l[0] && $s[1] == $l[1] && $s[4] == $l[4] && chown($t, $g, $x)) {
    $n++;
    if ($c) {
      my @a = stat($h);
      $f{$l[4]}++ unless @a && (($a[2] & 0170000) == 0120000 || chmod($a[2] & 01755, $x));
    }
  } else {
    $f{$l[4]}++;
  }
  close($h);
}
print "$n\n" if $n;
print "F$_\n" for sort keys %f;
exit 0;'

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
# The account $1's own places: its home and its files store on attached
# storage (_ltd_account_trees, the ltd worker's text).
_acct_unswept_own_trees() {
  local _p
  [ -d "/data/disk/${1}" ] && [ ! -L "/data/disk/${1}" ] && echo "/data/disk/${1}"
  while IFS= read -r _p; do
    case "${_p}" in
      /data/disk/*) ;;
      *) echo "${_p}" ;;
    esac
  done < <(_ltd_account_trees "${1}")
  return 0
}
# Run "$@" inside the real directory $1, its last name checked against its
# resolved parent: a link put at that name is never followed.
_acct_unswept_in() {
  local _d="${1}" _up
  shift
  _up="${_d%/*}"
  _up=$(cd -P -- "${_up:-/}" 2> /dev/null && /bin/pwd -P) || return 1
  ( cd -P -- "${_d}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_up%/}/${_d##*/}" ] && "$@" )
}
# Every mount point of a disk filesystem, and of a tmpfs.
_acct_unswept_places() {
  local _dv _mp _fs _r
  while read -r _dv _mp _fs _r; do
    case "${_fs}" in
      ext2|ext3|ext4|xfs|btrfs|zfs|f2fs|jfs|reiserfs|tmpfs) ;;
      *) continue ;;
    esac
    case "${_mp}" in
      /*) ;;
      *) continue ;;
    esac
    # /proc/mounts writes a blank as \040
    _mp="${_mp//\\040/ }"
    [ -d "${_mp}" ] && [ ! -L "${_mp}" ] && echo "${_mp}"
  done < /proc/mounts | sort -u
  return 0
}
# How many system uids (100 to 999) no user, record or list holds.
_acct_unswept_free() {
  local _u _t _f _n=0 _d=/data/conf/acct-uids
  local -A _x=()
  while IFS=: read -r _ _ _u _; do
    [[ "${_u}" =~ ^[0-9]+$ ]] && _x[${_u}]=1
  done < <(getent passwd 2> /dev/null)
  for _f in "${_d}"/*.gone "${_d}/.unswept" "${_d}/.purged"; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    while read -r _u _t; do
      [[ "${_u}" =~ ^[0-9]+$ ]] && _x[${_u}]=1
    done < "${_f}"
  done
  for (( _u = 100; _u <= 999; _u++ )); do
    [ -n "${_x[${_u}]:-}" ] || _n=$(( _n + 1 ))
  done
  echo "${_n}"
}
# Every number a process or thread runs as.
_acct_unswept_busy() {
  ps -eL -o ruid= -o euid= -o suid= -o fsuid= 2> /dev/null | tr -s ' \t' '\n' | grep -E '^[0-9]+$' | sort -un
}
# The place $2 walked for the map $1 (_NIGHT_UNSWEPT_PL), within what is
# left of the run's time, the count handed over added to _all and each
# number with an entry it could not hand over (gone since find listed it,
# left unchanged) named in _failed. Status 1 when it could not be entered,
# the time ran out, or find met anything but entries removed while it
# walked. The nightly's own marker is kept fresh: clear.sh drops one three
# hours old.
_acct_unswept_walk() {
  local _m="${1}" _p="${2}" _left _out _rc _e _x _u _bad=0
  local -a _x2=()
  _left=$(( _UNSWEPT_END - $(date +%s) ))
  [ "${_left}" -gt 0 ] || return 1
  touch -c /run/daily-fix.pid 2> /dev/null
  # each number its own branch: an entry gone since find listed it is
  # counted for that number; the program and the map go once, in the
  # environment, so the command line grows by a few words a number
  for _u in ${_swl}; do
    _x2+=( -o \( -uid "${_u}" -execdir perl -e 'eval($ENV{_UNSWEPT_PL}); die($@) if $@;' "${_u}" {} + \) )
  done
  _e=$(mktemp /var/tmp/.acct-unswept.XXXXXX) || return 1
  _out=$(_acct_unswept_in "${_p}" timeout "${_left}" env PATH=/usr/local/bin:/usr/bin:/bin LC_ALL=C \
    _UNSWEPT_PL="${_NIGHT_UNSWEPT_PL}" _UNSWEPT_MAP="${_m}" \
    find -P . -xdev \( -false "${_x2[@]}" \) 2> "${_e}")
  _rc=$?
  if [ "${_rc}" -ne 0 ]; then
    # entries removed while find walked are no failure; anything else is
    if [ "${_rc}" -ne 1 ] || [ ! -s "${_e}" ] \
      || grep -qvE "^find: '\./.*': No such file or directory$" "${_e}"; then
      _bad=1
    fi
  fi
  rm -f -- "${_e}"
  for _x in ${_out}; do
    if [[ "${_x}" =~ ^[0-9]+$ ]]; then
      _all=$(( _all + _x ))
    elif [[ "${_x}" =~ ^F[1-9][0-9]*$ ]]; then
      _failed[${_x#F}]=1
    elif [[ "${_x}" =~ ^F ]]; then
      _bad=1
    fi
  done
  if [ "${_bad}" -ne 0 ]; then
    echo "acct-unswept: ${_p} not walked whole (status ${_rc})"
    return 1
  fi
  return 0
}
# Who has the listed number $1 again. Status 0 and "<name> <oN>" when an
# identity of account oN has it (oN, or a name _acct_walk_uids counts as
# oN's, oN's home in /data/disk) and no record names it: the account took
# its own number back (_acct_pick_uid gives a listed number to no other
# account), and what the removed identity left is the account's own again.
# Status 1 and "<name>" when any other user has it (a package's system
# user, made by its own install script): what is left is that user's, and
# the number stays listed so that it is swept before an account takes it,
# once that user is gone. Status 2, and nothing, while a record still
# names it (the writers record a number before deluser frees it), when no
# user has it, or when passwd or a record cannot be read.
_acct_unswept_holder() {
  local _u="${1}" _d=/data/conf/acct-uids _e _n _a _f _c _x _t
  _e=$(getent passwd "${_u}" 2> /dev/null) || return 2
  _n="${_e%%:*}"
  [ -n "${_n}" ] || return 2
  for _f in "${_d}"/*.gone "${_d}/.purged"; do
    [ -e "${_f}" ] || continue
    _c=$(cat -- "${_f}") || return 2
    while read -r _x _t; do
      [ "${_x}" = "${_u}" ] && return 2
    done <<< "${_c}"
  done
  _a="${_n%%.*}"
  if [[ "${_a}" =~ ^[a-z0-9-]+$ ]] \
    && [[ "${_n}" =~ ^${_a}(\.[a-z0-9]+(-dev)?|\.[0-9]+\.web)?$ ]]; then
    _e=$(getent passwd "${_a}" 2> /dev/null) || _e=""
    _e="${_e#*:*:*:*:*:}"
    if [ "${_e%%:*}" = "/data/disk/${_a}" ]; then
      echo "${_n} ${_a}"
      return 0
    fi
  fi
  echo "${_n}"
  return 1
}
# Before the walk, under the list's lock: a listed number an account's own
# identity has again leaves the list; one another user has stays, said in
# an ALERT the first night (its number then kept in .unswept.held) and on a
# plain line on the nights after. A number freed again meanwhile is in its
# record first, so it stays.
_acct_unswept_held() {
  local IFS=$' \t\n'
  local _d=/data/conf/acct-uids _j _v _s _b _k _m _u _h
  _j="${_d}/.unswept"
  [ -f "${_j}" ] && [ ! -L "${_j}" ] || return 0
  ( flock -w 60 9 || exit 1
    _v=$(cat -- "${_j}") || exit 1
    _s=$(cat -- "${_d}/.unswept.held" 2> /dev/null)
    _b=""
    _k=""
    _m=""
    while IFS= read -r _u; do
      [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
      _h=$(_acct_unswept_holder "${_u}")
      case "$?" in
        0)
          _b="${_b}${_u}"$'\n'
          _m="${_m}acct-unswept: number ${_u} leaves the list: ${_h% *}, an identity of ${_h##* }, has it again"$'\n'
          ;;
        1)
          _k="${_k}${_u}"$'\n'
          if grep -qx -- "${_u}" <<< "${_s}"; then
            _m="${_m}acct-unswept: number ${_u} waits on the list: ${_h} has it, no account's identity"$'\n'
          else
            _m="${_m}acct-unswept: ALERT number ${_u} waits on the list: ${_h} has it, no account's identity, and holds what the freed identity left"$'\n'
          fi
          ;;
      esac
    done <<< "${_v}"
    if [ -n "${_b}" ]; then
      _acct_gone_write "${_j}" "$(printf '%s\n' "${_v}" | grep -vxF -f <(printf '%s' "${_b}"))" || exit 1
    fi
    if [ "${_k%$'\n'}" != "${_s}" ]; then
      _acct_gone_write "${_d}/.unswept.held" "${_k%$'\n'}"
    fi
    printf '%s' "${_m}"
    exit 0
  ) 9> "${_d}/.unswept.lock" \
    || echo "acct-unswept: ALERT the list could not be read or written, numbers users have again kept listed"
  return 0
}
_acct_unswept_sweep() {
  local IFS=$' \t\n'
  local _d=/data/conf/acct-uids _j _v _u _f _a _t _nb _ng _p _rel _rc _b
  local _mapc="" _sw="" _swl="" _bad="" _all=0 _UNSWEPT_END _fr
  local -A _busy=() _own=() _failed=()
  _j="${_d}/.unswept"
  [ -d "${_d}" ] && [ ! -L "${_d}" ] || return 0
  _fr=$(_acct_unswept_free)
  if [[ "${_fr}" =~ ^[0-9]+$ ]] && [ "${_fr}" -lt 50 ]; then
    echo "acct-unswept: ALERT only ${_fr} system uids are free of every user, record and list"
  fi
  if [ -L "${_j}" ] || { [ -e "${_j}" ] && [ ! -f "${_j}" ]; }; then
    echo "acct-unswept: ALERT ${_j} is not a plain file, nothing swept"
    return 0
  fi
  # a number freed again from here on stays listed (_acct_unswept_add)
  if ! ( flock -w 60 9 || exit 1; rm -f -- "${_d}/.unswept.again" ) 9> "${_d}/.unswept.lock"; then
    echo "acct-unswept: the list is locked, nothing swept"
    return 0
  fi
  _acct_unswept_held
  if [ -f "${_j}" ]; then
    _v=$(cat -- "${_j}") || return 0
  else
    _v=$(_acct_unswept_seed)
  fi
  _nb=$(id -u nobody 2> /dev/null)
  _ng=$(getent group nogroup 2> /dev/null | cut -d: -f3)
  if ! [[ "${_nb}" =~ ^[1-9][0-9]*$ && "${_ng}" =~ ^[1-9][0-9]*$ ]]; then
    echo "acct-unswept: ALERT no nobody user or nogroup group, nothing swept"
    return 0
  fi
  for _u in $(_acct_unswept_busy); do
    _busy[${_u}]=1
  done
  if [ -z "${_busy[0]:-}" ]; then
    echo "acct-unswept: ALERT no process list read, nothing swept"
    return 0
  fi
  while IFS= read -r _u; do
    [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
    getent passwd "${_u}" > /dev/null 2>&1 && continue
    [ -n "${_busy[${_u}]:-}" ] && continue
    _a=""
    _t=""
    for _f in "${_d}"/*.gone; do
      [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
      grep -qx -- "${_u}" "${_f}" || continue
      _a="${_f##*/}"
      _a="${_a%.gone}"
      break
    done
    [[ "${_a}" =~ ^[a-z0-9-]+$ ]] && _t=$(id -u -- "${_a}" 2> /dev/null)
    if [[ "${_t}" =~ ^[1-9][0-9]*$ ]]; then
      _mapc="${_mapc:+${_mapc},}${_u}:${_t}:-1:1"
      _own[${_a}]="${_own[${_a}]:+${_own[${_a}]},}${_u}:${_t}:-1:0"
    else
      _mapc="${_mapc:+${_mapc},}${_u}:${_nb}:${_ng}:1"
    fi
    _sw="${_sw} ${_u}"
    _swl="${_swl}${_u}"$'\n'
  done <<< "${_v}"
  [ -n "${_swl}" ] || return 0
  _UNSWEPT_END=$(( $(date +%s) + 7200 ))
  echo "acct-unswept: start, numbers${_sw}"
  for _a in "${!_own[@]}"; do
    while IFS= read -r _p; do
      _acct_unswept_walk "${_own[${_a}]}" "${_p}" || _bad="${_bad} ${_p}"
    done < <(_acct_unswept_own_trees "${_a}")
  done
  while IFS= read -r _p; do
    _acct_unswept_walk "${_mapc}" "${_p}" || _bad="${_bad} ${_p}"
  done < <(_acct_unswept_places)
  if [ -n "${_bad}" ]; then
    echo "acct-unswept: ALERT ${_all} entries handed over, not walked whole:${_bad}; numbers${_sw} kept listed"
    return 0
  fi
  for _u in "${!_failed[@]}"; do
    echo "acct-unswept: number ${_u} kept for another night: an entry of it was gone or could not be handed over"
  done
  # off the list, under its lock: each number swept whole that still names
  # nobody, no process or thread runs as, and was not freed again meanwhile
  _b=$(_acct_unswept_busy)
  _rel=$( ( flock -w 60 9 || exit 1
    if [ -f "${_j}" ] && [ ! -L "${_j}" ]; then
      _v=$(cat -- "${_j}") || exit 1
    else
      _v=$(_acct_unswept_seed)
    fi
    _p=$(cat -- "${_d}/.unswept.again" 2> /dev/null)
    _f=""
    while IFS= read -r _u; do
      [ -n "${_u}" ] || continue
      [ -n "${_failed[${_u}]:-}" ] && continue
      getent passwd "${_u}" > /dev/null 2>&1 && continue
      grep -qx -- "${_u}" <<< "${_b}" && continue
      grep -qx -- "${_u}" <<< "${_p}" && continue
      _f="${_f}${_u}"$'\n'
    done <<< "${_swl}"
    _acct_gone_write "${_j}" "$(printf '%s\n' "${_v}" | grep -vxF -f <(printf '%s' "${_f}"))" || exit 1
    printf '%s' "${_f}" ) 9> "${_d}/.unswept.lock" )
  _rc=$?
  if [ "${_rc}" -ne 0 ]; then
    echo "acct-unswept: ALERT ${_all} entries handed over, the list not written; numbers${_sw} kept"
    return 0
  fi
  _rel="${_rel//$'\n'/ }"
  echo "acct-unswept: done, ${_all} entries handed over, numbers swept: ${_rel% }"
  return 0
}

# Databases two accounts of this server name. An account copied or moved back
# to a server can name the database of another account there, with the
# original's login, which opens it for both; a task reads its own account
# only, so a Delete or a Migrate of the site in either account dropped the
# other's live data. The names are read as xoct reads them (_xoct_dbs_named:
# the sites, control panels and set-aside aliases of the master and of every
# account, a relaying or a disabled one like any other), by the functions
# below, xoct's own text under their own names; the alias walker adds the
# server of each name.
_sdb_real_want() {
  local _d="${1}" _a="" _p
  case "${_d}" in
    /home/?*) _a=/home ;;
    /data/disk/?*) _a=/data/disk ;;
    /opt/user/?*) _a=/opt/user ;;
  esac
  if [ -n "${_a}" ]; then
    printf '%s' "$(cd -P -- "${_a}" 2> /dev/null && /bin/pwd -P)${_d#"${_a}"}"
  else
    # the parent of a top-level directory (/root) is /, never an empty name
    _p="$(cd -P -- "${_d%/*}/" 2> /dev/null && /bin/pwd -P)"
    printf '%s/%s' "${_p%/}" "${_d##*/}"
  fi
}
_sdb_in_real_dir() {
  local _d="${1}" _want
  shift
  _want="$(_sdb_real_want "${_d}")"
  ( cd -P -- "${_d}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_want}" ] && "$@" )
}
_sdb_read_here() {
  timeout 10 dd if="./${1}" iflag=nofollow,nonblock,fullblock \
    bs=1048576 count=1 status=none 2> /dev/null
}
_sdb_read_in() {
  _sdb_in_real_dir "${1}" _sdb_read_here "${2}"
}
_sdb_site_paths_here() {
  local _f _t _re="(^|"$'\n'")[[:space:]]*'site_path'[[:space:]]*=>[[:space:]]*'([^']+)'"
  for _f in ./hostmaster.alias.drushrc.php ./hm.alias.drushrc.php ./*.alias.drushrc.php; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    _t=$(_sdb_read_here "${_f#./}")
    [[ "${_t}" =~ ${_re} ]] && printf '%s\t%s\n' "${_f#./}" "${BASH_REMATCH[2]}"
  done
  return 0
}
_sdb_vhost_dbs_here() {
  _sdb_read_here "${1}" \
    | sed -n -e 's/^[[:space:]]*set[[:space:]]*\$boa_db_name[[:space:]]*"\([A-Za-z0-9_][A-Za-z0-9_]*\)";.*/\1/p' \
      -e 's/^[[:space:]]*fastcgi_param[[:space:]]*db_name[[:space:]][[:space:]]*\([A-Za-z0-9_][A-Za-z0-9_]*\);.*/\1/p' \
      -e 's/^[[:space:]]*fastcgi_param[[:space:]]*GRAV_CONFIG__plugins__kahunacart__database__mysql__dbname[[:space:]][[:space:]]*\([A-Za-z0-9_][A-Za-z0-9_]*\);.*/\1/p' \
    | grep -vx none \
    | sort -u
}
_sdb_site_dir_holds() {
  local _f
  _f=$(_sdb_in_real_dir "${1}" find . -mindepth 1 ! -type d -print -quit 2> /dev/null) \
    || return 0
  [ -n "${_f}" ]
}
# The host a site's vhost gives its database, when its drushrc.php names
# none.
_sdb_vhost_host_here() {
  _sdb_read_here "${1}" \
    | sed -n -e 's/^[[:space:]]*set[[:space:]]*\$boa_db_host[[:space:]]*"\([^"]*\)";.*/\1/p' \
      -e 's/^[[:space:]]*fastcgi_param[[:space:]]*db_host[[:space:]][[:space:]]*\([^;[:space:]]*\);.*/\1/p' \
    | grep -v -e '^\$' -e '^$' | head -n 1
}

# The server of a database as one word: "local" for this server's own
# (localhost, 127.0.0.1, ::1, or no host read), else the host in lower case,
# without a port.
_sdb_host_class() {
  local _h="${1,,}"
  _h="${_h//%3a/:}"
  [[ "${_h}" =~ ^([^:]+):[0-9]+$ ]] && _h="${BASH_REMATCH[1]}"
  case "${_h}" in
    ""|localhost|localhost.localdomain|127.0.0.1|::1) echo local ;;
    *) printf '%s\n' "${_h//[^a-z0-9._:-]/_}" ;;
  esac
}

# xoct's _xoct_dbs_in, with the server of each name as a fifth word: a name
# each account keeps on a server of its own is no database they share.
_sdb_dbs_in() {   # 1 home 2 the account it is listed under
  local _q _f _sp _t _k _n _d _read _rc _hst _seen=$'\n'
  for _q in .drush undo; do
    [ -d "${1}/${_q}" ] || continue
    if ! _sdb_in_real_dir "${1}/${_q}" true; then
      echo "? ${2} ${_q} unread"
      continue
    fi
    while IFS=$'\t' read -r _f _sp; do
      _sp="${_sp%/}"
      [ -e "${_sp}" ] && [[ "${_seen}" != *$'\n'"${_sp}"$'\n'* ]] || continue
      _seen="${_seen}${_sp}"$'\n'
      _k=site
      [ "${_q}" = "undo" ] && _k=undo
      case "${_f}" in
        hostmaster.alias.drushrc.php|hm.alias.drushrc.php) _k=panel ;;
      esac
      _n="${_sp##*/}"
      _n="${_n//[^A-Za-z0-9._-]/_}"
      _read=NO
      _t=""
      _hst=""
      case "${_sp}/" in
        */../*) ;;
        "${1}"/?*)
          _rc=$(set -o pipefail
            _sdb_read_in "${_sp}" drushrc.php | tr -d '\000') \
            && _read=YES
          _t=$(printf '%s\n' "${_rc}" \
            | sed -n "s/^[[:space:]]*\$options\['db_name'\][[:space:]]*=[[:space:]]*'\([A-Za-z0-9_]*\)'.*/\1/p")
          _hst=$(printf '%s\n' "${_rc}" \
            | sed -n "s/^[[:space:]]*\$options\['db_host'\][[:space:]]*=[[:space:]]*'\([^']*\)'.*/\1/p" \
            | head -n 1)
          ;;
      esac
      if [ -z "${_t}" ]; then
        _sdb_site_dir_holds "${_sp}" || continue
        _t=$(_sdb_in_real_dir "${1}/config/server_master/nginx/vhost.d" _sdb_vhost_dbs_here "${_n}")
        _hst=$(_sdb_in_real_dir "${1}/config/server_master/nginx/vhost.d" _sdb_vhost_host_here "${_n}")
        [ -z "${_t}" ] && [ "${_read}" = "NO" ] && echo "? ${2} ${_n} unread"
      fi
      _hst="$(_sdb_host_class "${_hst}")"
      for _d in ${_t}; do
        echo "${_d} ${2} ${_n} ${_k} ${_hst}"
      done
    done < <(_sdb_in_real_dir "${1}/${_q}" _sdb_site_paths_here)
  done
  return 0
}

# The sites of the account $3 that name the database $2 of the server $4, in
# the lines $1 of _sdb_dbs_in, on one line.
_sdb_sites() {
  printf '%s\n' "${1}" \
    | awk -v d="${2}" -v a="${3}" -v s="${4}" 'NF == 5 && $1 == d && $2 == a && $5 == s { print $3 }' \
    | LC_ALL=C sort -u | paste -sd ' ' - | sed 's/ /, /g'
}

# Each account that names such a database gets the list of its own that
# another account names, /data/conf/<user>_shared_dbs.txt, one name a line,
# never naming the other account: root's and 0644, as the Octopus upgrade
# and the permissions pass leave every file there, so the account can read it
# and can neither change nor remove it. Provision's tasks read it
# (provision_db_shared_listed()): a Delete, Migrate, reinstall or deploy
# keeps a listed database with its login, and no dump of it is written. A
# list goes when nothing of its account is shared; the master's is the user
# aegir's. The operator (_MY_EMAIL) gets one line a pair of accounts, with
# their sites, once while the set of pairs stays the same (shared-db/sent
# holds its md5; an empty set writes its own, so a pair that comes back is
# mailed again). An alias directory that cannot be read names nothing
# tonight.
_SDB_CONF=/data/conf
_SDB_STATE=/var/log/boa/shared-db
_shared_dbs_note() {
  local _h _e _all _mine _a _u _f _t _d _s _x _y _on _keep=" "
  local _keys="" _body="" _sum _old="" _to _w
  local -a _xs
  _all="$(_sdb_dbs_in /var/aegir master
    for _h in /data/disk/*; do
      # a folder that is no account names nothing: a copy of one made by
      # hand is no user's home under its name and has no cnf of its name (an
      # account that lost its user, or whose home is parked for a moment by
      # a primary group's move, still has its cnf)
      _e=$(getent passwd "${_h##*/}" 2> /dev/null)
      _e="${_e#*:*:*:*:*:}"
      _e="${_e%%:*}"
      [ "${_e%/}" = "${_h}" ] || [ -e "/root/.${_h##*/}.octopus.cnf" ] \
        || continue
      _sdb_dbs_in "${_h}" "${_h##*/}"
    done)"
  # "<database> <server> <account>" for each database of a server that more
  # than one account names
  _mine="$(printf '%s\n' "${_all}" | awk 'NF == 5 { print $1, $5, $2 }' | LC_ALL=C sort -u \
    | awk 'NF == 3 { n[$1 " " $2]++; l[NR] = $0; k[NR] = $1 " " $2 }
      END { for (i = 1; i <= NR; i++) if ((i in k) && n[k[i]] > 1) print l[i] }')"
  while read -r _a; do
    [ -n "${_a}" ] || continue
    _u="${_a}"
    [ "${_a}" = "master" ] && _u=aegir
    [[ "${_u}" =~ ^[a-z][a-z0-9_]*$ ]] || continue
    if ! id -u -- "${_u}" > /dev/null 2>&1; then
      echo "shared-db: ${_u} is no user here, it gets no list"
      continue
    fi
    _keep="${_keep}${_u} "
    _f="${_SDB_CONF}/${_u}_shared_dbs.txt"
    _t="$(printf '%s\n' "${_mine}" | awk -v a="${_a}" 'NF == 3 && $3 == a { print $1 }' | LC_ALL=C sort -u)"
    if [ -f "${_f}" ] && [ ! -L "${_f}" ] \
      && [ "$(stat -c '%u %g %a %h' -- "${_f}" 2> /dev/null)" = "0 0 644 1" ] \
      && [ "$(cat -- "${_f}" 2> /dev/null)" = "${_t}" ]; then
      continue
    fi
    if ( umask 077
      printf '%s\n' "${_t}" > "${_SDB_CONF}/.${_u}_shared_dbs.txt.new" ) 2> /dev/null \
      && chown root:root -- "${_SDB_CONF}/.${_u}_shared_dbs.txt.new" \
      && chmod 0644 -- "${_SDB_CONF}/.${_u}_shared_dbs.txt.new" \
      && mv -fT -- "${_SDB_CONF}/.${_u}_shared_dbs.txt.new" "${_f}"; then
      echo "shared-db: the list of ${_u} written ($(printf '%s\n' "${_t}" | wc -l) names)"
    else
      rm -f -- "${_SDB_CONF}/.${_u}_shared_dbs.txt.new"
      echo "shared-db: the list of ${_u} could not be written"
    fi
  done < <(printf '%s\n' "${_mine}" | awk 'NF == 3 { print $3 }' | LC_ALL=C sort -u)
  for _f in "${_SDB_CONF}"/*_shared_dbs.txt; do
    [ -e "${_f}" ] || [ -L "${_f}" ] || continue
    _u="${_f##*/}"
    _u="${_u%_shared_dbs.txt}"
    [[ "${_keep}" == *" ${_u} "* ]] && continue
    rm -f -- "${_f}" && echo "shared-db: the list of ${_u} removed, nothing it names is shared now"
  done
  while read -r _d _s; do
    [ -n "${_d}" ] || continue
    read -r -a _xs <<< "$(printf '%s\n' "${_mine}" \
      | awk -v d="${_d}" -v s="${_s}" 'NF == 3 && $1 == d && $2 == s { print $3 }' | tr '\n' ' ')"
    _on=""
    [ "${_s}" = "local" ] || _on=" on ${_s}"
    for _x in "${_xs[@]}"; do
      for _y in "${_xs[@]}"; do
        [[ "${_x}" < "${_y}" ]] || continue
        _keys="${_keys}${_d} ${_s} ${_x} ${_y}"$'\n'
        _body="${_body}  ${_d}${_on}: ${_x} ($(_sdb_sites "${_all}" "${_d}" "${_x}" "${_s}")) and ${_y} ($(_sdb_sites "${_all}" "${_d}" "${_y}" "${_s}"))"$'\n'
      done
    done
  done < <(printf '%s\n' "${_mine}" | awk 'NF == 3 { print $1, $2 }' | LC_ALL=C sort -u)
  _sum="$(printf '%s' "${_keys}" | md5sum | cut -d' ' -f1)"
  [ -f "${_SDB_STATE}/sent" ] && _old="$(head -c 64 -- "${_SDB_STATE}/sent" 2> /dev/null | tr -cd '0-9a-f')"
  [ "${_sum}" = "${_old}" ] && return 0
  if [ -n "${_body}" ]; then
    _to="$(sed -n 's/^[[:space:]]*_MY_EMAIL=//p' /root/.barracuda.cnf 2> /dev/null \
      | tail -n 1 | tr -d "\"' ")"
    _to="${_to//\\@/@}"
    if [[ ! "${_to}" =~ ^[^[:space:]]+$ ]]; then
      echo "shared-db: no operator address (_MY_EMAIL) in /root/.barracuda.cnf; the report is not sent"
      return 0
    fi
    _w="$(hostname -f 2> /dev/null)"
    _body="Each database below is named by sites of two accounts of ${_w}. A Delete or a Migrate of the site in either account would drop the other's data: their tasks now keep it, write no dump of it, and stop a Clone, Migrate or Restore of it. Leave it with the account it belongs to and take it from the other, by a Delete of that account's site or by retiring that account."$'\n\n'"${_body}"
    if ! printf '%s' "${_body}" | s-nail -S ttycharset=utf-8 -S sendcharsets=utf-8 \
      -s "BOA nightly on ${_w}: databases two accounts name" "${_to}"; then
      echo "shared-db: the report could not be sent; it is tried again on the next night"
      return 0
    fi
    echo "shared-db: the report sent to ${_to}"
  fi
  mkdir -p "${_SDB_STATE}" && chmod 0700 "${_SDB_STATE}" || return 0
  ( umask 077
    printf '%s\n' "${_sum}" > "${_SDB_STATE}/sent.new" ) 2> /dev/null \
    && mv -f -- "${_SDB_STATE}/sent.new" "${_SDB_STATE}/sent"
  return 0
}

# The site Upgrade's operator digest, after the account passes, with
# _UPGRADE_DIGEST=YES in /root/.barracuda.cnf (default NO). It is built from
# each account's newest whole report in /var/log/boa/upgrade-due (the
# account pass writes one only when the panel's report came whole, so an
# account skipped or cut off tonight keeps its last known lines), in three
# groups: no longer supported with an Upgrade ready, no longer supported with
# none, supported with an Upgrade ready. An account whose own _UPGRADE_DIGEST
# is NO (its file says digest=NO), and one the nightly no longer processes
# (gone, proxied away, cancelled, no vhosts: owl.sh's own test), drops out.
# It goes to the operator (_MY_EMAIL) only when it differs from the
# last one sent (upgrade-due/digest.sent holds its md5), and never empty: an
# empty one writes its own md5 there, so a state that comes back is mailed
# again.
_upgrade_due_digest() {
  local _d=/var/log/boa/upgrade-due _f _a _l _t _s _r _y _p _k _n _end _first
  local _g1="" _g2="" _g3="" _a1 _a2 _a3 _c1 _c2 _c3 _body="" _sum _old="" _to _w
  _cnf_flag_yes /root/.barracuda.cnf _UPGRADE_DIGEST || return 0
  for _f in "${_d}"/*.txt; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    _a="${_f##*/}"
    _a="${_a%.txt}"
    [[ "${_a}" =~ ^[a-z][a-z0-9_]*$ ]] && [ -d "/data/disk/${_a}" ] || continue
    [ -e "/data/disk/${_a}/config/server_master/nginx/vhost.d" ] \
      && [ ! -e "/data/disk/${_a}/log/proxied.pid" ] \
      && [ ! -e "/data/disk/${_a}/log/CANCELLED" ] || continue
    _a1=""; _a2=""; _a3=""; _c1=0; _c2=0; _c3=0; _n=0; _end=""; _first=""
    while IFS= read -r _l; do
      [ -n "${_first}" ] || { _first="${_l}"; continue; }
      case "${_l}" in
        "UPGRADE-REPORT-END "*) _end="${_l#UPGRADE-REPORT-END }"; continue ;;
        "UPGRADE-REPORT"$'\t'*) ;;
        *) continue ;;
      esac
      _n=$((_n + 1))
      IFS=$'\t' read -r _t _s _r _y _p _k <<< "${_l}"
      _l="$(printf '%s' "${_s}: Drupal ${_r}" | LC_ALL=C tr -d '\000-\037\177')"
      if [ "${_p}" != "-" ]; then
        _l="${_l}; Upgrade to $(printf '%s' "${_p}: ${_k}" | LC_ALL=C tr -d '\000-\037\177')"
      fi
      if [ "${_y}" = "no" ] && [ "${_p}" != "-" ]; then
        _a1="${_a1}    ${_l}"$'\n'; _c1=$((_c1 + 1))
      elif [ "${_y}" = "no" ]; then
        _a2="${_a2}    ${_l}"$'\n'; _c2=$((_c2 + 1))
      elif [ "${_y}" = "yes" ] && [ "${_p}" != "-" ]; then
        _a3="${_a3}    ${_l}"$'\n'; _c3=$((_c3 + 1))
      fi
    done < "${_f}"
    # a file the account pass wrote whole, for the digest: its run line and
    # a closing line that counts its site lines
    [[ "${_first}" =~ ^run=[^\ ]*\ digest=YES$ && "${_end}" =~ ^[0-9]{1,9}$ ]] || continue
    [ "$((10#${_end}))" = "${_n}" ] || continue
    [ "${_c1}" -gt 0 ] && _g1="${_g1}  ${_a} (${_c1}):"$'\n'"${_a1}"
    [ "${_c2}" -gt 0 ] && _g2="${_g2}  ${_a} (${_c2}):"$'\n'"${_a2}"
    [ "${_c3}" -gt 0 ] && _g3="${_g3}  ${_a} (${_c3}):"$'\n'"${_a3}"
  done
  [ -n "${_g1}" ] && _body="${_body}"$'\n'"No longer gets security fixes, an Upgrade ready:"$'\n'"${_g1}"
  [ -n "${_g2}" ] && _body="${_body}"$'\n'"No longer gets security fixes, no Upgrade ready:"$'\n'"${_g2}"
  [ -n "${_g3}" ] && _body="${_body}"$'\n'"Gets security fixes, an Upgrade ready:"$'\n'"${_g3}"
  _sum="$(printf '%s' "${_body}" | md5sum | cut -d' ' -f1)"
  [ -f "${_d}/digest.sent" ] && _old="$(head -c 64 -- "${_d}/digest.sent" 2> /dev/null | tr -cd '0-9a-f')"
  [ "${_sum}" = "${_old}" ] && return 0
  if [ -n "${_body}" ]; then
    _to="$(sed -n 's/^[[:space:]]*_MY_EMAIL=//p' /root/.barracuda.cnf 2> /dev/null \
      | tail -n 1 | tr -d "\"' ")"
    _to="${_to//\\@/@}"
    if [[ ! "${_to}" =~ ^[^[:space:]]+$ ]]; then
      echo "upgrade-due: no operator address (_MY_EMAIL) in /root/.barracuda.cnf; the digest is not sent"
      return 0
    fi
    _w="$(hostname -f 2> /dev/null)"
    _body="Drupal 10 and later sites on ${_w}, from each account's newest whole upgrade report (the Upgrade as the panel's first user would be offered it):"$'\n'"${_body}"
    if ! printf '%s\n' "${_body}" | s-nail -S ttycharset=utf-8 -S sendcharsets=utf-8 \
      -s "BOA nightly on ${_w}: Drupal upgrade report" "${_to}"; then
      echo "upgrade-due: the digest could not be sent; it is tried again on the next night"
      return 0
    fi
    echo "upgrade-due: the digest sent to ${_to}"
  fi
  mkdir -p "${_d}" && chmod 0700 "${_d}" || return 0
  ( umask 077
    printf '%s\n' "${_sum}" > "${_d}/digest.sent.new" ) 2> /dev/null \
    && mv -f -- "${_d}/digest.sent.new" "${_d}/digest.sent"
  return 0
}
