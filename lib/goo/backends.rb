require 'cgi'

module Goo
  # What goo needs to know about the triple store it talks to. Goo.backend returns the
  # instance for the :main backend; call sites ask it what the store needs rather than
  # which store it is. Base holds the default behavior; each subclass overrides only what
  # its store does differently.
  module Backends
    class Base
      # Lines per bulk-load request when Goo.load_chunk_lines has no override.
      def load_chunk_lines
        500_000
      end

      # DROP SILENT GRAPH instead of DROP GRAPH when deleting a graph.
      def drop_graph_silent?
        false
      end

      # INSERT DATA (true) or plain INSERT (false) when saving a model.
      def insert_data?
        true
      end

      # Prefixes added to paginated SELECTs.
      def paging_prefixes
        []
      end

      # Restrict ?id with VALUES (true) or with a FILTER of ORed equalities (false).
      def ids_as_values?
        true
      end

      # On paginated SELECTs, also project the variables used in filters.
      def select_filter_vars_on_page?
        false
      end

      # Load attributes with one UNION branch per predicate that binds the attribute name
      # to ?attributeProperty (true), or with VALUES over the predicate URIs, so
      # ?attributeProperty holds the predicate URI (false). The solutions mapper reads
      # ?attributeProperty the same way.
      def union_binds_attribute_name?
        false
      end

      # URL and payload of a bulk-load request that adds data to graph.
      def bulk_load_request(endpoint, graph, data, mime_type)
        { url: "#{endpoint}?context=#{CGI.escape("<#{graph}>")}", payload: data }
      end

      # HTTP headers the SPARQL clients add to every query and update. Bulk loads (RestClient)
      # don't send them.
      def request_headers
        {}
      end
    end

    class AllegroGraph < Base
      def paging_prefixes
        # AllegroGraph patch rfe17161 (7.3.1): implicit internal ordering for OFFSET/LIMIT.
        # AllegroGraph 8: caching of OFFSET/LIMIT results.
        ['franzOption_imposeImplicitBasicOrdering: <franz:yes>',
         'franzOption_allowCachingResults: <franz:yes>']
      end
    end

    class Virtuoso < Base
      # Virtuoso failed on 500k-line inserts (agroportal/goo#67).
      def load_chunk_lines
        50_000
      end

      def drop_graph_silent?
        true
      end

      def insert_data?
        false
      end

      def bulk_load_request(endpoint, graph, data, mime_type)
        { url: "#{endpoint.parent}/sparql-graph-crud?graph=#{CGI.escape(graph.to_s)}", payload: data }
      end

      # Virtuoso closes the connection after every /sparql response it compresses, so with
      # Net::HTTP's default Accept-Encoding (gzip) each query opens a new TCP connection.
      # Asking for uncompressed responses keeps the connection alive, and it is also faster:
      # compressing costs the store more CPU than the smaller response saves.
      def request_headers
        { "Accept-Encoding" => "identity" }
      end
    end

    class FourStore < Base
      def ids_as_values?
        false
      end

      # Fixes 4store pagination with a filter.
      def select_filter_vars_on_page?
        true
      end

      def union_binds_attribute_name?
        true
      end

      def bulk_load_request(endpoint, graph, data, mime_type)
        # For some reason \\\\ breaks parsing.
        data = data.split("\n").map { |x| x.sub("\\\\", "") }.join("\n")
        { url: endpoint.to_s, payload: { graph: graph.to_s, data: data, 'mime-type' => mime_type } }
      end
    end

    class GraphDB < Base
      def union_binds_attribute_name?
        true
      end
    end

    # Backend names, lowercase, as given in add_sparql_backend(backend_name: ...).
    REGISTRY = {
      'allegrograph' => AllegroGraph,
      'ag' => AllegroGraph,
      'virtuoso' => Virtuoso,
      '4store' => FourStore,
      'graphdb' => GraphDB
    }.freeze

    def self.for(name)
      klass = REGISTRY[name.to_s.downcase]
      raise ArgumentError, "Unknown SPARQL backend #{name.inspect}; known: #{REGISTRY.keys.join(', ')}" unless klass

      klass.new
    end
  end
end
