<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { useData } from 'vitepress'
import { formatBytes, HANDOFF_STORAGE_KEY, highlightJson } from './highlight'
import {
  findPresetById,
  type EndpointSample,
  type PlaygroundResponse,
  type PlaygroundRoute,
} from './presets'
import {
  bootSerinusWasm,
  dispatchPlaygroundRequest,
  disposePlaygroundInstance,
  loadPlaygroundProject,
} from './wasm-client'

const props = withDefaults(
  defineProps<{
    preset?: string
    code?: string
    files?: Record<string, string>
    title?: string
    initialMethod?: string
    initialPath?: string
  }>(),
  {},
)

const { isDark } = useData()
const instanceId = `embed-${Math.random().toString(36).slice(2, 10)}`

function resolvePreset() {
  if (props.files && Object.keys(props.files).length > 0) {
    return {
      files: { ...props.files },
      defaultFile: Object.keys(props.files)[0],
      samples: {} as Record<string, EndpointSample>,
      demoToken: undefined as string | undefined,
      title: props.title ?? 'Live Preview',
    }
  }
  if (props.code) {
    return {
      files: { 'lib/main.dart': props.code.trim() + '\n' },
      defaultFile: 'lib/main.dart',
      samples: {} as Record<string, EndpointSample>,
      demoToken: undefined as string | undefined,
      title: props.title ?? 'Live Preview',
    }
  }
  const found = findPresetById(props.preset ?? 'at-glance') ?? findPresetById('at-glance')!
  return {
    files: { ...found.files },
    defaultFile: found.defaultFile,
    samples: found.samples,
    demoToken: found.demoToken,
    title: props.title ?? found.name,
  }
}

const config = resolvePreset()
const wasmStatus = ref<'loading' | 'ready' | 'error'>('loading')
const wasmError = ref('')
const sending = ref(false)
const routes = ref<PlaygroundRoute[]>([])

const activeKey = ref('')
const reqMethod = ref(props.initialMethod ?? 'GET')
const reqPath = ref(props.initialPath ?? '/')
const reqBody = ref('')
const defaultBody = ref('')
const reqToken = ref('')
const response = ref<PlaygroundResponse | null>(null)
const copied = ref(false)

const supportsBody = computed(() =>
  ['POST', 'PUT', 'PATCH'].includes(reqMethod.value.toUpperCase()) ||
  (Boolean(reqBody.value) && !['GET', 'HEAD', 'OPTIONS'].includes(reqMethod.value.toUpperCase())),
)

const isBodyDirty = computed(() => reqBody.value !== defaultBody.value)

const bodyJsonError = computed(() => {
  const trimmed = reqBody.value.trim()
  if (!trimmed) return ''
  try {
    JSON.parse(trimmed)
    return ''
  } catch {
    return 'Invalid JSON'
  }
})

const bodyRows = computed(() => {
  const lines = reqBody.value ? reqBody.value.split('\n').length : 2
  return Math.min(Math.max(lines, 2), 8)
})

const isHtml = computed(() =>
  (response.value?.headers['content-type']?.[0] ?? '').includes('text/html'),
)

const highlightedBody = computed(() =>
  response.value ? highlightJson(response.value.body, true) : '',
)

const statusTone = computed(() => {
  const s = response.value?.status ?? 200
  if (s >= 200 && s < 300) return 'ok'
  if (s >= 400 && s < 500) return 'warn'
  if (s >= 500) return 'err'
  return 'info'
})

function methodTone(method: string): string {
  switch (method.toUpperCase()) {
    case 'GET':
      return 'm-get'
    case 'POST':
      return 'm-post'
    case 'PUT':
      return 'm-put'
    case 'PATCH':
      return 'm-patch'
    case 'DELETE':
      return 'm-delete'
    default:
      return 'm-other'
  }
}

