export type TableAlign = 'center' | 'left' | 'right' | null

export type LinkDef = { href: string; title: string | null }
export type Links = Record<string, LinkDef>
export type TextTok<K extends string> = { type: K; raw: string; text: string; tokens: Token[] }
export type SpaceToken = { type: 'space'; raw: string }
export type HrToken = { type: 'hr'; raw: string }
export type BrToken = { type: 'br'; raw: string }
export type CheckboxToken = { type: 'checkbox'; raw: string; checked: boolean }
export type CodespanToken = { type: 'codespan'; raw: string; text: string }
export type EscapeToken = { type: 'escape'; raw: string; text: string }
export type BlockquoteToken = TextTok<'blockquote'>
export type ParagraphToken = TextTok<'paragraph'>
export type StrongToken = TextTok<'strong'>

export type EmToken = TextTok<'em'>
export type DelToken = TextTok<'del'>
export type HeadingToken = TextTok<'heading'> & { depth: number }
export type DefToken = { type: 'def'; raw: string; tag: string; href: string; title: string }
export type TableCell = { text: string; tokens: Token[]; header: boolean; align: TableAlign }
export type CodeToken = {
  type: 'code'
  raw: string
  codeBlockStyle?: 'indented'
  lang?: string
  text: string
  escaped?: boolean
}

export type ListItemToken = TextTok<'list_item'> & {
  task: boolean
  checked?: boolean
  loose: boolean
}

export type ListToken = {
  type: 'list'
  raw: string
  ordered: boolean
  start: number | ''
  loose: boolean
  items: ListItemToken[]
}

export type TableToken = {
  type: 'table'
  raw: string
  align: TableAlign[]
  header: TableCell[]
  rows: TableCell[][]
}

export type HtmlToken = {
  type: 'html'
  raw: string
  pre?: boolean
  inLink?: boolean
  inRawBlock?: boolean
  block: boolean
  text: string
}

export type TextToken = {
  type: 'text'
  raw: string
  text: string
  tokens?: Token[]
  escaped?: boolean
}

export type LinkToken = TextTok<'link'> & {
  href: string
  title?: string | null
  autolink?: boolean
}

export type ImageToken = TextTok<'image'> & { href: string; title: string | null }
export type Token =
  | SpaceToken
  | CodeToken
  | HeadingToken
  | HrToken
  | BlockquoteToken
  | CheckboxToken
  | ListItemToken
  | ListToken
  | ParagraphToken
  | TableToken
  | HtmlToken
  | DefToken
  | TextToken
  | StrongToken
  | EmToken
  | DelToken
  | CodespanToken
  | BrToken
  | EscapeToken
  | LinkToken
  | ImageToken
export type TokensList = Token[] & { links: Links }
export type ParserHandle = { parse(tokens: Token[]): string; parseInline(tokens: Token[]): string }
export type RenderCtx = { options: MarkedOptions; parser: ParserHandle }
type RFn<T> = (this: RenderCtx, token: T) => string | false
export type RendererOverrides = Partial<{
  space: RFn<SpaceToken>
  code: RFn<CodeToken>
  blockquote: RFn<BlockquoteToken>
  html: RFn<HtmlToken>
  heading: RFn<HeadingToken>
  hr: RFn<HrToken>
  list: RFn<ListToken>
  listitem: RFn<ListItemToken>
  checkbox: RFn<CheckboxToken>
  paragraph: RFn<ParagraphToken>
  table: RFn<TableToken>
  tablerow: RFn<{ text: string }>
  tablecell: RFn<TableCell>
  strong: RFn<StrongToken>
  em: RFn<EmToken>
  codespan: RFn<CodespanToken>
  br: RFn<BrToken>
  del: RFn<DelToken>
  link: RFn<LinkToken>
  image: RFn<ImageToken>
  text: RFn<TextToken | EscapeToken>
}>
export type MarkedOptions = {
  async?: boolean
  breaks?: boolean
  extensions?: unknown
  gfm?: boolean
  hooks?: unknown
  pedantic?: boolean
  renderer?: RendererOverrides | null
  silent?: boolean
  tokenizer?: unknown
  walkTokens?: ((token: Token) => void) | null
}

export type MarkedExtension = MarkedOptions
