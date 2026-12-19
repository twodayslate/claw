# Run in a disposable local Lobsters checkout after bin/setup.
require "uri"
base = ENV.fetch("LOBSTERS_BASE_URL", "http://localhost:3000")
raise "A loopback test server is required" unless %w[localhost 127.0.0.1].include?(URI(base).host)

author = User.find_by!(username: "System")
tag = Tag.find_or_create_by!(tag: "programming") do |record|
  record.category = Category.first!
  record.description = "Programming"
end

# Keep the share-menu fixture local; Lobsters normally rejects loopback story URLs.
story = Story.find_or_initialize_by(title: "Sharing a linked story")
story.assign_attributes(user: author, description: "A local linked story for share-menu checks.",
  tags: [tag])
story[:url] = "" # The URL setter ignores blank values when rerunning the fixture.
story.save!
story.update_columns(short_id: "share1", url: "#{base}/about")
Comment.find_or_create_by!(story: story, comment: "Discussion for Sharing a linked story.") do |comment|
  comment.user = author
end

# A long discussion exposes a continuation even in a wide iPad detail column.
story = Story.find_or_initialize_by(title: "Following continued discussions")
story.assign_attributes(user: author, description: "Local continued-thread navigation fixture.",
  url: "", tags: [tag])
story.save!
story.update_column(:short_id, "split3")
parent = nil
19.times do |depth|
  comment = Comment.find_or_create_by!(story: story, comment: "Continued discussion depth #{depth}.") do |record|
    record.user = author
    record.parent_comment = parent
  end
  comment.update_column(:short_id, format("sdep%02d", depth))
  parent = comment
end

[
  ["split1", "Reading stories side by side", "Choose a story while keeping the list in view."],
  ["split2", "Keeping your place as the window changes", "The discussion follows you between wide and narrow layouts."]
].each do |id, title, description|
  story = Story.find_or_initialize_by(title: title)
  story.user = author
  story.title = title
  story.description = description
  story.url = ""
  story.tags = [tag]
  story.save!
  # Lobsters assigns its own short ID in before_validation on create.
  story.update_column(:short_id, id)
  Comment.find_or_create_by!(story: story, comment: "Discussion for #{title}.") do |comment|
    comment.user = author
  end
end
