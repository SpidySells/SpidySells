import React, { useState } from 'react';
import { Bell } from 'lucide-react';

const supported = () => 'Notification' in window;
let worker = null;
// Phones only show notifications through a service worker. It does nothing else.
const startWorker = () => { worker ||= navigator.serviceWorker?.register('/admin-sw.js').then(() => navigator.serviceWorker.ready).catch(() => null) || Promise.resolve(null); return worker; };

export async function notifyNewOrders(title, body) {
  if (!supported() || Notification.permission !== 'granted') return;
  const options = { body, icon: '/icon-192.png', badge: '/icon-192.png', tag: `orders-${Date.now()}` };
  try {
    const registration = await startWorker();
    if (registration) { await registration.showNotification(title, options); return; }
    const notification = new Notification(title, options);
    notification.onclick = () => { window.focus(); notification.close(); };
  } catch { /* The sound and on-screen message still appear. */ }
}

// Asks only when the owner taps the button, and never again after a refusal.
export function NotificationSwitch() {
  const [permission, setPermission] = useState(() => supported() ? Notification.permission : 'unsupported');
  const text = {
    unsupported: 'This browser cannot show notifications. The sound alert still works while the dashboard is open.',
    denied: 'Notifications are blocked. To turn them on, allow them for this site in your browser settings. The sound alert still works.',
    granted: 'Browser notifications are on. Keep this dashboard open, even in the background, to receive them.',
    default: 'Get a notification for new orders while this dashboard is open in the background.'
  }[permission];
  const turnOn = async () => {
    try { setPermission(await Notification.requestPermission()); } catch { setPermission('unsupported'); }
    if (supported() && Notification.permission === 'granted') notifyNewOrders('Notifications are on', 'New Spidy Sells orders will appear here.');
  };
  return <div className="notify-switch" role="status"><Bell size={16}/><span>{text}</span>{permission === 'default' && <button type="button" className="outline-button" onClick={turnOn}>Turn on notifications</button>}</div>;
}
