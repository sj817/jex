import type { FastifyInstance } from 'fastify'
import type { CreateItemBody, HttpCodedError, ItemParams, ItemQuery, ItemStore } from './types.ts'

function codedError(message: string, statusCode: number): HttpCodedError {
  const err = new Error(message) as HttpCodedError
  err.statusCode = statusCode
  return err
}

export function createItemRoutes(store: ItemStore) {
  return async function itemRoutes(instance: FastifyInstance): Promise<void> {
    instance.get('/items', async (req) => {
      const query = req.query as ItemQuery
      const parsed = query.limit ? Number(query.limit) : 10
      const limit = Number.isFinite(parsed) && parsed > 0 ? parsed : 10
      return { ok: true, items: store.list(limit) }
    })

    instance.get('/items/:id', async (req, reply) => {
      const params = req.params as ItemParams
      const row = store.getById(Number(params.id))
      if (!row) {
        reply.code(404).send({ ok: false, error: 'not_found' })
        return
      }
      return { ok: true, item: row }
    })

    instance.post('/items', async (req, reply) => {
      const body = (req.body ?? {}) as CreateItemBody
      if (typeof body.title !== 'string' || body.title.length === 0) {
        throw codedError('missing_title', 400)
      }
      const created = store.insert(body.title)
      reply.code(201).send({ ok: true, item: created })
    })

    instance.delete('/items/:id', async (req, reply) => {
      const params = req.params as ItemParams
      const deleted = store.remove(Number(params.id))
      if (!deleted) {
        reply.code(404).send({ ok: false, error: 'not_found' })
        return
      }
      return { ok: true, deleted: Number(params.id) }
    })
  }
}
