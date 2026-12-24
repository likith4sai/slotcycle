import type { ReactNode } from 'react'
import { DraftKey, useDraft } from './drafts.ts'
import { Alerts, Watches, WatchEditor } from './Watches.tsx'
import type { Draft } from './Watches.tsx'
import type { Watch, Notice } from './market.ts'
import { SafetyForm, ReviewQueue } from './Safety.tsx'
import type { SafetyDialog } from './Safety.tsx'
import { RateLimitError } from './session.ts'
import { currentMatch, currentSwap, deadline, priority, swapLegs } from './market.ts'
import { SwapEditor, SwapLeg, SwapMatches } from './Swaps.tsx'
import { useEffect, useRef, useState } from 'react'
import { Compass, Wallet, Inbox, Bookmark, Bell, RefreshCw } from 'lucide-react'
import { Discovery, Modal, Poster, Summary } from './Discovery.tsx'
import { price, showDay, showTime, cutoff } from './catalog.ts'
import { paise, snapshot } from './market.ts'
import type { Activity, Booking, Intent, Offer, Snapshot, SwapMatch } from './market.ts'
import type { Identity, SessionClient } from './session.ts'

type Selection = SafetyDialog | { kind:'edit' | 'withdraw', row:Booking } | { kind:'request', row:Offer, watch?:Watch }
  | { kind:'approve' | 'confirm' | 'cancel' | 'decline' | 'retract', row:Activity }
  | { kind:'swap-edit' | 'swap-withdraw', row:Booking } | { kind:'swap-propose', row:Booking, match:SwapMatch }
type Submit = (action:string, params:Intent['params'])=>void

