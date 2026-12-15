#!/usr/bin/env bash
# pi-live-copy.sh — during a night's capture, copy each new light frame from the ASIAIR into
# the session's lights/ folder, and into the folder a live stack (EZ Live Stack, say) watches.
#
# Usage: pi-live-copy.sh --autorun|--plan [options] [SESSION]
#                        (SESSION default: the session the current folder is in)
#   -o, --object NAME    the ASIAIR's target name (default: the session's name up to its first
#                        "-", e.g. IC410 for IC410-ircut-sess-20261208)
#       --autorun        read the ASIAIR's Autorun folder
#       --plan           read the ASIAIR's Plan folder
#                        (one of these two is required: with no default, it can't quietly
#                        look in the wrong one)
#   -s, --source DIR     the ASIAIR's image share, holding ASIAIR/ (default: PI_ASIAIR_DIR,
#                        else the share as the file manager mounted it under
#                        /run/user/UID/gvfs, else /mnt/asiair if mounted)
#   -l, --stack DIR      the live stack's folder (default: PI_LIVE_STACK_DIR)
#       --no-stack       copy into lights/ only
#   -i, --interval SEC   how often to look for new frames (default 30)
#       --idle MIN       warn when no new frame has come for MIN minutes (default 15)
#       --until TIME     stop at TIME, e.g. 05:30 or "tomorrow 06:00" (default: run until
#                        Ctrl-C)
#       --once           copy what's there now, then stop
#   -n, --dry-run        list what would be copied, then stop
#       --finish         (not implemented yet) after the session: rename the ASIAIR's target
#                        folder to OBJECT-FILTER-DATE and move it to its archive folder
#   -h, --help
#
# It reads <source>/ASIAIR/<Autorun|Plan>/Light/<object>/ and copies its .fit and .fits files.
# Nothing on the ASIAIR is changed. A frame is copied once its size has stopped changing (or
# it's more than a minute old), as NAME.part, then renamed; so neither lights/ nor the live
# stack ever sees a half-written frame. Each frame copied is listed in the session's
# analysis/live-copied.txt and never copied again, even if you delete it from lights/; a frame
# already in lights/ (copied by hand, say) is listed and left alone. Flats aren't copied.
# One run at a time per session.
#
# Exit codes: 0 ok, 1 usage error or no ASIAIR share, 2 some frames could not be copied.

set -euo pipefail
# shellcheck source=../lib/pi-common.sh
source "$(dirname "$(realpath "$0")")/../lib/pi-common.sh"
pis_load_config

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

object="" mode="" source=${PI_ASIAIR_DIR:-} stack=${PI_LIVE_STACK_DIR:-}
interval=30 idle=15 until="" once=false dry=false
args=()
while (($#)); do
  case $1 in
    -o|--object)   pis_need_value "$@"; object=$2; shift ;;
    --autorun|--plan)
      m=${1#--}; m=${m^}
      [[ -z $mode || $mode == "$m" ]] || pis_die "give --autorun or --plan, not both"
      mode=$m ;;
    -s|--source)   pis_need_value "$@"; source=$2; shift ;;
    -l|--stack)    pis_need_value "$@"; stack=$2; shift ;;
    --no-stack)    stack="" ;;
    -i|--interval) pis_need_value "$@"; interval=$2; shift ;;
    --idle)        pis_need_value "$@"; idle=$2; shift ;;
    --until)       pis_need_value "$@"; until=$2; shift ;;
    --once)        once=true ;;
    -n|--dry-run)  dry=true once=true ;;
    --finish)      pis_die "--finish is not implemented yet: rename and move the ASIAIR's folder by hand" ;;
    -h|--help)     usage; exit 0 ;;
    --)            shift; args+=("$@"); break ;;
    -?*)           pis_die "unknown option: $1 (see --help)" ;;
    *)             args+=("$1") ;;
  esac
  shift
