module ArticlesHelper
  def status_badge(article)
    Cybertrain::Html.tag("span", { class: "badge badge-#{article.status}" }, article.status.capitalize)
  end
end
