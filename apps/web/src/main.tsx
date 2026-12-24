import { StrictMode, useEffect, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { CircleHelp, MapPin, Ticket } from 'lucide-react'
import { Account } from './Account.tsx'
import { Discovery, Modal, Summary } from './Discovery.tsx'
import { Marketplace } from './Marketplace.tsx'
import { sampleShows } from './catalog.ts'
import type { Show } from './catalog.ts'
import './styles.css'

function Preview() {
  const [now,setNow] = useState(Date.now)
  const [shows] = useState(()=>sampleShows(now))
  const [selected,select] = useState<Show | null>(null)
  useEffect(()=>{
    const timer = window.setInterval(()=>setNow(Date.now()),30000)
    return ()=>window.clearInterval(timer)
  },[])
  return <>
    <Discovery shows={shows} now={now} choose={select} />
    {selected && <Modal close={()=>select(null)}>
      <p className="eyebrow">Sample booking</p>
      <Summary show={selected} total={selected.totalPaise} />
      <p className="text-sm">Fictional booking for preview only. No payment or admission.</p>
    </Modal>}
  </>
}

function App() {
  const [help,setHelp] = useState(false)
  return <>
    <a className="skip-link" href="#main-content">Skip to content</a>
    <header><div className="wrap masthead">
      <div className="brand"><span><Ticket size={23} aria-hidden="true" /></span>SlotCycle</div>
      <div className="utility"><div className="city"><MapPin size={17} aria-hidden="true" />Hyderabad</div>
        <button aria-label="How it works" onClick={()=>setHelp(true)}><CircleHelp size={18} aria-hidden="true"/><span>How it works</span></button>
      </div>
    </div></header>
    <main id="main-content" className="wrap" tabIndex={-1}>
      <Account preview={<Preview />}>{(client,identity,muted)=>
        <Marketplace key={identity.scope+identity.active} client={client} identity={identity} fallback={<Preview/>} muted={muted} />
      }</Account>
    </main>
    {help && <Modal close={()=>setHelp(false)}>
      <h2 id="detail">How SlotCycle works</h2>
      <p>Explore fictional bookings in Hyderabad. All times are in IST. No payments or real tickets are involved.</p>
      <ol className="steps">
        <li><b>Find tickets</b>Open a show to check seats and price. In the demo, request the whole booking or save a watch for later.</li>
        <li><b>List a booking</b>Choose a booking in Wallet. Offer it at face value or less, or set your preferred showtimes for a swap.</li>
        <li><b>Finish in Activity</b>Switch roles in the demo to approve. Switch back to confirm within five minutes. Holds end at least 15 minutes before showtime.</li>
      </ol>
      <p className="hint">Read-only previews let you browse. When available, Try demo opens your own private workspace. Reset demo starts over.</p>
    </Modal>}
  </>
}

createRoot(document.getElementById('root')!).render(<StrictMode><App /></StrictMode>)
