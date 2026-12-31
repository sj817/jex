import type { IncomingMessage } from 'node:http'

export interface NoteRow {
  id: number
  title: string
  body: string
  author: string
}

export class HttpError extends Error {
  readonly status: number

  constructor(status: number, message: string) {
    super(message)
    this.status = status
  }
}

export interface KoaState {
  requestId?: string
  user?: string
  onionTrace?: string[]
}

export interface KoaContextLike {
  method: string
  path: string
  url: string
  status: number
  body: unknown
  req: IncomingMessage
  params: Record<string, string>
  state: KoaState
  headers: Record<string, string | string[] | undefined>
  set(name: string, value: string): void
}

export type KoaNext = () => Promise<void>
export type KoaMiddleware = (ctx: KoaContextLike, next: KoaNext) => Promise<void>
