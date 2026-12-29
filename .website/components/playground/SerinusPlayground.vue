<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useData } from 'vitepress'
import CodeEditor from './CodeEditor.vue'
import { formatBytes, HANDOFF_STORAGE_KEY, highlightJson } from './highlight'
import {
  PLAYGROUND_PRESETS,
  type KeyValueRow,
  type PlaygroundDiagnostic,
  type PlaygroundModule,
  type PlaygroundPreset,
  type PlaygroundResponse,
  type PlaygroundRoute,
} from './presets'
import {
  bootSerinusWasm,
  dispatchPlaygroundRequest,
  disposePlaygroundInstance,
  loadPlaygroundProject,
} from './wasm-client'

interface HistoryEntry {
  id: string
  method: string
  path: string
  status: number
  durationMs: number
  timestamp: string
}

const { isDark } = useData()
const HTTP_METHODS = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'] as const
const INSTANCE_ID = 'full-playground'

// Runtime & project state
const wasmStatus = ref<'loading' | 'ready' | 'error'>('loading')
const wasmVersion = ref('')
const wasmError = ref('')
const selectedPresetId = ref(PLAYGROUND_PRESETS[0].id)
const files = ref<Record<string, string>>({ ...PLAYGROUND_PRESETS[0].files })
const activeFile = ref(PLAYGROUND_PRESETS[0].defaultFile)
const dirty = ref(false)
const reloading = ref(false)
const autoReload = ref(true)
const viewMode = ref<'split' | 'bruno' | 'editor'>('split')
const sidebarTab = ref<'endpoints' | 'files'>('endpoints')

let autoReloadTimer: ReturnType<typeof setTimeout> | null = null

// Discovered app graph from Serinus WASM
const routes = ref<PlaygroundRoute[]>([])
const modules = ref<PlaygroundModule[]>([])
const diagnostics = ref<PlaygroundDiagnostic[]>([])
const serverLogs = ref<string[]>([])

// Collection sidebar state
const endpointFilter = ref('')
const collapsedGroups = ref<Record<string, boolean>>({})
const selectedEndpointKey = ref('')
const creatingSidebarFile = ref(false)
const sidebarNewFile = ref('lib/users_controller.dart')

// Bruno request workbench state
const reqMethod = ref('GET')
const reqPathTemplate = ref('/api/tasks')
const reqPath = ref('/api/tasks')
const reqTab = ref<'params' | 'body' | 'headers' | 'auth'>('params')
const pathParams = ref<Record<string, string>>({})
const queryRows = ref<KeyValueRow[]>([])
const headerRows = ref<KeyValueRow[]>([
  { id: 'h-accept', key: 'Accept', value: 'application/json', enabled: true },
])
const bodyMode = ref<'none' | 'json' | 'text'>('none')
const bodyText = ref('')
const authMode = ref<'none' | 'bearer' | 'basic'>('none')
const authToken = ref('')
const authBasicUser = ref('')
const authBasicPass = ref('')

// Bruno response pane state
const sending = ref(false)
const response = ref<PlaygroundResponse | null>(null)
const resTab = ref<'body' | 'headers' | 'console'>('body')
const prettyJson = ref(true)
const previewHtml = ref(false)
const copiedResponse = ref(false)
const history = ref<HistoryEntry[]>([])

const currentPreset = computed<PlaygroundPreset>(
  () => PLAYGROUND_PRESETS.find((p) => p.id === selectedPresetId.value) ?? PLAYGROUND_PRESETS[0],
)

const filteredGroupedRoutes = computed(() => {
  const q = endpointFilter.value.trim().toLowerCase()
  const groups: Record<string, PlaygroundRoute[]> = {}
  for (const r of routes.value) {
    if (
      q &&
      !r.path.toLowerCase().includes(q) &&
      !r.method.toLowerCase().includes(q) &&
      !r.controller.toLowerCase().includes(q)
    ) {
      continue
    }
    const key = r.controller || 'AppController'
    if (!groups[key]) groups[key] = []
    groups[key].push(r)
  }
  return groups
})

const activePathParamKeys = computed(() => {
  const matches = reqPathTemplate.value.match(/:([A-Za-z_][A-Za-z0-9_]*)/g) ?? []
  return matches.map((m) => m.slice(1))
})

const effectiveRequestPath = computed(() => {
  let base = reqPath.value.trim() || '/'
  if (!base.startsWith('/')) base = '/' + base
  const [pathOnly] = base.split('?')
  const params = new URLSearchParams()
  for (const row of queryRows.value) {
    if (row.enabled && row.key.trim()) {
      params.append(row.key.trim(), row.value)
    }
  }
  const qs = params.toString()
  return qs ? `${pathOnly}?${qs}` : pathOnly
})

const isHtmlResponse = computed(() =>
  (response.value?.headers['content-type']?.[0] ?? '').includes('text/html'),
)

const highlightedResponseHtml = computed(() =>
  response.value ? highlightJson(response.value.body, prettyJson.value) : '',
)

const responseHeaderEntries = computed(() => {
  if (!response.value) return []
  const list: Array<{ name: string; value: string }> = []
  for (const [k, vals] of Object.entries(response.value.headers)) {
    for (const v of vals) list.push({ name: k, value: v })
  }
  return list
})

const statusTone = computed(() => {
  const s = response.value?.status ?? 200
  if (s >= 200 && s < 300) return 's-ok'
  if (s >= 400 && s < 500) return 's-warn'
  if (s >= 500) return 's-err'
  return 's-info'
})

