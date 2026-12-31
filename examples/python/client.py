import httpx
import rojson

URL = "http://localhost:8000/orders"
CONTENT_TYPE = "application/vnd.rojson"

response = httpx.get(URL, headers={"Accept": CONTENT_TYPE})
response.raise_for_status()
orders = rojson.loads(response.content)
print(orders[0]["customer"]["name"])

response = httpx.post(URL, content=rojson.dumps(orders), headers={"Content-Type": CONTENT_TYPE})
response.raise_for_status()
print(rojson.loads(response.content)["received"])
