#!/usr/bin/env bash
# pi-mount-asiair.sh — mount the ASIAIR's image share as a local folder, without sudo, and
# print the folder.
#
# Usage: pi-mount-asiair.sh [options]
#   -u, --url URL        the share (default: PI_ASIAIR_URL, else
#                        smb://asiair@asiair.local/Udisk Images, the USB drive's share,
#                        which holds ASIAIR/)
#   -q, --quiet          print only the folder (for "$(pi-mount-asiair.sh -q)")
#   -h, --help
#
# It asks KDE's kio-fuse to mount the share, the same way Dolphin reaches it, so it uses the
# login Dolphin uses; the folder is under /run/user/UID/kio-fuse-*/. Running it again when the
# share is already mounted just prints the folder. The mount lasts until you log out.
# pi-live-copy.sh runs this itself when it finds no ASIAIR share, so you need it only to look
# at the share from another program.
#
# Exit codes: 0 ok, 1 usage error, kio-fuse missing, or the share couldn't be mounted.

#gui title "Mount ASIAIR"
#gui order 15
#gui nocwd
#gui option --url "default=$PI_ASIAIR_URL|smb://asiair@asiair.local/Udisk Images" "label=Share"
#gui omit --quiet

{  # read in full before any of it runs, so editing this file can't break a run
set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

url=${PI_ASIAIR_URL:-smb://asiair@asiair.local/Udisk Images} quiet=false
while (($#)); do
  case $1 in
    -u|--url)   pis_need_value "$@"; url=$2; shift ;;
    -q|--quiet) quiet=true ;;
    -h|--help)  usage; exit 0 ;;
    -?*)        pis_die "unknown option: $1 (see --help)" ;;
    *)          pis_die "no arguments are taken: $1 (see --help)" ;;
  esac
  shift
done

command -v gdbus >/dev/null || pis_die "gdbus is required (package libglib2.0-bin)"
out=$(timeout 60 gdbus call --session --dest org.kde.KIOFuse --object-path /org/kde/KIOFuse \
        --method org.kde.KIOFuse.VFS.mountUrl "$url" 2>&1) || {
  case $out in
    *ServiceUnknown*|*"not provided by any .service"*)
      pis_die "kio-fuse isn't installed (package kio-fuse)" ;;
    "") pis_die "the ASIAIR didn't answer within a minute: is it on, and on this network? ($url)" ;;
    *)  pis_die "couldn't mount $url: $out" ;;
  esac
}
# gdbus prints ('/run/user/1000/kio-fuse-XXXXXX/smb/host/share',)
dir=${out#\(\'} dir=${dir%\',\)}
[[ -d $dir ]] || pis_die "kio-fuse gave a folder that isn't there: $out"
[[ -d $dir/ASIAIR ]] || echo "warning: no ASIAIR/ folder in $url: pi-live-copy.sh needs the share that holds it" >&2

if $quiet; then
  printf '%s\n' "$dir"
else
  echo "mounted: $url"
  echo "folder:  $dir"
fi
exit 0
}