function methodClass(method: string): string {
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

function uid(): string {
  return Math.random().toString(36).slice(2, 9)
}

function syncPathFromTemplate() {
  let built = reqPathTemplate.value
  for (const key of activePathParamKeys.value) {
    const val = pathParams.value[key]
    if (val !== undefined && val !== '') {
      built = built.replace(`:${key}`, encodeURIComponent(val))
    }
  }
  reqPath.value = built
}

watch(pathParams, syncPathFromTemplate, { deep: true })

function selectEndpoint(route: PlaygroundRoute, autoSend = false) {
  const key = `${route.method} ${route.path}`
  selectedEndpointKey.value = key
  reqMethod.value = route.method
  reqPathTemplate.value = route.path

  const sample = currentPreset.value.samples[key]
  const nextParams: Record<string, string> = {}
  for (const p of route.pathParams ?? []) {
    nextParams[p] = sample?.pathParams?.[p] ?? '1'
  }
  pathParams.value = nextParams
  syncPathFromTemplate()

  queryRows.value = Object.entries(sample?.query ?? {}).map(([k, v]) => ({
    id: uid(),
    key: k,
    value: v,
    enabled: v !== '',
  }))

  if (sample?.body) {
    bodyMode.value = 'json'
    bodyText.value = sample.body
  } else if (route.method === 'POST' || route.method === 'PUT' || route.method === 'PATCH') {
    bodyMode.value = 'json'
    bodyText.value = '{\n  \n}'
  } else {
    bodyMode.value = 'none'
    bodyText.value = ''
  }

  if (sample?.bearerToken) {
    authMode.value = 'bearer'
    authToken.value = sample.bearerToken
  } else if (route.hasGuard) {
    authMode.value = 'bearer'
    authToken.value = currentPreset.value.demoToken ?? ''
  } else {
    authMode.value = 'none'
    authToken.value = ''
  }

  if (bodyMode.value === 'json') {
    reqTab.value = 'body'
  } else if (Object.keys(nextParams).length > 0 || queryRows.value.length > 0) {
    reqTab.value = 'params'
  } else if (route.hasGuard) {
    reqTab.value = 'auth'
  }

  if (viewMode.value === 'editor') {
    viewMode.value = 'split'
  }

  if (autoSend) {
    sendRequest()
  }
}

function addQueryRow() {
  queryRows.value.push({ id: uid(), key: '', value: '', enabled: true })
}
function removeQueryRow(id: string) {
  queryRows.value = queryRows.value.filter((r) => r.id !== id)
}
function addHeaderRow() {
  headerRows.value.push({ id: uid(), key: '', value: '', enabled: true })
}
function removeHeaderRow(id: string) {
  headerRows.value = headerRows.value.filter((r) => r.id !== id)
}

function formatBodyJson() {
  try {
    bodyText.value = JSON.stringify(JSON.parse(bodyText.value), null, 2)
  } catch {
    // Keep invalid JSON untouched
  }
}

function onUrlInput(val: string) {
  reqPath.value = val
  const qIdx = val.indexOf('?')
  if (qIdx !== -1) {
    const search = new URLSearchParams(val.slice(qIdx + 1))
    const rows: KeyValueRow[] = []
    search.forEach((v, k) => {
      rows.push({ id: uid(), key: k, value: v, enabled: true })
    })
    queryRows.value = rows
    reqPath.value = val.slice(0, qIdx)
  }
}

function buildHeaders(): Record<string, string> {
  const out: Record<string, string> = {}
  for (const row of headerRows.value) {
    if (row.enabled && row.key.trim()) out[row.key.trim()] = row.value
  }
  if (bodyMode.value === 'json' && !Object.keys(out).some((k) => k.toLowerCase() === 'content-type')) {
    out['Content-Type'] = 'application/json'
  } else if (bodyMode.value === 'text' && !Object.keys(out).some((k) => k.toLowerCase() === 'content-type')) {
    out['Content-Type'] = 'text/plain'
  }
  if (authMode.value === 'bearer' && authToken.value.trim()) {
    out['Authorization'] = `Bearer ${authToken.value.trim()}`
  } else if (authMode.value === 'basic' && authBasicUser.value) {
    out['Authorization'] = `Basic ${btoa(`${authBasicUser.value}:${authBasicPass.value}`)}`
  }
  return out
}

async function reloadWasmApp(selectFirst = false) {
  if (wasmStatus.value !== 'ready') return
  if (autoReloadTimer) {
    clearTimeout(autoReloadTimer)
    autoReloadTimer = null
  }
  reloading.value = true
  try {
    const res = await loadPlaygroundProject(files.value, INSTANCE_ID)
    diagnostics.value = res.diagnostics ?? []
    if (res.ok) {
      routes.value = res.routes
      modules.value = res.modules
      dirty.value = false
      if (res.logs?.length) serverLogs.value.push(...res.logs)
      serverLogs.value.push(
        `[WASM] Loaded ${Object.keys(files.value).length} file(s) -> ${res.routes.length} endpoint(s)`,
      )
      if ((selectFirst || !selectedEndpointKey.value) && res.routes.length > 0) {
        selectEndpoint(res.routes[0], false)
      }
    }
  } catch (err) {
    diagnostics.value = [{ file: activeFile.value, line: 1, message: String(err) }]
  } finally {
    reloading.value = false
  }
}

async function sendRequest() {
  if (wasmStatus.value !== 'ready' || sending.value) return
  if (dirty.value) {
    await reloadWasmApp(false)
    if (diagnostics.value.length > 0) return
  }

  sending.value = true
  try {
    const path = effectiveRequestPath.value
    const res = await dispatchPlaygroundRequest(
      {
        method: reqMethod.value,
        path,
        headers: buildHeaders(),
        body: bodyMode.value === 'none' ? '' : bodyText.value,
      },
      INSTANCE_ID,
    )
    response.value = res
    previewHtml.value = (res.headers['content-type']?.[0] ?? '').includes('text/html')
    if (res.logs?.length) serverLogs.value.push(...res.logs)
    history.value.unshift({
      id: uid(),
      method: reqMethod.value,
      path,
      status: res.status,
      durationMs: res.durationMs,
      timestamp: new Date().toLocaleTimeString(),
    })
    if (history.value.length > 25) history.value.pop()
  } finally {
    sending.value = false
  }
}

function switchPreset(presetId: string) {
  const preset = PLAYGROUND_PRESETS.find((p) => p.id === presetId)
  if (!preset) return
  selectedPresetId.value = preset.id
  files.value = { ...preset.files }
  activeFile.value = preset.defaultFile
  dirty.value = false
  response.value = null
  selectedEndpointKey.value = ''
  serverLogs.value = []
  reloadWasmApp(true)
}

function resetPreset() {
  switchPreset(selectedPresetId.value)
}

function onUpdateFile(file: string, content: string) {
  files.value = { ...files.value, [file]: content }
  dirty.value = true
  if (autoReload.value) {
    if (autoReloadTimer) clearTimeout(autoReloadTimer)
    autoReloadTimer = setTimeout(() => {
      reloadWasmApp(false)
    }, 500)
  }
}

function onCreateFile(file: string) {
  const cleaned = file.trim().replace(/^\/+/, '')
  if (!cleaned) return
  const finalName = cleaned.endsWith('.dart') ? cleaned : `${cleaned}.dart`
  if (files.value[finalName]) {
    activeFile.value = finalName
    return
  }
  const baseName = finalName
    .split('/')
    .pop()!
    .replace(/\.dart$/, '')
    .split('_')
    .map((s) => s.charAt(0).toUpperCase() + s.slice(1))
    .join('')
  const className = baseName.endsWith('Controller') ? baseName : `${baseName}Controller`
  const routeBase = '/' + baseName.toLowerCase().replace(/controller$/, '')
  const template = `import 'package:serinus/serinus.dart';

class ${className} extends Controller {
  ${className}() : super('${routeBase}') {
    get('/', (ctx) => {
      'controller': '${className}',
      'message': 'Hello from your custom WASM controller!',
    });
  }
}
`
  files.value = { ...files.value, [finalName]: template }
  activeFile.value = finalName
  dirty.value = true
  if (viewMode.value === 'bruno') viewMode.value = 'split'
  if (autoReload.value) reloadWasmApp(false)
}

function submitSidebarFile() {
  onCreateFile(sidebarNewFile.value)
  creatingSidebarFile.value = false
  sidebarNewFile.value = 'lib/users_controller.dart'
}

function onDeleteFile(file: string) {
  if (file === 'lib/main.dart') return
  const next = { ...files.value }
  delete next[file]
  files.value = next
  if (activeFile.value === file) activeFile.value = Object.keys(next)[0] ?? 'lib/main.dart'
  dirty.value = true
  if (autoReload.value) reloadWasmApp(false)
}

function copyResponse() {
  if (!response.value || typeof navigator === 'undefined' || !navigator.clipboard) return
  let text = response.value.body
  if (prettyJson.value) {
    try {
      text = JSON.stringify(JSON.parse(text), null, 2)
    } catch {
      // keep raw text
    }
  }
  navigator.clipboard.writeText(text)
  copiedResponse.value = true
  setTimeout(() => {
    copiedResponse.value = false
  }, 1300)
}

function onGlobalKeydown(e: KeyboardEvent) {
  if ((e.metaKey || e.ctrlKey) && e.key === 'Enter') {
    e.preventDefault()
    sendRequest()
  }
}

function consumeHandoffFromEmbed() {
  if (typeof window === 'undefined') return
  try {
    const raw = sessionStorage.getItem(HANDOFF_STORAGE_KEY)
    if (!raw) return
    sessionStorage.removeItem(HANDOFF_STORAGE_KEY)
    const parsed = JSON.parse(raw) as {
      files?: Record<string, string>
      activeFile?: string
    }
    if (parsed.files && Object.keys(parsed.files).length > 0) {
      files.value = parsed.files
      activeFile.value =
        parsed.activeFile && parsed.files[parsed.activeFile]
          ? parsed.activeFile
          : Object.keys(parsed.files)[0]
      selectedEndpointKey.value = ''
    }
  } catch {
    // Ignore invalid handoff payload
  }
}

onMounted(async () => {
  consumeHandoffFromEmbed()
  try {
    const bridge = await bootSerinusWasm()
    wasmVersion.value = bridge.version
    wasmStatus.value = 'ready'
    await reloadWasmApp(true)
    if (routes.value.length > 0) await sendRequest()
  } catch (err) {
    wasmStatus.value = 'error'
    wasmError.value = err instanceof Error ? err.message : String(err)
  }
})

onBeforeUnmount(() => {
  if (autoReloadTimer) clearTimeout(autoReloadTimer)
  disposePlaygroundInstance(INSTANCE_ID)
})
</script>

<template>
  <div :class="['pg-app', { 'is-dark': isDark }]" @keydown="onGlobalKeydown">
    <!-- Top Studio Header -->
    <header class="pg-header">
      <div class="pg-header-left">
        <div class="pg-brand">
          <img src="/serinus-logo.png" alt="Serinus" class="pg-logo" />
          <span class="pg-title">Playground</span>
        </div>

        <span class="pg-divider" />

        <select
          :value="selectedPresetId"
          aria-label="Select playground preset"
          class="pg-select"
          @change="switchPreset(($event.target as HTMLSelectElement).value)"
        >
          <option v-for="preset in PLAYGROUND_PRESETS" :key="preset.id" :value="preset.id">
            {{ preset.name }}
          </option>
        </select>

        <span :class="['pg-pill', `is-${wasmStatus}`]">
          <span :class="['pg-pill-dot', reloading || wasmStatus === 'loading' ? 'is-pulse' : '']" />
          <template v-if="wasmStatus === 'ready'">
            {{ reloading ? 'Reloading…' : 'WASM Ready' }}
          </template>
          <template v-else-if="wasmStatus === 'loading'">Booting WASM…</template>
          <template v-else>WASM Error</template>
        </span>
      </div>

      <!-- Segmented workspace mode switcher -->
      <div class="pg-segmented" role="tablist" aria-label="Workspace layout">
        <button
          v-for="mode in (['split', 'bruno', 'editor'] as const)"
          :key="mode"
          type="button"
          role="tab"
          :aria-selected="viewMode === mode"
          :class="['pg-seg-btn', viewMode === mode ? 'is-active' : '']"
          @click="viewMode = mode"
        >
          {{ mode === 'split' ? 'Split' : mode === 'bruno' ? 'API Client' : 'Editor' }}
        </button>
      </div>

      <div class="pg-header-right">
        <label class="pg-auto-toggle" title="Automatically reload WASM when code changes">
          <input v-model="autoReload" type="checkbox" />
          <span>Auto</span>
        </label>

        <button
          type="button"
          :disabled="wasmStatus !== 'ready' || reloading"
          :class="['pg-btn', dirty ? 'pg-btn-accent' : '']"
          title="Reload Serinus WASM (Ctrl+S)"
          @click="reloadWasmApp(false)"
        >
          <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
            <path d="M21 12a9 9 0 0 0-9-9 9.75 9.75 0 0 0-6.74 2.74L3 8" />
            <path d="M3 3v5h5" />
            <path d="M3 12a9 9 0 0 0 9 9 9.75 9.75 0 0 0 6.74-2.74L21 16" />
            <path d="M16 16h5v5" />
          </svg>
          <span>{{ dirty ? 'Apply' : 'Reload' }}</span>
        </button>

        <button type="button" class="pg-btn pg-btn-ghost" title="Reset preset" @click="resetPreset">
          Reset
        </button>
      </div>
    </header>

    <div v-if="wasmStatus === 'error'" class="pg-error-banner">
      Failed to initialize WebAssembly runtime: {{ wasmError }}. Ensure your browser supports WasmGC (Chrome 119+, Firefox 120+, Safari 18.2+).
    </div>

    <!-- Main 3-Pane Studio Body -->
    <div class="pg-main">
      <!-- LEFT SIDEBAR: Cleanly Tabbed between Endpoints (Bruno Collection) and Files -->
      <aside class="pg-sidebar">
        <div class="pg-side-tabs">
          <button
            type="button"
            :class="['pg-side-tab', sidebarTab === 'endpoints' ? 'is-active' : '']"
            @click="sidebarTab = 'endpoints'"
          >
            Endpoints
            <span class="pg-count">{{ routes.length }}</span>
          </button>
          <button
            type="button"
            :class="['pg-side-tab', sidebarTab === 'files' ? 'is-active' : '']"
            @click="sidebarTab = 'files'"
          >
            Files
            <span class="pg-count">{{ Object.keys(files).length }}</span>
          </button>
        </div>

        <!-- ENDPOINTS COLLECTION VIEW (Bruno style) -->
        <template v-if="sidebarTab === 'endpoints'">
          <div class="pg-search-wrap">
            <svg class="pg-search-icon" width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
              <circle cx="11" cy="11" r="8" />
              <path d="m21 21-4.3-4.3" />
            </svg>
            <input
              v-model="endpointFilter"
              type="text"
              placeholder="Search routes…"
              class="pg-search-input"
            />
          </div>

          <div class="pg-side-scroll">
            <div v-if="routes.length === 0 && wasmStatus === 'ready'" class="pg-empty-side">
              No endpoints registered yet.
            </div>

            <div v-for="(groupRoutes, controllerName) in filteredGroupedRoutes" :key="controllerName" class="pg-group">
              <button
                type="button"
                class="pg-group-head"
                @click="collapsedGroups[controllerName] = !collapsedGroups[controllerName]"
              >
                <svg
                  :class="['pg-chevron', collapsedGroups[controllerName] ? 'is-closed' : '']"
                  width="12"
                  height="12"
                  viewBox="0 0 24 24"
                  fill="none"
                  stroke="currentColor"
                  stroke-width="2.2"
                  stroke-linecap="round"
                  stroke-linejoin="round"
                >
                  <path d="m6 9 6 6 6-6" />
                </svg>
                <span class="pg-group-name">{{ controllerName }}</span>
                <span class="pg-group-count">{{ groupRoutes.length }}</span>
              </button>

              <div v-if="!collapsedGroups[controllerName]" class="pg-group-items">
                <div
                  v-for="r in groupRoutes"
                  :key="`${r.method} ${r.path}`"
                  :class="['pg-route-row', selectedEndpointKey === `${r.method} ${r.path}` ? 'is-active' : '']"
                  @click="selectEndpoint(r, false)"
                >
                  <span :class="['pg-route-method', methodClass(r.method)]">{{ r.method }}</span>
                  <span class="pg-route-path" :title="r.path">{{ r.path }}</span>
                  <svg
                    v-if="r.hasGuard"
                    class="pg-lock"
                    width="11"
                    height="11"
                    viewBox="0 0 24 24"
                    fill="none"
                    stroke="currentColor"
                    stroke-width="2.2"
                    stroke-linecap="round"
                    stroke-linejoin="round"
                    title="Protected by Guard"
                  >
                    <rect width="18" height="11" x="3" y="11" rx="2" ry="2" />
                    <path d="M7 11V7a5 5 0 0 1 10 0v4" />
                  </svg>
                  <button
                    type="button"
                    class="pg-quick-run"
                    title="Send immediately"
                    @click.stop="selectEndpoint(r, true)"
                  >
                    <svg width="11" height="11" viewBox="0 0 24 24" fill="currentColor">
                      <path d="M8 5.14v14l11-7-11-7z" />
                    </svg>
                  </button>
                </div>
              </div>
            </div>
          </div>
        </template>

        <!-- FILES EXPLORER VIEW -->
        <template v-else>
          <div class="pg-files-bar">
            <span class="pg-files-label">lib/</span>
            <button
              type="button"
              class="pg-link-btn"
              @click="creatingSidebarFile = !creatingSidebarFile"
            >
              + New file
            </button>
          </div>

          <form v-if="creatingSidebarFile" class="pg-side-new-form" @submit.prevent="submitSidebarFile">
            <input
              v-model="sidebarNewFile"
              type="text"
              class="pg-search-input"
              placeholder="lib/users_controller.dart"
              autofocus
              @keydown.escape="creatingSidebarFile = false"
            />
            <button type="submit" class="pg-btn pg-btn-accent">Add</button>
          </form>

          <div class="pg-side-scroll">
            <div
              v-for="file in Object.keys(files)"
              :key="file"
              :class="['pg-file-row', activeFile === file ? 'is-active' : '']"
              @click="activeFile = file; if (viewMode === 'bruno') viewMode = 'split'"
            >
              <span class="pg-dart-dot" />
              <span class="pg-file-path">{{ file }}</span>
              <button
                v-if="file !== 'lib/main.dart'"
                type="button"
                class="pg-row-del"
                title="Delete file"
                @click.stop="onDeleteFile(file)"
              >
                <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round">
                  <path d="M18 6 6 18M6 6l12 12" />
                </svg>
              </button>
            </div>
          </div>
        </template>

        <div class="pg-side-footer">
          <span>{{ modules.length || 1 }} module · {{ wasmVersion || 'WASM' }}</span>
        </div>
      </aside>

      <!-- WORKSPACE CONTENT: Editor + Bruno Client -->
      <div :class="['pg-workspace', `mode-${viewMode}`]">
        <!-- FILE EDITOR -->
        <section v-show="viewMode === 'split' || viewMode === 'editor'" class="pg-editor-pane">
          <CodeEditor
            :files="files"
            :active-file="activeFile"
            :dirty="dirty"
            :diagnostics="diagnostics"
            @update:active-file="activeFile = $event"
            @update-file="onUpdateFile"
            @create-file="onCreateFile"
            @delete-file="onDeleteFile"
            @run="reloadWasmApp(false)"
          />
        </section>

        <!-- BRUNO API WORKBENCH -->
        <section v-show="viewMode === 'split' || viewMode === 'bruno'" class="pg-bruno-pane">
          <!-- Iconic unified Bruno URL Bar -->
          <div class="pg-url-wrap">
            <div class="pg-url-bar">
              <select
                v-model="reqMethod"
                aria-label="HTTP Method"
                :class="['pg-method-select', methodClass(reqMethod)]"
              >
                <option v-for="m in HTTP_METHODS" :key="m" :value="m">{{ m }}</option>
              </select>

              <span class="pg-url-sep" />
              <span class="pg-url-host">http://localhost:3000</span>

              <input
                :value="effectiveRequestPath"
                type="text"
                aria-label="Request path"
                placeholder="/api/tasks"
                class="pg-url-input"
                spellcheck="false"
                @input="onUrlInput(($event.target as HTMLInputElement).value)"
                @keydown.enter="sendRequest"
              />

              <button
                type="button"
                :disabled="wasmStatus !== 'ready' || sending"
                class="pg-send-btn"
                title="Send request (Ctrl+Enter)"
                @click="sendRequest"
              >
                <span>{{ sending ? 'Sending' : 'Send' }}</span>
                <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round">
                  <path d="M5 12h14" />
                  <path d="m12 5 7 7-7 7" />
                </svg>
              </button>
            </div>
          </div>

          <!-- Request + Response split (horizontal in API Client mode, vertical in Split mode) -->
          <div :class="['pg-bruno-body', viewMode === 'bruno' ? 'is-horizontal' : 'is-vertical']">
            <!-- REQUEST PANE -->
            <div class="pg-req-pane">
              <div class="pg-underline-tabs">
                <button
                  v-for="tab in (['params', 'body', 'headers', 'auth'] as const)"
                  :key="tab"
                  type="button"
                  :class="['pg-utab', reqTab === tab ? 'is-active' : '']"
                  @click="reqTab = tab"
                >
                  <span>{{ tab }}</span>
                  <span
                    v-if="tab === 'params' && activePathParamKeys.length + queryRows.filter((r) => r.enabled && r.key).length > 0"
                    class="pg-utab-badge"
                  >
                    {{ activePathParamKeys.length + queryRows.filter((r) => r.enabled && r.key).length }}
                  </span>
                  <span
                    v-else-if="tab === 'headers' && headerRows.filter((r) => r.enabled && r.key).length > 0"
                    class="pg-utab-badge"
                  >
                    {{ headerRows.filter((r) => r.enabled && r.key).length }}
                  </span>
                  <span v-else-if="tab === 'body' && bodyMode !== 'none'" class="pg-utab-dot" />
                  <span v-else-if="tab === 'auth' && authMode !== 'none'" class="pg-utab-dot is-warn" />
                </button>
              </div>

              <div class="pg-pane-scroll">
                <!-- PARAMS -->
                <div v-if="reqTab === 'params'" class="pg-section-stack">
                  <div v-if="activePathParamKeys.length > 0" class="pg-kv-block">
                    <div class="pg-kv-head">
                      <span>Path Parameters</span>
                    </div>
                    <div class="pg-kv-table">
                      <div v-for="paramKey in activePathParamKeys" :key="paramKey" class="pg-kv-row is-path">
                        <span class="pg-kv-key-static">:{{ paramKey }}</span>
                        <input v-model="pathParams[paramKey]" type="text" placeholder="value" class="pg-kv-input" />
                      </div>
                    </div>
                  </div>

                  <div class="pg-kv-block">
                    <div class="pg-kv-head">
                      <span>Query Parameters</span>
                      <button type="button" class="pg-link-btn" @click="addQueryRow">+ Add</button>
                    </div>
                    <div v-if="queryRows.length === 0" class="pg-muted-note">
                      No query parameters.
                    </div>
                    <div v-else class="pg-kv-table">
                      <div v-for="row in queryRows" :key="row.id" class="pg-kv-row">
                        <input v-model="row.enabled" type="checkbox" class="pg-chk" />
                        <input v-model="row.key" type="text" placeholder="key" class="pg-kv-input" />
                        <input v-model="row.value" type="text" placeholder="value" class="pg-kv-input" />
                        <button type="button" class="pg-row-del" @click="removeQueryRow(row.id)">×</button>
                      </div>
                    </div>
                  </div>
                </div>

                <!-- BODY -->
                <div v-else-if="reqTab === 'body'" class="pg-body-tab">
                  <div class="pg-kv-head">
                    <div class="pg-mini-seg">
                      <button
                        v-for="mode in (['none', 'json', 'text'] as const)"
                        :key="mode"
                        type="button"
                        :class="['pg-mini-seg-btn', bodyMode === mode ? 'is-active' : '']"
                        @click="bodyMode = mode"
                      >
                        {{ mode }}
                      </button>
                    </div>
                    <button v-if="bodyMode === 'json'" type="button" class="pg-link-btn" @click="formatBodyJson">
                      Prettify
                    </button>
                  </div>

                  <div v-if="bodyMode === 'none'" class="pg-muted-note">
                    This request has no body.
                  </div>
                  <textarea
                    v-else
                    v-model="bodyText"
                    spellcheck="false"
                    placeholder='{"title": "New Task"}'
                    class="pg-body-editor"
                  />
                </div>

                <!-- HEADERS -->
                <div v-else-if="reqTab === 'headers'" class="pg-kv-block">
                  <div class="pg-kv-head">
                    <span>Request Headers</span>
                    <button type="button" class="pg-link-btn" @click="addHeaderRow">+ Add</button>
                  </div>
                  <div class="pg-kv-table">
                    <div v-for="row in headerRows" :key="row.id" class="pg-kv-row">
                      <input v-model="row.enabled" type="checkbox" class="pg-chk" />
                      <input v-model="row.key" type="text" placeholder="Header" class="pg-kv-input" />
                      <input v-model="row.value" type="text" placeholder="Value" class="pg-kv-input" />
                      <button type="button" class="pg-row-del" @click="removeHeaderRow(row.id)">×</button>
                    </div>
                  </div>
                </div>

                <!-- AUTH -->
                <div v-else class="pg-section-stack">
                  <div class="pg-kv-head">
                    <div class="pg-mini-seg">
                      <button
                        v-for="mode in (['none', 'bearer', 'basic'] as const)"
                        :key="mode"
                        type="button"
                        :class="['pg-mini-seg-btn', authMode === mode ? 'is-active' : '']"
                        @click="authMode = mode"
                      >
                        {{ mode }}
                      </button>
                    </div>
                    <button
                      v-if="currentPreset.demoToken"
                      type="button"
                      class="pg-link-btn"
                      @click="authMode = 'bearer'; authToken = currentPreset.demoToken!"
                    >
                      Fill demo token
                    </button>
                  </div>

                  <div v-if="authMode === 'none'" class="pg-muted-note">
                    No Authorization header will be attached.
                  </div>

                  <div v-else-if="authMode === 'bearer'" class="pg-field">
                    <label>Bearer Token</label>
                    <input
                      v-model="authToken"
                      type="text"
                      placeholder="serinus-demo-token"
                      class="pg-text-input"
                    />
                  </div>

                  <div v-else class="pg-two-col">
                    <div class="pg-field">
                      <label>Username</label>
                      <input v-model="authBasicUser" type="text" class="pg-text-input" />
                    </div>
                    <div class="pg-field">
                      <label>Password</label>
                      <input v-model="authBasicPass" type="password" class="pg-text-input" />
                    </div>
                  </div>
                </div>
              </div>
            </div>

            <!-- RESPONSE PANE -->
            <div class="pg-res-pane">
              <div class="pg-res-bar">
                <div class="pg-underline-tabs is-inline">
                  <button
                    v-for="tab in (['body', 'headers', 'console'] as const)"
                    :key="tab"
                    type="button"
                    :class="['pg-utab', resTab === tab ? 'is-active' : '']"
                    @click="resTab = tab"
                  >
                    <span>{{ tab === 'body' ? 'Response' : tab }}</span>
                    <span v-if="tab === 'headers' && responseHeaderEntries.length" class="pg-utab-badge">
                      {{ responseHeaderEntries.length }}
                    </span>
                    <span v-if="tab === 'console' && serverLogs.length" class="pg-utab-badge">
                      {{ serverLogs.length }}
                    </span>
                  </button>
                </div>

                <div v-if="response" class="pg-res-meta">
                  <span :class="['pg-status-chip', statusTone]">
                    {{ response.status }} {{ response.reasonPhrase }}
                  </span>
                  <span class="pg-metric">{{ response.durationMs }} ms</span>
                  <span class="pg-metric">{{ formatBytes(response.sizeBytes) }}</span>

                  <button
                    v-if="resTab === 'body' && isHtmlResponse"
                    type="button"
                    class="pg-micro-btn"
                    @click="previewHtml = !previewHtml"
                  >
                    {{ previewHtml ? 'Source' : 'Preview' }}
                  </button>
                  <button
                    v-else-if="resTab === 'body'"
                    type="button"
                    class="pg-micro-btn"
                    @click="prettyJson = !prettyJson"
                  >
                    {{ prettyJson ? 'Pretty' : 'Raw' }}
                  </button>
                  <button v-if="resTab === 'body'" type="button" class="pg-micro-btn" @click="copyResponse">
                    {{ copiedResponse ? 'Copied' : 'Copy' }}
                  </button>
                </div>
              </div>

              <div class="pg-res-scroll">
                <div v-if="!response && resTab !== 'console'" class="pg-res-empty">
                  <div class="pg-res-empty-title">Ready to send</div>
                  <div class="pg-res-empty-sub">Select an endpoint on the left or press ⌘↵ to execute against Serinus WASM.</div>
                </div>

                <template v-else-if="resTab === 'body' && response">
                  <div v-if="!response.body" class="pg-muted-note">
                    Empty response body ({{ response.status }} {{ response.reasonPhrase }})
                  </div>
                  <iframe
                    v-else-if="isHtmlResponse && previewHtml"
                    :srcdoc="response.body"
                    sandbox=""
                    class="pg-html-frame"
                  />
                  <pre v-else class="pg-json" v-html="highlightedResponseHtml" />
                </template>

                <template v-else-if="resTab === 'headers' && response">
                  <div class="pg-hdr-table">
                    <div v-for="(h, i) in responseHeaderEntries" :key="i" class="pg-hdr-row">
                      <span class="pg-hdr-name">{{ h.name }}</span>
                      <span class="pg-hdr-val">{{ h.value }}</span>
                    </div>
                  </div>
                </template>

                <template v-else-if="resTab === 'console'">
                  <div class="pg-console-grid">
                    <div class="pg-console-box">
                      <div class="pg-kv-head">
                        <span>Server Logs</span>
                        <button v-if="serverLogs.length" type="button" class="pg-link-btn" @click="serverLogs = []">
                          Clear
                        </button>
                      </div>
                      <div class="pg-log-list">
                        <div v-if="serverLogs.length === 0" class="pg-muted-note">
                          Use print() in any handler to log here.
                        </div>
                        <div v-for="(line, i) in serverLogs" :key="i" class="pg-log-line">{{ line }}</div>
                      </div>
                    </div>

                    <div class="pg-console-box">
                      <div class="pg-kv-head">
                        <span>History</span>
                      </div>
                      <div class="pg-log-list">
                        <div v-if="history.length === 0" class="pg-muted-note">No requests yet.</div>
                        <button
                          v-for="item in history"
                          :key="item.id"
                          type="button"
                          class="pg-hist-row"
                          @click="reqMethod = item.method; onUrlInput(item.path); sendRequest()"
                        >
                          <span :class="['pg-route-method', methodClass(item.method)]">{{ item.method }}</span>
                          <span class="pg-hist-path">{{ item.path }}</span>
                          <span class="pg-hist-meta">{{ item.status }} · {{ item.durationMs }}ms</span>
                        </button>
                      </div>
                    </div>
                  </div>
                </template>
              </div>
            </div>
          </div>
        </section>
      </div>
    </div>
  </div>
</template>

<style scoped>
.pg-app {
  --pg-bg: #f6f4ef;
  --pg-surface: #ffffff;
  --pg-surface-2: #f3efe6;
  --pg-hover: #ece7db;
  --pg-border: #e3ded1;
  --pg-border-strong: #ccc5b5;
  --pg-text: #1c1917;
  --pg-muted: #78716c;
  --pg-dim: #a8a29e;
  --pg-accent: #d97706;
  --pg-accent-fg: #ffffff;

  display: flex;
  flex-direction: column;
  width: 100%;
  height: calc(100vh - var(--vp-nav-height, 64px));
  min-height: 600px;
  background: var(--pg-bg);
  color: var(--pg-text);
  font-family: ui-sans-serif, system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif;
  font-size: 13px;
  overflow: hidden;
}

.pg-app.is-dark {
  --pg-bg: #0e0e0d;
  --pg-surface: #141412;
  --pg-surface-2: #1b1b18;
  --pg-hover: #23231f;
  --pg-border: #262622;
  --pg-border-strong: #3a3a33;
  --pg-text: #f2f1ec;
  --pg-muted: #939188;
  --pg-dim: #63625b;
  --pg-accent: #f5c518;
  --pg-accent-fg: #121210;
}

/* Header */
.pg-header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  height: 48px;
  padding: 0 16px;
  background: var(--pg-surface);
  border-bottom: 1px solid var(--pg-border);
  flex-shrink: 0;
}

