import React, { useEffect, useRef, useState } from 'react';
import { ArrowRight, FileText, MessageCircle, Printer } from 'lucide-react';
import { makeInvoice } from './invoice.js';
import { saveFile } from './pdf-kit.js';
import { invoiceStamp } from './order-rules.js';

const shop = '918910882074';

export function TakeawayNotice({ reference }) {
  const text = `Hi Spidy Sells, I need help with my takeaway order ${reference}.`;
  return <p className="delivery-notice takeaway-notice">Your order has been received! Please visit your selected SpidySells branch during the pickup hours. Contact us on WhatsApp at <a href={`https://wa.me/${shop}?text=${encodeURIComponent(text)}`} target="_blank" rel="noopener noreferrer">8910882074</a> if you need assistance.</p>;
}

// The file is prepared as soon as the order is shown, so phones allow sharing straight from the tap.
export function InvoiceActions({ order, loadOrder, onPrint, onMessage }) {
  const [busy, setBusy] = useState(false);
  const ready = useRef(null), version = `${order.order_reference}|${order.status}|${order.payment_status}`;
  const prepare = async () => { const file = await makeInvoice((await loadOrder(order)) || order); ready.current = { version, file }; return file; };
  useEffect(() => { ready.current = null; const timer = setTimeout(() => prepare().catch(() => null), 300); return () => clearTimeout(timer); }, [version]);
  const run = async action => {
    setBusy(true);
    try { await action(ready.current?.version === version ? ready.current.file : await prepare()); }
    catch (error) { if (error?.name !== 'AbortError') onMessage('The invoice could not be created. Please try again.'); }
    finally { setBusy(false); }
  };
  const share = file => {
    const text = `Spidy Sells invoice for order ${order.order_reference}`;
    if (navigator.canShare?.({ files: [file] })) return navigator.share({ files: [file], title: text, text });
    // Computers and older phones cannot hand a file to WhatsApp, so save it and open the chat.
    saveFile(file, file.name);
    const chat = `Hi Spidy Sells, this is my order ${order.order_reference} (${invoiceStamp(order).text}). I am attaching my invoice PDF.`;
    window.open(`https://wa.me/${shop}?text=${encodeURIComponent(chat)}`, '_blank', 'noopener,noreferrer');
    onMessage('Your invoice was downloaded. Attach it in the WhatsApp chat that opened.');
  };
  return <div className="invoice-actions">
    <button type="button" className="primary full" disabled={busy} onClick={() => run(file => saveFile(file, file.name))}><FileText size={16}/> {busy ? 'Preparing…' : 'Download PDF Invoice'}</button>
    <button type="button" className="whatsapp-share" disabled={busy} onClick={() => run(share)}><MessageCircle size={16}/> Share Invoice on WhatsApp</button>
    <button type="button" className="invoice-print" onClick={() => onPrint(order)}><Printer size={14}/> Print receipt</button>
  </div>;
}

const reviewMessages = { pending: 'Thank you! Your review was received and will appear once our team approves it.', approved: 'Thank you! Your review is on our reviews page.', rejected: 'Thank you for your feedback on this order.' };

// One review per completed order. It stays private until the shop approves it.
export function OrderReview({ order, supabase, onSaved }) {
  const [name, setName] = useState(order.customer_name || ''), [rating, setRating] = useState(5), [text, setText] = useState(''), [photo, setPhoto] = useState(null), [busy, setBusy] = useState(false), [error, setError] = useState('');
  if (['cancelled', 'not_converted'].includes(order.status)) return null;
  const done = order.review_status;
  async function submit(event) {
    event.preventDefault(); setBusy(true); setError('');
    try {
      let image = null;
      if (photo) {
        if (!['image/jpeg', 'image/png', 'image/webp'].includes(photo.type) || photo.size > 5 * 1024 * 1024) throw new Error('Use a JPG, PNG or WEBP image up to 5 MB.');
        const { data: link, error: linkError } = await supabase.functions.invoke('spidy-order-api', { body: { action: 'review_photo', order_reference: order.order_reference, phone: order.customer_phone, type: photo.type } });
        if (linkError || !link?.ok) throw new Error(link?.message || 'The photo could not be uploaded. Please try again or send your review without it.');
        const bucket = supabase.storage.from('customer-review-images');
        const { error: uploadError } = await bucket.uploadToSignedUrl(link.path, link.token, photo, { contentType: photo.type });
        if (uploadError) throw new Error('The photo could not be uploaded. Please try again or send your review without it.');
        image = bucket.getPublicUrl(link.path).data.publicUrl;
      }
      const { data, error: saveError } = await supabase.rpc('submit_order_review', { p_order_reference: order.order_reference, p_customer_phone: order.customer_phone, p_name: name.trim(), p_rating: rating, p_description: text.trim(), p_image_url: image });
      if (saveError) throw saveError;
      onSaved(data);
    } catch (failure) { setError(failure.message || 'Your review could not be sent. Please try again.'); } finally { setBusy(false); }
  }
  return <section className="review-section confirmation-review-section" aria-labelledby="order-review-heading">
    <div className="review-section-heading"><div className="kicker">YOUR EXPERIENCE MATTERS</div><h2 id="order-review-heading">How was your <em>experience?</em></h2>
      <p>{done ? reviewMessages[done] : order.status === 'completed' ? 'Thank you for ordering from Spidy Sells. Share your feedback while it’s fresh.' : 'Once your order is completed, open it from Track order to leave your review here.'}</p></div>
    {!done && order.status === 'completed' && <form className="review-form" onSubmit={submit}>
      <label>Your name<input required maxLength={100} value={name} onChange={event => setName(event.target.value)} placeholder="Your name"/></label>
      <fieldset className="review-stars"><legend>Your rating</legend>{[1, 2, 3, 4, 5].map(n => <button key={n} type="button" className={n <= rating ? 'star-selected' : 'star-unselected'} onClick={() => setRating(n)} aria-label={n + ' stars'} aria-pressed={rating === n}>★</button>)}<span>{rating} / 5</span></fieldset>
      <label>Your review<textarea required maxLength={4000} rows={4} value={text} onChange={event => setText(event.target.value)} placeholder="Tell us how your takeaway or delivery order went…"/></label>
      <div className="review-form-bottom"><label className="review-image-input">Add one image (optional)<input type="file" accept="image/jpeg,image/png,image/webp" onChange={event => setPhoto(event.target.files?.[0] || null)}/><small>{photo ? photo.name : 'JPG, PNG or WEBP · max 5 MB'}</small></label><small>{text.length} / 4000</small></div>
      {error && <p className="review-error" role="alert">{error}</p>}
      <button className="primary" type="submit" disabled={busy}>{busy ? 'Submitting review…' : 'Submit review'} <ArrowRight size={15}/></button>
    </form>}
  </section>;
}
