# pyx: design

Status: draft for review, December 2026. Nothing here is built yet.

## What it is

A small app that runs on your computer and opens in your web browser. It runs the scripts in
`bin/` for you. It's a front end only: every job it starts is an ordinary command line that you
could type yourself, and the command is always shown.

What it gives you over a terminal:

- A form for each script, picked from a dropdown grouped by stage (Capture, Calibrate and
  stack, Finish, Tools): a Yes/No switch for each option that takes no value, buttons or a
  dropdown for choices, and a text field for the rest, each with its description. The whole
  help opens over the form from the **? Help** button.
- One page that fits a portrait monitor: the form above, the jobs below, with a splitter
  between them (side by side once the window is 1500 px or wider). Dark, light and matrix
  themes, using Astryx's colours, and a font size from 8 to 26 px.
- A **Task** dropdown of common uses. Choosing one fills in the form, and you then add or
  remove options.
- A job list showing each run's status, a progress bar where the script reports progress, and
  its output, which you can scroll through without it running past you.
- **Again** on any job puts its command back in the form.

What it won't do:

- Replace the scripts. They stay the real thing and keep working without it.
- Do anything a script can't do from the command line.
- Run on another computer, or open itself to the network.
- Go into Astryx or Photyx. It can later write summary files that Astryx reads.

## Adding a script needs no GUI change

The GUI knows nothing about any one script. When it starts, it looks at `bin/pi-*.sh` and
builds every form from what each script says about itself:

1. **The help text.** Each script already has one, laid out the same way:
   - The `Usage:` line gives the arguments that aren't options (`PROJECT`, `[SESSION]`, ...).
     Square brackets mark the optional ones.
   - Each option line gives the short and long names, whether the option takes a value
     (`--date YYYYMMDD`), its description, and the `(default: ...)` text.

   From these the GUI makes checkboxes, text fields, tooltips and default values.
2. **`#gui` hint lines**, just after the help block. They cover what the help text can't say.
   They're comments, so the scripts ignore them, and they're optional: a script without them
   still gets a working form, just a plainer one.

