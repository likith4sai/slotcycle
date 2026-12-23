import { useEffect, useRef, useState } from 'react'
import { Compass, Wallet, Inbox, RefreshCw } from 'lucide-react'
import { Discovery, Modal, Poster, Summary } from './Discovery.tsx'
import { price, showDay, showTime, cutoff } from './catalog.ts'
import { paise, snapshot } from './market.ts'
import type { Activity, Booking, Intent, Offer, Snapshot } from './market.ts'
import type { Identity, SessionClient } from './session.ts'

type Selection = { kind:'edit' | 'withdraw', row:Booking } | { kind:'request', row:Offer }
  | { kind:'approve' | 'confirm' | 'cancel', row:Activity }
type Submit = (action:string, params:Intent['params'])=>void

function Editor({ booking, submit }: { booking:Booking, submit:Submit }) {
  const editing = booking.status === 'active'
  const [amount,setAmount] = useState((booking.totalPaise/100).toFixed(2))
  const [review,setReview] = useState(false)
  const total = paise(amount)
  const valid = total !== null && total > 0 && total <= booking.face
  const error = !valid ? 'Enter ₹0.01 to ' + price(booking.face) + ' with up to two decimal places.' :
    editing && total === booking.totalPaise ? 'Enter a different price to make a change.' : ''
  return <form onSubmit={e=>{
    e.preventDefault()
    if (error || !valid) return
    if (!review) return setReview(true)
    submit(editing ? 'revise_listing' : 'publish_listing',{
      booking_id:booking.booking, expected_version:booking.version, total_paise:total,
    })
  }}>
    <p className="eyebrow">{review ? 'Review offer' : editing ? 'Edit price' : 'New offer'}</p>
    <Summary show={booking} total={valid ? total : booking.totalPaise} />
    {!review && <label className="amount">Bundle price (₹)
      <input value={amount} inputMode="decimal" maxLength={12} autoComplete="off"
        aria-describedby="limit" aria-invalid={Boolean(error)}
        onChange={e=>setAmount(e.target.value)} />
    </label>}
    <p id="limit" className="hint">Face value {price(booking.face)} · All seats stay together.</p>
    {error && !review && <p role="alert">{error}</p>}
    {editing && <p className="hint">Changing the price closes pending requests. Seekers must request again.</p>}
    {review && <p className="hint">This is a simulated offer. No payment or real ticket transfer.</p>}
    <div className="actions">
      {review && <button className="minor" type="button" onClick={()=>setReview(false)}>Back</button>}
      <button className="action" disabled={Boolean(error)} type="submit">
        {review ? editing ? 'Save price' : 'Publish offer' : 'Review offer'}
      </button>
    </div>
  </form>
}

function Decision({ selected,submit,requested }: {selected:Selection,submit:Submit,requested:boolean}) {
  if (selected.kind === 'edit') return <Editor booking={selected.row} submit={submit} />
  const {kind,row} = selected
  const [label,help] = {
    request:['Request tickets','A request does not reserve seats. The holder chooses which request to approve.'],
    withdraw:['Withdraw offer','This removes the offer and closes pending requests. You can list it again before cutoff.'],
    approve:['Approve request','This closes competing requests. The seeker has up to five minutes to confirm, ending no later than the cutoff.'],
    confirm:['Confirm handoff','This completes the simulated handoff. The booking cannot be listed again.'],
    cancel:['Cancel hold','This releases the seats. An eligible offer reopens without promoting earlier requests.'],
  }[kind]
  function act() {
    const expected_version = row.version
    if (kind === 'withdraw') submit('withdraw_listing',{booking_id:(row as Booking).booking,expected_version})
    else if (kind === 'request') submit('request_offer',{listing_id:row.id!,expected_version})
    else if (kind === 'approve') submit('approve_proposal',{proposal_id:row.id!,expected_version})
    else submit(kind+'_reservation',{reservation_id:(row as Activity).reservation!,expected_version})
  }
  return <>
    <p className="eyebrow">Sample booking</p>
    <Summary show={row} total={row.totalPaise} />
    {requested ? <p role="status">Request sent. Check Activity for updates.</p> :
      <><p className="hint">{help}</p><div className="actions">
        <button className="action" onClick={act}>{label}</button>
      </div></>}
  </>
}

const statusLabels:Record<string,string> = {
  available:'Ready to list', active:'Listed', pending:'Requested', held:'On hold',
  changed:'Price changed', withdrawn:'Withdrawn', completed:'Completed', conflict:'Another request approved',
  expired:'Expired', cancelled:'Cancelled',
}

