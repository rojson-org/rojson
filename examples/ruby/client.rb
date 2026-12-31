require "net/http"
require "rojson"

ORDERS_URL = URI("http://localhost:8000/orders")
CONTENT_TYPE = ROJSON::CONTENT_TYPE

response = Net::HTTP.get_response(ORDERS_URL, { "Accept" => CONTENT_TYPE })
response.value
orders = ROJSON.parse(response.body)
puts orders[0]["customer"]["name"]

response = Net::HTTP.post(ORDERS_URL, ROJSON.generate(orders), { "Content-Type" => CONTENT_TYPE })
response.value
puts ROJSON.parse(response.body)["received"]
