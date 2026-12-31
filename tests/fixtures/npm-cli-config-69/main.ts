import escapeHtml from "escape-html"
import ini from "ini"
import minimist from "minimist"
import { basename, dirname, extname, isAbsolute, join, normalize, relative } from "pathe"

const joined = join("/srv/app", "../app/config", "default.ini")
const norm = normalize("C:/work/repo/src/../dist/index.js")
const rel = relative("/srv/app/src", "/srv/app/dist/index.js")
const base = basename(joined)
const dir = dirname(joined)
const ext = extname(joined)
const abs = isAbsolute(joined)

const rawIni = ["mode=production", "[server]", "host=127.0.0.1", "port=8080", "[features]", "cache=true"].join("\n")
const parsedIni = ini.parse(rawIni)
const serializedIni = ini.stringify(parsedIni)
const reparsedIni = ini.parse(serializedIni)

const args = minimist(["--host=0.0.0.0", "-p", "3000", "--verbose", "--tag", "alpha", "--tag", "beta", "serve"])
const rawHtml = "<div class=\"card\">\"Jex\" & fast</div>"
const escaped = escapeHtml(rawHtml)

console.log("pathe", joined, norm, rel, dir, base, ext, abs)
console.log("ini", parsedIni.mode, parsedIni.server.host, String(parsedIni.server.port), String(parsedIni.features.cache), reparsedIni.mode === parsedIni.mode)
console.log("minimist", args.host, args.p, args.verbose, Array.isArray(args.tag) ? args.tag.join(",") : String(args.tag), args._.join(","))
console.log("escapeHtml", escaped)
const ok = joined === "/srv/app/config/default.ini" && ext === ".ini" && abs && parsedIni.server.host === "127.0.0.1" && args.p === 3000 && args.verbose === true && escaped === "&lt;div class=&quot;card&quot;&gt;&quot;Jex&quot; &amp; fast&lt;/div&gt;"
console.log("summary", ok)
