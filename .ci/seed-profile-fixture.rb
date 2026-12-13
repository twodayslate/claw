# Seed only a disposable local Lobsters instance. Run with bin/rails runner -.
require "uri"
base = ENV.fetch("LOBSTERS_BASE_URL")
uri = URI(base)
raise "A loopback test server is required" unless %w[localhost 127.0.0.1].include?(uri.host)

u = User.find_by!(username: 'test')
system = User.find_by!(username: 'System')
u.homepage = "#{base}/about"
u.github_username = 'claw-reader'
u.about = 'Building thoughtful tools for curious readers.'
u.invited_by_user_id = system.id
u.created_at = 4.years.ago
u.is_admin = false
u.is_moderator = false
u.save!(validate: false)
Hat.find_or_create_by!(user: u, hat: 'Claw creator') { |h| h.granted_by_user = system; h.link = "#{base}/about"; h.modlog_use = false }
tag = Tag.find_by!(tag: 'test')
3.times do |i|
  story = Story.find_or_initialize_by(title: "Claw Profile Story #{i + 1}")
  story.user = u
  story.url = "https://example.com/claw-profile-#{i}"
  story.tags = [tag]
  story.description = ""
  story.save!
  comment = Comment.find_or_initialize_by(story: story, user: u, comment: "Profile comment #{i + 1}: A useful discussion about building a better reader.")
  comment.save!
end

# Keep the moderator-only comment separate from the public profile fixture.
moderator = User.find_or_initialize_by(username: 'profile_moderator')
moderator.assign_attributes(email: 'profile-moderator@lobsters.example', password: 'test',
  password_confirmation: 'test', invited_by_user: system, is_moderator: true)
moderator.save!
story = Story.find_by!(title: 'Claw Profile Story 3')
Comment.find_or_create_by!(story: story, user: moderator,
  comment: 'Public profile comment for sign-out.')
deleted = Comment.find_or_create_by!(story: story, user: moderator,
  comment: 'Moderator-only profile comment for sign-out.')
deleted.update_columns(is_deleted: true)