function TicketRow({row,now,choose}: {row:Booking | Activity, now:number, choose:(selection:Selection)=>void}) {
  const wallet = 'booking' in row
  const seconds = !wallet && row.expires ? Math.max(0,Math.ceil((row.expires-now)/1000)) : null
  const expired = (row.status === 'held' && seconds === 0) ||
    (['available','active','pending','held'].includes(row.status) && row.startsAt-cutoff <= now)
  const state = expired ? 'expired' : row.status
  return <article className="show ticket-row">
    <Poster show={row} />
    <div className="info">
      <div><span className={'badge ' + state}>{state === 'pending' && !wallet && row.owner ?
        'Incoming request' : statusLabels[state]}</span></div>
      <h2 className="title">{row.title}</h2>
      <p className="meta">{row.theatre} · {row.language} · {row.format}</p>
      <strong>{showDay(row.startsAt)} · {showTime(row.startsAt)} IST</strong>
      <p className="meta">Seats {row.seats.join(', ')}</p>
      {wallet && <p className="meta">Face value {price(row.face)}</p>}
      {state !== 'available' && <p className="total">{price(row.totalPaise)} total</p>}
      {state === 'held' && seconds !== null && <p className="countdown">Time left {Math.floor(seconds/60)}m {seconds%60}s</p>}
      <div className="actions">
        {wallet && state === 'available' && <button className="action" onClick={()=>choose({kind:'edit',row})}>Create offer</button>}
        {wallet && state === 'active' && <>
          <button className="minor" onClick={()=>choose({kind:'edit',row})}>Edit price</button>
          <button className="link" onClick={()=>choose({kind:'withdraw',row})}>Withdraw</button>
        </>}
        {!wallet && row.owner && state === 'pending' &&
          <button className="action" onClick={()=>choose({kind:'approve',row})}>Review request</button>}
        {!wallet && state === 'held' && <>
          {!row.owner && <button className="action" onClick={()=>choose({kind:'confirm',row})}>Confirm handoff</button>}
          <button className="minor" onClick={()=>choose({kind:'cancel',row})}>Cancel hold</button>
        </>}
      </div>
    </div>
  </article>
}

const success:Record<string,string> = {
  publish_listing:'Offer published.', revise_listing:'Price updated.', withdraw_listing:'Offer withdrawn.',
  request_offer:'Request sent.', approve_proposal:'Hold started.', cancel_reservation:'Hold cancelled.',
  confirm_reservation:'Sample handoff completed.',
}
const errors:Record<string,string> = {
  STALE_VERSION:'This booking changed. Review the latest details.',
  HOLD_EXPIRED:'Time ran out. The hold has ended.',
  NO_LONGER_AVAILABLE:'That action is no longer available. Check the current status.',
  INVALID_PRICE:'Enter a positive price within the face value.',
  KEY_REUSED:'That request was already used. Check your activity.',
}

function recover(key:string): Intent | null {
  try {
    const entry = JSON.parse(sessionStorage.getItem(key) || 'null')
    if (entry && Object.hasOwn(success,entry.action) && typeof entry.params?.command_key === 'string') return entry
  } catch { /* Do not replay damaged storage. */ }
  return null
}

const tabs = ['Discover','Wallet','Activity'] as const
type Tab = typeof tabs[number]

