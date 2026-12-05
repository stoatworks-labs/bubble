#!/usr/bin/env bash
#
# Everything, in the order that fails fastest. (ferrofluid's script by way of
# fountain, filings, intensifier, convergence and lithophane; bubble's steps.)
#
# The build is universal and fresh on purpose. An arm64-only bundle builds and
# tests perfectly well here and then fails to load in an Intel Resolume, and
# the build log calls it a success either way -- so the architecture is
# checked with lipo, never with the log. KEEP_BUILD=1 reuses the build
# directory instead of deleting it first.
#
#     OXBOW=/path/to/oxbow tools/verify.sh [BUILD_DIR]
#
# oxbow is required, and named: there is no default path (the fleet's usual
# ~/Projects/resolume/oxbow/build/oxbow is not built on this Mac, and a
# default that is missing must not read as a skip). A host's reading of the
# bundle (id, name, type, a rendered selftest) is the only check that the FFGL
# name field survives, and a verify that passes with it skipped has not
# verified the bundle. So are Resolume Arena's demo clips: the alpha decision
# is checked on two of them, and Exposure's default was decided on all of
# media/AV and media/Shop74.
#
# Set TMPDIR to a directory you can write: on this Mac a heredoc (mutate.sh
# has one) hangs without it.
#
# The repo is public and has CI (.github/workflows/ci.yml: macOS and Windows
# builds and the checks that need no GL) and a release workflow; this script
# is the verification, run on this Mac.
#
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="${1:-$REPO/build-verify}"

cd "$REPO"

step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
fail() { printf '\033[31mFAIL\033[0m %s\n' "$1"; exit 1; }

