import { Hono } from 'hono'
import type { AppConfig } from '../config.ts'
import { hashPassword, signJwt, verifyPassword } from '../crypto-jwt.ts'
import { requireAuth } from '../middleware/auth.ts'
import type { UsersRepo } from '../repos/users-repo.ts'
import { loginSchema, registerSchema, updateUserSchema, validateJson } from '../schemas.ts'
import { type AppEnv, HttpError, type UserRecord, type UserView } from '../types.ts'

function toUserView(user: UserRecord, config: AppConfig): UserView {
  const token = signJwt(
    { sub: user.id, username: user.username, email: user.email },
    config.jwtSecret,
    config.jwtTtlSeconds,
  )
  return {
    id: user.id,
    username: user.username,
    email: user.email,
    bio: user.bio,
    image: user.image,
    token,
  }
}

export function createUsersRoutes(usersRepo: UsersRepo, config: AppConfig): Hono<AppEnv> {
  const app = new Hono<AppEnv>()
  const auth = requireAuth(config.jwtSecret)

  app.post('/users', async (c) => {
    const data = await validateJson(c, registerSchema)
    if (usersRepo.findByEmail(data.user.email)) {
      throw new HttpError(409, 'email already registered')
    }
    const passwordHash = hashPassword(data.user.password)
    const user = usersRepo.create(data.user.username, data.user.email, passwordHash)
    return c.json({ user: toUserView(user, config) }, 201)
  })

  app.post('/users/login', async (c) => {
    const data = await validateJson(c, loginSchema)
    const user = usersRepo.findByEmail(data.user.email)
    if (!user || !verifyPassword(data.user.password, user.passwordHash)) {
      throw new HttpError(401, 'invalid email or password')
    }
    return c.json({ user: toUserView(user, config) }, 200)
  })

  app.get('/user', auth, (c) => {
    const current = c.get('user')
    if (!current) throw new HttpError(401, 'authentication required')
    const user = usersRepo.findById(current.sub)
    if (!user) throw new HttpError(404, 'user not found')
    return c.json({ user: toUserView(user, config) }, 200)
  })

  app.put('/user', auth, async (c) => {
    const current = c.get('user')
    if (!current) throw new HttpError(401, 'authentication required')
    const data = await validateJson(c, updateUserSchema)
    const updated = usersRepo.updateProfile(current.sub, data.user)
    if (!updated) throw new HttpError(404, 'user not found')
    return c.json({ user: toUserView(updated, config) }, 200)
  })

  return app
}