.pg-header-left,
.pg-header-right {
  display: flex;
  align-items: center;
  gap: 10px;
  min-width: 0;
}

.pg-brand {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  flex-shrink: 0;
}

.pg-logo {
  width: 22px;
  height: 22px;
}

.pg-title {
  font-size: 13.5px;
  font-weight: 700;
  letter-spacing: -0.01em;
}

.pg-divider {
  width: 1px;
  height: 18px;
  background: var(--pg-border);
}

.pg-select {
  height: 30px;
  padding: 0 10px;
  border-radius: 7px;
  border: 1px solid var(--pg-border);
  background: var(--pg-surface-2);
  color: var(--pg-text);
  font-size: 12.5px;
  font-weight: 500;
  outline: none;
  cursor: pointer;
}
.pg-select:focus {
  border-color: var(--pg-accent);
}

.pg-pill {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  height: 24px;
  padding: 0 9px;
  border-radius: 999px;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11px;
  font-weight: 500;
}
.pg-pill.is-ready {
  color: #059669;
  background: rgba(16, 185, 129, 0.12);
}
.pg-app.is-dark .pg-pill.is-ready {
  color: #34d399;
}
.pg-pill.is-loading {
  color: var(--pg-accent);
  background: rgba(245, 197, 24, 0.14);
}
.pg-pill.is-error {
  color: #e11d48;
  background: rgba(225, 29, 72, 0.14);
}

