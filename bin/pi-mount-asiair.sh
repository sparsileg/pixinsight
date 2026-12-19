#!/usr/bin/env bash
# pi-mount-asiair.sh — mount the ASIAIR's image share as a local folder, without sudo, and
# print the folder.
#
# Usage: pi-mount-asiair.sh [options]
#   -u, --url URL        the share (default: PI_ASIAIR_URL, else
#                        smb://asiair@asiair.local/Udisk Images, the USB drive's share,
#                        which holds ASIAIR/)
#   -q, --quiet          print only the folder (for "$(pi-mount-asiair.sh -q)")
#   -U, --unmount        remove the link and unmount the share: do this before switching the
#                        ASIAIR off, since a share left mounted makes each program that looks
#                        at it wait for the network
#   -h, --help
#
# It asks KDE's kio-fuse to mount the share, the same way Dolphin reaches it, so it uses the
# login Dolphin uses; the folder is under /run/user/UID/kio-fuse-*/, whose name changes each
# time you log in. So it also points a link at the folder, PI_ASIAIR_LINK (default
# ~/cloud/asiair; set it empty for no link), replacing the old link; it never replaces anything
# there that isn't a link. Running it again when the share is already mounted just prints the
# folder and refreshes the link. The mount lasts until you log out, and the link then points
# at nothing until this runs again.
# pi-live-copy.sh runs this itself when it finds no ASIAIR share, so you need it only to look
# at the share from another program.
#
# --unmount unmounts all of kio-fuse (it can't unmount one share), so any other share it has
# mounted goes too; Dolphin's own smb:// folders don't use kio-fuse and aren't affected.
#
# Exit codes: 0 ok, 1 usage error, kio-fuse missing, or the share couldn't be mounted or
# unmounted.

#gui title "ASIAIR Mgmt"
#gui order 15
#gui nocwd
#gui omit --url --quiet --unmount
#gui task "Mount the ASIAIR"
#gui task "Unmount it, before switching the ASIAIR off" --unmount

{  # read in full before any of it runs, so editing this file can't break a run
set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

url=${PI_ASIAIR_URL:-smb://asiair@asiair.local/Udisk Images} quiet=false unmount=false
link=${PI_ASIAIR_LINK-$HOME/cloud/asiair}
while (($#)); do
  case $1 in
    -u|--url)   pis_need_value "$@"; url=$2; shift ;;
    -q|--quiet) quiet=true ;;
    -U|--unmount) unmount=true ;;
    -h|--help)  usage; exit 0 ;;
    -?*)        pis_die "unknown option: $1 (see --help)" ;;
    *)          pis_die "no arguments are taken: $1 (see --help)" ;;
  esac
  shift
done

if $unmount; then
  if [[ -n $link && -L $link ]]; then rm -f -- "$link" && echo "removed: $link"; fi
  mapfile -t mounts < <(findmnt -rn -t fuse.kio-fuse -o TARGET | grep "^/run/user/$(id -u)/" || true)
  ((${#mounts[@]})) || { echo "nothing to unmount: kio-fuse has nothing mounted"
                         pis_result ok "Nothing was mounted: you can switch the ASIAIR off"; exit 0; }
  for m in "${mounts[@]}"; do
    fusermount -u -- "$m" || pis_die "couldn't unmount $m: close any program, terminal or Dolphin tab still in it, and try again"
    echo "unmounted: $m"
  done
  pis_result ok "Unmounted: you can switch the ASIAIR off"
  exit 0
fi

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

# A path that doesn't change from one login to the next
if [[ -n $link ]]; then
  if [[ -e $link && ! -L $link ]]; then
    echo "warning: $link is there and isn't a link, so it was left as it is" >&2
    link=""
  elif ! { mkdir -p -- "$(dirname "$link")" && ln -sfn -- "$dir" "$link"; }; then
    echo "warning: couldn't point $link at the share" >&2
    link=""
  fi
fi

if $quiet; then
  printf '%s\n' "$dir"
else
  echo "mounted: $url"
  echo "folder:  $dir"
  [[ -z $link ]] || echo "link:    $link"
fi
pis_result ok "Mounted: $dir"
[[ -z $link ]] || pis_result ok "Link: $link"
exit 0
}
