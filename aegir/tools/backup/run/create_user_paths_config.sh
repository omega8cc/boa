#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec
export _sPid="f55"

# Log file for escape attempts and validation issues
_VALIDATION_LOG_FILE="/var/log/backup_validation_issues.log"
# An account's directive file is a handful of lines: read up to this many,
# and stop after this many refusals, each cap logged once by line number
_MAX_DIRECTIVE_LINES=500
_MAX_INVALID_LINES=20
_RUN_LOCK_FILE="/run/create_user_paths_config.lock"

_check_root() {
  if [ "$(id -u)" -eq 0 ]; then
    # shellcheck disable=SC1091
    [ -e "/root/.barracuda.cnf" ] && source /root/.barracuda.cnf
  fi
}
_check_root

###
### Load + normalize _INCIDENT_REPORT
###
### Legacy values:
###   NO  becomes OFF (see below)
###   YES becomes MINI (see below)
###
### Current values:
###   OFF  == Total silence, no email alerts
###   ALL  == Very noisy, good for debugging
###   MINI == Only the most important alerts (default)
###   CRIT == Only critical if _lvl=ALERT
###
_normalize_incident_report() {
  : "${_INCIDENT_REPORT:=MINI}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT^^}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT//[^A-Z]/}"
  ###
  ### Map legacy + validate
  ###
  case "${_INCIDENT_REPORT}" in
    NO)   _INCIDENT_REPORT="OFF"  ;;
    YES)  _INCIDENT_REPORT="MINI" ;;
    OFF|ALL|MINI|CRIT) : ;;
    *)    _INCIDENT_REPORT="MINI" ;;
  esac
}
_normalize_incident_report

# One run at a time: clear.sh starts this writer on every tick and two of its
# cron schedules can start in the same second; a second copy would rebuild
# and rewrite the same files under the first.
_take_run_lock() {
  exec 9> "${_RUN_LOCK_FILE}"
  flock -n 9
}
if ! _take_run_lock; then
  echo "Another paths configuration run is live; nothing to do."
  exit 0
fi

