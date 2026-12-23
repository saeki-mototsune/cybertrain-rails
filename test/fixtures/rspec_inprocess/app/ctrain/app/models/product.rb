class Product
  STATUSES = %w[draft on_sale]

  has_one :label, dependent: :destroy
  belongs_to :article, optional: true

  validates :name, presence: true, length: { maximum: 20 }
  validates :name, uniqueness: { scope: :status }
  validates :status, inclusion: { in: STATUSES }
  validates :quantity, numericality: { only_integer: true, greater_than: 0 }

  # Not in the compiled program: Cybertrain::Errors has no added?.
  def nameless? = errors.added?(:name, :blank)

  def self.ordered? = reflect_on_association(:label).nil?

  # A comparison the compiled program answers false.
  def self.only?(records) = all == records
end
