import { useDraft } from './drafts.ts'
import { useState } from 'react'
import { Bell, BellOff } from 'lucide-react'
import { sampleShows, showDay, showTime, price, cutoff } from './catalog.ts'
import { blank, currentMatch, istDay, paise, watchExpiry } from './market.ts'
import type { Criteria, Filters, Notice, Offer, Snapshot, Watch } from './market.ts'

type Action = (operation:string,args:Record<string,unknown>)=>void
export type Draft = { filters?:Filters, saved?:Watch }
const titles = [...new Set(sampleShows(0).map(s=>s.title))]
const cinemas = [...new Set(sampleShows(0).map(s=>s.theatre))]
const at = (ms:number) => showDay(ms) + ' · ' + showTime(ms) + ' IST'
const chosen = (value:string) => value ? [value] : []

function distance(startsAt:number,near:string) {
  const at = new Date(startsAt+19800000)
  const minutes = Math.abs(at.getUTCHours()*60+at.getUTCMinutes()-Number(near.slice(0,2))*60-Number(near.slice(3,5)))
  return minutes ? minutes+' min from preferred time' : 'Preferred time'
}

function defaults(f:Filters,now:number):Criteria {
  const needle = f.query.trim().toLowerCase()
  const films = titles.filter(t=>t.toLowerCase().includes(needle))
  const day = Array.from({length:8},(_,i)=>now+i*86400000).find(t=>showDay(t)===f.date)
  return {movie:films.length===1 ? films[0]! : '',day:day ? istDay(day) : '',count:Number(f.count)||2,
    from:f.from||'00:00',to:f.to||'23:59',max:paise(f.max),
    languages:chosen(f.language),formats:chosen(f.format),cinemas:chosen(f.theatre),near:'',prefer:''}
}

export function WatchEditor({draft,now,act,mutedByDefault}:{draft:Draft,now:number,act:Action,mutedByDefault:boolean}) {
  const saved = draft.saved
  const [form,update] = useDraft({
    c:saved?.criteria ?? defaults(draft.filters??blank,now),
    amount:saved ? saved.criteria.max ? String(saved.criteria.max/100) : '' : draft.filters?.max || '',
    muted:saved?.muted ?? mutedByDefault,
  })
  const {c,amount,muted}=form
  const set=(c:Criteria)=>update({...form,c})
  const budget=(amount:string)=>update({...form,amount})
  const mute=(muted:boolean)=>update({...form,muted})
  const change = (patch:Partial<Criteria>)=>set({...c,...patch})
  const max = amount ? paise(amount) : null
  const deadline = watchExpiry(c.day,c.to)
  const error = !c.movie || !c.day ? 'Choose a film and date.' :
    !c.from || !c.to || c.from>c.to ? 'Check the time range.' :
    deadline<=now ? 'Choose a later date or end time.' :
    amount && !max ? 'Enter a positive total with up to two decimal places.' :
    c.near && (c.near<c.from || c.near>c.to) ? 'Preferred time must be inside the range.' : ''
  function pick(field:'cinemas'|'formats'|'languages',options:string[],label:string) {
    const list = c[field]
    return <fieldset className="choices"><legend>{label}</legend>
      {options.map(value=>{
        const index = list.indexOf(value)
        return <button type="button" key={value} aria-pressed={index>=0} onClick={()=>{
          const next = index<0 ? [...list,value] : list.filter(t=>t!==value)
          change({[field]:next,prefer:field==='formats' && next.length && !next.includes(c.prefer) ? '' : c.prefer})
        }}>{field==='cinemas' && index>=0 ? (index+1)+'. ' : ''}{value}</button>
      })}
    </fieldset>
  }
  return <form className="watch-form" onSubmit={e=>{
    e.preventDefault()
    if (!error) act('save',{id:saved?.id,version:saved?.version,criteria:{...c,max},muted})
  }}>
    <p className="eyebrow">Hyderabad · IST</p><h2 id="detail">{saved?'Edit watch':'Save a watch'}</h2>
    <p className="hint">Find a whole booking. You decide whether to request it.</p>
    <div className="extras">
      <label>Movie<select value={c.movie} onChange={e=>change({movie:e.target.value})}>
        <option value="">Choose film</option>{titles.map(t=><option key={t}>{t}</option>)}
      </select></label>
      <label>Show date<input type="date" min={istDay(now)} value={c.day} onChange={e=>change({day:e.target.value})}/></label>
      <label>Seats together<select value={c.count} onChange={e=>change({count:Number(e.target.value)})}>
        {[1,2,3].map(n=><option key={n}>{n}</option>)}</select></label>
      <label>Max total (₹)<input value={amount} inputMode="decimal" placeholder="Any" onChange={e=>budget(e.target.value)}/></label>
      <label>From<input type="time" value={c.from} onChange={e=>change({from:e.target.value})}/></label>
      <label>Until<input type="time" value={c.to} onChange={e=>change({to:e.target.value})}/></label>
    </div>
    <details><summary>Preferences · {c.cinemas.length+c.formats.length+c.languages.length || 'Any'}</summary>
      <p className="hint">Leave a group empty to allow all. Pick cinemas in preferred order.</p>
      {pick('cinemas',cinemas,'Cinemas')}{pick('languages',['Telugu','English','Hindi'],'Languages')}
      {pick('formats',['2D','3D'],'Formats')}
      <div className="extras">
        <label>Preferred start<input type="time" value={c.near} onChange={e=>change({near:e.target.value})}/></label>
        <label>Prefer format<select value={c.prefer} onChange={e=>change({prefer:e.target.value})}>
          <option value="">Any</option>{(c.formats.length?c.formats:['2D','3D']).map(t=><option key={t}>{t}</option>)}
        </select></label>
      </div>
    </details>
    <label className="toggle"><input type="checkbox" checked={!muted} onChange={e=>mute(!e.target.checked)}/>Notify me in SlotCycle</label>
    <p className="hint" aria-live="polite">{error || 'Watch ends '+at(deadline)}</p>
    <button className="action" disabled={!!error}>{saved?'Save changes':'Save watch'}</button>
  </form>
}

