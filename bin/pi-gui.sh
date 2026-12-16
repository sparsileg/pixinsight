#!/usr/bin/env bash
# pi-gui.sh — open the scripts' page in the browser: a form for each script in bin/, built
# from its help, and the jobs it runs, with their progress and output. It starts a small
# server on this computer (127.0.0.1 only) that runs in the background: closing the tab
# doesn't stop it or its jobs; running pi-gui.sh again opens a new tab on it.
#
# Usage: pi-gui.sh [options]
#   --no-browser   print the page's address instead of opening it
#   --foreground   run the server in this terminal (Ctrl-C stops it and its jobs)
#   --quit         stop the server (asks first if jobs are running; they get a Ctrl-C)
#   --yes          with --quit: don't ask
#   -h, --help
#
# The server's log is ~/.cache/pixinsight-scripts/gui.log, each job's output is kept in
# ~/.cache/pixinsight-scripts/jobs/, and the recent commands in
# ~/.config/pixinsight-scripts/gui-history.json. See docs/gui-design.md.
# Exit codes: 0 ok, 1 usage error or the server did not start.

#gui hide

{  # read in full before any of it runs, so editing this file can't break a run
set -euo pipefail
here=$(dirname "$(realpath "$0")")
usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

cmd=start flags=()
while (($#)); do
  case $1 in
    --no-browser|--foreground|--yes) flags+=("$1") ;;
    --quit) cmd=quit ;;
    -h|--help) usage; exit 0 ;;
    *) echo "pi-gui.sh: unknown option: $1 (see --help)" >&2; exit 1 ;;
  esac
  shift
done
command -v python3 >/dev/null || { echo "pi-gui.sh: python3 is needed" >&2; exit 1; }
exec python3 -I "$here/../lib/gui/server.py" "$cmd" "${flags[@]}"
exit
}
