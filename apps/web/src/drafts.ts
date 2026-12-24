import { createContext, useContext, useState } from 'react'

// Only editors receive a key. Scope, actor, object and revision must still match.
export const DraftKey = createContext('')

function matches(value:unknown, example:unknown):boolean {
  if (Array.isArray(example)) return Array.isArray(value) && value.every(x=>typeof x==='string')
  if (example && typeof example==='object') {
    return !!value && typeof value==='object' && Object.entries(example).every(([k,v])=>
      Object.hasOwn(value,k) && matches(Reflect.get(value,k),v))
  }
  return typeof value===typeof example
}

export function useDraft<T>(initial:T): [T,(next:T)=>void] {
  const key=useContext(DraftKey)
  const [value,set]=useState<T>(()=>{
    try {
      const saved=JSON.parse(sessionStorage.getItem(key) || 'null')
      if (saved?.until>Date.now() && matches(saved.value,initial)) return saved.value
    } catch { /* Ignore invalid or unavailable storage. */ }
    return initial
  })
  return [value,next=>{
    set(next)
    try {
      if (key) sessionStorage.setItem(key,JSON.stringify({value:next,until:Date.now()+1800000}))
    } catch { /* Keep the form usable in memory. */ }
  }]
}
