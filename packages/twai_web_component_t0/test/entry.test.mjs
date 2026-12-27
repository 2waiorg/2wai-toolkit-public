// The main entry (dist/index.js) must build and load from a clone of the
// public repo, which has no twai-web-sdk next to it: no @twai/* (or any other
// bare) import anywhere in its module graph, and defineTwaiPlayer() registers
// <twai-player>. <twai-avatar-t0> lives in the ./t0 entry instead.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { describe, it } from 'node:test'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const pkgDir = resolve(here, '..')
const dist = join(pkgDir, 'dist')
const pkg = JSON.parse(readFileSync(join(pkgDir, 'package.json'), 'utf8'))

/** Every file the entry reaches through static and dynamic imports. */
function moduleGraph(entry) {
  const seen = new Map()
  const walk = file => {
    if (seen.has(file)) return
    const src = readFileSync(file, 'utf8')
    const specs = [...src.matchAll(/(?:\bfrom\s*|\bimport\s*\(?\s*)['"]([^'"]+)['"]/g)].map(m => m[1])
    seen.set(file, specs)
    for (const s of specs) if (s.startsWith('.')) walk(resolve(dirname(file), s))
  }
  walk(entry)
  return seen
}

describe('main entry is self-contained', () => {
  it('package.json has no runtime dependencies', () => {
    assert.deepEqual(Object.keys(pkg.dependencies ?? {}), [])
    for (const name of ['@twai/core', '@twai/mic', 'livekit-client']) {
      assert.equal(pkg.peerDependenciesMeta?.[name]?.optional, true, `${name} must be an optional peer`)
    }
    assert.equal(pkg.exports['.'].default, './dist/index.js')
    assert.equal(pkg.exports['./t0'].default, './dist/t0.js')
  })

  it('dist/index.js imports only relative modules', () => {
    const graph = moduleGraph(join(dist, 'index.js'))
    const bare = [...graph].flatMap(([f, specs]) => specs.filter(s => !s.startsWith('.')).map(s => `${f}: ${s}`))
    assert.deepEqual(bare, [])
    const files = [...graph.keys()].map(f => f.slice(dist.length + 1).replace(/\\/g, '/')).sort()
    assert.ok(!files.includes('twaiAvatar.js') && !files.includes('livekitView.js'), files.join(', '))
  })

  it('importing it defines nothing; defineTwaiPlayer() registers <twai-player>', async () => {
    const defined = new Map()
    globalThis.HTMLElement ??= class {}
    globalThis.customElements = {
      get: tag => defined.get(tag),
      define: (tag, ctor) => { defined.set(tag, ctor) },
    }
    const mod = await import('../dist/index.js')
    assert.equal(defined.size, 0)
    assert.equal(typeof mod.defineTwaiPlayer, 'function')
    assert.equal(mod.defineTwaiAvatarT0, undefined)
    mod.defineTwaiPlayer()
    assert.equal(defined.get('twai-player'), mod.TwaiPlayerElement)
    mod.defineTwaiPlayer()
    assert.equal(defined.size, 1)
  })
})
