#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

[ -e "/etc/boa/.look.like.jenkins.cnf" ] && exit 0
grep -qiE "^[[:space:]]*(export[[:space:]]+)?_FORCE_CI_BOX=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null && exit 0
[ -e "/root/.proxy.cnf" ] && exit 0
[ -e "/root/.pause_heavy_tasks_maint.cnf" ] && exit 0
# A passive mirror must never run usage accounting: it writes the replicated
# /var/log/boa/usage tree, sweeps account trees, and issues hostmaster drush
# writes. Until now this was gated only in the caller (mysql_backup.sh).
[ -e "/root/.standby.cnf" ] && exit 0
# Switched off for good on this box: the pass never runs, while the file
# stays updated like every other tool (no immutable attribute needed; one
# found on the file is turned into this switch by autoupboa).
if grep -qiE "^[[:space:]]*(export[[:space:]]+)?_DISABLE_USAGE_ACCOUNTING=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null; then
  [ "${1}" = "verbose" ] && echo "usage.sh is switched off by _DISABLE_USAGE_ACCOUNTING=YES in /root/.barracuda.cnf"
  exit 0
fi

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

###-------------SYSTEM-----------------###

_if_hosted_sys() {
  if [ -e "/root/.host8.cnf" ] \
    || [[ "${_hName}" =~ ".aegir.cc"($) ]]; then
    _hostedSys=YES
  else
    _hostedSys=NO
  fi
}

_sanitize_number() {
  echo "$1" | sed 's/[^0-9.]//g'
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

# Every write this pass makes into the account's control panel, drush8
# @hostmaster $1 as the account: none while the panel is one an aegir2boa
# db-import left half made (_hmHeld, set per account on a box armed for the
# web group), until the import is finished or undone.
_usage_hm() {
  [ "${_hmHeld:-NO}" = "YES" ] && return 0
  su -s /bin/bash - ${_THIS_U} -c "drush8 @hostmaster $1" &> /dev/null
  wait
}

# The uids root's walks over the account $1's trees act on, comma-separated:
# root's own (0) and those of every identity of the account as passwd names
# them: oN and oN.<name> (its .ftp login, its client sub-accounts oN.<client>
# and oN.<client>-dev) and its PHP-FPM users oN.web and oN.<ver>.web. An
# account name holds no dot, so the match is exact: o1 never takes o10's.
# Status 1, and nothing, unless the account itself is in passwd.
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
# An account's main login owns static/control and can write static/, and oN
# owns the rest of /data/disk/oN (log/, .drush/, config/, the site dirs):
# either can put a link or a FIFO at any name there, or swap a directory for
# a link.
# Run "$@" inside the real directory $1 only (every name below /data/disk a
# real directory), so ./name never leads out of the account.
_usage_in_real_dir() {
  local _d="${1}" _want
  shift
  _want="$(cd -P -- /data/disk 2> /dev/null && /bin/pwd -P)${_d#/data/disk}"
  ( cd -P -- "${_d}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_want}" ] && "$@" )
}
# ./$1 in the current (pinned) directory: never through a link, never
# blocked on a FIFO, at most 1 MiB; empty for anything else.
_usage_read_here() {
  timeout 10 dd if="./${1}" iflag=nofollow,nonblock,fullblock \
    bs=1048576 count=1 status=none 2> /dev/null
}
# $2 in the real directory $1, read as _usage_read_here reads it.
_usage_read_in() {
  _usage_in_real_dir "${1}" _usage_read_here "${2}"
}
# Root's reader of a name an account may have put, one text wherever it is
# defined: ./$1 through one handle opened O_RDONLY|O_NOFOLLOW|O_NONBLOCK, and
# only while that handle is a regular file with one link, owned by root,
# writable by no one else, at most 64 KiB. Prints the handle's mtime on a line
# of its own, then the bytes. Status 3 absent, 4 anything else, 5 a read error.
_MIG_HREAD_PL='use Fcntl; use Errno qw(ENOENT); my ($n, $s) = @ARGV; exit 4 unless defined $s && ($s eq "root" || $s eq "legacy"); sysopen(my $h, $n, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or exit($! == ENOENT ? 3 : 4); my @t = stat($h); exit 4 unless @t && -f _ && $t[3] == 1 && $t[4] == 0 && $t[7] <= 65536 && ($t[2] & 022) == 0; exit 4 if $s eq "legacy" && !($t[5] == 0 && ($t[2] & 07777) == 0600); my ($d, $r) = (""); while ($r = sysread($h, my $c, 65536)) { $d .= $c; exit 4 if length($d) > 65536; } exit 5 unless defined $r; close($h); binmode(STDOUT); print "$t[9]\n", $d or exit 5; exit 0'
# Root's reader of an account's plan file in log/ (option.txt, cores.txt,
# diskspace.txt, the extra_*.txt): ./$1 through one handle opened
# O_RDONLY|O_NOFOLLOW|O_NONBLOCK, only while it is root's regular file with one
# link that no one else can write, at most 64 KiB. On Linux the handle carries
# the root-only stamp trusted.boa.plan with the file's own name: a file stamped
# with another name (a file of root's the account renamed, or one copied with
# cp -a) is refused with status 6, an unstamped one is stamped. $2 "read"
# prints its mtime on a line, then its bytes; "stamp" only stamps. Status 3
# absent, 4 anything else, 5 a read error.
# shellcheck disable=SC2016
_PLAN_HREAD_PL='use Fcntl; use Errno qw(ENOENT ENODATA EOPNOTSUPP); my ($n, $m) = @ARGV; exit 4 unless defined $m && ($m eq "read" || $m eq "stamp"); (my $b = $n) =~ s{^\./}{}; exit 4 unless $b =~ /^[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}$/; sysopen(my $h, $n, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or exit($! == ENOENT ? 3 : 4); my @t = stat($h); exit 4 unless @t && -f _ && $t[3] == 1 && $t[4] == 0 && $t[7] <= 65536 && ($t[2] & 022) == 0; if ($^O eq "linux" && eval { require "syscall.ph"; 1 }) { my ($k, $v) = ("trusted.boa.plan", "\0" x 256); my $g = syscall(&SYS_fgetxattr, fileno($h), $k, $v, 256); if ($g >= 0) { exit 6 unless substr($v, 0, $g) eq $b; } elsif ($! == ENODATA) { syscall(&SYS_fsetxattr, fileno($h), $k, $b, length($b), 0); } elsif ($! != EOPNOTSUPP) { exit 4; } } exit 0 if $m eq "stamp"; my ($d, $r) = (""); while ($r = sysread($h, my $c, 65536)) { $d .= $c; exit 4 if length($d) > 65536; } exit 5 unless defined $r; close($h); binmode(STDOUT); print "$t[9]\n", $d or exit 5; exit 0'
# The plan names the limits know. An option is one of these: a file of
# root's the account renamed to option.txt (its subscr.txt, a marker saying
# "completed") names no plan and sets no limit.
_USAGE_PLAN_RE='^(AERO|AGAIN|BUS|CLASSIC|CLUSTER|EDGE|HEADSPACE|MICRO|MINI|MONSTER|PHANTOM|POWER|QUIET|SSD|ULTRA)$'
# Root's own proxied marker of the account $1 stands: root's file, one link,
# COMPLETE, dated no later than a day ahead. Only xoct and xmass write one, the
# one-time import takes an older tool's, a promotion, reset-state and a purge
# remove it, and no account can write it.
_usage_relays() {
  local _t _at
  [[ "${1}" =~ ^[a-zA-Z0-9._-]+$ ]] && [ "${1#.}" = "${1}" ] || return 1
  _t="$( ( cd -P -- /root 2> /dev/null \
    && perl -e "${_MIG_HREAD_PL}" -- "./.${1}.migproxy.proxied" root ) )" || return 1
  _t="$(printf '%s\n' "${_t}" | sed 1d | tr -d '\r')"
  grep -qx "_MIG_PROXIED=COMPLETE" <<< "${_t}" || return 1
  _at="$(grep -m1 '^_MIG_PROXIED_AT=' <<< "${_t}" | cut -d= -f2-)"
  [[ "${_at}" =~ ^[0-9]{9,11}$ ]] || return 1
  [ "${_at}" -le "$(( $(date +%s) + 86400 ))" ]
}
# ./$1 of the account's real log/ as root wrote it, its bytes in _uLog; status 1
# for anything else at the name. The x keeps trailing newlines: an empty file
# is told from one holding a newline.
_usage_root_log() {
  _uLog="$(_usage_in_real_dir "${_usEr}/log" perl -e "${_MIG_HREAD_PL}" \
    -- "./${1}" root && printf x)" || return 1
  _uLog="${_uLog%x}"
  _uLog="${_uLog#*$'\n'}"
}
# The plan file ./$1 of the account's real log/ as root wrote it under that
# name (_PLAN_HREAD_PL), its bytes in _uLog; status 1 for anything else at the
# name, a file stamped with another plan file's name included.
_usage_plan_log() {
  _uLog="$(_usage_in_real_dir "${_usEr}/log" perl -e "${_PLAN_HREAD_PL}" \
    -- "./${1}" read && printf x)" || return 1
  _uLog="${_uLog%x}"
  _uLog="${_uLog#*$'\n'}"
}
# ./$1 in the current (pinned) directory with the bytes $2: a fresh file of
# root's (0644) created exclusively, renamed over the name, then stamped with
# that name.
_usage_plan_put_here() {
  local _t="./.${1}.put.$$.${RANDOM}"
  rm -f -- "${_t}"
  if ( umask 022; printf '%s' "${2}" | dd of="${_t}" conv=excl status=none 2> /dev/null ) \
    && mv -f -T -- "${_t}" "./${1}" \
    && perl -e "${_PLAN_HREAD_PL}" -- "./${1}" stamp; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# What this pass holds back for the account, set once per account in _uHeld.
# log/ is oN's: it can create, rename or remove any name there, so a name
# there alone holds nothing, and the notices and the report row go out.
#   relay         root's own marker says the account relays to another box: no
#                 notice and no report row, the tree here is what a move left.
#   CANCELLED, proxy-failed, proxied, a2b-freeze
#                 the name is there as root wrote it, and only root's records
#                 could say more (none exists for the first two; a source on
#                 older tools has only the file for the third): no notice to a
#                 client who may be gone or moved, but the row stays, tagged,
#                 so a root file the account renamed to the name, or one it
#                 kept from an earlier move, hides nothing from the operator.
_usage_hold_word() {
  _uHeld=
  if _usage_relays "${_THIS_U}"; then
    _uHeld=relay
  elif _usage_root_log CANCELLED && [ -z "${_uLog}" ]; then
    _uHeld=CANCELLED
  elif _usage_root_log proxy-failed.pid \
    && [[ "${_uLog%%$'\n'*}" =~ ^[0-9A-Fa-f.:]+\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]]; then
    _uHeld=proxy-failed
  elif _usage_root_log proxied.pid; then
    case "${_uLog%%$'\n'*}" in
      COMPLETE) _uHeld=proxied ;;
      A2B-IMPORT-FREEZE) _uHeld=a2b-freeze ;;
    esac
  fi
}
# Run "$@" inside the site directory $1 named in an alias, as it resolves
# now: never a link itself, and strictly below this account's own real root
# (a link on the way that stays inside the account, such as a platform root
# the account reaches through its own link, is accepted), entered for real,
# so ./name stays in it whatever is swapped. Reads _usEr.
_usage_in_site_dir() {
  local _d="${1%/}" _rd _ra
  shift
  [ -n "${_d}" ] && [ ! -L "${_d}" ] && [ -d "${_d}" ] || return 1
  _rd=$(_path_real "${_d}" 2> /dev/null) || return 1
  _ra=$(_path_real "${_usEr}" 2> /dev/null) || return 1
  case "${_rd}/" in
    "${_ra}"/?*) ;;
    *) return 1 ;;
  esac
  ( cd -P -- "${_rd}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_rd}" ] && "$@" )
}
# The file $2 put as ./$1 in the current (pinned) directory (0644): a fresh
# name created exclusively, then renamed over the name, so a link or a FIFO
# put at the name is replaced, never followed or opened.
_usage_put_file_here() {
  local _t="./.${1}.put.$$.${RANDOM}"
  rm -f -- "${_t}"
  if ( umask 022
    dd if="${2}" of="${_t}" conv=excl status=none 2> /dev/null ) \
    && mv -f -T -- "${_t}" "./${1}"; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# The report directory ./usage in the current (pinned) static/: a link put
# at the name is removed, and only a real directory root owns will do.
_usage_log_dir_here() {
  [ -L ./usage ] && rm -f ./usage &> /dev/null
  [ -e ./usage ] || mkdir ./usage &> /dev/null
  [ -d ./usage ] && [ ! -L ./usage ] && [ -O ./usage ]
}
# The report is written to root's own temp file while the account is
# counted, and put in static/usage once, at the end, inside the real
# directory: a link or FIFO put at the report name, or static/usage swapped
# for a link mid-count, is never written through.
_usage_log_put() {
  if [ "${_uLogFil}" != "/dev/null" ]; then
    if [ -s "${_uLogFil}" ] \
      && ! _usage_in_real_dir "${_uLogDir}" \
        _usage_put_file_here "usage-${_NOW}.log" "${_uLogFil}"; then
      echo "INFO: Usage log dir ${_uLogDir} is no longer a real directory -- report not written"
    fi
    rm -f -- "${_uLogFil}"
  fi
  _uLogFil=/dev/null
}

# What counts besides the account's own tree, which du walks without
# following any link: each of static/files, backups and src only when it is
# a link resolving to the account's own store -- static/files to its real
# static/files or migratefs' /mnt/<mount>/files/<oN>/static/files, backups
# and src into that store (the backups mover's static/files/.backups) -- never
# wherever a link put anywhere else in the tree points. Sets _uFiles (the
# resolved store, empty when none counts) and _uStores (the du operands).
_usage_stores() {
  local _acctR _n _r
  _uFiles=
  _uStores=()
  _acctR=$(_path_real "${_usEr}" 2> /dev/null) || return 0
  _r=$(_path_real "${_usEr}/static/files" 2> /dev/null)
  # The account's own static/files, or its store in migratefs' layout on
  # attached storage (/mnt/<mount>/files/<oN>/static/files), as the nightly
  # decides it.
  case "${_r}" in
    *[!A-Za-z0-9._/-]*) ;;
    "${_acctR}/static/files") _uFiles="${_r}" ;;
    /mnt/?*/files/"${_THIS_U}"/static/files)
      case "${_r%/files/"${_THIS_U}"/static/files}" in
        */files/*|*/static/*) ;;
        *) _uFiles="${_r}" ;;
      esac
      ;;
  esac
  if [ -z "${_uFiles}" ]; then
    # A store in no layout BOA counts (an older migratefs could put one
    # outside /mnt) is not counted here, nor purged or backed up by the
    # nightly: said once per pass, so it is seen.
    case "${_r}" in
      */files/"${_THIS_U}"/static/files)
        echo "INFO: files store of ${_THIS_U} is not in a layout BOA counts (its own static/files or /mnt/<mount>/files/${_THIS_U}/static/files): not counted"
        ;;
    esac
    return 0
  fi
  [ -L "${_usEr}/static/files" ] && _uStores+=("${_uFiles}")
  for _n in backups src; do
    [ -L "${_usEr}/${_n}" ] || continue
    _r=$(_path_real "${_usEr}/${_n}" 2> /dev/null) || continue
    case "${_r}/" in
      "${_uFiles}"/?*) _uStores+=("${_r}") ;;
    esac
  done
}