.pg-pill-dot {
  width: 6px;
  height: 6px;
  border-radius: 999px;
  background: currentColor;
}
.pg-pill-dot.is-pulse {
  animation: pg-pulse 1.1s ease-in-out infinite;
}
@keyframes pg-pulse {
  0%, 100% { opacity: 0.35; }
  50% { opacity: 1; }
}

.pg-segmented {
  display: inline-flex;
  padding: 2px;
  border-radius: 8px;
  background: var(--pg-surface-2);
  border: 1px solid var(--pg-border);
}

.pg-seg-btn {
  height: 26px;
  padding: 0 12px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--pg-muted);
  font-size: 12px;
  font-weight: 500;
  cursor: pointer;
  transition: all 0.14s ease;
}
.pg-seg-btn:hover { color: var(--pg-text); }
.pg-seg-btn.is-active {
  background: var(--pg-surface);
  color: var(--pg-text);
  font-weight: 600;
  box-shadow: 0 1px 2px rgba(0, 0, 0, 0.14);
}

.pg-auto-toggle {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  font-size: 12px;
  color: var(--pg-muted);
  cursor: pointer;
  user-select: none;
}
.pg-auto-toggle input { accent-color: var(--pg-accent); cursor: pointer; }

.pg-btn {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  height: 30px;
  padding: 0 11px;
  border-radius: 7px;
  border: 1px solid var(--pg-border);
  background: var(--pg-surface-2);
  color: var(--pg-text);
  font-size: 12px;
  font-weight: 500;
  cursor: pointer;
  transition: border-color 0.14s ease, background 0.14s ease;
}
.pg-btn:hover { border-color: var(--pg-border-strong); }
.pg-btn:disabled { opacity: 0.5; cursor: default; }

