# Install only in the disposable Lobsters checkout's config/initializers/.
# Delay the real story response so UI tests can inspect loading before it finishes.
class ClawSplitNavigationFixture
  def initialize(app)
    @app = app
    @delay = 0
  end

  def call(env)
    if env["PATH_INFO"] == "/_claw_test/split_navigation_delay"
      return [405, {}, []] unless env["REQUEST_METHOD"] == "POST"

      @delay = Rack::Request.new(env).params["seconds"].to_i.clamp(0, 20)
      return [204, {"cache-control" => "no-store"}, []]
    end

    sleep(@delay) if env["PATH_INFO"].start_with?("/s/split1")
    @app.call(env)
  end
end

Rails.application.config.middleware.insert_before Rack::Attack, ClawSplitNavigationFixture