_fix_clear_cache() {
  if [ -e "${_Plr}/profiles/hostmaster" ]; then
    _usage_hm "cache-clear all"
  fi
}

# $1 as its words joined by single spaces, what echo -n $1 printed, but
# without expanding a glob or taking an option the account wrote there.
_usage_words() (
  set -f
  # shellcheck disable=SC2086
  set -- ${1}
  printf '%s' "$*"
)
# The addresses in $1 (words, as log/email.txt holds them) that have an
# e-mail address's form, joined by single spaces: they reach s-nail, run as
# root, as its recipients, where a word starting with a dash would be an
# option and one naming a file or a command a delivery to it. The form the
# octopus pass and the nightly take: a local part of letters, digits and
# . _ % + = ' - (a letter, a digit or _ first), '@' and a host name. An
# apostrophe or '=' in the local part is kept: both are literal in every
# expansion below. Text over 4 KiB holds no address list and gives nothing.
_usage_mail_list() (
  local _w _o="" _re _q="'"
  _re="^[A-Za-z0-9_][A-Za-z0-9._%+=${_q}-]*@[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$"
  [ "${#1}" -le 4096 ] || exit 0
  set -f
  # shellcheck disable=SC2086
  for _w in ${1//\\\@/\@}; do
    [[ "${_w}" =~ ${_re} ]] || continue
    _o="${_o}${_o:+ }${_w}"
  done
  printf '%s' "${_o}"
)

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
_check_account_exceptions() {
  _DEV_EXC=NO
  chckStringA="omega8.cc"
  chckStringB="omega8cc"
  chckStringC="mixomax"
  chckStringE="emaylx"
  case ${_CLIENT_EMAIL} in
    *"$chckStringA"*) _DEV_EXC=YES ;;
    *"$chckStringB"*) _DEV_EXC=YES ;;
    *"$chckStringC"*) _DEV_EXC=YES ;;
    *"$chckStringE"*) _DEV_EXC=YES ;;
    *)
    ;;
  esac
}

