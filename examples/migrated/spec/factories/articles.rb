FactoryBot.define do
  factory :article do
    sequence(:title) { |n| "Article #{n}" }
    body { "MyText" }

    trait :published do
      status { "published" }
      published_on { Date.new(2026, 12, 1) }
    end

    trait :with_comments do
      transient { comments_count { 2 } }

      after(:create) do |article, evaluator|
        create_list(:comment, evaluator.comments_count, article: article)
      end
    end
  end
end
