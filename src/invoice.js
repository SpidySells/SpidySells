// The customer's invoice as a real PDF file, built from the saved order.
import { spidySellsLogo } from './spidy-logo.js';
import { indiaDateTime } from './india-date.js';
import { invoiceStamp, paymentLabel, paymentMethodLabel } from './order-rules.js';
import { H, M, W, buildPdf, font, itemParts, loadPdfFonts, money, wrap } from './pdf-kit.js';

const pretty = text => String(text || '').replaceAll('_', ' ').replace(/\b\w/g, letter => letter.toUpperCase());
const loadLogo = () => new Promise(resolve => { const image = new Image(); image.onload = () => resolve(image); image.onerror = () => resolve(null); image.src = spidySellsLogo; });

function drawInvoice(order, logo) {
  const pages = [], right = W - M, inner = right - M;
  let ctx, y;
  const write = (text, x, top, size, weight = 400, color = '#1d1518', align = 'left') => { ctx.font = font(size, weight); ctx.fillStyle = color; ctx.textAlign = align; ctx.fillText(text, x, top + size); };
  const rule = (top, color = '#d9cdbd', height = 2) => { ctx.fillStyle = color; ctx.fillRect(M, top, inner, height); };
  const columns = { size: 800, qty: 1010, unit: 1290, total: right };
  const tableHead = () => {
    ctx.fillStyle = '#f6efe4'; ctx.fillRect(M, y, inner, 58);
    write('Product', M + 18, y + 14, 25, 700); write('Size', columns.size, y + 14, 25, 700);
    write('Qty', columns.qty, y + 14, 25, 700, undefined, 'right'); write('Unit price', columns.unit, y + 14, 25, 700, undefined, 'right'); write('Amount', columns.total - 18, y + 14, 25, 700, undefined, 'right');
    y += 80;
  };
  const newPage = () => {
    const canvas = document.createElement('canvas');
    canvas.width = W; canvas.height = H; ctx = canvas.getContext('2d');
    ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, W, H);
    pages.push({ canvas, ctx, links: [] }); y = M;
  };
  newPage();
  if (logo) ctx.drawImage(logo, M, y, 170, 170);
  write('SPIDY SELLS', M + 200, y + 14, 54, 700, '#a91e3b');
  write('Good food · Great mood', M + 200, y + 82, 27, 400, '#5d5156');
  write('WhatsApp 8910882074', M + 200, y + 122, 27, 400, '#5d5156');
  const stamp = invoiceStamp(order);
  ctx.font = font(62, 700); const stampWidth = ctx.measureText(stamp.text).width + 72;
  ctx.fillStyle = stamp.color; ctx.fillRect(right - stampWidth, y + 6, stampWidth, 108);
  write(stamp.text, right - stampWidth / 2, y + 26, 62, 700, '#fff', 'center');
  if (stamp.note) write(stamp.note, right, y + 128, 27, 700, stamp.color, 'right');
  y += 206; rule(y, '#a91e3b', 5); y += 34;
  write('INVOICE', M, y, 44, 700); y += 84;

  const details = [
    ['Order ID', order.order_reference], ['Order date', `${indiaDateTime(order.created_at)} IST`], ['Customer', order.customer_name], ['Phone', order.customer_phone],
    ['Order type', `${order.order_type === 'TAKEAWAY' ? 'Takeaway' : 'Delivery'}${order.is_bulk ? ' · Event bulk order' : ''}`],
    ['Branch', [order.branch_name, order.branch_address].filter(Boolean).join(', ')],
    ...(order.delivery_address ? [['Deliver to', order.delivery_address]] : []),
    ['Payment method', paymentMethodLabel(order)], ['Payment status', paymentLabel(order)], ['Order status', pretty(order.status)]
  ];
  for (const [label, value] of details) {
    ctx.font = font(29, 500); const lines = wrap(ctx, value || '—', inner - 300);
    write(label, M, y, 27, 400, '#5d5156');
    for (const line of lines) { write(line, M + 300, y, 29, 500); y += 40; }
    y += 8;
  }
  y += 26; tableHead();
  for (const item of order.items || []) {
    const { product, size } = itemParts(item);
    ctx.font = font(28, 500); const lines = wrap(ctx, product, columns.size - M - 50), height = lines.length * 38 + 26;
    if (y + height > H - M - 60) { newPage(); tableHead(); }
    write(size || '—', columns.size, y, 28); write(String(item.quantity), columns.qty, y, 28, 500, undefined, 'right');
    write(money(item.unit_price), columns.unit, y, 28, 400, undefined, 'right'); write(money(item.line_total), columns.total - 18, y, 28, 500, undefined, 'right');
    lines.forEach((line, index) => write(line, M + 18, y + index * 38, 28, 500));
    y += height; rule(y - 14);
  }
  if (y + 330 > H - M) newPage();
  y += 18;
  const sum = (label, value, big) => { write(label, 1000, y, big ? 38 : 29, big ? 700 : 400); write(value, right - 18, y, big ? 38 : 29, 700, undefined, 'right'); y += big ? 66 : 48; };
  sum('Subtotal', money(order.subtotal));
  if (order.order_type !== 'TAKEAWAY') sum(`Delivery${Number(order.delivery_distance_km) ? ` (${Number(order.delivery_distance_km).toFixed(1)} km)` : ''}`, money(order.delivery_charge));
  ctx.fillStyle = '#1d1518'; ctx.fillRect(1000, y + 2, right - 1000, 3); y += 22;
  sum('Grand total', money(order.total), true);
  write('Thank you for choosing Spidy Sells!', M, y + 20, 29, 700);
  pages.forEach((page, index) => { ctx = page.ctx; write(`${order.order_reference} · Page ${index + 1} of ${pages.length}`, right, H - M + 6, 21, 400, '#5d5156', 'right'); });
  return pages;
}

export async function makeInvoice(order) {
  const [logo] = await Promise.all([loadLogo(), loadPdfFonts()]);
  return new File([buildPdf(drawInvoice(order, logo))], `Spidy-Sells-Invoice-${order.order_reference}.pdf`, { type: 'application/pdf' });
}
