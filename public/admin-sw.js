// Used only by the owner dashboard, to show new-order notifications. It does not cache anything.
self.addEventListener('notificationclick', event => {
  event.notification.close();
  event.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(windows => {
    const dashboard = windows.find(client => new URL(client.url).pathname.startsWith('/admin'));
    return dashboard ? dashboard.focus() : self.clients.openWindow('/admin');
  }));
});
