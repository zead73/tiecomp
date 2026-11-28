#!/bin/bash
# Phase 6: the same scene under picom (tests/picom-like/picom.conf) and under
# tiecomp with matching settings and rules must look alike: shadows, rounded
# corners, dimming, rules, blur. Also checks the rules file. Private Xvfb :92.
cd "$(dirname "$0")/.." || exit 1
command -v picom >/dev/null || { echo "skip: picom not installed"; exit 0; }
mkdir -p out; O=$(mktemp -d "$PWD/out/look.XXXXXX")
fail=0 n=0
ok() { n=$((n+1)); echo "ok   $1"; }
bad() { n=$((n+1)); fail=$((fail+1)); echo "FAIL $1"; }
timeout 60 tests/scene.sh picom $O/picom $PWD/tests/picom-like/picom.conf >/dev/null 2>&1
timeout 60 tests/scene.sh tiecomp $O/tiecomp >/dev/null 2>&1
for s in kittyfocus otherfocus fullbelow fullfocus; do
  big=$(magick $O/picom/$s.png $O/tiecomp/$s.png -compose difference -composite -colorspace gray -threshold 4% -format '%[fx:int(mean*w*h)]' info:)
  # of 700000 pixels; the odd corner pixel differs in antialiasing
  [ -n "$big" ] && [ $big -le 150 ] && ok "$s matches picom ($big pixels differ)" || bad "$s: $big pixels differ"
done
# the scene must actually show the effects, or matching would mean nothing
colours=$(magick $O/tiecomp/kittyfocus.png -format %k info:)
[ $colours -gt 500 ] && ok "scene has shadows and blur in it ($colours colours)" || bad "scene is flat"
grep -qE 'not understood|shader' $O/tiecomp/comp.log && bad "log complains" || ok "rules and shaders load cleanly"

# rules: reload, bad lines, and "save" must not touch them
D=:92
Xvfb $D -screen 0 400x300x24 >$O/x.log 2>&1 & XV=$!
export DISPLAY=$D TIECOMP_SOCKET=$O/ctl.sock TIECOMP_CONFIG=$O/cfg/tiecomp.conf TIECOMP_DEBUG=1
mkdir -p $O/cfg
printf '%s_time = 0\n' fade open close show hide >$TIECOMP_CONFIG
printf '%s = 0\n' wobble inactive_dim corner_radius shadow_radius blur_strength cube_time >>$TIECOMP_CONFIG
sleep 1
mkfifo $O/w.in $O/a.in
out/tctest 390 290 5 5 000000 --override <$O/w.in >$O/w.log & W=$!; exec 7>$O/w.in
out/tiecomp >$O/rules.log 2>&1 & TC=$!
sleep 0.5; echo wallpaper 000000 >&7
out/tctest 50 50 100 100 FF0000 --managed --class Thing <$O/a.in >$O/a.log & A=$!; exec 8>$O/a.in
px() { sleep 0.5; import -window root $O/s.png; local c=$(magick $O/s.png -format "%[hex:u.p{$1,$2}]" info:); echo ${c:0:6}; }
[ $(px 100 100) = FF0000 ] && ok "no rules file: opaque" || bad "opaque: $(px 100 100)"
printf 'nonsense here\nopacity class thing 0.5\nopacity class Thing 0.25\nopacity class Thing 0.75\n' >$O/cfg/rules.conf
out/tiecomp --msg reload >/dev/null
c=$(px 100 100); [ $c = 400000 -o $c = 3F0000 ] && ok "reload applies the first matching rule, case and all" || bad "rule: $c"
grep -q 'line 1: not understood' $O/rules.log && ok "a bad line is reported and skipped" || bad "bad line"
before=$(md5sum <$O/cfg/rules.conf); out/tiecomp --msg save >/dev/null
[ "$before" = "$(md5sum <$O/cfg/rules.conf)" ] && ok "save leaves the rules alone" || bad "save changed rules"
echo 'corners off class Thing' >$O/cfg/rules.conf; out/tiecomp --msg set corner_radius 20 >/dev/null; out/tiecomp --msg reload >/dev/null
out/tiecomp --msg set corner_radius 20 >/dev/null
[ $(px 51 51) = FF0000 ] && ok "corners off rule" || bad "corners off: $(px 51 51)"
: >$O/cfg/rules.conf; out/tiecomp --msg reload >/dev/null; out/tiecomp --msg set corner_radius 20 >/dev/null
[ $(px 51 51) = 000000 ] && ok "without it the corner is rounded" || bad "rounded: $(px 51 51)"
kill $TC $A $W $XV; wait 2>/dev/null
echo "$((n-fail))/$n passed (files in $O)"
exit $((fail>0))