export function Marketplace({client,identity}: {client:SessionClient,identity:Identity}) {
  const actor = 'member' in identity.actors ? identity.actors.member :
    identity.active === 'holder' ? identity.actors.holder : identity.actors.seeker
  const context = {expected_scope:identity.scope,expected_actor:actor}
  const key = 'offer:' + identity.scope + ':' + actor
  const [tab,go] = useState<Tab>(identity.active === 'holder' ? 'Wallet' : 'Discover')
  const [data,setData] = useState<Snapshot | null>(null)
  const [selected,choose] = useState<Selection | null>(null)
  const [now,tick] = useState(0)
  const [notice,notify] = useState('')
  const [failed,fail] = useState(false)
  const [saving,save] = useState(false)
  const [retry,remember] = useState(()=>recover(key))
  const clock = useRef(0)
  const writing = useRef(false)
  const generation = useRef(0)
  const attached = useRef(false)

  async function refresh() {
    if (writing.current || !attached.current) return
    const id = ++generation.current
    try {
      const next = snapshot(await client.rpc('marketplace',context))
      if (id !== generation.current) return
      clock.current = next.serverTime-performance.now()
      tick(next.serverTime)
      fail(false)
      setData(next)
    } catch {
      if (id === generation.current) {
        choose(null)
        setData(null)
        fail(true)
      }
    }
  }

  useEffect(()=>{
    attached.current = true
    const update = ()=>{ if (!document.hidden) void refresh() }
    const timer = window.setInterval(()=>tick(clock.current+performance.now()),1000)
    const polling = window.setInterval(update,30000)
    window.addEventListener('focus',update)
    document.addEventListener('visibilitychange',update)
    void refresh()
    return ()=>{
      attached.current = false
      generation.current++
      window.clearInterval(timer)
      window.clearInterval(polling)
      window.removeEventListener('focus',update)
      document.removeEventListener('visibilitychange',update)
    }
  },[])

  async function send(intent:Intent) {
    if (writing.current) return
    writing.current = true
    generation.current++
    save(true)
    notify('')
    choose(null)
    try {
      sessionStorage.setItem(key,JSON.stringify(intent))
      const result = await client.rpc(intent.action,{...intent.params,...context}) as {ok:boolean,code:string}
      if (typeof result?.ok !== 'boolean') throw Error('Unconfirmed')
      sessionStorage.removeItem(key)
      remember(null)
      notify(result.ok ? success[intent.action]! : errors[result.code] || 'Action unavailable.')
      if (result.ok) go(intent.action.endsWith('_listing') ? 'Wallet' : 'Activity')
    } catch {
      remember(intent)
    } finally {
      writing.current = false
      await refresh()
      save(false)
    }
  }
  function submit(action:string,params:Intent['params']) {
    void send({action,params:{...params,command_key:crypto.randomUUID()}})
  }

  const requests = data?.activity.filter(p=>p.status === 'pending' || p.status === 'held') || []
  return <>
    <nav className="market-nav" aria-label="Marketplace">
      {tabs.map((label,i)=>{
        const Icon = [Compass,Wallet,Inbox][i]!
        return <button key={label} aria-current={tab === label ? 'page' : undefined}
          onClick={()=>{go(label); notify('')}}>
          <Icon size={17} />{label}
          {label === 'Activity' && requests.length>0 && <b aria-hidden="true">{requests.length}</b>}
        </button>
      })}
      <button className="refresh" aria-label="Refresh offers" onClick={()=>void refresh()}><RefreshCw size={17}/></button>
    </nav>
    {notice && <p className="notice" role="status">{notice}</p>}
    {saving && <p role="status">Saving and checking the latest status…</p>}
    {retry && !saving && <div className="notice" role="alert">
      The response was lost. Check the same request again before continuing.
      <button className="minor" onClick={()=>void send(retry)}>Retry safely</button>
    </div>}
    {failed && <p role="alert">Could not load your bookings. <button className="link" onClick={()=>void refresh()}>Try again</button></p>}
    {!data && !failed && <p role="status">Loading your sample bookings…</p>}
    {data && <div inert={saving || Boolean(retry)}>
      {tab === 'Discover' ?
        <Discovery shows={data.offers} now={now} live list={()=>go('Wallet')} choose={row=>choose({kind:'request',row})} /> :
        <>
          <p className="eyebrow">Simulation only · No payments</p>
          <h1>{tab === 'Wallet' ? 'My wallet' : 'Activity'}<span>.</span></h1>
          <p className="guide">{tab === 'Wallet' ?
            'Offer a whole booking at or below its face value. Listings close 15 minutes before showtime.' :
            'Requests do not reserve seats. A hold starts when the holder approves.'}
            {identity.kind === 'demo' && ' Switch roles above to see the other side.'}</p>
          <div className="grid grid-cols-1 gap-4 lg:grid-cols-2">
            {tab === 'Wallet' ? data.wallet.map(row=>
              <TicketRow key={row.booking} row={row} now={now} choose={choose}/>) :
              data.activity.map(row=><TicketRow key={row.id} row={row} now={now} choose={choose}/>)}
          </div>
          {tab === 'Activity' && !data.activity.length && <p className="empty">Your requests and holds will appear here.</p>}
        </>}
    </div>}
    {selected && <Modal close={()=>choose(null)}>
      <Decision selected={selected} submit={submit}
        requested={selected.kind === 'request' && requests.some(r=>r.listing === selected.row.id)} />
    </Modal>}
  </>
}
