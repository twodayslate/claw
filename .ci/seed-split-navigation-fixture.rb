# Run in a disposable local Lobsters checkout after bin/setup.
author = User.find_by!(username: "System")
tag = Tag.find_or_create_by!(tag: "programming") do |record|
  record.category = Category.first!
  record.description = "Programming"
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
