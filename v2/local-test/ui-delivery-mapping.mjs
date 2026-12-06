// Runs the UI's own delivery mapping (src/UI/src/deliveryQueue.js) against a real
// GET /meal-api/v2/delivery/getPendingOrder response read from stdin. No dependencies.
// Usage: curl -s .../getPendingOrder -H "Authorization: Bearer <agent token>" | node local-test/ui-delivery-mapping.mjs <agent email>
// Prints PASS/FAIL lines; exit code 1 on any failure.
import { mapDeliveryQueue, toDeliveryCard, formatEta } from "../src/UI/src/deliveryQueue.js";

const me = process.argv[2] || "";
let raw = "";
for await (const chunk of process.stdin) raw += chunk;

let pass = 0, fail = 0;
const ok = (cond, label) => { if (cond) { pass++; console.log(`  PASS ui mapping: ${label}`); } else { fail++; console.log(`  FAIL ui mapping: ${label}`); } };

let data;
try { data = JSON.parse(raw); } catch { data = null; }
ok(data && Array.isArray(data.pendingOrder), "response has a pendingOrder array");

const cards = mapDeliveryQueue(data, me);
ok(cards.length === (data?.pendingOrder?.length ?? -1) && cards.length === data?.count, `one card per delivery (${cards.length}, count ${data?.count})`);
ok(cards.length > 0, "at least one delivery to check");

const keys = ["id", "address", "eta", "totalPrice", "payOnDelivery", "delivered", "assignedTo", "mine", "canAccept", "canComplete"];
ok(cards.every(c => keys.every(k => k in c) && Object.values(c).every(v => v !== undefined)), "every card has every field, none undefined");
ok(cards.every(c => /^[a-f0-9]{24}$/.test(c.id)), "card id is the delivery _id (24 hex)");
ok(cards.every((c, i) => c.id === String(data.pendingOrder[i]._id)), "card id equals the delivery _id, not an order id");
ok(cards.every(c => typeof c.address === "string" && c.address.length > 0), "address is a non-empty string");
ok(cards.every(c => Number.isFinite(c.totalPrice) && c.totalPrice >= 0), "totalPrice is a number >= 0");
ok(cards.every((c, i) => c.totalPrice === Number(data.pendingOrder[i].Order.totalPrice)), "totalPrice comes from Order.totalPrice");
ok(cards.every(c => typeof formatEta(c.eta) === "string" && formatEta(c.eta).length > 0), "estimated time formats to text");
ok(cards.every(c => c.canAccept === !c.assignedTo), "Accept only for unassigned deliveries");
ok(cards.every(c => !c.canComplete || (c.assignedTo && c.mine)), "Complete only for deliveries assigned to the signed-in agent");
ok(cards.some(c => c.mine && c.canComplete), `at least one delivery assigned to ${me || "(no email given)"} shows Complete`);
ok(cards.every(c => !("food" in c) && !("user" in c) && !("status" in c)), "cards have no food, user or status fields");

// edge cases the UI may meet
ok(Array.isArray(mapDeliveryQueue(undefined)) && mapDeliveryQueue(undefined).length === 0, "undefined response -> empty list");
ok(mapDeliveryQueue({ orders: [{}] }).length === 0, "old shape {orders} -> empty list (no crash)");
const bare = toDeliveryCard({ _id: "x" }, me);
ok(bare.totalPrice === 0 && bare.canAccept === true && bare.assignedTo === null, "delivery without Order -> safe defaults");
ok(toDeliveryCard({ _id: "x", Order: { isAssigned: true, assignedTo: "none" } }).canAccept === true, "assignedTo 'none' counts as unassigned");

console.log(`  ui mapping: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
