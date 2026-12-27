// Player v165 parity for PlayerView, run against the built dist/ with Node's
// own test runner (no browser): a fake window and iframe stand in for the
// page. `npm test` builds first.
import assert from 'node:assert/strict'
import { beforeEach, describe, it } from 'node:test'

const ORIGIN = 'https://player.2wai.ai'
let listeners
let sent
let frameWindow

beforeEach(() => {
  listeners = {}
  sent = []
  frameWindow = { postMessage: (msg, origin) => { assert.equal(origin, ORIGIN); sent.push(structuredClone(msg)) } }
  globalThis.window = {
    addEventListener: (t, fn) => { (listeners[t] ??= []).push(fn) },
    removeEventListener: (t, fn) => { listeners[t] = (listeners[t] ?? []).filter(f => f !== fn) },
  }
  globalThis.document = {
    createElement: () => ({ style: {}, contentWindow: frameWindow, remove() {} }),
  }
})

// The modules under test, not index.js: that one also loads the LiveKit view.
// twaiPlayer.js defines a custom element, so it needs an HTMLElement to extend.
globalThis.HTMLElement ??= class {}
const { PlayerView, MintRefused } = await import('../dist/playerView.js')
const { mintFromUrl } = await import('../dist/twaiPlayer.js')
const { toolsProblem, cardProblem, lookProblem, parseRetryAfter, safeSlice, ERROR_REASONS, END_CAUSES, END_REASONS, MAX_RETRY_AFTER_S } =
  await import('../dist/partnerLimits.js')

const look = { id: 'gen-abcdefghijklmnopqrstuvwxyz', name: 'Kara', idleUrl: 'https://cdn.example.com/idle.mp4' }
const session = { sessionKey: 'dev1:E-1:run1', context: 'product A', opener: 'Hi' }
const READY = { type: 'TWAI_PARTNER_READY', v: 1, caps: ['card', 'theme', 'prompt', 'tools', 'chipInset'] }

function rig(opts = {}) {
  const events = []
  const ended = []
  let n = 0
  const view = new PlayerView({
    look, session,
    mint: async () => { n++; return { livekitUrl: 'wss://lk', token: `t${n}`, room: `room-${n}`, sessionId: `sid-${n}` } },
    onEvent: e => events.push(e),
    endSession: (m, why) => { ended.push([m.room, why]) },
    ...opts,
  })
  const frame = view.mount({ appendChild() {} })
  const deliver = async data => { for (const fn of listeners.message ?? []) await fn({ source: frameWindow, origin: ORIGIN, data }) }
  return { view, frame, events, ended, deliver, errors: () => events.filter(e => e.type === 'error') }
}

const tool = (name, extra = {}) => ({ name, description: 'Does it.', ...extra })
const flush = () => new Promise(r => setTimeout(r, 0))

describe('retryAfterS', () => {
  it('a refused mint forwards retryAfterS, capped at an hour', async () => {
    const r = rig({ mint: async () => { throw new MintRefused(503, 'busy', 12) } })
    await r.deliver({ type: 'TWAI_MINT_REQUEST', v: 1, requestId: 'r1' })
    await flush()
    assert.deepEqual(sent.at(-1), { type: 'TWAI_MINT_RESULT', v: 1, requestId: 'r1', status: 503, error: 'busy', retryAfterS: 12 })
    r.view.update({ mint: async () => { throw new MintRefused(429, '', 99999) } })
    await r.deliver({ type: 'TWAI_MINT_REQUEST', v: 1, requestId: 'r2' })
    await flush()
    assert.equal(sent.at(-1).retryAfterS, MAX_RETRY_AFTER_S)
  })

  it('mintFromUrl reads Retry-After from a 429 or 503, and session_id from a success', async () => {
    globalThis.fetch = async () => new Response('{}', { status: 503, headers: { 'retry-after': '7' } })
    await assert.rejects(mintFromUrl('/mint')(), e => e instanceof MintRefused && e.status === 503 && e.retryAfterS === 7)
    globalThis.fetch = async () => new Response('{}', { status: 500, headers: { 'retry-after': '7' } })
    await assert.rejects(mintFromUrl('/mint')(), e => e.retryAfterS === undefined)
    globalThis.fetch = async () => new Response(JSON.stringify({ livekit_url: 'wss://lk', participant_token: 't', room_name: 'r', session_id: 'sid_1' }))
    assert.deepEqual(await mintFromUrl('/mint')(), { livekitUrl: 'wss://lk', token: 't', room: 'r', sessionId: 'sid_1' })
  })

  it('Retry-After as seconds or an HTTP date', () => {
    const now = Date.UTC(2026, 11, 24, 12)
    assert.equal(parseRetryAfter('120'), 120)
    assert.equal(parseRetryAfter('Thu, 24 Dec 2026 12:00:30 GMT', now), 30)
    assert.equal(parseRetryAfter('Thu, 24 Dec 2026 11:00:00 GMT', now), null)
    for (const bad of [null, undefined, '', '-3', 'soon']) assert.equal(parseRetryAfter(bad), null)
  })
})

