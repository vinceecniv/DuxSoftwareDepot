#!/bin/sh
# Stands in for sudo when paru/yay run without a terminal: they call it for
# `pacman -U`, dependency installs and makedepends removal. With "Authorise
# with sudo" on (DSD_AUR_USE_SUDO=1), sudo is used when it would run this very
# command without a password (sudo_ok.sh) — a sudoers line for pacman is enough; otherwise
# polkit draws the prompt (through the DMS agent).
#
# sudo and pkexec are found on the caller's PATH; what they are handed is the
# system's, since sudo passes the caller's PATH on to pacman unless
# secure_path is set, and pacman on to the hooks it runs as root.
sudo_bin=$(command -v sudo)
here=${0%/*}
pkexec_bin=$(command -v pkexec)
PATH=/usr/local/sbin:/usr/local/bin:/usr/bin
export PATH
if [ "$DSD_AUR_USE_SUDO" = 1 ] && [ -n "$sudo_bin" ] && DSD_SUDO=$sudo_bin /bin/sh "$here/sudo_ok.sh" "$@" >/dev/null 2>&1; then
    exec "$sudo_bin" -n "$@"
fi
exec "${pkexec_bin:-pkexec}" "$@"
