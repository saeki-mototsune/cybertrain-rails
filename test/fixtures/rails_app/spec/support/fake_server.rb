# Stands in for `cybertrain server`: answers every request with the titles
# of the articles in DB_PATH, read on a connection of its own, and the
# test clock it was given. /ctrain/moved/N redirects to /articles/N, and
# /ctrain/create inserts an article first.
require "socket"
require "json"
require "sqlite3"

listener = TCPServer.new("127.0.0.1", Integer(ENV.fetch("PORT")))
loop do
  client = listener.accept
  path = client.gets.to_s.split[1]
  headers = {}
  while (line = client.gets) && line != "\r\n"
    name, value = line.split(":", 2)
    headers[name.downcase] = value.strip
  end
  db = SQLite3::Database.new(ENV.fetch("DB_PATH"))
  db.busy_timeout = 2000
  db.execute("INSERT INTO articles (title) VALUES ('created by the server')") if path == "/ctrain/create"
  titles = db.execute("SELECT title FROM articles ORDER BY id").flatten
  db.close
  body = JSON.generate("path" => path, "articles" => titles, "test_time" => headers["x-cybertrain-test-time"],
                       "test_clock" => ENV["CYBERTRAIN_TEST_CLOCK"])
  head = path.to_s.start_with?("/ctrain/moved/") ? "302 Found\r\nlocation: /articles/#{path.split("/").last}" : "200 OK"
  client.write("HTTP/1.1 #{head}\r\ncontent-type: application/json\r\n" \
               "content-length: #{body.bytesize}\r\nconnection: close\r\n\r\n#{body}")
  client.close
end