# The plan file log/$1 as root wrote it (_usage_plan_log), its words joined,
# in _uVal when they have the form $2 (empty otherwise). Status 1 when no
# such file of root's is there. log/ is oN's, so a name there sets no limit
# for root: a file at the name that is not as root wrote it (the account's
# own, a link, a FIFO, a second link, a file of root's stamped with another
# plan file's name) is not read, and the report row says so (_uPlan=refused).
_usage_plan_file() {
  _uVal=
  if _usage_plan_log "${1}"; then
    _uVal=$(_usage_words "${_uLog}")
    [[ "${_uVal}" =~ ${2} ]] || _uVal=
    return 0
  fi
  if [ -e "${_usEr}/log/${1}" ] || [ -L "${_usEr}/log/${1}" ]; then
    _uPlan=refused
    echo "INFO: ${_THIS_U}: log/${1} is not as root wrote it: not read"
  fi
  return 1
}
# The value root's own /root/.<oN>.octopus.cnf gives the name $1, its last
# line for it as a source of the cnf would take it (export, quotes and a
# trailing comment taken off), in _uVal when it has the form $2. Status 1
# when the cnf gives none.
_usage_cnf_value() {
  local _c="/root/.${_THIS_U}.octopus.cnf" _l
  _uVal=
  [ -f "${_c}" ] && [ ! -L "${_c}" ] || return 1
  _l=$(grep -E "^[[:space:]]*(export[[:space:]]+)?${1}=" -- "${_c}" 2> /dev/null \
    | tail -n 1)
  _l="${_l#*=}"
  _l="${_l%%#*}"
  _l=$(printf '%s' "${_l}" | tr -d "\"' \t\r")
  [[ "${_l}" =~ ${2} ]] || return 1
  _uVal="${_l}"
}

_read_account_data() {
  # log/ is oN's and static/control the tenant's: every name is read inside
  # the real directory, never through a link or blocked on a FIFO
  local _lg="/data/disk/${_THIS_U}/log"
  local _ct="/data/disk/${_THIS_U}/static/control"
  _CLIENT_CORES=
  _EXTRA_ENGINE=
  _ENGINE_NR=
  _CLIENT_EMAIL=
  _CLIENT_OPTION=
  _CLIENT_CLI=
  _CLIENT_FPM=
  _DEV_EXC=NO
  _DSK_CLU_LIMIT=1
  _uPlan=
  _uXtra=
  # only words in an address's form (_usage_mail_list); a file with none
  # leaves the notices to the Bcc alone. The in-house exception, which
  # tags the report row, is read from root's email.txt alone; an
  # email.txt of the account's own still names the client's address.
  if _usage_root_log email.txt; then
    _CLIENT_EMAIL=$(_usage_mail_list "${_uLog}")
    _check_account_exceptions
  elif [ -e "${_lg}/email.txt" ]; then
    _CLIENT_EMAIL=$(_usage_mail_list "$(_usage_read_in "${_lg}" email.txt)")
  fi
  if [ "${_DEBUG_EMAIL}" = "YES" ] \
    || [ -e "/etc/boa/.debug.email.txt" ]; then
    _CLIENT_EMAIL="inbox@boa.io"
  fi
  # the counts below go into shell arithmetic, which would evaluate
  # anything else as an expression: a whole number or nothing. The engine
  # count and the plan come from root's cnf when root's file gives none.
  _usage_plan_file cores.txt '^[1-9][0-9]{0,8}$' && _CLIENT_CORES="${_uVal}"
  if [ -z "${_CLIENT_CORES}" ] \
    && _usage_cnf_value _CLIENT_CORES '^[1-9][0-9]{0,8}$'; then
    _CLIENT_CORES="${_uVal}"
    _uPlan="${_uPlan:-cnf}"
  fi
  _usage_plan_file diskspace.txt '^(0|[1-9][0-9]{0,8})$' && _DSK_CLU_LIMIT="${_uVal}"
  if [ "${_CLIENT_CORES:-0}" -gt 1 ]; then
    _ENGINE_NR="Engines"
  else
    _ENGINE_NR="Engine"
  fi
  # a plan name the limits know (_USAGE_PLAN_RE) from root's file: it goes
  # into the report line, the panel footer and the notices. Root's cnf may
  # still give an older word, which takes the default limits.
  _usage_plan_file option.txt "${_USAGE_PLAN_RE}" && _CLIENT_OPTION="${_uVal}"
  if [ -z "${_CLIENT_OPTION}" ] \
    && _usage_cnf_value _CLIENT_OPTION '^[A-Za-z0-9_-]+$'; then
    _CLIENT_OPTION="${_uVal}"
    _uPlan="${_uPlan:-cnf}"
  fi
  if [ -e "${_lg}/extra.txt" ] || [ -L "${_lg}/extra.txt" ]; then
    # root's legacy extra.txt becomes extra_edge.txt, written as a new file of
    # root's stamped with its new name: a rename would keep the old file's
    # stamp. Anything else at the name stays where it is and counts for nothing.
    if _usage_plan_log extra.txt; then
      _usage_in_real_dir "${_lg}" _usage_plan_put_here extra_edge.txt "${_uLog}" \
        && _usage_in_real_dir "${_lg}" rm -f -- ./extra.txt
    else
      _uPlan=refused
      echo "INFO: ${_THIS_U}: log/extra.txt is not as root wrote it: not read"
    fi
  fi
  # _uXtra: the first kind of extra engine root's files give, the one whose
  # allowance _check_limits adds
  if _usage_plan_file extra_edge.txt '^(0|[1-9][0-9]{0,8})$' \
    && [ -n "${_uVal}" ]; then
    _EXTRA_ENGINE="${_uVal}"
    _uXtra="${_uXtra:-edge}"
    _ENGINE_NR="${_ENGINE_NR} + ${_EXTRA_ENGINE} x EDGE"
  fi
  if _usage_plan_file extra_aero.txt '^(0|[1-9][0-9]{0,8})$' \
    && [ -n "${_uVal}" ]; then
    _EXTRA_ENGINE="${_uVal}"
    _uXtra="${_uXtra:-aero}"
    _ENGINE_NR="${_ENGINE_NR} + ${_EXTRA_ENGINE} x AERO"
  fi
  if _usage_plan_file extra_power.txt '^(0|[1-9][0-9]{0,8})$' \
    && [ -n "${_uVal}" ]; then
    _EXTRA_ENGINE="${_uVal}"
    _uXtra="${_uXtra:-power}"
    _ENGINE_NR="${_ENGINE_NR} + ${_EXTRA_ENGINE} x POWER"
  fi
  # kept to a version's characters (the first 64 bytes): these go into the
  # panel footer through a shell command line; reset above, so an account
  # without them never shows the previous account's
  # only from the account's own control/ (_acct_ctrl_own)
  _CLIENT_CLI=
  _CLIENT_FPM=
  if _acct_ctrl_own "${_THIS_U}" > /dev/null; then
    _CLIENT_CLI=$(_usage_read_in "${_ct}" cli.info | head -c 64 | tr -cd '0-9.')
    _CLIENT_FPM=$(_usage_read_in "${_ct}" fpm.info | head -c 64 | tr -cd '0-9.')
  fi
}

