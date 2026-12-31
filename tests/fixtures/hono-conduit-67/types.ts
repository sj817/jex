export interface UserRecord {
  readonly id: number
  readonly username: string
  readonly email: string
  readonly passwordHash: string
  readonly bio: string
  readonly image: string
}

export interface UserView {
  readonly id: number
  readonly username: string
  readonly email: string
  readonly bio: string
  readonly image: string
  readonly token: string
}

export interface AuthorView {
  readonly username: string
  readonly bio: string
  readonly image: string
}

export interface ArticleView {
  readonly slug: string
  readonly title: string
  readonly description: string
  readonly body: string
  readonly tagList: string[]
  readonly favorited: boolean
  readonly favoritesCount: number
  readonly author: AuthorView
}

export interface CommentView {
  readonly id: number
  readonly body: string
  readonly author: AuthorView
}

export interface JwtPayload {
  readonly sub: number
  readonly username: string
  readonly email: string
  readonly iat: number
  readonly exp: number
}

export interface AppVariables {
  user: JwtPayload | null
  requestId: string
}

export interface AppEnv {
  Variables: AppVariables
}

export class HttpError extends Error {
  readonly status: number
  readonly errors: readonly string[]

  constructor(status: number, message: string, errors: readonly string[] = []) {
    super(message)
    this.name = 'HttpError'
    this.status = status
    this.errors = errors.length > 0 ? errors : [message]
  }
}
