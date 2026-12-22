import { StrictMode, useEffect, useRef, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { Account } from './Account.tsx'
import { ArrowUpRight, CalendarDays, ChevronDown, MapPin, Search, Ticket, Users, X } from 'lucide-react'
import { findShows, price, sampleShows, showDay, showTime } from './catalog.ts'
import type { Show } from './catalog.ts'
import './styles.css'

function Poster({ show }: { show: Show }) {
  return <div aria-hidden="true" className={'poster ' + show.style}>
    <i /><b>{show.title}</b>
  </div>
}

function Details({ show, close }: { show: Show, close: () => void }) {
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
  return <dialog aria-labelledby="detail" ref={ref} onCancel={close}
    onClick={e => { if (e.target === e.currentTarget) close() }}>
    <div className="detail">
      <button className="close" aria-label="Close details" onClick={close}><X size={20} /></button>
      <p className="eyebrow">Sample booking</p>
      <h2 id="detail">{show.title}</h2>
      <p>{show.theatre}</p>
      <dl>
        {[
          ['When', showDay(show.startsAt) + ' · ' + showTime(show.startsAt) + ' IST'],
          ['Screening', show.language + ' · ' + show.format],
          ['Seats', show.seats.join(', ')],
          ['Bundle total', price(show.totalPaise)],
        ].map(([label, value]) => <div key={label} className="flex justify-between gap-2">
          <dt>{label}</dt><dd>{value}</dd>
        </div>)}
      </dl>
      <p className="text-sm">Fictional booking for preview only. No payment or admission.</p>
    </div>
  </dialog>
}

function App() {
  const [now, setNow] = useState(Date.now)
  const [shows] = useState(() => sampleShows(now))
  const [query, setQuery] = useState('')
  const [date, setDate] = useState('')
  const [count, setCount] = useState('')
  const [selected, select] = useState<Show | null>(null)
  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), 30000)
    return () => window.clearInterval(timer)
  }, [])
  const days = [...new Set(shows.map(s => showDay(s.startsAt)))]
  const results = findShows(shows, query, date, count, now)
  function clear() { setDate(''); setCount(''); setQuery('') }

  return <>
    <header><div className="wrap flex items-center justify-between">
      <div className="brand flex items-center gap-2"><span><Ticket size={23} /></span>SlotCycle</div>
      <div className="city flex items-center gap-1.5"><MapPin size={17} />Hyderabad</div>
    </div></header>
    <main className="wrap">
      <Account />
      <p className="eyebrow">Sample bookings · Read only</p>
      <h1>Find a show<span>.</span></h1>
      <div className="filters" role="search">
        <label className="search"><Search size={21} />
          <input type="search" value={query} aria-label="Movie, cinema or language" placeholder="Movie, cinema or language"
            onChange={e => setQuery(e.target.value)} />
        </label>
        <label><CalendarDays size={19} />
          <select aria-label="Show date" value={date} onChange={e => setDate(e.target.value)}>
            <option value="">All dates</option>
            {days.map(d => <option key={d}>{d}</option>)}
          </select><ChevronDown size={16} />
        </label>
        <label><Users size={19} />
          <select aria-label="Seat count" value={count} onChange={e => setCount(e.target.value)}>
            <option value="">Any seats</option>
            {[1, 2, 3].map(n => <option key={n} value={n}>{n} seat{n > 1 && 's'}</option>)}
          </select><ChevronDown size={16} />
        </label>
      </div>
      <div className="summary flex items-center justify-between">
        <h2 aria-live="polite">{results.length} {results.length === 1 ? 'show' : 'shows'}</h2>
        {(query || date || count) ? <button onClick={clear}>Clear filters</button> : <span>Earliest first · IST</span>}
      </div>
      <div className="grid grid-cols-1 gap-4 lg:grid-cols-2">
        {results.map(s => <button key={s.id} className="show" onClick={() => select(s)}>
          <Poster show={s} />
          <span className="info">
            <span className="title">{s.title}<ArrowUpRight size={19} /></span>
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
      {!results.length && <p className="empty">No shows match these filters. Try a different date or seat count.</p>}
    </main>
    {selected && <Details show={selected} close={() => select(null)} />}
  </>
}

createRoot(document.getElementById('root')!).render(<StrictMode><App /></StrictMode>)
