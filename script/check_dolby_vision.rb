# frozen_string_literal: true

require_relative "../lib/photos_cleaner"
require_relative "../lib/photos_cleaner/dolby_vision"

abort "Usage: bundle exec ruby script/check_dolby_vision.rb ORIGINAL.mov COPY.mov" unless ARGV.size == 2

begin
  count = PhotosCleaner::DolbyVision.compare(*ARGV)
  puts "Matching Dolby Vision 8.4 and ambient metadata across #{count} timestamps."
rescue PhotosCleaner::Error, KeyError, SystemCallError, ArgumentError => e
  abort "Stopped. #{e.message}"
end
