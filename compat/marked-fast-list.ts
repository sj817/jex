import { countSp, emitInline, isBlankRange, nextLine, nlAfter } from './marked-fast-inline.ts'
import { isBlockStart, isHr, lhInd, lhKind, lhMark, matchListHead } from './marked-fast-scan.ts'
import type * as M from './marked-inline.ts'

const listBounds: number[] = []

export type EmitBlocksFn = (
  s: string,
  start: number,
  len: number,
  gfm: boolean,
  breaks: boolean,
  links: M.Links | null,
  out: string[],
) => void

function isSameListHead(s: string, p: number, nl: number, bKind: number, bMark: number): boolean {
  return (
    !isHr(s, p, nl) &&
    matchListHead(s, p, nl) &&
    bKind === lhKind &&
    (bKind > 0 || bMark === lhMark)
  )
}

function skipBlanks(s: string, start: number, len: number): number {
  let pk = start

  while (pk < len) {
    const pknl = nlAfter(s, pk, len)

    if (!isBlankRange(s, pk, pknl)) {
      break
    }
    pk = nextLine(pknl, len)
  }

  return pk
}

function emitCheckbox(s: string, ia: number, ib: number, out: string[]): number {
  if (
    ib - ia >= 4 &&
    s.charCodeAt(ia) === 91 &&
    (s.charCodeAt(ia + 1) === 32 || s.charCodeAt(ia + 1) === 120 || s.charCodeAt(ia + 1) === 88) &&
    s.charCodeAt(ia + 2) === 93 &&
    (s.charCodeAt(ia + 3) === 32 || s.charCodeAt(ia + 3) === 9)
  ) {
    out.push(
      s.charCodeAt(ia + 1) !== 32
        ? '<input checked="" disabled="" type="checkbox"> '
        : '<input disabled="" type="checkbox"> ',
    )

    let k = ia + 4

    while (k < ib && (s.charCodeAt(k) === 32 || s.charCodeAt(k) === 9)) {
      k++
    }

    return k
  }

  return ia
}

function scanFastListBounds(
  s: string,
  p0: number,
  len: number,
  bKind: number,
  bMark: number,
): { fastOk: boolean; fp: number } {
  listBounds.length = 0

  let fp = p0

  let fastOk = true

  let firstL = true

  while (fp < len) {
    const nl = nlAfter(s, fp, len)
    if (firstL) {
      firstL = false
    } else if (!isSameListHead(s, fp, nl, bKind, bMark)) {
      break
    }
    const ia = fp + lhInd
    const q = nextLine(nl, len)
    if (q < len) {
      const qnl = nlAfter(s, q, len)
      if (isBlankRange(s, q, qnl)) {
        const pk = skipBlanks(s, nextLine(qnl, len), len)
        if (pk < len) {
          const pknl = nlAfter(s, pk, len)
          if (countSp(s, pk, pknl) >= lhInd || isSameListHead(s, pk, pknl, bKind, bMark)) {
            fastOk = false
            break
          }
        }
        listBounds.push(ia, nl)
        fp = q
        break
      }
      if (
        !isHr(s, q, qnl) &&
        !(
          countSp(s, q, qnl) < lhInd &&
          matchListHead(s, q, qnl) &&
          bKind === lhKind &&
          (bKind > 0 || bMark === lhMark)
        )
      ) {
        fastOk = false
        break
      }
    }
    listBounds.push(ia, nl)
    fp = q
  }
  return { fastOk, fp }
}