describe('tools are checked as the player checks them', () => {
  const cases = {
    'more than 8 tools': Array.from({ length: 9 }, (_, i) => tool(`host_tool_${i}`)),
    'a name without host_': [tool('add_to_cart')],
    'a name over 40 characters': [tool(`host_${'a'.repeat(36)}`)],
    'the same name twice': [tool('host_add'), tool('host_add')],
    'an empty description': [tool('host_add', { description: ' ' })],
    'a description over 300': [tool('host_add', { description: 'd'.repeat(301) })],
    'more than 4 parameters': [tool('host_add', { parameters: ['a', 'b', 'c', 'd', 'e'].map(name => ({ name, type: 'string' })) })],
    'a bad parameter type': [tool('host_add', { parameters: [{ name: 'sku', type: 'number' }] })],
    'an enum on an integer': [tool('host_add', { parameters: [{ name: 'qty', type: 'integer', enum: ['1'] }] })],
    'an empty enum': [tool('host_add', { parameters: [{ name: 'sku', type: 'string', enum: [] }] })],
    'more than 40 enum values': [tool('host_add', { parameters: [{ name: 'sku', type: 'string', enum: Array.from({ length: 41 }, (_, i) => `E-${i}`) }] })],
    'a bad enum value': [tool('host_add', { parameters: [{ name: 'sku', type: 'string', enum: ['x<y'] }] })],
    'a minimum on a string': [tool('host_add', { parameters: [{ name: 'sku', type: 'string', minimum: 1 }] })],
    'a fractional maximum': [tool('host_add', { parameters: [{ name: 'qty', type: 'integer', maximum: 1.5 }] })],
    'a parameter description over 200': [tool('host_add', { parameters: [{ name: 'sku', type: 'string', description: 'd'.repeat(201) }] })],
  }
  for (const [what, tools] of Object.entries(cases)) {
    it(`refused: ${what}`, () => assert.notEqual(toolsProblem(tools), null))
  }

  it('a valid list at the limits passes', () => {
    const tools = Array.from({ length: 8 }, (_, i) => tool(`host_t${i}`, {
      description: 'd'.repeat(300),
      parameters: [
        { name: 'sku', type: 'string', description: 'd'.repeat(200), enum: Array.from({ length: 40 }, (_, j) => `E-${j} : a/b.c`) },
        { name: 'qty', type: 'integer', minimum: 1, maximum: 9, required: false },
        { name: 'c', type: 'string' },
        { name: 'd', type: 'string' },
      ],
    }))
    assert.equal(toolsProblem(tools), null)
    assert.equal(toolsProblem([tool(`host_${'a'.repeat(35)}`)]), null)
  })

  it('a refused list clears the player and is reported once, locally', async () => {
    const r = rig({ tools: [tool('host_add')] })
    await r.deliver(READY)
    sent.length = 0
    r.view.update({ tools: [tool('add')] })
    assert.deepEqual(sent, [{ type: 'TWAI_TOOLS', v: 1, tools: null }])
    r.view.update({ tools: [tool('add')] })
    assert.equal(sent.length, 1)
    const errs = r.errors()
    assert.equal(errs.length, 1)
    assert.equal(errs[0].ref, 'TWAI_TOOLS')
    assert.equal(errs[0].local, true)
    assert.equal(errs[0].reason, ERROR_REASONS.invalidMessage)
    await r.deliver({ type: 'TWAI_TOOL_CALL', v: 1, name: 'add', args: {} })
    assert.equal(r.events.filter(e => e.type === 'toolCall').length, 0)
  })
})

