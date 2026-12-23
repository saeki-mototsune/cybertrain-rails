require 'rails_helper'

RSpec.describe "Comments", type: :request do
  let(:article) { create(:article, title: "Hello") }

  describe "POST /articles/:article_id/comments" do
    it "adds a comment" do
      expect {
        post article_comments_path(article), params: { comment: { author: "Bob", body: "Nice" } }
      }.to change(article.comments, :count).by(1)
      expect(response).to redirect_to(article)
      follow_redirect!
      expect(response.body).to include("Comment was successfully created.", "Bob")
    end

    it "shows what is missing" do
      post article_comments_path(article), params: { comment: { author: "", body: "Nice" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Author can&#39;t be blank")
      expect(Comment.count).to eq(0)
    end

    it "answers 404 for a missing article" do
      post "/articles/0/comments", params: { comment: { author: "Bob", body: "Nice" } }
      expect(response).to have_http_status(:not_found)
    end

    it "answers 400 without a comment" do
      post article_comments_path(article)
      expect(response).to have_http_status(:bad_request)
    end
  end

  describe "DELETE /articles/:article_id/comments/:id" do
    it "deletes a comment" do
      comment = create(:comment, article: article)
      delete article_comment_path(article, comment)
      expect(response).to redirect_to(article_path(article))
      expect(Comment.exists?(comment.id)).to be(false)
    end

    it "does not delete another article's comment" do
      comment = create(:comment)
      delete article_comment_path(article, comment)
      expect(response).to have_http_status(:not_found)
      expect(Comment.count).to eq(1)
    end
  end
end