function buildResolvedPath(route: PlaygroundRoute): string {
  const key = `${route.method} ${route.path}`
  const sample = config.samples[key]
  let p = route.path
  for (const param of route.pathParams ?? []) {
    p = p.replace(`:${param}`, encodeURIComponent(sample?.pathParams?.[param] ?? '1'))
  }
  const qs = new URLSearchParams(
    Object.entries(sample?.query ?? {}).filter(([, v]) => v !== ''),
  ).toString()
  return qs ? `${p}?${qs}` : p
}

async function selectAndRun(route: PlaygroundRoute) {
  const key = `${route.method} ${route.path}`
  const sample = config.samples[key]
  activeKey.value = key
  reqMethod.value = route.method
  reqPath.value = buildResolvedPath(route)
  reqBody.value = sample?.body ?? ''
  defaultBody.value = reqBody.value
  reqToken.value = sample?.bearerToken ?? (route.hasGuard ? (config.demoToken ?? '') : '')
  await execute()
}

function formatBody() {
  const trimmed = reqBody.value.trim()
  if (!trimmed) return
  try {
    reqBody.value = JSON.stringify(JSON.parse(trimmed), null, 2)
  } catch {
    // Keep user input as-is if not valid JSON
  }
}

function resetBody() {
  reqBody.value = defaultBody.value
}

function onBodyKeydown(event: KeyboardEvent) {
  if ((event.ctrlKey || event.metaKey) && event.key === 'Enter') {
    event.preventDefault()
    execute()
  }
}

async function execute() {
  if (wasmStatus.value !== 'ready') return
  sending.value = true
  try {
    const headers: Record<string, string> = { Accept: 'application/json' }
    if (reqBody.value.trim()) headers['Content-Type'] = 'application/json'
    if (reqToken.value.trim()) headers['Authorization'] = `Bearer ${reqToken.value.trim()}`

    response.value = await dispatchPlaygroundRequest(
      {
        method: reqMethod.value,
        path: reqPath.value.trim() || '/',
        headers,
        body: ['GET', 'HEAD', 'OPTIONS'].includes(reqMethod.value) ? '' : reqBody.value,
      },
      instanceId,
    )
  } finally {
    sending.value = false
  }
}

function openInPlayground() {
  if (typeof window === 'undefined') return
  try {
    sessionStorage.setItem(
      HANDOFF_STORAGE_KEY,
      JSON.stringify({
        title: config.title,
        files: config.files,
        activeFile: config.defaultFile,
      }),
    )
  } catch {
    // Ignore storage errors
  }
  const base = (import.meta.env.BASE_URL || '/').replace(/\/?$/, '/')
  window.location.href = `${base}playground`
}

function copyOutput() {
  if (!response.value || typeof navigator === 'undefined' || !navigator.clipboard) return
  let text = response.value.body
  try {
    text = JSON.stringify(JSON.parse(text), null, 2)
  } catch {
    // keep plain text
  }
  navigator.clipboard.writeText(text)
  copied.value = true
  setTimeout(() => {
    copied.value = false
  }, 1300)
}

onMounted(async () => {
  try {
    await bootSerinusWasm()
    const loaded = await loadPlaygroundProject(config.files, instanceId)
    if (!loaded.ok) {
      throw new Error(loaded.diagnostics?.[0]?.message ?? 'Failed to load snippet')
    }
    routes.value = loaded.routes
    wasmStatus.value = 'ready'
    if (loaded.routes.length > 0) {
      const preferred = props.initialPath
        ? loaded.routes.find(
            (r) =>
              r.path === props.initialPath &&
              (!props.initialMethod || r.method === props.initialMethod),
          )
        : undefined
      await selectAndRun(preferred ?? loaded.routes[0])
    }
  } catch (err) {
    wasmStatus.value = 'error'
    wasmError.value = err instanceof Error ? err.message : String(err)
  }
})

onBeforeUnmount(() => {
  disposePlaygroundInstance(instanceId)
})
</script>

