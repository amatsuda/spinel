#!/bin/bash
# check.sh STEP: one step of the workflow, run in the workspace: the tree under test is src/, the logs go to logs/.
set -o pipefail
export LANG=C.UTF-8 LC_ALL=C.UTF-8; W=$PWD; L=$W/logs; J=$(nproc); mkdir -p "$L"; t0=$SECONDS
say() { echo "$1 ($((SECONDS - t0)) s)" | tee -a "$GITHUB_STEP_SUMMARY"; }
failures() { grep -aE '^(FAIL|ERROR|ERR)[: ]|: FAIL$|^make(\[[0-9]+\])?: \*\*\*' "$1" | sort -u | head -60 | tee -a "$GITHUB_STEP_SUMMARY"; }
case "$1" in
packages-install)
  sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq clang lld ccache zstd libssl-dev zlib1g-dev \
    libffi-dev libgmp-dev libsqlite3-dev sqlite3 > "$L/apt" 2>&1 || { tail -20 "$L/apt"; exit 1; }
  gem install --no-document ffi > "$L/gem" 2>&1 || { tail -5 "$L/gem"; exit 1; }
  git config --global user.name check; git config --global user.email check@localhost; git config --global init.defaultBranch master
  clang --version | head -1; ruby -v; nproc; free -g | sed -n 2p; df -h . | tail -1;;
build)
  export CCACHE_DIR=$W/ccache CCACHE_MAXSIZE=500M; cd src || exit 1; echo "commit $(git rev-parse HEAD)" | tee -a "$GITHUB_STEP_SUMMARY"
  make deps > "$L/deps" 2>&1 || { tail -5 "$L/deps"; exit 1; }
  make -j"$J" CC="ccache clang" > "$L/build" 2>&1 || { say "BUILD FAILED"; grep 'error:' "$L/build" | head -20; tail -5 "$L/build"; exit 1; }
  say "build ok"; ccache -s | head -5; cd ..; tar -c src | zstd -T0 -3 -q -o tree.tar.zst && ls -la tree.tar.zst;;
unpack) tar --zstd -xf tree.tar.zst && rm tree.tar.zst;;
suite-*)
  IFS=- read -r _ k n <<< "$1"; cd src || exit 1
  timeout 80m make -k -j"$J" CC=clang OPT=-O0 TEST_LD=lld test-corpus TEST_SHARD="$k/$n" > "$L/test" 2>&1 < /dev/null; rc=$?
  say "corpus $k/$n exit $rc: $(grep -a '^Tests: ' "$L/test" | tail -1)"; failures "$L/test"; exit $rc;;
tests)
  # the tests named in $CHECK_NAMED, whatever slice holds them (a variable of the Makefile's, as TESTS, would reach every command)
  cd src || exit 1; r=""; g=""
  for t in $CHECK_NAMED; do [[ $t =~ ^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*$ ]] || exit 2; f="test/$t.rb"; [[ $t == pkg.*.* ]] && { p=${t#pkg.}; f="packages/${p%%.*}/test/${p#*.}.rb"; }; if [ -e "$f" ]; then r="$r $t"; g="$g build/test-results/$t.ok"; else say "NOTEST: $t"; fi; done
  [ -z "$g" ] || timeout 60m make -k -j"$J" CC=clang OPT=-O0 TEST_LD=lld TEST_RESULT_DIR=build/test-results $g > "$L/test" 2>&1 < /dev/null
  bad=0; for t in $r; do a=$(head -1 "build/test-results/$t.ok" 2>/dev/null); case $a in PASS) say "PASS: $t";; FAIL*|ERR*) bad=1; say "FAIL: $t";; *) bad=1; say "NORESULT: $t"; tail -3 "$L/test";; esac; done; exit $bad;;