describe('card, avatar and text checks', () => {
  it('a card with a bad action id takes the old card down', async () => {
    const r = rig({ card: { id: 'E-1', title: 'Lock', action: { id: 'add', label: 'Add' } } })
    await r.deliver(READY)
    sent.length = 0
    r.view.update({ card: { id: 'E-1', title: 'Lock', action: { id: 'add to cart', label: 'Add' } } })
    assert.deepEqual(sent, [{ type: 'TWAI_CARD', v: 1, card: null }])
    assert.equal(r.errors()[0].ref, 'TWAI_CARD')
    assert.notEqual(cardProblem({ id: '', title: 't' }), null)
    assert.notEqual(cardProblem({ id: 'x', title: ' ' }), null)
    assert.equal(cardProblem({ id: 'x', title: 't', action: { id: 'a_b-C9', label: 'Go' } }), null)
  })

  it('a bad look or session key is never sent', async () => {
    const r = rig({ look: { ...look, id: 'x' } })
    await r.deliver(READY)
    assert.equal(sent.filter(m => m.type === 'TWAI_PARTNER_AVATAR').length, 0)
    assert.equal(r.errors()[0].ref, 'TWAI_PARTNER_AVATAR')
    assert.match(lookProblem(look, 'k'.repeat(201)), /sessionKey/)
    assert.match(lookProblem({ ...look, idleUrl: 'http://cdn.example.com/i.mp4' }, 'k'), /idleUrl/)
    assert.equal(lookProblem({ ...look, idleUrl: 'http://localhost:5173/i.mp4' }, 'k'), null)
  })

  it('cuts context to 3,600 (reported), opener to 500, without splitting a pair', async () => {
    const r = rig({ session: { sessionKey: 'k', context: 'c'.repeat(5000), opener: 'o'.repeat(900) } })
    await r.deliver(READY)
    const avatar = sent.find(m => m.type === 'TWAI_PARTNER_AVATAR')
    assert.equal(avatar.context.length, 3600)
    assert.equal(avatar.opener.length, 500)
    assert.equal(r.errors()[0].reason, ERROR_REASONS.contextTruncated)
    assert.equal(safeSlice('aaaa\u{1F600}', 5), 'aaaa')
    r.view.sendText('a'.repeat(999) + '\u{1F600}')
    assert.equal(sent.at(-1).text.length, 999)
  })
})

it('error reasons and end causes match the player', () => {
  assert.deepEqual(Object.values(ERROR_REASONS).sort(), ['connect_failed', 'context_truncated', 'invalid_message', 'mint_failed'])
  assert.deepEqual(Object.values(END_CAUSES).sort(), ['agent-ended', 'ended', 'transport-ended'])
})

