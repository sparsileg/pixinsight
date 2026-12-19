"""scripts.py — what pyx knows about the scripts in bin/, read from the scripts themselves.

Each bin/pi-*.sh describes itself in its help block (line 2 to the first blank line):
  - the first paragraph: "pi-x.sh — what it does"
  - the "Usage:" line: the arguments that aren't options ([NAME] = optional)
  - the option lines just under it: "  -x, --long VALUE   description (default: ...)"
  - "Exit codes: 0 ok, 1 ..., 2 ..."
and, optionally, in "#gui" hint lines after the help block (see docs/gui-design.md):
  #gui arg NAME [folder|file|view] [choices=a,b] [fresh] [default=TEXT] ["label=Words"] [cwd]
                     cwd: an optional folder argument that defaults to the folder the script
                     runs in; the form shows one field for both (the folder it runs in);
                     view: an image's identifier in the PixInsight project (#gui pxproject):
                     a dropdown of the project's images (also for an option taking a value)
  #gui option --long [folder|file] [choices=a,b] [repeat] [fresh] [fill=NAME] [default=TEXT]
                     ["label=Words"] [top] [required] [invert] [other]
                     label=: the field's name in the form (else one made from --long or NAME);
                     choices=a:Words,b: a dropdown entry can be named too (no commas in the name);
                     top: the field goes first in the form; required: the form wants a value;
                     other: with choices=, a value of one's own may be typed too
                     (Custom… in the form);
                     invert: for a --no-x flag, a box ticked by default, labelled positively;
                     unticking it gives the flag;
                     the form keeps each field's last value, except:
                     fresh: start empty every time (an override, a one-off action);
                     fill=NAME: start with a value the page works out (see FILLS;
                     fill=default: the default itself, as a value filled in, not a hint);
                     default=TEXT: the default to show, in place of the help's; $PI_X in it is
                     the config's value, and "a|b" means a, or b if a is empty
  #gui one-of --a --b [required] ["label=Name"] ["neither=Label: tooltip"]
                                                a choice of options, as a dropdown; at most one
                                                (or exactly one); label=: the dropdown's name;
                                                neither=: how to name giving none of them
  #gui choice --long VALUE "what it means"     a dropdown entry's meaning, for its tooltip
  #gui confirm --long "question"                ask before running with --long
  #gui omit --long                              leave --long out of the form
  #gui project NAME                             the argument naming the project, for the
                                                one-job-per-project rule
  #gui pxproject                                it works on the PixInsight project chosen at the
                                                top of the page (PI_PROJECT): the form shows it,
                                                and one job at a time works on it
  #gui nocwd                                    it doesn't matter where it runs: no run-in
                                                folder in the form; jobs run in the home folder
  #gui task "Name" --opt VALUE ...              an entry of the Task dropdown
  #gui title "Words"                            its name in the page's list (1-3 words)
  #gui order N                                  its place in the page's list (default 100)
  #gui section "Name"                           it and the scripts after it in the list (by
                                                order) are a group with this heading
  #gui hide                                     not a script for the page (pyx itself)

Run as a program, it checks every script and prints what it read:
  python3 scripts.py [--json] BIN_DIR
Exit codes: 0 ok, 1 a script's help or hints could not be read.
"""

import json
import os
import re
import shlex
import subprocess
import sys

OPTION_RE = re.compile(r"^\s+(?:-(\w), )?(--[A-Za-z0-9][\w-]*)"
                       r"(?: ([A-Z][A-Z0-9_.]*(?:\.\.\.)?))?(?:\s+(.*))?$")
DEFAULT_RE = re.compile(r"\(default:?\s+([^()]*(?:\([^()]*\)[^()]*)*)\)")
HINT_WORDS = {"arg", "option", "one-of", "confirm", "omit", "project", "task", "hide", "order",
              "title", "section", "choice", "nocwd", "pxproject"}
