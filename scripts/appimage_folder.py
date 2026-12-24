"""Where AppImages are kept, and whether installing one moves the file.

Kept in ~/.local/share/dankSoftwareDepot/appimage-settings.json:

  folder   the folder someone chose; missing for the default
  earlier  folders chosen before it, still looked through: what is in them
           stays where it is
  move     whether the last install moved its file instead of copying it
"""
import json
import os
import subprocess

HOME = os.path.expanduser("~")
SETTINGS = os.path.join(os.environ.get("XDG_DATA_HOME", os.path.join(HOME, ".local/share")),
                        "dankSoftwareDepot", "appimage-settings.json")
DEFAULT = os.path.join(HOME, "AppImages")


def load():
    try:
        with open(SETTINGS) as f:
            found = json.load(f)
        return found if isinstance(found, dict) else {}
    except (OSError, ValueError):
        return {}


def save(settings):
    os.makedirs(os.path.dirname(SETTINGS), exist_ok=True)
    tmp = SETTINGS + ".tmp"
    with open(tmp, "w") as f:
        json.dump(settings, f, indent=1)
    os.replace(tmp, SETTINGS)


def _gearlever():
    """Gearlever's folder, but only when it was pointed somewhere else.

    `dconf read` prints explicitly set values only — a default Gearlever
    install leaves the key unset and answers from its GSettings schema, so
    this is empty far more often than it looks. That is fine: the schema
    default is ~/AppImages, which is also ours.
    """
    try:
        res = subprocess.run(["dconf", "read", "/it/mijorus/gearlever/appimages-default-folder"],
                             capture_output=True, text=True, timeout=5)
        value = res.stdout.strip().strip("'\"")
        if value:
            return os.path.expanduser(value)
    except (OSError, subprocess.SubprocessError):
        pass
    return ""


def default():
    """The folder when none was chosen: ~/AppImages, Gearlever's own default,
    so the two agree on one folder even on a machine that never had it."""
    return _gearlever() or DEFAULT


def current():
    return load().get("folder") or default()


def scanned(folder):
    """The folders whose AppImages are listed, given the current one."""
    folders = [folder, DEFAULT, os.path.join(HOME, "Applications")] + load().get("earlier", [])
    return [d for d in dict.fromkeys(folders) if os.path.isdir(d)]


def choose(path):
    """Use this folder from now on; "" goes back to the default. Raises
    OSError or ValueError when nothing can be put there."""
    settings = load()
    before = current()
    if path:
        path = os.path.normpath(os.path.expanduser(path))
        if not os.path.isabs(path):
            raise ValueError("not a full path: " + path)
        os.makedirs(path, exist_ok=True)
        if not os.access(path, os.W_OK | os.X_OK):
            raise PermissionError("no permission to write in " + path)
        settings["folder"] = path
    else:
        settings.pop("folder", None)
    after = path or default()
    earlier = [d for d in settings.get("earlier", []) + [before] if d not in (after, DEFAULT)]
    settings["earlier"] = list(dict.fromkeys(earlier))
    save(settings)


def remember_move(move):
    settings = load()
    if settings.get("move", False) != move:
        settings["move"] = move
        save(settings)
