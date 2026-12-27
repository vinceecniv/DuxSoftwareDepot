"""Let a package transaction outlive the window that asked for it.

A helper is a child of the shell, through pkexec. When the shell goes away
halfway through — restarted, crashed, logged out — pkexec has the helper sent
SIGTERM and the pipe it reports into closes. Either one used to end the
package manager with it: on a live openSUSE Leap that left two versions of a
package installed and its scriptlet cut short. Nobody is reading any more, but
the work has to be finished.
"""
import json
import os
import signal
import sys


def the_caller():
    """Keep going when asked to stop. Handlers rather than SIG_IGN: an
    ignored signal is inherited by every program and scriptlet started from
    here, a handler is not."""
    for number in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(number, lambda *_: None)


def emit(event):
    """One protocol line. With nobody left to read it, it goes nowhere."""
    try:
        sys.stdout.write(json.dumps(event) + "\n")
        sys.stdout.flush()
    except BrokenPipeError:
        nowhere = os.open(os.devnull, os.O_WRONLY)
        os.dup2(nowhere, sys.stdout.fileno())
        os.close(nowhere)
