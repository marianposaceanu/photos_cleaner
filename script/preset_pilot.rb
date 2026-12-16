# frozen_string_literal: true

require_relative "../lib/photos_cleaner"

# Run the normal size, timing, metadata and quality checks on temporary copies.
class PresetPilot < PhotosCleaner::Encoder
  def initialize(source, preset)
    super(source, crf: 20)
    @preset = preset
  end

  private

  def video_options
    super.map { |value| value == "medium" ? @preset : value }
  end
end

abort "Usage: bundle exec ruby script/preset_pilot.rb INPUT.mov [...]" if ARGV.empty?

ARGV.each_with_index do |source, index|
  %w[medium fast].rotate(index).each do |preset|
    result = { clip: index + 1, preset: preset }
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    begin
      Dir.mktmpdir("preset-pilot-") do |dir|
        encoder = PresetPilot.new(source, preset)
        report = encoder.encode(File.join(dir, "trial.mov"))
        result.merge!(report.slice("crf", "output_bytes", "original_bytes", "frames", "vmaf"))
      end
    rescue PhotosCleaner::Error, SystemCallError => e
      result[:error] = e.message
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    puts JSON.generate(result.merge(seconds: elapsed.round(3)))
  end
end
