# Columns come from gen/models/comment.rb, generated from db/schema.rb.
class Comment
  belongs_to :article

  validates :author, presence: true
  validates :body, presence: true
end