describe('session ledger', () => {
  it('a new mint ends the rooms before it; a failed one ends nothing', async () => {
    const r = rig()
    await r.deliver({ type: 'TWAI_MINT_REQUEST', v: 1, requestId: 'a' })
    await r.deliver({ type: 'TWAI_MINT_REQUEST', v: 1, requestId: 'b' })
    assert.deepEqual(r.ended, [['room-1', END_REASONS.remint]])
    r.view.update({ mint: async () => { throw new MintRefused(429) } })
    await r.deliver({ type: 'TWAI_MINT_REQUEST', v: 1, requestId: 'c' })
    assert.equal(r.ended.length, 1)
    assert.equal(r.view.openSessions[0].sessionId, 'sid-2')
  })

  it('pagehide and destroy end what is open, once', async () => {
    const r = rig()
    await r.deliver({ type: 'TWAI_MINT_REQUEST', v: 1, requestId: 'a' })
    for (const fn of listeners.pagehide) fn()
    r.view.destroy()
    assert.deepEqual(r.ended, [['room-1', END_REASONS.pagehide]])
    assert.equal((listeners.pagehide ?? []).length, 0)
  })

  it('a throwing or rejecting endSession is harmless', async () => {
    const r = rig({ endSession: () => { throw new Error('offline') } })
    await r.deliver({ type: 'TWAI_MINT_REQUEST', v: 1, requestId: 'a' })
    r.view.endSessions()
    assert.equal(r.view.openSessions.length, 0)
    r.view.destroy() // both views would hear the next message otherwise
    const r2 = rig({ endSession: () => Promise.reject(new Error('offline')) })
    await r2.deliver({ type: 'TWAI_MINT_REQUEST', v: 1, requestId: 'a' })
    r2.view.endSessions()
    await flush()
    assert.equal(r2.view.openSessions.length, 0)
  })
})

describe('close and reload', () => {
  const types = () => sent.map(m => m.type)

  it('close blanks the frame, ends what is open and stops reporting ready', async () => {
    const r = rig({ card: { id: 'E-1', title: 'Lock' }, tools: [tool('host_add')] })
    await r.deliver(READY)
    await r.deliver({ type: 'TWAI_MINT_REQUEST', v: 1, requestId: 'a' })
    assert.equal(r.view.playerReady, true)
    r.view.close()
    assert.equal(r.frame.src, 'about:blank')
    assert.deepEqual(r.ended, [['room-1', END_REASONS.close]])
    assert.equal(r.view.playerReady, false)
    assert.equal(r.view.capabilities.size, 0)
    sent.length = 0
    assert.equal(r.view.sendText('hello'), false)
    assert.equal(r.view.prompt('introduce it'), false)
    r.view.update({ session: { sessionKey: 'k2' }, card: { id: 'E-2', title: 'Key' } })
    assert.deepEqual(sent, [])
    r.view.close() // a second close does nothing more
    assert.equal(r.ended.length, 1)
    r.view.destroy()
  })

  it('messages still in flight from the closed page are dropped', async () => {
    const r = rig()
    await r.deliver(READY)
    r.view.close()
    sent.length = 0
    await r.deliver(READY)
    await r.deliver({ type: 'TWAI_MINT_REQUEST', v: 1, requestId: 'late' })
    assert.equal(r.view.playerReady, false)
    assert.deepEqual(sent, [])
    r.view.destroy()
  })

  it('reload loads the player again, and READY gets everything again', async () => {
    const r = rig({ card: { id: 'E-1', title: 'Lock' }, tools: [tool('host_add')] })
    await r.deliver(READY)
    r.view.close()
    r.view.update({ session: { sessionKey: 'k2', context: 'product B' } })
    r.view.reload()
    assert.equal(r.frame.src, 'https://player.2wai.ai/?embed=partner')
    assert.equal(r.view.playerReady, false)
    sent.length = 0
    await r.deliver(READY)
    assert.deepEqual(types(), ['TWAI_PARTNER_AVATAR', 'TWAI_CARD', 'TWAI_TOOLS'])
    assert.equal(sent[0].sessionKey, 'k2')
    assert.equal(r.view.sendText('hello'), true)
    r.view.destroy()
  })

  it('endSessions ends the rooms but leaves the player up', async () => {
    const r = rig()
    await r.deliver(READY)
    await r.deliver({ type: 'TWAI_MINT_REQUEST', v: 1, requestId: 'a' })
    r.view.endSessions()
    assert.deepEqual(r.ended, [['room-1', END_REASONS.app]])
    assert.equal(r.view.playerReady, true)
    assert.notEqual(r.frame.src, 'about:blank')
    r.view.destroy()
  })
})