# night: the date (YYYYMMDD) of this night's dusk: today, or before noon, yesterday; year: this year
FILLS = {"night", "year", "default"}
# A default from the help that is no use as a field's hint: one naming a setting, or "see below".
VAGUE_DEFAULT_RE = re.compile(r"PI_[A-Z_]+|config|see below|lib/")


class ScriptError(Exception):
    pass


def help_block(path):
    """The help text as usage() prints it, and the lines after it."""
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().split("\n")
    out, i = [], 1
    while i < len(lines) and lines[i].strip() != "":
        line = lines[i]
        if line.startswith("#"):
            line = line[1:]
            if line.startswith(" "):
                line = line[1:]
        out.append(line)
        i += 1
    return out, lines[i:]


def usage_args(usage):
    """The non-option arguments of a Usage line: [(NAME, optional, many)]."""
    text = usage.split(":", 1)[1]
    text = re.sub(r"\(.*", "", text)                 # "(default: ...)" notes
    words = text.split()[1:]                         # drop the script's name
    args, i = [], 0
    while i < len(words):
        w = words[i]
        bare = w.strip("[]")
        if bare.startswith("-"):                     # an option; skip its value too
            if w.startswith("[") and not w.endswith("]"):
                while i + 1 < len(words) and not words[i].endswith("]"):
                    i += 1
            elif (i + 1 < len(words) and re.fullmatch(r"\[?[A-Z][A-Z0-9_.]*\]?", words[i + 1])
                  and not w.endswith("]")):
                i += 1
            i += 1
            continue
        if bare.lower() == "options" or not re.fullmatch(r"[A-Z][A-Za-z0-9_.]*(\.\.\.)?", bare):
            i += 1
            continue
        args.append({"name": bare.rstrip("."), "optional": w.startswith("["),
                     "many": bare.endswith("..."), "desc": ""})
        i += 1
    return args, words


def parse_exit_codes(help_lines):
    """ "Exit codes: 0 ok, 1 usage error, ..." (its paragraph) -> {"0": "ok", ...}"""
    text = None
    for line in help_lines:
        if text is None:
            if line.startswith("Exit codes:"):
                text = line[len("Exit codes:"):]
        elif line.strip():
            text += " " + line.strip()
        else:
            break
    codes = {}
    for m in re.finditer(r"(?:^|,)\s*(\d+)\s+(.*?)(?=,\s*\d+\s|$)", (text or "").strip()):
        codes[m.group(1)] = re.split(r"(?<=\.)\s", m.group(2).strip())[0].rstrip(".,").strip()
    return codes