function Editor({ booking, submit }: { booking:Booking, submit:Submit }) {
  const editing = booking.status === 'active'
  const [amount,setAmount] = useDraft((booking.totalPaise/100).toFixed(2))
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

function Decision({ selected,submit,requested,choose,demo }: {selected:Selection,submit:Submit,requested:boolean,choose:(s:Selection)=>void,demo:boolean}) {
  if (selected.kind==='report'||selected.kind==='review') return <SafetyForm dialog={selected} submit={submit} demo={demo}/>
  const swapSubmit = (operation:string,args:Record<string,unknown>)=>submit('swap_command',{operation,args})
  if (selected.kind==='swap-edit') return <SwapEditor row={selected.row} submit={swapSubmit}/>
  if (selected.kind==='swap-withdraw') return <>
    <h2 id="detail">Withdraw swap?</h2>
    <SwapLeg label="Your booking" show={selected.row}/>
    <p className="hint">This closes pending proposals. You can list the booking again before cutoff.</p>
    <button className="action" onClick={()=>swapSubmit('withdraw',{booking:selected.row.booking,version:selected.row.version})}>Withdraw swap</button>
  </>
  if (selected.kind==='swap-propose') return <>
    <h2 id="detail">Propose swap</h2>
    <SwapLeg label="You give" show={selected.row}/>
    <SwapLeg label="You receive" show={selected.match.other}/>
    <p className="hint">Both preferences match. A proposal is not a reservation; the other holder must approve. No cash or real ticket transfer.</p>
    <button className="action" disabled={requested} onClick={()=>swapSubmit('propose',{
      own:selected.match.own,ownVersion:selected.match.ownVersion,other:selected.match.other.id,otherVersion:selected.match.other.version,
    })}>{requested?'Proposal already pending':'Propose swap'}</button>
    <button className="link" onClick={()=>choose({kind:'report',target:selected.match.other})}>Report listing</button>
  </>
  if (selected.kind === 'edit') return <Editor booking={selected.row} submit={submit} />
  const {kind,row} = selected
  if ('counter' in row && row.counter) {
    const legs=swapLegs(row)!
    const labels={approve:'Approve swap',confirm:'Confirm swap',cancel:'Cancel swap hold',decline:'Decline swap',retract:'Withdraw proposal'} as const
    const action=kind as keyof typeof labels
    if (!labels[action]) return null
    return <>
      <h2 id="detail">{labels[action]}</h2>
      <SwapLeg label="You give" show={legs.give}/>
      <SwapLeg label="You receive" show={legs.receive}/>
      <p className="hint">{action==='approve'?'Both bookings are held together until the requester confirms or the earliest deadline expires.' :
        action==='confirm'?'Complete the simulated exchange. Neither booking can be listed again.' :
        action==='cancel'?'Release both bookings together. Eligible listings reopen.' : 'Close this proposal without holding either booking.'}</p>
      <button className="action" onClick={()=>swapSubmit(action,{id:(action==='confirm'||action==='cancel')?row.reservation:row.id,version:row.version})}>{labels[action]}</button>
    </>
  }
  if (kind==='decline'||kind==='retract') return <>
    <Summary show={row} total={row.totalPaise} />
    <p className="hint">Only this request will close. The listing and other requests stay open.</p>
    <button className="action" onClick={()=>submit(kind==='decline'?'decline_request':'withdraw_request',
      {proposal_id:row.id,expected_version:row.version})}>{kind==='decline'?'Decline request':'Withdraw request'}</button>
  </>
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
    else if (selected.kind === 'request' && selected.watch) submit('watch_command',{
      operation:'request',args:{id:selected.watch.id,version:selected.watch.version,listing:row.id,listingVersion:expected_version},
    })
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
    {selected.kind==='request' && <button className="link" onClick={()=>choose({kind:'report',target:selected.row})}>Report listing</button>}
  </>
}

const statusLabels:Record<string,string> = {
  requested:'Requested', approved:'Hold started', removed:'Removed', available:'Ready to list', active:'Listed', pending:'Requested', held:'On hold',
  changed:'Price changed', withdrawn:'Withdrawn', declined:'Declined', completed:'Completed', conflict:'Another request approved',
  expired:'Expired', cancelled:'Cancelled',
}

function TicketRow({row,now,choose,demand}: {demand?:number, row:Booking | Activity, now:number, choose:(selection:Selection)=>void}) {
  const wallet = 'booking' in row
  const swap = wallet ? !!row.swapPreferences : !!row.counter
  const legs = !wallet ? swapLegs(row) : null
  const seconds = !wallet && row.expires ? Math.max(0,Math.ceil((row.expires-now)/1000)) : null
  const end = wallet ? row.startsAt-cutoff : deadline(row)
  const expired = (row.status === 'held' && seconds === 0) ||
    (['available','active','pending','held'].includes(row.status) && end <= now)
  const state = expired ? 'expired' : row.status
  return <article className={'show ticket-row'+(legs?' has-swap':'')}>
    <Poster show={row} />
    <div className="info">
      <div><span className={'badge ' + state}>{state === 'pending' && !wallet && row.owner ?
        (swap?'Incoming swap':'Incoming request') : swap && state==='changed' ? 'Preferences changed' : statusLabels[state]}</span></div>
      <h2 className="title">{row.title}</h2>
      <p className="meta">{row.theatre} · {row.language} · {row.format}</p>
      <strong>{showDay(row.startsAt)} · {showTime(row.startsAt)} IST</strong>
      <p className="meta">Seats {row.seats.join(', ')}</p>
      {wallet && <p className="meta">Face value {price(row.face)}</p>}
      {wallet && swap && <p className="meta">Swap · No cash adjustment</p>}
      {wallet && !swap && state==='active' && <p className="meta">{demand || 0} interested {demand===1?'person':'people'}</p>}
      {state !== 'available' && !swap && <p className="total">{price(row.totalPaise)} total</p>}
      {legs && <div className="swap-pair"><SwapLeg label="You give" show={legs.give}/><SwapLeg label="You receive" show={legs.receive}/></div>}
      {['active','pending'].includes(state) && <p className="meta">Closes {showDay(end)} · {showTime(end)} IST</p>}
      {!wallet && state==='held' && seconds!==null && <>
        <p className="meta">{row.owner?'Waiting for confirmation':'Confirm'} by {showTime(end)} IST</p>
        <p className={seconds<=60?'countdown urgent':'countdown'} role="timer">Time left {Math.floor(seconds/60)}m {seconds%60}s</p>
        <span className="sr-only" role="status">{seconds<=60?'Less than a minute left to confirm.':''}</span>
      </>}
      {!wallet && !!row.timeline?.length && <details className="timeline">
        <summary>Request history</summary>
        <ol>{row.timeline.map((event,index)=><li key={index}>
          {event.action==='changed' && swap?'Preferences changed':statusLabels[event.action] ?? event.action}
          <time dateTime={event.at}>{showDay(Date.parse(event.at))} · {showTime(Date.parse(event.at))} IST</time>
        </li>)}</ol>
      </details>}
      <div className="actions">
        {wallet && state === 'available' && <><button className="action" onClick={()=>choose({kind:'edit',row})}>Create offer</button>
          <button className="minor" onClick={()=>choose({kind:'swap-edit',row})}>List for swap</button></>}
        {wallet && state === 'active' && <>
          <button className="minor" onClick={()=>choose({kind:swap?'swap-edit':'edit',row})}>{swap?'Edit preferences':'Edit price'}</button>
          <button className="link" onClick={()=>choose({kind:swap?'swap-withdraw':'withdraw',row})}>Withdraw</button>
        </>}
        {!wallet && row.owner && state === 'pending' && <>
          <button className="action" onClick={()=>choose({kind:'approve',row})}>{swap?'Review swap':'Review request'}</button>
          <button className="minor" onClick={()=>choose({kind:'decline',row})}>Decline</button>
        </>}
        {!wallet && !row.owner && state==='pending' && <button className="minor" onClick={()=>choose({kind:'retract',row})}>{swap?'Withdraw proposal':'Withdraw request'}</button>}
        {!wallet && row.reportListing && row.reportVersion && ['pending','held'].includes(state) &&
          <button className="link" onClick={()=>choose({kind:'report',target:{id:row.reportListing!,version:row.reportVersion!,title:row.title}})}>Report listing</button>}
        {!wallet && state === 'held' && <>
          {!row.owner && <button className="action" onClick={()=>choose({kind:'confirm',row})}>{swap?'Confirm swap':'Confirm handoff'}</button>}
          <button className="minor" onClick={()=>choose({kind:'cancel',row})}>{swap?'Cancel swap hold':'Cancel hold'}</button>
        </>}
      </div>
    </div>
  </article>
}

const success:Record<string,string> = {
  decline_request:'Request declined.', withdraw_request:'Request withdrawn.',
  safety_command:'Report submitted.', watch_command:'Watch saved.', swap_command:'Swap updated.',
  publish_listing:'Offer published.', revise_listing:'Price updated.', withdraw_listing:'Offer withdrawn.',
  request_offer:'Request sent.', approve_proposal:'Hold started.', cancel_reservation:'Hold cancelled.',
  confirm_reservation:'Sample handoff completed.',
}
const errors:Record<string,string> = {
  ALREADY_REPORTED:'You already have an open report for this listing.', INVALID_REPORT:'Choose a valid reason.',
  INVALID_SWAP:'Check the swap preferences and try again.',
  DUPLICATE_WATCH:'You already have this watch.',INVALID_WATCH:'Check the watch date, time and filters.',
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

const tabs = ['Discover','Wallet','Watches','Activity','Alerts'] as const
type Tab = typeof tabs[number]

export function Marketplace({client,identity,fallback,muted}: {client:SessionClient,identity:Identity,fallback:ReactNode,muted:boolean}) {
  const actor = 'member' in identity.actors ? identity.actors.member :
    identity.active === 'holder' ? identity.actors.holder : identity.actors.seeker
  const context = {expected_scope:identity.scope,expected_actor:actor}
  const key = 'offer:' + identity.scope + ':' + actor
  const [tab,go] = useState<Tab>(identity.active === 'holder' ? 'Wallet' : 'Discover')
  const [data,setData] = useState<Snapshot | null>(null)
  const [selected,choose] = useState<Selection | null>(null)
  const [draft,edit] = useState<Draft | null>(null)
  const draftKey = draft ? key+':watch:'+(draft.saved ? draft.saved.id+':'+draft.saved.version : 'new') :
    selected && (selected.kind==='edit'||selected.kind==='swap-edit') ?
      key+':'+selected.kind+':'+selected.row.booking+':'+selected.row.version : ''
  function dismiss() {
    if (draftKey) sessionStorage.removeItem(draftKey)
    choose(null)
    edit(null)
  }
  const [focusId,focus] = useState('')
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
        edit(null)
        setData(null)
        fail(true)
      }
    }
  }

  useEffect(()=>{
    attached.current = true
    const update = ()=>{ if (!document.hidden) void refresh() }
    const timer = window.setInterval(()=>tick(clock.current+performance.now()),1000)
    window.addEventListener('online',update)
    const polling = window.setInterval(update,30000)
    window.addEventListener('focus',update)
    document.addEventListener('visibilitychange',update)
    void refresh()
    return ()=>{
      attached.current = false
      generation.current++
      window.clearInterval(timer)
      window.clearInterval(polling)
      window.removeEventListener('online',update)
      window.removeEventListener('focus',update)
      document.removeEventListener('visibilitychange',update)
    }
  },[])

  useEffect(()=>{
    if (!data) return
    const remaining = data.activity.filter(row=>row.status==='held' || row.status==='pending')
      .map(row=>deadline(row)-data.serverTime).filter(ms=>ms>0)
    if (!remaining.length) return
    const timer = window.setTimeout(()=>{ if (!document.hidden) void refresh() },Math.min(...remaining)+50)
    return ()=>window.clearTimeout(timer)
  },[data])

  async function send(intent:Intent) {
    if (writing.current) return
    writing.current = true
    generation.current++
    if (intent.params.operation!=='read') focus('')
    save(true)
    notify('')
    choose(null)
    edit(null)
    try {
      sessionStorage.setItem(key,JSON.stringify(intent))
      const result = await client.rpc(intent.action,{...intent.params,...context}) as {ok:boolean,code:string}
      if (typeof result?.ok !== 'boolean') throw Error('Unconfirmed')
      sessionStorage.removeItem(key)
      remember(null)
      if (result.ok && intent.draft?.startsWith(key+':')) sessionStorage.removeItem(intent.draft)
      const op = intent.params.operation
      if (result.ok && intent.action==='safety_command') {
        if (op!=='read') notify(op==='report' ? 'Report submitted.' : op==='remove' ? 'Listing removed.' : 'Report dismissed.')
      } else if (result.ok && intent.action==='swap_command') {
        const messages:Record<string,string>={publish:'Swap listed.',revise:'Swap preferences updated.',withdraw:'Swap withdrawn.',
          propose:'Swap proposal sent.',approve:'Both bookings held.',confirm:'Sample swap completed.',cancel:'Both bookings released.',
          decline:'Swap declined.',retract:'Proposal withdrawn.'}
        notify(messages[String(op)] || 'Swap updated.')
        go(op==='publish'||op==='revise'||op==='withdraw'?'Wallet':'Activity')
      } else if (result.ok && op) {
        if (op==='request') {
          notify('Request sent.')
          go('Activity')
        } else if (op!=='read') {
          notify(op==='close'?'Watch removed.':'Watch saved.')
          go('Watches')
        }
      } else notify(result.ok ? success[intent.action]! : errors[result.code] || 'Action unavailable.')
      if (result.ok && !op) go(intent.action.endsWith('_listing') ? 'Wallet' : 'Activity')
    } catch (error) {
      if (error instanceof RateLimitError) {
        sessionStorage.removeItem(key)
        remember(null)
        notify(error.message)
      } else remember(intent)
    } finally {
      writing.current = false
      await refresh()
      save(false)
    }
  }
  function submit(action:string,params:Intent['params']) {
    void send({action,draft:draftKey,params:{...params,command_key:crypto.randomUUID()}})
  }

  function act(operation:string,args:Record<string,unknown>) {
    submit('watch_command',{operation,args})
  }
  function visit(n:Notice) {
    if (!data || writing.current) return
    if (n.action==='removed' && !n.proposal) {
      if (!n.read) submit('safety_command',{operation:'read',subject_id:n.id,expected_version:1,reason_code:'read'})
      focus('')
      go(n.mine?'Wallet':'Activity')
      return
    }
    if (!n.read) act('read',{id:n.id})
    if (n.proposal) {
      focus(n.proposal)
      go('Activity')
    } else if(n.action==='swap_match') {
      const match=data.swapMatches.find(m=>m.own===n.swapOwn && m.other.id===n.listing)
      const own=match && currentSwap(data,match,now)
      go('Watches')
      if (match && own) choose({kind:'swap-propose',row:own,match})
    } else {
      const watch=data.watches.find(w=>w.id===n.watch)
      const row=watch && currentMatch(data,watch,n.listing)
      go('Watches')
      if (watch && row && row.startsAt-cutoff>now) choose({kind:'request',row,watch})
    }
  }
  const unread = data?.alerts.filter(n=>!n.read).length || 0
  const requests = data?.activity.filter(p=>priority(p,now)<4) || []
  const activity = data?.activity.filter(row=>!focusId || row.id===focusId).sort((a,b)=>{
    const rank=priority(a,now)
    return rank-priority(b,now) || (rank===4 ? 0 : deadline(a)-deadline(b))
  }) ?? []
  const ended = selected && 'row' in selected &&
    ('owner' in selected.row ? deadline(selected.row) : Math.min(selected.row.startsAt,
      selected.kind==='swap-propose'?selected.match.other.startsAt:Infinity)-cutoff)<=now
  const wallet = (swap:boolean)=>{
    go('Wallet')
    notify(swap?'Choose List for swap, then check Watches for mutual matches.':'Choose Create offer on a booking that is ready to list.')
  }
  return <>
    {!failed && <nav className="market-nav" aria-label="Marketplace">
      {tabs.map((label,i)=>{
        const Icon = [Compass,Wallet,Bookmark,Inbox,Bell][i]!
        return <button key={label} aria-current={tab === label ? 'page' : undefined}
          aria-describedby={label === 'Alerts' && unread ? 'unread-count' : label === 'Activity' && requests.length ? 'request-count' : undefined}
          onClick={()=>{go(label); focus(''); notify(''); void refresh()}}>
          <Icon size={19} aria-hidden="true" /><span>{label}</span>
          {label === 'Alerts' && unread>0 && <b aria-hidden="true">{unread}</b>}
          {label === 'Activity' && requests.length>0 && <b aria-hidden="true">{requests.length}</b>}
        </button>
      })}
      <button className="refresh" aria-label="Refresh offers" onClick={()=>void refresh()}><RefreshCw size={19} aria-hidden="true"/></button>
    </nav>}
    <span className="sr-only" id="unread-count">{unread} unread alerts</span>
    <span className="sr-only" id="request-count">{requests.length} active requests or holds</span>
    {data?.reviews && data.reviews.length>0 && tab!=='Activity' &&
      <button className="link" onClick={()=>{focus('');go('Activity')}}>Review reports ({data.reviews.length})</button>}
    {!failed && notice && <p className="notice" role="status">{notice}</p>}
    {saving && <p role="status">Saving and checking the latest status…</p>}
    {retry && !saving && <div className="notice" role="alert">
      The response was lost. Check the same request again before continuing.
      <button className="minor" onClick={()=>void send(retry)}>Retry safely</button>
    </div>}
    {failed && <><p className="notice" role="alert">Your bookings are unavailable. Only read-only examples are shown.
      <button className="link" onClick={()=>void refresh()}>Try again</button></p>{fallback}</>}
    {!data && !failed && <p role="status">Loading your sample bookings…</p>}
    {data && <div className="market-content" aria-busy={saving} inert={saving || Boolean(retry)}>
      {tab === 'Watches' ? <><Watches data={data} now={now} act={act} edit={edit}
        open={(row,watch)=>choose({kind:'request',row,watch})} />
        <SwapMatches data={data} now={now} open={(match,row)=>choose({kind:'swap-propose',row,match})}/></> :
        tab === 'Alerts' ? <Alerts data={data} now={now} visit={visit} /> :
        tab === 'Discover' ?
        <Discovery shows={data.offers} now={now} live watch={filters=>edit({filters})} list={wallet} choose={row=>choose({kind:'request',row})} /> :
        <>
          <p className="eyebrow">Simulation only · No payments</p>
          <h1>{tab === 'Wallet' ? 'My wallet' : 'Activity'}<span>.</span></h1>
          <p className="guide">{tab === 'Wallet' ?
            'Offer a whole booking at or below its face value, or list it for an equal-value swap. Listings close 15 minutes before showtime.' :
            'Requests do not reserve seats. A hold starts when the holder approves.'}
            {identity.kind === 'demo' && ' Switch roles above to see the other side.'}</p>
          {tab==='Activity' && <button className="minor" onClick={()=>wallet(false)}>List tickets</button>}
          {tab==='Activity' && data.reviews && <ReviewQueue reports={data.reviews} open={review=>choose({kind:'review',review})}/>}
          {tab==='Activity' && focusId && <button className="link" onClick={()=>focus('')}>Show all activity</button>}
          <div className="shows ticket-grid">
            {tab === 'Wallet' ? data.wallet.map(row=>
              <TicketRow key={row.booking} demand={row.id ? data.demand[row.id] : 0} row={row} now={now} choose={choose}/>) :
              activity.map(row=><TicketRow key={row.id} row={row} now={now} choose={choose}/>)}
          </div>
          {tab === 'Wallet' && !data.wallet.length && <div className="empty">
            <Wallet size={26} aria-hidden="true"/>
            <h3>No bookings in your wallet</h3><p>Bookings you own will appear here.</p>
          </div>}
          {tab === 'Activity' && !activity.length && <div className="empty">
            <Inbox size={26} aria-hidden="true"/>
            <h3>{focusId?'This request is unavailable':'No activity yet'}</h3><p>Your requests and holds will appear here.</p>
            <button className="minor" onClick={()=>{focus('');go('Discover')}}>Browse tickets</button>
          </div>}
        </>}
    </div>}
    <DraftKey.Provider value={draftKey}>
    {draft && <Modal close={dismiss}><WatchEditor mutedByDefault={muted} draft={draft} now={now} act={act}/></Modal>}
    {selected && !saving && !retry && <Modal close={dismiss}>
      {ended ? <><h2 id="detail">Deadline passed</h2><p role="status">The deadline for this booking has passed. Close to see the latest status.</p></> :
      <Decision selected={selected} submit={submit} choose={choose} demo={identity.kind==='demo'}
        requested={selected.kind === 'request' ? requests.some(r=>r.listing === selected.row.id) : selected.kind==='swap-propose' && requests.some(r=>r.counter && [r.listing,r.counter.id].includes(selected.match.own) && [r.listing,r.counter.id].includes(selected.match.other.id))} />}
    </Modal>}
    </DraftKey.Provider>
  </>
}
