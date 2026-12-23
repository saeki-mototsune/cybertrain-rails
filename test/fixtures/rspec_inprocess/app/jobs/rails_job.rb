class RailsJob < ActiveJob::Base
  def self.ran = @ran ||= []
  def perform(name) = self.class.ran << name
end