done
((${#args[@]} <= 1)) || pis_die "give at most one session folder"
[[ -n $mode ]] || pis_die "say where the ASIAIR is saving: --autorun or --plan"
[[ $interval =~ ^[1-9][0-9]*$ ]] || pis_die "--interval must be whole seconds: $interval"
[[ $idle =~ ^[0-9]+$ ]] || pis_die "--idle must be whole minutes: $idle"

start=${args[0]:-.}
[[ -d $start ]] || pis_die "no such folder: $start"
pis_find_scope "$(realpath "$start")"
[[ $scope_kind == session ]] ||
  pis_die "not in a session folder (NAME-sess-YYYYMMDD): $start; make one with pi-new-session.sh"
session=$scope_dir sname=${scope_dir##*/}
object=${object:-${sname%%-*}}
lights=$session/lights list=$session/analysis/live-copied.txt
[[ -d $lights ]] || pis_die "the session has no lights/ folder: $session"

stop_at=""
if [[ -n $until ]]; then
  stop_at=$(date -d "$until" +%s 2>/dev/null) || pis_die "--until: not a time: $until"
  (($(date +%s) < stop_at)) || stop_at=$((stop_at + 86400))   # 05:30 given at 21:00: tomorrow
  (($(date +%s) < stop_at)) || pis_die "--until: that time has passed: $until"
fi

# --- the ASIAIR's share --------------------------------------------------------------------
if [[ -z $source ]]; then
  shares=()
  for d in "/run/user/$(id -u)"/gvfs/smb-share:*; do
    [[ -d $d/ASIAIR ]] && shares+=("$d")
  done
  if ((${#shares[@]} > 1)); then
    echo "error: more than one ASIAIR share is mounted; choose one with --source:" >&2
    printf '  %s\n' "${shares[@]}" >&2
    exit 1
  elif ((${#shares[@]} == 1)); then
    source=${shares[0]}
  elif mountpoint -q /mnt/asiair 2>/dev/null; then
    source=/mnt/asiair
  else
    pis_die "no ASIAIR share found: open it in the file manager (smb://asiair/), or use --source"
  fi
fi
[[ -d $source/ASIAIR ]] || pis_die "not an ASIAIR image share (no ASIAIR/ folder): $source"
source=$(realpath "$source")
src=$source/ASIAIR/$mode/Light/$object

if [[ -n $stack ]]; then
  [[ -d $stack ]] || pis_die "the live stack's folder not found: $stack (or use --no-stack)"
  stack=$(realpath "$stack")
fi
echo "From:  $src"
echo "To:    $lights"
[[ -z $stack ]] || echo "Stack: $stack"

# --- one run at a time; the list of frames copied ------------------------------------------
declare -A copied=()
if ! $dry; then
  mkdir -p -- "$session/analysis"
  exec 8>>"$list" || pis_die "could not open $list"
  flock -n 8 || pis_die "another pi-live-copy.sh run is copying into this session"
fi
if [[ -f $list ]]; then
  while IFS= read -r f; do [[ -n $f ]] && copied[$f]=1; done <"$list"
fi

part=""
cleanup() { [[ -z $part ]] || rm -f -- "$part"; }
trap cleanup EXIT
stopping=false
trap 'stopping=true' INT TERM

# copy FROM TO: as TO.part, renamed once whole; the size must match the source's
copy_one() {
  local from=$1 to=$2 size=$3
  part=$to.part
  if ! { cp --preserve=timestamps -- "$from" "$part" 2>/dev/null &&
         [[ $(stat -c %s -- "$part") == "$size" ]] && mv -f -- "$part" "$to"; }; then
    rm -f -- "$part"; part=""; return 1
  fi
  part=""
}

declare -A last_size=() failed=()
n=0 waiting=false warned=false
last_new=$(date +%s)
pass() {  # one look at the ASIAIR's folder
  local name size mtime now to
  if [[ ! -d $src ]]; then
    $once && pis_die "no such folder on the ASIAIR: $src"
    $waiting || echo "Waiting for $src to appear ..."
    waiting=true
    return
  fi
  now=$(date +%s)
  while IFS=$'\t' read -r name size mtime; do
    $stopping && return
    [[ -n ${copied[$name]:-} ]] && continue
    mtime=${mtime%.*}
    # whole once its size has stopped changing between looks, or it's over a minute old
    if ! { [[ ${last_size[$name]:-} == "$size" ]] || ((now - mtime > 60)); } || ((size == 0)); then
      last_size[$name]=$size
      continue
    fi
    to=$lights/$name
    if [[ -e $to ]]; then
      if [[ $(stat -c %s -- "$to") != "$size" ]]; then
        echo "warning: $name is in lights/ already, with another size; left alone" >&2
      fi
      $dry || echo "$name" >>"$list"
      copied[$name]=1
      continue
    fi
    if $dry; then
      echo "would copy  $name"
      copied[$name]=1 n=$((n + 1))
      continue
    fi
    if ! copy_one "$src/$name" "$to" "$size"; then
      echo "warning: could not copy $name; will try again" >&2
      failed[$name]=1
      continue
    fi
    echo "$name" >>"$list"
    unset 'failed[$name]'
    copied[$name]=1 n=$((n + 1)) last_new=$now warned=false
    if [[ -n $stack && ! -e $stack/$name ]] && ! copy_one "$to" "$stack/$name" "$size"; then
      echo "warning: copied $name to lights/, but not to the live stack" >&2
    fi
    printf '%s  %4d  %s\n' "$(date +%H:%M:%S)" "$n" "$name"
  done < <(find "$src" -maxdepth 1 -type f \( -iname '*.fit' -o -iname '*.fits' \) \
             -printf '%f\t%s\t%T@\n' 2>/dev/null | sort)
  if ! $once && ! $warned && ((idle > 0 && now - last_new >= idle * 60)); then
    echo "$(date +%H:%M:%S)  warning: no new frame for $(((now - last_new) / 60)) minutes" >&2
    warned=true
  fi
}

if $once; then
  pass
  if ! $dry; then
    later=0
    for name in "${!last_size[@]}"; do [[ -n ${copied[$name]:-} ]] || later=$((later + 1)); done
    ((later == 0)) || echo "$later frame(s) still being written; run again to copy them"
  fi
else
  echo "Copying new frames every ${interval}s$([[ -n $stop_at ]] && date -d "@$stop_at" +" until %a %H:%M"). Ctrl-C stops."
  while ! $stopping; do
    pass
    [[ -n $stop_at ]] && (($(date +%s) >= stop_at)) && break
    $stopping || { sleep "$interval" & wait $! || true; }
  done
  echo
fi
echo "$n frame(s) $($dry && echo "would be copied" || echo copied)."
if ((${#failed[@]})); then
  echo "error: ${#failed[@]} frame(s) could not be copied:" >&2
  printf '  %s\n' "${!failed[@]}" >&2
  exit 2
fi
