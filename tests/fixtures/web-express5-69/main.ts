import type { Server } from 'node:http'
import { createApp } from './app.ts'
import { createTodoStore } from './db.ts'

const API_TOKEN = 'jex-exp5-token-69'
let activeServer: Server | null = null

function closeActiveServer(): Promise<void> {
  const srv = activeServer
  activeServer = null
  if (!srv) return Promise.resolve()
  return new Promise<void>((resolve) => {
    srv.close(() => resolve())
  })
}

async function runSelfCheck(): Promise<void> {
  const store = createTodoStore(API_TOKEN)
  const app = createApp(store)
  const authHeaders = {
    Authorization: `Bearer ${API_TOKEN}`,
    'content-type': 'application/json',
  }

  try {
    await new Promise<void>((resolve) => {
      activeServer = app.listen(0, '127.0.0.1', () => resolve())
    })
    const addr = activeServer?.address()
    if (!addr || typeof addr === 'string') throw new Error('failed to bind server port')
    const base = `http://127.0.0.1:${addr.port}`

    const health = await fetch(`${base}/health`)
    console.log('HEALTH', health.status, await health.text())

    const unauth = await fetch(`${base}/api/todos`)
    console.log('UNAUTH', unauth.status, await unauth.text())

    const createdRes = await fetch(`${base}/api/todos`, {
      method: 'POST',
      headers: authHeaders,
      body: JSON.stringify({ title: 'ship-express5' }),
    })
    const createdText = await createdRes.text()
    const created = JSON.parse(createdText) as { id: number }
    console.log('POST', createdRes.status, createdText)

    const list1 = await fetch(`${base}/api/todos`, { headers: authHeaders })
    console.log('GET1', list1.status, await list1.text())

    const patchRes = await fetch(`${base}/api/todos/${created.id}`, {
      method: 'PATCH',
      headers: authHeaders,
      body: JSON.stringify({ done: true }),
    })
    console.log('PATCH', patchRes.status, await patchRes.text())

    const delRes = await fetch(`${base}/api/todos/${created.id}`, {
      method: 'DELETE',
      headers: authHeaders,
    })
    console.log('DELETE', delRes.status, await delRes.text())

    const delMiss = await fetch(`${base}/api/todos/999`, {
      method: 'DELETE',
      headers: authHeaders,
    })
    console.log('DELETE_MISS', delMiss.status, await delMiss.text())

    const boom = await fetch(`${base}/boom`)
    console.log('BOOM', boom.status, await boom.text())

    const list2 = await fetch(`${base}/api/todos`, { headers: authHeaders })
    console.log('GET2', list2.status, await list2.text())
  } finally {
    await closeActiveServer()
    store.close()
  }
}

await runSelfCheck()
