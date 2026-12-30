// Printable list of the delivery orders for one day.
import { dayLabel, indiaDateTime } from './india-date.js';
import { H, M, W, buildPdf, font, itemParts, loadPdfFonts, money, saveFile, wrap } from './pdf-kit.js';


const isPaid = order => order.payment_status === 'paid';

export function summarise(orders) {
  const sum = pick => orders.reduce((total, order) => total + Number(pick(order) || 0), 0);
  const units = new Map();
  for (const order of orders) for (const item of order.order_items || []) {
    const { product, size } = itemParts(item), key = [product, size].filter(Boolean).join(' · ');
    units.set(key, (units.get(key) || 0) + Number(item.quantity));
  }
  const total = sum(order => order.total), paid = sum(order => (isPaid(order) ? order.total : 0));
  return { count: orders.length, units: [...units], items: sum(order => order.subtotal), delivery: sum(order => order.delivery_charge), total, paid, unpaid: total - paid, bulk: orders.filter(order => order.is_bulk).length };
}

function drawPages(orders, date) {
  const pages = [];
  let ctx, y;
  const inner = W - 2 * M;
  const write = (text, x, top, size, weight, color = '#1d1518', align = 'left') => { ctx.font = font(size, weight); ctx.fillStyle = color; ctx.textAlign = align; ctx.fillText(text, x, top + size); };
  const rule = (top, color = '#d9cdbd', height = 2) => { ctx.fillStyle = color; ctx.fillRect(M, top, inner, height); };
  const newPage = () => {
    const canvas = document.createElement('canvas');
    canvas.width = W; canvas.height = H;
    ctx = canvas.getContext('2d');
    ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, W, H);
    pages.push({ canvas, ctx, links: [] });
    write('SPIDY SELLS · DELIVERY LIST', M, M - 10, 25, 700, '#a91e3b');
    write(dayLabel(date), M, M + 28, 47, 700);
    y = M + 100; rule(y, '#a91e3b', 4); y += 28;
  };
  newPage();

  const s = summarise(orders);
  const cells = [['Total orders', String(s.count)], ['Items', money(s.items)], ['Delivery charges', money(s.delivery)], ['Order total', money(s.total)], ['Paid online', money(s.paid)], ['Not paid', money(s.unpaid)]];
  const cell = inner / cells.length;
  cells.forEach(([label, value], index) => { write(label, M + index * cell, y, 23, 400, '#5d5156'); write(value, M + index * cell, y + 32, 34, 700, label === 'Not paid' && s.unpaid ? '#b3132f' : undefined); });
  y += 96;
  ctx.font = font(26, 500);
  for (const line of wrap(ctx, `To prepare: ${[...s.units.map(([name, count]) => `${name} × ${count}`), ...(s.bulk ? [`Bulk orders: ${s.bulk}`] : [])].map(entry => entry.replaceAll(' ', '\u00a0')).join('  |  ')}`, inner)) { write(line, M, y, 26, 500); y += 37; }
  y += 16; rule(y); y += 26;

  const left = M + 62, leftWidth = 690, itemsX = 890, right = W - M;
  orders.forEach((order, index) => {
    const layout = () => {
      ctx.font = font(34, 700); const name = wrap(ctx, order.customer_name, leftWidth);
      ctx.font = font(27); const address = wrap(ctx, order.delivery_address, leftWidth);
      const notes = order.notes ? wrap(ctx, `Note: ${order.notes}`, leftWidth) : [];
      ctx.font = font(27, 500);
      const items = (order.order_items || []).map(item => { const { product, size } = itemParts(item); return { lines: wrap(ctx, `${product}${size ? ` – ${size}` : ''}  × ${item.quantity}`, right - itemsX - 150), price: money(item.line_total) }; });
      const leftHeight = name.length * 44 + 46 + address.length * 37 + (order.delivery_latitude == null ? 0 : 42) + notes.length * 37;
      const rightHeight = 40 + items.reduce((height, item) => height + item.lines.length * 37 + 7, 0) + 14 + 38 + 46 + 40;
      return { name, address, notes, items, height: Math.max(leftHeight, rightHeight) + 34 };
    };
    const block = layout();
    if (y + block.height > H - M - 40) newPage();
    const { links } = pages.at(-1), top = y;
    write(String(index + 1), M, top, 34, 700, '#a91e3b');
    let ly = top;
    for (const line of block.name) { write(line, left, ly, 34, 700); ly += 44; }
    write(order.customer_phone, left, ly, 30, 700);
    links.push({ x: left, y: ly, w: ctx.measureText(order.customer_phone).width, h: 40, url: `tel:${String(order.customer_phone).replace(/[^\d+]/g, '')}` });
    ly += 46;
    for (const line of block.address) { write(line, left, ly, 27, 400); ly += 37; }
    if (order.delivery_latitude != null) {
      const label = 'Open location in Google Maps';
      write(label, left, ly + 2, 25, 500, '#1a56a8');
      links.push({ x: left, y: ly, w: ctx.measureText(label).width, h: 38, url: `https://www.google.com/maps/search/?api=1&query=${Number(order.delivery_latitude)},${Number(order.delivery_longitude)}` });
      ly += 42;
    }
    for (const line of block.notes) { write(line, left, ly, 27, 700); ly += 37; }

    let ry = top;
    write(`${order.order_reference}${order.is_bulk ? ' · BULK ORDER' : ''}`, itemsX, ry, 25, 700, order.is_bulk ? '#a91e3b' : '#5d5156'); ry += 40;
    for (const item of block.items) {
      write(item.price, right, ry, 27, 500, undefined, 'right');
      for (const line of item.lines) { write(line, itemsX, ry, 27, 500); ry += 37; }
      ry += 7;
    }
    ctx.fillStyle = '#d9cdbd'; ctx.fillRect(itemsX, ry + 2, right - itemsX, 2); ry += 14;
    write('Delivery charge', itemsX, ry, 26, 400); write(money(order.delivery_charge), right, ry, 26, 400, undefined, 'right'); ry += 38;
    write('Order total', itemsX, ry, 31, 700); write(money(order.total), right, ry, 31, 700, undefined, 'right'); ry += 46;
    write(isPaid(order) ? 'Paid online' : 'NOT PAID', itemsX, ry, 26, 700, isPaid(order) ? '#1d6b3a' : '#b3132f');
    y = top + block.height; rule(y - 14); y += 12;
  });
  pages.forEach((page, index) => {
    ctx = page.ctx;
    write(`Prepared ${indiaDateTime(Date.now())} IST`, M, H - M + 6, 21, 400, '#5d5156');
    write(`Page ${index + 1} of ${pages.length}`, W - M, H - M + 6, 21, 400, '#5d5156', 'right');
  });
  return pages;
}

export async function downloadDeliveryPdf(orders, date) {
  await loadPdfFonts();
  saveFile(buildPdf(drawPages(orders, date)), `spidy-sells-deliveries-${date}.pdf`);
}
