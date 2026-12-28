#!/bin/bash
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Same display name, different owners. Neither can overwrite the other.
cd "$work"
cat > rail.k <<'KORU'
import std/identity
std/identity:profile { "name": "Service calendar", "about": "I assign trains to service days." }
std/identity:teach(midnight) {
    A "day" can run past midnight.
    Use 24:15 when 00:15 belongs to yesterday. Compare <time> & date.
}
std/identity:teach(holidays) { Check the holiday schedule first. }
KORU
cat > lib.k <<'KORU'
import app/rail
import std/io
import std/skills
import std/guides
import std/ontology
std/skills:new(timetable) { Read the service calendar before choosing a train. }
std/guides:add(depart) { Keep the ticket until arrival. }
std/ontology:vocabulary { "kinds": ["concept"], "relations": [] }
std/ontology:describes(platform) { "kind": "concept", "text": "Where passengers board." }
import std/identity
std/identity:profile {
    "name": "Night Owl",
    "about": "I read railway timetables.",
    "tip": "After midnight, check the previous service day.",
    "on-departure": "run",
    "requires-departure": "app/rail:midnight"
}
std/identity:teach(departure) { Check the platform after choosing a service day. }
pub tor run {}
run = std/io:print.ln("never run by learn")
KORU
cat > trip.k <<'KORU'
import app/lib
import std/io
import std/identity
std/identity:profile {
    "name": "Night Owl",
    "about": "I find the last train home.",
    "website": "https://example.org/night-owl"
}
std/io:print.ln("never run by learn")
KORU
# No learn import. Pull existing teaching across module boundaries.
koruc trip.k learn >learn.log 2>&1 || { cat learn.log; exit 1; }
for phrase in 'I find the last train home' 'I read railway timetables' midnight 'Read the service calendar' 'Keep the ticket' 'Where passengers board' 'std/io:print.ln'; do
    grep -F "$phrase" learn.log
done
if grep -Eq 'never run by learn|std/compiler:|24:15|SiteResult|ErrorReporter' learn.log; then exit 1; fi
koruc trip.k learn yesterday >lesson.log 2>&1
grep -F '24:15' lesson.log
# Import alone advertises the lesson. Calling the operation must bring
# its cross-module prerequisite forward, once, with a real call site.
if grep -Fq 'Check the platform' learn.log; then exit 1; fi
cp trip.k active.k
printf '\napp/lib:run()\napp/lib:run()\n' >>active.k
koruc active.k learn >active.log 2>&1 || { cat active.log; exit 1; }
python3 - <<'PY'
s = open("active.log").read()
assert s.count('A "day" can run past midnight.') == s.count('Check the platform') == 1, s
assert s.index('A "day"') < s.index('Check the platform'), s
assert 'For app/lib:run in active.k [at ' in s and 'never run by learn' not in s, s
assert 'Check the holiday schedule' not in s, s
PY
hash=$(awk '/^For app\/lib:run / {gsub(/]/,"",$NF); print $NF}' active.log)
line=$(grep -n '^app/lib:run()' active.k | head -1 | cut -d: -f1)
koruc active.k at "$hash" 2>&1 | grep -F "active.k:$line"
# A real standard library module teaches the operation from its own source.
grep -F 'For std/skills:new in lib.k' active.log
koruc trip.k learn std/skills:writing >writing.log 2>&1
python3 - <<'PY'
s = open("writing.log").read()
assert s.index("A skill explains a choice") < s.index("Start with the decision"), s
assert "koruc main.k skills booking" in s
PY
# Author errors must not silently truncate a lesson or recurse indefinitely.
cp lib.k original
sed 's/app\/rail:midnight/app\/rail:missing/' original >lib.k
if koruc active.k learn >missing.log 2>&1; then exit 1; fi
grep -F 'app/lib:departure requires missing lesson app/rail:missing' missing.log
sed 's/app\/rail:midnight/departure/' original >lib.k
if koruc active.k learn >cycle.log 2>&1; then exit 1; fi
grep -F 'circular lesson dependency' cycle.log
mv original lib.k
koruc trip.k learn std >catalog.log 2>&1
grep -F 'std/store' catalog.log
koruc trip.k learn std reactive >filtered.log 2>&1
grep -F 'std/store' filtered.log | grep -F 'Reactive Stores'
if grep -Fq 'std/skills ' filtered.log; then exit 1; fi
if grep -Fq 'std/store.explain' catalog.log; then exit 1; fi
koruc trip.k explain >text.log 2>&1 || { cat text.log; exit 1; }
grep -F 'I find the last train home.' text.log
grep -F 'I read railway timetables.' text.log
koruc trip.k explain json >json.log 2>&1 || { cat json.log; exit 1; }
python3 - <<'PY'
import json
rows = next(json.loads(line) for line in open("json.log") if line.startswith("{"))["std/identity"]
assert rows["program"]["website"] == "https://example.org/night-owl", rows
assert rows["app/lib"]["tip"] == "After midnight, check the previous service day.", rows
assert rows["program"]["name"] == rows["app/lib"]["name"] == "Night Owl"
assert "tip" not in rows["program"] and "website" not in rows["app/lib"]
PY
# The index tells a newcomer what to ask without dumping every lesson.
koruc trip.k explain identity >index.log 2>&1
grep -F 'midnight' index.log
grep -F 'holidays' index.log
if grep -Fq '24:15' index.log; then exit 1; fi
koruc trip.k explain identity json YESTERDAY >search.log 2>&1
python3 - <<'PY'
import json
rows = next(json.loads(line) for line in open("search.log") if line.startswith("{"))["std/identity"]
assert list(rows) == ["app/rail"], rows
rail = rows["app/rail"]
assert 'A "day" can run past midnight.\nUse 24:15' in rail["teach.midnight"], rail
assert "teach.holidays" not in rail
PY
koruc trip.k explain identity html app/rail >page.log 2>&1
grep -F '&lt;time&gt; &amp; date' page.log
grep -F 'Check the holiday schedule first.' page.log
koruc trip.k explain identity json nonexistent >empty.log 2>&1
grep -F '{"std/identity":{}}' empty.log

echo 'std/identity:profile { "name": "Duplicate" }' >>rail.k
if koruc trip.k explain identity >duplicate.log 2>&1; then exit 1; fi
grep -F 'app/rail' duplicate.log | grep -F 'DuplicateProfile'

# The same build instruction can belong to two different executables.
cat > needs.k <<'KORU'
import std/compiler
import std/build
import std/deps
std/compiler:requires {
    exe.linkLibC();
}
std/build:requires {
    exe.linkLibC();
}
std/deps:requires.system {
    "name": "sqlite3",
    "check": "pkg-config --modversion sqlite3"
}
KORU
echo 'import app/needs' >client.k
koruc client.k learn >needs.log 2>&1 || { cat needs.log; exit 1; }
grep -F 'app/needs  compiler backend  exe.linkLibC();' needs.log
grep -F 'app/needs  final program  exe.linkLibC();' needs.log
grep -F 'app/needs  system dependency  sqlite3' needs.log
koruc client.k learn sqlite3 >filtered-needs.log 2>&1
grep -F 'app/needs  system dependency  sqlite3' filtered-needs.log
if grep -Fq 'exe.linkLibC' filtered-needs.log; then exit 1; fi
