// Opening hours in India time. The database applies the same rule when an order is placed.
// weekly_hours: { closed_days: [0 = Sunday ... 6 = Saturday], slots: [["16:00", "19:30"], ...] }
export const dayNames = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
export const defaultWeeklyHours = { closed_days: [2, 5], slots: [['16:00', '19:30']] };

const minutes = time => Number(time.slice(0, 2)) * 60 + Number(time.slice(3, 5));
const clock = time => {
  const hour = Number(time.slice(0, 2));
  return `${hour % 12 || 12}:${time.slice(3, 5)} ${hour < 12 ? 'AM' : 'PM'}`;
};

export function branchStatus(branch, now = Date.now()) {
  const hours = branch?.weekly_hours;
  if (!hours) return { open: true, scheduled: false, next: '' };
  const india = new Date(now + 330 * 60000); // India is UTC+5:30 all year; read it with the UTC getters.
  const current = india.getUTCHours() * 60 + india.getUTCMinutes();
  const slots = [...hours.slots].sort((a, b) => minutes(a[0]) - minutes(b[0]));
  for (let ahead = 0; ahead <= 7; ahead++) {
    const day = new Date(india.getTime() + ahead * 86400000);
    if (hours.closed_days.includes(day.getUTCDay())) continue;
    for (const [opens, closes] of slots) {
      if (ahead === 0 && current >= minutes(opens) && current < minutes(closes)) return { open: true, scheduled: true, next: '', closes: clock(closes) };
      if (ahead > 0 || minutes(opens) > current) {
        const date = day.toLocaleDateString('en-IN', { timeZone: 'UTC', day: 'numeric', month: 'long' });
        const label = ahead === 0 ? 'today' : ahead === 1 ? `tomorrow, ${dayNames[day.getUTCDay()]}` : `${dayNames[day.getUTCDay()]}, ${date}`;
        return { open: false, scheduled: true, next: `${label} at ${clock(opens)}` };
      }
    }
  }
  return { open: false, scheduled: true, next: '' };
}

export const closedMessage = (branch, status) =>
  `${branch.name} is closed right now. ${status.next ? `It opens ${status.next}.` : 'Please choose another branch.'}`;

export function hoursText({ closed_days, slots }) {
  const days = closed_days.map(day => `${dayNames[day]}s`);
  const list = days.length > 1 ? `${days.slice(0, -1).join(', ')} & ${days.at(-1)}` : days[0];
  return `Open ${slots.map(([opens, closes]) => `${clock(opens)} – ${clock(closes)}`).join(', ')}${days.length ? ` · Closed ${list}` : ' · Open every day'}`;
}

// Reads the schedule fields of the branch form. Returns { hours } or { error }.
export function readHoursForm(form) {
  const closed_days = dayNames.map((_, day) => day).filter(day => form.get(`closed_${day}`) === 'on');
  const slots = [1, 2].map(n => [form.get(`opens_${n}`) || '', form.get(`closes_${n}`) || '']).filter(([a, b]) => a || b);
  if (!slots.length) return { error: 'Enter at least one opening and closing time.' };
  if (slots.some(([a, b]) => !a || !b)) return { error: 'Enter both an opening and a closing time.' };
  if (slots.some(([a, b]) => a >= b)) return { error: 'Closing time must be later than opening time on the same day. Use 11:59 PM for midnight.' };
  slots.sort((a, b) => a[0].localeCompare(b[0]));
  if (slots[1] && slots[1][0] < slots[0][1]) return { error: 'The two opening periods overlap.' };
  if (closed_days.length === 7) return { error: 'The branch cannot be closed every day. Untick Active to hide it instead.' };
  return { hours: { closed_days, slots } };
}
