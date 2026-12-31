#!/bin/bash
#
# What AppArmor refused on this box — apparmor_guard v1.0.
#
# A refusal by AppArmor makes no noise: its only record is a line in
# auditd's log, which holds every session's records too and rotates away
# within hours. A task can read as successful while a program it needed was
# refused, and a box run in complain mode to learn what enforce mode would
# refuse forgets it before anyone reads it.
#
# On a box where an AppArmor mode is chosen this reader keeps a standing
# summary: one line for each kind of refusal (profile, operation, name,
# program), with its count, its first and its last time. What enforce mode
# refused (DENIED) and what complain mode let through although enforce mode
# would refuse it (ALLOWED) are never added together. Names that change by
# themselves (a process number, a temporary file, an account, a site) are
# folded, so one fault on fifty sites is one line. An explicit "deny" rule
# in a profile refuses without writing a line, so it is never seen here. Nor
# is a refused capability written each time: Linux before 6.13 can keep still
# about it after its first line, until the profile is changed or the server
# restarted. Without a fix of December 2024, which 6.1.120 and 6.12.2 have, it
# can do so about another capability of the same profile too, with no line at
# all.
#
# minute.sh starts it with --run, and it reads what is new every five
# minutes. The command armorreport is a link to this file:
#
#   armorreport                       the standing summary
#   armorreport --since <time>        the period from that time to now, the
#                                     time as "date -d" reads it: "2 hours ago"
#   armorreport --read <file>...      saved audit log files, on any machine
#     --lines                         one kind a line, for a script, the same
#                                     table each time; --since puts "#note"
#                                     lines first: the mode, one asked for and
#                                     not applied yet, the profiles in each
#                                     mode now, whether the period was
#                                     read whole (window exact, or hours, or
#                                     incomplete), the source, and what the
#                                     kernel dropped since it started
#     --passes                        judge what a BOA pass did as well
#
# --since and --read end with 0 when every refusal is on the list of the
# expected ones and the whole period was read, 1 when one is not on it, 2 when
# they are used wrongly, and 3 when they cannot answer: AppArmor is off, no
# mode is chosen, nothing is kept from that far back, or nothing was found and
# lines of the period may be missing. That is so where auditd was away for a
# part of it, where more than three minutes of it have no record of any kind,
# where its log was emptied, taken away, begins later or is not at its place,
# where the kernel dropped records, and where a capability was refused before
# the period, which the kernel may not write again until its profile is changed
# or the server restarted: only a period that begins after that is free of it. A
# capability whose line was gone before this reader's first run, or was lost
# while auditd was away, stays unknown until then.
#
# A kind is "expected" when apparmor_expected.conf names it, "new" when it
# was first seen in the period asked for (the last day, in the standing
# summary) and "known" otherwise. A BOA pass keeps the profiles in complain
# mode while it runs, so what is let through meanwhile is counted apart and
# never mailed. What is refused meanwhile counts like any other refusal.
#
# Files, in /var/log/boa/apparmor: summary.txt for a person, kinds.tsv and
# days/, where the reader keeps the kinds and the counts of every hour for 90
# days (a script asks with --lines), and passes.d/, where a BOA pass writes
# when it changed the mode and when it put it back: the reader only reads there.
#
# Opt-out (in /root/.barracuda.cnf):
#   _USE_APPARMOR_GUARD=NO       fully off (unset means ON)
#
# Operator validation (--force skips the five minutes):
#
#   bash apparmor_guard.sh --run --force --stdout
#
# Conventions: BOA monitor sibling (cf. cron_guard.sh). No systemd.

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

_pthDat="/var/log/boa/apparmor"
_STAMP="${_pthDat}/.last_run"
_OCTNOTE="${_pthDat}/.octopus"
# in /run, for a full disk under the store is one of the failures they mark
_MFAIL="/run/apparmor_guard.mail_failed"
_RFAIL="/run/apparmor_guard.reader_failed"
_BLIND="/run/apparmor_guard.blind"
_pthOml="/var/log/boa/apparmor_guard.incident.log"
_AUDIT_LOG="/var/log/audit/audit.log"
_AUDIT_CNF="/etc/audit/auditd.conf"
_AA_ON="/sys/module/apparmor/parameters/enabled"
_AA_PROFILES="/sys/kernel/security/apparmor/profiles"

_usage() {
  echo "Usage: armorreport [--lines]"
  echo "       armorreport --since <time> [--lines] [--passes]"
  echo "       armorreport --read <file>... [--lines]"
}

_ACT=show
_FORCE=NO
_STDOUT=NO
_LINES=NO
_PASSES=NO
_SINCE=""
_READ=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --run)    _ACT=run ;;
    --force)  _FORCE=YES ;;
    --stdout) _STDOUT=YES ;;
    --lines)  _LINES=YES ;;
    --passes) _PASSES=YES ;;
    --since)
      [ "${_ACT}" = "read" ] && { _usage >&2; exit 2; }
      _ACT=since
      _SINCE="$2"
      [ -n "${_SINCE}" ] || { _usage >&2; exit 2; }
      shift
      ;;
    --read)
      [ "${_ACT}" = "since" ] && { _usage >&2; exit 2; }
      _ACT="read"
      ;;
    -h|--help) _usage; exit 0 ;;
    -*) echo "Unknown argument: $1" >&2; _usage >&2; exit 2 ;;
    *)
      [ "${_ACT}" = "read" ] || { echo "Unknown argument: $1" >&2; _usage >&2; exit 2; }
      _READ+=("$1")
      ;;
  esac
  shift
done

_say() { [ "${_STDOUT}" = "YES" ] && echo "$@"; }

# The list of expected kinds lies beside the system scripts, never under
# /etc/apparmor.d, where every file is loaded as a profile.
_SELF="$(readlink -f "${BASH_SOURCE[0]}" 2> /dev/null)"
[ -n "${_SELF}" ] || _SELF="${BASH_SOURCE[0]}"
_EXPECTED="${_SELF%/*}/../../conf/apparmor_expected.conf"

