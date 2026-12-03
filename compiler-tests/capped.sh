#!/bin/bash
# Run a command with a ceiling on its memory and time, for sweeps over many
# programs: macOS does not enforce `ulimit -v`, so this watches the resident
# memory of the command and every process it started, and stops them past
# CAP_MB (default 4096) or CAP_SECONDS (default 300), or when for CAP_BLIND
# seconds (default 20) it could not find out how much memory that is: no
# command runs without a limit. Exits as the command does; 137 when it was
# stopped, with the reason on stderr.
# The command is this process (exec): a signal sent to it, as coil's cli.sh
# cancels a check with SIGINT, reaches the command itself, which a wrapper
# standing between could not pass on (a script started in the background
# has SIGINT ignored, and bash cannot trap a signal ignored at its start). A
# watcher started first stops it.
# The watcher is the command's child, so as long as the command runs, and no
# longer, it is the watcher's parent: a command that has exited and waits for
# its parent to take note (a zombie, as Python's communicate leaves one until
# the end of its output) is not, nor is another process given its pid. The
# watcher asks that fifty times a second and is gone when the command is, as
# whoever reads the command's output to its end waits for all who hold stderr.
# A process of the watcher's own reads the memory, as that can hang: `ps` did,
# on every process of the machine, for a linker that was stuck, and this
# watched nothing. It asks the system of the command's processes only, by
# proc_info (which libproc is made of) on macOS and /proc on Linux. Perl is
# what every system has that can, and starts in a few milliseconds.
# CAP_ARGV0, when set, is the name the command is run under (its argv[0]),
# for a wrapper that stands in for the command.
# Tested by capped-test.sh.
# Usage: compiler-tests/capped.sh COMMAND ARGS...
perl=/usr/bin/perl
[ -x "$perl" ] || perl=$(command -v perl) || { echo "capped.sh: no perl to watch the command with; not run: $*" >&2; exit 126; }
watcher='
my ($pid, $mb, $sec, $blind, $proc, @what) = @ARGV;
$_ += 0 for $pid, $mb, $sec, $blind;
$SIG{$_} = "IGNORE" for "INT", "QUIT", "TERM", "HUP", "PIPE";
chdir "/";
# Nothing the caller has open but stderr is held open here.
for my $fd (3 .. 255) { if (open(my $f, "<&=$fd")) { close $f } }

# The processes `p` started, and a process'"'"'s resident memory in KB.
my %parents;
sub children {
  my ($p) = @_;
  if ($proc eq "") {
    my $room = "\0" x 65536;
    my $n = syscall(336, 1, 6, $p, 0, $room, 65536);
    return $n > 0 ? grep({ $_ > 0 } unpack("i*", substr($room, 0, $n))) : ();
  }
  opendir(my $tasks, "$proc/$p/task") or return ();
  my @found;
  for my $t (grep { /^\d+$/ } readdir $tasks) {
    if (open(my $f, "<", "$proc/$p/task/$t/children")) { push @found, split(" ", <$f> // "") }
    else { return @{ everyone()->{$p} || [] } }
  }
  @found;
}
# A kernel that does not list a process'"'"'s children: each process names its parent.
sub everyone {
  return \%parents if %parents;
  opendir(my $all, $proc) or return {};
  for my $q (grep { /^\d+$/ } readdir $all) {
    open(my $f, "<", "$proc/$q/stat") or next;
    my $line = <$f> // "";
    push @{ $parents{$1} }, $q if $line =~ /^.*\) \S (\d+)/s;
  }
  \%parents;
}
sub resident {
  my ($p) = @_;
  if ($proc eq "") {
    my $room = "\0" x 96;
    return syscall(336, 2, $p, 4, 0, $room, 96) == 96 ? (unpack("QQ", $room))[1] / 1024 : undef;
  }
  open(my $f, "<", "$proc/$p/status") or return undef;
  my $text = join "", <$f>;
  $text =~ /^VmRSS:\s+(\d+)/m ? $1 : $text =~ /^State:\s+Z/m ? 0 : undef;
}

exit if getppid() != $pid;
my $self = $$;
my ($from, $to, $reader);
pipe($from, $to) or stop("as the watcher has no pipe: $!");
defined($reader = fork) or stop("as the watcher cannot start its reader: $!");
if (!$reader) {
  close $from;
  open(STDERR, ">", "/dev/null");
  while (getppid() == $self) {
    %parents = ();
    my $total = resident($pid);
    if (defined $total) {
      my @tree = ($pid);
      my %seen = ($pid => 1, $self => 1);
      for (my $i = 0; $i < @tree; $i++) {
        for my $c (map { $_ + 0 } children($tree[$i])) {
          next if $seen{$c}++;
          push @tree, $c;
          $total += resident($c) // 0;
        }
      }
      shift @tree;
      syswrite $to, int($total) . " @tree\n";
    }
    select(undef, undef, undef, 0.2);
  }
  exit;
}
close $to;

my ($start, $read, $last) = (time) x 3;
my ($text, $wait, @tree) = ("", "");
vec($wait, fileno($from), 1) = 1;

sub stop {
  my ($why) = @_;
  exit if getppid() != $pid;
  print STDERR "capped.sh: stopped $why: @what\n";
  kill "STOP", $pid;
  kill "KILL", @tree if @tree;
  kill "KILL", $pid;
  kill "KILL", $reader if $reader;
  exit;
}

while (getppid() == $pid) {
  my $ready = $wait;
  if (select($ready, undef, undef, 0.02) > 0) {
    # Once the reader is gone there is nothing to wait for, and no reading.
    sysread($from, $text, 65536, length $text) or $wait = "";
    while ($text =~ s/^(\d+) ([^\n]*)\n//) {
      my $now = int($1 / 1024);
      @tree = split " ", $2;
      $read = time;
      stop("at $now MB (limit $mb MB)") if $now > $mb;
    }
  }
  my $now = time;
  # The machine slept, and so did the reader.
  $read += $now - $last if $now - $last > 5;
  $last = $now;
  stop("after $sec s") if $now - $start > $sec;
  if ($now - $read > 1) {
    # What is no longer there is not what will be stopped, if its pid is another'"'"'s by then.
    @tree = grep { kill 0, $_ } @tree;
    stop("as for $blind s it could not be found out how much memory it uses") if $now - $read > $blind;
  }
}
kill "KILL", $reader;
'
(
  shopt -s execfail
  unset PERL5OPT PERL5LIB PERLLIB PERL5DB
  # CAP_PROC is for the test: where what Linux has at /proc is.
  proc=${CAP_PROC-}
  [ -n "$proc" ] || [ "$OSTYPE" != "${OSTYPE#darwin}" ] || proc=/proc
  exec "$perl" -e "$watcher" $$ "${CAP_MB:-4096}" "${CAP_SECONDS:-300}" "${CAP_BLIND:-20}" "$proc" "$@"
  echo "capped.sh: the watcher could not be started; stopped: $*" >&2
  kill -9 $$
) < /dev/null > /dev/null &
if [ -n "$CAP_ARGV0" ]; then
  argv0=$CAP_ARGV0
  unset CAP_ARGV0
  exec -a "$argv0" "$@"
fi
exec "$@"
