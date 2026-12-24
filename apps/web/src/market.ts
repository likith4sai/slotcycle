import type { Show } from './catalog.ts'
import { cutoff, findShows } from './catalog.ts'

export type Offer = Show & { version:number, status:string }
export type SwapPreferences = {from:string,to:string,near:string,cinemas:string[]}
export type Booking = Omit<Offer,'id'> & { id:string | null, booking:string, face:number, swapPreferences?:SwapPreferences | null }
export type Activity = Offer & { timeline?:{action:string,at:string}[], reportListing?:string, reportVersion?:number, listing:string, owner:boolean, reservation:string | null, expires:number | null, counter?:Show | null }
export type SwapMatch = {own:string,ownVersion:number,other:Offer}
export type Criteria = {
  movie:string, day:string, count:number, from:string, to:string, max:number | null,
  cinemas:string[], languages:string[], formats:string[], near:string, prefer:string
}
export type Watch = {id:string,version:number,criteria:Criteria,muted:boolean,ends:string,matches:{id:string,version:number}[]}
export type Review = {
  id:string,reason:'inaccurate'|'duplicate'|'misuse',version:number,state:string,filed:string,
  snapshot:{title:string,theatre:string,startsAt:number,count:number,totalPaise:number,swap:boolean}
}
export type Notice = {title?:string,mine?:boolean,id:string,action:string,read:boolean,at:string,watch:string | null,listing:string,proposal:string | null,swapOwn?:string}
export type Snapshot = {
  watches:Watch[], alerts:Notice[], demand:Record<string,number>, wallet:Booking[], offers:Offer[], activity:Activity[], serverTime:number,
  swapMatches:SwapMatch[],reviews?:Review[] | null }
export type Intent = { draft?:string, action:string, params:Record<string, unknown> }

export function snapshot(raw: unknown) {
  const data = raw as Snapshot
  if (!data || !Number.isFinite(data.serverTime) ||
    !data.demand || ![data.wallet,data.offers,data.activity,data.watches,data.alerts].every(Array.isArray)) throw Error('Invalid market response.')
  for (const row of [...data.wallet,...data.offers,...data.activity]) {
    if (!row || typeof row.title !== 'string' || !Number.isSafeInteger(row.startsAt) ||
        !Number.isSafeInteger(row.totalPaise) || !Number.isInteger(row.version) ||
        !Array.isArray(row.seats) || !row.seats.length) throw Error('Invalid booking response.')
  }
  // Older read-only fixtures can omit the additive swap projection.
  if (data.swapMatches !== undefined && !Array.isArray(data.swapMatches)) throw Error('Invalid swap response.')
  return {...data,swapMatches:data.swapMatches ?? []}
}

export function currentSwap(data:Snapshot,match:SwapMatch,now:number) {
  const own = data.wallet.find(b=>b.id===match.own && b.version===match.ownVersion && b.status==='active' && b.swapPreferences)
  return own && Math.min(own.startsAt,match.other.startsAt)-cutoff>now ? own : undefined
}

export function swapLegs(row:Activity) {
  if (!row.counter) return null
  return row.owner ? {give:row,receive:row.counter} : {give:row.counter,receive:row}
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

export const istDay = (ms:number) => new Date(ms+19800000).toISOString().slice(0,10)
export function watchExpiry(day:string,to:string) {
  return Date.parse(day + 'T' + (to || '23:59') + ':00+05:30')-900000
}
export function currentMatch(data:Snapshot,watch:Watch,id:string) {
  const ref = watch.matches.find(m=>m.id === id)
  return data.offers.find(o=>o.id === id && o.version === ref?.version)
}

export function deadline(row:Activity) {
  return Math.min(row.expires ?? Infinity, Math.min(row.startsAt,row.counter?.startsAt ?? Infinity)-cutoff)
}

export function priority(row:Activity,now:number) {
  if (deadline(row)<=now) return 4
  if (row.status==='held') return row.owner ? 1 : 0
  if (row.status==='pending') return row.owner ? 2 : 3
  return 4
}