# The reader. Only modules of perl-base. Every value it takes comes as
# key=value; it runs no program and hands no name from the log to a shell.
_aa_reader() {
  LC_ALL=C perl - "$@" << 'AA_PERL'
use strict;
use warnings;
use Fcntl qw(:DEFAULT :seek);
use POSIX qw(strftime);

my $cmd = shift @ARGV;
$cmd = '' unless defined $cmd;
my (%o, @file);
for (@ARGV) {
  next unless /\A([a-z_]+)=(.*)\z/s;
  if ($1 eq 'file') { push @file, $2 } else { $o{$1} = $2 }
}
sub opt { my ($k, $d) = @_; return defined $o{$k} && length $o{$k} ? $o{$k} : $d }

my $dir       = opt('dir', '');
my $now       = opt('now', time);
my $MAX_KINDS = opt('max_kinds', 2000);
my $MAX_NAMES = opt('max_names', 40);
my $MAX_BYTES = opt('max_bytes', 268435456);
my $KEEP_DAYS = opt('keep_days', 90);
my $MAX_DAYS  = opt('max_days_bytes', 8388608);
my $PAGE      = opt('page', 60);
# A BOA server's cron alone writes a record every minute, and a pass has left
# the log silent for less than a minute and a half.
my $QUIET     = opt('quiet', 180);
my $TAB = "\t";

# ---- names -----------------------------------------------------------------

# What a line of the log can hold is chosen by whoever ran the program: every
# byte that is not plain text is written as \xNN, the length is bounded.
sub clean {
  my ($s, $max) = @_;
  return '-' unless defined $s && length $s;
  $s =~ s/([^\x20-\x5B\x5D-\x7E])/sprintf('\\x%02X', ord($1))/ge;
  $s = substr($s, 0, $max - 3) . '...' if length($s) > $max;
  return $s;
}

# Whether a part of a temporary name reads as made up by mktemp.
sub made_up {
  my ($t) = @_;
  return 0 if length($t) < 6 || $t =~ /[^A-Za-z0-9]/ || $t =~ /\A[A-Z]?[a-z]+\z/;
  return 1 if $t =~ /[A-Z]/ && $t =~ /[a-z]/;
  my $n = ($t =~ tr/0-9//);
  return $n >= 2 && $t =~ /[A-Za-z]/ ? 1 : 0;
}

# Dates, hashes and long numbers, wherever they are.
sub fold_common {
  my ($s) = @_;
  $s =~ s/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/HASH/gi;
  $s =~ s/(?<![A-Za-z0-9])[0-9a-f]{16,}(?![A-Za-z0-9])/HASH/gi;
  $s =~ s/(?<![0-9])20\d\d-?[01]\d-?[0-3]\d(?:[-_T.]?\d\d(?:[-:.]?\d\d){1,2})?(?![0-9])/DATE/g;
  $s =~ s/(?<![0-9])\d{6}-\d{4,6}(?![0-9])/DATE/g;
  $s =~ s/\d{5,}/N/g;
  return $s;
}

# One part of a path below a folder of temporary files.
sub fold_tmp {
  my ($c) = @_;
  return 'sh-thd.*' if $c =~ /\Ash-thd[.-]/;
  return 'sess_*' if $c =~ /\Asess_/;
  return "$1*" if $c =~ /\A(php|ib|ML|tmp|magick|drush|file|composer|git)([A-Za-z0-9]{6})\z/ && made_up($2);
  $c =~ s/(\A|[._-])([A-Za-z0-9]{6,})(?=\z|[._-])/$1 . (made_up($2) ? '*' : $2)/ge;
  $c =~ s/\d{3,}/N/g;
  return $c;
}

# The accounts of this server, as one pattern made once: the longest name first,
# for one can begin with another.
my $ACCT;
sub fold_acct_word {
  my ($s) = @_;
  $s =~ s{(\A|[/._-])o\d+(?=\z|[/._-])}{$1ACCOUNT}g;
  $s =~ s{(\A|[/._-])$ACCT(?=\z|[/._-])}{$1ACCOUNT}g if defined $ACCT;
  return $s;
}

sub ending {
  my ($c) = @_;
  return $c =~ /[^.]\.([A-Za-z][A-Za-z0-9]{0,4})\z/ ? '.' . lc($1) : '';
}

# What lies below a folder whose names are the tenant's own: a program is
# known by its file name, anything else by its ending.
sub fold_tail {
  my ($op, @c) = @_;
  return () unless @c;
  return @c == 1 ? ($c[0]) : ('**', $c[-1]) if $op eq 'exec' || $op eq 'child';
  return ('**' . ending($c[-1]));
}

my %LAND = map { $_ => 1 } qw(sites modules themes profiles core vendor includes
  libraries node_modules plugins .git);

# A path below a code tree, from its first well-known folder on.
sub fold_code {
  my ($op, @c) = @_;
  my $i = 0;
  $i++ while $i < @c && !$LAND{$c[$i]};
  return fold_tail($op, @c) if $i >= $#c;
  splice(@c, 0, $i);
  my @r = (shift @c);
  if ($r[0] eq 'sites') {
    my $s = shift @c;
    my $file = !@c && $s =~ /\.(?:php|inc|txt|yml|json|md)\z/;
    push @r, $file || $s =~ /\A(?:all|default)\z/ ? $s : 'SITE';
    return @r unless @c;
    return (@r, $c[0]) if @c == 1;
    push @r, shift @c;
  }
  return (@r, fold_tail($op, @c));
}

my $HOST = qr/[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}/;

# A path below an account's folder, or below the control panel's own.
sub fold_home {
  my ($op, @c) = @_;
  return () unless @c;
  my $top = shift @c;
  return ('hostmaster-N', fold_code($op, @c)) if $top =~ /\A(?:hostmaster|host_master)/;
  return ($top) unless @c;
  if ($top eq 'distro' && @c > 1) {
    splice(@c, 0, 2);
    return ('distro', 'N', 'PLATFORM', fold_code($op, @c));
  }
  # the control panel's own code, a new number at every upgrade
  if ($top eq 'aegir' && $c[0] eq 'distro' && @c > 1) {
    splice(@c, 0, 2);
    return ('aegir', 'distro', 'N', fold_code($op, @c));
  }
  if ($top eq 'static') {
    return ('static', @c) if $c[0] eq 'control';
    if ($c[0] eq 'files' && @c > 1) {
      splice(@c, 0, 2);
      return ('static', 'files', 'SITE', @c > 1 ? (shift @c, fold_tail($op, @c)) : @c);
    }
    my @r = fold_code($op, @c);
    return ('static', $LAND{$c[0]} || $r[0] =~ /\A\*\*/ || @c == 1 ? @r : ('**', @r));
  }
  return ('platforms', fold_code($op, @c)) if $top eq 'platforms';
  for my $i (0 .. $#c) {
    my $in = $i ? $c[$i - 1] : $top;
    if ($c[$i] =~ /\A(.+)\.alias\.drushrc\.php\z/s) {
      my $n = $1;
      next if $n =~ /\A(?:hm|hostmaster|server_\w+)\z/;
      $c[$i] = ($n =~ /\Aplatform_/ ? 'PLATFORM' : 'SITE') . '.alias.drushrc.php';
    }
    elsif ($in =~ /\A(?:vhost|ssl|pre|post|subdir)\.d\z/) { $c[$i] = 'SITE' }
    elsif ($in eq 'platform.d') { $c[$i] = 'PLATFORM' }
    elsif ($top eq 'clients' && $i < 2) { $c[$i] = $i ? 'SITE' : 'CLIENT' }
    elsif ($c[$i] =~ /\A$HOST(-(?:20\d\d|\d{6}).*)\z/s) { $c[$i] = 'SITE' . $1 }
    elsif ($i < $#c && $c[$i] =~ /\A$HOST\z/) { $c[$i] = 'SITE' }
  }
  if (@c > 4) {
    my @t = splice(@c, 4);
    push @c, fold_tail($op, @t);
  }
  return ($top, @c);
}

# The one place where names are folded.
sub fold_path {
  my ($op, $p) = @_;
  return $p unless $p =~ m{/};
  if ($p =~ m{\A/proc/}) {
    $p =~ s{\A/proc/\d+(?=/|\z)}{/proc/PID};
    $p =~ s{/task/\d+(?=/|\z)}{/task/TID};
    $p =~ s{/(fd|fdinfo|map_files|ns)/[^/]+\z}{/$1/N};
    return $p;
  }
  $p =~ s{\A/dev/(pts/|tty|loop|nvme|dm-)\d.*\z}{/dev/$1N}s;
  $p =~ s{/cpu\d+(?=/|\z)}{/cpuN}g if $p =~ m{\A/sys/};
  my @r;
  if ($p =~ m{\A/data/(?:disk/)?all/\d+/(.+)\z}s) {
    @r = ('', 'data', 'all', 'N', fold_code($op, split(m{/}, $1)));
  }
  elsif ($p =~ m{\A/data/disk/([^/]+)(?:/(.*))?\z}s && $1 !~ /\A(?:arch|all)\z/) {
    @r = ('', 'data', 'disk', 'ACCOUNT', fold_home($op, split(m{/}, defined $2 ? $2 : '')));
  }
  # the accounts' files and the databases on an attached mount
  elsif ($p =~ m{\A(/mnt(?:/[^/]+)*?)/files/[^/]+/(.+)\z}s) {
    @r = (split(m{/}, $1), 'files', 'ACCOUNT', fold_home($op, split(m{/}, $2)));
  }
  elsif ($p =~ m{\A(/mnt(?:/[^/]+)*?)/mysql/([^/]+)/(.+)\z}s && $2 !~ /\A(?:mysql|sys|performance_schema)\z/) {
    @r = (split(m{/}, $1), 'mysql', 'DB', '**' . ending($3));
  }
  # a tree BOA builds or copies from
  elsif ($p =~ m{\A/opt/tmp/([^/]+)/(.+)\z}s) {
    my ($tree, @c) = ($1, split(m{/}, $2));
    @r = ('', 'opt', 'tmp', $tree, $op eq 'exec' || $op eq 'child' ? fold_tail($op, @c) : '**');
  }
  elsif ($p =~ m{\A/var/spool/postfix/(maildrop|incoming|active|deferred|defer|bounce|hold|corrupt|trace|flush|saved)/}) {
    @r = ('', 'var', 'spool', 'postfix', $1, '**');
  }
  elsif ($p =~ m{\A/var/aegir/(.+)\z}s) {
    @r = ('', 'var', 'aegir', fold_home($op, split(m{/}, $1)));
  }
  elsif ($p =~ m{\A/home/([^/]+)(?:/(.*))?\z}s) {
    my ($u, $rest) = ($1, defined $2 ? $2 : '');
    my $s = $u =~ /\A[^.]+(?:\.\d\d)?(\.(?:ftp|web))\z/ ? $1 : $u =~ /\A[^.]+\../ ? '.CLIENT' : '';
    @r = ('', 'home', 'ACCOUNT' . $s, fold_home($op, split(m{/}, $rest)));
  }
  elsif ($p =~ m{\A/var/lib/mysql/([^/]+)/(.+)\z}s && $1 !~ /\A(?:mysql|sys|performance_schema)\z/) {
    @r = ('', 'var', 'lib', 'mysql', 'DB', '**' . ending($2));
  }
  else {
    @r = split(m{/}, $p, -1);
  }
  # Below a cache folder the names are those of what was cached: one fault
  # there would be a kind for every file.
  for my $i (1 .. $#r - 2) {
    next unless $r[$i] =~ /\A\.?cache\z/;
    my @t = splice(@r, $i + 2);
    push @r, fold_tail($op, @t);
    last;
  }
  my $tmp = 0;
  for my $i (0 .. $#r) {
    if (!$tmp) {
      my $d = join('/', @r[0 .. $i]);
      $tmp = 1 if $r[$i] =~ /\A(?:\.tmp|\.cache|temp)\z/ || $d =~ m{\A/(?:tmp|var/tmp|run|var/run|dev/shm)\z};
      next if $tmp;
    }
    $r[$i] = fold_tmp($r[$i]) if $tmp;
    $r[$i] = fold_common($r[$i]);
  }
  $p = join('/', @r);
  $p = fold_acct_word($p) if $p =~ m{\A/(?:run|var|tmp|root|opt/php|etc|data/conf)};
  return $p;
}

sub fold_comm {
  my ($c) = @_;
  $c =~ s/([-:_\/#])\d+/$1N/g;
  $c =~ s/\d{3,}/N/g;
  return $c;
}

# ---- one line of the log ---------------------------------------------------

my %HEX = map { $_ => 1 } qw(name comm profile peer target srcname addr peer_addr info);

# (verdict, profile, operation, folded name, program, access, name as logged),
# or nothing for a line that is no refusal.
sub parse {
  my ($l) = @_;
  $l =~ s/\x1d.*\z//s;
  return unless $l =~ /\bapparmor="(ALLOWED|DENIED|KILLED)"\s*(.*)\z/s;
  my ($v, $rest) = ($1 eq 'ALLOWED' ? 'ALLOWED' : 'DENIED', $2);
  my %f;
  while ($rest =~ /(\w+)=(?:"([^"]*)"|([^\s"]+))/g) {
    my ($k, $q, $u) = ($1, $2, $3);
    next if exists $f{$k};
    if (defined $q) { $f{$k} = $q; next }
    $u = pack('H*', $u) if $HEX{$k} && $u =~ /\A(?:[0-9A-Fa-f]{2})+\z/;
    $f{$k} = $u;
  }
  my $op   = defined $f{operation} ? $f{operation} : '-';
  my $prof = defined $f{profile} ? $f{profile} : '-';
  my $comm = fold_comm(defined $f{comm} ? $f{comm} : '-');
  my $mask = defined $f{denied_mask} ? $f{denied_mask} : defined $f{requested_mask} ? $f{requested_mask} : '';
  my ($name, $raw);
  # A program that complain mode let start with no rule for it runs in a
  # learning child, parent//null-<program>: all it did is one kind.
  if ($prof =~ m{\A(.*?)//null-(.*)\z}s) {
    my ($par, $kid) = ($1, $2);
    $raw = defined $f{name} ? $f{name} : $kid;
    $kid =~ s{//null-.*\z}{}s;
    $kid = 'a program' if $kid =~ /\A[0-9a-f]+\z/;
    return ($v, $par, 'child', fold_path('child', $kid), '-', '', $raw);
  }
  if (defined $f{capname} || $op eq 'capable') {
    $name = $raw = defined $f{capname} ? $f{capname} : defined $f{capability} ? $f{capability} : "?";
    $mask = '';
  }
  elsif (defined $f{name}) {
    $raw = $f{name};
    $name = fold_path($op, $raw);
  }
  elsif (defined $f{signal}) {
    $raw = 'signal ' . $f{signal} . (defined $f{peer} ? ' peer ' . $f{peer} : '');
  }
  elsif (defined $f{family}) {
    $raw = join(' ', 'network', grep { defined } @f{qw(family sock_type addr)});
  }
  elsif (defined $f{peer}) {
    $raw = 'peer ' . $f{peer};
  }
  elsif (defined $f{target}) {
    $raw = 'to ' . $f{target};
  }
  else {
    $raw = '-';
  }
  if (!defined $name) {
    $name = $raw;
    $name =~ s{//null-.*\z}{//null}s;
    $name = fold_common($name);
  }
  $name = "($f{info}) $name" if defined $f{info} && length $f{info};
  return ($v, $prof, $op, $name, $comm, $mask, $raw);
}

# Its time and number, for a line auditd wrote and for one the kernel printed.
sub id_audit { return $_[0] =~ /\A(?:node=\S+ )?type=(?:AVC|1400) msg=audit\((\d+)\.(\d+):(\d+)\)/ ? ($1, "$1.$2:$3") : () }
sub id_ring  { return $_[0] =~ /\A\[\s*\d+\.\d+\]\s+(?:\[[^\]]*\]\s+)?audit: type=1400 audit\((\d+)\.(\d+):(\d+)\)/ ? ($1, "$1.$2:$3") : () }
sub any_time { return $_[0] =~ /\bmsg=audit\((\d+)\.\d+:\d+\)/ ? $1 : undef }
sub id_after {
  no warnings 'numeric';
  my ($x, $y) = @_;
  return $x > $y if $x != $y;
  return (split(/:/, $x))[1] > (split(/:/, $y))[1];
}
sub sec { return $_[0] =~ /\A(\d+)/ ? $1 : 0 }

# ---- the store -------------------------------------------------------------

# kinds.tsv: "#at" lines hold how far the reader got, the rest is one kind a
# line. One file, so a run that is killed leaves both as they were.
my @COL = qw(id class verdict count passcount profile operation name program
  access first last passfirst passlast told example);
my (%K, @ORDER, %AT, @WIN, @MODE, @GAP, @PEND, %RINGID, %NNAME, %NCOMM, %START, %ONCE, %CHANGED, @BOOT);
$AT{next} = 1;
$AT{run} = 0;

sub key { return join($TAB, @_) }

sub forget_kinds { @ORDER = (); %K = (); %NNAME = (); %NCOMM = (); %START = () }

sub note_kind {
  my ($r) = @_;
  $K{key(@{$r}{qw(verdict profile operation name program)})} = $r;
  push @ORDER, $r;
  $NNAME{key(@{$r}{qw(verdict profile operation program)})}++;
  $NCOMM{key(@{$r}{qw(verdict profile operation)})}{$r->{program}} = 1;
  push @{$START{key(@{$r}{qw(profile name)})}}, $r if $r->{operation} eq 'exec' && $r->{verdict} eq 'ALLOWED';
  return $r;
}

sub load_store {
  return 0 unless length $dir && open(my $fh, '<', "$dir/kinds.tsv");
  while (my $l = <$fh>) {
    chomp $l;
    if ($l =~ /\A#at (\w+) (.*)\z/) {
      my ($k, $v) = ($1, $2);
      if ($k eq 'pass') { push @WIN, [split / /, $v] }
      elsif ($k eq 'mode') { push @MODE, [split / /, $v] }
      elsif ($k eq 'gap') { push @GAP, [split / /, $v] }
      elsif ($k eq 'hour') { push @PEND, [split / /, $v] }
      elsif ($k eq 'boot') { push @BOOT, [split / /, $v] }
      elsif ($k eq 'ringid') { $RINGID{$_} = 1 for split / /, $v }
      elsif ($k eq 'once') { my @c = split(/\t/, $v); push @{$ONCE{$c[4]}{$c[5]}}, \@c if @c == 8 }
      else { $AT{$k} = $v }
      next;
    }
    next if $l =~ /\A#/;
    my @c = split(/\t/, $l, -1);
    next unless @c == @COL;
    my %r;
    @r{@COL} = @c;
    note_kind(\%r);
  }
  close($fh);
  return 1;
}

sub write_file {
  my ($path, $body) = @_;
  my $t = "$path.new";
  open(my $fh, '>', $t) or die "cannot write $t: $!\n";
  my $ok = print {$fh} $body;
  $ok = close($fh) && $ok;
  if (!$ok) { my $e = $!; unlink $t; die "cannot write $t: $e\n" }
  chmod 0600, $t;
  if (!rename($t, $path)) { my $e = $!; unlink $t; die "cannot move $t: $e\n" }
}

sub save_store {
  my $out = '#' . join($TAB, @COL) . "\n";
  $out .= "#at $_ $AT{$_}\n" for sort keys %AT;
  $out .= '#at pass ' . join(' ', @$_) . "\n" for @WIN;
  $out .= '#at mode ' . join(' ', @$_) . "\n" for @MODE;
  $out .= '#at gap ' . join(' ', @$_) . "\n" for @GAP;
  $out .= '#at hour ' . join(' ', @$_) . "\n" for @PEND;
  $out .= '#at boot ' . join(' ', @$_) . "\n" for @BOOT;
  $out .= '#at ringid ' . join(' ', sort keys %RINGID) . "\n" if %RINGID;
  $out .= '#at once ' . join($TAB, @$_) . "\n" for map { my $p = $ONCE{$_}; map { @{$p->{$_}} } sort keys %$p } sort keys %ONCE;
  for my $r (@ORDER) { $out .= join($TAB, map { defined $r->{$_} ? $r->{$_} : '' } @COL) . "\n" }
  write_file("$dir/kinds.tsv", $out);
}

# ---- the expected kinds ----------------------------------------------------

my (@EXP, %EXPMEMO, @BADEXP);
sub glob_re { my ($g) = @_; my $r = join('.*', map { quotemeta } split(/\*/, $g, -1)); return qr/\A(?:$r)\z/s }

sub load_expected {
  open(my $fh, '<', opt('expected', '/nonexistent')) or return;
  while (my $l = <$fh>) {
    chomp $l;
    next if $l =~ /\A\s*(?:#|\z)/;
    my @c = split(/\s*\|\s*/, $l, 5);
    next unless @c == 5;
    my @e = map { glob_re($_) } @c[0 .. 3];
    # one expected capability would take away the doubt about the others of its
    # profile, which the kernel may have kept still about
    if ('capable' =~ $e[1]) { push @BADEXP, clean(join(' | ', @c[0 .. 3]), 200); next }
    push @EXP, [@e, $c[4]];
  }
  close($fh);
}

sub bad_list {
  return join('', map { "An entry of the expected list is not used, for it covers a capability: $_\n" } @BADEXP);
}

# The reason a kind is expected, or an empty string.
sub expected {
  my ($r) = @_;
  # What a program did after a start that enforce mode would refuse is no news
  # beside that start. Without the start among the kinds it is.
  if ($r->{operation} eq 'child') {
    return '' if $r->{verdict} ne 'ALLOWED';
    my $s = $START{key(@{$r}{qw(profile name)})};
    return '' unless $s && grep { $_->{count} || !$r->{count} } @$s;
  }
  my $k = key(@{$r}{qw(profile operation name program)});
  return $EXPMEMO{$k} if exists $EXPMEMO{$k};
  for my $e (@EXP) {
    return $EXPMEMO{$k} = $e->[4] if $r->{profile} =~ $e->[0] && $r->{operation} =~ $e->[1]
      && $r->{name} =~ $e->[2] && $r->{program} =~ $e->[3];
  }
  return $EXPMEMO{$k} = '';
}

# ---- when a line belongs to a BOA pass -------------------------------------

sub mode_at {
  my ($t) = @_;
  my $m = '';
  for (@MODE) { $m = $_->[1] if $_->[0] <= $t }
  return $m;
}

# When a process began, in seconds since 1970; nothing when it is gone.
sub born {
  my ($proc, $pid, $boot) = @_;
  open(my $fh, '<', "$proc/$pid/stat") or return;
  my $l = <$fh>;
  close($fh);
  return unless defined $l && $l =~ /\A.*\)\s+(.*)\z/s;
  my @f = split / /, $1;
  return $boot + int($f[19] / opt('hz', 100));
}

# The windows a pass wrote: "begin <epoch> <tool>" and, once the chosen mode
# is back, "end <epoch>", in a file named <epoch>.<pid>. One with no end whose
# process is gone was killed: it ends now, or where the box went down. None ends
# later than now or lasts longer than half a day, whatever its file says: a
# stale file may not hide for good what complain mode lets through. Once ended it
# is in the store and its file is not read again; the files are the passes' own,
# and they alone take them away. Where no run was there to see a killed one end,
# complain mode's lines after it may stand in its part: that time is a hole.
my $LONGEST = 43200;
sub load_windows {
  my %have = map { $_->[0] => $_ } @WIN;
  my $boot = opt('boot', 0);
  if (opendir(my $dh, "$dir/passes.d")) {
    for my $n (sort grep { /\A\d{9,11}\.\d{1,10}\z/ } readdir $dh) {
      my $p = "$dir/passes.d/$n";
      next if $have{$n} || -l $p || !-f _;
      my ($begin, $tool, $e, $how) = (undef, 'pass', undef, 'said');
      if (open(my $fh, '<', $p)) {
        while (my $l = <$fh>) {
          ($begin, $tool) = ($1, $2) if !defined $begin && $l =~ /\Abegin (\d{9,11}) ([a-z]{1,20})\s*\z/;
          $e = $1 if $l =~ /\Aend (\d{9,11})\s*\z/;
        }
        close($fh);
      }
      next if !defined $begin || $begin > $now;
      if (!defined $e) {
        my ($pid) = $n =~ /\.(\d+)\z/;
        my $born = born(opt('proc', '/proc'), $pid, $boot);
        if (!defined $born || $born > $begin + 1) { ($e, $how) = ($boot > $begin ? $boot : $now, 'killed') }
      }
      ($e, $how) = ($begin + $LONGEST, 'killed') if !defined $e && $now > $begin + $LONGEST;
      if (!defined $e) { push @WIN, [$n, $begin, 0, $tool, 'open']; next }
      for my $max ($now, $begin + $LONGEST) { $e = $max if $e > $max }
      push @WIN, [$n, $begin, $e, $tool, $how];
      gap($begin, $e, 'killed') if $how eq 'killed' && $now - ($AT{read} || 0) > 900 && opt('mode', '') ne 'enforce';
    }
    closedir($dh);
  }
  # Octopus's marker file, on a box whose octopus writes no window yet: since
  # when it was there, and whether it still is.
  my $o = opt('octopus', 0);
  if ($o) {
    my $on = opt('octopus_on', 0) && $now <= $o + $LONGEST;
    my $end = $now > $o + $LONGEST ? $o + $LONGEST : $now;
    push @WIN, ["octopus-$o", $o, $on ? 0 : $end, 'octopus', $on ? 'open' : 'marker'] unless $have{"octopus-$o"};
  }
}

# How a line is known to be a pass's: by a window the pass wrote, by
# Octopus's marker, or by the mode: where enforce mode is chosen, a line that
# says ALLOWED comes from a profile somebody had put in complain mode. A line
# that says DENIED never is: a pass keeps the profiles in complain mode, so
# what was refused meanwhile was refused for real.
sub in_pass {
  my ($v, $t) = @_;
  return '' if $v eq 'DENIED';
  my $by = '';
  for (@WIN) {
    next if $t < $_->[1] || ($_->[2] && $t > $_->[2]);
    return 'window' if $_->[0] !~ /\Aoctopus/;
    $by = 'marker';
  }
  return $by if length $by;
  return mode_at($t) eq 'enforce' ? 'mode' : '';
}

# ---- counting --------------------------------------------------------------

my (%HOUR, %MEMO, %BY);
my $lines = 0;

# A kind that was mailed is news again when it asks for more than it did, and
# the line for all names past the limit once a day while it grows.
sub news_again {
  my ($r, $mask) = @_;
  return if $r->{told} !~ /:(\d+)\z/;
  my $at = $1;
  my $more = $mask =~ /\A[rwaxmklcduo]{1,8}\z/ && $r->{access} =~ /\A[rwaxmklcduo]+\z/
    && grep { index($r->{access}, $_) < 0 } split(//, $mask);
  $r->{told} = '-' if $more || ($r->{name} eq '(other names)' && $now - $at >= 86400);
}

sub fields {
  my ($l) = @_;
  my $sig = $l;
  $sig =~ s/\A.*?(?=apparmor=")//s;
  $sig =~ s/ pid=\d+ / /;
  return $MEMO{$sig} if $MEMO{$sig};
  my @p = parse($l) or return;
  @p[1, 2, 4] = map { clean($_, 160) } @p[1, 2, 4];
  $p[3] = clean($p[3], 200);
  $p[5] = clean($p[5], 40) if length $p[5];
  $p[6] = clean($p[6], 300);
  %MEMO = () if keys %MEMO > 20000;
  return $MEMO{$sig} = \@p;
}

# For each processor the kernel remembers the last profile that was refused a
# capability, and which ones, and writes none of them again until another
# profile takes that place, the profile is changed or the server restarted. So
# one refused before a period can be refused in it with no line, and a change or
# a restart within the period ends that only for the time after it. Kept for each
# profile and capability is every stretch from one such end to the next: its
# first line, its last, the last that was not a pass's, what ended it ("-" while
# it lasts), profile, capability, program and verdict. The two logs are read one
# after the other, so the times and numbers of the records decide, not the order.
# A line with the other verdict tells of a change that nobody saw: it ends the
# stretches of the verdict before it.
sub once_ends {
  my ($id, $prof, $v) = @_;
  for my $s (map { @$_ } map { values %$_ } defined $prof ? $ONCE{$prof} || {} : values %ONCE) {
    next if defined $v && $s->[7] eq $v;
    $s->[3] = $id if ($s->[3] eq '-' || id_after($s->[3], $id)) && id_after($id, $s->[1]);
  }
}
my %STRETCH;
sub note_once {
  my ($l, $t, $id) = @_;
  return if index($l, 'operation="capable"') < 0;
  my $p = fields($l) or return;
  my ($v, $prof, $op, $name, $comm) = @$p;
  return if $op ne 'capable' || (once_a_second() && $t >= opt('boot', 0));
  # most lines lie in the stretch of the one before, or go on with it: a change
  # that is known would have ended it
  my $k = key($prof, $name);
  my $s = $STRETCH{$k};
  return if $s && !id_after($s->[0], $id) && !id_after($id, $s->[1]);
  if (!$s || $s->[3] ne '-' || $s->[7] ne $v || !id_after($id, $s->[1])) {
    once_ends($id, $prof, $v);
    my $all = $ONCE{$prof}{$name} ||= [];
    my $end = '-';
    for (@{$CHANGED{$prof} || []}, (map { "$_->[0].000:0" } @BOOT),
        grep { $_ ne '-' } map { ($_->[3], $_->[7] ne $v ? $_->[0] : ()) } @$all) {
      $end = $_ if id_after($_, $id) && ($end eq '-' || id_after($end, $_));
    }
    ($s) = grep { $_->[3] eq $end && $_->[7] eq $v } @$all;
    push @$all, $s = [$id, $id, '-', $end, $prof, $name, $comm, $v] unless $s;
    $STRETCH{$k} = $s;
  }
  $s->[0] = $id if id_after($s->[0], $id);
  @{$s}[1, 6] = ($id, $comm) if id_after($id, $s->[1]);
  $s->[2] = $id unless length in_pass($v, $t) || ($s->[2] ne '-' && id_after($s->[2], $id));
}
sub profile_changed {
  my ($l, $id) = @_;
  return if $l !~ /\boperation="profile_(?:load|replace|remove)"/ || $l =~ /\b(?:info|ns)="/;
  my ($q, $h) = $l =~ /\bname=(?:"([^"]*)"|((?:[0-9A-F]{2})+)\b)/ or return;
  my $n = clean(defined $q ? $q : pack('H*', $h), 160);
  push @{$CHANGED{$n}}, $id;
  once_ends($id, $n);
}
# From Linux 6.13 on it keeps still for one second only.
sub once_a_second {
  my ($x, $y) = opt('kernel', '') =~ /\A(\d+)\.(\d+)/ or return 0;
  return $x > 6 || ($x == 6 && $y >= 13);
}
# Whether one may have been refused unseen in a period: in the part of its stretch
# that lies there, at a time that is judged, which a pass's is not. A line of the
# period that counts is an answer by itself, unless its pass came to be known only
# after it was read. A change in the period's first second comes before it: a time
# is given in whole seconds.
sub once_hides {
  my ($s, $since) = @_;
  my ($from, $last, $own, $end) = map { sec($_) } @{$s}[0 .. 3];
  my $all = opt('passes', '') eq 'YES';
  return 0 if $end && $end <= $since;
  $own = 0 if length in_pass($s->[7], $own);
  return 0 if ($all ? $last : $own) >= $since;
  $end ||= $now;
  $from = $since if $from < $since;
  return $all || grep { $_ >= $from && $_ <= $end && !length in_pass($s->[7], $_) }
    $from, (map { $_->[2] + 1 } grep { $_->[2] } @WIN), map { $_->[0] } @MODE;
}
sub once_text {
  my ($since) = @_;
  my @s;
  # each once, and first the one that is in doubt longest: its time clears all
  my $longer = sub { my ($x, $y) = map { $_->[3] eq '-' ? '9' x 11 . ':0' : $_->[3] } @_; return id_after($x, $y) ? -1 : id_after($y, $x) ? 1 : 0 };
  for my $all (map { my $p = $ONCE{$_}; map { $p->{$_} } sort keys %$p } sort keys %ONCE) {
    my @h = sort { $longer->($a, $b) } grep { once_hides($_, $since) } @$all;
    push @s, $h[0] if @h;
  }
  return unless @s;
  @s = sort { $longer->($a, $b) } @s;
  my $more = @s > 3 ? ' and ' . (@s - 3) . ' more' : '';
  return 'The kernel does not write a refused capability each time, so these, or other capabilities of the same profiles, may have been refused with no line: '
    . join('; ', map { "$_->[5] of $_->[4], last written " . when(sec($_->[1]))
      . ($_->[3] eq '-' ? '' : ', in doubt until ' . strftime('%Y-%m-%d %H:%M:%S', localtime(sec($_->[3])))) } @s[0 .. ($more ? 2 : $#s)])
    . "$more. After a change of the profile, or a restart of the server, they are written again: only a period that begins after it can be clean.";
}

sub count_line {
  my ($l, $t, $keep_hours) = @_;
  my $p = fields($l) or return;
  $lines++;
  my ($v, $prof, $op, $name, $comm, $mask, $raw) = @$p;
  my $r = $K{key($v, $prof, $op, $name, $comm)};
  if (!$r) {
    my $nc = $NCOMM{key($v, $prof, $op)};
    if (@ORDER >= $MAX_KINDS) {
      ($prof, $op, $name, $comm) = ('(other profiles)', '-', '(other names)', '(other programs)');
    }
    elsif ($nc && !$nc->{$comm} && keys %$nc >= $MAX_NAMES) {
      ($name, $comm) = ('(other names)', '(other programs)');
    }
    elsif (($NNAME{key($v, $prof, $op, $comm)} || 0) >= $MAX_NAMES) { $name = '(other names)' }
    $r = $K{key($v, $prof, $op, $name, $comm)};
  }
  if (!$r) {
    $r = note_kind({ id => $AT{next}++, class => 'new', verdict => $v, count => 0, passcount => 0,
      profile => $prof, operation => $op, name => $name, program => $comm, access => '',
      first => 0, last => 0, passfirst => 0, passlast => 0, told => '-', example => '-' });
  }
  my $by = in_pass($v, $t);
  $BY{$by}++ if length $by;
  news_again($r, $mask) if $keep_hours && !length $by;
  my ($c, $f, $e) = length $by ? qw(passcount passfirst passlast) : qw(count first last);
  $r->{$c}++;
  $r->{$f} = $t if !$r->{$f} || $t < $r->{$f};
  $r->{$e} = $t if $t > $r->{$e};
  $r->{example} = $raw;
  $r->{access} = '' if !length $by && $r->{count} == 1;
  if (length $by && $r->{count}) { }
  elsif ($mask =~ /\A[rwaxmklcduo]{1,8}\z/) {
    my %h = map { $_ => 1 } split(//, $r->{access} . $mask);
    $r->{access} = join('', sort keys %h);
  }
  elsif (length $mask) { $r->{access} = $mask }
  return unless $keep_hours;
  my $s = $HOUR{$t - $t % 3600}{$r->{id}} ||= [0, 0, $t, $t];
  $s->[length $by ? 1 : 0]++;
  $s->[2] = $t if $t < $s->[2];
  $s->[3] = $t if $t > $s->[3];
}

# ---- the sources -----------------------------------------------------------

# auditd's files, newest first. A rotation only moves a file to a higher
# number, so opened in this order one can show twice and none can hide. A file
# with a number missing before it is marked: that one was taken away. Past a
# missing number above 1 nothing is looked at.
sub open_once {
  my ($log) = @_;
  my ($miss, @f, %seen) = (0);
  for my $n (0 .. 999) {
    my $fh;
    if (!sysopen($fh, $n ? "$log.$n" : $log, O_RDONLY | O_NONBLOCK)) {
      last if $n > 1;
      $miss = 1;
      next;
    }
    my @s = stat($fh);
    next unless @s && -f _;
    next if $seen{"$s[0]:$s[1]"}++;
    my $head = <$fh>;
    $head = '' unless defined $head && $head =~ /\n\z/;
    my $id = $head =~ /msg=(audit\(\d+\.\d+:\d+\))/ ? $1 : length $head ? 'sum' . unpack('%32C*', $head) : '-';
    push @f, { fh => $fh, node => "$s[0]:$s[1]", id => $id, size => $s[7], wrote => $s[9], head => $head, newest => !@f, miss => $miss };
    $miss = 0;
  }
  return @f;
}

# Between two moves of a rotation a number is missing for a moment.
sub open_logs {
  my ($log) = @_;
  my @f = open_once($log);
  return @f if @f && !grep { $_->{miss} } @f;
  select(undef, undef, undef, 0.2);
  return open_once($log);
}

# The time of the last record in a file, of any kind.
sub last_time {
  my ($f) = @_;
  my ($fh, $t) = ($f->{fh});
  my $at = $f->{size} > 65536 ? $f->{size} - 65536 : 0;
  seek($fh, $at, SEEK_SET);
  while (my $l = <$fh>) {
    my $x = any_time($l);
    $t = $x if defined $x;
  }
  return $t;
}

# Where the period that is read has a hole: from, to, and why.
sub gap {
  my ($from, $to, $why) = @_;
  for my $g (@GAP) {
    next if $g->[2] ne $why || $from > $g->[1] || $to < $g->[0];
    $g->[0] = $from if $from < $g->[0];
    $g->[1] = $to if $to > $g->[1];
    return;
  }
  push @GAP, [$from, $to, $why];
}

# A file of the log was taken away or emptied: from the last record of the older
# one beside it to the first of the newer one nothing here says what it held. A
# missing number tells it, and once later rotations have closed the numbers the
# time between the two does. Not where auditd's own start begins the newer one:
# whether that is a hole is for the lines to say.
sub removed {
  my (@f) = @_;
  for my $i (0 .. $#f) {
    next unless $i || $f[$i]{miss};
    my ($from, $to) = (last_time($f[$i]), $i ? any_time($f[$i - 1]{head}) : undef);
    $from = 0 unless defined $from;
    next unless $f[$i]{miss} || (defined $to && $to - $from > $QUIET && $f[$i - 1]{head} !~ /\btype=DAEMON_START /);
    $to = $now unless defined $to;
    gap($from, $to, 'removed') if $to > $from;
  }
}

# Records the kernel dropped before auditd had them. It only counts them, from
# the start of the server on: a count that grew is a hole since the last run.
sub dropped {
  my $n = opt('lost', '');
  return unless $n =~ /\A\d+\z/;
  my $id = opt('bootid', '-');
  my $same = ($AT{lost_boot} || '') eq $id;
  my $had = $same && $AT{lost} <= $n ? $AT{lost} : 0;
  gap($same ? $AT{read} || $AT{since} : opt('boot', 0), $now, 'dropped') if $n > $had;
  @AT{qw(lost lost_boot)} = ($n, $id);
}

# auditd was stopped, or died, or had suspended itself, and came back: whatever
# happened meanwhile is at best in the kernel's own log. Over a restart of the
# server, told by its time or by the numbers of the records that start again,
# little ran in between: the last moments before it and the first after it. That
# holds where its last record lies within five minutes of the restart, or where
# this reader's own runs, one every five minutes, stopped when the records did,
# so that the server was down; and where auditd started within five minutes of
# the restart. All else is a hole.
my $NEAR = 300;
my ($down, $up, $before, $heard, $why);
sub daemon_line {
  my ($l) = @_;
  my $t = any_time($l);
  return unless defined $t;
  if ($l =~ /\btype=DAEMON_(START|RESUME) /) {
    my $how = $1 eq 'START' ? 'away' : 'stalled';
    daemon_gap(0) if defined $up;
    $down = $heard if !defined $down;
    ($up, $why) = ($t, $how) if defined $down;
    $heard = $t;
  }
  else {
    daemon_gap(0) if defined $up;
    heard($t);
    $down = $t if $l =~ /\btype=DAEMON_END /;
  }
}
sub daemon_gap {
  my ($anew) = @_;
  my @b = grep { $down < $_->[0] && $_->[0] <= $up } @BOOT;
  @b = ([$up, 0]) if $anew && !@b;
  my $over = 0;
  if (@b == 1) {
    my ($boot, $ran) = @{$b[0]};
    $over = $up - $boot <= $NEAR
      && ($boot - $down <= $NEAR || ($ran >= $down - $NEAR - 60 && $ran <= $down + 90));
  }
  gap($down, $up, $why) if $up - $down > 5 && !$over;
  ($down, $up, $why) = ();
}
# Every record tells that auditd wrote. A silence longer than a server has at
# rest is a hole, whatever made it.
sub heard {
  my ($t) = @_;
  gap($heard, $t, 'stalled') if defined $heard && $t - $heard > $QUIET;
  $heard = $t if !defined $heard || $t > $heard;
}
sub daemon_back {
  my ($l) = @_;
  my ($n) = $l =~ /\bmsg=audit\(\d+\.\d+:(\d+)\)/ or return;
  my ($m) = defined $before && $before =~ /\bmsg=audit\(\d+\.\d+:(\d+)\)/ ? $1 : 0;
  daemon_gap($n < $m);
}

# Every line of one file from a position on, whole lines only. Returns where
# the next run goes on. Lines up to $AFTER were counted before.
my $budget = $MAX_BYTES;
my $AFTER = '';
sub read_from {
  my ($f, $at, $since, $hours) = @_;
  my $fh = $f->{fh};
  seek($fh, $at, SEEK_SET);
  while (my $l = <$fh>) {
    last if $f->{newest} && $l !~ /\n\z/;
    $at += length $l;
    $budget -= length $l;
    if (index($l, 'type=DAEMON_') >= 0 && $l =~ /\A(?:node=\S+ )?type=DAEMON_/) { daemon_line($l) }
    else {
      daemon_back($l) if defined $up;
      $before = $l;
      my $h = any_time($l);
      heard($h) if defined $h;
      if (index($l, 'apparmor="') >= 0 && $l =~ /apparmor="(?:ALLOWED|DENIED|KILLED)"/) {
        my ($t, $id) = id_audit($l);
        if (defined $t && !(length $AFTER && !id_after($id, $AFTER))) {
          note_once($l, $t, $id);
          $AT{lastid} = $id if $hours && (!defined $AT{lastid} || id_after($id, $AT{lastid}));
          count_line($l, $t, $hours) if $t >= $since && !($hours && $RINGID{$id});
        }
      }
      elsif (index($l, 'apparmor="STATUS"') >= 0) {
        my ($t, $id) = id_audit($l);
        profile_changed($l, $id) if defined $t;
      }
    }
    if ($hours && $budget <= 0) { $f->{more} = 1; last }
  }
  return $at;
}

# The audit numbers auditd's files hold, asked only when the kernel's own log
# has a line to compare.
sub logged_ids {
  my %in;
  for my $f (open_logs(opt('log', ''))) {
    my $fh = $f->{fh};
    seek($fh, 0, SEEK_SET);
    while (my $l = <$fh>) {
      next if index($l, 'apparmor="') < 0;
      my ($t, $id) = id_audit($l);
      $in{$id} = 1 if defined $t;
    }
  }
  return \%in;
}

# A line counted from the kernel's own log is in no file. Once that log has let it
# go, by a restart or by its own length, only the counts have it. Kept is the
# newest time of such a line; a question asks for it.
sub ring_forget {
  for (map { sec($_) } keys %RINGID) { $AT{ring_gone} = $_ if $_ > ($AT{ring_gone} || 0) }
  %RINGID = ();
}
sub ring_gone {
  my ($n, %in) = ($AT{ring_gone} || 0);
  if (($AT{ring_boot} || '') eq opt('bootid', '-') && open(my $fh, '<', opt('ring', '/nonexistent'))) {
    while (my $l = <$fh>) { my ($t, $id) = id_ring($l); $in{$id} = 1 if defined $t }
    close($fh);
  }
  for (map { sec($_) } grep { !$in{$_} } keys %RINGID) { $n = $_ if $_ > $n }
  return $n;
}

# What the kernel printed itself, which it does only while auditd is away.
sub read_ring {
  my ($after, $since, $hours) = @_;
  my $last = $after;
  # what a run has read of it the store knows, and what it has let go since
  my $seen = ($AT{ring_boot} || '') eq opt('bootid', '-') && defined $AT{ring} ? $AT{ring} : '';
  open(my $fh, '<', opt('ring', '/nonexistent')) or return $last;
  my @l;
  while (my $l = <$fh>) {
    my ($t, $id) = id_ring($l);
    next unless defined $t;
    next if length $after && !id_after($id, $after);
    $last = $id if !length $last || id_after($id, $last);
    my $new = !length $seen || id_after($id, $seen);
    profile_changed($l, $id) if $new && index($l, 'apparmor="STATUS"') >= 0;
    next unless $l =~ /apparmor="(?:ALLOWED|DENIED|KILLED)"/;
    note_once($l, $t, $id) if $new;
    push @l, [$l, $t, $id] if $t >= $since;
  }
  close($fh);
  return $last unless @l;
  my $in = logged_ids();
  for (@l) {
    next if $in->{$_->[2]};
    $RINGID{$_->[2]} = 1;
    $AT{ring_lines}++;
    count_line($_->[0], $_->[1], $hours);
  }
  return $last;
}

# ---- the counts of every hour ----------------------------------------------

sub day_of { return strftime('%Y-%m-%d', localtime($_[0])) }

# One day's counts, by hour and kind, and the last run they hold.
sub read_day {
  my ($day) = @_;
  my ($run, %h) = (0);
  open(my $fh, '<', "$dir/days/$day.tsv") or return (0, \%h);
  while (my $l = <$fh>) {
    chomp $l;
    if ($l =~ /\A#run (\d+)\z/) { $run = $1; next }
    my @c = split(/\t/, $l);
    $h{$c[0]}{$c[1]} = [@c[2 .. 5]] if @c == 6 && $l !~ /[^0-9\t]/;
  }
  close($fh);
  return ($run, \%h);
}

sub add_hours {
  my ($h, @rows) = @_;
  for (@rows) {
    my ($hr, $id, $n, $p, $f, $l) = @$_;
    my $s = $h->{$hr}{$id} ||= [0, 0, $f, $l];
    $s->[0] += $n;
    $s->[1] += $p;
    $s->[2] = $f if $f < $s->[2];
    $s->[3] = $l if $l > $s->[3];
  }
}

sub hour_rows {
  my @r;
  for my $hr (sort { $a <=> $b } keys %HOUR) {
    push @r, [$hr, $_, @{$HOUR{$hr}{$_}}] for sort { $a <=> $b } keys %{$HOUR{$hr}};
  }
  return @r;
}

# A run's counts go into the store with its kinds, in one move, and from there
# into the file of their day, which names the last run it holds: what a run
# that was killed or had no room left undone, the next one does, once.
sub apply_hours {
  my %d;
  push @{$d{day_of($_->[0])}}, $_ for @PEND;
  mkdir "$dir/days", 0700;
  for my $day (sort keys %d) {
    my ($run, $h) = read_day($day);
    next if $run >= $AT{run};
    add_hours($h, @{$d{$day}});
    my $out = "#run $AT{run}\n";
    for my $hr (sort { $a <=> $b } keys %$h) {
      $out .= join($TAB, $hr, $_, @{$h->{$hr}{$_}}) . "\n" for sort { $a <=> $b } keys %{$h->{$hr}};
    }
    write_file("$dir/days/$day.tsv", $out);
  }
}

sub day_files {
  opendir(my $dh, "$dir/days") or return;
  my @d = sort grep { /\A\d{4}-\d\d-\d\d\.tsv\z/ } readdir $dh;
  closedir($dh);
  return @d;
}

# Nothing of the reader's own grows without end: the oldest hours go first,
# and so does a kind nobody met for as long.
sub prune_kinds {
  my $cut = $now - $KEEP_DAYS * 86400;
  # windows, holes and doubts stay as long as a question can reach back to them
  my $old = $AT{hours_from} || $AT{since};
  $old = $cut if $cut < $old;
  @WIN = grep { $_->[2] >= $old } @WIN;
  my @keep = grep { $_->{last} >= $cut || $_->{passlast} >= $cut } @ORDER;
  if (@keep != @ORDER) {
    forget_kinds();
    note_kind($_) for @keep;
  }
  @GAP = grep { $_->[1] >= $old } @GAP;
  shift @GAP while @GAP > 200;
  # past a hundred stretches of one capability the two oldest become one, which
  # doubts the time between them too
  for my $all (map { values %$_ } values %ONCE) {
    @$all = sort { id_after($a->[0], $b->[0]) ? 1 : -1 } grep { $_->[3] eq '-' || sec($_->[3]) >= $old } @$all;
    while (@$all > 100) {
      my $o = shift @$all;
      $all->[0][0] = $o->[0];
      $all->[0][7] = $o->[7] if $o->[7] eq 'DENIED';
    }
  }
}

# The days that go, and from when the hours are kept without them: the store
# has to say so before the first is taken away.
sub old_days {
  my $old = day_of($now - $KEEP_DAYS * 86400);
  my @d = day_files();
  my ($sum, @go) = (0);
  $sum += -s "$dir/days/$_" || 0 for @d;
  while (@d > 1 && ($d[0] lt "$old.tsv" || $sum > $MAX_DAYS)) {
    push @go, shift @d;
    $sum -= -s "$dir/days/$go[-1]" || 0;
    my ($y, $m, $dd) = $d[0] =~ /(\d+)-(\d+)-(\d+)/;
    $AT{hours_from} = POSIX::mktime(0, 0, 0, $dd, $m - 1, $y - 1900, 0, 0, -1);
  }
  return @go;
}

# ---- what is printed -------------------------------------------------------

sub when { my ($t) = @_; return $t ? strftime('%Y-%m-%d %H:%M', localtime($t)) : '-' }
sub clock { return strftime('%Z, UTC%z', localtime($now)) }

sub classify {
  my ($from, $passes) = @_;
  for my $r (@ORDER) {
    $r->{class} = length expected($r) ? 'expected'
      : !$r->{count} && !$passes ? 'pass'
      : ($r->{count} ? $r->{first} : $r->{passfirst}) >= $from ? 'new' : 'known';
  }
}

my %SAY = (DENIED => 'refused', ALLOWED => 'let through, but enforce mode would refuse it');

# The kinds of a list that a page or a mail names: the most frequent, so many.
sub named {
  my ($list, $c) = @_;
  my @s = sort { $b->{$c} <=> $a->{$c} || $a->{id} <=> $b->{id} } @$list;
  splice(@s, $PAGE) if @s > $PAGE;
  return @s;
}

sub block {
  my ($title, $list, $c, $f, $l, $rest) = @_;
  return '' unless @$list;
  my $out = "\n$title\n";
  my @s = named($list, $c);
  my $more = @$list - @s;
  for my $r (@s) {
    $out .= sprintf("  %7.0f  %s  to  %s\n", $r->{$c}, when($r->{$f}), when($r->{$l}));
    my $what = $r->{operation} eq 'child'
      ? "what $r->{name} did once it was let start"
      : $r->{operation} eq "capable" ? "the capability $r->{name}"
      : "$r->{operation} $r->{name}" . (length $r->{access} ? " [$r->{access}]" : '');
    $out .= "           $r->{profile}: $what" . ($r->{program} ne '-' ? ", asked by $r->{program}" : '') . "\n";
    $out .= "           last: $r->{example}\n" if $r->{example} ne $r->{name} && $r->{example} ne '-';
    my $why = expected($r);
    $out .= "           why: $why\n" if length $why;
  }
  $out .= "  ... and $more more" . (defined $rest ? $rest : '') . "\n" if $more;
  return $out;
}

sub blocks {
  my ($newtitle, $rest) = @_;
  my $out = '';
  for my $v ('DENIED', 'ALLOWED') {
    my @k = grep { $_->{verdict} eq $v && $_->{count} } @ORDER;
    for ([new => $newtitle], [known => 'Seen before'], [expected => 'Expected']) {
      my ($c, $t) = @$_;
      $out .= block("$t, $SAY{$v}:", [grep { $_->{class} eq $c } @k], qw(count first last), $rest);
    }
  }
  return $out . block("While a BOA pass or a hand had profiles in complain mode, $SAY{ALLOWED}:",
    [grep { $_->{passcount} } @ORDER], qw(passcount passfirst passlast));
}

sub text_lines {
  my $out = '#' . join($TAB, qw(class verdict count passcount profile operation name program access first last example)) . "\n";
  for my $r (sort { $a->{class} cmp $b->{class} || $b->{count} <=> $a->{count} || $a->{id} <=> $b->{id} } @ORDER) {
    my ($f, $l) = $r->{count} ? @{$r}{qw(first last)} : @{$r}{qw(passfirst passlast)};
    $out .= join($TAB, @{$r}{qw(class verdict count passcount profile operation name program)},
      length $r->{access} ? $r->{access} : '-', $f, $l, $r->{example}) . "\n";
  }
  return $out;
}

# The profiles as the kernel has them now, by mode, learning children left out.
sub modes {
  my %n;
  open(my $fh, '<', opt('profiles', '/nonexistent')) or return;
  while (my $l = <$fh>) { $n{$1}++ if $l !~ m{//null-} && $l =~ /\((\w+)\)\s*\z/ }
  close($fh);
  return %n;
}

# The mode in force, and one that is asked for and not applied yet.
sub mode_text {
  my $m = opt('mode', '-') . '. ';
  my $a = opt('asked', '');
  return $m unless length $a;
  return $m . "The setting _APPARMOR_MODE does not hold a mode, so this one stays.\n" if $a eq 'undecided';
  return $m . "Asked for and not applied yet: $a" . ($a eq 'off' ? '' : ', by the coming barracuda upgrade') . ".\n";
}

sub loaded {
  my %n = modes();
  return 'The kernel has no profile loaded.' unless %n;
  my $s = 'Profiles loaded: ' . join(', ', map { "$n{$_} in $_ mode" } sort keys %n) . '.';
  $s .= "\nEnforce mode is chosen, yet profiles are in complain mode now: a BOA pass runs, one was cut short, or a hand did it."
    if opt('mode', '') eq 'enforce' && $n{complain};
  return $s;
}

sub source_text {
  my $s = opt('source', 'auditd');
  return "Read from: auditd's log, " . opt('log', '') . '.' if $s eq 'auditd';
  return "Read from: the kernel's own log, since auditd does not run. The kernel prints only some of its records there and drops the rest, so every count is too low."
    if $s eq 'ring';
  return 'Read from: nothing. auditd is told to write no log (_DISABLE_AUDITD_LOGS), so no refusal is recorded anywhere.';
}

my %WHY = (
  rotated => 'the log had rotated away or was emptied before it was read',
  removed => 'a file of the log was taken away or emptied',
  nolog   => 'auditd ran, but its log was not at ' . opt('log', 'its place'),
  dropped => 'the kernel dropped audit records before anyone could write them',
  away    => "auditd did not run, and the kernel's own log holds only some of the lines",
  off     => 'auditd was told to write no log',
  stalled => 'auditd wrote nothing, as it does from the moment its disk is nearly full until it is restarted or told to resume',
  begins  => 'the log begins later',
  killed  => 'a BOA pass was cut short in it, and when is not known',
);
sub gap_text {
  my ($g) = @_;
  return 'Lines may be missing between ' . when($g->[0]) . ' and ' . when($g->[1]) . ': ' . ($WHY{$g->[2]} || $g->[2]) . '.';
}

sub summary {
  my $out = "What AppArmor refused on this server, and what it would refuse\n\n";
  $out .= 'Written ' . when($now) . '. Every time here is by the clock of this server (' . clock() . ").\n";
  $out .= 'Mode chosen: ' . mode_text() . loaded() . "\n";
  $out .= source_text() . ' Counted since ' . when($AT{since}) . ".\n";
  $out .= "Lines the kernel printed while auditd was away, counted too: $AT{ring_lines}.\n" if $AT{ring_lines};
  $out .= 'Records the kernel dropped since it started, before anyone could write them: ' . opt('lost', 0) . ".\n" if opt('lost', 0);
  $out .= gap_text($_) . "\n" for @GAP > 5 ? @GAP[-5 .. -1] : @GAP;
  $out .= bad_list();
  $out .= "\nNew: first seen in the last day. Expected: on the shipped list, with the reason.\n"
    . "A rule that says \"deny\" refuses without a line in any log, so it is not here.\n"
    . "The kernel does not write a refused capability each time: its count does not say how often.\n"
    . "A kind not met for $KEEP_DAYS days leaves this page. For a period: armorreport --since \"2 hours ago\"\n";
  my $k = blocks('New in the last day');
  $out .= length $k ? $k : "\nNo refusal was found.\n";
  my ($w, $m, $h) = map { $AT{"by_$_"} || 0 } qw(window marker mode);
  $out .= "\nCounted as a pass's or a hand's: $w lines by the times the passes wrote down, $m by Octopus's marker file, "
    . "$h because enforce mode was chosen and the line says its profile was in complain mode.\n" if $w + $m + $h;
  return $out;
}

# The page names the mode, what is asked for and what is loaded: one that says it
# otherwise is old, also where nothing was logged since, and so is one of an hour ago.
sub page_is_old {
  open(my $fh, '<', "$dir/summary.txt") or return 1;
  my $page = do { local $/; <$fh> };
  return 1 if !defined $page || index($page, 'Mode chosen: ' . mode_text() . loaded() . "\n") < 0;
  return $now - (stat($fh))[9] >= 3600;
}

# ---- the commands ----------------------------------------------------------

{
  my @a = sort { length $b <=> length $a || $a cmp $b }
    grep { /\A[A-Za-z][A-Za-z0-9_-]{1,31}\z/ && $_ ne 'arch' } split(/ /, opt('accounts', ''));
  my $re = join('|', map { quotemeta } @a);
  $ACCT = qr/(?:$re)/ if @a;
}
load_expected();

# The file in which the last run stopped, if it is still there.
sub place {
  my (@f) = @_;
  my ($j) = grep { $f[$_]{node} eq $AT{node} && ($f[$_]{id} eq $AT{head} || $AT{head} eq '-')
    && $f[$_]{size} >= $AT{pos} } 0 .. $#f;
  return $j;
}

# It is gone: from the last run to the first record of a file that is newer
# nothing can be read.
sub lost_place {
  my (@f) = @_;
  my $last = $AT{read} || $AT{since};
  my ($next) = sort { $a <=> $b } grep { defined $_ && $_ > $last } map { any_time($_->{head}) } @f;
  gap($last, defined $next ? $next : $now, 'rotated');
}

# What is new since the place the store remembers. Where that place is gone
# (rotated away, or the log emptied), all that is left is read, and of it the
# lines after the last one counted.
sub read_new {
  my $src = opt('source', 'auditd');
  if ($src eq 'none') { gap($AT{read} || $AT{since}, $now, 'off'); return }
  ($before, $heard) = @AT{qw(before heard)};
  ($down, $up, $why) = split(/ /, $AT{up}) if defined $AT{up};
  my @f = open_logs(opt('log', ''));
  if (@f) {
    my ($at, $i) = (0, $#f);
    my $from = any_time($f[-1]{head});
    if (defined $AT{node}) {
      my $j = place(@f);
      if (defined $j) { ($i, $at) = ($j, $AT{pos}) }
      else {
        $AFTER = $AT{lastid} if defined $AT{lastid};
        ($down, $up, $before, $heard) = ();
        lost_place(@f);
      }
    }
    elsif (defined $from && $from < $AT{since}) { $AT{since} = $from }
    for (; $i >= 0; $i--) {
      @AT{qw(node head pos)} = (@{$f[$i]}{qw(node id)}, read_from($f[$i], $at, 0, 1));
      last if $f[$i]{more};
      $at = 0;
    }
    $AFTER = '';
    gap($f[0]{wrote}, $now, 'stalled') if $src eq 'auditd' && stalled(@f);
  }
  elsif ($src eq 'auditd') { gap($AT{read} || $AT{since}, $now, 'nolog') }
  delete @AT{qw(up before heard)};
  $AT{heard} = $heard if defined $heard;
  $AT{up} = "$down $up $why" if defined $up;
  $AT{before} = $1 if defined $before && $before =~ /\b(msg=audit\(\d+\.\d+:\d+\))/;
  gap($AT{read} || $AT{since}, $now, 'away') if $src eq 'ring';
  # A boot empties the kernel's log and starts its numbers again.
  my $boot = opt('bootid', '-');
  my $same = ($AT{ring_boot} || '') eq $boot;
  ring_forget() unless $same;
  my $ring = read_ring($same && defined $AT{ring} ? $AT{ring} : '', 0, 1);
  delete $AT{ring};
  $AT{ring} = $ring if length $ring;
  $AT{ring_boot} = $boot;
  ring_forget() if keys %RINGID > 5000;
}

# auditd writes the records of cron's own sessions every minute. Where it runs
# and its log stands still, it has suspended itself.
sub stalled { my ($f) = @_; return $f && $now - $f->{wrote} > 900 }

# The mode chosen now, from the time it was chosen.
sub note_mode {
  my $m = opt('mode', '');
  return if !length $m || (@MODE && $MODE[-1][1] eq $m);
  my $t = opt('mode_since', $now);
  $t = $AT{read} if @MODE && ($AT{read} || 0) > $t;
  push @MODE, [$t > $now ? $now : $t, $m];
  shift @MODE while @MODE > 50;
}

# The restarts of the server that are known: those the runs saw, and the last.
# Beside each the time of the last run before it, also of one that could not
# save anything: a full disk stops auditd and the store alike, not the server.
# Each boot has a name: its time moves when the clock is set, or the server stood
# still for a while.
sub note_boot {
  my ($boot, $id) = (opt('boot', 0), opt('bootid', '-'));
  return if !$boot || ($AT{boot_id} || '') eq $id;
  $AT{boot_id} = $id;
  my ($ran, $start) = ($AT{read} || 0, opt('started', 0));
  $ran = !$start || $start < $ran ? $ran : $start < $boot ? $start : 0;
  push @BOOT, [$boot, $ran < $boot ? $ran : 0];
  shift @BOOT while @BOOT > 50;
  once_ends("$boot.000:0");
}

sub cmd_update {
  my $had = load_store();
  $AT{since} = $now unless $had && $AT{since};
  # the numbers of the kinds start again with a new store: old counts say nothing
  if ($had) { apply_hours() }
  else { unlink "$dir/days/$_" for day_files() }
  note_mode();
  note_boot();
  load_windows();
  dropped();
  read_new();
  $AT{read} = $now;
  $AT{"by_$_"} = ($AT{"by_$_"} || 0) + $BY{$_} for keys %BY;
  @WIN = grep { $_->[4] ne 'open' } @WIN;
  @PEND = hour_rows();
  $AT{run}++;
  prune_kinds();
  classify($now - 86400, 0);
  save_store();
  apply_hours();
  if (my @go = old_days()) {
    save_store();
    unlink "$dir/days/$_" for @go;
  }
  my @u = grep { $_->{told} eq '-' && $_->{count} && $_->{class} ne 'expected' } @ORDER;
  write_file("$dir/summary.txt", summary()) if $lines || page_is_old();
  # blind for a quarter of an hour now: somebody has to be told
  my ($blind) = map { $_->[2] } grep { $_->[1] == $now && $now - $_->[0] > 900 && $_->[2] =~ /\A(?:away|stalled|nolog)\z/ } @GAP;
  $blind = '-' unless defined $blind;
  printf "%d %d %d %d %s\n", scalar(grep { $_->{verdict} eq 'DENIED' } @u),
    scalar(grep { $_->{verdict} eq 'ALLOWED' } @u), $lines, $AT{next} - 1, $blind;
  return 0;
}

sub cmd_digest {
  load_store();
  my @k = grep { $_->{told} eq '-' && $_->{count} && $_->{id} <= opt('upto', 0) && !length expected($_) } @ORDER;
  forget_kinds();
  for (@k) { @{$_}{qw(passcount class)} = (0, 'new'); note_kind($_) }
  print "AppArmor met something new on this server.\n\n",
    'Mode chosen: ', mode_text(), 'Every time here is by the clock of this server (', clock(), ").\n",
    blocks('New', ', in the next mails'),
    "\nA kind is mailed when it is new, and again when it asks for another sort of access. The whole picture, with the expected ones: armorreport\n";
  return 0;
}

# Told is what the mail named, and no more: the rest goes with the next one. At
# OFF nothing is mailed, now or later.
sub cmd_told {
  load_store();
  my $how = opt('how', 'mail');
  my @k = grep { $_->{told} eq '-' && $_->{count} && $_->{id} <= opt('upto', 0) && !length expected($_) } @ORDER;
  if ($how ne 'off') {
    @k = map { my $v = $_; named([grep { $_->{verdict} eq $v } @k], 'count') } qw(DENIED ALLOWED);
  }
  $_->{told} = "$how:$now" for @k;
  save_store();
  return 0;
}

# The standing summary for a script: the table --since prints.
sub cmd_table {
  load_store() or return 3;
  print text_lines();
  return 0;
}

# The answer, and its exit status. The notes are for a script that has to know
# what the answer stands on: they come before the kinds, as comments. Nothing
# found in a period that was not read whole is no answer.
sub print_answer {
  my ($head, $newtitle, $doubt, @note) = @_;
  my $bad = grep { $_->{class} eq 'new' || $_->{class} eq 'known' } @ORDER;
  print STDERR bad_list();
  if (opt('lines', '') eq 'YES') { print @note, text_lines() }
  else {
    my $k = blocks($newtitle);
    print $head, length $k ? $k : "\nNo refusal was found.\n", "\n",
      $bad ? "$bad kind(s) not on the expected list.\n" : "Nothing outside the expected list.\n";
  }
  return 1 if $bad;
  return 0 unless length $doubt;
  print STDERR "This does not say that nothing was refused. $doubt\n";
  return 3;
}

# The counts by the hour, from the hour that holds the time asked for: the
# files of the days, what the last run could not put there yet, and what was
# read just now. Also how many lines are of a kind the store has forgotten.
sub from_hours {
  my ($since) = @_;
  my $lost = 0;
  my %id = map { $_->{id} => $_ } @ORDER;
  my (%sum, %days);
  my $h0 = $since - $since % 3600;
  s/\.tsv\z// for my @files = day_files();
  $days{$_} = 1 for @files, map { day_of($_->[0]) } @PEND, hour_rows();
  for my $d (sort keys %days) {
    next if $d lt day_of($h0);
    my ($run, $h) = read_day($d);
    add_hours($h, grep { day_of($_->[0]) eq $d } ($run < $AT{run} ? @PEND : ()), hour_rows());
    for my $hr (grep { $_ >= $h0 } keys %$h) {
      for my $id (keys %{$h->{$hr}}) {
        my ($n, $p, $f, $e) = @{$h->{$hr}{$id}};
        next if $e < $since;
        if (!$id{$id}) { $lost += $n + (opt('passes', '') eq 'YES' ? $p : 0); next }
        my $s = $sum{$id} ||= [0, 0, $f, $e];
        $s->[0] += $n;
        $s->[1] += $p;
        $s->[2] = $f if $f < $s->[2];
        $s->[3] = $e if $e > $s->[3];
      }
    }
  }
  my @k = grep { $sum{$_->{id}} } @ORDER;
  forget_kinds();
  for my $r (@k) {
    my $s = $sum{$r->{id}};
    @{$r}{qw(count passcount)} = @{$s}[0, 1];
    @{$r}{qw(first last)} = @{$s}[2, 3];
    @{$r}{qw(passfirst passlast)} = @{$s}[2, 3];
    note_kind($r);
  }
  return ($h0, $lost);
}

sub cmd_since {
  my $since = opt('since', 0);
  my $src = opt('source', 'auditd');
  my $had = load_store();
  my %first = map { $_ => $K{$_}{first} } keys %K;
  load_windows();
  note_mode();
  note_boot();
  dropped();
  my @f = open_logs(opt('log', ''));
  my $from = @f ? any_time($f[-1]{head}) : undef;
  removed(@f);
  lost_place(@f) if @f && defined $AT{node} && !defined place(@f);
  my ($how, $window, $lost);
  # Fewer files than auditd keeps: none was thrown away yet, so the files are
  # all there is. Not where the store knows of an earlier time: then somebody
  # emptied the log.
  my $reach = (@f && ((defined $from && $from <= $since)
      || (@f < opt('num_logs', 5) && !($had && defined $from && $AT{since} < $from))))
    || (!@f && $src eq 'ring');
  my $kept = $had && ($AT{hours_from} || $AT{since}) <= $since;
  # Where the log was emptied, or a file of it taken away, within the period, the
  # files that are left hold less than the store counted in time.
  # So do they where the kernel's own log had lines of it, and has them no longer.
  my $gone = ring_gone();
  $gone = 0 if $gone < $since;
  my $torn = $gone || grep { $_->[1] >= $since && $_->[2] =~ /\A(?:rotated|removed)\z/ } @GAP;
  if ($reach && !($torn && $kept)) {
    gap($since, $gone, 'away') if $gone;
    forget_kinds();
    $AT{next} = 1;
    # what was before the oldest record nobody knows, but for a server that had
    # only just started
    if (defined $from && $from > $since) {
      my $boot = opt('boot', 0);
      gap($since, $from, 'begins') unless $boot <= $since && $from - $boot <= $NEAR;
    }
    read_from($_, 0, $since, 0) for reverse @f;
    gap($since, $now, 'away') if $src eq 'ring';
    read_ring('', $since, 0);
    ($how, $window) = ('Every line that is left since then was read again.', 'exact');
  }
  elsif ($kept) {
    read_new();
    (my $h0, $lost) = from_hours($since);
    $how = 'The log itself no longer holds that time whole: these are the counts kept by the hour, from '
      . when($h0) . '.';
    $window = 'hours';
  }
  else {
    print STDERR 'Nothing is kept from that far back', ($had ? ', only from ' . when($AT{hours_from} || $AT{since}) : ''), ".\n";
    return 3;
  }
  # auditd came back, and no record has followed yet
  daemon_gap(0) if defined $up;
  if ($src eq 'auditd' && @f) {
    if (defined $heard) { heard($now) }
    else { gap($since, $now, 'stalled') }
  }
  my @doubt = map { gap_text($_) } grep { $_->[1] >= $since } @GAP;
  push @doubt, "$lost line(s) of that time are of kinds that are no longer kept." if $lost;
  push @doubt, once_text($since);
  my $doubt = join(' ', @doubt);
  $window = 'incomplete' if length $doubt;
  my %m = modes();
  classify($since, opt('passes', '') eq 'YES');
  for my $r (@ORDER) {
    my $was = $first{key(@{$r}{qw(verdict profile operation name program)})};
    $r->{class} = 'known' if $r->{class} eq 'new' && $was && $was < $since;
  }
  return print_answer('AppArmor since ' . when($since) . ' by the clock of this server (' . clock() . ").\nMode chosen: "
    . mode_text() . loaded() . "\n$how" . (length $doubt ? " $doubt" : '') . "\n", 'New since then', $doubt,
    '#note mode ' . opt('mode', '-') . "\n" . (length opt('asked', '') ? '#note asked ' . opt('asked', '') . "\n" : ''),
    '#note profiles ' . join(' ', map { "$_=$m{$_}" } sort keys %m) . "\n",
    "#note window $window\n", "#note source $src\n", '#note dropped ' . opt('lost', 0) . "\n");
}

# Saved files. A file the reader cannot make sense of is said, never passed over
# as one without a refusal.
sub cmd_read {
  my $odd = 0;
  for my $p (@file) {
    if (!-f $p) { print STDERR "Not a plain file: $p\n"; return 3 }
    open(my $fh, '<', $p) or do { print STDERR "Cannot read $p: $!\n"; return 3 };
    my $any = 0;
    while (my $l = <$fh>) {
      $any = 1 if !$any && $l =~ /\baudit\(\d+\.\d+:\d+\)/;
      next if index($l, 'apparmor="') < 0;
      my ($t) = id_audit($l);
      if (!defined $t) {
        # the kernel's own lines, as dmesg prints them or as syslog keeps them
        (my $k = $l) =~ s/\A.{0,80}? kernel: (?=\[)//;
        ($t) = id_ring($k);
      }
      if (defined $t) { count_line($l, $t, 0) }
      elsif ($l =~ /apparmor="(?:ALLOWED|DENIED|KILLED)"/ && $l !~ /\A(?:node=\S+ )?type=\w+ msg=audit\(/) { $odd++ }
    }
    close($fh);
    if (!$any) { print STDERR "No line of an audit log in $p\n"; return 3 }
  }
  classify(0, 0);
  return print_answer('AppArmor lines of ' . scalar(@file) . ' file(s), times by the clock here (' . clock() . ").\n", 'Found',
    $odd ? "$odd line(s) speak of a refusal in a form this reader does not know." : '');
}

my %CMD = (update => \&cmd_update, digest => \&cmd_digest, told => \&cmd_told, since => \&cmd_since,
  read => \&cmd_read, table => \&cmd_table);
if (!$CMD{$cmd}) { print STDERR "unknown command\n"; exit 2 }
exit $CMD{$cmd}->();
AA_PERL
}

_check_root() {
  if [ "$(id -u)" -eq 0 ]; then
    # shellcheck disable=SC1091
    [ -e "/root/.barracuda.cnf" ] && source /root/.barracuda.cnf
    chmod a+w /dev/null
  else
    echo "ERROR: This script should be run as a root user"
    exit 2
  fi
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

# The mode this box is in, or nothing: what the last barracuda upgrade applied and
# since when, since a mode asked for later is not in force yet. Where no upgrade
# has written that down, the marker files say it. What is asked for goes beside it
# where it differs. Reads the control file itself: --run asks before it is loaded.
# In a guest that can load no profile nothing is refused, whatever the kernel says.
_aa_mode() {
  _apparmor_resolve
  _ASKED=""
  if [ -n "${_aaDone}" ]; then
    _MODE="${_aaDone}"
    _MODE_SINCE="${_aaDoneAt}"
  else
    _MODE="${_aaMarks}"
    _MODE_SINCE="${_aaMarksAt}"
  fi
  [ "${_aaAsked}" = "${_MODE}" ] || _ASKED="${_aaAsked}"
  [ "$(cat "${_AA_ON}" 2> /dev/null)" = "Y" ] && [ -e "${_AA_PROFILES}" ] || return 1
  case "${_MODE}" in enforce|complain) return 0 ;; esac
  return 1
}

# What is asked for and not applied, for the answer that nothing is read.
_aa_asked_text() {
  case "${_ASKED}" in
    enforce|complain) echo " The ${_ASKED} mode is asked for: the coming barracuda upgrade applies it, and it can need a reboot (boa info says so)." ;;
    undecided) echo " _APPARMOR_MODE in /root/.barracuda.cnf does not hold a mode." ;;
    "") case "${_aaDone}" in enforce|complain) echo " The ${_aaDone} mode is applied and not in force: boa info says what is left to do." ;; esac ;;
  esac
}

# Saved files are read on any machine, by any user, with nothing kept.
if [ "${_ACT}" = "read" ]; then
  [ "${#_READ[@]}" -gt 0 ] || { _usage >&2; exit 2; }
  _args=()
  for _f in "${_READ[@]}"; do _args+=("file=${_f}"); done
  _aa_reader read "expected=${_EXPECTED}" "lines=${_LINES}" "${_args[@]}"
  exit $?
fi

if [ "${_ACT}" = "run" ]; then
  # First of all: a box with no mode chosen has nothing to read, and nothing
  # is written on it.
  _aa_mode || exit 0
  _check_root
  [ "${_USE_APPARMOR_GUARD}" = "NO" ] && exit 0
else
  _check_root
  if ! _aa_mode; then
    echo "AppArmor is off on this server, or no mode is chosen: nothing is refused and nothing is recorded.$(_aa_asked_text)" >&2
    exit 3
  fi
fi

if [ "${_ACT}" = "show" ]; then
  _f="${_pthDat}/summary.txt"
  [ "${_LINES}" = "YES" ] && _f="${_pthDat}/kinds.tsv"
  if [ ! -e "${_f}" ]; then
    echo "Nothing was read yet: the first summary comes within five minutes of AppArmor's start." >&2
    exit 3
  fi
  if [ "${_LINES}" = "YES" ]; then
    _aa_reader table "dir=${_pthDat}"
    exit $?
  fi
  cat "${_f}"
  exit 0
fi

# Where the lines are: auditd's log; the kernel's own while auditd is away;
# nowhere, where auditd runs and is told to write no log.
_aa_source() {
  _SOURCE=auditd
  if ! pgrep -x auditd > /dev/null 2>&1; then
    _SOURCE=ring
  elif grep -qiE '^[[:space:]]*write_logs[[:space:]]*=[[:space:]]*no' "${_AUDIT_CNF}" 2> /dev/null; then
    _SOURCE=none
  fi
}

# Octopus's own marker, for a box whose octopus writes no window of its
# times yet. A pass can begin and end between two reads, so every minute's
# start notes since when the marker is there, and the next read takes the
# note away. A marker left by a killed run says nothing, so one of the
# installer's processes has to be there too.
_aa_octopus() {
  local _t
  _OCTOPUS_ON=0
  [ -e "/root/.turn_off_apparmor_in_octopus.cnf" ] || return 0
  pgrep -u root -U root -f "^(/[^ ]*/)?bash (-c )?/(var/backups|var/opt/boa-dist)/OCTOPUS\.sh\.txt" > /dev/null 2>&1 \
    || return 0
  _t="$(stat -c %Y /root/.turn_off_apparmor_in_octopus.cnf 2> /dev/null)"
  [[ "${_t}" =~ ^[0-9]+$ ]] || return 0
  _OCTOPUS_ON=1
  _OCTOPUS="${_t}"
}

_aa_args() {
  local _t
  _aa_source
  _aa_octopus
  _t="$(tr -dc '0-9' 2> /dev/null < "${_OCTNOTE}")"
  [ -n "${_t}" ] && _OCTOPUS="${_t}"
  _ARGS=("dir=${_pthDat}" "expected=${_EXPECTED}" "log=${_AUDIT_LOG}" "ring=${_RING}"
    "profiles=${_AA_PROFILES}" "mode=${_MODE}" "mode_since=${_MODE_SINCE}" "asked=${_ASKED}" "source=${_SOURCE}"
    "octopus=${_OCTOPUS}" "octopus_on=${_OCTOPUS_ON}"
    "accounts=$(find -H /data/disk -mindepth 1 -maxdepth 1 -type d -printf '%f ' 2> /dev/null)"
    "boot=$(awk '/^btime /{print $2}' /proc/stat 2> /dev/null)"
    "bootid=$(cat /proc/sys/kernel/random/boot_id 2> /dev/null)"
    "hz=$(getconf CLK_TCK 2> /dev/null)" "kernel=$(uname -r)" "started=${_STARTED}"
    "num_logs=$(sed -n 's/^[[:space:]]*num_logs[[:space:]]*=[[:space:]]*\([0-9]*\).*/\1/p' "${_AUDIT_CNF}" 2> /dev/null | tail -n 1)"
    "lost=$(auditctl -s 2> /dev/null | sed -n 's/^lost[ =]*\([0-9]*\).*/\1/p')")
}

# When the last run began, whatever became of it.
_STARTED="$(stat -c %Y "${_STAMP}" 2> /dev/null)"

# The kernel's own log goes through a file, never through a shell's words:
# its names are other people's. The reader's errors lie beside it, since a
# full disk under the store is one of them.
_RING="$(mktemp /run/apparmor_guard.tmp.XXXXXX)" || exit 3
_AERR="${_RING}.err"
trap 'rm -f "${_RING}" "${_AERR}"' EXIT

_ring_fill() {
  LC_ALL=C dmesg 2> /dev/null | LC_ALL=C grep -a 'audit: type=1400 ' > "${_RING}"
}

if [ "${_ACT}" = "since" ]; then
  _T="$(date -d "${_SINCE}" +%s 2> /dev/null)"
  if ! [[ "${_T}" =~ ^[0-9]+$ ]]; then
    echo "Not a time: ${_SINCE}" >&2
    exit 2
  fi
  if [ "${_T}" -gt "$(date +%s)" ]; then
    echo "That time is still to come: $(date -d "@${_T}")" >&2
    exit 2
  fi
  # a line on its way through auditd gets a moment to reach the file
  sleep 1
  _ring_fill
  _aa_args
  if [ "${_SOURCE}" = "none" ]; then
    echo "auditd is told to write no log (_DISABLE_AUDITD_LOGS): no refusal is recorded." >&2
    exit 3
  fi
  _aa_reader since "since=${_T}" "lines=${_LINES}" "passes=${_PASSES}" "${_ARGS[@]}"
  exit $?
fi

###
### Atomic lock/unlock to prevent TOCTOU race
###
_manage_single_lock() {
  _SELF_NAME="apparmor_guard.sh"
  for _L in "/opt/local/bin/lock.inc" "/opt/local/lib/lock.inc"; do
    # shellcheck disable=SC1090 # one of the two fixed lock.inc paths
    [ -r "${_L}" ] && . "${_L}" && break
  done
  if [ -n "${_SINGLE_INSTANCE_LIB_VER:-}" ] && command -v _single_instance_lock >/dev/null 2>&1; then
    _single_instance_lock
  else
    _CNT=$(pgrep -u root -U root -fc "(^|(^| )[^ ]*bash )[^ ]*/${_SELF_NAME//./\\.}( |$)")
    if (( _CNT > 2 )); then
      echo "Too many ${_SELF_NAME} running $(date) (count=${_CNT})" >> /var/log/boa/too.many.log
      exit 0
    fi
  fi
}
_manage_single_lock

mkdir -p "${_pthDat}"
chmod 0700 "${_pthDat}"
# what a run that was killed outright left there
find /run -maxdepth 1 -name 'apparmor_guard.tmp.*' -mmin +60 -delete 2> /dev/null

_aa_octopus
[ "${_OCTOPUS_ON}" = "1" ] && [ ! -s "${_OCTNOTE}" ] && echo "${_OCTOPUS}" > "${_OCTNOTE}"

# Every five minutes, unless --force. minute.sh starts us on the first pass
# of each minute, and the half minute keeps a start a second early or late
# from moving the run by a minute.
if [ "${_FORCE}" != "YES" ] && [ -e "${_STAMP}" ] \
  && [ -z "$(find "${_STAMP}" -mmin +4.5 2>/dev/null)" ]; then
  exit 0
fi
touch "${_STAMP}"

renice 19 -p $$ &> /dev/null
command -v ionice > /dev/null 2>&1 && ionice -c3 -p $$ &> /dev/null

###
### Load + normalize _INCIDENT_REPORT
###
###   OFF  == Total silence, no email alerts
###   ALL  == Very noisy, good for debugging
###   MINI == Only the most important alerts (default)
###   CRIT == Only critical if _lvl=ALERT
###
_normalize_incident_report() {
  : "${_INCIDENT_REPORT:=MINI}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT^^}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT//[^A-Z]/}"
  case "${_INCIDENT_REPORT}" in
    NO)   _INCIDENT_REPORT="OFF"  ;;
    YES)  _INCIDENT_REPORT="MINI" ;;
    OFF|ALL|MINI|CRIT) : ;;
    *)    _INCIDENT_REPORT="MINI" ;;
  esac
}
_normalize_incident_report

# How an alert goes out now: "off" (no address, the level keeps it out, or a
# box lock.inc never mails from), "held" (a fresh boot, a BOA pass or the
# ratelimit holds it back) or "send". ${1} = the seconds between two mails,
# ${2} = which mails those are.
_mail_way() {
  # the grace check sets the level to OFF: for this question only, or the next
  # one in the same run would take it for the operator's
  local _INCIDENT_REPORT="${_INCIDENT_REPORT}"
  _MAIL_WAY=send
  if [ -z "${_MY_EMAIL}" ]; then
    _MAIL_WAY=off
    return
  fi
  # Something new is heard at the default level (MINI); this guard has no
  # ALERT tier of its own.
  case "${_INCIDENT_REPORT}" in
    OFF|CRIT) _MAIL_WAY=off; return ;;
  esac
  # The grace check also fails for good on a box without csf or without the
  # Master's alias: no alert ever goes out there, so the kinds are marked.
  if command -v _check_uptime_grace_period >/dev/null 2>&1 \
    && ! _check_uptime_grace_period >/dev/null; then
    if [ ! -x "/usr/sbin/csf" ] \
      || [ ! -e "/var/aegir/.drush/hm.alias.drushrc.php" ]; then
      _MAIL_WAY=off
    else
      _MAIL_WAY=held
    fi
    return
  fi
  if command -v _incident_email_ratelimit >/dev/null 2>&1 \
    && ! _incident_email_ratelimit "${2:-apparmor-guard}" "${1}"; then
    _MAIL_WAY=held
  fi
}

_mail_send() {
  local _subject="${1}" _hName
  _hName="$(tr -d '\n' 2>/dev/null < /etc/hostname)"
  [ -n "${_hName}" ] || _hName="$(hostname -f 2>/dev/null)"
  s-nail -s "Incident Report: ${_subject} on ${_hName} at $(date)" ${_MY_EMAIL}
}

# One older copy of the log is kept past 1 MiB.
if [ -n "$(find "${_pthOml}" -size +1024k 2> /dev/null)" ]; then
  mv -f "${_pthOml}" "${_pthOml}.1" 2> /dev/null
fi

# The incident log names files of the accounts: it is root's alone, from its
# first line on. Every line for it comes through here, on stdin.
_oml_add() {
  [ -e "${_pthOml}" ] || ( umask 077; : >> "${_pthOml}" )
  chmod 0600 "${_pthOml}" 2> /dev/null
  cat >> "${_pthOml}"
}

# A reader that sees nothing would look like a box where nothing is refused:
# that is said once a day, by a mail of its own, and in the log at once even
# where the mail has to wait. ${1} = the file that marks the day, ${2} = what
# happened, ${3} = the mail's subject.
_blind_notice() {
  local _day
  _day="$(date +%F)"
  grep -qx "${_day} mailed" "${1}" 2> /dev/null && return 0
  if ! grep -qx "${_day} logged" "${1}" 2> /dev/null; then
    echo "$(date) APPARMOR: ${2}" | _oml_add
    echo "${_day} logged" > "${1}"
  fi
  _mail_way 3600 "apparmor-${1##*.}"
  [ "${_MAIL_WAY}" = "held" ] && return 0
  echo "${_day} mailed" > "${1}"
  [ "${_MAIL_WAY}" = "send" ] && echo "${2}" | _mail_send "${3}"
  return 0
}

_ring_fill
_aa_args
_out="$(_aa_reader update "${_ARGS[@]}" 2> "${_AERR}")"
_rc=$?
read -r _nDen _nAll _nLin _upto _blind <<< "${_out}"

if [ "${_rc}" -ne 0 ] || ! [[ "${_upto}" =~ ^[0-9]+$ ]]; then
  _err="$(tr -cd '[:print:]\n' 2> /dev/null < "${_AERR}" | head -n 3 | cut -c1-200)"
  _say "READERFAIL rc=${_rc} ${_err}"
  _blind_notice "${_RFAIL}" \
    "The reader of AppArmor's lines failed (exit ${_rc}), so no refusal is counted until it works: ${_err}" \
    "AppArmor's refusals cannot be read"
  exit 0
fi
rm -f "${_RFAIL}"
[ "${_OCTOPUS_ON}" = "1" ] || rm -f "${_OCTNOTE}"
case "${_blind}" in
  stalled)
    _blind_notice "${_BLIND}" \
      "auditd runs, but has written nothing for a quarter of an hour. It suspends itself for good once its disk was nearly full, and until it is restarted no refusal of AppArmor is recorded. Look at the free space, then: service auditd restart" \
      "auditd has stopped writing its log"
    ;;
  away)
    _todo="Start it: service auditd start"
    [ -x "/usr/sbin/auditd" ] || [ -x "/sbin/auditd" ] || _todo="Its package is not installed, and every barracuda upgrade tries to install it"
    _blind_notice "${_BLIND}" \
      "auditd does not run, so most refusals of AppArmor are not recorded. ${_todo}" \
      "auditd does not run"
    ;;
  nolog)
    _blind_notice "${_BLIND}" \
      "auditd runs, but its log is not at ${_AUDIT_LOG}, so no refusal of AppArmor is read. Look at log_file in ${_AUDIT_CNF}. If the files were taken away, then: service auditd restart" \
      "auditd's log is not at its place"
    ;;
  *) rm -f "${_BLIND}" ;;