.pg-btn-accent {
  background: var(--pg-accent);
  border-color: var(--pg-accent);
  color: var(--pg-accent-fg);
  font-weight: 600;
}

.pg-btn-ghost {
  background: transparent;
  border-color: transparent;
  color: var(--pg-muted);
}
.pg-btn-ghost:hover {
  background: var(--pg-surface-2);
  color: var(--pg-text);
  border-color: transparent;
}

.pg-error-banner {
  padding: 10px 16px;
  background: rgba(225, 29, 72, 0.1);
  border-bottom: 1px solid rgba(225, 29, 72, 0.3);
  color: #e11d48;
  font-size: 12px;
}

/* Main Layout */
.pg-main {
  display: flex;
  flex: 1;
  min-height: 0;
  overflow: hidden;
}

/* Sidebar */
.pg-sidebar {
  width: 256px;
  display: flex;
  flex-direction: column;
  background: var(--pg-surface);
  border-right: 1px solid var(--pg-border);
  flex-shrink: 0;
  min-height: 0;
}

.pg-side-tabs {
  display: grid;
  grid-template-columns: 1fr 1fr;
  height: 38px;
  border-bottom: 1px solid var(--pg-border);
  flex-shrink: 0;
}

.pg-side-tab {
  position: relative;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 6px;
  border: 0;
  background: transparent;
  color: var(--pg-muted);
  font-size: 12px;
  font-weight: 500;
  cursor: pointer;
}
.pg-side-tab:hover { color: var(--pg-text); }
.pg-side-tab.is-active {
  color: var(--pg-text);
  font-weight: 600;
}
.pg-side-tab.is-active::after {
  content: '';
  position: absolute;
  left: 16px;
  right: 16px;
  bottom: 0;
  height: 2px;
  background: var(--pg-accent);
  border-radius: 2px 2px 0 0;
}