<template>
  <ClientOnly>
    <div :class="['ep-card not-prose', { 'is-dark': isDark }]">
      <!-- Top mock-browser bar (Elysia at-a-glance style) -->
      <div class="ep-bar">
        <div class="ep-dots" aria-hidden="true">
          <span class="ep-dot ep-dot-r" />
          <span class="ep-dot ep-dot-y" />
          <span class="ep-dot ep-dot-g" />
        </div>

        <form class="ep-address" @submit.prevent="execute">
          <span :class="['ep-method-pill', methodTone(reqMethod)]">{{ reqMethod }}</span>
          <span class="ep-host">localhost:3000</span>
          <input
            v-model="reqPath"
            type="text"
            aria-label="Endpoint path"
            class="ep-path-input"
            spellcheck="false"
          />
          <button
            type="submit"
            class="ep-refresh"
            :disabled="wasmStatus !== 'ready' || sending"
            title="Send request"
          >
            <svg
              :class="['ep-icon', sending ? 'ep-spin' : '']"
              viewBox="0 0 24 24"
              fill="none"
              stroke="currentColor"
              stroke-width="2"
              stroke-linecap="round"
              stroke-linejoin="round"
            >
              <path d="M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8" />
              <path d="M21 3v5h-5" />
            </svg>
          </button>
        </form>

        <button
          type="button"
          class="ep-open-btn"
          @click="openInPlayground"
          title="Open in full Playground with editor"
        >
          <span>Playground</span>
          <svg class="ep-icon-sm" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
            <path d="M7 17 17 7" />
            <path d="M7 7h10v10" />
          </svg>
        </button>
      </div>

      <!-- One-click endpoint strip -->
      <div class="ep-routes" role="tablist" aria-label="Available endpoints">
        <button
          v-for="r in routes"
          :key="`${r.method} ${r.path}`"
          type="button"
          role="tab"
          :aria-selected="activeKey === `${r.method} ${r.path}`"
          :class="['ep-route-chip', activeKey === `${r.method} ${r.path}` ? 'is-active' : '']"
          @click="selectAndRun(r)"
        >
          <span :class="['ep-chip-method', methodTone(r.method)]">{{ r.method }}</span>
          <span class="ep-chip-path">{{ r.path }}</span>
        </button>

        <div v-if="response" class="ep-meta">
          <span :class="['ep-status', `s-${statusTone}`]">
            {{ response.status }} {{ response.reasonPhrase }}
          </span>
          <span class="ep-metric">{{ response.durationMs }}ms</span>
          <span class="ep-metric ep-hide-sm">{{ formatBytes(response.sizeBytes) }}</span>
          <button type="button" class="ep-copy" @click="copyOutput">
            {{ copied ? 'Copied' : 'Copy' }}
          </button>
        </div>
      </div>

      <!-- Editable request body for POST/PUT/PATCH endpoints -->
      <div v-if="supportsBody" class="ep-payload-editor">
        <div class="ep-payload-bar">
          <div class="ep-payload-title">
            <span class="ep-payload-label">Request Body</span>
            <span class="ep-payload-badge">JSON</span>
            <span v-if="bodyJsonError" class="ep-payload-err">{{ bodyJsonError }}</span>
          </div>
          <div class="ep-payload-actions">
            <button
              v-if="reqBody.trim() && !bodyJsonError"
              type="button"
              class="ep-payload-btn"
              @click="formatBody"
            >
              Format
            </button>
            <button
              v-if="isBodyDirty"
              type="button"
              class="ep-payload-btn"
              @click="resetBody"
            >
              Reset
            </button>
            <button
              type="button"
              class="ep-send-btn"
              :disabled="wasmStatus !== 'ready' || sending"
              title="Send request (Ctrl+Enter)"
              @click="execute"
            >
              {{ sending ? 'Sending…' : 'Send' }}
            </button>
          </div>
        </div>
        <textarea
          v-model="reqBody"
          :rows="bodyRows"
          class="ep-payload-textarea"
          aria-label="Request JSON body"
          placeholder='{"key": "value"}'
          spellcheck="false"
          @keydown="onBodyKeydown"
        />
      </div>

      <!-- Clean live output body -->
      <div class="ep-body">
        <div v-if="wasmStatus === 'loading'" class="ep-state">
          <span class="ep-pulse" />
          <span>Booting Serinus WASM…</span>
        </div>
        <div v-else-if="wasmStatus === 'error'" class="ep-state ep-error">
          {{ wasmError }}
        </div>
        <iframe
          v-else-if="response && isHtml"
          :srcdoc="response.body"
          sandbox=""
          class="ep-iframe"
        />
        <pre
          v-else-if="response"
          class="ep-output"
          v-html="highlightedBody"
        />
      </div>
    </div>
  </ClientOnly>
