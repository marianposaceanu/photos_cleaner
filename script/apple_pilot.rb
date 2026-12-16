# frozen_string_literal: true

require_relative "../lib/photos_cleaner"

# File-only experiment. The Photos workflow always uses Encoder directly.
class ApplePilot < PhotosCleaner::Encoder
  def initialize(source, percent)
    super(source)
    rate = @track["bit_rate"].to_i
    raise PhotosCleaner::Error, "Missing source video bitrate" unless rate.positive?

    @target = rate * percent / 100
  end

  private

  def video_options
    ["-c:v", "hevc_videotoolbox", "-allow_sw", "0", "-b:v", @target.to_s]
  end

  def encoder_settings
    { "target_bps" => @target }
  end
end

abort "Usage: bundle exec ruby script/apple_pilot.rb INPUT.mov [...]" if ARGV.empty?

ARGV.each_with_index do |source, index|
  [70, 90].each do |percent|
    result = { clip: index + 1, percent: percent }
    begin
      Dir.mktmpdir("apple-pilot-") do |dir|
        encoder = ApplePilot.new(source, percent)
        report = encoder.encode(File.join(dir, "trial.mov"))
        result.merge!(report.slice("target_bps", "output_bytes", "original_bytes", "vmaf"))
      end
    rescue PhotosCleaner::Error, SystemCallError => e
      result[:error] = e.message
    end
    puts JSON.generate(result)
  end
end
