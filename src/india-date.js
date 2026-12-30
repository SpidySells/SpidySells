// Calendar days in India time, whatever time zone the device is set to.
const dayFormat = new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kolkata' });

export const indiaDay = (at = new Date()) => dayFormat.format(new Date(at));

export function addDays(day, count) {
  const date = new Date(`${day}T00:00:00Z`);
  date.setUTCDate(date.getUTCDate() + count);
  return date.toISOString().slice(0, 10);
}

export const dayLabel = day => new Date(`${day}T00:00:00Z`)
  .toLocaleDateString('en-IN', { timeZone: 'UTC', weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' });

export const indiaDateTime = at => new Date(at).toLocaleString('en-IN', { timeZone: 'Asia/Kolkata' });

// Splits orders by the India calendar day on which they were placed. Newest first in each section.
export function groupOrdersByDay(orders, now) {
  const today = indiaDay(now), yesterday = addDays(today, -1);
  const groups = { today: [], yesterday: [], past: [] };
  for (const order of [...orders].sort((a, b) => new Date(b.created_at) - new Date(a.created_at))) {
    const day = indiaDay(order.created_at);
    groups[day >= today ? 'today' : day === yesterday ? 'yesterday' : 'past'].push(order);
  }
  return groups;
}
