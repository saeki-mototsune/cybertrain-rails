class CommentsController < ApplicationController
  before_action :set_article

  # POST /articles/1/comments
  def create
    @comment = Comment.new(comment_params)
    @comment.article_id = @article.id

    if @comment.save
      flash[:notice] = "Comment was successfully created."
      redirect_to article_path(@article), status: :see_other
    else
      render :create, status: :unprocessable_content
    end
  end

  # DELETE /articles/1/comments/1
  def destroy
    @article.comments.find(params[:id]).destroy
    flash[:notice] = "Comment was successfully destroyed."
    redirect_to article_path(@article), status: :see_other
  end

  private

  def set_article
    @article = Article.find(params[:article_id])
  end

  def comment_params
    params.expect(comment: [:author, :body])
  end
end
