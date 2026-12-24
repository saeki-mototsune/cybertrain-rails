class ReportsController < ApplicationController
  def index
    render plain: "rails #{@who} #{1.day.inspect} #{Time.zone.name} #{I18n.t("date.formats.default")}"
  end
end
