# Pyx

Scripts and external tools to use [PixInsight](https://pixinsight.com/) more effectively.

They drive PixInsight from the command line: a bash wrapper generates a PixInsight JavaScript
(PJSR) job, runs it, and reads the result back. A job goes to your **open PixInsight** if one is
running, so you can watch it work in the Process Console, or to a **hidden (headless) instance**
if not.

## Tools

| Tool | What it does |
|---|---|
| [`bin/pi-new-session.sh`](bin/pi-new-session.sh) | Makes an imaging session's folder (`lights/`, `flats/`, `masters/`, `analysis/`) under its project and copies in the matching master dark from the library. |
| [`bin/pi-live-copy.sh`](bin/pi-live-copy.sh) | During capture, copies each finished light frame from the ASIAIR into the session's `lights/` and the folder a live stack watches. |
| [`bin/pi-mount-asiair.sh`](bin/pi-mount-asiair.sh) | Mounts the ASIAIR's image share as a local folder through KDE's kio-fuse (no sudo) and prints the folder. |
| [`bin/pi-make-master.sh`](bin/pi-make-master.sh) | Builds a library master (bias, dark, dark flat) or an imaging session's master flat, and files it under a consistent name. |
| [`bin/pi-compare-rejection.sh`](bin/pi-compare-rejection.sh) | Compares ImageIntegration's pixel-rejection algorithms on your own calibration subs and reports which gives the best master. |
| [`bin/pi-reject-subframes.sh`](bin/pi-reject-subframes.sh) | Calibrates each session's lights into a work folder, measures them with SubframeSelector and lists the clearly bad frames in the session's `analysis/rejected_FILTER.txt`. |
| [`bin/pi-wbpp.sh`](bin/pi-wbpp.sh) | Runs WBPP headless on a session or project, leaving out the rejected frames; WBPP does the weighting. Estimates how long the run will take, and learns from each run. |
| [`bin/pi-correct.sh`](bin/pi-correct.sh) | Runs BlurXTerminator (correct only), then SpectrophotometricFluxCalibration on an image in the chosen PixInsight project, named by its identifier, and saves the project with both steps in the image's history. |
| [`bin/pi-process-history.sh`](bin/pi-process-history.sh) | Writes a project's processing history as readable text, `processing-history.md`, from the process icon files (`.xpsm`) saved in it: each image's steps in order, with their masks and the settings changed from PixInsight's defaults. |
| [`bin/pi-archive.sh`](bin/pi-archive.sh) | Checks that a finished project is ready to archive (results folders looked through, final images and processing history saved), then compresses it (each session folder and `.xisf` file in its own tested 7z, the rest as it is), copies it to the backup drive and/or uploads it to B2, and deletes its work copy. |
| [`bin/pi-restore-archive.sh`](bin/pi-restore-archive.sh) | Restores a project, or some of its sessions and files, from the backup drive, B2 or a work copy, checking every file against the manifest before and after. |
| [`bin/pi-run.sh`](bin/pi-run.sh) | Runs any PJSR script in the open or a headless PixInsight, optionally waiting for a result file. |
| [`bin/pyx`](bin/pyx) | Opens a page in the browser with a form for each script, built from its help, and runs them as jobs in the background, with their progress and output. |

### pyx

```
pyx            # start the server in the background (if it isn't running) and open a tab
pyx --quit     # stop it; asks first if jobs are running
```

The page lists the scripts in `bin/`. Each script's form (its arguments, options, defaults and
exit codes) is read from the script's own help, so a new or changed script shows up without any
change to the page. A few `#gui` lines after a script's help add what the help can't say: a
Task dropdown of common settings, folder pickers, choices, options of which exactly one is
needed, and questions to ask before running (see [docs/gui-design.md](docs/gui-design.md)).
The command line under the form is what runs; you can edit it and the form follows.

The server listens on 127.0.0.1 only and runs the scripts in `bin/`, nothing else, without a
shell. Closing the tab doesn't stop it or its jobs: run `pyx` again to get a tab back. Only
one job at a time runs on a project. Each job's output is kept in
`~/.cache/pyx/jobs/`.

### pi-new-session.sh and pi-live-copy.sh

