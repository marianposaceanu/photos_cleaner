# frozen_string_literal: true

require_relative "../lib/photos_cleaner"
require_relative "../lib/photos_cleaner/people"

abort "Usage: bundle exec ruby script/check_people.rb ORIGINAL_UUID COPY_UUID" unless ARGV.size == 2

begin
  count = PhotosCleaner::People.new.compare(*ARGV)
  puts "Matching People records for #{count} distinct identities."
rescue PhotosCleaner::Error => e
  abort "Stopped. #{e.message}"
end
