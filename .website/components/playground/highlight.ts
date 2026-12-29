const DART_KEYWORDS = new Set([
  'import', 'export', 'library', 'part', 'class', 'extends', 'with', 'implements',
  'final', 'const', 'var', 'late', 'static', 'void', 'return', 'if', 'else', 'for',
  'in', 'while', 'do', 'switch', 'case', 'default', 'break', 'continue', 'throw',
  'try', 'catch', 'finally', 'async', 'await', 'true', 'false', 'null', 'new',
  'this', 'super', 'get', 'set', 'is', 'as', 'required', 'abstract', 'base', 'sealed',
])

export function escapeHtml(s: string): string {
  return s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
}

export function highlightDart(src: string): string {
  const tokenRe =
    /(\/\/[^\n]*|\/\*[\s\S]*?\*\/|r?(?:'''[\s\S]*?'''|"""[\s\S]*?"""|'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*")|@[A-Za-z_]\w*|\b\d+(?:\.\d+)?\b|\b[A-Za-z_]\w*\b)/g

  let out = ''
  let last = 0
  let match: RegExpExecArray | null

  while ((match = tokenRe.exec(src)) !== null) {
    if (match.index > last) {
      out += escapeHtml(src.slice(last, match.index))
    }
    const tok = match[0]
    const esc = escapeHtml(tok)

    if (tok.startsWith('//') || tok.startsWith('/*')) {
      out += `<span class="tok-comment">${esc}</span>`
    } else if (
      tok.startsWith("'") ||
      tok.startsWith('"') ||
      tok.startsWith("r'") ||
      tok.startsWith('r"')
    ) {
      out += `<span class="tok-string">${esc}</span>`
    } else if (tok.startsWith('@')) {
      out += `<span class="tok-keyword">${esc}</span>`
    } else if (/^\d/.test(tok)) {
      out += `<span class="tok-number">${esc}</span>`
    } else if (DART_KEYWORDS.has(tok)) {
      out += `<span class="tok-keyword">${esc}</span>`
    } else if (/^[A-Z]/.test(tok)) {
      out += `<span class="tok-type">${esc}</span>`
    } else if (src[match.index + tok.length] === '(') {
      out += `<span class="tok-fn">${esc}</span>`
    } else {
      out += esc
    }
    last = match.index + tok.length
  }

  if (last < src.length) {
    out += escapeHtml(src.slice(last))
  }
  return out + '\n'
}

export function highlightJson(raw: string, pretty = true): string {
  if (!raw) return ''
  let text = raw
  if (pretty) {
    try {
      text = JSON.stringify(JSON.parse(raw), null, 2)
    } catch {
      return escapeHtml(raw)
    }
  }
  const escaped = escapeHtml(text)
  if (!pretty) return escaped
  return escaped.replace(
    /("(?:\\u[\da-fA-F]{4}|\\[^u]|[^\\"])*"(?:\s*:)?|\b(?:true|false|null)\b|-?\d+(?:\.\d*)?(?:[eE][+-]?\d+)?)/g,
    (m) => {
      if (m.startsWith('"')) {
        return m.endsWith(':')
          ? `<span class="json-key">${m}</span>`
          : `<span class="json-str">${m}</span>`
      }
      if (m === 'true' || m === 'false') return `<span class="json-bool">${m}</span>`
      if (m === 'null') return `<span class="json-null">${m}</span>`
      return `<span class="json-num">${m}</span>`
    },
  )
}

export function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`
  return `${(bytes / 1024).toFixed(2)} KB`
}

export const HANDOFF_STORAGE_KEY = 'serinus:playground:handoff'
