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

const cacheSource = readFileSync(process.argv[3], 'utf8')
const configSource = readFileSync(process.argv[4], 'utf8')
const dialogSource = readFileSync(process.argv[5], 'utf8')
assert.doesNotMatch(configSource, /onInit|onSaveSuccess|useEffect|listWebDavBackup/)
assert.doesNotMatch(dialogSource, /onInit|onSaveSuccess/)
assert.match(configSource, /onClick=\{onRefresh\}/)
assert.match(dialogSource, /onRefresh=\{refreshWebdav\}/)
const cacheCode = stripTypeScriptTypes(cacheSource).replaceAll('export const ', 'const ')
const oldKey = 'webdav_status_cache'
const persistent = new Map([['unrelated', 'preserved'], [oldKey, 'synthetic_old']])
const ok = []
const storage = {
  removeItem: k => { ok.push(k); persistent.delete(k) },
  getItem: () => { throw Error('legacy cache read') },
  setItem: () => { throw Error('unexpected write') },
}
const init = localStorage => runInNewContext(cacheCode +
  '\n;({buildWebdavSignature, getWebdavStatus, setWebdavStatus})', {localStorage}, {timeout:500})
const test = init(storage)
assert.deepEqual(ok, [oldKey])
assert.deepEqual([...persistent], [['unrelated','preserved']])
const cfg = {webdav_url:'https://example.invalid',webdav_username:'fixture',webdav_password:secret}
const id = test.buildWebdavSignature(cfg)
test.setWebdavStatus(id,'ready')
assert.equal(test.getWebdavStatus(id), 'ready')
assert.equal(test.getWebdavStatus(test.buildWebdavSignature({...cfg, webdav_password:'different'})), 'unknown')
assert.equal(init(storage).getWebdavStatus(id), 'unknown')
assert.equal(init({removeItem:()=>{throw Error('restricted')}}).getWebdavStatus(id),'unknown')
test.setWebdavStatus('','unknown')
assert.equal(test.getWebdavStatus(id),'unknown')
assert.deepEqual([...persistent], [['unrelated','preserved']])
console.log('PASS memory-only status, legacy cache removal, cache isolation and manual refresh wiring')