type Props = { data:Snapshot, now:number, act:Action, open:(offer:Offer,w:Watch)=>void }
export function Watches({data,now,act,open,edit}:Props & {edit:(d:Draft)=>void}) {
  const [closing,confirm] = useState('')
  const active = data.watches.filter(w=>Date.parse(w.ends)>now)
  return <>
    <div className="headline"><h1>Watches<span>.</span></h1>
      <button className="action" onClick={()=>edit({})}>New watch</button></div>
    <p className="guide">Save your ideal show. Matches appear automatically, and you choose whether to request one.</p>
    {!active.length && <div className="empty"><Bell size={26} aria-hidden="true"/><h3>No saved watches</h3><p>Save a film, date and seat count to find matching offers here.</p></div>}
    {active.map(w=>{
      const c=w.criteria
      const matches=w.matches.map(m=>currentMatch(data,w,m.id)).filter((s):s is Offer=>!!s && s.startsAt-cutoff>now)
      const ref={id:w.id,version:w.version}
      return <article className="watch-card" key={w.id}>
        <span className="badge active">{matches.length} {matches.length===1?'match':'matches'}</span>
        <h2>{c.movie}</h2>
        <p>{showDay(Date.parse(c.day))} · {c.from}–{c.to} IST · {c.count} {c.count===1?'seat':'together'} · {c.max ? 'Up to '+price(c.max) : 'Any price'}</p>
        <p className="meta">{[c.cinemas.join(' → '),c.languages.join(', '),c.formats.join(', ')].filter(Boolean).join(' · ')}</p>
        <p className="meta">Ends {at(Date.parse(w.ends))}</p>
        <div className="actions">
          <button className="minor" onClick={()=>edit({saved:w})}>Edit</button>
          <button className="minor" onClick={()=>act('save',{...ref,criteria:c,muted:!w.muted})}>
            {w.muted?<BellOff size={16}/>:<Bell size={16}/>}{w.muted?'Unmute':'Mute'}</button>
          {closing===w.id ? <><button className="link" onClick={()=>act('close',ref)}>Confirm removal</button>
            <button className="minor" onClick={()=>confirm('')}>Keep</button></> :
            <button className="link" onClick={()=>confirm(w.id)}>Remove</button>}
        </div>
        {!matches.length && <p className="hint">{w.muted?'No matches yet. Alerts are muted.':'No matches yet. New offers will appear in Alerts.'}</p>}
        {matches.map(s=><button className="match" key={s.id} onClick={()=>open(s,w)}>
          <b>{s.theatre} · {price(s.totalPaise)}</b>
          <span>{showTime(s.startsAt)} · {s.language} · {s.format} · {c.count===1?'1 seat':c.count+' together'}</span>
          <small>{[c.cinemas.length?'Cinema choice '+(c.cinemas.indexOf(s.theatre)+1):'Fits your time window',
            c.max ? c.max===s.totalPaise?'At budget':price(c.max-s.totalPaise)+' below budget':'Exact seat count',
            c.near && distance(s.startsAt,c.near),
            c.prefer && (c.prefer===s.format?'Preferred format':'Alternative format')].filter(Boolean).join(' · ')}</small>
        </button>)}
      </article>
    })}
  </>
}

const labels:Record<string,string>={removed:'Listing removed',match:'New match',swap_match:'New reciprocal swap',declined:'Request declined',requested:'Incoming request',approved:'Booking on hold',
  completed:'Handoff completed',expired:'Time expired',cancelled:'Hold cancelled',changed:'Price changed',
  withdrawn:'Withdrawn',conflict:'Another request was approved'}

export function Alerts({data,now,visit}:{data:Snapshot,now:number,visit:(n:Notice)=>void}) {
  return <><h1>Alerts<span>.</span></h1>
    {!data.alerts.length && <div className="empty"><Bell size={26} aria-hidden="true"/><h3>No alerts yet</h3><p>Matches and request updates will appear here.</p></div>}
    {data.alerts.map(n=>{
      const source=data.activity.find(a=>a.id===n.proposal) || data.offers.find(s=>s.id===n.listing) || data.swapMatches.find(m=>m.own===n.swapOwn && m.other.id===n.listing)?.other
      const swap=source && 'counter' in source && source.counter
      const label = swap ? ({declined:'Swap declined',completed:'Swap completed',changed:'Preferences changed'} as Record<string,string>)[n.action] : undefined
      const live=source && source.status==='held' && 'expires' in source && typeof source.expires==='number' && source.expires>now
      return <button key={n.id} className={'notice-row'+(n.read?'':' unread')} onClick={()=>visit(n)}>
        <b>{label || labels[n.action]} · {n.title || source?.title || 'View details'}</b>
        <span>{at(Date.parse(n.at))} · {n.read?'Read':'Unread'}</span>
        {live && source && 'expires' in source && typeof source.expires==='number' &&
          <small>Hold ends {at(source.expires)} · {Math.ceil((source.expires-now)/1000)}s left</small>}
      </button>
    })}
  </>
}
