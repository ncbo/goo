require_relative 'test_case'
require 'tempfile'

# Bulk-load chunk size (Goo.load_chunk_lines). Offline: backends are registered with dummy URLs
# and the batch sender is stubbed, so no triple store is contacted.
class TestLoadChunkLines < Goo::TestCase
  def teardown
    # Back to the run's configured value (OP_LOAD_CHUNK_LINES), and :main back to the real
    # backend, so later test files are unaffected.
    s = Goo.settings
    Goo.load_chunk_lines = s.load_chunk_lines
    Goo.add_sparql_backend(:main,
                           backend_name: s.goo_backend_name,
                           query: "http://#{s.goo_host}:#{s.goo_port}#{s.goo_path_query}",
                           data: "http://#{s.goo_host}:#{s.goo_port}#{s.goo_path_data}",
                           update: "http://#{s.goo_host}:#{s.goo_port}#{s.goo_path_update}",
                           options: { rules: :NONE })
  end

  def use_backend(name)
    Goo.add_sparql_backend(:main,
                           backend_name: name,
                           query: "http://localhost:9000/sparql/",
                           data: "http://localhost:9000/data/",
                           update: "http://localhost:9000/update/",
                           options: { rules: :NONE })
  end

  def test_default_is_50k_on_virtuoso_and_500k_elsewhere
    Goo.load_chunk_lines = nil
    { "virtuoso" => 50_000, "Virtuoso" => 50_000, "allegrograph" => 500_000, "AG" => 500_000,
      "4store" => 500_000, "graphdb" => 500_000 }.each do |name, expected|
      use_backend(name)
      assert_equal expected, Goo.load_chunk_lines, "default for #{name}"
    end
  end

  def test_override_applies_to_every_backend_and_nil_restores_default
    Goo.load_chunk_lines = 100_000
    %w[virtuoso allegrograph].each do |name|
      use_backend(name)
      assert_equal 100_000, Goo.load_chunk_lines, "override on #{name}"
    end
    Goo.load_chunk_lines = nil
    assert_equal 500_000, Goo.load_chunk_lines
  end

  def test_rejects_values_that_are_not_positive_integers
    [0, -5, "100000", 1.5, true].each do |value|
      assert_raises(ArgumentError, "value #{value.inspect}") { Goo.load_chunk_lines = value }
    end
  end

  def test_env_value_must_be_a_positive_integer
    assert_nil Goo.load_chunk_lines_from_env(nil)
    assert_nil Goo.load_chunk_lines_from_env("  ")
    assert_equal 100_000, Goo.load_chunk_lines_from_env(" 100000 ")
    assert_equal 100_000, Goo.load_chunk_lines_from_env("100_000")
    ["50k", "abc", "1e5", "0x10", "0", "-5", "1.5"].each do |value|
      error = assert_raises(ArgumentError, value) { Goo.load_chunk_lines_from_env(value) }
      assert_includes error.message, "OP_LOAD_CHUNK_LINES"
    end
  end

  # The loader sends Goo.load_chunk_lines lines per request, on both the line path
  # (N-Triples) and the Turtle-aware path.
  def test_loader_uses_configured_chunk_size
    use_backend("allegrograph")
    Goo.load_chunk_lines = 2

    nt = Tempfile.new(%w[chunks .nt])
    5.times { |i| nt.puts "<http://example.org/s#{i}> <http://example.org/p> \"#{i}\" ." }
    nt.close
    assert_equal [2, 2, 1], chunk_sizes_for(nt.path, "application/n-triples")

    ttl = Tempfile.new(%w[chunks .ttl])
    ttl.puts "@prefix ex: <http://example.org/> ."
    ttl.puts "ex:s0 ex:p \"0\" ;"
    ttl.puts "  ex:q \"0\" ."
    ttl.puts "ex:s1 ex:p \"1\" ."
    ttl.puts "ex:s2 ex:p \"2\" ."
    ttl.puts "ex:s3 ex:p \"3\" ."
    ttl.close
    # Each chunk is the prefix line plus at least 2 lines, closed at a statement boundary;
    # the leftover statement goes out last.
    assert_equal [3, 3, 2], chunk_sizes_for(ttl.path, "text/turtle")
  ensure
    nt&.unlink
    ttl&.unlink
  end

  private

  def chunk_sizes_for(path, mime)
    client = Goo.sparql_data_client
    sizes = []
    client.define_singleton_method(:append_triples_batch) do |_graph, lines, _mime, _line = 0|
      sizes << lines.size
      nil
    end
    client.append_triples_no_bnodes(RDF::URI.new("http://example.org/g"), path, mime)
    sizes
  ensure
    client.singleton_class.send(:remove_method, :append_triples_batch)
  end
end
