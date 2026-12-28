// Verify the sample we generated against the pinned Xiaomi toolkit using the
// same local demo certificate. No network, production keys or device needed.
const assert = require('node:assert/strict')
const { readFileSync, readdirSync } = require('node:fs')
const { createHash } = require('node:crypto')
const { join } = require('node:path')
const sdk = join(__dirname, '../build/wear-sdk/node_modules')
const JSZip = require(join(sdk, 'jszip'))
const SignUtil = require(join(sdk, '@aiot-toolkit/aiotpack/lib/compiler/javascript/vela/utils/signature/SignUtil')).default
const out = join(__dirname, '../output/wrist-demo')
const pem = file => readFileSync(join(out, '../vela-tool/sign', file))
const digest = data => createHash('sha256').update(data).digest()

async function verify(bytes, meta = false) {
  const zip = await JSZip.loadAsync(bytes, { checkCRC32: true })
  const eocd = SignUtil.readEOCD(bytes)
  const cd = eocd.previous
  assert.equal(bytes.subarray(cd - 16, cd).toString(), 'RPK Sig Block 42')
  const start = cd - 8 - Number(bytes.readBigUInt64LE(cd - 24))
  assert.ok(start > 0 && start < cd && cd < eocd.startIndex)
  const sections = {}
  function section(name, chunk) {
    const part = { startIndex: 0, len: chunk.length }
    SignUtil.processChunk(chunk, part)
    sections[name] = part
  }
  section('header', bytes.subarray(0, start))
  section('central', bytes.subarray(cd, eocd.startIndex))
  const footer = Buffer.from(bytes.subarray(eocd.startIndex))
  footer.writeUInt32LE(start, 16)
  section('footer', footer)
  const files = []
  if (meta) {
    const hash = createHash('sha256')
      .update(bytes.subarray(0, start))
      .update(bytes.subarray(cd, eocd.startIndex))
      .update(footer).digest()
    files.push({ name: 'hash.json', hash })
  } else {
    const index = await verify(await zip.file('META-INF/CERT').async('nodebuffer'), true)
    assert.equal(index.algorithm, 'SHA-256')
    for (const file of Object.values(zip.files)) {
      if (file.dir) continue
      const hash = digest(await file.async('nodebuffer'))
      if (file.name !== 'META-INF/CERT') assert.equal(index.digests[file.name], hash.toString('hex'))
      files.push({ name: file.name, hash })
    }
    assert.equal(files.length, Object.keys(index.digests).length + 1)
    const manifest = JSON.parse(await zip.file('manifest.json').async('string'))
    assert.equal(manifest.package, 'app.guga.wrist')
    const page = await zip.file('pages/index/index.js').async('string')
    assert.ok(!page.includes('GUGA_SCHEDULE_V1') && page.includes('高等数学'))
    assert.ok(page.includes('touchEnd') && page.includes('totalAngle'))
    assert.ok(!zip.file('common/r0.png'))
  }
  const expected = { sections, options: { files } }
  SignUtil.signChunk(expected, pem('private.pem'), pem('certificate.pem'))
  assert.ok(bytes.subarray(start, cd).equals(expected.signchunk), 'RPK signature mismatch: ' + (meta ? 'CERT' : 'package'))
  if (meta) return JSON.parse(await zip.file('hash.json').async('string'))
}

async function main() {
  const names = readdirSync(out).filter(n => n.endsWith('.rpk'))
  assert.equal(names.length, 3)
  for (const name of names) {
    await verify(readFileSync(join(out, name)))
    console.log(name, 'OK')
  }
}
main().catch(e => { console.error(e); process.exitCode = 1 })
