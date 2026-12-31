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
  listBounds.length = 0

  let fp = p0

  let fastOk = true

  let firstL = true
  while (fp < len) {
    const nl = nlAfter(s, fp, len)
    if (firstL) {
      firstL = false
    } else if (
      isHr(s, fp, nl) ||
      !matchListHead(s, fp, nl) ||
      bKind !== lhKind ||
      (bKind === 0 && bMark !== lhMark)
    ) {
      break
    }

    const ia = fp + lhInd
    const q = nextLine(nl, len)
    if (q < len) {
      const qnl = nlAfter(s, q, len)
      if (isBlankRange(s, q, qnl)) {
        let pk = nextLine(qnl, len)
        while (pk < len) {
          const pknl = nlAfter(s, pk, len)
          if (!isBlankRange(s, pk, pknl)) {
            break
          }
          pk = nextLine(pknl, len)
        }
        if (pk < len) {
          const pknl = nlAfter(s, pk, len)
          if (
            countSp(s, pk, pknl) >= lhInd ||
            (!isHr(s, pk, pknl) &&
              matchListHead(s, pk, pknl) &&
              bKind === lhKind &&
              (bKind > 0 || bMark === lhMark))
          ) {
            fastOk = false
            break
          }
        }
        listBounds.push(ia)
        listBounds.push(nl)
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

    listBounds.push(ia)
    listBounds.push(nl)
    fp = q
  }
  if (fastOk && listBounds.length > 0) {
    out.push(ordered && startNum !== 1 ? `<${tag} start="${startNum}">\n` : `<${tag}>\n`)
    for (let i = 0; i < listBounds.length; i += 2) {
      let ia = Number(listBounds[i])
      const ib = Number(listBounds[i + 1])
      out.push('<li>')
      if (
        gfm &&
        ib - ia >= 4 &&
        s.charCodeAt(ia) === 91 &&
        (s.charCodeAt(ia + 1) === 32 ||
          s.charCodeAt(ia + 1) === 120 ||
          s.charCodeAt(ia + 1) === 88) &&
        s.charCodeAt(ia + 2) === 93 &&
        (s.charCodeAt(ia + 3) === 32 || s.charCodeAt(ia + 3) === 9)
      ) {
        out.push(
          s.charCodeAt(ia + 1) !== 32
            ? '<input checked="" disabled="" type="checkbox"> '
            : '<input disabled="" type="checkbox"> ',
        )
        ia += 4
        while (ia < ib && (s.charCodeAt(ia) === 32 || s.charCodeAt(ia) === 9)) {
          ia++
        }
      }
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
  out.push(ordered && startNum !== 1 ? `<${tag} start="${startNum}">\n` : `<${tag}>\n`)

  const items: string[] = []

  let p = p0

  let loose = false
  while (p < len) {
    const nl = nlAfter(s, p, len)
    if (
      isHr(s, p, nl) ||
      !matchListHead(s, p, nl) ||
      bKind !== lhKind ||
      (bKind === 0 && bMark !== lhMark)
    ) {
      break
    }

    const ind = lhInd
    const b0 = s.slice(p + ind, nl)
    let bp: string[] | null = null
    let q = nextLine(nl, len)
    while (q < len) {
      const qnl = nlAfter(s, q, len)
      if (isBlankRange(s, q, qnl)) {
        let pk = nextLine(qnl, len)
        while (pk < len) {
          const pknl = nlAfter(s, pk, len)
          if (!isBlankRange(s, pk, pknl)) {
            break
          }
          pk = nextLine(pknl, len)
        }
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
        if (
          !isHr(s, pk, pknl) &&
          matchListHead(s, pk, pknl) &&
          bKind === lhKind &&
          (bKind > 0 || bMark === lhMark)
        ) {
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
        if (!isBlockStart(s, q, qnl, nq, nlAfter(s, nq, len), gfm)) {
          if (!bp) {
            bp = [b0]
          }
          bp.push(s.slice(q + ci, qnl))
          q = nq
        } else {
          break
        }
      }
    }

    items.push(bp ? bp.join('\n') : b0)
    p = q
  }
  for (let i = 0; i < items.length; i++) {
    let b = String(items[i])
    out.push('<li>')
    if (
      gfm &&
      b.length >= 4 &&
      b.charCodeAt(0) === 91 &&
      (b.charCodeAt(1) === 32 || b.charCodeAt(1) === 120 || b.charCodeAt(1) === 88) &&
      b.charCodeAt(2) === 93 &&
      (b.charCodeAt(3) === 32 || b.charCodeAt(3) === 9)
    ) {
      out.push(
        b.charCodeAt(1) !== 32
          ? '<input checked="" disabled="" type="checkbox"> '
          : '<input disabled="" type="checkbox"> ',
      )
      let k = 4
      while (k < b.length && (b.charCodeAt(k) === 32 || b.charCodeAt(k) === 9)) {
        k++
      }
      b = b.slice(k)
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