_send_notice_core() {
  if [ "${_hostedSys}" != "YES" ]; then
    return 1  # Exit the function but continue the script
  fi
  _BCC_EMAIL="inbox@boa.io"
  _CLIENT_EMAIL=${_CLIENT_EMAIL//\\\@/\@}
  _client_mail_hold "${_CLIENT_EMAIL}" || return 1
  _MAIL_SENT=NO
  _MAILX_TEST=$(s-nail -V 2>&1)
  if [[ "${_MAILX_TEST}" =~ "built for Linux" ]]; then
  cat <<EOF | s-nail -b ${_BCC_EMAIL} \
    -s "URGENT: Please migrate ${_Dom} site to Pressflow (LTS)${_MAIL_HOLD_SFX}" ${_MAIL_HOLD_RCPT} \
    && _MAIL_SENT=YES
Hello,

Our system detected that you are using vanilla Drupal core for site ${_Dom}.

The platform root directory for this site is:
${_Plr}

Using non-Pressflow 5.x or 6.x core is not allowed on our servers, unless it is a temporary result of your site import, but every imported site should be migrated to Pressflow based platform as soon as possible.

If the site is not migrated to Pressflow based platform in seven (7) days, it may cause service interruption.

We are working hard to deliver top performance hosting for your Drupal sites and we appreciate your efforts to meet the requirements, which are an integral part of the quality you can expect from Omega8.cc.

--
This email has been sent by your Ægir platform core monitor.

EOF
  fi
  if [ "${_MAIL_SENT}" = "YES" ]; then
    echo "INFO: Pressflow notice sent to ${_MAIL_HOLD_RCPT}${_MAIL_HOLD_SFX} [${_THIS_U}]: OK"
  else
    echo "ALRT: Pressflow notice NOT sent to ${_MAIL_HOLD_RCPT}${_MAIL_HOLD_SFX} [${_THIS_U}] (s-nail unavailable or send failed)"
  fi
}

_detect_vanilla_core() {
  if [ ! -e "${_Plr}/core" ]; then
    if [ -e "${_Plr}/web.config" ]; then
      _DO_NOTHING=YES
    else
      if [ -e "${_Plr}/modules/watchdog" ]; then
        if [ ! -e "/boot/grub/grub.cfg" ] \
          && [ ! -e "/boot/grub/menu.lst" ] \
          && [[ "${_Plr}" =~ "static" ]] \
          && [ ! -e "${_Plr}/modules/cookie_cache_bypass" ]; then
          _if_hosted_sys
          if [ "${_hostedSys}" = "YES" ]; then
            echo Vanilla Drupal 5.x Platform detected in ${_Plr}
            _read_account_data
            if [ "${_THIS_MODE}" = "verbose" ]; then
              _send_notice_core
            fi
          fi
        fi
      else
        if [ ! -e "${_Plr}/modules/path_alias_cache" ] \
          && [ -e "${_Plr}/modules/user" ] \
          && [[ "${_Plr}" =~ "static" ]]; then
          echo Vanilla Drupal 6.x Platform detected in ${_Plr}
          if [ ! -e "/boot/grub/grub.cfg" ] \
            && [ ! -e "/boot/grub/menu.lst" ]; then
            _if_hosted_sys
            if [ "${_hostedSys}" = "YES" ]; then
              _read_account_data
              if [ "${_THIS_MODE}" = "verbose" ]; then
                _send_notice_core
              fi
            fi
          fi
        fi
      fi
    fi
  fi
}

# Create the control-INI dir in the current (pinned) site directory: only a
# Drupal or Backdrop site (it has settings.php) gets it; a Grav or
# Textpattern site carries no INI.
_usage_ini_dir_here() {
  if [ ! -e ./modules ] && [ -f ./settings.php ]; then
    mkdir ./modules
  fi
}

_usage_count() {
  local _sStores _n _r _Ali
  # config/ and .drush/ are oN's: the vhost names are listed, and each alias
  # read, inside the real directory only; a site directory named by an
  # alias is read, extended and measured only inside the real directory, and
  # only when it lies in this account
  for _Site in $(_usage_in_real_dir "${_usEr}/config/server_master/nginx/vhost.d" \
    find . -maxdepth 1 -mindepth 1 -type f | sort); do
    #echo Counting Site ${_Site}
    #echo "${_THIS_U},${_Dom},vhost-exists"
    _Dom="${_Site#./}"
    _DEV_URL=NO
    searchStringB=".dev."
    searchStringC=".devel."
    searchStringD=".temp."
    searchStringE=".tmp."
    searchStringF=".temporary."
    searchStringG=".test."
    searchStringH=".testing."
    searchStringI=".stage."
    searchStringJ=".staging."
    case ${_Dom} in
      *"$searchStringB"*) _DEV_URL=YES ;;
      *"$searchStringC"*) _DEV_URL=YES ;;
      *"$searchStringD"*) _DEV_URL=YES ;;
      *"$searchStringE"*) _DEV_URL=YES ;;
      *"$searchStringF"*) _DEV_URL=YES ;;
      *"$searchStringG"*) _DEV_URL=YES ;;
      *"$searchStringH"*) _DEV_URL=YES ;;
      *"$searchStringI"*) _DEV_URL=YES ;;
      *"$searchStringJ"*) _DEV_URL=YES ;;
      *)
      ;;
    esac
    if [ -e "${_usEr}/.drush/${_Dom}.alias.drushrc.php" ]; then
      #echo "${_THIS_U},${_Dom},drushrc-exists"
      _Ali=$(_usage_read_in "${_usEr}/.drush" "${_Dom}.alias.drushrc.php")
      # Each value read whole by its own key: a platform path may hold a
      # colon or a blank, and another value may end in root or site_path.
      _Dir=$(printf '%s\n' "${_Ali}" \
        | sed -n "s/^[[:space:]]*'site_path'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" \
        | head -n 1 2>&1)
      _Plr=$(printf '%s\n' "${_Ali}" \
        | sed -n "s/^[[:space:]]*'root'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" \
        | head -n 1 2>&1)
      _detect_vanilla_core
      _fix_clear_cache
      #echo Dir is ${_Dir}
      case "${_Dir}" in
        "${_usEr}"/?*) ;;
        *) _Dir= ;;
      esac
      if [ -n "${_Dir}" ] \
        && [ -e "${_Dir}/drushrc.php" ] \
        && [ -e "${_Dir}/files" ] \
        && [ -e "${_Dir}/private" ] \
        && [ ! -e "${_Plr}/profiles/hostmaster" ]; then
        _usage_in_site_dir "${_Dir}" _usage_ini_dir_here
        #echo "${_THIS_U},${_Dom},sitedir-exists"
        _Dat=$(_usage_in_site_dir "${_Dir}" _usage_read_here drushrc.php \
          | grep "options\['db_name'\] = " \
          | cut -d: -f2 \
          | awk '{ print $3}' \
          | sed "s/[\,';]//g" 2>&1)
        #echo Dat is ${_Dat}
        if [ ! -z "${_Dat}" ] && [ -e "${_Dir}" ]; then
          # the site directory without following any link, plus its files
          # and private only where they resolve into the account's own
          # files store (see _usage_stores)
          _sStores=()
          for _n in files private; do
            [ -n "${_uFiles}" ] && [ -L "${_Dir}/${_n}" ] || continue
            _r=$(_path_real "${_Dir}/${_n}" 2> /dev/null) || continue
            case "${_r}/" in
              "${_uFiles}"/?*) _sStores+=("${_r}") ;;
            esac
          done
          _DirSize=$(_usage_in_site_dir "${_Dir}" \
            du -s -c -- . "${_sStores[@]}" 2>/dev/null | tail -n 1)
          _DirSize=$(echo "${_DirSize}" \
            | cut -d'/' -f1 \
            | awk '{ print $1}' \
            | sed "s/[\/\s+]//g" 2>&1)
          _SumDir=$(( _SumDir + _DirSize ))
          echo "${_THIS_U},${_Dom},_DirSize:${_DirSize}"
          [ "${_THIS_MODE}" = "verbose" ] && echo "  ${_THIS_U},${_Dom},_DirSize:${_DirSize}" >> "${_uLogFil}"
        fi
        if [ ! -z "${_Dat}" ]; then
          # reset for every site, and the name (from the site's drushrc.php)
          # is looked up only as a plain database name, the rule
          # mysql_backup.sh applies: never a path, a pattern or a glob
          _DatSize=
          if [[ "${_Dat}" =~ ^[A-Za-z0-9_]+$ ]]; then
            if [ -e "/var/log/boa/.du.local.sql" ]; then
              _DatSize=$(grep "/var/lib/mysql/${_Dat}$" /var/log/boa/.du.local.sql 2>&1)
            elif [ -e "/var/lib/mysql/${_Dat}" ]; then
              _DatSize=$(du -s "/var/lib/mysql/${_Dat}" 2>/dev/null)
            fi
          fi
          _DatSize=$(echo "${_DatSize}" \
            | cut -d'/' -f1 \
            | awk '{ print $1}' \
            | sed "s/[\/\s+]//g" 2>&1)
          if [ "${_DEV_URL}" = "YES" ]; then
            _SkipDt=$(( _SkipDt + _DatSize ))
            echo "${_THIS_U},${_Dom},_DatSize:${_DatSize}:${_Dat},skip"
            [ "${_THIS_MODE}" = "verbose" ] && echo "  ${_THIS_U},${_Dom},_DatSize:${_DatSize}:${_Dat},skip" >> "${_uLogFil}"
          else
            _SumDat=$(( _SumDat + _DatSize ))
            # kept for the notice's largest tables; a name the size
            # lookup refused is never queried
            [[ "${_Dat}" =~ ^[A-Za-z0-9_]+$ ]] && _LIVE_DBS+=("${_DatSize:-0}:${_Dat}")
            echo "${_THIS_U},${_Dom},_DatSize:${_DatSize}:${_Dat}"
            [ "${_THIS_MODE}" = "verbose" ] && echo "  ${_THIS_U},${_Dom},_DatSize:${_DatSize}:${_Dat}" >> "${_uLogFil}"
          fi
        else
          echo "Database ${_Dat} for ${_Dom} does not exist"
        fi
      fi
    fi
  done
}