Before a night's imaging, make the session's folder. A project is always named OBJECT-NAME
(`IC410-Tadpoles`), and its sessions OBJECT-FILTER-sess-DATE, with the object taken from the
project's name; there's no way around it, so every script can rely on it. The date is the date
of the night's astronomical dusk, even for frames taken after midnight (the default: today, or
before noon, yesterday):

```
pi-new-session.sh -e 300 -T -20 IC410-Tadpoles ircut     # PI_TARGETS_DIR/IC410-Tadpoles/IC410-ircut-sess-YYYYMMDD
pi-new-session.sh -d 20261208 -e 20 -T -20 IC410-Tadpoles ircut   # add a 20s dark to that session
```

It copies the master dark for that exposure and set point (newest year) into `masters/`. No
dark flat or bias is copied: `pi-make-master.sh` takes the matching dark flat from the library
when it makes the session's master flat.

While the ASIAIR captures, from the session folder (it mounts the ASIAIR's share itself with
`pi-mount-asiair.sh`, `smb://asiair@asiair.local/Udisk Images` unless `PI_ASIAIR_URL` says
otherwise; or set `PI_ASIAIR_DIR`):

```
pi-live-copy.sh --autorun          # or --plan: one is required; Ctrl-C or --until 05:30 stops
pi-live-copy.sh --plan --once      # after the night: copy whatever is still missing
```

Each frame is copied once it's whole (its size has stopped changing), to `lights/` and, if
`PI_LIVE_STACK_DIR` is set, to the folder EZ Live Stack watches. Nothing on the ASIAIR is changed.
The frames copied are listed in `analysis/live-copied.txt`, so a frame deleted from `lights/` is
never copied back. The ASIAIR's target must be named exactly as the session's object (`IC410`,
not the ASIAIR's default `IC 410`); a misnamed target is refused with a reminder to rename it.
It warns when no frame has come for 15 minutes (`--idle`). Renaming and
moving the ASIAIR's folder to its archive folder after the session (`--finish`) is not done yet.

### pi-correct.sh

The project scripts work inside a PixInsight project. Choose the project once, with the
**Project** button at the top of pyx's page (or `PI_PROJECT`, see `config.example`); after
that the commands name only an image, by its identifier in PixInsight's view list:

```
pi-correct.sh MasterLight_ircut                  # BXT (correct only), then SPFC, broadband
pi-correct.sh --narrowband MasterLight_duo       # SPFC for a dual-band filter (Ha and OIII)
pi-correct.sh --no-spfc MasterLight_ircut        # BXT only
```

A hidden PixInsight loads the project, runs the steps and saves it as a new copy beside it; only
if every step worked does the copy take the project's place, so a failure leaves the project as
it was. Close the project in PixInsight first (saving it there afterwards would undo this). SPFC
needs the image plate-solved (WBPP's masters are) and uses the Gaia databases set up in the
usual PixInsight. Broadband SPFC uses PixInsight's default filters, the Sony colour sensor
curves with a UV/IR-cut filter.

### pi-process-history.sh

When an image is finished, save each image's history in PixInsight as a process container (drag
it from the History Explorer to the workspace) and save the process icons into the project
folder. Then:

```
pi-process-history.sh /mnt/work/targets/M37-Salt-and-Pepper-Cluster      # writes processing-history.md
pi-process-history.sh -n /mnt/work/targets/M37-Salt-and-Pepper-Cluster   # prints it instead
```

Every `.xpsm` at the project's top level is read, and `processing-history.md` is written there
again from scratch. Each process container becomes a section, in the order the images were
processed; each step lists its mask and only the settings that differ from the process's
defaults (curves as their points, PixelMath as its expressions, scripts by name). Filter and QE
curve names are always listed. The defaults come from PixInsight itself: the first time a
process is seen, or once a file is saved by a newer PixInsight, a hidden PixInsight reads them (a
few seconds), and they are kept in `PI_PROCESS_DEFAULTS`. `--no-defaults` lists every setting
without asking PixInsight.

### pi-archive.sh

When a project is finished, `pi-archive.sh` checks it, compresses it into a work copy in
`PI_ARCHIVE_DIR`, and with `--bu` copies that to the backup drive (`PI_BACKUP_DIR`, or
`--backup-dir DIR` for one run) and/or with `--b2` uploads it to Backblaze B2 (`PI_B2_REMOTE`, an
rclone remote and bucket); set them in the config file. In pyx the form's *Backup folder*
starts as `PI_BACKUP_DIR`; the work folder is only in the config file.

```
pi-archive.sh -n --bu /mnt/work/targets/IC410-Tadpoles    # checks only, and what would be done
pi-archive.sh --bu /mnt/work/targets/IC410-Tadpoles       # compress, copy to the backup drive
pi-archive.sh --b2 /mnt/work/targets/IC410-Tadpoles       # later: upload the backup drive's copy
```

The work copy is deleted once every copy asked for is made and checked (`--keep` keeps it); after
a failure it is kept, so that running again only finishes the job. Later runs work from the
backup drive's copy: `--b2` uploads it as it is (each file read back and checked against the
manifest first), and a project changed since has only its changed sessions or files compressed
again, which `--bu` then copies over the backup drive's copy (give `--bu` with `--b2` then, so
the backup drive's copy is brought up to date before it is uploaded). A project archived with
`--b2` alone is compressed again in full for a later `--bu`, so `--bu` first is the cheaper
order.

