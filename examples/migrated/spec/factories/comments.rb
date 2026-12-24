FactoryBot.define do
  factory :comment do
    article
    author { "Ann" }
    body { "Well said" }
  end
end
