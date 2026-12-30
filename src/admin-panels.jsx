import React, { useCallback, useEffect, useState } from 'react';
import { ArrowLeft, Check, Pencil, RefreshCw, Trash2, X } from 'lucide-react';
import { dayLabel, indiaDateTime, indiaDay } from './india-date.js';
import { paymentLabel } from './order-rules.js';

const rupees = value => `₹${Number(value || 0).toLocaleString('en-IN', { maximumFractionDigits: 2 })}`;
const pretty = text => String(text || '').replaceAll('_', ' ').replace(/\b\w/g, letter => letter.toUpperCase());
const count = (n, word) => `${n} ${word}${Number(n) === 1 ? '' : 's'}`;
const failed = 'This could not be loaded. Check your connection and try again.';

export function BranchFilter({ branches, value, onChange }) {
  return <label className="branch-filter">Branch<select value={value} onChange={event => onChange(event.target.value)}>
    <option value="">All branches</option>{branches.map(branch => <option key={branch.id} value={branch.id}>{branch.name}</option>)}
  </select></label>;
}

export function DailySales({ supabase, branches }) {
  const [date, setDate] = useState(() => indiaDay()), [branch, setBranch] = useState(''), [sales, setSales] = useState(null), [error, setError] = useState(''), [turn, setTurn] = useState(0);
  useEffect(() => {
    if (!date) return;
    let stopped = false; setError('');
    supabase.rpc('admin_daily_sales', { p_date: date, p_branch_id: branch || null }).then(({ data, error: problem }) => { if (stopped) return; if (problem) { setSales(null); setError(failed); } else setSales(data); });
    return () => { stopped = true; };
  }, [date, branch, turn]);
  const t = sales?.total;
  const cards = t && [
    ['Total orders', t.orders, `${t.active_orders} active · ${t.cancelled_orders} cancelled`],
    ['Total revenue', rupees(t.revenue), 'Value of orders not cancelled or refunded'],
    ['Paid', rupees(t.paid), `${count(t.paid_orders, 'order')} · Razorpay ${rupees(t.paid_razorpay)} · by hand ${rupees(t.paid_by_hand)}`],
    ['Unpaid', rupees(t.unpaid), `${count(t.unpaid_orders, 'order')} still to collect`],
    ['Cancelled', t.cancelled_orders, `${rupees(t.cancelled_value)} not counted · ${count(t.unfinished_payments, 'unfinished payment')}`],
    ['Refunded', rupees(t.refunded), count(t.refunded_orders, 'order')]
  ];
  return <><div className="section-heading"><h2>Daily sales</h2><button className="outline-button" onClick={() => setTurn(turn + 1)}><RefreshCw size={14}/> Refresh</button></div>
    <div className="panel-controls"><label>Date<input type="date" required max={indiaDay()} value={date} onChange={event => setDate(event.target.value)}/></label><BranchFilter branches={branches} value={branch} onChange={setBranch}/></div>
    {error && <p className="panel-error" role="alert">{error}</p>}
    {!sales && !error && <p className="fine-print">Loading sales…</p>}
    {t && <><h3 className="panel-title">{dayLabel(sales.date)}{branch ? ` · ${branches.find(item => item.id === branch)?.name || ''}` : ' · All branches'}</h3>
      <div className="sales-cards">{cards.map(([label, value, note]) => <div key={label}><small>{label}</small><b>{value}</b><span>{note}</span></div>)}</div>
      <p className="fine-print">Completed {t.completed_orders} · Takeaway {t.takeaway_orders} · Delivery {t.delivery_orders} · Event bulk {t.bulk_orders}</p>
      {!branch && sales.branches.length > 0 && <div className="table-wrap"><table><thead><tr><th>Branch</th><th>Orders</th><th>Revenue</th><th>Paid</th><th>Unpaid</th><th>Cancelled</th></tr></thead><tbody>{sales.branches.map(row => <tr key={row.branch}><td><b>{row.branch}</b></td><td>{row.orders}</td><td>{rupees(row.revenue)}</td><td>{rupees(row.paid)}</td><td>{rupees(row.unpaid)}</td><td>{row.cancelled_orders}</td></tr>)}</tbody></table></div>}
      <p className="fine-print">Counts every saved order placed on this India date. Money is shown on the day the order was placed, even if it was paid later.</p></>}
  </>;
}

const reviewFilters = ['all', 'pending', 'approved', 'rejected'];