It stops, with nothing written, if there is a `flats` folder anywhere in the project (make the raw
flats into a master flat in the session's `masters/`, then delete them; no option skips this), if
a `results/` folder in the project or in a session has anything in it (look through it first;
`--ignore-results` goes on anyway), or if the top level lacks at least 2 `.xisf` files (the
stack's masters and the final image), 1 `.xpsm` (the processing history), 2 JPEGs (the final
image and an annotated copy) and `processing-history.md` (the processing history as text, written
by `pi-process-history.sh`); `--allow-incomplete` goes on without them.

The archive keeps the project's folder: each session (and any other folder) becomes `SESSION.7z` and
each top-level `.xisf` becomes `NAME.xisf.7z`, and the other files are copied as they are, so a
single session or the final image can be taken from the backup on its own. Each 7z is tested
before it is kept. 7z compresses raw FITS frames to about a third of their size, stacked and
processed `.xisf` files (32-bit floating point) by only about a quarter. The project folder is
only read; delete it once the copies are safe.

The copy also holds `archive.json`, a manifest for later automation or restores: each item with
its size and SHA-256, every file in each 7z with its size and CRC32, a fingerprint of each item's
source files (names, sizes and times), the *archive digest* (one SHA-256 for the whole copy, the
same as `ls -A | grep -vx archive.json | LC_ALL=C sort | xargs -d '\n' sha256sum | sha256sum`
in it), each verification, and each copy to the backup drive or B2. A copy of it goes to the
catalog, `PI_ARCHIVE_CATALOG/PROJECT.json` (default `~/.config/pyx/archive-catalog`),
so you can search all your archived projects with `jq` without the backup drive.

From the fingerprints a later run knows what is already done: a project compressed and
unchanged since is not compressed again; a session changed since is compressed again, alone;
an item gone from the project is left out of the new manifest (its old file stays on the backup
drive and B2, which are never deleted from); and a run that was stopped picks up where it left
off.

After compressing, the copy is verified against the project: each file is read back from the
disk (not from memory) and must match its SHA-256, each 7z must pass `7z t` and hold exactly the
project's files with the same sizes and CRC32s, each copied file must be byte for byte the
project's, and the project must hold nothing the copy lacks. `pi-archive.sh --verify PROJECT`
does it again at any time, on the work copy or, once that is gone, on the backup drive's.

`--bu` and `--b2` take only a verified copy. `--bu` copies it with rsync and reads every file back
from the drive to check its SHA-256 (a file that does not check out is copied again, once);
`--b2` uploads it with rclone and checks every file's hash with B2's. The manifest goes last and
records the copy, so a copy holding `archive.json` is complete. Before an earlier copy is
updated, its `archive.json` is renamed `archive.json.updating`, so a copy left half updated by a
stopped run never looks complete; the next run finishes it. A copy of the same archive digest is
not made twice. Neither writes into a folder of the project's name that it did not make, and
neither deletes anything on the backup drive or in B2 but `archive.json.updating`. One run at a
time per project: a second run, or a restore of the project, stops while the first is going.

### pi-restore-archive.sh

`pi-restore-archive.sh` restores a project from the backup drive (`PI_BACKUP_DIR`, the default),
B2 (`--from b2`), a work copy kept by `pi-archive.sh --keep` or a failed run (`--from archive`)
or any archive copy's folder (`--from PATH`), into `DEST/PROJECT`. `--only` restores a single session or file.

```
pi-restore-archive.sh -n IC410-Tadpoles /mnt/work/targets                 # what would be restored
pi-restore-archive.sh IC410-Tadpoles /mnt/work/targets                    # all of it
pi-restore-archive.sh --from b2 --only IC410-duo-sess-20261201 IC410-Tadpoles /mnt/work/targets
pi-restore-archive.sh --check IC410-Tadpoles /tmp                         # check the backup only
```

Before restoring anything it checks that the manifest is whole and that every file to restore
has its SHA-256, read from the disk; a damaged copy, or one left half updated, is refused, and
you restore from another. Each item is then extracted into a work folder, checked (every file
with the size and CRC32 the manifest lists, nothing missing and nothing extra), and only then
moved into place; an item that does not check out is left out. Nothing in `DEST/PROJECT` is ever
overwritten, and the copy is only read. Restoring into a scratch folder now and then is a good
way to know the backups work.

### pi-make-master.sh

```
cd /path/to/dark-flat-subs
pi-make-master.sh -t darkflat -y 2027          # or -t bias / -t dark; add -n for a dry run
```

- **Naming:** `MasterDarkFlat_2027_533MC_gain100_0.5s_-10C.xisf`, i.e.
  `<Type>_<year>_<sensor>_gain<N>_<exposure>s_<temp>C.xisf`. Bias masters leave out the exposure.
  The year comes from the command line; the rest comes from the FITS/XISF headers (`INSTRUME`,
  `GAIN`, `EXPTIME`, `SET-TEMP`).
- **Checks first:** stops without writing anything if any file isn't the expected frame type, a
  keyword is missing, or the subs differ in camera, gain, offset, exposure, set point, binning,
  size or Bayer pattern. It never overwrites an existing master.
- **Integration:** Average, no normalization, equal weights, no rejection normalization, low and
  high clipping. Rejection is percentile clipping for 6 subs or fewer and Winsorized sigma
  clipping (4/3) from 7 up, following WBPP and [this analysis](docs/rejection-algorithm-analysis.md).
- **Header:** the master gets `IMAGETYP` `Master Bias` or `Master Dark`, so WBPP recognizes it, plus
  `NCOMBINE` and the subs' acquisition keywords.

#### Session master flats

```
cd /path/to/Target/Target-filter-sess-20261208     # or its flats/ folder
pi-make-master.sh                                     # add -n for a dry run
```

- **Folders:** the session folder's name ends in `-sess-YYYYMMDD`; `flats/` and `masters/` sit
  directly in it, or under `data/`. Parent folders don't matter.
- **Calibration:** each flat has the matching master dark flat from the library subtracted. If none
  matches, the master bias in the session's `masters/` is used instead, with a warning.
- **Integration:** multiplicative normalization with equalize-fluxes rejection normalization.
- **Output:** `masters/MasterFlat_FILTER_<filter>_<date>.xisf`, with the filter from the `FILTER`
  header and the date from the session folder.
- **Elsewhere:** if the session, its `masters/` or the library folder can't be found, the master
  goes in the folder you ran the script from.

In a terminal, a progress bar shows the step and percentage. It is left out when the output is
piped, redirected or captured by another script, and `PI_PROGRESS=0` turns it off.

#### Sanity check

Each finished master is checked, and the run's last line is `Check: OK` or `Check: LOOK AT THIS`
after the reasons: level, noise, evenness, banding and hot pixels for bias, darks and dark flats,
plus the change from an earlier library master with the same settings; brightness, saturation and
corner falloff for flats; and for every master, more than 2% of pixels rejected (a sub that differs
from the rest) and the saved file read back and compared. It only warns, and `--no-check` turns it off. The limits are first estimates, and it can't
tell whether a flat will correct your lights.

Run `pi-make-master.sh --help` for all options.

## Documentation

- [Choosing a pixel-rejection algorithm for calibration masters](docs/rejection-algorithm-analysis.md):
  a split-half comparison of no rejection, Winsorized sigma clipping, linear fit clipping and
  Generalized ESD on 60 real dark-flat subs.
- [Frame selection and weighting: SubframeSelector or WBPP?](docs/frame-selection-analysis.md):
  why WBPP ignores SSWEIGHT, a four-way integration test, and why `pi-reject-subframes.sh` only
  rejects gross failures and leaves weighting to WBPP.

## Requirements

- PixInsight 1.9.x (tested with 1.9.6 on Linux)
- bash 4+, python3 (standard library only); 7-Zip (`7z`) and `flock` (util-linux) for
  `pi-archive.sh` and `pi-restore-archive.sh`
- Tested with a ZWO ASI533MC Pro and ASIAIR Plus FITS files. Other cameras and capture programs
  should work if their headers carry `IMAGETYP`, `INSTRUME`, `GAIN`, `EXPTIME` or `EXPOSURE`, and
  `SET-TEMP` or `CCD-TEMP`.

## Setup

1. Clone the repository and run `./install.sh`, which links the scripts into `~/.local/bin` (or the
   folder you give it) so they run from anywhere.
2. Copy [`config.example`](config.example) to `~/.config/pyx/config` and set
   `PI_LIBRARY_ROOT` to the folder holding your master libraries. By default masters go to its
   `BiasLibrary/`, `DarkLibrary/` and `DarkFlatsLibrary/` subfolders, under a folder per year.
   Every setting can also be given as an environment variable.
3. If PixInsight isn't at `/opt/PixInsight`, set `PI_EXE` to its `PixInsight.sh` launcher.

`pi-reject-subframes.sh` and `pi-wbpp.sh` share the cosmetic correction settings in
[`pjsr/cosmetic-correction.xpsm`](pjsr/cosmetic-correction.xpsm). WBPP takes cosmetic correction
only as a process icon, so the settings are kept as one icon that both scripts use, which keeps the
two passes in step ([why](docs/frame-selection-analysis.md#cosmetic-correction-settings-live-in-the-repository)).
Set `PI_WBPP_ICONS` only to use your own icon file.

`pi-wbpp.sh` estimates each run from a timing model: seconds per frame for each WBPP step,
scaled by the frames' pixel count, plus a time per master and per run. It starts from the values
in [`timings.example.json`](timings.example.json) and keeps what it learns in `PI_TIMINGS`
(default `~/.config/pyx/timings.json`). After each headless run that succeeds it
reads WBPP's log and blends the step times in (a moving average, so recent runs count most).
It skips steps WBPP took from its execution cache and runs far off the estimate, and learns
faster after a PixInsight or WBPP update. To teach it from logs of earlier runs:
`pi-wbpp.sh --learn results/logs/*.log`.

To have jobs run in a PixInsight you can watch, start it in a numbered slot: `PixInsight.sh -n=1`.

## Tests

```
tests/run-tests.sh
```

These are end-to-end tests that run PixInsight headless and take a few minutes. They cover
`pi-make-master.sh` on small synthetic FITS subs, and `pi-reject-subframes.sh` and `pi-wbpp.sh` on
synthetic sessions made by `tests/make-synthetic-session.py`. In those sessions one frame has
clouds, one has trailed stars and one has a bright sky, and the tests check that each is rejected
for the right reason and left out of WBPP. `pi-archive.sh` and `pi-restore-archive.sh` are
tested on a small synthetic project, with a local folder standing in for B2. `pi-new-session.sh`
and `pi-live-copy.sh` are tested on a fake dark library and ASIAIR share. `tests/gui-tests.py`
checks that every script's help and `#gui` lines can be read, and runs `pyx`'s server in a
scratch folder. The timing model is tested on `tests/wbpp-sample.log`, a trimmed log of a real
WBPP run.

The bash scripts are kept clean under [ShellCheck](https://www.shellcheck.net/):

```
shellcheck install.sh bin/*.sh lib/*.sh tests/*.sh
```

Each script in `bin/` is one `{ ... }` block that ends with `exit`, so bash reads the whole
script before running any of it. Bash otherwise reads a script as it goes, so editing one while
it runs (a long WBPP run, a night of live copying) could make the run execute a mangled line.
The test suite checks that every script is written this way.

## License

[MIT](LICENSE)
