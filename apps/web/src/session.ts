export class RateLimitError extends Error {
  constructor(seconds:number) {
    super('Too many attempts. Try again in ' + seconds + ' seconds.')
    this.name='RateLimitError'
  }
}

export class ExpiredSession extends Error {}
export type Config = { origin:string, key:string, google:boolean, captcha?:string }
type Hosting = { project?:string, site?:string, current?:string, captcha?:string }
export type Identity = {
  scope: string
  kind: 'shared' | 'demo'
  active: 'member' | 'seeker' | 'holder'
  actors: { member: string } | { seeker: string, holder: string }
  idle_until: string | null
}
type Session = { access: string, refresh: string, expires: number }
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i
const invalid = 'Invalid session response. Sign in again.'

export function configuration(url='', key='', google='', host:Hosting={}):Config | null {
  if (!url && !key) return null
  if (!/^sb_publishable_[a-zA-Z0-9_-]+$/.test(key)) throw Error('Invalid public key.')
  if (/^http:\/\/(127\.0\.0\.1|localhost):54321\/?$/.test(url) &&
    (!host.current || /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(host.current))) {
    return {origin:new URL(url).origin,key,google:google==='true'}
  }
  if (!host.project || !/^[a-z0-9]{20}$/.test(host.project) ||
    url!=='https://'+host.project+'.supabase.co' || !host.site || host.current!==host.site ||
    !/^https:\/\/[a-z0-9.-]+$/.test(host.site) || !host.captcha || !/^[a-zA-Z0-9_-]{10,100}$/.test(host.captcha))
    throw Error('Hosted sign-in configuration is invalid.')
  return {origin:url,key,google:google==='true',captcha:host.captcha}
}

export function parseIdentity(value: unknown): Identity {
  const data = value as Identity
  if (!data || !uuid.test(data.scope) || !data.actors) throw Error(invalid)
  const entries = Object.entries(data.actors)
  if (entries.some(([,id]) => typeof id !== 'string' || !uuid.test(id))) throw Error(invalid)
  if (data.kind === 'demo' && 'holder' in data.actors && 'seeker' in data.actors &&
      data.actors.holder !== data.actors.seeker && entries.length === 2 &&
      (data.active === 'holder' || data.active === 'seeker') &&
      typeof data.idle_until === 'string' && Number.isFinite(Date.parse(data.idle_until))) return data
  if (data.kind === 'shared' && data.active === 'member' && data.idle_until === null &&
      'member' in data.actors && entries.length === 1) return data
  throw Error(invalid)
}

function base64url(bytes: Uint8Array) {
  return btoa(String.fromCharCode(...bytes)).replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '')
}

export class SessionClient {
  config: Config
  storage: Storage
  prefix: string
  expired?:()=>void
  private refreshing?:Promise<Session>
  constructor(config: Config, storage: Storage) {
    this.config = config
    this.storage = storage
    this.prefix = 'slotcycle.auth.v1:' + config.origin
  }

  get saved(): Session | null {
    const raw = this.storage.getItem(this.prefix)
    if (!raw) return null
    try {
      const s = JSON.parse(raw)
      if (typeof s.access === 'string' && typeof s.refresh === 'string' &&
        Number.isFinite(s.expires)) return s
    } catch { /* Discard damaged local state. */ }
    this.storage.removeItem(this.prefix)
    return null
  }

  private async post(path: string, body: object, token?: string) {
    const headers: Record<string,string> = {
      apikey: this.config.key, 'Content-Type': 'application/json',
    }
    if (token) headers.Authorization = 'Bearer ' + token
    if (path.startsWith('/rest/')) headers['Content-Profile'] = 'api'
    const response = await fetch(this.config.origin + path, {
      method: 'POST', headers, body: JSON.stringify(body), credentials: 'omit',
      redirect: 'error', cache: 'no-store', signal: AbortSignal.timeout(10000),
    })
    if (!response.ok) {
      if (response.status === 429) {
        const info=await response.json().catch(()=>null)
        const retry=Number(response.headers.get('Retry-After') || info?.details)
        throw new RateLimitError(Number.isSafeInteger(retry) && retry>0 ? retry : 60)
      }
      // A valid session can be forbidden from one action or stale demo scope.
      if (response.status===403 && path.startsWith('/rest/')) throw Error('Session unavailable for this action.')
      if (response.status === 401 || response.status === 403 ||
          (response.status===400 && path.endsWith('grant_type=refresh_token')))
        throw new ExpiredSession('Session unavailable. Sign in again to restore access.')
      throw Error('Sign-in service unavailable. Please retry.')
    }
    if (path.startsWith('/auth/v1/logout')) return null
    return response.json()
  }

