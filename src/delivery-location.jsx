import React, { useEffect, useRef, useState } from 'react';
import { Keyboard, LocateFixed, MapPin } from 'lucide-react';

// Delivery address entry: share the device location, place a map pin, or type the address.
// customer.pin, when set, is the delivery destination. Without it the typed address is looked up,
// and the customer is asked to confirm the spot. That is optional: without it the distance is shown as an estimate.
export const emptyDelivery = { house: '', address: '', landmark: '', pincode: '', pin: null };

export const validPincode = value => /^[1-9]\d{5}$/.test(String(value || '').trim());

const round = value => Math.round(value * 1e6) / 1e6;
const inIndia = ({ lat, lon }) => lat >= 6 && lat <= 38 && lon >= 68 && lon <= 98;

export const mapsLink = (lat, lon) => `https://www.google.com/maps/search/?api=1&query=${Number(lat)},${Number(lon)}`;

// What the order service needs to price and record a delivery.
export function deliveryPayload(customer) {
  return {
    house: customer.house.trim(), area: customer.address.trim(), landmark: customer.landmark.trim(), pincode: customer.pincode.trim(),
    location: customer.pin ? { lat: customer.pin.lat, lon: customer.pin.lon, source: customer.pin.source } : null
  };
}

export function missingDeliveryDetail(customer) {
  if (!customer.house.trim()) return 'Please enter your house, flat or building number.';
  if (customer.address.trim().length < 3) return 'Please enter your street, area and city.';
  if (!validPincode(customer.pincode)) return 'Please enter your six-digit PIN code.';
  return '';
}

// Changes only when the destination changes, so the delivery charge is worked out again only when needed.
export function destinationKey(customer) {
  if (customer.pin) return `${customer.pin.lat},${customer.pin.lon}`;
  return missingDeliveryDetail(customer) ? '' : [customer.house, customer.address, customer.pincode].map(part => part.trim()).join('|');
}

const locationErrors = {
  1: 'Location permission is off, so we could not use your location. You can allow it in your browser settings, pin your location on the map, or type your address below.',
  2: 'Your device could not find its location. Pin it on the map or type your address below.',
  3: 'Finding your location took too long. Try again, pin it on the map, or type your address below.'
};

function PinMap({ point, onPick, onError }) {
  const container = useRef(null), map = useRef(null), latest = useRef({}), lastPicked = useRef('');
  latest.current = { point, onPick, onError };
  const key = point ? `${point.lat},${point.lon}` : '';
  useEffect(() => {
    let cancelled = false;
    import('./pin-map.js').then(({ createPinMap }) => {
      if (cancelled) return;
      map.current = createPinMap(container.current, {
        onPick: picked => {
          const next = { lat: round(picked.lat), lon: round(picked.lon) };
          lastPicked.current = `${next.lat},${next.lon}`;
          latest.current.onPick(next);
        },
        onError: () => latest.current.onError()
      });
      map.current.show(latest.current.point, true);
    }).catch(() => { if (!cancelled) latest.current.onError(); });
    return () => { cancelled = true; map.current?.destroy(); map.current = null; };
  }, []);
  // Follow a point set from outside the map, but do not jump while the customer is placing the pin.
  useEffect(() => { map.current?.show(latest.current.point, key !== lastPicked.current); }, [key]);
  return <div className="pin-map" ref={container} role="application" aria-label="Map for choosing your delivery location. You can type your address below instead."/>;
}