export function ReviewsPanel({ supabase, focus, onClearFocus, onMessage, onChanged }) {
  const [reviews, setReviews] = useState(null), [filter, setFilter] = useState('all'), [editing, setEditing] = useState(null), [busy, setBusy] = useState('');
  const load = useCallback(async () => { const { data, error } = await supabase.rpc('admin_list_reviews'); if (error) { onMessage(failed); setReviews(rows => rows || []); } else setReviews(data || []); }, []);
  useEffect(() => { load(); }, [load]);
  const change = async (review, values, message) => {
    setBusy(review.id);
    const { data, error } = await supabase.from('customer_reviews').update(values).eq('id', review.id).select('id');
    setBusy('');
    if (error || !data?.length) { onMessage(error?.message || 'The review could not be changed.'); return false; }
    onMessage(message); await load(); onChanged(); return true;
  };
  const setStatus = (review, status) => change(review, { status, status_changed_at: new Date().toISOString() }, { approved: 'Review approved. It is now on the website.', rejected: 'Review rejected. It is hidden from the website.', pending: 'Review set to pending. It is hidden from the website.' }[status]);
  const save = async event => {
    event.preventDefault(); const form = new FormData(event.currentTarget);
    if (await change(editing, { customer_name: String(form.get('name')).trim(), rating: Number(form.get('rating')), description: String(form.get('text')).trim(), edited_at: new Date().toISOString() }, 'Review saved.')) setEditing(null);
  };
  const remove = async review => {
    if (!window.confirm('Delete this review permanently?')) return;
    const { error } = await supabase.from('customer_reviews').delete().eq('id', review.id);
    if (error) { onMessage(error.message); return; }
    const path = review.image_url?.split('/customer-review-images/')[1]?.split('?')[0];
    if (path) await supabase.storage.from('customer-review-images').remove([decodeURIComponent(path)]);
    onMessage('Review deleted.'); await load(); onChanged();
  };
  const shown = (reviews || []).filter(review => focus ? review.order_reference === focus : filter === 'all' || review.status === filter);
  return <><div className="section-heading"><h2>Reviews</h2><button className="outline-button" onClick={load}><RefreshCw size={14}/> Refresh</button></div>
    {focus ? <p className="fine-print">Showing order {focus}. <button type="button" className="text-button" onClick={onClearFocus}>Show all reviews</button></p>
      : <div className="order-sections" role="group" aria-label="Reviews by status">{reviewFilters.map(id => <button type="button" key={id} aria-pressed={filter === id} onClick={() => setFilter(id)}>{pretty(id)} <b>{(reviews || []).filter(review => id === 'all' || review.status === id).length}</b></button>)}</div>}
    {!reviews ? <p className="fine-print">Loading reviews…</p> : !shown.length ? <p className="panel-empty">{focus ? 'This order has no review yet.' : 'No reviews here.'}</p> : <div className="review-admin-list">{shown.map(review => <article className="review-admin-item" key={review.id}>
      <div className="review-admin-item-heading"><div><b>{review.customer_name}</b><div className="review-card-stars" aria-label={`${review.rating} out of 5`}>{'★'.repeat(review.rating)}{'☆'.repeat(5 - review.rating)}</div></div><span className={`review-status is-${review.status}`}>{pretty(review.status)}</span></div>
      {editing?.id === review.id ? <form className="review-edit" onSubmit={save}>
        <label>Name<input name="name" required maxLength={100} defaultValue={review.customer_name}/></label>
        <label>Stars<select name="rating" defaultValue={review.rating}>{[5, 4, 3, 2, 1].map(n => <option key={n}>{n}</option>)}</select></label>
        <label>Review<textarea name="text" required maxLength={4000} rows={4} defaultValue={review.description}/></label>
        <div className="inline-actions"><button className="primary small-button" disabled={busy === review.id}>Save</button><button type="button" className="outline-button" onClick={() => setEditing(null)}>Cancel</button></div>
      </form> : <p>{review.description}</p>}
      {review.image_url && <img src={review.image_url} alt={`Photo from ${review.customer_name}`} loading="lazy"/>}
      <small className="review-order">Order {review.order_reference || 'deleted'}{review.order_date ? ` · placed ${indiaDateTime(review.order_date)}` : ''}{review.order_customer_name ? ` · ${review.order_customer_name}, ${review.order_customer_phone}` : ''}{review.order_branch ? ` · ${review.order_branch}` : ''}<br/>Review sent {indiaDateTime(review.created_at)}{review.edited_at ? ` · edited by staff ${indiaDateTime(review.edited_at)}` : ''}</small>
      <div className="inline-actions">
        {review.status !== 'approved' && <button className="primary small-button" disabled={busy === review.id} onClick={() => setStatus(review, 'approved')}><Check size={14}/> Approve</button>}
        {review.status !== 'rejected' && <button className="outline-button" disabled={busy === review.id} onClick={() => setStatus(review, 'rejected')}><X size={14}/> Reject</button>}
        {review.status !== 'pending' && <button className="outline-button" disabled={busy === review.id} onClick={() => setStatus(review, 'pending')}>Set to pending</button>}
        <button className="outline-button" onClick={() => setEditing(review)}><Pencil size={14}/> Edit</button>
        <button className="danger-outline" onClick={() => remove(review)}><Trash2 size={14}/> Delete</button>
      </div>
    </article>)}</div>}
  </>;
}