# For the LIVE notice: the five largest tables of each of the account's ten
# largest live databases and the room their files hold free, from the database
# server's own statistics (estimates), and how to give that room back. Empty
# when there is nothing to list.
_sql_top_section() {
  local _e _db _rows _body=""
  while IFS= read -r _e; do
    _db="${_e#*:}"
    [[ "${_db}" =~ ^[A-Za-z0-9_]+$ ]] || continue
    _rows=$(timeout 60 mysql -u root -s -N -e "SELECT CONCAT('  ', LEFT(TABLE_NAME, 64), ': ', ROUND((DATA_LENGTH + INDEX_LENGTH) / 1048576), ' MB, ', ROUND(DATA_FREE / 1048576), ' MB free') FROM information_schema.TABLES WHERE TABLE_SCHEMA = '${_db}' ORDER BY DATA_LENGTH + INDEX_LENGTH DESC LIMIT 5" 2> /dev/null \
      | tr -cd '[:print:]\n')
    [ -n "${_rows}" ] || continue
    _body+="${_db}:"$'\n'"${_rows}"$'\n\n'
  done < <(printf '%s\n' "${_LIVE_DBS[@]}" | sort -t: -k1,1nr | awk -F: '!seen[$2]++' | head -n 10)
  [ -n "${_body}" ] || return 0
  printf '%s' "The largest tables of your live databases (the database server's estimates; \"free\" is room inside a table's file that removed rows left behind):

${_body}Rows you delete inside a site give their space back only after the table is rebuilt with OPTIMIZE TABLE. How to find what to remove, and how to rebuild a table:

  https://docs.boa.io/using/backups/database-space"
}

