"""The menu entry of an installed AppImage, built from the app's own.

An AppImage carries a desktop entry, and what is in it matters: arguments the
app needs to start ("vito serve"), the file types and links it opens (a login
that returns through myapp://), the window class that ties a window to its
icon. So the depot's entry is that one with only the parts changed that must
be: what it starts, its icon, and keys that make no sense for a file in the
user's home.

The entry comes out of a file nobody has vouched for. Whatever it says to
start, the entry written here starts the AppImage itself.
"""
import re

MAIN = "Desktop Entry"

# Replaced below, or meant for a system-wide install: TryExec and Path name
# places inside the image, DBusActivatable starts a D-Bus service instead of
# Exec, and the visibility keys would keep an app out of the menu that
# someone just asked to have there.
DROPPED = {"Name", "Exec", "Icon", "Type", "TryExec", "Path", "DBusActivatable", "Hidden",
           "NoDisplay", "OnlyShowIn", "NotShowIn", "X-AppImage-Managed", "X-AppImage-Version"}


def _parse(text):
    """[(group, [(key, value)])], in the order of the file."""
    groups = []
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("[") and line.endswith("]"):
            groups.append((line[1:-1], []))
            continue
        key, sep, value = line.partition("=")
        if sep and groups:
            groups[-1][1].append((key.strip(), value.strip()))
    return groups


def _split_exec(value):
    """An Exec value as its arguments, following the spec's two layers: the
    file's own backslash escapes, then double quotes."""
    value = re.sub(r"\\(.)", lambda m: {"s": " ", "n": " ", "t": " ", "r": " "}.get(m[1], m[1]), value)
    args, current, quoted, started, i = [], "", False, False, 0
    while i < len(value):
        c = value[i]
        if quoted and c == "\\" and i + 1 < len(value):
            i += 1
            current += value[i]
        elif c == '"':
            quoted = not quoted
            started = True
        elif c in " \t" and not quoted:
            if started:
                args.append(current)
            current, started = "", False
        else:
            current += c
            started = True
        i += 1
    if started:
        args.append(current)
    return args


def _quote(arg, always=False):
    if not always and arg and not re.search(r"""[\s"'\\><~|&;$*?#()`]""", arg):
        return arg
    quoted = '"' + re.sub(r'(["`$\\])', r"\\\1", arg) + '"'
    return quoted.replace("\\", "\\\\")


def _exec_line(original, file_path):
    """`original` with its program replaced by the AppImage. Variables set
    through `env NAME=value` in front of it are kept."""
    args = _split_exec(original)
    before = []
    if args and args[0].rsplit("/", 1)[-1] == "env":
        rest = args[1:]
        assigned = []
        while rest and re.match(r"[A-Za-z_]\w*=", rest[0]):
            assigned.append(rest.pop(0))
        before, args = (["env"] + assigned if assigned else []), rest
    program = _quote(file_path.replace("%", "%%"), always=True)
    return " ".join([_quote(a) for a in before] + [program] + [_quote(a) for a in args[1:]])


def plain(record):
    """An entry for an image that has none that can be read. Also exactly
    what every version up to 2.6.3 wrote, which is how an entry nobody
    touched is told from one someone edited."""
    lines = [
        "[Desktop Entry]",
        "Type=Application",
        f"Name={record['name']}",
        f"Exec=\"{record['file']}\" %U",
        "Terminal=false",
        "X-AppImage-Managed=dankSoftwareDepot",
    ]
    if record.get("icon"):
        lines.append(f"Icon={record['icon']}")
    if record.get("categories"):
        lines.append(f"Categories={record['categories']}")
    return "\n".join(lines) + "\n"


def build(record, original):
    """The entry for `record`, from the text of the one in its image."""
    groups = _parse(original or "")
    main = next((entries for group, entries in groups if group == MAIN), None)
    if not main or not dict(main).get("Exec"):
        return plain(record)
    fields = dict(main)
    icon = record.get("icon") or fields.get("Icon", "")
    lines = [f"[{MAIN}]", "Type=Application", f"Name={record['name']}"]
    for key, value in main:
        base = key.split("[")[0]
        # A translated name belongs to the name it translates
        if base in DROPPED and not (base == "Name" and key != "Name" and fields.get("Name") == record["name"]):
            continue
        lines.append(f"{key}={value}")
    lines.append("Exec=" + _exec_line(fields["Exec"], record["file"]))
    if icon:
        lines.append(f"Icon={icon}")
    if record.get("version"):
        lines.append(f"X-AppImage-Version={record['version']}")
    lines.append("X-AppImage-Managed=dankSoftwareDepot")
    for group, entries in groups:
        if not group.startswith("Desktop Action "):
            continue
        lines += ["", f"[{group}]"]
        for key, value in entries:
            if key == "Exec":
                value = _exec_line(value, record["file"])
            elif key == "Icon":
                if not icon:
                    continue
                value = icon
            lines.append(f"{key}={value}")
    return "\n".join(lines) + "\n"
