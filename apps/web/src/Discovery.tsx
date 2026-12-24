import { useEffect, useRef, useState } from 'react'
import type { ReactNode } from 'react'
import { ArrowUpRight, CalendarDays, ChevronDown, Search, Users, X, SlidersHorizontal, Bookmark, Ticket, ArrowLeftRight } from 'lucide-react'
import { cutoff, price, showDay, showTime } from './catalog.ts'
import type { Show } from './catalog.ts'
import { blank, discover, paise, splitPrice } from './market.ts'
import type { Booking, Filters } from './market.ts'

export function Poster({ show }: { show: Pick<Show,'title' | 'style'> }) {
  return <div aria-hidden="true" className={'poster ' + show.style}>
    <b>{show.title}</b>
  </div>
}

export function Modal({ close, children }: { close: () => void, children: ReactNode }) {
  const ref = useRef<HTMLDialogElement>(null)
  useEffect(() => {
    const dialog = ref.current!
    const opener = document.activeElement
    dialog.showModal()
    return () => {
      dialog.close()
      if (opener instanceof HTMLElement && opener.isConnected) opener.focus()
    }
  }, [])
  return <dialog aria-labelledby="detail" ref={ref} onCancel={e => { e.preventDefault(); close() }}
    onClick={e => { if (e.target === e.currentTarget) close() }}>
    <div className="detail">
      <button className="close" type="button" aria-label="Close details" onClick={close}><X size={20} /></button>
      {children}
    </div>
  </dialog>
}

export function Summary({ show,total }: { show:Show | Booking, total:number }) {
  const parts = splitPrice(total,show.seats.length)
  return <>
    <h2 id="detail">{show.title}</h2>
    <p>{show.theatre}</p>
    <dl>
      {[
        ['When',showDay(show.startsAt) + ' · ' + showTime(show.startsAt) + ' IST'],
        ['Screening',show.language + ' · ' + show.format],
        ['Seats',show.seats.join(', ')],
        ['Bundle total',price(total)],
        ['Per seat',parts.every(p=>p===parts[0]) ? price(parts[0]!) : parts.map(price).join(' + ')],
        ['Closes',showDay(show.startsAt-cutoff) + ' · ' + showTime(show.startsAt-cutoff) + ' IST'],
      ].map(([label,value])=><div key={label} className="flex justify-between gap-2">
        <dt>{label}</dt><dd>{value}</dd>
      </div>)}
    </dl>
  </>
}

function savedFilters() {
  try {
    const saved = JSON.parse(sessionStorage.getItem('discovery') || '{}')
    if (Object.keys(blank).every(k=>typeof saved[k] === 'string')) return saved as Filters
  } catch { /* Private browsing may block storage. */ }
  return blank
}