def parse_script(path):
    name = os.path.basename(path)
    help_lines, rest = help_block(path)
    if not help_lines or not help_lines[0].startswith(name):
        raise ScriptError(f"{name}: its help must start with its name (line 2)")
    summary = []
    for line in help_lines:
        if not line.strip():
            break
        if summary and (line.lstrip().startswith(("Usage:", "-")) or re.match(r"\s{2,}", line)):
            break
        summary.append(line.strip())
    summary = " ".join(summary)
    summary = re.sub(r"^\S+\s+[—-]+\s*", "", summary)

    try:
        u = next(i for i, l in enumerate(help_lines) if l.startswith("Usage:"))
    except StopIteration:
        raise ScriptError(f"{name}: no 'Usage:' line in its help")
    args, usage_words = usage_args(help_lines[u])
    argnames = {a["name"] for a in args}

    options, last = [], None
    for line in help_lines[u + 1:]:
        if not line.strip() or not line[0].isspace():
            break
        m = OPTION_RE.match(line)
        if m and len(line) - len(line.lstrip()) <= 8:     # deeper: a description's next line
            short, long_, value, desc = m.groups()
            if long_ == "--help":
                last = None
                continue
            last = {"long": long_, "short": short and "-" + short, "value": value,
                    "many": bool(value and value.endswith("...")), "desc": (desc or "").strip()}
            options.append(last)
            continue
        m = re.match(r"^\s+([A-Z][A-Z0-9_.]*)\s{2,}(.*)$", line)
        if m and m.group(1) in argnames:
            last = next(a for a in args if a["name"] == m.group(1))
            last["desc"] = m.group(2).strip()
            continue
        if last is not None and re.match(r"^\s{4,}\S", line) and not line.lstrip().startswith("-"):
            last["desc"] = (last["desc"] + " " + line.strip()).strip()
        else:
            last = None
    # options named only in the Usage line, e.g. "[--live|--headless] [--timeout SEC]"
    known = {o["long"] for o in options}
    for i, w in enumerate(usage_words):
        for part in w.strip("[]").split("|"):
            if part.startswith("--") and part not in known and part != "--help":
                nxt = usage_words[i + 1] if i + 1 < len(usage_words) else ""
                value = None
                if w.startswith("[") and not w.endswith("]") and re.fullmatch(r"[A-Z][A-Z0-9_]*\]", nxt):
                    value = nxt.rstrip("]")
                options.append({"long": part, "short": None, "value": value, "many": False,
                                "desc": ""})
                known.add(part)
    for o in options:
        d = DEFAULT_RE.search(o["desc"])
        o["default"] = d.group(1).strip() if d else ""
    for a in args:
        d = DEFAULT_RE.search(a["desc"]) or DEFAULT_RE.search(help_lines[u])
        a["default"] = d.group(1).strip() if d and a["optional"] else ""

    script = {"name": name, "summary": summary, "help": "\n".join(help_lines),
              "args": args, "options": options, "exit_codes": parse_exit_codes(help_lines),
              "one_of": [], "confirm": {}, "tasks": [], "project": None, "hide": False,
              "nocwd": False, "pxproject": False, "order": 100, "title": "", "section": None}
    apply_hints(script, rest)
    return script