modes)
  # the tests the commit adds or changes since it left the project's master (or those named), in the two other Integer modes:
  # the project runs its whole corpus in both before a merge
  cd src || exit 1; sha=$(git rev-parse HEAD)
  if [ -n "$CHECK_NAMED" ]; then names=$CHECK_NAMED; else
    names=$(gh api "repos/matz/spinel/compare/master...$sha" --jq '.files[]|select(.status!="removed")|.filename') || { say "FAIL: no list of the changed files"; exit 1; }
    names=$(sed -nE 's#^test/([A-Za-z0-9_]+)\.rb(\.expected|\.args|\.stdin)?$#\1#p' <<< "$names" | sort -u); fi
  bad=0
  for m in promote wrap; do
    make -s test-list LIST=run SPINEL_INT_OVERFLOW=$m CC=clang 2>/dev/null > "$L/list.$m"; [ "$(wc -l < "$L/list.$m")" -ge 1000 ] || { say "FAIL: no list of the tests in $m"; exit 1; }
    r=""; g=""; for t in $names; do [[ $t =~ ^[A-Za-z0-9_]+$ ]] || exit 2; grep -qx "test/$t.rb" "$L/list.$m" && { r="$r $t"; g="$g build/results-$m/$t.ok"; }; done
    [ -n "$g" ] || { say "$m: none of the changed tests runs in it"; continue; }
    timeout 40m make -k -j"$J" CC=clang OPT=-O0 TEST_LD=lld SPINEL_INT_OVERFLOW=$m TEST_RESULT_DIR=build/results-$m $g > "$L/modes.$m" 2>&1 < /dev/null
    n=0; for t in $r; do a=$(head -1 "build/results-$m/$t.ok" 2>/dev/null); case $a in PASS) n=$((n + 1));; *) bad=1; say "FAIL: $t ($m)"; grep -a -A25 -m1 "stdout diff\|error:" "$L/modes.$m" | head -30;; esac; done
    say "$m: $n of $(wc -w <<< "$r") changed tests pass"
  done; exit $bad;;
legs-*)
  # what `make test` runs beside the corpus: the prerequisites of `test` and `test-run`, every n-th
  IFS=- read -r _ k n <<< "$1"; cd src || exit 1
  make -pnq CC=clang test-run 2>/dev/null | sed -nE 's/^(test|test-run): //p' | tr ' ' '\n' | grep -E '^[a-z0-9-]+$' | grep -vx 'test-corpus-summary' | sort -u > "$L/legs"
  [ "$(wc -l < "$L/legs")" -ge 40 ] || { say "FAIL: only $(wc -l < "$L/legs") legs found"; exit 1; }
  mine=$(awk -v k="$k" -v n="$n" 'NR % n == k % n' "$L/legs")
  timeout 60m make -k -j"$J" CC=clang OPT=-O0 TEST_LD=lld $mine 2>&1 < /dev/null | while IFS= read -r l; do printf '%(%T)T %s\n' -1 "$l"; done > "$L/legs.out"; rc=${PIPESTATUS[0]}
  say "legs $k/$n exit $rc: $(wc -w <<< "$mine") of $(wc -l < "$L/legs"):" $mine; echo $mine; sed 's/^[0-9:]* //' "$L/legs.out" > "$L/legs.plain"; failures "$L/legs.plain"
  grep -aE 'pass|PASS|: ok' "$L/legs.out" | tail -60 | cut -c1-150; exit $rc;;
props)
  # (these compile for long and run for a moment: cc is clang without optimization; what fails so runs again with the plain cc)
  mkdir -p shim; printf '%s\n' '#!/bin/bash' 'a=(); for x in "$@"; do case "$x" in -O|-O[123s]) a+=(-O0);; *) a+=("$x");; esac; done; exec /usr/bin/clang "${a[@]}"' > shim/cc; chmod +x shim/cc
  cd src || exit 1; PATH=$W/shim:$PATH timeout 60m make -k -j"$J" CC=clang gate-props 2>&1 < /dev/null | while IFS= read -r l; do printf '%(%T)T %s\n' -1 "$l"; done > "$L/props"; rc=${PIPESTATUS[0]}
  say "gate-props exit $rc"; [ "$rc" = 0 ] && exit 0
  bad=0; again=$(sed 's/^[0-9:]* //' "$L/props" | sed -nE 's/^make(\[[0-9]+\])?: \*\*\* (\[[^]]*: )?([^] ]+)\]?.*/\3/p' | grep -vx gate-props | sort -u); [ -n "$again" ] || bad=1
  for t in $again; do
    [[ $t =~ ^[a-z0-9_-]+$ ]] && timeout 30m make -k -j"$J" CC=clang "$t" > "$L/props.$t" 2>&1 < /dev/null && say "$t passes with optimization" && continue
    bad=1; say "FAIL $t"; grep -aE 'FAIL|\*\*\*' "$L/props.$t" 2>/dev/null | sort -u | head -10
  done; exit $bad;;