function parseSlowListItems(
  s: string,
  p0: number,
  len: number,
  bKind: number,
  bMark: number,
  gfm: boolean,
): { items: string[]; p: number; loose: boolean } {
  const items: string[] = []
  let p = p0
  let loose = false
  while (p < len) {
    const nl = nlAfter(s, p, len)
    if (!isSameListHead(s, p, nl, bKind, bMark)) {
      break
    }
    const ind = lhInd
    const b0 = s.slice(p + ind, nl)
    let bp: string[] | null = null
    let q = nextLine(nl, len)
    while (q < len) {
      const qnl = nlAfter(s, q, len)
      if (isBlankRange(s, q, qnl)) {
        const pk = skipBlanks(s, nextLine(qnl, len), len)
        if (pk >= len) {
          break
        }
        const pknl = nlAfter(s, pk, len)
        if (countSp(s, pk, pknl) >= ind) {
          if (!bp) {
            bp = [b0]
          }
          bp.push('')
          loose = true
          q = pk
          continue
        }
        if (isSameListHead(s, pk, pknl, bKind, bMark)) {
          loose = true
          q = pk
        }
        break
      }
      if (isHr(s, q, qnl)) {
        break
      }
      const ci = countSp(s, q, qnl)
      if (
        ci < ind &&
        matchListHead(s, q, qnl) &&
        bKind === lhKind &&
        (bKind > 0 || bMark === lhMark)
      ) {
        break
      }
      if (ci >= ind) {
        if (!bp) {
          bp = [b0]
        }
        bp.push(s.slice(q + ind, qnl))
        q = nextLine(qnl, len)
      } else {
        const nq = nextLine(qnl, len)
        if (isBlockStart(s, q, qnl, nq, nlAfter(s, nq, len), gfm)) {
          break
        }
        if (!bp) {
          bp = [b0]
        }
        bp.push(s.slice(q + ci, qnl))
        q = nq
      }
    }
    items.push(bp ? bp.join('\n') : b0)
    p = q
  }
  return { items, p, loose }
}

export function emitList(
  emitBlocksFn: EmitBlocksFn,
  s: string,
  p0: number,
  len: number,
  gfm: boolean,
  breaks: boolean,
  links: M.Links | null,
  out: string[],
): number {
  const nl0 = nlAfter(s, p0, len)
  if (isHr(s, p0, nl0) || !matchListHead(s, p0, nl0)) {
    return -1
  }
  const bKind = lhKind
  const bMark = lhMark
  const ordered = bKind > 0
  const tag = ordered ? 'ol' : 'ul'
  const startNum = ordered ? bMark : 1
  const openTag = ordered && startNum !== 1 ? `<${tag} start="${startNum}">\n` : `<${tag}>\n`
  const { fastOk, fp } = scanFastListBounds(s, p0, len, bKind, bMark)
  if (fastOk && listBounds.length > 0) {
    out.push(openTag)
    for (let i = 0; i < listBounds.length; i += 2) {
      const ib = Number(listBounds[i + 1])
      out.push('<li>')
      const ia = gfm ? emitCheckbox(s, Number(listBounds[i]), ib, out) : Number(listBounds[i])
      if (!isBlockStart(s, ia, ib, 0, 0, gfm)) {
        emitInline(s, ia, ib, gfm, breaks, links, false, out)
      } else {
        emitBlocksFn(s, ia, ib, gfm, breaks, links, out)
      }
      out.push('</li>\n')
    }
    out.push(`</${tag}>\n`)
    return fp
  }
  out.push(openTag)
  const { items, p, loose } = parseSlowListItems(s, p0, len, bKind, bMark, gfm)
  for (let i = 0; i < items.length; i++) {
    let b = String(items[i])
    out.push('<li>')
    if (gfm) {
      const k = emitCheckbox(b, 0, b.length, out)
      if (k > 0) {
        b = b.slice(k)
      }
    }
    const bnl = nlAfter(b, 0, b.length)
    if (!loose && !isBlockStart(b, 0, bnl, 0, 0, gfm)) {
      emitInline(b, 0, bnl, gfm, breaks, links, false, out)
      if (bnl < b.length) {
        emitBlocksFn(b, bnl + 1, b.length, gfm, breaks, links, out)
      }
    } else {
      emitBlocksFn(b, 0, b.length, gfm, breaks, links, out)
    }
    out.push('</li>\n')
  }
  out.push(`</${tag}>\n`)
  return p
}
