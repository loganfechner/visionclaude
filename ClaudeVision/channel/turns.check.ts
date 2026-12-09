// Check for the turn tracking in server.ts: bun run turns.check.ts
// Starts the server on a spare port, plays a phone and a Stop hook against it.
const PORT = 18799
const server = Bun.spawn(['bun', 'run', `${import.meta.dir}/server.ts`], {
  env: { ...process.env, VISIONCLAUDE_PORT: String(PORT) }, stdin: 'pipe', stdout: 'pipe', stderr: 'ignore',
})
const delivered: { id: string; silent: boolean }[] = []  // channel notifications Claude would see
;(async () => {
  let buf = ''
  for await (const chunk of server.stdout) {
    buf += new TextDecoder().decode(chunk)
    for (let nl; (nl = buf.indexOf('\n')) >= 0; buf = buf.slice(nl + 1)) {
      const m = JSON.parse(buf.slice(0, nl))
      if (m.method === 'notifications/claude/channel') {
        delivered.push({ id: m.params.meta.message_id, silent: m.params.meta.silent_ok === 'yes' })
      }
    }
  }
})()
const rpc = (m: object) => { server.stdin.write(JSON.stringify({ jsonrpc: '2.0', ...m }) + '\n'); server.stdin.flush() }
const pause = (ms = 150) => new Promise(r => setTimeout(r, ms))
const eq = (got: unknown, want: unknown, what: string) => {
  if (JSON.stringify(got) !== JSON.stringify(want)) throw new Error(`${what}: got ${JSON.stringify(got)}, want ${JSON.stringify(want)}`)
}
try {
  rpc({ id: 1, method: 'initialize', params: { protocolVersion: '2024-11-05', capabilities: {}, clientInfo: { name: 'check', version: '0' } } })
  rpc({ method: 'notifications/initialized' })
  await pause(800)
  const base = `http://127.0.0.1:${PORT}`
  const { token } = await (await fetch(`${base}/token`)).json() as { token: string }
  const replies: string[] = []  // what the phone hears back
  const phone = new WebSocket(`ws://127.0.0.1:${PORT}/ws?token=${token}`)
  phone.onmessage = e => { const m = JSON.parse(String(e.data)); if (m.type === 'reply') replies.push(m.text) }
  await new Promise(r => (phone.onopen = r))
  const say = (id: string) => phone.send(JSON.stringify({ id, text: 'auto', source: 'rayban' }))
  const done = (id: string, init?: RequestInit) => fetch(`${base}/turn-done?id=${id}`, { method: 'POST', ...init })

  say('m1'); await pause()
  eq(delivered, [{ id: 'm1', silent: false }], 'first message goes straight through, no silent_ok yet')
  await done('m1'); await pause()
  eq(replies, ['.'], 'a turn that ends without a reply is answered with "."')

  say('m2'); say('m3'); await pause()
  eq(delivered.map(d => d.id), ['m1', 'm2'], 'a message sent during an open turn is held')
  eq(delivered[1].silent, true, 'silent_ok is offered once the hook has worked')
  await done('m1'); await pause()
  eq([replies.length, delivered.length], [1, 2], 'a late turn-done for an old message changes nothing')

  rpc({ id: 2, method: 'tools/call', params: { name: 'reply', arguments: { text: 'hello' } } }); await pause(400)
  await done('m2'); await pause()
  eq(replies, ['.', 'hello'], 'no "." for a turn that already replied')
  eq(delivered.map(d => d.id), ['m1', 'm2', 'm3'], 'the held message is released when the turn ends')
  await done('m3'); await pause()
  eq(replies, ['.', 'hello', '.'], 'held message gets its own "."')

  eq((await done('m3', { headers: { host: 'evil.example' } })).status, 403, 'turn-done refuses a non-local Host')
  eq((await fetch(`${base}/turn-done?id=x`)).status, 405, 'turn-done is POST only')
  console.log('turns ok')
} finally {
  server.kill()
}
process.exit(0)
