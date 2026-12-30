// What staff can do with an order. The database enforces the same rules.
const closed = ['cancelled', 'not_converted'];
const steps = {
  TAKEAWAY: ['pending', 'confirmed', 'preparing', 'ready_for_pickup', 'completed'],
  'ONLINE DELIVERY': ['pending', 'confirmed', 'preparing', 'out_for_delivery', 'completed']
};

export const isClosed = order => closed.includes(order.status);

export function statusChoices(order) {
  let choices = [...(steps[order.order_type] || steps.TAKEAWAY), 'cancelled', 'not_converted', 'whatsapp_initiated'];
  if (order.payment_status === 'paid') choices = choices.filter(status => !closed.includes(status));
  if (order.payment_status === 'refunded') choices = ['completed', 'cancelled'];
  return choices.includes(order.status) ? choices : [order.status, ...choices];
}

// One plain label for the invoice, the dashboard and customer profiles.
export function paymentLabel(order) {
  if (order.payment_status === 'refunded') return 'Refunded';
  if (order.payment_status === 'paid') return 'Paid';
  if (order.payment_status === 'failed') return 'Payment failed';
  if (order.payment_status === 'expired') return 'Payment not completed';
  return 'Unpaid';
}

export function invoiceStamp(order) {
  if (isClosed(order)) return { text: 'CANCELLED', note: paymentLabel(order), color: '#4a4246' };
  if (order.payment_status === 'refunded') return { text: 'REFUNDED', note: '', color: '#4a4246' };
  if (order.payment_status === 'paid') return { text: 'PAID', note: '', color: '#1d6b3a' };
  return { text: 'UNPAID', note: order.payment_method === 'cash_on_pickup' ? 'Pay at takeaway' : paymentLabel(order), color: '#b3132f' };
}

export const paymentMethodLabel = order => order.payment_method === 'online' ? 'Online (Razorpay)' : order.payment_method === 'cash_on_pickup' ? 'Pay at takeaway' : 'Not specified';
