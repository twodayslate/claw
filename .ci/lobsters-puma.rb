# Use a private loopback listener for this hosted job's disposable database.
# Concurrent development requests can truncate generated inline templates.
url = ENV.fetch("CLAW_UI_TEST_BASE_URL")
abort "Expected a loopback URL" unless url.match?(%r{\Ahttp://127\.0\.0\.1:[0-9]+\z})

environment "development"
workers 0
threads 1, 1
bind url.sub("http://", "tcp://")
