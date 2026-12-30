"""The user's own GitHub login, for questions to api.github.com.

With it GitHub answers 5000 questions an hour instead of 60. It comes from
GH_TOKEN / GITHUB_TOKEN or the gh tool, is sent to api.github.com only and
never anywhere else, and DSD_NO_GITHUB_LOGIN=1 leaves it out.
"""

import os
import re
import subprocess

API = "https://api.github.com/"

_token = None


def token():
    """The login, or "" when there is none. Asked once per process."""
    global _token
    if _token is not None:
        return _token
    _token = ""
    if os.environ.get("DSD_NO_GITHUB_LOGIN"):
        return _token
    tok = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN") or ""
    if not tok:
        try:
            out = subprocess.run(["gh", "auth", "token", "--hostname", "github.com"],
                                 capture_output=True, text=True, timeout=5)
            if out.returncode == 0:
                tok = out.stdout.strip()
        except (OSError, subprocess.SubprocessError):
            tok = ""
    _token = tok if re.match(r"^[A-Za-z0-9_]{20,255}$", tok or "") else ""
    return _token


def headers_for(url):
    """The header that carries the login, for a url on api.github.com only."""
    if url.startswith(API) and token():
        return {"Authorization": "Bearer " + token()}
    return {}
