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
import shlex

MAIN = "Desktop Entry"

# Replaced below, or meant for a system-wide install: TryExec and Path name
# places inside the image, DBusActivatable starts a D-Bus service instead of
# Exec, and the visibility keys would keep an app out of the menu that
# someone just asked to have there.
DROPPED = {"Name", "Exec", "Icon", "Type", "TryExec", "Path", "DBusActivatable", "Hidden",
           "NoDisplay", "OnlyShowIn", "NotShowIn", "X-AppImage-Managed", "X-AppImage-Version"}


ASSIGNMENT = re.compile(r"[A-Za-z_]\w*=")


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


def _take_apart(value):
    """(variables, program, arguments) of an Exec value."""
    args = _split_exec(value)
    variables = []
    if args and args[0].rsplit("/", 1)[-1] == "env":
        args = args[1:]
        while args and ASSIGNMENT.match(args[0]):
            variables.append(args.pop(0))
    return variables, args[0] if args else "", args[1:]


def _put_together(variables, program, args):
    before = ["env"] + variables if variables else []
    return " ".join([_quote(a) for a in before] + [_quote(program, always=True)] + [_quote(a) for a in args])


def _exec_line(original, file_path):
    """`original` with its program replaced by the AppImage. Variables set
    through `env NAME=value` in front of it are kept."""
    variables, _program, args = _take_apart(original)
    return _put_together(variables, file_path.replace("%", "%%"), args)


def command(text, file_path):
    """What a launcher runs for an entry that starts this file, as a list;
    [file_path] when the entry does not say."""
    main = next((entries for group, entries in _parse(text or "") if group == MAIN), [])
    variables, program, args = _take_apart(dict(main).get("Exec", ""))
    if program.replace("%%", "%") != file_path:
        return [file_path]
    args = [a.replace("%%", "%") for a in args if not re.fullmatch(r"%[a-zA-Z]", a)]
    return (["env"] + variables if variables else []) + [file_path] + args


def program(text):
    """The file an entry starts."""
    main = next((entries for group, entries in _parse(text) if group == MAIN), [])
    return _take_apart(dict(main).get("Exec", ""))[1].replace("%%", "%")


def parse_options(text):
    """(variables, arguments) of start options as typed: NAME=value first,
    then arguments. ValueError for a quote that is never closed."""
    args = [a.replace("%", "%%") for a in shlex.split((text or "").replace("\n", " "))]
    variables = []
    while args and ASSIGNMENT.match(args[0]):
        variables.append(args.pop(0))
    return variables, args


def change_options(text, old, new):
    """An entry with the start options `old` taken out and `new` put in, in
    every Exec line. All else stays as it is, so it is safe on an entry that
    another program wrote or someone edited."""
    old_variables, old_args = parse_options(old)
    variables, args = parse_options(new)
    lines = []
    for line in text.splitlines():
        m = re.match(r"\s*Exec\s*=\s*(.*)$", line)
        if m:
            has_variables, program, has = _take_apart(m[1])
            has_variables = [v for v in has_variables if v not in old_variables]
            for i in range(len(has) - len(old_args) + 1) if old_args else ():
                if has[i:i + len(old_args)] == old_args:
                    has = has[:i] + has[i + len(old_args):]
                    break
            # Before the files or links a launcher fills in
            at = next((i for i, a in enumerate(has) if re.fullmatch(r"%[fFuU]", a)), len(has))
            line = "Exec=" + _put_together(has_variables + variables, program, has[:at] + args + has[at:])
        lines.append(line)
    return "\n".join(lines) + "\n"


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
    """The entry for `record`, from the text of the one in its image, with
    the start options someone set."""
    text = _build(record, original)
    return change_options(text, "", record["options"]) if record.get("options") else text


def _build(record, original):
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
