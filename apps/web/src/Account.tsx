import { useEffect, useState } from 'react'
import { Modal } from './Discovery.tsx'
import { Verification } from './Verification.tsx'
import { configuration, ExpiredSession, RateLimitError, SessionClient } from './session.ts'
import type { ReactNode } from 'react'
import type { Identity } from './session.ts'

function setup() {
  try {
    const config = configuration(import.meta.env.VITE_SUPABASE_URL,
      import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY, import.meta.env.VITE_GOOGLE_LOGIN, {
        project:import.meta.env.VITE_SUPABASE_PROJECT_REF, site:import.meta.env.VITE_SITE_ORIGIN,
        current:location.origin, captcha:import.meta.env.VITE_TURNSTILE_SITE_KEY,
      })
    return config && new SessionClient(config, window.sessionStorage)
  } catch {
    return false
  }
}

const client = setup()
const query = new URLSearchParams(location.search)
const returning = query.has('code') || query.has('error') || location.hash.includes('error=')
if (returning) history.replaceState(null, '', location.pathname)
// StrictMode can remount the view. A one-use OAuth code must be exchanged only once.
let startup: Promise<Identity> | undefined

type Preferences = {alias:string, muted:boolean}
type Props = { preview: ReactNode, children: (client: SessionClient, identity: Identity, muted:boolean) => ReactNode }
const aliases=['Cinema fan','Early bird','First show','Night owl']
function settings(key:string):Preferences {
  try {
    const data=JSON.parse(sessionStorage.getItem(key) || 'null')
    if (aliases.includes(data?.alias) && typeof data.muted==='boolean') return data
  } catch { /* Use private defaults. */ }
  return {alias:aliases[0]!, muted:false}
}

function Profile({prefs,save,close}:{prefs:Preferences,save:(prefs:Preferences)=>void,close:()=>void}) {
  const [value,set]=useState(prefs)
  return <Modal close={close}>
    <h2 id="detail">Profile</h2>
    <p className="hint">These settings apply to this role in this tab. Your alias stays private.</p>
    <label className="amount">Display name
      <select value={value.alias} onChange={e=>set({...value,alias:e.target.value})}>
        {aliases.map(a=><option key={a}>{a}</option>)}
      </select>
    </label>
    <label className="toggle"><input type="checkbox" checked={!value.muted}
      onChange={e=>set({...value,muted:!e.target.checked})}/>Notify me about new watch matches</label>
    <p className="hint">This sets the default for new watches. Manage existing ones in Watches. Request updates always appear in Alerts.</p>
    <button className="action" onClick={()=>save(value)}>Save preferences</button>
  </Modal>
}

