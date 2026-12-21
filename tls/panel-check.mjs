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
assert.doesNotMatch(source,/clashInfo\s*(?:\?\.|\.)secret|encodeURIComponent\(secret\)|&secret=%secret/)
let reads = 0
async function invoke(input, approved, expected, server = '127.0.0.1:9001') {
  const events = []
  const ctx = {
    URL, useLockFn: f => f, clashInfo: {server, get secret() {reads++; throw Error('unexpected key access')}},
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
  await runInNewContext(code + '\nhandleOpenUrl', ctx, {timeout:500})(input)
  assert.deepEqual(events.map(x=>x[0]), expected)
  for (const [event, val] of events) {
    assert.ok(!val.includes(secret) && !val.includes(encodeURIComponent(secret)))
    assert.ok(!val.includes('%secret'))
    if (event === 'prompt') {
      assert.ok(val.includes('不会自动提供控制器密钥'))
      assert.ok(!val.includes('private'))
    }
    if (event === 'open') assert.doesNotMatch(val,/[?&#]secret=[^&#]/i)
  }
  return events
}
const target = 'https://panel.invalid:8443/private?secret=%secret&port=%port'
await invoke(target, false, ['prompt'])
await invoke(target, 'error', ['prompt','error'])
await invoke(target, 'open-error', ['prompt','open','error'])
const approved = await invoke(target, true, ['prompt','open'])
assert.equal(new URL(approved[1][1]).searchParams.get('secret'), '')
assert.equal(new URL(approved[1][1]).searchParams.get('port'), '9001')
await invoke('https://panel.invalid/#/setup?secret=%secret', true, ['prompt','open'])
await invoke('http://panel.invalid/?secret=%secret', true, ['prompt','open'])
await invoke('https://%secret.invalid/', true, ['error'])
await invoke('https://user@panel.invalid/?secret=%secret', true, ['error'])
await invoke('file:///private?secret=%secret', true, ['error'])
await invoke('https://panel.invalid/', false, ['prompt'])
await invoke('https://panel.invalid/?secret=literal', true, ['error'])
await invoke('https://panel.invalid/?h=%host&port=%port', true, ['prompt','open'])
await invoke(target, true, ['error'], '127.0.0.1:9001?secret=literal')
assert.equal(reads,0)
console.log('PASS 13 panel cases, zero controller key reads or substitutions')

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

const card = readFileSync(process.argv[6], 'utf8')
assert.doesNotMatch(card,/useEffect|useQuery|setInterval|setTimeout|useLocalStorage|ip-info-auto-refresh|countdown|onCountdownTick|autoRefresh/)
assert.equal(card.match(/getIpInfo\s*\(/g).length, 1)
assert.equal(card.match(/\bqueryIp\b/g).length,4)
assert.equal(card.match(/onClick=\{queryIp\}/g).length,2)
assert.match(card,/onRefresh=\{queryIp\}/)
assert.match(card,/onClick=\{onRefresh\}/)
const a = card.indexOf('const queryIp = useLockFn(')
const b = card.indexOf('\n  })', a)
assert.ok(a>0 && b>a)
const callback = stripTypeScriptTypes(card.slice(a,b+5))
const changes = []
let calls = 0
let fail = false
const click = runInNewContext(callback+'\nqueryIp', {
  useLockFn: fn=>fn, getIpInfo: async () => {
    calls++
    if(fail) throw Error('test-only')
    return {country_code:'XX'}
  },
  setIpInfo: val=>changes.push(['data',val.country_code]),
  setError: err=>changes.push(['error',Boolean(err)]),
  setIsLoading: val=>changes.push(['busy',val]),
},{timeout:500})
assert.equal(calls,0)
await click()
assert.equal(calls,1)
assert.deepEqual(changes, [['busy',true],['error',false],['data','XX'],['busy',false]])
fail=true
await click()
assert.equal(calls,2)
assert.deepEqual(changes.slice(4), [['busy',true],['error',false],['error',true],['busy',false]])
fail=false
await click()
assert.equal(calls,3)
console.log('PASS IP lookup only on click, including success, failure and manual retry')