_send_notice_sql() {
  if [ "${_hostedSys}" != "YES" ]; then
    return 1  # Exit the function but continue the script
  fi
  _MODE=$1
  if [ "${_MODE}" = "DEV" ]; then
    _SQL_LIM=${_SQL_DEV_LIMIT}
    _SQL_NOW=${_SkipDtH}
  else
    _SQL_LIM=${_SQL_MIN_LIMIT}
    _SQL_NOW=${_SumDatH}
  fi
  _BCC_EMAIL="inbox@boa.io"
  _CLIENT_EMAIL=${_CLIENT_EMAIL//\\\@/\@}
  _client_mail_hold "${_CLIENT_EMAIL}" || return 1
  _TOP_SECTION=""
  [ "${_MODE}" = "LIVE" ] && _TOP_SECTION="$(_sql_top_section)"
  [ -n "${_TOP_SECTION}" ] && _TOP_SECTION="${_TOP_SECTION}"$'\n\n'
  _MAIL_SENT=NO
  _MAILX_TEST=$(s-nail -V 2>&1)
  if [[ "${_MAILX_TEST}" =~ "built for Linux" ]]; then
  cat <<EOF | s-nail -b ${_BCC_EMAIL} \
    -s "NOTICE: Your ${_MODE} DB Usage on [${_THIS_U}] is too high: ${_SQL_NOW} MB${_MAIL_HOLD_SFX}" ${_MAIL_HOLD_RCPT} \
    && _MAIL_SENT=YES
Hello,

You are using more resources than allocated in your subscription. You have currently ${_CLIENT_CORES} Ægir ${_CLIENT_OPTION} ${_ENGINE_NR}.

Your allowed databases space for ${_MODE} sites is ${_SQL_LIM} MB, but you are currently using ${_SQL_NOW} MB of databases space.

Please reduce your usage by deleting no longer used sites, or purchase enough Ægir Engines to cover your current usage.

${_TOP_SECTION}You can purchase more Ægir Engines easily online:

  https://omega8.cc/pricing

To qualify as DEV/TEST with separate usage limits as specified in your subscription, the site should have in its main name a special keyword with ==two dots== on ==both sides== like this:

  .dev.
  .devel.
  .temp.
  .tmp.
  .temporary.
  .test.
  .testing.
  .stage.
  .staging.

For example, a site with main name: abc.test.foo.com is by default excluded from your allocated databases limits for LIVE sites.

However, if we discover that anyone is using this method to hide real usage via listed keywords in the main site name and adding live domain(s) as aliases, such account will be suspended without any warning.

--
This email has been sent by your Ægir resources usage daily monitor.

EOF
  fi
  if [ "${_MAIL_SENT}" = "YES" ]; then
    echo "INFO: Notice sent to ${_MAIL_HOLD_RCPT}${_MAIL_HOLD_SFX} [${_THIS_U}]: OK"
    [ "${_THIS_MODE}" = "verbose" ] && echo "INFO: Notice Your DB Usage sent to ${_MAIL_HOLD_RCPT}${_MAIL_HOLD_SFX} [${_THIS_U}]: OK" >> "${_uLogFil}"
  else
    echo "ALRT: Notice NOT sent to ${_MAIL_HOLD_RCPT}${_MAIL_HOLD_SFX} [${_THIS_U}] (s-nail unavailable or send failed)"
    [ "${_THIS_MODE}" = "verbose" ] && echo "ALRT: Notice Your DB Usage NOT sent to ${_MAIL_HOLD_RCPT}${_MAIL_HOLD_SFX} [${_THIS_U}]" >> "${_uLogFil}"
  fi
}

_send_notice_disk() {
  if [ "${_hostedSys}" != "YES" ]; then
    return 1  # Exit the function but continue the script
  fi
  _BCC_EMAIL="inbox@boa.io"
  _CLIENT_EMAIL=${_CLIENT_EMAIL//\\\@/\@}
  _client_mail_hold "${_CLIENT_EMAIL}" || return 1
  _MAIL_SENT=NO
  _MAILX_TEST=$(s-nail -V 2>&1)
  if [[ "${_MAILX_TEST}" =~ "built for Linux" ]]; then
  cat <<EOF | s-nail -b ${_BCC_EMAIL} \
    -s "NOTICE: Your Disk Usage on [${_THIS_U}] is too high${_MAIL_HOLD_SFX}" ${_MAIL_HOLD_RCPT} \
    && _MAIL_SENT=YES
Hello,

You are using more resources than allocated in your subscription. You have currently ${_CLIENT_CORES} Ægir ${_CLIENT_OPTION} ${_ENGINE_NR}.

Your allowed disk space is ${_DSK_MIN_LIMIT} MB. You are currently using ${_TotSizH} MB of disk space.

Please reduce your usage by deleting old backups, files, and no longer used sites, or purchase enough Ægir Engines to cover your current usage.

You can purchase more Ægir Engines easily online:

  https://omega8.cc/buy

Note that unlike with database space limits, for files related disk space we count all your sites, including also all DEV/TEST sites, if they exist, even if they are marked as disabled in your Ægir control panel.

The files of a deleted site are kept aside for safety in your account, under static/files/.archived, and they keep counting here until that archive is pruned. Ask our support team to prune it once you no longer need those copies.

--
This email has been sent by your Ægir resources usage daily monitor.

EOF
  fi
  if [ "${_MAIL_SENT}" = "YES" ]; then
    echo "INFO: Notice sent to ${_MAIL_HOLD_RCPT}${_MAIL_HOLD_SFX} [${_THIS_U}]: OK"
    [ "${_THIS_MODE}" = "verbose" ] && echo "INFO: Notice Your Disk Usage sent to ${_MAIL_HOLD_RCPT}${_MAIL_HOLD_SFX} [${_THIS_U}]: OK" >> "${_uLogFil}"
  else
    echo "ALRT: Notice NOT sent to ${_MAIL_HOLD_RCPT}${_MAIL_HOLD_SFX} [${_THIS_U}] (s-nail unavailable or send failed)"
    [ "${_THIS_MODE}" = "verbose" ] && echo "ALRT: Notice Your Disk Usage NOT sent to ${_MAIL_HOLD_RCPT}${_MAIL_HOLD_SFX} [${_THIS_U}]" >> "${_uLogFil}"
  fi
}


_check_limits() {
  _SQL_MIN_LIMIT=0
  _SQL_MAX_LIMIT=0
  _SQL_DEV_LIMIT=0
  _DSK_MIN_LIMIT=0
  _DSK_MAX_LIMIT=0
  _DSK_CLU_LIMIT=1
  _read_account_data
  if [ "${_CLIENT_OPTION}" = "MONSTER" ] || [ "${_CLIENT_OPTION}" = "CLUSTER" ]; then
    _CLIENT_OPTION=MONSTER
    if [ -z "${_DSK_CLU_LIMIT}" ]; then
      _DSK_CLU_LIMIT=1
    fi
    _SQL_MIN_LIMIT=102400
    _DSK_MIN_LIMIT=409600
    _DSK_MAX_LIMIT=430080
    _SQL_DEV_EXTRA=2
    _SQL_MAX_LIMIT=$(( _SQL_MIN_LIMIT + 2048 ))
    _DSK_MIN_LIMIT=$(( _DSK_MIN_LIMIT *= _DSK_CLU_LIMIT ))
    _DSK_MAX_LIMIT=$(( _DSK_MAX_LIMIT *= _DSK_CLU_LIMIT ))
  elif [ "${_CLIENT_OPTION}" = "ULTRA" ]; then
    if [ -z "${_DSK_CLU_LIMIT}" ]; then
      _DSK_CLU_LIMIT=1
    fi
    _SQL_MIN_LIMIT=51200
    _DSK_MIN_LIMIT=409600
    _DSK_MAX_LIMIT=430080
    _SQL_DEV_EXTRA=2
    _SQL_MAX_LIMIT=$(( _SQL_MIN_LIMIT + 2048 ))
    _DSK_MIN_LIMIT=$(( _DSK_MIN_LIMIT *= _DSK_CLU_LIMIT ))
    _DSK_MAX_LIMIT=$(( _DSK_MAX_LIMIT *= _DSK_CLU_LIMIT ))
  elif [ "${_CLIENT_OPTION}" = "PHANTOM" ]; then
    if [ -z "${_DSK_CLU_LIMIT}" ]; then
      _DSK_CLU_LIMIT=1
    fi
    _SQL_MIN_LIMIT=20480
    _DSK_MIN_LIMIT=409600
    _DSK_MAX_LIMIT=430080
    _SQL_DEV_EXTRA=2
    _SQL_MAX_LIMIT=$(( _SQL_MIN_LIMIT + 2048 ))
    _DSK_MIN_LIMIT=$(( _DSK_MIN_LIMIT *= _DSK_CLU_LIMIT ))
    _DSK_MAX_LIMIT=$(( _DSK_MAX_LIMIT *= _DSK_CLU_LIMIT ))
  elif [ "${_CLIENT_OPTION}" = "POWER" ]; then
    _SQL_MIN_LIMIT=10240
    _DSK_MIN_LIMIT=204800
    _SQL_DEV_EXTRA=2
    _SQL_MAX_LIMIT=$(( _SQL_MIN_LIMIT + 1024 ))
    _DSK_MAX_LIMIT=$(( _DSK_MIN_LIMIT + 2560 ))
  elif [ "${_CLIENT_OPTION}" = "AERO" ]; then
    _SQL_MIN_LIMIT=5120
    _DSK_MIN_LIMIT=102400
    _SQL_DEV_EXTRA=2
    _SQL_MAX_LIMIT=$(( _SQL_MIN_LIMIT + 1024 ))
    _DSK_MAX_LIMIT=$(( _DSK_MIN_LIMIT + 2560 ))
  elif [ "${_CLIENT_OPTION}" = "AGAIN" ]; then
    _SQL_MIN_LIMIT=40960
    _DSK_MIN_LIMIT=409600
    _SQL_DEV_EXTRA=0
    _SQL_MAX_LIMIT=$(( _SQL_MIN_LIMIT + 512 ))
    _DSK_MAX_LIMIT=$(( _DSK_MIN_LIMIT + 1280 ))
  elif [ "${_CLIENT_OPTION}" = "HEADSPACE" ]; then
    _SQL_MIN_LIMIT=20480
    _DSK_MIN_LIMIT=204800
    _SQL_DEV_EXTRA=0
    _SQL_MAX_LIMIT=$(( _SQL_MIN_LIMIT + 512 ))
    _DSK_MAX_LIMIT=$(( _DSK_MIN_LIMIT + 1280 ))
  elif [ "${_CLIENT_OPTION}" = "QUIET" ]; then
    _SQL_MIN_LIMIT=10240
    _DSK_MIN_LIMIT=102400
    _SQL_DEV_EXTRA=0
    _SQL_MAX_LIMIT=$(( _SQL_MIN_LIMIT + 512 ))
    _DSK_MAX_LIMIT=$(( _DSK_MIN_LIMIT + 1280 ))
  elif [ "${_CLIENT_OPTION}" = "EDGE" ] \
    || [ "${_CLIENT_OPTION}" = "SSD" ] \
    || [ "${_CLIENT_OPTION}" = "CLASSIC" ]; then
    _CLIENT_OPTION=EDGE
    _SQL_MIN_LIMIT=2048
    _DSK_MIN_LIMIT=61440
    _SQL_DEV_EXTRA=2
    _SQL_MAX_LIMIT=$(( _SQL_MIN_LIMIT + 512 ))
    _DSK_MAX_LIMIT=$(( _DSK_MIN_LIMIT + 1280 ))
  elif [ "${_CLIENT_OPTION}" = "MINI" ]; then
    _SQL_MIN_LIMIT=2048
    _DSK_MIN_LIMIT=30720
    _SQL_DEV_EXTRA=1
    _SQL_MAX_LIMIT=$(( _SQL_MIN_LIMIT + 512 ))
    _DSK_MAX_LIMIT=$(( _DSK_MIN_LIMIT + 1280 ))
  elif [ "${_CLIENT_OPTION}" = "MICRO" ]; then
    _SQL_MIN_LIMIT=1024
    _DSK_MIN_LIMIT=10240
    _SQL_DEV_EXTRA=1
    _SQL_MAX_LIMIT=$(( _SQL_MIN_LIMIT + 256 ))
    _DSK_MAX_LIMIT=$(( _DSK_MIN_LIMIT + 640 ))
  else
    _SQL_MIN_LIMIT=1024
    _DSK_MIN_LIMIT=15360
    _SQL_DEV_EXTRA=1
    _SQL_MAX_LIMIT=$(( _SQL_MIN_LIMIT + 256 ))
    _DSK_MAX_LIMIT=$(( _DSK_MIN_LIMIT + 640 ))
  fi
  _SQL_MIN_LIMIT=$(( _SQL_MIN_LIMIT *= _CLIENT_CORES ))
  _DSK_MIN_LIMIT=$(( _DSK_MIN_LIMIT *= _CLIENT_CORES ))
  _SQL_MAX_LIMIT=$(( _SQL_MAX_LIMIT *= _CLIENT_CORES ))
  _DSK_MAX_LIMIT=$(( _DSK_MAX_LIMIT *= _CLIENT_CORES ))
  # The dev/test allowance is the plan's factor of the live allowance, which
  # already carries the engine count above; the factor is 0 on the plans
  # that have no dev/test allowance.
  _SQL_DEV_LIMIT=${_SQL_MIN_LIMIT}
  _SQL_DEV_LIMIT=$(( _SQL_DEV_LIMIT *= _SQL_DEV_EXTRA ))
  if [ ! -z "${_EXTRA_ENGINE}" ]; then
    # the kind _read_account_data read from root's files (_uXtra), never
    # a name the account put in its log/
    case "${_uXtra:-}" in
      edge)
        _SQL_ADD_LIMIT=2048
        _DSK_ADD_LIMIT=61440
        ;;
      aero)
        _SQL_ADD_LIMIT=5120
        _DSK_ADD_LIMIT=102400
        ;;
      power)
        _SQL_ADD_LIMIT=10240
        _DSK_ADD_LIMIT=204800
        ;;
    esac
    _SQL_ADD_LIMIT=$(( _SQL_ADD_LIMIT *= _EXTRA_ENGINE ))
    _DSK_ADD_LIMIT=$(( _DSK_ADD_LIMIT *= _EXTRA_ENGINE ))
    _SQL_MIN_LIMIT=$(( _SQL_MIN_LIMIT + _SQL_ADD_LIMIT ))
    _DSK_MIN_LIMIT=$(( _DSK_MIN_LIMIT + _DSK_ADD_LIMIT ))
    _SQL_MAX_LIMIT=$(( _SQL_MAX_LIMIT + _SQL_ADD_LIMIT ))
    _DSK_MAX_LIMIT=$(( _DSK_MAX_LIMIT + _DSK_ADD_LIMIT ))
    echo _EXTRA_ENGINE is ${_EXTRA_ENGINE}
  fi
  echo _CLIENT_CORES is ${_CLIENT_CORES}
  echo _SQL_MIN_LIMIT is ${_SQL_MIN_LIMIT}
  echo _SQL_MAX_LIMIT is ${_SQL_MAX_LIMIT}
  echo _SQL_DEV_LIMIT is ${_SQL_DEV_LIMIT}
  echo _DSK_MIN_LIMIT is ${_DSK_MIN_LIMIT}
  echo _DSK_MAX_LIMIT is ${_DSK_MAX_LIMIT}

  if [ "${_THIS_MODE}" = "verbose" ]; then
    echo "  SQL Usage Limit for Production Sites is ${_SQL_MIN_LIMIT} MB" >> "${_uLogFil}"
    echo "  SQL Usage Limit for Dev/Test Sites is ${_SQL_DEV_LIMIT} MB" >> "${_uLogFil}"
    echo "  Disk Usage Limit for Files and Solr is ${_DSK_MIN_LIMIT} MB" >> "${_uLogFil}"
    echo " " >> "${_uLogFil}"
  fi

  if [ "${_SumDatH}" -gt "${_SQL_MAX_LIMIT}" ]; then
    if [ -z "${_uHeld:-}" ]; then
      if [ "${_THIS_MODE}" = "verbose" ]; then
        _send_notice_sql "LIVE"
      fi
    fi
    echo SQL Usage for ${_THIS_U} above limits
    [ "${_THIS_MODE}" = "verbose" ] && echo "  SQL Usage for ${_THIS_U} above limits" >> "${_uLogFil}"
  elif [ "${_SkipDtH}" -gt "${_SQL_DEV_LIMIT}" ]; then
    if [ -z "${_uHeld:-}" ]; then
      if [ "${_THIS_MODE}" = "verbose" ]; then
        _send_notice_sql "DEV"
      fi
    fi
    echo SQL Usage for ${_THIS_U} above limits
    [ "${_THIS_MODE}" = "verbose" ] && echo "  SQL Usage for ${_THIS_U} above limits" >> "${_uLogFil}"
  else
    echo SQL Usage for ${_THIS_U} below limits
    [ "${_THIS_MODE}" = "verbose" ] && echo "  SQL Usage for ${_THIS_U} below limits" >> "${_uLogFil}"
  fi
  if [ "${_TotSizH}" -gt "${_DSK_MAX_LIMIT}" ]; then
    if [ -z "${_uHeld:-}" ]; then
      if [ "${_THIS_MODE}" = "verbose" ]; then
        _send_notice_disk
      fi
    fi
    echo Disk Usage for ${_THIS_U} above limits
    [ "${_THIS_MODE}" = "verbose" ] && echo "  Disk Usage for ${_THIS_U} above limits" >> "${_uLogFil}"
  else
    echo Disk Usage for ${_THIS_U} below limits
    [ "${_THIS_MODE}" = "verbose" ] && echo "  Disk Usage for ${_THIS_U} below limits" >> "${_uLogFil}"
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

