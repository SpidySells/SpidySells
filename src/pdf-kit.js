// Shared by the delivery list and the customer invoice.
// Pages are drawn with the browser's own text engine, so ₹ and names in Bengali or Hindi print correctly.
export const W = 1654, H = 2339, M = 84; // A4 at 200 dpi
const PT = 595.28 / W;
export const font = (size, weight = 400) => `${weight} ${size}px "DM Sans", "Noto Sans", "Noto Sans Bengali", "Noto Sans Devanagari", system-ui, sans-serif`;
export const money = value => `₹${Number(value || 0).toLocaleString('en-IN', { maximumFractionDigits: 2 })}`;
// Sizes are stored in the item name, e.g. "Classic Tiramisu (200 ml)".
export function itemParts(item) {
  const match = String(item.product_name_snapshot || '').match(/^(.*) \((\d+) ml\)$/);
  if (match) return { product: match[1], size: `${match[2]} ML` };
  return { product: item.product_name_snapshot || 'Item', size: '' };
}

const letters = text => (Intl.Segmenter ? [...new Intl.Segmenter().segment(text)].map(part => part.segment) : [...text]);

export function wrap(ctx, text, width) {
  const lines = [];
  for (const paragraph of String(text ?? '').split(/\r?\n/)) {
    let line = '';
    for (const word of paragraph.split(/[ \t]+/).filter(Boolean)) {
      const next = line ? `${line} ${word}` : word;
      if (ctx.measureText(next).width <= width) { line = next; continue; }
      if (line) lines.push(line);
      line = '';
      for (const letter of letters(word)) {
        if (line && ctx.measureText(line + letter).width > width) { lines.push(line); line = ''; }
        line += letter;
      }
    }
    lines.push(line);
  }
  return lines;
}

// A minimal PDF: one full-page picture per page, plus tappable phone and map links.
export function buildPdf(pages) {
  const encoder = new TextEncoder(), parts = [], offsets = [];
  let length = 0, count = 2;
  const push = data => { const bytes = typeof data === 'string' ? encoder.encode(data) : data; parts.push(bytes); length += bytes.length; };
  const object = (id, ...body) => { offsets[id] = length; push(`${id} 0 obj\n`); body.forEach(push); push('\nendobj\n'); };
  push('%PDF-1.4\n');
  const kids = [];
  for (const { canvas, links } of pages) {
    const jpeg = Uint8Array.from(atob(canvas.toDataURL('image/jpeg', 0.92).split(',')[1]), char => char.charCodeAt(0));
    const image = ++count, content = ++count, page = ++count;
    const draw = `q ${(W * PT).toFixed(2)} 0 0 ${(H * PT).toFixed(2)} 0 0 cm /P Do Q`;
    object(image, `<< /Type /XObject /Subtype /Image /Width ${W} /Height ${H} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length ${jpeg.length} >>\nstream\n`, jpeg, '\nendstream');
    object(content, `<< /Length ${draw.length} >>\nstream\n${draw}\nendstream`);
    const notes = links.map(link => `<< /Type /Annot /Subtype /Link /Border [0 0 0] /Rect [${[link.x, H - link.y - link.h, link.x + link.w, H - link.y].map(n => (n * PT).toFixed(1)).join(' ')}] /A << /S /URI /URI (${link.url.replace(/[\\()]/g, '\\$&')}) >> >>`);
    object(page, `<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${(W * PT).toFixed(2)} ${(H * PT).toFixed(2)}] /Resources << /XObject << /P ${image} 0 R >> >> /Contents ${content} 0 R /Annots [${notes.join(' ')}] >>`);
    kids.push(`${page} 0 R`);
  }
  object(1, '<< /Type /Catalog /Pages 2 0 R >>');
  object(2, `<< /Type /Pages /Count ${kids.length} /Kids [${kids.join(' ')}] >>`);
  const start = length;
  push(`xref\n0 ${count + 1}\n0000000000 65535 f \n`);
  for (let id = 1; id <= count; id++) push(`${String(offsets[id]).padStart(10, '0')} 00000 n \n`);
  push(`trailer\n<< /Size ${count + 1} /Root 1 0 R >>\nstartxref\n${start}\n%%EOF`);
  return new Blob(parts, { type: 'application/pdf' });
}

export const loadPdfFonts = () => Promise.all([400, 500, 700].map(weight => document.fonts?.load(font(30, weight)).catch(() => null)));

export function saveFile(blob, name) {
  const link = document.createElement('a');
  link.href = URL.createObjectURL(blob);
  link.download = name;
  document.body.appendChild(link); link.click(); link.remove();
  setTimeout(() => URL.revokeObjectURL(link.href), 60000);
}