.pg-count {
  padding: 0 5px;
  border-radius: 999px;
  background: var(--pg-surface-2);
  color: var(--pg-muted);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 10px;
}

.pg-search-wrap {
  position: relative;
  padding: 10px 10px 8px;
  flex-shrink: 0;
}

.pg-search-icon {
  position: absolute;
  left: 20px;
  top: 50%;
  transform: translateY(-50%);
  color: var(--pg-dim);
  pointer-events: none;
}

.pg-search-input {
  width: 100%;
  height: 30px;
  padding: 0 10px 0 28px;
  border-radius: 7px;
  border: 1px solid var(--pg-border);
  background: var(--pg-surface-2);
  color: var(--pg-text);
  font-size: 12px;
  outline: none;
}
.pg-search-input:focus {
  border-color: var(--pg-accent);
}

.pg-side-scroll {
  flex: 1;
  overflow-y: auto;
  padding: 4px 8px 12px;
  min-height: 0;
}

.pg-empty-side {
  padding: 24px 12px;
  text-align: center;
  color: var(--pg-muted);
  font-size: 12px;
}

.pg-group {
  margin-bottom: 6px;
}

.pg-group-head {
  display: flex;
  align-items: center;
  gap: 6px;
  width: 100%;
  padding: 6px 6px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--pg-muted);
  font-size: 11.5px;
  font-weight: 600;
  cursor: pointer;
}
.pg-group-head:hover {
  background: var(--pg-surface-2);
  color: var(--pg-text);
}

.pg-chevron {
  transition: transform 0.14s ease;
  flex-shrink: 0;
}
.pg-chevron.is-closed { transform: rotate(-90deg); }

.pg-group-name {
  flex: 1;
  text-align: left;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.pg-group-count {
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 10px;
  color: var(--pg-dim);
}

.pg-group-items {
  display: flex;
  flex-direction: column;
  gap: 1px;
  padding-left: 6px;
}

.pg-route-row {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 6px 8px;
  border-radius: 7px;
  cursor: pointer;
  transition: background 0.12s ease;
}
.pg-route-row:hover { background: var(--pg-surface-2); }
.pg-route-row.is-active {
  background: var(--pg-hover);
  box-shadow: inset 2px 0 0 var(--pg-accent);
}

.pg-route-method {
  width: 44px;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 10px;
  font-weight: 700;
  letter-spacing: 0.02em;
  flex-shrink: 0;
}

.pg-route-path {
  flex: 1;
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11.5px;
  color: var(--pg-text);
}

.pg-lock {
  color: #f59e0b;
  flex-shrink: 0;
}

.pg-quick-run {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 20px;
  height: 20px;
  border: 0;
  border-radius: 5px;
  background: transparent;
  color: var(--pg-accent);
  opacity: 0;
  cursor: pointer;
  flex-shrink: 0;
}
.pg-route-row:hover .pg-quick-run { opacity: 1; }
.pg-quick-run:hover { background: rgba(245, 197, 24, 0.16); }

.pg-files-bar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 10px 12px 6px;
}

.pg-files-label {
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11px;
  font-weight: 600;
  color: var(--pg-muted);
}

.pg-side-new-form {
  display: flex;
  gap: 6px;
  padding: 0 10px 8px;
}
.pg-side-new-form .pg-search-input { padding-left: 10px; }

