// Maps GET /meal-api/v2/delivery/getPendingOrder ({ msg, count, pendingOrder }) to the delivery cards.
// Plain JS (no JSX, no import.meta) so local-test/ui-delivery-mapping.mjs can import it with node.
//
// The API returns only these fields per delivery:
//   _id, Address, EstimatedDeliveryTime, PaymentOnDelivery, Delivered, DeliveredBy,
//   Order.{ totalPrice, isAssigned, assignedTo }
// _id is the DELIVERY id: acceptOrder/:id and deliveryComplete/:id take this id, not an order id.

const UNASSIGNED = "none";

// One delivery -> what the card shows. `me` is the signed-in agent's email (to show "you" and the right button).
export function toDeliveryCard(d, me) {
  const order = (d && typeof d.Order === "object" && d.Order) || {};
  const assignedTo = order.isAssigned && order.assignedTo && order.assignedTo !== UNASSIGNED ? String(order.assignedTo) : null;
  const mine = !!(assignedTo && me && assignedTo.toLowerCase() === String(me).toLowerCase());
  return {
    id: d && d._id ? String(d._id) : "",
    address: (d && d.Address) || "",
    eta: (d && d.EstimatedDeliveryTime) || null,
    totalPrice: Number(order.totalPrice) || 0,
    payOnDelivery: !!(d && d.PaymentOnDelivery),
    delivered: !!(d && d.Delivered),
    assignedTo,                       // null when nobody has accepted it
    mine,                             // accepted by the signed-in agent
    canAccept: !assignedTo,           // anyone may accept an unassigned delivery
    canComplete: mine,                // only the assigned agent may complete it
  };
}

// Whole response -> list of cards. Anything unexpected becomes an empty list.
export function mapDeliveryQueue(data, me) {
  const list = data && Array.isArray(data.pendingOrder) ? data.pendingOrder : [];
  return list.map(d => toDeliveryCard(d, me));
}

// "2026-12-06T15:30:00.000Z" -> local date and time; anything unparsable is shown as it came.
export function formatEta(eta) {
  if (!eta) return "";
  const t = new Date(eta);
  return Number.isNaN(t.getTime()) ? String(eta) : t.toLocaleString();
}
