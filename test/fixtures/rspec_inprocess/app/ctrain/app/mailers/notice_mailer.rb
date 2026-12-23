class NoticeMailer < Cybertrain::Mailer::Base
  default from: "shop@example.com"

  def sold(address)
    @address = address
    attachments["list.csv"] = "a,b\n"
    mail(to: address, subject: "Sold", cc: "cc@example.com")
  end
end
