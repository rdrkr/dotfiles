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
# group, runs the tmux client as its child, and takes on the pane's command (as
# $0) and directory on SIGUSR1, sent by rex.conf's window-renamed hook and by
# chpwd in .zshrc.

use strict;
use warnings;
use POSIX qw(setpgid tcsetpgrp ttyname);

my ($tmux, $socket, $config) = @ARGV;
die "usage: $0 TMUX SOCKET CONFIG\n" unless defined $config;

## tmux and its global options, shared by the client and the queries
my @tmux = ($tmux, '-L', $socket);

## the hook in rex.conf signals this process through the server's environment
$ENV{REX_TMUX_LEADER} = $$;

$0 = 'tmux';

## the client's name in tmux: its terminal
my $tty = ttyname(0);

## the command and directory Rex was last shown
my ($shown_name, $shown_path) = ('', '');

# Moves to a directory and has tmux redraw the status line, because Rex only
# looks at the foreground process again after the terminal prints something.
sub show_in {
    my ($path) = @_;
    chdir $path;
    system { $tmux } @tmux, 'refresh-client', '-S', '-t', $tty;
}

# Makes this process mirror the command and directory of tmux's only pane. The
# command is the window's name (see rex.conf): pane_current_command could catch
# a short-lived helper, and no rename would follow to correct it.
sub mirror_pane {
    open(my $out, '-|', @tmux, 'display-message', '-p',
        "#{window_name}\n#{pane_current_path}") or return;
    chomp(my ($name, $path) = <$out>);
    close $out;
    return unless length($name // '') && length($path // '');
    return if $name eq $shown_name && $path eq $shown_path;

    $0 = $name;
    ## Rex tells its app about a new pid or directory but not about a new
    ## argv[0] alone, so step through another directory when only that changed
    if ($path eq $shown_path) {
        show_in($path eq '/' ? '/usr' : '/');
        select(undef, undef, undef, 0.5);
    }
    show_in($path);
    ($shown_name, $shown_path) = ($name, $path);
}

$SIG{USR1} = \&mirror_pane;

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