.pg-file-row {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 6px 8px;
  border-radius: 7px;
  cursor: pointer;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11.5px;
  color: var(--pg-muted);
}
.pg-file-row:hover {
  background: var(--pg-surface-2);
  color: var(--pg-text);
}
.pg-file-row.is-active {
  background: var(--pg-hover);
  color: var(--pg-text);
  font-weight: 600;
  box-shadow: inset 2px 0 0 var(--pg-accent);
}

.pg-dart-dot {
  width: 6px;
  height: 6px;
  border-radius: 999px;
  background: #38bdf8;
  flex-shrink: 0;
}

.pg-file-path {
  flex: 1;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.pg-side-footer {
  height: 26px;
  display: flex;
  align-items: center;
  padding: 0 12px;
  border-top: 1px solid var(--pg-border);
  background: var(--pg-surface-2);
  color: var(--pg-dim);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 10.5px;
  flex-shrink: 0;
}

/* Workspace panes */
.pg-workspace {
  display: flex;
  flex: 1;
  min-width: 0;
  min-height: 0;
  overflow: hidden;
}

.pg-editor-pane {
  display: flex;
  flex-direction: column;
  min-width: 0;
  min-height: 0;
  overflow: hidden;
}

.pg-workspace.mode-split .pg-editor-pane {
  width: 48%;
  border-right: 1px solid var(--pg-border);
}

.pg-workspace.mode-editor .pg-editor-pane {
  flex: 1;
}

.pg-bruno-pane {
  display: flex;
  flex-direction: column;
  flex: 1;
  min-width: 0;
  min-height: 0;
  background: var(--pg-bg);
  overflow: hidden;
}

/* Iconic unified Bruno URL Bar */
.pg-url-wrap {
  padding: 12px 14px;
  background: var(--pg-surface);
  border-bottom: 1px solid var(--pg-border);
  flex-shrink: 0;
}

.pg-url-bar {
  display: flex;
  align-items: center;
  height: 38px;
  padding: 3px 3px 3px 6px;
  border-radius: 9px;
  border: 1px solid var(--pg-border);
  background: var(--pg-surface-2);
  transition: border-color 0.14s ease;
}
.pg-url-bar:focus-within {
  border-color: var(--pg-accent);
  background: var(--pg-surface);
}

.pg-method-select {
  height: 30px;
  padding: 0 8px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
  font-weight: 700;
  outline: none;
  cursor: pointer;
  flex-shrink: 0;
}

.pg-url-sep {
  width: 1px;
  height: 18px;
  background: var(--pg-border);
  margin: 0 8px 0 4px;
  flex-shrink: 0;
}

.pg-url-host {
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
  color: var(--pg-dim);
  user-select: none;
  flex-shrink: 0;
}

.pg-url-input {
  flex: 1;
  min-width: 0;
  height: 100%;
  border: 0;
  background: transparent;
  color: var(--pg-text);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12.5px;
  padding: 0 8px 0 1px;
  outline: none;
}

.pg-send-btn {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  height: 30px;
  padding: 0 14px;
  border: 0;
  border-radius: 6px;
  background: var(--pg-accent);
  color: var(--pg-accent-fg);
  font-size: 12px;
  font-weight: 700;
  cursor: pointer;
  flex-shrink: 0;
  transition: opacity 0.14s ease;
}
.pg-send-btn:hover { opacity: 0.92; }
.pg-send-btn:disabled { opacity: 0.5; cursor: default; }

/* Bruno Body Split */
.pg-bruno-body {
  display: flex;
  flex: 1;
  min-height: 0;
  overflow: hidden;
}

.pg-bruno-body.is-vertical {
  flex-direction: column;
}
.pg-bruno-body.is-vertical .pg-req-pane {
  height: 40%;
  min-height: 170px;
  border-bottom: 1px solid var(--pg-border);
}

.pg-bruno-body.is-horizontal {
  flex-direction: row;
}
.pg-bruno-body.is-horizontal .pg-req-pane {
  width: 48%;
  border-right: 1px solid var(--pg-border);
}

.pg-req-pane,
.pg-res-pane {
  display: flex;
  flex-direction: column;
  min-width: 0;
  min-height: 0;
  overflow: hidden;
  background: var(--pg-surface);
}
.pg-res-pane { flex: 1; }

/* Underline tabs */
.pg-underline-tabs {
  display: flex;
  align-items: center;
  gap: 4px;
  height: 38px;
  padding: 0 14px;
  border-bottom: 1px solid var(--pg-border);
  flex-shrink: 0;
}
.pg-underline-tabs.is-inline {
  padding: 0;
  border-bottom: 0;
}

.pg-utab {
  position: relative;
  display: inline-flex;
  align-items: center;
  gap: 6px;
  height: 100%;
  padding: 0 10px;
  border: 0;
  background: transparent;
  color: var(--pg-muted);
  font-size: 12px;
  font-weight: 500;
  text-transform: capitalize;
  cursor: pointer;
}
.pg-utab:hover { color: var(--pg-text); }
.pg-utab.is-active {
  color: var(--pg-text);
  font-weight: 600;
}
.pg-utab.is-active::after {
  content: '';
  position: absolute;
  left: 6px;
  right: 6px;
  bottom: 0;
  height: 2px;
  background: var(--pg-accent);
  border-radius: 2px 2px 0 0;
}

.pg-utab-badge {
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 10px;
  color: var(--pg-accent);
}

.pg-utab-dot {
  width: 5px;
  height: 5px;
  border-radius: 999px;
  background: var(--pg-accent);
}
.pg-utab-dot.is-warn { background: #f59e0b; }

.pg-pane-scroll {
  flex: 1;
  overflow-y: auto;
  padding: 12px 14px;
  min-height: 0;
}

.pg-section-stack {
  display: flex;
  flex-direction: column;
  gap: 14px;
}

.pg-kv-block {
  display: flex;
  flex-direction: column;
  gap: 6px;
}

.pg-kv-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  font-size: 11px;
  font-weight: 600;
  text-transform: uppercase;
  letter-spacing: 0.05em;
  color: var(--pg-muted);
}

.pg-link-btn {
  border: 0;
  background: transparent;
  color: var(--pg-accent);
  font-size: 11.5px;
  font-weight: 600;
  text-transform: none;
  letter-spacing: 0;
  cursor: pointer;
}
.pg-link-btn:hover { text-decoration: underline; }

/* Borderless Bruno-style key/value table */
.pg-kv-table {
  border: 1px solid var(--pg-border);
  border-radius: 8px;
  overflow: hidden;
  background: var(--pg-bg);
}

.pg-kv-row {
  display: grid;
  grid-template-columns: 28px 1fr 1.4fr 28px;
  align-items: center;
  border-bottom: 1px solid var(--pg-border);
}
.pg-kv-row.is-path {
  grid-template-columns: 120px 1fr;
}
.pg-kv-row:last-child { border-bottom: 0; }

.pg-chk {
  justify-self: center;
  accent-color: var(--pg-accent);
  cursor: pointer;
}

.pg-kv-key-static {
  padding: 7px 10px;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
  font-weight: 600;
  color: var(--pg-accent);
  border-right: 1px solid var(--pg-border);
  background: var(--pg-surface-2);
}

.pg-kv-input {
  width: 100%;
  height: 32px;
  padding: 0 10px;
  border: 0;
  border-right: 1px solid var(--pg-border);
  background: transparent;
  color: var(--pg-text);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
  outline: none;
}
.pg-kv-row .pg-kv-input:last-of-type { border-right: 0; }
.pg-kv-input::placeholder { color: var(--pg-dim); }

.pg-row-del {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 24px;
  height: 24px;
  border: 0;
  border-radius: 5px;
  background: transparent;
  color: var(--pg-dim);
  font-size: 14px;
  cursor: pointer;
  justify-self: center;
}
.pg-row-del:hover {
  color: #e11d48;
  background: rgba(225, 29, 72, 0.1);
}

.pg-muted-note {
  color: var(--pg-muted);
  font-size: 12px;
  padding: 4px 0;
}

/* Body tab */
.pg-body-tab {
  display: flex;
  flex-direction: column;
  height: 100%;
  gap: 8px;
}

.pg-mini-seg {
  display: inline-flex;
  padding: 2px;
  border-radius: 6px;
  background: var(--pg-surface-2);
  border: 1px solid var(--pg-border);
}

.pg-mini-seg-btn {
  padding: 2px 9px;
  border: 0;
  border-radius: 4px;
  background: transparent;
  color: var(--pg-muted);
  font-size: 11px;
  font-weight: 500;
  text-transform: uppercase;
  cursor: pointer;
}
.pg-mini-seg-btn.is-active {
  background: var(--pg-surface);
  color: var(--pg-text);
  font-weight: 600;
}

.pg-body-editor {
  width: 100%;
  flex: 1;
  min-height: 92px;
  padding: 10px 12px;
  border-radius: 8px;
  border: 1px solid var(--pg-border);
  background: var(--pg-bg);
  color: var(--pg-text);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
  line-height: 1.6;
  resize: none;
  outline: none;
}
.pg-body-editor:focus { border-color: var(--pg-accent); }

/* Auth fields */
.pg-field {
  display: flex;
  flex-direction: column;
  gap: 5px;
}
.pg-field label {
  font-size: 11px;
  font-weight: 600;
  color: var(--pg-muted);
}
.pg-text-input {
  height: 34px;
  padding: 0 10px;
  border-radius: 7px;
  border: 1px solid var(--pg-border);
  background: var(--pg-bg);
  color: var(--pg-text);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
  outline: none;
}
.pg-text-input:focus { border-color: var(--pg-accent); }

.pg-two-col {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 10px;
}

/* Response pane */
.pg-res-bar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  flex-wrap: wrap;
  gap: 8px;
  min-height: 38px;
  padding: 0 14px;
  border-bottom: 1px solid var(--pg-border);
  flex-shrink: 0;
}

