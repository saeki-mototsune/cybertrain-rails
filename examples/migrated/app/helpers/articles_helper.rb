module ArticlesHelper
  def status_badge(article)
    tag.span(article.status.capitalize, class: "badge badge-#{article.status}")
  end
end
