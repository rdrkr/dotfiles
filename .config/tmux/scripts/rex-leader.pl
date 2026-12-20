#!/usr/bin/perl
# rex-leader.pl - runs a Rex pane's status-bar tmux client (.config/tmux/rex.conf)
# under a process named after the program running inside tmux.
#
# Usage: rex-leader.pl TMUX SOCKET CONFIG
#   TMUX    full path of the tmux binary
#   SOCKET  the pane's private tmux server name (tmux -L)
#   CONFIG  the tmux configuration file (tmux -f)
#
# Rex picks a pane's tab icon from argv[0] of the leader of the terminal's
# foreground process group. Under tmux that is login or the tmux client, never
# the program in the pane, so this script takes its own foreground process
# group, runs the tmux client as its child, and sets $0 to tmux's
# pane_current_command whenever rex.conf's window-renamed hook sends SIGUSR1.

use strict;
use warnings;
use POSIX qw(setpgid tcsetpgrp);

my ($tmux, $socket, $config) = @ARGV;
die "usage: $0 TMUX SOCKET CONFIG\n" unless defined $config;

## tmux and its global options, shared by the client and the queries
my @tmux = ($tmux, '-L', $socket);

## the hook in rex.conf signals this process through the server's environment
$ENV{REX_TMUX_LEADER} = $$;

$0 = 'tmux';

# Updates $0 to the command running in tmux's only pane.
sub update_name {
    open(my $out, '-|', @tmux, 'display-message', '-p', '#{pane_current_command}') or return;
    my $name = <$out> // '';
    close $out;
    chomp $name;
    $0 = $name if length $name;
}

$SIG{USR1} = \&update_name;

## SIGTTOU would stop this process while it takes the foreground from login
{
    local $SIG{TTOU} = 'IGNORE';
    setpgid(0, 0);
    tcsetpgrp(0, $$);
}

my $client = fork // die "fork: $!\n";
if ($client == 0) {
    exec { $tmux } @tmux, '-f', $config, 'new-session', '-s', 'rex';
    die "exec $tmux: $!\n";
}

## a signal handled during waitpid makes it return early: wait again
while (waitpid($client, 0) == -1 && $!{EINTR}) {}
exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