_get_load() {
  read -r _one _five _rest <<< "$(cat /proc/loadavg)"
  _O_LOAD=$(awk -v _load_value="${_one}" -v _cpus="${_CPU_NR}" 'BEGIN { printf "%.1f", (_load_value / _cpus) * 100 }')
}

# Defaults before the cnf source below so the cnf value wins; the
# variable is the supported switch, the marker stays honoured for
# one release while fleets converge.
_DEBUG_EMAIL=NO

_load_control() {
  # shellcheck disable=SC1091
  [ -e "/root/.barracuda.cnf" ] && source /root/.barracuda.cnf
  : "${_CPU_TASK_RATIO:=3.1}"
  _CPU_TASK_RATIO="$(_sanitize_number "${_CPU_TASK_RATIO}")"
  _O_LOAD_MAX=$(echo "${_CPU_TASK_RATIO} * 100" | bc -l)
  _get_load
}

_sub_count_usr_home() {
  if [ -e "$1" ]; then
    _HqmSiz=$(du -s $1 2>/dev/null)
    _HqmSiz=$(echo "${_HqmSiz}" \
      | cut -d'/' -f1 \
      | awk '{ print $1}' \
      | sed "s/[\/\s+]//g" 2>&1)
    _HxmSiz=$(( _HxmSiz + _HqmSiz ))
    ### echo $1 disk usage is $_HqmSiz
    ### echo _HxmSiz total is $_HxmSiz
  fi
}

