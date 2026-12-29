<script setup lang="ts">
import { computed, ref } from 'vue'
import { useData } from 'vitepress'
import { highlightDart } from './highlight'
import type { PlaygroundDiagnostic } from './presets'

const props = defineProps<{
  files: Record<string, string>
  activeFile: string
  dirty: boolean
  diagnostics: PlaygroundDiagnostic[]
}>()

const emit = defineEmits<{
  (e: 'update:activeFile', file: string): void
  (e: 'updateFile', file: string, content: string): void
  (e: 'createFile', file: string): void
  (e: 'deleteFile', file: string): void
  (e: 'run'): void
}>()

const { isDark } = useData()
const textareaRef = ref<HTMLTextAreaElement | null>(null)
const preRef = ref<HTMLPreElement | null>(null)
const gutterRef = ref<HTMLDivElement | null>(null)
const creatingFile = ref(false)
const newFileName = ref('lib/custom_controller.dart')
const copied = ref(false)

const fileList = computed(() => Object.keys(props.files))
const currentContent = computed(() => props.files[props.activeFile] ?? '')
const lineCount = computed(() => Math.max(1, currentContent.value.split('\n').length))
const highlightedHtml = computed(() => highlightDart(currentContent.value))

const activeDiagnostic = computed(
  () => props.diagnostics.find((d) => d.file === props.activeFile) ?? props.diagnostics[0] ?? null,
)

function syncScroll() {
  const ta = textareaRef.value
  if (!ta) return
  if (preRef.value) {
    preRef.value.scrollTop = ta.scrollTop
    preRef.value.scrollLeft = ta.scrollLeft
  }
  if (gutterRef.value) {
    gutterRef.value.scrollTop = ta.scrollTop
  }
}

function onInput(event: Event) {
  const val = (event.target as HTMLTextAreaElement).value
  emit('updateFile', props.activeFile, val)
}

function onKeydown(event: KeyboardEvent) {
  if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 's') {
    event.preventDefault()
    emit('run')
    return
  }
  if (event.key === 'Tab') {
    event.preventDefault()
    const ta = textareaRef.value
    if (!ta) return
    const start = ta.selectionStart
    const end = ta.selectionEnd
    const value = currentContent.value
    const next = value.slice(0, start) + '  ' + value.slice(end)
    emit('updateFile', props.activeFile, next)
    requestAnimationFrame(() => {
      ta.selectionStart = ta.selectionEnd = start + 2
    })
  }
}

function submitNewFile() {
  const cleaned = newFileName.value.trim().replace(/^\/+/, '')
  if (!cleaned) return
  const finalName = cleaned.endsWith('.dart') ? cleaned : `${cleaned}.dart`
  emit('createFile', finalName)
  creatingFile.value = false
  newFileName.value = 'lib/custom_controller.dart'
}

function copyCurrent() {
  if (typeof navigator === 'undefined' || !navigator.clipboard) return
  navigator.clipboard.writeText(currentContent.value)
  copied.value = true
  setTimeout(() => {
    copied.value = false
  }, 1400)
}

function shortName(path: string): string {
  const parts = path.split('/')
  return parts[parts.length - 1] || path
}
</script>