  private async authenticate(path: string, body: object) {
    const data = await this.post('/auth/v1/' + path, body)
    if (!data?.access_token || typeof data.access_token !== 'string' ||
      !data.refresh_token || typeof data.refresh_token !== 'string' ||
      !Number.isFinite(data.expires_in) || data.expires_in <= 0) throw Error(invalid)
    const s = { access: data.access_token, refresh: data.refresh_token, expires: Date.now() + data.expires_in * 1000 }
    if ('refresh_token' in body && body.refresh_token !== this.saved?.refresh) throw Error(invalid)
    this.storage.setItem(this.prefix, JSON.stringify(s))
    return s
  }

  async guest(captcha?:string) {
    if (!this.saved) {
      if (this.config.captcha && !captcha) throw Error('Complete verification first.')
      await this.authenticate('signup', captcha ? {data:{},gotrue_meta_security:{captcha_token:captcha}} : {data:{}})
    }
    return this.command('open_session')
  }

  async googleUrl(origin: string) {
    if (!this.config.google || this.saved) throw Error('Google sign-in unavailable.')
    const verifier = base64url(crypto.getRandomValues(new Uint8Array(48)))
    const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier))
    this.storage.setItem(this.prefix + ':pkce', JSON.stringify({ verifier, created: Date.now() }))
    const url = new URL('/auth/v1/authorize', this.config.origin)
    url.search = new URLSearchParams({
      provider: 'google', redirect_to: origin + '/', code_challenge: base64url(new Uint8Array(digest)),
      code_challenge_method: 's256',
    }).toString()
    return url.toString()
  }

  async callback(code: string | null) {
    const key = this.prefix + ':pkce'
    const raw = this.storage.getItem(key)
    this.storage.removeItem(key)
    if (!this.config.google || !raw || !code || this.saved) throw Error('Google sign-in was not completed.')
    const flow = JSON.parse(raw)
    if (!flow.verifier || !Number.isFinite(flow.created) || Date.now() - flow.created > 600000)
      throw Error('Sign-in expired. Please start again.')
    await this.authenticate('token?grant_type=pkce', { auth_code: code, code_verifier: flow.verifier })
    return this.command('open_session')
  }

  async command(action: 'open_session' | 'switch_demo' | 'reset_demo', params = {}) {
    return parseIdentity(await this.rpc(action, params))
  }

  async rpc(action: string, params: object): Promise<unknown> {
    if (!/^[a-z_]+$/.test(action)) throw Error('Invalid action.')
    let session = this.saved
    if (!session) throw Error('Please sign in again.')
    try {
      if (session.expires <= Date.now() + 30000) {
        this.refreshing ??= this.authenticate('token?grant_type=refresh_token',{refresh_token:session.refresh})
          .finally(()=>{ this.refreshing=undefined })
        session = await this.refreshing
      }
      return await this.post('/rest/v1/rpc/' + action, params, session.access)
    } catch (error) {
      if (error instanceof ExpiredSession && this.saved?.access===session.access) {
        this.storage.removeItem(this.prefix)
        this.storage.removeItem('discovery')
        this.expired?.()
      }
      throw error
    }
  }

  clearSession() {
    this.storage.removeItem('discovery')
    for (let i=this.storage.length-1;i>=0;i--) {
      const key=this.storage.key(i)
      if (key?.startsWith('offer:')) this.storage.removeItem(key)
    }
    this.storage.removeItem(this.prefix)
    this.storage.removeItem(this.prefix + ':pkce')
  }

  async deleteAccount(identity:Identity) {
    if (identity.kind!=='shared' || !('member' in identity.actors)) throw Error(invalid)
    const result=await this.rpc('request_account_deletion',{expected_scope:identity.scope,expected_actor:identity.actors.member}) as {ok?:boolean,status?:string}
    if (!result?.ok || result.status!=='queued') throw Error(invalid)
    this.clearSession()
  }

  async signOut() {
    const session = this.saved
    this.clearSession()
    if (session) await this.post('/auth/v1/logout?scope=local', {}, session.access)
  }
}
