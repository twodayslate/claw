# Install only in a disposable Lobsters checkout's config/initializers/.
require "securerandom"

class ClawProfileLoadingFixture
  def initialize(app)
    @app = app
    @gate = Rails.root.join("tmp/claw-profile-loading-gate")
  end

  def call(env)
    if env["PATH_INFO"] == "/_claw_test/profile_loading"
      return [405, {}, []] unless env["REQUEST_METHOD"] == "POST"

      if Rack::Request.new(env).params["held"] == "true"
        File.write(@gate, SecureRandom.uuid)
      else
        File.delete(@gate) if File.exist?(@gate)
      end
      return [204, {"cache-control" => "no-store"}, []]
    end

    token = gate_token if env["PATH_INFO"] == "/~test.json"
    return @app.call(env) unless token
    raise "Profile loading fixture requires Rack hijacking" unless env["rack.hijack?"]

    status, headers, body = @app.call(env)
    payload = +"".b
    begin
      body.each { |part| payload << part }
    ensure
      body.close if body.respond_to?(:close)
    end

    headers = headers.merge("content-length" => payload.bytesize.to_s, "cache-control" => "no-store")
    # Let Puma serve the release request even with CI's single request thread.
    # Rails finishes generating the real response before it is held here.
    headers["rack.hijack"] = lambda do |stream|
      Thread.new do
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 60
        sleep(0.05) while gate_token == token && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
        stream.write(payload) unless gate_token == token
      rescue IOError, SystemCallError
        # A failed UI test may have already closed its connection.
      ensure
        stream.close
      end
    end
    [status, headers, []]
  end

  private

  def gate_token
    File.read(@gate)
  rescue Errno::ENOENT
    nil
  end
end

Rails.application.config.middleware.insert_before(0, ClawProfileLoadingFixture)
