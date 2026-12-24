import { useEffect, useRef, useState } from 'react'
import type { ReactNode } from 'react'
import { ArrowUpRight, CalendarDays, ChevronDown, Search, Users, X, SlidersHorizontal, Bookmark, Ticket } from 'lucide-react'
import { cutoff, price, showDay, showTime } from './catalog.ts'
import type { Show } from './catalog.ts'
import { blank, discover, paise, splitPrice } from './market.ts'
import type { Booking, Filters } from './market.ts'

export function Poster({ show }: { show: Pick<Show,'title' | 'style'> }) {
  return <div aria-hidden="true" className={'poster ' + show.style}>
    <i /><b>{show.title}</b>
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
  shows:T[], now:number, choose:(show:T)=>void, live?:boolean, list?:()=>void, watch?:(filters:Filters)=>void
}) {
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
    <div className="headline discovery-head"><div>
      <p className="eyebrow">{live ? 'Sample offers · Hyderabad' : 'Sample bookings · Read only'}</p>
      <h1>Find movie tickets<span>.</span></h1>
      <p className="subheading">Find unused bookings, save your preferences or swap showtimes. This is a simulation — no real tickets or payments.</p>
    </div>{list && <button className="action" onClick={list}><Ticket size={19} aria-hidden="true"/>List tickets</button>}</div>
      <div className="filters" role="search">
        <label className="search"><Search size={21} />
          <input type="search" value={query} aria-label="Movie, cinema or language" placeholder="Movie, cinema or language"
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
      <div className="grid grid-cols-1 gap-4 lg:grid-cols-2">
        {results.map(s => <button key={s.id} className="show" onClick={() => choose(s)}>
          <Poster show={s} />
          <span className="info">
            <span className="title">{s.title}<ArrowUpRight size={19} aria-hidden="true" /></span>
            <span className="meta">{s.language} · {s.format}</span>
            <strong>{showDay(s.startsAt)} · {showTime(s.startsAt)}</strong>
            <span className="meta">{s.theatre}</span>
            <span className="row">
              <span>{s.seats.length === 1 ? '1 seat' : s.seats.length + ' together'}</span>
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