esac
_say "READ lines=${_nLin} untold refused=${_nDen} untold allowed=${_nAll} source=${_SOURCE} mode=${_MODE}"

# Kinds nobody was told of yet go out in one mail: at most one an hour while
# something is refused, one a day for what complain mode let through. What is
# held back goes with the next one.
if (( _nDen + _nAll > 0 )); then
  _cool="${_INCIDENT_EMAIL_COOLDOWN_SECS//[^0-9]/}"
  if [ -z "${_cool}" ]; then
    _cool=86400
    (( _nDen > 0 )) && _cool=3600
  fi
  _mail_way "${_cool}"
  _say "MAIL way=${_MAIL_WAY}"
  if [ "${_MAIL_WAY}" = "send" ]; then
    _body="$(_aa_reader digest "upto=${_upto}" "${_ARGS[@]}" 2> /dev/null)"
    if (( _nDen > 0 )); then
      _subject="AppArmor refused ${_nDen} new kind(s) of access"
      (( _nAll > 0 )) && _subject="${_subject}, would refuse ${_nAll} more"
    else
      _subject="AppArmor would refuse ${_nAll} new kind(s) of access in enforce mode"
    fi
    { echo "$(date) ${_subject}"; echo "${_body}"; echo; } | _oml_add
    if printf '%s\n' "${_body}" | _mail_send "${_subject}"; then
      rm -f "${_MFAIL}"
      _aa_reader told "upto=${_upto}" how=mail "${_ARGS[@]}"
    elif [ "$(cat "${_MFAIL}" 2> /dev/null)" != "$(date +%F)" ]; then
      # tried once more by the next digest, then the log is the record
      date +%F > "${_MFAIL}"
      echo "$(date) INFO: that mail failed, the next one carries it again" | _oml_add
      _say "MAILFAIL"
    else
      echo "$(date) INFO: that mail failed again" | _oml_add
      _aa_reader told "upto=${_upto}" how=mailfail "${_ARGS[@]}"
    fi
  elif [ "${_MAIL_WAY}" = "off" ]; then
    _aa_reader told "upto=${_upto}" how=off "${_ARGS[@]}"
  fi
fi

exit 0