</template>

<style scoped>
.ep-card {
  --ep-bg: #ffffff;
  --ep-chrome: #f7f4ee;
  --ep-surface: #f1ede4;
  --ep-border: #e4dfd3;
  --ep-border-hover: #cbc4b4;
  --ep-text: #1c1917;
  --ep-muted: #78716c;
  --ep-accent: #d97706;
  --ep-shadow: 0 10px 30px -12px rgba(28, 25, 23, 0.12), 0 1px 3px rgba(28, 25, 23, 0.06);

  font-family: ui-sans-serif, system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif;
  margin: 1.5rem 0;
  border-radius: 14px;
  border: 1px solid var(--ep-border);
  background: var(--ep-bg);
  color: var(--ep-text);
  box-shadow: var(--ep-shadow);
  overflow: hidden;
}

.ep-card.is-dark {
  --ep-bg: #121210;
  --ep-chrome: #181815;
  --ep-surface: #1f1f1b;
  --ep-border: #2a2a24;
  --ep-border-hover: #3f3f37;
  --ep-text: #f3f2ee;
  --ep-muted: #939188;
  --ep-accent: #f5c518;
  --ep-shadow: 0 14px 36px -14px rgba(0, 0, 0, 0.65), 0 1px 2px rgba(0, 0, 0, 0.4);
}

.ep-bar {
  display: flex;
  align-items: center;
  gap: 12px;
  padding: 10px 14px;
  background: var(--ep-chrome);
  border-bottom: 1px solid var(--ep-border);
}

.ep-dots {
  display: flex;
  align-items: center;
  gap: 6px;
  flex-shrink: 0;
}

