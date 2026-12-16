require_relative "test_case"
require_relative './app/models'



class ExamplePerson < Goo::Base::Resource
  model :person, namespace: :bioportal, name_with: lambda { |k| k.id },
        collection: :db
  attribute :db, enforce: [ :database ]
  attribute :label, namespace: :rdf, enforce: [ :list ]
end

class ExamplePlace < Goo::Base::Resource
  model :place, namespace: :bioportal, name_with: lambda { |k| k.id },
        collection: :db
  attribute :db, enforce: [ :database ]
  attribute :label, namespace: :rdf, enforce: [ :list ]
end

class ExampleConcept < Goo::Base::Resource
  model :concept, namespace: :bioportal, name_with: lambda { |k| k.id },
        collection: :db
  attribute :db, enforce: [ :database ]
  attribute :prefLabel, namespace: :skos
end

class TestLanguageFilter < Goo::TestCase
  def before_all
    RequestStore.store[:requested_lang] = Goo.main_languages.first
    graph = RDF::URI.new(Test::Models::DATA_ID)

    database = Test::Models::Database.new
    database.id = graph
    database.name = "Census tiger 2002"
    database.save

    @@db = Test::Models::Database.find(RDF::URI.new(Test::Models::DATA_ID)).first
    @@person_id = RDF::URI.new "http://data.bioontology.org/resource1"


    ntriples_file_path = "./test/data/languages.nt"

    Goo.sparql_data_client.put_triples(
      graph,
      ntriples_file_path,
      mime_type = "application/x-turtle")
  end

  def after_all
    graph = RDF::URI.new(Test::Models::DATA_ID)
    Goo.sparql_data_client.delete_graph(graph)
    database = Test::Models::Database.find(RDF::URI.new(Test::Models::DATA_ID)).first
    database.delete if database
    RequestStore.store[:requested_lang] = Goo.main_languages.first
  end

  def setup
    RequestStore.store[:requested_lang] = Goo.main_languages.first
  end

  def test_one_language
    # by default english and not tagged values
    person = ExamplePerson.find(@@person_id).in(@@db).include(:label).first
    assert_equal ["John Doe", "Juan Pérez"].sort, person.label.sort


    # select french, return french values and not tagged values
    RequestStore.store[:requested_lang] = :fr
    person = ExamplePerson.find(@@person_id).in(@@db).include(:label).first
    assert_equal ["Jean Dupont", "Juan Pérez"].sort, person.label.sort

  end

  def test_multiple_languages
    # select all languages
    RequestStore.store[:requested_lang] = :all
    expected_result = {:en=>["John Doe"], :fr=>["Jean Dupont"], "@none"=>["Juan Pérez"]}
    person = ExamplePerson.find(@@person_id).in(@@db).include(:label).first
    assert_equal expected_result.values.flatten.sort, person.label.sort

    # using include_languages on any attribute returns an hash of {language: values} instead of the array of values
    assert_equal expected_result, person.label(include_languages: true)

    # filter only french, english and not tagged values
    RequestStore.store[:requested_lang] = [:fr, :en]
    person = ExamplePerson.find(@@person_id).in(@@db).include(:label).first
    assert_equal expected_result.values.flatten.sort.sort, person.label.sort
    assert_equal expected_result, person.label(include_languages: true)
  end


  def test_language_not_found
    RequestStore.store[:requested_lang] = :ar
    person = ExamplePerson.find(@@person_id).in(@@db).include(:label).first
    # will return only not tagged values if existent
    assert_equal ["Juan Pérez"], person.label
  end

  def test_single_value_with_non_literal
    # resource3 has a pt literal and an IRI prefLabel: the IRI is skipped
    RequestStore.store[:requested_lang] = :all
    concept_id = RDF::URI.new("http://data.bioontology.org/resource3")
    concept = ExampleConcept.find(concept_id).in(@@db).include(:prefLabel).first

    assert_equal "Rio", concept.prefLabel
    assert_equal({ pt: "Rio" }, concept.prefLabel(include_languages: true))
  end

  def test_single_value_default_language
    # BioPortal's default: Goo.main_languages is ["en"] and a request without a
    # lang param leaves requested_lang nil, so it loads as :EN. Nothing is stored
    # per language, so the all-languages load does not run: an en value wins over
    # an untagged one, and other languages are left out.
    old_main_languages = Goo.main_languages
    Goo.main_languages = %w[en]
    RequestStore.store[:requested_lang] = nil
    concept_id = RDF::URI.new("http://data.bioontology.org/resource5")
    concept = ExampleConcept.find(concept_id).in(@@db).include(:prefLabel).first
    assert_equal "Lisbon", concept.prefLabel

    RequestStore.store[:requested_lang] = :all
    concept = ExampleConcept.find(concept_id).in(@@db).include(:prefLabel).first
    assert_equal({ en: "Lisbon", pt: "Lisboa", "@none" => "Lisbon city" },
                 concept.prefLabel(include_languages: true))
  ensure
    Goo.main_languages = old_main_languages
  end

  def test_single_value_untagged_with_non_literal
    # resource6 has an untagged literal and an IRI prefLabel, both in the "@none"
    # group: with all languages the literal is kept and the IRI skipped
    RequestStore.store[:requested_lang] = :all
    concept_id = RDF::URI.new("http://data.bioontology.org/resource6")
    concept = ExampleConcept.find(concept_id).in(@@db).include(:prefLabel).first

    assert_equal "Porto", concept.prefLabel
    assert_equal({ "@none" => "Porto" }, concept.prefLabel(include_languages: true))
  end
end