export function CustomersPanel({ supabase, onMessage }) {
  const [customers, setCustomers] = useState(null), [open, setOpen] = useState(null), [orders, setOrders] = useState(null), [limit, setLimit] = useState(100);
  const load = useCallback(async () => { const { data, error } = await supabase.rpc('admin_customers'); if (error) { onMessage(failed); setCustomers(rows => rows || []); } else setCustomers(data || []); }, []);
  useEffect(() => { load(); }, [load]);
  const show = async customer => {
    setOpen(customer); setOrders(null);
    const { data, error } = await supabase.rpc('admin_customer_orders', { p_key: customer.key });
    if (error) { onMessage(failed); setOrders([]); } else setOrders(data || []);
  };
  if (open) return <><button className="back" onClick={() => setOpen(null)}><ArrowLeft size={16}/> All customers</button>
    <div className="section-heading"><h2>{open.name}</h2></div>
    <p className="fine-print"><a href={`tel:${String(open.phone).replace(/[^\d+]/g, '')}`}>{open.phone}</a></p>
    <div className="sales-cards"><div><small>Total orders</small><b>{open.orders}</b><span>{open.cancelled_orders} cancelled</span></div><div><small>Total spending</small><b>{rupees(open.spent)}</b><span>Paid orders only</span></div><div><small>Unpaid</small><b>{rupees(open.unpaid)}</b><span>Active orders not paid yet</span></div></div>
    {!orders ? <p className="fine-print">Loading orders…</p> : <div className="table-wrap"><table><thead><tr><th>Order / date</th><th>Products</th><th>Total</th><th>Order status</th><th>Payment</th></tr></thead><tbody>{orders.map(order => <tr key={order.id}><td><b>{order.order_reference}</b><small>{indiaDateTime(order.created_at)}</small></td><td>{order.items.map((item, index) => <span className="profile-item" key={index}>{item.product_name_snapshot} × {item.quantity}</span>)}<small>{order.branch_name}</small></td><td>{rupees(order.total)}</td><td>{pretty(order.status)}</td><td>{paymentLabel(order)}</td></tr>)}</tbody></table></div>}
  </>;
  return <><div className="section-heading"><h2>Customers</h2><button className="outline-button" onClick={load}><RefreshCw size={14}/> Refresh</button></div>
    {!customers ? <p className="fine-print">Loading customers…</p> : !customers.length ? <p className="panel-empty">No customers yet.</p> : <><div className="table-wrap"><table><thead><tr><th>Customer</th><th>Phone</th><th>Orders</th><th>Total spending</th><th></th></tr></thead><tbody>{customers.slice(0, limit).map(customer => <tr key={customer.key}><td><b>{customer.name}</b><small>Last order {indiaDateTime(customer.last_order)}</small></td><td>{customer.phone}</td><td>{customer.orders}</td><td>{rupees(customer.spent)}</td><td><button className="outline-button" onClick={() => show(customer)}>Open profile</button></td></tr>)}</tbody></table></div>
      {customers.length > limit && <button className="outline-button" onClick={() => setLimit(limit + 100)}>Show more ({customers.length - limit} left)</button>}
      <p className="fine-print">Customers are grouped by phone number. Spending counts paid orders only, not unpaid, cancelled or refunded ones.</p></>}
  </>;
}

// Payment is kept apart from order progress: nothing here happens unless staff press a button.
export function PaymentActions({ order, onSet }) {
  const [busy, setBusy] = useState(false);
  const act = async (action, question) => { if (!window.confirm(question)) return; setBusy(true); await onSet(order, action); setBusy(false); };
  const open = !['cancelled', 'not_converted'].includes(order.status), paid = order.payment_status === 'paid';
  return <div className="payment-actions">
    <b className={`payment-pill is-${paid ? 'paid' : order.payment_status === 'refunded' ? 'refunded' : 'unpaid'}`}>{paymentLabel(order)}</b>
    {paid && order.paid_via === 'manual' && <small>Marked by staff</small>}
    {!paid && order.payment_status !== 'refunded' && open && <button type="button" className="outline-button" disabled={busy} onClick={() => act('paid', `Mark ${order.order_reference} as paid? Do this only after you have received ${rupees(order.total)}.`)}>Mark as Paid</button>}
    {paid && order.paid_via === 'manual' && !order.razorpay_payment_id && <button type="button" className="outline-button" disabled={busy} onClick={() => act('undo_paid', `Change ${order.order_reference} back to unpaid?`)}>Undo</button>}
    {paid && <button type="button" className="outline-button" disabled={busy} onClick={() => act('refunded', `Record a refund for ${order.order_reference}? This does not send any money. Return ${rupees(order.total)} first, in Razorpay or in cash.${order.status === 'completed' ? '' : ' The order will be cancelled.'}`)}>Record refund</button>}
  </div>;
}

export function StockCount({ value, disabled, label, onSave }) {
  const [text, setText] = useState(value ?? '');
  useEffect(() => setText(value ?? ''), [value]);
  const changed = String(text) !== String(value ?? '');
  return <form className="stock-count" onSubmit={event => { event.preventDefault(); onSave(text === '' ? null : Math.max(0, Math.floor(Number(text)))); }}>
    <label>Units left (optional)<input type="number" min="0" step="1" inputMode="numeric" placeholder="Not counted" aria-label={label} disabled={disabled} value={text} onChange={event => setText(event.target.value)}/></label>
    {changed && <button className="outline-button" disabled={disabled}>Save count</button>}
  </form>;
}
