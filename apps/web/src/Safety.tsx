import { useState } from 'react'
import { price, showDay, showTime } from './catalog.ts'
import type { Intent, Review } from './market.ts'

export type ReportTarget = {id:string,version:number,title:string}
export type SafetyDialog = {kind:'report',target:ReportTarget} | {kind:'review',review:Review}
const reasons = { inaccurate:'Inaccurate details', duplicate:'Duplicate listing', misuse:'Inappropriate activity' }
const dismissals = { accurate:'Details verified', insufficient:'Insufficient evidence' }

export function ReviewQueue({reports,open}:{reports:Review[],open:(r:Review)=>void}) {
  return <section className="swap-section">
    <h2>Reports for review</h2>
    {!reports.length && <p className="guide">No reports awaiting review.</p>}
    {reports.map(r=><button className="notice-row" key={r.id} onClick={()=>open(r)}>
      <b>{r.snapshot.title} · {reasons[r.reason]}</b>
      <span>{r.snapshot.theatre} · {r.state} · Reported {showDay(Date.parse(r.filed))}</span>
    </button>)}
  </section>
}

export function SafetyForm({dialog,demo,submit}:{dialog:SafetyDialog,demo:boolean,submit:(action:string,params:Intent['params'])=>void}) {
  const review=dialog.kind==='review' ? dialog.review : null
  const target=dialog.kind==='report' ? dialog.target : dialog.review
  const [decision,setDecision]=useState<'remove'|'dismiss'>('dismiss')
  const [reason,setReason]=useState('')
  const choices=review && decision==='dismiss' ? dismissals : reasons
  const snap=review?.snapshot
  return <form className="watch-form" onSubmit={e=>{
    e.preventDefault()
    if (Object.hasOwn(choices,reason)) submit('safety_command',{
      operation:review ? decision : 'report',subject_id:target.id,expected_version:target.version,reason_code:reason,
    })
  }}>
    <h2 id="detail">{review?'Review report':'Report listing'}</h2>
    {dialog.kind==='report' && <>
      <strong>{dialog.target.title}</strong>
      <p className="hint">{demo?'This report stays in your private demo and is cleared on reset.':'The listing owner cannot see who reported it. A moderator will review the listing.'}</p>
    </>}
    {review && snap && <>
      <strong>{snap.title} · {snap.swap?'Swap':'Offer'} · {review.state}</strong>
      <p>{snap.theatre} · {showDay(snap.startsAt)} · {showTime(snap.startsAt)} IST</p>
      <p>{snap.count} seats · {price(snap.totalPaise)} · {reasons[review.reason]}</p>
      <label>Decision<select value={decision} onChange={e=>{
        setDecision(e.target.value==='remove'?'remove':'dismiss')
        setReason('')
      }}>
        <option value="dismiss">Dismiss report</option>
        {['active','held'].includes(review.state) && <option value="remove">Remove listing</option>}
      </select></label>
      {decision==='remove' && <p role="alert">Removal is final. It closes pending requests and releases any hold, including the other side of a swap.</p>}
    </>}
    <label>Reason<select required value={reason} onChange={e=>setReason(e.target.value)}>
      <option value="">Choose a reason</option>
      {Object.entries(choices).map(([key,label])=><option key={key} value={key}>{label}</option>)}
    </select></label>
    <button className="action" disabled={!reason}>{!review?'Submit report':decision==='remove'?'Confirm removal':'Dismiss report'}</button>
  </form>
}
