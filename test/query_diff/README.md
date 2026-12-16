# Query diff

This tool checks whether a goo change alters what goo sends to the triple store. It runs the same test suite on two goo versions, records every SPARQL query, update and bulk load, and compares the recordings test by test.

If the requests are byte-identical, the store does identical work, so its performance can't change. Any difference that does show up is listed for someone to explain.

## Files

These files are tooling, not tests. `rake test` only loads `test/test*.rb`, so it never runs them. Run them from the checkout that has them; the base checkout doesn't need its own copy.

- `capture.rb` hooks `SPARQL::Client#request` and `RestClient::Request.execute`, plus minitest's lifecycle hooks so each request is tagged with its test. It is loaded with `RUBYOPT`, so neither goo nor the suite under test needs any change.
- `run_suite.sh` runs a repo's suite in a testkit test container, the same way `rake test:docker:<backend>:container` does. The image is built from the checkout, and the triple store, Redis and Solr run beside it with no published host ports. Each run gets its own compose project, so several runs can go at once without touching each other or anyone else's stack, and everything the run created is removed at the end. It saves the capture, the log, the commits and the exit status, and exits with the suite's status.
  - `QDIFF_BACKEND_NAME` sets the backend name goo is configured with. The testkit's default for `ag` is `allegrograph`; use `AG` to take the code paths production configs take.
  - `QDIFF_GOO` runs a downstream suite against a goo checkout. It is mounted into the container and used through bundler's `local.goo` override, so the checkout's own `.bundle/config` doesn't matter.
- `compare.rb` masks values that change from run to run (store host (local or testkit service) and port, UUIDs, timestamps, temp paths, blank-node labels, object addresses, bcrypt hashes, random fixture-name suffixes). It refuses a run whose suite failed or didn't finish, because the requests of the tests that never ran are missing. `--force` compares such runs anyway and marks the summary. It then sorts each test into one category:
  - `identical`
  - `franz_prefixes_only`: only the AllegroGraph prefix lines differ
  - `order_only`
  - `different`: a unified diff is written for each such test

## Running it

```bash
# 1. Two goo checkouts: the base and the change.
git worktree add --detach /tmp/goo_base origin/development

# 2. Use the same test files on both sides. With a fixed seed, minitest shuffles the test
#    classes in load order, so one extra test file reorders every class, and tests then
#    meet different leftover store data.
export TEST="test/{test_basic_persistence,test_where,...}.rb"   # files both checkouts have

# 3. Capture. Run the base twice to measure noise. The runs can go in parallel.
export QDIFF_BACKEND_NAME=AG   # the name production configs use
test/query_diff/run_suite.sh /tmp/goo_base ag /tmp/qd/base1
test/query_diff/run_suite.sh /tmp/goo_base ag /tmp/qd/base2
test/query_diff/run_suite.sh "$PWD"        ag /tmp/qd/change

# 4. Compare. The noise run should show only order_only entries for multi-threaded tests.
ruby test/query_diff/compare.rb /tmp/qd/base1 /tmp/qd/base2  /tmp/qd/report_noise
ruby test/query_diff/compare.rb /tmp/qd/base1 /tmp/qd/change /tmp/qd/report
```

To check a downstream suite, such as ontologies_linked_data, run its checkout once per goo checkout:

```bash
QDIFF_GOO=/tmp/goo_base test/query_diff/run_suite.sh /path/to/ontologies_linked_data ag /tmp/qd/ld_base
QDIFF_GOO="$PWD"        test/query_diff/run_suite.sh /path/to/ontologies_linked_data ag /tmp/qd/ld_change
```

The summary names the goo each run actually loaded. The image is built from the downstream checkout's `Gemfile.lock`, so a goo change that adds or upgrades a dependency needs that lock updated first.

## Limits

- This only covers the requests the suites make. It says nothing about query shapes that no test exercises.
- Identical requests prove the store does the same work. Ruby-side overhead in goo still has to be measured separately.
- A `[query_diff] could not record` line in `test.log` means a request is missing from the capture. `compare.rb` refuses such runs too.
- Bulk-load bodies are kept as text up to 4 MB, so the masks apply to them too. Larger bodies are kept as a digest. Authorization headers are recorded as `<redacted>`.
