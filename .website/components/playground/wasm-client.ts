import type { PlaygroundLoadResult, PlaygroundResponse } from './presets'

interface SerinusWasmBridge {
  version: string
  loadProject(filesJson: string, instanceId?: string): Promise<string>
  dispatch(requestJson: string, instanceId?: string): Promise<string>
  disposeInstance?(instanceId: string): Promise<boolean>
}

declare global {
  interface Window {
    __serinusPlayground?: SerinusWasmBridge
    __serinusPlaygroundReady?: boolean
  }
}

let bootPromise: Promise<SerinusWasmBridge> | null = null

export async function bootSerinusWasm(): Promise<SerinusWasmBridge> {
  if (typeof window === 'undefined') {
    throw new Error('Serinus WASM playground can only run in the browser.')
  }
  if (window.__serinusPlayground) {
    return window.__serinusPlayground
  }
  if (bootPromise) {
    return bootPromise
  }

  bootPromise = (async () => {
    const base = (import.meta.env.BASE_URL || '/').replace(/\/?$/, '/')
    const wasmUrl = `${base}playground/serinus_playground.wasm`

    const loader = await import('./serinus_playground.mjs')
    const response = await fetch(wasmUrl)
    if (!response.ok) {
      throw new Error(`Failed to fetch ${wasmUrl} (${response.status})`)
    }

    let compiled
    try {
      compiled = await loader.compileStreaming(response.clone())
    } catch {
      const bytes = await response.arrayBuffer()
      compiled = await loader.compile(bytes)
    }

    const instance = await compiled.instantiate({})
    instance.invokeMain()

    const bridge = window.__serinusPlayground
    if (!bridge) {
      throw new Error('WASM module initialized without registering __serinusPlayground.')
    }
    return bridge
  })().catch((err) => {
    bootPromise = null
    throw err
  })

  return bootPromise
}

export async function loadPlaygroundProject(
  files: Record<string, string>,
  instanceId = 'default',
): Promise<PlaygroundLoadResult> {
  const bridge = await bootSerinusWasm()
  const raw = await bridge.loadProject(JSON.stringify(files), instanceId)
  return JSON.parse(raw) as PlaygroundLoadResult
}

export async function dispatchPlaygroundRequest(
  req: {
    method: string
    path: string
    headers?: Record<string, string>
    body?: string
  },
  instanceId = 'default',
): Promise<PlaygroundResponse> {
  const bridge = await bootSerinusWasm()
  const raw = await bridge.dispatch(JSON.stringify(req), instanceId)
  return JSON.parse(raw) as PlaygroundResponse
}

export async function disposePlaygroundInstance(instanceId: string): Promise<void> {
  if (typeof window === 'undefined' || !window.__serinusPlayground?.disposeInstance) return
  await window.__serinusPlayground.disposeInstance(instanceId)
}
