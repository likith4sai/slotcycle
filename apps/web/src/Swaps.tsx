import { useDraft } from './drafts.ts'
import { sampleShows, price, showDay, showTime } from './catalog.ts'
import type { Show } from './catalog.ts'
import type { Booking, Snapshot, SwapMatch, SwapPreferences } from './market.ts'
import { currentSwap } from './market.ts'

const venues = [...new Set(sampleShows(0).map(s=>s.theatre))]
type Submit = (operation:string,args:Record<string,unknown>)=>void

export function SwapLeg({label,show}:{label:string,show:Show | Booking}) {
  return <div className="swap-leg">
    <strong>{label}</strong><h3>{show.title}</h3>
    <p>{show.theatre}</p><p>{showDay(show.startsAt)} · {showTime(show.startsAt)} IST</p>
    <p className="meta">{show.language} · {show.format} · Seats {show.seats.join(', ')}</p>
    <p className="meta">Face value {price(show.totalPaise)}</p>
  </div>
}

export function SwapEditor({row,submit}:{row:Booking,submit:Submit}) {
  const [c,set] = useDraft<SwapPreferences>(row.swapPreferences ?? {from:'00:00',to:'23:59',near:'',cinemas:[]})
  const editing=row.status==='active'
  const error=!c.from || !c.to || c.from>c.to ? 'Choose a valid time range.' :
    c.near && (c.near<c.from || c.near>c.to) ? 'Preferred time must be inside the range.' : ''
  return <form className="watch-form" onSubmit={e=>{
    e.preventDefault()
    if (!error) submit(editing?'revise':'publish',{booking:row.booking,version:row.version,criteria:c})
  }}>
    <h2 id="detail">{editing?'Edit swap preferences':'List for a swap'}</h2>
    <SwapLeg label="You give" show={{...row,totalPaise:row.face}}/>
    <p className="hint">Receive a different screening of the same film, date, language and format, with the same seat count and face value. No money changes hands.</p>
    <div className="extras">
      <label>From<input type="time" value={c.from} onChange={e=>set({...c,from:e.target.value})}/></label>
      <label>Until<input type="time" value={c.to} onChange={e=>set({...c,to:e.target.value})}/></label>
      <label>Preferred start<input type="time" value={c.near} onChange={e=>set({...c,near:e.target.value})}/></label>
    </div>
    <fieldset className="choices"><legend>Acceptable cinemas (in preferred order)</legend>
      <p className="hint">Leave empty to accept any cinema.</p>
      {venues.map(v=><button key={v} type="button" aria-pressed={c.cinemas.includes(v)}
        onClick={()=>set({...c,cinemas:c.cinemas.includes(v)?c.cinemas.filter(x=>x!==v):[...c.cinemas,v]})}>
        {c.cinemas.includes(v)?c.cinemas.indexOf(v)+1+'. ':''}{v}</button>)}
    </fieldset>
    {editing && <p className="hint">Changing preferences closes pending swap proposals.</p>}
    {error && <p role="alert">{error}</p>}
    <button type="submit" className="action" disabled={!!error}>{editing?'Save swap preferences':'Publish swap'}</button>
  </form>
}

export function SwapMatches({data,now,open}:{data:Snapshot,now:number,open:(m:SwapMatch,own:Booking)=>void}) {
  const active=data.wallet.filter(b=>b.swapPreferences && b.status==='active' && b.id)
  return <section className="swap-section" aria-labelledby="swap-heading">
    <h2 id="swap-heading">Reciprocal swaps</h2>
    {!active.length && <p className="hint">List a booking for swap in Wallet to find people who want your show and have a show you want.</p>}
    {active.map(own=>{
      const matches=data.swapMatches.filter(m=>m.own===own.id && currentSwap(data,m,now))
      return <article className="watch-card" key={own.booking}>
        <span className="badge active">{matches.length} {matches.length===1?'swap match':'swap matches'}</span>
        <SwapLeg label="You give" show={own}/>
        {!matches.length && <p className="hint">No mutual match yet. Try a wider time window or more cinemas.</p>}
        {matches.map(m=><button className="match" key={m.other.id} onClick={()=>open(m,own)}>
          <b>You receive · {m.other.theatre}</b>
          <span>{showTime(m.other.startsAt)} IST · {m.other.seats.length} together</span>
          <small>Both schedules fit · Same film and face value · No cash adjustment</small>
        </button>)}
      </article>
    })}
  </section>
}