<template>
  <div :class="['ce-root', { 'is-dark': isDark }]">
    <!-- Tab strip -->
    <div class="ce-tabs">
      <div class="ce-tab-list">
        <button
          v-for="file in fileList"
          :key="file"
          type="button"
          :class="['ce-tab', file === activeFile ? 'is-active' : '']"
          :title="file"
          @click="emit('update:activeFile', file)"
        >
          <span :class="['ce-file-dot', file === activeFile ? 'is-active' : '']" />
          <span class="ce-tab-name">{{ shortName(file) }}</span>
          <span
            v-if="file !== 'lib/main.dart' && fileList.length > 1"
            role="button"
            tabindex="0"
            class="ce-tab-close"
            title="Remove file"
            @click.stop="emit('deleteFile', file)"
          >
            <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round">
              <path d="M18 6 6 18M6 6l12 12" />
            </svg>
          </span>
        </button>

        <button
          v-if="!creatingFile"
          type="button"
          class="ce-add-btn"
          title="New Dart file"
          @click="creatingFile = true"
        >
          <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round">
            <path d="M12 5v14M5 12h14" />
          </svg>
        </button>

        <form v-else class="ce-new-form" @submit.prevent="submitNewFile">
          <input
            v-model="newFileName"
            type="text"
            class="ce-new-input"
            placeholder="lib/users_controller.dart"
            autofocus
            @keydown.escape="creatingFile = false"
          />
          <button type="submit" class="ce-new-submit">Add</button>
          <button type="button" class="ce-new-cancel" @click="creatingFile = false">×</button>
        </form>
      </div>

      <div class="ce-actions">
        <span v-if="dirty" class="ce-dirty-dot" title="Unsaved edits" />
        <button type="button" class="ce-icon-btn" :title="copied ? 'Copied!' : 'Copy file'" @click="copyCurrent">
          <svg v-if="!copied" width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
            <rect width="14" height="14" x="8" y="8" rx="2" ry="2" />
            <path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2" />
          </svg>
          <svg v-else width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="#10b981" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round">
            <path d="M20 6 9 17l-5-5" />
          </svg>
        </button>
      </div>
    </div>

    <!-- Error diagnostic bar -->
    <div v-if="activeDiagnostic" class="ce-diag">
      <span class="ce-diag-badge">Error</span>
      <span class="ce-diag-msg">
        {{ activeDiagnostic.file }}:{{ activeDiagnostic.line }} — {{ activeDiagnostic.message }}
      </span>
    </div>

    <!-- Editor canvas -->
    <div class="ce-canvas">
      <div ref="gutterRef" aria-hidden="true" class="ce-gutter">
        <div
          v-for="n in lineCount"
          :key="n"
          :class="['ce-line-num', activeDiagnostic && activeDiagnostic.file === activeFile && activeDiagnostic.line === n ? 'is-err' : '']"
        >
          {{ n }}
        </div>
      </div>

      <div class="ce-stage">
        <pre ref="preRef" aria-hidden="true" class="ce-layer ce-highlight" v-html="highlightedHtml" />
        <textarea
          ref="textareaRef"
          :value="currentContent"
          spellcheck="false"
          autocomplete="off"
          autocorrect="off"
          autocapitalize="off"
          aria-label="Dart code editor"
          class="ce-layer ce-textarea"
          @input="onInput"
          @scroll="syncScroll"
          @keydown="onKeydown"
        />
      </div>
    </div>

    <!-- Status bar -->
    <div class="ce-status">
      <span class="ce-status-path">{{ activeFile }}</span>
      <span class="ce-status-meta">Dart · {{ lineCount }} lines · Ctrl+S</span>
    </div>
  </div>
</template>

<style scoped>
.ce-root {
  --ce-bg: #faf8f4;
  --ce-chrome: #f3efe6;
  --ce-gutter: #f5f1e8;
  --ce-border: #e4dfd3;
  --ce-text: #272522;
  --ce-muted: #7c776d;
  --ce-line-num: #b0aa9e;
  --ce-accent: #d97706;

  display: flex;
  flex-direction: column;
  height: 100%;
  min-height: 0;
  background: var(--ce-bg);
  color: var(--ce-text);
  font-family: ui-sans-serif, system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif;
}

.ce-root.is-dark {
  --ce-bg: #111110;
  --ce-chrome: #161614;
  --ce-gutter: #131311;
  --ce-border: #252521;
  --ce-text: #e4e2dc;
  --ce-muted: #8a887f;
  --ce-line-num: #4f4e48;
  --ce-accent: #f5c518;
}

.ce-tabs {
  display: flex;
  align-items: center;
  justify-content: space-between;
  height: 38px;
  padding: 0 8px;
  background: var(--ce-chrome);
  border-bottom: 1px solid var(--ce-border);
  flex-shrink: 0;
  gap: 8px;
}

.ce-tab-list {
  display: flex;
  align-items: center;
  gap: 2px;
  height: 100%;
  overflow-x: auto;
  min-width: 0;
  scrollbar-width: none;
}
.ce-tab-list::-webkit-scrollbar { display: none; }

.ce-tab {
  position: relative;
  display: inline-flex;
  align-items: center;
  gap: 6px;
  height: 100%;
  padding: 0 11px;
  border: 0;
  background: transparent;
  color: var(--ce-muted);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11.5px;
  cursor: pointer;
  flex-shrink: 0;
  transition: color 0.12s ease, background 0.12s ease;
}

.ce-tab:hover {
  color: var(--ce-text);
  background: rgba(128, 128, 128, 0.06);
}

.ce-tab.is-active {
  color: var(--ce-text);
  background: var(--ce-bg);
  font-weight: 500;
}

.ce-tab.is-active::after {
  content: '';
  position: absolute;
  left: 0;
  right: 0;
  top: 0;
  height: 2px;
  background: var(--ce-accent);
}

.ce-file-dot {
  width: 6px;
  height: 6px;
  border-radius: 999px;
  background: #38bdf8;
  opacity: 0.7;
  flex-shrink: 0;
}
.ce-file-dot.is-active {
  opacity: 1;
}

.ce-tab-close {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 16px;
  height: 16px;
  border-radius: 4px;
  opacity: 0;
  color: var(--ce-muted);
  transition: opacity 0.12s ease, background 0.12s ease, color 0.12s ease;
}

.ce-tab:hover .ce-tab-close,
.ce-tab.is-active .ce-tab-close {
  opacity: 0.7;
}

.ce-tab-close:hover {
  opacity: 1 !important;
  color: #e11d48;
  background: rgba(225, 29, 72, 0.12);
}

