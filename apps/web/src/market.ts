import type { Show } from './catalog.ts'
import { findShows } from './catalog.ts'

export type Offer = Show & { version:number, status:string }
export type Booking = Omit<Offer,'id'> & { id:string | null, booking:string, face:number }
export type Activity = Offer & { listing:string, owner:boolean, reservation:string | null, expires:number | null }
export type Snapshot = { wallet:Booking[], offers:Offer[], activity:Activity[], serverTime:number }
export type Intent = { action:string, params:Record<string, string | number> }

export function snapshot(raw: unknown) {
  const data = raw as Snapshot
  if (!data || !Number.isFinite(data.serverTime) ||
    ![data.wallet,data.offers,data.activity].every(Array.isArray)) throw Error('Invalid market response.')
  for (const row of [...data.wallet,...data.offers,...data.activity]) {
    if (!row || typeof row.title !== 'string' || !Number.isSafeInteger(row.startsAt) ||
        !Number.isSafeInteger(row.totalPaise) || !Number.isInteger(row.version) ||
        !Array.isArray(row.seats) || !row.seats.length) throw Error('Invalid booking response.')
  }
  return data
}

// Parse decimal strings directly. Multiplying a floating point price can lose a paise.
export function paise(input: string) {
  const trimmed = input.trim()
  if (!/^\d{1,7}(?:\.\d{1,2})?$/.test(trimmed)) return null
  const [whole, fraction = ''] = trimmed.split('.')
  return Number(whole)*100 + Number(fraction.padEnd(2,'0'))
}

export const blank = { query:'', date:'', count:'', language:'', format:'', theatre:'', max:'', from:'', to:'' }
export type Filters = typeof blank
const clock = new Intl.DateTimeFormat('en-GB',{timeZone:'Asia/Kolkata',hour:'2-digit',minute:'2-digit',hourCycle:'h23'})

export function discover<T extends Show>(shows:T[], f:Filters, now:number) {
  const limit = f.max ? paise(f.max) : Infinity
  return (findShows(shows,f.query,f.date,f.count,now) as T[]).filter(s => {
    const at = clock.format(s.startsAt)
    return limit !== null && s.totalPaise <= limit &&
      (!f.language || s.language === f.language) && (!f.format || s.format === f.format) &&
      (!f.theatre || s.theatre === f.theatre) && (!f.from || at >= f.from) && (!f.to || at <= f.to)
  })
}

export function splitPrice(total: number, count: number) {
  const each = Math.floor(total/count)
  return Array.from({length:count},(_,i) => each + Number(i < total%count))
}
