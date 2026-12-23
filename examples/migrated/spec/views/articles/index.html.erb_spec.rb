require 'rails_helper'

RSpec.describe "articles/index", type: :view do
  before(:each) do
    assign(:articles, [
      Article.create!(
        title: "Title",
        body: "MyText",
        status: "draft",
        views: 2
      ),
      Article.create!(
        title: "Title",
        body: "MyText",
        status: "draft",
        views: 2
      )
    ])
  end

  it "renders a list of articles" do
    render
    cell_selector = 'div>div>div'
    assert_select cell_selector, text: Regexp.new("Title".to_s), count: 2
    assert_select cell_selector, text: Regexp.new("MyText".to_s), count: 2
    assert_select cell_selector, text: Regexp.new("Draft".to_s), count: 2
    assert_select cell_selector, text: Regexp.new(2.to_s), count: 2
  end
end