# An account owns /data/disk/<oN>, so it can rename root's remote_backups
# there and put a directory or a link of its own in its place, and through
# its .ftp login it owns static/control. Root reads and writes there only
# inside the real directory: in remote_backups and paths only when root alone
# can write them, the account's config files read without following a link
# or blocking on a FIFO. _acct_in_real_dir and _acct_read_here are copies of
# the helpers in lib/functions/helper.sh.inc, _root_only of the one in
# multiback.
#
# Run "$@" inside the real directory $1: below /data/disk and /home every name
# on the path must be a real directory; once entered, ./name stays there
# whatever is swapped.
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
# ./$1 in the current (pinned) directory: never through a link, never blocked
# on a FIFO, at most 1 MiB. Empty for anything else.
_acct_read_here() {
  timeout 10 dd if="./${1}" iflag=nofollow,nonblock,fullblock \
    bs=1048576 count=1 status=none 2> /dev/null
}
# ./$1 in the current (pinned) directory is a regular file, not a link.
_acct_is_file_here() {
  [ -f "./${1}" ] && [ ! -L "./${1}" ]
}
# ./$1 read as _acct_read_here reads it, only when it is a regular file (what
# [ -f ] accepted before); fails otherwise.
_acct_read_file_here() {
  _acct_is_file_here "${1}" || return 1
  _acct_read_here "${1}"
}
# The account's four directive files as root sees them in the current
# (pinned) config directory: one line a name, with the file's mtime and size
# when it is a regular file, `-` otherwise. Nothing is read through a link,
# and no content is read at all; the paths file is built again whenever this
# differs from what the last build recorded.
_acct_directives_state_here() {
  local _n
  for _n in include.txt exclude.txt include_regexp.txt exclude_regexp.txt; do
    if _acct_is_file_here "${_n}"; then
      echo "${_n} $(stat -c '%Y %s' -- "./${_n}" 2> /dev/null)"
    else
      echo "${_n} -"
    fi
  done
}
# True when $1 is root's and no one else can write it: owned by root, not
# writable by others, group-writable only for group root.
_root_only() {
  local _s _u _g _m
  _s="$(stat -c '%u %g %a' -- "${1}" 2> /dev/null)" || return 1
  read -r _u _g _m <<< "${_s}"
  [ "${_u}" = 0 ] || return 1
  (( 0${_m} & 2 )) && return 1
  (( 0${_m} & 16 )) && [ "${_g}" != 0 ] && return 1
  return 0
}
# ./$1 in the current (pinned) directory with the content read from stdin,
# born with the mode $2 and handed to $3 (owner:group) when given: a fresh
# file created exclusively, then renamed over the name, so a link or a FIFO
# put at the name is replaced, never followed or opened. A file handed over
# is created, written, owned and moded through one handle opened
# O_EXCL|O_NOFOLLOW (_ACCT_PUT_PL, the read/write bits of $2 as the umask
# gave them), never chowned by name: the directory is the account's, and a
# hard link renamed over the temp name before a chown by name would hand the
# linked file over. Owner names are resolved to numbers first; an owner that
# does not resolve puts nothing.
_ACCT_PUT_PL='use Fcntl; my ($n, $u, $g, $m) = @ARGV; local $/; my $d = <STDIN>; sysopen(my $h, $n, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600) or exit 1; (print {$h} $d) or exit 1; chown($u, $g, $h) or exit 1; chmod(oct($m) & 0666, $h) or exit 1; close($h) or exit 1; exit 0'
_acct_put_stdin_here() {
  local _t="./.${1}.put.$$.${RANDOM}" _uid _gid
  if [ -n "${3}" ]; then
    _uid="${3%%:*}"
    _gid="${3#*:}"
    [[ "${_uid}" =~ ^[0-9]+$ ]] || _uid=$(id -u -- "${_uid}" 2> /dev/null)
    [[ "${_gid}" =~ ^[0-9]+$ ]] \
      || _gid=$(getent group "${_gid}" 2> /dev/null | cut -d: -f3)
    [[ "${_uid}" =~ ^[0-9]+$ && "${_gid}" =~ ^[0-9]+$ ]] || return 1
  fi
  rm -f -- "${_t}"
  if [ -n "${3}" ]; then
    if perl -e "${_ACCT_PUT_PL}" "${_t}" "${_uid}" "${_gid}" "${2}" \
      && mv -f -T -- "${_t}" "./${1}"; then
      return 0
    fi
  elif ( umask "$(printf '%03o' $(( 0777 & ~0${2} )))"
    dd of="${_t}" conv=excl status=none 2> /dev/null ); then
    mv -f -T -- "${_t}" "./${1}" && return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# ./$1 made in the current (pinned) directory unless the name is taken.
_acct_mkdir_here() {
  [ -e "./${1}" ] || [ -L "./${1}" ] || mkdir -- "./${1}"
}
# ./$1 made as _acct_mkdir_here makes it, only in a directory root alone can
# write.
_acct_root_mkdir_here() {
  _root_only . && _acct_mkdir_here "${1}"
}

# The passphrase, made only inside root's own real remote_backups. Returns 3
# when one is there already, 4 when it could not be made, 2 when the
# directory is not root's alone.
_user_secret_here() {
  local _s
  _root_only . || return 2
  [ -s ./.secret.txt ] && return 3
  _s="$(openssl rand -base64 32)" && [ -n "${_s}" ] || return 4
  printf '%s\n' "${_s}" | _acct_put_stdin_here .secret.txt 600 || return 4
  chattr +i ./.secret.txt
  return 0
}

# Function to generate passphrase for user level backups
_generate_user_secret_file() {
  local _user=$1
  local _secret_file="/data/disk/${_user}/remote_backups/.secret.txt"
  local _rc
  _acct_in_real_dir "/data/disk/${_user}/remote_backups" _user_secret_here
  _rc=$?
  if [ "${_rc}" = 0 ]; then
    echo "User secret file created at ${_secret_file} and made immutable."
  elif [ "${_rc}" = 3 ]; then
    echo "User secret file already exists at ${_secret_file}."
  elif [ "${_rc}" = 4 ]; then
    echo "User secret file could not be created at ${_secret_file}."
  else
    echo "User secret file not created at ${_secret_file}: not root's own directory."
  fi
}

# Function to log validation issues
_log_issue() {
  local _type=$1
  local _file=$2
  local _message=$3
  echo "[$(date)] Validation issue: [${_type}] in file: [${_file}] with error: ${_message}" >> "${_VALIDATION_LOG_FILE}"
}
# The log's length when this run started; _mail_validation_issues sends the
# lines added since, once, at the end of the run (incident reporting ALL).
_log_lines() {
  [ -f "${_VALIDATION_LOG_FILE}" ] && wc -l < "${_VALIDATION_LOG_FILE}" || echo 0
}
_VLOG_LINES_AT_START="$(_log_lines)"
_mail_validation_issues() {
  local _now
  [ -n "${_MY_EMAIL}" ] && [ "${_INCIDENT_REPORT}" = "ALL" ] || return 0
  _now="$(_log_lines)"
  [ "${_now}" -gt "${_VLOG_LINES_AT_START}" ] || return 0
  echo "[$(date)] Sending Backup Validation Alert to ${_MY_EMAIL}" >> "${_VALIDATION_LOG_FILE}"
  tail -n "+$((_VLOG_LINES_AT_START + 1))" "${_VALIDATION_LOG_FILE}" \
    | s-nail -s "Backup Validation Alert for [$(hostname)] on $(date)" "${_MY_EMAIL}"
}

# Function to validate and merge configuration files
# Appends to the output file -- the caller truncates it once per merge group,
# so a validated user file extends the default set instead of replacing it
# (README: user directives are merged with default system directives).
# Invalid lines are logged and skipped individually; valid lines still apply.
# Runs inside the pinned paths directory (see _user_paths_config_here): the
# output and root's own files are ./names there, the account's file (the one
# validated) is read inside its real directory, never through a link or
# from a FIFO.
# The -regexp patterns reach duplicity's regexp engine as written, and one
# it cannot compile ends the account's run with nothing backed up (duplicity
# 3.2 exits 30 on re.PatternError) instead of skipping the line. They are
# compiled by the interpreter duplicity runs under, one call per directive
# file; without duplicity (so without backups) or any python3, nothing is
# compiled and the shape check alone applies, as before.
_regexp_compiler() {
  local _dcy _py
  _dcy="$(readlink -f /usr/local/bin/duplicity 2> /dev/null)"
  _py="$(head -1 "${_dcy}" 2> /dev/null | tr -d '\r' | sed 's/^#!//; s/^[[:space:]]*//')"
  _py="${_py%% *}"
  if [ -n "${_py}" ] && [ -x "${_py}" ]; then
    echo "${_py}"
  else
    command -v python3 2> /dev/null
  fi
}

# stdin: one <line number><TAB><pattern> per line; stdout: the numbers whose
# pattern does not compile. The script is an argument, so stdin stays the data.
_uncompilable_lines() {
  local _py
  _py="$(_regexp_compiler)"
  [ -n "${_py}" ] || return 0
  "${_py}" -E -c '
import re, sys
for raw in sys.stdin:
    raw = raw.rstrip("\n")
    if not raw:
        continue
    n, _, pat = raw.partition("\t")
    try:
        re.compile(pat)
    except Exception:
        print(n)
' 2> /dev/null
}

_validate_and_merge_paths() {
  local _file=$1
  local _user=$2
  local _output_file=$3
  local _if_validate=$4
  local _invalid_paths_found=false
  local _body
  local _line_no=0
  local _invalid=0
  local _taken=() _taken_no=() _rgx_check=""
  if [ "${_if_validate}" = "YES" ]; then
    _body="$(_acct_in_real_dir "${_file%/*}" _acct_read_file_here "${_file##*/}")"
  else
    _body="$(cat "${_file}")"
  fi
  # Validation matches the whole line: directive, one space, one argument,
  # end of line, in a conservative character set -- merged lines are
  # flattened into a single duplicity command line, so every line must stay
  # exactly one directive plus one safe argument, with no whitespace inside
  # the argument. Regex metacharacters are accepted only after the -regexp
  # directives, whose argument may begin with the documented ^ anchor and
  # may regex-escape the FTP-home dot.
  local _bs='\\'
  local _path_shape="^--(include|exclude) /((data/disk/${_user}/static)|(home/${_user}[.]ftp))(/[A-Za-z0-9_.,+=@~/-]*)?$"
  local _rgx_shape="^--(include|exclude)-regexp \^?/((data/disk/${_user}/static)|(home/${_user}${_bs}?[.]ftp))(/[][A-Za-z0-9_.,+=@~/\^*?-]*)?$"

  while IFS= read -r _line || [ -n "${_line}" ]; do
    _line_no=$((_line_no + 1))
    if [ "${_if_validate}" = "YES" ]; then
      # A directive file is a handful of lines; both caps bound what one
      # account can make a run read, log and mail
      if [ "${_line_no}" -gt "${_MAX_DIRECTIVE_LINES}" ]; then
        _log_issue "${_user}" "${_file}" "More than ${_MAX_DIRECTIVE_LINES} lines; the rest of the file is ignored (line ${_line_no})"
        _invalid_paths_found=true
        break
      fi
      if [ "${_invalid}" -ge "${_MAX_INVALID_LINES}" ]; then
        _log_issue "${_user}" "${_file}" "More than ${_MAX_INVALID_LINES} invalid lines; the rest of the file is ignored (line ${_line_no})"
        break
      fi
    fi
    # Trim edge whitespace, including the CR of a CRLF-edited file -- a
    # cosmetic margin must not refuse an otherwise valid line
    _line="${_line#"${_line%%[![:space:]]*}"}"
    _line="${_line%"${_line##*[![:space:]]}"}"

    # Drop empty lines and comments -- the merged file is flattened into
    # duplicity arguments, so they must never reach it
    if [[ "${_line}" =~ ^[[:space:]]*(#|$) ]]; then
      continue
    fi

    if [ "${_if_validate}" = "YES" ]; then
      # The merged lines are written as one double-quoted value: a backslash
      # as the last character would escape its closing quote, and a doubled
      # backslash reads as one to the shell and as two to a literal reader.
      # Both refused by line number alone: the log is mailed, the line is
      # the account's.
      case "${_line}" in
        *\\)
          _log_issue "${_user}" "${_file}" "Invalid pattern: ends in a backslash (line ${_line_no})"
          _invalid_paths_found=true
          _invalid=$((_invalid + 1))
          continue
          ;;
        *\\\\*)
          _log_issue "${_user}" "${_file}" "Invalid pattern: contains a doubled backslash (line ${_line_no})"
          _invalid_paths_found=true
          _invalid=$((_invalid + 1))
          continue
          ;;
      esac
      # Validate directives
      if [[ "${_line}" =~ ^--(include|exclude|include-regexp|exclude-regexp) ]]; then
        if echo "${_line}" | grep -Eq "${_path_shape}"; then
          _taken+=("${_line}")
          _taken_no+=("${_line_no}")
        elif echo "${_line}" | grep -Eq "${_rgx_shape}"; then
          # held for the compile pass after the loop
          _taken+=("${_line}")
          _taken_no+=("${_line_no}")
          _rgx_check+="${_line_no}"$'\t'"${_line#* }"$'\n'
        else
          _log_issue "${_user}" "${_file}" "Invalid path (line ${_line_no})"
          _invalid_paths_found=true
          _invalid=$((_invalid + 1))
        fi
      else
        _log_issue "${_user}" "${_file}" "Invalid directive (line ${_line_no})"
        _invalid_paths_found=true
        _invalid=$((_invalid + 1))
      fi
    elif [ "${_if_validate}" = "NO" ]; then
      echo "${_line}" >> "${_output_file}"
    fi
  done <<< "${_body}"

  # The compile pass: one interpreter call for the file's -regexp lines, then
  # the accepted lines go out in their order, minus those that do not compile,
  # each refused by line number like the backslash rules
  if [ "${_if_validate}" = "YES" ] && [ "${#_taken[@]}" -gt 0 ]; then
    local _bad="" _i
    if [ -n "${_rgx_check}" ]; then
      _bad="$(printf '%s' "${_rgx_check}" | _uncompilable_lines)"
    fi
    for _i in "${!_taken[@]}"; do
      if [ -n "${_bad}" ] && grep -qx "${_taken_no[${_i}]}" <<< "${_bad}"; then
        _log_issue "${_user}" "${_file}" "Invalid pattern: does not compile (line ${_taken_no[${_i}]})"
        _invalid_paths_found=true
      else
        echo "${_taken[${_i}]}" >> "${_output_file}"
      fi
    done
  fi

  if [ "${_invalid_paths_found}" = true ]; then
    echo "Skipped invalid lines in '${_file}' for user '${_user}'."
  fi
}

# Function to append unique entries from source to target file
_append_unique_entries() {
  _source_file=$1
  _target_file=$2
  if [ -f "${_source_file}" ]; then
    grep -v -F -x -f "${_target_file}" "${_source_file}" >> "${_target_file}"
  fi
}

# The account's config file $1 is there as a regular file in the real config
# directory.
_control_file_present() {
  _acct_in_real_dir "${_user_control_dir}" _acct_is_file_here "${1}"
}

# YES when the account's paths file must be built: the serial changed (the
# caller found no marker), the file is missing, or the directive files differ
# from what the last build recorded. Reads the caller's _regen, _state and
# file names.
_user_paths_regen_needed() {
  [ "${_regen}" = "YES" ] && { echo YES; return 0; }
  [ -f "${_user_paths_file}" ] || { echo YES; return 0; }
  [ "${_state}" = "$(cat "${_directives_state_file}" 2> /dev/null)" ] || { echo YES; return 0; }
  echo NO
}

# Runs inside the real paths directory, pinned by _acct_in_real_dir, and only
# when it and remote_backups above it are root's alone: no account can put a
# name here, so the files root keeps here are read and written as ./names,
# never by a path the account can redirect.
_user_paths_config_here() {
  _root_only . && _root_only .. || return 1
  chown root:root .
  chmod 755 .

  # The directive files as root sees them now, read before anything is
  # written; a serial change (no marker) runs the one-time steps below and
  # builds the file, a changed directive file builds it alone.
  local _state _regen=NO
  _state="$(_acct_in_real_dir "${_user_control_dir}" _acct_directives_state_here)"

  if [ ! -f "${_user_ctrl_file}" ]; then
    _regen=YES

    ### Migrate legacy exclude/include files if present and merge unique entries

    # _include_list
    if [ -f "/root/.backboa.include" ]; then
      if [ ! -f "${_include_list}" ]; then
        cp "/root/.backboa.include" "${_include_list}"
      else
        _append_unique_entries "/root/.backboa.include" "${_include_list}"
      fi
    fi

    # _exclude_list
    if [ -f "/root/.backboa.exclude" ]; then
      if [ ! -f "${_exclude_list}" ]; then
        cp "/root/.backboa.exclude" "${_exclude_list}"
      else
        _append_unique_entries "/root/.backboa.exclude" "${_exclude_list}"
      fi
    else
      cat << EOF > "${_exclude_list}"
**files/advagg_css/**
**files/advagg_js/**
**files/css/**
**files/js/**
**private/temp/**
EOF
    fi

    ### Create default exclude/include files if they don't exist

    # _include_file: static-copies holds the static copies of the account's
    # retired sites, each with the last backup of its site
    if [ ! -f "${_include_ctrl_file}" ]; then
      cat << EOF > "${_include_file}"
--include /data/disk/${_user}/distro
--include /data/disk/${_user}/platforms
--include /data/disk/${_user}/static
--include /data/disk/${_user}/static-copies
--include /home/${_user}.ftp
EOF
      rm -f ./.backboa."${_user}".*.include.ctrl.file
      touch "${_include_ctrl_file}"
    fi

    # _exclude_file: the static copies come first and whole. The exclude list
    # drops the stylesheets and scripts a Drupal site builds again; nothing
    # builds a copy's again, and the first match decides.
    if [ ! -f "${_exclude_ctrl_file}" ]; then
      cat << EOF > "${_exclude_file}"
--include /data/disk/${_user}/static-copies
--exclude /data/disk/${_user}/.tmp
--exclude /data/disk/${_user}/clients
--exclude /data/disk/${_user}/static/restores
--exclude /data/disk/${_user}/static/tmp
--exclude /data/disk/${_user}/static/trash
--exclude /data/disk/${_user}/u
--exclude /data/disk/${_user}/undo
--exclude /home/${_user}.ftp/.tmp
--exclude /home/${_user}.ftp/backups
--exclude /home/${_user}.ftp/clients
--exclude /home/${_user}.ftp/platforms
--exclude /home/${_user}.ftp/static
EOF
      rm -f ./.backboa."${_user}".*.exclude.ctrl.file
      touch "${_exclude_ctrl_file}"
    fi
  fi

  if [ "$(_user_paths_regen_needed)" = "YES" ]; then

    # Cleanup for empty or not used include config files
    if ! _control_file_present include_regexp.txt; then
      [ -e "${_include_regexp_file}" ] && rm -f "${_include_regexp_file}"
      [ -e "${_merged_regexp_include_file}" ] && rm -f "${_merged_regexp_include_file}"
    fi

    # Cleanup for empty or not used exclude config files
    if ! _control_file_present exclude_regexp.txt; then
      [ -e "${_exclude_regexp_file}" ] && rm -f "${_exclude_regexp_file}"
      [ -e "${_merged_regexp_exclude_file}" ] && rm -f "${_merged_regexp_exclude_file}"
    fi

    # Validate and merge system and user-space include files
    # Each merged file starts fresh once per run; the passes below append
    > "${_merged_include_file}"
    _validate_and_merge_paths "${_include_file}" "${_user}" "${_merged_include_file}" NO
    if _control_file_present include.txt; then
      _validate_and_merge_paths "${_user_control_dir}/include.txt" "${_user}" "${_merged_include_file}" YES
    fi

    # Validate and merge system and user-space exclude files
    > "${_merged_exclude_file}"
    _validate_and_merge_paths "${_exclude_file}" "${_user}" "${_merged_exclude_file}" NO
    if _control_file_present exclude.txt; then
      _validate_and_merge_paths "${_user_control_dir}/exclude.txt" "${_user}" "${_merged_exclude_file}" YES
    fi

    # The account's regexp files, looked up once for both passes below
    local _ctl_irx=NO _ctl_erx=NO
    _control_file_present include_regexp.txt && _ctl_irx=YES
    _control_file_present exclude_regexp.txt && _ctl_erx=YES

    # Validate and merge regexp include files
    if [ -f "${_include_regexp_file}" ] || [ "${_ctl_irx}" = "YES" ]; then
      > "${_merged_regexp_include_file}"
    fi
    if [ -f "${_include_regexp_file}" ]; then
      _validate_and_merge_paths "${_include_regexp_file}" "${_user}" "${_merged_regexp_include_file}" NO
    fi
    if [ "${_ctl_irx}" = "YES" ]; then
      _validate_and_merge_paths "${_user_control_dir}/include_regexp.txt" "${_user}" "${_merged_regexp_include_file}" YES
    fi

    # Validate and merge regexp exclude files
    if [ -f "${_exclude_regexp_file}" ] || [ "${_ctl_erx}" = "YES" ]; then
      > "${_merged_regexp_exclude_file}"
    fi
    if [ -f "${_exclude_regexp_file}" ]; then
      _validate_and_merge_paths "${_exclude_regexp_file}" "${_user}" "${_merged_regexp_exclude_file}" NO
    fi
    if [ "${_ctl_erx}" = "YES" ]; then
      _validate_and_merge_paths "${_user_control_dir}/exclude_regexp.txt" "${_user}" "${_merged_regexp_exclude_file}" YES
    fi

    # Merge all include path directives into single file
    cat "${_merged_include_file}" > "${_merged_all_include_file}"
    # the regexp merged file exists only when a regexp directive file did
    [ -f "${_merged_regexp_include_file}" ] && cat "${_merged_regexp_include_file}" >> "${_merged_all_include_file}"

    # Merge all exclude path directives into single file
    cat "${_merged_exclude_file}" > "${_merged_all_exclude_file}"
    [ -f "${_merged_regexp_exclude_file}" ] && cat "${_merged_regexp_exclude_file}" >> "${_merged_all_exclude_file}"

    # Convert the include file contents to a single-line variable without extra backslashes and excessive whitespace
    local _MERGED_ALL_INCLUDE=$(cat "${_merged_all_include_file}" | tr '\n' ' ' | tr -s ' ' | sed 's/^ *//;s/ *$//')

    # Convert the exclude file contents to a single-line variable without extra backslashes and excessive whitespace
    local _MERGED_ALL_EXCLUDE=$(cat "${_merged_all_exclude_file}" | tr '\n' ' ' | tr -s ' ' | sed 's/^ *//;s/ *$//')

    # Create the final paths configuration file
    cat << EOF > "${_user_paths_file}.new"
_SOURCE=""
_USER_INCLUDE_PATHS="${_MERGED_ALL_INCLUDE}"
_USER_EXCLUDE_PATHS="${_MERGED_ALL_EXCLUDE}"
_INCLUDE_LIST="${_user_config_dir}/${_include_list#./}"
_EXCLUDE_LIST="${_user_config_dir}/${_exclude_list#./}"
EOF
    mv -f "${_user_paths_file}.new" "${_user_paths_file}"

    printf '%s\n' "${_state}" > "${_directives_state_file}"
    rm -f ./.backboa*paths.ctrl.file
    touch "${_user_ctrl_file}"
    echo "Paths configuration for '${_user}' created or updated at '${_user_config_dir}/${_user_paths_file#./}'."
  fi
  return 0
}

# Function to create or update a user's paths configuration file
_create_user_paths_config() {
  local _user=$1
  local _user_backup_dir="/data/disk/${_user}/remote_backups"
  local _user_config_dir="${_user_backup_dir}/paths"
  local _user_control_dir="/data/disk/${_user}/static/control/remote_backups/config"
  # Names in the paths directory, used only inside it
  local _include_list="./.backboa.${_user}.include.list"
  local _exclude_list="./.backboa.${_user}.exclude.list"
  local _include_file="./.backboa.${_user}.include.file"
  local _exclude_file="./.backboa.${_user}.exclude.file"
  local _include_regexp_file="./.backboa.${_user}.include_regexp.file"
  local _exclude_regexp_file="./.backboa.${_user}.exclude_regexp.file"
  local _merged_include_file="./.backboa.${_user}.include.merged.file"
  local _merged_exclude_file="./.backboa.${_user}.exclude.merged.file"
  local _merged_regexp_include_file="./.backboa.${_user}.include_regexp.merged.file"
  local _merged_regexp_exclude_file="./.backboa.${_user}.exclude_regexp.merged.file"
  local _user_ctrl_file="./.backboa.${_sPid}.paths.ctrl.file"
  local _directives_state_file="./.backboa.${_user}.directives.state"
  local _include_ctrl_file="./.backboa.${_user}.${_sPid}.include.ctrl.file"
  local _exclude_ctrl_file="./.backboa.${_user}.${_sPid}.exclude.ctrl.file"
  local _merged_all_include_file="./.backboa.${_user}.all.include.merged.file"
  local _merged_all_exclude_file="./.backboa.${_user}.all.exclude.merged.file"
  local _user_paths_file="./paths.txt"

  # Ensure user configuration directory exists and is owned by root: each
  # missing name is made inside its real parent, and nothing is done where
  # remote_backups is not root's own directory (the account can put one of
  # its own there, never make one root owns)
  _acct_in_real_dir "/data/disk/${_user}" _acct_mkdir_here remote_backups
  _acct_in_real_dir "${_user_backup_dir}" _acct_root_mkdir_here paths
  if ! _acct_in_real_dir "${_user_config_dir}" _user_paths_config_here; then
    echo "Skipped paths configuration for '${_user}': ${_user_config_dir} is not root's own directory."
  fi
}

# Generate paths configuration for each user
for _user_dir in /data/disk/*; do
  if [ -d "${_user_dir}" ]; then
    _user=$(basename "${_user_dir}")
    if [ "${_user}" != "arch" ] \
      && [ "${_user}" != "data" ] \
      && [ "${_user}" != "global" ] \
      && [ "${_user}" != "static" ] \
      && [ "${_user}" != "custom" ]; then
      # the account's paths stay as they are while its static/control is
      # not its own (another account's login can put one there)
      if _why=$(_acct_ctrl_own "${_user}"); then
        _create_user_paths_config "${_user}"
      else
        echo "Skipping the paths of ${_user}: static/control is not the account's own (${_why})."
      fi
      _generate_user_secret_file "${_user}"
    fi
  fi
done
_mail_validation_issues
