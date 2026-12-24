class Article < ApplicationRecord
  STATUSES = %w[draft published].freeze

  has_many :comments, dependent: :destroy

  before_validation :strip_title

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
    update!(status: "published", published_on: Date.current)
  end

  def summary
    body.to_s.truncate(40)
  end

  private

  def strip_title
    self.title = title.strip if title
  end

  def published_article_has_a_body
    errors.add(:body, "must be written before publishing") if published? && body.blank?
  end
end
