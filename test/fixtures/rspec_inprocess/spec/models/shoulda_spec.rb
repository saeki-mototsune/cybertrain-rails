require "rails_helper"

# Each matcher against what is declared, and against what is not: one that
# passed without looking would pass both.
module Refusal
  def refuses(description, &matcher)
    it "refuses #{description}" do
      expect { expect(subject).to instance_exec(&matcher) }.to raise_error(RSpec::Expectations::ExpectationNotMetError)
    end
  end
end

RSpec.describe Article, type: :model do
  extend Refusal

  it { is_expected.to validate_presence_of(:title) }
  refuses("a presence") { validate_presence_of(:cover_key) }
  it { is_expected.not_to validate_presence_of(:cover_key) }

  it { is_expected.to validate_length_of(:body).is_at_least(10) }
  refuses("a longer minimum") { validate_length_of(:body).is_at_least(11) }
  refuses("a shorter minimum") { validate_length_of(:body).is_at_least(9) }
  refuses("a length") { validate_length_of(:title).is_at_least(2) }

  it { is_expected.to have_many(:comments) }
  it { is_expected.to have_many(:comments).dependent(:destroy) }
  refuses("another dependent") { have_many(:comments).dependent(:nullify) }
  refuses("an association it has not") { have_many(:authors) }
  refuses("another macro") { have_one(:comments) }

  it { is_expected.to have_db_column(:title) }
  refuses("a column") { have_db_column(:colour) }

  it { is_expected.to respond_to(:title) }

  describe "with a record" do
    subject { create(:article) }

    it { is_expected.to validate_uniqueness_of(:title) }
    refuses("a uniqueness") { validate_uniqueness_of(:body) }
    refuses("a scope") { validate_uniqueness_of(:title).scoped_to(:body) }
    refuses("a uniqueness without case") { validate_uniqueness_of(:title).case_insensitive }
  end
end

RSpec.describe Comment, type: :model do
  extend Refusal

  it { is_expected.to belong_to(:article) }
  it { is_expected.to belong_to(:article).required }
  refuses("optional") { belong_to(:article).optional }
  refuses("an association it has not") { belong_to(:user) }
  refuses("another class") { belong_to(:article).class_name("User") }
end

RSpec.describe Product, type: :model do
  extend Refusal

  subject { build(:product) }

  it { is_expected.to have_one(:label) }
  it { is_expected.to have_one(:label).dependent(:destroy) }
  refuses("another macro") { have_many(:label) }

  it { is_expected.to belong_to(:article).optional }
  refuses("required") { belong_to(:article).required }
  refuses("required, the default") { belong_to(:article) }

  it { is_expected.to validate_length_of(:name).is_at_most(20) }
  refuses("a shorter maximum") { validate_length_of(:name).is_at_most(19) }

  it { is_expected.to validate_inclusion_of(:status).in_array(%w[draft on_sale]) }
  refuses("other values") { validate_inclusion_of(:status).in_array(%w[draft sold]) }

  it { is_expected.to validate_numericality_of(:quantity).only_integer.is_greater_than(0) }
  refuses("another limit") { validate_numericality_of(:quantity).is_greater_than(1) }
  refuses("a number") { validate_numericality_of(:article_id) }

  it { is_expected.to validate_uniqueness_of(:name).scoped_to(:status) }
  refuses("no scope") { validate_uniqueness_of(:name) }

  it { is_expected.to allow_value("on_sale").for(:status) }
  refuses("a value") { allow_value("sold").for(:status) }
end