packages-*)
  IFS=- read -r _ k n <<< "$1"; cd src || exit 1; ls packages/*/test/*.rb | awk -v k="$k" -v n="$n" 'NR % n == k % n' > "$L/programs"; export O=$(mktemp -d)
  one() { f=$1; e=$f.expected; [ -e "$e" ] || e=${f%.rb}.expected; [ -e "$e" ] || exit 0; o=$O/${f//\//_}
    if ! bin/spinel "$f" -o "$o" >/dev/null 2>&1; then echo "$f:COMPILE"; elif ! { [ -e "$f.args" ] && eval "a=($(cat "$f.args"))" || a=(); i=/dev/null; [ -e "$f.stdin" ] && i=$f.stdin; timeout 60 "$o" "${a[@]}" 2>/dev/null <"$i"; } | cmp -s - "$e"; then echo "$f:DIFF"; else echo ok; fi; rm -f "$o"; }
  export -f one; mkdir -p ../shim; printf '%s\n' '#!/bin/bash' 'a=(); for x in "$@"; do case "$x" in -O|-O[123s]) a+=(-O0);; *) a+=("$x");; esac; done; exec /usr/bin/clang "${a[@]}"' > ../shim/cc; chmod +x ../shim/cc; PATH=$W/shim:$PATH
  < "$L/programs" xargs -P "$J" -I{} bash -c 'one {}' > "$L/packages"
  bad=""; for f in $(grep -v '^ok' "$L/packages" | sort | sed 's/:[A-Z]*$//'); do r=$(one "$f"); [ "$r" = ok ] || bad="$bad $r"; done
  say "$(wc -l < "$L/programs") package programs, $(grep -c '^ok' "$L/packages") ok at once; not passing:${bad:- none}"
  [ "$k" = 1 ] || { [ -z "$bad" ]; exit; }
  bash tools/refusals.sh > "$L/refusals" 2>&1; rc=$?; say "$(tail -1 "$L/refusals")"; [ -z "$bad" ] && [ $rc = 0 ];;
fluxpinel)
  cd src || exit 1; { make -C fluxpinel libs && make -j"$J" -C fluxpinel all; } > "$L/flux.build" 2>&1 || { say "FLUXPINEL BUILD FAILED"; tail -20 "$L/flux.build"; exit 1; }
  cd fluxpinel && ruby test/run.rb build/fluxpinel test/m2 test/m3 > "$L/flux" 2>&1 < /dev/null; rc=$?; say "fluxpinel: $(tail -1 "$L/flux")"; grep '^NG' "$L/flux"; exit $rc;;
table-*)
  IFS=- read -r _ k n <<< "$1"; cd src || exit 1; ls test/*.rb packages/*/test/*.rb benchmark/*.rb | awk -v k="$k" -v n="$n" 'NR % n == k % n' > "$L/programs"
  METHOD_TABLE_CHECK_JOBS=$J tools/method_table_check.sh -q --list "$L/programs" > "$L/table" 2>&1; rc=$?
  grep -a 'method-table-check:' "$L/table" | tail -20; say "$(tail -1 "$L/table")"; exit $rc;;
plan)
  # the call decisions inference and codegen must agree on, over the corpus (the project's gate runs it before a merge)
  cd src || exit 1; PLAN_CHECK_JOBS=$J timeout 80m make CC=clang plan-check-test > "$L/plan" 2>&1 < /dev/null; rc=$?
  say "plan-check exit $rc: $(tail -1 "$L/plan" | cut -c1-300)"; [ $rc = 0 ] || grep -aE '^[^ ]+\.rb: plan-check' "$L/plan" | head -40 | cut -c1-300 | tee -a "$GITHUB_STEP_SUMMARY"; exit $rc;;
*) echo "unknown step: $1"; exit 2;;
esac
