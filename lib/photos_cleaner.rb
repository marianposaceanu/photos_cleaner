# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "pathname"
require "tmpdir"

module PhotosCleaner
  class Error < StandardError; end

  def self.run(*args, input: "", **options)
    output, error, status = Open3.capture3(*args.map(&:to_s), stdin_data: input, **options)
    raise Error, "#{args.first} failed: #{error.strip}" unless status.success?

    output
  end

  def self.sha(path)
    Digest::SHA256.file(path).hexdigest
  end
end

require_relative "photos_cleaner/movie"
require_relative "photos_cleaner/sdr_quality"
require_relative "photos_cleaner/encoder"
require_relative "photos_cleaner/size_probe"
require_relative "photos_cleaner/library"
require_relative "photos_cleaner/photos"
require_relative "photos_cleaner/workflow"
