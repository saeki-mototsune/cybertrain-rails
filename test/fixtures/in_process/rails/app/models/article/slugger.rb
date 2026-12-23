# Not moved: Rails still loads it, inside CyberTrain's Article.
class Article::Slugger
  def self.slug(text) = text.parameterize
end