The form is one line per field: a plain name (the `label=` hint, or one made from the
flag), with the flag and its description in the tooltip
(a "Descriptions" switch shows them under the fields as well), and the actual default, a
setting's value included, as the field's grey hint. Each field keeps its last value (kept by the
server, so a restart, which changes its port, doesn't lose them), except a fill, a field marked `fresh`, and an option that asks before running.

So a new script with a normal help block appears in the GUI as soon as it's in `bin/`.
Removing a script removes its form. Adding hint lines makes the form better.

### Hint lines

One hint per line. A few examples:

```bash
#gui arg SESSION folder                    # a Browse button (folder or file) by the field
#gui arg FILTER choices=duo,ircut          # suggestions for an argument
#gui arg FOLDER folder cwd                 # the folder argument that defaults to where the
                                           # script runs: one field for both, the job runs
                                           # there, and FOLDER is left out of the command
#gui option --filter choices=duo,ircut     # a dropdown instead of a text box
#gui option --type "choices=flat:Session flats,dark:Library darks"
#gui option --approval "choices=standard:Standard" other
                                           # other: Custom… takes a value of one's own too
                                           # dropdown entries with names (no commas); the command gets flat, dark
#gui option --type top required "label=Master"
                                           # label=: the field's name (else made from the flag:
                                           # --no-stack is "No stack"); top: first in the form;
                                           # required: the form won't run without it
#gui option --stack folder
#gui option --only repeat                  # comma-separated in the form: --only a --only b
#gui option --date fill=night              # starts with this night's dusk date (fill=year: this year)
#gui option --backup-dir fill=default      # starts filled in with its default (below), not a hint
#gui option --no-check fresh               # starts empty every time (overrides, one-off actions)
#gui option --no-stack invert "label=Also copy to the live stack"   # Yes by default; No gives --no-stack
#gui option --backup-dir default=$PI_BACKUP_DIR
                                           # the default shown in the field; $PI_X: the setting's
                                           # value; "a|b": a, or b if a is empty
#gui one-of --autorun --plan required "label=ASIAIR folder"
                                           # a dropdown named ASIAIR folder; one must be chosen
#gui one-of --live --headless label=PixInsight "neither=auto: the open PixInsight if there is one, ..."
                                           # neither=: the first entry, meaning none of them
#gui choice --approval standard "duo...: Eccentricity < 0.9 && ..."
                                           # what a dropdown entry means, shown in its tooltip
#gui confirm --b2 "Upload to Backblaze B2?"  # ask before running with this option
#gui omit --finish                         # leave an option out of the form
#gui project PROJECT                       # the argument naming the project
#gui pxproject                             # it works on the PixInsight project chosen at
                                           # the top of the page (PI_PROJECT)
#gui arg VIEW view                         # an image in that project: a dropdown of the
                                           # project's images (options taking a value too)
#gui nocwd                                 # it doesn't matter where it runs (its folder
                                           # argument is required, resolved with realpath):
                                           # no run-in folder in the form; jobs run in home
#gui title "New session"                   # its name in the page's list (1-3 words)
#gui order 10                              # its place in the page's list (default 100)
#gui section "Tools"                       # it and the scripts after it (by order) are a group
                                           # with this heading, in the list and the dropdown
#gui hide                                  # not a script for the page (pyx itself)
#gui task "Tonight: keep copying, into lights/ and the live stack"
#gui task "Catch up once: copy what's there now into lights/, then stop" --no-stack --once
```

- `task` lines fill the Task dropdown: a shortcut that fills in the form. A task sets the
  switches it names and clears the others, except a `one-of` dropdown it says nothing about,
  which keeps its choice (Live copy's ASIAIR folder). Something that varies, such as the type
  of master or where to restore from, is a dropdown field, not a task per value.
- A script whose form would hold nothing but its tasks (no arguments, `nocwd`, every option
  omitted) gets a big button for each task instead, which runs it at once, with no command line:
  ASIAIR Mgmt's "Mount the ASIAIR" and "Unmount it". The text after a task name's first comma
  is the button's subtitle.
- Later (stage 2): `source=` will name a small shared lookup in the GUI that reads from your
  files: the filters in a session's frames, the sessions in a project, the projects in
  `PI_TARGETS_DIR`, the projects in the archive catalog, the items in a project's
  `archive.json`. Each lookup is written once and any script can use it. A new kind of lookup
  is the one case that needs GUI code.

A test (`tests/gui-tests.py`, run by `tests/run-tests.sh`) reads every script's help text and hint lines, and fails if any
can't be read: an unknown hint, a hint naming an option the help doesn't list, a task using an
unknown option. If a change to a script would break its form, the suite catches it.

## How it looks

One page, three areas:

- **Left:** the scripts, each with the one-line description from its help.
- **Middle:** the chosen script's form:
  - the Task dropdown at the top;
  - the arguments and options;
  - the folder it runs in. Where the script's folder argument defaults to that folder
    (`cwd`), the two are one field, named for the argument (Session or project). Where it
    doesn't matter where the script runs (`nocwd`), there is no such field, and its jobs run
    in the home folder;
  - the command line, editable and kept in step with the form both ways;
  - **Dry run** (shown where the script has `-n`) and **Run** buttons;
  - the help text, folded away under the form.
- **Right:** the jobs, running and finished. Each shows its status, elapsed time, a progress bar
  where there is one, and, while it runs without one, the line it's writing now, cut to the
  card's width. A **Stop** button sends Ctrl-C, so the script stops the way it does in a
  terminal.

A job's **Log** button opens its whole output in a window nearly as wide as the page, unwrapped
so each line reads as the script wrote it (a **Wrap long lines** box wraps them), with warnings
and errors highlighted. It keeps up while the job runs, names the job's log file, and has a
**Copy** button. A dry run opens it by itself, since its plan is its output. A job's exit
code is shown with the meaning the help gives it, for example "2: some frames could not be
copied".

It runs only when you start it, and then in the background: `pyx` starts the server
detached from the terminal, opens the tab and gives you your prompt back. Running `pyx`
again while it's running opens another tab on the same server; it never starts a second one.
`pyx --quit` or the page's **Quit** button stops it. Its own messages go to
`~/.cache/pyx/gui.log`.

The jobs belong to the server, not the tab. Closing the tab doesn't stop them: open a new one
and they're still listed, with their output so far. Quit asks first if jobs are running, then
stops them with Ctrl-C, so they end as they would in a terminal. Logging out or shutting down
stops them too, as it would a script run in a terminal.

### One job per project

The GUI runs at most one job per project. A second job on a project that already has one
running is refused, with the running job named. Jobs on different projects can run together:
a live copy into tonight's session while another project is archived, say.

The project is worked out from the job's command:
- a session folder's project is the folder holding it;
- a project folder is itself;
- a project name (`pi-archive.sh`, `pi-restore-archive.sh`, `pi-new-session.sh`) is matched
  by name.

A hint says which argument names the project where that isn't clear:
`#gui project PROJECT`. A job with no project, such as building a library master, isn't limited
by this rule. The scripts' own locks stay as a second guard for anything run from a terminal.

### The PixInsight project

Scripts that work inside a PixInsight project (`#gui pxproject`, such as `pi-correct.sh`) don't
take its path: the page has one PixInsight project, chosen with the **Project** button in the top
bar and kept in `~/.config/pyx/project`, where the scripts read it too (`PI_PROJECT` in the
environment wins over it; the config file's is used when none is chosen). Their forms show it and take only image
identifiers, with the project's images offered. A job is given the project as it was when it
started, and only one job at a time runs on a PixInsight project.

## How it's built

- `bin/pyx` starts it: it picks a free port, starts the server in the background and
  opens the browser. The server's address and key are kept in a file only you can read
  (`$XDG_RUNTIME_DIR/pyx.json`), which is how a second `pyx` finds it, and how
  `--quit` stops it. `--no-browser` prints the address instead of opening it; `--foreground`
  keeps the server in the terminal (for debugging).
- `lib/gui/`:
  - `server.py`, using only Python's standard library, so there's nothing to install;
  - `scripts.py`, which reads the help text and hint lines;
  - `sources.py`, the lookups (stage 2);
  - `static/`, holding one HTML page with plain JavaScript and CSS and no build step.
- The server listens on 127.0.0.1 only. The address carries a random key, made each time the
  app starts. Any request without it is refused, so another web page open in your browser can't
  start jobs.
- Jobs run as ordinary child processes, each in its own process group so Stop reaches
  everything a script starts. Their output also goes to a log file under
  `~/.cache/pyx/jobs/`, so it outlasts the app.
- Running `pyx` when the server is already running opens a new tab on it. If the GUI's code
  (`lib/gui/`) has changed since the server started, it restarts the server first, so a
  `git pull` needs no `pyx --quit`. While jobs are running it keeps the old server, and says so.
- Folder pickers browse your disk through the server, since a browser page can't see full paths.
- The form's last values, folders, the last script, the theme, font size and splitter go in
  `~/.config/pyx/gui-prefs.json`. Not in the browser's storage, which is kept per
  port, and the server takes a new port each time it starts.

### Progress from the scripts

Today a progress bar is drawn only in a terminal. Under the GUI there is no terminal, so the
scripts would draw nothing.

`lib/pi-common.sh` has one setting for it. When `PI_PROGRESS=lines` is set (the GUI sets it),
the progress helpers write plain lines such as `@progress 42 integrating` to stderr instead of
drawing a bar. The GUI turns those lines into its bar and leaves them out of the shown output.

Scripts that report no progress get a "running" spinner and the line they're writing. Nothing else changes
in how the scripts behave.

The outcome works the same way. With `PI_PROGRESS=lines` a script writes its outcome as
`@result ok|warn|bad TEXT` (`pis_result` in `lib/pi-common.sh`; the Python parts print the
same line), and the job card shows it in colour under the command, so the log rarely needs
opening: make-master's `Check:` line, reject-subframes' count per session, the frames
live-copy copied. A job that fails without one shows its last `error:` line instead. A
terminal gets none of these lines; the scripts print their outcome as before.

## Safety

- The GUI only runs `bin/pi-*.sh`, with arguments passed as a list, never through a shell.
  Editing the command line can change the options, but not run another program.
- Anything that uploads, deletes or overwrites asks for confirmation, through `confirm` hints.
  This covers, for example, `pi-archive.sh --b2` and `--bu`. The scripts' own checks still
  apply.
- Nothing that touches the ASIAIR goes beyond what the scripts do. `pi-live-copy.sh --finish`
  stays out of the GUI's tasks until it is built and you've said so.

## In stages

1. **First version** (built).
   - Discovery and help parsing, and the forms with Task dropdowns.
   - Folder pickers, the editable command line, and Run, Dry run and Stop.
   - The job list with output.
   - The redesign: one script dropdown, a stacked layout, themes and font size.
   - The `PI_PROGRESS=lines` setting.
   - Hint lines for every current script, and the suite test.
2. **Lookups.** FITS filters, sessions, targets, catalog projects and archive items, so most
   fields become choices rather than typing.
3. **Later, if wanted:**
   - a project view (sessions, frame counts, integration time, archive and backup state);
   - summary files for Astryx;
   - a desktop notification when a long job finishes.

## Decided

- It runs only when started, from `pyx`, in the background; closing the tab leaves jobs
  running.
- One job per project at a time.
- A browser page (a tab for now), not a desktop toolkit.
