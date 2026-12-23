# Columns come from gen/models/article.rb, generated from db/schema.rb.
class Article
  STATUSES = %w[draft published].freeze

  has_many :comments, dependent: :destroy

  before_validation { |article| article.title = article.title.to_s.strip }

  validates :title, presence: true, length: { maximum: 100 }
  validates :status, inclusion: { in: STATUSES }
  validates :views, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :published_article_has_a_body

  scope :published, -> { where(status: "published") }
  scope :newest_first, -> { order(id: :desc) }

  def published?
    status == "published"
  end

  def publish!
    self.status = "published"
    self.published_on = Date.current
    save!
  end

  def summary
    text = body.to_s
    text.length > 40 ? "#{text[0, 37]}..." : text
  end

  private

  def published_article_has_a_body
    errors.add(:body, "must be written before publishing") if published? && body.to_s.strip.empty?
  end
end
