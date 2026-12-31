import ROJSON from "@rojson-org/rojson";
import type { Order } from "./order.ts";

const ORDERS_URL = "http://localhost:8000/orders";
const CONTENT_TYPE = "application/vnd.rojson";

const response = await fetch(ORDERS_URL, { headers: { Accept: CONTENT_TYPE } });
if (!response.ok) throw new Error(`response ${response.status}`);
const orders = ROJSON.parse<Order[]>(await response.arrayBuffer());
console.log(orders[0]?.customer.name);

const receipt = await fetch(ORDERS_URL, {
  method: "POST",
  headers: { "Content-Type": CONTENT_TYPE },
  body: ROJSON.stringify(orders),
});
if (!receipt.ok) throw new Error(`response ${receipt.status}`);
const { received } = ROJSON.parse<{ received: number }>(await receipt.arrayBuffer());
console.log(received);
