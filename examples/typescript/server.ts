import express, { type NextFunction, type Request, type Response } from "express";
import ROJSON, { ROJSONError } from "@rojson-org/rojson";
import type { Order } from "./order.ts";

const CONTENT_TYPE = "application/vnd.rojson";
const app = express();
const orders: Order[] = [
  { id: 1, customer: { name: "Kelly" }, total: 59.9 },
  { id: 2, customer: { name: "Lucas" }, total: 12.5 },
];

app.get("/orders", (req, res) => {
  res.vary("Accept");
  if (req.get("Accept")?.includes(CONTENT_TYPE)) {
    res.type(CONTENT_TYPE).send(Buffer.from(ROJSON.stringify(orders)));
  } else {
    res.json(orders);
  }
});

app.post("/orders", express.raw({ type: CONTENT_TYPE, limit: "10mb" }), (req, res) => {
  const received = ROJSON.parse<Order[]>(req.body, null, { maxValues: 1_000_000, maxBytes: 50_000_000 });
  if (!Array.isArray(received)) throw new ROJSONError("expected a list of orders");
  res.type(CONTENT_TYPE).send(Buffer.from(ROJSON.stringify({ received: received.length })));
});

app.use((error: Error & { status?: number }, _req: Request, res: Response, _next: NextFunction) => {
  const status = error instanceof ROJSONError ? 400 : (error.status ?? 500);
  if (status >= 500) console.error(error);
  res.status(status).json({ error: status < 500 ? error.message : "internal error" });
});

app.listen(8000);
