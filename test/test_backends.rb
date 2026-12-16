require_relative 'test_case'

# Goo::Backends: the registry behind add_sparql_backend(backend_name: ...) and what each store
# object answers. Offline: backends are registered with dummy URLs and nothing is sent.
class TestBackends < Goo::TestCase
  ENDPOINT = RDF::URI.new("http://localhost:9000/data/")
  GRAPH = RDF::URI.new("http://example.org/g")

  def teardown
    # :main back to the run's real backend, so later test files are unaffected.
    s = Goo.settings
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

  # --- registry -----------------------------------------------------------------

  def test_names_map_to_classes_case_insensitively_with_the_ag_alias
    {
      "allegrograph" => Goo::Backends::AllegroGraph, "AllegroGraph" => Goo::Backends::AllegroGraph,
      "ag" => Goo::Backends::AllegroGraph, "AG" => Goo::Backends::AllegroGraph,
      "virtuoso" => Goo::Backends::Virtuoso, "Virtuoso" => Goo::Backends::Virtuoso,
      "4store" => Goo::Backends::FourStore, "4Store" => Goo::Backends::FourStore,
      "graphdb" => Goo::Backends::GraphDB, "GraphDB" => Goo::Backends::GraphDB
    }.each do |name, klass|
      assert_instance_of klass, Goo::Backends.for(name), name
      use_backend(name)
      assert_instance_of klass, Goo.backend, "Goo.backend for #{name}"
      assert_equal name, Goo.sparql_backend_name, "the configured name is kept as given"
    end
  end

  def test_unknown_or_missing_name_raises_and_keeps_the_registered_backend
    use_backend("virtuoso")
    clients = Goo.sparql_query_client
    ["qlever", "", nil].each do |name|
      error = assert_raises(ArgumentError, name.inspect) { use_backend(name) }
      assert_includes error.message, "Unknown SPARQL backend"
      assert_instance_of Goo::Backends::Virtuoso, Goo.backend
      assert_same clients, Goo.sparql_query_client, "nothing replaced on #{name.inspect}"
    end
  end

  def test_which_store_wrappers_follow_the_backend_object
    { "4store" => :backend_4s?, "AG" => :backend_ag?, "graphdb" => :backend_gb?,
      "virtuoso" => :backend_vo? }.each do |name, wrapper|
      use_backend(name)
      %i[backend_4s? backend_ag? backend_gb? backend_vo?].each do |check|
        assert_equal check == wrapper, Goo.public_send(check), "#{check} on #{name}"
      end
    end
  end

  # --- what each store answers -----------------------------------------------------

  def test_allegrograph_is_the_default_plus_paging_prefixes
    ag = Goo::Backends::AllegroGraph.new
    assert_equal 500_000, ag.load_chunk_lines
    refute ag.drop_graph_silent?
    assert ag.insert_data?
    assert ag.ids_as_values?
    refute ag.select_filter_vars_on_page?
    refute ag.union_binds_attribute_name?
    assert_empty ag.request_headers
    assert_equal ['franzOption_imposeImplicitBasicOrdering: <franz:yes>',
                  'franzOption_allowCachingResults: <franz:yes>'], ag.paging_prefixes
    assert_equal({ url: "http://localhost:9000/data/?context=%3Chttp%3A%2F%2Fexample.org%2Fg%3E",
                   payload: "data" }, ag.bulk_load_request(ENDPOINT, GRAPH, "data", "text/turtle"))
  end

  def test_virtuoso
    vo = Goo::Backends::Virtuoso.new
    assert_equal 50_000, vo.load_chunk_lines
    assert vo.drop_graph_silent?
    refute vo.insert_data?
    assert vo.ids_as_values?
    refute vo.select_filter_vars_on_page?
    refute vo.union_binds_attribute_name?
    assert_empty vo.paging_prefixes
    assert_equal({ "Accept-Encoding" => "identity" }, vo.request_headers)
    assert_equal({ url: "http://localhost:9000//sparql-graph-crud?graph=http%3A%2F%2Fexample.org%2Fg",
                   payload: "data" }, vo.bulk_load_request(ENDPOINT, GRAPH, "data", "text/turtle"))
  end

  def test_4store
    fs = Goo::Backends::FourStore.new
    assert_equal 500_000, fs.load_chunk_lines
    refute fs.drop_graph_silent?
    assert fs.insert_data?
    refute fs.ids_as_values?
    assert fs.select_filter_vars_on_page?
    assert fs.union_binds_attribute_name?
    assert_empty fs.paging_prefixes
    assert_empty fs.request_headers
    data = "<http://example.org/s> <http://example.org/p> \"a\\\\b\" .\n<http://example.org/s> <http://example.org/q> \"c\" ."
    assert_equal({ url: "http://localhost:9000/data/",
                   payload: { graph: "http://example.org/g",
                              data: "<http://example.org/s> <http://example.org/p> \"ab\" .\n" \
                                    "<http://example.org/s> <http://example.org/q> \"c\" .",
                              'mime-type' => "text/x-nquads" } },
                 fs.bulk_load_request(ENDPOINT, GRAPH, data, "text/x-nquads"))
  end

  def test_graphdb
    gb = Goo::Backends::GraphDB.new
    assert_equal 500_000, gb.load_chunk_lines
    refute gb.drop_graph_silent?
    assert gb.insert_data?
    assert gb.ids_as_values?
    refute gb.select_filter_vars_on_page?
    assert gb.union_binds_attribute_name?
    assert_empty gb.paging_prefixes
    assert_empty gb.request_headers
    assert_equal Goo::Backends::Base.new.bulk_load_request(ENDPOINT, GRAPH, "data", "text/turtle"),
                 gb.bulk_load_request(ENDPOINT, GRAPH, "data", "text/turtle")
  end

  # The doubled slash after the host is what goo has always sent (RDF::URI#parent keeps
  # the trailing slash); Virtuoso accepts it.

  # The bulk-load request the data client builds: the backend's URL and payload, plus the
  # shared method, headers and timeout; N-Quads go to a placeholder graph.
  def test_data_client_builds_the_bulk_load_request_from_the_backend
    use_backend("virtuoso")
    params = Goo.sparql_data_client.params_for_backend(GRAPH, "data", "text/turtle")
    assert_equal({ method: :post, headers: { "content-type" => "text/turtle", "mime-type" => "text/turtle" },
                   timeout: nil, url: "http://localhost:9000//sparql-graph-crud?graph=http%3A%2F%2Fexample.org%2Fg",
                   payload: "data" }, params)

    use_backend("AG")
    params = Goo.sparql_data_client.params_for_backend(GRAPH, "data", "text/x-nquads")
    assert_equal "http://localhost:9000/data/?context=%3Chttp%3A%2F%2Fdata.bogus.graph%2Furi%3E", params[:url]
    assert_equal "text/x-nquads", params[:headers]["content-type"]
  end

  # Each SPARQL client sends the backend's request headers along with goo's own.
  def test_sparql_clients_send_the_backend_request_headers
    base = { "Content-Type" => "application/x-www-form-urlencoded", "Accept" => "application/sparql-results+json" }
    { "virtuoso" => base.merge("Accept-Encoding" => "identity"), "AG" => base, "4store" => base,
      "graphdb" => base }.each do |name, expected|
      use_backend(name)
      clients = [Goo.sparql_query_client, Goo.sparql_update_client, Goo.sparql_data_client]
      clients.each { |client| assert_equal expected, client.headers, name }
      assert_equal 3, clients.map { |client| client.headers.object_id }.uniq.size, "#{name}: a hash per client"
    end
  end
end
