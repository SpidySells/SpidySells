// Builds the daily orders Excel file from the rows returned by the admin_export_orders database function.
const pretty = value => String(value ?? '').replaceAll('_', ' ').replace(/\b\w/g, letter => letter.toUpperCase());
const money = value => (value === null || value === undefined ? null : Number(value));

// Sizes are stored as part of the item name, e.g. "Classic Tiramisu (200 ml)".
function splitVariant(name) {
  const match = String(name || '').match(/^(.*) \((\d+ ml)\)$/);
  return match ? { product: match[1], variant: match[2] } : { product: String(name || ''), variant: '' };
}

const itemLine = item => {
  const { product, variant } = splitVariant(item.name);
  return `${product}${variant ? ` (${variant})` : ''} × ${item.quantity} @ ₹${Number(item.unit_price)} = ₹${Number(item.line_total)}`;
};

const paymentLabel = method => (method === 'online' ? 'Online (Razorpay)' : method === 'cash_on_pickup' ? 'Pay at takeaway' : pretty(method));

const locationTypes = { gps: 'Shared by device', pin: 'Map pin', address: 'Approximate, from address' };

const text = (header, width, get, wrap = false) => ({ header, width, get, type: String, wrap });
const amount = (header, get) => ({ header, width: 14, get, type: Number, format: '#,##0.00' });

const orderColumns = [
  text('Order ID', 16, o => o.order_reference),
  text('Order date (IST)', 14, o => o.placed_at_ist.slice(0, 10)),
  text('Order time (IST)', 14, o => o.placed_at_ist.slice(11)),
  text('Customer name', 24, o => o.customer_name),
  text('Phone', 18, o => o.customer_phone),
  text('Email', 16, () => 'Not collected'),
  text('Pickup or delivery', 16, o => (o.order_type === 'TAKEAWAY' ? 'Pickup' : 'Delivery')),
  text('Branch', 16, o => o.branch),
  text('Delivery address', 40, o => o.delivery_address, true),
  text('House / building', 20, o => o.delivery_house, true),
  text('Street, area, city', 32, o => o.delivery_area, true),
  text('Landmark / instructions', 28, o => o.delivery_landmark, true),
  text('PIN code', 10, o => o.delivery_pincode),
  { header: 'Latitude', width: 12, get: o => money(o.delivery_latitude), type: Number, format: '0.000000' },
  { header: 'Longitude', width: 12, get: o => money(o.delivery_longitude), type: Number, format: '0.000000' },
  text('Location type', 24, o => locationTypes[o.delivery_location_source]),
  text('Google Maps link', 44, o => (o.delivery_latitude == null ? '' : `https://www.google.com/maps/search/?api=1&query=${Number(o.delivery_latitude)},${Number(o.delivery_longitude)}`)),
  { header: 'Delivery distance (km)', width: 14, get: o => money(o.delivery_distance_km), type: Number, format: '0.0' },
  text('Products ordered', 52, o => o.items.map(itemLine).join('\n'), true),
  { header: 'Total quantity', width: 10, get: o => o.items.reduce((sum, item) => sum + Number(item.quantity), 0), type: Number, format: '0' },
  amount('Subtotal (₹)', o => money(o.subtotal)),
  amount('Delivery charge (₹)', o => money(o.delivery_charge)),
  amount('Discount (₹)', () => 0),
  amount('Final amount (₹)', o => money(o.total)),
  text('Payment method', 20, o => paymentLabel(o.payment_method)),
  text('Payment status', 14, o => pretty(o.payment_status)),
  text('Order status', 18, o => pretty(o.status)),
  text('Razorpay payment ID', 24, o => o.razorpay_payment_id),
  text('Customer notes', 40, o => o.notes, true)
];

const itemColumns = [
  text('Order ID', 16, r => r.order.order_reference),
  text('Order time (IST)', 20, r => r.order.placed_at_ist),
  text('Customer name', 24, r => r.order.customer_name),
  text('Branch', 16, r => r.order.branch),
  text('Product', 28, r => splitVariant(r.item.name).product),
  text('Variant', 12, r => splitVariant(r.item.name).variant),
  { header: 'Quantity', width: 10, get: r => Number(r.item.quantity), type: Number, format: '0' },
  amount('Item price (₹)', r => money(r.item.unit_price)),
  amount('Item total (₹)', r => money(r.item.line_total)),
  text('Order status', 18, r => pretty(r.order.status)),
  text('Payment status', 14, r => pretty(r.order.payment_status))
];

function toSheet(sheet, columns, rows) {
  const header = columns.map(column => ({ value: column.header, type: String, fontWeight: 'bold', backgroundColor: '#F1E4D0', wrap: true, alignVertical: 'top' }));
  const body = rows.map(row => columns.map(column => {
    const value = column.get(row);
    if (value === null || value === undefined || value === '') return null;
    // Text stays text, so phone numbers keep their digits and nothing runs as a formula.
    return column.type === Number
      ? { value, type: Number, format: column.format, alignVertical: 'top' }
      : { value: String(value), type: String, wrap: column.wrap, alignVertical: 'top' };
  }));
  return { sheet, data: [header, ...body], columns: columns.map(({ width }) => ({ width })), stickyRowsCount: 1 };
}

export async function downloadOrdersFile(orders, date) {
  const { default: writeExcelFile } = await import('write-excel-file/browser');
  const items = orders.flatMap(order => order.items.map(item => ({ order, item })));
  await writeExcelFile([
    toSheet('Orders', orderColumns, orders),
    toSheet('Items', itemColumns, items)
  ]).toFile(`spidy-sells-orders-${date}.xlsx`);
}