_usage_action() {
  local _THIS_HM_ALI
  for _usEr in `find /data/disk/ -maxdepth 1 -mindepth 1 | sort`; do
    _count_cpu
    _load_control
    # An Octopus account by its vhost.d, or by root's own cnf for it: config/
    # is oN's, so a vhost.d renamed or swapped for a link takes no account
    # off the count, and its report row says so (_uVhosts).
    if [ -e "${_usEr}/config/server_master/nginx/vhost.d" ] \
      || [ -f "/root/.${_usEr##*/}.octopus.cnf" ]; then
      if (( $(echo "${_O_LOAD} < ${_O_LOAD_MAX}" | bc -l) )); then
        _HomSiz=0
        _HqmSiz=0
        _HxmSiz=0
        _SkipDt=0
        _SumDat=0
        _LIVE_DBS=()
        _SumDir=0
        _TotSiz=0
        _THIS_U=$(echo ${_usEr} | cut -d'/' -f4 | awk '{ print $1}' 2>&1)
        _hmHeld=NO
        if [ -s /etc/boa/control/instgrp-web-arm.ready.txt ] \
          && _a2b_import_unfinished "${_THIS_U}"; then
          _hmHeld=YES
          echo "NOTE: ${_THIS_U}: an aegir2boa db-import is unfinished; no footer or cache clear on its half-made panel"
        fi
        _usage_hold_word
        _uLogDir="${_usEr}/static/usage"
        _uLogFil=/dev/null
        # static/ is tenant-writable (02775, no sticky), so the usage directory
        # name can be replaced with a symlink, before the check or at any
        # moment after it. Strip a planted link inside the real static/ and
        # use only a real directory root owns; the report itself is written
        # to root's own temp file and put there once the account is counted
        # (_usage_log_put). Fail closed to /dev/null rather than write
        # somewhere unverified.
        if _usage_in_real_dir "${_usEr}/static" _usage_log_dir_here; then
          _uLogFil=$(mktemp 2> /dev/null) || _uLogFil=/dev/null
        else
          echo "INFO: Usage log dir ${_uLogDir} is not a root-owned directory -- not writing a report"
        fi
        _usage_stores
        _THIS_HM_ALI=$(_usage_read_in "${_usEr}/.drush" hostmaster.alias.drushrc.php)
        _THIS_HM_SITE=$(printf '%s\n' "${_THIS_HM_ALI}" \
          | grep "site_path'" \
          | cut -d: -f2 \
          | awk '{ print $3}' \
          | sed "s/[\,']//g" 2>&1)
        _THIS_HM_PLR=$(printf '%s\n' "${_THIS_HM_ALI}" \
          | grep "root'" \
          | cut -d: -f2 \
          | awk '{ print $3}' \
          | sed "s/[\,']//g" 2>&1)
        # .drush/ and config/ are oN's: a hostmaster alias naming no site, or
        # a vhost.d that is not a real directory, leaves the account counted
        # and reported, its row tagged; only the panel's own writes (the
        # footer and its cache) need the panel
        _uPanel=YES
        { [ -n "${_THIS_HM_SITE}" ] && [ -e "${_THIS_HM_SITE}" ]; } || _uPanel=NO
        _uVhosts=
        _usage_in_real_dir "${_usEr}/config/server_master/nginx/vhost.d" true \
          || _uVhosts=missing
        echo load is ${_O_LOAD} while maxload is ${_O_LOAD_MAX}
        echo "Counting User ${_usEr}"
        if [ "${_THIS_MODE}" = "verbose" ]; then
          cat << EOF > "${_uLogFil}"
Counting Usage for User ${_usEr} started on $(date)

Detailed usage per site is shown first and usage summary further below.

To qualify as DEV/TEST with separate usage limits as specified
in your subscription, the site should have in its main name
a special keyword with ==two dots== on ==both sides== like this:

  .dev.
  .devel.
  .temp.
  .tmp.
  .temporary.
  .test.
  .testing.
  .stage.
  .staging.

For example, a site with main name: abc.test.foo.com is by default
excluded from your allocated databases limits for LIVE sites.

Note that unlike with database space limits, for files related disk space
we count all your sites, including also all DEV/TEST sites, if they exist,
even if they are marked as disabled in your Ægir control panel.

  _DirSize is the site files usage in kB
  _DatSize is the site database usage in kB
  The optional =skip= at the end of line identifies DEV/TEST site

EOF
        fi
        _usage_count
        if [ -d "/home/${_THIS_U}.ftp" ]; then
          for _uH in `find /home/${_THIS_U}.* -maxdepth 0 -mindepth 0 | sort`; do
            if [ -d "${_uH}" ]; then
              _sub_count_usr_home ${_uH}
            fi
          done
          for _uR in `find /var/solr9/data/oct.${_THIS_U}.* -maxdepth 0 -mindepth 0 | sort`; do
            if [ -d "${_uR}" ]; then
              _sub_count_usr_home ${_uR}
            fi
          done
          for _uR in `find /var/solr7/data/oct.${_THIS_U}.* -maxdepth 0 -mindepth 0 | sort`; do
            if [ -d "${_uR}" ]; then
              _sub_count_usr_home ${_uR}
            fi
          done
          for _uO in `find /opt/solr4/${_THIS_U}.* -maxdepth 0 -mindepth 0 | sort`; do
            if [ -d "${_uO}" ]; then
              _sub_count_usr_home ${_uO}
            fi
          done
        fi
        # the account's tree without following any link, plus its own
        # relocated stores (_usage_stores); du counts a store reached twice
        # once
        _HomSiz=$(du -s -c -- "${_usEr}" "${_uStores[@]}" 2>/dev/null | tail -n 1)
        _HomSiz=$(echo "${_HomSiz}" \
          | cut -d'/' -f1 \
          | awk '{ print $1}' \
          | sed "s/[\/\s+]//g" 2>&1)

        _TotSiz=$(( _HomSiz + _HxmSiz ))

        _TotSizH=$(echo "scale=0; ${_TotSiz}/1024" | bc 2>&1)
        _SumDirH=$(echo "scale=0; ${_SumDir}/1024" | bc 2>&1)
        _SumDatH=$(echo "scale=0; ${_SumDat}/1024" | bc 2>&1)
        _SkipDtH=$(echo "scale=0; ${_SkipDt}/1024" | bc 2>&1)

        echo _TotSiz is ${_TotSiz} kB or ${_TotSizH} MB
        echo _SumDir is ${_SumDir} kB or ${_SumDirH} MB
        echo _SumDat is ${_SumDat} kB or ${_SumDatH} MB
        echo _SkipDt is ${_SkipDt} kB or ${_SkipDtH} MB

        if [ "${_THIS_MODE}" = "verbose" ]; then
          cat << EOF >> "${_uLogFil}"

  LiveDb Database Space Used is ${_SumDat} kB or ${_SumDatH} MB
  DevDb Database Space Used is ${_SkipDt} kB or ${_SkipDtH} MB
  Total Disk Space (Files and Solr) Used is ${_TotSiz} kB or ${_TotSizH} MB

EOF
        fi

        _if_hosted_sys
        # Every account counted is checked against its limits and has its
        # row, unless root's own marker says it relays to another box. A
        # self-hosted box's footer is cleared again once the row is written.
        _check_limits
        if [ "${_uPanel}" = "YES" ]; then
          _usage_hm "variable-set --always-set site_footer 'Usage on ${_DATE} \
            | Files <strong>${_TotSizH}</strong> MB \
            | LiveDb <strong>${_SumDatH}</strong> MB \
            | DevDb <strong>${_SkipDtH}</strong> MB \
            | <strong>${_CLIENT_CORES}</strong> \
            ${_CLIENT_OPTION} ${_ENGINE_NR} \
            | CLI <strong>${_CLIENT_CLI}</strong> \
            | FPM <strong>${_CLIENT_FPM}</strong>'"
        fi
        if [ "${_uHeld:-}" != "relay" ]; then
          _eMail=${_CLIENT_EMAIL//\\\@/\@}
          # the panel's host name, one per report line: nothing else the
          # account wrote into domain.txt reaches the operator's report
          _AegirUrl=$(_usage_read_in "${_usEr}/log" domain.txt | head -n 1 \
            | tr -d '\r\t ')
          [[ "${_AegirUrl}" =~ ^[A-Za-z0-9.-]+$ ]] || _AegirUrl=
          if [ "${_TotSizH}" -gt "${_DSK_MAX_LIMIT}" ]; then
            _Files="!x!FilesAll"
          else
            _Files="FilesAll"
          fi
          if [ "${_SumDatH}" -gt "${_SQL_MAX_LIMIT}" ]; then
            _DbsL="!x!DbsLive"
          else
            _DbsL="DbsLive"
          fi
          if [ "${_SkipDtH}" -gt "${_SQL_DEV_LIMIT}" ]; then
            _DbsD="!x!DbsDev"
          else
            _DbsD="DbsDev"
          fi
          if [ "${_THIS_MODE}" = "verbose" ] || [ -z "${_THIS_MODE}" ]; then
            _LOG_FILE="usage-latest-verbose.log"
          elif [ "${_THIS_MODE}" = "silent" ]; then
            _LOG_FILE="usage-latest-silent.log"
          fi
          # what the operator should know about the row, before any Held
          # word: an in-house address in root's email.txt, a panel or a
          # vhost.d the pass could not find, plan values from root's cnf or
          # plan files that were not root's
          _uTags=
          [ "${_DEV_EXC}" = "YES" ] && _uTags="${_uTags},Exempt:in-house"
          [ "${_uPanel}" = "YES" ] || _uTags="${_uTags},Panel:missing"
          [ -n "${_uVhosts}" ] && _uTags="${_uTags},Vhosts:${_uVhosts}"
          [ -n "${_uPlan:-}" ] && _uTags="${_uTags},Plan:${_uPlan}"
          echo "${_AegirUrl},${_Files}:${_TotSizH},${_DbsL}:${_SumDatH},${_DbsD}:${_SkipDtH},${_eMail},Subs:${_CLIENT_OPTION}:${_CLIENT_CORES},${_THIS_U}${_uTags}${_uHeld:+,Held:${_uHeld}}" >> /var/log/boa/usage/${_LOG_FILE}
        fi
        if [ "${_uPanel}" = "YES" ]; then
          if [ "${_hostedSys}" != "YES" ]; then
            _usage_hm "variable-set --always-set site_footer ''"
          fi
          _usage_hm "cache-clear all"
        fi
        echo "Done for ${_usEr}"
        [ "${_THIS_MODE}" = "verbose" ] && echo " " >> "${_uLogFil}"
        [ "${_THIS_MODE}" = "verbose" ] && echo "Counting Usage for User ${_usEr} completed on $(date)" >> "${_uLogFil}"
        _usage_log_put
      else
        echo "load is ${_O_LOAD} while maxload is ${_O_LOAD_MAX}"
        echo "...we have to wait..."
      fi
      echo
      echo
    fi
  done
}

# Dated logs of earlier months go into MM-YYYY subdirectories, the layout
# /var/log/boa/daily uses, so the top level holds the current month only.
# Nothing is deleted. The month is the one in the file name
# (usage-YYMMDD-HHMMSS.log), which a copy to another box keeps, not the
# file's mtime; usage-latest-*.log carry no date and stay where their
# readers look. Safe to run on every pass and from two passes at once.
_usage_archive_old_logs() {
  local _logDir="/var/log/boa/usage"
  local _curYM _f _d _sub
  [ -d "${_logDir}" ] || return 0
  _curYM=$(date +%y%m)
  for _f in "${_logDir}"/usage-[0-9]*.log; do
    [ -f "${_f}" ] && [ ! -L "${_f}" ] || continue
    _d=${_f##*/usage-}
    _d=${_d%%-*}
    [[ "${_d}" =~ ^[0-9]{2}(0[1-9]|1[0-2])[0-9]{2}$ ]] || continue
    [ "${_d:0:4}" = "${_curYM}" ] && continue
    _sub="${_logDir}/${_d:2:2}-20${_d:0:2}"
    [ -L "${_sub}" ] && continue
    [ -d "${_sub}" ] || mkdir "${_sub}" 2> /dev/null
    [ -d "${_sub}" ] && mv -f -- "${_f}" "${_sub}/" 2> /dev/null
  done
  return 0
}

###--------------------###
echo "INFO: Starting usage monitoring on $(date)"
_NOW=$(date +%y%m%d-%H%M%S)
_NOW=${_NOW//[^0-9-]/}
_DATE=$(date)
# A test, not ||: tr exits 0 on an empty /etc/hostname
_hName="$(cat /etc/hostname 2>/dev/null | tr -d '\n')"
[ -n "${_hName}" ] || _hName="$(hostname -f 2>/dev/null)"
mkdir -p /var/log/boa/usage
if [ "${1}" = "verbose" ] || [ -z "${1}" ]; then
  _THIS_MODE="verbose"
  rm -f /var/log/boa/usage/usage-latest-verbose.log
elif [ "${1}" = "silent" ]; then
  _THIS_MODE="silent"
  rm -f /var/log/boa/usage/usage-latest-silent.log
fi
_usage_action >/var/log/boa/usage/usage-${_NOW}.log 2>&1
_usage_archive_old_logs
echo "INFO: Completing usage monitoring on $(date)"
exit 0

