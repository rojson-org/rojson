class OrdersController < ActionController::API
  CONTENT_TYPE = ROJSON::CONTENT_TYPE
  MAX_SIZE = 10 << 20
  ORDERS = [
    { id: 1, customer: { name: "Kelly" }, total: 59.9 },
    { id: 2, customer: { name: "Lucas" }, total: 12.5 }
  ].freeze

  rescue_from ROJSON::ParserError do
    render plain: "invalid content", status: 400
  end

  def index
    response.headers["Vary"] = "Accept"
    if request.headers["Accept"].to_s.include?(CONTENT_TYPE)
      send_data ROJSON.generate(ORDERS), type: CONTENT_TYPE, disposition: nil
    else
      render json: ORDERS
    end
  end

  def create
    body = request.body.read(MAX_SIZE + 1).to_s
    return render plain: "content above 10 MB", status: 413 if body.bytesize > MAX_SIZE

    received = ROJSON.parse(body, max_values: 1_000_000, max_bytes: 50_000_000)
    return render plain: "expected a list of orders", status: 400 unless received.is_a?(Array)

    send_data ROJSON.generate({ received: received.size }), type: CONTENT_TYPE, disposition: nil
  end
end

Rails.application.routes.draw do
  resources :orders, only: %i[index create]
end
