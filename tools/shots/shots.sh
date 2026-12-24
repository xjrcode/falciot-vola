#!/bin/zsh
# The website's pictures (docs/img), every scene of scenes.txt in its four variants: flat or Liquid Glass, light or dark.
#
#   tools/shots/shots.sh --app build/dev-shots/Vola.app [--active] [--out <folder>] [scene name ...]
#
# --app     a built bundle (APP=build/dev-shots/Vola.app ./build-app.sh). It is copied to the work folder with its
#           own bundle identifier and signed ad hoc, so no preference of the person's own Vola is read or written.
# --active  the window is opened through LaunchServices and made key, as the published pictures need (without it the
#           default button and the window buttons are grey). A KEY WINDOW TAKES THE KEYBOARD: run it only while
#           nobody is typing on this Mac (about 11 s a picture), and look at every picture afterwards.
#           Without --active the app never takes the focus: use that for trial runs.
# --out     where the pictures go (default <work>/out). Look at them, then copy them to docs/img.
# Scenes    none: all of them. The work folder is $SHOTS_WORK, else $TMPDIR/vola-shots.
#
# Each run uses a temporary profile made by make_profile.py from demo/ (the only data a picture shows) and captures
# only its own windows with `screencapture -l` (the app's own pictures draw no glass), which needs the screen
# recording permission of whoever runs it. Names: <name>-light.png, <name>-dark.png, <name>-glass-light.png,
# <name>-glass-dark.png; environment-variables.png and environment-variables-dark.png. MECHANICS.md has the rest.
set -u
T=${0:A:h}; active=0; app=""; out=""; only=()
while [ $# -gt 0 ]; do case $1 in
  --active) active=1 ;; --app) app=$2; shift ;; --out) out=$2; shift ;; *) only+=($1) ;;
esac; shift; done
[ -d "$app" ] || { echo "usage: shots.sh --app <built Vola.app> [--active] [--out <folder>] [scene ...]"; exit 2; }
W=${SHOTS_WORK:-${TMPDIR:-/tmp}/vola-shots}; out=${out:-$W/out}; mkdir -p $W/app $out
rm -rf $W/app/VolaShots.app; cp -R $app $W/app/VolaShots.app
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier local.vola.app.shots" $W/app/VolaShots.app/Contents/Info.plist
# Without the Finder's service: macOS could take the copy for the Vola that answers it.
/usr/libexec/PlistBuddy -c "Delete :NSServices" $W/app/VolaShots.app/Contents/Info.plist 2> /dev/null
codesign --force --deep -s - $W/app/VolaShots.app 2> /dev/null || { echo "could not sign the copy"; exit 1; }
swiftc -O $T/crop.swift -o $W/crop || exit 1
B=$W/app/VolaShots.app

# One run: <profile scene> <light|dark> <flat|glass> <ui-demo scene> <run folder> [extra arguments]; prints the UIDEMO lines.
shoot() {
  local scene=$1 look=$2 g=$3 demo=$4 R=$5; shift 5
  GLASS=$([ $g = glass ] && echo 1 || echo 0) python3 -I $T/make_profile.py $scene $R > /dev/null || return 1
  mkdir -p $R/home $R/cap; : > $R/out.txt
  local args=(--profile $R/profile --ui-demo $demo --window-size 1480x865 "$@" --appearance $look -AppleLanguages '(en)' -ApplePersistenceIgnoreState YES)
  if [ $active = 1 ]; then
    open -n -W -a $B --stdout $R/out.txt --stderr $R/err.txt --env CFFIXED_USER_HOME=$R/home --args $args --active YES &
  else
    CFFIXED_USER_HOME=$R/home $B/Contents/MacOS/Vola $args > $R/out.txt 2> $R/err.txt &
  fi
  local pid=$!
  for i in $(seq 1 80); do grep -q UIDEMO $R/out.txt 2> /dev/null && break; sleep 0.5; done
  sleep 0.8
  for n in $(grep -o 'window=[0-9]*' $R/out.txt | cut -d= -f2); do screencapture -x -o -l$n $R/cap/$n.png 2>> $R/err.txt; done
  grep UIDEMO $R/out.txt
  wait $pid
}

fail=0
grep -v '^#' $T/scenes.txt | while read name scene demo kind extra; do
  [ -n "$name" ] || continue
  [ ${#only} -eq 0 ] || (( ${only[(Ie)$name]} )) || continue
  for look in light dark; do for g in flat glass; do
    [ $kind = envcrop ] && [ $g = glass ] && continue
    R=$W/work/$name-$g-$look; ok=0
    for try in 1 2 3; do
      r=$(shoot $scene $look $g $demo $R ${=extra} < /dev/null)
      if [ $active = 0 ] || echo "$r" | grep -q "active=true"; then ok=1; break; fi
      sleep 2
    done
    # The capture of a sheet or popover window holds its whole window group: the last window listed is the one.
    src=$R/cap/$(grep -o 'window=[0-9]*' $R/out.txt | cut -d= -f2 | tail -1).png
    f=$out/$name$([ $g = glass ] && echo -glass)-$look.png
    [ $kind = envcrop ] && f=$out/$name$([ $look = dark ] && echo -dark).png
    if [ ! -f $src ]; then echo "$name $g $look MISSING"; fail=1; continue; fi
    case $kind in
      bc) $W/crop $src $f 500 124 1960 1480 ;;       # the 980x740 sheet, by its place in the 1480x865 window
      envcrop) $W/crop $src $f 1162 384 1078 872 ;;   # the sheet's right pane, down to the line above its buttons
      utilities) $W/crop $src $f 0 0 1840 1280 ;;    # the Utilities window, 920x640
      *) $W/crop $src $f 0 0 2960 1730 2200 ;;
    esac
    echo "$name $g $look $([ $ok = 1 ] && echo ok || echo NOT-ACTIVE) -> $f"
  done; done
done
echo "pictures in $out"
