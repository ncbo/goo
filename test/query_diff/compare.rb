#!/usr/bin/env ruby
# Compares two capture runs (see capture.rb) test by test and reports every difference.
#
#   ruby test/query_diff/compare.rb RUN_A_DIR RUN_B_DIR [REPORT_DIR]
#
# Run-specific values (store host and port, UUIDs, timestamps, temp paths) are masked first.
# Run the same goo version twice and compare those runs to see what noise is left.
#
# Each test whose requests differ falls into the first category that explains it:
#   franz_prefixes_only  equal once the AllegroGraph franzOption PREFIX lines are dropped
#   order_only           the same requests, in a different order
#   different            anything else; REPORT_DIR/diffs/<test>.diff holds a unified diff
require 'json'
require 'fileutils'
require 'tmpdir'
require 'digest'

MASKS = [
  [%r{https?://(localhost|127\.0\.0\.1|\[::1\]):\d+}, '<STORE>'],
  [/\b\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\b/, '<UUID>'],
  [/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})?/, '<DATETIME>'],
  [%r{/(private/)?(var/folders|tmp)/[^\s"'<>]+}, '<TMPPATH>'],
  [/_:g\d+/, '_:g<N>'],                 # generated blank-node variables in query patterns
  [/\b0x\h{8,16}\b/, '0x<ADDR>'],       # Ruby object addresses in #inspect strings
  [%r{\$2[aby]\$\d\d\$[./A-Za-z0-9]{53}}, '<BCRYPT>'], # salted password hashes
  [/_\h{8}_(\d+)\b/, '_<HEX>_\1']                      # SecureRandom.hex(4) name suffixes in fixtures
].freeze

FRANZ = /PREFIX\s+franzOption_\w+:\s*<franz:yes>\s*/

def mask(str)
  MASKS.reduce(str.to_s) { |s, (re, sub)| s.gsub(re, sub) }
end

def render(rec)
  case rec['kind']
  when 'sparql'
    "#{rec['op'].upcase} #{mask(rec['path'])}\n#{mask(rec['text']).rstrip}"
  when 'rest'
    payload = rec['payload']
    body = if payload.is_a?(Hash)
             payload.sort.map { |k, v| "#{k}=#{mask(v)}" }.join("\n")
           else
             mask(payload) # raw text, so a changed triple shows as one changed line
           end
    "REST #{rec['method'].upcase} #{mask(rec['url'])}\nheaders=#{rec['headers'].to_h.sort.to_h}\npayload:\n#{body.rstrip}"
  else
    rec.inspect
  end
end

def load_run(dir)
  by_test = Hash.new { |h, k| h[k] = [] }
  Dir[File.join(dir, '*.jsonl')].sort.each do |file|
    File.foreach(file) do |line|
      rec = JSON.parse(line)
      by_test[rec['test']] << [File.basename(file), rec['seq'], render(rec)]
    end
  end
  # Pid files in numeric order (forked children after their parent), then each file's sequence.
  by_test.transform_values { |rows| rows.sort_by { |f, seq, _| [f.to_i, seq] }.map(&:last) }
end

def unified_diff(a, b)
  Dir.mktmpdir do |tmp|
    fa = File.join(tmp, 'a')
    fb = File.join(tmp, 'b')
    File.write(fa, a.join("\n----\n") + "\n")
    File.write(fb, b.join("\n----\n") + "\n")
    IO.popen(['/usr/bin/diff', '-u', '--label', 'run_a', '--label', 'run_b', fa, fb], &:read)
  end
end

dir_a, dir_b, report_dir = ARGV
abort 'usage: compare.rb RUN_A_DIR RUN_B_DIR [REPORT_DIR]' unless dir_a && dir_b
report_dir ||= File.join(Dir.pwd, 'query_diff_report')
FileUtils.mkdir_p(File.join(report_dir, 'diffs'))

run_a = load_run(dir_a)
run_b = load_run(dir_b)
cats = Hash.new { |h, k| h[k] = [] }

(run_a.keys | run_b.keys).sort.each do |test|
  a = run_a[test]
  b = run_b[test]
  if a.nil? then cats[:only_in_b] << test; next end
  if b.nil? then cats[:only_in_a] << test; next end

  if a == b
    cats[:identical] << test
  elsif a.map { |q| q.gsub(FRANZ, '') } == b.map { |q| q.gsub(FRANZ, '') }
    cats[:franz_prefixes_only] << test
  elsif a.sort == b.sort
    cats[:order_only] << test
  else
    cats[:different] << test
    File.write(File.join(report_dir, 'diffs', "#{test.gsub(/[^\w.-]+/, '_')[0, 120]}_#{Digest::SHA256.hexdigest(test)[0, 8]}.diff"), unified_diff(a, b))
  end
end

count = ->(run, tests) { tests.sum { |t| run[t]&.size.to_i } }
lines = []
lines << "# Query diff: #{dir_a} vs #{dir_b}"
lines << ''
lines << "Requests captured: run_a #{run_a.values.sum(&:size)}, run_b #{run_b.values.sum(&:size)}, " \
         "across #{(run_a.keys | run_b.keys).size} tests."
lines << ''
lines << '| Category | Tests | Requests (a / b) |'
lines << '|---|---|---|'
%i[identical franz_prefixes_only order_only different only_in_a only_in_b].each do |cat|
  tests = cats[cat]
  lines << "| #{cat} | #{tests.size} | #{count.(run_a, tests)} / #{count.(run_b, tests)} |"
end
%i[different order_only franz_prefixes_only only_in_a only_in_b].each do |cat|
  next if cats[cat].empty?

  lines << ''
  lines << "## #{cat}"
  cats[cat].each { |t| lines << "- `#{t}`" }
end
File.write(File.join(report_dir, 'summary.md'), lines.join("\n") + "\n")
puts lines.join("\n")
