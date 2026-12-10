#!/bin/sh
# Whether sudo would run this very command without asking for a password:
#     sudo_ok.sh <command> [argument ...]        exit 0 when it would
# The one answer every "Authorise with sudo" path goes by: privileged(), the
# pacman command and the rule probe in Backend.qml, aur_sudo.sh and
# pacman_helper.py --via-sudo. sudo is $DSD_SUDO, or the one on PATH.
#
# Classic sudo answers `sudo -n -l <command>` with 0 only when it would run
# the command without asking, so that answer is enough. sudo-rs (the default
# sudo on Ubuntu 26.04) answers 0 whenever a rule allows the command at all,
# password or not (issue #56): there the run's own `sudo -n` then refused,
# and pkexec was never reached. So under sudo-rs a rule must also say
# NOPASSWD for this command, or for ALL — or sudo must not ask anyway, with
# credentials still cached or authentication switched off, which a plain
# `sudo -n true` shows.
#
# Nothing but sudo and the shell's own builtins: the tests run this with a
# PATH that holds only their stand-ins.
sudo=${DSD_SUDO:-sudo}
"$sudo" -n -l "$@" >/dev/null 2>&1 || exit 1
case $("$sudo" -V 2>/dev/null) in
    *sudo-rs*) ;;
    *) exit 0 ;;
esac
name=${1##*/}
"$sudo" -n -l 2>/dev/null | {
    while IFS= read -r line; do
        case $line in
            *NOPASSWD:*ALL*|*NOPASSWD:*"$name"*) exit 0 ;;
        esac
    done
    exit 1
} && exit 0
"$sudo" -n true >/dev/null 2>&1
