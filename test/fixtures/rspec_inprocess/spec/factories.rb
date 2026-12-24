FactoryBot.define do
  factory :article do
    sequence(:title) { |n| "Article #{n}" }
    body { "a body long enough" }

    trait(:short) { body { "short" } }
    trait(:commented) { after(:create) { |article| create_list(:comment, 2, article: article) } }
  end

  factory :comment do
    article
    commenter { "Ann" }
    body { "first" }
  end

  factory :user do
    sequence(:email_address) { |n| "user#{n}@example.com" }
    password { "correct horse" }
  end

  factory :product do
    sequence(:name) { |n| "Product #{n}" }
    status { "draft" }
    quantity { 1 }
  end
end
