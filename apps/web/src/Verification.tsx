import { useEffect, useRef, useState } from 'react'

type Turnstile = {
  render:(el:HTMLDivElement,options:Record<string,unknown>)=>string
  remove:(id:string)=>void
}
declare global { interface Window { turnstile?:Turnstile } }

// Loaded only after someone asks to start a hosted guest session.
export function Verification({sitekey,done,cancel}:{sitekey:string,done:(token:string)=>void,cancel:()=>void}) {
  const target=useRef<HTMLDivElement>(null)
  const [failed,fail]=useState(false)
  useEffect(()=>{
    let active=true
    let id:string|undefined
    const script=document.createElement('script')
    const error=()=>{ if (active) fail(true) }
    const timer=window.setTimeout(error,30000)
    const render=()=>{
      if (!active || !window.turnstile || !target.current) return
      window.clearTimeout(timer)
      try {
        id=window.turnstile.render(target.current,{
          sitekey,size:'compact','error-callback':error,
          callback:(token:string)=>{ if (active) { active=false; done(token) } },
        })
      } catch { error() }
    }
    if (window.turnstile) render()
    else {
      script.src='https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit'
      script.onload=render
      script.onerror=error
      document.head.appendChild(script)
    }
    return ()=>{
      active=false
      window.clearTimeout(timer)
      if (id) window.turnstile?.remove(id)
      script.remove()
    }
  },[sitekey])
  return <div>
    {failed && <p role="alert">Verification unavailable. Cancel and try again.</p>}
    <div ref={target}/>
    <button onClick={cancel}>Cancel verification</button>
  </div>
}
