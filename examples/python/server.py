import rojson
from fastapi import FastAPI, HTTPException, Request, Response

CONTENT_TYPE = "application/vnd.rojson"
MAX_SIZE = 10 << 20
app = FastAPI()
orders = [
    {"id": 1, "customer": {"name": "Kelly"}, "total": 59.9},
    {"id": 2, "customer": {"name": "Lucas"}, "total": 12.5},
]


@app.get("/orders")
def list_orders(request: Request, response: Response):
    if CONTENT_TYPE in request.headers.get("accept", ""):
        return Response(rojson.dumps(orders), media_type=CONTENT_TYPE, headers={"Vary": "Accept"})
    response.headers["Vary"] = "Accept"
    return orders


async def read_body(request: Request) -> bytes:
    body = bytearray()
    async for chunk in request.stream():
        body += chunk
        if len(body) > MAX_SIZE:
            raise HTTPException(413, "content above 10 MB")
    return bytes(body)


@app.post("/orders")
async def receive_orders(request: Request):
    body = await read_body(request)
    try:
        received = rojson.loads(body, max_values=1_000_000, max_bytes=50_000_000)
    except rojson.ROJSONDecodeError:
        raise HTTPException(400, "invalid content") from None
    if not isinstance(received, list):
        raise HTTPException(400, "expected a list of orders")
    return Response(rojson.dumps({"received": len(received)}), media_type=CONTENT_TYPE)