export function Discovery<T extends Show>({ shows, now, choose, live=false, list, watch }: {
  shows:T[], now:number, choose:(show:T)=>void, live?:boolean, list?:(swap:boolean)=>void, watch?:(filters:Filters)=>void
}) {
  const search = useRef<HTMLInputElement>(null)
  const [guide,explain] = useState<'offer'|'swap'|null>(null)
  const [filters,set] = useState<Filters>(savedFilters)
  const { query,date,count,language,format,theatre,max,from,to } = filters
  function change(next:Partial<Filters>) {
    const updated = {...filters,...next}
    set(updated)
    try { sessionStorage.setItem('discovery',JSON.stringify(updated)) } catch { /* Filters stay in memory. */ }
  }
  const days = [...new Set(shows.map(s=>showDay(s.startsAt)))]
  const more = [language,format,theatre,max,from,to].filter(Boolean).length
  const [expanded,expand] = useState(Boolean(more))
  const results = discover(shows,filters,now)
  const invalid = max && paise(max) === null ? 'Enter a total with up to two decimal places.' :
    from && to && from>to ? 'End time must be at or after start time.' : ''
  return <>
    <section className="cinema" aria-labelledby="browse-heading">
      <p className="eyebrow">{live ? 'Simulation · Hyderabad' : 'Sample bookings · Read only'}</p>
      <h1 id="browse-heading">Movie ticket exchange<span>.</span></h1>
      <p>Explore Hyderabad showtimes with fictional bookings. No payments.</p>
      <div className="intents">
        <button onClick={()=>search.current?.focus()}><Search size={17} aria-hidden="true"/>Find tickets</button>
        <button onClick={()=>list ? list(false) : explain('offer')}><Ticket size={17} aria-hidden="true"/>List tickets</button>
        <button onClick={()=>list ? list(true) : explain('swap')}><ArrowLeftRight size={17} aria-hidden="true"/>Swap tickets</button>
      </div>
    </section>
    {guide && <Modal close={()=>explain(null)}>
      <p className="eyebrow">Read-only preview</p>
      <h2 id="detail">{guide==='offer'?'List tickets':'Swap tickets'}</h2>
      {guide==='offer' ? <ol className="steps">
        <li><b>Choose a booking</b>In the interactive demo, open Wallet and choose Create offer.</li>
        <li><b>Set the total</b>Keep seats together. For example, two ₹300 seats can be listed together for up to ₹600.</li>
        <li><b>Review requests</b>Approve one request in Activity to start a temporary hold.</li>
      </ol> : <ol className="steps">
        <li><b>Choose List for swap in Wallet</b>Try Last Mile in both demo roles. Choose the cinemas and times you would accept.</li>
        <li><b>Check Watches</b>Both people must want each other’s show. Film, date, language, format, seat count and face value must match.</li>
        <li><b>Propose a swap</b>Approval holds both bookings. Confirmation exchanges them together in the simulation.</li>
      </ol>}
      <button className="action" onClick={()=>explain(null)}>Back to shows</button>
    </Modal>}
      <div className="filters" role="search">
        <label className="search"><Search size={21} />
          <input ref={search} type="search" value={query} aria-label="Movie, cinema or language" placeholder="Movie, cinema or language"
            onChange={e => change({query:e.target.value})} />
        </label>
        <label><CalendarDays size={19} />
          <select aria-label="Show date" value={date} onChange={e => change({date:e.target.value})}>
            <option value="">All dates</option>
            {date && !days.includes(date) && <option>{date}</option>}
            {days.map(d => <option key={d}>{d}</option>)}
          </select><ChevronDown size={16} />
        </label>
        <label><Users size={19} />
          <select aria-label="Seat count" value={count} onChange={e => change({count:e.target.value})}>
            <option value="">Any seats</option>
            {[1, 2, 3].map(n => <option key={n} value={n}>{n} seat{n > 1 && 's'}</option>)}
          </select><ChevronDown size={16} />
        </label>
      </div>
    <div className="filter-tools">
      <button aria-expanded={expanded} aria-controls={expanded ? 'additional-filters' : undefined} onClick={()=>expand(!expanded)}><SlidersHorizontal size={16} />
        More filters{more ? ' (' + more + ')' : ''}</button>
      {watch && <button className="save-search" onClick={()=>watch(filters)}><Bookmark size={16} aria-hidden="true"/>Save watch</button>}
      {Object.values(filters).some(Boolean) && <button onClick={()=>change(blank)}>Clear filters</button>}
    </div>
    {expanded && <div className="extras filter-panel" id="additional-filters">
      {(['language','format','theatre'] as const).map(k=>
        <label key={k}>{k === 'theatre' ? 'Cinema' : k === 'format' ? 'Format' : 'Language'}
          <select value={filters[k]} onChange={e=>change({[k]:e.target.value})}>
            <option value="">Any</option>
            {[...new Set([...shows.map(s=>s[k]),filters[k]])].filter(Boolean).sort().map(v=><option key={v}>{v}</option>)}
          </select>
        </label>)}
      <label>Max total (₹)<input value={max} inputMode="decimal" placeholder="Any" aria-invalid={Boolean(max && paise(max) === null)} onChange={e=>change({max:e.target.value})} /></label>
      <label>From (IST)<input type="time" value={from} onChange={e=>change({from:e.target.value})} /></label>
      <label>Until (IST)<input type="time" value={to} onChange={e=>change({to:e.target.value})} /></label>
    </div>}
    {invalid && <p className="filter-error" role="alert">{invalid}</p>}
    <div className="summary flex items-center justify-between">
      <h2 aria-live="polite">{results.length} {results.length === 1 ? 'show' : 'shows'}</h2>
      <span>Earliest first · IST</span>
    </div>
      <div className="shows">
        {results.map(s => <button key={s.id} className="show" onClick={() => choose(s)}>
          <Poster show={s} />
          <span className="info">
            <span className="title">{s.title}<ArrowUpRight size={19} aria-hidden="true" /></span>
            <span className="meta">{s.language} · {s.format}</span>
            <strong>{showDay(s.startsAt)} · {showTime(s.startsAt)}</strong>
            <span className="meta">{s.theatre}</span>
            <span className="row">
              <span className="seat-count"><Users size={15} aria-hidden="true"/>{s.seats.length === 1 ? '1 seat' : s.seats.length + ' together'}</span>
              <span><b>{price(s.totalPaise)}</b> total</span>
            </span>
          </span>
        </button>)}
      </div>
      {!results.length && <div className="empty">
        <Search size={26} aria-hidden="true" />
        <h3>No shows match.</h3>
        <p>{watch ? 'Save a watch to get notified when compatible tickets appear.' : 'Try a different movie, date or seat count.'}</p>
      </div>}
  </>
}
