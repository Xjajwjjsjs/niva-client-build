// Run in a disposable, network-disabled Node 24 container with only the reviewed UI file.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { runInNewContext } from 'node:vm'
const source = readFileSync(process.argv[2], 'utf8')
const start = source.indexOf('const handleOpenUrl = useLockFn(')
const end = source.indexOf('\n  })', start)
assert.ok(start > 0 && end > start)
const code = stripTypeScriptTypes(source.slice(start, end + 5))
const secret = 'synthetic/only?&x'
async function invoke(input, approved, expected, token = secret) {
  const events = []
  const ctx = {
    URL, useLockFn: x => x, clashInfo: {server: '127.0.0.1:9001', secret: token},
    ask: async text => {
      events.push(['prompt', text])
      if (approved === 'error') throw Error('dialog unavailable')
      return approved
    },
    openExternalUrl: async url => {
      events.push(['open', url])
      if (approved === 'open-error') throw Error(url)
    },
    showNotice: {error: (label, e) => events.push(['error', String(e)])},
  }
  await runInNewContext(code + '\nhandleOpenUrl', ctx, { timeout: 500 })(input)
  assert.deepEqual(events.map(x=>x[0]), expected)
  for (const [event, val] of events) {
    if (event === 'open') continue
    assert.ok(!val.includes(secret) && !val.includes(encodeURIComponent(secret)))
    if (event === 'prompt') {
      assert.ok(val.includes(new URL(input).origin))
      assert.ok(!val.includes('private'))
      assert.equal(val.includes('未加密'), input.startsWith('http:'))
    }
  }
  return events
}
const target = 'https://panel.invalid:8443/private?secret=%secret&port=%port'
await invoke(target, false, ['prompt'])
await invoke(target, 'error', ['prompt','error'])
await invoke(target, 'open-error', ['prompt','open','error'])
const granted = await invoke(target, true, ['prompt','open'])
assert.equal(new URL(granted[1][1]).searchParams.get('secret'), secret)
assert.equal(new URL(granted[1][1]).searchParams.get('port'), '9001')
await invoke('https://panel.invalid/#/setup?secret=%secret', false, ['prompt'])
await invoke('http://panel.invalid/?secret=%secret', false, ['prompt'])
await invoke('https://%secret.invalid/', true, ['error'])
await invoke('https://user@panel.invalid/?secret=%secret', true, ['error'])
await invoke('file:///private?secret=%secret', true, ['error'])
await invoke('https://panel.invalid/', false, ['open'])
await invoke(target, false, ['open'], '')
console.log('PASS 11 panel consent cases with synthetic secrets and a mocked opener')
