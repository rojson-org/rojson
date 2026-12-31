require "json"
require "rojson"
require "sinatra/base"

class Shop < Sinatra::Base
  CONTENT_TYPE = ROJSON::CONTENT_TYPE
  MAX_SIZE = 10 << 20
  ORDERS = [
    { id: 1, customer: { name: "Kelly" }, total: 59.9 },
    { id: 2, customer: { name: "Lucas" }, total: 12.5 }
  ].freeze

  get "/orders" do
    headers "Vary" => "Accept"
    if request.env["HTTP_ACCEPT"].to_s.include?(CONTENT_TYPE)
      content_type CONTENT_TYPE
      ROJSON.generate(ORDERS)
    else
      content_type :json
      JSON.generate(ORDERS)
    end
  end

  post "/orders" do
    body = request.body&.read(MAX_SIZE + 1).to_s
    halt 413, "content above 10 MB" if body.bytesize > MAX_SIZE

    begin
      received = ROJSON.parse(body, max_values: 1_000_000, max_bytes: 50_000_000)
    rescue ROJSON::ParserError
      halt 400, "invalid content"
    end
    halt 400, "expected a list of orders" unless received.is_a?(Array)

    content_type CONTENT_TYPE
    ROJSON.generate({ received: received.size })
  end
end
