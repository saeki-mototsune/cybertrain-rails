require "rails_helper"

RSpec.describe Article, type: :model do
  describe "errors" do
    subject(:article) { Article.new(title: nil, body: "short").tap(&:valid?) }

    it "answers added?" do
      expect(article.errors.added?(:title, :blank)).to be true
      expect(article.errors.added?(:title, :taken)).to be false
      expect(article.errors.added?(:body, :too_short, count: 10)).to be true
      expect(article.errors.added?(:body, :too_short, count: 11)).to be false
      expect(article.errors.added?(:body, :too_short)).to be false
      expect(article.errors.added?(:title, "can't be blank")).to be true
      expect(article.errors.added?(:title, "is odd")).to be false
    end

    it "answers of_kind?" do
      expect(article.errors.of_kind?(:body, :too_short)).to be true
      expect(article.errors.of_kind?(:body, :blank)).to be false
    end

    it "answers messages, details and full messages" do
      expect(article.errors.messages).to include(title: ["can't be blank"])
      expect(article.errors.messages[:none]).to eq []
      expect(article.errors.to_hash.keys).to contain_exactly(:title, :body)
      expect(article.errors.details[:title]).to eq [{ error: :blank }]
      expect(article.errors.full_messages_for(:title)).to eq ["Title can't be blank"]
      expect(article.errors).to include(:title)
      expect(article.errors).not_to include(:created_at)
      expect(article.errors.size).to eq 2
      expect(article.errors.attribute_names).to contain_exactly(:title, :body)
    end

    it "answers objects, as ActiveModel::Errors does" do
      expect(article.errors.map(&:attribute)).to eq %i[title body]
      expect(article.errors.first).to have_attributes(type: :blank, message: "can't be blank", full_message: "Title can't be blank")
      expect(article.errors.where(:body, :too_short).map(&:options)).to eq [{ count: 10 }]
      expect(article.errors.where(:body, :blank)).to be_empty
      expect(article.errors.each.map(&:type)).to eq %i[blank too_short]
      expect(article.errors).to be_any
    end

    it "forgets the types of the last validation" do
      article.title = "Given"
      article.valid?
      expect(article.errors.added?(:title, :blank)).to be false
      expect(article.errors.messages).not_to have_key(:title)
    end

    it "has the text for the type of an error added as a text, as Rails has" do
      user = User.new(email_address: "not one", password: "correct horse")
      user.valid?
      expect(user.errors.of_kind?(:email_address, "is invalid")).to be true
      expect(user.errors.of_kind?(:email_address, :invalid)).to be false
    end

    it "takes a symbol in add, as a stubbed validation does" do
      article.errors.add(:base, :invalid)
      expect(article.errors[:base]).to eq ["is invalid"]
    end

    it "reads message: as Rails does" do
      errors = Article.new.errors
      errors.add(:title)
      errors.add(:title, :blank, message: "own")
      errors.add(:title, :blank, message: :taken)
      errors.add(:title, :too_short, count: 3, message: "at least %{count}")
      errors.add(:title, :blank, message: ->(_record, data) { "#{data[:attribute]} is odd" })
      errors.add(:title, ->(_record, _data) { "computed" })
      expect(errors[:title]).to eq ["is invalid", "own", "has already been taken", "at least 3", "Title is odd", "computed"]
      expect(errors.added?(:title, :blank)).to be true
      expect(errors.generate_message(:title, :blank, message: "own")).to eq "own"
      expect(errors.generate_message(:title, :blank)).to eq "can't be blank"
    end

    it "shows a translation that is missing" do
      errors = Article.new.errors
      # The application raises for one in the test environment.
      expect { errors.add(:title, :no_such_type) }.to raise_error(/translation missing: .*no_such_type/)
      expect(errors.added?(:title, :no_such_type)).to be false
      expect(errors).to be_empty
    end
  end

  describe "exceptions" do
    it "raise_error takes Rails' names" do
      expect { Article.find(0) }.to raise_error(ActiveRecord::RecordNotFound)
      expect { Article.find(0) }.to raise_error(ActiveRecord::RecordNotFound, /Article/)
      expect { Article.create!(title: nil) }.to raise_error(ActiveRecord::RecordInvalid, /Title can't be blank/)
      expect { Article.find(0) }.to raise_error(Cybertrain::RecordNotFound)
    end

    it "raise_error tells them apart" do
      expect do
        expect { Article.find(0) }.to raise_error(ActiveRecord::RecordInvalid)
      end.to raise_error(RSpec::Expectations::ExpectationNotMetError)
      expect do
        expect { Note.find(0) }.to raise_error(Cybertrain::RecordNotFound)
      end.to raise_error(RSpec::Expectations::ExpectationNotMetError)
      expect { Note.find(0) }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "a rescue of Rails' class does not take the framework's" do
      caught = begin
        Article.find(0)
      rescue ActiveRecord::RecordNotFound
        :rails
      rescue Cybertrain::RecordNotFound
        :cybertrain
      end
      expect(caught).to be :cybertrain
      expect(ActiveRecord::RecordNotFound === Cybertrain::RecordNotFound.new).to be false
    end
  end

  describe "reflection" do
    it "knows the associations" do
      comments = Article.reflect_on_association(:comments)
      expect(comments.macro).to eq :has_many
      expect(comments.options).to include(dependent: :destroy)
      expect(comments.klass).to be Comment
      expect(comments.foreign_key).to eq "article_id"
      expect(Comment.reflect_on_association(:article).macro).to eq :belongs_to
      expect(Product.reflect_on_association(:label).macro).to eq :has_one
      expect(Article.reflect_on_association(:authors)).to be_nil
      expect(Article.reflect_on_all_associations(:belongs_to)).to be_empty
    end

    it "knows those the foreign keys give without a declaration" do
      expect(Session.reflect_on_association(:user).macro).to eq :belongs_to
      expect(User.reflect_on_association(:sessions).macro).to eq :has_many
    end

    it "knows the validators" do
      expect(Article.validators_on(:title).map(&:kind)).to contain_exactly(:presence, :uniqueness)
      expect(Article.validators_on(:body).find { |rule| rule.kind == :length }.options).to include(minimum: 10)
      expect(Article.validators_on(:created_at)).to be_empty
    end
  end

  it "plucks one column" do
    create(:article, title: "One")
    expect(Article.pluck(:title)).to eq ["One"]
    expect(Article.where(title: "One").pluck(:id)).to eq [Article.first.id]
    expect(Article.pluck(:id, :title).size).to eq 1
  end

  it "reads a relation as a list" do
    one, two = create_list(:article, 2)
    expect(Article.order(id: :asc).map(&:id)).to eq [one.id, two.id]
    expect(Article.all).to include(one)
    expect(Article.where(id: one.id)).not_to include(two)
    expect(Article.where(id: one.id)).to be_one
    expect(Article.order(id: :asc)[1]).to eq two
    expect(Article.order(id: :asc).second).to eq two
    expect { Article.where(id: 0).first! }.to raise_error(ActiveRecord::RecordNotFound, /Article/)
  end

  it "asks for a row by id or conditions" do
    article = create(:article, title: "One")
    expect(Article.exists?(article.id)).to be true
    expect(Article.exists?(article.id.to_s)).to be true
    expect(Article.exists?(0)).to be false
    expect(Article.exists?(nil)).to be true
    expect(Article.exists?(false)).to be false
    expect(Article.exists?(title: "One")).to be true
    expect(Article.where(title: "Two").exists?(article.id)).to be false
    expect(Article.where(title: "One").exists?).to be true
    expect(Article.exists?).to be true
    expect(Article.exists?(["title = ?", "One"])).to be true
    expect(Article.exists?(["title = ?", "Two"])).to be false
  end

  it "reads and writes a record by name" do
    article = create(:article, title: "One")
    article.update!(title: "Two")
    expect(article.reload[:title]).to eq "Two"
    article["title"] = "Three"
    expect(article.title).to eq "Three"
    expect { article.update!(title: "") }.to raise_error(ActiveRecord::RecordInvalid)
    expect(article).to have_attribute(:title)
  end

  it "dup answers a new record" do
    article = create(:article, title: "One")
    copy = article.dup
    expect(copy).to be_new_record
    expect(copy.title).to eq "One"
    expect(copy).not_to be_valid
    copy.title = "Two"
    expect { copy.save! }.to change(Article, :count).by(1)
    user = User.new
    user.password = "secret"
    expect(user.dup.password).to eq "secret"
  end

  describe "application code" do
    it "adds an error by its type or its text" do
      product = Product.new
      product.refuse_name
      expect(product.errors.added?(:name, :invalid)).to be true
      product.refuse_name_by_type
      expect(product.errors.added?(:name, :blank)).to be true
      product.refuse_name_in_words
      expect(product.errors[:name]).to eq ["is invalid", "can't be blank", "is odd"]
      expect(product.errors.details[:name]).to eq [{ error: :invalid }, { error: :blank }, { error: "is odd" }]
    end

    it "gets none of it" do
      product = Product.new(name: nil).tap(&:valid?)
      expect { product.name_column? }.to raise_error(NoMethodError, /undefined method [`']has_attribute\?' for/)
      expect { Product.ordered? }.to raise_error(NoMethodError, /undefined method [`']reflect_on_association' for/)
      expect(Product.only?([])).to be true
      expect(Product.all).to eq []
    end
  end

  # belong_to(:article).optional would pass on any parent.
  it "asks that a gem still has the method it replaces" do
    expect { Cybertrain::Rails::RSpec::Compatibility.replace(Class.new, :submatcher_passes?, Module.new) }
      .to raise_error(Cybertrain::Rails::InProcess::Error, /has no submatcher_passes\?/)
  end
end
