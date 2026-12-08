require_relative 'test_case'
require 'tempfile'

# Bulk-load chunk size (Goo.load_chunk_lines) and the unknown-backend-name warning.
# Offline: backends are registered with dummy URLs and the batch sender is stubbed, so no
# triple store is contacted.
class TestLoadChunkLines < Goo::TestCase
  def teardown
    # Back to the run's configured value (GOO_LOAD_CHUNK_LINES), not just the default.
    Goo.load_chunk_lines = Goo.settings.load_chunk_lines
    # Restore :main to the real configured backend so later test files are unaffected.
    s = Goo.settings
    capture_io do
      Goo.add_sparql_backend(:main,
                             backend_name: s.goo_backend_name,
                             query: "http://#{s.goo_host}:#{s.goo_port}#{s.goo_path_query}",
                             data: "http://#{s.goo_host}:#{s.goo_port}#{s.goo_path_data}",
                             update: "http://#{s.goo_host}:#{s.goo_port}#{s.goo_path_update}",
                             options: { rules: :NONE })
    end
  end

  def use_backend(name)
    Goo.add_sparql_backend(:main,
                           backend_name: name,
                           query: "http://localhost:9000/sparql/",
                           data: "http://localhost:9000/data/",
                           update: "http://localhost:9000/update/",
                           options: { rules: :NONE })
  end

  def test_default_depends_on_backend
    { "virtuoso" => 50_000, "Virtuoso" => 50_000, "allegrograph" => 500_000,
      "AllegroGraph" => 500_000, "4store" => 500_000, "graphdb" => 500_000 }.each do |name, expected|
      use_backend(name)
      assert_equal expected, Goo.load_chunk_lines, "default for #{name}"
    end
  end

  def test_unknown_backend_name_gets_generic_default
    capture_io { use_backend("AG") }
    assert_equal Goo::FALLBACK_LOAD_CHUNK_LINES, Goo.load_chunk_lines
  end

  def test_override_applies_to_every_backend_and_nil_restores_default
    Goo.load_chunk_lines = 100_000
    %w[virtuoso allegrograph 4store graphdb].each do |name|
      use_backend(name)
      assert_equal 100_000, Goo.load_chunk_lines, "override on #{name}"
    end
    use_backend("virtuoso")
    Goo.load_chunk_lines = nil
    assert_equal 50_000, Goo.load_chunk_lines
  end

  def test_override_accepts_numeric_strings
    use_backend("allegrograph")
    { "100000" => 100_000, "100_000" => 100_000, " 100000 " => 100_000, "050000" => 50_000,
      250_000 => 250_000 }.each do |value, expected|
      Goo.load_chunk_lines = value
      assert_equal expected, Goo.load_chunk_lines, "value #{value.inspect}"
    end
  end

  def test_invalid_override_warns_and_keeps_backend_default
    use_backend("virtuoso")
    [0, -5, "abc", "", 1.5, "1e5", "0x10", true, [100]].each do |value|
      Goo.load_chunk_lines = 100_000
      _out, err = capture_io { Goo.load_chunk_lines = value }
      assert_match(/Ignoring load_chunk_lines/, err, "value #{value.inspect}")
      assert_equal 50_000, Goo.load_chunk_lines, "value #{value.inspect} must fall back to the default"
    end
  end

  def test_warns_on_unknown_backend_name_only
    %w[AG ag allegro].each do |name|
      _out, err = capture_io { use_backend(name) }
      assert_match(/Unknown SPARQL backend name "#{name}"/, err)
    end
    %w[allegrograph AllegroGraph virtuoso 4store graphdb].each do |name|
      _out, err = capture_io { use_backend(name) }
      refute_match(/Unknown SPARQL backend name/, err, "no warning for #{name}")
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
