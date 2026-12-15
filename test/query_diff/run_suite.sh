#!/usr/bin/env bash
# Runs one repo's test suite against one testkit backend and captures every store request.
#
#   test/query_diff/run_suite.sh REPO_DIR BACKEND_KEY BACKEND_NAME OUT_DIR [SEED]
#
#   REPO_DIR      checkout whose suite to run (goo, or a consumer such as ontologies_linked_data)
#   BACKEND_KEY   testkit backend: ag, vo, gd or fs
#   BACKEND_NAME  the name goo is configured with, e.g. AG (what production configs say),
#                 allegrograph, virtuoso, graphdb, 4store
#   OUT_DIR       where the capture files go (must not exist yet)
#   SEED          minitest seed, default 4242; use the same seed for both runs
#
# The testkit's own test:docker:<key> task overwrites GOO_BACKEND_NAME, so this script brings
# the stack up itself and runs `rake test` with its own environment. Test failures don't stop
# the capture; the exit status and log are saved next to it.
set -uo pipefail

repo=$1 key=$2 name=$3 out=$4 seed=${5:-4242}
capture="$(cd "$(dirname "$0")" && pwd)/capture.rb"
[ -e "$out" ] && { echo "$out already exists" >&2; exit 2; }
mkdir -p "$out"
out=$(cd "$out" && pwd) # the script cds into REPO_DIR below

case $key in
  ag) port=10035 q=/repositories/ontoportal_test d=/repositories/ontoportal_test/statements u=$d ;;
  vo) port=8890  q=/sparql d=/sparql u=/sparql ;;
  gd) port=7200  q=/repositories/ontoportal_test d=/repositories/ontoportal_test/statements u=$d ;;
  fs) port=9000  q=/sparql/ d=/data/ u=/update/ ;;
  *) echo "unknown backend key $key" >&2; exit 2 ;;
esac

cd "$repo" || exit 2
{
  echo "repo=$repo"
  echo "commit=$(git rev-parse HEAD)"
  echo "goo=$(bundle exec ruby -e 'puts Gem.loaded_specs["goo"]&.full_gem_path || Dir.pwd' 2>/dev/null)"
  echo "backend_key=$key backend_name=$name seed=$seed"
  echo "started=$(date -u +%FT%TZ)"
} > "$out/run_info.txt"

bundle exec rake "test:docker:down[$key]" > /dev/null 2>&1

# Testkit stacks publish fixed host ports, so a second suite (another checkout, another
# backend) would share this run's Redis, Solr or store and corrupt both runs.
busy=$(lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null | awk '{print $9}' |
       grep -E ':(6379|8983|9000|10035|8890|7200)$' | sort -u)
[ -n "$busy" ] && { echo "test ports already in use: $busy" >&2; exit 4; }

bundle exec rake "test:docker:up[$key]" > "$out/stack_up.log" 2>&1 || { echo "stack failed to start" >&2; exit 3; }

# Record what else is running during the suite, so an overlapping stack shows up afterwards.
( while :; do echo "$(date -u +%T) $(docker ps --format '{{.Names}}' | sort | tr '\n' ' ')"; sleep 15; done ) \
  > "$out/containers.log" 2>&1 &
sampler=$!
trap 'kill "$sampler" 2>/dev/null' EXIT

env GOO_BACKEND_NAME="$name" GOO_HOST=localhost GOO_PORT="$port" \
    GOO_PATH_QUERY="$q" GOO_PATH_DATA="$d" GOO_PATH_UPDATE="$u" \
    QDIFF_OUT="$out" RUBYOPT="-r$capture" \
    bundle exec rake test TESTOPTS="--seed=$seed --verbose" > "$out/test.log" 2>&1
status=$?
kill "$sampler" 2>/dev/null
echo "test_exit=$status finished=$(date -u +%FT%TZ)" >> "$out/run_info.txt"
echo "container sets seen: $(awk '{$1=""; print}' "$out/containers.log" | sort -u | wc -l | tr -d ' ')" >> "$out/run_info.txt"

bundle exec rake "test:docker:down[$key]" > /dev/null 2>&1
grep -E '^[0-9]+ (runs|tests),' "$out/test.log" | tail -1
exit 0
