import React, { useState } from 'react';
import { FileText } from 'lucide-react';
import { addDays, dayLabel, indiaDay } from './india-date.js';

const finished = ['cancelled', 'not_converted', 'completed'];

// The day agreed with the customer. Only delivery orders have one.
export function DeliveryDate({ order, now, onSave }) {
  const [saving, setSaving] = useState(false);
  if (order.order_type === 'TAKEAWAY') return null;
  const today = indiaDay(now);
  const save = async day => { setSaving(true); await onSave(order, day || null); setSaving(false); };
  return <div className="delivery-date"><dt>Delivery date</dt><dd>
    <span>{order.delivery_date ? dayLabel(order.delivery_date) : 'Not set yet'}</span>
    <span className="delivery-date-actions">
      <button type="button" className="outline-button" disabled={saving || order.delivery_date === today} onClick={() => save(today)}>Today</button>
      <button type="button" className="outline-button" disabled={saving || order.delivery_date === addDays(today, 1)} onClick={() => save(addDays(today, 1))}>Tomorrow</button>
      <input type="date" aria-label={`Delivery date for ${order.order_reference}`} disabled={saving} value={order.delivery_date || ''} onChange={event => save(event.target.value)}/>
    </span>
  </dd></div>;
}

export function DeliveryReport({ orders, now, busy, onDownload }) {
  const tomorrow = addDays(indiaDay(now), 1);
  const [picked, setPicked] = useState('');
  const date = picked || tomorrow;
  const undated = orders.filter(order => order.order_type !== 'TAKEAWAY' && !order.delivery_date && !finished.includes(order.status) && (order.payment_method !== 'online' || order.payment_status === 'paid'));
  return <form className="orders-export delivery-report" onSubmit={event => { event.preventDefault(); onDownload(date); }}>
    <div><b>Delivery list (PDF)</b><small>Delivery orders scheduled for the chosen day. Cancelled orders are left out.</small></div>
    <label>Delivery date<input type="date" required value={date} onChange={event => setPicked(event.target.value)}/></label>
    <button className="outline-button" disabled={busy}>{busy ? 'Preparing…' : 'Download this date'}</button>
    <button type="button" className="primary small-button" disabled={busy} onClick={() => onDownload(tomorrow)}><FileText size={14}/> Tomorrow’s deliveries</button>
    {undated.length > 0 && <p className="delivery-undated" role="status">{undated.length} paid delivery order{undated.length === 1 ? ' has' : 's have'} no delivery date, so {undated.length === 1 ? 'it is' : 'they are'} not in any list: {undated.slice(0, 5).map(order => order.order_reference).join(', ')}{undated.length > 5 ? ` and ${undated.length - 5} more` : ''}. Set the date in the order details.</p>}
  </form>;
}
