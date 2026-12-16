# frozen_string_literal: true

require_relative "test_helper"
require_relative "../lib/photos_cleaner/hdr_stream"

class HDRStreamTest < Minitest::Test
  def setup
    @dir = Pathname(Dir.mktmpdir)
    decoder = executable("decoder", <<~'RUBY')
      file = ARGV.fetch(ARGV.index("-i") + 1)
      exit 1 if file == "invalid"
      exit 1 if file == "software" && ARGV.include?("-hwaccel")
      print file
    RUBY
    scorer = executable("scorer", <<~'RUBY')
      require "json"
      original = File.read(ARGV.fetch(ARGV.index("-r") + 1))
      copy = File.read(ARGV.fetch(ARGV.index("-d") + 1))
      exit 1 unless %w[hardware software].include?(original) && copy == "copy"
      report = { frames: [{}], pooled_metrics: { vmaf: { mean: 93.5 } } }
      File.write(ARGV.fetch(ARGV.index("--output") + 1), JSON.generate(report))
    RUBY
    @stream = PhotosCleaner::HDRStream.new(vmaf: scorer, model: "test", ffmpeg: decoder)
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def test_preserves_low_score_without_retrying
    assert_equal 93.5, @stream.score("hardware", "copy", 1)
    assert_equal :videotoolbox, @stream.decoder
  end

  def test_retries_decoder_failure_in_software
    capture_io { assert_equal 93.5, @stream.score("software", "copy", 1) }
    assert_equal :software, @stream.decoder
  end

  def test_incomplete_score_and_failed_fallback_stop_review
    capture_io do
      assert_raises(PhotosCleaner::Error) { @stream.score("hardware", "copy", 2) }
      assert_raises(PhotosCleaner::Error) { @stream.score("invalid", "copy", 1) }
    end
  end

  private

  def executable(name, script)
    path = @dir.join(name)
    path.write("#!#{RbConfig.ruby}\n#{script}")
    path.chmod(0o700)
    path
  end
end
