require_relative 'test_case'

# Queries reuse one HTTP connection to the store. Virtuoso closes the connection after each
# response it compresses, so this fails there unless goo asks for uncompressed responses
# (Goo::Backends::Virtuoso#request_headers).
class TestKeepAlive < Goo::TestCase
  # Counts the TCP connections Net::HTTP opens on this thread while counting.
  module CountConnects
    def connect
      Thread.current[:goo_test_connects] += 1 if Thread.current[:goo_test_connects]
      super
    end
  end
  Net::HTTP.prepend(CountConnects)

  def count_connects
    Thread.current[:goo_test_connects] = 0
    yield
    Thread.current[:goo_test_connects]
  ensure
    Thread.current[:goo_test_connects] = nil
  end

  def test_queries_reuse_one_connection
    # A client of its own, configured like goo's query client, so connections other tests
    # left open don't count.
    configured = Goo.sparql_query_client
    client = Goo::SPARQL::Client.new(configured.url.to_s, protocol: "1.1", headers: configured.headers.dup,
                                     validate: false)
    query = "SELECT ?s WHERE { ?s ?p ?o }"
    connects = count_connects { (1..10).each { |limit| client.query("#{query} LIMIT #{limit}") } }
    assert_equal 1, connects, "connections for 10 queries on #{Goo.sparql_backend_name}"
  ensure
    client&.close
  end
end
