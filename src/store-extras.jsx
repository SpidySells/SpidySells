import React, { useEffect, useRef, useState } from 'react';
import { Plus } from 'lucide-react';

const rupees = value => `₹${Number(value || 0).toLocaleString('en-IN')}`;
const atLeast = (value, min) => Math.max(min, Math.floor(Number(value)) || min);
export const eventOfferText = (price, min) => `Event Special – ${rupees(price)} per box (Minimum ${min} boxes).`;

// Shown on a confirmed order. The link opens a WhatsApp chat; it does not change the order.
export function DeliveryNotice({ reference }) {
  const text = `Hi Spidy Sells, please confirm the delivery for my order ${reference}. I will attach my invoice screenshot.`;
  return <p className="delivery-notice">Delivery may be available today or tomorrow. Please confirm by WhatsApping us at <a href={`https://wa.me/918910882074?text=${encodeURIComponent(text)}`} target="_blank" rel="noopener noreferrer">8910882074</a> with your invoice screenshot. 😇</p>;
}

// Announcements only. These are not in the product database, so they cannot be ordered.
const comingSoon = [
  { name: 'BYOB – Chips Chaat', options: [{ label: 'Vegetarian', diet: 'veg' }, { label: 'Non-Vegetarian', diet: 'non-veg' }] },
  { name: 'Tres Leches – Latin American milk cake 🇲🇽', intro: 'Four flavours', options: ['Strawberry', 'Blueberry', 'Chocolate', 'Rasmalai'].map(label => ({ label })) }
];

export function ComingSoon() {
  return <section className="spider-section coming-soon" aria-labelledby="coming-soon-title">
    <div className="spider-section-title"><div><div className="spider-kicker"><i/> SOMETHING NEW IS BREWING</div><h2 id="coming-soon-title">Coming <em>soon.</em></h2><p>A first look at what we are working on. These are not available to order yet.</p></div></div>
    <div className="coming-soon-grid">{comingSoon.map(item => <article key={item.name}>
      <span className="coming-soon-badge">Coming soon</span>
      <h3>{item.name}</h3>
      {item.intro && <p>{item.intro}</p>}
      <ul>{item.options.map(({ label, diet }) => <li key={label}>{diet && <i className={`diet-mark ${diet}`} aria-hidden="true"/>}{label}</li>)}</ul>
    </article>)}</div>
  </section>;
}

export function EventSpecial({ product, stock, onAdd }) {
  const min = product.min_quantity;
  const [quantity, setQuantity] = useState(String(min));
  const boxes = atLeast(quantity, min);
  const blocked = stock === 'out_of_stock' || stock === 'loading';
  return <section className="event-special" id="event-special" aria-label={product.name}>
    <div className="event-special-copy">
      <div className="spider-kicker"><i/> EVENT SPECIAL · BULK ORDER</div>
      <h2>{product.name}</h2>
      <p>{product.description}</p>
      <p className="event-offer">{eventOfferText(product.price, min)}</p>
      <small>This price is only for this bulk box. Regular tiramisu prices stay the same. Tell us your event date in the order notes.</small>
    </div>
    <form onSubmit={event => { event.preventDefault(); setQuantity(String(boxes)); onAdd(product, boxes); }}>
      <label>Number of boxes<input type="number" inputMode="numeric" min={min} step="1" required value={quantity} onChange={event => setQuantity(event.target.value)}/></label>
      <div className="event-special-total" aria-live="polite"><span>{boxes} × {rupees(product.price)}</span><b>{rupees(boxes * product.price)}</b></div>
      <button className="spider-add" disabled={blocked}>{stock === 'out_of_stock' ? 'Out of stock at selected branch' : <>Add bulk order to bag <Plus size={16}/></>}</button>
    </form>
  </section>;
}

// Bag quantity for a bulk item: typed, and never below the minimum.
export function BulkQuantity({ item, onChange }) {
  const [value, setValue] = useState(String(item.qty));
  useEffect(() => setValue(String(item.qty)), [item.qty]);
  const save = () => { const next = atLeast(value, item.min_quantity); setValue(String(next)); onChange(next); };
  return <label className="bulk-quantity">Boxes<input type="number" inputMode="numeric" min={item.min_quantity} value={value} onChange={event => setValue(event.target.value)} onBlur={save} onKeyDown={event => { if (event.key === 'Enter') { event.preventDefault(); save(); } }}/><small>Minimum {item.min_quantity}</small></label>;
}

// Bottom-right corner of the footer. The floating help button rides just above the footer, so it never covers it.
export function DeveloperCredit() {
  const credit = useRef(null);
  useEffect(() => {
    const page = document.documentElement, footer = credit.current.parentElement;
    const place = () => page.style.setProperty('--footer-shown', `${Math.max(0, Math.round(window.innerHeight - footer.getBoundingClientRect().top))}px`);
    const watcher = 'ResizeObserver' in window ? new ResizeObserver(place) : null;
    watcher?.observe(document.body);
    window.addEventListener('scroll', place, { passive: true });
    window.addEventListener('resize', place);
    place();
    return () => { watcher?.disconnect(); window.removeEventListener('scroll', place); window.removeEventListener('resize', place); page.style.removeProperty('--footer-shown'); };
  }, []);
  return <div className="developer-credit" ref={credit}>Presented by <a href="https://utrixtechs.com" target="_blank" rel="noopener">UTRIXTECHS</a></div>;
}
