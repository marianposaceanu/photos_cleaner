# frozen_string_literal: true

require_relative "test_helper"
require_relative "../lib/photos_cleaner/people"

class PeopleTest < Minitest::Test
  class TestPeople < PhotosCleaner::People
    attr_reader :faces, :versions

    def initialize
      row = { "person" => "one", "named" => 1, "manual" => 0, "hidden" => 0, "merged" => nil, "key_face" => nil }
      @faces = { original: [row], copy: [row.dup] }
      @versions = { original: 15, copy: 15 }
    end

    def asset(id)
      { "pk" => id, "trash" => 0 }
    end

    private

    def query(sql, key, *)
      return [{ "version" => versions.fetch(key) }] if sql.include?("zfaceanalysisversion")

      faces.fetch(key)
    end
  end

  def setup
    @people = TestPeople.new
  end

  def test_repeated_detections_of_one_person
    @people.faces[:copy] << @people.faces[:copy].first.dup
    assert_equal 1, @people.compare(:original, :copy)
  end

  def test_pending_analysis
    @people.versions[:copy] = 0
    assert_raises(PhotosCleaner::Error) { @people.compare(:original, :copy) }
  end

  def test_different_person_with_same_name_status
    @people.faces[:copy].first["person"] = "two"
    assert_raises(PhotosCleaner::Error) { @people.compare(:original, :copy) }
  end

  def test_protected_faces
    %w[key_face hidden manual merged].each do |field|
      @people.faces[:original].first[field] = 1
      assert_raises(PhotosCleaner::Error) { @people.compare(:original, :copy) }
      @people.faces[:original].first[field] = @people.faces[:copy].first[field]
    end
  end

  def test_unnamed_person_missing
    @people.faces[:original] << @people.faces[:original].first.merge("person" => "two", "named" => 0)
    assert_raises(PhotosCleaner::Error) { @people.compare(:original, :copy) }
  end
end