.pg-res-meta {
  display: flex;
  align-items: center;
  gap: 10px;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11px;
  font-variant-numeric: tabular-nums;
}

.pg-status-chip {
  padding: 2px 8px;
  border-radius: 6px;
  font-weight: 700;
}
.s-ok { color: #059669; background: rgba(16, 185, 129, 0.14); }
.s-warn { color: #d97706; background: rgba(245, 158, 11, 0.15); }
.s-err { color: #e11d48; background: rgba(225, 29, 72, 0.14); }
.s-info { color: #0284c7; background: rgba(14, 165, 233, 0.14); }

.pg-app.is-dark .s-ok { color: #34d399; }
.pg-app.is-dark .s-warn { color: #fbbf24; }
.pg-app.is-dark .s-err { color: #fb7185; }
.pg-app.is-dark .s-info { color: #38bdf8; }

.pg-metric { color: var(--pg-muted); }

.pg-micro-btn {
  padding: 3px 7px;
  border-radius: 5px;
  border: 1px solid var(--pg-border);
  background: var(--pg-surface-2);
  color: var(--pg-muted);
  font-family: inherit;
  font-size: 11px;
  cursor: pointer;
}
.pg-micro-btn:hover { color: var(--pg-text); border-color: var(--pg-border-strong); }

.pg-res-scroll {
  flex: 1;
  overflow: auto;
  padding: 14px 16px;
  min-height: 0;
  background: var(--pg-bg);
}

.pg-res-empty {
  height: 100%;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 4px;
  text-align: center;
}
.pg-res-empty-title { font-size: 13px; font-weight: 600; color: var(--pg-text); }
.pg-res-empty-sub { font-size: 12px; color: var(--pg-muted); }

.pg-json {
  margin: 0;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12.5px;
  line-height: 1.65;
  white-space: pre-wrap;
  word-break: break-word;
}

.pg-html-frame {
  width: 100%;
  height: 100%;
  min-height: 200px;
  border: 1px solid var(--pg-border);
  border-radius: 8px;
  background: #fff;
}

.pg-hdr-table {
  border: 1px solid var(--pg-border);
  border-radius: 8px;
  overflow: hidden;
  background: var(--pg-surface);
}
.pg-hdr-row {
  display: grid;
  grid-template-columns: 180px 1fr;
  gap: 12px;
  padding: 7px 12px;
  border-bottom: 1px solid var(--pg-border);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12px;
}
.pg-hdr-row:last-child { border-bottom: 0; }
.pg-hdr-name { color: var(--pg-accent); font-weight: 600; }
.pg-hdr-val { color: var(--pg-text); word-break: break-all; }

.pg-console-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(220px, 1fr));
  gap: 12px;
}
.pg-console-box {
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.pg-log-list {
  padding: 10px;
  border-radius: 8px;
  border: 1px solid var(--pg-border);
  background: var(--pg-surface);
  max-height: 220px;
  overflow-y: auto;
  display: flex;
  flex-direction: column;
  gap: 4px;
}
.pg-log-line {
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11.5px;
  color: var(--pg-text);
}
.pg-hist-row {
  display: flex;
  align-items: center;
  gap: 8px;
  width: 100%;
  padding: 5px 6px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  text-align: left;
  cursor: pointer;
}
.pg-hist-row:hover { background: var(--pg-surface-2); }
.pg-hist-path {
  flex: 1;
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11.5px;
  color: var(--pg-text);
}
.pg-hist-meta {
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 10.5px;
  color: var(--pg-muted);
  flex-shrink: 0;
}

/* HTTP method colors */
.m-get { color: #059669; }
.m-post { color: #d97706; }
.m-put { color: #0284c7; }
.m-patch { color: #7c3aed; }
.m-delete { color: #e11d48; }
.m-other { color: var(--pg-muted); }

.pg-app.is-dark .m-get { color: #34d399; }
.pg-app.is-dark .m-post { color: #fbbf24; }
.pg-app.is-dark .m-put { color: #38bdf8; }
.pg-app.is-dark .m-patch { color: #a78bfa; }
.pg-app.is-dark .m-delete { color: #fb7185; }

/* JSON syntax tokens */
.pg-json :deep(.json-key) { color: #2b7a7c; font-weight: 600; }
.pg-json :deep(.json-str) { color: #1f8a70; }
.pg-json :deep(.json-num) { color: #6d8f1f; }
.pg-json :deep(.json-bool),
.pg-json :deep(.json-null) { color: #d97706; font-weight: 600; }

.pg-app.is-dark .pg-json :deep(.json-key) { color: #67c5c5; }
.pg-app.is-dark .pg-json :deep(.json-str) { color: #4fd1c5; }
.pg-app.is-dark .pg-json :deep(.json-num) { color: #a3be8c; }
.pg-app.is-dark .pg-json :deep(.json-bool),
.pg-app.is-dark .pg-json :deep(.json-null) { color: #f5c518; }

/* Responsive stack on smaller viewports */
@media (max-width: 1024px) {
  .pg-main { flex-direction: column; }
  .pg-sidebar {
    width: 100%;
    max-height: 210px;
    border-right: 0;
    border-bottom: 1px solid var(--pg-border);
  }
  .pg-workspace.mode-split { flex-direction: column; }
  .pg-workspace.mode-split .pg-editor-pane {
    width: 100%;
    height: 44%;
    border-right: 0;
    border-bottom: 1px solid var(--pg-border);
  }
  .pg-bruno-body.is-horizontal { flex-direction: column; }
  .pg-bruno-body.is-horizontal .pg-req-pane {
    width: 100%;
    height: 42%;
    border-right: 0;
    border-bottom: 1px solid var(--pg-border);
  }
  .pg-url-host, .pg-auto-toggle { display: none; }
}
</style>
