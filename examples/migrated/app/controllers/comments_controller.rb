class CommentsController < ApplicationController
  before_action :set_article

  # POST /articles/1/comments
  def create
    @comment = @article.comments.new(comment_params)

    if @comment.save
      redirect_to @article, notice: "Comment was successfully created."
    else
      render "articles/show", status: :unprocessable_content
    end
  end

  # DELETE /articles/1/comments/1
  def destroy
    @article.comments.find(params.expect(:id)).destroy!
    redirect_to @article, notice: "Comment was successfully destroyed.", status: :see_other
  end

  private
    def set_article
      @article = Article.find(params.expect(:article_id))
    end

    def comment_params
      params.expect(comment: [ :author, :body ])
    end
end
