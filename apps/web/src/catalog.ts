export type Show = {
  id: string
  title: string
  style: 'tide' | 'orbit' | 'garden' | 'road'
  theatre: string
  language: string
  format: string
  startsAt: number
  seats: readonly string[]
  totalPaise: number
}

export const cutoff = 15 * 60_000
const day = 86_400_000
const ist = 330 * 60_000
const dates = new Intl.DateTimeFormat('en-IN', {
  timeZone: 'Asia/Kolkata', weekday: 'short', day: 'numeric', month: 'short',
})
const times = new Intl.DateTimeFormat('en-IN', {
  timeZone: 'Asia/Kolkata', hour: 'numeric', minute: '2-digit', hour12: true,
})
const currency = new Intl.NumberFormat('en-IN', {
  currency: 'INR', style: 'currency', minimumFractionDigits: 0,
})

export const showDay = (time: number) => dates.format(time)
export const showTime = (time: number) => times.format(time).toUpperCase()
export const price = (paise: number) => currency.format(paise / 100)

// Synthetic, read-only data. Never treat a client clock as reservation authority.
export function sampleShows(now: number): Show[] {
  const midnight = Math.floor((now + ist) / day) * day - ist
  const base = midnight + (now + cutoff >= midnight + 16 * 3600_000 ? day : 0)
  const start = (d: number, h: number, m: number) => base + d * day + (60 * h + m) * 60_000
  return [
    { id: 'a', title: 'River Lights', style: 'tide', theatre: 'Lake Cinema, Jubilee Hills', language: 'Telugu', format: '2D', startsAt: start(0, 16, 0), seats: ['G8', 'G9'], totalPaise: 60000 },
    { id: 'b', title: 'Solar Drift', style: 'orbit', theatre: 'North Star, Kondapur', language: 'English', format: '3D', startsAt: start(0, 19, 30), seats: ['J12'], totalPaise: 35000 },
    { id: 'c', title: 'Wild Bloom', style: 'garden', theatre: 'Iris Screens, Gachibowli', language: 'Hindi', format: '2D', startsAt: start(1, 15, 15), seats: ['H1', 'H2', 'H3'], totalPaise: 75000 },
    { id: 'd', title: 'Last Mile', style: 'road', theatre: 'City Cinema, Madhapur', language: 'Telugu', format: '2D', startsAt: start(1, 20, 45), seats: ['D8', 'D9'], totalPaise: 48000 },
    { id: 'e', title: 'Solar Drift', style: 'orbit', theatre: 'Lake Cinema, Jubilee Hills', language: 'English', format: '3D', startsAt: start(2, 13, 0), seats: ['F3', 'F4'], totalPaise: 70000 },
    { id: 'f', title: 'River Lights', style: 'tide', theatre: 'Iris Screens, Gachibowli', language: 'Telugu', format: '2D', startsAt: start(2, 17, 30), seats: ['C6'], totalPaise: 27000 },
  ]
}

export function findShows(shows: readonly Show[], query: string, date: string, count: string, now: number) {
  const term = query.trim().toLowerCase()
  return shows.filter(show =>
    show.startsAt - cutoff > now &&
    (!date || showDay(show.startsAt) === date) &&
    (!count || String(show.seats.length) === count) &&
    [show.title, show.theatre, show.language].some(field => field.toLowerCase().includes(term))
  ).sort((a, b) => a.startsAt - b.startsAt || a.totalPaise - b.totalPaise || a.id.localeCompare(b.id))
}
