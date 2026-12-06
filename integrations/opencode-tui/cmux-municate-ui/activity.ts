// Copyright 2026 realamex
// SPDX-License-Identifier: Apache-2.0

type Status = "streaming" | "running" | "completed" | "error"
type ToolPart = {
  id: string
  name: string
  state: { status: Status; input: unknown; content?: readonly unknown[]; error?: unknown; metadata?: unknown }
}

function record(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value) ? value as Record<string, unknown> : undefined
}

function string(value: unknown): string | undefined {
  return typeof value === "string" && value.trim() ? value : undefined
}

function sessionID(value: unknown): string | undefined {
  const id = string(value)?.trim()
  return id && /^ses_[A-Za-z0-9]+$/.test(id) ? id : undefined
}

function errorText(part: ToolPart): string | undefined {
  if (part.state.status !== "error") return
  return string(part.state.error) ?? string(record(part.state.error)?.message) ?? "Tool execution failed"
}

const controls = /\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|[\x00-\x08\x0b-\x0c\x0e-\x1f\x7f-\x9f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]/g

function extractOpeningLine(text: string): string {
  let opening = ""
  for (const line of text.split(/\r?\n/)) {
    const trimmed = line.trim()
    if (/^(?:[-=]{3,}|`{3,}.*|~{3,}.*)$/.test(trimmed)) continue
    const clean = trimmed.replace(/^(?:(?:#{1,6}|[-+*>]|\d+[.)])\s+)+/, "")
      .replace(/\*\*|__|`/g, "").replace(controls, "").replace(/\s+/g, " ").trim()
    if (!clean) continue
    if (opening) return `${opening}：${clean}`
    if ([...clean].length > 12) return clean
    opening = clean
  }
  return opening
}

const verbs: ReadonlyMap<string, string> = new Map([
  ["spawn", "Spawn"], ["send", "Send"],
  ["ask", "Ask"], ["answer", "Answer"], ["block", "Block"],
  ["inbox", "Inbox"], ["thread", "Thread"], ["roster", "Roster"],
])
const commonOptions = new Set(["--channel", "--state-dir"])
const spawnValues = new Set([
  "--as", "--role", "--profile", "--model", "--title", "--say", "--task", "--task-file",
  "--mode", "--workspace", "--dir", "--route", "--ready-timeout",
])
const spawnFlags = new Set([
  "--split", "--tab", "--focus", "--no-say", "--no-rename",
])
const sendValues = new Set(["--ref", "--status", "--body-file"])
const sendTypes = new Set(["send", "ask", "answer", "block"])
const outgoingVerbs = new Set(["spawn", "send", "ask", "answer"])

const escapes: Readonly<Record<string, string>> = {
  a: "\x07", b: "\b", e: "\x1b", E: "\x1b", f: "\f", n: "\n", r: "\r", t: "\t", v: "\v",
  "\\": "\\", "'": "'", '"': '"', "?": "?",
}

// Recognize only a single statically readable shell invocation. Never evaluate input.
function shellWords(command: string): { words: string[]; stdin?: string } | undefined {
  const words: string[] = []
  let offset = 0
  let stdin: string | undefined
  let expectHereString = false
  while (offset < command.length) {
    const head = command.slice(offset)
    const space = head.match(/^[ \t]+|^\\\r?\n/)
    if (space) {
      offset += space[0].length
      continue
    }
    if (/^[\r\n]/.test(head)) return !expectHereString && /^\s*$/.test(head) ? { words, stdin } : undefined
    if (head.startsWith("<<")) {
      if (words.length === 0 || expectHereString || stdin !== undefined) return
      if (head.startsWith("<<<")) {
        expectHereString = true
        offset += 3
        continue
      }
      const heredoc = head.match(/^<<(-?)[ \t]*(?:'([\w-]+)'|"([\w-]+)"|\\([\w-]+)|([\w-]+))[ \t]*\r?\n/)
      if (!heredoc) return
      const [, tabs, single, double, escaped, bare] = heredoc
      const delimiter = single ?? double ?? escaped ?? bare
      const lines = head.slice(heredoc[0].length).split(/\r?\n/).map((line) => tabs ? line.replace(/^\t+/, "") : line)
      const end = lines.indexOf(delimiter)
      if (end < 0 || lines.slice(end + 1).some((line) => line.trim())) return
      const body = lines.slice(0, end).join("\n")
      if (bare && /[$`\\]/.test(body)) return
      return { words, stdin: body }
    }

    const wordStart = offset
    if (expectHereString && command[offset] === "~") return
    let word = ""
    while (offset < command.length && !/[ \t\r\n<]/.test(command[offset])) {
      const char = command[offset++]
      const ansi = char === "$" && command[offset] === "'"
      if (ansi || char === "'" || char === '"') {
        const quote = ansi ? command[offset++] : char
        let closed = false
        while (offset < command.length) {
          const literal = command[offset++]
          if (literal === quote) {
            closed = true
            break
          }
          if (literal === "\\" && (ansi || quote === '"')) {
            const next = command[offset++]
            if (next === undefined) return
            if (ansi) {
              const decoded = escapes[next]
              if (decoded === undefined) return
              word += decoded
            } else if (next !== "\n") {
              word += '\\"$`'.includes(next) ? next : `\\${next}`
            }
          } else {
            if (quote === '"' && /[$`]/.test(literal)) return
            word += literal
          }
        }
        if (!closed) return
      } else if (char === "\\") {
        const next = command[offset++]
        if (next === undefined) return
        if (next !== "\n") word += next
      } else {
        if (/[;&|>()[\]{}*?$`!]/.test(char) || (char === "#" && !word)) return
        word += char
      }
    }
    if (offset === wordStart) return
    if (expectHereString) {
      stdin = word
      expectHereString = false
    } else {
      words.push(word)
    }
  }
  return expectHereString ? undefined : { words, stdin }
}

function readOptions(words: string[], kind: "spawn" | "send") {
  const values = kind === "spawn" ? spawnValues : sendValues
  const options = new Map<string, string>()
  const rest: string[] = []
  let workspaceTitle: number | undefined
  for (let i = 0; i < words.length; i++) {
    const arg = words[i]
    if (kind === "send" && arg === "--") return { options, rest: words.slice(i + 1) }
    if (!arg.startsWith("--")) {
      if (kind === "send") return { options, rest: words.slice(i) }
      rest.push(arg)
      continue
    }
    const equals = arg.indexOf("=")
    const key = equals < 0 ? arg : arg.slice(0, equals)
    if (kind === "spawn" && key === "--new-workspace") {
      if (equals < 0 && words[i + 1] && !words[i + 1].startsWith("-")) {
        workspaceTitle = rest.length
        rest.push(words[++i])
      }
    } else if (values.has(kind === "send" ? arg : key)) {
      const value = equals < 0 ? words[++i] : arg.slice(equals + 1)
      if (value === undefined) return
      options.set(key, value)
    } else if (kind !== "spawn" || !spawnFlags.has(arg)) {
      return
    }
  }
  if (workspaceTitle !== undefined && rest.length === 2) rest.splice(workspaceTitle, 1)
  return { options, rest }
}

function dropBusOptions(args: string[], preserveBodySeparator: boolean): string[] | undefined {
  const remaining: string[] = []
  for (let i = 0; i < args.length; i++) {
    const arg = args[i]
    if (arg === "--") return remaining.concat(args.slice(preserveBodySeparator && remaining.length > 0 ? i : i + 1))
    if (commonOptions.has(arg)) {
      if (++i >= args.length) return
    } else if (!commonOptions.has(arg.split("=", 1)[0])) {
      remaining.push(arg)
    }
  }
  return remaining
}

function messageArgs(kind: string, args: string[]) {
  if (kind === "spawn") {
    const parsed = readOptions(args, "spawn")
    if (!parsed || parsed.rest.length !== 1) return
    return { target: parsed.rest[0], body: parsed.options.get("--task") ?? parsed.options.get("--say"), file: parsed.options.get("--task-file") }
  }
  const [target, second] = args
  if (!target) return
  if (kind === "answer") {
    if (second === "--body-file") return args.length === 3 ? { file: args[2] } : undefined
    return { body: args.slice(second === "--" ? 2 : 1).join(" ") || "answer" }
  }
  const hasType = kind === "send" && sendTypes.has(second)
  const parsed = readOptions(args.slice(hasType ? 2 : 1), "send")
  if (!parsed) return
  const file = parsed.options.get("--body-file")
  if (file === undefined ? parsed.rest.length === 0 : parsed.rest.length > 0) return
  return { target, body: parsed.rest.join(" ") || undefined, file, action: hasType ? second : kind }
}

function outputReceipt(kind: string, output: string, action?: string) {
  if (kind === "spawn") {
    const match = output.match(/^cmux-municate spawn: ([\w-]+) -> (ses_[A-Za-z0-9]+|surface:\d+|[a-f\d-]{36})(?: \(event ([a-f\d]{8})\))?$/mi)
    return match && { target: match[1], id: match[3], jumpTo: sessionID(match[2]) }
  }
  const ids = new Set(output.match(/^[a-f\d]{8}$/gm))
  const receipts = [...output.matchAll(/^(send|ask|answer|block) -> ([\w-]+) \(([a-f\d]{8})\)( duplicate)?(?: \[opencode:(ses_[A-Za-z0-9]+)\])?$/gm)]
    .filter((match) => ids.has(match[3]) && match[1] === (action ?? kind))
  if (ids.size !== 1 || receipts.length !== 1) return
  const [, , target, id, duplicate, address] = receipts[0]
  return { target, id, duplicate, jumpTo: sessionID(address) }
}

export function extractActivity(part: ToolPart, context: { sessionTitle(id: string): string | undefined }) {
  if (part.name !== "shell" || part.state.status === "streaming") return
  const command = string(record(part.state.input)?.command)
  const invocation = command && shellWords(command)
  if (!invocation) return
  const [executable, ...params] = invocation.words
  if (!executable?.match(/(?:^|\/)cmux-municate$/)) return
  let index = 0
  while (index < params.length && commonOptions.has(params[index].split("=", 1)[0])) {
    index += params[index].includes("=") ? 1 : 2
  }
  const kind = params[index]
  if (!kind || !/^(spawn|send|ask|answer|inbox|thread|roster)$/.test(kind)) return
  const args = dropBusOptions(params.slice(index + 1), kind === "send" || kind === "ask" || kind === "answer")
  if (!args) return

  const outgoing = outgoingVerbs.has(kind)
  const message = outgoing ? messageArgs(kind, args) : undefined
  if (outgoing && !message) return
  if (invocation.stdin !== undefined && message?.file !== "-") return
  const output = part.state.content?.map(record).flatMap((block) =>
    block?.type === "text" && typeof block.text === "string" ? [block.text] : []).join("\n").replace(/\r\n/g, "\n").trimEnd() ?? ""
  const metadata = record(part.state.metadata)
  const failedExit = typeof metadata?.exit === "number" && metadata.exit !== 0
  const status = failedExit ? "error" : part.state.status
  const result = status === "completed" && metadata?.exit === 0 && metadata.truncated !== true && outgoing
    ? outputReceipt(kind, output, message?.action)
    : undefined
  const jumpTo = result?.jumpTo
  const target = result?.target ?? message?.target
  const directID = sessionID(target?.replace(/^opencode:/, ""))
  const targetLabel = directID ? context.sessionTitle(directID) || `…${directID.slice(-8)}` : target
  const file = message?.file
  const source = file && (file === "-" ? "stdin" : file)
  const body = outgoing ? (file ? invocation.stdin : message?.body) : output || undefined
  const error = errorText(part) ?? (failedExit ? `exit ${metadata?.exit}` : undefined)
  const details = [result?.id && `event: ${result.id}`, jumpTo && `session: ${jumpTo}`, source && `Body source: ${source}`].filter(Boolean).join(" · ")
  return {
    callID: part.id, status, bucket: "bus", verb: `Bus ${verbs.get(message?.action ?? kind)}`, targetLabel,
    subject: body ? extractOpeningLine(body) : source ? `Body source: ${source}` : kind === "thread" ? args.find((arg) => !arg.startsWith("--")) ?? "" : "",
    body, details, jumpTo, meta: result && "duplicate" in result && result.duplicate ? "duplicate" : undefined,
    error, defaultDetail: "collapsed" as const, maxLines: 12, spotlight: true, syntaxPreview: { filetype: "markdown" as const },
  }
}
