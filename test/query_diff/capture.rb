# Records every request goo sends to the triple store, so two goo versions can be compared
# by the exact SPARQL (and bulk-load requests) they produce for the same test run.
#
# Load it into any test process with RUBYOPT; it needs no change to goo or to the suite:
#
#   QDIFF_OUT=/tmp/run_a RUBYOPT="-r$PWD/test/query_diff/capture.rb" bundle exec rake test
#
# `bundle exec` puts -rbundler/setup ahead of this file, so the gems below resolve from the
# bundle under test. Each process appends JSON lines to QDIFF_OUT/<pid>.jsonl.

module QueryDiff
  OUT_DIR = ENV['QDIFF_OUT']

  @mutex = Mutex.new
  @seq = 0
  @pid = nil
  @io = nil

  class << self
    attr_accessor :current_class, :current_test

    def enabled?
      !OUT_DIR.nil? && !OUT_DIR.empty?
    end

    def record(entry)
      return unless enabled?

      @mutex.synchronize do
        reopen_after_fork
        @seq += 1
        test = "#{current_class || '(no class)'}##{current_test || '(class level)'}"
        @io.puts(JSON.generate(entry.merge(test: test, seq: @seq,
                                           thread: Thread.current == Thread.main ? 'main' : 'other')))
      end
    rescue StandardError => e
      warn "[query_diff] could not record: #{e.class}: #{e.message}"
    end

    # A forked child inherits the parent's handle; give it a file of its own.
    def reopen_after_fork
      return if @pid == Process.pid

      @pid = Process.pid
      @seq = 0
      Dir.mkdir(OUT_DIR) unless Dir.exist?(OUT_DIR)
      @io = File.open(File.join(OUT_DIR, "#{@pid}.jsonl"), 'a')
      @io.sync = true
      # The goo actually loaded, so the report can show which checkout each run used.
      goo = $LOADED_FEATURES.find { |f| f.end_with?('/lib/goo.rb') }
      @io.puts(JSON.generate(kind: 'meta', goo: goo && File.dirname(goo, 2)))
    end

    # Bulk-load bodies are kept as text so compare.rb can mask random values in them;
    # very large bodies and IO objects (multipart uploads) are reduced to a digest or path.
    TEXT_LIMIT = 4 * 1024 * 1024

    def payload_text(value)
      return "file:#{value.path}" if value.respond_to?(:path) && !value.is_a?(String)
      str = value.to_s
      # JSON can't carry bytes that aren't UTF-8 (gzipped or binary bodies): keep a digest.
      text = str.dup.force_encoding(Encoding::UTF_8)
      text.valid_encoding? && text.bytesize <= TEXT_LIMIT ? text : digest(str)
    end

    # Credentials never reach the capture files or the diff reports.
    def safe_headers(headers)
      headers.to_h.to_h { |k, v| [k.to_s, k.to_s.casecmp?('authorization') ? '<redacted>' : v.to_s] }
    end

    def digest(value)
      str = value.to_s
      "sha256:#{Digest::SHA256.hexdigest(str)[0, 16]} (#{str.bytesize} bytes)"
    end
  end

  # Every query and update goes through SPARQL::Client#request (query -> response -> request).
  module SparqlRequest
    def request(query, headers = {}, &block)
      QueryDiff.record(kind: 'sparql', op: (@op || :query).to_s,
                       path: URI(url.to_s).path, text: query.to_s.dup.force_encoding(Encoding::UTF_8).scrub)
      super
    end
  end

  # Bulk loads go through RestClient (Goo::SPARQL::Client#execute_append_request).
  module RestExecute
    def execute(args, &block)
      payload = args[:payload]
      payload = if payload.is_a?(Hash)
                  payload.to_h { |k, v| [k.to_s, QueryDiff.payload_text(v)] }
                elsif payload
                  QueryDiff.payload_text(payload)
                end
      QueryDiff.record(kind: 'rest', method: args[:method].to_s, url: args[:url].to_s,
                       headers: QueryDiff.safe_headers(args[:headers]), payload: payload)
      super
    end
  end

  # Minitest's own lifecycle hooks, so the hook composes with minitest-hooks and with the
  # suites' own run/run_suite patches instead of wrapping Test#run.
  module TestLifecycle
    def before_setup
      QueryDiff.current_class = self.class.name
      QueryDiff.current_test = name
      super
    end

    def after_teardown
      super
    ensure
      QueryDiff.current_test = nil
    end
  end

  # Suite-level work (before_all / before_suite) is labelled with its class.
  module SuiteRun
    def run_suite(*args)
      QueryDiff.current_class = name
      QueryDiff.current_test = nil
      super
    end
  end
end

# RUBYOPT also reaches the `bundle` executable itself, before the bundle is set up; requiring
# gems there would activate versions the Gemfile doesn't pin. Hook only after bundler/setup.
bundled = $LOADED_FEATURES.any? { |f| f.end_with?('/bundler/setup.rb') }

if QueryDiff.enabled? && bundled
  require 'json'
  require 'digest'
  require 'uri'
  require 'sparql/client'
  SPARQL::Client.prepend(QueryDiff::SparqlRequest)

  begin
    require 'rest-client'
    RestClient::Request.singleton_class.prepend(QueryDiff::RestExecute)
  rescue LoadError
    nil
  end

  begin
    require 'minitest'
    require 'minitest/test'
    Minitest::Test.prepend(QueryDiff::TestLifecycle)
    Minitest::Runnable.singleton_class.prepend(QueryDiff::SuiteRun) if Minitest::Runnable.respond_to?(:run_suite)
  rescue LoadError
    nil
  end
end