.ep-dot {
  width: 10px;
  height: 10px;
  border-radius: 999px;
  opacity: 0.85;
}
.ep-dot-r { background: #ff5f57; }
.ep-dot-y { background: #febc2e; }
.ep-dot-g { background: #28c840; }

.ep-address {
  display: flex;
  align-items: center;
  flex: 1;
  min-width: 0;
  height: 32px;
  padding: 0 6px 0 8px;
  border-radius: 8px;
  border: 1px solid var(--ep-border);
  background: var(--ep-bg);
  transition: border-color 0.15s ease;
}

.ep-address:focus-within {
  border-color: var(--ep-accent);
}

.ep-method-pill {
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 10px;
  font-weight: 700;
  letter-spacing: 0.04em;
  padding: 2px 6px;
  border-radius: 5px;
  margin-right: 8px;
  flex-shrink: 0;
}

.ep-host {
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
  color: var(--ep-muted);
  user-select: none;
  flex-shrink: 0;
}

.ep-path-input {
  flex: 1;
  min-width: 0;
  border: 0;
  background: transparent;
  color: var(--ep-text);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
  padding: 0 6px 0 1px;
  outline: none;
}

.ep-refresh {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 24px;
  height: 24px;
  border-radius: 6px;
  border: 0;
  background: transparent;
  color: var(--ep-muted);
  cursor: pointer;
  transition: background 0.15s ease, color 0.15s ease;
  flex-shrink: 0;
}

.ep-refresh:hover {
  background: var(--ep-surface);
  color: var(--ep-text);
}

.ep-open-btn {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  height: 30px;
  padding: 0 10px;
  border-radius: 8px;
  border: 1px solid var(--ep-border);
  background: var(--ep-bg);
  color: var(--ep-muted);
  font-size: 12px;
  font-weight: 500;
  cursor: pointer;
  flex-shrink: 0;
  transition: color 0.15s ease, border-color 0.15s ease;
}

.ep-open-btn:hover {
  color: var(--ep-text);
  border-color: var(--ep-border-hover);
}

.ep-icon { width: 14px; height: 14px; }
.ep-icon-sm { width: 12px; height: 12px; }

.ep-spin {
  animation: ep-rotate 0.7s linear infinite;
}
@keyframes ep-rotate {
  to { transform: rotate(360deg); }
}

.ep-routes {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 6px;
  padding: 8px 14px;
  background: var(--ep-chrome);
  border-bottom: 1px solid var(--ep-border);
}

.ep-route-chip {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  padding: 4px 10px;
  border-radius: 999px;
  border: 1px solid var(--ep-border);
  background: var(--ep-bg);
  color: var(--ep-muted);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11.5px;
  cursor: pointer;
  transition: all 0.15s ease;
}

.ep-route-chip:hover {
  color: var(--ep-text);
  border-color: var(--ep-border-hover);
}

.ep-route-chip.is-active {
  color: var(--ep-text);
  border-color: var(--ep-accent);
  box-shadow: 0 0 0 1px var(--ep-accent) inset;
  font-weight: 600;
}

.ep-chip-method {
  font-size: 10px;
  font-weight: 700;
  background: transparent !important;
  padding: 0;
}

.ep-meta {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  margin-left: auto;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11px;
  font-variant-numeric: tabular-nums;
}

.ep-status {
  padding: 2px 7px;
  border-radius: 6px;
  font-weight: 600;
}
.s-ok { color: #059669; background: rgba(16, 185, 129, 0.12); }
.s-warn { color: #d97706; background: rgba(245, 158, 11, 0.14); }
.s-err { color: #e11d48; background: rgba(244, 63, 94, 0.14); }
.s-info { color: #0284c7; background: rgba(14, 165, 233, 0.14); }

.ep-card.is-dark .s-ok { color: #34d399; }
.ep-card.is-dark .s-warn { color: #fbbf24; }
.ep-card.is-dark .s-err { color: #fb7185; }
.ep-card.is-dark .s-info { color: #38bdf8; }

.ep-metric {
  color: var(--ep-muted);
}

.ep-copy {
  border: 0;
  background: transparent;
  color: var(--ep-muted);
  font-size: 11px;
  font-family: inherit;
  cursor: pointer;
  padding: 2px 4px;
  border-radius: 4px;
}
.ep-copy:hover {
  color: var(--ep-text);
  background: var(--ep-surface);
}

.ep-payload-editor {
  display: flex;
  flex-direction: column;
  background: var(--ep-surface);
  border-bottom: 1px solid var(--ep-border);
}

.ep-payload-bar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  padding: 6px 14px;
  border-bottom: 1px solid var(--ep-border);
}

.ep-payload-title {
  display: flex;
  align-items: center;
  gap: 6px;
}

.ep-payload-label {
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  text-transform: uppercase;
  letter-spacing: 0.06em;
  font-size: 10px;
  font-weight: 700;
  color: var(--ep-muted);
}

.ep-payload-badge {
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 9.5px;
  font-weight: 600;
  padding: 1px 5px;
  border-radius: 4px;
  border: 1px solid var(--ep-border);
  background: var(--ep-bg);
  color: var(--ep-muted);
}

.ep-payload-err {
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 10.5px;
  color: #e11d48;
  font-weight: 600;
}

.ep-card.is-dark .ep-payload-err {
  color: #fb7185;
}

.ep-payload-actions {
  display: flex;
  align-items: center;
  gap: 6px;
}

.ep-payload-btn {
  border: 1px solid var(--ep-border);
  background: var(--ep-bg);
  color: var(--ep-muted);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 10.5px;
  font-weight: 600;
  padding: 2px 8px;
  border-radius: 5px;
  cursor: pointer;
  transition: color 0.15s ease, border-color 0.15s ease;
}

.ep-payload-btn:hover {
  color: var(--ep-text);
  border-color: var(--ep-border-hover);
}

.ep-send-btn {
  border: 1px solid var(--ep-accent);
  background: var(--ep-accent);
  color: #121210;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 10.5px;
  font-weight: 700;
  padding: 2px 10px;
  border-radius: 5px;
  cursor: pointer;
  transition: opacity 0.15s ease;
}

.ep-send-btn:hover:not(:disabled) {
  opacity: 0.9;
}

.ep-send-btn:disabled {
  opacity: 0.5;
  cursor: not-allowed;
}

.ep-payload-textarea {
  display: block;
  width: 100%;
  box-sizing: border-box;
  border: 0;
  resize: vertical;
  padding: 10px 14px;
  background: var(--ep-bg);
  color: var(--ep-text);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
  line-height: 1.55;
  outline: none;
}

.ep-payload-textarea:focus {
  box-shadow: inset 2px 0 0 0 var(--ep-accent);
}

.ep-body {
  padding: 16px 18px;
  min-height: 118px;
  max-height: 300px;
  overflow: auto;
  background: var(--ep-bg);
}

.ep-state {
  display: flex;
  align-items: center;
  gap: 8px;
  color: var(--ep-muted);
  font-size: 13px;
  padding: 12px 0;
}

.ep-error { color: #e11d48; }

.ep-pulse {
  width: 8px;
  height: 8px;
  border-radius: 999px;
  background: var(--ep-accent);
  animation: ep-blink 1.2s ease-in-out infinite;
}

@keyframes ep-blink {
  0%, 100% { opacity: 0.3; }
  50% { opacity: 1; }
}

.ep-output {
  margin: 0;
  padding: 0;
  background: transparent;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12.5px;
  line-height: 1.65;
  white-space: pre-wrap;
  word-break: break-word;
  color: var(--ep-text);
}

.ep-iframe {
  width: 100%;
  min-height: 180px;
  border: 1px solid var(--ep-border);
  border-radius: 8px;
  background: #fff;
}

/* HTTP method colors */
.m-get { color: #059669; background: rgba(16, 185, 129, 0.12); }
.m-post { color: #d97706; background: rgba(245, 158, 11, 0.14); }
.m-put { color: #0284c7; background: rgba(14, 165, 233, 0.14); }
.m-patch { color: #7c3aed; background: rgba(139, 92, 246, 0.14); }
.m-delete { color: #e11d48; background: rgba(244, 63, 94, 0.14); }
.m-other { color: var(--ep-muted); background: var(--ep-surface); }

.ep-card.is-dark .m-get { color: #34d399; }
.ep-card.is-dark .m-post { color: #fbbf24; }
.ep-card.is-dark .m-put { color: #38bdf8; }
.ep-card.is-dark .m-patch { color: #a78bfa; }
.ep-card.is-dark .m-delete { color: #fb7185; }

/* JSON syntax tokens */
.ep-output :deep(.json-key) { color: #2b7a7c; font-weight: 600; }
.ep-output :deep(.json-str) { color: #1f8a70; }
.ep-output :deep(.json-num) { color: #6d8f1f; }
.ep-output :deep(.json-bool),
.ep-output :deep(.json-null) { color: #d97706; font-weight: 600; }

.ep-card.is-dark .ep-output :deep(.json-key) { color: #67c5c5; }
.ep-card.is-dark .ep-output :deep(.json-str) { color: #4fd1c5; }
.ep-card.is-dark .ep-output :deep(.json-num) { color: #a3be8c; }
.ep-card.is-dark .ep-output :deep(.json-bool),
.ep-card.is-dark .ep-output :deep(.json-null) { color: #f5c518; }

@media (max-width: 640px) {
  .ep-dots, .ep-host, .ep-hide-sm { display: none; }
}
</style>
