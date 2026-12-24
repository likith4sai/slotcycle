import { StrictMode, useEffect, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { MapPin, Ticket } from 'lucide-react'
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
  return <>
    <a className="skip-link" href="#main-content">Skip to content</a>
    <header><div className="wrap flex items-center justify-between">
      <div className="brand flex items-center gap-2"><span><Ticket size={23} aria-hidden="true" /></span>SlotCycle</div>
      <div className="city flex items-center gap-1.5"><MapPin size={17} aria-hidden="true" />Hyderabad</div>
    </div></header>
    <main id="main-content" className="wrap" tabIndex={-1}>
      <Account preview={<Preview />}>{(client,identity)=>
        <Marketplace key={identity.scope+identity.active} client={client} identity={identity} />
      }</Account>
    </main>
  </>
}

createRoot(document.getElementById('root')!).render(<StrictMode><App /></StrictMode>)
