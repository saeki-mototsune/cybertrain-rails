# Not moved, though CyberTrain has an Admin module too.
class Admin::ReportsController < ApplicationController
  def index = render(plain: "rails admin")
end