export function DeliveryLocation({ customer, setCustomer, lookupAddress, typedMatch, onAddressReady, onAddressChange }) {
  const [mapOpen, setMapOpen] = useState(false), [mapFailed, setMapFailed] = useState(false), [fromTyped, setFromTyped] = useState(false);
  const [locating, setLocating] = useState(false), [message, setMessage] = useState(''), [found, setFound] = useState(null), [looking, setLooking] = useState(false);
  const filled = useRef({ address: '', pincode: '' }), lookups = useRef(0), locateRun = useRef(0), houseInput = useRef(null), checkPanel = useRef(null);
  const { pin } = customer, typedDestination = typedMatch?.destination || null;
  useEffect(() => () => { lookups.current++; locateRun.current++; }, []);

  async function choose(point, source) {
    if (!inIndia(point)) { setMessage('That location is outside India. Pin your delivery location on the map or type your address below.'); return; }
    const run = ++lookups.current;
    locateRun.current++; setLocating(false);
    setCustomer(prev => ({ ...prev, pin: { ...point, source } }));
    setFound(null); setLooking(true);
    const result = await lookupAddress(point).catch(() => null);
    if (run !== lookups.current) return;
    setLooking(false);
    const next = { address: result?.area || '', pincode: result?.pincode || '' };
    // Only replace text that is empty or that an earlier pin filled in. Never overwrite what the customer typed.
    const previous = filled.current;
    filled.current = next;
    setCustomer(prev => {
      const update = { ...prev };
      for (const field of ['address', 'pincode']) if (!prev[field].trim() || prev[field] === previous[field]) update[field] = next[field];
      return update;
    });
    setFound(result ? next : { failed: true });
  }

  function useCurrentLocation() {
    setMessage('');
    if (!navigator.geolocation) { setMessage(locationErrors[2]); return; }
    const run = ++locateRun.current;
    setLocating(true);
    navigator.geolocation.getCurrentPosition(({ coords }) => {
      if (run !== locateRun.current) return;
      setLocating(false); setMapFailed(false); setFromTyped(false); setMapOpen(true);
      setMessage(coords.accuracy > 50 ? `Your device placed you within about ${Math.round(coords.accuracy)} metres. Move the pin to your exact door.` : '');
      choose({ lat: round(coords.latitude), lon: round(coords.longitude) }, 'gps');
    }, error => {
      if (run !== locateRun.current) return;
      setLocating(false); setMessage(locationErrors[error.code] || locationErrors[2]);
    }, { enableHighAccuracy: true, timeout: 15000, maximumAge: 0 });
  }

  function typeAddress() {
    lookups.current++; locateRun.current++;
    setLocating(false); setLooking(false); setMapOpen(false); setMapFailed(false); setFromTyped(false); setMessage(''); setFound(null);
    setCustomer(prev => ({ ...prev, pin: null }));
    onAddressReady();
    houseInput.current?.focus();
  }

  const change = field => event => {
    const value = event.target.value;
    setCustomer(prev => ({ ...prev, [field]: field === 'pincode' ? value.replace(/\D/g, '').slice(0, 6) : value }));
    // A spot confirmed for one typed address must not be kept for a different one.
    const replacesSpot = pin && fromTyped && (field === 'address' || field === 'pincode');
    if (replacesSpot) { lookups.current++; setLooking(false); setFound(null); setCustomer(prev => ({ ...prev, pin: null })); }
    if ((!pin || replacesSpot) && field !== 'landmark') onAddressChange(field === 'pincode' && validPincode(value));
  };
  const point = pin || typedDestination;
  const suggestion = found?.address && found.address !== customer.address ? found.address : '';
  const checking = !pin && typedDestination, areaOnly = typedMatch?.distanceApproximate;
  // The map sits below the address while checking a typed address, and stays there if the pin is then moved.
  const below = fromTyped || Boolean(checking);
  const pinMap = <PinMap point={point} onPick={picked => { setMessage(''); if (below) setFromTyped(true); choose(picked, 'pin'); }} onError={() => setMapFailed(true)}/>;
  const pincodeDiffers = found?.pincode && validPincode(customer.pincode) && found.pincode !== customer.pincode;
  const foundNotes = <div className="location-found" aria-live="polite">
    {looking ? <small>Looking up the address…</small> : found?.failed ? <small>We could not look up the address for this spot. Please type it below.</small> : suggestion ? <small>Address at the pin: {suggestion} <button type="button" onClick={() => { filled.current = { ...filled.current, address: suggestion }; setCustomer(prev => ({ ...prev, address: suggestion })); }}>Use this</button></small> : null}
    {pincodeDiffers && <small className="location-warning">The map shows PIN code {found.pincode} here. Check that your pin and PIN code are both right.</small>}
  </div>;

  return <section className="delivery-location" aria-label="Delivery location">
    <p className="payment-title">Where should we deliver?</p>
    <div className="deliver-to-options">
      <button type="button" onClick={useCurrentLocation} disabled={locating} aria-pressed={pin?.source === 'gps'}><LocateFixed size={18}/>{locating ? 'Finding you…' : 'Use my current location'}</button>
      <button type="button" onClick={() => { setMapFailed(false); setFromTyped(false); setMapOpen(true); setMessage(''); checkPanel.current?.scrollIntoView({ block: 'center' }); }} aria-pressed={mapOpen && pin?.source !== 'gps'}><MapPin size={18}/>Pin my location on the map</button>
      <button type="button" onClick={typeAddress} aria-pressed={!mapOpen && !pin}><Keyboard size={18}/>Type my address</button>
    </div>
    {message && <p className="location-message" role="status">{message}</p>}
    {mapOpen && !below && !mapFailed && <>
      <p className="location-hint">{pin ? 'We will deliver to this pin. Drag it or tap the map to move it.' : typedDestination ? 'This is where we found your address. Drag the pin or tap the map if it is wrong.' : 'Tap your delivery location on the map. Zoom in to place the pin on your building.'}</p>
      {pinMap}
    </>}
    {mapOpen && !below && mapFailed && <p className="location-message" role="status">The map could not load. {pin ? 'Your location is still saved.' : 'Type your address below instead.'}</p>}
    {pin && !below && foundNotes}
    <label>House, flat or building number *<input ref={houseInput} required maxLength={150} autoComplete="address-line1" value={customer.house} onChange={change('house')} onBlur={onAddressReady} placeholder="e.g. Flat 4B, 12/3"/></label>
    <label>Street, area and city *<textarea required maxLength={350} autoComplete="address-line2" value={customer.address} onChange={change('address')} onBlur={onAddressReady} placeholder="Street, area and city"/></label>
    <label>PIN code *<input required inputMode="numeric" autoComplete="postal-code" pattern="[1-9][0-9]{5}" title="Six-digit PIN code" value={customer.pincode} onChange={change('pincode')} onBlur={onAddressReady} placeholder="Six digits"/></label>
    <label>Landmark or delivery instructions (optional)<input maxLength={200} value={customer.landmark} onChange={change('landmark')} placeholder="e.g. Opposite the school, ring twice"/></label>
    {(checking || (fromTyped && pin)) && <div className="location-check" ref={checkPanel} role="group" aria-label="Confirm your delivery location">
      {pin ? <p className="location-hint"><b>Location confirmed.</b> We will deliver to this pin. Drag it or tap the map to move it.</p> : <>
        <p className="location-check-title">{areaOnly ? 'We could not find your exact address' : 'Is this the right place? (optional)'}</p>
        <p className="location-hint">{areaOnly ? 'We only found the area for your PIN code. ' + (mapFailed ? 'Use your current location if you can, or check the spot in Google Maps.' : 'Drag the pin or tap the map to mark your door.') : <>We found: <b>{typedMatch.matchedAddress || 'the spot below'}</b>. {mapFailed ? 'Check it in Google Maps before you confirm.' : 'If the pin is not at your door, drag it or tap the map.'}</>}</p>
      </>}
      {!mapFailed ? pinMap : <p className="location-message" role="status">The map could not load on this device. <a href={mapsLink(point.lat, point.lon)} target="_blank" rel="noreferrer">See this spot in Google Maps</a></p>}
      {!pin && (!areaOnly || mapFailed) && <button type="button" className="location-confirm" onClick={() => { setFromTyped(true); choose({ lat: round(typedDestination.lat), lon: round(typedDestination.lon) }, 'pin'); }}>Yes, deliver to this spot</button>}
      {pin && foundNotes}
    </div>}
    <small className="location-privacy">Your address and pin are saved with this order and used only to deliver it.</small>
  </section>;
}

const sourceLabels = { gps: 'Shared from the customer’s device', pin: 'Pin placed by the customer', address: 'Approximate: found from the typed address' };

export function OrderLocation({ order }) {
  const [open, setOpen] = useState(false);
  if (order.delivery_latitude == null || order.delivery_longitude == null) return null;
  const lat = Number(order.delivery_latitude), lon = Number(order.delivery_longitude);
  return <div className="order-location"><dt>Delivery location</dt><dd>
    <span>{sourceLabels[order.delivery_location_source] || 'Saved location'}</span>
    <span>{lat.toFixed(6)}, {lon.toFixed(6)}</span>
    <span className="order-location-actions"><button type="button" className="outline-button" aria-expanded={open} onClick={() => setOpen(!open)}><MapPin size={13}/> {open ? 'Hide map' : 'Show map'}</button><a className="outline-button" href={mapsLink(lat, lon)} target="_blank" rel="noreferrer">Open in Google Maps</a></span>
    {open && <iframe title={`Delivery location for order ${order.order_reference}`} src={`https://maps.google.com/maps?q=${lat},${lon}&z=17&output=embed`} loading="lazy" referrerPolicy="no-referrer-when-downgrade" allowFullScreen/>}
  </dd></div>;
}
