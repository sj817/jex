import type { Context } from 'hono'
import { z } from 'zod'
import { type AppEnv, HttpError } from './types.ts'

export const registerSchema = z.object({
  user: z.object({
    username: z.string().trim().min(2).max(40),
    email: z.string().trim().email(),
    password: z.string().min(6).max(128),
  }),
})

export const loginSchema = z.object({
  user: z.object({
    email: z.string().trim().email(),
    password: z.string().min(1).max(128),
  }),
})

export const updateUserSchema = z.object({
  user: z.object({
    username: z.string().trim().min(2).max(40).optional(),
    bio: z.string().max(300).optional(),
    image: z.string().max(300).optional(),
  }),
})

export const createArticleSchema = z.object({
  article: z.object({
    title: z.string().trim().min(3).max(120),
    description: z.string().trim().min(3).max(300),
    body: z.string().trim().min(1).max(10000),
    tagList: z.array(z.string().trim().min(1).max(32)).max(12).optional(),
  }),
})

export const commentSchema = z.object({
  comment: z.object({
    body: z.string().trim().min(1).max(2000),
  }),
})

export const articleQuerySchema = z.object({
  tag: z.string().trim().min(1).max(32).optional(),
  author: z.string().trim().min(1).max(40).optional(),
  limit: z.coerce.number().int().min(1).max(100).optional(),
  offset: z.coerce.number().int().min(0).max(10000).optional(),
})

function formatIssues(issues: readonly { path: readonly PropertyKey[]; message: string }[]): string[] {
  return issues.map((issue) => {
    const field = issue.path.map((p) => String(p)).join('.')
    return field ? field + ': ' + issue.message : issue.message
  })
}

export async function validateJson<T>(c: Context<AppEnv>, schema: z.ZodType<T>): Promise<T> {
  let body: unknown
  try {
    body = await c.req.json()
  } catch {
    throw new HttpError(400, 'invalid JSON payload')
  }
  const result = schema.safeParse(body)
  if (!result.success) {
    throw new HttpError(422, 'validation failed', formatIssues(result.error.issues))
  }
  return result.data
}

export function validateQuery<T>(c: Context<AppEnv>, schema: z.ZodType<T>): T {
  const raw = c.req.query()
  const result = schema.safeParse(raw)
  if (!result.success) {
    throw new HttpError(422, 'invalid query parameters', formatIssues(result.error.issues))
  }
  return result.data
}
