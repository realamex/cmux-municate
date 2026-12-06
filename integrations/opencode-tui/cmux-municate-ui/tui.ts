// Copyright 2026 realamex
// SPDX-License-Identifier: Apache-2.0

import { realpathSync } from "node:fs"
import { normalize } from "node:path"
import { Plugin } from "@opencode/plugin/tui"
import { extractActivity } from "./activity"

type Extractor = typeof extractActivity
type SharedRegistry = {
  extractors: Set<Extractor>
  listeners: Set<() => void>
  register(extractor: Extractor): () => void
}

const registryKey = Symbol.for("opencode.tui.grok-style-activities")
const toolbarKey = Symbol.for("opencode.tui.prompt-toolbar")
const shared = globalThis as typeof globalThis & {
  [registryKey]?: SharedRegistry
  [toolbarKey]?: { setSessionPreset(id: string, preset: string | null): void | Promise<unknown> }
}

function sharedRegistry(): SharedRegistry {
  return shared[registryKey] ??= {
    extractors: new Set(),
    listeners: new Set(),
    register(extractor) {
      if (this.extractors.has(extractor)) return () => {}
      this.extractors.add(extractor)
      for (const listener of this.listeners) listener()
      return () => {
        if (this.extractors.delete(extractor)) for (const listener of this.listeners) listener()
      }
    },
  }
}

function normalizeDir(directory: string) {
  try {
    return realpathSync(directory)
  } catch {
    return normalize(directory).replace(/\/+$/, "") || "/"
  }
}

export default Plugin.define({
  id: "cmux-municate-ui.tui",
  setup(context) {
    const { router, tabs } = context.ui
    const unregisterActivity = sharedRegistry().register(extractActivity)
    const hydrated = new Set<string>()
    let active = true

    async function syncBusPreset(sid: string, metadata: Record<string, unknown> | undefined) {
      const bus = metadata?.["cmux-municate"]
      if (!bus || typeof bus !== "object" || Array.isArray(bus) || !("route" in bus) || bus.route !== "api") return
      const toolbar = shared[toolbarKey]
      if (!active || hydrated.has(sid) || !toolbar || !("profile" in bus)) return
      if (bus.profile !== null && typeof bus.profile !== "string") return
      hydrated.add(sid)
      try {
        await toolbar.setSessionPreset(sid, bus.profile)
      } catch {
        hydrated.delete(sid)
      }
    }

    async function syncViewedPreset(sid: string) {
      if (hydrated.has(sid)) return
      let info = context.data.session.get(sid)
      if (!info) {
        await context.data.session.sync(sid)
        info = context.data.session.get(sid)
      }
      if (info && !info.parentID && Date.now() - info.time.created <= 30_000) {
        await syncBusPreset(sid, info.metadata)
      }
    }

    const stopCreated = context.data.on("session.created", async ({ data }) => {
      if (data.parentID) return
      const bus = data.metadata?.["cmux-municate"]
      if (!bus || typeof bus !== "object" || Array.isArray(bus) || bus.route !== "api") return
      const sid = data.sessionID
      await syncBusPreset(sid, data.metadata)
      if (!active || !tabs.enabled()) return

      const openTabs = tabs.list()
      if (openTabs.some((tab) => tab.sessionID === sid)) return
      const source = bus.from_session
      if (typeof source === "string" && source) {
        const current = router.current()
        const sourceIsHere = (current.type === "session" && current.sessionID === source)
          || openTabs.some((tab) => tab.sessionID === source)
        if (!sourceIsHere) return
      } else {
        const here = context.location?.directory
        const target = data.location?.directory
        if (!here || !target || normalizeDir(here) !== normalizeDir(target)) return
      }
      tabs.open(sid)
    })
    const stopViewed = context.data.on("session.viewed", ({ data }) => {
      const current = router.current()
      if (current.type === "session" && current.sessionID === data.sessionID) {
        void syncViewedPreset(data.sessionID).catch(() => {})
      }
    })
    const current = router.current()
    if (current.type === "session") void syncViewedPreset(current.sessionID).catch(() => {})

    return () => {
      active = false
      stopCreated()
      stopViewed()
      unregisterActivity()
    }
  },
})
