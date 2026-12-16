#!/usr/bin/env bash
# Runs one repo's test suite in a testkit test container and captures every store request.
#
#   test/query_diff/run_suite.sh REPO_DIR BACKEND_KEY OUT_DIR [SEED]
#
#   REPO_DIR      checkout whose suite to run (goo, or a consumer such as ontologies_linked_data)
#   BACKEND_KEY   testkit backend: ag, vo, gd or fs
#   OUT_DIR       where the capture files go (must not exist yet)
#   SEED          minitest seed, default 4242; use the same seed for both runs
#
# Environment:
#   QDIFF_GOO           goo checkout to run a downstream suite against (default: the goo in
#                       REPO_DIR's Gemfile.lock). Mounted into the container at the same path.
#   QDIFF_BACKEND_NAME  backend name goo is configured with, e.g. AG as in production configs
#                       (default: the testkit's, which is allegrograph for ag)
#   TEST                test files to run; use the same list for both runs
#
# The suite runs the way the testkit's test:docker:<key>:container task runs it: the image is
# built from REPO_DIR, and the backend, Redis and Solr run beside it with no published ports.
# The compose project is unique to this run, so runs never share or stop each other's
# services, and the whole project is removed when the run ends. The script exits with the
# suite's status; compare.rb refuses captures from runs that did not pass.
set -uo pipefail

die() { echo "$*" >&2; exit 2; }
[ $# -ge 3 ] || { sed -n '4,9p' "$0" >&2; exit 2; }
repo=$(cd "$1" && pwd) || exit 2
key=$2 out=$3 seed=${4:-4242}
case $key in ag | vo | gd | fs) ;; *) die "unknown backend key $key" ;; esac
tool="$(cd "$(dirname "$0")" && pwd)"
[ -e "$out" ] && die "$out already exists"
mkdir -p "$out" && out=$(cd "$out" && pwd)

cd "$repo" || exit 2
testkit=$(bundle exec ruby -e 'print Gem.loaded_specs["ontoportal_testkit"]&.full_gem_path' 2>/dev/null)
[ -n "$testkit" ] || die "$repo does not use ontoportal_testkit (run bundle install there first)"
# component_name is the repo's own name (a checkout folder can be called anything), so
# `docker ps` shows which suite each project belongs to.
read -r component app deps < <(ruby -ryaml -e '
  c = YAML.load_file(".ontoportal-testkit.yml") || {}
  d = c["dependency_services"].is_a?(Array) ? c["dependency_services"] : []
  name = c["component_name"].to_s.strip
  name = File.basename(Dir.pwd) if name.empty?
  puts [name, c["app_service"] || "test-container", *d].join(" ")')

project="qdiff-$(echo "$component" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9\n' '-')-$key-$$"
compose_dir=$testkit/docker/compose
files=(-f "$compose_dir/base.yml" -f "$compose_dir/backends/$key.yml")
profiles=(--profile "$key")
for s in $deps; do
  files+=(-f "$compose_dir/services/$s.yml")
  profiles+=(--profile "$s")
done
files+=(-f "$compose_dir/runtime/no-ports.yml")
for s in $deps; do
  [ -f "$compose_dir/runtime/no-ports-$s.yml" ] && files+=(-f "$compose_dir/runtime/no-ports-$s.yml")
done
compose() { OPTK_TESTKIT_ROOT=$testkit docker compose --project-directory "$repo" -p "$project" "${files[@]}" "$@"; }

run=(-v "$tool:/qdiff/tool:ro" -v "$out:/qdiff/out"
     -e RUBYOPT=-r/qdiff/tool/capture.rb -e QDIFF_OUT=/qdiff/out
     -e "TESTOPTS=--seed=$seed --verbose")
[ -n "${TEST:-}" ] && run+=(-e "TEST=$TEST")
[ -n "${QDIFF_BACKEND_NAME:-}" ] && run+=(-e "GOO_BACKEND_NAME=$QDIFF_BACKEND_NAME")
goo_info="from $repo"
if [ -n "${QDIFF_GOO:-}" ]; then
  goo=$(cd "$QDIFF_GOO" && pwd) || exit 2
  # Same path inside the container, so a worktree's .git link still resolves.
  common=$(git -C "$goo" rev-parse --path-format=absolute --git-common-dir)
  run+=(-v "$goo:$goo:ro" -e "BUNDLE_LOCAL__GOO=$goo" -e BUNDLE_DISABLE_LOCAL_BRANCH_CHECK=true
        -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e "GIT_CONFIG_VALUE_0=*")
  case $common in "$goo"/*) ;; *) run+=(-v "$common:$common:ro") ;; esac
  goo_info="$goo at $(git -C "$goo" rev-parse HEAD)"
fi

{
  echo "repo=$repo"
  echo "commit=$(git rev-parse HEAD)$(git diff --quiet HEAD -- . || echo ' (uncommitted changes)')"
  echo "goo=$goo_info"
  echo "backend_key=$key backend_name=${QDIFF_BACKEND_NAME:-testkit default} seed=$seed test=${TEST:-all}"
  echo "compose_project=$project"
  echo "started=$(date -u +%FT%TZ)"
} > "$out/run_info.txt"

mkdir -p coverage # base.yml bind-mounts it; create it as the user, not as root

# Remove everything this run created: containers, network, volumes and the built image.
trap 'compose --profile "*" down -v --rmi local --remove-orphans > /dev/null 2>&1' EXIT

if compose "${profiles[@]}" up -d --wait --wait-timeout 600 > "$out/stack_up.log" 2>&1; then
  compose "${profiles[@]}" --profile container run --rm --build "${run[@]}" "$app" \
    bundle exec rake test > "$out/test.log" 2>&1
  status=$?
else
  echo "services failed to start, see $out/stack_up.log" >&2
  status=3
fi

echo "test_exit=$status finished=$(date -u +%FT%TZ)" >> "$out/run_info.txt"
grep -E '^[0-9]+ (runs|tests),' "$out/test.log" 2>/dev/null | tail -1
exit "$status"