#---------------------------------------------------------------------------
# GLSL reserved words, declared as identifiers.
#
# glslc catches these, but the trap most likely to be walked into gets its own
# grep that always runs. The list is GLSL 4.10's keywords reserved for future
# use (3.6) plus the ones already bitten: `packed` passed Apple's compiler and
# glslc and failed only Mesa (atrac); noise1..noise4 are built-ins a user
# function is silently shadowed by (dice); `any` is a built-in function and
# `far`/`near` are reserved on some compilers.
#---------------------------------------------------------------------------
reserved_words() {
	local words="common partition active asm class union enum typedef template this resource goto inline noinline
	             public static extern external interface long short half fixed unsigned superp input output filter
	             sizeof cast namespace using packed sample patch layout flat smooth noperspective precise
	             noise1 noise2 noise3 noise4 any far near"
	local bad=0 word
	for word in $words; do
		if grep -nE "(float|int|uint|bool|vec[234]|ivec[234]|uvec[234]|mat[234])[[:space:]]+$word[[:space:]]*[;=,)(\[]" \
		            source/Shaders.cpp >/dev/null 2>&1; then
			printf '   "%s" is declared as an identifier and is a GLSL reserved word\n' "$word"
			bad=$(( bad + 1 ))
		fi
	done
	# M_PI is not in every compiler's prelude: the fleet writes kPi.
	if grep -n 'M_PI' source/*.cpp source/*.h >/dev/null 2>&1; then
		printf '   M_PI is used; write kPi\n'
		bad=$(( bad + 1 ))
	fi
	[ "$bad" -eq 0 ] && printf '   none of the reserved words is used as an identifier, and no M_PI\n'
	return "$bad"
}

step "GLSL reserved words"
reserved_words || fail "a GLSL reserved word is used as an identifier"

#---------------------------------------------------------------------------
step "Shaders"
#---------------------------------------------------------------------------
tools/glslc.sh || fail "a shader does not compile"

#---------------------------------------------------------------------------
step "Demo: the browser copy of the shaders, and the .wasm's sources"
#---------------------------------------------------------------------------
# demo/ runs the plugin's own C++ as committed WebAssembly and carries its own
# copy of the GLSL; both drift quietly. This compares the GLSL character for
# character (and the order the plugin joins it in), checks every uniform each
# pass declares is set by the setter its type takes (WebGL2 drops a wrong one
# silently), and checks the .wasm's recorded inputs -- the plugin's sources,
# the CIE tables and cmake/CieTables.cmake, the SDK's files, the glue -- still
# hash as they did when demo/tools/build-wasm.sh built it (rebuilding needs
# emscripten). pinhole's step.
if [[ -f demo/tools/check_shaders.py ]]; then
	python3 demo/tools/check_shaders.py || fail "the demo's copies have drifted from the plugin's"
else
	echo "   skipped: no demo/"
fi

#---------------------------------------------------------------------------
step "Submodule"
#---------------------------------------------------------------------------
if [[ ! -f external/ffgl/CMakeLists.txt ]]; then
	fail "FFGL SDK missing -- run: git submodule update --init --recursive"
fi
pin="$(git -C "$REPO/external/ffgl" rev-parse --short=7 HEAD)"
[[ "$pin" == "b1afaf9" ]] || fail "FFGL SDK at $pin, not the fleet's b1afaf9"
echo "ok   FFGL SDK pinned at $pin"

#---------------------------------------------------------------------------
step "Build (universal, Release, fresh)"
#---------------------------------------------------------------------------
[[ "${KEEP_BUILD:-0}" == 1 ]] || rm -rf "$BUILD"
log="$( mktemp )"
cmake -B "$BUILD" -DCMAKE_BUILD_TYPE=Release -DBUBBLE_BUILD_TOOLS=ON >"$log" 2>&1 || { cat "$log"; fail "configure"; }
cmake --build "$BUILD" -j6 >"$log" 2>&1 || { tail -40 "$log"; fail "build"; }
# The SDK's own FFGLUtilities.cpp warns about RAND_MAX; anything else is ours.
if grep -E 'warning:' "$log" | grep -v 'external/ffgl' | grep -q .; then
	grep -E 'warning:' "$log" | grep -v 'external/ffgl' | sed 's/^/   /'
	fail "a warning in this repo's code"
fi
rm -f "$log"
echo "ok   built, no warnings outside the SDK"
BBTEST="$BUILD/bbtest"

#---------------------------------------------------------------------------
step "Bundle"
#---------------------------------------------------------------------------
[[ -n "${OXBOW:-}" ]] || fail "OXBOW is not set -- pass OXBOW=/path/to/oxbow (it is not optional here, and there is no default)"
[[ -x "$OXBOW" ]] || fail "no oxbow at $OXBOW -- build it and pass OXBOW=/path/to/oxbow (it is not optional here)"
declared="$( sed -n 's/^[[:space:]]*VERSION \([0-9.]*\)$/\1/p' CMakeLists.txt | head -1 )"
grep -q "versionFallback = \"v$declared\"" source/StoatworksAbout.h || fail "StoatworksAbout.h's versionFallback is not v$declared"
check_bundle() {
	local name="$1" id="$2" display="$3" ffid="$4" kind="$5"
	local bundle="$BUILD/$name.bundle" binary="$BUILD/$name.bundle/Contents/MacOS/$name"
	[[ -f "$binary" ]] || fail "no binary at $binary"
	local arches; arches="$(lipo -archs "$binary")"
	[[ "$arches" == *arm64* ]]  || fail "$name: no arm64 slice (got: $arches)"
	[[ "$arches" == *x86_64* ]] || fail "$name: no x86_64 slice (got: $arches)"
	# Captured, then matched from a herestring -- never `nm ... | grep -q`: under
	# pipefail the grep's early exit SIGPIPEs nm and fails the pipeline.
	local symbols; symbols=$( nm -gU "$binary" 2>/dev/null || true )
	grep -q '_plugMain' <<<"$symbols" || fail "$name: plugMain not exported"
	local plist="$bundle/Contents/Info.plist"
	[[ -f "$plist" ]] || fail "$name: no Info.plist"
	read_plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist" 2>/dev/null || true; }
	[[ "$( read_plist CFBundleIdentifier )" == "$id" ]] || fail "$name: bundle id is '$( read_plist CFBundleIdentifier )'"
	[[ "$( read_plist CFBundleExecutable )" == "$name" ]] || fail "$name: CFBundleExecutable is wrong"
	[[ "$( read_plist CFBundlePackageType )" == "BNDL" ]] || fail "$name: CFBundlePackageType is not BNDL"
	[[ "$( read_plist CFBundleVersion )" == "$declared" ]] || fail "$name: plist version != CMakeLists $declared"
	codesign --force --sign - --timestamp=none "$bundle" >/dev/null 2>&1 || fail "$name: could not be ad-hoc signed"
	codesign --verify --deep --strict "$bundle" >/dev/null 2>&1 || fail "$name: the ad-hoc signature does not verify"
	echo "ok   $name: $arches, plugMain exported, $id, BNDL, v$declared, ad-hoc signed and verified"
	# What a host reads: id, name, type. The FFGL name field is char[16] and not
	# null-terminated, so only something reading it back as a host does notices
	# a truncation. oxbow's selftest renders far faster than real time
	# (fountain's trap: the clock's unit has to settle without the wall).
	local probe; probe="$( "$OXBOW" probe "$bundle" 2>&1 || true )"
	printf '%s\n' "$probe" | sed -n '1,3p' | sed 's/^/   /'
	grep -q "id:          $ffid" <<<"$probe" || fail "oxbow did not read the id $ffid"
	grep -q "name:        $display\$" <<<"$probe" || fail "oxbow did not read the name '$display'"
	grep -q "type:        $kind" <<<"$probe" || fail "oxbow did not read the type as $kind"
	local selftest; selftest="$( "$OXBOW" selftest "$bundle" 2>&1 || true )"
	grep -q "selftest:    PASS" <<<"$selftest" || { printf '%s\n' "$selftest" | tail -5; fail "oxbow selftest failed on $name"; }
	echo "ok   a host reads $display $ffid $kind, and oxbow selftest renders through it"
}
check_bundle "Bubble" "com.stoatworks.ffgl.bubble" "SW Bubble" "BB01" "effect"

#---------------------------------------------------------------------------
step "Checks (this Mac's GPU, 1280x720 and 320x180)"
#---------------------------------------------------------------------------
# Every claim, one flag each, each at both rasters. The list is read from
# bbtest itself, so a new check cannot be left out here. --model needs no GL.
CHECKS="$( "$BBTEST" --help | sed -n 's/^  checks, one flag each://p' | tr -d '-' )"
[[ -n "$CHECKS" ]] || fail "could not read the list of checks from bbtest --help"
for check in $CHECKS; do
	if out=$( "$BBTEST" --$check 2>&1 ); then
		printf '   ok   bbtest --%s: %s measurements\n' "$check" "$( printf '%s\n' "$out" | grep -c '^  ok' )"
	else
		printf '%s\n' "$out" | grep -E 'FAIL' | sed 's/^/      /'
		fail "bbtest --$check"
	fi
done

#---------------------------------------------------------------------------
step "Software renderer (Apple's, at 320x180)"
#---------------------------------------------------------------------------
# Every check again on Apple's software renderer: another rasteriser, another
# float pipeline. All of them, not a subset (AGENTS.md: what holds where).
for check in $CHECKS; do
	if out=$( BBTEST_RENDERER=software "$BBTEST" --$check --size 320x180 2>&1 ); then
		printf '   ok   bbtest --%s (software): %s measurements\n' "$check" "$( printf '%s\n' "$out" | grep -c '^  ok' )"
	else
		printf '%s\n' "$out" | grep -E 'FAIL' | sed 's/^/      /'
		fail "bbtest --$check on the software renderer -- run: BBTEST_RENDERER=software $BBTEST --$check --size 320x180"
	fi
done

#---------------------------------------------------------------------------
step "Offline"
#---------------------------------------------------------------------------
"$BBTEST" --offline >/dev/null || fail "bbtest --offline"
echo "ok   bbtest --offline"

#---------------------------------------------------------------------------
step "Alpha on Resolume's clips"
#---------------------------------------------------------------------------
if out=$( python3 tools/clips.py alpha --build "$BUILD" 2>&1 ); then
	printf '%s\n' "$out" | grep -E '^  (ok|FAIL)'
else
	printf '%s\n' "$out" | tail -8
	fail "the alpha check on the demo clips"
fi

#---------------------------------------------------------------------------
step "Exposure's default on Resolume's clips"
#---------------------------------------------------------------------------
# The median of the demo clips' 99th-percentile brightest output channel over
# the default film's life at Exposure 1 sets the default (1 / it): this
# re-measures it and reads the default back from the binary.
if out=$( python3 tools/clips.py defaults --build "$BUILD" 2>&1 ); then
	printf '%s\n' "$out" | tail -8 | sed 's/^/   /'
else
	printf '%s\n' "$out" | tail -8 | sed 's/^/   /'
	fail "Exposure's default against the demo clips"
fi

#---------------------------------------------------------------------------
step "Pipe"
#---------------------------------------------------------------------------
# The fleet's --pipe frame format, which the video renders through. Two and a
# half frames in must be exactly two out and a clean exit -- a partial frame is
# the end of the stream, never a frame -- --film N must be N frames, a cue
# naming no parameter, a --set that is not a number or an option and a --set
# of nan must be refused, and a reader that hangs up must end the run with
# exit 1, not SIGPIPE's silent 141. Under bash: zsh has no PIPESTATUS.
frame=$(( 64 * 36 * 4 ))
raw=$( mktemp ); cues=$( mktemp ); out=$( mktemp )
/usr/bin/head -c $(( frame * 5 / 2 )) /dev/zero > "$raw"
status=0
"$BBTEST" --pipe --size 64x36 < "$raw" > "$out" 2>/dev/null || status=$?
got=$( wc -c < "$out" | tr -d ' ' )
[[ "$status" -eq 0 && "$got" == "$(( frame * 2 ))" ]] \
	|| fail "2.5 frames in gave $got bytes out (want $(( frame * 2 ))), exit $status"
status=0
"$BBTEST" --film 3 --size 64x36 > "$out" 2>/dev/null || status=$?
got=$( wc -c < "$out" | tr -d ' ' )
[[ "$status" -eq 0 && "$got" == "$(( frame * 3 ))" ]] || fail "--film 3 gave $got bytes, exit $status"
# Read from a file, not a pipe: a writer killed by SIGPIPE would fail the
# pipeline whatever bbtest did, and the refusal would pass for the wrong reason.
printf '0 No Such Control 0.5\n' > "$cues"
status=0
"$BBTEST" --pipe --size 64x36 --script "$cues" < "$raw" >/dev/null 2>&1 || status=$?
[[ "$status" -eq 2 ]] || fail "a cue naming no parameter gave exit $status, not 2"
for bad in "Black Film=Nope" "Exposure=abc" "Exposure=nan" "Exposure=inf" "Thickness=" "Mix=0.5x"; do
	status=0
	"$BBTEST" --film 1 --size 64x36 --set "$bad" >/dev/null 2>&1 || status=$?
	[[ "$status" -eq 2 ]] || fail "--set '$bad' gave exit $status, not 2"
done
status=0
"$BBTEST" --film 1 --size 64x36 --set "Black Film=Newton" >/dev/null 2>&1 || status=$?
[[ "$status" -eq 0 ]] || fail "--set 'Black Film=Newton' (an option by name) gave exit $status"
/usr/bin/head -c $(( frame * 20 )) /dev/zero > "$raw"
set +e
"$BBTEST" --pipe --size 64x36 < "$raw" 2>/dev/null | /usr/bin/head -c 1 >/dev/null
s1=${PIPESTATUS[0]}
"$BBTEST" --film 20 --size 64x36 2>/dev/null | /usr/bin/head -c 1 >/dev/null
s2=${PIPESTATUS[0]}
set -e
[[ "$s1" -eq 1 && "$s2" -eq 1 ]] || fail "a closed stdout gave exit $s1 (--pipe), $s2 (--film), not 1"
echo "ok   2.5 frames in, exactly 2 out; --film 3 is 3; a bad cue, a bad option, abc, nan, inf, an empty value and 0.5x refused (exit 2); an option by name taken; | head -c 1 exits 1, not 141"
# Resolume draws each instant two or more times (preview, output,
# thumbnails): every frame drawn three times at its host time must give the
# same bytes as once -- stirred, a Pop, the burst, empty and a new film.
printf '0 Swirl 0.5\n0 Slow Motion 0\n0 Refill 0.01\n4 Pop 1\n5 Pop 0\n' > "$cues"
once=$( mktemp ); thrice=$( mktemp )
"$BBTEST" --film 30 --size 64x36 --script "$cues" > "$once" 2>/dev/null || fail "--film 30 with cues"
"$BBTEST" --film 30 --size 64x36 --script "$cues" --repeat 3 > "$thrice" 2>/dev/null || fail "--film 30 --repeat 3 with cues"
[[ "$( wc -c < "$once" | tr -d ' ' )" == "$(( frame * 30 ))" ]] || fail "--film 30 gave the wrong size"
cmp -s "$once" "$thrice" || fail "every frame drawn three times differs from once (a repeat draw advanced something)"
echo "ok   30 frames stirred, popped and refilled: drawn three times a frame (--repeat 3), byte for byte the same as once"
rm -f "$raw" "$cues" "$out" "$once" "$thrice"

#---------------------------------------------------------------------------
step "Negative controls"
#---------------------------------------------------------------------------
# Every check above, against a model that is deliberately wrong, required to
# FAIL. A check that cannot fail is not a check.
if out=$( "$BBTEST" --negative 2>&1 ); then
	printf '%s\n' "$out" | grep -E '^negative controls' | sed 's/^/   /'
else
	printf '%s\n' "$out" | grep -E 'PASSED against|undetected' | sed 's/^/      /'
	fail "a negative control went undetected"
fi

#---------------------------------------------------------------------------
step "Mutants"
#---------------------------------------------------------------------------
tools/mutate.sh | grep -E '^== mutant|^   (ok|FAIL)|^mutants' || fail "a mutant survived"

#---------------------------------------------------------------------------
step "Dead controls"
#---------------------------------------------------------------------------
# The only thing that catches a uniform whose name does not match the C++.
python3 tools/sweep.py --build "$BUILD" || fail "a dead control"
# The honesty check: with no per-control context, what goes dead? (Recorded
# in AGENTS.md; not a failure.)
python3 tools/sweep.py --build "$BUILD" --bare || true

#---------------------------------------------------------------------------
# Arena presets: the XML compiled into the plugin (presets/arena/**.xml) must be
# what presets/arena.json says, built by the fleet kit in
# stoatworks-backend/resolume-presets. The kit lives outside this repo, so a
# machine without the backend checkout skips the check.
#---------------------------------------------------------------------------
step "Arena presets"
KIT="${ARENA_PRESETS_KIT:-$HOME/Projects/infrastructure/stoatworks-backend/resolume-presets/arena_presets.py}"
if [[ ! -f "$KIT" ]]; then
	printf '   skipped: no kit at %s -- presets/arena/**.xml is UNCHECKED\n' "$KIT"
elif python3 "$KIT" build . --check >/dev/null 2>&1; then
	printf '   ok   presets/arena/**.xml agrees with presets/arena.json\n'
else
	fail "presets/arena/**.xml is stale: run $KIT build ."
fi

#---------------------------------------------------------------------------
step "Cost"
#---------------------------------------------------------------------------
"$BBTEST" --bench

printf '\n\033[32mall green\033[0m\n'
