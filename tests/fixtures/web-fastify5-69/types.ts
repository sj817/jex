export interface ItemRow {
  id: number
  title: string
  digest: string
}

export interface ItemQuery {
  limit?: string
}

export interface ItemParams {
  id: string
}

export interface CreateItemBody {
  title?: string
}

export interface HttpCodedError extends Error {
  statusCode?: number
}

export interface ItemStore {
  insert(title: string): ItemRow
  getById(id: number): ItemRow | undefined
  list(limit: number): ItemRow[]
  remove(id: number): boolean
  close(): void
}
