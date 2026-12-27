# Installed only in the disposable Lobsters checkout used by integration tests.
# Use upstream's responder so changes to its headers are covered by the suite.
class ClawRateLimitFixture
  def initialize(app)
    @app = app
  end

  def call(env)
    # Newer Lobsters JSON uses Routes, whose development defaults point at
    # localhost:3000. Keep links on this disposable instance's isolated port.
    request = Rack::Request.new(env)
    if request.scheme == "http" && ["localhost", "127.0.0.1"].include?(request.host)
      Rails.application.config.action_mailer.default_url_options.merge!(
        host: request.host, port: request.port, protocol: request.scheme)
    end

    # Real 26-story Saved lists whose first story crosses the page boundary
    # after a story or comment Unvote. Separate readers isolate both fixtures.
    if request.path_info == "/_claw_test/saved_pagination"
      state = Rails.application.executor.wrap do
        comment_vote = request.params["kind"] == "comment"
        username = comment_vote ? "saved_comment_paging" : "saved_paging"
        title = comment_vote ? "Saved comment pagination story" : "Saved pagination story"
        if request.post?
          author = User.find_by!(username: "System")
          reader = User.find_or_create_by!(username: username) do |user|
            user.email = "#{username}@lobsters.example"
            user.password = user.password_confirmation = "test"
            user.invited_by_user = author
            user.created_at = 2.years.ago
          end
          stories = 26.times.map do |index|
            Story.find_or_create_by!(title: "#{title} %02d" % (index + 1)) do |story|
              story.user = author
              story.description = "A disposable fixture for ranked Saved pagination."
              story.tags = [Tag.find_by!(tag: "test")]
              story.created_at = Time.utc(2020, 1, 1, 12) - (index.zero? ? 10.minutes : 0)
            end
          end
          SavedStory.where(user: reader).where.not(story: stories).delete_all
          stories.each { |story| SavedStory.where(user: reader, story: story).first_or_create! }
          if comment_vote
            commenter = User.find_or_create_by!(username: "saved_comment_author") do |user|
              user.email = "saved-comment-author@lobsters.example"
              user.password = user.password_confirmation = "test"
              user.invited_by_user = author
              user.created_at = 2.years.ago
            end
            comments = stories.map do |story|
              set_story_vote(story, reader, true)
              comment = Comment.find_by(story: story, user: commenter)
              unless comment
                # Create valid comments before dating the story back out of
                # current feeds. The comment-vote endpoint supports old topics.
                created_at = story.created_at
                begin
                  story.update_columns(created_at: 1.hour.ago)
                  comment = Comment.create!(story: story, user: commenter,
                    comment: "A disposable comment for ranked Saved pagination.", created_at: created_at)
                ensure
                  story.update_columns(created_at: created_at)
                end
              end
              story.update_cached_columns
              comment
            end
            Vote.on(vote: 1, user: reader, comment: comments.first)
          else
            set_story_vote(stories.first, reader, true)
          end
        else
          reader = User.find_by!(username: username)
          stories = (1..26).map { |index| Story.find_by!(title: "#{title} %02d" % index) }
        end
        comment = Comment.find_by(story: stories.first, user: User.find_by!(username: "saved_comment_author")) if comment_vote
        ordered = Topic.saved(reader, []).pluck(:headline_id)
        {username: username, firstTitle: stories.first.title,
         firstID: stories.first.short_id, incomingID: stories.last.short_id,
         incomingTitle: stories.last.title, rank: ordered.index(stories.first.id) + 1,
         commentID: comment&.short_id,
         upvoted: Vote.exists?(story: stories.first, user: reader, comment_id: comment&.id, vote: 1)}
      end
      return [200, {"content-type" => "application/json", "cache-control" => "no-store"}, [JSON.generate(state)]]
    end

    # Lose one response after Lobsters has committed the change. An explicit
    # retry should keep the new state even when the original row was neutral.
    lost_save = Rails.root.join("tmp/claw-lost-save-response")
    if request.post? && %r{\A/stories/([^/]+)/(?:un)?save\z}.match?(request.path_info) &&
        lost_save.exist? && lost_save.mtime > Time.now - 120 && lost_save.read == request.path_info.split("/")[2]
      lost_save.delete
      status, headers, body = @app.call(env)
      return [status, headers, body] unless status == 200
      body.close if body.respond_to?(:close)
      return [503, {"content-type" => "text/plain", "cache-control" => "no-store"}, ["Lost save confirmation"]]
    end

    # Simulate another client changing the same account's saved/hidden state.
    if env["PATH_INFO"] == "/_claw_test/story_action_state"
      params = Rack::Request.new(env).params
      state = Rails.application.executor.wrap do
        story = Story.find_by!(short_id: params.fetch("story_id"))
        user = User.find_by!(username: "test")
        if env["REQUEST_METHOD"] == "POST"
          if params.key?("filtered")
            tag = story.tags.first!
            if params["filtered"] == "true"
              TagFilter.find_or_create_by!(user: user, tag: tag)
            else
              TagFilter.where(user: user, tag: tag).delete_all
            end
          end
          if params["lose_save_response"] == "true"
            lost_save.write(story.short_id)
          elsif params["lose_save_response"] == "false"
            lost_save.delete if lost_save.exist?
          end
          if params.key?("saved")
            if params["saved"] == "true"
              SavedStory.where(story: story, user: user).first_or_create!
            else
              SavedStory.where(story: story, user: user).delete_all
            end
          end
          if params.key?("hidden")
            if params["hidden"] == "true"
              HiddenStory.hide_story_for_user(story, user)
            else
              HiddenStory.unhide_story_for_user(story, user)
            end
          end
        end
        {saved: SavedStory.exists?(story: story, user: user), hidden: HiddenStory.exists?(story: story, user: user),
         filtered: TagFilter.exists?(user: user, tag: story.tags.first)}
      end
      return [200, {"content-type" => "application/json", "cache-control" => "no-store"}, [JSON.generate(state)]]
    end

    # Fail native feed refreshes while real detail and WebKit actions continue.
    # The control also reads/restores the disposable account's fixture vote.
    feed_failure_path = Rails.root.join("tmp/claw-feed-swipe-vote")
    if env["PATH_INFO"] == "/_claw_test/feed_swipe_vote"
      params = Rack::Request.new(env).params
      state = Rails.application.executor.wrap do
        story = Story.find_by!(short_id: params.fetch("story_id"))
        user = User.find_by!(username: "test")
        author = User.find_by!(username: "System")
        if env["REQUEST_METHOD"] == "POST"
          if params["blocked"] == "true"
            File.write("#{feed_failure_path}.tmp", Time.now.to_i.to_s)
            File.rename("#{feed_failure_path}.tmp", feed_failure_path)
          else
            File.delete(feed_failure_path) if File.exist?(feed_failure_path)
          end
          if params.key?("upvoted")
            set_story_vote(story, user, params["upvoted"] == "true")
          end
          if params.key?("author_upvoted")
            set_story_vote(story, author, params["author_upvoted"] == "true")
          end
        end
        {upvoted: Vote.exists?(story: story, user: user, comment_id: nil, vote: 1),
         authorUpvoted: Vote.exists?(story: story, user: author, comment_id: nil, vote: 1), score: story.reload.score}
      end
      return [200, {"content-type" => "application/json", "cache-control" => "no-store"}, [JSON.generate(state)]]
    end
    fail_feed_refresh = begin
      File.mtime(feed_failure_path) > Time.now - 180
    rescue Errno::ENOENT
      false
    end
    if fail_feed_refresh && env["REQUEST_METHOD"] == "GET" &&
        ["/", "/newest"].include?(env["PATH_INFO"]) &&
        env["HTTP_USER_AGENT"].to_s.include?("+https://zac.gorak.us/ios")
      return [503, {"content-type" => "text/plain", "cache-control" => "no-store"}, ["Local feed refresh failure fixture"]]
    end

    # Hold native saved/hidden fields stale, or fail native reads outright.
    # Real WebKit actions continue normally, isolating confirmation reconciliation.
    snapshot_path = Rails.root.join("tmp/claw-story-action-snapshot")
    snapshot_failure_path = Rails.root.join("tmp/claw-story-action-snapshot-failed")
    if env["PATH_INFO"] == "/_claw_test/story_action_snapshot"
      if env["REQUEST_METHOD"] == "GET"
        failed = File.exist?(snapshot_failure_path)
        return [200, {"content-type" => "application/json", "cache-control" => "no-store"}, [JSON.generate(failed: failed)]]
      end
      return [405, {}, []] unless env["REQUEST_METHOD"] == "POST"
      File.delete(snapshot_failure_path) if File.exist?(snapshot_failure_path)
      params = Rack::Request.new(env).params
      if params["held"] == "true"
        snapshot = Rails.application.executor.wrap do
          story = Story.find_by!(short_id: params["story_id"])
          user = User.find_by!(username: "test")
          {short_id: story.short_id, saved: SavedStory.exists?(story: story, user: user),
           hidden: HiddenStory.exists?(story: story, user: user), fail_requests: params["fail_requests"] == "true"}
        end
        File.write("#{snapshot_path}.tmp", JSON.generate(snapshot))
        File.rename("#{snapshot_path}.tmp", snapshot_path)
      else
        File.delete(snapshot_path) if File.exist?(snapshot_path)
      end
      return [204, {"cache-control" => "no-store"}, []]
    end
    if env["REQUEST_METHOD"] == "GET" &&
        env["HTTP_USER_AGENT"].to_s.include?("+https://zac.gorak.us/ios")
      snapshot = begin
        JSON.parse(File.read(snapshot_path)) if File.mtime(snapshot_path) > Time.now - 180
      rescue Errno::ENOENT
        nil
      end
      if snapshot && env["PATH_INFO"].start_with?("/s/#{snapshot.fetch("short_id")}")
        if snapshot["fail_requests"]
          File.write(snapshot_failure_path, snapshot.fetch("short_id"))
          return [503, {"content-type" => "text/plain", "cache-control" => "no-store"}, ["Local story refresh failure fixture"]]
        end
        status, headers, body = @app.call(env)
        return [status, headers, body] unless status == 200 && headers["content-type"].to_s.include?("text/html")
        html = +""
        body.each { |chunk| html << chunk }
        body.close if body.respond_to?(:close)
        document = Nokogiri::HTML.parse(html)
        story = document.at_css("#story_#{snapshot.fetch("short_id")}")
        if story
          classes = story["class"].to_s.split - ["saved", "hidden"]
          ["saved", "hidden"].each { |field| classes << field if snapshot.fetch(field) }
          story["class"] = classes.join(" ")
        end
        headers.delete("content-length")
        headers["cache-control"] = "no-store"
        return [status, headers, [document.to_html]]
      end
    end

    # Local-only story routes exercise the actual app's error, report, and refresh UI.
    case env["PATH_INFO"]
    when "/_claw_test/link_read_timestamp"
      # Observe the real signed-in read marker without requesting the story again.
      timestamp = Rails.application.executor.wrap do
        story = Story.find_by!(short_id: "lnktgt")
        user = User.find_by!(username: "test")
        ReadRibbon.find_by(story: story, user: user)&.updated_at
      end
      return [200, {"cache-control" => "no-store", "content-type" => "text/plain"}, [timestamp.to_f.to_s]]
    when "/_claw_test/story_refresh"
      return [405, {}, []] unless env["REQUEST_METHOD"] == "POST"
      updated = Rack::Request.new(env).params["updated"] == "true"
      Rails.application.executor.wrap do
        story = Story.find_by(short_id: "rfrsh1")
        unless story
          story = Story.create!(
            title: "Initial refresh fixture", description: "A story for testing pull to refresh.",
            user: User.find_by!(username: "System"), tags: [Tag.find_by!(tag: "test")]
          )
          story.update!(short_id: "rfrsh1")
        end
        story.update!(title: updated ? "Updated refresh fixture" : "Initial refresh fixture")
      end
      return [204, {"cache-control" => "no-store"}, []]
    when "/s/errhtm"
      return [200, {"content-type" => "text/html"}, ["<html><body>Unexpected story markup</body></html>"]]
    when "/s/errcmt"
      return [200, {"content-type" => "text/html"}, [<<~HTML]]
        <ol class="stories"><li class="story" data-shortid="errcmt">
          <h2 class="link"><a class="u-url" href="/s/errcmt">Readable error fixture</a></h2>
        </li></ol><ol class="comments"><li>Unexpected comment markup</li></ol>
      HTML
    end
    return @app.call(env) unless ["/_claw_test/rate_limit", "/s/err429"].include?(env["PATH_INFO"])

    env["rack.attack.match_data"] = {
      # Keep at least a minute available for assertions, even near a boundary.
      epoch_time: Time.now.to_i + 60,
      period: 60,
      limit: 4
    }
    Rack::Attack.throttled_responder.call(Rack::Request.new(env))
  end

  private

  def set_story_vote(story, user, upvoted)
    if Vote.respond_to?(:on)
      Vote.on(vote: upvoted ? 1 : 0, story: story, user: user)
    else
      Vote.vote_thusly_on_story_or_comment_for_user_because(
        upvoted ? 1 : 0, story.id, nil, user.id, nil)
    end
  end
end

Rails.application.config.middleware.insert_before Rack::Attack, ClawRateLimitFixture