def apply_hints(script, lines):
    name = script["name"]
    opts = {o["long"]: o for o in script["options"]}
    shorts = {o["short"]: o for o in script["options"] if o["short"]}
    args = {a["name"]: a for a in script["args"]}

    def opt(word, where):
        o = opts.get(word) or shorts.get(word)
        if not o:
            raise ScriptError(f"{name}: {where}: {word} is not an option in its help")
        return o

    def kinds(target, words, where):
        for w in words:
            if w in ("folder", "file"):
                target["pick"] = w
            elif w == "view":
                target["view"] = True
            elif w == "repeat" and "long" in target:
                target[w] = True
            elif w == "cwd" and "long" not in target:
                target["cwd"] = True
            elif w in ("fresh", "top", "required", "invert", "other") and (w == "fresh" or "long" in target):
                target[w] = True
            elif w.startswith("label="):
                target["label"] = w[6:]
            elif w.startswith("default="):
                target["gui_default"] = w[8:]
            elif w.startswith("fill="):
                if w[5:] not in FILLS:
                    raise ScriptError(f"{name}: {where}: unknown fill (one of {', '.join(sorted(FILLS))})")
                target["fill"] = w[5:]
            elif w.startswith("choices="):
                pairs = [c.partition(":") for c in w[8:].split(",") if c]
                target["choices"] = [v for v, _, _ in pairs]
                target["choice_labels"] = {v: t for v, _, t in pairs if t}
            else:
                raise ScriptError(f"{name}: {where}: unknown word {w!r}")

    for n, line in enumerate(lines, 1):
        if not line.startswith("#gui"):
            continue
        where = f"#gui line {line!r}"
        try:
            words = shlex.split(line[4:], comments=True)
        except ValueError as e:
            raise ScriptError(f"{name}: {where}: {e}")
        if not words or words[0] not in HINT_WORDS:
            raise ScriptError(f"{name}: {where}: unknown hint (one of {', '.join(sorted(HINT_WORDS))})")
        kind, words = words[0], words[1:]
        if kind == "arg":
            if not words or words[0] not in args:
                raise ScriptError(f"{name}: {where}: not an argument of its Usage line")
            a = args[words[0]]
            kinds(a, words[1:], where)
            if a.get("cwd") and not (a["optional"] and not a["many"] and a.get("pick") == "folder"):
                raise ScriptError(f"{name}: {where}: cwd is for an optional folder argument")
            if a.get("cwd") and sum(bool(x.get("cwd")) for x in script["args"]) > 1:
                raise ScriptError(f"{name}: {where}: only one argument can be cwd")
        elif kind == "option":
            if not words:
                raise ScriptError(f"{name}: {where}: name the option")
            o = opt(words[0], where)
            kinds(o, words[1:], where)
            if ("choices" in o or "pick" in o or "fill" in o or "gui_default" in o
                    or o.get("repeat") or o.get("required")) and not o["value"]:
                raise ScriptError(f"{name}: {where}: {o['long']} takes no value")
            if o.get("other") and "choices" not in o:
                raise ScriptError(f"{name}: {where}: other is for an option with choices=")
            if o.get("invert") and o["value"]:
                raise ScriptError(f"{name}: {where}: invert is for an option that takes no value")
        elif kind == "one-of":
            required = "required" in words
            neither = [w[8:] for w in words if w.startswith("neither=")]
            label = [w[6:] for w in words if w.startswith("label=")]
            members = [opt(w, where)["long"] for w in words
                       if w != "required" and not w.startswith(("neither=", "label="))]
            if len(members) < 2:
                raise ScriptError(f"{name}: {where}: name two or more options")
            if neither and required:
                raise ScriptError(f"{name}: {where}: neither= with required: one must be given")
            script["one_of"].append({"options": members, "required": required,
                                     "neither": neither[0] if neither else "",
                                     "label": label[0] if label else ""})
        elif kind == "choice":
            if len(words) != 3:
                raise ScriptError(f"{name}: {where}: give the option, the value and what it means")
            o = opt(words[0], where)
            if words[1] not in o.get("choices", []):
                raise ScriptError(f"{name}: {where}: {words[1]!r} isn't one of {o['long']}'s choices= (give those first)")
            o.setdefault("choice_notes", {})[words[1]] = words[2]
        elif kind == "confirm":
            if len(words) != 2:
                raise ScriptError(f"{name}: {where}: give the option and the question")
            script["confirm"][opt(words[0], where)["long"]] = words[1]
        elif kind == "omit":
            for w in words:
                opt(w, where)["omit"] = True
        elif kind == "project":
            if len(words) != 1 or words[0] not in args:
                raise ScriptError(f"{name}: {where}: name one argument of its Usage line")
            script["project"] = words[0]
        elif kind == "order":
            if len(words) != 1 or not words[0].isdigit():
                raise ScriptError(f"{name}: {where}: give a whole number")
            script["order"] = int(words[0])
        elif kind == "title":
            if len(words) != 1:
                raise ScriptError(f"{name}: {where}: give the title, in quotes")
            script["title"] = words[0]
        elif kind == "section":
            if len(words) > 1:
                raise ScriptError(f"{name}: {where}: give at most a name, in quotes")
            script["section"] = words[0] if words else ""
        elif kind == "hide":
            script["hide"] = True
        elif kind == "pxproject":
            if words:
                raise ScriptError(f"{name}: {where}: pxproject takes nothing after it")
            script["pxproject"] = True
        elif kind == "nocwd":
            if words:
                raise ScriptError(f"{name}: {where}: nocwd takes nothing after it")
            script["nocwd"] = True
        elif kind == "task":
            if not words:
                raise ScriptError(f"{name}: {where}: give the task's name")
            tokens = words[1:]
            parsed = split_command(script, tokens)
            if parsed["unknown"]:
                raise ScriptError(f"{name}: {where}: not options of the script: {' '.join(parsed['unknown'])}")
            script["tasks"].append({"name": words[0], "args": tokens})
    if any(a.get("view") for a in script["args"]) and not script["pxproject"]:
        raise ScriptError(f"{name}: a view argument is for a script with #gui pxproject")
    if script["nocwd"] and any(a.get("cwd") for a in script["args"]):
        raise ScriptError(f"{name}: #gui nocwd: an argument is cwd, so where it runs matters")


