class RailsMailer < ActionMailer::Base
  def hello = mail(from: "a@example.com", to: "b@example.com", subject: "Hello", body: "From Rails")
end