export function Account({ preview,children }: Props) {
  const [identity, setIdentity] = useState<Identity | null>(null)
  const [busy, setBusy] = useState(Boolean(client && (returning || client.saved)))
  const [error, setError] = useState('')
  const [deleting,setDeleting]=useState(false)
  const [message,setMessage]=useState('')
  const [profile,showProfile]=useState(false)
  const [verify,setVerify]=useState(false)
  const [confirm, setConfirm] = useState(false)

  useEffect(()=>{
    if (!client) return
    client.expired=()=>{
      if (identity?.kind==='demo') client.clearSession()
      setIdentity(null)
      showProfile(false)
      setConfirm(false)
      setDeleting(false)
      setError('Session expired. Sign in again or start a new demo.')
    }
    return ()=>{ client.expired=undefined }
  },[identity])

  useEffect(() => {
    if (!client || (!returning && !client.saved)) return
    let current = true
    startup ??= returning ? client.callback(query.get('code')) : client.command('open_session')
    startup.then(data => { if (current) setIdentity(data) })
      .catch(() => { if (current) setError('Could not restore this session. Please try again.') })
      .finally(() => { if (current) setBusy(false) })
    return () => { current = false }
  }, [])

  if (client === null) return preview
  if (!client) return <><p className="notice" role="status">Sign-in is unavailable. You can still explore the read-only preview.</p>{preview}</>

  async function run(action: () => Promise<Identity | null>, logout = false) {
    setVerify(false)
    setBusy(true)
    setError('')
    setConfirm(false)
    setDeleting(false)
    setMessage('')
    if (logout) setIdentity(null)
    try {
      const nextIdentity = await action()
      if (identity && nextIdentity?.scope !== identity.scope) {
        sessionStorage.removeItem('discovery')
        for (let i=sessionStorage.length-1;i>=0;i--) {
          const key=sessionStorage.key(i)
          if (key?.startsWith('offer:'+identity.scope+':')) sessionStorage.removeItem(key)
        }
      }
      setIdentity(nextIdentity)
    } catch (failure) {
      setIdentity(null)
      setError(failure instanceof RateLimitError || failure instanceof ExpiredSession ? failure.message : deleting && !logout ? 'Could not confirm deletion. Retry the session to check your access.' : logout ? 'Signed out in this tab. Server logout could not be confirmed.' :
        'Could not verify your session. Check your connection and retry.')
    } finally {
      setBusy(false)
    }
  }

  const auth = client
  const saved = auth.saved
  const demo = identity?.kind === 'demo' && 'holder' in identity.actors ? identity : null
  const next = demo?.active === 'holder' ? 'seeker' : 'holder'
  const other = demo && 'holder' in demo.actors ? demo.actors[next] : null

  const profileKey=identity ? 'offer:'+identity.scope+':profile:'+identity.active : ''
  const prefs=settings(profileKey)
  return <><section className="account" aria-label="Session" aria-busy={busy}>
    <div className="session-status" aria-live="polite">
      {busy ? 'Checking session…' : identity ?
        <b>{demo ? 'Private demo · ' + (demo.active === 'holder' ? 'Ticket holder' : 'Ticket seeker') :
          'Signed in · Member'}</b> : 'Preview · Try both sides of a booking'}
    </div>
    <fieldset disabled={busy} className="account-controls" aria-label="Account actions">
      {!saved && <>
        {verify && auth.config.captcha ? <Verification sitekey={auth.config.captcha}
          done={token=>run(()=>auth.guest(token))} cancel={()=>setVerify(false)}/> :
          <button className="primary" onClick={() => auth.config.captcha ? setVerify(true) : run(() => auth.guest())}>Try demo</button>}
        {!verify && auth.config.google && <button onClick={() => run(async () => {
          location.assign(await auth.googleUrl(location.origin))
          return null
        })}>Continue with Google</button>}
      </>}
      {saved && !identity && <button onClick={() => run(() => auth.command('open_session'))}>Retry session</button>}
      {identity && !confirm && !deleting && <button aria-label="Profile" onClick={()=>showProfile(true)}>Profile · {prefs.alias}</button>}
      {demo && other && !confirm && <>
        <button className="switch-role" onClick={() => run(() => auth.command('switch_demo',
          { expected_scope: demo.scope, target_actor: other }))}>Switch to {next}</button>
        <button onClick={() => setConfirm(true)}>Reset demo</button>
      </>}
      {demo && confirm && <>
        <button onClick={() => run(() => auth.command('reset_demo', { expected_scope: demo.scope }))}>
          Confirm reset
        </button>
        <button onClick={() => setConfirm(false)}>Cancel</button>
      </>}
      {identity?.kind==='shared' && !deleting && <button className="quiet danger" onClick={()=>setDeleting(true)}>Delete account</button>}
      {identity?.kind==='shared' && deleting && <>
        <p className="hint w-full">This permanently ends access, closes open transactions and queues your sign-in and private data for deletion. Anonymous booking history stays with the other participant.</p>
        <button onClick={()=>run(async ()=>{
          await auth.deleteAccount(identity)
          setMessage('Access closed. Account deletion is queued.')
          return null
        })}>Confirm account deletion</button>
        <button onClick={()=>setDeleting(false)}>Keep account</button>
      </>}
      {saved && <button className="quiet" onClick={() => run(async () => {
        await auth.signOut()
        return null
      }, true)}>Sign out</button>}
    </fieldset>
    {message && <p className="w-full" role="status">{message}</p>}
    {error && <p className="w-full" role="alert">{error}</p>}
  </section>
    {profile && identity && <Profile prefs={prefs} close={()=>showProfile(false)} save={value=>{
      sessionStorage.setItem(profileKey,JSON.stringify(value))
      showProfile(false)
    }}/>}
    {busy ? null : identity ? children(auth,identity,prefs.muted) : preview}
  </>
}