.ce-add-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 26px;
  height: 26px;
  margin-left: 4px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--ce-muted);
  cursor: pointer;
  flex-shrink: 0;
}
.ce-add-btn:hover {
  background: rgba(128, 128, 128, 0.12);
  color: var(--ce-text);
}

.ce-new-form {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  margin-left: 4px;
  flex-shrink: 0;
}

.ce-new-input {
  width: 168px;
  height: 24px;
  padding: 0 7px;
  border-radius: 5px;
  border: 1px solid var(--ce-accent);
  background: var(--ce-bg);
  color: var(--ce-text);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11px;
  outline: none;
}

.ce-new-submit {
  height: 24px;
  padding: 0 8px;
  border-radius: 5px;
  border: 0;
  background: var(--ce-accent);
  color: #111;
  font-size: 11px;
  font-weight: 600;
  cursor: pointer;
}

.ce-new-cancel {
  border: 0;
  background: transparent;
  color: var(--ce-muted);
  font-size: 14px;
  cursor: pointer;
  padding: 0 4px;
}

.ce-actions {
  display: flex;
  align-items: center;
  gap: 6px;
  flex-shrink: 0;
}

.ce-dirty-dot {
  width: 7px;
  height: 7px;
  border-radius: 999px;
  background: var(--ce-accent);
}

.ce-icon-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 26px;
  height: 26px;
  border-radius: 6px;
  border: 0;
  background: transparent;
  color: var(--ce-muted);
  cursor: pointer;
}
.ce-icon-btn:hover {
  background: rgba(128, 128, 128, 0.12);
  color: var(--ce-text);
}

.ce-diag {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 6px 12px;
  background: rgba(225, 29, 72, 0.1);
  border-bottom: 1px solid rgba(225, 29, 72, 0.28);
  color: #e11d48;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11.5px;
  flex-shrink: 0;
}
.ce-root.is-dark .ce-diag {
  color: #fb7185;
}

.ce-diag-badge {
  padding: 1px 6px;
  border-radius: 4px;
  background: #e11d48;
  color: #fff;
  font-size: 10px;
  font-weight: 700;
  text-transform: uppercase;
  flex-shrink: 0;
}

.ce-diag-msg {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.ce-canvas {
  position: relative;
  display: flex;
  flex: 1;
  min-height: 0;
  overflow: hidden;
}

.ce-gutter {
  width: 44px;
  padding: 14px 10px 14px 6px;
  text-align: right;
  user-select: none;
  overflow: hidden;
  background: var(--ce-gutter);
  border-right: 1px solid var(--ce-border);
  color: var(--ce-line-num);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12.5px;
  line-height: 1.65;
  flex-shrink: 0;
}

.ce-line-num.is-err {
  color: #e11d48;
  font-weight: 700;
}

.ce-stage {
  position: relative;
  flex: 1;
  min-width: 0;
  min-height: 0;
  overflow: hidden;
}

.ce-layer {
  position: absolute;
  inset: 0;
  margin: 0;
  padding: 14px 16px;
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 12.5px;
  line-height: 1.65;
  white-space: pre;
  tab-size: 2;
  word-wrap: normal;
  border: 0;
}

.ce-highlight {
  background: transparent;
  overflow: hidden;
  pointer-events: none;
}

.ce-textarea {
  width: 100%;
  height: 100%;
  resize: none;
  outline: none;
  overflow: auto;
  background: transparent;
  color: transparent;
  caret-color: var(--ce-accent);
}

.ce-textarea::selection {
  background: rgba(245, 197, 24, 0.24);
}

.ce-status {
  display: flex;
  align-items: center;
  justify-content: space-between;
  height: 26px;
  padding: 0 12px;
  background: var(--ce-chrome);
  border-top: 1px solid var(--ce-border);
  color: var(--ce-muted);
  font-family: 'JetBrains Mono', ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  font-size: 11px;
  flex-shrink: 0;
}

.ce-status-path {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.ce-status-meta {
  flex-shrink: 0;
}

/* Syntax tokens */
:deep(.tok-comment) { color: #9b968d; font-style: italic; }
:deep(.tok-keyword) { color: #d97706; }
:deep(.tok-string) { color: #1f8a70; }
:deep(.tok-number) { color: #6d8f1f; }
:deep(.tok-type) { color: #2b7a7c; }
:deep(.tok-fn) { color: #476c80; }

.ce-root.is-dark :deep(.tok-comment) { color: #666860; }
.ce-root.is-dark :deep(.tok-keyword) { color: #f5c518; }
.ce-root.is-dark :deep(.tok-string) { color: #4fd1c5; }
.ce-root.is-dark :deep(.tok-number) { color: #a3be8c; }
.ce-root.is-dark :deep(.tok-type) { color: #67c5c5; }
.ce-root.is-dark :deep(.tok-fn) { color: #93b4d0; }
</style>
