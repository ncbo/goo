# Query diff

This tool checks whether a goo change alters what goo sends to the triple store. It runs the same test suite on two goo versions, records every SPARQL query, update and bulk load, and compares the recordings test by test.

If the requests are byte-identical, the store does identical work, so its performance can't change. Any difference that does show up is listed for someone to explain.

## Files

These files are tooling, not tests. `rake test` only loads `test/test*.rb`, so it never runs them. Run them from the checkout that has them; the base checkout doesn't need its own copy.

- `capture.rb` hooks `SPARQL::Client#request` and `RestClient::Request.execute`, plus minitest's lifecycle hooks so each request is tagged with its test. It is loaded with `RUBYOPT`, so neither goo nor the suite under test needs any change.
- `run_suite.sh` brings up one testkit backend, runs `rake test` with a backend name you choose (for example `AG`, the name production configs use), and saves the capture, the log and the commit.
- `compare.rb` masks values that change from run to run (store host and port, UUIDs, timestamps, temp paths, blank-node labels, object addresses, bcrypt hashes, random fixture-name suffixes). It then sorts each test into one category:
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

# 3. Capture. Run the base twice to measure noise.
test/query_diff/run_suite.sh /tmp/goo_base ag AG /tmp/qd/base1
test/query_diff/run_suite.sh /tmp/goo_base ag AG /tmp/qd/base2
test/query_diff/run_suite.sh "$PWD"        ag AG /tmp/qd/change

# 4. Compare. The noise run should show only order_only entries for multi-threaded tests.
ruby test/query_diff/compare.rb /tmp/qd/base1 /tmp/qd/base2  /tmp/qd/report_noise
ruby test/query_diff/compare.rb /tmp/qd/base1 /tmp/qd/change /tmp/qd/report
```

To check a downstream suite, such as ontologies_linked_data, point its bundle at each goo checkout in turn and run it:

```bash
bundle config set --local local.goo /path/to/goo
bundle config set --local disable_local_branch_check true
```

Then pass that repo to `run_suite.sh`.

## Limits

- This only covers the requests the suites make. It says nothing about query shapes that no test exercises.
- Identical requests prove the store does the same work. Ruby-side overhead in goo still has to be measured separately.
- Only one stack can run at a time, because the testkit binds fixed host ports. `run_suite.sh` refuses to start while any of those ports is in use. It also writes `containers.log`, a snapshot of the running containers every 15 seconds. If another suite shares the run's Redis, Solr or store, tests fail in ways that have nothing to do with goo, so check that log before trusting a failed run.
- A `[query_diff] could not record` line in `test.log` means a request is missing from the capture. A run with that line can't be trusted.
- Bulk-load bodies are kept as text up to 4 MB, so the masks apply to them too. Larger bodies are kept as a digest. Authorization headers are recorded as `<redacted>`.