def read_config(root):
    """The settings as the scripts see them (pis_load_config): {name: value}."""
    try:
        r = subprocess.run(
            ["bash", "-c", '. "$1/lib/pi-common.sh" && pis_load_config && '
             'for v in ${!PI_@}; do printf "%s=%s\\0" "$v" "${!v}"; done', "bash", root],
            capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return {}
    return dict(x.split("=", 1) for x in r.stdout.split("\0") if "=" in x)


def shown_defaults(script, config):
    """Set each field's "shown" default: what the form shows as its hint, a real value or none."""
    def expand(text):
        for alt in text.split("|"):
            v = re.sub(r"\$(PI_[A-Z_]+)", lambda m: config.get(m.group(1), ""), alt).strip()
            if v:
                return v
        return ""
    for f in script["args"] + script["options"]:
        if "gui_default" in f:
            f["shown"] = expand(f["gui_default"])
        else:
            d = f.get("default", "")
            f["shown"] = "" if VAGUE_DEFAULT_RE.search(d) else d


def split_command(script, tokens):
    """Sort a command's words (without the script's name) into options and arguments."""
    opts = {o["long"]: o for o in script["options"]}
    opts.update({o["short"]: o for o in script["options"] if o["short"]})
    options, positional, unknown, i = [], [], [], 0
    while i < len(tokens):
        t = tokens[i]
        if t == "--":
            positional.extend(tokens[i + 1:])
            break
        long_, eq, val = t.partition("=")
        if t.startswith("-") and len(t) > 1 and not re.fullmatch(r"-\d+(\.\d+)?", t):
            o = opts.get(long_ if eq else t)
            if not o:
                unknown.append(t)
                i += 1
                continue
            if o["value"]:
                if o.get("many"):
                    vals = tokens[i + 1:]
                    i = len(tokens)
                    options.append((o["long"], vals))
                    continue
                if eq:
                    options.append((o["long"], val))
                elif i + 1 < len(tokens):
                    options.append((o["long"], tokens[i + 1]))
                    i += 1
                else:
                    unknown.append(t)
            else:
                options.append((o["long"], None))
        else:
            positional.append(t)
        i += 1
    return {"options": options, "positional": positional, "unknown": unknown}


def discover(bin_dir):
    """All scripts in bin_dir: (list of scripts, list of error messages)."""
    scripts, errors = [], []
    for f in sorted(os.listdir(bin_dir)):
        if not (f.startswith("pi-") and f.endswith(".sh")):
            continue
        path = os.path.join(bin_dir, f)
        try:
            s = parse_script(path)
        except (ScriptError, OSError) as e:
            errors.append(str(e))
            continue
        s["path"] = path
        if not s["hide"]:
            scripts.append(s)
    scripts.sort(key=lambda s: (s["order"], s["name"]))
    return scripts, errors


def main(argv):
    as_json = "--json" in argv
    argv = [a for a in argv if a != "--json"]
    if len(argv) != 1:
        print(__doc__.split("Run as a program")[1].strip(), file=sys.stderr)
        return 1
    scripts, errors = discover(argv[0])
    if as_json:
        json.dump(scripts, sys.stdout, indent=1)
        print()
    else:
        for s in scripts:
            print(f"{s['name']}: {len(s['args'])} argument(s), {len(s['options'])} option(s), "
                  f"{len(s['tasks'])} task(s), {len(s['exit_codes'])} exit code(s)")
    for e in errors:
        print("error:", e, file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
